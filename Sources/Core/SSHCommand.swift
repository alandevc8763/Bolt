import Foundation

enum SSHCommand {
    /// A host for a pasted "ssh …", or for just "user@host" or an IPv4 address; nil if it is anything else
    /// or cannot be taken apart exactly.
    static func host(fromCommand line: String) -> Host? {
        guard !line.contains(where: { "|;&$`<>()*?{}\n".contains($0) }), let words = try? ShellWords.split(line), let first = words.first else { return nil }
        var h = Host(name: "", kind: .ssh)
        if words.count == 1, first.range(of: #"^([\w.-]+@[\w.-]+|\d{1,3}(\.\d{1,3}){3})$"#, options: .regularExpression) != nil {
            return setTarget(first, of: &h) ? h : nil
        }
        guard (first as NSString).lastPathComponent == "ssh" else { return nil }
        let fields: [Character: WritableKeyPath<Host, String>] = ["p": \.port, "l": \.user, "i": \.identityFile, "J": \.jumpHost]
        var extra: [String] = [], target: String?
        var rest = words.dropFirst()
        while let w = rest.popFirst() {
            // Anything after the host is a remote command. It would run again on every connection,
            // so it stays a visible command line. ssh also takes options after the host.
            guard w.hasPrefix("-") else { if target != nil { return nil }; target = w; continue }
            guard let flag = w.dropFirst().first, w != "--" else { return nil }
            if "BbcDEeFIiJLlmoPpRSw".contains(flag) {
                guard let value = w.count > 2 ? String(w.dropFirst(2)) : rest.popFirst(), !value.isEmpty else { return nil }
                if let field = fields[flag] {
                    guard h[keyPath: field].isEmpty else { return nil }
                    h[keyPath: field] = value
                } else { extra += ["-\(flag)", value.hasPrefix("~") ? (value as NSString).expandingTildeInPath : value] }
            } else {
                guard w.dropFirst().allSatisfy({ "46AaCgKkMnqTtvXxYy".contains($0) }) else { return nil }
                extra.append(w)
            }
        }
        guard h.port.isEmpty || Int(h.port) != nil, let target, setTarget(target, of: &h) else { return nil }
        h.sshArgs = extra.map(ShellWords.quote).joined(separator: " ")
        return h
    }

    private static func setTarget(_ s: String, of h: inout Host) -> Bool {
        guard !s.contains("://") else { return false }
        // Like ssh, split at the last "@": user names may contain one.
        guard let at = s.lastIndex(of: "@") else { h.address = s; return true }
        guard h.user.isEmpty, at != s.startIndex, s.index(after: at) != s.endIndex else { return false }
        h.user = String(s[..<at]); h.address = String(s[s.index(after: at)...])
        return true
    }
}
