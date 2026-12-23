import SwiftUI

typealias UIColor = SwiftUI.Color

struct MainView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        NavigationSplitView {
            Sidebar().navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 400)
        } detail: {
            VStack(spacing: 0) {
                if state.tabs.count > 0 { TabStrip() }
                if let i = state.currentIndex {
                    PaneView(pane: state.tabs[i].root, focused: state.tabs[i].focused, multiple: state.tabs[i].root.sessions.count > 1)
                } else {
                    EmptyState()
                }
            }
            .background(UIColor(nsColor: Theme.background))
            .navigationTitle(state.currentSession?.host.displayName ?? "Bolt")
            .toolbar {
                ToolbarItemGroup {
                    Button { state.showPalette = true } label: { Label("快速連線", systemImage: "magnifyingglass") }.help("快速連線 ⌘K")
                    Button { state.openLocal() } label: { Label("本機終端", systemImage: "terminal") }.help("本機終端 ⌘T")
                    Button { state.split(vertical: true) } label: { Label("分割", systemImage: "rectangle.split.2x1") }
                        .help("向右分割 ⌘D").disabled(state.tabs.isEmpty)
                    Button { state.showTools.toggle() } label: { Label("工具", systemImage: "sidebar.right") }.help("Snippets、腳本、轉發與檔案")
                }
            }
        }
        .inspector(isPresented: $state.showTools) {
            ToolsPanel().inspectorColumnWidth(min: 240, ideal: 290, max: 420)
        }
        .sheet(item: $state.editingSnippet) { SnippetEditor(snippet: $0) }
        .sheet(item: $state.editingScript) { ScriptEditor(script: $0) }
        .sheet(item: $state.editingForward) { ForwardEditor(forward: $0) }
        .sheet(item: $state.shownTunnel) { TunnelTerminal(session: $0) }
        .overlay { if state.showPalette { Palette() } }
        .sheet(item: $state.editing) { HostEditor(host: $0) }
        .sheet(isPresented: $state.showGCloudImport) { GCloudImport() }
        .sheet(isPresented: $state.showAWSImport) { AWSImport() }
        .alert("發生問題", isPresented: Binding(get: { state.errorMessage != nil }, set: { if !$0 { state.errorMessage = nil } })) {
            Button("好") {}
        } message: { Text(state.errorMessage ?? "") }
    }
}

// MARK: Sidebar

struct Sidebar: View {
    @EnvironmentObject var state: AppState
    @State private var query = ""
    @State private var deleting: Host?

    var body: some View {
        List {
            ForEach(state.groups, id: \.name) { group in
                let shown = query.isEmpty ? group.hosts : group.hosts.filter { $0.matches(query) }
                if !shown.isEmpty {
                    Section(group.name.isEmpty ? "主機" : group.name) {
                        ForEach(shown) { host in
                            HostRow(host: host).contextMenu {
                                Button("連線") { state.open(host) }
                                Button("編輯…") { state.editing = host }
                                Button("複製一份…") { var c = host; c.id = UUID(); c.name += " 副本"; state.editing = c }
                                Divider()
                                Button("刪除…", role: .destructive) { deleting = host }
                            }
                        }
                    }
                }
            }
            let entries = state.sshEntries.map(state.host(for:)).filter { query.isEmpty || $0.matches(query) }
            if !entries.isEmpty {
                Section("~/.ssh/config") {
                    ForEach(entries, id: \.address) { host in
                        HostRow(host: host, detail: detail(host.address)).contextMenu {
                            Button("連線") { state.open(host) }
                            Button("另存為主機…") { state.editing = host }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $query, placement: .sidebar, prompt: "搜尋主機")
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button { state.editing = Host() } label: { Label("新增主機", systemImage: "plus") }
                Spacer()
                Menu {
                    Button("Google Cloud…") { state.showGCloudImport = true }
                    Button("AWS…") { state.showAWSImport = true }
                } label: { Label("匯入", systemImage: "cloud") }.menuStyle(.borderlessButton).fixedSize()
            }
            .buttonStyle(.borderless).padding(10).background(.bar)
        }
        .confirmationDialog("刪除「\(deleting?.displayName ?? "")」?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("刪除", role: .destructive) { if let h = deleting { state.delete(h) } }
        } message: { Text("只會移除 Bolt 裡的設定,不影響遠端機器。") }
    }

    private func detail(_ alias: String) -> String {
        guard let e = state.sshEntries.first(where: { $0.alias == alias }) else { return "" }
        // With a ProxyCommand, HostName is often a placeholder and would only mislead.
        if e.hasProxyCommand { return "ProxyCommand" }
        return (e.user.isEmpty ? "" : e.user + "@") + e.hostName
    }
}

struct HostRow: View {
    @EnvironmentObject var state: AppState
    let host: Host
    var detail: String?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: host.kind.symbol).foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(host.displayName).lineLimit(1)
                let sub = detail ?? host.subtitle
                if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            if hovering {
                Button { state.open(host) } label: { Image(systemName: "arrow.right.circle.fill") }
                    .buttonStyle(.borderless).help("連線")
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { state.open(host) }
        .accessibilityElement(children: .combine)
        .accessibilityAction { state.open(host) }
    }
}

// MARK: Tabs

struct TabStrip: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(state.tabs) { tab in
                    if let s = tab.focusedSession {
                        TabItem(session: s, count: tab.root.sessions.count, selected: tab.id == state.selectedTab,
                                select: { state.selectedTab = tab.id; state.focusTerminal() },
                                close: { state.closeTab(tab.id) })
                    }
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
        }
        .background(.black.opacity(Theme.current.isLight ? 0.06 : 0.25))
    }
}

struct TabItem: View {
    @ObservedObject var session: Session
    let count: Int, selected: Bool
    let select: () -> Void, close: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(session.isLive ? UIColor.green : .secondary).frame(width: 6, height: 6)
            if session.recorder != nil {
                Image(systemName: "record.circle").foregroundStyle(.red).help("正在記錄").accessibilityLabel("正在記錄")
            }
            Text(session.host.displayName).lineLimit(1).frame(maxWidth: 180)
            if count > 1 { Text("\(count)").font(.caption2).foregroundStyle(.secondary) }
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(.borderless).help("關閉分頁").accessibilityLabel("關閉分頁")
        }
        .font(.callout)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(selected ? UIColor.primary.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .foregroundStyle(selected ? .primary : .secondary)
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .help(session.title)
        .contextMenu {
            Button(session.recorder == nil ? "開始記錄" : "停止記錄") { session.setRecording(session.recorder == nil) }
            if let url = session.recorder?.url {
                Button("在 Finder 顯示紀錄") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            Divider()
            Button("關閉分頁", action: close)
        }
    }
}

// MARK: Panes

struct PaneView: View {
    let pane: Pane, focused: UUID, multiple: Bool

    var body: some View {
        switch pane {
        case .leaf(let s):
            SessionView(session: s, dimmed: multiple && s.id != focused).id(s.id)
        case .split(_, let vertical, let a, let b):
            if vertical {
                HSplitView { child(a); child(b) }
            } else {
                VSplitView { child(a); child(b) }
            }
        }
    }

    private func child(_ p: Pane) -> some View {
        PaneView(pane: p, focused: focused, multiple: multiple)
            .frame(minWidth: 120, maxWidth: .infinity, minHeight: 80, maxHeight: .infinity)
    }
}

struct SessionView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var session: Session
    let dimmed: Bool

    var body: some View {
        VStack(spacing: 0) {
            TerminalHost(view: session.view)
                .padding(.leading, 8).padding(.top, 6)
                .opacity(dimmed ? 0.6 : 1)
            ScriptBar(session: session)
            if case .ended(let reason) = session.state {
                HStack {
                    Text(reason).lineLimit(3).help("在終端按 Enter 也能重新連線")
                    Spacer(minLength: 4)
                    Button("重新連線") { session.start(); state.focusTerminal() }
                    Button("關閉") { state.close(session) }
                }
                .font(.callout).padding(10).background(.primary.opacity(0.08))
            }
        }
        .background(UIColor(nsColor: Theme.background))
    }
}

/// Hosts the session's long-lived view, so switching tabs never rebuilds a terminal.
struct TerminalHost: NSViewRepresentable {
    let view: BoltTerminalView

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        if view.superview !== container { attach(to: container) }
    }

    private func attach(to container: NSView) {
        container.subviews.forEach { $0.removeFromSuperview() }
        view.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }
}

struct EmptyState: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "bolt.fill").font(.system(size: 36)).foregroundStyle(.tint)
            Text("選一台主機,或直接貼上連線指令").font(.title3)
            Button("快速連線 ⌘K") { state.showPalette = true }.controlSize(.large).buttonStyle(.borderedProminent)
            HStack {
                Button("新增主機") { state.editing = Host() }
                Button("匯入 GCP") { state.showGCloudImport = true }
                Button("匯入 AWS") { state.showAWSImport = true }
                Button("本機終端 ⌘T") { state.openLocal() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
