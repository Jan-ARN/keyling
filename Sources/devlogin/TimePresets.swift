import SwiftUI

/// A row of capsule choices; the chosen one is filled with the accent.
struct ChoiceChips<Value: Hashable>: View {
    let options: [Value]
    let selected: Value?
    let label: (Value) -> String
    let choose: (Value) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(options, id: \.self) { option in
                let on = option == selected
                Button { choose(option) } label: {
                    Text(label(option))
                        .font(.callout.weight(on ? .semibold : .regular))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(on ? AnyShapeStyle(Theme.onAccent) : AnyShapeStyle(.primary))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(on ? AnyShapeStyle(Theme.accentFill) : AnyShapeStyle(Theme.surfaceRaised), in: Capsule())
                        .overlay { Capsule().strokeBorder(on ? .clear : Theme.stroke, lineWidth: 0.75) }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: selected)
    }
}

// MARK: - Unlock window

enum WindowText {
    /// "every time", "15 min", "1 h", "1 h 30 min".
    static func short(_ minutes: Int) -> String {
        if minutes == 0 { return "every time" }
        if minutes < 60 { return "\(minutes) min" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    static func describe(_ minutes: Int) -> String {
        minutes == 0 ? "Asks every time" : "\(short(minutes)) window"
    }
}

/// How long one fingerprint lasts: 15 min, 1 h, 4 h, 8 h or a custom value. Edits a draft only;
/// the caller applies it through the Touch ID-gated path.
struct WindowPresetPicker: View {
    enum Choice: Hashable { case minutes(Int), custom }

    @Binding var minutes: Int
    /// Proxy secrets keep a window of at least a minute, so "ask every time" is for env-mode ones.
    let allowsZero: Bool
    @State private var custom = false

    static let presets = [15, 60, 240, 480]
    /// The agent closes every window after 8 h anyway (WindowStore.hardCap).
    static let maxMinutes = 480

    private var selected: Choice {
        custom || !Self.presets.contains(minutes) ? .custom : .minutes(minutes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ChoiceChips(options: Self.presets.map(Choice.minutes) + [.custom], selected: selected, label: label) { choice in
                switch choice {
                case .minutes(let m): custom = false; minutes = m
                case .custom: custom = true
                }
            }
            if selected == .custom {
                Stepper(value: $minutes, in: (allowsZero ? 0 : 1)...Self.maxMinutes, step: minutes < 5 ? 1 : 5) {
                    Text(minutes == 0 ? "Ask every time" : WindowText.short(minutes))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(.default, value: minutes)
                }
                .fixedSize()
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: selected)
    }

    private func label(_ choice: Choice) -> String {
        switch choice {
        case .minutes(let m): WindowText.short(m)
        case .custom: "Custom…"
        }
    }
}

// MARK: - Expiry

/// When the token stops working: 30, 60 or 90 days from today, a date, or never.
struct ExpiryPresetPicker: View {
    enum Choice: Hashable { case days(Int), custom, never }

    @Binding var hasExpiry: Bool
    @Binding var date: Date
    @State private var custom = false

    static let presets = [30, 60, 90]

    private var selected: Choice {
        if !hasExpiry { return .never }
        if !custom, let d = Self.presets.first(where: { Calendar.current.isDate(Self.inDays($0), inSameDayAs: date) }) { return .days(d) }
        return .custom
    }

    static func inDays(_ days: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: days, to: Calendar.current.startOfDay(for: Date()))!
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ChoiceChips(options: Self.presets.map(Choice.days) + [.custom, .never], selected: selected, label: label) { choice in
                switch choice {
                case .days(let d): custom = false; hasExpiry = true; date = Self.inDays(d)
                case .custom: custom = true; hasExpiry = true
                case .never: custom = false; hasExpiry = false
                }
            }
            HStack(spacing: 10) {
                if selected == .custom {
                    DatePicker("Expires on", selection: $date, in: Date()..., displayedComponents: .date)
                        .labelsHidden()
                        .fixedSize()
                }
                ExpiryStatus(date: hasExpiry ? date : nil)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: selected)
    }

    private func label(_ choice: Choice) -> String {
        switch choice {
        case .days(let d): "\(d) days"
        case .custom: "Date…"
        case .never: "Never"
        }
    }
}

/// "Expires in 42 days", coral in the last week, red once expired.
struct ExpiryStatus: View {
    let date: Date?

    var body: some View {
        if let date {
            let days = Expiry.daysLeft(date)
            Label(text(days), systemImage: days <= Expiry.warnDays ? "exclamationmark.triangle.fill" : "calendar")
                .font(.callout.weight(days <= Expiry.warnDays ? .semibold : .regular))
                .foregroundStyle(days < 0 ? Theme.prod : days <= Expiry.warnDays ? Theme.warning : .secondary)
                .monospacedDigit()
        } else {
            Label("Never expires", systemImage: "infinity").font(.callout).foregroundStyle(.secondary)
        }
    }

    private func text(_ days: Int) -> String {
        if days < 0 { return "Expired \(Plural.count(-days, "day")) ago" }
        if days == 0 { return "Expires today" }
        return "Expires in \(Plural.count(days, "day"))"
    }
}
