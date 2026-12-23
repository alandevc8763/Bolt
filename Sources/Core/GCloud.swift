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
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(with: Result { try runSync(args) })
            }
        }
    }

    private static func runSync(_ args: [String]) throws -> Data {
        var env = ShellEnvironment.shared.wait()
        guard let gcloud = ShellEnvironment.find("gcloud", in: env) else {
            throw LaunchError("找不到 gcloud。請先安裝 Google Cloud CLI,並確認終端機裡可以執行。")
        }
        env["CLOUDSDK_CORE_DISABLE_PROMPTS"] = "1"
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: gcloud)
        p.arguments = args
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = err
        try p.run()
        // Drain stderr concurrently so neither pipe can fill up and stall gcloud.
        var errData = Data()
        let g = DispatchGroup()
        DispatchQueue.global().async(group: g) { errData = err.fileHandleForReading.readDataToEndOfFile() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        g.wait(); p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let text = String(decoding: errData, as: UTF8.self).trimmed
            throw LaunchError(text.isEmpty ? "gcloud 執行失敗(\(p.terminationStatus))" : text)
        }
        return data
    }
}
