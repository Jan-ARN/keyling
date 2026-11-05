import AppKit
import SwiftUI

// MARK: - Sidebar row

struct SecretRow: View {
    let secret: SecretOps.Info

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.accent.opacity(0.18))
                Image(systemName: "touchid").foregroundStyle(Theme.accent)
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(secret.id).fontWeight(.medium).lineLimit(1)
                Text(URL(fileURLWithPath: secret.policy.requestedPath).lastPathComponent + " · " + secret.policy.envVar)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if let expires = secret.expires, Expiry.daysLeft(expires) <= Expiry.warnDays {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .help("Expires \(Expiry.describe(expires))")
            }
            Image(systemName: secret.unlocked ? "lock.open.fill" : "lock.fill")
                .font(.caption2)
                .foregroundStyle(secret.unlocked ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary))
                .help(secret.unlocked ? "Unlocked right now" : "Locked")
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Existing secret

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
        _expiry = State(initialValue: secret.expires ?? Calendar.current.date(byAdding: .day, value: 90, to: Date())!)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                SecretHeader(title: secret.id, subtitle: secret.unlocked ? "Unlocked right now" : "Locked · Touch ID only",
                             unlocked: secret.unlocked)
                if let expires = secret.expires, let note = expiryNote(expires) {
                    RowNote(text: note, systemImage: "exclamationmark.triangle", color: .orange)
                }
                FormSection("Who gets it",
                            footer: "Only this program receives the token, in this variable. If the program changes (an update), Dev Login refuses until you trust the new one.") {
                    FormRow("Program") { Text(secret.policy.requestedPath).font(.body.monospaced()).textSelection(.enabled) }
                    RowDivider()
                    FormRow("Variable") { Text(secret.policy.envVar).font(.body.monospaced()) }
                    RowDivider()
                    FormRow("Fingerprint") { Text(String(secret.policy.binarySHA256.prefix(16)) + "…").font(.body.monospaced()).foregroundStyle(.secondary) }
                }
                FormSection("Unlocking",
                            footer: "One fingerprint keeps it usable for this long. Sleep, screen lock and Lock Now end it early. Changing it asks for Touch ID.") {
                    FormRow("Stays open") {
                        HStack {
                            Stepper(value: $windowMinutes, in: 0...240, step: 5) {
                                Text(windowMinutes == 0 ? "Ask every time" : "\(windowMinutes) min")
                            }
                            Spacer()
                            if windowMinutes != secret.policy.windowSeconds / 60 {
                                Button("Apply…") { run("Window changed") { _ = try SecretOps.setWindow(secret.id, minutes: windowMinutes) } }
                                    .disabled(busy)
                            }
                        }
                    }
                    RowDivider()
                    FormRow("Right now") {
                        HStack {
                            Text(secret.unlocked ? "Unlocked" : "Locked").foregroundStyle(.secondary)
                            Spacer()
                            if secret.unlocked {
                                Button("Lock Now") { run("Locked") { _ = Agent.lock() } }
                            }
                        }
                    }
                }
                FormSection("Expiry", footer: "Dev Login reminds you from 7 days before and refuses once it has expired.") {
                    FormRow("Expires") {
                        HStack {
                            Toggle("Expires", isOn: $hasExpiry).labelsHidden().toggleStyle(.switch)
                            if hasExpiry {
                                DatePicker("", selection: $expiry, displayedComponents: .date).labelsHidden()
                            }
                            Spacer()
                            if expiryChanged {
                                Button("Save") { run("Expiry saved") { try SecretOps.setExpiry(secret.id, hasExpiry ? expiry : nil) } }
                            }
                        }
                    }
                    if let url = secret.renewURL.flatMap(URL.init(string:)) {
                        RowDivider()
                        FormRow("Renew at") { Link(url.absoluteString, destination: url) }
                    }
                }
                if secret.policy.isProxy { ProxyActivity(secret: secret) }
                FormSection("Terminal") {
                    CommandRow(command: "devlogin exec \(secret.id) -- …")
                    RowDivider()
                    CommandRow(command: "devlogin unlock \(secret.id)")
                }
                Button("Delete Secret…", role: .destructive) { confirmDelete = true }
                    .buttonStyle(.bordered)
            }
            .padding(.horizontal, 32)
            .padding(.top, 24)
            .padding(.bottom, 40)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .confirmationDialog("Delete \(secret.id)?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                run("Deleted \(secret.id)") { try SecretOps.remove(secret.id) }
                onDeleted()
            }
        } message: {
            Text("Programs using it stop working until you add the token again (keep a copy in 1Password).")
        }
    }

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

// MARK: - New secret

struct NewSecretView: View {
    @EnvironmentObject private var store: Store
    let toast: (String) -> Void
    let onDone: (String?) -> Void

    @State private var id = ""
    @State private var program = ""
    @State private var envVar = ""
    @State private var token = ""
    @State private var windowMinutes = 15
    @State private var hasExpiry = true
    @State private var expiry = Calendar.current.date(byAdding: .day, value: 90, to: Date())!

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                SecretHeader(title: id.isEmpty ? "New secret" : id, subtitle: "A token for a terminal program, behind Touch ID",
                             unlocked: false)
                FormSection("Token", footer: "Paste it once. It is sealed with this Mac's Secure Enclave and can't be shown again, so keep a copy in 1Password.") {
                    FormRow("Token") { SecureField("Token", text: $token, prompt: Text("Paste the token").foregroundStyle(.tertiary)) }
                }
                FormSection("Who gets it") {
                    FormRow("Name") { TextField("Name", text: $id, prompt: hint("e.g. myapi")).font(.body.monospaced()) }
                    RowDivider()
                    FormRow("Program") {
                        HStack {
                            TextField("Program", text: $program, prompt: hint("e.g. /opt/homebrew/bin/myapi")).font(.body.monospaced())
                            Button("Choose…", action: choose)
                        }
                    }
                    RowDivider()
                    FormRow("Variable") { TextField("Variable", text: $envVar, prompt: hint("e.g. MYAPI_API_KEY")).font(.body.monospaced()) }
                }
                FormSection("Unlocking") {
                    FormRow("Stays open") {
                        Stepper(value: $windowMinutes, in: 0...240, step: 5) {
                            Text(windowMinutes == 0 ? "Ask every time" : "\(windowMinutes) min")
                        }
                    }
                    RowDivider()
                    FormRow("Expires") {
                        HStack {
                            Toggle("Expires", isOn: $hasExpiry).labelsHidden().toggleStyle(.switch)
                            if hasExpiry { DatePicker("", selection: $expiry, displayedComponents: .date).labelsHidden() }
                            Spacer()
                        }
                    }
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 24)
            .padding(.bottom, 90)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 10) {
                Button("Cancel") { onDone(nil) }
                Button("Add Secret", action: add)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(token.isEmpty || id.isEmpty || program.isEmpty || envVar.isEmpty)
            }
            .controlSize(.large)
            .padding(8)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal, 32)
            .padding(.bottom, 18)
            .frame(maxWidth: 744, alignment: .trailing)
            .frame(maxWidth: .infinity)
        }
    }

    private func hint(_ text: String) -> Text { Text(text).foregroundStyle(.tertiary) }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        panel.treatsFilePackagesAsDirectories = true
        if panel.runModal() == .OK, let url = panel.url { program = url.path }
    }

    private func add() {
        let ok = store.perform {
            _ = try SecretOps.add(id: id, program: program, envVar: envVar, windowMinutes: windowMinutes,
                                  expires: hasExpiry ? Calendar.current.startOfDay(for: expiry) : nil,
                                  renewURL: nil, value: token)
        }
        token = ""
        if ok {
            toast("Added \(id)")
            onDone(id)
        }
    }
}

struct SecretHeader: View {
    let title: String
    let subtitle: String
    let unlocked: Bool

    var body: some View {
        HStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(LinearGradient(colors: [Theme.accent.opacity(0.55), Theme.accent.opacity(0.25)],
                                         startPoint: .top, endPoint: .bottom))
                Image(systemName: unlocked ? "lock.open.fill" : "touchid")
                    .font(.system(size: 30))
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
            }
            .frame(width: 72, height: 72)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Theme.titleFont)
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
