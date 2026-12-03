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
        .windowToolbarStyle(.unified)
        Settings {
            AppearanceSettings()
                .tint(Theme.accent)
                .preferredColorScheme(appearance.colorScheme)
                .id(accent)
        }
    }
}

/// Keyling > Settings (⌘,): how the app looks.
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
    @State private var creating = false
    @State private var creatingSecret = false
    /// Help has no sidebar row (it opens from the footer's ?), so it is its own state, not a selection.
    @State private var showingHelp = false
    @State private var search = ""
    @State private var toast: String?
    @ObservedObject private var watch = WatchCenter.shared

    init() {}

    #if DEBUG
    /// Render tests open the window on one page.
    init(selection: String?, creating: Bool = false, creatingSecret: Bool = false, help: Bool = false) {
        _selection = State(initialValue: selection)
        _showingHelp = State(initialValue: help)
        _creating = State(initialValue: creating)
        _creatingSecret = State(initialValue: creatingSecret)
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

    private var emptyArt: KeyholeArt.State {
        if watch.snapshot.unseenAlerts > 0 { return .alert }
        return store.secrets.contains(where: \.unlocked) ? .unlocked : .locked
    }

    private var selected: Account? { store.accounts.first { $0.id == selection } }
    private var selectedSecret: SecretOps.Info? { store.secrets.first { "secret:\($0.id)" == selection } }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
                .background { Backdrop(tint: backdropTint) }
        }
        .toolbar(removing: .title)
        .onChange(of: selection) { _, new in
            if new != nil { creating = false; creatingSecret = false; showingHelp = false }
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
        .safeAreaInset(edge: .top, spacing: 0) {
            if store.keychainLocked {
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
        }
        .alert("Keychain error", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: {
            Text(store.error ?? "")
        }
    }

    private var sidebar: some View {
        List(selection: $selection) {
            if search.isEmpty || !filtered.isEmpty {
                Section {
                    ForEach(filtered) { account in
                        AccountRow(account: account).tag(account.id)
                    }
                    if store.accounts.isEmpty {
                        SidebarEmptyRow(sprite: Sprites.avatar(seed: "new"), text: "Add a login…", action: startCreating)
                    }
                } header: {
                    SidebarHeader(title: "Logins", count: store.accounts.count)
                }
            }
            if search.isEmpty {
                Section {
                    SecurityRow().tag(Self.security)
                }
            }
            if search.isEmpty || !filteredSecrets.isEmpty {
                Section {
                    ForEach(filteredSecrets) { secret in
                        SecretRow(secret: secret).tag("secret:\(secret.id)")
                    }
                    if store.secrets.isEmpty {
                        SidebarEmptyRow(sprite: Sprites.lock(open: false), text: "Add a token…", action: startCreatingSecret)
                    }
                } header: {
                    SidebarHeader(title: "Secrets", count: store.secrets.count)
                }
            }
            if search.isEmpty {
                Section {
                    ForEach(Tool.allCases) { tool in
                        ToolRow(tool: tool).tag(tool.tag)
                    }
                } header: {
                    SidebarHeader(title: "Tools", count: Tool.allCases.count)
                }
            }
        }
        .overlay {
            if !search.isEmpty && filtered.isEmpty && filteredSecrets.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .searchable(text: $search, placement: .sidebar, prompt: "Search logins and secrets")
        .navigationSplitViewColumnWidth(min: 240, ideal: 270)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: filtered.map(\.id))
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: filteredSecrets.map(\.id))
        .safeAreaInset(edge: .bottom) {
            StatusStrip(logins: store.accounts, secrets: store.secrets, helpOpen: showingHelp) {
                Task.detached {
                    _ = Agent.lock()
                    await MainActor.run { store.reload() }
                }
                showToast("Locked")
            } onHelp: {
                withAnimation(.easeOut(duration: 0.2)) {
                    selection = nil
                    creating = false
                    creatingSecret = false
                    showingHelp = true
                }
            }
        }
        .toolbar {
            ToolbarItem {
                Button(action: startCreating) {
                    Label("New Login", systemImage: "person.badge.plus")
                }
                .keyboardShortcut("n")
                .help("New login (⌘N)")
            }
            ToolbarItem {
                Button(action: startCreatingSecret) {
                    Label("New Secret", systemImage: "key")
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .help("New secret: a token for a terminal program, behind Touch ID (⇧⌘N)")
            }
        }
    }

    static let security = "security"

    /// The menu bar's "Open Watch…" and a tapped alert ask for the Security screen. The window may be
    /// created after the request, so this also runs on appear.
    private func openSecurityIfAsked() {
        guard watch.openRequests > 0 else { return }
        watch.openRequests = 0
        creating = false
        creatingSecret = false
        showingHelp = false
        selection = Self.security
    }

    @ViewBuilder
    private var detail: some View {
        if showingHelp {
            HelpView()
                .id("help")
                .transition(.opacity)
        } else if selection == Self.security {
            SecurityView(toast: showToast)
                .id(Self.security)
                .transition(.opacity)
        } else if let tool = Tool(tag: selection) {
            ToolPage(tool: tool, toast: showToast)
                .id(tool.tag)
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
            EmptyStateView(isEmpty: store.accounts.isEmpty && store.secrets.isEmpty, art: emptyArt,
                           onNewLogin: startCreating, onNewSecret: startCreatingSecret)
        }
    }

    private func startCreating() {
        withAnimation(.easeOut(duration: 0.2)) {
            selection = nil
            showingHelp = false
            creatingSecret = false
            creating = true
        }
    }

    private func startCreatingSecret() {
        withAnimation(.easeOut(duration: 0.2)) {
            selection = nil
            showingHelp = false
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
