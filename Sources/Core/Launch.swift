import Foundation

struct LaunchError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// The resolved program and arguments for a host. No shell is involved except for
/// `.command`, so field values can never be reinterpreted as shell syntax.
struct Launch: Equatable {
    var program: String
    var args: [String]

    /// With `forward`, the connection only carries that port forward and runs no shell.
    static func resolve(_ host: Host, shell: String, forward: Forward? = nil) throws -> Launch {
        if forward != nil, host.kind != .ssh, host.kind != .gcloud {
            throw LaunchError("只有 SSH 和 gcloud 主機可以做轉發")
        }
        switch host.kind {
        case .local:
            return Launch(program: shell, args: ["-l"])

        case .command:
            let line = host.command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { throw LaunchError("請輸入要執行的指令") }
            // Login + interactive so the user's PATH, aliases and functions apply.
            return Launch(program: shell, args: ["-l", "-i", "-c", line])

        case .ssh:
            var args: [String] = []
            let port = host.port.trimmed
            if !port.isEmpty {
                guard let n = Int(port), (1...65535).contains(n) else { throw LaunchError("連接埠必須是 1–65535") }
                args += ["-p", port]
            }
            if !host.identityFile.trimmed.isEmpty { args += ["-i", expandTilde(host.identityFile.trimmed)] }
            if !host.jumpHost.trimmed.isEmpty { args += ["-J", host.jumpHost.trimmed] }
            args += try forward?.sshArguments() ?? []
            args += try ShellWords.split(host.sshArgs)
            let remote = forward == nil ? host.remoteCommand.trimmed : ""
            if !remote.isEmpty { args.append("-t") }
            args += ["--", try target(host, what: "主機位址")]
            if !remote.isEmpty { args.append(remote) }
            return Launch(program: "ssh", args: args)

        case .gcloud:
            var args = ["compute", "ssh", try target(host, what: "執行個體名稱")]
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

    /// Copy-pasteable form, shown in the editor as a live preview.
    var preview: String {
        // For custom commands the interesting part is the line itself.
        if args.count == 4, args[2] == "-c" { return args[3] }
        return ([program] + args).map(ShellWords.quote).joined(separator: " ")
    }

    private static func target(_ host: Host, what: String) throws -> String {
        let address = host.address.trimmed, user = host.user.trimmed
        guard !address.isEmpty else { throw LaunchError("請輸入\(what)") }
        // A leading dash would be parsed as an option (e.g. -oProxyCommand=…).
        guard !address.hasPrefix("-"), !user.hasPrefix("-") else { throw LaunchError("\(what)與使用者不能以「-」開頭") }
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
                    guard let next = it.next() else { throw LaunchError("參數結尾有多餘的反斜線") }
                    if !"\"\\$`".contains(next) { current.append("\\") }
                    current.append(next)
                } else { current.append(ch) }
            } else if ch == "'" || ch == "\"" {
                quote = ch; inWord = true
            } else if ch == "\\" {
                guard let next = it.next() else { throw LaunchError("參數結尾有多餘的反斜線") }
                current.append(next); inWord = true
            } else if ch.isWhitespace {
                if inWord { words.append(current); current = ""; inWord = false }
            } else {
                current.append(ch); inWord = true
            }
        }
        guard quote == nil else { throw LaunchError("參數的引號沒有成對") }
        if inWord { words.append(current) }
        return words
    }

    static func quote(_ word: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@%+=:,./-_~")
        if !word.isEmpty, word.unicodeScalars.allSatisfy(safe.contains) { return word }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
