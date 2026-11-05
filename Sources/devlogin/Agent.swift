import AppKit
import Foundation
import Security
import UserNotifications

/// The unlock window. A small background process keeps a secret in memory for the minutes Jan
/// chose after a fingerprint, so a burst of `gh` calls needs one touch, not one each.
///
/// - Talks over a Unix socket in a 0700 folder. Both ends check that the other side is DevLogin
///   by code signature (audit token), so no other program can read the cache or pose as it.
/// - Forgets everything when the window ends, when the Mac sleeps or the screen locks, and on
///   `devlogin lock`. Exits once nothing is unlocked.
enum Agent {
    static let command = "__agent"
    static let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/DevLogin", isDirectory: true)
    static let socketPath = folder.appendingPathComponent("agent.sock").path

    struct Request: Codable { var op: String; var id: String?; var value: String?; var seconds: Int?; var note: String? }
    struct Response: Codable {
        var ok: Bool; var value: String?; var error: String?; var ids: [String]?
        /// For `list`: when each window closes (seconds since 1970). Display only; older agents leave it out.
        var until: [String: Double]?
    }

    // MARK: Client (CLI side)

    /// The cached value, or nil when the window is closed or no agent runs.
    static func cached(_ id: String) -> String? {
        (try? send(Request(op: "get", id: id), startIfNeeded: false))?.value
    }

    /// Keeps `value` for `seconds`, starting the agent when needed.
    static func remember(_ id: String, value: String, seconds: Int, note: String) throws {
        let response = try send(Request(op: "put", id: id, value: value, seconds: seconds, note: note), startIfNeeded: true)
        if !response.ok { throw CLIError(response.error ?? "agent refused") }
    }

    static func lock() -> [String] {
        (try? send(Request(op: "lock"), startIfNeeded: false))?.ids ?? []
    }

    /// Unlocked ids with the time each window closes, when the agent reports it (nil for an older agent).
    static func unlockedWindows() -> [String: Date?] {
        guard let response = try? send(Request(op: "list"), startIfNeeded: false) else { return [:] }
        var windows: [String: Date?] = [:]
        for id in response.ids ?? [] {
            // updateValue, not subscript: assigning a nil Date? through the subscript would drop the id.
            windows.updateValue(response.until?[id].map(Date.init(timeIntervalSince1970:)), forKey: id)
        }
        return windows
    }

    private static func send(_ request: Request, startIfNeeded: Bool) throws -> Response {
        var fd = connectSocket()
        if fd < 0, startIfNeeded {
            try launch()
            for _ in 0..<60 where fd < 0 {
                usleep(50_000)
                fd = connectSocket()
            }
        }
        guard fd >= 0 else { throw CLIError("the Dev Login agent is not running") }
        defer { close(fd) }
        guard PeerCheck.isDevLogin(socket: fd) else { throw CLIError("the agent socket is not Dev Login; refusing to use it") }
        try writeLine(fd, JSONEncoder().encode(request))
        guard let line = readLine(fd) else { throw CLIError("no answer from the Dev Login agent") }
        return try JSONDecoder().decode(Response.self, from: line)
    }

    /// Starts the agent as a plain background process in its own session. Not through `open`:
    /// LaunchServices would then count it as the running app, and clicking Dev Login in the Dock
    /// or Launchpad would bring the windowless agent forward instead of opening the app.
    private static func launch() throws {
        let executable = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
            .resolvingSymlinksInPath().path
        guard executable.contains(".app/Contents/MacOS/") else { throw CLIError("the unlock window needs the installed DevLogin.app") }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for fd in Int32(0)...2 { posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", O_RDWR, 0) }
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup(executable), strdup(command), nil]
        let env: [UnsafeMutablePointer<CChar>?] = [strdup("PATH=/usr/bin:/bin"), strdup("HOME=\(NSHomeDirectory())"), nil]
        var pid: pid_t = 0
        let status = posix_spawn(&pid, executable, &actions, &attributes, argv, env)
        guard status == 0 else { throw CLIError("could not start the Dev Login agent: \(String(cString: strerror(status)))") }
    }

    private static func connectSocket() -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var addr = address()
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        if ok != 0 { close(fd); return -1 }
        return fd
    }

    // MARK: Server (agent side)

    private struct Entry { var value: String; var expires: Date }
    private static var entries: [String: Entry] = [:]
    private static let queue = DispatchQueue(label: "devlogin.agent")

    static func main() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        chmod(folder.path, 0o700)
        if connectSocket() >= 0 { exit(0) } // another agent already serves
        unlink(socketPath)
        let server = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = address()
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard server >= 0, bound == 0, listen(server, 8) == 0 else { exit(1) }
        chmod(socketPath, 0o600)

        let source = DispatchSource.makeReadSource(fileDescriptor: server, queue: queue)
        source.setEventHandler {
            let client = accept(server, nil, nil)
            if client >= 0 { handle(client) }
        }
        source.resume()

        let sweep = DispatchSource.makeTimerSource(queue: queue)
        sweep.schedule(deadline: .now() + 5, repeating: 5)
        sweep.setEventHandler {
            entries = entries.filter { $0.value.expires > Date() }
            if entries.isEmpty { shutdown(server) }
        }
        sweep.resume()

        let forget: (Notification) -> Void = { _ in queue.async { entries.removeAll(); shutdown(server) } }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil, using: forget)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: nil, using: forget)
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: nil, using: forget)

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
        RunLoop.main.run()
        exit(0)
    }

    private static func shutdown(_ server: Int32) {
        close(server)
        unlink(socketPath)
        exit(0)
    }

    private static func handle(_ fd: Int32) {
        defer { close(fd) }
        guard PeerCheck.isDevLogin(socket: fd), let line = readLine(fd),
              let request = try? JSONDecoder().decode(Request.self, from: line)
        else { return }
        var response = Response(ok: true)
        switch request.op {
        case "get":
            if let id = request.id, let entry = entries[id], entry.expires > Date() { response.value = entry.value }
        case "put":
            guard let id = request.id, let value = request.value, let seconds = request.seconds, seconds > 0 else {
                response = Response(ok: false, error: "bad put")
                break
            }
            entries[id] = Entry(value: value, expires: Date().addingTimeInterval(TimeInterval(seconds)))
            notify("\(id) unlocked for \(seconds / 60) min", body: request.note ?? "")
        case "list":
            let open = entries.filter { $0.value.expires > Date() }
            response.ids = open.keys.sorted()
            response.until = open.mapValues { $0.expires.timeIntervalSince1970 }
        case "lock":
            response.ids = entries.keys.sorted()
            entries.removeAll()
        default:
            response = Response(ok: false, error: "unknown op")
        }
        if let data = try? JSONEncoder().encode(response) { try? writeLine(fd, data) }
    }

    private static func notify(_ title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    // MARK: Socket helpers

    private static func address() -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = Array(socketPath.utf8CString)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, byte) in path.prefix(raw.count - 1).enumerated() { raw[i] = UInt8(bitPattern: byte) }
        }
        return addr
    }

    private static func writeLine(_ fd: Int32, _ data: Data) throws {
        var bytes = data
        bytes.append(0x0A)
        let written = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        if written != bytes.count { throw CLIError("socket write failed") }
    }

    private static func readLine(_ fd: Int32) -> Data? {
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var data = Data()
        var byte: UInt8 = 0
        while data.count < 1 << 16, read(fd, &byte, 1) == 1 {
            if byte == 0x0A { return data }
            data.append(byte)
        }
        return nil
    }
}

/// Checks that the process on the other end of a Unix socket is signed exactly like this one.
enum PeerCheck {
    private static let ownRequirement: SecRequirement? = {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess
        else { return nil }
        return requirement
    }()

    static func isDevLogin(socket fd: Int32) -> Bool {
        guard let requirement = ownRequirement else { return false }
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        let localPeerToken: Int32 = 0x006 // LOCAL_PEERTOKEN from <sys/un.h>
        guard getsockopt(fd, 0 /* SOL_LOCAL */, localPeerToken, &token, &length) == 0 else { return false }
        let tokenData = withUnsafeBytes(of: &token) { Data($0) }
        var guest: SecCode?
        let attributes = [kSecGuestAttributeAudit: tokenData] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess, let guest else { return false }
        return SecCodeCheckValidity(guest, [], requirement) == errSecSuccess
    }
}
