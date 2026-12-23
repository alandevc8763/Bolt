import CryptoKit
import Foundation

/// A private key file. Only what ssh stores unencrypted is read here.
struct SSHKey: Identifiable, Equatable {
    var path: String, type: String, fingerprint: String, comment: String
    var isEncrypted: Bool, isExposed: Bool
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }

    static func standardized(_ path: String) -> String { ((path as NSString).expandingTildeInPath as NSString).standardizingPath }

    init?(path: String) {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: (path as NSString).resolvingSymlinksInPath)), (size[.size] as? Int ?? 0) < 100_000,
              let text = try? String(contentsOfFile: path, encoding: .utf8),
              let head = text.firstMatch(of: #/-----BEGIN ((?:[A-Z]+ )*)PRIVATE KEY-----/#) else { return nil }
        self.path = path
        isExposed = ((size[.posixPermissions] as? Int) ?? 0) & 0o077 != 0
        comment = ""; fingerprint = ""
        let format = String(head.1).trimmed
        type = format.isEmpty || format == "ENCRYPTED" ? "PEM" : format
        isEncrypted = text.contains("ENCRYPTED")
        var blob: Data?
        if format == "OPENSSH" {
            let body = text.components(separatedBy: .newlines).filter { !$0.hasPrefix("-----") }.joined()
            var r = Reader(Data(base64Encoded: body) ?? Data())
            guard r.skip("openssh-key-v1\0"), let cipher = r.string(), r.string() != nil, r.string() != nil, r.number() != nil else { return nil }
            isEncrypted = cipher != Data("none".utf8)
            blob = r.string()
        }
        if let pub = try? String(contentsOfFile: path + ".pub", encoding: .utf8) {
            let parts = pub.trimmed.split(separator: " ", maxSplits: 2).map(String.init)
            if parts.count >= 2, let b = Data(base64Encoded: parts[1]), blob == nil || blob == b {
                blob = b
                comment = parts.count > 2 ? parts[2] : ""
            }
        }
        if let blob {
            var r = Reader(blob)
            if let t = r.string() { type = Self.label(String(decoding: t, as: UTF8.self)) }
            fingerprint = Self.fingerprint(blob)
        }
    }

    static func fingerprint(_ blob: Data) -> String {
        "SHA256:" + Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    static func label(_ type: String) -> String {
        let t = type.replacingOccurrences(of: "@openssh.com", with: "").replacingOccurrences(of: "ssh-", with: "")
        if t.hasPrefix("sk-") { return t.contains("ed25519") ? "ED25519-SK" : "ECDSA-SK" }
        return t.hasPrefix("ecdsa") ? "ECDSA" : t.uppercased()
    }

    private struct Reader {
        var data: Data
        init(_ d: Data) { data = d }
        mutating func skip(_ s: String) -> Bool { guard data.starts(with: Data(s.utf8)) else { return false }; data = data.dropFirst(s.utf8.count); return true }
        mutating func number() -> Int? { guard data.count >= 4 else { return nil }; let n = data.prefix(4).reduce(0) { $0 << 8 | Int($1) }; data = data.dropFirst(4); return n }
        mutating func string() -> Data? { guard let n = number(), data.count >= n else { return nil }; let s = Data(data.prefix(n)); data = data.dropFirst(n); return s }
    }

    /// Private keys in ~/.ssh, plus any others that are in use.
    static func all(in folder: String = NSHomeDirectory() + "/.ssh", also extra: [String] = []) -> [SSHKey] {
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasSuffix(".pub") }.map { folder + "/" + $0 }
        return Set((files + extra.filter { !$0.trimmed.isEmpty }).map(standardized)).compactMap(SSHKey.init(path:))
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: ssh-keygen

    enum Kind: String, CaseIterable, Identifiable {
        case ed25519, rsa
        var id: String { rawValue }
        var label: String { self == .ed25519 ? L("Ed25519 (recommended)", "Ed25519(建議)") : L("RSA 4096 (older devices)", "RSA 4096(舊設備)") }
    }

    /// The passphrase goes over a private socket, never on a command line that `ps` shows.
    static func generate(_ kind: Kind, at path: String, comment: String, passphrase: String, helper: URL) throws {
        for p in [path, path + ".pub"] where FileManager.default.fileExists(atPath: p) { throw LaunchError(L("\((p as NSString).lastPathComponent) already exists. Choose another name", "\((p as NSString).lastPathComponent) 已經存在,請換一個名稱")) }
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        _ = try keygen(["-q", "-t", kind.rawValue] + (kind == .rsa ? ["-b", "4096"] : []) + ["-C", comment, "-f", path], passphrase, helper)
    }

    /// The public key line; fails when the passphrase is wrong.
    static func publicKey(_ path: String, passphrase: String, helper: URL) throws -> String {
        do { return try String(decoding: keygen(["-y", "-f", path], passphrase, helper), as: UTF8.self).trimmed }
        catch let e as LaunchError { throw e.message.contains("incorrect passphrase") ? LaunchError(L("Wrong passphrase", "密語不正確")) : e }
    }

    private static func keygen(_ args: [String], _ passphrase: String, _ helper: URL) throws -> Data {
        let server = try RequestServer { _ in ["answer": passphrase] }
        defer { server.close() }
        return try CommandLineTool.output("/usr/bin/ssh-keygen", args, ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "SSH_ASKPASS": helper.path,
                                                                       "SSH_ASKPASS_REQUIRE": "force", "BOLT_ASKPASS": server.path])
    }
}
