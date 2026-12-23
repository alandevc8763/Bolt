import Foundation

struct Snippet: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var command = ""

    var displayName: String { name.trimmed.isEmpty ? (command.split(separator: "\n").first.map(String.init) ?? "未命名") : name }

    func matches(_ query: String) -> Bool {
        query.split(separator: " ").allSatisfy { (name + " " + command).localizedCaseInsensitiveContains($0) }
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
