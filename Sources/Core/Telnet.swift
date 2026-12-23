import Foundation

/// Telnet protocol state (RFC 854/855), without any I/O.
struct TelnetCodec {
    private enum State { case data, command, option(UInt8), sub, subCommand }
    private enum Code { static let se: UInt8 = 240, brk: UInt8 = 243, sb: UInt8 = 250, will: UInt8 = 251, wont: UInt8 = 252, `do`: UInt8 = 253, dont: UInt8 = 254, iac: UInt8 = 255 }
    private enum Option { static let binary: UInt8 = 0, echo: UInt8 = 1, goAhead: UInt8 = 3, terminalType: UInt8 = 24, windowSize: UInt8 = 31 }
    private static let remoteSupported: Set<UInt8> = [Option.binary, Option.echo, Option.goAhead]
    private static let localSupported: Set<UInt8> = [Option.binary, Option.goAhead, Option.terminalType, Option.windowSize]

    private var state = State.data
    private var sub: [UInt8] = []
    private var lastWasCR = false
    private var remote = Set<UInt8>(), local = Set<UInt8>()
    private let terminalType: String
    private(set) var columns: UInt16, rows: UInt16

    init(terminalType: String = "XTERM-256COLOR", columns: UInt16 = 80, rows: UInt16 = 24) {
        self.terminalType = terminalType; self.columns = columns; self.rows = rows
    }

    /// True once the server echoes what is typed. Until then the local terminal edits lines.
    var characterMode: Bool { remote.contains(Option.echo) }

    mutating func receive(_ bytes: [UInt8]) -> (output: [UInt8], reply: [UInt8]) {
        var out: [UInt8] = [], reply: [UInt8] = []
        out.reserveCapacity(bytes.count)
        for b in bytes {
            switch state {
            case .data:
                if b == Code.iac { state = .command; continue }
                defer { lastWasCR = b == 13 }
                if b == 0, lastWasCR, !remote.contains(Option.binary) { continue } // CR NUL means CR
                out.append(b)
            case .command:
                switch b {
                case Code.iac: out.append(b); state = .data
                case Code.will...Code.dont: state = .option(b)
                case Code.sb: sub = []; state = .sub
                default: state = .data
                }
            case .option(let verb): state = .data; negotiate(verb, b, &reply)
            case .sub:
                if b == Code.iac { state = .subCommand } else if sub.count < 1024 { sub.append(b) }
            case .subCommand:
                if b == Code.iac { sub.append(b); state = .sub; continue }
                state = .data
                if b == Code.se, sub == [Option.terminalType, 1] {
                    reply += [Code.iac, Code.sb, Option.terminalType, 0] + Array(terminalType.utf8) + [Code.iac, Code.se]
                }
            }
        }
        return (out, reply)
    }

    /// Replies only when something changes, which is what prevents negotiation loops.
    private mutating func negotiate(_ verb: UInt8, _ option: UInt8, _ reply: inout [UInt8]) {
        switch verb {
        case Code.will:
            if !Self.remoteSupported.contains(option) { reply += [Code.iac, Code.dont, option] }
            else if remote.insert(option).inserted { reply += [Code.iac, Code.do, option] }
        case Code.wont:
            if remote.remove(option) != nil { reply += [Code.iac, Code.dont, option] }
        case Code.do:
            if !Self.localSupported.contains(option) { reply += [Code.iac, Code.wont, option] }
            else if local.insert(option).inserted {
                reply += [Code.iac, Code.will, option]
                if option == Option.windowSize { reply += windowSize() }
            }
        default:
            if local.remove(option) != nil { reply += [Code.iac, Code.wont, option] }
        }
    }

    /// Encodes typed input. `\n` comes from local line editing, `\r` from character mode.
    func encode(_ input: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        for b in input {
            switch b {
            case Code.iac: out += [b, b]
            case 10 where !characterMode: out += [13, 10]
            case 13 where !local.contains(Option.binary): out += [13, 0]
            default: out.append(b)
            }
        }
        return out
    }

    mutating func resize(columns: UInt16, rows: UInt16) -> [UInt8] {
        guard (columns, rows) != (self.columns, self.rows) else { return [] }
        self.columns = columns; self.rows = rows
        return local.contains(Option.windowSize) ? windowSize() : []
    }

    static let breakSignal: [UInt8] = [Code.iac, Code.brk]

    private func windowSize() -> [UInt8] {
        let size = [UInt8(columns >> 8), UInt8(columns & 255), UInt8(rows >> 8), UInt8(rows & 255)]
        return [Code.iac, Code.sb, Option.windowSize] + size.flatMap { $0 == Code.iac ? [$0, $0] : [$0] } + [Code.iac, Code.se]
    }
}
