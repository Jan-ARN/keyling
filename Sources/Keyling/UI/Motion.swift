import SwiftUI

/// Keyling's motion, in one place so every page moves alike. Motion answers something the user did
/// or shows that a state changed; it settles within about a third of a second, never overshoots a
/// layout, and keeps only fades with Reduce Motion. Endless motion goes through MotionGate.
enum Motion {
    /// Hover, press, focus, a page swap: the control answers at once.
    static let quick = Animation.easeOut(duration: 0.15)
    /// A state that changed in place or a layout that moved: unlock, lock, a stage done, a section opening.
    static let change = Animation.spring(duration: 0.32, bounce: 0)
    /// Text, a symbol or a colour that replaces itself.
    static let fade = Animation.easeInOut(duration: 0.22)
    /// Small feedback that may overshoot a little: a tick, a badge, a pill arriving.
    static let pop = Animation.spring(duration: 0.34, bounce: 0.25)
    /// A progress value that may arrive in bursts: a long, critically damped spring keeps the
    /// speed it had when the next value lands, so steps glide instead of stuttering.
    static let progress = Animation.spring(duration: 0.9, bounce: 0)
    /// The refusal shake: two short swings that die out.
    static let shake = Animation.linear(duration: 0.32)
    /// One half of a busy pulse, run back and forth. Only inside MotionGate.
    static let pulse = Animation.easeInOut(duration: 0.8)
}

extension View {
    /// Shakes sideways once each time `count` goes up, as a refused form does. Still with Reduce Motion.
    func shake(_ count: Int) -> some View { modifier(Shaking(count: count)) }
}

private struct Shaking: ViewModifier {
    let count: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.modifier(Shake(animatableData: reduceMotion ? 0 : CGFloat(count)))
    }
}

/// Sideways swings that die out over one unit of `animatableData`, at rest on every whole number.
private struct Shake: GeometryEffect {
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        let p = animatableData - animatableData.rounded(.down)
        return ProjectionTransform(CGAffineTransform(translationX: 6 * (1 - p) * sin(p * .pi * 4), y: 0))
    }
}

/// Something arriving or leaving: it fades and slides a few points from `edge`. With Reduce
/// Motion it only fades.
struct Arrive: Transition {
    var edge: Edge = .top

    func body(content: Content, phase: TransitionPhase) -> some View {
        content.modifier(ArriveEffect(shown: phase.isIdentity, edge: edge))
    }
}

private struct ArriveEffect: ViewModifier {
    let shown: Bool
    let edge: Edge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let distance: CGFloat = shown || reduceMotion ? 0 : 8
        content
            .opacity(shown ? 1 : 0)
            .offset(x: edge == .leading ? -distance : edge == .trailing ? distance : 0,
                    y: edge == .top ? -distance : edge == .bottom ? distance : 0)
    }
}

extension Transition where Self == Arrive {
    static var arrive: Arrive { Arrive() }
    static func arrive(from edge: Edge) -> Arrive { Arrive(edge: edge) }
}

/// A thin determinate bar in the accent, whether or not the window is key (the system bar greys
/// out). Bursts of progress glide (see `Motion.progress`). While `working`, a soft light runs along
/// the filled part, so a long step with no new progress still reads as busy; it stops when the
/// window is hidden or Reduce Motion is on.
struct ProgressTrack: View {
    let fraction: Double
    var working = false

    static let height: CGFloat = 6
    private static let sheenPeriod = 2.4

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width * min(max(fraction, 0), 1), Self.height)
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.well)
                Capsule()
                    .fill(LinearGradient(colors: [Theme.accentFill, Theme.accentDeep], startPoint: .top, endPoint: .bottom))
                    .overlay { if working { sheen } }
                    .clipShape(Capsule())
                    .frame(width: width)
            }
        }
        .frame(height: Self.height)
        .animation(Motion.progress, value: fraction)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
    }

    private var sheen: some View {
        MotionGate { moving in
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !moving)) { context in
                GeometryReader { geo in
                    let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.sheenPeriod) / Self.sheenPeriod
                    // Eased, so the light slows as it reaches the front of the bar.
                    let eased = 1 - pow(1 - phase, 2)
                    let band = max(geo.size.width * 0.4, 40)
                    LinearGradient(colors: [.white.opacity(0), .white.opacity(moving ? 0.28 : 0), .white.opacity(0)],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: band)
                        .offset(x: -band + (geo.size.width + band) * eased)
                }
            }
        }
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
    }
}
