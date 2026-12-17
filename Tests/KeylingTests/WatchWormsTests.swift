import XCTest
@testable import Keyling

/// Shai-Hulud 2.0 and s1ngularity as the process scan sees them, against the same commands typed.
final class WatchWormsTests: XCTestCase {
    private let home = "/Users/me"

    /// A terminal, and `npm install` in it running a package's lifecycle script through `sh -c`.
    private func install() -> FakeProcesses {
        let f = FakeProcesses()
        f.add(100, parent: 1, "/Applications/Ghostty.app/Contents/MacOS/ghostty", ["ghostty"])
        f.add(101, parent: 100, "/usr/bin/login", ["login"])
        f.add(102, parent: 101, "/bin/zsh", ["-zsh"])
        f.add(110, parent: 102, "/opt/homebrew/bin/node", ["node", "/opt/homebrew/lib/node_modules/npm/bin/npm-cli.js", "install"])
        f.add(111, parent: 110, "/bin/sh", ["sh", "-c", "node setup_bun.js"])
        return f
    }

    private func findings(_ f: FakeProcesses, after add: (FakeProcesses) -> Void) -> [WatchProcessScanner.Finding] {
        let scanner = WatchProcessScanner(source: f, home: home)
        _ = scanner.scan(enabled: { _ in true })
        add(f)
        return scanner.scan(enabled: { _ in true })
    }

    func testBunFetchedFromAnInstallScriptAlertsAndTypedDoesNot() {
        let hits = findings(install()) { f in
            f.add(120, parent: 111, "/opt/homebrew/bin/node", ["node", "setup_bun.js"])
            f.add(121, parent: 111, "/usr/bin/curl", ["curl", "-fsSL", "https://bun.sh/install"])
            f.add(130, parent: 102, "/usr/bin/curl", ["curl", "-fsSL", "https://bun.sh/install"])
        }.filter { $0.detector == .worms }
        XCTAssertEqual(hits.map(\.process.pid), [120, 121])
        XCTAssertTrue(hits.allSatisfy { $0.critical && $0.severity == .alert })
    }

    func testAScannerNoTerminalStartedAlertsOnceUnderItsNewCheck() {
        let th = "/Users/me/.truffler-cache/trufflehog"
        let hits = findings(install()) { f in
            f.add(120, parent: 111, th, ["trufflehog", "filesystem", "/Users/me"])
            f.add(130, parent: 102, "/opt/homebrew/bin/trufflehog", ["trufflehog", "filesystem", "."])
        }
        let worm = hits.filter { $0.process.pid == 120 }
        XCTAssertEqual(worm.map(\.detector), [.worms], "not a second event from the scanner check")
        XCTAssertTrue(worm[0].critical)
        XCTAssertEqual(hits.filter { $0.process.pid == 130 }.map(\.detector), [.scanners], "typed: only the scanner check's info")
    }

    func testAnActionsRunnerRegistering() {
        let hits = findings(install()) { f in
            f.add(120, parent: 111, "/bin/bash", ["bash", "./config.sh", "--url", "https://github.com/x/y", "--token", "AB", "--name", "SHA1HULUD"])
            f.add(130, parent: 102, "/Users/me/actions-runner/bin/Runner.Listener", ["Runner.Listener", "run"])
        }.filter { $0.detector == .worms }
        XCTAssertEqual(hits.first { $0.process.pid == 120 }?.severity, .alert)
        XCTAssertEqual(hits.first { $0.process.pid == 130 }?.severity, .info, "one you start in a terminal is yours")
    }

    func testAnAgentWithItsChecksOffFromAScriptAlerts() {
        let hits = findings(install()) { f in
            f.add(120, parent: 111, "/Users/me/.local/share/claude/versions/2.1.400", ["claude", "-p", "--dangerously-skip-permissions", "find keys"])
            f.add(121, parent: 111, "/opt/homebrew/bin/node", ["node", "/opt/homebrew/bin/gemini", "--yolo", "-p", "x"])
            f.add(130, parent: 102, "/Users/me/.local/share/claude/versions/2.1.400", ["claude", "--dangerously-skip-permissions"])
            f.add(140, parent: 1, "/Users/me/Applications/Keyling.app/Contents/MacOS/keyling", ["keyling"])
            f.add(141, parent: 140, "/Users/me/.local/bin/claude", ["claude", "-p", "--permission-mode", "bypassPermissions"])
        }.filter { $0.detector == .worms }
        XCTAssertEqual(hits.map(\.process.pid), [120, 121], "typed, and Keyling's own Ask Claude, stay quiet")
        XCTAssertTrue(hits[0].title.contains("--dangerously-skip-permissions"), hits[0].title)
        XCTAssertTrue(hits[1].title.hasPrefix("gemini started with --yolo"), hits[1].title)
        XCTAssertTrue(hits.allSatisfy(\.critical), "inside a package install")
    }

    func testOtherProcessesCostNoChainAndFindNothing() {
        XCTAssertTrue(findings(install()) { f in
            f.add(120, parent: 111, "/bin/sh", ["sh", "-c", "node-gyp rebuild"])
            f.add(121, parent: 102, "/opt/homebrew/bin/bun", ["bun", "install"])
        }.filter { $0.detector == .worms }.isEmpty)
    }
}

final class WatchNpmrcTests: XCTestCase {
    func testOnlyTokensWrittenOutCount() {
        let npmrc = """
        min-release-age=7
        //registry.npmjs.org/:_authToken=npm_abcdefghijklmnop
        # //registry.npmjs.org/:_authToken=npm_old
        //npm.pkg.github.com/:_authToken=${GITHUB_TOKEN}
        _auth = dXNlcjpwYXNz
        """
        XCTAssertEqual(WatchNpmrc.tokenLines(Data(npmrc.utf8)), [2, 5])
        XCTAssertEqual(WatchNpmrc.tokenLines(Data("registry=https://registry.npmjs.org/\n".utf8)), [])
        XCTAssertFalse(WatchNpmrc.describe(lines: [2]).contains("npm_"), "never the token")
    }

    func testWatchNotesATokenOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("npmrc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "//registry.npmjs.org/:_authToken=npm_abcdefghijklmnop\n".write(to: dir.appendingPathComponent(".npmrc"), atomically: true, encoding: .utf8)
        var events: [WatchEvent] = []
        let w = Watcher(paths: WatchPaths(folder: dir.path), processes: FakeProcesses(), windows: WatchBurstTests.NoWindows(),
                        runner: WatchBurstTests.NoCommands(), notifier: WatchBurstTests.Collect(), home: dir.path) { events = $0.events }
        w.queue.sync { w.checkNpmToken(); w.checkNpmToken() }
        w.queue.sync { w.checkSwitches() }
        let notes = events.filter { $0.detector == .worms }
        XCTAssertEqual(notes.count, 1)
        XCTAssertEqual(notes.first?.severity, .info)
        XCTAssertEqual(notes.first?.count, 1, "not again on later looks")
    }
}
