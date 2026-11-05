import Foundation

enum AccountEnvironment: String, Codable, CaseIterable, Identifiable {
    case dev, staging, prod, other
    var id: String { rawValue }
}

/// Where a login can be used. Workspaces are shared, so most logins work on both.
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
    var environment: AccountEnvironment = .dev
    var role = ""
    var description = ""
    var server = ""
    var platform: LoginPlatform = .both
    var agentAllowed = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        environment = try c.decodeIfPresent(AccountEnvironment.self, forKey: .environment) ?? .other
        role = try c.decodeIfPresent(String.self, forKey: .role) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        server = try c.decodeIfPresent(String.self, forKey: .server) ?? ""
        platform = try c.decodeIfPresent(LoginPlatform.self, forKey: .platform) ?? .both
        agentAllowed = try c.decodeIfPresent(Bool.self, forKey: .agentAllowed) ?? false
    }
}

struct Account: Identifiable, Equatable {
    /// Short slug used on the command line, e.g. `devlogin fill dev-owner password …`.
    var id: String
    var name: String
    var meta: AccountMeta
}

func slugify(_ s: String) -> String {
    let parts = s.lowercased().split { !($0.isLetter || $0.isNumber) || !$0.isASCII }
    return parts.joined(separator: "-")
}
