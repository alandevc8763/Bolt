import AppKit
import UniformTypeIdentifiers

/// A file on a server being dragged. Finder gets a promise, and the download starts where it is dropped;
/// the other column of the Files tab reads the path instead.
final class RemoteFilePromise: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
    private var entry: RemoteEntry?
    private weak var browser: FileBrowser?

    convenience init(_ entry: RemoteEntry, in browser: FileBrowser) {
        self.init()
        self.entry = entry; self.browser = browser
        fileType = (entry.attributes.isDirectory ? UTType.folder : .data).identifier
        delegate = self
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] { [DualFiles.dragType] + super.writableTypes(for: pasteboard) }
    override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        type == DualFiles.dragType ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
    }
    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == DualFiles.dragType ? entry.map { Data($0.path.bytes) } : super.pasteboardPropertyList(forType: type)
    }

    func filePromiseProvider(_ p: NSFilePromiseProvider, fileNameForType type: String) -> String { entry?.name ?? "" }

    func filePromiseProvider(_ p: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler done: @escaping (Error?) -> Void) {
        guard let entry, let browser, browser.client != nil else { done(SFTPError.disconnected()); return }
        browser.download(entry, promisedIn: url.deletingLastPathComponent(), then: done)
    }
}
