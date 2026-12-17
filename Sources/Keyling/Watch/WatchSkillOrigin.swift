import Foundation

/// Whether a repo file Watch looks at (a skill, command, workflow, MCP or editor config) came with
/// a clone or pull: every file in it is as committed in HEAD, and the commit that last changed it
/// is on the remote's default branch. Not HEAD alone, nor a remote branch at large: a worm commits
/// locally, and an agent can push a branch of its own and track it.
enum WatchSkillOrigin {
    /// Files macOS drops into folders by itself.
    static let ignoredNames: Set = [".DS_Store"]
    static let defaultBranch = "refs/remotes/origin/HEAD"

    /// The checkout a watched repo path belongs to, and the path within it.
    static func split(_ path: String) -> (checkout: String, relative: String)? {
        if let file = WatchDevHooks.repoFiles.first(where: { path.hasSuffix("/" + $0) }) {
            return (String(path.dropLast(file.count + 1)), file)
        }
        // A workflow in a Claude Code worktree (repo/.claude/worktrees/x/.github/…) belongs to x.
        let marker = path.contains("/.github/workflows/") ? "/.github/" : "/.claude/"
        guard let end = path.range(of: marker, options: .backwards) else { return nil }
        return (String(path[..<end.lowerBound]), String(path[end.lowerBound...].dropFirst()))
    }

    static func cameFromRemote(_ path: String) -> Bool {
        guard let (checkout, relative) = split(path),
              let tree = committedBlobs(checkout: checkout, relative: relative), !tree.isEmpty,
              let onDisk = regularFiles(path, relative: relative), Set(onDisk) == Set(tree.keys),
              let hashes = git(checkout, ["hash-object", "--no-filters", "--"] + onDisk.map { checkout + "/" + $0 }),
              hashes.split(separator: "\n").map(String.init) == onDisk.map({ tree[$0] }),
              let commit = git(checkout, ["rev-list", "-1", "HEAD", "--", relative]), !commit.isEmpty else { return false }
        return git(checkout, ["merge-base", "--is-ancestor", commit, defaultBranch]) != nil
    }

    /// What the remote's default branch has at `path`: a file's content, empty data for a folder,
    /// nil when it has nothing there.
    static func onDefaultBranch(_ path: String) -> Data? {
        guard let (checkout, relative) = split(path) else { return nil }
        let object = defaultBranch + ":" + relative
        switch git(checkout, ["cat-file", "-t", object]) {
        case "blob": return WatchGitConfig.git(checkout, SafeGit.off + ["cat-file", "blob", object])
        case "tree": return Data()
        default: return nil
        }
    }

    /// Path relative to the checkout → blob id, for the regular files HEAD has under `relative`.
    /// Nil when HEAD holds anything else there (a link, a submodule).
    static func committedBlobs(checkout: String, relative: String) -> [String: String]? {
        guard let listing = git(checkout, ["ls-tree", "-r", "-z", "--full-tree", "HEAD", "--", relative]) else { return nil }
        var blobs: [String: String] = [:]
        for entry in listing.split(separator: "\0") {
            // `<mode> <type> <id>\t<path>`
            let parts = entry.split(separator: "\t", maxSplits: 1)
            let meta = parts.first?.split(separator: " ") ?? []
            guard parts.count == 2, meta.count == 3, ["100644", "100755"].contains(meta[0]) else { return nil }
            blobs[String(parts[1])] = String(meta[2])
        }
        return blobs
    }

    /// The regular files at `path` (a file or a folder), relative to the checkout, sorted. Nil
    /// when it holds a link or something unreadable.
    static func regularFiles(_ path: String, relative: String) -> [String]? {
        var isFolder: ObjCBool = false
        let fm = FileManager.default
        guard fm.fileExists(atPath: path, isDirectory: &isFolder) else { return nil }
        if (try? fm.destinationOfSymbolicLink(atPath: path)) != nil { return nil }
        guard isFolder.boolValue else { return [relative] }
        guard let items = try? fm.subpathsOfDirectory(atPath: path) else { return nil }
        var out: [String] = []
        for item in items.sorted() where !ignoredNames.contains((item as NSString).lastPathComponent) {
            guard let type = try? fm.attributesOfItem(atPath: path + "/" + item)[.type] as? FileAttributeType else { return nil }
            if type == .typeDirectory { continue }
            guard type == .typeRegular else { return nil }
            out.append(relative + "/" + item)
        }
        return out
    }

    /// These only read objects and refs: unlike status, diff or log they start no fsmonitor,
    /// filter, textconv or signature check the repo's config names.
    static func git(_ checkout: String, _ args: [String]) -> String? {
        WatchGitConfig.git(checkout, SafeGit.off + args).map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .newlines) }
    }
}
