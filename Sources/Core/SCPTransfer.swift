import Foundation

/// The old scp protocol, for servers without SFTP. It cannot list folders, and every
/// transfer is its own connection to an `scp` started on the server.
struct SCPTransfer {
    /// From and to the server. The caller closes them.
    let input: Int32, output: Int32
    let progress: TransferProgress
    private static let invalid = SFTPError.disconnected(L("The server did not reply as scp. A startup file such as .bashrc on the remote host may be printing text", "伺服器的回應不是 scp 的格式,可能是遠端的 .bashrc 等啟動檔印出了文字"))

    // MARK: Upload

    /// The server must be running `scp -r -t <folder>`. Existing files are overwritten in place.
    func upload(_ files: [URL]) throws {
        progress.update { $0.totalBytes = files.reduce(0) { $0 + Self.size($1) } }
        try acknowledged()
        for f in files { try upload(f, label: f.lastPathComponent) }
    }

    private static func size(_ url: URL) -> UInt64 {
        var info = Darwin.stat()
        guard lstat(url.path, &info) == 0 else { return 0 }
        guard info.st_mode & S_IFMT == S_IFDIR else { return UInt64(max(0, info.st_size)) }
        return ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []).reduce(0) { $0 + size($1) }
    }

    /// Problems with one file are noted; only a broken connection ends the transfer.
    private func upload(_ url: URL, label: String) throws {
        try progress.check()
        let name = SFTPTransfer.remoteName(url)
        var link = Darwin.stat(), info = Darwin.stat()
        guard !name.contains(where: \.isNewline) else { progress.fail(label, LaunchError(L("the name contains a line break", "名稱含有換行"))); return }
        guard lstat(url.path, &link) == 0, fstatat(AT_FDCWD, url.path, &info, 0) == 0 else { progress.fail(label, SFTPTransfer.posix(L("Could not read", "無法讀取"))); return }
        let mode = String(format: "%04o", Int(info.st_mode & 0o777))
        switch info.st_mode & S_IFMT {
        case S_IFDIR where link.st_mode & S_IFMT == S_IFLNK: progress.fail(label, LaunchError(L("skipped, link to a folder", "略過連到資料夾的捷徑")))
        case S_IFDIR:
            let children: [URL]
            do { children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) } catch { progress.fail(label, error); return }
            guard try accepted(label, "D\(mode) 0 \(name)\n") else { return }
            for c in children { try upload(c, label: label + "/" + c.lastPathComponent) }
            _ = try accepted(label, "E\n")
        case S_IFREG:
            let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
            guard fd >= 0 else { progress.fail(label, SFTPTransfer.posix(L("Could not read", "無法讀取"))); return }
            defer { Darwin.close(fd) }
            fstat(fd, &info)
            progress.update { $0.totalFiles += 1 }
            guard try accepted(label, "C\(mode) \(info.st_size) \(name)\n") else { return }
            // The server expects exactly the announced size, whatever happens to the file meanwhile.
            var left = Int(info.st_size), buffer = [UInt8](repeating: 0, count: 65_536), short = false
            while left > 0 {
                try progress.check()
                var n = short ? 0 : Darwin.read(fd, &buffer, min(left, buffer.count))
                if n < 0, errno == EINTR { continue }
                if n <= 0 {
                    if !short { short = true; buffer = [UInt8](repeating: 0, count: buffer.count) }
                    n = min(left, buffer.count)
                }
                try send(Data(buffer[0..<n]))
                left -= n
                progress.update { $0.bytes += UInt64(n) }
            }
            if short { try send(Data([1] + Array("file changed\n".utf8))) } else { try send(Data([0])) }
            let problem = try reply()
            if short { progress.fail(label, LaunchError(L("the file changed while it was being sent", "檔案在傳送途中被更動"))) }
            else if let problem { progress.fail(label, LaunchError(problem)) }
            else { progress.update { $0.files += 1 } }
        default: progress.fail(label, LaunchError(L("skipped, not a regular file", "不是一般檔案,已略過")))
        }
    }

    private func accepted(_ label: String, _ line: String) throws -> Bool {
        try send(Data(line.utf8))
        guard let problem = try reply() else { return true }
        progress.fail(label, LaunchError(problem))
        return false
    }

    private func acknowledged() throws { if let problem = try reply() { throw LaunchError(problem) } }

    /// nil means "go on"; otherwise what the server says is wrong.
    private func reply() throws -> String? {
        switch try byte() {
        case 0: return nil
        case 1: return Self.message(try line())
        case 2: throw LaunchError(Self.message(try line()))
        default: throw Self.invalid
        }
    }

    private static func message(_ s: String) -> String { s.hasPrefix("scp: ") ? String(s.dropFirst(5)) : s }

    // MARK: Download

    /// The server must be running `scp -r -f <path>`. Existing files are never replaced.
    func download(to folder: URL) throws -> [URL] {
        var created: [URL] = [], folders = [folder]
        try send(Data([0]))
        while true {
            try progress.check()
            let kind: UInt8
            do { kind = try byte() } catch let e as SFTPError where e == .disconnected() && folders.count == 1 { break } // the normal end
            let text = try line()
            switch kind {
            case 1: progress.fail(L("Server", "伺服器"), LaunchError(Self.message(text)))
            case 2: throw LaunchError(Self.message(text))
            case UInt8(ascii: "T"): try send(Data([0])) // times; not kept, like the other downloads
            case UInt8(ascii: "E"):
                guard folders.count > 1 else { throw Self.invalid }
                folders.removeLast()
                try send(Data([0]))
            case UInt8(ascii: "C"), UInt8(ascii: "D"):
                // "0644 1234 name". The name comes from the server, so it must not lead elsewhere.
                let f = text.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
                guard f.count == 3, let mode = UInt32(f[0], radix: 8), let size = UInt64(f[1]), size < 1 << 62, RemoteEntry.isSafe(Array(f[2].utf8)) else { throw Self.invalid }
                let name = String(f[2]), url: URL
                if kind == UInt8(ascii: "D") {
                    url = try SFTPTransfer.makeFolder(name, in: folders.last!)
                    if folders.count == 1 { created.append(url) }
                    folders.append(url)
                } else {
                    progress.update { $0.totalFiles += 1; $0.totalBytes += size }
                    guard let saved = try receive(name, size, mode, into: folders.last!) else { try send(Data([0])); continue }
                    url = saved
                    if folders.count == 1 { created.append(url) }
                    progress.update { $0.files += 1 }
                }
                try send(Data([0]))
            default: throw Self.invalid
            }
        }
        return created
    }

    /// nil if the server had trouble reading the file.
    private func receive(_ name: String, _ size: UInt64, _ mode: UInt32, into folder: URL) throws -> URL? {
        let part = folder.appendingPathComponent(".bolt-part-" + UUID().uuidString.prefix(8))
        let fd = Darwin.open(part.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(mode & 0o777 | 0o600))
        guard fd >= 0 else { throw SFTPTransfer.posix(L("Could not write to \(folder.path)", "無法寫入 \(folder.path)")) }
        defer { Darwin.close(fd); unlink(part.path) } // already renamed when it succeeded
        try send(Data([0]))
        var done: UInt64 = 0
        while done < size {
            try progress.check()
            let d = try read(upTo: Int(min(65_536, size - done)))
            try SFTPTransfer.writeAll(fd, d, at: done)
            done += UInt64(d.count)
            progress.update { $0.bytes += UInt64(d.count) }
        }
        if let problem = try reply() { progress.fail(name, LaunchError(problem)); return nil }
        return try SFTPTransfer.place(part, as: name, in: folder)
    }

    // MARK: Bytes

    private func read(upTo n: Int) throws -> Data {
        var buffer = [UInt8](repeating: 0, count: n)
        while true {
            let got = Darwin.read(input, &buffer, n)
            if got > 0 { return Data(buffer[0..<got]) }
            if got == 0 || errno != EINTR { throw progress.isCancelled ? CancellationError() : SFTPError.disconnected() as Error }
        }
    }
    private func byte() throws -> UInt8 { try read(upTo: 1)[0] }

    private func line() throws -> String {
        var bytes: [UInt8] = []
        while true {
            let b = try byte()
            if b == 10 { return String(decoding: bytes, as: UTF8.self) }
            bytes.append(b)
            guard bytes.count < 8192 else { throw Self.invalid }
        }
    }

    private func send(_ d: Data) throws {
        var sent = 0
        while sent < d.count {
            let n = d.withUnsafeBytes { Darwin.write(output, $0.baseAddress! + sent, d.count - sent) }
            if n > 0 { sent += n } else if errno != EINTR { throw progress.isCancelled ? CancellationError() : SFTPError.disconnected() as Error }
        }
    }
}
