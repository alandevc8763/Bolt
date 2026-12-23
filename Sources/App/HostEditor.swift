import SwiftUI

struct HostEditor: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State var host: Host
    @State private var tagText = ""
    @State private var devices = SerialSettings.devices()

    private var resolved: Result<Launch, Error> { Result { try Launch.resolve(host, shell: ShellEnvironment.shared.shell) } }
    private var isValid: Bool { if case .success = resolved { return true } else { return false } }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("連線方式", selection: $host.kind) {
                        ForEach(HostKind.allCases) { Text($0.label).tag($0) }
                    }
                    TextField("名稱", text: $host.name, prompt: Text("選填"))
                    GroupField(scope: .hosts, path: $host.group)
                    TextField("標籤", text: $tagText, prompt: Text("選填,用逗號分隔"))
                }
                switch host.kind {
                case .ssh: ssh
                case .gcloud: gcloud
                case .aws: aws
                case .command:
                    Section {
                        TextField("指令", text: $host.command, prompt: Text("gcloud compute ssh my-vm --tunnel-through-iap"), axis: .vertical)
                            .lineLimit(3...8).font(.body.monospaced())
                    } footer: {
                        Text("用你的登入 shell 執行,PATH、alias 和 function 都可用。").foregroundStyle(.secondary)
                    }
                case .telnet:
                    Section {
                        address
                    } header: { Text("Telnet") } footer: {
                        Text("Telnet 沒有加密,密碼會以明文傳送。只用在信任的網路。").foregroundStyle(.secondary)
                    }
                case .serial: serial
                case .mainframe:
                    Section {
                        address
                        Toggle("使用 TLS", isOn: $host.useTLS)
                        TextField("LU 名稱", text: $host.luName, prompt: Text("選填"))
                        TextField("c3270 參數", text: $host.extraArgs, prompt: Text("-model 3279-4 -codepage cp937"))
                    } header: { Text("TN3270") } footer: {
                        Text("需要 c3270(brew install x3270)。").foregroundStyle(.secondary)
                    }
                case .local: EmptyView()
                }
                Section {
                    Picker("登入時執行腳本", selection: $host.loginScript) {
                        Text("無").tag("")
                        ForEach(state.scripts, id: \.self) { Text($0).tag($0) }
                        if !host.loginScript.isEmpty, !state.scripts.contains(host.loginScript) {
                            Text(host.loginScript + "(找不到)").tag(host.loginScript)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text("實際執行的指令").font(.caption).foregroundStyle(.secondary)
                switch resolved {
                case .success(let l): Text(l.preview).font(.callout.monospaced()).textSelection(.enabled).lineLimit(4)
                case .failure(let e): Text(e.localizedDescription).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 12)
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("儲存") { save(); dismiss() }.disabled(!isValid)
                Button("儲存並連線") { save(); dismiss(); state.open(host) }
                    .keyboardShortcut(.defaultAction).disabled(!isValid)
            }.padding(14)
        }
        .frame(width: 560, height: 640)
        .onAppear { tagText = host.tags.joined(separator: ", ") }
    }

    private func save() {
        host.tags = Tags.parse(tagText)
        state.upsert(host)
    }

    @ViewBuilder private var address: some View {
        TextField("主機", text: $host.address, prompt: Text("192.168.1.1"))
        TextField("連接埠", text: $host.port, prompt: Text("23"))
    }

    @ViewBuilder private var serial: some View {
        Section("序列埠") {
            TextField("裝置", text: $host.address, prompt: Text("/dev/cu.usbserial-0001"))
            Picker("偵測到的裝置", selection: $host.address) {
                Text("請選擇").tag("")
                ForEach(devices, id: \.self) { Text($0).tag($0) }
                if !host.address.isEmpty, !devices.contains(host.address) { Text("(手動輸入)").tag(host.address) }
            }
            TextField("鮑率", value: $host.serial.baud, format: .number.grouping(.never))
            Picker("資料位元", selection: $host.serial.dataBits) { ForEach(5..<9) { Text("\($0)").tag($0) } }
            Picker("同位檢查", selection: $host.serial.parity) {
                Text("無").tag(SerialSettings.Parity.none); Text("偶").tag(SerialSettings.Parity.even); Text("奇").tag(SerialSettings.Parity.odd)
            }
            Picker("停止位元", selection: $host.serial.stopBits) { Text("1").tag(1); Text("2").tag(2) }
            Picker("流量控制", selection: $host.serial.flow) {
                Text("無").tag(SerialSettings.Flow.none); Text("RTS/CTS").tag(SerialSettings.Flow.hardware); Text("XON/XOFF").tag(SerialSettings.Flow.software)
            }
            Picker("Enter 送出", selection: $host.serial.enter) {
                Text("CR").tag(SerialSettings.Enter.cr); Text("LF").tag(SerialSettings.Enter.lf); Text("CR LF").tag(SerialSettings.Enter.crlf)
            }
            Toggle("本機回顯", isOn: $host.serial.localEcho)
        }
    }

    @ViewBuilder private var ssh: some View {
        Section("SSH") {
            TextField("主機", text: $host.address, prompt: Text("example.com 或 SSH config 別名"))
            Picker("身分", selection: $host.identity) {
                Text("無").tag(UUID?.none)
                ForEach(state.identities) { Text($0.displayName).tag(UUID?.some($0.id)) }
                if let id = host.identity, !state.identities.contains(where: { $0.id == id }) { Text("(已刪除)").tag(UUID?.some(id)) }
            }
            let identity = state.identities.first { $0.id == host.identity }
            TextField("使用者", text: $host.user, prompt: Text(identity.map { $0.user.isEmpty ? "選填" : $0.user } ?? "選填"))
            TextField("連接埠", text: $host.port, prompt: Text("22"))
            TextField("金鑰檔", text: $host.identityFile, prompt: Text(identity.map { $0.keyFile.isEmpty ? "選填" : $0.keyFile } ?? "~/.ssh/id_ed25519"))
            TextField("跳板機", text: $host.jumpHost, prompt: Text("user@bastion"))
        }
        advanced
    }

    @ViewBuilder private var gcloud: some View {
        Section("Google Cloud") {
            TextField("執行個體", text: $host.address, prompt: Text("my-vm"))
            TextField("專案", text: $host.project, prompt: Text("gcloud 預設專案"))
            TextField("區域", text: $host.zone, prompt: Text("asia-east1-b"))
            TextField("使用者", text: $host.user, prompt: Text("選填"))
            Picker("連線路徑", selection: $host.route) { ForEach(GCloudRoute.allCases) { Text($0.label).tag($0) } }
            TextField("gcloud 參數", text: $host.gcloudArgs, prompt: Text("--ssh-key-expire-after=1h"))
        }
        advanced
    }

    @ViewBuilder private var aws: some View {
        Section("AWS Systems Manager") {
            TextField("執行個體 ID", text: $host.address, prompt: Text("i-0123456789abcdef0"))
            TextField("區域", text: $host.region, prompt: Text("profile 的預設區域"))
            TextField("Profile", text: $host.profile, prompt: Text("default"))
        }
        Section("進階") {
            TextField("登入後執行", text: $host.remoteCommand, prompt: Text("bash -l"))
            TextField("aws 參數", text: $host.awsArgs, prompt: Text("選填"))
        }
    }

    private var advanced: some View {
        Section("進階") {
            TextField("SSH 參數", text: $host.sshArgs, prompt: Text("-L 5432:localhost:5432"))
            TextField("登入後執行", text: $host.remoteCommand, prompt: Text("tmux attach || tmux"))
        }
    }
}
