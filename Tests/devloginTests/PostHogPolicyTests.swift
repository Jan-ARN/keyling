import XCTest
@testable import devlogin

final class PostHogPolicyTests: XCTestCase {
    private let ph = ProxyProfile.posthog
    private var policy: SecretPolicy {
        var p = SecretPolicy(id: "posthog", requestedPath: "/x", binary: "/x", binarySHA256: "", envVar: "KEYLING_POSTHOG", windowSeconds: 0)
        p.mode = "proxy"
        p.profile = "posthog"
        p.upstream = "eu.posthog.com"
        p.projects = [1001, 1002]
        return p
    }

    private func check(_ method: String, _ path: String, body: String = "", host: String = "eu.posthog.com") -> PolicyDecision {
        var r = ProxyRequest(method: method, host: host, path: path, body: Array(body.utf8))
        if method == "POST", let canonical = try? PostHogPolicy.canonicalBody(r) { r.body = canonical }
        return ph.check(r, caller: .human, policy: policy)
    }

    private func allowed(_ d: PolicyDecision) -> Bool { if case .allow = d { return true } else { return false } }

    func testTicketsAndQueriesInTheNamedProjects() {
        for path in ["/api/projects/1001/conversations/tickets/", "/api/projects/1001/conversations/tickets",
                     "/api/projects/1001/conversations/tickets/0190a1b2-c3d4/"] {
            XCTAssertTrue(allowed(check("GET", path)), path)
        }
        let hogql = #"{"query":{"kind":"HogQLQuery","query":"SELECT 1"}}"#
        XCTAssertTrue(allowed(check("POST", "/api/projects/1001/query/", body: hogql)))
        XCTAssertTrue(allowed(check("POST", "/api/projects/1002/query/", body: hogql)), "any named project")
        XCTAssertTrue(allowed(check("POST", "/api/projects/1001/query", body: hogql)))
    }

    func testEverythingElseIsRefused() {
        let hogql = #"{"query":{"kind":"HogQLQuery","query":"SELECT 1"}}"#
        let refused: [(String, String, String)] = [
            ("GET", "/api/projects/999/conversations/tickets/", ""),
            ("GET", "/api/projects/1002/conversations/tickets/", ""),
            ("POST", "/api/projects/999/query/", hogql),
            ("GET", "/api/projects/1001/insights/", ""),
            ("GET", "/api/projects/1001/session_recordings/", ""),
            ("GET", "/api/projects/1001/persons/", ""),
            ("PATCH", "/api/projects/1001/conversations/tickets/1/", "{}"),
            ("DELETE", "/api/projects/1001/conversations/tickets/1/", ""),
            ("POST", "/api/projects/1001/conversations/tickets/", "{}"),
            ("GET", "/api/users/@me/", ""),
            ("GET", "/api/organizations/", ""),
            ("POST", "/api/projects/1001/query/", #"{"query":{"kind":"EventsQuery","select":["*"]}}"#),
            ("POST", "/api/projects/1001/query/", #"{"query":{"kind":"HogQLQuery"}}"#),
            ("POST", "/api/projects/1001/query/", "[]"),
            ("POST", "/api/projects/1001/query/sub", hogql),
        ]
        for (method, path, body) in refused {
            XCTAssertFalse(allowed(check(method, path, body: body)), "\(method) \(path) \(body)")
        }
        XCTAssertEqual(check("GET", "/api/projects/1001/conversations/tickets/", host: "us.posthog.com"), .unknownHost,
                       "the upstream is the record's, never another")
    }

    func testDuplicateKindIsReadAsForwarded() throws {
        // A body with two "kind" keys: the checked and the forwarded body are the same re-encoding.
        let raw = #"{"query":{"kind":"EventsQuery","kind":"HogQLQuery","query":"x"}}"#
        let canonical = try PostHogPolicy.canonicalBody(ProxyRequest(method: "POST", host: "eu.posthog.com", path: "/", body: Array(raw.utf8)))
        let decision = PostHogPolicy.hogql(canonical)
        let forwarded = try JSONSerialization.jsonObject(with: Data(canonical)) as? [String: Any]
        let kind = (forwarded?["query"] as? [String: Any])?["kind"] as? String
        XCTAssertEqual(decision == .allow(rule: "hogql"), kind == "HogQLQuery")
        XCTAssertThrowsError(try PostHogPolicy.canonicalBody(ProxyRequest(method: "GET", host: "eu.posthog.com", path: "/", body: [1])))
    }

    func testConfigureAndValue() throws {
        var p = policy
        XCTAssertThrowsError(try PostHogPolicy.configure(&p, ProfileOptions(profile: "posthog")), "projects must be named")
        try PostHogPolicy.configure(&p, ProfileOptions(profile: "posthog", projects: [1001]))
        XCTAssertEqual(p.upstream, "eu.posthog.com")
        XCTAssertEqual(p.projects, [1001])
        XCTAssertThrowsError(try PostHogPolicy.configure(&p, ProfileOptions(profile: "posthog", upstream: "evil.example.com", projects: [1001])))
        XCTAssertThrowsError(try PostHogPolicy.configure(&p, ProfileOptions(profile: "posthog", port: 1, projects: [1001])))
        XCTAssertThrowsError(try PostHogPolicy.normalizeValue("not-a-key"))
        XCTAssertNoThrow(try PostHogPolicy.normalizeValue("phx_" + String(repeating: "a", count: 40)))
        XCTAssertEqual(ph.authorization("phx_k"), "Bearer phx_k")
        XCTAssertEqual(ph.defaultTier, .b)
    }
}
