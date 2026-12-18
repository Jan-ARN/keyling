import SwiftUI
import XCTest
@testable import Keyling

@MainActor
final class LivingFieldTests: XCTestCase {
    func testMoodsReachTheirLevels() {
        XCTAssertEqual(FieldLevels(.locked), FieldLevels())
        XCTAssertEqual(FieldLevels(.unlocked).lensOpen, 1)
        XCTAssertEqual(FieldLevels(.success), FieldLevels(.unlocked))
        XCTAssertGreaterThan(FieldLevels(.working, progress: 1).gather, FieldLevels(.working, progress: 0).gather)
        XCTAssertEqual(FieldLevels(.alert).alert, 1)
        let engine = FieldEngine()
        engine.start(.locked, progress: 0, now: 0)
        engine.set(.unlocked, from: .locked, progress: 0, now: 0)
        let frame = run(engine, seconds: 3)
        XCTAssertEqual(frame.levels.lensOpen, 1, accuracy: 0.01)
    }

    /// As in the mockup: a resting mood holds for its few seconds, the drift dies out and the
    /// field halts, so the timeline can pause; work never halts.
    func testRestingMoodsHaltAndWorkDoesNot() {
        for mood in LivingField.Mood.allCases {
            let engine = FieldEngine()
            engine.start(mood, progress: 0.5, now: 0)
            let early = run(engine, seconds: 2)
            XCTAssertFalse(early.halted, "\(mood)")
            let late = run(engine, seconds: 14, from: 2)
            XCTAssertEqual(late.halted, mood.hold != nil, "\(mood)")
        }
    }

    /// Each change that means something sets off its one-shot, and every one dies out.
    func testOneShotsFireAndDieOut() {
        let engine = FieldEngine()
        engine.start(.working, progress: 0.8, now: 0)
        _ = run(engine, seconds: 1)
        engine.set(.success, from: .working, progress: 1, now: 1)
        let shot = run(engine, seconds: 0.2, from: 1)
        XCTAssertGreaterThan(shot.bloom, 0.5)
        XCTAssertGreaterThan(shot.okFlash, 0.5)
        XCTAssertGreaterThanOrEqual(shot.rippleAge, 0)
        let later = run(engine, seconds: 8, from: 1.2)
        XCTAssertLessThan(later.rippleAge, 0)
        XCTAssertEqual(later.bloom, 0)

        for (mood, amp) in [(LivingField.Mood.alert, 1.2), (.failure, 0.6)] {
            let e = FieldEngine()
            e.start(.locked, progress: 0, now: 0)
            e.set(mood, from: .locked, progress: 0, now: 0)
            let f = run(e, seconds: 0.1)
            XCTAssertEqual(f.rippleAmp, amp, "\(mood)")
        }
        // Another page with another mood: the field eases over, nothing fires.
        let moved = FieldEngine()
        moved.start(.alert, progress: 0, now: 0)
        _ = run(moved, seconds: 10)
        moved.move(to: .unlocked, progress: 0, now: 10)
        let m = run(moved, seconds: 0.2, from: 10)
        XCTAssertLessThan(m.rippleAge, 0)
        XCTAssertEqual(m.bloom, 0)
        let quiet = FieldEngine()
        quiet.start(.unlocked, progress: 0, now: 0)
        quiet.set(.locked, from: .unlocked, progress: 0, now: 0)
        let f = run(quiet, seconds: 0.1)
        XCTAssertLessThan(f.rippleAge, 0)
        XCTAssertEqual(f.bloom, 0)
        quiet.pulse(FieldPulse(id: 1, tone: .green, amp: 0.7), now: 0.1)
        XCTAssertEqual(run(quiet, seconds: 0.1, from: 0.1).rippleAmp, 0.7)
    }

    /// The lines stay in the field (they wrap round its edges) in every mood.
    func testLinesStayInTheField() {
        let size = CGSize(width: 540, height: 420)
        for mood in LivingField.Mood.allCases {
            let engine = FieldEngine()
            engine.start(mood, progress: 0.7, now: 0)
            let frame = run(engine, seconds: 6, size: size)
            XCTAssertFalse(frame.particles.isEmpty)
            for p in frame.particles {
                XCTAssert((-10...size.width + 10).contains(p.x) && (-10...size.height + 10).contains(p.y), "\(mood) \(p)")
            }
        }
    }

    /// A lens that moves on the same page glides there in about 0.6 s; a new page puts it there at once.
    func testTheLensGlidesToANewPlace() {
        let engine = FieldEngine()
        engine.start(.locked, progress: 0, now: 0)
        let size = CGSize(width: 900, height: 600)
        _ = engine.advance(to: 0, size: size, lens: CGPoint(x: 700, y: 160), unit: 80)
        let early = engine.advance(to: 1.0 / 30, size: size, lens: CGPoint(x: 700, y: 400), unit: 80)
        XCTAssertGreaterThan(early.lens.y, 160)
        XCTAssertLessThan(early.lens.y, 220, "no jump")
        var t = 1.0 / 30, frame = early
        while t < 0.7 { t += 1.0 / 30; frame = engine.advance(to: t, size: size, lens: CGPoint(x: 700, y: 400), unit: 80) }
        XCTAssertEqual(frame.lens.y, 400, accuracy: 6)
        engine.move(to: .locked, progress: 0, now: t)
        let moved = engine.advance(to: t + 1.0 / 30, size: size, lens: CGPoint(x: 100, y: 100), unit: 80)
        XCTAssertEqual(moved.lens, CGPoint(x: 100, y: 100))
    }

    /// The lens a banner sets stays where it is when rows are added to the banner or below it.
    func testAddingRowsDoesNotMoveABannersLens() throws {
        _ = NSApplication.shared
        final class Lens { var frame: CGRect? }
        func lens(rows: Int) throws -> CGRect {
            let seen = Lens()
            let page = VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading) {
                    Text("Watch").font(.title)
                    ForEach(0..<rows, id: \.self) { Text("step \($0)") }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fieldBanner(.guarding, shape: .shield, lens: .leading(64, top: 56), lensHeight: 68)
                ForEach(0..<rows, id: \.self) { Text("row \($0)") }
            }
            .frame(width: 600, height: 500, alignment: .top)
            .coordinateSpace(.named(WindowField.space))
            .onPreferenceChange(FieldSceneKey.self) { seen.frame = $0?.lens }
            let host = NSHostingView(rootView: page)
            host.frame = CGRect(x: 0, y: 0, width: 600, height: 500)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            return try XCTUnwrap(seen.frame)
        }
        XCTAssertEqual(try lens(rows: 0), try lens(rows: 6))
    }

    /// In a window with a hidden title bar, as the app's, a banner's lens lands inside its banner in
    /// the field's coordinates (the field fills the window from its top edge), not a title bar higher.
    func testALensLandsInItsBannerUnderAHiddenTitleBar() throws {
        _ = NSApplication.shared
        final class Seen { var lens: CGRect?; var banner: CGRect? }
        let seen = Seen()
        let page = VStack(spacing: 0) {
            Color.clear.frame(height: 52)
            Text("Watch").frame(maxWidth: .infinity, minHeight: 120)
                .fieldBanner(.guarding, shape: .shield, lens: .leading(64, top: 56), lensHeight: 68)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { seen.banner = $0 }
            Spacer()
        }
        .windowField(mood: .locked)
        .onPreferenceChange(FieldSceneKey.self) { seen.lens = $0?.lens }
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 600, height: 400),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentView = NSHostingView(rootView: page.environment(\.windowFieldStill, LivingField.restingTime))
        window.orderFrontRegardless()
        defer { window.close() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertGreaterThan(try XCTUnwrap(window.contentView).safeAreaInsets.top, 0, "the window has a title bar inset")
        let lens = try XCTUnwrap(seen.lens), banner = try XCTUnwrap(seen.banner)
        XCTAssertEqual(banner.minY, 52, "the page runs up to the window's top edge")
        XCTAssertTrue(banner.contains(lens), "lens \(lens) outside its banner \(banner)")
        XCTAssertEqual(lens.minY - banner.minY, 56 - 68 / 2)
    }

    private func run(_ engine: FieldEngine, seconds: Double, from start: Double = 0,
                     size: CGSize = CGSize(width: 900, height: 600)) -> FieldFrame {
        var frame = FieldFrame()
        var t = start
        while t <= start + seconds {
            frame = engine.advance(to: t, size: size, lens: CGPoint(x: 700, y: 160), unit: 80)
            t += 1 / 30
        }
        return frame
    }

    /// Without the metallib every field would fall back to its SwiftUI drawing, quietly.
    func testTheShaderLibraryLoads() {
        XCTAssertNotNil(FieldShader.library)
    }

    /// Inside the app only Contents/Resources/default.metallib counts, which build.sh copies there.
    func testTheAppLoadsItsOwnLibrary() {
        let app = URL(fileURLWithPath: "/Applications/Keyling.app")
        let urls = FieldShader.candidates(main: app, resources: app.appendingPathComponent("Contents/Resources"),
                                          anchor: URL(fileURLWithPath: "/tmp/x/keyling"))
        XCTAssertEqual(urls.map(\.path), ["/Applications/Keyling.app/Contents/Resources/default.metallib"])
    }

    /// The shader tells inside from outside with the outline's segments, by the even-odd rule, so
    /// they must agree with the drawn outline wherever a point is clear of the edge.
    func testOutlineSegmentsMatchTheShapes() {
        for (name, shape) in [("keyhole", FieldShape.keyhole), ("shield", .shield), ("person", .person)] {
            let s = shape.segments.map(Double.init)
            XCTAssertEqual(s.count % 4, 0)
            for x in stride(from: -280.0, through: 280, by: 7) {
                for y in stride(from: -280.0, through: 280, by: 7) {
                    var inside = false, edge = Double.infinity
                    for i in stride(from: 0, to: s.count, by: 4) {
                        let (ax, ay, bx, by) = (s[i], s[i + 1], s[i + 2], s[i + 3])
                        let ex = bx - ax, ey = by - ay
                        let f = max(0, min(1, ((x - ax) * ex + (y - ay) * ey) / max(ex * ex + ey * ey, 1e-9)))
                        edge = min(edge, hypot(x - ax - ex * f, y - ay - ey * f))
                        if (ay > y) != (by > y), x < ax + (y - ay) / ey * ex { inside.toggle() }
                    }
                    guard edge > 2 else { continue }
                    XCTAssertEqual(inside, shape.edge.contains(CGPoint(x: x, y: y), eoFill: true), "\(name) (\(x), \(y))")
                }
            }
        }
    }

    /// Each mood, dark and light, as a banner:
    ///
    ///     KEYLING_RENDER=1 KEYLING_RENDER_DIR=/tmp/k swift test --filter LivingFieldTests
    /// The mockup's one-shots through the real shader, at 0.2, 0.7, 1.5 and 3 s: unlock, success,
    /// alert, failure, a queue pulse and a build gathering.
    func testRenderAnimationFilmstrip() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["KEYLING_RENDER"] == "1", let path = env["KEYLING_RENDER_DIR"] else { throw XCTSkip("set KEYLING_RENDER=1 and KEYLING_RENDER_DIR") }
        let dir = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let size = CGSize(width: 900, height: 600)
        let stories: [(String, LivingField.Mood, (FieldEngine, Double) -> Void)] = [
            ("unlock", .locked, { $0.set(.unlocked, from: .scanning, progress: 0, now: $1) }),
            ("success", .working, { $0.set(.success, from: .working, progress: 1, now: $1) }),
            ("alert", .locked, { $0.set(.alert, from: .locked, progress: 0, now: $1) }),
            ("failure", .working, { $0.set(.failure, from: .working, progress: 0.6, now: $1) }),
            ("pulse", .unlocked, { $0.pulse(FieldPulse(id: 1, tone: .green, amp: 0.7), now: $1) }),
            ("gather", .locked, { $0.set(.working, from: .locked, progress: 0.8, now: $1) }),
        ]
        for dark in [true, false] {
        for (name, from, kick) in stories {
            let engine = FieldEngine()
            engine.start(from, progress: from == .working ? 0.8 : 0, now: 0)
            _ = run(engine, seconds: 2)
            kick(engine, 2)
            var at = 2.0
            for mark in [0.2, 0.7, 1.5, 3.0] {
                let frame = run(engine, seconds: 2 + mark - at, from: at)
                at = 2 + mark
                let renderer = ImageRenderer(content: LivingField(mood: .locked, lens: UnitPoint(x: 700 / 900, y: 160 / 600), lensHeight: 80 * 1.24, frame: frame)
                    .frame(width: size.width, height: size.height).background(Theme.background)
                    .environment(\.colorScheme, dark ? .dark : .light))
                renderer.scale = 1
                let image = try XCTUnwrap(renderer.nsImage)
                let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
                try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                    .write(to: dir.appendingPathComponent("film-\(name)-\(mark)\(dark ? "" : "-light").png"))
            }
        }
        }
    }

    func testRenderMoods() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["KEYLING_RENDER"] == "1", let path = env["KEYLING_RENDER_DIR"] else { throw XCTSkip("set KEYLING_RENDER=1 and KEYLING_RENDER_DIR") }
        let dir = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = NSApplication.shared
        for mood in LivingField.Mood.allCases {
            for dark in [true, false] {
                let view = LivingField(mood: mood, lens: UnitPoint(x: 0.72, y: 0.45), lensHeight: 110, progress: 0.6, still: 7.3)
                    .frame(width: 720, height: 260)
                    .background(Theme.background)
                    .environment(\.colorScheme, dark ? .dark : .light)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.nsImage)
                let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
                try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                    .write(to: dir.appendingPathComponent("field-\(mood)-\(dark ? "dark" : "light").png"))
            }
        }
    }
}
