import Foundation

/// Files on an AWS SSM host. A session itself only carries a terminal, so this is ssh through
/// the session (AWS-StartSSHSession): no open port is needed, but the instance has to run sshd.
extension AWS {
    /// Log in with a key that Bolt makes, and that EC2 Instance Connect accepts for 60 seconds.
    static func usesTemporaryKey(_ host: Host) -> Bool { host.identityFile.trimmed.isEmpty }

    /// ssh arguments up to and including the destination.
    static func sshArguments(for host: Host) throws -> [String] {
        let session = try arguments(for: { var h = host; h.remoteCommand = ""; return h }(), forward: nil)
        guard !session.contains(where: { $0.hasPrefix("--document-name") || $0.hasPrefix("--parameters") }) else {
            throw LaunchError(L("This host's aws options set a document, so its files cannot be opened", "這台主機的 aws 參數指定了 document,不能用來開啟檔案"))
        }
        let user = host.user.trimmed, target = host.address.trimmed
        guard !user.isEmpty else { throw LaunchError(L("Enter the user to log in as", "請輸入登入的使用者")) }
        guard !user.hasPrefix("-"), !user.contains(where: { $0.isWhitespace || $0 == "@" }) else { throw LaunchError(L("Invalid user", "使用者的格式不正確")) }

        var command = "exec " + words(["aws"] + session + ["--document-name", "AWS-StartSSHSession", "--parameters", "portNumber=22"])
        var key = ["-i", (host.identityFile.trimmed as NSString).expandingTildeInPath]
        if usesTemporaryKey(host) {
            guard !target.hasPrefix("mi-") else { throw LaunchError(L("Temporary keys only work on EC2 instances. Choose a key file for this one.", "臨時金鑰只適用於 EC2 執行個體,這台請選擇金鑰檔。")) }
            // The same region, profile and other options; only the action and target differ.
            let scope = Array(session.dropFirst(4))
            let push = ["aws", "ec2-instance-connect", "send-ssh-public-key", "--instance-id", target, "--instance-os-user", user,
                        "--ssh-public-key", "file://" + TemporaryKey.path + ".pub"] + scope
            command = words(push) + " </dev/null >/dev/null && " + command
            key = ["-i", TemporaryKey.path, "-o", "IdentitiesOnly=yes", "-o", "IdentityAgent=none", "-o", "PreferredAuthentications=publickey"]
        }
        // ssh puts "exec" in front and expands "%".
        let proxy = "/bin/sh -c " + ShellWords.quote(command).replacingOccurrences(of: "%", with: "%%")
        return ["-p", "22"] + key + ["-o", "HostKeyAlias=" + target, "-o", "ProxyCommand=" + proxy, "--", user + "@" + target]
    }

    private static func words(_ w: [String]) -> String { w.map(ShellWords.quote).joined(separator: " ") }

    /// What to do about a failed file connection, when Bolt knows.
    static func filesHint(for output: String, host: Host) -> String? {
        func has(_ s: String) -> Bool { output.localizedCaseInsensitiveContains(s) }
        if has("SendSSHPublicKey"), has("AccessDenied") {
            return L("This profile may not send temporary keys (ec2-instance-connect:SendSSHPublicKey). Use a key file instead, or ask for the permission.", "這個 profile 沒有傳送臨時金鑰的權限(ec2-instance-connect:SendSSHPublicKey)。請改用金鑰檔,或申請這項權限。")
        }
        if has("StartSession"), has("AccessDenied") {
            return L("This profile may not open SSH sessions (the AWS-StartSSHSession document).", "這個 profile 沒有開啟 SSH session 的權限(AWS-StartSSHSession 文件)。")
        }
        if has("Permission denied (") {
            return usesTemporaryKey(host)
                ? L("The instance refused the login. Check the user name. Temporary keys also need EC2 Instance Connect on the instance, which Amazon Linux and Ubuntu normally include.", "執行個體拒絕登入。請確認使用者名稱;臨時金鑰還需要執行個體裝有 EC2 Instance Connect,Amazon Linux 和 Ubuntu 通常已內建。")
                : L("The instance refused the login. Check the user name and the key file.", "執行個體拒絕登入。請確認使用者名稱和金鑰檔。")
        }
        if has("Connection to destination port failed") { return L("Nothing answers on port 22 of this instance. File transfer needs sshd to be running there.", "這台執行個體的 22 埠沒有回應。檔案傳輸需要執行個體有開 sshd。") }
        return hint(for: output)
    }
}

/// A key pair for as long as Bolt runs, only readable by the user.
enum TemporaryKey {
    private static let folder = (NSTemporaryDirectory() as NSString).appendingPathComponent("bolt-key-\(getpid())")
    static let path = folder + "/id_ed25519"
    private static let lock = NSLock()

    /// Makes the pair unless it is there; macOS may clear temporary files.
    static func prepare() throws {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        if fm.fileExists(atPath: path), fm.fileExists(atPath: path + ".pub") { return }
        try? fm.removeItem(atPath: folder)
        // Left behind by a Bolt that did not quit normally.
        for name in (try? fm.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? [] where name.hasPrefix("bolt-key-") {
            if let pid = pid_t(name.dropFirst("bolt-key-".count)), kill(pid, 0) != 0, errno == ESRCH { try? fm.removeItem(atPath: NSTemporaryDirectory() + "/" + name) }
        }
        try fm.createDirectory(atPath: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        p.arguments = ["-q", "-t", "ed25519", "-N", "", "-C", "bolt-temporary", "-f", path]
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw LaunchError(L("Could not make a temporary key", "無法產生臨時金鑰")) }
    }

    static func remove() { try? FileManager.default.removeItem(atPath: folder) }
}
