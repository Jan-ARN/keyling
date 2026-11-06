import Darwin
import Foundation

/// "A new app is using an open unlock". The agent notes it in a small inbox file; the app's
/// Watcher reads the file every 2 s, records an info event and posts the notification. The agent
/// itself never touches NSApplication, and never writes watch-events.json (the app owns that).
enum UnlockNotice {
    struct Line: Codable, Equatable {
        var date: Date
        /// The secret, e.g. "gh".
        var id: String
        /// CallerInfo.usedBy, e.g. "python3 (started by node ← zsh ← Ghostty)".
        var usedBy: String
    }

    static let fileName = "unlock-notices.jsonl"
    /// The agent stops adding above this (the app is not running to empty it).
    static let maxBytes = 64 * 1024
    /// Older lines are still logged, but no longer notify: the app was not running then.
    static let freshFor: TimeInterval = 300
    /// At most this many lines per read (the newest), so a flood can't flood notifications.
    static let perRead = 20

    // MARK: Agent side

    /// Called after a request was served from an open window. Notes the caller and, the first time
    /// it uses this window, adds a line. Runs off the request's path.
    static func noteUse(_ key: WindowStore.Key, caller: CallerInfo, windows: WindowStore = AgentServer.windows,
                        folder: String = Support.folder.path) {
        guard windows.noteCaller(key, caller.group) else { return }
        let settings = WatchFiles.load(WatchSettings.self, from: folder + "/watch-settings.json") ?? WatchSettings()
        guard settings.isOn(.unlockUse) else { return }
        append(Line(date: Date(), id: key.id, usedBy: caller.usedBy), to: folder + "/" + fileName)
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

    /// The event for one line. The text is cleaned: any program running as Jan can write the inbox.
    static func event(for line: Line) -> WatchEvent {
        let id = PromptText.clean(line.id, cap: 40)
        let usedBy = PromptText.clean(line.usedBy, cap: 160)
        return WatchEvent(date: min(line.date, Date()), detector: .unlockUse, severity: .info,
                          title: "\(id) is being used by \(usedBy) while unlocked",
                          detail: "It did not open this unlock. If you don't know it, lock \(id) from the menu bar.")
    }
}
