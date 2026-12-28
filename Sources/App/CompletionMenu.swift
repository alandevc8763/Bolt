import SwiftTerm
import SwiftUI

/// The list that Tab opens beside the cursor of a terminal. The terminal keeps the keyboard;
/// keys are looked at first by a monitor, and everything the list does not use goes on to the shell.
final class CompletionMenu: ObservableObject {
    static let shared = CompletionMenu()
    static let settingKey = "completesCommands"
    private static var isOn: Bool { UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true }

    private lazy var table: CompletionTable? = Bundle.main.url(forResource: "completions", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }.flatMap { try? CompletionTable($0) }

    @Published private(set) var items: [CompletionTable.Item] = []
    @Published var index = 0
    private(set) weak var view: BoltTerminalView?
    private var line = ""
    /// Esc was pressed on this line: the next Tab is for the shell.
    private var dismissed: String?
    private var panel: NSPanel?
    private var observers: [NSObjectProtocol] = []
    private static let rowHeight: CGFloat = 25, footer: CGFloat = 26, width: CGFloat = 400, maxRows = 9
    /// More would be slow to draw; typing narrows the list first.
    static let shown = 300

    var isOpen: Bool { panel != nil }

    /// Once, when the app starts.
    func install() {
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] e in
            guard let self else { return e }
            if e.type == .keyDown { return self.handle(e) ? nil : e }
            if self.isOpen, e.window !== self.panel { self.close() }
            return e
        }
    }

    /// Whether the key was used here.
    func handle(_ e: NSEvent) -> Bool {
        let modifiers = e.modifierFlags.intersection([.command, .control, .option, .shift])
        if isOpen {
            guard let view, e.window === view.window, view.window?.firstResponder === view else { close(); return false }
            if view.hasMarkedText() { return false } // the input method's keys
            if modifiers == .shift, e.keyCode == 48 { move(-1); return true }
            guard modifiers.isEmpty else { if modifiers != .shift { close() }; return false }
            switch e.keyCode {
            case 126: move(-1)
            case 125: move(1)
            case 48, 36, 76:
                if items.isEmpty {
                    if e.keyCode == 48, searching != nil { return true }
                    close()
                    return false
                }
                accept(index)
            case 53: dismissed = line; close()
            default: return false // typing narrows the list, through typed(_:)
            }
            return true
        }
        guard e.keyCode == 48, modifiers.isEmpty, Self.isOn, let v = e.window?.firstResponder as? BoltTerminalView, !v.hasMarkedText() else { return false }
        return open(in: v)
    }

    private func open(in v: BoltTerminalView) -> Bool {
        guard let text = v.commandLine, text != dismissed else { dismissed = nil; return false }
        dismissed = nil
        guard v.window != nil else { return false }
        let known = table?.items(for: text) ?? []
        // " ps" after "docker": the table is enough to get to the next word.
        guard known.first?.insert.hasPrefix(" ") != true, let q = v.completions?.query(text) else {
            if known.isEmpty, let tool = v.completions?.newTool(text, known: { self.table?.knows($0) ?? false }) {
                newTool = tool
                present([.init(title: L("Allow", "允許"), detail: L("List what \(tool) offers", "列出 \(tool) 提供的項目"), insert: ""),
                         .init(title: L("Don't ask again", "不要再問"), detail: L("Leave \(tool) to the shell", "\(tool) 照舊交給 shell"), insert: "")], text, v)
                return true
            }
            guard !known.isEmpty else { return false }
            if known.count == 1 { v.send(txt: known[0].insert); return true }
            present(known, text, v)
            return true
        }
        if case .answer(let r) = v.completions?.cached(q) {
            let all = q.items(r, table: known)
            guard !all.isEmpty else { return false }
            if all.count == 1 { v.send(txt: all[0].insert); return true }
            source = label(q, r)
            present(all, text, v)
            return true
        }
        present(known, text, v)
        ask(q, first: true)
        return true
    }

    /// The tool that wants the user's consent, while the list asks for it.
    @Published private(set) var newTool: String?
    /// Where names are being looked for, and where they came from.
    @Published private(set) var searching: String?
    @Published private(set) var source: String?
    @Published private(set) var problem: String?
    private var pending: [String]?

    private func label(_ q: ToolQuery, _ r: ToolQuery.Reply) -> String {
        ([view?.completions?.name ?? ""] + [q.givenContext ?? r.context].compactMap { $0 }).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// `first` is for the Tab that opened the list: it still does what Tab does when nothing is to be chosen.
    private func ask(_ q: ToolQuery, first: Bool) {
        guard let v = view, let c = v.completions, pending != q.key else { return }
        pending = q.key
        searching = c.isConnecting ? L("Connecting to \(c.name)…", "正在連線到 \(c.name)…") : L("Asking \(q.program)…", "正在查詢 \(q.program)…")
        resize()
        let asked = Date(), opened = line
        DispatchQueue.main.asyncAfter(deadline: .now() + (first ? 0 : 0.15)) { [weak self, weak v] in
            guard let self, let v, self.view === v, self.pending == q.key else { return }
            c.ask(q) { [weak self, weak v] outcome in
                guard let self, let v, self.view === v, self.pending == q.key else { return }
                self.pending = nil
                self.searching = nil
                let untouched = first && self.line == opened && self.index == 0
                self.update()
                if untouched, self.items.count == 1 { self.accept(0) }
                else if self.items.isEmpty, untouched, Date().timeIntervalSince(asked) < 1.5 {
                    // Nothing to offer here: this Tab was for the shell.
                    self.close()
                    v.send(txt: "\t")
                } else if self.items.isEmpty {
                    if case .failed(let why?) = outcome { self.problem = why.components(separatedBy: "\n").last }
                    else { self.problem = L("Nothing found", "沒有找到項目") }
                    self.dismissed = self.line
                    self.resize()
                }
            }
        }
    }

    /// The list for the line as it is now.
    private func update() {
        guard let v = view else { return }
        let known = table?.items(for: line) ?? [], before = index > 0 && items.indices.contains(index) ? items[index].title : nil
        problem = nil
        if known.first?.insert.hasPrefix(" ") != true, let q = v.completions?.query(line) {
            if case .answer(let r) = v.completions?.cached(q) {
                pending = nil; searching = nil
                items = q.items(r, table: known)
                source = label(q, r)
            } else { items = known; source = nil; ask(q, first: false) }
        } else { pending = nil; searching = nil; source = nil; items = known }
        index = before.flatMap { t in items.firstIndex { $0.title == t } } ?? 0
        resize()
    }

    private func present(_ all: [CompletionTable.Item], _ text: String, _ v: BoltTerminalView) {
        guard let window = v.window else { return }
        view = v; line = text; items = all; index = 0
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isReleasedWhenClosed = false
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
        p.appearance = window.effectiveAppearance
        p.contentView = NSHostingView(rootView: CompletionList(menu: self))
        panel = p
        place(p, at: v.firstRect(forCharacterRange: NSRange(), actualRange: nil), on: window.screen)
        window.addChildWindow(p, ordered: .above)
        for name in [NSWindow.didResignKeyNotification, NSWindow.didResizeNotification, NSWindow.willCloseNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in self?.close() })
        }
    }

    private var size: NSSize {
        let longest = items.prefix(Self.shown).map(\.title.count).max() ?? 0
        return NSSize(width: min(max(Self.width, CGFloat(longest) * 7.4 + 60), 680), height: CGFloat(min(max(items.count, 1), Self.maxRows)) * Self.rowHeight + 8 + Self.footer)
    }

    /// Below the cursor, or above it where there is no room.
    private func place(_ p: NSPanel, at caret: NSRect, on screen: NSScreen?) {
        let size = size, area = screen?.visibleFrame ?? caret
        let x = max(area.minX, min(caret.minX - 10, area.maxX - size.width)), below = caret.minY - 4 - size.height
        p.setFrame(NSRect(origin: NSPoint(x: x, y: below >= area.minY ? below : caret.maxY + 4), size: size), display: true)
    }

    /// Keeps the edge that is next to the cursor.
    private func resize() {
        guard let p = panel, let v = view else { return }
        let size = size
        var f = p.frame
        if f.minY < v.firstRect(forCharacterRange: NSRange(), actualRange: nil).minY {
            f.origin.y = f.maxY - size.height
            if let area = p.screen?.visibleFrame, f.minY < area.minY { place(p, at: v.firstRect(forCharacterRange: NSRange(), actualRange: nil), on: p.screen); return }
        }
        f.size = size
        if let area = p.screen?.visibleFrame { f.origin.x = max(area.minX, min(f.minX, area.maxX - size.width)) }
        p.setFrame(f, display: true)
    }

    func close() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if let p = panel { p.parent?.removeChildWindow(p); p.orderOut(nil) }
        panel = nil
        view = nil
        newTool = nil; pending = nil; searching = nil; source = nil; problem = nil
    }

    func accept(_ i: Int) {
        guard let v = view, items.indices.contains(i) else { return }
        let text = items[i].insert
        if let tool = newTool {
            close()
            if i == 0 { CompletionSource.allowed.append(tool); _ = open(in: v) } else { CompletionSource.denied.append(tool) }
            return
        }
        close()
        v.send(txt: text)
    }

    private func move(_ by: Int) { guard !items.isEmpty else { return }; index = (index + by + items.count) % items.count }

    /// Something was sent from `v` while the list is open.
    func typed(_ bytes: ArraySlice<UInt8>, in v: BoltTerminalView) {
        guard isOpen else { return }
        guard v === view else { close(); return }
        if bytes.count == 1, bytes.first == 127 || bytes.first == 8, !line.isEmpty { line.removeLast() }
        else if !bytes.contains(where: { $0 < 32 }), let s = String(bytes: bytes, encoding: .utf8) { line += s }
        else { close(); return }
        guard newTool == nil else { close(); return }
        index = 0
        update()
        if items.isEmpty, searching == nil { close() }
    }
}

private struct CompletionList: View {
    @ObservedObject var menu: CompletionMenu

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Style.corner)
        VStack(spacing: 0) {
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 0) {
                        if menu.items.isEmpty {
                            HStack(spacing: 8) {
                                if let text = menu.searching { ProgressView().controlSize(.mini); Text(text) } else { Text(menu.problem ?? "") }
                                Spacer(minLength: 0)
                            }.font(.caption).foregroundStyle(.secondary).lineLimit(1).padding(.horizontal, 9).frame(height: 25)
                        }
                        ForEach(Array(menu.items.prefix(CompletionMenu.shown).enumerated()), id: \.element.id) { i, item in
                            let selected = i == menu.index
                            HStack(spacing: 10) {
                                Text(item.title).font(.system(size: 12, design: .monospaced)).fontWeight(selected ? .semibold : .regular).truncationMode(.middle).layoutPriority(1)
                                Spacer(minLength: 0)
                                Text(item.detail).font(.caption).foregroundStyle(selected ? AnyShapeStyle(Style.onAccent.opacity(0.8)) : AnyShapeStyle(.secondary))
                            }
                            .lineLimit(1).padding(.horizontal, 9).frame(height: 25)
                            .foregroundStyle(selected ? AnyShapeStyle(Style.onAccent) : AnyShapeStyle(.primary))
                            .background(selected ? AnyShapeStyle(Style.accent) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                            .onTapGesture { menu.accept(i) }
                            .accessibilityElement(children: .combine).accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                            .id(item.id)
                        }
                    }.padding(4)
                }
                .scrollIndicators(.automatic)
                .onChange(of: menu.index) { if menu.items.indices.contains(menu.index) { reader.scrollTo(menu.items[menu.index].id) } }
            }
            Divider()
            HStack(spacing: 12) {
                if let tool = menu.newTool {
                    Text(L("\(tool) can say what comes next. Bolt would run “\(tool) __complete”.", "\(tool) 可以提供補全。允許後 Bolt 會執行「\(tool) __complete」。"))
                } else {
                    Text(L("↑↓ Choose", "↑↓ 選擇")); Text(L("Tab Insert", "Tab 補上"))
                    if menu.source == nil, menu.searching == nil || menu.items.isEmpty { Text(L("Esc, then Tab: ask the shell", "Esc 再按 Tab:交給 shell")) }
                }
                Spacer(minLength: 0)
                if !menu.items.isEmpty, let text = menu.searching { ProgressView().controlSize(.mini); Text(text) }
                if menu.items.count > CompletionMenu.shown { Text(verbatim: "\(CompletionMenu.shown) / \(menu.items.count)") }
                if let s = menu.source { Text(s).truncationMode(.middle).help(s) }
            }.font(.caption2).foregroundStyle(.secondary).lineLimit(1).padding(.horizontal, 12).frame(height: 25)
        }
        .background(UIColor(nsColor: .windowBackgroundColor), in: shape).clipShape(shape).overlay(shape.strokeBorder(.primary.opacity(0.18)))
    }
}

extension BoltTerminalView {
    /// The command being typed; nil in full-screen programs and while looking at older output.
    var commandLine: String? {
        guard !isEnded, !terminal.isCurrentBufferAlternate, !canScroll || scrollPosition >= 1 else { return nil }
        if let text = typedLine.text { return text }
        // After history or the shell's own completion only the screen knows.
        let (x, y) = terminal.getCursorLocation()
        if x < terminal.cols, let c = terminal.getCharacter(col: x, row: y), c != " ", c != "\0" { return nil } // in the middle of a word
        return CompletionTable.command(onScreen: textBeforeCursor, prompt: typedLine.prompt)
    }

    var textBeforeCursor: String {
        let (x, y) = terminal.getCursorLocation()
        func text(_ row: Int, _ end: Int) -> String {
            (terminal.getLine(row: row)?.translateToString(startCol: 0, endCol: end, skipNullCellsFollowingWide: true) ?? "").replacingOccurrences(of: "\0", with: " ")
        }
        var out = x > 0 ? text(y, min(x, terminal.cols)) : "", row = y - 1
        // A line that is full to the edge goes on in the next one.
        while row >= 0, y - row <= 6, let c = terminal.getCharacter(col: terminal.cols - 1, row: row), c != " ", c != "\0" { out = text(row, terminal.cols) + out; row -= 1 }
        return out
    }
}
