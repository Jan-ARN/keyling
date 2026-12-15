import Foundation

/// The folders in the home folder that hold the user's code checkouts, `~/workspace` unless the
/// user picks others. Agents can't read `.env` files in them, the key scan looks there, Disk space
/// lists their build folders and Watch checks their editor and git hooks.
///
/// The list lives in Keyling's support folder, which the agents' sandbox can't write. Adding a
/// folder only guards more, so it needs no Touch ID; removing one guards less, so it does.
enum CodeFolders {
    static let defaultFolders = ["workspace"]
    static let fileName = "code-folders.json"
    static var url: URL { Support.folder.appendingPathComponent(fileName) }

    /// Paths below the home folder, as stored. Missing or broken: the default, so a damaged file
    /// never turns the `.env` guard off.
    static func load(from url: URL = url) -> [String] {
        guard let data = FileManager.default.contents(atPath: url.path),
              let folders = try? JSONDecoder().decode([String].self, from: data) else { return defaultFolders }
        let valid = folders.filter { (try? validated($0)) != nil }
        return valid.isEmpty ? defaultFolders : valid
    }

    static func absolute(home: String = Home.path, folders: [String] = load()) -> [String] {
        folders.map { home + "/" + $0 }
    }

    /// A folder picked in the app, as the path below the home folder that is stored.
    static func relative(_ picked: String, home: String = Home.path) throws -> String {
        let real = DeleteGuard.canonical(picked), home = DeleteGuard.canonical(home)
        guard real.hasPrefix(home + "/") else { throw CLIError("pick a folder inside your home folder") }
        return try validated(String(real.dropFirst(home.count + 1)))
    }

    /// Plain folder names only: each one becomes part of a sandbox regex.
    static func validated(_ folder: String) throws -> String {
        let parts = folder.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 6, parts.allSatisfy({ part in
            !part.isEmpty && part != "." && part != ".."
                && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || " -_.".contains($0)) }
        }) else { throw CLIError("\(PromptText.quoted(folder, cap: 60)) is not a plain folder below your home folder") }
        return folder
    }

    static func save(_ folders: [String], to url: URL = url) throws {
        let folders = try folders.map(validated)
        guard !folders.isEmpty else { throw CLIError("keep at least one code folder") }
        if url == Self.url { try Support.ensureFolder() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        try encoder.encode(folders).write(to: url, options: .atomic)
        chmod(url.path, 0o600)
    }

    /// Claude Code's project folder for a checkout ("-Users-me-workspace-my-app") → "my-app".
    static func projectName(_ encoded: String, folders: [String] = load()) -> String {
        for folder in folders {
            let marker = "-" + folder.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ".", with: "-") + "-"
            if let range = encoded.range(of: marker), range.upperBound < encoded.endIndex { return String(encoded[range.upperBound...]) }
        }
        return encoded.split(separator: "-").last.map(String.init) ?? encoded
    }
}
