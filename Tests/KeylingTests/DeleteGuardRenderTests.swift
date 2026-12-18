import AppKit
import XCTest
@testable import Keyling

/// Draws the delete-guard alert at its real size, dark and light, on invented facts. It is laid out
/// in an invisible window and never run, so no popup appears and no command is previewed (only the
/// answer test runs real alerts, for a moment each):
///
///     KEYLING_RENDER=1 KEYLING_RENDER_DIR=/tmp/k swift test --filter DeleteGuardRenderTests
@MainActor
final class DeleteGuardRenderTests: XCTestCase {
    private let home = "/Users/me"

    private func folder() throws -> URL {
        let env = ProcessInfo.processInfo.environment
        guard env["KEYLING_RENDER"] == "1", let path = env["KEYLING_RENDER_DIR"] else { throw XCTSkip("set KEYLING_RENDER=1 and KEYLING_RENDER_DIR") }
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        _ = NSApplication.shared
        return url
    }

    private func facts(_ path: String, dir: Bool = true, bytes: Int64, files: Int, repos: Int = 0, dirty: Int = 0,
                       unpushed: Int = 0, cwd: String = "/Users/me/workspace/keyling") -> DeleteGuard.Facts {
        var f = DeleteGuard.Facts(path: path, exists: true, isDirectory: dir, bytes: bytes, files: files)
        f.repos = repos
        f.dirtyRepos = dirty
        f.unpushedRepos = unpushed
        f.warning = DeleteGuard.warning(for: path, home: home, cwd: cwd)
        return f
    }

    private var cases: [(String, DeleteGuard.Ask)] {
        let w = home + "/workspace"
        var normal = DeleteGuard.ask(facts: [facts(w + "/.worktrees/upgrade-stack-2026", bytes: 3_300_000_000, files: 21_958, repos: 1, dirty: 1)],
                                     extra: 0, home: home)
        normal.asker = "Claude Code in ~/workspace/keyling"
        let many = DeleteGuard.ask(facts: (1...8).map { facts(w + "/my-app/build/cache-\($0)", bytes: Int64(900_000_000 / $0), files: 400 * $0) },
                                   extra: 3, home: home)
        let long = DeleteGuard.ask(facts: [facts(w + "/my-app/android/app/build/intermediates/merged_native_libs/release/mergeReleaseNativeLibs/out/lib/arm64-v8a/libreactnativejni_with_a_rather_long_name.so",
                                                 dir: false, bytes: 48_000_000, files: 1)], extra: 0, home: home)
        var notInGit = DeleteGuard.ask(facts: [
            facts(w, bytes: 41_200_000_000, files: 612_331, repos: 14, dirty: 3, unpushed: 2, cwd: w + "/app"),
            facts(home + "/Documents/notes", bytes: 12_000_000, files: 88),
        ], extra: 0, home: home)
        notInGit.asker = "Claude Code in ~/workspace/app"
        let safety = DeleteGuard.protectedAsk(home + "/.claude/settings.json", home: home)
        let unlisted = DeleteGuard.Ask(title: "Claude wants to run a delete Keyling couldn't preview", body: "",
                                       closing: ["Keyling couldn't list what this command deletes. It runs in ~/workspace/app:\nfind . -name '*.orig' -delete",
                                                 DeleteGuard.footer],
                                       asker: "Claude Code in ~/workspace/app")
        return [("normal", normal), ("many", many), ("long-path", long), ("not-in-git", notInGit), ("safety-file", safety), ("unlisted", unlisted)]
    }

    /// Laid out in a real, invisible panel. The field's Metal pass does not reach cacheDisplay; the
    /// on-screen capture (FieldPopupCaptureTests) is the one to compare with the mockup.
    func testPopup() throws {
        let dir = try folder()
        for (name, ask) in cases {
            let session = DeleteGuard.popup(ask)
            session.panel.alphaValue = 0
            session.panel.orderFrontRegardless()
            session.model.presence = .shown
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            let view = try XCTUnwrap(session.panel.contentView)
            view.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: dir.appendingPathComponent("delete-guard-\(name).png"))
            session.panel.orderOut(nil)
        }
    }

    func testThePopupListsWhatTheBodySays() {
        let many = DeleteGuard.ask(facts: (1...8).map { facts("/Users/me/workspace/c\($0)", bytes: 1_000_000, files: 2, repos: 1, dirty: 1) },
                                   extra: 0, home: home)
        XCTAssertEqual(many.items.count, 6)
        XCTAssertEqual(many.more, "And 2 more, 2 MB together.")
        XCTAssertTrue(many.body.contains("• And 2 more, 2 MB together.\n\n" + DeleteGuard.footer))
        XCTAssertEqual(many.items[0].path, "~/workspace/c1")
        XCTAssertEqual(many.items[0].risks, ["1 with unsaved changes"])
        let safety = DeleteGuard.protectedAsk("/Users/me/.claude/settings.json", home: home)
        XCTAssertEqual(safety.body, "“settings.json” in ~/.claude.\n\nThis file can switch off the protection that stops Claude from deleting your files, or run commands outside it later.\n\nApprove only if you asked Claude to change this file.")
    }

    /// The safety lives in the keys: Return and Esc refuse, nothing approves.
    func testDefaultButtonRefuses() {
        _ = NSApplication.shared
        let session = DeleteGuard.popup(DeleteGuard.protectedAsk("/Users/me/.claude/settings.json", home: home))
        XCTAssertEqual(session.buttonTitles, ["Don't Change", "Approve…"])
        XCTAssertEqual(DeletePanelKeys.answer(forKeyCode: 36), .refuse)
        XCTAssertEqual(DeletePanelKeys.answer(forKeyCode: 53), .refuse)
    }

    private func key(_ code: UInt16, in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                         context: nil, characters: code == 53 ? "\u{1b}" : "\r", charactersIgnoringModifiers: code == 53 ? "\u{1b}" : "\r",
                         isARepeat: false, keyCode: code)
    }

    /// The field's reaction must not change the answer: each way of answering ends the real modal
    /// loop with the code the stock alert gave, and the first answer counts.
    func testEachAnswerEndsThePopupWithTheStockCode() throws {
        _ = NSApplication.shared
        let answers: [(String, NSApplication.ModalResponse, (DeleteGuardSession) -> Void)] = [
            ("refuse", .alertFirstButtonReturn, { $0.press(.refuse) }),
            ("approve", .alertSecondButtonReturn, { $0.press(.approve) }),
            ("approve, then refuse", .alertSecondButtonReturn, { $0.press(.approve); $0.press(.refuse) }),
            ("refuse, then approve", .alertFirstButtonReturn, { $0.press(.refuse); $0.press(.approve) }),
            ("approve, then Esc", .alertSecondButtonReturn, { s in s.press(.approve); s.handleKey(53) }),
            // A test process can't make the panel key, so the keys go in the way the key window passes them.
            ("return", .alertFirstButtonReturn, { s in _ = self.key(36, in: s.panel).map(s.panel.performKeyEquivalent) }),
            ("enter", .alertFirstButtonReturn, { s in s.handleKey(76) }),
            ("esc", .alertFirstButtonReturn, { s in _ = self.key(53, in: s.panel).map(s.panel.keyDown) }),
            ("space and tab do nothing, then Esc", .alertFirstButtonReturn, { s in s.handleKey(49); s.handleKey(48); s.handleKey(53) }),
            ("close", .alertFirstButtonReturn, { $0.panel.close() }),
        ]
        for (name, expected, answer) in answers {
            let session = DeleteGuard.popup(DeleteGuard.protectedAsk("/Users/me/.claude/settings.json", home: home))
            let press = Timer(timeInterval: 0.2, repeats: false) { _ in MainActor.assumeIsolated { answer(session) } }
            let giveUp = Timer(timeInterval: 8, repeats: false) { _ in NSApp.abortModal() }
            RunLoop.main.add(press, forMode: .modalPanel)
            RunLoop.main.add(giveUp, forMode: .modalPanel)
            let result = session.run()
            XCTAssertEqual(result.response, expected, name)
            XCTAssertEqual(result.touchID, .notAsked, name)
            giveUp.invalidate()
        }
    }

    /// Nobody answers: the panel fades and the loop ends with `.abort`, which the guard reads as no.
    func testTheTimeoutAborts() {
        _ = NSApplication.shared
        let session = DeleteGuard.popup(DeleteGuard.protectedAsk("/Users/me/.claude/settings.json", home: home))
        let giveUp = Timer(timeInterval: 8, repeats: false) { _ in NSApp.stopModal(withCode: .OK) }
        RunLoop.main.add(giveUp, forMode: .modalPanel)
        XCTAssertEqual(session.run(timeout: 0.3).response, .abort)
        giveUp.invalidate()
    }

    func testTheGitPopupRefusesWithoutSayingDelete() {
        _ = NSApplication.shared
        let change = GitSafetyChanges.Change(path: "/Users/me/app/.mcp.json", state: .changed, starts: [])
        let ask = GitSafetyChanges.ask([change], repo: "/Users/me/app", home: home)
        let session = DeleteGuard.popup(ask)
        XCTAssertEqual(session.buttonTitles, ["Don't Change", "Approve…"])
        XCTAssertFalse((ask.title + ask.body + ask.refuse).contains("Delete"))
    }
}
