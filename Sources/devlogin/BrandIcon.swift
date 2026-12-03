import SwiftUI

/// A one-colour brand mark (BrandIcons.swift), drawn in the foreground style.
struct BrandIcon: View {
    struct Brand: Identifiable {
        let slug: String
        let title: String
        let viewBox: CGRect
        let evenOdd: Bool
        let d: String
        var id: String { slug }
    }

    let brand: Brand

    init(_ brand: Brand) { self.brand = brand }

    init?(slug: String) {
        guard let brand = BrandIcons.brand(slug) else { return nil }
        self.brand = brand
    }

    var body: some View {
        BrandShape(brand: brand)
            .fill(.foreground, style: FillStyle(eoFill: brand.evenOdd))
            .aspectRatio(1, contentMode: .fit)
            .accessibilityLabel(brand.title)
    }
}

struct BrandShape: Shape {
    let brand: Brand
    typealias Brand = BrandIcon.Brand

    func path(in rect: CGRect) -> Path {
        guard let path = try? SVGPath.parse(brand.d) else { return Path() }
        return SVGPath.fit(path, viewBox: brand.viewBox, in: rect)
    }
}

/// SVG path data (`d`) to a SwiftUI Path: M L H V C S Q T A Z, absolute and relative, with
/// implicit repeats and compact numbers like `.6.113` and arc flags like `00-4.8`.
enum SVGPath {
    struct ParseError: Error, Equatable {
        let offset: Int
        let reason: String
    }

    /// Scales a path from its viewBox into `rect`, keeping its aspect ratio and centring it.
    static func fit(_ path: Path, viewBox: CGRect, in rect: CGRect) -> Path {
        let s = min(rect.width / viewBox.width, rect.height / viewBox.height)
        let dx = rect.midX - viewBox.midX * s, dy = rect.midY - viewBox.midY * s
        return path.applying(CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: dx, ty: dy))
    }

    static func parse(_ d: String) throws -> Path {
        var scanner = Scanner(Array(d.utf8))
        var path = Path()
        var current = CGPoint.zero, start = CGPoint.zero
        var lastControl: CGPoint?
        var lastCommand: UInt8 = 0
        var command: UInt8 = 0

        scanner.skipSeparators()
        while !scanner.atEnd {
            if let c = scanner.command() {
                command = c
            } else if command == 0 || command == UInt8(ascii: "Z") || command == UInt8(ascii: "z") {
                throw ParseError(offset: scanner.index, reason: "expected a command")
            }
            let relative = command >= UInt8(ascii: "a")
            let base = relative ? current : .zero
            switch command | 0x20 {
            case UInt8(ascii: "m"):
                let p = try scanner.point(base)
                path.move(to: p)
                current = p; start = p
                // Further pairs after a moveto are linetos.
                command = relative ? UInt8(ascii: "l") : UInt8(ascii: "L")
                lastControl = nil
                lastCommand = UInt8(ascii: "m")
                scanner.skipSeparators()
                continue
            case UInt8(ascii: "l"):
                current = try scanner.point(base)
                path.addLine(to: current)
                lastControl = nil
            case UInt8(ascii: "h"):
                let x = try scanner.number()
                current = CGPoint(x: relative ? current.x + x : x, y: current.y)
                path.addLine(to: current)
                lastControl = nil
            case UInt8(ascii: "v"):
                let y = try scanner.number()
                current = CGPoint(x: current.x, y: relative ? current.y + y : y)
                path.addLine(to: current)
                lastControl = nil
            case UInt8(ascii: "c"):
                let c1 = try scanner.point(base), c2 = try scanner.point(base), p = try scanner.point(base)
                path.addCurve(to: p, control1: c1, control2: c2)
                lastControl = c2; current = p
            case UInt8(ascii: "s"):
                let c1 = Self.reflect(lastControl, about: current, if: lastCommand, in: "cs")
                let c2 = try scanner.point(base), p = try scanner.point(base)
                path.addCurve(to: p, control1: c1, control2: c2)
                lastControl = c2; current = p
            case UInt8(ascii: "q"):
                let c = try scanner.point(base), p = try scanner.point(base)
                path.addQuadCurve(to: p, control: c)
                lastControl = c; current = p
            case UInt8(ascii: "t"):
                let c = Self.reflect(lastControl, about: current, if: lastCommand, in: "qt")
                let p = try scanner.point(base)
                path.addQuadCurve(to: p, control: c)
                lastControl = c; current = p
            case UInt8(ascii: "a"):
                let rx = try scanner.number(), ry = try scanner.number(), rotation = try scanner.number()
                let large = try scanner.flag(), sweep = try scanner.flag()
                let p = try scanner.point(base)
                Self.addArc(to: &path, from: current, to: p, rx: rx, ry: ry, rotation: rotation, large: large, sweep: sweep)
                lastControl = nil; current = p
            case UInt8(ascii: "z"):
                path.closeSubpath()
                current = start
                lastControl = nil
            default:
                throw ParseError(offset: scanner.index, reason: "unknown command")
            }
            lastCommand = command | 0x20
            scanner.skipSeparators()
        }
        return path
    }

    private static func reflect(_ control: CGPoint?, about p: CGPoint, if last: UInt8, in kinds: String) -> CGPoint {
        guard let control, kinds.utf8.contains(last) else { return p }
        return CGPoint(x: 2 * p.x - control.x, y: 2 * p.y - control.y)
    }

    /// Endpoint arc (SVG 1.1 appendix F.6) as cubic segments of at most 90 degrees.
    private static func addArc(to path: inout Path, from p0: CGPoint, to p1: CGPoint, rx: CGFloat, ry: CGFloat,
                               rotation: CGFloat, large: Bool, sweep: Bool) {
        if p0 == p1 { return }
        var rx = abs(rx), ry = abs(ry)
        guard rx > 0, ry > 0 else { path.addLine(to: p1); return }
        let phi = rotation * .pi / 180, cosP = cos(phi), sinP = sin(phi)
        let hx = (p0.x - p1.x) / 2, hy = (p0.y - p1.y) / 2
        let x1 = cosP * hx + sinP * hy, y1 = -sinP * hx + cosP * hy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 { rx *= lambda.squareRoot(); ry *= lambda.squareRoot() }
        let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var k = den == 0 ? 0 : (max(0, num) / den).squareRoot()
        if large == sweep { k = -k }
        let cx1 = k * rx * y1 / ry, cy1 = -k * ry * x1 / rx
        let cx = cosP * cx1 - sinP * cy1 + (p0.x + p1.x) / 2
        let cy = sinP * cx1 + cosP * cy1 + (p0.y + p1.y) / 2
        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            atan2(ux * vy - uy * vx, ux * vx + uy * vy)
        }
        let theta1 = angle(1, 0, (x1 - cx1) / rx, (y1 - cy1) / ry)
        var delta = angle((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry)
        if !sweep, delta > 0 { delta -= 2 * .pi }
        if sweep, delta < 0 { delta += 2 * .pi }
        let segments = max(1, Int((abs(delta) / (.pi / 2)).rounded(.up)))
        let step = delta / CGFloat(segments)
        let t = 4 / 3 * tan(step / 4)
        func point(_ a: CGFloat) -> CGPoint {
            let x = rx * cos(a), y = ry * sin(a)
            return CGPoint(x: cx + cosP * x - sinP * y, y: cy + sinP * x + cosP * y)
        }
        func derivative(_ a: CGFloat) -> CGPoint {
            let x = -rx * sin(a), y = ry * cos(a)
            return CGPoint(x: cosP * x - sinP * y, y: sinP * x + cosP * y)
        }
        var a = theta1
        for i in 0..<segments {
            let b = a + step
            let pa = point(a), pb = i == segments - 1 ? p1 : point(b)
            let da = derivative(a), db = derivative(b)
            path.addCurve(to: pb, control1: CGPoint(x: pa.x + t * da.x, y: pa.y + t * da.y),
                          control2: CGPoint(x: pb.x - t * db.x, y: pb.y - t * db.y))
            a = b
        }
    }

    private struct Scanner {
        let bytes: [UInt8]
        var index = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        var atEnd: Bool { index >= bytes.count }

        mutating func skipSeparators() {
            while index < bytes.count, [0x20, 0x09, 0x0a, 0x0d, UInt8(ascii: ",")].contains(bytes[index]) { index += 1 }
        }

        mutating func command() -> UInt8? {
            guard index < bytes.count, "MmLlHhVvCcSsQqTtAaZz".utf8.contains(bytes[index]) else { return nil }
            defer { index += 1 }
            return bytes[index]
        }

        mutating func point(_ base: CGPoint) throws -> CGPoint {
            let x = try number(), y = try number()
            return CGPoint(x: base.x + x, y: base.y + y)
        }

        /// Arc flags are one character each and need no separator: `a1 1 0 00-4 2`.
        mutating func flag() throws -> Bool {
            skipSeparators()
            guard index < bytes.count, bytes[index] == UInt8(ascii: "0") || bytes[index] == UInt8(ascii: "1") else {
                throw ParseError(offset: index, reason: "expected an arc flag")
            }
            defer { index += 1 }
            return bytes[index] == UInt8(ascii: "1")
        }

        mutating func number() throws -> CGFloat {
            skipSeparators()
            let begin = index
            func isDigit(_ i: Int) -> Bool { i < bytes.count && bytes[i] >= 0x30 && bytes[i] <= 0x39 }
            if index < bytes.count, bytes[index] == UInt8(ascii: "-") || bytes[index] == UInt8(ascii: "+") { index += 1 }
            var digits = false
            while isDigit(index) { index += 1; digits = true }
            if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
                index += 1
                while isDigit(index) { index += 1; digits = true }
            }
            guard digits else { throw ParseError(offset: begin, reason: "expected a number") }
            if index < bytes.count, bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E") {
                var e = index + 1
                if e < bytes.count, bytes[e] == UInt8(ascii: "-") || bytes[e] == UInt8(ascii: "+") { e += 1 }
                if isDigit(e) {
                    index = e
                    while isDigit(index) { index += 1 }
                }
            }
            guard let value = Double(String(decoding: bytes[begin..<index], as: UTF8.self)) else {
                throw ParseError(offset: begin, reason: "bad number")
            }
            return CGFloat(value)
        }
    }
}
