import AppKit

extension SelfTest {
    /// `--rotatecheck in.icon --rotateout out.icon [--angle 30] [--addshapes]`: every layer that can turn rotated by the angle (and,
    /// with --addshapes, a shape and a text layer added to the top group first), saved; then read back and saved
    /// again. Compare the saved icon's renders with `vitro verify out.icon`.
    @MainActor static func runRotateCheck(_ input: String, _ output: String) {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { fails += 1 } }
        let angle = value("--angle").flatMap(Double.init) ?? 30
        let out = URL(fileURLWithPath: output)
        guard var doc = try? IconFile.read(URL(fileURLWithPath: input)) else { print("rotatecheck: cannot read \(input)"); exit(3) }
        if arguments.contains("--addshapes"), let top = doc.groups.indices.last {
            var shape = LayerModel(name: "Bar", kind: .shape, x: 512, y: 300, width: 420, height: 120, radius: 60)
            shape.fill = Fill(kind: .automatic)
            var text = LayerModel(name: "Word", kind: .text, x: 512, y: 760)
            text.text = "Vitro"
            text.fontSize = 150
            doc.groups[top].layers += [shape, text]
        }
        var before: [UUID: (CGPoint, CGSize)] = [:]
        for gi in doc.groups.indices {
            for li in doc.groups[gi].layers.indices where LayerRotation.rotatable(doc.groups[gi].layers[li]) {
                let f = doc.drawnFrame(of: doc.groups[gi].layers[li], in: doc.groups[gi])
                before[doc.groups[gi].layers[li].id] = (CGPoint(x: f.midX, y: f.midY), f.size)
                doc.groups[gi].layers[li].rotation = angle
            }
        }
        for gi in doc.groups.indices {
            for l in doc.groups[gi].layers where l.rotates {
                // What it draws now lies within its old drawn box turned about that box's centre (a rounded bar's or
                // a knot's own box is smaller, and centred elsewhere).
                let f = doc.drawnFrame(of: l, in: doc.groups[gi])
                guard let (c, s) = before[l.id] else { continue }
                let box = CGRect(x: c.x - s.width / 2, y: c.y - s.height / 2, width: s.width, height: s.height)
                let t = CGAffineTransform(translationX: -c.x, y: -c.y).concatenating(CGAffineTransform(rotationAngle: angle * .pi / 180))
                    .concatenating(CGAffineTransform(translationX: c.x, y: c.y))
                let turned = box.applying(t)
                check(turned.insetBy(dx: -3, dy: -3).contains(f) && f.width > 0.4 * turned.width,
                      String(format: "“%@” turned in place: drawn %.0f × %.0f at (%.0f, %.0f), within %.0f × %.0f at (%.0f, %.0f)",
                             l.name, f.width, f.height, f.midX, f.midY, turned.width, turned.height, turned.midX, turned.midY))
            }
        }
        try? FileManager.default.removeItem(at: out)
        do { try IconFile.write(doc, to: out) } catch { print("rotatecheck: cannot write: \(error)"); exit(3) }
        guard let back = try? IconFile.read(out) else { print("rotatecheck: cannot read back"); exit(3) }
        let turned = doc.groups.flatMap(\.layers).filter(\.rotates)
        let reread = back.groups.flatMap(\.layers).filter(\.rotates)
        check(turned.count == reread.count, "\(reread.count) of \(turned.count) rotated layers read back rotated")
        for l in turned {
            guard let r = reread.first(where: { $0.name == l.name }) else { continue }
            check(abs((r.rotation ?? 0) - angle) < 1e-9 && r.kind == l.kind && abs(r.width - l.width) < 1e-6 && abs(r.height - l.height) < 1e-6,
                  "“\(l.name)” read back: \(r.kind.rawValue), \(r.rotation ?? 0)°, \(r.width) × \(r.height)")
        }
        let again = out.deletingLastPathComponent().appendingPathComponent(out.deletingPathExtension().lastPathComponent + " again.icon")
        try? FileManager.default.removeItem(at: again)
        _ = try? IconFile.write(back, to: again)
        let a = try? Data(contentsOf: out.appendingPathComponent("icon.json")), b = try? Data(contentsOf: again.appendingPathComponent("icon.json"))
        check(a != nil && a == b, "saved again: the same icon.json")
        // The app: Arrange ▸ Rotate, undo, and the canvas outline around the turned artwork.
        let store = Store()
        var plain = IconFile.newDocument()
        let bar = LayerModel(name: "Bar", kind: .shape, x: 512, y: 512, width: 600, height: 100, radius: 50)
        var ring = LayerModel(name: "Ring", kind: .ring, x: 512, y: 512)
        ring.ring = RingSpec()
        plain.groups = [GroupModel(name: "G", layers: [bar, ring])]
        store.document = plain
        store.select([.layer(bar.id)], primary: .layer(bar.id))
        check(store.canRotate, "Rotate is offered for a shape")
        store.rotate(by: 90)
        let turnedBar = store.document.groups[0].layers[0]
        check(turnedBar.rotation == 90, "Rotate Right: 90°")
        let outline = ShapeOutlines.shared.path(store.document, .layer(bar.id))?.boundingBoxOfPath ?? .null
        check(abs(outline.width - 100) < 2 && abs(outline.height - 600) < 2,
              String(format: "the canvas outline turns with it: %.0f × %.0f", outline.width, outline.height))
        check(ShapeOutlines.shared.hit(store.document, at: CGPoint(x: 512, y: 300)) != nil
              && ShapeOutlines.shared.hit(store.document, at: CGPoint(x: 300, y: 512)) == nil, "clicks hit the turned shape")
        // An edge highlight follows the turned outline; Fit to Grid measures it turned.
        store.select([.layer(bar.id)], primary: .layer(bar.id))
        store.addEdgeHighlight(each: false)
        let highlight = store.document.groups.flatMap(\.layers).first { $0.highlight != nil }
        let hbox = highlight.flatMap { h in store.document.groups.first { $0.layers.contains { $0.id == h.id } }.map { store.document.drawnFrame(of: h, in: $0) } } ?? .null
        check(abs(hbox.width - 100) < 3 && abs(hbox.height - 600) < 3, String(format: "an edge highlight lies on the turned bar: %.0f × %.0f", hbox.width, hbox.height))
        store.select([.layer(bar.id)], primary: .layer(bar.id))
        store.fitToGrid(.square512)
        if let (gi, li) = store.document.indices(ofLayer: bar.id) {
            let f = store.document.drawnFrame(of: store.document.groups[gi].layers[li], in: store.document.groups[gi])
            check(abs(f.height - 512) < 2 && abs(f.midX - 512) < 1 && abs(f.midY - 512) < 1, String(format: "Fit to Grid fits it turned: %.0f × %.0f", f.width, f.height))
        }
        store.rotate(by: 90)
        store.rotate(by: 180)
        check(store.document.groups[0].layers.first { $0.id == bar.id }?.rotation == nil, "a whole turn is no rotation")
        store.select([.layer(ring.id)], primary: .layer(ring.id))
        check(!store.canRotate, "a ring does not rotate")
        let assets = (try? FileManager.default.contentsOfDirectory(atPath: out.appendingPathComponent("Assets").path))?.sorted() ?? []
        print("assets: " + assets.joined(separator: ", "))
        print(fails == 0 ? "all passed" : "\(fails) failed")
        exit(fails == 0 ? 0 : 1)
    }
}

extension SelfTest {
    /// `--flipcheck in.icon --flipout out.icon [--vertical] [--angle 30]`: every layer that can turn turned by the angle
    /// (default 0) and flipped, saved, read back and saved again; Store's flips composed. Compare the saved icon's
    /// renders with `vitro verify out.icon`. Headless.
    @MainActor static func runFlipCheck(_ input: String, _ output: String) {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { fails += 1 } }
        let angle = value("--angle").flatMap(Double.init) ?? 0
        let vertical = arguments.contains("--vertical")
        guard let doc = try? IconFile.read(URL(fileURLWithPath: input)) else { print("flipcheck: cannot read \(input)"); exit(3) }
        let store = Store()
        store.document = doc
        var boxes: [UUID: CGRect] = [:]
        for g in doc.groups { for l in g.layers where LayerRotation.rotatable(l) { boxes[l.id] = doc.drawnFrame(of: l, in: g) } }
        let ids = Array(boxes.keys)
        store.select(ids.map { .layer($0) }, primary: ids.first.map { .layer($0) })
        if angle != 0 { store.rotate(by: angle) }
        store.flip(horizontal: !vertical)
        let flippedDoc = store.document
        for g in flippedDoc.groups {
            for l in g.layers where ids.contains(l.id) {
                check(l.flipped == true, "“\(l.name)” is flipped, rotation \(l.rotation ?? 0)°")
                if angle == 0 {
                    let f = flippedDoc.drawnFrame(of: l, in: g), b = boxes[l.id]!
                    check(abs(f.midX - b.midX) < 1 && abs(f.midY - b.midY) < 1 && abs(f.width - b.width) < 1 && abs(f.height - b.height) < 1,
                          String(format: "“\(l.name)” flips in place: %.0f × %.0f at %.0f, %.0f", f.width, f.height, f.midX, f.midY))
                }
            }
        }
        let out = URL(fileURLWithPath: output)
        try? FileManager.default.removeItem(at: out)
        do { try IconFile.write(flippedDoc, to: out) } catch { print("FAIL write: \(error)"); exit(1) }
        let first = try? String(contentsOf: out.appendingPathComponent("icon.json"), encoding: .utf8)
        guard let back = try? IconFile.read(out) else { print("FAIL read back"); exit(1) }
        let flips = back.groups.flatMap(\.layers).filter { $0.flipped == true }.count
        check(flips == ids.count, "read back: \(flips) of \(ids.count) layers flipped")
        _ = try? IconFile.write(back, to: out)
        check(first == (try? String(contentsOf: out.appendingPathComponent("icon.json"), encoding: .utf8)), "saved again: the same icon.json")
        // Composition: H twice and V twice undo themselves; H then V is a half turn.
        let bar = LayerModel(name: "Bar", kind: .shape, x: 512, y: 512, width: 600, height: 100, radius: 50)
        var plain = IconFile.newDocument()
        plain.groups = [GroupModel(name: "G", layers: [bar])]
        store.document = plain
        store.select([.layer(bar.id)], primary: .layer(bar.id))
        func state() -> (Double?, Bool?) { let l = store.document.groups[0].layers[0]; return (l.rotation, l.flipped) }
        store.rotate(by: 30); store.flip(horizontal: true)
        check(state() == (-30, true), "Flip Horizontal of 30°: −30°, flipped")
        store.flip(horizontal: true)
        check(state() == (30, nil), "flipped back: 30°")
        store.flip(horizontal: false); store.flip(horizontal: false)
        check(state() == (30, nil), "Flip Vertical twice: 30°")
        store.rotate(by: -30); store.flip(horizontal: true); store.flip(horizontal: false)
        check(state() == (180, nil), "Flip Horizontal then Vertical: a half turn")
        let assets = (try? FileManager.default.contentsOfDirectory(atPath: out.appendingPathComponent("Assets").path))?.sorted() ?? []
        print("assets: " + assets.joined(separator: ", "))
        print(fails == 0 ? "all passed" : "\(fails) failed")
        exit(fails == 0 ? 0 : 1)
    }
}

extension SelfTest {
    /// `--turncheck folder`: a layer turned in memory while being transformed (`LayerRotation.previewing`) draws,
    /// measures and outlines as its rotated file does, for shapes, text, an SVG whose drawing is off its page's centre
    /// and a bitmap, at several angles, flipped and not. Writes the test artwork and the worst pair to the folder.
    @MainActor static func runTurnCheck(folder: String) {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { fails += 1 } }
        let dir = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // An SVG drawing off its page's centre, and a lopsided bitmap.
        let svgURL = dir.appendingPathComponent("turn.svg")
        try? """
        <svg xmlns="http://www.w3.org/2000/svg" width="400" height="300" viewBox="0 0 800 600">
        <rect x="380" y="120" width="320" height="140" rx="40" fill="#3070e0"/><circle cx="460" cy="380" r="90" fill="#e05020"/></svg>
        """.write(to: svgURL, atomically: true, encoding: .utf8)
        let pngURL = dir.appendingPathComponent("turn.png")
        if let ctx = Rasterizer.context(300, 200) {
            ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.3, blue: 0.2, alpha: 1))
            ctx.fill(CGRect(x: 20, y: 30, width: 200, height: 60))
            ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.9, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: 180, y: 90, width: 100, height: 100))
            if let image = ctx.makeImage() { _ = Rasterizer.writePNG(image, to: pngURL) }
        }
        var shape = LayerModel(name: "Bar", kind: .shape, x: 700, y: 400, width: 420, height: 120, radius: 60)
        shape.fill = Fill(kind: .automatic)
        var text = LayerModel(name: "Word", kind: .text, x: 900, y: 600)
        text.text = "Vitro"
        text.fontSize = 150
        var svg = LayerModel(name: "SVG", kind: .image, x: 960, y: 540, width: 400, height: 300)
        svg.path = svgURL.path
        var png = LayerModel(name: "PNG", kind: .image, x: 600, y: 500, width: 300, height: 200)
        png.path = pngURL.path
        var gradient = shape
        gradient.name = "Gradient bar"
        gradient.fill = Fill(kind: .gradient)

        // Alpha and colour compared on the same RGBA8 page: the mean difference in levels and the share of pixels more than 48 off.
        func pixels(_ image: CGImage) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
            data.withUnsafeMutableBytes { raw in
                let ctx = CGContext(data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                    space: Rasterizer.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                ctx?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            return data
        }
        var worst = (diff: 0.0, name: "", a: nil as CGImage?, b: nil as CGImage?)
        for base in [shape, gradient, text, svg, png] {
            let g = GroupModel(name: "G", layers: [base])
            let doc = SceneDocument()
            for angle in [0.0, 17, 30, 45, 90, -60, 135, 180] {
                for flip in [false, true] {
                  for stretch in [nil, CGSize(width: 1.6, height: 0.7)] {   // stretched along its own sides first
                    if angle == 0 && !flip && stretch == nil { continue }
                    var l = base
                    l.rotation = angle == 0 ? nil : angle
                    l.flipped = flip ? true : nil
                    l.stretch = stretch
                    let what = "\(base.name) \(Int(angle))°" + (flip ? " flipped" : "") + (stretch != nil ? " stretched" : "")
                    LayerRotation.setPreviewing([])
                    let fileImage = Rasterizer.image(for: l, pixelScale: 1), fileFrame = doc.frame(of: l, in: g)
                    let fileDrawn = doc.drawnFrame(of: l, in: g), fileOutline = EdgeHighlights.outline(l, in: g, document: doc)?.boundingBoxOfPath
                    LayerRotation.setPreviewing([l.id])
                    let memImage = Rasterizer.image(for: l, pixelScale: 1), memFrame = doc.frame(of: l, in: g)
                    let memDrawn = doc.drawnFrame(of: l, in: g), memOutline = EdgeHighlights.outline(l, in: g, document: doc)?.boundingBoxOfPath
                    LayerRotation.setPreviewing([])
                    func near(_ a: CGRect?, _ b: CGRect?, _ tol: Double) -> Bool {
                        guard let a, let b else { return a == nil && b == nil }
                        return abs(a.minX - b.minX) <= tol && abs(a.minY - b.minY) <= tol && abs(a.maxX - b.maxX) <= tol && abs(a.maxY - b.maxY) <= tol
                    }
                    check(near(fileFrame, memFrame, 1e-6), "\(what): frame \(fileFrame) = \(memFrame)")
                    check(near(fileDrawn, memDrawn, 1.5), "\(what): drawn part \(fileDrawn.integral) ≈ \(memDrawn.integral)")
                    check(near(fileOutline, memOutline, 1.5), "\(what): outline \(fileOutline.map(\.integral).map(String.init(describing:)) ?? "none") ≈ \(memOutline.map(\.integral).map(String.init(describing:)) ?? "none")")
                    guard let a = fileImage, let b = memImage, a.width == b.width, a.height == b.height else {
                        check(false, "\(what): bitmaps \(fileImage.map { "\($0.width)×\($0.height)" } ?? "none") vs \(memImage.map { "\($0.width)×\($0.height)" } ?? "none")")
                        continue
                    }
                    let pa = pixels(a), pb = pixels(b)
                    var sum = 0, off = 0
                    for i in pa.indices { let d = abs(Int(pa[i]) - Int(pb[i])); sum += d; if d > 48 { off += 1 } }
                    let mean = Double(sum) / Double(pa.count), share = Double(off) / Double(pa.count)
                    if mean > worst.diff { worst = (mean, what, a, b) }
                    // Text: its file is drawn by the SVG renderer, in memory by Core Graphics; their antialiasing differs
                    // at the glyphs' edges by up to 1% of the pixels (no shift), more edge than a bar has.
                    check(mean < 1 && share < (base.kind == .text ? 0.01 : 0.005), String(format: "\(what): bitmap %d×%d, mean %.3f levels, %.3f%% over 48", a.width, a.height, mean, share * 100))
                  }
                }
            }
        }
        if let a = worst.a, let b = worst.b {
            _ = Rasterizer.writePNG(a, to: dir.appendingPathComponent("worst-file.png"))
            _ = Rasterizer.writePNG(b, to: dir.appendingPathComponent("worst-memory.png"))
            print(String(format: "worst: \(worst.name), mean %.3f levels", worst.diff))
        }
        print(fails == 0 ? "turncheck: all passed" : "turncheck: \(fails) failed")
        exit(fails == 0 ? 0 : 1)
    }
}
