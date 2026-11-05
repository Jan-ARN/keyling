import SwiftUI

/// The proxy's side of a secret in the app: whether the window is open, and the last requests
/// gh made through it (from proxy.log: method, path, status and the rule that decided).
struct ProxyActivity: View {
    let secret: SecretOps.Info

    var body: some View {
        TimelineView(.periodic(from: .now, by: 3)) { _ in
            let lines = ProxyLog.tail(12).reversed().map { $0 }
            // Asked again on every tick, so the row follows unlocks, locks and idle timeouts.
            let open = Agent.unlockedWindows()[secret.id] != nil
            FormSection("Recent requests",
                        footer: "gh only holds a stand-in token; Dev Login adds the real one per request. Full log: \(ProxyLog.path)") {
                FormRow("Window") {
                    Text(open ? "Open: requests go through" : "Closed: the next request asks for Touch ID")
                        .foregroundStyle(.secondary)
                }
                if lines.isEmpty {
                    RowDivider()
                    FormRow("Log") { Text("No requests yet").foregroundStyle(.tertiary) }
                }
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    RowDivider()
                    Text(line)
                        .font(.caption.monospaced())
                        .foregroundStyle(line.contains("  403  ") || line.contains("  421  ") ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                }
            }
        }
    }
}
