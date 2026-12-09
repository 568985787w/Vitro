import AppKit

/// --highlightcheck dir: edge highlights (EdgeHighlight.swift) made on Apple icons with their own highlight layer taken
/// out, compared with that layer — Step-by-Step Help's paper outline, Xcode's hammer silhouette (over a bitmap),
/// Passwords' three key copies, Tips' bulb. Prints how much of the area differs and writes dir/<name>.icon with
/// Vitro's highlight in place of Apple's (the group's settings kept), for comparing with ictool. Then checks the link:
/// moving and scaling sources, dragging the highlight, deleting a source, saving and reopening.
/// Takes the icons from --highlightsrc dir (src/<name>.icon with Apple's layer, off/<name>.icon without).
extension SelfTest {
    static func runHighlightCheck() {
        guard let i = arguments.firstIndex(of: "--highlightcheck"), i + 1 < arguments.count,
              let src = value("--highlightsrc") else { print("--highlightcheck dir --highlightsrc dir"); exit(2) }
        let dir = URL(fileURLWithPath: arguments[i + 1])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { print(ok ? "PASS" : "FAIL", name, detail) }

        // The share of the union of two areas covered by only one of them, on a 2048 px raster of the canvas.
        func mismatch(_ a: CGPath, _ b: CGPath, canvas: CGSize) -> (Double, Int) {
            let n = 2048, k = Double(n) / canvas.width
            func mask(_ p: CGPath) -> [UInt8] {
                let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)!
                ctx.scaleBy(x: k, y: k)
                ctx.addPath(p); ctx.fillPath()
                let d = ctx.data!.assumingMemoryBound(to: UInt8.self)
                return (0..<(n * n)).map { d[($0 / n) * ctx.bytesPerRow + $0 % n] }
            }
            let ma = mask(a), mb = mask(b)
            var only = 0, either = 0
            for j in 0..<(n * n) {
                let x = ma[j] > 127, y = mb[j] > 127
                if x || y { either += 1 }
                if x != y { only += 1 }
            }
            return (either > 0 ? Double(only) / Double(either) : 1, only)
        }

        struct Case { let name: String; let sources: [String]; let each: Bool; let apple: [String] }
        let cases = [
            Case(name: "StepByStep", sources: ["2_paper-sections-1", "step1layer", "step2layer"], each: false, apple: ["1_paper-full"]),
            Case(name: "Xcode", sources: ["Xcode Hammer - Default"], each: false, apple: ["Xcode Hammer Silhouette"]),
            Case(name: "Passwords", sources: ["4.keyblue", "3.keygreen", "2.keyyellow"], each: true, apple: ["4.keyblue", "3.keygreen", "2.keyyellow"]),
            Case(name: "Tips", sources: ["6.bulb"], each: false, apple: ["6.bulb"]),
        ]
        for c in cases {
            do {
                let original = try IconFile.read(URL(fileURLWithPath: "\(src)/src/\(c.name).icon"))
                var doc = try IconFile.read(URL(fileURLWithPath: "\(src)/off/\(c.name).icon"))
                // Sources by name: the first layer of each name that is not invisible glass (Apple's own copies).
                var ids: [UUID] = []
                for n in c.sources {
                    if let l = doc.groups.flatMap(\.layers).first(where: { $0.name == n && !($0.glass && ($0.opacity == 0 || $0.fill.color.a == 0 && $0.fill.kind == .solid)) }) { ids.append(l.id) }
                }
                guard ids.count == c.sources.count else { print("FAIL \(c.name): sources not found"); continue }
                // Apple's highlight group: the topmost group of the original (the .icon's first).
                let appleGroup = original.groups.last!
                let made = c.each ? ids.map { EdgeHighlights.layer(name: "h", sources: [$0]) } : [EdgeHighlights.layer(name: "h", sources: ids)]
                var group = appleGroup
                group.id = UUID()
                group.icon = nil
                group.layers = []
                let built = made.compactMap { doc.highlightLayer($0, in: group) }
                guard built.count == made.count else { print("FAIL \(c.name): no outline"); continue }
                for (k, appleName) in c.apple.enumerated() {
                    guard let apple = appleGroup.layers.first(where: { $0.name == appleName }),
                          let a = EdgeHighlights.outline(apple, in: appleGroup, document: original),
                          let b = EdgeHighlights.outline(built[k], in: group, document: doc) else { print("FAIL \(c.name) \(appleName): no path"); continue }
                    let (share, px) = mismatch(a, b, canvas: doc.canvas)
                    // Xcode's is traced from a bitmap; Apple drew its silhouette by hand.
                    check("\(c.name) \(appleName) outline", share < (c.name == "Xcode" ? 0.02 : 0.01), String(format: "%.3f%% of the area differs (%d px at 2048)", share * 100, px))
                }
                // Apple's group with Vitro's layers in it, for ictool.
                group.layers = built.enumerated().map { k, l in
                    var l = l
                    let apple = appleGroup.layers.first { $0.name == c.apple[min(k, c.apple.count - 1)] }
                    l.name = (apple?.name ?? "Highlight") + " (Vitro)"
                    return l
                }
                doc.groups.append(group)
                try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(c.name).icon"))
                try IconFile.write(doc, to: dir.appendingPathComponent("\(c.name).icon"))
                // And with Vitro's own settings (the menu command's group).
                doc.groups.removeLast()
                doc.groups.append(EdgeHighlights.group(name: "Edge Highlight", layers: built))
                try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(c.name)-own.icon"))
                try IconFile.write(doc, to: dir.appendingPathComponent("\(c.name)-own.icon"))
            } catch { print("FAIL \(c.name): \(error)") }
        }
        runHighlightLinkCheck(dir: dir, src: src)
        runHighlightRTLCheck(src: src)
    }

    /// Right to left: the highlight lies on its sources as they are drawn, mirrored or not, on the canvas (the Store's
    /// document) and in a render (`forPreview`, which exports also go through); the document keeps the left-to-right
    /// outline (what is saved). Cases: every asset mirrored (the highlight inherits it), only the sources' groups.
    private static func runHighlightRTLCheck(src: String) {
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { print(ok ? "PASS" : "FAIL", name, detail) }
        guard let doc = try? IconFile.read(URL(fileURLWithPath: "\(src)/off/StepByStep.icon")) else { print("FAIL rtl: no icon"); return }
        // The share of the union covered by only one, on a 1024 raster.
        func mismatch(_ a: CGPath, _ b: CGPath, canvas: CGSize) -> Double {
            let n = 1024, k = Double(n) / canvas.width
            func mask(_ p: CGPath) -> [Bool] {
                let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)!
                ctx.scaleBy(x: k, y: k); ctx.addPath(p); ctx.fillPath()
                let d = ctx.data!.assumingMemoryBound(to: UInt8.self)
                return (0..<(n * n)).map { d[($0 / n) * ctx.bytesPerRow + $0 % n] > 127 }
            }
            let ma = mask(a), mb = mask(b)
            var only = 0, either = 0
            for j in 0..<(n * n) { if ma[j] || mb[j] { either += 1 }; if ma[j] != mb[j] { only += 1 } }
            return either > 0 ? Double(only) / Double(either) : 1
        }
        for (name, everything) in [("every asset mirrored", true), ("the sources' groups mirrored", false)] {
            let store = Store()
            store.document = doc
            store.selection = .canvas
            store.addEdgeHighlight(each: false)
            guard let h = store.document.groups.last?.layers.first, let sources = h.highlight?.sources else { print("FAIL rtl: not made"); continue }
            let leftToRight = h.vector
            if everything { store.document.mirrorAssets = true }
            else { for gi in store.document.groups.indices.dropLast() { store.document.groups[gi].mirror = true } }
            store.document.rightToLeft = true
            // An edit while it previews right to left (a source moved and back): the highlight rebuilds, left to right.
            store.document.groups[0].x += 40
            store.document.groups[0].x -= 40
            check("\(name): the document keeps the left-to-right outline, after an edit too", store.document.groups.last?.layers.first?.vector == leftToRight)
            let p = store.document.forPreview()
            guard let (hg, hl) = p.indices(ofLayer: h.id) else { continue }
            let drawn = EdgeHighlights.outline(p.groups[hg].layers[hl], in: p.groups[hg], document: p)
            let union = CGMutablePath()
            for id in sources {
                if let (sg, sl) = p.indices(ofLayer: id), let o = EdgeHighlights.outline(p.groups[sg].layers[sl], in: p.groups[sg], document: p) { union.addPath(o) }
            }
            guard let drawn else { check("\(name): drawn", false); continue }
            let share = mismatch(drawn, union, canvas: p.canvas)
            check("\(name): the highlight lies on its mirrored sources", share < 0.01, String(format: "%.3f%% of the area differs", share * 100))
        }
    }

    /// The link: the highlight moves with its sources, snaps back when dragged, drops deleted sources, survives a save.
    private static func runHighlightLinkCheck(dir: URL, src: String) {
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { print(ok ? "PASS" : "FAIL", name, detail) }
        guard let doc = try? IconFile.read(URL(fileURLWithPath: "\(src)/off/StepByStep.icon")) else { print("FAIL link: no icon"); return }
        let store = Store()
        store.document = doc
        store.selection = .canvas
        check("canvas offers every layer", store.edgeHighlightSources.count == 3, "\(store.edgeHighlightSources.count)")
        store.addEdgeHighlight(each: false)
        guard let hg = store.document.groups.last, let h = hg.layers.first, h.highlight?.sources.count == 3 else { print("FAIL link: not made"); return }
        func frame() -> CGRect {
            let (gi, li) = store.document.indices(ofLayer: h.id)!
            return store.document.drawnFrame(of: store.document.groups[gi].layers[li], in: store.document.groups[gi])
        }
        let f0 = frame()
        check("new group's settings", hg.specular == .inside && hg.shadow == .off && !hg.translucencyOn && h.glass && h.fill.color.a == 0)
        // Move one source's group: the outline grows that way.
        // (Groups run bottom to top: 0…2 are the paper's, 3 the highlight's.)
        store.document.groups[0].x += 300
        let f1 = frame()
        let artwork = store.document.groups.dropLast().reduce(CGRect.null) { box, g in
            g.layers.reduce(box) { $0.union(store.document.drawnFrame(of: $1, in: g)) }
        }
        check("moving a source's group moves its part of the outline", f1 != f0 && abs(f1.minX - artwork.minX) < 1 && abs(f1.maxX - artwork.maxX) < 1
              && abs(f1.minY - artwork.minY) < 1 && abs(f1.maxY - artwork.maxY) < 1, "\(f1) vs artwork \(artwork)")
        store.document.groups[0].x -= 300
        // Dragging a source: the highlight rebuilds with every move.
        var t = CFAbsoluteTimeGetCurrent()
        for k in 0..<60 { store.document.groups[0].x += k % 2 == 0 ? 1 : -1 }
        let dragMs = (CFAbsoluteTimeGetCurrent() - t) * 1000 / 60
        t = CFAbsoluteTimeGetCurrent()
        for k in 0..<60 { store.document.groups[0].opacity = k % 2 == 0 ? 0.9 : 1 }
        let otherMs = (CFAbsoluteTimeGetCurrent() - t) * 1000 / 60
        print(String(format: "an edit moving a source: %.2f ms; an edit not touching the outline: %.2f ms", dragMs, otherMs))
        check("moving it back restores it", frame().equalTo(f0) || (abs(frame().minX - f0.minX) < 0.01 && abs(frame().width - f0.width) < 0.01))
        // Scale the highlight's own group and drag the highlight: it stays on the sources.
        let gi = store.document.groups.count - 1
        store.document.groups[gi].scale = 1.4
        store.document.groups[gi].x += 100
        store.document.groups[gi].layers[0].x += 77
        let f2 = frame()
        check("dragging or scaling the highlight leaves it on its sources", abs(f2.minX - f0.minX) < 0.01 && abs(f2.width - f0.width) < 0.01 && abs(f2.minY - f0.minY) < 0.01, "\(f0) → \(f2)")
        // Save and reopen: still linked, same shape.
        let url = dir.appendingPathComponent("link.icon")
        try? FileManager.default.removeItem(at: url)
        do {
            try IconFile.write(store.document, to: url)
            let again = try IconFile.read(url)
            let r = again.groups.last!.layers.first!
            check("saved and reopened, still linked", r.highlight?.sources.count == 3 && r.vector?.d == store.document.groups[gi].layers[0].vector?.d)
        } catch { check("saved and reopened", false, "\(error)") }
        // Delete a source: it drops out of the link and the outline shrinks.
        let removed = store.document.groups[0].layers[0].id
        store.document.groups.remove(at: 0)
        let after = store.document.groups.last!.layers.first!
        check("a deleted source drops out", after.highlight?.sources.count == 2 && after.highlight?.sources.contains(removed) == false)
        // A group fit leaves the highlight out of what it measures, and it follows.
        store.selection = .canvas
        let before = store.document.fitExtent(.canvas)?.box ?? .null
        let withoutHighlight = store.document.groups.dropLast().reduce(CGRect.null) { box, g in
            g.layers.reduce(box) { $0.union(ArtworkExtent.bounds($1, in: g, document: store.document)) }
        }
        check("canvas fit measures the artwork, not the highlight", before.equalTo(withoutHighlight), "\(before) vs \(withoutHighlight)")
        // A bitmap traced: a filled circle's outline is a circle.
        let n = 512
        let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 56, y: 56, width: 400, height: 400))
        ctx.clear(CGRect(x: 206, y: 206, width: 100, height: 100))
        if let traced = BitmapOutline.trace(ctx.makeImage()!) {
            let box = traced.area.boundingBoxOfPath
            let hole = traced.area.contains(CGPoint(x: 256, y: 256)), body = traced.area.contains(CGPoint(x: 100, y: 256))
            check("a bitmap circle traces to its circle, its hole kept", abs(box.minX - 56) < 0.6 && abs(box.width - 400) < 1.2 && !hole && body,
                  String(format: "box %.2f,%.2f %.2f×%.2f", box.minX, box.minY, box.width, box.height))
        } else { check("bitmap trace", false) }
    }
}
