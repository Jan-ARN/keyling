import AppKit
@testable import Keyling
import SwiftUI
import XCTest

final class GitHubIntentTests: XCTestCase {
    private func rest(_ method: String, _ path: String, _ body: [String: Any], query: String? = nil) -> ProxyRequest {
        ProxyRequest(method: method, host: "api.github.com", path: path, body: Array(try! JSONSerialization.data(withJSONObject: body)), query: query)
    }

    private func graphql(_ query: String, input: [String: Any]) -> ProxyRequest {
        rest("POST", "/graphql", ["query": query, "variables": ["input": input]])
    }

    /// "PR_12" is pull request 12 in a/b with head abc; "R_1" is the repo a/b.
    private let github = GitHubIntent.Lookup(
        node: { node in
            switch node {
            case "PR_12": .init(repo: "a/b", number: 12, headSha: "abc")
            case "R_1": .init(repo: "a/b", number: 0, headSha: nil)
            default: nil
            }
        },
        pullRequest: { repo, number in repo == "a/b" && number == 12 ? .init(state: "OPEN", headSha: "abc") : nil })

    func testRESTActionsBecomeIntents() {
        XCTAssertEqual(GitHubIntent.of(rest("POST", "/repos/A/B/issues/3/comments", ["body": "hi"]), lookup: .none),
                       .comment(repo: "a/b", number: 3, body: "hi"))
        XCTAssertEqual(GitHubIntent.of(rest("POST", "/repos/a/b/pulls", ["title": "T", "head": "x", "base": "main", "draft": true]), lookup: .none),
                       .openPullRequest(repo: "a/b", head: "x", base: "main", title: "T", body: "", draft: true))
        XCTAssertEqual(GitHubIntent.of(rest("PUT", "/repos/a/b/pulls/12/merge", ["merge_method": "squash", "sha": "def"]), lookup: .none),
                       .merge(repo: "a/b", number: 12, method: "squash", headSha: "def"))
        XCTAssertEqual(GitHubIntent.of(rest("PUT", "/repos/a/b/pulls/12/merge", [:]), lookup: github),
                       .merge(repo: "a/b", number: 12, method: "merge", headSha: "abc"), "the head GitHub names now")
        XCTAssertEqual(GitHubIntent.of(rest("POST", "/repos/a/b/pulls/12/reviews", ["event": "APPROVE"]), lookup: github),
                       .review(repo: "a/b", number: 12, event: "APPROVE", body: "", headSha: "abc"))
        XCTAssertEqual(GitHubIntent.of(rest("POST", "/repos/a/b/actions/workflows/ci.yml/dispatches", ["ref": "main", "inputs": ["env": "prod"]]),
                                       lookup: .none),
                       .dispatch(repo: "a/b", workflow: "ci.yml", ref: "main", inputs: ["env": "prod"]))
    }

    func testRESTRequestsKeylingCantNameFullyStayRefused() {
        let cases: [ProxyRequest] = [
            rest("PUT", "/repos/a/b/pulls/12/merge", [:]), // no head commit without a token
            rest("POST", "/repos/a/b/issues/3/comments", ["body": "hi", "extra": 1]),
            rest("POST", "/repos/a/b/pulls", ["title": "T", "head": "x", "base": "main", "maintainer_can_modify": false]),
            rest("POST", "/repos/a/b/pulls/12/reviews", ["event": "APPROVE", "comments": [["path": "x", "body": "y"]]]),
            rest("POST", "/repos/a/b/actions/workflows/ci.yml/dispatches", ["ref": "main", "inputs": ["n": 1]]),
            rest("POST", "/repos/a/b/labels", ["name": "x"]),
            rest("POST", "/repositories/1/issues/3/comments", ["body": "hi"]),
            rest("POST", "/repos/a/b/issues/3/comments", ["body": "hi"], query: "x=1"),
            rest("POST", "/repos/a/b/releases", ["tag_name": "v1"]),
            rest("GET", "/repos/a/b/issues/3/comments", [:]),
        ]
        for request in cases { XCTAssertNil(GitHubIntent.of(request, lookup: .none), "\(request.method) \(request.path)") }
    }

    func testGhsGraphQLMutationsBecomeIntents() {
        let merge = "mutation($input: MergePullRequestInput!) { mergePullRequest(input: $input) { clientMutationId } }"
        XCTAssertEqual(GitHubIntent.of(graphql(merge, input: ["pullRequestId": "PR_12", "mergeMethod": "SQUASH"]), lookup: github),
                       .merge(repo: "a/b", number: 12, method: "squash", headSha: "abc"))
        XCTAssertEqual(GitHubIntent.of(graphql(merge, input: ["pullRequestId": "PR_12", "expectedHeadOid": "def"]), lookup: github),
                       .merge(repo: "a/b", number: 12, method: "merge", headSha: "def"))
        let create = "mutation($input: CreatePullRequestInput!) { createPullRequest(input: $input) { pullRequest { url } } }"
        XCTAssertEqual(GitHubIntent.of(graphql(create, input: ["repositoryId": "R_1", "headRefName": "x", "baseRefName": "main", "title": "T",
                                                               "body": "B", "draft": false, "maintainerCanModify": true]), lookup: github),
                       .openPullRequest(repo: "a/b", head: "x", base: "main", title: "T", body: "B", draft: false))
        let comment = "mutation($input: AddCommentInput!) { addComment(input: $input) { clientMutationId } }"
        XCTAssertEqual(GitHubIntent.of(graphql(comment, input: ["subjectId": "PR_12", "body": "hi"]), lookup: github),
                       .comment(repo: "a/b", number: 12, body: "hi"))
        let review = "mutation($input: AddPullRequestReviewInput!) { addPullRequestReview(input: $input) { clientMutationId } }"
        XCTAssertEqual(GitHubIntent.of(graphql(review, input: ["pullRequestId": "PR_12", "event": "APPROVE"]), lookup: github),
                       .review(repo: "a/b", number: 12, event: "APPROVE", body: "", headSha: "abc"))
    }

    func testGraphQLKeylingCantNameFullyStaysRefused() {
        let merge = "mutation($input: MergePullRequestInput!) { mergePullRequest(input: $input) { clientMutationId } }"
        XCTAssertNil(GitHubIntent.of(graphql(merge, input: ["pullRequestId": "PR_12"]), lookup: .none), "no token: GitHub can't name the PR")
        XCTAssertNil(GitHubIntent.of(graphql(merge, input: ["pullRequestId": "PR_404"]), lookup: github))
        XCTAssertNil(GitHubIntent.of(graphql(merge, input: ["pullRequestId": "PR_12", "commitHeadline": "x"]), lookup: github))
        let two = "mutation($input: AddCommentInput!) { a: addComment(input: $input) { clientMutationId } b: addComment(input: $input) { clientMutationId } }"
        XCTAssertNil(GitHubIntent.of(graphql(two, input: ["subjectId": "PR_12", "body": "hi"]), lookup: github))
        let literal = #"mutation { addComment(input: {subjectId: "PR_12", body: "hi"}) { clientMutationId } }"#
        XCTAssertNil(GitHubIntent.of(rest("POST", "/graphql", ["query": literal]), lookup: github))
        let auto = "mutation($input: EnablePullRequestAutoMergeInput!) { enablePullRequestAutoMerge(input: $input) { clientMutationId } }"
        XCTAssertNil(GitHubIntent.of(graphql(auto, input: ["pullRequestId": "PR_12"]), lookup: github))
        let badRepo = GitHubIntent.Lookup(node: { _ in .init(repo: "a/../b", number: 1, headSha: "abc") }, pullRequest: { _, _ in nil })
        let comment = "mutation($input: AddCommentInput!) { addComment(input: $input) { clientMutationId } }"
        XCTAssertNil(GitHubIntent.of(graphql(comment, input: ["subjectId": "X", "body": "hi"]), lookup: badRepo))
    }

    func testTheRequestItRunsIsTheOneThePolicyKnows() throws {
        let merge = GitHubIntent.merge(repo: "a/b", number: 12, method: "squash", headSha: "abc")
        XCTAssertEqual(merge.request.method, "PUT")
        XCTAssertEqual(merge.request.path, "/repos/a/b/pulls/12/merge")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(merge.request.body)) as? [String: String])
        XCTAssertEqual(body, ["merge_method": "squash", "sha": "abc"])
        XCTAssertEqual(ProxyProfile.github.check(merge.request, caller: .claudeCode), .stepUp(rule: "pr-merge"))
        let approve = GitHubIntent.review(repo: "a/b", number: 12, event: "APPROVE", body: "", headSha: "abc")
        XCTAssertEqual(ProxyProfile.github.check(approve.request, caller: .claudeCode), .stepUp(rule: "pr-approve"))
        XCTAssertEqual(merge.summary, "merge pull request a/b#12 (squash)")
    }

    func testTheAgentHearsQueuedNotBlocked() throws {
        let rest = ProxyQueued(id: 3, intent: .comment(repo: "a/b", number: 1, body: "x"), graphQL: false)
        let restText = String(decoding: rest.response, as: UTF8.self)
        XCTAssertTrue(restText.hasPrefix("HTTP/1.1 423 Locked\r\n"), restText)
        XCTAssertTrue(rest.message.hasPrefix("Queued by Keyling for the user's approval as #3 (comment on a/b#1)."), rest.message)
        XCTAssertTrue(rest.message.contains("Keep working; don't retry, poll"))
        XCTAssertFalse(rest.message.contains("blocked by Keyling"))

        let graphQL = ProxyQueued(id: 3, intent: .comment(repo: "a/b", number: 1, body: "x"), graphQL: true)
        let text = String(decoding: graphQL.response, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("HTTP/1.1 200 OK\r\n"), "gh shows GraphQL errors only from a 200")
        let body = try XCTUnwrap(text.components(separatedBy: "\r\n\r\n").last)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        let error = try XCTUnwrap((object["errors"] as? [[String: Any]])?.first)
        XCTAssertEqual(error["type"] as? String, "KEYLING_QUEUED")
        XCTAssertEqual(error["message"] as? String, graphQL.message)
    }
}

final class GitHubQueueTests: XCTestCase {
    private var folder: URL!
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private let record = SecretRecord(version: 2, policy: Data("{}".utf8), enclaveKey: Data([1]), ephemeralPublicKey: Data([2]), sealed: Data([3]))
    private let comment = GitHubIntent.comment(repo: "a/b", number: 1, body: "hi")
    private let merge = GitHubIntent.merge(repo: "a/b", number: 12, method: "merge", headSha: "abc")

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("queue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private var path: String { folder.appendingPathComponent(QueueFile.fileName).path }

    private var logged: [String] = []

    private func queue() -> GitHubQueue {
        GitHubQueue(path: path, now: { self.clock }, log: { entry, kind, status in self.logged.append("#\(entry.id) \(kind.rawValue) \(status)") })
    }

    private func add(_ queue: GitHubQueue, _ intent: GitHubIntent, digest: String? = nil) -> Int? {
        queue.add(intent, secretId: "gh", digest: digest ?? record.digest, caller: .claudeCode, askedBy: "Claude Code session in ~/x")
    }

    func testSurvivesARestartPrivatelyAndNeverQueuesTwice() throws {
        XCTAssertEqual(add(queue(), comment), 1)
        XCTAssertEqual(add(queue(), merge), 2)
        XCTAssertEqual(add(queue(), comment), 1, "the same action waiting keeps its number")
        let entries = queue().entries
        XCTAssertEqual(entries.map(\.id), [1, 2])
        XCTAssertEqual(entries.first?.askedBy, "Claude Code session in ~/x")
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertTrue(ShellSandbox.protectedSupportFiles.contains(QueueFile.fileName), "agents can't rewrite what the user approves")
    }

    func testEntriesExpireAfterADayAndNumbersAreNotReused() {
        XCTAssertEqual(add(queue(), comment), 1)
        clock += 23 * 3600
        XCTAssertEqual(queue().entries.count, 1)
        clock += 3600
        XCTAssertTrue(queue().entries.isEmpty)
        XCTAssertFalse(queue().hasWaiting)
        XCTAssertEqual(add(queue(), comment), 2)
    }

    func testAnUnreadableFileIsKeptAsideAndNumbersAreNotReused() throws {
        var notes: [String] = []
        let q = GitHubQueue(path: path, now: { self.clock }, log: { _, _, _ in }, note: { notes.append($0) })
        for n in 1...5 { XCTAssertEqual(add(q, .comment(repo: "a/b", number: n, body: "x")), n) }
        let good = try Data(contentsOf: URL(fileURLWithPath: path))
        try Data(good.prefix(good.count / 2)).write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(add(q, comment), 6, "the agent remembers the numbers it gave out")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path + ".bad")), good.prefix(good.count / 2))
        XCTAssertEqual(notes.count, 1, notes.description)

        try (Data(contentsOf: URL(fileURLWithPath: path)) + Data("}".utf8)).write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(add(queue(), comment), 7, "after a restart the numbers come from what is still readable in the file")
    }

    func testAFullQueueRefuses() throws {
        let q = queue()
        for n in 1...GitHubQueue.maxWaiting { XCTAssertNotNil(add(q, .comment(repo: "a/b", number: n, body: "x"))) }
        XCTAssertNil(add(q, .comment(repo: "a/b", number: 999, body: "x")))
        try q.reject([1])
        XCTAssertNotNil(add(q, .comment(repo: "a/b", number: 999, body: "x")))
    }

    private final class Calls {
        var unlocks: [String] = []
        var sent: [String] = []
    }

    private func runner(_ calls: Calls, digest: String? = nil, pr: GitHubIntent.PullRequestState? = .init(state: "OPEN", headSha: "abc"),
                        status: Int = 201, unlock: Bool = true) -> QueueRunner {
        var current = record
        if let digest { current.policy = Data(digest.utf8) }
        let policy = SecretPolicy(id: "gh", requestedPath: "/x", binary: "/x", binarySHA256: "", envVar: "GH_TOKEN", windowSeconds: 900)
        return QueueRunner(load: { _ in (current, policy) },
                           unlock: { _, reason in
                               calls.unlocks.append(reason)
                               guard unlock else { throw CLIError("Touch ID was denied", kind: .needsUser) }
                               return "token T"
                           },
                           pullRequest: { _, _, _ in pr },
                           send: { request, _ in
                               calls.sent.append("\(request.method) \(request.path)")
                               return (status, Data(#"{"html_url":"https://github.com/a/b/pull/3","message":"Validation Failed"}"#.utf8))
                           })
    }

    func testApprovingABatchAsksOnceAndRunsEach() throws {
        let q = queue()
        _ = add(q, comment)
        _ = add(q, merge)
        _ = add(q, .comment(repo: "a/b", number: 2, body: "not chosen"))
        let calls = Calls()
        let done = try q.approve([1, 2], by: "Keyling", runner: runner(calls))
        XCTAssertEqual(calls.unlocks, ["approve 2 queued GitHub actions (#1, #2): comment on a/b#1; merge pull request a/b#12 · asked by Keyling"])
        XCTAssertEqual(calls.sent, ["POST /repos/a/b/issues/1/comments", "PUT /repos/a/b/pulls/12/merge"])
        XCTAssertEqual(done.map { $0.outcome?.kind }, [.done, .done])
        XCTAssertEqual(done.first?.outcome?.text, "done: https://github.com/a/b/pull/3")
        XCTAssertEqual(q.entries.filter(\.isWaiting).map(\.id), [3])
        XCTAssertEqual(logged, ["#1 done 201", "#2 done 201"])
        XCTAssertThrowsError(try q.approve([1], by: "Keyling", runner: runner(calls)), "nothing waits under #1 any more")
    }

    func testABatchTooLongForThePromptStillNamesEveryNumber() throws {
        let q = queue()
        for n in 1...3 { _ = add(q, .comment(repo: "some-owner/some-repository", number: n, body: "x")) }
        let calls = Calls()
        _ = try q.approve([1, 2, 3], by: "Keyling", runner: runner(calls))
        XCTAssertTrue(calls.unlocks[0].hasPrefix("approve 3 queued GitHub actions (#1, #2, #3): comment on some-owner/some-repository#1"),
                      calls.unlocks[0])
    }

    func testADeniedTouchIDLeavesTheQueueAsItWas() {
        let q = queue()
        _ = add(q, comment)
        let calls = Calls()
        XCTAssertThrowsError(try q.approve([1], by: "Keyling", runner: runner(calls, unlock: false)))
        XCTAssertEqual(calls.sent, [])
        XCTAssertTrue(q.entries[0].isWaiting)
    }

    func testWhatEndedDuringThePromptIsNotSent() throws {
        let q = queue()
        _ = add(q, comment)
        _ = add(q, merge)
        let calls = Calls()
        var inner = runner(calls)
        inner.unlock = { _, _ in "token T" }
        var outer = runner(calls)
        outer.unlock = { _, _ in
            try q.reject([1])
            _ = try q.approve([2], by: "Keyling", runner: inner)
            return "token T"
        }
        _ = try q.approve([1, 2], by: "Keyling", runner: outer)
        XCTAssertEqual(calls.sent, ["PUT /repos/a/b/pulls/12/merge"], "a rejected entry isn't sent, an approved one only once")
    }

    func testRejectNeedsNoPromptAndSendsNothing() throws {
        let q = queue()
        _ = add(q, comment)
        try q.reject([1])
        XCTAssertEqual(q.entries[0].outcome?.kind, .rejected)
        XCTAssertFalse(q.hasWaiting)
        XCTAssertEqual(logged, ["#1 rejected 0"])
    }

    func testARestartedAgentSavesWhatTheUserDecided() throws {
        let before = queue()
        _ = add(before, comment)
        _ = add(before, merge)
        let after = queue()
        try after.reject([1])
        let calls = Calls()
        let done = try after.approve([2], by: "Keyling", runner: runner(calls))
        XCTAssertEqual(calls.unlocks + calls.sent, [], "an entry Keyling can't vouch for isn't run")
        XCTAssertEqual(done.first?.outcome?.text, GitHubQueue.queuedBeforeRestart)
        let onDisk = QueueFile.load(from: path, now: clock)
        XCTAssertEqual(onDisk.entries.map { $0.outcome?.kind }, [.rejected, .skipped])
        XCTAssertEqual(onDisk.waiting, [])
        XCTAssertEqual(logged, ["#1 rejected 0", "#2 skipped 0"])
    }

    func testAnOutcomeThatCantBeSavedFailsLoudly() throws {
        _ = add(queue(), comment)
        let q = queue()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        XCTAssertThrowsError(try q.reject([1]))
        let calls = Calls()
        XCTAssertThrowsError(try q.approve([1], by: "Keyling", runner: runner(calls)))
        XCTAssertEqual(calls.unlocks + calls.sent, [], "nothing is sent whose outcome can't be kept")
        XCTAssertNil(add(q, merge), "the agent isn't told it queued what wasn't saved")
        XCTAssertEqual(logged, [])
        XCTAssertTrue(q.entries[0].isWaiting)
    }

    func testAnEntryChangedInTheFileIsSkippedNotRun() throws {
        let q = queue()
        _ = add(q, comment)
        _ = add(q, merge)
        var file = QueueFile.load(from: path, now: clock)
        file.entries[0].intent = .comment(repo: "a/b", number: 1, body: "something else")
        file.entries.append(QueueEntry(id: 3, intent: comment, secretId: "gh", digest: record.digest, caller: .claudeCode,
                                       askedBy: "forged", asked: clock))
        try file.save(to: path)
        let calls = Calls()
        let done = try q.approve([1, 2, 3], by: "Keyling", runner: runner(calls))
        XCTAssertEqual(done.map { $0.outcome?.kind }, [.skipped, .done, .skipped])
        XCTAssertEqual(done[0].outcome?.text, "it changed in the queue file since Keyling queued it")
        XCTAssertEqual(calls.sent, ["PUT /repos/a/b/pulls/12/merge"])
        XCTAssertEqual(calls.unlocks, ["approve merge pull request a/b#12 · asked by Keyling"], "the prompt names only what runs")

        XCTAssertEqual(done[2].outcome?.text, GitHubQueue.queuedBeforeRestart)

        _ = add(q, .comment(repo: "a/b", number: 4, body: "x"))
        let restarted = queue()
        _ = add(restarted, .comment(repo: "a/b", number: 5, body: "x"))
        XCTAssertEqual(try restarted.approve([4, 5], by: "Keyling", runner: runner(calls)).map { $0.outcome?.kind }, [.skipped, .done],
                       "after a restart only what the agent asked for again runs")
    }

    func testTargetsAreCheckedAgainWhenTheyRun() throws {
        let calls = Calls()
        var q = queue()
        _ = add(q, merge)
        XCTAssertEqual(try q.approve([1], by: "Keyling", runner: runner(calls, pr: .init(state: "MERGED", headSha: "abc")))[0].outcome?.text,
                       "the pull request is merged now")
        _ = add(q, merge)
        XCTAssertEqual(try q.approve([2], by: "Keyling", runner: runner(calls, pr: .init(state: "OPEN", headSha: "new")))[0].outcome?.text,
                       "the pull request has new commits since it was queued")
        _ = add(q, merge)
        XCTAssertEqual(try q.approve([3], by: "Keyling", runner: runner(calls, digest: "other"))[0].outcome?.kind, .skipped, "a changed record")
        XCTAssertEqual(calls.sent, [], "none of them was sent")
        XCTAssertEqual(calls.unlocks.count, 2, "a changed record isn't even unlocked")

        q = queue()
        _ = add(q, comment)
        let failed = try q.approve([4], by: "Keyling", runner: runner(calls, status: 422))[0].outcome
        XCTAssertEqual(failed?.kind, .failed)
        XCTAssertEqual(failed?.text, "GitHub answered 422: Validation Failed")
    }

    func testTheQueueInWords() {
        let q = queue()
        _ = add(q, .openPullRequest(repo: "a/b", head: "fix", base: "main", title: "Fix it", body: "", draft: false))
        let text = QueueText.list(q.entries, now: clock)
        XCTAssertTrue(text.hasPrefix("#1  open a pull request in a/b from fix into main\n    asked by Claude Code session in ~/x · "), text)
        XCTAssertTrue(text.contains(" · waiting\n    \"Fix it\"\n"), text)
        XCTAssertEqual(QueueText.list([]), "Nothing queued.\n")
        XCTAssertEqual(MenuBarGlyph.describe(grants: [], waiting: 1, hasAlert: false, pausedUntil: nil), "Keyling: locked, 1 GitHub action waiting for you")
    }
}

final class QueueRejectCallerTests: XCTestCase {
    func testOnlyTheUserOrTheAppRejects() {
        let app = ["/Applications/Keyling.app/Contents/MacOS/keyling"]
        XCTAssertTrue(AgentServer.mayRejectQueued(.human, peerArguments: ["/x/keyling", "queue", "reject", "1"]))
        XCTAssertTrue(AgentServer.mayRejectQueued(.unknown, peerArguments: app), "the menu bar app, started by launchd")
        XCTAssertTrue(AgentServer.mayRejectQueued(.unknown, peerArguments: app + ["-psn_0_12345"]))
        XCTAssertFalse(AgentServer.mayRejectQueued(.unknown, peerArguments: app + ["queue", "reject", "1"]), "an orphaned agent process")
        XCTAssertFalse(AgentServer.mayRejectQueued(.unknown, peerArguments: ["/x/keyling-shell"]))
        XCTAssertFalse(AgentServer.mayRejectQueued(.unknown, peerArguments: nil), "arguments it can't read")
        XCTAssertFalse(AgentServer.mayRejectQueued(.claudeCode, peerArguments: app))
    }
}

final class QueuedAlertTests: XCTestCase {
    func testOneMessagePerAbsenceHoweverManyAreQueued() {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        var idle: TimeInterval = 1000
        var discord: [String] = []
        var local: [String] = []
        var settings = DiscordAlertSettings()
        settings.enabled = true
        settings.secretId = "alerts"
        settings.event = "agentStuck"
        let alerts = AlertCenter(now: { clock }, probe: AwayProbe(idleSeconds: { idle }, screenLocked: { false }),
                                 settings: { settings }, ledger: AlertLedger(), persist: { _ in },
                                 send: { text, _ in discord.append(text) }, local: { title, _ in local.append(title) },
                                 mac: "Mac", background: { $0() })
        let agent = CallerInfo(callerClass: .claudeCode, label: "zsh ← Claude Code", who: "Claude Code")
        alerts.queued(caller: agent, pid: getpid())
        alerts.queued(caller: agent, pid: getpid())
        XCTAssertEqual(local, ["GitHub action queued"], "the Mac hears it once")
        clock += 121
        idle += 121
        alerts.tick()
        XCTAssertEqual(discord.count, 1)
        XCTAssertTrue(discord[0].contains("2 GitHub actions are queued for your approval"), discord[0])
        alerts.queued(caller: agent, pid: getpid())
        clock += 3600
        idle += 3600
        alerts.tick()
        XCTAssertEqual(discord.count, 1, "still the same absence")
        idle = 5
        alerts.tick()
        alerts.queued(caller: agent, pid: getpid())
        XCTAssertEqual(local.count, 2, "back and away again: a new absence")
    }
}

/// PNGs of the queue card, waiting and after a run, for a look by eye. Skipped unless
/// KEYLING_RENDER=1 and KEYLING_RENDER_DIR are set.
@MainActor
final class QueueCardRenderTests: XCTestCase {
    func testHomePulsesWhenTheQueueMoves() {
        func entry(_ id: Int, _ kind: QueueEntry.Outcome.Kind? = nil) -> QueueEntry {
            QueueEntry(id: id, intent: .merge(repo: "a/b", number: id, method: "squash", headSha: "s"), secretId: "gh", digest: "d",
                       caller: .claudeCode, askedBy: "x", asked: Date(), outcome: kind.map { .init(kind: $0, text: "", at: Date()) })
        }
        XCTAssertEqual(HomeView.pulse(from: [], to: [entry(1)], id: 1), FieldPulse(id: 1, tone: .accent, amp: 0.6))
        XCTAssertEqual(HomeView.pulse(from: [entry(1)], to: [entry(1, .done)], id: 2), FieldPulse(id: 2, tone: .green, amp: 0.7))
        XCTAssertNil(HomeView.pulse(from: [entry(1)], to: [entry(1, .rejected)], id: 3))
        XCTAssertNil(HomeView.pulse(from: [entry(1)], to: [entry(1)], id: 4))
    }

    func testQueueCard() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["KEYLING_RENDER"] == "1", let path = env["KEYLING_RENDER_DIR"] else { throw XCTSkip("set KEYLING_RENDER=1 and KEYLING_RENDER_DIR") }
        let dir = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let asked = Date().addingTimeInterval(-40 * 60)
        func entry(_ id: Int, _ intent: GitHubIntent, _ outcome: QueueEntry.Outcome? = nil) -> QueueEntry {
            QueueEntry(id: id, intent: intent, secretId: "gh", digest: "d", caller: .claudeCode,
                       askedBy: "Claude Code session in ~/workspace/keyling", asked: asked, outcome: outcome)
        }
        let waiting = [
            entry(1, .openPullRequest(repo: "jan-arn/keyling", head: "s6/queue", base: "main", title: "Queue instead of blocks", body: "", draft: false)),
            entry(2, .merge(repo: "jan-arn/keyling", number: 42, method: "squash", headSha: "abc")),
            entry(3, .dispatch(repo: "jan-arn/keyling", workflow: "release.yml", ref: "main", inputs: ["dry_run": "true"])),
        ]
        var done = waiting
        done[0].outcome = .init(kind: .done, text: "done: https://github.com/jan-arn/keyling/pull/43", at: Date())
        done[1].outcome = .init(kind: .skipped, text: "the pull request has new commits since it was queued", at: Date())
        done[2].outcome = .init(kind: .rejected, text: "rejected", at: Date())
        let store = Store(preview: [], secrets: [])
        for (name, entries) in [("waiting", waiting), ("done", done)] {
            for dark in [true, false] {
                let view = AnyView(QueueCard(entries: entries).padding(20).frame(width: 820).background(Theme.background))
                try WindowRenderer.render(view, store: store, size: CGSize(width: 860, height: 600), dark: dark,
                                          to: dir.appendingPathComponent("queue-\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }
}
