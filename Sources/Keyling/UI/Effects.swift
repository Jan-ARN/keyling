import SwiftUI

// MARK: - Toast and effects

struct ToastView: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
            Text(text)
        }
        .font(.callout.weight(.medium))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
    }
}

struct Shake: GeometryEffect {
    var animatableData: CGFloat
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 5 * sin(animatableData * .pi * 6), y: 0))
    }
}

/// The page background behind the detail pane with a slow accent glow, and a faint hint of the
/// selection's state (an environment, or the accent while a secret is unlocked). The glow drifts
/// briefly, then holds still.
struct Backdrop: View {
    let tint: Color?

    var body: some View {
        let base = Theme.background
        let brand = Theme.accent.opacity(0.11)
        let hint = (tint ?? Theme.accentDeep).opacity(0.09)
        MotionGate(isAmbient: true, restartOn: tint) { moving in
            TimelineView(.animation(minimumInterval: 1 / 20, paused: !moving)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                MeshGradient(
                    width: 3, height: 3,
                    points: [
                        [0, 0], [Float(0.5 + 0.1 * sin(t * 0.11)), 0], [1, 0],
                        [0, 0.5], [Float(0.5 + 0.12 * sin(t * 0.13)), Float(0.5 + 0.1 * cos(t * 0.09))], [1, 0.5],
                        [0, 1], [0.5, 1], [1, 1],
                    ],
                    colors: [
                        brand, base, base,
                        base, base, hint,
                        base, hint, base,
                    ]
                )
                .background(base)
            }
        }
        .animation(.easeInOut(duration: 0.6), value: tint)
        .ignoresSafeArea()
    }
}
