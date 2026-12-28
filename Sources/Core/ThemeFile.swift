import CoreGraphics
import Foundation

/// Saved as "#RRGGBB", so that the file can be read and edited by hand.
extension TerminalTheme: Codable {
    private enum Key: String, CodingKey { case id, name, background, foreground, accent, ansi, highlightsUseBright }

    static func hex(_ c: UInt32) -> String { String(format: "#%06X", c & 0xFFFFFF) }
    static func color(hex: String) -> UInt32? {
        let h = hex.trimmed.drop { $0 == "#" }
        return h.count == 6 && h.allSatisfy(\.isHexDigit) ? UInt32(h, radix: 16) : nil
    }

    // Tolerant: one bad color must not make all themes unreadable.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self), base = TerminalTheme.all[0]
        func color(_ k: Key, _ other: UInt32) -> UInt32 { (try? c.decode(String.self, forKey: k)).flatMap(Self.color(hex:)) ?? other }
        let list = (try? c.decode([String].self, forKey: .ansi)) ?? []
        self.init(id: try c.decode(String.self, forKey: .id), name: (try? c.decode(String.self, forKey: .name)) ?? "",
                  background: color(.background, base.background), foreground: color(.foreground, base.foreground), accent: color(.accent, base.accent),
                  ansi: (0..<16).map { list.indices.contains($0) ? Self.color(hex: list[$0]) ?? base.ansi[$0] : base.ansi[$0] })
        highlightsUseBright = (try? c.decode(Bool.self, forKey: .highlightsUseBright)) ?? true
        isLight = Self.isLight(background)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(id, forKey: .id); try c.encode(name, forKey: .name)
        try c.encode(Self.hex(background), forKey: .background); try c.encode(Self.hex(foreground), forKey: .foreground)
        try c.encode(Self.hex(accent), forKey: .accent); try c.encode(ansi.map(Self.hex), forKey: .ansi)
        try c.encode(highlightsUseBright, forKey: .highlightsUseBright)
    }

    /// Whether dark text reads better on it.
    static func isLight(_ background: UInt32) -> Bool { contrast(background, 0) > contrast(background, 0xFFFFFF) }

    /// A copy that can be edited.
    func copy(named name: String) -> TerminalTheme {
        var t = self
        t.id = "custom-" + UUID().uuidString; t.name = name
        return t
    }

    var isCustom: Bool { id.hasPrefix("custom-") }

    /// Text that would be hard to read, for a warning in the editor.
    var isHardToRead: Bool { Self.contrast(foreground, background) < 4.5 }
    /// Black and bright black are meant to be faint.
    var hiddenColors: [Int] { (1..<16).filter { $0 != 8 && Self.contrast(ansi[$0], background) < 1.9 } }

    // MARK: .itermcolors, which most published terminal themes offer

    init(iTerm data: Data, name: String) throws {
        guard let d = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { throw Self.notATheme }
        func color(_ key: String) -> UInt32? {
            guard let c = d[key] as? [String: Any] else { return nil }
            let v = ["Red", "Green", "Blue"].compactMap { (c["\($0) Component"] as? NSNumber)?.doubleValue }
            guard v.count == 3, v.allSatisfy(\.isFinite) else { return nil }
            var rgb = v.map { CGFloat($0) }
            if c["Color Space"] as? String == "P3", let p3 = CGColorSpace(name: CGColorSpace.displayP3), let srgb = CGColorSpace(name: CGColorSpace.sRGB),
               let converted = CGColor(colorSpace: p3, components: rgb + [1])?.converted(to: srgb, intent: .relativeColorimetric, options: nil)?.components, converted.count >= 3 { rgb = Array(converted.prefix(3)) }
            return rgb.reduce(0) { $0 << 8 | UInt32((min(1, max(0, $1)) * 255).rounded()) }
        }
        let ansi = (0..<16).compactMap { color("Ansi \($0) Color") }
        guard ansi.count == 16, let background = color("Background Color"), let foreground = color("Foreground Color") else { throw Self.notATheme }
        // Buttons use the accent, so a cursor that hardly shows is no good for it.
        let accent = [color("Cursor Color"), ansi[4], ansi[12], foreground].compactMap { $0 }.first { Self.contrast($0, background) >= 3 } ?? foreground
        self.init(id: "custom-" + UUID().uuidString, name: name, isLight: Self.isLight(background), background: background, foreground: foreground, accent: accent, ansi: ansi)
        highlightsUseBright = !isLight
    }

    private static var notATheme: LaunchError { LaunchError(L("This file is not an iTerm2 color scheme (.itermcolors).", "這不是 iTerm2 的配色檔(.itermcolors)。")) }

    func iTermData() throws -> Data {
        func color(_ c: UInt32) -> [String: Any] {
            ["Red Component": Double(c >> 16 & 255) / 255, "Green Component": Double(c >> 8 & 255) / 255, "Blue Component": Double(c & 255) / 255, "Alpha Component": 1.0, "Color Space": "sRGB"]
        }
        var d: [String: Any] = ["Background Color": color(background), "Foreground Color": color(foreground), "Bold Color": color(foreground),
                                "Cursor Color": color(accent), "Cursor Text Color": color(background),
                                "Selection Color": color(isLight ? 0xB4D5FE : 0x3F638B), "Selected Text Color": color(foreground)]
        for (i, c) in ansi.enumerated() { d["Ansi \(i) Color"] = color(c) }
        return try PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0)
    }
}
