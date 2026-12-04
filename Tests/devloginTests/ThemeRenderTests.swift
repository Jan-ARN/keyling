import AppKit
import SwiftUI
import XCTest
@testable import devlogin

/// Draws the theme on a few views, the keyhole art in every state and the brand icons, in dark and
/// light and each accent, for a look by eye. Skipped unless KEYLING_RENDER=1:
///
///     KEYLING_RENDER=1 KEYLING_RENDER_DIR=/tmp/k swift test --filter ThemeRenderTests
@MainActor
final class ThemeRenderTests: XCTestCase {
    private func folder() throws -> URL {
        guard ProcessInfo.processInfo.environment["KEYLING_RENDER"] == "1" else { throw XCTSkip("set KEYLING_RENDER=1") }
        let path = ProcessInfo.processInfo.environment["KEYLING_RENDER_DIR"] ?? NSTemporaryDirectory() + "keyling-renders"
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        _ = NSApplication.shared
        return url
    }

    override func tearDown() {
        AccentChoice.override = nil
        super.tearDown()
    }

    private func write(_ view: some View, dark: Bool, to url: URL) throws {
        let scheme: ColorScheme = dark ? .dark : .light
        // Outermost, so the background resolves in the scheme too.
        let content = view
            .tint(Theme.accent)
            .background(Theme.background)
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let tiff = try XCTUnwrap(renderer.nsImage?.tiffRepresentation)
        try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])).write(to: url)
    }

    /// ImageRenderer leaves a ScrollView empty; a hosting view with no window draws it.
    private func writeHosted(_ view: some View, size: CGSize, dark: Bool, to url: URL) throws {
        let host = NSHostingView(rootView: view
            .tint(Theme.accent)
            .background(Theme.background)
            .environment(\.colorScheme, dark ? .dark : .light))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
    }

    func testRender() throws {
        let dir = try folder()
        let secrets = RenderPagesTests.secrets
        for accent in AccentChoice.allCases {
            AccentChoice.override = accent
            for dark in [true, false] {
                let suffix = "\(accent.rawValue)-\(dark ? "dark" : "light")"
                try write(Self.kit(secrets: secrets), dark: dark, to: dir.appendingPathComponent("kit-\(suffix).png"))
                try write(Self.art, dark: dark, to: dir.appendingPathComponent("art-\(suffix).png"))
                guard accent == .blue else { continue }
                try writeHosted(AppearanceSettings(), size: CGSize(width: 380, height: 200), dark: dark,
                                to: dir.appendingPathComponent("settings-\(dark ? "dark" : "light").png"))
                try write(Self.brands, dark: dark, to: dir.appendingPathComponent("brands-\(dark ? "dark" : "light").png"))
                let ios = IOSReleaseView(model: IOSReleaseModel(preview: ReleaseFixtures.checkouts), toast: { _ in })
                try writeHosted(ios, size: CGSize(width: 620, height: 900), dark: dark,
                                to: dir.appendingPathComponent("ios-release-\(suffix).png"))
            }
        }
    }

    /// Shared pieces: section, card, rows, pill picker, buttons, badges, the secret hero.
    private static func kit(secrets: [SecretOps.Info]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            SecretHero(secret: secrets[0]) {}
            SecretHero(secret: secrets[1]) {}
            FormSection("Unlocking", symbol: "lock.open") {
                FormRow("Environment") { EnvironmentPicker(selection: .constant(.dev)) }
                RowDivider()
                FormRow("Badges") {
                    HStack { EnvBadge(environment: .dev, large: true); EnvBadge(environment: .prod, large: true) }
                }
                RowDivider()
                FormRow("Window") { WindowPresetPicker(minutes: .constant(15), allowsZero: false) }
                RowNote(text: "This token expires in 3 days", systemImage: "exclamationmark.triangle.fill", color: Theme.warning)
            }
            HStack {
                Button("Save") {}.buttonStyle(.accent)
                Text("accent text").foregroundStyle(Theme.accent)
                Text("muted").foregroundStyle(Theme.muted)
                Text("dev").foregroundStyle(Theme.dev)
                Text("prod").foregroundStyle(Theme.prod)
            }
        }
        .padding(24)
        .frame(width: 620)
    }

    private static var art: some View {
        let shapes: [(String, FieldShape, Color?)] = [("keyhole", .keyhole, nil), ("shield", .shield, Theme.ok), ("person", .person, nil)]
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(shapes, id: \.0) { name, shape, breath in
                HStack(spacing: 8) {
                    ForEach(FieldArt.State.allCases, id: \.self) { state in
                        VStack {
                            FieldArt(shape, state: state, breath: breath, still: 4.2).frame(width: 220, height: 220)
                            Text("\(name) \(FieldArt.label(state))").font(.caption).foregroundStyle(Theme.muted)
                        }
                    }
                    VStack(spacing: 8) {
                        FieldArt(shape, state: .locked, breath: breath, still: 4.2).frame(width: 120, height: 120)
                        FieldArt(shape, state: .working, breath: breath, still: 4.2).frame(width: 64, height: 64)
                    }
                }
            }
        }
        .padding(16)
    }

    private static var brands: some View {
        let columns = Array(repeating: GridItem(.fixed(64)), count: 6)
        return LazyVGrid(columns: columns, spacing: 14) {
            ForEach(BrandIcons.all) { brand in
                VStack(spacing: 4) {
                    BrandIcon(brand).frame(width: 28, height: 28)
                    Text(brand.title).font(.system(size: 9)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                .frame(width: 64)
                .padding(.vertical, 6)
                .background(Theme.surface, in: .rect(cornerRadius: 8))
            }
        }
        .foregroundStyle(Theme.text)
        .padding(16)
        .frame(width: 480)
    }
}
