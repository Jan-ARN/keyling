import AppKit
import SwiftUI

/// Hands its content `moving`: true only while the motion can be seen and is wanted. The window
/// is on screen and not covered, it appears active (key, in an active app), and Reduce Motion is
/// off. Ambient motion also stops a few seconds after it starts, and starts again when the window
/// comes back to the front or `restartOn` changes. Give `moving` to a TimelineView's `paused:`,
/// so a paused view keeps its last frame.
///
/// Never wrap a view drawn by ImageRenderer in this: it cannot draw the AppKit probe.
struct MotionGate<Content: View>: View {
    var isAmbient = false
    var restartOn: AnyHashable = 0
    @ViewBuilder let content: (_ moving: Bool) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.assumesWindowVisible) private var assumesWindowVisible
    @State private var windowVisible = true
    @State private var settled = false

    private var inFront: Bool { (windowVisible || assumesWindowVisible) && appearsActive && !reduceMotion }

    var body: some View {
        content(inFront && !settled)
            .background { WindowVisibility { windowVisible = $0 } }
            .task(id: [AnyHashable(inFront), restartOn]) {
                settled = false
                guard inFront, isAmbient else { return }
                do {
                    try await Task.sleep(for: .seconds(8))
                    settled = true
                } catch {}
            }
    }
}

extension EnvironmentValues {
    /// For the idle CPU test: a test runner's windows count as covered, and the test needs to say
    /// when a window is shown.
    @Entry var assumesWindowVisible = false
}

/// Whether the window holding this view is visible at all: not minimized, not fully covered, not
/// hidden with its app.
struct WindowVisibility: NSViewRepresentable {
    let changed: (Bool) -> Void

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.changed = changed
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) { probe.changed = changed }

    final class Probe: NSView {
        var changed: (Bool) -> Void = { _ in }
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { return }
            observer = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                              object: window, queue: .main) { [weak self] _ in self?.report() }
            report()
        }

        private func report() {
            guard let window else { return }
            let visible = window.occlusionState.contains(.visible)
            DispatchQueue.main.async { [changed] in changed(visible) }
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }
}
