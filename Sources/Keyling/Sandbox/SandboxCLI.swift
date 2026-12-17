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
              Switch Claude Code between the sandbox and popup-only, in ~/.claude/settings.json. Only from your
              own terminal; restart Claude Code sessions afterwards.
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

    static func run(_ args: [String], support: String = Support.folder.path, settings: String = Home.path + "/.claude/settings.json",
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
            return try switchSandbox(on: sub == "on", settings: settings)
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

    /// Renames the prefix's key in `env`, leaving every other byte of the file as it was.
    static func switchSandbox(on: Bool, settings: String) throws -> String {
        guard Uninstall.kind(settings) == .file, Uninstall.isDirect(settings), let data = FileManager.default.contents(atPath: settings) else {
            throw CLIError("\(Home.tilde(settings)) is missing, a link or not a file; edit it yourself (docs/setup.md)")
        }
        let (from, to) = on ? (parkedKey, Doctor.shellPrefixKey) : (Doctor.shellPrefixKey, parkedKey)
        let bytes = [UInt8](data)
        var parser = JSONSpanParser(bytes: bytes)
        guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any], let root = try? parser.parse() else {
            throw CLIError("\(Home.tilde(settings)) is not a JSON object")
        }
        guard case .object(let variables, _)? = root.member("env"), let member = variables.first(where: { $0.key == from }) else {
            if case .object(let variables, _)? = root.member("env"), variables.contains(where: { $0.key == to }) {
                return "The sandbox is already \(on ? "on" : "off").\n"
            }
            throw CLIError(on ? "no switched-off prefix in \(Home.tilde(settings)); add env.\(Doctor.shellPrefixKey) as docs/setup.md shows"
                              : "the sandbox is not on in \(Home.tilde(settings))")
        }
        var edited = bytes
        edited.replaceSubrange(member.range.lowerBound ..< member.range.lowerBound + from.utf8.count + 2, with: Array("\"\(to)\"".utf8))
        let mode = (try? FileManager.default.attributesOfItem(atPath: settings)[.posixPermissions] as? Int) ?? 0o600
        let temporary = settings + ".keyling-sandbox"
        unlink(temporary)
        guard FileManager.default.createFile(atPath: temporary, contents: Data(edited), attributes: [.posixPermissions: mode]),
              rename(temporary, settings) == 0 else {
            unlink(temporary)
            throw CLIError("could not write \(Home.tilde(settings))")
        }
        return on ? "Sandbox on: Claude Code runs Bash through keyling-shell. Restart open Claude Code sessions.\n"
                  : "Sandbox off (popup only). `keyling sandbox on` switches it back. Restart open Claude Code sessions.\n"
    }
}
