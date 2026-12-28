import Foundation

extension Host {
    /// What a new host starts from: the kind of connection is recognized, and the fields are filled in
    /// where the command can be taken apart.
    static func saved(from line: String) -> Host { GCloud.host(fromCommand: line) ?? SSHCommand.host(fromCommand: line) ?? typed(line) }

    /// A host for a command line the user typed or pasted.
    static func typed(_ line: String) -> Host {
        if let h = AWS.host(fromCommand: line) { return h }
        // Just an address is not a command.
        if !line.trimmed.contains(" "), let h = SSHCommand.host(fromCommand: line) { return h }
        var h = Host(name: "", kind: .command)
        h.command = line
        return h
    }
}

/// AWS Systems Manager sessions, through the user's own aws CLI and profiles.
enum AWS {
    struct Instance: Identifiable, Equatable {
        var id: String, name: String, platform: String, isOnline: Bool
    }

    // MARK: Command lines

    /// `aws ssm start-session` for a shell, a command, or a port forward.
    static func arguments(for host: Host, forward: Forward?) throws -> [String] {
        func value(_ s: String, _ what: String) throws -> String {
            guard !s.trimmed.hasPrefix("-"), !s.trimmed.contains(where: \.isWhitespace) else { throw LaunchError(L("Invalid \(what)", "\(what)的格式不正確")) }
            return s.trimmed
        }
        let target = try value(host.address, L("Instance ID", "執行個體 ID"))
        guard !target.isEmpty else { throw LaunchError(L("Enter an instance ID", "請輸入執行個體 ID")) }
        var args = ["ssm", "start-session", "--target", target]
        let region = try value(host.region, L("Region", "區域")), profile = host.profile.trimmed
        if !region.isEmpty { args += ["--region", region] }
        if !profile.isEmpty {
            guard !profile.hasPrefix("-") else { throw LaunchError(L("Invalid profile", "Profile 的格式不正確")) }
            args += ["--profile", profile]
        }
        let extra = try ShellWords.split(host.awsArgs)
        if let forward {
            // The user's own document would conflict with the forwarding one.
            guard !extra.contains(where: { $0.hasPrefix("--document-name") || $0.hasPrefix("--parameters") }) else {
                throw LaunchError(L("This host's aws options set a document, so it cannot be used for forwarding", "這台主機的 aws 參數指定了 document,不能用來轉發"))
            }
            return args + extra + (try document(for: forward))
        }
        let command = host.remoteCommand.trimmed
        if !command.isEmpty { args += ["--document-name", "AWS-StartInteractiveCommand", "--parameters", json(["command": [command]])] }
        return args + extra
    }

    private static func document(for f: Forward) throws -> [String] {
        guard f.kind == .local else { throw LaunchError(L("AWS SSM only supports Local → Remote forwarding", "AWS SSM 只支援「本機 → 遠端」的轉發")) }
        guard !f.isExposed else { throw LaunchError(L("AWS SSM forwards can only listen on localhost", "AWS SSM 的轉發只能在 localhost 監聽")) }
        var parameters = ["portNumber": [try Forward.port(f.targetPort, L("target port", "目標連接埠"))],
                          "localPortNumber": [try Forward.port(f.listenPort, L("listen port", "監聽連接埠"))]]
        let target = f.targetHost.trimmed
        if ["localhost", "127.0.0.1", "::1"].contains(target) {
            return ["--document-name", "AWS-StartPortForwardingSession", "--parameters", json(parameters)]
        }
        guard !target.isEmpty, !target.contains(where: { $0.isWhitespace || $0 == "/" }) else { throw LaunchError(L("Invalid target host", "目標主機的格式不正確")) }
        parameters["host"] = [target]
        return ["--document-name", "AWS-StartPortForwardingSessionToRemoteHost", "--parameters", json(parameters)]
    }

    private static func json(_ v: [String: [String]]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }

    /// Printed by session-manager-plugin once the local port is open.
    static let forwardReady = "Waiting for connections"

    /// A host for a pasted "aws ssm start-session …", or nil if it is anything else.
    static func host(fromCommand line: String) -> Host? {
        guard !line.contains(where: { "|;&$`<>()*?\n".contains($0) }), let words = try? ShellWords.split(line),
              words.first == "aws" || words.first?.hasSuffix("/aws") == true else { return nil }
        var h = Host(name: "", kind: .aws), positional: [String] = [], extra: [String] = []
        var i = 1
        while i < words.count {
            let w = words[i]
            i += 1
            guard w.hasPrefix("--") else { positional.append(w); continue }
            let parts = w.split(separator: "=", maxSplits: 1).map(String.init)
            let field: WritableKeyPath<Host, String>? = ["--target": \.address, "--region": \.region, "--profile": \.profile][parts[0]]
            if parts.count == 2 {
                if let field { h[keyPath: field] = parts[1] } else { extra.append(w) }
            } else if i < words.count, !words[i].hasPrefix("--"), field != nil || positional.count == 2 {
                if let field { h[keyPath: field] = words[i] } else { extra += [w, words[i]] }
                i += 1
            } else if field != nil { return nil } else { extra.append(w) }
        }
        guard positional == ["ssm", "start-session"], !h.address.isEmpty else { return nil }
        h.awsArgs = extra.map(ShellWords.quote).joined(separator: " ")
        return h
    }

    // MARK: Errors

    static let missing = L("Could not find aws. Install the AWS CLI and check that it runs in a terminal.", "找不到 aws。請先安裝 AWS CLI,並確認終端機裡可以執行。")

    /// What to do about an error the CLI printed, when Bolt knows.
    static func hint(for output: String) -> String? {
        func has(_ s: String...) -> Bool { s.contains { output.localizedCaseInsensitiveContains($0) } }
        if has("SessionManagerPlugin is not found") { return L("Could not find the Session Manager plugin. Run brew install --cask session-manager-plugin first.", "找不到 Session Manager plugin。請先執行 brew install --cask session-manager-plugin。") }
        if has("ExpiredToken", "security token included in the request is expired", "Token has expired", "session has expired", "aws sso login") {
            return L("The AWS credentials have expired. Renew them (MFA or aws sso login) and connect again.", "AWS 憑證已過期。請重新取得憑證(MFA 或 aws sso login)後再連線。")
        }
        if has("EOF when reading a line", "invalid MFA one time pass code") { return L("This profile needs an MFA code. Open a terminal connection with it first, then try again.", "這個 profile 需要輸入 MFA 驗證碼。請先用它開啟一個終端連線,再試一次。") }
        if has("InvalidClientTokenId", "UnrecognizedClient", "Unable to locate credentials", "could not be found") { return L("This profile has no usable AWS credentials. Check your settings in ~/.aws.", "這個 profile 沒有可用的 AWS 憑證,請檢查 ~/.aws 的設定。") }
        if has("TargetNotConnected") { return L("This instance is not connected to Systems Manager. Check that it is running, and check the region and profile.", "這台執行個體沒有連上 Systems Manager。請確認它正在執行,並檢查區域和 profile。") }
        if has("AccessDenied") { return L("This profile is not allowed to do this.", "這個 profile 沒有權限執行這個操作。") }
        return nil
    }

    // MARK: Discovery (read-only)

    private static func run(_ args: [String]) async throws -> Data {
        do {
            return try await CommandLineTool.run("aws", args, environment: ["AWS_PAGER": ""], missing: missing)
        } catch let e as LaunchError {
            throw LaunchError(hint(for: e.message).map { $0 + "\n\n" + e.message } ?? e.message)
        }
    }

    static func profiles() async throws -> [String] {
        String(decoding: try await run(["configure", "list-profiles"]), as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
    }

    static func defaultRegion(profile: String) async -> String {
        guard let d = try? await run(["configure", "get", "region", "--profile", profile]) else { return "" }
        return String(decoding: d, as: UTF8.self).trimmed
    }

    static func instances(profile: String, region: String) async throws -> [Instance] {
        let scope = ["--profile", profile, "--region", region, "--output", "json"]
        async let names = try? run(["ec2", "describe-instances", "--query", "Reservations[].Instances[].{id:InstanceId,name:Tags[?Key=='Name']|[0].Value}"] + scope)
        let managed = try await run(["ssm", "describe-instance-information"] + scope)
        // Names are a nicety: listing EC2 may not be allowed.
        return try parse(managed, names: await names)
    }

    static func parse(_ managed: Data, names: Data?) throws -> [Instance] {
        struct List: Decodable {
            struct Item: Decodable { var InstanceId: String, PingStatus: String?, ComputerName: String?, PlatformName: String?, Name: String? }
            var InstanceInformationList: [Item]
        }
        struct Tag: Decodable { var id: String, name: String? }
        let tags = names.flatMap { try? JSONDecoder().decode([Tag].self, from: $0) } ?? []
        let byID = Dictionary(tags.compactMap { t in t.name.map { (t.id, $0) } }, uniquingKeysWith: { a, _ in a })
        return try JSONDecoder().decode(List.self, from: managed).InstanceInformationList.map { i in
            let name = [byID[i.InstanceId], i.Name, i.ComputerName].compactMap { $0 }.first { !$0.isEmpty } ?? i.InstanceId
            return Instance(id: i.InstanceId, name: name, platform: i.PlatformName ?? "", isOnline: i.PingStatus == "Online")
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func host(for i: Instance, profile: String, region: String) -> Host {
        var h = Host(name: i.name, kind: .aws)
        h.address = i.id; h.profile = profile; h.region = region; h.group = profile
        return h
    }
}
