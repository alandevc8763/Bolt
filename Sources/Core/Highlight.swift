import Foundation

/// Colors matching text on screen. Nothing in the terminal's data changes.
struct HighlightRule: Codable, Identifiable, Equatable {
    /// Raw values are ANSI color numbers, so rules follow the theme.
    enum Color: Int, Codable, CaseIterable, Identifiable {
        case red = 1, green, yellow, blue, magenta, cyan
        var id: Int { rawValue }
        var label: String { [L("Red", "紅"), L("Green", "綠"), L("Yellow", "黃"), L("Blue", "藍"), L("Purple", "紫"), L("Cyan", "青")][rawValue - 1] }
    }

    var id = UUID()
    /// Words separated by commas, or one regular expression.
    var pattern = ""
    var isRegex = false
    var color = Color.yellow
    var isEnabled = true

    static let defaults: [HighlightRule] = [
        HighlightRule(pattern: "error, errors, fail, failed, failure, fatal, panic, exception, critical, denied, refused, 錯誤, 失敗", color: .red), // not translated
        HighlightRule(pattern: "warn, warning, warnings, timeout, timed out, deprecated, retrying, 警告, 逾時", color: .yellow), // not translated
        HighlightRule(pattern: "ok, success, successful, successfully, succeeded, passed", color: .green),
        HighlightRule(pattern: #"\b\d{1,3}(\.\d{1,3}){3}(:\d{1,5})?\b"#, isRegex: true, color: .cyan),
    ]

    /// nil when there is nothing to look for; throws for a bad regular expression.
    func compile() throws -> NSRegularExpression? {
        if isRegex { return pattern.isEmpty ? nil : try NSRegularExpression(pattern: pattern) }
        let words = pattern.split { ",,、".contains($0) }.map { String($0).trimmed }.filter { !$0.isEmpty } // not translated
        guard !words.isEmpty else { return nil }
        // "error" should not match in "terrors", but Chinese has no spaces to look for.
        func isWord(_ c: Character?) -> Bool { c.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") } ?? false }
        let alternatives = words.sorted { $0.count > $1.count }.map { w in
            (isWord(w.first) ? "(?<![A-Za-z0-9_])" : "") + NSRegularExpression.escapedPattern(for: w) + (isWord(w.last) ? "(?![A-Za-z0-9_])" : "")
        }
        return try NSRegularExpression(pattern: alternatives.joined(separator: "|"), options: .caseInsensitive)
    }
}

/// Finds what to color in one row of text. Called while drawing, so it remembers recent rows
/// and gives up on expressions that take too long. Main thread only.
final class Highlighter {
    struct Span: Equatable { var range: NSRange, color: HighlightRule.Color }

    private var rules: [(id: UUID, regex: NSRegularExpression, color: HighlightRule.Color)]
    private var cache: [String: [Span]] = [:]
    /// Rules switched off because they were too slow.
    private(set) var tooSlow = Set<UUID>()
    var onTooSlow: (() -> Void)?
    private static let limit: TimeInterval = 0.05

    init(_ rules: [HighlightRule]) {
        self.rules = rules.filter(\.isEnabled).compactMap { r in (try? r.compile()).flatMap { $0 }.map { (r.id, $0, r.color) } }
    }

    var isEmpty: Bool { rules.isEmpty }

    /// Spans do not overlap; earlier rules win.
    func spans(in text: String) -> [Span] {
        if let known = cache[text] { return known }
        var found: [Span] = []
        let whole = NSRange(location: 0, length: (text as NSString).length)
        for rule in rules {
            let start = ProcessInfo.processInfo.systemUptime
            var slow = false
            rule.regex.enumerateMatches(in: text, options: .reportProgress, range: whole) { match, _, stop in
                if ProcessInfo.processInfo.systemUptime - start > Self.limit { slow = true; stop.pointee = true; return }
                guard let r = match?.range, r.length > 0, !found.contains(where: { NSIntersectionRange($0.range, r).length > 0 }) else { return }
                found.append(Span(range: r, color: rule.color))
            }
            if slow || ProcessInfo.processInfo.systemUptime - start > Self.limit { tooSlow.insert(rule.id) }
        }
        if rules.contains(where: { tooSlow.contains($0.id) }) {
            rules.removeAll { tooSlow.contains($0.id) }
            cache = [:]
            onTooSlow?()
        }
        if cache.count > 4000 { cache = [:] }
        cache[text] = found
        return found
    }
}
