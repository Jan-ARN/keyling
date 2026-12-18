import SwiftUI

/// The first screen: the keyhole field with what is open right now, then a card each for the
/// secrets (Lock right there), Watch's latest findings, any add-on cards and logins.
struct HomeView: View {
    let logins: [Account]
    let secrets: [SecretOps.Info]
    var onLock: (String) -> Void = { _ in }
    let onLockAll: () -> Void
    let onGo: (Space) -> Void
    let onTool: (Tool) -> Void
    var onPick: (String) -> Void = { _ in }
    let onNewLogin: () -> Void
    let onNewSecret: () -> Void
    @ObservedObject var watch = WatchCenter.shared
    @State private var queue: [QueueEntry] = []
    @State private var queuePulse: FieldPulse?

    private var open: [SecretOps.Info] { SecretOrder.openSoonestFirst(secrets) }

    private var alerts: Int { watch.snapshot.unseenAlerts }

    var mood: LivingField.Mood {
        if alerts > 0 { return .alert }
        return open.isEmpty ? .locked : .unlocked
    }

    static let gap: CGFloat = 14

    var body: some View {
        ScrollView {
            VStack(spacing: Self.gap) {
                // Waiting actions come first; once none waits, their results move below the hero.
                if queue.contains(where: \.isWaiting) { QueueCard(entries: queue, onChange: show) }
                hero
                if !queue.isEmpty, !queue.contains(where: \.isWaiting) { QueueCard(entries: queue, onChange: show) }
                // The add-on mockup: their cards in a row under the hero, Logins last.
                if !AddOns.homeCards.isEmpty {
                    HStack(alignment: .top, spacing: Self.gap) {
                        ForEach(AddOns.homeCards.indices, id: \.self) { AddOns.homeCards[$0](onTool) }
                        loginsCard
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                // The Home mockup: Secrets on the left, Watch (and Logins without add-ons) on the right.
                HStack(alignment: .top, spacing: Self.gap) {
                    HomeSecretsCard(secrets: secrets, onLock: onLock, onPick: onPick, onAll: { onGo(.secrets) }, onNew: onNewSecret)
                    VStack(spacing: Self.gap) {
                        HomeWatchCard(snapshot: watch.snapshot) { onGo(.watch) }
                        if AddOns.homeCards.isEmpty { loginsCard }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 22)
            .frame(maxWidth: 1180)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .task {
            while !Task.isCancelled {
                show(QueueFile.load().entries)
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func show(_ latest: [QueueEntry]) {
        guard latest != queue else { return }
        queuePulse = Self.pulse(from: queue, to: latest, id: (queuePulse?.id ?? 0) + 1) ?? queuePulse
        queue = latest
    }

    private var loginsCard: some View {
        HomeLoginsCard(logins: logins, action: logins.isEmpty ? onNewLogin : { onGo(.logins) })
    }

    /// The mockup's queue beats: a green ring when an action went through, an accent one when a new one waits.
    static func pulse(from old: [QueueEntry], to new: [QueueEntry], id: Int) -> FieldPulse? {
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if new.contains(where: { $0.outcome?.kind == .done && before[$0.id]?.isWaiting == true }) {
            return FieldPulse(id: id, tone: .green, amp: 0.7)
        }
        if new.contains(where: { $0.isWaiting && before[$0.id] == nil }) {
            return FieldPulse(id: id, tone: .accent, amp: 0.6)
        }
        return nil
    }

    // MARK: Hero

    /// The mockup's hero: 206 points, the text at the bottom left, the window's field showing
    /// through with its keyhole lens on the right.
    static let heroHeight: CGFloat = 206

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear
            VStack(alignment: .leading, spacing: 0) {
                Eyebrow(text: "Right now")
                Text(headline)
                    .font(.system(size: 32, weight: .bold))
                    .tracking(-0.6)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .contentTransition(.opacity)
                    .padding(.top, 8)
                    .padding(.bottom, 6)
                sentence
                    .font(.system(size: 15).monospacedDigit())
                    .foregroundStyle(Color(red: 0.72, green: 0.75, blue: 0.78))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                actions.padding(.top, 14)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 26)
        }
        .frame(height: Self.heroHeight)
        .frame(maxWidth: .infinity)
        // The lens: 99 points tall, 258 in from the hero's right edge, as in the mockup's 1080-point window.
        .overlay(alignment: .topTrailing) {
            Color.clear.frame(width: 99, height: 99).fieldLens(mood, pulse: queuePulse).padding(.top, 56.5).padding(.trailing, 208.5)
        }
        .heroPanel()
        .animation(Motion.fade, value: headline)
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 8) {
            if alerts > 0 {
                Button { onGo(.watch) } label: { Label("Open Watch", systemImage: "exclamationmark.shield") }
                    .buttonStyle(.soft(Theme.warning))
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
        guard let first = open.first else { return Text("Each caller's first use of a secret asks for Touch ID.") }
        guard let remaining = UnlockCountdown.remaining(until: first.unlockedUntil) else {
            return Text(open.count == 1 ? "Open until you lock it." : "Open until you lock them.")
        }
        let left = Text(timerInterval: remaining, countsDown: true)
        guard open.count == 1 else { return Text("\(first.id) locks first, in \(left).") }
        return Text("\(Self.callers(first).map { "\($0) · ends" } ?? "Ends") in \(left) at the latest.")
    }

    /// Who holds it: the one caller's name, how many, or nil when no grant is known.
    static func callers(_ secret: SecretOps.Info) -> String? {
        switch secret.grants.count {
        case 0: nil
        case 1: secret.grants[0].label
        case let n: "\(n) callers"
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

// MARK: - Cards

/// The small caps title of a Home card, with an optional link on the right.
private struct CardHeader: View {
    let title: String
    var link: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Eyebrow(text: title)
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

/// A whole card as one button: a small stat card that opens its page. Add-on cards use it too.
struct StatCard<Content: View>: View {
    let title: String
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Eyebrow(text: title)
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
        .onHover { h in withAnimation(Motion.quick) { hovering = h } }
    }
}

/// Every secret with its state and its own Lock.
struct HomeSecretsCard: View {
    let secrets: [SecretOps.Info]
    let onLock: (String) -> Void
    let onPick: (String) -> Void
    let onAll: () -> Void
    let onNew: () -> Void

    static let shown = 4

    /// Open first (soonest to close), then the locked ones, gh first.
    private var ordered: [SecretOps.Info] {
        SecretOrder.openSoonestFirst(secrets) + SecretOrder.order(secrets.filter { !$0.unlocked })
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
        HoverRow(action: { onPick(secret.tag) }) {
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
        return Text(HomeView.callers(secret).map { "Open for \($0)" } ?? "Open")
    }

    @ViewBuilder
    private func button(_ secret: SecretOps.Info) -> some View {
        if secret.unlocked {
            Button { onLock(secret.id) } label: { Label("Lock", systemImage: "lock.fill") }
                .buttonStyle(.soft)
                .help("Lock \(secret.id) now for every caller")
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
        let unseen = events.filter(\.isNew).count
        if unseen > 0 { return ("\(unseen) to look at", "Read them before you type a password.", true) }
        if events.contains(where: { $0.severity == .alert }) { return ("All quiet", "Nothing new since you last looked.", false) }
        return ("All quiet", "Keyling warns, it doesn't block.", false)
    }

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
                                .fill(event.isNew ? Theme.warning : Theme.faint)
                                .frame(width: 7, height: 7)
                                .frame(width: 28)
                            Text(event.title)
                                .font(.system(size: 12.5, weight: event.isNew ? .semibold : .regular))
                                .foregroundStyle(event.isNew ? Theme.text : Theme.muted)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 6)
                            Text(ago(event.lastDate ?? event.date))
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
