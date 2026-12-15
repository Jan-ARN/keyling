import SwiftUI
import XCTest
@testable import devlogin

final class BrandIconTests: XCTestCase {
    func testEveryShippedBrandParsesInsideItsViewBox() throws {
        XCTAssertEqual(BrandIcons.builtIn.count, 17)
        XCTAssertEqual(Set(BrandIcons.all.map(\.slug)).count, BrandIcons.all.count)
        for brand in BrandIcons.all {
            let path = try SVGPath.parse(brand.d)
            XCTAssertFalse(path.isEmpty, brand.slug)
            let box = path.boundingRect
            let tolerance = brand.viewBox.width * 0.02
            XCTAssertTrue(brand.viewBox.insetBy(dx: -tolerance, dy: -tolerance).contains(box), "\(brand.slug): \(box)")
            // A real mark fills a good part of its box; a misread command shrinks or explodes it.
            XCTAssertGreaterThan(box.width, brand.viewBox.width * 0.4, brand.slug)
            XCTAssertGreaterThan(box.height, brand.viewBox.height * 0.4, brand.slug)
            let fitted = BrandShape(brand: brand).path(in: CGRect(x: 0, y: 0, width: 24, height: 24)).boundingRect
            XCTAssertTrue(CGRect(x: -0.5, y: -0.5, width: 25, height: 25).contains(fitted), "\(brand.slug): \(fitted)")
        }
    }

    func testCompactNumbersAndArcFlags() throws {
        // `.6.113` is two numbers; `00-4` is two flags and a negative number.
        let a = try SVGPath.parse("M0 0l.6.113")
        XCTAssertEqual(a.currentPoint?.x ?? 0, 0.6, accuracy: 1e-4)
        XCTAssertEqual(a.currentPoint?.y ?? 0, 0.113, accuracy: 1e-4)
        let arc = try SVGPath.parse("M10 0a5 5 0 00-10 0")
        XCTAssertEqual(arc.currentPoint?.x ?? 99, 0, accuracy: 1e-4)
        // Sweep 0 from (10,0) to (0,0) bulges up (negative y in SVG space).
        XCTAssertEqual(arc.boundingRect.minY, -5, accuracy: 0.05)
        XCTAssertEqual(arc.boundingRect.maxY, 0, accuracy: 0.05)
    }

    func testImplicitRepeatsAndRelativeAfterClose() throws {
        // Pairs after M are lines; after Z the current point is the subpath's start.
        let p = try SVGPath.parse("M1 1 3 1 3 3zm1 1h2v2H5V5z")
        XCTAssertEqual(p.boundingRect, CGRect(x: 1, y: 1, width: 4, height: 4))
        let curves = try SVGPath.parse("M0 0c1 1 2 1 3 0s2-1 3 0q1 1 2 0t2 0")
        XCTAssertEqual(curves.currentPoint?.x ?? 0, 10, accuracy: 1e-4)
        XCTAssertEqual(curves.currentPoint?.y ?? 1, 0, accuracy: 1e-4)
        let exp = try SVGPath.parse("M1e1 0L2E-1 5")
        XCTAssertEqual(exp.boundingRect.maxX, 10, accuracy: 1e-4)
    }

    func testRejectsLeftoversAndGarbage() {
        XCTAssertThrowsError(try SVGPath.parse("M0 0L1"))
        XCTAssertThrowsError(try SVGPath.parse("M0 0L1 1 x"))
        XCTAssertThrowsError(try SVGPath.parse("1 1"))
        XCTAssertThrowsError(try SVGPath.parse("M0 0a1 1 0 2 0 1 1"))
        XCTAssertThrowsError(try SVGPath.parse("M0 0Z 1 1"))
    }
}
