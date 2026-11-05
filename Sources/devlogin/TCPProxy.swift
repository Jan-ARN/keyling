import Darwin
import Foundation

/// The loopback TCP listener a record's sessions connect to (for clients that cannot use a Unix
/// socket): which record it serves and its port.
struct TCPListenerID: Hashable {
    let id: String
    let port: UInt16
}

/// Who is on the other end of a loopback TCP connection. Filled in with the TCP listener; until
/// then no connection is ever matched to a session.
enum TCPPeer {
    static func identify(_ fd: Int32, listener: TCPListenerID) -> (SessionTable.Session, pid_t)? { nil }
}

/// One listener per TCP record, opened with its first session. Filled in with the TCP listener.
enum TCPListeners {
    static func ensure(id: String, policy: SecretPolicy, profile: ProxyProfile) throws -> UInt16 {
        throw CLIError("\(profile.name) has no TCP listener yet")
    }
}
