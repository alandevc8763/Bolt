import SwiftUI

/// A folder on this Mac, kept up to date while it is shown.
final class LocalBrowser: ObservableObject {
    @Published private(set) var folder = FileManager.default.homeDirectoryForCurrentUser
    @Published private(set) var rows: [FileRow] = []
    @Published var error: String?
    private var watcher: DispatchSourceFileSystemObject?
    private var loadID = 0
    private var pending = false

    func go(_ url: URL) {
        loadID += 1
        let id = loadID
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try LocalFolder.list(url) }
            DispatchQueue.main.async { [self] in
                guard id == loadID else { return }
                switch result {
                case .success(let list):
                    let moved = folder != url || watcher == nil
                    folder = url
                    if rows != list { rows = list }
                    if moved { error = nil; watch() }
                case .failure(let e): error = e.localizedDescription
                }
            }
        }
    }

    func refresh() { go(folder) }
    func stop() { watcher?.cancel(); watcher = nil }

    private func watch() {
        stop()
        let fd = Darwin.open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: .main)
        s.setEventHandler { [weak self] in
            // A download writes often; once in a while is enough.
            guard let self, !self.pending else { return }
            self.pending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.pending = false; if self.watcher != nil { self.refresh() } }
        }
        s.setCancelHandler { Darwin.close(fd) }
        s.resume()
        watcher = s
    }

    private func change(_ work: () throws -> Void) { do { try work(); error = nil } catch { self.error = error.localizedDescription }; refresh() }

    func rename(_ r: FileRow) {
        guard let window = NSApp.questionWindow else { return }
        askSheet(L("Rename “\(r.name)”", "重新命名「\(r.name)」"), info: folder.path, field: (false, r.name), ok: L("Rename", "重新命名"), on: window) { [self] in
            guard let name = $0?.trimmed, !name.isEmpty, name != r.name else { return }
            change { try LocalFolder.rename(r.url, to: name) }
        }
    }

    func newFolder() {
        guard let window = NSApp.questionWindow else { return }
        askSheet(L("New Folder", "新增資料夾"), info: folder.path, field: (false, ""), ok: L("Create", "建立"), on: window) { [self] in
            guard let name = $0?.trimmed, !name.isEmpty else { return }
            change { try LocalFolder.create(name, in: folder) }
        }
    }

    func trash(_ items: [FileRow]) { change { for r in items { try FileManager.default.trashItem(at: r.url, resultingItemURL: nil) } } }
}

extension FileRow {
    /// Of a file on this Mac.
    var url: URL { URL(fileURLWithPath: String(decoding: id, as: UTF8.self)) }
}

extension FileBrowser: Identifiable {}

/// What the two columns show.
final class DualFiles: ObservableObject {
    enum Side: Equatable {
        /// `setup` is an AWS host that still needs a login for files.
        case none, mac, host(Host, Launch), setup(Host)
        var launch: Launch? { if case .host(_, let l) = self { return l }; return nil }
        static func == (a: Side, b: Side) -> Bool {
            switch (a, b) { case (.none, .none), (.mac, .mac): return true; case (.host(_, let x), .host(_, let y)): return x == y; case (.setup(let x), .setup(let y)): return x.id == y.id; default: return false }
        }
    }
    static let dragType = NSPasteboard.PasteboardType("local.bolt.remote-file")

    @Published private(set) var sides: [Side] = [.mac, .none]
    @Published var ratio = 0.5
    let local = LocalBrowser()
    var launches: [Launch] { sides.compactMap(\.launch) }

    /// The same place cannot be on both sides; choosing it again swaps them.
    func set(_ side: Side, at i: Int) {
        guard sides[i] != side else { return }
        if sides[1 - i] == side { sides[1 - i] = sides[i] }
        sides[i] = side
    }
}

extension AppState {
    var showsDual: Bool { dualIsOpen && selectedTab == Self.dualTab }

    /// Shows the tab, with `host` or the host of the current terminal on the right.
    func openDualFiles(_ host: Host? = nil) {
        let terminal = showsDual ? nil : currentIndex.map { tabs[$0] }, wasOpen = dualIsOpen
        dualIsOpen = true
        if let side = (host ?? terminal?.focusedSession?.host).flatMap(fileSide) {
            if host == nil || host?.id == terminal?.focusedSession?.host.id { dualTerminalTab = terminal?.id }
            if let at = dual.sides.firstIndex(of: side) { if at != dualTerminalSide { dualTerminalChoice = at; attachDualTerminal() } } else { choose(side, at: 1) }
        }
        selectedTab = Self.dualTab
        for case .host(let h, let l) in dual.sides { openFiles(h, l) }
        dual.local.refresh()
        if !wasOpen { attachDualTerminal() }
        if terminal != nil { focusTerminal() }
    }

    /// Transfers go on; they are listed again when the tab is opened.
    func closeDualFiles() {
        let terminal = currentIndex.map { tabs[$0].id }
        dualIsOpen = false
        dual.local.stop()
        if selectedTab == Self.dualTab { selectedTab = terminal ?? tabs.last?.id }
        pruneBrowsers()
        focusTerminal()
    }

    func choose(_ side: DualFiles.Side, at i: Int) {
        dual.set(side, at: i)
        if case .host(let h, let l) = side { openFiles(h, l) }
        pruneBrowsers()
        if i == 1 { dualTerminalChoice = 1 }
        attachDualTerminal()
    }

    /// Sends rows of one column to the other one: into `folder`, or the folder shown there.
    @discardableResult
    func transfer(_ rows: [FileRow], from i: Int, into folder: FileRow? = nil) -> Bool {
        let from = dual.sides[i], to = dual.sides[1 - i]
        guard !rows.isEmpty else { return false }
        let target = to.launch.flatMap { browsers[$0] }, path = folder.map { RemotePath(bytes: Array($0.id)) }
        switch (from, to) {
        case (.mac, .host):
            guard let target, target.client != nil else { return false }
            target.upload(rows.map(\.url), to: path)
        case (.host(_, let launch), _):
            guard let source = browsers[launch], source.client != nil else { return false }
            let ids = Set(rows.map(\.id)), items = source.entries.filter { ids.contains(Data($0.path.bytes)) }
            guard !items.isEmpty else { return false }
            if to == .mac { source.download(items, to: folder?.url ?? dual.local.folder) }
            else if let target, target.client != nil { source.copy(items, to: target, in: path) } else { return false }
        default: return false
        }
        return true
    }
}

// MARK: Views

struct DualTabItem: View {
    @EnvironmentObject var state: AppState
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "rectangle.split.2x1").foregroundStyle(state.showsDual ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            Text(L("Files", "檔案"))
            Button { state.closeDualFiles() } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                .buttonStyle(IconButton(size: 17)).opacity(hovering || state.showsDual ? 1 : 0).help(L("Close Tab", "關閉分頁")).accessibilityLabel(L("Close Tab", "關閉分頁"))
        }
        .font(.callout).padding(.leading, 10).padding(.trailing, 5).frame(height: 26)
        .foregroundStyle(state.showsDual ? .primary : .secondary)
        .modifier(TabSurface(selected: state.showsDual, tint: nil))
        .onHover { hovering = $0 }
        .onTapGesture { state.openDualFiles() }
    }
}

struct DualFilesView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var dual: DualFiles

    var body: some View {
        GeometryReader { g in
            VStack(spacing: 0) {
                columns.frame(maxHeight: .infinity)
                if let host = state.dualTerminalHost { DualTerminal(dual: dual, host: host, total: g.size.height) }
            }
        }
    }

    private var columns: some View {
        VStack(spacing: 0) {
            SplitPane(vertical: true, ratio: dual.ratio) { dual.ratio = Workspace.ratio($0) }
                first: { FileColumn(dual: dual, index: 0) } second: { FileColumn(dual: dual, index: 1) }
            // Also of hosts that are no longer shown, while they are busy.
            ForEach(state.browsers.filter { dual.launches.contains($0.key) || $0.value.isTransferring }.map(\.value).sorted { $0.host.displayName < $1.host.displayName }, id: \.self.id) {
                BrowserActivity(browser: $0)
            }
        }
    }
}

private struct FileColumn: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var dual: DualFiles
    let index: Int
    @State private var choosing = false

    var body: some View {
        VStack(spacing: 0) {
            HStack { place; Spacer(minLength: 0) }.padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 6)
            if choosing { PlacePicker(current: dual.sides[index], cancel: { choosing = false }) { choosing = false; state.choose($0, at: index) } } else { files }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Opened for another host from elsewhere.
        .onChange(of: dual.sides[index]) { choosing = false }
    }

    @ViewBuilder private var files: some View {
            switch dual.sides[index] {
            case .none: PlacePicker(current: .none) { state.choose($0, at: index) }
            case .setup(let host): AWSFilesSetup(host: host).id(host.id)
            case .mac: LocalColumn(local: dual.local, index: index)
            case .host(let host, let launch):
                if let b = state.browsers[launch] { RemoteColumn(browser: b, index: index).id(ObjectIdentifier(b)) }
                else {
                    VStack(spacing: 12) {
                        Text(L("Not connected", "尚未連線")).foregroundStyle(.secondary)
                        Button(L("Connect", "連線")) { state.openFiles(host, launch) }.buttonStyle(PrimaryButton())
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
    }

    private var place: some View {
        Button { choosing.toggle() } label: {
            HStack(spacing: 7) {
                switch dual.sides[index] {
                case .none: Text(L("Choose a Host…", "選擇主機…"))
                case .mac: Image(systemName: "laptopcomputer"); Text(L("This Mac", "我的 Mac")).fontWeight(.medium)
                case .host(let h, _), .setup(let h): Image(systemName: h.kind.symbol).foregroundStyle(h.kind.color); Text(h.shortName).fontWeight(.medium).lineLimit(1)
                }
                Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
            }
        }.buttonStyle(QuietButton())
            .accessibilityLabel(index == 0 ? L("Left column", "左欄") : L("Right column", "右欄"))
    }
}

/// The row of buttons above a list.
private struct ColumnBar<More: View>: View {
    let path: String, isRoot: Bool, isLoading: Bool
    let up: () -> Void, home: () -> Void, go: (String) -> Void, refresh: () -> Void
    @ViewBuilder let more: More

    var body: some View {
        HStack(spacing: 2) {
            icon("chevron.up", L("Parent Folder", "上一層"), up).disabled(isRoot)
            icon("house", L("Home Folder", "個人資料夾"), home)
            PathField(path: path, go: go)
            if isLoading { ProgressView().controlSize(.small).frame(width: 26, height: 26) } else { icon("arrow.clockwise", L("Refresh", "重新整理"), refresh) }
            Menu { more } label: { Image(systemName: "ellipsis") }.menuStyle(.button).buttonStyle(IconButton(size: 26)).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("More", "更多"))
        }.padding(.horizontal, 10).padding(.bottom, 6)
    }

    private func icon(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }.buttonStyle(IconButton(size: 26)).help(label).accessibilityLabel(label)
    }
}

/// How much is selected, and the button that sends it to the other column.
private struct ColumnFooter: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var dual: DualFiles
    let index: Int, rows: [FileRow], selected: [FileRow]

    var body: some View {
        let to = dual.sides[1 - index]
        HStack {
            if index == 1 { button(to) ; Spacer(minLength: 8); count } else { count; Spacer(minLength: 8); button(to) }
        }.padding(10)
    }

    private var count: some View {
        let size = selected.compactMap(\.size).reduce(0, +)
        return Text(selected.isEmpty ? L("\(plural(rows.count, "item"))", "\(rows.count) 個項目") + (dual.sides[1 - index] == .mac || dual.sides[1 - index].launch != nil ? L(" · drag to the other side to transfer", " · 拖到另一欄就會傳輸") : "")
            : L("\(selected.count) of \(rows.count) selected", "已選 \(selected.count) / \(rows.count)") + (size > 0 ? " · " + Int64(clamping: size).formatted(.byteCount(style: .file)) : ""))
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }

    private func button(_ to: DualFiles.Side) -> some View {
        let title = dual.sides[index] == .mac ? L("Upload", "上傳") : to == .mac ? L("Download", "下載") : L("Copy", "複製")
        return Button { if !state.transfer(selected, from: index) { NSSound.beep() } } label: {
            HStack(spacing: 6) {
                if index == 1 { Image(systemName: "arrow.left") }
                Text(title)
                if index == 0 { Image(systemName: "arrow.right") }
            }
        }.buttonStyle(QuietButton()).disabled(selected.isEmpty || (to != .mac && to.launch == nil)).help(L("Send the selected items to the other column", "把選取的項目傳到另一欄"))
    }
}

private struct LocalColumn: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var local: LocalBrowser
    let index: Int
    @State private var selection = Set<Data>()
    @AppStorage("showHiddenFiles") private var showHidden = false

    var body: some View {
        let rows = showHidden ? local.rows : local.rows.filter { !$0.name.hasPrefix(".") }
        ColumnBar(path: (local.folder.path as NSString).abbreviatingWithTildeInPath, isRoot: local.folder.path == "/", isLoading: false,
                  up: { local.go(local.folder.deletingLastPathComponent()) }, home: { local.go(FileManager.default.homeDirectoryForCurrentUser) },
                  go: { local.go(LocalFolder.resolve($0, in: local.folder)) }, refresh: local.refresh) {
            Toggle(L("Show Hidden Files", "顯示隱藏檔"), isOn: $showHidden)
            Divider()
            Button(L("New Folder…", "新增資料夾…"), action: local.newFolder)
            Button(L("Show in Finder", "在 Finder 顯示")) { NSWorkspace.shared.open(local.folder) }
        }
        FileTable(rows: rows, selection: $selection, place: local.folder.path, open: { r in
            if r.isFolder { local.go(r.url) } else if !state.transfer([r], from: index) { NSSound.beep() }
        }, menu: menu, dragItem: { $0.url as NSURL }, accepts: { info in
            // Only from the other column: Finder is better at copying files on this Mac.
            info.draggingPasteboard.types?.contains(DualFiles.dragType) == true
        }, drop: { info, folder in state.drop(info, on: index, into: folder) })
            .overlay { if rows.isEmpty { Text(local.rows.isEmpty ? L("Empty folder", "空資料夾") : L("Only hidden files", "只有隱藏檔")).foregroundStyle(.secondary).allowsHitTesting(false) } }
            .onChange(of: local.folder) { selection = [] }
        if let error = local.error {
            HStack { Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled); Spacer(minLength: 0) }.padding(.horizontal, 10).padding(.top, 6)
        }
        ColumnFooter(dual: state.dual, index: index, rows: rows, selected: rows.filter { selection.contains($0.id) })
    }

    private func menu(_ items: [FileRow]) -> [MenuEntry] {
        guard !items.isEmpty else { return [MenuEntry(title: L("New Folder…", "新增資料夾…"), action: local.newFolder)] }
        var out: [MenuEntry] = []
        if items.count == 1, items[0].isFolder { out.append(MenuEntry(title: L("Open", "打開")) { local.go(items[0].url) }) }
        if state.dual.sides[1 - index].launch != nil { out.append(MenuEntry(title: L("Upload", "上傳")) { state.transfer(items, from: index) }) }
        out.append(MenuEntry(title: L("Show in Finder", "在 Finder 顯示")) { NSWorkspace.shared.activateFileViewerSelecting(items.map(\.url)) })
        if items.count == 1 { out.append(MenuEntry(title: L("Rename…", "重新命名…")) { local.rename(items[0]) }) }
        return out + [.separator, MenuEntry(title: L("Move to Trash", "移到垃圾桶")) { local.trash(items) }]
    }
}

private struct RemoteColumn: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var browser: FileBrowser
    let index: Int
    @State private var selection = Set<Data>()
    @State private var showsSCP = false
    @State private var permissions: PermissionRequest?
    @AppStorage("showHiddenFiles") private var showHidden = false
    private struct PermissionRequest: Identifiable { let id = UUID(), items: [RemoteEntry] }

    var body: some View {
        VStack(spacing: 0) {
            if browser.state == .ready { content } else { BrowserStatus(browser: browser, showsSCP: $showsSCP) }
        }
        .sheet(isPresented: $showsSCP) { SCPSheet(browser: browser) }
        .sheet(item: $permissions) { PermissionsSheet(browser: browser, items: $0.items) }
    }

    @ViewBuilder private var content: some View {
        let rows = browser.entries.filter { showHidden || !$0.name.hasPrefix(".") }.map(FileRow.init)
        ColumnBar(path: browser.path.display, isRoot: browser.path.isRoot, isLoading: browser.isLoading,
                  up: { browser.go(browser.path.parent) }, home: { browser.go(typed: "~") }, go: { browser.go(typed: $0) }, refresh: { browser.refresh() }) {
            Toggle(L("Show Hidden Files", "顯示隱藏檔"), isOn: $showHidden)
            Divider()
            Button(L("New Folder…", "新增資料夾…")) { browser.newFolder() }
            Button(L("Choose Editor…", "選擇編輯器…")) { FileBrowser.chooseEditor {} }
            Button(L("Transfer with SCP…", "用 SCP 傳輸…")) { showsSCP = true }
            Divider()
            Button(L("Disconnect SFTP", "中斷 SFTP 連線")) { state.closeFiles(browser) }
        }
        FileTable(rows: rows, selection: $selection, place: browser.path.display, open: { r in
            if r.isFolder { browser.go(RemotePath(bytes: Array(r.id))) } else if !state.transfer([r], from: index) { NSSound.beep() }
        }, menu: menu, dragItem: browser.dragItem, accepts: { info in
            let types = info.draggingPasteboard.types ?? []
            return types.contains(DualFiles.dragType) || types.contains(.fileURL)
        }, drop: { info, folder in state.drop(info, on: index, into: folder) })
            .overlay {
                if rows.isEmpty, !browser.isLoading { Text(browser.entries.isEmpty ? L("Empty folder", "空資料夾") : L("Only hidden files", "只有隱藏檔")).foregroundStyle(.secondary).allowsHitTesting(false) }
            }
            .onChange(of: browser.path) { selection = [] }
        ColumnFooter(dual: state.dual, index: index, rows: rows, selected: rows.filter { selection.contains($0.id) })
    }

    private func menu(_ rows: [FileRow]) -> [MenuEntry] {
        let ids = Set(rows.map(\.id)), items = browser.entries.filter { ids.contains(Data($0.path.bytes)) }
        guard let first = items.first else { return [MenuEntry(title: L("New Folder…", "新增資料夾…")) { browser.newFolder() }] }
        var out: [MenuEntry] = []
        if items.count == 1, first.attributes.isDirectory { out.append(MenuEntry(title: L("Open", "打開")) { browser.go(first.path) }) }
        switch state.dual.sides[1 - index] {
        case .none, .setup: break
        case .mac: out.append(MenuEntry(title: L("Download", "下載")) { state.transfer(rows, from: index) })
        case .host(let h, _): out.append(MenuEntry(title: L("Copy to “\(h.shortName)”", "複製到「\(h.shortName)」")) { state.transfer(rows, from: index) })
        }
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
}

extension AppState {
    /// Something was dropped on a column, from the other one or from Finder.
    func drop(_ info: NSDraggingInfo, on i: Int, into folder: FileRow?) -> Bool {
        let board = info.draggingPasteboard
        let remote = (board.pasteboardItems ?? []).compactMap { $0.data(forType: DualFiles.dragType) }
        if !remote.isEmpty { return transfer(remote.map { FileRow(id: $0, name: "") }, from: 1 - i, into: folder) }
        let files = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !files.isEmpty, let b = dual.sides[i].launch.flatMap({ browsers[$0] }), b.client != nil else { return false }
        b.upload(files, to: folder.map { RemotePath(bytes: Array($0.id)) })
        return true
    }
}
