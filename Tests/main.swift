import Foundation

Language.current = .chinese // most checks below compare Chinese messages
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

// Pasted gcloud commands
func gc(_ s: String) -> Host? { GCloud.host(fromCommand: s) }
func gcArgs(_ s: String) -> [String]? { gc(s).flatMap { try? Launch.resolve($0, shell: "").args } }
let pastedVM = gc(#"gcloud compute ssh --zone "asia-east1-a" "vm-1" --tunnel-through-iap --project "my-project""#)
check(pastedVM?.kind == .gcloud && pastedVM?.address == "vm-1" && pastedVM?.zone == "asia-east1-a" && pastedVM?.project == "my-project" && pastedVM?.route == .iap && pastedVM?.gcloudArgs == "" && pastedVM?.command == "", "gcloud command becomes fields")
check(gcArgs("gcloud --account=a@b.c compute ssh me@vm --zone=z --internal-ip --ssh-key-file ~/k --network n -- -A -L '80:my host:80'") == ["compute", "ssh", "me@vm", "--zone=z", "--internal-ip", "--ssh-key-file=" + NSHomeDirectory() + "/k", "--account=a@b.c", "--network=n", "--", "-A", "-L", "80:my host:80"], "nothing is lost")
check(gc("gcloud compute ssh vm")?.route == .automatic && gc("  /opt/x/bin/gcloud compute ssh vm  ")?.address == "vm", "short forms")
check(["gcloud compute ssh vm --command=ls", "gcloud compute ssh vm --command ls", "gcloud compute ssh vm -- uptime", "gcloud compute ssh vm -- -t top", "gcloud compute ssh vm; ls", "gcloud compute ssh $VM", "gcloud compute ssh", "gcloud compute ssh vm --zone", "gcloud compute ssh a b",
       "gcloud compute ssh vm --new-option x", "gcloud compute ssh vm --dry-run", "gcloud compute ssh vm --tunnel-through-iap --internal-ip", "gcloud beta compute ssh vm", "gcloud compute scp a vm:b", "ssh vm"].allSatisfy { gc($0) == nil }, "anything else stays a command")
check(Host.saved(from: "gcloud compute ssh vm -- top").command == "gcloud compute ssh vm -- top" && Host.saved(from: "gcloud compute ssh vm").kind == .gcloud && Host.typed("gcloud compute ssh vm").kind == .command && Host.saved(from: "aws ssm start-session --target i-1").kind == .aws, "saving takes commands apart, running does not")

// Pasted ssh commands
func sc(_ s: String) -> Host? { SSHCommand.host(fromCommand: s) }
func scArgs(_ s: String) -> [String]? { sc(s).flatMap { try? Launch.resolve($0, shell: "").args } }
let pastedSSH = sc(#"ssh -i "~/k.pem" -p 2222 ubuntu@203.0.113.9"#)
check(pastedSSH?.kind == .ssh && pastedSSH?.address == "203.0.113.9" && pastedSSH?.user == "ubuntu" && pastedSSH?.port == "2222" && pastedSSH?.identityFile == "~/k.pem" && pastedSSH?.sshArgs == "", "ssh command becomes fields")
check(scArgs("ssh vm -At -p2222 -J b@j -o 'A=b c' -L 80:x:80 -l me") == ["-p", "2222", "-J", "b@j", "-At", "-o", "A=b c", "-L", "80:x:80", "--", "me@vm"], "ssh options are kept")
check(sc("me@vm.example")?.user == "me" && sc("10.0.0.5")?.address == "10.0.0.5" && Host.typed("me@vm").kind == .ssh && Host.typed("ssh vm").kind == .command, "a bare address is an ssh host")
check(["ssh vm uptime", "ssh -t vm 'sudo su -'", "ssh", "ssh -N vm", "ssh -fN vm", "ssh vm; ls", "ssh $H", "ssh ssh://a@b:2", "ssh -p x vm", "ssh -l a b@vm", "ssh -p", "htop", "vm", "10.0.0", "mosh a@b"].allSatisfy { sc($0) == nil }, "other ssh commands stay commands")
check(Host.saved(from: "ssh me@vm").kind == .ssh && Host.saved(from: "ssh vm top").kind == .command && Host.saved(from: "docker exec -it a sh").kind == .command, "pasted commands are recognized")

// Connection test
func probe(_ s: String) -> ConnectionProbe? { try? ConnectionProbe(.saved(from: s)) }
func probeArgs(_ s: String) -> [String]? { if case .ssh(let l)? = probe(s) { return l.args } else { return nil } }
check(probeArgs("ssh me@vm")?.first == "-N" && probeArgs("ssh me@vm")?.suffix(2) == ["--", "me@vm"], "an ssh test only logs in")
check(probeArgs("gcloud compute ssh vm --zone=z --tunnel-through-iap -- -A").map { $0.prefix(5) == ["compute", "ssh", "vm", "--zone=z", "--tunnel-through-iap"] && $0[5] == "--" && $0[6] == "-N" && $0.last == "-A" } == true, "a gcloud test only logs in")
var probeWithCommand = Host.saved(from: "ssh vm"); probeWithCommand.remoteCommand = "reboot"
if case .ssh(let l)? = try? ConnectionProbe(probeWithCommand) { check(!l.args.contains("reboot") && !l.args.contains("-t"), "a test runs no command") } else { check(false, "a test runs no command") }
check(["gcloud compute ssh vm --command=reboot", "docker exec -it a sh", "ssh -f vm sleep 9", "ssh vm; ls", "aws ssm start-session --target i-1 --document-name D"].allSatisfy { probe($0) == nil }, "commands that would do something are not tested")
if case .aws(let l)? = probe("aws ssm start-session --target i-1 --region r --profile p") { check(l.args == ["ssm", "start-session", "--target", "i-1", "--region", "r", "--profile", "p"], "aws test") } else { check(false, "aws test") }
check(ConnectionProbe.session("\r\nStarting session with SessionId: me-1\r\n", codes: 0) == .waiting && ConnectionProbe.session("\r\nStarting session with SessionId: me-1\r\n\u{1b}[?2004hsh-4.2$ ", codes: 0) == .ready
    && ConnectionProbe.session("Starting session with SessionId: me-1\nCannot perform start session: EOF\n", codes: 0) == .waiting, "an aws session counts once its shell answers")
check(ConnectionProbe.session("Enter MFA code for arn:x: ", codes: 0) == .needsCode("Enter MFA code for arn:x:") && ConnectionProbe.session("Enter MFA code for arn:x: ", codes: 1) == .waiting, "MFA codes are asked for once")
check(ConnectionProbe.explain("ssh: connect to host x port 22: Connection refused\n\nRecommendation: To check for possible causes of SSH\nfoo\nERROR: (gcloud.compute.ssh) [/usr/bin/ssh] exited with return code [255].").hasSuffix("ssh: connect to host x port 22: Connection refused"), "errors show what ssh said")

// Terminal reconnect
func ends(_ out: String, _ code: Int32? = 255, _ t: TerminalReconnect.Transport = .ssh, typed: Bool = true, lasted: Double = 99) -> TerminalReconnect.Decision {
    var r = TerminalReconnect(); return r.next(t, exitCode: code, output: out, typed: typed, lasted: lasted)
}
let lostSSH = "$ ls\r\nConnection to 10.0.0.1 closed by remote host.\r\r\nConnection to 10.0.0.1 closed.\r\n"
let gcloudEnd = "\n\nRecommendation: To check for possible causes of SSH connectivity issues and get\nrecommendations, rerun\n\ngcloud compute ssh x --troubleshoot\n\nERROR: (gcloud.compute.ssh) [/usr/bin/ssh] exited with return code [255].\n"
check(ends(lostSSH) == .retry(2) && ends(lostSSH + gcloudEnd) == .retry(2), "ssh and gcloud drops reconnect")
check(ends("$ client_loop: send disconnect: Broken pipe\r\n") == .retry(2) && ends("\u{1b}[?1049h\u{1b}[2J~\u{1b}[?1lTimeout, server 10.0.0.1 not responding.\r\n") == .retry(2), "drops in the middle of a line or in vim")
check(ends("ls: Permission denied\r\n" + lostSSH) == .retry(2), "earlier output does not matter")
check(ends("$ exit\r\nlogout\r\nConnection to h closed.\r\n", 0) == .stop && ends("$ exit\r\nlogout\r\nConnection to h closed.\r\n", 1) == .stop, "logging out is final")
check(ends(lostSSH + "me@outer:~$ exit\r\nlogout\r\nConnection to outer closed.\r\n") == .stop, "a drop of an inner ssh is not ours")
check(ends("Connection to h closed.\r\n") == .stop && ends("ssh: connect to host h port 22: Connection noServer\r\n") == .stop && ends(lostSSH, 143) == .stop, "~., a first failure and kill are final")
let idleSSM = "\nStarting session with SessionId: me-1\n$ \n\nSessionId: me-1 : Your session timed out due to inactivity.\n\n"
check(ends(idleSSM, 0, .aws) == .retry(2) && ends(idleSSM, 0, .aws, typed: false) == .stop, "ssm idle timeout reconnects once, not forever")
check(ends("\nStarting session with SessionId: me-1\n$ exit\n\nExiting session with sessionId: me-1.\n", 0, .aws) == .stop, "ssm logout is final")
check(ends("\nStarting session with SessionId: me-1\n$ ", 1, .aws) == .retry(2) && ends("ExpiredTokenException", 254, .aws) == .stop, "ssm failure")
var treco = TerminalReconnect(); let noServer = "ssh: connect to host h port 22: Connection noServer\r\n"
func again(_ out: String, _ code: Int32 = 255, typed: Bool = false, lasted: Double = 1) -> TerminalReconnect.Decision { treco.next(.ssh, exitCode: code, output: out, typed: typed, lasted: lasted) }
_ = again(lostSSH, typed: true, lasted: 99)
check((0..<5).map { _ in again(noServer) } == [.retry(5), .retry(10), .retry(30), .retry(60), .retry(60)], "failed attempts back off")
check(again("ERROR: (gcloud.compute.ssh) There was a problem refreshing auth tokens: network unreachable", 1) == .retry(60), "gcloud without network is retried")
for _ in 0..<13 { _ = again(noServer) }
check(again(noServer) == .pause && again(noServer) == .pause, "pauses after many attempts")
treco.conditionsChanged(); check(again(noServer) == .retry(2), "network return starts over")
check(again(lostSSH) == .retry(5), "hang-up right after login keeps backing off")
check(again("Permission denied (publickey).") == .stop && again(noServer) == .stop, "rejected login stops for good")
_ = again(lostSSH, typed: true, lasted: 99); check(again("me@h's password: \r\nConnection closed by 10.0.0.1 port 22\r\n") == .stop, "unanswered password prompt stops")
_ = again(lostSSH, typed: true, lasted: 99); check(again("$ exit\r\nConnection to h closed.\r\n", 1) == .stop, "logout after a reconnect is final")
_ = again(lostSSH, typed: true, lasted: 99); check(again("", 1, typed: true) == .stop, "typing means it connected")
check(["bash -l", "exec zsh", "sudo -i", "sudo -u app bash", "sudo su - app", "tmux new -A -s x", "tmux attach || tmux", "/bin/sh"].allSatisfy(Host.opensShell), "commands that open a shell")
check(!["./deploy.sh", "bash deploy.sh", "bash -lc x", "sudo reboot", "su -c x", "bash; reboot", "bash || reboot", ""].contains(where: Host.opensShell), "commands that do work")
func rh(_ kind: HostKind, _ f: (inout Host) -> Void = { _ in }) -> Host { var h = Host(name: "x", kind: kind); h.address = "x"; f(&h); return h }
check(rh(.ssh).reconnects(byDefault: true) && !rh(.ssh).reconnects(byDefault: false) && !rh(.local).reconnects(byDefault: true) && !rh(.telnet).reconnects(byDefault: true), "which hosts reconnect")
check(!rh(.ssh) { $0.remoteCommand = "./deploy.sh" }.reconnects(byDefault: true) && rh(.ssh) { $0.remoteCommand = "./deploy.sh"; $0.autoReconnect = true }.reconnects(byDefault: false) && !rh(.aws) { $0.loginScript = "a.py" }.reconnects(byDefault: true), "nothing is repeated unasked")
check(rh(.command) { $0.command = "gcloud compute ssh vm --tunnel-through-iap" }.reconnects(byDefault: true) && !rh(.command) { $0.command = "ssh h ./deploy.sh" }.reconnects(byDefault: true) && !rh(.command) { $0.command = "ssh h; reboot" }.reconnects(byDefault: true) && !rh(.command) { $0.command = "make" }.reconnects(byDefault: true), "pasted commands")
func alive(_ h: Host, _ config: String = "") -> [String] { try! Launch.resolve(h, shell: "").keepingAlive(h, sshConfig: config).args }
check(alive(rh(.ssh)).starts(with: ["-o", "ServerAliveInterval=30"]) && alive(rh(.gcloud)).suffix(5).first == "--" && alive(rh(.gcloud) { $0.sshArgs = "-v" }).suffix(2) == ["ServerAliveCountMax=4", "-v"], "keepalive")
check(!alive(rh(.ssh), "serveraliveinterval 5").contains("-o") && alive(rh(.ssh) { $0.sshArgs = "-o ServerAliveInterval=0" }).filter { $0 == "-o" }.count == 1, "the user's own keepalive wins")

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

// Telnet
var tc = TelnetCodec(columns: 255, rows: 40)
check(tc.encode(Array("hi\n".utf8)) == Array("hi\r\n".utf8) && !tc.characterMode, "telnet line mode sends CR LF")
var tr = tc.receive([65, 255, 251, 1, 255, 251, 3, 66])
check(tr.output == [65, 66] && tr.reply == [255, 253, 1, 255, 253, 3] && tc.characterMode, "telnet accepts echo and SGA")
check(tc.receive([255, 251, 1]).reply.isEmpty, "telnet does not loop on repeated WILL")
check(tc.encode([13, 255]) == [13, 0, 255, 255], "telnet escapes CR and IAC")
check(tc.receive([255, 253, 31]).reply == [255, 251, 31, 255, 250, 31, 0, 255, 255, 0, 40, 255, 240], "telnet window size, 255 doubled")
check(tc.receive([255, 253, 24]).reply == [255, 251, 24], "telnet offers terminal type")
check(tc.receive([255, 250, 24]).reply.isEmpty && tc.receive([1, 255, 240]).reply == [255, 250, 24, 0] + Array("XTERM-256COLOR".utf8) + [255, 240], "telnet terminal type, split subnegotiation")
check(tc.receive([255, 253, 99, 255, 251, 98]).reply == [255, 252, 99, 255, 254, 98], "telnet refuses unknown options")
check(tc.receive([13, 0, 255, 255, 13, 10]).output == [13, 255, 13, 10], "telnet unescapes data")
check(tc.receive([255, 252, 1]).reply == [255, 254, 1] && !tc.characterMode, "telnet echo off")
check(tc.resize(columns: 255, rows: 40).isEmpty && !tc.resize(columns: 80, rows: 24).isEmpty, "telnet resize only on change")

// New host kinds
check(args { $0.kind = .telnet; $0.address = "sw1"; $0.user = "ignored" } == ["bolt-connect", "telnet", "sw1", "23"], "telnet launch")
check(args { $0.kind = .telnet; $0.address = "-x" } == nil, "telnet rejects option injection")
check(args { $0.kind = .serial; $0.address = "/dev/cu.usb"; $0.serial.baud = 115200 }?.prefix(4) == ["bolt-connect", "serial", "/dev/cu.usb", "--baud=115200"], "serial launch")
check(args { $0.kind = .serial } == nil, "serial needs a device")
var ss = SerialSettings(); ss.baud = 250000; ss.parity = .odd; ss.stopBits = 2; ss.dataBits = 7; ss.flow = .hardware; ss.enter = .crlf; ss.localEcho = true
check((try? SerialSettings(arguments: ss.arguments)) == ss && ss.summary == "250000 7O2", "serial settings round trip")
check((try? SerialSettings(arguments: ["--baud=0"])) == nil, "rejects bad baud rate")
check(args { $0.kind = .mainframe; $0.address = "mvs"; $0.port = "992"; $0.luName = "LU1"; $0.extraArgs = "-model 3279-4" } == ["c3270", "-model", "3279-4", "L:LU1@mvs:992"], "3270 launch")
check(args { $0.kind = .mainframe; $0.address = "::1"; $0.useTLS = false } == ["c3270", "[::1]"], "3270 IPv6 without TLS")

// Scripts
final class FakeTerminal: ScriptTerminal {
    var sent: [String] = []; var onSend: ((String) -> Void)?
    func scriptSend(_ text: String) { sent.append(text); onSend?(text) }
    func scriptBreak() { sent.append("<break>") }
    func scriptScreen() -> String { "SCREEN" }
    func scriptAsk(_ message: String, secret: Bool, initial: String) -> String? { secret ? "pw" : nil }
}
let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
func external(_ source: String, _ language: ScriptLanguage) -> ScriptRunner.Source {
    let file = dir.appendingPathComponent("s\(UUID().uuidString).\(language.rawValue)")
    try! source.write(to: file, atomically: true, encoding: .utf8)
    return .program(file: file, support: here.appendingPathComponent("Resources/scripting"), helper: here.appendingPathComponent("build/bolt-connect"),
                    environment: { ProcessInfo.processInfo.environment })
}
func script(_ source: String, _ language: ScriptLanguage = .javaScript, feed: [String] = [], reply: ((String) -> String?)? = nil, during: ((ScriptRunner) -> Void)? = nil) -> (ScriptRunner.Outcome?, [String], [String]) {
    let t = FakeTerminal(); var outcome: ScriptRunner.Outcome?, logs: [String] = []
    let r = ScriptRunner(source: language == .javaScript ? .javaScript(source) : external(source, language), info: ["name": "h1"], terminal: t, onLog: { logs += $0.components(separatedBy: "\n") }, onEnd: { outcome = $0 })
    t.onSend = { s in if let a = reply?(s) { r.receive(Array(a.utf8)) } }
    feed.forEach { r.receive(Array($0.utf8)) }
    r.start(); during?(r)
    let end = Date().addingTimeInterval(8)
    while outcome == nil && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    return (outcome, t.sent, logs)
}
var sr = script("waitFor('login:'); sendLine('admin'); waitFor(/pass\\w+:/i); sendLine(askPassword('x')); log(host.name)", feed: ["\u{1b}[1mlog", "in: "], reply: { $0 == "admin\r" ? "Password: " : nil })
check(sr.0 == .finished && sr.1 == ["admin\r", "pw\r"] && sr.2 == ["h1"], "script logs in")
sr = script("sendLine('show ver'); waitFor('show ver'); log(readUntil(/^#/m).trim()); log(ask('?') === null)", reply: { _ in "show ver\r\nIOS 15\r\n#" })
check(sr.0 == .finished && sr.2 == ["IOS 15", "true"], "script reads command output")
sr = script("log(expect(['b', /a(\\d)/], 1)); log(waitFor(/c(\\d)/)[1]); log(expect(['zzz'], 0.05))", feed: ["xx a1 b c7"])
check(sr.0 == .finished && sr.2 == ["1", "7", "-1"], "script expect picks the earliest match")
sr = script("var x = 1;\nwaitFor('never', 0.05);\nsendLine('danger')")
if case .failed(let m)? = sr.0 { check(m.contains("第 2 行") && m.contains("never") && sr.1.isEmpty, "script stops on timeout") } else { check(false, "script stops on timeout") }
sr = script("try { waitFor('never') } catch (e) {} sendLine('after stop')", during: { r in DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { r.stop() } })
check(sr.0 == .stopped && sr.1.isEmpty, "stopped script cannot send again")
sr = script("sleep(60)", during: { r in DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { r.sessionEnded() } })
check(sr.0 == .failed("第 1 行:Error: 連線已結束"), "script ends with its session")
sr = script("sendLine(ask('?')); sendLine('next')")
check(sr.0 == .failed("第 1 行:Error: 已取消,沒有送出任何文字") && sr.1.isEmpty, "cancelled prompt sends nothing")
sr = script("sendLine()")
check(sr.0 == .finished && sr.1 == ["\r"], "sendLine without text presses Return")
sr = script("foo(")
if case .failed? = sr.0 { check(true, "syntax error reported") } else { check(false, "syntax error reported") }
// The same scenarios in Python and shell
let devices: (String) -> String? = { $0 == "admin\r" ? "Password: " : $0 == "pw\r" ? "#" : $0 == "show ver\r" ? "show ver\r\nIOS 15 中文\r\n#" : nil }
sr = script("""
from bolt import *
import re
wait_for("login:"); send_line("admin")
wait_for(re.compile(r"pass(?P<x>\\w+):", re.I)); send_line(ask_password("x"))
wait_for("#"); send_line("show ver"); wait_for("show ver")
print(read_until(re.compile("^#", re.M)).strip())
print(host.name, screen(), ask("?"), expect(["zzz"], 0.05))
""", .python, feed: ["\u{1b}[1mlog", "in: "], reply: devices)
check(sr.0 == .finished && sr.1 == ["admin\r", "pw\r", "show ver\r"] && sr.2 == ["IOS 15 中文", "h1 SCREEN None -1"], "python script: \(sr)")
sr = script("""
bolt wait-for "login:"; bolt send-line admin
bolt wait-for -r '(?i)pass\\w+:' >/dev/null; bolt send-line "$(bolt ask-password x)"
bolt wait-for "#"; bolt send-line "show ver"; bolt wait-for "show ver"
echo "v=$(bolt wait-for -r 'IOS (\\S+)')"
bolt read-until "#"
echo "$BOLT_HOST_NAME $(bolt screen) $(bolt expect -t 0.05 zzz)"
""", .shell, feed: ["\u{1b}[1mlog", "in: "], reply: devices)
check(sr.0 == .finished && sr.1 == ["admin\r", "pw\r", "show ver\r"] && sr.2 == ["v=15", " 中文", "", "h1 SCREEN -1"], "shell script: \(sr)")
sr = script("bolt wait-for -t 0.05 never\nbolt send-line danger\nsleep 5", .shell)
check(sr.0 == .failed("等待逾時:never") && sr.1.isEmpty, "shell timeout ends the script without set -e")
sr = script("bolt send-line \"$(bolt ask '?')\"\nbolt send-line next", .shell)
check(sr.0 == .failed("已取消") && sr.1.isEmpty, "shell cancelled prompt sends nothing")
sr = script("bolt send-line -- -x; bolt send '-n  a'", .shell)
check(sr.1 == ["-- -x\r", "-n  a"], "shell send passes dashes through")
sr = script("from bolt import *\nsend_line(ask('?'))\nsend_line('next')", .python)
if case .failed(let m)? = sr.0 { check(m.contains("已取消") && sr.1.isEmpty, "python cancelled prompt sends nothing") } else { check(false, "python cancelled prompt sends nothing") }
sr = script("import sys\nprint('partial')\nraise ValueError('boom')", .python)
check(sr.0 == .failed("ValueError: boom") && sr.2.first == "partial" && sr.2.count > 2, "python traceback is kept: \(sr)")
sr = script("import sys\nfor i in range(200000): print(i)\nsys.exit(3)", .python)
check(sr.0 == .failed("結束代碼 3") && sr.2.count == 200_000 && sr.2.last == "199999", "large output arrives whole and in order")
var began = Date()
sr = script("while True: pass", .python, during: { r in DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { r.stop() } })
check(sr.0 == .stopped && Date().timeIntervalSince(began) < 3, "python busy loop can be stopped")
began = Date()
sr = script("trap '' TERM\nsleep 77 & while :; do :; done", .shell, during: { r in DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { r.stop() } })
check(sr.0 == .stopped && Date().timeIntervalSince(began) < 4, "script ignoring TERM is killed")
sr = script("#!/usr/bin/env python3\nprint(6*7)", .shell)
check(sr.0 == .finished && sr.2 == ["42"], "shebang wins over extension")
sr = script("#!/no/such\n", .shell)
check(sr.0 == .failed("找不到 /no/such,無法執行這個腳本"), "missing interpreter")
check(!FileManager.default.fileExists(atPath: here.path + "/Resources/scripting/__pycache__"), "python writes nothing next to the module")
check((try? sf.file("bolt.py")) == nil && ScriptFolder.normalized("登入") == "登入.js" && ScriptFolder.normalized("a.sh") == "a.sh", "script names")

// SFTP command lines
func sftpArgs(_ edit: (inout Host) -> Void) -> [String]? { var h = Host(name: "x", kind: .ssh); edit(&h); return (try? Launch.sftp(h)).map { [$0.program] + $0.args } }
let sf0 = ["-T", "-o", "RemoteCommand=none", "-o", "ClearAllForwardings=yes", "-o", "PermitLocalCommand=no", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3", "-s"]
check(sftpArgs { $0.address = "h"; $0.user = "u"; $0.port = "2222"; $0.remoteCommand = "tmux a" } == ["ssh"] + sf0 + ["-p", "2222", "--", "u@h", "sftp"], "sftp over ssh")
check(sftpArgs { $0.kind = .gcloud; $0.address = "vm"; $0.project = "p"; $0.zone = "z"; $0.route = .iap; $0.sshArgs = "-v" } == ["gcloud", "compute", "ssh", "vm", "--project=p", "--zone=z", "--tunnel-through-iap", "--"] + sf0 + ["-v", "sftp"], "sftp over gcloud IAP")
func pasted(_ c: String) -> [String]? { sftpArgs { $0.kind = .command; $0.command = c } }
check(pasted("gcloud compute ssh --zone \"a-b\" \"vm\" --tunnel-through-iap --project \"p\"") == ["gcloud", "compute", "ssh", "--zone", "a-b", "vm", "--tunnel-through-iap", "--project", "p", "--"] + sf0 + ["sftp"], "sftp for a pasted gcloud command")
check(pasted("gcloud beta compute ssh vm -- -A") == ["gcloud", "beta", "compute", "ssh", "vm", "--"] + sf0 + ["-A", "sftp"], "sftp for pasted gcloud beta")
check(pasted("ssh -p 22 h reboot") == ["ssh"] + sf0 + ["-p", "22", "h", "reboot", "sftp"], "a pasted remote command only becomes a subsystem name")
check(["gcloud compute ssh vm --command=reboot", "gcloud compute instances delete vm", "ssh h | tee x", "ssh $H", "kubectl exec x", "gcloud compute instances delete ssh", ""].allSatisfy { pasted($0) == nil }, "sftp refuses other commands")
check(sftpArgs { $0.kind = .telnet; $0.address = "h" } == nil, "no sftp over telnet")

// Files over AWS SSM: ssh through the session.
do {
    var h = Host(name: "vm", kind: .aws); h.address = "i-0123"; h.region = "r-1"; h.profile = "team 100%"
    check((try? Launch.sftp(h)) == nil && (try? Launch.commands(h)) == nil, "aws files need a user first")
    h.user = "ec2-user"; h.remoteCommand = "bash -l"
    let a = (try? Launch.sftp(h))?.args ?? [], proxy = a.first { $0.hasPrefix("ProxyCommand=") } ?? ""
    check(a.suffix(3) == ["--", "ec2-user@i-0123", "sftp"] && a.contains("-s") && a.contains("HostKeyAlias=i-0123") && a.contains(TemporaryKey.path), "aws files: \(a)")
    let line = proxy.dropFirst("ProxyCommand=".count).replacingOccurrences(of: "%%", with: "%"), words = (try? ShellWords.split(String(line))) ?? []
    check(words.count == 3 && words.prefix(2) == ["/bin/sh", "-c"] && !proxy.replacingOccurrences(of: "%%", with: "").contains("%"), "aws proxy: \(proxy)")
    let parts = (words.last ?? "").components(separatedBy: " </dev/null >/dev/null && exec ").map { (try? ShellWords.split($0)) ?? [] }
    check(parts == [["aws", "ec2-instance-connect", "send-ssh-public-key", "--instance-id", "i-0123", "--instance-os-user", "ec2-user", "--ssh-public-key", "file://" + TemporaryKey.path + ".pub", "--region", "r-1", "--profile", "team 100%"],
                    ["aws", "ssm", "start-session", "--target", "i-0123", "--region", "r-1", "--profile", "team 100%", "--document-name", "AWS-StartSSHSession", "--parameters", "portNumber=22"]], "aws proxy commands: \(parts)")
    h.identityFile = "~/k"
    let own = (try? Launch.sftp(h))?.args ?? []
    check(own.contains(NSHomeDirectory() + "/k") && !own.joined().contains("send-ssh-public-key") && !own.contains(TemporaryKey.path), "aws files with a key file")
    check((try? Launch.scp(h, upload: false, path: "/x"))?.args.last == "scp -r -f /x", "scp over aws")
    h.address = "mi-1"; check((try? Launch.sftp(h)) != nil, "managed nodes with a key file"); h.identityFile = ""; check((try? Launch.sftp(h)) == nil, "managed nodes take no temporary key")
    h.address = "i-1"; for u in ["-x", "a b", "a@b"] { h.user = u; check((try? Launch.sftp(h)) == nil, "aws user \(u)") }
    h.user = "u"; h.awsArgs = "--document-name D"; check((try? Launch.sftp(h)) == nil, "aws files with a document")
    let stale = NSTemporaryDirectory() + "/bolt-key-99999999", running = NSTemporaryDirectory() + "/bolt-key-1"
    for d in [stale, running] { try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true) }
    try TemporaryKey.prepare()
    check(!FileManager.default.fileExists(atPath: stale) && FileManager.default.fileExists(atPath: running), "keys of a crashed Bolt are removed")
    try FileManager.default.removeItem(atPath: running)
    let mode = try FileManager.default.attributesOfItem(atPath: (TemporaryKey.path as NSString).deletingLastPathComponent)[.posixPermissions] as? Int
    check(SSHKey(path: TemporaryKey.path)?.isExposed == false && mode == 0o700, "temporary key is private")
    TemporaryKey.remove(); check(!FileManager.default.fileExists(atPath: TemporaryKey.path), "temporary key is removed")
} catch { check(false, "aws files: \(error)") }
check(SFTPConnection.explain("Traceback (most recent call last):\n  File \"x.py\", line 1, in y\n    raise E(m)\nE: Error while connecting [4047: 'Failed to lookup instance'].\n", for: Host(name: "", kind: .ssh)).hasSuffix("\n\nE: Error while connecting [4047: 'Failed to lookup instance']."), "iap errors without the traceback")

func scpArgs(_ path: String, upload: Bool = true, _ edit: (inout Host) -> Void) -> [String]? { var h = Host(name: "x", kind: .ssh); edit(&h); return (try? Launch.scp(h, upload: upload, path: path)).map { [$0.program] + $0.args } }
let cf0 = Array(sf0.dropLast())
check(scpArgs("~/a b") { $0.address = "h"; $0.sshArgs = "-v -o X=y" } == ["ssh"] + cf0 + ["-v", "-o", "X=y", "--", "h", "scp -r -d -t './a b'"], "scp over ssh")
check(scpArgs("/x;reboot", upload: false) { $0.kind = .gcloud; $0.address = "vm"; $0.route = .iap } == ["gcloud", "compute", "ssh", "vm", "--tunnel-through-iap", "--"] + cf0 + ["scp -r -f '/x;reboot'"], "scp over gcloud quotes the path")
check(scpArgs("") { $0.kind = .command; $0.command = "ssh -p 22 -vA h" }?.last == "scp -r -d -t ." , "scp for a pasted ssh")
check(["ssh -p 22 h reboot", "ssh h -- reboot", "ssh h -v reboot", "gcloud compute ssh vm -- reboot", "gcloud compute ssh vm -- -v reboot"].allSatisfy { c in scpArgs("/x") { $0.kind = .command; $0.command = c } == nil }, "scp refuses commands that would run something else")

// SFTP against the system's own server, without a network
let box = dir.appendingPathComponent("sftp"), remoteDir = box.appendingPathComponent("remote 遠端"), localDir = box.appendingPathComponent("local")
try! FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)
try! FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
var ended: String?? = nil
func connectSFTP(_ program: String = "/usr/libexec/sftp-server", _ args: [String] = []) -> SFTPConnection {
    try! SFTPConnection(Launch(program: program, args: args), program: program, helper: here.appendingPathComponent("build/bolt-connect"),
                        environment: ProcessInfo.processInfo.environment, ask: { _ in nil }, onEnd: { ended = .some($0) })
}
func problem(_ work: () throws -> Void) -> String? { do { try work(); return nil } catch { return error is CancellationError ? "cancelled" : error.localizedDescription } }
func put(_ url: URL, _ text: String, _ mode: Int = 0o644) { try! text.write(to: url, atomically: false, encoding: .utf8); chmod(url.path, mode_t(mode)) }
func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
func mode(_ url: URL) -> Int { var s = stat(); return lstat(url.path, &s) == 0 ? Int(s.st_mode & 0o7777) : -1 }
func leftovers(_ url: URL) -> Int { FileManager.default.enumerator(atPath: url.path)!.filter { ($0 as! String).contains(".bolt-part") }.count }
let link = connectSFTP(), sftp = link.client
try! sftp.start()
let base = try! sftp.realpath(RemotePath(remoteDir.path))
var tp = TransferProgress()
func transfer() -> SFTPTransfer { tp = TransferProgress(); return SFTPTransfer(client: sftp, progress: tp) }

var noise = Data(count: 30_000_001); noise.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
let bigFile = localDir.appendingPathComponent("大檔 a.bin"); try! noise.write(to: bigFile); chmod(bigFile.path, 0o750)
began = Date()
check(problem { try transfer().upload([bigFile], to: base, replacing: []) } == nil && tp.snapshot.failures.isEmpty, "sftp upload")
let remoteBig = remoteDir.appendingPathComponent("大檔 a.bin")
check((try? Data(contentsOf: remoteBig)) == noise && mode(remoteBig) == 0o750 && tp.snapshot.bytes == 30_000_001 && tp.snapshot.files == 1, "sftp upload is exact and keeps the mode")
let listed = try! sftp.list(base)
check(listed.map(\.name) == ["大檔 a.bin"] && listed[0].attributes.size == 30_000_001, "sftp list")
var fetched: [URL] = []
check(problem { fetched = try transfer().download(listed, to: localDir) } == nil && fetched.map(\.lastPathComponent) == ["大檔 a 2.bin"] && (try? Data(contentsOf: fetched[0])) == noise, "sftp download never overwrites")
check(Date().timeIntervalSince(began) < 10, "sftp speed")

put(localDir.appendingPathComponent("conf"), "new"); put(remoteDir.appendingPathComponent("conf"), "old", 0o640)
_ = problem { try transfer().upload([localDir.appendingPathComponent("conf")], to: base, replacing: []) }
check(text(remoteDir.appendingPathComponent("conf")) == "old" && tp.snapshot.failures == ["conf:遠端已有同名檔案,沒有覆蓋"], "sftp does not overwrite unasked: \(tp.snapshot.failures)")
symlink("conf", remoteDir.appendingPathComponent("lnk").path)
put(localDir.appendingPathComponent("lnk"), "via link")
_ = problem { try transfer().upload([localDir.appendingPathComponent("lnk")], to: base, replacing: ["lnk"]) }
check(text(remoteDir.appendingPathComponent("conf")) == "via link" && mode(remoteDir.appendingPathComponent("conf")) == 0o640 && (try? FileManager.default.destinationOfSymbolicLink(atPath: remoteDir.path + "/lnk")) == "conf", "sftp replace keeps links and mode")
let ro = remoteDir.appendingPathComponent("ro"); try! FileManager.default.createDirectory(at: ro, withIntermediateDirectories: true)
put(ro.appendingPathComponent("conf"), "old and longer"); chmod(ro.path, 0o555)
_ = problem { try transfer().upload([localDir.appendingPathComponent("conf")], to: base.appending("ro"), replacing: ["conf"]) }
check(text(ro.appendingPathComponent("conf")) == "new" && tp.snapshot.failures.isEmpty, "sftp replaces in place in a read-only folder")
_ = problem { try transfer().upload([localDir.appendingPathComponent("lnk")], to: base.appending("ro"), replacing: []) }
check(tp.snapshot.failures == ["lnk:沒有權限"], "sftp permission error")
chmod(ro.path, 0o755)

let tree = localDir.appendingPathComponent("tree"); try! FileManager.default.createDirectory(at: tree.appendingPathComponent("子/空"), withIntermediateDirectories: true)
for i in 0..<300 { put(tree.appendingPathComponent("子/f\(i)"), String(repeating: "\(i)", count: i * 300)) }
put(tree.appendingPathComponent("run.sh"), "x", 0o755); put(tree.appendingPathComponent("zero"), "")
symlink("..", tree.appendingPathComponent("loop").path); symlink("run.sh", tree.appendingPathComponent("ok").path); mkfifo(tree.appendingPathComponent("pipe").path, 0o600)
_ = problem { try transfer().upload([tree], to: base, replacing: []) }
check(tp.snapshot.files == 303 && tp.snapshot.failures.sorted() == ["tree/loop:略過連到資料夾的捷徑", "tree/pipe:不是一般檔案,已略過"], "sftp folder upload: \(tp.snapshot.files) \(tp.snapshot.failures)")
let remoteTree = remoteDir.appendingPathComponent("tree")
symlink("..", remoteTree.appendingPathComponent("loop").path); symlink("gone", remoteTree.appendingPathComponent("dead").path); mkfifo(remoteTree.appendingPathComponent("pipe").path, 0o600)
let back = box.appendingPathComponent("back"); try! FileManager.default.createDirectory(at: back, withIntermediateDirectories: true)
_ = problem { fetched = try transfer().download(try sftp.list(base).filter { $0.name == "tree" }, to: back) }
check(tp.snapshot.files == 303 && tp.snapshot.failures.count == 3 && (0..<300).allSatisfy { text(back.appendingPathComponent("tree/子/f\($0)")) == String(repeating: "\($0)", count: $0 * 300) }
      && mode(back.appendingPathComponent("tree/run.sh")) == 0o755 && FileManager.default.fileExists(atPath: back.path + "/tree/子/空"), "sftp folder download: \(tp.snapshot.failures)")
put(tree.appendingPathComponent("run.sh"), "changed", 0o755)
_ = problem { try transfer().upload([tree], to: base, replacing: ["tree"]) }
check(text(remoteTree.appendingPathComponent("run.sh")) == "changed" && FileManager.default.fileExists(atPath: remoteTree.path + "/dead") == false && tp.snapshot.files == 303, "sftp folder merge")

func interrupted(_ action: @escaping () -> Void) -> Thread { let t = Thread { while tp.snapshot.bytes < 2_000_000 { usleep(200) }; action() }; return t }
let up = transfer(); interrupted { tp.cancel() }.start()
check(problem { try up.upload([bigFile], to: base, replacing: ["大檔 a.bin"]) } == "cancelled" && (try? Data(contentsOf: remoteBig)) == noise, "cancelled upload keeps the old file")
let down = transfer(); interrupted { tp.cancel() }.start()
check(problem { _ = try down.download(listed, to: back) } == "cancelled" && !FileManager.default.fileExists(atPath: back.path + "/大檔 a.bin"), "cancelled download does not show the file")
check(down.batch.isPartial && leftovers(back) == 1, "a cancelled download keeps its part")
up.batch.discard(sftp); down.batch.discard(); _ = try? sftp.stat(base)
check(leftovers(box) == 0, "no temporary files left")
check((try? sftp.list(base.appending("nope"))) == nil && problem { _ = try sftp.list(base.appending("nope")) } == "找不到檔案或資料夾", "sftp missing folder")
check(!RemoteEntry.isSafe(Array("../x".utf8)) && !RemoteEntry.isSafe(Array("..".utf8)) && RemoteEntry.isSafe(Array("..x".utf8)), "unsafe remote names are dropped")
check(RemotePath("/a/b").parent == RemotePath("/a") && RemotePath("/a").parent.isRoot && RemotePath("/").appending("x") == RemotePath("/x"), "remote paths")
let lost = transfer(); interrupted { link.close() }.start()
check(problem { _ = try lost.download(listed, to: back) } == "SFTP 連線已中斷" && lost.batch.isPartial, "lost connection fails the transfer")
let atDrop = lost.batch.remaining[0].part!.done
func untilEnded() { let end = Date().addingTimeInterval(5); while ended == nil && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
untilEnded(); check(ended == .some(nil), "closing is not an error"); ended = nil

// Resuming over new connections
let link2 = connectSFTP(), sftp2 = link2.client, link3 = connectSFTP(), sftp3 = link3.client
try! sftp2.start(); try! sftp3.start()
func next(_ t: SFTPTransfer, _ c: SFTPClient, from source: SFTPClient? = nil) -> SFTPTransfer { tp = TransferProgress(); return SFTPTransfer(client: c, source: source, progress: tp, batch: t.batch) }
check(problem { try next(lost, sftp2).resume() } == nil && (try? Data(contentsOf: back.appendingPathComponent("大檔 a.bin"))) == noise && leftovers(back) == 0 && atDrop > 0, "a download resumes: \(atDrop)")
check(lost.batch.remaining.isEmpty && lost.batch.created.map(\.lastPathComponent) == ["大檔 a.bin"], "a resumed download is complete")
try! FileManager.default.removeItem(at: back.appendingPathComponent("大檔 a.bin"))
let gone = next(SFTPTransfer(client: sftp2, progress: tp), sftp2); interrupted { tp.cancel() }.start()
_ = problem { _ = try gone.download(listed, to: back) }
utimes(remoteBig.path, [timeval(tv_sec: 1_000_000, tv_usec: 0), timeval(tv_sec: 1_000_000, tv_usec: 0)])
check(problem { try next(gone, sftp2).resume() } == nil && (try? Data(contentsOf: back.appendingPathComponent("大檔 a.bin"))) == noise && tp.snapshot.bytes == 30_000_001 && leftovers(back) == 0, "a changed file is fetched from the start")
let up2 = next(SFTPTransfer(client: sftp2, progress: tp), sftp2); let up2dir = base.appending("up2"); try! sftp2.mkdir(up2dir); interrupted { tp.cancel() }.start()
check(problem { try up2.upload([bigFile], to: up2dir, replacing: []) } == "cancelled" && up2.batch.isPartial, "an upload can be interrupted")
let sentBefore = up2.batch.remaining[0].part!.done
check(problem { try next(up2, sftp3).resume() } == nil && (try? Data(contentsOf: remoteDir.appendingPathComponent("up2/大檔 a.bin"))) == noise && leftovers(remoteDir) == 0 && sentBefore > 0, "an upload resumes: \(sentBefore)")

// From server to server
let otherDir = box.appendingPathComponent("other"); try! FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
let other = try! sftp3.realpath(RemotePath(otherDir.path))
func copying() -> SFTPTransfer { tp = TransferProgress(); return SFTPTransfer(client: sftp3, source: sftp2, progress: tp) }
func named(_ n: String...) -> [RemoteEntry] { try! sftp2.list(base).filter { n.contains($0.name) } }
check(problem { try copying().copy(named("tree"), to: other, replacing: []) } == nil && tp.snapshot.files == 303 && tp.snapshot.failures.count == 3
      && text(otherDir.appendingPathComponent("tree/子/f299")) == String(repeating: "299", count: 299 * 300) && mode(otherDir.appendingPathComponent("tree/run.sh")) == 0o755, "server to server folder: \(tp.snapshot.failures)")
put(otherDir.appendingPathComponent("conf"), "theirs")
_ = problem { try copying().copy(named("conf"), to: other, replacing: []) }
check(text(otherDir.appendingPathComponent("conf")) == "theirs" && tp.snapshot.failures.count == 1, "server to server does not overwrite unasked")
let cp = copying(); interrupted { tp.cancel() }.start()
check(problem { try cp.copy(named("大檔 a.bin"), to: other, replacing: []) } == "cancelled" && cp.batch.isPartial, "server to server can be interrupted")
check(problem { try next(cp, sftp3, from: sftp2).resume() } == nil && (try? Data(contentsOf: otherDir.appendingPathComponent("大檔 a.bin"))) == noise && leftovers(box) == 0, "server to server resumes")
tp = TransferProgress()
_ = problem { try SFTPTransfer(client: sftp2, source: sftp2, progress: tp).copy(named("tree", "conf"), to: base.appending("tree").appending("子"), replacing: []) }
check(tp.snapshot.failures == ["tree:不能把資料夾複製到它自己裡面"] && text(remoteDir.appendingPathComponent("tree/子/conf")) != nil, "a folder is not copied into itself: \(tp.snapshot.failures)")

// Editing, permissions, deleting
_ = problem { try transfer2().replace(base.appending("conf"), with: localDir.appendingPathComponent("conf")) }
func transfer2() -> SFTPTransfer { tp = TransferProgress(); return SFTPTransfer(client: sftp2, progress: tp) }
check(text(remoteDir.appendingPathComponent("conf")) == "new" && mode(remoteDir.appendingPathComponent("conf")) == 0o640, "an edited file is written back with its mode")
try! sftp2.chmod(base.appending("conf"), 0o600); check(mode(remoteDir.appendingPathComponent("conf")) == 0o600, "chmod")
symlink(otherDir.path, remoteDir.appendingPathComponent("tree/outside").path)
let keep = remoteDir.appendingPathComponent("tree/keep"); try! FileManager.default.createDirectory(at: keep, withIntermediateDirectories: true); put(keep.appendingPathComponent("x"), "x"); chmod(keep.path, 0o555)
_ = problem { try transfer2().delete(named("tree")) }
check(tp.snapshot.failures == ["tree/keep/x:沒有權限"] && text(keep.appendingPathComponent("x")) == "x" && (try? FileManager.default.contentsOfDirectory(atPath: remoteDir.path + "/tree")) == ["keep"], "delete goes on after a failure: \(tp.snapshot.failures)")
chmod(keep.path, 0o755); symlink(otherDir.path, remoteDir.appendingPathComponent("linkdir").path)
_ = problem { try transfer2().delete(named("tree", "linkdir")) }
check(tp.snapshot.failures.isEmpty && !FileManager.default.fileExists(atPath: remoteTree.path) && FileManager.default.fileExists(atPath: otherDir.path + "/tree/子/f1"), "delete never follows links: \(tp.snapshot.failures)")
link2.close(); link3.close(); untilEnded(); RunLoop.main.run(until: Date().addingTimeInterval(0.3)); ended = nil

// SCP against the system's own scp
func scp(_ args: [String], _ work: (SCPTransfer) throws -> Void) -> String? {
    let c = connectSFTP("/usr/bin/scp", args); tp = TransferProgress()
    defer { close(c.output); close(c.input); c.close(); untilEnded(); ended = nil }
    return problem { try work(SCPTransfer(input: c.input, output: c.output, progress: tp)) }
}
let scpDir = box.appendingPathComponent("scp"), scpBack = box.appendingPathComponent("scpback")
[scpDir, scpBack].forEach { try! FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
check(scp(["-r", "-d", "-t", scpDir.path]) { try $0.upload([tree, bigFile]) } == nil && tp.snapshot.files == 304 && tp.snapshot.failures.count == 2 && (try? Data(contentsOf: scpDir.appendingPathComponent("大檔 a.bin"))) == noise
      && mode(scpDir.appendingPathComponent("tree/run.sh")) == 0o755, "scp upload: \(tp.snapshot.files) \(tp.snapshot.failures)")
for _ in 0..<2 { check(scp(["-r", "-f", scpDir.appendingPathComponent("tree").path]) { fetched = try $0.download(to: scpBack) } == nil && tp.snapshot.files == 303, "scp download: \(tp.snapshot)") }
check(fetched.map(\.lastPathComponent) == ["tree 2"] && text(fetched[0].appendingPathComponent("子/f299")) == String(repeating: "299", count: 299 * 300) && leftovers(scpBack) == 0, "scp download is exact and never overwrites")
check(scp(["-r", "-d", "-t", box.path + "/nope"]) { try $0.upload([bigFile]) }?.contains("nope") == true, "scp to a missing folder fails")
_ = scp(["-r", "-f", box.path + "/nope"]) { fetched = try $0.download(to: scpBack) }
check(fetched.isEmpty && tp.snapshot.failures.first?.contains("nope") == true, "scp of a missing file: \(tp.snapshot.failures)")
let liar = connectSFTP("/bin/sh", ["-c", "printf 'C0644 1 ../evil\\nx\\0'; sleep 1"]); tp = TransferProgress()
check(problem { _ = try SCPTransfer(input: liar.input, output: liar.output, progress: tp).download(to: scpBack) } != nil && !FileManager.default.fileExists(atPath: box.path + "/evil"), "scp refuses names that lead elsewhere")
close(liar.output); close(liar.input); liar.close(); untilEnded(); ended = nil
let chatty = connectSFTP("/bin/sh", ["-c", "echo Welcome to this server; sleep 1"])
check(problem { try chatty.client.start() }?.contains("啟動檔") == true, "text from a login script is explained"); chatty.close(); untilEnded(); ended = nil
let refused = connectSFTP("/bin/sh", ["-c", "echo 'u@h: Permission denied (publickey).' >&2; echo 'ERROR: (gcloud.compute.ssh) [/usr/bin/ssh] exited with return code [255].' >&2; exit 255"])
check(problem { try refused.client.start() } != nil, "failed login"); untilEnded()
check(ended == .some("u@h: Permission denied (publickey)."), "failed login shows ssh's own message: \(String(describing: ended))")


// Colors and workspaces
for t in TerminalTheme.all { for c in HostColor.allCases {
    let bg = c.tint(t.background)
    check(bg != t.background && TerminalTheme.contrast(bg, t.foreground) >= 3.9, "\(t.id) on \(c.rawValue) stays readable: \(TerminalTheme.contrast(bg, t.foreground))")
} }
var colored = GroupTree([VaultGroup(path: "prod", color: .red), VaultGroup(path: "prod/db/x"), VaultGroup(path: "prod/web", color: .blue)])
check(colored.color(of: "prod/db/x") == .red && colored.color(of: "prod/web") == .blue && colored.color(of: "") == nil && colored.color(of: "test") == nil, "groups pass on their color")
try! colored.move("prod", to: "live"); check(colored.color(of: "live/db") == .red, "a moved group keeps its color")
check((try? JSONDecoder().decode(VaultGroup.self, from: Data(#"{"path":"a","color":"mauve"}"#.utf8)))?.color == nil && (try? JSONDecoder().decode(AliasTags.self, from: Data(#"{"alias":"a","tags":["t"]}"#.utf8)))?.tags == ["t"], "unknown colors and older files load")
var wh = Host(name: "h", kind: .gcloud); wh.address = "vm"; wh.color = .teal
let ws = Workspace(name: "w", tabs: [.split(vertical: true, ratio: 0.3, first: .host(wh), second: .split(vertical: false, ratio: 0.5, first: .host(wh), second: .host(Host(name: "", kind: .local)))), .host(wh)], selected: 1)
check((try? JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(ws))) == ws && ws.hosts.count == 4, "a workspace is stored whole")
check(Workspace.ratio(.nan) == 0.5 && Workspace.ratio(7) == 0.9, "split ratios are limited")

// Groups
var folders = GroupTree([VaultGroup(path: " kafka / qa ", members: ["a", "b"]), VaultGroup(path: "web", members: ["a", "c"])])
check(folders.paths == ["kafka", "kafka/qa", "web"] && folders.children(of: "") == ["kafka", "web"] && folders.children(of: "kafka") == ["kafka/qa"], "nested groups include their ancestors")
check(folders.group(of: "a") == "kafka/qa" && folders.group(of: "c") == "web" && folders.group(of: "zz") == "", "a member is in one group")
check((try? folders.create("qa", in: "kafka")) == nil && (try? folders.create("x/y", in: "")) == nil && (try? folders.create("  ", in: "")) == nil && (try? folders.create(" prod ", in: "kafka")) == "kafka/prod", "group names are checked")
check((try? folders.move("kafka", to: "kafka/qa/kafka")) == nil && (try? folders.move("kafka", to: "web")) == nil && folders.has("kafka/prod"), "impossible moves change nothing")
try! folders.move("kafka", to: "web/mq")
check(folders.paths == ["web", "web/mq", "web/mq/prod", "web/mq/qa"] && folders.group(of: "b") == "web/mq/qa", "moving a group takes everything along")
folders.assign("a", to: "web/mq/prod")
folders.dissolve("web/mq")
check(folders.paths == ["web", "web/prod", "web/qa"] && folders.group(of: "a") == "web/prod" && folders.group(of: "b") == "web/qa", "dissolving moves contents up")
folders.dissolve("web"); folders.dissolve("qa")
check(folders.paths == ["prod"] && folders.group(of: "b") == "" && folders.group(of: "c") == "" && folders.group(of: "a") == "prod", "dissolving a top-level group")
var clash = GroupTree([VaultGroup(path: "x/x", members: ["m"]), VaultGroup(path: "x", members: ["n"])]); clash.dissolve("x")
check(clash.paths == ["x"] && clash.group(of: "m") == "x" && clash.group(of: "n") == "", "a child named like its parent survives")
check(GroupTree.remap("kafkax/a", from: "kafka", to: "z") == "kafkax/a" && GroupTree.remap("kafka/a", from: "kafka", to: "") == "a" && GroupTree.trail("a/b/c") == ["a", "a/b", "a/b/c"], "paths match whole names")
let oldSnippet = try! JSONDecoder().decode(Snippet.self, from: Data(#"{"id":"6F1C1C1E-0000-4000-8000-000000000001","name":"n","command":"c"}"#.utf8))
check(oldSnippet.name == "n" && oldSnippet.group.isEmpty, "snippets from before groups load")

// Secrets
check(SecretPrompt("ops@10.0.0.1's password: ") == .password(login: "ops@10.0.0.1") && SecretPrompt("(ops@db) Password: ") == .password(login: "ops@db") && SecretPrompt("(ops@db) Password for ops@db: ") == .other, "password prompts")
check(SecretPrompt("(ops@db) Verification code: ") == .other && SecretPrompt("(ops@db) One-time password: ") == .other && SecretPrompt("(ops@db) New password: ") == .other && SecretPrompt("The authenticity of host 'x' can't be established.\nAre you sure (yes/no/[fingerprint])? ") == .other, "codes and confirmations are not password prompts")
check(SecretPrompt("Enter passphrase for key '/a b/id': ") == .passphrase(key: "/a b/id") && SecretPrompt("Enter passphrase for /a/id: ") == .passphrase(key: "/a/id"), "passphrase prompts")
let broker = SecretBroker(logins: { ["ops@db"] }, password: { "pw" }, passphrase: { $0 == "/k" ? "pp" : nil })
check(broker.answer("ops@jump's password: ") == nil && broker.answer("(ops@db) Verification code: ") == nil, "another machine never gets the password")
check(broker.answer("ops@DB's password: ") == "pw" && broker.answer("ops@db's password: ") == nil, "the password is tried once")
check(broker.answer("Enter passphrase for key '/x': ") == nil && broker.answer("Enter passphrase for key '/k': ") == "pp" && broker.answer("Enter passphrase for key '/k': ") == nil, "passphrases belong to their key")
check(SecretBroker.destinations("/usr/bin/ssh", ["-F", "none", "-p", "2", "--", "Me@EXAMPLE.test"], [:]) == ["me@example.test"], "ssh reports its destination")
var shared = Identity(); shared.user = "ops"; shared.keyFile = "/k"; Identity.all = [shared.id: shared]
check(args { $0.kind = .ssh; $0.address = "h"; $0.identity = shared.id } == ["ssh", "-i", "/k", "--", "ops@h"] && args { $0.kind = .ssh; $0.address = "h"; $0.identity = shared.id; $0.user = "me" } == ["ssh", "-i", "/k", "--", "me@h"], "identity fills empty fields")
check(args { $0.kind = .ssh; $0.address = "h"; $0.identity = UUID() } == nil, "a deleted identity is an error")
shared.keyFile = ""; shared.hasPassword = true; Identity.all = [shared.id: shared]
check(args { $0.kind = .ssh; $0.address = "h"; $0.identity = shared.id }?.contains("PreferredAuthentications=password,keyboard-interactive,publickey") == true, "password identities try the password first")
Identity.all = [:]

// Keys and known hosts
let helperURL = URL(fileURLWithPath: "build/bolt-connect").absoluteURL, keyDir = localDir.appendingPathComponent("keys").path
try! SSHKey.generate(.ed25519, at: keyDir + "/plain", comment: "c 1", passphrase: "", helper: helperURL)
try! SSHKey.generate(.ed25519, at: keyDir + "/locked", comment: "", passphrase: "p w'$x", helper: helperURL)
let keys = SSHKey.all(in: keyDir)
check(keys.map(\.name) == ["locked", "plain"] && keys.map(\.isEncrypted) == [true, false] && keys.allSatisfy { $0.type == "ED25519" && !$0.isExposed } && keys[1].comment == "c 1", "generated keys: \(keys)")
let keyInfo = String(decoding: try! CommandLineTool.output("/usr/bin/ssh-keygen", ["-lf", keyDir + "/locked.pub"], [:]), as: UTF8.self)
check(keyInfo.contains(keys[0].fingerprint) && keys[0].fingerprint.count == 50, "fingerprint matches ssh-keygen")
check((try? SSHKey.publicKey(keyDir + "/locked", passphrase: "nope", helper: helperURL)) == nil && (try? SSHKey.publicKey(keyDir + "/locked", passphrase: "p w'$x", helper: helperURL))?.hasPrefix("ssh-ed25519 ") == true, "passphrases are verified")
check((try? SSHKey.generate(.ed25519, at: keyDir + "/plain", comment: "", passphrase: "", helper: helperURL)) == nil, "existing keys are never overwritten")
let pub = try! String(contentsOfFile: keyDir + "/plain.pub", encoding: .utf8).split(separator: " ")[1], pub2 = try! String(contentsOfFile: keyDir + "/locked.pub", encoding: .utf8).split(separator: " ")[1]
let kh = keyDir + "/known_hosts", khText = "# mine\nweb,10.0.0.1 ssh-ed25519 \(pub)\nweb,10.0.0.1 ssh-ed25519 \(pub2) note\n\n[db]:2222 ssh-ed25519 \(pub)\nbroken line\n@revoked web ssh-ed25519 \(pub)\n"
try! khText.write(toFile: kh, atomically: true, encoding: .utf8); chmod(kh, 0o640)
_ = try! CommandLineTool.output("/bin/sh", ["-c", "grep -v broken '\(kh)' > '\(kh).h' && ssh-keygen -q -H -f '\(kh).h'"], ["PATH": "/usr/bin:/bin"])
let known = KnownHost.load([kh])
check(known.map(\.hosts) == ["web,10.0.0.1", "[db]:2222", "web"] && known[0].keys.count == 2 && known[2].marker == "@revoked", "known hosts are grouped")
let hashed = KnownHost.load([kh + ".h"]).filter(\.isHashed)
check(!hashed.isEmpty && hashed.contains { $0.matches("10.0.0.1") } && !hashed.contains { $0.matches("10.0.0") }, "hashed names match complete hosts only")
let late = "later ssh-ed25519 \(pub)\n"
try! (khText + late).write(toFile: kh, atomically: false, encoding: .utf8)
try! KnownHost.remove([known[0]])
let after = try! String(contentsOfFile: kh, encoding: .utf8)
check(after == "# mine\n\n[db]:2222 ssh-ed25519 \(pub)\nbroken line\n@revoked web ssh-ed25519 \(pub)\n" + late, "only the chosen lines are removed")
check((try! String(contentsOfFile: kh + ".bolt-backup", encoding: .utf8)) == khText + late && (try! FileManager.default.attributesOfItem(atPath: kh)[.posixPermissions] as! Int) == 0o640, "a backup is kept and permissions stay")
check(Tags.parse(" prod, 測試、Prod,,db ") == ["prod", "測試", "db"] && Tags.set("PROD", false, in: ["prod", "db"]) == ["db"], "tags")

// Updates
check(AppRelease.isNewer("0.10.0", than: "0.9.9") && AppRelease.isNewer("1.0.1", than: "1.0") && !AppRelease.isNewer("1.0", than: "1.0.0") && !AppRelease.isNewer("0.3.0", than: "0.3.1"), "version order")
let updates = dir.appendingPathComponent("updates"), installed = updates.appendingPathComponent("My Apps/Bolt.app")
func makeApp(_ at: URL, _ version: String, id: String = "test.bolt", system: String = "14.0") {
    let c = at.appendingPathComponent("Contents")
    try! FileManager.default.createDirectory(at: c.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
    try! FileManager.default.copyItem(at: URL(fileURLWithPath: "build/bolt-connect"), to: c.appendingPathComponent("MacOS/Bolt"))
    try! (["CFBundleIdentifier": id, "CFBundleExecutable": "Bolt", "CFBundleShortVersionString": version, "LSMinimumSystemVersion": system] as NSDictionary).write(to: c.appendingPathComponent("Info.plist"))
    _ = try! CommandLineTool.output("/usr/bin/codesign", ["-f", "-s", "-", at.path], [:])
}
func versionOf(_ app: URL) -> String? { NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String }
func leftoverUpdates() -> [String] { (try! FileManager.default.contentsOfDirectory(atPath: installed.deletingLastPathComponent().path)).filter { $0 != "Bolt.app" } }
var packed = 0
func release(_ version: String, claims: String? = nil, id: String = "test.bolt", system: String = "14.0", damage: Bool = false) -> (URL, AppRelease) {
    packed += 1
    let app = updates.appendingPathComponent("\(packed)/Bolt.app"), zip = updates.appendingPathComponent("\(packed).zip")
    makeApp(app, version, id: id, system: system)
    if damage { try! Data("x".utf8).write(to: app.appendingPathComponent("Contents/MacOS/extra")) }
    _ = try! CommandLineTool.output("/usr/bin/ditto", ["-c", "-k", "--keepParent", app.path, zip.path], [:])
    let sum = String(decoding: try! CommandLineTool.output("/usr/bin/shasum", ["-a", "256", zip.path], [:]), as: UTF8.self).prefix(64)
    let v = claims ?? version
    let json = #"{"tag_name":"v\#(v)","assets":[{"name":"Bolt-\#(v)-arm64.zip","digest":"sha256:\#(sum)","browser_download_url":"https://evil.example/x.zip"}]}"#
    return (zip, AppRelease(Data(json.utf8))!)
}
makeApp(installed, "1.0")
let (goodZip, goodRelease) = release("1.1")
check(goodRelease.download?.absoluteString == "https://github.com/alandevc8763/Bolt/releases/download/v1.1/Bolt-1.1-arm64.zip", "download address is never taken from the reply")
check(AppRelease(Data(#"{"tag_name":"v1.1/../x"}"#.utf8)) == nil && AppRelease(Data(#"{"tag_name":"v2","assets":[{"name":"Bolt-2-arm64.zip"}]}"#.utf8))?.download == nil, "strange tags are refused, unverifiable downloads are manual")
for (what, bad) in [("wrong checksum", (release("1.1", id: "tampered").0, goodRelease)), ("other version inside", release("0.9", claims: "1.1")), ("other app inside", release("1.1", id: "other")), ("damaged signature", release("1.1", damage: true)), ("newer macOS needed", release("1.1", system: "99.0"))] {
    let refused = (try? StagedUpdate(zip: bad.0, release: bad.1, app: installed)) == nil
    check(refused && versionOf(installed) == "1.0" && leftoverUpdates().isEmpty, "update refused: \(what)")
}
var update = try! StagedUpdate(zip: goodZip, release: goodRelease, app: installed)
check(versionOf(installed) == "1.0", "staging changes nothing"); update.discard()
check(leftoverUpdates().isEmpty, "discarding leaves nothing")
func waitForUpdate() { let end = Date() + 5; while !leftoverUpdates().isEmpty && Date() < end { usleep(50_000) } }
update = try! StagedUpdate(zip: goodZip, release: goodRelease, app: installed)
let running = Process(); running.executableURL = URL(fileURLWithPath: "/bin/sleep"); running.arguments = ["1"]; try! running.run()
try! update.install(); try! update.relaunch(after: running.processIdentifier, opener: "/usr/bin/true")
check(versionOf(installed) == "1.1" && !leftoverUpdates().isEmpty, "installed, waiting for the old process")
running.waitUntilExit(); waitForUpdate()
check(versionOf(installed) == "1.1" && leftoverUpdates().isEmpty, "old version removed after relaunch")
let (nextZip, nextRelease) = release("1.2")
update = try! StagedUpdate(zip: nextZip, release: nextRelease, app: installed)
try! update.install(); try! update.relaunch(after: running.processIdentifier, opener: "/usr/bin/false"); waitForUpdate()
check(versionOf(installed) == "1.1" && leftoverUpdates().isEmpty, "old version returns when the new one cannot be opened")
chmod(installed.deletingLastPathComponent().path, 0o500)
check((try? StagedUpdate(zip: nextZip, release: nextRelease, app: installed)) == nil && versionOf(installed) == "1.1", "read-only folder")
chmod(installed.deletingLastPathComponent().path, 0o700)

// Languages
check(Language("zh-Hant-TW") == .chinese && Language("en-GB") == .english && Language("fr") == .english && Language("") == .english, "language fallback")
Language.current = .english
check(L("a", "b") == "a" && plural(1, "host") == "1 host" && plural(2, "host") == "2 hosts", "english text")
check(AWS.hint(for: "ExpiredTokenException")?.contains("expired") == true && HostKind.mainframe.label == "Mainframe (TN3270)", "english labels")
Language.current = .chinese

// AWS SSM
let userCommand = "aws ssm start-session --target i-0123456789abcdef0 --region ap-northeast-1 --profile team-mfa"
let ssm = AWS.host(fromCommand: userCommand)!
check(ssm.kind == .aws && ssm.address == "i-0123456789abcdef0" && ssm.region == "ap-northeast-1" && ssm.profile == "team-mfa" && ssm.awsArgs.isEmpty, "pasted ssm command becomes a host")
check((try? Launch.resolve(ssm, shell: "/bin/zsh"))?.preview == userCommand, "ssm launch equals the pasted command")
let ssm2 = AWS.host(fromCommand: "/usr/local/bin/aws --profile=p ssm start-session --document-name D --parameters '{\"a\":[\"b c\"]}' --target=mi-1 --debug")
check(ssm2?.profile == "p" && ssm2?.address == "mi-1" && ssm2.flatMap { try? AWS.arguments(for: $0, forward: nil) } == ["ssm", "start-session", "--target", "mi-1", "--profile", "p", "--document-name", "D", "--parameters", "{\"a\":[\"b c\"]}", "--debug"], "pasted ssm options survive: \(String(describing: ssm2?.awsArgs))")
check(["aws s3 ls", "aws ssm start-session", "aws ssm start-session --target", "aws ssm start-session --target i-1 | tee x", "aws ssm terminate-session --target i-1", "AWS_PROFILE=x aws ssm start-session --target i-1", "ssh h"].allSatisfy { AWS.host(fromCommand: $0) == nil }, "other aws commands stay commands")
check(args { $0.kind = .aws; $0.address = "i-1"; $0.remoteCommand = "bash -l \"x\"" } == ["aws", "ssm", "start-session", "--target", "i-1", "--document-name", "AWS-StartInteractiveCommand", "--parameters", #"{"command":["bash -l \"x\""]}"#], "ssm command")
check(args { $0.kind = .aws } == nil && args { $0.kind = .aws; $0.address = "--x" } == nil && args { $0.kind = .aws; $0.address = "i-1"; $0.region = "-r" } == nil && args { $0.kind = .aws; $0.address = "i-1"; $0.profile = "--p" } == nil, "ssm rejects option injection")
func ssmForward(_ edit: (inout Forward) -> Void) -> [String]? {
    var f = Forward(); f.listenPort = "15432"; f.targetPort = "5432"; edit(&f)
    return (try? Launch.resolve(ssm, shell: "", forward: f)).map { Array($0.args.suffix(4)) }
}
check(ssmForward { _ in } == ["--document-name", "AWS-StartPortForwardingSession", "--parameters", #"{"localPortNumber":["15432"],"portNumber":["5432"]}"#], "ssm forward")
check(ssmForward { $0.targetHost = "db.internal" } == ["--document-name", "AWS-StartPortForwardingSessionToRemoteHost", "--parameters", #"{"host":["db.internal"],"localPortNumber":["15432"],"portNumber":["5432"]}"#], "ssm forward to another host")
check(ssmForward { $0.kind = .dynamic } == nil && ssmForward { $0.kind = .remote } == nil && ssmForward { $0.bindAddress = "0.0.0.0" } == nil && ssmForward { $0.targetPort = "x" } == nil, "ssm forward limits")
let found = try! AWS.parse(Data(#"{"InstanceInformationList":[{"InstanceId":"i-2","PingStatus":"ConnectionLost","ComputerName":"ip-10"},{"InstanceId":"i-1","PingStatus":"Online","PlatformName":"Amazon Linux"},{"InstanceId":"i-3","PingStatus":"Online"}]}"#.utf8), names: Data(#"[{"id":"i-1","name":"broker"},{"id":"i-3","name":null}]"#.utf8))
check(found.map(\.name) == ["broker", "i-3", "ip-10"] && found.map(\.isOnline) == [true, true, false], "ssm instances")
check((try? AWS.parse(Data(#"{"InstanceInformationList":[]}"#.utf8), names: nil)) == [], "no ssm instances, no names")
check(AWS.hint(for: "An error occurred (ExpiredTokenException) when calling the StartSession operation: The security token included in the request is expired")?.contains("過期") == true && AWS.hint(for: "Exiting session") == nil, "ssm error hints")
var idle = ReconnectPolicy(); idle.connected()
check(idle.nextDelay(exitCode: 0, output: "timed out due to inactivity") == nil && idle.nextDelay(exitCode: 0, output: "timed out due to inactivity", cleanExitIsDrop: true) == 2 && idle.nextDelay(exitCode: 254, output: "ExpiredTokenException", cleanExitIsDrop: true) == nil, "ssm idle timeout reconnects, expired login does not")

// Highlighting
func marks(_ s: String, _ rules: [HighlightRule] = HighlightRule.defaults) -> [String] {
    Highlighter(rules).spans(in: s).sorted { $0.range.location < $1.range.location }.map { "\((s as NSString).substring(with: $0.range)):\($0.color.label)" }
}
check(marks("ERROR: login failed from 10.0.0.1:22, retry ok") == ["ERROR:紅", "failed:紅", "10.0.0.1:22:青", "ok:綠"], "default highlights")
check(marks("terrors mirrorerror_x okay token books").isEmpty, "whole words only")
check(marks("連線逾時,發生錯誤error了 Timed Out") == ["逾時:黃", "錯誤:紅", "error:紅", "Timed Out:黃"], "highlights next to Chinese")
check(marks("a👍 fail") == ["fail:紅"], "offsets after emoji")
check(marks("a.b axb C++", [HighlightRule(pattern: "a.b, c++")]) == ["a.b:黃", "C++:黃"], "words are literal")
check(marks("abcd", [HighlightRule(pattern: "bc", isRegex: true, color: .red), HighlightRule(pattern: "abcd", isRegex: true), HighlightRule(pattern: "d", isRegex: true)]) == ["bc:紅", "d:黃"], "earlier rules win")
check(marks("x", [HighlightRule(pattern: "("), HighlightRule(pattern: "(", isRegex: true), HighlightRule(pattern: " , "), HighlightRule(pattern: "x*?", isRegex: true), HighlightRule(pattern: "x", isEnabled: false)]).isEmpty, "bad, empty and disabled rules are ignored")
let evil = HighlightRule(pattern: "(a+)+$", isRegex: true), slowOne = Highlighter([evil, HighlightRule(pattern: "b")])
began = Date()
_ = slowOne.spans(in: String(repeating: "a", count: 60) + "! b")
check(Date().timeIntervalSince(began) < 1 && slowOne.tooSlow == [evil.id] && slowOne.spans(in: "aa b").map(\.color) == [.yellow], "a runaway expression is stopped")
let fast = Highlighter(HighlightRule.defaults); began = Date()
for i in 0..<5000 { _ = fast.spans(in: "2026-12-23T09:58:\(i) INFO broker 10.0.0.\(i % 250) handled request \(i) with some ordinary words in the log line error") }
let perRow = Date().timeIntervalSince(began) / 5000 * 1e6
print("highlight: \(Int(perRow)) µs per new row"); check(perRow < 400, "highlighting is fast")
check((try? JSONDecoder().decode([HighlightRule].self, from: JSONEncoder().encode(HighlightRule.defaults))) == HighlightRule.defaults, "rules round trip")
for t in TerminalTheme.all {
    let low = HighlightRule.Color.allCases.filter { TerminalTheme.contrast(t.highlight($0), t.background) < 2.7 }
    check(t.ansi.count == 16 && TerminalTheme.contrast(t.foreground, t.background) >= 4.5 && low.isEmpty, "theme \(t.id) is readable: \(TerminalTheme.contrast(t.foreground, t.background)) \(low)")
}
check(TerminalTheme.all.filter { t in (1...15).contains { $0 != 8 && TerminalTheme.contrast(t.ansi[$0], t.background) < 1.9 } }.map(\.id).isEmpty, "no theme hides colored text")
check(TerminalTheme.named("gone").id == "bolt", "unknown theme falls back")

// Custom themes
check(TerminalTheme.all.allSatisfy { TerminalTheme.isLight($0.background) == $0.isLight && !$0.isHardToRead && $0.hiddenColors.isEmpty }, "built-in themes pass the editor's checks")
let mine = TerminalTheme.all[6].copy(named: "我的")
check(mine.isCustom && mine.id != TerminalTheme.all[6].copy(named: "").id && mine.ansi == TerminalTheme.all[6].ansi, "copied theme")
check((try? JSONDecoder().decode([TerminalTheme].self, from: JSONEncoder().encode([mine]))) == [mine], "custom theme round trip")
let damaged = try? JSONDecoder().decode(TerminalTheme.self, from: Data(##"{"id":"custom-x","background":"#ffffff","foreground":"red","ansi":["#010203","zz"]}"##.utf8))
check(damaged?.background == 0xFFFFFF && damaged?.isLight == true && damaged?.foreground == TerminalTheme.all[0].foreground && damaged?.ansi.count == 16 && damaged?.ansi[0] == 0x010203 && damaged?.ansi[1] == TerminalTheme.all[0].ansi[1], "damaged colors are replaced")
TerminalTheme.custom = [mine]; check(TerminalTheme.named(mine.id) == mine, "custom theme is found"); TerminalTheme.custom = []
for t in TerminalTheme.all {
    let back = try? TerminalTheme(iTerm: t.iTermData(), name: t.name)
    check(back?.ansi == t.ansi && back?.background == t.background && back?.foreground == t.foreground && back?.isLight == t.isLight, "\(t.id) survives .itermcolors")
}
var scheme = try! PropertyListSerialization.propertyList(from: TerminalTheme.all[0].iTermData(), format: nil) as! [String: Any]
func imported() -> TerminalTheme? { try? TerminalTheme(iTerm: PropertyListSerialization.data(fromPropertyList: scheme, format: .xml, options: 0), name: "x") }
scheme["Cursor Color"] = scheme["Background Color"]; check(imported()?.accent == TerminalTheme.all[0].ansi[4], "an invisible cursor is not the accent")
scheme["Ansi 1 Color"] = ["Red Component": 1.0, "Green Component": 0.0, "Blue Component": 0.0, "Color Space": "P3"]; check(imported()?.ansi[1] == 0xFF0000, "wide colors are clamped")
scheme["Ansi 9 Color"] = nil; check(imported() == nil && (try? TerminalTheme(iTerm: Data("x".utf8), name: "")) == nil, "incomplete schemes are refused")

// File lists
var fa = FileRow(id: Data([1]), name: "a10"), fb = FileRow(id: Data([2]), name: "a9"), fc = FileRow(id: Data([3]), name: "z")
fa.size = 1; fb.size = 5; fc.isFolder = true; fa.modified = Date(timeIntervalSince1970: 9); fb.modified = Date(timeIntervalSince1970: 3)
check(FileRow.sorted([fa, fb, fc]).map(\.name) == ["z", "a9", "a10"] && FileRow.sorted([fa, fb, fc], ascending: false).map(\.name) == ["z", "a10", "a9"], "names sort naturally, folders first")
check(FileRow.sorted([fa, fb, fc], by: .size).map(\.name) == ["z", "a10", "a9"] && FileRow.sorted([fa, fb, fc], by: .modified, ascending: false).map(\.name) == ["z", "a10", "a9"], "sort by size and date")
let lf = dir.appendingPathComponent("local")
try! FileManager.default.createDirectory(at: lf, withIntermediateDirectories: true)
try! Data("abc".utf8).write(to: lf.appendingPathComponent("檔 1.txt")); try! LocalFolder.create("sub", in: lf)
symlink("sub", lf.appendingPathComponent("link").path); symlink("gone", lf.appendingPathComponent("broken").path)
let ll = FileRow.sorted(try! LocalFolder.list(lf))
// Where Chinese names go among Latin ones depends on the language of the system.
let broken = ll.first { $0.name == "broken" }, plain = ll.first { $0.name == "檔 1.txt" }
check(ll.count == 4 && ll.prefix(2).map(\.name) == ["link", "sub"] && ll[0].isLink && ll[0].isFolder && broken?.isFolder == false && broken?.isRegular == false && plain?.size == 3 && plain?.permissions.hasPrefix("rw") == true, "local folder: \(ll.map(\.name))")
check((try? LocalFolder.create("sub", in: lf)) == nil && (try? LocalFolder.create("../x", in: lf)) == nil && (try? LocalFolder.create("", in: lf)) == nil, "bad folder names are refused")
try! Data("z".utf8).write(to: lf.appendingPathComponent("b.txt"))
check((try? LocalFolder.rename(lf.appendingPathComponent("b.txt"), to: "檔 1.txt")) == nil && (try? Data(contentsOf: lf.appendingPathComponent("檔 1.txt"))) == Data("abc".utf8), "local rename never replaces")
check((try? LocalFolder.rename(lf.appendingPathComponent("b.txt"), to: "B.txt")) != nil && (try! LocalFolder.list(lf)).contains { $0.name == "B.txt" }, "local rename can change case")
check(LocalFolder.resolve("~", in: lf).path == NSHomeDirectory() && LocalFolder.resolve("sub/..", in: lf).path == lf.standardizedFileURL.path && LocalFolder.resolve("/tmp/x", in: lf).path == "/tmp/x" && LocalFolder.resolve(" ", in: lf) == lf, "typed local paths")

var pt = PlainText(); check("中\u{1b}]0;t\u{7}文\r\n".utf8.map { pt.feed([$0]) }.joined() == "中文\n", "plain text survives any chunk boundary")

let sf = ScriptFolder(url: dir.appendingPathComponent("Scripts"))
try! sf.save("登入", "1", replacing: nil); try! sf.save("b", "2", replacing: nil)
check((try? sf.save("b", "x", replacing: "登入")) == nil && (try? sf.read("b")) == "2", "script rename does not overwrite another")
try! sf.save("c", "3", replacing: "登入")
check(sf.names() == ["b.js", "c.js"] && (try? sf.read("c")) == "3", "script rename")
check((try? sf.file("../x")) == nil && (try? sf.file("")) == nil, "script names stay in the folder")

// MARK: Asking tools
do {
    let q = ToolQuery("kubectl logs -n kafka br")!
    check(q.arguments == ["__complete", "logs", "-n", "kafka", ""] && q.current == "br" && !q.needsCheck, "tool: arguments")
    check(q.key == ToolQuery("k logs -n kafka brok")!.key && q.key != ToolQuery("kubectl logs -n other br")!.key, "tool: one answer while a word is typed")
    check(ToolQuery("kubectl logs --na")!.asked == "--" && ToolQuery("kubectl logs -")!.asked == "-" && ToolQuery("kubectl -n=ka")!.asked == "-n=ka" && ToolQuery("kubectl get pod/w")!.asked == "pod/w", "tool: what is asked")
    for l in ["kubectl", "kubectl -n $NS get ", "kubectl get `x` ", "sudo docker logs ", "/tmp/kubectl get ", "./docker ps ", "nope get ", "kubectl exec p -- ", "kubectl logs \"we", "kubectl logs 'web'", "kubectl --kubeconfig ~/x get ", "echo 'kubectl get ", "ls "] {
        check(ToolQuery(l) == nil, "tool: not asked for \(l)")
    }
    check(ToolQuery("cd x && FOO='a b' docker logs ")?.variables == ["FOO": "a b"] && ToolQuery("flux get ", allowed: ["flux"])?.needsCheck == true, "tool: variables and allowed tools")
    check(ToolQuery.unknownProgram("flux get ") == "flux" && ToolQuery.unknownProgram("docker ps ") == nil && ToolQuery.unknownProgram("./x y ") == nil && ToolQuery.unknownProgram("flux") == nil, "tool: unknown programs")
    check(q.contextArguments == ["config", "current-context"] && ToolQuery("kubectl --context=prod get ")!.contextArguments == nil && ToolQuery("kubectl --context prod get ")!.givenContext == "prod" && ToolQuery("docker ps ")!.contextArguments == nil, "tool: context")

    let r = ToolQuery.reply("context prod\nbroker-0\nbroker-1\tKafka\n_activeHelp_ hi\nbad\u{1b}[31m\nbroker-0\n:4\n")!
    check(r.names.map(\.name) == ["broker-0", "broker-1"] && r.names[1].detail == "Kafka" && r.context == "prod" && !r.goesOn, "tool: answer")
    check(ToolQuery.reply("x\n:1") == nil && ToolQuery.reply("Error: unknown command") == nil && ToolQuery.reply("") == nil && ToolQuery.reply("yaml\n:8")!.names.isEmpty, "tool: errors and file names")
    check(q.items(r, table: []).map(\.insert) == ["oker-0 ", "oker-1 "] && ToolQuery("kubectl logs x")!.items(r, table: []).isEmpty, "tool: only what matches")
    let odd = ToolQuery.reply("a b;rm\n:0")!
    check(ToolQuery("docker rm ")!.items(odd, table: []).map(\.insert) == ["a\\ b\\;rm "], "tool: names cannot become commands")
    let table = try! CompletionTable(String(contentsOfFile: "Resources/completions.txt", encoding: .utf8))
    func merged(_ l: String, _ answer: String) -> [CompletionTable.Item] { ToolQuery(l)!.items(ToolQuery.reply(answer)!, table: table.items(for: l)) }
    let sub = merged("docker ", "attach\tAttach\nps\tList containers\nlogs\tFetch\n:4")
    check(sub.map(\.title) == ["ps", "logs", "attach"], "tool: table first, only what exists \(sub.map(\.title))")
    let opts = merged("kubectl get pods -", "--all-namespaces\tAll\n-A\tAll\n--chunk-size\tSize\n--zz=\tZ\n:2")
    check(opts.contains { $0.title.contains("--all-namespaces") } && opts.filter { $0.title.contains("-A") }.count == 1 && opts.contains { $0.title == "--zz=" && $0.insert.hasSuffix("=") }, "tool: options")
    check(merged("kubectl get pods -o=", "json\nyaml\n:4").map(\.insert).suffix(2) == ["json ", "yaml "], "tool: value after =")

    // A stand-in for kubectl, on this Mac and through a shell like the one on a host.
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bolt-tool-" + UUID().uuidString), home = dir.appendingPathComponent("w x")
    try! FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    func tool(_ name: String, _ text: String) { let f = dir.appendingPathComponent(name); try! text.write(to: f, atomically: true, encoding: .utf8); chmod(f.path, 0o755) }
    tool("kubectl", "#!/bin/sh\n[ \"$1\" = config ] && { echo ${KUBECONFIG:-test}; exit; }\nprintf '%s\\t%s\\n' \"n$#\" \"$*\"\nbasename \"$PWD\"\necho :4\necho noise >&2\n")
    tool("slowtool", "#!/bin/sh\n# \(ToolQuery.marker)\nsleep 30 & sleep 30\n")
    tool("plain", "#!/bin/sh\ntouch \"$0.ran\"\necho :4\n")
    let env = ["PATH": dir.path + ":/usr/bin:/bin"]
    let here = ToolQuery("KUBECONFIG=k1 kubectl logs -n 'a b' w")!.ask(env, folder: home.path, limit: 10)
    check(here?.names.map(\.name) == ["n5", "w x"] && here?.names[0].detail == "__complete logs -n a b" && here?.context == "k1", "tool: asked here \(String(describing: here))")
    let began = Date()
    check(ToolQuery("slowtool x ", allowed: ["slowtool"])!.ask(env, folder: nil, limit: 0.5) == nil && Date().timeIntervalSince(began) < 5, "tool: gives up")
    check(ToolQuery("plain x ", allowed: ["plain"])!.ask(env, folder: nil, limit: 5) == nil && ToolQuery("gone x ", allowed: ["gone"])!.ask(env, folder: nil, limit: 5) == nil, "tool: missing or different")

    let c = CommandChannel(try! SFTPConnection(Launch(program: "sh", args: ["-c", "echo motd; exec /bin/sh"]), program: "/bin/sh", helper: dir, environment: env, ask: { _ in nil }, onEnd: { _ in }))
    func run(_ s: String, _ limit: Double = 10) -> String? { let d = DispatchSemaphore(value: 0); var out: String?; c.run(s, limit: limit) { out = $0; d.signal() }; d.wait(); return out }
    let there = run(ToolQuery("KUBECONFIG='k;1' kubectl logs \"it's\" ")!.script()).flatMap(ToolQuery.reply)
    check(there?.context == "k;1" && there?.names.first?.detail == "__complete logs it's", "tool: asked on a host \(String(describing: there))")
    check(run("sleep 5", 0.3) == nil && run("echo still").map(\.trimmed) == "still", "tool: a slow answer does not block")
    check(run(ToolQuery("plain x ", allowed: ["plain"])!.script()).flatMap(ToolQuery.reply) == nil && !FileManager.default.fileExists(atPath: dir.path + "/plain.ran"), "tool: unknown programs are never started")
    check(run(ToolQuery.check("slowtool") + " && echo yes")?.trimmed == "yes", "tool: check on a host")
    c.close(); check(run("echo x", 5) == nil, "tool: closed")
    try? FileManager.default.removeItem(at: dir)

    check(ShellPlace.identity("me@web:~$ ") == "me@web" && ShellPlace.identity("me@web's password: ") == nil && ShellPlace.identity("% ") == nil, "tool: identity of a prompt")
    var h = Host(name: "x", kind: .gcloud); h.address = "vm"; h.remoteCommand = "sudo -i"
    check((try? Launch.commands(h))?.args.last == CommandChannel.remoteCommand, "tool: gcloud")
    h.kind = .aws; check((try? Launch.commands(h)) == nil, "tool: not for SSM")
}

// MARK: Completion
do {
    let table = try! CompletionTable(String(contentsOfFile: "Resources/completions.txt", encoding: .utf8))
    func titles(_ line: String) -> [String] { table.items(for: line).map(\.title) }
    func inserts(_ line: String) -> [String] { table.items(for: line).map(\.insert) }
    check(titles("docker").contains("ps") && titles("docker").contains("logs") && inserts("docker")[0] == " ps ", "complete: a command without a space")
    check(inserts("docker ")[0] == "ps " && Set(titles("docker p")) == ["ps", "pull", "push", "port"] && inserts("docker pu") == ["ll ", "sh "], "complete: subcommands")
    check(titles("docker logs").isEmpty && titles("docker logs ").isEmpty && titles("docker nope ").isEmpty && titles("doc").isEmpty && titles("ls ").isEmpty, "complete: the shell keeps Tab where nothing is known")
    check(inserts("docker logs --fo") == ["llow "] && titles("docker logs web -").contains("--tail") && !titles("docker logs -f -").contains("-f, --follow"), "complete: options")
    check(titles("docker compose").contains("up") && titles("docker compose -f a.yml ").contains("up") && inserts("docker compose up -d") == [], "complete: nested, with options in between")
    check(titles("kubectl -n kafka get po") == ["pods"] && titles("k get pods -o ") == ["wide", "yaml", "json", "name"] && inserts("k get pods -o y") == ["aml "], "complete: values")
    check(titles("kubectl -n ").isEmpty && titles("kubectl --unknown x ge") == ["get"] && titles("kubectl exec pod -- ").isEmpty, "complete: values that are not known")
    check(titles("sudo -u app docker ").contains("ps") && titles("A=1 time docker ").contains("ps") && titles("cd x && docker ").contains("ps") && titles("echo 'docker ").isEmpty && titles("cat docker ").isEmpty, "complete: where a command starts")
    check(titles("/opt/kafka/bin/kafka-topics.sh --bootstrap-server b:9092 ").contains("--list") && titles("kafka-topics --topic ").isEmpty && titles("journalctl").contains("-f, --follow"), "complete: commands with options only")
    var names: [String] = []
    func walk(_ n: [CompletionTable.Node], _ at: String) {
        let all = n.flatMap(\.names)
        if Set(all).count != all.count { names.append(at) }
        for x in n { if x.english.isEmpty || x.chinese.isEmpty { names.append(at + x.names[0]) }; walk(x.commands, at + x.names[0] + " "); walk(x.options, at + x.names[0] + " ") }
    }
    walk(table.roots, "")
    check(names.isEmpty, "complete: table without duplicates or gaps \(names)")
    check((try? CompletionTable("a :: b")) == nil && (try? CompletionTable("a :: b :: c\n    d :: e :: f")) == nil, "complete: broken tables are refused")
    for l in ["me@web:~$ docker p", "[me@web ~]# docker p", "➜  src git:(main) ✗ docker p", "web% docker p", "~/a $ b ❯ docker p"] {
        check(titles(CompletionTable.command(onScreen: l, prompt: nil)).contains("ps"), "complete: prompt \(l)")
    }
    check(CompletionTable.command(onScreen: "odd: docker p", prompt: "odd: ") == "docker p" && CompletionTable.command(onScreen: "x$ docker p", prompt: "old: ").trimmed == "docker p", "complete: remembered prompt")
    var t = TypedLine()
    func type(_ s: String) { t.type(ArraySlice(s.utf8)) }
    type("d"); type("ox"); type("\u{7f}"); check(t.text == "do", "typed: backspace")
    type("\u{1b}[A"); check(t.text == nil, "typed: arrows make it unknown"); type("x"); check(t.text == nil, "typed: stays unknown")
    type("\r"); type("中"); check(t.text == "中", "typed: starts again after Return")
    type("\t"); check(t.text == nil, "typed: Tab"); type("\u{3}"); check(t.isEmpty, "typed: Ctrl-C")
}

try? FileManager.default.removeItem(at: dir)
print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
