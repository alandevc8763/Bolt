import Foundation

/// Runs a cloud vendor's CLI in the background, with the user's own login.
enum CommandLineTool {
    static func run(_ name: String, _ args: [String], environment extra: [String: String] = [:], missing: String) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(with: Result { try runSync(name, args, extra, missing) })
            }
        }
    }

    private static func runSync(_ name: String, _ args: [String], _ extra: [String: String], _ missing: String) throws -> Data {
        let env = ShellEnvironment.shared.wait().merging(extra) { $1 }
        guard let program = ShellEnvironment.find(name, in: env) else { throw LaunchError(missing) }
        return try output(program, args, env)
    }

    /// Runs a program to its end and returns what it printed. Blocks.
    static func output(_ program: String, _ args: [String], _ env: [String: String]) throws -> Data {
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: program)
        p.arguments = args
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = err
        try p.run()
        // Drain stderr concurrently so neither pipe can fill up and stall the program.
        var errData = Data()
        let g = DispatchGroup()
        DispatchQueue.global().async(group: g) { errData = err.fileHandleForReading.readDataToEndOfFile() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        g.wait(); p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let text = String(decoding: errData, as: UTF8.self).trimmed
            throw LaunchError(text.isEmpty ? L("\((program as NSString).lastPathComponent) failed (\(p.terminationStatus))", "\((program as NSString).lastPathComponent) 執行失敗(\(p.terminationStatus))") : text)
        }
        return data
    }
}
