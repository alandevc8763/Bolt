import Foundation

/// Asks a tool itself what can come next, as its own shell completion does: tools built with
/// Cobra (kubectl, docker, helm, gh…) have a hidden command `__complete` that prints the names
/// and does nothing else.
struct ToolQuery: Equatable {
    /// Asked without the check below; everything else needs the user's consent and the check.
    static let known: Set<String> = ["kubectl", "oc", "docker", "podman", "nerdctl", "helm", "gh", "minikube", "kind"]
    /// Part of the name table of every Go program with Cobra 1.0 or later. Looked for in the file,
    /// so that no unknown program is ever started to find out.
    static let marker = "cobra.(*Command).initCompleteCmd"

    let program: String
    /// `NAME=value` in front of the command.
    let variables: [String: String]
    /// The words before the one being typed.
    let words: [String]
    let current: String

    /// nil where the tool cannot be asked, or would answer for something else than the shell would do.
    init?(_ line: String, allowed: Set<String> = []) {
        guard let (program, variables, words, current) = Self.parse(line), Self.known.contains(program) || allowed.contains(program) else { return nil }
        self.program = program; self.variables = variables; self.words = words; self.current = current
    }

    private static func parse(_ line: String) -> (String, [String: String], [String], String)? {
        // Whatever the shell would replace first is unknown here. Quotes in the last word would need quotes in the answer.
        guard !line.contains(where: { "$`*?{}<>\\".contains($0) }), var words = CompletionTable.lastCommand(line), let current = words.popLast(),
              line.hasSuffix(current), !words.contains(where: { $0.hasPrefix("~") || $0.contains("=~") }), !current.hasPrefix("~"), !words.contains("--") else { return nil }
        var variables: [String: String] = [:]
        while let first = words.first, first.range(of: "^[A-Za-z_][A-Za-z0-9_]*=", options: .regularExpression) != nil {
            let eq = first.firstIndex(of: "=")!
            variables[String(first[..<eq])] = String(first[first.index(after: eq)...])
            words.removeFirst()
        }
        guard !words.isEmpty else { return nil }
        let name = words.removeFirst()
        return (name == "k" ? "kubectl" : name, variables, words, current)
    }

    /// The program of a line, if it could be a tool that Bolt does not know yet.
    static func unknownProgram(_ line: String) -> String? {
        guard let (name, _, _, _) = parse(line), !known.contains(name), isName(name) else { return nil }
        return name
    }

    static func isName(_ name: String) -> Bool { name.range(of: "^[A-Za-z0-9][A-Za-z0-9._+-]*$", options: .regularExpression) != nil }

    /// What the tool is asked for. Simple words are left out, so one answer serves while more is typed.
    var asked: String {
        if current.hasPrefix("--"), !current.contains("=") { return "--" }
        if current.hasPrefix("-"), !current.contains("=") { return "-" }
        return current.contains(where: { "=/:,@".contains($0) }) ? current : ""
    }

    /// The same for every line that has the same answer.
    var key: [String] { [program] + variables.map { "\($0.key)=\($0.value)" }.sorted() + words + [asked] }

    var arguments: [String] { ["__complete"] + words + [asked] }
    var needsCheck: Bool { !Self.known.contains(program) }

    /// Kubernetes tools: the cluster that answers, so that it can be shown.
    var contextArguments: [String]? {
        guard ["kubectl", "oc"].contains(program), givenContext == nil else { return nil }
        var out = ["config", "current-context"]
        if let file = value(of: "--kubeconfig") { out.append("--kubeconfig=" + file) }
        return out
    }
    var givenContext: String? { value(of: program == "helm" ? "--kube-context" : "--context") }

    private func value(of option: String) -> String? {
        for (i, w) in words.enumerated() {
            if w == option, i + 1 < words.count { return words[i + 1] }
            if w.hasPrefix(option + "=") { return String(w.dropFirst(option.count + 1)) }
        }
        return nil
    }

    /// For a POSIX shell on a host. Everything typed is quoted.
    func script(command: String? = nil) -> String {
        let q = ShellWords.quote
        let set = (["COBRA_ACTIVE_HELP=0"] + variables.sorted { $0.key < $1.key }.map { "\($0.key)=\(q($0.value))" }).joined(separator: " ") + " "
        let name = q(command ?? program)
        var out = set + name + " " + arguments.map(q).joined(separator: " ")
        if needsCheck { out = Self.check(command ?? program) + " && " + out }
        if let c = contextArguments { out = "printf 'context %s\\n' \"$(\(set)\(name) \(c.map(q).joined(separator: " ")))\"; " + out }
        return out
    }

    /// Succeeds if the program can be asked. Only reads the file.
    static func check(_ program: String) -> String { "LC_ALL=C grep -qF '\(marker)' \"$(command -v \(ShellWords.quote(program)))\"" }

    static func canBeAsked(_ file: URL) -> Bool {
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true || (try? file.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
        return data.range(of: Data(marker.utf8)) != nil
    }

    // MARK: Answers

    struct Reply: Equatable {
        var names: [(name: String, detail: String)] = []
        /// More of the same word can follow, as after "--output=".
        var goesOn = false
        var context: String?
        static func == (a: Reply, b: Reply) -> Bool { a.names.map(\.name) == b.names.map(\.name) && a.goesOn == b.goesOn && a.context == b.context }
    }

    /// nil if this is not an answer: the tool is missing, too old, or failed.
    static func reply(_ output: String) -> Reply? {
        var lines = output.components(separatedBy: "\n"), reply = Reply()
        if let first = lines.first, first.hasPrefix("context ") { reply.context = clean(String(first.dropFirst(8))); lines.removeFirst() }
        while lines.last?.trimmed.isEmpty == true { lines.removeLast() }
        guard let last = lines.popLast(), last.hasPrefix(":"), let directive = Int(String(last.dropFirst()).trimmed), directive & 1 == 0 else { return nil }
        // 8 and 16 mean "file names like these": that is for the shell.
        guard directive & 24 == 0 else { return reply }
        reply.goesOn = directive & 2 != 0
        var seen = Set<String>()
        for line in lines where !line.hasPrefix("_activeHelp_") {
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            // Names come from a host or cluster and end up in a shell: nothing that could act as a key.
            guard let name = parts.first, !name.isEmpty, name == clean(name), seen.insert(name).inserted else { continue }
            reply.names.append((name, parts.count > 1 ? clean(parts[1]) ?? "" : ""))
        }
        return reply
    }

    /// Without surrounding space; nil if nothing is left or something in it is not plain text.
    private static func clean(_ s: String) -> String? {
        let t = s.trimmed
        return t.isEmpty || t.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) } ? nil : t
    }

    /// The answer for what is typed now, together with what the table knows. The tool decides what
    /// exists; the table brings its order and translations.
    func items(_ reply: Reply, table: [CompletionTable.Item]) -> [CompletionTable.Item] {
        // After "--output=" only the value is answered.
        let typed = current.hasPrefix("-") ? current.firstIndex(of: "=").map { String(current[current.index(after: $0)...]) } ?? current : current
        let found = reply.names.filter { $0.name.hasPrefix(typed) }
        guard !found.isEmpty else { return table }
        let names = Set(found.map(\.name))
        var out = table.filter { $0.title.hasPrefix("-") || !names.isDisjoint(with: $0.title.components(separatedBy: ", ")) }
        var shown = Set(out.flatMap { $0.title.components(separatedBy: ", ") }), i = 0
        while i < found.count {
            let (name, detail) = found[i]
            i += 1
            guard !shown.contains(name) else { continue }
            shown.insert(name)
            var title = name
            // "--all-namespaces" and "-A" are one option.
            if name.hasPrefix("--"), !detail.isEmpty, i < found.count, found[i].detail == detail, found[i].name.count == 2, found[i].name.hasPrefix("-"), shown.insert(found[i].name).inserted {
                title = found[i].name + ", " + name
                i += 1
            }
            let more = name.dropFirst(typed.count)
            out.append(.init(title: title, detail: detail, insert: Self.escaped(more) + (reply.goesOn || name.hasSuffix("=") ? "" : " ")))
        }
        return out
    }

    private static func escaped(_ s: Substring) -> String {
        s.reduce(into: "") { out, c in
            if !(c.isLetter || c.isNumber || "@%+=:,./-_".contains(c)) { out.append("\\") }
            out.append(c)
        }
    }

    // MARK: Asking on this Mac

    /// Blocks. `folder` is where the user's shell is.
    func ask(_ environment: [String: String], folder: String?, limit: TimeInterval) -> Reply? {
        var env = environment.merging(variables) { $1 }
        env["COBRA_ACTIVE_HELP"] = "0"
        guard let path = ShellEnvironment.find(program, in: env), !needsCheck || Self.canBeAsked(URL(fileURLWithPath: path)) else { return nil }
        var context: String?
        let group = DispatchGroup()
        if let c = contextArguments {
            DispatchQueue.global(qos: .userInitiated).async(group: group) { context = Subprocess.output(path, [program] + c, env, folder: folder, limit: limit) }
        }
        let text = Subprocess.output(path, [program] + arguments, env, folder: folder, limit: limit)
        group.wait()
        guard let text, var reply = Self.reply(text) else { return nil }
        reply.context = context.flatMap(Self.clean)
        return reply
    }
}

extension Subprocess {
    /// What a program printed, or nil if it could not be started or did not finish in time. Blocks.
    static func output(_ program: String, _ argv: [String], _ env: [String: String], folder: String?, limit: TimeInterval) -> String? {
        guard let p = try? pipe() else { return nil }
        defer { Darwin.close(p.read) }
        let null = open("/dev/null", O_WRONLY | O_CLOEXEC)
        let pid = try? spawn(program, argv, env, output: p.write, error: null, folder: folder)
        Darwin.close(p.write); Darwin.close(null)
        guard let pid else { return nil }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 65_536), done = false
        let end = Date().addingTimeInterval(limit)
        while data.count < 8 << 20 {
            var f = pollfd(fd: p.read, events: Int16(POLLIN), revents: 0)
            let left = end.timeIntervalSinceNow
            guard left > 0 else { break }
            let ready = poll(&f, 1, Int32(left * 1000) + 1)
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { break }
            let n = read(p.read, &buffer, buffer.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { done = true; break }
            data.append(contentsOf: buffer[0..<n])
        }
        kill(-pid, SIGKILL)
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        return done ? String(decoding: data, as: UTF8.self) : nil
    }
}

/// A plain shell on a host, on its own connection, that runs one small script after another.
/// Not the user's shell: what was changed there, such as KUBECONFIG, is not known here.
final class CommandChannel {
    /// Goes through the login shell for its PATH and ends up in a shell with known syntax.
    static let remoteCommand = "exec $SHELL -l -c 'exec /bin/sh'"

    private let connection: SFTPConnection
    private let token = "bolt-" + UUID().uuidString
    private let lock = NSLock()
    private var waiting: [Int: (String?) -> Void] = [:], next = 0

    init(_ connection: SFTPConnection) {
        self.connection = connection
        Thread.detachNewThread { [self] in
            var pending = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
            while true {
                let n = read(connection.input, &buffer, buffer.count)
                if n < 0 && errno == EINTR { continue }
                guard n > 0, pending.count < 8 << 20 else { break }
                pending.append(contentsOf: buffer[0..<n])
                while let end = pending.range(of: Data("\n\(token) end\n".utf8)) {
                    let part = String(decoding: pending[pending.startIndex..<end.lowerBound], as: UTF8.self)
                    pending = Data(pending[end.upperBound...])
                    // What profile scripts print comes before the first marker.
                    guard let start = part.range(of: "\(token) ", options: .backwards), let nl = part[start.upperBound...].firstIndex(of: "\n"),
                          let id = Int(part[start.upperBound..<nl]) else { continue }
                    finish(id, String(part[part.index(after: nl)...]))
                }
            }
            Darwin.close(connection.input)
            lock.lock(); let left = waiting; waiting = [:]; lock.unlock()
            left.values.forEach { $0(nil) }
        }
    }

    private func finish(_ id: Int, _ text: String?) {
        lock.lock(); let done = waiting.removeValue(forKey: id); lock.unlock()
        done?(text)
    }

    /// `done` gets what the script printed, or nil after `limit` or when the connection ended. It runs on any thread.
    func run(_ script: String, limit: TimeInterval, done: @escaping (String?) -> Void) {
        lock.lock()
        guard !closed else { lock.unlock(); done(nil); return }
        next += 1
        let id = next
        waiting[id] = done
        // In the background, so that a slow answer does not hold up the next one.
        let line = "( r=$( { \(script); } </dev/null 2>/dev/null ); printf '\\n%s\\n%s\\n%s\\n' '\(token) \(id)' \"$r\" '\(token) end' ) &\n"
        let bytes = Array(line.utf8)
        var sent = 0
        while sent < bytes.count {
            let n = bytes.withUnsafeBytes { write(connection.output, $0.baseAddress! + sent, $0.count - sent) }
            if n > 0 { sent += n } else if errno != EINTR { break }
        }
        lock.unlock()
        guard sent == bytes.count else { finish(id, nil); return }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit) { [weak self] in self?.finish(id, nil) }
    }

    private var closed = false
    func close() {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        connection.close()
        Darwin.close(connection.output)
    }
}

/// Whether the shell that Bolt can ask is the one the user is typing in.
enum ShellPlace {
    /// `user@host` of a prompt; nil if there is none or the line is no prompt.
    static func identity(_ prompt: String) -> String? {
        guard let last = prompt.trimmed.last, "$#%>❯➜✗λ»".contains(last), let r = prompt.range(of: "[A-Za-z0-9._-]+@[A-Za-z0-9._-]+", options: .regularExpression) else { return nil }
        return String(prompt[r])
    }

    /// The folder of the shell that has the terminal, or nil if another program has it, such as ssh or sudo.
    static func folder(terminal fd: Int32) -> String? {
        let pid = tcgetpgrp(fd)
        guard pid > 0 else { return nil }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0,
              ["zsh", "bash", "sh", "dash", "fish", "ksh", "tcsh", "csh"].contains((String(cString: path) as NSString).lastPathComponent) else { return nil }
        var info = proc_vnodepathinfo()
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, Int32(MemoryLayout<proc_vnodepathinfo>.size)) > 0 else { return nil }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }
}
