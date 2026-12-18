import Foundation

/// Files and folders the user protects, each against delete, change or both, and optionally
/// watched: Watch alerts when a program that isn't the user's opens or changes it.
///
/// A delete counts when it removes the entry or a folder above it, and for a folder also anything
/// inside. A change counts for the entry and anything inside it. The hooks catch what agents do
/// through Claude Code; Watch notices the rest afterwards. Adding needs nothing, removing or
/// loosening an entry needs Touch ID, and agents may do neither through the CLI.
struct ProtectedPath: Codable, Equatable, Identifiable {
    var path: String
    var delete: Bool
    var change: Bool
    var watch: Bool
    var id: String { path }

    var summary: String {
        [delete ? "delete" : nil, change ? "change" : nil, watch ? "watch" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    /// True when `other` protects at least as much.
    func isCovered(by other: ProtectedPath) -> Bool {
        (!delete || other.delete) && (!change || other.change) && (!watch || other.watch)
    }
}

enum ProtectedPaths {
    static let fileName = "protected.json"
    static var url: URL { Support.folder.appendingPathComponent(fileName) }

    /// What a new install protects: the home folder's own document folders, and the npm and bun
    /// settings that hold the release-age cooldown.
    static func defaults(home: String) -> [ProtectedPath] {
        ["Documents", "Desktop"].map { ProtectedPath(path: home + "/" + $0, delete: true, change: false, watch: false) }
            // npm and bun read these on every run, so watching them for opens would alert on every install.
            + [".npmrc", ".bunfig.toml"].map { ProtectedPath(path: home + "/" + $0, delete: true, change: true, watch: false) }
    }

    /// Missing: the defaults. Broken: the defaults too, so a damaged file never turns protection off.
    static func load(from url: URL = url, home: String = Home.path) -> [ProtectedPath] {
        guard let data = FileManager.default.contents(atPath: url.path),
              let list = try? JSONDecoder().decode([ProtectedPath].self, from: data) else { return defaults(home: home) }
        return list
    }

    static func save(_ list: [ProtectedPath], to url: URL = url) throws {
        if url == Self.url { try Support.ensureFolder() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(list.sorted { $0.path < $1.path }).write(to: url, options: .atomic)
        chmod(url.path, 0o600)
    }

    /// The real path, so a link and its target are one entry. The home folder and `/` hold too much.
    static func normalized(_ path: String, home: String = Home.path) throws -> String {
        let expanded = path == "~" || path.hasPrefix("~/") ? home + path.dropFirst() : path
        let absolute = expanded.hasPrefix("/") ? expanded : FileManager.default.currentDirectoryPath + "/" + expanded
        let real = DeleteGuard.canonical(URL(fileURLWithPath: absolute).standardized.path)
        guard real != "/", real != DeleteGuard.canonical(home) else { throw CLIError("\(real) holds too much: pick a file or folder inside it") }
        return real
    }

    /// Replaces the entry for the same path. Returns whether that loosens it, which needs Touch ID.
    static func setting(_ entry: ProtectedPath, in list: [ProtectedPath]) -> (list: [ProtectedPath], loosens: Bool) {
        let old = list.first { $0.path == entry.path }
        let loosens = old.map { !$0.isCovered(by: entry) } ?? false
        let kept = list.filter { $0.path != entry.path }
        return (entry.delete || entry.change || entry.watch ? kept + [entry] : kept, loosens)
    }

    // MARK: Matching (APFS ignores case)

    static func isSameOrInside(_ path: String, _ folder: String) -> Bool {
        let path = path.lowercased(), folder = folder.lowercased()
        return path == folder || path.hasPrefix(folder + "/")
    }

    /// The entry a delete of `target` would remove: the entry itself, one inside it, or one inside the target.
    static func deleteHit(_ target: String, in list: [ProtectedPath]) -> ProtectedPath? {
        list.first { $0.delete && (isSameOrInside(target, $0.path) || isSameOrInside($0.path, target)) }
    }

    static func changeHit(_ path: String, in list: [ProtectedPath]) -> ProtectedPath? {
        list.first { $0.change && isSameOrInside(path, $0.path) }
    }

    // MARK: CLI

    static let usage = """
      keyling protect add <path> [--delete] [--change] [--watch]
          Protects a file or folder. Without flags: against delete and change. --watch: Watch alerts
          when a program that isn't yours opens or changes it.
      keyling protect remove <path>
          Stops protecting it. Asks for Touch ID; only from your own terminal or the app.
      keyling protect list
          Lists what is protected, with the projects in your code folders, which always are.
    """

    static func run(_ raw: [String], caller: CallerInfo = Callers.describe(pid: getpid())) throws -> String {
        let flags = Set(raw.dropFirst().filter { $0.hasPrefix("--") })
        let words = Array(raw.dropFirst().filter { !$0.hasPrefix("--") })
        guard flags.isSubset(of: ["--delete", "--change", "--watch"]) else { throw CLIError("usage:\n" + usage, kind: .usage) }
        switch (raw.first, words.count) {
        case ("list", 0):
            return listing(load())
        case ("add", 1), ("remove", 1):
            guard caller.callerClass != .claudeCode else {
                throw CLIError("only the user changes what Keyling protects; tell them the command", kind: .refused)
            }
            let path = try normalized(words[0])
            let list = load()
            if raw.first == "remove" {
                guard list.contains(where: { $0.path == path }) else { return "\(path) is not on the list\n" }
                try TouchID.confirm("stop protecting \(Home.tilde(path))")
                try save(list.filter { $0.path != path })
                return "no longer protected: \(Home.tilde(path))\n"
            }
            let both = flags.subtracting(["--watch"]).isEmpty
            let entry = ProtectedPath(path: path, delete: both || flags.contains("--delete"), change: both || flags.contains("--change"),
                                      watch: flags.contains("--watch"))
            let (updated, loosens) = setting(entry, in: list)
            if loosens { try TouchID.confirm("protect \(Home.tilde(path)) less") }
            try save(updated)
            return "protected: \(Home.tilde(path)) (\(entry.summary))\n"
        default:
            throw CLIError("usage:\n" + usage, kind: .usage)
        }
    }

    static func listing(_ list: [ProtectedPath], codeFolders: [String] = CodeFolders.absolute()) -> String {
        var out = list.sorted { $0.path < $1.path }.map { "\(Home.tilde($0.path))  (\($0.summary))" }
        out += codeFolders.map { "\(Home.tilde($0))/<every project>  (delete, and git discarding uncommitted work)" }
        return out.joined(separator: "\n") + "\n"
    }
}
