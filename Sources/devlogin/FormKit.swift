import AppKit
import SwiftUI

// MARK: - Form building blocks

/// A titled card holding divided rows. The title is a small accent-ticked label above the card.
struct FormSection<Content: View>: View {
    let title: String
    let symbol: String?
    let footer: String?
    @ViewBuilder let content: Content

    init(_ title: String, symbol: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title: title, symbol: symbol)
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
            if let footer {
                Text(.init(footer))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
    }
}

/// `▍UNLOCKING`: the label above a card.
struct SectionLabel: View {
    let title: String
    var symbol: String?

    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(Theme.accent)
                .frame(width: 3, height: 11)
            if let symbol {
                Image(systemName: symbol).font(.caption2.weight(.semibold)).foregroundStyle(Theme.accent)
            }
            Text(title.uppercased())
                .font(Theme.sectionFont)
                .tracking(1.1)
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 4)
    }
}

extension View {
    /// The one card surface: a surface fill, a faint top light and a hairline edge.
    func card(tint: Color? = nil) -> some View {
        background {
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .fill(Theme.surface)
                .overlay {
                    if let tint {
                        RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                            .fill(LinearGradient(colors: [tint.opacity(0.16), tint.opacity(0.02)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(LinearGradient(colors: [tint?.opacity(0.45) ?? Theme.strokeStrong, Theme.stroke],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
        }
        .clipShape(.rect(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}

struct FormRow<Content: View>: View {
    let label: String
    let alignment: VerticalAlignment
    @ViewBuilder let content: Content
    @FocusState private var focused: Bool

    init(_ label: String, alignment: VerticalAlignment = .center, @ViewBuilder content: () -> Content) {
        self.label = label
        self.alignment = alignment
        self.content = content()
    }

    var body: some View {
        HStack(alignment: alignment, spacing: 12) {
            Text(label)
                .foregroundStyle(focused ? Theme.accent : .secondary)
                .frame(width: Theme.labelWidth, alignment: .leading)
            content
                .textFieldStyle(.plain)
                .focused($focused)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.15), value: focused)
    }
}

struct RowDivider: View {
    var body: some View {
        Rectangle().fill(Theme.stroke).frame(height: 0.5).padding(.leading, 14)
    }
}

struct RowNote: View {
    let text: String
    let systemImage: String
    let color: Color

    var body: some View {
        VStack(spacing: 0) {
            RowDivider()
            Label(text, systemImage: systemImage)
                .font(.callout)
                .foregroundStyle(color)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Segmented control where a neutral pill slides to the selected option.
struct PillPicker<Value: Hashable, Content: View>: View {
    let options: [Value]
    @Binding var selection: Value
    @ViewBuilder let label: (Value) -> Content
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) { selection = option }
                } label: {
                    label(option)
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(selection == option ? .primary : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background {
                            if selection == option {
                                Capsule()
                                    .fill(.background)
                                    .shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5)
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(.quaternary.opacity(0.6), in: Capsule())
    }
}

/// Environment choice; color only lives in the dots.
struct EnvironmentPicker: View {
    @Binding var selection: AccountEnvironment

    var body: some View {
        PillPicker(options: AccountEnvironment.allCases, selection: $selection) { env in
            HStack(spacing: 6) {
                EnvironmentDot(environment: env)
                Text(env.label)
            }
        }
    }
}

struct PlatformPicker: View {
    @Binding var selection: LoginPlatform

    var body: some View {
        PillPicker(options: LoginPlatform.allCases, selection: $selection) { platform in
            Label(platform.label, systemImage: platform.symbol)
        }
    }
}

extension LoginPlatform {
    var symbol: String {
        switch self {
        case .both: "laptopcomputer.and.iphone"
        case .web: "globe"
        case .mobile: "iphone"
        }
    }
}

struct CommandRow: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            Text(command)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.4))
                    copied = false
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(copied ? Theme.accent : .secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.borderless)
            .help("Copy command")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

// MARK: - Page scaffolding shared by every detail view

/// The scrolling column every detail view sits in: same width, padding and spacing for logins and secrets.
struct DetailPage<Content: View>: View {
    var spacing = Theme.sectionSpacing
    var width = Theme.pageWidth
    var top: CGFloat = 24
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) { content }
                .padding(.horizontal, Theme.pagePadding)
                .padding(.top, top)
                .padding(.bottom, 40)
                .frame(maxWidth: width)
                .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.soft, for: .bottom)
    }
}

/// Big pixel tile, a title, one line of detail and a row of chips.
struct DetailHeader<Tile: View, Title: View, Chips: View>: View {
    let detail: String
    @ViewBuilder let tile: Tile
    @ViewBuilder let title: Title
    @ViewBuilder let chips: Chips

    var body: some View {
        HStack(spacing: 18) {
            tile
            VStack(alignment: .leading, spacing: 5) {
                title.font(Theme.titleFont)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 6) { chips }
                    .padding(.top, 2)
            }
        }
    }
}

/// Small capsule for a fact about the item, optionally led by a colored dot or a symbol.
struct Chip: View {
    let text: String
    var dot: Color?
    var symbol: String?
    var tint: Color?

    var body: some View {
        HStack(spacing: 5) {
            if let dot { Circle().fill(dot).frame(width: 6, height: 6) }
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text).lineLimit(1)
        }
        .chipStyle(tint: tint)
    }
}

extension View {
    func chipStyle(tint: Color?) -> some View {
        font(.caption.weight(.medium))
            .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background((tint ?? .secondary).opacity(0.14), in: Capsule())
    }
}

/// A notice that stands on its own between sections, e.g. an expiring token.
struct Banner: View {
    let text: String
    let systemImage: String
    let color: Color

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.callout)
            .foregroundStyle(color)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.1), in: .rect(cornerRadius: Theme.cardRadius))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .strokeBorder(color.opacity(0.3), lineWidth: 0.5)
            }
    }
}

/// The page's footer: a solid bar under the content (never over it) with the reason it can't save
/// yet on the left (shakes on a failed try) and the buttons on the right.
struct ActionBar<Buttons: View>: View {
    let message: String?
    let shake: Int
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                if let message {
                    Label(message, systemImage: "info.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .modifier(Shake(animatableData: CGFloat(shake)))
                        .transition(.opacity)
                }
                Spacer(minLength: 12)
                HStack(spacing: 10) { buttons }
                    .fixedSize()
            }
            .controlSize(.large)
            .padding(.horizontal, Theme.pagePadding)
            .padding(.vertical, 12)
            .frame(maxWidth: Theme.pageWidth)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.surface)
        .animation(.easeInOut(duration: 0.2), value: message)
    }
}

/// "Use from the terminal", closed until asked for: the page is set up once, the commands are for later.
struct TerminalDisclosure: View {
    let commands: [String]
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { open.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Image(systemName: "terminal").font(.system(size: 11))
                    Text("Use from the terminal")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 4)
            if open {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(commands.enumerated()), id: \.element) { index, command in
                        if index > 0 { RowDivider() }
                        CommandRow(command: command)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

/// Removing the item as a small red link at the end of a page, not a button that asks to be pressed.
struct QuietDeleteButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(title, role: .destructive, action: action)
            .buttonStyle(.plain)
            .font(.callout)
            .foregroundStyle(Theme.warning)
            .padding(.horizontal, 4)
            .padding(.top, 2)
    }
}
