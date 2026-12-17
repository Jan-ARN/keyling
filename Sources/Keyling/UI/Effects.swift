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

/// The page background behind the detail pane: a faint accent glow in one corner, and a hint of
/// the selection's state (an environment, or the accent while a secret is unlocked) that fades
/// when the selection changes. It holds still: a full-window gradient redrawn every frame cost more
/// than everything else on the page.
struct Backdrop: View {
    let tint: Color?

    var body: some View {
        let base = Theme.background
        let brand = Theme.accent.opacity(0.11)
        let hint = (tint ?? Theme.accentDeep).opacity(0.09)
        MeshGradient(
            width: 3, height: 3,
            points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.5, 0.5], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1],
            ],
            colors: [
                brand, base, base,
                base, base, hint,
                base, hint, base,
            ]
        )
        .background(base)
        .animation(Motion.fade, value: tint)
        .ignoresSafeArea()
    }
}
