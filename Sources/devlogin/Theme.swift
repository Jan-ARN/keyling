import SwiftUI

/// The whole visual system in one place: warm black surfaces and one amber accent, the gold of the
/// pixel mascot. Color has one meaning each:
/// - amber: Keyling itself, and a secret that is unlocked right now
/// - green / red: DEV / PROD, nothing else
/// - coral: something needs you (an expiring token, a refused request)
enum Theme {
    static let accent = Color(red: 1.0, green: 0.71, blue: 0.17)
    static let accentDeep = Color(red: 0.96, green: 0.52, blue: 0.09)
    /// Text on an amber fill.
    static let onAccent = Color(red: 0.11, green: 0.07, blue: 0.01)

    static let background = Color(red: 0.045, green: 0.04, blue: 0.035)
    static let surface = Color(red: 0.095, green: 0.088, blue: 0.075)
    static let surfaceRaised = Color(red: 0.13, green: 0.12, blue: 0.10)
    static let stroke = Color.white.opacity(0.08)

    static let dev = Color(red: 0.36, green: 0.84, blue: 0.47)
    static let prod = Color(red: 0.98, green: 0.30, blue: 0.27)
    static let warning = Color(red: 1.0, green: 0.45, blue: 0.42)

    static let cardRadius: CGFloat = 16
    static let labelWidth: CGFloat = 112
    static let titleFont = Font.system(size: 26, weight: .bold, design: .rounded)
    static let heroFont = Font.system(size: 30, weight: .heavy, design: .rounded)
    static let sectionFont = Font.system(size: 11, weight: .semibold, design: .monospaced)
    static let pageWidth: CGFloat = 700
    static let pagePadding: CGFloat = 32
    static let sectionSpacing: CGFloat = 22
    static let headerTile: CGFloat = 72
}

extension AccountEnvironment {
    var tint: Color {
        switch self {
        case .dev: Theme.dev
        case .prod: Theme.prod
        }
    }

    var label: String {
        switch self {
        case .dev: "Dev"
        case .prod: "Prod"
        }
    }
}

/// The main action on a page: amber capsule with dark text (white on amber is hard to read).
struct AmberButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background {
                Capsule().fill(LinearGradient(colors: [Theme.accent, Theme.accentDeep], startPoint: .top, endPoint: .bottom))
            }
            .overlay { Capsule().strokeBorder(.white.opacity(0.25), lineWidth: 0.5) }
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == AmberButtonStyle {
    static var amber: AmberButtonStyle { AmberButtonStyle() }
}

/// "1 secret", "3 secrets".
enum Plural {
    static func count(_ n: Int, _ singular: String, _ plural: String? = nil) -> String {
        "\(n) \(n == 1 ? singular : plural ?? singular + "s")"
    }
}
