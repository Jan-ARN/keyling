import SwiftUI

struct KeylingApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = Store()
    @AppStorage(AccentChoice.key) private var accent = AccentChoice.blue
    @AppStorage(AppearanceChoice.key) private var appearance = AppearanceChoice.dark

    var body: some Scene {
        WindowGroup("Keyling") {
            ContentView()
                .environmentObject(store)
                .tint(Theme.accent)
                .preferredColorScheme(appearance.colorScheme)
                // Theme colours read the accent when drawn, so nothing else tells a view it changed.
                .id(accent)
                .frame(minWidth: 860, minHeight: 580)
        }
        // No toolbar: the rail and the vault strip run up to the top edge.
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        Settings {
            SettingsTabs()
                .tint(Theme.accent)
                .preferredColorScheme(appearance.colorScheme)
                .id(accent)
        }
    }
}

/// Keyling > Settings (⌘,).
struct SettingsTabs: View {
    @StateObject private var secretFiles = SecretExceptionsModel()
    @StateObject private var alerts = DiscordAlertsModel()

    var body: some View {
        TabView {
            AppearanceSettings()
                .tabItem { Label("Appearance", systemImage: "paintpalette") }
            SecretFilesSettings(model: secretFiles)
                .tabItem { Label("Secret files", systemImage: "lock.doc") }
            DiscordAlertsSettings(model: alerts)
                .tabItem { Label("Alerts", systemImage: "bell.badge") }
        }
    }
}

/// How the app looks.
struct AppearanceSettings: View {
    @AppStorage(AccentChoice.key) private var accent = AccentChoice.blue
    @AppStorage(AppearanceChoice.key) private var appearance = AppearanceChoice.dark

    var body: some View {
        Form {
            Picker("Accent", selection: $accent) {
                ForEach(AccentChoice.allCases) { choice in
                    Label {
                        Text(choice.label)
                    } icon: {
                        Image(systemName: "circle.fill").foregroundStyle(Color(nsColor: choice.stops(dark: true).fill))
                    }
                    .tag(choice)
                }
            }
            .pickerStyle(.radioGroup)
            Picker("Appearance", selection: $appearance) {
                ForEach(AppearanceChoice.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
        }
        .formStyle(.grouped)
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
final class Store: ObservableObject {
    @Published var accounts: [Account] = []
    @Published var secrets: [SecretOps.Info] = []
    @Published var error: String?
    /// The login keychain is locked: nothing can be read until the user unlocks it.
    @Published var keychainLocked = false
    /// The secret an Unlock button is waiting on Touch ID for.
    @Published private(set) var unlocking: String?
    private var loadedOnce = false
    /// Render tests hold fixed data: reload never reads the keychain.
    private var frozen = false

    init() {}

    #if DEBUG
    convenience init(preview accounts: [Account], secrets: [SecretOps.Info]) {
        self.init()
        self.accounts = accounts
        self.secrets = secrets
        frozen = true
    }

    func previewUnlocking(_ id: String?) { unlocking = id }
    #endif

    func reload() {
        guard !frozen else { return }
        // Runs every few seconds: it must neither make macOS ask for the keychain password nor
        // raise an alert each time. A locked keychain shows as a banner with an Unlock button.
        let locked = LoginKeychain.isLocked
        if locked != keychainLocked { keychainLocked = locked }
        guard !locked else { return }
        do {
            let latest = try Keychain.list()
            if latest != accounts { accounts = latest }
            loadedOnce = true
        } catch {
            if !loadedOnce { loadedOnce = true; self.error = "\(error)" }
        }
        if let latest = try? SecretOps.all(), latest != secrets { secrets = latest }
    }

    /// The one keychain dialog Keyling opens on purpose: the user pressed Unlock.
    func unlockKeychain() {
        LoginKeychain.unlockAskingUser()
        reload()
    }

    /// Every Unlock button: `keyling unlock <id>` in this process (pin check, prompt broker, Touch ID),
    /// off the main thread. `done` gets one plain sentence for a toast.
    func unlock(_ id: String, done: @escaping (String) -> Void) {
        guard unlocking == nil else { return }
        unlocking = id
        Task.detached {
            let message: String
            do {
                _ = try SecretCLI.unlockWindow(id, asker: "Keyling (Unlock button)")
                message = "Unlocked \(id)"
            } catch {
                message = Self.unlockFailure(id, error)
            }
            await MainActor.run {
                self.unlocking = nil
                self.reload()
                done(message)
            }
        }
    }

    nonisolated static func unlockFailure(_ id: String, _ error: Error) -> String {
        let text = String(describing: error)
        if text.contains("changed since it was approved") {
            return "\(id)'s program changed since you trusted it. Run keyling repin \(id) in Terminal."
        }
        if text.contains("not asking again") { return "Touch ID was denied a few times. Try again in a minute." }
        if text.contains("denied") || text.contains("nobody confirmed") || text.contains("not confirmed") {
            return "Touch ID wasn't confirmed. \(id) stays locked."
        }
        if text.contains("another Touch ID prompt") { return "Another Touch ID prompt is open. Finish that one first." }
        return "Couldn't unlock \(id): \(PromptText.clean(text, cap: 120))"
    }

    func perform(_ action: () throws -> Void) -> Bool {
        do {
            try action()
            reload()
            return true
        } catch let error as KeychainError where error.removedFromKeyling {
            // The login is gone from Keyling; the message only says what to clean up by hand.
            self.error = "\(error)"
            reload()
            return true
        } catch {
            self.error = "\(error)"
            return false
        }
    }
}

// MARK: - Root

struct ContentView: View {
    @EnvironmentObject private var store: Store
    @State private var selection: String?
    @State private var space: Space = .home
    /// The last pick in each list, so going back to a space shows what was open there.
    @State private var lastPick: [Space: String] = [:]
    @State private var creating = false
    @State private var creatingSecret = false
    /// Help has no list row (it opens from the rail's ?), so it is its own state, not a selection.
    @State private var showingHelp = false
    @State private var showingPalette = false
    @State private var search = ""
    @State private var toast: String?
    @State private var windowWidth: CGFloat = 0
    @ObservedObject private var watch = WatchCenter.shared
    @Environment(\.openSettings) private var openSettings

    init() {}

    #if DEBUG
    /// Render tests open the window on one page.
    init(selection: String?, space: Space? = nil, creating: Bool = false, creatingSecret: Bool = false, help: Bool = false, palette: Bool = false) {
        _selection = State(initialValue: selection)
        _space = State(initialValue: space ?? selection.map(Space.init(tag:)) ?? (creating ? .logins : creatingSecret ? .secrets : .home))
        _showingHelp = State(initialValue: help)
        _creating = State(initialValue: creating)
        _creatingSecret = State(initialValue: creatingSecret)
        _showingPalette = State(initialValue: palette)
    }
    #endif

    private var filtered: [Account] {
        store.accounts.filter {
            matches([$0.name, $0.id, $0.meta.email, $0.meta.role, $0.meta.environment.rawValue])
        }
    }

    private var filteredSecrets: [SecretOps.Info] {
        store.secrets.filter { matches([$0.id, $0.policy.envVar, $0.policy.requestedPath]) }
    }

    private func matches(_ fields: [String]) -> Bool {
        search.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(search) }
    }

    private var backdropTint: Color? {
        if creating || creatingSecret { return nil }
        if let selectedSecret { return selectedSecret.unlocked ? Theme.accent : nil }
        return selected?.meta.environment.tint
    }

    private var selected: Account? { store.accounts.first { $0.id == selection } }
    private var selectedSecret: SecretOps.Info? { store.secrets.first { "secret:\($0.id)" == selection } }

    var body: some View {
        HStack(spacing: 0) {
            Rail(space: showingHelp ? nil : space, watchAlert: watch.snapshot.unseenAlerts > 0,
                 anyOpen: store.secrets.contains(where: \.unlocked), helpOpen: showingHelp,
                 onSelect: go, onPalette: { showingPalette.toggle() }, onHelp: openHelp)
            VStack(spacing: 0) {
                VaultStrip(secrets: store.secrets, alerts: watch.snapshot.unseenAlerts, unlocking: store.unlocking,
                           onUnlock: unlock, onLock: lock, onLockAll: lockAll,
                           onOpenWatch: { go(.watch) }, onPalette: { showingPalette = true })
                if store.keychainLocked { keychainBanner }
                HStack(spacing: 0) {
                    if space.hasList && !showingHelp { list }
                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background { Backdrop(tint: backdropTint) }
                }
            }
        }
        // The rail and the strip run up to the window's top edge; the traffic lights sit on the rail.
        .ignoresSafeArea(.container, edges: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .background(Theme.background)
        .background { shortcuts }
        .onChange(of: selection) { _, new in
            guard let new else { return }
            creating = false
            creatingSecret = false
            showingHelp = false
            let owner = Space(tag: new)
            space = owner
            lastPick[owner] = new
        }
        .onChange(of: space) { search = "" }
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
        .overlay {
            if showingPalette {
                CommandPalette(items: paletteItems) { showingPalette = false }
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: showingPalette)
        .overlay(alignment: .top) {
            if let toast {
                ToastView(text: toast)
                    .padding(.top, VaultStrip.height + 12)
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

    private var keychainBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.fill")
            Text("Your login keychain is locked, so Keyling can't read logins or secrets.")
            Spacer()
            Button("Unlock…") { store.unlockKeychain() }
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.warning.opacity(0.18))
    }

    /// Shortcuts that belong to no visible button.
    private var shortcuts: some View {
        ZStack {
            Button("New Login", action: startCreating).keyboardShortcut("n")
            Button("New Secret", action: startCreatingSecret).keyboardShortcut("n", modifiers: [.command, .shift])
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    // MARK: List column

    @ViewBuilder
    private var list: some View {
        switch space {
        case .logins:
            SpaceList(title: "Logins", count: store.accounts.count, search: $search, prompt: "Search logins",
                      addTitle: "Add login", onAdd: startCreating, width: listWidth) {
                ForEach(filtered) { account in
                    SpaceRow(selected: selection == account.id) { pick(account.id) } content: { AccountRow(account: account) }
                }
                if !search.isEmpty && filtered.isEmpty { noMatch }
            }
        case .secrets:
            SpaceList(title: "Secrets", count: store.secrets.count, search: $search, prompt: "Search secrets",
                      addTitle: "Add secret", onAdd: startCreatingSecret, width: listWidth) {
                ForEach(filteredSecrets) { secret in
                    let tag = "secret:\(secret.id)"
                    SpaceRow(selected: selection == tag) { pick(tag) } content: { SecretRow(secret: secret) }
                }
                if !search.isEmpty && filteredSecrets.isEmpty { noMatch }
            }
        case .home, .watch, .tools:
            EmptyView()
        }
    }

    private var listWidth: CGFloat { SpaceList<EmptyView>.width(window: windowWidth) }

    private var noMatch: some View {
        Text("No match for “\(search)”")
            .font(.callout)
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
    }

    // MARK: Navigation

    static let security = "security"

    /// A rail button: the space, on what was picked there last (or its first entry).
    private func go(_ target: Space) {
        withAnimation(.easeOut(duration: 0.2)) {
            showingHelp = false
            creating = false
            creatingSecret = false
            switch target {
            case .home:
                selection = nil
            case .watch:
                selection = Self.security
            case .logins:
                selection = valid(lastPick[.logins]) ?? store.accounts.first?.id
            case .secrets:
                selection = valid(lastPick[.secrets]) ?? store.secrets.first.map { "secret:\($0.id)" }
            case .tools:
                selection = lastPick[.tools] ?? Tool.tabOrder.first?.tag
            }
            space = target
        }
    }

    /// A list row, a Home tile or ⌘K: that entry, wherever the window was (Help, a new login form).
    private func pick(_ tag: String) {
        creating = false
        creatingSecret = false
        showingHelp = false
        selection = tag
        space = Space(tag: tag)
    }

    /// A remembered pick that still exists.
    private func valid(_ tag: String?) -> String? {
        guard let tag else { return nil }
        let exists = store.accounts.contains { $0.id == tag } || store.secrets.contains { "secret:\($0.id)" == tag }
        return exists ? tag : nil
    }

    private func openHelp() {
        withAnimation(.easeOut(duration: 0.2)) {
            creating = false
            creatingSecret = false
            showingHelp = true
        }
    }

    /// The menu bar's "Open Watch…" and a tapped alert ask for the Security screen. The window may be
    /// created after the request, so this also runs on appear.
    private func openSecurityIfAsked() {
        guard watch.openRequests > 0 else { return }
        watch.openRequests = 0
        creating = false
        creatingSecret = false
        showingHelp = false
        selection = Self.security
        space = .watch
    }

    @ViewBuilder
    private var detail: some View {
        if showingHelp {
            HelpView()
                .id("help")
                .transition(.opacity)
        } else {
            switch space {
            case .home:
                HomeView(logins: store.accounts, secrets: store.secrets, unlocking: store.unlocking, onUnlock: unlock, onLock: lock,
                         onLockAll: lockAll, onGo: go, onTool: { pick($0.tag) }, onPick: pick,
                         onNewLogin: startCreating, onNewSecret: startCreatingSecret)
                    .id("home")
                    .transition(.opacity)
            case .watch:
                SecurityView(toast: showToast)
                    .id(Self.security)
                    .transition(.opacity)
            case .tools:
                if let tool = Tool(tag: selection) ?? Tool.tabOrder.first {
                    ToolsSpace(tool: tool, toast: showToast) { pick($0.tag) }
                        .id("tools")
                        .transition(.opacity)
                }
            case .secrets:
                secretDetail
            case .logins:
                loginDetail
            }
        }
    }

    @ViewBuilder
    private var secretDetail: some View {
        if creatingSecret {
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
        } else {
            SpacePlaceholder(shape: .keyhole, title: store.secrets.isEmpty ? "No secrets yet" : "Pick a secret",
                             text: "Tokens for terminal tools like gh, released to one pinned program after Touch ID.",
                             button: "New Secret", action: startCreatingSecret)
        }
    }

    @ViewBuilder
    private var loginDetail: some View {
        if creating {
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
            SpacePlaceholder(shape: .person, title: store.accounts.isEmpty ? "No logins yet" : "Pick a login",
                             text: "Test accounts agents fill into simulators, Android and Firefox without seeing the password.",
                             button: "New Login", action: startCreating)
        }
    }

    private func startCreating() {
        withAnimation(.easeOut(duration: 0.2)) {
            selection = nil
            showingHelp = false
            creatingSecret = false
            creating = true
            space = .logins
        }
    }

    private func startCreatingSecret() {
        withAnimation(.easeOut(duration: 0.2)) {
            selection = nil
            showingHelp = false
            creating = false
            creatingSecret = true
            space = .secrets
        }
    }

    // MARK: Locking

    /// Every Lock all button (strip, Home, ⌘K): `keyling lock`, off the main thread.
    private func lockAll() {
        Task.detached {
            _ = Agent.lock()
            await MainActor.run { store.reload() }
        }
        showToast("Locked")
    }

    /// Touch ID for one secret, as `keyling unlock <id>`.
    private func unlock(_ id: String) {
        store.unlock(id) { showToast($0, seconds: 3.5) }
    }

    /// A pill's own Lock, as the secret page's and the menu bar's: only this secret's window closes.
    private func lock(_ id: String) {
        Task.detached {
            _ = Agent.lock(id: id)
            await MainActor.run { store.reload() }
        }
        showToast("Locked \(id)")
    }

    // MARK: Command palette

    private var paletteItems: [CommandPalette.Item] {
        var items: [CommandPalette.Item] = []
        if store.secrets.contains(where: \.unlocked) {
            items.append(.init(id: "lock-all", symbol: "lock.fill", title: "Lock all", kind: "Action", run: lockAll))
        }
        for secret in store.secrets where !secret.unlocked {
            items.append(.init(id: "unlock:\(secret.id)", symbol: "touchid", title: "Unlock \(secret.id)", kind: "Action") { unlock(secret.id) })
        }
        items.append(.init(id: "new-login", symbol: "person.badge.plus", title: "New login", kind: "Action", run: startCreating))
        items.append(.init(id: "new-secret", symbol: "key", title: "New secret", kind: "Action", run: startCreatingSecret))
        items.append(.init(id: "settings", symbol: "gearshape", title: "Settings", kind: "Action", run: { openSettings() }))
        for item in Space.shown {
            items.append(.init(id: "space:\(item.rawValue)", symbol: item.symbol, title: "Go to \(item.title)", kind: "⌘\(item.shortcut.character)") {
                go(item)
            })
        }
        for account in store.accounts {
            items.append(.init(id: "login:\(account.id)", symbol: "person.crop.circle", title: account.name,
                               detail: account.meta.email, kind: "Login",
                               tile: ItemTile(icon: account.meta.icon, name: account.name, size: 20)) { pick(account.id) })
        }
        for secret in store.secrets {
            items.append(.init(id: "secret:\(secret.id)", symbol: "key", title: secret.id, detail: secret.programName, kind: "Secret",
                               tile: ItemTile(icon: secret.icon, name: secret.id, size: 20, unlocked: secret.unlocked,
                                              placeholder: "key.fill")) { pick("secret:\(secret.id)") })
        }
        for tool in Tool.tabOrder {
            items.append(.init(id: tool.tag, symbol: tool.symbol, title: tool.title, kind: "Tool") { pick(tool.tag) })
        }
        return items
    }

    private func showToast(_ text: String) { showToast(text, seconds: 1.8) }

    private func showToast(_ text: String, seconds: Double) {
        toast = text
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if toast == text { toast = nil }
        }
    }
}
