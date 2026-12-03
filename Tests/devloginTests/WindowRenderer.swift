import AppKit
import SwiftUI
import XCTest
@testable import devlogin

/// Draws a view in a real, invisible window as the app shows it (lists and scroll views stay empty
/// without one) and writes a PNG at 2x.
@MainActor
enum WindowRenderer {
    static func render(_ view: AnyView, store: Store, size: CGSize, dark: Bool, scrolledToBottom: Bool = false, to url: URL) throws {
        let root = view
            .environmentObject(store)
            .tint(Theme.accent)
            .preferredColorScheme(dark ? .dark : .light)
            .frame(minWidth: min(860, size.width), minHeight: min(580, size.height)) // as KeylingApp
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -20000, y: -20000), size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        // As .windowStyle(.hiddenTitleBar): no title, a see-through title bar over the content.
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        let host = NSHostingView(rootView: root)
        // As in the app: the window keeps its size; only a minimum the content can't go below grows it.
        host.sizingOptions = [.minSize]
        window.contentView = host
        window.setContentSize(size)
        // Lists only draw rows once the window is on screen: invisible and off to the side.
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        window.setFrameOrigin(CGPoint(x: -20000, y: -20000))
        // Pixel tiles build up over 0.5 s and the layout settles after a few passes.
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        if scrolledToBottom, let content = window.contentView {
            var scrolls: [NSView] = []
            collect(in: content, into: &scrolls) { $0 is NSScrollView && "\(type(of: $0))" == "HostingScrollView" }
            for case let scroll as NSScrollView in scrolls {
                guard let doc = scroll.documentView else { continue }
                let y = doc.isFlipped ? max(doc.bounds.height - scroll.contentView.bounds.height, 0) : 0
                scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        }
        let frame = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
        frame.layoutSubtreeIfNeeded()
        let bounds = frame.bounds
        let scale: CGFloat = 2
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale),
                                                 pixelsHigh: Int(bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = bounds.size
        frame.cacheDisplay(in: bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        window.orderOut(nil)
        window.close()
    }

    private static func collect(in view: NSView, into out: inout [NSView], where match: (NSView) -> Bool) {
        if match(view) { out.append(view); return }
        for sub in view.subviews { collect(in: sub, into: &out, where: match) }
    }
}
