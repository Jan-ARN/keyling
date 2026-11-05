import SwiftUI

// MARK: - Empty state, toast, effects

struct EmptyStateView: View {
    let hasAccounts: Bool
    let onCreate: () -> Void
    @State private var reveal = 0.0

    var body: some View {
        VStack(spacing: 14) {
            PixelSpriteView(sprite: Sprites.robotKey, reveal: reveal, shadow: true)
                .frame(width: 200)
                .phaseAnimator([false, true]) { content, up in
                    content.offset(y: up ? -5 : 3)
                } animation: { _ in .easeInOut(duration: 2.4) }
                .padding(.bottom, 12)
            Text(hasAccounts ? "Select a login" : "No logins yet")
                .font(Theme.titleFont)
            Text("Store test accounts once. Agents fill them into the\nsimulator for you and never see the password.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button(hasAccounts ? "New Login" : "Add a Login", action: onCreate)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.top, 8)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { withAnimation(.easeOut(duration: 1)) { reveal = 1 } }
    }
}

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

/// A few square "pixels" popping out of the Save button: the one place the pixel style meets the controls.
struct PixelBurst: View, Animatable {
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            guard progress > 0, progress < 1 else { return }
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let colors: [Color] = [Theme.accent, Color(red: 0.96, green: 0.72, blue: 0.19)]
            for i in 0..<10 {
                let angle = Double(i) / 10 * 2 * .pi + 0.3
                let distance = 16 + progress * 30
                let s = 4 * (1 - progress * 0.5)
                let p = CGPoint(x: center.x + cos(angle) * distance * 1.7, y: center.y + sin(angle) * distance)
                context.fill(Path(CGRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s)),
                             with: .color(colors[i % colors.count].opacity(1 - progress)))
            }
        }
        .frame(width: 200, height: 110)
    }
}

struct Shake: GeometryEffect {
    var animatableData: CGFloat
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 5 * sin(animatableData * .pi * 6), y: 0))
    }
}

/// Quiet, slowly drifting gradient behind the detail pane, with a faint hint of the login's environment.
struct Backdrop: View {
    let tint: Color?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let base = dark ? Color(red: 0.09, green: 0.085, blue: 0.13) : Color(red: 0.965, green: 0.96, blue: 0.985)
        let brand = Theme.accent.opacity(dark ? 0.22 : 0.10)
        let hint = (tint ?? Theme.accent).opacity(dark ? 0.12 : 0.07)
        TimelineView(.animation(minimumInterval: 1 / 20)) { context in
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
        .animation(.easeInOut(duration: 0.6), value: tint)
        .ignoresSafeArea()
    }
}
