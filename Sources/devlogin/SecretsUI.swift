import AppKit
import SwiftUI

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
        DetailPage {
            DetailHeader(detail: "\(secret.policy.requestedPath) → \(secret.policy.envVar)") {
                SecretTile(seed: secret.id, unlocked: secret.unlocked, size: Theme.headerTile)
            } title: {
                Text(secret.id)
            } chips: {
                LockChip(unlocked: secret.unlocked, until: secret.unlockedUntil)
                Chip(text: WindowText.describe(secret.policy.windowSeconds / 60), symbol: "touchid")
                if let expires = secret.expires { ExpiryChip(date: expires) }
            }
            if let expires = secret.expires, let note = expiryNote(expires) {
                Banner(text: note, systemImage: "exclamationmark.triangle", color: Expiry.daysLeft(expires) < 0 ? .red : .orange)
            }
            FormSection("Who gets it",
                        footer: "Only this program receives the token, in this variable. If the program changes (an update), Keyling refuses until you trust the new one.") {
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
                        WindowStepper(minutes: $windowMinutes)
                        Spacer()
                        if windowMinutes != secret.policy.windowSeconds / 60 {
                            Button("Apply…") { run("Window changed") { _ = try SecretOps.setWindow(secret.id, minutes: windowMinutes) } }
                                .disabled(busy)
                        }
                    }
                }
                RowDivider()
                FormRow("Right now") {
                    HStack(spacing: 6) {
                        Group {
                            if secret.unlocked {
                                Text("Unlocked, closes in")
                                UnlockCountdown(until: secret.unlockedUntil).monospacedDigit()
                            } else {
                                Text("Locked")
                            }
                        }
                        .foregroundStyle(secret.unlocked ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                        Spacer()
                        if secret.unlocked {
                            Button("Lock Now") { run("Locked") { _ = Agent.lock() } }
                        }
                    }
                }
            }
            FormSection("Expiry", footer: "Keyling reminds you from 7 days before and refuses once it has expired.") {
                FormRow("Expires") {
                    HStack {
                        ExpiryPicker(hasExpiry: $hasExpiry, date: $expiry)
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
    @State private var shake = 0

    var body: some View {
        DetailPage {
            DetailHeader(detail: "A token for a terminal program, behind Touch ID") {
                SecretTile(seed: id, unlocked: false, size: Theme.headerTile)
            } title: {
                Text(id.isEmpty ? "New secret" : id)
            } chips: {
                Chip(text: WindowText.describe(windowMinutes), symbol: "touchid")
                Chip(text: "Secure Enclave", symbol: "cpu")
            }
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
                FormRow("Stays open") { WindowStepper(minutes: $windowMinutes) }
                RowDivider()
                FormRow("Expires") {
                    HStack {
                        ExpiryPicker(hasExpiry: $hasExpiry, date: $expiry)
                        Spacer()
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            ActionBar(message: validationError, shake: shake) {
                Button("Cancel") { onDone(nil) }
                Button("Add Secret", action: add)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    /// The same checks `SecretOps.add` makes, said before the click instead of as an alert after it.
    private var validationError: String? {
        if token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Paste the token" }
        if id.isEmpty { return "Add an ID" }
        if id != slugify(id) { return "IDs use lowercase letters, digits and dashes" }
        if store.secrets.contains(where: { $0.id == id }) { return "That ID is taken" }
        if !program.hasPrefix("/") { return "Give the program's full path" }
        if envVar.range(of: "^[A-Z_][A-Z0-9_]*$", options: .regularExpression) == nil { return "The variable needs a name like GH_TOKEN" }
        return nil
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
        if validationError != nil {
            withAnimation(.linear(duration: 0.4)) { shake += 1 }
            return
        }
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

// MARK: - Pieces

enum WindowText {
    static func describe(_ minutes: Int) -> String {
        minutes == 0 ? "Asks every time" : "\(minutes) min window"
    }
}

struct WindowStepper: View {
    @Binding var minutes: Int

    var body: some View {
        Stepper(value: $minutes, in: 0...240, step: 5) {
            Text(minutes == 0 ? "Ask every time" : "\(minutes) min")
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(.default, value: minutes)
        }
    }
}

struct ExpiryPicker: View {
    @Binding var hasExpiry: Bool
    @Binding var date: Date

    var body: some View {
        Toggle("Expires", isOn: $hasExpiry).labelsHidden().toggleStyle(.switch)
        if hasExpiry {
            DatePicker("", selection: $date, displayedComponents: .date).labelsHidden()
        }
    }
}

/// "Locked", or "Unlocked 12:40" in green while the window is open.
struct LockChip: View {
    let unlocked: Bool
    let until: Date?

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: unlocked ? "lock.open.fill" : "lock.fill")
                .imageScale(.small)
                .contentTransition(.symbolEffect(.replace))
            if unlocked {
                Text("Unlocked")
                UnlockCountdown(until: until).monospacedDigit()
            } else {
                Text("Locked")
            }
        }
        .chipStyle(tint: unlocked ? .green : nil)
    }
}

struct ExpiryChip: View {
    let date: Date

    var body: some View {
        let days = Expiry.daysLeft(date)
        let text = days < 0 ? "Expired" : days == 0 ? "Expires today" : "Expires in \(days) d"
        Chip(text: text, symbol: "calendar", tint: days < 0 ? .red : days <= Expiry.warnDays ? .orange : nil)
    }
}
