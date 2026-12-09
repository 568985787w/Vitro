import AppKit

/// What an exported icon keeps of its frame: the icon shape that cuts it, and the rim drawn along that shape (its
/// highlights and its dark edges). Without the shape the icon fills its square, the background out to the corners,
/// with every other glass effect as it is; the rim goes with the shape (a rim on a square no shape cuts any more is
/// only a stray line inside it).
struct IconFrame: Codable, Equatable {
    var shape = true
    var rimHighlights = true
    var rimEdges = true

    static let full = IconFrame()
    var isFull: Bool { self == .full }

    /// The renderer's icon steps (RenderEngine.iconSteps): the plate (0x1) always, as the icon render draws its glass
    /// (darker glass edges, stronger refraction than a plain scene: 4.5% of Knot's pixels over 8 levels without it);
    /// the rim's highlights (0x2) and dark edges (0x4) and the shape's mask (0x800) as kept.
    var iconSteps: Int { shape ? 0x801 | (rimHighlights ? 0x2 : 0) | (rimEdges ? 0x4 : 0) : 0x001 }

    // MARK: Default and Dark without the shape

    /// Default and Dark without the shape: the plate step draws a faint line just inside where the icon shape's edge
    /// was (1–2 px at 512). In Dark it is light, up to 21 levels over the background (measured on Knot, T and Privacy
    /// with the system's Dark fill, and with the fill as a plain background group alike, so it is the plate's own, and
    /// no other renderer step takes it away). In Default it is dark and hardly shows over a background, but over a
    /// light layer crossing the edge it is a grey arc, up to 31 levels (the Automator Application Stub's white body at
    /// the bottom corners, 2026-12-08). Clear and Tinted show none, and the plain scene differs there (their plate
    /// step does more: a white band, a dark frame), so they are left as they are. The mask hides the line in a whole
    /// icon. Here a band either side of that edge comes from the icon drawn as a plain scene instead (no plate step),
    /// which has no line there and otherwise differs by under a level (0.62 levels on Knot in Dark); everything outside
    /// the band is the image as it was (Knot, T and Privacy: 0.00 levels from the whole icon inside, 0% over 8).
    static func withoutOutline(_ image: CGImage, _ d: SceneDocument, scale: Double, engine: RenderEngine) -> CGImage? {
        let w = image.width, h = image.height
        // Copied first: the renderer reuses its images' memory for the next render.
        guard let out = floatContext(w, h) else { return nil }
        out.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let steps = engine.iconSteps, background = engine.backgroundOverride
        defer { engine.iconSteps = steps; engine.backgroundOverride = background }

        engine.iconSteps = 0
        guard let plainImage = engine.render(d, scale: scale, cached: true).image, plainImage.width == w, plainImage.height == h,
              let plain = floatContext(w, h) else { return nil }
        plain.draw(plainImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        guard let inside = shapeMask(d, scale: scale, width: w, height: h, engine: engine),
              let dst = out.data?.assumingMemoryBound(to: Float.self), let src = plain.data?.assumingMemoryBound(to: Float.self) else { return nil }
        let band = edgeBand(inside, w, h, radius: max(3, Int((Double(max(w, h)) / 512 * 6).rounded(.up))))
        let dRow = out.bytesPerRow / 4, sRow = plain.bytesPerRow / 4
        var missed: [(Int, Int)] = []
        for y in 0..<h {
            // The plain scene's colour at the image's own alpha: a watch icon's plain background is its circle, which
            // only partly covers the canvas edge's outermost pixels where it touches it (copied as they were, they came
            // out as dark ticks). Where it hardly covers a pixel at all, the pixel next to it towards the middle (below).
            for x in 0..<w where band[y * w + x] {
                let s = y * sRow + x * 4, d = y * dRow + x * 4
                let a = src[s + 3]
                if a < 0.25 { missed.append((x, y)); continue }
                let k = dst[d + 3] / a
                for c in 0..<3 { dst[d + c] = src[s + c] * k }
            }
        }
        for (x, y) in missed {
            let nx = x + (x < w / 2 ? 1 : x > w / 2 ? -1 : 0), ny = y + (y < h / 2 ? 1 : y > h / 2 ? -1 : 0)
            for c in 0..<3 { dst[y * dRow + x * 4 + c] = dst[ny * dRow + nx * 4 + c] }
        }
        return out.makeImage()
    }

    /// The icon shape at this size, top row first: true inside. Drawn by the renderer's mask step (0x800) over an
    /// opaque white picture, as the exploded view cuts its planes (Exploded.iconShape).
    private static func shapeMask(_ d: SceneDocument, scale: Double, width w: Int, height h: Int, engine: RenderEngine) -> [Bool]? {
        var bare = d
        bare.groups = []
        bare.appearance = .default
        bare.showCurrent()
        guard let white = Rasterizer.context(Double(w), Double(h)) else { return nil }
        white.setFillColor(gray: 1, alpha: 1)
        white.fill(CGRect(x: 0, y: 0, width: w, height: h))
        engine.backgroundOverride = white.makeImage()
        engine.iconSteps = 0x800
        guard let image = engine.render(bare, scale: scale, cached: false).image, image.width == w, image.height == h,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let row = ctx.bytesPerRow
        var inside = [Bool](repeating: false, count: w * h)
        for y in 0..<h { for x in 0..<w { inside[y * w + x] = p[y * row + x * 4 + 3] >= 128 } }
        return inside
    }

    /// Pixels within `radius` (a square) of both an inside and an outside pixel; past the canvas counts as outside, so
    /// where the shape runs along the canvas edge the band runs along it too.
    static func edgeBand(_ inside: [Bool], _ w: Int, _ h: Int, radius r: Int) -> [Bool] {
        // Counts of inside pixels in each row's window, then each column's window of those: separable, w·h·2 sums.
        func windowCounts(_ values: [Int], _ n: Int, _ stride: Int, _ lines: Int, _ lineStride: Int) -> [Int] {
            var out = [Int](repeating: 0, count: values.count)
            for line in 0..<lines {
                let base = line * lineStride
                var prefix = [Int](repeating: 0, count: n + 1)
                for i in 0..<n { prefix[i + 1] = prefix[i] + values[base + i * stride] }
                for i in 0..<n { out[base + i * stride] = prefix[min(n, i + r + 1)] - prefix[max(0, i - r)] }
            }
            return out
        }
        let ones = inside.map { $0 ? 1 : 0 }
        let rows = windowCounts(ones, w, 1, h, w)
        let both = windowCounts(rows, h, w, w, 1)
        let full = (2 * r + 1) * (2 * r + 1)
        var band = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let n = both[y * w + x]
                let whole = x - r >= 0 && x + r < w && y - r >= 0 && y + r < h && n == full
                band[y * w + x] = n > 0 && !whole
            }
        }
        return band
    }

    /// 32-bit float RGBA in extended sRGB, top row first: keeps the renderer's values (8 bits would tone map them).
    private static func floatContext(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 32, bytesPerRow: 0, space: Rasterizer.extendedSRGB,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }
}
