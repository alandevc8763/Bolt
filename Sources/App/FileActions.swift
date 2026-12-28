import SwiftUI
import UniformTypeIdentifiers

/// A remote file open in an editor on this Mac. Every save is uploaded.
struct RemoteEdit: Identifiable {
    enum Status: Equatable { case opened, uploading, saved(Date), failed(String) }
    /// Changes whenever the file is written or replaced, which is how editors save.
    struct Signature: Equatable {
        var inode: UInt64 = 0, size: Int64 = 0, seconds = 0, nanoseconds = 0
        init?(_ url: URL) {
            var s = stat()
            guard lstat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { return nil }
            inode = s.st_ino; size = s.st_size; seconds = s.st_mtimespec.tv_sec; nanoseconds = s.st_mtimespec.tv_nsec
        }
    }

    let id = UUID()
    let path: RemotePath, url: URL
    /// The server's copy when it was last read or written here.
    var known: RemoteAttributes
    var uploaded: Signature?
    /// Seen at the last check; an upload waits until the file stops changing.
    var seen: Signature?
    /// What was last sent, so a failed upload is not repeated until the next save.
    var attempted: Signature?
    var status = Status.opened

    var isDirty: Bool { if case .failed = status { return true }; return status == .uploading || RemoteEdit.Signature(url) != uploaded }
    static let sizeLimit: UInt64 = 20_000_000
}

/// Files waiting for a destination host and folder.
struct CopyRequest: Identifiable {
    let id = UUID()
    let browser: FileBrowser, items: [RemoteEntry]
}

extension FileBrowser {
    // MARK: Changing files

    /// Runs one change in the background and shows the folder again.
    private func change(_ what: String, _ work: @escaping (SFTPClient) throws -> Void) {
        guard let client else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try work(client) }
            DispatchQueue.main.async { [self] in
                if case .failure(let e) = result { error = what + L(": ", ":") + e.localizedDescription }
                refresh(keepingError: true)
            }
        }
    }

    private static func check(_ name: String) throws -> String {
        guard RemoteEntry.isSafe(Array(name.utf8)) else { throw LaunchError(L("This name cannot be used", "不能使用這個名稱")) }
        return name
    }

    func rename(_ e: RemoteEntry) {
        guard let window = NSApp.questionWindow else { return }
        askSheet(L("Rename “\(e.name)”", "重新命名「\(e.name)」"), info: "\(host.shortName) · \(e.path.parent.display)", field: (false, e.name), ok: L("Rename", "重新命名"), on: window) { [self] in
            guard let name = $0?.trimmed, name != e.name, !name.isEmpty else { return }
            rename(e, to: name)
        }
    }

    func rename(_ e: RemoteEntry, to name: String) {
        change(e.name) { client in
            let target = e.path.parent.appending(try Self.check(name))
            // Not every server refuses to rename over an existing file. A different case of the same name is fine.
            if name.caseInsensitiveCompare(e.name) != .orderedSame, (try? client.lstat(target)) != nil { throw LaunchError(L("“\(name)” already exists", "已經有「\(name)」")) }
            try client.rename(e.path, to: target)
        }
    }

    func newFolder() {
        guard let window = NSApp.questionWindow else { return }
        askSheet(L("New Folder", "新增資料夾"), info: "\(host.shortName) · \(path.display)", field: (false, ""), ok: L("Create", "建立"), on: window) { [self] in
            guard let name = $0?.trimmed, !name.isEmpty else { return }
            newFolder(name)
        }
    }

    func newFolder(_ name: String) {
        let directory = path
        change(name) { client in
            let target = directory.appending(try Self.check(name))
            guard (try? client.lstat(target)) == nil else { throw LaunchError(L("“\(name)” already exists", "已經有「\(name)」")) }
            try client.mkdir(target)
        }
    }

    func setPermissions(_ items: [RemoteEntry], _ mode: UInt32) {
        change(Self.title(items.map(\.name))) { client in
            for e in items {
                // Keep setuid, setgid and sticky, which the sheet does not show.
                do { try client.chmod(e.path, (e.attributes.mode ?? 0) & 0o7000 | mode & 0o777) }
                catch { throw LaunchError("\(e.name)\(L(": ", ":"))\(error.localizedDescription)") }
            }
        }
    }

    func confirmDelete(_ items: [RemoteEntry]) {
        guard !items.isEmpty, let window = NSApp.questionWindow else { return }
        let alert = NSAlert()
        alert.messageText = L("Delete \(Self.title(items.map(\.name)))?", "刪除\(Self.title(items.map(\.name)))?")
        let folders = items.contains { $0.attributes.isDirectory && !$0.isLink }
        alert.informativeText = L("\(host.shortName): \(path.display)\nThis deletes from the server\(folders ? ", including everything inside folders," : "") and cannot be undone.",
                                  "\(host.shortName):\(path.display)\n會直接從伺服器刪除\(folders ? ",包含資料夾裡的所有內容" : ""),無法復原。")
        alert.addButton(withTitle: L("Cancel", "取消")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: L("Delete", "刪除")).hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [self] in if $0 == .alertSecondButtonReturn { delete(items) } }
    }

    func delete(_ items: [RemoteEntry]) {
        run(title: Self.title(items.map(\.name)), kind: .delete) { try $0.delete(items); return [] }
    }

    // MARK: Editing

    /// Always a text editor, never the default app: that could be one that runs the file.
    static var editor: URL? {
        if let path = UserDefaults.standard.string(forKey: "editorApp"), FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
        return NSWorkspace.shared.urlForApplication(toOpen: .plainText)
    }

    static func chooseEditor(_ then: @escaping () -> Void) {
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowedContentTypes = [.application]
        p.prompt = L("Use This App", "使用這個 App")
        p.message = L("Choose the app that edits remote files", "選擇用來編輯遠端檔案的 App")
        p.begin { if $0 == .OK, let url = p.url { UserDefaults.standard.set(url.path, forKey: "editorApp"); then() } }
    }

    func edit(_ e: RemoteEntry, open: Bool = true) {
        if let i = edits.first(where: { $0.path == e.path }) { if open { show(i) }; return }
        guard let client else { return }
        guard (e.attributes.size ?? 0) <= RemoteEdit.sizeLimit else { error = L("“\(e.name)” is too large to edit here. Download it instead.", "「\(e.name)」太大,不適合直接編輯,請改用下載。"); return }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { () throws -> RemoteEdit in
                let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Bolt/Editing/" + UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                do {
                    let known = try client.stat(e.path), progress = TransferProgress()
                    guard let url = try SFTPTransfer(client: client, progress: progress).download([e], to: folder).first else { throw LaunchError(progress.snapshot.failures.first ?? "") }
                    chmod(url.path, 0o600)
                    let s = RemoteEdit.Signature(url)
                    return RemoteEdit(path: e.path, url: url, known: known, uploaded: s, seen: s)
                } catch { try? FileManager.default.removeItem(at: folder); throw error }
            }
            DispatchQueue.main.async { [self] in
                switch result {
                case .success(let i):
                    edits.append(i)
                    watchEdits()
                    if open { show(i) }
                case .failure(let e): error = e.localizedDescription
                }
            }
        }
    }

    func show(_ e: RemoteEdit) {
        guard let app = Self.editor else { NSWorkspace.shared.activateFileViewerSelecting([e.url]); return }
        NSWorkspace.shared.open([e.url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { DispatchQueue.main.async { self.error = error.localizedDescription } }
        }
    }

    func checkEdits() {
        for i in edits.indices where edits[i].status != .uploading {
            guard let now = RemoteEdit.Signature(edits[i].url) else { continue } // being replaced right now
            defer { edits[i].seen = now }
            if now == edits[i].seen, now != edits[i].uploaded, edits[i].attempted != now { upload(edits[i]) }
        }
    }

    /// Asks first when someone else changed the file on the server meanwhile.
    func upload(_ e: RemoteEdit, overwriting: Bool = false) {
        guard let i = edits.firstIndex(where: { $0.id == e.id }), edits[i].status != .uploading, let signature = RemoteEdit.Signature(e.url) else { return }
        edits[i].status = .uploading
        edits[i].attempted = signature
        let known = edits[i].known
        func done(_ change: @escaping (inout RemoteEdit) -> Void) {
            DispatchQueue.main.async { [self] in if let i = edits.firstIndex(where: { $0.id == e.id }) { change(&edits[i]) } }
        }
        whenReady({ [self] in
            guard let client else { return }
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                do {
                    let now = try? client.stat(e.path)
                    if !overwriting, now?.size != known.size || now?.modified != known.modified {
                        done { $0.status = .failed(L("changed on the server since you opened it, not uploaded", "遠端的檔案在你開啟後被改過,尚未上傳")) }
                        DispatchQueue.main.async { self.confirmOverwrite(e, deleted: now == nil) }
                        return
                    }
                    try SFTPTransfer(client: client, progress: TransferProgress()).replace(e.path, with: e.url)
                    let after = try client.stat(e.path)
                    done { $0.known = after; $0.uploaded = signature; $0.status = .saved(Date()) }
                    DispatchQueue.main.async { if self.path == e.path.parent { self.refresh(keepingError: true) } }
                } catch { done { $0.status = .failed(error.localizedDescription) } }
            }
        }, orFail: { reason in done { $0.status = .failed(reason) } })
    }

    private func confirmOverwrite(_ e: RemoteEdit, deleted: Bool) {
        guard let window = NSApp.questionWindow else { return }
        let alert = NSAlert()
        alert.messageText = deleted ? L("“\(e.path.name)” no longer exists on the server", "「\(e.path.name)」在伺服器上已經不存在") : L("“\(e.path.name)” was changed on the server", "伺服器上的「\(e.path.name)」被改過")
        alert.informativeText = L("Someone or something changed it after you opened it. Uploading your version replaces it.", "在你開啟之後,有人或程式改了它。上傳你的版本會取代它。")
        alert.addButton(withTitle: L("Not Now", "先不要")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: L("Upload Mine", "上傳我的版本")).hasDestructiveAction = !deleted
        alert.beginSheetModal(for: window) { [self] in if $0 == .alertSecondButtonReturn { upload(e, overwriting: true) } }
    }

    func stopEditing(_ e: RemoteEdit) {
        guard let e = edits.first(where: { $0.id == e.id }) else { return }
        guard e.isDirty, let window = NSApp.questionWindow else { finishEditing(e); return }
        let alert = NSAlert()
        alert.messageText = L("“\(e.path.name)” has changes that are not on the server", "「\(e.path.name)」有修改還沒上傳")
        alert.informativeText = L("If you stop now, the edited copy on this Mac is kept and shown in Finder.", "現在停止的話,這台 Mac 上改過的檔案會保留,並在 Finder 中顯示。")
        alert.addButton(withTitle: L("Stop Editing", "停止編輯"))
        alert.addButton(withTitle: L("Cancel", "取消")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { [self] in if $0 == .alertFirstButtonReturn { finishEditing(e) } }
    }

    func finishEditing(_ e: RemoteEdit) {
        // Never delete the only copy of someone's changes.
        if e.isDirty { NSWorkspace.shared.activateFileViewerSelecting([e.url]) }
        else { try? FileManager.default.removeItem(at: e.url.deletingLastPathComponent()) }
        edits.removeAll { $0.id == e.id }
        watchEdits()
        onIdle()
    }

    // MARK: SCP

    /// Each transfer logs in again, because scp has no connection to share.
    func scp(upload files: [URL]? = nil, path: String, to folder: URL? = nil) {
        do {
            let launch = try Launch.scp(host, upload: files != nil, path: path)
            let title = files.map { Self.title($0.map(\.lastPathComponent)) } ?? Self.title([RemotePath(path).name])
            let t = add(Transfer(title: title, kind: files != nil ? .upload : .download, usesSCP: true))
            ShellEnvironment.shared.whenReady { [self] env in
                let ended = DispatchSemaphore(value: 0)
                var reason: String?
                do {
                    let c = try makeConnection(launch, env) { reason = $0; ended.signal() }
                    scpConnections[t.id] = c
                    DispatchQueue.global(qos: .userInitiated).async {
                        var result = Result { () throws -> [URL] in
                            let s = SCPTransfer(input: c.input, output: c.output, progress: t.progress)
                            if let files { try s.upload(files); return [] }
                            return try s.download(to: folder ?? URL(fileURLWithPath: NSTemporaryDirectory()))
                        }
                        Darwin.close(c.output); Darwin.close(c.input)
                        let nothing = t.progress.snapshot == TransferProgress.Snapshot()
                        // What ssh printed explains a lost connection better. An empty download is one too.
                        _ = ended.wait(timeout: .now() + 2)
                        c.close()
                        DispatchQueue.main.async { [self] in
                            if t.progress.isCancelled { result = .failure(CancellationError()) }
                            else if case .failure(let e) = result, (e as? SFTPError) == .disconnected() { result = .failure(LaunchError(reason ?? e.localizedDescription)) }
                            else if files == nil, nothing, case .success(let made) = result, made.isEmpty { result = .failure(LaunchError(reason ?? SFTPError.disconnected().localizedDescription)) }
                            scpConnections[t.id] = nil
                            finish(t, result)
                        }
                    }
                } catch { finish(t, .failure(error)) }
            }
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: Sheets

struct PermissionsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let browser: FileBrowser, items: [RemoteEntry]
    @State private var mode: UInt32 = 0
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Permissions", "權限")).font(.headline)
            Text(items.count == 1 ? items[0].name : L("\(items.count) items", "\(items.count) 個項目")).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                GridRow { Text(""); Text(L("Read", "讀取")); Text(L("Write", "寫入")); Text(L("Execute", "執行")) }.foregroundStyle(.secondary)
                row(L("Owner", "擁有者"), 6); row(L("Group", "群組"), 3); row(L("Others", "其他人"), 0)
            }
            HStack {
                Text(L("Octal", "八進位"))
                TextField("644", text: $text).textFieldStyle(.roundedBorder).font(.body.monospaced()).frame(width: 70)
                    .onChange(of: text) { if let m = Self.parse(text) { mode = m } }
            }
            if items.contains(where: { $0.attributes.isDirectory }) { Text(L("Files inside folders are not changed.", "不會更改資料夾裡面的檔案。")).font(.callout).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button(L("Cancel", "取消"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(QuietButton())
                Button(L("Apply", "套用")) { browser.setPermissions(items, mode); dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(PrimaryButton()).disabled(Self.parse(text) != mode)
            }
        }
        .padding(18).frame(width: 330)
        .onAppear { set((items.first?.attributes.mode ?? 0o644) & 0o777) }
    }

    private static func parse(_ t: String) -> UInt32? { t.count == 3 ? UInt32(t, radix: 8) : nil }
    private func set(_ m: UInt32) { mode = m; text = String(format: "%03o", Int(m)) }

    private func row(_ title: String, _ shift: UInt32) -> some View {
        GridRow {
            Text(title)
            ForEach([4, 2, 1] as [UInt32], id: \.self) { bit in
                Toggle(title, isOn: Binding(get: { mode & bit << shift != 0 }, set: { set($0 ? mode | bit << shift : mode & ~(bit << shift)) })).labelsHidden()
            }
        }
    }
}

struct SCPSheet: View {
    @Environment(\.dismiss) private var dismiss
    let browser: FileBrowser
    @State private var path = "~"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Transfer with SCP", "用 SCP 傳輸")).font(.headline)
            Text(L("For servers without SFTP. SCP cannot list folders, so enter the full path on “\(browser.host.shortName)”.", "適合沒有開啟 SFTP 的伺服器。SCP 不能瀏覽資料夾,請輸入「\(browser.host.shortName)」上的完整路徑。"))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField(L("Path on the server", "遠端路徑"), text: $path, prompt: Text("/var/log/app.log")).textFieldStyle(.roundedBorder)
            Text(L("Uploading replaces files with the same name without asking. Downloading never replaces files on this Mac.", "上傳會直接取代遠端的同名檔案,不會再詢問。下載不會取代這台 Mac 上的檔案。"))
                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L("Cancel", "取消"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(QuietButton())
                Spacer()
                Button(L("Upload Into This Folder…", "上傳到這個資料夾…")) {
                    let p = NSOpenPanel()
                    p.canChooseDirectories = true; p.allowsMultipleSelection = true; p.prompt = L("Upload", "上傳")
                    p.message = L("Upload to \(path)", "上傳到 \(path)")
                    p.begin { if $0 == .OK { browser.scp(upload: p.urls, path: path); dismiss() } }
                }
                Button(L("Download", "下載")) {
                    browser.scp(path: path, to: FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first)
                    dismiss()
                }.disabled(["", "~", "/"].contains(path.trimmed))
            }
        }.padding(18).frame(width: 460)
    }
}

/// Picks a host and folder to copy to. The files go through this Mac, so the two hosts need not reach each other.
struct CopySheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let request: CopyRequest
    @State private var target: Launch?

    var body: some View {
        let hosts = candidates
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Copy \(FileBrowser.title(request.items.map(\.name)).trimmed) to Another Host", "把\(FileBrowser.title(request.items.map(\.name)))複製到其他主機")).font(.headline).lineLimit(2)
            Text(L("From “\(request.browser.host.shortName)”. The files pass through this Mac without being stored on it.", "來源是「\(request.browser.host.shortName)」。檔案會經過這台 Mac,但不會存在上面。")).font(.callout).foregroundStyle(.secondary)
            Picker(L("Copy to", "複製到"), selection: $target) {
                Text(L("Choose a host…", "選擇主機…")).tag(Launch?.none)
                ForEach(hosts, id: \.launch) { Text($0.host.shortName + (state.browsers[$0.launch] != nil ? L(" (connected)", "(已連線)") : "")).tag(Launch?.some($0.launch)) }
            }
            Group {
                if let target, let host = hosts.first(where: { $0.launch == target })?.host {
                    if let b = state.browsers[target] { FolderPicker(browser: b) }
                    else { Button(L("Connect", "連線")) { state.openFiles(host, target) }.frame(maxWidth: .infinity, maxHeight: .infinity) }
                } else { UIColor.clear }
            }.frame(height: 260)
            HStack {
                Spacer()
                Button(L("Cancel", "取消"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(QuietButton())
                CopyButton(request: request, destination: target.flatMap { state.browsers[$0] }) { dismiss() }
            }
        }.padding(18).frame(width: 460)
    }

    private var candidates: [(launch: Launch, host: Host)] {
        var seen = Set<Launch>()
        return (state.browsers.values.map(\.host).sorted { $0.displayName < $1.displayName } + state.vaultHosts.map(\.host))
            .compactMap { h in (try? Launch.sftp(h)).map { ($0, h) } }.filter { seen.insert($0.0).inserted }
    }

    private struct CopyButton: View {
        let request: CopyRequest, destination: FileBrowser?
        let done: () -> Void
        var body: some View {
            if let destination { Ready(request: request, destination: destination, done: done) }
            else { Button(L("Copy Here", "複製到這裡")) {}.disabled(true) }
        }
        private struct Ready: View {
            let request: CopyRequest
            @ObservedObject var destination: FileBrowser
            let done: () -> Void
            var body: some View {
                Button(L("Copy Here", "複製到這裡")) { request.browser.copy(request.items, to: destination, then: done) }
                    .keyboardShortcut(.defaultAction).buttonStyle(PrimaryButton()).disabled(destination.state != .ready || destination.isLoading)
            }
        }
    }
}

private struct FolderPicker: View {
    @ObservedObject var browser: FileBrowser

    var body: some View {
        switch browser.state {
        case .connecting(let notice):
            VStack(spacing: 10) { ProgressView(); Text(notice ?? L("Connecting…", "正在連線…")).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ended(let reason):
            VStack(spacing: 10) {
                Text(reason).multilineTextAlignment(.center).textSelection(.enabled)
                Button(L("Reconnect", "重新連線")) { browser.connect() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready:
            VStack(spacing: 6) {
                HStack {
                    Button { browser.go(browser.path.parent) } label: { Image(systemName: "chevron.up") }.disabled(browser.path.isRoot)
                        .help(L("Parent Folder", "上一層")).accessibilityLabel(L("Parent Folder", "上一層"))
                    Text(browser.path.display).lineLimit(1).truncationMode(.head)
                    Spacer()
                    if browser.isLoading { ProgressView().controlSize(.small) }
                    Button { browser.newFolder() } label: { Image(systemName: "folder.badge.plus") }.help(L("New Folder", "新增資料夾")).accessibilityLabel(L("New Folder", "新增資料夾"))
                }.buttonStyle(IconButton(size: 26))
                List(browser.entries.filter(\.attributes.isDirectory)) { e in
                    Label(e.name, systemImage: "folder").lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        .onTapGesture(count: 2) { browser.go(e.path) }
                }
                if let error = browser.error { Text(error).font(.caption).foregroundStyle(.orange).lineLimit(2) }
            }
        }
    }
}
