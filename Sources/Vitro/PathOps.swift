import AppKit
import SwiftUI

// Path operations (2026-12-07, round three): Arrange ▸ Combine Shapes ▸ Union, Subtract, Intersect, Exclude, Divide,
// on two or more layers of one group (shapes, text, vector art, SVG and bitmap images: whatever has an outline, as
// edge highlights and intersection layers use it). As in Figma and Sketch, the bottom layer is the one operated on and
// gives the result its style (fill, glass, opacity, blend mode and their per-appearance values); Subtract takes every
// layer above it out of it. The result is one vector layer where the topmost of them was. Divide (Illustrator's
// Divide, Inkscape's Fracture) cuts them into the pieces their outlines make, each a layer styled as the topmost layer
// covering it, so the pieces look as the layers did; deleting or recoloring pieces and uniting others is how Inkscape's
// and Illustrator's Shape Builders work, here with the ordinary tools. The outlines come from the system's path
// operations (CGPath union, subtracting, intersection, symmetricDifference), the same as intersection layers.

enum PathOperation: String, CaseIterable, Identifiable {
    case union, subtract, intersect, exclude, divide
    var id: Self { self }
    var title: String {
        L { switch self {
        case .union: "Union"
        case .subtract: "Subtract"
        case .intersect: "Intersect"
        case .exclude: "Exclude"
        case .divide: "Divide"
        } }
    }
}

enum PathOps {
    /// Something to draw: at least a square point, and on average at least half a point wide (the operations leave
    /// hairline slivers along edges two outlines share).
    static func visible(_ p: CGPath) -> Bool {
        guard !p.isEmpty, !p.boundingBoxOfPath.isNull else { return false }
        let m = measure(p)
        return m.area >= 1 && 2 * m.area / max(m.perimeter, 1e-9) >= 0.5
    }

    /// A path's area (subpaths signed by their direction, so holes count against it) and length, curves flattened.
    static func measure(_ p: CGPath) -> (area: Double, perimeter: Double) {
        var total = 0.0, perimeter = 0.0
        var start = CGPoint.zero, current = CGPoint.zero
        func line(_ q: CGPoint) {
            total += Double(current.x * q.y - q.x * current.y)
            perimeter += Double(hypot(q.x - current.x, q.y - current.y))
            current = q
        }
        p.applyWithBlock { e in
            let pts = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: start = pts[0]; current = start
            case .addLineToPoint: line(pts[0])
            case .addQuadCurveToPoint:
                let p0 = current
                for k in 1...8 {
                    let t = CGFloat(k) / 8, u = 1 - t
                    line(CGPoint(x: u * u * p0.x + 2 * u * t * pts[0].x + t * t * pts[1].x, y: u * u * p0.y + 2 * u * t * pts[0].y + t * t * pts[1].y))
                }
            case .addCurveToPoint:
                let p0 = current
                for k in 1...12 {
                    let t = CGFloat(k) / 12, u = 1 - t
                    let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
                    line(CGPoint(x: a * p0.x + b * pts[0].x + c * pts[1].x + d * pts[2].x, y: a * p0.y + b * pts[0].y + c * pts[1].y + d * pts[2].y))
                }
            case .closeSubpath: line(start)
            @unknown default: break
            }
        }
        return (abs(total) / 2, perimeter)
    }

    /// The outlines (bottom first) combined.
    static func combined(_ outlines: [CGPath], _ op: PathOperation) -> CGPath? {
        guard var area = outlines.first else { return nil }
        switch op {
        case .union: for o in outlines.dropFirst() { area = area.union(o) }
        case .subtract:
            let cutter = outlines.dropFirst().reduce(CGMutablePath() as CGPath) { $0.isEmpty ? $1 : $0.union($1) }
            area = area.subtracting(cutter)
        case .intersect: for o in outlines.dropFirst() { area = area.intersection(o) }
        case .exclude: for o in outlines.dropFirst() { area = area.symmetricDifference(o) }
        case .divide: return nil
        }
        return visible(area) ? area : nil
    }

    /// The pieces the outlines cut each other into, each with the index of the topmost outline covering it, bottom
    /// first; disjoint parts of a piece are pieces of their own.
    static func pieces(_ outlines: [CGPath]) -> [(path: CGPath, top: Int)] {
        var regions: [(path: CGPath, top: Int)] = []
        var below: CGPath?   // the outlines so far, as drawn (not the pieces: their edges carry the operations' error)
        for (i, o) in outlines.enumerated() {
            var next: [(path: CGPath, top: Int)] = []
            for r in regions {
                let outside = r.path.subtracting(o), inside = r.path.intersection(o)
                if visible(outside) { next.append((outside, r.top)) }
                if visible(inside) { next.append((inside, i)) }
            }
            let rest = below.map { o.subtracting($0) } ?? o
            if visible(rest) { next.append((rest, i)) }
            regions = next
            below = below.map { $0.union(o) } ?? o
        }
        return regions.flatMap { r in r.path.componentsSeparated().filter(visible).map { ($0, r.top) } }
            .sorted { $0.top < $1.top }
    }

    /// The color a layer's artwork is drawn in before its fill, for a vector layer taking its outline: shapes and
    /// text are white; vector art its own fill; an SVG its first color (noted when it has more).
    static func paint(of l: LayerModel, notes: inout [String]) -> RGBA {
        switch l.kind {
        case .vector: return l.vector?.fill ?? l.vector?.stroke ?? .white
        case .image:
            guard Rasterizer.isSVG(l.path) else {
                if SVGEdit.showsOwnColors(l) { notes.append("“\(l.name)” is a bitmap: the result is drawn white.") }
                return .white
            }
            let colors = SVGEdit.colors(of: l.path)
            if colors.count > 1, SVGEdit.showsOwnColors(l) { notes.append("“\(l.name)” has several colors: the result takes its first, \(ICExport.hex(colors[0].color)).") }
            return colors.first?.color ?? .black
        default: return .white
        }
    }
}

extension SceneDocument {
    /// A vector layer drawing `area` (canvas units) in `paint`, styled as `base` and placed in group `gi` so it lies
    /// where the area is whatever the group's offset and scale.
    func vectorLayer(_ area: CGPath, paint: RGBA, like base: LayerModel, in gi: Int, name: String, notes: inout [String]) -> LayerModel? {
        let g = groups[gi]
        let box = area.boundingBoxOfPath
        guard !box.isNull, box.width > 0, box.height > 0 else { return nil }
        var shift = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        guard let local = area.copy(using: &shift) else { return nil }
        var out = base
        out.id = UUID()
        out.name = name
        out.kind = .vector
        out.vector = VectorArt(d: PathData.string(local), boxWidth: box.width, boxHeight: box.height, fill: paint)
        out.path = ""
        out.shape = nil
        out.rotation = nil
        out.flipped = nil
        out.stretch = nil
        out.highlight = nil
        out.intersection = nil
        out.width = box.width
        out.height = box.height
        let s = g.scale != 0 ? g.scale : 1
        out.scale = 1 / s
        out.x = canvasWidth / 2 + (box.midX - canvasWidth / 2) / s - g.x
        out.y = canvasHeight / 2 + (box.midY - canvasHeight / 2) / s - g.y
        if out.variants != nil {
            out.variants!.base["position"] = .position(out.x, out.y, out.scale)
            if out.variants!.specialized.values.contains(where: { $0["position"] != nil }) { notes.append("Positions per appearance can’t be kept.") }
            for v in out.variants!.specialized.keys { out.variants!.specialized[v]?["position"] = nil }
            out.variants!.specialized = out.variants!.specialized.filter { !$0.value.isEmpty }
            out = out.showing(chain)
        }
        return out
    }

    /// Replaces layers `ids` (two or more of one group) by their outlines combined: one vector layer, or Divide's
    /// pieces. Returns the new layers' ids and notes on what changed.
    mutating func combineLayers(_ ids: [UUID], _ op: PathOperation) throws -> (ids: [UUID], notes: [String]) {
        let found = ids.compactMap { indices(ofLayer: $0) }
        guard found.count >= 2, found.count == ids.count else { throw SVGSplit.Failure(message: "Select two or more layers.") }
        guard Set(found.map(\.group)).count == 1 else { throw SVGSplit.Failure(message: "The layers must be in the same group.") }
        let gi = found[0].group
        let order = found.map(\.layer).sorted()
        let layers = order.map { groups[gi].layers[$0] }
        if let bad = layers.first(where: \.followsOthers) {
            throw SVGSplit.Failure(message: "“\(bad.name)” follows other layers (an edge highlight, intersection, ring or grid) and can’t be combined.")
        }
        var outlines: [CGPath] = []
        for l in layers {
            guard let o = EdgeHighlights.outline(l, in: groups[gi], document: self), PathOps.visible(o) else {
                throw SVGSplit.Failure(message: "“\(l.name)” has no outline to combine.")
            }
            outlines.append(o.normalized())
        }

        var notes: [String] = []
        var made: [LayerModel] = []
        if op == .divide {
            let pieces = PathOps.pieces(outlines)
            guard pieces.count >= 2 else { throw SVGSplit.Failure(message: "The layers don’t cut each other into pieces.") }
            var counts: [Int: Int] = [:]
            var paints: [Int: RGBA] = [:]
            for p in pieces {
                counts[p.top, default: 0] += 1
                let n = counts[p.top]!
                let source = layers[p.top]
                if paints[p.top] == nil { paints[p.top] = PathOps.paint(of: source, notes: &notes) }
                if let l = vectorLayer(p.path, paint: paints[p.top]!, like: source, in: gi, name: "\(source.name) \(n)", notes: &notes) { made.append(l) }
            }
        } else {
            guard let area = PathOps.combined(outlines, op) else { throw SVGSplit.Failure(message: "\(op.title) leaves nothing of these layers.") }
            let base = layers[0]
            let name = layers.count <= 3 ? layers.map(\.name).joined(separator: " + ") : "\(base.name) + \(layers.count - 1) more"
            guard let l = vectorLayer(area, paint: PathOps.paint(of: base, notes: &notes), like: base, in: gi, name: name, notes: &notes) else {
                throw SVGSplit.Failure(message: "\(op.title) leaves nothing of these layers.")
            }
            made = [l]
        }
        let top = order.last!
        for li in order.reversed() { groups[gi].layers.remove(at: li) }
        groups[gi].layers.insert(contentsOf: made, at: top - (order.count - 1))
        // Layers following the combined ones follow the result; an intersection keeps its shape.
        let gone = Set(ids)
        for g in groups.indices {
            for n in groups[g].layers.indices {
                if var h = groups[g].layers[n].highlight, h.sources.contains(where: gone.contains) {
                    h.sources = h.sources.filter { !gone.contains($0) } + made.map(\.id)
                    groups[g].layers[n].highlight = h
                }
                if let x = groups[g].layers[n].intersection, x.sources.contains(where: gone.contains) {
                    groups[g].layers[n].intersection = nil
                    notes.append("“\(groups[g].layers[n].name)” no longer follows the combined layers and keeps its shape.")
                }
            }
        }
        return (made.map(\.id), Array(NSOrderedSet(array: notes)) as? [String] ?? notes)
    }
}

extension Store {
    /// Arrange ▸ Combine Shapes: two or more layers of one group, none following others.
    var canCombine: Bool {
        let ids = selectedLayerIDs
        guard ids.count >= 2 else { return false }
        let found = ids.compactMap { document.indices(ofLayer: $0) }
        return found.count == ids.count && Set(found.map(\.group)).count == 1
            && found.allSatisfy { !document.groups[$0.group].layers[$0.layer].followsOthers }
    }

    func combineSelectedLayers(_ op: PathOperation) {
        var doc = document
        do {
            let (ids, notes) = try doc.combineLayers(selectedLayerIDs, op)
            commitUndo()
            document = doc
            commitUndo()
            select(ids.map { .layer($0) }, primary: ids.last.map { .layer($0) })
            if !notes.isEmpty {
                let a = NSAlert()
                a.messageText = op == .divide ? "The layers are divided into \(ids.count) pieces." : "The layers are combined."
                a.informativeText = notes.joined(separator: "\n\n")
                a.runModal()
            }
        } catch { alert("These layers can’t be combined.", error) }
    }
}
