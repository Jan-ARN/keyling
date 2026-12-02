import SwiftUI

@MainActor
final class DiskSpaceModel: ObservableObject {
    static let shared = DiskSpaceModel()

    @Published private(set) var items: [DiskSpace.Item] = []
    @Published private(set) var scanning = false
    @Published private(set) var sized = 0
    @Published private(set) var free: (free: Int64, total: Int64)?
    @Published private(set) var removing = false
    @Published var lastOutcome: String?
    private var frozen = false

    init() {
        free = DiskSpace.freeSpace(home: Home.path)
    }

    #if DEBUG
    init(preview items: [DiskSpace.Item], free: (Int64, Int64)) {
        self.items = items
        self.free = free
        sized = items.count
        frozen = true
    }
    #endif

    var safeItems: [DiskSpace.Item] { items.filter { $0.verdict == .safe && $0.removal != .none } }
    var safeBytes: Int64 { safeItems.reduce(0) { $0 + ($1.bytes ?? 0) } }

    func items(in group: DiskSpace.Group) -> [DiskSpace.Item] {
        items.filter { $0.group == group }.sorted { ($0.bytes ?? -1, $1.title) > ($1.bytes ?? -1, $0.title) }
    }

    func total(_ group: DiskSpace.Group) -> Int64 { items(in: group).reduce(0) { $0 + ($1.bytes ?? 0) } }

    func refreshFree() {
        guard !frozen else { return }
        free = DiskSpace.freeSpace(home: Home.path)
    }

    func scan() {
        guard !frozen, !scanning else { return }
        scanning = true
        sized = 0
        refreshFree()
        let home = DeleteGuard.canonical(Home.path)
        Task.detached(priority: .utility) {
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
            found += DiskSpace.cacheItems(home: home)
            found += DiskSpace.claudeTempItems(processes: processes)
            found += DiskSpace.keptItems(home: home)
            let listed = found
            await MainActor.run { self.items = listed }
            for item in listed {
                let bytes = DiskSpace.size(item.path)
                await MainActor.run {
                    if let i = self.items.firstIndex(where: { $0.id == item.id }) { self.items[i].bytes = bytes }
                    self.sized += 1
                }
            }
            await MainActor.run {
                self.items.removeAll { DiskSpace.tooSmall($0) }
                self.scanning = false
            }
        }
    }

    /// Touch ID, then remove. Never callable from outside the app.
    func remove(_ chosen: [DiskSpace.Item]) {
        guard !frozen, !removing, !chosen.isEmpty else { return }
        removing = true
        let home = DeleteGuard.canonical(Home.path)
        let total = chosen.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        Task.detached {
            var message: String
            do {
                try TouchID.confirm("remove \(chosen.count == 1 ? chosen[0].title : "\(chosen.count) items") (\(DeleteGuard.size(total)))")
                let outcome = DiskSpace.remove(chosen, home: home)
                message = "Freed \(DeleteGuard.size(outcome.freed))"
                if !outcome.problems.isEmpty { message += ". " + outcome.problems.joined(separator: " ") }
                let gone = Set(outcome.removed)
                await MainActor.run { self.items.removeAll { gone.contains($0.path) } }
            } catch {
                message = "Nothing removed: \(error)"
            }
            let text = message
            await MainActor.run {
                self.removing = false
                self.lastOutcome = text
                self.refreshFree()
            }
        }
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
            ForEach(DiskSpace.Group.allCases, id: \.self) { group in
                let items = model.items(in: group)
                if !items.isEmpty { section(group, items) }
            }
        }
        .onAppear {
            model.refreshFree()
            if model.items.isEmpty { model.scan() }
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
            if model.scanning {
                ProgressView().controlSize(.small)
                Text(model.items.isEmpty ? "Looking for worktrees, build folders and caches…" : "Measuring \(model.sized) of \(model.items.count)…")
                    .foregroundStyle(.secondary)
            } else if model.safeItems.isEmpty {
                Image(systemName: "checkmark.seal").foregroundStyle(.secondary)
                Text("Nothing can go without a look first.").foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(DeleteGuard.size(model.safeBytes)) can go safely").font(.headline)
                    Text("\(model.safeItems.count) items marked green below").font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Scan again") { model.scan() }
                .disabled(model.scanning || model.removing)
            if !model.safeItems.isEmpty && !model.scanning {
                Button("Remove all green…") { confirming = model.safeItems }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.removing)
            }
        }
        .padding(14)
        .background(Theme.surface, in: .rect(cornerRadius: Theme.cardRadius))
    }

    // MARK: Sections

    private func section(_ group: DiskSpace.Group, _ items: [DiskSpace.Item]) -> some View {
        FormSection("\(group.title) · \(DeleteGuard.size(model.total(group)))", symbol: symbol(group), footer: group.footer) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { RowDivider() }
                DiskSpaceRow(item: item, removing: model.removing) { confirming = [item] }
            }
        }
    }

    private func symbol(_ group: DiskSpace.Group) -> String {
        switch group {
        case .worktrees: "arrow.triangle.branch"
        case .buildOutput: "hammer"
        case .caches: "archivebox"
        case .claudeTemp: "sparkles"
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
        let trashed = chosen.count - deleted
        var lines = chosen.prefix(8).map { "• \($0.title), \($0.place)" }
        if chosen.count > 8 { lines.append("• and \(chosen.count - 8) more") }
        lines.append("")
        if deleted > 0 { lines.append("Build folders and caches are deleted. Tools bring them back.") }
        if trashed > 0 { lines.append("Worktrees and Claude temp folders go to the Trash, so you can still get them back. Branches and commits stay in git.") }
        if chosen.contains(where: { $0.verdict == .check }) { lines.append("Some of these hold files that are not in git. Read their notes first.") }
        lines.append("Touch ID comes next.")
        return lines.joined(separator: "\n")
    }
}

struct DiskSpaceRow: View {
    let item: DiskSpace.Item
    let removing: Bool
    let remove: () -> Void

    var body: some View {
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
                if let used = item.lastUsed {
                    Text("Last used \(used.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                if let bytes = item.bytes {
                    Text(DeleteGuard.size(bytes)).font(.callout.monospacedDigit()).fontWeight(.semibold)
                } else {
                    ProgressView().controlSize(.mini)
                }
                if item.removal != .none && item.verdict != .keep {
                    Button(item.removal == .delete ? "Delete…" : "Move to Trash…", action: remove)
                        .controlSize(.small)
                        .disabled(removing)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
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
