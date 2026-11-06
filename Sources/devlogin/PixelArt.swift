import AppKit
import SwiftUI

/// A small grid of colored pixels. Shared by the SwiftUI views and the app-icon renderer.
struct PixelSprite {
    let width: Int
    let height: Int
    let pixels: [CGColor?]
    /// The point (in sprite pixels) that layout puts in the middle. The box centre, unless
    /// `opticallyCentred()` moved it.
    private(set) var anchor: CGPoint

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
        anchor = CGPoint(x: CGFloat(w) / 2, y: CGFloat(rows.count) / 2)
    }

    init(width: Int, height: Int, pixels: [CGColor?]) {
        self.width = width
        self.height = height
        self.pixels = pixels
        anchor = CGPoint(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
    }

    /// A lopsided sprite (the key: a heavy round bow on the left, a thin shaft low on the right)
    /// looks off-centre when its box is centred. This anchors it halfway between the box centre
    /// and the centre of mass of its pixels (sparkles left out), where the eye puts its middle.
    func opticallyCentred(towardsMass weight: CGFloat = 0.5) -> PixelSprite {
        var sumX: CGFloat = 0, sumY: CGFloat = 0, count: CGFloat = 0
        for y in 0..<height {
            for x in 0..<width {
                guard let c = color(x: x, y: y), !Sprites.isSparkle(c) else { continue }
                sumX += CGFloat(x) + 0.5
                sumY += CGFloat(y) + 0.5
                count += 1
            }
        }
        guard count > 0 else { return self }
        var copy = self
        let box = CGPoint(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        copy.anchor = CGPoint(x: box.x + (sumX / count - box.x) * weight, y: box.y + (sumY / count - box.y) * weight)
        return copy
    }

    /// The same sprite anchored like `other`, so different faces of one character never jump.
    func anchored(like other: PixelSprite) -> PixelSprite {
        var copy = self
        copy.anchor = other.anchor
        return copy
    }

    /// The box layout fits: symmetric around the anchor, plus `margin` sprite pixels on each side.
    /// A drop shadow offset by `shadow` pixels counts as half weight, so sprite and shadow sit
    /// centred together.
    func layoutBox(margin: CGFloat = 0, shadow: CGFloat = 0) -> CGSize {
        let c = CGPoint(x: anchor.x + shadow / 2, y: anchor.y + shadow / 2)
        let halfW = max(c.x, CGFloat(width) + shadow - c.x) + margin
        let halfH = max(c.y, CGFloat(height) + shadow - c.y) + margin
        return CGSize(width: halfW * 2, height: halfH * 2)
    }

    /// Pixel size and top-left origin that fit the sprite into `size` with its anchor (and half
    /// its shadow) in the middle.
    func layout(in size: CGSize, margin: CGFloat = 0, shadow: CGFloat = 0) -> (pixel: CGFloat, origin: CGPoint) {
        let box = layoutBox(margin: margin, shadow: shadow)
        let s = min(size.width / box.width, size.height / box.height)
        return (s, CGPoint(x: size.width / 2 - (anchor.x + shadow / 2) * s, y: size.height / 2 - (anchor.y + shadow / 2) * s))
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
    /// Every face shares the sleeping one's anchor: it has no sparkles or eye shine to skew it.
    static let robotKey = PixelSprite(art: mascotArt(awake: true, sparkles: true), palette: gold).anchored(like: robotKeyAsleep)

    /// Awake, mid-blink: eyes shut, sparkles kept, so only the eyes change.
    static let robotKeyBlink = PixelSprite(art: mascotArt(awake: false, sparkles: true), palette: gold).anchored(like: robotKeyAsleep)

    /// The same mascot asleep (eyes shut), for locked things and logins agents may not use.
    static let robotKeyAsleep = PixelSprite(art: mascotArt(awake: false, sparkles: false), palette: gold).opticallyCentred()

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

    /// A one-color Keyling for the menu bar (drawn as a template image, one point per pixel):
    /// a round face with a key shaft. Eyes open while unlocked, shut while locked.
    static func menuBarArt(awake: Bool) -> [String] {
        [
            "....KKKKK................",
            "..KKKKKKKKK..............",
            ".KKKKKKKKKKK.............",
            ".KKKKKKKKKKK.............",
            awake ? "KKK..KKK..KKK............" : "KKKKKKKKKKKKK............",
            (awake ? "KKK..KKK..KKK" : "KKK..KKK..KKK") + "KKKKKKKKKKKK",
            "KKKKKKKKKKKKKKKKKKKKKKKKK",
            "KKKK.KKK.KKKKKKKKKKKKKKKK",
            "KKKKK...KKKKK....KK..KKKK",
            ".KKKKKKKKKKK.....KK..KKKK",
            ".KKKKKKKKKKK.........KKKK",
            "..KKKKKKKKK..............",
            "....KKKKK................",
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

    /// The z's of a sleeping Keyling.
    static let snooze = PixelSprite(art: ["ZZZZ", "..Z.", ".Z..", "ZZZZ"], palette: ["Z": MascotColors.snooze])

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
        let offset: CGFloat = shadow ? PixelSpriteView.shadowOffset : 0
        let box = sprite.layoutBox(shadow: offset)
        Canvas { context, size in
            let (s, origin) = sprite.layout(in: size, shadow: offset)
            PixelSpriteView.draw(sprite, in: context, pixel: s, origin: origin, reveal: reveal, shadow: shadow)
        }
        .aspectRatio(box.width / box.height, contentMode: .fit)
    }

    /// The drop shadow's offset, in sprite pixels.
    static let shadowOffset: CGFloat = 0.6

    static func draw(_ sprite: PixelSprite, in context: GraphicsContext, pixel s: CGFloat, origin: CGPoint,
                     reveal: Double = 1, shadow: Bool) {
        if shadow {
            let o = CGPoint(x: origin.x + s * shadowOffset, y: origin.y + s * shadowOffset)
            sprite.draw(pixelSize: s, origin: o, reveal: reveal) { rect, color in
                guard !Sprites.isSparkle(color) else { return }
                context.fill(Path(rect), with: .color(.black.opacity(0.22)))
            }
        }
        sprite.draw(pixelSize: s, origin: origin, reveal: reveal) { rect, color in
            // Overlap by a hair so no seams show between pixels.
            context.fill(Path(rect.insetBy(dx: -0.25, dy: -0.25)), with: .color(Color(cgColor: color)))
        }
    }
}

// MARK: - Animated mascot

/// Colours of the black-and-amber theme used here. Local on purpose: merge into Theme.swift
/// (Theme.amber, Theme.amberDeep, Theme.ink) once it exists, and point these at it.
enum MascotColors {
    /// Tile behind the mascot: a warm amber, darker than the key's own gold so the key still reads.
    static let tileTop = rgb(0xf29a1e)
    static let tileBottom = rgb(0xc4620a)
    /// The app icon's black body and the amber glow behind the mascot.
    static let iconTop = rgb(0x26211b)
    static let iconBottom = rgb(0x050505)
    static let glow = rgb(0xffb020)
    /// The z's of a sleeping Keyling: its own outline colour.
    static let snooze = rgb(0x2a1a0e)
}

/// One frame of the mascot: which face, how far it is nudged, and where the z's are.
struct MascotPose: Equatable {
    var awake: Bool
    var blink = false
    /// Sideways nudge in sprite pixels (the unlock wiggle).
    var dx: CGFloat = 0
    /// 0..<1 through the z's drift while asleep; nil draws none.
    var snooze: Double?

    static let wiggle: [CGFloat] = [-1, 1, -1, 1, 0]
    static let wiggleStep = 0.09
    static let blinkEvery = 4.5
    static let blinkLength = 0.14
    static let snoozeCycle = 3.2

    /// The pose at `time`. Blinks every few seconds while awake, wiggles right after an unlock,
    /// and lets z's drift up while asleep.
    static func at(_ time: Date, awake: Bool, wiggleFrom: Date?) -> MascotPose {
        let t = time.timeIntervalSinceReferenceDate
        guard awake else { return MascotPose(awake: false, snooze: t.truncatingRemainder(dividingBy: snoozeCycle) / snoozeCycle) }
        var pose = MascotPose(awake: true)
        if let wiggleFrom {
            let step = Int(time.timeIntervalSince(wiggleFrom) / wiggleStep)
            if step >= 0, step < wiggle.count { pose.dx = wiggle[step] }
        }
        pose.blink = pose.dx == 0 && t.truncatingRemainder(dividingBy: blinkEvery) < blinkLength
        return pose
    }
}

/// Keyling, alive: blinks every few seconds while awake, z's drift up while asleep, and a short
/// wiggle when it wakes (an unlock). With Reduce Motion on it holds still.
/// `pose` pins one frame (for previews and tests).
struct AnimatedMascot: View {
    let awake: Bool
    var animated = true
    var pose: MascotPose?
    var shadow = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var wiggleFrom: Date?

    /// One spare sprite pixel on each side, so the wiggle and the z's never clip.
    static let margin: CGFloat = 1

    var body: some View {
        let box = Sprites.robotKey.layoutBox(margin: Self.margin, shadow: PixelSpriteView.shadowOffset)
        Group {
            if let pose {
                frame(pose)
            } else if !animated || reduceMotion {
                frame(MascotPose(awake: awake))
            } else {
                TimelineView(.periodic(from: .now, by: 0.05)) { timeline in
                    frame(.at(timeline.date, awake: awake, wiggleFrom: wiggleFrom))
                }
            }
        }
        .aspectRatio(box.width / box.height, contentMode: .fit)
        .onChange(of: awake) { was, now in
            if now, !was { wiggleFrom = .now }
        }
        .accessibilityElement()
        .accessibilityLabel(awake ? "Keyling, awake" : "Keyling, asleep")
    }

    private func frame(_ pose: MascotPose) -> some View {
        Canvas { context, size in
            Self.draw(pose, in: context, size: size, shadow: shadow)
        }
    }

    static func sprite(for pose: MascotPose) -> PixelSprite {
        pose.awake ? (pose.blink ? Sprites.robotKeyBlink : Sprites.robotKey) : Sprites.robotKeyAsleep
    }

    static func draw(_ pose: MascotPose, in context: GraphicsContext, size: CGSize, shadow: Bool) {
        let sprite = sprite(for: pose)
        // Every pose is laid out like the awake key, so nothing jumps between frames.
        let (s, base) = Sprites.robotKey.layout(in: size, margin: margin, shadow: PixelSpriteView.shadowOffset)
        let origin = CGPoint(x: base.x + pose.dx * s, y: base.y)
        PixelSpriteView.draw(sprite, in: context, pixel: s, origin: origin, shadow: shadow)
        if let phase = pose.snooze { drawSnooze(phase, in: context, pixel: s, origin: origin) }
    }

    /// Two z's rising from the top right of the face into the empty space above the shaft,
    /// stepping one sprite pixel at a time and fading as they go.
    private static func drawSnooze(_ phase: Double, in context: GraphicsContext, pixel s: CGFloat, origin: CGPoint) {
        let z = Sprites.snooze
        for (strength, offset) in [(0.8, 0.0), (0.55, 0.5)] {
            let p = (phase + offset).truncatingRemainder(dividingBy: 1)
            let rise = CGFloat(Int(p * 3))
            // From just above the shaft (rows 1-4) up to the spare row above the key, drifting right.
            let at = CGPoint(x: origin.x + (15 + rise * 3) * s, y: origin.y + (1 - rise) * s)
            let opacity = p < 0.67 ? strength : strength * (1 - (p - 0.67) / 0.33)
            z.draw(pixelSize: s, origin: at) { rect, color in
                context.fill(Path(rect.insetBy(dx: -0.25, dy: -0.25)), with: .color(Color(cgColor: color).opacity(opacity)))
            }
        }
    }
}

/// The mascot on its amber tile, as in the secret header. Drop-in for the purple tile:
/// `MascotTile(awake: unlocked)` instead of the ZStack in SecretHeader.
struct MascotTile: View {
    let awake: Bool
    var animated = true
    var pose: MascotPose?
    var size: CGFloat = 72

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(LinearGradient(colors: [Color(cgColor: MascotColors.tileTop), Color(cgColor: MascotColors.tileBottom)],
                                     startPoint: .top, endPoint: .bottom))
            AnimatedMascot(awake: awake, animated: animated, pose: pose)
                .padding(size * 0.1)
        }
        .frame(width: size, height: size)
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
        ctx.setFillColor(MascotColors.iconBottom)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(squircle)
        ctx.clip()
        let bg = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                            colors: [MascotColors.iconTop, MascotColors.iconBottom] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])

        // The mascot: m-sized pixels, optically centred together with its one-pixel drop shadow.
        let sprite = Sprites.robotKey
        let m: CGFloat = 26
        let anchor = CGPoint(x: sprite.anchor.x + 0.5, y: sprite.anchor.y + 0.5)
        let origin = CGPoint(x: (512 - anchor.x * m).rounded(), y: (512 - anchor.y * m).rounded())
        let mid = CGPoint(x: origin.x + anchor.x * m, y: origin.y + anchor.y * m)

        // Soft amber glow behind the mascot, so its dark outline does not sink into the black.
        let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: [MascotColors.glow.copy(alpha: 0.38)!, MascotColors.glow.copy(alpha: 0)!] as CFArray,
                              locations: [0, 1])!
        ctx.drawRadialGradient(glow, startCenter: mid, startRadius: 0, endCenter: mid, endRadius: 400, options: [])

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
                ctx.setFillColor(MascotColors.glow.copy(alpha: 0.12)!)
                ctx.fill(CGRect(x: CGFloat(col) * p + 100, y: 924 - CGFloat(row + 1) * p, width: p, height: p))
            }
        }

        // Glass-like top sheen.
        let sheen = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                               colors: [rgb(0xffffff, 0.14), rgb(0xffffff, 0)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 420), options: [])
        ctx.restoreGState()

        sprite.draw(pixelSize: m, origin: CGPoint(x: origin.x + m, y: origin.y + m)) { rect, color in
            guard !Sprites.isSparkle(color) else { return }
            ctx.setFillColor(rgb(0x000000, 0.55))
            ctx.fill(rect)
        }
        sprite.draw(pixelSize: m, origin: origin) { rect, color in
            ctx.setFillColor(color)
            ctx.fill(rect.insetBy(dx: -0.3, dy: -0.3))
        }

        // Thin inner border, like Apple's icons.
        ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 2, dy: 2), cornerWidth: 183, cornerHeight: 183, transform: nil))
        ctx.setStrokeColor(rgb(0xffffff, 0.14))
        ctx.setLineWidth(4)
        ctx.strokePath()
    }
}
