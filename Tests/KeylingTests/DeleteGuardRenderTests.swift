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

    /// Off screen the alert's glass has nothing behind it: put it on the window colour it shows over.
    private func onBackground(_ rep: NSBitmapImageRep, dark: Bool) throws -> NSBitmapImageRep {
        let out = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        out.size = rep.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        (dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.96, alpha: 1)).setFill()
        NSRect(origin: .zero, size: rep.size).fill()
        rep.draw(in: NSRect(origin: .zero, size: rep.size), from: .zero, operation: .sourceOver, fraction: 1,
                 respectFlipped: false, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        return out
    }

    func testPopup() throws {
        let dir = try folder()
        DeleteGuardPopup.still = 0.7
        defer { DeleteGuardPopup.still = nil }
        for (name, ask) in cases {
            for dark in [true, false] {
                let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let previous = NSApp.appearance
                NSApp.appearance = appearance
                defer { NSApp.appearance = previous }
                let alert = DeleteGuard.popup(ask)
                alert.window.appearance = appearance
                alert.layout()
                let frame = try XCTUnwrap(alert.window.contentView?.superview ?? alert.window.contentView)
                frame.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                let rep = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
                frame.cacheDisplay(in: frame.bounds, to: rep)
                try XCTUnwrap(onBackground(rep, dark: dark).representation(using: .png, properties: [:]))
                    .write(to: dir.appendingPathComponent("delete-guard-\(name)-\(dark ? "dark" : "light").png"))
                alert.window.close()
            }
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

    /// The safety lives in the buttons: the refusal first with Return, Approve with no key at all.
    func testDefaultButtonRefuses() {
        _ = NSApplication.shared
        let alert = DeleteGuard.popup(DeleteGuard.protectedAsk("/Users/me/.claude/settings.json", home: home))
        alert.layout()
        XCTAssertEqual(alert.buttons.map(\.title), ["Don't Change", "Approve…"])
        XCTAssertEqual(alert.buttons[0].keyEquivalent, "\r")
        XCTAssertEqual(alert.buttons[1].keyEquivalent, "")
        XCTAssertEqual(alert.window.defaultButtonCell?.title, "Don't Change")
    }

    /// The field's reaction must not change the answer: each way of answering ends the real modal
    /// loop with the code the stock alert gives, and the first answer counts.
    func testEachAnswerEndsThePopupWithTheStockCode() throws {
        _ = NSApplication.shared
        let answers: [(String, NSApplication.ModalResponse, (NSAlert) -> Void)] = [
            ("refuse", .alertFirstButtonReturn, { $0.buttons[0].performClick(nil) }),
            ("approve", .alertSecondButtonReturn, { $0.buttons[1].performClick(nil) }),
            ("approve, then refuse", .alertSecondButtonReturn, { $0.buttons[1].performClick(nil); $0.buttons[0].performClick(nil) }),
            // A test process can't make the alert key, so Return is pressed the way the key window presses it.
            ("return", .alertFirstButtonReturn, { $0.window.defaultButtonCell?.performClick(nil) }),
        ]
        for (name, expected, answer) in answers {
            let alert = DeleteGuard.popup(DeleteGuard.protectedAsk("/Users/me/.claude/settings.json", home: home))
            let press = Timer(timeInterval: 0.2, repeats: false) { _ in answer(alert) }
            let giveUp = Timer(timeInterval: 5, repeats: false) { _ in NSApp.abortModal() }
            RunLoop.main.add(press, forMode: .modalPanel)
            RunLoop.main.add(giveUp, forMode: .modalPanel)
            XCTAssertEqual(alert.runModal(), expected, name)
            giveUp.invalidate()
            alert.window.close()
        }
    }

    func testTheGitPopupRefusesWithoutSayingDelete() {
        _ = NSApplication.shared
        let change = GitSafetyChanges.Change(path: "/Users/me/app/.mcp.json", state: .changed, starts: [])
        let ask = GitSafetyChanges.ask([change], repo: "/Users/me/app", home: home)
        let alert = DeleteGuard.popup(ask)
        alert.layout()
        XCTAssertEqual(alert.buttons.map(\.title), ["Don't Change", "Approve…"])
        XCTAssertEqual(alert.window.defaultButtonCell?.title, "Don't Change")
        XCTAssertFalse((ask.title + ask.body + ask.refuse).contains("Delete"))
    }
}
