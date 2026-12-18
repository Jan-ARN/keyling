import Darwin
import XCTest
@testable import Keyling

final class ChildProcessTests: XCTestCase {
    func testCleanEnvironment() {
        let env = ReleaseProcess.environment(home: "/h", user: "demo", tmp: "/t/")
        XCTAssertEqual(Set(env.keys), ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "TERM", "PATH"])
        XCTAssertEqual(env["TERM"], "dumb")
        XCTAssertFalse(env.keys.contains { $0.hasPrefix("KEYLING_") || $0.hasPrefix("DEVLOGIN_") || $0.hasPrefix("DYLD_") })
    }

    func testLineSplitter() {
        var s = LineSplitter()
        XCTAssertEqual(s.feed(Data("one\ntw".utf8)), ["one"])
        XCTAssertEqual(s.feed(Data("o\r\nthree\rfour".utf8)), ["two", "three"])
        // A character split across two reads stays whole.
        let euro = Array("€\n".utf8)
        XCTAssertEqual(s.feed(Data(euro.prefix(1))), [])
        XCTAssertEqual(s.feed(Data(euro.dropFirst())), ["four€"])
        XCTAssertEqual(s.feed(Data("\r\n".utf8)), [""])
        XCTAssertEqual(s.feed(Data("tail".utf8)), [])
        XCTAssertEqual(s.flush(), ["tail"])
        XCTAssertEqual(s.flush(), [])
    }

    // MARK: Process group

    /// A login shell that execs a script, as the updater's build runs; `-f` skips the rc files.
    /// SIGTERM to the group must reach the script's own trap.
    func testCancelReachesTheScriptsTrap() throws {
        // With a terminal, `zsh -i` in its own process group stops on SIGTTOU before printing; the app has none.
        let tty = open("/dev/tty", O_RDWR)
        if tty >= 0 { close(tty) }
        try XCTSkipIf(tty >= 0, "needs no controlling terminal: run it from CI or Keyling's session")
        let script = "trap 'print trapped; exit 0' TERM; print ready; while :; do sleep 0.1; done"
        let (lines, code) = try runAndStop(["/bin/zsh", "-f", "-i", "-c", #"exec "$@""#, "zsh", "/bin/zsh", "-c", script], grace: 3)
        XCTAssertTrue(lines.contains("trapped"), "\(lines)")
        XCTAssertEqual(code, 0)
    }

    func testCancelKillsWhatIgnoresTerm() throws {
        let script = "trap '' TERM; print ready; while :; do sleep 0.1; done"
        let (_, code) = try runAndStop(["/bin/zsh", "-f", "-c", script], grace: 0.5)
        XCTAssertEqual(code, 128 + SIGKILL)
    }

    func testOnlyGivenDescriptorsAndEnvironmentReachTheChild() throws {
        let dir = try tempDir()
        let p = ReleaseProcess()
        let done = expectation(description: "exit")
        var lines: [String] = []
        var exitCode: Int32 = -1
        // A descriptor Keyling holds open without close-on-exec must not reach the child.
        let held = open("/dev/null", O_RDONLY)
        defer { close(held) }
        try p.start(argv: ["/bin/sh", "-c", "pwd; env | sort; [ -e /dev/fd/\(held) ] && echo leaked || echo closed; echo err >&2"],
                    environment: ["PATH": "/usr/bin:/bin", "HOME": dir], directory: dir) { lines += $0 } onExit: { exitCode = $0; done.fulfill() }
        wait(for: [done], timeout: 10)
        XCTAssertEqual(exitCode, 0)
        XCTAssertEqual(lines.first.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
                       URL(fileURLWithPath: dir).resolvingSymlinksInPath().path)
        XCTAssertTrue(lines.contains("closed"), "\(lines)")
        XCTAssertTrue(lines.contains("err"))
        XCTAssertFalse(lines.contains { $0.hasPrefix("KEYLING_") || $0.hasPrefix("DEVLOGIN_") })
    }

    private func runAndStop(_ argv: [String], grace: TimeInterval) throws -> ([String], Int32) {
        let p = ReleaseProcess()
        let ready = expectation(description: "ready")
        let done = expectation(description: "exit")
        var lines: [String] = []
        var code: Int32 = -1
        var sawReady = false
        try p.start(argv: argv, environment: ["PATH": "/usr/bin:/bin", "HOME": NSTemporaryDirectory()], directory: "/") { new in
            lines += new
            if !sawReady, new.contains("ready") { sawReady = true; ready.fulfill() }
        } onExit: { code = $0; done.fulfill() }
        wait(for: [ready], timeout: 10)
        let t = Date()
        p.terminate(grace: grace)
        wait(for: [done], timeout: grace + 5)
        XCTAssertLessThan(Date().timeIntervalSince(t), grace + 2)
        return (lines, code)
    }

    private func tempDir() throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("keyling-release-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return URL(fileURLWithPath: url.path).resolvingSymlinksInPath().path
    }
}
