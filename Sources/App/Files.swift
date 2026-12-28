import SwiftUI

/// One SFTP connection: the folder being shown and the transfers through it. Main thread only.
final class FileBrowser: ObservableObject {
    enum State: Equatable { case connecting(String?), ready, ended(String) }

    struct Transfer: Identifiable {
        enum State: Equatable { case running, done, cancelled, failed(String) }
        let id = UUID()
        enum Kind { case upload, download, copy, delete }
        let title: String, kind: Kind
        var usesSCP = false
        /// Where a copy to another host goes; that browser owns the connection.
        var destination: FileBrowser?
        var progress = TransferProgress()
        let batch = TransferBatch()
        var snapshot = TransferProgress.Snapshot()
        var state = State.running
        var created: [URL] = []
        var canResume: Bool { state != .running && state != .done && !batch.remaining.isEmpty }
    }

    let host: Host
    @Published private(set) var state = State.connecting(nil)
    @Published private(set) var path = RemotePath("/")
    @Published private(set) var entries: [RemoteEntry] = []
    @Published private(set) var isLoading = false
    @Published var error: String?
    @Published private(set) var transfers: [Transfer] = []
    @Published var edits: [RemoteEdit] = []
    /// Copies from other hosts that are writing here.
    @Published private var incoming = 0
    var isTransferring: Bool { incoming > 0 || transfers.contains { $0.state == .running } }
    /// A stopped copy to `b` could still go on.
    func canResume(to b: FileBrowser) -> Bool { transfers.contains { $0.destination === b && $0.canResume } }
    var client: SFTPClient? { state == .ready ? connection?.client : nil }
    var scpConnections: [UUID: SFTPConnection] = [:]
    private var waiting: [(ready: () -> Void, failed: (String) -> Void)] = []
    private var editTimer: Timer?

    private let launch: Launch
    let onIdle: () -> Void
    private var connection: SFTPConnection?
    private var startError: String?
    private var closed = false
    private var endings: [UUID: (Error?) -> Void] = [:]
    private var loadID = 0
    private var timer: Timer?
    private var question: NSWindow?

    /// `onIdle` is called when the connection or its last transfer ends.
    init(host: Host, launch: Launch, onIdle: @escaping () -> Void) {
        self.host = host; self.launch = launch; self.onIdle = onIdle
        connect()
    }

    // MARK: Connection

    func connect() {
        state = .connecting(nil)
        startError = nil
        ShellEnvironment.shared.whenReady { [self] env in
            guard !closed else { return }
            do {
                let c = try makeConnection(launch, env) { [weak self] in self?.ended($0) }
                connection = c
                let previous = entries.isEmpty ? nil : path
                DispatchQueue.global(qos: .userInitiated).async { [self] in
                    do {
                        try c.client.start()
                        let home = try c.client.realpath(RemotePath("."))
                        DispatchQueue.main.async { [self] in
                            guard connection === c, !closed else { return }
                            state = .ready
                            go(previous ?? home)
                            let work = waiting
                            waiting = []
                            work.forEach { $0.ready() }
                        }
                    } catch {
                        // A dropped connection is explained better by what ssh printed.
                        if error as? SFTPError != .disconnected() { DispatchQueue.main.async { self.startError = error.localizedDescription } }
                        // ssh normally exits by itself; give it time to say why.
                        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { c.close(quietly: false) }
                    }
                }
            } catch { ended(error.localizedDescription) }
        }
    }

    /// Runs `work` now or once connected, connecting again if needed.
    func whenReady(_ work: @escaping () -> Void, orFail failed: @escaping (String) -> Void) {
        switch state {
        case .ready: work()
        case .connecting: waiting.append((work, failed))
        case .ended: waiting.append((work, failed)); connect()
        }
    }

    /// Password and host key questions are answered from the keychain or asked in the window.
    func makeConnection(_ launch: Launch, _ env: [String: String], onEnd: @escaping (String?) -> Void) throws -> SFTPConnection {
        guard let program = ShellEnvironment.find(launch.program, in: env) else { throw LaunchError(L("Could not find \(launch.program). Check that it runs in a terminal.", "找不到 \(launch.program),請確認終端機裡可以執行它。")) }
        guard let helper = Bundle.main.url(forAuxiliaryExecutable: Launch.helper) else { throw LaunchError(L("The app is incomplete. Reinstall or rebuild Bolt.", "App 不完整,請重新建置 Bolt")) }
        if host.kind == .aws, AWS.usesTemporaryKey(host) { try TemporaryKey.prepare() }
        let host = host
        let broker = SecretBroker.make(for: host, launch: launch, environment: env)
        return try SFTPConnection(launch, program: program, helper: helper, environment: env, ask: { [weak self] q in
            if case .secret(let prompt) = q, let known = broker?.answer(prompt) { return known }
            return self?.ask(q)
        }, explain: { SFTPConnection.explain($0, for: host) }, onEnd: onEnd)
    }

    func disconnect() {
        closed = true
        editTimer?.invalidate()
        for e in edits { finishEditing(e) }
        question.map { $0.sheetParent?.endSheet($0, returnCode: .cancel) }
        transfers.forEach { $0.progress.cancel() }
        scpConnections.values.forEach { $0.close() }
        let client = client, connection = connection, batches = transfers.map { ($0.batch, $0.kind == .copy ? $0.destination?.client : client) }
        guard let client, batches.contains(where: { $0.0.isPartial }) else { batches.forEach { $0.0.discard($0.1) }; connection?.close(); return }
        // Give the server a moment to remove unfinished uploads.
        batches.forEach { $0.0.discard($0.1) }
        DispatchQueue.global().async { _ = try? client.realpath(RemotePath(".")); connection?.close() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { connection?.close() }
    }

    private func ended(_ reason: String?) {
        connection = nil
        question.map { $0.sheetParent?.endSheet($0, returnCode: .cancel) }
        isLoading = false
        let text = startError ?? reason ?? L("Connection cancelled", "已取消連線")
        state = .ended(text)
        let work = waiting
        waiting = []
        work.forEach { $0.failed(text) }
        onIdle()
    }

    private func ask(_ q: SFTPConnection.Question) -> String? {
        let done = DispatchSemaphore(value: 0)
        var answer: String?
        DispatchQueue.main.async { [self] in
            if case .notice(let text) = q { if state == .ready { error = text } else if case .connecting = state { state = .connecting(text) }; done.signal(); return }
            guard !closed, let window = NSApp.questionWindow else { done.signal(); return }
            let info = L("File transfer · \(host.shortName)", "檔案傳輸 · \(host.shortName)")
            let finish: (String?) -> Void = { answer = $0; self.question = nil; done.signal() }
            switch q {
            case .confirm(let text): question = askSheet(text.trimmed, info: info, field: nil, ok: L("Trust and Continue", "信任並繼續"), on: window) { finish($0.map { _ in "yes" }) }
            case .secret(let text), .notice(let text): question = askSheet(text.trimmed, info: info, field: (true, ""), ok: L("OK", "好"), on: window, done: finish)
            }
        }
        done.wait()
        return answer
    }

    // MARK: Browsing

    func go(_ target: RemotePath, keepingError: Bool = false) {
        guard state == .ready, let client = connection?.client else { return }
        loadID += 1
        let id = loadID
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result<(RemotePath, [RemoteEntry]), Error> {
                let real = try client.realpath(target)
                let list = try client.list(real).sorted {
                    $0.attributes.isDirectory != $1.attributes.isDirectory ? $0.attributes.isDirectory
                        : $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
                return (real, list)
            }
            DispatchQueue.main.async { [self] in
                guard id == loadID else { return } // a newer request won
                isLoading = false
                switch result {
                case .success(let (real, list)): path = real; entries = list; if !keepingError { error = nil }
                case .failure(let e): if state == .ready { error = "\(target.display):\(e.localizedDescription)" }
                }
            }
        }
    }

    /// "~" and relative paths start at the login folder or the current one.
    func go(typed text: String) {
        let t = text.trimmed
        if t.isEmpty || t == "~" { go(RemotePath(".")) }
        else if t.hasPrefix("~/") { go(RemotePath("./" + t.dropFirst(2))) }
        else { go(t.hasPrefix("/") ? RemotePath(t) : path.appending(t)) }
    }

    func refresh(keepingError: Bool = false) { go(path, keepingError: keepingError) }

    // MARK: Transfers

    func download(_ items: [RemoteEntry], to folder: URL) {
        guard !items.isEmpty else { return }
        run(title: Self.label(items.map(\.name)), kind: .download) { try $0.download(items, to: folder) }
    }

    /// For a drag to Finder, which waits until it is told that the file is there.
    func download(_ item: RemoteEntry, promisedIn folder: URL, then done: @escaping (Error?) -> Void) {
        guard client != nil else { done(SFTPError.disconnected()); return }
        let t = add(Transfer(title: Self.label([item.name]), kind: .download))
        endings[t.id] = done
        start(t) { try $0.download([item], to: folder) }
    }

    func dragItem(_ r: FileRow) -> NSPasteboardWriting? {
        entries.first { Data($0.path.bytes) == r.id }.map { RemoteFilePromise($0, in: self) }
    }

    /// Into the folder being shown, or the given one.
    func upload(_ files: [URL], to folder: RemotePath? = nil) {
        guard !files.isEmpty else { return }
        let directory = folder ?? path
        resolve(files.map(SFTPTransfer.remoteName), in: directory) { [self] replacing, skipping in
            startUpload(files.filter { !skipping.contains(SFTPTransfer.remoteName($0)) }, to: directory, replacing: replacing)
        }
    }

    /// Copies files from this host to the folder that `destination` shows, or the given one.
    func copy(_ items: [RemoteEntry], to destination: FileBrowser, in folder: RemotePath? = nil, then done: @escaping () -> Void = {}) {
        let directory = folder ?? destination.path
        destination.resolve(items.map(\.name), in: directory) { [self] replacing, skipping in
            let rest = items.filter { !skipping.contains($0.name) }
            if !rest.isEmpty {
                run(title: Self.label(rest.map(\.name)) + " → " + destination.host.shortName, kind: .copy, destination: destination) { try $0.copy(rest, to: directory, replacing: replacing); return [] }
            }
            done()
        }
    }

    /// Asks what to do with names that exist in the folder. Not called back when cancelled.
    private func resolve(_ names: [String], in directory: RemotePath, then: @escaping (_ replacing: Set<String>, _ skipping: Set<String>) -> Void) {
        guard let client else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { Set(try client.list(directory).map(\.name)) }
            DispatchQueue.main.async { [self] in
                let existing: Set<String>
                switch result {
                case .success(let found): existing = found
                case .failure(let e): error = e.localizedDescription; return
                }
                let conflicts = names.filter(existing.contains)
                guard !conflicts.isEmpty else { then([], []); return }
                guard let window = NSApp.questionWindow else { return }
                let alert = NSAlert()
                alert.messageText = L("The server already has \(Self.title(conflicts))", "遠端已有\(Self.title(conflicts))")
                alert.informativeText = L("\(host.shortName): \(directory.display)\nReplacing cannot be undone. Folders with the same name are merged, and files with the same name inside them are replaced.", "\(host.shortName):\(directory.display)\n取代後無法復原。同名的資料夾會合併,裡面的同名檔案會被取代。")
                for t in [L("Skip", "略過"), L("Replace", "取代"), L("Cancel", "取消")] { alert.addButton(withTitle: t) }
                alert.buttons[1].hasDestructiveAction = true
                alert.buttons[2].keyEquivalent = "\u{1b}"
                alert.beginSheetModal(for: window) { response in
                    if response == .alertSecondButtonReturn { then(Set(conflicts), []) }
                    if response == .alertFirstButtonReturn { then([], Set(conflicts)) }
                }
            }
        }
    }

    func startUpload(_ files: [URL], to directory: RemotePath, replacing: Set<String>) {
        guard !files.isEmpty else { return }
        run(title: Self.label(files.map(\.lastPathComponent)), kind: .upload) { try $0.upload(files, to: directory, replacing: replacing); return [] }
    }

    func add(_ t: Transfer) -> Transfer { transfers.insert(t, at: 0); startTimer(); return t }

    func run(title: String, kind: Transfer.Kind, destination: FileBrowser? = nil, _ work: @escaping (SFTPTransfer) throws -> [URL]) {
        guard client != nil else { return }
        start(add(Transfer(title: title, kind: kind, destination: destination)), work)
    }

    private func start(_ t: Transfer, _ work: @escaping (SFTPTransfer) throws -> [URL]) {
        guard let own = client, let writing = t.kind == .copy ? t.destination?.client : own else { finish(t, .failure(SFTPError.disconnected())); return }
        if t.destination !== self { t.destination?.incoming += 1 }
        let transfer = SFTPTransfer(client: writing, source: t.kind == .copy ? own : nil, progress: t.progress, batch: t.batch)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try work(transfer) }
            DispatchQueue.main.async { [self] in
                if let d = t.destination, d !== self { d.incoming -= 1; d.refresh(keepingError: true) }
                // Removed from the list, or disconnected, while it was stopping.
                if closed || !transfers.contains(where: { $0.id == t.id }) { t.batch.discard(t.kind == .copy ? t.destination?.client : client) }
                finish(t, result)
                // After the result is known: a stopped copy keeps the other connection for resuming.
                t.destination?.onIdle()
            }
        }
    }

    func finish(_ t: Transfer, _ result: Result<[URL], Error>) {
        if let done = endings.removeValue(forKey: t.id) {
            switch result {
            case .success(let urls): done(urls.isEmpty ? LaunchError(t.progress.snapshot.failures.first ?? L("Nothing was downloaded", "沒有下載任何檔案")) : nil)
            case .failure(let e): done(e is CancellationError ? CocoaError(.userCancelled) : e)
            }
        }
        if let i = transfers.firstIndex(where: { $0.id == t.id }) {
            let s = t.progress.snapshot
            transfers[i].snapshot = s
            switch result {
            case .success(let urls):
                transfers[i].created = urls
                transfers[i].state = s.failures.isEmpty ? .done : .failed(s.failures.prefix(3).joined(separator: "\n") + (s.failures.count > 3 ? L("\n…\(s.failures.count) problems in total", "\n…共 \(s.failures.count) 個問題") : ""))
            case .failure(let e): transfers[i].state = e is CancellationError ? .cancelled : .failed(e.localizedDescription)
            }
        }
        if t.kind != .download, state == .ready { refresh(keepingError: true) }
        if !transfers.contains(where: { $0.state == .running }) { timer?.invalidate(); timer = nil }
        if !isTransferring { onIdle() }
    }

    /// Goes on with what is left, reconnecting first if needed.
    func resume(_ t: Transfer) {
        guard let i = transfers.firstIndex(where: { $0.id == t.id }), transfers[i].canResume else { return }
        transfers[i].progress = TransferProgress()
        transfers[i].snapshot = .init()
        transfers[i].state = .running
        let t = transfers[i]
        startTimer()
        let fail: (String) -> Void = { [self] in finish(t, .failure(LaunchError($0))) }
        let go = { [self] in start(t) { try $0.resume(); return t.batch.created } }
        whenReady({ if let d = t.destination, d !== self { d.whenReady(go, orFail: fail) } else { go() } }, orFail: fail)
    }

    func clear(_ t: Transfer) {
        if t.state == .running { t.progress.cancel(); scpConnections[t.id]?.close(); return }
        t.batch.discard(t.kind == .copy ? t.destination?.client : client)
        transfers.removeAll { $0.id == t.id }
        onIdle()
    }

    func watchEdits() {
        guard !edits.isEmpty else { editTimer?.invalidate(); editTimer = nil; return }
        guard editTimer == nil else { return }
        editTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in self?.checkEdits() }
    }

    private func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self else { return }
            for i in self.transfers.indices where self.transfers[i].state == .running { self.transfers[i].snapshot = self.transfers[i].progress.snapshot }
        }
    }

    /// Names a transfer; `title` is for the middle of a sentence.
    static func label(_ names: [String]) -> String { names.count == 1 ? names[0] : L("\(names.count) items", "\(names.count) 個項目") }
    static func title(_ names: [String]) -> String { names.count == 1 ? L("“\(names[0])”", "「\(names[0])」") : L("\(names.count) of these items", " \(names.count) 個項目") }
}

/// A question as a sheet, so other sessions keep running. Without `field` it is a yes/no
/// question that Return does not answer. `done` gets nil when cancelled.
@discardableResult
func askSheet(_ message: String, info: String, field: (secret: Bool, initial: String)?, ok: String, on window: NSWindow, done: @escaping (String?) -> Void) -> NSWindow {
    let alert = NSAlert()
    alert.messageText = message
    alert.informativeText = info
    alert.addButton(withTitle: ok)
    alert.addButton(withTitle: L("Cancel", "取消"))
    // NSAlert only binds Escape to a button literally titled "Cancel".
    alert.buttons[1].keyEquivalent = "\u{1b}"
    var input: NSTextField?
    if let field {
        let f = field.secret ? NSSecureTextField() : NSTextField()
        f.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        f.stringValue = field.initial
        f.cell?.sendsActionOnEndEditing = false
        f.target = alert.buttons[0]
        f.action = #selector(NSButton.performClick(_:))
        alert.accessoryView = f
        alert.window.initialFirstResponder = f
        input = f
    } else { alert.buttons[0].keyEquivalent = "" }
    alert.beginSheetModal(for: window) { done($0 == .alertFirstButtonReturn ? input?.stringValue ?? "" : nil) }
    return alert.window
}

// MARK: Panel

struct FilesPanel: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        if let host = state.currentSession?.host {
            if let (host, launch) = state.fileTarget(host) {
                if let browser = state.browsers[launch] {
                    FileList(browser: browser).id(ObjectIdentifier(browser))
                } else {
                    VStack(spacing: 14) {
                        Image(systemName: "folder").font(.system(size: 24)).foregroundStyle(Style.accent)
                            .frame(width: 60, height: 60).background(Style.accent.opacity(0.1), in: Circle()).accessibilityHidden(true)
                        Text(L("Browse the files on “\(host.shortName)”.\nThis opens a separate SFTP connection.", "瀏覽「\(host.shortName)」的檔案,\n會另外開一條 SFTP 連線。")).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(3)
                        Button(L("Connect", "連線")) { state.openFiles() }.buttonStyle(PrimaryButton())
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if state.canSetUpFiles(host) {
                AWSFilesSetup(host: state.fileHost(host))
            } else { PanelEmpty(symbol: "folder", text: L("File transfer only works over\nSSH, gcloud and AWS SSM.", "檔案傳輸只支援\nSSH、gcloud 和 AWS SSM。")) }
        } else { PanelEmpty(symbol: "folder", text: L("Open a connection first.", "先開啟一個連線。")) }
    }
}

private struct FileList: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var browser: FileBrowser
    @State private var selection = Set<Data>()
    @AppStorage("showHiddenFiles") private var showHidden = false

    private var visible: [RemoteEntry] { showHidden ? browser.entries : browser.entries.filter { !$0.name.hasPrefix(".") } }
    private var selected: [RemoteEntry] { visible.filter { selection.contains(Data($0.path.bytes)) } }

    @State private var showsSCP = false
    @State private var permissions: PermissionRequest?
    private struct PermissionRequest: Identifiable { let id = UUID(), items: [RemoteEntry] }

    var body: some View {
        Group { content }
            .sheet(isPresented: $showsSCP) { SCPSheet(browser: browser) }
            .sheet(item: $permissions) { PermissionsSheet(browser: browser, items: $0.items) }
    }

    @ViewBuilder private var content: some View {
        if browser.state == .ready {
            header
            list
            BrowserActivity(browser: browser)
            hint
            footer
        } else {
            BrowserStatus(browser: browser, showsSCP: $showsSCP)
            BrowserActivity(browser: browser)
        }
    }

    private var header: some View {
        HStack(spacing: 2) {
            icon("chevron.up", L("Parent Folder", "上一層")) { browser.go(browser.path.parent) }.disabled(browser.path.isRoot)
            icon("house", L("Login Folder", "登入時的資料夾")) { browser.go(typed: "~") }
            PathField(path: browser.path.display) { browser.go(typed: $0) }
            if browser.isLoading { ProgressView().controlSize(.small).frame(width: 26, height: 26) } else { icon("arrow.clockwise", L("Refresh", "重新整理")) { browser.refresh() } }
            Menu {
                Toggle(L("Show Hidden Files", "顯示隱藏檔"), isOn: $showHidden)
                Divider()
                Button(L("New Folder…", "新增資料夾…")) { browser.newFolder() }
                Button(L("Choose Editor…", "選擇編輯器…")) { FileBrowser.chooseEditor {} }
                Button(L("Transfer with SCP…", "用 SCP 傳輸…")) { showsSCP = true }
                Button(L("Open in Two Columns", "用雙欄開啟")) { state.openDualFiles(browser.host) }
                Divider()
                Button(L("Disconnect SFTP", "中斷 SFTP 連線")) { state.closeFiles(browser) }
            } label: { Image(systemName: "ellipsis") }.menuStyle(.button).buttonStyle(IconButton(size: 26)).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("More", "更多"))
        }
        .padding(.horizontal, 10).padding(.bottom, 8)
        .onChange(of: browser.path) { selection = [] }
    }

    private func icon(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }.buttonStyle(IconButton(size: 26)).help(label).accessibilityLabel(label)
    }

    private var list: some View {
        FileTable(rows: visible.map(FileRow.init), selection: $selection, place: browser.path.display, compact: true, open: { r in
            if r.isFolder { browser.go(RemotePath(bytes: Array(r.id))) } else { download(entries([r])) }
        }, menu: { menu(entries($0)) }, dragItem: browser.dragItem, accepts: { $0.draggingPasteboard.types?.contains(.fileURL) == true }, drop: { info, folder in
            let files = (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
            browser.upload(files, to: folder.map { RemotePath(bytes: Array($0.id)) })
            return !files.isEmpty
        })
        .overlay {
            if visible.isEmpty, !browser.isLoading {
                Text(browser.entries.isEmpty ? L("Empty folder", "空資料夾") : L("Only hidden files", "只有隱藏檔")).foregroundStyle(.secondary).allowsHitTesting(false)
            }
        }
    }

    private func entries(_ rows: [FileRow]) -> [RemoteEntry] {
        let ids = Set(rows.map(\.id))
        return visible.filter { ids.contains(Data($0.path.bytes)) }
    }

    private func menu(_ items: [RemoteEntry]) -> [MenuEntry] {
        guard let first = items.first else {
            return [MenuEntry(title: L("New Folder…", "新增資料夾…")) { browser.newFolder() }, MenuEntry(title: L("Upload…", "上傳…"), action: chooseUpload)]
        }
        var out: [MenuEntry] = []
        if items.count == 1, first.attributes.isDirectory { out.append(MenuEntry(title: L("Open", "打開")) { browser.go(first.path) }) }
        out.append(MenuEntry(title: L("Download", "下載")) { download(items) })
        out.append(MenuEntry(title: L("Download To…", "下載到…")) { chooseFolder { browser.download(items, to: $0) } })
        out.append(MenuEntry(title: L("Copy to Another Host…", "複製到其他主機…")) { state.copyRequest = CopyRequest(browser: browser, items: items) })
        out.append(.separator)
        if items.count == 1 {
            if first.attributes.isRegular { out.append(MenuEntry(title: L("Edit", "編輯")) { browser.edit(first) }) }
            out.append(MenuEntry(title: L("Rename…", "重新命名…")) { browser.rename(first) })
        }
        out.append(MenuEntry(title: L("Permissions…", "權限…")) { permissions = PermissionRequest(items: items) })
        out.append(MenuEntry(title: L("Copy Path", "拷貝路徑")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(items.map(\.path.display).joined(separator: "\n"), forType: .string)
        })
        return out + [.separator, MenuEntry(title: L("Delete…", "刪除…")) { browser.confirmDelete(items) }]
    }

    /// What dragging does, and the way to the larger view: neither can be guessed from a list.
    private var hint: some View {
        HStack(spacing: 6) {
            Image(systemName: "hand.draw").accessibilityHidden(true)
            Text(L("Drag in to upload, out to download", "拖進來上傳,拖出去下載")).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            Button { state.openDualFiles(browser.host) } label: { Label(L("Two Columns", "雙欄"), systemImage: "rectangle.split.2x1") }
                .buttonStyle(LinkButton()).fixedSize().help(L("This Mac and the host side by side ⌥⌘E", "Mac 和主機左右並排 ⌥⌘E"))
        }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.top, 8)
    }

    private var footer: some View {
        HStack {
            Button(action: chooseUpload) { Label(L("Upload…", "上傳…"), systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
            Button { download(selected) } label: { Label(L("Download", "下載"), systemImage: "square.and.arrow.down").frame(maxWidth: .infinity) }
                .disabled(selected.isEmpty).help(L("Download the selected items to Downloads", "下載選取的項目到「下載項目」"))
        }.buttonStyle(QuietButton()).padding(10)
    }

    private func download(_ items: [RemoteEntry]) {
        guard let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
        browser.download(items, to: folder)
    }

    private func chooseFolder(_ then: @escaping (URL) -> Void) {
        let p = NSOpenPanel()
        p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true; p.prompt = L("Download Here", "下載到這裡")
        p.begin { if $0 == .OK, let url = p.url { then(url) } }
    }

    private func chooseUpload() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.allowsMultipleSelection = true; p.prompt = L("Upload", "上傳")
        p.message = L("Upload to \(browser.path.display)", "上傳到 \(browser.path.display)")
        p.begin { if $0 == .OK { browser.upload(p.urls) } }
    }
}

/// While connecting, or after the connection ended.
struct BrowserStatus: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var browser: FileBrowser
    @Binding var showsSCP: Bool
    @State private var changesLogin = false

    var body: some View {
        if changesLogin, case .ended = browser.state { AWSFilesSetup(host: browser.host) } else { status }
    }

    private var status: some View {
        VStack(spacing: 12) {
            if case .ended(let reason) = browser.state {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                Text(reason).multilineTextAlignment(.center).textSelection(.enabled)
                HStack { Button(L("Close", "關閉")) { state.closeFiles(browser) }.buttonStyle(QuietButton()); Button(L("Reconnect", "重新連線")) { browser.connect() }.buttonStyle(PrimaryButton()) }
                if browser.host.kind == .aws { Button(L("Change Login…", "變更登入方式…")) { changesLogin = true }.buttonStyle(LinkButton()) }
                Button(L("Use SCP Instead…", "改用 SCP…")) { showsSCP = true }.buttonStyle(LinkButton())
            } else {
                ProgressView()
                Text(notice ?? L("Connecting to “\(browser.host.shortName)”…", "正在連線到「\(browser.host.shortName)」…")).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button(L("Cancel", "取消")) { state.closeFiles(browser) }.buttonStyle(QuietButton())
            }
        }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var notice: String? { if case .connecting(let n) = browser.state { return n }; return nil }
}

/// Shows where a list is, and goes to what is typed.
struct PathField: View {
    let path: String, go: (String) -> Void
    @State private var typed = ""
    @FocusState private var editing: Bool

    var body: some View {
        TextField(L("Path", "路徑"), text: $typed).textFieldStyle(.plain).font(.callout).padding(.horizontal, 8).frame(height: 26)
            .foregroundStyle(editing ? AnyShapeStyle(.primary) : AnyShapeStyle(.clear)).focused($editing)
            .overlay {
                // A text field cannot keep the end of a long path in view.
                if !editing {
                    Text(typed).font(.callout).lineLimit(1).truncationMode(.head).padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, alignment: .leading).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: Style.smallCorner))
            .overlay(RoundedRectangle(cornerRadius: Style.smallCorner).strokeBorder(editing ? Style.accent.opacity(0.7) : Style.hairline))
            .padding(.horizontal, 4).help(path)
            .onSubmit { editing = false; go(typed) }
            .onAppear { typed = path }
            .onChange(of: path) { typed = path }
    }
}

/// Problems, open edits and transfers of one connection.
struct BrowserActivity: View {
    @ObservedObject var browser: FileBrowser

    var body: some View {
        if let error = browser.error {
            Divider()
            HStack(alignment: .top) {
                Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                Spacer(minLength: 4)
                Button { browser.error = nil } label: { Image(systemName: "xmark") }.buttonStyle(IconButton(size: 26)).help(L("Close", "關閉")).accessibilityLabel(L("Close", "關閉"))
            }.padding(8)
        }
        if !browser.edits.isEmpty {
            Divider()
            VStack(spacing: 8) { ForEach(browser.edits) { EditRow(edit: $0, browser: browser) } }.padding(8)
        }
        if !browser.transfers.isEmpty {
            Divider()
            ScrollView {
                VStack(spacing: 10) { ForEach(browser.transfers) { TransferRow(transfer: $0, clear: browser.clear, resume: browser.resume) } }.padding(8)
            }.frame(maxHeight: browser.transfers.count > 2 ? 190 : nil).fixedSize(horizontal: false, vertical: browser.transfers.count <= 2)
        }
    }
}

private struct EditRow: View {
    let edit: RemoteEdit, browser: FileBrowser

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "pencil").foregroundStyle(.secondary)
                Button(edit.path.name) { browser.show(edit) }.buttonStyle(LinkButton()).lineLimit(1).truncationMode(.middle).help(L("Show in the editor", "在編輯器顯示"))
                Spacer(minLength: 4)
                Button { browser.stopEditing(edit) } label: { Image(systemName: "xmark") }.buttonStyle(IconButton(size: 22)).help(L("Stop Editing", "停止編輯")).accessibilityLabel(L("Stop Editing", "停止編輯"))
            }
            switch edit.status {
            case .opened: Text(L("Editing. Each save is uploaded.", "編輯中,存檔後會自動上傳")).foregroundStyle(.secondary)
            case .uploading: Text(L("Uploading…", "正在上傳…")).foregroundStyle(.secondary)
            case .saved(let date): Text(L("Uploaded at ", "已上傳 · ") + date.formatted(date: .omitted, time: .standard)).foregroundStyle(.secondary)
            case .failed(let reason):
                HStack(alignment: .top) {
                    Text(reason).foregroundStyle(.orange).textSelection(.enabled)
                    Spacer(minLength: 4)
                    Button(L("Retry", "重試")) { browser.upload(edit) }.controlSize(.small)
                }
            }
        }.font(.caption)
    }
}

private struct TransferRow: View {
    let transfer: FileBrowser.Transfer
    let clear: (FileBrowser.Transfer) -> Void, resume: (FileBrowser.Transfer) -> Void

    private var symbol: String {
        switch transfer.kind { case .upload: return "arrow.up"; case .download: return "arrow.down"; case .copy: return "arrow.right"; case .delete: return "trash" }
    }

    var body: some View {
        let s = transfer.snapshot
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(.secondary)
                Text(transfer.title.trimmed).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if !transfer.created.isEmpty {
                    Button { NSWorkspace.shared.activateFileViewerSelecting(transfer.created) } label: { Image(systemName: "folder") }
                        .buttonStyle(IconButton(size: 22)).help(L("Show in Finder", "在 Finder 顯示")).accessibilityLabel(L("Show in Finder", "在 Finder 顯示"))
                }
                Button { clear(transfer) } label: { Image(systemName: "xmark") }.buttonStyle(IconButton(size: 22))
                    .help(transfer.state == .running ? L("Cancel", "取消") : L("Clear", "清除")).accessibilityLabel(transfer.state == .running ? L("Cancel", "取消") : L("Clear", "清除"))
            }
            switch transfer.state {
            case .running:
                // The listed size can be too small, for example for a growing log.
                if transfer.kind == .delete || s == .init() { ProgressView().controlSize(.small).frame(maxWidth: .infinity, alignment: .leading) }
                else { ProgressView(value: s.totalBytes > 0 ? min(1, Double(s.bytes) / Double(s.totalBytes)) : 0) }
                Text(amount(s)).foregroundStyle(.secondary)
            case .done: Text(L("Done · ", "完成 · ") + amount(s)).foregroundStyle(.secondary)
            case .cancelled: Text(L("Cancelled", "已取消")).foregroundStyle(.secondary)
            case .failed(let m):
                Text((s.files > 0 ? L("\(plural(s.files, "file")) done, the rest had problems:\n", "完成 \(s.files) 個檔案,其他有問題:\n") : "") + m).foregroundStyle(.orange).textSelection(.enabled)
            }
            if transfer.canResume {
                Button(transfer.batch.isPartial ? L("Resume", "繼續傳輸") : L("Try Again", "再試一次")) { resume(transfer) }.controlSize(.small)
            }
        }.font(.caption)
    }

    private func amount(_ s: TransferProgress.Snapshot) -> String {
        if transfer.kind == .delete { return L("\(plural(s.files, "item")) deleted", "已刪除 \(s.files) 個項目") }
        let done = Int64(clamping: s.bytes).formatted(.byteCount(style: .file)), total = Int64(clamping: s.totalBytes).formatted(.byteCount(style: .file))
        let files = s.totalFiles > 1 ? L("\(s.files) of \(s.totalFiles) files · ", "\(s.files) / \(s.totalFiles) 個檔案 · ") : ""
        return files + (transfer.state == .running ? "\(done) / \(total)" : done)
    }
}

extension Host {
    /// Pasted commands have no name of their own and can be long.
    var shortName: String {
        let name = kind == .command && self.name.isEmpty ? Host.saved(from: command).displayName : displayName
        return name.count > 50 ? name.prefix(24) + "…" + name.suffix(24) : name
    }
}
