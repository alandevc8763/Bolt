import SwiftUI

typealias UIColor = SwiftUI.Color

struct MainView: View {
    @EnvironmentObject var state: AppState
    @AppStorage("toolsWidth") private var toolsWidth = 290.0

    var body: some View {
        VStack(spacing: 0) {
            TabStrip()
            Divider()
            if state.showsDual {
                DualFilesView(dual: state.dual)
            } else if let i = state.currentIndex {
                if state.tabs[i].syncInput { SyncBar(count: state.tabs[i].root.sessions.filter(\.isLive).count) }
                HStack(spacing: 0) {
                    PaneView(pane: state.tabs[i].root, focused: state.tabs[i].focused, multiple: state.tabs[i].root.sessions.count > 1, sync: state.tabs[i].syncInput)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if state.showTools {
                        PanelDivider(width: $toolsWidth)
                        ToolsPanel().scrollContentBackground(.hidden).background(Style.panel).frame(width: max(270, toolsWidth))
                    }
                }
            } else {
                VaultView()
            }
        }
        .background(UIColor(nsColor: Theme.background))
        .ignoresSafeArea(edges: .top)
        .sheet(item: $state.editingSnippet) { SnippetEditor(snippet: $0) }
        .sheet(item: $state.editingScript) { ScriptEditor(script: $0) }
        .sheet(item: $state.editingForward) { ForwardEditor(forward: $0) }
        .sheet(item: $state.workspaceEdit) { WorkspaceNameSheet(edit: $0) }
        .sheet(item: $state.copyRequest, onDismiss: { state.pruneBrowsers() }) { CopySheet(request: $0) }
        .sheet(item: $state.shownTunnel) { TunnelTerminal(session: $0) }
        .overlay { if state.showPalette { Palette() } }
        .sheet(item: $state.editing) { HostEditor(host: $0) }
        .sheet(isPresented: $state.showGCloudImport) { GCloudImport() }
        .sheet(isPresented: $state.showAWSImport) { AWSImport() }
        .alert(L("Something Went Wrong", "發生問題"), isPresented: Binding(get: { state.errorMessage != nil }, set: { if !$0 { state.errorMessage = nil } })) {
            Button(L("OK", "好")) {}
        } message: { Text(state.errorMessage ?? "") }
    }
}

// MARK: Tabs

/// The top of the window: the vault, the open connections, and actions for the current one.
struct TabStrip: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 6) {
            Button { state.showVault() } label: {
                Label { Text(L("Vault", "主機庫")) } icon: { Image(systemName: "square.grid.2x2.fill").foregroundStyle(state.showsVault ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)) }
                    .font(.callout.weight(.medium)).padding(.horizontal, 11).frame(height: 26)
                    .modifier(TabSurface(selected: state.showsVault, tint: nil))
            }
            .foregroundStyle(state.showsVault ? .primary : .secondary).help(L("Vault ⌘⇧K", "主機庫 ⌘⇧K"))
            if state.dualIsOpen { DualTabItem() }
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
            }.fixedSize(horizontal: state.tabs.count < 4, vertical: false)
            icon(L("Quick Connect ⌘K", "快速連線 ⌘K"), "plus") { state.showPalette = true }
            Spacer(minLength: 20)
            UpdateButton()
            if state.currentIndex != nil, !state.showsDual {
                if let host = state.currentSession?.host, state.fileSide(host) != nil {
                    let shown = state.showTools && state.toolsTab == .files
                    Button { state.toggleFiles() } label: {
                        Label(L("Files", "檔案"), systemImage: shown ? "folder.fill" : "folder").font(.callout.weight(.medium)).padding(.horizontal, 10).frame(height: 26)
                            .foregroundStyle(shown ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary)).modifier(TabSurface(selected: true, tint: nil))
                    }.help(L("Upload and download files on this host ⌘⇧E", "上傳、下載這台主機的檔案 ⌘⇧E"))
                }
                icon(L("Split Right ⌘D", "向右分割 ⌘D"), "rectangle.split.2x1") { state.split(vertical: true) }
                if state.canSync {
                    icon(L("Type in All Panes ⌥⌘I", "同步輸入到所有窗格 ⌥⌘I"), "keyboard.badge.ellipsis") { state.toggleSync() }
                }
                icon(L("Snippets, scripts, forwarding and files", "Snippets、腳本、轉發與檔案"), "sidebar.right") { state.showTools.toggle() }
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, 80).padding(.trailing, 12) // room for the window buttons
        .frame(height: 38)
        .background { WindowDrag() }
        .background(.black.opacity(Theme.current.isLight ? 0.05 : 0.28))
    }

    private func icon(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }.buttonStyle(IconButton())
            .help(title).accessibilityLabel(title)
    }
}

/// The background of a tab, shared by the vault and the connections.
struct TabSurface: ViewModifier {
    let selected: Bool, tint: UIColor?
    @State private var hovering = false
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Style.smallCorner)
        content
            .background(tint?.opacity(selected ? 0.5 : hovering ? 0.32 : 0.22) ?? Style.fill(hovering: hovering, selected: selected), in: shape)
            .overlay(shape.strokeBorder(selected ? Style.hairline : .clear))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }.animation(Style.feedback, value: hovering)
    }
}

/// Typing into several machines at once must be impossible to overlook.
struct SyncBar: View {
    @EnvironmentObject var state: AppState
    let count: Int
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "keyboard")
            Text(L("Everything you type goes to all \(plural(count, "pane"))", "你輸入的內容會同時送到 \(count) 個窗格")).fontWeight(.medium)
            Spacer()
            Button(L("Stop ⌥⌘I", "停止 ⌥⌘I")) { state.toggleSync() }
        }
        .font(.callout).padding(.horizontal, 12).padding(.vertical, 5)
        .foregroundStyle(.black).background(UIColor(red: 0.98, green: 0.70, blue: 0.20))
        .environment(\.colorScheme, .light)
    }
}

/// Lets the empty part of the tab strip act as the title bar.
private struct WindowDrag: NSViewRepresentable {
    final class Area: NSView {
        override func viewDidMoveToWindow() {
            // An empty toolbar makes the title bar as tall as the strip, which centers the window buttons.
            guard let window, window.toolbar == nil else { return }
            window.toolbar = NSToolbar()
            window.toolbarStyle = .unifiedCompact
            window.titlebarSeparatorStyle = .none
        }

        override func mouseDown(with event: NSEvent) {
            guard event.clickCount == 2 else { window?.performDrag(with: event); return }
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
            case "Minimize": window?.performMiniaturize(nil)
            case "None": break
            default: window?.performZoom(nil)
            }
        }
    }
    func makeNSView(context: Context) -> Area { Area() }
    func updateNSView(_ view: Area, context: Context) {}
}

private struct PanelDivider: View {
    @Binding var width: Double
    @State private var start: Double?

    var body: some View {
        Divider().overlay {
            UIColor.clear.frame(width: 9).contentShape(Rectangle())
                .onHover { $0 ? NSCursor.resizeLeftRight.push() : NSCursor.pop() }
                .gesture(DragGesture(coordinateSpace: .global)
                    .onChanged { g in
                        let from = start ?? width
                        start = from
                        width = min(480, max(270, from - g.translation.width))
                    }
                    .onEnded { _ in start = nil })
        }.zIndex(1)
    }
}

struct TabItem: View {
    @ObservedObject var session: Session
    let count: Int, selected: Bool
    let select: () -> Void, close: () -> Void
    @State private var hovering = false
    private var isWaiting: Bool { if case .waiting = session.state { return true }; return false }

    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(session.isLive ? UIColor.green : isWaiting ? .orange : .secondary).frame(width: 6, height: 6)
            if session.recorder != nil {
                Image(systemName: "record.circle").foregroundStyle(.red).help(L("Recording", "正在記錄")).accessibilityLabel(L("Recording", "正在記錄"))
            }
            Text(session.host.displayName).lineLimit(1).frame(maxWidth: 180)
            if count > 1 { Text("\(count)").font(.caption2).foregroundStyle(.secondary) }
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                .buttonStyle(IconButton(size: 17)).opacity(hovering || selected ? 1 : 0).help(L("Close Tab", "關閉分頁")).accessibilityLabel(L("Close Tab", "關閉分頁"))
        }
        .font(.callout)
        .padding(.leading, 10).padding(.trailing, 5).frame(height: 26)
        .foregroundStyle(selected || session.tint != nil ? .primary : .secondary)
        .modifier(TabSurface(selected: selected, tint: session.tint?.color))
        .onHover { hovering = $0 }
        .onTapGesture(perform: select)
        .help(session.title)
        .contextMenu {
            Button(session.recorder == nil ? L("Start Recording", "開始記錄") : L("Stop Recording", "停止記錄")) { session.setRecording(session.recorder == nil) }
            if let url = session.recorder?.url {
                Button(L("Show Log in Finder", "在 Finder 顯示紀錄")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            Divider()
            Button(L("Close Tab", "關閉分頁"), action: close)
        }
    }
}

// MARK: Panes

struct PaneView: View {
    @EnvironmentObject var state: AppState
    let pane: Pane, focused: UUID, multiple: Bool, sync: Bool

    var body: some View {
        switch pane {
        case .leaf(let s):
            SessionView(session: s, dimmed: multiple && !sync && s.id != focused, sync: sync).id(s.id)
        case .split(let id, let vertical, let ratio, let a, let b):
            SplitPane(vertical: vertical, ratio: ratio) { state.resize(id, to: $0) } first: { child(a) } second: { child(b) }.id(id)
        }
    }

    private func child(_ p: Pane) -> AnyView { AnyView(PaneView(pane: p, focused: focused, multiple: multiple, sync: sync)) }
}

struct SessionView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var session: Session
    let dimmed: Bool, sync: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let c = session.tint { c.color.frame(height: 3) }
            TerminalHost(view: session.view)
                .padding(.leading, 8).padding(.top, 6)
                .opacity(dimmed ? 0.6 : 1)
            ScriptBar(session: session)
            if case .ended(let reason) = session.state {
                HStack {
                    Text(reason).lineLimit(3)
                    Spacer(minLength: 4)
                    Button(L("Reconnect ⏎", "重新連線 ⏎")) { session.start(); state.focusTerminal() }
                    Button(L("Close ⌘W", "關閉 ⌘W")) { state.close(session) }
                }
                .font(.callout).padding(.horizontal, 14).padding(.vertical, 9).background(.primary.opacity(0.06)).overlay(alignment: .top) { Divider() }
            } else if case .waiting(let reason) = session.state {
                HStack {
                    Image(systemName: "arrow.clockwise").foregroundStyle(.orange)
                    Text(reason).lineLimit(3)
                    Spacer(minLength: 4)
                    Button(L("Reconnect Now ⏎", "立即重連 ⏎")) { session.start(); state.focusTerminal() }
                    Button(L("Stop", "停止")) { session.stopWaiting(); state.focusTerminal() }
                }
                .font(.callout).padding(.horizontal, 14).padding(.vertical, 9).background(.primary.opacity(0.06)).overlay(alignment: .top) { Divider() }
            }
        }
        .background(UIColor(nsColor: Theme.background(session.tint)))
        .overlay { if sync, session.state == .running { Rectangle().strokeBorder(UIColor(red: 0.98, green: 0.70, blue: 0.20), lineWidth: 2).allowsHitTesting(false) } }
    }
}

/// Hosts the session's long-lived view, so switching tabs never rebuilds a terminal.
struct TerminalHost: NSViewRepresentable {
    let view: BoltTerminalView

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        view.container = container
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        // The place it just left may be updated once more, and must not take it back.
        if view.superview !== container, view.container == nil || view.container === container { attach(to: container) }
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
