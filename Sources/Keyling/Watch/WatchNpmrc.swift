import Foundation

/// An npm auth token written out in `~/.npmrc`. Every install script can read it, and it is what
/// lets an npm worm publish itself (Shai-Hulud). npm reads its settings from the same file, so it
/// can't be hidden; Keyling says where it is, never what it is.
enum WatchNpmrc {
    static func path(home: String) -> String { home + "/.npmrc" }

    static let authKeys = ["_authToken", "_auth", "_password"]

    /// 1-based numbers of lines that set an auth value outright, not through `${NPM_TOKEN}`.
    static func tokenLines(_ data: Data) -> [Int] {
        String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).enumerated().compactMap { i, raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#"), !line.hasPrefix(";"), let eq = line.firstIndex(of: "=") else { return nil }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            let name = key.split(separator: ":").last.map(String.init) ?? key
            guard authKeys.contains(name), !value.isEmpty, !value.hasPrefix("${") else { return nil }
            return i + 1
        }
    }

    static func describe(lines: [Int]) -> String {
        "~/.npmrc, line \(lines.map(String.init).joined(separator: ", ")): an npm auth token in plain text."
            + " Every install script you run can read it, and npm worms publish themselves with it."
            + " If you don't publish from this Mac, run `npm logout`; else use a short-lived granular token."
    }

    /// For `keyling scan`; nil when there is no token.
    static func scanNote(home: String = Home.path) -> String? {
        guard let data = FileManager.default.contents(atPath: path(home: home)) else { return nil }
        let lines = tokenLines(data)
        return lines.isEmpty ? nil : describe(lines: lines)
    }
}
