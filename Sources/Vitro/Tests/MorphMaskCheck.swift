import AppKit
import Metal
import QuartzCore
import GlassRenderer

// --morphmaskcheck: a live Clear tile keeps its icon-shape mask through the preview's shape morph. The tile's glass
// plate draws the backdrop it is handed 8 % past the tile on each side; the morph once put its outline in place of the
// tile's own mask and took it away after, and from then on that backdrop square showed around the icon, over the
// tiles under the large one (seen in the preview over a picture).
extension SelfTest {
    static func runMorphMaskCheck() {
        if let problem = GRRenderer.liveProblem() { print("FAIL \(problem)"); exit(3) }
        var failed = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { failed += 1 }
            print("\(ok ? "ok" : "FAIL") \(name)\(detail.isEmpty ? "" : " (\(detail))")")
            fflush(stdout)
        }
        var doc = (try? IconFile.read(URL(fileURLWithPath: "Resources/AppIcon.icon"))) ?? IconFile.newDocument()
        doc.appearance = .clear
        doc.showCurrent()
        let points = 128.0
        let engine = RenderEngine()
        guard let tile = engine.liveTile(doc, points: points, scale: 1)?.tile, let own = tile.layer.mask else {
            print("FAIL no live tile"); exit(1)
        }
        // A plain backdrop, reaching 8 % past the tile as the preview hands it.
        let m = points * 0.08, side = Int(points + 2 * m)
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.9, green: 0.4, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        tile.setBackdrop(ctx.makeImage()!, rect: CGRect(x: -m, y: -m, width: Double(side), height: Double(side)))

        // What shows past the tile: the mean alpha of a band 2 % to 6 % out from its edges (0 to 1).
        func outside() -> Double {
            guard let image = drawLayer(tile.layer, points: points, margin: m) else { return -1 }
            let w = image.width
            let c = CGContext(data: nil, width: w, height: w, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: w))
            let p = c.data!.assumingMemoryBound(to: UInt8.self)
            let inner = Int(m - points * 0.06), outer = Int(m - points * 0.02)
            var sum = 0, n = 0
            for y in 0..<w { for x in 0..<w {
                let d = min(x, y, w - 1 - x, w - 1 - y)
                if d >= inner && d < outer { sum += Int(p[(y * w + x) * 4 + 3]); n += 1 }
            } }
            return n > 0 ? Double(sum) / Double(n) / 255 : -1
        }
        let before = outside()
        check("a live tile shows nothing past its edges", before >= 0 && before < 0.01, String(format: "%.3f", before))

        // The morph, half way, and done.
        let outline = (art: CGRect(x: 0, y: 0, width: points, height: points), side: CGFloat(points), radius: 0.35)
        PreviewCanvasNSView.cut(tile.layer, points: points, pad: 0, circle: false, outline: outline)
        check("the morph cuts the tile's own mask, not replaces it", tile.layer.mask === own && own.mask?.name == PreviewCanvasNSView.outlineName)
        let during = outside()
        check("nothing past its edges during the morph", during >= 0 && during < 0.01, String(format: "%.3f", during))
        PreviewCanvasNSView.uncut(tile.layer)
        check("its own mask kept after the morph", tile.layer.mask === own && own.mask == nil)
        let after = outside()
        check("nothing past its edges after the morph", after >= 0 && after < 0.01, String(format: "%.3f", after))

        // The check sees the fault: without its mask (as the morph left it) the backdrop shows past the tile.
        tile.layer.mask = nil
        let bare = outside()
        tile.layer.mask = own
        check("without its mask the backdrop shows past the tile (the fault, seen)", bare > 0.5, String(format: "%.3f", bare))

        print(failed == 0 ? "morph mask check: all ok" : "morph mask check: \(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }

    /// `layer` (points × points, at the origin) drawn with Core Animation into an image reaching `margin` past it.
    static func drawLayer(_ layer: CALayer, points: Double, margin: Double) -> CGImage? {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        let w = Int(points + 2 * margin)
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: w, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: td) else { return nil }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let root = CALayer()
        root.frame = CGRect(x: 0, y: 0, width: w, height: w)
        layer.removeFromSuperlayer()
        layer.position = CGPoint(x: margin, y: margin)
        root.addSublayer(layer)
        CATransaction.commit()
        let renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue: queue])
        renderer.layer = root
        renderer.bounds = root.frame
        for _ in 0..<2 {   // (the plate's image queue fills on the second frame)
            CATransaction.flush()
            renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
            renderer.addUpdate(root.frame)
            renderer.render()
            renderer.endFrame()
            let fence = queue.makeCommandBuffer()
            fence?.commit()
            fence?.waitUntilCompleted()
        }
        var bytes = [UInt8](repeating: 0, count: w * w * 4)
        texture.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, w), mipmapLevel: 0)
        layer.removeFromSuperlayer()
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: w, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)
    }
}
