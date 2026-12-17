import SwiftUI
import XCTest
@testable import Keyling

@MainActor
final class LivingFieldTests: XCTestCase {
    func testMoodsReachTheirLevels() {
        XCTAssertEqual(FieldLevels(.locked), FieldLevels())
        XCTAssertEqual(FieldLevels(.unlocked).lensOpen, 1)
        XCTAssertGreaterThan(FieldLevels(.working, progress: 1).gather, FieldLevels(.working, progress: 0).gather)
        XCTAssertEqual(FieldLevels(.alert).alert, 1)
        let start = Date()
        let eased = FieldLevels.ease(from: FieldLevels(), to: FieldLevels(.unlocked), since: start, now: start.addingTimeInterval(3))
        XCTAssertEqual(eased.lensOpen, 1, accuracy: 0.01)
    }

    /// Only a change that means something sets off a one-shot, and every one dies out before the
    /// field settles (MotionGate holds ambient motion still after 8 s).
    func testOneShotsDieOutBeforeTheFieldSettles() {
        let now = Date()
        XCTAssertNil(Kick(from: .unlocked, to: .locked, at: now))
        XCTAssertNil(Kick(from: .locked, to: .working, at: now))
        XCTAssertNil(Kick(from: .unlocked, to: .unlocked, at: now))
        for mood in [LivingField.Mood.success, .alert, .failure, .unlocked] {
            let kick = Kick(from: .locked, to: mood, at: now)
            XCTAssertNotNil(kick?.effect(age: 0.1), "\(mood)")
            XCTAssertNil(kick?.effect(age: 4), "\(mood)")
        }
        XCTAssertFalse(LivingField.Mood.working.isAmbient)
        XCTAssertTrue(LivingField.Mood.allCases.filter { $0 != .working }.allSatisfy(\.isAmbient))
    }

    /// The lines drift: from frame to frame (30 a second) no line turns by more than a few degrees,
    /// in any mood, while the field eases into it and while a build's progress creeps up. A line
    /// that starts over (round an edge, a new gather, joining or leaving the gather) is a new line.
    func testLinesDriftWithoutSpinning() {
        let size = CGSize(width: 540, height: 420), lens = CGPoint(x: 470, y: 63)
        let start = Date(timeIntervalSinceReferenceDate: 0)
        for mood in LivingField.Mood.allCases {
            var worst = 0.0
            var last: [Int: (CGPoint, Double, Bool)] = [:]
            for f in 0..<300 {
                let t = 500 + Double(f) / 30
                let now = start.addingTimeInterval(Double(f) / 30)
                let p = FieldLevels.ease(from: FieldLevels(), to: FieldLevels(mood, progress: 0.3 + Double(f) / 1000), since: start, now: now)
                for i in 0..<220 {
                    guard let (point, step) = LivingField.dash(i, t: t, size: size, lens: lens, p: p) else { last[i] = nil; continue }
                    let heading = atan2(step.dy, step.dx)
                    let gathers = LivingField.gathers(i, p)
                    if let (was, previous, gathered) = last[i], gathered == gathers, hypot(point.x - was.x, point.y - was.y) < 4 {
                        // A dash is drawn both ways from its point, so it turns modulo half a turn.
                        worst = max(worst, abs(remainder(heading - previous, .pi)))
                    }
                    last[i] = (point, heading, gathers)
                }
            }
            XCTAssertLessThan(worst * 180 / .pi, 6, "\(mood)")
        }
    }

    /// Without the metallib every field would fall back to its SwiftUI drawing, quietly.
    func testTheShaderLibraryLoads() {
        XCTAssertNotNil(FieldShader.library)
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
