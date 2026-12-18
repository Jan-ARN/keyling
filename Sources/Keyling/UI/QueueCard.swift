import SwiftUI

/// GitHub actions agents left for the user while they were away, newest first: what, where, who
/// asked and when, with Approve and Reject each. Approve all sits on the card that lists them all,
/// and asks one Touch ID that names every action again. Results stay for the day.
struct QueueCard: View {
    let entries: [QueueEntry]
    /// The queue as the file has it after each Approve or Reject, so the row changes at once.
    var onChange: ([QueueEntry]) -> Void = { _ in }
    @State private var running: Set<Int> = []
    @State private var problem: String?
    @State private var outcome = LivingField.Mood.locked

    private var waiting: [QueueEntry] { entries.filter(\.isWaiting) }

    /// Calm while actions wait, gathering while they run, a green bloom when they went through.
    private var mood: LivingField.Mood { running.isEmpty ? outcome : .working }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Eyebrow(text: waiting.isEmpty ? "GitHub queue" : "Waiting for you")
                    Spacer(minLength: 8)
                    if waiting.count > 1 {
                        Button { run(approve: true, waiting.map(\.id)) } label: { Label("Approve all \(waiting.count)", systemImage: "checkmark") }
                            .buttonStyle(.soft(Theme.accent))
                            .disabled(!running.isEmpty)
                            .help("One Touch ID for every action listed here")
                    }
                }
                Text(waiting.isEmpty ? "Nothing waits. What ran or was rejected stays here for a day."
                    : "Agents asked for these while you were away. Nothing has happened yet; approving runs them with one Touch ID.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 12)
            .padding(.leading, 12)
            .padding(.trailing, 64)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
            .padding(4)
            VStack(alignment: .leading, spacing: 10) {
                VStack(spacing: 0) {
                    ForEach(Array(entries.reversed().enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { RowDivider() }
                        QueueRow(entry: entry, isRunning: running.contains(entry.id), isIdle: running.isEmpty,
                                 onApprove: { run(approve: true, [entry.id]) }, onReject: { run(approve: false, [entry.id]) })
                    }
                }
                if let problem {
                    Text(problem)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding([.horizontal, .bottom], 16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func run(approve: Bool, _ ids: [Int]) {
        running = Set(ids)
        problem = nil
        DispatchQueue.global(qos: .userInitiated).async {
            var failure: String?
            var allDone = false
            do {
                if approve {
                    let ran = try Agent.approveQueued(ids)
                    allDone = !ran.isEmpty && ran.allSatisfy { $0.outcome?.kind == .done }
                } else {
                    try Agent.rejectQueued(ids)
                }
            } catch {
                failure = ExitKind.message(for: error)
            }
            let latest = QueueFile.load().entries
            DispatchQueue.main.async {
                onChange(latest)
                running = []
                problem = failure
                outcome = failure != nil ? .failure : !approve ? .locked : allDone ? .success : .failure
            }
        }
    }
}

private struct QueueRow: View {
    let entry: QueueEntry
    let isRunning: Bool
    let isIdle: Bool
    let onApprove: () -> Void
    let onReject: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Stage: Hashable { case waiting, running, finished(QueueEntry.Outcome.Kind?) }

    private var stage: Stage { entry.isWaiting ? (isRunning ? .running : .waiting) : .finished(entry.outcome?.kind) }

    private var checkmarkArrives: AnyTransition {
        (reduceMotion ? AnyTransition.opacity : .scale(scale: 0.4).combined(with: .opacity)).animation(Motion.pop)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: entry.intent.symbolName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(entry.isWaiting ? Theme.accent : Theme.faint)
                .frame(width: 20)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text("#\(entry.id)  \(entry.intent.summary)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(entry.isWaiting ? Theme.text : Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if let text = entry.intent.text {
                    Text("\u{201C}\(text)\u{201D}")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(2)
                }
                Text("asked by \(QueueText.asked(entry))")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.faint)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if stage == .finished(.done) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.ok)
                        .transition(checkmarkArrives)
                }
                switch stage {
                case .running:
                    ProgressView().controlSize(.small)
                        .transition(.arrive)
                case .waiting:
                    HStack(spacing: 6) {
                        Button("Reject", action: onReject).buttonStyle(.soft)
                        Button("Approve", action: onApprove).buttonStyle(.soft(Theme.accent))
                    }
                    .disabled(!isIdle)
                    .fixedSize()
                    .transition(.arrive)
                case .finished(let kind):
                    Text(QueueText.state(entry))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(kind == .done ? Theme.ok : kind == .rejected ? Theme.muted : Theme.warning)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.arrive)
                }
            }
            .frame(maxWidth: 240, alignment: .trailing)
        }
        .padding(.vertical, 9)
        .animation(Motion.change, value: stage)
    }
}

extension GitHubIntent {
    /// The SF Symbol the queue card and the menu bar menu show for it.
    var symbolName: String {
        switch self {
        case .openPullRequest: "arrow.triangle.pull"
        case .merge: "arrow.triangle.merge"
        case .review: "checkmark.seal"
        case .dispatch: "play.circle"
        case .comment: "text.bubble"
        }
    }
}
