import SwiftUI

struct DevLoginApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        WindowGroup("Dev Login") {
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
        case .staging: .orange
        case .prod: .red
        case .other: .gray
        }
    }

    var label: String {
        switch self {
        case .dev: "Dev"
        case .staging: "Staging"
        case .prod: "Prod"
        case .other: "Other"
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
        .onAppear { store.reload() }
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

    @ViewBuilder
    private var detail: some View {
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
