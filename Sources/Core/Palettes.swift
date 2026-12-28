import Foundation

/// Terminal colors as 0xRRGGBB.
struct TerminalTheme: Identifiable, Equatable {
    var id: String, name: String
    var isLight = false
    var background: UInt32, foreground: UInt32, accent: UInt32
    var ansi: [UInt32]
    /// Bright colors read better on dark backgrounds, except where a theme uses them for grays.
    var highlightsUseBright = true

    func highlight(_ c: HighlightRule.Color) -> UInt32 { ansi[c.rawValue + (highlightsUseBright ? 8 : 0)] }

    /// Made or imported by the user.
    static var custom: [TerminalTheme] = []
    static func named(_ id: String) -> TerminalTheme { (all + custom).first { $0.id == id } ?? all[0] }

    /// WCAG contrast ratio.
    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        func luminance(_ c: UInt32) -> Double {
            let v = [c >> 16, c >> 8, c].map { x -> Double in let s = Double(x & 255) / 255; return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4) }
            return 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2]
        }
        let l = [luminance(a), luminance(b)].sorted()
        return (l[1] + 0.05) / (l[0] + 0.05)
    }

    static let all: [TerminalTheme] = [
        TerminalTheme(id: "bolt", name: "Bolt", background: 0x13161B, foreground: 0xD9DEE6, accent: 0xFAC245, ansi: [
            0x2A2F3A, 0xF0717A, 0x8CCB7E, 0xE8BF6A, 0x6CA8F0, 0xC58AE8, 0x5CC4C9, 0xC9CED8,
            0x6B7385, 0xFF8E95, 0xA8E09B, 0xFFD787, 0x8FC0FF, 0xDAA8F7, 0x80DDE2, 0xF4F6FA]),
        TerminalTheme(id: "dracula", name: "Dracula", background: 0x282A36, foreground: 0xF8F8F2, accent: 0xBD93F9, ansi: [
            0x21222C, 0xFF5555, 0x50FA7B, 0xF1FA8C, 0xBD93F9, 0xFF79C6, 0x8BE9FD, 0xF8F8F2,
            0x6272A4, 0xFF6E6E, 0x69FF94, 0xFFFFA5, 0xD6ACFF, 0xFF92DF, 0xA4FFFF, 0xFFFFFF]),
        TerminalTheme(id: "tokyo-night", name: "Tokyo Night", background: 0x1A1B26, foreground: 0xC0CAF5, accent: 0x7AA2F7, ansi: [
            0x15161E, 0xF7768E, 0x9ECE6A, 0xE0AF68, 0x7AA2F7, 0xBB9AF7, 0x7DCFFF, 0xA9B1D6,
            0x565F89, 0xF7768E, 0x9ECE6A, 0xE0AF68, 0x7AA2F7, 0xBB9AF7, 0x7DCFFF, 0xC0CAF5]),
        TerminalTheme(id: "nord", name: "Nord", background: 0x2E3440, foreground: 0xD8DEE9, accent: 0x88C0D0, ansi: [
            0x3B4252, 0xBF616A, 0xA3BE8C, 0xEBCB8B, 0x81A1C1, 0xB48EAD, 0x88C0D0, 0xE5E9F0,
            0x616E88, 0xD0757E, 0xA3BE8C, 0xEBCB8B, 0x81A1C1, 0xB48EAD, 0x8FBCBB, 0xECEFF4]),
        TerminalTheme(id: "gruvbox", name: "Gruvbox", background: 0x282828, foreground: 0xEBDBB2, accent: 0xFABD2F, ansi: [
            0x282828, 0xCC241D, 0x98971A, 0xD79921, 0x458588, 0xB16286, 0x689D6A, 0xA89984,
            0x928374, 0xFB4934, 0xB8BB26, 0xFABD2F, 0x83A598, 0xD3869B, 0x8EC07C, 0xEBDBB2]),
        TerminalTheme(id: "solarized-dark", name: "Solarized Dark", background: 0x002B36, foreground: 0x93A1A1, accent: 0xB58900, ansi: [
            0x073642, 0xDC322F, 0x859900, 0xB58900, 0x268BD2, 0xD33682, 0x2AA198, 0xEEE8D5,
            0x586E75, 0xCB4B16, 0x586E75, 0x657B83, 0x839496, 0x6C71C4, 0x93A1A1, 0xFDF6E3], highlightsUseBright: false),
        TerminalTheme(id: "solarized-light", name: "Solarized Light", isLight: true, background: 0xFDF6E3, foreground: 0x586E75, accent: 0x268BD2, ansi: [
            0x073642, 0xDC322F, 0x859900, 0xB58900, 0x268BD2, 0xD33682, 0x2AA198, 0x839496,
            0x93A1A1, 0xCB4B16, 0x586E75, 0x657B83, 0x839496, 0x6C71C4, 0x93A1A1, 0x002B36], highlightsUseBright: false),
        TerminalTheme(id: "github-light", name: "GitHub Light", isLight: true, background: 0xFFFFFF, foreground: 0x24292F, accent: 0x0969DA, ansi: [
            0x24292F, 0xCF222E, 0x116329, 0x9A6700, 0x0969DA, 0x8250DF, 0x1B7C83, 0x6E7781,
            0x57606A, 0xA40E26, 0x1A7F37, 0x633C01, 0x218BFF, 0xA475F9, 0x3192AA, 0x8C959F], highlightsUseBright: false),
    ]
}
