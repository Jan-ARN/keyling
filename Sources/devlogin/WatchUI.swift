import AppKit
import SwiftUI

// MARK: - Sidebar row

struct SecurityRow: View {
    @ObservedObject var center = WatchCenter.shared

    var body: some View {
        let warnings = center.snapshot.unseenAlerts
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill((warnings > 0 ? Color.red : Theme.accent).opacity(0.18))
                Image(systemName: warnings > 0 ? "exclamationmark.shield.fill" : "checkmark.shield.fill")
                    .foregroundStyle(warnings > 0 ? Color.red : Theme.accent)
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text("Watch").fontWeight(.medium)
                Text(center.summary + (center.snapshot.settings.off.isEmpty ? "" : " · some checks off"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if warnings > 0 {
                Text("\(warnings)")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.red, in: Capsule())
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Security screen

struct SecurityView: View {
    enum Tab: String, CaseIterable { case alerts = "Alerts", activity = "Activity", watching = "What Keyling watches", allowlist = "Allowlist" }

    @ObservedObject var center = WatchCenter.shared
    let toast: (String) -> Void
    @State private var tab: Tab
    @State private var selected: UUID?

    init(toast: @escaping (String) -> Void, tab: Tab = .alerts, selected: UUID? = nil) {
        self.toast = toast
        _tab = State(initialValue: tab)
        _selected = State(initialValue: selected)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                PillPicker(options: Tab.allCases, selection: $tab) { Text($0.rawValue) }
                switch tab {
                case .alerts:
                    if let id = selected, let event = center.snapshot.events.first(where: { $0.id == id }) {
                        WatchEventDetail(event: event, toast: toast) { selected = nil }
                    } else {
                        AlertsList(events: center.snapshot.events) { selected = $0.id; center.watcher?.markSeen($0.id) }
                    }
                case .activity: ActivityList(events: center.snapshot.events)
                case .watching: WatchingList(snapshot: center.snapshot)
                case .allowlist: AllowlistList(rules: center.snapshot.rules)
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 24)
            .padding(.bottom, 40)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .onAppear { center.acknowledge() }
        // New alerts while Jan is looking at this screen need no red icon; in the background they do.
        .onChange(of: center.snapshot.unseenAlerts) { if NSApp.isActive { center.acknowledge() } }
        .animation(.easeInOut(duration: 0.2), value: tab)
    }

    private var header: some View {
        let warnings = center.snapshot.unseenAlerts
        return HStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill((warnings > 0 ? Color.red : Theme.accent).opacity(0.16))
                Image(systemName: warnings > 0 ? "exclamationmark.shield.fill" : "checkmark.shield.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(warnings > 0 ? Color.red : Theme.accent)
            }
            .frame(width: 72, height: 72)
            VStack(alignment: .leading, spacing: 3) {
                Text("Watch").font(Theme.titleFont)
                Text(warnings == 0 ? "All quiet. Keyling watches for password stealers and warns you."
                                   : "\(center.summary). Read them before you type any password.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if warnings > 0 {
                Button("Mark all seen") { center.markAllSeen() }
            }
            Menu(center.snoozeText == nil ? "Pause banners" : "Banners paused") {
                Button("For 1 hour") { center.snooze(.hour) }
                Button("Until tomorrow") { center.snooze(.tomorrow) }
                if center.snoozeText != nil { Button("Show banners again") { center.snooze(nil) } }
            }
            .fixedSize()
            .help(center.snoozeText ?? "Events are still recorded. Fake password windows and keychain grabs always show.")
        }
    }
}

struct SeverityDot: View {
    let severity: WatchSeverity
    var seen = true

    var body: some View {
        Circle()
            .fill(severity == .alert ? Color.red : Color.gray)
            .opacity(severity == .alert && seen ? 0.5 : 1)
            .frame(width: 8, height: 8)
    }
}

private let relative: RelativeDateTimeFormatter = {
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .short
    return f
}()

private func ago(_ date: Date) -> String { relative.localizedString(for: date, relativeTo: Date()) }

// MARK: Alerts

struct AlertsList: View {
    let events: [WatchEvent]
    let open: (WatchEvent) -> Void

    var body: some View {
        FormSection("Alerts", footer: "Keyling warns, it doesn't block. Red: worth a look. Grey: for your information.") {
            if events.isEmpty {
                FormRow("Nothing yet") { Text("Keyling hasn't seen anything unusual.").foregroundStyle(.secondary) }
            }
            ForEach(Array(events.prefix(200).enumerated()), id: \.element.id) { index, event in
                if index > 0 { RowDivider() }
                Button { open(event) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        SeverityDot(severity: event.severity, seen: event.seen)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(event.title).fontWeight(event.seen ? .regular : .semibold).lineLimit(1)
                            Text(event.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text((event.count > 1 ? "\(event.count)× · " : "") + ago(event.lastDate ?? event.date))
                            .font(.caption).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct WatchEventDetail: View {
    let event: WatchEvent
    let toast: (String) -> Void
    let back: () -> Void
    @State private var confirmStop = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Button(action: back) { Label("All alerts", systemImage: "chevron.left") }
                .buttonStyle(.borderless)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                SeverityDot(severity: event.severity, seen: false)
                VStack(alignment: .leading, spacing: 4) {
                    Text(event.title).font(.title2.weight(.semibold))
                    Text(event.detail).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            FormSection("When") {
                FormRow("First seen") { Text(event.date.formatted(date: .abbreviated, time: .standard)) }
                if event.count > 1 {
                    RowDivider()
                    FormRow("Seen") { Text("\(event.count) times, last \(ago(event.lastDate ?? event.date))") }
                }
                RowDivider()
                FormRow("Check") { Text(event.detector.title).foregroundStyle(.secondary) }
            }
            if let p = event.process {
                FormSection("Program", footer: "Started by lists the programs above it, nearest first.") {
                    FormRow("Name") { Text(verbatim: "\(p.name) (pid \(p.pid))") }
                    RowDivider()
                    FormRow("Path") { Text(p.path).font(.body.monospaced()).textSelection(.enabled).lineLimit(2) }
                    RowDivider()
                    FormRow("Signed by") { Text(p.signer) }
                    RowDivider()
                    FormRow("Started by") { Text(p.chainText).textSelection(.enabled) }
                    if p.arguments.count > 1 {
                        RowDivider()
                        FormRow("Command", alignment: .firstTextBaseline) {
                            Text(p.arguments.joined(separator: " ")).font(.callout.monospaced()).textSelection(.enabled).lineLimit(6)
                        }
                    }
                }
            }
            if let file = event.file {
                FormSection("File") {
                    FormRow("Path") { Text(file).font(.body.monospaced()).textSelection(.enabled).lineLimit(2) }
                }
            }
            HStack(spacing: 10) {
                if event.suggestedRule != nil {
                    Button("That was me") {
                        WatchCenter.shared.watcher?.allow(event)
                        toast("Allowed. Keyling won't warn about this again.")
                        back()
                    }
                    .buttonStyle(.borderedProminent)
                    .help("Adds a precise exception to the allowlist")
                }
                if event.process != nil {
                    Button("Stop it…", role: .destructive) { confirmStop = true }
                }
                if let path = event.file ?? event.process?.path, FileManager.default.fileExists(atPath: path) {
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                }
                Spacer()
            }
            .controlSize(.large)
        }
        .confirmationDialog("Stop \(event.process?.name ?? "it")?", isPresented: $confirmStop) {
            Button("Stop \(event.process?.name ?? "it")", role: .destructive) {
                guard let p = event.process else { return }
                WatchCenter.shared.watcher?.stop(p) { ok in
                    toast(ok ? "Stopped \(p.name)" : "\(p.name) is not running anymore")
                    if ok { WatchCenter.shared.watcher?.markSeen(event.id) }
                }
            }
        } message: {
            Text(verbatim: "Keyling ends this program right away (pid \(event.process?.pid ?? 0)). Unsaved work in it is lost.")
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

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            FormSection("Checks", footer: "Keyling only looks; it never blocks anything. Turning a check off shows in the menu bar.") {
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
