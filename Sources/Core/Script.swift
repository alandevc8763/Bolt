import Foundation

/// What a script may do to its terminal. Called from the script's own threads.
protocol ScriptTerminal: AnyObject {
    func scriptSend(_ text: String)
    func scriptBreak()
    func scriptScreen() -> String
    func scriptAsk(_ message: String, secret: Bool, initial: String) -> String?
}

struct ScriptMatch { var index: Int, before: String, groups: [String?] }

/// Finds a pattern in the output: its range and the captured groups, whole match first.
typealias ScriptPattern = (NSString) throws -> (range: NSRange, groups: [String?])?

/// Runs one automation against one session. JavaScript runs in-process; shell and Python
/// run as separate programs that call back over a private socket. Both use the operations
/// below, so they behave the same.
final class ScriptRunner {
    enum Outcome: Equatable { case finished, stopped, failed(String) }
    enum Source {
        case javaScript(String)
        /// `support` holds bolt.py and bin/bolt; `helper` is the bolt-connect program.
        case program(file: URL, support: URL, helper: URL, environment: () -> [String: String])
    }

    let info: [String: String]
    private let source: Source
    private weak var terminal: ScriptTerminal?
    private let onLog: (String) -> Void
    private let onEnd: (Outcome) -> Void

    let lock = NSCondition()
    private var output = "" as NSString // not yet consumed by waitFor and friends
    private var filter = PlainText()
    private(set) var stopped = false
    private var disconnected = false
    /// Set by external programs; terminates them when the script is stopped.
    var onStop: (() -> Void)?
    private static let outputLimit = 1 << 20

    /// Callbacks arrive on the main queue. Each log call is one or more whole lines.
    init(source: Source, info: [String: String], terminal: ScriptTerminal,
         onLog: @escaping (String) -> Void, onEnd: @escaping (Outcome) -> Void) {
        self.source = source; self.info = info; self.terminal = terminal; self.onLog = onLog; self.onEnd = onEnd
    }

    func start() {
        let thread = Thread { [self] in
            let failure: String?
            switch source {
            case .javaScript(let text): failure = runJavaScript(text)
            case .program(let file, let support, let helper, let environment):
                failure = ScriptProcess(runner: self, support: support, helper: helper).run(file, environment())
            }
            lock.lock()
            let outcome = stopped ? Outcome.stopped : failure.map(Outcome.failed) ?? .finished
            lock.unlock()
            DispatchQueue.main.async { self.onEnd(outcome) }
        }
        thread.name = "bolt.script"
        thread.stackSize = 4 << 20
        thread.start()
    }

    func stop() {
        lock.lock()
        stopped = true
        let action = onStop
        lock.broadcast()
        lock.unlock()
        action?()
    }

    func sessionEnded() { lock.lock(); disconnected = true; lock.broadcast(); lock.unlock() }

    func receive(_ bytes: [UInt8]) {
        lock.lock()
        let text = filter.feed(bytes)
        if !text.isEmpty {
            let all = output.appending(text) as NSString
            output = all.length > Self.outputLimit ? all.substring(from: all.length - Self.outputLimit / 2) as NSString : all
            lock.broadcast()
        }
        lock.unlock()
    }

    // MARK: Operations

    private func check() throws {
        lock.lock(); defer { lock.unlock() }
        if stopped { throw LaunchError(L("The script was stopped", "腳本已停止")) }
        if disconnected { throw LaunchError(L("Connection ended", "連線已結束")) }
    }

    /// nil comes from a cancelled prompt, and must never reach a password field as text.
    func send(_ text: String?) throws {
        try check()
        guard let text else { throw LaunchError(L("Cancelled, nothing was sent", "已取消,沒有送出任何文字")) }
        terminal?.scriptSend(text)
    }

    func sendBreak() throws { try check(); terminal?.scriptBreak() }
    func screen() throws -> String { try check(); return terminal?.scriptScreen() ?? "" }
    func log(_ text: String) { DispatchQueue.main.async { self.onLog(text) } }
    /// Slows a flood of output down to what the app can show. Not for the main thread.
    func logAndWait(_ text: String) { DispatchQueue.main.sync { self.onLog(text) } }

    func ask(_ message: String, secret: Bool, initial: String = "") throws -> String? {
        try check()
        let answer = terminal?.scriptAsk(message, secret: secret, initial: initial)
        try check()
        return answer
    }

    func sleep(_ seconds: TimeInterval) throws {
        let end = Date().addingTimeInterval(seconds)
        lock.lock()
        while !stopped, !disconnected, lock.wait(until: end) {}
        lock.unlock()
        try check()
    }

    static func clamp(_ seconds: Double?) -> TimeInterval {
        guard let seconds, seconds.isFinite else { return 30 }
        return min(max(seconds, 0), 86_400)
    }

    static func literal(_ text: String) throws -> ScriptPattern {
        guard !text.isEmpty else { throw LaunchError(L("Cannot wait for empty text", "不能等待空字串")) }
        return { output in
            let r = output.range(of: text, options: .literal)
            return r.location == NSNotFound ? nil : (r, [text])
        }
    }

    static func regex(_ pattern: String) throws -> ScriptPattern {
        guard let re = try? NSRegularExpression(pattern: pattern) else { throw LaunchError(L("Invalid regular expression: \(pattern)", "正規表示式有誤:\(pattern)")) }
        return { output in
            guard let m = re.firstMatch(in: output as String, range: NSRange(location: 0, length: output.length)) else { return nil }
            return (m.range, (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? nil : output.substring(with: m.range(at: $0)) })
        }
    }

    /// Waits for the earliest match and consumes output through it; nil means timeout.
    func wait(_ patterns: [ScriptPattern], _ timeout: TimeInterval) throws -> ScriptMatch? {
        guard !patterns.isEmpty else { throw LaunchError(L("Nothing to wait for was given", "沒有指定要等待的內容")) }
        let deadline = Date().addingTimeInterval(timeout)
        lock.lock()
        while true {
            if stopped { lock.unlock(); throw LaunchError(L("The script was stopped", "腳本已停止")) }
            let text = output
            lock.unlock() // patterns may run JavaScript, so not under the lock

            var best: (index: Int, range: NSRange, groups: [String?])?
            for (i, find) in patterns.enumerated() {
                if let hit = try find(text), best == nil || hit.range.location < best!.range.location { best = (i, hit.range, hit.groups) }
            }

            lock.lock()
            if let best {
                let end = best.range.location + best.range.length
                // Output may have grown meanwhile; drop exactly what was examined.
                if output.length >= end, output.hasPrefix(text.substring(to: end)) { output = output.substring(from: end) as NSString }
                lock.unlock()
                return ScriptMatch(index: best.index, before: text.substring(to: best.range.location), groups: best.groups)
            }
            if output.length != text.length { continue }
            if disconnected { lock.unlock(); throw LaunchError(L("Connection ended", "連線已結束")) }
            if !lock.wait(until: deadline), Date() >= deadline { lock.unlock(); return nil }
        }
    }
}
