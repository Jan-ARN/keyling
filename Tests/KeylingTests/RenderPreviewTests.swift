import AppKit
import SwiftUI
import XCTest
@testable import Keyling

/// Writes PNGs of the menu bar item and the mascot for a look by eye. Skipped unless
/// KEYLING_RENDER_DIR names a folder: `KEYLING_RENDER_DIR=/tmp/k swift test --filter RenderPreview`.
@MainActor
final class RenderPreviewTests: XCTestCase {
    private func folder() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["KEYLING_RENDER_DIR"] else { throw XCTSkip("set KEYLING_RENDER_DIR") }
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ rep: NSBitmapImageRep, _ url: URL) throws {
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
    }

    /// The status item as macOS would draw it, on a light and a dark bar, at 1x and 2x.
    func testMenuBar() throws {
        let dir = try folder()
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        let cases: [(String, Bool, Bool, String)] = [
            ("locked", false, false, ""), ("one", true, false, "14m"), ("three", true, false, "3 · 9m"),
            ("alert", true, true, "14m"), ("alert-locked", false, true, ""),
        ]
        for (name, awake, alert, title) in cases {
            for (dark, scale) in [(false, CGFloat(1)), (false, 2), (true, 1), (true, 2)] {
                let w: CGFloat = 90, h: CGFloat = 24
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w * scale), pixelsHigh: Int(h * scale),
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                rep.size = NSSize(width: w, height: h)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                (dark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
                NSRect(x: 0, y: 0, width: w, height: h).fill()
                let ink = dark ? NSColor.white : NSColor.black
                let icon = MenuBarLock.icon(awake: awake, alert: alert)
                let tinted = icon.isTemplate ? NSImage(size: icon.size, flipped: false) { r in
                    icon.draw(in: r)
                    ink.set()
                    r.fill(using: .sourceAtop)
                    return true
                } : icon
                let x: CGFloat = 8
                tinted.draw(in: NSRect(x: x, y: (h - icon.size.height) / 2, width: icon.size.width, height: icon.size.height))
                let text = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: ink])
                let size = text.size()
                text.draw(at: NSPoint(x: x + icon.size.width + 4, y: (h - size.height) / 2))
                NSGraphicsContext.restoreGraphicsState()
                try write(rep, dir.appendingPathComponent("menubar-\(name)-\(dark ? "dark" : "light")@\(Int(scale))x.png"))
            }
        }
    }

    /// The iconset build.sh makes, plus single previews at the sizes worth a look.
    func testAppIcon() throws {
        let dir = try folder()
        try IconRenderer.writeIconset(to: dir.appendingPathComponent("AppIcon.iconset"))
        for size in [1024, 128, 64, 32, 16] {
            try IconRenderer.png(size: size).write(to: dir.appendingPathComponent("app-icon-\(size).png"))
        }
    }

    /// The header tile, awake and asleep, plus the bare sprites with their centring guides.
    func testMascot() throws {
        let dir = try folder()
        for awake in [true, false] {
            let tile = MascotTile(awake: awake, animated: false).frame(width: 72, height: 72).padding(8).background(Color(white: 0.1))
            let renderer = ImageRenderer(content: tile)
            renderer.scale = 4
            let image = try XCTUnwrap(renderer.nsImage)
            let rep = NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))!
            try write(rep, dir.appendingPathComponent("tile-\(awake ? "awake" : "asleep").png"))
        }
        let frames: [(String, MascotPose)] = [
            ("blink", MascotPose(awake: true, blink: true)), ("wiggle", MascotPose(awake: true, dx: -1)),
            ("z0", MascotPose(awake: false, snooze: 0.1)), ("z1", MascotPose(awake: false, snooze: 0.45)),
        ]
        for (name, pose) in frames {
            let tile = MascotTile(awake: pose.awake, animated: false, pose: pose)
                .frame(width: 72, height: 72).padding(8).background(Color(white: 0.1))
            let renderer = ImageRenderer(content: tile)
            renderer.scale = 4
            let image = try XCTUnwrap(renderer.nsImage)
            try write(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))!, dir.appendingPathComponent("frame-\(name).png"))
        }
        // SecretHeader's layout: PixelSpriteView in a 72 pt tile with 10 pt padding.
        for awake in [true, false] {
            let header = ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.gray.opacity(0.5))
                PixelSpriteView(sprite: awake ? Sprites.robotKey : Sprites.robotKeyAsleep, shadow: true).padding(10)
                Rectangle().fill(Color.red.opacity(0.5)).frame(width: 0.5)
                Rectangle().fill(Color.red.opacity(0.5)).frame(height: 0.5)
            }
            .frame(width: 72, height: 72).padding(8).background(Color(white: 0.1))
            let renderer = ImageRenderer(content: header)
            renderer.scale = 4
            let image = try XCTUnwrap(renderer.nsImage)
            try write(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))!,
                      dir.appendingPathComponent("header-\(awake ? "awake" : "asleep").png"))
        }
        try IconRenderer.writeIconset(to: dir.appendingPathComponent("icon.iconset"))
    }
}

final class MascotLayoutTests: XCTestCase {
    func testEveryFaceSitsInTheSamePlace() {
        let awake = Sprites.robotKey.layout(in: CGSize(width: 52, height: 52), shadow: 0.6)
        for sprite in [Sprites.robotKeyAsleep, Sprites.robotKeyBlink] {
            XCTAssertEqual(sprite.anchor, Sprites.robotKey.anchor)
            let other = sprite.layout(in: CGSize(width: 52, height: 52), shadow: 0.6)
            XCTAssertEqual(other.origin, awake.origin)
            XCTAssertEqual(other.pixel, awake.pixel)
        }
    }

    func testTheHeavyBowPullsTheAnchorLeftAndDown() {
        let key = Sprites.robotKey
        XCTAssertLessThan(key.anchor.x, CGFloat(key.width) / 2)
        XCTAssertGreaterThan(key.anchor.y, CGFloat(key.height) / 2)
        let avatar = Sprites.avatar(seed: "x")
        XCTAssertEqual(avatar.anchor, CGPoint(x: CGFloat(avatar.width) / 2, y: CGFloat(avatar.height) / 2), "other sprites keep the box centre")
    }

    func testPoses() {
        let t0 = Date(timeIntervalSinceReferenceDate: 1000 * MascotPose.blinkEvery)
        XCTAssertTrue(MascotPose.at(t0, awake: true, wiggleFrom: nil).blink)
        XCTAssertFalse(MascotPose.at(t0.addingTimeInterval(1), awake: true, wiggleFrom: nil).blink)
        XCTAssertEqual(MascotPose.at(t0.addingTimeInterval(1), awake: true, wiggleFrom: t0.addingTimeInterval(1)).dx, -1)
        XCTAssertEqual(MascotPose.at(t0.addingTimeInterval(3), awake: true, wiggleFrom: t0.addingTimeInterval(1)).dx, 0)
        XCTAssertNotNil(MascotPose.at(t0, awake: false, wiggleFrom: nil).snooze)
    }

    /// The mascot's timeline ticks only at `nextChange`, so the drawn frame must hold in between.
    func testPoseHoldsUntilItsNextChange() {
        /// What the frame shows: the z's move in sixths of their cycle.
        func drawn(_ pose: MascotPose) -> [Double] {
            [pose.awake ? 1 : 0, pose.blink ? 1 : 0, Double(pose.dx), pose.snooze.map { ($0 * 6).rounded(.down) } ?? -1]
        }
        let start = Date(timeIntervalSinceReferenceDate: 1000 * MascotPose.blinkEvery - 0.3)
        for awake in [true, false] {
            let wiggle = awake ? start.addingTimeInterval(1) : nil
            var t = start
            var changes = 0
            while t < start.addingTimeInterval(12) {
                let next = MascotPose.nextChange(after: t, awake: awake, wiggleFrom: wiggle)
                XCTAssertGreaterThan(next, t)
                XCTAssertEqual(drawn(MascotPose.at(t, awake: awake, wiggleFrom: wiggle)),
                               drawn(MascotPose.at(next.addingTimeInterval(-0.002), awake: awake, wiggleFrom: wiggle)), "awake \(awake) at \(t)")
                t = next
                changes += 1
            }
            XCTAssertLessThan(changes, awake ? 16 : 25, "a few frames a second at most, not twenty")
        }
    }
}

final class MenuBarSummaryTests: XCTestCase {
    func testTitles() {
        let now = Date()
        func grant(_ id: String, _ caller: String, _ left: TimeInterval) -> GrantInfo {
            GrantInfo(id: id, grantee: caller, label: caller, since: now, until: now.addingTimeInterval(left))
        }
        XCTAssertEqual(MenuBarLock.summary([], now: now).title, "")
        XCTAssertEqual(MenuBarLock.summary([grant("gh", "a", 14 * 60 - 5)], now: now).title, "14m")
        let several = [grant("gh", "a", 30 * 60), grant("gh", "b", 9 * 60), grant("posthog", "a", 8 * 3600)]
        XCTAssertEqual(MenuBarLock.summary(several, now: now).title, "3 · 9m", "one per grant: two sessions on gh count twice")
        XCTAssertEqual(MenuBarLock.summary([grant("gh", "a", 7 * 3600 + 50 * 60)], now: now).title, "7h")
        XCTAssertEqual(MenuBarLock.long(3 * 3600), "3 h")
        XCTAssertEqual(MenuBarLock.long(90 * 60), "1 h 30 min")
    }
}

final class SecretHeroTextTests: XCTestCase {
    func testTimeLeft() {
        XCTAssertEqual(SecretHero.leftText(30), "under a minute left")
        XCTAssertEqual(SecretHero.leftText(13 * 60 + 20), "13 min left")
        XCTAssertEqual(SecretHero.leftText(7 * 3600 + 39 * 60), "7 h 39 min left")
    }
}

final class WatchingListTextTests: XCTestCase {
    func testWindowTextFollowsTheTier() {
        var p = SecretPolicy(id: "x", requestedPath: "/bin/x", binary: "/bin/x", binarySHA256: "", envVar: "X", windowSeconds: 900)
        XCTAssertEqual(WatchingList.windowText(p), "stays open 15 min after Touch ID")
        p.mode = "proxy"
        p.tier = "B"
        XCTAssertEqual(WatchingList.windowText(p), "one Touch ID per 8 h")
        p.tier = "C"
        XCTAssertEqual(WatchingList.windowText(p), "no Touch ID, pinned program only")
    }
}
