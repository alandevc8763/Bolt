import Darwin
import Foundation

enum PortCheck {
    /// ssh treats binding only one of 127.0.0.1 and ::1 as success, so a forward can look
    /// fine while 127.0.0.1 still reaches another program. Check every address up front.
    static func conflict(for f: Forward) -> String? {
        guard f.kind != .remote, let port = UInt16(f.listenPort.trimmed) else { return nil }
        let bind = f.bindAddress.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        var hints = addrinfo()
        hints.ai_flags = AI_PASSIVE
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        let name: String? = bind.isEmpty ? "localhost" : bind == "*" ? nil : bind
        guard getaddrinfo(name, String(port), &hints, &list) == 0 else { return nil } // ssh reports it
        defer { freeaddrinfo(list) }
        var next = list
        while let info = next?.pointee {
            next = info.ai_next
            let fd = socket(info.ai_family, SOCK_STREAM, 0)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            var on: Int32 = 1 // same options as ssh, so TIME_WAIT is not a conflict
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
            if info.ai_family == AF_INET6 { setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &on, socklen_t(MemoryLayout<Int32>.size)) }
            if Darwin.bind(fd, info.ai_addr, info.ai_addrlen) != 0, errno == EADDRINUSE {
                return L("Port \(port) is in use by another program. Choose another.", "連接埠 \(port) 已被其他程式占用,請換一個。")
            }
        }
        return nil
    }
}
