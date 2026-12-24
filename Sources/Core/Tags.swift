import Foundation

/// Tags and color of an alias from ~/.ssh/config, which Bolt never writes to.
struct AliasTags: Codable, Equatable { var alias: String, tags: [String] = [], color: HostColor? = nil }

enum Tags {
    /// Trimmed, without duplicates (ignoring case), in the given order.
    static func cleaned(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        return tags.map(\.trimmed).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
    static func parse(_ text: String) -> [String] { cleaned(text.components(separatedBy: CharacterSet(charactersIn: ",,、\n"))) } // not translated
    static func has(_ tags: [String], _ tag: String) -> Bool { tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame } }
    static func set(_ tag: String, _ on: Bool, in tags: [String]) -> [String] {
        on ? cleaned(tags + [tag]) : tags.filter { $0.caseInsensitiveCompare(tag) != .orderedSame }
    }
    /// The same color everywhere and every time, unlike hashValue.
    static func colorIndex(_ tag: String, of count: Int) -> Int { Int(tag.lowercased().utf8.reduce(UInt32(5381)) { $0 &* 33 &+ UInt32($1) } % UInt32(count)) }
}
