import Foundation

/// One line of a file list, on this Mac or on a server.
struct FileRow: Identifiable, Equatable {
    /// The path as bytes, because names on a server need not be valid text.
    let id: Data
    var name: String
    var isFolder = false, isLink = false, isRegular = true
    var size: UInt64?, modified: Date?, permissions = ""

    enum Column: String { case name, size, modified }

    init(id: Data, name: String) { self.id = id; self.name = name }

    init(_ e: RemoteEntry) {
        id = Data(e.path.bytes); name = e.name
        isFolder = e.attributes.isDirectory; isLink = e.isLink; isRegular = e.attributes.isRegular
        size = isFolder ? nil : e.attributes.size
        modified = e.attributes.modified; permissions = e.attributes.permissions
    }

    /// Folders stay on top in every order; equal values are ordered by name.
    static func sorted(_ rows: [FileRow], by column: Column = .name, ascending: Bool = true) -> [FileRow] {
        rows.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            let byName = a.name.localizedStandardCompare(b.name)
            switch column {
            case .name: return byName == (ascending ? .orderedAscending : .orderedDescending)
            case .size:
                let x = a.size ?? 0, y = b.size ?? 0
                return x == y ? byName == .orderedAscending : (x < y) == ascending
            case .modified:
                let x = a.modified ?? .distantPast, y = b.modified ?? .distantPast
                return x == y ? byName == .orderedAscending : (x < y) == ascending
            }
        }
    }
}

/// Reading and changing folders on this Mac.
enum LocalFolder {
    static func list(_ folder: URL) throws -> [FileRow] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).compactMap { name in
            let url = folder.appendingPathComponent(name)
            var s = Darwin.stat()
            guard lstat(url.path, &s) == 0 else { return nil } // gone meanwhile
            var row = FileRow(id: Data(url.path.utf8), name: name)
            if s.st_mode & S_IFMT == S_IFLNK {
                row.isLink = true
                var target = Darwin.stat()
                if fstatat(AT_FDCWD, url.path, &target, 0) == 0 { s = target }
            }
            var a = RemoteAttributes()
            a.mode = UInt32(s.st_mode)
            row.isFolder = a.isDirectory; row.isRegular = a.isRegular; row.permissions = a.permissions
            row.size = row.isFolder ? nil : UInt64(max(0, s.st_size))
            row.modified = Date(timeIntervalSince1970: TimeInterval(s.st_mtimespec.tv_sec))
            return row
        }
    }

    /// What was typed as a path; "~" is the home folder and relative paths start at the current one.
    static func resolve(_ text: String, in folder: URL) -> URL {
        let t = text.trimmed
        if t.isEmpty { return folder }
        let path = (t as NSString).expandingTildeInPath
        return (path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder.appendingPathComponent(path)).standardizedFileURL
    }

    private static func target(_ name: String, in folder: URL) throws -> URL {
        guard RemoteEntry.isSafe(Array(name.utf8)) else { throw LaunchError(L("This name cannot be used", "不能使用這個名稱")) }
        return folder.appendingPathComponent(name)
    }

    static func create(_ name: String, in folder: URL) throws {
        let url = try target(name, in: folder)
        guard mkdir(url.path, 0o777) == 0 else {
            throw LaunchError(errno == EEXIST ? L("“\(name)” already exists", "已經有「\(name)」") : String(cString: strerror(errno)))
        }
    }

    /// Never replaces another file. Changing only upper and lower case is fine.
    static func rename(_ url: URL, to name: String) throws {
        let new = try target(name, in: url.deletingLastPathComponent())
        guard new.path != url.path else { return }
        let flags = name.caseInsensitiveCompare(url.lastPathComponent) == .orderedSame ? 0 : UInt32(RENAME_EXCL)
        guard renamex_np(url.path, new.path, flags) == 0 else {
            throw LaunchError(errno == EEXIST ? L("“\(name)” already exists", "已經有「\(name)」") : String(cString: strerror(errno)))
        }
    }
}
