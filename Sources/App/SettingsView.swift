import SwiftUI

extension Text {
    /// Explanations under a setting: a grouped form would otherwise align them to the right.
    func settingsNote() -> some View {
        font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading).lineSpacing(2).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// How text looks in the terminal, in the colors of the current theme.
private struct TerminalSample: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Style.corner)
        content.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(UIColor(nsColor: Theme.background), in: shape).overlay(shape.strokeBorder(Style.hairline))
    }
}

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label(L("General", "一般"), systemImage: "gearshape") }
            AppearanceSettings().tabItem { Label(L("Appearance", "外觀"), systemImage: "paintpalette") }
            HighlightSettings().tabItem { Label(L("Highlighting", "標色"), systemImage: "highlighter") }
        }
        .frame(width: 620, height: 500)
    }
}

private struct GeneralSettings: View {
    @State private var language = Language.chosen
    private let initial = Language.chosen
    @AppStorage("reconnectTerminals") private var reconnects = true
    @AppStorage(CompletionMenu.settingKey) private var completes = true
    @AppStorage(CompletionSource.settingKey) private var asks = true
    @State private var tools = CompletionSource.allowed
    @State private var newTool = ""

    private func addTool() {
        let name = newTool.trimmed
        guard ToolQuery.isName(name) else { return }
        if !ToolQuery.known.contains(name) { CompletionSource.allowed.append(name) }
        CompletionSource.denied.removeAll { $0 == name }
        tools = CompletionSource.allowed
        newTool = ""
    }

    var body: some View {
        Form {
            Section {
                Picker(L("Language", "語言"), selection: $language) {
                    Text(L("Same as System", "跟隨系統")).tag(Language?.none)
                    Text("English").tag(Language?.some(.english))
                    Text(verbatim: "繁體中文").tag(Language?.some(.chinese)) // not translated
                }
                .onChange(of: language) { Language.chosen = language }
            } footer: {
                if language != initial {
                    Text(L("Takes effect the next time you open Bolt.", "下次開啟 Bolt 時生效。")).settingsNote().padding(.horizontal, 10)
                }
            }
            Section {
                Toggle(L("Reconnect terminals automatically", "終端斷線後自動重連"), isOn: $reconnects)
            } footer: {
                Text(L("For SSH, gcloud and AWS SSM. The new connection starts a new shell; programs that ran in the old one are not continued. Hosts can differ in their own settings.", "適用於 SSH、gcloud 和 AWS SSM。重連後是新的 shell,原本執行中的程式不會接續。每台主機可以另外設定。")).settingsNote().padding(.horizontal, 10)
            }
            Section {
                Toggle(L("Tab shows a list of subcommands", "按 Tab 顯示子指令選單"), isOn: $completes)
                if completes {
                    Toggle(L("Ask tools for names such as pods and containers", "向工具查詢 Pod、容器等名稱"), isOn: $asks)
                    if asks {
                        ForEach(tools, id: \.self) { name in
                            LabeledContent { Button(L("Remove", "移除")) { CompletionSource.allowed.removeAll { $0 == name }; tools = CompletionSource.allowed }.buttonStyle(LinkButton()) } label: { Text(name).monospaced() }
                        }
                        LabeledContent(L("Other tool", "其他工具")) {
                            HStack {
                                TextField("", text: $newTool, prompt: Text(verbatim: "flux")).labelsHidden().frame(width: 140).onSubmit(addTool)
                                Button(L("Add", "加入"), action: addTool).disabled(!ToolQuery.isName(newTool.trimmed))
                            }
                        }
                    }
                }
            } footer: {
                Text(L("For common commands such as docker, kubectl, git and kafka-topics. Everything else is left to the shell. Nothing you type is saved. Names come from kubectl, docker, helm and similar tools when you press Tab, on hosts over a connection of its own. Other tools are only asked after you allow them, and only if they support it.", "適用於 docker、kubectl、git、kafka-topics 等常用指令,其他情況照舊交給 shell。不會儲存你輸入的內容。Pod、容器等名稱在按 Tab 時向 kubectl、docker、helm 等工具查詢,遠端主機會另開一條連線。其他工具要你允許,而且本身支援才會查詢。")).settingsNote().padding(.horizontal, 10)
            }
            UpdateSettings()
            Section(L("Licenses", "授權")) {
                LabeledContent("Bolt") { license("Bolt-LICENSE") }
                LabeledContent(L("SwiftTerm (terminal engine)", "SwiftTerm(終端核心)")) { license("SwiftTerm-LICENSE") }
            }
        }.formStyle(.grouped).onAppear { tools = CompletionSource.allowed }
    }

    private func license(_ name: String) -> some View {
        Button("MIT License") { Bundle.main.url(forResource: name, withExtension: "txt").map { _ = NSWorkspace.shared.open($0) } }.buttonStyle(LinkButton())
    }
}

private struct AppearanceSettings: View {
    @EnvironmentObject var state: AppState
    @State private var fonts: [(name: String, title: String)] = []

    var body: some View {
        ScrollView { page }
        .sheet(item: $editing) { ThemeEditor(theme: $0) }
        .confirmationDialog(L("Delete the theme “\(deleting?.name ?? "")”?", "刪除佈景「\(deleting?.name ?? "")」?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button(L("Delete", "刪除"), role: .destructive) { if let t = deleting { state.delete(t) } }
        } message: { Text(L("This cannot be undone.", "這個動作無法復原。")) }
        .onAppear { fonts = Theme.monospacedFonts() }
    }

    @State private var editing: TerminalTheme?
    @State private var deleting: TerminalTheme?

    private func copy(_ t: TerminalTheme) -> TerminalTheme { t.copy(named: t.name + L(" copy", " 副本")) }

    private var page: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("Theme", "佈景")).font(.headline)
                Spacer()
                Button(L("Import…", "匯入…")) { state.importThemes() }.help(L("iTerm2 color schemes (.itermcolors)", "iTerm2 配色檔(.itermcolors)"))
                Button { editing = copy(.named(state.themeID)) } label: { Label(L("New Theme…", "新增佈景…"), systemImage: "plus") }.help(L("Starts from the current theme", "從目前的佈景開始修改"))
            }.buttonStyle(QuietButton())
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                ForEach(TerminalTheme.all + state.customThemes) { theme in
                    Button { state.setTheme(theme.id) } label: { ThemeCard(theme: theme, isSelected: theme.id == state.themeID) }
                        .buttonStyle(.plain).accessibilityLabel(theme.name).accessibilityAddTraits(theme.id == state.themeID ? .isSelected : [])
                        .contextMenu {
                            if theme.isCustom { Button(L("Edit…", "編輯…")) { editing = theme } }
                            Button(L("Duplicate…", "複製一份…")) { editing = copy(theme) }
                            Button(L("Export…", "匯出…")) { state.export(theme) }
                            if theme.isCustom { Divider(); Button(L("Delete…", "刪除…"), role: .destructive) { deleting = theme } }
                        }
                }
            }
            Text(L("Right-click a theme to copy, edit or export it.", "在佈景上按右鍵可以複製、編輯或匯出。")).settingsNote()
            Text(L("Font", "字型")).font(.headline).padding(.top, 10)
            HStack {
                Picker(L("Font", "字型"), selection: Binding(get: { state.fontName }, set: { state.setFont(name: $0) })) {
                    Text(L("System Monospaced", "系統等寬字型")).tag("")
                    ForEach(fonts, id: \.name) { Text($0.title).tag($0.name) }
                    if !state.fontName.isEmpty, !fonts.contains(where: { $0.name == state.fontName }) {
                        Text(state.fontName + (fonts.isEmpty ? "" : L(" (not installed)", "(未安裝)"))).tag(state.fontName)
                    }
                }.labelsHidden().frame(maxWidth: 280)
                Stepper(value: Binding(get: { state.fontSize }, set: { state.setFont(size: $0) }), in: 8...32, step: 1) {
                    Text("\(Int(state.fontSize)) pt").monospacedDigit()
                }
                Spacer()
            }
            Text("user@server:~$ 0O 1lI {} => != 中文測試").font(Font(Theme.font(name: state.fontName, size: state.fontSize) as CTFont)) // not translated
                .lineLimit(1)
                .foregroundStyle(UIColor(nsColor: Theme.color(Theme.current.foreground))).modifier(TerminalSample())
            Spacer(minLength: 0)
        }
        .padding(20)
    }
}

private struct ThemeCard: View {
    let theme: TerminalTheme, isSelected: Bool
    @State private var hovering = false

    private func c(_ v: UInt32) -> UIColor { UIColor(nsColor: Theme.color(v)) }

    var body: some View {
        VStack(spacing: 5) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) { Text("~$").foregroundStyle(c(theme.ansi[2])); Text("ls").foregroundStyle(c(theme.foreground)) }
                HStack(spacing: 4) { Text("src").foregroundStyle(c(theme.ansi[4])); Text("error").foregroundStyle(c(theme.highlight(.red))) }
                HStack(spacing: 3) { ForEach(1..<7) { RoundedRectangle(cornerRadius: 2).fill(c(theme.ansi[$0])).frame(width: 13, height: 7) } }
            }
            .font(.caption.monospaced()).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(c(theme.background), in: RoundedRectangle(cornerRadius: Style.smallCorner))
            .overlay(RoundedRectangle(cornerRadius: Style.smallCorner).strokeBorder(.primary.opacity(hovering ? 0.35 : 0.15)))
            .padding(3)
            .overlay(RoundedRectangle(cornerRadius: Style.smallCorner + 3).strokeBorder(Style.accent, lineWidth: 2).opacity(isSelected ? 1 : 0))
            Text(theme.name).lineLimit(1).truncationMode(.middle).font(.caption).fontWeight(isSelected ? .semibold : .regular).foregroundStyle(isSelected ? .primary : .secondary)
        }.contentShape(Rectangle()).onHover { hovering = $0 }.animation(Style.feedback, value: hovering)
    }
}

private struct HighlightSettings: View {
    @EnvironmentObject var state: AppState
    @State private var sample = "2026-12-23 ERROR 10.0.0.5:9092 connection refused, retrying… ok"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(L("Highlight keywords in the terminal (⌘⇧H)", "在終端標色關鍵字(⌘⇧H)"), isOn: $state.highlighting).toggleStyle(.switch).controlSize(.small)
            Text(L("Only changes how text looks, not what is copied, logged or read by scripts. Text already colored by a program is left alone. Rules higher in the list win.", "只改變顯示的顏色,不影響複製、紀錄和腳本。程式自己上色的文字維持原樣。排在上面的優先。"))
                .settingsNote()
            List {
                ForEach($state.highlightRules) { $rule in row($rule).padding(.vertical, 2).listRowSeparator(.hidden) }
                    .onMove { state.highlightRules.move(fromOffsets: $0, toOffset: $1) }
            }
            .scrollContentBackground(.hidden).background(Style.panel, in: RoundedRectangle(cornerRadius: Style.corner))
            .overlay(RoundedRectangle(cornerRadius: Style.corner).strokeBorder(Style.hairline))
            .disabled(!state.highlighting).opacity(state.highlighting ? 1 : 0.5)
            HStack {
                Button { state.highlightRules.append(HighlightRule()) } label: { Label(L("Add", "新增"), systemImage: "plus") }.buttonStyle(QuietButton())
                Spacer()
                Button(L("Restore Defaults…", "恢復預設…")) { confirmReset = true }.buttonStyle(QuietButton()).disabled(state.highlightRules == HighlightRule.defaults)
            }
            .confirmationDialog(L("Restore the default highlighting rules?", "恢復成預設的標色規則?"), isPresented: $confirmReset) {
                Button(L("Restore Defaults", "恢復預設"), role: .destructive) { state.highlightRules = HighlightRule.defaults }
            } message: { Text(L("Rules you added or changed will be lost.", "你新增或修改的規則會消失。")) }
            Text(L("Try It", "試試看")).font(.headline).padding(.top, 6)
            TextField(L("Try It", "試試看"), text: $sample).textFieldStyle(.roundedBorder)
            Text(colored).font(.body.monospaced()).lineLimit(2).modifier(TerminalSample())
        }.padding(20)
    }

    @State private var confirmReset = false

    private func row(_ rule: Binding<HighlightRule>) -> some View {
        let r = rule.wrappedValue
        let problem: String? = state.slowRules.contains(r.id) ? L("This regular expression is too slow and has been paused. Edit it to enable it again.", "這個正規表示式太慢,已暫停使用。修改後會重新啟用。")
            : isInvalid(r) ? L("Invalid regular expression", "正規表示式有誤") : nil
        return HStack(spacing: 8) {
            Toggle(L("Enabled", "啟用"), isOn: rule.isEnabled).labelsHidden()
            Menu {
                ForEach(HighlightRule.Color.allCases) { c in Button(c.label) { rule.wrappedValue.color = c } }
            } label: { Circle().fill(UIColor(nsColor: Theme.color(Theme.current.highlight(r.color)))).frame(width: 14, height: 14) }
                .buttonStyle(.plain).help(L("Color: \(r.color.label)", "顏色:\(r.color.label)")).accessibilityLabel(L("Color: \(r.color.label)", "顏色:\(r.color.label)"))
            TextField(r.isRegex ? L("Regular expression", "正規表示式") : L("Keywords, separated by commas", "關鍵字,用逗號分隔"), text: rule.pattern).textFieldStyle(.roundedBorder)
                .font(r.isRegex ? .callout.monospaced() : .callout).autocorrectionDisabled()
            if let problem { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(problem).accessibilityLabel(problem) }
            Toggle(L("Regex", "正規"), isOn: rule.isRegex).toggleStyle(.checkbox).font(.caption).help(L("Treat as a regular expression, case sensitive", "當成正規表示式,區分大小寫"))
            Button { state.highlightRules.removeAll { $0.id == r.id } } label: { Image(systemName: "trash") }
                .buttonStyle(IconButton(size: 24)).help(L("Delete", "刪除")).accessibilityLabel(L("Delete", "刪除"))
        }
    }

    private func isInvalid(_ r: HighlightRule) -> Bool { do { _ = try r.compile(); return false } catch { return true } }

    private var colored: AttributedString {
        let text = NSMutableAttributedString(string: sample)
        text.addAttribute(.foregroundColor, value: Theme.color(Theme.current.foreground), range: NSRange(location: 0, length: text.length))
        for s in Highlighter(state.highlightRules).spans(in: sample) {
            text.addAttribute(.foregroundColor, value: Theme.color(Theme.current.highlight(s.color)), range: s.range)
        }
        return (try? AttributedString(text, including: \.appKit)) ?? AttributedString(sample)
    }
}
