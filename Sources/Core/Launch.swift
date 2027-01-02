import Foundation

/// The resolved program and arguments for a host. No shell is involved except for
/// `.command`, so field values can never be reinterpreted as shell syntax.
struct Launch: Hashable {
    var program: String
    var args: [String]

    /// Ships inside the app bundle; everything else is looked up in the user's PATH.
    static let helper = "bolt-connect"

    /// With `forward`, the connection only carries that port forward and runs no shell.
    static func resolve(_ host: Host, shell: String, forward: Forward? = nil) throws -> Launch {
        if forward != nil, !host.kind.canForward {
            throw LaunchError(L("Only SSH, gcloud and AWS SSM hosts can be used for forwarding", "只有 SSH、gcloud 和 AWS SSM 主機可以做轉發"))
        }
        let host = try host.withIdentity()
        switch host.kind {
        case .local:
            return Launch(program: shell, args: ["-l"])

        case .command:
            let line = host.command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { throw LaunchError(L("Enter a command to run", "請輸入要執行的指令")) }
            // Login + interactive so the user's PATH, aliases and functions apply.
            return Launch(program: shell, args: ["-l", "-i", "-c", line])

        case .aws:
            return Launch(program: "aws", args: try AWS.arguments(for: host, forward: forward))

        case .telnet:
            let address = try target(host, what: L("host address", "主機位址"), withUser: false)
            return Launch(program: helper, args: ["telnet", address, try port(host) ?? "23"])

        case .serial:
            let device = host.address.trimmed
            guard device.hasPrefix("/dev/") else { throw LaunchError(L("Choose a serial device", "請選擇序列埠裝置")) }
            return Launch(program: helper, args: ["serial", device] + host.serial.arguments)

        case .mainframe:
            // c3270 syntax: [L:][LU@]host[:port]
            var name = try target(host, what: L("host address", "主機位址"), withUser: false)
            guard !(name + host.luName).contains(where: { $0.isWhitespace || $0 == "@" }) else { throw LaunchError(L("Invalid host address or LU name", "主機位址或 LU 名稱的格式不正確")) }
            if name.contains(":"), !name.hasPrefix("[") { name = "[\(name)]" }
            if !host.luName.trimmed.isEmpty { name = host.luName.trimmed + "@" + name }
            if host.useTLS { name = "L:" + name }
            if let port = try port(host) { name += ":" + port }
            return Launch(program: "c3270", args: try ShellWords.split(host.extraArgs) + [name])

        case .ssh:
            var args: [String] = []
            if let port = try port(host) { args += ["-p", port] }
            if !host.identityFile.trimmed.isEmpty { args += ["-i", expandTilde(host.identityFile.trimmed)] }
            if !host.jumpHost.trimmed.isEmpty { args += ["-J", host.jumpHost.trimmed] }
            // Offering every key first can use up the server's attempts before the password is tried.
            if host.identityFile.trimmed.isEmpty, let i = host.identity, Identity.all[i]?.hasPassword == true {
                args += ["-o", "PreferredAuthentications=password,keyboard-interactive,publickey"]
            }
            args += try forward?.sshArguments() ?? []
            args += try ShellWords.split(host.sshArgs)
            let remote = forward == nil ? host.remoteCommand.trimmed : ""
            if !remote.isEmpty { args.append("-t") }
            args += ["--", try target(host, what: L("host address", "主機位址"))]
            if !remote.isEmpty { args.append(remote) }
            return Launch(program: "ssh", args: args)

        case .gcloud:
            var args = ["compute", "ssh", try target(host, what: L("instance name", "執行個體名稱"))]
            if !host.project.trimmed.isEmpty { args.append("--project=" + host.project.trimmed) }
            if !host.zone.trimmed.isEmpty { args.append("--zone=" + host.zone.trimmed) }
            switch host.route {
            case .automatic: break
            case .iap: args.append("--tunnel-through-iap")
            case .internalIP: args.append("--internal-ip")
            }
            if !host.identityFile.trimmed.isEmpty {
                args.append("--ssh-key-file=" + expandTilde(host.identityFile.trimmed))
            }
            args += try ShellWords.split(host.gcloudArgs)
            var ssh = try (forward?.sshArguments() ?? []) + ShellWords.split(host.sshArgs)
            let remote = forward == nil ? host.remoteCommand.trimmed : ""
            if !remote.isEmpty { ssh += ["-t", remote] }
            if !ssh.isEmpty { args += ["--"] + ssh }
            return Launch(program: "gcloud", args: args)
        }
    }

    /// The same connection, but speaking SFTP on standard input and output.
    static func sftp(_ host: Host) throws -> Launch { try files(host, scp: nil) }

    /// The same connection, running `scp` on the server for one transfer.
    static func scp(_ host: Host, upload: Bool, path: String) throws -> Launch {
        var path = path.trimmed
        if path.isEmpty || path == "~" { path = "." }
        // Quoting would keep the remote shell from expanding "~", and relative paths start there anyway.
        if path.hasPrefix("~/") { path = "./" + path.dropFirst(2) } else if path.hasPrefix("-") { path = "./" + path }
        guard !path.contains(where: \.isNewline) else { throw LaunchError(L("The path cannot contain line breaks", "路徑不能包含換行")) }
        // With -d, uploading to a folder that does not exist fails instead of creating a file by that name.
        return try files(host, scp: "scp -r \(upload ? "-d -t" : "-f") " + ShellWords.quote(path))
    }

    /// What ssh takes as host and remote command, skipping its options.
    static func sshOperands(_ args: some Sequence<String>) -> [String] {
        var out: [String] = [], rest = Array(args)[...]
        while let a = rest.popFirst() {
            if out.count > 1 { out.append(a) } // inside the remote command
            else if a == "--" { out += rest; break }
            else if a.hasPrefix("-"), a.count > 1 {
                let value = a.dropFirst().firstIndex { "BbcDEeFIiJLlmOoPpQRSWw".contains($0) }
                if let value, a.index(after: value) == a.endIndex { rest = rest.dropFirst() }
            } else { out.append(a) }
        }
        return out
    }

    /// The same connection, but it only logs in: no shell, no command, no forwards.
    static func login(_ host: Host) throws -> Launch {
        let flags = ["-N", "-T", "-o", "RemoteCommand=none", "-o", "ClearAllForwardings=yes", "-o", "ConnectTimeout=20",
                     // A shared connection that is already open would prove nothing.
                     "-o", "ControlMaster=no", "-o", "ControlPath=none",
                     "-o", "PermitLocalCommand=yes", "-o", "LocalCommand=echo " + ConnectionProbe.marker]
        let launch = try background(host, flags: flags, tail: [], allowsCommand: true, unsupported: ConnectionProbe.unsupported)
        // With -f, ssh would stay behind in the background.
        guard !launch.args.contains(where: { $0.range(of: "^-[46AaCGgKkMNnqsTtVvXxYy]*f", options: .regularExpression) != nil }) else { throw LaunchError(ConnectionProbe.unsupported) }
        return launch
    }

    /// The same connection, with a plain shell that reads commands from standard input.
    static func commands(_ host: Host) throws -> Launch {
        guard host.kind != .aws else { throw LaunchError(unsupported) }
        return try files(host, scp: CommandChannel.remoteCommand)
    }

    private static func files(_ host: Host, scp command: String?) throws -> Launch {
        // First, because ssh keeps the first value it sees. With -s in front, a remote command
        // hidden in the user's arguments becomes an unknown subsystem name and is never run.
        // scp has no such protection, so there such arguments are refused.
        let flags = ["-T", "-o", "RemoteCommand=none", "-o", "ClearAllForwardings=yes", "-o", "PermitLocalCommand=no",
                     "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3"] + (command == nil ? ["-s"] : [])
        return try background(host, flags: flags, tail: [command ?? "sftp"], allowsCommand: command == nil, unsupported: unsupported)
    }

    /// Adds flags in front of the user's own ssh arguments, and `tail` after them.
    private static func background(_ host: Host, flags: [String], tail: [String], allowsCommand: Bool, unsupported: String) throws -> Launch {
        var host = host
        host.remoteCommand = ""
        var launch: Launch
        switch host.kind {
        case .ssh, .gcloud: launch = try resolve(host, shell: "")
        case .aws: launch = Launch(program: "ssh", args: try AWS.sshArguments(for: host))
        case .command:
            // A pasted "ssh …" or "gcloud compute ssh …", as long as it needs no shell.
            let line = host.command.trimmed
            guard !line.contains(where: { "|;&$`<>()*?\n".contains($0) }), let words = try? ShellWords.split(line), let program = words.first else {
                throw LaunchError(unsupported)
            }
            launch = Launch(program: program, args: Array(words.dropFirst()))
        default: throw LaunchError(unsupported)
        }
        switch (launch.program as NSString).lastPathComponent {
        case "ssh":
            guard allowsCommand || sshOperands(launch.args).count == 1 else { throw LaunchError(unsupported) }
            launch.args = flags + launch.args + tail
        case "gcloud":
            let separator = launch.args.firstIndex(of: "--") ?? launch.args.count
            let own = launch.args[..<separator], ssh = launch.args[separator...].dropFirst()
            guard own.filter({ !$0.hasPrefix("-") }).starts(with: ["compute", "ssh"]) || own.filter({ !$0.hasPrefix("-") }).dropFirst().starts(with: ["compute", "ssh"]),
                  !own.contains(where: { $0.hasPrefix("--command") || $0 == "--dry-run" || $0 == "--container" || $0.hasPrefix("--container=") }) else {
                throw LaunchError(unsupported)
            }
            guard allowsCommand || sshOperands(ssh).isEmpty else { throw LaunchError(unsupported) }
            let options: [String] = own + ["--"] + flags
            launch.args = options + ssh + tail
        default: throw LaunchError(unsupported)
        }
        return launch
    }

    private static let unsupported = L("File transfer only works over SSH, gcloud and AWS SSM connections", "檔案傳輸只支援 SSH、gcloud 和 AWS SSM 連線")

    /// Copy-pasteable form, shown in the editor as a live preview.
    var preview: String {
        // For custom commands the interesting part is the line itself.
        if args.count == 4, args[2] == "-c" { return args[3] }
        return ([program] + args).map(ShellWords.quote).joined(separator: " ")
    }

    private static func port(_ host: Host) throws -> String? {
        let port = host.port.trimmed
        if port.isEmpty { return nil }
        guard let n = Int(port), (1...65535).contains(n) else { throw LaunchError(L("The port must be 1–65535", "連接埠必須是 1–65535")) }
        return String(n)
    }

    private static func target(_ host: Host, what: String, withUser: Bool = true) throws -> String {
        let address = host.address.trimmed, user = withUser ? host.user.trimmed : ""
        guard !address.isEmpty else { throw LaunchError(L("Enter the \(what)", "請輸入\(what)")) }
        // A leading dash would be parsed as an option (e.g. -oProxyCommand=…).
        guard !address.hasPrefix("-"), !user.hasPrefix("-") else { throw LaunchError(L("The \(what) and user cannot start with “-”", "\(what)與使用者不能以「-」開頭")) }
        return user.isEmpty ? address : user + "@" + address
    }

    private static func expandTilde(_ path: String) -> String { (path as NSString).expandingTildeInPath }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// POSIX-style word splitting, enough for option fields. No expansion is performed.
enum ShellWords {
    static func split(_ input: String) throws -> [String] {
        var words: [String] = [], current = "", inWord = false
        var quote: Character?
        var it = input.makeIterator()
        while let ch = it.next() {
            if let q = quote {
                if ch == q { quote = nil }
                else if ch == "\\", q == "\"" {
                    guard let next = it.next() else { throw LaunchError(L("The options end with an extra backslash", "參數結尾有多餘的反斜線")) }
                    if !"\"\\$`".contains(next) { current.append("\\") }
                    current.append(next)
                } else { current.append(ch) }
            } else if ch == "'" || ch == "\"" {
                quote = ch; inWord = true
            } else if ch == "\\" {
                guard let next = it.next() else { throw LaunchError(L("The options end with an extra backslash", "參數結尾有多餘的反斜線")) }
                current.append(next); inWord = true
            } else if ch.isWhitespace {
                if inWord { words.append(current); current = ""; inWord = false }
            } else {
                current.append(ch); inWord = true
            }
        }
        guard quote == nil else { throw LaunchError(L("The options contain an unmatched quote", "參數的引號沒有成對")) }
        if inWord { words.append(current) }
        return words
    }

    static func quote(_ word: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@%+=:,./-_~")
        if !word.isEmpty, word.unicodeScalars.allSatisfy(safe.contains) { return word }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
