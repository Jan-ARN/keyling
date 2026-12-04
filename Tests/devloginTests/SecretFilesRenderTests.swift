import AppKit
import SwiftUI
import XCTest
@testable import devlogin

/// Settings > Secret files in dark and light, for a look by eye. Skipped unless KEYLING_RENDER=1.
@MainActor
final class SecretFilesRenderTests: XCTestCase {
    func testRender() throws {
        guard ProcessInfo.processInfo.environment["KEYLING_RENDER"] == "1" else { throw XCTSkip("set KEYLING_RENDER=1") }
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["KEYLING_RENDER_DIR"] ?? NSTemporaryDirectory() + "keyling-renders")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        let model = SecretExceptionsModel(preview: [
            SecretReads.Exception(path: Home.path + "/workspace/my-app/.env.development", added: now, expires: nil),
            SecretReads.Exception(path: Home.path + "/workspace/some-very-long-project-name/packages/web/.env.local", added: now,
                                  expires: now.addingTimeInterval(3600)),
        ])
        for dark in [true, false] {
            let host = NSHostingView(rootView: SecretFilesSettings(model: model)
                .tint(Theme.accent)
                .background(Theme.background)
                .environment(\.colorScheme, dark ? .dark : .light))
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame = CGRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            host.frame = CGRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: dir.appendingPathComponent("secret-files-\(dark ? "dark" : "light").png"))
        }
    }
}
