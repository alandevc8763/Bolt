import Foundation

/// How a host is reached. Every kind resolves to a plain argv that runs in a PTY,
/// so anything that works in a terminal works here.
enum HostKind: String, Codable, CaseIterable, Identifiable {
    case ssh, gcloud, aws, telnet, serial, mainframe, command, local
    var id: String { rawValue }

    var label: String {
        switch self {
        case .ssh: return "SSH"
        case .gcloud: return "gcloud"
        case .aws: return "AWS SSM"
        case .telnet: return "Telnet"
        case .serial: return L("Serial Port", "序列埠")
        case .mainframe: return L("Mainframe (TN3270)", "大型主機(TN3270)")
        case .command: return L("Custom Command", "自訂指令")
        case .local: return L("Local Terminal", "本機終端")
        }
    }

    var canForward: Bool { self == .ssh || self == .gcloud || self == .aws }

    var symbol: String {
        switch self {
        case .ssh: return "server.rack"
        case .gcloud: return "cloud"
        case .aws: return "cloud.fill"
        case .telnet: return "network"
        case .serial: return "cable.connector"
        case .mainframe: return "building.columns"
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
        case .automatic: return L("Automatic", "自動")
        case .iap: return L("IAP Tunnel", "IAP 通道")
        case .internalIP: return L("Internal IP", "內部 IP")
        }
    }
}

struct Host: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var group = ""
    var tags: [String] = []
    /// nil takes the color of the group.
    var color: HostColor?
    var kind: HostKind = .ssh

    /// SSH hostname or alias, or GCE instance name.
    var address = ""
    var user = ""
    var port = ""
    var identityFile = ""
    /// A shared login; ssh only.
    var identity: UUID?
    var jumpHost = ""
    /// Extra flags for `ssh`; for gcloud these go after `--`.
    var sshArgs = ""

    var project = ""
    var zone = ""
    var route: GCloudRoute = .automatic
    var gcloudArgs = ""

    /// AWS: `address` is the instance ID.
    var profile = ""
    var region = ""
    var awsArgs = ""

    /// Full shell command line, used by `.command`.
    var command = ""
    /// Command to run on the remote side after login (ssh / gcloud).
    var remoteCommand = ""

    var serial = SerialSettings()
    var useTLS = true
    var luName = ""
    /// Extra flags for c3270.
    var extraArgs = ""
    /// Script to run each time the session starts.
    var loginScript = ""
    /// Connect again after a drop; nil follows the general setting.
    var autoReconnect: Bool?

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
        tags = Tags.cleaned(try c.decodeIfPresent([String].self, forKey: .tags) ?? [])
        color = try? c.decodeIfPresent(HostColor.self, forKey: .color)
        kind = try c.decode(HostKind.self, forKey: .kind)
        address = try s(.address)
        user = try s(.user)
        port = try s(.port)
        identityFile = try s(.identityFile)
        identity = try c.decodeIfPresent(UUID.self, forKey: .identity)
        jumpHost = try s(.jumpHost)
        sshArgs = try s(.sshArgs)
        project = try s(.project)
        zone = try s(.zone)
        route = try c.decodeIfPresent(GCloudRoute.self, forKey: .route) ?? .automatic
        gcloudArgs = try s(.gcloudArgs)
        profile = try s(.profile)
        region = try s(.region)
        awsArgs = try s(.awsArgs)
        command = try s(.command)
        remoteCommand = try s(.remoteCommand)
        serial = try c.decodeIfPresent(SerialSettings.self, forKey: .serial) ?? SerialSettings()
        useTLS = try c.decodeIfPresent(Bool.self, forKey: .useTLS) ?? true
        luName = try s(.luName)
        extraArgs = try s(.extraArgs)
        loginScript = ScriptFolder.normalized(try s(.loginScript))
        autoReconnect = try? c.decodeIfPresent(Bool.self, forKey: .autoReconnect)
    }

    var displayName: String {
        if !name.isEmpty { return name }
        if kind == .command { return command.isEmpty ? L("Untitled", "未命名") : command }
        return address.isEmpty ? kind.label : address
    }

    var subtitle: String {
        switch kind {
        case .ssh: return (user.isEmpty ? "" : user + "@") + address + (port.isEmpty ? "" : ":" + port)
        case .gcloud: return [project, zone].filter { !$0.isEmpty }.joined(separator: " · ")
        case .aws: return [profile, region].filter { !$0.isEmpty }.joined(separator: " · ")
        case .telnet, .mainframe: return address + (port.isEmpty ? "" : ":" + port)
        case .serial: return address.replacingOccurrences(of: "/dev/cu.", with: "") + " · " + serial.summary
        case .command: return command
        case .local: return L("Login shell", "登入 shell")
        }
    }

    func matches(_ query: String) -> Bool {
        let haystack = ([name, group, address, user, project, zone, profile, region, command, kind.label] + tags).joined(separator: " ")
        return query.split(separator: " ").allSatisfy { haystack.localizedCaseInsensitiveContains($0) }
    }
}
