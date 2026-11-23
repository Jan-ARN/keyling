@testable import devlogin
import XCTest

/// Made-up keys built at run time, so this file itself never looks like it holds one.
private let fakePostHog = "phx_" + "Q7mZr2Lk9VtB4nWc8XyHd3Fp6JsA1uGe5ToRiK0q"
private let fakeGitHub = "ghp_" + "a1B2c3D4e5F6g7H8i9J0k1L2m3N4o5P6q7R8"

final class KeyScanTests: XCTestCase {
    func testParseKeepsWhereAndFingerprintOnly() throws {
        let line = """
        {"SourceMetadata":{"Data":{"Filesystem":{"file":"/Users/me/.claude/history.jsonl","line":42}}},"DetectorName":"PostHog","Verified":false,"Raw":"\(fakePostHog)","Redacted":""}
        """
        let hit = try XCTUnwrap(KeyScan.parse(Data(line.utf8)))
        XCTAssertEqual(hit.finding, KeyScan.Finding(detector: "PostHog", file: "/Users/me/.claude/history.jsonl", line: 42,
                                                    fingerprint: String(FillTools.sha256(fakePostHog).prefix(8))))
        // What is saved and shown never holds the key.
        let saved = String(decoding: try JSONEncoder().encode(KeyScan.report([hit])), as: UTF8.self)
        XCTAssertFalse(saved.contains(fakePostHog))
        XCTAssertNil(KeyScan.parse(Data(#"{"level":"info","msg":"finished scanning"}"#.utf8)))
        // Shapeless matches offline are noise.
        let box = line.replacingOccurrences(of: #""DetectorName":"PostHog""#, with: #""DetectorName":"Box""#)
        XCTAssertNil(KeyScan.parse(Data(box.utf8)))
        XCTAssertTrue(KeyScan.isRelevant(detector: "NpmToken", raw: "npm_" + "abc"))
        XCTAssertFalse(KeyScan.isRelevant(detector: "NpmToken", raw: "6f1c2b8e-0d1a-4c55-9e2b-3a1d5c7e9f00"))
        XCTAssertNil(KeyScan.parse(Data("not json".utf8)))
        // Every Google API key looks like this, public ones included.
        XCTAssertFalse(KeyScan.isRelevant(detector: "GoogleGeminiAPIKey", raw: "AIza" + "x"))
    }

    func testArgumentsStayOffline() {
        let args = KeyScan.arguments(roots: ["/Users/me/.claude"], excludeFile: "/t/ex", includeFile: nil)
        XCTAssertTrue(args.contains("--no-verification"))
        XCTAssertTrue(args.contains("--no-update"))
        XCTAssertEqual(args.first, "filesystem")
    }

    func testReplacementKeepsLengthAndPrefix() {
        let r = String(decoding: KeyScan.replacement(for: Data(fakePostHog.utf8)), as: UTF8.self)
        XCTAssertEqual(r.count, fakePostHog.count)
        XCTAssertTrue(r.hasPrefix("phx_REDACTED"))
    }

    func testRedactOverwritesInPlaceWithoutChangingTheFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("keyscan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("chat.jsonl").path
        let text = #"{"display":"key \#(fakePostHog) ok"}"# + "\n" + #"{"display":"again \#(fakePostHog) and \#(fakeGitHub)"}"# + "\n"
        try text.write(toFile: file, atomically: true, encoding: .utf8)
        let inode = try FileManager.default.attributesOfItem(atPath: file)[.systemFileNumber] as? Int
        let n = try KeyScan.redact(file: file, raws: [Data(fakePostHog.utf8), Data(fakeGitHub.utf8)])
        XCTAssertEqual(n, 3)
        let after = try String(contentsOfFile: file, encoding: .utf8)
        XCTAssertFalse(after.contains(fakePostHog))
        XCTAssertFalse(after.contains(fakeGitHub))
        XCTAssertEqual(after.utf8.count, text.utf8.count)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file)[.systemFileNumber] as? Int, inode)
        for line in after.split(separator: "\n") { XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(line.utf8))) }
    }

    func testOnlyClaudeHistoryIsRedacted() {
        let home = "/Users/me"
        XCTAssertTrue(KeyScan.isClaudeHistory("/Users/me/.claude/history.jsonl", home: home))
        XCTAssertTrue(KeyScan.isClaudeHistory("/Users/me/.claude/projects/-Users-me-workspace-x/a.jsonl", home: home))
        XCTAssertFalse(KeyScan.isClaudeHistory("/Users/me/.claude.json", home: home))
        XCTAssertFalse(KeyScan.isClaudeHistory("/Users/me/.claude/settings.json", home: home))
        XCTAssertFalse(KeyScan.isClaudeHistory("/Users/me/workspace/web-app/.env", home: home))
        XCTAssertFalse(KeyScan.isClaudeHistory("/Users/me/Downloads/keys.txt", home: home))
    }

    func testReportGroupsByKey() {
        let a = KeyScan.Finding(detector: "PostHog", file: "/a", line: 1, fingerprint: "11111111")
        let b = KeyScan.Finding(detector: "PostHog", file: "/b", line: 9, fingerprint: "11111111")
        let c = KeyScan.Finding(detector: "Github", file: "/c", line: 3, fingerprint: "22222222")
        let keys = KeyScan.Report(date: Date(), findings: [a, c, b]).keys
        XCTAssertEqual(keys.map(\.fingerprint), ["11111111", "22222222"])
        XCTAssertEqual(keys[0].places, [a, b])
    }
}

final class KeyScanWatchTests: XCTestCase {
    struct Silent: WatchNotifier { func post(title: String, body: String) {} }

    func testOnlyNewKeysAlert() {
        let watcher = Watcher(paths: WatchPaths(folder: "/nonexistent"), notifier: Silent(), home: "/Users/me") { _ in }
        let old = KeyScan.Report(date: Date(), findings: [.init(detector: "PostHog", file: "/Users/me/.claude/history.jsonl", line: 4, fingerprint: "aaaaaaaa")])
        let new = KeyScan.Report(date: Date(), findings: old.findings + [
            .init(detector: "Github", file: "/Users/me/Downloads/notes.txt", line: 2, fingerprint: "bbbbbbbb"),
            .init(detector: "Github", file: "/Users/me/.zsh_history", line: 7, fingerprint: "bbbbbbbb"),
        ])
        let events = watcher.keyEvents(new: new, old: old)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].title, "Github key saved in plain text")
        XCTAssertTrue(events[0].detail.hasPrefix("In ~/Downloads/notes.txt, line 2, and 1 other place"))
        // Two new keys at once: one summary alert, not two.
        let both = watcher.keyEvents(new: new, old: nil)
        XCTAssertEqual(both.count, 1)
        XCTAssertEqual(both[0].title, "2 new keys saved in plain text")
        XCTAssertTrue(both[0].detail.hasPrefix("Github, PostHog, in "), both[0].detail)
        XCTAssertTrue(both[0].detail.contains("and 2 other files"), both[0].detail)
    }
}

final class PromptGuardTests: XCTestCase {
    func testFindsRealKeyShapes() {
        XCTAssertEqual(PromptGuard.keys(in: "use this \(fakePostHog) please"), ["PostHog personal API key"])
        XCTAssertEqual(PromptGuard.keys(in: "token: \(fakeGitHub)"), ["GitHub token"])
        XCTAssertEqual(PromptGuard.keys(in: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3Blbn..."), ["private key"])
        XCTAssertEqual(PromptGuard.keys(in: "\(fakeGitHub) and \(fakePostHog)").count, 2)
    }

    func testLeavesProseCodeAndFakesAlone() {
        XCTAssertEqual(PromptGuard.keys(in: "why does phx_ not work, and what is a ghp_ token?"), [])
        XCTAssertEqual(PromptGuard.keys(in: "phx_REDACTEDxxxxxxxxxxxxxxxxxxxxxxxxxxxx"), [])
        XCTAssertEqual(PromptGuard.keys(in: "AKIAIOSFODNN7EXAMPLE"), [])
        XCTAssertEqual(PromptGuard.keys(in: "ghp_" + String(repeating: "0", count: 36)), [])
        XCTAssertEqual(PromptGuard.keys(in: "const regex = /ghp_[A-Za-z0-9]{36}/"), [])
    }

    func testMessageNeverEchoesTheKey() {
        let m = PromptGuard.message(for: PromptGuard.keys(in: fakePostHog))
        XCTAssertFalse(m.contains(fakePostHog))
        XCTAssertTrue(m.contains("PostHog personal API key"))
    }
}
