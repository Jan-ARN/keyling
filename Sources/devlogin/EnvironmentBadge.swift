import SwiftUI

extension SecretOps.Info {
    /// Prod or dev, for the myapi profiles only. An unset environment counts as prod, as in
    /// `MyApiPolicy.isProd`.
    var environment: AccountEnvironment? {
        guard ["myapi", "web-app"].contains(policy.profile ?? "") else { return nil }
        return policy.environment == "dev" ? .dev : .prod
    }
}

/// `PROD` in red or `DEV` in green: loud on purpose, so a prod key is never mistaken for a dev one.
struct EnvBadge: View {
    let environment: AccountEnvironment
    var large = false

    var body: some View {
        Text(environment.label.uppercased())
            .font(.system(size: large ? 11 : 9, weight: .heavy, design: .monospaced))
            .tracking(0.8)
            .foregroundStyle(environment == .prod ? Color.white : Theme.onAccent)
            .padding(.horizontal, large ? 7 : 5)
            .padding(.vertical, large ? 3 : 1.5)
            .background(environment.tint, in: .rect(cornerRadius: 4, style: .continuous))
            .help(environment == .prod ? "Production" : "Development")
    }
}

/// Which rules a myapi secret runs under, and the switch between them (Touch ID, via
/// `SecretOps.setEnvironment`).
struct EnvironmentCard: View {
    let secret: SecretOps.Info
    let busy: Bool
    let apply: (AccountEnvironment) -> Void
    @State private var draft: AccountEnvironment

    init(secret: SecretOps.Info, busy: Bool, apply: @escaping (AccountEnvironment) -> Void) {
        self.secret = secret
        self.busy = busy
        self.apply = apply
        _draft = State(initialValue: secret.environment ?? .prod)
    }

    private var current: AccountEnvironment { secret.environment ?? .prod }

    var body: some View {
        FormSection("Environment", symbol: "shield.lefthalf.filled",
                    footer: "Switching asks for Touch ID. The Touch ID tier stays as it is.") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    PillPicker(options: AccountEnvironment.allCases, selection: $draft) { env in
                        HStack(spacing: 6) {
                            Circle().fill(env.tint).frame(width: 7, height: 7)
                            Text(env.label)
                        }
                    }
                    Spacer()
                    if draft != current {
                        Button("Switch to \(draft.label)…") { apply(draft) }
                            .buttonStyle(.amber)
                            .disabled(busy)
                            .transition(.opacity)
                    }
                }
                Text(explanation(draft))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
        }
        .animation(.easeInOut(duration: 0.2), value: draft)
        .onChange(of: current) { _, new in draft = new }
    }

    private func explanation(_ env: AccountEnvironment) -> String {
        if secret.policy.profile == "web-app" {
            return "A label for web-app: the app's rules are the same in prod and dev."
        }
        return env == .prod
            ? "Reads, plus everyday writes. Every DELETE asks for Touch ID. Account and member settings are never written."
            : "POST and PUT go through, and deletes of test data. Credential and access settings stay blocked."
    }
}
