import Foundation

/// Browser cookie and saved-password files named in a process's arguments: what stealers copy
/// (`cp …/Default/Cookies /tmp/x`, `sqlite3 …/cookies.sqlite`) to log in as the user elsewhere.
/// The Safe Storage keychain items that decrypt Chromium cookies are the keychain check's job.
enum WatchBrowserFiles {
    struct Hit: Equatable {
        var browser: String
        /// "cookies", "saved passwords" or "password key".
        var store: String
    }

    /// Folders under `Library/Application Support/` and the browser each belongs to.
    static let chromiumRoots: [(folder: String, browser: String)] = [
        ("Google/Chrome", "Chrome"), ("BraveSoftware/Brave-Browser", "Brave"), ("Microsoft Edge", "Edge"),
        ("Arc/User Data", "Arc"), ("Chromium", "Chromium"), ("Vivaldi", "Vivaldi"), ("com.operasoftware.Opera", "Opera"),
    ]

    private static let chromiumFile = try! NSRegularExpression(
        pattern: #"/(Cookies|Login Data)(-journal|-wal| For Account)?(?=$|[\s"'/])"#)
    private static let firefoxFile = try! NSRegularExpression(pattern: #"(cookies\.sqlite|logins\.json|key4\.db)"#, options: .caseInsensitive)
    private static let safariFile = "Cookies.binarycookies"

    /// The browser store the arguments (after argv[0]) name, if any. Arguments are joined, so a
    /// `sh -c '…'` string counts, and `\ ` is read as a space; `~` and `$HOME` forms match as well.
    static func match(_ arguments: [String]) -> Hit? {
        let text = arguments.dropFirst().joined(separator: " ").replacingOccurrences(of: "\\ ", with: " ")
        // Cheap test first: this runs for every new process.
        let lower = text.lowercased()
        guard lower.contains("cookies") || lower.contains("login data") || lower.contains("logins.json") || lower.contains("key4.db")
        else { return nil }
        if text.range(of: safariFile, options: .caseInsensitive) != nil { return Hit(browser: "Safari", store: "cookies") }
        let support = "Application Support/"
        if text.range(of: support + "Firefox/", options: .caseInsensitive) != nil, let file = first(firefoxFile, in: text) {
            return Hit(browser: "Firefox", store: file.lowercased() == "cookies.sqlite" ? "cookies" : file.lowercased() == "key4.db" ? "password key" : "saved passwords")
        }
        for root in chromiumRoots where text.range(of: support + root.folder, options: .caseInsensitive) != nil {
            if let file = first(chromiumFile, in: text) {
                return Hit(browser: root.browser, store: file.contains("Cookies") ? "cookies" : "saved passwords")
            }
        }
        return nil
    }

    private static func first(_ regex: NSRegularExpression, in text: String) -> String? {
        guard let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let r = Range(m.range, in: text) else { return nil }
        return String(text[r])
    }

    // MARK: The browsers themselves

    /// Team IDs of the browsers that may touch their own files. Google and Mozilla are checked
    /// against the installed apps; Brave, Microsoft, The Browser Company, Vivaldi and Opera are
    /// not installed here and not verified against an installed copy: a wrong ID that belongs to
    /// another developer would exempt that developer's programs from this check.
    static let browserTeams = ["EQHXZ8M8AV", "43AQ936H96", "KL8N8XSYF4", "UBF8T346G9", "S6N382Y83G", "4XF3XNRN6Y", "A2P9LX4JPN"]

    /// Signed by one of those teams. Safari and WebKit are Apple's, so they go by identifier:
    /// Apple also signs sqlite3, cp and python3, which are what stealers use.
    static let browserRequirement = "anchor apple generic and ("
        + browserTeams.map { "certificate leaf[subject.OU] = \"\($0)\"" }.joined(separator: " or ") + ")"
    static let appleBrowserIdentifiers = ["com.apple.Safari", "com.apple.WebKit."]

    static func isAppleBrowser(identifier: String) -> Bool {
        appleBrowserIdentifiers.contains { identifier == $0 || ($0.hasSuffix(".") && identifier.hasPrefix($0)) || identifier.hasPrefix($0 + ".") }
    }
}
