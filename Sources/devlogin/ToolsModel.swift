import SwiftUI

/// The Tools list: small jobs Keyling runs for Jan. A plain list; a second tool
/// is one more case here and one more page in `ToolsSpace`.
enum Tool: String, CaseIterable, Identifiable {
    case androidRelease = "android-release"
    case iosRelease = "ios-release"
    case versionBump = "version-bump"
    case diskSpace = "disk-space"

    var id: String { rawValue }
    /// The selection tag, like "secret:<id>" for secrets.
    var tag: String { "tool:\(rawValue)" }

    init?(tag: String?) {
        guard let tag, tag.hasPrefix("tool:") else { return nil }
        self.init(rawValue: String(tag.dropFirst("tool:".count)))
    }

    var title: String {
        switch self {
        case .androidRelease: "Android release"
        case .iosRelease: "iOS release"
        case .versionBump: "Version"
        case .diskSpace: "Disk space"
        }
    }

    var symbol: String {
        switch self {
        case .androidRelease: "shippingbox.fill"
        case .iosRelease: "paperplane.fill"
        case .versionBump: "number.circle.fill"
        case .diskSpace: "internaldrive.fill"
        }
    }
}

/// A tool's symbol on an accent tile, as Watch's shield sits on its tile.
struct ToolTile: View {
    let symbol: String
    let size: CGFloat

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .fill(Theme.accent.opacity(0.16))
            Image(systemName: symbol)
                .font(.system(size: size * 0.45))
                .foregroundStyle(Theme.accent)
        }
        .frame(width: size, height: size)
    }
}

extension Tool {
    /// One line about where the tool stands, and whether it is busy, for its tab, its Home row and ⌘K.
    @MainActor
    func status(android: AndroidReleaseModel, ios: IOSReleaseModel, bump: VersionBumpModel, disk: DiskSpaceModel) -> (text: String, running: Bool) {
        switch self {
        case .androidRelease:
            if android.isRunning { return (android.phase?.title ?? "Starting…", true) }
            guard let last = android.history.first else { return ("Build and sign my-app", false) }
            switch last.outcome {
            case .signed: return (last.passed ? "\(last.version.name ?? "?") signed" : "\(last.version.name ?? "?"): a check failed", false)
            case .failed: return ("Last build failed", false)
            case .cancelled: return ("Last build cancelled", false)
            }
        case .iosRelease:
            if ios.isRunning { return (ios.phase?.title ?? "Starting…", true) }
            guard let last = ios.history.first else { return ("Archive and upload my-app", false) }
            if last.outcome == .installed { return ("\(last.version.text) on iPhone", false) }
            return ("\(last.version.text): \(last.headline.lowercased())", false)
        case .versionBump:
            return (bump.versions.map { "\($0.name) (\($0.iosBuild))" } ?? "Bump my-app's version", false)
        case .diskSpace:
            let busy = disk.scanning || disk.removing
            guard let free = disk.free else { return ("What takes space, what can go", busy) }
            return ("\(DeleteGuard.size(free.free)) free", busy)
        }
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
    @ObservedObject var release = AndroidReleaseModel.shared
    @ObservedObject var space = DiskSpaceModel.shared
    @ObservedObject var ios = IOSReleaseModel.shared
    @ObservedObject var bump = VersionBumpModel.shared

    var body: some View {
        let status = tool.status(android: release, ios: ios, bump: bump, disk: space)
        HStack(spacing: 10) {
            ToolTile(symbol: tool.symbol, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(tool.title).fontWeight(.medium).lineLimit(1)
                Text(status.text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if status.running { BusyDot() }
        }
        .padding(.vertical, 2)
    }
}

/// The Tools space: four large tabs over the picked tool's page. The tabs pick by selection tag, so
/// ⌘K, Home and the menu bar open a tool the same way.
struct ToolsSpace: View {
    let tool: Tool
    var android = AndroidReleaseModel.shared
    var ios = IOSReleaseModel.shared
    var bump = VersionBumpModel.shared
    var disk = DiskSpaceModel.shared
    let toast: (String) -> Void
    let onPick: (Tool) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(Tool.tabOrder) { item in
                    ToolTab(tool: item, selected: item == tool, android: android, ios: ios, bump: bump, disk: disk) { onPick(item) }
                }
            }
            .padding(.horizontal, Theme.pagePadding)
            .padding(.top, 16)
            .frame(maxWidth: Theme.widePageWidth)
            .frame(maxWidth: .infinity)
            page
                .scrollEdgeEffectStyle(.soft, for: .top)
                .id(tool.tag)
                .transition(.opacity)
        }
    }

    @ViewBuilder
    private var page: some View {
        switch tool {
        case .androidRelease: AndroidReleaseView(model: android, bump: bump, toast: toast)
        case .iosRelease: IOSReleaseView(model: ios, bump: bump, toast: toast)
        case .versionBump: VersionBumpView(model: bump, android: android, ios: ios, toast: toast)
        case .diskSpace: DiskSpaceView(model: disk, toast: toast)
        }
    }
}

extension Tool {
    /// As the design orders the tabs: the two releases, then Version, then Disk space.
    static let tabOrder: [Tool] = [.iosRelease, .androidRelease, .versionBump, .diskSpace]
}

private struct ToolTab: View {
    let tool: Tool
    let selected: Bool
    @ObservedObject var android: AndroidReleaseModel
    @ObservedObject var ios: IOSReleaseModel
    @ObservedObject var bump: VersionBumpModel
    @ObservedObject var disk: DiskSpaceModel
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let status = tool.status(android: android, ios: ios, bump: bump, disk: disk)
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
            .background(selected ? Theme.surface : hovering ? Theme.hover : .clear, in: .rect(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? Theme.accent.opacity(0.45) : Theme.stroke)
            }
            .overlay(alignment: .topTrailing) {
                if status.running { BusyDot().padding(8) }
            }
            .shadow(color: selected ? Theme.accent.opacity(0.12) : .clear, radius: 3)
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .help(status.text)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .onHover { hovering = $0 }
    }
}
