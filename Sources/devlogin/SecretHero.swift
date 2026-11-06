import SwiftUI

/// The top of a secret's page: locked or unlocked in big letters, how long is left, and what the
/// next use will do.
struct SecretHero: View {
    let secret: SecretOps.Info
    let onLockAll: () -> Void

    private var tier: Tier { secret.policy.isProxy ? secret.policy.tierValue : .a }

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            PixelSpriteView(sprite: secret.unlocked ? Sprites.robotKey : Sprites.robotKeyAsleep, shadow: secret.unlocked)
                .frame(width: 84, height: 84)
                .opacity(secret.unlocked ? 1 : 0.7)
                .phaseAnimator(secret.unlocked ? [false, true] : [false]) { content, up in
                    content.offset(y: up ? -3 : 1)
                } animation: { _ in .easeInOut(duration: 1.6) }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: secret.unlocked ? "lock.open.fill" : "lock.fill")
                        .contentTransition(.symbolEffect(.replace))
                    Text(secret.unlocked ? "UNLOCKED" : "LOCKED")
                }
                .font(Theme.heroFont)
                .foregroundStyle(secret.unlocked ? Theme.accent : .primary)
                if secret.unlocked {
                    remaining
                } else {
                    Text(lockedLine).font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if secret.unlocked {
                Button("Lock all", action: onLockAll)
                    .controlSize(.large)
                    .help("Closes every unlock window now, not just this one (keyling lock)")
            }
        }
        .padding(18)
        .card(tint: secret.unlocked ? Theme.accent : nil)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: secret.unlocked)
    }

    private var lockedLine: String {
        switch tier {
        case .c: return "Opens without Touch ID for its pinned program (tier C)."
        default: return "The next use asks for Touch ID."
        }
    }

    /// Minutes left and a bar that drains towards the close.
    private var remaining: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date
            let total = max(AgentServer.idleSeconds(secret.policy), 60)
            let left = secret.unlockedUntil.map { max($0.timeIntervalSince(now), 0) }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    if let left {
                        Text(left >= 60 ? "\(Int(left / 60)) min left" : "under a minute left").fontWeight(.semibold)
                        Text(tier == .a ? "· each use restarts the clock" : "· then Touch ID again")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Open").fontWeight(.semibold)
                    }
                }
                .font(.callout)
                .monospacedDigit()
                if let left {
                    DrainBar(fraction: min(left / total, 1))
                        .frame(width: 220, height: 6)
                }
            }
        }
    }
}

/// A thin amber bar of pixel-ish segments.
struct DrainBar: View {
    let fraction: Double
    private let segments = 24

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<segments, id: \.self) { i in
                Rectangle()
                    .fill(Double(i) < fraction * Double(segments) ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.surfaceRaised))
            }
        }
        .clipShape(.rect(cornerRadius: 1.5))
        .animation(.easeOut(duration: 0.4), value: fraction)
    }
}
