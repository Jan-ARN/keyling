import SwiftUI

/// One row, with its texts formatted once when the list changes, not on every render.
struct DiskSpaceRowData: Identifiable, Equatable {
    var item: DiskSpace.Item
    var size: String
    var note: String?
    var id: String { item.id }
}

struct DiskSpaceSection: Identifiable, Equatable {
    var group: DiskSpace.Group
    var rows: [DiskSpaceRowData]
    var total: Int64
    /// What "Remove all green" in this section takes: green build folders and caches, finished worktrees.
    var bulk: [DiskSpace.Item]
    var id: String { group.rawValue }
}

struct DiskSpaceSnapshot: Equatable {
    var sections: [DiskSpaceSection] = []
    var total: Int64 = 0
    var safeBytes: Int64 = 0
    var count = 0

    static let bulkGroups: Set<DiskSpace.Group> = [.buildOutput, .caches]

    init() {}

    init(_ items: [DiskSpace.Item], now: Date = Date()) {
        let shown = items.filter { $0.bytes != nil && !DiskSpace.tooSmall($0) }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        sections = DiskSpace.Group.allCases.compactMap { group in
            let members = shown.filter { $0.group == group }.sorted { ($0.bytes ?? 0, $1.title) > ($1.bytes ?? 0, $0.title) }
            guard !members.isEmpty else { return nil }
            let rows = members.map { item in
                DiskSpaceRowData(item: item, size: item.unreadable ? "≥ " + DeleteGuard.size(item.bytes ?? 0) : DeleteGuard.size(item.bytes ?? 0),
                                 note: Self.note(item, formatter: formatter, now: now))
            }
            let bulk = group == .worktrees ? DiskSpace.finished(members)
                : Self.bulkGroups.contains(group) ? members.filter { $0.verdict == .safe && $0.removal != .none } : []
            return DiskSpaceSection(group: group, rows: rows, total: members.reduce(0) { $0 + ($1.bytes ?? 0) }, bulk: bulk)
        }
        total = shown.reduce(0) { $0 + ($1.bytes ?? 0) }
        safeBytes = shown.filter { $0.verdict == .safe && $0.removal != .none }.reduce(0) { $0 + ($1.bytes ?? 0) }
        count = shown.count
    }

    static func note(_ item: DiskSpace.Item, formatter: RelativeDateTimeFormatter, now: Date) -> String? {
        var parts: [String] = []
        if let used = item.lastUsed {
            switch item.group {
            case .worktrees: parts.append("Last git activity " + formatter.localizedString(for: used, relativeTo: now))
            case .claudeTemp: parts.append("Last written " + formatter.localizedString(for: used, relativeTo: now))
            case .simulators: parts.append("Last used " + formatter.localizedString(for: used, relativeTo: now))
            default: break
            }
        }
        if item.unreadable { parts.append("Some of it can't be read without Full Disk Access, so it is bigger than shown") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

@MainActor
final class DiskSpaceModel: ObservableObject {
    static let shared = DiskSpaceModel()

    @Published private(set) var snapshot = DiskSpaceSnapshot()
    @Published private(set) var scanning = false
    @Published private(set) var progress: (done: Int, of: Int)?
    @Published private(set) var free: (free: Int64, total: Int64)?
    @Published private(set) var removing = false
    @Published var lastOutcome: String?
    private var items: [DiskSpace.Item] = []
    private var frozen = false

    init() {}

    #if DEBUG
    init(preview items: [DiskSpace.Item], free: (Int64, Int64)) {
        self.items = items
        self.free = free
        snapshot = DiskSpaceSnapshot(items)
        frozen = true
    }
    #endif

    func scan() {
        guard !frozen, !scanning else { return }
        scanning = true
        progress = nil
        let home = DeleteGuard.canonical(Home.path)
        Task.detached(priority: .utility) { [weak self] in
            let free = DiskSpace.freeSpace(home: home)
            await self?.setFree(free)
            let listed = Self.list(home: home)
            await self?.publish(progress: (0, listed.count))
            var measured: [DiskSpace.Item] = []
            var lastPublish = Date()
            await withTaskGroup(of: DiskSpace.Item.self) { group in
                var pending = listed.makeIterator()
                func start() {
                    guard let next = pending.next() else { return }
                    group.addTask {
                        var item = next
                        if let measured = DiskSpace.measure(item) { DiskSpace.apply(measured, to: &item) }
                        return item
                    }
                }
                for _ in 0..<4 { start() }
                for await item in group {
                    measured.append(item)
                    start()
                    if Date().timeIntervalSince(lastPublish) > 0.4 {
                        lastPublish = Date()
                        let snapshot = DiskSpaceSnapshot(measured)
                        await self?.publish(progress: (measured.count, listed.count), items: measured, snapshot: snapshot)
                    }
                }
            }
            let final = DiskSpaceSnapshot(measured)
            await self?.finish(items: measured, snapshot: final)
        }
    }

    nonisolated static func list(home: String) -> [DiskSpace.Item] {
        let processes = DiskSpace.runningProcesses()
        let repos = DiskSpace.mainRepos(home: home)
        var found: [DiskSpace.Item] = []
        var keptWorktrees: [String] = []
        for repo in repos {
            for record in DiskSpace.worktrees(of: repo) {
                let item = DiskSpace.worktreeItem(record, home: home, mainRepos: repos, processes: processes)
                found.append(item)
                if item.verdict != .safe, case .worktree = item.removal { keptWorktrees.append(record.path) }
            }
        }
        for checkout in repos + keptWorktrees {
            found += DiskSpace.buildFolders(in: checkout, home: home, processes: processes)
        }
        return found + DiskSpace.cacheItems(home: home) + DiskSpace.claudeTempItems(processes: processes)
            + DiskSpace.simulatorGroupItems(home: home) + DiskSpace.keptItems(home: home)
    }

    private func setFree(_ value: (free: Int64, total: Int64)?) { free = value }

    private func publish(progress: (Int, Int), items: [DiskSpace.Item]? = nil, snapshot: DiskSpaceSnapshot? = nil) {
        self.progress = progress
        if let items { self.items = items }
        if let snapshot { self.snapshot = snapshot }
    }

    private func finish(items: [DiskSpace.Item], snapshot: DiskSpaceSnapshot) {
        self.items = items
        self.snapshot = snapshot
        progress = nil
        scanning = false
    }

    /// Touch ID, then remove. Never callable from outside the app.
    func remove(_ chosen: [DiskSpace.Item]) {
        guard !frozen, !removing, !chosen.isEmpty else { return }
        removing = true
        let home = DeleteGuard.canonical(Home.path)
        let total = chosen.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        Task.detached { [weak self] in
            var message: String
            var gone = Set<String>()
            do {
                try TouchID.confirm("remove \(chosen.count == 1 ? chosen[0].title : "\(chosen.count) items") (\(DeleteGuard.size(total)))")
                let outcome = DiskSpace.remove(chosen, home: home)
                message = "Freed \(DeleteGuard.size(outcome.freed))"
                if !outcome.problems.isEmpty { message += ". " + outcome.problems.joined(separator: " ") }
                gone = Set(outcome.removed)
            } catch {
                message = "Nothing removed: \(error)"
            }
            let free = DiskSpace.freeSpace(home: home)
            await self?.removed(gone, message: message, free: free)
        }
    }

    private func removed(_ gone: Set<String>, message: String, free: (free: Int64, total: Int64)?) {
        items.removeAll { gone.contains($0.path) }
        snapshot = DiskSpaceSnapshot(items)
        removing = false
        lastOutcome = message
        self.free = free
    }
}

/// The Disk space page: free space, the whole disk as one bar, a treemap of what Keyling found and
/// one button that frees the green part. The button takes exactly what the per-group "Remove all
/// green" buttons take; everything else is removed one at a time from its tile or the list.
struct DiskSpaceView: View {
    @ObservedObject var model: DiskSpaceModel
    let toast: (String) -> Void
    @State private var confirming: [DiskSpace.Item]?
    @State private var unpicked: Set<String> = []
    @State private var selected: String?
    @State private var showList = false

    var body: some View {
        DetailPage(width: Theme.widePageWidth, top: 16) {
            if let outcome = model.lastOutcome {
                Banner(text: outcome, systemImage: "checkmark.circle.fill", color: Theme.ok)
            }
            VStack(alignment: .leading, spacing: 14) {
                head
                DiskBar(parts: barParts)
                legend
                if tiles.isEmpty {
                    scanningOrEmpty
                } else {
                    DiskTreemap(columns: columns, picked: Set(picked.map(\.id)), selected: selectedItem?.id,
                                onSelect: { selected = $0 }, onToggle: toggle, onMore: { withAnimation { showList = true } })
                        .frame(height: 300)
                    if let item = selectedItem { detail(item) }
                }
                actionRow
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
            listDisclosure
        }
        .onAppear {
            if model.snapshot.sections.isEmpty && !model.scanning { model.scan() }
        }
        .alert(confirmTitle, isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
            Button("Cancel", role: .cancel) { confirming = nil }
            Button("Remove", role: .destructive) {
                if let chosen = confirming { model.remove(chosen) }
                confirming = nil
            }
        } message: {
            Text(confirmMessage)
        }
    }

    // MARK: Head

    private var head: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Eyebrow(text: "This Mac")
                if let free = model.free {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(DeleteGuard.size(free.free)) free")
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                        Text("of \(DeleteGuard.size(free.total))").font(.callout).foregroundStyle(Theme.muted)
                    }
                } else {
                    Text("Disk space").font(.system(size: 28, weight: .bold, design: .rounded))
                }
                Text(status).font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if model.scanning { ProgressView().controlSize(.small).padding(.top, 4) }
            Button { model.scan() } label: { Label("Scan again", systemImage: "arrow.clockwise") }
                .disabled(model.scanning || model.removing)
        }
    }

    private var status: String {
        if let progress = model.progress { return "Measuring \(progress.done) of \(progress.of) places…" }
        if model.scanning && model.snapshot.count == 0 { return "Looking for worktrees, build folders and caches…" }
        let found = "\(DeleteGuard.size(model.snapshot.total)) found in \(Plural.count(model.snapshot.count, "place"))."
        return model.snapshot.safeBytes > 0 ? found + " \(DeleteGuard.size(model.snapshot.safeBytes)) of it can go without losing anything." : found
    }

    private var scanningOrEmpty: some View {
        HStack(spacing: 10) {
            if model.scanning { ProgressView().controlSize(.small) }
            Text(model.scanning ? "Measuring…" : "Nothing big found.").foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, minHeight: 120)
        .background(Theme.well, in: .rect(cornerRadius: 12))
    }

    // MARK: Bar and legend

    private var tiles: [DiskSpaceRowData] { model.snapshot.sections.flatMap(\.rows) }

    private func bytes(_ verdicts: Set<DiskSpace.Verdict>) -> Int64 {
        tiles.filter { verdicts.contains($0.item.verdict) }.reduce(0) { $0 + ($1.item.bytes ?? 0) }
    }

    private var barParts: [DiskBar.Part] {
        let safe = bytes([.safe]), look = bytes([.check]), kept = bytes([.keep, .info])
        guard let free = model.free else {
            return [.init(kind: .kept, bytes: kept), .init(kind: .look, bytes: look), .init(kind: .safe, bytes: safe)]
        }
        let other = max(free.total - free.free - safe - look - kept, 0)
        return [.init(kind: .other, bytes: other), .init(kind: .kept, bytes: kept), .init(kind: .look, bytes: look),
                .init(kind: .safe, bytes: safe), .init(kind: .free, bytes: free.free)]
    }

    private var legend: some View {
        FlowLayout(spacing: 14, lineSpacing: 6) {
            ForEach(barParts.reversed(), id: \.kind) { part in
                HStack(spacing: 6) {
                    DiskBar.Swatch(kind: part.kind).frame(width: 10, height: 10).clipShape(.rect(cornerRadius: 3))
                    Text(part.kind.title)
                }
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(Theme.muted)
    }

    // MARK: Treemap

    private var columns: [DiskTreemap.Column] {
        let groups: [(String, String, Set<DiskSpace.Verdict>)] = [("safe", "Can go", [.safe]), ("look", "Look first", [.check]),
                                                                  ("kept", "Kept", [.keep, .info])]
        return groups.compactMap { key, title, verdicts in
            let rows = tiles.filter { verdicts.contains($0.item.verdict) }.sorted { ($0.item.bytes ?? 0) > ($1.item.bytes ?? 0) }
            guard !rows.isEmpty else { return nil }
            return DiskTreemap.Column(key: key, title: title, rows: rows, total: rows.reduce(0) { $0 + ($1.item.bytes ?? 0) },
                                      pickable: Set(bulk.map(\.id)))
        }
    }

    /// Exactly what the "Remove all green" and "Remove N finished worktrees" buttons of the list take.
    private var bulk: [DiskSpace.Item] { model.snapshot.sections.flatMap(\.bulk) }
    private var picked: [DiskSpace.Item] { bulk.filter { !unpicked.contains($0.id) } }

    private func toggle(_ id: String) {
        if unpicked.contains(id) { unpicked.remove(id) } else { unpicked.insert(id) }
    }

    private var selectedItem: DiskSpace.Item? {
        tiles.first { $0.id == selected }?.item ?? columns.first?.rows.first?.item
    }

    private func detail(_ item: DiskSpace.Item) -> some View {
        let row = tiles.first { $0.id == item.id }
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.title).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    Text(row?.size ?? "").font(.callout.monospacedDigit()).foregroundStyle(Theme.muted)
                }
                Text(item.place).font(.caption).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                ForEach(item.reasons, id: \.self) { reason in
                    Text(reason).font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                if let note = row?.note {
                    Text(note).font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 8) {
                Text(how(item))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .overlay { Capsule().strokeBorder(Theme.stroke) }
                    .fixedSize()
                if item.removal != .none && item.verdict != .keep {
                    Button(item.removal.deletes ? "Delete…" : "Move to Trash…") { confirming = [item] }
                        .controlSize(.small)
                        .disabled(model.removing || model.scanning)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Theme.well, in: .rect(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.stroke) }
    }

    private func how(_ item: DiskSpace.Item) -> String {
        if item.verdict == .keep || item.removal == .none { return "Kept" }
        if item.removal.isSimctl { return "Deleted with simctl" }
        return item.removal.deletes ? "Deleted" : "To the Trash"
    }

    // MARK: Free

    private var actionRow: some View {
        let total = picked.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(picked.isEmpty ? "Nothing picked" : "\(picked.count) picked · \(DeleteGuard.size(total))")
                    .font(.callout.weight(.semibold).monospacedDigit())
                Text("Touch ID next. Worktrees go to the Trash, branches stay in git.")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { confirming = picked } label: {
                Label(picked.isEmpty ? "Free space" : "Free \(DeleteGuard.size(total))", systemImage: "trash")
            }
            .buttonStyle(.accent)
            .controlSize(.large)
            .fixedSize()
            .disabled(picked.isEmpty || model.removing || model.scanning)
        }
        .padding(.top, 12)
        .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 0.5) }
    }

    // MARK: The list

    private var listDisclosure: some View {
        VStack(alignment: .leading, spacing: Theme.sectionSpacing) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showList.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(showList ? 90 : 0))
                    Text("Every place, as a list (\(model.snapshot.count))")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 4)
            if showList {
                ForEach(model.snapshot.sections) { section($0) }
            }
        }
    }

    private func section(_ section: DiskSpaceSection) -> some View {
        VStack(alignment: .trailing, spacing: 8) {
            FormSection("\(section.group.title) · \(DeleteGuard.size(section.total))", symbol: symbol(section.group), footer: section.group.footer) {
                ForEach(section.rows) { row in
                    DiskSpaceRow(row: row, first: row.id == section.rows.first?.id, removing: model.removing) { confirming = [row.item] }
                }
            }
            if section.bulk.count > (section.group == .worktrees ? 0 : 1) && !model.scanning {
                Button("\(bulkLabel(section)) (\(DeleteGuard.size(section.bulk.reduce(0) { $0 + ($1.bytes ?? 0) })))…") {
                    confirming = section.bulk
                }
                .controlSize(.small)
                .disabled(model.removing)
            }
        }
    }

    private func bulkLabel(_ section: DiskSpaceSection) -> String {
        switch section.group {
        case .worktrees: "Remove \(section.bulk.count) finished worktree\(section.bulk.count == 1 ? "" : "s")"
        case .caches: "Remove all green caches"
        default: "Remove all green build folders"
        }
    }

    private func symbol(_ group: DiskSpace.Group) -> String {
        switch group {
        case .worktrees: "arrow.triangle.branch"
        case .buildOutput: "hammer"
        case .caches: "archivebox"
        case .claudeTemp: "sparkles"
        case .simulators: "iphone"
        case .kept: "lock"
        }
    }

    // MARK: Confirm

    private var confirmTitle: String {
        guard let chosen = confirming else { return "" }
        let total = DeleteGuard.size(chosen.reduce(0) { $0 + ($1.bytes ?? 0) })
        return chosen.count == 1 ? "Remove “\(chosen[0].title)”? (\(total))" : "Remove \(chosen.count) items? (\(total))"
    }

    private var confirmMessage: String {
        guard let chosen = confirming else { return "" }
        let deleted = chosen.filter { $0.removal == .delete }.count
        let simulators = chosen.filter { $0.removal.isSimctl }.count
        let trashed = chosen.count - deleted - simulators
        var lines = chosen.prefix(8).map { "• \($0.title), \($0.place)" }
        if chosen.count > 8 { lines.append("• and \(chosen.count - 8) more") }
        lines.append("")
        if deleted > 0 { lines.append("Build folders, caches and debug files are deleted. Tools make them again when needed.") }
        if simulators > 0 { lines.append("Simulators and runtimes are deleted with simctl. Their apps and data go with them.") }
        if trashed > 0 { lines.append("Worktrees and Claude temp folders go to the Trash, so you can still get them back. Branches and commits stay in git.") }
        if chosen.contains(where: { $0.verdict == .check && [.worktrees, .claudeTemp].contains($0.group) }) { lines.append("Some of these hold files that are not in git. Read their notes first.") }
        lines.append("Touch ID comes next.")
        return lines.joined(separator: "\n")
    }
}

struct DiskSpaceRow: View {
    let row: DiskSpaceRowData
    let first: Bool
    let removing: Bool
    let remove: () -> Void
    private var item: DiskSpace.Item { row.item }

    var body: some View {
        VStack(spacing: 0) {
            if !first { RowDivider() }
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(color)
                    .frame(width: 18)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        Text(item.place).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    ForEach(item.reasons, id: \.self) { reason in
                        Text(reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if let note = row.note {
                        Text(note).font(.caption).foregroundStyle(.tertiary)
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 6) {
                    Text(row.size).font(.callout.monospacedDigit()).fontWeight(.semibold)
                    if item.removal != .none && item.verdict != .keep {
                        Button(item.removal.deletes ? "Delete…" : "Move to Trash…", action: remove)
                            .controlSize(.small)
                            .disabled(removing)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private var icon: String {
        switch item.verdict {
        case .safe: "checkmark.circle.fill"
        case .check: "exclamationmark.circle.fill"
        case .keep: "lock.circle.fill"
        case .info: "info.circle"
        }
    }

    private var color: Color {
        switch item.verdict {
        case .safe: Theme.dev
        case .check: Theme.accent
        case .keep: Theme.warning
        case .info: .secondary
        }
    }
}

/// Once a week at most, while the app runs: a reminder that finished worktrees take space.
/// Only a notification; removing still happens on the page, with Touch ID.
enum DiskSpaceNudge {
    struct State: Codable, Equatable {
        var lastNudge: Date?
    }

    static let fileName = "disk-space-nudge.json"
    static let every: TimeInterval = 7 * 24 * 3600
    private static var timer: DispatchSourceTimer?

    static func isDue(_ state: State, now: Date) -> Bool {
        guard let last = state.lastNudge else { return true }
        return now.timeIntervalSince(last) >= every
    }

    static func message(count: Int, bytes: Int64) -> String {
        "\(count) finished worktree\(count == 1 ? " uses" : "s use") \(DeleteGuard.size(bytes)). Review them in Disk space."
    }

    static func start() {
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        source.schedule(deadline: .now() + 600, repeating: 6 * 3600)
        source.setEventHandler { check() }
        source.resume()
        timer = source
    }

    /// The date is read before scanning, so the git reads run at most once a week once it nudged.
    static func check(path: String = Support.path(fileName), now: Date = Date(),
                      find: () -> [DiskSpace.Item] = { DiskSpace.finishedWorktrees(home: DeleteGuard.canonical(Home.path)) },
                      post: (String, String) -> Void = { AgentNotify.post($0, body: $1) }) {
        let state = WatchFiles.load(State.self, from: path) ?? State()
        guard isDue(state, now: now) else { return }
        let finished = find()
        guard !finished.isEmpty else { return }
        post("Keyling", message(count: finished.count, bytes: finished.reduce(0) { $0 + ($1.bytes ?? 0) }))
        WatchFiles.save(State(lastNudge: now), to: path)
    }
}

// MARK: - Bar and treemap

/// The whole disk as one bar: everything else, kept, look first, can go, free.
struct DiskBar: View {
    enum Kind: String { case other, kept, look, safe, free
        var title: String {
            switch self {
            case .other: "Everything else"
            case .kept: "Kept"
            case .look: "Look first"
            case .safe: "Can go"
            case .free: "Free"
            }
        }
    }

    struct Part { let kind: Kind; let bytes: Int64 }

    let parts: [Part]

    var body: some View {
        GeometryReader { geo in
            let shown = parts.filter { $0.bytes > 0 }
            let total = max(shown.reduce(Int64(0)) { $0 + $1.bytes }, 1)
            let room = geo.size.width - CGFloat(max(shown.count - 1, 0)) * 2
            HStack(spacing: 2) {
                ForEach(shown, id: \.kind) { part in
                    Swatch(kind: part.kind).frame(width: max(room * CGFloat(part.bytes) / CGFloat(total), 3))
                }
            }
        }
        .frame(height: 14)
        .background(Theme.well)
        .clipShape(Capsule())
        .accessibilityElement()
        .accessibilityLabel("Disk use")
    }

    struct Swatch: View {
        let kind: Kind

        var body: some View {
            switch kind {
            case .other: Rectangle().fill(Theme.muted.opacity(0.3))
            case .kept: Rectangle().fill(Theme.faint)
            case .look: Hatch(color: Theme.art.opacity(0.7), background: Theme.well)
            case .safe: Rectangle().fill(LinearGradient(colors: [Theme.ok, Theme.ok.opacity(0.75)], startPoint: .leading, endPoint: .trailing))
            case .free: Rectangle().fill(LinearGradient(colors: [Theme.accentFill, Theme.accentDeep], startPoint: .leading, endPoint: .trailing))
            }
        }
    }
}

/// Diagonal stripes: "look first", as in the design.
struct Hatch: View {
    let color: Color
    let background: Color
    var gap: CGFloat = 5

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(background))
            var path = Path()
            var x = -size.height
            while x < size.width {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += gap
            }
            context.stroke(path, with: .color(color), lineWidth: 1.5)
        }
    }
}

/// Columns by verdict, as wide as what they hold; tiles in a column as tall as what they take.
struct DiskTreemap: View {
    struct Column: Identifiable {
        let key: String
        let title: String
        let rows: [DiskSpaceRowData]
        let total: Int64
        let pickable: Set<String>
        var id: String { key }
    }

    let columns: [Column]
    let picked: Set<String>
    let selected: String?
    let onSelect: (String) -> Void
    let onToggle: (String) -> Void
    let onMore: () -> Void

    private static let minColumn: CGFloat = 130
    private static let minTile: CGFloat = 32
    private static let gap: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            let widths = Self.widths(columns.map(\.total), room: geo.size.width - CGFloat(columns.count - 1) * 6)
            HStack(alignment: .top, spacing: 6) {
                ForEach(Array(columns.enumerated()), id: \.element.id) { index, column in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(column.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(DeleteGuard.size(column.total)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.muted).lineLimit(1)
                        }
                        .padding(.horizontal, 2)
                        .frame(height: 16)
                        tiles(column, height: geo.size.height - 22)
                    }
                    .frame(width: widths[index])
                }
            }
        }
    }

    private func tiles(_ column: Column, height: CGFloat) -> some View {
        let fit = max(Int((height + Self.gap) / (Self.minTile + Self.gap)), 1)
        let shown = column.rows.count > fit ? Array(column.rows.prefix(fit - 1)) : column.rows
        let rest = column.rows.dropFirst(shown.count)
        let restBytes = rest.reduce(Int64(0)) { $0 + ($1.item.bytes ?? 0) }
        let sizes = shown.map { $0.item.bytes ?? 0 } + (rest.isEmpty ? [] : [restBytes])
        let heights = Self.heights(sizes, room: height)
        return VStack(spacing: Self.gap) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, row in
                DiskTile(row: row, verdictKey: column.key, pickable: column.pickable.contains(row.id), picked: picked.contains(row.id),
                         selected: selected == row.id, onSelect: { onSelect(row.id) }, onToggle: { onToggle(row.id) })
                    .frame(height: heights[index])
            }
            if !rest.isEmpty {
                Button(action: onMore) {
                    HStack {
                        Text("\(rest.count) more").font(.system(size: 12, weight: .medium))
                        Spacer(minLength: 4)
                        Text(DeleteGuard.size(restBytes)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.muted)
                    }
                    .padding(.horizontal, 9)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.well, in: .rect(cornerRadius: 9))
                    .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.stroke, style: StrokeStyle(lineWidth: 1, dash: [3, 3])) }
                    .contentShape(.rect(cornerRadius: 9))
                }
                .buttonStyle(.plain)
                .help("Open the list below")
                .frame(height: heights.last ?? Self.minTile)
            }
        }
    }

    /// Each column at least `minColumn` wide, the room left split by size.
    static func widths(_ totals: [Int64], room: CGFloat) -> [CGFloat] {
        guard !totals.isEmpty else { return [] }
        let base = min(minColumn, room / CGFloat(totals.count))
        let spare = max(room - base * CGFloat(totals.count), 0)
        let sum = CGFloat(max(totals.reduce(0, +), 1))
        return totals.map { base + spare * CGFloat($0) / sum }
    }

    /// Each tile at least `minTile` tall, the room left split by size.
    static func heights(_ sizes: [Int64], room: CGFloat) -> [CGFloat] {
        guard !sizes.isEmpty else { return [] }
        let free = room - gap * CGFloat(sizes.count - 1)
        let spare = max(free - minTile * CGFloat(sizes.count), 0)
        let sum = CGFloat(max(sizes.reduce(0, +), 1))
        return sizes.map { minTile + spare * CGFloat($0) / sum }
    }
}

private struct DiskTile: View {
    let row: DiskSpaceRowData
    let verdictKey: String
    let pickable: Bool
    let picked: Bool
    let selected: Bool
    let onSelect: () -> Void
    let onToggle: () -> Void

    var body: some View {
        GeometryReader { geo in
            let roomy = geo.size.height >= 46
            Button(action: onSelect) {
                Group {
                    if roomy {
                        VStack(alignment: .leading, spacing: 1) {
                            title
                            size
                            Spacer(minLength: 0)
                        }
                    } else {
                        HStack(spacing: 6) {
                            title
                            Spacer(minLength: 2)
                            size
                        }
                    }
                }
                .padding(.leading, 9)
                .padding(.trailing, pickable ? 28 : 9)
                .padding(.vertical, roomy ? 7 : 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: roomy ? .topLeading : .leading)
                .background { fill }
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(selected ? Theme.accent : picked ? Theme.ok.opacity(0.55) : Theme.stroke, lineWidth: selected ? 2 : 1)
                }
                .clipShape(.rect(cornerRadius: 9))
                .contentShape(.rect(cornerRadius: 9))
            }
            .buttonStyle(.plain)
            .overlay(alignment: roomy ? .topTrailing : .trailing) {
                if pickable {
                    Button(action: onToggle) {
                        ZStack {
                            Circle().fill(picked ? Theme.ok : .clear)
                            Circle().strokeBorder(picked ? Theme.ok : Theme.strokeStrong, lineWidth: 1.5)
                            if picked { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.surface) }
                        }
                        .frame(width: 16, height: 16)
                        .padding(7)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(picked ? "Leave it out of Free" : "Free it too")
                    .accessibilityLabel(picked ? "Picked: \(row.item.title)" : "Not picked: \(row.item.title)")
                }
            }
        }
        .help(pickable || verdictKey != "safe" ? row.item.place : "\(row.item.place). Not part of Free: click it to remove it on its own.")
    }

    private var title: some View {
        Text(row.item.title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(verdictKey == "kept" ? Theme.muted : Theme.text)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private var size: some View {
        Text(row.size).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.muted).lineLimit(1).fixedSize()
    }

    @ViewBuilder
    private var fill: some View {
        switch verdictKey {
        case "safe": Rectangle().fill(Theme.ok.opacity(picked ? 0.16 : 0.07)).background(Theme.surface)
        case "look": Hatch(color: Theme.art.opacity(0.08), background: Theme.surface, gap: 12)
        default: Rectangle().fill(Theme.well)
        }
    }
}
