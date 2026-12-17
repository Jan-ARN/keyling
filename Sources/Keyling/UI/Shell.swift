import SwiftUI

/// The five places on the rail. Logins and Secrets add a list column; Tools has tabs over its page;
/// Home and Watch are one pane.
enum Space: String, CaseIterable, Identifiable {
    case home, logins, secrets, watch, tools

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Home"
        case .logins: "Logins"
        case .secrets: "Secrets"
        case .watch: "Watch"
        case .tools: "Tools"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .logins: "person.crop.circle"
        case .secrets: "key"
        case .watch: "shield.lefthalf.filled"
        case .tools: "square.grid.2x2"
        }
    }

    var shortcut: KeyEquivalent { KeyEquivalent(Character("\(Self.allCases.firstIndex(of: self)! + 1)")) }

    var hasList: Bool { self == .logins || self == .secrets }

    /// The spaces on the rail and in ⌘K: Tools only when an add-on brings one.
    static var shown: [Space] { allCases.filter { $0 != .tools || !Tool.tabOrder.isEmpty } }

    /// The space a selection tag ("secret:<id>", "tool:<name>", "space:watch" or a login id) belongs to.
    init(tag: String) {
        if tag == ContentView.watchTag {
            self = .watch
        } else if tag.hasPrefix(SecretOps.Info.tagPrefix) {
            self = .secrets
        } else if Tool(tag: tag) != nil {
            self = .tools
        } else {
            self = .logins
        }
    }
}

// MARK: - Rail

struct Rail: View {
    static let width: CGFloat = 68
    private static let trafficLightInset: CGFloat = 44

    let space: Space?
    let watchAlert: Bool
    let anyOpen: Bool
    let helpOpen: Bool
    let onSelect: (Space) -> Void
    let onPalette: () -> Void
    let onHelp: () -> Void

    var body: some View {
        VStack(spacing: 4) {
            ForEach(Space.shown) { item in
                RailButton(title: item.title, symbol: item.symbol, selected: item == space, dot: dot(for: item)) {
                    onSelect(item)
                }
                .keyboardShortcut(item.shortcut, modifiers: .command)
                .help("\(item.title) (⌘\(item.shortcut.character))")
            }
            Spacer(minLength: 8)
            RailButton(title: "⌘K", symbol: "command", selected: false, dot: nil, action: onPalette)
                .keyboardShortcut("k", modifiers: .command)
                .help("Search logins, secrets and tools, or run a command (⌘K)")
            RailButton(title: "Help", symbol: "questionmark.circle", selected: helpOpen, dot: nil, action: onHelp)
                .help("Help: commands, tiers, real prompts")
        }
        .padding(.top, Self.trafficLightInset)
        .padding(.bottom, 12)
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        // The mockup's rgba(13,15,18,.78): the window's field shows through the rail.
        .background(Theme.sidebar.opacity(0.78))
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.stroke).frame(width: 1) }
    }

    private func dot(for item: Space) -> Color? {
        switch item {
        case .watch: watchAlert ? Theme.warning : nil
        case .secrets: anyOpen ? Theme.accent : nil
        default: nil
        }
    }
}

private struct RailButton: View {
    let title: String
    let symbol: String
    let selected: Bool
    let dot: Color?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: selected ? .semibold : .regular))
                    .frame(height: 22)
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(selected || hovering ? Theme.text : Theme.muted)
            .frame(width: 56)
            .padding(.vertical, 7)
            .background(selected ? Theme.selection : hovering ? Theme.hover : .clear, in: .rect(cornerRadius: 10))
            .overlay(alignment: .topTrailing) {
                if let dot {
                    Circle()
                        .fill(dot)
                        .frame(width: 7, height: 7)
                        .overlay { Circle().strokeBorder(Theme.sidebar, lineWidth: 1.5).padding(-1.5) }
                        .padding(.top, 6)
                        .padding(.trailing, 15)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .overlay(alignment: .leading) {
                if selected {
                    UnevenRoundedRectangle(bottomTrailingRadius: 3, topTrailingRadius: 3)
                        .fill(LinearGradient(colors: [Theme.accentFill, Theme.accentDeep], startPoint: .top, endPoint: .bottom))
                        .frame(width: 3)
                        .padding(.vertical, 12)
                        .offset(x: -6)
                }
            }
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .animation(Motion.pop, value: dot)
    }
}

// MARK: - List column

/// The narrow list next to the rail for Logins and Secrets.
struct SpaceList<Rows: View>: View {
    let title: String
    let count: Int
    var search: Binding<String>?
    var prompt = ""
    var addTitle: String?
    var onAdd: () -> Void = {}
    var width: CGFloat = Self.width
    @ViewBuilder let rows: Rows

    /// With the rail, leaves a page the 568 points the login form needs in the smallest window.
    static var width: CGFloat { 224 }
    /// Once the window has room to spare.
    static var wideWidth: CGFloat { 272 }

    static func width(window: CGFloat) -> CGFloat { window >= 1000 ? wideWidth : width }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let search {
                SearchField(text: search, prompt: prompt)
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(title.uppercased())
                            .font(.system(size: 11, weight: .semibold))
                            .tracking(0.6)
                        Text("\(count)")
                            .font(.system(size: 11).monospacedDigit())
                            .contentTransition(.numericText())
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .padding(.bottom, 4)
                    rows
                    if let addTitle {
                        Button(action: onAdd) {
                            Label(addTitle, systemImage: "plus")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.muted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .contentShape(.rect(cornerRadius: 9))
                        }
                        .buttonStyle(HoverRowStyle())
                        .padding(.top, 8)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 14)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.sidebar.opacity(0.6))
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.stroke).frame(width: 1) }
    }
}

/// One row of a list column: the mockup's spacing, a soft hover and a filled selection.
struct SpaceRow<Content: View>: View {
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        Button(action: action) {
            content
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Theme.selection)
                            .overlay { RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.stroke) }
                    }
                }
                .contentShape(.rect(cornerRadius: 11))
        }
        .buttonStyle(HoverRowStyle(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct HoverRowStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        HoverRow(configuration: configuration, selected: selected)
    }

    private struct HoverRow: View {
        let configuration: Configuration
        let selected: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background {
                    if hovering && !selected {
                        RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.hover)
                    }
                }
                .opacity(configuration.isPressed ? 0.8 : 1)
                .onHover { hovering = $0 }
        }
    }
}

struct SearchField: View {
    @Binding var text: String
    let prompt: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.faint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Theme.field, in: .rect(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.stroke) }
    }
}

/// Logins or Secrets with nothing picked: one line and the way to add one.
struct SpacePlaceholder: View {
    let shape: FieldShape
    let title: String
    let text: String
    let button: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            FieldArt(shape, state: .locked)
                .frame(width: 132, height: 132)
                .accessibilityHidden(true)
            Text(title).font(.title3.weight(.semibold))
            Text(text)
                .font(.callout)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(button, action: action)
                .buttonStyle(.accent)
                .padding(.top, 6)
        }
        .frame(maxWidth: 340)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
