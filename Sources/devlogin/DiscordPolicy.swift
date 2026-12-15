import Foundation

/// Discord webhooks, one per named event. A webhook URL is its own credential, so the program
/// never sees one: it posts to `/hook/<event>` on discord.sock, and Keyling sends the post to
/// `/api/webhooks/{id}/{token}` from the sealed value. Tier C: no Touch ID, still only through a
/// session the agent checked.
enum DiscordPolicy {
    static let host = "discord.com"
    static let bodyCap = 64 * 1024
    static let maxHooks = 32
    private static let urlPattern = #"^https://(?:(?:canary|ptb)\.)?discord(?:app)?\.com/api/webhooks/([0-9]{5,25})/([A-Za-z0-9_-]{20,100})$"#
    static let pairPattern = #"^[0-9]{5,25}/[A-Za-z0-9_-]{20,100}$"#
    private static let namePattern = #"^[A-Za-z][A-Za-z0-9_-]{0,39}$"#

    static func decide(_ r: ProxyRequest, _ context: PolicyContext) -> PolicyDecision {
        guard r.method == "POST" else {
            return .deny(rule: "method", message: "blocked by Keyling: webhooks only take POST")
        }
        let segs = RoutePattern.split(r.path)
        guard segs.count == 2, segs[0] == "hook", let names = context.policy?.valueNames, names.contains(segs[1]) else {
            return .deny(rule: "no-such-hook", message: "blocked by Keyling: post to /hook/<event> for an event that has a webhook")
        }
        guard r.query == nil || r.query == "wait=true" else {
            return .deny(rule: "query", message: "blocked by Keyling: ?wait=true is the only query")
        }
        return .allow(rule: "hook:\(segs[1])")
    }

    /// One JSON object, re-encoded.
    static func canonicalBody(_ r: ProxyRequest) throws -> [UInt8] {
        guard r.method == "POST" else { return r.body }
        guard let object = try JSONSerialization.jsonObject(with: Data(r.body)) as? [String: Any] else {
            throw CLIError("body must be one JSON object")
        }
        return Array(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
    }

    /// `/hook/<event>` becomes the webhook's own path; the event was checked by the policy.
    static func upstreamTarget(_ head: HTTPRequestHead, _ secret: String) throws -> String {
        let segs = RoutePattern.split(head.path)
        guard segs.count == 2, let hooks = try? JSONSerialization.jsonObject(with: Data(secret.utf8)) as? [String: String],
              let pair = hooks[segs[1]], pair.range(of: pairPattern, options: .regularExpression) != nil
        else { throw CLIError("no webhook for that event") }
        return "/api/webhooks/\(pair)" + (head.query == "wait=true" ? "?wait=true" : "")
    }

    /// `{"event": "https://discord.com/api/webhooks/…"}` from stdin becomes
    /// `{"event": "<id>/<token>"}`: only the parts Keyling needs, and only Discord's own host.
    static func normalizeValue(_ value: String) throws -> String {
        guard let object = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any], !object.isEmpty else {
            throw CLIError(#"give the webhooks as one JSON object: {"agentStuck": "https://discord.com/api/webhooks/…", …}"#)
        }
        guard object.count <= maxHooks else { throw CLIError("at most \(maxHooks) webhooks") }
        var hooks: [String: String] = [:]
        for (name, raw) in object {
            guard name.range(of: namePattern, options: .regularExpression) != nil else {
                throw CLIError("\(PromptText.quoted(name, cap: 40)) is not an event name (letters, digits, - and _)")
            }
            guard let url = raw as? String else { throw CLIError("the webhook for \(name) must be a URL") }
            if url.range(of: pairPattern, options: .regularExpression) != nil {
                hooks[name] = url
                continue
            }
            guard let match = url.range(of: urlPattern, options: .regularExpression), match == url.startIndex..<url.endIndex else {
                // Never echo the value: it is the credential.
                throw CLIError("the value for \(name) is not a Discord webhook URL (https://discord.com/api/webhooks/…)")
            }
            let parts = url.split(separator: "/")
            hooks[name] = "\(parts[parts.count - 2])/\(parts[parts.count - 1])"
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: hooks, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }

    static func names(_ normalized: String) -> [String]? {
        ((try? JSONSerialization.jsonObject(with: Data(normalized.utf8))) as? [String: Any]).map { $0.keys.sorted() }
    }

    static func configure(_ policy: inout SecretPolicy, _ options: ProfileOptions) throws {
        guard options.upstream == nil, options.environment == nil, options.port == nil, options.originPort == nil, options.projects == nil else {
            throw CLIError("discord takes --tier only (the host is always discord.com)")
        }
        policy.upstream = host
    }
}

extension ProxyProfile {
    static let discord = ProxyProfile(
        name: "discord",
        transport: .unix("discord.sock"),
        upstream: { _ in DiscordPolicy.host },
        capabilityFormat: "Bearer %s",
        injection: .pathSecret,
        decide: DiscordPolicy.decide,
        bodyCap: { _, _ in DiscordPolicy.bodyCap },
        canonicalBody: DiscordPolicy.canonicalBody,
        upstreamTarget: DiscordPolicy.upstreamTarget,
        defaultTier: .c,
        defaultEnvVar: "KEYLING_DISCORD",
        subject: "Discord webhooks",
        configure: DiscordPolicy.configure,
        normalizeValue: DiscordPolicy.normalizeValue,
        valueNames: DiscordPolicy.names,
        usage: #"webhooks on stdin as JSON {"agentDone": "https://discord.com/api/webhooks/…", …}"#)
}
