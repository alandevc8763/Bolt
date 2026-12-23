import Foundation

/// How a host is reached. Every kind resolves to a plain argv that runs in a PTY,
/// so anything that works in a terminal works here.
enum HostKind: String, Codable, CaseIterable, Identifiable {
    case ssh, gcloud, command, local
    var id: String { rawValue }

    var label: String {
        switch self {
        case .ssh: return "SSH"
        case .gcloud: return "gcloud"
        case .command: return "自訂指令"
        case .local: return "本機終端"
        }
    }

    var symbol: String {
        switch self {
        case .ssh: return "server.rack"
        case .gcloud: return "cloud"
        case .command: return "chevron.left.forwardslash.chevron.right"
        case .local: return "laptopcomputer"
        }
    }
}

enum GCloudRoute: String, Codable, CaseIterable, Identifiable {
    case automatic, iap, internalIP
    var id: String { rawValue }
    var label: String {
        switch self {
        case .automatic: return "自動"
        case .iap: return "IAP 通道"
        case .internalIP: return "內部 IP"
        }
    }
}

struct Host: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var group = ""
    var kind: HostKind = .ssh

    /// SSH hostname or alias, or GCE instance name.
    var address = ""
    var user = ""
    var port = ""
    var identityFile = ""
    var jumpHost = ""
    /// Extra flags for `ssh`; for gcloud these go after `--`.
    var sshArgs = ""

    var project = ""
    var zone = ""
    var route: GCloudRoute = .automatic
    var gcloudArgs = ""

    /// Full shell command line, used by `.command`.
    var command = ""
    /// Command to run on the remote side after login (ssh / gcloud).
    var remoteCommand = ""

    init() {}

    init(name: String, kind: HostKind) {
        self.name = name
        self.kind = kind
    }

    // Tolerant decoding: a file written by an older or newer version must still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func s(_ k: CodingKeys) throws -> String { try c.decodeIfPresent(String.self, forKey: k) ?? "" }
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try s(.name)
        group = try s(.group)
        kind = try c.decode(HostKind.self, forKey: .kind)
        address = try s(.address)
        user = try s(.user)
        port = try s(.port)
        identityFile = try s(.identityFile)
        jumpHost = try s(.jumpHost)
        sshArgs = try s(.sshArgs)
        project = try s(.project)
        zone = try s(.zone)
        route = try c.decodeIfPresent(GCloudRoute.self, forKey: .route) ?? .automatic
        gcloudArgs = try s(.gcloudArgs)
        command = try s(.command)
        remoteCommand = try s(.remoteCommand)
    }

    var displayName: String {
        if !name.isEmpty { return name }
        if kind == .command { return command.isEmpty ? "未命名" : command }
        return address.isEmpty ? kind.label : address
    }

    var subtitle: String {
        switch kind {
        case .ssh: return (user.isEmpty ? "" : user + "@") + address + (port.isEmpty ? "" : ":" + port)
        case .gcloud: return [project, zone].filter { !$0.isEmpty }.joined(separator: " · ")
        case .command: return command
        case .local: return "登入 shell"
        }
    }

    func matches(_ query: String) -> Bool {
        let haystack = [name, group, address, user, project, zone, command, kind.label].joined(separator: " ")
        return query.split(separator: " ").allSatisfy { haystack.localizedCaseInsensitiveContains($0) }
    }
}
