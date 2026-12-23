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

    init(host: Host, fontSize: CGFloat, forward: Forward? = nil) {
        self.host = host
        self.forward = forward
        title = host.displayName
        view = BoltTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        super.init()
        Theme.apply(to: view, fontSize: fontSize)
        view.processDelegate = self
        view.onMarker = { [weak self] in
            self?.forwardIsUp = true
            self?.reconnect.connected()
        }
        view.onData = { [weak self] in let bytes = Array($0)
            self?.recorder?.append(bytes)
            self?.script?.receive(bytes)
        }
        view.onReturnWhenEnded = { [weak self] in self?.start() }
        start()
    }

    var isLive: Bool { if case .ended = state { return false } else { return true } }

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
              let helper = Bundle.main.url(forAuxiliaryExecutable: Launch.helper) else { throw LaunchError("App 不完整,請重新建置 Bolt") }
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
        start()
    }

    func start() {
        retry?.cancel()
        retry = nil
        if case .ended = state { recorder?.note("重新連線") }
        view.resetRecent()
        state = .starting
        view.isEnded = false
        view.marker = forward == nil ? nil : Forward.readyMarker
        forwardIsUp = false
        lastOutput = ""
        ShellEnvironment.shared.whenReady { [weak self] env in
            guard let self, !self.closed else { return }
            do {
                if let conflict = self.forward.flatMap(PortCheck.conflict) { throw LaunchError(conflict) }
                let launch = try Launch.resolve(self.host, shell: ShellEnvironment.shared.shell, forward: self.forward)
                let found = launch.program == Launch.helper
                    ? Bundle.main.url(forAuxiliaryExecutable: Launch.helper)?.path
                    : ShellEnvironment.find(launch.program, in: env)
                guard let path = found else {
                    if launch.program == "c3270" { throw LaunchError("大型主機連線需要 c3270。請先在終端機執行 brew install x3270。") }
                    throw LaunchError("找不到 \(launch.program),請確認終端機裡可以執行它。")
                }
                self.runLoginScript()
                self.view.startProcess(executable: path, args: launch.args,
                                       environment: ShellEnvironment.terminalEnvironment(env),
                                       currentDirectory: NSHomeDirectory())
                self.state = .running
            } catch {
                self.end(error.localizedDescription)
            }
        }
    }

    private var closed = false

    func close() {
        closed = true
        retry?.cancel()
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

    private func end(_ reason: String, exitCode: Int32? = nil) {
        state = .ended(reason)
        view.isEnded = true
        forwardIsUp = false
        guard let forward else {
            let runner = script
            // Let the last output reach the log and script first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                runner?.sessionEnded()
                if self?.isLive == false { self?.recorder?.note(reason) }
            }
            return
        }
        // The exit event can overtake the last bytes of output, which hold the error.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, !self.isLive else { return }
            self.lastOutput = String(decoding: self.view.terminal.getBufferAsData(), as: UTF8.self)
                .components(separatedBy: .newlines).map(\.trimmed)
                .last { !$0.isEmpty && $0 != Forward.readyMarker } ?? ""
            guard forward.autoReconnect, !self.closed,
                  let delay = self.reconnect.nextDelay(exitCode: exitCode, output: self.view.recentText) else { return }
            self.state = .waiting("已斷線,\(Int(delay)) 秒後重連")
            let work = DispatchWorkItem { [weak self] in self?.start() }
            self.retry = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    @discardableResult
    func type(_ snippet: Snippet, run: Bool) -> Bool {
        guard state == .running,
              let text = snippet.input(run: run, bracketedPaste: view.terminal.bracketedPasteMode) else { return false }
        view.send(txt: text)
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
        if signal != 0 { end("程序被訊號 \(signal) 中斷", exitCode: 128 + signal) }
        else {
            let code = (status >> 8) & 0xff
            end(code == 0 ? "連線已結束" : "連線已中斷(結束代碼 \(code))", exitCode: code)
        }
    }
}

extension Session: ScriptTerminal {
    func scriptSend(_ text: String) { DispatchQueue.main.async { if self.state == .running { self.view.send(txt: text) } } }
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
            guard self.scriptName != nil, let window = self.view.window ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else {
                done.signal(); return
            }
            self.question = askSheet(message, info: "腳本「\(self.scriptName ?? "")」· \(self.host.displayName)", field: (secret, initial), ok: "好", on: window) {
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
    var isEnded = false
    var onReturnWhenEnded: (() -> Void)?
    var onFocus: (() -> Void)?
    /// Text to watch for in the output; reported once.
    var marker: String?
    var onMarker: (() -> Void)?
    var onData: ((ArraySlice<UInt8>) -> Void)?
    /// The end of the output since the process started; kept for forwards only.
    private var recent: [UInt8] = []
    private var keepsRecent = false
    var recentText: String { String(decoding: recent, as: UTF8.self) }
    func resetRecent() { recent = [] }

    override func dataReceived(slice: ArraySlice<UInt8>) {
        super.dataReceived(slice: slice)
        onData?(slice)
        if marker != nil { keepsRecent = true }
        guard keepsRecent else { return }
        recent = Array((recent + slice).suffix(4096))
        if let marker, recentText.contains(marker) {
            self.marker = nil
            onMarker?()
        }
    }

    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard !isEnded else {
            if data.first == 13 { onReturnWhenEnded?() }
            return
        }
        super.send(source: source, data: data)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { DispatchQueue.main.async { [weak self] in self?.onFocus?() } }
        return ok
    }
}

enum Theme {
    static let background = NSColor(srgbRed: 0.075, green: 0.086, blue: 0.106, alpha: 1)
    static let foreground = NSColor(srgbRed: 0.85, green: 0.87, blue: 0.90, alpha: 1)
    static let accent = NSColor(srgbRed: 0.98, green: 0.76, blue: 0.27, alpha: 1)

    private static let ansi: [UInt32] = [
        0x2A2F3A, 0xF0717A, 0x8CCB7E, 0xE8BF6A, 0x6CA8F0, 0xC58AE8, 0x5CC4C9, 0xC9CED8,
        0x6B7385, 0xFF8E95, 0xA8E09B, 0xFFD787, 0x8FC0FF, 0xDAA8F7, 0x80DDE2, 0xF4F6FA,
    ]

    static func apply(to view: TerminalView, fontSize: CGFloat) {
        view.installColors(ansi.map {
            Color(red: UInt16($0 >> 16 & 0xff) * 257, green: UInt16($0 >> 8 & 0xff) * 257, blue: UInt16($0 & 0xff) * 257)
        })
        view.nativeBackgroundColor = background
        view.nativeForegroundColor = foreground
        view.caretColor = accent
        view.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        view.changeScrollback(10_000)
    }
}
