import CryptoKit
import Foundation

/// Entries of one known_hosts file that share the same host field.
struct KnownHost: Identifiable, Equatable {
    struct Key: Equatable { var type: String, fingerprint: String, line: String }
    var file: String, hosts: String, marker: String, keys: [Key]
    var id: String { file + "\n" + marker + "\n" + hosts }
    var isHashed: Bool { hosts.hasPrefix("|1|") }
    var title: String { isHashed ? L("(hashed host name)", "(已雜湊的主機名稱)") : hosts.replacingOccurrences(of: ",", with: ", ") }

    func matches(_ q: String) -> Bool {
        if isHashed { return Self.hash(hosts, matches: q) }
        return hosts.localizedCaseInsensitiveContains(q) || keys.contains { $0.fingerprint.contains(q) }
    }

    /// Hashed names can only be compared with a complete host name.
    static func hash(_ field: String, matches host: String) -> Bool {
        let parts = field.split(separator: "|").map(String.init)
        guard parts.count == 3, let salt = Data(base64Encoded: parts[1]), let want = Data(base64Encoded: parts[2]) else { return false }
        return Data(HMAC<Insecure.SHA1>.authenticationCode(for: Data(host.lowercased().utf8), using: SymmetricKey(data: salt))) == want
    }

    static let files = ["known_hosts", "google_compute_known_hosts"].map { NSHomeDirectory() + "/.ssh/" + $0 }

    static func load(_ files: [String] = KnownHost.files) -> [KnownHost] {
        files.flatMap { file in parse((try? String(contentsOfFile: file, encoding: .utf8)) ?? "", file: file) }
    }

    static func parse(_ text: String, file: String) -> [KnownHost] {
        var out: [KnownHost] = [], index: [String: Int] = [:]
        for line in text.components(separatedBy: "\n") {
            var parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let first = parts.first, !first.hasPrefix("#") else { continue }
            let marker = first.hasPrefix("@") ? parts.removeFirst() : ""
            guard parts.count >= 3, let blob = Data(base64Encoded: parts[2]) else { continue }
            let key = Key(type: SSHKey.label(parts[1]), fingerprint: SSHKey.fingerprint(blob), line: line)
            let entry = KnownHost(file: file, hosts: parts[0], marker: marker, keys: [key])
            if let i = index[entry.id] { out[i].keys.append(key) } else { index[entry.id] = out.count; out.append(entry) }
        }
        return out
    }

    /// Removes exactly these lines. Everything else, also what was added meanwhile, stays as it
    /// is, and the previous version is kept next to the file.
    static func remove(_ entries: [KnownHost]) throws {
        for (file, group) in Dictionary(grouping: entries, by: \.file) {
            let real = (file as NSString).resolvingSymlinksInPath
            let old = try Data(contentsOf: URL(fileURLWithPath: real))
            guard let text = String(data: old, encoding: .utf8) else { throw LaunchError(L("Could not read \(file)", "無法讀取 \(file)")) }
            let gone = Set(group.flatMap(\.keys).map(\.line))
            let mode = (try FileManager.default.attributesOfItem(atPath: real)[.posixPermissions] as? Int) ?? 0o600
            for (path, data) in [(real + ".bolt-backup", old), (real, Data(text.components(separatedBy: "\n").filter { !gone.contains($0) }.joined(separator: "\n").utf8))] {
                try data.write(to: URL(fileURLWithPath: path), options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
            }
        }
    }
}
