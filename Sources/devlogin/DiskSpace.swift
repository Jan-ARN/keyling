import Darwin
import Foundation

/// What takes space and what can go without losing work. Built after a cleanup by an agent
/// deleted ~/workspace: here only Jan removes things, by clicking, with Touch ID, and every path
/// passes `mayRemove` again right before it goes. Build output and caches are deleted (tools
/// rebuild them); anything that can hold work goes to the Trash.
enum DiskSpace {
    enum Verdict: Int, Comparable {
        case safe, check, keep, info
        static func < (a: Verdict, b: Verdict) -> Bool { a.rawValue < b.rawValue }
    }

    enum Group: String, CaseIterable {
        case worktrees, buildOutput, caches, claudeTemp, simulators, kept

        var title: String {
            switch self {
            case .worktrees: "Worktrees"
            case .buildOutput: "Build folders in projects"
            case .caches: "Developer caches"
            case .claudeTemp: "Claude's temp folders"
            case .simulators: "Simulators and emulators"
            case .kept: "Big, but kept on purpose"
            }
        }

        var footer: String {
            switch self {
            case .worktrees: "Removing a worktree keeps its branch and every commit in the main checkout. Its build folders are deleted, the rest goes to the Trash."
            case .buildOutput: "Only folders git ignores. npm ci, cargo build or the next build brings them back."
            case .caches: "Downloads and build caches. Tools fill them again when needed."
            case .claudeTemp: "Scratch files from Claude sessions. They go to the Trash, since they have held lost work before."
            case .simulators: "Simulators and runtimes are removed by Xcode's own tool (simctl), never by deleting their folders. Android emulators stay; only their quick-boot snapshots can go."
            case .kept: "Shown so you know where the space is. Keyling doesn't remove these."
            }
        }
    }

    enum Removal: Equatable {
        /// Rebuildable: deleted for good.
        case delete
        /// May hold work: moved to the Trash.
        case trash
        /// Build folders deleted, the rest to the Trash, then `git worktree prune` in the main checkout.
        case worktree(main: String, admin: String)
        /// `xcrun simctl delete <udid>`
        case simulator(udid: String)
        /// `xcrun simctl runtime delete <id>`
        case runtime(id: String)
        case none

        /// Gone for good rather than to the Trash.
        var deletes: Bool {
            switch self {
            case .delete, .simulator, .runtime: true
            case .trash, .worktree, .none: false
            }
        }
    }

    struct Item: Identifiable, Equatable {
        var id: String { path }
        var group: Group
        var title: String
        /// Where it is, in words ("in my-app", "~/Library/Caches").
        var place: String
        var path: String
        var bytes: Int64?
        var verdict: Verdict
        /// Plain sentences, most important first.
        var reasons: [String]
        var removal: Removal
        var lastUsed: Date?
        /// Some of it could not be read (macOS privacy), so the size is too low.
        var unreadable = false
        /// A worktree whose branch is merged, as of the last fetch.
        var merged = false
        /// Subfolders listed as rows of their own, left out of this one's size.
        var without: [String] = []
    }

    // MARK: Places

    static func workspace(_ home: String) -> String { home + "/workspace" }

    struct Cache {
        var relative: String
        var title: String
        var reason: String
        /// List each subfolder on its own (mixed caches like ~/.cache).
        var perChild = false
    }

    static let caches = [
        Cache(relative: "Library/Developer/Xcode/DerivedData", title: "Xcode build data", reason: "Xcode rebuilds it on the next build."),
        Cache(relative: "Library/Developer/CoreSimulator/Caches", title: "Simulator caches", reason: "The Simulator fills them again."),
        Cache(relative: ".npm/_cacache", title: "npm download cache", reason: "npm downloads packages again when needed."),
        Cache(relative: ".cargo/registry", title: "Rust package downloads", reason: "cargo downloads crates again when needed."),
        Cache(relative: ".gradle/caches", title: "Gradle caches", reason: "Gradle downloads and rebuilds them on the next Android build."),
        Cache(relative: ".bun/install/cache", title: "Bun download cache", reason: "bun downloads packages again when needed."),
        Cache(relative: ".cache", title: "", reason: "A cache folder: the tool that made it fills it again.", perChild: true),
        Cache(relative: "Library/Caches", title: "", reason: "An app's cache: it fills it again. Quit the app first.", perChild: true),
    ]

    struct Kept {
        var relative: String
        var title: String
        var reason: String
    }

    static let kept = [
        Kept(relative: ".android/avd", title: "Android emulators", reason: "Your only Android test device. Remove unused ones in Android Studio's Device Manager."),
        Kept(relative: "Library/Android/sdk", title: "Android SDK", reason: "Needed to build my-app for Android."),
        Kept(relative: "Library/Developer/Xcode/Archives", title: "Xcode archives", reason: "Needed to read crash reports of builds you shipped."),
        Kept(relative: ".rustup", title: "Rust toolchains", reason: "Needed to build Rust projects. `rustup toolchain list` shows old ones."),
        Kept(relative: ".Trash", title: "Trash", reason: "Empty it in Finder to get this space back."),
    ]

    static let minimumCacheBytes: Int64 = 50 * 1_000_000

    /// Not worth a row: small caches, and build or temp folders under 1 MB.
    static func tooSmall(_ item: Item) -> Bool {
        let bytes = item.bytes ?? 0
        switch item.group {
        case .caches: return bytes < minimumCacheBytes
        case .buildOutput, .claudeTemp, .simulators: return bytes < minimumBytes
        case .worktrees, .kept: return false
        }
    }

    // MARK: Safety gate

    /// The last check before anything goes. Refuses whatever is not exactly the kind of thing its
    /// removal is for, so a wrong scan, an empty path or a planted link can't reach real work.
    static func mayRemove(_ item: Item, home: String, mainRepos: [String]) -> String? {
        let path = item.path
        switch item.removal {
        case .simulator(let udid):
            guard Simctl.isID(udid) else { return "its simulator id is not valid" }
            guard path == simulatorDevices(home) + "/" + udid else { return "it is not a simulator's folder" }
            return nil
        case .runtime(let id):
            return Simctl.isID(id) ? nil : "its runtime id is not valid"
        default:
            break
        }
        guard !path.isEmpty, path.hasPrefix("/") else { return "the path is empty" }
        guard canonical(path) == path else { return "the path goes through a link" }
        var st = stat()
        guard lstat(path, &st) == 0 else { return "it no longer exists" }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return "it is not a folder" }
        let protected = ["/", home, workspace(home), "/Users", "/private", "/private/tmp", "/Applications", "/Volumes"]
        if protected.contains(path) || protected.contains(where: { $0.hasPrefix(path + "/") }) { return "it is a top-level folder" }
        if path.hasPrefix(home + "/"), path.dropFirst(home.count + 1).split(separator: "/").count < 2 {
            return "it is a whole folder at the top of your home folder"
        }
        if mainRepos.contains(where: { $0 == path || $0.hasPrefix(path + "/") }) { return "it holds a main checkout" }
        switch item.removal {
        case .none:
            return "Keyling doesn't remove this"
        case .delete:
            let name = (path as NSString).lastPathComponent
            if ShellSandbox.rebuildableNames.contains(name) { return nil }
            if isUnderCache(path, home: home) || isSimulatorFolder(path, home: home) { return nil }
            return "it is not a build or cache folder"
        case .simulator, .runtime:
            return nil
        case .trash:
            guard isClaudeTemp(path) else { return "it is not a Claude temp folder" }
            return nil
        case .worktree(let main, let admin):
            return checkWorktree(path, main: main, admin: admin, home: home)
        }
    }

    static func isUnderCache(_ path: String, home: String) -> Bool {
        caches.contains { cache in
            let root = home + "/" + cache.relative
            return cache.perChild ? path.hasPrefix(root + "/") && !path.dropFirst(root.count + 1).contains("/") : path == root
        }
    }

    static var claudeTempRoot: String { canonical("/private/tmp/claude-\(getuid())") }

    /// `/private/tmp/claude-<uid>/<project>/<session>`
    static func isClaudeTemp(_ path: String) -> Bool {
        let root = claudeTempRoot
        guard path.hasPrefix(root + "/") else { return false }
        let parts = path.dropFirst(root.count + 1).split(separator: "/")
        return parts.count == 2 && parts[0].hasPrefix("-") && parts[1].range(of: sessionID, options: .regularExpression) != nil
    }

    /// A worktree is only what git's own records on both sides agree on. Both are files the agent
    /// can write, so a mismatch, a `.git` folder or a nested repo means "not a worktree".
    static func checkWorktree(_ path: String, main: String, admin: String, home: String) -> String? {
        guard path.hasPrefix(home + "/") else { return "it is outside your home folder" }
        guard canonical(admin).hasPrefix(main + "/.git/worktrees/") else { return "git's record of it is not in the main checkout" }
        var st = stat()
        guard lstat(path + "/.git", &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return "it has no worktree .git file" }
        guard let link = try? String(contentsOfFile: path + "/.git", encoding: .utf8),
              link.hasPrefix("gitdir: "),
              canonical(link.dropFirst("gitdir: ".count).trimmingCharacters(in: .whitespacesAndNewlines)) == canonical(admin)
        else { return "its .git file points somewhere else" }
        guard let back = try? String(contentsOfFile: admin + "/gitdir", encoding: .utf8),
              canonical(back.trimmingCharacters(in: .whitespacesAndNewlines)) == path + "/.git"
        else { return "git's record points somewhere else" }
        if containsNestedRepo(path, main: main) { return "another repository is inside it" }
        return nil
    }

    /// A submodule's `.git` file pointing into the main checkout's git folder is part of the worktree;
    /// any other `.git` is a repository of its own.
    static func containsNestedRepo(_ path: String, main: String) -> Bool {
        let root = URL(fileURLWithPath: path)
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: []) else { return true }
        for case let url as URL in walker {
            if ShellSandbox.rebuildableNames.contains(url.lastPathComponent) {
                walker.skipDescendants()
                continue
            }
            guard url.lastPathComponent == ".git" else { continue }
            if url.deletingLastPathComponent().path == root.path { continue }
            guard fileExistsAsFile(url.path),
                  let link = try? String(contentsOfFile: url.path, encoding: .utf8), link.hasPrefix("gitdir: ") else { return true }
            let target = link.dropFirst("gitdir: ".count).trimmingCharacters(in: .whitespacesAndNewlines)
            let absolute = target.hasPrefix("/") ? target : url.deletingLastPathComponent().appendingPathComponent(target).path
            guard canonical(absolute).hasPrefix(main + "/.git/") else { return true }
        }
        return false
    }

    static func canonical(_ path: String) -> String { DeleteGuard.canonical(path) }

    // MARK: Sizes

    struct Measure: Equatable {
        var bytes: Int64 = 0
        var newest: Date?
        var unreadable = false
    }

    /// Allocated bytes and the newest file, in one fts walk that never follows links (a linked
    /// node_modules counts as nothing) and stays on one volume.
    static func measure(_ path: String) -> Measure {
        var st = stat()
        guard lstat(path, &st) == 0 else { return Measure() }
        guard (st.st_mode & S_IFMT) == S_IFDIR else {
            let bytes = (st.st_mode & S_IFMT) == S_IFREG ? Int64(st.st_blocks) * 512 : 0
            return Measure(bytes: bytes, newest: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)))
        }
        var out = Measure()
        var newest: Int = 0
        guard let root = strdup(path) else { return out }
        defer { free(root) }
        var paths: [UnsafeMutablePointer<CChar>?] = [root, nil]
        guard let fts = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return Measure(unreadable: true) }
        defer { fts_close(fts) }
        while let entry = fts_read(fts) {
            switch Int32(entry.pointee.fts_info) {
            case FTS_F:
                guard let info = entry.pointee.fts_statp else { continue }
                out.bytes += Int64(info.pointee.st_blocks) * 512
                newest = max(newest, info.pointee.st_mtimespec.tv_sec)
            case FTS_DNR, FTS_ERR, FTS_NS:
                out.unreadable = true
            default:
                continue
            }
        }
        out.newest = newest > 0 ? Date(timeIntervalSince1970: TimeInterval(newest)) : nil
        return out
    }

    static func size(_ path: String) -> Int64 { measure(path).bytes }

    /// nil when the size is already known (a runtime's, from simctl).
    static func measure(_ item: Item) -> Measure? {
        guard item.bytes == nil else { return nil }
        var m = measure(item.path)
        m.bytes = max(0, item.without.reduce(m.bytes) { $0 - measure($1).bytes })
        return m
    }

    /// Fills in what only the measuring walk knows: size, and for Claude's temp folders, how recently they were written.
    static func apply(_ m: Measure, to item: inout Item, now: Date = Date()) {
        item.bytes = m.bytes
        item.unreadable = m.unreadable
        guard item.group == .claudeTemp, item.verdict != .keep else { return }
        item.lastUsed = m.newest ?? item.lastUsed
        if let used = item.lastUsed, now.timeIntervalSince(used) < claudeTempAge {
            item.verdict = .check
            item.reasons = ["Written in the last 3 days: the session may still need it."]
        } else {
            item.verdict = .safe
            item.reasons = ["Nothing written for 3 days or more."]
        }
    }

    static func modified(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    // MARK: Who is using a folder

    struct Process: Equatable {
        var pid: Int32
        var name: String
        var cwd: String
    }

    /// The working folder of every process of this user (libproc; no lsof).
    static func runningProcesses() -> [Process] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) * 2)
        let found = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var out: [Process] = []
        for pid in pids.prefix(Int(max(found, 0))) where pid > 0 {
            var info = proc_vnodepathinfo()
            let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { continue }
            let cwd = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            var name = [CChar](repeating: 0, count: 256)
            proc_name(pid, &name, 256)
            out.append(Process(pid: pid, name: String(cString: name), cwd: cwd))
        }
        return out
    }

    static func user(of path: String, in processes: [Process]) -> Process? {
        processes.first { $0.cwd == path || $0.cwd.hasPrefix(path + "/") }
    }

    static func friendly(_ process: Process) -> String {
        switch process.name {
        case "claude": "a Claude Code session"
        case "zsh", "bash", "fish", "sh": "a terminal"
        case "node", "bun", "deno": "a Node program (dev server?)"
        default: "\(process.name)"
        }
    }

    // MARK: Scan

    /// Main checkouts: folders under ~/workspace (three levels deep) with a `.git` folder.
    static func mainRepos(home: String) -> [String] {
        var repos: [String] = []
        func visit(_ dir: String, depth: Int) {
            guard depth <= 3, let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: dir + "/.git", isDirectory: &isDir), isDir.boolValue {
                repos.append(canonical(dir))
                return
            }
            for name in names.sorted() where !name.hasPrefix(".") && !ShellSandbox.rebuildableNames.contains(name) {
                var st = stat()
                let child = dir + "/" + name
                guard lstat(child, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { continue }
                visit(child, depth: depth + 1)
            }
        }
        visit(workspace(home), depth: 0)
        return repos
    }

    struct WorktreeRecord {
        var path: String
        var main: String
        var admin: String
    }

    /// From git's own records in each main checkout, so worktrees anywhere are found.
    static func worktrees(of main: String) -> [WorktreeRecord] {
        let dir = main + "/.git/worktrees"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [] }
        return names.sorted().compactMap { name in
            let admin = dir + "/" + name
            guard let gitdir = try? String(contentsOfFile: admin + "/gitdir", encoding: .utf8) else { return nil }
            let dotGit = gitdir.trimmingCharacters(in: .whitespacesAndNewlines)
            return WorktreeRecord(path: canonical((dotGit as NSString).deletingLastPathComponent), main: main, admin: admin)
        }
    }

    /// Files a worktree holds that are in no commit: changed, new, and ignored ones that are not build output.
    struct LocalFiles: Equatable {
        var changed: [String] = []
        var untracked: [String] = []
        var ignored: [String] = []
        var isEmpty: Bool { changed.isEmpty && untracked.isEmpty && ignored.isEmpty }
    }

    static func localFiles(_ checkout: String) -> LocalFiles? {
        guard let output = SafeGit.output(SafeGit.tool, checkout, ["--no-optional-locks", "status", "--porcelain=v1", "--ignored", "-z"]) else { return nil }
        var files = LocalFiles()
        for entry in output.split(separator: "\0") where entry.count > 3 {
            let code = entry.prefix(2)
            let name = String(entry.dropFirst(3))
            switch code {
            case "??": if !isLink(checkout + "/" + name) { files.untracked.append(name) }
            case "!!": if !isDisposable(name, in: checkout) { files.ignored.append(name) }
            default: if !code.hasPrefix(" ") || !code.hasSuffix(" ") { files.changed.append(name) }
            }
        }
        return files
    }

    /// Ignored, and nothing is lost: build output, macOS litter, or a link (`.env` links to the main checkout).
    static func isDisposable(_ name: String, in checkout: String) -> Bool {
        let trimmed = name.hasSuffix("/") ? String(name.dropLast()) : name
        let parts = trimmed.split(separator: "/").map(String.init)
        if parts.contains(where: { ShellSandbox.rebuildableNames.contains($0) }) { return true }
        if parts.last == ".DS_Store" { return true }
        return isLink(checkout + "/" + trimmed)
    }

    static func isLink(_ path: String) -> Bool {
        var st = stat()
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        return lstat(trimmed, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
    }

    static func describe(_ files: LocalFiles) -> [String] {
        var out: [String] = []
        func names(_ list: [String]) -> String {
            let shown = list.prefix(3).map { "“\($0)”" }.joined(separator: ", ")
            return list.count > 3 ? shown + " and \(list.count - 3) more" : shown
        }
        if !files.changed.isEmpty { out.append("\(files.changed.count) changed file\(files.changed.count == 1 ? "" : "s") not committed: \(names(files.changed)).") }
        if !files.untracked.isEmpty { out.append("\(files.untracked.count) new file\(files.untracked.count == 1 ? "" : "s") not in git: \(names(files.untracked)).") }
        if !files.ignored.isEmpty { out.append("\(files.ignored.count) file\(files.ignored.count == 1 ? "" : "s") git ignores but that aren't build output: \(names(files.ignored)).") }
        return out
    }

    static func worktreeItem(_ record: WorktreeRecord, home: String, mainRepos: [String], processes: [Process]) -> Item {
        let name = (record.path as NSString).lastPathComponent
        let mainName = (record.main as NSString).lastPathComponent
        var item = Item(group: .worktrees, title: name, place: "worktree of \(mainName)",
                        path: record.path, verdict: .safe, reasons: [],
                        removal: .worktree(main: record.main, admin: record.admin), lastUsed: modified(record.admin + "/index"))
        guard FileManager.default.fileExists(atPath: record.path) else {
            item.verdict = .info
            item.reasons = ["The folder is already gone. git forgets it on the next `git worktree prune`."]
            item.removal = .none
            item.bytes = 0
            return item
        }
        if let problem = checkWorktree(record.path, main: record.main, admin: record.admin, home: home) {
            item.verdict = .keep
            item.reasons = ["Keyling can't confirm this is only a worktree: \(problem)."]
            item.removal = .none
            return item
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: record.admin + "/locked") {
            item.verdict = .keep
            item.reasons.append("It is locked in git (`git worktree lock`).")
        }
        let busy = ["rebase-merge", "rebase-apply", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG"]
        if busy.contains(where: { fm.fileExists(atPath: record.admin + "/" + $0) }) {
            item.verdict = .keep
            item.reasons.append("A rebase or merge is in progress in it.")
        }
        if let process = user(of: record.path, in: processes) {
            item.verdict = .keep
            item.reasons.append("In use right now by \(friendly(process)).")
        }
        if let files = localFiles(record.path) {
            if !files.isEmpty {
                item.verdict = max(item.verdict, .check)
                item.reasons += describe(files)
            }
        } else {
            item.verdict = max(item.verdict, .check)
            item.reasons.append("git couldn't read its status.")
        }
        let branch = branchFacts(record.path)
        item.reasons += branch.facts
        if item.verdict == .safe {
            item.reasons.insert("Nothing in it is missing from git.", at: 0)
            item.merged = branch.merged
        }
        return item
    }

    /// Reassurance, and whether the branch is merged; never changes the verdict, since removing a
    /// worktree keeps the branch.
    static func branchFacts(_ checkout: String) -> (facts: [String], merged: Bool) {
        guard let branch = SafeGit.output(SafeGit.tool, checkout, ["symbolic-ref", "--quiet", "--short", "HEAD"]) else {
            return (["Not on a branch (detached)."], false)
        }
        var facts: [String] = []
        let tracking = SafeGit.output(SafeGit.tool, checkout, ["for-each-ref", "--format=%(upstream) %(upstream:track)", "refs/heads/" + branch]) ?? ""
        let upstream = String(tracking.prefix { $0 != " " })
        let gone = tracking.contains("[gone]")
        if gone { facts.append("Branch “\(branch)” was deleted on GitHub, usually after its PR was merged (as of the last fetch).") }
        var inMain = false
        if let base = mainBranchRef(checkout), SafeGit.run(SafeGit.tool, checkout, ["merge-base", "--is-ancestor", "HEAD", base])?.status == 0 {
            inMain = true
            facts.append("Branch “\(branch)” is merged into \(base.replacingOccurrences(of: "origin/", with: "")) (as of the last fetch).")
        }
        if let ahead = SafeGit.output(SafeGit.tool, checkout, ["rev-list", "--count", "HEAD", "--not", "--remotes"]), let n = Int(ahead), n > 0 {
            facts.append("\(n) commit\(n == 1 ? " is" : "s are") not on GitHub. \(n == 1 ? "It stays" : "They stay") in the repo on branch “\(branch)”.")
        }
        return (facts, isMerged(upstream: upstream, gone: gone, tipInMain: inMain))
    }

    /// `git branch --merged` misses squash merges, so a branch counts as merged when GitHub deleted
    /// it or its tip is in the main branch. Only a pushed branch counts: a new one with no commits
    /// yet is also "in" the main branch.
    static func isMerged(upstream: String, gone: Bool, tipInMain: Bool) -> Bool {
        !upstream.isEmpty && (gone || tipInMain)
    }

    /// origin/HEAD is missing when the remote was added by hand rather than cloned.
    static func mainBranchRef(_ checkout: String) -> String? {
        if let head = SafeGit.output(SafeGit.tool, checkout, ["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"]) { return head }
        return ["origin/main", "origin/master"].first {
            SafeGit.run(SafeGit.tool, checkout, ["rev-parse", "--verify", "--quiet", "refs/remotes/" + $0])?.status == 0
        }
    }

    /// Worktrees that can go in one batch: safe by every check, and the branch is merged.
    static func finished(_ items: [Item]) -> [Item] {
        items.filter { item in
            guard item.group == .worktrees, item.verdict == .safe, item.merged, case .worktree = item.removal else { return false }
            return true
        }
    }

    static func finishedWorktrees(home: String) -> [Item] {
        let repos = mainRepos(home: home)
        let processes = runningProcesses()
        let all = repos.flatMap { worktrees(of: $0).map { worktreeItem($0, home: home, mainRepos: repos, processes: processes) } }
        return finished(all).map { item in
            var item = item
            item.bytes = size(item.path)
            return item
        }
    }

    /// Build folders git ignores, in a checkout (not inside node_modules and the like).
    static func buildFolders(in checkout: String, home: String, processes: [Process]) -> [Item] {
        var found: [String] = []
        let root = URL(fileURLWithPath: checkout)
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                          options: [], errorHandler: { _, _ in true }) else { return [] }
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
            let name = url.lastPathComponent
            if name == ".git" || walker.level > 4 {
                walker.skipDescendants()
                continue
            }
            if fileExistsAsFile(url.path + "/.git") {
                walker.skipDescendants()
                continue
            }
            if ShellSandbox.rebuildableNames.contains(name) {
                walker.skipDescendants()
                found.append(url.path)
            }
        }
        let repoName = (checkout as NSString).lastPathComponent
        let lastUsed = modified(checkout + "/.git/index") ?? modified(checkout)
        let busy = user(of: checkout, in: processes)
        return found.compactMap { path in
            let relative = String(path.dropFirst(checkout.count + 1))
            guard SafeGit.run(SafeGit.tool, checkout, ["check-ignore", "-q", "--", relative])?.status == 0 else { return nil }
            var reasons = [rebuildHint((path as NSString).lastPathComponent)]
            if let busy { reasons.insert("Something runs in this project right now (\(friendly(busy))).", at: 0) }
            return Item(group: .buildOutput, title: relative, place: "in \(repoName)", path: canonical(path),
                        verdict: busy == nil ? .safe : .check, reasons: reasons, removal: .delete, lastUsed: lastUsed)
        }
    }

    static func isIgnoredBuildFolder(_ path: String) -> Bool {
        guard let repo = ShellSandbox.repoRoot((path as NSString).deletingLastPathComponent) else { return false }
        let relative = String(path.dropFirst(canonical(repo).count + 1))
        return SafeGit.run(SafeGit.tool, repo, ["check-ignore", "-q", "--", relative])?.status == 0
    }

    static func fileExistsAsFile(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }

    static func rebuildHint(_ name: String) -> String {
        switch name {
        case "node_modules": "npm ci brings it back."
        case "target": "cargo build brings it back."
        case ".build": "swift build brings it back."
        case "Pods": "pod install brings it back."
        case ".gradle", ".cxx": "The next Android build brings it back."
        default: "Ignored by git. The next build brings it back."
        }
    }

    static func cacheItems(home: String) -> [Item] {
        var items: [Item] = []
        for cache in caches {
            let root = home + "/" + cache.relative
            guard FileManager.default.fileExists(atPath: root) else { continue }
            if cache.perChild {
                let names = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
                for name in names.sorted() where !name.hasPrefix(".") {
                    var st = stat()
                    let path = root + "/" + name
                    guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { continue }
                    // An app can be writing its cache right now, so those wait for a look.
                    let appCache = cache.relative == "Library/Caches"
                    items.append(Item(group: .caches, title: name, place: Doctor.shortPath(root, home: home), path: canonical(path),
                                      verdict: appCache ? .check : .safe, reasons: [cache.reason], removal: .delete, lastUsed: modified(path)))
                }
            } else {
                items.append(Item(group: .caches, title: cache.title, place: Doctor.shortPath(root, home: home), path: canonical(root),
                                  verdict: .safe, reasons: [cache.reason], removal: .delete, lastUsed: modified(root)))
            }
        }
        return items
    }

    static let claudeTempAge: TimeInterval = 3 * 24 * 3600
    static let minimumBytes: Int64 = 1_000_000
    static let sessionID = #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#

    static func claudeTempItems(processes: [Process]) -> [Item] {
        let root = claudeTempRoot
        let fm = FileManager.default
        var items: [Item] = []
        for project in ((try? fm.contentsOfDirectory(atPath: root)) ?? []).sorted() where project.hasPrefix("-") {
            let projectPath = root + "/" + project
            for session in ((try? fm.contentsOfDirectory(atPath: projectPath)) ?? []).sorted()
            where session.range(of: sessionID, options: .regularExpression) != nil {
                let path = projectPath + "/" + session
                var st = stat()
                guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { continue }
                var item = Item(group: .claudeTemp, title: projectName(project), place: "session " + session.prefix(8),
                                path: path, verdict: .check, reasons: [], removal: .trash, lastUsed: modified(path))
                if let process = user(of: path, in: processes) {
                    item.verdict = .keep
                    item.reasons.append("In use right now by \(friendly(process)).")
                }
                items.append(item)
            }
        }
        return items
    }

    /// "-Users-me-workspace-my-app" → "my-app"
    static func projectName(_ folder: String) -> String {
        if let range = folder.range(of: "-workspace-") { return String(folder[range.upperBound...]) }
        return folder.split(separator: "-").last.map(String.init) ?? folder
    }

    static func keptItems(home: String) -> [Item] {
        kept.compactMap { k in
            let path = home + "/" + k.relative
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            return Item(group: .kept, title: k.title, place: Doctor.shortPath(path, home: home), path: path,
                        verdict: .info, reasons: [k.reason], removal: .none,
                        without: k.relative == ".android/avd" ? avdSnapshotFolders(home: home) : [])
        }
    }

    // MARK: Removing

    struct Outcome {
        var removed: [String] = []
        var freed: Int64 = 0
        var problems: [String] = []
    }

    /// Runs only from the app, after Jan's click and Touch ID. Each item is checked again first.
    static func moveToTrash(_ url: URL) throws { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }

    static func remove(_ items: [Item], home: String, trash: (URL) throws -> Void = moveToTrash, simctl: Simctl = .system,
                       avdRunning: (String) -> Bool = avdIsRunning) -> Outcome {
        var outcome = Outcome()
        let repos = mainRepos(home: home)
        let processes = runningProcesses()
        let fm = FileManager.default
        for item in items {
            if let refusal = mayRemove(item, home: home, mainRepos: repos) {
                outcome.problems.append("\(item.title): not removed, \(refusal).")
                continue
            }
            let simulatorFolder = isSimulatorFolder(item.path, home: home)
            if item.removal == .delete, !isUnderCache(item.path, home: home), !simulatorFolder, !isIgnoredBuildFolder(item.path) {
                outcome.problems.append("\(item.title): not removed, git doesn't ignore it.")
                continue
            }
            if simulatorFolder || item.removal.isSimctl,
               let refusal = simulatorRefusal(item, home: home, simctl: simctl, avdRunning: avdRunning) {
                outcome.problems.append("\(item.title): not removed, \(refusal).")
                continue
            }
            if item.merged, case .worktree(let main, let admin) = item.removal,
               worktreeItem(WorktreeRecord(path: item.path, main: main, admin: admin), home: home, mainRepos: repos, processes: processes).verdict != .safe {
                outcome.problems.append("\(item.title): not removed, it changed since the scan. Scan again.")
                continue
            }
            if item.removal != .delete, let process = user(of: item.path, in: processes) {
                outcome.problems.append("\(item.title): not removed, \(friendly(process)) is using it.")
                continue
            }
            let before = item.bytes ?? size(item.path)
            do {
                switch item.removal {
                case .delete:
                    try fm.removeItem(atPath: item.path)
                case .trash:
                    try trash(URL(fileURLWithPath: item.path))
                case .worktree(let main, _):
                    for folder in buildFolders(in: item.path, home: home, processes: []) {
                        try? fm.removeItem(atPath: folder.path)
                    }
                    try trash(URL(fileURLWithPath: item.path))
                    _ = SafeGit.run(SafeGit.tool, main, ["worktree", "prune"], writes: true)
                case .simulator(let udid):
                    try simctl.deleteDevice(udid)
                case .runtime(let id):
                    try simctl.deleteRuntime(id)
                case .none:
                    continue
                }
                outcome.removed.append(item.path)
                outcome.freed += before
            } catch {
                outcome.problems.append("\(item.title): \(error.localizedDescription)")
            }
        }
        return outcome
    }

    static func freeSpace(home: String) -> (free: Int64, total: Int64)? {
        let url = URL(fileURLWithPath: home)
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
              let free = values.volumeAvailableCapacityForImportantUsage, let total = values.volumeTotalCapacity else { return nil }
        return (free, Int64(total))
    }
}
