import SwiftUI

// MARK: - Sidebar row

struct AccountRow: View {
    let account: Account
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            AvatarTile(seed: account.id, size: 30)
                .scaleEffect(hovering ? 1.06 : 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(account.name).fontWeight(.medium).lineLimit(1)
                Text(account.meta.email).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if account.meta.platform != .both {
                Image(systemName: account.meta.platform.symbol)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .help(account.meta.platform.label)
            }
            if !account.meta.agentAllowed {
                Image(systemName: "lock.fill")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .help("Agents can't use this login")
            }
            EnvironmentDot(environment: account.meta.environment)
        }
        .padding(.vertical, 2)
        .onHover { h in withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { hovering = h } }
    }
}

struct EnvironmentDot: View {
    let environment: AccountEnvironment

    var body: some View {
        Circle()
            .fill(environment.tint)
            .frame(width: 7, height: 7)
            .help(environment.label)
    }
}

// MARK: - Avatar

/// Rounded tile with the account's pixel invader. The pixels build up whenever the seed changes.
struct AvatarTile: View {
    let seed: String
    let size: CGFloat
    @State private var reveal = 0.0

    var body: some View {
        let hue = Sprites.hue(seed: seed)
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .fill(LinearGradient(colors: [Color(hue: hue, saturation: 0.5, brightness: 0.4),
                                              Color(hue: hue, saturation: 0.6, brightness: 0.24)],
                                     startPoint: .top, endPoint: .bottom))
            PixelSpriteView(sprite: Sprites.avatar(seed: seed.isEmpty ? "new" : seed), reveal: reveal)
                .padding(size * 0.15)
        }
        .frame(width: size, height: size)
        .onAppear { build() }
        .onChange(of: seed) { build() }
    }

    private func build() {
        reveal = 0
        withAnimation(.easeOut(duration: 0.5)) { reveal = 1 }
    }
}
