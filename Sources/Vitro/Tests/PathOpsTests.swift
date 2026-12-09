import AppKit
import SwiftUI

extension SelfTest {
    /// `--pathopscheck T.icon --pathopsout folder [--noglass]`: in T's first group (moved and scaled), a rectangle, an
    /// ellipse and a star overlapping; each operation on them through the Store (and undone), its outline compared with
    /// the operation on their outlines on a 2 pt grid; Divide's pieces disjoint, covering the union, styled as the layer
    /// on top; T's SVG united with a shape. Writes each result as an icon for `vitro verify`. Headless.
    @MainActor static func runPathOpsCheck(_ input: String, folder: String) {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { fails += 1 } }
        func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let out = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        guard let original = try? IconFile.read(URL(fileURLWithPath: input)), !original.groups.isEmpty else { print("pathopscheck: cannot read \(input)"); exit(3) }
        func save(_ d: SceneDocument, _ name: String) {
            let url = out.appendingPathComponent(name + ".icon")
            try? FileManager.default.removeItem(at: url)
            do { try IconFile.write(d, to: url) } catch { check(false, "write \(name): \(error)") }
        }
        var doc = original
        doc.groups = [doc.groups[0]]
        doc.groups[0].x = 30; doc.groups[0].y = -20; doc.groups[0].scale = 0.9
        let glass = !arguments.contains("--noglass")
        func shape(_ name: String, _ kind: ShapeSpec.Kind, x: Double, y: Double, w: Double, h: Double, color: RGBA) -> LayerModel {
            var l = LayerModel(name: name, kind: .shape, x: x, y: y, width: w, height: h, radius: kind == .rectangle ? 60 : 0)
            if kind != .rectangle { l.shape = ShapeSpec(kind: kind) }
            l.fill = Fill(kind: .solid, color: color)
            l.glass = glass
            return l
        }
        let art = doc.groups[0].layers.first { SVGSplit.splittable($0) }
        doc.groups[0].layers = [
            shape("Square", .rectangle, x: 440, y: 470, w: 380, h: 380, color: RGBA(r: 0.2, g: 0.45, b: 0.95)),
            shape("Circle", .ellipse, x: 620, y: 560, w: 360, h: 360, color: RGBA(r: 0.95, g: 0.35, b: 0.3)),
            shape("Star", .star, x: 520, y: 380, w: 300, h: 286, color: RGBA(r: 0.25, g: 0.75, b: 0.4)),
        ]
        save(doc, "Sources")
        let g = doc.groups[0]
        let outlines = g.layers.map { EdgeHighlights.outline($0, in: g, document: doc)!.normalized() }
        let ids = g.layers.map(\.id)

        // Membership on a 2 pt grid over the canvas: the share of points where two areas disagree.
        func differ(_ a: CGPath, _ b: CGPath) -> Double {
            var n = 0, bad = 0
            for y in stride(from: 1.0, to: 1024, by: 2) {
                for x in stride(from: 1.0, to: 1024, by: 2) {
                    let p = CGPoint(x: x, y: y)
                    let ia = a.contains(p), ib = b.contains(p)
                    if ia || ib { n += 1; if ia != ib { bad += 1 } }
                }
            }
            return n > 0 ? Double(bad) / Double(n) : 1
        }
        func outline(_ d: SceneDocument, _ id: UUID) -> CGPath? {
            guard let (gi, li) = d.indices(ofLayer: id) else { return nil }
            return EdgeHighlights.outline(d.groups[gi].layers[li], in: d.groups[gi], document: d)
        }

        for op in PathOperation.allCases {
            let store = Store()
            store.document = doc
            store.commitUndo(); spin()
            store.select(ids.map { .layer($0) }, primary: .layer(ids.last!))
            check(store.canCombine, "\(op.title): offered for the three")
            store.combineSelectedLayers(op)
            store.commitUndo(); spin()
            let made = store.document.groups[0].layers
            if op == .divide {
                let pieces = made.compactMap { outline(store.document, $0.id) }
                let all = pieces.reduce(CGMutablePath() as CGPath) { $0.isEmpty ? $1 : $0.union($1) }
                let union = PathOps.combined(outlines, .union)!
                var overlap = 0.0
                for i in pieces.indices {
                    for j in pieces.indices where j > i {
                        let x = pieces[i].intersection(pieces[j])
                        overlap += PathOps.measure(x).area
                    }
                }
                let d = differ(all, union)
                check(made.count >= 6 && d < 0.01 && overlap < 4, "Divide: \(made.count) pieces covering the union (\(String(format: "%.2f", d * 100))% apart), not overlapping")
                // Each piece looks as the layer on top there did.
                var styled = true
                for l in made {
                    guard let p = outline(store.document, l.id) else { styled = false; continue }
                    let box = p.boundingBoxOfPath
                    var probe: CGPoint?
                    search: for y in stride(from: box.minY + 1, to: box.maxY, by: 3) { for x in stride(from: box.minX + 1, to: box.maxX, by: 3) where p.contains(CGPoint(x: x, y: y)) { probe = CGPoint(x: x, y: y); break search } }
                    guard let q = probe, let top = outlines.indices.last(where: { outlines[$0].contains(q) }) else { styled = false; continue }
                    if l.fill != g.layers[top].fill { styled = false }
                }
                check(styled, "Divide: each piece has the fill of the layer on top there")
            } else {
                let expected = PathOps.combined(outlines, op)!
                let got = made.count == 1 ? outline(store.document, made[0].id) : nil
                let d = got.map { differ($0, expected) } ?? 1
                check(made.count == 1 && made[0].kind == .vector && d < 0.005, "\(op.title): one vector layer, its outline as the operation's (\(String(format: "%.2f", d * 100))% of points apart)")
                check(made.first?.fill == g.layers[0].fill && made.first?.glass == g.layers[0].glass, "\(op.title): styled as the bottom layer")
            }
            save(store.document, op.title)
            if let back = try? IconFile.read(out.appendingPathComponent(op.title + ".icon")) {
                let a = made.compactMap { outline(store.document, $0.id) }, b = back.groups[0].layers.compactMap { EdgeHighlights.outline($0, in: back.groups[0], document: back) }
                check(a.count == b.count && zip(a, b).allSatisfy { differ($0, $1) < 0.005 }, "\(op.title): saved and read back in place")
            } else { check(false, "\(op.title): read back") }
            store.undo(); spin()
            check(store.document.groups[0].layers.map(\.id) == ids, "\(op.title): Undo brings the three back")
        }

        // An SVG with several colors united with a shape: one color, noted.
        if var a = art {
            var mixed = doc
            a.x = 512; a.y = 512
            mixed.groups[0].layers = [a, shape("Bar", .rectangle, x: 512, y: 760, w: 600, h: 90, color: RGBA(r: 0.3, g: 0.3, b: 0.3))]
            do {
                let (made, notes) = try mixed.combineLayers(mixed.groups[0].layers.map(\.id), .union)
                for n in notes { print("note: " + n) }
                check(made.count == 1 && notes.contains { $0.contains("several colors") }, "an SVG with several colors united with a shape, noted")
                save(mixed, "SVG Union")
            } catch { check(false, "SVG union: \(error.localizedDescription)") }
        }
        print(fails == 0 ? "all passed" : "\(fails) failed")
        exit(fails == 0 ? 0 : 1)
    }
}
