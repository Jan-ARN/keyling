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
