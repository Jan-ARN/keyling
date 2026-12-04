import SwiftUI

/// The keyhole field: Keyling's own art, on Home, a secret's page and Help.
struct KeyholeArt: View {
    typealias State = FieldArt.State

    let state: State
    var still: TimeInterval?

    init(state: State, still: TimeInterval? = nil) {
        self.state = state
        self.still = still
    }

    var body: some View {
        FieldArt(.keyhole, state: state, still: still)
    }

    static func label(_ state: State) -> String { FieldArt.label(state) }

    /// The signed distance to the keyhole (negative inside), in the art's 600-unit space.
    static func distance(_ x: Double, _ y: Double) -> Double {
        let c = hypot(x, y + 38) - 62
        let w = 18 + (y + 10) * 0.1, qx = abs(x) - w, qy = abs(y - 60) - 70
        let b = hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0)
        return min(c, b)
    }
}

extension FieldShape {
    static let keyhole = FieldShape(edge: (try? SVGPath.parse("M21 32.6 32 142H-32L-21 32.6A62 62 0 1 1 21 32.6Z")) ?? Path(),
                                    glowCenter: CGPoint(x: 0, y: 10), distance: KeyholeArt.distance)
}
