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
    static let pageWidth: CGFloat = 680
    static let pagePadding: CGFloat = 32
    static let sectionSpacing: CGFloat = 26
    static let headerTile: CGFloat = 72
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
        if let selectedSecret { return selectedSecret.unlocked ? .green : nil }
        return selected?.meta.environment.tint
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
                Section("Watch") {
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
            StatusStrip(logins: store.accounts, secrets: store.secrets) {
                Task.detached {
                    _ = Agent.lock()
                    await MainActor.run { store.reload() }
                }
                showToast("Locked")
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
            EmptyStateView(isEmpty: store.accounts.isEmpty && store.secrets.isEmpty,
                           onNewLogin: startCreating, onNewSecret: startCreatingSecret)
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
