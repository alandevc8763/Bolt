import Foundation

/// Read-only discovery through the user's own gcloud login.
enum GCloud {
    /// What to do about an error of an IAP tunnel, when Bolt knows.
    static func hint(for output: String) -> String? {
        if output.contains("[4047:") { return L("Google Cloud could not find this VM. It may be stopped or deleted, or the project, zone or name is wrong.", "Google Cloud 找不到這台 VM。它可能已停止或刪除,或是專案、區域、名稱不對。") }
        if output.contains("[4033:") { return L("Your account may not use IAP for this VM, or the VM does not exist.", "你的帳號沒有這台 VM 的 IAP 權限,或這台 VM 不存在。") }
        if output.contains("[4003:") { return L("IAP could not reach this VM. Check that sshd is running and that the firewall allows 35.235.240.0/20.", "IAP 連不到這台 VM。請確認 sshd 正在執行,而且防火牆允許 35.235.240.0/20。") }
        return nil
    }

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

// MARK: Command lines

extension GCloud {
    /// Options of `gcloud compute ssh` that are followed by a value; the rest of what Bolt knows takes none.
    private static let valued: Set<String> = ["--project", "--zone", "--ssh-key-file", "--account", "--billing-project", "--configuration", "--container", "--dest-group",
        "--impersonate-service-account", "--network", "--region", "--ssh-flag", "--ssh-key-expiration", "--ssh-key-expire-after", "--strict-host-key-checking", "--verbosity"]
    private static let plain: Set<String> = ["--tunnel-through-iap", "--internal-ip", "--force-key-file-overwrite", "--no-force-key-file-overwrite", "--plain", "--quiet", "-q", "--log-http"]

    /// A host for a pasted "gcloud compute ssh …", or nil if the fields could not express exactly the same.
    static func host(fromCommand line: String) -> Host? {
        guard !line.contains(where: { "|;&$`<>()*?{}[]\n".contains($0) }), let words = try? ShellWords.split(line),
              let program = words.first, (program as NSString).lastPathComponent == "gcloud" else { return nil }
        let end = words.firstIndex(of: "--") ?? words.count
        let ssh = Array(words[end...].dropFirst())
        // A remote command would run again on every connection, so it stays a visible command line.
        guard Launch.sshOperands(ssh).isEmpty else { return nil }
        var h = Host(name: "", kind: .gcloud), positional: [String] = [], extra: [String] = []
        var rest = words[1..<end]
        while let w = rest.popFirst() {
            guard w.hasPrefix("-") else { positional.append(w); continue }
            let parts = w.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init), name = parts[0]
            if plain.contains(name), parts.count == 1 {
                switch name {
                case "--tunnel-through-iap" where h.route != .internalIP: h.route = .iap
                case "--internal-ip" where h.route != .iap: h.route = .internalIP
                case "--tunnel-through-iap", "--internal-ip": return nil
                default: extra.append(w)
                }
            } else if valued.contains(name) {
                guard let value = parts.count == 2 ? parts[1] : rest.popFirst(), !value.isEmpty, parts.count == 2 || !value.hasPrefix("-") else { return nil }
                switch name {
                case "--project": h.project = value
                case "--zone": h.zone = value
                case "--ssh-key-file": h.identityFile = value
                default: extra.append(name + "=" + value)
                }
            } else { return nil }
        }
        guard positional.count == 3, positional.starts(with: ["compute", "ssh"]) else { return nil }
        let target = positional[2].split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard !target.contains("") else { return nil }
        if target.count == 2 { h.user = target[0] }
        h.address = target[target.count - 1]
        h.gcloudArgs = extra.map(ShellWords.quote).joined(separator: " ")
        h.sshArgs = ssh.map(ShellWords.quote).joined(separator: " ")
        return h
    }
}
