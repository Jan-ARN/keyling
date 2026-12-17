import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import SwiftUI

/// The chrome the delete guard and the Touch ID panel share: the living field fills the whole panel,
/// the keyhole sits in a band at the top, and the content sits below on a veil. Sizes, colours and
/// timings are the approved mockup's (4c, popups in the living field), in points for its CSS pixels.
/// The panels are always dark, as in the mockup.
enum FieldPopupStyle {
    static let radius: CGFloat = 18
    static let line = Color.white.opacity(0.07)
    static let line2 = Color.white.opacity(0.12)
    static let glass = Color(red: 18 / 255, green: 20 / 255, blue: 24 / 255).opacity(0.86)
    static let rose = Color(red: 1, green: 92 / 255, blue: 132 / 255)
    static let green = Color(red: 74 / 255, green: 222 / 255, blue: 128 / 255)
    static let text = Color(red: 236 / 255, green: 238 / 255, blue: 241 / 255)
    static let muted = Color(red: 146 / 255, green: 153 / 255, blue: 165 / 255)
    static let faint = Color(red: 93 / 255, green: 99 / 255, blue: 109 / 255)
    static let soft = Color(red: 201 / 255, green: 206 / 255, blue: 214 / 255)
    static let background = Color(red: 10 / 255, green: 11 / 255, blue: 13 / 255)
    /// cubic-bezier(.2,.8,.2,1), the mockup's --ease.
    static func ease(_ duration: Double) -> Animation { .timingCurve(0.2, 0.8, 0.2, 1, duration: duration) }
    /// Room around the card for its shadow and its open and close motion: the window is this much
    /// bigger on each side and clear there.
    static let margin: CGFloat = 120

    /// The mockup's monospace advance is 0.602 em (SF Mono and Menlo in a browser); the system's
    /// monospaced font is 0.618 em, so a chained command would wrap two characters early.
    static func monoTracking(_ size: CGFloat, weight: NSFont.Weight = .regular) -> CGFloat {
        let font = NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        return 0.602 * size - ("0" as NSString).size(withAttributes: [.font: font]).width
    }

    /// SF and SF Mono at a CSS line height: the extra leading SwiftUI's Text needs on top of the font's own.
    static func leading(_ size: CGFloat, weight: NSFont.Weight = .regular, mono: Bool = false, lineHeight: CGFloat) -> CGFloat {
        let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        let natural = font.ascender - font.descender + font.leading
        return max(0, size * lineHeight - natural)
    }
}

extension View {
    /// Text at a CSS `line-height`: the half-leading above and below the line box, the rest between lines.
    func cssLineHeight(_ size: CGFloat, weight: NSFont.Weight = .regular, mono: Bool = false, _ lineHeight: CGFloat) -> some View {
        let extra = FieldPopupStyle.leading(size, weight: weight, mono: mono, lineHeight: lineHeight)
        return lineSpacing(extra).padding(.vertical, extra / 2)
    }
}

/// How far a popup has come: fading up, shown, or closing. Approved closes by shrinking to 96.5%
/// while it fades; a refusal, a timeout or a failure only fade, slower, with no motion.
enum PopupPresence: Equatable {
    case hidden, shown, closingApproved, closingCalm

    /// How long the close takes before the window can go.
    var closeDuration: TimeInterval {
        switch self {
        case .closingApproved: 0.55
        case .closingCalm: 1.1
        case .hidden, .shown: 0
        }
    }
}

/// The fingerprint drawn in the keyhole's round head: waiting (breathing), approved (a green check),
/// or failed (shaken once, in rose). The real sensor (LAAuthenticationView) takes the waiting print's
/// place when there is one.
enum KeyholePrint: Equatable {
    case hidden, waiting, approved, failed
}

struct FieldPopup<Content: View>: View {
    let width: CGFloat
    let bandHeight: CGFloat
    /// The keyhole's centre and size as the mockup's shader takes them: `s` is the SDF's unit, so
    /// the drawn keyhole is 1.24 s tall and its round head sits 0.28 s above the centre.
    let lens: CGPoint
    let s: CGFloat
    let mood: LivingField.Mood
    var progress: Double = 0
    var risky = false
    let presence: PopupPresence
    var print: KeyholePrint = .hidden
    var sensor: LAContext?
    @ViewBuilder let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        card
            .scaleEffect(reduceMotion ? 1 : scale)
            .offset(y: reduceMotion || presence != .hidden ? 0 : 10)
            .animation(transformAnimation, value: presence)
            .opacity(presence == .shown ? 1 : 0)
            .animation(opacityAnimation, value: presence)
            .padding(FieldPopupStyle.margin)
            .environment(\.colorScheme, .dark)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .frame(height: bandHeight)
                .overlay(alignment: .topLeading) {
                    FieldPopupEyebrow(text: "Keyling", color: FieldPopupStyle.text.opacity(0.6))
                        .padding(.leading, 18)
                        .padding(.top, 16)
                }
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)
                .padding(.horizontal, 18)
                .padding(.bottom, 16)
                .background(alignment: .top) {
                    // linear-gradient(180deg, transparent 0, bg .8 at 36px, bg .88 at the bottom)
                    VStack(spacing: 0) {
                        LinearGradient(colors: [FieldPopupStyle.background.opacity(0), FieldPopupStyle.background.opacity(0.8)],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: 36)
                        LinearGradient(colors: [FieldPopupStyle.background.opacity(0.8), FieldPopupStyle.background.opacity(0.88)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                }
        }
        .frame(width: width)
        .background {
            GeometryReader { geo in
                ZStack {
                    FieldPopupStyle.background
                    LivingField(mood: mood, shape: .keyhole,
                                lens: UnitPoint(x: lens.x / max(geo.size.width, 1), y: lens.y / max(geo.size.height, 1)),
                                lensHeight: s * 1.24, progress: progress)
                }
            }
        }
        .overlay(alignment: .topLeading) {
            KeyholePrintView(state: print, sensor: sensor)
                .frame(width: s * 0.62, height: s * 0.62)
                .position(x: lens.x, y: lens.y - 0.28 * s)
        }
        .clipShape(.rect(cornerRadius: FieldPopupStyle.radius))
        .overlay {
            RoundedRectangle(cornerRadius: FieldPopupStyle.radius)
                .strokeBorder(risky ? FieldPopupStyle.rose.opacity(0.35) : Color.white.opacity(0.10), lineWidth: 1)
        }
        // box-shadow: 0 40px 100px rgba(0,0,0,.62), 0 10px 30px rgba(0,0,0,.4); a CSS blur is twice SwiftUI's radius.
        .background {
            RoundedRectangle(cornerRadius: FieldPopupStyle.radius)
                .fill(Color.black)
                .shadow(color: .black.opacity(0.62), radius: 50, y: 40)
                .shadow(color: .black.opacity(0.4), radius: 15, y: 10)
        }
    }

    private var scale: CGFloat {
        switch presence {
        case .hidden: 0.985
        case .shown, .closingCalm: 1
        case .closingApproved: 0.965
        }
    }

    private var transformAnimation: Animation {
        switch presence {
        case .shown: FieldPopupStyle.ease(0.6)
        case .closingApproved: FieldPopupStyle.ease(0.55)
        case .hidden, .closingCalm: .linear(duration: 0)
        }
    }

    private var opacityAnimation: Animation {
        switch presence {
        case .shown: FieldPopupStyle.ease(0.5)
        case .closingApproved: .timingCurve(0.42, 0, 1, 1, duration: 0.45)
        case .closingCalm: .timingCurve(0.25, 0.1, 0.25, 1, duration: 1.1)
        case .hidden: .linear(duration: 0)
        }
    }
}

/// font: 600 11px/1.2 mono, letter-spacing .14em, uppercase.
struct FieldPopupEyebrow: View {
    let text: String
    var color = FieldPopupStyle.muted

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .tracking(11 * 0.14 + FieldPopupStyle.monoTracking(11, weight: .semibold))
            .foregroundStyle(color)
            .cssLineHeight(11, weight: .semibold, mono: true, 1.2)
    }
}

/// The mockup's pill buttons: `primary` is the bright default, `soft` the quiet outline.
struct FieldPopupButton: View {
    enum Kind { case primary, soft }

    let title: String
    let key: String?
    let kind: Kind
    var isPressed = false
    var isDisabled = false
    let action: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            Text(title).font(.system(size: 13, weight: .semibold))
            if let key {
                Text(key).font(.system(size: 11, weight: .semibold)).opacity(0.5)
            }
        }
        .lineLimit(1)
        .fixedSize()
        .foregroundStyle(kind == .primary ? Color(red: 11 / 255, green: 12 / 255, blue: 14 / 255) : FieldPopupStyle.text)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .padding(1)
        .background {
            switch kind {
            case .primary:
                Capsule().fill(FieldPopupStyle.text)
                    .background(Capsule().fill(FieldPopupStyle.text.opacity(0.16)).padding(-3))
            case .soft:
                Capsule().fill(Color.white.opacity(0.06))
                    .overlay(Capsule().strokeBorder(FieldPopupStyle.line2, lineWidth: 1))
            }
        }
        .contentShape(Capsule())
        .scaleEffect(isPressed ? 0.94 : 1)
        .brightness(isPressed ? 0.25 * 0.5 : 0)
        .animation(.easeInOut(duration: 0.15), value: isPressed)
        .opacity(isDisabled ? 0.35 : 1)
        .animation(.easeInOut(duration: 0.3), value: isDisabled)
        // A tap, not a focusable control: no key (Tab, Space) can ever reach it.
        .onTapGesture { if !isDisabled { action() } }
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if !isDisabled { action() } }
    }
}

struct KeyholePrintView: View {
    let state: KeyholePrint
    var sensor: LAContext?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathing = false
    @State private var shake: CGFloat = 0

    private static let print = (try? SVGPath.parse(
        "M26 34a14 14 0 0 1 28 0v6M31 46v-10a9 9 0 0 1 18 0v12M40 36v16M36 58c-2-3-3-6-3-10M45 56c1-2 2-5 2-8M22 44c0-4 0-8 2-11M57 42v4")) ?? Path()
    private static let check = (try? SVGPath.parse("M25 41l10 10 20-21")) ?? Path()
    private static let viewBox = CGRect(x: 0, y: 0, width: 80, height: 80)

    var body: some View {
        GeometryReader { geo in
            let unit = geo.size.width / 80
            ZStack {
                if let sensor, state == .waiting {
                    AuthenticationSensor(laContext: sensor)
                } else {
                    glyph(Self.print, in: geo.size)
                        .stroke(state == .failed ? Color(red: 1, green: 143 / 255, blue: 171 / 255) : Color(red: 223 / 255, green: 233 / 255, blue: 1),
                                style: StrokeStyle(lineWidth: 2.6 * unit, lineCap: .round))
                        .shadow(color: state == .failed ? FieldPopupStyle.rose.opacity(0.8) : Color(red: 110 / 255, green: 170 / 255, blue: 1).opacity(0.8),
                                radius: 3)
                        .opacity(state == .approved ? 0 : (breathing && state == .waiting ? 0.55 : 1))
                        .offset(x: shake)
                        .animation(.easeInOut(duration: 0.3), value: state)
                }
                glyph(Self.check, in: geo.size)
                    .stroke(FieldPopupStyle.green, style: StrokeStyle(lineWidth: 5 * unit, lineCap: .round, lineJoin: .round))
                    .shadow(color: FieldPopupStyle.green.opacity(0.8), radius: 4)
                    .opacity(state == .approved ? 1 : 0)
                    .animation(.easeInOut(duration: 0.3), value: state)
            }
        }
        .opacity(state == .hidden ? 0 : 1)
        .animation(.easeInOut(duration: 0.4), value: state == .hidden)
        .scaleEffect(state == .hidden && !reduceMotion ? 0.8 : 1)
        .animation(FieldPopupStyle.ease(0.5), value: state == .hidden)
        .onChange(of: state, initial: true) { _, new in
            if new == .waiting, !reduceMotion {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { breathing = true }
            } else {
                breathing = false
            }
            if new == .failed, !reduceMotion { shakeOnce() }
        }
        .allowsHitTesting(sensor != nil && state == .waiting)
    }

    private func glyph(_ path: Path, in size: CGSize) -> Path {
        SVGPath.fit(path, viewBox: Self.viewBox, in: CGRect(origin: .zero, size: size))
    }

    /// @keyframes shake: -4, 4, -3, 2 px at 20/40/60/80% of 0.45 s.
    private func shakeOnce() {
        let step = 0.45 / 5
        for (i, x) in [-4.0, 4, -3, 2, 0].enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + step * Double(i)) {
                withAnimation(.linear(duration: step)) { shake = x }
            }
        }
    }
}

/// macOS draws its Touch ID prompt into this view instead of a sheet when the paired context evaluates.
struct AuthenticationSensor: NSViewRepresentable {
    let laContext: LAContext

    func makeNSView(context: Context) -> LAAuthenticationView { LAAuthenticationView(context: laContext, controlSize: .large) }
    func updateNSView(_ view: LAAuthenticationView, context: Context) {}
}

/// The mockup's 18 px ring next to "Closes by itself…": it drains clockwise from twelve o'clock.
struct CountdownRing: View {
    let fraction: Double

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.1), lineWidth: 1.8)
            Circle()
                .trim(from: 0, to: max(0, min(1, fraction)))
                .stroke(FieldPopupStyle.muted, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(0.9 + 0.9)
        .frame(width: 18, height: 18)
    }
}
