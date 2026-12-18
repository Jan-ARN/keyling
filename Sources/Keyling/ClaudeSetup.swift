import Foundation

/// `keyling setup claude [--mode on|off]`: writes Keyling's env and hook entries into
/// Claude Code's settings, the counterpart of what `keyling uninstall` takes out. Like uninstall it
/// edits the file in place: Keyling's entries are cut or added, every other byte stays.
enum ClaudeSetup {
    enum Mode: String, CaseIterable {
        case on, off

        /// The modes before the shell sandbox was removed both mean on now.
        init?(named name: String) {
            self.init(rawValue: ["sandbox", "popup"].contains(name) ? "on" : name)
        }
    }

    struct Hook: Equatable {
        var event: String
        var matcher: String?
        /// Tools the matcher must cover for the hook to count as set up.
        var tools: [String]
        var command: String
        /// Words after the command, as in `rules --brief`.
        var arguments: String? = nil
        var timeout: Int?
        var purpose: String
    }

    static let deleteGuard = Hook(event: "PreToolUse", matcher: "Bash|Write|Edit|MultiEdit|NotebookEdit|Read|Grep|Glob",
                                  tools: ["Bash", "Write", "Edit", "MultiEdit", "NotebookEdit", "Read", "Grep", "Glob"],
                                  command: DeleteGuard.command, timeout: nil,
                                  purpose: "asks you before Claude deletes or changes what you protect, or reads a secret file")
    static let promptCheck = Hook(event: "UserPromptSubmit", matcher: nil, tools: [], command: PromptGuard.command, timeout: nil,
                                  purpose: "stops prompts that contain a key")
    static func hooks(_ mode: Mode) -> [Hook] {
        mode == .on ? [deleteGuard, promptCheck] : []
    }

    /// Hooks run with a fixed PATH, so the program is named in full; the shell expands `~`.
    static let program = "~/.local/bin/keyling"

    struct Plan: Equatable {
        var edited: Data
        /// "+ …" and "- …" lines; empty when the settings are already in this mode.
        var changes: [String]
    }

    // MARK: Plan (pure)

    /// The settings in `mode`. `data` nil is a missing file. Throws when the settings are not a JSON
    /// object. Keyling's old shell prefix and sandbox hooks go in either mode.
    static func plan(_ data: Data?, mode: Mode, home: String, resolve: @escaping (String) -> String? = Doctor.resolvedPath) throws -> Plan {
        let original = data ?? Data("{}\n".utf8)
        guard let object = Doctor.settingsObject(original) else { throw CLIError("~/.claude/settings.json is not a JSON object") }
        let wanted = hooks(mode)
        let selection = ClaudeSettings.Selection(
            env: { key, value in ClaudeSettings.isOwnPrefix(key, value) },
            hook: { event, matcher, hook in
                guard let command = ClaudeSettings.hookCommand(hook), let name = Doctor.keylingHook(command) else { return false }
                return !wanted.contains { wanted in
                    wanted.event == event && wanted.command == name && conforms(command, matcher: matcher, to: wanted, home: home, resolve: resolve)
                }
            })
        var changes = removals(object, selection: selection)
        var bytes = [UInt8](original)
        if case .edited(let cut)? = ClaudeSettings.removingKeyling(original, selection) { bytes = [UInt8](cut) }

        for hook in wanted {
            let present = Doctor.hookEntries(Doctor.settingsObject(Data(bytes)) ?? [:], event: hook.event)
                .contains { Doctor.keylingHook($0.command) == hook.command }
            guard !present else { continue }
            bytes = try insert(item: group(hook), at: ["hooks", hook.event], in: bytes)
            changes.append("+ \(hook.event)\(hook.matcher.map { " (\($0))" } ?? ""): keyling \(hook.command)"
                + (hook.arguments.map { " " + $0 } ?? "") + " (\(hook.purpose))")
        }
        guard !changes.isEmpty else { return Plan(edited: original, changes: []) }
        let edited = Data(bytes)
        guard Doctor.settingsObject(edited) != nil else { throw CLIError("could not edit ~/.claude/settings.json; nothing was changed") }
        return Plan(edited: edited, changes: changes)
    }

    /// A full path that leads to the installed app, and a matcher that covers every tool the hook guards.
    static func conforms(_ command: String, matcher: String?, to hook: Hook, home: String, resolve: (String) -> String?) -> Bool {
        let path = Doctor.hookProgram(command, home: home)
        return path.hasPrefix("/") && resolve(path) != nil && resolve(path) == resolve(Doctor.installedBinary(home: home))
            && hook.tools.allSatisfy { Doctor.matches(matcher, tool: $0) }
    }

    /// What the selection will cut, as "- …" lines.
    private static func removals(_ object: [String: Any], selection: ClaudeSettings.Selection) -> [String] {
        var lines: [String] = []
        for (key, value) in (object["env"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let text = value as? String, selection.env(key, .string(text, 0..<0)) else { continue }
            lines.append("- env \(key) (Keyling's old shell sandbox)")
        }
        for event in (object["hooks"] as? [String: Any] ?? [:]).keys.sorted() {
            for entry in Doctor.hookEntries(object, event: event) {
                let hook = JSONSpan.object([("command", 0..<0, .string(entry.command, 0..<0))], 0..<0)
                guard selection.hook(event, entry.matcher, hook) else { continue }
                lines.append("- \(event)\(entry.matcher.map { " (\($0))" } ?? ""): \(entry.command)")
            }
        }
        return lines
    }

    private static func group(_ hook: Hook) -> Node {
        var entry: [(String, Node)] = [("type", .string("command")),
                                       ("command", .string(program + " " + hook.command + (hook.arguments.map { " " + $0 } ?? "")))]
        if let timeout = hook.timeout { entry.append(("timeout", .number(timeout))) }
        var members: [(String, Node)] = hook.matcher.map { [("matcher", .string($0))] } ?? []
        members.append(("hooks", .array([.object(entry)])))
        return .object(members)
    }

    // MARK: Inserting

    indirect enum Node {
        case object([(String, Node)])
        case array([Node])
        case string(String)
        case number(Int)

        /// Pretty, in the file's indentation; an object of plain values stays on one line.
        func render(indent: String, unit: String) -> String {
            switch self {
            case .string(let text):
                let encoder = JSONEncoder()
                encoder.outputFormatting = .withoutEscapingSlashes
                return String(decoding: (try? encoder.encode(text)) ?? Data("\"\"".utf8), as: UTF8.self)
            case .number(let n): return String(n)
            case .array(let items):
                if items.count == 1, case .object = items[0], items[0].isFlat { return "[" + items[0].render(indent: indent, unit: unit) + "]" }
                let inner = indent + unit
                return "[\n" + items.map { inner + $0.render(indent: inner, unit: unit) }.joined(separator: ",\n") + "\n" + indent + "]"
            case .object(let members):
                if isFlat { return "{ " + members.map { Node.string($0.0).render(indent: "", unit: "") + ": " + $0.1.render(indent: "", unit: "") }.joined(separator: ", ") + " }" }
                let inner = indent + unit
                return "{\n" + members.map { inner + Node.string($0.0).render(indent: "", unit: "") + ": " + $0.1.render(indent: inner, unit: unit) }
                    .joined(separator: ",\n") + "\n" + indent + "}"
            }
        }

        var isFlat: Bool {
            guard case .object(let members) = self else { return false }
            return members.allSatisfy { if case .string = $0.1 { true } else if case .number = $0.1 { true } else { false } }
        }
    }

    /// Adds `key: value` to the object at `path` (keys from the root), making the containers on the way.
    static func insert(member key: String, _ value: Node, at path: [String], in bytes: [UInt8]) throws -> [UInt8] {
        try insert(.object([(key, value)]), at: path, in: bytes)
    }

    /// Appends `item` to the array at `path`, making it (and the containers on the way) when missing.
    static func insert(item: Node, at path: [String], in bytes: [UInt8]) throws -> [UInt8] {
        try insert(.array([item]), at: path, in: bytes)
    }

    /// Adds the members or items of `content` to the container at `path`. Where a key on the way is
    /// missing, adds it, holding `content` wrapped in the rest of the path.
    private static func insert(_ content: Node, at path: [String], in bytes: [UInt8]) throws -> [UInt8] {
        var parser = JSONSpanParser(bytes: bytes)
        let root = try parser.parse()
        let unit = indentUnit(root, bytes)
        var container = root
        for (depth, key) in path.enumerated() {
            guard case .object = container else { throw CLIError("\(path.prefix(depth).joined(separator: ".")) in ~/.claude/settings.json is not an object; fix it by hand") }
            guard let next = container.member(key) else {
                let value = path.dropFirst(depth + 1).reversed().reduce(content) { inner, key in .object([(key, inner)]) }
                return adding(.object([(key, value)]), to: container, in: bytes, unit: unit)
            }
            container = next
        }
        switch (container, content) {
        case (.object, .object), (.array, .array): return adding(content, to: container, in: bytes, unit: unit)
        default: throw CLIError("\(path.joined(separator: ".")) in ~/.claude/settings.json has an unexpected type; fix it by hand")
        }
    }

    /// The bytes with the members or items of `content` added at the end of `container` (an object
    /// or array like it), each on its own line when the container's items are on their own lines.
    private static func adding(_ content: Node, to container: JSONSpan, in bytes: [UInt8], unit: String) -> [UInt8] {
        func text(_ indent: String) -> String {
            switch content {
            case .object(let members): members.map { Node.string($0.0).render(indent: "", unit: "") + ": " + $0.1.render(indent: indent, unit: unit) }
                .joined(separator: ",\n" + indent)
            case .array(let items): items.map { $0.render(indent: indent, unit: unit) }.joined(separator: ",\n" + indent)
            default: ""
            }
        }
        let items: [Range<Int>] = switch container {
        case .object(let members, _): members.map(\.range)
        case .array(let values, _): values.map(\.range)
        default: []
        }
        var out = bytes
        guard let last = items.last else {
            let outer = lineIndent(container.range.lowerBound, bytes), inner = outer + unit
            let interior = container.range.lowerBound + 1 ..< container.range.upperBound - 1
            out.replaceSubrange(interior, with: Array(("\n" + inner + text(inner) + "\n" + outer).utf8))
            return out
        }
        var start = last.lowerBound
        while start > 0, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[start - 1]) { start -= 1 }
        let gap = String(decoding: bytes[start..<last.lowerBound], as: UTF8.self)
        let onOwnLines = gap.contains("\n")
        let indent = onOwnLines ? String(gap.split(separator: "\n", omittingEmptySubsequences: false).last ?? "") : lineIndent(last.lowerBound, bytes)
        out.insert(contentsOf: Array(((onOwnLines ? ",\n" + indent : ", ") + text(indent)).utf8), at: last.upperBound)
        return out
    }

    /// The spaces and tabs that start the line holding `position`.
    private static func lineIndent(_ position: Int, _ bytes: [UInt8]) -> String {
        var start = position
        while start > 0, bytes[start - 1] != 0x0A { start -= 1 }
        var end = start
        while end < position, [0x20, 0x09].contains(bytes[end]) { end += 1 }
        return String(decoding: bytes[start..<end], as: UTF8.self)
    }

    /// The indentation of the root's first member, or two spaces.
    private static func indentUnit(_ root: JSONSpan, _ bytes: [UInt8]) -> String {
        guard case .object(let members, _) = root, let first = members.first else { return "  " }
        let indent = lineIndent(first.range.lowerBound, bytes)
        return indent.isEmpty || lineIndent(root.range.lowerBound, bytes) == indent ? "  " : indent
    }

    // MARK: Reading the mode

    /// On when the delete hook is there.
    static func currentMode(_ data: Data?) -> Mode {
        guard let object = Doctor.settingsObject(data) else { return .off }
        let guarded = Doctor.hookEntries(object, event: "PreToolUse").contains { Doctor.keylingHook($0.command) == DeleteGuard.command }
        return guarded ? .on : .off
    }

    // MARK: Files

    /// Reads the settings under `home` and plans `mode`. Refuses a settings file that is a link or
    /// reached through one (`main` passes the file a link leads to, after showing it), and, unless
    /// the mode is off, an install the hooks would not reach.
    static func prepare(settings: String, home: String, mode: Mode) throws -> Plan {
        let kind = Uninstall.kind(settings)
        let folder = (settings as NSString).deletingLastPathComponent
        guard kind == .file || kind == .missing, Uninstall.kind(folder) == .missing || Uninstall.isDirect(folder),
              kind == .missing || Uninstall.isDirect(settings) else {
            throw CLIError("\(Home.tilde(settings, home: home)) is a link, reached through one, or not a file; edit it by hand (docs/setup.md)",
                           kind: .needsUser)
        }
        if mode != .off {
            let installed = Doctor.resolvedPath(Doctor.installedBinary(home: home))
            if installed == nil || Doctor.resolvedPath(home + "/.local/bin/keyling") != installed {
                throw CLIError("~/.local/bin/keyling does not lead to the installed Keyling; run ./build.sh install first", kind: .needsUser)
            }
        }
        return try plan(kind == .missing ? nil : FileManager.default.contents(atPath: settings), mode: mode, home: home)
    }

    static func write(_ plan: Plan, settings: String) throws {
        let folder = (settings as NSString).deletingLastPathComponent
        if Uninstall.kind(folder) == .missing { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) }
        try ClaudeSettings.write(plan.edited, to: settings)
    }

    // MARK: Command

    static let usage = """
          keyling setup [claude] [--mode on|off] [--yes]
              Writes Keyling's hooks into ~/.claude/settings.json and keeps the rest of the file as it is.
              on (default): Keyling asks before Claude deletes or changes what you protect, or reads a
              secret file, and stops prompts that contain a key. off: removes Keyling's entries.
              Either one takes out the shell sandbox of older versions. Shows the changes and asks y/N.
              Only from the user's own terminal.
        """

    /// Claude Code is the only target, so `keyling setup` alone means it.
    static func mode(_ args: CommandArgs) throws -> Mode {
        guard args.positional.isEmpty || args.positional == ["claude"] else { throw CLIError("usage:\n" + usage, kind: .usage) }
        guard let mode = Mode(named: args.options["mode"] ?? Mode.on.rawValue) else {
            throw CLIError("--mode is on or off", kind: .usage)
        }
        return mode
    }

    static func main(_ args: CommandArgs) throws {
        let mode = try mode(args)
        guard UsersTerminal.allows(yes: args.flags.contains("yes")) else {
            throw CLIError("keyling setup claude runs only from the user's own terminal, and --yes only where Keyling sees "
                + "a terminal app; without --yes it asks y/N", kind: .needsUser)
        }
        let home = Doctor.resolvedPath(Home.path) ?? Home.path
        let link = home + "/.claude/settings.json"
        guard let settings = ClaudeSettings.editTarget(link) else {
            throw CLIError("~/.claude/settings.json is a link that leads nowhere, or not a file; edit it by hand (docs/setup.md)",
                           kind: .needsUser)
        }
        let shown = settings == link ? "~/.claude/settings.json" : Home.tilde(settings, home: home) + " (~/.claude/settings.json links to it)"
        let plan = try prepare(settings: settings, home: home, mode: mode)
        guard !plan.changes.isEmpty else {
            print("Claude Code is already set up for \(mode.rawValue) mode in \(shown).")
            return
        }
        print("keyling setup claude --mode \(mode.rawValue) changes \(shown):")
        print(plan.changes.map { "  " + $0 }.joined(separator: "\n"))
        print("Everything else in the file stays as it is.")
        guard try UsersTerminal.confirm("Write these changes?", yes: args.flags.contains("yes")) else {
            print("Nothing changed.")
            return
        }
        try write(plan, settings: settings)
        print("Done. Restart open Claude Code sessions: running ones keep the old settings. `keyling doctor` checks the rest.")
    }
}
