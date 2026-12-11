import AppKit

/// The die-cut sticker look used across the app: a cream border grown from the shape's outline, a thin tan
/// cut edge, and a hard offset shadow. Cats get it in `SpriteBook.stickerize`; this does the same for the
/// header lockup, labels and buttons, so the whole room reads as one sheet of stickers.
enum Sticker {
    static let paper = NSColor(srgbRed: 1.0, green: 0.992, blue: 0.957, alpha: 1)
    static let rim = NSColor(srgbRed: 0.52, green: 0.40, blue: 0.27, alpha: 1)
    static let ink = NSColor(srgbRed: 0.12, green: 0.14, blue: 0.10, alpha: 1)
    /// Shadows: dark green on the header, warm brown on the wall.
    static let shadeOnGreen = NSColor(srgbRed: 0.07, green: 0.12, blue: 0.10, alpha: 0.62)
    static let shadeOnWall = NSColor(srgbRed: 0.17, green: 0.11, blue: 0.08, alpha: 0.5)

    private static var cache: [String: NSImage] = [:]

    /// Wraps `image` in a sticker. `border`, `shadow` and the padding are in points. Always the same
    /// padding for a given border, so a normal and a pressed version of a button come out the same size.
    static func wrap(_ image: NSImage, border: CGFloat = 3, shadow: CGSize = CGSize(width: 2, height: 2),
                     shade: NSColor = shadeOnGreen, scale: CGFloat = 2, key: String? = nil) -> NSImage {
        if let key, let hit = cache[key] { return hit }
        let pad = border + 3
        let W = Int(ceil((image.size.width + 2 * pad) * scale)), H = Int(ceil((image.size.height + 2 * pad) * scale))
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let src = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: space, bitmapInfo: info),
              let dst = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: space, bitmapInfo: info),
              let sp = src.data?.assumingMemoryBound(to: UInt8.self), let dp = dst.data?.assumingMemoryBound(to: UInt8.self) else { return image }

        func draw(_ ctx: CGContext) {
            let g = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = g
            g.imageInterpolation = .none
            ctx.scaleBy(x: scale, y: scale)
            image.draw(in: NSRect(x: pad, y: pad, width: image.size.width, height: image.size.height))
            NSGraphicsContext.restoreGraphicsState()
        }
        draw(src)

        // Round kernel for the border.
        let r = Int((border * scale).rounded())
        var offsets: [(Int, Int)] = []
        for dy in -r...r { for dx in -r...r where dx * dx + dy * dy <= r * r { offsets.append((dx, dy)) } }
        var grown = [Bool](repeating: false, count: W * H)
        for y in 0..<H { for x in 0..<W where sp[(y * W + x) * 4 + 3] > 40 {
            for (dx, dy) in offsets {
                let nx = x + dx, ny = y + dy
                if nx >= 0, nx < W, ny >= 0, ny < H { grown[ny * W + nx] = true }
            }
        } }
        func inside(_ x: Int, _ y: Int) -> Bool { x >= 0 && x < W && y >= 0 && y < H && grown[y * W + x] }
        func put(_ x: Int, _ y: Int, _ c: NSColor) {
            let s = c.usingColorSpace(.sRGB) ?? c
            let a = s.alphaComponent, i = (y * W + x) * 4
            dp[i] = UInt8(s.redComponent * a * 255); dp[i + 1] = UInt8(s.greenComponent * a * 255)
            dp[i + 2] = UInt8(s.blueComponent * a * 255); dp[i + 3] = UInt8(a * 255)
        }
        // Memory rows run top to bottom, so a shadow "down" is +y here.
        let sx = Int((shadow.width * scale).rounded()), sy = Int((shadow.height * scale).rounded())
        for y in 0..<H { for x in 0..<W where !grown[y * W + x] && inside(x - sx, y - sy) { put(x, y, shade) } }
        for y in 0..<H { for x in 0..<W where grown[y * W + x] {
            // A two-pixel cut edge, so the border reads as a deliberate outline.
            let edge = !inside(x - 2, y) || !inside(x + 2, y) || !inside(x, y - 2) || !inside(x, y + 2)
                || !inside(x - 1, y) || !inside(x + 1, y) || !inside(x, y - 1) || !inside(x, y + 1)
            put(x, y, edge ? rim : paper)
        } }
        draw(dst)
        guard let cg = dst.makeImage() else { return image }
        let out = NSImage(cgImage: cg, size: NSSize(width: CGFloat(W) / scale, height: CGFloat(H) / scale))
        if let key { cache[key] = out }
        return out
    }

    /// A label set in the pixel font, as a sticker. The pill is padded in whole art pixels, measured from
    /// the letters' real edges, so the space is the same on every side. `circle` makes a round chip.
    static func label(_ text: String, px: CGFloat = 1.5, ink: NSColor = ink, fill: NSColor = paper, padX: CGFloat = 4, padY: CGFloat = 3,
                      shade: NSColor = shadeOnGreen, border: CGFloat = 2.5, shadow: CGSize = CGSize(width: 2, height: 2),
                      scale: CGFloat = 2, circle: Bool = false) -> NSImage {
        let word = PixelFont.plain(text, px: px, color: ink)
        let side = max(word.size.width, word.size.height)
        let size = circle ? NSSize(width: side + padX * px * 2, height: side + padX * px * 2)
                          : NSSize(width: word.size.width + padX * px * 2, height: word.size.height + padY * px * 2)
        let base = NSImage(size: size, flipped: false) { rect in
            fill.setFill()
            let r = circle ? rect.height / 2 : 2 * px
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            // Snap the word to the pixel grid so every square stays sharp.
            let x = ((rect.width - word.size.width) / 2 / px).rounded() * px
            let y = ((rect.height - word.size.height) / 2 / px).rounded() * px
            NSGraphicsContext.current?.imageInterpolation = .none
            word.draw(in: NSRect(x: x, y: y, width: word.size.width, height: word.size.height))
            return true
        }
        return wrap(base, border: border, shadow: shadow, shade: shade, scale: scale)
    }
}

/// A button that is a sticker: it presses down onto its shadow.
final class StickerButton: NSButton {
    private var circle = false

    convenience init(circle: Bool = false) {
        self.init(frame: .zero)
        self.circle = circle
        isBordered = false
        setButtonType(.momentaryChange)
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        focusRingType = .none
    }

    /// Redraws the normal and pressed stickers and resizes the button to them.
    func setLabel(_ text: String, accessibility: String? = nil) {
        let up = Sticker.label(text, px: circle ? 2 : 1.5, padX: circle ? 3 : 4, border: circle ? 2 : 2.5, circle: circle)
        let down = Sticker.label(text, px: circle ? 2 : 1.5, padX: circle ? 3 : 4, border: circle ? 2 : 2.5, shadow: CGSize(width: 0.5, height: 0.5), circle: circle)
        image = up
        alternateImage = down
        title = text
        setAccessibilityLabel(accessibility ?? text)
        setFrameSize(up.size)
    }
    override var allowsVibrancy: Bool { false }
}
