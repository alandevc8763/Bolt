import Foundation

/// Hosts, snippets and forwards each live in a readable JSON file. Bolt never stores passwords or key material:
/// authentication is left to ssh, ssh-agent and gcloud.
typealias HostFile = JSONFile<Host>

struct JSONFile<Item: Codable> {
    let url: URL

    static func standard(_ name: String) -> JSONFile {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let override = ProcessInfo.processInfo.environment["BOLT_DATA_DIR"].map { URL(fileURLWithPath: $0) }
        return JSONFile(url: (override ?? dir.appendingPathComponent("Bolt")).appendingPathComponent(name))
    }

    func load() throws -> [Item] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([Item].self, from: Data(contentsOf: url))
    }

    func save(_ items: [Item]) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(items).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
