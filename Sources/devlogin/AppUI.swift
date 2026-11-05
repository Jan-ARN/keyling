import SwiftUI

struct KeylingApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = Store()

    var body: some Scene {
        WindowGroup("Keyling") {
            ContentView()
                .environmentObject(store)
                .tint(Theme.accent)
                .frame(minWidth: 860, minHeight: 580)
        }
        .windowToolbarStyle(.unified)
    }
}

@MainActor
final class Store: ObservableObject {
    @Published var accounts: [Account] = []
    @Published var secrets: [SecretOps.Info] = []
    @Published var error: String?

    func reload() {
        do {
            accounts = try Keychain.list()
            // Refreshed every few seconds; a failed read must not raise an alert each time.
            if let latest = try? SecretOps.all(), latest != secrets { secrets = latest }
        } catch { self.error = "\(error)" }
    }

    func perform(_ action: () throws -> Void) -> Bool {
        do {
            try action()
            reload()
            return true
        } catch {
            self.error = "\(error)"
            return false
        }
    }
}

/// The whole visual system in one place. One brand accent (the icon's violet), one surface style,
/// and environment colors used only as small status dots.
enum Theme {
    static let accent = Color(red: 0.47, green: 0.38, blue: 1.0)
    static let cardRadius: CGFloat = 14
    static let labelWidth: CGFloat = 112
    static let titleFont = Font.system(size: 24, weight: .bold, design: .rounded)
}

extension AccountEnvironment {
    var tint: Color {
        switch self {
        case .dev: .green
        case .prod: .red
        }
    }

    var label: String {
        switch self {
        case .dev: "Dev"
        case .prod: "Prod"
        }
    }
}

// MARK: - Root

struct ContentView: View {
    @EnvironmentObject private var store: Store
    @State private var selection: String?
    @State private var creating = false
    @State private var creatingSecret = false
    @State private var search = ""
    @State private var toast: String?
    @ObservedObject private var watch = WatchCenter.shared

    private var filtered: [Account] {
        guard !search.isEmpty else { return store.accounts }
        return store.accounts.filter {
            [$0.name, $0.id, $0.meta.email, $0.meta.role, $0.meta.environment.rawValue]
                .contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    private var selected: Account? { store.accounts.first { $0.id == selection } }
    private var selectedSecret: SecretOps.Info? { store.secrets.first { "secret:\($0.id)" == selection } }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
                .background { Backdrop(tint: creating ? nil : selected?.meta.environment.tint) }
        }
        .toolbar(removing: .title)
        .onChange(of: selection) { _, new in
            if new != nil { creating = false; creatingSecret = false }
        }
        .onAppear {
            store.reload()
            openSecurityIfAsked()
        }
        .onChange(of: watch.openRequests) { openSecurityIfAsked() }
        .task {
            // Keeps the locked/unlocked state of secrets current.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                store.reload()
            }
        }
        .overlay(alignment: .top) {
            if let toast {
                ToastView(text: toast)
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: toast)
        .alert("Keychain error", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: {
            Text(store.error ?? "")
        }
    }

    private var sidebar: some View {
        List(selection: $selection) {
            Section("Logins") {
                ForEach(filtered) { account in
                    AccountRow(account: account).tag(account.id)
                }
            }
            Section("Watch") {
                SecurityRow().tag(Self.security)
            }
            Section("Secrets") {
                ForEach(store.secrets) { secret in
                    SecretRow(secret: secret).tag("secret:\(secret.id)")
                }
                if store.secrets.isEmpty {
                    Button("Add a token…", action: startCreatingSecret)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .searchable(text: $search, placement: .sidebar, prompt: "Search")
        .navigationSplitViewColumnWidth(min: 240, ideal: 270)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: filtered.map(\.id))
        .safeAreaInset(edge: .bottom) { sidebarFooter }
        .toolbar {
            ToolbarItem {
                Button(action: startCreating) {
                    Label("New Login", systemImage: "plus")
                }
                .keyboardShortcut("n")
                .help("New login (⌘N)")
            }
            ToolbarItem {
                Button(action: startCreatingSecret) {
                    Label("New Secret", systemImage: "key")
                }
                .help("New secret: a token for a terminal program, behind Touch ID")
            }
        }
    }

    private var sidebarFooter: some View {
        let agentCount = store.accounts.filter(\.meta.agentAllowed).count
        return HStack(spacing: 7) {
            PixelSpriteView(sprite: Sprites.robot(awake: agentCount > 0)).frame(height: 13)
            Text("\(store.accounts.count) logins, \(agentCount) for agents")
                .contentTransition(.numericText())
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .animation(.default, value: store.accounts.count)
    }

    static let security = "security"

    /// The menu bar's "Open Watch…" and a tapped alert ask for the Security screen. The window may be
    /// created after the request, so this also runs on appear.
    private func openSecurityIfAsked() {
        guard watch.openRequests > 0 else { return }
        watch.openRequests = 0
        creating = false
        creatingSecret = false
        selection = Self.security
    }

    @ViewBuilder
    private var detail: some View {
        if selection == Self.security {
            SecurityView(toast: showToast)
                .id(Self.security)
                .transition(.opacity)
        } else if creatingSecret {
            NewSecretView(toast: showToast) { id in
                creatingSecret = false
                store.reload()
                selection = id.map { "secret:\($0)" }
            }
            .id("new-secret")
            .transition(.opacity)
        } else if let secret = selectedSecret {
            SecretDetail(secret: secret, toast: showToast) { selection = nil }
                .id(secret.id)
                .transition(.opacity)
        } else if creating {
            AccountDetail(original: nil, toast: showToast) { id in
                creating = false
                selection = id
            }
            .id("new")
            .transition(.opacity)
        } else if let account = selected {
            AccountDetail(original: account, toast: showToast) { selection = $0 }
                .id(account.id)
                .transition(.opacity)
        } else {
            EmptyStateView(hasAccounts: !store.accounts.isEmpty, onCreate: startCreating)
        }
    }

    private func startCreating() {
        withAnimation(.easeOut(duration: 0.2)) {
            selection = nil
            creatingSecret = false
            creating = true
        }
    }

    private func startCreatingSecret() {
        withAnimation(.easeOut(duration: 0.2)) {
            selection = nil
            creating = false
            creatingSecret = true
        }
    }

    private func showToast(_ text: String) {
        toast = text
        Task {
            try? await Task.sleep(for: .seconds(1.8))
            if toast == text { toast = nil }
        }
    }
}

// MARK: - Sidebar row

struct AccountRow: View {
    let account: Account
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            AvatarTile(seed: account.id, size: 30)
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
            EnvironmentDot(environment: account.meta.environment)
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

// MARK: - Avatar

/// Rounded tile with the account's pixel invader. The pixels build up whenever the seed changes.
struct AvatarTile: View {
    let seed: String
    let size: CGFloat
    @State private var reveal = 0.0

    var body: some View {
        let hue = Sprites.hue(seed: seed)
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .fill(LinearGradient(colors: [Color(hue: hue, saturation: 0.5, brightness: 0.4),
                                              Color(hue: hue, saturation: 0.6, brightness: 0.24)],
                                     startPoint: .top, endPoint: .bottom))
            PixelSpriteView(sprite: Sprites.avatar(seed: seed.isEmpty ? "new" : seed), reveal: reveal)
                .padding(size * 0.15)
        }
        .frame(width: size, height: size)
        .onAppear { build() }
        .onChange(of: seed) { build() }
    }

    private func build() {
        reveal = 0
        withAnimation(.easeOut(duration: 0.5)) { reveal = 1 }
    }
}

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
                            footer: "Everything here except the password shows up in `keyling list`.") { contextRows }
                FormSection("Agent access") { agentRows }
                if let original, original == draft {
                    FormSection("Terminal") {
                        CommandRow(command: "keyling fill \(original.id) email --target ios")
                        RowDivider()
                        CommandRow(command: "keyling fill \(original.id) password --target android")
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

// MARK: - Form building blocks

/// Settings-style group: a title above one rounded surface holding divided rows.
struct FormSection<Content: View>: View {
    let title: String
    let footer: String?
    @ViewBuilder let content: Content

    init(_ title: String, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .padding(.leading, 4)
            VStack(alignment: .leading, spacing: 0) { content }
                .background(.background.opacity(0.65), in: .rect(cornerRadius: Theme.cardRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                        .strokeBorder(.separator, lineWidth: 0.5)
                }
            if let footer {
                Text(.init(footer))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
        }
    }
}

struct FormRow<Content: View>: View {
    let label: String
    let alignment: VerticalAlignment
    @ViewBuilder let content: Content
    @FocusState private var focused: Bool

    init(_ label: String, alignment: VerticalAlignment = .center, @ViewBuilder content: () -> Content) {
        self.label = label
        self.alignment = alignment
        self.content = content()
    }

    var body: some View {
        HStack(alignment: alignment, spacing: 12) {
            Text(label)
                .foregroundStyle(focused ? Theme.accent : .secondary)
                .frame(width: Theme.labelWidth, alignment: .leading)
            content
                .textFieldStyle(.plain)
                .focused($focused)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.15), value: focused)
    }
}

struct RowDivider: View {
    var body: some View {
        Divider().padding(.leading, 14)
    }
}

struct RowNote: View {
    let text: String
    let systemImage: String
    let color: Color

    var body: some View {
        VStack(spacing: 0) {
            RowDivider()
            Label(text, systemImage: systemImage)
                .font(.callout)
                .foregroundStyle(color)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Segmented control where a neutral pill slides to the selected option.
struct PillPicker<Value: Hashable, Content: View>: View {
    let options: [Value]
    @Binding var selection: Value
    @ViewBuilder let label: (Value) -> Content
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) { selection = option }
                } label: {
                    label(option)
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(selection == option ? .primary : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background {
                            if selection == option {
                                Capsule()
                                    .fill(.background)
                                    .shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5)
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(.quaternary.opacity(0.6), in: Capsule())
    }
}

/// Environment choice; color only lives in the dots.
struct EnvironmentPicker: View {
    @Binding var selection: AccountEnvironment

    var body: some View {
        PillPicker(options: AccountEnvironment.allCases, selection: $selection) { env in
            HStack(spacing: 6) {
                EnvironmentDot(environment: env)
                Text(env.label)
            }
        }
    }
}

struct PlatformPicker: View {
    @Binding var selection: LoginPlatform

    var body: some View {
        PillPicker(options: LoginPlatform.allCases, selection: $selection) { platform in
            Label(platform.label, systemImage: platform.symbol)
        }
    }
}

extension LoginPlatform {
    var symbol: String {
        switch self {
        case .both: "laptopcomputer.and.iphone"
        case .web: "globe"
        case .mobile: "iphone"
        }
    }
}

/// The pixel robot that sleeps when agents are locked out and blinks now and then when awake.
struct BlinkingRobot: View {
    let awake: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.12)) { context in
            let tick = Int(context.date.timeIntervalSinceReferenceDate / 0.12)
            PixelSpriteView(sprite: Sprites.robot(awake: awake, blink: awake && tick % 32 == 0))
        }
        .keyframeAnimator(initialValue: 1.0, trigger: awake) { content, scale in
            content.scaleEffect(scale)
        } keyframes: { _ in
            SpringKeyframe(1.2, duration: 0.12)
            SpringKeyframe(1.0, duration: 0.3)
        }
    }
}

struct CommandRow: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            Text(command)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.4))
                    copied = false
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(copied ? Theme.accent : .secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.borderless)
            .help("Copy command")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

// MARK: - Empty state, toast, effects

struct EmptyStateView: View {
    let hasAccounts: Bool
    let onCreate: () -> Void
    @State private var reveal = 0.0

    var body: some View {
        VStack(spacing: 14) {
            PixelSpriteView(sprite: Sprites.robotKey, reveal: reveal, shadow: true)
                .frame(width: 200)
                .phaseAnimator([false, true]) { content, up in
                    content.offset(y: up ? -5 : 3)
                } animation: { _ in .easeInOut(duration: 2.4) }
                .padding(.bottom, 12)
            Text(hasAccounts ? "Select a login" : "No logins yet")
                .font(Theme.titleFont)
            Text("Store test accounts once. Agents fill them into the\nsimulator for you and never see the password.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button(hasAccounts ? "New Login" : "Add a Login", action: onCreate)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.top, 8)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { withAnimation(.easeOut(duration: 1)) { reveal = 1 } }
    }
}

struct ToastView: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
            Text(text)
        }
        .font(.callout.weight(.medium))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
    }
}

/// A few square "pixels" popping out of the Save button: the one place the pixel style meets the controls.
struct PixelBurst: View, Animatable {
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            guard progress > 0, progress < 1 else { return }
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let colors: [Color] = [Theme.accent, Color(red: 0.96, green: 0.72, blue: 0.19)]
            for i in 0..<10 {
                let angle = Double(i) / 10 * 2 * .pi + 0.3
                let distance = 16 + progress * 30
                let s = 4 * (1 - progress * 0.5)
                let p = CGPoint(x: center.x + cos(angle) * distance * 1.7, y: center.y + sin(angle) * distance)
                context.fill(Path(CGRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s)),
                             with: .color(colors[i % colors.count].opacity(1 - progress)))
            }
        }
        .frame(width: 200, height: 110)
    }
}

struct Shake: GeometryEffect {
    var animatableData: CGFloat
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 5 * sin(animatableData * .pi * 6), y: 0))
    }
}

/// Quiet, slowly drifting gradient behind the detail pane, with a faint hint of the login's environment.
struct Backdrop: View {
    let tint: Color?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let base = dark ? Color(red: 0.09, green: 0.085, blue: 0.13) : Color(red: 0.965, green: 0.96, blue: 0.985)
        let brand = Theme.accent.opacity(dark ? 0.22 : 0.10)
        let hint = (tint ?? Theme.accent).opacity(dark ? 0.12 : 0.07)
        TimelineView(.animation(minimumInterval: 1 / 20)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            MeshGradient(
                width: 3, height: 3,
                points: [
                    [0, 0], [Float(0.5 + 0.1 * sin(t * 0.11)), 0], [1, 0],
                    [0, 0.5], [Float(0.5 + 0.12 * sin(t * 0.13)), Float(0.5 + 0.1 * cos(t * 0.09))], [1, 0.5],
                    [0, 1], [0.5, 1], [1, 1],
                ],
                colors: [
                    brand, base, base,
                    base, base, hint,
                    base, hint, base,
                ]
            )
            .background(base)
        }
        .animation(.easeInOut(duration: 0.6), value: tint)
        .ignoresSafeArea()
    }
}
