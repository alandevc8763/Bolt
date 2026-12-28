import Foundation

/// Gets names such as pods and containers for the Tab menu of one terminal, from the tools
/// themselves: on this Mac, or on the host over a connection of its own. Main thread only.
final class CompletionSource {
    static let settingKey = "asksToolsForNames"
    static var isOn: Bool { UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true }
    /// Tools beyond `ToolQuery.known` that the user has allowed, and those not to be offered again.
    static let allowedKey = "completionTools", deniedKey = "completionToolsDenied"
    static var allowed: [String] {
        get { UserDefaults.standard.stringArray(forKey: allowedKey) ?? [] }
        set { UserDefaults.standard.set(Array(Set(newValue)).sorted(), forKey: allowedKey) }
    }
    static var denied: [String] {
        get { UserDefaults.standard.stringArray(forKey: deniedKey) ?? [] }
        set { UserDefaults.standard.set(Array(Set(newValue)).sorted(), forKey: deniedKey) }
    }

    enum Outcome { case answer(ToolQuery.Reply), failed(String?) }
    private enum Place { case here, there(Launch), nowhere }

    private let host: Host
    private unowned let view: BoltTerminalView
    private let place: Place

    init(host: Host, view: BoltTerminalView) {
        self.host = host; self.view = view
        let remote = host.remoteCommand.trimmed
        if host.kind == .local { place = .here }
        // What runs after the login may have gone on to another machine or user.
        else if host.loginScript.isEmpty, remote.isEmpty || remote.hasPrefix("tmux"), let l = try? Launch.commands(host) { place = .there(l) }
        else { place = .nowhere }
    }

    var name: String { if case .here = place { return L("This Mac", "這台 Mac") }; return host.displayName }
    var isConnecting: Bool { if case .there = place { return !channelAnswered }; return false }

    /// Whether what is typed goes to the shell that would be asked.
    private var folder: String? { ShellPlace.folder(terminal: view.process.childfd) }
    private var isAtHome: Bool {
        switch place {
        case .nowhere: return false
        case .here: return folder != nil
        case .there:
            guard let first = view.firstIdentity, let now = view.typedLine.prompt.flatMap(ShellPlace.identity) else { return true }
            return first == now
        }
    }

    /// nil where only the table and the shell can help.
    func query(_ line: String) -> ToolQuery? {
        guard Self.isOn, isAtHome, let q = ToolQuery(line, allowed: Set(Self.allowed)), Date() > pausedUntil else { return nil }
        if case .failed = cached(q) { return nil }
        return q
    }

    // MARK: Asking

    private var answers: [[String]: (at: Date, outcome: Outcome)] = [:]
    private var pausedUntil = Date.distantPast

    /// Names change, so only for a moment.
    func cached(_ q: ToolQuery) -> Outcome? { answers[q.key].flatMap { Date().timeIntervalSince($0.at) < 10 ? $0.outcome : nil } }

    func ask(_ q: ToolQuery, done: @escaping (Outcome) -> Void) {
        let finish = { [weak self] (o: Outcome) in
            DispatchQueue.main.async {
                self?.answers = self?.answers.filter { Date().timeIntervalSince($0.value.at) < 10 } ?? [:]
                self?.answers[q.key] = (Date(), o)
                done(o)
            }
        }
        switch place {
        case .nowhere: finish(.failed(nil))
        case .here:
            let folder = folder
            ShellEnvironment.shared.whenReady { env in
                DispatchQueue.global(qos: .userInitiated).async { finish(q.ask(env, folder: folder, limit: 8).map { .answer($0) } ?? .failed(nil)) }
            }
        case .there(let launch):
            run(q.script(), launch) { [weak self] text, problem in
                if let r = text.flatMap(ToolQuery.reply) { finish(.answer(r)) } else { finish(.failed(problem)) }
                if text == nil { DispatchQueue.main.async { self?.pause() } }
            }
        }
    }

    // MARK: The connection to the host

    private var channel: CommandChannel?
    private var channelAnswered = false
    private var problem: String?
    private var idle: Timer?

    private func pause() {
        close()
        pausedUntil = Date().addingTimeInterval(60)
    }

    private func run(_ script: String, _ launch: Launch, done: @escaping (String?, String?) -> Void) {
        ShellEnvironment.shared.whenReady { [weak self] env in
            guard let self else { return }
            do {
                if self.channel == nil { self.channel = try self.connect(launch, env) }
            } catch { done(nil, error.localizedDescription); return }
            let channel = self.channel!
            self.idle?.invalidate()
            self.idle = Timer.scheduledTimer(withTimeInterval: 300, repeats: false) { [weak self] _ in self?.close() }
            channel.run(script, limit: self.channelAnswered ? 8 : 30) { text in
                // Why the connection failed arrives just after its end.
                DispatchQueue.main.asyncAfter(deadline: .now() + (text == nil ? 0.6 : 0)) {
                    if text != nil, self.channel === channel { self.channelAnswered = true }
                    done(text, self.problem)
                }
            }
        }
    }

    private func connect(_ launch: Launch, _ env: [String: String]) throws -> CommandChannel {
        guard let program = ShellEnvironment.find(launch.program, in: env), let helper = Bundle.main.url(forAuxiliaryExecutable: Launch.helper) else {
            throw LaunchError(L("Could not find \(launch.program). Check that it runs in a terminal.", "找不到 \(launch.program),請確認終端機裡可以執行它。"))
        }
        problem = nil
        channelAnswered = false
        let broker = SecretBroker.make(for: host, launch: launch, environment: env)
        // Nobody expects a password window from pressing Tab: only what is saved is used.
        return CommandChannel(try SFTPConnection(launch, program: program, helper: helper, environment: env, ask: { [weak self] q in
            if case .secret(let prompt) = q, let known = broker?.answer(prompt) { return known }
            if case .notice = q { return nil }
            DispatchQueue.main.async { self?.problem = L("The host asks for a password that is not saved", "主機要求輸入密碼,但沒有儲存") }
            return nil
        }, explain: { SFTPConnection.reason($0, otherwise: L("Could not connect", "無法連線")) }, onEnd: { [weak self] reason in
            if let reason { self?.problem = reason }
        }))
    }

    /// Also when the terminal's own connection ends.
    func close() {
        idle?.invalidate()
        idle = nil
        channel?.close()
        channel = nil
        channelAnswered = false
    }

    func reset() { close(); answers = [:]; found = [:]; pausedUntil = .distantPast }
    deinit { channel?.close(); idle?.invalidate() }

    // MARK: Tools that are new

    private var found: [String: Bool] = [:]

    /// A tool that could be asked if the user agrees. Looks for it in the background the first time.
    func newTool(_ line: String, known: (String) -> Bool) -> String? {
        guard Self.isOn, let name = ToolQuery.unknownProgram(line), !known(name), !Self.allowed.contains(name), !Self.denied.contains(name), isAtHome else { return nil }
        if let yes = found[name] { return yes ? name : nil }
        found[name] = false
        switch place {
        case .nowhere: break
        case .here:
            ShellEnvironment.shared.whenReady { env in
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    guard let path = ShellEnvironment.find(name, in: env), !path.hasPrefix("/bin/"), !path.hasPrefix("/usr/bin/"), ToolQuery.canBeAsked(URL(fileURLWithPath: path)) else { return }
                    DispatchQueue.main.async { self?.found[name] = true }
                }
            }
        case .there:
            // Not worth a connection of its own.
            guard let channel, channelAnswered else { found[name] = nil; return nil }
            channel.run(ToolQuery.check(name) + " && echo yes", limit: 8) { text in
                if text?.trimmed == "yes" { DispatchQueue.main.async { [weak self] in self?.found[name] = true } }
            }
        }
        return nil
    }
}
