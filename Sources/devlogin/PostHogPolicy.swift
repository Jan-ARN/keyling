import Foundation

/// What my-bot may ask PostHog with Jan's personal API key: support tickets of the first
/// project it names, and HogQL queries in the projects it names. Everything
/// else is refused, so the key can't read recordings, persons or feature flags, or change anything.
enum PostHogPolicy {
    static let bodyCap = 256 * 1024
    /// the first PostHog project. A second project may be queried too (1002),
    /// which Jan adds with `--projects 1001,1002`.
    static let defaultProjects = [1001]
    static let hosts: Set = ["eu.posthog.com", "us.posthog.com"]

    static func decide(_ r: ProxyRequest, _ context: PolicyContext) -> PolicyDecision {
        let projects = (context.policy?.projects ?? defaultProjects).map(String.init)
        var segs = RoutePattern.split(r.path.lowercased())
        if segs.last == "" { segs.removeLast() }
        let denied = PolicyDecision.deny(rule: "not-allowed", message: "blocked by Keyling: \(r.method) \(r.path) is not something PostHog is used for here")
        guard segs.count >= 4, segs[0] == "api", segs[1] == "projects", projects.contains(segs[2]) else {
            return .deny(rule: "project", message: "blocked by Keyling: only project \(projects.joined(separator: ", ")) and only tickets and queries")
        }
        if ["GET", "HEAD"].contains(r.method), segs[2] == projects.first, segs.count >= 5, segs[3] == "conversations", segs[4] == "tickets" {
            return .allow(rule: "tickets-read")
        }
        if r.method == "POST", segs.count == 4, segs[3] == "query" { return hogql(r.body) }
        return denied
    }

    /// Only `{"query": {"kind": "HogQLQuery", …}}`: a query that reads events. The body checked
    /// is the re-encoded one that is forwarded.
    static func hogql(_ body: [UInt8]) -> PolicyDecision {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(body))) as? [String: Any],
              let query = object["query"] as? [String: Any], query["kind"] as? String == "HogQLQuery", query["query"] is String
        else { return .deny(rule: "query-kind", message: "blocked by Keyling: only HogQLQuery queries") }
        return .allow(rule: "hogql")
    }

    /// POST bodies are one JSON object, re-encoded, so PostHog reads the `kind` that was checked.
    static func canonicalBody(_ r: ProxyRequest) throws -> [UInt8] {
        guard r.method == "POST" else {
            guard r.body.isEmpty else { throw CLIError("a body on \(r.method)") }
            return r.body
        }
        guard let object = try JSONSerialization.jsonObject(with: Data(r.body)) as? [String: Any] else {
            throw CLIError("body must be one JSON object")
        }
        return Array(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
    }

    static func configure(_ policy: inout SecretPolicy, _ options: ProfileOptions) throws {
        let host = (options.upstream ?? "eu.posthog.com").lowercased()
        guard hosts.contains(host) else { throw CLIError("--upstream must be one of \(hosts.sorted().joined(separator: ", "))") }
        policy.upstream = host
        let projects = options.projects ?? defaultProjects
        guard !projects.isEmpty, projects.count <= 5 else { throw CLIError("--projects takes one to five project numbers") }
        policy.projects = projects
        guard options.environment == nil, options.port == nil, options.originPort == nil else {
            throw CLIError("posthog takes --upstream, --projects and --tier only")
        }
    }

    static func normalizeValue(_ value: String) throws -> String {
        guard value.range(of: "^phx_[A-Za-z0-9]{20,120}$", options: .regularExpression) != nil else {
            throw CLIError("a PostHog personal API key starts with phx_")
        }
        return value
    }
}

extension ProxyProfile {
    static let posthog = ProxyProfile(
        name: "posthog",
        transport: .unix("posthog.sock"),
        upstream: { $0?.upstream },
        capabilityFormat: "Bearer %s",
        injection: .header("Bearer %s"),
        decide: PostHogPolicy.decide,
        bodyCap: { _, _ in PostHogPolicy.bodyCap },
        canonicalBody: PostHogPolicy.canonicalBody,
        defaultTier: .b,
        defaultEnvVar: "KEYLING_POSTHOG",
        subject: "PostHog",
        configure: PostHogPolicy.configure,
        normalizeValue: PostHogPolicy.normalizeValue)
}
