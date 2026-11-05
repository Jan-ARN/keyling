import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Fake password windows.
///
/// Why a poll and not AXObserver: an observer has to be registered per app, on a run loop, after
/// the app exists. A stealer's `osascript` dialog lives in a brand-new process that draws at once,
/// so the observer would attach too late, and observing every app costs memory and wakeups all
/// day. Instead, every 2 s one CGWindowList call lists on-screen windows with their owner pid (no
/// Screen Recording permission needed for that). Owners are judged once per process. Only windows
/// of suspicious owners are opened with the Accessibility API, so in normal use (Apple, browser
/// and other signed apps on screen) the poll does no Accessibility work at all.
protocol WatchWindowSource {
    /// On-screen windows: (window number, owner pid).
    func windows() -> [(number: Int, pid: Int32)]
    /// Whether a window of this app contains a password field.
    func hasSecureField(pid: Int32) -> Bool
    func bundleID(pid: Int32) -> String?
    var canInspect: Bool { get }
}

struct SystemWindowSource: WatchWindowSource {
    func windows() -> [(number: Int, pid: Int32)] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        return list.compactMap { w in
            guard let number = w[kCGWindowNumber as String] as? Int, let pid = w[kCGWindowOwnerPID as String] as? Int32 else { return nil }
            return (number, pid)
        }
    }

    var canInspect: Bool { AXIsProcessTrusted() }

    func bundleID(pid: Int32) -> String? { NSRunningApplication(processIdentifier: pid)?.bundleIdentifier }

    /// Walks at most 400 elements, 10 deep, with a short timeout so a hung app can't stall Watch.
    func hasSecureField(pid: Int32) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        guard let windows = Self.attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { return false }
        var queue: [(AXUIElement, Int)] = windows.map { ($0, 0) }
        var visited = 0
        while !queue.isEmpty, visited < 400 {
            let (element, depth) = queue.removeFirst()
            visited += 1
            let subrole = Self.attribute(element, kAXSubroleAttribute) as? String
            let role = Self.attribute(element, kAXRoleAttribute) as? String
            if subrole == (kAXSecureTextFieldSubrole as String) || role == "AXSecureTextField" { return true }
            if depth < 10, let children = Self.attribute(element, kAXChildrenAttribute) as? [AXUIElement] {
                queue += children.map { ($0, depth + 1) }
            }
        }
        return false
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
}

final class WatchWindowScanner {
    struct Owner {
        var reason: String?
        var process: WatchProcess
        var subject: WatchSubject
        /// What "That was me" allows: the app by path, or for a script host the exact command.
        var suggestedRule: WatchRule?
    }

    private let windows: WatchWindowSource
    private let processes: WatchProcessSource
    private var owners: [String: Owner] = [:]
    /// Window number → when it was first seen and last opened with Accessibility.
    private var seen: [Int: (first: Date, checked: Date?)] = [:]

    init(windows: WatchWindowSource, processes: WatchProcessSource) {
        self.windows = windows
        self.processes = processes
    }

    /// Returns suspicious owners that now show a password field.
    func scan(now: Date = Date(), table: [WatchProcEntry], chainOf: (WatchProcEntry) -> [WatchProc]) -> [Owner] {
        let current = windows.windows()
        let byPid = Dictionary(table.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        seen = seen.filter { entry in current.contains { $0.number == entry.key } }
        var hits: [Owner] = []
        var checkedPids = Set<Int32>()
        let inspect = windows.canInspect
        for w in current {
            guard let entry = byPid[w.pid] else { continue }
            let owner = judge(entry, chainOf: chainOf)
            var state = seen[w.number] ?? (now, nil)
            defer { seen[w.number] = state }
            guard owner.reason != nil, inspect, !checkedPids.contains(w.pid) else { continue }
            // New windows are checked every poll for 12 s (a field may be drawn late), then every 30 s.
            let young = now.timeIntervalSince(state.first) < 12
            if let last = state.checked, !young, now.timeIntervalSince(last) < 30 { continue }
            state.checked = now
            checkedPids.insert(w.pid)
            if windows.hasSecureField(pid: w.pid) { hits.append(owner) }
        }
        let alive = Set(table.map(\.key))
        owners = owners.filter { alive.contains($0.key) }
        return hits
    }

    /// osascript, System Events and interpreters are shared by every script, so a rule for them names
    /// the exact command; with no arguments to name (a script on stdin) there is no rule at all.
    static func rule(path: String, name: String, bundleID: String?, arguments: [String]) -> WatchRule? {
        let shared = WatchRules.scriptHosts.contains(name) || bundleID.map(WatchRules.scriptHostBundles.contains) == true
            || WatchRules.isInterpreter(name)
        guard shared else { return WatchRule(detector: .passwordPrompts, program: path, note: "app I trust") }
        let text = WatchProcessScanner.argumentText(arguments)
        guard !text.isEmpty else { return nil }
        return WatchRule(detector: .passwordPrompts, program: path, argumentsContain: [text], note: "password box I expected")
    }

    private func judge(_ entry: WatchProcEntry, chainOf: (WatchProcEntry) -> [WatchProc]) -> Owner {
        if let known = owners[entry.key] { return known }
        let path = processes.path(entry.pid) ?? entry.comm
        var me = WatchProc(pid: entry.pid, name: WatchRules.base(path), path: path)
        me.isKeyling = entry.pid == getpid() || processes.isKeyling(entry.pid, path: path)
        let signer = processes.signer(entry.pid)
        let bundle = windows.bundleID(pid: entry.pid)
        // The chain only matters for owners outside an app bundle; skip the signature checks otherwise.
        let chain = me.inAppBundle ? [] : chainOf(entry)
        let reason = WatchRules.suspiciousOwner(me, bundleID: bundle, signer: signer, chain: chain)
        let args = WatchRedact.arguments(processes.arguments(entry.pid) ?? [])
        let owner = Owner(reason: reason,
                          process: WatchProcess(pid: entry.pid, started: entry.started, path: path, arguments: args,
                                                signer: signer.label, chain: chain.prefix(6).map { $0.isClaudeCode ? "Claude Code" : $0.name }),
                          subject: WatchSubject(detector: .passwordPrompts, program: path, arguments: args),
                          suggestedRule: Self.rule(path: path, name: me.name, bundleID: bundle, arguments: args))
        owners[entry.key] = owner
        return owner
    }
}
