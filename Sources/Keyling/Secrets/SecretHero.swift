import SwiftUI

/// The top of a secret's page: locked, or who may use it (one grant per caller, each with its own
/// Lock), and the keyhole art in the same state.
struct SecretHero: View {
    let secret: SecretOps.Info
    var onRevoke: (GrantInfo) -> Void = { _ in }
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
                ForEach(secret.grants, id: \.grantee) { grant in
                    GrantRow(grant: grant) { onRevoke(grant) }
                }
                Button(action: onLock) {
                    Label(secret.grants.count > 1 ? "Lock for All" : "Lock", systemImage: "lock.fill")
                }
                .controlSize(.large)
                .help("Ends every approval of this secret now")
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
        default: return "Each caller's first use asks for Touch ID."
        }
    }

    /// "13 min left", "7 h 39 min left" (agents' grants run for hours), "under a minute left".
    static func leftText(_ left: TimeInterval) -> String {
        if left < 60 { return "under a minute left" }
        if left < 3600 { return "\(Int(left / 60)) min left" }
        return MenuBarLock.long(left) + " left"
    }
}

/// One caller's grant: who, since when, how long at most, and its own Lock.
struct GrantRow: View {
    let grant: GrantInfo
    let onRevoke: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(grant.label)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text("since \(grant.since.formatted(date: .omitted, time: .shortened)) · "
                         + SecretHero.leftText(max(grant.until.timeIntervalSince(context.date), 0)) + " at most")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            Spacer(minLength: 8)
            Button("Lock", action: onRevoke)
                .buttonStyle(.soft)
                .help("Ends this caller's approval; the next use asks again")
        }
    }
}
