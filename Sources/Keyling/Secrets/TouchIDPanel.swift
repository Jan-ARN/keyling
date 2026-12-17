import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import SwiftUI

/// Which UI asks for Touch ID: macOS's own sheet, or Keyling's panel. The panel can only run inside
/// the app while it is in front; anything uncertain gets the system sheet, which works from the
/// background and is the UI macOS vouches for.
enum TouchIDPresenter: Equatable {
    case system, panel

    static let settingKey = "touchIDPanel"

    struct Facts {
        var isEnabled: Bool
        /// The app process with its NSApplication running; never the agent, the CLI or a hook.
        var hostsRunningApp: Bool
        /// The panel needs the main thread while the caller waits for the answer.
        var isOffMainThread: Bool
        var isAppActive: Bool
        var hasBiometrics: Bool
        var policy: LAPolicy
        var isHarness: Bool
    }

    static func choose(_ facts: Facts) -> TouchIDPresenter {
        guard facts.isEnabled, facts.hostsRunningApp, facts.isOffMainThread, facts.isAppActive, facts.hasBiometrics,
              facts.policy == .deviceOwnerAuthenticationWithBiometrics, !facts.isHarness
        else { return .system }
        return .panel
    }

    /// Reads the main thread's facts only inside the app: in the agent the main thread may be busy
    /// and a sync call to it would hang.
    static func current(hasBiometrics: Bool, policy: LAPolicy) -> TouchIDPresenter {
        let isOffMainThread = !Thread.isMainThread
        let inApp = Callers.inApp && isOffMainThread
        let (running, active) = inApp ? DispatchQueue.main.sync { (NSApp?.isRunning == true, NSApp?.isActive == true) } : (false, false)
        return choose(Facts(isEnabled: UserDefaults.standard.bool(forKey: settingKey), hostsRunningApp: Callers.inApp && running,
                            isOffMainThread: isOffMainThread, isAppActive: active, hasBiometrics: hasBiometrics,
                            policy: policy, isHarness: DebugSeams.harness))
    }
}

/// A Touch ID reason split for the panel: "use GitHub · asked by Claude Code · gh pr view". WHAT
/// and the context can carry caller text, " · " included, so it is split only when exactly one part
/// starts with "asked by" and that part comes second; otherwise everything stays in `what`, as the
/// system sheet would show it.
struct PromptParts: Equatable {
    var what: String
    var who: String?
    var context: String?

    init(what: String, who: String? = nil, context: String? = nil) {
        self.what = what
        self.who = who
        self.context = context
    }

    init(_ reason: String) {
        let marker = "asked by "
        let parts = reason.components(separatedBy: PromptText.separator)
        guard parts.count >= 2, parts[1].hasPrefix(marker), parts.filter({ $0.hasPrefix(marker) }).count == 1 else {
            self.init(what: reason)
            return
        }
        let rest = parts.dropFirst(2).joined(separator: PromptText.separator)
        self.init(what: parts[0], who: String(parts[1].dropFirst(marker.count)), context: rest.isEmpty ? nil : rest)
    }
}

enum TouchIDPanelState: Equatable {
    case waiting, approved, refused(String), timedOut

    var mood: LivingField.Mood {
        switch self {
        case .waiting: .working
        case .approved: .success
        case .refused, .timedOut: .failure
        }
    }
}

final class TouchIDPanelModel: ObservableObject {
    @Published var state = TouchIDPanelState.waiting
    @Published var presence = PopupPresence.hidden
    /// How far the field has gathered into the keyhole while it waits: a tenth every 0.3 s, up to 0.8.
    @Published var progress = 0.0
    @Published var showsPrint = false
}

/// Floats above normal and floating windows at the modal-panel level, which is still below system
/// alerts and the lock screen. Kept out of screen sharing; it cannot be dragged aside.
final class TouchIDPanel: FieldPopupPanel {
    enum Outcome {
        case approved
        case refused(CLIError)
        /// The panel never became key and frontmost: nothing was asked, the system sheet should ask.
        case notShown
    }

    /// Shows the panel and waits for Touch ID. Call it off the main thread.
    static func ask(_ reason: String, timeout: TimeInterval) -> Outcome {
        let done = DispatchSemaphore(value: 0)
        let answer = Answer()
        DispatchQueue.main.async {
            TouchIDPanelSession(reason: reason, timeout: timeout) { outcome in
                answer.outcome = outcome
                done.signal()
            }.start()
        }
        // The session times itself out; this only covers a main thread that never ran it.
        guard done.wait(timeout: .now() + timeout + 5) == .success else {
            return .refused(CLIError("nobody confirmed Touch ID within \(Int(timeout)) s", kind: .needsUser))
        }
        return answer.outcome
    }

    private final class Answer: @unchecked Sendable {
        var outcome = Outcome.notShown
    }
}

/// One panel prompt, on the main thread. The first answer wins; everything after it is ignored.
@MainActor
private final class TouchIDPanelSession {
    private let reason: String
    private let timeout: TimeInterval
    private let report: (TouchIDPanel.Outcome) -> Void
    private let context = LAContext()
    private let model = TouchIDPanelModel()
    private var panel: TouchIDPanel?
    private var observers: [NSObjectProtocol] = []
    private var answered = false
    /// Keeps the session alive while AppKit and LocalAuthentication hold only callbacks.
    private var retainSelf: TouchIDPanelSession?

    init(reason: String, timeout: TimeInterval, report: @escaping (TouchIDPanel.Outcome) -> Void) {
        self.reason = reason
        self.timeout = timeout
        self.report = report
    }

    func start() {
        retainSelf = self
        let view = TouchIDPanelView(parts: PromptParts(reason), model: model, sensor: context) { [weak self] in
            self?.refuse(.refused("Denied"), error: CLIError("Touch ID was denied", kind: .needsUser))
        }
        let host = NSHostingView(rootView: view.preferredColorScheme(
            (UserDefaults.standard.string(forKey: AppearanceChoice.key).flatMap(AppearanceChoice.init) ?? .dark).colorScheme))
        let panel = TouchIDPanel(content: host)
        // Sized once, as the delete panel: measuring it again on every frame cost a core.
        host.sizingOptions = []
        self.panel = panel
        panel.center()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [model] in model.presence = .shown }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [model] in model.showsPrint = true }
        for i in 1...8 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3 * Double(i)) { [model] in
                if model.state == .waiting { model.progress = Double(i) / 10 }
            }
        }
        // Activation and key status settle after a turn of the run loop.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
            guard panel.isKeyWindow, NSApp.isActive, panel.occlusionState.contains(.visible) else {
                close(after: 0, calm: true)
                answer(.notShown)
                return
            }
            watchFocus(panel)
            let timedOut = CLIError("nobody confirmed Touch ID within \(Int(timeout)) s", kind: .needsUser)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.refuse(.timedOut, error: timedOut) }
            context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { @Sendable ok, error in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if ok {
                        approve()
                    } else {
                        let text = error.map { "Touch ID was not confirmed (\($0.localizedDescription))" } ?? "Touch ID was denied"
                        refuse(.refused(text), error: CLIError(text, kind: .needsUser))
                    }
                }
            }
        }
    }

    /// Fails closed: a panel that lost focus or was covered may no longer show what the finger approves.
    private func watchFocus(_ panel: TouchIDPanel) {
        let center = NotificationCenter.default
        let lost = CLIError("Touch ID was not confirmed (the Touch ID panel lost focus)", kind: .needsUser)
        observers.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refuse(.refused("Lost focus"), error: lost) }
        })
        observers.append(center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard !panel.occlusionState.contains(.visible) else { return }
                self?.refuse(.refused("Covered by another window"), error: lost)
            }
        })
    }

    private func approve() {
        guard !answered else { return }
        model.state = .approved
        answer(.approved)
        close(after: 0.6, calm: false)
    }

    private func refuse(_ state: TouchIDPanelState, error: CLIError) {
        guard !answered else { return }
        model.state = state
        context.invalidate()
        answer(.refused(error))
        close(after: 1.2, calm: true)
    }

    private func answer(_ outcome: TouchIDPanel.Outcome) {
        guard !answered else { return }
        answered = true
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        report(outcome)
    }

    /// Approved shrinks and fades; anything else only fades, slower. The window goes once it has.
    private func close(after delay: TimeInterval, calm: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
            let presence: PopupPresence = calm ? .closingCalm : .closingApproved
            model.presence = presence
            DispatchQueue.main.asyncAfter(deadline: .now() + (delay == 0 ? 0 : presence.closeDuration)) { [self] in
                panel?.orderOut(nil)
                panel = nil
                retainSelf = nil
            }
        }
    }
}

/// The panel's content: the field with the sensor in the keyhole, what is asked, who asks, Deny.
/// It shows only the reason text, never a secret. `sensor` nil draws the mockup's print (render tests).
struct TouchIDPanelView: View {
    let parts: PromptParts
    @ObservedObject var model: TouchIDPanelModel
    var sensor: LAContext?
    var still: TimeInterval?
    var deny: () -> Void

    static let width: CGFloat = 380
    static let bandHeight: CGFloat = 186
    static let lens = CGPoint(x: 190, y: 106)
    static let lensUnit: CGFloat = 98

    var body: some View {
        FieldPopup(width: Self.width, bandHeight: Self.bandHeight, lens: Self.lens, s: Self.lensUnit, mood: model.state.mood,
                   progress: model.progress, presence: model.presence, print: print, sensor: sensor) {
            VStack(alignment: .leading, spacing: 0) {
                FieldPopupEyebrow(text: "Keyling wants to")
                Text(parts.what)
                    .font(.system(size: 18, weight: .semibold))
                    .tracking(-0.18)
                    .foregroundStyle(FieldPopupStyle.text)
                    .cssLineHeight(18, weight: .semibold, 1.3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                    .padding(.bottom, 8)
                if let who = parts.who {
                    AskedBy(icon: .person, who: who)
                }
                if let context = parts.context {
                    Text(context)
                        .font(.system(size: 12, design: .monospaced))
                        .tracking(FieldPopupStyle.monoTracking(12))
                        .foregroundStyle(FieldPopupStyle.muted)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .cssLineHeight(12, mono: true, 1.45)
                        .padding(.top, parts.who == nil ? 2 : 4)
                }
                HStack(spacing: 8) {
                    status
                    Spacer(minLength: 0)
                    FieldPopupButton(title: "Deny", key: "esc", kind: .soft, isDisabled: model.state != .waiting, action: deny)
                }
                .padding(.top, 12)
                .background {
                    // Esc denies, as the button's key says.
                    Button("", action: deny).keyboardShortcut(.cancelAction).opacity(0).disabled(model.state != .waiting)
                }
            }
        }
    }

    private var print: KeyholePrint {
        switch model.state {
        case .waiting: model.showsPrint ? .waiting : .hidden
        case .approved: .approved
        case .refused, .timedOut: .failed
        }
    }

    private var status: some View {
        let (text, color): (String, Color) = switch model.state {
        case .waiting: ("Touch the sensor to allow", FieldPopupStyle.muted)
        case .approved: ("Allowed", FieldPopupStyle.green)
        case .refused(let reason): (reason, FieldPopupStyle.rose)
        case .timedOut: ("Nobody confirmed in time", FieldPopupStyle.rose)
        }
        return Text(text).font(.system(size: 12.5, weight: .medium)).foregroundStyle(color).lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
