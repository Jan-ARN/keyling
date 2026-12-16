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

    // MARK: Touch ID prompts

    /// Between the parts of a prompt. Apple documents `localizedReason` only as one short string
    /// that macOS puts in the dialog's title ("<App> is trying to <reason>."), never that a line
    /// break renders there, so prompts stay one line.
    static let separator = " · "

    /// The `localizedReason` for a Touch ID prompt: WHAT, for how long, and WHO is asking, e.g.
    /// "use GitHub for 15 min · asked by Claude Code · gh pr view". `what` is a verb phrase, since
    /// macOS reads it after "<App> is trying to"; it must not name the app. WHAT gets most of the
    /// budget (it is what the user approves), WHO and the duration have their own caps so nothing can
    /// push them out, and the context gets what is left or is dropped. The result is never empty
    /// (LocalAuthentication throws on an empty reason).
    static func touchID(_ what: String, window: Int? = nil, by who: String? = nil, context: String? = nil) -> String {
        var action = clean(what, cap: whatCap)
        if action.isEmpty { action = "unlock a secret" }
        if let window { action += window > 0 ? " for \(duration(window))" : " once" }
        var line = action
        if let who = who.map({ clean($0, cap: 48) }), !who.isEmpty { line += separator + "asked by \(who)" }
        let room = cap - line.count - separator.count - 7 // 7: room for "…(+n)"
        if let context = context.map({ clean($0, cap: max(room, 0)) }), room >= 12, !context.isEmpty { line += separator + context }
        return line
    }

    /// WHAT's share of `cap`: what is left after WHO ("asked by " + 48 + "…(+n)"), the longest
    /// duration and the separators.
    static let whatCap = 110

    /// "15 min", "1 h", "8 h 30 min".
    static func duration(_ seconds: Int) -> String {
        let minutes = max(seconds / 60, 1)
        guard minutes >= 60 else { return "\(minutes) min" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(rest) min"
    }

    /// What a secret is used as: "GitHub" for the gh proxy, the service for other profiles,
    /// else its id.
    static func subject(id: String, profile: String?) -> String {
        guard let p = profile.flatMap(ProxyProfile.named) else { return id }
        return p.name == ProxyProfile.github.name ? p.subject : "\(p.subject) (\(id))"
    }

    /// A step-up rule in plain words ("merge pull request a/b#12"). `target` is what the policy
    /// names for GraphQL (the PR node id). Anything unknown is the quoted METHOD and path.
    static func githubAction(rule: String, method: String, path: String, target: String? = nil) -> String {
        let segs = path.split(separator: "?", maxSplits: 1).first.map { $0.split(separator: "/").map(String.init) } ?? []
        func after(_ name: String, cap: Int = 30) -> String? {
            guard let i = segs.firstIndex(of: name), i + 1 < segs.count else { return nil }
            return clean(segs[i + 1], cap: cap)
        }
        let repo: String? = {
            if segs.count >= 3, segs[0] == "repos" { return "\(clean(segs[1], cap: 30))/\(clean(segs[2], cap: 30))" }
            if segs.count >= 2, segs[0] == "repositories" { return "repository \(clean(segs[1], cap: 20))" }
            return nil
        }()
        let pr = repo.flatMap { r in after("pulls", cap: 12).map { r.hasPrefix("repository") ? "\(r) #\($0)" : "\(r)#\($0)" } }
        let node = target.map { clean($0, cap: 40) }.flatMap { $0.isEmpty ? nil : $0 }
        let fallback = "send \(quoted("\(method) \(path)"))"
        switch rule {
        case "pr-merge": return pr.map { "merge pull request \($0)" } ?? fallback
        case "pr-approve": return pr.map { "approve a review of pull request \($0)" } ?? fallback
        case "workflow-dispatch":
            guard let repo else { return fallback }
            let run = after("workflows").map { "run workflow \($0) in \(repo)" } ?? "run a workflow in \(repo)"
            return run + (target.map { " (\(clean($0, cap: 80)))" } ?? "")
        case "release-create": return repo.map { "publish a release in \($0)" } ?? fallback
        case "release-update": return repo.map { "edit a release in \($0)" } ?? fallback
        case "release-upload": return repo.map { "upload a release file to \($0)" } ?? fallback
        case "graphql:mergePullRequest": return node.map { "merge pull request \($0)" } ?? fallback
        case "graphql:enablePullRequestAutoMerge": return node.map { "turn on auto-merge for pull request \($0)" } ?? fallback
        case "graphql:approve": return node.map { "approve a review of pull request \($0)" } ?? fallback
        default:
            if rule.hasPrefix("human:") {
                if let target, !target.isEmpty { return clean(target, cap: 120) }
                if let repo, segs.count == 3, method == "DELETE" { return "delete the repository \(repo)" }
                if let repo, segs.count == 3, method == "PATCH" { return "change the settings of \(repo), visibility included" }
                return fallback
            }
            if rule.hasPrefix("graphql:") {
                let name = clean(String(rule.dropFirst("graphql:".count)), cap: 40)
                return "run GraphQL \(name)" + (node.map { " on \($0)" } ?? "")
            }
            return fallback
        }
    }
}
