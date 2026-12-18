import AppKit
import SwiftUI

@MainActor
final class ProtectedPathsModel: ObservableObject {
    @Published private(set) var list: [ProtectedPath] = []
    @Published private(set) var codeFolders: [String] = []
    @Published private(set) var problem: String?
    @Published private(set) var asking = false

    init() { reload() }

    func reload() {
        list = ProtectedPaths.load().sorted { $0.path < $1.path }
        codeFolders = CodeFolders.absolute()
    }

    func add(_ picked: URL) {
        do {
            let path = try ProtectedPaths.normalized(picked.path)
            let entry = ProtectedPath(path: path, delete: true, change: true, watch: false)
            try ProtectedPaths.save(ProtectedPaths.setting(entry, in: ProtectedPaths.load()).list)
            problem = nil
        } catch {
            problem = "\(error)"
        }
        reload()
    }

    /// Protecting more goes straight in; less, or removing, needs Touch ID.
    func set(_ entry: ProtectedPath) {
        guard !asking else { return }
        let (updated, loosens) = ProtectedPaths.setting(entry, in: ProtectedPaths.load())
        guard loosens else { save(updated); return }
        asking = true
        problem = nil
        let reason = entry.delete || entry.change || entry.watch ? "protect \(Home.tilde(entry.path)) less" : "stop protecting \(Home.tilde(entry.path))"
        Task.detached { [weak self] in
            var problem: String?
            do {
                try TouchID.confirm(reason)
                try ProtectedPaths.save(updated)
            } catch {
                problem = "Not changed: \(error)"
            }
            await self?.finished(problem)
        }
    }

    func remove(_ entry: ProtectedPath) {
        set(ProtectedPath(path: entry.path, delete: false, change: false, watch: false))
    }

    private func save(_ updated: [ProtectedPath]) {
        do {
            try ProtectedPaths.save(updated)
            problem = nil
        } catch {
            problem = "Could not save: \(error)"
        }
        reload()
    }

    private func finished(_ problem: String?) {
        asking = false
        self.problem = problem
        reload()
    }
}

/// Keyling > Settings > Protected.
struct ProtectedFilesSettings: View {
    @ObservedObject var model: ProtectedPathsModel

    var body: some View {
        Form {
            Section {
                ForEach(model.list) { entry in
                    ProtectedRow(entry: entry, disabled: model.asking, set: model.set, remove: { model.remove(entry) })
                }
                Button("Protect a file or folder…") { pick() }
                    .disabled(model.asking)
                if let problem = model.problem {
                    Text(problem).foregroundStyle(.red).font(.callout)
                }
            } header: {
                Text("Protected")
            } footer: {
                Text("Delete and Change: Keyling asks you before an agent deletes or changes it. Watch: an alert when it changes or a program that isn't yours opens it. Less protection needs Touch ID.")
            }
            Section {
                ForEach(model.codeFolders, id: \.self) { folder in
                    Text(Home.tilde(folder) + "/<every project>")
                }
            } header: {
                Text("Always protected")
            } footer: {
                Text("Each project in your code folders, its git history, and its uncommitted work when git would throw it away. Change the code folders under Secret files.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 560)
        .onAppear { model.reload() }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.treatsFilePackagesAsDirectories = true
        panel.prompt = "Protect"
        panel.message = "Agents will have to ask you before they delete or change it."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.add(url)
    }
}

private struct ProtectedRow: View {
    let entry: ProtectedPath
    let disabled: Bool
    let set: (ProtectedPath) -> Void
    let remove: () -> Void

    var body: some View {
        HStack {
            Text(Home.tilde(entry.path))
                .lineLimit(1).truncationMode(.middle)
                .help(entry.path)
            Spacer()
            toggle("Delete", \.delete)
            toggle("Change", \.change)
            toggle("Watch", \.watch)
            Button("Remove", action: remove)
        }
        .disabled(disabled)
    }

    private func toggle(_ title: String, _ key: WritableKeyPath<ProtectedPath, Bool>) -> some View {
        Toggle(title, isOn: Binding(get: { entry[keyPath: key] }, set: { on in
            var changed = entry
            changed[keyPath: key] = on
            set(changed)
        }))
        .toggleStyle(.checkbox)
        .fixedSize()
    }
}
