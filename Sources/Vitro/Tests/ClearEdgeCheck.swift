import AppKit
import GlassRenderer

/// --clearedgecheck <file.icon> …: Clear and Tinted in the exploded view, laid flat and blended as its view blends them,
/// against the canvas's render over the same grey: hardly any pixel much lighter (glass edges keep their dark outlines).
/// Nor much difference on average (a layer the glass above it blurs away in the icon showed through it sharp).
/// Not at the icon's own outline: its rim is the plate's, under the layers that reach it. The planes made without the
/// plate step (`ExplodedRenderer.bleedSteps`) must fail in Clear Light for one of the icons at least, or the check no
/// longer sees what it is for (an icon without dark glass edges shows no difference).
extension SelfTest {
    static func runClearEdgeCheck() {
        guard let i = arguments.firstIndex(of: "--clearedgecheck"), i + 1 < arguments.count else { print("--clearedgecheck file.icon …"); exit(2) }
        if let problem = GRRenderer.liveProblem() { print("FAIL \(problem)"); exit(3) }
        var failed = false
        func check(_ name: String, _ ok: Bool, _ detail: String) {
            if !ok { failed = true }
            print("\(ok ? "ok" : "FAIL") \(name): \(detail)")
        }
        let grey = CGColor(gray: 0.5, alpha: 1), scale = 0.5
        var most = 0.0   // without the plate step
        for path in arguments[(i + 1)...].prefix(while: { !$0.hasPrefix("-") }) {
            let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            guard let icon = try? IconFile.read(URL(fileURLWithPath: path)) else { check(name, false, "could not be read"); continue }
            for appearance in Appearance.allCases where appearance.isMono {
                var d = icon
                d.appearance = appearance
                d.showCurrent()
                let size = CGSize(width: d.previewCanvas.width * scale, height: d.previewCanvas.height * scale)
                let depths = ExplodedRenderer.layout(of: d).map(\.depth)
                let flat = ExplodeProjection(canvas: d.previewCanvas, k: scale, center: CGPoint(x: size.width / 2, y: size.height / 2),
                                             yaw: 0, pitch: 0, spacing: 0, depths: depths, distance: 1e9)
                var r = ExplodedRenderer.Request(document: d, projection: flat, viewport: size, scale: scale, stage: grey)
                r.iconBackdrop = IconBackdrop(color: grey)
                let engine = RenderEngine()
                engine.iconBackdrop = IconBackdrop(color: grey)
                guard let drawn = engine.render(d, scale: scale, cached: false).image, let ctx = Rasterizer.context(size.width, size.height) else {
                    check("\(name), \(appearance.title)", false, "nothing drawn"); continue
                }
                ctx.setFillColor(grey)   // outside the icon the render is transparent
                ctx.fill(CGRect(origin: .zero, size: size))
                ctx.draw(drawn, in: CGRect(origin: .zero, size: size))
                guard let canvas = ctx.makeImage().map(FloatPixels.init) else { continue }
                // Inside the icon, away from its outline: the render covers the pixels this far off in every direction too.
                let shape = FloatPixels(drawn), band = shape.w / 40
                func inside(_ x: Int, _ y: Int) -> Bool {
                    for (dx, dy) in [(0, -1), (0, 1), (-1, 0), (1, 0), (-1, -1), (1, -1), (-1, 1), (1, 1)] {
                        let u = x + dx * band, v = y + dy * band
                        guard u >= 0, v >= 0, u < shape.w, v < shape.h, shape.p[(v * shape.w + u) * 4 + 3] > 0.99 else { return false }
                    }
                    return true
                }
                /// Pixels more than 0.3 lighter than the canvas's, per 10,000, and the mean difference.
                func compare() -> (lighter: Double, mean: Double) {
                    let frame = ExplodedRenderer().render(r, surfaces: true)
                    let plate = frame.slots.firstIndex(of: 0).flatMap { frame.surfaces[$0] }
                    let planes = frame.slots.indices.filter { frame.slots[$0] != 0 }.compactMap { frame.surfaces[$0] }
                    guard let plate, let image = GRRenderer.compositeClearBackground(grey, plate: plate, planes: planes, filter: frame.blendFilter, size: size) else { return (.infinity, .infinity) }
                    let px = FloatPixels(image)
                    guard px.p.count == canvas.p.count, shape.p.count == canvas.p.count else { return (.infinity, .infinity) }
                    var n = 0, sum = 0.0, count = 0
                    for y in 0..<px.h { for x in 0..<px.w {
                        let j = (y * px.w + x) * 4 + 1
                        guard inside(x, y) else { continue }
                        let off = px.p[j] - canvas.p[j]
                        if off > 0.3 { n += 1 }
                        sum += Double(abs(off))
                        count += 1
                    } }
                    return (Double(n) / Double(px.w * px.h) * 10_000, sum / Double(max(count, 1)))
                }
                let found = compare()
                check("\(name), \(appearance.title)", found.lighter < 2 && found.mean < 0.008,
                      String(format: "%.2f of 10,000 pixels much lighter than the canvas, %.4f off on average", found.lighter, found.mean))
                if appearance == .clear {
                    ExplodedRenderer.leavesPlateStepOut = true
                    let without = compare().lighter
                    ExplodedRenderer.leavesPlateStepOut = false
                    if without.isFinite { most = max(most, without) }
                }
            }
        }
        check("without the plate step", most > 10, String(format: "%.1f of 10,000 (must be many)", most))
        exit(failed ? 1 : 0)
    }
}
