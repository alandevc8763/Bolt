import SwiftUI

/// The terminal below the two columns. It is an ordinary tab, shown there instead of on its own,
/// so nothing is interrupted when it moves.
extension AppState {
    private func host(at i: Int) -> Host? {
        switch dual.sides[i] { case .host(let h, _), .setup(let h): return h; default: return nil }
    }

    /// The column whose host the terminal belongs to: the right one, unless only the left one is a host or it was chosen.
    var dualTerminalSide: Int? { [dualTerminalChoice, 1 - dualTerminalChoice].first { host(at: $0) != nil } }
    var dualTerminalHost: Host? { dualTerminalSide.flatMap(host(at:)) }

    private func belongs(_ s: Session, to side: DualFiles.Side) -> Bool {
        switch side {
        case .host(let h, _) where h.kind == .aws, .setup(let h): return s.host.kind == .aws && Self.awsKey(s.host) == Self.awsKey(h)
        case .host(_, let launch): return fileTarget(s.host)?.launch == launch
        default: return false
        }
    }

    /// An open terminal on that host: the one shown before, or else one that is still connected.
    var dualTerminalIndex: Int? {
        guard let side = dualTerminalSide.map({ dual.sides[$0] }) else { return nil }
        let all = tabs.indices.filter { tabs[$0].root.sessions.contains { belongs($0, to: side) } }
        return all.first { tabs[$0].id == dualTerminalTab } ?? all.first { tabs[$0].root.sessions.contains { $0.isLive && belongs($0, to: side) } } ?? all.first
    }

    /// Another host is shown, or the terminal was uncovered. One that has to be opened waits until the
    /// files are connected, so that a new host key is asked about only once.
    func attachDualTerminal() {
        objectWillChange.send() // `dual` is an object of its own
        dualTerminalWanted = dualTerminalIndex == nil
        guard let i = dualTerminalIndex, let side = dualTerminalSide.map({ dual.sides[$0] }) else { return }
        dualTerminalTab = tabs[i].id
        if let s = tabs[i].focusedSession, !belongs(s, to: side), let own = tabs[i].root.sessions.first(where: { belongs($0, to: side) }) { focus(own.id, inTab: i) }
    }

    func openDualTerminal(focus: Bool) {
        guard let host = dualTerminalHost else { return }
        dualTerminalWanted = false
        dualTerminalTab = appendInBackground(current(host))
        if focus { focusTerminal() }
    }

    func toggleDualTerminal() {
        guard showsDual, dualTerminalHost != nil else { return }
        dualTerminalShown.toggle()
        if dualTerminalShown { attachDualTerminal(); focusTerminal() }
    }

    func chooseDualTerminal(_ side: Int) {
        dualTerminalChoice = side
        attachDualTerminal()
        focusTerminal()
    }
}

/// The bar that names the terminal, resizes it and folds it away, and the terminal itself.
struct DualTerminal: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var dual: DualFiles
    let host: Host, total: Double
    @AppStorage("dualTerminalRatio") private var ratio = 0.38
    @State private var start: Double?

    private var height: Double { max(90, min(total * ratio, total - 230)) }

    var body: some View {
        VStack(spacing: 0) {
            bar
            if state.dualTerminalShown { content.frame(height: height) }
        }
    }

    private var bar: some View {
        HStack(spacing: 6) {
            Button { state.toggleDualTerminal() } label: {
                HStack(spacing: 7) {
                    Image(systemName: state.dualTerminalShown ? "chevron.down" : "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 12)
                    Text(L("Terminal", "終端")).fontWeight(.medium)
                    if !bothHosts { name(host).foregroundStyle(.secondary) }
                }.frame(maxHeight: .infinity).contentShape(Rectangle())
            }.buttonStyle(.plain).help(state.dualTerminalShown ? L("Hide the terminal ⌃`", "收合終端 ⌃`") : L("Show the terminal ⌃`", "展開終端 ⌃`"))
            if bothHosts {
                Segments(values: [0, 1], label: { label($0) }, selection: Binding(get: { state.dualTerminalSide ?? 1 }, set: { state.chooseDualTerminal($0) })).frame(maxWidth: 300)
            }
            Spacer(minLength: 8)
            if state.dualTerminalShown, let i = state.dualTerminalIndex {
                Button { state.selectTab(i) } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }.buttonStyle(IconButton())
                    .help(L("Show the terminal on its own", "單獨顯示終端")).accessibilityLabel(L("Show the terminal on its own", "單獨顯示終端"))
            }
        }
        .font(.callout).padding(.horizontal, 12).frame(height: 32)
        .background(Style.panel)
        .overlay(alignment: .top) { Divider() }
        .overlay(alignment: .top) { if state.dualTerminalShown { handle } }
    }

    private var bothHosts: Bool { !dual.sides.contains(.mac) && !dual.sides.contains(.none) }

    private func label(_ i: Int) -> String {
        switch dual.sides[i] { case .host(let h, _), .setup(let h): return h.shortName; default: return "" }
    }

    private func name(_ h: Host) -> some View { Text(h.shortName).lineLimit(1) }

    private var handle: some View {
        UIColor.clear.frame(height: 9).contentShape(Rectangle()).offset(y: -4)
            .onHover { $0 ? NSCursor.resizeUpDown.push() : NSCursor.pop() }
            .gesture(DragGesture(coordinateSpace: .global)
                .onChanged { g in
                    let from = start ?? height
                    start = from
                    ratio = min(0.85, max(0.1, (from - g.translation.height) / max(1, total)))
                }
                .onEnded { _ in start = nil })
    }

    @ViewBuilder private var content: some View {
        if let i = state.dualTerminalIndex {
            VStack(spacing: 0) {
                if state.tabs[i].syncInput { SyncBar(count: state.tabs[i].root.sessions.filter(\.isLive).count) }
                PaneView(pane: state.tabs[i].root, focused: state.tabs[i].focused, multiple: state.tabs[i].root.sessions.count > 1, sync: state.tabs[i].syncInput)
            }
        } else {
            let browser = state.dualTerminalSide.flatMap { dual.sides[$0].launch }.flatMap { state.browsers[$0] }
            VStack(spacing: 10) {
                Button(L("Open Terminal", "開啟終端")) { state.openDualTerminal(focus: true) }.buttonStyle(QuietButton())
                Text(L("Connects to \(host.shortName)", "連線到 \(host.shortName)")).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { if let browser, state.dualTerminalWanted { OpenWhenReady(browser: browser).id(ObjectIdentifier(browser)) } }
        }
    }
}

private struct OpenWhenReady: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var browser: FileBrowser
    var body: some View {
        UIColor.clear.onAppear(perform: check).onChange(of: browser.state) { check() }
    }
    private func check() {
        // After this update, because it changes what is shown. The cursor stays where it is.
        if browser.state == .ready { DispatchQueue.main.async { if state.showsDual, state.dualTerminalWanted, state.dualTerminalIndex == nil { state.openDualTerminal(focus: false) } } }
    }
}
