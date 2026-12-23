import Foundation

struct SerialSettings: Codable, Equatable {
    enum Parity: String, Codable, CaseIterable { case none, even, odd }
    enum Flow: String, Codable, CaseIterable { case none, hardware, software }
    enum Enter: String, Codable, CaseIterable { case cr, lf, crlf }

    var baud = 9600
    var dataBits = 8
    var stopBits = 1
    var parity = Parity.none
    var flow = Flow.none
    var enter = Enter.cr
    var localEcho = false

    var summary: String { "\(baud) \(dataBits)\(parity == .none ? "N" : parity == .even ? "E" : "O")\(stopBits)" }

    var arguments: [String] {
        ["--baud=\(baud)", "--data=\(dataBits)", "--stop=\(stopBits)", "--parity=\(parity.rawValue)",
         "--flow=\(flow.rawValue)", "--enter=\(enter.rawValue)"] + (localEcho ? ["--echo"] : [])
    }

    init() {}

    /// Parses what `arguments` produces.
    init(arguments: [String]) throws {
        for a in arguments {
            let parts = a.split(separator: "=", maxSplits: 1).map(String.init)
            let value = parts.count > 1 ? parts[1] : ""
            func need<T>(_ v: T?) throws -> T { if let v { return v }; throw LaunchError(L("Invalid serial port option: \(a)", "無效的序列埠參數:\(a)")) }
            switch parts[0] {
            case "--baud": baud = try need(Int(value).flatMap { (50...4_000_000).contains($0) ? $0 : nil })
            case "--data": dataBits = try need(Int(value).flatMap { (5...8).contains($0) ? $0 : nil })
            case "--stop": stopBits = try need(Int(value).flatMap { (1...2).contains($0) ? $0 : nil })
            case "--parity": parity = try need(Parity(rawValue: value))
            case "--flow": flow = try need(Flow(rawValue: value))
            case "--enter": enter = try need(Enter(rawValue: value))
            case "--echo": localEcho = true
            default: throw LaunchError(L("Invalid serial port option: \(a)", "無效的序列埠參數:\(a)"))
            }
        }
    }

    static func devices() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? [])
            .filter { $0.hasPrefix("cu.") && !$0.contains("Bluetooth-Incoming-Port") && !$0.contains("debug-console") }
            .sorted().map { "/dev/" + $0 }
    }
}
