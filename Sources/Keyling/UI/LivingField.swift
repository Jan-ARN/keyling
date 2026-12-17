import Metal
import SwiftUI

/// Keyling's living field: a slow light behind a page that tells its state. A mesh gradient in the
/// Theme colours drifts, short lines flow over it, and a keyhole (or any FieldShape) sits in it as
/// a lens: dark while locked, lit while open. Working pulls the light and the lines into the lens,
/// success blooms green out of it, an alert sends a rose shockwave, a failure a weaker rose one.
///
/// Every mood but working settles: after a few seconds the timeline pauses and the last frame stays
/// (MotionGate), so a page left open all day costs nothing. With Reduce Motion each mood is one
/// still frame, crossfaded. Cards go on top of it; it never carries text.
///
/// The lens, the shockwave, the bloom and the colour shift are one Metal pass over the drawn field
/// (LivingField.metal). Without a usable metallib the same look is drawn with SwiftUI parts.
struct LivingField: View {
    enum Mood: Equatable, CaseIterable {
        case locked, unlocked, working, success, alert, failure

        /// Working lasts as long as the work; every other mood holds still after a few seconds.
        var isAmbient: Bool { self != .working }
    }

    let mood: Mood
    var shape: FieldShape = .keyhole
    /// Where the lens sits, as a fraction of the field's size.
    var lens = UnitPoint(x: 0.75, y: 0.45)
    /// The lens shape's height in points.
    var lensHeight: CGFloat = 120
    /// How far the work has come, 0...1. More progress gathers more light into the lens.
    var progress: Double = 0
    /// At rest the light takes this colour instead of the accent (Watch rests in green).
    var restingHue: Color?
    /// Away from the lens a veil calms the field, for text that sits on it rather than on a card.
    var veiled = false
    /// A fixed moment, for render tests: the mood is drawn settled at this time, without a timeline.
    /// A mood with a one-shot effect shows it 0.7 s in.
    var still: TimeInterval?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.self) private var environment
    @State private var from = FieldLevels()
    @State private var changedAt = Date.distantPast
    @State private var kick: Kick?
    @State private var appeared = false
    @State private var scrolledIn = true

    private var running: Bool { appeared && scrolledIn }
    private var target: FieldLevels { FieldLevels(mood, progress: progress) }

    var body: some View {
        Group {
            if let still {
                frame(target, time: still, kick: Kick(from: nil, to: mood, at: .distantPast), age: 0.7)
            } else if reduceMotion {
                ZStack {
                    frame(target, time: Self.restingTime, kick: nil, age: 0)
                        .id(mood)
                        .transition(.opacity)
                }
                .animation(.easeInOut(duration: 0.5), value: mood)
            } else {
                // In a hosting view of its own: each frame changes only that view, so the window's
                // hosting view does not measure the whole page again thirty times a second.
                SeparateHosting(environment: environment, content: MotionGate(isAmbient: mood.isAmbient, restartOn: mood) { moving in
                    let live = moving && running
                    TimelineView(.animation(minimumInterval: 1 / 30, paused: !live)) { context in
                        // A paused clock's date predates a new mood, so easing towards it would show the old one.
                        let levels = live ? FieldLevels.ease(from: from, to: target, since: changedAt, now: context.date) : target
                        frame(levels, time: context.date.timeIntervalSince(Self.epoch), kick: live ? kick : nil,
                              age: kick.map { context.date.timeIntervalSince($0.at) } ?? 0)
                    }
                })
            }
        }
        .onScrollVisibilityChange(threshold: 0.05) { scrolledIn = $0 }
        .onAppear { appeared = true; from = target }
        .onDisappear { appeared = false }
        .onChange(of: mood) { old, new in
            let now = Date()
            from = FieldLevels.ease(from: from, to: FieldLevels(old, progress: progress), since: changedAt, now: now)
            changedAt = now
            kick = Kick(from: old, to: new, at: now)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private static let epoch = Date()
    /// The moment Reduce Motion shows.
    static let restingTime: TimeInterval = 7.3

    // MARK: Frame

    private func frame(_ p: FieldLevels, time t: Double, kick: Kick?, age: Double) -> some View {
        let palette = FieldPalette(p, restingHue: restingHue, dark: colorScheme == .dark, environment: environment)
        let shot = kick.flatMap { $0.effect(age: age) }
        return GeometryReader { geo in
            let size = geo.size
            let center = CGPoint(x: lens.x * size.width, y: lens.y * size.height)
            if let shader = FieldShader.library {
                ZStack {
                    mesh(p, palette: palette, t: t)
                    Canvas { context, size in
                        Self.drawLines(in: &context, size: size, lens: center, lensHeight: lensHeight, p: p, t: t, palette: palette)
                    }
                }
                // Drawn on the GPU before the shader reads it: without this the lines went through
                // Core Graphics and the shader path cost more than the SwiftUI one.
                .drawingGroup()
                .layerEffect(fieldShader(shader, p, palette: palette, shot: shot, size: size, center: center),
                             maxSampleOffset: CGSize(width: lensHeight * 0.6 + 8, height: lensHeight * 0.6 + 8))
            } else {
                drawnFrame(p, palette: palette, shot: shot, t: t, size: size, center: center)
            }
        }
    }

    private func fieldShader(_ library: ShaderLibrary, _ p: FieldLevels, palette: FieldPalette, shot: Kick.Effect?,
                             size: CGSize, center: CGPoint) -> Shader {
        let box = shape.edge.boundingRect
        let unit = lensHeight / max(box.height, 1)
        let lensBox = Self.lensPath(shape, at: center, height: lensHeight).boundingRect.insetBy(dx: -6, dy: -6)
        let bloom = (shot?.bloom ?? 0) > 0.004 ? shot?.bloom ?? 0 : 0
        let ring = (shot?.radius ?? 0) > 0 && (shot?.strength ?? 0) > 0.01
        return Shader(function: ShaderFunction(library: library, name: "livingField"), arguments: [
            .float2(center), .float(lensHeight), .float2(box.midX, box.midY), .float(unit),
            .float4(lensBox.minX, lensBox.minY, lensBox.maxX, lensBox.maxY), .floatArray(shape.segments),
            .float(p.lensOpen), .float(palette.dark ? 0.12 + 0.6 * p.lensOpen : 0.08 + 0.4 * p.lensOpen),
            .float(0.10 + 0.35 * p.lensOpen + 0.3 * p.alert), .float(veiled ? 1 : 0), .float(!veiled && palette.dark ? 1 : 0),
            .float2(size),
            .color(Color(palette.base)), .color(Color(palette.hue)), .color(Color(palette.rim)),
            .float(ring ? shot?.radius(in: size) ?? 0 : 0), .float(ring ? shot?.strength ?? 0 : 0),
            .float(bloom), .float(palette.dark ? bloom : 0), .color(shot.map { Color($0.color(palette)) } ?? .clear),
        ])
    }

    /// The same frame from SwiftUI parts, for when the shader library can't be loaded.
    private func drawnFrame(_ p: FieldLevels, palette: FieldPalette, shot: Kick.Effect?, t: Double, size: CGSize,
                            center: CGPoint) -> some View {
        let dark = palette.dark
        let lensPath = Self.lensPath(shape, at: center, height: lensHeight)
        return ZStack {
            mesh(p, palette: palette, t: t)
            // The lens: the field behind it, magnified, darkened while locked and lit while open.
            ZStack {
                mesh(p, palette: palette, t: t).scaleEffect(1.8, anchor: lens)
                Color(palette.base).opacity(0.62 * (1 - 0.55 * p.lensOpen))
                RadialGradient(colors: [Color(palette.hue), Color(palette.hue).opacity(0.35)], center: lens,
                               startRadius: 0, endRadius: lensHeight * 0.7)
                    .opacity(dark ? 0.12 + 0.6 * p.lensOpen : 0.08 + 0.4 * p.lensOpen)
            }
            .clipShape(lensPath)
            Canvas { context, size in
                Self.drawLines(in: &context, size: size, lens: center, lensHeight: lensHeight, p: p, t: t, palette: palette)
                Self.drawLight(in: &context, size: size, lens: center, lensHeight: lensHeight, path: lensPath, p: p, shot: shot, palette: palette)
            }
            if veiled {
                RadialGradient(colors: [Color(palette.base).opacity(0), Color(palette.base).opacity(0.6)], center: lens,
                               startRadius: lensHeight * 0.7, endRadius: lensHeight * 3)
            } else if dark {
                RadialGradient(colors: [.clear, Color(palette.base).opacity(0.45)], center: .center,
                               startRadius: min(size.width, size.height) * 0.3, endRadius: max(size.width, size.height) * 0.8)
            }
        }
        // One Metal pass for the whole frame: a Canvas this big drawn by Core Graphics cost a
        // full core while the field moved.
        .drawingGroup()
    }

    /// A 4×4 mesh: the corners hold still, the rest drift slowly and lean into the lens while working.
    private func mesh(_ p: FieldLevels, palette: FieldPalette, t: Double) -> some View {
        var points: [SIMD2<Float>] = []
        var colors: [Color] = []
        let lx = Double(lens.x), ly = Double(lens.y)
        let level = 0.10 + 0.30 * p.open + 0.35 * p.energy + 0.15 * p.alert + 0.15 * p.ok
        for j in 0..<4 {
            for i in 0..<4 {
                var x = Double(i) / 3, y = Double(j) / 3
                let edgeX = i == 0 || i == 3, edgeY = j == 0 || j == 3
                if !edgeX { x += 0.07 * sin(t * (0.11 + 0.03 * Double(i)) + Double(j) * 1.7) }
                if !edgeY { y += 0.06 * cos(t * (0.13 + 0.025 * Double(j)) + Double(i) * 2.3) }
                if !edgeX && !edgeY {
                    let pull = 0.35 * p.gather
                    x += (lx - x) * pull
                    y += (ly - y) * pull
                }
                points.append(SIMD2(Float(x), Float(y)))
                let near = exp(-hypot(x - lx, y - ly) * 2.2)
                let shimmer = 0.6 + 0.4 * sin(t * 0.2 + Double(i) * 1.3 + Double(j) * 2.1)
                let weight = (0.3 + 0.7 * near) * shimmer
                let hue = (i + j).isMultiple(of: 2) ? palette.hue : palette.hue2
                colors.append(Color(palette.base.mixed(with: hue, by: min(0.85, level * weight * (palette.dark ? 1.7 : 1.1)))))
            }
        }
        return MeshGradient(width: 4, height: 4, points: points, colors: colors, smoothsColors: true)
    }

    /// The keyhole (or another shape) placed at `center`, `height` points tall.
    static func lensPath(_ shape: FieldShape, at center: CGPoint, height: CGFloat) -> Path {
        let box = shape.edge.boundingRect
        guard box.height > 0 else { return Path() }
        let scale = height / box.height
        return shape.edge.applying(CGAffineTransform(translationX: center.x, y: center.y)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -box.midX, y: -box.midY))
    }

    // MARK: Lines

    /// One short line per particle, in two strokes: near the lens brighter. A line's place is a
    /// function of time alone, so any frame can be drawn without the ones before it.
    private static func drawLines(in context: inout GraphicsContext, size: CGSize, lens: CGPoint, lensHeight: CGFloat,
                                  p: FieldLevels, t: Double, palette: FieldPalette) {
        let count = max(40, min(220, Int(size.width * size.height / 2600)))
        var far = Path(), near = Path()
        let nearRadius = Double(lensHeight) * 1.6
        for i in 0..<count {
            guard let (a, step) = dash(i, t: t, size: size, lens: lens, p: p) else { continue }
            let speed = hypot(step.dx, step.dy) / headingWindow
            let length = 2.5 + min(9, speed * 0.08)
            let m = max(hypot(step.dx, step.dy), 0.0001)
            let ux = step.dx / m * length, uy = step.dy / m * length
            let isNear = hypot(a.x - lens.x, a.y - lens.y) < nearRadius
            if isNear {
                near.move(to: CGPoint(x: a.x - ux, y: a.y - uy)); near.addLine(to: CGPoint(x: a.x + ux, y: a.y + uy))
            } else {
                far.move(to: CGPoint(x: a.x - ux, y: a.y - uy)); far.addLine(to: CGPoint(x: a.x + ux, y: a.y + uy))
            }
        }
        let alpha = 0.16 + 0.3 * p.open + 0.3 * p.energy + 0.25 * p.alert + 0.2 * p.ok
        let ink = Color(palette.line)
        let style = StrokeStyle(lineWidth: 1.5, lineCap: .round)
        context.stroke(far, with: .color(ink.opacity(min(0.95, alpha))), style: style)
        context.stroke(near, with: .color(ink.opacity(min(0.95, alpha * 1.7))), style: style)
    }

    /// A line points along where it went in the last 0.4 s: over one frame, a line slowing down
    /// or being pulled into the lens could swing round within a few frames.
    static let headingWindow = 0.4

    /// Where line `i` is and how far it came in the heading window; nil while it jumps (round an
    /// edge, or starting a gather over), which has no heading.
    static func dash(_ i: Int, t: Double, size: CGSize, lens: CGPoint, p: FieldLevels) -> (CGPoint, CGVector)? {
        let a = position(i, t: t, size: size, lens: lens, p: p)
        let b = position(i, t: t - headingWindow, size: size, lens: lens, p: p)
        let step = CGVector(dx: a.x - b.x, dy: a.y - b.y)
        return hypot(step.dx, step.dy) > 30 ? nil : (a, step)
    }

    /// Each line drifts at a steady 8 points a second; a slow sway (2.5 points a second at most)
    /// bends its heading over many seconds without ever turning it round, so no line circles.
    /// Nothing here may scale with time by a level that changes, or a line would jump as it eases.
    static func position(_ i: Int, t: Double, size: CGSize, lens: CGPoint, p: FieldLevels) -> CGPoint {
        // Working: a share of the lines is drawn into the lens on a gentle curve, each on its own
        // twelve-second cycle, and starts over. A gathered line leaves its drift where its cycle
        // began, and a line is either gathered or drifting: mixing the two motions, they stalled
        // and spun where they cancelled out.
        guard gathers(i, p) else { return drift(i, t: t, size: size) }
        let rate = 1 / 12.0
        let cycle = (t * rate + hash(i, 4)).truncatingRemainder(dividingBy: 1)
        let origin = drift(i, t: t - cycle / rate, size: size)
        let pull = cycle * cycle * (3 - 2 * cycle)
        let angle = pull * 0.5, keep = 1 - 0.92 * pull
        let rx = (origin.x - lens.x) * keep, ry = (origin.y - lens.y) * keep
        return CGPoint(x: lens.x + rx * cos(angle) - ry * sin(angle), y: lens.y + rx * sin(angle) + ry * cos(angle))
    }

    static func gathers(_ i: Int, _ p: FieldLevels) -> Bool { hash(i, 5) < p.gather }

    private static func drift(_ i: Int, t: Double, size: CGSize) -> CGPoint {
        let w = Double(size.width), h = Double(size.height)
        let heading = hash(i, 2) * 2 * .pi, phase = hash(i, 3) * 2 * .pi
        var x = hash(i, 0) * (w + 20) + cos(heading) * 8 * t + 10 * sin(t * 0.25 + phase)
        var y = hash(i, 1) * (h + 20) + sin(heading) * 8 * t + 10 * cos(t * 0.21 + phase)
        x = x.truncatingRemainder(dividingBy: w + 20); if x < 0 { x += w + 20 }
        y = y.truncatingRemainder(dividingBy: h + 20); if y < 0 { y += h + 20 }
        return CGPoint(x: x - 10, y: y - 10)
    }

    /// A fixed pseudo-random number in 0..<1 for line `i`, slot `k`.
    private static func hash(_ i: Int, _ k: Int) -> Double {
        let v = sin(Double(i) * 12.9898 + Double(k) * 78.233) * 43758.5453
        return v - v.rounded(.down)
    }

    // MARK: Light

    private static func drawLight(in context: inout GraphicsContext, size: CGSize, lens: CGPoint, lensHeight: CGFloat, path: Path,
                                  p: FieldLevels, shot: Kick.Effect?, palette: FieldPalette) {
        let rim = 0.10 + 0.35 * p.lensOpen + 0.3 * p.alert
        context.stroke(path, with: .color(Color(palette.rim).opacity(rim * 0.35)), style: StrokeStyle(lineWidth: 6, lineJoin: .round))
        context.stroke(path, with: .color(Color(palette.rim).opacity(min(1, rim * 1.6))), style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
        guard let shot else { return }
        let color = Color(shot.color(palette))
        if shot.bloom > 0.004 {
            let r = Double(lensHeight) * 2.6
            context.fill(Path(ellipseIn: CGRect(x: lens.x - r, y: lens.y - r, width: 2 * r, height: 2 * r)),
                         with: .radialGradient(Gradient(colors: [color.opacity(0.75 * shot.bloom), color.opacity(0)]),
                                               center: lens, startRadius: 0, endRadius: r))
            if palette.dark {
                let core = Double(lensHeight) * 0.6
                context.fill(Path(ellipseIn: CGRect(x: lens.x - core, y: lens.y - core, width: 2 * core, height: 2 * core)),
                             with: .radialGradient(Gradient(colors: [.white.opacity(0.45 * shot.bloom), .white.opacity(0)]),
                                                   center: lens, startRadius: 0, endRadius: core))
            }
        }
        if shot.radius > 0, shot.strength > 0.01 {
            let r = shot.radius(in: size)
            let ring = Path(ellipseIn: CGRect(x: lens.x - r, y: lens.y - r, width: 2 * r, height: 2 * r))
            for (width, opacity) in [(22.0, 0.12), (9.0, 0.25), (2.0, 0.6)] {
                context.stroke(ring, with: .color(color.opacity(opacity * shot.strength)), lineWidth: width)
            }
        }
    }
}

/// How far the field has moved toward each part of a mood, 0...1.
struct FieldLevels: Equatable {
    var energy = 0.04, open = 0.0, alert = 0.0, gather = 0.0, ok = 0.0, fail = 0.0, lensOpen = 0.0

    init() {}

    init(_ mood: LivingField.Mood, progress: Double = 0) {
        let p = min(max(progress, 0), 1)
        switch mood {
        case .locked: break
        case .unlocked: (energy, open, lensOpen) = (0.14, 1, 1)
        case .working: (energy, open, gather, lensOpen) = (0.3 + 0.6 * p, 0.6, 0.25 + 0.65 * p, 0.5 + 0.5 * p)
        case .success: (energy, open, ok, lensOpen) = (0.2, 1, 1, 1)
        case .alert: (energy, open, alert, lensOpen) = (0.22, 0.3, 1, 0.6)
        case .failure: (energy, open, fail, lensOpen) = (0.06, 0.1, 1, 0.2)
        }
    }

    /// An exponential approach (95% there after about 1.4 s), as a closed form so a frame depends
    /// only on its date.
    static func ease(from: FieldLevels, to target: FieldLevels, since start: Date, now: Date) -> FieldLevels {
        let k = exp(-2.2 * max(0, now.timeIntervalSince(start)))
        func mix(_ a: Double, _ b: Double) -> Double { b + (a - b) * k }
        var out = FieldLevels()
        out.energy = mix(from.energy, target.energy)
        out.open = mix(from.open, target.open)
        out.alert = mix(from.alert, target.alert)
        out.gather = mix(from.gather, target.gather)
        out.ok = mix(from.ok, target.ok)
        out.fail = mix(from.fail, target.fail)
        out.lensOpen = mix(from.lensOpen, target.lensOpen)
        return out
    }
}

/// The one-shot effect a change of mood sets off: a bloom out of the lens, a ring running outward, or both.
struct Kick: Equatable {
    enum Tone { case accent, rose, green }

    let bloom: Double
    let ring: Double
    let tone: Tone
    let at: Date

    init?(from old: LivingField.Mood?, to new: LivingField.Mood, at: Date) {
        switch new {
        case .success: (bloom, ring, tone) = (1, 0.8, .green)
        case .unlocked where old != .unlocked: (bloom, ring, tone) = (0.5, 0, .accent)
        case .alert: (bloom, ring, tone) = (0, 1.2, .rose)
        case .failure: (bloom, ring, tone) = (0.25, 0.7, .rose)
        default: return nil
        }
        self.at = at
    }

    struct Effect {
        let bloom: Double
        /// How far the ring has run, as a share of the field's longer side; 0 for no ring.
        let radius: Double
        let strength: Double
        let tone: Tone

        func radius(in size: CGSize) -> Double { radius * Double(max(size.width, size.height)) }

        func color(_ palette: FieldPalette) -> Color.Resolved {
            switch tone {
            case .accent: palette.hue
            case .rose: palette.rose
            case .green: palette.green
            }
        }
    }

    /// What is left of it `age` seconds in; nil once it has died out (3.2 s).
    func effect(age: Double) -> Effect? {
        guard age >= 0, age < 3.2 else { return nil }
        return Effect(bloom: bloom * exp(-1.6 * age), radius: ring > 0 ? age * 0.5 : 0,
                      strength: ring * exp(-1.1 * age), tone: tone)
    }
}

/// The field's colours for one frame, from the Theme tokens.
struct FieldPalette {
    let dark: Bool
    let base, hue, hue2, line, rim, rose, green: Color.Resolved

    init(_ p: FieldLevels, restingHue: Color?, dark: Bool, environment: EnvironmentValues) {
        func resolve(_ color: Color) -> Color.Resolved { color.resolve(in: environment) }
        self.dark = dark
        base = resolve(Theme.background)
        rose = resolve(Theme.warning)
        green = resolve(Theme.ok)
        let lit = min(1, p.open + p.energy * 2)
        let rest = resolve(restingHue ?? Theme.accentFill)
        let accent = rest.mixed(with: resolve(Theme.accentFill), by: restingHue == nil ? 0 : lit)
        let warm = min(1, p.alert * 0.85 + p.fail * 0.7)
        hue = accent.mixed(with: rose, by: warm).mixed(with: green, by: p.ok * 0.8)
        let second = resolve(restingHue ?? Theme.accentDeep).mixed(with: resolve(Theme.accentDeep), by: restingHue == nil ? 0 : lit)
        hue2 = second.mixed(with: rose, by: warm).mixed(with: green, by: p.ok * 0.8)
        let ink = resolve(restingHue ?? Theme.accent).mixed(with: resolve(Theme.accent), by: restingHue == nil ? 0 : lit)
        line = ink.mixed(with: rose, by: min(1, p.alert * 0.9 + p.fail * 0.8)).mixed(with: green, by: p.ok * 0.85)
        rim = (dark ? Color.Resolved(red: 0.85, green: 0.9, blue: 1) : resolve(Theme.art)).mixed(with: hue, by: 0.5)
    }
}

extension Color.Resolved {
    func mixed(with other: Color.Resolved, by fraction: Double) -> Color.Resolved {
        let f = Float(min(1, max(0, fraction)))
        return Color.Resolved(red: red + (other.red - red) * f, green: green + (other.green - green) * f,
                              blue: blue + (other.blue - blue) * f, opacity: opacity + (other.opacity - opacity) * f)
    }
}

/// Where a banner's lens sits: its centre this many points in from one side, halfway down.
enum BannerLens {
    case leading(CGFloat), trailing(CGFloat)

    func point(in size: CGSize) -> UnitPoint {
        let w = max(size.width, 1)
        switch self {
        case .leading(let inset): return UnitPoint(x: inset / w, y: 0.5)
        case .trailing(let inset): return UnitPoint(x: 1 - inset / w, y: 0.5)
        }
    }
}

extension View {
    /// Content on a living field, in a card's shape: the field shows through, the content stays
    /// crisp.
    func fieldBanner(_ mood: LivingField.Mood, shape: FieldShape = .keyhole, lens: BannerLens = .trailing(64),
                     lensHeight: CGFloat = 64, progress: Double = 0, restingHue: Color? = nil) -> some View {
        background {
            GeometryReader { geo in
                ZStack {
                    Theme.background
                    LivingField(mood: mood, shape: shape, lens: lens.point(in: geo.size), lensHeight: lensHeight, progress: progress,
                                restingHue: restingHue, veiled: true)
                }
            }
        }
        .clipShape(.rect(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(Theme.stroke, lineWidth: 0.5)
        }
    }
}

/// SwiftUI content in an NSHostingView of its own that takes the size it is given, with the
/// surrounding environment. ImageRenderer cannot draw it.
struct SeparateHosting<Content: View>: NSViewRepresentable {
    let environment: EnvironmentValues
    let content: Content

    func makeNSView(context: Context) -> NSHostingView<AnyView> {
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        return host
    }

    func updateNSView(_ host: NSHostingView<AnyView>, context: Context) { host.rootView = root }

    private var root: AnyView { AnyView(content.environment(\.self, environment)) }
}

/// The field's Metal library, checked once: nil if it is missing or lacks the field's function.
/// The app carries it as Contents/Resources/default.metallib (build.sh); `swift build` and the
/// tests leave it in SwiftPM's resource bundle beside the binary.
enum FieldShader {
    static let library: ShaderLibrary? = {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            if let library = try? device.makeLibrary(URL: url), library.functionNames.contains("livingField") {
                return ShaderLibrary(url: url)
            }
        }
        return nil
    }()

    private final class Anchor {}

    private static var candidates: [URL] {
        if Bundle.main.bundleURL.pathExtension == "app" {
            // Only inside the signed app: never a library from a folder beside it.
            return [Bundle.main.resourceURL?.appendingPathComponent("default.metallib")].compactMap(\.self)
        }
        return [Bundle.main.bundleURL, Bundle(for: Anchor.self).bundleURL.deletingLastPathComponent()].map {
            $0.appendingPathComponent("keyling_Keyling.bundle/Contents/Resources/default.metallib")
        }
    }
}

