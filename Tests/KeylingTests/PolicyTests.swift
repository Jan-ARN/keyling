import XCTest
@testable import Keyling

final class PolicyTests: XCTestCase {
    private let gh = ProxyProfile.github

    private func check(_ method: String, _ path: String, host: String = "api.github.com", body: String = "",
                       caller: CallerClass = .claudeCode, extra: [RoutePattern] = []) -> PolicyDecision {
        let r = ProxyRequest(method: method, host: host, path: path, body: Array(body.utf8))
        return gh.check(r, caller: caller, extraAllow: extra)
    }

    private func graphql(_ query: String, caller: CallerClass = .claudeCode) -> PolicyDecision {
        let body = try! JSONSerialization.data(withJSONObject: ["query": query])
        return check("POST", "/graphql", body: String(decoding: body, as: UTF8.self), caller: caller)
    }

    private func isDenied(_ d: PolicyDecision) -> Bool {
        if case .deny = d { return true }
        return false
    }

    func testReadsPass() {
        XCTAssertEqual(check("GET", "/user"), .allow(rule: "read"))
        XCTAssertEqual(check("GET", "/repos/acme/web-app/pulls"), .allow(rule: "read"))
        XCTAssertEqual(check("HEAD", "/repos/a/b"), .allow(rule: "read"))
    }

    func testUnknownHostAndPassHosts() {
        XCTAssertEqual(check("GET", "/user", host: "evil.example.com"), .unknownHost)
        XCTAssertEqual(check("GET", "/x", host: "codeload.github.com"), .allow(rule: "pass-host"))
        XCTAssertTrue(isDenied(check("POST", "/x", host: "objects.githubusercontent.com")))
    }

    func testActionsLogAndArtifactHostsAreDownloadOnly() {
        for host in ["productionresultssa0.blob.core.windows.net", "productionresultssa17.blob.core.windows.net",
                     "pipelines.actions.githubusercontent.com", "results-receiver.actions.githubusercontent.com",
                     "pipelinesghubeus22.actions.githubusercontent.com", "ProductionResultsSA3.blob.core.windows.net",
                     "tmaproduction.blob.core.windows.net", "tuf-repo.github.com", "tuf-repo-cdn.sigstore.dev"] {
            XCTAssertEqual(check("GET", "/actions-results/x/logs.txt", host: host), .allow(rule: "pass-host"), host)
            XCTAssertTrue(isDenied(check("PUT", "/actions-results/x", host: host)), host)
        }
        for host in ["evilproductionresultssa0.blob.core.windows.net", "productionresultssa0.blob.core.windows.net.evil.com",
                     "productionresultssa.blob.core.windows.net", "attacker.blob.core.windows.net",
                     "productionresultssa0xblob.core.windows.net", "x.actions.githubusercontent.com"] {
            XCTAssertEqual(check("GET", "/x", host: host), .unknownHost, host)
        }
    }

    func testOrganizationsAliasHitsTheOrgRules() {
        for path in ["/organizations/123/hooks", "/organizations/123/hooks/9/config", "/organizations/123/actions/runners",
                     "/Organizations/123/actions/runner-groups", "/organizations/123/actions/runners/registration-token"] {
            XCTAssertTrue(isDenied(check("GET", path)), path)
        }
        XCTAssertTrue(isDenied(check("POST", "/organizations/123/repos")))
        XCTAssertEqual(check("GET", "/organizations/123/repos"), .allow(rule: "read"))
    }

    func testBranchDeleteIsOnlyAFollowUpOfAMerge() {
        let delete = ProxyRequest(method: "DELETE", host: "api.github.com", path: "/repos/a/b/git/refs/heads/feature%2Fx", body: [])
        XCTAssertTrue(gh.isFollowUp(delete))
        XCTAssertTrue(isDenied(gh.check(delete, caller: .claudeCode)), "without a merge it stays hard-denied")
        XCTAssertTrue(gh.grantsFollowUp.contains("pr-merge") && gh.grantsFollowUp.contains("graphql:mergePullRequest"))
        for (method, path) in [("DELETE", "/repos/a/b/git/refs/tags/v1"), ("PATCH", "/repos/a/b/git/refs/heads/main"),
                               ("DELETE", "/repos/a/b/git/refs/heads/a/b"), ("DELETE", "/repos/a/b/branches/x")] {
            XCTAssertFalse(gh.isFollowUp(ProxyRequest(method: method, host: "api.github.com", path: path, body: [])), path)
        }
    }

    func testHardDenyIncludingMixedCaseAndAlias() {
        let cases: [(String, String)] = [
            ("GET", "/authorizations"), ("POST", "/authorizations"), ("GET", "/Applications/x/token"),
            ("GET", "/repos/a/b/hooks"), ("GET", "/REPOS/A/B/HOOKS/1/config"), ("GET", "/repos/a/b/keys"),
            ("POST", "/repos/a/b/actions/runners/registration-token"), ("POST", "/orgs/x/actions/runners/registration-token"),
            ("POST", "/repositories/123/contents/x"), ("GET", "/repositories/9/hooks"), ("POST", "/user/keys"),
        ]
        for (m, p) in cases {
            XCTAssertTrue(isDenied(check(m, p)), "\(m) \(p)")
            if case .deny(let rule, _) = check(m, p) { XCTAssertTrue(rule.hasPrefix("hard-deny"), "\(m) \(p) \(rule)") }
        }
    }

    func testWormWritesAreRefused() {
        let cases: [(String, String)] = [
            ("POST", "/orgs/x/repos"), ("POST", "/user/repos/x"), ("PATCH", "/repos/a/b"), ("DELETE", "/repos/a/b"),
            ("POST", "/repos/a/b/actions/runners/registration-token"), ("PUT", "/repos/a/b/contents/.github/workflows/x.yml"),
            ("PATCH", "/repos/a/b/git/refs/heads/main"), ("POST", "/repos/a/b/git/refs"), ("POST", "/gists"),
            ("POST", "/repos/a/b/forks"), ("PUT", "/repos/a/b/collaborators/evil"), ("POST", "/repos/a/b/dispatches"),
            ("PUT", "/repos/a/b/actions/secrets/X"), ("POST", "/repos/a/b/hooks"), ("POST", "/user/codespaces"),
        ]
        for (m, p) in cases {
            XCTAssertTrue(isDenied(check(m, p)), "\(m) \(p)")
        }
    }

    func testExtraAllowCannotOpenHardDeny() throws {
        let extra = [try RoutePattern.parseExtra("PUT /repos/*/*/contents/*")]
        XCTAssertTrue(isDenied(check("PUT", "/repos/a/b/contents/x", extra: extra)))
        let notes = [try RoutePattern.parseExtra("POST /repos/*/*/notes")]
        XCTAssertEqual(check("POST", "/repos/a/b/notes", extra: notes), .allow(rule: "extra-allow"))
        XCTAssertThrowsError(try RoutePattern.parseExtra("GET /x"))
        XCTAssertThrowsError(try RoutePattern.parseExtra("POST /repos/**"))
        XCTAssertThrowsError(try RoutePattern.parseExtra("POST repos/x"))
    }

    func testNumericSegmentIsASCIIDigitsOnly() {
        let rule = RoutePattern("PATCH /repos/*/*/issues/{n}")
        XCTAssertTrue(rule.matches(method: "PATCH", segments: ["repos", "a", "b", "issues", "12"]))
        for segment in ["1\u{303}", "\u{0661}", "\u{FF11}", "1a", ""] {
            XCTAssertFalse(rule.matches(method: "PATCH", segments: ["repos", "a", "b", "issues", segment]), segment)
        }
    }

    func testAllowedWritesAreMatchedCaseInsensitively() {
        XCTAssertEqual(check("POST", "/repos/acme/Web-App/issues"), .allow(rule: "issue-create"))
        XCTAssertEqual(check("PATCH", "/repos/a/b/issues/12"), .allow(rule: "issue-update"))
        XCTAssertEqual(check("POST", "/repos/a/b/pulls/3/comments/4/replies"), .allow(rule: "pr-review-reply"))
        XCTAssertEqual(check("POST", "/repos/a/b/actions/runs/99/rerun-failed-jobs"), .allow(rule: "run-rerun-failed"))
        XCTAssertTrue(isDenied(check("PATCH", "/repos/a/b/issues/abc")))
        XCTAssertTrue(isDenied(check("POST", "/repos/a/b/notes")))
    }

    func testStepUpAndClaudeReleases() {
        XCTAssertEqual(check("PUT", "/repos/a/b/pulls/1/merge"), .stepUp(rule: "pr-merge"))
        XCTAssertEqual(check("PUT", "/repos/a/b/pulls/1/merge", caller: .claudeCode), .stepUp(rule: "pr-merge"))
        XCTAssertEqual(check("POST", "/repos/a/b/actions/workflows/ci.yml/dispatches"), .stepUp(rule: "workflow-dispatch"))
        XCTAssertEqual(check("POST", "/repos/a/b/releases", caller: .human), .stepUp(rule: "release-create"))
        XCTAssertEqual(check("POST", "/repos/a/b/releases/5/assets", host: "uploads.github.com", caller: .human),
                       .stepUp(rule: "release-upload"))
        XCTAssertTrue(isDenied(check("POST", "/repos/a/b/releases", caller: .claudeCode)))
        XCTAssertTrue(isDenied(check("POST", "/repos/a/b/releases/5/assets", host: "uploads.github.com", caller: .claudeCode)))
        XCTAssertTrue(isDenied(check("POST", "/repos/a/b/issues", host: "uploads.github.com")))
    }

    func testUnknownCallerGetsTheAgentRules() {
        XCTAssertEqual(check("POST", "/repos/a/b/releases", caller: .unknown),
                       .deny(rule: "release-create:unknown", message: "blocked by Keyling: releases are not for agents"))
        XCTAssertTrue(isDenied(check("DELETE", "/repos/a/b", caller: .unknown)), "no Touch ID step-up for a hard deny")
        XCTAssertTrue(isDenied(graphql("mutation { deleteIssue(input: {}) { clientMutationId } }", caller: .unknown)))
    }

    func testGraphQLReadsAndAllowedMutations() {
        XCTAssertEqual(graphql("{ viewer { login } }"), .allow(rule: "graphql-read"))
        XCTAssertEqual(graphql("query Q($n: Int = 3) { repository(owner: \"a\", name: \"b\") { issues(first: $n) { nodes { id } } } }"),
                       .allow(rule: "graphql-read"))
        XCTAssertEqual(graphql("mutation IssueCreate($input: CreateIssueInput!) { createIssue(input: $input) { issue { url } } }"),
                       .allow(rule: "graphql-mutation"))
        XCTAssertEqual(graphql(merge, variables: ["input": ["pullRequestId": "PR_1", "mergeMethod": "SQUASH"]]),
                       .stepUp(rule: "graphql:mergePullRequest", detail: "PR_1"))
    }

    private let merge = "mutation PullRequestMerge($input:MergePullRequestInput!){mergePullRequest(input: $input){clientMutationId}}"
    private let review = "mutation PullRequestReviewAdd($input:AddPullRequestReviewInput!){addPullRequestReview(input:$input){clientMutationId}}"

    private func graphql(_ query: String, variables: [String: Any]) -> PolicyDecision {
        let body = try! JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        return check("POST", "/graphql", body: String(decoding: body, as: UTF8.self))
    }

    func testOneFingerprintApprovesExactlyOneNamedMerge() {
        let one = ["input": ["pullRequestId": "PR_1"]]
        XCTAssertEqual(graphql("mutation M($input: EnablePullRequestAutoMergeInput!) { enablePullRequestAutoMerge(input: $input) { clientMutationId } }",
                               variables: one),
                       .stepUp(rule: "graphql:enablePullRequestAutoMerge", detail: "PR_1"))
        let refused: [(String, [String: Any])] = [
            ("mutation($a: MergePullRequestInput!, $b: MergePullRequestInput!) { a: mergePullRequest(input: $a) { clientMutationId } b: mergePullRequest(input: $b) { clientMutationId } }",
             ["a": ["pullRequestId": "X"], "b": ["pullRequestId": "Y"]]),
            ("mutation($input: MergePullRequestInput!) { mergePullRequest(input: $input) { clientMutationId } createIssue(input: {}) { clientMutationId } }", one),
            ("mutation($input: MergePullRequestInput!) { mergePullRequest(input: $input) { clientMutationId } enablePullRequestAutoMerge(input: $input) { clientMutationId } }", one),
            ("mutation { mergePullRequest(input: {pullRequestId: \"X\"}) { clientMutationId } }", [:]),
            ("mutation($input: MergePullRequestInput = {pullRequestId: \"X\"}) { mergePullRequest(input: $input) { clientMutationId } }", [:]),
            ("mutation($input: MergePullRequestInput!) { ...F } fragment F on Mutation { mergePullRequest(input: $input) { clientMutationId } }", one),
            ("mutation($input: MergePullRequestInput!) { ... on Mutation { mergePullRequest(input: $input) { clientMutationId } } }", one),
            ("query { viewer { login } } mutation($input: MergePullRequestInput!) { mergePullRequest(input: $input) { clientMutationId } }", one),
            ("mutation($input: MergePullRequestInput!) { mergePullRequest(input: $input, input: $input) { clientMutationId } }", one),
            (merge, ["input": ["pullRequestId": 5]]),
            (merge, ["input": "x"]),
        ]
        for (query, variables) in refused {
            XCTAssertTrue(isDenied(graphql(query, variables: variables)), query)
        }
    }

    func testApprovalsNeedTouchIDCommentsDoNot() {
        XCTAssertEqual(graphql(review, variables: ["input": ["pullRequestId": "PR_1", "event": "APPROVE"]]),
                       .stepUp(rule: "graphql:approve", detail: "PR_1"))
        XCTAssertEqual(graphql(review, variables: ["input": ["pullRequestId": "PR_1", "event": "COMMENT", "body": "x"]]),
                       .allow(rule: "graphql-mutation"))
        XCTAssertEqual(graphql(review, variables: ["input": ["pullRequestId": "PR_1", "event": "REQUEST_CHANGES"]]),
                       .allow(rule: "graphql-mutation"))
        XCTAssertEqual(graphql(review, variables: ["input": ["pullRequestId": "PR_1"]]), .allow(rule: "graphql-mutation"))
        XCTAssertTrue(isDenied(graphql("mutation { addPullRequestReview(input: {pullRequestId: \"X\", event: APPROVE}) { clientMutationId } }")))
        XCTAssertTrue(isDenied(graphql(review, variables: ["input": ["pullRequestId": "PR_1", "event": 1]])))

        XCTAssertEqual(check("POST", "/repos/a/b/pulls/3/reviews", body: #"{"event":"APPROVE","body":"lgtm"}"#),
                       .stepUp(rule: "pr-approve"))
        XCTAssertEqual(check("POST", "/repos/a/b/pulls/3/reviews", body: #"{"event":"approve"}"#),
                       .stepUp(rule: "pr-approve"))
        XCTAssertEqual(check("POST", "/repos/a/b/pulls/3/reviews/7/events", body: #"{"event":"APPROVE"}"#),
                       .stepUp(rule: "pr-approve"))
        XCTAssertEqual(check("POST", "/repos/a/b/pulls/3/reviews", body: #"{"event":"COMMENT","body":"x"}"#), .allow(rule: "pr-review"))
        XCTAssertEqual(check("POST", "/repos/a/b/pulls/3/reviews", body: #"{"body":"pending"}"#), .allow(rule: "pr-review"))
        XCTAssertTrue(isDenied(check("POST", "/repos/a/b/pulls/3/reviews", body: "not json")))
        XCTAssertTrue(isDenied(check("POST", "/repos/a/b/pulls/3/reviews", body: #"{"event":["APPROVE"]}"#)))
    }

    func testReviewBodiesAreForwardedAsChecked() throws {
        let r = ProxyRequest(method: "POST", host: "api.github.com", path: "/repos/a/b/pulls/3/reviews",
                             body: Array(#"{"event":"COMMENT","event":"APPROVE","body":"a/b"}"#.utf8))
        let canonical = try GitHubPolicy.canonicalBody(r)
        let object = try JSONSerialization.jsonObject(with: Data(canonical)) as! [String: Any]
        XCTAssertEqual(object.count, 2)
        XCTAssertEqual(gh.check(ProxyRequest(method: r.method, host: r.host, path: r.path, body: canonical), caller: .human),
                       GitHubPolicy.review(ProxyRequest(method: r.method, host: r.host, path: r.path, body: canonical), rule: "pr-review"))
        XCTAssertTrue(String(decoding: canonical, as: UTF8.self).contains("\"event\":\"\(object["event"] as! String)\""))
        XCTAssertThrowsError(try GitHubPolicy.canonicalBody(ProxyRequest(method: "POST", host: "api.github.com",
                                                                          path: "/repos/a/b/pulls/3/reviews", body: Array("[1]".utf8))))
        let issue = ProxyRequest(method: "POST", host: "api.github.com", path: "/repos/a/b/issues", body: Array("raw".utf8))
        XCTAssertEqual(try GitHubPolicy.canonicalBody(issue), Array("raw".utf8))
    }

    func testGraphQLLexerReadsTrickyButHarmlessDocuments() throws {
        let q = "mutation M { a: createIssue(input: {title: \"# \\\" } \", body: \"\"\"x \\\"\"\" }\"\"\", n: -1.5e3, l: [1, $v]}) @skip(if: false) { issue { id } } # mutation { updateRef }\n ...F } fragment F on Mutation { addComment(input: {}) { clientMutationId } }"
        XCTAssertEqual(try GraphQLScan.scan(q).mutationFields, ["createIssue", "addComment"])
        XCTAssertEqual(graphql(q), .allow(rule: "graphql-mutation"))
    }

    func testGraphQLRefusesDangerousMutationsEveryWay() {
        for name in ["createCommitOnBranch", "updateRef", "updateRefs", "updateBranchProtectionRule", "transferRepository",
                     "updateRepository", "createLinkedBranch", "deleteIssue", "transferIssue", "archiveRepository", "createRepository"] {
            // createRepository is allowed only in gh's exact private shape (testPrivateReposOnly).
            let tricks = [
                "mutation { \(name)(input: {}) { clientMutationId } }",
                "mutation { createIssue: \(name)(input: {}) { clientMutationId } }",
                "mutation { ...F } fragment F on Mutation { \(name)(input: {}) { clientMutationId } }",
                "mutation { ... on Mutation { \(name)(input: {}) { clientMutationId } } }",
                "mutation { ... { x: \(name)(input: {}) { clientMutationId } } }",
                "query A { viewer { login } } mutation B { \(name)(input: {}) { clientMutationId } }",
                "mutation { createIssue(input: {title: \"# \\\" } \"}) { issue { id } } # }\n \(name)(input: {}) { clientMutationId } }",
                "mutation { createIssue(input: {body: \"\"\"} \\\"\"\" }\"\"\"}) { issue { id } } \(name)(input: {}) { clientMutationId } }",
                "mutation { ...A } fragment A on Mutation { ...B } fragment B on Mutation { ...A \(name)(input: {}) { clientMutationId } }",
            ]
            for q in tricks {
                XCTAssertTrue(isDenied(graphql(q)), q)
            }
        }
    }

    func testGraphQLRefusesUnreadableBodies() {
        let bodies = ["[{\"query\":\"{ viewer { login } }\"}]", "{\"query\": 1}", "not json", "{\"query\":\"{ viewer \"}",
                      "{\"query\":\"subscription { x }\"}", "{\"query\":\"{ a }\",\"extensions\":{}}",
                      "{\"query\":\"type Mutation { a: Int }\"}", "{\"query\":\"{ a }\",\"variables\":[]}", "{\"query\":\"\"}"]
        for b in bodies {
            XCTAssertTrue(isDenied(check("POST", "/graphql", body: b)), b)
        }
        XCTAssertTrue(isDenied(check("GET", "/graphql")))
    }

    func testCanonicalGraphQLDropsDuplicateKeys() throws {
        let body = Array("{\"query\":\"mutation { createCommitOnBranch(input: {}) { clientMutationId } }\",\"query\":\"{ viewer { login } }\"}".utf8)
        let canonical = try GitHubPolicy.canonicalGraphQL(body)
        let object = try JSONSerialization.jsonObject(with: Data(canonical)) as! [String: Any]
        XCTAssertEqual(object.count, 1)
        let r = ProxyRequest(method: "POST", host: "api.github.com", path: "/graphql", body: canonical)
        XCTAssertEqual(gh.check(r, caller: .claudeCode), GitHubPolicy.graphql(canonical))
    }

    func testTheUserMayConfirmWhatAgentsAreRefused() {
        let human = { (method: String, path: String, body: String) in self.check(method, path, body: body, caller: .human) }
        XCTAssertEqual(human("DELETE", "/repos/a/b", ""), .stepUp(rule: "human:hard-deny:/repos/*/*"))
        XCTAssertEqual(PromptText.githubAction(rule: "human:hard-deny:/repos/*/*", method: "DELETE", path: "/repos/a/b"),
                       "delete the repository a/b")
        XCTAssertEqual(PromptText.githubAction(rule: "human:hard-deny:/repos/*/*", method: "PATCH", path: "/repos/a/b"),
                       "change the settings of a/b, visibility included")
        XCTAssertEqual(human("POST", "/user/keys", #"{"key":"ssh-ed25519 x"}"#), .stepUp(rule: "human:hard-deny:/user/keys"))
        XCTAssertEqual(human("DELETE", "/repos/a/b/labels/x", ""), .stepUp(rule: "human:write-not-allowed"))
        XCTAssertEqual(human("POST", "/user/repos", #"{"name":"x","private":false}"#),
                       .stepUp(rule: "human:repo-create:not-private", detail: "create the public repo x"))

        let create = "mutation RepositoryCreate($input: CreateRepositoryInput!) { createRepository(input: $input) { repository { id } } }"
        let publicRepo: [String: Any] = ["query": create, "variables": ["input": ["name": "x", "visibility": "PUBLIC"]]]
        let body = String(decoding: try! JSONSerialization.data(withJSONObject: publicRepo), as: UTF8.self)
        XCTAssertEqual(human("POST", "/graphql", body), .stepUp(rule: "human:repo-create:not-private", detail: "create the public repo x"))
        XCTAssertTrue(isDenied(check("POST", "/graphql", body: body)), "agents still may not")
        XCTAssertEqual(graphql("mutation { deleteIssue(input: {}) { clientMutationId } }", caller: .human),
                       .stepUp(rule: "human:graphql-mutation:deleteIssue", detail: "run GraphQL deleteIssue"))

        // What the prompt could not name truthfully stays refused.
        XCTAssertTrue(isDenied(graphql("mutation { ...F } fragment F on Mutation { deleteIssue(input: {}) { clientMutationId } }",
                                       caller: .human)))
        let twoRepos = "mutation($a: CreateRepositoryInput!, $b: CreateRepositoryInput!) { a: createRepository(input: $a) { clientMutationId } b: createRepository(input: $b) { clientMutationId } }"
        let both: [String: Any] = ["query": twoRepos, "variables": ["a": ["name": "x", "visibility": "PRIVATE"], "b": ["name": "y", "visibility": "PUBLIC"]]]
        XCTAssertTrue(isDenied(human("POST", "/graphql", String(decoding: try! JSONSerialization.data(withJSONObject: both), as: UTF8.self))))
        XCTAssertTrue(isDenied(human("GET", "/graphql", "")))
        let withQuery = ProxyRequest(method: "POST", host: "api.github.com", path: "/graphql", body: Array(body.utf8), query: "x=1")
        XCTAssertTrue(isDenied(gh.check(withQuery, caller: .human)))
    }

    func testPrivateReposOnly() throws {
        let create = "mutation RepositoryCreate($input: CreateRepositoryInput!) { createRepository(input: $input) { repository { id } } }"
        XCTAssertEqual(graphql(create, variables: ["input": ["name": "x", "visibility": "PRIVATE", "hasIssuesEnabled": true]]),
                       .allow(rule: "graphql:repo-create-private"))
        let refused: [(String, [String: Any])] = [
            (create, ["input": ["name": "x", "visibility": "PUBLIC"]]),
            (create, ["input": ["name": "x", "visibility": "INTERNAL"]]),
            (create, ["input": ["name": "x", "visibility": "private"]]),
            (create, ["input": ["name": "x"]]),
            (create, ["input": ["name": "x", "visibility": "PRIVATE", "ownerId": "O_org"]]),
            (create, ["input": ["name": "x", "visibility": "PRIVATE", "teamId": "T_1"]]),
            ("mutation { createRepository(input: {name: \"x\", visibility: PRIVATE}) { clientMutationId } }", [:]),
            ("mutation($input: CreateRepositoryInput!) { createRepository(input: $input) { clientMutationId } createIssue(input: {}) { clientMutationId } }",
             ["input": ["name": "x", "visibility": "PRIVATE"]]),
            ("mutation($a: CreateRepositoryInput!, $b: CreateRepositoryInput!) { a: createRepository(input: $a) { clientMutationId } b: createRepository(input: $b) { clientMutationId } }",
             ["a": ["name": "x", "visibility": "PRIVATE"], "b": ["name": "y", "visibility": "PUBLIC"]]),
            ("mutation($input: CreateRepositoryInput!) { ...F } fragment F on Mutation { createRepository(input: $input) { clientMutationId } }",
             ["input": ["name": "x", "visibility": "PRIVATE"]]),
            ("mutation($input: UpdateRepositoryInput!) { updateRepository(input: $input) { clientMutationId } }",
             ["input": ["repositoryId": "R_1", "visibility": "PUBLIC"]]),
        ]
        for (query, variables) in refused {
            XCTAssertTrue(isDenied(graphql(query, variables: variables)), "\(query) \(variables)")
        }

        XCTAssertEqual(check("POST", "/user/repos", body: #"{"name":"x","private":true,"license_template":"mit","auto_init":true}"#),
                       .allow(rule: "repo-create-private"))
        XCTAssertEqual(check("POST", "/User/Repos", body: #"{"name":"x","private":true,"visibility":"private"}"#),
                       .allow(rule: "repo-create-private"))
        for body in [#"{"name":"x"}"#, #"{"name":"x","private":false}"#, #"{"name":"x","private":1}"#, #"{"name":"x","private":"true"}"#,
                     #"{"name":"x","private":true,"visibility":"public"}"#, #"{"name":"x","private":true,"team_id":1}"#,
                     #"{"name":"x","private":false,"private":true,"visibility":"public"}"#,
                     "", "not json", #"[{"name":"x","private":true}]"#] {
            XCTAssertTrue(isDenied(check("POST", "/user/repos", body: body)), body)
        }
        for (m, p) in [("POST", "/orgs/acme/repos"), ("PATCH", "/repos/a/b"), ("PUT", "/user/repos"), ("POST", "/repos/a/b/generate")] {
            XCTAssertTrue(isDenied(check(m, p, body: #"{"name":"x","private":true}"#)), "\(m) \(p)")
        }
    }

    /// What the proxy does: re-encode first, then decide. A duplicate key can't show `private: true`
    /// to the check and something else to GitHub.
    func testPrivateRepoBodyIsForwardedAsChecked() throws {
        let r = ProxyRequest(method: "POST", host: "api.github.com", path: "/user/repos",
                             body: Array(#"{"name":"x","private":false,"private":true}"#.utf8))
        let forwarded = try GitHubPolicy.canonicalBody(r)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(forwarded)) as? [String: Any])
        let decision = gh.check(ProxyRequest(method: "POST", host: "api.github.com", path: "/user/repos", body: forwarded), caller: .human)
        XCTAssertEqual(GitHubPolicy.isTrue(object["private"]), decision == .allow(rule: "repo-create-private"))
    }

    /// Keyling decides these on the body; a query string could tell GitHub something else.
    func testNoQueryWhereTheBodyDecides() {
        func q(_ path: String, _ query: String, _ body: String) -> PolicyDecision {
            gh.check(ProxyRequest(method: "POST", host: "api.github.com", path: path, body: Array(body.utf8), query: query),
                     caller: .human, extraAllow: [])
        }
        XCTAssertTrue(isDenied(q("/repos/a/b/pulls/1/reviews", "event=APPROVE", #"{"event":"COMMENT"}"#)))
        XCTAssertTrue(isDenied(q("/user/repos", "private=false", #"{"name":"x","private":true}"#)))
        XCTAssertTrue(isDenied(q("/graphql", "query=mutation{x}", #"{"query":"{viewer{login}}"}"#)))
        XCTAssertTrue(isDenied(check("GET", "/graphql/")), "GraphQL over GET, with a trailing slash")
    }
}

/// Which repo an allowed write goes to: the first write to each repo in a grant asks once.
final class WriteTargetTests: XCTestCase {
    private func target(_ method: String, _ path: String, _ body: String = "") -> WriteTarget {
        GitHubPolicy.writeTarget(ProxyRequest(method: method, host: "api.github.com", path: path, body: Array(body.utf8)))
    }

    private func graphql(_ query: String, _ variables: [String: Any] = [:]) -> WriteTarget {
        let body = try! JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        return target("POST", "/graphql", String(decoding: body, as: UTF8.self))
    }

    func testReadsWriteNothing() {
        XCTAssertEqual(target("GET", "/repos/a/b/pulls"), .none)
        XCTAssertEqual(graphql("query { viewer { login } }"), .none)
    }

    func testRESTWritesNameTheirRepoInLowerCase() {
        XCTAssertEqual(target("POST", "/repos/Jan-ARN/Keyling/issues/1/comments"), .repos(["jan-arn/keyling"]))
        XCTAssertEqual(target("PUT", "/repos/a/b/pulls/3/merge"), .repos(["a/b"]))
    }

    func testWritesWithoutARepoNameAskEveryTime() {
        guard case .unknown = target("POST", "/repositories/123/issues") else { return XCTFail("an alias names no repo") }
        guard case .unknown = target("POST", "/user/repos", #"{"name":"x","private":true}"#) else { return XCTFail("a new repo") }
    }

    func testAWriteWithoutARepoIsNamedInPlainWords() {
        XCTAssertEqual(target("POST", "/user/repos", #"{"name":"notes","private":true}"#), .unknown("create repository notes (private)"))
        let create = "mutation RepositoryCreate($input: CreateRepositoryInput!) { createRepository(input: $input) { repository { url } } }"
        XCTAssertEqual(graphql(create, ["input": ["name": "notes", "visibility": "PRIVATE"]]), .unknown("create repository notes (private)"))
        XCTAssertEqual(target("POST", "/repositories/123/issues"), .unknown("write with \u{201C}POST /repositories/123/issues\u{201D} to a repo Keyling can't name"))
    }

    func testGhShapedMutationsNameTheirNode() {
        let comment = "mutation CommentCreate($input: AddCommentInput!) { addComment(input: $input) { clientMutationId } }"
        XCTAssertEqual(graphql(comment, ["input": ["subjectId": "I_1", "body": "x"]]), .nodes(["I_1"]))
        let create = "mutation PullRequestCreate($input: CreatePullRequestInput!) { createPullRequest(input: $input) { pullRequest { url } } }"
        XCTAssertEqual(graphql(create, ["input": ["repositoryId": "R_1", "headRepositoryId": "R_2"]]), .nodes(["R_1"]),
                       "the base repo, which the PR is opened in")
        let two = "mutation($a: AddCommentInput!, $b: AddCommentInput!) { x: addComment(input: $a) { clientMutationId } "
            + "y: addComment(input: $b) { clientMutationId } }"
        XCTAssertEqual(graphql(two, ["a": ["subjectId": "I_1"], "b": ["subjectId": "I_2"]]), .nodes(["I_1", "I_2"]))
    }

    func testEveryAllowedMutationNamesItsTarget() {
        let allowed = GitHubPolicy.graphqlAllow.union(GitHubPolicy.graphqlStepUp).subtracting(["__typename"])
        XCTAssertEqual(allowed.subtracting(GitHubPolicy.mutationTarget.keys), [], "an unmapped mutation would ask on every call")
    }

    func testMutationsKeylingCantPlaceAskEveryTime() {
        let unplaced = [
            graphql(#"mutation { addComment(input: {subjectId: "I_1", body: "x"}) { clientMutationId } }"#),
            graphql("mutation($i: AddCommentInput!) { addComment(input: $i) { clientMutationId } }", ["i": ["body": "x"]]),
            graphql("mutation($i: AddCommentInput!) { ...F } fragment F on Mutation { addComment(input: $i) { clientMutationId } }",
                    ["i": ["subjectId": "I_1"]]),
            graphql("mutation($i: CreateRepositoryInput!) { createRepository(input: $i) { repository { url } } }",
                    ["i": ["name": "x", "visibility": "PRIVATE"]]),
            target("POST", "/graphql", "not json"),
        ]
        for (n, target) in unplaced.enumerated() {
            guard case .unknown = target else { return XCTFail("case \(n): \(target)") }
        }
    }

    func testOnlyGitHubsAnswerNamesTheRepo() {
        let answer = { (json: String) in GitHubLookup.repository(fromAnswer: Data(json.utf8)) }
        XCTAssertEqual(answer(#"{"data":{"node":{"repository":{"nameWithOwner":"Jan-ARN/Keyling"}}}}"#), "jan-arn/keyling")
        XCTAssertEqual(answer(#"{"data":{"node":{"nameWithOwner":"a/b"}}}"#), "a/b")
        XCTAssertNil(answer(#"{"data":{"node":null}}"#))
        XCTAssertNil(answer(#"{"data":{"node":{"nameWithOwner":"a/b/c"}}}"#))
        XCTAssertNil(answer(#"{"data":{"node":{}}}"#), "a node type that has no repo")
    }
}
