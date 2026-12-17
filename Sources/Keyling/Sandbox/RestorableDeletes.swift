import Darwin
import Foundation

/// Deletes that lose nothing: files git restores (tracked and unchanged since HEAD), files Claude
/// made recently that git doesn't track yet, and Claude Code's worktrees under `.claude/worktrees/`
/// with nothing uncommitted. A path it can't prove that for still asks: a repo root, anything in
/// `.git`, changed or ignored files, a missing path, a folder over `maxEntries`, or a git that is slow.
enum RestorableDeletes {
    static let maxEntries = 5000
    /// Sandboxed, a bigger delete asks even when git could restore it.
    static let maxSilentEntries = 500
    static let maxTargets = 200
    static let recentWindow: TimeInterval = 24 * 3600

    /// Untracked files born after this count as Claude's: the later of the Claude Code process's
    /// start and a day ago. A session can run for days, and the user makes files meanwhile too.
    static func cutoff(now: Date = Date()) -> Date {
        max(claudeStart() ?? .distantPast, now.addingTimeInterval(-recentWindow))
    }

    static func find(_ paths: [String], since: Date, deadline: Date, maxEntries: Int = maxEntries) -> Set<String> {
        guard paths.count <= maxTargets else { return [] }
        var found = Set<String>()
        var byRepo: [String: [(path: String, files: [String])]] = [:]
        var tops: [String: String?] = [:]
        for path in paths {
            if isClaudeWorktree(path) {
                if isClean(worktree: path, deadline: deadline) { found.insert(path) }
                continue
            }
            guard !path.split(separator: "/").contains(".git"), let kind = fileType(path) else { continue }
            let dir = kind == S_IFDIR ? path : (path as NSString).deletingLastPathComponent
            if tops[dir] == nil { tops[dir] = git(dir, ["rev-parse", "--show-toplevel"], deadline: deadline)
                .map { DeleteGuard.canonical($0.trimmingCharacters(in: .newlines)) } }
            guard let top = tops[dir] ?? nil, path.hasPrefix(top + "/") else { continue }
            guard let files = kind == S_IFDIR ? walk(path, deadline: deadline, maxEntries: maxEntries) : [path] else { continue }
            byRepo[top, default: []].append((path, files))
        }
        for (top, targets) in byRepo {
            let specs = targets.map { String($0.path.dropFirst(top.count + 1)) }
            guard let index = git(top, ["ls-files", "-z", "-v", "--"] + specs, deadline: deadline),
                  let changed = git(top, ["diff", "--name-only", "-z", "HEAD", "--"] + specs, deadline: deadline),
                  let untracked = git(top, ["ls-files", "-z", "--others", "--exclude-standard", "--"] + specs, deadline: deadline)
            else { continue }
            // `-v` tags: "H" cached; lowercase is assume-unchanged and "S" skip-worktree, where git
            // doesn't look at the file, so "unchanged" means nothing.
            var unchanged = Set<String>()
            for entry in index.split(separator: "\0") where entry.hasPrefix("H ") { unchanged.insert(String(entry.dropFirst(2))) }
            for entry in changed.split(separator: "\0") { unchanged.remove(String(entry)) }
            let new = Set(untracked.split(separator: "\0").map(String.init))
            for target in targets {
                let ok = target.files.allSatisfy { file in
                    let rel = String(file.dropFirst(top.count + 1))
                    if unchanged.contains(rel) { return true }
                    return new.contains(rel) && (birth(file).map { $0 >= since } ?? false)
                }
                if ok { found.insert(target.path) }
            }
        }
        return found
    }

    static func isClaudeWorktree(_ path: String) -> Bool {
        guard let r = path.range(of: "/.claude/worktrees/") else { return false }
        let name = path[r.upperBound...]
        return !name.isEmpty && !name.contains("/")
    }

    /// Nothing uncommitted, and every commit on a branch: removing the folder then loses nothing,
    /// since the branches live in the main repo.
    private static func isClean(worktree: String, deadline: Date) -> Bool {
        guard FileManager.default.fileExists(atPath: worktree + "/.git") else { return false }
        return git(worktree, ["status", "--porcelain"], deadline: deadline) == ""
            && git(worktree, ["log", "--oneline", "-n", "1", "HEAD", "--not", "--branches", "--remotes"], deadline: deadline) == ""
    }

    /// Every non-folder entry, or nil when it holds a `.git`, is too big, or the walk runs out of time.
    private static func walk(_ dir: String, deadline: Date, maxEntries: Int) -> [String]? {
        guard let walker = FileManager.default.enumerator(atPath: dir) else { return nil }
        var files: [String] = []
        var entries = 0
        while let rel = walker.nextObject() as? String {
            entries += 1
            guard entries <= maxEntries, Date() < deadline, (rel as NSString).lastPathComponent != ".git" else { return nil }
            let path = dir + "/" + rel
            if fileType(path) != S_IFDIR { files.append(path) }
        }
        return files
    }

    private static func fileType(_ path: String) -> mode_t? {
        var st = stat()
        return lstat(path, &st) == 0 ? st.st_mode & S_IFMT : nil
    }

    private static func birth(_ path: String) -> Date? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(st.st_birthtimespec.tv_sec))
    }

    /// `SafeGit`'s read, with a deadline: a huge or broken repo must not hold up the hook.
    private static func git(_ dir: String, _ args: [String], deadline: Date) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        p.arguments = ["-p", DeleteGuard.sandboxProfile(writable: "/var/empty/keyling-none"), SafeGit.tool, "-C", dir]
            + SafeGit.off + ["--literal-pathspecs"] + args
        p.environment = SafeGit.environment
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        var data = Data()
        let read = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            data = pipe.fileHandleForReading.readDataToEndOfFile()
            read.signal()
        }
        guard read.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow)) == .success else {
            p.terminate()
            return nil
        }
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    /// The nearest ancestor named `claude`: Claude Code, which runs this hook.
    private static func claudeStart() -> Date? {
        var pid = getppid()
        for _ in 0..<12 where pid > 1 {
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.size
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
            let name = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if name == "claude" {
                let t = info.kp_proc.p_un.__p_starttime
                return Date(timeIntervalSince1970: TimeInterval(t.tv_sec) + TimeInterval(t.tv_usec) / 1_000_000)
            }
            pid = info.kp_eproc.e_ppid
        }
        return nil
    }
}
