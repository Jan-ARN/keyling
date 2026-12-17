import Darwin
import Foundation

/// "A new program is using an open grant": a program in the grantee's tree other than the one
/// that opened it (npm under a Claude Code session). The agent notes it in a small inbox file; the app's
/// Watcher reads the file every 2 s, records an info event and posts the notification. The agent
/// itself never touches NSApplication, and never writes watch-events.json (the app owns that).
enum UnlockNotice {
    struct Line: Codable, Equatable {
        var date: Date
        /// The secret, e.g. "gh".
        var id: String
        /// CallerInfo.usedBy, e.g. "python3 (started by node ← zsh ← Ghostty)".
        var usedBy: String
        /// The program that used it, for "Lock & stop app". Checked again before anything is stopped.
        var pid: Int32? = nil
        var program: String? = nil
        /// Recorded without a banner: see `isRoutine`.
        var routine: Bool? = nil
    }

    /// A caller that needs no banner: its chain is routine (verified Claude Code or a terminal,
    /// with only shells in between; `Callers.isRoutine`) and the program using the secret is a
    /// client, not a script runner. npm under Claude Code (gh ← sh ← node ← zsh ← Claude Code)
    /// and `keyling exec node x.js` from Claude Code are not routine.
    static func isRoutine(group: String, program: String?) -> Bool {
        guard group.hasSuffix(Callers.routineMark), let program, !program.isEmpty else { return false }
        if program == "keyling" || program == "devlogin" { return false }
        return !WatchRules.isScriptRunner(WatchProc(name: program)) && !WatchRules.isInterpreter(program)
    }

    static let fileName = "unlock-notices.jsonl"
    /// The agent stops adding above this (the app is not running to empty it).
    static let maxBytes = 64 * 1024
    /// Older lines are still logged, but no longer notify: the app was not running then.
    static let freshFor: TimeInterval = 300
    /// At most this many lines per read (the newest), so a flood can't flood notifications.
    static let perRead = 20

    // MARK: Agent side

    /// Called after a request was served from an open grant. Notes the caller and, the first time
    /// it uses this grant, adds a line. Runs off the request's path.
    static func noteUse(_ key: GrantStore.Key, caller: CallerInfo, pid: pid_t? = nil, grants: GrantStore = AgentServer.grants,
                        folder: String = Support.folder.path) {
        guard grants.noteCaller(key, caller.group) else { return }
        let settings = WatchFiles.load(WatchSettings.self, from: folder + "/watch-settings.json") ?? WatchSettings()
        guard settings.isOn(.unlockUse) else { return }
        let program = pid.flatMap(programName)
        append(Line(date: Date(), id: key.id, usedBy: caller.usedBy, pid: pid, program: program,
                    routine: isRoutine(group: caller.group, program: program) ? true : nil),
               to: folder + "/" + fileName)
    }

    /// An env-mode CLI execs the program right after the agent answers; give it a moment.
    private static func programName(_ pid: pid_t) -> String? {
        var name = ProcessName.of(pid)
        for _ in 0..<5 where name == "keyling" || name == "devlogin" {
            usleep(100_000)
            name = ProcessName.of(pid)
        }
        return name
    }

    static func append(_ line: Line, to path: String) {
        var info = stat()
        if lstat(path, &info) == 0, info.st_size > maxBytes { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(line) else { return }
        AppendLog.write(String(decoding: data, as: UTF8.self) + "\n", to: path)
    }

    // MARK: App side

    /// Takes every line out of the inbox: renames it first, so lines the agent adds meanwhile go to
    /// a new file and none is read twice.
    static func take(from path: String) -> [Line] {
        let reading = path + ".reading"
        guard rename(path, reading) == 0 else { return [] }
        defer { unlink(reading) }
        var info = stat()
        guard lstat(reading, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= 4 * maxBytes,
              let data = FileManager.default.contents(atPath: reading)
        else { return [] }
        return parse(data)
    }

    static func parse(_ data: Data) -> [Line] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return data.split(separator: UInt8(ascii: "\n")).suffix(perRead).compactMap { try? decoder.decode(Line.self, from: Data($0)) }
    }

    /// The event for one line. The text is cleaned: any program running as the user can write the inbox.
    static func event(for line: Line) -> WatchEvent {
        let id = PromptText.clean(line.id, cap: 40)
        let usedBy = PromptText.clean(line.usedBy, cap: 160)
        return WatchEvent(date: min(line.date, Date()), detector: .unlockUse, severity: .info,
                          title: "\(id) is being used by \(usedBy) while unlocked",
                          detail: "It did not open this unlock. If you don't know it, lock \(id) from the menu bar.")
    }
}

/// The short name of a running process (proc_name), or nil when it is gone.
enum ProcessName {
    static func of(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard pid > 1, proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }
}

/// What the notification's buttons act on.
struct UnlockActions: Equatable {
    var id: String
    var pid: Int32?
    var program: String?

    static let category = "keyling.unlock-use"
    static let lockAction = "lock"
    static let stopAction = "lock-and-stop"

    var userInfo: [String: Any] {
        var info: [String: Any] = ["watch": true, "lockID": id]
        if let pid, let program { info["pid"] = Int(pid); info["program"] = program }
        return info
    }

    init(id: String, pid: Int32?, program: String?) { self.id = id; self.pid = pid; self.program = program }

    init?(userInfo: [AnyHashable: Any]) {
        guard let id = userInfo["lockID"] as? String else { return nil }
        self.init(id: id, pid: (userInfo["pid"] as? Int).map(Int32.init), program: userInfo["program"] as? String)
    }

    /// Stops the program only while that pid is still the same program and not Keyling itself.
    /// Anyone running as the user can write the inbox, but could also kill the process themselves; the
    /// name check keeps a reused pid from being hit.
    static func stop(pid: Int32?, program: String?, nameOf: (pid_t) -> String? = ProcessName.of,
                     kill send: (pid_t, Int32) -> Int32 = Darwin.kill) -> Bool {
        guard let pid, let program, pid > 1, pid != getpid(), nameOf(pid) == program else { return false }
        return send(pid, SIGKILL) == 0
    }
}
