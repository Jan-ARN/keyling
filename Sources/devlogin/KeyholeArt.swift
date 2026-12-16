import SwiftUI

extension FieldShape {
    /// Keyling's own art.
    static let keyhole = FieldShape(edge: (try? SVGPath.parse("M21 32.6 32 142H-32L-21 32.6A62 62 0 1 1 21 32.6Z")) ?? Path(),
                                    glowCenter: CGPoint(x: 0, y: 10)) { x, y in
        let c = hypot(x, y + 38) - 62
        let w = 18 + (y + 10) * 0.1, qx = abs(x) - w, qy = abs(y - 60) - 70
        let b = hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0)
        return min(c, b)
    }
}
