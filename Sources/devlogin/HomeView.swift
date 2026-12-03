import SwiftUI

/// The first screen: what is open right now beside the keyhole art, and a tile for each place.
struct HomeView: View {
    let logins: [Account]
    let secrets: [SecretOps.Info]
    let onLockAll: () -> Void
    let onGo: (Space) -> Void
    let onTool: (Tool) -> Void
    let onNewLogin: () -> Void
    let onNewSecret: () -> Void
    @ObservedObject var watch = WatchCenter.shared

    private var open: [SecretOps.Info] {
        secrets.filter(\.unlocked).sorted { ($0.unlockedUntil ?? .distantFuture, $0.id) < ($1.unlockedUntil ?? .distantFuture, $1.id) }
    }

    private var alerts: Int { watch.snapshot.unseenAlerts }

    var art: KeyholeArt.State {
        if alerts > 0 { return .alert }
        return open.isEmpty ? .locked : .unlocked
    }

    static let columnWidth: CGFloat = 320

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                HStack(alignment: .top, spacing: 16) {
                    hero
                        .frame(maxWidth: .infinity)
                        .frame(height: max(geo.size.height - 40, 440))
                    column.frame(width: Self.columnWidth)
                }
                .padding(20)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    // MARK: Hero

    private var hero: some View {
        VStack(alignment: .leading, spacing: 0) {
            KeyholeArt(state: art)
                .frame(maxWidth: 480, maxHeight: .infinity)
                .frame(maxWidth: .infinity)
                .padding(.top, 20)
                .padding(.horizontal, 24)
            VStack(alignment: .leading, spacing: 6) {
                Text("RIGHT NOW")
                    .font(Theme.sectionFont)
                    .foregroundStyle(Theme.muted)
                Text(headline)
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                sentence
                    .font(.system(size: 14).monospacedDigit())
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if !open.isEmpty || alerts > 0 {
                    HStack(spacing: 8) {
                        if !open.isEmpty {
                            Button(action: onLockAll) { Label("Lock all", systemImage: "lock.fill") }
                                .buttonStyle(.accent)
                                .help("Lock every secret now (keyling lock)")
                        }
                        if alerts > 0 {
                            Button("Open Watch") { onGo(.watch) }
                                .buttonStyle(.bordered)
                        }
                    }
                    .padding(.top, 10)
                }
            }
            .padding(.horizontal, 26)
            .padding(.bottom, 24)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background {
            ZStack {
                Theme.surface
                RadialGradient(colors: [(alerts > 0 ? Theme.warning : Theme.accentFill).opacity(0.09), .clear],
                               center: UnitPoint(x: 0.5, y: 0.4), startRadius: 0, endRadius: 320)
            }
            .clipShape(.rect(cornerRadius: Theme.cardRadius))
        }
        .overlay { RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.stroke) }
        .animation(.easeInOut(duration: 0.3), value: headline)
    }

    private var headline: String {
        if alerts > 0 { return "Watch saw something" }
        switch open.count {
        case 0: return "Everything is locked"
        case 1: return "\(open[0].id) is open"
        default: return "\(open.count) secrets are open"
        }
    }

    private var sentence: Text {
        if alerts > 0 {
            return Text("\(Plural.count(alerts, "unseen warning")). Nothing was blocked; have a look.")
        }
        guard let first = open.first else { return Text("The next use of a secret asks for Touch ID.") }
        // One clock read for both: a second read could land past `until` and trap the range.
        let now = Date.now
        guard let until = first.unlockedUntil, until > now else {
            return Text(open.count == 1 ? "Open until you lock it." : "Open until you lock them.")
        }
        let left = Text(timerInterval: now...until, countsDown: true)
        return open.count == 1 ? Text("Locks in \(left) if unused.") : Text("\(first.id) locks first, in \(left).")
    }

    // MARK: Tiles

    private var column: some View {
        VStack(spacing: 10) {
            HomeTile(title: watch.summary, text: watchText, action: { onGo(.watch) }) {
                IconTile(symbol: alerts > 0 ? "exclamationmark.shield.fill" : "checkmark.shield.fill",
                         color: alerts > 0 ? Theme.warning : Theme.dev)
            }
            HomeTile(title: logins.isEmpty ? "No logins yet" : Plural.count(logins.count, "login"),
                     text: Self.loginText(logins), action: logins.isEmpty ? onNewLogin : { onGo(.logins) }) {
                avatars
            }
            HomeTile(title: secrets.isEmpty ? "No secrets yet" : Plural.count(secrets.count, "secret"),
                     text: secretText, action: secrets.isEmpty ? onNewSecret : { onGo(.secrets) }) {
                let shown = open.first ?? secrets.first
                ItemTile(icon: shown?.icon, name: shown?.id ?? "", size: 36, unlocked: !open.isEmpty, placeholder: "key.fill")
            }
            VStack(spacing: 0) {
                ForEach(Tool.allCases) { tool in
                    ToolLink(tool: tool) { onTool(tool) }
                }
            }
            .padding(6)
            .background(Theme.surface, in: .rect(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.stroke) }
        }
    }

    private var watchText: String {
        let off = watch.snapshot.settings.off.isEmpty ? "" : " Some checks are off."
        return (alerts > 0 ? "Nothing was blocked, have a look." : "Keyling warns, it doesn't block.") + off
    }

    private var secretText: String {
        if secrets.isEmpty { return "Tokens for terminal tools, behind Touch ID" }
        return open.isEmpty ? "All locked, sealed by Touch ID" : "\(open.count) unlocked right now"
    }

    @ViewBuilder
    private var avatars: some View {
        if logins.isEmpty {
            IconTile(symbol: "person.crop.circle.badge.plus", color: Theme.accent)
        } else {
            HStack(spacing: -8) {
                ForEach(logins.prefix(3)) { account in
                    ItemTile(icon: account.meta.icon, name: account.name, size: 36)
                        .background(Theme.surface, in: .rect(cornerRadius: 36 * 0.29 + 2).inset(by: -2))
                }
            }
        }
    }

    /// "1 Dev, 1 Prod · agents may fill 1". With no logins, what they are for.
    static func loginText(_ logins: [Account]) -> String {
        guard !logins.isEmpty else { return "Test accounts agents fill without seeing the password" }
        let prod = logins.filter { $0.meta.environment == .prod }.count
        let envs = [(logins.count - prod, "Dev"), (prod, "Prod")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        return envs.joined(separator: ", ") + " · " + agentText(logins: logins.count, forAgents: logins.filter(\.meta.agentAllowed).count)
    }

    static func agentText(logins: Int, forAgents: Int) -> String {
        if forAgents == 0 { return "none for agents" }
        if forAgents == logins { return logins == 1 ? "agents may fill it" : "agents may fill all" }
        return "agents may fill \(forAgents)"
    }
}

/// A coloured symbol on a rounded tile, the size of the home tiles' avatars.
private struct IconTile: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 36, height: 36)
            .background(color.opacity(0.14), in: .rect(cornerRadius: 10))
    }
}

private struct HomeTile<Icon: View>: View {
    let title: String
    let text: String
    let action: () -> Void
    @ViewBuilder let icon: Icon
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                icon
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(text)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.faint)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: .rect(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(hovering ? Theme.strokeStrong : Theme.stroke)
            }
            .contentShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .offset(y: hovering ? -1 : 0)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
    }
}

/// A tool on the home screen: the sidebar row it had, as a link.
private struct ToolLink: View {
    let tool: Tool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ToolRow(tool: tool)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(hovering ? Theme.hover : .clear, in: .rect(cornerRadius: 9))
                .contentShape(.rect(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
