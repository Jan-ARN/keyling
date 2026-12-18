import AppKit
import SwiftUI

@MainActor
final class SecretExceptionsModel: ObservableObject {
    @Published private(set) var exceptions: [SecretReads.Exception] = []
    @Published private(set) var codeFolders: [String] = CodeFolders.defaultFolders
    @Published var lifetime = SecretReads.Lifetime.forever
    @Published private(set) var problem: String?
    @Published private(set) var asking = false
    private let url: URL
    private let frozen: Bool

    init(url: URL = SecretReads.exceptionsURL) {
        self.url = url
        frozen = false
        reload()
    }

    #if DEBUG
    init(preview: [SecretReads.Exception], codeFolders: [String] = CodeFolders.defaultFolders) {
        url = SecretReads.exceptionsURL
        frozen = true
        exceptions = preview
        self.codeFolders = codeFolders
    }
    #endif

    func reload() {
        guard !frozen else { return }
        exceptions = SecretReads.load(from: url)
        codeFolders = CodeFolders.load()
    }

    /// Guards more, so no Touch ID.
    func addCodeFolder(_ picked: URL) {
        guard !frozen else { return }
        do {
            let folder = try CodeFolders.relative(picked.path)
            guard !codeFolders.contains(folder) else { return }
            try CodeFolders.save(codeFolders + [folder])
            problem = nil
        } catch {
            problem = "\(error)"
        }
        reload()
    }

    /// Guards less: agents could then read `.env` files there. Touch ID.
    func removeCodeFolder(_ folder: String) {
        guard !frozen, !asking else { return }
        asking = true
        problem = nil
        let remaining = codeFolders.filter { $0 != folder }
        Task.detached { [weak self] in
            var problem: String?
            do {
                guard !remaining.isEmpty else { throw CLIError("keep at least one code folder") }
                try TouchID.confirm("stop guarding .env files in ~/\(folder)")
                try CodeFolders.save(remaining)
            } catch {
                problem = "Not removed: \(error)"
            }
            await self?.finished(problem)
        }
    }

    /// Only from this window: no CLI, socket or hook can add one.
    func allow(_ picked: URL) {
        guard !frozen, !asking else { return }
        let path: String
        do {
            path = try SecretReads.exceptionPath(picked.path)
        } catch {
            problem = "\(error)"
            return
        }
        asking = true
        problem = nil
        let lifetime = lifetime, url = url
        Task.detached { [weak self] in
            var problem: String?
            do {
                try TouchID.confirm("let agents read \(path)")
                try SecretReads.save(SecretReads.adding(path, lifetime: lifetime, to: SecretReads.load(from: url)), to: url)
            } catch {
                problem = "Not allowed: \(error)"
            }
            await self?.finished(problem)
        }
    }

    func remove(_ exception: SecretReads.Exception) {
        guard !frozen else { return }
        do {
            try SecretReads.save(SecretReads.load(from: url).filter { $0.path != exception.path }, to: url)
            problem = nil
        } catch {
            problem = "Could not remove it: \(error)"
        }
        reload()
    }

    private func finished(_ problem: String?) {
        asking = false
        self.problem = problem
        reload()
    }
}

/// Keyling > Settings > Secret files.
struct SecretFilesSettings: View {
    @ObservedObject var model: SecretExceptionsModel

    var body: some View {
        Form {
            Section {
                ForEach(SecretReads.guarded(codeFolders: model.codeFolders), id: \.title) { item in
                    LabeledContent(item.title) {
                        Text(item.place).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                }
            } header: {
                Text("Agents ask before reading these secret files")
            } footer: {
                Text("Keyling asks you before an agent reads one through Claude Code. You still can, and so can Keyling.")
            }
            Section {
                ForEach(model.codeFolders, id: \.self) { folder in
                    HStack {
                        Text("~/" + folder)
                        Spacer()
                        Button("Remove") { model.removeCodeFolder(folder) }
                            .disabled(model.asking || model.codeFolders.count == 1)
                    }
                }
                Button("Add a folder…") { pickCodeFolder() }
                    .disabled(model.asking)
            } header: {
                Text("Code folders")
            } footer: {
                Text("Where your checkouts live. Agents can't read .env files here, the key scan looks here, and Watch checks the repos' hooks. Removing one needs Touch ID.")
            }
            Section {
                if model.exceptions.isEmpty {
                    Text("None. Agents ask before reading any file above.").foregroundStyle(.secondary)
                }
                ForEach(model.exceptions) { exception in
                    ExceptionRow(exception: exception) { model.remove(exception) }
                }
                HStack {
                    Button("Allow a file…") { pick() }
                        .fixedSize()
                        .disabled(model.asking)
                    Spacer()
                    Text("for").foregroundStyle(.secondary)
                    Picker("for", selection: $model.lifetime) {
                        ForEach(SecretReads.Lifetime.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                if let problem = model.problem {
                    Text(problem).foregroundStyle(.red).font(.callout)
                }
            } header: {
                Text("Agents may read these without asking")
            } footer: {
                Text("For a file with fake data, like a dev .env. Adding one needs Touch ID.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 760)
        .onAppear { model.reload() }
    }

    private func pickCodeFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Add"
        panel.message = "A folder in your home folder that holds your code."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.addCodeFolder(url)
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.treatsFilePackagesAsDirectories = true
        panel.prompt = "Allow"
        panel.message = "Agents will be able to read this file or folder."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.allow(url)
    }
}

private struct ExceptionRow: View {
    let exception: SecretReads.Exception
    let remove: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text((exception.path as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle)
                    .help(exception.path)
                Text(when).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Remove", action: remove)
        }
    }

    private var when: String {
        let added = "Added " + exception.added.formatted(date: .abbreviated, time: .shortened)
        guard let expires = exception.expires else { return added + ", until removed" }
        return added + ", until " + expires.formatted(date: .abbreviated, time: .shortened)
    }
}
