import SwiftUI

/// Bottom of the sidebar: what is unlocked right now and for how long, then the totals.
struct StatusStrip: View {
    let logins: [Account]
    let secrets: [SecretOps.Info]
    /// The Help page is showing: the ? takes the accent.
    var helpOpen = false
    let onLockAll: () -> Void
    let onHelp: () -> Void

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
                .foregroundStyle(Theme.accent)
            }
            .font(.caption)
            Spacer(minLength: 4)
            Button("Lock all", action: onLockAll)
                .controlSize(.small)
                .help("Lock every secret now (keyling lock)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Theme.accent.opacity(0.12), in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Theme.accent.opacity(0.35), lineWidth: 0.5)
        }
    }

    private var totals: some View {
        let forAgents = logins.filter(\.meta.agentAllowed).count
        return HStack(spacing: 7) {
            PixelSpriteView(sprite: Sprites.robot(awake: forAgents > 0)).frame(height: 13)
            Text(Self.summary(logins: logins.count, forAgents: forAgents, secrets: secrets.count))
                .lineLimit(1)
                .truncationMode(.tail)
                .contentTransition(.numericText())
                .help("Agents can fill a login when its \"Agents can fill this login\" switch is on.")
            Spacer(minLength: 4)
            Button(action: onHelp) {
                Image(systemName: "questionmark.circle")
                    .font(.body)
                    .foregroundStyle(helpOpen ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help("Help: commands, tiers, real prompts")
            .accessibilityLabel("Help")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.leading, 4)
        .animation(.default, value: logins.count + secrets.count + forAgents)
    }

    /// "3 secrets · 2 logins, agents may fill 1". Zero cases say so in words.
    static func summary(logins: Int, forAgents: Int, secrets: Int) -> String {
        let secretText = secrets == 0 ? "No secrets" : Plural.count(secrets, "secret")
        guard logins > 0 else { return secretText + " · no logins" }
        let agents = forAgents == 0 ? "none for agents" : forAgents == logins ? (logins == 1 ? "agents may fill it" : "agents may fill all") : "agents may fill \(forAgents)"
        return "\(secretText) · \(Plural.count(logins, "login")), \(agents)"
    }
}
