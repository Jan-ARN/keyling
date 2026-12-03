import SwiftUI

/// One stored secret: its state up top, then what can be changed (each change through the same
/// Touch ID-gated SecretOps call the CLI uses), then who gets it and what it was used for.
struct SecretDetail: View {
    @EnvironmentObject private var store: Store
    let secret: SecretOps.Info
    let toast: (String) -> Void
    let onDeleted: () -> Void

    @State private var windowMinutes: Int
    @State private var hasExpiry: Bool
    @State private var expiry: Date
    @State private var busy = false
    @State private var confirmDelete = false

    init(secret: SecretOps.Info, toast: @escaping (String) -> Void, onDeleted: @escaping () -> Void) {
        self.secret = secret
        self.toast = toast
        self.onDeleted = onDeleted
        _windowMinutes = State(initialValue: secret.policy.windowSeconds / 60)
        _hasExpiry = State(initialValue: secret.expires != nil)
        _expiry = State(initialValue: secret.expires ?? ExpiryPresetPicker.inDays(90))
    }

    private var policy: SecretPolicy { secret.policy }
    /// Only tier A (and env-mode secrets) have an idle window to choose; B and C are fixed.
    private var tier: Tier? { policy.isProxy ? policy.tierValue : nil }

    var body: some View {
        DetailPage {
            header
            SecretHero(secret: secret) { run("Locked \(secret.id)") { _ = Agent.lock(id: secret.id) } }
            if let expires = secret.expires, let note = expiryNote(expires) {
                Banner(text: note, systemImage: "exclamationmark.triangle.fill",
                       color: Expiry.daysLeft(expires) < 0 ? Theme.prod : Theme.warning)
            }
            if secret.environment != nil {
                EnvironmentCard(secret: secret, busy: busy) { env in
                    let value = env == .dev ? "dev" : "prod"
                    run("Now under the \(env.label.lowercased()) rules") { try SecretOps.setEnvironment(secret.id, value) }
                }
            }
            windowCard
            expiryCard
            whoCard
            if policy.isProxy { RecentRequests(secret: secret) }
            FormSection("Terminal", symbol: "terminal") {
                CommandRow(command: "keyling exec \(secret.id) -- …")
                RowDivider()
                CommandRow(command: "keyling unlock \(secret.id)")
            }
            DeleteButton(title: "Delete Secret…") { confirmDelete = true }
        }
        .animation(.easeInOut(duration: 0.25), value: secret.unlocked)
        .confirmationDialog("Delete \(secret.id)?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                run("Deleted \(secret.id)") { try SecretOps.remove(secret.id) }
                onDeleted()
            }
        } message: {
            Text("Programs using it stop working until you add the token again (keep a copy in 1Password).")
        }
    }

    // MARK: Header

    private var header: some View {
        DetailHeader(detail: subtitle) {
            SecretTile(seed: secret.id, unlocked: secret.unlocked, size: Theme.headerTile)
        } title: {
            HStack(spacing: 10) {
                Text(secret.id)
                if let env = secret.environment { EnvBadge(environment: env, large: true) }
            }
        } chips: {
            if let profile = policy.profile { Chip(text: profile, symbol: "point.3.connected.trianglepath.dotted") }
            if let tier { Chip(text: "Tier \(tier.rawValue)", symbol: "touchid") }
            if let upstream = policy.upstream { Chip(text: upstream, symbol: "globe") }
        }
    }

    private var subtitle: String {
        policy.isProxy ? "\(secret.programName) through Keyling's proxy" : "\(secret.programName) gets it in \(policy.envVar)"
    }

    // MARK: Cards

    @ViewBuilder
    private var windowCard: some View {
        switch tier {
        case .b?:
            FormSection("Unlock window", symbol: "timer") {
                RowText("One Touch ID lasts 8 hours (tier B). It survives screen lock and closes on sleep, logout and Lock.")
            }
        case .c?:
            FormSection("Unlock window", symbol: "timer") {
                RowText("No Touch ID (tier C). The value stays sealed; only a `keyling exec` session of the pinned program can use it, and it never sees the value.")
            }
        default:
            FormSection("Unlock window", symbol: "timer",
                        footer: "How long one fingerprint lasts while it is in use. Screen lock, sleep and Lock end it early; 8 h is the most in a row. Applying asks for Touch ID.") {
                VStack(alignment: .leading, spacing: 12) {
                    WindowPresetPicker(minutes: $windowMinutes, allowsZero: !policy.isProxy)
                    if windowMinutes != policy.windowSeconds / 60 {
                        ApplyRow(text: "Was \(WindowText.short(policy.windowSeconds / 60))", busy: busy) {
                            run("Window is now \(WindowText.short(windowMinutes))") { _ = try SecretOps.setWindow(secret.id, minutes: windowMinutes) }
                        } revert: { windowMinutes = policy.windowSeconds / 60 }
                    }
                }
                .padding(14)
            }
        }
    }

    private var expiryCard: some View {
        FormSection("Expiry", symbol: "calendar",
                    footer: "Keyling reminds you from \(Expiry.warnDays) days before and refuses once it has expired. Saving asks for Touch ID.") {
            VStack(alignment: .leading, spacing: 12) {
                ExpiryPresetPicker(hasExpiry: $hasExpiry, date: $expiry)
                if expiryChanged {
                    ApplyRow(text: "Was: \(secret.expires.map(Expiry.describe) ?? "never expires")", busy: busy) {
                        run("Expiry saved") { try SecretOps.setExpiry(secret.id, hasExpiry ? Calendar.current.startOfDay(for: expiry) : nil) }
                    } revert: {
                        hasExpiry = secret.expires != nil
                        expiry = secret.expires ?? ExpiryPresetPicker.inDays(90)
                    }
                }
            }
            .padding(14)
            if let url = secret.renewURL.flatMap(URL.init(string:)) {
                RowDivider()
                FormRow("Renew at") { Link(url.absoluteString, destination: url).lineLimit(1) }
            }
        }
    }

    private var whoCard: some View {
        FormSection("Who gets it", symbol: "person.badge.key",
                    footer: "Only this program, unchanged, can use it. After an update Keyling refuses until you trust the new one (`keyling repin \(secret.id)`).") {
            FormRow("Program") { Text(policy.requestedPath).font(.body.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle) }
            RowDivider()
            FormRow(policy.isProxy ? "Stand-in in" : "Variable") { Text(policy.envVar).font(.body.monospaced()) }
            if let port = policy.port {
                RowDivider()
                FormRow("Listens on") { Text(verbatim: "127.0.0.1:\(port)").font(.body.monospaced()) }
            }
            RowDivider()
            FormRow("Fingerprint") { Text(String(policy.binarySHA256.prefix(16)) + "…").font(.body.monospaced()).foregroundStyle(.secondary) }
        }
    }

    // MARK: Logic

    private var expiryChanged: Bool {
        hasExpiry != (secret.expires != nil)
            || (hasExpiry && secret.expires.map { !Calendar.current.isDate($0, inSameDayAs: expiry) } ?? false)
    }

    private func expiryNote(_ date: Date) -> String? {
        let days = Expiry.daysLeft(date)
        if days < 0 { return "Expired. Make a new token and add it again." }
        if days <= Expiry.warnDays { return "Expires \(Expiry.describe(date)). Make a new token soon." }
        return nil
    }

    /// Runs off the main thread, since some actions wait for Touch ID.
    private func run(_ success: String, _ action: @escaping () throws -> Void) {
        busy = true
        Task.detached {
            let error: String?
            do { try action(); error = nil } catch let e { error = "\(e)" }
            await MainActor.run {
                busy = false
                if let error { store.error = error } else { toast(success) }
                store.reload()
            }
        }
    }
}

/// A pending change: what it was, Revert, and Apply (which raises Touch ID).
struct ApplyRow: View {
    let text: String
    let busy: Bool
    let apply: () -> Void
    let revert: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(text).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Button("Revert", action: revert).disabled(busy)
            Button(action: apply) {
                Label("Apply", systemImage: "touchid")
            }
            .buttonStyle(.accent)
            .disabled(busy)
        }
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

/// A plain sentence inside a card.
struct RowText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(.init(text))
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
