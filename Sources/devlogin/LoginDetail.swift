import SwiftUI

// MARK: - Detail

struct AccountDetail: View {
    @EnvironmentObject private var store: Store
    let original: Account?
    let toast: (String) -> Void
    /// Called with the saved account's id, or nil after a delete or cancel.
    let onDone: (String?) -> Void

    @State private var draft: Account
    @State private var password = ""
    @State private var loadedPassword: String?
    @State private var revealed = false
    @State private var scramble: String?
    @State private var idEdited: Bool
    @State private var confirmDelete = false
    @State private var saveBurst = 0.0
    @State private var shake = 0

    init(original: Account?, toast: @escaping (String) -> Void, onDone: @escaping (String?) -> Void) {
        self.original = original
        self.toast = toast
        self.onDone = onDone
        _draft = State(initialValue: original ?? Account(id: "", name: "", meta: AccountMeta()))
        _idEdited = State(initialValue: original != nil)
    }

    private var env: AccountEnvironment { draft.meta.environment }
    private var isDirty: Bool { original == nil || draft != original || (!password.isEmpty && password != loadedPassword) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                FormSection("Login") { loginRows }
                FormSection("What agents see",
                            footer: "Everything here except the password shows up in `devlogin list`.") { contextRows }
                FormSection("Agent access") { agentRows }
                if let original, original == draft {
                    FormSection("Terminal") {
                        CommandRow(command: "devlogin fill \(original.id) email --target ios")
                        RowDivider()
                        CommandRow(command: "devlogin fill \(original.id) password --target android")
                    }
                    .transition(.opacity)
                }
                if original != nil {
                    Button("Delete Login…", role: .destructive) { confirmDelete = true }
                        .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 24)
            .padding(.bottom, 90)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .safeAreaInset(edge: .bottom) {
            // Save/Revert only appear once there is something to save.
            if original == nil || isDirty {
                actionBar.transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: draft)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: isDirty)
        .confirmationDialog("Delete \(draft.name)?", isPresented: $confirmDelete) {
            Button("Delete from Keychain", role: .destructive) {
                if let original, store.perform({ try Keychain.delete(original.id) }) {
                    toast("Deleted \(original.name)")
                    onDone(nil)
                }
            }
        } message: {
            Text("Agents won't be able to use this login anymore.")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 16) {
            AvatarTile(seed: draft.id, size: 72)
            VStack(alignment: .leading, spacing: 3) {
                TextField("Login name", text: $draft.name, prompt: Text("Name this login").foregroundStyle(.tertiary))
                    .textFieldStyle(.plain)
                    .font(Theme.titleFont)
                    .onChange(of: draft.name) { _, name in
                        if !idEdited { draft.id = slugify(name) }
                    }
                HStack(spacing: 6) {
                    EnvironmentDot(environment: env)
                    Text(env.label)
                    if !draft.meta.role.isEmpty {
                        Text("·")
                        Text(draft.meta.role)
                    }
                    if draft.meta.platform != .both {
                        Text("·")
                        Text(draft.meta.platform.label)
                    }
                    if !draft.meta.email.isEmpty {
                        Text("·")
                        Text(draft.meta.email).lineLimit(1)
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Rows

    @ViewBuilder
    private var loginRows: some View {
        FormRow("Email") {
            TextField("Email", text: $draft.meta.email, prompt: Text("dev-owner@example.com").foregroundStyle(.tertiary))
                .textContentType(.username)
        }
        RowDivider()
        FormRow("Password") {
            HStack {
                Group {
                    if let scramble {
                        Text(scramble).font(.body.monospaced()).foregroundStyle(.secondary)
                    } else if revealed {
                        TextField("Password", text: $password).font(.body.monospaced())
                    } else {
                        SecureField("Password", text: $password, prompt: Text(original == nil ? "Required" : "Unchanged").foregroundStyle(.tertiary))
                    }
                }
                .textContentType(.password)
                .frame(maxWidth: .infinity, alignment: .leading)
                if original != nil || !password.isEmpty {
                    Button(action: toggleReveal) {
                        Image(systemName: revealed ? "eye.slash" : "eye")
                            .contentTransition(.symbolEffect(.replace))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(revealed ? "Hide password" : "Show password")
                }
            }
        }
        if !password.allSatisfy(\.isASCII) {
            RowNote(text: "Android can only type ASCII characters.", systemImage: "exclamationmark.triangle", color: .orange)
        }
    }

    @ViewBuilder
    private var contextRows: some View {
        FormRow("ID") {
            TextField("ID", text: Binding(get: { draft.id }, set: { draft.id = $0; idEdited = true }), prompt: Text("dev-owner").foregroundStyle(.tertiary))
                .font(.body.monospaced())
        }
        RowDivider()
        FormRow("Environment") {
            EnvironmentPicker(selection: $draft.meta.environment)
                .onChange(of: draft.meta.environment) { _, env in
                    if env == .prod { draft.meta.agentAllowed = false }
                }
        }
        RowDivider()
        FormRow("Used on") {
            PlatformPicker(selection: $draft.meta.platform)
        }
        RowDivider()
        FormRow("Role") {
            TextField("Role", text: $draft.meta.role, prompt: Text("owner, admin, editor…").foregroundStyle(.tertiary))
        }
        RowDivider()
        FormRow("Server") {
            TextField("Server", text: $draft.meta.server, prompt: Text("Optional").foregroundStyle(.tertiary))
        }
        RowDivider()
        FormRow("Notes", alignment: .firstTextBaseline) {
            TextField("Notes", text: $draft.meta.description, prompt: Text("What this login is good for").foregroundStyle(.tertiary), axis: .vertical)
                .lineLimit(1...4)
        }
    }

    @ViewBuilder
    private var agentRows: some View {
        HStack(spacing: 14) {
            BlinkingRobot(awake: draft.meta.agentAllowed)
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(draft.meta.agentAllowed ? "Agents can fill this login" : "Agents can't fill this login")
                Text(draft.meta.agentAllowed
                     ? "They run devlogin fill and never see the password."
                     : "Agents still see it in the list and can ask you to log in.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .contentTransition(.opacity)
            Spacer()
            Toggle("Agents can fill this login", isOn: $draft.meta.agentAllowed)
                .toggleStyle(.switch)
                .labelsHidden()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        if env == .prod && draft.meta.agentAllowed {
            RowNote(text: "This is a production login.", systemImage: "exclamationmark.triangle", color: .orange)
                .transition(.opacity)
        }
    }

    // MARK: Actions

    private var actionBar: some View {
        HStack(spacing: 10) {
            if let validationError, original == nil || draft != original {
                Text(validationError)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 8)
                    .modifier(Shake(animatableData: CGFloat(shake)))
                    .transition(.opacity)
            }
            if original == nil {
                Button("Cancel") { onDone(nil) }
            } else {
                Button("Revert", action: revert)
            }
            Button(original == nil ? "Add Login" : "Save", action: save)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .overlay { PixelBurst(progress: saveBurst).allowsHitTesting(false) }
        }
        .controlSize(.large)
        .padding(8)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, 32)
        .padding(.bottom, 18)
        .frame(maxWidth: 744, alignment: .trailing)
        .frame(maxWidth: .infinity)
        .animation(.easeInOut(duration: 0.2), value: validationError)
    }

    private var validationError: String? {
        if draft.name.trimmingCharacters(in: .whitespaces).isEmpty { return "Add a name" }
        if draft.id.isEmpty { return "Add an ID" }
        if draft.id != slugify(draft.id) { return "IDs use lowercase letters, digits and dashes" }
        if store.accounts.contains(where: { $0.id == draft.id && $0.id != original?.id }) { return "That ID is taken" }
        if draft.meta.email.isEmpty { return "Add an email" }
        if original == nil && password.isEmpty { return "Add a password" }
        return nil
    }

    private func toggleReveal() {
        if revealed {
            revealed = false
            return
        }
        if let original, password.isEmpty {
            guard store.perform({ loadedPassword = try Keychain.password(original.id) }) else { return }
            password = loadedPassword ?? ""
        }
        // Decode-style reveal: random glyphs settle into the real characters.
        let target = password
        Task {
            let glyphs = Array("#%&@$*+=?/<>")
            for step in 0...12 {
                let settled = Int(Double(target.count) * Double(step) / 12)
                scramble = String(target.enumerated().map { $0.offset < settled ? $0.element : glyphs.randomElement()! })
                try? await Task.sleep(for: .milliseconds(25))
            }
            scramble = nil
            revealed = true
        }
    }

    private func revert() {
        guard let original else { return }
        draft = original
        password = ""
        loadedPassword = nil
        revealed = false
    }

    private func save() {
        if validationError != nil {
            withAnimation(.linear(duration: 0.4)) { shake += 1 }
            return
        }
        let ok: Bool
        if let original {
            let changed = !password.isEmpty && password != loadedPassword
            ok = store.perform { try Keychain.update(original.id, to: draft, password: changed ? password : nil) }
        } else {
            ok = store.perform { try Keychain.add(draft, password: password) }
        }
        guard ok else { return }
        // Back to "Unchanged", so a second Save doesn't rewrite the password (and reset its access list).
        password = ""
        loadedPassword = nil
        revealed = false
        saveBurst = 0
        withAnimation(.easeOut(duration: 0.6)) { saveBurst = 1 }
        toast(original == nil ? "Added \(draft.name)" : "Saved")
        if original == nil || original?.id != draft.id { onDone(draft.id) }
    }
}
