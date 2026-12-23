import Foundation

/// Turns a terminal byte stream into readable lines: applies carriage returns, backspaces
/// and in-line cursor edits, drops colours, and skips full-screen programs such as vim.
struct LogText {
    private enum Mode { case text, escape, csi, string, stringEscape, charset }
    private static let wideTail: UInt32 = .max

    private var mode = Mode.text
    private var params: [UInt8] = []
    private var cells: [UInt32] = []      // one per column; a wide character is followed by wideTail
    private var marks: [Int: [UInt32]] = [:] // combining marks by column
    private var column = 0
    private var fullScreen = false
    private var pending: UInt32 = 0, needed = 0 // UTF-8 decoding, may span chunks

    /// Returns the lines completed by these bytes.
    mutating func feed(_ bytes: [UInt8]) -> [String] {
        var lines: [String] = []
        bytes.withUnsafeBufferPointer { p in
            var i = 0
            while i < p.count {
                // Plain text appended at the end of the line is nearly all output.
                if mode == .text, needed == 0, !fullScreen, column == cells.count, column < 65_536 {
                    var end = i
                    while end < p.count, p[end] >= 0x20, p[end] <= 0x7E { end += 1 }
                    if end > i {
                        cells.append(contentsOf: p[i..<end].lazy.map(UInt32.init))
                        column = cells.count
                        i = end
                        continue
                    }
                }
                step(p[i], &lines)
                i += 1
            }
        }
        return lines
    }

    /// The unfinished last line, if any.
    mutating func finish() -> String? {
        let line = render()
        clearLine()
        return line.isEmpty || fullScreen ? nil : line
    }

    private mutating func step(_ b: UInt8, _ lines: inout [String]) {
        switch mode {
        case .text: text(b, &lines)
        case .escape:
            switch b {
            case 0x5B: mode = .csi; params.removeAll(keepingCapacity: true)
            case 0x5D, 0x50, 0x58, 0x5E, 0x5F: mode = .string // OSC, DCS, SOS, PM, APC
            case 0x20...0x2F: mode = .charset
            default: mode = .text
            }
        case .charset: if !(0x20...0x2F).contains(b) { mode = .text }
        case .csi:
            if (0x40...0x7E).contains(b) { mode = .text; control(b, &lines) }
            else if b == 0x1B { mode = .escape }
            else if params.count < 64 { params.append(b) }
        case .string:
            if b == 0x07 || b == 0x18 || b == 0x1A { mode = .text } else if b == 0x1B { mode = .stringEscape }
        case .stringEscape: mode = b == 0x5C ? .text : .string
        }
    }

    private mutating func text(_ b: UInt8, _ lines: inout [String]) {
        if b >= 0x80 { utf8(b); return }
        if needed > 0 { needed = 0; put(0xFFFD) }
        switch b {
        case 0x1B: mode = .escape
        case 0x0A, 0x0B, 0x0C: newline(&lines)
        case 0x0D: column = 0
        case 0x08: column = max(0, column - 1)
        case 0x09: move(to: (column / 8 + 1) * 8)
        case 0x20...0x7E: put(UInt32(b))
        default: break
        }
    }

    private mutating func utf8(_ b: UInt8) {
        if b & 0xC0 == 0x80 {
            guard needed > 0 else { put(0xFFFD); return }
            pending = pending << 6 | UInt32(b & 0x3F)
            needed -= 1
            if needed == 0 { put(pending) }
            return
        }
        if needed > 0 { put(0xFFFD) }
        if b & 0xE0 == 0xC0 { pending = UInt32(b & 0x1F); needed = 1 }
        else if b & 0xF0 == 0xE0 { pending = UInt32(b & 0x0F); needed = 2 }
        else if b & 0xF8 == 0xF0 { pending = UInt32(b & 0x07); needed = 3 }
        else { needed = 0; put(0xFFFD) }
    }

    private mutating func control(_ final: UInt8, _ lines: inout [String]) {
        let text = String(decoding: params, as: UTF8.self)
        if text.hasPrefix("?") {
            let modes = text.dropFirst().split(separator: ";")
            if modes.contains(where: { ["47", "1047", "1049"].contains($0) }) {
                if final == 0x68, !fullScreen {
                    if let rest = finish() { lines.append(rest) }
                    lines.append(L("[full-screen program, output skipped]", "[全螢幕程式,內容略過]"))
                    fullScreen = true
                } else if final == 0x6C, fullScreen { fullScreen = false; clearLine() }
            }
            return
        }
        let first = Int(text.split(separator: ";", omittingEmptySubsequences: false).first ?? "") ?? 0
        let n = min(max(first, 1), 4096)
        switch final {
        case 0x43: move(to: column + n)                                 // cursor right
        case 0x44: column = max(0, column - n)                          // cursor left
        case 0x47: move(to: n - 1)                                      // column
        case 0x4A, 0x4B:                                                // erase display / line
            if first == 0 { truncate(at: column) } else if first == 1 { blank(0..<min(column + 1, cells.count)) }
            else if final == 0x4B { truncate(at: 0) }
        case 0x48, 0x66: if !cells.isEmpty { newline(&lines) }          // cursor jumps elsewhere
        case 0x50: if column < cells.count { cells.removeSubrange(column..<min(column + n, cells.count)); marks = [:] }
        case 0x40: if column < cells.count { cells.insert(contentsOf: repeatElement(0x20, count: n), at: column); marks = [:] }
        case 0x58: blank(column..<min(column + n, cells.count))
        default: break
        }
    }

    private mutating func put(_ v: UInt32) {
        guard !fullScreen else { return }
        let width = Self.width(v)
        if width == 0 {
            var at = min(column, cells.count) - 1
            if at > 0, cells[at] == Self.wideTail { at -= 1 }
            if at >= 0 { marks[at, default: []].append(v) }
            return
        }
        // Real lines are far shorter; this bounds memory for binary output.
        guard column < 65_536 else { return }
        while cells.count < column { cells.append(0x20) }
        for i in 0..<width {
            let value = i == 0 ? v : Self.wideTail
            if column + i < cells.count { cells[column + i] = value } else { cells.append(value) }
            if !marks.isEmpty { marks[column + i] = nil }
        }
        column += width
        // Overwriting half of a wide character leaves its other half blank.
        if column < cells.count, cells[column] == Self.wideTail { cells[column] = 0x20 }
    }

    private mutating func move(to c: Int) { column = min(c, 65_536) }

    private mutating func blank(_ r: Range<Int>) {
        guard !r.isEmpty else { return }
        for i in r { cells[i] = 0x20; marks[i] = nil }
    }

    private mutating func truncate(at c: Int) {
        if c < cells.count { cells.removeSubrange(c...); marks = marks.filter { $0.key < c } }
    }

    private mutating func newline(_ lines: inout [String]) {
        if !fullScreen { lines.append(render()) }
        clearLine()
    }

    private mutating func clearLine() {
        cells.removeAll(keepingCapacity: true)
        if !marks.isEmpty { marks = [:] }
        column = 0
    }

    private func render() -> String {
        var end = cells.count
        while end > 0, cells[end - 1] == 0x20 { end -= 1 }
        if marks.isEmpty, cells[..<end].allSatisfy({ $0 < 0x80 }) {
            return String(unsafeUninitializedCapacity: end) { buffer in
                for i in 0..<end { buffer[i] = UInt8(truncatingIfNeeded: cells[i]) }
                return end
            }
        }
        var s = String.UnicodeScalarView()
        for i in 0..<end where cells[i] != Self.wideTail {
            s.append(Unicode.Scalar(cells[i]) ?? "\u{FFFD}")
            if !marks.isEmpty { marks[i]?.forEach { s.append(Unicode.Scalar($0) ?? "\u{FFFD}") } }
        }
        return String(s)
    }

    private static func width(_ v: UInt32) -> Int {
        if v < 0x300 { return 1 }
        switch v {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF,
             0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x1F300...0x1FAFF, 0x20000...0x3FFFD: return 2
        case 0x200B...0x200F, 0xFE00...0xFE0F: return 0
        default: break
        }
        switch Unicode.Scalar(v)?.properties.generalCategory {
        case .nonspacingMark, .enclosingMark: return 0
        default: return 1
        }
    }
}
