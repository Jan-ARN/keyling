import Foundation

/// Where a login lives: Dev or Prod. Older builds also offered "staging" and "other"; those
/// still decode (see AccountMeta.legacyEnvironment) but can no longer be chosen.
enum AccountEnvironment: String, Codable, CaseIterable, Identifiable {
    case dev, prod
    var id: String { rawValue }
}

/// Where a login can be used. Many apps share one backend, so most logins work on both.
enum LoginPlatform: String, Codable, CaseIterable, Identifiable {
    case both, web, mobile
    var id: String { rawValue }

    var label: String {
        switch self {
        case .both: "Web & Mobile"
        case .web: "Web only"
        case .mobile: "Mobile only"
        }
    }

    func allows(target: String) -> Bool {
        switch self {
        case .both: true
        case .web: target == "web"
        case .mobile: target == "ios" || target == "android"
        }
    }
}

/// Everything about a login except the password. Stored as JSON in the keychain item's
/// generic attribute, so listing accounts never touches the secret.
struct AccountMeta: Codable, Equatable {
    var email = ""
    /// Choosing an environment drops a legacy value, so it is only kept until the user edits it.
    var environment: AccountEnvironment = .dev { didSet { legacyEnvironment = nil } }
    /// A stored "staging", "other" (or anything else unknown) from an older build. Shown and used
    /// as Dev, and written back unchanged on save until the user picks Dev or Prod, so nothing is lost.
    private(set) var legacyEnvironment: String?
    var role = ""
    var description = ""
    /// Hosts this login works on, e.g. the web UI and the API the mobile app talks to. Web fill
    /// types only into a page on one of them (or a subdomain).
    var servers: [String] = []
    var platform: LoginPlatform = .both
    var agentAllowed = true
    /// A BrandIcons slug for the login's tile; nil shows its first letter. Only the app shows it:
    /// `keyling list` and every other CLI output leave it out.
    var icon: String?

    private enum CodingKeys: String, CodingKey {
        case email, environment, role, description, server, servers, platform, agentAllowed, icon
    }

    /// Trimmed, without empties or repeats (ignoring case), in the order given.
    static func cleanServers(_ list: [String]) -> [String] {
        var seen = Set<String>()
        return list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// Splits typed or pasted text into servers: commas, spaces and new lines separate them.
    static func splitServers(_ text: String) -> [String] {
        cleanServers(text.split { $0 == "," || $0.isWhitespace }.map(String.init))
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        let rawEnvironment = try c.decodeIfPresent(String.self, forKey: .environment)
        environment = rawEnvironment.flatMap(AccountEnvironment.init(rawValue:)) ?? .dev
        // Observers don't run in a type's own init, so this survives the assignment above.
        legacyEnvironment = rawEnvironment.flatMap { AccountEnvironment(rawValue: $0) == nil ? $0 : nil }
        role = try c.decodeIfPresent(String.self, forKey: .role) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        // Older builds stored one `server`.
        if let list = try c.decodeIfPresent([String].self, forKey: .servers) {
            servers = Self.cleanServers(list)
        } else {
            servers = Self.cleanServers([try c.decodeIfPresent(String.self, forKey: .server) ?? ""])
        }
        platform = try c.decodeIfPresent(LoginPlatform.self, forKey: .platform) ?? .both
        agentAllowed = try c.decodeIfPresent(Bool.self, forKey: .agentAllowed) ?? false
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(email, forKey: .email)
        try c.encode(legacyEnvironment ?? environment.rawValue, forKey: .environment)
        try c.encode(role, forKey: .role)
        try c.encode(description, forKey: .description)
        try c.encode(servers, forKey: .servers)
        try c.encode(servers.first ?? "", forKey: .server) // for an older build reading it back
        try c.encode(platform, forKey: .platform)
        try c.encode(agentAllowed, forKey: .agentAllowed)
        try c.encodeIfPresent(icon, forKey: .icon)
    }
}

struct Account: Identifiable, Equatable {
    /// Short slug used on the command line, e.g. `keyling fill dev-owner password …`.
    var id: String
    var name: String
    var meta: AccountMeta
}

func slugify(_ s: String) -> String {
    let parts = s.lowercased().split { !($0.isLetter || $0.isNumber) || !$0.isASCII }
    return parts.joined(separator: "-")
}
