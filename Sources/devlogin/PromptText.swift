import Foundation

/// Text that ends up in a Touch ID prompt or a notification. Parts of it come from other
/// processes (paths, program names), so it is stripped of anything that could fake a line
/// break, reorder text or hide characters, and capped.
enum PromptText {
    static let cap = 200

    private static func isHidden(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: true
        default: false
        }
    }

    /// One line of visible text, at most `cap` characters, with "…(+n)" for what was cut.
    static func clean(_ text: String, cap: Int = cap) -> String {
        var scalars = String.UnicodeScalarView()
        var lastWasSpace = false
        for s in text.unicodeScalars {
            let space = isHidden(s) || s.properties.isWhitespace
            if space {
                if !lastWasSpace, !scalars.isEmpty { scalars.append(" ") }
            } else {
                scalars.append(s)
            }
            lastWasSpace = space
        }
        let line = String(scalars).trimmingCharacters(in: .whitespaces)
        guard line.count > cap else { return line }
        return String(line.prefix(cap)) + "…(+\(line.count - cap))"
    }

    static func quoted(_ text: String, cap: Int = 80) -> String { "“\(clean(text, cap: cap).replacingOccurrences(of: "”", with: "\""))”" }

    static func reason(_ text: String) -> String { clean(text) }

    /// "Claude Code wants to use gh for “POST /repos/a/b/issues”".
    static func request(caller: String, method: String, path: String) -> String {
        request(caller: caller, action: "\(method) \(path)")
    }

    static func request(caller: String, action: String) -> String {
        clean("\(clean(caller, cap: 60)) wants to use GitHub: \(quoted(action))")
    }
}
