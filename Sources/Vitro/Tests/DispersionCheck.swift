import AppKit
import GlassRenderer

/// Chromatic dispersion: the two ways compared before building A, kept as a check.
///
/// --dispersioncheck dir [--strength 0.9] [--k 0.3,0.6] [--shape capsule|circle]: the starter scene (a glass shape over
/// the test card) with refraction on, written as
///   A: the renderer refracts three times, red at strength s·(1 − k), green at s, blue at s·(1 + k) (blue bends most, as
///      in glass), each channel taken from its own render.
///   B: where each pixel's background comes from is measured (renders over black, white and a coordinate-coded
///      background: in linear light out = own + T·background(source)), and the background's share is sampled again
///      along that offset at nine wavelengths, offset·(1 + k·c) for c from −1 (red) to 1 (violet), weighted into RGB.
/// It also prints how the offset grows with strength (the renderer stops bending more at 1), how far the engine's own
/// dispersion (A, `RenderEngine.renderDispersed`) is from the hand-made A (0 below the cap), and with --roundtrip
/// x.icon whether a group's dispersion survives saving (Vitro's format, and .icon's "vitro" key). compare.png lays
/// the versions side by side with close-ups; field.png shows the measured offsets (red x, green y, blue T).
extension SelfTest {
    static func runDispersionCheck() {
        if let problem = GRRenderer.loadProblem() { print(problem); exit(3) }
        guard let i = arguments.firstIndex(of: "--dispersioncheck"), i + 1 < arguments.count else { exit(2) }
        let dir = URL(fileURLWithPath: arguments[i + 1])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var doc = SceneDocument.starter()
        if value("--shape") == "circle" {
            doc.groups[0].layers[0].width = 560; doc.groups[0].layers[0].height = 560; doc.groups[0].layers[0].radius = 280
        }
        let s = value("--strength").flatMap(Double.init) ?? 0.9
        doc.groups[0].refractionOn = true
        doc.groups[0].refractionStrength = s
        let ks = (value("--k") ?? "0.3,0.6").split(separator: ",").compactMap { Double($0) }
        let engine = RenderEngine()
        guard let bgImage = Rasterizer.background(doc.background, canvas: doc.canvas, pixelScale: 1) else { exit(4) }
        func render(_ d: SceneDocument, over background: CGImage) -> FloatPixels {
            engine.backgroundOverride = background
            defer { engine.backgroundOverride = nil }
            return FloatPixels(engine.render(d, scale: 1, cached: false).image!)
        }
        func strength(_ f: Double) -> SceneDocument { var d = doc; d.groups[0].refractionStrength = s * f; return d }
        let normal = render(doc, over: bgImage)
        let w = normal.w, h = normal.h
        let bg = FloatPixels(bgImage)
        func save(_ px: FloatPixels, _ name: String) { _ = Rasterizer.writePNG(px.image(), to: dir.appendingPathComponent(name)) }
        save(normal, "original.png")

        // The offset field: over black, white and coordinates (u = x / w in red, v = y / h in green).
        // The renderer mixes glass and what is behind it in encoded (gamma) values, not in linear light (measured on the
        // capsule with flat greys: out = own + T·background, encoded, within 0.004), so everything here stays encoded.
        func lin(_ v: Float) -> Float { v }
        func enc(_ v: Float) -> Float { v }
        func flat(_ r: Float, _ g: Float, _ b: Float) -> CGImage {
            var p = FloatPixels(w: w, h: h)
            for y in 0..<h { for x in 0..<w { p.set(x, y, r, g, b, 1) } }
            return p.image()
        }
        // Coordinates, coarse (a ramp over the canvas) and fine (a triangle wave of 64 px, continuous so that blur and
        // mixing do not break it): the renderer's half floats read a ramp over 1920 px back to 1–4 px, the wave to a
        // fraction of one, and the ramp picks which of its periods.
        let period: Float = 64
        func tri(_ p: Float) -> Float { abs(2 * (p / period - (p / period).rounded(.down)) - 1) }
        var coarse = FloatPixels(w: w, h: h), fine = FloatPixels(w: w, h: h)
        for y in 0..<h { for x in 0..<w {
            let px = Float(x) + 0.5, py = Float(y) + 0.5
            coarse.set(x, y, enc(px / Float(w)), enc(py / Float(h)), 0, 1)
            fine.set(x, y, enc(tri(px)), enc(tri(py)), 0, 1)
        } }
        let coarseImage = coarse.image(), fineImage = fine.image()
        /// The position along one axis: near `guess`, where the wave reads `t`.
        func unwrap(_ t: Float, near guess: Float) -> Float {
            let t = min(max(t, 0), 1), n = (guess / period).rounded(.down)
            var best = guess, bestD = Float.infinity
            for m in [n - 1, n, n + 1] {
                for f in [(1 - t) / 2, (1 + t) / 2] {
                    let c = (m + f) * period
                    if abs(c - guess) < bestD { bestD = abs(c - guess); best = c }
                }
            }
            return best
        }
        struct Field { var dx: [Float]; var dy: [Float] }   // from each pixel to where its background comes from
        func field(_ doc: SceneDocument) -> (Field, tr: [Float], tg: [Float], tb: [Float]) {
            var d = doc   // the geometry only: the group's blur smeared the fine wave (grain where it was unwrapped wrong)
            for gi in d.groups.indices { d.groups[gi].blurOn = false }
            let o0 = render(d, over: flat(0, 0, 0)), o1 = render(d, over: flat(1, 1, 1))
            let oc = render(d, over: coarseImage), of = render(d, over: fineImage)
            var f = Field(dx: .init(repeating: 0, count: w * h), dy: .init(repeating: 0, count: w * h))
            var tr = f.dx, tg = f.dx, tb = f.dx
            for y in 0..<h { for x in 0..<w {
                let k = y * w + x
                let a0 = (lin(o0[x, y, 0]), lin(o0[x, y, 1]), lin(o0[x, y, 2]))
                let a1 = (lin(o1[x, y, 0]), lin(o1[x, y, 1]), lin(o1[x, y, 2]))
                tr[k] = a1.0 - a0.0; tg[k] = a1.1 - a0.1; tb[k] = a1.2 - a0.2
                guard tr[k] > 0.02, tg[k] > 0.02 else { continue }
                let gx = (lin(oc[x, y, 0]) - a0.0) / tr[k] * Float(w), gy = (lin(oc[x, y, 1]) - a0.1) / tg[k] * Float(h)
                let sx = unwrap((lin(of[x, y, 0]) - a0.0) / tr[k], near: gx), sy = unwrap((lin(of[x, y, 1]) - a0.1) / tg[k], near: gy)
                f.dx[k] = sx - (Float(x) + 0.5)
                f.dy[k] = sy - (Float(y) + 0.5)
            } }
            // Refraction bends smoothly: offsets past 300 px are misreadings (where the glass hides nearly all of what
            // is behind it, T is small and the reading noisy), and the field is averaged over 7 px weighted by T.
            for k in 0..<(w * h) where (f.dx[k] * f.dx[k] + f.dy[k] * f.dy[k]) > 300 * 300 { f.dx[k] = 0; f.dy[k] = 0; tg[k] = 0 }
            func smooth(_ a: [Float]) -> [Float] {
                let r = 3
                var tmp = a, out = a, wt = tg
                for y in 0..<h { for x in 0..<w {
                    var sum: Float = 0, ws: Float = 0
                    for i in max(0, x - r)...min(w - 1, x + r) { let k = y * w + i; sum += a[k] * wt[k]; ws += wt[k] }
                    tmp[y * w + x] = ws > 0.01 ? sum / ws : 0
                } }
                var wt2 = wt
                for y in 0..<h { for x in 0..<w {
                    var ws: Float = 0
                    for i in max(0, x - r)...min(w - 1, x + r) { ws += wt[y * w + i] }
                    wt2[y * w + x] = ws
                } }
                wt = wt2
                for y in 0..<h { for x in 0..<w {
                    var sum: Float = 0, ws: Float = 0
                    for j in max(0, y - r)...min(h - 1, y + r) { let k = j * w + x; sum += tmp[k] * wt[k]; ws += wt[k] }
                    out[y * w + x] = ws > 0.01 && tg[y * w + x] > 0.02 ? sum / ws : 0
                } }
                return out
            }
            f.dx = smooth(f.dx); f.dy = smooth(f.dy)
            return (f, tr, tg, tb)
        }

        if arguments.contains("--debugfield") {
            let greys: [Float] = [0, 0.25, 0.5, 0.75, 1]
            let outs = greys.map { g in render(doc, over: flat(enc(g), enc(g), enc(g))) }
            for (x, y) in [(700, 540), (960, 500), (1300, 600), (100, 100)] {
                print("px \(x),\(y): " + zip(greys, outs).map { String(format: "%.2f→%.4f", $0, lin($1[x, y, 1])) }.joined(separator: "  "))
            }
            exit(0)
        }
        // How the offset grows with strength: mean and largest offset where the glass bends what is behind it.
        for f in [0.5, 1.0, 1.5, 2.0] {
            let (fl, _, _, _) = field(strength(f))
            var sum: Float = 0, n = 0, most: Float = 0
            for k in 0..<(w * h) {
                let m = (fl.dx[k] * fl.dx[k] + fl.dy[k] * fl.dy[k]).squareRoot()
                if m > 0.75 { sum += m; n += 1; most = max(most, m) }
            }
            print(String(format: "strength %.2f: offset mean %.1f px, max %.1f px over %d px", s * f, n > 0 ? sum / Float(n) : 0, most, n))
        }

        let (fl, tr, tg, tb) = field(doc)
        do {   // the field and T, as pictures
            var v = FloatPixels(w: w, h: h)
            for y in 0..<h { for x in 0..<w { let k = y * w + x; v.set(x, y, 0.5 + fl.dx[k] / 80, 0.5 + fl.dy[k] / 80, tg[k], 1) } }
            save(v, "field.png")
        }
        var bl = [Float](repeating: 0, count: w * h * 3)   // the background in linear light
        for y in 0..<h { for x in 0..<w { for c in 0..<3 { bl[(y * w + x) * 3 + c] = lin(bg[x, y, c]) } } }
        func sample(_ x: Float, _ y: Float, _ c: Int) -> Float {   // bilinear, edges clamped; (x, y) in pixel centres
            let fx = min(max(x - 0.5, 0), Float(w - 1)), fy = min(max(y - 0.5, 0), Float(h - 1))
            let x0 = Int(fx), y0 = Int(fy), x1 = min(x0 + 1, w - 1), y1 = min(y0 + 1, h - 1)
            let ax = fx - Float(x0), ay = fy - Float(y0)
            func p(_ x: Int, _ y: Int) -> Float { bl[(y * w + x) * 3 + c] }
            return (p(x0, y0) * (1 - ax) + p(x1, y0) * ax) * (1 - ay) + (p(x0, y1) * (1 - ax) + p(x1, y1) * ax) * ay
        }
        // Nine wavelengths, red (c = −1, bends least) to violet (c = 1), weighted into RGB so that white stays white.
        let n = 9
        let cs = (0..<n).map { Float($0) / Float(n - 1) * 2 - 1 }
        func bump(_ t: Float, _ mid: Float, _ width: Float) -> Float { exp(-pow((t - mid) / width, 2)) }
        var weights = (0..<n).map { i -> (Float, Float, Float) in
            let t = Float(i) / Float(n - 1)
            return (bump(t, 0.05, 0.28), bump(t, 0.5, 0.22), bump(t, 0.95, 0.28))
        }
        let sums = weights.reduce((Float(0), Float(0), Float(0))) { ($0.0 + $1.0, $0.1 + $1.1, $0.2 + $1.2) }
        weights = weights.map { ($0.0 / sums.0, $0.1 / sums.1, $0.2 / sums.2) }

        var rows: [(String, FloatPixels)] = [("Original", normal)]
        for k in ks {
            // A: one render per channel.
            let red = render(strength(1 - k), over: bgImage), blue = render(strength(1 + k), over: bgImage)
            var a = normal
            for y in 0..<h { for x in 0..<w { a.set(x, y, red[x, y, 0], normal[x, y, 1], blue[x, y, 2], normal[x, y, 3]) } }
            save(a, String(format: "A-k%.2f.png", k))
            // The engine's own (GroupModel.dispersion, RenderEngine.renderDispersed) against the hand-made A.
            var dd = doc
            dd.groups[0].dispersion = k
            let built = render(dd, over: bgImage)
            var most: Float = 0, sum: Float = 0
            for y in 0..<h { for x in 0..<w { for c in 0..<4 { let e = abs(built[x, y, c] - a[x, y, c]); most = max(most, e); sum += e } } }
            print(String(format: "engine vs prototype A at k %.2f: mean %.5f, max %.4f", k, sum / Float(w * h * 4), most))
            // B: the background's share sampled again at each wavelength's offset.
            var b = normal
            for y in 0..<h { for x in 0..<w {
                let i = y * w + x
                guard fl.dx[i] != 0 || fl.dy[i] != 0 else { continue }
                let px = Float(x) + 0.5, py = Float(y) + 0.5
                let sx = px + fl.dx[i], sy = py + fl.dy[i]
                var out = [lin(normal[x, y, 0]), lin(normal[x, y, 1]), lin(normal[x, y, 2])]
                let t = [tr[i], tg[i], tb[i]]
                for c in 0..<3 { out[c] -= t[c] * sample(sx, sy, c) }
                for (j, cj) in cs.enumerated() {
                    let f = 1 + Float(k) * cj
                    let qx = px + fl.dx[i] * f, qy = py + fl.dy[i] * f
                    let wj = weights[j]
                    out[0] += t[0] * wj.0 * sample(qx, qy, 0)
                    out[1] += t[1] * wj.1 * sample(qx, qy, 1)
                    out[2] += t[2] * wj.2 * sample(qx, qy, 2)
                }
                b.set(x, y, enc(out[0]), enc(out[1]), enc(out[2]), normal[x, y, 3])
            } }
            save(b, String(format: "B-k%.2f.png", k))
            rows.append((String(format: "A  k = %.2f  (three renders)", k), a))
            rows.append((String(format: "B  k = %.2f  (measured offsets, nine wavelengths)", k), b))
        }

        // A sheet: each version whole (scaled) and two close-ups of the shape's edge, labelled.
        let shape = doc.frame(of: doc.groups[0].layers[0], in: doc.groups[0])
        // Close-ups (canvas pixels): the right end over the stripes, and the yellow circle's edge seen through the glass.
        let zooms = [CGRect(x: shape.maxX - 260, y: shape.midY - 150, width: 300, height: 300),
                     CGRect(x: shape.midX - 110, y: shape.midY - 120, width: 300, height: 300)]
        let thumbW = 560, thumbH = thumbW * h / w, zoomS = 380, gap = 16, label = 34
        let sheetW = gap + thumbW + gap + (zoomS + gap) * zooms.count
        let rowH = label + max(thumbH, zoomS) + gap
        guard let ctx = Rasterizer.context(Double(sheetW), Double(gap + rowH * rows.count)) else { exit(5) }
        ctx.setFillColor(CGColor(gray: 0.12, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        let H = CGFloat(ctx.height)
        for (r, (name, px)) in rows.enumerated() {
            let top = CGFloat(gap + rowH * r)
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 20, weight: .semibold), .foregroundColor: NSColor.white]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: name, attributes: attrs))
            ctx.textPosition = CGPoint(x: CGFloat(gap), y: H - top - 24)
            CTLineDraw(line, ctx)
            let img = px.image()
            ctx.interpolationQuality = .high
            ctx.draw(img, in: CGRect(x: CGFloat(gap), y: H - top - CGFloat(label + thumbH), width: CGFloat(thumbW), height: CGFloat(thumbH)))
            for (z, rect) in zooms.enumerated() {
                guard let crop = img.cropping(to: rect) else { continue }
                ctx.interpolationQuality = .none
                let x = CGFloat(gap + thumbW + gap + (zoomS + gap) * z)
                ctx.draw(crop, in: CGRect(x: x, y: H - top - CGFloat(label + zoomS), width: CGFloat(zoomS), height: CGFloat(zoomS)))
            }
        }
        if let sheet = ctx.makeImage() { _ = Rasterizer.writePNG(sheet, to: dir.appendingPathComponent("compare.png")) }
        // Saved and read back: Vitro's own format, and .icon (in the group's "vitro" key, which Icon Composer ignores).
        if let path = value("--roundtrip") {
            do {
                var icon = try IconFile.read(URL(fileURLWithPath: path))
                icon.groups[0].dispersion = 0.45
                let json = try JSONDecoder().decode(SceneDocument.self, from: JSONEncoder().encode(icon))
                let out = dir.appendingPathComponent("roundtrip.icon")
                try? FileManager.default.removeItem(at: out)
                try IconFile.write(icon, to: out)
                let back = try IconFile.read(out)
                print(String(format: "round trip: json %.2f, .icon %.2f, other groups %@", json.groups[0].dispersion, back.groups[0].dispersion,
                             back.groups.dropFirst().allSatisfy { $0.chromaticDispersion == nil } ? "untouched" : "CHANGED"))
            } catch { print("round trip failed: \(error)") }
        }
        print("wrote \(dir.path)")
        exit(0)
    }
}

extension SelfTest {
    /// --reusecheck [x.icon]: a layer's bitmap is drawn again in place when its content changes (RenderEngine.reuse);
    /// renders must still show the new content. A cached engine, after each change, against a fresh one: a layer
    /// recoloured, then one of two layers that shared a bitmap, in Default and in live Clear over a backdrop. (A cached
    /// engine is up to 0.015 off a fresh one with or without reuse, VITRO_NOREUSE=1; a stale bitmap was 0.63 off.)
    static func runReuseCheck() {
        if let problem = GRRenderer.loadProblem() { print(problem); exit(3) }
        func compare(_ a: CGImage?, _ b: CGImage?) -> Float {
            guard let a, let b, a.width == b.width, a.height == b.height else { return .infinity }
            let pa = FloatPixels(a), pb = FloatPixels(b)
            var most: Float = 0
            for i in pa.p.indices { most = max(most, abs(pa.p[i] - pb.p[i])) }
            return most
        }
        func colour(_ r: Double, _ g: Double, _ b: Double) -> Fill { Fill(kind: .solid, color: RGBA(r: r, g: g, b: b)) }
        var failed = false
        func run(_ name: String, _ start: SceneDocument, backdrop: IconBackdrop?, steps: [(String, (inout SceneDocument) -> Void)]) {
            let kept = RenderEngine()
            kept.iconBackdrop = backdrop
            var d = start
            _ = kept.render(d, scale: 0.5, cached: true)
            for (what, change) in steps {
                change(&d)
                let fresh = RenderEngine()
                fresh.iconBackdrop = backdrop
                let e = compare(kept.render(d, scale: 0.5, cached: true).image, fresh.render(d, scale: 0.5, cached: true).image)
                print(String(format: "%@, %@: largest difference %.4f %@", name, what, e, e < 0.05 ? "ok" : "WRONG"))
                if !(e < 0.05) { failed = true }
            }
        }
        // Default: the starter capsule, and a second capsule with the same content.
        var doc = SceneDocument.starter()
        doc.groups[0].layers[0].fill = colour(1, 0.2, 0.2)
        var twin = doc.groups[0].layers[0]
        twin.id = UUID(); twin.y += 250
        doc.groups[0].layers.append(twin)
        let steps: [(String, (inout SceneDocument) -> Void)] = [
            ("first recoloured", { $0.groups[0].layers[0].fill = colour(0.2, 0.3, 1) }),
            ("recoloured again", { $0.groups[0].layers[0].fill = colour(0.2, 0.9, 0.3) }),
            ("back to the twin's colour", { $0.groups[0].layers[0].fill = colour(1, 0.2, 0.2) }),
            ("twin recoloured", { $0.groups[0].layers[1].fill = colour(1, 0.8, 0.1) }),
        ]
        run("Default", doc, backdrop: nil, steps: steps)
        // Live Clear: an icon with a shape layer, over a backdrop.
        if let path = arguments.dropFirst().first(where: { $0.hasSuffix(".icon") }), var icon = try? IconFile.read(URL(fileURLWithPath: path)) {
            icon.appearance = .clear; icon.showCurrent()
            let c = icon.canvas
            var shape = LayerModel(name: "Shape", kind: .shape, x: c.width / 2, y: c.height / 2, width: c.width / 3, height: c.height / 3, radius: c.width / 12)
            shape.fill = colour(1, 0.2, 0.2)
            var twin2 = shape
            twin2.id = UUID(); twin2.y += c.height / 4
            icon.groups[0].layers += [shape, twin2]
            let n = icon.groups[0].layers.count
            var backdrop = IconBackdrop(color: CGColor(gray: 0.5, alpha: 1))
            backdrop.checker = (16, .zero)
            run("live Clear", icon, backdrop: backdrop, steps: [
                ("first recoloured", { $0.groups[0].layers[n - 2].fill = colour(0.2, 0.3, 1) }),
                ("recoloured again", { $0.groups[0].layers[n - 2].fill = colour(0.2, 0.9, 0.3) }),
                ("twin recoloured", { $0.groups[0].layers[n - 1].fill = colour(1, 0.8, 0.1) }),
            ])
        }
        exit(failed ? 1 : 0)
    }
}

extension SelfTest {
    /// --glassbench x.icon picture: the preview's Clear and Tinted tiles (every iPhone, iPad and Mac size at its scales)
    /// over a picture that moves under them, drawn with GRRenderer's live render (off screen, read back): time per frame.
    /// Measured: 100 tiles 1.1 s a frame one by one, 0.44 s at once, the renderer itself about 10 ms a tile however
    /// small (two frames drawn and read back): too slow to follow a pan. See --glasswall.
    static func runGlassBench() {
        if let problem = GRRenderer.loadProblem() { print(problem); exit(3) }
        let files = arguments.drop { $0 != "--glassbench" }.dropFirst()
        guard files.count >= 2, var doc = try? IconFile.read(URL(fileURLWithPath: files[files.startIndex])),
              let pic = BackdropPicture.load(URL(fileURLWithPath: files[files.startIndex + 1]), dark: false) else { exit(2) }
        doc.showCurrent()
        var tiles: [(Appearance, Double, Int)] = []   // appearance, points, scale
        for a in [Appearance.clear, .clearDark, .tinted, .tintedDark] {
            for d in [PreviewDevice.iPhone, .iPad, .mac] { for s in d.sizes { for k in d.scales { tiles.append((a, s, k)) } } }
        }
        let window = CGSize(width: 1400, height: 900)
        let engines = tiles.map { _ in RenderEngine() }
        let lock = NSLock()
        var glass = 0.0
        func frame(_ shift: Double, parallel: Bool) -> Double {
            let t = CFAbsoluteTimeGetCurrent()
            glass = 0
            func one(_ i: Int) {
                autoreleasepool {
                    let (a, pt, k) = tiles[i]
                    var d = doc; d.appearance = a; d.showCurrent()
                    let x = Double(i % 20) * 70 + shift, y = Double(i / 20) * 70   // where the tile is on the window (pt)
                    let u = d.canvasWidth / pt                                     // canvas units per point
                    var b = IconBackdrop(color: pic.average, picture: pic.image,
                                         pictureRect: CGRect(x: -x * u, y: -y * u, width: window.width * u, height: window.height * u))
                    b.space = CGColorSpace(name: CGColorSpace.displayP3)
                    engines[i].iconBackdrop = b
                    let r = engines[i].render(d, scale: pt * Double(k) / d.canvasWidth, cached: true)
                    lock.lock(); glass += r.renderMs + r.finalizeMs; lock.unlock()
                }
            }
            if parallel { DispatchQueue.concurrentPerform(iterations: tiles.count, execute: one) } else { for i in tiles.indices { one(i) } }
            return (CFAbsoluteTimeGetCurrent() - t) * 1000
        }
        print("\(tiles.count) live tiles")
        for parallel in [false, true] {
            _ = frame(0, parallel: parallel)   // the first: every tile set up
            var times: [Double] = []
            for f in 1...12 { times.append(frame(Double(f) * 3, parallel: parallel)) }
            times.sort()
            print(String(format: "%@: first after setup, median %.0f ms, best %.0f ms per frame; renderer itself %.0f ms (summed over tiles)", parallel ? "parallel" : "one by one", times[times.count / 2], times[0], glass))
        }
        exit(0)
    }
}

extension SelfTest {
    /// --glasswall x.icon picture [--allsizes] [--stay]: a window with the preview's Clear and Tinted tiles as on-screen
    /// system layers (GRLiveTile) over a picture fixed to the window, the tiles panning over it: main-thread time per
    /// frame. Measured: 56 tiles up to 512 pt at 59 fps, 5.4 ms of main thread a frame (what is behind each tile cut
    /// from the picture and handed to its plate; the window server draws the glass).
    static func runGlassWall() {
        setvbuf(stdout, nil, _IOLBF, 0)
        let files = arguments.drop { $0 != "--glasswall" }.dropFirst()
        guard files.count >= 2, var doc = try? IconFile.read(URL(fileURLWithPath: files[files.startIndex])),
              let pic = BackdropPicture.load(URL(fileURLWithPath: files[files.startIndex + 1]), dark: false) else { exit(2) }
        doc.showCurrent()
        let size = CGSize(width: 1400, height: 900), scale = 2.0
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 80, y: 80), size: size), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Glass wall"
        let view = NSView(frame: CGRect(origin: .zero, size: size))
        view.wantsLayer = true
        // A container of its own, flipped: AppKit keeps the view's layer as it likes (the tiles came out bottom up while
        // what is behind each was cut top down).
        let root = CALayer()
        root.frame = view.bounds
        root.isGeometryFlipped = true
        view.layer!.addSublayer(root)
        let back = CALayer()
        back.frame = view.bounds
        back.contents = pic.image
        back.contentsGravity = .resizeAspectFill
        root.addSublayer(back)
        // The picture as the window shows it, at the screen's pixels, to cut what is behind each tile from.
        let shown: CGImage = {
            let w = Int(size.width * scale), h = Int(size.height * scale)
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let r = BackdropPicture.fill(CGSize(width: pic.image.width, height: pic.image.height), in: CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(pic.image, in: r)
            return ctx.makeImage()!
        }()
        let count = Int(SelfTest.value("--tiles") ?? "") ?? 100
        var tiles: [(GRLiveTile, CGPoint, Double)] = []
        let engine = RenderEngine()
        var sizes: [Double] = []
        for d in [PreviewDevice.iPhone, .iPad, .mac] { sizes += d.sizes.filter { $0 <= (arguments.contains("--allsizes") ? 512 : 128) } }
        var x = 20.0, y = 20.0, rowH = 0.0, made = 0
        let t0 = CFAbsoluteTimeGetCurrent()
        outer: for a in [Appearance.clear, .clearDark, .tinted, .tintedDark] {
            for s in sizes {
                var d = doc; d.appearance = a; d.showCurrent()
                guard let t = engine.liveTile(d, points: s, scale: scale)?.tile else { print("no tile"); continue }
                if x + s > size.width - 20 { x = 20; y += rowH + 16; rowH = 0 }
                tiles.append((t, CGPoint(x: x, y: y), s))
                root.addSublayer(t.layer)
                x += s + 16; rowH = max(rowH, s)
                made += 1
                if made >= count { break outer }
            }
        }
        print(String(format: "glass wall: %d tiles made in %.0f ms", tiles.count, (CFAbsoluteTimeGetCurrent() - t0) * 1000))
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        var times: [Double] = [], gaps: [Double] = []
        var last = CFAbsoluteTimeGetCurrent()
        let start = last
        func place(_ shift: CGPoint) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (t, p, s) in tiles {
                let at = CGPoint(x: p.x + shift.x, y: p.y + shift.y)
                t.layer.position = at
                // What is behind it, reaching 8 % past it, cut from the picture as shown (pixels) and placed in its points.
                let m = s * 0.08
                let r = CGRect(x: at.x - m, y: at.y - m, width: s + 2 * m, height: s + 2 * m)
                guard let crop = shown.cropping(to: CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale)) else { continue }
                t.setBackdrop(crop, rect: CGRect(x: -m, y: -m, width: r.width, height: r.height))
            }
            CATransaction.commit()
        }
        place(.zero)
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { timer in
            let now = CFAbsoluteTimeGetCurrent()
            gaps.append((now - last) * 1000); last = now
            let t = now - start
            let c = CFAbsoluteTimeGetCurrent()
            place(CGPoint(x: 60 * sin(t * 1.7), y: 30 * cos(t * 1.3)))
            times.append((CFAbsoluteTimeGetCurrent() - c) * 1000)
            if t > 6 {
                timer.invalidate()
                func pct(_ a: [Double], _ p: Double) -> Double { let s = a.sorted(); return s[min(s.count - 1, Int(Double(s.count) * p))] }
                print(String(format: "glass wall: %d frames in %.1f s (%.0f fps) · update p50 %.1f / p95 %.1f ms · gaps p50 %.1f / p95 %.1f ms",
                             times.count, t, Double(times.count) / t, pct(times, 0.5), pct(times, 0.95), pct(gaps, 0.5), pct(gaps, 0.95)))
                if let w = NSApp.windows.first(where: { $0.title == "Glass wall" }) { print("window \(w.windowNumber)") }
                if !arguments.contains("--stay") { exit(0) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }
}

extension SelfTest {
    /// --shadowcheck x.icon: the desktop drop shadow (GRScene.shadowInset): how far the renderer shrinks the icon for an
    /// inset, and how far the shadow reaches past it, measured from the alpha of a 1024 px render.
    static func runShadowCheck() {
        let files = arguments.drop { $0 != "--shadowcheck" }.dropFirst()
        guard let path = files.first, var doc = try? IconFile.read(URL(fileURLWithPath: path)) else { exit(2) }
        doc.showCurrent()
        for inset in [0.0, 0.05, 0.1, 0.12, 0.15] {
            let engine = RenderEngine()
            engine.shadowInset = inset
            guard let image = engine.render(doc, scale: 1024 / doc.canvasWidth, cached: false).image, let h = HalfImage(image) else { print("no render"); continue }
            func bounds(_ above: Float) -> (Int, Int, Int, Int) {
                var b = (h.width, h.height, -1, -1)
                for y in 0..<h.height { for x in 0..<h.width where h.pixel(x, y).w > above {
                    b = (min(b.0, x), min(b.1, y), max(b.2, x), max(b.3, y))
                } }
                return b
            }
            let solid = bounds(0.97), any = bounds(0.004)
            let mid = h.width / 2
            let below = (solid.3..<h.height).map { h.pixel(mid, $0).w }
            print(String(format: "inset %.2f: icon %d…%d × %d…%d (%.4f of the canvas) · anything %d…%d × %d…%d · alpha below the icon %@",
                         inset, solid.0, solid.2, solid.1, solid.3, Double(solid.2 - solid.0 + 1) / Double(h.width), any.0, any.2, any.1, any.3,
                         stride(from: 0, to: below.count, by: 8).map { String(format: "%.2f", below[$0]) }.joined(separator: " ")))
        }
        exit(0)
    }
}

extension SelfTest {
    /// --rendertput x.icon [--appearance a] [--scale 1.5]: how fast the canvas's renders can come while a layer is
    /// dragged: one engine in a row, then two and three at once (each moving the layer its own way), frames per second
    /// and where a frame's time goes.
    static func runRenderThroughput() {
        setvbuf(stdout, nil, _IOLBF, 0)
        guard let path = value("--rendertput"), var doc = try? IconFile.read(URL(fileURLWithPath: path)) else { exit(2) }
        if let a = value("--appearance").flatMap(Appearance.init(rawValue:)) { doc.appearance = a }
        doc.showCurrent()
        let scale = value("--scale").flatMap(Double.init) ?? 1.5
        let gi = doc.groups.count - 1
        func moved(_ i: Int) -> SceneDocument {
            var d = doc
            d.groups[gi].layers[0].x += Double(i % 50) * 4
            return d
        }
        for threads in [1, 2, 3] {
            let engines = (0..<threads).map { _ in RenderEngine() }
            for e in engines { _ = e.render(moved(0), scale: scale, cached: true) }   // warm
            let n = 40
            var fin = [Double](repeating: 0, count: threads), ren = fin, tot = fin
            let lock = NSLock()
            let t0 = CFAbsoluteTimeGetCurrent()
            DispatchQueue.concurrentPerform(iterations: threads) { j in
                for i in 0..<n {
                    let c = CFAbsoluteTimeGetCurrent()
                    let f = engines[j].render(moved(i * threads + j + 1), scale: scale, cached: true)
                    lock.lock(); fin[j] += f.finalizeMs; ren[j] += f.renderMs; tot[j] += (CFAbsoluteTimeGetCurrent() - c) * 1000; lock.unlock()
                }
            }
            let dt = CFAbsoluteTimeGetCurrent() - t0
            let frames = Double(n * threads)
            print(String(format: "%d at once: %.0f frames/s · a frame %.1f ms (finalize %.1f, renderer %.1f, rest %.1f)",
                         threads, frames / dt, tot.reduce(0, +) / frames, fin.reduce(0, +) / frames, ren.reduce(0, +) / frames,
                         (tot.reduce(0, +) - fin.reduce(0, +) - ren.reduce(0, +)) / frames))
        }
        exit(0)
    }
}

private extension CGPath {
    var elementCount: Int { var n = 0; applyWithBlock { _ in n += 1 }; return n }
}

extension SelfTest {
    /// --outlinecheck x.icon x y: each layer's outline (what the canvas hit-tests and outlines): its box, whether the
    /// document point x, y is inside, and the drawn frame.
    static func runOutlineCheck() {
        setvbuf(stdout, nil, _IOLBF, 0)
        guard let i = arguments.firstIndex(of: "--outlinecheck"), arguments.count > i + 3,
              var doc = try? IconFile.read(URL(fileURLWithPath: arguments[i + 1])),
              let x = Double(arguments[i + 2]), let y = Double(arguments[i + 3]) else { exit(2) }
        doc.showCurrent()
        for g in doc.groups { for l in g.layers {
            let path = EdgeHighlights.outline(l, in: g, document: doc)
            print(l.name, l.kind, "outline", path.map { "\($0.boundingBoxOfPath) contains \($0.contains(CGPoint(x: x, y: y))) eo \($0.contains(CGPoint(x: x, y: y), using: .evenOdd))" } ?? "nil",
                  "drawn", doc.drawnFrame(of: l, in: g))
            if let path {
                let n = path.normalized()
                let band = n.copy(strokingWithWidth: 6, lineCap: .round, lineJoin: .round, miterLimit: 10).union(n).subtracting(n)
                print("   normalized", n.boundingBoxOfPath, n.isEmpty, "stroked", n.copy(strokingWithWidth: 6, lineCap: .round, lineJoin: .round, miterLimit: 10).boundingBoxOfPath,
                      "band", band.boundingBoxOfPath, band.isEmpty, "elements", path.elementCount)
            }
        } }
        exit(0)
    }
}

extension SelfTest {
    /// --blendpreviewcheck x.icon: the Blend Mode menu's preview without a real menu: a menu with the blend modes'
    /// titles starts "tracking", an item is highlighted, the store renders that mode on the selected layer; the menu
    /// ends, the preview goes.
    @MainActor static func runBlendPreviewCheck(_ store: Store) {
        setvbuf(stdout, nil, _IOLBF, 0)
        guard let path = value("--blendpreviewcheck") else { exit(2) }
        store.open(URL(fileURLWithPath: path))
        guard let l = store.document.groups.last?.layers.first else { print("FAIL no layer"); exit(1) }
        store.selection = .layer(l.id)
        BlendMenuPreview.start(store)
        final class Original: NSObject, NSMenuDelegate { var opened = 0; func menuWillOpen(_ menu: NSMenu) { opened += 1 } }
        let original = Original()
        let menu = NSMenu()
        for m in BlendMode.menuOrder { menu.addItem(withTitle: m.title, action: nil, keyEquivalent: "") }
        menu.delegate = original
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        let proxied = menu.delegate !== original
        menu.delegate?.menuWillOpen?(menu)
        menu.delegate?.menu?(menu, willHighlight: menu.items[3])
        let previewed = store.blendPreview
        let inRender = store.rendered.groups.last?.layers.first?.blendMode
        let inDocument = store.document.groups.last?.layers.first?.blendMode
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
        func check(_ name: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", name) }
        check("the menu gets the preview's delegate", proxied)
        check("SwiftUI's delegate still answers (menuWillOpen forwarded)", original.opened == 1)
        check("highlighting \(menu.items[3].title) previews it", previewed == BlendMode.menuOrder[3])
        check("the render has it on the layer", inRender == BlendMode.menuOrder[3])
        check("the document does not", inDocument == l.blendMode)
        check("the menu ends, the preview goes", store.blendPreview == nil)
        exit(0)
    }
}

extension SelfTest {
    /// --editedcheck x.icon: "Edited" as a change count: an edit, undoing it, redoing it, an edit still open, an edit
    /// after undoing.
    @MainActor static func runEditedCheck(_ store: Store) {
        setvbuf(stdout, nil, _IOLBF, 0)
        guard let path = value("--editedcheck") else { exit(2) }
        store.open(URL(fileURLWithPath: path))
        func check(_ name: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", name, "(edited \(store.isEdited))") }
        check("opened: not edited", !store.isEdited)
        store.document.groups[0].opacity = 0.42
        check("an edit still open: edited", store.isEdited)
        store.commitUndo()
        check("committed: edited", store.isEdited)
        store.undo()
        check("undone to the opened state: not edited", !store.isEdited)
        store.redo()
        check("redone: edited", store.isEdited)
        store.undo()
        store.document.groups[0].opacity = 0.3
        store.commitUndo()
        check("another edit after undoing: edited", store.isEdited)
        store.undo()
        check("undone again: not edited", !store.isEdited)
        store.document.appearance = .dark
        check("switching the appearance is not an edit", !store.isEdited)
        exit(0)
    }

    /// --eyecheck x.icon: two quick clicks on a sidebar row's eye (the second with clickCount 2) toggle it twice and
    /// never start renaming the row; a double-click on the name still does.
    @MainActor static func runEyeCheck(_ store: Store) {
        setvbuf(stdout, nil, _IOLBF, 0)
        guard let path = value("--eyecheck") else { exit(2) }
        store.open(URL(fileURLWithPath: path))
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            func check(_ name: String, _ ok: Bool, _ detail: String = "") { print(ok ? "PASS" : "FAIL", name, detail) }
            func find(_ v: NSView) -> MemberOutlineView? { (v as? MemberOutlineView) ?? v.subviews.lazy.compactMap(find).first }
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView.map(find) != nil }),
                  let outline = window.contentView.flatMap(find) else { print("FAIL no sidebar"); exit(1) }
            guard let id = store.document.groups.last?.layers.first?.id,
                  let row = (0..<outline.numberOfRows).first(where: { r in
                      guard let it = outline.item(atRow: r) else { return false }
                      return String(describing: it).contains(id.uuidString) || (outline.view(atColumn: 0, row: r, makeIfNecessary: false).map { _ in false } ?? false)
                  }) ?? (outline.numberOfRows > 2 ? 2 : nil) else { print("FAIL no row"); exit(1) }
            let cell = outline.frameOfCell(atColumn: 0, row: row)
            func click(_ x: Double, count: Int) {
                let p = outline.convert(NSPoint(x: x, y: cell.midY), to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1) else { continue }
                    if type == .leftMouseDown { outline.mouseDown(with: e) } else { outline.mouseUp(with: e) }
                }
            }
            func hidden() -> Int { store.document.groups.reduce(0) { $0 + ($1.visible ? 0 : 1) + $1.layers.filter { !$0.visible }.count } }
            let before = hidden()
            click(cell.maxX - 14, count: 1)
            let once = hidden()
            click(cell.maxX - 14, count: 2)
            check("first click on the eye toggles", once != before, "hidden \(before) → \(once)")
            check("second quick click toggles back", hidden() == before, "→ \(hidden())")
            check("no rename from the eye", store.renaming == nil)
            exit(store.renaming == nil && once != before && hidden() == before ? 0 : 1)
        }
    }
}
