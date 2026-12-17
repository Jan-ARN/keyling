import Foundation

/// The dev-hook places the 2025-26 supply-chain attacks reached that the first dev-hook kinds
/// didn't cover: a repo's GitHub Actions workflows (Shai-Hulud adds one that sends secrets out),
/// what installed Claude Code plugins run, browser extensions (malicious Firefox add-ons,
/// December 2026), the scripts a `core.hooksPath` folder holds, and MCP servers that `npx` or
/// `uvx` fetch fresh on every start.
extension WatchDevHooks {
    // MARK: Workflows

    static func workflowPaths(checkout: String, files: WatchFileSource) -> [String] {
        (files.list(checkout + "/.github/workflows") ?? []).filter { $0.hasSuffix(".yml") || $0.hasSuffix(".yaml") }
    }

    // MARK: Claude Code plugins

    /// Not a file: one baseline key per installed plugin, so an update (a new install folder)
    /// compares with the version before.
    static func pluginKey(home: String, id: String) -> String { home + "/.claude/plugins/installed/" + id }

    static func installedPlugins(home: String) -> String { home + "/.claude/plugins/installed_plugins.json" }

    /// Plugin id → (install folder, version) from Claude Code's own record.
    static func pluginInstalls(_ data: Data) -> [(id: String, path: String, version: String)] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let plugins = json["plugins"] as? [String: Any] else { return [] }
        return plugins.sorted { $0.key < $1.key }.compactMap { id, value in
            guard let first = (value as? [[String: Any]])?.first, let path = first["installPath"] as? String else { return nil }
            return (id, path, first["version"] as? String ?? "?")
        }
    }

    /// Files whose change changes what Claude Code runs on its own: hook and MCP declarations.
    static let pluginDeclarations: Set = ["hooks.json", ".mcp.json", "plugin.json"]
    static let pluginSkippedFolders: Set = ["node_modules", ".git", ".in_use", "tests", "test", "docs", "third_party", "evals", "assets"]

    /// Three lines per plugin: its version, a hash of its hook and MCP declarations, and a hash of
    /// the scripts and skills those run. An update changes the version with them; an edit in place
    /// changes only a hash.
    static func pluginLines(id: String, folder: String, version: String, files: WatchFileSource, pins: WatchProgramPins) -> [String] {
        var declarations: [String] = [], runnable: [String] = []
        var queue = [(folder, 0)]
        var seen = 0
        while let (dir, depth) = queue.popLast(), seen < 400 {
            for path in (files.list(dir) ?? []).sorted() {
                let name = (path as NSString).lastPathComponent
                if files.entry(path) == .directory {
                    if depth < 4, !pluginSkippedFolders.contains(name) { queue.append((path, depth + 1)) }
                    continue
                }
                let isDeclaration = pluginDeclarations.contains(name)
                let ext = (name as NSString).pathExtension.lowercased()
                // Only a file without an extension is opened to look for `#!`: plugins ship images and databases.
                let runs = scriptExtensions.contains(ext) || ext.isEmpty && isScript(path, files: files)
                guard isDeclaration || name == "SKILL.md" || runs else { continue }
                seen += 1
                // plugin.json names the version too; only what it starts counts.
                let print = name == "plugin.json" ? files.read(path).map(pluginManifestRuns) : pins.fingerprint(path)
                let line = String(path.dropFirst(folder.count)) + " " + (print ?? "-")
                if isDeclaration { declarations.append(line) } else { runnable.append(line) }
            }
        }
        let digest = { (lines: [String]) in String(Hex.sha256(lines.sorted().joined(separator: "\n")).prefix(16)) }
        return ["plugin \(id) version \(version)", "plugin \(id) hooks \(digest(declarations))", "plugin \(id) files \(digest(runnable))"]
    }

    static func pluginManifestRuns(_ data: Data) -> String {
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return Hex.sha256(["hooks", "mcpServers"].map { json[$0].map(compact) ?? "" }.joined(separator: "\n"))
    }

    // MARK: Browser extensions

    static let chromiumBrowsers = ["Google/Chrome", "BraveSoftware/Brave-Browser", "Vivaldi", "Arc/User Data", "Microsoft Edge"]
        + chromiumBrowsersSince8
    static let chromiumBrowsersSince8 = ["Chromium", "com.operasoftware.Opera"]

    /// Each Chromium profile's `Extensions` and each Firefox profile's `extensions` folder.
    static func browserExtensionDirs(home: String, files: WatchFileSource) -> [String] {
        let support = home + "/Library/Application Support/"
        // Opera's default profile is the browser folder itself.
        let chromium = chromiumBrowsers.flatMap { browser in
            ([support + browser] + (files.list(support + browser) ?? [])).map { $0 + "/Extensions" }
        }
        let firefox = (files.list(support + "Firefox/Profiles") ?? []).map { $0 + "/extensions" }
        return (chromium + firefox).filter { files.entry($0) == .directory }.sorted()
    }

    /// `ext <id>` per extension (new only when a new one arrives) and `<id> <version>` (new on every
    /// update): Chromium keeps one folder per version, Firefox one `.xpi`, compared by its hash.
    static func browserExtensionLines(dir: String, files: WatchFileSource, pins: WatchProgramPins) -> [String] {
        var out = Set<String>()
        for entry in files.list(dir) ?? [] {
            let name = (entry as NSString).lastPathComponent
            guard !name.hasPrefix("."), !["Temp", "staged", "trash"].contains(name) else { continue }
            if dir.hasSuffix("/Extensions") {
                out.insert("ext " + name)
                for version in files.list(entry) ?? [] where !(version as NSString).lastPathComponent.hasPrefix(".") {
                    out.insert(name + " " + (version as NSString).lastPathComponent)
                }
            } else {
                let id = name.hasSuffix(".xpi") ? String(name.dropLast(4)) : name
                out.insert("ext " + id)
                if let print = pins.fingerprint(entry) { out.insert(id + " " + print.prefix(23)) }
            }
        }
        return out.sorted()
    }

    static func isBrowserExtensionUpdate(_ c: WatchAutostartChange) -> Bool {
        kind(of: c.path) == .browserExtensions && c.kind == .changed && !c.shows.isEmpty && !c.shows.contains { $0.hasPrefix("ext ") }
    }

    // MARK: core.hooksPath

    /// `pinned <file> <hash>` for each hook script in the folder a `core.hooksPath` line names, so
    /// a changed hook alerts like a changed hook program. `checkout` resolves a relative folder.
    static func hooksPathPins(_ lines: [String], checkout: String?, home: String, files: WatchFileSource, pins: WatchProgramPins) -> [String] {
        lines.flatMap { line -> [String] in
            guard let eq = line.firstIndex(of: "=") else { return [] }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            guard key == "hookspath" || key == "core.hookspath" else { return [] }
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            guard let dir = pins.expand(value, folder: checkout, home: home) else { return [] }
            return (files.list(dir) ?? []).sorted().prefix(64).compactMap { path in
                let name = (path as NSString).lastPathComponent
                guard !name.hasPrefix("."), !name.hasSuffix(".sample"), files.entry(path) != .directory,
                      let print = pins.fingerprint(path) else { return nil }
                return pins.line(path, print, folder: checkout)
            }
        }
    }

    // MARK: Unpinned MCP servers

    static let packageRunners: Set = ["npx", "uvx", "bunx", "pnpx"]

    /// The servers in `mcp …` lines that a package runner fetches without an exact version.
    static func unpinnedServers(_ lines: [String]) -> [String] {
        lines.compactMap { line in
            guard line.hasPrefix("mcp "), let colon = line.range(of: ": ") else { return nil }
            let words = line[colon.upperBound...].split(separator: " ").map(String.init)
            guard let runner = words.first.map({ ($0 as NSString).lastPathComponent }), packageRunners.contains(runner),
                  let package = packageOperand(Array(words.dropFirst())) else { return nil }
            return isPinned(package) ? nil : String(line[line.index(line.startIndex, offsetBy: 4)..<colon.lowerBound])
        }
    }

    /// The package a runner starts: `--package`/`--from` value, else the first operand.
    static func packageOperand(_ args: [String]) -> String? {
        var i = 0
        while i < args.count {
            let a = args[i]
            if ["-p", "--package", "--from"].contains(a), i + 1 < args.count { return args[i + 1] }
            if a.hasPrefix("--package=") || a.hasPrefix("--from=") { return String(a.split(separator: "=", maxSplits: 1)[1]) }
            if !a.hasPrefix("-") { return a }
            i += 1
        }
        return nil
    }

    /// `name@1.2.3`, `@scope/name@1.2.3`, `name==1.2.3`; not `@latest`, a range or no version.
    static func isPinned(_ spec: String) -> Bool {
        if let eq = spec.range(of: "==") { return spec[eq.upperBound...].first?.isNumber == true }
        guard let at = spec.lastIndex(of: "@"), at != spec.startIndex else { return false }
        let version = spec[spec.index(after: at)...]
        return version.first?.isNumber == true && version.allSatisfy { $0.isNumber || $0 == "." || $0.isLetter || $0 == "-" }
    }
}
