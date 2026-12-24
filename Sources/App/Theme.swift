import AppKit
import SwiftTerm

/// What every terminal looks like. AppState changes it and re-applies it to open terminals.
enum Theme {
    static var current = TerminalTheme.all[0]
    static var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private static var highlight: ((String) -> [(range: NSRange, color: NSColor)])?

    static var background: NSColor { color(current.background) }
    static func background(_ c: HostColor?) -> NSColor { color(c?.tint(current.background) ?? current.background) }
    static var accent: NSColor { color(current.accent) }

    static func color(_ c: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(c >> 16 & 0xff) / 255, green: CGFloat(c >> 8 & 0xff) / 255, blue: CGFloat(c & 0xff) / 255, alpha: 1)
    }

    static func font(name: String, size: CGFloat) -> NSFont {
        (name.isEmpty ? nil : NSFont(name: name, size: size)) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// Call after setting `current`: the colors are looked up here, once.
    static func setHighlighter(_ h: Highlighter) {
        guard !h.isEmpty else { highlight = nil; return }
        let colors = Dictionary(uniqueKeysWithValues: HighlightRule.Color.allCases.map { ($0, color(current.highlight($0))) })
        highlight = { h.spans(in: $0).map { ($0.range, colors[$0.color]!) } }
    }

    static func apply(to view: TerminalView, tint: HostColor? = nil) {
        view.nativeBackgroundColor = background(tint)
        view.nativeForegroundColor = color(current.foreground)
        view.caretColor = accent
        view.selectedTextBackgroundColor = color(current.isLight ? 0xB4D5FE : 0x3F638B)
        // Also drops cached text attributes, so it comes after the colors above.
        view.installColors(current.ansi.map {
            Color(red: UInt16($0 >> 16 & 0xff) * 257, green: UInt16($0 >> 8 & 0xff) * 257, blue: UInt16($0 & 0xff) * 257)
        })
        view.rowHighlighter = highlight
        if view.font != font { view.font = font }
        view.needsDisplay = true
    }

    /// Regular faces of installed fixed-width fonts.
    static func monospacedFonts() -> [(name: String, title: String)] {
        let manager = NSFontManager.shared
        return manager.availableFontFamilies.filter { !$0.hasPrefix(".") }.compactMap { family in
            // [PostScript name, face, weight, traits]; 5 is regular.
            let members = (manager.availableMembers(ofFontFamily: family) ?? []).filter { (($0[3] as? UInt) ?? 0) & NSFontTraitMask.italicFontMask.rawValue == 0 }
            guard let name = members.min(by: { abs(($0[2] as? Int ?? 0) - 5) < abs(($1[2] as? Int ?? 0) - 5) })?[0] as? String,
                  let font = NSFont(name: name, size: 12), font.mostCompatibleStringEncoding != String.Encoding.symbol.rawValue,
                  font.fontDescriptor.symbolicTraits.rawValue >> 28 != 12 /* symbols */ else { return nil }
            // Measured, because some patched fonts are not marked as fixed-width.
            func width(_ c: UniChar) -> CGFloat? {
                var ch = c, glyph = CGGlyph(), size = CGSize.zero
                guard CTFontGetGlyphsForCharacters(font, &ch, &glyph, 1) else { return nil }
                CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &size, 1)
                return size.width
            }
            guard let i = width(0x69), let w = width(0x57), width(0x7E) != nil, i > 0, abs(i - w) < 0.01 else { return nil }
            return (name, manager.localizedName(forFamily: family, face: nil))
        }
    }
}

extension NSApplication {
    /// The terminal window, not Settings.
    var boltWindow: NSWindow? {
        windows.first { $0.isVisible && $0.identifier?.rawValue.hasPrefix("main") == true }
    }

    /// Where a question must appear to be seen: on the sheet that is open, if any.
    var questionWindow: NSWindow? {
        var w = boltWindow
        while let sheet = w?.attachedSheet { w = sheet }
        return w
    }
}
