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
            } else {
                names.append(name(of: p))
            }
            current = parent(of: p)
        }
        let label = names.isEmpty ? "unknown" : names.prefix(5).joined(separator: " ← ")
        return CallerInfo(callerClass: callerClass, label: PromptText.clean(label, cap: 120))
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

    static func isClaudeCode(pid: pid_t) -> Bool {
        var code: SecCode?
        var requirement: SecRequirement?
        let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(claudeRequirement as CFString, [], &requirement) == errSecSuccess, let requirement
        else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}
