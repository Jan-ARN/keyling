import SwiftUI

/// The last requests this one secret's proxy handled, from proxy.log: when, what, the result and
/// the rule that decided. Repeats in a row fold into one line ("POST /graphql ×12").
struct RecentRequests: View {
    let secret: SecretOps.Info
    @State private var windowVisible = true

    var body: some View {
        // Reading the log every few seconds is for someone looking: it stops while the window is hidden.
        TimelineView(.animation(minimumInterval: 3, paused: !windowVisible)) { context in
            let digest = ProxyLogDigest.runs(lines: ProxyLog.tail(600), secretID: secret.id, limit: 10)
            FormSection("Recent requests", symbol: "arrow.left.arrow.right",
                        footer: footer(untagged: digest.untagged, empty: digest.runs.isEmpty)) {
                if digest.runs.isEmpty {
                    Text("Nothing yet. Requests show up here as \(secret.programName) makes them.")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .padding(14)
                }
                ForEach(digest.runs) { run in
                    if run.id > 0 { RowDivider() }
                    RequestRow(run: run, now: context.date)
                }
            }
        }
        .background { WindowVisibility { windowVisible = $0 } }
    }

    private func footer(untagged: Int, empty: Bool) -> String {
        var text = "\(secret.programName) only holds a stand-in; Keyling adds the real credential per request."
        if untagged > 0, empty {
            text += " Older log lines don't say which secret they were for, so they aren't shown here."
        }
        return text
    }
}

private struct RequestRow: View {
    let run: ProxyLogRun
    let now: Date

    private var entry: ProxyLogEntry { run.entry }

    var body: some View {
        HStack(spacing: 10) {
            Text(age)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 36, alignment: .trailing)
            Text(entry.method)
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(entry.method == "GET" || entry.method == "HEAD" ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.accent))
                .frame(width: 48, alignment: .leading)
            HStack(spacing: 6) {
                Text(entry.path)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                if run.count > 1 {
                    Text("×\(run.count)")
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundStyle(Theme.accent)
                }
            }
            // The path matters more than the rule's name: a long path takes the rule's room first.
            .layoutPriority(1)
            Spacer(minLength: 0)
            Text(entry.rule)
                .font(.caption.monospaced())
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .frame(maxWidth: 130, alignment: .trailing)
            ResultPill(status: entry.status, refused: entry.refused)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .help("\(entry.method) \(entry.path) → \(entry.status), rule \(entry.rule), by \(entry.caller == "claude-code" ? "Claude Code" : entry.caller)")
    }

    private var age: String {
        let s = max(Int(now.timeIntervalSince(entry.date)), 0)
        if s < 60 { return "now" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86_400 { return "\(s / 3600)h" }
        return "\(s / 86_400)d"
    }
}

/// `200` quietly, `403` loudly.
private struct ResultPill: View {
    let status: Int
    let refused: Bool

    var body: some View {
        Text(status == 0 ? "—" : "\(status)")
            .font(.caption.monospacedDigit().weight(.semibold))
            .foregroundStyle(refused ? Theme.warning : .secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background((refused ? Theme.warning : Color.secondary).opacity(0.14), in: Capsule())
            .frame(width: 44, alignment: .trailing)
    }
}
