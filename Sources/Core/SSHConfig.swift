import Foundation

/// Lists connectable aliases in an ssh config. Only names are extracted: the system
/// `ssh` still reads the config itself, so ProxyCommand, Match, tokens etc. all apply.
enum SSHConfig {
    struct Entry: Equatable {
        var alias: String
        var hostName = ""
        var user = ""
        var hasProxyCommand = false
    }

    static let path = NSHomeDirectory() + "/.ssh/config"
    static var text: String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }

    static func load(_ path: String = path) -> [Entry] {
        var entries: [Entry] = [], seen = Set<String>()
        parse(path, base: (path as NSString).deletingLastPathComponent, depth: 0, into: &entries)
        return entries.filter { seen.insert($0.alias).inserted }
    }

    private static func parse(_ path: String, base: String, depth: Int, into out: inout [Entry]) {
        guard depth < 8, let text = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        var current: [Int] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmed
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let cut = line.firstIndex(where: { $0.isWhitespace || $0 == "=" }) else { continue }
            let key = line[..<cut].lowercased()
            let value = line[cut...].drop { $0.isWhitespace || $0 == "=" }
            switch key {
            case "host":
                // A path is never a host: it comes from a command pasted into the file by mistake.
                let names = ((try? ShellWords.split(String(value))) ?? [])
                    .filter { !$0.contains("*") && !$0.contains("?") && !$0.hasPrefix("!") && !$0.hasPrefix("-") && !$0.hasPrefix("/") }
                current = names.map { out.append(Entry(alias: $0)); return out.count - 1 }
            case "match":
                current = []
            case "include":
                for pattern in (try? ShellWords.split(String(value))) ?? [] {
                    var p = (pattern as NSString).expandingTildeInPath
                    if !p.hasPrefix("/") { p = base + "/" + p }
                    for file in glob(p) { parse(file, base: base, depth: depth + 1, into: &out) }
                }
            // ssh uses the first value it sees for each option.
            case "hostname": for i in current where out[i].hostName.isEmpty { out[i].hostName = String(value) }
            case "user": for i in current where out[i].user.isEmpty { out[i].user = String(value) }
            case "proxycommand": for i in current where value.lowercased() != "none" { out[i].hasProxyCommand = true }
            default: break
            }
        }
    }

    private static func glob(_ pattern: String) -> [String] {
        var g = glob_t()
        defer { globfree(&g) }
        guard Darwin.glob(pattern, 0, nil, &g) == 0 else { return [] }
        return (0..<Int(g.gl_pathc)).compactMap { g.gl_pathv[$0].map { String(cString: $0) } }
    }
}
