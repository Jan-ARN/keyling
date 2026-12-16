import Darwin
import Foundation
import Security

/// Who started a process: a readable chain of names for prompts and logs, and whether
/// Claude Code is among its ancestors (by code signature, not by name).
struct CallerInfo: Equatable {
    var callerClass: CallerClass
    /// e.g. "zsh ← Claude Code ← Terminal".
    var label: String
    /// Short form for Touch ID prompts, e.g. "Claude Code" or "Terminal (zsh)"; nil when nothing
    /// above the process could be named (an app opened from the Finder).
    var who: String? = nil
    /// Who counts as one caller for "a new app is using an open unlock": the top app (the nearest
    /// Claude Code, else the outermost ancestor, by pid) plus the immediate program. Built from the
    /// checked chain, never from the label text.
    var group: String = ""
    /// "python3 (started by node ← zsh ← Ghostty)", for that notice.
    var usedBy: String = "unknown"
}

enum Callers {
    static let claudeRequirement =
        "identifier \"com.anthropic.claude-code\" and anchor apple generic and certificate leaf[subject.OU] = \"Q6L2SF6YDW\""

    /// How many ancestors the label names. All `limit` are checked for Claude Code.
    static let shown = 5

    /// Ancestors of `pid`, nearest first, starting with its parent. `pid` itself is checked for a
    /// sandbox: an orphan re-parented to launchd has no ancestors left to check.
    static func describe(pid: pid_t, limit: Int = 8) -> CallerInfo {
        describe(from: parent(of: pid), limit: limit, sandboxed: isSandboxed(pid: pid))
    }

    /// The same, starting at `first` (the parent, read early: the process may exec or exit).
    static func describe(from first: pid_t?, limit: Int = 8, sandboxed: Bool = false) -> CallerInfo {
        var ancestors: [Link] = []
        var pids: [pid_t] = []
        var anySandboxed = sandboxed
        var current = first
        while ancestors.count < limit, let p = current, p > 1 {
            anySandboxed = anySandboxed || isSandboxed(pid: p)
            ancestors.append(isClaudeCode(pid: p) ? .claudeCode : Link(name: name(of: p), verified: satisfies(pid: p, signedRequirement)))
            pids.append(p)
            current = parent(of: p)
        }
        let reachedLaunchd = current.map { $0 <= 1 } ?? false
        var chain: [Link] = []
        for link in ancestors where link.isClaudeCode || chain.count < shown { chain.append(link) }
        let claudePid = zip(ancestors, pids).first { $0.0.isClaudeCode }?.1
        let names = chain.map(\.text)
        let text = names.isEmpty ? "unknown" : names.prefix(shown).joined(separator: " ← ")
        let shownChain = Array(chain.prefix(shown))
        return CallerInfo(callerClass: classify(ancestors, reachedLaunchd: reachedLaunchd, sandboxed: anySandboxed),
                          label: PromptText.clean(text, cap: 120), who: who(shownChain),
                          group: group(chain: shownChain, claudePid: claudePid, outermost: pids.last.map { ($0, name(of: $0)) }),
                          usedBy: usedBy(shownChain))
    }

    /// A person only on evidence: the whole chain up to launchd was seen, a signed terminal or
    /// editor is in it, and nothing in it runs in a sandbox (Keyling's shell sandbox is inherited
    /// and survives re-parenting, so it marks an agent whatever the names say). An orphan, a chain
    /// deeper than the limit or one without a terminal is `.unknown`, which gets the agent rules.
    static func classify(_ ancestors: [Link], reachedLaunchd: Bool, sandboxed: Bool) -> CallerClass {
        if ancestors.contains(where: \.isClaudeCode) { return .claudeCode }
        guard reachedLaunchd, !sandboxed else { return .unknown }
        let hasTerminal = ancestors.contains {
            $0.verified && (WatchRules.terminals.contains($0.name) || WatchRules.editorHelpers.contains($0.name))
        }
        return hasTerminal ? .human : .unknown
    }

    private typealias SandboxCheck = @convention(c) (pid_t, UnsafePointer<CChar>?, Int32) -> Int32
    /// libsystem_sandbox exports it but no public header declares it.
    private static let sandboxCheck: SandboxCheck? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_check")
        .map { unsafeBitCast($0, to: SandboxCheck.self) }

    /// Fails closed: without the call, or for a pid it can't answer about, nobody counts as a person.
    static func isSandboxed(pid: pid_t) -> Bool {
        guard let sandboxCheck else { return true }
        return sandboxCheck(pid, nil, 0) != 0
    }

    /// One Claude Code session or one terminal app is one caller, per immediate program.
    /// Ends in `|routine` when `isRoutine(chain)`: the marker is appended after the verified flag,
    /// so no program name can produce it.
    static func group(chain: [Link], claudePid: pid_t?, outermost: (pid: pid_t, name: String)?) -> String {
        let top = claudePid.map { "claude-code:\($0)" } ?? outermost.map { "\($0.name):\($0.pid)" } ?? "none"
        let immediate = chain.first.map { "\($0.text)/\($0.verified)" } ?? "none"
        return top + "|" + immediate + (isRoutine(chain) ? routineMark : "")
    }

    static let routineMark = "|routine"

    /// Apple's tools that only start the next program and run no code of their own.
    static let execWrappers: Set = ["login", "sudo", "timeout", "env", "nice", "nohup", "time"]

    /// The everyday callers of an open unlock: the signature-checked Claude Code, or a terminal
    /// app, with only Apple-signed shells (and login/sudo) in between. Anything else between
    /// (node, python, an unverified program, npm under Claude Code) is not routine. Names only:
    /// a shell fed by `curl | sh` in a terminal still counts as typed here.
    static func isRoutine(_ chain: [Link]) -> Bool {
        for link in chain {
            if link.isClaudeCode { return true }
            guard link.verified else { return false }
            if WatchRules.shells.contains(link.name) || execWrappers.contains(link.name) { continue }
            return WatchRules.terminals.contains(link.name) || WatchRules.editorHelpers.contains(link.name)
        }
        return false
    }

    static func usedBy(_ chain: [Link]) -> String {
        guard let first = chain.first else { return "unknown" }
        let rest = chain.dropFirst().map(\.text)
        return PromptText.clean(rest.isEmpty ? first.text : "\(first.text) (started by \(rest.joined(separator: " ← ")))", cap: 160)
    }

    /// One ancestor: Claude Code (by signature), or a name with whether Apple's anchor vouches for it.
    struct Link: Equatable {
        var name: String
        var verified: Bool
        var isClaudeCode = false

        static let claudeCode = Link(name: "Claude Code", verified: true, isClaudeCode: true)
        var text: String { isClaudeCode ? "Claude Code" : Callers.label(name, signed: verified) }
    }

    /// The short WHO of a prompt, built from the chain (nearest first), never by splitting the
    /// label text, so a process named "x ← Claude Code" can't pose as Claude Code:
    /// - Claude Code anywhere: "Claude Code", plus "via “x” (unverified)" for an unverified
    ///   program between it and the caller;
    /// - otherwise the outermost program with the nearest one in brackets, "Terminal (zsh)",
    ///   where the nearest unverified program, if any, takes the bracket.
    static func who(_ chain: [Link]) -> String? {
        guard let outer = chain.last else { return nil }
        if let claude = chain.firstIndex(where: \.isClaudeCode) {
            let between = chain[..<claude].first { !$0.verified }
            return "Claude Code" + (between.map { " via \($0.text)" } ?? "")
        }
        let inner = chain.first { !$0.verified } ?? chain[0]
        return inner == outer ? outer.text : "\(outer.text) (\(inner.text))"
    }

    /// The chain above this process, for the CLI's own prompts and log lines.
    static func chain() -> String { describe(pid: getpid()).label }

    /// Set by the app at launch: its prompts are asked from its own window, not by a caller.
    static var inApp = false

    /// WHO for a prompt this process raises itself.
    static func who() -> String? { inApp ? "the app window" : describe(pid: getpid()).who }

    static func parent(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    static func name(of pid: pid_t) -> String {
        var path = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(pid, &path, UInt32(path.count)) > 0 {
            return URL(fileURLWithPath: String(cString: path)).lastPathComponent
        }
        return "pid \(pid)"
    }

    /// Code Apple signed or a developer identity Apple issued (Developer ID, App Store). Only such
    /// a program is shown under its own name; anyone can name an unsigned binary "Terminal".
    static let signedRequirement = "anchor apple generic"

    /// "zsh" for signed code, "“Terminal” (unverified)" otherwise. The words "Claude Code" are
    /// only ever shown for the signature-checked Claude Code.
    static func label(_ name: String, signed: Bool) -> String {
        let name = PromptText.clean(name, cap: 40)
        return signed ? name : "\(PromptText.quoted(name, cap: 40)) (unverified)"
    }

    static func isClaudeCode(pid: pid_t) -> Bool { satisfies(pid: pid, claudeRequirement) }

    static func satisfies(pid: pid_t, _ requirementText: String) -> Bool {
        var code: SecCode?
        var requirement: SecRequirement?
        let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess, let requirement
        else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}
