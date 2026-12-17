import AppKit
import SwiftUI
import XCTest
@testable import Keyling

/// The main window's pages drawn in a real window on screen and captured with screencapture, so
/// the living field's Metal shader is in the picture (an offscreen cacheDisplay may leave it out).
/// For comparing with the Living Field mockup; skipped unless KEYLING_SCREEN_DIR names a folder:
///
///     KEYLING_SCREEN_DIR=/tmp/k KEYLING_DEBUG_FAKE_TOKEN=1 KEYLING_DEBUG_SUPPORT_DIR=/tmp/k/support \
///       swift test --filter ScreenCaptureRenderTests
///
/// Without Screen Recording permission for the terminal it falls back to the window's cacheDisplay. KEYLING_SCREEN_ONLY=<name> captures one page,
/// KEYLING_SCREEN_WAIT=<seconds> how long the field runs first (default 2).
@MainActor
final class ScreenCaptureRenderTests: XCTestCase {
    /// The mockup's Home window, without its title bar inset.
    static let size = CGSize(width: 1080, height: 700)

    func testCapturePages() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["KEYLING_SCREEN_DIR"] else { throw XCTSkip("set KEYLING_SCREEN_DIR") }
        guard DebugSeams.harness, let support = DebugSeams.supportDir else { throw XCTSkip("set KEYLING_DEBUG_FAKE_TOKEN and KEYLING_DEBUG_SUPPORT_DIR") }
        let dir = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try RenderPagesTests.writeLogs(to: URL(fileURLWithPath: support))
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        let unlocked = Store(preview: RenderPagesTests.accounts, secrets: RenderPagesTests.secrets)
        let locked = Store(preview: RenderPagesTests.accounts, secrets: RenderPagesTests.secrets.map { var s = $0; s.unlocked = false; return s })
        var quiet = RenderPagesTests.snapshot
        quiet.events = quiet.events.map { var e = $0; e.seen = true; return e }
        let wait = Double(env["KEYLING_SCREEN_WAIT"] ?? "") ?? 2
        let pages: [(String, Store, Watcher.Snapshot, () -> AnyView)] = [
            ("home-unlocked", unlocked, quiet, { AnyView(ContentView(selection: nil)) }),
            ("home-locked", locked, quiet, { AnyView(ContentView(selection: nil)) }),
            ("watch", unlocked, quiet, { AnyView(ContentView(selection: ContentView.watchTag)) }),
            ("watch-alert", unlocked, RenderPagesTests.snapshot, { AnyView(ContentView(selection: ContentView.watchTag)) }),
            ("secret", unlocked, quiet, { AnyView(ContentView(selection: "secret:gh")) }),
            ("logins", unlocked, quiet, { AnyView(ContentView(selection: "dev-owner")) }),
        ] + Tool.tabOrder.map { tool in ("tool-\(tool.id)", unlocked, quiet, { AnyView(ContentView(selection: tool.tag)) }) }
        for (name, store, snapshot, view) in pages where env["KEYLING_SCREEN_ONLY"].map({ $0 == name }) ?? true {
            WatchCenter.shared.preview(snapshot)
            try Self.capture(view(), store: store, wait: wait, to: dir.appendingPathComponent("\(name).png"))
        }
    }

    static func capture(_ view: AnyView, store: Store, size: CGSize = size, wait: Double, to url: URL) throws {
        let root = view
            .environmentObject(store)
            .environment(\.appearsActive, true)
            .environment(\.assumesWindowVisible, true)
            .environment(\.windowFieldStill, LivingField.restingTime)
            .tint(Theme.accent)
            .preferredColorScheme(.dark)
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: 60, y: 60), size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        let host = NSHostingView(rootView: root)
        host.sizingOptions = [.minSize]
        window.contentView = host
        window.setContentSize(size)
        window.makeKeyAndOrderFront(nil)
        IdleCPUTests.spin(wait)
        let shot = Process()
        shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        shot.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", url.path]
        try shot.run()
        shot.waitUntilExit()
        if shot.terminationStatus != 0 {
            // No Screen Recording permission: the window's own drawing, from the same live window.
            print("screencapture failed (\(shot.terminationStatus)); \(url.lastPathComponent) comes from cacheDisplay")
            let frame = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
            let rep = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
            frame.cacheDisplay(in: frame.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        }
        window.orderOut(nil)
        window.close()
    }
}
