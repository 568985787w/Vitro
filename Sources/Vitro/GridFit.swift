import AppKit
import SwiftUI

// Fit to Grid (Vitro's own; Icon Composer has only align and distribute): scales the selection so its artwork is as big
// as one of the icon grid's squares or circles, and centres it there. All of them share the grid's centre.

/// A square or circle of the icon grid, sized on the 1024 pt artwork.
enum GridTarget: Int, CaseIterable, Identifiable {
    case canvas, square768, square512, square256, circle820, circle512, circle204
    var id: Int { rawValue }

    /// Side or diameter on the 1024 pt artwork.
    var size: Double {
        switch self {
        case .canvas: 1024
        case .square768: 768
        case .square512, .circle512: 512
        case .square256: 256
        case .circle820: 820
        case .circle204: 204
        }
    }
    var isCircle: Bool { self == .circle820 || self == .circle512 || self == .circle204 }
    var title: String {
        switch self {
        case .canvas: "Canvas (1024 pt)"
        default: (isCircle ? "Circle" : "Square") + " \(Int(size)) pt"
        }
    }

    /// Where it lies on the canvas (canvas units).
    func rect(canvas: CGSize) -> CGRect {
        let unit = IconGrid.square(canvas), s = unit.width / 1024 * size
        return CGRect(x: unit.midX - s / 2, y: unit.midY - s / 2, width: s, height: s)
    }

    /// The nearest target whose outline passes within `tolerance` of `p` (canvas units).
    static func nearest(to p: CGPoint, canvas: CGSize, tolerance: CGFloat) -> GridTarget? {
        let candidates: [(GridTarget, CGFloat)] = allCases.map { t in
            let r = t.rect(canvas: canvas)
            if t.isCircle { return (t, abs(hypot(p.x - r.midX, p.y - r.midY) - r.width / 2)) }
            // Distance to the square's outline.
            let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
            let outside = hypot(dx, dy)
            let inside = min(p.x - r.minX, r.maxX - p.x, p.y - r.minY, r.maxY - p.y)
            return (t, outside > 0 ? outside : inside)
        }
        guard let best = candidates.min(by: { $0.1 < $1.1 }), best.1 <= tolerance else { return nil }
        return best.0
    }
}

/// How the selection meets a circle: all of it inside the circle (the default: by its longest side, artwork that is
/// not round reached past the circle, Claude's spark by 40 pt of 410), or its longest side as the circle's diameter.
enum CircleFit: String, CaseIterable {
    case inside, longestSide
    static let defaultsKey = "circleFit"
    var title: String { self == .longestSide ? "Longest Side to Diameter" : "Inside Circle" }
    static var current: CircleFit { CircleFit(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .inside }
}

extension IconGrid {
    /// Where the circles touch their tangents left, right, top and bottom (canvas units), for snapping. Those on a grid
    /// line already (radius 256) are left out.
    static func tangents(_ canvas: CGSize) -> (x: [CGFloat], y: [CGFloat]) {
        let unit = square(canvas), s = unit.width / 1024
        let lines = snapLines(canvas)
        func onLine(_ v: CGFloat, _ ls: [CGFloat]) -> Bool { ls.contains { abs($0 - v) < 0.01 } }
        var xs: [CGFloat] = [], ys: [CGFloat] = []
        for r in radii.map({ CGFloat($0) * s }) {
            for x in [unit.midX - r, unit.midX + r] where !onLine(x, lines.x) { xs.append(x) }
            for y in [unit.midY - r, unit.midY + r] where !onLine(y, lines.y) { ys.append(y) }
        }
        return (xs, ys)
    }
}

extension IconGrid {
    /// A rectangle dragged out on the canvas from `a` to `b` (canvas units), each edge snapped to the nearest grid
    /// line, artwork edge or circle tangent point within `tolerance`.
    static func region(from a: CGPoint, to b: CGPoint, canvas: CGSize, tolerance: CGFloat) -> CGRect {
        let lines = snapLines(canvas), tangents = tangents(canvas)
        let xs = lines.x + tangents.x, ys = lines.y + tangents.y
        func snap(_ v: CGFloat, _ targets: [CGFloat]) -> CGFloat {
            guard let t = targets.min(by: { abs($0 - v) < abs($1 - v) }), abs(t - v) <= tolerance else { return v }
            return t
        }
        let x0 = snap(min(a.x, b.x), xs), x1 = snap(max(a.x, b.x), xs)
        let y0 = snap(min(a.y, b.y), ys), y1 = snap(max(a.y, b.y), ys)
        return CGRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }
}

/// What a selection's artwork covers, measured precisely: vector outlines (Vitro's shapes, text and vector layers, SVG
/// shapes), opaque pixels for bitmaps.
enum ArtworkExtent {
    /// The covered rectangle (canvas units).
    static func bounds(_ l: LayerModel, in g: GroupModel, document d: SceneDocument) -> CGRect {
        let drawn = d.drawnFrame(of: l, in: g)
        if let o = Outlines.outline(l, in: g, document: d) {
            let b = o.path.boundingBoxOfPath
            // The SVG reader skips text, clip paths and masks: trust the outline only where it agrees with what the file
            // draws (measured on a 1024 px rendering of its page, so to about a thousandth of the page).
            let page = d.frame(of: l, in: g)
            let slack = max(page.width, page.height) / 400
            if l.kind != .image || (abs(b.minX - drawn.minX) < slack && abs(b.maxX - drawn.maxX) < slack
                                    && abs(b.minY - drawn.minY) < slack && abs(b.maxY - drawn.maxY) < slack) { return b }
            return drawn
        }
        if l.kind == .image, !Rasterizer.isSVG(l.path), let px = bitmapPixels(l.path) {
            let f = d.frame(of: l, in: g)
            let k = CGSize(width: f.width / px.size.width, height: f.height / px.size.height)
            var r = CGRect(x: f.minX + px.content.minX * k.width, y: f.minY + px.content.minY * k.height,
                           width: px.content.width * k.width, height: px.content.height * k.height)
            if d.mirrored(l, in: g) { r.origin.x = 2 * f.midX - r.maxX }
            return r
        }
        return drawn
    }

    /// Points on the artwork's edge (canvas units), for fitting inside a circle.
    static func edgePoints(_ l: LayerModel, in g: GroupModel, document d: SceneDocument) -> [CGPoint] {
        if let o = Outlines.outline(l, in: g, document: d) { return flattened(o.path) }
        if l.kind == .image, !Rasterizer.isSVG(l.path), let px = bitmapPixels(l.path) {
            let f = d.frame(of: l, in: g)
            let k = CGSize(width: f.width / px.size.width, height: f.height / px.size.height)
            let mirrored = d.mirrored(l, in: g)
            return px.edge.map { p in
                let x = f.minX + p.x * k.width
                return CGPoint(x: mirrored ? 2 * f.midX - x : x, y: f.minY + p.y * k.height)
            }
        }
        let r = bounds(l, in: g, document: d)
        return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)]
    }

    /// The path's points, its curves sampled.
    static func flattened(_ path: CGPath) -> [CGPoint] {
        var out: [CGPoint] = []
        var current = CGPoint.zero
        path.applyWithBlock { e in
            let p = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint, .addLineToPoint:
                current = p[0]; out.append(current)
            case .addQuadCurveToPoint:
                for i in 1...16 {
                    let t = CGFloat(i) / 16, u = 1 - t
                    out.append(CGPoint(x: u * u * current.x + 2 * u * t * p[0].x + t * t * p[1].x,
                                       y: u * u * current.y + 2 * u * t * p[0].y + t * t * p[1].y))
                }
                current = p[1]
            case .addCurveToPoint:
                for i in 1...16 {
                    let t = CGFloat(i) / 16, u = 1 - t
                    let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, dd = t * t * t
                    out.append(CGPoint(x: a * current.x + b * p[0].x + c * p[1].x + dd * p[2].x,
                                       y: a * current.y + b * p[0].y + c * p[1].y + dd * p[2].y))
                }
                current = p[2]
            default: break
            }
        }
        return out
    }

    /// A bitmap's opaque part (alpha over half, as an edge reads), in its own pixels with the origin at the top left:
    /// the rectangle and the edge pixels' centres. Kept per file and modification date.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pixels: [String: (size: CGSize, content: CGRect, edge: [CGPoint])?] = [:]

    static func bitmapPixels(_ path: String) -> (size: CGSize, content: CGRect, edge: [CGPoint])? {
        let date = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(path)|\(date)"
        lock.lock()
        if let hit = pixels[key] { lock.unlock(); return hit }
        lock.unlock()
        var found: (size: CGSize, content: CGRect, edge: [CGPoint])?
        if let image = Rasterizer.load(path: path) {
            let w = image.width, h = image.height
            var a = [UInt8](repeating: 0, count: w * h * 4)
            if let ctx = CGContext(data: &a, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: Rasterizer.sRGB,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))   // rows top to bottom in memory
                func opaque(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < w && y < h && a[(y * w + x) * 4 + 3] >= 128 }
                var x0 = w, x1 = -1, y0 = h, y1 = -1
                var edge: [CGPoint] = []
                for y in 0..<h {
                    for x in 0..<w where opaque(x, y) {
                        x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                        if !opaque(x - 1, y) || !opaque(x + 1, y) || !opaque(x, y - 1) || !opaque(x, y + 1) {
                            // The pixel's outer corners, so the extent is the pixels' and not their centres'.
                            edge += [CGPoint(x: x, y: y), CGPoint(x: x + 1, y: y), CGPoint(x: x, y: y + 1), CGPoint(x: x + 1, y: y + 1)]
                        }
                    }
                }
                if x1 >= 0 {
                    found = (CGSize(width: w, height: h), CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1), edge)
                }
            }
        }
        lock.lock()
        pixels[key] = found
        lock.unlock()
        return found
    }
}

/// What a fit applies to.
enum FitSubject: Equatable {
    case layer(UUID), group(UUID), canvas
    init?(_ s: Selection?) {
        switch s {
        case .layer(let id): self = .layer(id)
        case .group(let id): self = .group(id)
        case .canvas: self = .canvas
        case nil: return nil
        }
    }
}

extension SceneDocument {
    private enum FitScope { case layer, group(Int), canvas }

    /// Which layers a fit moves: the layer, the group's visible layers, or for the canvas every visible layer.
    private func fitItems(_ subject: FitSubject) -> (items: [(Int, Int)], scope: FitScope)? {
        switch subject {
        case .layer(let id):
            guard let (gi, li) = indices(ofLayer: id), !groups[gi].layers[li].followsOthers else { return nil }   // a ring, highlight or intersection follows others
            return ([(gi, li)], .layer)
        case .group(let id):
            guard let gi = groupIndex(id) else { return nil }
            // Concentric rings stay where they are (centred, at their size: see `centreRings`) and edge highlights follow their
            // sources (`followHighlights`), so they are not measured.
            let items = groups[gi].layers.indices.filter { groups[gi].layers[$0].visible && !groups[gi].layers[$0].followsOthers }.map { (gi, $0) }
            return items.isEmpty ? nil : (items, .group(gi))
        case .canvas:
            let items = groups.indices.filter { groups[$0].visible }.flatMap { gi in
                groups[gi].layers.indices.filter { groups[gi].layers[$0].visible && !groups[gi].layers[$0].followsOthers }.map { (gi, $0) }
            }
            return items.isEmpty ? nil : (items, .canvas)
        }
    }

    /// A concentric ring follows the icon's edge, but can be moved in or out to the grid's lines (`fittedToGrid`).
    func canFit(_ subject: FitSubject) -> Bool {
        if case .layer(let id) = subject, let (gi, li) = indices(ofLayer: id), groups[gi].layers[li].kind == .ring { return true }
        return fitItems(subject) != nil
    }

    /// The extent of what a fit measures (canvas units), and the farthest its edge reaches from that extent's centre.
    func fitExtent(_ subject: FitSubject) -> (box: CGRect, reach: CGFloat)? {
        guard let (items, _) = fitItems(subject) else { return nil }
        let box = items.map { ArtworkExtent.bounds(groups[$0.0].layers[$0.1], in: groups[$0.0], document: self) }.reduce(CGRect.null) { $0.union($1) }
        guard !box.isNull else { return nil }
        let c = CGPoint(x: box.midX, y: box.midY)
        let reach = items.flatMap { ArtworkExtent.edgePoints(groups[$0.0].layers[$0.1], in: groups[$0.0], document: self) }
            .map { hypot($0.x - c.x, $0.y - c.y) }.max() ?? 0
        return (box, reach)
    }

    /// The document with `subject` scaled so its artwork's longest side is the target's side or diameter (or, for a
    /// circle and `inside`, so all of it just fits inside) and centred on the grid; `keepCentre` leaves its centre
    /// where it is. Vitro's shapes change size (and corner radius) rather than scale, text its font size.
    func fitted(_ subject: FitSubject, to target: GridTarget, keepCentre: Bool = false, inside: Bool = false) -> SceneDocument? {
        fitted(subject, into: target.rect(canvas: canvas), inside: inside && target.isCircle, keepCentre: keepCentre)
    }

    /// The document with `subject` scaled to just fit in `region` (canvas units; its own proportions kept, as large
    /// as fits) and centred in it: a rectangle dragged out on the grid.
    func fitted(_ subject: FitSubject, inRegion region: CGRect) -> SceneDocument? {
        fitted(subject, into: region, inside: false, keepCentre: false)
    }

    /// `inside`: `rect` is a circle's box and all of the artwork goes inside the circle. Otherwise the artwork's box
    /// fits in `rect` (for a square, its longest side is the side).
    private func fitted(_ subject: FitSubject, into targetRect: CGRect, inside: Bool, keepCentre: Bool) -> SceneDocument? {
        guard let (items, scope) = fitItems(subject), targetRect.width > 0, targetRect.height > 0 else { return nil }
        var doc = self

        func extent(_ d: SceneDocument) -> CGRect {
            items.map { ArtworkExtent.bounds(d.groups[$0.0].layers[$0.1], in: d.groups[$0.0], document: d) }.reduce(CGRect.null) { $0.union($1) }
        }
        /// The factor that makes the artwork the target's size.
        func factor(_ d: SceneDocument) -> CGFloat {
            let box = extent(d)
            guard !box.isNull, box.width > 0 || box.height > 0 else { return 1 }
            if inside {
                let c = CGPoint(x: box.midX, y: box.midY)
                let far = items.flatMap { ArtworkExtent.edgePoints(d.groups[$0.0].layers[$0.1], in: d.groups[$0.0], document: d) }
                    .map { hypot($0.x - c.x, $0.y - c.y) }.max() ?? 0
                return far > 0 ? targetRect.width / 2 / far : 1
            }
            let fx = box.width > 0 ? targetRect.width / box.width : .infinity
            let fy = box.height > 0 ? targetRect.height / box.height : .infinity
            return min(fx, fy)
        }
        func scale(_ d: inout SceneDocument, by f: CGFloat) {
            switch scope {
            case .layer:
                let (gi, li) = items[0]
                var l = d.groups[gi].layers[li]
                switch l.kind {
                case .shape: l.width *= f; l.height *= f; l.radius *= f
                case .text: l.fontSize *= f
                default: l.scale *= f
                }
                d.groups[gi].layers[li] = l   // about the layer's own centre; the artwork is centred afterwards
            case .group(let gi):
                d.groups[gi].scale *= f
            case .canvas:
                for gi in Set(items.map(\.0)) { d.groups[gi].scale *= f }
            }
        }

        let before = extent(doc)
        guard !before.isNull else { return nil }
        let centre = keepCentre ? CGPoint(x: before.midX, y: before.midY) : CGPoint(x: targetRect.midX, y: targetRect.midY)
        // Scale, then once more for what does not scale exactly (text, whose metrics are not linear in its size).
        for _ in 0..<2 {
            let f = factor(doc)
            if abs(f - 1) < 1e-9 { break }
            scale(&doc, by: f)
        }
        // Move the artwork's centre to where it belongs.
        let box = extent(doc)
        let dx = centre.x - box.midX, dy = centre.y - box.midY
        switch scope {
        case .layer:
            let (gi, li) = items[0]
            doc.groups[gi].layers[li].x += dx / doc.groups[gi].scale
            doc.groups[gi].layers[li].y += dy / doc.groups[gi].scale
        case .group(let gi):
            doc.groups[gi].x += dx / doc.groups[gi].scale
            doc.groups[gi].y += dy / doc.groups[gi].scale
        case .canvas:
            for gi in Set(items.map(\.0)) {
                doc.groups[gi].x += dx / doc.groups[gi].scale
                doc.groups[gi].y += dy / doc.groups[gi].scale
            }
        }
        return doc
    }
}

extension SceneDocument {
    /// Arrange ▸ Fit to Grid and `vitro fit-grid`: `fitted`, or for a concentric ring the ring moved in or out to the
    /// target (`ConcentricRing.fitted`), its chosen edge on the line.
    func fittedToGrid(_ subject: FitSubject, _ target: GridTarget, keepCentre: Bool, inside: Bool, ringEdge: RingEdge) -> SceneDocument? {
        guard case .layer(let id) = subject, let (gi, li) = indices(ofLayer: id), groups[gi].layers[li].kind == .ring else {
            return fitted(subject, to: target, keepCentre: keepCentre, inside: inside)
        }
        var doc = self
        var l = groups[gi].layers[li]
        l.ring = ConcentricRing.fitted(l.ring ?? RingSpec(), to: target, edge: ringEdge)
        let size = l.contentSize
        l.width = size.width; l.height = size.height
        doc.groups[gi].layers[li] = l
        return doc
    }
}

extension Store {
    var canFitToGrid: Bool { FitSubject(selection).map { document.canFit($0) } ?? false }

    /// Arrange ▸ Fit to Grid, or Option-click on the grid: one change, one undo step.
    func fitToGrid(_ target: GridTarget, keepCentre: Bool = false) {
        guard let subject = FitSubject(selection),
              let doc = document.fittedToGrid(subject, target, keepCentre: keepCentre, inside: CircleFit.current == .inside, ringEdge: RingEdge.current) else { return }
        commitUndo()   // its own step, not merged with an edit just before or after
        document = doc
        commitUndo()
    }

    /// Option-drag on the grid: the selection fitted into the rectangle dragged out (canvas units). Not for a ring,
    /// which only fits the grid's own squares and circles.
    func fitToRegion(_ region: CGRect) {
        if case .layer(let id) = selection, let (gi, li) = document.indices(ofLayer: id), document.groups[gi].layers[li].followsOthers { return }
        guard let subject = FitSubject(selection), let doc = document.fitted(subject, inRegion: region) else { return }
        commitUndo()
        document = doc
        commitUndo()
    }
}

/// Arrange ▸ Fit to Grid's choice of which edge of a concentric ring goes on the line (kept in the preferences).
struct RingEdgePicker: View {
    @AppStorage(RingEdge.defaultsKey) private var edge = RingEdge.inside.rawValue
    var body: some View {
        Picker("Concentric Rings", selection: $edge) {
            ForEach(RingEdge.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
        }
    }
}

/// Arrange ▸ Fit to Grid's choice of how a circle is met (kept in the preferences).
struct CircleFitPicker: View {
    @AppStorage(CircleFit.defaultsKey) private var mode = CircleFit.inside.rawValue
    var body: some View {
        Picker("Circles", selection: $mode) {
            ForEach(CircleFit.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
        }
    }
}
