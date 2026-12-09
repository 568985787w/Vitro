import AppKit
import simd

/// `--regioncheck scene.json outdir [--scale s] [--margin units] [--region x,y,w,h]`: a part of a scene's canvas
/// rendered alone (`RenderEngine.region`, as the canvas zoomed in renders what it shows) against the same part cut out
/// of the whole render. Each region is the shown part grown by the margin (canvas units, default 64); the shown part
/// must match (8-bit levels: max ≤ 3, mean ≤ 0.2), and the margin's own errors are listed by distance from the tile's
/// edge, to size it. Without `--region`: the middle, each corner and an edge strip. Writes the cut-out, the tile and
/// their difference ×16 for each.
extension SelfTest {
    @MainActor static func runRegionCheck(_ path: String, _ out: String) {
        guard let data = FileManager.default.contents(atPath: path), var doc = try? JSONDecoder().decode(SceneDocument.self, from: data) else {
            print("regioncheck: cannot read \(path)"); return
        }
        if doc.background.kind == .video { doc.background.videoTime = value("--time").flatMap(Double.init) ?? 1 }
        let scale = value("--scale").flatMap(Double.init) ?? 1
        let margin = value("--margin").flatMap(Double.init) ?? 64
        let dir = URL(fileURLWithPath: out)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        SystemGlassPresets.shared.load()
        waitForSimulators(doc)
        let engine = RenderEngine()
        let stack = doc.stackParts(all: false)
        func render(_ d: SceneDocument, cached: Bool) -> RenderedFrame {
            let parts = d.stackParts(all: false)
            return parts.isEmpty ? engine.render(d.withoutSystemGlass, scale: scale, cached: cached) : engine.renderStack(parts, scale: scale, cached: cached)
        }
        // Time: the light turning, as the canvas renders it (the bitmaps kept; a movie's frame too: here it would be read
        // from the file, which the playing canvas does not do); median of 5 after one to warm up.
        func timed() -> Double {
            var ts: [Double] = []
            for i in 0..<6 {
                var d = doc
                d.lightAngle = SceneDocument.lightAngle(bearing: Double(i + 1) * 3 * .pi / 180)
                let t = CFAbsoluteTimeGetCurrent()
                let f = autoreleasepool { render(d, cached: true) }
                if i > 0 { ts.append((CFAbsoluteTimeGetCurrent() - t) * 1000) }
                if i == 5, LaunchEnvironment.values["VITRO_REGIONSPLIT"] != nil {
                    print(String(format: "    (last frame's renderer: finalize %.1f ms, render %.1f ms)", f.finalizeMs, f.renderMs))
                }
            }
            return ts.sorted()[2]
        }
        let wholeFrame = render(doc, cached: false)
        let wholeMs = timed()
        guard let whole = wholeFrame.image, let wholePixels = HalfImage(whole) else { print("regioncheck: no render"); return }
        print(String(format: "regioncheck: %@ at %.2f×: %d×%d, %d parts, whole %.1f ms", (path as NSString).lastPathComponent, scale,
                     whole.width, whole.height, max(stack.count, 1), wholeMs))
        // --noise: a second whole render, to show how far two whole renders already differ in each shown part.
        let again = arguments.contains("--noise") ? render(doc, cached: false).image.flatMap { HalfImage($0) } : nil
        let W = doc.canvasWidth, H = doc.canvasHeight
        var shown: [(String, CGRect)] = []
        if let r = value("--region")?.split(separator: ",").compactMap({ Double($0) }), r.count == 4 {
            shown = [("given", CGRect(x: r[0], y: r[1], width: r[2], height: r[3]))]
        } else {
            let w = W * 0.4, h = H * 0.4
            shown = [("middle", CGRect(x: (W - w) / 2, y: (H - h) / 2, width: w, height: h)),
                     ("top-left", CGRect(x: 0, y: 0, width: w, height: h)),
                     ("bottom-right", CGRect(x: W - w, y: H - h, width: w, height: h)),
                     ("right-strip", CGRect(x: W * 0.7, y: H * 0.1, width: W * 0.3, height: H * 0.8))]
        }
        let canvasPixels = CGRect(x: 0, y: 0, width: whole.width, height: whole.height)
        var failed = 0
        for (name, rect) in shown {
            // The tile: the shown part grown by the margin, in whole pixels, on the canvas.
            // (--whole-shapes: grown further to every glass shape it reaches, and that shape's margin.)
            let grown = arguments.contains("--whole-shapes") ? doc.glassCovering(rect.insetBy(dx: -margin, dy: -margin), reach: margin)
                : rect.insetBy(dx: -margin, dy: -margin)
            let tile = CGRect(x: grown.minX * scale, y: grown.minY * scale,
                              width: grown.width * scale, height: grown.height * scale).integral.intersection(canvasPixels)
            let inner = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
                .integral.intersection(canvasPixels)
            engine.region = tile
            let frame = render(doc, cached: false)
            let ms = timed()
            engine.region = nil
            guard let image = frame.image, let tilePixels = HalfImage(image), image.width == Int(tile.width), image.height == Int(tile.height) else {
                print("  \(name): tile \(frame.image.map { "\($0.width)×\($0.height)" } ?? "missing"), expected \(Int(tile.width))×\(Int(tile.height)) FAIL")
                failed += 1
                continue
            }
            // Differences in 8-bit levels: in the shown part, and by distance (pixels) from the tile's inner edges.
            var maxIn: Float = 0, sumIn: Double = 0, countIn = 0, over2 = 0, noiseMax: Float = 0, noiseOver2 = 0, both = 0
            var bands = [Float](repeating: 0, count: 32)   // 8 px each
            let tw = Int(tile.width), th = Int(tile.height), tx = Int(tile.minX), ty = Int(tile.minY)
            let diff = UnsafeMutablePointer<UInt8>.allocate(capacity: tw * th * 4)
            defer { diff.deallocate() }
            for y in 0..<th {
                for x in 0..<tw {
                    let a = tilePixels.pixel(x, y), b = wholePixels.pixel(tx + x, ty + y)
                    let d = simd_abs(a - b) * 255
                    let m = max(d.x, d.y, d.z, d.w)
                    let o = (y * tw + x) * 4
                    let v = UInt8(min(255, m * 16))
                    diff[o] = v; diff[o + 1] = v; diff[o + 2] = v; diff[o + 3] = 255
                    let cx = tx + x, cy = ty + y
                    if inner.contains(CGPoint(x: CGFloat(cx) + 0.5, y: CGFloat(cy) + 0.5)) {
                        maxIn = max(maxIn, m); sumIn += Double(m); countIn += 1
                        if m > 2 { over2 += 1 }
                        if let again {
                            let n = simd_abs(again.pixel(cx, cy) - b) * 255
                            let nm = max(n.x, n.y, n.z, n.w)
                            noiseMax = max(noiseMax, nm)
                            if nm > 2 { noiseOver2 += 1; if m > 2 { both += 1 } }
                        }
                    }
                    // Distance from the tile's edges that are not the canvas's.
                    var dist = Int.max
                    if tile.minX > 0 { dist = min(dist, x) }
                    if tile.minY > 0 { dist = min(dist, y) }
                    if tile.maxX < canvasPixels.maxX { dist = min(dist, tw - 1 - x) }
                    if tile.maxY < canvasPixels.maxY { dist = min(dist, th - 1 - y) }
                    if dist < 256 { bands[dist / 8] = max(bands[dist / 8], m) }
                }
            }
            let mean = countIn > 0 ? sumIn / Double(countIn) : 0
            let ok = maxIn <= 3 && mean <= 0.2
            if !ok { failed += 1 }
            print(String(format: "  %@: tile %d×%d at (%d, %d), %.1f ms (%.0f%% of the whole); shown part: max %.2f, mean %.3f levels, %d px over 2 %@",
                         name, tw, th, tx, ty, ms, ms / wholeMs * 100, maxIn, mean, over2, ok ? "ok" : "FAIL"))
            if again != nil {
                print(String(format: "    two whole renders: max %.2f levels, %d px over 2 (%d of them also over 2 in the tile)", noiseMax, noiseOver2, both))
            }
            print("    max by distance from the tile's edge (8 px bands): " + bands.map { String(format: "%.0f", $0) }.joined(separator: " "))
            if let cut = Rasterizer.cutOut(whole, tile) { _ = Rasterizer.writePNG(cut, to: dir.appendingPathComponent("\(name)-whole.png")) }
            _ = Rasterizer.writePNG(image, to: dir.appendingPathComponent("\(name)-tile.png"))
            if let ctx = CGContext(data: diff, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: tw * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let d = ctx.makeImage() {
                _ = Rasterizer.writePNG(d, to: dir.appendingPathComponent("\(name)-diff16.png"))
            }
        }
        print(failed == 0 ? "regioncheck: all passed" : "regioncheck: \(failed) failed")
        fflush(stdout)
    }
}

extension SceneDocument {
    /// `r` (canvas units) grown until it holds every glass shape it reaches, each with `reach` around it: a part of the
    /// canvas renders a shape it cuts differently (gen 27's rim, the iOS helper's piece), and the parts below give the
    /// glass nothing outside the part to refract.
    func glassCovering(_ r: CGRect, reach: Double) -> CGRect {
        var out = r
        while true {
            let before = out
            for g in groups where g.visible {
                for l in g.layers where l.visible && (l.glass || g.usesSystemGlass) {
                    let f = drawnFrame(of: l, in: g).insetBy(dx: -reach, dy: -reach)
                    if f.intersects(out) { out = out.union(f) }
                }
            }
            if out == before { break }
        }
        return out.intersection(CGRect(origin: .zero, size: canvas))
    }
}

/// `--tilecheck scene.json`: the canvas zoomed in, through the Store without a window. The whole canvas at 2×, then a
/// part of it shown (`Store.setVisibleCanvas`): a frame of that part and its margin only; a pan past it renders the new
/// part, a small one nothing; after an edit, once it rests, a whole frame at half the resolution to show around the part
/// (`RenderedFrame.base`); zoomed out, the whole again; and the part matches the same scene's whole frame.
extension SelfTest {
    @MainActor static func runTileCheck(_ path: String) {
        guard let data = FileManager.default.contents(atPath: path), var doc = try? JSONDecoder().decode(SceneDocument.self, from: data) else {
            print("tilecheck: cannot read \(path)"); return
        }
        if doc.background.kind == .video { doc.background.videoTime = 1 }
        var fails = 0
        func check(_ what: String, _ ok: Bool, _ detail: String = "") {
            print("\(ok ? "ok" : "FAIL") \(what)\(detail.isEmpty ? "" : ": \(detail)")")
            if !ok { fails += 1 }
        }
        SystemGlassPresets.shared.load()
        waitForSimulators(doc)
        let store = Store()
        var frames: [RenderedFrame] = []
        store.frameSink = { if let f = $0 { frames.append(f) } }
        func wait(_ seconds: Double = 30, for ok: (RenderedFrame) -> Bool) -> RenderedFrame? {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if let f = frames.first(where: ok) { return f }
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            return nil
        }
        func ms(_ f: RenderedFrame) -> String { String(format: "%.1f ms", (f.finishedAt - f.startedAt) * 1000) }
        func units(_ r: CGRect, _ k: Double) -> CGRect { CGRect(x: r.minX / k, y: r.minY / k, width: r.width / k, height: r.height / k) }
        store.document = doc
        store.setDisplayScale(2)
        let W = doc.canvasWidth, H = doc.canvasHeight, full = W * 2
        guard let first = wait(for: { $0.region == nil && !$0.base && $0.pixelSize.width == full }) else { print("tilecheck: no whole frame at 2×"); return }
        check("whole canvas at 2×", true, "\(Int(first.pixelSize.width))×\(Int(first.pixelSize.height)), \(ms(first))")

        // Zoomed in on the middle.
        let v = CGRect(x: W * 0.3, y: H * 0.3, width: W * 0.4, height: H * 0.4)
        frames.removeAll()
        store.setVisibleCanvas(v)
        store.render()
        guard let tile = wait(for: { $0.region != nil && $0.pixelSize.width == full }), let r = tile.region else {
            check("a part when zoomed in", false, frames.map { "\(Int($0.pixelSize.width)) region \($0.region.map { "\($0)" } ?? "none")\($0.base ? " base" : "")" }.joined(separator: "; "))
            return
        }
        check("a part when zoomed in", units(r, 2).insetBy(dx: -0.5, dy: -0.5).contains(v) && r.width * r.height < full * H * 2,
              "\(Int(r.width))×\(Int(r.height)) at (\(Int(r.minX)), \(Int(r.minY))), \(ms(tile))")
        check("the part's image is the part's size", tile.image?.width == Int(r.width) && tile.image?.height == Int(r.height))

        // A small pan stays in the part; a larger one renders the next.
        frames.removeAll()
        let small = v.offsetBy(dx: Store.tileMargin / 2, dy: 0)
        store.setVisibleCanvas(small)
        check("a small pan renders nothing", wait(0.5, for: { _ in true }) == nil)
        let far = CGRect(x: W - v.width, y: H - v.height, width: v.width, height: v.height)   // the corner: past the part
        check("the corner is past the part", !units(r, 2).contains(far))
        store.setVisibleCanvas(far)
        if let next = wait(for: { $0.region != nil }), let nr = next.region {
            check("a pan past the part renders the next", units(nr, next.pixelSize.width / W).insetBy(dx: -0.5, dy: -0.5).contains(far),
                  "\(Int(nr.width))×\(Int(nr.height)) at (\(Int(nr.minX)), \(Int(nr.minY)))")
        } else { check("a pan past the part renders the next", false, "no frame") }

        // An edit: parts while it changes, then at rest a whole frame at half the resolution under the part.
        frames.removeAll()
        store.document.lightAngle += 0.2
        let edited = wait(for: { $0.region != nil && $0.pixelSize.width == full && $0.document?.lightAngle == store.document.lightAngle })
        check("an edit renders the part", edited != nil, edited.map(ms) ?? "no frame")
        let base = wait(3, for: { $0.base })
        check("at rest, a whole base frame at half the resolution", base.map { $0.region == nil && $0.pixelSize.width == W && $0.document == edited?.document } ?? false,
              base.map { "\(Int($0.pixelSize.width))×\(Int($0.pixelSize.height)), \(ms($0))" } ?? "none")
        frames.removeAll()
        check("no second base frame for the same scene", wait(1, for: { $0.base }) == nil)

        // Zoomed out: the whole again; the part as it was matches it.
        store.setVisibleCanvas(nil)
        guard let whole = wait(for: { $0.region == nil && !$0.base && $0.pixelSize.width == full }) else { check("zoomed out: the whole canvas", false); return }
        check("zoomed out: the whole canvas", whole.document == edited?.document, ms(whole))
        if let e = edited, let er = e.region, let a = e.image.flatMap(HalfImage.init), let b = whole.image.flatMap(HalfImage.init) {
            var worst: Float = 0, over = 0
            let diff = UnsafeMutablePointer<UInt8>.allocate(capacity: a.width * a.height * 4)
            defer { diff.deallocate() }
            for y in 0..<a.height {
                for x in 0..<a.width {
                    let d = simd_abs(a.pixel(x, y) - b.pixel(Int(er.minX) + x, Int(er.minY) + y)) * 255
                    let m = max(d.x, d.y, d.z, d.w)
                    worst = max(worst, m)
                    if m > 2 { over += 1 }
                    let o = (y * a.width + x) * 4, g = UInt8(min(255, m * 16))
                    diff[o] = g; diff[o + 1] = g; diff[o + 2] = g; diff[o + 3] = 255
                }
            }
            if let out = value("--out"), let ctx = CGContext(data: diff, width: a.width, height: a.height, bitsPerComponent: 8, bytesPerRow: a.width * 4,
                                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
               let d = ctx.makeImage() {
                _ = Rasterizer.writePNG(d, to: URL(fileURLWithPath: out).appendingPathComponent("tilecheck-diff16.png"))
                if let cut = Rasterizer.cutOut(whole.image!, er) { _ = Rasterizer.writePNG(cut, to: URL(fileURLWithPath: out).appendingPathComponent("tilecheck-whole.png")) }
                _ = Rasterizer.writePNG(e.image!, to: URL(fileURLWithPath: out).appendingPathComponent("tilecheck-tile.png"))
            }
            // (Two whole renders differ as much, in the same places: the iOS helper's glass and the balls' outlines,
            // `--regioncheck --noise`. desk.json: 274–377 px of 3.5 M.)
            check("the part matches the whole frame", over * 2000 < a.width * a.height, String(format: "max %.2f levels, %d px over 2 of %d", worst, over, a.width * a.height))
        }
        print(fails == 0 ? "tilecheck: all passed" : "tilecheck: \(fails) failed")
        fflush(stdout)
    }
}
