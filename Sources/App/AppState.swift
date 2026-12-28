import AppKit
import Network
import SwiftUI

/// Split layout of one tab. Leaves reference sessions by object.
indirect enum Pane: Identifiable {
    case leaf(Session)
    case split(id: UUID, vertical: Bool, ratio: Double, first: Pane, second: Pane)

    var id: UUID {
        switch self {
        case .leaf(let s): return s.id
        case .split(let id, _, _, _, _): return id
        }
    }

    var sessions: [Session] {
        switch self {
        case .leaf(let s): return [s]
        case .split(_, _, _, let a, let b): return a.sessions + b.sessions
        }
    }

    func splitting(_ target: UUID, vertical: Bool, with new: Session) -> Pane {
        switch self {
        case .leaf(let s):
            return s.id == target ? .split(id: UUID(), vertical: vertical, ratio: 0.5, first: self, second: .leaf(new)) : self
        case .split(let id, let v, let r, let a, let b):
            return .split(id: id, vertical: v, ratio: r, first: a.splitting(target, vertical: vertical, with: new),
                          second: b.splitting(target, vertical: vertical, with: new))
        }
    }

    func removing(_ target: UUID) -> Pane? {
        switch self {
        case .leaf(let s): return s.id == target ? nil : self
        case .split(let id, let v, let r, let a, let b):
            guard let a2 = a.removing(target) else { return b }
            guard let b2 = b.removing(target) else { return a }
            return .split(id: id, vertical: v, ratio: r, first: a2, second: b2)
        }
    }

    func resizing(_ target: UUID, to ratio: Double) -> Pane {
        guard case .split(let id, let v, let r, let a, let b) = self else { return self }
        return .split(id: id, vertical: v, ratio: id == target ? Workspace.ratio(ratio) : r, first: a.resizing(target, to: ratio), second: b.resizing(target, to: ratio))
    }
}

struct Tab: Identifiable {
    let id = UUID()
    var root: Pane
    var focused: UUID
    /// Typing goes to every pane.
    var syncInput = false
    var focusedSession: Session? { root.sessions.first { $0.id == focused } ?? root.sessions.first }
}

final class AppState: ObservableObject {
    static let shared = AppState()

    @Published private(set) var hosts: [Host] = [] { didSet { refreshTints() } }
    @Published private(set) var workspaces: [Workspace] = []
    @Published var workspaceEdit: WorkspaceEdit?
    /// Files on their way to another host; the sheet that asks where to.
    @Published var copyRequest: CopyRequest?
    @Published private(set) var sshEntries: [SSHConfig.Entry] = []
    @Published private(set) var tabs: [Tab] = []
    @Published var selectedTab: UUID?
    @Published var showPalette = false
    @Published var showGCloudImport = false
    @Published var showAWSImport = false
    @Published var editing: Host?
    @Published var errorMessage: String?
    @Published private(set) var snippets: [Snippet] = []
    @Published private(set) var hostTree = GroupTree() { didSet { refreshTints() } }
    @Published private(set) var snippetTree = GroupTree()
    /// What the vault shows. It is on screen whenever no tab is selected.
    @Published var section = VaultSection.hosts
    @Published var hostGroup = ""
    @Published var snippetGroup = ""
    @Published var groupEdit: GroupEdit?
    @Published var tagEdit: TagEdit?
    @Published private var aliases: [String: AliasTags] = [:] { didSet { refreshTints() } }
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
    /// Logins for files on AWS hosts that are not saved, until Bolt quits.
    @Published var awsLogins: [String: Host] = [:]
    /// The tab with two columns of files. What it shows is kept while it is closed.
    let dual = DualFiles()
    @Published var dualIsOpen = false
    static let dualTab = UUID()
    /// The terminal below the columns: whether it is unfolded, its tab, its column, and whether to open one by itself.
    @AppStorage("dualTerminal") var dualTerminalShown = true
    @Published var dualTerminalTab: UUID?
    @Published var dualTerminalChoice = 1
    @Published var dualTerminalWanted = false
    @Published private(set) var customThemes: [TerminalTheme] = [] { didSet { TerminalTheme.custom = customThemes } }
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
    private let workspaceFile = JSONFile<Workspace>.standard("workspaces.json")
    private let tagFile = JSONFile<AliasTags>.standard("ssh-tags.json")
    private let highlightFile = JSONFile<HighlightRule>.standard("highlights.json")
    private let themeFile = JSONFile<TerminalTheme>.standard("themes.json")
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
        aliases = Dictionary(load(tagFile).map { ($0.alias, $0) }) { a, _ in a }
        workspaces = load(workspaceFile)
        forwards = load(forwardFile)
        highlightRules = FileManager.default.fileExists(atPath: highlightFile.url.path) ? load(highlightFile) : HighlightRule.defaults
        customThemes = load(themeFile)
        TerminalTheme.custom = customThemes // didSet does not run in init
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
            if online && !wasOnline { self?.retryDropped() }
            wasOnline = online
        }
        network.start(queue: .main)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            // Give the network a moment to come up.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.retryDropped() }
        }
    }

    private func retryDropped() { (allSessions + tunnels.values).forEach { $0.retryNow() } }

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
        let targets = allPanes || tabs[i].syncInput ? tabs[i].root.sessions.filter(\.isLive) : [current]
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
        guard let (host, launch) = currentSession.flatMap({ fileTarget($0.host) }) else { return }
        openFiles(host, launch)
    }

    func openFiles(_ host: Host, _ launch: Launch) {
        guard browsers[launch] == nil else { return }
        browsers[launch] = FileBrowser(host: host, launch: launch) { [weak self] in self?.pruneBrowsers() }
    }

    func closeFiles(_ b: FileBrowser) {
        guard !b.isTransferring, b.edits.isEmpty else {
            let alert = NSAlert()
            alert.messageText = b.isTransferring ? L("Files are still being transferred", "還有檔案正在傳輸") : L("Files are still open for editing", "還有檔案正在編輯")
            alert.informativeText = b.isTransferring ? L("Disconnecting cancels the transfers.", "中斷連線會取消傳輸。")
                : L("After disconnecting, changes you save in the editor are no longer uploaded.", "中斷連線後,在編輯器存檔不會再上傳。")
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
    func pruneBrowsers() {
        guard !browsers.isEmpty, copyRequest == nil else { return }
        let used = Set(tabs.flatMap(\.root.sessions).compactMap { fileTarget($0.host)?.launch } + (dualIsOpen ? dual.launches : []))
        for (launch, b) in browsers where !used.contains(launch) && !b.isTransferring && b.edits.isEmpty && !browsers.values.contains(where: { $0.canResume(to: b) }) { drop(b) }
    }

    // MARK: Forwards

    /// Opens the files of the current terminal beside it, and connects right away.
    func toggleFiles() {
        toggleTools(.files)
        if !showsDual, currentIndex != nil, showTools { openFiles() }
    }

    func toggleTools(_ tab: ToolsTab) {
        if showsDual, tab == .files { return }
        if showsVault || showsDual, let s = VaultSection(rawValue: tab.rawValue) { showVault(s); return }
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
        h.tags = aliases[entry.alias]?.tags ?? []
        h.color = aliases[entry.alias]?.color
        return h
    }

    /// Hosts made from an alias get a new id each time, so they are recognized by content.
    func sshEntry(for h: Host) -> SSHConfig.Entry? {
        guard h.kind == .ssh, h.name == h.address, h.user.isEmpty, h.port.isEmpty, h.sshArgs.isEmpty, h.identity == nil else { return nil }
        return sshEntries.first { $0.alias == h.address }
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
        Tags.cleaned(hosts.flatMap(\.tags) + sshEntries.flatMap { aliases[$0.alias]?.tags ?? [] })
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
        var h = hosts, a = aliases
        for i in h.indices { h[i].tags = change("h:" + h[i].id.uuidString, h[i].tags) }
        for alias in Set(a.keys).union(sshEntries.map(\.alias)) {
            a[alias, default: AliasTags(alias: alias)].tags = change("s:" + alias, a[alias]?.tags ?? [])
        }
        if h != hosts { hosts = h; save() }
        update(aliases: a)
    }

    private func update(aliases new: [String: AliasTags]) {
        let a = new.filter { !$0.value.tags.isEmpty || $0.value.color != nil }
        guard a != aliases else { return }
        aliases = a
        store(a.values.sorted { $0.alias < $1.alias }, in: tagFile)
    }

    // MARK: Colors

    /// Its own, or that of the nearest group.
    func color(of host: Host) -> HostColor? {
        let h = current(host)
        return h.color ?? hostTree.color(of: h.group)
    }

    /// Items are hosts, aliases and groups. nil removes the color.
    func setColor(_ color: HostColor?, on items: Set<String>) {
        var h = hosts, a = aliases, t = hostTree
        for i in h.indices where items.contains("h:" + h[i].id.uuidString) { h[i].color = color }
        for i in items {
            if i.hasPrefix("s:") { let alias = String(i.dropFirst(2)); a[alias, default: AliasTags(alias: alias)].color = color }
            if i.hasPrefix("g:") { t.setColor(color, of: String(i.dropFirst(2))) }
        }
        if h != hosts { hosts = h; save() }
        update(aliases: a)
        update(t)
    }

    private func refreshTints() { for s in tabs.flatMap(\.root.sessions) { let c = color(of: s.host); if s.tint != c { s.tint = c } } }

    // MARK: Workspaces

    func upsert(_ w: Workspace) {
        if let i = workspaces.firstIndex(where: { $0.id == w.id }) { workspaces[i] = w } else { workspaces.append(w) }
        workspaces.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        store(workspaces, in: workspaceFile)
    }

    func delete(_ w: Workspace) {
        workspaces.removeAll { $0.id == w.id }
        store(workspaces, in: workspaceFile)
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

    /// The tab whose terminal is on screen, also below the two columns of files.
    var currentIndex: Int? { showsDual ? (dualTerminalShown ? dualTerminalIndex : nil) : tabs.firstIndex { $0.id == selectedTab } }
    var currentSession: Session? { currentIndex.flatMap { tabs[$0].focusedSession } }
    var liveCount: Int { allSessions.filter(\.isLive).count + browsers.values.filter { $0.isTransferring || !$0.edits.isEmpty }.count }
    private var allSessions: [Session] { tabs.flatMap(\.root.sessions) + tunnels.values }

    func makeSession(_ host: Host) -> Session {
        let s = Session(host: host)
        s.tint = color(of: host)
        s.view.onTyped = { [weak self, weak s] data in
            guard let self, let s, let tab = self.tabs.first(where: { $0.syncInput && $0.root.sessions.contains { $0 === s } }) else { return }
            for other in tab.root.sessions where other !== s && other.state == .running { other.view.process.send(data: data); other.view.hasTyped = true }
        }
        // The new shell is in another folder, or asks for a password: typing for all must be chosen again.
        s.onRestart = { [weak self, weak s] in
            guard let self, let s, let i = self.tabs.firstIndex(where: { $0.syncInput && $0.root.sessions.contains { $0 === s } }) else { return }
            self.tabs[i].syncInput = false
        }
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
        append([.leaf(makeSession(host))], selecting: tabs.count)
    }

    func append(_ panes: [Pane], selecting index: Int) {
        tabs += panes.map { Tab(root: $0, focused: $0.sessions[0].id) }
        selectTab(index)
    }

    func focus(_ session: UUID, inTab i: Int) { tabs[i].focused = session }

    func appendInBackground(_ host: Host) -> UUID {
        let s = makeSession(host), tab = Tab(root: .leaf(s), focused: s.id)
        tabs.append(tab)
        return tab.id
    }

    func resize(_ split: UUID, to ratio: Double) {
        guard let i = currentIndex else { return }
        tabs[i].root = tabs[i].root.resizing(split, to: ratio)
    }

    var canSync: Bool { currentIndex.map { tabs[$0].root.sessions.count > 1 } ?? false }

    func toggleSync() {
        guard let i = currentIndex, canSync else { return }
        tabs[i].syncInput.toggle()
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
        if showsDual, !(key?.firstResponder is BoltTerminalView) { closeDualFiles(); return }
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
            if rest.sessions.count == 1 { tabs[i].syncInput = false }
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
        dualTerminalWanted = false // closed on purpose
        if wasSelected { selectedTab = tabs.isEmpty ? nil : tabs[min(i, tabs.count - 1)].id }
    }

    func selectTab(_ index: Int) {
        guard tabs.indices.contains(index) else { return }
        selectedTab = tabs[index].id
        focusTerminal()
    }

    func cycleTab(_ delta: Int) {
        guard !showsDual, let i = currentIndex else { selectTab(delta > 0 ? 0 : tabs.count - 1); return }
        selectTab((i + delta + tabs.count) % tabs.count)
    }

    func cyclePane() {
        guard let i = currentIndex else { return }
        let all = tabs[i].root.sessions
        guard all.count > 1, let at = all.firstIndex(where: { $0.id == tabs[i].focused }) else { return }
        tabs[i].focused = all[(at + 1) % all.count].id
        focusTerminal()
    }

    func focusTerminal(tries: Int = 8) {
        // After SwiftUI has put the view into the window, which can take a moment.
        DispatchQueue.main.async {
            DispatchQueue.main.async {
                guard !self.showPalette, let v = self.currentSession?.view else { return }
                if let w = v.window { w.makeFirstResponder(v) }
                else if tries > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.focusTerminal(tries: tries - 1) } }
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

    /// Adds or changes a theme of the user's own, and uses it.
    func save(_ t: TerminalTheme) {
        if let i = customThemes.firstIndex(where: { $0.id == t.id }) { customThemes[i] = t } else { customThemes.append(t) }
        store(customThemes, in: themeFile)
        setTheme(t.id)
    }

    func delete(_ t: TerminalTheme) {
        customThemes.removeAll { $0.id == t.id }
        store(customThemes, in: themeFile)
        if themeID == t.id { setTheme(TerminalTheme.all[0].id) }
    }

    private func applyAppearance() {
        Theme.current = .named(themeID)
        Theme.font = Theme.font(name: fontName, size: fontSize)
        let h = Highlighter(highlighting ? highlightRules : [])
        // Found while drawing, so report it afterwards.
        h.onTooSlow = { [weak self, weak h] in DispatchQueue.main.async { if let h { self?.slowRules = h.tooSlow } } }
        slowRules = []
        Theme.setHighlighter(h)
        allSessions.forEach { Theme.apply(to: $0.view, tint: $0.tint) }
    }
}
