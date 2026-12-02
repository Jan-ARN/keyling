import SwiftUI
import XCTest
@testable import devlogin

/// The Disk space page with sample data, for a look by eye. Skipped unless KEYLING_RENDER_DIR names a folder.
@MainActor
final class DiskSpaceRenderTests: XCTestCase {
    static var sample: DiskSpaceModel {
        let day: TimeInterval = 86_400
        func item(_ group: DiskSpace.Group, _ title: String, _ place: String, _ gb: Double, _ verdict: DiskSpace.Verdict,
                  _ reasons: [String], _ removal: DiskSpace.Removal, days: Double? = nil) -> DiskSpace.Item {
            DiskSpace.Item(group: group, title: title, place: place, path: "/sample/\(group.rawValue)/\(title)/\(place)",
                           bytes: Int64(gb * 1_000_000_000), verdict: verdict, reasons: reasons, removal: removal,
                           lastUsed: days.map { Date().addingTimeInterval(-$0 * day) })
        }
        let wt = DiskSpace.Removal.worktree(main: "/m", admin: "/m/.git/worktrees/x")
        return DiskSpaceModel(preview: [
            item(.worktrees, "my-app-fix-42", "worktree of my-app · ~/workspace/my-app-fix-42", 1.9, .safe,
                 ["Nothing in it is missing from git.", "Branch “fix/42-login-button-polish” is merged into master."], wt, days: 6),
            item(.worktrees, "my-app-dark-mode", "worktree of my-app · ~/workspace/my-app-dark-mode", 0.8, .check,
                 ["37 changed files not committed: “src/components/A2UI/A2UIMessageContent.tsx”, “src/stores/chat.ts”, “en.ts” and 34 more."], wt, days: 0.2),
            item(.worktrees, "web-app-spike", "worktree of web-app · ~/workspace/web-app-spike", 2.4, .keep,
                 ["In use right now by a Claude Code session."], wt, days: 0.01),
            item(.buildOutput, "src-tauri/target", "in pitlane", 3.67, .safe, ["cargo build brings it back."], .delete, days: 1),
            item(.buildOutput, "node_modules", "in pitlane", 0.21, .safe, ["npm ci brings it back."], .delete, days: 1),
            item(.caches, "uv", "~/.cache", 3.48, .safe, ["A cache folder: the tool that made it fills it again."], .delete, days: 12),
            item(.caches, "Gradle caches", "~/.gradle/caches", 1.05, .safe, ["Gradle downloads and rebuilds them on the next Android build."], .delete, days: 3),
            item(.claudeTemp, "workspace", "session c13d318e", 5.05, .check, ["Used in the last 3 days: the session may still need it."], .trash, days: 0.7),
            item(.kept, "Android emulators", "~/.android/avd", 14.38, .info, ["Your only Android test device. Remove unused ones in Android Studio's Device Manager."], .none),
            item(.kept, "Xcode archives", "~/Library/Developer/Xcode/Archives", 1.29, .info, ["Needed to read crash reports of builds you shipped."], .none),
        ], free: (60_100_000_000, 245_100_000_000))
    }

    func testPage() throws {
        guard let path = ProcessInfo.processInfo.environment["KEYLING_RENDER_DIR"] else { throw XCTSkip("set KEYLING_RENDER_DIR") }
        let dir = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let view = DiskSpaceView(model: Self.sample, toast: { _ in })
            .background(Theme.background)
            .tint(Theme.accent)
            .preferredColorScheme(.dark)
        for (label, size) in [("narrow", CGSize(width: 590, height: 2100)), ("wide", CGSize(width: 900, height: 2100))] {
            let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -20000, y: -20000), size: size),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = NSHostingView(rootView: view)
            window.setContentSize(size)
            window.alphaValue = 0
            window.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            let content = try XCTUnwrap(window.contentView)
            let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("disk-space-\(label).png"))
            window.orderOut(nil)
            window.close()
        }
    }
}
