import AppKit
import SwiftUI

// MARK: - Watch space

/// The Watch log first, the checks as one strip of chips above it. Checks, Activity and the
/// allowlist open as pages of their own with a way back to the log.
struct WatchView: View {
    enum Page: String, CaseIterable { case log, checks, activity, allowlist }

    @ObservedObject var center = WatchCenter.shared
    @ObservedObject var claude: ClaudeReviewModel
    let toast: (String) -> Void
    @State private var page: Page
    @State private var focus: WatchDetector?
    @State private var filter: WatchLogFilter
    @State private var search: String
    @State private var expanded: UUID?

    @MainActor
    init(toast: @escaping (String) -> Void, page: Page = .log, focus: WatchDetector? = nil,
         filter: WatchLogFilter = .all, search: String = "", expanded: UUID? = nil, claude: ClaudeReviewModel? = nil) {
        self.toast = toast
        self.claude = claude ?? .shared
        _page = State(initialValue: page)
        _focus = State(initialValue: focus)
        _filter = State(initialValue: filter)
        _search = State(initialValue: search)
        _expanded = State(initialValue: expanded)
    }

    private var snapshot: Watcher.Snapshot { center.snapshot }

    var body: some View {
        ScrollViewReader { scroller in
            DetailPage(spacing: 16, width: Theme.widePageWidth) {
                switch page {
                case .log:
                    if snapshot.events.isEmpty { quiet } else { header }
                    if claude.target == .log, let state = claude.state {
                        ClaudeAnswerBox(state: state, onClose: claude.dismiss)
                            .transition(.arrive)
                    }
                    if let paused = center.snoozeText {
                        Banner(text: paused, systemImage: "bell.slash", color: .orange)
                    }
                    WatchChecksStrip(snapshot: snapshot, open: openPage)
                    if !snapshot.events.isEmpty {
                        WatchLog(events: snapshot.events, filter: $filter, search: $search, expanded: $expanded,
                                 unseen: snapshot.unseenAlerts, claude: claude, isAllowed: center.isAllowed, toast: toast)
                    }
                case .checks:
                    back
                    WatchingList(snapshot: snapshot, focus: focus)
                case .activity:
                    back
                    ActivityList(events: snapshot.events)
                case .allowlist:
                    back
                    AllowlistList(rules: snapshot.rules)
                }
            }
            .task(id: page) {
                guard page == .checks, let focus else { return }
                try? await Task.sleep(for: .milliseconds(80))
                withAnimation(Motion.change) { scroller.scrollTo(focus, anchor: .top) }
            }
        }
        .onAppear { center.acknowledge() }
        // New alerts while the user is looking at this screen need no red icon; in the background they do.
        .onChange(of: center.snapshot.unseenAlerts) { if NSApp.isActive { center.acknowledge() } }
        .animation(Motion.quick, value: page)
        .animation(Motion.change, value: claude.target)
    }

    private func openPage(_ page: Page, _ detector: WatchDetector?) {
        focus = detector
        self.page = page
    }

    private var back: some View {
        Button { page = .log } label: { Label("Watch log", systemImage: "chevron.left") }
            .buttonStyle(.borderless)
    }

    private var header: some View {
        let warnings = snapshot.unseenAlerts
        return HStack(alignment: .center, spacing: 16) {
            WatchShield(alerting: warnings > 0)
                .frame(width: 96, height: 96)
                .padding(.vertical, -8)
            VStack(alignment: .leading, spacing: 4) {
                Eyebrow(text: "Watch")
                Text(center.summary)
                    .font(Theme.titleFont)
                    .foregroundStyle(warnings > 0 ? AnyShapeStyle(Theme.warning) : AnyShapeStyle(.primary))
                Text(warnings == 0 ? "Keyling watches for password stealers and warns you." : "Read them before you type any password.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                AskClaudeButton(title: claude.busy && claude.target == .log ? "Asking…" : "Ask Claude", disabled: claude.busy) {
                    claude.ask(about: ClaudeReviewModel.logEvents(snapshot.events), target: .log)
                }
                snoozeMenu
            }
            .padding(.top, 4)
        }
        .padding(16)
        .fieldBanner(warnings > 0 ? .alert : .locked, shape: .shield, lens: .leading(64), lensHeight: 52, restingHue: Theme.ok)
    }

    /// No events at all: the shield at rest instead of an empty log.
    private var quiet: some View {
        HStack(spacing: 18) {
            WatchShield(alerting: false)
                .frame(width: 96, height: 96)
            VStack(alignment: .leading, spacing: 4) {
                Text("All quiet").font(Theme.titleFont)
                Text("Keyling watches for password stealers and warns you. It hasn't seen anything unusual.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            snoozeMenu
        }
        .padding(16)
        .fieldBanner(.locked, shape: .shield, lens: .leading(64), lensHeight: 52, restingHue: Theme.ok)
    }

    private var snoozeMenu: some View {
        NotificationBellButton(center: center)
    }
}

/// Watch's shield of field lines: breathing slowly in green while all is quiet, rippling rose
/// while a warning waits.
struct WatchShield: View {
    let alerting: Bool

    var body: some View {
        FieldArt(.shield, state: alerting ? .alert : .locked, breath: Theme.ok,
                 label: alerting ? "Watch has warnings" : "Watch is quiet")
    }
}

private let relative: RelativeDateTimeFormatter = {
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .short
    return f
}()

/// "3 min. ago".
func ago(_ date: Date) -> String { relative.localizedString(for: date, relativeTo: Date()) }

// MARK: Checks strip

/// The nine checks as chips: green on, grey off, red with an unseen alert. A chip opens its check.
struct WatchChecksStrip: View {
    let snapshot: Watcher.Snapshot
    let open: (WatchView.Page, WatchDetector?) -> Void

    private var onCount: Int { WatchDetector.allCases.filter(snapshot.settings.isOn).count }

    private var lastCheck: String {
        guard let last = snapshot.lastChecked.values.max() else { return "Starting…" }
        return "Last checked \(ago(last))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(onCount == WatchDetector.allCases.count ? "All \(onCount) checks on" : "\(onCount) of \(WatchDetector.allCases.count) checks on")
                    .fontWeight(.semibold)
                    .fixedSize()
                Text(lastCheck).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 8)
                link("Checks and switches") { open(.checks, nil) }
                link(snapshot.rules.isEmpty ? "Allowlist" : "Allowlist (\(snapshot.rules.count))") { open(.allowlist, nil) }
                link("Activity") { open(.activity, nil) }
            }
            FlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(WatchDetector.allCases) { d in
                    Button { open(.checks, d) } label: { chip(d) }
                        .buttonStyle(.plain)
                        .help(d.explanation)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.borderless)
            .font(.callout)
            .foregroundStyle(Theme.accent)
            .fixedSize()
    }

    private func chip(_ d: WatchDetector) -> some View {
        let on = snapshot.settings.isOn(d)
        let alerting = snapshot.events.contains { $0.detector == d && $0.severity == .alert && !$0.seen }
        let blind = on && d == .passwordPrompts && !snapshot.canInspectWindows
        let color: Color = !on ? Theme.faint : alerting ? Theme.warning : blind ? .orange : Theme.ok
        return HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(on ? d.title : "\(d.title) · off").lineLimit(1)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(alerting ? AnyShapeStyle(Theme.warning) : on ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(alerting ? Theme.tint(Theme.warning) : Theme.well, in: Capsule())
        .contentShape(Capsule())
    }
}

// MARK: Log

enum WatchLogFilter: String, CaseIterable { case all = "All", alerts = "Alerts", info = "Info" }

/// Every recorded event, by when it last happened, newest first.
struct WatchLog: View {
    let events: [WatchEvent]
    @Binding var filter: WatchLogFilter
    @Binding var search: String
    @Binding var expanded: UUID?
    let unseen: Int
    @ObservedObject var claude: ClaudeReviewModel
    let isAllowed: (WatchEvent) -> Bool
    let toast: (String) -> Void

    /// A repeat moves an event's last time but not its place in the file, so the list sorts by it.
    private var sorted: [WatchEvent] { events.sorted { ($0.lastDate ?? $0.date) > ($1.lastDate ?? $1.date) } }

    private var shown: [WatchEvent] {
        sorted.filter { Self.passes($0, filter) && Self.matches($0, search) }
    }

    static func passes(_ e: WatchEvent, _ filter: WatchLogFilter) -> Bool {
        switch filter {
        case .all: true
        case .alerts: e.severity == .alert
        case .info: e.severity == .info
        }
    }

    static func matches(_ e: WatchEvent, _ search: String) -> Bool {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        let fields = [e.title, e.detail, e.detector.title, e.process?.path ?? "", e.process?.chainText ?? "", e.file ?? ""]
        return fields.contains { $0.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            bar
            Rectangle().fill(Theme.stroke).frame(height: 0.5)
            let rows = Array(shown.prefix(200))
            if rows.isEmpty {
                Text("Nothing matches.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
            }
            // Lazy: up to 200 rows, and only the ones on screen are built.
            LazyVStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, event in
                    if index > 0 { Rectangle().fill(Theme.stroke).frame(height: 0.5) }
                    row(event)
                }
            }
        }
        .card()
        .animation(Motion.change, value: expanded)
    }

    private var bar: some View {
        HStack(spacing: 10) {
            PillPicker(options: WatchLogFilter.allCases, selection: $filter) { f in
                HStack(spacing: 4) {
                    Text(f.rawValue)
                    Text("\(events.filter { Self.passes($0, f) }.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search the log", text: $search)
                    .textFieldStyle(.plain)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .frame(minWidth: 120, maxWidth: .infinity)
            .background(Theme.field, in: .rect(cornerRadius: 8))
            if unseen > 0 {
                Button("Mark all seen") { WatchCenter.shared.markAllSeen() }
                    .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    /// Only the open row hears about Claude: rows hold plain values, so a busy Claude or a
    /// new answer redraws one row, not two hundred.
    private func row(_ event: WatchEvent) -> some View {
        let open = expanded == event.id
        return WatchLogRow(event: event, open: open, allowed: open && isAllowed(event),
                           answer: open && claude.target == .event(event.id) ? claude.state : nil,
                           askBusy: open && claude.busy, toast: toast,
                           onToggle: { toggle(event) },
                           ask: { claude.ask(about: [event], target: .event(event.id)) },
                           closeAnswer: { claude.dismiss() })
            .equatable()
    }

    private func toggle(_ event: WatchEvent) {
        expanded = expanded == event.id ? nil : event.id
        if expanded == event.id, !event.seen { WatchCenter.shared.watcher?.markSeen(event.id) }
    }
}

/// One event: a line that opens to the facts Watch recorded and the actions it allows.
struct WatchLogRow: View, Equatable {
    let event: WatchEvent
    let open: Bool
    /// "That was me" was clicked, or the allowlist already has its rule.
    let allowed: Bool
    let answer: ClaudeReviewModel.State?
    let askBusy: Bool
    let toast: (String) -> Void
    let onToggle: () -> Void
    let ask: () -> Void
    let closeAnswer: () -> Void
    @State private var confirmStop = false

    /// The closures act on this row's event alone, so the values decide whether it redraws.
    static func == (a: Self, b: Self) -> Bool {
        a.event == b.event && a.open == b.open && a.allowed == b.allowed && a.answer == b.answer && a.askBusy == b.askBusy
    }

    /// The program or file the event is about, for the column beside the title.
    private var subject: String? {
        if let p = event.process { return p.name }
        return event.file.map { URL(fileURLWithPath: $0).lastPathComponent }
    }

    /// The paused program if Keyling paused one, else the one the event is about.
    private var target: WatchProcess? { event.frozen ?? event.process }

    private var when: String {
        (event.count > 1 ? "\(event.count)× · " : "") + ago(event.lastDate ?? event.date)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) { line }
                .buttonStyle(.plain)
            if open { details.transition(.opacity) }
        }
        .background(open ? Theme.hover.opacity(0.5) : .clear)
    }

    /// On the open row's actions only, so closed rows carry no dialog.
    private func stopDialog(_ actions: some View) -> some View {
        actions.confirmationDialog("Stop \(target?.name ?? "it")?", isPresented: $confirmStop) {
            Button("Stop \(target?.name ?? "it")", role: .destructive) {
                guard let p = target else { return }
                WatchCenter.shared.watcher?.send(SIGKILL, to: p) { ok in
                    toast(ok ? "Stopped \(p.name)" : "\(p.name) is not running anymore")
                    if ok { WatchCenter.shared.watcher?.markSeen(event.id) }
                }
            }
        } message: {
            Text(verbatim: "Keyling ends this program right away (pid \(target?.pid ?? 0)). Unsaved work in it is lost.")
        }
    }

    private var line: some View {
        HStack(alignment: .center, spacing: 12) {
            Circle()
                .fill(event.isNew ? Theme.warning : Theme.faint)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title)
                    .fontWeight(event.seen ? .regular : .semibold)
                    .lineLimit(1)
                Text(event.detail)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(open ? nil : 1)
                    .fixedSize(horizontal: false, vertical: open)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let subject {
                Text(subject)
                    .font(.caption.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Theme.well, in: .rect(cornerRadius: 6))
                    .frame(maxWidth: 150, alignment: .trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(when)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(open ? 90 : 0))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 14) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 7) {
                fact("What Keyling does", event.response)
                fact("Check", event.checkTitle)
                fact("First seen", event.date.formatted(date: .abbreviated, time: .standard))
                if event.count > 1 {
                    fact("Seen", "\(event.count) times, last \(ago(event.lastDate ?? event.date))")
                }
                if let f = event.frozen { fact("Paused", "\(f.name) (pid \(f.pid))") }
                if let p = event.process {
                    fact("Program", "\(p.name) (pid \(p.pid))")
                    fact("Path", p.path, mono: true)
                    fact("Signed by", p.signer)
                    fact("Started by", p.chainText)
                    if p.arguments.count > 1 {
                        fact("Command", p.arguments.joined(separator: " "), mono: true, lines: 6)
                    }
                }
                if let file = event.file { fact("File", file, mono: true) }
            }
            .font(.callout)
            stopDialog(actions)
            if let answer {
                ClaudeAnswerBox(state: answer, onClose: closeAnswer)
            }
        }
        .padding(.leading, 36)
        .padding(.trailing, 16)
        .padding(.top, 2)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fact(_ label: String, _ value: String, mono: Bool = false, lines: Int = 3) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).frame(width: Theme.labelWidth + 16, alignment: .leading)
            Text(value)
                .font(mono ? .callout.monospaced() : .callout)
                .lineLimit(lines)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var actions: some View {
        let reveal = (event.file ?? event.process?.path).flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
        HStack(spacing: 8) {
                if event.suggestedRule != nil {
                    if allowed {
                        Label("Allowed", systemImage: "checkmark")
                            .foregroundStyle(Theme.ok)
                            .help("In the allowlist. Remove it there to be warned again.")
                    } else {
                        Button("That was me") {
                            WatchCenter.shared.allow(event)
                            toast("Allowed. Keyling won't warn about this again.")
                        }
                        .buttonStyle(.accent)
                        .help("Adds a precise exception to the allowlist")
                    }
                }
                // Only an alert's process, and only while it still runs: stopping an info event's
                // program, or one that already exited, is never the answer.
                if event.severity == .alert, target?.isRunning == true {
                    Button("Stop it…", role: .destructive) { confirmStop = true }
                }
                if let frozen = event.frozen {
                    Button("Resume \(frozen.name)") {
                        WatchCenter.shared.watcher?.send(SIGCONT, to: frozen) { ok in
                            toast(ok ? "Resumed \(frozen.name)" : "\(frozen.name) is not running anymore")
                        }
                    }
                }
                if let reveal {
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: reveal)]) }
                }
                Spacer(minLength: 0)
                AskClaudeButton(title: "Ask Claude about this", disabled: askBusy, action: ask)
        }
    }
}

extension WatchEvent {
    /// The check that found it, with the dev-tool place it watched: the autostart check's name
    /// alone doesn't say it covers workflows or MCP servers.
    var checkTitle: String {
        guard detector == .autostart || detector == .installs, let file, let kind = WatchDevHooks.watchedKind(of: file) else { return detector.title }
        return detector.title + " (\(WatchDevHooks.checkName(kind)))"
    }

    /// What Keyling does with an event like this. Not recorded per event: it follows from the rank
    /// and the check, as `Watcher.record` and `banner(for:snoozed:)` do.
    var response: String {
        let repeats = count > 1 ? " Repeats only add to the count." : ""
        if detector == .unlockUse {
            return "Logged it. Keyling no longer records these." + repeats
        }
        if let frozen {
            return "Paused \(frozen.name) and made a banner, even while banners are paused. It stays paused until you resume or stop it." + repeats
        }
        switch rank {
        case 3: return "Makes a banner, even while banners are paused. Keyling warns, it doesn't block." + repeats
        case 2: return "Makes a banner unless banners are paused. Keyling warns, it doesn't block." + repeats
        default: return "Logged it. Info never makes a banner." + repeats
        }
    }
}


// MARK: Activity

struct ActivityList: View {
    let events: [WatchEvent]
    @State private var entries: [ActivityEntry] = []
    @State private var source: ActivityEntry.Source?
    @State private var search = ""

    private var shown: [ActivityEntry] {
        entries.filter { (source == nil || $0.source == source) && $0.matches(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                PillPicker(options: [nil] + ActivityEntry.Source.allCases.map(Optional.some), selection: $source) {
                    Text($0?.label ?? "All")
                }
                Spacer()
                TextField("Search", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
            }
            FormSection("Activity", footer: "Every proxy request, secret use, fill and Watch note, newest first, tagged with the secret it used. Values are never logged.") {
                if shown.isEmpty {
                    FormRow("Nothing") { Text(entries.isEmpty ? "No activity yet." : "Nothing matches.").foregroundStyle(.secondary) }
                }
                ForEach(Array(shown.prefix(300).enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { RowDivider() }
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(entry.tag)
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(entry.warning ? .orange : .secondary)
                            .frame(width: 72, alignment: .leading)
                            .help(entry.tag)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                            Text(entry.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        .textSelection(.enabled)
                        Spacer()
                        Text(entry.date.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 7)
                }
            }
        }
        .task(id: events.count) {
            while !Task.isCancelled {
                let events = self.events
                let loaded = await Task.detached(priority: .utility) { ActivityLog.load(events: events) }.value
                if loaded != entries { entries = loaded }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}

// MARK: What Keyling watches

struct WatchingList: View {
    @EnvironmentObject private var store: Store
    let snapshot: Watcher.Snapshot
    /// The check a chip in the strip opened: scrolled to and marked.
    var focus: WatchDetector?

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            FormSection("Checks", footer: "Keyling only looks; it never blocks or pauses anything. Turning a check off shows in the menu bar.") {
                ForEach(Array(WatchDetector.allCases.enumerated()), id: \.element) { index, d in
                    if index > 0 { RowDivider() }
                    let on = snapshot.settings.isOn(d)
                    HStack(alignment: .top, spacing: 12) {
                        Circle().fill(on ? Color.green : Color.gray).frame(width: 8, height: 8).padding(.top, 6)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(d.title).fontWeight(.medium).foregroundStyle(on ? .primary : .secondary)
                            Text(d.explanation).font(.callout).foregroundStyle(.secondary)
                            Text(on ? (snapshot.lastChecked[d].map { "Last checked \(ago($0))" } ?? "Starting…") : "Off")
                                .font(.caption).foregroundStyle(.tertiary)
                        }
                        Spacer()
                        Toggle(d.title, isOn: Binding(get: { on }, set: { WatchCenter.shared.watcher?.setDetector(d, on: $0) }))
                            .toggleStyle(.switch).labelsHidden()
                    }
                    .padding(.horizontal, 14).padding(.vertical, 11)
                    .background(focus == d ? Theme.accent.opacity(0.1) : .clear)
                    .id(d)
                }
                if !snapshot.canInspectWindows {
                    RowNote(text: "Fake password windows need the Accessibility permission (System Settings › Privacy & Security › Accessibility).",
                            systemImage: "exclamationmark.triangle", color: .orange)
                }
            }
            FormSection("Safety switches", footer: "Checked at launch and every 10 minutes. Keyling warns when one is switched to the unsafe side.") {
                ForEach(Array(WatchSwitch.allCases.enumerated()), id: \.element) { index, s in
                    if index > 0 { RowDivider() }
                    let state = snapshot.switches[s] ?? .unknown
                    HStack(alignment: .top, spacing: 12) {
                        Circle().fill(state == .protected ? Color.green : state == .unprotected ? (s.alerts ? Color.red : Color.orange) : Color.gray)
                            .frame(width: 8, height: 8).padding(.top, 6)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(s.title).fontWeight(.medium)
                            Text(s.explanation).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(s.label(state)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 11)
                }
            }
            FormSection("Protected secrets", footer: "Each token is sealed behind Touch ID and only reaches its own program.") {
                if store.secrets.isEmpty {
                    FormRow("None") { Text("No secrets yet.").foregroundStyle(.secondary) }
                }
                ForEach(Array(store.secrets.enumerated()), id: \.element.id) { index, secret in
                    if index > 0 { RowDivider() }
                    HStack(spacing: 12) {
                        Image(systemName: secret.unlocked ? "lock.open.fill" : "lock.fill")
                            .foregroundStyle(secret.unlocked ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                            .frame(width: 18) // open and closed locks differ in width; the names stay in line
                        VStack(alignment: .leading, spacing: 2) {
                            Text(secret.id).fontWeight(.medium)
                            Text(secret.programName + " · " + Self.windowText(secret.policy))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(secret.unlocked ? "Open" : "Locked").foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                }
            }
            FormSection("What gh may do", footer: "The proxy decides per request. The full list is in SECURITY.md.") {
                PolicyLine(color: .green, title: "Allowed", text: "Reading anything the token can read. Issues, comments, labels, assignees, pull requests, reviews that comment or ask for changes, re-running Actions, new private repos.")
                RowDivider()
                PolicyLine(color: .orange, title: "Needs Touch ID", text: "Merging a pull request, approving one, starting a workflow, and creating or editing releases.")
                RowDivider()
                PolicyLine(color: .red, title: "Blocked", text: "Pushing code or branches, public repos and forks, repo settings and deletion, secrets, webhooks, deploy keys, runners, gists, collaborators and keys.")
                let extra = store.secrets.flatMap { s in (s.policy.extraAllow ?? []).map { "\(s.id): \($0)" } }
                if !extra.isEmpty {
                    RowDivider()
                    PolicyLine(color: .green, title: "Your extra rules", text: extra.joined(separator: "\n"))
                }
            }
        }
    }
}

extension WatchingList {
    /// How long one Touch ID lasts, by tier: B and C don't use the idle window.
    static func windowText(_ policy: SecretPolicy) -> String {
        if policy.isProxy, policy.tierValue == .b { return "one Touch ID per 8 h" }
        if policy.isProxy, policy.tierValue == .c { return "no Touch ID, pinned program only" }
        return policy.windowSeconds == 0 ? "asks every time" : "stays open \(WindowText.short(policy.windowSeconds / 60)) after Touch ID"
    }
}

private struct PolicyLine: View {
    let color: Color
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Circle().fill(color).frame(width: 8, height: 8).padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Text(text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer()
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
    }
}

// MARK: Allowlist

struct AllowlistList: View {
    let rules: [WatchRule]

    var body: some View {
        FormSection("Allowlist", footer: "Things you said were you. Keyling stays quiet about exactly these. Stored in \(WatchPaths.support.allowlist).") {
            if rules.isEmpty {
                FormRow("Empty") { Text("Nothing allowed yet.").foregroundStyle(.secondary) }
            }
            ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                if index > 0 { RowDivider() }
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rule.note.isEmpty ? rule.detector.title : rule.note).fontWeight(.medium)
                        Text("\(rule.detector.title) · \(rule.summary)").font(.caption).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
                    }
                    Spacer()
                    Button(role: .destructive) { WatchCenter.shared.watcher?.removeRule(rule.id) } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove: Keyling warns about this again")
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
        }
    }
}

// MARK: Notifications bell

/// The bell on the Watch page: notifications on or off, a mute per kind, and a pause.
struct NotificationBellButton: View {
    @ObservedObject var center: WatchCenter
    @State private var open = false

    private var settings: WatchSettings { center.snapshot.settings }

    private var label: (String, String) {
        if !settings.notifies { return ("Notifications off", "bell.slash") }
        if settings.isSnoozed() { return ("Muted", "moon.fill") }
        if center.permission == .denied { return ("Blocked by macOS", "bell.badge") }
        return ("Notifications", "bell.fill")
    }

    var body: some View {
        Button { open.toggle() } label: { Label(label.0, systemImage: label.1) }
            .buttonStyle(.soft)
            .fixedSize()
            .help("What Keyling shows as a notification")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                NotificationBell(settings: settings, permission: center.permission,
                                 setOn: { center.setNotifications(on: $0) },
                                 setMuted: { center.setMuted($0, $1) },
                                 snooze: { center.snooze($0) })
            }
            .onAppear { center.refreshPermission() }
    }
}

/// The bell's content, on its own so it can be drawn without a popover.
struct NotificationBell: View {
    let settings: WatchSettings
    let permission: WatchCenter.Permission
    let setOn: (Bool) -> Void
    let setMuted: (NotifyKind, Bool) -> Void
    let snooze: (WatchSnooze.Choice?) -> Void

    private var mutedUntil: String? { WatchSnooze.untilText(settings) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Notifications").font(.system(size: 14, weight: .semibold))
                    Text("A banner when Keyling sees something, so you don't have to watch the menu bar icon.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Toggle("Notifications", isOn: Binding(get: { settings.notifies }, set: setOn))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
            }
            if permission == .denied {
                VStack(alignment: .leading, spacing: 8) {
                    Label("macOS blocks Keyling's notifications, so you see none of these.", systemImage: "bell.slash")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open System Settings") { WatchCenter.openNotificationSettings() }
                        .buttonStyle(.soft)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.tint(Theme.warning), in: .rect(cornerRadius: 10))
            }
            VStack(alignment: .leading, spacing: 2) {
                Eyebrow(text: "Notify me about")
                    .padding(.bottom, 4)
                ForEach(NotifyKind.allCases) { kind in
                    HStack {
                        Text(kind.title).font(.system(size: 13))
                        Spacer()
                        Toggle(kind.title, isOn: Binding(get: { !settings.isMuted(kind) }, set: { setMuted(kind, !$0) }))
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .controlSize(.mini)
                    }
                    .padding(.vertical, 3)
                }
            }
            .disabled(!settings.notifies)
            .opacity(settings.notifies ? 1 : 0.45)
            Group {
                if let mutedUntil {
                    HStack {
                        Label("Muted until \(mutedUntil)", systemImage: "moon.fill")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.accent)
                        Spacer()
                        Button("Unmute") { snooze(nil) }.buttonStyle(.soft)
                    }
                } else {
                    HStack(spacing: 8) {
                        Button("Mute for 1 hour") { snooze(.hour) }.buttonStyle(.soft)
                        Button("Until tomorrow") { snooze(.tomorrow) }.buttonStyle(.soft)
                    }
                }
            }
            .disabled(!settings.notifies)
            Text("Fake password windows and keychain grabs always show. Banners never contain what Watch logged, only what kind of thing happened.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.faint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 320)
    }
}
