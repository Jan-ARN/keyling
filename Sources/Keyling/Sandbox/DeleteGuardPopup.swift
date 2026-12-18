import AppKit
import LocalAuthentication
import SwiftUI

/// The delete guard's question as a Keyling panel: the living field fills it, the keyhole sits at the
/// top, and below it the title, who asks, what would go, the chained command, the timeout and the
/// buttons. Don't Delete is the bright default; the accent never means "go ahead", so Approve… is a
/// quiet button with no key.
///
/// The NSAlert's safety, rebuilt by hand: Return and Esc refuse, no key approves, the first answer
/// counts, the timeout and any close refuse. `run` ends with the codes the stock alert gave.
enum DeleteGuardPopup {
    static let width: CGFloat = 420
    static let bandHeight: CGFloat = 146
    static let lens = CGPoint(x: 210, y: 82)
    static let lensUnit: CGFloat = 64
    /// After a Touch ID in the keyhole, how long the green bloom shows before the panel closes.
    static let bloomHold: TimeInterval = 0.9
    /// After a failed Touch ID, how long the reason stays readable before the panel closes.
    static let failureHold: TimeInterval = 1.2
    static let touchIDTimeout: TimeInterval = 60
}

/// Return, Enter and Esc all mean the refusing button; no key approves. Every other key does nothing.
enum DeletePanelKeys {
    static let refusing: Set<UInt16> = [36, 76, 53]

    static func answer(forKeyCode code: UInt16) -> DeleteGuardSession.Choice? {
        refusing.contains(code) ? .refuse : nil
    }
}

/// Where the delete's Touch ID is asked: the macOS sensor in the panel's keyhole, or the system sheet
/// once the panel has gone. The keyhole needs biometrics (LAAuthenticationView takes only
/// `.deviceOwnerAuthenticationWithBiometrics`) and a panel that is key, so the finger approves what
/// the user sees. No sensor, a closed lid or a policy that wants the password: the sheet.
enum DeleteTouchIDRoute: Equatable {
    case keyhole, systemSheet

    static func choose(hasBiometrics: Bool, panelIsKey: Bool) -> DeleteTouchIDRoute {
        hasBiometrics && panelIsKey ? .keyhole : .systemSheet
    }

    /// Only a finger macOS rejected refuses. Don't Delete and Esc leave `.authenticating` before the
    /// keyhole's callback runs, so any other error came from macOS: in the CLI hook it has cancelled
    /// the keyhole before the finger was read. The sheet still needs Touch ID or the
    /// password, so asking there again approves nothing on its own.
    static func asksInSheet(afterKeyholeError code: LAError.Code?) -> Bool {
        code != .authenticationFailed
    }
}

final class DeleteGuardPanelModel: ObservableObject {
    enum Phase: Equatable {
        case asking, authenticating, approved, failed(String)
    }

    @Published var phase = Phase.asking
    @Published var presence = PopupPresence.hidden
    @Published var mood = LivingField.Mood.locked
    /// How far the field has gathered into the keyhole while Touch ID waits.
    @Published var progress = 0.0
    @Published var pressed: DeleteGuardSession.Choice?
    @Published var countdownStart = Date()
    /// 1 in use; the capture runs the mockup's Timeout scene ten times as fast.
    var countdownSpeed = 1.0
}

/// The borderless, clear window a field popup draws in. It floats at the modal-panel level on every
/// Space, is kept out of screen sharing and cannot be dragged aside.
class FieldPopupPanel: NSPanel {
    init(content: NSView) {
        let size = content.fittingSize
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        level = .modalPanel
        sharingType = .none
        hidesOnDeactivate = false
        isMovable = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = content
        setContentSize(size)
    }

    override var canBecomeKey: Bool { true }
}

final class DeleteGuardPanel: FieldPopupPanel {
    var onKey: ((UInt16) -> Void)?

    override func keyDown(with event: NSEvent) { onKey?(event.keyCode) }
    override func cancelOperation(_ sender: Any?) { onKey?(53) }
    // Return reaches a panel as a key equivalent before keyDown; no key may reach the content.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        onKey?(event.keyCode)
        return true
    }
}

/// One delete question, on the main thread, from showing the panel to the answer.
@MainActor
final class DeleteGuardSession {
    enum Choice: Equatable { case refuse, approve }

    enum TouchIDResult: Equatable {
        /// Nothing was asked in the panel: the caller asks with the system sheet.
        case notAsked
        case confirmed
        case failed(String)
    }

    struct Result: Equatable {
        var response: NSApplication.ModalResponse
        var touchID: TouchIDResult
    }

    let ask: DeleteGuard.Ask
    let model = DeleteGuardPanelModel()
    let panel: DeleteGuardPanel
    /// With a reason, Approve asks for Touch ID in the keyhole when it can.
    private let touchIDReason: String?
    private let host: NSHostingView<DeleteGuardPanelView>
    private var decided = false
    private var finished = false
    private var touchID = TouchIDResult.notAsked
    private var context: LAContext?
    private var timers: [Timer] = []
    private var observers: [NSObjectProtocol] = []

    init(ask: DeleteGuard.Ask, touchIDReason: String? = nil) {
        self.ask = ask
        self.touchIDReason = touchIDReason
        let relay = PressRelay()
        host = NSHostingView(rootView: DeleteGuardPanelView(ask: ask, model: model, sensor: nil, press: relay.press))
        panel = DeleteGuardPanel(content: host)
        // Sized once: measuring the whole panel again on every change cost a core while anything moved.
        host.sizingOptions = []
        relay.target = self
        panel.onKey = { [weak self] in self?.handleKey($0) }
    }

    /// The view is made before the session exists; presses reach the session through this.
    private final class PressRelay {
        weak var target: DeleteGuardSession?
        func press(_ choice: Choice) { MainActor.assumeIsolated { target?.press(choice) } }
    }

    var buttonTitles: [String] { [ask.refuse, "Approve…"] }

    /// Shows the panel and runs it modally until an answer, the timeout (`.abort`) or a close.
    func run(timeout: TimeInterval = DeleteGuard.popupTimeout) -> Result {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        show()
        app.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        schedule(after: timeout) { [weak self] in self?.timeOut() }
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.press(.refuse) }
        })
        let response = app.runModal(for: panel)
        cleanUp()
        return Result(response: response, touchID: touchID)
    }

    /// Centres the panel and fades it up.
    func show() {
        panel.center()
        panel.orderFrontRegardless()
        model.countdownStart = Date()
        DispatchQueue.main.async { [model] in model.presence = .shown }
    }

    func handleKey(_ code: UInt16) {
        guard DeletePanelKeys.answer(forKeyCode: code) == .refuse else { return }
        press(.refuse)
    }

    /// The first press counts. During Touch ID in the keyhole the refusal is still there to press.
    func press(_ choice: Choice) {
        if model.phase == .authenticating, choice == .refuse {
            context?.invalidate()
            touchID = .notAsked
            model.phase = .asking
            close(.alertFirstButtonReturn, calm: true)
            return
        }
        guard !decided else { return }
        decided = true
        flash(choice)
        switch choice {
        case .refuse:
            close(.alertFirstButtonReturn, calm: true)
        case .approve:
            let hasBiometrics = touchIDReason != nil && LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
            if DeleteTouchIDRoute.choose(hasBiometrics: hasBiometrics, panelIsKey: panel.isKeyWindow) == .keyhole {
                authenticate()
            } else {
                close(.alertSecondButtonReturn, calm: false)
            }
        }
    }

    private func timeOut() {
        guard !decided, !finished else { return }
        decided = true
        model.mood = .locked
        fadeOut(calm: true) { NSApp.abortModal() }
    }

    private func authenticate() {
        invalidateTimers()
        let context = LAContext()
        context.localizedCancelTitle = ask.refuse
        self.context = context
        host.rootView = DeleteGuardPanelView(ask: ask, model: model, sensor: context, press: host.rootView.press)
        model.phase = .authenticating
        model.progress = 0
        model.mood = .working
        for i in 1...6 {
            schedule(after: 0.3 * Double(i)) { [model] in model.progress = Double(i) / 8 }
        }
        watchFocus()
        schedule(after: DeleteGuardPopup.touchIDTimeout) { [weak self] in
            self?.fail("nobody approved within \(Int(DeleteGuardPopup.touchIDTimeout)) s")
        }
        // The sensor view must be in the window before its context evaluates.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, model.phase == .authenticating else { return }
            context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: touchIDReason ?? "") { @Sendable [weak self] ok, error in
                let reason = error?.localizedDescription
                let code = (error as? LAError)?.code
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.model.phase == .authenticating else { return }
                        if ok {
                            self.approved()
                        } else if DeleteTouchIDRoute.asksInSheet(afterKeyholeError: code) {
                            self.askInSheet()
                        } else {
                            self.fail(reason.map { "Touch ID was not confirmed (\($0))" } ?? "Touch ID was not confirmed")
                        }
                    }
                }
            }
        }
    }

    private func approved() {
        invalidateTimers()
        touchID = .confirmed
        model.phase = .approved
        model.mood = .success
        schedule(after: DeleteGuardPopup.bloomHold) { [weak self] in self?.close(.alertSecondButtonReturn, calm: false) }
    }

    /// Leaves `.authenticating` first: the sheet takes focus, and the focus watch would fail the delete.
    private func askInSheet() {
        invalidateTimers()
        touchID = .notAsked
        model.phase = .asking
        close(.alertSecondButtonReturn, calm: false)
    }

    private func fail(_ why: String) {
        guard model.phase == .authenticating else { return }
        invalidateTimers()
        context?.invalidate()
        touchID = .failed(why)
        model.phase = .failed(why)
        model.mood = .failure
        schedule(after: DeleteGuardPopup.failureHold) { [weak self] in self?.close(.alertSecondButtonReturn, calm: true) }
    }

    /// Fails closed: a panel that lost focus or was covered may no longer show what the finger approves.
    private func watchFocus() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.fail("Touch ID was not confirmed (the panel lost focus)") }
        })
        observers.append(center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.panel.occlusionState.contains(.visible) else { return }
                self.fail("Touch ID was not confirmed (the panel was covered)")
            }
        })
    }

    private func flash(_ choice: Choice) {
        model.pressed = choice
        schedule(after: 0.22) { [model] in model.pressed = nil }
    }

    /// Plays the close, then ends the modal loop with `code`: the hook exits right after, and the
    /// fade would die with it.
    private func close(_ code: NSApplication.ModalResponse, calm: Bool) {
        guard !finished else { return }
        invalidateTimers()
        if calm, model.phase == .asking { model.mood = .locked }
        fadeOut(calm: calm) { [weak self] in
            guard let self, NSApp.modalWindow === panel else { return }
            NSApp.stopModal(withCode: code)
            // stopModal outside an event ends the modal loop only once the next event arrives.
            if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                NSApp.postEvent(wake, atStart: true)
            }
        }
    }

    private func fadeOut(calm: Bool, then end: @escaping @MainActor () -> Void) {
        finished = true
        let presence: PopupPresence = calm ? .closingCalm : .closingApproved
        model.presence = presence
        schedule(after: presence.closeDuration, end)
    }

    private func schedule(after delay: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        let timer = Timer(timeInterval: delay, repeats: false) { _ in MainActor.assumeIsolated { action() } }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
        timers.append(timer)
    }

    private func invalidateTimers() {
        timers.forEach { $0.invalidate() }
        timers = []
    }

    private func cleanUp() {
        invalidateTimers()
        context?.invalidate()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        panel.orderOut(nil)
    }
}

struct DeleteGuardPanelView: View {
    let ask: DeleteGuard.Ask
    @ObservedObject var model: DeleteGuardPanelModel
    var sensor: LAContext?
    let press: (DeleteGuardSession.Choice) -> Void

    @Environment(\.self) private var environment

    private var isRisky: Bool { ask.items.contains { !$0.risks.isEmpty } }
    private var isDimmed: Bool { model.phase != .asking }

    var body: some View {
        FieldPopup(width: DeleteGuardPopup.width, bandHeight: DeleteGuardPopup.bandHeight, lens: DeleteGuardPopup.lens,
                   s: DeleteGuardPopup.lensUnit, mood: model.mood, progress: model.progress, risky: isRisky,
                   presence: model.presence, print: print, sensor: sensor) {
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    Text(ask.title)
                        .font(.system(size: 17, weight: .semibold))
                        .tracking(-0.17)
                        .foregroundStyle(FieldPopupStyle.text)
                        .cssLineHeight(17, weight: .semibold, 1.3)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 6)
                    if let asker = ask.asker {
                        AskedBy(icon: .terminal, who: asker)
                            .padding(.bottom, 12)
                    }
                    DeleteGuardContent(ask: ask)
                }
                .opacity(isDimmed ? 0.32 : 1)
                .animation(.easeInOut(duration: 0.4), value: isDimmed)
                timer
                    .padding(.bottom, 12)
                    .opacity(model.phase == .asking ? 1 : 0)
                actions
            }
        }
        // Opens calm and turns to alert, so the rose shockwave leaves the keyhole once as the panel appears.
        .onAppear { if isRisky { model.mood = .alert } }
    }

    private var print: KeyholePrint {
        switch model.phase {
        case .asking: .hidden
        case .authenticating: .waiting
        case .approved: .approved
        case .failed: .failed
        }
    }

    /// In a hosting view of its own: its ticks then lay out only the line, not the panel and the field.
    private var timer: some View {
        SeparateHosting(environment: environment, content: Countdown(start: model.countdownStart, speed: model.countdownSpeed))
            .frame(height: 18)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            switch model.phase {
            case .asking:
                Spacer(minLength: 0)
                FieldPopupButton(title: "Approve…", key: nil, kind: .soft, isPressed: model.pressed == .approve) { press(.approve) }
                FieldPopupButton(title: ask.refuse, key: "⏎", kind: .primary, isPressed: model.pressed == .refuse) { press(.refuse) }
            case .authenticating:
                status("Touch ID to approve the delete", color: FieldPopupStyle.muted)
                Spacer(minLength: 0)
                FieldPopupButton(title: ask.refuse, key: "esc", kind: .soft) { press(.refuse) }
            case .approved:
                status("Allowed", color: FieldPopupStyle.green)
                Spacer(minLength: 0)
            case .failed(let why):
                status(why, color: FieldPopupStyle.rose)
                Spacer(minLength: 0)
            }
        }
    }

    private func status(_ text: String, color: Color) -> some View {
        Text(text).font(.system(size: 12.5, weight: .medium)).foregroundStyle(color).lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Closes by itself in 110 s": the ring drains 0.46 pt a second, so four steps a second look
/// continuous, and nothing animates between them. A plain timer: a periodic TimelineView kept a
/// whole core busy on macOS 27 even with nothing else in the window.
private struct Countdown: View {
    let start: Date
    let speed: Double
    @State private var now = Date()

    var body: some View {
        let left = max(0, DeleteGuard.popupTimeout - now.timeIntervalSince(start) * speed)
        HStack(spacing: 8) {
            CountdownRing(fraction: left / DeleteGuard.popupTimeout)
            Text("Closes by itself in \(Text("\(Int(left.rounded(.up))) s").fontWeight(.semibold).foregroundStyle(FieldPopupStyle.soft)). Nothing happens unless you approve.")
                .font(.system(size: 11.5))
                .monospacedDigit()
                .foregroundStyle(FieldPopupStyle.muted)
                .cssLineHeight(11.5, 1.45)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onReceive(Timer.publish(every: 0.25 / speed, on: .main, in: .common).autoconnect()) { now = $0 }
    }
}

struct AskedBy: View {
    enum Icon { case terminal, person }

    let icon: Icon
    let who: String
    var size: CGFloat = 12.5

    private static let terminal = (try? SVGPath.parse("M6 4h12a3 3 0 0 1 3 3v10a3 3 0 0 1-3 3H6a3 3 0 0 1-3-3V7a3 3 0 0 1 3-3zM7 9l3 3-3 3M13 15h4")) ?? Path()
    private static let person = (try? SVGPath.parse(
        "M21.5 12a9.5 9.5 0 1 1-19 0a9.5 9.5 0 1 1 19 0zM15.2 10a3.2 3.2 0 1 1-6.4 0a3.2 3.2 0 1 1 6.4 0zM6.2 18.6c1.4-2.3 3.4-3.4 5.8-3.4s4.4 1.1 5.8 3.4")) ?? Path()

    var body: some View {
        HStack(alignment: .center, spacing: 7) {
            SVGPath.fit(icon == .terminal ? Self.terminal : Self.person, viewBox: CGRect(x: 0, y: 0, width: 24, height: 24),
                        in: CGRect(x: 0, y: 0, width: 14, height: 14))
                .stroke(FieldPopupStyle.muted, style: StrokeStyle(lineWidth: 1.8 * 14 / 24, lineCap: .round, lineJoin: .round))
                .frame(width: 14, height: 14)
            Text("Asked by \(Text(who).fontWeight(.medium).foregroundStyle(FieldPopupStyle.text))")
                .font(.system(size: size))
                .foregroundStyle(FieldPopupStyle.muted)
                .cssLineHeight(size, 1.45)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The targets, the chained command and the closing line, laid out as the mockup's cards.
private struct DeleteGuardContent: View {
    let ask: DeleteGuard.Ask

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if ask.items.count > 2 {
                compactList
            } else if !ask.items.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(ask.items.enumerated()), id: \.offset) { _, item in DeleteGuardCard(item: item) }
                }
            } else if ask.closing.isEmpty {
                Text(ask.body)
                    .font(.system(size: 13))
                    .foregroundStyle(FieldPopupStyle.text)
                    .cssLineHeight(13, 1.45)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 12)
            }
            ForEach(Array(ask.closing.enumerated()), id: \.offset) { index, line in
                closing(line, isLast: index == ask.closing.count - 1, hasContentAbove: !ask.items.isEmpty || index > 0)
            }
        }
    }

    /// A line with a command after its colon is the chain; the last line is the bold foot. The gaps
    /// are the mockup's collapsed CSS margins.
    @ViewBuilder private func closing(_ line: String, isLast: Bool, hasContentAbove: Bool) -> some View {
        if let newline = line.firstIndex(of: "\n") {
            ChainedCommand(label: String(line[..<newline]), command: String(line[line.index(after: newline)...]))
                .padding(.top, hasContentAbove ? 8 : 0)
        } else if isLast {
            Text(line)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(FieldPopupStyle.text)
                .cssLineHeight(13, weight: .semibold, 1.4)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, hasContentAbove ? 10 : 0)
                .padding(.bottom, 12)
        } else {
            Text(line)
                .font(.system(size: 12.5))
                .foregroundStyle(FieldPopupStyle.muted)
                .cssLineHeight(12.5, 1.45)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, hasContentAbove ? 8 : 0)
        }
    }

    private var compactList: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(ask.items.enumerated()), id: \.offset) { index, item in
                    DeleteGuardRow(item: item)
                        .overlay(alignment: .top) { if index > 0 { FieldPopupStyle.line.frame(height: 1) } }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 2)
            .padding(1)
            .background(FieldPopupStyle.glass, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(FieldPopupStyle.line, lineWidth: 1) }
            if let more = ask.more {
                Text(more)
                    .font(.system(size: 12.5))
                    .foregroundStyle(FieldPopupStyle.muted)
                    .cssLineHeight(12.5, 1.45)
                    .padding(.horizontal, 2)
                    .padding(.top, 8)
            }
        }
    }
}

private extension DeleteGuard.Item {
    var isSerious: Bool { warning != nil || !risks.isEmpty }
}

private struct WarningLine: View {
    let text: String
    let size: CGFloat

    private static let icon = (try? SVGPath.parse("M12 2.5 23 21.5H1zM11 9v6h2V9zm0 8v2h2v-2z")) ?? Path()

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            SVGPath.fit(Self.icon, viewBox: CGRect(x: 0, y: 0, width: 24, height: 24), in: CGRect(x: 0, y: 0, width: 13, height: 13))
                .fill(FieldPopupStyle.rose, style: FillStyle(eoFill: true))
                .frame(width: 13, height: 13)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(FieldPopupStyle.rose)
                .cssLineHeight(size, weight: .semibold, 1.35)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct Chips: View {
    let item: DeleteGuard.Item
    var wraps = true

    var body: some View {
        if wraps {
            FlowLayout(spacing: 5, lineSpacing: 5) { chips }
        } else {
            HStack(spacing: 5) { chips }
        }
    }

    @ViewBuilder private var chips: some View {
        ForEach(item.facts, id: \.self) { chip($0, risk: false) }
        ForEach(item.risks, id: \.self) { chip($0, risk: true) }
    }

    private func chip(_ text: String, risk: Bool) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(risk ? FieldPopupStyle.rose : FieldPopupStyle.text)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(risk ? FieldPopupStyle.rose.opacity(0.14) : Color.white.opacity(0.07), in: Capsule())
    }
}

/// One or two targets: a glass card each.
private struct DeleteGuardCard: View {
    let item: DeleteGuard.Item

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let warning = item.warning {
                WarningLine(text: warning, size: 12.5).padding(.bottom, 5)
            }
            Text(item.heading)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(FieldPopupStyle.text)
                .fixedSize(horizontal: false, vertical: true)
            Text(item.path)
                .font(.system(size: 12, design: .monospaced))
                .tracking(FieldPopupStyle.monoTracking(12))
                .foregroundStyle(FieldPopupStyle.muted)
                .cssLineHeight(12, mono: true, 1.4)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
            if !item.facts.isEmpty || !item.risks.isEmpty {
                Chips(item: item).padding(.top, 8)
            }
            if !item.risks.isEmpty {
                Text("That work exists only on this Mac.")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(FieldPopupStyle.rose)
                    .padding(.top, 7)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .padding(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FieldPopupStyle.glass)
        .overlay(alignment: .leading) {
            // box-shadow: inset 3px 0 0 rose, inside the border.
            if item.isSerious { FieldPopupStyle.rose.frame(width: 3).padding(.vertical, 1).padding(.leading, 1) }
        }
        .clipShape(.rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(item.isSerious ? FieldPopupStyle.rose.opacity(0.4) : FieldPopupStyle.line, lineWidth: 1)
        }
    }
}

/// Three or more targets: one row each in one card, heading and chips on a line, the path below.
private struct DeleteGuardRow: View {
    let item: DeleteGuard.Item

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let warning = item.warning {
                WarningLine(text: warning, size: 11.5)
            }
            HStack(alignment: .center, spacing: 10) {
                Text(item.heading)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(item.isSerious ? FieldPopupStyle.rose : FieldPopupStyle.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Chips(item: item, wraps: false)
            }
            Text(item.path)
                .font(.system(size: 11.5, design: .monospaced))
                .tracking(FieldPopupStyle.monoTracking(11.5))
                .foregroundStyle(FieldPopupStyle.muted)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The whole command, one step per line, broken at `&&` and `;` without changing a character, the
/// `rm` marked. Wrapped at any character with a hanging indent, as `pre-wrap` and `break-all` do.
struct ChainedCommand: View {
    let label: String
    let command: String

    static let fontSize: CGFloat = 12
    static let lineHeight: CGFloat = fontSize * 1.55
    static let ch = 0.602 * fontSize
    /// The box's inner width: 420 − 2 × 18 padding − 2 × 1 border − 2 × 10 padding.
    static let innerWidth: CGFloat = DeleteGuardPopup.width - 36 - 2 - 20

    var body: some View {
        let lines = Self.layout(command, width: Self.innerWidth)
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(FieldPopupStyle.text)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in row(line) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .padding(1)
            .background(Color(red: 8 / 255, green: 9 / 255, blue: 11 / 255).opacity(0.82), in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(FieldPopupStyle.line, lineWidth: 1) }
        }
    }

    private func row(_ line: Line) -> some View {
        line.text
            .font(.system(size: Self.fontSize, design: .monospaced))
            .tracking(FieldPopupStyle.monoTracking(Self.fontSize))
            .lineLimit(1)
            .fixedSize()
            .frame(height: Self.lineHeight)
            .background(alignment: .leading) {
                if let mark = line.mark {
                    // background rose .16 with a 2 px spread of the same, radius 3.
                    RoundedRectangle(cornerRadius: 3)
                        .fill(FieldPopupStyle.rose.opacity(0.16))
                        .frame(width: CGFloat(mark.count) * Self.ch + 4, height: 14.5 + 4)
                        .offset(x: CGFloat(mark.lowerBound) * Self.ch - 2)
                }
            }
            .padding(.leading, line.indent ? 2.2 * Self.ch : 0)
    }

    struct Line {
        var text: Text
        var indent: Bool
        /// The columns of this line that belong to the rm step.
        var mark: Range<Int>?
        var plain: String
    }

    enum Kind { case plain, op, rm }

    /// The mockup's split, `/(\s&&\s|\s*;\s*)/`: a step and the operator after it share a line.
    static func steps(_ command: String) -> [[(String, Kind)]] {
        let ns = command as NSString
        let pattern = try? NSRegularExpression(pattern: #"(\s&&\s|\s*;\s*)"#)
        var steps: [[(String, Kind)]] = []
        var last = 0
        for match in pattern?.matches(in: command, range: NSRange(location: 0, length: ns.length)) ?? [] {
            let part = ns.substring(with: NSRange(location: last, length: match.range.location - last))
            steps.append([(part, isRm(part) ? .rm : .plain), (ns.substring(with: match.range), .op)])
            last = match.range.location + match.range.length
        }
        let rest = ns.substring(from: last)
        steps.append([(rest, isRm(rest) ? .rm : .plain)])
        return steps
    }

    private static func isRm(_ part: String) -> Bool { part.range(of: #"^\s*rm\s"#, options: .regularExpression) != nil }

    /// Each step's characters filled greedily into lines: the first line the full width, the rest
    /// 2.2 ch narrower. Spaces at a break hang past the edge, as in `pre-wrap`.
    static func layout(_ command: String, width: CGFloat) -> [Line] {
        let full = max(1, Int(width / ch)), narrow = max(1, Int((width - 2.2 * ch) / ch))
        var out: [Line] = []
        for step in steps(command) {
            let chars = step.flatMap { part in part.0.map { ($0, part.1) } }
            var start = 0, first = true
            while start < chars.count || first {
                var end = min(chars.count, start + (first ? full : narrow))
                while end < chars.count, chars[end].0 == " " { end += 1 }
                var text = AttributedString()
                var mark: Range<Int>?
                for (col, (c, kind)) in chars[start..<end].enumerated() {
                    let color: Color = switch kind {
                    case .plain: Color(red: 185 / 255, green: 191 / 255, blue: 200 / 255)
                    case .op: FieldPopupStyle.faint
                    case .rm: Color(red: 1, green: 208 / 255, blue: 220 / 255)
                    }
                    var piece = AttributedString(String(c))
                    piece.foregroundColor = color
                    text += piece
                    if kind == .rm { mark = (mark?.lowerBound ?? col)..<(col + 1) }
                }
                out.append(Line(text: Text(text), indent: !first, mark: mark, plain: String(chars[start..<end].map(\.0))))
                start = end
                first = false
            }
        }
        return out
    }
}
