import Foundation

/// Runs ssh or gcloud in the background and speaks SFTP through it. There is no terminal,
/// so password and host key questions come back through `ask`.
final class SFTPConnection {
    enum Question {
        case secret(String), confirm(String)
        /// Nothing to answer, such as "touch your security key".
        case notice(String)
    }

    let client: SFTPClient
    /// For speaking something other than SFTP; then `client` is never started and the user closes these.
    let input: Int32, output: Int32
    private let server: RequestServer
    private let pid: pid_t
    private let lock = NSLock()
    private var running = true, closedByUser = false
    private var errors = ""
    private let finished = DispatchGroup()

    /// `ask` runs on a background thread; nil cancels the connection. `onEnd` runs on the main
    /// queue with the reason, or nil after `close()`.
    init(_ launch: Launch, program: String, helper: URL, environment: [String: String],
         ask: @escaping (Question) -> String?, explain: @escaping (String) -> String = { SFTPConnection.reason($0) }, onEnd: @escaping (String?) -> Void) throws {
        var cancel: (() -> Void)?
        server = try RequestServer { request in
            guard let prompt = request?["prompt"] as? String else { return [:] }
            let kind = request?["kind"] as? String
            let question: Question = kind == "none" ? .notice(prompt) : kind == "confirm" || prompt.contains("(yes/no") ? .confirm(prompt) : .secret(prompt)
            guard let answer = ask(question) else {
                // Otherwise ssh would ask again, or try the next method.
                if case .notice = question {} else { cancel?() }
                return [:]
            }
            return ["answer": answer]
        }
        var env = environment
        env["SSH_ASKPASS"] = helper.path
        env["SSH_ASKPASS_REQUIRE"] = "force"
        env["BOLT_ASKPASS"] = server.path

        let i = try Subprocess.pipe(), o = try Subprocess.pipe(), e = try Subprocess.pipe()
        defer { Darwin.close(i.read); Darwin.close(o.write); Darwin.close(e.write) }
        do { pid = try Subprocess.spawn(program, [launch.program] + launch.args, env, input: i.read, output: o.write, error: e.write) }
        catch { [i.write, o.read, e.read].forEach { Darwin.close($0) }; server.close(); throw error }
        input = o.read; output = i.write
        client = SFTPClient(input: o.read, output: i.write)
        cancel = { [weak self] in self?.close() }

        finished.enter()
        Thread.detachNewThread { [self] in
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = read(e.read, &buffer, buffer.count)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                lock.lock(); errors = String((errors + String(decoding: buffer[0..<n], as: UTF8.self)).suffix(8192)); lock.unlock()
            }
            Darwin.close(e.read)
            finished.leave()
        }
        Thread.detachNewThread { [self] in
            // Reaped only after `running` is false, so close() never signals a reused pid.
            var info = siginfo_t(), status: Int32 = 0
            while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) < 0 && errno == EINTR {}
            _ = finished.wait(timeout: .now() + 0.5)
            lock.lock(); running = false; let byUser = closedByUser, text = errors; lock.unlock()
            kill(-pid, SIGTERM) // a proxy that outlived ssh
            waitpid(pid, &status, 0)
            server.close()
            DispatchQueue.main.async { onEnd(byUser ? nil : explain(text)) }
        }
    }

    /// With `quietly` false, `onEnd` still reports what ssh printed.
    func close(quietly: Bool = true) {
        lock.lock(); defer { lock.unlock() }
        if quietly { closedByUser = true }
        guard running else { return }
        kill(-pid, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
            lock.lock(); defer { lock.unlock() }
            if running { kill(-pid, SIGKILL) }
        }
    }

    /// The useful part, with what to do about it when Bolt knows.
    static func explain(_ text: String, for host: Host) -> String {
        let reason = reason(text)
        return (host.kind == .aws ? AWS.filesHint(for: text, host: host) : GCloud.hint(for: text)).map { $0 + "\n\n" + reason } ?? reason
    }

    /// The useful part of what ssh and gcloud printed.
    static func reason(_ text: String, otherwise fallback: String = L("The SFTP connection was lost", "SFTP 連線已中斷")) -> String {
        // gcloud's own advice would push out what ssh said.
        let text = text.components(separatedBy: "\nRecommendation: To check for possible causes")[0]
        if text.contains("subsystem request failed") { return L("SFTP is not enabled on this server", "這台伺服器沒有開啟 SFTP") }
        let noise = ["exited with return code", "NumPy", "numpy", "increase the performance of the tunnel", "Connection closed by UNKNOWN"]
        let lines = text.components(separatedBy: .newlines).map(\.trimmed).filter { l in !l.isEmpty && !noise.contains { l.contains($0) } && !["Traceback (", "File \"", "raise "].contains { l.hasPrefix($0) } }
        return lines.isEmpty ? fallback : lines.suffix(3).joined(separator: "\n")
    }
}
