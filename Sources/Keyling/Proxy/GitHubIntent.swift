import Foundation

/// One gh action an agent asked for while the user was away, kept as what it means rather than
/// the bytes gh sent. When the user approves it, Keyling builds a fresh REST request from it.
/// Releases are not here: agents are refused them outright, so nothing of theirs waits for approval.
enum GitHubIntent: Codable, Equatable {
    case openPullRequest(repo: String, head: String, base: String, title: String, body: String, draft: Bool)
    /// `headSha`: the commit the agent saw. GitHub refuses the merge if the head moved since.
    case merge(repo: String, number: Int, method: String, headSha: String)
    case review(repo: String, number: Int, event: String, body: String, headSha: String)
    case dispatch(repo: String, workflow: String, ref: String, inputs: [String: String])
    case comment(repo: String, number: Int, body: String)

    struct Numbered: Equatable {
        var repo: String
        var number: Int
        var headSha: String?
    }

    struct PullRequestState: Equatable {
        /// OPEN, CLOSED or MERGED.
        var state: String
        var headSha: String
    }

    /// What GitHub says about the targets a request names. Empty when the caller's grant is locked:
    /// then only requests that name everything themselves can be queued.
    struct Lookup {
        var node: (String) -> Numbered?
        var pullRequest: (_ repo: String, _ number: Int) -> PullRequestState?

        static let none = Lookup(node: { _ in nil }, pullRequest: { _, _ in nil })

        static func github(_ authorization: String) -> Lookup {
            Lookup(node: { GitHubLookup.numbered(node: $0, authorization: authorization) },
                   pullRequest: { GitHubLookup.pullRequest(repo: $0, number: $1, authorization: authorization) })
        }
    }

    var repo: String {
        switch self {
        case .openPullRequest(let repo, _, _, _, _, _), .merge(let repo, _, _, _), .review(let repo, _, _, _, _),
             .dispatch(let repo, _, _, _), .comment(let repo, _, _): repo
        }
    }

    /// The pull request whose state is checked again before it runs.
    var pullRequest: (number: Int, headSha: String)? {
        switch self {
        case .merge(_, let number, _, let sha), .review(_, let number, _, _, let sha): (number, sha)
        default: nil
        }
    }

    /// In plain words, for the agent, the queue view and the Touch ID prompt.
    var summary: String {
        switch self {
        case .openPullRequest(let repo, let head, let base, _, _, let draft):
            "open a \(draft ? "draft " : "")pull request in \(repo) from \(PromptText.clean(head, cap: 60)) into \(PromptText.clean(base, cap: 60))"
        case .merge(let repo, let number, let method, _):
            "merge pull request \(repo)#\(number)" + (method == "merge" ? "" : " (\(method))")
        case .review(let repo, let number, let event, _, _):
            switch event {
            case "APPROVE": "approve pull request \(repo)#\(number)"
            case "REQUEST_CHANGES": "request changes on pull request \(repo)#\(number)"
            default: "review pull request \(repo)#\(number)"
            }
        case .dispatch(let repo, let workflow, let ref, let inputs):
            "run workflow \(workflow) in \(repo) on \(PromptText.clean(ref, cap: 60))"
                + (inputs.isEmpty ? "" : " with " + PromptText.clean(inputs.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
                    .joined(separator: ", "), cap: 120))
        case .comment(let repo, let number, _):
            "comment on \(repo)#\(number)"
        }
    }

    /// The words the agent wrote (a title, a comment), shortened, for the queue view.
    var text: String? {
        let raw: String = switch self {
        case .openPullRequest(_, _, _, let title, _, _): title
        case .review(_, _, _, let body, _), .comment(_, _, let body): body
        case .merge, .dispatch: ""
        }
        let clean = PromptText.clean(raw, cap: 160)
        return clean.isEmpty ? nil : clean
    }

    /// The REST request that does it.
    var request: ProxyRequest {
        let (method, path, object): (String, String, [String: Any]) = switch self {
        case .openPullRequest(let repo, let head, let base, let title, let body, let draft):
            ("POST", "/repos/\(repo)/pulls", ["title": title, "head": head, "base": base, "body": body, "draft": draft])
        case .merge(let repo, let number, let method, let sha):
            ("PUT", "/repos/\(repo)/pulls/\(number)/merge", ["merge_method": method, "sha": sha])
        case .review(let repo, let number, let event, let body, let sha):
            ("POST", "/repos/\(repo)/pulls/\(number)/reviews", ["event": event, "body": body, "commit_id": sha])
        case .dispatch(let repo, let workflow, let ref, let inputs):
            ("POST", "/repos/\(repo)/actions/workflows/\(workflow)/dispatches", ["ref": ref, "inputs": inputs])
        case .comment(let repo, let number, let body):
            ("POST", "/repos/\(repo)/issues/\(number)/comments", ["body": body])
        }
        let body = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return ProxyRequest(method: method, host: "api.github.com", path: path, body: Array(body))
    }
}

// MARK: From a proxied request

extension GitHubIntent {
    /// The one gh action `r` asks for, or nil when it is anything else or Keyling can't name all of
    /// it: an unknown field, a literal or fragment input, a node GitHub doesn't place, a pull
    /// request whose head commit is unknown. Those keep their refusal.
    static func of(_ r: ProxyRequest, lookup: Lookup) -> GitHubIntent? {
        guard r.host == "api.github.com", r.query == nil,
              let object = (try? JSONSerialization.jsonObject(with: Data(r.body))) as? [String: Any] else { return nil }
        let segs = GitHubPolicy.segments(r.path)
        if segs == ["graphql"] {
            // GitHub's own answer names the repo, still it ends up in a path.
            guard r.method == "POST", let intent = graphql(object, lookup: lookup) else { return nil }
            let parts = intent.repo.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            return parts.count == 2 && repoName(parts[0], parts[1]) != nil ? intent : nil
        }
        guard segs.count >= 4, segs[0] == "repos", let repo = repoName(segs[1], segs[2]) else { return nil }
        let rest = Array(segs.dropFirst(3))
        let keys = Set(object.keys)
        switch (r.method, rest.count) {
        case ("POST", 1) where rest == ["pulls"]:
            guard keys.isSubset(of: ["title", "head", "base", "body", "draft"]) else { return nil }
            return openPullRequest(repo: repo, head: object["head"], base: object["base"], title: object["title"],
                                   body: object["body"], draft: object["draft"])
        case ("PUT", 3) where rest[0] == "pulls" && rest[2] == "merge":
            guard let number = Int(rest[1]), keys.isSubset(of: ["merge_method", "sha"]),
                  let method = mergeMethod(object["merge_method"] ?? "merge"),
                  let sha = (object["sha"] as? String) ?? lookup.pullRequest(repo, number)?.headSha else { return nil }
            return .merge(repo: repo, number: number, method: method, headSha: sha)
        case ("POST", 3) where rest[0] == "pulls" && rest[2] == "reviews":
            guard let number = Int(rest[1]), keys.isSubset(of: ["event", "body", "commit_id"]),
                  let event = reviewEvent(object["event"]), let body = optionalString(object["body"]),
                  let sha = (object["commit_id"] as? String) ?? lookup.pullRequest(repo, number)?.headSha else { return nil }
            return .review(repo: repo, number: number, event: event, body: body, headSha: sha)
        case ("POST", 3) where rest[0] == "issues" && rest[2] == "comments":
            guard let number = Int(rest[1]), keys == ["body"], let body = object["body"] as? String else { return nil }
            return .comment(repo: repo, number: number, body: body)
        case ("POST", 4) where rest[0] == "actions" && rest[1] == "workflows" && rest[3] == "dispatches":
            guard isName(rest[2]), keys.isSubset(of: ["ref", "inputs"]), let ref = object["ref"] as? String, !ref.isEmpty,
                  let inputs = (object["inputs"] ?? [String: String]()) as? [String: String] else { return nil }
            return .dispatch(repo: repo, workflow: rest[2], ref: ref, inputs: inputs)
        default:
            return nil
        }
    }

    /// gh's own shape: one mutation, written directly, `input: $variable`.
    private static func graphql(_ object: [String: Any], lookup: Lookup) -> GitHubIntent? {
        guard let query = object["query"] as? String, let summary = try? GraphQLScan.scan(query),
              summary.operationCount == 1, summary.mutationFieldCount == 1, !summary.mutationUsesFragments,
              let field = summary.directMutationFields.first, field.arguments.count == 1,
              case .variable(let variable)? = field.arguments["input"],
              let input = (object["variables"] as? [String: Any])?[variable] as? [String: Any] else { return nil }
        let keys = Set(input.keys).subtracting(["clientMutationId"])
        switch field.name {
        case "createPullRequest":
            // maintainerCanModify true is what REST does by default; false would be lost.
            guard keys.isSubset(of: ["repositoryId", "baseRefName", "headRefName", "title", "body", "draft", "maintainerCanModify"]),
                  input["maintainerCanModify"].map(GitHubPolicy.isTrue) ?? true,
                  let node = input["repositoryId"] as? String, let repo = lookup.node(node)?.repo else { return nil }
            return openPullRequest(repo: repo, head: input["headRefName"], base: input["baseRefName"], title: input["title"],
                                   body: input["body"], draft: input["draft"])
        case "mergePullRequest":
            guard keys.isSubset(of: ["pullRequestId", "mergeMethod", "expectedHeadOid"]),
                  let method = mergeMethod(input["mergeMethod"] ?? "MERGE"),
                  let target = (input["pullRequestId"] as? String).flatMap(lookup.node),
                  let sha = (input["expectedHeadOid"] as? String) ?? target.headSha else { return nil }
            return .merge(repo: target.repo, number: target.number, method: method, headSha: sha)
        case "addPullRequestReview":
            guard keys.isSubset(of: ["pullRequestId", "event", "body", "commitOID"]),
                  let event = reviewEvent(input["event"]), let body = optionalString(input["body"]),
                  let target = (input["pullRequestId"] as? String).flatMap(lookup.node),
                  let sha = (input["commitOID"] as? String) ?? target.headSha else { return nil }
            return .review(repo: target.repo, number: target.number, event: event, body: body, headSha: sha)
        case "addComment":
            guard keys == ["subjectId", "body"], let body = input["body"] as? String,
                  let target = (input["subjectId"] as? String).flatMap(lookup.node) else { return nil }
            return .comment(repo: target.repo, number: target.number, body: body)
        default:
            return nil
        }
    }

    private static func openPullRequest(repo: String, head: Any?, base: Any?, title: Any?, body: Any?, draft: Any?) -> GitHubIntent? {
        guard let head = head as? String, let base = base as? String, let title = title as? String,
              !head.isEmpty, !base.isEmpty, !title.isEmpty, let body = optionalString(body) else { return nil }
        guard draft == nil || draft is NSNull || GitHubPolicy.isBoolean(draft) else { return nil }
        return .openPullRequest(repo: repo, head: head, base: base, title: title, body: body, draft: GitHubPolicy.isTrue(draft))
    }

    private static func optionalString(_ value: Any?) -> String? {
        switch value {
        case nil, is NSNull: ""
        case let text as String: text
        default: nil
        }
    }

    private static func mergeMethod(_ value: Any) -> String? {
        guard let method = (value as? String)?.lowercased(), ["merge", "squash", "rebase"].contains(method) else { return nil }
        return method
    }

    private static func reviewEvent(_ value: Any?) -> String? {
        guard let event = (value as? String)?.uppercased(), ["APPROVE", "REQUEST_CHANGES", "COMMENT"].contains(event) else { return nil }
        return event
    }

    /// GitHub's owner, repo and workflow file names: letters, digits, `.`, `-` and `_`.
    static func isName(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 100 && text != "." && text != ".."
            && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }

    /// "owner/repo" in lower case, or nil for a name that is not one (`/repositories/{id}` gives "_").
    static func repoName(_ owner: String, _ name: String) -> String? {
        guard isName(owner), isName(name), name != "_" else { return nil }
        return "\(owner)/\(name)".lowercased()
    }
}
