import SwiftUI

/// The home tab: navigation on the left, cards on the right.
struct VaultView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(VaultSection.allCases) { NavItem(section: $0) }
                Spacer()
                Button { state.openDualFiles() } label: { NavLabel(title: L("Files", "檔案"), symbol: "rectangle.split.2x1", selected: false) }
                    .buttonStyle(.plain).help(L("Files in Two Columns ⌥⌘E", "雙欄檔案 ⌥⌘E"))
                SettingsLink { NavLabel(title: L("Settings", "設定"), symbol: "gearshape", selected: false) }.buttonStyle(.plain)
            }
            .padding(10).frame(width: 178).frame(maxHeight: .infinity)
            .background(Style.panel)
            Divider()
            Group {
                switch state.section {
                case .hosts: HostsPage()
                case .workspaces: WorkspacesPage()
                case .keychain: KeychainPage()
                case .knownHosts: KnownHostsPage()
                case .forwards: ForwardsPage()
                case .snippets: SnippetsPage()
                case .scripts: ScriptsPage()
                case .logs: LogsPage()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(item: $state.groupEdit) { GroupNameSheet(edit: $0) }
        .sheet(item: $state.tagEdit) { TagNameSheet(edit: $0) }
    }
}

private struct NavLabel: View {
    let title: String, symbol: String, selected: Bool
    @State private var hovering = false
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 20).foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            Text(title).fontWeight(selected ? .medium : .regular)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9).frame(height: 32)
        .background(Style.fill(hovering: hovering, selected: selected), in: RoundedRectangle(cornerRadius: Style.smallCorner))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }.animation(Style.feedback, value: hovering)
    }
}

private struct NavItem: View {
    @EnvironmentObject var state: AppState
    let section: VaultSection

    var body: some View {
        let selected = state.section == section
        Button {
            // Clicking the open section again goes back to its top level.
            if selected { state.hostGroup = ""; state.snippetGroup = "" }
            state.section = section
        } label: { NavLabel(title: section.label, symbol: section.symbol, selected: selected) }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: Building blocks

struct PageBar<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        HStack(spacing: 8) { content }.buttonStyle(QuietButton()).padding(.horizontal, 18).padding(.vertical, 11)
            .frame(maxWidth: .infinity)
    }
}

struct LayoutToggle: View {
    @AppStorage("vaultList") private var list = false
    var body: some View {
        Button { list.toggle() } label: { Image(systemName: list ? "square.grid.2x2" : "list.bullet") }
            .buttonStyle(IconButton()).help(list ? L("Show as Cards", "以卡片顯示") : L("Show as List", "以清單顯示")).accessibilityLabel(list ? L("Show as Cards", "以卡片顯示") : L("Show as List", "以清單顯示"))
    }
}

struct CardGrid<Content: View>: View {
    @AppStorage("vaultList") private var list = false
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !title.isEmpty { Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary) }
            LazyVGrid(columns: list ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 230), spacing: 12)], spacing: list ? 6 : 12) { content }
        }
    }
}

struct Card<Trailing: View>: View {
    @AppStorage("vaultList") private var list = false
    let title: String, detail: String, symbol: String, color: UIColor
    var selected = false, targeted = false, tags: [String] = []
    /// Of the host or its group. The icon color already stands for the kind of connection.
    var mark: HostColor?
    @ViewBuilder let trailing: Trailing
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 11) {
            IconTile(symbol: symbol, color: color, size: list ? 26 : 36)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).fontWeight(.medium).lineLimit(1).layoutPriority(1)
                    Spacer(minLength: 0)
                    // Beside the title, so that the line below keeps its full width.
                    if !list { ForEach(tags.prefix(2), id: \.self) { TagChip(tag: $0) } }
                }
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            if list { Spacer(minLength: 0) }
            if list, !tags.isEmpty { HStack(spacing: 4) { ForEach(tags.prefix(5), id: \.self) { TagChip(tag: $0) } }.frame(maxWidth: 400, alignment: .trailing) }
            if hovering { HStack(spacing: 2) { trailing }.buttonStyle(IconButton(size: 24)) }
        }
        .padding(.horizontal, 11).padding(.vertical, list ? 5 : 10)
        .frame(minHeight: list ? 38 : 58)
        .background(alignment: .leading) { if let mark { mark.color.frame(width: 4) } }
        .background((mark?.color ?? .primary).opacity(mark == nil ? (hovering ? 0.085 : 0.045) : (hovering ? 0.17 : 0.1)))
        .clipShape(RoundedRectangle(cornerRadius: Style.corner))
        .overlay(RoundedRectangle(cornerRadius: Style.corner).strokeBorder(selected || targeted ? AnyShapeStyle(.tint) : AnyShapeStyle(mark?.color.opacity(0.3) ?? .primary.opacity(hovering ? 0.16 : 0.08)), lineWidth: selected || targeted ? 2 : 1))
        .animation(Style.feedback, value: hovering)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(([title] + (tags.isEmpty ? [] : [tags.joined(separator: ", ")])).joined(separator: "\n"))
    }
}

extension HostKind {
    var color: UIColor {
        switch self {
        case .ssh: return UIColor(red: 0.08, green: 0.38, blue: 0.62)
        case .gcloud: return UIColor(red: 0.16, green: 0.45, blue: 0.86)
        case .aws: return UIColor(red: 0.80, green: 0.42, blue: 0.06)
        case .telnet, .serial, .mainframe: return UIColor(red: 0.42, green: 0.36, blue: 0.66)
        case .command, .local: return UIColor(red: 0.32, green: 0.38, blue: 0.45)
        }
    }
}

// MARK: Groups

/// Text dragged between cards. The prefix keeps unrelated text from being accepted.
private enum DragItems {
    static let prefix = "bolt-items\n"
    static func encode(_ ids: Set<String>) -> String { prefix + ids.sorted().joined(separator: "\n") }
    static func decode(_ dropped: [String]) -> Set<String> {
        Set(dropped.filter { $0.hasPrefix(prefix) }.flatMap { $0.dropFirst(prefix.count).split(separator: "\n").map(String.init) })
    }
}

private struct GroupDrop: ViewModifier {
    @EnvironmentObject var state: AppState
    let scope: GroupScope, path: String
    @Binding var targeted: Bool
    let done: () -> Void

    func body(content: Content) -> some View {
        content.dropDestination(for: String.self) { dropped, _ in
            let ids = DragItems.decode(dropped)
            guard !ids.isEmpty, !ids.contains("g:" + path) else { return false }
            state.move(ids, to: path, scope: scope)
            done()
            return true
        } isTargeted: { targeted = $0 }
    }
}

struct Breadcrumb: View {
    let scope: GroupScope, root: String
    @Binding var path: String
    let done: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Crumb(scope: scope, title: root, target: "", path: $path, done: done)
            ForEach(GroupTree.trail(path), id: \.self) { p in
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                Crumb(scope: scope, title: GroupTree.name(p), target: p, path: $path, done: done)
            }
            Spacer()
        }
    }

    private struct Crumb: View {
        let scope: GroupScope, title: String, target: String
        @Binding var path: String
        let done: () -> Void
        @State private var targeted = false
        var body: some View {
            Group {
                if target == path { Text(title).foregroundStyle(.secondary) }
                else { Button(title) { path = target }.buttonStyle(LinkButton()) }
            }
            .padding(.horizontal, 4).padding(.vertical, 2)
            .background(targeted ? UIColor.accentColor.opacity(0.35) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .modifier(GroupDrop(scope: scope, path: target, targeted: $targeted, done: done))
        }
    }
}

private struct GroupCard: View {
    @EnvironmentObject var state: AppState
    let scope: GroupScope, path: String
    @Binding var current: String
    let done: () -> Void
    @State private var targeted = false
    @State private var dissolving = false

    var body: some View {
        let n = state.count(scope, in: path)
        Card(title: GroupTree.name(path), detail: scope == .hosts ? L("\(plural(n, "host"))", "\(n) 台主機") : L("\(plural(n, "snippet"))", "\(n) 個片段"),
             symbol: "square.grid.2x2.fill", color: UIColor(red: 0.05, green: 0.33, blue: 0.52), targeted: targeted,
             mark: scope == .hosts ? state.hostTree.color(of: path) : nil) {
            Button { state.groupEdit = GroupEdit(scope: scope, action: .rename(path)) } label: { Image(systemName: "pencil") }
                .help(L("Rename", "重新命名")).accessibilityLabel(L("Rename", "重新命名"))
        }
        .onTapGesture { current = path; done() }
        .draggable(DragItems.encode(["g:" + path]))
        .modifier(GroupDrop(scope: scope, path: path, targeted: $targeted, done: done))
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .accessibilityAction { current = path }
        .contextMenu {
            Button(L("Open", "開啟")) { current = path; done() }
            Button(L("New Subgroup…", "新增子群組…")) { state.groupEdit = GroupEdit(scope: scope, action: .create(parent: path, items: [])) }
            Button(L("Rename…", "重新命名…")) { state.groupEdit = GroupEdit(scope: scope, action: .rename(path)) }
            MoveMenu(scope: scope, items: ["g:" + path], from: GroupTree.parent(path), done: done)
            if scope == .hosts { ColorMenu(items: ["g:" + path], current: state.hostTree.ownColor(of: path), inherit: GroupTree.parent(path).isEmpty ? L("None", "無") : L("Same as Parent Group", "跟隨上層群組")) }
            Divider()
            Button(L("Delete Group…", "刪除群組…"), role: .destructive) { dissolving = true }
        }
        .confirmationDialog(L("Delete the group “\(GroupTree.name(path))”?", "刪除群組「\(GroupTree.name(path))」?"), isPresented: $dissolving) {
            Button(L("Delete Group", "刪除群組"), role: .destructive) { state.dissolve(path, scope: scope); done() }
        } message: { Text(L("Only the group is removed. Its \(scope == .hosts ? "hosts" : "snippets") and subgroups move up one level.", "只會移除群組。裡面的\(scope == .hosts ? "主機" : "片段")和子群組會移到上一層。")) }
    }
}

private struct MoveMenu: View {
    @EnvironmentObject var state: AppState
    let scope: GroupScope, items: Set<String>, from: String
    let done: () -> Void

    var body: some View {
        Menu(L("Move to Group", "移到群組")) {
            if !from.isEmpty { Button(L("Top Level", "最上層")) { go("") }; Divider() }
            // A group cannot go into itself.
            let moving = items.filter { $0.hasPrefix("g:") }.map { String($0.dropFirst(2)) }
            ForEach(state.tree(scope).paths.filter { p in p != from && !moving.contains { GroupTree.contains($0, p) } }, id: \.self) { p in
                Button(p.replacingOccurrences(of: "/", with: " › ")) { go(p) }
            }
            if moving.isEmpty {
                Divider()
                Button(L("New Group…", "新增群組…")) { state.groupEdit = GroupEdit(scope: scope, action: .create(parent: from, items: items)); done() }
            }
        }
    }

    private func go(_ path: String) { state.move(items, to: path, scope: scope); done() }
}

private struct GroupNameSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let edit: GroupEdit
    @State private var name = ""
    @State private var error: String?

    private var title: String {
        switch edit.action {
        case .rename: return L("Rename Group", "重新命名群組")
        case .create(let parent, _): return parent.isEmpty ? L("New Group", "新增群組") : L("New Group in “\(GroupTree.name(parent))”", "在「\(GroupTree.name(parent))」裡新增群組")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            TextField(L("Name", "名稱"), text: $name).textFieldStyle(.roundedBorder).onSubmit(save)
            if case .create(_, let items) = edit.action, !items.isEmpty {
                Text(L("\(items.count == 1 ? "The selected item" : "The \(items.count) selected items") will be moved into it.", "選取的 \(items.count) 個項目會移進去。")).font(.callout).foregroundStyle(.secondary)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button(L("Cancel", "取消"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(QuietButton())
                Button(L("Save", "儲存"), action: save).keyboardShortcut(.defaultAction).buttonStyle(PrimaryButton()).disabled(name.trimmed.isEmpty)
            }
        }
        .padding(18).frame(width: 340)
        .onAppear { if case .rename(let p) = edit.action { name = GroupTree.name(p) } }
    }

    private func save() {
        do { try state.finish(edit, name: name); dismiss() } catch { self.error = error.localizedDescription }
    }
}

/// A form field for the group: type a path or pick an existing group.
struct GroupField: View {
    @EnvironmentObject var state: AppState
    let scope: GroupScope
    @Binding var path: String

    var body: some View {
        HStack {
            TextField(L("Group", "群組"), text: $path, prompt: Text(L("Optional, such as kafka/qa", "選填,例如 kafka/qa")))
            if !state.tree(scope).paths.isEmpty {
                Menu {
                    Button(L("Top Level", "最上層")) { path = "" }
                    ForEach(state.tree(scope).paths, id: \.self) { p in Button(p) { path = p } }
                } label: { Image(systemName: "chevron.up.chevron.down") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("Choose Group", "選擇群組"))
            }
        }
    }
}

// MARK: Hosts

private struct HostsPage: View {
    @EnvironmentObject var state: AppState
    @State private var query = ""
    @State private var selection = Set<String>()
    @State private var deleting: [Host] = []
    @State private var tags = Set<String>()
    @FocusState private var searching: Bool

    var body: some View {
        let q = query.trimmed
        let all = state.vaultHosts
        // A search looks everywhere: a host in another group must not seem missing.
        let filtering = !q.isEmpty || !tags.isEmpty
        let shown = !filtering ? all.filter { $0.host.group == state.hostGroup }
            : all.filter { h in (q.isEmpty || h.matches(q)) && tags.allSatisfy { Tags.has(h.host.tags, $0) } }
        let groups = !filtering ? state.hostTree.children(of: state.hostGroup) : []
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(L("Search hosts, or paste an ssh, gcloud or aws command", "搜尋主機,或貼上 ssh、gcloud、aws 連線指令"), text: $query)
                    .textFieldStyle(.plain).focused($searching)
                    .onSubmit { connect(q, shown) }
                    .onKeyPress(.escape) { query = ""; return .handled }
                Button(shown.isEmpty && isCommand(q) ? L("New Host…", "新增主機…") : L("Connect", "連線")) { connect(q, shown) }.buttonStyle(QuietButton()).disabled(!canConnect(q, shown))
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: Style.corner))
            .overlay(RoundedRectangle(cornerRadius: Style.corner).strokeBorder(searching ? AnyShapeStyle(.tint.opacity(0.7)) : AnyShapeStyle(Style.hairline)))
            .animation(Style.feedback, value: searching)
            .padding(.horizontal, 18).padding(.top, 14)
            PageBar {
                Button { state.newHost() } label: { Label(L("New Host", "新增主機"), systemImage: "plus") }.buttonStyle(PrimaryButton())
                Menu {
                    Button(L("New Group…", "新增群組…")) { state.groupEdit = GroupEdit(scope: .hosts, action: .create(parent: state.hostGroup, items: [])) }
                    Divider()
                    Button(L("Import from Google Cloud…", "從 Google Cloud 匯入…")) { state.showGCloudImport = true }
                    Button(L("Import from AWS…", "從 AWS 匯入…")) { state.showAWSImport = true }
                    Button(L("Reload SSH Config", "重新讀取 SSH config")) { state.reloadSSHConfig() }
                } label: { Image(systemName: "chevron.down") }.menuStyle(.button).buttonStyle(QuietButton()).menuIndicator(.hidden).fixedSize()
                    .help(L("Import and more", "匯入與更多")).accessibilityLabel(L("Import and more", "匯入與更多"))
                Button { state.groupEdit = GroupEdit(scope: .hosts, action: .create(parent: state.hostGroup, items: [])) } label: { Label(L("New Group", "新增群組"), systemImage: "folder.badge.plus") }
                Button { state.openLocal() } label: { Label(L("Local Terminal", "本機終端"), systemImage: "terminal") }
                Spacer()
                if !selection.isEmpty { Text(L("\(selection.count) selected", "已選 \(selection.count) 台")).foregroundStyle(.secondary) }
                LayoutToggle()
            }
            if !state.allTags.isEmpty { TagBar(chosen: $tags) }
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if !state.hostGroup.isEmpty, !filtering { Breadcrumb(scope: .hosts, root: L("All Hosts", "所有主機"), path: $state.hostGroup) { selection = [] } }
                    if !groups.isEmpty {
                        CardGrid(title: L("Groups", "群組")) {
                            ForEach(groups, id: \.self) { GroupCard(scope: .hosts, path: $0, current: $state.hostGroup) { selection = [] } }
                        }
                    }
                    if !shown.isEmpty {
                        CardGrid(title: L("Hosts", "主機")) { ForEach(shown) { card($0, showsGroup: filtering) } }
                    } else if filtering {
                        EmptyState(symbol: isCommand(q) ? "plus" : "magnifyingglass", text: isCommand(q) ? L("Press Enter to add this as a host", "按 Enter 新增成主機") : L("No matching hosts", "找不到符合的主機"))
                    } else if groups.isEmpty {
                        EmptyState(symbol: state.hostGroup.isEmpty ? "server.rack" : "folder", text: state.hostGroup.isEmpty ? L("Add a host, import from the cloud,\nor paste a connection command above.", "新增主機、從雲端匯入,\n或在上方直接貼上連線指令。") : L("This group is empty.\nDrag hosts onto it, or right-click a host and choose Move to Group.", "這個群組還是空的。\n把主機拖到群組上,或在主機上按右鍵選「移到群組」。"))
                    }
                }
                .padding(18).frame(maxWidth: .infinity, alignment: .topLeading)
                .background { UIColor.clear.contentShape(Rectangle()).onTapGesture { selection = [] } }
            }
        }
        .onChange(of: state.hostGroup) { selection = [] }
        .onChange(of: state.allTags) { tags.formIntersection(state.allTags) }
        .onChange(of: state.searchRequest) { searching = true }
        .confirmationDialog(deleting.count == 1 ? L("Delete “\(deleting[0].displayName)”?", "刪除「\(deleting[0].displayName)」?") : L("Delete \(deleting.count) hosts?", "刪除 \(deleting.count) 台主機?"),
                            isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } })) {
            Button(L("Delete", "刪除"), role: .destructive) { deleting.forEach(state.delete); selection = [] }
        } message: { Text(L("This only removes the settings in Bolt. Remote machines are not affected.", "只會移除 Bolt 裡的設定,不影響遠端機器。")) }
    }

    private func isCommand(_ q: String) -> Bool { q.contains(" ") || Host.saved(from: q).kind != .command }
    /// Enter must never guess between several machines.
    private func canConnect(_ q: String, _ shown: [VaultHost]) -> Bool { !q.isEmpty && (shown.count == 1 || (shown.isEmpty && isCommand(q))) }

    private func connect(_ q: String, _ shown: [VaultHost]) {
        guard canConnect(q, shown) else { return }
        query = ""
        if let h = shown.first?.host { state.open(h) } else { state.newHost(from: q) }
    }

    private func card(_ v: VaultHost, showsGroup: Bool) -> some View {
        // Acting on a selected card acts on the whole selection.
        let ids = selection.contains(v.id) ? selection : [v.id]
        let targets = ids.count == 1 ? [v] : state.vaultHosts.filter { ids.contains($0.id) }
        let saved = targets.filter { $0.source == .saved }.map(\.host)
        let place = showsGroup && !v.host.group.isEmpty ? v.host.group.replacingOccurrences(of: "/", with: " › ") : ""
        return Card(title: v.host.displayName, detail: [place, v.detail].filter { !$0.isEmpty }.joined(separator: " · "),
                    symbol: v.host.kind.symbol, color: v.host.kind.color, selected: selection.contains(v.id), tags: v.host.tags, mark: state.color(of: v.host)) {
            if v.source == .saved {
                Button { state.editing = v.host } label: { Image(systemName: "pencil") }.help(L("Edit", "編輯")).accessibilityLabel(L("Edit", "編輯"))
            }
            Button { state.open(v.host) } label: { Image(systemName: "arrow.right.circle.fill") }.help(L("Connect", "連線")).accessibilityLabel(L("Connect", "連線"))
        }
        .onTapGesture(count: 2) { state.open(v.host) }
        .simultaneousGesture(TapGesture().onEnded {
            if NSEvent.modifierFlags.contains(.command) { selection.formSymmetricDifference([v.id]) } else { selection = [v.id] }
        })
        .draggable(DragItems.encode(ids))
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .accessibilityAction { state.open(v.host) }
        .contextMenu {
            Button(targets.count == 1 ? L("Connect", "連線") : L("Connect to \(targets.count) Hosts", "連線 \(targets.count) 台")) { targets.forEach { state.open($0.host) } }
            if targets.count == 1 {
                if state.fileTarget(v.host) != nil || state.canSetUpFiles(v.host) { Button(L("Browse Files", "瀏覽檔案")) { state.openDualFiles(v.host) } }
                if v.source == .saved {
                    Button(L("Edit…", "編輯…")) { state.editing = v.host }
                    Button(L("Duplicate…", "複製一份…")) { var c = v.host; c.id = UUID(); c.name = c.displayName + L(" copy", " 副本"); state.editing = c }
                } else {
                    Button(L("Save as New Host…", "另存為主機…")) { state.editing = v.host }
                }
            }
            MoveMenu(scope: .hosts, items: ids, from: v.host.group) { selection = [] }
            TagMenu(items: ids, hosts: targets.map(\.host))
            ColorMenu(items: ids, current: v.host.color, inherit: L("Same as Group", "跟隨群組"))
            if saved.count == targets.count {
                Divider()
                Button(saved.count == 1 ? L("Delete…", "刪除…") : L("Delete \(saved.count) Hosts…", "刪除 \(saved.count) 台…"), role: .destructive) { deleting = saved }
            }
        }
    }
}

// MARK: Snippets

private struct SnippetsPage: View {
    @EnvironmentObject var state: AppState
    @State private var query = ""
    @State private var selection = Set<String>()
    @State private var deleting: Snippet?

    var body: some View {
        let q = query.trimmed
        let shown = state.snippets.filter { q.isEmpty ? $0.group == state.snippetGroup : $0.matches(q) }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        let groups = q.isEmpty ? state.snippetTree.children(of: state.snippetGroup) : []
        VStack(spacing: 0) {
            PageBar {
                Button { state.editingSnippet = Snippet(group: state.snippetGroup) } label: { Label(L("New Snippet", "新增片段"), systemImage: "plus") }.buttonStyle(PrimaryButton())
                Button { state.groupEdit = GroupEdit(scope: .snippets, action: .create(parent: state.snippetGroup, items: [])) } label: { Label(L("New Group", "新增群組"), systemImage: "folder.badge.plus") }
                Spacer()
                TextField(L("Search snippets", "搜尋片段"), text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 200)
                LayoutToggle()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if !state.snippetGroup.isEmpty, q.isEmpty { Breadcrumb(scope: .snippets, root: L("All Snippets", "所有片段"), path: $state.snippetGroup) { selection = [] } }
                    if !groups.isEmpty {
                        CardGrid(title: L("Groups", "群組")) {
                            ForEach(groups, id: \.self) { GroupCard(scope: .snippets, path: $0, current: $state.snippetGroup) { selection = [] } }
                        }
                    }
                    if !shown.isEmpty { CardGrid(title: "Snippets") { ForEach(shown) { card($0) } } }
                    else if groups.isEmpty || !q.isEmpty {
                        EmptyState(symbol: q.isEmpty ? "curlybraces" : "magnifyingglass", text: q.isEmpty ? L("Save commands you use often and send them to the terminal in one click.", "把常用指令存成片段,一鍵送進終端。") : L("No matching snippets", "找不到符合的片段"))
                    }
                }
                .padding(18).frame(maxWidth: .infinity, alignment: .topLeading)
                .background { UIColor.clear.contentShape(Rectangle()).onTapGesture { selection = [] } }
            }
        }
        .onChange(of: state.snippetGroup) { selection = [] }
        .confirmationDialog(L("Delete “\(deleting?.displayName ?? "")”?", "刪除「\(deleting?.displayName ?? "")」?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button(L("Delete", "刪除"), role: .destructive) { if let s = deleting { state.delete(s) } }
        }
    }

    private func card(_ s: Snippet) -> some View {
        let id = "n:" + s.id.uuidString, ids = selection.contains(id) ? selection : [id]
        return Card(title: s.displayName, detail: s.command.replacingOccurrences(of: "\n", with: " ⏎ "), symbol: "curlybraces",
                    color: UIColor(red: 0.05, green: 0.33, blue: 0.52), selected: selection.contains(id)) {
            Button { state.editingSnippet = s } label: { Image(systemName: "pencil") }.help(L("Edit", "編輯")).accessibilityLabel(L("Edit", "編輯"))
        }
        .onTapGesture(count: 2) { state.editingSnippet = s }
        .simultaneousGesture(TapGesture().onEnded {
            if NSEvent.modifierFlags.contains(.command) { selection.formSymmetricDifference([id]) } else { selection = [id] }
        })
        .draggable(DragItems.encode(ids))
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .accessibilityAction { state.editingSnippet = s }
        .contextMenu {
            Menu(L("Run in", "執行於")) {
                ForEach(state.tabs.filter { $0.focusedSession?.isLive == true }) { t in
                    Button(t.focusedSession?.host.displayName ?? "") { state.run(s, in: t) }
                }
            }.disabled(!state.tabs.contains { $0.focusedSession?.isLive == true })
            Button(L("Edit…", "編輯…")) { state.editingSnippet = s }
            MoveMenu(scope: .snippets, items: ids, from: s.group) { selection = [] }
            Divider()
            Button(L("Delete…", "刪除…"), role: .destructive) { deleting = s }
        }
    }
}

// MARK: Forwards, scripts and logs

private struct ForwardsPage: View {
    @EnvironmentObject var state: AppState
    @State private var deleting: Forward?

    var body: some View {
        VStack(spacing: 0) {
            PageBar { Button { state.editingForward = Forward() } label: { Label(L("New Forward", "新增轉發"), systemImage: "plus") }.buttonStyle(PrimaryButton()); Spacer() }
            ScrollView {
                if state.forwards.isEmpty {
                    EmptyState(symbol: "arrow.left.arrow.right", text: L("Reach remote services from this Mac, such as a database or an internal website.", "把遠端的服務接到這台電腦,例如資料庫或內部網頁。"))
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 12, alignment: .top)], spacing: 12) {
                        ForEach(state.forwards) { f in
                            ForwardRow(forward: f, session: state.tunnels[f.id]).padding(12)
                                .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: Style.corner))
                                .overlay(RoundedRectangle(cornerRadius: Style.corner).strokeBorder(Style.hairline))
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) { state.editingForward = f }
                                .contextMenu {
                                    Button(L("Edit…", "編輯…")) { state.editingForward = f }
                                    Button(L("Delete…", "刪除…"), role: .destructive) { deleting = f }
                                }
                        }
                    }.padding(18)
                }
            }.frame(maxWidth: .infinity)
        }
        .confirmationDialog(L("Delete “\(deleting?.displayName ?? "")”?", "刪除「\(deleting?.displayName ?? "")」?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button(L("Delete", "刪除"), role: .destructive) { if let f = deleting { state.delete(f) } }
        } message: { Text(L("If it is running, it will be stopped.", "如果正在轉發,會一併停止。")) }
    }
}

private struct ScriptsPage: View {
    @EnvironmentObject var state: AppState
    @State private var deleting: String?

    var body: some View {
        VStack(spacing: 0) {
            PageBar { Button { state.newScript() } label: { Label(L("New Script", "新增腳本"), systemImage: "plus") }.buttonStyle(PrimaryButton()); Spacer(); LayoutToggle() }
            ScrollView {
                if state.scripts.isEmpty {
                    EmptyState(symbol: "applescript", text: L("Log in, wait for output and send commands with Python, Shell or JavaScript.", "用 Python、Shell 或 JavaScript 自動登入、等待輸出再送指令。"))
                } else {
                    CardGrid(title: "") {
                        ForEach(state.scripts, id: \.self) { name in
                            Card(title: (name as NSString).deletingPathExtension, detail: ScriptLanguage(name: name).label, symbol: "applescript",
                                 color: UIColor(red: 0.42, green: 0.36, blue: 0.66)) {
                                Button { state.editScript(name) } label: { Image(systemName: "pencil") }.help(L("Edit", "編輯")).accessibilityLabel(L("Edit", "編輯"))
                            }
                            .onTapGesture(count: 2) { state.editScript(name) }
                            .contextMenu {
                                Button(L("Edit…", "編輯…")) { state.editScript(name) }
                                Button(L("Open in Default App", "用預設程式開啟")) { state.openScriptFile(name) }
                                Divider()
                                Button(L("Move to Trash…", "丟到垃圾桶…"), role: .destructive) { deleting = name }
                            }
                        }
                    }.padding(18)
                }
            }.frame(maxWidth: .infinity)
        }
        .onAppear { state.reloadScripts() }
        .confirmationDialog(L("Move “\(deleting ?? "")” to the Trash?", "把「\(deleting ?? "")」丟到垃圾桶?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button(L("Move to Trash", "丟到垃圾桶"), role: .destructive) { if let d = deleting { state.trashScript(d) } }
        } message: { Text(L("Hosts set to run this script at login will show an error.", "設定為登入時執行這個腳本的主機會顯示錯誤。")) }
    }
}

private struct LogsPage: View {
    @EnvironmentObject var state: AppState
    @State private var logs: [Recorder.Log] = []

    var body: some View {
        VStack(spacing: 0) {
            PageBar {
                Button { state.openLogFolder() } label: { Label(L("Open Folder", "開啟資料夾"), systemImage: "folder") }
                Toggle(L("Record New Connections Automatically", "自動記錄新連線"), isOn: state.$recordNewSessions).toggleStyle(.checkbox)
                Spacer()
            }
            if logs.isEmpty {
                EmptyState(symbol: "clock", text: L("No session logs yet.\nPress ⌘⇧L while connected to start recording.", "還沒有連線紀錄。\n連線後按 ⌘⇧L 開始記錄。"))
                Spacer()
            } else {
                List(logs) { log in
                    HStack {
                        Image(systemName: "doc.text").foregroundStyle(.secondary)
                        Text(log.name).lineLimit(1)
                        Spacer()
                        Text(log.date, format: .dateTime.year().month().day().hour().minute()).foregroundStyle(.secondary)
                        Text(Int64(log.size), format: .byteCount(style: .file)).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                    }
                    .padding(.vertical, 4).contentShape(Rectangle())
                    .onTapGesture(count: 2) { NSWorkspace.shared.open(log.url) }
                    .contextMenu {
                        Button(L("Open", "開啟")) { NSWorkspace.shared.open(log.url) }
                        Button(L("Show in Finder", "在 Finder 顯示")) { NSWorkspace.shared.activateFileViewerSelecting([log.url]) }
                    }
                }.scrollContentBackground(.hidden)
            }
        }
        .onAppear { logs = Recorder.logs() }
    }
}
