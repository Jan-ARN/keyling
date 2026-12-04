import AppKit

/// The Volt app icon: the keyhole line field, frozen, around a glowing keyhole on a graphite tile.
/// Always Electric blue (the accent's dark stops), whatever accent the Mac building it has picked.
/// Below 128 pixels the field drops to a 9×9 grid of thick strokes and the keyhole grows, so it
/// still reads as a keyhole in the Dock's smallest sizes; at 16 pixels only the keyhole and its glow are left.
/// build.sh runs `keyling __render-icon <dir>` and makes the .icns from it with iconutil.
enum IconRenderer {
    static func writeIconset(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for base in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
                try png(size: base * scale).write(to: directory.appendingPathComponent(name))
            }
        }
    }

    static func png(size: Int) throws -> Data {
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CLIError("could not draw the icon")
        }
        let k = CGFloat(size) / 1024
        // Top-left origin, 1024-point design space.
        ctx.translateBy(x: 0, y: CGFloat(size))
        ctx.scaleBy(x: k, y: -k)
        draw(in: ctx, simple: size < 128, tiny: size <= 16)
        guard let image = ctx.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CLIError("could not encode the icon")
        }
        return data
    }

    private static let accent = rgb(0x3d8bff)
    private static let accent2 = rgb(0x5fb0ff)
    private static let keyhole = "M21 20.6 32 130H-32L-21 20.6A62 62 0 1 1 21 20.6Z"

    private static func draw(in ctx: CGContext, simple: Bool, tiny: Bool) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)
        // macOS icon grid: an 824-point body centred on the 1024-point canvas.
        let body = CGRect(x: 100, y: 100, width: 824, height: 824)
        let tile = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

        if !simple {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: rgb(0x000000, 0.35))
            ctx.addPath(tile)
            ctx.setFillColor(rgb(0x060708))
            ctx.fillPath()
            ctx.restoreGState()
        }

        ctx.saveGState()
        ctx.addPath(tile)
        ctx.clip()
        let graphite = CGGradient(colorsSpace: space, colors: [rgb(0x22262d), rgb(0x060708)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(graphite, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])

        ctx.translateBy(x: 512, y: 500)
        let glow = CGGradient(colorsSpace: space, colors: [accent.copy(alpha: 0.55)!, accent2.copy(alpha: 0)!] as CFArray,
                              locations: [0, 1])!
        ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 0, y: 25), startRadius: 0,
                               endCenter: CGPoint(x: 0, y: 25), endRadius: 250, options: [])

        ctx.setLineCap(.round)
        ctx.setLineWidth(simple ? 16 : 4.5)
        for line in tiny ? [] : field(simple: simple) {
            ctx.setStrokeColor(accent.copy(alpha: line.opacity)!)
            ctx.strokeLineSegments(between: [line.from, line.to])
        }

        let scale: CGFloat = tiny ? 1.9 : simple ? 1.35 : 1.15
        var transform = CGAffineTransform(scaleX: scale, y: scale)
        if let hole = (try? SVGPath.parse(keyhole))?.cgPath.copy(using: &transform) {
            let box = hole.boundingBoxOfPath
            let c = accent.components ?? [0, 0, 0, 1]
            let light = CGColor(srgbRed: c[0] * 0.4 + 0.6, green: c[1] * 0.4 + 0.6, blue: c[2] * 0.4 + 0.6, alpha: 1)
            let fill = CGGradient(colorsSpace: space, colors: [light, accent, accent2] as CFArray, locations: [0, 0.45, 1])!
            ctx.saveGState()
            ctx.addPath(hole)
            ctx.clip()
            ctx.drawLinearGradient(fill, start: CGPoint(x: box.minX, y: box.minY),
                                   end: CGPoint(x: box.minX + box.width * 0.35, y: box.maxY),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            ctx.restoreGState()
        }
        ctx.restoreGState()

        // Thin inner border, like Apple's icons.
        ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 1, dy: 1), cornerWidth: 184, cornerHeight: 184, transform: nil))
        ctx.setStrokeColor(rgb(0xffffff, 0.1))
        ctx.setLineWidth(simple ? 6 : 2)
        ctx.strokePath()
    }

    private struct Line {
        let from, to: CGPoint
        let opacity: CGFloat
    }

    /// The design's iconSvg: short lines along the keyhole's contours, brighter and longer near it.
    private static func field(simple: Bool) -> [Line] {
        let n = simple ? 9 : 25, step: Double = simple ? 74 : 26, half = Double(n - 1) * step / 2, e = 0.01
        var lines: [Line] = []
        for i in 0..<n {
            for j in 0..<n {
                let x = -half + Double(i) * step, y = -half + Double(j) * step + 10
                let d = KeyholeArt.distance(x, y), r = hypot(x, y)
                if d < 6 || r > 330 { continue }
                let nx = KeyholeArt.distance(x + e, y) - KeyholeArt.distance(x - e, y)
                let ny = KeyholeArt.distance(x, y + e) - KeyholeArt.distance(x, y - e)
                let m = hypot(nx, ny) == 0 ? 1 : hypot(nx, ny)
                let tx = -ny / m, ty = nx / m, near = exp(-d / 80)
                let length = (simple ? 22 : 8) * (0.5 + 0.6 * near)
                let opacity = (0.15 + 0.85 * near) * max(0, 1 - r / 340)
                lines.append(Line(from: CGPoint(x: x - tx * length, y: y - ty * length),
                                  to: CGPoint(x: x + tx * length, y: y + ty * length), opacity: opacity))
            }
        }
        return lines
    }

    private static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }
}
