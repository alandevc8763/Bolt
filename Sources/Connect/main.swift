// bolt-connect: Telnet and serial connections as ordinary terminal programs.
//   bolt-connect telnet HOST [PORT]
//   bolt-connect serial DEVICE [--baud=9600 …]
//   bolt-connect script COMMAND …        (what `bolt` runs inside a shell script)
// SIGUSR1 sends a break.
import Darwin
import Foundation

func fail(_ message: String) -> Never {
    restoreTerminal()
    FileHandle.standardError.write(Data("\r\n\(message)\r\n".utf8))
    exit(1)
}

func errorText() -> String { String(cString: strerror(errno)) }

// MARK: Local terminal

var savedTerminal = termios()
let hasTerminal = tcgetattr(STDIN_FILENO, &savedTerminal) == 0

func restoreTerminal() { if hasTerminal { tcsetattr(STDIN_FILENO, TCSADRAIN, &savedTerminal) } }

func setRaw(_ raw: Bool) {
    guard hasTerminal else { return }
    var t = savedTerminal
    if raw { cfmakeraw(&t) } else {
        // Local line editing, but Ctrl-C and Ctrl-D belong to the remote side.
        t.c_lflag |= tcflag_t(ICANON | ECHO | ECHOE)
        t.c_lflag &= ~tcflag_t(ISIG)
        withUnsafeMutableBytes(of: &t.c_cc) { $0[Int(VEOF)] = 0xFF }
    }
    tcsetattr(STDIN_FILENO, TCSADRAIN, &t)
}

func windowSize() -> (columns: UInt16, rows: UInt16) {
    var w = winsize()
    guard ioctl(STDIN_FILENO, TIOCGWINSZ, &w) == 0, w.ws_col > 0 else { return (80, 24) }
    return (w.ws_col, w.ws_row)
}

func writeAll(_ fd: Int32, _ bytes: [UInt8]) {
    var offset = 0
    while offset < bytes.count {
        let n = bytes[offset...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        if n > 0 { offset += n } else if errno != EINTR && errno != EAGAIN { exit(0) } // the window is gone
    }
}

// MARK: Event loop

var breakRequested: sig_atomic_t = 0
signal(SIGUSR1) { _ in breakRequested = 1 }
signal(SIGWINCH) { _ in }
signal(SIGPIPE, SIG_IGN)

/// Moves bytes both ways until either side closes.
func pump(_ fd: Int32, closed: String, typed: ([UInt8]) -> [UInt8], received: ([UInt8]) -> (show: [UInt8], send: [UInt8]),
          tick: () -> [UInt8], sendBreak: () -> [UInt8]) -> Never {
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    var outgoing: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while true {
        if breakRequested != 0 { breakRequested = 0; outgoing += sendBreak() }
        outgoing += tick()
        // Stop reading the keyboard while a slow device catches up with a paste.
        var fds = [pollfd(fd: fd, events: Int16(POLLIN) | (outgoing.isEmpty ? 0 : Int16(POLLOUT)), revents: 0),
                   pollfd(fd: outgoing.count < 65_536 ? STDIN_FILENO : -1, events: Int16(POLLIN), revents: 0)]
        if poll(&fds, 2, 500) < 0 { if errno == EINTR { continue }; fail("poll: \(errorText())") }

        if fds[0].revents & Int16(POLLIN | POLLHUP | POLLERR | POLLNVAL) != 0 {
            let n = read(fd, &buffer, buffer.count)
            if n > 0 {
                let r = received(Array(buffer[0..<n]))
                writeAll(STDOUT_FILENO, r.show)
                outgoing += r.send
            } else if n == 0 {
                restoreTerminal(); print("\r\n\(closed)"); exit(0)
            } else if errno != EAGAIN && errno != EINTR { fail(L("Connection lost: \(errorText())", "連線中斷:\(errorText())")) }
        }
        if fds[1].revents & Int16(POLLIN | POLLHUP) != 0 {
            let n = read(STDIN_FILENO, &buffer, buffer.count)
            if n > 0 { outgoing += typed(Array(buffer[0..<n])) } else if n == 0 { exit(0) }
        }
        if !outgoing.isEmpty {
            let n = outgoing.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n > 0 { outgoing.removeFirst(n) }
            else if n < 0 && errno != EAGAIN && errno != EINTR { fail(L("Connection lost: \(errorText())", "連線中斷:\(errorText())")) }
        }
    }
}

// MARK: Telnet

func connectTCP(_ host: String, _ port: String) -> Int32 {
    var hints = addrinfo()
    hints.ai_socktype = SOCK_STREAM
    var list: UnsafeMutablePointer<addrinfo>?
    let code = getaddrinfo(host, port, &hints, &list)
    guard code == 0 else { fail(L("Could not find host \(host): \(String(cString: gai_strerror(code)))", "找不到主機 \(host):\(String(cString: gai_strerror(code)))")) }
    defer { freeaddrinfo(list) }
    var lastError = L("Could not connect", "無法連線"), next = list
    while let info = next?.pointee {
        next = info.ai_next
        let fd = socket(info.ai_family, info.ai_socktype, info.ai_protocol)
        guard fd >= 0 else { continue }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        if connect(fd, info.ai_addr, info.ai_addrlen) == 0 { return fd }
        if errno == EINPROGRESS {
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let deadline = Date().addingTimeInterval(15)
            var ready: Int32
            repeat { ready = poll(&p, 1, Int32(max(0, deadline.timeIntervalSinceNow) * 1000)) } while ready < 0 && errno == EINTR
            var problem: Int32 = 0, size = socklen_t(4)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &problem, &size)
            if ready > 0 && problem == 0 { return fd }
            lastError = ready == 0 ? L("Connection timed out", "連線逾時") : String(cString: strerror(problem))
        } else { lastError = errorText() }
        close(fd)
    }
    fail(L("Could not connect to \(host):\(port): \(lastError)", "無法連到 \(host):\(port):\(lastError)"))
}

func telnet(_ host: String, _ port: String) -> Never {
    print(L("Connecting to \(host):\(port) …", "正在連線到 \(host):\(port) …")); fflush(stdout)
    let fd = connectTCP(host, port)
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &on, 4)
    setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &on, 4)
    let size = windowSize()
    var codec = TelnetCodec(columns: size.columns, rows: size.rows)
    var characterMode = false
    setRaw(false)
    pump(fd, closed: L("Connection closed by the remote host.", "遠端已關閉連線。"), typed: { codec.encode($0) }, received: { bytes in
        let r = codec.receive(bytes)
        if codec.characterMode != characterMode { characterMode.toggle(); setRaw(characterMode) }
        return (r.output, r.reply)
    }, tick: {
        let s = windowSize()
        return codec.resize(columns: s.columns, rows: s.rows)
    }, sendBreak: { TelnetCodec.breakSignal })
}

// MARK: Serial

func serial(_ device: String, _ s: SerialSettings) -> Never {
    let fd = open(device, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else {
        fail(errno == EBUSY ? L("\(device) is in use by another program.", "\(device) 正被其他程式使用。") : errno == ENOENT ? L("Could not find \(device). Check that the device is connected.", "找不到 \(device),請確認裝置已接上。") : L("Could not open \(device): \(errorText())", "無法開啟 \(device):\(errorText())"))
    }
    guard ioctl(fd, TIOCEXCL) == 0 else { fail(L("Could not get exclusive access to \(device): \(errorText())", "無法獨占 \(device):\(errorText())")) }
    var t = termios()
    guard tcgetattr(fd, &t) == 0 else { fail(L("\(device) is not a serial port: \(errorText())", "\(device) 不是序列埠:\(errorText())")) }
    cfmakeraw(&t)
    t.c_cflag &= ~tcflag_t(CSIZE | CSTOPB | PARENB | PARODD | CCTS_OFLOW | CRTS_IFLOW)
    t.c_cflag |= tcflag_t(CREAD | CLOCAL)
    t.c_cflag |= tcflag_t([5: CS5, 6: CS6, 7: CS7][s.dataBits] ?? CS8)
    if s.stopBits == 2 { t.c_cflag |= tcflag_t(CSTOPB) }
    if s.parity != .none { t.c_cflag |= tcflag_t(PARENB); t.c_iflag |= tcflag_t(INPCK) }
    if s.parity == .odd { t.c_cflag |= tcflag_t(PARODD) }
    if s.flow == .hardware { t.c_cflag |= tcflag_t(CCTS_OFLOW | CRTS_IFLOW) }
    if s.flow == .software { t.c_iflag |= tcflag_t(IXON | IXOFF) }
    let standard = [50, 75, 110, 134, 150, 200, 300, 600, 1200, 1800, 2400, 4800, 9600, 19200, 38400, 57600, 115200, 230400].contains(s.baud)
    cfsetspeed(&t, speed_t(standard ? s.baud : 9600))
    guard tcsetattr(fd, TCSANOW, &t) == 0 else { fail(L("Could not configure \(device): \(errorText())", "無法設定 \(device):\(errorText())")) }
    if !standard {
        var speed = speed_t(s.baud)
        let IOSSIOSPEED: UInt = 0x8008_5402 // _IOW('T', 2, speed_t), from IOKit/serial/ioss.h
        guard ioctl(fd, IOSSIOSPEED, &speed) == 0 else { fail(L("This device does not support \(s.baud) baud: \(errorText())", "這個裝置不支援鮑率 \(s.baud):\(errorText())")) }
    }
    print(L("Opened \(device) (\(s.summary)). Press Enter to wake the device.\r", "已開啟 \(device)(\(s.summary)),按 Enter 喚醒設備。\r")); fflush(stdout)
    setRaw(true)
    let enter: [UInt8] = s.enter == .cr ? [13] : s.enter == .lf ? [10] : [13, 10]
    pump(fd, closed: L("The device was removed.", "裝置已移除。"), typed: { bytes in
        if s.localEcho { writeAll(STDOUT_FILENO, bytes.flatMap { $0 == 13 ? [13, 10] : [$0] }) }
        return bytes.flatMap { $0 == 13 ? enter : [$0] }
    }, received: { ($0, []) }, tick: { [] }, sendBreak: { tcsendbreak(fd, 0); return [] })
}

// MARK: Requests to the app

/// One request and its reply, or nil when the app no longer answers.
func ask(_ path: String, _ request: [String: Any]) -> [String: Any]? {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8).prefix($0.count - 1)) }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard connected == 0 else { return nil }
    writeAll(fd, Array(try! JSONSerialization.data(withJSONObject: request)) + [10])
    var reply = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
    while reply.last != 10 {
        let n = read(fd, &buffer, buffer.count)
        if n < 0 && errno == EINTR { continue }
        if n <= 0 { return nil }
        reply.append(contentsOf: buffer[0..<n])
    }
    return (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] ?? [:]
}

/// ssh runs this as SSH_ASKPASS, with the question as the only argument.
func askpass(_ path: String, _ prompt: String) -> Never {
    let kind = ProcessInfo.processInfo.environment["SSH_ASKPASS_PROMPT"] ?? ""
    guard let reply = ask(path, ["prompt": prompt, "kind": kind]) else { exit(1) }
    if let answer = reply["answer"] as? String { print(answer); exit(0) }
    // Bolt has no answer: ask in the terminal, as ssh would have done.
    guard reply["terminal"] as? Bool == true else { exit(1) }
    if kind == "none" {
        // A notice, such as "touch your security key". ssh ends this program when it is over.
        let tty = open("/dev/tty", O_WRONLY)
        if tty >= 0 { writeAll(tty, Array((prompt + "\r\n").utf8)) }
        while true { pause() }
    }
    let visible = kind == "confirm" || prompt.contains("(yes/no")
    var buffer = [CChar](repeating: 0, count: 1024)
    guard readpassphrase(prompt, &buffer, buffer.count, RPP_REQUIRE_TTY | (visible ? RPP_ECHO_ON : RPP_ECHO_OFF)) != nil else { exit(1) }
    print(String(cString: buffer))
    exit(0)
}

// MARK: Script commands

func script(_ args: [String]) -> Never {
    func quit(_ message: String) -> Never { FileHandle.standardError.write(Data("bolt:\(message)\n".utf8)); exit(1) }
    let usage = L("usage: bolt send|send-line|send-break|sleep|wait-for|read-until|expect|ask|ask-password|screen|log …", "用法:bolt send|send-line|send-break|sleep|wait-for|read-until|expect|ask|ask-password|screen|log …")
    guard let command = args.first else { quit(usage) }
    var rest = Array(args.dropFirst())
    let text = rest.joined(separator: " ")
    var op = command, fields: [String: Any] = [:]
    switch command {
    case "send", "log": fields["text"] = text
    case "send-line": op = "send"; fields["text"] = text + "\r"
    case "send-break": op = "sendBreak"
    case "screen": break
    case "sleep":
        guard rest.count == 1, let s = Double(rest[0]) else { quit(L("sleep needs a number of seconds", "sleep 需要秒數")) }
        fields["timeout"] = s
    case "ask", "ask-password":
        guard let message = rest.first else { quit(L("\(command) needs a question", "\(command) 需要問題")) }
        op = command == "ask" ? "ask" : "askPassword"
        fields = ["text": message, "initial": rest.count > 1 ? rest[1] : ""]
    case "wait-for", "read-until", "expect":
        op = command == "expect" ? "wait" : "waitOne"
        var regex = false, timeout = 30.0
        while let option = rest.first, option.hasPrefix("-") {
            rest.removeFirst()
            if option == "--" { break }
            if option == "-r" || option == "--regex" { regex = true; continue }
            guard option == "-t" || option == "--timeout", let value = rest.first, let s = Double(value) else {
                quit(L("Invalid option \(option). Put -- before a pattern that starts with -", "無效的選項 \(option)。樣式以「-」開頭時,請在前面加 --"))
            }
            timeout = s; rest.removeFirst()
        }
        guard command == "expect" ? !rest.isEmpty : rest.count == 1 else { quit(L("\(command) needs a pattern (quote it if it contains spaces)", "\(command) 需要樣式(含空白時請加引號)")) }
        fields = ["patterns": rest.map { [regex ? "regex" : "text": $0] }, "timeout": timeout]
    default: quit(L("Unknown command \(command). \(usage)", "不認識 \(command)。\(usage)"))
    }

    guard let path = ProcessInfo.processInfo.environment["BOLT_SOCKET"] else { quit(L("This only works inside a Bolt script", "只能在 Bolt 的腳本裡使用")) }
    guard let object = ask(path, ["op": op, "args": fields, "fatal": true]) else { quit(L("The script was stopped", "腳本已停止")) }
    if let error = object["error"] as? String { quit(error) }
    let hit = object["value"] as? [String: Any]
    switch command {
    case "expect": print(hit?["index"] as? Int ?? -1)
    case "read-until": print(hit?["before"] as? String ?? "")
    case "wait-for":
        // With -r: the first group if there is one, else the whole match.
        if fields["patterns"].map({ ($0 as! [[String: String]])[0]["regex"] != nil }) == true, let groups = hit?["groups"] as? [Any] {
            print((groups.count > 1 ? groups[1] : groups[0]) as? String ?? "")
        }
    case "ask", "ask-password", "screen": print(object["value"] as? String ?? "")
    default: break
    }
    exit(0)
}

let args = Array(CommandLine.arguments.dropFirst())
if let path = ProcessInfo.processInfo.environment["BOLT_ASKPASS"] { askpass(path, args.first ?? "") }
do {
    switch args.first {
    case "telnet" where (2...3).contains(args.count): telnet(args[1], args.count > 2 ? args[2] : "23")
    case "serial" where args.count >= 2: serial(args[1], try SerialSettings(arguments: Array(args.dropFirst(2))))
    case "script": script(Array(args.dropFirst()))
    default: fail(L("usage: bolt-connect telnet HOST [PORT] | serial DEVICE [--baud=9600 …]", "用法:bolt-connect telnet 主機 [連接埠]|serial 裝置 [--baud=9600 …]"))
    }
} catch { fail(error.localizedDescription) }
