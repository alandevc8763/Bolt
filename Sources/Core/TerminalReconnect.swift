import Foundation

/// Decides whether a terminal whose process ended lost its connection, and when to connect again.
/// Unlike a forward, a terminal usually ends because the user left, so a drop must be recognized for certain.
struct TerminalReconnect {
    enum Transport { case ssh, aws }
    enum Decision: Equatable { case stop, retry(TimeInterval), pause }

    static let delays: [TimeInterval] = [2, 5, 10, 30, 60]
    /// About a quarter of an hour. After that only a network change or the user starts another attempt.
    static let limit = 20

    private var attempts = 0
    /// Since a drop, until an attempt ends in any other way than failing to connect.
    private var isRetrying = false

    /// The network came back or the Mac woke up, so earlier failures say little.
    mutating func conditionsChanged() { attempts = 0 }

    /// `typed`: the user typed since this process started. `lasted`: how long it ran.
    mutating func next(_ transport: Transport, exitCode: Int32?, output: String, typed: Bool, lasted: TimeInterval) -> Decision {
        let text = Self.plain(output)
        if Self.isDrop(transport, exitCode: exitCode, text) {
            // Reconnecting an unused session after every idle timeout would go on forever.
            if transport == .aws, exitCode == 0, !typed { isRetrying = false; return .stop }
            // A server that lets us in and hangs up at once must not be hammered.
            if lasted >= 30 { attempts = 0 }
            isRetrying = true
        } else {
            guard isRetrying, !typed, Self.isFailedAttempt(transport, exitCode: exitCode, text), !ReconnectPolicy.needsUser(text), !Self.asked(text) else {
                isRetrying = false
                attempts = 0
                return .stop
            }
        }
        guard attempts < Self.limit else { return .pause }
        defer { attempts += 1 }
        return .retry(Self.delays[min(attempts, Self.delays.count - 1)])
    }

    /// An established connection was lost, as opposed to closed by logging out.
    private static func isDrop(_ transport: Transport, exitCode: Int32?, _ text: String) -> Bool {
        switch transport {
        case .ssh:
            // Logging out also ends with 255 when that was the status of the last command, for example
            // another ssh. So the last thing printed must be ssh saying that the connection was lost.
            guard exitCode == 255 else { return false }
            let own = text.components(separatedBy: "\nRecommendation: To check for possible causes")[0] // gcloud
            let last = lines(own).last { !matches($0, #"^Connection to \S+ closed\.$|^(ERROR|WARNING): "#) }
            return last.map { matches($0, #"Connection to \S+ closed by remote host\.$|client_loop: send disconnect: |Timeout, server \S+ not responding\.$|Read from remote host \S+: |packet_write_wait: "#) } ?? false
        case .aws:
            guard let exitCode, exitCode < 128 || exitCode == 255 else { return false }
            // Idle sessions end with 0, like a logout.
            if exitCode == 0 { return lines(text).suffix(3).contains { matches($0, #"^Session(Id)?: .*(timed out|inactivity|maximum .*duration)"#) } }
            return text.contains("Starting session with SessionId") && !text.contains("Exiting session with sessionId")
        }
    }

    /// Never got as far as a shell.
    private static func isFailedAttempt(_ transport: Transport, exitCode: Int32?, _ text: String) -> Bool {
        guard let exitCode, exitCode != 0, exitCode < 128 || exitCode == 255 else { return false }
        return transport == .aws ? !text.contains("Starting session with SessionId") : !lines(text).contains { matches($0, #"^Connection to \S+ closed\.$"#) }
    }

    /// Waiting for an answer nobody gave; asking again and again would not help.
    private static func asked(_ text: String) -> Bool { matches(text, #"(?i)(password|passphrase|verification code|passcode|one-time|\botp\b)[^\n]*:|\(yes/no"#) }

    private static func lines(_ text: String) -> [String] { text.components(separatedBy: .newlines).map(\.trimmed).filter { !$0.isEmpty } }
    private static func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }
    private static func plain(_ s: String) -> String { s.replacingOccurrences(of: "\u{1b}(\\[[0-9;?<>=]*[ -/]*[@-~]|[=>78])", with: "", options: .regularExpression).replacingOccurrences(of: "\r", with: "\n") }
}

extension Host {
    /// How a dropped terminal of this host is recognized; nil if Bolt cannot tell.
    var transport: TerminalReconnect.Transport? {
        switch kind {
        case .ssh, .gcloud: return .ssh
        case .aws: return .aws
        // A pasted "ssh …" or "gcloud compute ssh …" without a remote command, which would run again.
        case .command: return (try? Launch.scp(self, upload: false, path: "x")) != nil ? .ssh : nil
        default: return nil
        }
    }

    /// Repeating a command or script without being asked could do harm, unless it only opens a shell.
    var repeatsWork: Bool { !loginScript.isEmpty || !(remoteCommand.trimmed.isEmpty || Self.opensShell(remoteCommand)) }

    /// The user's choice for this host, or else the general setting.
    func reconnects(byDefault: Bool) -> Bool { transport != nil && (autoReconnect ?? (byDefault && !repeatsWork)) }

    static func opensShell(_ command: String) -> Bool {
        // Such as "tmux attach || tmux".
        let choices = command.components(separatedBy: "||")
        if choices.count > 1 { return choices.allSatisfy(opensShell) }
        guard !command.contains(where: { ";|&<>()$`\n".contains($0) }), let words = try? ShellWords.split(command) else { return false }
        return opensShell(words[...])
    }

    private static func opensShell(_ words: ArraySlice<String>) -> Bool {
        guard let first = words.first else { return false }
        var rest = words.dropFirst()
        let runsCommand = rest.contains { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("c") || $0.hasPrefix("--command") }
        switch (first as NSString).lastPathComponent {
        case "bash", "zsh", "sh", "fish", "ksh", "ash", "dash": return !runsCommand && rest.allSatisfy { $0.hasPrefix("-") }
        case "su": return !runsCommand
        case "tmux", "screen", "zellij", "byobu": return true
        case "exec": return opensShell(rest)
        case "sudo":
            var asShell = false
            while let option = rest.first, option.hasPrefix("-") {
                rest = rest.dropFirst()
                if option == "-u" || option == "-g" { rest = rest.dropFirst() }
                if ["-i", "-s", "--login", "--shell"].contains(option) { asShell = true }
            }
            return rest.isEmpty ? asShell : opensShell(rest)
        default: return false
        }
    }
}

extension Launch {
    /// Lets ssh notice a dead connection within two minutes instead of hanging, and keeps idle ones from being
    /// cut. Pasted commands and hosts whose settings already mention this are left as they are.
    /// Without `sshConfig` nothing is added: the host does not reconnect.
    func keepingAlive(_ host: Host, sshConfig: String?) -> Launch {
        guard let sshConfig, host.kind == .ssh || host.kind == .gcloud, !(host.sshArgs + host.gcloudArgs + sshConfig).localizedCaseInsensitiveContains("ServerAlive") else { return self }
        let options = ["-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=4"]
        var copy = self
        if host.kind == .ssh { copy.args = options + args }
        else if let i = args.firstIndex(of: "--") { copy.args.insert(contentsOf: options, at: i + 1) }
        else { copy.args += ["--"] + options }
        return copy
    }
}
