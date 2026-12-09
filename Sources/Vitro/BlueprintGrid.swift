import SwiftUI

/// A blueprint grid layer's settings (points of the 1024 pt artwork).
struct BlueprintGridSpec: Codable, Equatable, Hashable {
    var outline = RingSpec.Outline.roundedSquare
    /// The lines at 256, 512 and 768.
    var lineWidth = 9.4
    /// The corner cells' rim: its middle this far in from the icon's edge, `rimInsetToDiagonal` further in on the
    /// diagonal, and `rimWidth` wide, `rimThinning` thinner on the diagonal (easing in by sin⁴ 2θ, θ the direction
    /// of the edge's normal).
    var rimInset = 6.0
    var rimInsetToDiagonal = 1.6
    var rimWidth = 4.6
    var rimThinning = 1.0
    /// The 256 and 768 lines run straight until `bendStart` before the rim's middle, then turn into the rim in one
    /// cubic, meeting it tangentially `bendReach` away from the line; the cubic's handles are `lineHandle` long
    /// along the line and `rimHandle` along the rim (a late, sharp turn, as a lens bends a grid near its edge).
    var bendStart = 43.0
    var bendReach = 77.0
    var lineHandle = 34.0
    var rimHandle = 45.0

    init(outline: RingSpec.Outline = .roundedSquare) { self.outline = outline }

    // Missing keys take the defaults, so grids saved before a setting existed still open.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v(_ k: CodingKeys, _ d: Double) throws -> Double { try c.decodeIfPresent(Double.self, forKey: k) ?? d }
        let d = BlueprintGridSpec()
        outline = try c.decodeIfPresent(RingSpec.Outline.self, forKey: .outline) ?? d.outline
        lineWidth = try v(.lineWidth, d.lineWidth)
        rimInset = try v(.rimInset, d.rimInset); rimInsetToDiagonal = try v(.rimInsetToDiagonal, d.rimInsetToDiagonal)
        rimWidth = try v(.rimWidth, d.rimWidth); rimThinning = try v(.rimThinning, d.rimThinning)
        bendStart = try v(.bendStart, d.bendStart); bendReach = try v(.bendReach, d.bendReach)
        lineHandle = try v(.lineHandle, d.lineHandle); rimHandle = try v(.rimHandle, d.rimHandle)
    }
}

/// Vitro's blueprint grid: the structure of the construction grid drawn on Apple's developer-tool icons (Xcode,
/// Instruments, Accessibility Inspector, Create ML) — the middle cross from edge to edge, the lines at 256 and 768,
/// and four closed corner cells whose rims follow the icon's edge — with every shape made here from the icon's own
/// outline (the continuous rounded rectangle of `ConcentricRing`, or the watch circle) and these parameters; none of
/// Apple's paths are used. The defaults were fitted to how that grid looks on Xcode's icon: the top of the first
/// stroke down each of 32 columns across the top-left corner cell lies within 0.16 pt of it on average (the corner
/// cell's rim and the bend into the 256 line; measured on renders, 2026-12-05).
enum BlueprintGrid {
    /// The layer's page: the icon's outline box (1024, or the 1088 pt watch circle around the artwork).
    static func size(_ outline: RingSpec.Outline) -> CGSize { ConcentricRing.size(outline) }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [BlueprintGridSpec: CGPath] = [:]

    /// The grid in `rect` (its page drawn at any size; symmetric, so either way up), to be filled even-odd.
    static func path(_ spec: BlueprintGridSpec, in rect: CGRect) -> CGPath {
        lock.lock()
        let cached = cache[spec]
        lock.unlock()
        let base = cached ?? path(spec)
        if cached == nil {
            lock.lock(); if cache.count > 32 { cache.removeAll() }; cache[spec] = base; lock.unlock()
        }
        let k = rect.width / size(spec.outline).width
        var t = CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: rect.minX, ty: rect.minY)
        return base.copy(using: &t) ?? base
    }

    /// The grid's ink on its page (y down), one filled outline.
    static func path(_ spec: BlueprintGridSpec) -> CGPath {
        let W = size(spec.outline).width, off = (W - ConcentricRing.artwork) / 2
        let h = spec.lineWidth / 2
        var ink = CGPath(rect: CGRect(x: W / 2 - h, y: 0, width: 2 * h, height: W), transform: nil)
            .union(CGPath(rect: CGRect(x: 0, y: W / 2 - h, width: W, height: 2 * h), transform: nil))
        let (line, corner) = cornerFrame(spec, page: W, offset: off)
        // the 256 / 768 lines, between the straight ends of the corner frames
        for a in [off + 256, W - off - 256] {
            ink = ink.union(CGPath(rect: CGRect(x: a - h, y: line, width: 2 * h, height: W - 2 * line), transform: nil))
            ink = ink.union(CGPath(rect: CGRect(x: line, y: a - h, width: W - 2 * line, height: 2 * h), transform: nil))
        }
        for (fx, fy) in [(false, false), (true, false), (false, true), (true, true)] {
            let pts = corner.map { CGPoint(x: fx ? W - $0.x : $0.x, y: fy ? W - $0.y : $0.y) }
            ink = ink.union(strip(pts, halfWidths: corner.map(\.h)))
        }
        return tidy(ink)
    }

    /// The union's outline without its repeated points (it leaves one wherever two pieces' edges meet).
    static func tidy(_ p: CGPath) -> CGPath {
        let out = CGMutablePath()
        var last = CGPoint.zero
        p.applyWithBlock { e in
            let q = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: out.move(to: q[0]); last = q[0]
            case .addLineToPoint:
                if hypot(q[0].x - last.x, q[0].y - last.y) > 0.002 { out.addLine(to: q[0]); last = q[0] }
            case .addQuadCurveToPoint: out.addQuadCurve(to: q[1], control: q[0]); last = q[1]
            case .addCurveToPoint: out.addCurve(to: q[2], control1: q[0], control2: q[1]); last = q[2]
            case .closeSubpath: out.closeSubpath()
            @unknown default: break
            }
        }
        return out
    }

    /// The SVG body (white) on its page.
    static func svgBody(_ spec: BlueprintGridSpec) -> String {
        "  <path d=\"\(PathData.string(path(spec)))\" fill=\"#FFFFFF\" fill-rule=\"evenodd\"/>\n"
    }

    static func svg(_ spec: BlueprintGridSpec) -> String {
        let s = Int(size(spec.outline).width)
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(s)\" height=\"\(s)\" viewBox=\"0 0 \(s) \(s)\">\n"
            + svgBody(spec) + "</svg>\n"
    }

    struct Point { var x, y, h: CGFloat }

    /// The top-left corner cell's frame as a centre line with half-widths: up the 256 line from (256, 256), round the
    /// bend into the rim, along the rim to its mirror image across the diagonal, and back along the other 256 line;
    /// and where the lines' straight part ends (their distance from the page's edge).
    static func cornerFrame(_ spec: BlueprintGridSpec, page W: CGFloat, offset off: CGFloat) -> (CGFloat, [Point]) {
        let rim = rimLine(spec, page: W)
        let A = off + 256
        // where the rim's middle crosses the line x = A (its top half: y < x), and the bend's start above it
        let top = rim.indices.filter { rim[$0].y < rim[$0].x }
        guard let jA = top.min(by: { abs(rim[$0].x - A) < abs(rim[$1].x - A) }),
              let jT = top.min(by: { abs(rim[$0].x - (A - spec.bendReach)) < abs(rim[$1].x - (A - spec.bendReach)) })
        else { return (0, []) }
        let y0 = rim[jA].y + spec.bendStart
        let T = rim[jT]
        var tx = rim[min(jT + 1, rim.count - 1)].x - rim[max(jT - 1, 0)].x
        var ty = rim[min(jT + 1, rim.count - 1)].y - rim[max(jT - 1, 0)].y
        let L = max(hypot(tx, ty), 1e-9); tx /= L; ty /= L
        if tx < 0 { tx = -tx; ty = -ty }
        let p0 = CGPoint(x: A, y: y0), p1 = CGPoint(x: A, y: y0 - spec.lineHandle)
        let p2 = CGPoint(x: T.x + tx * spec.rimHandle, y: T.y + ty * spec.rimHandle), p3 = CGPoint(x: T.x, y: T.y)
        let h = spec.lineWidth / 2
        var half: [Point] = []
        let n = max(2, Int((A - y0) / 2))
        for i in 0..<n { half.append(Point(x: A, y: A - (A - y0) * CGFloat(i) / CGFloat(n), h: h)) }
        let steps = 120
        for i in 0...steps {
            let s = CGFloat(i) / CGFloat(steps), u = 1 - s
            let a = u * u * u, b = 3 * u * u * s, c = 3 * u * s * s, d = s * s * s
            let e = s * s * (3 - 2 * s)
            half.append(Point(x: a * p0.x + b * p1.x + c * p2.x + d * p3.x, y: a * p0.y + b * p1.y + c * p2.y + d * p3.y,
                              h: h + (T.h - h) * e))
        }
        // the rim from T round the corner to its mirror image (the rim runs from the left side, y > x, to the top)
        let jM = rim.indices.filter { rim[$0].y > rim[$0].x }
            .min(by: { abs(rim[$0].y - T.x) < abs(rim[$1].y - T.x) }) ?? 0
        var pts = half
        if jT - 1 > jM + 1 { pts += rim[(jM + 1)...(jT - 1)].reversed() }
        pts += half.reversed().map { Point(x: $0.y, y: $0.x, h: $0.h) }
        return (y0, pts)
    }

    /// The rim's middle round the top-left corner, from the left side's middle to the top's, with half-widths.
    static func rimLine(_ spec: BlueprintGridSpec, page W: CGFloat) -> [Point] {
        let edge = quarterOutline(spec.outline, page: W)
        var out: [Point] = []
        for i in edge.indices {
            let a = edge[max(i - 1, 0)], b = edge[min(i + 1, edge.count - 1)]
            let L = max(hypot(b.x - a.x, b.y - a.y), 1e-9)
            let nx = -(b.y - a.y) / L, ny = (b.x - a.x) / L          // inward: the curve runs up the left side, then right
            let s = sin(2 * atan2(ny, nx)), s4 = s * s * s * s
            let d = spec.rimInset + spec.rimInsetToDiagonal * s4
            out.append(Point(x: edge[i].x + nx * d, y: edge[i].y + ny * d, h: (spec.rimWidth - spec.rimThinning * s4) / 2))
        }
        return out
    }

    /// The icon's edge round the top-left corner, from the left side's middle up and round to the top's middle, every
    /// quarter point.
    static func quarterOutline(_ outline: RingSpec.Outline, page W: CGFloat) -> [CGPoint] {
        let c = W / 2
        var raw: [CGPoint] = []
        switch outline {
        case .circle:
            let n = 4000
            for i in 0...n {
                let a = CGFloat.pi / 2 * CGFloat(i) / CGFloat(n)
                raw.append(CGPoint(x: c - c * cos(a), y: c - c * sin(a)))
            }
        case .roundedSquare:
            let p = ConcentricRing.continuous(CGRect(x: 0, y: 0, width: W, height: W), ConcentricRing.cornerRadius)
                .flattened(threshold: 0.002)
            p.applyWithBlock { e in
                if e.pointee.type == .moveToPoint || e.pointee.type == .addLineToPoint { raw.append(e.pointee.points[0]) }
            }
            raw = raw.filter { $0.x <= c + 1e-6 && $0.y <= c + 1e-6 }
            raw.sort { atan2(c - $0.y, c - $0.x) < atan2(c - $1.y, c - $1.x) }
            raw.insert(CGPoint(x: 0, y: c), at: 0); raw.append(CGPoint(x: c, y: 0))
        }
        // resample by arc length
        var out = [raw[0]], carry: CGFloat = 0
        let step: CGFloat = 0.25
        for i in 1..<raw.count {
            let a = raw[i - 1], b = raw[i], L = hypot(b.x - a.x, b.y - a.y)
            var t = step - carry
            while t <= L { out.append(CGPoint(x: a.x + (b.x - a.x) * t / L, y: a.y + (b.y - a.y) * t / L)); t += step }
            carry = L - (t - step)
        }
        return out
    }

    /// A band of varying width round a centre line: both sides offset along the normals, simplified.
    static func strip(_ pts: [CGPoint], halfWidths h: [CGFloat]) -> CGPath {
        var left: [CGPoint] = [], right: [CGPoint] = []
        for i in pts.indices {
            let a = pts[max(i - 1, 0)], b = pts[min(i + 1, pts.count - 1)]
            let L = max(hypot(b.x - a.x, b.y - a.y), 1e-9)
            let nx = -(b.y - a.y) / L, ny = (b.x - a.x) / L
            left.append(CGPoint(x: pts[i].x + nx * h[i], y: pts[i].y + ny * h[i]))
            right.append(CGPoint(x: pts[i].x - nx * h[i], y: pts[i].y - ny * h[i]))
        }
        let ring = simplify(left, 0.03) + simplify(right, 0.03).reversed()
        let p = CGMutablePath()
        p.addLines(between: ring); p.closeSubpath()
        return p
    }

    /// Douglas–Peucker on an open polyline.
    static func simplify(_ p: [CGPoint], _ eps: CGFloat) -> [CGPoint] {
        guard p.count > 2 else { return p }
        var keep = [Bool](repeating: false, count: p.count)
        keep[0] = true; keep[p.count - 1] = true
        var stack = [(0, p.count - 1)]
        while let (a, b) = stack.popLast() {
            guard b > a + 1 else { continue }
            let dx = p[b].x - p[a].x, dy = p[b].y - p[a].y, L = max(hypot(dx, dy), 1e-9)
            var best: CGFloat = 0, bi = -1
            for i in (a + 1)..<b {
                let d = abs(dx * (p[i].y - p[a].y) - dy * (p[i].x - p[a].x)) / L
                if d > best { best = d; bi = i }
            }
            if best > eps { keep[bi] = true; stack += [(a, bi), (bi, b)] }
        }
        return p.indices.filter { keep[$0] }.map { p[$0] }
    }
}
