import CoreGraphics
import Foundation
import GlassRenderer

/// The two colours of an automatic gradient ("Use Automatic Color": one colour, the renderer derives the other), as the
/// renderer draws them: measured once per colour on a small render (a layer filled with the one-colour gradient, effects
/// off) and kept. Only `--autogradient` uses it now, to check `Fill.automaticGradient` (the renderer's formula, which
/// Vitro draws with) against the renderer.
enum AutomaticGradient {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [RGBA: (RGBA, RGBA)] = [:]
    private static let height = 64

    /// Top and bottom colours (extended sRGB) for `c`; nil when the renderer is unavailable.
    static func colors(_ c: RGBA) -> (RGBA, RGBA)? {
        var opaque = c
        opaque.a = 1
        lock.lock()
        defer { lock.unlock() }
        if let hit = known[opaque] { return withAlpha(hit, c.a) }
        guard GRRenderer.loadProblem() == nil, let measured = measure(opaque) else { return nil }
        if known.count > 4096 { known.removeAll() }   // a colour dragged around leaves many
        known[opaque] = measured
        return withAlpha(measured, c.a)
    }

    private static func withAlpha(_ p: (RGBA, RGBA), _ a: Double) -> (RGBA, RGBA) {
        var (top, bottom) = p
        top.a = a
        bottom.a = a
        return (top, bottom)
    }

    private static func measure(_ c: RGBA) -> (RGBA, RGBA)? {
        let w = height, h = height
        let layer = GRLayer()
        layer.image = RenderEngine.opaquePixel
        layer.frame = CGRect(x: 0, y: 0, width: w, height: h)
        layer.glass = false
        layer.opacity = 1
        layer.gradientColors = [CGColor(colorSpace: Rasterizer.extendedSRGB, components: [c.r, c.g, c.b, 1])!]
        layer.gradientStart = CGPoint(x: 0.5, y: 0)
        layer.gradientEnd = CGPoint(x: 0.5, y: 1)
        let group = GRGroup()
        group.layers = [layer]
        group.glass = false
        group.opacity = 1
        let scene = GRScene()
        scene.pixelSize = CGSize(width: w, height: h)
        scene.groups = [group]
        scene.designGeneration = 0   // effects off: the fill alone
        scene.steps = .all
        scene.mode = .color
        scene.lightIntensity = 1
        scene.dark = LaunchEnvironment.values["VITRO_AGDARK"] != nil   // checks: the same in Dark?
        guard let image = GRRenderer.render(scene, finalizeMs: nil, renderMs: nil) else { return nil }
        // A layer's gradient is eased (smoothstep), so the first and last rows are its two colours.
        var px = [Float](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 32, bytesPerRow: w * 16, space: Rasterizer.extendedSRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        func row(_ y: Int) -> [Double]? {   // y from the top, mean over the row's middle half
            var sum = [0.0, 0.0, 0.0]
            for x in w / 4..<(3 * w / 4) {
                let p = (y * w + x) * 4
                let a = Double(px[p + 3])
                guard a > 0.99 else { return nil }
                for j in 0..<3 { sum[j] += Double(px[p + j]) / a }
            }
            return sum.map { $0 / Double(w / 2) }
        }
        guard let top = row(0), let bottom = row(h - 1) else { return nil }
        return (RGBA(r: top[0], g: top[1], b: top[2]), RGBA(r: bottom[0], g: bottom[1], b: bottom[2]))
    }
}
