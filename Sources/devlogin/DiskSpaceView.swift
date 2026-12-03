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

/// The Disk space page: what takes space, sorted by group, and what can go safely.
struct DiskSpaceView: View {
    @ObservedObject var model: DiskSpaceModel
    let toast: (String) -> Void
    @State private var confirming: [DiskSpace.Item]?

    var body: some View {
        DetailPage {
            header
            if let outcome = model.lastOutcome {
                Banner(text: outcome, systemImage: "checkmark.circle.fill", color: Theme.dev)
            }
            summary
            ForEach(model.snapshot.sections) { section($0) }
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

    // MARK: Header

    private var header: some View {
        DetailHeader(detail: "What takes space on this Mac, and what can go without losing work") {
            ToolTile(symbol: Tool.diskSpace.symbol, size: Theme.headerTile)
        } title: {
            Text(Tool.diskSpace.title)
        } chips: {
            if let free = model.free {
                Chip(text: "\(DeleteGuard.size(free.free)) free of \(DeleteGuard.size(free.total))", symbol: "internaldrive")
            }
            Chip(text: "Removing needs Touch ID", symbol: "touchid")
            Chip(text: "Work goes to the Trash", symbol: "trash")
        }
    }

    private var summary: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if let progress = model.progress {
                    Text("Measuring \(progress.done) of \(progress.of) places…").font(.headline)
                } else if model.scanning {
                    Text("Looking for worktrees, build folders and caches…").font(.headline)
                } else {
                    Text("\(DeleteGuard.size(model.snapshot.total)) found in \(model.snapshot.count) places").font(.headline)
                }
                Text(model.snapshot.safeBytes > 0 ? "\(DeleteGuard.size(model.snapshot.safeBytes)) of it can go without losing anything (green). Biggest first."
                                                  : "Green items can go without losing anything. Biggest first.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if model.scanning { ProgressView().controlSize(.small) }
            Button("Scan again") { model.scan() }
                .disabled(model.scanning || model.removing)
        }
        .padding(14)
        .background(Theme.surface, in: .rect(cornerRadius: Theme.cardRadius))
    }

    // MARK: Sections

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
