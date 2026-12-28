import SwiftUI

struct HostEditor: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State var host: Host
    @State private var tagText = ""
    @State private var devices = SerialSettings.devices()
    @StateObject private var test = ConnectionTest()

    private var resolved: Result<Launch, Error> { Result { try Launch.resolve(host, shell: ShellEnvironment.shared.shell).keepingAlive(host, sshConfig: host.reconnects(byDefault: Session.reconnectsTerminals) ? SSHConfig.text : nil) } }
    private var probe: Result<ConnectionProbe, Error> { Result { try ConnectionProbe(host) } }
    private var isValid: Bool { if case .success = resolved { return true } else { return false } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                IconTile(symbol: host.kind.symbol, color: host.kind.color, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.hosts.contains { $0.id == host.id } ? L("Edit Host", "編輯主機") : L("New Host", "新增主機")).font(.headline)
                    Text(host.name.isEmpty && host.address.isEmpty ? host.kind.label : host.kind.label + " · " + host.displayName).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }.padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 4)
            Form {
                Section {
                    Picker(L("Connection", "連線方式"), selection: $host.kind) {
                        ForEach(HostKind.allCases) { Text($0.label).tag($0) }
                    }
                    TextField(L("Name", "名稱"), text: $host.name, prompt: Text(L("Optional", "選填")))
                    GroupField(scope: .hosts, path: $host.group)
                    Picker(L("Color", "顏色"), selection: $host.color) { ColorChoices(inherit: L("Same as Group", "跟隨群組")) }
                    TextField(L("Tags", "標籤"), text: $tagText, prompt: Text(L("Optional, separated by commas", "選填,用逗號分隔")))
                }
                switch host.kind {
                case .ssh: ssh
                case .gcloud: gcloud
                case .aws: aws
                case .command:
                    Section {
                        TextField(L("Command", "指令"), text: $host.command, prompt: Text("gcloud compute ssh my-vm --tunnel-through-iap"), axis: .vertical)
                            .lineLimit(3...8).font(.body.monospaced())
                    } footer: {
                        Text(L("Runs in your login shell, so PATH, aliases and functions work.", "用你的登入 shell 執行,PATH、alias 和 function 都可用。")).foregroundStyle(.secondary)
                    }
                case .telnet:
                    Section {
                        address
                    } header: { Text("Telnet") } footer: {
                        Text(L("Telnet is not encrypted and sends passwords in plain text. Use it only on networks you trust.", "Telnet 沒有加密,密碼會以明文傳送。只用在信任的網路。")).foregroundStyle(.secondary)
                    }
                case .serial: serial
                case .mainframe:
                    Section {
                        address
                        Toggle(L("Use TLS", "使用 TLS"), isOn: $host.useTLS)
                        TextField(L("LU Name", "LU 名稱"), text: $host.luName, prompt: Text(L("Optional", "選填")))
                        TextField(L("c3270 Options", "c3270 參數"), text: $host.extraArgs, prompt: Text("-model 3279-4 -codepage cp937"))
                    } header: { Text("TN3270") } footer: {
                        Text(L("Requires c3270 (brew install x3270).", "需要 c3270(brew install x3270)。")).foregroundStyle(.secondary)
                    }
                case .local: EmptyView()
                }
                Section {
                    Picker(L("Script at Login", "登入時執行腳本"), selection: $host.loginScript) {
                        Text(L("None", "無")).tag("")
                        ForEach(state.scripts, id: \.self) { Text($0).tag($0) }
                        if !host.loginScript.isEmpty, !state.scripts.contains(host.loginScript) {
                            Text(host.loginScript + L("(not found)", "(找不到)")).tag(host.loginScript)
                        }
                    }
                    if host.transport != nil {
                        Toggle(L("Reconnect After a Drop", "斷線後自動重連"), isOn: Binding(get: { host.reconnects(byDefault: Session.reconnectsTerminals) }, set: { host.autoReconnect = $0 }))
                        if host.repeatsWork {
                            Text(L("Each reconnect runs the command or script above again.", "每次重連都會再執行一次上面的指令或腳本。")).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Command that will run", "實際執行的指令")).font(.caption).foregroundStyle(.secondary)
                switch resolved {
                case .success(let l): Text(l.preview).font(.callout.monospaced()).textSelection(.enabled).lineLimit(4)
                case .failure(let e): Text(e.localizedDescription).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 12)
            if case .failed(let reason) = test.state {
                Label(reason, systemImage: "xmark.circle.fill").foregroundStyle(.red).font(.callout).textSelection(.enabled).lineLimit(5).help(reason)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 10)
            }
            HStack {
                ConnectionTestButton(test: test, host: host, probe: probe)
                Spacer()
                Button(L("Cancel", "取消"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(QuietButton())
                Button(L("Save", "儲存")) { save(); dismiss() }
                    .keyboardShortcut(.defaultAction).buttonStyle(PrimaryButton()).disabled(!isValid)
            }.padding(14)
        }
        .frame(width: 560, height: 680)
        .onAppear { tagText = host.tags.joined(separator: ", ") }
        .onDisappear { test.cancel() }
        // A result only holds for the settings it was made with.
        .onChange(of: try? probe.get()) { test.cancel() }
        .onChange(of: host.identity) { test.cancel() }
    }

    private func save() {
        host.tags = Tags.parse(tagText)
        state.upsert(host)
    }

    @ViewBuilder private var address: some View {
        TextField(L("Host", "主機"), text: $host.address, prompt: Text("192.168.1.1"))
        TextField(L("Port", "連接埠"), text: $host.port, prompt: Text("23"))
    }

    @ViewBuilder private var serial: some View {
        Section(L("Serial Port", "序列埠")) {
            TextField(L("Device", "裝置"), text: $host.address, prompt: Text("/dev/cu.usbserial-0001"))
            Picker(L("Detected Devices", "偵測到的裝置"), selection: $host.address) {
                Text(L("Choose…", "請選擇")).tag("")
                ForEach(devices, id: \.self) { Text($0).tag($0) }
                if !host.address.isEmpty, !devices.contains(host.address) { Text(L("(enter manually)", "(手動輸入)")).tag(host.address) }
            }
            TextField(L("Baud Rate", "鮑率"), value: $host.serial.baud, format: .number.grouping(.never))
            Picker(L("Data Bits", "資料位元"), selection: $host.serial.dataBits) { ForEach(5..<9) { Text("\($0)").tag($0) } }
            Picker(L("Parity", "同位檢查"), selection: $host.serial.parity) {
                Text(L("None", "無")).tag(SerialSettings.Parity.none); Text(L("Even", "偶")).tag(SerialSettings.Parity.even); Text(L("Odd", "奇")).tag(SerialSettings.Parity.odd)
            }
            Picker(L("Stop Bits", "停止位元"), selection: $host.serial.stopBits) { Text("1").tag(1); Text("2").tag(2) }
            Picker(L("Flow Control", "流量控制"), selection: $host.serial.flow) {
                Text(L("None", "無")).tag(SerialSettings.Flow.none); Text("RTS/CTS").tag(SerialSettings.Flow.hardware); Text("XON/XOFF").tag(SerialSettings.Flow.software)
            }
            Picker(L("Enter Sends", "Enter 送出"), selection: $host.serial.enter) {
                Text("CR").tag(SerialSettings.Enter.cr); Text("LF").tag(SerialSettings.Enter.lf); Text("CR LF").tag(SerialSettings.Enter.crlf)
            }
            Toggle(L("Local Echo", "本機回顯"), isOn: $host.serial.localEcho)
        }
    }

    @ViewBuilder private var ssh: some View {
        Section("SSH") {
            TextField(L("Host", "主機"), text: $host.address, prompt: Text(L("example.com or an SSH config alias", "example.com 或 SSH config 別名")))
            Picker(L("Identity", "身分"), selection: $host.identity) {
                Text(L("None", "無")).tag(UUID?.none)
                ForEach(state.identities) { Text($0.displayName).tag(UUID?.some($0.id)) }
                if let id = host.identity, !state.identities.contains(where: { $0.id == id }) { Text(L("(deleted)", "(已刪除)")).tag(UUID?.some(id)) }
            }
            let identity = state.identities.first { $0.id == host.identity }
            TextField(L("User", "使用者"), text: $host.user, prompt: Text(identity.map { $0.user.isEmpty ? L("Optional", "選填") : $0.user } ?? L("Optional", "選填")))
            TextField(L("Port", "連接埠"), text: $host.port, prompt: Text("22"))
            TextField(L("Key File", "金鑰檔"), text: $host.identityFile, prompt: Text(identity.map { $0.keyFile.isEmpty ? L("Optional", "選填") : $0.keyFile } ?? "~/.ssh/id_ed25519"))
            TextField(L("Jump Host", "跳板機"), text: $host.jumpHost, prompt: Text("user@bastion"))
        }
        advanced
    }

    @ViewBuilder private var gcloud: some View {
        Section("Google Cloud") {
            TextField(L("Instance", "執行個體"), text: $host.address, prompt: Text("my-vm"))
            TextField(L("Project", "專案"), text: $host.project, prompt: Text(L("gcloud default project", "gcloud 預設專案")))
            TextField(L("Zone", "區域"), text: $host.zone, prompt: Text("asia-east1-b"))
            TextField(L("User", "使用者"), text: $host.user, prompt: Text(L("Optional", "選填")))
            Picker(L("Route", "連線路徑"), selection: $host.route) { ForEach(GCloudRoute.allCases) { Text($0.label).tag($0) } }
            TextField(L("gcloud Options", "gcloud 參數"), text: $host.gcloudArgs, prompt: Text("--ssh-key-expire-after=1h"))
        }
        advanced
    }

    @ViewBuilder private var aws: some View {
        Section("AWS Systems Manager") {
            TextField(L("Instance ID", "執行個體 ID"), text: $host.address, prompt: Text("i-0123456789abcdef0"))
            TextField(L("Region", "區域"), text: $host.region, prompt: Text(L("Default region of the profile", "profile 的預設區域")))
            TextField("Profile", text: $host.profile, prompt: Text("default"))
        }
        Section {
            TextField(L("User", "使用者"), text: $host.user, prompt: Text("ec2-user"))
            TextField(L("Key File", "金鑰檔"), text: $host.identityFile, prompt: Text(L("Empty uses a temporary key", "留空就用臨時金鑰")))
        } header: { Text(L("File Transfer", "檔案傳輸")) } footer: { Text(AWSFilesSetup.explanation).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
        Section(L("Advanced", "進階")) {
            TextField(L("Run After Login", "登入後執行"), text: $host.remoteCommand, prompt: Text("bash -l"))
            TextField(L("aws Options", "aws 參數"), text: $host.awsArgs, prompt: Text(L("Optional", "選填")))
        }
    }

    private var advanced: some View {
        Section(L("Advanced", "進階")) {
            TextField(L("SSH Options", "SSH 參數"), text: $host.sshArgs, prompt: Text("-L 5432:localhost:5432"))
            TextField(L("Run After Login", "登入後執行"), text: $host.remoteCommand, prompt: Text("tmux attach || tmux"))
        }
    }
}
