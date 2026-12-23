import Foundation
import Security

/// A login that several hosts can share. The password itself is in the macOS keychain.
struct Identity: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var user = ""
    var keyFile = ""
    var hasPassword = false

    var displayName: String { name.trimmed.isEmpty ? (user.isEmpty ? L("Untitled", "未命名") : user) : name }
    var secretName: String { "identity:" + id.uuidString }

    /// The current identities, kept by AppState, so that every connection uses their latest version.
    static var all: [UUID: Identity] = [:]
}

extension Host {
    /// Fields filled in on the host itself win over its identity.
    func withIdentity() throws -> Host {
        guard kind == .ssh, let identity else { return self }
        guard let i = Identity.all[identity] else { throw LaunchError(L("The identity this host uses was deleted. Choose another.", "這台主機使用的身分已被刪除,請重新選擇")) }
        var h = self
        if h.user.trimmed.isEmpty { h.user = i.user }
        if h.identityFile.trimmed.isEmpty { h.identityFile = i.keyFile }
        return h
    }
}

/// Passwords and passphrases in the login keychain. Never synchronized to iCloud.
enum SecretStore {
    static let service = Bundle.main.bundleIdentifier ?? "local.bolt.terminal"

    private static func query(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name]
    }

    static func set(_ secret: String, for name: String) throws {
        let value = [kSecValueData: Data(secret.utf8)] as CFDictionary
        var status = SecItemUpdate(query(name) as CFDictionary, value)
        if status == errSecItemNotFound {
            var q = query(name)
            q[kSecValueData] = Data(secret.utf8)
            q[kSecAttrLabel] = "Bolt"
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw failure(status) }
    }

    /// May show macOS's permission dialog, so not for the main thread.
    static func get(_ name: String) -> String? {
        var q = query(name), out: CFTypeRef?
        q[kSecReturnData] = true
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func remove(_ name: String) throws {
        let status = SecItemDelete(query(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status) }
    }

    /// Names only, which never needs permission.
    static func names() -> Set<String> {
        var out: CFTypeRef?
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecReturnAttributes: true, kSecMatchLimit: kSecMatchLimitAll]
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return [] }
        return Set((out as? [[CFString: Any]] ?? []).compactMap { $0[kSecAttrAccount] as? String })
    }

    private static func failure(_ status: OSStatus) -> LaunchError {
        LaunchError(L("Keychain: ", "鑰匙圈:") + ((SecCopyErrorMessageString(status, nil) as String?) ?? L("error \(status)", "錯誤 \(status)")))
    }
}

/// A question from ssh, as passed to SSH_ASKPASS. The user, host and path in it come from
/// the local ssh; only the text after "(user@host) " comes from the server.
enum SecretPrompt: Equatable {
    case password(login: String), passphrase(key: String), other

    init(_ text: String) {
        let t = text.trimmed
        if let m = t.wholeMatch(of: #/Enter passphrase for (?:key )?'?(.+?)'?:/#) { self = .passphrase(key: String(m.1)); return }
        if let m = t.wholeMatch(of: #/([^\s()]+@[^\s()']+)'s password:/#) { self = .password(login: String(m.1)); return }
        // One-time codes also arrive this way and must not be answered with the password.
        if let m = t.wholeMatch(of: #/\(([^\s()]+@[^\s()]+)\) (?:[^\n]*\s)?[Pp]assword:?/#),
           !t.lowercased().contains("one-time"), !t.lowercased().contains("new password") { self = .password(login: String(m.1)); return }
        self = .other
    }
}

/// Answers ssh's questions from the keychain, each secret at most once per connection: when
/// it is wrong the user is asked, instead of locking the account by repeating it.
final class SecretBroker {
    private let lock = NSLock()
    private var used = Set<String>()
    private let logins: () -> Set<String>
    private let password: () -> String?
    private let passphrase: (String) -> String?

    /// `logins` are the "user@host" forms ssh may use for the destination.
    init(logins: @escaping () -> Set<String>, password: @escaping () -> String?, passphrase: @escaping (String) -> String?) {
        self.logins = logins; self.password = password; self.passphrase = passphrase
    }

    func answer(_ prompt: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        switch SecretPrompt(prompt) {
        case .password(let login):
            guard !used.contains("password"), logins().contains(login.lowercased()), let p = password() else { return nil }
            used.insert("password")
            return p
        case .passphrase(let key):
            let path = SSHKey.standardized(key)
            guard !used.contains(path), let p = passphrase(path) else { return nil }
            used.insert(path)
            return p
        case .other: return nil
        }
    }

    static func passphraseName(_ path: String) -> String { "key:" + SSHKey.standardized(path) }

    /// nil when nothing saved could apply, so that ssh then behaves exactly as usual.
    static func make(for host: Host, launch: Launch, environment: [String: String]) -> SecretBroker? {
        guard [.ssh, .gcloud, .command].contains(host.kind) else { return nil }
        let names = SecretStore.names()
        let identity = host.kind == .ssh ? host.identity.flatMap { Identity.all[$0] } : nil
        let secret = identity.flatMap { $0.hasPassword && names.contains($0.secretName) ? $0.secretName : nil }
        guard secret != nil || names.contains(where: { $0.hasPrefix("key:") }) else { return nil }
        return SecretBroker(logins: {
            guard secret != nil, let ssh = ShellEnvironment.find("ssh", in: environment) else { return [] }
            return destinations(ssh, launch.args, environment)
        }, password: { secret.flatMap(SecretStore.get) }, passphrase: { path in
            names.contains(passphraseName(path)) ? SecretStore.get(passphraseName(path)) : nil
        })
    }

    /// Asks ssh itself where these arguments lead, without connecting.
    static func destinations(_ ssh: String, _ args: [String], _ environment: [String: String]) -> Set<String> {
        guard let out = try? CommandLineTool.output(ssh, ["-G"] + args, environment) else { return [] }
        var found: [String: String] = [:]
        for line in String(decoding: out, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            if parts.count == 2, found[parts[0]] == nil { found[parts[0]] = parts[1] }
        }
        guard let user = found["user"], let host = found["hostname"] else { return [] }
        // ssh cuts long user names in its own prompt.
        return Set([user, String(user.prefix(30))].flatMap { u in [host, found["hostkeyalias"] ?? host].map { (u + "@" + $0).lowercased() } })
    }
}
