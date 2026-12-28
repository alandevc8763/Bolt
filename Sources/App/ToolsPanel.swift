import SwiftUI

enum ToolsTab: String, CaseIterable, Identifiable {
    case snippets, scripts, forwards, files
    var id: String { rawValue }
    var label: String {
        switch self {
        case .snippets: return "Snippets"
        case .scripts: return L("Scripts", "腳本")
        case .forwards: return L("Forwarding", "轉發")
        case .files: return L("Files", "檔案")
        }
    }
}

/// Right-hand panel. The terminal stays visible, so results show up while you click.
struct ToolsPanel: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            Segments(values: ToolsTab.allCases, label: \.label, selection: $state.toolsTab).padding(10)
            switch state.toolsTab {
            case .snippets: SnippetList()
            case .scripts: ScriptList()
            case .forwards: ForwardList()
            case .files: FilesPanel()
            }
        }
    }
}

struct PanelEmpty: View {
    let symbol: String, text: String
    var body: some View {
        EmptyState(symbol: symbol, text: text).frame(maxHeight: .infinity)
    }
}

struct PanelFooter: View {
    let title: String, action: () -> Void
    var body: some View {
        Button(action: action) { Label(title, systemImage: "plus").frame(maxWidth: .infinity) }.buttonStyle(QuietButton()).padding(10)
    }
}

// MARK: Snippets

private struct SnippetList: View {
    @EnvironmentObject var state: AppState
    @State private var deleting: Snippet?

    var body: some View {
        if state.snippets.isEmpty {
            PanelEmpty(symbol: "curlybraces", text: L("Save commands you use often\nand send them to the terminal in one click.", "把常用指令存成片段,\n一鍵送進目前的終端。"))
        } else {
            List {
              ForEach([""] + state.snippetTree.paths, id: \.self) { group in
                let items = state.snippets.filter { $0.group == group }
                if !items.isEmpty {
                  if group.isEmpty { ForEach(items, content: row) }
                  else { Section { ForEach(items, content: row) } header: { Text(group.replacingOccurrences(of: "/", with: " › ")).padding(.leading, 10) } }
                }
              }
            }
            .listStyle(.plain)
            .confirmationDialog(L("Delete “\(deleting?.displayName ?? "")”?", "刪除「\(deleting?.displayName ?? "")」?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button(L("Delete", "刪除"), role: .destructive) { if let s = deleting { state.delete(s) } }
            }
        }
        PanelFooter(title: L("New Snippet", "新增片段")) { state.editingSnippet = Snippet() }
    }

    private func row(_ snippet: Snippet) -> some View {
                SnippetRow(snippet: snippet).panelRow().contextMenu {
                    Button(L("Run", "執行")) { state.send(snippet, run: true) }
                    Button(L("Insert Without Running", "只插入,不執行")) { state.send(snippet, run: false) }
                    Button(L("Run in All Panes of This Tab", "在這個分頁的所有窗格執行")) { state.send(snippet, run: true, allPanes: true) }
                    Divider()
                    Button(L("Edit…", "編輯…")) { state.editingSnippet = snippet }
                    Button(L("Delete…", "刪除…"), role: .destructive) { deleting = snippet }
                }
    }
}

private struct SnippetRow: View {
    @EnvironmentObject var state: AppState
    let snippet: Snippet

    var body: some View {
        HStack(spacing: 2) {
            VStack(alignment: .leading, spacing: 3) {
                Text(snippet.displayName).lineLimit(1)
                if !snippet.name.trimmed.isEmpty {
                    Text(snippet.command).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 6)
            Button { state.send(snippet, run: false) } label: { Image(systemName: "text.insert") }
                .help(L("Insert into the terminal without running", "插入到終端,不執行")).accessibilityLabel(L("Insert", "插入"))
            Button { state.send(snippet, run: true) } label: { Image(systemName: "play.fill") }
                .help(L("Run in the current terminal", "在目前的終端執行")).accessibilityLabel(L("Run", "執行"))
        }
        .buttonStyle(IconButton(size: 26))
        .disabled(state.currentSession == nil)
    }
}

struct SnippetEditor: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State var snippet: Snippet

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField(L("Name", "名稱"), text: $snippet.name, prompt: Text(L("Optional", "選填")))
                GroupField(scope: .snippets, path: $snippet.group)
                Section(L("Command", "指令")) {
                    TextEditor(text: $snippet.command).font(.body.monospaced()).frame(minHeight: 130)
                        .scrollContentBackground(.hidden).autocorrectionDisabled()
                }
            }.formStyle(.grouped)
            Text(L("Snippets are stored as plain text. Do not put passwords or tokens in them.", "片段以明文儲存,請不要放密碼或 token。")).font(.caption).foregroundStyle(.secondary).padding(.bottom, 8)
            Divider()
            HStack {
                Spacer()
                Button(L("Cancel", "取消"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(QuietButton())
                Button(L("Save", "儲存")) { state.upsert(snippet); dismiss() }
                    .keyboardShortcut(.defaultAction).buttonStyle(PrimaryButton()).disabled(snippet.command.trimmed.isEmpty)
            }.padding(14)
        }
        .frame(width: 480, height: 420)
    }
}

// MARK: Forwards

private struct ForwardList: View {
    @EnvironmentObject var state: AppState
    @State private var deleting: Forward?

    var body: some View {
        if state.forwards.isEmpty {
            PanelEmpty(symbol: "arrow.left.arrow.right", text: L("Reach remote services from this Mac,\nsuch as a database or an internal website.", "把遠端的服務接到這台電腦,\n例如資料庫或內部網頁。"))
        } else {
            List(state.forwards) { f in
                ForwardRow(forward: f, session: state.tunnels[f.id]).panelRow().contextMenu {
                    Button(L("Edit…", "編輯…")) { state.editingForward = f }
                    Button(L("Delete…", "刪除…"), role: .destructive) { deleting = f }
                }
            }
            .listStyle(.plain)
            .confirmationDialog(L("Delete “\(deleting?.displayName ?? "")”?", "刪除「\(deleting?.displayName ?? "")」?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button(L("Delete", "刪除"), role: .destructive) { if let f = deleting { state.delete(f) } }
            } message: { Text(L("If it is running, it will be stopped.", "如果正在轉發,會一併停止。")) }
        }
        PanelFooter(title: L("New Forward", "新增轉發")) { state.editingForward = Forward() }
    }
}

struct ForwardRow: View {
    @EnvironmentObject var state: AppState
    let forward: Forward
    let session: Session?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(forward.displayName).lineLimit(1)
                if !forward.name.trimmed.isEmpty {
                    Text(forward.summary).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(L("Via ", "經由 ") + (state.host(for: forward)?.displayName ?? L("(host deleted)", "(主機已刪除)"))).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let session { ForwardStatus(session: session) { state.shownTunnel = session } }
            }
            Spacer(minLength: 0)
            ForwardToggle(forward: forward, session: session)
        }
    }
}

private struct ForwardStatus: View {
    @ObservedObject var session: Session
    let show: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).lineLimit(3)
            Button(L("Show Terminal", "顯示終端"), action: show).buttonStyle(LinkButton())
        }.font(.caption)
    }

    private var color: UIColor { !session.isLive ? .red : session.forwardIsUp ? .green : .orange }
    private var text: String {
        if case .waiting(let reason) = session.state { return reason }
        if case .ended(let reason) = session.state { return session.lastOutput.isEmpty ? reason : session.lastOutput }
        return session.forwardIsUp ? L("Forwarding", "轉發中") : L("Connecting, may need input", "連線中,可能需要輸入")
    }
}

private struct ForwardToggle: View {
    @EnvironmentObject var state: AppState
    let forward: Forward
    let session: Session?

    var body: some View {
        if let session { Live(session: session, forward: forward) } else { start }
    }

    private var start: some View {
        Button { state.start(forward) } label: { Image(systemName: "play.fill") }
            .buttonStyle(IconButton(size: 26)).help(L("Start Forwarding", "開始轉發")).accessibilityLabel(L("Start Forwarding", "開始轉發"))
    }

    private struct Live: View {
        @EnvironmentObject var state: AppState
        @ObservedObject var session: Session
        let forward: Forward
        var body: some View {
            if session.isLive {
                Button { state.stop(forward) } label: { Image(systemName: "stop.fill") }
                    .buttonStyle(IconButton(size: 26)).help(L("Stop Forwarding", "停止轉發")).accessibilityLabel(L("Stop Forwarding", "停止轉發"))
            } else {
                Button { state.start(forward) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(IconButton(size: 26)).help(L("Restart", "重新開始")).accessibilityLabel(L("Restart", "重新開始"))
            }
        }
    }
}

/// The forward's own terminal, for passphrases, host key prompts and errors.
struct TunnelTerminal: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var session: Session

    var body: some View {
        VStack(spacing: 0) {
            TerminalHost(view: session.view).padding(8).background(UIColor(nsColor: Theme.background))
            Divider()
            HStack {
                Text(session.title).lineLimit(1).foregroundStyle(.secondary)
                Spacer()
                Button(L("Done", "完成")) { dismiss() }.buttonStyle(QuietButton()).help("⌘W")
            }.padding(12)
        }
        .frame(width: 680, height: 380)
        .onAppear { DispatchQueue.main.async { session.view.window?.makeFirstResponder(session.view) } }
    }
}

struct ForwardEditor: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State var forward: Forward

    private var resolved: Result<Launch, Error> {
        Result {
            guard let host = state.host(for: forward) else { throw LaunchError(L("Choose the host to go through", "請選擇要經由哪一台主機")) }
            return try Launch.resolve(host, shell: ShellEnvironment.shared.shell, forward: forward)
        }
    }
    private var isValid: Bool { if case .success = resolved { return true } else { return false } }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker(L("Direction", "方向"), selection: $forward.kind) { ForEach(ForwardKind.allCases) { Text($0.label).tag($0) } }.pickerStyle(.segmented)
                    TextField(L("Name", "名稱"), text: $forward.name, prompt: Text(L("Optional", "選填")))
                    Picker(L("Via Host", "經由主機"), selection: $forward.host) {
                        Text(L("Choose…", "請選擇")).tag(HostRef?.none)
                        ForEach(state.forwardableHosts, id: \.ref) { Text($0.name).tag(HostRef?.some($0.ref)) }
                    }
                } footer: { Text(forward.kind.explanation).foregroundStyle(.secondary) }
                Section(forward.kind == .remote ? L("Listen on the Remote Host", "在遠端監聽") : L("Listen on This Mac", "在這台電腦監聽")) {
                    TextField(L("Port", "連接埠"), text: $forward.listenPort, prompt: Text("5432"))
                    TextField(L("Listen Address", "監聽位址"), text: $forward.bindAddress, prompt: Text("localhost"))
                    if forward.isExposed {
                        Label(L("Other machines on the network can also reach this port.", "網路上的其他機器也能連到這個連接埠。"), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
                Section { Toggle(L("Reconnect Automatically", "斷線後自動重連"), isOn: $forward.autoReconnect) }
                if forward.kind != .dynamic {
                    Section(forward.kind == .remote ? L("Target (as seen from this Mac)", "目標(從這台電腦看)") : L("Target (as seen from the remote host)", "目標(從遠端主機看)")) {
                        TextField(L("Host", "主機"), text: $forward.targetHost, prompt: Text("localhost"))
                        TextField(L("Port", "連接埠"), text: $forward.targetPort, prompt: Text("5432"))
                    }
                }
            }.formStyle(.grouped)
            Divider()
            HStack {
                if case .failure(let e) = resolved { Text(e.localizedDescription).font(.callout).foregroundStyle(.secondary) }
                Spacer()
                Button(L("Cancel", "取消"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(QuietButton())
                Button(L("Save", "儲存")) { state.upsert(forward); dismiss() }.buttonStyle(QuietButton()).disabled(!isValid)
                Button(L("Save and Start", "儲存並開始")) { state.upsert(forward); state.start(forward); dismiss() }
                    .keyboardShortcut(.defaultAction).buttonStyle(PrimaryButton()).disabled(!isValid)
            }.padding(14)
        }
        .frame(width: 520, height: 620)
    }
}
