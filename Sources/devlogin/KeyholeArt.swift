import SwiftUI

/// The keyhole field: short lines lying along the contours of a keyhole, in one Canvas. Locked
/// they rest in a slow drift, scanning (Touch ID) a band sweeps down, unlocked they turn to point
/// out of the keyhole in the accent, and alert makes them shiver with rings in rose.
/// With Reduce Motion it draws one still frame per state and crossfades between them.
struct KeyholeArt: View {
    enum State: Equatable, CaseIterable {
        case locked, scanning, unlocked, alert

        fileprivate var target: Progress {
            switch self {
            case .locked: Progress()
            case .scanning: Progress(scan: 1)
            case .unlocked: Progress(open: 1)
            case .alert: Progress(alert: 1)
            }
        }
    }

    let state: State
    /// A fixed moment, for render tests: the state is drawn settled at this time, without a timeline.
    var still: TimeInterval?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.self) private var environment
    @SwiftUI.State private var from = Progress()
    @SwiftUI.State private var changedAt = Date.distantPast
    @SwiftUI.State private var visible = false

    init(state: State, still: TimeInterval? = nil) {
        self.state = state
        self.still = still
    }

    var body: some View {
        Group {
            if let still {
                field(state.target, time: still)
            } else if reduceMotion {
                ZStack {
                    field(state.target, time: Self.restingTime)
                        .id(state)
                        .transition(.opacity)
                }
                .animation(.easeInOut(duration: 0.5), value: state)
            } else {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !visible)) { context in
                    field(progress(at: context.date), time: context.date.timeIntervalSince(Self.epoch))
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .onAppear { visible = true; from = state.target }
        .onDisappear { visible = false }
        .onChange(of: state) { old, _ in
            let now = Date()
            from = Self.ease(from: from, to: old.target, since: changedAt, now: now)
            changedAt = now
        }
        .accessibilityElement()
        .accessibilityLabel(Self.label(state))
    }

    private func progress(at date: Date) -> Progress {
        Self.ease(from: from, to: state.target, since: changedAt, now: date)
    }

    private func field(_ p: Progress, time: TimeInterval) -> some View {
        Canvas { context, size in
            Self.draw(in: &context, size: size, p: p, t: time, environment: environment)
        }
    }

    // MARK: Drawing

    private static let epoch = Date()
    /// The moment Reduce Motion shows: the drift has settled into a readable pattern by then.
    private static let restingTime: TimeInterval = 4.2

    static func label(_ state: State) -> String {
        switch state {
        case .locked: "Locked"
        case .scanning: "Waiting for Touch ID"
        case .unlocked: "Unlocked"
        case .alert: "Watch alert"
        }
    }

    /// The same exponential approach the design's script takes each frame, as a closed form so a
    /// frame depends only on its date.
    fileprivate static func ease(from: Progress, to target: Progress, since start: Date, now: Date) -> Progress {
        let k = exp(-3.2 * max(0, now.timeIntervalSince(start)))
        return Progress(open: target.open + (from.open - target.open) * k,
                        alert: target.alert + (from.alert - target.alert) * k,
                        scan: target.scan + (from.scan - target.scan) * k)
    }

    private struct Dash {
        let x, y, d, nx, ny, r, k: Double
    }

    /// The signed distance to the keyhole (negative inside), in the art's 600-unit space.
    static func distance(_ x: Double, _ y: Double) -> Double {
        let c = hypot(x, y + 38) - 62
        let w = 18 + (y + 10) * 0.1, qx = abs(x) - w, qy = abs(y - 60) - 70
        let b = hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0)
        return min(c, b)
    }

    private static let dashes: [Dash] = {
        let n = 27, s = 22.0, h = Double(n - 1) * s / 2, e = 0.01
        var out: [Dash] = []
        for i in 0..<n {
            for j in 0..<n {
                let x = -h + Double(i) * s, y = -h + Double(j) * s + 12
                let nx = distance(x + e, y) - distance(x - e, y), ny = distance(x, y + e) - distance(x, y - e)
                let m = hypot(nx, ny) == 0 ? 1 : hypot(nx, ny)
                out.append(Dash(x: x, y: y, d: distance(x, y), nx: nx / m, ny: ny / m, r: hypot(x, y),
                                k: Double(i * 7 + j * 13).truncatingRemainder(dividingBy: 6.28)))
            }
        }
        return out
    }()

    private static let edge = (try? SVGPath.parse("M21 32.6 32 142H-32L-21 32.6A62 62 0 1 1 21 32.6Z")) ?? Path()

    private static func mix(_ a: Color.Resolved, _ b: Color.Resolved, _ f: Double) -> Color.Resolved {
        let f = Float(min(1, max(0, f)))
        return Color.Resolved(red: a.red + (b.red - a.red) * f, green: a.green + (b.green - a.green) * f,
                              blue: a.blue + (b.blue - a.blue) * f, opacity: a.opacity + (b.opacity - a.opacity) * f)
    }

    fileprivate static func draw(in context: inout GraphicsContext, size: CGSize, p: Progress, t: Double, environment: EnvironmentValues) {
        let scale = min(size.width, size.height) / 600
        context.translateBy(x: size.width / 2, y: size.height / 2)
        context.scaleBy(x: scale, y: scale)

        func resolve(_ color: Color) -> Color.Resolved { color.resolve(in: environment) }
        let lineColor = mix(mix(resolve(Theme.art), resolve(Theme.accent), p.open),
                            resolve(Theme.warning), p.alert)
        let glowColor = mix(mix(resolve(Theme.muted), resolve(Theme.accentFill), max(p.open, p.scan)),
                            resolve(Theme.warning), p.alert)

        let glow = p.open * 0.55 + p.alert * (0.25 + 0.25 * sin(t * 9))
        if glow > 0.005 {
            let c = Color(glowColor)
            context.fill(Path(ellipseIn: CGRect(x: -190, y: 10 - 190, width: 380, height: 380)),
                         with: .radialGradient(Gradient(colors: [c.opacity(0.9 * glow), c.opacity(0)]),
                                               center: CGPoint(x: 0, y: 10), startRadius: 0, endRadius: 190))
        }

        let ys = (t * 0.42).truncatingRemainder(dividingBy: 1) * 680 - 340
        let rp = (t * 0.85).truncatingRemainder(dividingBy: 1) * 430
        // At least one point wide, so a small field does not dissolve into hairlines.
        let stroke = StrokeStyle(lineWidth: max(2, 1 / scale), lineCap: .round)
        let ink = Color(lineColor)
        for o in dashes {
            let a = sin(o.x * 0.018 + t * 0.7) * cos(o.y * 0.021 - t * 0.5) * 0.35 * (1 - p.alert)
                + p.alert * sin(t * 19 + o.k * 3) * 0.9
            var tx = -o.ny * (1 - p.open) + o.nx * p.open, ty = o.nx * (1 - p.open) + o.ny * p.open
            let mm = hypot(tx, ty) == 0 ? 1 : hypot(tx, ty)
            tx /= mm; ty /= mm
            let dx = tx * cos(a) - ty * sin(a), dy = tx * sin(a) + ty * cos(a)
            let near = exp(-abs(o.d) / 70)
            var len = 7.5 * (0.55 + 0.45 * near)
            let band = exp(-pow((o.y - ys) / 26, 2)) * p.scan, ring = exp(-pow((o.r - rp) / 24, 2)) * p.alert
            let wave = p.open * 0.7 * pow(sin(o.r * 0.045 - t * 3.2), 2)
            var op: Double
            if o.d < 0 {
                len *= p.open * 1.25 + band * 0.6
                op = p.open * 0.95 + band * 0.5
            } else {
                len *= 1 + wave + 1.8 * band + 1.4 * ring
                op = (0.16 + 0.72 * near) * (1 - 0.5 * p.scan) + band * 0.9 + ring * 0.85 + wave * 0.25
            }
            op = min(1, op * max(0, min(1, (330 - o.r) / 90)))
            guard op > 0.01, len > 0.05 else { continue }
            var line = Path()
            line.move(to: CGPoint(x: o.x - dx * len, y: o.y - dy * len))
            line.addLine(to: CGPoint(x: o.x + dx * len, y: o.y + dy * len))
            context.stroke(line, with: .color(ink.opacity(op)), style: stroke)
        }

        let edgeOpacity = min(1, 0.35 + 0.5 * p.scan + 0.4 * p.open)
        context.stroke(edge, with: .color(Color(glowColor).opacity(edgeOpacity)),
                       style: StrokeStyle(lineWidth: 1.2, dash: [3, 7], dashPhase: -t * 24))
    }
}

/// How far the field has moved toward each state, 0...1.
private struct Progress: Equatable {
    var open = 0.0
    var alert = 0.0
    var scan = 0.0
}
