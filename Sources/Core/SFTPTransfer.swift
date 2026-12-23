import Foundation

/// Progress and cancellation of one upload or download. Thread-safe.
final class TransferProgress {
    struct Snapshot: Equatable { var bytes: UInt64 = 0, totalBytes: UInt64 = 0, files = 0, totalFiles = 0, failures: [String] = [] }
    private let lock = NSLock()
    private var value = Snapshot()
    private var cancelled = false

    var snapshot: Snapshot { lock.lock(); defer { lock.unlock() }; return value }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    func update(_ change: (inout Snapshot) -> Void) { lock.lock(); change(&value); lock.unlock() }
    func check() throws { if isCancelled { throw CancellationError() } }
    func fail(_ name: String, _ error: Error) { update { $0.failures.append("\(name)\(L(": ", ":"))\(error.localizedDescription)") } }
}

/// Copies files and folders. One failed file does not stop the others.
struct SFTPTransfer {
    let client: SFTPClient
    let progress: TransferProgress
    /// Requests in flight per file. Without this, speed is one chunk per round trip.
    private static let window = 64
    private static let parallelFiles = 6

    private struct Job { let name: String, size: UInt64, run: () throws -> Void }

    private static func temporaryName() -> String { ".bolt-part-" + UUID().uuidString.prefix(8) }

    // MARK: Download

    /// Copies into a local folder. Existing files are never replaced: "a.txt" becomes "a 2.txt".
    /// Returns the created items.
    func download(_ entries: [RemoteEntry], to folder: URL) throws -> [URL] {
        var jobs: [Job] = [], created: [URL] = []
        let createdLock = NSLock()
        for e in entries {
            try progress.check()
            if e.attributes.isDirectory {
                do {
                    let root = try Self.makeFolder(e.name, in: folder)
                    created.append(root)
                    try plan(e.path, into: root, label: e.name, &jobs)
                } catch let error as SFTPError where !error.has(.disconnected) { progress.fail(e.name, error) }
            } else {
                add(e, into: folder, label: e.name, &jobs) { url in createdLock.lock(); created.append(url); createdLock.unlock() }
            }
        }
        try run(jobs)
        return created
    }

    private func plan(_ directory: RemotePath, into folder: URL, label: String, _ jobs: inout [Job]) throws {
        for e in try client.list(directory) {
            try progress.check()
            let name = label + "/" + e.name
            if e.attributes.isDirectory {
                // A link to a folder can point back up and never end.
                guard !e.isLink else { progress.fail(name, LaunchError(L("skipped, link to a folder", "略過連到資料夾的捷徑"))); continue }
                do { try plan(e.path, into: Self.makeFolder(e.name, in: folder), label: name, &jobs) }
                catch let error as SFTPError where !error.has(.disconnected) { progress.fail(name, error) }
            } else { add(e, into: folder, label: name, &jobs) { _ in } }
        }
    }

    private func add(_ e: RemoteEntry, into folder: URL, label: String, _ jobs: inout [Job], done: @escaping (URL) -> Void) {
        // Opening a named pipe or device could block the server for good.
        guard e.attributes.isRegular else { progress.fail(label, LaunchError(e.attributes.isSymlink ? L("the link points to a missing file", "捷徑指向的檔案不存在") : L("skipped, not a regular file", "不是一般檔案,已略過"))); return }
        jobs.append(Job(name: label, size: e.attributes.size ?? 0) { done(try self.download(e, into: folder)) })
    }

    private func download(_ e: RemoteEntry, into folder: URL) throws -> URL {
        let handle = try client.open(e.path, .read)
        defer { _ = client.send(.close) { $0.string(handle) } }
        let part = folder.appendingPathComponent(Self.temporaryName())
        let fd = Darwin.open(part.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t((e.attributes.mode ?? 0o644) & 0o777 | 0o600))
        guard fd >= 0 else { throw Self.posix(L("Could not write to \(folder.path)", "無法寫入 \(folder.path)")) }
        defer { Darwin.close(fd); unlink(part.path) } // already renamed when it succeeded

        func request(_ offset: UInt64, _ length: Int) -> SFTPClient.Reply {
            client.send(.read) { $0.string(handle); $0.u64(offset); $0.u32(UInt32(length)) }
        }
        // Reads until the server says end of file; the listed size is wrong for /proc and growing logs.
        var inFlight: [(offset: UInt64, reply: SFTPClient.Reply)] = [], next: UInt64 = 0, width = 2, ended = false
        while true {
            try progress.check()
            // Start small, so that small files do not cost a window of useless requests.
            while !ended, inFlight.count < width { inFlight.append((next, request(next, SFTPClient.chunk))); next += UInt64(SFTPClient.chunk) }
            guard !inFlight.isEmpty else { break }
            width = min(width * 2, Self.window)
            var (offset, reply) = inFlight.removeFirst()
            var missing = SFTPClient.chunk
            while missing > 0 {
                guard let d = try client.data(reply), !d.isEmpty else { ended = true; break }
                guard d.count <= missing else { throw SFTPError.disconnected(L("The server sent an invalid reply", "伺服器的回應格式不正確")) }
                // Later replies are ignored once the end is reached.
                if !ended || offset < next { try Self.writeAll(fd, d, at: offset) }
                progress.update { $0.bytes += UInt64(d.count) }
                offset += UInt64(d.count); missing -= d.count
                if missing > 0 { reply = request(offset, missing) } // a short read is not the end
            }
            if ended { inFlight = [] }
        }
        return try Self.place(part, as: e.name, in: folder)
    }

    // MARK: Upload

    /// `replacing` holds the top-level names that may overwrite, or merge into, what is there.
    func upload(_ files: [URL], to directory: RemotePath, replacing: Set<String>) throws {
        var jobs: [Job] = []
        for f in files { try plan(f, to: directory, label: Self.remoteName(f), replace: replacing.contains(Self.remoteName(f)), &jobs) }
        try run(jobs)
    }

    /// macOS may store accents decomposed; servers expect them composed.
    static func remoteName(_ url: URL) -> String { url.lastPathComponent.precomposedStringWithCanonicalMapping }

    private func plan(_ url: URL, to directory: RemotePath, label: String, replace: Bool, _ jobs: inout [Job]) throws {
        try progress.check()
        let target = directory.appending(Self.remoteName(url))
        do {
            var link = Darwin.stat(), info = Darwin.stat()
            guard lstat(url.path, &link) == 0, fstatat(AT_FDCWD, url.path, &info, 0) == 0 else { throw Self.posix(L("Could not read", "無法讀取")) }
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                jobs.append(Job(name: label, size: UInt64(info.st_size)) { try self.upload(url, to: target, mode: UInt32(info.st_mode) & 0o777, replace: replace) })
            case S_IFDIR:
                if link.st_mode & S_IFMT == S_IFLNK { throw LaunchError(L("skipped, link to a folder", "略過連到資料夾的捷徑")) }
                do { try client.mkdir(target) } catch let e as SFTPError where !e.has(.disconnected) {
                    guard replace, (try? client.stat(target))?.isDirectory == true else { throw e }
                }
                for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                    try plan(child, to: target, label: label + "/" + child.lastPathComponent, replace: replace, &jobs)
                }
            default: throw LaunchError(L("skipped, not a regular file", "不是一般檔案,已略過"))
            }
        } catch let e as SFTPError where e.has(.disconnected) { throw e }
        catch is CancellationError { throw CancellationError() }
        catch { progress.fail(label, error) }
    }

    /// Writes to a temporary file next to the target and renames it at the end, so an
    /// interrupted upload leaves the old file whole.
    private func upload(_ url: URL, to target: RemotePath, mode: UInt32, replace: Bool) throws {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw Self.posix(L("Could not read", "無法讀取")) }
        defer { Darwin.close(fd) }

        // Through a link, so the link itself survives.
        let old = replace ? try? client.stat(target) : nil
        let real = old == nil ? target : (try? client.realpath(target)) ?? target
        if old?.isDirectory == true { throw LaunchError(L("the server has a folder with this name", "遠端已有同名的資料夾")) }
        let part = real.parent.appending(Self.temporaryName())
        var handle: Data?
        if old == nil || client.extensions.contains(SFTPClient.posixRename) {
            do {
                let h = try client.open(part, [.write, .create, .exclusive], mode: old?.mode.map { $0 & 0o777 } ?? mode)
                handle = h
                if let old {
                    // A new file belongs to us. If the old one did not, keep its owner by writing in place.
                    let new = try client.fstat(h)
                    if new.uid != old.uid || new.gid != old.gid { throw SFTPError(code: SFTPError.Code.permissionDenied.rawValue, message: "") }
                    if let m = old.mode { try client.chmod(h, m & 0o7777) }
                }
            } catch let e as SFTPError where old != nil && !e.has(.disconnected) {
                if let h = handle { try? client.close(h); try? client.remove(part); handle = nil }
            }
        }

        if let h = handle {
            do {
                try copy(fd, to: h)
                try client.close(h)
                if old == nil { try client.rename(part, to: real) } else { try client.replace(real, with: part) }
            } catch {
                try? client.close(h)
                try? client.remove(part)
                if old == nil, (error as? SFTPError)?.has(.failure) == true, (try? client.stat(target)) != nil { throw LaunchError(L("a file with this name exists and was not overwritten", "遠端已有同名檔案,沒有覆蓋")) }
                throw error
            }
        } else {
            let h = try client.open(real, [.write, .truncate])
            do { try copy(fd, to: h); try client.close(h) } catch {
                try? client.close(h)
                throw LaunchError(L("\(error is CancellationError ? "Cancelled" : error.localizedDescription) (the remote file may be incomplete)", "\(error is CancellationError ? "已取消" : error.localizedDescription)(遠端的檔案可能不完整)"))
            }
        }
    }

    private func copy(_ fd: Int32, to handle: Data) throws {
        var inFlight: [(Int, SFTPClient.Reply)] = [], offset: UInt64 = 0, buffer = [UInt8](repeating: 0, count: SFTPClient.chunk), ended = false
        while true {
            try progress.check()
            while !ended, inFlight.count < Self.window {
                let n = Darwin.read(fd, &buffer, buffer.count)
                if n < 0 { if errno == EINTR { continue }; throw Self.posix(L("Could not read", "無法讀取")) }
                if n == 0 { ended = true; break }
                inFlight.append((n, client.send(.write) { $0.string(handle); $0.u64(offset); $0.string(Data(buffer[0..<n])) }))
                offset += UInt64(n)
            }
            guard !inFlight.isEmpty else { return }
            let (n, reply) = inFlight.removeFirst()
            try client.finish(reply)
            progress.update { $0.bytes += UInt64(n) }
        }
    }

    // MARK: Shared

    private func run(_ jobs: [Job]) throws {
        progress.update { $0.totalFiles = jobs.count; $0.totalBytes = jobs.reduce(0) { $0 + $1.size } }
        let lock = NSLock(), group = DispatchGroup()
        var next = 0, fatal: Error?
        for _ in 0..<min(Self.parallelFiles, jobs.count) {
            group.enter()
            Thread.detachNewThread {
                while true {
                    lock.lock()
                    guard next < jobs.count, fatal == nil else { lock.unlock(); break }
                    let job = jobs[next]
                    next += 1
                    lock.unlock()
                    do {
                        try progress.check()
                        try job.run()
                        progress.update { $0.files += 1 }
                    } catch {
                        if error is CancellationError || progress.isCancelled || (error as? SFTPError)?.has(.disconnected) == true {
                            lock.lock(); fatal = fatal ?? (progress.isCancelled ? CancellationError() : error); lock.unlock()
                        } else { progress.fail(job.name, error) }
                    }
                }
                group.leave()
            }
        }
        group.wait()
        if let fatal { throw fatal }
    }

    private static func posix(_ what: String) -> LaunchError { LaunchError("\(what)\(L(": ", ":"))\(String(cString: strerror(errno)))") }

    private static func writeAll(_ fd: Int32, _ d: Data, at offset: UInt64) throws {
        var done = 0
        while done < d.count {
            let n = d.withUnsafeBytes { pwrite(fd, $0.baseAddress! + done, $0.count - done, off_t(offset) + off_t(done)) }
            if n > 0 { done += n } else if errno != EINTR { throw posix(L("Could not write", "無法寫入")) }
        }
    }

    /// "a.txt", "a 2.txt", "a 3.txt" …
    static func candidates(_ name: String) -> some Sequence<String> {
        let ext = (name as NSString).pathExtension, stem = (name as NSString).deletingPathExtension
        return (1...9999).lazy.map { $0 == 1 ? name : ext.isEmpty || stem.isEmpty ? "\(name) \($0)" : "\(stem) \($0).\(ext)" }
    }

    private static func makeFolder(_ name: String, in folder: URL) throws -> URL {
        for n in candidates(name) {
            let url = folder.appendingPathComponent(n, isDirectory: true)
            if Darwin.mkdir(url.path, 0o755) == 0 { return url }
            if errno != EEXIST { throw posix(L("Could not create the folder", "無法建立資料夾")) }
        }
        throw LaunchError(L("Could not create the folder \(name)", "無法建立資料夾 \(name)"))
    }

    private static func place(_ part: URL, as name: String, in folder: URL) throws -> URL {
        for n in candidates(name) {
            let url = folder.appendingPathComponent(n)
            if renamex_np(part.path, url.path, UInt32(RENAME_EXCL)) == 0 { return url }
            if errno == ENOTSUP || errno == EINVAL { // some network and USB file systems
                if access(url.path, F_OK) == 0 { continue }
                if rename(part.path, url.path) == 0 { return url }
            }
            if errno != EEXIST { throw posix(L("Could not save as \(n)", "無法存成 \(n)")) }
        }
        throw LaunchError(L("Could not save as \(name)", "無法存成 \(name)"))
    }
}
