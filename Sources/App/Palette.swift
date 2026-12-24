import SwiftUI

/// ⌘K: pick a known host, or run whatever was typed as a connection command.
struct Palette: View {
    @EnvironmentObject var state: AppState
    @State private var query = ""
    @State private var index = 0
    @FocusState private var focused: Bool

    private struct Item: Identifiable {
        let id: String, title: String, detail: String, symbol: String
        let run: () -> Void
    }

    private var items: [Item] {
        let q = query.trimmed
        var out: [Item] = []
        let all = state.vaultHosts.map(\.host)
        for h in all where q.isEmpty || h.matches(q) {
            out.append(Item(id: h.id.uuidString + h.address, title: h.displayName, detail: h.subtitle, symbol: h.kind.symbol) { state.open(h) })
            if out.count == 40 { break }
        }
        for w in state.workspaces where q.isEmpty || w.matches(q) {
            out.append(Item(id: w.id.uuidString, title: w.name, detail: L("Open workspace", "開啟工作區"), symbol: "rectangle.split.2x2") { state.open(w) })
        }
        if state.currentSession?.isLive == true {
            for s in state.snippets where q.isEmpty || s.matches(q) {
                out.append(Item(id: s.id.uuidString, title: s.displayName, detail: L("Run snippet", "執行片段"), symbol: "text.badge.plus") { state.send(s, run: true) })
            }
        }
        if state.currentSession?.isLive == true {
            for name in state.scripts where q.isEmpty || name.localizedCaseInsensitiveContains(q) {
                out.append(Item(id: "script/" + name, title: name, detail: L("Run script", "執行腳本"), symbol: "applescript") { state.runScript(name) })
            }
        }
        if !q.isEmpty {
            let h = Host.typed(q)
            let new = Host.saved(from: q)
            let run = Item(id: "run", title: L("Connect Without Saving", "直接連線,不儲存"), detail: q, symbol: "play.fill") { state.open(h) }
            let save = Item(id: "save", title: L("New Host…", "新增主機…"), detail: new.kind.label, symbol: "plus") { state.newHost(from: q) }
            // Something with arguments is a command, not a search.
            if q.contains(" ") && out.isEmpty { out = [save, run] } else { out += [save, run] }
        }
        return out
    }

    var body: some View {
        let items = items
        ZStack(alignment: .top) {
            UIColor.black.opacity(0.35).ignoresSafeArea().onTapGesture(perform: dismiss)
            VStack(spacing: 0) {
                TextField(L("Search hosts, snippets and scripts, or paste a command", "搜尋主機、片段與腳本,或貼上連線指令"), text: $query)
                    .textFieldStyle(.plain).font(.title3).padding(14)
                    .focused($focused)
                    .onSubmit { pick(items) }
                    .onKeyPress(.downArrow) { move(1, items.count) }
                    .onKeyPress(.upArrow) { move(-1, items.count) }
                    .onKeyPress(.escape) { dismiss(); return .handled }
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                                row(item, selected: i == index)
                                    .onTapGesture { index = i; pick(items) }
                            }
                        }.padding(6)
                    }
                    .onChange(of: index) { _, i in if items.indices.contains(i) { proxy.scrollTo(items[i].id) } }
                }
                .frame(maxHeight: 340)
            }
            .frame(width: 580)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.primary.opacity(0.12)))
            .shadow(radius: 30).padding(.top, 70)
        }
        .onAppear { focused = true }
        .onChange(of: query) { index = 0 }
    }

    private func row(_ item: Item, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.symbol).frame(width: 20).foregroundStyle(.secondary)
            Text(item.title).lineLimit(1)
            Spacer()
            Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(selected ? UIColor.primary.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }

    private func move(_ d: Int, _ count: Int) -> KeyPress.Result {
        if count > 0 { index = (index + d + count) % count }
        return .handled
    }

    private func pick(_ items: [Item]) {
        guard items.indices.contains(index) else { return }
        state.showPalette = false
        items[index].run()
    }

    private func dismiss() { state.showPalette = false; state.focusTerminal() }
}
