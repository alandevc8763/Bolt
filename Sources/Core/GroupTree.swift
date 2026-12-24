import Foundation

/// A named group. Nested ones have paths like "kafka/qa".
struct VaultGroup: Codable, Equatable {
    var path: String
    /// Things that cannot store their own group: aliases from ~/.ssh/config.
    var members: [String] = []
    /// For everything inside that has no color of its own.
    var color: HostColor?

    init(path: String, members: [String] = [], color: HostColor? = nil) { self.path = path; self.members = members; self.color = color }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        members = try c.decodeIfPresent([String].self, forKey: .members) ?? []
        color = try? c.decodeIfPresent(HostColor.self, forKey: .color)
    }
}

/// Paths are plain strings, and "" is the top level. Every ancestor of a group is itself a group.
struct GroupTree: Equatable {
    private(set) var groups: [VaultGroup] = []

    init(_ stored: [VaultGroup] = []) {
        for g in stored {
            let path = Self.normalized(g.path)
            insert(path)
            if let color = g.color { setColor(color, of: path) }
            g.members.forEach { if group(of: $0).isEmpty { assign($0, to: path) } }
        }
    }

    // MARK: Paths

    static func normalized(_ path: String) -> String {
        path.split(separator: "/").map { String($0).trimmed }.filter { !$0.isEmpty }.joined(separator: "/")
    }
    static func name(_ path: String) -> String { path.split(separator: "/").last.map(String.init) ?? "" }
    static func parent(_ path: String) -> String { path.split(separator: "/").dropLast().joined(separator: "/") }
    static func join(_ parent: String, _ name: String) -> String { parent.isEmpty ? name : parent + "/" + name }
    static func contains(_ group: String, _ path: String) -> Bool { group.isEmpty || path == group || path.hasPrefix(group + "/") }

    /// Every group on the way to `path`, outermost first, ending with itself.
    static func trail(_ path: String) -> [String] {
        path.split(separator: "/").reduce(into: []) { $0.append(join($0.last ?? "", String($1))) }
    }

    /// Where something in `path` ends up after `old` became `new`.
    static func remap(_ path: String, from old: String, to new: String) -> String {
        guard !old.isEmpty, contains(old, path) else { return path }
        return normalized(new + path.dropFirst(old.count))
    }

    // MARK: Reading

    var paths: [String] { groups.map(\.path).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    func has(_ path: String) -> Bool { path.isEmpty || groups.contains { $0.path == path } }
    func children(of parent: String) -> [String] { paths.filter { Self.parent($0) == parent } }
    func group(of member: String) -> String { groups.first { $0.members.contains(member) }?.path ?? "" }

    func ownColor(of path: String) -> HostColor? { groups.first { $0.path == path }?.color }
    /// Of the group itself, or the nearest one around it.
    func color(of path: String) -> HostColor? { Self.trail(path).reversed().lazy.compactMap(ownColor).first }

    // MARK: Changing

    mutating func setColor(_ color: HostColor?, of path: String) {
        if let i = groups.firstIndex(where: { $0.path == path }) { groups[i].color = color }
    }

    mutating func insert(_ path: String) {
        for p in Self.trail(path) where !has(p) { groups.append(VaultGroup(path: p)) }
    }

    static func validName(_ name: String) throws -> String {
        let n = name.trimmed
        guard !n.isEmpty else { throw LaunchError(L("Enter a group name", "請輸入群組名稱")) }
        guard !n.contains("/") else { throw LaunchError(L("Group names cannot contain “/”", "群組名稱不能包含「/」")) }
        return n
    }

    mutating func create(_ name: String, in parent: String) throws -> String {
        let path = Self.join(parent, try Self.validName(name))
        guard !has(path) else { throw LaunchError(L("There is already a group named “\(Self.name(path))” here", "這裡已經有「\(Self.name(path))」群組")) }
        insert(path)
        return path
    }

    /// Renames a group or moves it elsewhere, with everything inside.
    mutating func move(_ old: String, to new: String) throws {
        guard old != new else { return }
        guard !Self.contains(old, new) else { throw LaunchError(L("A group cannot be moved into itself", "不能把群組移到它自己裡面")) }
        guard !has(new) else { throw LaunchError(L("There is already a group named “\(Self.name(new))” there", "那裡已經有「\(Self.name(new))」群組")) }
        replace(old, with: new)
    }

    /// Removes only the group: what was inside moves up one level.
    mutating func dissolve(_ path: String) { if !path.isEmpty { replace(path, with: Self.parent(path)) } }

    private mutating func replace(_ old: String, with new: String) {
        self = GroupTree(groups.map { VaultGroup(path: Self.remap($0.path, from: old, to: new), members: $0.members, color: $0.color) }.filter { !$0.path.isEmpty })
    }

    mutating func assign(_ member: String, to path: String) {
        for i in groups.indices { groups[i].members.removeAll { $0 == member } }
        insert(path)
        if let i = groups.firstIndex(where: { $0.path == path }) { groups[i].members.append(member) }
    }
}
