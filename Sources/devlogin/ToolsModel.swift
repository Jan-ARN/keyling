import SwiftUI

/// The Tools section of the sidebar: small jobs Keyling runs for Jan. A plain list; a second tool
/// is one more case here and one more page in `ToolPage`.
enum Tool: String, CaseIterable, Identifiable {
    case androidRelease = "android-release"
    case iosRelease = "ios-release"
    case versionBump = "version-bump"
    case diskSpace = "disk-space"

    var id: String { rawValue }
    /// The sidebar selection tag, like "secret:<id>" for secrets.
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

struct ToolRow: View {
    let tool: Tool
    @ObservedObject var release = AndroidReleaseModel.shared
    @ObservedObject var space = DiskSpaceModel.shared
    @ObservedObject var ios = IOSReleaseModel.shared
    @ObservedObject var bump = VersionBumpModel.shared

    var body: some View {
        HStack(spacing: 10) {
            ToolTile(symbol: tool.symbol, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(tool.title).fontWeight(.medium).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if running {
                Circle()
                    .fill(Theme.accent)
                    .frame(width: 8, height: 8)
                    .phaseAnimator([1.0, 0.35]) { content, o in content.opacity(o) } animation: { _ in .easeInOut(duration: 0.8) }
                    .help("Building")
            }
        }
        .padding(.vertical, 2)
    }

    private var running: Bool {
        switch tool {
        case .androidRelease: release.isRunning
        case .iosRelease: ios.isRunning
        case .versionBump: false
        case .diskSpace: space.scanning || space.removing
        }
    }

    private var subtitle: String {
        switch tool {
        case .androidRelease:
            if release.isRunning { return release.phase?.title ?? "Starting…" }
            guard let last = release.history.first else { return "Build and sign my-app" }
            switch last.outcome {
            case .signed: return last.passed ? "\(last.version.name ?? "?") signed" : "\(last.version.name ?? "?"): a check failed"
            case .failed: return "Last build failed"
            case .cancelled: return "Last build cancelled"
            }
        case .iosRelease:
            if ios.isRunning { return ios.phase?.title ?? "Starting…" }
            guard let last = ios.history.first else { return "Archive and upload my-app" }
            return "\(last.version.text): \(last.headline.lowercased())"
        case .versionBump:
            return bump.versions.map(VersionBumpModel.text) ?? "Bump my-app's version"
        case .diskSpace:
            guard let free = space.free else { return "What takes space, what can go" }
            return "\(DeleteGuard.size(free.free)) free"
        }
    }
}

/// The detail page for a tool.
struct ToolPage: View {
    let tool: Tool
    var release = AndroidReleaseModel.shared
    let toast: (String) -> Void

    var body: some View {
        switch tool {
        case .androidRelease: AndroidReleaseView(model: release, toast: toast)
        case .iosRelease: IOSReleaseView(model: IOSReleaseModel.shared, toast: toast)
        case .versionBump: VersionBumpView(model: VersionBumpModel.shared, toast: toast)
        case .diskSpace: DiskSpaceView(model: DiskSpaceModel.shared, toast: toast)
        }
    }
}
