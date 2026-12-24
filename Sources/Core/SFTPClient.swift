import Foundation

/// A path as the server sees it. Kept as bytes, because names need not be valid UTF-8.
struct RemotePath: Hashable {
    var bytes: [UInt8]

    init(_ text: String) { bytes = Array(text.utf8) }
    init(bytes: [UInt8]) { self.bytes = bytes }

    var display: String { String(decoding: bytes, as: UTF8.self) }
    var name: String { String(decoding: bytes.split(separator: 0x2F).last ?? [0x2F], as: UTF8.self) }
    var lastBytes: [UInt8] { Array(bytes.split(separator: 0x2F).last ?? []) }
    var isRoot: Bool { bytes == [0x2F] }

    /// Assumes an absolute path without a trailing slash, which is what REALPATH returns.
    var parent: RemotePath {
        guard let slash = bytes.lastIndex(of: 0x2F), slash > 0 else { return RemotePath("/") }
        return RemotePath(bytes: Array(bytes[..<slash]))
    }

    func appending(_ name: [UInt8]) -> RemotePath { RemotePath(bytes: (bytes.last == 0x2F ? bytes : bytes + [0x2F]) + name) }
    func appending(_ name: String) -> RemotePath { appending(Array(name.utf8)) }
}

struct RemoteAttributes: Equatable {
    var size: UInt64?, uid: UInt32?, gid: UInt32?, mode: UInt32?, modified: Date?
    private var type: UInt32 { (mode ?? 0) & 0o170000 }
    var isDirectory: Bool { type == 0o040000 }
    var isSymlink: Bool { type == 0o120000 }
    /// Servers may omit the type; only a known special file is refused.
    /// As `ls` shows it.
    var permissions: String {
        guard let mode else { return "" }
        return (0..<9).map { mode >> (8 - UInt32($0)) & 1 == 0 ? "-" : ["r", "w", "x"][$0 % 3] }.joined()
    }
    var isRegular: Bool { type == 0o100000 || type == 0 }
}

struct RemoteEntry: Identifiable, Hashable {
    let path: RemotePath
    let name: String
    /// Of the target, for a symlink that leads somewhere.
    var attributes: RemoteAttributes
    var isLink = false
    var id: RemotePath { path }
    static func == (a: Self, b: Self) -> Bool { a.path == b.path && a.attributes == b.attributes && a.isLink == b.isLink }
    func hash(into h: inout Hasher) { h.combine(path) }

    /// The server chooses these names, and they become local file names on download.
    static func isSafe(_ name: [UInt8]) -> Bool {
        !name.isEmpty && name != [0x2E] && name != [0x2E, 0x2E] && !name.contains(0x2F) && !name.contains(0)
    }
}

struct SFTPError: LocalizedError, Equatable {
    enum Code: UInt32 { case eof = 1, noSuchFile = 2, permissionDenied = 3, failure = 4, unsupported = 8, disconnected = 1000 }
    var code: UInt32
    var message: String
    var errorDescription: String? {
        switch Code(rawValue: code) {
        case .noSuchFile: return L("No such file or folder", "找不到檔案或資料夾")
        case .permissionDenied: return L("Permission denied", "沒有權限")
        case .unsupported: return L("The server does not support this", "伺服器不支援這個操作")
        case .disconnected: return message
        default: return L("The server reported a failure", "伺服器回報失敗") + (message.isEmpty || message == "Failure" ? "" : ":" + message)
        }
    }
    func has(_ c: Code) -> Bool { code == c.rawValue }
    static func disconnected(_ m: String = L("The SFTP connection was lost", "SFTP 連線已中斷")) -> SFTPError { SFTPError(code: Code.disconnected.rawValue, message: m) }
}

/// SFTP protocol version 3 over a pair of descriptors. Thread-safe: requests from several
/// threads share the connection and replies are matched by id.
final class SFTPClient {
    enum Kind: UInt8 {
        case initialize = 1, version, open, close, read, write, lstat, fstat, setstat, fsetstat, opendir, readdir, remove, mkdir, rmdir
        case realpath = 16, stat, rename
        case status = 101, handle, data, name, attrs, extended = 200
    }

    final class Reply {
        private let done = DispatchSemaphore(value: 0)
        private var result: Result<(Kind, Reader), Error>?
        fileprivate func fulfil(_ r: Result<(Kind, Reader), Error>) { result = r; done.signal() }
        fileprivate func wait() throws -> (Kind, Reader) { done.wait(); defer { done.signal() }; return try result!.get() }
    }

    struct Reader {
        let data: Data
        private(set) var at: Int
        init(_ d: Data) { data = d; at = d.startIndex }
        private mutating func take(_ n: Int) throws -> Data {
            guard n >= 0, data.endIndex - at >= n else { throw SFTPError.disconnected(L("The server sent an invalid reply", "伺服器的回應格式不正確")) }
            defer { at += n }
            return data[at..<at + n]
        }
        mutating func u8() throws -> UInt8 { try take(1).first! }
        mutating func u32() throws -> UInt32 { try take(4).reduce(0) { $0 << 8 | UInt32($1) } }
        mutating func u64() throws -> UInt64 { try take(8).reduce(0) { $0 << 8 | UInt64($1) } }
        mutating func string() throws -> Data { try take(Int(u32())) }
        var isAtEnd: Bool { at >= data.endIndex }

        mutating func attributes() throws -> RemoteAttributes {
            let flags = try u32()
            var a = RemoteAttributes()
            if flags & 1 != 0 { a.size = try u64() }
            if flags & 2 != 0 { a.uid = try u32(); a.gid = try u32() }
            if flags & 4 != 0 { a.mode = try u32() }
            if flags & 8 != 0 { _ = try u32(); a.modified = Date(timeIntervalSince1970: TimeInterval(try u32())) }
            if flags & 0x8000_0000 != 0 { for _ in 0..<(try u32()) { _ = try string(); _ = try string() } }
            return a
        }
    }

    struct Writer {
        var data = Data()
        mutating func u8(_ v: UInt8) { data.append(v) }
        mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
        mutating func u64(_ v: UInt64) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
        mutating func string(_ v: Data) { u32(UInt32(v.count)); data.append(v) }
        mutating func string(_ v: [UInt8]) { u32(UInt32(v.count)); data.append(contentsOf: v) }
        mutating func string(_ v: RemotePath) { string(v.bytes) }
        mutating func mode(_ m: UInt32?) { if let m { u32(4); u32(m) } else { u32(0) } }
    }

    static let chunk = 32_768 // the size every server must accept

    private let input: Int32
    private var output: Int32
    private let lock = NSLock(), writeLock = NSLock()
    private var pending: [UInt32: Reply] = [:]
    private var nextID: UInt32 = 0
    private var failure: Error?
    private let version = Reply()
    private(set) var extensions = Set<String>()
    /// Called once, on the reader's thread, when the connection ends.
    private let onEnd: () -> Void

    /// Takes ownership of both descriptors.
    init(input: Int32, output: Int32, onEnd: @escaping () -> Void = {}) { self.input = input; self.output = output; self.onEnd = onEnd }

    /// Blocks until the server answers, which includes the time to log in.
    func start() throws {
        Thread.detachNewThread { [self] in
            do { while true { try receive() } } catch { end(error) }
        }
        var w = Writer()
        w.u32(5); w.u8(Kind.initialize.rawValue); w.u32(3)
        write(w.data)
        var (_, r) = try version.wait()
        guard try r.u32() >= 3 else { throw SFTPError.disconnected(L("The server's SFTP version is too old", "伺服器的 SFTP 版本太舊")) }
        while !r.isAtEnd { extensions.insert(String(decoding: try r.string(), as: UTF8.self)); _ = try r.string() }
    }

    private func end(_ error: Error) {
        lock.lock()
        failure = error
        let waiting = pending
        pending = [:]
        lock.unlock()
        version.fulfil(.failure(error))
        waiting.values.forEach { $0.fulfil(.failure(error)) }
        writeLock.lock()
        Darwin.close(output); output = -1
        writeLock.unlock()
        Darwin.close(input)
        onEnd()
    }

    private func readExactly(_ n: Int) throws -> Data {
        var d = Data(count: n), got = 0
        while got < n {
            let r = d.withUnsafeMutableBytes { Darwin.read(input, $0.baseAddress! + got, n - got) }
            if r > 0 { got += r } else if r == 0 || errno != EINTR { throw SFTPError.disconnected() }
        }
        return d
    }

    private func receive() throws {
        var header = Reader(try readExactly(5))
        let length = Int(try header.u32())
        guard length >= 1, length <= 1 << 20, let kind = Kind(rawValue: try header.u8()) else {
            // Usually a login script on the server that prints text.
            throw SFTPError.disconnected(L("The server did not reply with SFTP data. A startup file such as .bashrc on the remote host may be printing text", "伺服器傳回的不是 SFTP 資料,可能是遠端的 .bashrc 等啟動檔印出了文字"))
        }
        var r = Reader(try readExactly(length - 1))
        if kind == .version { version.fulfil(.success((kind, r))); return }
        let id = try r.u32()
        lock.lock()
        let reply = pending.removeValue(forKey: id)
        lock.unlock()
        reply?.fulfil(.success((kind, r)))
    }

    private func write(_ d: Data) {
        writeLock.lock(); defer { writeLock.unlock() }
        var sent = 0
        while output >= 0, sent < d.count {
            let n = d.withUnsafeBytes { Darwin.write(output, $0.baseAddress! + sent, $0.count - sent) }
            // On failure the reader sees the end of the stream and fails every request.
            if n > 0 { sent += n } else if errno != EINTR { return }
        }
    }

    func send(_ kind: Kind, _ body: (inout Writer) -> Void) -> Reply {
        let reply = Reply()
        lock.lock()
        if let failure { lock.unlock(); reply.fulfil(.failure(failure)); return reply }
        nextID &+= 1
        let id = nextID
        pending[id] = reply
        lock.unlock()
        var w = Writer()
        w.u32(0); w.u8(kind.rawValue); w.u32(id)
        body(&w)
        withUnsafeBytes(of: UInt32(w.data.count - 4).bigEndian) { w.data.replaceSubrange(0..<4, with: $0) }
        write(w.data)
        return reply
    }

    // MARK: Replies

    private func expect(_ reply: Reply, _ wanted: Kind) throws -> Reader {
        var (kind, r) = try reply.wait()
        if kind == wanted && kind != .status { return r }
        guard kind == .status else { throw SFTPError.disconnected(L("The server sent an invalid reply", "伺服器的回應格式不正確")) }
        let code = try r.u32()
        if code == 0 && wanted == .status { return r }
        throw SFTPError(code: code, message: r.isAtEnd ? "" : String(decoding: try r.string(), as: UTF8.self))
    }

    func finish(_ reply: Reply) throws { _ = try expect(reply, .status) }

    /// nil at the end of the file.
    func data(_ reply: Reply) throws -> Data? {
        do { var r = try expect(reply, .data); return try r.string() }
        catch let e as SFTPError where e.has(.eof) { return nil }
    }

    // MARK: Operations

    func realpath(_ p: RemotePath) throws -> RemotePath {
        var r = try expect(send(.realpath) { $0.string(p) }, .name)
        guard try r.u32() > 0 else { throw SFTPError(code: 2, message: "") }
        return RemotePath(bytes: Array(try r.string()))
    }

    func stat(_ p: RemotePath) throws -> RemoteAttributes { var r = try expect(send(.stat) { $0.string(p) }, .attrs); return try r.attributes() }
    func fstat(_ h: Data) throws -> RemoteAttributes { var r = try expect(send(.fstat) { $0.string(h) }, .attrs); return try r.attributes() }
    func lstat(_ p: RemotePath) throws -> RemoteAttributes { var r = try expect(send(.lstat) { $0.string(p) }, .attrs); return try r.attributes() }
    func rmdir(_ p: RemotePath) throws { try finish(send(.rmdir) { $0.string(p) }) }
    func chmod(_ p: RemotePath, _ mode: UInt32) throws { try finish(send(.setstat) { $0.string(p); $0.mode(mode) }) }
    func mkdir(_ p: RemotePath) throws { try finish(send(.mkdir) { $0.string(p); $0.u32(0) }) }
    func remove(_ p: RemotePath) throws { try finish(send(.remove) { $0.string(p) }) }
    func chmod(_ h: Data, _ mode: UInt32) throws { try finish(send(.fsetstat) { $0.string(h); $0.mode(mode) }) }
    /// Fails if the target exists.
    func rename(_ a: RemotePath, to b: RemotePath) throws { try finish(send(.rename) { $0.string(a); $0.string(b) }) }

    static let posixRename = "posix-rename@openssh.com"
    func replace(_ b: RemotePath, with a: RemotePath) throws {
        try finish(send(.extended) { $0.string(Array(Self.posixRename.utf8)); $0.string(a); $0.string(b) })
    }

    struct OpenFlags: OptionSet { let rawValue: UInt32
        static let read = Self(rawValue: 1), write = Self(rawValue: 2), create = Self(rawValue: 8), truncate = Self(rawValue: 16), exclusive = Self(rawValue: 32)
    }

    func open(_ p: RemotePath, _ flags: OpenFlags, mode: UInt32? = nil) throws -> Data {
        var r = try expect(send(.open) { $0.string(p); $0.u32(flags.rawValue); $0.mode(mode) }, .handle)
        return Data(try r.string())
    }

    func close(_ h: Data) throws { try finish(send(.close) { $0.string(h) }) }

    func list(_ directory: RemotePath, resolvingLinks: Bool = true) throws -> [RemoteEntry] {
        var opened = try expect(send(.opendir) { $0.string(directory) }, .handle)
        let handle = Data(try opened.string())
        defer { _ = send(.close) { $0.string(handle) } }
        var entries: [RemoteEntry] = []
        while true {
            var r: Reader
            do { r = try expect(send(.readdir) { $0.string(handle) }, .name) } catch let e as SFTPError where e.has(.eof) { break }
            for _ in 0..<(try r.u32()) {
                let name = Array(try r.string())
                _ = try r.string() // the `ls -l` form
                let a = try r.attributes()
                guard RemoteEntry.isSafe(name) else { continue }
                entries.append(RemoteEntry(path: directory.appending(name), name: String(decoding: name, as: UTF8.self), attributes: a, isLink: a.isSymlink))
            }
        }
        guard resolvingLinks else { return entries }
        // Resolve all links in one round trip.
        let links = entries.indices.filter { entries[$0].isLink }.map { i in (i, send(.stat) { $0.string(entries[i].path) }) }
        for (i, reply) in links {
            if var r = try? expect(reply, .attrs), let a = try? r.attributes() { entries[i].attributes = a }
        }
        return entries
    }
}
