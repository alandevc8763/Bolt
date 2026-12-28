import SwiftUI

struct EditingScript: Identifiable {
    let id = UUID()
    var original: String?
    var name: String // without the extension
    var language: ScriptLanguage
    var text: String
    var fileName: String { name.trimmed + "." + language.rawValue }
}

struct ScriptList: View {
    @EnvironmentObject var state: AppState
    @State private var deleting: String?

    var body: some View {
        if state.scripts.isEmpty {
            PanelEmpty(symbol: "applescript", text: L("Log in, wait for output\nand send commands\nwith Python, Shell or JavaScript.", "用 Python、Shell 或 JavaScript\n自動登入、等待輸出再送指令。"))
        } else {
            List(state.scripts, id: \.self) { name in
                HStack(spacing: 9) {
                    Text((name as NSString).pathExtension.uppercased()).font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(.secondary)
                        .frame(width: 26, height: 26).background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6)).accessibilityHidden(true)
                    Text(name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Button { state.runScript(name) } label: { Image(systemName: "play.fill") }
                        .buttonStyle(IconButton(size: 26)).disabled(state.currentSession == nil)
                        .help(L("Run in the current terminal", "在目前的終端執行")).accessibilityLabel(L("Run \(name)", "執行 \(name)"))
                }
                .panelRow()
                .contextMenu {
                    Button(L("Edit…", "編輯…")) { state.editScript(name) }
                    Button(L("Open in Default App", "用預設程式開啟")) { state.openScriptFile(name) }
                    Divider()
                    Button(L("Move to Trash…", "丟到垃圾桶…"), role: .destructive) { deleting = name }
                }
            }
            .listStyle(.plain)
            .confirmationDialog(L("Move “\(deleting ?? "")” to the Trash?", "把「\(deleting ?? "")」丟到垃圾桶?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button(L("Move to Trash", "丟到垃圾桶"), role: .destructive) { if let d = deleting { state.trashScript(d) } }
            } message: { Text(L("Hosts set to run this script at login will show an error.", "設定為登入時執行這個腳本的主機會顯示錯誤。")) }
        }
        PanelFooter(title: L("New Script", "新增腳本")) { state.newScript() }
        .onAppear { state.reloadScripts() }
    }
}

struct ScriptEditor: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State var script: EditingScript
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField(L("Name", "名稱"), text: $script.name).textFieldStyle(.roundedBorder)
                Picker(L("Language", "語言"), selection: $script.language) {
                    ForEach(ScriptLanguage.allCases) { Text($0.label).tag($0) }
                }.labelsHidden().fixedSize()
            }
            .onChange(of: script.language) { old, new in
                // Only an untouched template is replaced; written code never is.
                if script.text == old.template { script.text = new.template }
            }
            CodeEditor(text: $script.text).overlay(RoundedRectangle(cornerRadius: 5).stroke(.primary.opacity(0.15)))
            Text(script.language.help).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            if script.language != .javaScript {
                Text(L("\(script.language.label) scripts run as you and can read and change files on this Mac. Only run scripts you trust.", "\(script.language.label) 腳本以你的帳號執行,能讀寫這台電腦上的檔案。只執行你信任的腳本。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if let error { Text(error).foregroundStyle(.orange).font(.callout) }
                Spacer()
                Button(L("Cancel", "取消"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(QuietButton())
                Button(L("Save", "儲存")) {
                    do { try state.save(script); dismiss() } catch { self.error = error.localizedDescription }
                }.keyboardShortcut("s").buttonStyle(PrimaryButton()).disabled(script.name.trimmed.isEmpty)
            }
        }
        .padding(16).frame(width: 640, height: 580)
    }
}

/// TextEditor turns quotes into typographic ones, which breaks code.
struct CodeEditor: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let view = scroll.documentView as! NSTextView
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.textContainerInset = NSSize(width: 6, height: 8)
        view.string = text
        view.delegate = context.coordinator
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let view = scroll.documentView as! NSTextView
        if view.string != text, !view.hasMarkedText() { view.string = text }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        private let parent: CodeEditor
        init(_ parent: CodeEditor) { self.parent = parent }
        func textDidChange(_ n: Notification) { parent.text = (n.object as! NSTextView).string }
    }
}

/// Shown under a terminal while a script runs, and afterwards if it failed or printed something.
struct ScriptBar: View {
    @ObservedObject var session: Session
    @State private var expanded = false

    var body: some View {
        if let name = session.scriptName {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if let error = session.scriptError {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                        Text(L("Script “\(name)” stopped: \(error)", "腳本「\(name)」停止:\(error)")).lineLimit(3).textSelection(.enabled)
                    } else if session.scriptRunning {
                        ProgressView().controlSize(.small)
                        Text(L("Script “\(name)” is running", "腳本「\(name)」執行中") + lastLine).lineLimit(2)
                    } else {
                        Image(systemName: "checkmark.circle").foregroundStyle(.green)
                        Text(L("Script “\(name)” finished", "腳本「\(name)」完成") + lastLine).lineLimit(2)
                    }
                    Spacer(minLength: 4)
                    if session.scriptLog.count > 1 { Button(expanded ? L("Collapse", "收合") : L("Output", "輸出")) { expanded.toggle() }.buttonStyle(QuietButton()) }
                    if session.scriptRunning { Button(L("Stop", "停止")) { session.stopScript() }.buttonStyle(QuietButton()) } else { Button(L("Close", "關閉")) { session.dismissScript() }.buttonStyle(QuietButton()) }
                }
                if expanded, session.scriptLog.count > 1 {
                    ScrollView {
                        Text(session.scriptLog.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .defaultScrollAnchor(.bottom).frame(height: 140)
                }
            }
            .font(.callout).padding(10).background(.primary.opacity(0.08))
        }
    }

    private var lastLine: String { session.scriptLog.last { !$0.trimmed.isEmpty }.map { ":" + $0 } ?? "" }
}
