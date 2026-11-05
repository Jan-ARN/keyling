import SwiftUI

/// Bottom of the sidebar: what is unlocked right now and for how long, then the totals.
struct StatusStrip: View {
    let logins: [Account]
    let secrets: [SecretOps.Info]
    let onLockAll: () -> Void

    private var unlocked: [SecretOps.Info] { secrets.filter(\.unlocked) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !unlocked.isEmpty {
                unlockedCard.transition(.move(edge: .bottom).combined(with: .opacity))
            }
            totals
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: unlocked.map(\.id))
    }

    private var unlockedCard: some View {
        HStack(spacing: 9) {
            PixelSpriteView(sprite: Sprites.lock(open: true))
                .frame(width: 18, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(unlocked.map(\.id).joined(separator: ", "))
                    .fontWeight(.medium)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text("Unlocked")
                    // The window that closes first: that is when the next Touch ID prompt can come.
                    UnlockCountdown(until: unlocked.compactMap(\.unlockedUntil).min()).monospacedDigit()
                }
                .foregroundStyle(.green)
            }
            .font(.caption)
            Spacer(minLength: 4)
            Button("Lock", action: onLockAll)
                .controlSize(.small)
                .help("Lock every secret now (devlogin lock)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.green.opacity(0.12), in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.green.opacity(0.3), lineWidth: 0.5)
        }
    }

    private var totals: some View {
        let forAgents = logins.filter(\.meta.agentAllowed).count
        return HStack(spacing: 7) {
            PixelSpriteView(sprite: Sprites.robot(awake: forAgents > 0)).frame(height: 13)
            Text("\(forAgents) of \(logins.count) logins for agents · \(secrets.count) secrets")
                .contentTransition(.numericText())
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
        .animation(.default, value: logins.count + secrets.count)
    }
}
