import AppKit
import SwiftUI

/// Adding a token for a terminal program. Same cards and time presets as a secret's page.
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
    @State private var expiry = ExpiryPresetPicker.inDays(90)
    @State private var shake = 0

    /// gh always goes through Keyling's proxy (see SecretOps.add); everything else gets the value in its variable.
    private var viaProxy: Bool { SecretOps.isGh(program) }

    var body: some View {
        DetailPage {
            DetailHeader(detail: "A token for one terminal program, behind Touch ID") {
                ItemTile(icon: nil, name: id, size: PickableTile.size, ring: Theme.background, placeholder: "key.fill")
            } title: {
                Text(id.isEmpty ? "New secret" : id)
            } chips: {
                Chip(text: WindowText.describe(windowMinutes), symbol: "timer")
                Chip(text: "Secure Enclave", symbol: "cpu")
            }
            FormSection("Token", symbol: "key.fill",
                        footer: "Paste it once. It is sealed with this Mac's Secure Enclave and can't be shown again, so keep a copy in your password manager.") {
                FormRow("Token") { SecureField("Token", text: $token, prompt: hint("Paste the token")) }
            }
            FormSection("Who gets it", symbol: "person.badge.key",
                        footer: viaProxy ? "gh never sees the token: it talks to Keyling's proxy, which adds it per request." : nil) {
                FormRow("Name") { TextField("Name", text: $id, prompt: hint("e.g. my-api")).font(.body.monospaced()) }
                RowDivider()
                FormRow("Program") {
                    HStack {
                        TextField("Program", text: $program, prompt: hint("e.g. /opt/homebrew/bin/my-cli")).font(.body.monospaced())
                        Button("Choose…", action: choose)
                    }
                }
                RowDivider()
                FormRow("Variable") { TextField("Variable", text: $envVar, prompt: hint("e.g. MY_API_KEY")).font(.body.monospaced()) }
            }
            FormSection("How long an approval lasts", symbol: "timer",
                        footer: "In your own terminal, one Touch ID lasts until you are away from the Mac this long, or the screen locks. A Claude Code session keeps its approval until it exits, 8 h at most.") {
                WindowPresetPicker(minutes: $windowMinutes, allowsZero: !viaProxy)
                    .padding(14)
            }
            FormSection("Expiry", symbol: "calendar",
                        footer: "Keyling reminds you from \(Expiry.warnDays) days before and refuses once it has expired.") {
                ExpiryPresetPicker(hasExpiry: $hasExpiry, date: $expiry)
                    .padding(14)
            }
        }
        .safeAreaInset(edge: .bottom) {
            ActionBar(message: validationError, shake: shake) {
                Button("Cancel") { onDone(nil) }
                Button("Add Secret", action: add)
                    .buttonStyle(.accent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .onChange(of: viaProxy) { _, proxy in
            if proxy, windowMinutes == 0 { windowMinutes = 15 }
        }
    }

    /// The same checks `SecretOps.add` makes, said before the click instead of as an alert after it.
    private var validationError: String? {
        if token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Paste the token" }
        if id.isEmpty { return "Add a name" }
        if id != slugify(id) { return "Names use lowercase letters, digits and dashes" }
        if store.secrets.contains(where: { $0.id == id }) { return "That name is taken" }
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
            withAnimation(Motion.shake) { shake += 1 }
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
