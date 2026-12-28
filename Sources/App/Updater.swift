import SwiftUI

/// Looks for new versions and, only when the user asks, installs one and restarts.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()
    nonisolated static let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"

    var feed = AppRelease.latest, repository = AppRelease.repository

    @Published private(set) var available: AppRelease?
    @Published private(set) var isBusy = false
    @Published var checksAutomatically = UserDefaults.standard.object(forKey: "checkForUpdates") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(checksAutomatically, forKey: "checkForUpdates")
            if checksAutomatically { checkIfDue() }
        }
    }
    /// Verified and waiting for Bolt to quit.
    private(set) var staged: StagedUpdate?
    private var timer: Timer?

    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 600
        return URLSession(configuration: c)
    }()

    func start() {
        checkIfDue()
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in Task { @MainActor in Updater.shared.checkIfDue() } }
    }

    private func checkIfDue() {
        let last = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date ?? .distantPast
        // A date in the future means that the clock was changed.
        guard checksAutomatically, available == nil, !(0..<86_400).contains(Date().timeIntervalSince(last)) else { return }
        Task { try? await fetch() }
    }

    private func fetch() async throws {
        let (data, response) = try await session.data(from: feed)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let release = AppRelease(data, repository: repository) else {
            throw LaunchError(L("GitHub did not return a usable answer. Try again later.", "GitHub 沒有傳回可用的結果,請稍後再試。"))
        }
        UserDefaults.standard.set(Date(), forKey: "lastUpdateCheck")
        available = AppRelease.isNewer(release.version, than: Self.currentVersion) ? release : nil
    }

    /// From the menu or Settings: always answers.
    func checkNow() {
        guard !isBusy else { return }
        isBusy = true
        Task {
            var problem: Error?
            do { try await fetch() } catch { problem = error }
            isBusy = false
            Self.outsideTask { [self] in
                if let problem { alert(L("Could Not Check for Updates", "無法檢查更新"), problem.localizedDescription) }
                else if available != nil { offer() }
                else { alert(L("Bolt Is Up to Date", "Bolt 已是最新版"), L("You have version \(Self.currentVersion).", "目前的版本是 \(Self.currentVersion)。")) }
            }
        }
    }

    func offer() {
        guard !isBusy, let release = available else { return }
        let a = NSAlert()
        a.messageText = L("Bolt \(release.version) Is Available", "Bolt \(release.version) 可以更新了")
        let canInstall = release.download != nil
        a.informativeText = L("You have version \(Self.currentVersion).", "目前的版本是 \(Self.currentVersion)。") + "\n" + (canInstall
            ? L("Bolt will download and verify the update, then restart. Open connections and forwards will be interrupted.", "Bolt 會下載並驗證新版,然後重新開啟。進行中的連線和轉發會中斷。")
            : L("This version has to be installed by hand.", "這個版本需要手動安裝。"))
        if canInstall { a.addButton(withTitle: L("Update and Restart", "更新並重新開啟")) }
        a.addButton(withTitle: L("Release Notes", "版本說明"))
        a.addButton(withTitle: L("Not Now", "先不要")).keyEquivalent = "\u{1b}"
        let choice = a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + (canInstall ? 0 : 1)
        if choice == 0 { install(release) } else if choice == 1 { NSWorkspace.shared.open(release.page) }
    }

    private func install(_ release: AppRelease) {
        guard let url = release.download else { return }
        let app = Bundle.main.bundleURL
        // macOS runs a downloaded app that was never moved from a hidden read-only copy.
        guard !app.path.contains("/AppTranslocation/") else {
            alert(L("Move Bolt to Applications First", "請先把 Bolt 移到「應用程式」"), L("macOS is running Bolt from a temporary place, where it cannot be updated.", "macOS 目前從暫存位置執行 Bolt,無法更新。"))
            return
        }
        isBusy = true
        Task {
            do {
                let (zip, response) = try await session.download(from: url)
                defer { try? FileManager.default.removeItem(at: zip) }
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw LaunchError(L("The download failed.", "下載失敗。")) }
                staged = try await Task.detached { try StagedUpdate(zip: zip, release: release, app: app) }.value
                isBusy = false
                Self.outsideTask { [self] in
                    NSApp.terminate(nil) // continues in finishQuitting(), unless the user cancels
                    discard()
                }
            } catch {
                isBusy = false
                Self.outsideTask { [self] in failed(error, release) }
            }
        }
    }

    /// The user agreed to quit. False when the update could not be put in place; Bolt then keeps running.
    func finishQuitting() -> Bool {
        guard let update = staged else { return true }
        do { try update.install() } catch {
            discard()
            available.map { failed(error, $0) }
            return false
        }
        staged = nil
        try? update.relaunch(after: getpid())
        return true
    }

    /// A dialog opened inside a task would hold up the main queue, and with it all terminal output.
    private static func outsideTask(_ work: @escaping @MainActor () -> Void) {
        RunLoop.main.perform { MainActor.assumeIsolated(work) }
    }

    private func discard() { staged?.discard(); staged = nil }

    private func failed(_ error: Error, _ release: AppRelease) {
        if alert(L("Bolt Was Not Updated", "Bolt 沒有更新"), error.localizedDescription, action: L("Open Download Page", "開啟下載頁面")) { NSWorkspace.shared.open(release.page) }
    }

    @discardableResult
    private func alert(_ title: String, _ text: String, action: String? = nil) -> Bool {
        let a = NSAlert()
        a.messageText = title; a.informativeText = text
        a.addButton(withTitle: L("OK", "好"))
        if let action { a.addButton(withTitle: action) }
        return a.runModal() == .alertSecondButtonReturn
    }
}

/// Shown in the tab strip only when there is a new version.
struct UpdateButton: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        if let release = updater.available {
            Button { updater.offer() } label: {
                HStack(spacing: 5) {
                    if updater.isBusy { ProgressView().controlSize(.mini) } else { Image(systemName: "arrow.down.circle.fill") }
                    Text(updater.isBusy ? L("Updating…", "正在更新…") : L("Update \(release.version)", "更新 \(release.version)"))
                }
                .font(.callout).padding(.horizontal, 10).padding(.vertical, 4)
                .background(.tint.opacity(0.22), in: Capsule()).contentShape(Capsule())
            }
            .fixedSize().disabled(updater.isBusy)
            .help(L("A new version of Bolt is available", "有新版的 Bolt"))
        }
    }
}

struct UpdateSettings: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        Section {
            LabeledContent(L("Version", "版本")) {
                HStack {
                    Text(Updater.currentVersion)
                    Button(L("Check Now", "立即檢查")) { updater.checkNow() }.buttonStyle(LinkButton()).disabled(updater.isBusy)
                }
            }
            Toggle(L("Check for updates automatically", "自動檢查更新"), isOn: $updater.checksAutomatically)
        } footer: {
            Text(L("Asks GitHub for the latest version once a day. Nothing about you or your hosts is sent, and nothing is installed until you say so.",
                   "每天向 GitHub 查詢一次最新版本。不會送出你或主機的資料,也不會自己安裝。")).settingsNote().padding(.horizontal, 10)
        }
    }
}
