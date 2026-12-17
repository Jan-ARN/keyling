import AppKit
import SwiftUI

/// Short lines lying along the contours of a shape, in one Canvas. At rest they drift slowly,
/// scanning sweeps a band down, unlocked turns them to point out of the shape in the accent,
/// alert tilts them in a slow rose ripple, and working turns them inward with waves running
/// into the shape. With Reduce Motion it draws one still frame per state and crossfades.
///
/// The timeline only runs while the art is on screen (see MotionGate) and scrolled into view.
struct FieldArt: View {
    enum State: Equatable, CaseIterable {
        case locked, scanning, unlocked, alert, working

        /// A state that can wait for hours: after a few seconds its motion holds still (the colour
        /// still tells the state) and plays again when the window comes back to the front. An alert
        /// waits like this too: Home and Watch show one until it is read, which can be all day.
        var isAmbient: Bool { self != .scanning && self != .working }

        fileprivate var target: FieldProgress {
            switch self {
            case .locked: FieldProgress()
            case .scanning: FieldProgress(scan: 1)
            case .unlocked: FieldProgress(open: 1)
            case .alert: FieldProgress(alert: 1)
            case .working: FieldProgress(gather: 1)
            }
        }
    }

    let shape: FieldShape
    let state: State
    /// At rest the field breathes slowly in this colour instead of lying still.
    var breath: Color?
    var label: String?
    /// A fixed moment, for render tests: the state is drawn settled at this time, without a timeline.
    var still: TimeInterval?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.self) private var environment
    @SwiftUI.State private var from = FieldProgress()
    @SwiftUI.State private var changedAt = Date.distantPast
    @SwiftUI.State private var appeared = false
    @SwiftUI.State private var scrolledIn = true

    init(_ shape: FieldShape, state: State, breath: Color? = nil, label: String? = nil, still: TimeInterval? = nil) {
        self.shape = shape
        self.state = state
        self.breath = breath
        self.label = label
        self.still = still
    }

    private var running: Bool { appeared && scrolledIn }

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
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
                    // A small motif's slow drift moves less per frame, so fewer frames read just as smooth.
                    // Anything that answers the user (a scan, work, an alert) gets the full 30.
                    MotionGate(isAmbient: state.isAmbient, restartOn: state) { moving in
                        let live = moving && running
                        TimelineView(.animation(minimumInterval: state.isAmbient && side < 160 ? 1 / 20 : 1 / 30, paused: !live)) { context in
                            // A paused clock's date predates a new state, so easing towards it would show the old one.
                            field(live ? progress(at: context.date) : state.target, time: context.date.timeIntervalSince(Self.epoch))
                        }
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
        .onScrollVisibilityChange(threshold: 0.05) { scrolledIn = $0 }
        .onAppear { appeared = true; from = state.target }
        .onDisappear { appeared = false }
        .onChange(of: state) { old, _ in
            let now = Date()
            from = Self.ease(from: from, to: old.target, since: changedAt, now: now)
            changedAt = now
        }
        .accessibilityElement()
        .accessibilityLabel(label ?? Self.label(state))
    }

    private func progress(at date: Date) -> FieldProgress {
        Self.ease(from: from, to: state.target, since: changedAt, now: date)
    }

    private func field(_ p: FieldProgress, time: TimeInterval) -> some View {
        Canvas { context, size in
            Self.draw(shape, in: &context, size: size, p: p, t: time, breath: breath, environment: environment)
        }
    }

    // MARK: Drawing

    private static let epoch = Date()
    /// The moment Reduce Motion shows: the drift has settled into a readable pattern by then.
    static let restingTime: TimeInterval = 4.2

    static func label(_ state: State) -> String {
        switch state {
        case .locked: "Locked"
        case .scanning: "Waiting for Touch ID"
        case .unlocked: "Unlocked"
        case .alert: "Watch alert"
        case .working: "Working"
        }
    }

    /// An exponential approach (95% there after about 0.75 s), as a closed form so a frame depends
    /// only on its date.
    fileprivate static func ease(from: FieldProgress, to target: FieldProgress, since start: Date, now: Date) -> FieldProgress {
        let k = exp(-4 * max(0, now.timeIntervalSince(start)))
        func mix(_ a: Double, _ b: Double) -> Double { b + (a - b) * k }
        return FieldProgress(open: mix(from.open, target.open), alert: mix(from.alert, target.alert),
                             scan: mix(from.scan, target.scan), gather: mix(from.gather, target.gather))
    }

    private static func mix(_ a: Color.Resolved, _ b: Color.Resolved, _ f: Double) -> Color.Resolved {
        let f = Float(min(1, max(0, f)))
        return Color.Resolved(red: a.red + (b.red - a.red) * f, green: a.green + (b.green - a.green) * f,
                              blue: a.blue + (b.blue - a.blue) * f, opacity: a.opacity + (b.opacity - a.opacity) * f)
    }

    /// Lines are grouped into this many opacity steps and each step is stroked as one path.
    private static let steps = 12

    fileprivate static func draw(_ shape: FieldShape, in context: inout GraphicsContext, size: CGSize, p: FieldProgress, t: Double,
                                 breath: Color?, environment: EnvironmentValues) {
        let side = min(size.width, size.height)
        guard side > 1 else { return }
        let scale = side / 600
        let grid = FieldShape.grid(for: side)
        let dashes = shape.dashes(grid)
        let spacing = FieldShape.span / Double(grid - 1)
        context.translateBy(x: size.width / 2, y: size.height / 2)
        context.scaleBy(x: scale, y: scale)

        func resolve(_ color: Color) -> Color.Resolved { color.resolve(in: environment) }
        let lit = max(p.open, p.gather)
        let rest = (1 - lit) * (1 - p.alert) * (1 - p.scan)
        let pulse = breath == nil ? 0 : rest * (0.5 + 0.5 * sin(t * 1.25))
        let restGlow = resolve(breath ?? Theme.muted)
        let lineColor = mix(mix(mix(resolve(Theme.art), restGlow, pulse * 0.35), resolve(Theme.accent), lit),
                            resolve(Theme.warning), p.alert)
        let glowColor = mix(mix(breath == nil ? resolve(Theme.muted) : restGlow, resolve(Theme.accentFill), max(lit, p.scan)),
                            resolve(Theme.warning), p.alert)

        let glow = p.open * 0.55 + p.gather * (0.4 + 0.1 * sin(t * 1.2)) + p.alert * (0.25 + 0.15 * sin(t * 1.5))
            + (breath == nil ? 0 : rest * (0.06 + 0.16 * pulse))
        if glow > 0.005 {
            let c = Color(glowColor), center = shape.glowCenter
            context.fill(Path(ellipseIn: CGRect(x: center.x - 190, y: center.y - 190, width: 380, height: 380)),
                         with: .radialGradient(Gradient(colors: [c.opacity(0.9 * glow), c.opacity(0)]),
                                               center: center, startRadius: 0, endRadius: 190))
        }

        let ys = (t * 0.42).truncatingRemainder(dividingBy: 1) * 680 - 340
        let rp = (t * 0.35).truncatingRemainder(dividingBy: 1) * 430
        // At least one point wide, so a small field does not dissolve into hairlines.
        let stroke = StrokeStyle(lineWidth: max(2, 1 / scale), lineCap: .round)
        let unit = spacing / 22
        // Working turns the lines halfway between along and into the shape: a slow vortex.
        let along = 1 - p.open - 0.35 * p.gather, across = p.open - 0.8 * p.gather
        var buckets = [Path](repeating: Path(), count: steps + 1)
        for o in dashes {
            let a = sin(o.x * 0.018 + t * 0.7) * cos(o.y * 0.021 - t * 0.5) * 0.35 * (1 - p.alert)
                + p.alert * sin(o.r * 0.04 - t * 1.2) * 0.2
            var tx = -o.ny * along + o.nx * across, ty = o.nx * along + o.ny * across
            let mm = hypot(tx, ty) == 0 ? 1 : hypot(tx, ty)
            tx /= mm; ty /= mm
            let dx = tx * cos(a) - ty * sin(a), dy = tx * sin(a) + ty * cos(a)
            let near = exp(-abs(o.d) / 70)
            var len = 7.5 * unit * (0.55 + 0.45 * near)
            let band = exp(-pow((o.y - ys) / 26, 2)) * p.scan, ring = exp(-pow((o.r - rp) / 24, 2)) * p.alert
            let wave = p.open * 0.7 * pow(sin(o.r * 0.045 - t * 3.2), 2)
            let inflow = p.gather * 0.6 * pow(sin(o.d * 0.05 + t * 1.5), 2)
            var op: Double
            if o.d < 0 {
                let fill = p.gather * (0.45 + 0.25 * sin(t * 1.2 - o.y * 0.02))
                len *= p.open * 1.25 + band * 0.6 + fill * 1.6
                op = p.open * 0.95 + band * 0.5 + fill
            } else {
                len *= 1 + wave + inflow + 1.8 * band + 1.4 * ring
                op = (0.16 + 0.72 * near) * (1 - 0.5 * p.scan) * (1 + 0.3 * pulse * near) + band * 0.9 + ring * 0.85
                    + wave * 0.25 + inflow * 0.3
            }
            op = min(1, op * max(0, min(1, (330 - o.r) / 90)))
            guard op > 0.01, len > 0.05 else { continue }
            let step = Int((op * Double(steps)).rounded(.up))
            buckets[step].move(to: CGPoint(x: o.x - dx * len, y: o.y - dy * len))
            buckets[step].addLine(to: CGPoint(x: o.x + dx * len, y: o.y + dy * len))
        }
        let ink = Color(lineColor)
        for step in 1...steps where !buckets[step].isEmpty {
            context.stroke(buckets[step], with: .color(ink.opacity(Double(step) / Double(steps))), style: stroke)
        }

        if p.gather > 0.01 {
            context.fill(shape.edge, with: .color(ink.opacity(p.gather * (0.3 + 0.1 * sin(t * 1.2)))))
        }
        let edgeOpacity = min(1, 0.35 + 0.5 * p.scan + 0.4 * lit + 0.25 * pulse)
        context.stroke(shape.edge, with: .color(Color(glowColor).opacity(edgeOpacity)),
                       style: StrokeStyle(lineWidth: max(1.2, 0.9 / scale), dash: [3, 7].map { $0 * max(1, 0.5 / scale) },
                                          dashPhase: -t * 24 * (1 - 1.5 * p.gather)))
    }
}

/// How far the field has moved toward each state, 0...1.
private struct FieldProgress: Equatable {
    var open = 0.0
    var alert = 0.0
    var scan = 0.0
    var gather = 0.0
}

/// What a field is drawn around: a signed distance (negative inside) in a 600-unit square centred
/// on the origin, and the dashed outline drawn on top.
final class FieldShape: @unchecked Sendable {
    struct Dash {
        let x, y, d, nx, ny, r, k: Double
    }

    let distance: (Double, Double) -> Double
    let edge: Path
    /// `edge` as straight segments (ax, ay, bx, by), for the living field's shader.
    let segments: [Float]
    let glowCenter: CGPoint
    private let lock = NSLock()
    private var grids: [Int: [Dash]] = [:]

    init(edge: Path, glowCenter: CGPoint = .zero, distance: @escaping (Double, Double) -> Double) {
        self.distance = distance
        self.edge = edge
        segments = Self.segments(of: edge)
        self.glowCenter = glowCenter
    }

    /// Each subpath closed, curves cut into eight straight pieces.
    static func segments(of path: Path) -> [Float] {
        var out: [Float] = []
        var start = CGPoint.zero, last = CGPoint.zero
        func line(to p: CGPoint) {
            out += [Float(last.x), Float(last.y), Float(p.x), Float(p.y)]
            last = p
        }
        func curve(_ point: (Double) -> CGPoint) {
            for k in 1...8 { line(to: point(Double(k) / 8)) }
        }
        path.forEach { element in
            switch element {
            case .move(let p):
                if last != start { line(to: start) }
                start = p; last = p
            case .line(let p): line(to: p)
            case .quadCurve(let p, let c):
                let a = last
                curve { t in
                    let u = 1 - t
                    return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * p.x, y: u * u * a.y + 2 * u * t * c.y + t * t * p.y)
                }
            case .curve(let p, let c1, let c2):
                let a = last
                curve { t in
                    let u = 1 - t
                    return CGPoint(x: u * u * u * a.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * p.x,
                                   y: u * u * u * a.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * p.y)
                }
            case .closeSubpath: line(to: start)
            }
        }
        if last != start { line(to: start) }
        return out
    }

    /// The width the dashes cover, in the 600-unit space.
    static let span = 572.0

    /// Fewer, longer lines when small, so the field stays a field of lines and not a grey blur.
    static func grid(for side: CGFloat) -> Int {
        side >= 200 ? 27 : side >= 110 ? 19 : 13
    }

    func dashes(_ n: Int) -> [Dash] {
        lock.lock()
        defer { lock.unlock() }
        if let cached = grids[n] { return cached }
        let s = Self.span / Double(n - 1), h = Self.span / 2, e = 0.01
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
        grids[n] = out
        return out
    }

    /// The signed distance to a closed polygon: negative inside, by the even-odd rule.
    static func polygonDistance(_ points: [CGPoint], _ x: Double, _ y: Double) -> Double {
        var best = Double.infinity, inside = false
        var j = points.count - 1
        for i in points.indices {
            let a = points[j], b = points[i]
            let ex = b.x - a.x, ey = b.y - a.y, wx = x - a.x, wy = y - a.y
            let f = max(0, min(1, (wx * ex + wy * ey) / max(ex * ex + ey * ey, 1e-9)))
            best = min(best, hypot(wx - ex * f, wy - ey * f))
            if (a.y > y) != (b.y > y), x < a.x + (y - a.y) / (b.y - a.y) * ex { inside.toggle() }
            j = i
        }
        return inside ? -best : best
    }

    static func polygon(_ points: [CGPoint]) -> Path {
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        return path
    }
}

extension FieldShape {
    /// Watch's shield: a crest across the top, sides that curve in to a point.
    static let shield: FieldShape = {
        var points: [CGPoint] = []
        let top = -150.0, bottom = 170.0, width = 138.0, shoulder = -122.0
        for i in 0...24 {
            let x = -width + Double(i) / 24 * 2 * width
            points.append(CGPoint(x: x, y: top + (shoulder - top) * pow(x / width, 2)))
        }
        for i in 1...32 {
            let u = Double(i) / 32
            let y = shoulder + (bottom - shoulder) * u
            points.append(CGPoint(x: width * pow(1 - pow(u, 2.4), 0.62), y: y))
        }
        for p in points.dropFirst(25).reversed().dropFirst() {
            points.append(CGPoint(x: -p.x, y: p.y))
        }
        let outline = points
        return FieldShape(edge: polygon(outline), glowCenter: CGPoint(x: 0, y: -6)) { polygonDistance(outline, $0, $1) }
    }()

    /// A person, for logins: a round head over rounded shoulders.
    static let person: FieldShape = {
        let head = CGPoint(x: 0, y: -78), headRadius = 62.0
        let body = CGPoint(x: 0, y: 150), rx = 128.0, ry = 112.0
        var edge = Path(ellipseIn: CGRect(x: head.x - headRadius, y: head.y - headRadius, width: headRadius * 2, height: headRadius * 2))
        edge.move(to: CGPoint(x: -rx, y: body.y))
        edge.addArc(center: .zero, radius: 1, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false,
                    transform: CGAffineTransform(translationX: body.x, y: body.y).scaledBy(x: rx, y: ry))
        edge.closeSubpath()
        return FieldShape(edge: edge, glowCenter: CGPoint(x: 0, y: 10)) { x, y in
            let h = hypot(x - head.x, y - head.y) - headRadius
            let e = (hypot((x - body.x) / rx, (y - body.y) / ry) - 1) * min(rx, ry)
            return min(h, max(e, y - body.y))
        }
    }()
}
