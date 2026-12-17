import AppKit
import SwiftUI

/// How the delete-guard alert looks: a red shield instead of the app icon, a living field in alert,
/// who asks, and each path with what would go with it. Neutral and red only; the accent means
/// "open", never "go ahead". The buttons, their keys and the timeout stay with `DeleteGuard.popup`
/// and `showPopup`; `dress` only lets the field answer a press before the alert closes.
enum DeleteGuardPopup {
    static let width: CGFloat = 380
    static let fieldHeight: CGFloat = 80
    /// How long the field shows the answer before the alert closes.
    static let reaction: TimeInterval = 0.35
    /// For render tests: the field drawn at this fixed moment instead of on a timeline.
    nonisolated(unsafe) static var still: TimeInterval?

    /// Call after the buttons are added.
    static func dress(_ alert: NSAlert, ask: DeleteGuard.Ask) {
        alert.icon = shield
        let answer = DeleteGuardAnswer(window: alert.window)
        for button in alert.buttons {
            button.target = answer
            button.action = #selector(DeleteGuardAnswer.press(_:))
        }
        // The hosting view keeps `answer` alive: a button's target is weak.
        let host = NSHostingView(rootView: DeleteGuardDetails(ask: ask, answer: answer))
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

/// Ends the alert with the code its own buttons would, after the field has shown the answer:
/// working for Approve, calm for the refusal. The first press counts; any later one is ignored.
final class DeleteGuardAnswer: NSObject, ObservableObject {
    @Published var mood: LivingField.Mood = .locked
    private weak var window: NSWindow?
    private var decided = false

    init(window: NSWindow) {
        self.window = window
    }

    @objc func press(_ button: NSButton) {
        guard !decided else { return }
        decided = true
        let code: NSApplication.ModalResponse = button.tag == NSApplication.ModalResponse.alertSecondButtonReturn.rawValue
            ? .alertSecondButtonReturn : .alertFirstButtonReturn
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            NSApp.stopModal(withCode: code)
            return
        }
        mood = code == .alertSecondButtonReturn ? .working : .locked
        let timer = Timer(timeInterval: DeleteGuardPopup.reaction, repeats: false) { [weak self] _ in
            // After the 110 s timeout aborted it, there is no modal left to stop.
            guard let window = self?.window, NSApp.modalWindow === window else { return }
            NSApp.stopModal(withCode: code)
            // stopModal outside an event ends the modal loop only once the next event arrives.
            if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                NSApp.postEvent(wake, atStart: true)
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
    }
}

struct DeleteGuardDetails: View {
    let ask: DeleteGuard.Ask
    @ObservedObject var answer: DeleteGuardAnswer

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            field
            if let asker = ask.asker {
                Label {
                    Text("Asked by \(Text(asker).foregroundStyle(Theme.text))").foregroundStyle(Theme.muted)
                } icon: {
                    Image(systemName: "terminal").foregroundStyle(Theme.muted)
                }
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            }
            if !ask.items.isEmpty {
                list
            } else if ask.closing.isEmpty {
                Text(ask.body)
                    .font(.callout)
                    .foregroundStyle(Theme.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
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

    private var field: some View {
        LivingField(mood: DeleteGuardPopup.still == nil ? answer.mood : .alert, lens: UnitPoint(x: 0.5, y: 0.5),
                    lensHeight: 56, still: DeleteGuardPopup.still)
            .frame(width: DeleteGuardPopup.width, height: DeleteGuardPopup.fieldHeight)
            .background(Theme.background)
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Theme.stroke, lineWidth: 0.5)
            }
            // Opens calm and turns to alert, so the rose shockwave runs once as the popup appears.
            .onAppear { if answer.mood == .locked { answer.mood = .alert } }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(ask.items.enumerated()), id: \.offset) { index, item in
                if index > 0 { Divider().overlay(Theme.stroke) }
                DeleteGuardItem(item: item, compact: ask.items.count > 2)
            }
            if let more = ask.more {
                Divider().overlay(Theme.stroke)
                Text(more)
                    .font(.callout)
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(ask.items.contains(where: \.isSerious) ? Theme.warning.opacity(0.45) : Theme.strokeStrong, lineWidth: 1)
        }
    }
}

private extension DeleteGuard.Item {
    var isSerious: Bool { warning != nil || !risks.isEmpty }
}

private struct DeleteGuardItem: View {
    let item: DeleteGuard.Item
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 6) {
            if let warning = item.warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(item.path)
                .font(.system(compact ? .footnote : .callout, design: .monospaced).weight(.semibold))
                .foregroundStyle(Theme.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Text(item.heading)
                .font(.caption)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            if !item.facts.isEmpty || !item.risks.isEmpty {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(item.facts, id: \.self) { fact in chip(fact, red: false) }
                    ForEach(item.risks, id: \.self) { risk in chip(risk, red: true) }
                }
                .padding(.top, 2)
            }
            if !item.risks.isEmpty {
                Text("That work exists only on this Mac.")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.warning)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, compact ? 8 : 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .leading) {
            if item.isSerious {
                Theme.warning.frame(width: 3).padding(.vertical, 8)
            }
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
