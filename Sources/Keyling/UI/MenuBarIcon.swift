import AppKit
import SwiftUI

/// What the status item shows, one layer per fact so any mix stays readable: the shield's shape
/// says locked (solid) or unlocked (outline, with the count from two on), a dot top right says
/// GitHub actions wait for the user, two bars bottom right say Watch's banners are paused, and a
/// red shield with "!" says Watch raised an alert the user has not looked at.
struct MenuBarGlyph: Equatable {
    var unlocked = 0
    var isQueued = false
    var hasAlert = false
    var isPaused = false

    /// 18 points, drawn at whatever scale the bar asks for. A template image except while Watch
    /// alerts: then it stays red until the user opens Watch, so it is seen on any wallpaper.
    var image: NSImage {
        let glyph = self
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            glyph.draw(in: ctx)
            return true
        }
        image.isTemplate = !hasAlert
        return image
    }

    private func draw(in ctx: CGContext) {
        let ink = hasAlert ? NSColor.systemRed : NSColor.black
        ctx.setFillColor(ink.cgColor)
        ctx.setStrokeColor(ink.cgColor)
        ctx.saveGState()
        // Badges sit in a notch cut out of the shield, so they read apart from it at 16 px.
        let cut = CGMutablePath()
        cut.addRect(CGRect(x: 0, y: 0, width: 18, height: 18))
        if isQueued { cut.addEllipse(in: ShieldGlyph.queueBadge.insetBy(dx: -1.2, dy: -1.2)) }
        if isPaused { cut.addRect(ShieldGlyph.pauseBadge.insetBy(dx: -1.2, dy: -1.2)) }
        ctx.addPath(cut)
        ctx.clip(using: .evenOdd)
        if hasAlert {
            ctx.addPath(ShieldGlyph.solid)
            ctx.addPath(ShieldGlyph.exclamation)
            ctx.fillPath(using: .evenOdd)
        } else if unlocked == 0 {
            ctx.addPath(ShieldGlyph.solid)
            ctx.addPath(ShieldGlyph.keyhole)
            ctx.fillPath(using: .evenOdd)
        } else {
            ctx.addPath(ShieldGlyph.outline)
            ctx.setLineWidth(1.5)
            ctx.setLineJoin(.round)
            ctx.strokePath()
            if unlocked == 1 {
                ctx.addPath(ShieldGlyph.keyhole)
                ctx.fillPath()
            } else {
                drawCount(ink)
            }
        }
        ctx.restoreGState()
        if isQueued { ctx.fillEllipse(in: ShieldGlyph.queueBadge) }
        if isPaused {
            let bars = ShieldGlyph.pauseBadge
            ctx.fill(CGRect(x: bars.minX, y: bars.minY, width: 1.5, height: bars.height))
            ctx.fill(CGRect(x: bars.maxX - 1.5, y: bars.minY, width: 1.5, height: bars.height))
        }
    }

    /// "2" to "9" inside the outline, "+" for more: the menu lists them all.
    private func drawCount(_ ink: NSColor) {
        let text = unlocked > 9 ? "+" : "\(unlocked)"
        let font = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .bold)
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink])
        let size = string.size()
        string.draw(at: CGPoint(x: 9 - size.width / 2, y: 8.6 - size.height / 2))
    }

    /// For the tooltip and VoiceOver: everything the icon says, in words, plus the time left.
    static func describe(grants: [GrantInfo], waiting: Int, hasAlert: Bool, pausedUntil: String?, now: Date = Date()) -> String {
        var parts: [String]
        if let soonest = grants.map(\.until).min() {
            parts = ["Keyling: \(grants.count) unlocked, next locks in \(MenuBarLock.long(soonest.timeIntervalSince(now))) at most"]
        } else {
            parts = ["Keyling: locked"]
        }
        if waiting > 0 { parts.append("\(Plural.count(waiting, "GitHub action")) waiting for you") }
        if hasAlert { parts.append("Watch has warnings") }
        if let pausedUntil { parts.append("Watch banners paused until \(pausedUntil)") }
        return parts.joined(separator: ", ")
    }
}

/// The menu-bar shield's paths, in the design's 18-point space (y down).
private enum ShieldGlyph {
    static let solid = path("M9 1.5 15 3.8V8.6C15 12.4 12.4 15 9 16.5 5.6 15 3 12.4 3 8.6V3.8Z")
    static let outline = path("M9 2.3 14.25 4.3V8.6C14.25 11.9 12 14.2 9 15.6 6 14.2 3.75 11.9 3.75 8.6V4.3Z")
    static let keyhole = path("M10 9.1V12H8V9.1A1.8 1.8 0 1 1 10 9.1Z")
    static let exclamation = path("M8 4.5H10V10H8ZM9 11.5A1 1 0 1 0 9 13.5 1 1 0 1 0 9 11.5Z")
    static let queueBadge = CGRect(x: 12, y: 0.5, width: 5.5, height: 5.5)
    static let pauseBadge = CGRect(x: 13, y: 12, width: 4.5, height: 5.5)

    private static func path(_ d: String) -> CGPath { ((try? SVGPath.parse(d)) ?? Path()).cgPath }
}
