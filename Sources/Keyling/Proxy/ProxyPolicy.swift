import Foundation

/// Who started the program a proxy session belongs to. A guardrail against agent misuse, not a
/// boundary against malware: anything started outside Claude Code counts as human.
enum CallerClass: String, Codable {
    case human
    case claudeCode = "claude-code"
    /// No proof of a person at a terminal: an orphan, a sandboxed process, a launchd job.
    case unknown
}

enum PolicyDecision: Equatable {
    case allow(rule: String)
    /// Allowed after a Touch ID confirmation for this one request. `detail` is the target the
    /// prompt names when the path alone doesn't say what is approved (a GraphQL PR node id).
    case stepUp(rule: String, detail: String? = nil)
    case deny(rule: String, message: String)
    case unknownHost
}

/// Where an allowed write goes, for "the first write to a repo in a grant asks once".
enum WriteTarget: Equatable {
    /// A read, or a profile that has no repos.
    case none
    /// "owner/repo", lower case.
    case repos(Set<String>)
    /// GraphQL node ids; GitHub names their repos.
    case nodes(Set<String>)
    /// A write Keyling can't place in a repo: it asks every time, with this text as the prompt's words.
    case unknown(String)
}

/// One request as the policy sees it: lowercased host, method, and the path without the query.
struct ProxyRequest {
    var method: String
    var host: String
    var path: String
    var body: [UInt8]
    var query: String? = nil
}

/// `METHOD /path/pattern`: `*` is one path segment, `{n}` one numeric segment, and a trailing
/// `/**` makes the rule cover everything below the path too. Methods are `|`-separated or `*`.
struct RoutePattern: Equatable {
    let methods: Set<String>
    let segments: [String]
    let prefix: Bool

    init(_ spec: String) {
        let parts = spec.split(separator: " ", maxSplits: 1).map(String.init)
        methods = Set(parts[0].split(separator: "|").map { $0.uppercased() })
        var segments = parts.count > 1 ? Self.split(parts[1].lowercased()) : []
        prefix = segments.last == "**"
        if prefix { segments.removeLast() }
        self.segments = segments
    }

    /// Rules the user adds with `keyling policy allow`: one write method and a path of literal
    /// segments and `*`. No `**`: an extra rule names exactly one endpoint shape.
    static func parseExtra(_ spec: String) throws -> RoutePattern {
        let parts = spec.split(separator: " ")
        guard parts.count == 2, ["POST", "PUT", "PATCH", "DELETE"].contains(String(parts[0])),
              parts[1].hasPrefix("/"),
              parts[1].dropFirst().split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ seg in
                  !seg.isEmpty && (seg == "*" || seg.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) })
              })
        else { throw CLIError("a rule looks like 'POST /repos/*/*/issues' (one write method, literal segments or *)") }
        return RoutePattern(spec)
    }

    /// Segments after the leading `/`. One trailing `/` is dropped: servers route `/api/users/`
    /// like `/api/users`, so the policy must see them alike.
    static func split(_ path: String) -> [String] {
        var segs = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        if segs.count > 1, segs.last == "" { segs.removeLast() }
        return segs
    }

    func matches(method: String, segments path: [String]) -> Bool {
        guard methods.contains("*") || methods.contains(method) else { return false }
        guard prefix ? path.count >= segments.count : path.count == segments.count else { return false }
        return zip(segments, path).allSatisfy { pattern, segment in
            switch pattern {
            case "*": !segment.isEmpty
            case "{n}": !segment.isEmpty && segment.allSatisfy(\.isASCIIDigit)
            default: pattern == segment
            }
        }
    }
}

/// How much one Touch ID buys, per profile. Sealed in the policy, so changing it needs Touch ID.
enum Tier: String, Codable, CaseIterable {
    /// Idle window (15 min by default), at most 8 h, closes on screen lock, sleep and logout. gh.
    case a = "A"
    /// One prompt per 8 h. Survives screen lock; closes on sleep and logout. PostHog.
    case b = "B"
    /// No prompt. The value is still sealed, so only Keyling's agent uses it, and only for a session
    /// it checked (Discord webhooks).
    case c = "C"

    static let longWindow: TimeInterval = 8 * 3600
}

/// What a policy may know about the caller and the record it serves.
struct PolicyContext {
    var caller: CallerClass
    var extraAllow: [RoutePattern] = []
    var policy: SecretPolicy? = nil
}

/// How the real credential reaches the upstream.
enum Injection: Equatable {
    /// An Authorization header; `%s` is the secret (`token %s`, `Bearer %s`, or `%s` for a stored
    /// value that already says `Bearer …`).
    case header(String)
    /// The secret is part of the upstream path (Discord webhooks); no header is added.
    case pathSecret
}

/// Where a profile listens: a socket in the support folder, or one loopback TCP port per record.
enum Transport: Equatable {
    case unix(String)
    case tcp
}

/// What `keyling secret add --profile …` was given beyond id, program and value.
struct ProfileOptions {
    var profile: String
    var upstream: String?
    var environment: String?
    var tier: Tier?
    var port: Int?
    var originPort: Int?
    var projects: [Int]?
}

/// A service Keyling proxies for one program: where it may connect, how the real credential is
/// added, and what it may do.
struct ProxyProfile {
    let name: String
    let transport: Transport
    /// gh only: hosts that get the real credential, chosen by the request's Host. Profiles with a
    /// fixed upstream leave this empty and never route by Host.
    var injectHosts: Set<String> = []
    /// Hosts reached without any credential, GET and HEAD only (downloads).
    var passHosts: Set<String> = []
    /// Whole-name regexes for download hosts that come in numbered families (anchored here, so
    /// a lookalike that only starts or ends the same way never matches).
    var passHostPatterns: [String] = []
    /// The one upstream host for a record (from its sealed policy), or nil to route by Host
    /// among `injectHosts` and `passHosts` (gh).
    var upstream: (SecretPolicy?) -> String? = { _ in nil }
    /// The Authorization value the client must send, `%s` for the capability. nil: the client
    /// holds no capability (a browser behind a dev server) and the peer check alone decides.
    var capabilityFormat: String? = "token %s"
    /// Requests that may come without the capability (still from a checked session); they go
    /// upstream without any credential (a CLI that fetches its API spec unauthenticated).
    var publicRead: (_ method: String, _ path: String) -> Bool = { _, _ in false }
    var injection: Injection = .header("token %s")
    let decide: (ProxyRequest, PolicyContext) -> PolicyDecision
    /// Largest body accepted for a host and path.
    let bodyCap: (_ host: String, _ path: String) -> Int
    /// The exact body to check and forward (e.g. re-encoded JSON). Throws to refuse.
    let canonicalBody: (ProxyRequest) throws -> [UInt8]
    /// Step-up rules whose confirmation also pays for one follow-up request in the same session,
    /// and the requests that count as that follow-up (checked before the policy).
    var grantsFollowUp: Set<String> = []
    var isFollowUp: (ProxyRequest) -> Bool = { _ in false }
    /// Why an extra rule could never take effect (a hard deny covers it), or nil.
    var shadowsExtra: (RoutePattern) -> String? = { _ in nil }
    var writeTarget: (ProxyRequest) -> WriteTarget = { _ in .none }
    /// A refusal for the client's request head before anything else (the browser-origin guard), or nil.
    var admit: (HTTPRequestHead, SecretPolicy) -> String? = { _, _ in nil }
    /// The target sent upstream: the client's, or one with the secret in it (Discord).
    var upstreamTarget: (HTTPRequestHead, String) throws -> String = { head, _ in head.target }
    var defaultTier: Tier = .a
    var defaultEnvVar: String = "GH_TOKEN"
    /// What a Touch ID prompt calls the secret ("GitHub").
    var subject: String
    /// Validates and fills the sealed policy fields for `secret add --profile`.
    var configure: (inout SecretPolicy, ProfileOptions) throws -> Void = { _, _ in }
    /// The value as it is sealed (Discord's named webhooks become one JSON object).
    var normalizeValue: (String) throws -> String = { $0 }
    /// The names of the values in a normalized value that holds several, kept in the policy.
    var valueNames: (String) -> [String]? = { _ in nil }
    /// Why `keyling exec` refuses these program arguments, or nil (gh has GhArgs instead).
    var refuseArgs: ([String]) -> String? = { _ in nil }
    /// What `keyling exec` puts in the program's environment for this profile's session. By
    /// default the capability in the secret's variable.
    var execEnvironment: (ExecEnv.Grant) -> [String: String] = { [$0.policy.envVar: $0.capability] }
    /// Variables of the caller's own, by prefix, that `keyling exec` drops so they can't point the
    /// program at another host or key (`ACME_`).
    var droppedEnvPrefixes: [String] = []
    /// For profiles whose rules differ between prod and dev: what each one allows, in words. Nil:
    /// the profile has one set of rules and no environment.
    var environmentNote: ((AccountEnvironment) -> String)? = nil
    /// The profile's lines in `keyling secret add --profile` help: its options and what goes on stdin.
    var usage: String = ""

    var socketName: String? {
        if case .unix(let name) = transport { return name }
        return nil
    }

    var isTCP: Bool { transport == .tcp }

    func authorization(_ secret: String) -> String? {
        guard case .header(let format) = injection else { return nil }
        return format.replacingOccurrences(of: "%s", with: secret)
    }

    func isPassHost(_ host: String) -> Bool {
        let host = host.lowercased()
        return passHosts.contains(host)
            || passHostPatterns.contains { host.range(of: "^(?:\($0))$", options: .regularExpression) != nil }
    }

    func check(_ request: ProxyRequest, caller: CallerClass, extraAllow: [RoutePattern] = [],
               policy: SecretPolicy? = nil) -> PolicyDecision {
        let context = PolicyContext(caller: caller, extraAllow: extraAllow, policy: policy)
        if let fixed = upstream(policy) {
            return request.host == fixed ? decide(request, context) : .unknownHost
        }
        if isPassHost(request.host) {
            return ["GET", "HEAD"].contains(request.method)
                ? .allow(rule: "pass-host") : .deny(rule: "pass-host-read-only", message: "only downloads from \(request.host)")
        }
        guard injectHosts.contains(request.host) else { return .unknownHost }
        return decide(request, context)
    }

    static let all: [ProxyProfile] = [.github, .posthog, .discord] + AddOns.profiles

    static func named(_ name: String) -> ProxyProfile? {
        all.first { $0.name == name }
    }

    /// The profiles `secret add --profile` takes (gh keeps its own path).
    static var addable: [String] { all.map(\.name).filter { $0 != github.name } }
}

enum ProxyBody {
    /// A body that is one JSON object, re-encoded with sorted keys, so the upstream reads the
    /// fields that were checked (a duplicate key can't say one thing to the check and another to
    /// the server). nil when the body is valid JSON but not an object.
    static func reencodedObject(_ body: [UInt8]) throws -> [UInt8]? {
        guard let object = try JSONSerialization.jsonObject(with: Data(body)) as? [String: Any] else { return nil }
        return Array(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
    }
}
