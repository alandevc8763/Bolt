import SwiftUI

/// The connection test in the host editor.
@MainActor final class ConnectionTest: ObservableObject {
    enum State: Equatable { case idle, running(String?), ok(String), failed(String) }

    @Published private(set) var state = State.idle
    /// The one that is running, so that quitting does not leave its ssh behind.
    private(set) static weak var current: ConnectionTest?
    private static let limit: TimeInterval = 60

    private var connection: SFTPConnection?
    private var question: NSWindow?
    private var timer: Timer?
    private var run = 0
    /// Time spent on the attempt; waiting for the user does not count.
    private var elapsed: TimeInterval = 0
    private var output = "", codes = 0

    var isRunning: Bool { if case .running = state { return true } else { return false } }

    func start(_ host: Host, _ probe: ConnectionProbe) {
        cancel()
        let id = run
        state = .running(nil)
        Self.current = self
        elapsed = 0; output = ""; codes = 0
        timer = .scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        ShellEnvironment.shared.whenReady { [weak self] env in
            MainActor.assumeIsolated {
                guard let self, self.run == id else { return }
                do {
                    switch probe {
                    case .ssh(let launch):
                        guard ShellEnvironment.find(launch.program, in: env) != nil else { throw LaunchError(L("Could not find \(launch.program). Check that it runs in a terminal.", "找不到 \(launch.program),請確認終端機裡可以執行它。")) }
                        try self.connect(host, launch, env, id)
                    case .aws(var launch):
                        guard let aws = ShellEnvironment.find("aws", in: env) else { throw LaunchError(AWS.missing) }
                        // The plugin needs a terminal.
                        launch = Launch(program: "/usr/bin/script", args: ["-q", "/dev/null", "/bin/sh", "-c", #"stty rows 24 cols 80; exec "$0" "$@""#, aws] + launch.args)
                        try self.connect(host, launch, env, id)
                    case .port(let address, let port):
                        self.background(id, L("The port answers", "連接埠有回應")) {
                            do { _ = try CommandLineTool.output("/usr/bin/nc", ["-z", "-v", "-w", "10", address, port], env) } catch { throw LaunchError(ConnectionProbe.explain(error.localizedDescription)) }
                        }
                    case .device(let path):
                        self.background(id, L("The device can be opened", "裝置可以開啟")) {
                            let fd = open(path, O_RDWR | O_NONBLOCK | O_NOCTTY)
                            guard fd >= 0 else { throw LaunchError(String(cString: strerror(errno))) }
                            close(fd)
                        }
                    }
                } catch { self.finish(.failed(error.localizedDescription)) }
            }
        }
    }

    func cancel() { finish(.idle) }

    private func finish(_ result: State) {
        run += 1
        timer?.invalidate(); timer = nil
        question.map { $0.sheetParent?.endSheet($0, returnCode: .cancel) }
        question = nil
        connection?.close()
        connection = nil
        if state != result { state = result }
    }

    private func succeed(_ what: String) { finish(.ok("OK · " + what + String(format: L(" · %.1f s", " · %.1f 秒"), elapsed))) }

    private func tick() {
        guard question == nil else { return }
        elapsed += 0.1
        if elapsed > Self.limit { finish(.failed(L("No answer within \(Int(Self.limit)) seconds. Check the address, the network and the firewall.", "\(Int(Self.limit)) 秒內沒有完成。請檢查位址、網路和防火牆。"))) }
    }

    private func background(_ id: Int, _ success: String, _ work: @escaping () throws -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try work() }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.run == id else { return }
                switch result {
                case .success: self.succeed(success)
                case .failure(let e): self.finish(.failed(e.localizedDescription))
                }
            }
        }
    }

    private func connect(_ host: Host, _ launch: Launch, _ env: [String: String], _ id: Int) throws {
        guard let program = ShellEnvironment.find(launch.program, in: env), let helper = Bundle.main.url(forAuxiliaryExecutable: Launch.helper) else {
            throw LaunchError(L("The app is incomplete. Reinstall or rebuild Bolt.", "App 不完整,請重新建置 Bolt"))
        }
        let broker = SecretBroker.make(for: host, launch: launch, environment: env)
        let c = try SFTPConnection(launch, program: program, helper: helper, environment: env, ask: { [weak self] q in
            if case .secret(let prompt) = q, let known = broker?.answer(prompt) { return known }
            return self?.ask(q, id)
        }, explain: { $0 }, onEnd: { [weak self] errors in
            // What the program printed last may still be on its way.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                guard let self, self.run == id else { return }
                self.finish(errors.map { .failed(ConnectionProbe.explain($0 + "\n" + self.output)) } ?? .idle)
            }
        })
        connection = c
        let isAWS = host.kind == .aws, input = c.input, writeEnd = c.output
        Thread.detachNewThread { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = read(input, &buffer, buffer.count)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                let text = String(decoding: buffer[0..<n], as: UTF8.self)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.run == id else { return }
                    self.output = String((self.output + text).suffix(8192))
                    if isAWS { self.checkSession(c, id) } else if self.output.contains(ConnectionProbe.marker) { self.succeed(L("Logged in", "已登入")) }
                }
            }
            close(input)
            // After the main queue is done with it.
            DispatchQueue.main.async { close(writeEnd) }
        }
    }

    private func checkSession(_ c: SFTPConnection, _ id: Int) {
        switch ConnectionProbe.session(output, codes: codes) {
        case .waiting: break
        case .ready:
            // Leave the shell properly, so that the session does not stay open at AWS.
            Self.type("exit\r", c)
            connection = nil
            succeed(L("Logged in", "已登入"))
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { c.close() }
        case .needsCode(let prompt):
            codes += 1
            DispatchQueue.global().async { [weak self] in
                let code = self?.ask(.secret(prompt), id)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.run == id else { return }
                    if let code { Self.type(code + "\n", c) } else { self.cancel() }
                }
            }
        }
    }

    private static func type(_ s: String, _ c: SFTPConnection) {
        let bytes = Array(s.utf8)
        _ = write(c.output, bytes, bytes.count)
    }

    private final class Answer { var text: String? }

    /// Called on a background thread; nil means cancelled.
    nonisolated private func ask(_ q: SFTPConnection.Question, _ id: Int) -> String? {
        let done = DispatchSemaphore(value: 0)
        let answer = Answer()
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard self.run == id else { done.signal(); return }
                if case .notice(let text) = q { self.state = .running(text.trimmed); done.signal(); return }
                guard let window = NSApp.questionWindow else { done.signal(); return }
                let info = L("Connection test", "連線測試")
                let finish: (String?) -> Void = { answer.text = $0; if self.run == id { self.question = nil }; done.signal() }
                switch q {
                case .confirm(let text): self.question = askSheet(text.trimmed, info: info, field: nil, ok: L("Trust and Continue", "信任並繼續"), on: window) { finish($0.map { _ in "yes" }) }
                case .secret(let text), .notice(let text): self.question = askSheet(text.trimmed, info: info, field: (true, ""), ok: L("OK", "好"), on: window, done: finish)
                }
            }
        }
        done.wait()
        return answer.text
    }
}

/// "Test Connection" and its result.
struct ConnectionTestButton: View {
    @ObservedObject var test: ConnectionTest
    let host: Host, probe: Result<ConnectionProbe, Error>

    private var hint: String {
        if case .failure(let e) = probe { return e.localizedDescription }
        return L("Logs in and disconnects again, without running anything", "登入後立即斷開,不執行任何指令")
    }

    var body: some View {
        HStack(spacing: 8) {
            if test.isRunning {
                Button(L("Stop", "停止")) { test.cancel() }.buttonStyle(QuietButton())
            } else {
                Button(L("Test Connection", "測試連線")) { if case .success(let p) = probe { test.start(host, p) } }
                    .disabled({ if case .success = probe { return false } else { return true } }())
                    .buttonStyle(QuietButton()).help(hint)
            }
            switch test.state {
            case .idle, .failed: EmptyView()
            case .running(let note):
                ProgressView().controlSize(.small)
                Text(note ?? L("Connecting…", "連線中…")).foregroundStyle(.secondary).lineLimit(1)
            case .ok(let text): Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(.green).lineLimit(1)
            }
        }
    }
}
