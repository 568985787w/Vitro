import CoreGraphics
import Foundation

// Crossings inside one SVG layer (2026-11-28). An icon made in Icon Composer often has its whole artwork as one SVG
// image layer (hello.icon: nine strokes of handwriting in one nihao.svg), while Crossings finds where *layers* of a
// group cross: one layer never crosses itself, so such a group had no crossings at all. Imported into Vitro, the
// same SVG is split one layer per element (Store.importSVG) and crosses as it should.
//
// Now a group whose Crossings fuse (not Off) sees each of its glass SVG image layers of two or more drawn elements as
// pieces, one per element, in the file's order (later elements over earlier ones, as the SVG draws them). A piece is
// the file with the other drawn elements taken out, so its page, styles, gradients and transforms are the file's as
// written, and it is placed and styled exactly as its layer. The document keeps its one layer: selection, outlines,
// the inspector and the saved .icon see that; only finding, drawing and marking crossings see the pieces. A piece's
// identity comes from its layer's and its number, so flipped and merged crossings (stored by the two pieces'
// identities) come back when the file is opened again.

enum CrossingPieces {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var files: [String: [String]] = [:]   // "path|modified" → piece files (empty: none)
    nonisolated(unsafe) private static var sources: [String: String] = [:]   // piece file → the SVG it came from

    /// The SVG a piece file was cut from (nil for any other file): a fill's gradient spans that file's drawing, not the
    /// piece's, so the pieces of one stroke meet in one colour (each spanning its own drawing, 子's hook and the stroke
    /// it turns into differed by a few levels of System Light's grey where they meet: a crease across the stroke).
    static func source(of piece: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return sources[piece]
    }

    /// The piece files for an SVG, one per drawn element; nil when it has fewer than two.
    static func pieces(of path: String) -> [String]? {
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(path)|\(modified)"
        lock.lock()
        if let known = files[key] { lock.unlock(); return known.count >= 2 ? known : nil }
        lock.unlock()
        let made = make(path) ?? []
        lock.lock()
        files[key] = made
        for piece in made { sources[piece] = path }
        lock.unlock()
        return made.count >= 2 ? made : nil
    }

    private static func make(_ path: String) -> [String]? {
        guard let cut = cut(path) else { return nil }
        let dir = ImportsFolder.session.appendingPathComponent("Crossing pieces", isDirectory: true)
            .appendingPathComponent(String(format: "%08x", UInt32(truncatingIfNeeded: path.hashValue)) + "-" + URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var out: [String] = []
        for n in cut.variants.indices {
            let url = dir.appendingPathComponent("\(n + 1).svg")
            guard (try? Data(assemble(cut, keeping: [n])).write(to: url, options: .atomic)) != nil else { return nil }
            out.append(url.path)
        }
        return out
    }

    private struct Cut {
        let bytes: [UInt8]
        let elements: [SVGStrokes.Element]
        let drawn: [Int]
        let variants: [(element: Int, d: String?)]
    }

    private static func cut(_ path: String) -> Cut? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8),
              let doc = try? SVGDocument.load(data: Data(text.utf8)) else { return nil }
        let bytes = Array(text.utf8)
        let elements = SVGStrokes.scan(bytes)
        // One piece per drawn element (an element drawn twice, fill and stroke, is one shape here), or several for a
        // stroke that crosses itself (`selfCrossingCuts`).
        var shapeOf: [Int: SVGShape] = [:]
        for s in doc.shapes where s.opacity > 0 && s.element >= 0 && s.element < elements.count && shapeOf[s.element] == nil { shapeOf[s.element] = s }
        let drawn = shapeOf.keys.sorted()
        var variants: [(element: Int, d: String?)] = []
        for e in drawn {
            if let parts = selfCrossingParts(shapeOf[e]!, element: elements[e], bytes: bytes) { variants += parts.map { (e, $0) } }
            else { variants.append((e, nil)) }
        }
        return variants.count >= 2 ? Cut(bytes: bytes, elements: elements, drawn: drawn, variants: variants) : nil
    }

    private static func assemble(_ c: Cut, keeping: Set<Int>) -> [UInt8] {
        var piece = [UInt8]()
        piece.reserveCapacity(c.bytes.count)
        var at = 0
        for e in c.drawn {
            let r = c.elements[e]
            guard r.start >= at else { continue }
            piece += c.bytes[at..<r.start]
            for (n, v) in c.variants.enumerated() where v.element == e && keeping.contains(n) {
                piece += v.d.map { withD(Array(c.bytes[r.start..<r.end]), $0) } ?? Array(c.bytes[r.start..<r.end])
            }
            at = r.end
        }
        piece += c.bytes[at...]
        return piece
    }

    // MARK: Strokes that cross themselves

    // hello.icon's 你 and 子 each have a hook drawn as one path that loops over itself: one element, so one piece, and
    // that crossing went unseen. Such a path (a stroke without fill, one subpath) is cut into parts midway along it
    // between the passes of each place it crosses itself; parts meet end to end (a join, fused) and the passes become
    // two pieces that cross (the later one over, as the pen drew it). A closed one (a knot drawn as one loop, 12-06) is
    // cut around the loop: the cut between its last pass and its first goes across where it starts, and the part
    // holding the start runs on through it, last (so it is the latest part).

    private struct Cubic { var p0, p1, p2, p3: CGPoint }

    private static func point(_ c: Cubic, _ t: CGFloat) -> CGPoint {
        let u = 1 - t
        let a = u * u * u, b = 3 * u * u * t, cc = 3 * u * t * t, d = t * t * t
        return CGPoint(x: a * c.p0.x + b * c.p1.x + cc * c.p2.x + d * c.p3.x, y: a * c.p0.y + b * c.p1.y + cc * c.p2.y + d * c.p3.y)
    }

    /// The part of a cubic between t0 and t1 (de Casteljau).
    private static func part(_ c: Cubic, _ t0: CGFloat, _ t1: CGFloat) -> Cubic {
        func split(_ c: Cubic, _ t: CGFloat) -> (Cubic, Cubic) {
            func lerp(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
            let a = lerp(c.p0, c.p1), b = lerp(c.p1, c.p2), d = lerp(c.p2, c.p3)
            let e = lerp(a, b), f = lerp(b, d), g = lerp(e, f)
            return (Cubic(p0: c.p0, p1: a, p2: e, p3: g), Cubic(p0: g, p1: f, p2: d, p3: c.p3))
        }
        let right = t1 < 1 ? split(c, t1).0 : c
        return t0 > 0 ? split(right, t0 / max(t1, 1e-9)).1 : right
    }

    /// The path as cubics, when it is one subpath, and whether it is closed (then ending with the closing line, if any).
    private static func cubics(_ path: CGPath) -> (curves: [Cubic], closed: Bool)? {
        var out: [Cubic] = []
        var current = CGPoint.zero, start = CGPoint.zero, subpaths = 0, closed = false
        path.applyWithBlock { e in
            let p = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: subpaths += 1; current = p[0]; start = p[0]
            case .addLineToPoint:
                out.append(Cubic(p0: current, p1: current, p2: p[0], p3: p[0])); current = p[0]
            case .addQuadCurveToPoint:
                let c1 = CGPoint(x: current.x + 2 / 3 * (p[0].x - current.x), y: current.y + 2 / 3 * (p[0].y - current.y))
                let c2 = CGPoint(x: p[1].x + 2 / 3 * (p[0].x - p[1].x), y: p[1].y + 2 / 3 * (p[0].y - p[1].y))
                out.append(Cubic(p0: current, p1: c1, p2: c2, p3: p[1])); current = p[1]
            case .addCurveToPoint:
                out.append(Cubic(p0: current, p1: p[0], p2: p[1], p3: p[2])); current = p[2]
            case .closeSubpath:
                closed = true
                if hypot(current.x - start.x, current.y - start.y) > 1e-6 { out.append(Cubic(p0: current, p1: current, p2: start, p3: start)) }
                current = start
            @unknown default: break
            }
        }
        return subpaths == 1 && !out.isEmpty ? (out, closed) : nil
    }

    /// The `d` of each part of a stroke that crosses itself; nil when it does not (or is not such a stroke).
    private static func selfCrossingParts(_ s: SVGShape, element e: SVGStrokes.Element, bytes: [UInt8]) -> [String]? {
        guard s.fill == nil, s.stroke != nil, let local = s.local, let (curves, closed) = cubics(local),
              String(decoding: bytes[e.start..<min(e.start + 6, e.end)], as: UTF8.self).lowercased().hasPrefix("<path") else { return nil }
        let width = max(s.localStrokeWidth > 0 ? s.localStrokeWidth : s.strokeWidth, 1)
        // The polyline along the path: (curve, t, distance along it).
        let steps = 24
        var samples: [(c: Int, t: CGFloat, p: CGPoint, s: CGFloat)] = [(0, 0, curves[0].p0, 0)]
        for (i, c) in curves.enumerated() {
            for k in 1...steps {
                let t = CGFloat(k) / CGFloat(steps), p = point(c, t), last = samples[samples.count - 1]
                samples.append((i, t, p, last.s + hypot(p.x - last.p.x, p.y - last.p.y)))
            }
        }
        let total = samples[samples.count - 1].s
        // Where it crosses itself: two edges apart along the path by more than three widths (both ways round a loop)
        // that intersect.
        func cross(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> (CGFloat, CGFloat)? {
            let r = CGPoint(x: b.x - a.x, y: b.y - a.y), q = CGPoint(x: d.x - c.x, y: d.y - c.y)
            let den = r.x * q.y - r.y * q.x
            guard abs(den) > 1e-9 else { return nil }
            let t = ((c.x - a.x) * q.y - (c.y - a.y) * q.x) / den, u = ((c.x - a.x) * r.y - (c.y - a.y) * r.x) / den
            return t >= 0 && t <= 1 && u >= 0 && u <= 1 ? (t, u) : nil
        }
        var passes: [CGFloat] = []
        for i in 0..<(samples.count - 1) {
            for j in (i + 1)..<(samples.count - 1) where samples[j].s - samples[i + 1].s > 3 * width
                && (!closed || total - (samples[j + 1].s - samples[i].s) > 3 * width) {
                guard let (t, u) = cross(samples[i].p, samples[i + 1].p, samples[j].p, samples[j + 1].p) else { continue }
                passes.append(samples[i].s + t * (samples[i + 1].s - samples[i].s))
                passes.append(samples[j].s + u * (samples[j + 1].s - samples[j].s))
            }
        }
        guard !passes.isEmpty else { return nil }
        passes.sort()
        // Cuts midway between neighbouring passes that lie apart (two passes of one crossing are far apart along it).
        var cuts: [CGFloat] = []
        for k in 1..<passes.count where passes[k] - passes[k - 1] > 2 * width { cuts.append((passes[k] + passes[k - 1]) / 2) }
        // Round a loop, also between its last pass and its first (across its start).
        var wrap: CGFloat?
        if closed, let first = passes.first, let last = passes.last, first + total - last > 2 * width {
            let c = (last + first + total) / 2
            wrap = c >= total ? c - total : c
        }
        guard closed ? cuts.count + (wrap == nil ? 0 : 1) >= 2 : !cuts.isEmpty else { return nil }
        // A distance along the path → (curve, t).
        func at(_ d: CGFloat) -> (Int, CGFloat) {
            guard let k = samples.firstIndex(where: { $0.s >= d }), k > 0 else { return (0, 0) }
            let a = samples[k - 1], b = samples[k]
            let f = b.s > a.s ? (d - a.s) / (b.s - a.s) : 0
            let ta = a.c == b.c ? a.t : 0
            return (b.c, ta + (b.t - ta) * f)
        }
        // The cubics between two distances along the path (d0 < d1).
        func span(_ d0: CGFloat, _ d1: CGFloat) -> [Cubic] {
            let (c0, t0) = d0 <= 0 ? (0, CGFloat(0)) : at(d0), (c1, t1) = d1 >= total ? (curves.count - 1, CGFloat(1)) : at(d1)
            var out: [Cubic] = []
            guard c0 <= c1 else { return out }
            for c in c0...c1 {
                let from = c == c0 ? t0 : 0, to = c == c1 ? t1 : 1
                if to - from > 1e-6 { out.append(part(curves[c], from, to)) }
            }
            return out
        }
        var spans: [[Cubic]] = []
        if closed {
            // Cut points round the loop; each part runs from one to the next, the one across the start last.
            let points = (cuts + (wrap.map { [$0] } ?? [])).sorted()
            for k in 0..<(points.count - 1) { spans.append(span(points[k], points[k + 1])) }
            spans.append(span(points[points.count - 1], total) + span(0, points[0]))
        } else {
            let marks = [CGFloat(0)] + cuts + [total]
            for k in 1..<marks.count { spans.append(span(marks[k - 1], marks[k])) }
        }
        var parts: [String] = []
        for pieces in spans {
            guard let first = pieces.first else { continue }
            func n(_ v: CGFloat) -> String { String(format: "%.3f", Double(v)) }
            var d = "M \(n(first.p0.x)) \(n(first.p0.y))"
            for p in pieces { d += " C \(n(p.p1.x)) \(n(p.p1.y)) \(n(p.p2.x)) \(n(p.p2.y)) \(n(p.p3.x)) \(n(p.p3.y))" }
            parts.append(d)
        }
        return parts.count >= 2 ? parts : nil
    }

    /// An element's text with its `d` attribute set to `d`.
    private static func withD(_ element: [UInt8], _ d: String) -> [UInt8] {
        let text = String(decoding: element, as: UTF8.self)
        let ns = text as NSString
        guard let m = dAttribute.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return element }
        return Array(ns.replacingCharacters(in: m.range, with: " d=\"\(d)\"").utf8)
    }
    private static let dAttribute = try! NSRegularExpression(pattern: #"\sd\s*=\s*(?:"[^"]*"|'[^']*')"#)

    /// A piece's identity: its layer's, with its number mixed into the last bytes.
    static func id(_ layer: UUID, _ n: Int) -> UUID {
        var u = layer.uuid
        u.13 ^= 0x5A
        u.14 ^= UInt8((n >> 8) & 0xFF)
        u.15 ^= UInt8(n & 0xFF)
        return UUID(uuid: u)
    }

    /// The group as Crossings sees it: when its crossings fuse, each glass SVG image layer of two or more drawn
    /// elements replaced by its pieces.
    static func expanded(_ g: GroupModel) -> GroupModel {
        guard g.crossings.fuses, g.layers.contains(where: { $0.kind == .image && $0.glass && Rasterizer.isSVG($0.path) }) else { return g }
        var out = g
        out.layers = g.layers.flatMap { l -> [LayerModel] in
            guard l.kind == .image, l.glass, Rasterizer.isSVG(l.path), let files = pieces(of: l.path) else { return [l] }
            return files.enumerated().map { n, file in
                var p = l
                p.id = id(l.id, n)
                p.path = file
                p.name = "\(l.name) \(n + 1)"
                return p
            }
        }
        return out
    }
}
