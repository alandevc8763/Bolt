import SwiftUI

/// The home tab: navigation on the left, cards on the right.
struct VaultView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(VaultSection.allCases) { NavItem(section: $0) }
                Spacer()
                SettingsLink { NavLabel(title: "設定", symbol: "gearshape") }.buttonStyle(.plain)
            }
            .padding(10).frame(width: 178).frame(maxHeight: .infinity)
            .background(.primary.opacity(0.05))
            Divider()
            Group {
                switch state.section {
                case .hosts: HostsPage()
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
    let title: String, symbol: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 20)
            Text(title)
            Spacer(minLength: 0)
        }.padding(.horizontal, 10).padding(.vertical, 8).contentShape(Rectangle())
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
        } label: { NavLabel(title: section.label, symbol: section.symbol) }
            .buttonStyle(.plain)
            .background(selected ? UIColor.primary.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: Building blocks

struct PageBar<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        HStack(spacing: 8) { content }.controlSize(.large).padding(.horizontal, 16).padding(.vertical, 10)
            .frame(maxWidth: .infinity)
        Divider()
    }
}

struct LayoutToggle: View {
    @AppStorage("vaultList") private var list = false
    var body: some View {
        Button { list.toggle() } label: { Image(systemName: list ? "square.grid.2x2" : "list.bullet") }
            .buttonStyle(.borderless).help(list ? "以卡片顯示" : "以清單顯示").accessibilityLabel(list ? "以卡片顯示" : "以清單顯示")
    }
}

struct CardGrid<Content: View>: View {
    @AppStorage("vaultList") private var list = false
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !title.isEmpty { Text(title).font(.headline) }
            LazyVGrid(columns: list ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 215), spacing: 12)], spacing: list ? 6 : 12) { content }
        }
    }
}

struct Card<Trailing: View>: View {
    @AppStorage("vaultList") private var list = false
    let title: String, detail: String, symbol: String, color: UIColor
    var selected = false, targeted = false, tags: [String] = []
    @ViewBuilder let trailing: Trailing
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: symbol).font(.system(size: list ? 13 : 17, weight: .medium)).foregroundStyle(.white)
                .frame(width: list ? 26 : 38, height: list ? 26 : 38)
                .background(color, in: RoundedRectangle(cornerRadius: list ? 6 : 9))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            if hovering { HStack(spacing: 8) { trailing }.buttonStyle(.borderless) }
            else if !tags.isEmpty {
                let visible = tags.prefix(list ? 5 : 2)
                VStack(alignment: .trailing, spacing: 3) {
                    if list { HStack(spacing: 4) { ForEach(visible, id: \.self) { TagChip(tag: $0) } } }
                    else { ForEach(visible, id: \.self) { TagChip(tag: $0) } }
                }.frame(maxWidth: list ? 400 : 84, alignment: .trailing)
            }
        }
        .padding(.horizontal, 11).padding(.vertical, list ? 5 : 10)
        .background(.primary.opacity(hovering ? 0.1 : 0.06), in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.tint, lineWidth: selected || targeted ? 2 : 0))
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

private struct Breadcrumb: View {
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
                else { Button(title) { path = target }.buttonStyle(.link) }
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
        Card(title: GroupTree.name(path), detail: scope == .hosts ? "\(n) 台主機" : "\(n) 個片段",
             symbol: "square.grid.2x2.fill", color: UIColor(red: 0.05, green: 0.33, blue: 0.52), targeted: targeted) {
            Button { state.groupEdit = GroupEdit(scope: scope, action: .rename(path)) } label: { Image(systemName: "pencil") }
                .help("重新命名").accessibilityLabel("重新命名")
        }
        .onTapGesture { current = path; done() }
        .draggable(DragItems.encode(["g:" + path]))
        .modifier(GroupDrop(scope: scope, path: path, targeted: $targeted, done: done))
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .accessibilityAction { current = path }
        .contextMenu {
            Button("開啟") { current = path; done() }
            Button("新增子群組…") { state.groupEdit = GroupEdit(scope: scope, action: .create(parent: path, items: [])) }
            Button("重新命名…") { state.groupEdit = GroupEdit(scope: scope, action: .rename(path)) }
            MoveMenu(scope: scope, items: ["g:" + path], from: GroupTree.parent(path), done: done)
            Divider()
            Button("刪除群組…", role: .destructive) { dissolving = true }
        }
        .confirmationDialog("刪除群組「\(GroupTree.name(path))」?", isPresented: $dissolving) {
            Button("刪除群組", role: .destructive) { state.dissolve(path, scope: scope); done() }
        } message: { Text("只會移除群組。裡面的\(scope == .hosts ? "主機" : "片段")和子群組會移到上一層。") }
    }
}

private struct MoveMenu: View {
    @EnvironmentObject var state: AppState
    let scope: GroupScope, items: Set<String>, from: String
    let done: () -> Void

    var body: some View {
        Menu("移到群組") {
            if !from.isEmpty { Button("最上層") { go("") }; Divider() }
            // A group cannot go into itself.
            let moving = items.filter { $0.hasPrefix("g:") }.map { String($0.dropFirst(2)) }
            ForEach(state.tree(scope).paths.filter { p in p != from && !moving.contains { GroupTree.contains($0, p) } }, id: \.self) { p in
                Button(p.replacingOccurrences(of: "/", with: " › ")) { go(p) }
            }
            if moving.isEmpty {
                Divider()
                Button("新增群組…") { state.groupEdit = GroupEdit(scope: scope, action: .create(parent: from, items: items)); done() }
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
        case .rename: return "重新命名群組"
        case .create(let parent, _): return parent.isEmpty ? "新增群組" : "在「\(GroupTree.name(parent))」裡新增群組"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            TextField("名稱", text: $name).textFieldStyle(.roundedBorder).onSubmit(save)
            if case .create(_, let items) = edit.action, !items.isEmpty {
                Text("選取的 \(items.count) 個項目會移進去。").font(.callout).foregroundStyle(.secondary)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("儲存", action: save).keyboardShortcut(.defaultAction).disabled(name.trimmed.isEmpty)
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
            TextField("群組", text: $path, prompt: Text("選填,例如 kafka/qa"))
            if !state.tree(scope).paths.isEmpty {
                Menu {
                    Button("最上層") { path = "" }
                    ForEach(state.tree(scope).paths, id: \.self) { p in Button(p) { path = p } }
                } label: { Image(systemName: "chevron.up.chevron.down") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("選擇群組")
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
                TextField("搜尋主機,或貼上 ssh、gcloud、aws 連線指令", text: $query)
                    .textFieldStyle(.plain).focused($searching)
                    .onSubmit { connect(q, shown) }
                    .onKeyPress(.escape) { query = ""; return .handled }
                Button("連線") { connect(q, shown) }.disabled(!canConnect(q, shown))
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
            .padding(.horizontal, 16).padding(.top, 12)
            PageBar {
                Menu {
                    Button("新增群組…") { state.groupEdit = GroupEdit(scope: .hosts, action: .create(parent: state.hostGroup, items: [])) }
                    Divider()
                    Button("從 Google Cloud 匯入…") { state.showGCloudImport = true }
                    Button("從 AWS 匯入…") { state.showAWSImport = true }
                    Button("重新讀取 SSH config") { state.reloadSSHConfig() }
                } label: { Label("新增主機", systemImage: "plus") } primaryAction: { state.newHost() }.fixedSize()
                Button { state.groupEdit = GroupEdit(scope: .hosts, action: .create(parent: state.hostGroup, items: [])) } label: { Label("新增群組", systemImage: "folder.badge.plus") }
                Button { state.openLocal() } label: { Label("本機終端", systemImage: "terminal") }
                Spacer()
                if !selection.isEmpty { Text("已選 \(selection.count) 台").foregroundStyle(.secondary) }
                LayoutToggle()
            }
            if !state.allTags.isEmpty { TagBar(chosen: $tags) }
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if !state.hostGroup.isEmpty, !filtering { Breadcrumb(scope: .hosts, root: "所有主機", path: $state.hostGroup) { selection = [] } }
                    if !groups.isEmpty {
                        CardGrid(title: "群組") {
                            ForEach(groups, id: \.self) { GroupCard(scope: .hosts, path: $0, current: $state.hostGroup) { selection = [] } }
                        }
                    }
                    if !shown.isEmpty {
                        CardGrid(title: "主機") { ForEach(shown) { card($0, showsGroup: filtering) } }
                    } else if filtering {
                        Text(isCommand(q) ? "按 Enter 執行這條指令" : "找不到符合的主機").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(40)
                    } else if groups.isEmpty {
                        Text(state.hostGroup.isEmpty ? "新增主機、從雲端匯入,\n或在上方直接貼上連線指令。" : "這個群組還是空的。\n把主機拖到群組上,或在主機上按右鍵選「移到群組」。")
                            .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(40)
                    }
                }
                .padding(18).frame(maxWidth: .infinity, alignment: .topLeading)
                .background { UIColor.clear.contentShape(Rectangle()).onTapGesture { selection = [] } }
            }
        }
        .onChange(of: state.hostGroup) { selection = [] }
        .onChange(of: state.allTags) { tags.formIntersection(state.allTags) }
        .onChange(of: state.searchRequest) { searching = true }
        .confirmationDialog(deleting.count == 1 ? "刪除「\(deleting[0].displayName)」?" : "刪除 \(deleting.count) 台主機?",
                            isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } })) {
            Button("刪除", role: .destructive) { deleting.forEach(state.delete); selection = [] }
        } message: { Text("只會移除 Bolt 裡的設定,不影響遠端機器。") }
    }

    private func isCommand(_ q: String) -> Bool { q.contains(" ") }
    /// Enter must never guess between several machines.
    private func canConnect(_ q: String, _ shown: [VaultHost]) -> Bool { !q.isEmpty && (shown.count == 1 || (shown.isEmpty && isCommand(q))) }

    private func connect(_ q: String, _ shown: [VaultHost]) {
        guard canConnect(q, shown) else { return }
        query = ""
        state.open(shown.first?.host ?? .typed(q))
    }

    private func card(_ v: VaultHost, showsGroup: Bool) -> some View {
        // Acting on a selected card acts on the whole selection.
        let ids = selection.contains(v.id) ? selection : [v.id]
        let targets = ids.count == 1 ? [v] : state.vaultHosts.filter { ids.contains($0.id) }
        let saved = targets.filter { $0.source == .saved }.map(\.host)
        let place = showsGroup && !v.host.group.isEmpty ? v.host.group.replacingOccurrences(of: "/", with: " › ") : ""
        return Card(title: v.host.displayName, detail: [place, v.detail].filter { !$0.isEmpty }.joined(separator: " · "),
                    symbol: v.host.kind.symbol, color: v.host.kind.color, selected: selection.contains(v.id), tags: v.host.tags) {
            if v.source == .saved {
                Button { state.editing = v.host } label: { Image(systemName: "pencil") }.help("編輯").accessibilityLabel("編輯")
            }
            Button { state.open(v.host) } label: { Image(systemName: "arrow.right.circle.fill") }.help("連線").accessibilityLabel("連線")
        }
        .onTapGesture(count: 2) { state.open(v.host) }
        .simultaneousGesture(TapGesture().onEnded {
            if NSEvent.modifierFlags.contains(.command) { selection.formSymmetricDifference([v.id]) } else { selection = [v.id] }
        })
        .draggable(DragItems.encode(ids))
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .accessibilityAction { state.open(v.host) }
        .contextMenu {
            Button(targets.count == 1 ? "連線" : "連線 \(targets.count) 台") { targets.forEach { state.open($0.host) } }
            if targets.count == 1 {
                if v.source == .saved {
                    Button("編輯…") { state.editing = v.host }
                    Button("複製一份…") { var c = v.host; c.id = UUID(); c.name = c.displayName + " 副本"; state.editing = c }
                } else {
                    Button("另存為主機…") { state.editing = v.host }
                }
            }
            MoveMenu(scope: .hosts, items: ids, from: v.host.group) { selection = [] }
            TagMenu(items: ids, hosts: targets.map(\.host))
            if saved.count == targets.count {
                Divider()
                Button(saved.count == 1 ? "刪除…" : "刪除 \(saved.count) 台…", role: .destructive) { deleting = saved }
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
                Button { state.editingSnippet = Snippet(group: state.snippetGroup) } label: { Label("新增片段", systemImage: "plus") }
                Button { state.groupEdit = GroupEdit(scope: .snippets, action: .create(parent: state.snippetGroup, items: [])) } label: { Label("新增群組", systemImage: "folder.badge.plus") }
                Spacer()
                TextField("搜尋片段", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 200)
                LayoutToggle()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if !state.snippetGroup.isEmpty, q.isEmpty { Breadcrumb(scope: .snippets, root: "所有片段", path: $state.snippetGroup) { selection = [] } }
                    if !groups.isEmpty {
                        CardGrid(title: "群組") {
                            ForEach(groups, id: \.self) { GroupCard(scope: .snippets, path: $0, current: $state.snippetGroup) { selection = [] } }
                        }
                    }
                    if !shown.isEmpty { CardGrid(title: "Snippets") { ForEach(shown) { card($0) } } }
                    else if groups.isEmpty || !q.isEmpty {
                        Text(q.isEmpty ? "把常用指令存成片段,一鍵送進終端。" : "找不到符合的片段").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(40)
                    }
                }
                .padding(18).frame(maxWidth: .infinity, alignment: .topLeading)
                .background { UIColor.clear.contentShape(Rectangle()).onTapGesture { selection = [] } }
            }
        }
        .onChange(of: state.snippetGroup) { selection = [] }
        .confirmationDialog("刪除「\(deleting?.displayName ?? "")」?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("刪除", role: .destructive) { if let s = deleting { state.delete(s) } }
        }
    }

    private func card(_ s: Snippet) -> some View {
        let id = "n:" + s.id.uuidString, ids = selection.contains(id) ? selection : [id]
        return Card(title: s.displayName, detail: s.command.replacingOccurrences(of: "\n", with: " ⏎ "), symbol: "curlybraces",
                    color: UIColor(red: 0.05, green: 0.33, blue: 0.52), selected: selection.contains(id)) {
            Button { state.editingSnippet = s } label: { Image(systemName: "pencil") }.help("編輯").accessibilityLabel("編輯")
        }
        .onTapGesture(count: 2) { state.editingSnippet = s }
        .simultaneousGesture(TapGesture().onEnded {
            if NSEvent.modifierFlags.contains(.command) { selection.formSymmetricDifference([id]) } else { selection = [id] }
        })
        .draggable(DragItems.encode(ids))
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .accessibilityAction { state.editingSnippet = s }
        .contextMenu {
            Menu("執行於") {
                ForEach(state.tabs.filter { $0.focusedSession?.isLive == true }) { t in
                    Button(t.focusedSession?.host.displayName ?? "") { state.run(s, in: t) }
                }
            }.disabled(!state.tabs.contains { $0.focusedSession?.isLive == true })
            Button("編輯…") { state.editingSnippet = s }
            MoveMenu(scope: .snippets, items: ids, from: s.group) { selection = [] }
            Divider()
            Button("刪除…", role: .destructive) { deleting = s }
        }
    }
}

// MARK: Forwards, scripts and logs

private struct ForwardsPage: View {
    @EnvironmentObject var state: AppState
    @State private var deleting: Forward?

    var body: some View {
        VStack(spacing: 0) {
            PageBar { Button { state.editingForward = Forward() } label: { Label("新增轉發", systemImage: "plus") }; Spacer() }
            ScrollView {
                if state.forwards.isEmpty {
                    Text("把遠端的服務接到這台電腦,例如資料庫或內部網頁。").foregroundStyle(.secondary).padding(58)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 12, alignment: .top)], spacing: 12) {
                        ForEach(state.forwards) { f in
                            ForwardRow(forward: f, session: state.tunnels[f.id]).padding(12)
                                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 11))
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) { state.editingForward = f }
                                .contextMenu {
                                    Button("編輯…") { state.editingForward = f }
                                    Button("刪除…", role: .destructive) { deleting = f }
                                }
                        }
                    }.padding(18)
                }
            }.frame(maxWidth: .infinity)
        }
        .confirmationDialog("刪除「\(deleting?.displayName ?? "")」?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("刪除", role: .destructive) { if let f = deleting { state.delete(f) } }
        } message: { Text("如果正在轉發,會一併停止。") }
    }
}

private struct ScriptsPage: View {
    @EnvironmentObject var state: AppState
    @State private var deleting: String?

    var body: some View {
        VStack(spacing: 0) {
            PageBar { Button { state.newScript() } label: { Label("新增腳本", systemImage: "plus") }; Spacer(); LayoutToggle() }
            ScrollView {
                if state.scripts.isEmpty {
                    Text("用 Python、Shell 或 JavaScript 自動登入、等待輸出再送指令。").foregroundStyle(.secondary).padding(58)
                } else {
                    CardGrid(title: "") {
                        ForEach(state.scripts, id: \.self) { name in
                            Card(title: (name as NSString).deletingPathExtension, detail: ScriptLanguage(name: name).label, symbol: "applescript",
                                 color: UIColor(red: 0.42, green: 0.36, blue: 0.66)) {
                                Button { state.editScript(name) } label: { Image(systemName: "pencil") }.help("編輯").accessibilityLabel("編輯")
                            }
                            .onTapGesture(count: 2) { state.editScript(name) }
                            .contextMenu {
                                Button("編輯…") { state.editScript(name) }
                                Button("用預設程式開啟") { state.openScriptFile(name) }
                                Divider()
                                Button("丟到垃圾桶…", role: .destructive) { deleting = name }
                            }
                        }
                    }.padding(18)
                }
            }.frame(maxWidth: .infinity)
        }
        .onAppear { state.reloadScripts() }
        .confirmationDialog("把「\(deleting ?? "")」丟到垃圾桶?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("丟到垃圾桶", role: .destructive) { if let d = deleting { state.trashScript(d) } }
        } message: { Text("設定為登入時執行這個腳本的主機會顯示錯誤。") }
    }
}

private struct LogsPage: View {
    @EnvironmentObject var state: AppState
    @State private var logs: [Recorder.Log] = []

    var body: some View {
        VStack(spacing: 0) {
            PageBar {
                Button { state.openLogFolder() } label: { Label("開啟資料夾", systemImage: "folder") }
                Toggle("自動記錄新連線", isOn: state.$recordNewSessions).toggleStyle(.checkbox)
                Spacer()
            }
            if logs.isEmpty {
                Text("還沒有連線紀錄。\n連線後按 ⌘⇧L 開始記錄。").multilineTextAlignment(.center).foregroundStyle(.secondary).padding(58)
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
                        Button("開啟") { NSWorkspace.shared.open(log.url) }
                        Button("在 Finder 顯示") { NSWorkspace.shared.activateFileViewerSelecting([log.url]) }
                    }
                }.scrollContentBackground(.hidden)
            }
        }
        .onAppear { logs = Recorder.logs() }
    }
}
