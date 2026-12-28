import SwiftUI
import UniformTypeIdentifiers

extension UTType { static let iTermColors = UTType(filenameExtension: "itermcolors", conformingTo: .propertyList) ?? .propertyList }

extension AppState {
    /// Adds themes published for iTerm2.
    func importThemes() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.allowedContentTypes = [.iTermColors]
        p.prompt = L("Import", "匯入")
        p.message = L("Choose iTerm2 color schemes (.itermcolors)", "選擇 iTerm2 配色檔(.itermcolors)")
        p.begin { [self] in if $0 == .OK { importThemes(p.urls) } }
    }

    func importThemes(_ urls: [URL]) {
        var problems: [String] = []
        for url in urls {
            do { save(try TerminalTheme(iTerm: Data(contentsOf: url), name: url.deletingPathExtension().lastPathComponent)) }
            catch { problems.append("\(url.lastPathComponent)\(L(": ", ":"))\(error.localizedDescription)") }
        }
        if !problems.isEmpty { Self.themeProblem(problems.joined(separator: "\n")) }
    }

    func export(_ theme: TerminalTheme) {
        let p = NSSavePanel()
        p.allowedContentTypes = [.iTermColors]
        p.nameFieldStringValue = theme.name + ".itermcolors"
        p.begin {
            guard $0 == .OK, let url = p.url else { return }
            do { try theme.iTermData().write(to: url, options: .atomic) } catch { Self.themeProblem(error.localizedDescription) }
        }
    }

    /// Beside Settings, where the main window's alert would not be noticed.
    private static func themeProblem(_ text: String) {
        let alert = NSAlert()
        alert.messageText = L("Something Went Wrong", "發生問題"); alert.informativeText = text
        alert.runModal()
    }
}

/// Edits a copy; nothing changes until it is saved.
struct ThemeEditor: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State var theme: TerminalTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(state.customThemes.contains { $0.id == theme.id } ? L("Edit Theme", "編輯佈景") : L("New Theme", "新增佈景")).font(.headline)
            TextField(L("Name", "名稱"), text: $theme.name).textFieldStyle(.roundedBorder)
            HStack(spacing: 18) {
                well(L("Background", "背景"), $theme.background)
                well(L("Text", "文字"), $theme.foreground)
                well(L("Accent", "強調色"), $theme.accent)
            }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                row(L("Normal", "一般"), 0)
                row(L("Bright", "亮色"), 8)
            }
            sample
            Group {
                if theme.isHardToRead { warning(L("The text is hard to read on this background.", "文字和背景的顏色太接近,不容易閱讀。")) }
                else if !theme.hiddenColors.isEmpty { warning(L("Hard to see on this background: ", "在這個背景上不明顯:") + theme.hiddenColors.map(Self.name).joined(separator: L(", ", "、"))) }
                else { Text(L("The accent is used for buttons and the cursor.", "強調色用在按鈕和游標。")).foregroundStyle(.secondary) }
            }.font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(L("Cancel", "取消"), role: .cancel) { close() }.keyboardShortcut(.cancelAction).buttonStyle(QuietButton())
                Button(L("Save and Use", "儲存並使用")) { save() }.keyboardShortcut(.defaultAction).buttonStyle(PrimaryButton()).disabled(theme.name.trimmed.isEmpty)
            }
        }
        .padding(18).frame(width: 520)
        .onChange(of: theme.background) { theme.isLight = TerminalTheme.isLight(theme.background) }
    }

    private func save() { theme.name = theme.name.trimmed; state.save(theme); close() }
    private func close() { NSColorPanel.shared.close(); dismiss() }

    static func name(_ i: Int) -> String {
        let names = [L("Black", "黑"), L("Red", "紅"), L("Green", "綠"), L("Yellow", "黃"), L("Blue", "藍"), L("Magenta", "洋紅"), L("Cyan", "青"), L("White", "白")]
        return i < 8 ? names[i] : L("Bright \(names[i - 8])", "亮\(names[i - 8])")
    }

    private func binding(_ value: Binding<UInt32>) -> Binding<UIColor> {
        Binding(get: { UIColor(nsColor: Theme.color(value.wrappedValue)) }, set: { c in
            guard let s = NSColor(c).usingColorSpace(.sRGB) else { return }
            value.wrappedValue = [s.redComponent, s.greenComponent, s.blueComponent].reduce(0) { $0 << 8 | UInt32((min(1, max(0, $1)) * 255).rounded()) }
        })
    }

    private func well(_ title: String, _ value: Binding<UInt32>) -> some View {
        HStack(spacing: 6) { ColorPicker(title, selection: binding(value), supportsOpacity: false).labelsHidden(); Text(title) }.help(TerminalTheme.hex(value.wrappedValue))
    }

    private func row(_ title: String, _ start: Int) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).fixedSize()
            ForEach(start..<start + 8, id: \.self) { i in
                ColorPicker(Self.name(i), selection: binding($theme.ansi[i]), supportsOpacity: false).labelsHidden().help("\(Self.name(i)) \(TerminalTheme.hex(theme.ansi[i]))")
            }
        }
    }

    private var sample: some View {
        func c(_ v: UInt32) -> UIColor { UIColor(nsColor: Theme.color(v)) }
        let a = theme.ansi, shape = RoundedRectangle(cornerRadius: Style.corner)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 0) { Text("user@server").foregroundStyle(c(a[2])); Text(":"); Text("~/src").foregroundStyle(c(a[4])); Text("$ ls -l "); c(theme.accent).frame(width: 8, height: 15) }
            HStack(spacing: 12) { Text("docs").foregroundStyle(c(a[4])); Text("run.sh").foregroundStyle(c(a[2])); Text("logo.png").foregroundStyle(c(a[5])); Text("link").foregroundStyle(c(a[6])); Text("# 0.7").foregroundStyle(c(a[8])) }
            HStack(spacing: 12) { Text("ERROR refused").foregroundStyle(c(theme.highlight(.red))); Text("WARN retry").foregroundStyle(c(theme.highlight(.yellow))); Text("10.0.0.5").foregroundStyle(c(theme.highlight(.cyan))) }
        }
        .font(.callout.monospaced()).foregroundStyle(c(theme.foreground)).padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(c(theme.background), in: shape).overlay(shape.strokeBorder(Style.hairline)).accessibilityHidden(true)
    }

    private func warning(_ text: String) -> some View { Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
}
