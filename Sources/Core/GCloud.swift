import Foundation

/// Read-only discovery through the user's own gcloud login.
enum GCloud {
    struct Instance: Identifiable, Equatable {
        var name: String, zone: String, status: String, hasExternalIP: Bool
        var id: String { zone + "/" + name }
    }

    static func projects() async throws -> [String] {
        let data = try await run(["projects", "list", "--format=value(projectId)", "--sort-by=projectId"])
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
    }

    static func currentProject() async -> String? {
        guard let data = try? await run(["config", "get-value", "project"]) else { return nil }
        let s = String(decoding: data, as: UTF8.self).trimmed
        return s.isEmpty || s == "(unset)" ? nil : s
    }

    static func instances(project: String) async throws -> [Instance] {
        try parseInstances(await run(["compute", "instances", "list", "--project=" + project, "--format=json(name,zone,status,networkInterfaces)"]))
    }

    static func parseInstances(_ data: Data) throws -> [Instance] {
        struct Raw: Decodable {
            struct NIC: Decodable { struct Access: Decodable { var natIP: String? }; var accessConfigs: [Access]? }
            var name: String, zone: String, status: String?, networkInterfaces: [NIC]?
        }
        return try JSONDecoder().decode([Raw].self, from: data).map { r in
            Instance(name: r.name, zone: r.zone.split(separator: "/").last.map(String.init) ?? r.zone, status: r.status ?? "",
                     hasExternalIP: (r.networkInterfaces ?? []).contains { ($0.accessConfigs ?? []).contains { !($0.natIP ?? "").isEmpty } })
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func host(for vm: Instance, project: String) -> Host {
        var h = Host(name: vm.name, kind: .gcloud)
        h.address = vm.name; h.zone = vm.zone; h.project = project; h.group = project
        h.route = vm.hasExternalIP ? .automatic : .iap
        return h
    }

    private static func run(_ args: [String]) async throws -> Data {
        try await CommandLineTool.run("gcloud", args, environment: ["CLOUDSDK_CORE_DISABLE_PROMPTS": "1"],
                                      missing: L("Could not find gcloud. Install the Google Cloud CLI and check that it runs in a terminal.", "找不到 gcloud。請先安裝 Google Cloud CLI,並確認終端機裡可以執行。"))
    }
}
