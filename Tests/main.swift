import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    print((ok ? "ok    " : "FAIL  ") + what + (ok ? "" : "  (line \(line))"))
    if !ok { failures += 1 }
}
func args(_ edit: (inout Host) -> Void) -> [String]? {
    var h = Host(); edit(&h)
    return (try? Launch.resolve(h, shell: "/bin/zsh")).map { [$0.program] + $0.args }
}

// Launch
check(args { $0.address = "web1" } == ["ssh", "--", "web1"], "ssh alias")
check(args { $0.address = "h"; $0.user = "u"; $0.port = "2222"; $0.jumpHost = "j"; $0.sshArgs = "-L 80:a:80 -o 'X=a b'" }
      == ["ssh", "-p", "2222", "-J", "j", "-L", "80:a:80", "-o", "X=a b", "--", "u@h"], "ssh options")
check(args { $0.address = "h"; $0.remoteCommand = "tmux a || tmux" } == ["ssh", "-t", "--", "h", "tmux a || tmux"], "ssh remote command")
check(args { $0.address = "-oProxyCommand=evil" } == nil, "rejects option injection in address")
check(args { $0.address = "h"; $0.user = "-oX" } == nil, "rejects option injection in user")
check(args { $0.address = "h"; $0.port = "99999" } == nil, "rejects bad port")
check(args { _ in } == nil, "rejects empty address")
check(args { $0.kind = .gcloud; $0.address = "vm"; $0.user = "u"; $0.project = "p"; $0.zone = "z"; $0.route = .iap }
      == ["gcloud", "compute", "ssh", "u@vm", "--project=p", "--zone=z", "--tunnel-through-iap"], "gcloud iap")
check(args { $0.kind = .gcloud; $0.address = "vm"; $0.gcloudArgs = "--ssh-key-expire-after=1h"; $0.sshArgs = "-A"; $0.remoteCommand = "top" }
      == ["gcloud", "compute", "ssh", "vm", "--ssh-key-expire-after=1h", "--", "-A", "-t", "top"], "gcloud extra args and command")
check(args { $0.kind = .command; $0.command = "aws ssm start-session --target i-1" }
      == ["/bin/zsh", "-l", "-i", "-c", "aws ssm start-session --target i-1"], "custom command")
check(args { $0.kind = .command; $0.command = "  " } == nil, "rejects empty command")

// Words
check((try? ShellWords.split(#"a "b c" d\ e '' "x\"y""#)) == ["a", "b c", "d e", "", "x\"y"], "word splitting")
check((try? ShellWords.split("'oops")) == nil, "unbalanced quote")
for w in ["a b", "it's", "", "$HOME", "a;b", "plain"] {
    check((try? ShellWords.split(ShellWords.quote(w))) == [w], "quote round trip: [\(w)]")
}

// Files
let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bolt-tests-\(getpid())")
try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
func put(_ name: String, _ text: String) { try! text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8) }
put("config", "Include inc*\n# c\nHost *\n  User nobody\nHost a b *.x !no\n  HostName 1.2.3.4\n  User=bob\nHost gce\n\tProxyCommand gcloud x %h\nMatch host z\n  User zed\nHost a\n HostName dup\n")
put("inc1", "Host fromInclude\n  User inc\n")
let entries = SSHConfig.load(dir.path + "/config")
check(entries.map(\.alias) == ["fromInclude", "a", "b", "gce"], "ssh config aliases, include, wildcards, dedupe")
check(entries[1].hostName == "1.2.3.4" && entries[1].user == "bob" && entries[2].user == "bob", "ssh config values")
check(entries[3].hasProxyCommand && !entries[1].hasProxyCommand && entries[3].user == "", "ssh config proxy command")

let file = HostFile(url: dir.appendingPathComponent("sub/hosts.json"))
check((try? file.load()) == [], "missing file loads empty")
var h = Host(name: "主機", kind: .gcloud); h.address = "vm"; h.route = .iap
try! file.save([h])
check((try? file.load()) == [h], "store round trip")
check((try! FileManager.default.attributesOfItem(atPath: file.url.path)[.posixPermissions] as? Int) == 0o600, "store is private")
put("old.json", #"[{"kind":"ssh","address":"x","future":1}]"#)
check((try? HostFile(url: dir.appendingPathComponent("old.json")).load())?.first?.address == "x", "tolerates missing and unknown fields")
put("bad.json", "{")
check((try? HostFile(url: dir.appendingPathComponent("bad.json")).load()) == nil, "corrupt file is an error, not empty")

// Environment
let env = ShellEnvironment.parse(Data("A=1\0B=x=y\nz\0".utf8))
check(env == ["A": "1", "B": "x=y\nz"], "env parsing")
check(ShellEnvironment.find("ls", in: ["PATH": "/nope:/bin"]) == "/bin/ls", "PATH lookup")
put("slow", "#!/bin/sh\nsleep 30\n")
try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path + "/slow")
let t0 = Date()
check(ShellEnvironment.capture(dir.path + "/slow", timeout: 0.5) == nil && Date().timeIntervalSince(t0) < 3, "hung shell times out")

// gcloud
let vms = try! GCloud.parseInstances(Data(#"[{"name":"b","zone":"https://x/zones/asia-east1-b","status":"RUNNING","networkInterfaces":[{"accessConfigs":[{"natIP":"1.1.1.1"}]}]},{"name":"a","zone":"z","networkInterfaces":[{}]}]"#.utf8))
check(vms.map(\.name) == ["a", "b"] && vms[1].zone == "asia-east1-b", "gcloud instances")
check(GCloud.host(for: vms[0], project: "p").route == .iap && GCloud.host(for: vms[1], project: "p").route == .automatic, "VMs without an external IP use IAP")

// Snippets
func input(_ c: String, run: Bool, bracketed: Bool = false) -> String? { Snippet(command: c).input(run: run, bracketedPaste: bracketed) }
check(input("ls\n", run: true) == "ls\r" && input("a\r\nb", run: true) == "a\rb\r", "snippet run")
check(input("ls -la\n", run: false) == "ls -la", "snippet insert never presses Return")
check(input("a\nb", run: false) == nil, "multi-line insert refused without bracketed paste")
check(input("a\nb\u{1b}[201~c", run: false, bracketed: true) == "\u{1b}[200~a\nb[201~c\u{1b}[201~", "bracketed insert cannot be escaped")
check(input(" \n".trimmed, run: true) == nil, "empty snippet")

// Forwards
func fwd(_ edit: (inout Forward) -> Void) -> Forward { var f = Forward(); f.listenPort = "8080"; f.targetPort = "80"; edit(&f); return f }
func spec(_ edit: (inout Forward) -> Void) -> [String]? { (try? fwd(edit).sshArguments()).map { Array($0[2...3]) } }
check(spec { _ in } == ["-L", "8080:localhost:80"], "local forward")
check(spec { $0.kind = .remote; $0.bindAddress = "0.0.0.0" } == ["-R", "0.0.0.0:8080:localhost:80"], "remote forward")
check(spec { $0.kind = .dynamic; $0.targetPort = "" } == ["-D", "8080"], "SOCKS forward ignores target")
check(spec { $0.targetHost = "fd00::1"; $0.bindAddress = "[::1]" } == ["-L", "[::1]:8080:[fd00::1]:80"], "IPv6 forward")
check(spec { $0.listenPort = "0" } == nil && spec { $0.targetPort = "x" } == nil && spec { $0.targetHost = "a b" } == nil, "rejects bad forward")
check(!fwd { _ in }.isExposed && fwd { $0.bindAddress = "0.0.0.0" }.isExposed, "exposure detection")
var via = Host(name: "", kind: .ssh); via.address = "h"; via.remoteCommand = "tmux"; via.sshArgs = "-A"
let fl = try! Launch.resolve(via, shell: "/bin/zsh", forward: fwd { _ in }).args
check(fl.first == "-N" && Array(fl.suffix(3)) == ["-A", "--", "h"], "ssh forward skips the remote command")
via.kind = .gcloud; via.address = "vm"
let gl = try! Launch.resolve(via, shell: "/bin/zsh", forward: fwd { _ in }).args
check(Array(gl[..<5]) == ["compute", "ssh", "vm", "--", "-N"] && gl.last == "-A", "gcloud forward")
via.kind = .command; via.command = "x"
check((try? Launch.resolve(via, shell: "/bin/zsh", forward: fwd { _ in })) == nil, "custom commands cannot forward")
let ff = JSONFile<Forward>(url: dir.appendingPathComponent("f.json"))
let saved = [fwd { $0.host = .saved(UUID()) }, fwd { $0.host = .sshConfig("a") }]
try! ff.save(saved)
let fd = socket(AF_INET, SOCK_STREAM, 0)
var sa = sockaddr_in(); sa.sin_family = sa_family_t(AF_INET); sa.sin_addr.s_addr = inet_addr("127.0.0.1")
var len = socklen_t(MemoryLayout<sockaddr_in>.size)
withUnsafeMutablePointer(to: &sa) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = bind(fd, $0, len); listen(fd, 1); getsockname(fd, $0, &len) } }
let busy = String(UInt16(bigEndian: sa.sin_port))
check(PortCheck.conflict(for: fwd { $0.listenPort = busy }) != nil, "busy port on 127.0.0.1 only is a conflict")
check(PortCheck.conflict(for: fwd { $0.listenPort = busy; $0.kind = .remote }) == nil, "remote forwards do not check local ports")
close(fd)
check(PortCheck.conflict(for: fwd { $0.listenPort = busy }) == nil, "freed port is available")
check((try? ff.load()) == saved, "forward round trip")

put("oldf.json", #"[{"kind":"local","listenPort":"1","targetPort":"2"}]"#)
check((try? JSONFile<Forward>(url: dir.appendingPathComponent("oldf.json")).load())?.first?.autoReconnect == true, "forwards saved before auto-reconnect still load")

// Reconnect
var rp = ReconnectPolicy()
check(rp.nextDelay(exitCode: 255, output: "") == nil, "never retries a forward that never worked")
rp.connected()
check((0..<6).map { _ in rp.nextDelay(exitCode: 255, output: "timed out") } == [2, 5, 10, 30, 60, 60], "backs off")
rp.conditionsChanged()
check(rp.nextDelay(exitCode: 255, output: "") == 2, "network change resets backoff")
check(rp.nextDelay(exitCode: 0, output: "") == nil, "clean exit is final")
check(rp.nextDelay(exitCode: 255, output: "x: Permission denied (publickey).") == nil, "stops on rejected login")
check(rp.nextDelay(exitCode: nil, output: "") != nil, "launch failure after working is retried")

// Log text
func log(_ s: String) -> [String] { var t = LogText(); let l = t.feed(Array(s.utf8)); return l + [t.finish()].compactMap { $0 } }
check(log("\u{1b}[31mred\u{1b}[0m ok\r\nnext") == ["red ok", "next"], "log strips colour")
check(log("10%\r50%\r100%\n") == ["100%"], "log applies carriage return")
check(log("lx\u{8} \u{8}s\n") == ["ls"], "log applies backspace")
check(log("%      \r \r\u{1b}[0m\u{1b}[J$ ls\u{1b}[K\n") == ["$ ls"], "log handles zsh prompt")
check(log("中文\u{1b}[2D字\n") == ["中字"], "log counts wide characters")
check(log("e\u{301}中\u{fe0f}!\n") == ["e\u{301}中\u{fe0f}!"], "log keeps combining marks")
check(log("\u{1b}]0;title\u{7}a\u{1b}]8;;http://x\u{1b}\\b\u{1b}(Bc\n") == ["abc"], "log drops titles and links")
check(log("$ vim\n\u{1b}[?1049hSECRET\n\u{1b}[?1049l$ \n") == ["$ vim", "[全螢幕程式,內容略過]", "$"], "log skips full-screen programs")
check(log("abcd\u{1b}[3D\u{1b}[1P\n") == ["acd"], "log applies delete character")
check(log("a\tb\n") == ["a       b"], "log expands tabs")
var split = LogText(); var got: [String] = []
for b in "ab\u{1b}[1m中文🚀\u{1b}[0m\n".utf8 { got += split.feed([b]) }
check(got == ["ab中文🚀"], "log survives any chunk boundary")
var junk = LogText(); _ = junk.feed((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 2654435761 >> 13) }); _ = junk.finish()
check(true, "log survives binary data")

// Recorder
let logs = dir.appendingPathComponent("logs")
let r1 = try! Recorder(name: "a/b:c ../主機", directory: logs), r2 = try! Recorder(name: "a/b:c ../主機", directory: logs)
check(r1.url != r2.url && r1.url.deletingLastPathComponent().deletingLastPathComponent().path == logs.path, "log files are unique and stay in the folder")
r1.append(Array("hello\r\npartial".utf8)); r1.finish(); r2.finish()
let logged = try! String(contentsOf: r1.url, encoding: .utf8)
check(logged.contains("] hello\n") && logged.contains("] partial\n") && logged.hasSuffix("停止記錄 ---\n"), "log content")
check((try! FileManager.default.attributesOfItem(atPath: r1.url.path)[.posixPermissions] as? Int) == 0o600, "log is private")

try? FileManager.default.removeItem(at: dir)
print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
