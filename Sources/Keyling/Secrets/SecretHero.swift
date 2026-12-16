import SwiftUI

/// The top of a secret's page: locked or unlocked, the time left as a clock, and the keyhole art
/// in the same state.
struct SecretHero: View {
    let secret: SecretOps.Info
    let onLock: () -> Void

    private var tier: Tier { secret.policy.isProxy ? secret.policy.tierValue : .a }

    /// Below this card width the art moves above the text, so the clock keeps the whole width.
    static let stackBelow: CGFloat = 500
    @State private var narrow = false

    var body: some View {
        Group {
            if narrow {
                VStack(alignment: .leading, spacing: 12) {
                    art(size: 112).frame(maxWidth: .infinity)
                    text
                }
            } else {
                HStack(alignment: .center, spacing: 16) {
                    text.frame(maxWidth: .infinity, alignment: .leading)
                    art(size: secret.unlocked ? 148 : 112)
                }
            }
        }
        .padding(.leading, 22)
        .padding(.trailing, 16)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(tint: secret.unlocked ? Theme.accent : nil)
        .onGeometryChange(for: Bool.self) { $0.size.width < Self.stackBelow } action: { narrow = $0 }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: secret.unlocked)
    }

    private func art(size: CGFloat) -> some View {
        FieldArt(.keyhole, state: secret.unlocked ? .unlocked : .locked)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: secret.unlocked ? "lock.open.fill" : "lock.fill")
                    .contentTransition(.symbolEffect(.replace))
                Text(secret.unlocked ? "UNLOCKED" : "LOCKED")
                    .tracking(1.4)
            }
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(secret.unlocked ? Theme.accent : Theme.muted)
            if secret.unlocked {
                remaining
                Button(action: onLock) {
                    Label("Lock", systemImage: "lock.fill")
                }
                .controlSize(.large)
                .help("Closes this secret's unlock window now")
                .padding(.top, 8)
            } else {
                Text(lockedLine)
                    .font(.system(size: 20, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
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

    /// "13:20" under an hour, "7:39:12" above (tier B runs for hours).
    static func clock(_ left: TimeInterval) -> String {
        let total = Int(left.rounded(.down))
        let h = total / 3600, m = total % 3600 / 60, sec = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
    }

    /// The clock, what happens when it runs out, and a bar that drains towards the close.
    private var remaining: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let total = max(AgentServer.idleSeconds(secret.policy), 60)
            let left = secret.unlockedUntil.map { max($0.timeIntervalSince(context.date), 0) }
            VStack(alignment: .leading, spacing: 4) {
                Text(left.map(Self.clock) ?? "Open")
                    .font(.system(size: 44, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .accessibilityLabel(left.map(Self.leftText) ?? "Open")
                Text(left == nil ? "until you lock it" : tier == .a ? "left if unused · each use restarts the clock" : "left · then Touch ID again")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let left {
                    DrainBar(fraction: min(left / total, 1))
                        .frame(maxWidth: 360)
                        .frame(height: 5)
                        .padding(.top, 6)
                }
            }
        }
    }
}

/// A thin accent bar that drains towards the close.
struct DrainBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.accentFill.opacity(0.18))
                Capsule()
                    .fill(LinearGradient(colors: [Theme.accentFill, Theme.accentDeep], startPoint: .leading, endPoint: .trailing))
                    .frame(width: geo.size.width * fraction)
            }
        }
        .animation(.easeOut(duration: 0.4), value: fraction)
    }
}
