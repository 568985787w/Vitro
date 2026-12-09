import AppKit
import SwiftUI

extension SelfTest {
    /// `--shapecheck T.icon --shapeout folder [--noglass]`: T's first group holding one shape of each kind (a continuous
    /// rectangle, an ellipse, a rounded hexagon and triangle, a star, a superellipse), saved as Shapes.icon and read
    /// back; Insert's proportions; outlines filling the frames. Headless; render Shapes.icon with `vitro verify`.
    @MainActor static func runShapeCheck(_ input: String, folder: String) {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { fails += 1 } }
        let out = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        guard var doc = try? IconFile.read(URL(fileURLWithPath: input)), !doc.groups.isEmpty else { print("shapecheck: cannot read \(input)"); exit(3) }
        let specs: [(String, ShapeSpec, Double)] = [
            ("Continuous", ShapeSpec(kind: .rectangle, continuous: true), 70),
            ("Ellipse", ShapeSpec(kind: .ellipse), 0),
            ("Hexagon", ShapeSpec(kind: .polygon, sides: 6), 30),
            ("Star", ShapeSpec(kind: .star, sides: 5, inner: 0.45), 10),
            ("Superellipse", ShapeSpec(kind: .superellipse, exponent: 5), 0),
            ("Triangle", ShapeSpec(kind: .polygon, sides: 3), 400),   // far more than fits: as round as its edges allow
        ]
        var layers: [LayerModel] = []
        for (k, (name, spec, radius)) in specs.enumerated() {
            var l = LayerModel(name: name, kind: .shape, x: 512 + Double(k % 3 - 1) * 300, y: 512 + (k < 3 ? -160 : 160), width: 240, height: 240, radius: radius)
            l.shape = spec
            l.glass = !arguments.contains("--noglass")
            l.fill = Fill(kind: .solid, color: RGBA(r: 0.2 + 0.12 * Double(k), g: 0.45, b: 0.9 - 0.1 * Double(k)))
            layers.append(l)
        }
        doc.groups = [doc.groups[0]]
        doc.groups[0].layers = layers
        let url = out.appendingPathComponent("Shapes.icon")
        try? FileManager.default.removeItem(at: url)
        do { try IconFile.write(doc, to: url) } catch { check(false, "write: \(error)"); exit(1) }
        guard let back = try? IconFile.read(url) else { check(false, "read back"); exit(1) }
        let read = back.groups.flatMap(\.layers)
        for l in layers {
            let r = read.first { $0.name == l.name }
            check(r?.kind == .shape && r?.shape == l.shape && r?.radius == l.radius, "\(l.name) reads back as the same shape")
        }
        // Outlines fill the frame (corners rounded off a polygon's tips aside).
        for (gi, g) in doc.groups.enumerated() {
            for l in g.layers where l.radius == 0 || l.shapeKind == .rectangle {
                let f = doc.frame(of: l, in: g), box = Outlines.outline(l, in: g, document: doc)?.path.boundingBoxOfPath ?? .null
                check(!box.isNull && abs(box.minX - f.minX) < 0.5 && abs(box.maxX - f.maxX) < 0.5 && abs(box.minY - f.minY) < 0.5 && abs(box.maxY - f.maxY) < 0.5,
                      "\(l.name)'s outline fills its frame (group \(gi))")
            }
        }
        // The rounded triangle: no corner sharper than its edges allow, and still a closed area.
        let tri = Shapes.path(ShapeSpec(kind: .polygon, sides: 3), in: CGRect(x: 0, y: 0, width: 240, height: 208), radius: 400)
        check(!tri.isEmpty && tri.boundingBoxOfPath.width > 100 && tri.contains(CGPoint(x: 120, y: 130)), "a triangle rounded past its edges stays a shape")
        // Insert's proportions: a regular hexagon, pointy side up, is √3/2 as wide as tall.
        check(abs(Shapes.regularAspect(ShapeSpec(kind: .polygon, sides: 6)) - 3.0.squareRoot() / 2) < 1e-6, "Insert makes a hexagon regular")
        // The continuous rectangle differs from the circular one at its corners only.
        let rect = CGRect(x: 0, y: 0, width: 240, height: 240)
        let circular = Shapes.path(ShapeSpec(), in: rect, radius: 70), continuous = Shapes.path(ShapeSpec(kind: .rectangle, continuous: true), in: rect, radius: 70)
        // Continuous corners start bending further along the edge: 75 pt in (past the circular arc's 70), the
        // circular edge is straight and the continuous one still a little in.
        func edge(_ p: CGPath, at x: Double) -> Double { stride(from: 0.0, to: 20, by: 0.01).first { p.contains(CGPoint(x: x, y: $0)) } ?? 20 }
        let (e0, e1) = (edge(circular, at: 75), edge(continuous, at: 75))
        check(continuous.contains(CGPoint(x: 120, y: 1)) && e0 < 0.02 && e1 > 0.05,
              "continuous corners begin further along the edge (75 pt in: \(String(format: "%.2f", e0)) → \(String(format: "%.2f", e1)) pt)")
        print(fails == 0 ? "all passed" : "\(fails) failed")
        exit(fails == 0 ? 0 : 1)
    }
}
