import SwiftUI

/// One SFTP connection: the folder being shown and the transfers through it. Main thread only.
final class FileBrowser: ObservableObject {
    enum State: Equatable { case connecting(String?), ready, ended(String) }

    struct Transfer: Identifiable {
        enum State: Equatable { case running, done, cancelled, failed(String) }
        let id = UUID()
        let title: String, isUpload: Bool
        let progress = TransferProgress()
        var snapshot = TransferProgress.Snapshot()
        var state = State.running
        var created: [URL] = []
    }

    let host: Host
    @Published private(set) var state = State.connecting(nil)
    @Published private(set) var path = RemotePath("/")
    @Published private(set) var entries: [RemoteEntry] = []
    @Published private(set) var isLoading = false
    @Published var error: String?
    @Published private(set) var transfers: [Transfer] = []
    var isTransferring: Bool { transfers.contains { $0.state == .running } }

    private let launch: Launch
    private let onIdle: () -> Void
    private var connection: SFTPConnection?
    private var startError: String?
    private var closed = false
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
                guard let program = ShellEnvironment.find(launch.program, in: env) else { throw LaunchError(L("Could not find \(launch.program). Check that it runs in a terminal.", "找不到 \(launch.program),請確認終端機裡可以執行它。")) }
                guard let helper = Bundle.main.url(forAuxiliaryExecutable: Launch.helper) else { throw LaunchError(L("The app is incomplete. Reinstall or rebuild Bolt.", "App 不完整,請重新建置 Bolt")) }
                let broker = SecretBroker.make(for: host, launch: launch, environment: env)
                let c = try SFTPConnection(launch, program: program, helper: helper, environment: env,
                                           ask: { [weak self] q in
                                               if case .secret(let prompt) = q, let known = broker?.answer(prompt) { return known }
                                               return self?.ask(q)
                                           }, onEnd: { [weak self] in self?.ended($0) })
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
                        }
                    } catch {
                        // A dropped connection is explained better by what ssh printed.
                        if error as? SFTPError != .disconnected() { DispatchQueue.main.async { self.startError = error.localizedDescription } }
                        // ssh normally exits by itself; give it time to say why.
                        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { c.close(quietly: false) }
                    }
                }
            } catch { state = .ended(error.localizedDescription) }
        }
    }

    func disconnect() {
        closed = true
        question.map { $0.sheetParent?.endSheet($0, returnCode: .cancel) }
        transfers.forEach { $0.progress.cancel() }
        connection?.close()
    }

    private func ended(_ reason: String?) {
        connection = nil
        question.map { $0.sheetParent?.endSheet($0, returnCode: .cancel) }
        isLoading = false
        state = .ended(startError ?? reason ?? L("Connection cancelled", "已取消連線"))
        onIdle()
    }

    private func ask(_ q: SFTPConnection.Question) -> String? {
        let done = DispatchSemaphore(value: 0)
        var answer: String?
        DispatchQueue.main.async { [self] in
            if case .notice(let text) = q { state = .connecting(text); done.signal(); return }
            guard !closed, let window = NSApp.boltWindow else { done.signal(); return }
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

    func go(_ target: RemotePath) {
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
                case .success(let (real, list)): path = real; entries = list; error = nil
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

    func refresh() { go(path) }

    // MARK: Transfers

    func download(_ items: [RemoteEntry], to folder: URL) {
        guard !items.isEmpty else { return }
        run(title: Self.title(items.map(\.name)), isUpload: false) { try $0.download(items, to: folder) }
    }

    func upload(_ files: [URL]) {
        guard state == .ready, !files.isEmpty, let client = connection?.client else { return }
        let directory = path
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { Set(try client.list(directory).map(\.name)) }
            DispatchQueue.main.async { [self] in
                let existing: Set<String>
                switch result {
                case .success(let names): existing = names
                case .failure(let e): error = e.localizedDescription; return
                }
                let conflicts = files.map(SFTPTransfer.remoteName).filter(existing.contains)
                guard !conflicts.isEmpty else { startUpload(files, to: directory, replacing: []); return }
                guard let window = NSApp.boltWindow else { return }
                let alert = NSAlert()
                alert.messageText = L("The server already has \(Self.title(conflicts))", "遠端已有\(Self.title(conflicts))")
                alert.informativeText = L("\(host.shortName): \(directory.display)\nReplacing cannot be undone. Folders with the same name are merged, and files with the same name inside them are replaced.", "\(host.shortName):\(directory.display)\n取代後無法復原。同名的資料夾會合併,裡面的同名檔案會被取代。")
                for t in [L("Skip", "略過"), L("Replace", "取代"), L("Cancel", "取消")] { alert.addButton(withTitle: t) }
                alert.buttons[1].hasDestructiveAction = true
                alert.buttons[2].keyEquivalent = "\u{1b}"
                alert.beginSheetModal(for: window) { [self] response in
                    let names = Set(conflicts)
                    if response == .alertSecondButtonReturn { startUpload(files, to: directory, replacing: names) }
                    if response == .alertFirstButtonReturn { startUpload(files.filter { !names.contains(SFTPTransfer.remoteName($0)) }, to: directory, replacing: []) }
                }
            }
        }
    }

    func startUpload(_ files: [URL], to directory: RemotePath, replacing: Set<String>) {
        guard !files.isEmpty else { return }
        run(title: Self.title(files.map(\.lastPathComponent)), isUpload: true) { try $0.upload(files, to: directory, replacing: replacing); return [] }
    }

    private func run(title: String, isUpload: Bool, _ work: @escaping (SFTPTransfer) throws -> [URL]) {
        guard state == .ready, let client = connection?.client else { return }
        let t = Transfer(title: title, isUpload: isUpload)
        transfers.insert(t, at: 0)
        startTimer()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try work(SFTPTransfer(client: client, progress: t.progress)) }
            DispatchQueue.main.async { [self] in
                guard let i = transfers.firstIndex(where: { $0.id == t.id }) else { return }
                let s = t.progress.snapshot
                transfers[i].snapshot = s
                switch result {
                case .success(let urls):
                    transfers[i].created = urls
                    transfers[i].state = s.failures.isEmpty ? .done : .failed(s.failures.prefix(3).joined(separator: "\n") + (s.failures.count > 3 ? L("\n…\(s.failures.count) problems in total", "\n…共 \(s.failures.count) 個問題") : ""))
                case .failure(let e): transfers[i].state = e is CancellationError ? .cancelled : .failed(e.localizedDescription)
                }
                if isUpload { refresh() }
                if !isTransferring { timer?.invalidate(); timer = nil; onIdle() }
            }
        }
    }

    func clear(_ t: Transfer) { if t.state == .running { t.progress.cancel() } else { transfers.removeAll { $0.id == t.id } } }

    private func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self else { return }
            for i in self.transfers.indices where self.transfers[i].state == .running { self.transfers[i].snapshot = self.transfers[i].progress.snapshot }
        }
    }

    private static func title(_ names: [String]) -> String { names.count == 1 ? L("“\(names[0])”", "「\(names[0])」") : L("\(names.count) of these items", " \(names.count) 個項目") }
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
            if let launch = try? Launch.sftp(host) {
                if let browser = state.browsers[launch] {
                    FileList(browser: browser).id(ObjectIdentifier(browser))
                } else {
                    VStack(spacing: 14) {
                        Text(L("Browse the files on “\(host.shortName)”.\nThis opens a separate SFTP connection.", "瀏覽「\(host.shortName)」的檔案,\n會另外開一條 SFTP 連線。")).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button(L("Connect", "連線")) { state.openFiles() }.buttonStyle(.borderedProminent)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else { PanelEmpty(text: L("File transfer only works over\nSSH and gcloud connections.", "檔案傳輸只支援\nSSH 和 gcloud 連線。") + (host.kind == .aws ? L("\n\nFor AWS hosts, use SSH over SSM\nas described in the README.", "\n\nAWS 主機要改用 SSH over SSM,\n做法寫在 README。") : "") + "") }
        } else { PanelEmpty(text: L("Open an SSH or\ngcloud connection first.", "先開啟一個 SSH 或\ngcloud 連線。")) }
    }
}

private struct FileList: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var browser: FileBrowser
    @State private var selection = Set<RemotePath>()
    @State private var typedPath = ""
    @FocusState private var editingPath: Bool
    @State private var dropping = false
    @AppStorage("showHiddenFiles") private var showHidden = false

    private var visible: [RemoteEntry] { showHidden ? browser.entries : browser.entries.filter { !$0.name.hasPrefix(".") } }
    private var selected: [RemoteEntry] { visible.filter { selection.contains($0.path) } }

    var body: some View {
        switch browser.state {
        case .connecting(let notice):
            VStack(spacing: 12) {
                ProgressView()
                Text(notice ?? L("Connecting to “\(browser.host.shortName)”…", "正在連線到「\(browser.host.shortName)」…")).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button(L("Cancel", "取消")) { state.closeFiles(browser) }
            }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ended(let reason):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                Text(reason).multilineTextAlignment(.center).textSelection(.enabled)
                HStack { Button(L("Close", "關閉")) { state.closeFiles(browser) }; Button(L("Reconnect", "重新連線")) { browser.connect() } }
            }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            transfers
        case .ready:
            header
            Divider()
            list
            transfers
            Divider()
            footer
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            icon("chevron.up", L("Parent Folder", "上一層")) { browser.go(browser.path.parent) }.disabled(browser.path.isRoot)
            icon("house", L("Login Folder", "登入時的資料夾")) { browser.go(typed: "~") }
            TextField(L("Path", "路徑"), text: $typedPath).textFieldStyle(.roundedBorder).font(.callout)
                .foregroundStyle(editingPath ? AnyShapeStyle(.primary) : AnyShapeStyle(.clear)).focused($editingPath)
                .overlay {
                    // A text field cannot keep the end of a long path in view.
                    if !editingPath {
                        Text(typedPath).font(.callout).lineLimit(1).truncationMode(.head).padding(.horizontal, 7)
                            .frame(maxWidth: .infinity, alignment: .leading).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .help(browser.path.display)
                .onSubmit { editingPath = false; browser.go(typed: typedPath) }
            if browser.isLoading { ProgressView().controlSize(.small) } else { icon("arrow.clockwise", L("Refresh", "重新整理")) { browser.refresh() } }
            Menu {
                Toggle(L("Show Hidden Files", "顯示隱藏檔"), isOn: $showHidden)
                Divider()
                Button(L("Disconnect SFTP", "中斷 SFTP 連線")) { state.closeFiles(browser) }
            } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("More", "更多"))
        }
        .padding(8)
        .onAppear { typedPath = browser.path.display }
        .onChange(of: browser.path) { typedPath = browser.path.display; selection = [] }
    }

    private func icon(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }.buttonStyle(.borderless).help(label).accessibilityLabel(label)
    }

    private var list: some View {
        List(visible, selection: $selection) { e in
            HStack(spacing: 8) {
                Image(systemName: e.attributes.isDirectory ? "folder.fill" : e.attributes.isRegular ? "doc" : "questionmark.square.dashed")
                    .foregroundStyle(e.attributes.isDirectory ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)).frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(e.name).lineLimit(1).truncationMode(.middle)
                        if e.isLink { Image(systemName: "arrow.turn.up.right").font(.caption2).foregroundStyle(.secondary) }
                    }
                    Text(detail(e)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }.help(e.name)
        }
        .contextMenu(forSelectionType: RemotePath.self) { paths in
            let items = visible.filter { paths.contains($0.path) }
            if items.count == 1, items[0].attributes.isDirectory { Button(L("Open", "打開")) { browser.go(items[0].path) } }
            if !items.isEmpty {
                Button(L("Download", "下載")) { download(items) }
                Button(L("Download To…", "下載到…")) { chooseFolder { browser.download(items, to: $0) } }
                Divider()
                Button(L("Copy Path", "拷貝路徑")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(items.map(\.path.display).joined(separator: "\n"), forType: .string)
                }
            } else { Button(L("Upload…", "上傳…"), action: chooseUpload) }
        } primaryAction: { paths in
            let items = visible.filter { paths.contains($0.path) }
            if items.count == 1, items[0].attributes.isDirectory { browser.go(items[0].path) } else { download(items) }
        }
        .overlay {
            if visible.isEmpty, !browser.isLoading {
                Text(browser.entries.isEmpty ? L("Empty folder", "空資料夾") : L("Only hidden files", "只有隱藏檔")).foregroundStyle(.secondary).allowsHitTesting(false)
            }
            if dropping { RoundedRectangle(cornerRadius: 6).stroke(.tint, lineWidth: 2).padding(2).allowsHitTesting(false) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            browser.upload(files)
            return !files.isEmpty
        } isTargeted: { dropping = $0 }
    }

    private func detail(_ e: RemoteEntry) -> String {
        let date = e.attributes.modified?.formatted(date: .numeric, time: .shortened)
        let size = e.attributes.isDirectory ? nil : e.attributes.size.map { Int64(clamping: $0).formatted(.byteCount(style: .file)) }
        return [size, date].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private var transfers: some View {
        if let error = browser.error {
            Divider()
            HStack(alignment: .top) {
                Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                Spacer(minLength: 4)
                icon("xmark", L("Close", "關閉")) { browser.error = nil }
            }.padding(8)
        }
        if !browser.transfers.isEmpty {
            Divider()
            ScrollView {
                VStack(spacing: 10) { ForEach(browser.transfers) { TransferRow(transfer: $0, clear: browser.clear) } }.padding(8)
            }.frame(maxHeight: browser.transfers.count > 2 ? 190 : nil).fixedSize(horizontal: false, vertical: browser.transfers.count <= 2)
        }
    }

    private var footer: some View {
        HStack {
            Button(action: chooseUpload) { Label(L("Upload…", "上傳…"), systemImage: "square.and.arrow.up") }
            Spacer()
            Button { download(selected) } label: { Label(L("Download", "下載"), systemImage: "square.and.arrow.down") }
                .disabled(selected.isEmpty).help(L("Download the selected items to Downloads", "下載選取的項目到「下載項目」"))
        }.buttonStyle(.borderless).padding(10)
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

private struct TransferRow: View {
    let transfer: FileBrowser.Transfer
    let clear: (FileBrowser.Transfer) -> Void

    var body: some View {
        let s = transfer.snapshot
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: transfer.isUpload ? "arrow.up" : "arrow.down").foregroundStyle(.secondary)
                Text(transfer.title.trimmed).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if !transfer.created.isEmpty {
                    Button { NSWorkspace.shared.activateFileViewerSelecting(transfer.created) } label: { Image(systemName: "folder") }
                        .buttonStyle(.borderless).help(L("Show in Finder", "在 Finder 顯示")).accessibilityLabel(L("Show in Finder", "在 Finder 顯示"))
                }
                Button { clear(transfer) } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                    .help(transfer.state == .running ? L("Cancel", "取消") : L("Clear", "清除")).accessibilityLabel(transfer.state == .running ? L("Cancel", "取消") : L("Clear", "清除"))
            }
            switch transfer.state {
            case .running:
                // The listed size can be too small, for example for a growing log.
                ProgressView(value: s.totalBytes > 0 ? min(1, Double(s.bytes) / Double(s.totalBytes)) : 0)
                Text(amount(s)).foregroundStyle(.secondary)
            case .done: Text(L("Done · ", "完成 · ") + amount(s)).foregroundStyle(.secondary)
            case .cancelled: Text(L("Cancelled", "已取消")).foregroundStyle(.secondary)
            case .failed(let m):
                Text((s.files > 0 ? L("\(plural(s.files, "file")) done, the rest had problems:\n", "完成 \(s.files) 個檔案,其他有問題:\n") : "") + m).foregroundStyle(.orange).textSelection(.enabled)
            }
        }.font(.caption)
    }

    private func amount(_ s: TransferProgress.Snapshot) -> String {
        let done = Int64(clamping: s.bytes).formatted(.byteCount(style: .file)), total = Int64(clamping: s.totalBytes).formatted(.byteCount(style: .file))
        let files = s.totalFiles > 1 ? L("\(s.files) of \(s.totalFiles) files · ", "\(s.files) / \(s.totalFiles) 個檔案 · ") : ""
        return files + (transfer.state == .running ? "\(done) / \(total)" : done)
    }
}

private extension Host {
    /// Pasted commands have no name of their own and can be long.
    var shortName: String { displayName.count > 50 ? displayName.prefix(24) + "…" + displayName.suffix(24) : displayName }
}
