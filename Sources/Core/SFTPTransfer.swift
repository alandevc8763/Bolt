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

/// One file of a transfer. It remembers how far it got, so it can go on over a new connection.
final class TransferJob {
    struct Stamp: Equatable {
        var size: UInt64?, modified: Date?
        init(_ a: RemoteAttributes?) { size = a?.size; modified = a?.modified }
        init(_ s: Darwin.stat) { size = UInt64(s.st_size); modified = Date(timeIntervalSince1970: TimeInterval(s.st_mtimespec.tv_sec) + TimeInterval(s.st_mtimespec.tv_nsec) / 1e9) }
        /// Without both, nobody can tell whether the source is still the same file.
        func isSame(as o: Stamp) -> Bool { size != nil && modified != nil && self == o }
    }
    struct Part {
        enum Place { case local(URL), remote(RemotePath) }
        let place: Place, source: Stamp
        /// False when an existing file is being written directly.
        var isTemporary = true
        /// Everything before this offset has arrived.
        var done: UInt64 = 0
    }

    let name: String, size: UInt64
    private let work: (SFTPTransfer, TransferJob) throws -> Void
    private let lock = NSLock()
    private var storedPart: Part?, finished = false

    init(name: String, size: UInt64, work: @escaping (SFTPTransfer, TransferJob) throws -> Void) { self.name = name; self.size = size; self.work = work }

    var part: Part? { get { lock.lock(); defer { lock.unlock() }; return storedPart } set { lock.lock(); storedPart = newValue; lock.unlock() } }
    var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return finished }
    func advance(_ n: Int) { lock.lock(); storedPart?.done += UInt64(n); lock.unlock() }
    fileprivate func run(_ t: SFTPTransfer) throws { try work(t, self); lock.lock(); finished = true; storedPart = nil; lock.unlock() }

    /// Removes what was copied so far. A remote part can only be removed while connected.
    func discard(_ client: SFTPClient?) {
        lock.lock(); let p = storedPart; storedPart = nil; lock.unlock()
        guard let p, p.isTemporary else { return }
        switch p.place {
        case .local(let url): unlink(url.path)
        case .remote(let path): if let client { _ = client.send(.remove) { $0.string(path) } }
        }
    }
}

/// The files of one transfer, kept after it stops so that the rest can be copied later.
final class TransferBatch {
    private let lock = NSLock()
    private var jobs: [TransferJob] = [], urls: [URL] = [], problems: [String] = []

    var remaining: [TransferJob] { lock.lock(); defer { lock.unlock() }; return jobs.filter { !$0.isFinished } }
    /// Some file can go on from the middle.
    var isPartial: Bool { remaining.contains { $0.part != nil } }
    var created: [URL] { lock.lock(); defer { lock.unlock() }; return urls }
    fileprivate var planFailures: [String] { lock.lock(); defer { lock.unlock() }; return problems }
    fileprivate func add(_ url: URL) { lock.lock(); urls.append(url); lock.unlock() }
    fileprivate func start(_ j: [TransferJob], problems p: [String]) { lock.lock(); jobs = j; problems = p; lock.unlock() }
    func discard(_ client: SFTPClient? = nil) { remaining.forEach { $0.discard(client) } }
}

/// Copies files and folders. One failed file does not stop the others.
struct SFTPTransfer {
    let client: SFTPClient
    /// Where files come from when copying between two servers.
    var source: SFTPClient?
    let progress: TransferProgress
    var batch = TransferBatch()
    /// Requests in flight per file. Without this, speed is one chunk per round trip.
    private static let window = 64
    private static let parallelFiles = 6
    /// Guards against a folder being copied into itself under another name.
    private static let maxDepth = 100

    private static func temporaryName() -> String { ".bolt-part-" + UUID().uuidString.prefix(8) }
    /// After these, what has been copied is still good.
    private static func canResume(_ e: Error) -> Bool { e is CancellationError || (e as? SFTPError)?.has(.disconnected) == true }

    /// Reads a remote file in order, with many requests under way.
    private struct RemoteReader {
        let client: SFTPClient, handle: Data
        var next: UInt64
        private var inFlight: [(offset: UInt64, length: Int, reply: SFTPClient.Reply)] = []
        private var width = 2, ended = false

        init(_ client: SFTPClient, _ handle: Data, from offset: UInt64) { self.client = client; self.handle = handle; next = offset }

        private func request(_ offset: UInt64, _ length: Int) -> (UInt64, Int, SFTPClient.Reply) {
            (offset, length, client.send(.read) { $0.string(handle); $0.u64(offset); $0.u32(UInt32(length)) })
        }

        /// nil at the end. Goes on until the server says so; the listed size is wrong for /proc and growing logs.
        mutating func read() throws -> Data? {
            guard !ended else { return nil }
            // Start small, so that small files do not cost a window of useless requests.
            while inFlight.count < width { inFlight.append(request(next, SFTPClient.chunk)); next += UInt64(SFTPClient.chunk) }
            width = min(width * 2, SFTPTransfer.window)
            let (offset, length, reply) = inFlight.removeFirst()
            guard let d = try client.data(reply), !d.isEmpty else { ended = true; inFlight = []; return nil }
            guard d.count <= length else { throw SFTPError.disconnected(L("The server sent an invalid reply", "伺服器的回應格式不正確")) }
            // A short read is not the end.
            if d.count < length { inFlight.insert(request(offset + UInt64(d.count), length - d.count), at: 0) }
            return d
        }
    }

    // MARK: Download

    /// Copies into a local folder. Existing files are never replaced: "a.txt" becomes "a 2.txt".
    /// Returns the created items.
    func download(_ entries: [RemoteEntry], to folder: URL) throws -> [URL] {
        var jobs: [TransferJob] = []
        for e in entries {
            try progress.check()
            if e.attributes.isDirectory {
                do {
                    let root = try Self.makeFolder(e.name, in: folder)
                    batch.add(root)
                    try plan(e.path, into: root, label: e.name, &jobs)
                } catch let error as SFTPError where !error.has(.disconnected) { progress.fail(e.name, error) }
            } else {
                add(e, into: folder, label: e.name, isTop: true, &jobs)
            }
        }
        try start(jobs)
        return batch.created
    }

    private func plan(_ directory: RemotePath, into folder: URL, label: String, _ jobs: inout [TransferJob]) throws {
        for e in try client.list(directory) {
            try progress.check()
            let name = label + "/" + e.name
            if e.attributes.isDirectory {
                // A link to a folder can point back up and never end.
                guard !e.isLink else { progress.fail(name, Self.linkToFolder); continue }
                do { try plan(e.path, into: Self.makeFolder(e.name, in: folder), label: name, &jobs) }
                catch let error as SFTPError where !error.has(.disconnected) { progress.fail(name, error) }
            } else { add(e, into: folder, label: name, isTop: false, &jobs) }
        }
    }

    private static var linkToFolder: LaunchError { LaunchError(L("skipped, link to a folder", "略過連到資料夾的捷徑")) }

    /// Opening a named pipe or device could block the server for good.
    private func isCopyable(_ e: RemoteEntry, _ label: String) -> Bool {
        guard !e.attributes.isRegular else { return true }
        progress.fail(label, LaunchError(e.attributes.isSymlink ? L("the link points to a missing file", "捷徑指向的檔案不存在") : L("skipped, not a regular file", "不是一般檔案,已略過")))
        return false
    }

    private func add(_ e: RemoteEntry, into folder: URL, label: String, isTop: Bool, _ jobs: inout [TransferJob]) {
        guard isCopyable(e, label) else { return }
        jobs.append(TransferJob(name: label, size: e.attributes.size ?? 0) { t, job in
            let url = try t.download(e, into: folder, job)
            if isTop { t.batch.add(url) }
        })
    }

    private func download(_ e: RemoteEntry, into folder: URL, _ job: TransferJob) throws -> URL {
        let handle = try client.open(e.path, .read)
        defer { _ = client.send(.close) { $0.string(handle) } }
        let stamp = TransferJob.Stamp(try? client.fstat(handle))
        var fd: Int32 = -1, part = folder.appendingPathComponent(Self.temporaryName())
        if let p = job.part, case .local(let url) = p.place, p.source.isSame(as: stamp) {
            fd = Darwin.open(url.path, O_WRONLY | O_CLOEXEC | O_NOFOLLOW)
            if fd >= 0, lseek(fd, 0, SEEK_END) >= off_t(p.done), ftruncate(fd, off_t(p.done)) == 0 { part = url }
            else if fd >= 0 { Darwin.close(fd); fd = -1 }
        }
        if fd < 0 {
            job.discard(nil)
            fd = Darwin.open(part.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t((e.attributes.mode ?? 0o644) & 0o777 | 0o600))
            guard fd >= 0 else { throw Self.posix(L("Could not write to \(folder.path)", "無法寫入 \(folder.path)")) }
            job.part = TransferJob.Part(place: .local(part), source: stamp)
        }
        defer { Darwin.close(fd) }
        do {
            var offset = job.part?.done ?? 0
            progress.update { $0.bytes += offset }
            var reader = RemoteReader(client, handle, from: offset)
            while let d = try reader.read() {
                try Self.writeAll(fd, d, at: offset)
                offset += UInt64(d.count)
                job.advance(d.count)
                progress.update { $0.bytes += UInt64(d.count) }
                try progress.check()
            }
            return try Self.place(part, as: e.name, in: folder)
        } catch {
            if !Self.canResume(error) || job.part?.done == 0 { job.discard(nil) }
            throw error
        }
    }

    // MARK: Upload

    /// `replacing` holds the top-level names that may overwrite, or merge into, what is there.
    func upload(_ files: [URL], to directory: RemotePath, replacing: Set<String>) throws {
        var jobs: [TransferJob] = []
        for f in files { try plan(f, to: directory, label: Self.remoteName(f), replace: replacing.contains(Self.remoteName(f)), &jobs) }
        try start(jobs)
    }

    /// Writes one local file over a remote one, or creates it.
    func replace(_ target: RemotePath, with url: URL) throws {
        var info = Darwin.stat()
        guard fstatat(AT_FDCWD, url.path, &info, 0) == 0 else { throw Self.posix(L("Could not read", "無法讀取")) }
        try upload(url, to: target, mode: 0o644, replace: true, TransferJob(name: target.name, size: UInt64(info.st_size)) { _, _ in })
    }

    /// macOS may store accents decomposed; servers expect them composed.
    static func remoteName(_ url: URL) -> String { url.lastPathComponent.precomposedStringWithCanonicalMapping }

    private func makeRemoteFolder(_ target: RemotePath, replace: Bool) throws {
        do { try client.mkdir(target) } catch let e as SFTPError where !e.has(.disconnected) {
            guard replace, (try? client.stat(target))?.isDirectory == true else { throw e }
        }
    }

    /// Lets one unreadable item fail without stopping the rest.
    private func noting(_ label: String, _ work: () throws -> Void) throws {
        do { try work() } catch let e as SFTPError where e.has(.disconnected) { throw e }
        catch is CancellationError { throw CancellationError() }
        catch { progress.fail(label, error) }
    }

    private func plan(_ url: URL, to directory: RemotePath, label: String, replace: Bool, _ jobs: inout [TransferJob]) throws {
        try progress.check()
        let target = directory.appending(Self.remoteName(url))
        try noting(label) {
            var link = Darwin.stat(), info = Darwin.stat()
            guard lstat(url.path, &link) == 0, fstatat(AT_FDCWD, url.path, &info, 0) == 0 else { throw Self.posix(L("Could not read", "無法讀取")) }
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                let mode = UInt32(info.st_mode) & 0o777
                jobs.append(TransferJob(name: label, size: UInt64(info.st_size)) { t, job in try t.upload(url, to: target, mode: mode, replace: replace, job) })
            case S_IFDIR:
                if link.st_mode & S_IFMT == S_IFLNK { throw Self.linkToFolder }
                try makeRemoteFolder(target, replace: replace)
                for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                    try plan(child, to: target, label: label + "/" + child.lastPathComponent, replace: replace, &jobs)
                }
            default: throw LaunchError(L("skipped, not a regular file", "不是一般檔案,已略過"))
            }
        }
    }

    private func upload(_ url: URL, to target: RemotePath, mode: UInt32, replace: Bool, _ job: TransferJob) throws {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw Self.posix(L("Could not read", "無法讀取")) }
        defer { Darwin.close(fd) }
        var info = Darwin.stat()
        fstat(fd, &info)
        try write(to: target, mode: mode, replace: replace, stamp: .init(info), job) { offset in
            lseek(fd, off_t(offset), SEEK_SET)
            return {
                var buffer = [UInt8](repeating: 0, count: SFTPClient.chunk)
                while true {
                    let n = Darwin.read(fd, &buffer, buffer.count)
                    if n >= 0 { return n == 0 ? nil : Data(buffer[0..<n]) }
                    if errno != EINTR { throw Self.posix(L("Could not read", "無法讀取")) }
                }
            }
        }
    }

    // MARK: Server to server

    /// Copies from `source` to `client`. The data passes through this Mac but is not stored on it.
    func copy(_ entries: [RemoteEntry], to directory: RemotePath, replacing: Set<String>) throws {
        guard let source else { return }
        var jobs: [TransferJob] = []
        for e in entries {
            // Both ends may be the same server.
            if source === client, e.attributes.isDirectory, (directory.bytes + [0x2F]).starts(with: e.path.bytes + [0x2F]) {
                progress.fail(e.name, LaunchError(L("a folder cannot be copied into itself", "不能把資料夾複製到它自己裡面"))); continue
            }
            if source === client, directory == e.path.parent { progress.fail(e.name, LaunchError(L("it is already in this folder", "已經在這個資料夾裡"))); continue }
            try plan(e, from: source, to: directory, label: e.name, replace: replacing.contains(e.name), depth: 0, &jobs)
        }
        try start(jobs)
    }

    private func plan(_ e: RemoteEntry, from source: SFTPClient, to directory: RemotePath, label: String, replace: Bool, depth: Int, _ jobs: inout [TransferJob]) throws {
        try progress.check()
        let target = directory.appending(e.path.lastBytes)
        try noting(label) {
            if e.attributes.isDirectory {
                guard !e.isLink || depth == 0 else { throw Self.linkToFolder }
                guard depth < Self.maxDepth else { throw LaunchError(L("the folders are nested too deeply", "資料夾的層數太多")) }
                let children = try source.list(e.path)
                try makeRemoteFolder(target, replace: replace)
                for c in children { try plan(c, from: source, to: target, label: label + "/" + c.name, replace: replace, depth: depth + 1, &jobs) }
            } else if isCopyable(e, label) {
                jobs.append(TransferJob(name: label, size: e.attributes.size ?? 0) { t, job in
                    guard let source = t.source else { return }
                    let handle = try source.open(e.path, .read)
                    defer { _ = source.send(.close) { $0.string(handle) } }
                    try t.write(to: target, mode: (e.attributes.mode ?? 0o644) & 0o777, replace: replace, stamp: .init(try? source.fstat(handle)), job) { offset in
                        var reader = RemoteReader(source, handle, from: offset)
                        return { try reader.read() }
                    }
                })
            }
        }
    }

    // MARK: Writing to the server

    /// Writes to a temporary file next to the target and renames it at the end, so an
    /// interrupted upload leaves the old file whole. `reader` returns chunks from an offset on.
    private func write(to target: RemotePath, mode: UInt32, replace: Bool, stamp: TransferJob.Stamp, _ job: TransferJob,
                       reader: (UInt64) throws -> () throws -> Data?) throws {
        // Through a link, so the link itself survives.
        let old = replace ? try? client.stat(target) : nil
        let real = old == nil ? target : (try? client.realpath(target)) ?? target
        if old?.isDirectory == true { throw LaunchError(L("the server has a folder with this name", "遠端已有同名的資料夾")) }
        var handle: Data?
        if let p = job.part, case .remote(let path) = p.place, p.source.isSame(as: stamp), let h = try? client.open(path, .write) {
            if let size = try? client.fstat(h).size, size >= p.done { handle = h } else { try? client.close(h) }
        }
        if handle == nil {
            job.discard(client)
            let part = real.parent.appending(Self.temporaryName())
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
                    job.part = .init(place: .remote(part), source: stamp)
                } catch let e as SFTPError where old != nil && !e.has(.disconnected) {
                    if let h = handle { try? client.close(h); try? client.remove(part); handle = nil }
                }
            }
        }
        if handle == nil {
            handle = try client.open(real, [.write, .truncate])
            job.part = .init(place: .remote(real), source: stamp, isTemporary: false)
        }
        guard let h = handle, let part = job.part, case .remote(let path) = part.place else { return }
        do {
            progress.update { $0.bytes += part.done }
            try send(try reader(part.done), to: h, from: part.done, job)
            try client.close(h)
            if part.isTemporary { if old == nil { try client.rename(path, to: real) } else { try client.replace(real, with: path) } }
        } catch {
            _ = client.send(.close) { $0.string(h) }
            if !Self.canResume(error) || job.part?.done == 0 { job.discard(client) }
            if part.isTemporary {
                if old == nil, (error as? SFTPError)?.has(.failure) == true, (try? client.stat(target)) != nil { throw LaunchError(L("a file with this name exists and was not overwritten", "遠端已有同名檔案,沒有覆蓋")) }
                throw error
            }
            let text = L("\(error is CancellationError ? "Cancelled" : error.localizedDescription) (the remote file may be incomplete)", "\(error is CancellationError ? "已取消" : error.localizedDescription)(遠端的檔案可能不完整)")
            if (error as? SFTPError)?.has(.disconnected) == true { throw SFTPError.disconnected(text) }
            throw LaunchError(text)
        }
    }

    private func send(_ read: () throws -> Data?, to handle: Data, from start: UInt64, _ job: TransferJob) throws {
        var inFlight: [(Int, SFTPClient.Reply)] = [], offset = start, ended = false
        while true {
            try progress.check()
            while !ended, inFlight.count < Self.window {
                guard let d = try read() else { ended = true; break }
                inFlight.append((d.count, client.send(.write) { $0.string(handle); $0.u64(offset); $0.string(d) }))
                offset += UInt64(d.count)
            }
            guard !inFlight.isEmpty else { return }
            let (n, reply) = inFlight.removeFirst()
            try client.finish(reply)
            job.advance(n)
            progress.update { $0.bytes += UInt64(n) }
        }
    }

    // MARK: Delete

    /// Deletes files and whole folders. Links are removed, never followed.
    func delete(_ entries: [RemoteEntry]) throws {
        progress.update { $0.totalFiles = entries.count }
        _ = try delete(entries, label: "") { try client.lstat($0.path).isDirectory } // the listing may be old
    }

    /// False if something was left behind.
    private func delete(_ entries: [RemoteEntry], label: String, isFolder: (RemoteEntry) throws -> Bool) throws -> Bool {
        var complete = true, inFlight: [(String, SFTPClient.Reply)] = []
        func settle() throws {
            let (name, reply) = inFlight.removeFirst()
            let before = progress.snapshot.failures.count
            try noting(name) { try client.finish(reply); progress.update { $0.files += 1 } }
            if progress.snapshot.failures.count > before { complete = false }
        }
        for e in entries {
            try progress.check()
            let name = label + e.name
            var folder = false, known = false
            try noting(name) { folder = try isFolder(e); known = true }
            guard known else { complete = false; continue }
            if folder {
                var empty = false
                try noting(name) {
                    let children = try client.list(e.path, resolvingLinks: false)
                    progress.update { $0.totalFiles += children.count }
                    empty = try delete(children, label: name + "/") { $0.attributes.isDirectory && !$0.isLink }
                    if empty { empty = false; try client.rmdir(e.path); empty = true; progress.update { $0.files += 1 } }
                }
                if !empty { complete = false }
            } else {
                inFlight.append((name, client.send(.remove) { $0.string(e.path) }))
                if inFlight.count >= Self.window { try settle() }
            }
        }
        while !inFlight.isEmpty { try settle() }
        return complete
    }

    // MARK: Shared

    /// Copies what an earlier transfer with the same batch left undone.
    func resume() throws {
        progress.update { [batch] in $0.failures = batch.planFailures }
        try run(batch.remaining)
    }

    private func start(_ jobs: [TransferJob]) throws {
        batch.start(jobs, problems: progress.snapshot.failures)
        try run(jobs)
    }

    private func run(_ jobs: [TransferJob]) throws {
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
                        try job.run(self)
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

    static func posix(_ what: String) -> LaunchError { LaunchError("\(what)\(L(": ", ":"))\(String(cString: strerror(errno)))") }

    static func writeAll(_ fd: Int32, _ d: Data, at offset: UInt64) throws {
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

    static func makeFolder(_ name: String, in folder: URL) throws -> URL {
        for n in candidates(name) {
            let url = folder.appendingPathComponent(n, isDirectory: true)
            if Darwin.mkdir(url.path, 0o755) == 0 { return url }
            if errno != EEXIST { throw posix(L("Could not create the folder", "無法建立資料夾")) }
        }
        throw LaunchError(L("Could not create the folder \(name)", "無法建立資料夾 \(name)"))
    }

    static func place(_ part: URL, as name: String, in folder: URL) throws -> URL {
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
