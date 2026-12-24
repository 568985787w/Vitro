import AppKit
import CoreText
import GlassRenderer

// Crossings: how overlapping layers of one group meet.
//
// What the renderer does (measured, IconRendering-120): layers in a group fuse into one piece of glass, but each
// layer still gets its own rim, so two strokes that are meant to read as one (a stroke continued by another path)
// show a seam where they join, and artwork imported as one image has no edge at all where strokes cross.
//
// Vitro's styles other than Off fuse the group's glass layers into one bitmap (no seams: what Icon Composer shows
// for an SVG imported as one layer). Overlaps that touch an end of an open stroke are joins and stay fused. The
// rest are crossings; at those a second render puts the upper layer apart — in the same group (Edge: its rim shows,
// with an optional gap cut into the lower layer) or in a group of its own above (Overlap: the lower layer shows
// through it and takes its shadow) — and the two renders are blended with a feathered mask around each crossing,
// in the renderer's gamma-encoded extended sRGB. Each crossing can be flipped (the other layer goes over) or merged.

enum CrossingStyle: String, Codable, CaseIterable {
    case off, merge, edge, overlap, overlapEdge   // edge: read only, as Overlap (GroupModel.crossings)

    /// What the inspector's menu offers; Overlap + Edge is Overlap with a gap.
    static let menu: [CrossingStyle] = [.off, .merge, .overlap]

    var title: String {
        L { switch self {
        case .off: "Off"
        case .merge: "Merge"
        case .edge: "Edge"
        case .overlap: "Overlap"
        case .overlapEdge: "Overlap + Edge"
        } }
    }

    var help: String {
        L { switch self {
        case .off: "Each layer keeps its own rim"
        case .merge: "Fuse layers into one shape"
        case .edge: "Fuse, with a rim where strokes cross"
        case .overlap: "Fuse; the upper stroke is separate glass"
        case .overlapEdge: "Overlap, with a gap in the lower stroke"
        } }
    }

    var fuses: Bool { self != .off }
    var marksCrossings: Bool { self == .edge || self == .overlap || self == .overlapEdge }
    var cuts: Bool { self == .edge || self == .overlapEdge }
    var splitsGroup: Bool { self == .overlap || self == .overlapEdge }
}

enum CrossingState: String, Codable {
    case normal, flipped, merged

    var next: CrossingState {
        switch self {
        case .normal: .flipped
        case .flipped: .merged
        case .merged: .normal
        }
    }
}

/// A crossing the user flipped or merged. Stored by its two layers and its centre in the group's own coordinates
/// (before the group's offset and scale), and matched to the nearest crossing of the same layers.
struct CrossingOverride: Codable, Equatable {
    var a: UUID
    var b: UUID
    var x: Double
    var y: Double
    var state: CrossingState
}

/// Where two layers of a group overlap, in canvas units.
struct Crossing {
    let group: UUID
    let lower: UUID, upper: UUID     // by layer order
    let region: CGPath               // the overlap
    let center: CGPoint
    let size: Double                 // the narrower stroke's width (or the overlap's size for fills)
    var state = CrossingState.normal
    /// The overlap and the short ends beyond it (`CrossingFinder.reach`): where the crossing render is blended in.
    var reach: CGPath

    var over: UUID { state == .flipped ? lower : upper }
    var under: UUID { state == .flipped ? upper : lower }

    /// The angle between the two strokes where they cross, 0–90°: from their centre lines near the crossing when both
    /// have one, else from the overlap's length (two strokes of width w crossing at θ overlap over about w / sin θ).
    func angle(_ a: LayerOutline?, _ b: LayerOutline?) -> Double {
        // Each centre line's run through the crossing: from where it comes within a stroke of the centre to where it
        // leaves (the nearest segment alone turned with a curved stroke: hello's lower 女 crossing came out 71°, its
        // overlap 41 × 57 for strokes 33 wide says about 35°).
        func direction(_ s: [CGPoint]) -> CGVector? {
            guard s.count >= 2 else { return nil }
            var pts: [CGPoint] = []
            for k in 1..<s.count {
                let p = s[k - 1], q = s[k], len = hypot(q.x - p.x, q.y - p.y)
                let n = max(1, Int(len / max(size / 8, 0.5)))
                for i in 0...n {
                    let t = Double(i) / Double(n), x = p.x + t * (q.x - p.x), y = p.y + t * (q.y - p.y)
                    if hypot(x - center.x, y - center.y) <= size { pts.append(CGPoint(x: x, y: y)) }
                }
            }
            guard let first = pts.first, let last = pts.last, hypot(last.x - first.x, last.y - first.y) > 0 else { return nil }
            return CGVector(dx: last.x - first.x, dy: last.y - first.y)
        }
        if let u = a.flatMap({ direction($0.spine) }), let v = b.flatMap({ direction($0.spine) }) {
            let c = abs(u.dx * v.dx + u.dy * v.dy) / (hypot(u.dx, u.dy) * hypot(v.dx, v.dy))
            return acos(min(1, c)) * 180 / .pi
        }
        let box = region.boundingBoxOfPath
        return asin(min(1, size / max(box.width, box.height, size))) * 180 / .pi
    }
}

/// What the canvas shows for a crossing.
struct CrossingMarker: Equatable {
    let group: UUID
    let lower: UUID, upper: UUID
    let center: CGPoint   // canvas units
    let size: Double
    let state: CrossingState
}

extension SceneDocument {
    /// Moves a crossing to its next state (layer order → flipped → merged → layer order).
    mutating func cycleCrossing(_ m: CrossingMarker) { setCrossing(m, to: m.state.next) }

    mutating func setCrossing(_ m: CrossingMarker, to state: CrossingState) {
        guard let gi = groupIndex(m.group) else { return }
        let g = groups[gi]
        let p = CrossingFinder.stored(CrossingFinder.local(m.center, in: g, document: self), m.lower, m.upper,
                                      in: CrossingPieces.expanded(g), document: self)   // (a crossing's layers may be an SVG's pieces)
        let tolerance = max(m.size, 12)
        var overrides = g.overrides.filter { o in
            !(Set([o.a, o.b]) == Set([m.lower, m.upper]) && hypot(o.x - p.x, o.y - p.y) < tolerance)
        }
        if state != .normal { overrides.append(CrossingOverride(a: m.lower, b: m.upper, x: p.x, y: p.y, state: state)) }
        groups[gi].overrides = overrides
    }
}

// MARK: - Outlines

struct LayerOutline {
    let id: UUID
    let path: CGPath        // canvas units
    let ends: [CGPoint]     // ends of open stroked subpaths
    let strokeWidth: Double // 0 for fills
    /// A lone stroke's centre line, its curves sampled (empty for fills and for several strokes): Weave orders the
    /// crossings along it.
    var spine: [CGPoint] = []
}

enum Outlines {
    /// The area a layer covers, in canvas units. nil for bitmaps. A mirrored layer's (right to left) is flipped in its frame.
    static func outline(_ l0: LayerModel, in g: GroupModel, document: SceneDocument) -> LayerOutline? {
        let l = LayerRotation.materialized(l0)   // a rotated layer: its rotated file (Rotation.swift)
        guard let o = l.rotates ? turned(l, in: g, document: document) : unmirrored(l, in: g, document: document) else { return nil }
        guard document.mirrored(l, in: g) else { return o }
        let mid = document.frame(of: l, in: g).midX
        var t = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 2 * mid, ty: 0)
        guard let path = o.path.copy(using: &t) else { return nil }
        return LayerOutline(id: o.id, path: path, ends: o.ends.map { CGPoint(x: 2 * mid - $0.x, y: $0.y) }, strokeWidth: o.strokeWidth,
                            spine: o.spine.map { CGPoint(x: 2 * mid - $0.x, y: $0.y) })
    }

    /// A layer being transformed (LayerRotation.previewing): its unturned outline turned in memory.
    private static func turned(_ l: LayerModel, in g: GroupModel, document: SceneDocument) -> LayerOutline? {
        guard let t = LayerRotation.turn(l) else { return nil }
        let art = LayerRotation.unturned(l, t)
        guard let o = unmirrored(art, in: g, document: document) else { return nil }
        var m = LayerRotation.canvasTransform(t, page: document.frame(of: art, in: g), grown: document.frame(of: l, in: g))
        guard let path = o.path.copy(using: &m) else { return nil }
        return LayerOutline(id: o.id, path: path, ends: o.ends.map { $0.applying(m) }, strokeWidth: o.strokeWidth * sqrt(abs(m.a * m.d - m.b * m.c)),
                            spine: o.spine.map { $0.applying(m) })
    }

    private static func unmirrored(_ l: LayerModel, in g: GroupModel, document: SceneDocument) -> LayerOutline? {
        let f = document.frame(of: l, in: g)
        guard f.width > 0, f.height > 0 else { return nil }
        switch l.kind {
        case .image:
            guard Rasterizer.isSVG(l.path), let art = SVGOutline.load(l.path) else { return nil }
            return art.placed(in: f, id: l.id)
        case .shape:
            return LayerOutline(id: l.id, path: Shapes.path(l.shape, in: f, radius: l.radius * l.scale * g.scale), ends: [], strokeWidth: 0)
        case .ring:
            let ring = ConcentricRing.path(l.ring ?? RingSpec(), in: f).normalized(using: .evenOdd)
            return LayerOutline(id: l.id, path: ring, ends: [], strokeWidth: 0)
        case .grid:
            let grid = BlueprintGrid.path(l.grid ?? BlueprintGridSpec(), in: f).normalized(using: .evenOdd)
            return LayerOutline(id: l.id, path: grid, ends: [], strokeWidth: 0)
        case .text:
            guard let glyphs = textPath(l) else { return nil }
            let size = l.contentSize, k = f.width / max(size.width, 1)
            var t = CGAffineTransform(a: k, b: 0, c: 0, d: -k, tx: f.minX, ty: f.maxY)   // y-up glyphs to the canvas
            return glyphs.copy(using: &t).map { LayerOutline(id: l.id, path: $0, ends: [], strokeWidth: 0) }
        case .vector:
            guard let art = l.vector else { return nil }
            let (local, width) = art.fitted(to: f.size)
            var t = CGAffineTransform(translationX: f.minX, y: f.minY)
            guard let path = local.copy(using: &t) else { return nil }
            var area: CGPath?
            if art.fill != nil { area = path.normalized(using: art.evenOdd ? .evenOdd : .winding) }
            if art.stroked {
                let s = path.copy(strokingWithWidth: width, lineCap: art.cap, lineJoin: art.join, miterLimit: art.miterLimit)
                area = area.map { $0.union(s) } ?? s.normalized()
            }
            guard let area else { return nil }
            return LayerOutline(id: l.id, path: area, ends: art.stroked ? PathData.openEnds(path) : [], strokeWidth: art.stroked ? width : 0,
                                spine: art.stroked && art.fill == nil ? Outlines.spine(path) : [])
        }
    }

    /// Glyph outlines in the text's own unscaled coordinates (y up, baseline at the descent), as Rasterizer draws it.
    static func textPath(_ l: LayerModel) -> CGPath? { TextLayout.layout(l).path }

    static func singleLineTextPath(_ l: LayerModel) -> CGPath? {   // before TextLayout; kept for the layout check
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: l.text, attributes: [.font: l.font]))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        _ = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        let out = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let attrs = CTRunGetAttributes(run) as NSDictionary
            let font = attrs[kCTFontAttributeName] as! CTFont
            let n = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: n), positions = [CGPoint](repeating: .zero, count: n)
            CTRunGetGlyphs(run, CFRange(location: 0, length: n), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: n), &positions)
            for i in 0..<n {
                if let g = CTFontCreatePathForGlyph(font, glyphs[i], nil) {
                    out.addPath(g, transform: CGAffineTransform(translationX: positions[i].x, y: positions[i].y + descent))
                }
            }
        }
        return out.isEmpty ? nil : out.normalized()
    }

    /// A path's points, its curves sampled, when it is one open subpath; empty otherwise.
    static func spine(_ path: CGPath) -> [CGPoint] {
        var moves = 0, closed = false
        path.applyWithBlock { e in
            if e.pointee.type == .moveToPoint { moves += 1 }
            if e.pointee.type == .closeSubpath { closed = true }
        }
        return moves == 1 && !closed ? ArtworkExtent.flattened(path) : []
    }

    /// A path grown outward by `distance` (round corners).
    static func grown(_ path: CGPath, by distance: Double) -> CGPath {
        guard distance > 0 else { return path }
        return path.union(path.copy(strokingWithWidth: 2 * distance, lineCap: .round, lineJoin: .round, miterLimit: 1))
    }
}

/// The area an SVG image layer covers, from its shapes (SVGDocument: path, rect, circle…; what the parser skips, such as
/// text, clip paths and masks, is left out): every shape's fill and stroke in one path in the SVG's viewBox, kept per
/// file and modification date. Imported icons' SVGs are fills (strokes come outlined), so their overlaps are crossings;
/// an SVG of strokes only keeps their width and open ends, so strokes that continue each other are joins, as for
/// vector layers.
struct SVGOutline {
    let viewBox: CGRect
    let area: CGPath
    let ends: [CGPoint]
    let strokeWidth: Double   // the thinnest stroke when the SVG is only strokes; 0 otherwise
    let spine: [CGPoint]      // its centre line when the SVG is one open stroke (LayerOutline.spine)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: SVGOutline?] = [:]

    static func load(_ path: String) -> SVGOutline? {
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(path)|\(modified)"
        lock.lock()
        if let hit = cache[key] { lock.unlock(); return hit }
        lock.unlock()
        let made = (try? SVGDocument.load(URL(fileURLWithPath: path))).flatMap(make)
        lock.lock()
        cache[key] = made
        lock.unlock()
        return made
    }

    private static func make(_ svg: SVGDocument) -> SVGOutline? {
        var pieces: [CGPath] = []
        var ends: [CGPoint] = []
        var widths: [Double] = []
        var onlyStrokes = true
        var strokes: [SVGShape] = []
        for s in svg.shapes where s.opacity > 0 {
            if let fill = s.fill, fill.a > 0 {
                pieces.append(s.path.normalized(using: s.evenOdd ? .evenOdd : .winding))
                onlyStrokes = false
            }
            if let stroke = s.stroke, stroke.a > 0, s.strokeWidth > 0 {
                pieces.append(s.path.copy(strokingWithWidth: s.strokeWidth, lineCap: CGLineCap(rawValue: Int32(s.lineCap)) ?? .butt,
                                          lineJoin: CGLineJoin(rawValue: Int32(s.lineJoin)) ?? .miter, miterLimit: s.miterLimit).normalized())
                ends += PathData.openEnds(s.path)
                widths.append(s.strokeWidth)
                strokes.append(s)
            }
        }
        guard !pieces.isEmpty else { return nil }
        // Union in pairs (one long chain of unions grows a path that every later union has to walk).
        while pieces.count > 1 {
            var next: [CGPath] = []
            for i in stride(from: 0, to: pieces.count, by: 2) {
                next.append(i + 1 < pieces.count ? pieces[i].union(pieces[i + 1]) : pieces[i])
            }
            pieces = next
        }
        let stroked = onlyStrokes && !widths.isEmpty
        return SVGOutline(viewBox: svg.viewBox, area: pieces[0], ends: stroked ? ends : [], strokeWidth: stroked ? widths.min()! : 0,
                          spine: stroked && strokes.count == 1 ? Outlines.spine(strokes[0].path) : [])
    }

    /// The outline on the canvas for a layer whose page fills `frame` (canvas units, y down): the viewBox scaled to fit
    /// the page and centred (SVG's default xMidYMid meet), as the page is drawn.
    func placed(in frame: CGRect, id: UUID) -> LayerOutline? {
        guard viewBox.width > 0, viewBox.height > 0 else { return nil }
        let k = min(frame.width / viewBox.width, frame.height / viewBox.height)
        let ox = frame.midX - viewBox.midX * k, oy = frame.midY - viewBox.midY * k
        var t = CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: ox, ty: oy)
        guard let path = area.copy(using: &t) else { return nil }
        return LayerOutline(id: id, path: path, ends: ends.map { $0.applying(t) }, strokeWidth: strokeWidth * k, spine: spine.map { $0.applying(t) })
    }
}

// MARK: - Finding crossings

/// Finds a group's crossings and joins from its layers' outlines. Caches per group; use one per thread.
final class CrossingFinder {
    struct Result {
        var crossings: [Crossing]
        var joins: [(UUID, UUID)]
        var outlines: [UUID: LayerOutline]
        /// Where two layers continue each other end to end, per layer (canvas units): `CrossingFinder.open`.
        var seams: [UUID: [CGPoint]] = [:]
    }
    private var cache: [UUID: (key: String, value: Result)] = [:]

    /// Crossings with the group's flips and merges applied.
    func find(_ g: GroupModel, document: SceneDocument) -> Result {
        var result = raw(g, document: document)
        let overrides = g.overrides
        guard !overrides.isEmpty else { return result }
        var used = Set<Int>()
        for i in result.crossings.indices {
            let c = result.crossings[i]
            let p = Self.stored(Self.local(c.center, in: g, document: document), c.lower, c.upper, in: g, document: document)
            let tolerance = max(c.size, 12)
            var best: (Int, Double)?
            for (k, o) in overrides.enumerated() where !used.contains(k) && Set([o.a, o.b]) == Set([c.lower, c.upper]) {
                let d = hypot(o.x - p.x, o.y - p.y)
                if d < tolerance, d < (best?.1 ?? .infinity) { best = (k, d) }
            }
            if let (k, _) = best { used.insert(k); result.crossings[i].state = overrides[k].state }
        }
        return result
    }

    /// Where a crossing of two layers is stored, from where it is (both in the group's own coordinates). Overrides are
    /// kept as the crossing lies left to right: in a right-to-left preview, a crossing of two layers mirrored about the
    /// same line is that line's mirror image of the stored one. Other crossings (one layer mirrored, or two mirrored
    /// about different lines) have no left-to-right counterpart and are stored where they are.
    static func stored(_ p: CGPoint, _ a: UUID, _ b: UUID, in g: GroupModel, document: SceneDocument) -> CGPoint {
        guard let la = g.layers.first(where: { $0.id == a }), let lb = g.layers.first(where: { $0.id == b }),
              document.mirrored(la, in: g), document.mirrored(lb, in: g) else { return p }
        let ma = document.frame(of: la, in: g).midX, mb = document.frame(of: lb, in: g).midX
        guard abs(ma - mb) < 0.5 else { return p }
        let axis = local(CGPoint(x: ma, y: 0), in: g, document: document).x
        return CGPoint(x: 2 * axis - p.x, y: p.y)
    }

    /// Whether two outlines cover the same area, apart from slivers under 1.5 canvas units (antialiasing, rounding).
    static func sameShape(_ a: CGPath, _ b: CGPath) -> Bool {
        let ba = a.boundingBoxOfPath, bb = b.boundingBoxOfPath
        guard abs(ba.minX - bb.minX) < 1.5, abs(ba.minY - bb.minY) < 1.5, abs(ba.maxX - bb.maxX) < 1.5, abs(ba.maxY - bb.maxY) < 1.5 else { return false }
        func slivers(_ p: CGPath) -> Bool {
            p.isEmpty || p.componentsSeparated().allSatisfy { min($0.boundingBoxOfPath.width, $0.boundingBoxOfPath.height) < 1.5 }
        }
        return slivers(a.subtracting(b)) && slivers(b.subtracting(a))
    }

    /// A canvas point in the group's own coordinates (before its offset and scale).
    static func local(_ p: CGPoint, in g: GroupModel, document: SceneDocument) -> CGPoint {
        let cx = document.canvasWidth / 2, cy = document.canvasHeight / 2
        return CGPoint(x: (p.x - cx) / g.scale + cx - g.x, y: (p.y - cy) / g.scale + cy - g.y)
    }

    /// The overlap with each stroke's end beyond it, where that end is within two and a half strokes of it: an A's apex
    /// leaves each stroke a short tip past the other. Faded from the overlap alone, a tip was half crossing render and
    /// half fused render, where the two tips fuse into one blob; taken in whole, it is the crossing render's, as Apple's
    /// App Store and Developer icons put such a tip whole in the lower group.
    static func reach(_ piece: CGPath, _ a: LayerOutline, _ b: LayerOutline, size: Double) -> CGPath {
        let box = piece.boundingBoxOfPath
        var out = piece
        for o in [a, b] where o.strokeWidth > 0 {
            let near = o.ends.filter { e in
                let dx = max(box.minX - e.x, 0, e.x - box.maxX), dy = max(box.minY - e.y, 0, e.y - box.maxY)
                return hypot(dx, dy) < 2.5 * size
            }
            guard !near.isEmpty else { continue }
            let limit = box.insetBy(dx: -3.5 * size, dy: -3.5 * size)
            for part in o.path.subtracting(piece).componentsSeparated() {
                let pb = part.boundingBoxOfPath
                guard limit.contains(pb), near.contains(where: { part.contains($0) || pb.insetBy(dx: -1, dy: -1).contains($0) }) else { continue }
                out = out.union(part)
            }
        }
        return out
    }

    /// Whether two strokes' centre lines cross inside `box`, at least four tenths of a stroke from each one's ends
    /// along it (closer, one stroke runs into the other: a T, or an L drawn a little long).
    static func spinesCross(_ a: LayerOutline, _ b: LayerOutline, near box: CGRect) -> Bool {
        func lengths(_ s: [CGPoint]) -> [Double] {
            var out = [0.0]
            for k in 1..<s.count { out.append(out[k - 1] + hypot(s[k].x - s[k - 1].x, s[k].y - s[k - 1].y)) }
            return out
        }
        let la = lengths(a.spine), lb = lengths(b.spine)
        let ma = 0.4 * a.strokeWidth, mb = 0.4 * b.strokeWidth
        for i in 1..<a.spine.count {
            let p = a.spine[i - 1], p2 = a.spine[i]
            for j in 1..<b.spine.count {
                let q = b.spine[j - 1], q2 = b.spine[j]
                let r = CGPoint(x: p2.x - p.x, y: p2.y - p.y), s = CGPoint(x: q2.x - q.x, y: q2.y - q.y)
                let den = r.x * s.y - r.y * s.x
                guard abs(den) > 1e-9 else { continue }
                let t = ((q.x - p.x) * s.y - (q.y - p.y) * s.x) / den
                let u = ((q.x - p.x) * r.y - (q.y - p.y) * r.x) / den
                guard t >= 0, t <= 1, u >= 0, u <= 1 else { continue }
                let x = CGPoint(x: p.x + t * r.x, y: p.y + t * r.y)
                guard box.contains(x) else { continue }
                let ta = la[i - 1] + t * (la[i] - la[i - 1]), tb = lb[j - 1] + u * (lb[j] - lb[j - 1])
                if ta >= ma, la.last! - ta >= ma, tb >= mb, lb.last! - tb >= mb { return true }
            }
        }
        return false
    }

    private func raw(_ g: GroupModel, document: SceneDocument) -> Result {
        let layers = g.layers.filter { $0.visible && $0.glass }
        var key = "\(g.scale) \(g.x) \(g.y)"
        for l in layers { key += "|\(l.id) \(Rasterizer.key(l, pixelScale: 1)) \(l.x) \(l.y) \(l.scale) \(document.mirrored(l, in: g))" }
        if let hit = cache[g.id], hit.key == key { return hit.value }

        var outlines: [UUID: LayerOutline] = [:]
        let list = layers.compactMap { l in Outlines.outline(l, in: g, document: document).map { (l, $0) } }
        for (l, o) in list { outlines[l.id] = o }
        var crossings: [Crossing] = [], joins: [(UUID, UUID)] = []
        // Ends where two layers continue each other end to end (the parts a self-crossing stroke is cut into, strokes
        // drawn on from one another) are no ends to see: the crossing render's reach stops short of them, or the part
        // there was drawn apart with a rim across its end (the trefoil knot's cuts showed round caps in Overlap and Edge).
        var seams: [UUID: [CGPoint]] = [:]
        for (_, o) in list {
            let near = max(1, 0.1 * o.strokeWidth)
            let shared = o.ends.filter { e in
                list.contains { $0.1.id != o.id && $0.1.ends.contains { hypot($0.x - e.x, $0.y - e.y) < near } }
            }
            if !shared.isEmpty { seams[o.id] = shared }
        }
        func open(_ o: LayerOutline) -> LayerOutline {
            guard let shared = seams[o.id] else { return o }
            let ends = o.ends.filter { e in !shared.contains { $0 == e } }
            return LayerOutline(id: o.id, path: o.path, ends: ends, strokeWidth: o.strokeWidth, spine: o.spine)
        }
        for i in list.indices {
            for j in (i + 1)..<list.count {
                let a = list[i].1, b = list[j].1
                guard a.path.boundingBoxOfPath.intersects(b.path.boundingBoxOfPath) else { continue }
                // The same shape twice (Stocks' blue line: a copy in plus-lighter over it as a glow) is one piece of
                // artwork, not a crossing: cutting one out of the other emptied the line. It stays fused, as a join.
                if Self.sameShape(a.path, b.path) { joins.append((a.id, b.id)); continue }
                let overlap = a.path.intersection(b.path)
                guard !overlap.isEmpty else { continue }
                var joined = false
                for piece in overlap.componentsSeparated() {
                    let box = piece.boundingBoxOfPath
                    let widths = [a.strokeWidth, b.strokeWidth].filter { $0 > 0 }
                    let size = widths.min() ?? max(4, min(box.width, box.height))
                    if min(box.width, box.height) < 0.15 * size || box.width * box.height < 1 { continue }   // a sliver
                    // A join: the overlap reaches an end of either stroke (within its half width), and that end is one
                    // stroke running into the other. Two lone strokes whose centre lines cross well before either ends
                    // (an A's apex, a star's points: each end passes the other stroke) cross, though the overlap touches
                    // their ends: they were a join, and the apex fused into one blob (2026-11-29). Without centre lines,
                    // the end runs into the other stroke when it lies inside it or the overlap is no more than its cap.
                    let reachesEnd = [(a.ends, a.strokeWidth), (b.ends, b.strokeWidth)].contains { ends, w in
                        ends.contains { e in
                            let r = w / 2 + 0.5
                            return piece.intersects(CGPath(ellipseIn: CGRect(x: e.x - r, y: e.y - r, width: 2 * r, height: 2 * r), transform: nil))
                        }
                    }
                    var touchesEnd = reachesEnd
                    if reachesEnd {
                        if a.spine.count >= 2, b.spine.count >= 2 {
                            touchesEnd = !Self.spinesCross(a, b, near: box.insetBy(dx: -1, dy: -1))
                        } else {
                            touchesEnd = [(a.ends, a.strokeWidth, b.path), (b.ends, b.strokeWidth, a.path)].contains { ends, w, other in
                                ends.contains { e in
                                    let r = w / 2 + 0.5
                                    guard piece.intersects(CGPath(ellipseIn: CGRect(x: e.x - r, y: e.y - r, width: 2 * r, height: 2 * r), transform: nil)) else { return false }
                                    if other.contains(e) { return true }
                                    let cap = 0.75 * w
                                    let past = piece.subtracting(CGPath(ellipseIn: CGRect(x: e.x - cap, y: e.y - cap, width: 2 * cap, height: 2 * cap), transform: nil))
                                    return past.isEmpty || past.componentsSeparated().allSatisfy {
                                        min($0.boundingBoxOfPath.width, $0.boundingBoxOfPath.height) < 0.15 * size
                                    }
                                }
                            }
                        }
                    }
                    if LaunchEnvironment.values["VITRO_CROSSLOG"] != nil {
                        let endsIn = [(a.ends, a.strokeWidth, "a"), (b.ends, b.strokeWidth, "b")].flatMap { ends, w, n in
                            ends.filter { e in let r = w / 2 + 0.5; return piece.intersects(CGPath(ellipseIn: CGRect(x: e.x - r, y: e.y - r, width: 2 * r, height: 2 * r), transform: nil)) }
                                .map { "\(n) end (\(Int($0.x)), \(Int($0.y)))" }
                        }
                        print("overlap \(list[i].0.name) × \(list[j].0.name) box (\(Int(box.midX)), \(Int(box.midY))) \(Int(box.width))×\(Int(box.height)) widths \(Int(a.strokeWidth)),\(Int(b.strokeWidth)) → \(touchesEnd ? "join" : "crossing") \(endsIn)")
                    }
                    if touchesEnd { joined = true; continue }
                    crossings.append(Crossing(group: g.id, lower: a.id, upper: b.id, region: piece,
                                              center: CGPoint(x: box.midX, y: box.midY), size: size,
                                              reach: Self.reach(piece, open(a), open(b), size: size)))
                }
                if joined { joins.append((a.id, b.id)) }
            }
        }
        let value = Result(crossings: crossings, joins: joins, outlines: outlines, seams: seams)
        cache[g.id] = (key, value)
        return value
    }
}

// MARK: - Rendering

/// One layer bitmap placed on the canvas, in render pixels (top-left origin).
struct PlacedLayer {
    let id: UUID
    let image: CGImage
    var frame: CGRect
    let opacity: Double
    let blend: Int32
    let glass: Bool
    let key: String
    /// An SVG the renderer gets as vector artwork instead of `image` (see `VectorLayer`).
    var vector: VectorLayer? = nil
    /// `image`'s version when it is a reused layer bitmap drawn again in place (`RenderEngine.reuse`).
    var version = 0
    /// A colour the renderer fills `image` with itself (`image` is then the shape in that colour, opaque): a solid fill
    /// that is partly transparent, as a compiled icon's image layer carries its fill (see RenderEngine).
    var color: CGColor? = nil
    var gradient: (colors: [CGColor], start: CGPoint, end: CGPoint)? = nil   // or a gradient, the same way
}

/// An SVG layer as Icon Composer hands it to the renderer: the file, its page in render pixels and its fill.
/// Bitmaps of the same artwork get specks of rim light along edges that lie inside the group's glass (measured with
/// ictool: Icon Composer's own render of the artwork as PNG shows them too, as SVG not).
struct VectorLayer {
    let url: URL
    var page: CGRect
    let color: CGColor?
    let gradient: (colors: [CGColor], start: CGPoint, end: CGPoint)?
}

/// A group to hand to the renderer: settings come from `model`; the layers as given.
struct GroupSpec {
    let model: GroupModel
    var layers: [PlacedLayer]
    var stretch: CGRect?   // a transparent glass layer that sets the translucency fade's bounds
    /// The glass layers the translucency fade is planned from (shared by the pieces of a split group).
    var fadeLayers: [(image: CGImage, frame: CGRect, key: String)]
}

extension GroupSpec {
    /// The same group moved by (dx, dy) render pixels (for a canvas grown on the left and top).
    func offset(by dx: CGFloat, _ dy: CGFloat) -> GroupSpec {
        var s = self
        s.layers = layers.map {
            var l = $0
            l.frame = l.frame.offsetBy(dx: dx, dy: dy)
            if var v = l.vector { v.page = v.page.offsetBy(dx: dx, dy: dy); l.vector = v }
            return l
        }
        s.stretch = stretch?.offsetBy(dx: dx, dy: dy)
        s.fadeLayers = fadeLayers.map { ($0.image, $0.frame.offsetBy(dx: dx, dy: dy), $0.key) }
        return s
    }
}

/// Builds the groups for crossing styles and blends the crossing render in. Render queue only.
final class CrossingCompositor {
    let finder = CrossingFinder()
    private var weights: [String: (key: String, rect: (x: Int, y: Int, w: Int, h: Int), value: [UInt8])] = [:]

    /// What one group needs: the fused group for the main render, and the groups for the crossing render
    /// (nil when nothing crosses).
    struct Plan {
        var base: GroupSpec
        var variant: [GroupSpec]?
        var weightKey: String = ""
        var regions: [(region: CGPath, grow: Double, fade: Double)] = []
        /// Seams of the layers put apart (render pixels) and the radius about each where the weight is 0, rising to 1
        /// over as much again: the part put apart ends there, and the crossing render gives it a rim across that end.
        var quiet: [(point: CGPoint, radius: Double)] = []
        /// Which crossing render this is (0 the first), and the group's further ones (crossings that need a render apart).
        var pass = 0
        var more: [Plan] = []
    }

    /// Edge rounds the lower stroke's cut only where two strokes cross more shallowly than this (degrees;
    /// VITRO_ROUNDBELOW to try another). At 2×, cut straight: hello's 女 hook (48°) showed the bright corner, App Store's
    /// A at its apex (51°) did not, and rounded there the bar behind lost its top and looked butted, not woven.
    static let roundsBelow = Double(LaunchEnvironment.values["VITRO_ROUNDBELOW"] ?? "") ?? 50

    /// `bitmap(key, make)` is the engine's bitmap cache.
    func plan(_ g: GroupModel, layers: [PlacedLayer], document: SceneDocument, scale: Double,
              bitmap: (String, () -> CGImage?) -> CGImage?, markers: inout [CrossingMarker]) -> Plan {
        let glass = layers.filter(\.glass)
        func plain() -> Plan {
            let fade = glass.map { ($0.image, $0.frame, $0.key) }
            return Plan(base: GroupSpec(model: g, layers: layers, fadeLayers: fade))
        }
        let style = g.crossings
        guard style.fuses, glass.count >= 2 else { return plain() }

        // Larger than Vitro's bitmaps (`Rasterizer.maxLayerSide`) or 16 times the render: only what the render shows and a
        // quarter of it more on each side, further than any glass effect reaches. A layer a file scaled 20000% made a
        // bitmap of its whole size here (and one per layer for the crossing render), 42000 pixels a side, and ran the
        // command out of memory; in the app's 64-pixel pictures of the icon, 5000 pixels a side, over 4 GB in all.
        var union = glass.reduce(CGRect.null) { $0.union($1.frame) }.integral
        let shown = CGRect(x: 0, y: 0, width: document.canvasWidth * scale, height: document.canvasHeight * scale)
        if max(union.width, union.height) > min(Rasterizer.maxLayerSide, 16 * max(shown.width, shown.height)) {
            union = union.intersection(shown.insetBy(dx: -shown.width / 4, dy: -shown.height / 4)).integral
            guard !union.isEmpty else { return plain() }
        }
        let mergedKey = "fused|" + glass.map { "\($0.key)@\($0.frame)\($0.opacity)\($0.blend)" }.joined(separator: ",")
        guard let merged = bitmap(mergedKey, { Self.composite(glass, in: union, clipOut: [:], clear: nil) }) else { return plain() }
        let fused = PlacedLayer(id: g.id, image: merged, frame: union, opacity: 1, blend: 0, glass: true, key: mergedKey)
        let fadeLayers = [(merged, union, mergedKey)]
        // Intersection layers of this group's own layers (Intersection.swift: their overlap, plain, between the two as
        // System Settings has it) go under the glass: fused here, there is no over and under left, and after the fused
        // layer (their place in the list) they lay over both, a white patch on the crossing; under it they show through
        // the glass, as with Crossings Off. In the crossing render they go between the lower layers and the pieces cut
        // from the layer that is over at each crossing, so whichever is over (flipped, merged, woven) is over them too.
        let ids = Set(g.layers.map(\.id))
        let between = Set(g.layers.filter { l in !l.glass && (l.intersection?.sources.allSatisfy(ids.contains) ?? false) }.map(\.id))
        let intersections = layers.filter { between.contains($0.id) }
        // The fused layer takes the place of the first glass layer; layers without glass keep theirs.
        var baseLayers: [PlacedLayer] = []
        var placed = false
        for l in layers {
            if l.glass { if !placed { baseLayers += intersections; baseLayers.append(fused); placed = true } }
            else if !between.contains(l.id) { baseLayers.append(l) }
        }
        var plan = Plan(base: GroupSpec(model: g, layers: baseLayers, fadeLayers: fadeLayers))
        guard style.marksCrossings else { return plan }

        let found = finder.find(g, document: document)
        markers += found.crossings.map { CrossingMarker(group: g.id, lower: $0.lower, upper: $0.upper, center: $0.center, size: $0.size, state: $0.state) }
        let active = found.crossings.filter { $0.state != .merged }
        guard !active.isEmpty else { return plan }

        let toPixels = CGAffineTransform(scaleX: scale, y: scale)
        let gap = style.cuts ? g.gap : 0
        func grow(_ c: Crossing) -> Double { 0.125 * c.size + gap }
        func fade(_ c: Crossing) -> Double { style.splitsGroup ? max(1.5 * c.size, 2 / scale) : max(0.1 * c.size, 2 / scale) }
        func clipReach(_ c: Crossing) -> Double { grow(c) + fade(c) + 0.5 * c.size + 4 / scale }

        // One crossing render for all crossings, unless one's upper stroke is another's lower stroke near enough that
        // the piece cut out for the first ends inside the second's fade: the renderer gives the cut end a rim, and the
        // fade let it through as a line across the stroke (hello.icon's 女 with its top crossing flipped: the upright
        // stroke over the loop there and under the other stroke below, and Overlap's long fade between them). Those
        // crossings go to renders of their own, blended one after another.
        func conflict(_ a: Crossing, _ b: Crossing) -> Bool {
            guard a.over == b.under || b.over == a.under else { return false }
            let ra = a.reach.boundingBoxOfPath, rb = b.reach.boundingBoxOfPath
            return ra.insetBy(dx: -clipReach(a), dy: -clipReach(a)).intersects(rb.insetBy(dx: -(grow(b) + fade(b)), dy: -(grow(b) + fade(b))))
                || rb.insetBy(dx: -clipReach(b), dy: -clipReach(b)).intersects(ra.insetBy(dx: -(grow(a) + fade(a)), dy: -(grow(a) + fade(a))))
        }
        var groups: [[Crossing]] = []
        for c in active {
            if let k = groups.firstIndex(where: { !$0.contains { conflict($0, c) } }) { groups[k].append(c) } else { groups.append([c]) }
        }

        /// The crossing render for some of the crossings, and where it is blended in.
        func makePass(_ cs: [Crossing], index: Int) -> Plan? {
            var pass = Plan(base: plan.base, pass: index)
            var clipOut: [UUID: CGPath] = [:]   // over layers, removed from the fused bitmap here
            var cut: CGPath?                     // cleared from the fused bitmap (the gap around over layers)
            var weightKey = "\(scale) \(style.rawValue) \(gap) #\(index)"
            for c in cs {
                guard let over = found.outlines[c.over] else { continue }
                // Overlap: the upper stroke is a group of its own in the crossing render, and its blur and translucency
                // there see the lower stroke under it, so it is up to ten levels lighter than in the fused render
                // (hello.icon, against Icon Composer with the stroke in its own group). Faded over a tenth of a stroke,
                // that step showed as two lines along the lower stroke's edges, as if it showed through unblurred:
                // over one and a half strokes it runs out along the upper one. Edge keeps the short fade.
                let grow = grow(c), fade = fade(c)
                let clip = Outlines.grown(c.reach, by: grow + fade + 0.5 * c.size + 4 / scale)
                pass.regions.append((c.reach.copy(using: [toPixels]), grow * scale, fade * scale))
                // The upper part's seams within the blend (the cuts of a stroke that crosses itself, often within
                // Overlap's long fade of the crossing): the fused render there, as across the rest of the seam.
                let reachBox = c.reach.boundingBoxOfPath.insetBy(dx: -(grow + fade) - over.strokeWidth, dy: -(grow + fade) - over.strokeWidth)
                for e in found.seams[c.over] ?? [] where reachBox.contains(e) {
                    let r = 0.6 * max(over.strokeWidth, c.size) * scale
                    pass.quiet.append((CGPoint(x: e.x * scale, y: e.y * scale), r))
                    weightKey += "|q\(e)"
                }
                weightKey += "|\(c.lower)\(c.upper)\(c.center)\(c.state.rawValue)"
                let clipPx = clip.copy(using: [toPixels])
                clipOut[c.over] = clipOut[c.over].map { $0.union(clipPx) } ?? clipPx
                if style.cuts {
                    // Grow only the part of the over layer near the crossing (growing the whole outline is slow).
                    let near = over.path.intersection(Outlines.grown(c.region, by: grow + fade + 0.5 * c.size + 4 / scale + gap + 1))
                    let gapArea = Outlines.grown(near, by: gap).intersection(clip)
                    var knock = gapArea
                    // The gap leaves the lower stroke a sharp corner on each side where it crosses at an angle, and the
                    // renderer's rim lit each one as a bright point (hello.icon's 女, whose strokes cross at a shallow
                    // angle). Rounded: what the opening of the lower stroke's remainder (shrunk and grown again) leaves out
                    // near the gap is cleared too. A fifth of a stroke left a small round tip that the rim still lit at 2×
                    // (255 against 168 around it, hello's lower 女 crossing). Half the narrower stroke (the first fix)
                    // shrank a lower stroke of that width to nothing, and all of it within two radii of the gap went: the
                    // strokes of equal width there, and three bars of equal width (App Store's A) lost whole stretches
                    // in Edge (2026-11-29). At most 0.45 of the lower stroke's own width keeps its body and still rounds
                    // the corners into a stroke's end, a cleaner end at hello's 女 than before.
                    // Only where the strokes cross at a shallow angle (`roundsBelow`): crossing more steeply, the cut stays
                    // straight along the upper stroke, as the lower one passing under it (its corners are not sharp enough
                    // for the rim to catch; rounded, three bars of App Store's A looked butted end to end, not woven).
                    let underID = c.over == c.upper ? c.lower : c.upper
                    let angle = c.angle(found.outlines[c.lower], found.outlines[c.upper])
                    if LaunchEnvironment.values["VITRO_CROSSLOG"] != nil { print(String(format: "edge cut at (%.0f, %.0f): %.0f°, %@", c.center.x, c.center.y, angle, angle < Self.roundsBelow ? "rounded" : "straight")) }
                    if angle < Self.roundsBelow, let under = found.outlines[underID] {
                        let own = under.strokeWidth > 0 ? under.strokeWidth : c.size
                        let r = min(0.5 * c.size, 0.45 * own)
                        let rest = under.path.intersection(clip).subtracting(gapArea)
                        let shrunk = rest.subtracting(rest.copy(strokingWithWidth: 2 * r, lineCap: .round, lineJoin: .round, miterLimit: 1))
                        let opened = Outlines.grown(shrunk, by: r)
                        let corners = rest.subtracting(opened).intersection(Outlines.grown(gapArea, by: 2 * r))
                        if !corners.isEmpty { knock = knock.union(corners) }
                    }
                    let knockPx = knock.copy(using: [toPixels])
                    cut = cut.map { $0.union(knockPx) } ?? knockPx
                }
            }
            pass.weightKey = weightKey
            let variantKey = mergedKey + "|v|" + weightKey
            guard let lower = bitmap(variantKey + "|lower", { Self.composite(glass, in: union, clipOut: clipOut, clear: cut) }) else { return nil }
            var pieces: [PlacedLayer] = []
            for l in glass {
                // On the fused layer's bounds, not the layer's own: the renderer drew a faint line along a glass bitmap's
                // edges, over clear pixels too, and a piece's edges ran through the crossing render where the fused
                // render had none (hello.icon's loops: a rectangle around each piece, two levels, seen once Overlap's
                // longer fade reached it). On the same bounds the edges are where the fused layer's are.
                guard let clip = clipOut[l.id],
                      let image = bitmap(variantKey + "|piece|\(l.id)", { Self.masked(l, to: clip, on: union) }) else { continue }
                pieces.append(PlacedLayer(id: l.id, image: image, frame: union, opacity: l.opacity, blend: l.blend, glass: true,
                                          key: variantKey + "|piece|\(l.id)"))
            }
            let lowerLayer = PlacedLayer(id: g.id, image: lower, frame: union, opacity: 1, blend: 0, glass: true, key: variantKey + "|lower")
            var lowerLayers: [PlacedLayer] = []
            var placed = false
            for l in layers {
                if l.glass {
                    if !placed { lowerLayers.append(lowerLayer); lowerLayers += intersections; if !style.splitsGroup { lowerLayers += pieces }; placed = true }
                } else if !between.contains(l.id) {
                    lowerLayers.append(l)
                }
            }
            if style.splitsGroup {
                // Both pieces fade over the fused group's bounds, as the group did.
                pass.variant = [GroupSpec(model: g, layers: lowerLayers, stretch: union, fadeLayers: fadeLayers),
                                GroupSpec(model: g, layers: pieces, stretch: union, fadeLayers: fadeLayers)]
            } else {
                // The pieces are bitmaps above the fused one; under Combined lighting the renderer gives a bitmap above another
                // no rim or shadow of its own (ictool does the same with PNG layers), so a piece lost its edge next to the
                // crossing and a bright patch showed. Lit one by one, each keeps its own, as Edge means. The main render's
                // group has one glass layer, which both lightings light the same.
                var lit = g
                lit.individualLighting = true
                pass.variant = [GroupSpec(model: lit, layers: lowerLayers, fadeLayers: fadeLayers)]
            }
            return pass
        }
        let made = groups.enumerated().compactMap { makePass($1, index: $0) }
        guard let first = made.first else { return plan }
        plan.variant = first.variant
        plan.regions = first.regions
        plan.quiet = first.quiet
        plan.weightKey = first.weightKey
        plan.more = Array(made.dropFirst())
        return plan
    }

    /// out = base + w·(variant − base) where w is each crossing's feathered region.
    func blend(base: CGImage, variant: CGImage, plans: [Plan]) -> CGImage {
        guard let a = HalfImage(base), let v = HalfImage(variant), a.width == v.width, a.height == v.height,
              let out = CFDataCreateMutableCopy(nil, 0, a.data) else { return base }
        let dst = CFDataGetMutableBytePtr(out)!.withMemoryRebound(to: Float16.self, capacity: a.rowHalves * a.height) { $0 }
        let src = CFDataGetBytePtr(v.data)!.withMemoryRebound(to: Float16.self, capacity: v.rowHalves * v.height) { $0 }
        for p in plans where p.variant != nil {
            let (rect, w) = weightMap(p, width: a.width, height: a.height)
            for row in 0..<rect.h {
                let y = rect.y + row
                let drow = dst + y * a.rowHalves, srow = src + y * v.rowHalves
                for col in 0..<rect.w {
                    let wv = w[row * rect.w + col]
                    guard wv > 0 else { continue }
                    let k = Float(wv) / 255, x = rect.x + col
                    let pa = drow + x * 4, pv = srow + x * 4
                    for c in 0..<4 { let va = Float(pa[c]); pa[c] = Float16(va + k * (Float(pv[c]) - va)) }
                }
            }
        }
        guard let provider = CGDataProvider(data: out), let space = base.colorSpace else { return base }
        return CGImage(width: a.width, height: a.height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: base.bytesPerRow, space: space,
                       bitmapInfo: base.bitmapInfo, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) ?? base
    }

    /// The feathered crossing regions of one group, cropped to the canvas: 1 up to `grow` from the overlap,
    /// falling to 0 over `fade` (smoothstep).
    private func weightMap(_ p: Plan, width: Int, height: Int) -> ((x: Int, y: Int, w: Int, h: Int), [UInt8]) {
        let id = "\(p.base.model.id) \(p.pass)"
        let key = p.weightKey + " \(width)x\(height)"
        if let hit = weights[id], hit.key == key { return (hit.rect, hit.value) }
        var box = CGRect.null
        for r in p.regions { box = box.union(r.region.boundingBoxOfPath.insetBy(dx: -(r.grow + r.fade) - 2, dy: -(r.grow + r.fade) - 2)) }
        box = box.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !box.isNull, box.width >= 1, box.height >= 1 else { return ((0, 0, 0, 0), []) }
        let rect = (x: Int(box.minX), y: Int(box.minY), w: Int(box.width), h: Int(box.height))
        var out = [UInt8](repeating: 0, count: rect.w * rect.h)
        for r in p.regions {
            // Distance to the overlap, by growing it in steps: each step's ring gets its weight.
            let steps = max(2, Int((r.fade).rounded(.up)))
            guard let ctx = CGContext(data: nil, width: rect.w, height: rect.h, bitsPerComponent: 8, bytesPerRow: rect.w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { continue }
            ctx.translateBy(x: 0, y: CGFloat(rect.h))
            ctx.scaleBy(x: 1, y: -1)
            ctx.translateBy(x: -CGFloat(rect.x), y: -CGFloat(rect.y))
            ctx.setLineCap(.round); ctx.setLineJoin(.round)
            for s in stride(from: steps, through: 0, by: -1) {   // outermost ring first, darkest
                let t = Double(s) / Double(steps)                  // 1 at the outer edge of the fade
                let u = 1 - t, weight = u * u * (3 - 2 * u)
                ctx.setFillColor(gray: weight, alpha: 1)
                ctx.setStrokeColor(gray: weight, alpha: 1)
                ctx.setLineWidth(2 * (r.grow + t * r.fade))
                ctx.addPath(r.region); ctx.fillPath()
                ctx.addPath(r.region); ctx.strokePath()
            }
            guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { continue }
            for i in 0..<out.count { out[i] = max(out[i], data[i]) }
        }
        for q in p.quiet {
            let x0 = max(rect.x, Int(q.point.x - 2 * q.radius)), x1 = min(rect.x + rect.w, Int(q.point.x + 2 * q.radius) + 1)
            let y0 = max(rect.y, Int(q.point.y - 2 * q.radius)), y1 = min(rect.y + rect.h, Int(q.point.y + 2 * q.radius) + 1)
            guard x0 < x1, y0 < y1 else { continue }
            for y in y0..<y1 {
                for x in x0..<x1 {
                    let d = hypot(Double(x) + 0.5 - q.point.x, Double(y) + 0.5 - q.point.y)
                    let u = min(max((d - q.radius) / q.radius, 0), 1), k = u * u * (3 - 2 * u)
                    let i = (y - rect.y) * rect.w + (x - rect.x)
                    out[i] = UInt8((Double(out[i]) * k).rounded())
                }
            }
        }
        weights[id] = (key, rect, out)
        return (rect, out)
    }

    // MARK: Bitmaps

    /// 8-bit sRGB, or half-float extended sRGB when a layer's bitmap is (colours outside sRGB, see `Rasterizer.wide`).
    private static func context(_ w: Int, _ h: Int, wide: Bool) -> CGContext? {
        wide ? Rasterizer.extendedContext(Double(w), Double(h)) : Rasterizer.context(Double(w), Double(h))   // nil past Rasterizer.maxPixels
    }

    private static func isWide(_ image: CGImage) -> Bool { image.bitsPerComponent > 8 }

    /// The layers composited into one bitmap covering `rect` (render pixels), each with its opacity and blend mode.
    /// `clipOut` removes part of a layer; `clear` erases an area from the result. Paths in render pixels.
    static func composite(_ layers: [PlacedLayer], in rect: CGRect, clipOut: [UUID: CGPath], clear: CGPath?) -> CGImage? {
        guard let ctx = context(Int(rect.width), Int(rect.height), wide: layers.contains { isWide($0.image) }) else { return nil }
        ctx.translateBy(x: 0, y: rect.height)   // top-left origin in canvas pixels
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        ctx.interpolationQuality = .high
        for l in layers {
            ctx.saveGState()
            if let out = clipOut[l.id] {
                ctx.addRect(rect.insetBy(dx: -1, dy: -1))
                ctx.addPath(out)
                ctx.clip(using: .evenOdd)
            }
            ctx.setAlpha(l.opacity)
            ctx.setBlendMode(CGBlendMode(rawValue: l.blend) ?? .normal)
            ctx.translateBy(x: l.frame.minX, y: l.frame.maxY)   // images draw y-up
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(l.image, in: CGRect(origin: .zero, size: l.frame.size))
            ctx.restoreGState()
        }
        if let clear {
            ctx.setBlendMode(.clear)
            ctx.addPath(clear)
            ctx.fillPath()
        }
        return ctx.makeImage()
    }

    /// A layer's bitmap with only the part inside `clip` (render pixels) kept.
    /// The layer's part inside `clip` (render pixels), drawn on a bitmap covering `bounds` (render pixels, whole).
    static func masked(_ l: PlacedLayer, to clip: CGPath, on bounds: CGRect) -> CGImage? {
        let w = Int(bounds.width.rounded()), h = Int(bounds.height.rounded())
        guard let ctx = context(w, h, wide: isWide(l.image)) else { return nil }
        let toBitmap = CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY)
            .concatenating(CGAffineTransform(scaleX: 1, y: -1))
            .concatenating(CGAffineTransform(translationX: 0, y: CGFloat(h)))
        ctx.addPath(clip.copy(using: [toBitmap]))
        ctx.clip()
        let f = l.frame
        ctx.draw(l.image, in: CGRect(x: f.minX - bounds.minX, y: bounds.maxY - f.maxY, width: f.width, height: f.height))
        return ctx.makeImage()
    }
}

private extension CGPath {
    func copy(using transforms: [CGAffineTransform]) -> CGPath {
        var t = transforms.reduce(CGAffineTransform.identity) { $0.concatenating($1) }
        return copy(using: &t) ?? self
    }
}
