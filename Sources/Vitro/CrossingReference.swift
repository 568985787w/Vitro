import AppKit
import ImageIO
import UniformTypeIdentifiers

/// `vitro patch` without `--ref` (2026-12-06): the reference version and where to look, made from Vitro's own crossings.
///
/// Patched by hand, the trefoil knot took several rounds, and each was an input made apart from what Vitro already knew:
/// the reference's pieces went over and under the other way round from the woven knot (the shadows landed on the wrong
/// side), the round ends of its pieces cast shadows that a spot picked up as a dark blot, a spot was missing on one side
/// of a crossing (in clear the band read as passing under), and the radius had to be scaled with the stroke. Crossings
/// has all of it: each crossing's two strokes (layers, or `CrossingPieces` of one SVG), which one is over (flips,
/// Weave), where they cross, how wide they are and what Overlap blends in (`Crossing.reach`).
///
/// - The reference: a copy of the icon whose group gets a copy above it (`overName`, the same glass settings) holding,
///   per crossing, the upper stroke's part near it (its outline to halfway to its next crossings, three strokes at most);
///   the group keeps the rest, the lower stroke whole. Cut by crossing, not by piece: three bars woven in a cycle (each
///   over the next) have every bar over at one crossing and under at another, which moving whole pieces up cannot show
///   (the first version did that and left such crossings out). A layer with a fill in icon.json is written as its
///   outline, filled, on a canvas-sized SVG (the fill colours it as before); any other (a bitmap, such as the knot's
///   gradient for dark, or an SVG in its own colours) as a canvas-sized picture, cut the same way.
/// - Spots: on the lower stroke on both sides of the upper one, a quarter of a stroke past its edge.
/// - Exclusions: where each upper part is cut off (the reference's piece ends, with a rim and a shadow the icon has
///   not), centred a little below as the shadow falls, and merged crossings.
/// - Lift points: the crossings. Radius, feather and lift radius scale with the stroke (the hand-fitted knot's 36, 16
///   and 80 for a 74.5-point stroke).
@MainActor
enum CrossingReference {
    struct Made {
        var reference: URL
        var group: Int                 // the crossing group's index in icon.json (0 = the top group)
        var iconUpper: String          // its name in the icon
        var spots: [CGPoint]
        var exclude: [(CGPoint, Double)]
        var lifts: [CGPoint]
        var radius: Double
        var feather: Double
        var liftRadius: Double
        var crossings: Int
        var notes: [String]
    }

    static let overName = "Crossings Over"
    /// How far past a crossing's reach its upper part runs at most, in strokes (it stops sooner halfway to the next
    /// crossing): its cut end (rim, shadow) stays clear of the spots and the lift radius.
    static let partReach = 3.0
    /// Canvas-sized pictures, in pixels per point.
    static let pictureScale = 2.0

    /// `groupName`: the group with crossings when there are several (nil: the only one).
    static func make(icon: URL, groupName: String?, work: URL) throws -> Made {
        let doc: SceneDocument
        do { doc = try IconFile.read(icon) } catch { throw CrossingPatch.Failure(message: "\(icon.lastPathComponent): could not be read") }
        let marked = doc.groups.filter { $0.crossings.marksCrossings }
        let candidates = groupName.map { n in marked.filter { $0.name == n } } ?? marked
        guard !marked.isEmpty else {
            throw CrossingPatch.Failure(message: "no group has Crossings set to Overlap in Vitro: set them (and Weave or flip them) in Vitro, or give a reference with --ref")
        }
        guard candidates.count == 1, let g = candidates.first, let gi = doc.groupIndex(g.id) else {
            let names = marked.map { "“\($0.name)”" }.joined(separator: ", ")
            throw CrossingPatch.Failure(message: groupName == nil ? "several groups have crossings (\(names)): name one with --upper"
                                                                  : "no group “\(groupName!)” with crossings; groups with crossings: \(names)")
        }

        let expanded = CrossingPieces.expanded(g)
        let found = CrossingFinder().find(expanded, document: doc)
        let active = found.crossings.filter { $0.state != .merged }
        guard !active.isEmpty else { throw CrossingPatch.Failure(message: "“\(g.name)” has no crossings that are not merged") }
        var notes: [String] = []
        // A piece's layer.
        var layerOf: [UUID: UUID] = [:]
        for l in g.layers {
            layerOf[l.id] = l.id
            if l.kind == .image, l.glass, Rasterizer.isSVG(l.path), let pieces = CrossingPieces.pieces(of: l.path) {
                for n in pieces.indices { layerOf[CrossingPieces.id(l.id, n)] = l.id }
            }
        }

        // Per layer, its parts that go up and what leaves the layer below (the part up, less the lower stroke). A part
        // runs along the upper stroke to halfway to its next crossings (it ends where it is as near another crossing on
        // that stroke as this one): parts of crossings a stroke is over at in a row join up as one, as a piece cut
        // halfway between crossings would; a short part has a glass of its own (highlights, shading) unlike the stroke's.
        var up: [UUID: CGPath] = [:], cut: [UUID: CGPath] = [:]
        var sizeOf: [UUID: Double] = [:]   // per upper stroke
        var used: [Crossing] = []
        let span = 2 * max(doc.canvasWidth, doc.canvasHeight)
        for c in active {
            guard let over = found.outlines[c.over], let under = found.outlines[c.under], let id = layerOf[c.over] else { continue }
            // A disc (growing the reach itself left holes in the boolean results: the bars' D-shaped notch).
            let b = c.region.boundingBoxOfPath, r = hypot(b.width, b.height) / 2 + partReach * c.size
            var region = CGPath(ellipseIn: CGRect(x: c.center.x - r, y: c.center.y - r, width: 2 * r, height: 2 * r), transform: nil)
            for d in found.crossings where d.center != c.center && (d.lower == c.over || d.upper == c.over) {
                region = region.intersection(halfPlane(nearer: c.center, than: d.center, span: span))
            }
            let part = over.path.intersection(region)
            guard !part.isEmpty else { continue }
            up[id] = up[id]?.union(part) ?? part
            sizeOf[c.over] = max(sizeOf[c.over] ?? 0, c.size)
            let gone = part.subtracting(under.path)
            cut[id] = cut[id]?.union(gone) ?? gone
            used.append(c)
        }
        guard !used.isEmpty else { throw CrossingPatch.Failure(message: "could not separate the strokes over at the crossings of “\(g.name)”") }
        let w0 = used.map(\.size).sorted()[used.count / 2]
        // Where a layer runs on past its parts: their cut ends, the points of a part's outline with the layer on both
        // sides (not its own edges; not the lower strokes along its sides at a crossing). Sampled: a boolean of the layer
        // and its parts, which share edges, came out wrong (the bars' horizontal bar, less its part, was all of it).
        var ends: [(CGPoint, Double)] = []
        for (id, mine) in up {
            let pieces = found.outlines.filter { layerOf[$0.key] == id }
            let size = pieces.keys.compactMap { sizeOf[$0] }.max() ?? w0
            let inside = { (p: CGPoint) in pieces.values.contains { $0.path.contains(p) } }
            var cutPoints: [CGPoint] = []
            for (p, n) in samples(mine, step: 1.5) {
                let a = CGPoint(x: p.x + 2 * n.dx, y: p.y + 2 * n.dy), b = CGPoint(x: p.x - 2 * n.dx, y: p.y - 2 * n.dy)
                guard inside(a), inside(b),
                      !found.crossings.contains(where: { hypot($0.center.x - p.x, $0.center.y - p.y) < 1.2 * $0.size }) else { continue }
                cutPoints.append(p)
            }
            for run in clusters(cutPoints, within: 3) {
                let xs = run.map(\.x), ys = run.map(\.y)
                let box = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
                if max(box.width, box.height) > 0.3 * size { ends.append((CGPoint(x: box.midX, y: box.midY), size)) }
            }
        }
        let allUp = up.values.reduce(CGMutablePath() as CGPath) { $0.union($1) }
        let allCut = cut.values.reduce(CGMutablePath() as CGPath) { $0.union($1) }

        // The files.
        let reference = work.appendingPathComponent("Crossings Reference.icon")
        try? FileManager.default.removeItem(at: reference)
        try FileManager.default.copyItem(at: icon, to: reference)
        let assets = reference.appendingPathComponent("Assets")
        var json = try CrossingPatch.iconJSON(icon)
        var groups = json["groups"] as? [[String: Any]] ?? []
        // doc.groups is bottom to top without Vitro's effects group; icon.json top to bottom with it.
        let order = Array(groups.indices.filter { !Residual.isEffects(groups[$0]) }.reversed())
        guard order.indices.contains(gi) else { throw CrossingPatch.Failure(message: "could not find “\(g.name)” in icon.json") }
        let jg = order[gi]
        var group = groups[jg]
        var lower = group["layers"] as? [[String: Any]] ?? []
        var upper: [(Int, [String: Any])] = []   // with the layer's place in the group

        func jsonIndex(_ l: LayerModel) -> Int? {
            let file = URL(fileURLWithPath: l.path).lastPathComponent
            return lower.firstIndex { ($0["image-name"] as? String) == file && ($0["name"] as? String ?? l.name) == l.name }
                ?? lower.firstIndex { ($0["image-name"] as? String) == file }
        }
        let canvas = CGRect(x: 0, y: 0, width: doc.canvasWidth, height: doc.canvasHeight)
        let placed: [String: Any] = ["scale": 1, "translation-in-points": [0, 0]]
        let pictured: [String: Any] = ["scale": 1 / pictureScale, "translation-in-points": [0, 0]]

        for l in g.layers where l.glass {
            guard let k = jsonIndex(l) else { continue }
            let stem = URL(fileURLWithPath: lower[k]["image-name"] as? String ?? l.name).deletingPathExtension().lastPathComponent
            let name = lower[k]["name"] as? String ?? l.name
            let filled = lower[k]["fill"] != nil || lower[k]["fill-specializations"] != nil
            // Its own outline, when Crossings has one (the union of its pieces).
            let own = found.outlines.filter { layerOf[$0.key] == l.id }.map(\.value.path)
            if filled, !own.isEmpty {
                guard let mine = up[l.id] else { continue }   // nothing of it goes up
                let outline = own.reduce(CGMutablePath() as CGPath) { $0.union($1) }
                let rest = outline.subtracting(cut[l.id] ?? CGMutablePath())
                try svg(mine, canvas: canvas).write(to: assets.appendingPathComponent(stem + ".over.svg"))
                try svg(rest, canvas: canvas).write(to: assets.appendingPathComponent(stem + ".under.svg"))
                var copy = lower[k]
                copy["image-name"] = stem + ".over.svg"; copy["name"] = name + " over"; copy["position"] = placed; copy["vitro"] = nil
                upper.append((k, copy))
                lower[k]["image-name"] = stem + ".under.svg"; lower[k]["position"] = placed
            } else {
                // A picture: the layer as drawn, cut along the same parts (a bitmap or an SVG in its own colours).
                let frame = doc.frame(of: l, in: g)
                guard frame.intersects(allUp.boundingBoxOfPath), let image = drawn(l) else { continue }
                let keep = CGPath(rect: canvas, transform: nil).subtracting(allCut)
                guard try picture(image, frame: frame, clip: allUp, canvas: canvas, at: assets.appendingPathComponent(stem + ".over.png")),
                      try picture(image, frame: frame, clip: keep, canvas: canvas, at: assets.appendingPathComponent(stem + ".under.png")) else { continue }
                var copy = lower[k]
                copy["image-name"] = stem + ".over.png"; copy["name"] = name + " over"; copy["position"] = pictured; copy["vitro"] = nil
                upper.append((k, copy))
                lower[k]["image-name"] = stem + ".under.png"; lower[k]["position"] = pictured
                if !own.isEmpty { notes.append("“\(name)” has no fill in icon.json, so the reference has it as a picture") }
            }
        }
        guard !upper.isEmpty else { throw CrossingPatch.Failure(message: "could not separate the strokes over at the crossings of “\(g.name)”") }

        group["layers"] = lower
        group["vitro"] = nil
        var over = group
        over["name"] = overName
        over["layers"] = upper.sorted { $0.0 < $1.0 }.map(\.1)
        groups[jg] = group
        groups.insert(over, at: jg)
        json["groups"] = groups
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: reference.appendingPathComponent("icon.json"))

        // Where to look.
        let widths = used.map(\.size).sorted()
        let w = widths[widths.count / 2]
        var spots: [CGPoint] = []
        for c in used {
            guard let under = found.outlines[c.under], let dir = direction(under.spine, near: c.center, within: c.size) else {
                notes.append(String(format: "no spots at (%.0f, %.0f): the lower layer is no lone stroke; add them with --spot", c.center.x, c.center.y))
                continue
            }
            let overWidth = found.outlines[c.over].map { $0.strokeWidth > 0 ? $0.strokeWidth : c.size } ?? c.size
            let angle = c.angle(found.outlines[c.lower], found.outlines[c.upper])
            let d = overWidth / 2 / max(sin(angle * .pi / 180), 0.3) + 0.25 * c.size
            spots.append(CGPoint(x: c.center.x + dir.dx * d, y: c.center.y + dir.dy * d))
            spots.append(CGPoint(x: c.center.x - dir.dx * d, y: c.center.y - dir.dy * d))
        }
        guard !spots.isEmpty else { throw CrossingPatch.Failure(message: "found no place for spots (the lower strokes are no lone strokes): give them with --spot, or use --ref") }
        var exclude = ends.map { (CGPoint(x: $0.0.x, y: $0.0.y + 0.13 * $0.1), 0.8 * $0.1) }
        for c in found.crossings where c.state == .merged { exclude.append((c.center, 1.2 * c.size)) }

        return Made(reference: reference, group: jg, iconUpper: g.name, spots: spots, exclude: exclude, lifts: used.map(\.center),
                    radius: (0.48 * w).rounded(), feather: (0.21 * w).rounded(), liftRadius: (1.07 * w).rounded(),
                    crossings: used.count, notes: notes)
    }

    /// A stroke's direction where it passes `p`: along its centre line from where it comes within `within` of p to where
    /// it leaves (the run closest to p: a stroke can pass near the same point twice).
    static func direction(_ spine: [CGPoint], near p: CGPoint, within: Double) -> CGVector? {
        guard spine.count >= 2 else { return nil }
        // Sampled finely enough that a straight stroke (two points) has some near p.
        var pts: [CGPoint] = [spine[0]]
        for k in 1..<spine.count {
            let a = spine[k - 1], b = spine[k], n = max(1, Int(hypot(b.x - a.x, b.y - a.y) / max(within / 8, 0.5)))
            for i in 1...n { let t = Double(i) / Double(n); pts.append(CGPoint(x: a.x + t * (b.x - a.x), y: a.y + t * (b.y - a.y))) }
        }
        var best: (Int, Double)?
        for (i, q) in pts.enumerated() {
            let d = hypot(q.x - p.x, q.y - p.y)
            if d < (best?.1 ?? .infinity) { best = (i, d) }
        }
        guard let (k, d0) = best, d0 < within else { return nil }
        func near(_ i: Int) -> Bool { hypot(pts[i].x - p.x, pts[i].y - p.y) <= within }
        var a = k, b = k
        while a > 0, near(a - 1) { a -= 1 }
        while b < pts.count - 1, near(b + 1) { b += 1 }
        let v = CGVector(dx: pts[b].x - pts[a].x, dy: pts[b].y - pts[a].y)
        let len = hypot(v.dx, v.dy)
        return len > 0 ? CGVector(dx: v.dx / len, dy: v.dy / len) : nil
    }

    /// A canvas-sized SVG of `path` (canvas points), filled black: icon.json's fill colours it.
    static func svg(_ path: CGPath, canvas: CGRect) -> Data {
        var d = ""
        func n(_ v: CGFloat) -> String { String(format: "%.2f", Double(v)) }
        path.applyWithBlock { e in
            let p = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: d += "M\(n(p[0].x)) \(n(p[0].y))"
            case .addLineToPoint: d += "L\(n(p[0].x)) \(n(p[0].y))"
            case .addQuadCurveToPoint: d += "Q\(n(p[0].x)) \(n(p[0].y)) \(n(p[1].x)) \(n(p[1].y))"
            case .addCurveToPoint: d += "C\(n(p[0].x)) \(n(p[0].y)) \(n(p[1].x)) \(n(p[1].y)) \(n(p[2].x)) \(n(p[2].y))"
            case .closeSubpath: d += "Z"
            @unknown default: break
            }
        }
        let w = n(canvas.width), h = n(canvas.height)
        return Data("""
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \(w) \(h)" width="\(w)" height="\(h)">\
            <path fill="#000" fill-rule="evenodd" d="\(d)"/></svg>
            """.utf8)
    }

    /// Points along a path's outline every `step` points, with the outline's normal there (either way round).
    static func samples(_ path: CGPath, step: Double) -> [(CGPoint, CGVector)] {
        var out: [(CGPoint, CGVector)] = []
        var current = CGPoint.zero, start = CGPoint.zero
        func run(_ point: (Double) -> CGPoint, length: Double) {
            let n = max(1, Int(length / step))
            for k in 0..<n {
                let t = (Double(k) + 0.5) / Double(n)
                let p = point(t), q = point(min(1, t + 0.01)), r = point(max(0, t - 0.01))
                let dx = q.x - r.x, dy = q.y - r.y, len = hypot(dx, dy)
                if len > 0 { out.append((p, CGVector(dx: -dy / len, dy: dx / len))) }
            }
        }
        func line(_ a: CGPoint, _ b: CGPoint) {
            run({ t in CGPoint(x: a.x + t * (b.x - a.x), y: a.y + t * (b.y - a.y)) }, length: hypot(b.x - a.x, b.y - a.y))
        }
        path.applyWithBlock { e in
            let p = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: current = p[0]; start = p[0]
            case .addLineToPoint: line(current, p[0]); current = p[0]
            case .addQuadCurveToPoint:
                let a = current, c = p[0], b = p[1]
                run({ t in
                    let u = 1 - t
                    return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x, y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
                }, length: hypot(c.x - a.x, c.y - a.y) + hypot(b.x - c.x, b.y - c.y))
                current = b
            case .addCurveToPoint:
                let a = current, c1 = p[0], c2 = p[1], b = p[2]
                run({ t in
                    let u = 1 - t
                    return CGPoint(x: u * u * u * a.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * b.x,
                                   y: u * u * u * a.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * b.y)
                }, length: hypot(c1.x - a.x, c1.y - a.y) + hypot(c2.x - c1.x, c2.y - c1.y) + hypot(b.x - c2.x, b.y - c2.y))
                current = b
            case .closeSubpath: line(current, start); current = start
            @unknown default: break
            }
        }
        return out
    }

    /// Points in groups, each point within `within` of another in its group.
    static func clusters(_ points: [CGPoint], within: Double) -> [[CGPoint]] {
        var left = points, out: [[CGPoint]] = []
        while let first = left.popLast() {
            var group = [first], k = 0
            while k < group.count {
                let p = group[k]
                var i = 0
                while i < left.count {
                    if hypot(left[i].x - p.x, left[i].y - p.y) <= within { group.append(left.remove(at: i)) } else { i += 1 }
                }
                k += 1
            }
            out.append(group)
        }
        return out
    }

    /// The side of the line halfway between `a` and `b` that `a` is on, as a square `span` wide.
    static func halfPlane(nearer a: CGPoint, than b: CGPoint, span: Double) -> CGPath {
        let dx = a.x - b.x, dy = a.y - b.y, len = max(hypot(dx, dy), 1e-6)
        let n = CGVector(dx: dx / len, dy: dy / len), t = CGVector(dx: -n.dy, dy: n.dx)
        let m = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let path = CGMutablePath()
        path.addLines(between: [CGPoint(x: m.x + t.dx * span, y: m.y + t.dy * span),
                                CGPoint(x: m.x - t.dx * span, y: m.y - t.dy * span),
                                CGPoint(x: m.x - t.dx * span + n.dx * span, y: m.y - t.dy * span + n.dy * span),
                                CGPoint(x: m.x + t.dx * span + n.dx * span, y: m.y + t.dy * span + n.dy * span)])
        path.closeSubpath()
        return path
    }

    /// A layer as drawn: a bitmap's own pixels, anything else rendered (an SVG in its own colours, at `pictureScale`).
    static func drawn(_ l: LayerModel) -> CGImage? {
        if l.kind == .image, !Rasterizer.isSVG(l.path) {
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: l.path) as CFURL, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        return Rasterizer.image(for: l, pixelScale: pictureScale)
    }

    /// A layer's picture (drawn into `frame`, canvas points) on a canvas-sized PNG at `pictureScale`, only inside `clip`.
    static func picture(_ image: CGImage, frame: CGRect, clip: CGPath, canvas: CGRect, at url: URL) throws -> Bool {
        let w = Int(canvas.width * pictureScale), h = Int(canvas.height * pictureScale)
        // As deep as the image: 16-bit float for a wide one (an extended colour space takes only float).
        let wide = image.bitsPerComponent > 8
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
            | (wide ? CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue : 0)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: wide ? 16 : 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: info) else { return false }
        // Canvas points, top-left origin.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: pictureScale, y: -pictureScale)
        ctx.interpolationQuality = .high
        ctx.addPath(clip)
        ctx.clip()
        // Images draw y-up.
        ctx.translateBy(x: frame.minX, y: frame.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: frame.size))
        guard let out = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, out, nil)
        return CGImageDestinationFinalize(dest)
    }
}
