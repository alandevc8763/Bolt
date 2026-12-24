import Foundation

/// How to find out whether a host can be reached without running anything of the user's on it.
enum ConnectionProbe: Equatable {
    /// Logs in without opening a shell, and prints `marker` on this Mac once that worked.
    case ssh(Launch)
    /// Opens a shell through Session Manager, which has no other way to log in, and leaves it.
    case aws(Launch)
    case port(host: String, port: String)
    case device(String)

    static let marker = "BOLT_LOGIN_OK"

    init(_ host: Host) throws {
        var host = host
        host.remoteCommand = ""
        switch host.kind {
        case .ssh, .gcloud, .command: self = .ssh(try Launch.login(host))
        case .aws:
            guard !host.awsArgs.contains("--document-name"), !host.awsArgs.contains("--parameters") else { throw LaunchError(Self.unsupported) }
            self = .aws(try Launch.resolve(host, shell: ""))
        case .telnet, .mainframe:
            _ = try Launch.resolve(host, shell: "")
            self = .port(host: host.address.trimmed, port: host.port.trimmed.isEmpty ? "23" : host.port.trimmed)
        case .serial:
            _ = try Launch.resolve(host, shell: "")
            self = .device(host.address.trimmed)
        case .local: throw LaunchError(Self.unsupported)
        }
    }

    static let unsupported = L("This command cannot be tested without running it", "這條指令要實際執行才知道結果,無法測試")

    // MARK: Session Manager

    enum SessionState: Equatable { case waiting, needsCode(String), ready }

    /// What the aws command shows so far. `codes`: how many MFA codes were already entered.
    static func session(_ output: String, codes: Int) -> SessionState {
        let text = plain(output)
        if let start = text.range(of: #"Starting session with SessionId: [^\n]*\n"#, options: .regularExpression) {
            let shell = String(text[start.upperBound...]).trimmed
            return shell.isEmpty || shell.contains("Cannot perform start session") || shell.contains("SessionId") ? .waiting : .ready
        }
        let prompts = text.components(separatedBy: "\n").filter { $0.contains("Enter MFA code for") }
        return prompts.count > codes ? .needsCode(prompts.last!.trimmed) : .waiting
    }

    static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{1b}(\\[[0-9;?<>=]*[ -/]*[@-~]|[=>78])", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    // MARK: Errors

    /// The reason in plain words when Bolt knows it, followed by what the program printed.
    static func explain(_ output: String) -> String {
        let detail = SFTPConnection.reason(plain(output), otherwise: L("The connection ended without a message", "連線已結束,沒有顯示原因"))
        return hint(for: output).map { $0 + "\n" + detail } ?? detail
    }

    private static func hint(for output: String) -> String? {
        func has(_ s: String...) -> Bool { s.contains { output.localizedCaseInsensitiveContains($0) } }
        if has("REMOTE HOST IDENTIFICATION HAS CHANGED") { return L("The host key has changed. If the machine was rebuilt, remove the old key under Known Hosts.", "主機金鑰和之前不同。如果機器重建過,請到 Known Hosts 刪掉舊的。") }
        if has("Permission denied (", "Too many authentication failures") { return L("The login was refused. Check the user, key or password.", "登入被拒。請檢查使用者、金鑰或密碼。") }
        if has("Could not resolve hostname") { return L("This host name was not found.", "找不到這個主機名稱。") }
        if has("Connection refused") { return L("The machine answered, but nothing accepts connections on this port.", "機器有回應,但這個連接埠沒有服務。") }
        if has("timed out", "Operation timed out", "No route to host") { return L("No answer. Check the address, the network and the firewall.", "沒有回應。請檢查位址、網路和防火牆。") }
        if has("gcloud auth login", "Reauthentication") { return L("The gcloud login has expired. Run gcloud auth login in a terminal.", "gcloud 登入已過期。請在終端機執行 gcloud auth login。") }
        return AWS.hint(for: output)
    }
}
