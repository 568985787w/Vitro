import AppKit

extension SelfTest {
    /// `--fillcheck T.icon --fillout folder`: fills only Vitro draws, saved into the layers' artwork. A star with a
    /// four-colour diagonal gradient; a turned bar, its two colours not at the ends, placed differently in Dark; T's SVG
    /// filled with a picture in Dark only. Saved, the file holds what Icon Composer can show (bitmaps with a fill of
    /// None, a copy for Dark); read back, the layers are as they were; drawn as Icon Composer reads the file, each
    /// appearance looks as Vitro draws it; saved again, no files are left over. And T in one colour in Default with
    /// the four in Dark, and the other way round.
    @MainActor static func runFillCheck(_ input: String, folder: String) {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { fails += 1 } }
        let out = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        guard let original = try? IconFile.read(URL(fileURLWithPath: input)), let group = original.groups.first,
              let art = group.layers.first(where: { $0.kind == .image && Rasterizer.isSVG($0.path) }) else { print("fillcheck: cannot read \(input)"); exit(3) }

        // A picture for the image fill: a diagonal gradient with a disc.
        let picture = out.appendingPathComponent("picture.png")
        if let ctx = CGContext(data: nil, width: 512, height: 512, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
           let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [CGColor(srgbRed: 0.1, green: 0.3, blue: 0.9, alpha: 1),
                                                                                          CGColor(srgbRed: 0.95, green: 0.5, blue: 0.1, alpha: 1)] as CFArray, locations: nil) {
            ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: 512, y: 512), options: [])
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 0.3, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: 160, y: 160, width: 190, height: 190))
            if let im = ctx.makeImage() { _ = Rasterizer.writePNG(im, to: picture) }
        }

        var doc = original
        doc.groups = [group]
        var star = LayerModel(name: "Star", kind: .shape, x: 380, y: 420, width: 380, height: 361, radius: 16)
        star.shape = ShapeSpec(kind: .star)
        var four = Fill(kind: .gradient)
        four.setStops([GradientStop(color: RGBA(r: 0.95, g: 0.2, b: 0.2), location: 0), GradientStop(color: RGBA(r: 1, g: 0.85, b: 0.1), location: 0.35),
                       GradientStop(color: RGBA(r: 0.2, g: 0.8, b: 0.35), location: 0.7), GradientStop(color: RGBA(r: 0.2, g: 0.35, b: 0.95), location: 1)])
        four.axis = GradientAxis(x0: 0, y0: 0, x1: 1, y1: 1)
        star.fill = four
        var bar = LayerModel(name: "Bar", kind: .shape, x: 650, y: 700, width: 320, height: 150, radius: 50)
        bar.rotation = 30
        bar.scale = 0.8
        var inner = Fill(kind: .gradient)
        inner.setStops([GradientStop(color: RGBA(r: 0.1, g: 0.1, b: 0.2), location: 0.2), GradientStop(color: RGBA(r: 0.6, g: 0.9, b: 1), location: 0.8)])
        bar.fill = inner
        bar.variants = StyleVariants(base: bar.styleValues(), specialized: ["dark": ["position": .position(600, 640, 0.95)]])
        var a = art
        a.fill = Fill(kind: .automatic)
        var pic = Fill(kind: .image)
        pic.imagePath = picture.path
        a.variants = StyleVariants(base: a.styleValues(), specialized: ["dark": ["fill": .fill(pic)]])
        doc.groups[0].layers = [a, star, bar]
        doc.showCurrent()
        check(four.isMultiStop && inner.isMultiStop && four.allStops.count == 4, "four colours, and two not at the ends, are Vitro's own gradients")

        let url = out.appendingPathComponent("Filled.icon")
        try? FileManager.default.removeItem(at: url)
        do { try IconFile.write(doc, to: url) } catch { check(false, "write: \(error)"); exit(1) }
        let first = out.appendingPathComponent("Filled (first save).icon")   // kept for `vitro verify`
        try? FileManager.default.removeItem(at: first)
        try? FileManager.default.copyItem(at: url, to: first)

        // The file as Icon Composer reads it.
        let json = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url.appendingPathComponent("icon.json")))) as? [String: Any] ?? [:]
        let layers = ((json["groups"] as? [[String: Any]])?.first?["layers"] as? [[String: Any]]) ?? []
        func named(_ n: String) -> [String: Any]? { layers.first { $0["name"] as? String == n } }
        let png = { (o: [String: Any]?) in (o?["image-name"] as? String)?.hasSuffix(".png") == true }
        check(layers.count == 4, "saved as four layers: T, T's Dark copy, Star, Bar (\(layers.count))")
        check(png(named("Star")) && named("Star")?["fill"] as? String == "none", "Star: a bitmap with a fill of None")
        // The star's bitmap the right way up: its top point at the top centre, its two feet at the bottom with a gap.
        if let n = named("Star")?["image-name"] as? String,
           let src = CGImageSourceCreateWithURL(url.appendingPathComponent("Assets/\(n)") as CFURL, nil),
           let im = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            let w = im.width, h = im.height
            var px = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.draw(im, in: CGRect(x: 0, y: 0, width: w, height: h))
            func alpha(_ x: Int, _ row: Int) -> UInt8 { px[(row * w + x) * 4 + 3] }   // row 0 the top
            let top = h * 6 / 100, bottom = h * 94 / 100
            check(alpha(w / 2, top) > 128 && alpha(w / 10, top) < 128 && alpha(w / 2, bottom) < 128,
                  "Star's bitmap the right way up (its point at the top)")
        } else { check(false, "Star's bitmap") }
        check(png(named("Bar")) && (named("Bar")?["position-specializations"] as? [[String: Any]])?.isEmpty == false, "Bar: a bitmap, placed differently in Dark")
        let copy = layers.first { ($0["vitro"] as? [String: Any])?["copy-of"] != nil }
        check(png(copy) && copy?["fill"] as? String == "none", "T in Dark: a copy holding the filled bitmap")
        check((named(a.name)?["image-name"] as? String)?.hasSuffix(".svg") == true, "T itself keeps its SVG")
        let assets = (try? FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent("Assets").path)) ?? []
        check(assets.contains("picture.png"), "the picture an image fill shows is in Assets")

        // Read back by Vitro: the layers as they were.
        guard let back = try? IconFile.read(url) else { check(false, "read back"); exit(1) }
        let bl = back.groups.first?.layers ?? []
        check(bl.map(\.id) == doc.groups[0].layers.map(\.id), "read back as the same three layers")
        if bl.count == 3 {
            check(bl[1].kind == .shape && bl[1].shape?.kind == .star && bl[1].fill.allStops == four.allStops && bl[1].fill.axis == four.axis, "Star: a star with its four colours")
            check(bl[2].rotation == 30 && bl[2].fill.allStops == inner.allStops
                  && bl[2].variants?.specialized["dark"]?["position"] == .position(600, 640, 0.95), "Bar: turned, its gradient and its Dark place")
            if case .fill(let f)? = bl[0].variants?.specialized["dark"]?["fill"] {
                check(f.kind == .image && FileManager.default.fileExists(atPath: f.imagePath) && f.imagePath.hasPrefix(url.path), "T: its Dark image fill, the picture in the file")
            } else { check(false, "T: its Dark image fill") }
        }

        // Each appearance as Icon Composer reads the file, against Vitro's own drawing.
        let engine = RenderEngine()
        guard let plainDoc = try? CLI.plain(doc) else { check(false, "plain reading"); exit(1) }
        for ap in [Appearance.default, .dark, .tinted] {
            let c = CLI.column(pixels: 512, platform: .square, doc: doc)
            guard let mine = try? CLI.image(doc, ap, c, rtl: false, tint: doc.tint, engine: engine),
                  let theirs = try? CLI.image(plainDoc, ap, c, rtl: false, tint: doc.tint, engine: engine),
                  let again = try? CLI.image(back, ap, c, rtl: false, tint: doc.tint, engine: engine) else { check(false, "\(ap.title): render"); continue }
            _ = Rasterizer.writePNG(mine, to: out.appendingPathComponent("\(ap.title)-vitro.png"))
            _ = Rasterizer.writePNG(theirs, to: out.appendingPathComponent("\(ap.title)-as-saved.png"))
            let d = levels(Rasterizer.sdr(mine), Rasterizer.sdr(theirs), size: 512)
            let r = levels(Rasterizer.sdr(mine), Rasterizer.sdr(again), size: 512)
            // A bitmap's rim is drawn a little unlike its vector's: the edges differ, the insides match.
            check(d.mean < 0.6 && d.over8 < 0.025, String(format: "%@: as saved %.2f levels mean, %.2f%% over 8 (edges)", ap.title, d.mean, d.over8 * 100))
            check(r.mean < 0.05, String(format: "%@: read back %.2f levels mean", ap.title, r.mean))
        }

        // One colour in one appearance, four in the other: each drawn as Vitro does.
        for (own, what) in [("dark", "one colour, four in Dark"), ("", "four colours, one in Dark")] {
            var one = doc, l = art
            let red = Fill(kind: .solid, color: RGBA(r: 0.9, g: 0.1, b: 0.1))
            l.fill = own.isEmpty ? four : red
            l.variants = StyleVariants(base: l.styleValues(), specialized: ["dark": ["fill": .fill(own.isEmpty ? red : four)]])
            one.groups[0].layers = [l]
            one.showCurrent()
            let c = CLI.column(pixels: 512, platform: .square, doc: one)
            guard let saved = try? CLI.plain(one) else { check(false, what); continue }
            let worst = [Appearance.default, .dark, .tinted].map { ap -> Double in
                guard let a = try? CLI.image(one, ap, c, rtl: false, tint: one.tint, engine: engine),
                      let b = try? CLI.image(saved, ap, c, rtl: false, tint: one.tint, engine: engine) else { return 99 }
                return levels(Rasterizer.sdr(a), Rasterizer.sdr(b), size: 512).mean
            }.max()!
            check(worst < 0.8, String(format: "%@: as saved %.2f levels mean at most", what, worst))
        }

        // Saved again: the same files; with the star's fill a colour, its bitmap goes.
        do { try IconFile.write(back, to: url) } catch { check(false, "write again: \(error)") }
        let again = (try? FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent("Assets").path)) ?? []
        check(Set(again) == Set(assets), "saved again: the same files in Assets (\(again.count))")
        var plainStar = back
        plainStar.groups[0].layers[1].fill = Fill(kind: .solid, color: RGBA(r: 0.3, g: 0.5, b: 0.9))
        plainStar.groups[0].layers[1].variants = nil
        do { try IconFile.write(plainStar, to: url) } catch { check(false, "write with a solid star: \(error)") }
        let third = (try? FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent("Assets").path)) ?? []
        let json3 = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url.appendingPathComponent("icon.json")))) as? [String: Any] ?? [:]
        let star3 = (((json3["groups"] as? [[String: Any]])?.first?["layers"] as? [[String: Any]]) ?? []).first { $0["name"] as? String == "Star" }
        check(!third.contains { $0.hasPrefix("Star") && $0.hasSuffix(".png") } && (star3?["image-name"] as? String)?.hasSuffix(".svg") == true
              && star3?["hidden-specializations"] == nil, "a solid star: its SVG again, its bitmap removed, no per-appearance visibility")
        // As the app saves: the same document in memory, saved in place twice, not read in between.
        let inPlace = out.appendingPathComponent("In place.icon")
        try? FileManager.default.removeItem(at: inPlace)
        var mem = doc
        _ = try? IconFile.write(mem, to: inPlace)
        mem.groups[0].layers[1].fill = Fill(kind: .solid, color: RGBA(r: 0.3, g: 0.5, b: 0.9))
        mem.groups[0].layers[0].variants = nil
        _ = try? IconFile.write(mem, to: inPlace)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: inPlace.appendingPathComponent("Assets").path)) ?? []
        check(left.filter { $0.hasSuffix(" fill.png") } == ["Bar fill.png"],
              "saved in place again without the fills: their bitmaps removed (\(left.sorted().joined(separator: ", ")))")
        print(fails == 0 ? "all passed" : "\(fails) failed")
        exit(fails == 0 ? 0 : 1)
    }
}
