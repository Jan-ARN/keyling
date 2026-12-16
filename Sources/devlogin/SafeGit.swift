import Foundation

/// git on the user's repos from outside Claude's sandbox. The agent can write a repo's `.git/config`,
/// and git runs programs named there (fsmonitor, clean filters, hooks), so reads run in the
/// preview's no-write sandbox with those switched off, and the one write (prune) without them.
enum SafeGit {
    static let tool = ["/usr/bin/git", "/opt/homebrew/bin/git"].first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/git"
    static let off = ["-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "core.untrackedCache=false"]
    static let environment = ["PATH": "/usr/bin:/bin", "HOME": "/var/empty", "GIT_CONFIG_NOSYSTEM": "1", "GIT_ATTR_NOSYSTEM": "1",
                              "GIT_NO_REPLACE_OBJECTS": "1"]

    struct Result {
        var status: Int32
        var output: String
    }

    static func run(_ tool: String = tool, _ root: String, _ args: [String], writes: Bool = false) -> Result? {
        let p = Process()
        let git = [tool, "-C", root] + off + args
        if writes {
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = Array(git.dropFirst())
        } else {
            p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
            p.arguments = ["-p", DeleteGuard.sandboxProfile(writable: "/var/empty/keyling-none")] + git
        }
        p.environment = environment
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return Result(status: p.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }

    /// Trimmed output of a read that succeeded.
    static func output(_ tool: String = tool, _ root: String, _ args: [String]) -> String? {
        guard let r = run(tool, root, args), r.status == 0 else { return nil }
        return r.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
