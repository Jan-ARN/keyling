import AppKit

/// The menu bar menu's line that says how Keyling guards Claude Code, from ~/.claude/settings.json.
enum ClaudeCodeModeItem {
    static func title(_ mode: ClaudeSetup.Mode, codeFolders: [String]) -> String {
        switch mode {
        case .sandbox: "Claude Code: sandbox in " + codeFolders.map { "~/" + $0 }.joined(separator: ", ")
        case .popup: "Claude Code: popup only"
        case .off: "Claude Code: not guarded (keyling setup claude)"
        }
    }

    static func make(home: String = Home.path) -> NSMenuItem {
        let mode = ClaudeSetup.currentMode(FileManager.default.contents(atPath: home + "/.claude/settings.json"))
        let item = NSMenuItem(title: title(mode, codeFolders: CodeFolders.load()), action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
}
