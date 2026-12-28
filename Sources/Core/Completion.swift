import Foundation

/// The subcommands and options that Tab offers without asking anything.
struct CompletionTable {
    final class Node {
        let names: [String], english: String, chinese: String
        let takesValue: Bool, values: [String]
        fileprivate(set) var commands: [Node] = [], options: [Node] = []
        init(names: [String], english: String, chinese: String, takesValue: Bool = false, values: [String] = []) {
            self.names = names; self.english = english; self.chinese = chinese; self.takesValue = takesValue; self.values = values
        }
    }

    struct Item: Equatable, Identifiable {
        /// What it is called in the list, and what to add to what was typed.
        let title: String, detail: String, insert: String
        var id: String { title }
    }

    let roots: [Node]

    /// See the top of Resources/completions.txt.
    init(_ text: String) throws {
        let top = Node(names: [], english: "", chinese: "")
        var path = [top]
        for (i, line) in text.components(separatedBy: "\n").enumerated() where !line.trimmed.isEmpty && !line.hasPrefix("#") {
            let parts = line.components(separatedBy: " :: "), indent = line.prefix { $0 == " " }.count
            guard parts.count == 3, indent % 2 == 0, indent / 2 < path.count else { throw LaunchError("completions.txt:\(i + 1)") }
            var name = parts[0].trimmed, values: [String] = [], takesValue = false
            if name.hasPrefix("-"), let eq = name.firstIndex(of: "=") {
                takesValue = true
                values = name[name.index(after: eq)...].split(separator: "|").map(String.init)
                name = String(name[..<eq])
            }
            let node = Node(names: name.components(separatedBy: ","), english: parts[1].trimmed, chinese: parts[2].trimmed, takesValue: takesValue, values: values)
            path = Array(path.prefix(indent / 2 + 1))
            if name.hasPrefix("-") { path.last!.options.append(node) } else { path.last!.commands.append(node) }
            path.append(node)
        }
        roots = top.commands
    }

    func knows(_ program: String) -> Bool { roots.contains { $0.names.contains(program) } }

    /// What can follow `line`, the text between the prompt and the cursor.
    func items(for line: String) -> [Item] {
        guard var words = Self.lastCommand(line), let current = words.popLast() else { return [] }
        words = Self.withoutWrappers(words)
        func root(_ word: String) -> Node? {
            var name = word.split(separator: "/").last.map(String.init) ?? word
            if name.hasSuffix(".sh") { name.removeLast(3) }
            return roots.first { $0.names.contains(name) }
        }
        guard let first = words.first else { return root(current).map { next($0, after: " ") } ?? [] }
        guard var node = root(first) else { return [] }
        var known = node.options, used = Set<String>(), hasArgument = false, i = 1
        while i < words.count {
            let word = words[i]
            i += 1
            if word == "--" { return [] }
            if word.hasPrefix("-"), word != "-" {
                let name = String(word.prefix { $0 != "=" })
                if let o = known.first(where: { $0.names.contains(name) }) {
                    used.formUnion(o.names)
                    guard o.takesValue, !word.contains("=") else { continue }
                    if i == words.count { return Self.matching(o.values.map { ([$0], "") }, current, suffix: " ") }
                    i += 1
                } else if !hasArgument, !word.contains("="), i < words.count, !words[i].hasPrefix("-"), !node.commands.contains(where: { $0.names.contains(words[i]) }) {
                    i += 1 // probably the value of an option that is not in the table
                }
            } else if !hasArgument, let c = node.commands.first(where: { $0.names.contains(word) }) {
                node = c
                known = c.options + known
            } else { hasArgument = true }
        }
        if current.hasPrefix("-") { return options(known, used, current) }
        // The last word is complete and has its own subcommands.
        if !hasArgument, let c = node.commands.first(where: { $0.names.contains(current) }) { return c.commands.isEmpty ? [] : next(c, after: " ") }
        if !hasArgument, !node.commands.isEmpty { return Self.matching(node.commands.map { ($0.names, $0.text) }, current, suffix: " ") }
        // Commands like kafka-topics only have options.
        return current.isEmpty && words.count > 0 && root(first)!.commands.isEmpty ? options(known, used, "") : []
    }

    private func next(_ node: Node, after space: String) -> [Item] {
        (node.commands.isEmpty ? options(node.options, [], "") : Self.matching(node.commands.map { ($0.names, $0.text) }, "", suffix: " "))
            .map { Item(title: $0.title, detail: $0.detail, insert: space + $0.insert) }
    }

    private func options(_ all: [Node], _ used: Set<String>, _ typed: String) -> [Item] {
        Self.matching(all.filter { used.isDisjoint(with: $0.names) }.map { ($0.names, $0.text) }, typed, suffix: " ")
    }

    private static func matching(_ all: [(names: [String], text: String)], _ typed: String, suffix: String) -> [Item] {
        all.compactMap { entry in
            // The long name says more, unless a short one was begun.
            guard let name = entry.names.last(where: { $0.hasPrefix(typed) }), !entry.names.contains(typed) else { return nil }
            return Item(title: entry.names.joined(separator: ", "), detail: entry.text, insert: name.dropFirst(typed.count) + suffix)
        }
    }

    // MARK: Reading the line

    /// The words of the command at the end of the line; the last one is what is being typed.
    static func lastCommand(_ line: String) -> [String]? {
        var words: [String] = [], word = "", quote: Character?, escaped = false
        for c in line {
            if escaped { word.append(c); escaped = false; continue }
            if let q = quote { if c == q { quote = nil } else { word.append(c) }; continue }
            switch c {
            case "\\": escaped = true
            case "'", "\"": quote = c
            case " ", "\t", "\u{a0}": if !word.isEmpty { words.append(word); word = "" }
            case "|", "&", ";", "(", "`", "\n": words = []; word = ""
            default: word.append(c)
            }
        }
        return quote == nil && !escaped ? words + [word] : nil
    }

    /// Without `sudo -u x`, `time`, `NAME=value` and the like.
    private static func withoutWrappers(_ words: [String]) -> [String] {
        let wrappers: [String: Set<String>] = ["sudo": ["-u", "-g", "-h"], "doas": ["-u"], "time": [], "nohup": [], "env": ["-u"], "command": [], "watch": ["-n", "--interval"], "nice": ["-n"]]
        var rest = words[...]
        while let first = rest.first {
            if let eq = first.firstIndex(of: "="), eq != first.startIndex, !first.hasPrefix("-") { rest.removeFirst(); continue }
            guard let withValue = wrappers[first] else { break }
            rest.removeFirst()
            while let o = rest.first, o.hasPrefix("-") { rest.removeFirst(); if withValue.contains(o) { rest = rest.dropFirst() } }
        }
        return Array(rest)
    }

    /// The command in a line read from the screen. `prompt` is what stood there before typing began, if that is known.
    static func command(onScreen line: String, prompt: String?) -> String {
        if let prompt, !prompt.trimmed.isEmpty, line.hasPrefix(prompt) { return String(line.dropFirst(prompt.count)) }
        // After the last thing that looks like the end of a prompt: "$ ", "# ", "% ", "❯ "…
        var start = line.startIndex, i = line.startIndex
        while i < line.endIndex {
            let after = line.index(after: i)
            if "$#%>❯➜✗λ»".contains(line[i]), after < line.endIndex, line[after].isWhitespace { start = after }
            i = after
        }
        return String(line[start...])
    }
}

extension CompletionTable.Node { var text: String { L(english, chinese) } }

/// What has been typed since the prompt, as long as only plain typing happened.
/// It is ahead of the screen on slow connections, and forgotten with every Return.
struct TypedLine {
    /// nil after keys that the shell interprets, such as arrows and Tab.
    private(set) var text: String? = ""
    private(set) var prompt: String?

    var isEmpty: Bool { text == "" }
    mutating func began(after prompt: String) { self.prompt = prompt }
    mutating func forget() { text = nil }

    mutating func type(_ bytes: ArraySlice<UInt8>) {
        switch bytes.last {
        case 13, 10, 3, 4, 21: // Return, Ctrl-C, Ctrl-D, Ctrl-U
            text = ""
        case 127 where bytes.count == 1, 8 where bytes.count == 1:
            if text?.isEmpty == false { text!.removeLast() }
        default:
            guard !bytes.contains(where: { $0 < 32 }), let s = String(bytes: bytes, encoding: .utf8) else { text = nil; return }
            text? += s
        }
    }
}
