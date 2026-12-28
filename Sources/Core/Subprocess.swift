import Foundation

enum Subprocess {
    /// Starts a program in its own process group, so that killing the group also ends
    /// whatever it started. Only the given descriptors are inherited. nil input is /dev/null.
    static func spawn(_ program: String, _ argv: [String], _ env: [String: String], input: Int32? = nil, output: Int32, error: Int32, folder: String? = nil) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions); posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        if let input { posix_spawn_file_actions_adddup2(&actions, input, 0) }
        else { posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0) }
        posix_spawn_file_actions_adddup2(&actions, output, 1)
        posix_spawn_file_actions_adddup2(&actions, error, 2)
        posix_spawn_file_actions_addchdir_np(&actions, folder ?? NSHomeDirectory())
        posix_spawnattr_setpgroup(&attributes, 0)
        var defaults = sigset_t(), none = sigset_t()
        sigfillset(&defaults); sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        var args = argv.map { strdup($0) } + [nil], vars = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { args.forEach { free($0) }; vars.forEach { free($0) } }
        var pid: pid_t = 0
        let code = posix_spawn(&pid, program, &actions, &attributes, &args, &vars)
        guard code == 0 else { throw LaunchError(L("Could not run \(program): \(String(cString: strerror(code)))", "無法執行 \(program):\(String(cString: strerror(code)))")) }
        return pid
    }

    /// A pipe that other child processes do not inherit and that never raises SIGPIPE.
    static func pipe() throws -> (read: Int32, write: Int32) {
        var fds: [Int32] = [0, 0]
        guard Darwin.pipe(&fds) == 0 else { throw LaunchError(L("Could not create a pipe: \(String(cString: strerror(errno)))", "無法建立管線:\(String(cString: strerror(errno)))")) }
        fds.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
        _ = fcntl(fds[1], F_SETNOSIGPIPE, 1)
        return (fds[0], fds[1])
    }
}

/// A Unix socket in a private folder, over which helper programs send one JSON object per
/// line and get one back.
final class RequestServer {
    let path: String
    private let folder: URL
    private let listener: Int32
    private let lock = NSLock()
    private var closed = false

    /// `answer` runs on a separate thread for each connection.
    init(answer: @escaping ([String: Any]?) -> [String: Any]) throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("bolt-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        path = folder.appendingPathComponent("s").path
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var bound: Int32 = -1
        if bytes.count < MemoryLayout.size(ofValue: address.sun_path) {
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
            bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
        }
        guard listener >= 0, bound == 0, listen(listener, 16) == 0 else {
            if listener >= 0 { Darwin.close(listener) }
            try? FileManager.default.removeItem(at: folder)
            throw LaunchError(L("Could not create a local socket: \(String(cString: strerror(errno)))", "無法建立本機通道:\(String(cString: strerror(errno)))"))
        }
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
        Thread.detachNewThread { [listener, weak self] in
            while true {
                var p = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
                let ready = poll(&p, 1, 200)
                guard let self, !self.isClosed else { break }
                guard ready > 0 else { continue }
                let fd = accept(listener, nil, nil)
                if fd >= 0 { Thread.detachNewThread { Self.serve(fd, answer) } }
            }
            Darwin.close(listener)
        }
    }

    private var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closed }

    func close() {
        lock.lock(); closed = true; lock.unlock()
        try? FileManager.default.removeItem(at: folder)
    }

    private static func serve(_ fd: Int32, _ answer: ([String: Any]?) -> [String: Any]) {
        defer { Darwin.close(fd) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        var pending = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n < 0 && errno == EINTR { continue }
            guard n > 0, pending.count < 16 << 20 else { return }
            pending.append(contentsOf: buffer[0..<n])
            while let nl = pending.firstIndex(of: 10) {
                let line = Data(pending[pending.startIndex..<nl])
                pending = Data(pending[(nl + 1)...])
                let request = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
                var reply = (try? JSONSerialization.data(withJSONObject: answer(request))) ?? Data(#"{"error":"internal error"}"#.utf8)
                reply.append(10)
                var sent = 0
                while sent < reply.count {
                    let w = reply.withUnsafeBytes { write(fd, $0.baseAddress! + sent, $0.count - sent) }
                    if w > 0 { sent += w } else if errno != EINTR { return }
                }
            }
        }
    }
}
