import Foundation

/// The files and folders Keyling guards whatever the user lists: what switches the protection off or
/// runs code later in the user's own terminal. Changing one asks for Touch ID.
enum Protection {
    static func escapeRegex(_ s: String) -> String {
        NSRegularExpression.escapedPattern(for: s)
    }

    /// Folders under home whose contents tools delete all the time and that can be rebuilt.
    static let rebuildableNames = ["node_modules", "target", "dist", "build", ".build", "DerivedData", ".next", ".nuxt",
                                   ".turbo", ".cache", ".parcel-cache", ".vite", ".svelte-kit", "coverage", "__pycache__",
                                   ".pytest_cache", ".mypy_cache", ".ruff_cache", ".gradle", ".cxx", ".expo", "Pods", ".tox",
                                   "storybook-static"]

    /// terminal, at login, on the next git commit). Paths relative to home, then patterns anywhere.
    static let protectedFiles = [".claude/settings.json", ".claude/settings.local.json", ".claude.json", ".local/bin/keyling",
                                 ".gitconfig", ".zshrc", ".zshenv", ".zprofile", ".zlogin",
                                 ".zlogout", ".bashrc", ".bash_profile", ".profile", ".claude/CLAUDE.md", ".config/starship.toml"]
    /// Hooks, plugins, launch agents, shell and git config, and the bin folders on PATH: whatever is
    /// dropped there runs later in the user's terminal, at login or in a hook.
    static let protectedFolders = [".claude/hooks", ".claude/plugins", "Applications/Keyling.app", "Library/LaunchAgents",
                                   ".ssh", ".config/fish", ".config/git", ".config/atuin", ".local/share/claude",
                                   ".local/bin", ".bun/bin", ".cargo/bin", ".local/share/fnm"]
    /// Outside home: programs the user's own shell runs.
    static let protectedSystemFolders = ["/opt/homebrew", "/usr/local"]
    /// Claude Code settings, git and husky hooks, and MCP configs (Claude Code, Cursor and Gemini CLI start
    /// those servers on their own), in any repo. Only under home (`underHome`): a test's fake
    /// home in the temp folder is no one's real config.
    static let protectedPatterns = [#"/\.claude/settings(\.local)?\.json$"#, #"/\.git/hooks/[^/.]*$"#, #"/\.git/modules/.*/hooks/[^/.]*$"#, #"/\.husky/"#,
                                    #"/\.mcp\.json$"#, #"/\.cursor/mcp\.json$"#, #"/\.gemini/settings\.json$"#]
    /// The folders holding those: moved away, edited and moved back, they change the files without a write to their paths.
    static let protectedPatternFolders = [#"/\.git/hooks$"#, #"/\.git/modules/.*/hooks$"#, #"/\.(claude|husky|cursor|gemini)$"#]
    /// `update-build`: the updater builds that checkout outside the sandbox.
    static let protectedSupportFiles = ["delete-guard.log", "watch-settings.json", "watch-allowlist.json", "update-build",
                                        SecretReads.exceptionsName, DiscordAlertSettings.fileName, ProtectedPaths.fileName, CodeFolders.fileName,
                                        WatchDecoys.fileName, QueueFile.fileName]

    static func underHome(_ pattern: String, home: String) -> String {
        "^" + escapeRegex(home) + "(/.*)?" + pattern
    }


    /// Case-insensitive, like APFS: `.claude/Settings.local.json` is the same file to Claude Code.
    /// Where safety files and folders that are links (dotfiles) lead. The kernel checks the path a
    /// write lands on, so a rule for the link alone would leave its target open. Read when the
    /// profile is built, for each call.
    static func linkTargets(home: String) -> (files: [String], folders: [String]) {
        // A file that isn't there yet would be created through the nearest folder that is.
        let resolved = { (path: String) -> String? in
            var existing = path, rest: [String] = []
            while Doctor.resolvedPath(existing) == nil, existing.count > home.count {
                rest.insert((existing as NSString).lastPathComponent, at: 0)
                existing = (existing as NSString).deletingLastPathComponent
            }
            return Doctor.resolvedPath(existing).map { ([$0] + rest).joined(separator: "/") }
        }
        let target = { (relative: String) -> String? in
            let path = home + "/" + relative
            return resolved(path).flatMap { $0 == path || $0 == DeleteGuard.canonical(home) + "/" + relative ? nil : $0 }
        }
        // The settings files' rule is a pattern that a dotfiles path (`dotfiles/claude/settings.json`) misses.
        let settings = [".claude/settings.json", ".claude/settings.local.json"]
        return ((protectedFiles + settings).compactMap(target), protectedFolders.compactMap(target))
    }

    static func isProtected(_ path: String, home: String, support: String) -> Bool {
        let linked = linkTargets(home: home)
        if linked.files.contains(where: { $0.lowercased() == path.lowercased() })
            || linked.folders.contains(where: { path.lowercased() == $0.lowercased() || path.lowercased().hasPrefix($0.lowercased() + "/") }) {
            return true
        }
        let other = Support.otherName(of: support)?.lowercased()
        let path = path.lowercased(), home = home.lowercased(), support = support.lowercased()
        let under = { (folder: String) in path == folder || path.hasPrefix(folder + "/") }
        if let other, under(other) { return true }
        if protectedFiles.contains(where: { path == home + "/" + $0.lowercased() }) { return true }
        if protectedFolders.contains(where: { under(home + "/" + $0.lowercased()) }) { return true }
        if protectedSupportFiles.contains(where: { under(support + "/" + $0.lowercased()) }) { return true }
        if protectedSystemFolders.contains(where: { under($0) }) { return true }
        return protectedPatterns.contains { path.range(of: underHome($0, home: home), options: [.regularExpression, .caseInsensitive]) != nil }
    }

    /// Found by looking for `.git`, not by asking git: git would run programs named in the repo's config.
    static func repoRoot(_ dir: String) -> String? {
        var url = URL(fileURLWithPath: dir)
        while url.path != "/" {
            if FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) { return url.path }
            url.deleteLastPathComponent()
        }
        return nil
    }
}
