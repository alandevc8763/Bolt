import Foundation

struct Snippet: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var command = ""
    var group = ""

    init(name: String = "", command: String = "", group: String = "") { self.name = name; self.command = command; self.group = group }

    // Tolerant, like Host: files from other versions must still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        command = try c.decodeIfPresent(String.self, forKey: .command) ?? ""
        group = try c.decodeIfPresent(String.self, forKey: .group) ?? ""
    }

    var displayName: String { name.trimmed.isEmpty ? (command.split(separator: "\n").first.map(String.init) ?? L("Untitled", "未命名")) : name }

    func matches(_ query: String) -> Bool {
        query.split(separator: " ").allSatisfy { (name + " " + group + " " + command).localizedCaseInsensitiveContains($0) }
    }

    /// Bytes to type into a terminal. Running presses Return after every line. Inserting
    /// must not run anything, so several lines are only safe inside a bracketed paste.
    func input(run: Bool, bracketedPaste: Bool) -> String? {
        let text = command.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .newlines)
        guard !text.isEmpty else { return nil }
        if run { return text.replacingOccurrences(of: "\n", with: "\r") + "\r" }
        if !text.contains("\n") { return text }
        guard bracketedPaste else { return nil }
        return "\u{1b}[200~" + text.replacingOccurrences(of: "\u{1b}", with: "") + "\u{1b}[201~"
    }
}
