import AppKit
import SwiftUI

@MainActor
final class SecretExceptionsModel: ObservableObject {
    @Published private(set) var exceptions: [SecretReads.Exception] = []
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
    init(preview: [SecretReads.Exception]) {
        url = SecretReads.exceptionsURL
        frozen = true
        exceptions = preview
    }
    #endif

    func reload() {
        guard !frozen else { return }
        exceptions = SecretReads.load(from: url)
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
                ForEach(SecretReads.guarded, id: \.title) { item in
                    LabeledContent(item.title) {
                        Text(item.place).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                }
            } header: {
                Text("Agents can't read these secret files")
            } footer: {
                Text("Commands agents run (Bash) get \"Operation not permitted\". You still can, and so can Keyling.")
            }
            Section {
                if model.exceptions.isEmpty {
                    Text("None. Agents can read none of the files above.").foregroundStyle(.secondary)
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
                Text("Agents may read these anyway")
            } footer: {
                Text("For a file with fake data, like a dev .env. Adding one needs Touch ID.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { model.reload() }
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
