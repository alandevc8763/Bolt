import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            AppearanceSettings().tabItem { Label("外觀", systemImage: "paintpalette") }
            HighlightSettings().tabItem { Label("標色", systemImage: "highlighter") }
        }
        .frame(width: 620, height: 500)
    }
}

private struct AppearanceSettings: View {
    @EnvironmentObject var state: AppState
    @State private var fonts: [(name: String, title: String)] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("佈景").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                ForEach(TerminalTheme.all) { theme in
                    Button { state.setTheme(theme.id) } label: { ThemeCard(theme: theme, isSelected: theme.id == state.themeID) }
                        .buttonStyle(.plain).accessibilityLabel(theme.name).accessibilityAddTraits(theme.id == state.themeID ? .isSelected : [])
                }
            }
            Divider().padding(.vertical, 4)
            Text("字型").font(.headline)
            HStack {
                Picker("字型", selection: Binding(get: { state.fontName }, set: { state.setFont(name: $0) })) {
                    Text("系統等寬字型").tag("")
                    ForEach(fonts, id: \.name) { Text($0.title).tag($0.name) }
                    if !state.fontName.isEmpty, !fonts.contains(where: { $0.name == state.fontName }) {
                        Text(state.fontName + (fonts.isEmpty ? "" : "(未安裝)")).tag(state.fontName)
                    }
                }.labelsHidden().frame(maxWidth: 280)
                Stepper(value: Binding(get: { state.fontSize }, set: { state.setFont(size: $0) }), in: 8...32, step: 1) {
                    Text("\(Int(state.fontSize)) pt").monospacedDigit()
                }
                Spacer()
            }
            Text("user@server:~$ 0O 1lI {} => != 中文測試").font(Font(Theme.font(name: state.fontName, size: state.fontSize) as CTFont))
                .lineLimit(1).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(UIColor(nsColor: Theme.color(Theme.current.foreground)))
                .background(UIColor(nsColor: Theme.background), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.primary.opacity(0.15)))
            Spacer(minLength: 0)
        }
        .padding(20)
        .onAppear { fonts = Theme.monospacedFonts() }
    }
}

private struct ThemeCard: View {
    let theme: TerminalTheme, isSelected: Bool

    private func c(_ v: UInt32) -> UIColor { UIColor(nsColor: Theme.color(v)) }

    var body: some View {
        VStack(spacing: 5) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) { Text("~$").foregroundStyle(c(theme.ansi[2])); Text("ls").foregroundStyle(c(theme.foreground)) }
                HStack(spacing: 4) { Text("src").foregroundStyle(c(theme.ansi[4])); Text("error").foregroundStyle(c(theme.highlight(.red))) }
                HStack(spacing: 3) { ForEach(1..<7) { RoundedRectangle(cornerRadius: 2).fill(c(theme.ansi[$0])).frame(width: 13, height: 7) } }
            }
            .font(.caption.monospaced()).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(c(theme.background), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(0.2)), lineWidth: isSelected ? 3 : 1))
            Text(theme.name).font(.caption).fontWeight(isSelected ? .semibold : .regular)
        }.contentShape(Rectangle())
    }
}

private struct HighlightSettings: View {
    @EnvironmentObject var state: AppState
    @State private var sample = "2026-12-23 ERROR 10.0.0.5:9092 connection refused, retrying… ok"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("在終端標色關鍵字(⌘⇧H)", isOn: $state.highlighting)
            Text("只改變顯示的顏色,不影響複製、紀錄和腳本。程式自己上色的文字維持原樣。排在上面的優先。")
                .font(.caption).foregroundStyle(.secondary)
            List {
                ForEach($state.highlightRules) { $rule in row($rule) }
                    .onMove { state.highlightRules.move(fromOffsets: $0, toOffset: $1) }
            }
            .disabled(!state.highlighting)
            HStack {
                Button { state.highlightRules.append(HighlightRule()) } label: { Label("新增", systemImage: "plus") }
                Spacer()
                Button("恢復預設…") { confirmReset = true }.disabled(state.highlightRules == HighlightRule.defaults)
            }
            .confirmationDialog("恢復成預設的標色規則?", isPresented: $confirmReset) {
                Button("恢復預設", role: .destructive) { state.highlightRules = HighlightRule.defaults }
            } message: { Text("你新增或修改的規則會消失。") }
            Divider()
            TextField("試試看", text: $sample).textFieldStyle(.roundedBorder)
            Text(colored).font(.body.monospaced()).lineLimit(2).padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(UIColor(nsColor: Theme.background), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.primary.opacity(0.15)))
        }.padding(20)
    }

    @State private var confirmReset = false

    private func row(_ rule: Binding<HighlightRule>) -> some View {
        let r = rule.wrappedValue
        let problem: String? = state.slowRules.contains(r.id) ? "這個正規表示式太慢,已暫停使用。修改後會重新啟用。"
            : isInvalid(r) ? "正規表示式有誤" : nil
        return HStack(spacing: 8) {
            Toggle("啟用", isOn: rule.isEnabled).labelsHidden()
            Menu {
                ForEach(HighlightRule.Color.allCases) { c in Button(c.label) { rule.wrappedValue.color = c } }
            } label: { Circle().fill(UIColor(nsColor: Theme.color(Theme.current.highlight(r.color)))).frame(width: 14, height: 14) }
                .buttonStyle(.plain).help("顏色:\(r.color.label)").accessibilityLabel("顏色:\(r.color.label)")
            TextField(r.isRegex ? "正規表示式" : "關鍵字,用逗號分隔", text: rule.pattern).textFieldStyle(.roundedBorder)
                .font(r.isRegex ? .callout.monospaced() : .callout).autocorrectionDisabled()
            if let problem { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(problem).accessibilityLabel(problem) }
            Toggle("正規", isOn: rule.isRegex).toggleStyle(.checkbox).font(.caption).help("當成正規表示式,區分大小寫")
            Button { state.highlightRules.removeAll { $0.id == r.id } } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless).help("刪除").accessibilityLabel("刪除")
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
