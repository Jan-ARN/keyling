import Foundation

/// The menu bar menu's line that says how Keyling guards Claude Code, from ~/.claude/settings.json.
enum ClaudeCodeModeItem {
    static func row(_ mode: ClaudeSetup.Mode, codeFolders: [String]) -> MenuRow {
        switch mode {
        case .sandbox:
            MenuRow(title: "Claude Code: Sandbox", subtitle: codeFolders.map { "~/" + $0 }.joined(separator: ", "), symbol: "checkmark.shield")
        case .popup:
            MenuRow(title: "Claude Code: Popup Only", subtitle: "No sandbox", symbol: "shield")
        case .off:
            MenuRow(title: "Claude Code: Not Guarded", subtitle: "Run keyling setup claude", symbol: "exclamationmark.shield")
        }
    }

    static func currentMode(home: String = Home.path) -> ClaudeSetup.Mode {
        ClaudeSetup.currentMode(FileManager.default.contents(atPath: home + "/.claude/settings.json"))
    }
}
