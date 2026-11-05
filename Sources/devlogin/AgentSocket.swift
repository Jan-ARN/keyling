import Darwin
import Foundation

/// Small Unix-socket helpers for the agent and the proxy: listen in the support folder,
/// connect, and line-based JSON with a read timeout.
enum UnixSocket {
    static func address(_ path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { throw CLIError("socket path too long: \(path)") }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, byte) in bytes.enumerated() { raw[i] = UInt8(bitPattern: byte) }
        }
        return addr
    }

    static func connect(_ path: String) -> Int32 {
        guard var addr = try? address(path) else { return -1 }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        if ok != 0 { close(fd); return -1 }
        noSigPipe(fd)
        return fd
    }

    /// Binds a fresh socket at `path` (mode 0600) and listens.
    static func listen(_ path: String) throws -> Int32 {
        unlink(path)
        var addr = try address(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw CLIError("socket failed") }
        let old = umask(0o177)
        defer { umask(old) }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, Darwin.listen(fd, 32) == 0 else {
            close(fd)
            throw CLIError("could not listen on \(path): \(String(cString: strerror(errno)))")
        }
        chmod(path, 0o600)
        return fd
    }

    static func noSigPipe(_ fd: Int32) {
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    static func setTimeout(_ fd: Int32, seconds: Int) {
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                guard n > 0 else { throw CLIError("socket write failed") }
                offset += n
            }
        }
    }

    static func writeLine(_ fd: Int32, _ data: Data) throws {
        try writeAll(fd, data + Data([0x0A]))
    }

    static func readLine(_ fd: Int32, timeout: Int = 5) -> Data? {
        setTimeout(fd, seconds: timeout)
        var data = Data()
        var byte: UInt8 = 0
        while data.count < 1 << 16, read(fd, &byte, 1) == 1 {
            if byte == 0x0A { return data }
            data.append(byte)
        }
        return nil
    }
}

/// Reads from a socket file descriptor for HTTPReader.
struct SocketSource: ByteSource {
    let fd: Int32

    mutating func read(max: Int) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: max)
        let n = Darwin.read(fd, &buffer, max)
        guard n >= 0 else { throw HTTPReject("read failed or timed out") }
        return Array(buffer.prefix(n))
    }
}
