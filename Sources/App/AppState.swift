import AppKit
import Network
import SwiftUI

/// Split layout of one tab. Leaves reference sessions by object.
indirect enum Pane: Identifiable {
    case leaf(Session)
    case split(id: UUID, vertical: Bool, first: Pane, second: Pane)

    var id: UUID {
        switch self {
        case .leaf(let s): return s.id
        case .split(let id, _, _, _): return id
        }
    }

    var sessions: [Session] {
        switch self {
        case .leaf(let s): return [s]
        case .split(_, _, let a, let b): return a.sessions + b.sessions
        }
    }

    func splitting(_ target: UUID, vertical: Bool, with new: Session) -> Pane {
        switch self {
        case .leaf(let s):
            return s.id == target ? .split(id: UUID(), vertical: vertical, first: self, second: .leaf(new)) : self
        case .split(let id, let v, let a, let b):
            return .split(id: id, vertical: v, first: a.splitting(target, vertical: vertical, with: new),
                          second: b.splitting(target, vertical: vertical, with: new))
        }
    }

    func removing(_ target: UUID) -> Pane? {
        switch self {
        case .leaf(let s): return s.id == target ? nil : self
        case .split(let id, let v, let a, let b):
            guard let a2 = a.removing(target) else { return b }
            guard let b2 = b.removing(target) else { return a }
            return .split(id: id, vertical: v, first: a2, second: b2)
        }
    }
}

struct Tab: Identifiable {
    let id = UUID()
    var root: Pane
    var focused: UUID
    var focusedSession: Session? { root.sessions.first { $0.id == focused } ?? root.sessions.first }
}

final class AppState: ObservableObject {
    static let shared = AppState()

    @Published private(set) var hosts: [Host] = []
    @Published private(set) var sshEntries: [SSHConfig.Entry] = []
    @Published private(set) var tabs: [Tab] = []
    @Published var selectedTab: UUID?
    @Published var showPalette = false
    @Published var showGCloudImport = false
    @Published var showAWSImport = false
    @Published var editing: Host?
    @Published var errorMessage: String?
    @Published private(set) var snippets: [Snippet] = []
    @Published private(set) var hostTree = GroupTree()
    @Published private(set) var snippetTree = GroupTree()
    /// What the vault shows. It is on screen whenever no tab is selected.
    @Published var section = VaultSection.hosts
    @Published var hostGroup = ""
    @Published var snippetGroup = ""
    @Published var groupEdit: GroupEdit?
    @Published var tagEdit: TagEdit?
    @Published private var aliasTags: [String: [String]] = [:]
    @Published private(set) var identities: [Identity] = [] { didSet { Identity.all = Dictionary(uniqueKeysWithValues: identities.map { ($0.id, $0) }) } }
    /// Names of the secrets in the keychain, never the secrets.
    @Published private(set) var secretNames = Set<String>()
    /// Changes when the vault should put the cursor in its search field.
    @Published var searchRequest = 0
    @Published private(set) var forwards: [Forward] = []
    /// Forwards that were started, by forward id. Failed ones stay so their error is visible.
    @Published private(set) var tunnels: [UUID: Session] = [:]
    @Published var showTools = false
    @Published var toolsTab = ToolsTab.snippets
    @Published var editingSnippet: Snippet?
    @Published var editingForward: Forward?
    @Published var shownTunnel: Session?
    @Published private(set) var scripts: [String] = []
    @Published var editingScript: EditingScript?
    /// SFTP connections by command line, so all terminals on one host share one.
    @Published private(set) var browsers: [Launch: FileBrowser] = [:]
    /// Off by default: output can contain secrets.
    @AppStorage("recordNewSessions") var recordNewSessions = false
    @AppStorage("fontSize") private(set) var fontSize = 13.0
    /// PostScript name; empty means the system's monospaced font.
    @AppStorage("fontName") private(set) var fontName = ""
    @AppStorage("theme") private(set) var themeID = "bolt"
    @AppStorage("highlighting") private var highlightingStored = true
    var highlighting: Bool { get { highlightingStored } set { highlightingStored = newValue; applyAppearance() } }
    @Published var highlightRules: [HighlightRule] = [] {
        didSet { if highlightRules != oldValue, loaded { store(highlightRules, in: highlightFile); applyAppearance() } }
    }
    /// Rules that were stopped because they made drawing slow.
    @Published private(set) var slowRules = Set<UUID>()
    private var loaded = false

    private let hostFile = JSONFile<Host>.standard("hosts.json")
    private let snippetFile = JSONFile<Snippet>.standard("snippets.json")
    private let hostGroupFile = JSONFile<VaultGroup>.standard("groups.json")
    private let snippetGroupFile = JSONFile<VaultGroup>.standard("snippet-groups.json")
    private let identityFile = JSONFile<Identity>.standard("identities.json")
    private let tagFile = JSONFile<AliasTags>.standard("ssh-tags.json")
    private let highlightFile = JSONFile<HighlightRule>.standard("highlights.json")
    private let forwardFile = JSONFile<Forward>.standard("forwards.json")
    /// Files that failed to load are never written, so their contents are not lost.
    private var unreadable = Set<URL>()

    init() {
        hosts = load(hostFile)
        snippets = load(snippetFile)
        hostTree = GroupTree(load(hostGroupFile))
        snippetTree = GroupTree(load(snippetGroupFile))
        adoptGroups()
        identities = load(identityFile)
        Identity.all = Dictionary(uniqueKeysWithValues: identities.map { ($0.id, $0) }) // didSet does not run in init
        secretNames = SecretStore.names()
        aliasTags = Dictionary(load(tagFile).map { ($0.alias, $0.tags) }) { a, _ in a }
        forwards = load(forwardFile)
        highlightRules = FileManager.default.fileExists(atPath: highlightFile.url.path) ? load(highlightFile) : HighlightRule.defaults
        loaded = true
        applyAppearance()
        reloadSSHConfig()
        reloadScripts()
        watchConnectivity()
    }

    private let network = NWPathMonitor()

    private func watchConnectivity() {
        var wasOnline = true
        network.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            if online && !wasOnline { self?.retryForwards() }
            wasOnline = online
        }
        network.start(queue: .main)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            // Give the network a moment to come up.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.retryForwards() }
        }
    }

    private func retryForwards() { tunnels.values.forEach { $0.retryNow() } }

    // MARK: Scripts

    private let scriptFolder = ScriptFolder.standard

    func reloadScripts() {
        let names = scriptFolder.names()
        if names != scripts { scripts = names }
    }

    private func attempt(_ work: () throws -> Void) { do { try work() } catch { errorMessage = error.localizedDescription } }

    func runScript(_ name: String) {
        guard let s = currentSession else { return }
        guard s.isLive else { errorMessage = L("This connection has ended. Reconnect first.", "這個連線已經結束,請先重新連線。"); return }
        attempt { try s.runScript(name) }
        focusTerminal()
    }

    func editScript(_ name: String) {
        attempt { editingScript = EditingScript(original: name, name: (name as NSString).deletingPathExtension,
                                              language: ScriptLanguage(name: name), text: try scriptFolder.read(name)) }
    }

    func openScriptFile(_ name: String) { attempt { NSWorkspace.shared.open(try scriptFolder.file(name)) } }

    func save(_ s: EditingScript) throws {
        let name = s.fileName
        try scriptFolder.save(name, s.text, replacing: s.original)
        // Hosts refer to login scripts by name.
        if let old = s.original, old != name, hosts.contains(where: { $0.loginScript == old }) {
            for i in hosts.indices where hosts[i].loginScript == old { hosts[i].loginScript = name }
            save()
        }
        reloadScripts()
    }

    func newScript() { editingScript = EditingScript(original: nil, name: "", language: .python, text: ScriptLanguage.python.template) }

    func trashScript(_ name: String) { attempt { try scriptFolder.trash(name) }; reloadScripts() }

    // MARK: Recording

    func openLogFolder() {
        let current = currentSession?.recorder?.url
        if let current { NSWorkspace.shared.activateFileViewerSelecting([current]); return }
        try? FileManager.default.createDirectory(at: Recorder.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        NSWorkspace.shared.open(Recorder.directory)
    }

    private func load<T>(_ file: JSONFile<T>) -> [T] {
        do { return try file.load() } catch {
            unreadable.insert(file.url)
            errorMessage = L("Could not read a settings file. To avoid overwriting it, changes to it will not be saved this time.\n\(file.url.path)\n\(error.localizedDescription)", "無法讀取設定檔,為避免覆蓋,這次對它的變更不會存檔。\n\(file.url.path)\n\(error.localizedDescription)")
            return []
        }
    }

    private func store<T>(_ items: [T], in file: JSONFile<T>) {
        guard !unreadable.contains(file.url) else { return }
        do { try file.save(items) } catch { errorMessage = L("Could not save: \(error.localizedDescription)", "存檔失敗:\(error.localizedDescription)") }
    }

    // MARK: Snippets

    func upsert(_ s: Snippet) {
        if let i = snippets.firstIndex(where: { $0.id == s.id }) { snippets[i] = s } else { snippets.append(s) }
        saveSnippets()
    }

    func delete(_ s: Snippet) {
        snippets.removeAll { $0.id == s.id }
        saveSnippets()
    }

    private func saveSnippets() { adoptGroups(); store(snippets, in: snippetFile) }

    func send(_ snippet: Snippet, run: Bool, allPanes: Bool = false) {
        guard let i = currentIndex, let current = currentSession else { return }
        let targets = allPanes ? tabs[i].root.sessions.filter(\.isLive) : [current]
        let sent = targets.map { $0.type(snippet, run: run) }
        if sent.contains(false) {
            errorMessage = current.isLive
                ? L("This snippet has several lines, and the current program does not support safe pasting, so inserting it would run it. Use Run instead.", "這個片段有多行,而目前的程式不支援安全貼上,只插入會變成直接執行。請改用「執行」。")
                : L("This connection has ended. Reconnect first.", "這個連線已經結束,請先重新連線。")
        }
        focusTerminal()
    }

    // MARK: Files

    func openFiles() {
        guard let host = currentSession?.host, let launch = try? Launch.sftp(host), browsers[launch] == nil else { return }
        browsers[launch] = FileBrowser(host: host, launch: launch) { [weak self] in self?.pruneBrowsers() }
    }

    func closeFiles(_ b: FileBrowser) {
        guard !b.isTransferring else {
            let alert = NSAlert()
            alert.messageText = L("Files are still being transferred", "還有檔案正在傳輸")
            alert.informativeText = L("Disconnecting cancels the transfers.", "中斷連線會取消傳輸。")
            alert.addButton(withTitle: L("Disconnect", "中斷"))
            alert.addButton(withTitle: L("Cancel", "取消")).keyEquivalent = "\u{1b}"
            if alert.runModal() == .alertFirstButtonReturn { drop(b) }
            return
        }
        drop(b)
    }

    private func drop(_ b: FileBrowser) {
        b.disconnect()
        browsers = browsers.filter { $0.value !== b }
    }

    /// Ends connections whose terminals are all closed, once their transfers are done.
    private func pruneBrowsers() {
        guard !browsers.isEmpty else { return }
        let used = Set(tabs.flatMap(\.root.sessions).compactMap { try? Launch.sftp($0.host) })
        for (launch, b) in browsers where !used.contains(launch) && !b.isTransferring { drop(b) }
    }

    // MARK: Forwards

    func toggleTools(_ tab: ToolsTab) {
        if showsVault, let s = VaultSection(rawValue: tab.rawValue) { section = s; return }
        if showTools && toolsTab == tab { showTools = false } else { toolsTab = tab; showTools = true }
    }

    var forwardableHosts: [(ref: HostRef, name: String)] {
        groups.flatMap(\.hosts).filter { $0.kind.canForward }.map { (.saved($0.id), $0.displayName) }
            + sshEntries.map { (.sshConfig($0.alias), $0.alias + "(SSH config)") }
    }

    func host(for forward: Forward) -> Host? {
        switch forward.host {
        case .saved(let id): return hosts.first { $0.id == id }
        case .sshConfig(let alias): return sshEntries.first { $0.alias == alias }.map(host(for:))
        case nil: return nil
        }
    }

    func upsert(_ f: Forward) {
        let wasLive = tunnels[f.id]?.isLive == true
        let changed = forwards.first { $0.id == f.id } != f
        if let i = forwards.firstIndex(where: { $0.id == f.id }) { forwards[i] = f } else { forwards.append(f) }
        store(forwards, in: forwardFile)
        if changed { stop(f); if wasLive { start(f) } }
    }

    func delete(_ f: Forward) {
        stop(f)
        forwards.removeAll { $0.id == f.id }
        store(forwards, in: forwardFile)
    }

    func start(_ f: Forward) {
        guard tunnels[f.id]?.isLive != true else { return }
        guard let host = host(for: f) else { errorMessage = L("The host this forward uses no longer exists. Edit the forward and choose another.", "找不到這個轉發使用的主機,請編輯後重新選擇。"); return }
        tunnels[f.id] = Session(host: host, forward: f)
    }

    func stop(_ f: Forward) { tunnels.removeValue(forKey: f.id)?.close() }

    // MARK: Hosts

    func reloadSSHConfig() { sshEntries = SSHConfig.load() }

    var groups: [(name: String, hosts: [Host])] {
        Dictionary(grouping: hosts, by: \.group)
            .map { ($0.key, $0.value.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }) }
            .sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
    }

    func host(for entry: SSHConfig.Entry) -> Host {
        var h = Host(name: entry.alias, kind: .ssh)
        h.address = entry.alias
        h.group = hostTree.group(of: entry.alias)
        h.tags = aliasTags[entry.alias] ?? []
        return h
    }

    func upsert(_ host: Host) {
        if let i = hosts.firstIndex(where: { $0.id == host.id }) { hosts[i] = host } else { hosts.append(host) }
        save()
    }

    /// Adds discovered VMs, skipping ones already saved.
    func add(_ new: [Host]) {
        func key(_ h: Host) -> [String] { [h.kind.rawValue, h.project, h.zone, h.profile, h.region, h.address] }
        let known = Set(hosts.map(key))
        hosts += new.filter { !known.contains(key($0)) }
        save()
    }

    func delete(_ host: Host) {
        hosts.removeAll { $0.id == host.id }
        save()
    }

    private func save() { adoptGroups(); store(hosts, in: hostFile) }

    // MARK: Identities and secrets

    /// `password`: nil leaves it alone, .some(nil) removes it.
    func upsert(_ identity: Identity, password: String??) throws {
        var i = identity
        if let password {
            if let password { try SecretStore.set(password, for: i.secretName) } else { try SecretStore.remove(i.secretName) }
            i.hasPassword = password != nil
        }
        if let at = identities.firstIndex(where: { $0.id == i.id }) { identities[at] = i } else { identities.append(i) }
        store(identities, in: identityFile)
        secretNames = SecretStore.names()
    }

    func delete(_ i: Identity) {
        attempt { try SecretStore.remove(i.secretName) }
        identities.removeAll { $0.id == i.id }
        store(identities, in: identityFile)
        secretNames = SecretStore.names()
        guard hosts.contains(where: { $0.identity == i.id }) else { return }
        for at in hosts.indices where hosts[at].identity == i.id { hosts[at].identity = nil }
        save()
    }

    func setSecret(_ secret: String?, for name: String) {
        attempt { if let secret { try SecretStore.set(secret, for: name) } else { try SecretStore.remove(name) } }
        secretNames = SecretStore.names()
    }

    // MARK: Tags

    var allTags: [String] {
        Tags.cleaned(hosts.flatMap(\.tags) + sshEntries.flatMap { aliasTags[$0.alias] ?? [] })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func setTag(_ tag: String, _ on: Bool, on items: Set<String>) {
        // Reuse the spelling that exists, so "Prod" does not appear next to "prod".
        let tag = allTags.first { $0.caseInsensitiveCompare(tag) == .orderedSame } ?? tag
        changeTags { id, tags in items.contains(id) ? Tags.set(tag, on, in: tags) : tags }
    }

    /// Renames a tag on every host, or removes it.
    func replaceTag(_ old: String, with new: String?) {
        changeTags { _, tags in
            guard Tags.has(tags, old) else { return tags }
            return Tags.cleaned(tags.compactMap { $0.caseInsensitiveCompare(old) == .orderedSame ? new : $0 })
        }
    }

    private func changeTags(_ change: (String, [String]) -> [String]) {
        var h = hosts, a = aliasTags
        for i in h.indices { h[i].tags = change("h:" + h[i].id.uuidString, h[i].tags) }
        for alias in Set(a.keys).union(sshEntries.map(\.alias)) {
            let tags = change("s:" + alias, a[alias] ?? [])
            a[alias] = tags.isEmpty ? nil : tags
        }
        if h != hosts { hosts = h; save() }
        if a != aliasTags {
            aliasTags = a
            store(a.map { AliasTags(alias: $0.key, tags: $0.value) }.sorted { $0.alias < $1.alias }, in: tagFile)
        }
    }

    // MARK: Groups

    /// Hosts and snippets name their group as text, so make sure each named group exists.
    private func adoptGroups() {
        for i in hosts.indices { hosts[i].group = GroupTree.normalized(hosts[i].group) }
        for i in snippets.indices { snippets[i].group = GroupTree.normalized(snippets[i].group) }
        var h = hostTree, s = snippetTree
        hosts.forEach { h.insert($0.group) }
        snippets.forEach { s.insert($0.group) }
        update(h, s)
    }

    private func update(_ h: GroupTree? = nil, _ s: GroupTree? = nil) {
        if let h, h != hostTree { hostTree = h; if loaded { store(h.groups, in: hostGroupFile) } }
        if let s, s != snippetTree { snippetTree = s; if loaded { store(s.groups, in: snippetGroupFile) } }
        // The open group may have been renamed or removed.
        if !hostTree.has(hostGroup) { hostGroup = "" }
        if !snippetTree.has(snippetGroup) { snippetGroup = "" }
    }

    func create(_ name: String, in parent: String, scope: GroupScope) throws -> String {
        var t = tree(scope)
        let path = try t.create(name, in: parent)
        if scope == .hosts { update(t) } else { update(nil, t) }
        return path
    }

    func relocate(_ old: String, to new: String, scope: GroupScope) throws {
        try rewrite(from: old, to: new, scope: scope) { try $0.move(old, to: new) }
    }

    /// Removes the group only; its contents move up.
    func dissolve(_ path: String, scope: GroupScope) {
        try? rewrite(from: path, to: GroupTree.parent(path), scope: scope) { $0.dissolve(path) }
    }

    private func rewrite(from old: String, to new: String, scope: GroupScope, _ change: (inout GroupTree) throws -> Void) throws {
        var t = tree(scope)
        try change(&t)
        // Items first: until then they would bring the old group back.
        switch scope {
        case .hosts:
            for i in hosts.indices { hosts[i].group = GroupTree.remap(hosts[i].group, from: old, to: new) }
            hostGroup = GroupTree.remap(hostGroup, from: old, to: new)
            hostTree = t
            store(t.groups, in: hostGroupFile)
            save()
        case .snippets:
            for i in snippets.indices { snippets[i].group = GroupTree.remap(snippets[i].group, from: old, to: new) }
            snippetGroup = GroupTree.remap(snippetGroup, from: old, to: new)
            snippetTree = t
            store(t.groups, in: snippetGroupFile)
            saveSnippets()
        }
    }

    /// Puts hosts, ssh config aliases or snippets into a group. Other ids are ignored.
    func place(_ items: Set<String>, in group: String, scope: GroupScope) {
        switch scope {
        case .hosts:
            var t = hostTree
            items.filter { $0.hasPrefix("s:") }.sorted().forEach { t.assign(String($0.dropFirst(2)), to: group) }
            update(t)
            guard hosts.contains(where: { items.contains("h:" + $0.id.uuidString) }) else { return }
            for i in hosts.indices where items.contains("h:" + hosts[i].id.uuidString) { hosts[i].group = group }
            save()
        case .snippets:
            guard snippets.contains(where: { items.contains("n:" + $0.id.uuidString) }) else { return }
            for i in snippets.indices where items.contains("n:" + snippets[i].id.uuidString) { snippets[i].group = group }
            saveSnippets()
        }
    }

    // MARK: Tabs and panes

    var currentIndex: Int? { tabs.firstIndex { $0.id == selectedTab } }
    var currentSession: Session? { currentIndex.flatMap { tabs[$0].focusedSession } }
    var liveCount: Int { allSessions.filter(\.isLive).count + browsers.values.filter(\.isTransferring).count }
    private var allSessions: [Session] { tabs.flatMap(\.root.sessions) + tunnels.values }

    private func makeSession(_ host: Host) -> Session {
        let s = Session(host: host)
        s.onRecordingError = { [weak self] in self?.errorMessage = L("Could not write the session log, so recording has stopped: \($0.localizedDescription)", "無法寫入連線紀錄,已停止記錄:\($0.localizedDescription)") }
        if recordNewSessions { s.setRecording(true) }
        s.view.onFocus = { [weak self, weak s] in
            guard let self, let s, let i = self.tabs.firstIndex(where: { $0.root.sessions.contains { $0 === s } }),
                  self.tabs[i].focused != s.id else { return }
            self.tabs[i].focused = s.id
        }
        return s
    }

    func open(_ host: Host) {
        let s = makeSession(host)
        let tab = Tab(root: .leaf(s), focused: s.id)
        tabs.append(tab)
        selectedTab = tab.id
        focusTerminal()
    }

    func openLocal() { open(Host(name: L("Local", "本機"), kind: .local)) }

    func split(vertical: Bool) {
        guard let i = currentIndex, let current = tabs[i].focusedSession else { return }
        let s = makeSession(current.host)
        tabs[i].root = tabs[i].root.splitting(current.id, vertical: vertical, with: s)
        tabs[i].focused = s.id
        focusTerminal()
    }

    func closePane(key: NSWindow? = NSApp.keyWindow) {
        // ⌘W with a sheet open must not close the terminal behind it.
        if shownTunnel != nil { shownTunnel = nil; return }
        guard key?.sheetParent == nil else { return }
        if let key, let main = NSApp.boltWindow, key !== main { key.performClose(nil); return } // Settings
        guard let s = currentSession else {
            // In the vault, ⌘W must not take the open connections down with the window.
            if tabs.isEmpty { key?.performClose(nil) } else { NSSound.beep() }
            return
        }
        close(s)
    }

    func close(_ session: Session) {
        guard let i = tabs.firstIndex(where: { $0.root.sessions.contains { $0 === session } }) else { return }
        session.close()
        if let rest = tabs[i].root.removing(session.id) {
            tabs[i].root = rest
            if tabs[i].focused == session.id { tabs[i].focused = rest.sessions[0].id }
        } else {
            removeTab(at: i)
        }
        pruneBrowsers()
        focusTerminal()
    }

    func closeTab(_ id: UUID) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[i].root.sessions.forEach { $0.close() }
        removeTab(at: i)
        pruneBrowsers()
        focusTerminal()
    }

    func closeAll() { allSessions.forEach { $0.close() }; browsers.values.forEach { $0.disconnect() } }

    private func removeTab(at i: Int) {
        let wasSelected = tabs[i].id == selectedTab
        tabs.remove(at: i)
        if wasSelected { selectedTab = tabs.isEmpty ? nil : tabs[min(i, tabs.count - 1)].id }
    }

    func selectTab(_ index: Int) {
        guard tabs.indices.contains(index) else { return }
        selectedTab = tabs[index].id
        focusTerminal()
    }

    func cycleTab(_ delta: Int) {
        guard let i = currentIndex else { selectTab(delta > 0 ? 0 : tabs.count - 1); return }
        selectTab((i + delta + tabs.count) % tabs.count)
    }

    func cyclePane() {
        guard let i = currentIndex else { return }
        let all = tabs[i].root.sessions
        guard all.count > 1, let at = all.firstIndex(where: { $0.id == tabs[i].focused }) else { return }
        tabs[i].focused = all[(at + 1) % all.count].id
        focusTerminal()
    }

    func focusTerminal() {
        // After SwiftUI has put the view into the window.
        DispatchQueue.main.async {
            DispatchQueue.main.async {
                guard !self.showPalette, let v = self.currentSession?.view, let w = v.window else { return }
                w.makeFirstResponder(v)
            }
        }
    }

    // MARK: Appearance

    func changeFont(_ delta: CGFloat?) { setFont(size: delta.map { fontSize + $0 } ?? 13) }

    func setFont(name: String? = nil, size: CGFloat? = nil) {
        if let name { fontName = name }
        if let size { fontSize = min(32, max(8, size)) }
        applyAppearance()
    }

    func setTheme(_ id: String) { themeID = id; applyAppearance() }

    private func applyAppearance() {
        Theme.current = .named(themeID)
        Theme.font = Theme.font(name: fontName, size: fontSize)
        let h = Highlighter(highlighting ? highlightRules : [])
        // Found while drawing, so report it afterwards.
        h.onTooSlow = { [weak self, weak h] in DispatchQueue.main.async { if let h { self?.slowRules = h.tooSlow } } }
        slowRules = []
        Theme.setHighlighter(h)
        allSessions.forEach { Theme.apply(to: $0.view) }
    }
}
