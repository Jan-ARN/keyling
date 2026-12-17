import Foundation

/// `keyling sandbox`: folder names in the code folders where the user lets deletes go without a
/// pass (generated code, like the build folders), and the switch between sandbox and popup-only.
/// The list lives in Keyling's support folder, which the sandbox keeps agents from writing.
enum SandboxCLI {
    static let allowedFileName = "sandbox-allowed.json"
    /// Where Claude Code's settings keep the prefix while the sandbox is off, so `on` can put it back.
    static let parkedKey = "KEYLING_SHELL_PREFIX_OFF"

    static let usage = """
          keyling sandbox list | allow <folder> | remove <folder>
              Folder names in your code folders (e.g. src/generated) where deletes go without a popup, like
              node_modules. allow runs only from your own terminal.
          keyling sandbox on | off
              Switch Claude Code between the sandbox and popup-only, in ~/.claude/settings.json; `on` also sets
              the sandbox up the first time. Only from your own terminal; restart Claude Code sessions afterwards.
        """

    static func loadAllowed(support: String = Support.folder.path) -> [String] {
        guard let data = FileManager.default.contents(atPath: support + "/" + allowedFileName),
              let names = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return names.filter { (try? validated($0)) != nil }
    }

    static func saveAllowed(_ names: [String], support: String = Support.folder.path) throws {
        if support == Support.folder.path { try Support.ensureFolder() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        let path = support + "/" + allowedFileName
        try encoder.encode(names).write(to: URL(fileURLWithPath: path), options: .atomic)
        chmod(path, 0o600)
    }

    /// A relative folder name, matched below a project in a code folder. Not git's folder and
    /// not a safety folder: those stay guarded whatever this list says.
    static func validated(_ name: String) throws -> String {
        let name = name.hasSuffix("/") ? String(name.dropLast()) : name
        _ = try CodeFolders.validated(name)
        let parts = name.lowercased().split(separator: "/")
        guard !parts.contains(where: { [".git", ".claude", ".husky", ".cursor", ".gemini"].contains($0) }) else {
            throw CLIError("\(name) holds safety files; it stays guarded")
        }
        return name
    }

    static func run(_ args: [String], support: String = Support.folder.path, home: String = Home.path, settings: String? = nil,
                    isUser: () -> Bool = isUsersTerminal) throws -> String {
        let usageError = CLIError("usage:\n" + usage, kind: .usage)
        guard let sub = args.first else { throw usageError }
        let names = loadAllowed(support: support)
        switch (sub, args.count) {
        case ("list", 1):
            let folders = CodeFolders.load().map { "~/" + $0 }.joined(separator: ", ")
            return "Code folders (deletes need a pass): \(folders)\n"
                + (names.isEmpty ? "No folders allowed.\n" : "Deletes go without a popup in folders named:\n"
                    + names.map { "  " + $0 + "\n" }.joined())
        case ("allow", 2):
            guard isUser() else { throw refusal("allow") }
            let name = try validated(args[1])
            guard !names.contains(name) else { return "\(name) is already allowed.\n" }
            try saveAllowed(names + [name], support: support)
            return "Deletes in folders named \(name) inside your code folders now go without a popup.\n"
        case ("remove", 2):
            let name = args[1].hasSuffix("/") ? String(args[1].dropLast()) : args[1]
            guard names.contains(name) else { throw CLIError("\(name) is not in the list", kind: .usage) }
            try saveAllowed(names.filter { $0 != name }, support: support)
            return "Deletes in folders named \(name) need a pass again.\n"
        case ("on", 1), ("off", 1):
            guard isUser() else { throw refusal(sub) }
            let link = settings ?? home + "/.claude/settings.json"
            guard let target = editTarget(link) else {
                throw CLIError("\(Home.tilde(link, home: home)) is a link that leads nowhere, or not a file; edit it yourself (docs/setup.md)")
            }
            let linked = target == link ? "" : "\(Home.tilde(link, home: home)) links to \(Home.tilde(target, home: home)); changed there.\n"
            return try linked + switchSandbox(on: sub == "on", settings: target, home: home)
        default:
            throw usageError
        }
    }

    private static func refusal(_ sub: String) -> CLIError {
        CLIError("keyling sandbox \(sub) runs only from the user's own terminal. Ask the user to run it.", kind: .needsUser)
    }

    /// The uninstall rule: not Claude Code, and a terminal app Keyling knows or a person at a tty.
    static func isUsersTerminal() -> Bool {
        guard ProcessInfo.processInfo.environment["KEYLING_SANDBOX"] != "1" else { return false }
        let caller = Callers.describe(pid: getpid()).callerClass
        return caller == .human || (caller != .claudeCode && isatty(0) == 1)
    }

    /// The file a switch lands in: the settings file, or, when it or its folder is a link
    /// (dotfiles), the file the link leads to, so the link stays. nil when a link leads nowhere.
    /// (fix/proxy-watch-findings adds `ClaudeSettings.editTarget` for setup and uninstall; once
    /// both are merged this should use it.)
    static func editTarget(_ settings: String) -> String? {
        if Uninstall.kind(settings) == .file && Uninstall.isDirect(settings) { return settings }
        let folder = (settings as NSString).deletingLastPathComponent
        let target: String? = switch Uninstall.kind(settings) {
        case .missing where Uninstall.kind(folder) == .missing: settings
        case .missing: Doctor.resolvedPath(folder).map { $0 + "/" + (settings as NSString).lastPathComponent }
        case .file, .link: Doctor.resolvedPath(settings)
        case .folder, .other: nil
        }
        return target.flatMap { [.file, .missing].contains(Uninstall.kind($0)) ? $0 : nil }
    }

    /// Renames the prefix's key in `env`, leaving every other byte of the file as it was. Turning
    /// it on with no prefix set aside writes sandbox mode as `keyling setup claude` does.
    static func switchSandbox(on: Bool, settings: String, home: String) throws -> String {
        let restart = "Restart open Claude Code sessions.\n"
        let (from, to) = on ? (parkedKey, Doctor.shellPrefixKey) : (Doctor.shellPrefixKey, parkedKey)
        let data = Uninstall.kind(settings) == .file ? FileManager.default.contents(atPath: settings) : nil
        let variables = Doctor.settingsObject(data)?["env"] as? [String: Any] ?? [:]
        if on, variables[from] == nil, variables[to] == nil {
            let plan = try ClaudeSetup.prepare(settings: settings, home: home, mode: .sandbox)
            try ClaudeSetup.write(plan, settings: settings)
            return "Sandbox on: Claude Code runs Bash through keyling-shell. In \(Home.tilde(settings, home: home)):\n"
                + plan.changes.map { "  " + $0 + "\n" }.joined() + restart
        }
        guard Uninstall.kind(settings) == .file, Uninstall.isDirect(settings), let data else {
            throw CLIError("\(Home.tilde(settings, home: home)) is missing, a link or not a file; edit it yourself (docs/setup.md)")
        }
        let bytes = [UInt8](data)
        var parser = JSONSpanParser(bytes: bytes)
        guard Doctor.settingsObject(data) != nil, let root = try? parser.parse() else {
            throw CLIError("\(Home.tilde(settings, home: home)) is not a JSON object")
        }
        guard case .object(let members, _)? = root.member("env"), let member = members.first(where: { $0.key == from }) else {
            if variables[to] != nil { return "The sandbox is already \(on ? "on" : "off").\n" }
            throw CLIError("the sandbox is not on in \(Home.tilde(settings, home: home))")
        }
        var edited = bytes
        edited.replaceSubrange(member.range.lowerBound ..< member.range.lowerBound + from.utf8.count + 2, with: Array("\"\(to)\"".utf8))
        try ClaudeSettings.write(Data(edited), to: settings)
        return on ? "Sandbox on: Claude Code runs Bash through keyling-shell. " + restart
                  : "Sandbox off (popup only). `keyling sandbox on` switches it back. " + restart
    }
}
