import AppKit
import SwiftUI
import XCTest
@testable import devlogin

/// Settings > Alerts in dark and light, set up and empty. Skipped unless KEYLING_RENDER=1.
@MainActor
final class DiscordAlertsRenderTests: XCTestCase {
    func testRender() throws {
        guard ProcessInfo.processInfo.environment["KEYLING_RENDER"] == "1" else { throw XCTSkip("set KEYLING_RENDER=1") }
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["KEYLING_RENDER_DIR"] ?? NSTemporaryDirectory() + "keyling-renders")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = NSApplication.shared
        var on = DiscordAlertSettings()
        on.enabled = true
        on.secretId = "keyling-alerts"
        on.event = "agentStuck"
        let models = [
            ("on", DiscordAlertsModel(preview: on, webhooks: [.init(secretId: "keyling-alerts", events: ["agentStuck"]),
                                                              .init(secretId: "my-bot", events: ["prOpened", "deploy"])],
                                      status: "Sent. Check your Discord channel.")),
            ("empty", DiscordAlertsModel(preview: DiscordAlertSettings(), webhooks: [])),
        ]
        for (name, model) in models {
            for dark in [true, false] {
                let host = NSHostingView(rootView: DiscordAlertsSettings(model: model)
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
                    .write(to: dir.appendingPathComponent("alerts-\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }
}
