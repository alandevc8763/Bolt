import SwiftUI

struct GCloudImport: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var projects: [String] = []
    @State private var project = ""
    @State private var vms: [GCloud.Instance] = []
    @State private var selected = Set<String>()
    @State private var filter = ""
    @State private var loading = false
    @State private var error: String?

    private var shown: [GCloud.Instance] {
        filter.isEmpty ? vms : vms.filter { ($0.name + " " + $0.zone).localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("Import from Google Cloud", "從 Google Cloud 匯入")).font(.headline)
                HStack {
                    Picker(L("Project", "專案"), selection: $project) { ForEach(projects, id: \.self) { Text($0).tag($0) } }
                    TextField(L("Filter VMs", "篩選 VM"), text: $filter).textFieldStyle(.roundedBorder).frame(width: 170)
                }
            }.padding(16)
            Divider()
            Group {
                if let error {
                    ScrollView { Text(error).textSelection(.enabled).padding() }
                } else if loading {
                    ProgressView(L("Loading…", "正在讀取…"))
                } else if vms.isEmpty {
                    Text(L("This project has no VMs", "這個專案沒有 VM")).foregroundStyle(.secondary)
                } else {
                    List(shown, selection: $selected) { vm in
                        HStack {
                            Circle().fill(vm.status == "RUNNING" ? UIColor.green : .secondary).frame(width: 7, height: 7)
                            Text(vm.name)
                            Spacer()
                            Text(vm.zone + (vm.hasExternalIP ? "" : " · IAP")).font(.caption).foregroundStyle(.secondary)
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
                    state.add(vms.filter { selected.contains($0.id) }.map { GCloud.host(for: $0, project: project) })
                    dismiss()
                }.keyboardShortcut(.defaultAction).buttonStyle(PrimaryButton()).disabled(selected.isEmpty)
            }.padding(14)
        }
        .frame(width: 600, height: 520)
        .task {
            loading = true
            do {
                async let current = GCloud.currentProject()
                projects = try await GCloud.projects()
                let preferred = await current
                project = preferred.flatMap { projects.contains($0) ? $0 : nil } ?? projects.first ?? ""
                if project.isEmpty { loading = false }
            } catch { self.error = error.localizedDescription; loading = false }
        }
        .task(id: project) {
            guard !project.isEmpty else { return }
            let wanted = project
            loading = true; error = nil; vms = []; selected = []
            do {
                let found = try await GCloud.instances(project: wanted)
                guard wanted == project else { return } // a newer choice won
                vms = found
            } catch {
                guard wanted == project else { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }
}
