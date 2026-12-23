import Foundation

/// Runs a shell or Python script and serves its requests.
///
/// Protocol: one JSON object per line over a Unix socket whose path is in BOLT_SOCKET.
/// Request {"op": "waitFor", "args": {...}, "fatal": bool}; reply {"value": ...} or {"error": "..."}.
/// `fatal` ends the whole script on error. The `bolt` command sets it, because a shell
/// would otherwise carry on and send the next command into the wrong prompt.
final class ScriptProcess {
    private let runner: ScriptRunner
    private let support: URL, helper: URL
    private var pid: pid_t = 0
    private var fatalError: String?

    init(runner: ScriptRunner, support: URL, helper: URL) { self.runner = runner; self.support = support; self.helper = helper }

    /// Returns the error message, if the script failed.
    func run(_ file: URL, _ base: [String: String]) -> String? {
        do { return try launch(file, base) } catch { return error.localizedDescription }
    }

    /// The file's own shebang, or a default by extension. The file need not be executable.
    static func command(for file: URL) throws -> [String] {
        let text = try String(contentsOf: file, encoding: .utf8)
        if text.hasPrefix("#!") {
            let line = text.dropFirst(2).prefix { !$0.isNewline }.trimmingCharacters(in: .whitespaces)
            // Like the kernel: the interpreter, then at most one argument.
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace).map { String($0).trimmed }
            if !parts.isEmpty { return parts + [file.path] }
        }
        return [file.pathExtension == "py" ? "python3" : "/bin/bash", file.path]
    }

    private func launch(_ file: URL, _ base: [String: String]) throws -> String? {
        let command = try Self.command(for: file)
        guard let program = ShellEnvironment.find(command[0], in: base) else { throw LaunchError(L("Could not find \(command[0]), so this script cannot run", "找不到 \(command[0]),無法執行這個腳本")) }

        let server = try RequestServer { [self] in answer($0) }
        defer { server.close() }

        var env = base
        env["BOLT_SOCKET"] = server.path
        env["BOLT_LANG"] = Language.current.rawValue
        env["BOLT_HELPER"] = helper.path
        for (key, value) in runner.info { env["BOLT_HOST_" + key.uppercased()] = value }
        env["PATH"] = support.appendingPathComponent("bin").path + ":" + (base["PATH"] ?? "/usr/bin:/bin")
        env["PYTHONPATH"] = [support.path, base["PYTHONPATH"] ?? ""].filter { !$0.isEmpty }.joined(separator: ":")
        env["PYTHONUNBUFFERED"] = "1"
        env["PYTHONIOENCODING"] = "utf-8"
        // Writing __pycache__ into the app bundle would break its signature.
        env["PYTHONDONTWRITEBYTECODE"] = "1"

        let out = Pipe(), err = Pipe()
        runner.lock.lock()
        if runner.stopped { runner.lock.unlock(); return nil }
        do { pid = try Subprocess.spawn(program, command, env, output: out.fileHandleForWriting.fileDescriptor, error: err.fileHandleForWriting.fileDescriptor) }
        catch { runner.lock.unlock(); throw error }
        runner.onStop = { [weak self] in self?.terminate() }
        runner.lock.unlock()
        try? out.fileHandleForWriting.close()
        try? err.fileHandleForWriting.close()

        var lastError = ""
        let readers = DispatchGroup()
        forwardOutput(out.fileHandleForReading, err.fileHandleForReading, readers) { lastError = $0 }

        // Wait without reaping, so the pid cannot be reused while terminate() may signal it.
        let child = pid
        var status = siginfo_t()
        while waitid(P_PID, id_t(child), &status, WEXITED | WNOWAIT) < 0 && errno == EINTR {}
        runner.lock.lock(); pid = 0; runner.onStop = nil; let fatal = fatalError; runner.lock.unlock()
        var code: Int32 = 0
        waitpid(child, &code, 0)
        // A background job may hold the pipes open; do not wait for it.
        _ = readers.wait(timeout: .now() + 0.5)

        if let fatal { return fatal }
        if code & 0x7F != 0 { return L("Interrupted by signal \(code & 0x7F)", "程序被訊號 \(code & 0x7F) 中斷") }
        let exit = (code >> 8) & 0xFF
        return exit == 0 ? nil : lastError.isEmpty ? L("Exit code \(exit)", "結束代碼 \(exit)") : lastError
    }

    private func terminate() {
        runner.lock.lock(); let target = pid; runner.lock.unlock()
        guard target > 0 else { return }
        kill(-target, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [self] in
            runner.lock.lock(); defer { runner.lock.unlock() }
            if pid == target { kill(-target, SIGKILL) }
        }
    }

    /// Reads both streams on one thread, standard output first, so that text printed
    /// before an error is also shown before it.
    private func forwardOutput(_ out: FileHandle, _ err: FileHandle, _ group: DispatchGroup, _ failed: @escaping (String) -> Void) {
        let runner = runner
        group.enter()
        Thread.detachNewThread {
            let handles = [out, err]
            var rest = [Data(), Data()]
            var fds = handles.map { pollfd(fd: $0.fileDescriptor, events: Int16(POLLIN), revents: 0) }
            var buffer = [UInt8](repeating: 0, count: 65_536)
            func emit(_ stream: Int, _ data: Data) {
                let lines = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
                if stream == 1, let last = lines.split(separator: "\n").last(where: { !String($0).trimmed.isEmpty }) { failed(String(last).trimmed) }
                runner.logAndWait(lines)
            }
            while fds.contains(where: { $0.fd >= 0 }) {
                if poll(&fds, 2, -1) < 0 { if errno == EINTR { continue }; break }
                for i in 0..<2 where fds[i].fd >= 0 && fds[i].revents != 0 {
                    let n = read(fds[i].fd, &buffer, buffer.count)
                    if n < 0 && errno == EINTR { continue }
                    if n > 0 { rest[i].append(contentsOf: buffer[0..<n]) } else { fds[i].fd = -1 }
                    if n <= 0 || rest[i].count > 1 << 20 {
                        if !rest[i].isEmpty { emit(i, rest[i].last == 10 ? rest[i].dropLast() : rest[i]) }
                        rest[i] = Data()
                    } else if let nl = rest[i].lastIndex(of: 10) {
                        emit(i, rest[i][rest[i].startIndex..<nl])
                        rest[i] = Data(rest[i][(nl + 1)...])
                    }
                }
            }
            withExtendedLifetime(handles) {}
            group.leave()
        }
    }

    // MARK: Requests

    private func answer(_ request: [String: Any]?) -> [String: Any] {
        guard let request, let op = request["op"] as? String else {
            return ["error": L("Invalid request", "無效的要求")]
        }
        do { return ["value": try perform(op, request["args"] as? [String: Any] ?? [:], fatal: request["fatal"] as? Bool ?? false)] } catch {
            let message = error.localizedDescription
            if request["fatal"] as? Bool == true {
                runner.lock.lock()
                if fatalError == nil { fatalError = message }
                runner.lock.unlock()
                terminate()
            }
            return ["error": message]
        }
    }

    private func perform(_ op: String, _ args: [String: Any], fatal: Bool) throws -> Any {
        runner.lock.lock(); let ended = fatalError; runner.lock.unlock()
        if let ended { throw LaunchError(ended) }
        let text = args["text"] as? String
        func patterns() throws -> [ScriptPattern] {
            try (args["patterns"] as? [[String: String]] ?? []).map {
                if let r = $0["regex"] { return try ScriptRunner.regex(r) }
                return try ScriptRunner.literal($0["text"] ?? "")
            }
        }
        let timeout = ScriptRunner.clamp(args["timeout"] as? Double)
        switch op {
        case "send": try runner.send(text); return NSNull()
        case "sendBreak": try runner.sendBreak(); return NSNull()
        case "sleep": try runner.sleep(timeout); return NSNull()
        case "screen": return try runner.screen()
        case "log": runner.log(text ?? ""); return NSNull()
        case "ask", "askPassword":
            let answer = try runner.ask(text ?? "", secret: op == "askPassword", initial: args["initial"] as? String ?? "")
            if answer == nil, fatal { throw LaunchError(L("Cancelled", "已取消")) }
            return answer ?? NSNull()
        case "wait":
            guard let hit = try runner.wait(try patterns(), timeout) else { return NSNull() }
            return ["index": hit.index, "before": hit.before, "groups": hit.groups.map { $0 ?? NSNull() as Any }] as [String: Any]
        case "waitOne":
            guard let hit = try runner.wait(try patterns(), timeout) else {
                let p = (args["patterns"] as? [[String: String]])?.first
                throw LaunchError(L("Timed out waiting for: \(p?["regex"] ?? p?["text"] ?? "")", "等待逾時:\(p?["regex"] ?? p?["text"] ?? "")"))
            }
            return ["index": hit.index, "before": hit.before, "groups": hit.groups.map { $0 ?? NSNull() as Any }] as [String: Any]
        default: throw LaunchError(L("Unsupported function: \(op)", "不支援的功能:\(op)"))
        }
    }
}
