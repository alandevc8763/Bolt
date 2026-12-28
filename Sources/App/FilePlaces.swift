import SwiftUI

/// A host whose files can be shown, as listed in the picker.
struct FilePlace: Identifiable {
    enum Status { case connected, open }
    let vault: VaultHost, side: DualFiles.Side, status: Status?
    let id: String
    var host: Host { vault.host }
}

extension AppState {
    /// Two hosts with the same key are the same instance, whether saved or typed.
    static func awsKey(_ h: Host) -> String { [h.address, h.region, h.profile].map(\.trimmed).joined(separator: "\n") }

    /// The host with the login that is used for its files. Only AWS hosts keep that apart from the terminal.
    func fileHost(_ host: Host) -> Host {
        guard host.kind == .aws else { return host }
        var h = host
        if let saved = savedAWSHost(host) { h.user = saved.user; h.identityFile = saved.identityFile }
        else if let login = awsLogins[Self.awsKey(host)] { h.user = login.user; h.identityFile = login.identityFile }
        return h
    }

    private func savedAWSHost(_ host: Host) -> Host? {
        hosts.first { $0.id == host.id && $0.kind == .aws } ?? hosts.first { $0.kind == .aws && Self.awsKey($0) == Self.awsKey(host) }
    }

    func fileTarget(_ host: Host) -> (host: Host, launch: Launch)? {
        let h = fileHost(host)
        return (try? Launch.sftp(h)).map { (h, $0) }
    }

    /// An AWS host that only lacks a login.
    func canSetUpFiles(_ host: Host) -> Bool {
        guard host.kind == .aws, fileTarget(host) == nil else { return false }
        var h = host
        h.user = "x"; h.identityFile = "x"
        return (try? Launch.sftp(h)) != nil
    }

    func fileSide(_ host: Host) -> DualFiles.Side? {
        if let (h, l) = fileTarget(host) { return .host(h, l) }
        return canSetUpFiles(host) ? .setup(fileHost(host)) : nil
    }

    /// Remembers how to log in for files, and connects.
    func setAWSLogin(_ host: Host, user: String, keyFile: String) throws {
        let old = fileTarget(host)?.launch
        var h = host
        h.user = user.trimmed; h.identityFile = keyFile.trimmed
        let launch = try Launch.sftp(h)
        if var saved = savedAWSHost(host) { saved.user = h.user; saved.identityFile = h.identityFile; upsert(saved) }
        else { awsLogins[Self.awsKey(host)] = h }
        for (i, side) in dual.sides.enumerated() {
            switch side {
            case .setup(let s) where Self.awsKey(s) == Self.awsKey(host): dual.set(.host(h, launch), at: i)
            case .host(_, let l) where l == old: dual.set(.host(h, launch), at: i)
            default: break
            }
        }
        if let b = browsers[launch] { if case .ended = b.state { b.connect() } } else { openFiles(h, launch) }
        pruneBrowsers()
    }

    /// Hosts that are in use first. Hosts without file transfer are left out.
    var filePlaces: [FilePlace] {
        var seen = Set<String>()
        func place(_ v: VaultHost, open: Bool) -> FilePlace? {
            guard let side = fileSide(v.host) else { return nil }
            let id = side.launch.map { ([$0.program] + $0.args).joined(separator: "\n") } ?? Self.awsKey(v.host)
            guard seen.insert(id).inserted else { return nil }
            let connected = side.launch.flatMap { browsers[$0] }?.state == .ready
            return FilePlace(vault: v, side: side, status: connected ? .connected : open ? .open : nil, id: id)
        }
        let all = vaultHosts
        let used = tabs.flatMap(\.root.sessions).filter(\.isLive).map(\.host) + browsers.values.filter { $0.state == .ready || $0.isTransferring }.map(\.host).sorted { $0.displayName < $1.displayName }
        return used.compactMap { h in
            // As listed in the vault, which knows its group, tags and color.
            place(all.first { $0.host.id == h.id } ?? VaultHost(source: .saved, host: h, detail: h.subtitle), open: true)
        } + all.compactMap { place($0, open: false) }
    }

    var fileHosts: [(launch: Launch, host: Host)] {
        filePlaces.compactMap { p in if case .host(let h, let l) = p.side { return (l, h) }; return nil }
    }
}

/// Chooses what a column shows. Laid out like the Hosts page: the same groups, tags, cards and search.
struct PlacePicker: View {
    @EnvironmentObject var state: AppState
    let current: DualFiles.Side
    /// nil when there is nothing to go back to.
    var cancel: (() -> Void)?
    let pick: (DualFiles.Side) -> Void
    @State private var query = ""
    @State private var group = ""
    @State private var tags = Set<String>()
    @FocusState private var focused: Bool

    var body: some View {
        let q = query.trimmed, filtering = !q.isEmpty || !tags.isEmpty
        let all = state.filePlaces
        let used = filtering || !group.isEmpty ? [] : all.filter { $0.status != nil }
        let shown = !filtering ? all.filter { $0.host.group == group }
            : all.filter { p in (q.isEmpty || p.vault.matches(q) || p.host.shortName.localizedCaseInsensitiveContains(q)) && tags.allSatisfy { Tags.has(p.host.tags, $0) } }
        let groups = filtering ? [] : state.hostTree.children(of: group).filter { g in all.contains { GroupTree.contains(g, $0.host.group) } }
        let mac = tags.isEmpty && group.isEmpty && (q.isEmpty || L("This Mac", "我的 Mac").localizedCaseInsensitiveContains(q))
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(L("Search hosts", "搜尋主機"), text: $query).textFieldStyle(.plain).focused($focused)
                        // Enter must never guess between several machines.
                        .onSubmit { if !q.isEmpty, shown.count == 1 { pick(shown[0].side) } }
                        .onKeyPress(.escape) { if query.isEmpty { cancel?() } else { query = "" }; return .handled }
                }
                .padding(.horizontal, 12).frame(height: 32)
                .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: Style.corner))
                .overlay(RoundedRectangle(cornerRadius: Style.corner).strokeBorder(focused ? AnyShapeStyle(.tint.opacity(0.7)) : AnyShapeStyle(Style.hairline)))
                LayoutToggle()
                if let cancel { Button(L("Cancel", "取消"), action: cancel).buttonStyle(QuietButton()) }
            }.padding(.horizontal, 14).padding(.vertical, 8)
            if !state.allTags.isEmpty { TagBar(chosen: $tags) }
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !group.isEmpty, !filtering { Breadcrumb(scope: .hosts, root: L("All Hosts", "所有主機"), path: $group) {} }
                    if mac || !used.isEmpty {
                        CardGrid(title: used.isEmpty ? "" : L("In Use", "使用中")) {
                            if mac { button(L("This Mac", "我的 Mac"), "", "laptopcomputer", UIColor(red: 0.36, green: 0.40, blue: 0.47), selected: current == .mac) { pick(.mac) } }
                            ForEach(used) { p in card(p, prefix: p.status == .connected ? L("Files open", "檔案已連線") : L("Terminal open", "終端開啟中")) }
                        }
                    }
                    if !groups.isEmpty {
                        CardGrid(title: L("Groups", "群組")) {
                            ForEach(groups, id: \.self) { g in
                                let n = all.filter { GroupTree.contains(g, $0.host.group) }.count
                                button(GroupTree.name(g), L("\(plural(n, "host"))", "\(n) 台主機"), "square.grid.2x2.fill", UIColor(red: 0.05, green: 0.33, blue: 0.52), mark: state.hostTree.color(of: g)) { group = g }
                            }
                        }
                    }
                    if !shown.isEmpty {
                        CardGrid(title: L("Hosts", "主機")) {
                            ForEach(shown) { p in card(p, prefix: filtering ? p.host.group.replacingOccurrences(of: "/", with: " › ") : "") }
                        }
                    } else if filtering, !mac { EmptyState(symbol: "magnifyingglass", text: L("No matching hosts", "找不到符合的主機")) }
                }.padding(14).frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .onAppear { focused = true }
    }

    private func card(_ p: FilePlace, prefix: String) -> some View {
        button(p.host.shortName, [prefix, p.vault.detail].filter { !$0.isEmpty }.joined(separator: " · "), p.host.kind.symbol, p.host.kind.color,
               selected: p.side == current, tags: p.host.tags, mark: state.color(of: p.host)) { pick(p.side) }
    }

    private func button(_ title: String, _ detail: String, _ symbol: String, _ color: UIColor, selected: Bool = false, tags: [String] = [], mark: HostColor? = nil, _ action: @escaping () -> Void) -> some View {
        Card(title: title, detail: detail, symbol: symbol, color: color, selected: selected, tags: tags, mark: mark) { EmptyView() }
            .contentShape(Rectangle()).onTapGesture(perform: action)
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityAction { action() }
    }
}

/// Asked once per AWS host, before the first file connection.
struct AWSFilesSetup: View {
    @EnvironmentObject var state: AppState
    let host: Host
    @State private var user: String
    @State private var usesKeyFile: Bool
    @State private var keyFile: String
    @State private var error: String?

    static let explanation = L("The temporary key is made on this Mac. Each connection sends its public half through EC2 Instance Connect, which accepts it for 60 seconds.",
                               "臨時金鑰在這台 Mac 產生。每次連線會透過 EC2 Instance Connect 把公鑰送到執行個體,60 秒後失效。")

    init(host: Host) {
        self.host = host
        // Only EC2 instances (i-…) can take temporary keys.
        _user = State(initialValue: host.user.isEmpty ? "ec2-user" : host.user)
        _usesKeyFile = State(initialValue: !host.identityFile.isEmpty || host.address.hasPrefix("mi-"))
        _keyFile = State(initialValue: host.identityFile)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    IconTile(symbol: host.kind.symbol, color: host.kind.color, size: 30)
                    Text(L("Files on “\(host.shortName)”", "「\(host.shortName)」的檔案")).font(.headline).lineLimit(2)
                }
                Text(L("Files need a login over SSH, which goes through the same SSM channel. No port has to be opened.", "傳檔案需要用 SSH 登入一次,走同樣的 SSM 通道,不用開放任何連接埠。")).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(L("User", "使用者")).font(.callout).fontWeight(.medium)
                    TextField("ec2-user", text: $user).textFieldStyle(.roundedBorder).onSubmit(connect)
                    Text(L("Amazon Linux: ec2-user · Ubuntu: ubuntu", "Amazon Linux 用 ec2-user · Ubuntu 用 ubuntu")).font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(L("Log In With", "登入方式")).font(.callout).fontWeight(.medium)
                    Segments(values: [false, true], label: { $0 ? L("Key File", "金鑰檔") : L("Temporary Key", "臨時金鑰") }, selection: $usesKeyFile)
                    if usesKeyFile {
                        HStack {
                            TextField("~/.ssh/id_ed25519", text: $keyFile).textFieldStyle(.roundedBorder).onSubmit(connect)
                            Button(L("Choose…", "選擇…"), action: choose).buttonStyle(QuietButton())
                        }
                    } else { Text(Self.explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
                if let error { Text(error).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                Button(L("Connect", "連線"), action: connect).buttonStyle(PrimaryButton())
            }.padding(18).frame(maxWidth: 420, alignment: .leading).frame(maxWidth: .infinity)
        }
    }

    private func connect() {
        if usesKeyFile, keyFile.trimmed.isEmpty { error = L("Choose a key file", "請選擇金鑰檔"); return }
        do { error = nil; try state.setAWSLogin(host, user: user, keyFile: usesKeyFile ? keyFile : "") } catch { self.error = error.localizedDescription }
    }

    private func choose() {
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: NSHomeDirectory() + "/.ssh"); p.showsHiddenFiles = true
        p.begin { if $0 == .OK, let url = p.url { keyFile = (url.path as NSString).abbreviatingWithTildeInPath } }
    }
}
