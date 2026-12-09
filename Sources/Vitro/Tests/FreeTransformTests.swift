import AppKit

extension SelfTest {
    /// `--transformcheck`: Free Transform's geometry. A turned shape stretched from a side keeps its opposite side in
    /// place; scaling about a corner keeps that corner; several layers turned about their box keep their distances; a
    /// group scaled about a corner keeps that corner; a turn by 360° comes back; a turned SVG drawing off its page's
    /// centre keeps its drawn centre on the box's.
    @MainActor static func runTransformCheck() {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { fails += 1 } }
        func near(_ a: CGPoint, _ b: CGPoint, _ tol: Double = 0.01) -> Bool { abs(a.x - b.x) <= tol && abs(a.y - b.y) <= tol }
        var doc = SceneDocument()
        var bar = LayerModel(name: "Bar", kind: .shape, x: 700, y: 400, width: 400, height: 100, radius: 50)
        bar.rotation = 30
        var dot = LayerModel(name: "Dot", kind: .shape, x: 1100, y: 600, width: 120, height: 120, radius: 60)
        dot.scale = 1.5
        var g = GroupModel(name: "G", layers: [bar, dot])
        g.x = 40
        g.y = -20
        g.scale = 0.8
        doc.groups = [g]
        func layer(_ d: SceneDocument, _ id: UUID) -> (LayerModel, GroupModel) {
            let (gi, li) = d.indices(ofLayer: id)!
            return (d.groups[gi].layers[li], d.groups[gi])
        }

        // One turned shape: its box is its drawn part, turned.
        guard let t = FreeTransform.begin(doc, layerIDs: [bar.id], groupIDs: []) else { print("transformcheck: no transform"); exit(1) }
        check(t.stretches && abs(t.box.angle - 30) < 1e-9, "one shape: stretches, box turned 30° (\(t.box.angle))")
        check(abs(t.box.half.width - 160) < 1e-6 && abs(t.box.half.height - 40) < 1e-6, "box half size 160 × 40 at group scale 0.8 (\(t.box.half))")
        // Its right side dragged outward by 100 along the box: the left side stays.
        let left = t.box.point(-1, 0), right = t.box.point(1, 0)
        let ux = CGPoint(x: (right.x - left.x) / 320, y: (right.y - left.y) / 320)
        let (d1, b1, _) = t.scaled(handle: (1, 0), to: CGPoint(x: right.x + 100 * ux.x, y: right.y + 100 * ux.y), proportional: false, fromCentre: false)
        let (l1, g1) = layer(d1, bar.id)
        check(abs(l1.width - 525) < 1e-6 && abs(l1.height - 100) < 1e-6, "side stretch: width 400 → 525, height 100 (\(l1.width) × \(l1.height))")
        check(near(b1.point(-1, 0), left), "side stretch: the opposite side stays (\(b1.point(-1, 0)) vs \(left))")
        let f1 = d1.frame(of: { var a = l1; a.rotation = nil; return a }(), in: g1)
        check(near(CGPoint(x: f1.midX, y: f1.midY), b1.center), "side stretch: the layer's centre is the box's")
        // A corner with Shift: proportional, the opposite corner stays.
        let corner = t.box.point(1, 1), opposite = t.box.point(-1, -1)
        let (d2, b2, _) = t.scaled(handle: (1, 1), to: CGPoint(x: opposite.x + 1.5 * (corner.x - opposite.x), y: opposite.y + 1.5 * (corner.y - opposite.y)),
                                proportional: true, fromCentre: false)
        let (l2, _) = layer(d2, bar.id)
        check(abs(l2.width - 600) < 1e-6 && abs(l2.height - 150) < 1e-6 && abs(l2.radius - 75) < 1e-6, "corner with Shift: 1.5× (\(l2.width) × \(l2.height), radius \(l2.radius))")
        check(near(b2.point(-1, -1), opposite), "corner with Shift: the opposite corner stays")
        // Option: about the centre.
        let (_, b3, _) = t.scaled(handle: (1, 1), to: CGPoint(x: t.box.center.x + 2 * (corner.x - t.box.center.x), y: t.box.center.y + 2 * (corner.y - t.box.center.y)),
                               proportional: true, fromCentre: true)
        check(near(b3.center, t.box.center) && abs(b3.half.width - 320) < 1e-6, "Option: about the centre, 2×")
        // Turned by Shift-drag: 15° steps of its own angle.
        let grab = t.box.point(1, -1)
        let c = t.box.center
        let a8 = 8.0 * .pi / 180
        let p8 = CGPoint(x: c.x + (grab.x - c.x) * cos(a8) - (grab.y - c.y) * sin(a8), y: c.y + (grab.x - c.x) * sin(a8) + (grab.y - c.y) * cos(a8))
        let (d4, _) = t.turned(grab: grab, to: p8, snap: true)
        check(abs((layer(d4, bar.id).0.rotation ?? 0) - 45) < 1e-6, "Shift-turn by 8° from 30°: 45° (\(layer(d4, bar.id).0.rotation ?? 0))")
        let (d5, _) = t.turned(grab: grab, to: p8, snap: false)
        check(abs((layer(d5, bar.id).0.rotation ?? 0) - 38) < 1e-6, "turn by 8°: 38°")

        // Two layers turned 90° about their box: each moves round its centre, distances kept, angles add.
        guard let two = FreeTransform.begin(doc, layerIDs: [bar.id, dot.id], groupIDs: []) else { print("no two"); exit(1) }
        check(!two.stretches && two.turns && two.box.angle == 0, "two layers: corners only, turns, box upright")
        let bc = two.box.center
        let g0 = two.box.point(1, 0)
        let (d6, _) = two.turned(grab: g0, to: CGPoint(x: bc.x - (g0.y - bc.y), y: bc.y + (g0.x - bc.x)), snap: false)
        let dotBefore = two.layers[1].center
        let (dl, dg) = layer(d6, dot.id)
        let df = d6.frame(of: dl, in: dg)
        let expect = CGPoint(x: bc.x - (dotBefore.y - bc.y), y: bc.y + (dotBefore.x - bc.x))
        check(near(CGPoint(x: df.midX, y: df.midY), expect), "two layers turned 90°: the dot goes round the box's centre")
        check(abs((dl.rotation ?? 0) - 90) < 1e-6 && abs((layer(d6, bar.id).0.rotation ?? 0) - 120) < 1e-6, "two layers turned 90°: 90° and 120°")
        let (d7, _) = two.turned(grab: g0, to: g0, snap: false)
        check(d7 == doc, "turned by nothing: the document as it was")

        // A group scaled from a corner: the opposite corner stays, every layer's frame scales about it.
        guard let gt = FreeTransform.begin(doc, layerIDs: [], groupIDs: [g.id]) else { print("no group"); exit(1) }
        check(!gt.turns && !gt.stretches, "a group: scales only")
        let anchor = gt.box.point(-1, -1), gc = gt.box.point(1, 1)
        let (d8, _, _) = gt.scaled(handle: (1, 1), to: CGPoint(x: anchor.x + 0.5 * (gc.x - anchor.x), y: anchor.y + 0.5 * (gc.y - anchor.y)), proportional: false, fromCentre: false)
        let gi8 = d8.groupIndex(g.id)!
        check(abs(d8.groups[gi8].scale - 0.4) < 1e-9, "group: scale 0.8 → 0.4")
        for l in doc.groups[0].layers {
            let before = doc.frame(of: l, in: doc.groups[0]), after = d8.frame(of: d8.groups[gi8].layers.first { $0.id == l.id }!, in: d8.groups[gi8])
            let want = CGRect(x: anchor.x + 0.5 * (before.minX - anchor.x), y: anchor.y + 0.5 * (before.minY - anchor.y), width: before.width / 2, height: before.height / 2)
            check(near(after.origin, want.origin) && abs(after.width - want.width) < 0.01, "group: \(l.name)'s frame halves about the corner")
        }

        // An SVG drawing off its page's centre, turned: its drawn centre stays on the box's centre.
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("vitro-transformcheck", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let svgURL = dir.appendingPathComponent("off.svg")
        try? ##"<svg xmlns="http://www.w3.org/2000/svg" width="400" height="300" viewBox="0 0 400 300"><rect x="220" y="40" width="160" height="80" fill="#fff"/></svg>"##
            .write(to: svgURL, atomically: true, encoding: .utf8)
        var svg = LayerModel(name: "SVG", kind: .image, x: 600, y: 500, width: 400, height: 300)
        svg.path = svgURL.path
        var sd = SceneDocument()
        sd.groups = [GroupModel(name: "S", layers: [svg])]
        guard let st = FreeTransform.begin(sd, layerIDs: [svg.id], groupIDs: []) else { print("no svg"); exit(1) }
        check(abs(st.box.half.width - 80) < 1.5 && abs(st.box.half.height - 40) < 1.5, "SVG: the box is its drawing, 160 × 80 (\(st.box.half))")
        let sg = st.box.point(1, 0)
        let a40 = 40.0 * .pi / 180, sc = st.box.center
        let (d9, b9) = st.turned(grab: sg, to: CGPoint(x: sc.x + (sg.x - sc.x) * cos(a40), y: sc.y + (sg.x - sc.x) * sin(a40)), snap: false)
        LayerRotation.setPreviewing([svg.id])
        let (sl, sgp) = layer(d9, svg.id)
        let drawn = d9.drawnFrame(of: sl, in: sgp)
        LayerRotation.setPreviewing([])
        check(near(CGPoint(x: drawn.midX, y: drawn.midY), sc, 1.5), "SVG turned 40°: its drawing's centre stays (\(CGPoint(x: drawn.midX, y: drawn.midY)) vs \(sc))")
        check(abs(b9.angle - 40) < 1e-6, "SVG turned 40°: the box turns with it")
        if let again = FreeTransform.begin(d9, layerIDs: [svg.id], groupIDs: []) {
            check(near(again.box.center, sc, 1e-6) && abs(again.box.angle - 40) < 1e-6, "SVG turned: the box made again is the same")
        }

        // Second round: an image layer stretched out of proportion (`stretch`), turned and not; its box made again is
        // the box the drag left; Shift keeps the stretch and changes the scale; saved and read back.
        for angle in [0.0, 40] {
            var base = sd
            base.groups[0].layers[0].rotation = angle == 0 ? nil : angle
            guard let it = FreeTransform.begin(base, layerIDs: [svg.id], groupIDs: []) else { check(false, "SVG \(angle)°: no transform"); continue }
            check(it.stretches && it.handles.count == 8, "SVG \(Int(angle))°: stretches from 8 handles")
            let l0 = it.box.point(-1, 0), r0 = it.box.point(1, 0)
            let u = CGPoint(x: (r0.x - l0.x) / (2 * it.box.half.width), y: (r0.y - l0.y) / (2 * it.box.half.width))
            let (ds, bs, _) = it.scaled(handle: (1, 0), to: CGPoint(x: r0.x + 80 * u.x, y: r0.y + 80 * u.y), proportional: false, fromCentre: false)
            let (ls, gs) = layer(ds, svg.id)
            let want = (2 * it.box.half.width + 80) / (2 * it.box.half.width)
            check(abs((ls.stretch?.width ?? 1) - want) < 1e-6 && abs((ls.stretch?.height ?? 1) - 1) < 1e-9 && ls.scale == svg.scale,
                  "SVG \(Int(angle))°: side drag stretches \(ls.stretch.map { "\($0)" } ?? "none") (want \(want) × 1), scale kept")
            check(near(bs.point(-1, 0), l0), "SVG \(Int(angle))°: stretched, the opposite side stays")
            for preview in [true, false] {
                LayerRotation.setPreviewing(preview ? [svg.id] : [])
                if let again = FreeTransform.begin(ds, layerIDs: [svg.id], groupIDs: []) {
                    check(near(again.box.center, bs.center, 1) && abs(again.box.half.width - bs.half.width) < 1 && abs(again.box.half.height - bs.half.height) < 1,
                          "SVG \(Int(angle))°" + (preview ? " in memory" : " from its file") + ": the box made again is the drag's (\(again.box.half) vs \(bs.half))")
                }
                let f = ds.drawnFrame(of: ls, in: gs)
                if angle == 0 {
                    check(abs(f.width - 2 * bs.half.width) < 1.5 && abs(f.height - 2 * bs.half.height) < 1.5 && abs(f.midX - bs.center.x) < 1,
                          "SVG stretched" + (preview ? " in memory" : " from its file") + ": draws \(f.integral) in the box")
                }
            }
            LayerRotation.setPreviewing([])
            if let again = FreeTransform.begin(ds, layerIDs: [svg.id], groupIDs: []) {
                let corner = again.box.point(1, 1), opp = again.box.point(-1, -1)
                let (dp, bp, _) = again.scaled(handle: (1, 1), to: CGPoint(x: opp.x + 2 * (corner.x - opp.x), y: opp.y + 2 * (corner.y - opp.y)),
                                               proportional: true, fromCentre: false)
                let lp = layer(dp, svg.id).0
                check(lp.stretch == ls.stretch && abs(lp.scale - 2 * svg.scale) < 1e-9 && near(bp.point(-1, -1), opp),
                      "SVG \(Int(angle))° stretched, Shift-corner 2×: scale \(lp.scale), stretch kept, opposite corner stays")
            }
            if angle == 40 {
                // Saved and read back: stretched and turned again from its source.
                let out = dir.appendingPathComponent("stretch.icon")
                var icon = IconFile.newDocument()
                icon.groups = [GroupModel(name: "S", layers: [ls])]
                try? FileManager.default.removeItem(at: out)
                do {
                    try IconFile.write(icon, to: out)
                    let back = try IconFile.read(out)
                    let r = back.groups.flatMap(\.layers).first
                    check(r?.stretch.map { abs($0.width - want) < 1e-9 && abs($0.height - 1) < 1e-9 } == true && abs((r?.rotation ?? 0) - 40) < 1e-9,
                          "saved and read back: stretch \(r?.stretch.map { "\($0)" } ?? "none"), \(r?.rotation ?? 0)°")
                    let assets = (try? FileManager.default.contentsOfDirectory(atPath: out.appendingPathComponent("Assets").path)) ?? []
                    print("     assets: " + assets.sorted().joined(separator: ", "))
                } catch { check(false, "stretch save: \(error)") }
            }
        }
        // Snapping: the side a handle moves lands on a line within reach, and shows it; a turn catches 45°.
        var flat = sd
        flat.groups[0].layers[0].rotation = nil
        if let ft = FreeTransform.begin(flat, layerIDs: [svg.id], groupIDs: []) {
            let r0 = ft.box.point(1, 0), line = CGFloat(r0.x + 50)
            let (_, b, guides) = ft.scaled(handle: (1, 0), to: CGPoint(x: r0.x + 46, y: r0.y), proportional: false, fromCentre: false,
                                           snap: .init(x: [line], y: [], threshold: 6))
            check(abs(b.point(1, 0).x - Double(line)) < 1e-6 && guides.x == [line], "snapping: the right side lands on the line 4 away and shows it")
            let (_, b2, g2) = ft.scaled(handle: (1, 0), to: CGPoint(x: r0.x + 40, y: r0.y), proportional: false, fromCentre: false,
                                        snap: .init(x: [line], y: [], threshold: 6))
            check(abs(b2.point(1, 0).x - (r0.x + 40)) < 1e-6 && g2.x.isEmpty, "snapping: 10 away, it does not")
            let grab = ft.box.point(1, 0), c = ft.box.center
            func at(_ deg: Double) -> CGPoint { let a = deg * .pi / 180; return CGPoint(x: c.x + (grab.x - c.x) * cos(a), y: c.y + (grab.x - c.x) * sin(a)) }
            check(layer(ft.turned(grab: grab, to: at(43), snap: false, catches: true).0, svg.id).0.rotation == 45, "a turn to 43° catches 45°")
            check(abs((layer(ft.turned(grab: grab, to: at(41), snap: false, catches: true).0, svg.id).0.rotation ?? 0) - 41) < 1e-6, "a turn to 41° stays")
        }

        // An angle edited 20 times in a row (the inspector's field scrubbed): no rotated file until the edits rest,
        // then one, and the layer drawn from it.
        func files() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: LayerRotation.folder.path).count) ?? 0 }
        let store = Store()
        var spun = LayerModel(name: "Spun", kind: .shape, x: 512, y: 512, width: 300, height: 90, radius: 20)
        spun.fill = Fill(kind: .automatic)
        var sdoc = SceneDocument()
        sdoc.groups = [GroupModel(name: "Spin", layers: [spun])]
        store.document = sdoc
        let before = files()
        for k in 1...20 { store.editLayers([spun.id]) { $0.rotation = Double(k) * 1.5 } }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let turned = store.document.groups[0].layers[0]
        check(LayerRotation.previewing(turned) && files() == before, "20 quick angle edits: drawn in memory, no file (\(files() - before) new)")
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        _ = Rasterizer.key(turned, pixelScale: 1)
        check(!LayerRotation.previewing(turned) && files() == before + 1, "once they rest: one file (\(files() - before) new)")
        print(fails == 0 ? "transformcheck: all passed" : "transformcheck: \(fails) failed")
        exit(fails == 0 ? 0 : 1)
    }
}

extension SelfTest {
    /// `--cursorsheet out.png`: the turning cursor in its 8 directions, 4× on a light and a dark row, to look at.
    @MainActor static func runCursorSheet(_ out: String) {
        let k = 4.0, cell = 24 * k
        guard let ctx = CGContext(data: nil, width: Int(cell * 8), height: Int(cell * 2), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: Rasterizer.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }
        ctx.setFillColor(CGColor(gray: 0.93, alpha: 1)); ctx.fill(CGRect(x: 0, y: cell, width: cell * 8, height: cell))
        ctx.setFillColor(CGColor(gray: 0.25, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: cell * 8, height: cell))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        for row in 0..<2 {
            for i in 0..<8 {
                CanvasNSView.turnArrow(turn: Double(i) * .pi / 4).draw(in: NSRect(x: Double(i) * cell, y: Double(row) * cell, width: cell, height: cell))
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let image = ctx.makeImage(), Rasterizer.writePNG(image, to: URL(fileURLWithPath: out)) else { exit(1) }
        print("wrote \(out)")
        exit(0)
    }
}
