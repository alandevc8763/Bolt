import Foundation

/// Which host a forward goes through: one saved in Bolt, or an ssh config alias.
enum HostRef: Codable, Hashable {
    case saved(UUID)
    case sshConfig(String)
}

enum ForwardKind: String, Codable, CaseIterable, Identifiable {
    case local, remote, dynamic
    var id: String { rawValue }
    var label: String {
        switch self {
        case .local: return L("Local → Remote", "本機 → 遠端")
        case .remote: return L("Remote → Local", "遠端 → 本機")
        case .dynamic: return L("SOCKS Proxy", "SOCKS 代理")
        }
    }
    var explanation: String {
        switch self {
        case .local: return L("Connections to the port on this Mac go to the target from the remote host.", "連到這台電腦的連接埠,會從遠端主機連往目標。")
        case .remote: return L("Connections to the port on the remote host go to the target from this Mac.", "連到遠端主機的連接埠,會從這台電腦連往目標。")
        case .dynamic: return L("Opens a SOCKS5 proxy on this Mac. Traffic leaves from the remote host.", "在這台電腦開一個 SOCKS5 代理,流量從遠端主機出去。")
        }
    }
}

struct Forward: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var kind: ForwardKind = .local
    var host: HostRef?
    var bindAddress = ""
    var listenPort = ""
    var targetHost = "localhost"
    var targetPort = ""
    var autoReconnect = true

    init() {}

    // Tolerant, like Host: files from other versions must still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func s(_ k: CodingKeys, _ fallback: String = "") throws -> String { try c.decodeIfPresent(String.self, forKey: k) ?? fallback }
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try s(.name)
        kind = try c.decode(ForwardKind.self, forKey: .kind)
        host = try c.decodeIfPresent(HostRef.self, forKey: .host)
        bindAddress = try s(.bindAddress)
        listenPort = try s(.listenPort)
        targetHost = try s(.targetHost, "localhost")
        targetPort = try s(.targetPort)
        autoReconnect = try c.decodeIfPresent(Bool.self, forKey: .autoReconnect) ?? true
    }

    /// Printed by ssh itself (LocalCommand) once it has logged in and set up its forwards.
    static let readyMarker = "BOLT_FORWARD_READY"

    var displayName: String { name.trimmed.isEmpty ? summary : name }

    var summary: String {
        let listen = (bindAddress.trimmed.isEmpty ? "" : bindAddress.trimmed + ":") + listenPort
        switch kind {
        case .local: return "\(listen) → \(targetHost):\(targetPort)"
        case .remote: return L("Remote \(listen) → \(targetHost):\(targetPort)", "遠端 \(listen) → \(targetHost):\(targetPort)")
        case .dynamic: return "SOCKS \(listen)"
        }
    }

    /// True when machines other than the listening one can reach the port.
    var isExposed: Bool { !["", "localhost", "127.0.0.1", "::1"].contains(bindAddress.trimmed) }

    func sshArguments() throws -> [String] {
        var spec = try Self.port(listenPort, L("listen port", "監聽連接埠"))
        if !bindAddress.trimmed.isEmpty { spec = try Self.address(bindAddress, L("Listen Address", "監聽位址")) + ":" + spec }
        if kind != .dynamic {
            spec += ":" + (try Self.address(targetHost, L("target host", "目標主機"))) + ":" + (try Self.port(targetPort, L("target port", "目標連接埠")))
        }
        let flag = kind == .local ? "-L" : kind == .remote ? "-R" : "-D"
        return ["-N", "-T", flag, spec,
                "-o", "ExitOnForwardFailure=yes",
                "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
                // A shared master connection would keep the port open after we stop.
                "-o", "ControlMaster=no", "-o", "ControlPath=none",
                "-o", "PermitLocalCommand=yes", "-o", "LocalCommand=echo " + Self.readyMarker]
    }

    static func port(_ s: String, _ what: String) throws -> String {
        guard let n = Int(s.trimmed), (1...65535).contains(n) else { throw LaunchError(L("The \(what) must be 1–65535", "\(what)必須是 1–65535")) }
        return String(n)
    }

    private static func address(_ s: String, _ what: String) throws -> String {
        let a = s.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !a.isEmpty else { throw LaunchError(L("Enter the \(what)", "請輸入\(what)")) }
        guard !a.contains(where: { $0.isWhitespace || $0 == "/" }) else { throw LaunchError(L("Invalid \(what)", "\(what)的格式不正確")) }
        return a.contains(":") ? "[\(a)]" : a
    }
}
