import SwiftUI

typealias UIColor = SwiftUI.Color

struct MainView: View {
    @EnvironmentObject var state: AppState
    @AppStorage("toolsWidth") private var toolsWidth = 290.0

    var body: some View {
        VStack(spacing: 0) {
            TabStrip()
            Divider()
            if let i = state.currentIndex {
                HStack(spacing: 0) {
                    PaneView(pane: state.tabs[i].root, focused: state.tabs[i].focused, multiple: state.tabs[i].root.sessions.count > 1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if state.showTools {
                        PanelDivider(width: $toolsWidth)
                        ToolsPanel().scrollContentBackground(.hidden).background(.primary.opacity(0.05)).frame(width: toolsWidth)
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
                Label(L("Vault", "主機庫"), systemImage: "square.grid.2x2.fill").padding(.horizontal, 12).padding(.vertical, 5)
                    .background(state.showsVault ? UIColor.primary.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
            }
            .foregroundStyle(state.showsVault ? .primary : .secondary).help(L("Vault ⌘⇧K", "主機庫 ⌘⇧K"))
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
            if !state.showsVault {
                icon(L("Split Right ⌘D", "向右分割 ⌘D"), "rectangle.split.2x1") { state.split(vertical: true) }
                icon(L("Snippets, scripts, forwarding and files", "Snippets、腳本、轉發與檔案"), "sidebar.right") { state.showTools.toggle() }
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, 80).padding(.trailing, 12) // room for the window buttons
        .frame(height: 38)
        .background { WindowDrag() }
        .background(.black.opacity(Theme.current.isLight ? 0.06 : 0.25))
    }

    private func icon(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 28, height: 28).contentShape(Rectangle()) }
            .foregroundStyle(.secondary).help(title).accessibilityLabel(title)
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
                        width = min(480, max(240, from - g.translation.width))
                    }
                    .onEnded { _ in start = nil })
        }.zIndex(1)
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
                Image(systemName: "record.circle").foregroundStyle(.red).help(L("Recording", "正在記錄")).accessibilityLabel(L("Recording", "正在記錄"))
            }
            Text(session.host.displayName).lineLimit(1).frame(maxWidth: 180)
            if count > 1 { Text("\(count)").font(.caption2).foregroundStyle(.secondary) }
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(.borderless).help(L("Close Tab", "關閉分頁")).accessibilityLabel(L("Close Tab", "關閉分頁"))
        }
        .font(.callout)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(selected ? UIColor.primary.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .foregroundStyle(selected ? .primary : .secondary)
        .contentShape(Rectangle())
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
                    Text(reason).lineLimit(3).help(L("You can also press Enter in the terminal to reconnect", "在終端按 Enter 也能重新連線"))
                    Spacer(minLength: 4)
                    Button(L("Reconnect", "重新連線")) { session.start(); state.focusTerminal() }
                    Button(L("Close", "關閉")) { state.close(session) }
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
