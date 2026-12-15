import SwiftUI

/// What a tool says about itself on its tab, its Home row and in ⌘K.
struct ToolStatus: Equatable {
    var text: String
    var running: Bool
}

/// One page in the Tools space. Disk space is built in; an add-on (`AddOns.tools`) brings more.
struct Tool: Identifiable {
    let id: String
    let title: String
    let symbol: String
    /// Renders `show` with the tool's current status, inside a view that observes the tool's model.
    let status: @MainActor (_ show: @escaping (ToolStatus) -> AnyView) -> AnyView
    let page: @MainActor (_ toast: @escaping (String) -> Void) -> AnyView

    /// The selection tag, like "secret:<id>" for secrets.
    var tag: String { "tool:\(id)" }

    init(id: String, title: String, symbol: String,
         status: @escaping @MainActor (_ show: @escaping (ToolStatus) -> AnyView) -> AnyView,
         page: @escaping @MainActor (_ toast: @escaping (String) -> Void) -> AnyView) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.status = status
        self.page = page
    }

    init?(tag: String?) {
        guard let tag, tag.hasPrefix("tool:") else { return nil }
        let id = String(tag.dropFirst("tool:".count))
        guard let tool = Self.tabOrder.first(where: { $0.id == id }) else { return nil }
        self = tool
    }

    /// The add-on's tools first, then Disk space.
    static let tabOrder: [Tool] = AddOns.tools + [.diskSpace]

    static let diskSpace = Tool(
        id: "disk-space", title: "Disk space", symbol: "internaldrive.fill",
        status: { show in AnyView(Observing(DiskSpaceModel.shared) { show(diskStatus($0)) }) },
        page: { toast in AnyView(DiskSpaceView(model: .shared, toast: toast)) })

    @MainActor
    static func diskStatus(_ disk: DiskSpaceModel) -> ToolStatus {
        let busy = disk.scanning || disk.removing
        guard let free = disk.free else { return ToolStatus(text: "What takes space, what can go", running: busy) }
        return ToolStatus(text: "\(DeleteGuard.size(free.free)) free", running: busy)
    }
}

/// Re-renders `content` whenever `model` changes, for views that get their model at run time.
struct Observing<Model: ObservableObject, Content: View>: View {
    @ObservedObject var model: Model
    let content: (Model) -> Content

    init(_ model: Model, @ViewBuilder content: @escaping (Model) -> Content) {
        self.model = model
        self.content = content
    }

    var body: some View { content(model) }
}

/// A tool's symbol on an accent tile, as Watch's shield sits on its tile.
struct ToolTile: View {
    let symbol: String
    let size: CGFloat

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .fill(Theme.tint(Theme.accentFill))
            Image(systemName: symbol)
                .font(.system(size: size * 0.45))
                .foregroundStyle(Theme.accent)
        }
        .frame(width: size, height: size)
    }
}

/// A pulsing accent dot: the tool is building or scanning.
struct BusyDot: View {
    var body: some View {
        Circle()
            .fill(Theme.accent)
            .frame(width: 8, height: 8)
            .phaseAnimator([1.0, 0.35]) { content, o in content.opacity(o) } animation: { _ in .easeInOut(duration: 0.8) }
            .help("Busy")
    }
}

struct ToolRow: View {
    let tool: Tool

    var body: some View {
        tool.status { status in
            AnyView(HStack(spacing: 10) {
                ToolTile(symbol: tool.symbol, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tool.title).fontWeight(.medium).lineLimit(1)
                    Text(status.text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if status.running { BusyDot() }
            }
            .padding(.vertical, 2))
        }
    }
}

/// The Tools space: large tabs over the picked tool's page. The tabs pick by selection tag, so
/// ⌘K, Home and the menu bar open a tool the same way.
struct ToolsSpace: View {
    let tool: Tool
    let toast: (String) -> Void
    let onPick: (Tool) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if Tool.tabOrder.count > 1 {
                HStack(spacing: 8) {
                    ForEach(Tool.tabOrder) { item in
                        ToolTab(tool: item, selected: item.id == tool.id) { onPick(item) }
                    }
                }
                .padding(.horizontal, Theme.pagePadding)
                .padding(.top, 16)
                .frame(maxWidth: Theme.widePageWidth)
                .frame(maxWidth: .infinity)
            }
            tool.page(toast)
                .scrollEdgeEffectStyle(.soft, for: .top)
                .id(tool.tag)
                .transition(.opacity)
        }
    }
}

private struct ToolTab: View {
    let tool: Tool
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        tool.status { status in AnyView(button(status)) }
    }

    private func button(_ status: ToolStatus) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: tool.symbol)
                    .font(.system(size: 16))
                    .foregroundStyle(selected ? Theme.accent : Theme.muted)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tool.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(status.text).font(.system(size: 11.5)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? Theme.tint(Theme.accentFill) : hovering ? Theme.hover : .clear)
            }
            .overlay(alignment: .topTrailing) {
                if status.running { BusyDot().padding(8) }
            }
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .help(status.text)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .onHover { hovering = $0 }
    }
}
