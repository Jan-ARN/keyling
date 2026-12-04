import AppKit
import SwiftUI

/// The whole visual system in one place, for dark and light, with one accent the user picks
/// (Settings, AccentChoice). Color has one meaning each:
/// - accent: Keyling itself, and a secret that is unlocked right now
/// - green / rose: DEV / PROD
/// - rose also: something needs you (an expiring token, a refused request, a Watch alert)
///
/// Every token is a dynamic colour: it resolves against the view's appearance and the stored
/// accent each time it is drawn. Values come from the design's tokens.mjs.
enum Theme {
    /// Accent as text, a symbol or a thin line.
    static var accent: Color { token(\.accentText) }
    /// The two stops of a filled accent surface (buttons, progress, the unlocked art's glow).
    static var accentFill: Color { token(\.accentFill) }
    static var accentDeep: Color { token(\.accentFill2) }
    /// Text on an accent fill, readable on both stops.
    static var onAccent: Color { token(\.onAccent) }

    static var background: Color { token(\.bg) }
    static var sidebar: Color { token(\.side) }
    static var surface: Color { token(\.surface) }
    static var surfaceRaised: Color { token(\.raised) }
    static var well: Color { token(\.well) }
    static var field: Color { token(\.field) }
    static var selection: Color { token(\.sel) }
    static var hover: Color { token(\.hover) }
    /// Hairlines: `stroke` between rows and around cards, `strokeStrong` for a control that needs an
    /// edge. Never coloured: state shows as a tinted fill (`Theme.tint`), not a coloured ring.
    static var stroke: Color { token(\.line) }
    static var strokeStrong: Color { token(\.line2) }
    /// The soft drop under a raised card: visible in light, nearly nothing in dark.
    static var shadow: Color { token(\.shadow) }

    /// A state colour as a quiet fill behind its own symbol or text (an unlocked tile, a warning chip).
    static func tint(_ color: Color) -> Color { color.opacity(0.15) }
    static var text: Color { token(\.text) }
    static var muted: Color { token(\.muted) }
    static var faint: Color { token(\.faint) }
    /// The resting colour of the keyhole art's lines.
    static var art: Color { token(\.art1) }

    static var dev: Color { token(\.dev) }
    static var prod: Color { token(\.prod) }
    static var warning: Color { token(\.bad) }
    /// Passed, or safe to remove: the same green as DEV, as in the design's tokens.
    static var ok: Color { token(\.dev) }
    /// Text on a filled DEV or PROD badge.
    static var onStatus: Color { token(\.onStatus) }

    static let cardRadius: CGFloat = 16
    static let labelWidth: CGFloat = 112
    static let titleFont = Font.system(size: 26, weight: .bold, design: .rounded)
    static let heroFont = Font.system(size: 30, weight: .heavy, design: .rounded)
    static let sectionFont = Font.system(size: 11, weight: .semibold, design: .monospaced)
    static let pageWidth: CGFloat = 700
    /// Tools have no list column, so their pages may use more of the window.
    static let widePageWidth: CGFloat = 860
    static let pagePadding: CGFloat = 32
    static let sectionSpacing: CGFloat = 22
    static let headerTile: CGFloat = 72

    private static func token(_ key: KeyPath<Palette, NSColor>) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            Palette.resolve(dark: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)[keyPath: key]
        })
    }
}

/// The resolved colours for one theme and accent.
struct Palette {
    let bg, side, surface, raised, well, field, sel, hover, line, line2: NSColor
    let text, muted, faint, art1, dev, prod, bad, onStatus, shadow: NSColor
    let accentFill, accentFill2, accentText, onAccent: NSColor

    static func resolve(dark: Bool, accent: AccentChoice = .current) -> Palette {
        let a = accent.stops(dark: dark)
        if dark {
            return Palette(bg: hex(0x0a0b0d), side: hex(0x0d0f12), surface: hex(0x121418), raised: hex(0x1a1d22),
                           well: hex(0x0e1013), field: hex(0x16191e), sel: hex(0x1d2128), hover: white(0.045),
                           line: white(0.05), line2: white(0.09),
                           text: hex(0xeceef1), muted: hex(0x9299a5), faint: hex(0x5d636d), art1: hex(0xd7dbe1),
                           dev: hex(0x4ade80), prod: hex(0xff5c84), bad: hex(0xff5c84), onStatus: hex(0x0a0b0d),
                           shadow: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.35),
                           accentFill: a.fill, accentFill2: a.fill2, accentText: a.text, onAccent: a.on)
        }
        return Palette(bg: hex(0xf6f7f8), side: hex(0xeef0f2), surface: hex(0xffffff), raised: hex(0xe7eaee),
                       well: hex(0xf2f4f6), field: hex(0xeef0f3), sel: hex(0xe2e6eb), hover: ink(0.045),
                       line: ink(0.06), line2: ink(0.11),
                       text: hex(0x0b0d10), muted: hex(0x565d69), faint: hex(0x9aa1ab), art1: hex(0x2a2f37),
                       dev: hex(0x0f6a35), prod: hex(0xb3134f), bad: hex(0xb3134f), onStatus: hex(0xffffff),
                       shadow: ink(0.07),
                       accentFill: a.fill, accentFill2: a.fill2, accentText: a.text, onAccent: a.on)
    }

    private static func white(_ alpha: CGFloat) -> NSColor { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha) }
    private static func ink(_ alpha: CGFloat) -> NSColor { NSColor(srgbRed: 10 / 255, green: 12 / 255, blue: 16 / 255, alpha: alpha) }
}

private func hex(_ value: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255,
            blue: CGFloat(value & 0xff) / 255, alpha: 1)
}

/// The accent the user picked in Settings. Stored in UserDefaults; Electric blue until they pick.
enum AccentChoice: String, CaseIterable, Identifiable {
    case blue, violet, ember

    static let key = "accent"
    var id: String { rawValue }

    var label: String {
        switch self {
        case .blue: "Electric blue"
        case .violet: "Ultraviolet"
        case .ember: "Ember"
        }
    }

    #if DEBUG
    /// Render tests pick an accent without writing the user's defaults.
    nonisolated(unsafe) static var override: AccentChoice?
    #endif

    static var current: AccentChoice {
        #if DEBUG
        if let override { return override }
        #endif
        return UserDefaults.standard.string(forKey: key).flatMap(AccentChoice.init) ?? .blue
    }

    func stops(dark: Bool) -> (fill: NSColor, fill2: NSColor, text: NSColor, on: NSColor) {
        switch (self, dark) {
        case (.blue, true): (hex(0x3d8bff), hex(0x5fb0ff), hex(0x6eaaff), hex(0x04101f))
        case (.blue, false): (hex(0x1d5cf0), hex(0x1a46c8), hex(0x1746c4), hex(0xffffff))
        case (.violet, true): (hex(0x9a7bff), hex(0xc58cff), hex(0xb39cff), hex(0x0f0726))
        case (.violet, false): (hex(0x6a3cf0), hex(0x8a35e6), hex(0x5a2ee0), hex(0xffffff))
        case (.ember, true): (hex(0xffb21f), hex(0xff6a1a), hex(0xffaa3d), hex(0x1a0b00))
        case (.ember, false): (hex(0xf0a400), hex(0xec5f12), hex(0xa44500), hex(0x1a0b00))
        }
    }
}

/// Light, dark, or whatever macOS is set to. Dark until the user picks, as before light existed.
enum AppearanceChoice: String, CaseIterable, Identifiable {
    case system, light, dark

    static let key = "appearance"
    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: "Auto"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// The mascot's and app icon's colors, as CGColors for the pixel renderer (PixelArt.swift).
enum MascotColors {
    /// Tile behind the mascot: a warm amber, darker than the key's own gold so the key still reads.
    static let tileTop = hex(0xf29a1e)
    static let tileBottom = hex(0xc4620a)
    /// The app icon's black body and the amber glow behind the mascot.
    static let iconTop = hex(0x26211b)
    static let iconBottom = hex(0x050505)
    static let glow = hex(0xffb020)
    /// The z's of a sleeping Keyling: its own outline colour.
    static let snooze = hex(0x2a1a0e)

    private static func hex(_ value: UInt32) -> CGColor {
        CGColor(srgbRed: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255,
                blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }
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

/// The main action on a page: a filled accent capsule.
struct AccentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background {
                Capsule().fill(LinearGradient(colors: [Theme.accentFill, Theme.accentDeep], startPoint: .top, endPoint: .bottom))
            }
            // A light along the top only: a full ring drew grey slivers at both ends that read as a clipped edge.
            .overlay {
                Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.3), .clear], startPoint: .top, endPoint: .center), lineWidth: 0.5)
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == AccentButtonStyle {
    static var accent: AccentButtonStyle { AccentButtonStyle() }
}

/// A secondary action: a quiet capsule. With a tint, the tint washes the fill and colours the label.
struct SoftButtonStyle: ButtonStyle {
    var tint: Color?

    func makeBody(configuration: Configuration) -> some View {
        SoftButtonBody(configuration: configuration, tint: tint)
    }
}

private struct SoftButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let tint: Color?
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(tint ?? Theme.text)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background {
                Capsule().fill(tint.map { $0.opacity(hovering ? 0.22 : 0.15) } ?? (hovering ? Theme.surfaceRaised : Theme.selection))
            }
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onHover { hovering = $0 }
    }
}

extension ButtonStyle where Self == SoftButtonStyle {
    static var soft: SoftButtonStyle { SoftButtonStyle(tint: nil) }
    static func soft(_ tint: Color) -> SoftButtonStyle { SoftButtonStyle(tint: tint) }
}

/// "1 secret", "3 secrets".
enum Plural {
    static func count(_ n: Int, _ singular: String, _ plural: String? = nil) -> String {
        "\(n) \(n == 1 ? singular : plural ?? singular + "s")"
    }
}
