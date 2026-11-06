import SwiftUI

// MARK: - Sidebar rows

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
            EnvBadge(environment: account.meta.environment)
        }
        .padding(.vertical, 2)
        .onHover { h in withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { hovering = h } }
    }
}

struct SecretRow: View {
    let secret: SecretOps.Info
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            SecretTile(seed: secret.id, unlocked: secret.unlocked, size: 30)
                .scaleEffect(hovering ? 1.06 : 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(secret.id).fontWeight(.medium).lineLimit(1)
                Text(secret.programName + " · " + secret.policy.envVar)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if secret.expiryNeedsAttention {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(Theme.warning)
                    .help(secret.expires.map { "Expires \(Expiry.describe($0))" } ?? "")
            }
            if secret.unlocked {
                UnlockCountdown(until: secret.unlockedUntil)
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .help("Unlocked right now")
            }
            if let env = secret.environment { EnvBadge(environment: env) }
        }
        .padding(.vertical, 2)
        .onHover { h in withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { hovering = h } }
    }
}

struct HelpRow: View {
    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.accent.opacity(0.16))
                Image(systemName: "questionmark").font(.callout.weight(.bold)).foregroundStyle(Theme.accent)
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text("Help").fontWeight(.medium)
                Text("Commands, tiers, real prompts").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Section title with a count, the same for Logins and Secrets (and later Accounts).
struct SidebarHeader: View {
    let title: String
    let count: Int

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(count)")
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(.quaternary, in: Capsule())
                .contentTransition(.numericText())
        }
        .animation(.default, value: count)
    }
}

/// Stands in for an empty sidebar section: a faded pixel sprite and one way to fill it.
struct SidebarEmptyRow: View {
    let sprite: PixelSprite
    let text: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                PixelSpriteView(sprite: sprite)
                    .frame(width: 30, height: 22)
                    .opacity(0.45)
                Text(text)
                Spacer()
            }
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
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

/// "12:40" until the unlock window closes; plain "Open" when the agent doesn't report the time.
struct UnlockCountdown: View {
    let until: Date?

    var body: some View {
        // One clock read for both checks: a second read could land past `until` and trap the range.
        let now = Date.now
        if let until, until > now {
            Text(timerInterval: now...until, countsDown: true)
        } else {
            Text("Open")
        }
    }
}

extension SecretOps.Info {
    var programName: String { URL(fileURLWithPath: policy.requestedPath).lastPathComponent }

    var expiryNeedsAttention: Bool {
        expires.map { Expiry.daysLeft($0) <= Expiry.warnDays } ?? false
    }
}

// MARK: - Pixel tiles

/// Rounded tile with a pixel sprite on a gradient of the seed's hue. The pixels build up whenever the seed changes.
struct PixelTile: View {
    let seed: String
    let sprite: PixelSprite
    let size: CGFloat
    var inset: CGFloat = 0.15
    @State private var reveal = 0.0

    var body: some View {
        let hue = Sprites.hue(seed: seed)
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .fill(LinearGradient(colors: [Color(hue: hue, saturation: 0.5, brightness: 0.4),
                                              Color(hue: hue, saturation: 0.6, brightness: 0.24)],
                                     startPoint: .top, endPoint: .bottom))
            PixelSpriteView(sprite: sprite, reveal: reveal)
                .padding(size * inset)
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

/// The account's pixel invader.
struct AvatarTile: View {
    let seed: String
    let size: CGFloat

    var body: some View {
        PixelTile(seed: seed, sprite: Sprites.avatar(seed: seed.isEmpty ? "new" : seed), size: size)
    }
}

/// A secret's padlock, on a tile tinted by its id like the login avatars. Hops when it opens or closes.
struct SecretTile: View {
    let seed: String
    let unlocked: Bool
    let size: CGFloat

    var body: some View {
        PixelTile(seed: seed.isEmpty ? "new" : seed, sprite: Sprites.lock(open: unlocked), size: size, inset: 0.2)
            .keyframeAnimator(initialValue: 0.0, trigger: unlocked) { content, lift in
                content.offset(y: -lift)
            } keyframes: { _ in
                SpringKeyframe(size * 0.08, duration: 0.12)
                SpringKeyframe(0, duration: 0.3)
            }
    }
}
