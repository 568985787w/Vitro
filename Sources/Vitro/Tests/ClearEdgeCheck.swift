import AppKit
import GlassRenderer

/// --clearedgecheck <file.icon> …: Clear and Tinted in the exploded view (`MonoStack`), for each icon and appearance:
/// - laid flat and blended as its view blends it, against the canvas's render over the same grey: little difference on
///   average, hardly any pixel much lighter (glass edges keep their dark outlines), nothing drawn outside the icon. Not
///   at the icon's own outline: its rim is the plate's, under the layers that reach it.
/// - turned with no space between the layers: still the flat picture, seen at an angle;
/// - with the Render pane's Refraction and Blur steps off (Clear Light), against the canvas again;
/// - under another light: measured quickly (while it turns) nearly, and once it rests the same as measured afresh.
/// Measured without the plate step (`MonoStack.bleedSteps`), Clear Light must fail for one of the icons at least, or the
/// check no longer sees what it is for (an icon without dark glass edges shows no difference).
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
                let title = "\(name), \(appearance.title)"
                let size = CGSize(width: d.previewCanvas.width * scale, height: d.previewCanvas.height * scale)
                func view(yaw: Double = 0, pitch: Double = 0, _ size: CGSize) -> ExplodeProjection {
                    ExplodeProjection(canvas: d.previewCanvas, k: scale, center: CGPoint(x: size.width / 2, y: size.height / 2), yaw: yaw * .pi / 180, pitch: pitch * .pi / 180,
                                      spacing: 0, depths: ExplodedRenderer.layout(of: d).map(\.depth), distance: yaw == 0 ? 1e9 : 3.2 * d.previewCanvas.width * scale)
                }
                func request(_ d: SceneDocument, _ p: ExplodeProjection? = nil, _ viewport: CGSize? = nil) -> ExplodedRenderer.Request {
                    var r = ExplodedRenderer.Request(document: d, projection: p ?? view(size), viewport: viewport ?? size, scale: scale, stage: grey)
                    r.iconBackdrop = IconBackdrop(color: grey)
                    return r
                }
                let engine = RenderEngine()
                engine.iconBackdrop = IconBackdrop(color: grey)
                func onCanvas(_ d: SceneDocument) -> (icon: CGImage, whole: FloatPixels)? {
                    guard let icon = engine.render(d, scale: scale, cached: false).image, let ctx = Rasterizer.context(size.width, size.height) else { return nil }
                    ctx.setFillColor(grey)   // outside the icon the render is transparent
                    ctx.fill(CGRect(origin: .zero, size: size))
                    ctx.draw(icon, in: CGRect(origin: .zero, size: size))
                    return ctx.makeImage().map { (icon, FloatPixels($0)) }
                }
                guard let (drawn, canvas) = onCanvas(d) else { check(title, false, "nothing drawn"); continue }
                // Inside the icon, away from its outline: the render covers the pixels this far off in every direction too.
                let shape = FloatPixels(drawn), band = shape.w / 40
                func all(_ x: Int, _ y: Int, by band: Int, _ covered: (Float) -> Bool) -> Bool {
                    for (dx, dy) in [(0, -1), (0, 1), (-1, 0), (1, 0), (-1, -1), (1, -1), (-1, 1), (1, 1)] {
                        let u = x + dx * band, v = y + dy * band
                        guard u >= 0, v >= 0, u < shape.w, v < shape.h, covered(shape.p[(v * shape.w + u) * 4 + 3]) else { return false }
                    }
                    return true
                }
                /// Pixels more than 0.3 lighter than the canvas's, per 10,000, the mean difference, and the most drawn outside.
                func compare(_ frame: ExplodedRenderer.Frame, _ canvas: FloatPixels) -> (lighter: Double, mean: Double, outside: Float) {
                    let plate = frame.slots.firstIndex(of: 0).flatMap { frame.surfaces[$0] }
                    guard let plate, let layers = frame.composite, let image = GRRenderer.compositeClearBackground(grey, plate: plate, planes: [layers], filter: frame.blendFilter, size: size),
                          let picture = FloatPixels(raw: layers) else { return (.infinity, .infinity, .infinity) }
                    let px = FloatPixels(image)
                    guard px.p.count == canvas.p.count, shape.p.count == canvas.p.count, picture.p.count == canvas.p.count else { return (.infinity, .infinity, .infinity) }
                    var n = 0, sum = 0.0, count = 0, outside: Float = 0
                    for y in 0..<px.h { for x in 0..<px.w {
                        let j = (y * px.w + x) * 4 + 1
                        if x > 1, y > 1, x < px.w - 2, y < px.h - 2, all(x, y, by: 2, { $0 < 0.001 }) { outside = max(outside, picture.p[j - 1], picture.p[j]) }
                        guard all(x, y, by: band, { $0 > 0.99 }) else { continue }
                        let off = min(px.p[j], 1) - min(canvas.p[j], 1)   // (the canvas stops at white)
                        if off > 0.3 { n += 1 }
                        sum += Double(abs(off))
                        count += 1
                    } }
                    return (Double(n) / Double(px.w * px.h) * 10_000, sum / Double(max(count, 1)), outside)
                }
                let renderer = ExplodedRenderer()
                let flat = renderer.render(request(d), surfaces: true), found = compare(flat, canvas)
                check(title, found.lighter < 4 && found.mean < 0.006,
                      String(format: "%.2f of 10,000 pixels much lighter than the canvas, %.4f off on average", found.lighter, found.mean))
                check("\(title), outside the icon", found.outside < 0.01, String(format: "%.3f at most", found.outside))
                guard let picture = flat.composite.flatMap(FloatPixels.init(raw:)) else { continue }

                // Turned.
                let room = CGSize(width: size.width * 1.25, height: size.height * 1.25)
                for (yaw, pitch) in [(-28.0, 16.0), (50.0, -30.0)] {
                    let p = view(yaw: yaw, pitch: pitch, room)
                    guard let turned = renderer.render(request(d, p, room), surfaces: true).composite.flatMap(FloatPixels.init(raw:)) else { check("\(title), turned", false, "nothing drawn"); continue }
                    var sum = 0.0, count = 0
                    for y in 0..<turned.h { for x in 0..<turned.w {
                        guard let q = p.unproject(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5), plane: 0) else { continue }
                        let u = q.x * scale - 0.5, v = q.y * scale - 0.5, a = Int(u), b = Int(v)
                        guard u > 0, v > 0, a > band, b > band, a < shape.w - band, b < shape.h - band, all(a, b, by: band, { $0 > 0.99 }) else { continue }
                        let s = Float(u - Double(a)), t = Float(v - Double(b))
                        for c in 0..<2 {
                            let there = (picture[a, b, c] * (1 - s) + picture[a + 1, b, c] * s) * (1 - t) + (picture[a, b + 1, c] * (1 - s) + picture[a + 1, b + 1, c] * s) * t
                            sum += Double(abs(turned[x, y, c] - there))
                        }
                        count += 1
                    } }
                    let mean = sum / Double(max(count, 1))
                    check("\(title), turned \(Int(yaw))°, \(Int(pitch))°", count > 0 && mean < 0.01, String(format: "%.4f off the flat picture seen at an angle", mean))
                }

                // Under another light.
                var lit = d
                lit.lightAngle += 1.2
                var turning = request(lit)
                turning.parallel = true
                func read(_ r: ExplodedRenderer, _ q: ExplodedRenderer.Request) -> FloatPixels? { r.render(q, surfaces: true).composite.flatMap(FloatPixels.init(raw:)) }
                func off(_ a: FloatPixels, _ b: FloatPixels) -> Double { zip(a.p, b.p).reduce(0) { $0 + Double(abs($1.0 - $1.1)) } / Double(a.w * a.h) }
                guard let quick = read(renderer, turning), let rests = read(renderer, request(lit)), let afresh = read(ExplodedRenderer(), request(lit)) else {
                    check("\(title), another light", false, "nothing drawn"); continue
                }
                check("\(title), another light", off(quick, afresh) < 0.005 && off(rests, afresh) < 0.0005,
                      String(format: "%.5f off while it turns, %.5f at rest (the light changes %.5f)", off(quick, afresh), off(rests, afresh), off(picture, afresh)))

                if appearance == .clear {
                    MonoStack.leavesPlateStepOut = true
                    let without = compare(ExplodedRenderer().render(request(d), surfaces: true), canvas).lighter
                    MonoStack.leavesPlateStepOut = false
                    if without.isFinite { most = max(most, without) }
                    // The Render pane's Refraction and Blur steps off: the glass shows what is below as it is.
                    var plain = d
                    plain.refractionStep = false
                    plain.blurStep = false
                    let off = onCanvas(plain).map { compare(renderer.render(request(plain), surfaces: true), $0.whole).mean } ?? .infinity
                    check("\(title), Refraction and Blur off", off < 0.006, String(format: "%.4f off on average", off))
                }
            }
        }
        check("without the plate step", most > 10, String(format: "%.1f of 10,000 (must be many)", most))
        exit(failed ? 1 : 0)
    }
}

private extension FloatPixels {
    /// A half-float surface's own values, no colour management.
    init?(raw s: IOSurface) {
        guard s.bytesPerElement == 8 else { return nil }
        self.init(w: s.width, h: s.height)
        s.lock(options: .readOnly, seed: nil)
        defer { s.unlock(options: .readOnly, seed: nil) }
        for y in 0..<h {
            let row = (s.baseAddress + y * s.bytesPerRow).assumingMemoryBound(to: Float16.self)
            for x in 0..<(w * 4) { p[y * w * 4 + x] = Float(row[x]) }
        }
    }
}
