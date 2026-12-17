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
    @State private var shake = 0
    /// What is typed in the Server field but not yet a chip. Save adds it.
    @State private var serverPending = ""

    init(original: Account?, toast: @escaping (String) -> Void, onDone: @escaping (String?) -> Void) {
        self.original = original
        self.toast = toast
        self.onDone = onDone
        _draft = State(initialValue: original ?? Account(id: "", name: "", meta: AccountMeta()))
        _idEdited = State(initialValue: original != nil)
    }

    #if DEBUG
    /// Render tests: a page with unsaved edits.
    init(original: Account, editedTo draft: Account) {
        self.init(original: original, toast: { _ in }, onDone: { _ in })
        _draft = State(initialValue: draft)
    }
    #endif

    private var env: AccountEnvironment { draft.meta.environment }
    private var hasUnsavedChanges: Bool {
        original == nil || draft != original || (!password.isEmpty && password != loadedPassword)
            || !AccountMeta.splitServers(serverPending).isEmpty
    }

    var body: some View {
        DetailPage(spacing: 14) {
            header
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fieldBanner(.locked, shape: .person, lens: .trailing(70), lensHeight: 62, restingHue: env.tint)
                .padding(.bottom, 8)
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 0) { formRows }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card()
                Text("Everything here except the password shows up in `keyling list`.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
            VStack(alignment: .leading, spacing: 0) { agentRow }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
            if let original, original == draft {
                TerminalDisclosure(commands: ["keyling fill \(original.id) email --target ios",
                                              "keyling fill \(original.id) password --target android"])
                    .transition(.opacity)
            }
            if original != nil {
                QuietDeleteButton(title: "Delete Login…") { confirmDelete = true }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if original == nil || hasUnsavedChanges {
                actionBar.transition(.arrive(from: .bottom))
            }
        }
        .animation(Motion.fade, value: draft)
        .animation(Motion.change, value: hasUnsavedChanges)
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
            PickableTile(icon: draft.meta.icon, name: draft.name, environment: env) { draft.meta.icon = $0 }
            VStack(alignment: .leading, spacing: 6) {
                TextField("Login name", text: $draft.name, prompt: Text("Name this login").foregroundStyle(.tertiary), axis: .vertical)
                    .lineLimit(1...3)
                    .textFieldStyle(.plain)
                    .font(Theme.titleFont)
                    .onChange(of: draft.name) { _, name in
                        if !idEdited { draft.id = slugify(name) }
                    }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    EnvBadge(environment: env)
                    if let place = draft.meta.servers.first ?? (draft.meta.email.isEmpty ? nil : draft.meta.email) {
                        Text(place)
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: Rows

    @ViewBuilder
    private var formRows: some View {
        FormRow("Email") {
            TextField("Email", text: $draft.meta.email, prompt: Text("dev-owner@example.com").foregroundStyle(.tertiary), axis: .vertical)
                .lineLimit(1...3)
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
            RowNote(text: "Android can only type ASCII characters.", systemImage: "exclamationmark.triangle", color: Theme.warning)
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
            TextField("Role", text: $draft.meta.role, prompt: Text("owner, admin, viewer…").foregroundStyle(.tertiary))
        }
        RowDivider()
        FormRow(draft.meta.servers.count > 1 ? "Servers" : "Server") {
            ServerField(servers: $draft.meta.servers, pending: $serverPending)
        }
        RowDivider()
        FormRow("Notes", alignment: .firstTextBaseline) {
            TextField("Notes", text: $draft.meta.description, prompt: Text("What this login is good for").foregroundStyle(.tertiary), axis: .vertical)
                .lineLimit(1...4)
        }
        RowDivider()
        FormRow("ID") {
            TextField("ID", text: Binding(get: { draft.id }, set: { draft.id = $0; idEdited = true }), prompt: Text("dev-owner").foregroundStyle(.tertiary))
                .font(.body.monospaced())
        }
    }

    @ViewBuilder
    private var agentRow: some View {
        HStack(spacing: 12) {
            Image(systemName: draft.meta.agentAllowed ? "sparkles" : "lock.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(draft.meta.agentAllowed ? Theme.accent : Theme.muted)
                .frame(width: 22)
                .contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 2) {
                Text(draft.meta.agentAllowed ? "Agents can fill this login" : "Agents can't fill this login")
                Text(draft.meta.agentAllowed
                     ? "They run keyling fill and never see the password."
                     : "Agents still see it in the list and can ask you to log in.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .contentTransition(.opacity)
            Spacer(minLength: 8)
            Toggle("Agents can fill this login", isOn: $draft.meta.agentAllowed)
                .toggleStyle(.switch)
                .labelsHidden()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        if env == .prod && draft.meta.agentAllowed {
            RowNote(text: "This is a production login.", systemImage: "exclamationmark.triangle", color: Theme.warning)
                .transition(.opacity)
        }
    }

    // MARK: Actions

    private var actionBar: some View {
        ActionBar(message: original == nil || draft != original ? validationError : nil, shake: shake) {
            if original == nil {
                Button("Cancel") { onDone(nil) }
            } else {
                Button("Revert", action: revert)
            }
            Button(original == nil ? "Add Login" : "Save", action: save)
                .buttonStyle(.accent)
                .keyboardShortcut(.defaultAction)
        }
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
        serverPending = ""
        password = ""
        loadedPassword = nil
        revealed = false
    }

    private func save() {
        draft.meta.servers = AccountMeta.cleanServers(draft.meta.servers + AccountMeta.splitServers(serverPending))
        serverPending = ""
        if validationError != nil {
            withAnimation(Motion.shake) { shake += 1 }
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
        toast(original == nil ? "Added \(draft.name)" : "Saved")
        if original == nil || original?.id != draft.id { onDone(draft.id) }
    }
}

// MARK: - Servers

/// The hosts a login works on, as chips: the web UI, the API, any other host.
/// Return, a comma or a space turns what was typed into a chip, a pasted list is split, and ⌫ in
/// the empty field removes the last chip.
struct ServerField: View {
    @Binding var servers: [String]
    @Binding var pending: String

    var body: some View {
        FlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(servers, id: \.self) { server in
                HStack(spacing: 4) {
                    Text(server).fixedSize(horizontal: false, vertical: true)
                    Button {
                        servers.removeAll { $0 == server }
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Remove \(server)")
                }
                .padding(.leading, 9)
                .padding(.trailing, 7)
                .padding(.vertical, 3)
                .background(.secondary.opacity(0.14), in: Capsule())
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
            TextField("Server", text: $pending,
                      prompt: Text(servers.isEmpty ? "Optional, e.g. app.example.com" : "Add another").foregroundStyle(.tertiary))
                .frame(minWidth: 140)
                .onSubmit(commit)
                .onChange(of: pending) { _, text in
                    if text.contains(where: { $0 == "," || $0.isWhitespace }) { commit() }
                }
                .onKeyPress(.delete) {
                    guard pending.isEmpty, !servers.isEmpty else { return .ignored }
                    servers.removeLast()
                    return .handled
                }
        }
        .animation(Motion.change, value: servers)
    }

    private func commit() {
        let added = AccountMeta.splitServers(pending)
        pending = ""
        if !added.isEmpty { servers = AccountMeta.cleanServers(servers + added) }
    }
}

/// Lays children out left to right and wraps to a new line when the row is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for (index, size) in row.items {
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row { var items: [(Int, CGSize)] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for (index, subview) in subviews.enumerated() {
            var size = subview.sizeThatFits(.unspecified)
            if size.width > width { size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            let needed = row.items.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.items.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.items.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.items.append((index, size))
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}
