import Darwin
import Foundation
import Security

/// Who started a process: a readable chain of names for prompts and logs, and whether
/// Claude Code is among its ancestors (by code signature, not by name).
struct CallerInfo: Equatable {
    var callerClass: CallerClass
    /// e.g. "zsh ← Claude Code ← Terminal".
    var label: String
}

enum Callers {
    static let claudeRequirement =
        "identifier \"com.anthropic.claude-code\" and anchor apple generic and certificate leaf[subject.OU] = \"Q6L2SF6YDW\""

    /// How many ancestors the label names. All `limit` are checked for Claude Code.
    static let shown = 5

    /// Ancestors of `pid`, nearest first, starting with its parent.
    static func describe(pid: pid_t, limit: Int = 8) -> CallerInfo {
        var names: [String] = []
        var callerClass = CallerClass.human
        var current = parent(of: pid)
        for _ in 0..<limit {
            guard let p = current, p > 1 else { break }
            if isClaudeCode(pid: p) {
                callerClass = .claudeCode
                names.append("Claude Code")
            } else if names.count < shown {
                names.append(label(name(of: p), signed: satisfies(pid: p, signedRequirement)))
            }
            current = parent(of: p)
        }
        let text = names.isEmpty ? "unknown" : names.prefix(shown).joined(separator: " ← ")
        return CallerInfo(callerClass: callerClass, label: PromptText.clean(text, cap: 120))
    }

    /// The chain above this process, for the CLI's own prompts and log lines.
    static func chain() -> String { describe(pid: getpid()).label }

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
