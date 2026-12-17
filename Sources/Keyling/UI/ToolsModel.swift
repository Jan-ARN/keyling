import SwiftUI

/// What a tool says about itself on its tab, its Home row and in ⌘K.
struct ToolStatus: Equatable {
    var text: String
    var running: Bool
}

/// One page in the Tools space, brought by an add-on (`AddOns.tools`).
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

    /// Only an add-on brings tools. Without any, the Tools space is not shown.
    static let tabOrder: [Tool] = AddOns.tools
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

/// A pulsing accent dot: the tool is building or scanning.
struct BusyDot: View {
    var body: some View {
        MotionGate { moving in
            if moving {
                dot.phaseAnimator([1.0, 0.35]) { content, o in content.opacity(o) } animation: { _ in Motion.pulse }
            } else {
                dot
            }
        }
        .help("Busy")
    }

    private var dot: some View { Circle().fill(Theme.accent).frame(width: 8, height: 8) }
}

/// The Tools space, as the Living Field mockup draws it: a TOOLS column beside the rail with one
/// row per tool (its icon, its name and its live status line), and the picked tool's page beside
/// it. The rows pick by selection tag, so ⌘K, Home and the menu bar open a tool the same way.
struct ToolsSpace: View {
    let tool: Tool
    let toast: (String) -> Void
    let onPick: (Tool) -> Void

    static let columnWidth: CGFloat = 212

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Eyebrow(text: "Tools")
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                ForEach(Tool.tabOrder) { item in
                    ToolRow(tool: item, selected: item.id == tool.id) { onPick(item) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .frame(width: Self.columnWidth)
            .frame(maxHeight: .infinity, alignment: .top)
            // The mockup's rgba(13,15,18,.6) column over the window's field.
            .background(Theme.sidebar.opacity(0.6))
            .overlay(alignment: .trailing) { Rectangle().fill(Theme.stroke).frame(width: 1) }
            tool.page(toast)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .scrollEdgeEffectStyle(.soft, for: .top)
                .id(tool.tag)
                .transition(.opacity)
        }
    }
}

private struct ToolRow: View {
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
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 28, height: 28)
                    .background(Theme.accentFill.opacity(0.12), in: .rect(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(tool.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 5) {
                        if status.running { ProgressView().controlSize(.mini) }
                        Text(status.text).lineLimit(1)
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Color.white.opacity(0.07) : hovering ? Theme.hover : .clear)
            }
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .help(status.text)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .onHover { hovering = $0 }
    }
}
