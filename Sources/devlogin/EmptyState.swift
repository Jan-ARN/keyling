import SwiftUI

/// Shown when nothing is selected: the mascot floating above one card per kind of thing the app keeps.
struct EmptyStateView: View {
    let isEmpty: Bool
    let onNewLogin: () -> Void
    let onNewSecret: () -> Void
    @State private var reveal = 0.0

    var body: some View {
        // In a scroll view, so its text (measured at any width) never sets a minimum height for the
        // window; centred while it fits.
        GeometryReader { geo in
            ScrollView {
                content.frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .onAppear { withAnimation(.easeOut(duration: 1)) { reveal = 1 } }
    }

    /// The mascot's height at 180 pt wide, fixed so the scroll view can't stretch it.
    private static let mascotHeight: CGFloat = {
        let box = Sprites.robotKey.layoutBox(shadow: PixelSpriteView.shadowOffset)
        return (180 * box.height / box.width).rounded()
    }()

    private var content: some View {
        VStack(spacing: 14) {
            PixelSpriteView(sprite: Sprites.robotKey, reveal: reveal, shadow: true)
                .frame(width: 180, height: Self.mascotHeight)
                .phaseAnimator([false, true]) { content, up in
                    content.offset(y: up ? -5 : 3)
                } animation: { _ in .easeInOut(duration: 2.4) }
                .padding(.bottom, 10)
            Text(isEmpty ? "Nothing stored yet" : "Pick something on the left")
                .font(Theme.titleFont)
            HStack(alignment: .top, spacing: 14) {
                StartCard(tile: AnyView(AvatarTile(seed: "dev-owner", size: 44)),
                          title: "Logins",
                          text: "Test accounts agents fill into simulators, Android and Firefox without seeing the password.",
                          button: "New Login", prominent: true, action: onNewLogin)
                StartCard(tile: AnyView(SecretTile(seed: "gh", unlocked: false, size: 44)),
                          title: "Secrets",
                          text: "Tokens for terminal tools like gh, released to one pinned program after Touch ID.",
                          button: "New Secret", prominent: false, action: onNewSecret)
            }
            // Both cards as tall as the taller text, no taller: the buttons stay with their text.
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 560)
            .padding(.top, 10)
        }
        .padding(40)
    }
}

private struct StartCard: View {
    let tile: AnyView
    let title: String
    let text: String
    let button: String
    let prominent: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                tile
                Text(title).font(.headline)
            }
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Group {
                if prominent {
                    Button(button, action: action).buttonStyle(.amber)
                } else {
                    Button(button, action: action).buttonStyle(.bordered)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.opacity(0.65), in: .rect(cornerRadius: Theme.cardRadius))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(hovering ? AnyShapeStyle(Theme.accent.opacity(0.5)) : AnyShapeStyle(.separator), lineWidth: hovering ? 1 : 0.5)
        }
        .offset(y: hovering ? -2 : 0)
        .onHover { h in withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { hovering = h } }
    }
}
