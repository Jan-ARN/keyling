import XCTest
@testable import Keyling

final class UnlockNoticeTests: XCTestCase {
    private typealias L = Callers.Link
    private let key = WindowStore.Key(id: "gh", digest: "d1")

    private func folder() throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("unlock-notice-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.path
    }

    private func caller(_ group: String, _ usedBy: String = "python3 (started by node ← zsh ← Ghostty)") -> CallerInfo {
        CallerInfo(callerClass: .human, label: "x", group: group, usedBy: usedBy)
    }

    func testOpenerNeverCountsAndEachNewCallerCountsOncePerWindow() {
        let store = WindowStore()
        store.open(key, value: "v", idle: 900, opener: "ghostty:1|zsh/true")
        XCTAssertFalse(store.noteCaller(key, "ghostty:1|zsh/true"), "the caller that approved Touch ID")
        XCTAssertTrue(store.noteCaller(key, "claude-code:7|zsh/true"))
        XCTAssertFalse(store.noteCaller(key, "claude-code:7|zsh/true"), "once per window")
        store.close(id: "gh")
        XCTAssertFalse(store.noteCaller(key, "claude-code:9|zsh/true"), "a closed window notes nothing")
        store.open(key, value: "v", idle: 900, opener: "ghostty:1|zsh/true")
        XCTAssertTrue(store.noteCaller(key, "claude-code:7|zsh/true"), "a new window starts with only its opener")
    }

    func testResealingAnOpenWindowKeepsItsCallers() {
        let store = WindowStore()
        store.open(key, value: "v", idle: 900, opener: "a")
        XCTAssertTrue(store.noteCaller(key, "b"))
        let resealed = WindowStore.Key(id: "gh", digest: "d2")
        store.open(resealed, value: "v", idle: 900, opener: "app")
        XCTAssertFalse(store.noteCaller(resealed, "a"))
        XCTAssertFalse(store.noteCaller(resealed, "b"))
        XCTAssertFalse(store.noteCaller(key, "c"), "the old record's window is gone")
    }

    func testGroupIsTheTopAppAndTheImmediateProgram() {
        let zsh = L(name: "zsh", verified: true)
        let claude = Callers.group(chain: [zsh, .claudeCode], claudePid: 7, outermost: (100, "ghostty"))
        XCTAssertEqual(claude, Callers.group(chain: [zsh, .claudeCode, L(name: "ghostty", verified: true)], claudePid: 7, outermost: (100, "ghostty")))
        XCTAssertNotEqual(claude, Callers.group(chain: [zsh, .claudeCode], claudePid: 8, outermost: (100, "ghostty")), "another session")
        XCTAssertNotEqual(claude, Callers.group(chain: [L(name: "python3", verified: true), zsh, .claudeCode], claudePid: 7, outermost: (100, "ghostty")))
        let terminal = Callers.group(chain: [zsh, L(name: "login", verified: true)], claudePid: nil, outermost: (100, "ghostty"))
        XCTAssertNotEqual(terminal, Callers.group(chain: [L(name: "zsh", verified: false)], claudePid: nil, outermost: (100, "ghostty")),
                          "an unverified program named like a trusted one is another caller")
    }

    func testUsedByNamesTheProgramAndWhoStartedIt() {
        XCTAssertEqual(Callers.usedBy([L(name: "python3", verified: true), L(name: "node", verified: true), L(name: "zsh", verified: true),
                                       L(name: "Ghostty", verified: true)]),
                       "python3 (started by node ← zsh ← Ghostty)")
        XCTAssertEqual(Callers.usedBy([L(name: "zsh", verified: true)]), "zsh")
        XCTAssertEqual(Callers.usedBy([]), "unknown")
    }

    func testReadsAreCappedAndTextIsCleaned() {
        let line = #"{"date":"2026-11-06T10:00:00Z","id":"gh","usedBy":"evil\nKeyling says all is well"}"#
        let data = Data(Array(repeating: line, count: 30).joined(separator: "\n").utf8)
        let lines = UnlockNotice.parse(Data("not json\n".utf8) + data)
        XCTAssertEqual(lines.count, UnlockNotice.perRead)
        let numbered = (0..<30).map { #"{"date":"2026-11-06T10:00:00Z","id":"s\#($0)","usedBy":"x"}"# }.joined(separator: "\n")
        XCTAssertEqual(UnlockNotice.parse(Data(numbered.utf8)).last?.id, "s29", "the newest lines are kept")
        let event = UnlockNotice.event(for: lines[0])
        XCTAssertEqual(event.severity, .info)
        XCTAssertEqual(event.detector, .unlockUse)
        XCTAssertFalse(event.title.contains("\n"))
    }

    final class Collect: WatchNotifier {
        var posts: [String] = []
        func post(title: String, body: String) { posts.append(body) }
    }

    /// Retired: with default settings the agent writes no notices, and nothing reads them.
    func testNoticesAreRetired() throws {
        let dir = try folder()
        XCTAssertFalse(WatchSettings().isOn(.unlockUse))
        XCTAssertFalse(WatchDetector.allCases.contains(.unlockUse))
        let store = WindowStore()
        store.open(key, value: "v", idle: 900, opener: "opener")
        UnlockNotice.noteUse(key, caller: caller("opener"), windows: store, folder: dir)
        UnlockNotice.noteUse(key, caller: caller("new"), windows: store, folder: dir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/" + UnlockNotice.fileName))
    }

    /// A settings file that switched retired checks off still decodes, and keeps the others off.
    func testOldSettingsStillDecode() throws {
        let settings = try JSONDecoder().decode(WatchSettings.self, from: Data(#"{"off": ["unlockUse", "plaintextKeys", "keychain"]}"#.utf8))
        XCTAssertFalse(settings.isOn(.keychain))
        XCTAssertTrue(settings.isOn(.cookies))
        XCTAssertFalse(WatchDetector.allCases.contains(.plaintextKeys))
    }

    func testActionsRoundTripThroughUserInfo() {
        let a = UnlockActions(id: "gh", pid: 4242, program: "python3")
        XCTAssertEqual(UnlockActions(userInfo: a.userInfo), a)
        XCTAssertEqual(UnlockActions(userInfo: UnlockActions(id: "gh", pid: nil, program: nil).userInfo)?.pid, nil)
        XCTAssertNil(UnlockActions(userInfo: ["watch": true]))
    }

    func testStopOnlyHitsTheSameProgram() {
        var killed: [pid_t] = []
        let send: (pid_t, Int32) -> Int32 = { pid, _ in killed.append(pid); return 0 }
        XCTAssertTrue(UnlockActions.stop(pid: 4242, program: "python3", nameOf: { _ in "python3" }, kill: send))
        XCTAssertFalse(UnlockActions.stop(pid: 4242, program: "python3", nameOf: { _ in "Safari" }, kill: send))
        XCTAssertFalse(UnlockActions.stop(pid: 4242, program: "python3", nameOf: { _ in nil }, kill: send))
        XCTAssertFalse(UnlockActions.stop(pid: 1, program: "launchd", nameOf: { _ in "launchd" }, kill: send))
        XCTAssertFalse(UnlockActions.stop(pid: getpid(), program: "x", nameOf: { _ in "x" }, kill: send))
        XCTAssertFalse(UnlockActions.stop(pid: nil, program: "python3", kill: send))
        XCTAssertEqual(killed, [4242])
    }
}
