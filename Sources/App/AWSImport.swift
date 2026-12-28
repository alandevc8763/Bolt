import SwiftUI

/// Lists the instances Systems Manager can reach. Nothing is queried until asked, because
/// the profiles may belong to unrelated accounts.
struct AWSImport: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var profiles: [String] = []
    @State private var profile = ""
    @State private var region = ""
    @State private var found: [AWS.Instance]?
    /// What `found` was listed with; the fields may have been edited since.
    @State private var source = (profile: "", region: "")
    @State private var selected = Set<String>()
    @State private var filter = ""
    @State private var loading = false
    @State private var error: String?

    private var shown: [AWS.Instance] {
        (found ?? []).filter { filter.isEmpty || ($0.name + " " + $0.id).localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("Import from AWS", "從 AWS 匯入")).font(.headline)
                HStack {
                    Picker("Profile", selection: $profile) {
                        Text(L("Choose…", "請選擇")).tag("")
                        ForEach(profiles, id: \.self) { Text($0).tag($0) }
                    }
                    TextField(L("Region", "區域"), text: $region, prompt: Text("ap-northeast-1")).textFieldStyle(.roundedBorder).frame(width: 140)
                    Button(L("Load", "讀取"), action: load).disabled(profile.isEmpty || region.trimmed.isEmpty || loading)
                }
                if found?.isEmpty == false { TextField(L("Filter instances", "篩選執行個體"), text: $filter).textFieldStyle(.roundedBorder) }
            }.padding(16)
            Divider()
            Group {
                if let error {
                    ScrollView { Text(error).textSelection(.enabled).padding() }
                } else if loading {
                    ProgressView(L("Loading…", "正在讀取…"))
                } else if found == nil {
                    Text(L("Choose a profile and region, then click Load", "選擇 profile 和區域後按「讀取」")).foregroundStyle(.secondary)
                } else if found?.isEmpty == true {
                    Text(L("No instances in this region are connected to Systems Manager", "這個區域沒有連上 Systems Manager 的執行個體")).foregroundStyle(.secondary)
                } else {
                    List(shown, selection: $selected) { i in
                        HStack {
                            Circle().fill(i.isOnline ? UIColor.green : .secondary).frame(width: 7, height: 7)
                            Text(i.name)
                            Spacer()
                            Text([i.id == i.name ? "" : i.id, i.platform].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Button(L("Select All", "全選")) { selected = Set(shown.map(\.id)) }.disabled(shown.isEmpty)
                Spacer()
                Button(L("Cancel", "取消"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(QuietButton())
                Button(L("Import \(selected.count)", "匯入 \(selected.count) 台")) {
                    state.add((found ?? []).filter { selected.contains($0.id) }.map { AWS.host(for: $0, profile: source.profile, region: source.region) })
                    dismiss()
                }.keyboardShortcut(.defaultAction).buttonStyle(PrimaryButton()).disabled(selected.isEmpty)
            }.padding(14)
        }
        .frame(width: 600, height: 520)
        .task {
            do { profiles = try await AWS.profiles() } catch { self.error = error.localizedDescription }
        }
        .task(id: profile) {
            guard !profile.isEmpty else { return }
            let wanted = profile, preset = await AWS.defaultRegion(profile: wanted)
            if wanted == profile, !preset.isEmpty { region = preset }
        }
    }

    private func load() {
        let from = (profile: profile, region: region.trimmed)
        loading = true; error = nil; found = nil; selected = []
        Task {
            do { found = try await AWS.instances(profile: from.profile, region: from.region); source = from }
            catch { self.error = error.localizedDescription }
            loading = false
        }
    }
}
