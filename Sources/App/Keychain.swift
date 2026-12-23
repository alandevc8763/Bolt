import SwiftUI

/// The sheets of the keychain page.
enum KeychainEdit: Identifiable {
    case identity(Identity), generate, passphrase(SSHKey)
    var id: String {
        switch self {
        case .identity(let i): return i.id.uuidString
        case .generate: return "generate"
        case .passphrase(let k): return k.path
        }
    }
}

private func helperURL() throws -> URL {
    guard let url = Bundle.main.url(forAuxiliaryExecutable: Launch.helper) else { throw LaunchError("App 不完整,請重新建置 Bolt") }
    return url
}

private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

struct KeychainPage: View {
    @EnvironmentObject var state: AppState
    @State private var edit: KeychainEdit?
    @State private var keys: [SSHKey] = []
    @State private var deleting: Identity?

    var body: some View {
        VStack(spacing: 0) {
            PageBar {
                Button { edit = .identity(Identity()) } label: { Label("新增身分", systemImage: "plus") }
                Button { edit = .generate } label: { Label("產生金鑰", systemImage: "key") }
                Spacer()
                LayoutToggle()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if state.identities.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("身分").font(.headline)
                            Text("把使用者名稱、金鑰和密碼存成一個身分,讓多台主機共用。").foregroundStyle(.secondary)
                        }
                    } else {
                        CardGrid(title: "身分") { ForEach(state.identities, content: identityCard) }
                    }
                    if !keys.isEmpty { CardGrid(title: "金鑰") { ForEach(keys, content: keyCard) } }
                    Text("密碼與金鑰密語存在這台 Mac 的鑰匙圈,不會同步到 iCloud。金鑰檔留在原本的位置,Bolt 不會複製。")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(18).frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .onAppear(perform: reload)
        .sheet(item: $edit, onDismiss: reload) { e in
            switch e {
            case .identity(let i): IdentityEditor(identity: i, keys: keys)
            case .generate: KeyGenerator()
            case .passphrase(let k): PassphraseSheet(key: k)
            }
        }
        .confirmationDialog("刪除身分「\(deleting?.displayName ?? "")」?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("刪除", role: .destructive) { if let i = deleting { state.delete(i) } }
        } message: {
            Text("存在鑰匙圈的密碼會一併刪除,無法復原。金鑰檔不受影響。" + (uses(deleting) > 0 ? "\n使用它的 \(uses(deleting)) 台主機會改成沒有身分。" : ""))
        }
    }

    private func reload() { keys = SSHKey.all(also: state.identities.map(\.keyFile) + state.hosts.map(\.identityFile)) }
    private func uses(_ i: Identity?) -> Int { state.hosts.filter { $0.identity != nil && $0.identity == i?.id }.count }

    private func identityCard(_ i: Identity) -> some View {
        let parts = [i.name.trimmed.isEmpty ? "" : i.user, i.hasPassword ? "密碼" : "", i.keyFile.isEmpty ? "" : (i.keyFile as NSString).lastPathComponent]
        return Card(title: i.displayName, detail: (parts.filter { !$0.isEmpty } + ["\(uses(i)) 台主機"]).joined(separator: " · "),
                    symbol: "person.fill", color: UIColor(red: 0.42, green: 0.36, blue: 0.66)) {
            Button { edit = .identity(i) } label: { Image(systemName: "pencil") }.help("編輯").accessibilityLabel("編輯")
        }
        .onTapGesture(count: 2) { edit = .identity(i) }
        .contextMenu {
            Button("編輯…") { edit = .identity(i) }
            Button("刪除…", role: .destructive) { deleting = i }
        }
    }

    private func keyCard(_ k: SSHKey) -> some View {
        let name = SecretBroker.passphraseName(k.path), saved = state.secretNames.contains(name)
        let status = k.isExposed ? "權限太開放,ssh 會拒絕使用" : !k.isEncrypted ? "沒有密語" : saved ? "已記住密語" : "有密語"
        return Card(title: k.name, detail: k.type + " · " + status, symbol: "key.fill",
                    color: k.isExposed ? .orange : UIColor(red: 0.08, green: 0.44, blue: 0.40)) {
            Button { copyPublicKey(k) } label: { Image(systemName: "doc.on.doc") }.help("複製公鑰").accessibilityLabel("複製公鑰")
        }
        .help(k.path + (k.fingerprint.isEmpty ? "" : "\n" + k.fingerprint) + (k.comment.isEmpty ? "" : "\n" + k.comment))
        .contextMenu {
            Button("複製公鑰") { copyPublicKey(k) }
            Button("複製指紋") { copy(k.fingerprint) }.disabled(k.fingerprint.isEmpty)
            Button("用這把金鑰新增身分…") { var i = Identity(); i.name = k.name; i.keyFile = k.path; edit = .identity(i) }
            if k.isEncrypted {
                Divider()
                Button(saved ? "更新密語…" : "記住密語…") { edit = .passphrase(k) }
                if saved { Button("忘記密語") { state.setSecret(nil, for: name) } }
            }
            Divider()
            Button("在 Finder 顯示") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: k.path)]) }
        }
    }

    private func copyPublicKey(_ k: SSHKey) {
        if let pub = try? String(contentsOfFile: k.path + ".pub", encoding: .utf8) { copy(pub.trimmed); return }
        guard !k.isEncrypted else { state.errorMessage = "找不到 \(k.name).pub,而這把金鑰有密語,無法直接產生公鑰。"; return }
        do { copy(try SSHKey.publicKey(k.path, passphrase: "", helper: helperURL())) } catch { state.errorMessage = error.localizedDescription }
    }
}

private struct SheetButtons: View {
    @Environment(\.dismiss) private var dismiss
    let title: String, enabled: Bool, error: String?
    var busy = false
    let action: () -> Void
    var body: some View {
        Divider()
        HStack {
            if let error { Text(error).font(.callout).foregroundStyle(.orange).lineLimit(3) }
            if busy { ProgressView().controlSize(.small) }
            Spacer()
            Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Button(title, action: action).keyboardShortcut(.defaultAction).disabled(!enabled || busy)
        }.padding(14)
    }
}

private struct IdentityEditor: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State var identity: Identity
    let keys: [SSHKey]
    @State private var password = ""
    @State private var forget = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("名稱", text: $identity.name, prompt: Text("選填"))
                TextField("使用者", text: $identity.user, prompt: Text("root"))
                Picker("金鑰", selection: $identity.keyFile) {
                    Text("無").tag("")
                    ForEach(keys) { Text($0.name).tag($0.path) }
                    if !identity.keyFile.isEmpty, !keys.contains(where: { $0.path == identity.keyFile }) { Text(identity.keyFile).tag(identity.keyFile) }
                }
                Section {
                    SecureField("密碼", text: $password, prompt: Text(identity.hasPassword && !forget ? "已儲存,留空表示不變" : "選填"))
                    if identity.hasPassword { Toggle("移除已儲存的密碼", isOn: $forget) }
                } footer: {
                    Text("只會在 ssh 詢問這台主機的密碼時自動填入一次。密碼錯誤時會回到終端讓你輸入。").foregroundStyle(.secondary)
                }
            }.formStyle(.grouped)
            SheetButtons(title: "儲存", enabled: !identity.user.trimmed.isEmpty || !identity.keyFile.isEmpty, error: error) {
                do { try state.upsert(identity, password: forget ? .some(nil) : password.isEmpty ? nil : .some(password)); dismiss() }
                catch { self.error = error.localizedDescription }
            }
        }.frame(width: 460, height: 380)
    }
}

private struct KeyGenerator: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var kind = SSHKey.Kind.ed25519
    @State private var name = "id_ed25519"
    @State private var comment = ""
    @State private var passphrase = ""
    @State private var again = ""
    @State private var remember = true
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Picker("類型", selection: $kind) { ForEach(SSHKey.Kind.allCases) { Text($0.label).tag($0) } }
                TextField("檔名", text: $name)
                TextField("註解", text: $comment, prompt: Text("選填,會寫在公鑰裡"))
                Section {
                    SecureField("密語", text: $passphrase, prompt: Text("選填"))
                    if !passphrase.isEmpty {
                        SecureField("再輸入一次", text: $again)
                        Toggle("記在鑰匙圈", isOn: $remember)
                    }
                } footer: { Text("金鑰會存到 ~/.ssh,不會覆蓋現有的檔案。").foregroundStyle(.secondary) }
            }.formStyle(.grouped)
            .onChange(of: kind) { old, new in if name == "id_" + old.rawValue { name = "id_" + new.rawValue } }
            SheetButtons(title: "產生", enabled: !name.trimmed.isEmpty && passphrase == again, error: passphrase != again && !again.isEmpty ? "兩次輸入的密語不同" : error, busy: busy, action: generate)
        }.frame(width: 460, height: 400)
    }

    private func generate() {
        let file = name.trimmed
        guard !file.contains("/"), !file.hasPrefix("."), !file.hasPrefix("-"), !file.hasSuffix(".pub") else { error = "檔名的格式不正確"; return }
        guard passphrase.isEmpty || passphrase.count >= 5 else { error = "密語至少要 5 個字元"; return }
        let path = NSHomeDirectory() + "/.ssh/" + file, (k, c, p) = (kind, comment, passphrase)
        busy = true; error = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try SSHKey.generate(k, at: path, comment: c, passphrase: p, helper: helperURL()) }
            DispatchQueue.main.async {
                busy = false
                switch result {
                case .failure(let e): error = e.localizedDescription
                case .success:
                    if !p.isEmpty, remember { state.setSecret(p, for: SecretBroker.passphraseName(path)) }
                    dismiss()
                }
            }
        }
    }
}

private struct PassphraseSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let key: SSHKey
    @State private var passphrase = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                SecureField("「\(key.name)」的密語", text: $passphrase)
                Text("會先確認密語正確,再存進鑰匙圈。").font(.callout).foregroundStyle(.secondary)
            }.formStyle(.grouped)
            SheetButtons(title: "儲存", enabled: !passphrase.isEmpty, error: error, busy: busy) {
                let p = passphrase, path = key.path
                busy = true; error = nil
                DispatchQueue.global(qos: .userInitiated).async {
                    let result = Result { try SSHKey.publicKey(path, passphrase: p, helper: helperURL()) }
                    DispatchQueue.main.async {
                        busy = false
                        if case .failure(let e) = result { error = e.localizedDescription; return }
                        state.setSecret(p, for: SecretBroker.passphraseName(path))
                        dismiss()
                    }
                }
            }
        }.frame(width: 420, height: 210)
    }
}

// MARK: Known hosts

struct KnownHostsPage: View {
    @EnvironmentObject var state: AppState
    @State private var entries: [KnownHost] = []
    @State private var selection = Set<String>()
    @State private var query = ""
    @State private var deleting: [KnownHost] = []

    var body: some View {
        let q = query.trimmed
        let shown = q.isEmpty ? entries : entries.filter { $0.matches(q) }
        VStack(spacing: 0) {
            PageBar {
                TextField("搜尋主機或指紋", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 300)
                Text("\(shown.count) 筆").foregroundStyle(.secondary)
                Spacer()
                Button("刪除…") { deleting = shown.filter { selection.contains($0.id) } }.disabled(!shown.contains { selection.contains($0.id) })
            }
            if shown.isEmpty {
                Text(q.isEmpty ? "還沒有記錄任何主機金鑰。" : "找不到符合的主機。\n已雜湊的項目要輸入完整的主機名稱才找得到。")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).padding(58)
                Spacer()
            } else {
                List(shown, selection: $selection) { e in
                    HStack(spacing: 10) {
                        Image(systemName: e.marker == "@revoked" ? "xmark.shield" : "checkmark.shield").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.title).lineLimit(1)
                            Text(e.keys[0].fingerprint).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text(([e.marker] + e.keys.map(\.type)).filter { !$0.isEmpty }.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                    .help(e.keys.map { $0.type + "  " + $0.fingerprint }.joined(separator: "\n") + "\n" + e.file)
                    .contextMenu {
                        let targets = selection.contains(e.id) ? shown.filter { selection.contains($0.id) } : [e]
                        Button("複製指紋") { copy(targets.flatMap(\.keys).map { $0.type + " " + $0.fingerprint }.joined(separator: "\n")) }
                        Divider()
                        Button(targets.count == 1 ? "刪除…" : "刪除 \(targets.count) 筆…", role: .destructive) { deleting = targets }
                    }
                }.scrollContentBackground(.hidden)
            }
        }
        .onAppear { entries = KnownHost.load() }
        .confirmationDialog(deleting.count == 1 ? "刪除「\(deleting[0].title)」的主機金鑰?" : "刪除 \(deleting.count) 筆主機金鑰?",
                            isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } })) {
            Button("刪除", role: .destructive) {
                do { try KnownHost.remove(deleting) } catch { state.errorMessage = error.localizedDescription }
                selection = []; entries = KnownHost.load()
            }
        } message: { Text("會修改 ~/.ssh 裡的檔案,原本的內容另存成 .bolt-backup。下次連線時 ssh 會重新詢問是否信任;主機金鑰無故改變時,請先確認不是連到冒充的機器。") }
    }
}

// MARK: Tags

/// Naming a new tag for some hosts, or renaming one everywhere.
struct TagEdit: Identifiable {
    enum Action { case add(Set<String>), rename(String) }
    let id = UUID()
    let action: Action
}

struct TagChip: View {
    private static let colors: [UIColor] = [.blue, .purple, .pink, .red, .orange, .green, .teal, .indigo]
    let tag: String
    var selected = true

    var body: some View {
        let color = Self.colors[Tags.colorIndex(tag, of: Self.colors.count)]
        Text(tag).font(.caption).lineLimit(1).padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(selected ? 0.32 : 0.12), in: Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(selected ? 0.8 : 0.35)))
    }
}

/// Narrows the host list to hosts that have every chosen tag.
struct TagBar: View {
    @EnvironmentObject var state: AppState
    @Binding var chosen: Set<String>
    @State private var removing: String?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Image(systemName: "tag").foregroundStyle(.secondary)
                ForEach(state.allTags, id: \.self) { tag in
                    Button { chosen.formSymmetricDifference([tag]) } label: { TagChip(tag: tag, selected: chosen.contains(tag)) }
                        .buttonStyle(.plain).accessibilityAddTraits(chosen.contains(tag) ? .isSelected : [])
                        .contextMenu {
                            Button("重新命名…") { state.tagEdit = TagEdit(action: .rename(tag)) }
                            Button("移除標籤…", role: .destructive) { removing = tag }
                        }
                }
                if !chosen.isEmpty { Button("清除") { chosen = [] }.buttonStyle(.link) }
            }.padding(.horizontal, 18).padding(.vertical, 7)
        }
        Divider()
            .confirmationDialog("從所有主機移除標籤「\(removing ?? "")」?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
                Button("移除", role: .destructive) { if let t = removing { state.replaceTag(t, with: nil); chosen.remove(t) } }
            } message: { Text("主機本身不受影響。") }
    }
}

struct TagMenu: View {
    @EnvironmentObject var state: AppState
    let items: Set<String>, hosts: [Host]

    var body: some View {
        Menu("標籤") {
            ForEach(state.allTags, id: \.self) { tag in
                let on = hosts.allSatisfy { Tags.has($0.tags, tag) }
                Toggle(tag, isOn: Binding(get: { on }, set: { state.setTag(tag, $0, on: items) }))
            }
            if !state.allTags.isEmpty { Divider() }
            Button("新增標籤…") { state.tagEdit = TagEdit(action: .add(items)) }
        }
    }
}

struct TagNameSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let edit: TagEdit
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if case .add = edit.action { Text("新增標籤").font(.headline) } else { Text("重新命名標籤").font(.headline) }
            TextField("標籤", text: $name).textFieldStyle(.roundedBorder).onSubmit(save)
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("儲存", action: save).keyboardShortcut(.defaultAction).disabled(Tags.parse(name).isEmpty)
            }
        }
        .padding(18).frame(width: 320)
        .onAppear { if case .rename(let t) = edit.action { name = t } }
    }

    private func save() {
        let names = Tags.parse(name)
        guard let first = names.first else { return }
        switch edit.action {
        case .add(let items): names.forEach { state.setTag($0, true, on: items) }
        case .rename(let old): state.replaceTag(old, with: first)
        }
        dismiss()
    }
}
