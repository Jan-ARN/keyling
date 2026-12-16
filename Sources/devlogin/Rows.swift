import SwiftUI

// MARK: - List rows

struct AccountRow: View {
    let account: Account
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            ItemTile(icon: account.meta.icon, name: account.name, size: 32, environment: account.meta.environment)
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
            ItemTile(icon: secret.icon, name: secret.id, size: 32, environment: secret.environment,
                     unlocked: secret.unlocked, placeholder: "key.fill")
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

/// "12:40" until the unlock window closes; plain "Open" when the agent doesn't report the time.
struct UnlockCountdown: View {
    let until: Date?

    var body: some View {
        if let left = Self.remaining(until: until) {
            Text(timerInterval: left, countsDown: true)
        } else {
            Text("Open")
        }
    }

    /// From now to `until`, or nil once it has passed.
    static func remaining(until: Date?) -> ClosedRange<Date>? {
        // One clock read for both: a second read could land past `until` and trap the range.
        let now = Date.now
        guard let until, until > now else { return nil }
        return now...until
    }
}

extension SecretOps.Info {
    /// The selection tag, like `Tool.tag` for tools.
    static func tag(_ id: String) -> String { tagPrefix + id }
    static let tagPrefix = "secret:"
    var tag: String { Self.tag(id) }

    var programName: String { URL(fileURLWithPath: policy.requestedPath).lastPathComponent }

    var expiryNeedsAttention: Bool {
        expires.map { Expiry.daysLeft($0) <= Expiry.warnDays } ?? false
    }
}
