import SwiftUI
import XCTest
@testable import devlogin

@MainActor
final class FieldArtTests: XCTestCase {
    func testShapesAreInsideOut() {
        for (shape, inside) in [(FieldShape.keyhole, -38.0), (.shield, 0), (.person, -78)] {
            XCTAssertLessThan(shape.distance(0, inside), 0)
            XCTAssertGreaterThan(shape.distance(290, 290), 0)
        }
        XCTAssertEqual(FieldShape.keyhole.dashes(27).count, 27 * 27)
        XCTAssertEqual(FieldShape.grid(for: 64), 13)
    }

    /// An upper bound on one frame's cost: ImageRenderer draws it on the CPU, where the window draws
    /// on the GPU. Prints the share of one core at the hero's 30 frames a second.
    func testFrameCostIsLow() throws {
        func cpu() -> Double {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6 + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
        }
        _ = NSApplication.shared
        for (name, shape, side, fps) in [("hero", FieldShape.keyhole, 480.0, 30.0), ("shield", .shield, 96, 20)] {
            for state in [FieldArt.State.locked, .unlocked, .alert] {
                func frame(_ t: Double) -> ImageRenderer<some View> {
                    let renderer = ImageRenderer(content: FieldArt(shape, state: state, still: t).frame(width: side, height: side))
                    renderer.scale = 2
                    return renderer
                }
                _ = frame(0).cgImage
                let rounds = 30
                let start = cpu()
                for i in 0..<rounds { _ = try XCTUnwrap(frame(Double(i) / fps).cgImage) }
                let perFrame = (cpu() - start) / Double(rounds)
                let percent = perFrame * fps * 100
                print(String(format: "field art %@ %@: %.2f ms per frame, %.1f%% of one core at %.0f fps", name, "\(state)", perFrame * 1000, percent, fps))
                XCTAssertLessThan(percent, 40)
            }
        }
    }
}
