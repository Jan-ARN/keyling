import Foundation

/// A Bash call split into its commands, for the delete check to read paths from. Only plain words:
/// anything the shell would expand, redirect or run gives nil.
enum ShellWords {
    struct Segment: Equatable {
        var words: [String]
        /// Runs only when the segment before succeeded.
        var afterAnd: Bool
        /// Runs only when the segment before failed.
        var afterOr = false
        /// Its output goes into filters, whose exit status (no pipefail) and subshell (a piped `cd`) hide its own.
        var piped = false

        /// A `cd` that surely moves the commands after it.
        var movesTheRest: Bool { words.first == "cd" && words.count == 2 && !piped && !afterOr }
    }

    /// Programs that only read and print. They may share a plain git call, as a command of their own
    /// or after a `|`, because nothing they do can delete a file. (Not `rg` or `sort`: `--pre` and `--compress-program` run programs.)
    static let readOnlyPrograms: Set<String> = ["ls", "echo", "printf", "pwd", "true", "cat", "head", "tail", "grep", "egrep",
                                                "fgrep", "wc", "uniq", "cut", "tr", "date", "basename", "dirname", "column"]

    /// Output thrown away or merged; anything else that redirects is refused.
    private static let harmlessRedirects = ["2>&1", "2>/dev/null", ">/dev/null", "1>/dev/null", "&>/dev/null"]

    /// The call split into commands on unquoted `&&`, `||` and `;`, quotes removed, each command's
    /// pipe into read-only filters dropped. Also allowed: `2>&1` and output sent to /dev/null. Nil
    /// for anything else the shell would expand, redirect or run.
    static func segments(_ command: String) -> [Segment]? {
        let text = Substring(command.trimmingCharacters(in: .whitespacesAndNewlines))
        var segments: [Segment] = [], words: [String] = [], word = "", inWord = false, afterAnd = false, afterOr = false
        var piped = false
        var head: [String]?
        var quote: Character?
        func endWord() { if inWord { words.append(word) }; word = ""; inWord = false }
        func endStage() -> Bool {
            endWord()
            guard let first = words.first else { return false }
            if head == nil { head = words } else if readOnlyPrograms.contains(first) { piped = true } else { return false }
            words = []
            return true
        }
        func endSegment(_ joint: String) -> Bool {
            guard endStage(), let command = head else { return false }
            segments.append(Segment(words: command, afterAnd: afterAnd, afterOr: afterOr, piped: piped))
            head = nil; piped = false; afterAnd = joint == "&&"; afterOr = joint == "||"
            return true
        }
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            if let open = quote {
                if c == open { quote = nil } else if open == "\"" && "$`\\".contains(c) { return nil } else { word.append(c) }
            } else if c == "'" || c == "\"" {
                quote = c; inWord = true
            } else if c == " " || c == "\t" {
                endWord()
            } else if !inWord, let redirect = harmlessRedirects.first(where: { text[i...].hasPrefix($0) }),
                      text[i...].dropFirst(redirect.count).first.map({ " \t;&|".contains($0) }) ?? true {
                i = text.index(i, offsetBy: redirect.count - 1)
            } else if c == ";" {
                guard endSegment(";") else { return nil }
            } else if c == "&" || c == "|" {
                let next = text.index(after: i)
                if next < text.endIndex, text[next] == c {
                    guard endSegment(String([c, c])) else { return nil }
                    i = next
                } else {
                    guard c == "|", endStage() else { return nil }
                }
            } else if "`$<>(){}\\\n*?[]".contains(c) {
                return nil
            } else {
                word.append(c); inWord = true
            }
            i = text.index(after: i)
        }
        guard quote == nil, endSegment(";") else { return nil }
        return segments
    }

    static func resolve(_ word: String, from dir: String, home: String = Home.url.path) -> String {
        let target = word.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        if target.hasPrefix("/") { return target }
        if target == "~" || target.hasPrefix("~/") { return home + target.dropFirst() }
        return dir + "/" + target
    }
}
