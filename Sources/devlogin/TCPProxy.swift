import Darwin
import Foundation
import Security

/// The loopback TCP listener a record's sessions connect to (for clients that cannot use a Unix
/// socket): which record it serves and its port.
struct TCPListenerID: Hashable {
    let id: String
    let port: UInt16
}

/// One listener per TCP record, on 127.0.0.1 only, opened with the record's first session (before
/// its program starts) and kept while the agent runs. The port is sealed in the record, so it
/// stays the same between runs: the myapi CLI keys its API spec cache by base URL, and a new port
/// each time would fetch the spec and leave a cache file behind on every call.
enum TCPListeners {
    private static let lock = NSLock()
    private static var listening: Set<TCPListenerID> = []
    /// Where new records get their port: below macOS's ephemeral range (49152 and up), so an
    /// outgoing connection's local port can't be holding it when the agent starts.
    static let portRange = 40000...48999

    static func ensure(id: String, policy: SecretPolicy, profile: ProxyProfile) throws -> UInt16 {
        guard let port = policy.port, portRange.contains(port) else { throw CLIError("\(id) has no loopback port") }
        let key = TCPListenerID(id: id, port: UInt16(port))
        return try lock.withLock {
            if listening.contains(key) { return key.port }
            let fd = try listen(port: key.port)
            listening.insert(key)
            AgentServer.serve(fd, label: "\(profile.name).\(id)") { Proxy.handle($0, profile: profile, listener: key) }
            return key.port
        }
    }

    static func listen(port: UInt16) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw CLIError("socket failed") }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var addr = loopback(port: port)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, Darwin.listen(fd, 32) == 0 else {
            let why = String(cString: strerror(errno))
            close(fd)
            throw CLIError("could not listen on 127.0.0.1:\(port): \(why)")
        }
        return fd
    }

    /// A port in `portRange` that is free right now, for a new record.
    static func freePort() throws -> Int {
        for _ in 0..<50 {
            let port = Int.random(in: portRange)
            if let fd = try? listen(port: UInt16(port)) {
                close(fd)
                return port
            }
        }
        throw CLIError("no free loopback port between \(portRange.lowerBound) and \(portRange.upperBound)")
    }

    static func loopback(port: UInt16) -> sockaddr_in {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        return addr
    }
}

/// Who is on the other end of a loopback TCP connection. A TCP peer has no audit token, so the
/// kernel's process table answers instead: the remote port P from `getpeername`, then, for each
/// live session of the listener's record only, whether that session's own process holds a TCP
/// socket from P to the listener's port. The scan and the cdhash check are bracketed by the
/// process's unique id and pidversion, so a pid that exits, is reused or execs meanwhile fails.
/// The capability alone never gets a connection served.
enum TCPPeer {
    struct Identity: Equatable {
        let uniqueID: UInt64
        let pidversion: UInt32
    }

    static func identify(_ fd: Int32, listener: TCPListenerID) -> (SessionTable.Session, pid_t)? {
        guard let remote = remotePort(fd) else { return nil }
        for session in AgentServer.sessions.sessions(id: listener.id) {
            if let served = check(session, remotePort: remote, listenerPort: listener.port) { return (served, session.pid) }
        }
        return nil
    }

    private static func check(_ session: SessionTable.Session, remotePort: UInt16, listenerPort: UInt16) -> SessionTable.Session? {
        let pid = session.pid
        guard let before = identity(pid),
              holdsConnection(pid: pid, localPort: remotePort, foreignPort: listenerPort),
              let cdhash = session.policy.cdhash, let code = guestCode(pid: pid)
        else { return nil }
        let peer = PeerIdentity(pid: pid, pidversion: before.pidversion, code: code)
        guard peer.satisfies(CodeHash.requirement(cdhash: cdhash)), peer.isIntact,
              identity(pid) == before
        else { return nil }
        return AgentServer.sessions.authorize(pid: pid, pidversion: before.pidversion, id: session.id)
    }

    /// The remote port of a connection from 127.0.0.1; nil for anything else.
    static func remotePort(_ fd: Int32) -> UInt16? {
        var addr = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(fd, $0, &length) }
        }
        guard ok == 0, addr.sin_family == sa_family_t(AF_INET), addr.sin_addr.s_addr == INADDR_LOOPBACK.bigEndian else { return nil }
        return UInt16(bigEndian: addr.sin_port)
    }

    /// `struct proc_uniqidentifierinfo` and its flavor (17) are in xnu's proc_info.h but not in
    /// the SDK's public headers.
    private struct UniqueIdentifierInfo {
        var uuid: (UInt64, UInt64) = (0, 0)
        var uniqueID: UInt64 = 0
        var parentUniqueID: UInt64 = 0
        var idVersion: Int32 = 0
        var originalParentIDVersion: Int32 = 0
        var reserved: (UInt64, UInt64) = (0, 0)
    }

    private static let uniqueIdentifierFlavor: Int32 = 17

    static func identity(_ pid: pid_t) -> Identity? {
        var info = UniqueIdentifierInfo()
        let size = Int32(MemoryLayout<UniqueIdentifierInfo>.size)
        guard proc_pidinfo(pid, uniqueIdentifierFlavor, 0, &info, size) == size else { return nil }
        return Identity(uniqueID: info.uniqueID, pidversion: UInt32(bitPattern: info.idVersion))
    }

    /// Whether `pid` has a TCP socket from 127.0.0.1:`localPort` to 127.0.0.1:`foreignPort`.
    static func holdsConnection(pid: pid_t, localPort: UInt16, foreignPort: UInt16) -> Bool {
        let stride = Int32(MemoryLayout<proc_fdinfo>.stride)
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return false }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed / stride) + 32)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count) * stride)
        guard got > 0 else { return false }
        let loopback = INADDR_LOOPBACK.bigEndian
        for entry in fds.prefix(Int(got / stride)) where entry.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, entry.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == SOCKINFO_TCP
            else { continue }
            let ini = info.psi.soi_proto.pri_tcp.tcpsi_ini
            guard ini.insi_vflag & UInt8(INI_IPV4) != 0,
                  ini.insi_laddr.ina_46.i46a_addr4.s_addr == loopback, ini.insi_faddr.ina_46.i46a_addr4.s_addr == loopback,
                  UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_lport)) == localPort,
                  UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_fport)) == foreignPort
            else { continue }
            return true
        }
        return false
    }

    private static func guestCode(pid: pid_t) -> SecCode? {
        var code: SecCode?
        let attributes = [kSecGuestAttributePid: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess else { return nil }
        return code
    }
}
