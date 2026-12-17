import Foundation

/// What gh may do through the proxy: reads are open, writes only on an allowlist, a few
/// high-impact writes need Touch ID, and some endpoints are never reachable at all.
enum GitHubPolicy {
    static let graphqlBodyCap = 1 << 20
    static let restBodyCap = 10 << 20
    /// Release assets (step-up only): binaries are often larger than an API body.
    static let uploadBodyCap = 200 << 20

    /// Never allowed for an agent, not even by an extra rule: credential-issuing endpoints, and the
    /// writes a worm uses to spread or persist (new repos, pushed contents and refs, workflows,
    /// members). A call the user started asks for Touch ID instead.
    static let hardDeny: [RoutePattern] = [
        "* /authorizations/**", "* /applications/**", "* /admin/**", "* /enterprises/**",
        "* /repos/*/*/actions/runners/**", "* /orgs/*/actions/runners/**", "* /orgs/*/actions/runner-groups/**",
        "* /repos/*/*/hooks/**", "* /orgs/*/hooks/**", "* /repos/*/*/keys/**",
        "POST|PUT|PATCH|DELETE /user/keys/**", "POST|PUT|PATCH|DELETE /user/gpg_keys/**",
        "POST|PUT|PATCH|DELETE /user/ssh_signing_keys/**", "POST|PUT|PATCH|DELETE /user/emails/**",
        "POST|PUT|PATCH|DELETE /user/repos/**", "POST|PUT|PATCH|DELETE /orgs/*/repos/**",
        "PATCH|DELETE /repos/*/*", "POST|PUT|PATCH|DELETE /repos/*/*/transfer/**",
        "POST|PUT|PATCH|DELETE /repos/*/*/forks/**", "POST|PUT|PATCH|DELETE /repos/*/*/generate/**",
        "POST|PUT|PATCH|DELETE /repos/*/*/contents/**", "POST|PUT|PATCH|DELETE /repos/*/*/git/**",
        "POST|PUT|PATCH|DELETE /repos/*/*/merges/**", "POST|PUT|PATCH|DELETE /repos/*/*/branches/**",
        "POST|PUT|PATCH|DELETE /repos/*/*/rulesets/**", "POST|PUT|PATCH|DELETE /repos/*/*/dispatches/**",
        "POST|PUT|PATCH|DELETE /repos/*/*/actions/permissions/**", "POST|PUT|PATCH|DELETE /repos/*/*/actions/secrets/**",
        "POST|PUT|PATCH|DELETE /repos/*/*/actions/variables/**", "POST|PUT|PATCH|DELETE /repos/*/*/environments/**",
        "POST|PUT|PATCH|DELETE /repos/*/*/actions/workflows/*/enable/**",
        "POST|PUT|PATCH|DELETE /orgs/*/actions/**", "POST|PUT|PATCH|DELETE /repos/*/*/collaborators/**",
        "POST|PUT|PATCH|DELETE /orgs/*/members/**", "POST|PUT|PATCH|DELETE /orgs/*/memberships/**",
        "POST|PUT|PATCH|DELETE /orgs/*/invitations/**", "POST|PUT|PATCH|DELETE /gists/**",
        "POST|PUT|PATCH|DELETE /repos/*/*/pages/**", "POST|PUT|PATCH|DELETE /repos/*/*/codespaces/**",
        "POST|PUT|PATCH|DELETE /user/codespaces/**", "POST|PUT|PATCH|DELETE /repos/*/*/import/**",
    ].map(RoutePattern.init)

    /// Writes gh's everyday issue, PR, label and Actions commands need.
    static let writeAllow: [(name: String, pattern: RoutePattern)] = [
        ("issue-create", "POST /repos/*/*/issues"),
        ("issue-update", "PATCH /repos/*/*/issues/{n}"),
        ("issue-comment", "POST /repos/*/*/issues/{n}/comments"),
        ("issue-comment-edit", "PATCH|DELETE /repos/*/*/issues/comments/{n}"),
        ("issue-labels", "POST|PUT|DELETE /repos/*/*/issues/{n}/labels"),
        ("issue-label-remove", "DELETE /repos/*/*/issues/{n}/labels/*"),
        ("issue-assignees", "POST|DELETE /repos/*/*/issues/{n}/assignees"),
        ("pr-create", "POST /repos/*/*/pulls"),
        ("pr-update", "PATCH /repos/*/*/pulls/{n}"),
        ("pr-review", "POST /repos/*/*/pulls/{n}/reviews"),
        ("pr-review-edit", "PUT|DELETE /repos/*/*/pulls/{n}/reviews/{n}"),
        ("pr-review-event", "POST /repos/*/*/pulls/{n}/reviews/{n}/events"),
        ("pr-review-comment", "POST /repos/*/*/pulls/{n}/comments"),
        ("pr-review-reply", "POST /repos/*/*/pulls/{n}/comments/{n}/replies"),
        ("pr-review-comment-edit", "PATCH|DELETE /repos/*/*/pulls/comments/{n}"),
        ("pr-reviewers", "POST|DELETE /repos/*/*/pulls/{n}/requested_reviewers"),
        ("pr-update-branch", "PUT /repos/*/*/pulls/{n}/update-branch"),
        ("reaction-issue", "POST /repos/*/*/issues/{n}/reactions"),
        ("reaction-issue-comment", "POST /repos/*/*/issues/comments/{n}/reactions"),
        ("reaction-pr-comment", "POST /repos/*/*/pulls/comments/{n}/reactions"),
        ("reaction-remove", "DELETE /repos/*/*/issues/{n}/reactions/{n}"),
        ("reaction-remove-comment", "DELETE /repos/*/*/issues/comments/{n}/reactions/{n}"),
        ("reaction-remove-pr-comment", "DELETE /repos/*/*/pulls/comments/{n}/reactions/{n}"),
        ("label-create", "POST /repos/*/*/labels"),
        ("label-update", "PATCH /repos/*/*/labels/*"),
        ("run-rerun", "POST /repos/*/*/actions/runs/{n}/rerun"),
        ("run-rerun-failed", "POST /repos/*/*/actions/runs/{n}/rerun-failed-jobs"),
        ("run-cancel", "POST /repos/*/*/actions/runs/{n}/cancel"),
        ("job-rerun", "POST /repos/*/*/actions/jobs/{n}/rerun"),
    ].map { ($0.0, RoutePattern($0.1)) }

    /// Allowed after Touch ID. `release` rules are refused outright for Claude Code.
    static let stepUp: [(name: String, pattern: RoutePattern, host: String)] = [
        ("pr-merge", RoutePattern("PUT /repos/*/*/pulls/{n}/merge"), "api.github.com"),
        ("workflow-dispatch", RoutePattern("POST /repos/*/*/actions/workflows/*/dispatches"), "api.github.com"),
        ("release-create", RoutePattern("POST /repos/*/*/releases"), "api.github.com"),
        ("release-update", RoutePattern("PATCH /repos/*/*/releases/{n}"), "api.github.com"),
        ("release-upload", RoutePattern("POST /repos/*/*/releases/{n}/assets"), "uploads.github.com"),
    ]

    /// Mutations gh 2.97 sends for the issue and PR commands above (read from its binary).
    static let graphqlAllow: Set<String> = [
        "createIssue", "updateIssue", "closeIssue", "reopenIssue", "addComment", "updateIssueComment",
        "deleteIssueComment", "createPullRequest", "updatePullRequest", "closePullRequest", "reopenPullRequest",
        "markPullRequestReadyForReview", "convertPullRequestToDraft", "addPullRequestReview", "requestReviews",
        "requestReviewsByLogin", "addLabelsToLabelable", "removeLabelsFromLabelable", "replaceActorsForAssignable",
        "updatePullRequestBranch", "disablePullRequestAutoMerge", "__typename",
    ]
    static let graphqlStepUp: Set<String> = ["mergePullRequest", "enablePullRequestAutoMerge"]

    /// `/repositories/{id}/…` and `/organizations/{id}/…` are GitHub's aliases for
    /// `/repos/{owner}/{repo}/…` and `/orgs/{org}/…` (gh's `--paginate` follows them); rules see
    /// both alike.
    static func segments(_ path: String) -> [String] {
        var s = RoutePattern.split(path.lowercased())
        if s.count >= 2, s[0] == "repositories", s[1].allSatisfy(\.isASCIIDigit) {
            s = ["repos", s[1], "_"] + s.dropFirst(2)
        } else if s.count >= 2, s[0] == "organizations", s[1].allSatisfy(\.isASCIIDigit) {
            s = ["orgs", s[1]] + s.dropFirst(2)
        }
        return s
    }

    static func decide(_ r: ProxyRequest, caller: CallerClass, extraAllow: [RoutePattern]) -> PolicyDecision {
        let decision = agentDecision(r, caller: caller, extraAllow: extraAllow)
        guard caller == .human, case .deny(let rule, _) = decision, humanMayConfirm(rule) else { return decision }
        let isGraphQL = segments(r.path) == ["graphql"]
        let target = humanTarget(r, rule: rule)
        if isGraphQL, target == nil { return decision }
        return .stepUp(rule: "human:" + rule, detail: target)
    }

    // MARK: Calls the user starts

    /// What an agent is refused outright, a call the user started may do after Touch ID: delete a
    /// repo, make one public, add an SSH key. A worm running as the user meets a prompt it can't
    /// answer. Refusals about the request's shape stay refusals: the prompt couldn't name what a
    /// smuggled body really does.
    static let humanConfirmable = ["hard-deny:", "write-not-allowed", "repo-create:not-private", "graphql-mutation:"]

    static func humanMayConfirm(_ rule: String) -> Bool { humanConfirmable.contains { rule.hasPrefix($0) } }

    /// What the prompt names when the path alone doesn't say it: the new repo and its visibility,
    /// or the GraphQL mutations in the request.
    static func humanTarget(_ r: ProxyRequest, rule: String) -> String? {
        let object = (try? JSONSerialization.jsonObject(with: Data(r.body))) as? [String: Any]
        if rule == "repo-create:not-private" {
            if segments(r.path) == privateRepoRoute, let object {
                let visibility = object["visibility"] as? String ?? (isTrue(object["private"]) ? "private" : "public")
                return "create the \(visibility.lowercased()) repo \(object["name"] as? String ?? "?")"
            }
            // Only gh's own shape, so the prompt names the one repo a fingerprint creates.
            guard let query = object?["query"] as? String, let summary = try? GraphQLScan.scan(query),
                  summary.operationCount == 1, summary.mutationFieldCount == 1, !summary.mutationUsesFragments,
                  let field = summary.directMutationFields.first, field.name == graphqlCreateRepo, field.arguments.count == 1,
                  case .variable(let variable)? = field.arguments["input"],
                  let input = (object?["variables"] as? [String: Any])?[variable] as? [String: Any],
                  let name = input["name"] as? String, let visibility = input["visibility"] as? String
            else { return nil }
            let owner = input["ownerId"] == nil && input["teamId"] == nil ? "" : " for another owner"
            return "create the \(visibility.lowercased()) repo \(name)\(owner)"
        }
        if rule.hasPrefix("graphql-mutation:"), let query = object?["query"] as? String,
           let summary = try? GraphQLScan.scan(query), summary.operationCount == 1, !summary.mutationUsesFragments {
            return "run GraphQL " + summary.mutationFields.sorted().joined(separator: ", ")
        }
        return nil
    }

    static func agentDecision(_ r: ProxyRequest, caller: CallerClass, extraAllow: [RoutePattern]) -> PolicyDecision {
        let segs = segments(r.path)
        // These are decided on the body; a query string could say something else to GitHub.
        if r.host == "api.github.com", r.method == "POST", r.query != nil,
           segs == ["graphql"] || segs == privateRepoRoute || reviewRuleRoutes.contains(where: { $0.matches(method: r.method, segments: segs) }) {
            return .deny(rule: "query-on-body-route", message: "blocked by Keyling: a query string on \(r.path); Keyling decides on the body")
        }
        if r.host == "api.github.com", r.method == "POST", segs == privateRepoRoute { return privateRepoREST(r.body) }
        if let hit = hardDeny.first(where: { $0.matches(method: r.method, segments: segs) }) {
            return .deny(rule: "hard-deny:/" + hit.segments.joined(separator: "/"),
                         message: "blocked by Keyling: \(r.method) \(r.path) is never allowed")
        }
        if r.host == "api.github.com", segs == ["graphql"] {
            return r.method == "POST" ? graphql(r.body) : .deny(rule: "graphql-get", message: "blocked by Keyling: GraphQL over GET")
        }
        if ["GET", "HEAD"].contains(r.method) {
            return r.host == "api.github.com" ? .allow(rule: "read") : .deny(rule: "upload-read", message: "blocked by Keyling")
        }
        let writeDenied = PolicyDecision.deny(rule: "write-not-allowed",
                                              message: "blocked by Keyling: write \(r.method) \(r.path) not allowed")
        if let rule = stepUp.first(where: { $0.host == r.host && $0.pattern.matches(method: r.method, segments: segs) }) {
            if caller != .human, rule.name.hasPrefix("release") {
                return .deny(rule: "\(rule.name):\(caller.rawValue)", message: "blocked by Keyling: releases are not for agents")
            }
            return .stepUp(rule: rule.name, detail: rule.name == "workflow-dispatch" ? dispatchDetail(r.body) : nil)
        }
        guard r.host == "api.github.com" else { return writeDenied }
        if let rule = writeAllow.first(where: { $0.pattern.matches(method: r.method, segments: segs) }) {
            if reviewRules.contains(rule.name) { return review(r, rule: rule.name) }
            return .allow(rule: rule.name)
        }
        if extraAllow.contains(where: { $0.matches(method: r.method, segments: segs) }) {
            return .allow(rule: "extra-allow")
        }
        return writeDenied
    }

    /// The hard deny that would win over an extra rule, tried with sample paths (each `*` as a
    /// name and as a number, so the `/repositories/{id}` alias is tried too).
    static func hardDenyCovering(_ rule: RoutePattern) -> String? {
        for fill in ["x", "1"] {
            let segs = segments("/" + rule.segments.map { $0 == "*" ? fill : $0 }.joined(separator: "/"))
            for method in rule.methods {
                if let hit = hardDeny.first(where: { $0.matches(method: method, segments: segs) }) {
                    return "/" + hit.segments.joined(separator: "/")
                }
            }
        }
        return nil
    }

    // MARK: Branch delete after a merge

    /// `gh pr merge --delete-branch` deletes the head branch right after the merge. Deleting refs is
    /// hard-denied, so this one delete is allowed only as the follow-up of a merge the user confirmed
    /// with Touch ID in the same gh process: no extra prompt, and nothing for a process that hasn't
    /// just merged.
    static let branchDelete = RoutePattern("DELETE /repos/*/*/git/refs/heads/*")

    static func isBranchDeleteAfterMerge(_ r: ProxyRequest) -> Bool {
        r.host == "api.github.com" && branchDelete.matches(method: r.method, segments: segments(r.path))
    }

    // MARK: Approvals

    /// An approval can satisfy branch protection for someone else's PR, so it needs Touch ID like
    /// a merge. Comments and change requests stay plain writes.
    static let reviewRules: Set = ["pr-review", "pr-review-event"]
    static let reviewRuleRoutes = writeAllow.filter { reviewRules.contains($0.name) }.map(\.pattern)
    static let harmlessReviewEvents: Set = ["COMMENT", "REQUEST_CHANGES"]

    static func review(_ r: ProxyRequest, rule: String) -> PolicyDecision {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(r.body))) as? [String: Any] else {
            return r.body.isEmpty ? .allow(rule: rule)
                : .deny(rule: "\(rule):unreadable", message: "blocked by Keyling: a review body it cannot read")
        }
        switch object["event"] {
        case nil, is NSNull: return .allow(rule: rule)
        case let event as String where harmlessReviewEvents.contains(event.uppercased()): return .allow(rule: rule)
        case is String: return .stepUp(rule: "pr-approve")
        default: return .deny(rule: "\(rule):unreadable", message: "blocked by Keyling: a review event it cannot read")
        }
    }

    /// Review bodies are re-encoded like GraphQL bodies, so GitHub reads the `event` that was checked
    /// (a duplicate key can't say COMMENT to the check and APPROVE to GitHub).
    static func canonicalReview(_ body: [UInt8]) throws -> [UInt8] {
        guard !body.isEmpty else { return body }
        guard let reencoded = try ProxyBody.reencodedObject(body) else { throw GraphQLError("review body must be one object") }
        return reencoded
    }

    static func canonicalBody(_ r: ProxyRequest) throws -> [UInt8] {
        guard r.host == "api.github.com", r.method == "POST" else { return r.body }
        if r.path.lowercased() == "/graphql" { return try canonicalGraphQL(r.body) }
        let segs = segments(r.path)
        if reviewRuleRoutes.contains(where: { $0.matches(method: r.method, segments: segs) }) || segs == privateRepoRoute {
            return try canonicalReview(r.body)
        }
        return r.body
    }

    // MARK: New private repos

    /// The user may create a private repo on their own account (`gh repo create NAME --private`). A public
    /// or internal repo, one in an org or for a team, and any later visibility change stay refused:
    /// a worm publishes stolen data through new public repos. Only the fields gh sends are accepted,
    /// and the body is re-encoded first, so GitHub reads the `private` that was checked.
    static let privateRepoRoute = ["user", "repos"]
    static let privateRepoRESTKeys: Set = ["name", "description", "homepage", "private", "visibility", "has_issues",
                                           "has_wiki", "gitignore_template", "license_template", "auto_init"]
    static let graphqlCreateRepo = "createRepository"
    static let privateRepoGraphQLKeys: Set = ["name", "description", "homepageUrl", "visibility", "hasIssuesEnabled",
                                              "hasWikiEnabled", "clientMutationId"]
    static let notPrivate = PolicyDecision.deny(
        rule: "repo-create:not-private",
        message: "blocked by Keyling: only private repos on your own account (gh repo create NAME --private)")

    /// "ref main, inputs env=prod, dry=false": what a workflow dispatch runs with, for its prompt.
    static func dispatchDetail(_ body: [UInt8]) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(body))) as? [String: Any],
              let ref = object["ref"] as? String else { return nil }
        let inputs = (object["inputs"] as? [String: Any] ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        return "ref \(ref)" + (inputs.isEmpty ? "" : ", inputs " + inputs.joined(separator: ", "))
    }

    static func isTrue(_ value: Any?) -> Bool { isBoolean(value) && (value as? NSNumber)?.boolValue == true }

    /// JSON true or false, not a number that Foundation would also read as one.
    static func isBoolean(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    static func privateRepoREST(_ body: [UInt8]) -> PolicyDecision {
        guard let input = (try? JSONSerialization.jsonObject(with: Data(body))) as? [String: Any],
              Set(input.keys).isSubset(of: privateRepoRESTKeys), input["name"] is String, isTrue(input["private"])
        else { return notPrivate }
        switch input["visibility"] {
        case nil: return .allow(rule: "repo-create-private")
        case let v as String where v.lowercased() == "private": return .allow(rule: "repo-create-private")
        default: return notPrivate
        }
    }

    /// gh sends `createRepository(input: $input)` alone; the input must say PRIVATE and name no owner
    /// or team (an `ownerId` could be an org's).
    static func privateRepoGraphQL(_ summary: GraphQLScan.Summary, variables: [String: Any]) -> PolicyDecision {
        guard summary.operationCount == 1, summary.mutationFieldCount == 1, !summary.mutationUsesFragments,
              let field = summary.directMutationFields.first, field.name == graphqlCreateRepo, field.arguments.count == 1,
              case .variable(let variable)? = field.arguments["input"],
              let input = variables[variable] as? [String: Any],
              Set(input.keys).isSubset(of: privateRepoGraphQLKeys), input["name"] is String,
              input["visibility"] as? String == "PRIVATE"
        else { return notPrivate }
        return .allow(rule: "graphql:repo-create-private")
    }

    // MARK: GraphQL

    /// The forwarded GraphQL body: one JSON object with a string `query`, re-encoded so GitHub
    /// receives exactly what was checked (no duplicate keys, no parser differences).
    static func canonicalGraphQL(_ body: [UInt8]) throws -> [UInt8] {
        guard let object = try JSONSerialization.jsonObject(with: Data(body)) as? [String: Any],
              object["query"] is String,
              Set(object.keys).isSubset(of: ["query", "variables", "operationName"])
        else { throw GraphQLError("body must be one object with a string query") }
        if let name = object["operationName"], !(name is String || name is NSNull) { throw GraphQLError("bad operationName") }
        if let vars = object["variables"], !(vars is [String: Any] || vars is NSNull) { throw GraphQLError("bad variables") }
        return Array(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
    }

    static func graphql(_ body: [UInt8]) -> PolicyDecision {
        guard let canonical = try? canonicalGraphQL(body),
              let object = try? JSONSerialization.jsonObject(with: Data(canonical)) as? [String: Any],
              let query = object["query"] as? String,
              let summary = try? GraphQLScan.scan(query)
        else { return .deny(rule: "graphql-unreadable", message: "blocked by Keyling: GraphQL request it cannot read") }
        if summary.hasSubscription { return .deny(rule: "graphql-subscription", message: "blocked by Keyling: subscriptions") }
        let refused = summary.mutationFields.subtracting(graphqlAllow).subtracting(graphqlStepUp).subtracting([graphqlCreateRepo])
        if let first = refused.sorted().first {
            return .deny(rule: "graphql-mutation:\(first)", message: "blocked by Keyling: mutation \(first) not allowed")
        }
        let variables = object["variables"] as? [String: Any] ?? [:]
        if summary.mutationFields.contains(graphqlCreateRepo) { return privateRepoGraphQL(summary, variables: variables) }
        if let sensitive = summary.mutationFields.intersection(graphqlStepUp.union([graphqlReview])).sorted().first {
            return sensitiveMutation(sensitive, summary: summary, variables: variables)
        }
        return .allow(rule: summary.mutationFields.isEmpty ? "graphql-read" : "graphql-mutation")
    }

    static let graphqlReview = "addPullRequestReview"

    /// Merges, auto-merge and reviews must come alone, the way gh sends them: one operation, one
    /// top-level field written directly, `input: $variable`. Then the prompt can name the one PR
    /// a fingerprint approves, and one fingerprint can't approve a batch.
    static func sensitiveMutation(_ name: String, summary: GraphQLScan.Summary, variables: [String: Any]) -> PolicyDecision {
        let shape = PolicyDecision.deny(rule: "graphql-\(name):shape",
                                        message: "blocked by Keyling: \(name) must be the only mutation in its request, with input: $variable")
        guard summary.operationCount == 1, summary.mutationFieldCount == 1, !summary.mutationUsesFragments,
              let field = summary.directMutationFields.first, field.name == name, field.arguments.count == 1,
              case .variable(let variable)? = field.arguments["input"],
              let input = variables[variable] as? [String: Any],
              let pullRequest = input["pullRequestId"] as? String
        else { return shape }
        let target = PromptText.clean(pullRequest, cap: 40)
        guard name == graphqlReview else { return .stepUp(rule: "graphql:\(name)", detail: target) }
        switch input["event"] {
        case nil, is NSNull: return .allow(rule: "graphql-mutation")
        case let event as String where harmlessReviewEvents.contains(event): return .allow(rule: "graphql-mutation")
        case is String: return .stepUp(rule: "graphql:approve", detail: target)
        default: return shape
        }
    }
}

extension GitHubPolicy {
    // MARK: Which repo a write goes to

    /// The input field that names the object each allowed mutation changes. gh sends every one as
    /// `field(input: $variable)`; any other shape, or a mutation not listed, can't be placed.
    static let mutationTarget: [String: String] = [
        "createIssue": "repositoryId", "updateIssue": "id", "closeIssue": "issueId", "reopenIssue": "issueId",
        "addComment": "subjectId", "updateIssueComment": "id", "deleteIssueComment": "id",
        "createPullRequest": "repositoryId", "updatePullRequest": "pullRequestId", "closePullRequest": "pullRequestId",
        "reopenPullRequest": "pullRequestId", "markPullRequestReadyForReview": "pullRequestId",
        "convertPullRequestToDraft": "pullRequestId", "addPullRequestReview": "pullRequestId", "requestReviews": "pullRequestId",
        "requestReviewsByLogin": "pullRequestId", "addLabelsToLabelable": "labelableId", "removeLabelsFromLabelable": "labelableId",
        "replaceActorsForAssignable": "assignableId", "updatePullRequestBranch": "pullRequestId",
        "disablePullRequestAutoMerge": "pullRequestId", "mergePullRequest": "pullRequestId", "enablePullRequestAutoMerge": "pullRequestId",
    ]

    static func writeTarget(_ r: ProxyRequest) -> WriteTarget {
        if ["GET", "HEAD"].contains(r.method) { return .none }
        let segs = segments(r.path)
        if segs == ["graphql"] { return graphqlTarget(r.body) }
        // `/repositories/{id}` becomes repo "_" (see segments): no name to show or remember.
        if segs.count >= 3, segs[0] == "repos", segs[2] != "_" { return .repos(["\(segs[1])/\(segs[2])"]) }
        if r.method == "POST", segs == privateRepoRoute,
           let input = (try? JSONSerialization.jsonObject(with: Data(r.body))) as? [String: Any], let name = input["name"] as? String {
            return newRepo(name, visibility: input["visibility"] as? String ?? (isTrue(input["private"]) ? "private" : "public"))
        }
        return unplaced(PromptText.quoted("\(r.method) \(r.path)"))
    }

    private static func unplaced(_ what: String) -> WriteTarget { .unknown("write with \(what) to a repo Keyling can't name") }

    private static func newRepo(_ name: String, visibility: String) -> WriteTarget {
        .unknown("create repository \(PromptText.clean(name, cap: 60)) (\(PromptText.clean(visibility.lowercased(), cap: 20)))")
    }

    static func graphqlTarget(_ body: [UInt8]) -> WriteTarget {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(body))) as? [String: Any],
              let query = object["query"] as? String, let summary = try? GraphQLScan.scan(query)
        else { return unplaced("GraphQL it cannot read") }
        if summary.mutationFields.isEmpty { return .none }
        let unknown = unplaced("GraphQL " + summary.mutationFields.sorted().joined(separator: ", "))
        guard summary.operationCount == 1, !summary.mutationUsesFragments,
              summary.directMutationFields.count == summary.mutationFieldCount else { return unknown }
        let variables = object["variables"] as? [String: Any] ?? [:]
        if summary.directMutationFields.count == 1, let field = summary.directMutationFields.first, field.name == graphqlCreateRepo,
           field.arguments.count == 1, case .variable(let variable)? = field.arguments["input"],
           let input = variables[variable] as? [String: Any], let name = input["name"] as? String, let visibility = input["visibility"] as? String {
            return newRepo(name, visibility: visibility)
        }
        var nodes: Set<String> = []
        for field in summary.directMutationFields {
            guard let key = mutationTarget[field.name], field.arguments.count == 1, case .variable(let variable)? = field.arguments["input"],
                  let node = (variables[variable] as? [String: Any])?[key] as? String, !node.isEmpty
            else { return unknown }
            nodes.insert(node)
        }
        return .nodes(nodes)
    }
}

extension ProxyProfile {
    static let github = ProxyProfile(
        name: "github",
        transport: .unix("gh.sock"),
        injectHosts: ["api.github.com", "uploads.github.com"],
        // Release assets and archives, plus where Actions logs and artifacts redirect to
        // (`gh run view --log`, `gh run download`). Downloads only, never with the token.
        passHosts: ["objects.githubusercontent.com", "release-assets.githubusercontent.com", "codeload.github.com",
                    "pipelines.actions.githubusercontent.com", "results-receiver.actions.githubusercontent.com",
                    // `gh attestation verify` (a CLI checking its own update): attestation bundles, and the
                    // signed Sigstore trust roots (TUF) of GitHub's and the public instance.
                    "tmaproduction.blob.core.windows.net", "tuf-repo.github.com", "tuf-repo-cdn.sigstore.dev"],
        passHostPatterns: [#"productionresultssa[0-9]{1,2}\.blob\.core\.windows\.net"#,
                           #"pipelinesghubeus[0-9]{1,2}\.actions\.githubusercontent\.com"#],
        capabilityFormat: "token %s",
        injection: .header("token %s"),
        decide: { GitHubPolicy.decide($0, caller: $1.caller, extraAllow: $1.extraAllow) },
        bodyCap: { host, path in
            if host == "uploads.github.com" { return GitHubPolicy.uploadBodyCap }
            return host == "api.github.com" && path.lowercased() == "/graphql" ? GitHubPolicy.graphqlBodyCap : GitHubPolicy.restBodyCap
        },
        canonicalBody: GitHubPolicy.canonicalBody,
        grantsFollowUp: ["pr-merge", "graphql:mergePullRequest"],
        isFollowUp: GitHubPolicy.isBranchDeleteAfterMerge,
        shadowsExtra: GitHubPolicy.hardDenyCovering,
        writeTarget: GitHubPolicy.writeTarget,
        defaultTier: .a,
        defaultEnvVar: "GH_TOKEN",
        subject: "GitHub")
}
