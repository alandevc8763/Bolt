import SwiftUI

enum VaultSection: String, CaseIterable, Identifiable {
    case hosts, workspaces, keychain, forwards, snippets, scripts, knownHosts, logs
    var id: String { rawValue }
    var label: String {
        switch self {
        case .hosts: return L("Hosts", "主機")
        case .workspaces: return L("Workspaces", "工作區")
        case .keychain: return "Keychain"
        case .knownHosts: return "Known Hosts"
        case .forwards: return L("Forwarding", "轉發")
        case .snippets: return "Snippets"
        case .scripts: return L("Scripts", "腳本")
        case .logs: return L("Logs", "連線紀錄")
        }
    }
    var symbol: String {
        switch self {
        case .hosts: return "server.rack"
        case .workspaces: return "rectangle.split.2x2"
        case .keychain: return "key"
        case .knownHosts: return "checkmark.shield"
        case .forwards: return "arrow.left.arrow.right"
        case .snippets: return "curlybraces"
        case .scripts: return "applescript"
        case .logs: return "clock"
        }
    }
}

/// Hosts and snippets each have their own groups.
enum GroupScope { case hosts, snippets }

/// A host as listed in the vault: saved in Bolt, or an alias from ~/.ssh/config.
struct VaultHost: Identifiable {
    enum Source { case saved, sshConfig }
    let source: Source, host: Host, detail: String
    var id: String { source == .saved ? "h:" + host.id.uuidString : "s:" + host.address }
    func matches(_ q: String) -> Bool { host.matches(q) || (source == .sshConfig && detail.localizedCaseInsensitiveContains(q)) }
}

/// What the group sheet is doing. `items` go into a newly created group.
struct GroupEdit: Identifiable {
    enum Action { case create(parent: String, items: Set<String>), rename(String) }
    let id = UUID()
    let scope: GroupScope, action: Action
}

/// Item ids are "h:<uuid>" (host), "s:<alias>" (ssh config), "n:<uuid>" (snippet), "g:<path>" (group).
extension AppState {
    var vaultHosts: [VaultHost] {
        let ssh = sshEntries.map { e -> VaultHost in
            // With a ProxyCommand, HostName is often a placeholder and would only mislead.
            let detail = e.hasProxyCommand ? "ProxyCommand" : (e.user.isEmpty ? "" : e.user + "@") + e.hostName
            return VaultHost(source: .sshConfig, host: host(for: e), detail: detail)
        }
        return (hosts.map { VaultHost(source: .saved, host: $0, detail: $0.subtitle) } + ssh)
            .sorted { $0.host.displayName.localizedStandardCompare($1.host.displayName) == .orderedAscending }
    }

    func tree(_ scope: GroupScope) -> GroupTree { scope == .hosts ? hostTree : snippetTree }

    func count(_ scope: GroupScope, in path: String) -> Int {
        switch scope {
        case .hosts: return hosts.filter { GroupTree.contains(path, $0.group) }.count
            + sshEntries.filter { GroupTree.contains(path, hostTree.group(of: $0.alias)) }.count
        case .snippets: return snippets.filter { GroupTree.contains(path, $0.group) }.count
        }
    }

    /// Moves hosts, snippets or whole groups. Stops at the first impossible move.
    func move(_ items: Set<String>, to group: String, scope: GroupScope) {
        for path in items.filter({ $0.hasPrefix("g:") }).map({ String($0.dropFirst(2)) }).sorted() {
            // A group inside another moved one has already gone along.
            guard tree(scope).has(path), GroupTree.parent(path) != group else { continue }
            do { try relocate(path, to: GroupTree.join(group, GroupTree.name(path)), scope: scope) }
            catch { errorMessage = error.localizedDescription; return }
        }
        place(items, in: group, scope: scope)
    }

    func finish(_ edit: GroupEdit, name: String) throws {
        switch edit.action {
        case .create(let parent, let items):
            let path = try create(name, in: parent, scope: edit.scope)
            move(items, to: path, scope: edit.scope)
        case .rename(let path):
            try relocate(path, to: GroupTree.join(GroupTree.parent(path), try GroupTree.validName(name)), scope: edit.scope)
        }
    }

    /// Starts from a pasted command, if there is one.
    func newHost(from line: String? = nil) {
        var h = line.map(Host.saved) ?? Host()
        if showsVault, section == .hosts { h.group = hostGroup }
        editing = h
    }

    var showsVault: Bool { currentIndex == nil && !showsDual }

    func showVault(_ s: VaultSection? = nil) {
        if let s { section = s }
        selectedTab = nil
    }

    /// Runs a snippet in a given tab and brings that tab to the front.
    func run(_ snippet: Snippet, in tab: Tab) {
        selectedTab = tab.id
        send(snippet, run: true)
    }
}
