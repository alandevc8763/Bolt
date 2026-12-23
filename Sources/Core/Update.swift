import CryptoKit
import Foundation

/// A release on GitHub.
struct AppRelease: Equatable {
    static let repository = "https://github.com/alandevc8763/Bolt"
    static let latest = URL(string: "https://api.github.com/repos/alandevc8763/Bolt/releases/latest")!

    var version: String, page: URL
    /// The app for this Mac; nil when it has to be installed by hand.
    var download: URL?, sha256 = ""

    init?(_ data: Data, repository: String = AppRelease.repository) {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let tag = o["tag_name"] as? String,
              let v = tag.wholeMatch(of: #/v?(\d+(?:\.\d+)*)/#), let page = URL(string: "\(repository)/releases/tag/\(tag)") else { return nil }
        version = String(v.1)
        self.page = page
        #if arch(arm64)
        let name = "Bolt-\(version)-arm64.zip"
        let asset = (o["assets"] as? [[String: Any]])?.first { $0["name"] as? String == name }
        // The address is built here, so that the reply cannot point anywhere else.
        if let digest = asset?["digest"] as? String, let hash = digest.wholeMatch(of: #/sha256:([0-9a-f]{64})/#) {
            download = URL(string: "\(repository)/releases/download/\(tag)/\(name)")
            sha256 = String(hash.1)
        }
        #endif
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        var x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        while x.count < y.count { x.append(0) }
        while y.count < x.count { y.append(0) }
        return y.lexicographicallyPrecedes(x)
    }
}

/// A verified new version, waiting next to the installed app so that installing is two renames.
struct StagedUpdate {
    let app: URL, folder: URL
    private var new: URL { folder.appendingPathComponent("new/Bolt.app") }
    private var old: URL { folder.appendingPathComponent("old.app") }

    /// Unpacks and checks the download. Changes nothing about the installed app. Blocks.
    init(zip: URL, release: AppRelease, app: URL) throws {
        self.app = app
        let hash = SHA256.hash(data: try Data(contentsOf: zip, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
        guard hash == release.sha256 else { throw LaunchError(L("The checksum of the download does not match. Nothing was changed.", "下載檔的校驗碼不符,沒有做任何變更。")) }
        let parent = app.deletingLastPathComponent()
        folder = parent.appendingPathComponent(".bolt-update-" + UUID().uuidString.prefix(8))
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
        catch { throw LaunchError(L("Bolt cannot write to \(parent.path). Install the update by hand.", "Bolt 無法寫入 \(parent.path),請手動安裝新版。")) }
        do {
            let env = ["PATH": "/usr/bin:/bin"]
            _ = try CommandLineTool.output("/usr/bin/ditto", ["-x", "-k", zip.path, folder.appendingPathComponent("new").path], env)
            _ = try CommandLineTool.output("/usr/bin/codesign", ["--verify", "--deep", "--strict", new.path], env)
            func info(_ app: URL) -> [String: Any] { NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:] }
            let mine = info(app), its = info(new)
            guard let id = its["CFBundleIdentifier"] as? String, id == mine["CFBundleIdentifier"] as? String,
                  its["CFBundleShortVersionString"] as? String == release.version else {
                throw LaunchError(L("The download is not the expected version of Bolt. Nothing was changed.", "下載檔不是預期的 Bolt 版本,沒有做任何變更。"))
            }
            let system = (its["LSMinimumSystemVersion"] as? String ?? "0").split(separator: ".").map { Int($0) ?? 0 }
            let needed = OperatingSystemVersion(majorVersion: system.first ?? 0, minorVersion: system.dropFirst().first ?? 0, patchVersion: 0)
            guard ProcessInfo.processInfo.isOperatingSystemAtLeast(needed) else {
                throw LaunchError(L("Bolt \(release.version) needs macOS \(needed.majorVersion).\(needed.minorVersion) or newer.", "Bolt \(release.version) 需要 macOS \(needed.majorVersion).\(needed.minorVersion) 以上。"))
            }
        } catch { discard(); throw error }
    }

    func discard() { try? FileManager.default.removeItem(at: folder) }

    /// Puts the new version in place, or leaves the old one there.
    func install() throws {
        let files = FileManager.default
        do {
            try files.moveItem(at: app, to: old)
            do { try files.moveItem(at: new, to: app) } catch { try? files.moveItem(at: old, to: app); throw error }
        } catch {
            throw LaunchError(L("Could not replace \(app.path). The current version was kept.\n\(error.localizedDescription)", "無法替換 \(app.path),已保留目前的版本。\n\(error.localizedDescription)"))
        }
    }

    /// Opens the new version once process `pid` has ended. Brings the old one back if it cannot be opened.
    func relaunch(after pid: Int32, opener: String = "/usr/bin/open") throws {
        let script = """
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        if "$4" "$2"; then rm -rf "$3"; else mv "$2" "$3/failed.app" && mv "$3/old.app" "$2" && "$4" "$2"; rm -rf "$3"; fi
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "bolt-update", String(pid), app.path, folder.path, opener]
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory()]
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run()
    }
}
