import Foundation

/// Apps started from Finder get a bare PATH, so `gcloud` would not be found. This asks
/// the user's login shell for its environment once and reuses it for every session.
final class ShellEnvironment {
    static let shared = ShellEnvironment()

    let shell: String
    private let ready = DispatchGroup()
    private var values: [String: String] = [:]

    init(shell: String? = nil, timeout: TimeInterval = 8) {
        let fallback = getpwuid(getuid()).flatMap { $0.pointee.pw_shell }.map { String(cString: $0) } ?? "/bin/zsh"
        self.shell = shell ?? fallback
        ready.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            values = Self.capture(self.shell, timeout: timeout) ?? ProcessInfo.processInfo.environment
            ready.leave()
        }
    }

    /// Calls back on the main queue once the environment is known.
    func whenReady(_ body: @escaping ([String: String]) -> Void) {
        ready.notify(queue: .main) { body(self.values) }
    }

    func wait() -> [String: String] { ready.wait(); return values }

    static func capture(_ shell: String, timeout: TimeInterval) -> [String: String]? {
        let marker = "__BOLT_ENV__"
        // A file rather than a pipe: background jobs in rc files can hold a pipe open.
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("bolt-env-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: out.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let handle = try? FileHandle(forWritingTo: out) else { return nil }
        defer { try? handle.close(); try? FileManager.default.removeItem(at: out) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-l", "-i", "-c", "printf '%s' \(marker); /usr/bin/env -0"]
        p.standardOutput = handle
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        guard (try? p.run()) != nil else { return nil }
        guard done.wait(timeout: .now() + timeout) == .success else {
            kill(p.processIdentifier, SIGKILL)
            return nil
        }
        guard let data = try? Data(contentsOf: out),
              let start = data.range(of: Data(marker.utf8)) else { return nil }
        return parse(data[start.upperBound...])
    }

    static func parse(_ data: Data) -> [String: String] {
        var env: [String: String] = [:]
        for item in data.split(separator: 0) {
            let s = String(decoding: item, as: UTF8.self)
            guard let eq = s.firstIndex(of: "=") else { continue }
            env[String(s[..<eq])] = String(s[s.index(after: eq)...])
        }
        return env
    }

    static func terminalEnvironment(_ base: [String: String]) -> [String] {
        var env = base
        for key in ["SHLVL", "PWD", "OLDPWD", "_", "TERM_SESSION_ID", "BOLT_DATA_DIR"] { env[key] = nil }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Bolt"
        if env["LANG"] == nil && env["LC_ALL"] == nil { env["LANG"] = "en_US.UTF-8" }
        return env.map { "\($0.key)=\($0.value)" }
    }

    static func find(_ program: String, in env: [String: String]) -> String? {
        if program.contains("/") { return FileManager.default.isExecutableFile(atPath: program) ? program : nil }
        return (env["PATH"] ?? "/usr/bin:/bin").split(separator: ":")
            .map { "\($0)/\(program)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
