// Instagram brand images for an AI & learning account, built from the Agent Cats mark:
// the winking terminal cat (">" eye, "_" cursor eye) in a graduation cap.
//   Tools/make-insta.sh → marketing/instagram/{profile.png, profile-preview.png, intro-post.png}
import AppKit

func c(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
}
let night = c(0x12141A), orange = c(0xEB8C54), cream = c(0xF6E9CB), gold = c(0xF5C451), mint = c(0x7FD0BC), ink = c(0x1F2C26)
let palette: [Character: NSColor] = [
    "O": orange, "H": c(0xF4A873), "D": c(0xC96F3E), "P": c(0xF2A0A8), "C": cream, "K": ink,
    "B": c(0x3A4152), "b": c(0x5B647A), "M": c(0x2A2F3B), "Y": gold, "y": c(0xC99A2E),
]
// Mortarboard, 18 columns to match the face grid. B board · b board edge · Y tassel.
let cap = [
    ".......bbbb.......",
    "....bbBBBBBBbb....",
    ".bbBBBBBBBBBBBBBBY",
    "....BBBBBBBBBB...Y",
    ".....MMMMMMMM....Y",
    ".....MMMMMMMM....y",
    ".....MMMMMMMM.....",
]

func canvas(_ w: Int, _ h: Int, _ body: () -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx.cgContext, flipped: true)
    let flip = NSAffineTransform(); flip.translateX(by: 0, yBy: CGFloat(h)); flip.scaleX(by: 1, yBy: -1); flip.concat()
    body()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func backdrop(_ r: NSRect, glowAt g: NSPoint, glowR: CGFloat) {
    NSGradient(colors: [c(0x1C2029), night])!.draw(in: r, angle: 90)
    NSGradient(colors: [orange.withAlphaComponent(0.30), orange.withAlphaComponent(0.06), orange.withAlphaComponent(0)])!
        .draw(fromCenter: g, radius: 0, toCenter: g, radius: glowR, options: [])
    NSColor.white.withAlphaComponent(0.05).setFill()
    for gx in stride(from: r.minX, to: r.maxX, by: 40) { for gy in stride(from: r.minY, to: r.maxY, by: 40) where (Int(gx + gy) / 40) % 2 == 0 {
        NSRect(x: gx + 18, y: gy + 18, width: 4, height: 4).fill() } }
    NSColor.black.withAlphaComponent(0.10).setFill()
    for y in stride(from: r.minY, to: r.maxY, by: 6) { NSRect(x: r.minX, y: y, width: r.width, height: 2).fill() }
}

/// The cat in its cap, `px` per pixel, top-left of the cap at `o` (y down). The head starts at the cap's band,
/// so the cap's band fills the gap between the ears; the cap is drawn last, on top.
func capCat(at o: NSPoint, px: CGFloat) {
    let layers: [(rows: [String], dy: Int)] = [(LogoArt.face.map { String($0) }, 4), (cap, 0)]
    func cell(_ col: Int, _ row: Int) -> NSRect { NSRect(x: o.x + CGFloat(col) * px, y: o.y + CGFloat(row) * px, width: px, height: px) }
    c(0x000000, 0.45).setFill()
    for l in layers { for (r, line) in l.rows.enumerated() { for (col, ch) in line.enumerated() where ch != "." {
        cell(col, r + l.dy).offsetBy(dx: px * 0.6, dy: px * 0.6).fill() } } }
    for l in layers { for (r, line) in l.rows.enumerated() { for (col, ch) in line.enumerated() where ch != "." {
        palette[ch]!.setFill(); cell(col, r + l.dy).insetBy(dx: -0.5, dy: -0.5).fill() } } }
}

func sparkle(_ p: NSPoint, _ s: CGFloat, _ color: NSColor) {
    color.setFill()
    NSRect(x: p.x - s / 2, y: p.y - s * 1.5, width: s, height: s * 3).fill()
    NSRect(x: p.x - s * 1.5, y: p.y - s / 2, width: s * 3, height: s).fill()
}

func pixelCentered(_ text: String, px: CGFloat, y: CGFloat, width: CGFloat, color: NSColor) {
    let img = PixelFont.image(text, px: px, fill: color, shadow: NSColor.black.withAlphaComponent(0.6), accent: orange)
    NSGraphicsContext.current?.imageInterpolation = .none
    img.draw(in: NSRect(x: ((width - img.size.width) / 2).rounded(), y: y, width: img.size.width, height: img.size.height),
             from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
}

func write(_ rep: NSBitmapImageRep, _ path: String) {
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    print(path)
}

let dir = "marketing/instagram"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

// Profile picture: 1080², everything inside the centre circle Instagram crops to.
let S: CGFloat = 1080
let pxP: CGFloat = 36
let gridH = CGFloat(4 + LogoArt.face.count)
let profile = canvas(1080, 1080) {
    backdrop(NSRect(x: 0, y: 0, width: S, height: S), glowAt: NSPoint(x: S / 2, y: S / 2 + 40), glowR: 520)
    let o = NSPoint(x: ((S - 18 * pxP) / 2).rounded(), y: ((S - gridH * pxP) / 2 + 10).rounded())
    capCat(at: o, px: pxP)
    sparkle(NSPoint(x: 250, y: 300), 16, gold)
    sparkle(NSPoint(x: 925, y: 640), 12, mint)
    sparkle(NSPoint(x: 160, y: 820), 9, cream)
}
write(profile, "\(dir)/profile.png")

// Preview: how it reads as a circle at feed sizes.
let src = NSImage(size: NSSize(width: S, height: S)); src.addRepresentation(profile)
let preview = canvas(760, 300) {
    c(0xFFFFFF).setFill(); NSRect(x: 0, y: 0, width: 380, height: 300).fill()
    c(0x000000).setFill(); NSRect(x: 380, y: 0, width: 380, height: 300).fill()
    for (k, d) in [180, 88, 40].enumerated() {
        for side in 0..<2 {
            let x = CGFloat(side * 380) + [20, 220, 320][k], y = CGFloat(150 - d / 2)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(ovalIn: NSRect(x: x, y: y, width: CGFloat(d), height: CGFloat(d))).addClip()
            NSGraphicsContext.current?.imageInterpolation = .high
            src.draw(in: NSRect(x: x, y: y, width: CGFloat(d), height: CGFloat(d)))
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}
write(preview, "\(dir)/profile-preview.png")

// Intro / pinned post, 1080×1350 (4:5).
let intro = canvas(1080, 1350) {
    backdrop(NSRect(x: 0, y: 0, width: 1080, height: 1350), glowAt: NSPoint(x: 540, y: 560), glowR: 560)
    let px: CGFloat = 26
    capCat(at: NSPoint(x: ((1080 - 18 * px) / 2).rounded(), y: 230), px: px)
    sparkle(NSPoint(x: 250, y: 300), 14, gold); sparkle(NSPoint(x: 840, y: 650), 11, mint); sparkle(NSPoint(x: 210, y: 690), 8, cream)
    pixelCentered("LEARNINGBYTES", px: 12, y: 860, width: 1080, color: cream)
    pixelCentered("LEARN ANYTHING, ONE BYTE AT A TIME", px: 4, y: 1000, width: 1080, color: orange)
    let chips = ["AI", "PHYSICS", "MATH", "CODE"]
    let imgs = chips.map { PixelFont.image($0, px: 4, fill: night, shadow: NSColor.clear) }
    let total = imgs.reduce(0) { $0 + $1.size.width + 56 } + CGFloat(chips.count - 1) * 22
    var x = (1080 - total) / 2
    for (k, img) in imgs.enumerated() {
        let r = NSRect(x: x, y: 1110, width: img.size.width + 56, height: img.size.height + 34)
        [orange, gold, mint, cream][k].setFill(); NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12).fill()
        NSGraphicsContext.current?.imageInterpolation = .none
        img.draw(in: NSRect(x: r.minX + 28, y: r.minY + 17, width: img.size.width, height: img.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        x += r.width + 22
    }
    pixelCentered("FOLLOW FOR MORE", px: 5, y: 1240, width: 1080, color: cream.withAlphaComponent(0.7))
}
write(intro, "\(dir)/intro-post.png")

// YouTube: 800² profile picture and a 2560×1440 banner. Everything important sits in the 1546×423 safe area
// that shows on every device (x 507…2053, y 508…931).
let yt = canvas(800, 800) {
    NSGraphicsContext.current?.imageInterpolation = .high
    src.draw(in: NSRect(x: 0, y: 0, width: 800, height: 800))
}
write(yt, "\(dir)/youtube-profile.png")

let banner = canvas(2560, 1440) {
    backdrop(NSRect(x: 0, y: 0, width: 2560, height: 1440), glowAt: NSPoint(x: 800, y: 720), glowR: 900)
    let px: CGFloat = 17
    capCat(at: NSPoint(x: 560, y: 505), px: px)
    sparkle(NSPoint(x: 500, y: 560), 12, gold); sparkle(NSPoint(x: 950, y: 860), 9, mint)
    func left(_ text: String, px: CGFloat, x: CGFloat, y: CGFloat, color: NSColor) {
        let img = PixelFont.image(text, px: px, fill: color, shadow: NSColor.black.withAlphaComponent(0.6), accent: orange)
        NSGraphicsContext.current?.imageInterpolation = .none
        img.draw(in: NSRect(x: x, y: y, width: img.size.width, height: img.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    left("LEARNINGBYTES", px: 10, x: 1010, y: 590, color: cream)
    left("LEARN ANYTHING, ONE BYTE AT A TIME", px: 4, x: 1012, y: 715, color: orange)
    left("AI - PHYSICS - MATH - CODE - SCIENCE", px: 4, x: 1012, y: 790, color: cream.withAlphaComponent(0.7))
}
write(banner, "\(dir)/youtube-banner.png")
