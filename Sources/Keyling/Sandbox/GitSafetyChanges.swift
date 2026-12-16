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

    /// What the popup shows, and the command that writes exactly that. The pass is bound to the
    /// command's text, so a ref that moves after the popup can't bring in other files.
    struct Prediction: Equatable {
        var repo: String
        var changes: [Change]
        /// The approved command with each name swapped for the commit shown; where that would change
        /// what git does (a branch to check out), a `git diff` in front stops it if the files differ.
        var command: String
        /// Each name the prediction resolved, and HEAD, with the commit it named then.
        var pins: [String: String]
    }

    /// A word that may name the commit a command takes the files to. Those that aren't one drop out
    /// when resolved (a new branch after `-b`).
    struct Target: Equatable {
        var word: String
        /// Where it is among the arguments; nil for the upstream a bare merge or rebase takes.
        var index: Int?
        /// Swapping it for its commit id leaves git doing the same. Not so for a branch to check out:
        /// git would detach HEAD instead.
        var pinnable: Bool
    }

    static func targets(_ sub: String, _ rest: [String]) -> [Target] {
        guard !rest.contains(where: { ["--abort", "--continue", "--quit", "--skip"].contains($0) }) else { return [] }
        let valueFlags: Set<String>, valueLetters: String
        switch sub {
        case "merge": (valueFlags, valueLetters) = (["--strategy", "--strategy-option", "--file", "--message", "--into-name"], "mFsX")
        case "rebase": (valueFlags, valueLetters) = (["--strategy", "--strategy-option", "--exec"], "sXx")
        case "cherry-pick": (valueFlags, valueLetters) = (["--strategy", "--strategy-option", "--mainline"], "mX")
        case "checkout", "switch": (valueFlags, valueLetters) = (["--orphan", "--create", "--force-create"], "bBcC")
        default: return []
        }
        var found: [Target] = [], positionals = 0, skipsValue = false, onto = false
        for (index, word) in rest.enumerated() {
            if skipsValue {
                skipsValue = false
            } else if onto {
                onto = false
                found.append(Target(word: word, index: index, pinnable: true))
            } else if word == "--onto" {
                onto = true
            } else if word.hasPrefix("--onto=") {
                found.append(Target(word: String(word.dropFirst("--onto=".count)), index: index, pinnable: true))
            } else if word == "-" {
                found.append(Target(word: "@{-1}", index: index, pinnable: false))
                positionals += 1
            } else if word.hasPrefix("--") {
                skipsValue = valueFlags.contains(word)
            } else if word.hasPrefix("-") {
                // In `-qm text` the value letter takes the rest of the word, or else the next word.
                if let letter = word.dropFirst().firstIndex(where: valueLetters.contains) {
                    skipsValue = letter == word.index(before: word.endIndex)
                }
            } else {
                // A rebase's second word is the branch it checks out first.
                let pinnable = sub == "merge" || sub == "cherry-pick" || (sub == "rebase" && positionals == 0)
                found.append(Target(word: word, index: index, pinnable: pinnable))
                positionals += 1
            }
        }
        if positionals == 0, sub == "merge" || sub == "rebase" {
            found.append(Target(word: "@{upstream}", index: nil, pinnable: false))
        }
        return found
    }

    /// Whether `git pull` would rebase. Any rebase setting counts, even one a more specific
    /// `false` overrides: wrongly guessing a merge would leave the rebase without a pass.
    static func pullRebases(_ rest: [String], repo: String, home: String) -> Bool {
        if let flag = rest.last(where: { $0 == "-r" || $0.hasPrefix("--rebase") || $0 == "--no-rebase" }) {
            return flag != "--no-rebase" && flag != "--rebase=false"
        }
        let branch = SafeGit.output(SafeGit.tool, repo, ["symbolic-ref", "--short", "-q", "HEAD"])
        let keys = ["pull.rebase"] + (branch.map { ["branch.\($0).rebase"] } ?? [])
        return configValues(keys, repo: repo, home: home).contains { !["false", "no", "off", "0"].contains($0.lowercased()) }
    }

    /// The repo's values first, then the user's own: SafeGit runs with an empty HOME.
    private static func configValues(_ keys: [String], repo: String, home: String) -> [String] {
        let sources: [[String]] = [[]] + [home + "/.gitconfig", home + "/.config/git/config"].map { ["--file", $0, "--includes"] }
        return sources.flatMap { source in keys.compactMap { SafeGit.output(SafeGit.tool, repo, ["config"] + source + ["--get", $0]) } }
    }

    #if DEBUG
    /// Tests pull from a bare repo in a folder; real pulls fetch over https and ssh only.
    static var fetchesFromFolders = false
    #endif

    /// `git fetch <remote> <branch>` for the hook, outside Claude's sandbox. The repo's config is the
    /// agent's to write, so everything in it that names a program, a file to write or a transport is
    /// overridden, and a sandbox lets git write only its own folders: a `.git/FETCH_HEAD` linked to a
    /// safety file must not get written through.
    static func fetch(_ remote: String, _ branch: String, repo: String, home: String, support: String) -> Bool {
        let real = { (path: String) in realpath(path, nil).map { defer { free($0) }; return String(cString: $0) } }
        guard !remote.hasPrefix("-"), !branch.hasPrefix("-"),
              let dir = SafeGit.output(SafeGit.tool, repo, ["rev-parse", "--absolute-git-dir"]).flatMap(real),
              let common = SafeGit.output(SafeGit.tool, repo, ["rev-parse", "--path-format=absolute", "--git-common-dir"]).flatMap(real)
        else { return false }
        var protocols = ["protocol.allow=never", "protocol.https.allow=always", "protocol.ssh.allow=always"]
        #if DEBUG
        if fetchesFromFolders { protocols.append("protocol.file.allow=always") }
        #endif
        let settings = protocols + ["credential.helper=", "core.askPass=", "http.saveCookies=false", "http.cookieFile=", "gc.auto=0",
                                    "maintenance.auto=false", "core.alternateRefsCommand=true", "fetch.recurseSubmodules=false"]
        let quoted = { (path: String) in "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        let profile = """
            (version 1)
            (allow default)
            (deny file-write*)
            (allow file-write* (subpath \(quoted(dir))) (subpath \(quoted(common))) (literal "/dev/null") (literal "/dev/tty") (regex #"^/dev/fd/"))
            (deny file-write* \(ShellSandbox.protectedWrites(home: home, support: support).joined(separator: " ")))
            """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        p.arguments = ["-p", profile, SafeGit.tool, "-C", repo] + SafeGit.off + settings.flatMap { ["-c", $0] }
            + ["fetch", "--quiet", "--no-tags", "--no-recurse-submodules", "--upload-pack=git-upload-pack", remote, branch]
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        p.environment = UpdateCheck.environment(home: Home.path, agentSocket: ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"])
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + 30)
        timer.setEventHandler { if p.isRunning { p.terminate() } }
        timer.resume()
        p.waitUntilExit()
        timer.cancel()
        return p.terminationStatus == 0
    }

    /// `git pull` as a fetch now, then a merge or rebase of the commit it fetched, so what runs is what
    /// the popup shows. `problem` says why that can't run; it only matters if safety files change.
    static func pinPull(_ prefix: [String], _ rest: [String], repo: String, home: String, support: String) -> (words: [String], problem: String?) {
        let unchanged = (prefix + ["pull"] + rest, Optional("Keyling can't tell which commit this git pull would bring in."))
        let positional = rest.filter { !$0.hasPrefix("-") }
        let current = SafeGit.output(SafeGit.tool, repo, ["symbolic-ref", "--short", "-q", "HEAD"])
        let config = { (key: String) in SafeGit.output(SafeGit.tool, repo, ["config", "--get", key]) }
        let upstreamRemote = current.flatMap { config("branch.\($0).remote") }
        let remote = positional.first ?? upstreamRemote
        let branch = positional.count == 2 ? positional[1]
            : remote == upstreamRemote ? current.flatMap { config("branch.\($0).merge") } : nil
        guard positional.count <= 2, let remote, let branch, !branch.contains(":") else { return unchanged }
        let short = branch.hasPrefix("refs/heads/") ? String(branch.dropFirst("refs/heads/".count)) : branch
        let rebases = pullRebases(rest, repo: repo, home: home)
        var flags: [String] = [], problem: String?
        let carried: Set<String> = rebases ? ["-q", "--quiet", "-v", "--verbose", "--autostash", "--no-autostash"]
            : ["-q", "--quiet", "-v", "--verbose", "--autostash", "--no-autostash", "--ff", "--ff-only", "--no-ff", "--squash",
               "--no-squash", "--commit", "--no-commit", "--edit", "--no-edit", "--stat", "--no-stat", "-n"]
        for flag in rest where flag.hasPrefix("-") {
            let picksMergeOrRebase = flag == "-r" || flag.hasPrefix("--rebase") || flag == "--no-rebase"
            if carried.contains(flag) {
                flags.append(flag)
            } else if flag == "--rebase=merges" {
                flags.append("--rebase-merges")
            } else if !picksMergeOrRebase || flag == "--rebase=interactive" || flag == "--rebase=i" {
                problem = "git pull \(flag) can't be split into a fetch and a \(rebases ? "rebase" : "merge")."
            }
        }
        if !rebases, !flags.contains(where: { ["--ff", "--ff-only", "--no-ff"].contains($0) }) {
            switch configValues(["pull.ff"], repo: repo, home: home).first?.lowercased() {
            case "only": flags.append("--ff-only")
            case "false", "no", "off", "0": flags.append("--no-ff")
            default: break
            }
        }
        let commit = { (rev: String) in SafeGit.output(SafeGit.tool, repo, ["rev-parse", "--verify", "--quiet", rev + "^{commit}"]) }
        let oid: String?
        if remote == "." {
            oid = branch.hasPrefix("-") ? nil : commit(branch)
        } else if fetch(remote, branch, repo: repo, home: home, support: support) {
            oid = commit("FETCH_HEAD")
        } else {
            // The stale copy still shows what is known; the problem refuses the pull if it changes a safety file.
            problem = problem ?? """
                Keyling could not fetch \(remote) \(short) itself to show what git pull would bring in. \
                Run `git fetch \(remote) \(short)` first, then `git \(rebases ? "rebase" : "merge") \(remote)/\(short)`.
                """
            oid = remote.hasPrefix("-") ? nil : commit("refs/remotes/\(remote)/\(short)")
        }
        guard let oid else { return unchanged }
        return (prefix + [rebases ? "rebase" : "merge"] + flags + [oid], problem)
    }

    /// Nil when no safety file changes. Throws when one would but the command can't be pinned.
    static func predict(_ command: String, cwd: String, home: String, support: String) throws -> Prediction? {
        guard let repo = ShellSandbox.plainGit(command, cwd: cwd)?.repo, var segments = ShellSandbox.gitSegments(command) else { return nil }
        var moves: [String: (from: String, to: String)] = [:], pins: [String: String] = [:], problems: [String] = []
        var resolved: [Int: [(target: Target, commit: String, subIndex: Int)]] = [:]
        for (number, segment) in segments.enumerated() where segment.words.first == "git" {
            let subIndex = segment.words.count >= 4 && segment.words[1] == "-C" ? 3 : 1
            guard segment.words.count > subIndex else { continue }
            if segment.words[subIndex] == "pull" {
                let pull = pinPull(Array(segment.words.prefix(subIndex)), Array(segment.words.dropFirst(subIndex + 1)),
                                   repo: repo, home: home, support: support)
                segments[number].words = pull.words
                problems += [pull.problem].compactMap { $0 }
                // Its upstream and settings are read for the branch checked out now, not the one it would run on.
                let switchesBranch = { (words: [String]) in
                    words.first == "git" && ["checkout", "switch", "rebase"].contains(words.count >= 4 && words[1] == "-C" ? words[3] : words[1])
                }
                if segments[..<number].contains(where: { switchesBranch($0.words) }) {
                    problems.append("A git pull after a checkout, switch or rebase must run in its own call.")
                }
            }
            let words = segments[number].words
            let sub = words[subIndex], rest = Array(words.dropFirst(subIndex + 1))
            for target in targets(sub, rest) {
                // Targets never start with "-"; after this only the commit id goes to git.
                guard !target.word.hasPrefix("-"),
                      let commit = SafeGit.output(SafeGit.tool, repo, ["rev-parse", "--verify", "--quiet", target.word + "^{commit}"])
                else { continue }
                pins[target.word] = commit
                resolved[number, default: []].append((target, commit, subIndex))
                // A rebase checks the target out first, so it rewrites every file that differs from HEAD;
                // a merge touches only what the incoming side changed.
                let onDisk = sub == "cherry-pick" ? commit + "^" : "HEAD"
                let from = sub == "merge" ? SafeGit.output(SafeGit.tool, repo, ["merge-base", "HEAD", commit]) ?? onDisk : onDisk
                guard let diff = SafeGit.run(SafeGit.tool, repo, ["diff", "--name-only", "--no-renames", "-z", from, commit]),
                      diff.status == 0 else { continue }
                for file in diff.output.split(separator: "\0").map(String.init)
                where moves[file] == nil && ShellSandbox.isProtected(repo + "/" + file, home: home, support: support) {
                    moves[file] = (onDisk, commit)
                }
            }
        }
        guard !moves.isEmpty else { return nil }
        if let problem = problems.first { throw CLIError(problem) }
        pins["HEAD"] = SafeGit.output(SafeGit.tool, repo, ["rev-parse", "--verify", "--quiet", "HEAD"])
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
        // Every name is pinned, not only those that change a file: the pass lets any part of the
        // command write the approved files.
        let paths = moves.keys.sorted().map { ":(literal)" + $0 }
        var pinned: [ShellSandbox.GitSegment] = []
        for (number, segment) in segments.enumerated() {
            var segment = segment
            for (target, commit, subIndex) in resolved[number] ?? [] {
                if target.pinnable, let index = target.index {
                    let at = subIndex + 1 + index
                    segment.words[at] = segment.words[at].hasPrefix("--onto=") ? "--onto=" + commit : commit
                } else {
                    let check = ["diff", "--quiet", "--no-ext-diff", "--no-textconv", commit, target.word, "--"] + paths
                    pinned.append(ShellSandbox.GitSegment(words: Array(segment.words.prefix(subIndex)) + check, afterAnd: segment.afterAnd))
                    segment.afterAnd = true
                }
            }
            pinned.append(segment)
        }
        guard let rewritten = rebuild(command, pinned) else { throw CLIError("Keyling can't pin the commits in this git command.") }
        return Prediction(repo: repo, changes: changes, command: rewritten, pins: pins)
    }

    /// Whether every name still resolves to the commit the popup was built from.
    static func stillPinned(_ prediction: Prediction) -> Bool {
        prediction.pins.allSatisfy { word, commit in
            SafeGit.output(SafeGit.tool, prediction.repo, ["rev-parse", "--verify", "--quiet", word + "^{commit}"]) == commit
        }
    }

    /// The segments as a command again, with the original's `2>&1` and final filter.
    static func rebuild(_ original: String, _ segments: [ShellSandbox.GitSegment]) -> String? {
        // zsh expands a leading `~` or `=`, and `^` with extendedglob: those words get quotes.
        let quoted = { (word: String) -> String? in
            if word.range(of: #"^[A-Za-z0-9_./:@+,-][A-Za-z0-9_./:=@+,-]*$"#, options: .regularExpression) != nil { return word }
            if !word.contains("'") { return "'" + word + "'" }
            return word.contains(where: { "\"$`\\".contains($0) }) ? nil : "\"" + word + "\""
        }
        var quote: Character?, filter = ""
        for index in original.indices {
            let c = original[index]
            if let open = quote {
                if c == open { quote = nil }
            } else if c == "'" || c == "\"" {
                quote = c
            } else if c == "|" {
                filter = " " + original[index...].trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        let redirect = original.range(of: #"(^|[\s;&])2>&1"#, options: .regularExpression) != nil ? " 2>&1" : ""
        var command = ""
        for (number, segment) in segments.enumerated() {
            let words = segment.words.compactMap(quoted)
            guard words.count == segment.words.count else { return nil }
            command += (number == 0 ? "" : segment.afterAnd ? " && " : "; ") + words.joined(separator: " ")
                + (segment.words.first == "git" ? redirect : "")
        }
        return command + filter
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
