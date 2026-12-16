import SwiftUI

/// ⌘K: type to find a login, secret, tool or action, arrows to move, Return to run, Escape to close.
struct CommandPalette: View {
    struct Item: Identifiable {
        let id: String
        let symbol: String
        let title: String
        var detail: String?
        let kind: String
        /// A login's or secret's own tile instead of the symbol.
        var tile: ItemTile?
        let run: () -> Void
    }

    let items: [Item]
    let onClose: () -> Void
    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var focused: Bool

    private var matches: [Item] {
        guard !query.isEmpty else { return items }
        return items.filter { item in
            [item.title, item.detail ?? "", item.kind].contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Theme.background.opacity(0.55)
                .contentShape(Rectangle())
                .onTapGesture(perform: onClose)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                    TextField("Find a login, secret or tool, or run an action", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .focused($focused)
                        .onSubmit(runHighlighted)
                    Text("esc")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Theme.surfaceRaised, in: .rect(cornerRadius: 5))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                Rectangle().fill(Theme.stroke).frame(height: 1)
                results
            }
            .frame(width: 540)
            .background(Theme.surfaceRaised, in: .rect(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.strokeStrong) }
            .shadow(color: .black.opacity(0.35), radius: 30, y: 16)
            .padding(.top, 80)
        }
        // Over the vault strip too, which runs under the hidden title bar.
        .ignoresSafeArea()
        .onAppear { focused = true }
        .onChange(of: query) { highlighted = 0 }
        .onKeyPress(.escape) {
            onClose()
            return .handled
        }
        .onKeyPress(.downArrow) {
            move(1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            move(-1)
            return .handled
        }
    }

    @ViewBuilder
    private var results: some View {
        let list = matches
        if list.isEmpty {
            Text("Nothing matches.")
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                            row(item, on: index == highlighted)
                                .id(item.id)
                                .onTapGesture { run(item) }
                                .onHover { if $0 { highlighted = index } }
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 320)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: highlighted) { _, new in
                    if list.indices.contains(new) { proxy.scrollTo(list[new].id) }
                }
            }
        }
    }

    private func row(_ item: Item, on: Bool) -> some View {
        HStack(spacing: 10) {
            if let tile = item.tile {
                tile
            } else {
                Image(systemName: item.symbol)
                    .font(.system(size: 14))
                    .foregroundStyle(on ? Theme.accent : Theme.muted)
                    .frame(width: 20)
            }
            Text(item.title).lineLimit(1)
            if let detail = item.detail {
                Text(detail).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(item.kind)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.muted)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(on ? Theme.accentFill.opacity(0.14) : .clear, in: .rect(cornerRadius: 9))
        .contentShape(.rect(cornerRadius: 9))
    }

    private func move(_ step: Int) {
        let count = matches.count
        guard count > 0 else { return }
        highlighted = (highlighted + step + count) % count
    }

    private func runHighlighted() {
        let list = matches
        guard list.indices.contains(highlighted) else { return }
        run(list[highlighted])
    }

    private func run(_ item: Item) {
        onClose()
        item.run()
    }
}
