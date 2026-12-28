import SwiftUI

/// Saving the open tabs under a new name, or renaming a workspace.
struct WorkspaceEdit: Identifiable {
    enum Action { case save, rename(Workspace) }
    let id = UUID()
    let action: Action
}

extension AppState {
    private func layout(_ pane: Pane) -> WorkspacePane {
        switch pane {
        case .leaf(let s): return .host(current(s.host))
        case .split(_, let vertical, let ratio, let a, let b): return .split(vertical: vertical, ratio: ratio, first: layout(a), second: layout(b))
        }
    }

    /// The host as it is now; a workspace may hold an older copy.
    func current(_ h: Host) -> Host {
        if let saved = hosts.first(where: { $0.id == h.id }) { return saved }
        return sshEntry(for: h).map(host(for:)) ?? h
    }

    var openLayout: (tabs: [WorkspacePane], selected: Int) { (tabs.map { layout($0.root) }, currentIndex ?? 0) }

    func open(_ w: Workspace) {
        let first = tabs.count
        func build(_ p: WorkspacePane) -> Pane {
            switch p {
            case .host(let h): return .leaf(makeSession(current(h)))
            case .split(let vertical, let ratio, let a, let b): return .split(id: UUID(), vertical: vertical, ratio: Workspace.ratio(ratio), first: build(a), second: build(b))
            }
        }
        append(w.tabs.map(build), selecting: first + min(max(0, w.selected), max(0, w.tabs.count - 1)))
    }

    func finish(_ edit: WorkspaceEdit, name: String) {
        switch edit.action {
        case .save:
            // The same name means the same workspace.
            var w = workspaces.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } ?? Workspace()
            w.name = name
            (w.tabs, w.selected) = openLayout
            upsert(w)
        case .rename(var w): w.name = name; upsert(w)
        }
    }
}

struct WorkspaceNameSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let edit: WorkspaceEdit
    @State private var name = ""

    var body: some View {
        let n = name.trimmed
        let taken = state.workspaces.first { $0.name.caseInsensitiveCompare(n) == .orderedSame }
        VStack(alignment: .leading, spacing: 12) {
            if case .rename(let w) = edit.action {
                Text(L("Rename Workspace", "重新命名工作區")).font(.headline)
                field.onAppear { name = w.name }
                if let taken, taken.id != w.id { Text(L("Another workspace has this name.", "已經有同名的工作區。")).font(.callout).foregroundStyle(.orange) }
                buttons(L("Rename", "重新命名"), disabled: n.isEmpty || (taken != nil && taken?.id != w.id), n)
            } else {
                Text(L("Save Workspace", "儲存工作區")).font(.headline)
                field
                Text(taken != nil ? L("This replaces the workspace “\(n)”.", "會取代現有的工作區「\(n)」。")
                     : L("Saves the \(plural(state.tabs.count, "open tab")) with splits and hosts. What is on the screen is not saved.", "儲存目前 \(state.tabs.count) 個分頁的分割方式和主機,不包含畫面上的內容。"))
                    .font(.callout).foregroundStyle(taken != nil ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).fixedSize(horizontal: false, vertical: true)
                buttons(taken != nil ? L("Replace", "取代") : L("Save", "儲存"), disabled: n.isEmpty, n)
            }
        }.padding(18).frame(width: 360)
    }

    private var field: some View { TextField(L("Name", "名稱"), text: $name).textFieldStyle(.roundedBorder) }

    private func buttons(_ title: String, disabled: Bool, _ n: String) -> some View {
        HStack {
            Spacer()
            Button(L("Cancel", "取消"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(QuietButton())
            Button(title) { state.finish(edit, name: n); dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(PrimaryButton()).disabled(disabled)
        }
    }
}

struct WorkspacesPage: View {
    @EnvironmentObject var state: AppState
    @State private var deleting: Workspace?
    @State private var updating: Workspace?

    var body: some View {
        VStack(spacing: 0) {
            PageBar {
                Button { state.workspaceEdit = WorkspaceEdit(action: .save) } label: { Label(L("Save Open Tabs", "儲存目前的分頁"), systemImage: "plus") }.buttonStyle(PrimaryButton()).disabled(state.tabs.isEmpty)
                Spacer()
                LayoutToggle()
            }
            ScrollView {
                if state.workspaces.isEmpty {
                    EmptyState(symbol: "rectangle.split.2x2", text: L("Open the hosts you use together, arrange them with splits,\nthen save them here to open them all at once.", "把常一起用的主機開好、分割好,\n存成工作區,下次一次全部打開。"))
                } else {
                    CardGrid(title: "") { ForEach(state.workspaces) { card($0) } }.padding(18)
                }
            }.frame(maxWidth: .infinity)
        }
        .confirmationDialog(L("Delete “\(deleting?.name ?? "")”?", "刪除「\(deleting?.name ?? "")」?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button(L("Delete", "刪除"), role: .destructive) { if let w = deleting { state.delete(w) } }
        } message: { Text(L("Hosts and open tabs are not affected.", "主機和開啟中的分頁不受影響。")) }
        .confirmationDialog(L("Replace the layout of “\(updating?.name ?? "")”?", "取代「\(updating?.name ?? "")」的配置?"), isPresented: Binding(get: { updating != nil }, set: { if !$0 { updating = nil } })) {
            Button(L("Replace", "取代")) { if var w = updating { (w.tabs, w.selected) = state.openLayout; state.upsert(w) } }
        } message: { Text(L("It will hold the tabs that are open now.", "會改成目前開啟的分頁。")) }
    }

    private func card(_ w: Workspace) -> some View {
        let names = w.hosts.map { state.current($0).displayName }
        return Card(title: w.name, detail: L("\(plural(w.tabs.count, "tab")) · ", "\(w.tabs.count) 個分頁 · ") + names.joined(separator: ", "), symbol: "rectangle.split.2x2.fill", color: UIColor(red: 0.20, green: 0.47, blue: 0.42)) {
            Button { state.open(w) } label: { Image(systemName: "arrow.right.circle.fill") }.help(L("Open", "開啟")).accessibilityLabel(L("Open", "開啟"))
        }
        .onTapGesture(count: 2) { state.open(w) }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityAction { state.open(w) }
        .contextMenu {
            Button(L("Open", "開啟")) { state.open(w) }
            Button(L("Update to Open Tabs…", "更新為目前的分頁…")) { updating = w }.disabled(state.tabs.isEmpty)
            Button(L("Rename…", "重新命名…")) { state.workspaceEdit = WorkspaceEdit(action: .rename(w)) }
            Divider()
            Button(L("Delete…", "刪除…"), role: .destructive) { deleting = w }
        }
    }
}

/// Two panes with a divider that can be dragged and whose position is remembered.
struct SplitPane<A: View, B: View>: View {
    let vertical: Bool, ratio: Double
    let change: (Double) -> Void
    @ViewBuilder let first: A
    @ViewBuilder let second: B
    @State private var start: Double?

    var body: some View {
        GeometryReader { g in
            let total = max(1, (vertical ? g.size.width : g.size.height) - 1)
            let least = min(vertical ? 120 : 80, total / 2)
            let size = min(total - least, max(least, total * ratio))
            let layout = vertical ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                first.frame(width: vertical ? size : nil, height: vertical ? nil : size)
                UIColor.primary.opacity(0.18).frame(width: vertical ? 1 : nil, height: vertical ? nil : 1).overlay {
                    UIColor.clear.frame(width: vertical ? 9 : nil, height: vertical ? nil : 9).contentShape(Rectangle())
                        .onHover { $0 ? (vertical ? NSCursor.resizeLeftRight : .resizeUpDown).push() : NSCursor.pop() }
                        .gesture(DragGesture(coordinateSpace: .global)
                            .onChanged { d in
                                let from = start ?? size
                                start = from
                                change((from + (vertical ? d.translation.width : d.translation.height)) / total)
                            }
                            .onEnded { _ in start = nil })
                }.zIndex(1)
                second.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

// MARK: Colors

extension HostColor { var color: UIColor { UIColor(nsColor: Theme.color(rgb)) } }

/// "inherit" is what no color of its own means, for example "Same as Group".
struct ColorMenu: View {
    @EnvironmentObject var state: AppState
    let items: Set<String>, current: HostColor?, inherit: String

    var body: some View {
        Menu(L("Color", "顏色")) {
            Picker("", selection: Binding(get: { current }, set: { state.setColor($0, on: items) })) { ColorChoices(inherit: inherit) }
                .pickerStyle(.inline).labelsHidden()
        }
    }
}

struct ColorChoices: View {
    let inherit: String
    var body: some View {
        Text(inherit).tag(HostColor?.none)
        ForEach(HostColor.allCases) { c in
            Label { Text(c.label) } icon: { Image(nsImage: Self.dot(c)) }.tag(HostColor?.some(c))
        }
    }

    /// Menus draw symbols in one color, but not images.
    private static func dot(_ c: HostColor) -> NSImage {
        let i = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { Theme.color(c.rgb).setFill(); NSBezierPath(ovalIn: $0.insetBy(dx: 1, dy: 1)).fill(); return true }
        i.isTemplate = false
        return i
    }
}
