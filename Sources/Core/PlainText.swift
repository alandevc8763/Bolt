import Foundation

/// Removes escape sequences from a byte stream and decodes UTF-8 across chunk boundaries.
struct PlainText {
    private enum Mode { case text, escape, charset, csi, string, stringEscape }
    private var mode = Mode.text
    private var held: [UInt8] = []

    mutating func feed(_ bytes: [UInt8]) -> String {
        for b in bytes {
            switch mode {
            case .text:
                if b == 0x1B { mode = .escape } else if b >= 0x20 && b != 0x7F || b == 0x0A || b == 0x09 { held.append(b) }
            case .escape:
                switch b {
                case 0x5B: mode = .csi
                case 0x5D, 0x50, 0x58, 0x5E, 0x5F: mode = .string
                case 0x20...0x2F: mode = .charset
                default: mode = .text
                }
            case .charset: if !(0x20...0x2F).contains(b) { mode = .text }
            case .csi: if (0x40...0x7E).contains(b) { mode = .text }
            case .string: if b == 0x07 { mode = .text } else if b == 0x1B { mode = .stringEscape }
            case .stringEscape: mode = b == 0x5C ? .text : .string
            }
        }
        // Hold back an incomplete character at the end.
        var cut = held.count, back = 1
        while back <= min(4, held.count) {
            let b = held[held.count - back]
            if b & 0xC0 == 0x80 { back += 1; continue }
            let need = b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : b >= 0xC0 ? 2 : 1
            if need > back { cut = held.count - back }
            break
        }
        defer { held.removeFirst(cut) }
        return String(decoding: held[..<cut], as: UTF8.self)
    }
}
