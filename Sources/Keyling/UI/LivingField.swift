import Metal
import os
import SwiftUI

/// Keyling's living field: slow marbled light behind a page that tells its state, ported from the
/// Living Field mockup. A Metal shader draws domain-warped noise with a keyhole (or any FieldShape)
/// lens in it: dim while locked, filled with light while open. Short lines flow over it along a
/// noise field. Working pulls light and lines into the lens, success blooms green out of it with a
/// green ripple, an alert sends a rose shockwave, a failure a weaker rose one.
///
/// Like the mockup's Field, it is a small simulation stepped once a frame (FieldEngine): levels
/// ease towards the mood, one-shots decay, and once a resting mood has held for a few seconds the
/// drift slows to nothing and the timeline pauses, keeping the last frame. With Reduce Motion each
/// mood is one still frame, crossfaded. Cards go on top of it; it never carries text.
struct LivingField: View {
    enum Mood: Equatable, CaseIterable {
        case locked, scanning, unlocked, working, success, alert, failure
        /// Watch with nothing to report: calm like locked, the lens lit in the page's resting hue.
        case guarding

        /// How long the mood keeps drifting before it may settle (the mockup's SETTLE_HOLD_MS);
        /// nil while work runs, which never settles.
        var hold: Double? {
            switch self {
            case .locked, .unlocked, .success, .guarding: 3
            case .alert: 6
            case .failure: 3.5
            case .scanning, .working: nil
            }
        }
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
    /// A one-shot ripple out of the lens (a queue entry approved, a search made); a new id fires it.
    var pulse: FieldPulse?
    /// Which page the field sits behind. A new page moves the field to its mood without the
    /// one-shot a change of state sets off, as the mockup's Field.attach.
    var page: AnyHashable = 0
    /// A fixed moment, for render tests: the mood is drawn settled at this time, without a timeline.
    /// An alert shows its shockwave 0.7 s in, as the mockup's still frame does.
    var still: TimeInterval?
    #if DEBUG
    /// One frame of a running engine, drawn as the window draws it: the animation filmstrip test.
    var frame: FieldFrame?
    #endif

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.self) private var environment
    @State private var engine = FieldEngine()
    @State private var settled = false
    @State private var appeared = false
    @State private var scrolledIn = true

    /// The mockup's `s`: the keyhole is 1.24 of it tall.
    private var unit: CGFloat { lensHeight / 1.24 }

    var body: some View {
        Group {
            if let fixed = debugFrame {
                GeometryReader { geo in draw(fixed, size: geo.size) }
            } else if let still {
                stillFrame(time: still)
            } else if reduceMotion {
                ZStack {
                    stillFrame(time: Self.restingTime)
                        .id(mood)
                        .transition(.opacity)
                }
                .animation(.easeInOut(duration: 0.6), value: mood)
            } else {
                // In a hosting view of its own: each frame changes only that view, so the window's
                // hosting view does not measure the whole page again thirty times a second.
                SeparateHosting(environment: environment, content: MotionGate { moving in
                    let live = moving && appeared && scrolledIn && !settled
                    TimelineView(.animation(minimumInterval: 1 / 30, paused: !live)) { context in
                        GeometryReader { geo in
                            let center = point(in: geo.size)
                            let now = context.date.timeIntervalSinceReferenceDate
                            let frame = engine.advance(to: live ? now : nil, size: geo.size, lens: center, unit: unit)
                            draw(frame, size: geo.size)
                                .onChange(of: frame.halted) { _, halted in if halted { settled = true } }
                        }
                    }
                })
            }
        }
        .onScrollVisibilityChange(threshold: 0.05) { scrolledIn = $0 }
        .onAppear {
            appeared = true
            engine.start(mood, progress: progress, now: Date.timeIntervalSinceReferenceDate)
        }
        .onDisappear { appeared = false }
        .onChange(of: PageMood(page: page, mood: mood)) { old, new in
            let now = Date.timeIntervalSinceReferenceDate
            if old.page == new.page {
                engine.set(new.mood, from: old.mood, progress: progress, now: now)
            } else {
                engine.move(to: new.mood, progress: progress, now: now)
            }
            settled = false
        }
        .onChange(of: lens) { settled = false }
        .onChange(of: progress) { _, new in
            engine.setProgress(new)
            settled = false
        }
        .onChange(of: pulse) { _, new in
            guard let new else { return }
            engine.pulse(new, now: Date.timeIntervalSinceReferenceDate)
            settled = false
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var debugFrame: FieldFrame? {
        #if DEBUG
        frame
        #else
        nil
        #endif
    }

    /// The moment Reduce Motion shows.
    static let restingTime: TimeInterval = 7.3

    private func point(in size: CGSize) -> CGPoint { CGPoint(x: lens.x * size.width, y: lens.y * size.height) }

    private func stillFrame(time: TimeInterval) -> some View {
        GeometryReader { geo in
            let center = point(in: geo.size)
            let still = FieldEngine()
            let frame = still.settled(mood, progress: progress, time: time, size: geo.size, lens: center, unit: unit)
            draw(frame, size: geo.size)
        }
    }

    // MARK: Frame

    private func draw(_ f: FieldFrame, size: CGSize) -> some View {
        let center = f.lens
        return ZStack {
            if let library = FieldShader.library {
                Rectangle().fill(.black).colorEffect(shader(library, f, size: size, center: center))
            } else {
                fallback(f, center: center, size: size)
            }
            Canvas { context, _ in Self.drawLines(f, in: &context, lens: center, unit: unit) }
        }
    }

    private func shader(_ library: ShaderLibrary, _ f: FieldFrame, size: CGSize, center: CGPoint) -> Shader {
        let l = f.levels
        let box = shape.edge.boundingRect
        let isKeyhole = shape === FieldShape.keyhole
        let rest = restingHue.map { Color($0.resolve(in: environment)) } ?? .clear
        return Shader(function: ShaderFunction(library: library, name: "livingField"), arguments: [
            .float2(size), .float(f.time),
            .float(l.energy), .float(l.open), .float(l.alert), .float(l.gather), .float(f.okFlash), .float(l.fail),
            .float(l.lensOpen), .float(f.bloom),
            .float3(center.x, center.y, unit),
            .float4(center.x, center.y, f.rippleAge, f.rippleAmp), .color(Color(f.rippleColor)),
            .float(isKeyhole ? 0 : 1), .float2(box.midX, box.midY), .float(box.height / 1.24),
            .floatArray(shape.segments),
            .color(rest), .float(restingHue == nil ? 0 : 0.85 * (1 - min(1, l.open + l.energy * 2))),
            .float(veiled ? 1 : 0), .float(colorScheme == .dark ? 1 : 0),
        ])
    }

    /// The mockup's CSS fallback for a page without WebGL, for when the metallib can't be loaded.
    private func fallback(_ f: FieldFrame, center: CGPoint, size: CGSize) -> some View {
        ZStack {
            Theme.background
            RadialGradient(colors: [Theme.accentFill.opacity(0.35), .clear], center: UnitPoint(x: 0.7, y: 0.3),
                           startRadius: 0, endRadius: max(size.width, size.height) * 0.45)
            RadialGradient(colors: [Color(red: 0.6, green: 0.48, blue: 1).opacity(0.18), .clear], center: UnitPoint(x: 0.2, y: 0.8),
                           startRadius: 0, endRadius: max(size.width, size.height) * 0.6)
            Self.lensPath(shape, at: center, height: lensHeight)
                .fill(Theme.accentFill.opacity(0.12 + 0.6 * f.levels.lensOpen))
        }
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

    /// The mockup's drawParticles: one short line along each particle's heading, near the lens brighter.
    private static func drawLines(_ f: FieldFrame, in context: inout GraphicsContext, lens: CGPoint, unit: CGFloat) {
        let l = f.levels
        var far = Path(), near = Path()
        let nearRadius = Double(unit) * 3.2
        for p in f.particles {
            let length = 2.5 + min(9, hypot(p.vx, p.vy) * 0.08)
            let cx = cos(p.a) * length, cy = sin(p.a) * length
            let isNear = hypot(p.x - lens.x, p.y - lens.y) < nearRadius
            if isNear {
                near.move(to: CGPoint(x: p.x - cx, y: p.y - cy)); near.addLine(to: CGPoint(x: p.x + cx, y: p.y + cy))
            } else {
                far.move(to: CGPoint(x: p.x - cx, y: p.y - cy)); far.addLine(to: CGPoint(x: p.x + cx, y: p.y + cy))
            }
        }
        let rose = (1.0, 0.36, 0.52), green = (0.29, 0.87, 0.5)
        var c = (110.0 / 255, 170.0 / 255, 1.0)
        let warm = min(1, l.alert * 0.9 + l.fail * 0.8), ok = f.okFlash * 0.85
        c = (c.0 + (rose.0 - c.0) * warm, c.1 + (rose.1 - c.1) * warm, c.2 + (rose.2 - c.2) * warm)
        c = (c.0 + (green.0 - c.0) * ok, c.1 + (green.1 - c.1) * ok, c.2 + (green.2 - c.2) * ok)
        let ink = Color(red: c.0, green: c.1, blue: c.2)
        let alpha = 0.16 + 0.3 * l.open + 0.3 * l.energy + 0.25 * l.alert + 0.2 * f.okFlash
        let style = StrokeStyle(lineWidth: 1.5, lineCap: .round)
        context.stroke(far, with: .color(ink.opacity(min(0.95, alpha))), style: style)
        context.stroke(near, with: .color(ink.opacity(min(0.95, alpha * 1.7))), style: style)
    }
}

private struct PageMood: Equatable {
    let page: AnyHashable
    let mood: LivingField.Mood
}

/// A one-shot ripple out of the lens, fired when `id` changes (the mockup's Field.pulse).
struct FieldPulse: Equatable {
    enum Tone { case accent, rose, green }

    let id: Int
    var tone: Tone = .accent
    var amp: Double = 0.5
}

/// How far the field has moved toward each part of a mood, 0...1 (the mockup's TARGETS).
struct FieldLevels: Equatable {
    var energy = 0.04, open = 0.0, alert = 0.0, gather = 0.0, fail = 0.0, lensOpen = 0.0

    init() {}

    init(_ mood: LivingField.Mood, progress: Double = 0) {
        let p = min(max(progress, 0), 1)
        switch mood {
        case .locked: break
        case .scanning: (energy, open, gather, lensOpen) = (0.35, 0.4, 0.15, 0.5)
        case .unlocked, .success: (energy, open, lensOpen) = (0.14, 1, 1)
        case .working: (energy, open, gather, lensOpen) = (0.3 + 0.6 * p, 0.6, 0.25 + 0.65 * p, 0.5 + 0.5 * p)
        case .alert: (energy, open, alert, lensOpen) = (0.22, 0.3, 1, 0.6)
        case .failure: (energy, open, fail, lensOpen) = (0.06, 0.1, 1, 0.2)
        case .guarding: lensOpen = 0.8
        }
    }

    static let keys: [WritableKeyPath<FieldLevels, Double>] = [\.energy, \.open, \.alert, \.gather, \.fail, \.lensOpen]
}

/// One particle of the line field.
struct FieldParticle: Equatable {
    var x: Double, y: Double, vx = 0.0, vy = 0.0, a: Double, s: Double
}

/// What one frame draws.
struct FieldFrame: Equatable {
    var levels = FieldLevels()
    var time = 7.3
    var bloom = 0.0, okFlash = 0.0
    /// Seconds since the ripple left the lens; negative for none.
    var rippleAge = -1.0, rippleAmp = 0.0
    var rippleColor = Color.Resolved(red: 1, green: 0.36, blue: 0.52)
    var particles: [FieldParticle] = []
    /// Where the lens is drawn: it glides to a new place instead of jumping there.
    var lens = CGPoint.zero
    /// The drift has died out and nothing is left to show: the timeline may pause.
    var halted = false
}

/// The mockup's Field object: levels easing to the mood, one-shots, the clock that slows to a stop,
/// and the particles, stepped once a frame. Not observed: the TimelineView asks it for each frame.
final class FieldEngine {
    private var cur = FieldLevels(), tgt = FieldLevels()
    private var mood = LivingField.Mood.locked
    private var progress = 0.0
    private var bloom = 0.0, okFlash = 0.0, drift = 1.0, driftTarget = 1.0
    private var rippleAge = -1.0, rippleAmp = 0.0
    private var rippleColor = FieldEngine.rose
    private var fieldTime = 7.3, holdUntil = 0.0
    private var last: Double?
    private var particles: [FieldParticle] = []
    private var size = CGSize.zero
    private var lens = CGPoint.zero, lensTarget = CGPoint.zero, unit: CGFloat = 60
    /// The next lens position is taken as it is: a new page, or no frame drawn yet.
    private var snapLens = true
    private var random = SplitMix(seed: 0x4b65_796c)
    /// A push from a bloom or ripple set off before the first frame had a size; applied once it does.
    private var pendingPushes: [(force: Double, falloff: Double)] = []

    static let rose = Color.Resolved(red: 1, green: 0.36, blue: 0.52)
    static let green = Color.Resolved(red: 0.29, green: 0.87, blue: 0.5)
    static let accent = Color.Resolved(red: 0.37, green: 0.69, blue: 1)

    func start(_ mood: LivingField.Mood, progress: Double, now: Double) {
        self.mood = mood
        self.progress = progress
        tgt = FieldLevels(mood, progress: progress)
        cur = tgt
        holdUntil = now + (mood.hold ?? 0)
        driftTarget = 1
    }

    /// Another page: its mood, eased to, with no one-shot.
    func move(to mood: LivingField.Mood, progress: Double, now: Double) {
        snapLens = true
        self.mood = mood
        self.progress = progress
        tgt = FieldLevels(mood, progress: progress)
        holdUntil = now + (mood.hold ?? 0)
        driftTarget = 1
    }

    /// The mockup's Field.set with the one-shot each change sets off in its scenes.
    func set(_ new: LivingField.Mood, from old: LivingField.Mood, progress: Double, now: Double) {
        mood = new
        self.progress = progress
        tgt = FieldLevels(new, progress: progress)
        holdUntil = now + (new.hold ?? 0)
        driftTarget = 1
        switch new {
        case .unlocked where old == .working: startBloom(0.7)
        case .unlocked where old == .scanning: startBloom(0.8)
        case .unlocked where old != .unlocked && old != .success: startBloom(0.5)
        case .success:
            startBloom(1)
            okFlash = 1
            startRipple(Self.green, amp: 1)
        case .alert: startRipple(Self.rose, amp: 1.2)
        case .failure: startRipple(Self.rose, amp: 0.6)
        default: break
        }
    }

    func setProgress(_ p: Double) {
        progress = p
        if mood == .working { tgt = FieldLevels(.working, progress: p) }
    }

    func pulse(_ pulse: FieldPulse, now: Double) {
        let color = switch pulse.tone {
        case .accent: Self.accent
        case .rose: Self.rose
        case .green: Self.green
        }
        startRipple(color, amp: pulse.amp)
        holdUntil = max(holdUntil, now + 2.5)
        driftTarget = 1
    }

    private func startRipple(_ color: Color.Resolved, amp: Double) {
        rippleAge = 0
        rippleAmp = amp
        rippleColor = color
        push(180 * amp, falloff: 260)
    }

    private func startBloom(_ strength: Double) {
        bloom = max(bloom, strength)
        push(380 * strength, falloff: 220)
    }

    private func push(_ force: Double, falloff: Double) {
        guard !particles.isEmpty else { pendingPushes.append((force, falloff)); return }
        for i in particles.indices {
            let dx = particles[i].x - lens.x, dy = particles[i].y - lens.y, d = hypot(dx, dy) + 1
            let f = force * exp(-d / falloff)
            particles[i].vx += dx / d * f
            particles[i].vy += dy / d * f
        }
    }

    private func isSettled(_ now: Double) -> Bool {
        guard mood.hold != nil, now >= holdUntil else { return false }
        if bloom > 0.004 || okFlash > 0.01 || rippleAge >= 0 || lens != lensTarget { return false }
        return FieldLevels.keys.allSatisfy { abs(cur[keyPath: $0] - tgt[keyPath: $0]) < 0.004 }
    }

    /// Steps to `now` (nil: holds still, as the mockup's halted loop) and returns the frame to draw.
    func advance(to now: Double?, size: CGSize, lens: CGPoint, unit: CGFloat) -> FieldFrame {
        resize(to: size)
        lensTarget = lens
        if snapLens { self.lens = lens }
        snapLens = false
        self.unit = unit
        if let now {
            let dt = last.map { min(0.05, max(0, now - $0)) } ?? 0
            last = now
            step(dt, now: now)
        } else {
            last = nil
        }
        return frame
    }

    /// The mockup's drawStill: the mood reached, the drift stopped, the field at `time`.
    func settled(_ mood: LivingField.Mood, progress: Double, time: Double, size: CGSize, lens: CGPoint, unit: CGFloat) -> FieldFrame {
        resize(to: size)
        self.lens = lens
        lensTarget = lens
        self.unit = unit
        self.mood = mood
        tgt = FieldLevels(mood, progress: progress)
        cur = tgt
        fieldTime = time
        drift = 0
        if mood == .alert { (rippleAge, rippleAmp, rippleColor) = (0.7, 1, Self.rose) }
        for i in particles.indices { particles[i].a = Self.heading(particles[i], t: fieldTime) }
        return frame
    }

    private var frame: FieldFrame {
        FieldFrame(levels: cur, time: fieldTime, bloom: bloom, okFlash: okFlash, rippleAge: rippleAge, rippleAmp: rippleAmp,
                   rippleColor: rippleColor, particles: particles, lens: lens, halted: driftTarget == 0 && drift < 0.008)
    }

    private func resize(to new: CGSize) {
        guard new.width > 0, new.height > 0, new != size else { return }
        if particles.isEmpty || size == .zero {
            let count = max(40, min(360, Int((new.width * new.height / 2600).rounded())))
            particles = (0..<count).map { _ in
                FieldParticle(x: random.next() * new.width, y: random.next() * new.height, a: random.next() * 6.28, s: random.next() * 6.28)
            }
        } else {
            let sx = new.width / size.width, sy = new.height / size.height
            for i in particles.indices { particles[i].x *= sx; particles[i].y *= sy }
        }
        size = new
        for (force, falloff) in pendingPushes { push(force, falloff: falloff) }
        pendingPushes = []
    }

    private func step(_ dt: Double, now: Double) {
        let ease = 1 - exp(-dt * 2.2)
        for key in FieldLevels.keys { cur[keyPath: key] += (tgt[keyPath: key] - cur[keyPath: key]) * ease }
        // Nearly there (97%) in 0.6 s.
        let glide = 1 - exp(-dt * 6)
        lens = CGPoint(x: lens.x + (lensTarget.x - lens.x) * glide, y: lens.y + (lensTarget.y - lens.y) * glide)
        if hypot(lensTarget.x - lens.x, lensTarget.y - lens.y) < 0.5 { lens = lensTarget }
        bloom *= exp(-dt * 1.6); if bloom < 0.001 { bloom = 0 }
        okFlash *= exp(-dt * 0.45); if okFlash < 0.005 { okFlash = 0 }
        if rippleAge >= 0 { rippleAge += dt; if rippleAge > 3.2 { rippleAge = -1 } }
        driftTarget = isSettled(now) ? 0 : 1
        drift += (driftTarget - drift) * (1 - exp(-dt * 1.6))
        fieldTime += dt * drift * (0.8 + 2.2 * cur.energy)
        stepParticles(dt)
    }

    private static func heading(_ p: FieldParticle, t: Double) -> Double {
        sin(p.x * 0.006 + t * 0.35 + p.s) * 1.3 + cos(p.y * 0.007 - t * 0.25) * 1.3
    }

    private func stepParticles(_ dt: Double) {
        let w = Double(size.width), h = Double(size.height)
        let speed = (8 + 70 * cur.energy) * drift
        let pull = cur.gather * drift * (120 + 200 * cur.energy)
        let ringR = rippleAge >= 0 ? rippleAge * 0.75 * h : -1
        let follow = min(1, dt * 3)
        for i in particles.indices {
            var p = particles[i]
            let a = Self.heading(p, t: fieldTime)
            var fx = cos(a) * speed, fy = sin(a) * speed
            let dx = lens.x - p.x, dy = lens.y - p.y, d = hypot(dx, dy) + 1
            if pull > 0.5 {
                let f = pull / (1 + d / 260)
                fx += dx / d * f - dy / d * f * 0.6
                fy += dy / d * f + dx / d * f * 0.6
            }
            if cur.alert > 0.05 && drift > 0.05 {
                fx += (random.next() - 0.5) * cur.alert * 80 * drift
                fy += (random.next() - 0.5) * cur.alert * 80 * drift
            }
            p.vx += (fx - p.vx) * follow
            p.vy += (fy - p.vy) * follow
            if ringR > 0 && abs(d - ringR) < 16 {
                let k = rippleAmp * exp(-rippleAge * 1.1) * 900 * dt
                p.vx -= dx / d * k
                p.vy -= dy / d * k
            }
            p.x += p.vx * dt
            p.y += p.vy * dt
            // Swallowed by the keyhole: it comes back in from an edge.
            if cur.gather > 0.3 && d < Double(unit) * 0.45 {
                if random.next() < 0.5 {
                    p.x = random.next() < 0.5 ? -4 : w + 4
                    p.y = random.next() * h
                } else {
                    p.y = random.next() < 0.5 ? -4 : h + 4
                    p.x = random.next() * w
                }
                p.vx = 0
                p.vy = 0
            }
            if p.x < -10 { p.x += w + 20 } else if p.x > w + 10 { p.x -= w + 20 }
            if p.y < -10 { p.y += h + 20 } else if p.y > h + 10 { p.y -= h + 20 }
            let v = hypot(p.vx, p.vy)
            p.a = v > 1 ? atan2(p.vy, p.vx) : a
            particles[i] = p
        }
    }
}

/// A small seeded generator, so a field (and a render test) starts the same way every time.
struct SplitMix {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    /// A number in 0..<1.
    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }
}

/// Where a banner's lens sits: its centre this many points in from one side and `top` points down.
/// Pinned to the top, not centred, so the lens stays put when the banner grows.
enum BannerLens {
    case leading(CGFloat, top: CGFloat = 50), trailing(CGFloat, top: CGFloat = 50)
}

extension View {
    /// The mockup's hero panel: no fill of its own, so the window's field shows through; a border,
    /// and a darker left edge for the text.
    func heroPanel(radius: CGFloat = 18) -> some View {
        background {
            LinearGradient(colors: [Theme.background.opacity(0.55), Theme.background.opacity(0)],
                           startPoint: .leading, endPoint: UnitPoint(x: 0.45, y: 0.5))
        }
        .clipShape(.rect(cornerRadius: radius, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.stroke) }
    }

    /// Content on the window's living field, in a hero panel, with the field's lens in it.
    func fieldBanner(_ mood: LivingField.Mood, shape: FieldShape = .keyhole, lens: BannerLens = .trailing(64),
                     lensHeight: CGFloat = 64, progress: Double = 0, restingHue: Color? = nil, page: String = #fileID) -> some View {
        let alignment: Alignment
        let edge: Edge.Set
        let inset: CGFloat, top: CGFloat
        switch lens {
        case .leading(let x, let y): (alignment, edge, inset, top) = (.topLeading, .leading, x, y)
        case .trailing(let x, let y): (alignment, edge, inset, top) = (.topTrailing, .trailing, x, y)
        }
        return overlay(alignment: alignment) {
            Color.clear.frame(width: lensHeight, height: lensHeight)
                .fieldLens(mood, shape: shape, progress: progress, restingHue: restingHue, page: page)
                .padding(edge, max(0, inset - lensHeight / 2))
                .padding(.top, max(0, top - lensHeight / 2))
        }
        .heroPanel(radius: Theme.cardRadius)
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
        // Its own safe area would inset the field by the hidden title bar, leaving a flat strip above a hard edge.
        host.safeAreaRegions = []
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
        let log = Logger(subsystem: "keyling", category: "field")
        guard let device = MTLCreateSystemDefaultDevice() else {
            log.error("living field: no Metal device, drawing the fallback")
            return nil
        }
        let anchor = Bundle(for: Anchor.self).bundleURL
        for url in candidates(main: Bundle.main.bundleURL, resources: Bundle.main.resourceURL, anchor: anchor)
        where FileManager.default.fileExists(atPath: url.path) {
            if let library = try? device.makeLibrary(URL: url), library.functionNames.contains("livingField") {
                log.notice("living field: shader loaded from \(url.path, privacy: .public)")
                return ShaderLibrary(url: url)
            }
        }
        log.error("living field: no usable default.metallib, drawing the fallback")
        return nil
    }()

    private final class Anchor {}

    static func candidates(main: URL, resources: URL?, anchor: URL) -> [URL] {
        if main.pathExtension == "app" {
            // Only inside the signed app: never a library from a folder beside it.
            return [resources?.appendingPathComponent("default.metallib")].compactMap(\.self)
        }
        return [main, anchor.deletingLastPathComponent()].map {
            $0.appendingPathComponent("keyling_Keyling.bundle/Contents/Resources/default.metallib")
        }
    }
}

// MARK: - The window's field

/// What the page shown asks of the window's field: its mood, and where its lens sits (a frame in
/// WindowField's coordinate space). The last page to set one wins.
struct FieldScene: Equatable {
    var mood: LivingField.Mood
    var shape: FieldShape = .keyhole
    var lens: CGRect
    var progress = 0.0
    var restingHue: Color?
    var pulse: FieldPulse?
    /// The page that set it: a new page moves the field without a one-shot.
    var page = ""

    static func == (a: FieldScene, b: FieldScene) -> Bool {
        a.mood == b.mood && a.shape === b.shape && a.lens == b.lens && a.progress == b.progress && a.restingHue == b.restingHue
            && a.pulse == b.pulse && a.page == b.page
    }
}

struct FieldSceneKey: PreferenceKey {
    static let defaultValue: FieldScene? = nil

    static func reduce(value: inout FieldScene?, nextValue: () -> FieldScene?) {
        if let next = nextValue() { value = next }
    }
}

extension View {
    /// Puts the window's field lens on this view's frame (its height is the shape's height), in `mood`.
    func fieldLens(_ mood: LivingField.Mood, shape: FieldShape = .keyhole, progress: Double = 0, restingHue: Color? = nil,
                   pulse: FieldPulse? = nil, page: String = #fileID) -> some View {
        background {
            GeometryReader { geo in
                Color.clear.preference(key: FieldSceneKey.self,
                                       value: FieldScene(mood: mood, shape: shape, lens: geo.frame(in: .named(WindowField.space)),
                                                         progress: progress, restingHue: restingHue, pulse: pulse, page: page))
            }
        }
    }
}

extension View {
    /// The window's field behind this view, which runs up under the hidden title bar.
    func windowField(mood: LivingField.Mood) -> some View {
        // Named inside ignoresSafeArea: outside it the space starts below the title bar while the
        // content and the field start at the window's top, and every lens sits a title bar too high.
        coordinateSpace(.named(WindowField.space))
            .ignoresSafeArea(.container, edges: .top)
            .backgroundPreferenceValue(FieldSceneKey.self) { WindowField(scene: $0, mood: mood) }
    }
}

/// One living field behind the whole window, rail and lists included, as in the mockup: pages put
/// their lens on it with fieldLens(_:), and without one it rests in `mood` near the top right.
struct WindowField: View {
    static let space = "window-field"

    let scene: FieldScene?
    let mood: LivingField.Mood
    @Environment(\.windowFieldStill) private var still
    @Environment(\.self) private var environment

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let lens = scene?.lens ?? CGRect(x: size.width - 200, y: 60, width: 70, height: 70)
            let field = LivingField(mood: scene?.mood ?? mood, shape: scene?.shape ?? .keyhole,
                                    lens: UnitPoint(x: lens.midX / max(size.width, 1), y: lens.midY / max(size.height, 1)),
                                    lensHeight: max(lens.height, 16), progress: scene?.progress ?? 0,
                                    restingHue: scene?.restingHue, pulse: scene?.pulse, page: scene?.page ?? "", still: still)
            #if DEBUG
            let capturing = still != nil
            #else
            let capturing = false
            #endif
            if capturing {
                // For window captures: a view's cacheDisplay leaves shader output out, ImageRenderer draws it.
                let renderer = ImageRenderer(content: field.frame(width: size.width, height: size.height).environment(\.self, environment))
                if let image = { renderer.scale = 2; return renderer.nsImage }() { Image(nsImage: image) }
            } else {
                field
            }
        }
        .ignoresSafeArea()
    }
}

extension EnvironmentValues {
    /// Window captures in tests: the window's field drawn as a still image at this moment.
    @Entry var windowFieldStill: TimeInterval?
}
