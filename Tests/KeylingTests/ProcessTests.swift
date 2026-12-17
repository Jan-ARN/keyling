import Darwin
import XCTest
@testable import Keyling

/// Kernel-backed checks: peer identity over a real socket, and exec tracking with kqueue.
final class ProcessTests: XCTestCase {
    private func spawn(_ path: String, _ args: [String]) throws -> pid_t {
        var pid: pid_t = 0
        let argv = ([path] + args).map { strdup($0) } + [nil]
        let status = posix_spawn(&pid, path, nil, nil, argv, environ)
        guard status == 0 else { throw CLIError("spawn failed") }
        return pid
    }

    private func reap(_ pid: pid_t) {
        kill(pid, SIGKILL)
        var status: Int32 = 0
        waitpid(pid, &status, 0)
    }

    private func session(_ pid: pid_t) -> SessionTable.Session {
        SessionTable.Session(pid: pid, id: "gh", digest: "d", capability: "c", noPrompt: false,
                             caller: CallerInfo(callerClass: .human, label: "test"), grantee: Grantee(callerClass: .human, pid: 1, started: 1),
                             policy: SecretPolicy(id: "gh", requestedPath: "/x", binary: "/x", binarySHA256: "", envVar: "GH_TOKEN", windowSeconds: 900),
                             record: SecretRecord(policy: Data(), enclaveKey: Data(), ephemeralPublicKey: Data(), sealed: Data()))
    }

    func testOneExecIsAcceptedAndPidversionIsPinned() throws {
        let pid = try spawn("/bin/sh", ["-c", "sleep 0.4; exec /bin/sleep 3"])
        defer { reap(pid) }
        let table = SessionTable()
        try table.open(session(pid))
        XCTAssertNil(table.authorize(pid: pid, pidversion: 1), "no connection before the exec")
        usleep(900_000)
        XCTAssertNotNil(table.authorize(pid: pid, pidversion: 7))
        XCTAssertNotNil(table.authorize(pid: pid, pidversion: 7))
        XCTAssertNil(table.authorize(pid: pid, pidversion: 8), "a different pidversion is another program")
    }

    func testSecondExecRevokes() throws {
        let pid = try spawn("/bin/sh", ["-c", "sleep 0.3; exec /bin/sh -c 'sleep 0.6; exec /bin/sleep 3'"])
        defer { reap(pid) }
        let table = SessionTable()
        try table.open(session(pid))
        usleep(600_000)
        XCTAssertNotNil(table.authorize(pid: pid, pidversion: 7))
        usleep(900_000)
        XCTAssertNil(table.authorize(pid: pid, pidversion: 7))
        XCTAssertTrue(table.isEmpty)
    }

    func testExitRevokes() throws {
        let pid = try spawn("/bin/sh", ["-c", "sleep 0.2; exec /bin/sleep 0.2"])
        let table = SessionTable()
        try table.open(session(pid))
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        table.drain(timeout: 0.2)
        XCTAssertTrue(table.isEmpty)
    }

    func testPeerIdentityAcceptsSelfAndRejectsCurl() throws {
        let dir = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                              appropriateFor: URL(fileURLWithPath: NSTemporaryDirectory()), create: true)
        let path = dir.appendingPathComponent("p.sock").path
        let server = try UnixSocket.listen(path)
        defer { close(server); try? FileManager.default.removeItem(at: dir) }
        guard let selfHash = CodeHash.ofSelf else { return XCTFail("no own cdhash") }
        let ownRequirement = CodeHash.requirement(cdhash: selfHash)

        let client = UnixSocket.connect(path)
        defer { close(client) }
        let accepted = accept(server, nil, nil)
        defer { close(accepted) }
        let me = try XCTUnwrap(PeerIdentity.of(socket: accepted))
        XCTAssertEqual(me.pid, getpid())
        XCTAssertTrue(me.satisfies(ownRequirement))

        let curl = try spawn("/usr/bin/curl", ["-s", "-m", "3", "--unix-socket", path, "http://localhost/"])
        defer { reap(curl) }
        let other = accept(server, nil, nil)
        defer { close(other) }
        let peer = try XCTUnwrap(PeerIdentity.of(socket: other))
        XCTAssertEqual(peer.pid, curl)
        XCTAssertTrue(peer.isIntact)
        XCTAssertFalse(peer.satisfies(ownRequirement))
        XCTAssertTrue(peer.satisfies(CodeHash.requirement(cdhash: try XCTUnwrap(CodeHash.ofFile("/usr/bin/curl")))))
    }
}

#if DEBUG
final class DebugUpstreamTests: XCTestCase {
    func testHarnessNeverFallsBackToRealGitHub() throws {
        XCTAssertThrowsError(try DebugSeams.upstreamTarget(nil, harness: true))
        XCTAssertThrowsError(try DebugSeams.upstreamTarget("http://127.0.0.1", harness: true))
        XCTAssertThrowsError(try DebugSeams.upstreamTarget("127.0.0.1:8123", harness: true))
        XCTAssertThrowsError(try DebugSeams.upstreamTarget("https://127.0.0.1:8123", harness: true))
        XCTAssertNil(try DebugSeams.upstreamTarget(nil, harness: false))
        let target = try XCTUnwrap(DebugSeams.upstreamTarget("http://127.0.0.1:8123", harness: true))
        XCTAssertEqual(target.host, "127.0.0.1")
        XCTAssertEqual(target.port, 8123)
    }
}
#endif

final class HomeTests: XCTestCase {
    func testHomeComesFromTheUserDatabase() {
        XCTAssertEqual(Home.path, String(cString: getpwuid(getuid())!.pointee.pw_dir))
        XCTAssertTrue(Home.temporary.path.hasPrefix("/var/folders/") || Home.temporary.path.hasPrefix("/private/var/folders/"))
        XCTAssertEqual(LoginKeychain.path, Home.path + "/Library/Keychains/login.keychain-db")
    }

    /// `CFFIXED_USER_HOME`, `HOME` and `TMPDIR` are set by the caller; trusted paths must not follow them.
    func testNoTrustedPathFollowsTheEnvironment() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/Keyling")
        let files = try FileManager.default.subpathsOfDirectory(atPath: sources.path)
            .filter { $0.hasSuffix(".swift") && ($0 as NSString).lastPathComponent != "AppUI.swift" }
        XCTAssertGreaterThan(files.count, 50, "the scan must reach the subfolders")
        for file in files {
            let text = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            for banned in ["homeDirectoryForCurrentUser", "NSHomeDirectory(", "NSTemporaryDirectory(", "urls(for:"] {
                XCTAssertFalse(text.contains(banned), "\(file) uses \(banned); use Home instead")
            }
        }
    }
}

final class CallerLabelTests: XCTestCase {
    func testUnsignedNamesAreMarkedAndClaudeCodeIsNeverTakenByName() {
        XCTAssertEqual(Callers.label("zsh", signed: true), "zsh")
        XCTAssertEqual(Callers.label("Terminal", signed: false), "“Terminal” (unverified)")
        XCTAssertEqual(Callers.label("Claude Code", signed: false), "“Claude Code” (unverified)")
        XCTAssertEqual(Callers.label("a\nb\u{202E}c", signed: false), "“a b c” (unverified)")
    }

    func testChainOfThisTestRunIsSignedAppleCodeAndFast() {
        let start = Date()
        let info = Callers.describe(pid: getpid())
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertFalse(info.label.isEmpty)
        XCTAssertLessThan(elapsed, 1.0, "\(info.label) took \(elapsed) s")
        print("caller chain: \(info.label) in \(Int(elapsed * 1000)) ms")
    }
}
