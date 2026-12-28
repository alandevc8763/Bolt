import AppKit
import SwiftUI

@main
struct BoltApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var state = AppState.shared

    var body: some Scene {
        Window("Bolt", id: "main") {
            MainView()
                .environmentObject(state)
                .frame(minWidth: 760, minHeight: 460)
                .preferredColorScheme(Theme.current.isLight ? .light : .dark)
                .tint(SwiftUI.Color(nsColor: Theme.accent))
        }
        .defaultSize(width: 1180, height: 740)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(L("About Bolt", "關於 Bolt")) {
                    let text = L("Open source under the MIT License.\nIncludes SwiftTerm by Miguel de Icaza and contributors (MIT License).",
                                 "以 MIT 授權開放原始碼。\n內含 Miguel de Icaza 等人開發的 SwiftTerm(MIT 授權)。")
                    let style = NSMutableParagraphStyle(); style.alignment = .center
                    NSApp.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(string: text, attributes:
                        [.paragraphStyle: style, .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])])
                }
            }
            CommandGroup(after: .appInfo) {
                Button(L("Check for Updates…", "檢查更新…")) { Updater.shared.checkNow() }
            }
            CommandGroup(replacing: .help) {
                Link(L("Bolt on GitHub", "GitHub 上的 Bolt"), destination: URL(string: "https://github.com/alandevc8763/Bolt")!)
            }
            CommandGroup(replacing: .newItem) {
                Button(L("Quick Connect…", "快速連線…")) { state.showPalette.toggle() }.keyboardShortcut("k")
                Button(L("New Local Terminal", "新增本機終端")) { state.openLocal() }.keyboardShortcut("t")
                Button(L("Vault", "主機庫")) { state.showVault() }.keyboardShortcut("k", modifiers: [.command, .shift])
                Button(L("New Host…", "新增主機…")) { state.newHost() }.keyboardShortcut("n")
                Button(L("Import from Google Cloud…", "從 Google Cloud 匯入…")) { state.showGCloudImport = true }.keyboardShortcut("i", modifiers: [.command, .shift])
                Button(L("Import from AWS…", "從 AWS 匯入…")) { state.showAWSImport = true }
                Button(L("Reload SSH Config", "重新讀取 SSH config")) { state.reloadSSHConfig() }
                Divider()
                Button(L("Save Workspace…", "儲存工作區…")) { state.workspaceEdit = WorkspaceEdit(action: .save) }.keyboardShortcut("s", modifiers: [.command, .option]).disabled(state.tabs.isEmpty)
                Menu(L("Open Workspace", "開啟工作區")) { ForEach(state.workspaces) { w in Button(w.name) { state.open(w) } } }.disabled(state.workspaces.isEmpty)
                Divider()
                Button(L("Close Pane", "關閉窗格")) { state.closePane() }.keyboardShortcut("w")
            }
            CommandGroup(replacing: .saveItem) {}
            CommandGroup(after: .textEditing) {
                // SwiftTerm's find bar reads the action from the sender's tag.
                Button(L("Find…", "尋找…")) { find(.showFindInterface) }.keyboardShortcut("f")
                Button(L("Find Next", "找下一個")) { find(.nextMatch) }.keyboardShortcut("g")
                Button(L("Find Previous", "找上一個")) { find(.previousMatch) }.keyboardShortcut("g", modifiers: [.command, .shift])
            }
            CommandMenu(L("Terminal", "終端")) {
                Button(L("Split Right", "向右分割")) { state.split(vertical: true) }.keyboardShortcut("d")
                Button(L("Split Down", "向下分割")) { state.split(vertical: false) }.keyboardShortcut("d", modifiers: [.command, .shift])
                Button(L("Next Pane", "下一個窗格")) { state.cyclePane() }.keyboardShortcut("]")
                Toggle(L("Type in All Panes", "同步輸入到所有窗格"), isOn: Binding(get: { state.currentIndex.map { state.tabs[$0].syncInput } ?? false }, set: { _ in state.toggleSync() }))
                    .keyboardShortcut("i", modifiers: [.command, .option]).disabled(!state.canSync)
                Divider()
                Button(L("Send Break", "送出 Break")) { state.currentSession?.sendBreak() }
                    .keyboardShortcut("b", modifiers: [.command, .shift]).disabled(state.currentSession?.host.kind != .serial && state.currentSession?.host.kind != .telnet)
                Button(L("Start or Stop Recording", "開始或停止記錄")) { state.currentSession.map { $0.setRecording($0.recorder == nil) } }
                    .keyboardShortcut("l", modifiers: [.command, .shift]).disabled(state.tabs.isEmpty)
                Toggle(L("Record New Connections Automatically", "自動記錄新連線"), isOn: state.$recordNewSessions)
                Toggle(L("Highlight Keywords", "標色關鍵字"), isOn: $state.highlighting).keyboardShortcut("h", modifiers: [.command, .shift])
                Button(L("Open Logs Folder", "開啟紀錄資料夾")) { state.openLogFolder() }
                Divider()
                Button("Snippets") { state.toggleTools(.snippets) }.keyboardShortcut("s", modifiers: [.command, .shift])
                Button(L("Scripts", "腳本")) { state.toggleTools(.scripts) }.keyboardShortcut("j", modifiers: [.command, .shift])
                Button(L("Forwarding", "轉發")) { state.toggleTools(.forwards) }.keyboardShortcut("f", modifiers: [.command, .shift])
                Button(L("Files", "檔案")) { state.toggleFiles() }.keyboardShortcut("e", modifiers: [.command, .shift])
                Button(L("Files in Two Columns", "雙欄檔案")) { state.openDualFiles() }.keyboardShortcut("e", modifiers: [.command, .option])
                Button(L("Show or Hide the Terminal Below Files", "展開或收合檔案下方的終端")) { state.toggleDualTerminal() }.keyboardShortcut("`", modifiers: .control)
                Divider()
                Button(L("Next Tab", "下一個分頁")) { state.cycleTab(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
                Button(L("Previous Tab", "上一個分頁")) { state.cycleTab(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
                ForEach(1..<10) { n in
                    Button(L("Tab \(n)", "分頁 \(n)")) { state.selectTab(n - 1) }.keyboardShortcut(KeyEquivalent(Character("\(n)")))
                }
                Divider()
                Button(L("Zoom In", "放大文字")) { state.changeFont(1) }.keyboardShortcut("=")
                Button(L("Zoom Out", "縮小文字")) { state.changeFont(-1) }.keyboardShortcut("-")
                Button(L("Actual Size", "預設大小")) { state.changeFont(nil) }.keyboardShortcut("0")
            }
        }
        settings
    }

    private var settings: some Scene {
        Settings {
            SettingsView()
                .environmentObject(state)
                .preferredColorScheme(Theme.current.isLight ? .light : .dark)
                .tint(SwiftUI.Color(nsColor: Theme.accent))
        }
    }

    private func find(_ action: NSTextFinder.Action) {
        if state.currentIndex == nil { state.showVault(); state.section = .hosts; DispatchQueue.main.async { state.searchRequest += 1 }; return }
        let item = NSMenuItem()
        item.tag = action.rawValue
        state.currentSession?.view.performFindPanelAction(item)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        _ = ShellEnvironment.shared // start capturing before the first connection
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        CompletionMenu.shared.install()
        // open -a Bolt --args --exec "gcloud compute ssh vm"
        let args = CommandLine.arguments
        for (flag, value) in zip(args, args.dropFirst()) where flag == "--exec" {
            var h = Host(name: "", kind: .command)
            h.command = value
            AppState.shared.open(h)
        }
        Updater.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) { ConnectionTest.current?.cancel(); AppState.shared.closeAll(); TemporaryKey.remove() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let n = AppState.shared.liveCount
        guard n > 0 else { return Updater.shared.finishQuitting() ? .terminateNow : .terminateCancel }
        let alert = NSAlert()
        alert.messageText = L("Connections, forwards or file transfers still running: \(n)", "還有 \(n) 個連線、轉發或檔案傳輸正在執行")
        alert.informativeText = L("Quitting Bolt interrupts them.", "結束 Bolt 會中斷它們。")
        alert.addButton(withTitle: L("Quit", "結束"))
        alert.addButton(withTitle: L("Cancel", "取消")).keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn && Updater.shared.finishQuitting() ? .terminateNow : .terminateCancel
    }
}
