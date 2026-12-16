import AppKit
import SwiftUI

/// How the delete-guard alert looks: a red shield instead of the app icon, and under the title each
/// path with what would go with it. Neutral and red only; the accent means "open", never "go ahead".
/// The buttons, their keys and the timeout stay with `DeleteGuard.popup` and `showPopup`.
enum DeleteGuardPopup {
    static let width: CGFloat = 380

    static func dress(_ alert: NSAlert, ask: DeleteGuard.Ask) {
        alert.icon = shield
        guard !ask.items.isEmpty else {
            alert.informativeText = ask.body
            return
        }
        let host = NSHostingView(rootView: DeleteGuardDetails(ask: ask))
        host.frame.size = host.fittingSize
        alert.accessoryView = host
    }

    /// The design's guard glyph: a shield with an exclamation mark, in red on a soft red tile.
    static var shield: NSImage {
        NSImage(size: NSSize(width: 64, height: 64), flipped: true) { rect in
            let red = Palette.resolve(dark: NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua).bad
            let tile = NSBezierPath(roundedRect: rect.insetBy(dx: 2, dy: 2), xRadius: 16, yRadius: 16)
            red.withAlphaComponent(0.14).setFill()
            tile.fill()
            let box = rect.insetBy(dx: 14, dy: 14)
            let glyph = NSBezierPath(cgPath: SVGPath.fit(shieldGlyph, viewBox: CGRect(x: 0, y: 0, width: 24, height: 24), in: box).cgPath)
            glyph.lineWidth = 1.8 * box.width / 24
            glyph.lineJoinStyle = .round
            glyph.lineCapStyle = .round
            red.setStroke()
            glyph.stroke()
            return true
        }
    }

    private static let shieldGlyph = (try? SVGPath.parse("M12 2.5 19.5 5.3v6c0 4.8-3.3 8.3-7.5 10-4.2-1.7-7.5-5.2-7.5-10v-6ZM12 7.5v5.2M12 16h.01")) ?? Path()
}

struct DeleteGuardDetails: View {
    let ask: DeleteGuard.Ask

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(ask.items.enumerated()), id: \.offset) { _, item in
                DeleteGuardItem(item: item, compact: ask.items.count > 2)
            }
            if let more = ask.more {
                Text(more)
                    .font(.callout)
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 4)
            }
            ForEach(Array(ask.closing.enumerated()), id: \.offset) { index, line in
                Text(line)
                    .font(.callout.weight(index == ask.closing.count - 1 ? .semibold : .regular))
                    .foregroundStyle(index == ask.closing.count - 1 ? Theme.text : Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Label("Closes by itself after \(Int(DeleteGuard.popupTimeout)) s. Nothing happens unless you approve.", systemImage: "timer")
                .font(.caption)
                .foregroundStyle(Theme.muted)
        }
        .multilineTextAlignment(.leading)
        .frame(width: DeleteGuardPopup.width, alignment: .leading)
        .padding(.vertical, 4)
    }
}

private struct DeleteGuardItem: View {
    let item: DeleteGuard.Item
    let compact: Bool

    private var serious: Bool { item.warning != nil || !item.risks.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 7) {
            if let warning = item.warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(item.heading)
                .font(.callout.weight(.semibold))
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            Text(item.path)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(Theme.muted)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if !item.facts.isEmpty || !item.risks.isEmpty {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(item.facts, id: \.self) { fact in chip(fact, red: false) }
                    ForEach(item.risks, id: \.self) { risk in chip(risk, red: true) }
                }
            }
            if !item.risks.isEmpty {
                Text("That work exists only on this Mac.")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.warning)
            }
        }
        .padding(compact ? 9 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(serious ? Theme.warning.opacity(0.45) : Theme.strokeStrong, lineWidth: 1)
        }
    }

    private func chip(_ text: String, red: Bool) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .monospacedDigit()
            .foregroundStyle(red ? Theme.warning : Theme.text)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(red ? Theme.warning.opacity(0.14) : Theme.surfaceRaised, in: Capsule())
    }
}
