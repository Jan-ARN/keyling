import Foundation

/// Who started the program a proxy session belongs to. A guardrail against agent misuse, not a
/// boundary against malware: anything started outside Claude Code counts as human.
enum CallerClass: String, Codable {
    case human
    case claudeCode = "claude-code"
}

enum PolicyDecision: Equatable {
    case allow(rule: String)
    /// Allowed after a Touch ID confirmation for this one request. `detail` is the target the
    /// prompt names when the path alone doesn't say what is approved (a GraphQL PR node id).
    case stepUp(rule: String, detail: String? = nil)
    case deny(rule: String, message: String)
    case unknownHost
}

/// One request as the policy sees it: lowercased host, method, and the path without the query.
struct ProxyRequest {
    var method: String
    var host: String
    var path: String
    var body: [UInt8]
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

    /// Rules Jan adds with `devlogin policy allow`: one write method and a path of literal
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

    static func split(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
    }

    func matches(method: String, segments path: [String]) -> Bool {
        guard methods.contains("*") || methods.contains(method) else { return false }
        guard prefix ? path.count >= segments.count : path.count == segments.count else { return false }
        return zip(segments, path).allSatisfy { pattern, segment in
            switch pattern {
            case "*": !segment.isEmpty
            case "{n}": !segment.isEmpty && segment.allSatisfy(\.isASCIIDigitCharacter)
            default: pattern == segment
            }
        }
    }
}

/// A service DevLogin proxies for one program: where it may connect, how the real credential is
/// added, and what it may do. gh is the first; myapi, PostHog and dev-server tokens follow the
/// same shape later.
struct ProxyProfile {
    let name: String
    let socketName: String
    /// Hosts that get the real credential.
    let injectHosts: Set<String>
    /// Hosts reached without any credential, GET and HEAD only (downloads).
    let passHosts: Set<String>
    /// Whole-name regexes for download hosts that come in numbered families (anchored here, so
    /// a lookalike that only starts or ends the same way never matches).
    var passHostPatterns: [String] = []
    /// The Authorization value, with %s for the secret.
    let authFormat: String
    let decide: (ProxyRequest, CallerClass, [RoutePattern]) -> PolicyDecision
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

    func authorization(_ secret: String) -> String { authFormat.replacingOccurrences(of: "%s", with: secret) }

    func isPassHost(_ host: String) -> Bool {
        let host = host.lowercased()
        return passHosts.contains(host)
            || passHostPatterns.contains { host.range(of: "^(?:\($0))$", options: .regularExpression) != nil }
    }

    func check(_ request: ProxyRequest, caller: CallerClass, extraAllow: [RoutePattern] = []) -> PolicyDecision {
        if isPassHost(request.host) {
            return ["GET", "HEAD"].contains(request.method)
                ? .allow(rule: "pass-host") : .deny(rule: "pass-host-read-only", message: "only downloads from \(request.host)")
        }
        guard injectHosts.contains(request.host) else { return .unknownHost }
        return decide(request, caller, extraAllow)
    }

    static func named(_ name: String) -> ProxyProfile? {
        name == "github" ? .github : nil
    }
}

extension Character {
    var isASCIIDigitCharacter: Bool { ("0"..."9").contains(self) }
}
