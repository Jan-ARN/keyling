import SwiftUI

/// The models Home reads besides the store. Render tests swap in fixtures.
@MainActor
struct HomeModels {
    var ios: IOSReleaseModel
    var android: AndroidReleaseModel
    var bump: VersionBumpModel
    var disk: DiskSpaceModel

    #if DEBUG
    static var override: HomeModels?
    #endif

    static var current: HomeModels {
        #if DEBUG
        if let override { return override }
        #endif
        return HomeModels(ios: .shared, android: .shared, bump: .shared, disk: .shared)
    }
}

/// The first screen: the keyhole field with what is open right now, then a card each for the
/// secrets (Unlock and Lock right there), Watch's latest findings, my-app's version and last
/// releases, disk space and logins.
struct HomeView: View {
    let logins: [Account]
    let secrets: [SecretOps.Info]
    var unlocking: String?
    var onUnlock: (String) -> Void = { _ in }
    var onLock: (String) -> Void = { _ in }
    let onLockAll: () -> Void
    let onGo: (Space) -> Void
    let onTool: (Tool) -> Void
    var onPick: (String) -> Void = { _ in }
    let onNewLogin: () -> Void
    let onNewSecret: () -> Void
    @ObservedObject var watch = WatchCenter.shared
    var models = HomeModels.current

    private var open: [SecretOps.Info] {
        secrets.filter(\.unlocked).sorted { ($0.unlockedUntil ?? .distantFuture, $0.id) < ($1.unlockedUntil ?? .distantFuture, $1.id) }
    }

    private var alerts: Int { watch.snapshot.unseenAlerts }

    var art: KeyholeArt.State {
        if unlocking != nil { return .scanning }
        if alerts > 0 { return .alert }
        return open.isEmpty ? .locked : .unlocked
    }

    static let gap: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: Self.gap) {
                    hero(height: Self.heroHeight(geo.size.height), width: min(geo.size.width, 1180) - 40)
                    HStack(alignment: .top, spacing: Self.gap) {
                        HomeSecretsCard(secrets: secrets, unlocking: unlocking, onUnlock: onUnlock, onLock: onLock,
                                        onPick: onPick, onAll: { onGo(.secrets) }, onNew: onNewSecret)
                        HomeWatchCard(snapshot: watch.snapshot) { onGo(.watch) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    HStack(alignment: .top, spacing: Self.gap) {
                        HomeMobileCard(ios: models.ios, android: models.android, bump: models.bump, disk: models.disk, onTool: onTool)
                        HomeDiskCard(disk: models.disk) { onTool(.diskSpace) }
                        HomeLoginsCard(logins: logins, action: logins.isEmpty ? onNewLogin : { onGo(.logins) })
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(20)
                .frame(maxWidth: 1180)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollEdgeEffectStyle(.soft, for: .bottom)
        }
    }

    // MARK: Hero

    /// Big enough to be the page's picture, small enough that the cards still peek in below.
    static func heroHeight(_ available: CGFloat) -> CGFloat {
        min(max(available * 0.62, 300), 520)
    }

    /// How far right the art moves so the text at the bottom left does not sit on it. The field's
    /// outer eighth is faded out, so text may overlap that.
    static func artShift(width: CGFloat, art: CGFloat) -> CGFloat {
        let left = (width - art) / 2 + art * 0.12
        return min(max(0, textWidth - left), max(0, (width - art) / 2 - 12))
    }

    private static let textWidth: CGFloat = 370

    private func hero(height: CGFloat, width: CGFloat) -> some View {
        let color = alerts > 0 ? Theme.warning : Theme.accentFill
        let side = min(480, height - 24)
        let shift = Self.artShift(width: width, art: side)
        return ZStack(alignment: .bottomLeading) {
            KeyholeArt(state: art)
                .frame(width: side, height: side)
                .offset(x: shift)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, 12)
            VStack(alignment: .leading, spacing: 6) {
                Text("RIGHT NOW")
                    .font(Theme.sectionFont)
                    .tracking(1.1)
                    .foregroundStyle(Theme.muted)
                Text(headline)
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .contentTransition(.opacity)
                sentence
                    .font(.system(size: 14).monospacedDigit())
                    .foregroundStyle(Theme.muted)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                actions.padding(.top, 10)
            }
            .frame(maxWidth: Self.textWidth - 26, alignment: .leading)
            .padding(.horizontal, 26)
            .padding(.bottom, 24)
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .background {
            RadialGradient(colors: [color.opacity(0.09), .clear], center: UnitPoint(x: 0.5 + shift / max(width, 1), y: 0.42),
                           startRadius: 0, endRadius: height * 0.75)
        }
        .card()
        .animation(.easeInOut(duration: 0.3), value: headline)
    }

    @ViewBuilder
    private var actions: some View {
        let gh = UnlockMenu.order(secrets.filter { !$0.unlocked }).first
        HStack(spacing: 8) {
            if alerts > 0 {
                Button { onGo(.watch) } label: { Label("Open Watch", systemImage: "exclamationmark.shield") }
                    .buttonStyle(.soft(Theme.warning))
            }
            if unlocking == nil, open.isEmpty, let gh {
                Button { onUnlock(gh.id) } label: { Label("Unlock \(gh.id)", systemImage: "touchid") }
                    .buttonStyle(.accent)
                    .help("Unlock \(gh.id) with Touch ID")
            }
            if !open.isEmpty {
                Button(action: onLockAll) { Label("Lock all", systemImage: "lock.fill") }
                    .buttonStyle(.soft)
                    .help("Lock every secret now (keyling lock)")
            }
        }
        .fixedSize()
    }

    private var headline: String {
        if unlocking != nil { return "Touch ID…" }
        if alerts > 0 { return "Watch saw something" }
        switch open.count {
        case 0: return "Everything is locked"
        case 1: return "\(open[0].id) is open"
        default: return "\(open.count) secrets are open"
        }
    }

    private var sentence: Text {
        if let unlocking { return Text("Confirm with your finger to open \(unlocking).") }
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

// MARK: - Cards

/// The small caps title of a Home card, with an optional link on the right.
private struct CardHeader: View {
    let title: String
    var link: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title.uppercased())
                .font(Theme.sectionFont)
                .tracking(1.1)
                .foregroundStyle(Theme.muted)
            Spacer(minLength: 8)
            if let link, let action {
                Button(action: action) {
                    HStack(spacing: 3) {
                        Text(link)
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// A row inside a card that highlights under the pointer.
private struct HoverRow<Content: View>: View {
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            content
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(hovering ? Theme.hover : .clear, in: .rect(cornerRadius: 9))
                .contentShape(.rect(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// A whole card as one button: a small stat card that opens its page.
private struct StatCard<Content: View>: View {
    let title: String
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(title.uppercased())
                        .font(Theme.sectionFont)
                        .tracking(1.1)
                        .foregroundStyle(Theme.muted)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(hovering ? Theme.muted : Theme.faint)
                }
                content
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(hovering ? Theme.hover : .clear)
            .card()
            .contentShape(.rect(cornerRadius: Theme.cardRadius))
        }
        .buttonStyle(.plain)
        .offset(y: hovering ? -1 : 0)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
    }
}

/// Every secret with its state and its own Unlock or Lock.
struct HomeSecretsCard: View {
    let secrets: [SecretOps.Info]
    let unlocking: String?
    let onUnlock: (String) -> Void
    let onLock: (String) -> Void
    let onPick: (String) -> Void
    let onAll: () -> Void
    let onNew: () -> Void

    static let shown = 4

    /// Open first (soonest to close), then the locked ones, gh first.
    private var ordered: [SecretOps.Info] {
        let open = secrets.filter(\.unlocked).sorted { ($0.unlockedUntil ?? .distantFuture, $0.id) < ($1.unlockedUntil ?? .distantFuture, $1.id) }
        return open + UnlockMenu.order(secrets.filter { !$0.unlocked })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CardHeader(title: "Secrets", link: secrets.isEmpty ? nil : "All \(secrets.count)", action: onAll)
                .padding(.horizontal, 8)
            if secrets.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Tokens for terminal tools like gh, released to one pinned program after Touch ID.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("New secret", action: onNew).buttonStyle(.soft(Theme.accent))
                }
                .padding(.horizontal, 8)
            }
            VStack(spacing: 2) {
                ForEach(ordered.prefix(Self.shown)) { secret in
                    row(secret)
                }
            }
            if ordered.count > Self.shown {
                Button("and \(ordered.count - Self.shown) more", action: onAll)
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 8)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }

    private func row(_ secret: SecretOps.Info) -> some View {
        HoverRow(action: { onPick("secret:\(secret.id)") }) {
            HStack(spacing: 10) {
                ItemTile(icon: secret.icon, name: secret.id, size: 28, unlocked: secret.unlocked, ring: Theme.surface, placeholder: "key.fill")
                VStack(alignment: .leading, spacing: 1) {
                    Text(secret.id).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    status(secret)
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(secret.unlocked ? Theme.accent : Theme.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                button(secret)
            }
        }
    }

    private func status(_ secret: SecretOps.Info) -> Text {
        guard secret.unlocked else { return Text(secret.policy.isProxy && secret.policy.tierValue == .c ? "Locked · no Touch ID needed" : "Locked") }
        let now = Date.now
        guard let until = secret.unlockedUntil, until > now else { return Text("Open until you lock it") }
        return Text("Open · locks in \(Text(timerInterval: now...until, countsDown: true))")
    }

    @ViewBuilder
    private func button(_ secret: SecretOps.Info) -> some View {
        if unlocking == secret.id {
            HStack(spacing: 5) {
                Image(systemName: "touchid")
                Text("Touch ID…")
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.accent)
            .phaseAnimator([1.0, 0.5]) { content, o in content.opacity(o) } animation: { _ in .easeInOut(duration: 0.9) }
        } else if secret.unlocked {
            Button { onLock(secret.id) } label: { Label("Lock", systemImage: "lock.fill") }
                .buttonStyle(.soft)
                .help("Lock \(secret.id) now")
        } else {
            Button { onUnlock(secret.id) } label: { Label("Unlock", systemImage: "touchid") }
                .buttonStyle(.soft)
                .disabled(unlocking != nil)
                .help("Unlock \(secret.id) with Touch ID")
        }
    }
}

/// Watch at a glance: all quiet or how many warnings, and the latest few findings.
struct HomeWatchCard: View {
    let snapshot: Watcher.Snapshot
    let open: () -> Void

    static let shown = 5

    private var latest: [WatchEvent] {
        Array(snapshot.events.sorted { ($0.lastDate ?? $0.date) > ($1.lastDate ?? $1.date) }.prefix(Self.shown))
    }

    /// Headline, line under it and dots all come from the same events, so they cannot disagree.
    static func headline(_ events: [WatchEvent]) -> (title: String, line: String, alerting: Bool) {
        let unseen = events.filter(isNew).count
        if unseen > 0 { return ("\(unseen) to look at", "Read them before you type a password.", true) }
        if events.contains(where: { $0.severity == .alert }) { return ("All quiet", "Nothing new since you last looked.", false) }
        return ("All quiet", "Keyling warns, it doesn't block.", false)
    }

    static func isNew(_ event: WatchEvent) -> Bool { event.severity == .alert && !event.seen }

    var body: some View {
        let (title, line, alerting) = Self.headline(snapshot.events)
        VStack(alignment: .leading, spacing: 8) {
            CardHeader(title: "Watch", link: "Open", action: open)
                .padding(.horizontal, 8)
            HStack(spacing: 10) {
                Image(systemName: alerting ? "exclamationmark.shield.fill" : "checkmark.shield.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(alerting ? Theme.warning : Theme.ok)
                    .frame(width: 28, height: 28)
                    .background(Theme.tint(alerting ? Theme.warning : Theme.ok), in: .rect(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(alerting ? Theme.warning : Theme.text)
                    Text(line)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 2)
            if latest.isEmpty {
                Text("Nothing seen yet.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 8)
            }
            VStack(spacing: 2) {
                ForEach(latest) { event in
                    HoverRow(action: open) {
                        HStack(spacing: 10) {
                            Circle()
                                .fill(Self.isNew(event) ? Theme.warning : Theme.faint)
                                .frame(width: 7, height: 7)
                                .frame(width: 28)
                            Text(event.title)
                                .font(.system(size: 12.5, weight: Self.isNew(event) ? .semibold : .regular))
                                .foregroundStyle(Self.isNew(event) ? Theme.text : Theme.muted)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 6)
                            Text(Self.ago(event.lastDate ?? event.date))
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(Theme.muted)
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    static func ago(_ date: Date) -> String { relative.localizedString(for: date, relativeTo: Date()) }
}

/// my-app: the version in the checkout and how the last iOS and Android releases went.
struct HomeMobileCard: View {
    @ObservedObject var ios: IOSReleaseModel
    @ObservedObject var android: AndroidReleaseModel
    @ObservedObject var bump: VersionBumpModel
    let disk: DiskSpaceModel
    let onTool: (Tool) -> Void

    var body: some View {
        StatCard(title: "my-app", action: { onTool(.versionBump) }) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(bump.versions?.name ?? "Version")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.text)
                    if let build = bump.versions?.iosBuild {
                        Text("build \(build)").font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                }
                release(.iosRelease, "iOS", passed: ios.history.first.map(\.passed), running: ios.isRunning)
                release(.androidRelease, "Android", passed: android.history.first.map(\.passed), running: android.isRunning)
            }
        }
        .onAppear { if bump.versions == nil && bump.problems.isEmpty { bump.reload() } }
    }

    private func release(_ tool: Tool, _ label: String, passed: Bool?, running: Bool) -> some View {
        let status = tool.status(android: android, ios: ios, bump: bump, disk: disk)
        let color = running ? Theme.accent : passed.map { $0 ? Theme.ok : Theme.warning } ?? Theme.faint
        return HStack(spacing: 8) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text).fixedSize()
            Text(status.text).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.tail)
        }
        .help("\(label): \(status.text)")
    }
}

/// Free space on the home volume: read from the volume, no scan. What a scan found to remove, once
/// one has run.
struct HomeDiskCard: View {
    @ObservedObject var disk: DiskSpaceModel
    let action: () -> Void
    @State private var measured: Measured?

    struct Measured: Equatable {
        var free: Int64
        var total: Int64
    }

    private var free: Measured? { disk.free.map { Measured(free: $0.free, total: $0.total) } ?? measured }

    var body: some View {
        StatCard(title: "Disk", action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Text(free.map { DeleteGuard.size($0.free) + " free" } ?? "Disk space")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let free, free.total > 0 {
                    let used = 1 - Double(free.free) / Double(free.total)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.well)
                            Capsule()
                                .fill(used > 0.9 ? Theme.warning : Theme.accentFill.opacity(0.7))
                                .frame(width: max(geo.size.width * used, 6))
                        }
                    }
                    .frame(height: 6)
                }
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task {
            guard disk.free == nil else { return }
            let home = Home.path
            measured = await Task.detached(priority: .utility) {
                DiskSpace.freeSpace(home: home).map { Measured(free: $0.free, total: $0.total) }
            }.value
        }
    }

    private var detail: String {
        if disk.snapshot.safeBytes > 0 { return "\(DeleteGuard.size(disk.snapshot.safeBytes)) can go safely" }
        guard let free else { return "What takes space, what can go" }
        return "of \(DeleteGuard.size(free.total)) · scan to see what can go"
    }
}

/// The logins: how many, Dev or Prod, and whether agents may fill them.
struct HomeLoginsCard: View {
    let logins: [Account]
    let action: () -> Void

    var body: some View {
        StatCard(title: "Logins", action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text(logins.isEmpty ? "None yet" : "\(logins.count)")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.text)
                    HStack(spacing: -6) {
                        ForEach(logins.prefix(4)) { account in
                            ItemTile(icon: account.meta.icon, name: account.name, size: 24, ring: Theme.surface)
                                .background(Theme.surface, in: .rect(cornerRadius: 24 * 0.29 + 2).inset(by: -2))
                        }
                    }
                }
                Text(HomeView.loginText(logins))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
