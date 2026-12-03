import SwiftUI

/// The top of a secret's page: locked or unlocked in big letters, how long is left, and what the
/// next use will do.
struct SecretHero: View {
    let secret: SecretOps.Info
    let onLock: () -> Void

    private var tier: Tier { secret.policy.isProxy ? secret.policy.tierValue : .a }

    /// Below this card width the Lock button moves under the text, so the title and the countdown
    /// keep the room they need.
    static let stackBelow: CGFloat = 500
    @State private var narrow = false

    var body: some View {
        HStack(alignment: .center, spacing: narrow ? 16 : 18) {
            MascotTile(awake: secret.unlocked, size: narrow ? 64 : 84)
            VStack(alignment: .leading, spacing: 12) {
                text
                if narrow, secret.unlocked { lockButton }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !narrow, secret.unlocked { lockButton }
        }
        .padding(18)
        .card(tint: secret.unlocked ? Theme.accent : nil)
        .onGeometryChange(for: Bool.self) { $0.size.width < Self.stackBelow } action: { narrow = $0 }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: secret.unlocked)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: secret.unlocked ? "lock.open.fill" : "lock.fill")
                    .contentTransition(.symbolEffect(.replace))
                Text(secret.unlocked ? "UNLOCKED" : "LOCKED")
            }
            .font(Theme.heroFont)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .foregroundStyle(secret.unlocked ? Theme.accent : .primary)
            if secret.unlocked {
                remaining
            } else {
                Text(lockedLine).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var lockButton: some View {
        Button("Lock", action: onLock)
            .controlSize(.large)
            .help("Closes this secret's unlock window now")
    }

    private var lockedLine: String {
        switch tier {
        case .c: return "Opens without Touch ID for its pinned program (tier C)."
        default: return "The next use asks for Touch ID."
        }
    }

    /// "13 min left", "7 h 39 min left" (tier B runs for hours), "under a minute left".
    static func leftText(_ left: TimeInterval) -> String {
        if left < 60 { return "under a minute left" }
        if left < 3600 { return "\(Int(left / 60)) min left" }
        return MenuBarLock.long(left) + " left"
    }

    /// Minutes left and a bar that drains towards the close.
    private var remaining: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date
            let total = max(AgentServer.idleSeconds(secret.policy), 60)
            let left = secret.unlockedUntil.map { max($0.timeIntervalSince(now), 0) }
            VStack(alignment: .leading, spacing: 8) {
                // One Text, so a narrow card wraps it between words instead of squeezing each half.
                Group {
                    if let left {
                        Text(Self.leftText(left)).fontWeight(.semibold)
                            + Text(tier == .a ? " · each use restarts the clock" : " · then Touch ID again").foregroundStyle(.secondary)
                    } else {
                        Text("Open").fontWeight(.semibold)
                    }
                }
                .font(.callout)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                if let left {
                    DrainBar(fraction: min(left / total, 1))
                        .frame(maxWidth: .infinity)
                        .frame(height: 6)
                }
            }
        }
    }
}

/// A thin accent bar of pixel-ish segments.
struct DrainBar: View {
    let fraction: Double
    private let segments = 24

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<segments, id: \.self) { i in
                Rectangle()
                    .fill(Double(i) < fraction * Double(segments) ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.accent.opacity(0.18)))
            }
        }
        .clipShape(.rect(cornerRadius: 1.5))
        .animation(.easeOut(duration: 0.4), value: fraction)
    }
}
