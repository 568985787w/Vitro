import AppKit
import SwiftUI

// Basic shapes (2026-12-07, round three). A shape layer was a rounded rectangle; it can now be an ellipse, a regular
// polygon, a star or a superellipse as well, each filling the layer's frame (a polygon or star is stretched from its
// regular form to the frame, as Figma's and Sketch's are; Insert makes the frame its regular proportions). The
// rectangle's corners can be continuous (Apple's, as SwiftUI's `.continuous` draws them); a polygon's and a star's
// corners are rounded by the same Corner value, each as far as its two edges allow. Like a rounded rectangle, every
// shape is saved as an SVG of its outline, with the shape kept under Vitro's own "vitro" key so it opens as a shape
// again.

/// What a shape layer draws; nil on the layer = a rounded rectangle (scenes and icons from before still open).
struct ShapeSpec: Codable, Equatable, Hashable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case rectangle, ellipse, polygon, star, superellipse
        var id: Self { self }
        var title: String {
            L { switch self {
            case .rectangle: "Rectangle"
            case .ellipse: "Ellipse"
            case .polygon: "Polygon"
            case .star: "Star"
            case .superellipse: "Superellipse"
            } }
        }
        var symbol: String {
            switch self {
            case .rectangle: "rectangle"
            case .ellipse: "oval"
            case .polygon: "hexagon"
            case .star: "star"
            case .superellipse: "app"
            }
        }
        /// Whether the Corner value rounds it.
        var hasCorners: Bool { self == .rectangle || self == .polygon || self == .star }
    }

    var kind: Kind = .rectangle
    var continuous: Bool?   // rectangle: Apple's continuous corners; nil = circular
    var sides: Int?         // polygon: its sides (6); star: its points (5)
    var inner: Double?      // star: the inner corners' distance from the centre, of the outer ones' (0.5)
    var exponent: Double?   // superellipse: |x|ⁿ + |y|ⁿ = 1 (5); 2 is an ellipse, higher is squarer

    static let sideRange = 3...60
    static let innerRange = 0.05...0.95
    static let exponentRange = 2.0...20.0

    var sideCount: Int { min(max(sides ?? (kind == .star ? 5 : 6), Self.sideRange.lowerBound), Self.sideRange.upperBound) }
    var innerRatio: Double { min(max(inner ?? 0.5, Self.innerRange.lowerBound), Self.innerRange.upperBound) }
    var power: Double { min(max(exponent ?? 5, Self.exponentRange.lowerBound), Self.exponentRange.upperBound) }
}

extension LayerModel {
    // The shape's parts as fields of the layer, for the inspector's bindings (several layers selected edit each one).
    var shapeKind: ShapeSpec.Kind {
        get { shape?.kind ?? .rectangle }
        set { var s = shape ?? ShapeSpec(); s.kind = newValue; shape = s.kind == .rectangle && s.continuous == nil ? nil : s }
    }
    var shapeContinuous: Bool {
        get { shape?.continuous ?? false }
        set { var s = shape ?? ShapeSpec(); s.continuous = newValue ? true : nil; shape = s.kind == .rectangle && s.continuous == nil ? nil : s }
    }
    var shapeSides: Double {
        get { Double(shape?.sideCount ?? 6) }
        set { var s = shape ?? ShapeSpec(); s.sides = Int(newValue.rounded()); shape = s }
    }
    var shapeInner: Double {
        get { shape?.innerRatio ?? 0.5 }
        set { var s = shape ?? ShapeSpec(); s.inner = newValue; shape = s }
    }
    var shapeExponent: Double {
        get { shape?.power ?? 5 }
        set { var s = shape ?? ShapeSpec(); s.exponent = newValue; shape = s }
    }
}

enum Shapes {
    /// A shape layer's outline filling `rect`, its corners rounded by `radius` (in `rect`'s units).
    static func path(_ spec: ShapeSpec?, in rect: CGRect, radius: Double) -> CGPath {
        let s = spec ?? ShapeSpec()
        guard rect.width > 0, rect.height > 0 else { return CGPath(rect: rect, transform: nil) }
        switch s.kind {
        case .rectangle:
            let r = min(max(radius, 0), min(rect.width, rect.height) / 2)
            if s.continuous == true, r > 0 {
                return RoundedRectangle(cornerRadius: r, style: .continuous).path(in: rect).cgPath
            }
            return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
        case .ellipse:
            return CGPath(ellipseIn: rect, transform: nil)
        case .polygon:
            return rounded(fitted(polygon(s.sideCount), in: rect), radius: radius)
        case .star:
            return rounded(fitted(star(s.sideCount, inner: s.innerRatio), in: rect), radius: radius)
        case .superellipse:
            return superellipse(in: rect, power: s.power)
        }
    }

    /// The width over height a shape has in its regular form (a pentagon is a little wider than tall), for Insert.
    static func regularAspect(_ spec: ShapeSpec) -> Double {
        let points: [CGPoint]
        switch spec.kind {
        case .polygon: points = polygon(spec.sideCount)
        case .star: points = star(spec.sideCount, inner: spec.innerRatio)
        default: return 1
        }
        let box = bounds(points)
        return box.height > 0 ? box.width / box.height : 1
    }

    // MARK: Outlines

    /// A regular polygon's corners on the unit circle, the first at the top (y down), clockwise.
    static func polygon(_ n: Int) -> [CGPoint] {
        (0..<n).map { k in
            let a = -Double.pi / 2 + 2 * Double.pi * Double(k) / Double(n)
            return CGPoint(x: cos(a), y: sin(a))
        }
    }

    /// A star's corners, outer (radius 1, the first at the top) and inner (radius `inner`) in turn.
    static func star(_ n: Int, inner: Double) -> [CGPoint] {
        (0..<(2 * n)).map { k in
            let a = -Double.pi / 2 + Double.pi * Double(k) / Double(n), r = k % 2 == 0 ? 1 : inner
            return CGPoint(x: r * cos(a), y: r * sin(a))
        }
    }

    private static func bounds(_ points: [CGPoint]) -> CGRect {
        let xs = points.map(\.x), ys = points.map(\.y)
        guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return .null }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// The points stretched so their bounds fill `rect`.
    static func fitted(_ points: [CGPoint], in rect: CGRect) -> [CGPoint] {
        let box = bounds(points)
        let kx = box.width > 0 ? rect.width / box.width : 1, ky = box.height > 0 ? rect.height / box.height : 1
        return points.map { CGPoint(x: rect.minX + ($0.x - box.minX) * kx, y: rect.minY + ($0.y - box.minY) * ky) }
    }

    /// A closed polygon through `points`, each corner rounded by an arc of `radius`, or less where the arc would need
    /// more than half of either edge beside it.
    static func rounded(_ points: [CGPoint], radius: Double) -> CGPath {
        let p = CGMutablePath()
        let n = points.count
        guard n >= 3 else { return p }
        guard radius > 0 else {
            p.addLines(between: points)
            p.closeSubpath()
            return p
        }
        func length(_ v: CGPoint) -> Double { (v.x * v.x + v.y * v.y).squareRoot() }
        let last = points[n - 1], first = points[0]
        p.move(to: CGPoint(x: (last.x + first.x) / 2, y: (last.y + first.y) / 2))
        for i in 0..<n {
            let a = points[(i + n - 1) % n], v = points[i], b = points[(i + 1) % n]
            let u = CGPoint(x: a.x - v.x, y: a.y - v.y), w = CGPoint(x: b.x - v.x, y: b.y - v.y)
            let lu = length(u), lw = length(w)
            guard lu > 1e-9, lw > 1e-9 else { continue }
            let cosine = min(max((u.x * w.x + u.y * w.y) / (lu * lw), -1), 1)
            let angle = acos(cosine)   // between the two edges
            // The arc touches each edge `r / tan(angle / 2)` from the corner: at most half of the shorter edge.
            let most = min(lu, lw) / 2 * tan(angle / 2)
            let r = min(radius, most)
            if r > 1e-6, angle < Double.pi - 1e-6 {
                p.addArc(tangent1End: v, tangent2End: b, radius: r)
            } else {
                p.addLine(to: v)
            }
        }
        p.closeSubpath()
        return p
    }

    /// |x/a|ⁿ + |y/b|ⁿ = 1 filling `rect`: points spaced evenly along it, joined by Catmull-Rom curves.
    static func superellipse(in rect: CGRect, power n: Double) -> CGPath {
        let a = rect.width / 2, b = rect.height / 2, cx = rect.midX, cy = rect.midY
        func point(_ t: Double) -> CGPoint {
            let c = cos(t), s = sin(t)
            return CGPoint(x: cx + a * (c < 0 ? -1 : 1) * pow(abs(c), 2 / n), y: cy + b * (s < 0 ? -1 : 1) * pow(abs(s), 2 / n))
        }
        // Dense samples, then 128 points at equal steps along the curve (the angle crowds them near the axes).
        let dense = (0..<4096).map { point(2 * Double.pi * Double($0) / 4096) }
        var along = [0.0]
        for i in 1...dense.count {
            let p = dense[i - 1], q = dense[i % dense.count]
            along.append(along[i - 1] + ((q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y)).squareRoot())
        }
        let total = along.last!, count = 128
        var points: [CGPoint] = []
        var j = 0
        for k in 0..<count {
            let target = total * Double(k) / Double(count)
            while j + 1 < along.count - 1, along[j + 1] < target { j += 1 }
            let span = along[j + 1] - along[j], f = span > 0 ? (target - along[j]) / span : 0
            let p = dense[j], q = dense[(j + 1) % dense.count]
            points.append(CGPoint(x: p.x + (q.x - p.x) * f, y: p.y + (q.y - p.y) * f))
        }
        let path = CGMutablePath()
        path.move(to: points[0])
        for i in 0..<count {
            let p0 = points[(i + count - 1) % count], p1 = points[i], p2 = points[(i + 1) % count], p3 = points[(i + 2) % count]
            path.addCurve(to: p2,
                          control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                          control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
        }
        path.closeSubpath()
        return path
    }
}

extension Shapes {
    /// A shape's frame, `side` points along its longer side, in its regular proportions (to whole points).
    static func regularSize(_ spec: ShapeSpec, _ side: Double) -> CGSize {
        let aspect = regularAspect(spec)
        return aspect > 1 ? CGSize(width: side, height: max(1, (side / aspect).rounded()))
            : aspect < 1 ? CGSize(width: max(1, (side * aspect).rounded()), height: side) : CGSize(width: side, height: side)
    }
}

extension SceneDocument {
    /// The layers Insert makes, centred on the canvas. A shape is 420 pt across, a polygon or star at its regular
    /// proportions.
    func newShape(_ kind: ShapeSpec.Kind) -> LayerModel {
        var layer = LayerModel(name: kind == .rectangle ? "Shape" : kind.title, kind: .shape, x: canvasWidth / 2, y: canvasHeight / 2,
                               width: 420, height: 420, radius: kind == .rectangle ? 120 : 0)
        if kind != .rectangle {
            let spec = ShapeSpec(kind: kind), size = Shapes.regularSize(spec, 420)
            layer.shape = spec
            layer.width = size.width
            layer.height = size.height
        }
        return layer
    }

    func newText() -> LayerModel { LayerModel(name: "Text", kind: .text, x: canvasWidth / 2, y: canvasHeight / 2) }

    /// A concentric ring along the icon's edge, the watch's circle or the rounded square.
    func newRing(circle: Bool) -> LayerModel {
        var layer = LayerModel(name: "Concentric Ring", kind: .ring, x: canvasWidth / 2, y: canvasHeight / 2)
        layer.ring = RingSpec(outline: circle ? .circle : .roundedSquare)
        let size = layer.contentSize
        layer.width = size.width
        layer.height = size.height
        return layer
    }

    /// A blueprint grid (BlueprintGrid.swift) on the icon's edge.
    func newGrid(circle: Bool) -> LayerModel {
        var layer = LayerModel(name: "Blueprint Grid", kind: .grid, x: canvasWidth / 2, y: canvasHeight / 2)
        layer.grid = BlueprintGridSpec(outline: circle ? .circle : .roundedSquare)
        layer.glass = false
        let size = layer.contentSize
        layer.width = size.width
        layer.height = size.height
        return layer
    }
}

extension Store {
    /// Insert ▸ a shape.
    func addShape(_ kind: ShapeSpec.Kind = .rectangle) {
        let layer = document.newShape(kind)
        insert(layer, groupName: layer.name)
    }
}

/// A shape layer's own rows after its size: which shape, and what that shape takes (corners, sides, points, inner
/// radius, exponent).
struct ShapeRows: View {
    let l: LayerModel
    let b: LayerBinder
    var mixed = MixedValues()

    var body: some View {
        let kind = l.shapeKind
        Keyed(kind.rawValue) {
            PropertyRow("Shape", InspectorIcon(name: kind.symbol)) {
                Picker("", selection: b(\.shapeKind, kind)) {
                    ForEach(ShapeSpec.Kind.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden().fixedSize()
                .mixedMenu(mixed("shapeKind"))
            }
        }.equatable()
        if !mixed("shapeKind") {
            if kind.hasCorners {
                Keyed(l.radius) {
                    PropertyRow("Corner", InspectorIcon(name: "square.dashed")) {
                        NumberField(value: b(\.radius, l.radius), unit: "pt", factor: 1, range: 0...6000, step: 1)
                    }
                }.equatable().environment(\.mixedValue, mixed("radius"))
            }
            if kind == .rectangle {
                Keyed(l.shapeContinuous) {
                    PropertyRow("Continuous Corners", InspectorIcon(name: "app")) {
                        RowSwitch(isOn: b(\.shapeContinuous, l.shapeContinuous))
                            .environment(\.mixedValue, mixed("shapeContinuous"))
                    }
                }.equatable()
            }
            if kind == .polygon || kind == .star {
                Keyed(l.shapeSides) {
                    PropertyRow(kind == .star ? "Points" : "Sides", InspectorIcon(name: kind.symbol)) {
                        NumberField(value: b(\.shapeSides, l.shapeSides), unit: "", factor: 1,
                                    range: Double(ShapeSpec.sideRange.lowerBound)...Double(ShapeSpec.sideRange.upperBound), step: 1, digits: 0)
                            .environment(\.mixedValue, mixed("shapeSides"))
                    }
                }.equatable()
            }
            if kind == .star {
                Keyed(l.shapeInner) {
                    PropertyRow("Inner Radius", InspectorIcon(name: "star.leadinghalf.filled")) {
                        NumberField(value: b(\.shapeInner, l.shapeInner), range: ShapeSpec.innerRange, step: 0.01)
                            .environment(\.mixedValue, mixed("shapeInner"))
                    }
                }.equatable()
            }
            if kind == .superellipse {
                Keyed(l.shapeExponent) {
                    PropertyRow("Exponent", InspectorIcon(name: "app")) {
                        NumberField(value: b(\.shapeExponent, l.shapeExponent), unit: "", factor: 1, range: ShapeSpec.exponentRange, step: 0.1)
                            .environment(\.mixedValue, mixed("shapeExponent"))
                            .help("2 is an ellipse; about 5 matches an app icon")
                    }
                }.equatable()
            }
        }
    }
}
