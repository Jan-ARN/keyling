import SwiftUI

/// A login's or secret's tile: its brand mark in the text colour, or the first letter of its name.
/// Dev or Prod shows as a dot on the corner; an unlocked secret fills the tile with the accent.
struct ItemTile: View {
    let icon: String?
    let name: String
    let size: CGFloat
    var environment: AccountEnvironment?
    var unlocked = false
    /// The surface the tile sits on, so the environment dot is cut out of it.
    var ring: Color = Theme.sidebar
    /// Shown while there is no name yet (a new login or secret).
    var placeholder = "person.fill"

    static func letter(_ name: String) -> String? {
        name.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() }
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
                .fill(unlocked ? AnyShapeStyle(LinearGradient(colors: [Theme.accentFill, Theme.accentDeep],
                                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                               : AnyShapeStyle(Theme.surfaceRaised))
            RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
                .strokeBorder(unlocked ? .clear : Theme.stroke, lineWidth: 1)
            mark
        }
        .foregroundStyle(unlocked ? Theme.onAccent : Theme.text)
        .frame(width: size, height: size)
        .overlay(alignment: .bottomTrailing) {
            if let environment {
                let dot = max(size * 0.22, 8)
                Circle()
                    .fill(environment.tint)
                    .frame(width: dot, height: dot)
                    .padding(size >= 48 ? 3 : 2)
                    .background(ring, in: Circle())
                    .offset(x: size * 0.1, y: size * 0.1)
                    .help(environment.label)
                    .accessibilityLabel(environment.label)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: unlocked)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var mark: some View {
        if let brand = icon.flatMap(BrandIcons.brand) {
            BrandIcon(brand)
                .frame(width: size * 0.5, height: size * 0.5)
        } else if let letter = Self.letter(name) {
            Text(letter)
                .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
                .accessibilityHidden(true)
        } else {
            Image(systemName: placeholder)
                .font(.system(size: size * 0.38, weight: .medium))
                .foregroundStyle(Theme.muted)
        }
    }
}

/// The big tile at the top of a login's or secret's page. Clicking it opens the icon picker.
struct PickableTile: View {
    let icon: String?
    let name: String
    var environment: AccountEnvironment?
    var unlocked = false
    var placeholder = "person.fill"
    let choose: (String?) -> Void
    @State private var picking = false
    @State private var hovering = false

    static let size: CGFloat = 60

    var body: some View {
        Button { picking.toggle() } label: {
            ItemTile(icon: icon, name: name, size: Self.size, environment: environment, unlocked: unlocked,
                     ring: Theme.background, placeholder: placeholder)
                .overlay {
                    RoundedRectangle(cornerRadius: Self.size * 0.29, style: .continuous)
                        .strokeBorder(Theme.accent.opacity(hovering || picking ? 0.6 : 0), lineWidth: 1.5)
                        .padding(-3)
                }
                .contentShape(.rect(cornerRadius: Self.size * 0.29))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .help("Change icon")
        .accessibilityLabel("Change icon")
        .popover(isPresented: $picking, arrowEdge: .bottom) {
            IconPicker(selected: icon, name: name) { slug in
                picking = false
                choose(slug)
            }
        }
    }
}

/// Search, then a grid of every brand mark and None (the letter).
struct IconPicker: View {
    let selected: String?
    let name: String
    let choose: (String?) -> Void
    @State private var query: String

    init(selected: String?, name: String, query: String = "", choose: @escaping (String?) -> Void) {
        self.selected = selected
        self.name = name
        self.choose = choose
        _query = State(initialValue: query)
    }

    private static let columns = Array(repeating: GridItem(.fixed(40), spacing: 6), count: 6)

    private var brands: [BrandIcon.Brand] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return BrandIcons.all }
        return BrandIcons.all.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.slug.localizedCaseInsensitiveContains(q) }
    }

    private var showsNone: Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty || "none".hasPrefix(q) || "letter".hasPrefix(q)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SearchField(text: $query, prompt: "Search icons")
            if brands.isEmpty && !showsNone {
                Text("No icon matches. The letter is always there.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .frame(height: 40)
            } else {
                LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 6) {
                    if showsNone {
                        cell(slug: nil, title: "None: the letter") {
                            Text(ItemTile.letter(name) ?? "A")
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                        }
                    }
                    ForEach(brands) { brand in
                        cell(slug: brand.slug, title: brand.title) {
                            BrandIcon(brand).frame(width: 18, height: 18)
                        }
                    }
                }
            }
            Text("Brand marks from Simple Icons (CC0), drawn in one colour.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(width: 6 * 40 + 5 * 6 + 24)
    }

    private func cell(slug: String?, title: String, @ViewBuilder mark: () -> some View) -> some View {
        let on = slug == selected
        return Button { choose(slug) } label: {
            mark()
                .foregroundStyle(Theme.text)
                .frame(width: 40, height: 40)
                .background(Theme.well, in: .rect(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(on ? Theme.accent : Theme.stroke, lineWidth: on ? 1.5 : 1)
                }
                .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
