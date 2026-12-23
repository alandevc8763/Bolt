import Foundation

/// Writes one session's output to a text file. Work happens off the main thread, so heavy
/// output does not slow the terminal down.
final class Recorder {
    let url: URL
    private let queue = DispatchQueue(label: "bolt.recorder", qos: .utility)
    private let handle: FileHandle
    private var text = LogText()
    private var failed = false
    private let onError: (Error) -> Void
    private let clock: DateFormatter

    static var directory: URL {
        if let dir = ProcessInfo.processInfo.environment["BOLT_DATA_DIR"] { return URL(fileURLWithPath: dir).appendingPathComponent("logs") }
        return FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Bolt")
    }

    struct Log: Identifiable {
        var url: URL, date: Date, size: Int
        var id: URL { url }
        /// Without the time in front and the extension.
        var name: String { url.deletingPathExtension().lastPathComponent.split(separator: "_", maxSplits: 1).last.map(String.init) ?? "" }
    }

    /// Finished and running logs, newest first.
    static func logs(in directory: URL = Recorder.directory) -> [Log] {
        let keys: Set<URLResourceKey> = [.creationDateKey, .fileSizeKey]
        let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys))?.compactMap { $0 as? URL } ?? []
        return files.filter { $0.pathExtension == "log" }.compactMap { url in
            (try? url.resourceValues(forKeys: keys)).map { Log(url: url, date: $0.creationDate ?? .distantPast, size: $0.fileSize ?? 0) }
        }.sorted { $0.date > $1.date }
    }

    /// `onError` is called on the main queue, at most once.
    init(name: String, directory: URL = Recorder.directory, now: Date = Date(), onError: @escaping (Error) -> Void = { _ in }) throws {
        self.onError = onError
        func format(_ f: String) -> DateFormatter {
            let d = DateFormatter(); d.locale = Locale(identifier: "en_US_POSIX"); d.dateFormat = f; return d
        }
        clock = format("HH:mm:ss")
        let dir = directory.appendingPathComponent(format("yyyy-MM-dd").string(from: now))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let base = format("HHmmss").string(from: now) + "_" + Self.fileName(name)
        var file = dir.appendingPathComponent(base + ".log"), fd: Int32 = -1, n = 2
        while true {
            // O_EXCL: two panes opened in the same second must not share a file.
            fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            if fd >= 0 { break }
            guard errno == EEXIST, n < 1000 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            file = dir.appendingPathComponent("\(base)-\(n).log"); n += 1
        }
        url = file
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        note(L("Recording started \(name) (\(format("yyyy-MM-dd HH:mm:ss").string(from: now)))", "開始記錄 \(name)(\(format("yyyy-MM-dd HH:mm:ss").string(from: now)))"))
    }

    func append(_ bytes: [UInt8]) {
        queue.async { [self] in write(text.feed(bytes)) }
    }

    func note(_ message: String) {
        queue.async { [self] in write([text.finish(), "--- \(message) ---"].compactMap { $0 }) }
    }

    /// Blocks until everything is on disk.
    func finish() {
        note(L("Stop Recording", "停止記錄"))
        queue.sync { try? handle.close(); failed = true }
    }

    private func write(_ lines: [String]) {
        guard !failed, !lines.isEmpty else { return }
        let stamp = "[\(clock.string(from: Date()))] "
        var out = ""
        for line in lines { out += stamp; out += line; out += "\n" }
        do { try handle.write(contentsOf: Data(out.utf8)) } catch {
            failed = true
            DispatchQueue.main.async { self.onError(error) }
        }
    }

    static func fileName(_ name: String) -> String {
        let cleaned = String(name.map { $0.isLetter || $0.isNumber || "-_.@".contains($0) ? $0 : "_" }.prefix(60))
        let trimmed = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "._"))
        return trimmed.isEmpty ? "session" : trimmed
    }
}
