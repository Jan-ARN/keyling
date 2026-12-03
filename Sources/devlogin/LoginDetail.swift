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
    /// What is typed in the Server field but not yet a chip. Save adds it.
    @State private var serverPending = ""

    init(original: Account?, toast: @escaping (String) -> Void, onDone: @escaping (String?) -> Void) {
        self.original = original
        self.toast = toast
        self.onDone = onDone
        _draft = State(initialValue: original ?? Account(id: "", name: "", meta: AccountMeta()))
        _idEdited = State(initialValue: original != nil)
    }

    private var env: AccountEnvironment { draft.meta.environment }
    private var isDirty: Bool {
        original == nil || draft != original || (!password.isEmpty && password != loadedPassword)
            || !AccountMeta.splitServers(serverPending).isEmpty
    }

    var body: some View {
        DetailPage {
            header
            FormSection("Login", symbol: "person.fill") { loginRows }
            FormSection("What agents see", symbol: "eye",
                        footer: "Everything here except the password shows up in `keyling list`.") { contextRows }
            FormSection("Agent access", symbol: "sparkles") { agentRows }
            if let original, original == draft {
                FormSection("Terminal", symbol: "terminal") {
                    CommandRow(command: "keyling fill \(original.id) email --target ios")
                    RowDivider()
                    CommandRow(command: "keyling fill \(original.id) password --target android")
                }
                .transition(.opacity)
            }
            if original != nil {
                DeleteButton(title: "Delete Login…") { confirmDelete = true }
            }
        }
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
        DetailHeader(detail: draft.meta.email) {
            AvatarTile(seed: draft.id, size: Theme.headerTile)
        } title: {
            TextField("Login name", text: $draft.name, prompt: Text("Name this login").foregroundStyle(.tertiary))
                .textFieldStyle(.plain)
                .onChange(of: draft.name) { _, name in
                    if !idEdited { draft.id = slugify(name) }
                }
        } chips: {
            EnvBadge(environment: env, large: true)
            if !draft.meta.role.isEmpty { Chip(text: draft.meta.role) }
            if draft.meta.platform != .both { Chip(text: draft.meta.platform.label, symbol: draft.meta.platform.symbol) }
            Chip(text: draft.meta.agentAllowed ? "Agents can fill" : "Agents locked out",
                 symbol: draft.meta.agentAllowed ? "sparkles" : "lock.fill",
                 tint: draft.meta.agentAllowed ? Theme.accent : nil)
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
            RowNote(text: "Android can only type ASCII characters.", systemImage: "exclamationmark.triangle", color: Theme.warning)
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
        FormRow(draft.meta.servers.count > 1 ? "Servers" : "Server") {
            ServerField(servers: $draft.meta.servers, pending: $serverPending)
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
                     ? "They run keyling fill and never see the password."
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
                .overlay { PixelBurst(progress: saveBurst).allowsHitTesting(false) }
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

// MARK: - Servers

/// The hosts a login works on, as chips: the web UI, the API the mobile app uses, a workspace.
/// Return, a comma or a space turns what was typed into a chip, a pasted list is split, and ⌫ in
/// the empty field removes the last chip.
struct ServerField: View {
    @Binding var servers: [String]
    @Binding var pending: String

    var body: some View {
        FlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(servers, id: \.self) { server in
                HStack(spacing: 4) {
                    Text(server).lineLimit(1)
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
                      prompt: Text(servers.isEmpty ? "Optional, e.g. team.example.com" : "Add another").foregroundStyle(.tertiary))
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
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: servers)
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
            size.width = min(size.width, width)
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
