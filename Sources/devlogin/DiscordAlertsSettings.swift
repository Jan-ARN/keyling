import SwiftUI

@MainActor
final class DiscordAlertsModel: ObservableObject {
    @Published private(set) var settings = DiscordAlertSettings()
    @Published private(set) var webhooks: [DiscordAlertPoster.Webhook] = []
    @Published private(set) var status: String?
    @Published private(set) var problem: String?
    @Published private(set) var busy = false
    private let path: String
    private let frozen: Bool

    nonisolated static let newSecretId = "keyling-alerts"
    nonisolated static let newEvent = "agentStuck"

    init(path: String = DiscordAlertSettings.path) {
        self.path = path
        frozen = false
        reload()
    }

    #if DEBUG
    init(preview settings: DiscordAlertSettings, webhooks: [DiscordAlertPoster.Webhook], status: String? = nil) {
        path = DiscordAlertSettings.path
        frozen = true
        self.settings = settings
        self.webhooks = webhooks
        self.status = status
    }
    #endif

    func reload() {
        guard !frozen else { return }
        settings = DiscordAlertSettings.load(from: path)
        webhooks = DiscordAlertPoster.webhooks((try? SecretOps.all()) ?? [])
    }

    /// "secret/event", the picker's tag.
    var choice: String? {
        guard let id = settings.secretId, let event = settings.event else { return nil }
        return id + "/" + event
    }

    var choices: [(tag: String, label: String)] {
        webhooks.flatMap { hook in hook.events.map { (hook.secretId + "/" + $0, hook.events.count == 1 ? hook.secretId : "\(hook.secretId): \($0)") } }
    }

    func setEnabled(_ on: Bool) { update { $0.enabled = on } }
    func setMinutes(_ minutes: Int) { update { $0.minutes = minutes } }

    func choose(_ tag: String?) {
        let parts = tag?.split(separator: "/", maxSplits: 1).map(String.init) ?? []
        update {
            $0.secretId = parts.count == 2 ? parts[0] : nil
            $0.event = parts.count == 2 ? parts[1] : nil
        }
    }

    private func update(_ change: (inout DiscordAlertSettings) -> Void) {
        var next = settings
        change(&next)
        if next.enabled, next.secretId == nil, let first = webhooks.first, let event = first.events.first {
            next.secretId = first.secretId
            next.event = event
        }
        settings = next
        guard !frozen else { return }
        do {
            try next.save(to: path)
            problem = nil
        } catch {
            problem = "Could not save: \(error)"
        }
    }

    /// Seals the webhook like any Discord secret (tier C, so alerts never wait for Touch ID), after Touch ID.
    func add(url: String) {
        guard !frozen, !busy else { return }
        busy = true
        problem = nil
        status = nil
        let program = Bundle.main.executablePath ?? CommandLine.arguments[0]
        Task.detached { [weak self] in
            var problem: String?
            do {
                let value = String(decoding: try JSONSerialization.data(withJSONObject: [Self.newEvent: url]), as: UTF8.self)
                _ = try DiscordPolicy.normalizeValue(value)
                try TouchID.confirm("send Keyling's alerts to a new Discord webhook")
                try SecretOps.add(id: Self.newSecretId, program: program, envVar: nil, windowMinutes: 0, expires: nil, renewURL: nil,
                                  value: value, options: ProfileOptions(profile: ProxyProfile.discord.name, tier: .c))
            } catch {
                problem = "Not added: \(error)"
            }
            await self?.added(problem)
        }
    }

    private func added(_ problem: String?) {
        busy = false
        self.problem = problem
        reload()
        if problem == nil { choose(Self.newSecretId + "/" + Self.newEvent) }
    }

    func sendTest() {
        guard !frozen, !busy else { return }
        busy = true
        problem = nil
        status = nil
        let settings = settings
        Task.detached { [weak self] in
            var problem: String?
            do {
                try DiscordAlertPoster.post(AlertText.test(mac: AlertCenter.macName), settings: settings)
            } catch {
                problem = "Not sent: \(error)"
            }
            await self?.sent(problem)
        }
    }

    private func sent(_ problem: String?) {
        busy = false
        self.problem = problem
        status = problem == nil ? "Sent. Check your Discord channel." : nil
    }
}

/// Keyling > Settings > Alerts.
struct DiscordAlertsSettings: View {
    @ObservedObject var model: DiscordAlertsModel
    @State private var adding = false
    @State private var url = ""

    var body: some View {
        Form {
            Section {
                Toggle("Tell me on Discord when an agent is stuck", isOn: Binding(get: { model.settings.enabled }, set: { model.setEnabled($0) }))
                    .disabled(model.webhooks.isEmpty)
                Picker("After", selection: Binding(get: { model.settings.minutes }, set: { model.setMinutes($0) })) {
                    ForEach(DiscordAlertSettings.minuteChoices, id: \.self) { Text("\($0) min").tag($0) }
                }
                .disabled(!model.settings.enabled)
            } footer: {
                Text("Keyling posts when an agent has waited that long for you (GitHub locked, Touch ID, a delete to approve) "
                    + "and you are away: the screen is locked or the Mac had no input for that long. At most one message every 5 minutes.")
            }
            Section {
                if model.webhooks.isEmpty {
                    Text("No Discord webhook yet. Add one for a private channel only you can read.").foregroundStyle(.secondary)
                } else {
                    Picker("Webhook", selection: Binding(get: { model.choice }, set: { model.choose($0) })) {
                        ForEach(model.choices, id: \.tag) { Text($0.label).tag(Optional($0.tag)) }
                    }
                }
                if adding {
                    SecureField("https://discord.com/api/webhooks/…", text: $url)
                    HStack {
                        Spacer()
                        Button("Cancel") { finishAdding() }
                        Button("Add with Touch ID") { addWebhook() }
                            .keyboardShortcut(.defaultAction)
                            .disabled(url.isEmpty || model.busy)
                    }
                } else {
                    HStack {
                        Button("Add a webhook…") { adding = true }
                            .disabled(model.busy)
                        Spacer()
                        Button("Send test message") { model.sendTest() }
                            .disabled(model.choice == nil || model.busy)
                    }
                }
                if let status = model.status {
                    Text(status).foregroundStyle(.secondary).font(.callout)
                }
                if let problem = model.problem {
                    Text(problem).foregroundStyle(.red).font(.callout)
                }
            } header: {
                Text("Where alerts go")
            } footer: {
                Text("The webhook link stays sealed in Keyling. Agents can't read it, and they reach it only through "
                    + "keyling notify: a few short messages an hour, without links. Pick a private channel only you can read.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { model.reload() }
    }

    private func addWebhook() {
        model.add(url: url.trimmingCharacters(in: .whitespacesAndNewlines))
        finishAdding()
    }

    private func finishAdding() {
        url = ""
        adding = false
    }
}
