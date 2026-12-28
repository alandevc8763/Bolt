import AppKit
import SwiftTerm

/// One terminal pane and the process behind it.
final class Session: NSObject, ObservableObject, Identifiable, LocalProcessTerminalViewDelegate {
    enum State: Equatable {
        case starting, running, ended(String)
        /// A dropped forward that will be started again.
        case waiting(String)
    }

    let id = UUID()
    let host: Host
    let view: BoltTerminalView
    @Published private(set) var state: State = .starting
    @Published private(set) var title: String

    /// Set when this session only carries a port forward.
    let forward: Forward?
    @Published private(set) var forwardIsUp = false
    @Published private(set) var lastOutput = ""
    /// From the host or its group.
    @Published var tint: HostColor? { didSet { if tint != oldValue { Theme.apply(to: view, tint: tint) } } }

    init(host: Host, forward: Forward? = nil) {
        self.host = host
        self.forward = forward
        title = host.displayName
        view = BoltTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        super.init()
        view.changeScrollback(10_000)
        Theme.apply(to: view)
        view.processDelegate = self
        view.onMarker = { [weak self] in
            self?.forwardIsUp = true
            self?.reconnect.connected()
        }
        view.onData = { [weak self] in let bytes = Array($0)
            self?.recorder?.append(bytes)
            self?.script?.receive(bytes)
        }
        if forward == nil { view.completions = CompletionSource(host: host, view: view) }
        view.onReturnWhenEnded = { [weak self] in self?.start() }
        view.onInterruptWhenEnded = { [weak self] in self?.stopWaiting() }
        start()
    }

    var isLive: Bool {
        switch state {
        case .ended: return false
        case .waiting: return forward != nil // a waiting terminal has no connection to lose
        default: return true
        }
    }

    // MARK: Recording

    @Published private(set) var recorder: Recorder?
    var onRecordingError: ((Error) -> Void)?

    func setRecording(_ on: Bool) {
        guard on != (recorder != nil) else { return }
        guard on else { recorder?.finish(); recorder = nil; return }
        do {
            recorder = try Recorder(name: host.displayName) { [weak self] error in
                self?.recorder = nil
                self?.onRecordingError?(error)
            }
        } catch { onRecordingError?(error) }
    }

    // MARK: Scripts

    private var script: ScriptRunner?
    /// The open ask() sheet, closed when the script stops.
    fileprivate var question: NSWindow?
    @Published private(set) var scriptName: String?
    /// The last lines the script logged or printed.
    @Published private(set) var scriptLog: [String] = []
    @Published private(set) var scriptError: String?
    @Published private(set) var scriptRunning = false

    func runScript(_ name: String) throws {
        let source = try Self.source(name)
        stopScript()
        scriptName = name
        scriptLog = []
        scriptError = nil
        scriptRunning = true
        var runner: ScriptRunner!
        runner = ScriptRunner(source: source,
                              info: ["name": host.displayName, "address": host.address, "user": host.user], terminal: self,
                              onLog: { [weak self] in if self?.script === runner { self?.appendLog($0) } },
                              onEnd: { [weak self] outcome in
            defer { runner = nil }
            guard let self, self.script === runner else { return }
            self.script = nil
            self.scriptRunning = false
            if case .failed(let message) = outcome { self.scriptError = message }
            else if self.scriptLog.isEmpty { self.scriptName = nil } // otherwise leave its output readable
        })
        script = runner
        runner.start()
    }

    func stopScript() {
        script?.stop()
        script = nil
        question.map { $0.sheetParent?.endSheet($0, returnCode: .cancel) }
        dismissScript()
    }

    func dismissScript() { scriptName = nil; scriptError = nil; scriptRunning = false }

    private func appendLog(_ text: String) {
        scriptLog = Array((scriptLog + text.components(separatedBy: "\n").suffix(500)).suffix(500))
    }

    private static func source(_ name: String) throws -> ScriptRunner.Source {
        let folder = ScriptFolder.standard, text = try folder.read(name)
        if ScriptLanguage(name: name) == .javaScript { return .javaScript(text) }
        guard let support = Bundle.main.resourceURL?.appendingPathComponent("scripting"),
              let helper = Bundle.main.url(forAuxiliaryExecutable: Launch.helper) else { throw LaunchError(L("The app is incomplete. Reinstall or rebuild Bolt.", "App 不完整,請重新建置 Bolt")) }
        return .program(file: try folder.file(name), support: support, helper: helper) { ShellEnvironment.shared.wait() }
    }

    /// Attached before the process starts, so the script sees the very first output.
    private func runLoginScript() {
        guard forward == nil, !host.loginScript.isEmpty else { return }
        do { try runScript(host.loginScript) }
        catch { stopScript(); scriptName = host.loginScript; scriptError = error.localizedDescription }
    }

    // MARK: Process

    var canSendBreak: Bool { state == .running && (host.kind == .serial || host.kind == .telnet) }
    func sendBreak() { if canSendBreak { kill(view.process.shellPid, SIGUSR1) } }

    private var reconnect = ReconnectPolicy()
    private var retry: DispatchWorkItem?

    /// Called when the network returns or the Mac wakes: do not sit out a long delay.
    func retryNow() {
        guard case .waiting = state else { return }
        reconnect.conditionsChanged()
        terminalReconnect.conditionsChanged()
        start()
    }

    private var terminalReconnect = TerminalReconnect()
    private var startedAt = Date()
    /// Another shell takes the place of the old one, so what was going on in there is gone.
    var onRestart: (() -> Void)?
    /// General setting; hosts can differ.
    static var reconnectsTerminals: Bool { UserDefaults.standard.object(forKey: "reconnectTerminals") as? Bool ?? true }
    private var reconnects: Bool { forward == nil && host.reconnects(byDefault: Self.reconnectsTerminals) }

    func stopWaiting() {
        guard forward == nil, case .waiting = state else { return }
        retry?.cancel()
        retry = nil
        state = .ended(L("Disconnected", "已斷線"))
        showEnd(L("Automatic reconnect stopped", "已停止自動重連"))
    }

    func start() {
        retry?.cancel()
        retry = nil
        switch state {
        case .starting, .running: break
        case .ended, .waiting:
            recorder?.note(L("Reconnect", "重新連線"))
            if forward == nil { let text = L("Connecting…", "正在連線…"); view.feed(text: "\u{1b}[2m\(text)\u{1b}[0m\r\n") }
            onRestart?()
        }
        view.resetRecent()
        view.hasTyped = false
        view.typedLine = TypedLine()
        view.firstIdentity = nil
        view.completions?.reset()
        startedAt = Date()
        view.keepsRecent = forward != nil || host.kind == .aws || reconnects
        state = .starting
        view.isEnded = false
        view.marker = forward == nil ? nil : host.kind == .aws ? AWS.forwardReady : Forward.readyMarker
        forwardIsUp = false
        lastOutput = ""
        ShellEnvironment.shared.whenReady { [weak self] env in
            guard let self, !self.closed else { return }
            do {
                if let conflict = self.forward.flatMap(PortCheck.conflict) { throw LaunchError(conflict) }
                var launch = try Launch.resolve(self.host, shell: ShellEnvironment.shared.shell, forward: self.forward)
                launch = launch.keepingAlive(self.host, sshConfig: self.reconnects ? SSHConfig.text : nil)
                let found = launch.program == Launch.helper
                    ? Bundle.main.url(forAuxiliaryExecutable: Launch.helper)?.path
                    : ShellEnvironment.find(launch.program, in: env)
                guard let path = found else {
                    if launch.program == "c3270" { throw LaunchError(L("Mainframe connections need c3270. Run brew install x3270 in a terminal first.", "大型主機連線需要 c3270。請先在終端機執行 brew install x3270。")) }
                    if launch.program == "aws" { throw LaunchError(AWS.missing) }
                    throw LaunchError(L("Could not find \(launch.program). Check that it runs in a terminal.", "找不到 \(launch.program),請確認終端機裡可以執行它。"))
                }
                let secrets = try self.secretEnvironment(launch, env)
                self.runLoginScript()
                self.view.startProcess(executable: path, args: launch.args,
                                       environment: ShellEnvironment.terminalEnvironment(env.merging(secrets) { $1 }),
                                       currentDirectory: NSHomeDirectory())
                self.state = .running
            } catch {
                self.end(error.localizedDescription)
            }
        }
    }

    private var closed = false
    /// Answers ssh's password questions while the process runs.
    private var secrets: RequestServer?

    /// Extra variables that make ssh ask Bolt first; empty when nothing saved applies.
    private func secretEnvironment(_ launch: Launch, _ env: [String: String]) throws -> [String: String] {
        guard let broker = SecretBroker.make(for: host, launch: launch, environment: env),
              let helper = Bundle.main.url(forAuxiliaryExecutable: Launch.helper) else { return [:] }
        let server = try RequestServer { request in
            guard let prompt = request?["prompt"] as? String else { return [:] }
            return broker.answer(prompt).map { ["answer": $0] } ?? ["terminal": true]
        }
        secrets = server
        return ["SSH_ASKPASS": helper.path, "SSH_ASKPASS_REQUIRE": "force", "BOLT_ASKPASS": server.path]
    }

    private func stopSecrets() { secrets?.close(); secrets = nil }

    func close() {
        closed = true
        view.completions?.close()
        retry?.cancel()
        stopSecrets()
        stopScript()
        setRecording(false)
        guard view.process.running else { return }
        let pid = view.process.shellPid
        // Interactive shells ignore SIGTERM, so hang up the whole process group first,
        // exactly as closing a terminal window does.
        if pid > 0 { kill(-pid, SIGHUP) }
        hangUpHelpers(of: pid)
        view.terminate()
        guard pid > 0 else { return }
        DispatchQueue.global(qos: .utility).async {
            var status: Int32 = 0
            for _ in 0..<20 {
                if waitpid(pid, &status, WNOHANG) != 0 { return }
                usleep(100_000)
            }
            kill(-pid, SIGKILL)
            waitpid(pid, &status, 0)
        }
    }

    /// For custom commands the shell is only our wrapper, but its rc files can start plugin
    /// helpers in their own process groups that outlive it, one per connection. Hang up
    /// everything in that session. Real interactive shells keep the usual terminal
    /// behaviour, where disowned jobs survive.
    private func hangUpHelpers(of leader: pid_t) {
        guard host.kind == .command, leader > 0 else { return }
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        for pid in pids.prefix(Int(max(n, 0))) where pid > 1 && getsid(pid) == leader { kill(pid, SIGHUP) }
    }

    /// Says below the last output, where the user is looking, what can be done now. Not part of the log.
    private func showEnd(_ reason: String, waiting: String? = nil) {
        // Also undo what a full-screen program had switched on: mouse reports, keypad and paste modes, scroll region.
        let leave = (view.terminal.isCurrentBufferAlternate ? "\u{1b}[?1049l" : "")
            + "\u{1b}[?1000;1002;1003;1004;1006;2004;1l\u{1b}>\u{1b}7\u{1b}[r\u{1b}8"
        let keys = waiting.map { $0 + L(" · Enter: now · Ctrl-C: stop", " · 按 Enter 立即重連 · 按 Ctrl-C 停止") } ?? L("Enter: reconnect · ⌘W: close", "按 Enter 重新連線 · 按 ⌘W 關閉")
        view.feed(text: leave + "\u{1b}[0m\u{1b}[?25h\r\n\u{1b}[33m[\(reason.components(separatedBy: .newlines)[0])]\u{1b}[0m \(keys)\r\n")
    }

    private func end(_ reason: String, exitCode: Int32? = nil) {
        state = .ended(reason)
        view.completions?.close()
        stopSecrets()
        view.isEnded = true
        forwardIsUp = false
        guard let forward else {
            let runner = script, ended = Date()
            // Let the last output reach the log and script first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                runner?.sessionEnded()
                guard let self, !self.isLive else { return }
                self.recorder?.note(reason)
                if let hint = self.hint(exitCode) { self.state = .ended(hint) }
                guard self.reconnects, let transport = self.host.transport else { self.showEnd(reason); return }
                switch self.terminalReconnect.next(transport, exitCode: exitCode, output: self.view.recentText, typed: self.view.hasTyped, lasted: ended.timeIntervalSince(self.startedAt)) {
                case .stop: self.showEnd(reason)
                case .pause:
                    let text = L("Could not reconnect. Tries again when the network returns.", "一直連不上,網路恢復時會再試")
                    self.state = .waiting(text)
                    self.showEnd(reason, waiting: text)
                case .retry(let delay):
                    let seconds = Int(delay)
                    self.state = .waiting(L("Disconnected, reconnecting in \(seconds) s", "已斷線,\(seconds) 秒後重連"))
                    self.showEnd(reason, waiting: L("Reconnecting in \(seconds) s", "\(seconds) 秒後自動重連"))
                    self.scheduleStart(after: delay)
                }
            }
            return
        }
        // The exit event can overtake the last bytes of output, which hold the error.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, !self.isLive else { return }
            self.lastOutput = self.hint(exitCode) ?? String(decoding: self.view.terminal.getBufferAsData(), as: UTF8.self)
                .components(separatedBy: .newlines).map(\.trimmed)
                .last { !$0.isEmpty && $0 != Forward.readyMarker } ?? ""
            guard forward.autoReconnect, !self.closed,
                  let delay = self.reconnect.nextDelay(exitCode: exitCode, output: self.view.recentText,
                                                            cleanExitIsDrop: self.host.kind == .aws) else { return }
            self.state = .waiting(L("Disconnected, reconnecting in \(Int(delay)) s", "已斷線,\(Int(delay)) 秒後重連"))
            self.scheduleStart(after: delay)
        }
    }

    private func scheduleStart(after delay: TimeInterval) {
        guard !closed else { return }
        let work = DispatchWorkItem { [weak self] in self?.start() }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func hint(_ exitCode: Int32?) -> String? {
        host.kind == .aws && (exitCode ?? 0) != 0 ? AWS.hint(for: view.recentText) : nil
    }

    @discardableResult
    func type(_ snippet: Snippet, run: Bool) -> Bool {
        guard state == .running,
              let text = snippet.input(run: run, bracketedPaste: view.terminal.bracketedPasteMode) else { return false }
        view.sendAutomatically(text)
        view.hasTyped = true
        return true
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        DispatchQueue.main.async { self.title = title.isEmpty ? self.host.displayName : title }
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        hangUpHelpers(of: view.process.shellPid)
        guard !closed else { return }
        let status = exitCode ?? 0
        let signal = status & 0x7f
        if signal != 0 { end(L("Interrupted by signal \(signal)", "程序被訊號 \(signal) 中斷"), exitCode: 128 + signal) }
        else {
            let code = (status >> 8) & 0xff
            end(code == 0 ? L("Connection ended", "連線已結束") : L("Connection lost (exit code \(code))", "連線已中斷(結束代碼 \(code))"), exitCode: code)
        }
    }
}

extension Session: ScriptTerminal {
    func scriptSend(_ text: String) { DispatchQueue.main.async { if self.state == .running { self.view.sendAutomatically(text) } } }
    func scriptBreak() { DispatchQueue.main.async { self.sendBreak() } }

    func scriptScreen() -> String {
        DispatchQueue.main.sync {
            let t = view.terminal!
            return (0..<t.rows).map { t.getLine(row: $0)?.translateToString(trimRight: true) ?? "" }.joined(separator: "\n")
        }
    }

    /// Blocks the script, not the app: other sessions keep running behind the sheet.
    func scriptAsk(_ message: String, secret: Bool, initial: String) -> String? {
        let done = DispatchSemaphore(value: 0)
        var answer: String?
        DispatchQueue.main.async {
            guard self.scriptName != nil, let window = self.view.window ?? NSApp.boltWindow else {
                done.signal(); return
            }
            self.question = askSheet(message, info: L("Script “\(self.scriptName ?? "")” · \(self.host.displayName)", "腳本「\(self.scriptName ?? "")」· \(self.host.displayName)"), field: (secret, initial), ok: L("OK", "好"), on: window) {
                answer = $0
                self.question = nil
                done.signal()
            }
        }
        done.wait()
        return answer
    }
}

final class BoltTerminalView: LocalProcessTerminalView {
    var isEnded = false { didSet { if isEnded { CompletionMenu.shared.typed([13], in: self) } } }
    /// For completing commands.
    var typedLine = TypedLine()
    var completions: CompletionSource?
    /// `user@host` of the first prompt, to notice when the user has gone on to somewhere else.
    var firstIdentity: String?
    var onReturnWhenEnded: (() -> Void)?
    var onInterruptWhenEnded: (() -> Void)?
    /// The user sent something since the process started.
    var hasTyped = false
    var onFocus: (() -> Void)?
    /// Where it was put last, because it can move between a tab and the space below the files.
    weak var container: NSView?
    /// Text to watch for in the output; reported once.
    var marker: String?
    var onMarker: (() -> Void)?
    var onData: ((ArraySlice<UInt8>) -> Void)?
    /// The end of the output since the process started; kept where a reconnect may follow.
    private var recent: [UInt8] = []
    var keepsRecent = false
    var recentText: String { String(decoding: recent, as: UTF8.self) }
    func resetRecent() { recent = [] }

    override func dataReceived(slice: ArraySlice<UInt8>) {
        super.dataReceived(slice: slice)
        onData?(slice)
        guard keepsRecent else { return }
        recent = Array((recent + slice.suffix(4096)).suffix(4096))
        if let marker, recentText.contains(marker) {
            self.marker = nil
            onMarker?()
        }
    }

    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard !isEnded else {
            if data.first == 13 { onReturnWhenEnded?() } else if data.first == 3 { onInterruptWhenEnded?() }
            return
        }
        if !isAutomatic {
            if typedLine.isEmpty {
                typedLine.began(after: textBeforeCursor)
                if firstIdentity == nil { firstIdentity = typedLine.prompt.flatMap(ShellPlace.identity) }
            }
            typedLine.type(data)
            CompletionMenu.shared.typed(data, in: self)
        }
        super.send(source: source, data: data)
        if !isAutomatic { hasTyped = true; onTyped?(data) }
    }

    /// Keys and pasted text, but not what snippets, scripts or the terminal itself send.
    var onTyped: ((ArraySlice<UInt8>) -> Void)?
    private var isAutomatic = false

    private func automatically(_ work: () -> Void) {
        let before = isAutomatic
        isAutomatic = true
        work()
        isAutomatic = before
    }

    func sendAutomatically(_ text: String) {
        automatically { send(txt: text) }
        if text.hasSuffix("\r") { typedLine.type([13]) } else { typedLine.forget() }
    }

    /// Answers to the program's queries, mouse reports and focus changes come through here.
    override func send(source: Terminal, data: ArraySlice<UInt8>) { automatically { super.send(source: source, data: data) } }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { DispatchQueue.main.async { [weak self] in self?.onFocus?() } }
        return ok
    }
}
