import Foundation

/// The layout of one tab. Hosts are stored whole, so a workspace still opens after one was deleted.
indirect enum WorkspacePane: Codable, Equatable {
    case host(Host)
    case split(vertical: Bool, ratio: Double, first: WorkspacePane, second: WorkspacePane)

    var hosts: [Host] {
        switch self {
        case .host(let h): return [h]
        case .split(_, _, let a, let b): return a.hosts + b.hosts
        }
    }
}

/// Open tabs with their splits, to be opened again together.
struct Workspace: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var tabs: [WorkspacePane] = []
    var selected = 0

    var hosts: [Host] { tabs.flatMap(\.hosts) }
    func matches(_ q: String) -> Bool { name.localizedCaseInsensitiveContains(q) }
    /// How much of a split its first half gets, within usable limits.
    static func ratio(_ r: Double) -> Double { r.isFinite ? min(0.9, max(0.1, r)) : 0.5 }
}
