import AppKit
import SwiftUI

/// A small grid of colored pixels. Shared by the SwiftUI views and the app-icon renderer.
struct PixelSprite {
    let width: Int
    let height: Int
    let pixels: [CGColor?]

    func color(x: Int, y: Int) -> CGColor? { pixels[y * width + x] }

    /// Builds a sprite from rows of characters, one character per pixel. Unknown characters are transparent.
    init(art: [String], palette: [Character: CGColor]) {
        let rows = art.map(Array.init)
        let w = rows.map(\.count).max() ?? 0
        width = w
        height = rows.count
        pixels = rows.flatMap { row in
            (0..<w).map { x in x < row.count ? palette[row[x]] : nil }
        }
    }

    init(width: Int, height: Int, pixels: [CGColor?]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// Draws each pixel as a square in a top-left-origin coordinate space. `reveal` (0...1) lets pixels
    /// pop in along a diagonal sweep, for the build-up animation.
    func draw(pixelSize s: CGFloat, origin: CGPoint = .zero, reveal: Double = 1, fill: (CGRect, CGColor) -> Void) {
        let span = Double(width + height)
        for y in 0..<height {
            for x in 0..<width {
                guard let c = color(x: x, y: y) else { continue }
                var size = s
                if reveal < 1 {
                    let start = Double(x + y) / span * 0.7
                    let t = min(max((reveal - start) / 0.3, 0), 1)
                    if t <= 0 { continue }
                    size = s * CGFloat(1 - pow(1 - t, 3))
                }
                let inset = (s - size) / 2
                fill(CGRect(x: origin.x + CGFloat(x) * s + inset, y: origin.y + CGFloat(y) * s + inset, width: size, height: size), c)
            }
        }
    }
}

private func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

enum Sprites {
    static let gold: [Character: CGColor] = [
        "K": rgb(0x2a1a0e), "L": rgb(0xffe58a), "Y": rgb(0xf6b830), "D": rgb(0xc57a17),
        "S": rgb(0x18223a), "E": rgb(0x5ef2ff), "W": rgb(0xffffff), "P": rgb(0xff8fb1), "s": rgb(0xffe58a, 0.9), "e": rgb(0x3b6d78),
    ]

    /// The app mascot, Keyling: a key whose round bow is a face with shiny eyes and rosy cheeks.
    /// Used for the icon, headers and empty states.
    static let robotKey = PixelSprite(art: mascotArt(awake: true, sparkles: true), palette: gold)

    /// The same mascot asleep (eyes shut), for locked things and logins agents may not use.
    static let robotKeyAsleep = PixelSprite(art: mascotArt(awake: false, sparkles: false), palette: gold)

    private static func mascotArt(awake: Bool, sparkles: Bool) -> [String] {
        let s0 = sparkles ? "..........s..." : ""
        let s1 = sparkles ? ".........sWs.." : ""
        let s2 = sparkles ? "..........s..." : ""
        return [
            "....KKKKKK....",
            "..KKLLLLLLKK..",
            ".KLLYYYYYYYDK." + s0,
            ".KLYYYYYYYYYDK" + s1,
            awake ? "KLYYSWYYYSWYDK" + s2 : "KLYYYYYYYYYYDK" + s2,
            (awake ? "KLYYSSYYYSSYDK" : "KLYYSSYYYSSYDK") + "KKKKKKKKKKKKKK",
            "KLYPYYSYSYYPDD" + "LLLLLLLLLLLLLK",
            "KLYPYYYSYYYPDD" + "YYYYYYYYYYYYYK",
            ".KDYYYYYYYYDDD" + "DDDDDDDDDDDDDK",
            ".KDDDDDDDDDDK." + "KKKKKKKDKKKDDK",
            "..KKDDDDDDKK.." + "......KDK.KDDK",
            "....KKKKKK...." + "......KKK.KKKK",
        ]
    }

    /// A one-color Keyling for the menu bar (drawn as a template image). Eyes open while unlocked.
    static func menuBarArt(awake: Bool) -> [String] {
        [
            "..KKKK..........",
            ".KKKKKK.........",
            awake ? "KK.KK.KK........" : "KKKKKKKK........",
            awake ? "KK.KK.KKKKKKKKKK" : "KK.KK.KKKKKKKKKK",
            "KKKKKKKKKKKKKKKK",
            "KKK..KKK....K.KK",
            ".KKKKKK.....K.KK",
            "..KKKK..........",
        ]
    }

    /// Little robot head shown next to the agent-access switch. `blink` closes the eyes for a frame.
    static func robot(awake: Bool, blink: Bool = false) -> PixelSprite {
        let open = awake && !blink
        return PixelSprite(art: [
            "....KK....",
            awake ? "....EE...." : "....SS....",
            "..KKKKKK..",
            ".KLLLLLYK.",
            ".KYSSSSDK.",
            open ? ".KYESSEDK." : ".KYSSSSDK.",
            awake ? ".KYESSEDK." : ".KYeSSeDK.", // a lone lower row reads as closed eyes
            ".KYSSSSDK.",
            ".KDDDDDDK.",
            "..KKKKKK..",
        ], palette: gold)
    }

    /// Padlock for secrets, drawn in the mascot's gold. Open: the shackle lifts and the keyhole glows.
    /// Both states are the same size, so swapping them doesn't shift the layout.
    static func lock(open: Bool) -> PixelSprite {
        let hole = open ? "E" : "S"
        let shackle = open
            ? ["....KKKK....", "...KDDDDK...", "..KDKKKKDK..", "..KDK..KDK..", "..KDK..KKK..", "..KDK......."]
            : ["............", "....KKKK....", "...KDDDDK...", "..KDKKKKDK..", "..KDK..KDK..", "..KDK..KDK.."]
        return PixelSprite(art: shackle + [
            ".KKKKKKKKKK.",
            ".KLLLLLLLYK.",
            ".KLYY\(hole)\(hole)YYDK.",
            ".KLYY\(hole)\(hole)YYDK.",
            ".KLYYYYYYDK.",
            ".KDDDDDDDDK.",
            ".KKKKKKKKKK.",
        ], palette: gold)
    }

    /// Deterministic "space invader" avatar for an account id: mirrored random body, shaded, with an outline.
    static func avatar(seed: String) -> PixelSprite {
        var rng = SplitMix64(seed: fnv1a(seed))
        let hue = Double(rng.next() % 360) / 360
        let half = 4, body = 7, size = body + 2 // body is 7 wide (3 + center + 3), plus 1px outline each side
        var filled = Array(repeating: false, count: body * body)
        for y in 0..<body {
            for x in 0..<half {
                let on = rng.next() % 100 < 52
                filled[y * body + x] = on
                filled[y * body + (body - 1 - x)] = on
            }
        }
        for y in 1..<(body - 1) { filled[y * body + 3] = true }
        // Eyes are carved out so every avatar has a face.
        let eyes = [(2, 2), (4, 2)]
        for (x, y) in eyes { filled[y * body + x] = true }

        func shade(_ b: CGFloat, _ s: CGFloat = 0.62) -> CGColor {
            NSColor(hue: hue, saturation: s, brightness: b, alpha: 1).cgColor
        }
        var pixels = [CGColor?](repeating: nil, count: size * size)
        func isOn(_ x: Int, _ y: Int) -> Bool {
            x >= 0 && y >= 0 && x < body && y < body && filled[y * body + x]
        }
        for y in 0..<size {
            for x in 0..<size {
                let bx = x - 1, by = y - 1
                if isOn(bx, by) {
                    if eyes.contains(where: { $0 == (bx, by) }) {
                        pixels[y * size + x] = rgb(0x10131f)
                    } else {
                        let top = !isOn(bx, by - 1), bottom = !isOn(bx, by + 1)
                        pixels[y * size + x] = top ? shade(1, 0.38) : bottom ? shade(0.62) : shade(0.9)
                    }
                } else if isOn(bx - 1, by) || isOn(bx + 1, by) || isOn(bx, by - 1) || isOn(bx, by + 1) {
                    pixels[y * size + x] = shade(0.28, 0.7)
                }
            }
        }
        return PixelSprite(width: size, height: size, pixels: pixels)
    }

    /// Sparkle pixels float free, so they get no drop shadow.
    static func isSparkle(_ color: CGColor) -> Bool {
        color == gold["s"] || color == gold["W"]
    }

    static func hue(seed: String) -> Double {
        var rng = SplitMix64(seed: fnv1a(seed))
        return Double(rng.next() % 360) / 360
    }
}

private func fnv1a(_ s: String) -> UInt64 {
    s.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
}

struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
}

/// Renders a sprite crisply at any size. Animate `reveal` from 0 to 1 for the pixel build-up effect.
struct PixelSpriteView: View, Animatable {
    let sprite: PixelSprite
    var reveal: Double = 1
    var shadow = false

    var animatableData: Double {
        get { reveal }
        set { reveal = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let s = min(size.width / CGFloat(sprite.width), size.height / CGFloat(sprite.height))
            let origin = CGPoint(x: (size.width - s * CGFloat(sprite.width)) / 2,
                                 y: (size.height - s * CGFloat(sprite.height)) / 2)
            if shadow {
                sprite.draw(pixelSize: s, origin: CGPoint(x: origin.x + s * 0.6, y: origin.y + s * 0.6), reveal: reveal) { rect, color in
                    guard !Sprites.isSparkle(color) else { return }
                    context.fill(Path(rect), with: .color(.black.opacity(0.22)))
                }
            }
            sprite.draw(pixelSize: s, origin: origin, reveal: reveal) { rect, color in
                // Overlap by a hair so no seams show between pixels.
                context.fill(Path(rect.insetBy(dx: -0.25, dy: -0.25)), with: .color(Color(cgColor: color)))
            }
        }
        .aspectRatio(CGFloat(sprite.width) / CGFloat(sprite.height), contentMode: .fit)
    }
}

// MARK: - App icon

enum IconRenderer {
    /// Writes a complete .iconset (all sizes macOS asks for) into `directory`.
    static func writeIconset(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for base in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let px = base * scale
                let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
                try png(size: px).write(to: directory.appendingPathComponent(name))
            }
        }
    }

    private static func png(size: Int) throws -> Data {
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let k = CGFloat(size) / 1024
        // Top-left origin, 1024-point design space.
        ctx.translateBy(x: 0, y: CGFloat(size))
        ctx.scaleBy(x: k, y: -k)
        draw(in: ctx)
        guard let data = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:]) else {
            throw CLIError("could not encode icon")
        }
        return data
    }

    private static func draw(in ctx: CGContext) {
        // macOS icon grid: 824pt body centered on a 1024pt canvas.
        let body = CGRect(x: 100, y: 100, width: 824, height: 824)
        let squircle = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: rgb(0x000000, 0.35))
        ctx.addPath(squircle)
        ctx.setFillColor(rgb(0x1b1446))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(squircle)
        ctx.clip()
        let bg = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                            colors: [rgb(0x7b5cff), rgb(0x3a2a9e), rgb(0x140f38)] as CFArray,
                            locations: [0, 0.55, 1])!
        ctx.drawLinearGradient(bg, start: CGPoint(x: 180, y: 100), end: CGPoint(x: 844, y: 924), options: [])

        // Soft cyan glow behind the mascot.
        let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: [rgb(0x5ef2ff, 0.35), rgb(0x5ef2ff, 0)] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 400, y: 470), startRadius: 0,
                               endCenter: CGPoint(x: 400, y: 470), endRadius: 380, options: [])

        // Pixel starfield and a dithered horizon, both snapped to the sprite's pixel grid.
        let p: CGFloat = 22
        var rng = SplitMix64(seed: 42)
        for _ in 0..<26 {
            let x = CGFloat(rng.next() % 36) * p + 100, y = CGFloat(rng.next() % 36) * p + 100
            ctx.setFillColor(rgb(0xffffff, CGFloat(rng.next() % 40 + 15) / 100))
            ctx.fill(CGRect(x: x, y: y, width: p * 0.5, height: p * 0.5))
        }
        for row in 0..<6 {
            for col in 0..<38 where (col + row) % 2 == 0 && Int(rng.next() % 6) < 6 - row {
                ctx.setFillColor(rgb(0x5ef2ff, 0.10))
                ctx.fill(CGRect(x: CGFloat(col) * p + 100, y: 924 - CGFloat(row + 1) * p, width: p, height: p))
            }
        }

        // Glass-like top sheen.
        let sheen = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                               colors: [rgb(0xffffff, 0.22), rgb(0xffffff, 0)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 420), options: [])
        ctx.restoreGState()

        // The mascot, with a hard one-pixel drop shadow.
        let sprite = Sprites.robotKey
        let m: CGFloat = 26
        let origin = CGPoint(x: (1024 - m * CGFloat(sprite.width)) / 2, y: (1024 - m * CGFloat(sprite.height)) / 2 + m)
        sprite.draw(pixelSize: m, origin: CGPoint(x: origin.x + m, y: origin.y + m)) { rect, color in
            guard !Sprites.isSparkle(color) else { return }
            ctx.setFillColor(rgb(0x0a0720, 0.45))
            ctx.fill(rect)
        }
        sprite.draw(pixelSize: m, origin: origin) { rect, color in
            ctx.setFillColor(color)
            ctx.fill(rect.insetBy(dx: -0.3, dy: -0.3))
        }

        // Thin inner border, like Apple's icons.
        ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 2, dy: 2), cornerWidth: 183, cornerHeight: 183, transform: nil))
        ctx.setStrokeColor(rgb(0xffffff, 0.18))
        ctx.setLineWidth(4)
        ctx.strokePath()
    }
}
