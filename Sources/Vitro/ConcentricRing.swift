import SwiftUI

/// Which of a ring's edges Fit to Grid puts on the target (kept in the preferences), named as strokes are aligned.
enum RingEdge: String, CaseIterable {
    case inside, center, outside
    static let defaultsKey = "ringFitEdge"
    var title: String {
        L { switch self {
        case .inside: "Inside (Outer Edge on the Line)"
        case .center: "Center (Middle on the Line)"
        case .outside: "Outside (Inner Edge on the Line)"
        } }
    }
    static var current: RingEdge { RingEdge(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .inside }
}

/// A concentric ring layer's settings: a band following the icon's own edge, `distance` in from it, `thickness` wide
/// (points of the 1024 pt artwork).
struct RingSpec: Codable, Equatable, Hashable {
    enum Outline: String, Codable, CaseIterable {
        case roundedSquare, circle
        var title: String { L(self == .roundedSquare ? "Rounded Square" : "Circle") }
    }
    enum Corners: String, Codable, CaseIterable {
        case concentric, equalGap
        var title: String { L(self == .concentric ? "Concentric" : "Equal Gap") }
    }
    var outline = Outline.roundedSquare
    var corners = Corners.concentric
    var distance = 64.0    // from the icon's edge to the ring's outer edge (negative: outside it)
    var thickness = 48.0
    /// The least corner radius (rounded square): further in than the corner radius less this, Concentric's corner
    /// would be smaller (square at the 512 and 256 grid squares); it stays this round instead. nil: none (Apple's).
    var minCorner: Double?

    init(outline: Outline = .roundedSquare) { self.outline = outline }
}

/// The geometry of a concentric ring (Vitro's own layer kind; Icon Composer sees the SVG it is saved as).
///
/// The icon's edge is the renderer's: on iOS and macOS a continuous ("squircle") rounded rectangle over the 1024 pt
/// artwork with corner radius 266.24 (IconRendering's `defaultChicletCornerRadius`; SwiftUI's continuous rounded
/// rectangle of that radius matches ictool's icon outline to 0.11 levels, antialiasing), on watchOS the 1088 pt circle
/// of the watch canvas around it.
///
/// Concentric corners, Apple's way (SwiftUI's `ConcentricRectangle`, measured: the same continuous corner with the
/// outer radius less the inset, 0.05–0.08 levels off): a continuous corner of radius r leaves the straight edge 1.525 r
/// from the corner, so an inner edge inset by d starts its curve 0.525 d nearer the corner than the outer one does, and
/// the gap between them varies by about 1.6 % of d around the corner. Equal Gap is the exact parallel curve instead:
/// the same gap everywhere, the curve starting where the outer one's does. It holds while the inset is less than the
/// corner's tightest radius of curvature, 0.931 r (248 pt): further in, Concentric's corner is used.
enum ConcentricRing {
    static let cornerRadius = 266.24
    static let artwork = 1024.0
    static let watchDiameter = 1088.0
    static let tightest = 0.931   // of the corner radius: the continuous corner's smallest radius of curvature

    /// The ring layer's page: the icon's outline box, centred on the canvas.
    static func size(_ outline: RingSpec.Outline) -> CGSize {
        let s = outline == .circle ? watchDiameter : artwork
        return CGSize(width: s, height: s)
    }

    /// The ring in `rect` (the page drawn at any size): its outer and inner edges, to be filled even-odd.
    static func path(_ spec: RingSpec, in rect: CGRect) -> CGPath {
        let k = rect.width / size(spec.outline).width
        let outer = spec.distance * k
        let inner = (spec.distance + max(0, spec.thickness)) * k
        let p = CGMutablePath()
        if let e = edge(spec, inset: outer, in: rect, k: k) { p.addPath(e) }
        if let e = edge(spec, inset: inner, in: rect, k: k) { p.addPath(e) }
        return p
    }

    /// The icon's edge moved `inset` in (out when negative; nil once nothing is left).
    static func edge(_ spec: RingSpec, inset e: CGFloat, in rect: CGRect, k: CGFloat) -> CGPath? {
        let r = rect.insetBy(dx: e, dy: e)
        guard r.width > 0.01 else { return nil }
        switch spec.outline {
        case .circle:
            return CGPath(ellipseIn: r, transform: nil)
        case .roundedSquare:
            let radius = cornerRadius * k, least = max(0, spec.minCorner ?? 0) * k
            if radius - e < least { return continuous(r, min(least, r.width / 2)) }
            if spec.corners == .equalGap, e > 0, e < tightest * radius - 0.5 * k {
                return offset(continuous(rect, radius), by: e, towards: CGPoint(x: rect.midX, y: rect.midY))
            }
            return continuous(r, max(0, radius - e))
        }
    }

    /// Arrange ▸ Fit to Grid for a ring: the ring moved in or out (not scaled) so the chosen edge lies on one of the
    /// grid's squares (a rounded square ring, concentric with the icon's edge) or circles (a circle ring); its
    /// thickness stays. `inside`: its outer edge on the target, `center`: its middle, `outside`: its inner edge.
    static func fitted(_ spec: RingSpec, to target: GridTarget, edge: RingEdge) -> RingSpec {
        var s = spec
        s.outline = target.isCircle ? .circle : .roundedSquare
        let at = (size(s.outline).width - target.size) / 2   // the target's inset from the outline
        switch edge {
        case .inside: s.distance = at
        case .center: s.distance = at - s.thickness / 2
        case .outside: s.distance = at - s.thickness
        }
        return s
    }

    static func continuous(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
        RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
    }

    /// A convex closed path moved `d` towards `centre` along its normals: lines moved as they are, each cubic split in
    /// eight and each piece's control polygon offset (Tiller–Hanson), which on pieces this short stays within a
    /// thousandth of a point of the true parallel curve.
    static func offset(_ path: CGPath, by d: CGFloat, towards centre: CGPoint) -> CGPath {
        func sub(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
        func add(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
        func mul(_ a: CGPoint, _ s: CGFloat) -> CGPoint { CGPoint(x: a.x * s, y: a.y * s) }
        func lerp(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint { add(a, mul(sub(b, a), t)) }
        // The inward normal of a direction: whichever of its two perpendiculars points at the centre from `at`.
        func inward(_ dir: CGPoint, at: CGPoint) -> CGPoint {
            let l = hypot(dir.x, dir.y)
            guard l > 1e-12 else { return .zero }
            var n = CGPoint(x: -dir.y / l, y: dir.x / l)
            let c = sub(centre, at)
            if n.x * c.x + n.y * c.y < 0 { n = mul(n, -1) }
            return n
        }
        func intersect(_ p: CGPoint, _ r: CGPoint, _ q: CGPoint, _ s: CGPoint) -> CGPoint? {
            let cross = r.x * s.y - r.y * s.x
            guard abs(cross) > 1e-12 else { return nil }
            let qp = sub(q, p), t = (qp.x * s.y - qp.y * s.x) / cross
            return add(p, mul(r, t))
        }
        typealias Piece = [CGPoint]   // a cubic's four points
        var contours: [[Piece]] = [], cur = CGPoint.zero
        func cubic(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint) {
            // Each edge of the control polygon moved in by d; the new control points where they meet.
            let a = sub(p1, p0), b = sub(p2, p1), c = sub(p3, p2)
            let na = inward(a.x == 0 && a.y == 0 ? b : a, at: p0), nb = inward(b.x == 0 && b.y == 0 ? sub(p3, p0) : b, at: p1)
            let nc = inward(c.x == 0 && c.y == 0 ? b : c, at: p3)
            let q0 = add(p0, mul(na, d)), q3 = add(p3, mul(nc, d))
            let q1 = intersect(q0, a, add(p1, mul(nb, d)), b) ?? add(p1, mul(na, d))
            let q2 = intersect(add(p2, mul(nb, d)), b, q3, c) ?? add(p2, mul(nc, d))
            contours[contours.count - 1].append([q0, q1, q2, q3])
        }
        path.applyWithBlock { e in
            let pts = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint:
                cur = pts[0]
                contours.append([])
            case .addLineToPoint:
                let n = inward(sub(pts[0], cur), at: cur)
                let q0 = add(cur, mul(n, d)), q3 = add(pts[0], mul(n, d))
                contours[contours.count - 1].append([q0, lerp(q0, q3, 1.0 / 3), lerp(q0, q3, 2.0 / 3), q3])
                cur = pts[0]
            case .addQuadCurveToPoint:
                cubic(cur, lerp(cur, pts[0], 2.0 / 3), lerp(pts[1], pts[0], 2.0 / 3), pts[1])
                cur = pts[1]
            case .addCurveToPoint:
                var p0 = cur, p1 = pts[0], p2 = pts[1]
                let p3 = pts[2], pieces = 8
                for i in 0..<pieces {
                    // de Casteljau: split off the next 1/(pieces − i) of what is left.
                    let t = 1 / CGFloat(pieces - i)
                    let a = lerp(p0, p1, t), b = lerp(p1, p2, t), c = lerp(p2, p3, t)
                    let ab = lerp(a, b, t), bc = lerp(b, c, t), m = lerp(ab, bc, t)
                    cubic(p0, a, ab, m)
                    p0 = m; p1 = bc; p2 = c
                }
                cur = p3
            default:
                break
            }
        }

        // The edge has small kinks (the continuous corner's curves meet at 2.45°), where the pieces moved in cross each
        // other: each pair is cut back to where they cross (the parallel curve's corner), not joined by a line, which
        // left a loop reaching up to d·tan(1.2°) nearer the edge.
        func at(_ q: Piece, _ t: CGFloat) -> CGPoint {
            let u = 1 - t
            return CGPoint(x: u*u*u*q[0].x + 3*u*u*t*q[1].x + 3*u*t*t*q[2].x + t*t*t*q[3].x,
                           y: u*u*u*q[0].y + 3*u*u*t*q[1].y + 3*u*t*t*q[2].y + t*t*t*q[3].y)
        }
        func split(_ q: Piece, _ t: CGFloat) -> (Piece, Piece) {
            let a = lerp(q[0], q[1], t), b = lerp(q[1], q[2], t), c = lerp(q[2], q[3], t)
            let ab = lerp(a, b, t), bc = lerp(b, c, t), m = lerp(ab, bc, t)
            return ([q[0], a, ab, m], [m, bc, c, q[3]])
        }
        // Where piece a (its end) crosses piece b (its start), as parameters on each; nil when they do not.
        func crossing(_ a: Piece, _ b: Piece) -> (CGFloat, CGFloat)? {
            let n = 64
            let pa = (0...n).map { at(a, CGFloat($0) / CGFloat(n)) }, pb = (0...n).map { at(b, CGFloat($0) / CGFloat(n)) }
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in 0..<n {
                    let p = pa[i], r = sub(pa[i + 1], p), q = pb[j], s2 = sub(pb[j + 1], q)
                    let cross = r.x * s2.y - r.y * s2.x
                    guard abs(cross) > 1e-12 else { continue }
                    let qp = sub(q, p)
                    let t = (qp.x * s2.y - qp.y * s2.x) / cross, u = (qp.x * r.y - qp.y * r.x) / cross
                    if t >= 0, t <= 1, u >= 0, u <= 1 { return ((CGFloat(i) + t) / CGFloat(n), (CGFloat(j) + u) / CGFloat(n)) }
                }
            }
            return nil
        }
        let out = CGMutablePath()
        for var pieces in contours where !pieces.isEmpty {
            let m = pieces.count
            for k in 0..<m {
                let next = (k + 1) % m
                let end = pieces[k][3], start = pieces[next][0]
                guard hypot(end.x - start.x, end.y - start.y) > 1e-6, let (ta, tb) = crossing(pieces[k], pieces[next]) else { continue }
                pieces[k] = split(pieces[k], ta).0
                pieces[next] = split(pieces[next], tb).1
            }
            out.move(to: pieces[0][0])
            for q in pieces {
                let last = out.currentPoint
                if hypot(last.x - q[0].x, last.y - q[0].y) > 1e-6 { out.addLine(to: q[0]) }
                out.addCurve(to: q[3], control1: q[1], control2: q[2])
            }
            out.closeSubpath()
        }
        return out
    }

    /// The ring's SVG body (white, even-odd) on its page.
    static func svgBody(_ spec: RingSpec) -> String {
        let s = size(spec.outline)
        // y down, as the page is drawn: the path is symmetric, so no flip is needed.
        let p = path(spec, in: CGRect(origin: .zero, size: s))
        return "  <path d=\"\(PathData.string(p))\" fill=\"#FFFFFF\" fill-rule=\"evenodd\"/>\n"
    }
}
