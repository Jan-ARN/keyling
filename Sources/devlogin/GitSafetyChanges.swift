import Foundation

/// The safety files (`ShellSandbox.isProtected`) a plain git call would change, found before it runs
/// so the user can approve them. Only checkout, switch, merge, rebase, cherry-pick and pull, judged
/// from the commits as they are now: a file the prediction misses still fails in the sandbox.
enum GitSafetyChanges {
    struct Change: Equatable {
        enum State: String { case added = "Is added", removed = "Is removed", changed = "Changes" }
        var path: String
        var state: State
        /// What the new version would newly start: MCP servers, hooks (`WatchDevHooks.extract`).
        var starts: [String]
    }

    /// Words that may name the commit a command takes the files to. Those that aren't one drop out
    /// when resolved (a message after `-m`, a new branch after `-b`).
    static func targets(_ sub: String, _ rest: [String]) -> [String] {
        guard !rest.contains(where: { ["--abort", "--continue", "--quit", "--skip"].contains($0) }) else { return [] }
        let words = rest.compactMap { word -> String? in
            if word == "-" { return "@{-1}" }
            if word.hasPrefix("--onto=") { return String(word.dropFirst("--onto=".count)) }
            return word.hasPrefix("-") ? nil : word
        }
        switch sub {
        case "checkout", "switch", "cherry-pick": return words
        case "merge", "rebase": return words.isEmpty ? ["@{upstream}"] : words
        case "pull": return words.count >= 2 ? [words[0] + "/" + words[1]] : ["@{upstream}"]
        default: return []
        }
    }

    /// Whether `git pull` would rebase. Any rebase setting counts, even one a more specific
    /// `false` overrides: wrongly guessing a merge would leave the rebase without a pass.
    static func pullRebases(_ rest: [String], repo: String, home: String) -> Bool {
        if let flag = rest.last(where: { $0 == "-r" || $0.hasPrefix("--rebase") || $0 == "--no-rebase" }) {
            return flag != "--no-rebase" && flag != "--rebase=false"
        }
        let branch = SafeGit.output(SafeGit.tool, repo, ["symbolic-ref", "--short", "-q", "HEAD"])
        let keys = ["pull.rebase"] + (branch.map { ["branch.\($0).rebase"] } ?? [])
        // SafeGit runs with an empty HOME, so the user's own config files are named here.
        let sources: [[String]] = [[]] + [home + "/.gitconfig", home + "/.config/git/config"].map { ["--file", $0, "--includes"] }
        let values = sources.flatMap { source in keys.compactMap { SafeGit.output(SafeGit.tool, repo, ["config"] + source + ["--get", $0]) } }
        return values.contains { !["false", "no", "off", "0"].contains($0.lowercased()) }
    }

    static func predict(_ command: String, cwd: String, home: String, support: String) -> (repo: String, changes: [Change])? {
        guard let repo = ShellSandbox.plainGit(command, cwd: cwd)?.repo, let segments = ShellSandbox.gitSegments(command) else { return nil }
        var moves: [String: (from: String, to: String)] = [:]
        for segment in segments where segment.words.first == "git" {
            var words = segment.words
            if words.count >= 4, words[1] == "-C" { words.removeSubrange(1...2) }
            guard words.count >= 2 else { continue }
            let sub = words[1], rest = Array(words.dropFirst(2))
            // A rebase checks the target out first, so it rewrites every file that differs from HEAD;
            // a merge touches only what the incoming side changed.
            let takesIncomingOnly = sub == "merge" || sub == "pull" && !pullRebases(rest, repo: repo, home: home)
            for target in targets(sub, rest) {
                // Targets never start with "-"; after this only the commit id goes to git.
                guard let commit = SafeGit.output(SafeGit.tool, repo, ["rev-parse", "--verify", "--quiet", target + "^{commit}"])
                else { continue }
                let onDisk = sub == "cherry-pick" ? commit + "^" : "HEAD"
                let from = takesIncomingOnly ? SafeGit.output(SafeGit.tool, repo, ["merge-base", "HEAD", commit]) ?? onDisk : onDisk
                guard let diff = SafeGit.run(SafeGit.tool, repo, ["diff", "--name-only", "--no-renames", "-z", from, commit]),
                      diff.status == 0 else { continue }
                for file in diff.output.split(separator: "\0").map(String.init)
                where moves[file] == nil && ShellSandbox.isProtected(repo + "/" + file, home: home, support: support) {
                    moves[file] = (onDisk, commit)
                }
            }
        }
        let changes = moves.keys.sorted().map { file -> Change in
            let move = moves[file]!
            let read = { (rev: String) in
                SafeGit.run(SafeGit.tool, repo, ["show", rev + ":" + file]).flatMap { $0.status == 0 ? Data($0.output.utf8) : nil }
            }
            let old = read(move.from), new = read(move.to), path = repo + "/" + file
            let before = old.map { WatchDevHooks.extract($0, path: path) } ?? []
            let starts = new.map { WatchDevHooks.extract($0, path: path).filter { !before.contains($0) } } ?? []
            return Change(path: path, state: old == nil ? .added : new == nil ? .removed : .changed, starts: starts)
        }
        return changes.isEmpty ? nil : (repo, changes)
    }

    static func ask(_ changes: [Change], repo: String, home: String) -> DeleteGuard.Ask {
        let name = { (c: Change) in String(c.path.dropFirst(repo.count + 1)) }
        let project = URL(fileURLWithPath: repo).lastPathComponent
        let title = changes.count == 1
            ? "Claude wants git to change “\(name(changes[0]))” in “\(project)”"
            : "Claude wants git to change \(changes.count) safety files in “\(project)”"
        let shown = changes.prefix(6)
        let items = shown.map {
            DeleteGuard.Item(heading: "The file “\(name($0))”", path: DeleteGuard.display($0.path, home: home),
                             facts: [$0.state.rawValue], risks: $0.starts.map { "Would start: " + $0 })
        }
        let more = changes.count > shown.count ? "And \(changes.count - shown.count) more." : nil
        let closing = ["Programs named in these files run outside the sandbox, and some of them can switch its protection off.",
                       "Approve only if you expect this git command to change them."]
        let lines = shown.map { c in
            "• “\(name(c))”: \(c.state.rawValue)." + c.starts.map { "\n  Would start: " + $0 }.joined()
        } + [more].compactMap { $0 } + closing
        return DeleteGuard.Ask(title: title, body: lines.joined(separator: "\n\n"), items: items, more: more, closing: closing,
                              refuse: "Don't Change")
    }
}
