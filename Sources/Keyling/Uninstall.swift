import AppKit
import Foundation
import ServiceManagement

/// `keyling uninstall`: takes out what `./build.sh install` and the setup pages put in place. Stored
/// logins, secrets, settings and logs stay unless `--purge` is passed: losing them is opt-in.
/// Nothing is removed through a link that leads elsewhere (linked Claude Code settings are edited
/// where the link leads, which the list names), and only from a person at a terminal:
/// an agent must not take Keyling's hooks out from under itself.
enum Uninstall {
    enum Step: Equatable {
        case loginItem
        case claudeSettings(String)
        /// A symlink in ~/.local/bin that leads to Keyling's binary; the link goes, not its target.
        case link(String)
        case ghWrapper(String)
        case folder(String)
        case keychain(service: String)
        /// Found but left alone, with the reason.
        case skip(String, String)

        func text(home: String) -> String {
            switch self {
            case .loginItem: "Keyling's login item (Start at Login)"
            case .claudeSettings(let path):
                "Keyling's env and hook entries in \(Home.tilde(path, home: home))"
                    + (path == home + "/.claude/settings.json" ? "" : " (~/.claude/settings.json links to it)") + "; the rest stays as it is"
            case .link(let path): Home.tilde(path, home: home) + " (link)"
            case .ghWrapper(let path): Home.tilde(path, home: home) + " (Keyling's gh wrapper; run `gh auth login` again afterwards)"
            case .folder(let path): Home.tilde(path, home: home)
            case .keychain(let service): "keychain items of service \(service)"
            case .skip(let path, let why): "\(Home.tilde(path, home: home)): \(why)"
            }
        }
    }

    static let keychainServices = [Keychain.service, Keychain.ownedService, Keychain.hiddenService, Secrets.service,
                                   DiscordWebhookStore.service]

    // MARK: Plan (reads the file system, changes nothing)

    /// What to remove under `home` (a path with no links in it), in the order to remove it: the
    /// settings that point at the binary go before the binary. Linked settings are edited where
    /// the link leads, which the list names. Throws when Claude Code's settings may name Keyling
    /// but can't be edited here: removing the binary would break every Bash call. `settings` is
    /// for tests: Keyling's sandbox refuses writes to any `.claude/settings.json`.
    static func plan(home: String, purge: Bool, loginItemRegistered: Bool, settings: String? = nil) throws -> [Step] {
        var steps: [Step] = loginItemRegistered ? [.loginItem] : []
        let settings = settings ?? home + "/.claude/settings.json"
        if kind(settings) != .missing {
            let target = ClaudeSettings.editTarget(settings)
            let data = target.flatMap { FileManager.default.contents(atPath: $0) }
            let text = data.map { String(decoding: $0, as: UTF8.self).lowercased() }
            let namesKeyling = text.map { text in ["keyling", "devlogin"].contains { text.contains($0) } }
            switch (target, data.map { ClaudeSettings.removingKeyling($0) }) {
            case (_, .unchanged??): break
            case (let target?, .edited??): steps.append(.claudeSettings(target))
            case (_, .some(nil)) where namesKeyling == false:
                steps.append(.skip(settings, "not JSON and names nothing of Keyling's; left as it is"))
            default:
                throw CLIError("~/.claude/settings.json can't be read, or is not plain JSON and names Keyling, so uninstall does not edit it. "
                    + "Remove Keyling's env and hook entries from it by hand, outside Claude Code, then run keyling uninstall again.",
                    kind: .needsUser)
            }
        }
        let bin = home + "/.local/bin"
        steps += ["keyling", ShellSandbox.executableName, "devlogin"].compactMap { linkStep(bin + "/" + $0, home: home) }
        if let wrapper = ghWrapperStep(bin + "/gh") { steps.append(wrapper) }
        let apps = ["Keyling.app", "DevLogin.app", "Keyling.app.old", "Keyling.app.new"].map { home + "/Applications/" + $0 }
        let support = ["Keyling", "DevLogin", "Keyling-Debug", "DevLogin-Debug"].map { home + "/Library/Application Support/" + $0 }
        var folders = apps + [home + "/Library/Caches/Keyling"]
        if purge {
            folders += support + ["Keyling", "DevLogin"].map { home + "/Library/Logs/" + $0 }
        } else {
            folders += support.map { $0 + "/gh" }
        }
        steps += folders.compactMap(folderStep)
        if purge { steps += keychainServices.map { .keychain(service: $0) } }
        return steps
    }

    enum Kind { case missing, file, folder, link, other }

    static func kind(_ path: String) -> Kind {
        var info = stat()
        guard lstat(path, &info) == 0 else { return .missing }
        switch info.st_mode & S_IFMT {
        case S_IFREG: return .file
        case S_IFDIR: return .folder
        case S_IFLNK: return .link
        default: return .other
        }
    }

    /// True when no part of `path` is a link: deleting it deletes what the path names.
    static func isDirect(_ path: String) -> Bool { Doctor.resolvedPath(path) == path }

    static func folderStep(_ path: String) -> Step? {
        switch kind(path) {
        case .missing: nil
        case .folder: isDirect(path) ? .folder(path) : .skip(path, "reached through a link; not followed")
        case .link: .skip(path, "is a link; not followed")
        case .file, .other: .skip(path, "is not a folder")
        }
    }

    /// The binaries a CLI link may lead to: the installed app's, before or after the rename.
    static func keylingBinaries(home: String) -> Set<String> {
        Set(["Keyling.app/Contents/MacOS/keyling", "DevLogin.app/Contents/MacOS/devlogin"].map { home + "/Applications/" + $0 })
    }

    static func linkStep(_ path: String, home: String) -> Step? {
        switch kind(path) {
        case .missing: return nil
        case .link:
            let folder = (path as NSString).deletingLastPathComponent
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else {
                return .skip(path, "link could not be read")
            }
            let absolute = target.hasPrefix("/") ? target : folder + "/" + target
            // standardizingPath on both sides: it also drops a leading /private.
            let binaries = keylingBinaries(home: home).map { ($0 as NSString).standardizingPath }
            guard binaries.contains((absolute as NSString).standardizingPath) else {
                return .skip(path, "leads to \(target), not Keyling")
            }
            return isDirect(folder) ? .link(path) : .skip(path, "its folder is reached through a link")
        default: return .skip(path, "is not a link to Keyling")
        }
    }

    /// Only the wrapper `scripts/setup-proxy.sh` describes and `build.sh` rewrites: a shebang,
    /// comments and one `exec …Keyling.app/…/keyling exec gh -- "$@"` line. Anything else is the user's.
    static func ghWrapperStep(_ path: String) -> Step? {
        guard kind(path) == .file else { return nil }
        guard isDirect((path as NSString).deletingLastPathComponent),
              let text = try? String(contentsOfFile: path, encoding: .utf8), text.utf8.count < 1024,
              isGhWrapper(text)
        else { return nil }
        return .ghWrapper(path)
    }

    static func isGhWrapper(_ text: String) -> Bool {
        let exec = #"^exec \S*/(DevLogin|Keyling)\.app/Contents/MacOS/(devlogin|keyling) exec gh -- "\$@"$"#
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.filter { $0.range(of: exec, options: .regularExpression) != nil }.count == 1
            && lines.allSatisfy { $0.hasPrefix("#") || $0.range(of: exec, options: .regularExpression) != nil }
    }

    // MARK: Removing

    /// The parts that reach outside the file system, swapped out in tests.
    struct System {
        var unregisterLoginItem: () throws -> Void
        /// Deletes every item of the service.
        var deleteKeychainItems: (String) throws -> Void
    }

    /// Runs the steps in order and returns one line per step. A failed settings edit stops
    /// everything after it: a binary removed while Claude Code still points at it breaks every
    /// Bash call.
    static func perform(_ steps: [Step], home: String, system: System) -> (lines: [String], ok: Bool) {
        var lines: [String] = []
        var ok = true
        for step in steps {
            let name = step.text(home: home)
            do {
                switch step {
                case .skip: lines.append("left   " + name); continue
                case .loginItem: try system.unregisterLoginItem()
                case .claudeSettings(let path): try ClaudeSettings.removeKeyling(at: path)
                case .link(let path):
                    // Checked again: the link may have changed since the plan was shown.
                    guard linkStep(path, home: home) == step else { throw CLIError("changed since the list was shown; left alone") }
                    guard unlink(path) == 0 else { throw CLIError(String(cString: strerror(errno))) }
                case .ghWrapper(let path):
                    guard ghWrapperStep(path) == step else { throw CLIError("changed since the list was shown; left alone") }
                    try FileManager.default.removeItem(atPath: path)
                case .folder(let path):
                    guard folderStep(path) == step else { throw CLIError("changed since the list was shown; left alone") }
                    try FileManager.default.removeItem(atPath: path)
                case .keychain(let service): try system.deleteKeychainItems(service)
                }
                lines.append("removed " + name)
            } catch {
                ok = false
                lines.append("FAILED \(name): \(error)")
                if case .claudeSettings = step {
                    lines.append("Stopped here so Claude Code keeps a working shell; nothing after this was removed.")
                    return (lines, false)
                }
            }
        }
        return (lines, ok)
    }

    // MARK: Command

    static func main(_ args: CommandArgs) throws {
        guard args.positional.isEmpty else { throw CLIError("usage: keyling uninstall [--yes] [--purge]", kind: .usage) }
        guard UsersTerminal.allows(yes: args.flags.contains("yes")) else {
            throw CLIError("keyling uninstall runs only from the user's own terminal, and --yes only where Keyling sees "
                + "a terminal app; without --yes it asks y/N", kind: .needsUser)
        }
        let purge = args.flags.contains("purge")
        let home = Doctor.resolvedPath(Home.path) ?? Home.path
        let login = SMAppService.mainApp.status
        let loginItemRegistered = login == .enabled || login == .requiresApproval
        let steps = try plan(home: home, purge: purge, loginItemRegistered: loginItemRegistered)
        let removals = steps.filter { if case .skip = $0 { false } else { true } }
        print("keyling uninstall will stop Keyling and remove:")
        print(removals.isEmpty ? "  nothing found" : removals.map { "  " + $0.text(home: home) }.joined(separator: "\n"))
        let skipped = steps.filter { if case .skip = $0 { true } else { false } }
        if !skipped.isEmpty { print("Left alone:\n" + skipped.map { "  " + $0.text(home: home) }.joined(separator: "\n")) }
        if !purge {
            print("Kept: stored logins and secrets (keychain), settings and logs. `keyling uninstall --purge` removes them too.")
        }
        if !loginItemRegistered {
            print("If Keyling still shows in System Settings › General › Login Items, remove it there.")
        }
        guard !removals.isEmpty else { return }
        guard try UsersTerminal.confirm("Remove these?", yes: args.flags.contains("yes")) else {
            print("Nothing removed.")
            return
        }
        Agent.shutdown()
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: BuildIdentity.bundleID)
            where app.processIdentifier != getpid() { app.terminate() }
        let system = System(unregisterLoginItem: {
            do { try SMAppService.mainApp.unregister() } catch {
                throw CLIError("\(error.localizedDescription) Remove Keyling in System Settings › General › Login Items.")
            }
        }, deleteKeychainItems: deleteKeychainItems)
        let (lines, ok) = perform(steps, home: home, system: system)
        print(lines.joined(separator: "\n"))
        print("Restart open Claude Code sessions: running ones still have the old settings.")
        if !ok { throw CLIError("some parts were not removed (FAILED lines above)") }
    }

    private static func deleteKeychainItems(_ service: String) throws {
        let query = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary
        for _ in 0..<10_000 {
            let status = SecItemDelete(query)
            if status == errSecItemNotFound { return }
            guard status == errSecSuccess else {
                throw CLIError(SecCopyErrorMessageString(status, nil) as String? ?? "keychain error \(status)")
            }
        }
    }
}

/// Takes Keyling's entries out of Claude Code's settings and leaves every other byte as it was:
/// the file is cut, not re-serialised, so key order, spacing and number formats stay.
enum ClaudeSettings {
    enum Edit: Equatable {
        case edited(Data)
        case unchanged
    }

    /// Which entries a cut takes: env variables, and hooks by event, their group's matcher and the hook.
    struct Selection {
        var env: (_ key: String, _ value: JSONSpan) -> Bool
        var hook: (_ event: String, _ matcher: String?, _ hook: JSONSpan) -> Bool

        /// Every entry that is Keyling's: what uninstall removes.
        static let keyling = Selection(env: { key, value in isOwnPrefix(key, value) }, hook: { _, _, hook in isOwnHook(hook) })
    }

    /// nil when the data is not a JSON object.
    static func removingKeyling(_ data: Data, _ selection: Selection = .keyling) -> Edit? {
        guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else { return nil }
        var bytes = [UInt8](data)
        var changed = false
        // One cut per pass, the outermost first, so a container Keyling filled alone goes as a whole.
        for _ in 0..<1000 {
            var parser = JSONSpanParser(bytes: bytes)
            guard let root = try? parser.parse(), let cut = nextCut(root, selection) else { break }
            bytes.removeSubrange(cut)
            changed = true
        }
        guard changed else { return .unchanged }
        let result = Data(bytes)
        return (try? JSONSerialization.jsonObject(with: result)) is [String: Any] ? .edited(result) : nil
    }

    /// The file an edit of `settings` lands in: itself, or, when it or its folder is a link
    /// (dotfiles), the file the link leads to, so the link stays. nil when a link leads nowhere
    /// or the path is not a file.
    static func editTarget(_ settings: String) -> String? {
        let folder = (settings as NSString).deletingLastPathComponent
        let target: String? = switch Uninstall.kind(settings) {
        case .missing where Uninstall.kind(folder) == .missing: settings
        case .missing: Doctor.resolvedPath(folder).map { $0 + "/" + (settings as NSString).lastPathComponent }
        case .file, .link: Doctor.resolvedPath(settings)
        case .folder, .other: nil
        }
        return target.flatMap { [.file, .missing].contains(Uninstall.kind($0)) ? $0 : nil }
    }

    static func removeKeyling(at path: String) throws {
        guard Uninstall.kind(path) == .file, let data = FileManager.default.contents(atPath: path) else {
            throw CLIError("changed since the list was shown; left alone")
        }
        guard case .edited(let edited)? = removingKeyling(data) else { return }
        try write(edited, to: path)
    }

    /// Writes next to `path` and renames over it, keeping the old file's mode (0600 for a new one).
    static func write(_ data: Data, to path: String) throws {
        let mode = (try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) ?? 0o600
        let temporary = path + ".keyling-edit"
        unlink(temporary)
        guard FileManager.default.createFile(atPath: temporary, contents: data, attributes: [.posixPermissions: mode]) else {
            throw CLIError("could not write \(temporary)")
        }
        guard rename(temporary, path) == 0 else {
            let reason = String(cString: strerror(errno))
            unlink(temporary)
            throw CLIError(reason)
        }
    }

    static func isKeylingShellPrefix(_ value: String) -> Bool {
        (value as NSString).lastPathComponent == ShellSandbox.executableName
    }

    /// The byte range of the outermost selected entry, or nil when none is left.
    static func nextCut(_ root: JSONSpan, _ selection: Selection = .keyling) -> Range<Int>? {
        guard case .object(let members, _) = root else { return nil }
        for (i, member) in members.enumerated() {
            switch member.key {
            case "env":
                guard case .object(let variables, _) = member.value else { continue }
                let owned = variables.map { selection.env($0.key, $0.value) }
                if allOwned(owned) { return JSONSpan.removal(of: i, in: root) }
                if let v = owned.firstIndex(of: true) { return JSONSpan.removal(of: v, in: member.value) }
            case "hooks":
                guard case .object(let events, _) = member.value else { continue }
                if allOwned(events.map { isOwnEvent($0.key, $0.value, selection) }) { return JSONSpan.removal(of: i, in: root) }
                for (e, event) in events.enumerated() {
                    if isOwnEvent(event.key, event.value, selection) { return JSONSpan.removal(of: e, in: member.value) }
                    guard case .array(let groups, _) = event.value else { continue }
                    for (g, group) in groups.enumerated() {
                        if isOwnGroup(event.key, group, selection) { return JSONSpan.removal(of: g, in: event.value) }
                        guard let hooks = group.member("hooks"), case .array(let entries, _) = hooks else { continue }
                        if let h = entries.firstIndex(where: { selection.hook(event.key, matcher(group), $0) }) {
                            return JSONSpan.removal(of: h, in: hooks)
                        }
                    }
                }
            default: continue
            }
        }
        return nil
    }

    /// An empty container was not Keyling's to remove, so it never counts as all Keyling's.
    private static func allOwned(_ owned: [Bool]) -> Bool { !owned.isEmpty && !owned.contains(false) }

    /// The shell prefix, or the copy `keyling sandbox off` set aside, naming keyling-shell.
    static func isOwnPrefix(_ key: String, _ value: JSONSpan) -> Bool {
        guard key == Doctor.shellPrefixKey || key == SandboxCLI.parkedKey, case .string(let path, _) = value else { return false }
        return isKeylingShellPrefix(path)
    }

    static func matcher(_ group: JSONSpan) -> String? {
        if case .string(let text, _)? = group.member("matcher") { return text }
        return nil
    }

    private static func isOwnEvent(_ name: String, _ event: JSONSpan, _ selection: Selection) -> Bool {
        guard case .array(let groups, _) = event else { return false }
        return allOwned(groups.map { isOwnGroup(name, $0, selection) })
    }

    private static func isOwnGroup(_ event: String, _ group: JSONSpan, _ selection: Selection) -> Bool {
        guard case .array(let entries, _)? = group.member("hooks") else { return false }
        return allOwned(entries.map { selection.hook(event, matcher(group), $0) })
    }

    static func hookCommand(_ hook: JSONSpan) -> String? {
        if case .string(let command, _)? = hook.member("command") { return command }
        return nil
    }

    static func isOwnHook(_ hook: JSONSpan) -> Bool {
        hookCommand(hook).flatMap(Doctor.keylingHook) != nil
    }
}

/// A JSON value and the byte range it spans in its source. Only parses text JSONSerialization
/// already accepted, so it checks structure, not every rule of the grammar.
indirect enum JSONSpan {
    /// Each member's range runs from its key's opening quote to the end of its value.
    case object([(key: String, range: Range<Int>, value: JSONSpan)], Range<Int>)
    case array([JSONSpan], Range<Int>)
    case string(String, Range<Int>)
    case scalar(Range<Int>)

    var range: Range<Int> {
        switch self {
        case .object(_, let r), .array(_, let r), .string(_, let r), .scalar(let r): r
        }
    }

    func member(_ key: String) -> JSONSpan? {
        guard case .object(let members, _) = self else { return nil }
        return members.first { $0.key == key }?.value
    }

    /// The bytes to cut to remove child `index` with its comma, leaving the rest untouched.
    static func removal(of index: Int, in container: JSONSpan) -> Range<Int> {
        let items: [Range<Int>] = switch container {
        case .object(let members, _): members.map(\.range)
        case .array(let values, _): values.map(\.range)
        default: []
        }
        if items.count == 1 { return container.range.lowerBound + 1 ..< container.range.upperBound - 1 }
        if index > 0 { return items[index - 1].upperBound ..< items[index].upperBound }
        return items[0].lowerBound ..< items[1].lowerBound
    }
}

struct JSONSpanParser {
    struct Malformed: Error {}
    let bytes: [UInt8]
    var at = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    mutating func parse() throws -> JSONSpan { try value() }

    private mutating func skipSpace() {
        while at < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[at]) { at += 1 }
    }

    private mutating func expect(_ byte: UInt8) throws {
        skipSpace()
        guard at < bytes.count, bytes[at] == byte else { throw Malformed() }
        at += 1
    }

    private mutating func value() throws -> JSONSpan {
        skipSpace()
        guard at < bytes.count else { throw Malformed() }
        let start = at
        switch bytes[at] {
        case UInt8(ascii: "{"):
            at += 1
            var members: [(key: String, range: Range<Int>, value: JSONSpan)] = []
            skipSpace()
            if bytes[at] == UInt8(ascii: "}") { at += 1; return .object([], start..<at) }
            while true {
                skipSpace()
                guard case .string(let key, let keyRange) = try value() else { throw Malformed() }
                try expect(UInt8(ascii: ":"))
                let v = try value()
                members.append((key, keyRange.lowerBound..<v.range.upperBound, v))
                skipSpace()
                guard at < bytes.count else { throw Malformed() }
                at += 1
                if bytes[at - 1] == UInt8(ascii: "}") { return .object(members, start..<at) }
                guard bytes[at - 1] == UInt8(ascii: ",") else { throw Malformed() }
            }
        case UInt8(ascii: "["):
            at += 1
            var items: [JSONSpan] = []
            skipSpace()
            if bytes[at] == UInt8(ascii: "]") { at += 1; return .array([], start..<at) }
            while true {
                items.append(try value())
                skipSpace()
                guard at < bytes.count else { throw Malformed() }
                at += 1
                if bytes[at - 1] == UInt8(ascii: "]") { return .array(items, start..<at) }
                guard bytes[at - 1] == UInt8(ascii: ",") else { throw Malformed() }
            }
        case UInt8(ascii: "\""):
            at += 1
            while at < bytes.count, bytes[at] != UInt8(ascii: "\"") { at += bytes[at] == UInt8(ascii: "\\") ? 2 : 1 }
            guard at < bytes.count else { throw Malformed() }
            at += 1
            let text = try JSONDecoder().decode(String.self, from: Data(bytes[start..<at]))
            return .string(text, start..<at)
        default:
            while at < bytes.count, ![UInt8(ascii: ","), UInt8(ascii: "]"), UInt8(ascii: "}"), 0x20, 0x09, 0x0A, 0x0D].contains(bytes[at]) {
                at += 1
            }
            guard at > start else { throw Malformed() }
            return .scalar(start..<at)
        }
    }
}
