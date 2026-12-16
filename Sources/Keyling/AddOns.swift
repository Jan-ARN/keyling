import SwiftUI

/// What a private add-on plugs into Keyling. The public build has none: an add-on replaces this
/// file and adds its own files next to it, so the shared files never change.
///
/// Add-ons are compiled in on purpose. Proxy rules and the keychain readers Watch trusts must not
/// come from a file an agent could write.
enum AddOns {
    /// Proxy profiles besides gh, PostHog and Discord.
    static let profiles: [ProxyProfile] = []
    /// Pages in the Tools space. With none, the space is hidden.
    static let tools: [Tool] = []
    /// Cards on Home, before Logins. Each gets the action that opens a tool.
    static let homeCards: [@MainActor (_ onTool: @escaping (Tool) -> Void) -> AnyView] = []
    /// Watch rules for programs that read their own keychain items, so that is no alert.
    static func watchRules(home: String) -> [WatchRule] { [] }
    /// Keychain item names, by prefix, that Watch treats as worth a stealer's while.
    static let guardedKeychainPrefixes: [String] = []

    /// Brand marks for secret and login tiles, besides the built-in ones.
    static let brandIcons: [BrandIcon.Brand] = []

    /// Runs once when the app starts.
    @MainActor static func start() {}
}
