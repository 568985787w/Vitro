import AppKit

// Vector layers: SVG paths imported one layer per element, so overlaps between them can be found and styled
// (see Crossings.swift). The parser covers what drawing apps write for plain artwork: path, rect, circle, ellipse,
// line, polyline, polygon, nested g with transforms, and fill / stroke / opacity from attributes or style="".
// Not supported (skipped and reported): text, use, images, gradients (drawn as their first stop or grey),
// filters, masks and clip paths.

/// A layer's vector artwork. The path is in the art's own units with its box at (0, 0, boxWidth, boxHeight);
/// the layer's width and height stretch that box.
struct VectorArt: Codable, Equatable, Hashable {
    var d: String
    var boxWidth: Double
    var boxHeight: Double
    var fill: RGBA?          // nil = not filled
    var stroke: RGBA?        // nil = not stroked
    var strokeWidth = 1.0
    var lineCap = 0          // CGLineCap: 0 butt, 1 round, 2 square
    var lineJoin = 0         // CGLineJoin: 0 miter, 1 round, 2 bevel
    var miterLimit = 4.0
    var evenOdd = false

    var cap: CGLineCap { CGLineCap(rawValue: Int32(lineCap)) ?? .butt }
    var join: CGLineJoin { CGLineJoin(rawValue: Int32(lineJoin)) ?? .miter }
    var stroked: Bool { stroke != nil && strokeWidth > 0 }

    /// The path parsed once per distinct string (the render queue and the main thread both ask).
    var path: CGPath { PathData.cached(d) }

    /// Path and stroke width for the box stretched to `size`. The stroke keeps its width under uneven stretching.
    func fitted(to size: CGSize) -> (path: CGPath, strokeWidth: Double) {
        let sx = size.width / max(boxWidth, 1e-6), sy = size.height / max(boxHeight, 1e-6)
        var t = CGAffineTransform(scaleX: sx, y: sy)
        return (path.copy(using: &t) ?? path, strokeWidth * (sx * sy).squareRoot())
    }
}

extension LayerModel {
    /// Changes a vector layer's stroke width, growing or shrinking its box so the stroke is not cut off,
    /// with the artwork staying where it is.
    mutating func setStrokeWidth(_ newWidth: Double) {
        guard var art = vector, art.boxWidth > 0, art.boxHeight > 0 else { return }
        let sx = width / art.boxWidth, sy = height / art.boxHeight
        art.strokeWidth = max(newWidth, 0) / max((sx * sy).squareRoot(), 1e-6)   // in the art's own units
        var box = art.fill != nil ? art.path.boundingBoxOfPath : .null
        if art.stroked {
            box = box.union(art.path.copy(strokingWithWidth: art.strokeWidth, lineCap: art.cap, lineJoin: art.join,
                                          miterLimit: art.miterLimit).boundingBoxOfPath)
        }
        if box.isNull { box = art.path.boundingBoxOfPath }
        box = box.insetBy(dx: -1, dy: -1)
        var shift = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        guard let moved = art.path.copy(using: &shift) else { return }
        x += (box.midX - art.boxWidth / 2) * sx * scale
        y += (box.midY - art.boxHeight / 2) * sy * scale
        art.d = PathData.string(moved)
        art.boxWidth = box.width
        art.boxHeight = box.height
        width = box.width * sx
        height = box.height * sy
        vector = art
    }
}

// MARK: - Path data

enum PathData {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: CGPath] = [:]

    static func cached(_ d: String) -> CGPath {
        lock.lock()
        if let p = cache[d] { lock.unlock(); return p }
        lock.unlock()
        let p = parse(d)
        lock.lock()
        if cache.count > 4000 { cache.removeAll() }
        cache[d] = p
        lock.unlock()
        return p
    }

    /// SVG path data (all commands, relative and absolute, arcs as cubics).
    static func parse(_ d: String) -> CGPath {
        let path = CGMutablePath()
        var scanner = Tokens(d)
        var cmd: Character = "M"
        var cur = CGPoint.zero, start = CGPoint.zero
        var lastControl: CGPoint?    // for S / T reflections
        var lastWasCubic = false, lastWasQuad = false
        var open = false
        func move(_ p: CGPoint) { path.move(to: p); cur = p; start = p; open = true }
        while let next = scanner.command(current: cmd) {
            cmd = next
            let rel = cmd.isLowercase
            let base = rel ? cur : .zero
            func pt() -> CGPoint? {
                guard let x = scanner.number(), let y = scanner.number() else { return nil }
                return CGPoint(x: base.x + x, y: base.y + y)
            }
            var cubic = false, quad = false
            switch cmd.uppercased().first! {
            case "M":
                guard let p = pt() else { return path }
                move(p)
                cmd = rel ? "l" : "L"   // further pairs are line-tos
            case "L":
                guard let p = pt() else { return path }
                if !open { move(cur) }
                path.addLine(to: p); cur = p
            case "H":
                guard let x = scanner.number() else { return path }
                if !open { move(cur) }
                cur = CGPoint(x: (rel ? cur.x : 0) + x, y: cur.y); path.addLine(to: cur)
            case "V":
                guard let y = scanner.number() else { return path }
                if !open { move(cur) }
                cur = CGPoint(x: cur.x, y: (rel ? cur.y : 0) + y); path.addLine(to: cur)
            case "C":
                guard let c1 = pt(), let c2 = pt(), let p = pt() else { return path }
                if !open { move(cur) }
                path.addCurve(to: p, control1: c1, control2: c2); lastControl = c2; cur = p; cubic = true
            case "S":
                guard let c2 = pt(), let p = pt() else { return path }
                if !open { move(cur) }
                let c1 = lastWasCubic ? CGPoint(x: 2 * cur.x - lastControl!.x, y: 2 * cur.y - lastControl!.y) : cur
                path.addCurve(to: p, control1: c1, control2: c2); lastControl = c2; cur = p; cubic = true
            case "Q":
                guard let c = pt(), let p = pt() else { return path }
                if !open { move(cur) }
                path.addQuadCurve(to: p, control: c); lastControl = c; cur = p; quad = true
            case "T":
                guard let p = pt() else { return path }
                if !open { move(cur) }
                let c = lastWasQuad ? CGPoint(x: 2 * cur.x - lastControl!.x, y: 2 * cur.y - lastControl!.y) : cur
                path.addQuadCurve(to: p, control: c); lastControl = c; cur = p; quad = true
            case "A":
                guard let rx = scanner.number(), let ry = scanner.number(), let rot = scanner.number(),
                      let large = scanner.flag(), let sweep = scanner.flag(), let p = pt() else { return path }
                if !open { move(cur) }
                addArc(path, from: cur, to: p, rx: rx, ry: ry, rotation: rot, large: large, sweep: sweep)
                cur = p
            case "Z":
                if open { path.closeSubpath() }
                cur = start; open = false
            default:
                return path
            }
            lastWasCubic = cubic; lastWasQuad = quad
        }
        return path
    }

    /// Compact absolute path data for storing a CGPath.
    static func string(_ path: CGPath) -> String {
        var out = ""
        func n(_ v: CGFloat) -> String {
            let r = (v * 1000).rounded() / 1000
            return r == r.rounded() ? String(Int(r)) : String(format: "%.3f", r).replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
        }
        func p(_ q: CGPoint) -> String { "\(n(q.x)) \(n(q.y))" }
        path.applyWithBlock { e in
            let pts = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: out += "M\(p(pts[0]))"
            case .addLineToPoint: out += "L\(p(pts[0]))"
            case .addQuadCurveToPoint: out += "Q\(p(pts[0])) \(p(pts[1]))"
            case .addCurveToPoint: out += "C\(p(pts[0])) \(p(pts[1])) \(p(pts[2]))"
            case .closeSubpath: out += "Z"
            @unknown default: break
            }
        }
        return out
    }

    /// The first and last points of each subpath that is not closed (where a stroke has its caps).
    static func openEnds(_ path: CGPath) -> [CGPoint] {
        var ends: [CGPoint] = []
        var first: CGPoint?, last = CGPoint.zero, drawn = false
        func finish() { if let f = first, drawn { ends += [f, last] }; first = nil; drawn = false }
        path.applyWithBlock { e in
            let pts = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: finish(); first = pts[0]; last = pts[0]
            case .addLineToPoint: last = pts[0]; drawn = true
            case .addQuadCurveToPoint: last = pts[1]; drawn = true
            case .addCurveToPoint: last = pts[2]; drawn = true
            case .closeSubpath: first = nil; drawn = false
            @unknown default: break
            }
        }
        finish()
        return ends
    }

    /// SVG elliptical arc as cubic Béziers (SVG 1.1 appendix F.6).
    private static func addArc(_ path: CGMutablePath, from p1: CGPoint, to p2: CGPoint, rx rx0: Double, ry ry0: Double,
                               rotation: Double, large: Bool, sweep: Bool) {
        var rx = abs(rx0), ry = abs(ry0)
        if p1 == p2 { return }
        if rx == 0 || ry == 0 { path.addLine(to: p2); return }
        let phi = rotation * .pi / 180, cp = cos(phi), sp = sin(phi)
        let dx = (p1.x - p2.x) / 2, dy = (p1.y - p2.y) / 2
        let x1 = cp * dx + sp * dy, y1 = -sp * dx + cp * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 { rx *= lambda.squareRoot(); ry *= lambda.squareRoot() }
        let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var coef = (max(num, 0) / den).squareRoot()
        if large == sweep { coef = -coef }
        let cx1 = coef * rx * y1 / ry, cy1 = -coef * ry * x1 / rx
        let cx = cp * cx1 - sp * cy1 + (p1.x + p2.x) / 2, cy = sp * cx1 + cp * cy1 + (p1.y + p2.y) / 2
        func angle(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double {
            let a = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
            return a
        }
        let t1 = angle(1, 0, (x1 - cx1) / rx, (y1 - cy1) / ry)
        var dt = angle((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry)
        if !sweep && dt > 0 { dt -= 2 * .pi } else if sweep && dt < 0 { dt += 2 * .pi }
        let segments = max(1, Int((abs(dt) / (.pi / 2)).rounded(.up)))
        let delta = dt / Double(segments), k = 4.0 / 3 * tan(delta / 4)
        func point(_ t: Double) -> CGPoint {
            CGPoint(x: cx + rx * cos(t) * cp - ry * sin(t) * sp, y: cy + rx * cos(t) * sp + ry * sin(t) * cp)
        }
        func deriv(_ t: Double) -> CGPoint {
            CGPoint(x: -rx * sin(t) * cp - ry * cos(t) * sp, y: -rx * sin(t) * sp + ry * cos(t) * cp)
        }
        var t = t1
        for i in 0..<segments {
            let a = point(t), b = point(t + delta), da = deriv(t), db = deriv(t + delta)
            let end = i == segments - 1 ? p2 : b
            path.addCurve(to: end, control1: CGPoint(x: a.x + k * da.x, y: a.y + k * da.y),
                          control2: CGPoint(x: b.x - k * db.x, y: b.y - k * db.y))
            t += delta
        }
    }

    /// Path data tokens: command letters, numbers ("1.5.5", "-1-2", "1e-3"), arc flags ("11" = 1 1).
    private struct Tokens {
        let s: [UInt8]
        var i = 0
        init(_ string: String) { s = Array(string.utf8) }

        mutating func skip() {
            while i < s.count, s[i] == 32 || s[i] == 44 || s[i] == 9 || s[i] == 10 || s[i] == 13 { i += 1 }
        }

        /// The next command letter, or `current` again when numbers follow (implicit repetition).
        mutating func command(current: Character) -> Character? {
            skip()
            guard i < s.count else { return nil }
            let c = s[i]
            if (c >= 65 && c <= 90) || (c >= 97 && c <= 122), c != 101, c != 69 {
                i += 1
                return Character(UnicodeScalar(c))
            }
            return current.uppercased() == "Z" ? nil : current
        }

        mutating func flag() -> Bool? {
            skip()
            guard i < s.count, s[i] == 48 || s[i] == 49 else { return nil }
            defer { i += 1 }
            return s[i] == 49
        }

        mutating func number() -> Double? {
            skip()
            let begin = i
            if i < s.count, s[i] == 43 || s[i] == 45 { i += 1 }
            var digits = false, dot = false
            while i < s.count {
                let c = s[i]
                if c >= 48 && c <= 57 { digits = true; i += 1 }
                else if c == 46 && !dot { dot = true; i += 1 }
                else { break }
            }
            if digits, i < s.count, s[i] == 101 || s[i] == 69 {
                var j = i + 1
                if j < s.count, s[j] == 43 || s[j] == 45 { j += 1 }
                if j < s.count, s[j] >= 48 && s[j] <= 57 {
                    i = j
                    while i < s.count, s[i] >= 48 && s[i] <= 57 { i += 1 }
                }
            }
            guard digits, let v = Double(String(decoding: s[begin..<i], as: UTF8.self)) else { i = begin; return nil }
            return v
        }
    }
}

// MARK: - SVG documents

struct SVGShape {
    var id: String
    var path: CGPath          // in the SVG's user units (viewBox space), transforms applied
    var fill: RGBA?
    var stroke: RGBA?
    var strokeWidth: Double
    var lineCap: Int
    var lineJoin: Int
    var miterLimit: Double
    var evenOdd: Bool
    var opacity: Double
    // Where the shape came from, for rewriting it in the file (SVGStrokes):
    var element = -1                         // the element's start tag, counted from the file's first one (0)
    var local: CGPath? = nil                 // its geometry before any transform
    var transform = CGAffineTransform.identity   // local → viewBox, the element's own transform included
    var localStrokeWidth = 0.0               // stroke-width as written, in local units
    var dash: [Double] = []                  // stroke-dasharray (an even count), local units; empty = solid
    var dashOffset = 0.0
    var strokePaint = "none"                 // the stroke as written ("#000", "currentColor", "url(#g)")
    var strokeOpacity = 1.0
    var unusualStroke = false                // markers or a non-scaling stroke: not rewritten
}

struct SVGDocument {
    var viewBox: CGRect
    var shapes: [SVGShape]
    var skipped: [String: Int]   // unsupported element or feature → count
    var unpainted: [SVGShape] = []   // shapes with neither a fill nor a stroke (renderers can still see their outline)

    static func load(_ url: URL) throws -> SVGDocument { try load(data: Data(contentsOf: url)) }

    static func load(data: Data) throws -> SVGDocument {
        let reader = SVGReader()
        reader.sheet = SVGStyleSheet(String(decoding: data, as: UTF8.self))
        reader.skipped.merge(reader.sheet.skipped) { $0 + $1 }
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldProcessNamespaces = true
        guard parser.parse() || !reader.shapes.isEmpty else {
            throw parser.parserError ?? CocoaError(.fileReadCorruptFile)
        }
        let box = reader.viewBox ?? reader.shapes.reduce(CGRect.null) { $0.union($1.path.boundingBoxOfPath) }
        // (Shapes as far as 1e400 make an infinite box: measured on it, as a NaN one was, `vitro check` crashed.)
        let measurable = !box.isNull && [box.minX, box.minY, box.width, box.height].allSatisfy(\.isFinite)
        return SVGDocument(viewBox: measurable ? box : CGRect(x: 0, y: 0, width: 100, height: 100),
                           shapes: reader.shapes, skipped: reader.skipped, unpainted: reader.unpainted)
    }
}

private final class SVGReader: NSObject, XMLParserDelegate {
    struct Style {
        var fill: String = "black"
        var stroke: String = "none"
        var strokeWidth = 1.0
        var lineCap = 0, lineJoin = 0
        var miterLimit = 4.0
        var evenOdd = false
        var fillOpacity = 1.0, strokeOpacity = 1.0
        var color = "black"
        var opacity = 1.0      // accumulated group opacity
        var hidden = false
        var transform = CGAffineTransform.identity
        var dash: [Double] = []
        var dashOffset = 0.0
        var unusualStroke = false
    }

    var sheet = SVGStyleSheet("")
    var shapes: [SVGShape] = []
    var unpainted: [SVGShape] = []
    private var element = -1   // the current start tag's number
    var skipped: [String: Int] = [:]
    var viewBox: CGRect?
    private var stack = [Style()]
    private var skipDepth = 0      // inside defs, clipPath, mask, … : ignore everything
    private var counter = 0
    private static let containers: Set<String> = ["defs", "clipPath", "mask", "symbol", "pattern", "linearGradient",
                                                  "radialGradient", "filter", "marker", "style", "title", "desc", "metadata"]
    private var gradientColors: [String: RGBA] = [:]
    private var currentGradient: String?

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes attrs: [String: String] = [:]) {
        element += 1
        if name == "linearGradient" || name == "radialGradient" { currentGradient = attrs["id"] }
        if name == "stop", let g = currentGradient, gradientColors[g] == nil {
            let props = properties(name, attrs)
            // (opaque: CoreSVG ignores a stop colour's own alpha)
            if var c = props["stop-color"].flatMap({ Self.color($0, current: "black") }) { c.a = 1; gradientColors[g] = c }
        }
        if skipDepth > 0 || Self.containers.contains(name) {
            skipDepth += 1
            return
        }
        var style = stack.last!
        apply(properties(name, attrs), to: &style)
        stack.append(style)
        if style.hidden { return }
        switch name {
        case "svg":
            if stack.count == 2 {
                // A viewBox or size that is not a number ("nan", or "1e400", infinite) counts as none.
                if let vb = attrs["viewBox"].map(Self.numbers), vb.count == 4, vb.allSatisfy(\.isFinite) {
                    viewBox = CGRect(x: vb[0], y: vb[1], width: vb[2], height: vb[3])
                } else if let w = attrs["width"].flatMap(Self.length), let h = attrs["height"].flatMap(Self.length) {
                    viewBox = CGRect(x: 0, y: 0, width: w, height: h)
                }
            }
        case "g", "a", "switch":
            break
        case "path":
            if let d = attrs["d"] { add(PathData.parse(d), attrs, style) }
        case "rect":
            let x = attr(attrs, "x"), y = attr(attrs, "y"), w = attr(attrs, "width"), h = attr(attrs, "height")
            guard w > 0, h > 0 else { break }
            var rx = attrs["rx"].flatMap(Self.length), ry = attrs["ry"].flatMap(Self.length)
            if rx == nil { rx = ry }; if ry == nil { ry = rx }
            let r = CGRect(x: x, y: y, width: w, height: h)
            let cw = min(rx ?? 0, w / 2), ch = min(ry ?? 0, h / 2)
            add(cw > 0 && ch > 0 ? CGPath(roundedRect: r, cornerWidth: cw, cornerHeight: ch, transform: nil) : CGPath(rect: r, transform: nil), attrs, style)
        case "circle":
            let r = attr(attrs, "r")
            guard r > 0 else { break }
            add(CGPath(ellipseIn: CGRect(x: attr(attrs, "cx") - r, y: attr(attrs, "cy") - r, width: 2 * r, height: 2 * r), transform: nil), attrs, style)
        case "ellipse":
            let rx = attr(attrs, "rx"), ry = attr(attrs, "ry")
            guard rx > 0, ry > 0 else { break }
            add(CGPath(ellipseIn: CGRect(x: attr(attrs, "cx") - rx, y: attr(attrs, "cy") - ry, width: 2 * rx, height: 2 * ry), transform: nil), attrs, style)
        case "line":
            let p = CGMutablePath()
            p.move(to: CGPoint(x: attr(attrs, "x1"), y: attr(attrs, "y1")))
            p.addLine(to: CGPoint(x: attr(attrs, "x2"), y: attr(attrs, "y2")))
            add(p, attrs, style)
        case "polyline", "polygon":
            let v = Self.numbers(attrs["points"] ?? "")
            guard v.count >= 4 else { break }
            let p = CGMutablePath()
            p.move(to: CGPoint(x: v[0], y: v[1]))
            for k in stride(from: 2, to: v.count - 1, by: 2) { p.addLine(to: CGPoint(x: v[k], y: v[k + 1])) }
            if name == "polygon" { p.closeSubpath() }
            add(p, attrs, style)
        default:
            skipped[name, default: 0] += 1
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "linearGradient" || name == "radialGradient" { currentGradient = nil }
        if skipDepth > 0 { skipDepth -= 1; return }
        if stack.count > 1 { stack.removeLast() }
    }

    private func attr(_ attrs: [String: String], _ key: String) -> Double { attrs[key].flatMap(Self.length) ?? 0 }

    /// An element's own properties, as CoreSVG ranks them (see `SVGStyleSheet`): the style sheet's rules that match it,
    /// then its presentation attributes, then its style="".
    private func properties(_ name: String, _ attrs: [String: String]) -> [String: String] {
        var props: [String: String] = [:]
        for (k, v) in sheet.declarations(name: name, attributes: attrs) { props[k] = v }
        for (k, v) in attrs { props[k] = v }
        if let style = attrs["style"] { for (k, v) in Self.styleProperties(style) { props[k] = v } }
        return props
    }

    private func apply(_ props: [String: String], to s: inout Style) {
        if let v = props["color"] { s.color = v }
        if let v = props["fill"], v != "inherit" { s.fill = v }
        if let v = props["stroke"], v != "inherit" { s.stroke = v }
        if let v = props["stroke-width"].flatMap(Self.length) { s.strokeWidth = v }
        if let v = props["stroke-linecap"] { s.lineCap = ["butt": 0, "round": 1, "square": 2][v] ?? s.lineCap }
        if let v = props["stroke-linejoin"] { s.lineJoin = ["miter": 0, "round": 1, "bevel": 2][v] ?? s.lineJoin }
        if let v = props["stroke-miterlimit"].flatMap(Double.init) { s.miterLimit = v }
        if let v = props["fill-rule"] { s.evenOdd = v == "evenodd" }
        if let v = props["fill-opacity"].flatMap(Self.fraction) { s.fillOpacity = v }
        if let v = props["stroke-opacity"].flatMap(Self.fraction) { s.strokeOpacity = v }
        if let v = props["opacity"].flatMap(Self.fraction) { s.opacity *= v }
        if props["display"] == "none" || props["visibility"] == "hidden" { s.hidden = true }
        if let t = props["transform"] { s.transform = Self.transform(t).concatenating(s.transform) }
        if let v = props["stroke-dasharray"] {
            var d = v == "none" ? [] : Self.numbers(v)
            if d.contains(where: { $0 < 0 }) || !d.contains(where: { $0 > 0 }) { d = [] }
            if d.count % 2 == 1 { d += d }
            s.dash = d
            if !d.isEmpty { skipped["stroke-dasharray", default: 0] += 1 }
        }
        if let v = props["stroke-dashoffset"].flatMap(Self.length) { s.dashOffset = v }
        if props["vector-effect"] == "non-scaling-stroke" || ["marker", "marker-start", "marker-mid", "marker-end"].contains(where: { props[$0].map { $0 != "none" } ?? false }) {
            s.unusualStroke = true
        }
        if props["filter"] != nil || props["mask"] != nil || props["clip-path"] != nil { skipped["filter/mask/clip", default: 0] += 1 }
    }

    private func paint(_ value: String, _ style: Style) -> RGBA? {
        let v = value.trimmingCharacters(in: .whitespaces)
        if v == "none" || v == "transparent" { return nil }
        if v.hasPrefix("url(") {
            let id = v.dropFirst(4).prefix { $0 != ")" }.trimmingCharacters(in: CharacterSet(charactersIn: "#'\" "))
            skipped["gradient or pattern paint", default: 0] += 1
            return gradientColors[id] ?? RGBA(r: 0.5, g: 0.5, b: 0.5)
        }
        // A value CoreSVG can't read paints black, not nothing (ictool: fill="foo", lab(), color(rec2020 …),
        // color(… / alpha)), so such a shape still draws and still has its outline in generation 26.
        return Self.color(v, current: style.color) ?? .black
    }

    private func add(_ raw: CGPath, _ attrs: [String: String], _ style: Style) {
        var t = style.transform
        guard let path = raw.copy(using: &t), !path.isEmpty else { return }
        var fill = paint(style.fill, style), stroke = paint(style.stroke, style)
        fill?.a *= style.fillOpacity
        stroke?.a *= style.strokeOpacity
        let det = abs(t.a * t.d - t.b * t.c)
        var shape = SVGShape(id: attrs["id"] ?? "Path \(counter + 1)", path: path, fill: fill, stroke: stroke,
                             strokeWidth: style.strokeWidth * det.squareRoot(), lineCap: style.lineCap, lineJoin: style.lineJoin,
                             miterLimit: style.miterLimit, evenOdd: style.evenOdd, opacity: style.opacity,
                             element: element, local: raw, transform: t, localStrokeWidth: style.strokeWidth,
                             dash: style.dash, dashOffset: style.dashOffset, strokePaint: style.stroke,
                             strokeOpacity: style.strokeOpacity, unusualStroke: style.unusualStroke)
        guard fill != nil || stroke != nil else { shape.fill = nil; unpainted.append(shape); return }
        counter += 1
        shapes.append(shape)
    }

    // MARK: Values

    static func styleProperties(_ style: String) -> [(String, String)] {
        style.split(separator: ";").compactMap { part in
            let kv = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            return kv.count == 2 ? (kv[0], kv[1]) : nil
        }
    }

    static func numbers(_ s: String) -> [Double] {
        var out: [Double] = []
        var current = ""
        func flush() { if let v = Double(current) { out.append(v) }; current = "" }
        var previous: Character = " "
        for c in s {
            if c.isNumber || c == "." && !current.contains(".") && !current.contains("e") {
                current.append(c)
            } else if c == "." {
                flush(); current = "."
            } else if c == "-" || c == "+" {
                if previous == "e" || previous == "E" { current.append(c) } else { flush(); current = String(c) }
            } else if c == "e" || c == "E" {
                current.append(c)
            } else {
                flush()
            }
            previous = c
        }
        flush()
        return out
    }

    /// A length in user units; nil for one that is not a number, "nan" and "inf" included (Double reads both).
    static func length(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces)
        for unit in ["px", "pt", "%"] where t.hasSuffix(unit) {
            return Double(t.dropLast(unit.count)).map { unit == "pt" ? $0 * 4 / 3 : $0 }.flatMap { $0.isFinite ? $0 : nil }
        }
        return Double(t).flatMap { $0.isFinite ? $0 : nil }
    }

    static func fraction(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.hasSuffix("%") { return Double(t.dropLast()).map { $0 / 100 } }
        return Double(t).map { min(max($0, 0), 1) }
    }

    static func transform(_ s: String) -> CGAffineTransform {
        var result = CGAffineTransform.identity
        var rest = Substring(s)
        while let open = rest.firstIndex(of: "("), let close = rest[open...].firstIndex(of: ")") {
            let name = rest[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " ,\t\n"))
            let v = numbers(String(rest[rest.index(after: open)..<close]))
            rest = rest[rest.index(after: close)...]
            var t = CGAffineTransform.identity
            switch name {
            case "matrix" where v.count == 6: t = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
            case "translate" where !v.isEmpty: t = CGAffineTransform(translationX: v[0], y: v.count > 1 ? v[1] : 0)
            case "scale" where !v.isEmpty: t = CGAffineTransform(scaleX: v[0], y: v.count > 1 ? v[1] : v[0])
            case "rotate" where !v.isEmpty:
                let a = v[0] * .pi / 180
                if v.count == 3 {
                    t = CGAffineTransform(translationX: -v[1], y: -v[2]).concatenating(CGAffineTransform(rotationAngle: a))
                        .concatenating(CGAffineTransform(translationX: v[1], y: v[2]))
                } else {
                    t = CGAffineTransform(rotationAngle: a)
                }
            case "skewX" where !v.isEmpty: t = CGAffineTransform(a: 1, b: 0, c: tan(v[0] * .pi / 180), d: 1, tx: 0, ty: 0)
            case "skewY" where !v.isEmpty: t = CGAffineTransform(a: 1, b: tan(v[0] * .pi / 180), c: 0, d: 1, tx: 0, ty: 0)
            default: break
            }
            result = t.concatenating(result)   // the rightmost transform applies first
        }
        return result
    }

    private static let named: [String: (Double, Double, Double)] = [
        "black": (0, 0, 0), "white": (1, 1, 1), "red": (1, 0, 0), "green": (0, 0.5, 0), "lime": (0, 1, 0), "blue": (0, 0, 1),
        "yellow": (1, 1, 0), "cyan": (0, 1, 1), "aqua": (0, 1, 1), "magenta": (1, 0, 1), "fuchsia": (1, 0, 1),
        "gray": (0.5, 0.5, 0.5), "grey": (0.5, 0.5, 0.5), "silver": (0.75, 0.75, 0.75), "maroon": (0.5, 0, 0),
        "olive": (0.5, 0.5, 0), "navy": (0, 0, 0.5), "purple": (0.5, 0, 0.5), "teal": (0, 0.5, 0.5),
        "orange": (1, 0.647, 0), "pink": (1, 0.753, 0.796), "brown": (0.647, 0.165, 0.165),
    ]

    static func color(_ value: String, current: String) -> RGBA? {
        let v = value.trimmingCharacters(in: .whitespaces).lowercased()
        if v == "currentcolor" { return current.lowercased() == "currentcolor" ? .black : color(current, current: "black") }
        if v.hasPrefix("#") {
            let hex = Array(v.dropFirst())
            func h(_ s: [Character]) -> Double { Double(Int(String(s), radix: 16) ?? 0) / (s.count == 1 ? 15 : 255) }
            switch hex.count {
            // Not #rgba or #rrggbbaa: CoreSVG paints those black (ictool), as any colour it can't read.
            case 3: return RGBA(r: h([hex[0]]), g: h([hex[1]]), b: h([hex[2]]))
            case 6: return RGBA(r: h(Array(hex[0..<2])), g: h(Array(hex[2..<4])), b: h(Array(hex[4..<6])))
            default: return nil
            }
        }
        if v.hasPrefix("rgb") {
            let inside = v.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }
            let parts = inside.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" }).map(String.init)
            guard parts.count >= 3 else { return nil }
            func c(_ s: String) -> Double { s.hasSuffix("%") ? (Double(s.dropLast()) ?? 0) / 100 : (Double(s) ?? 0) / 255 }
            return RGBA(r: c(parts[0]), g: c(parts[1]), b: c(parts[2]), a: parts.count > 3 ? (fraction(parts[3]) ?? 1) : 1)
        }
        if v.hasPrefix("color(") {
            // CSS Color 4, as CoreSVG reads it (and writes it: Icon Composer's SVGs say color(display-p3 …)): Display P3
            // or sRGB, three numbers and an optional fourth for alpha (CoreSVG paints `/ alpha` and `/ 50%` black). In
            // extended sRGB.
            let inside = v.dropFirst(6).prefix { $0 != ")" }
            let parts = inside.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard parts.count == 4 || parts.count == 5, let x = Double(parts[1]), let y = Double(parts[2]), let z = Double(parts[3]) else { return nil }
            var alpha = 1.0
            if parts.count == 5 { guard let a = Double(parts[4]) else { return nil }; alpha = min(max(a, 0), 1) }
            switch parts[0] {
            case "srgb": return RGBA(r: x, g: y, b: z, a: alpha)
            case "display-p3":
                guard let c = CGColor(colorSpace: displayP3Space, components: [x, y, z, 1])?
                        .converted(to: Rasterizer.extendedSRGB, intent: .defaultIntent, options: nil)?.components, c.count >= 3 else { return nil }
                return RGBA(r: c[0], g: c[1], b: c[2], a: alpha)
            default: return nil
            }
        }
        if let n = named[v] { return RGBA(r: n.0, g: n.1, b: n.2) }
        return nil
    }

    private static let displayP3Space = CGColorSpace(name: CGColorSpace.displayP3)!
}

// MARK: - Style sheets

/// The rules in an SVG's <style> elements, as Illustrator and others write them (`.st0{fill:none;stroke:#000}`), read
/// the way CoreSVG (Icon Composer's and the system's SVG renderer) reads them, measured with ictool:
/// - only a selector's last part counts (`g .a` and `.x > .a` apply to every `.a`), and it must be one `.class`, one
///   `#id` or one element type; compounds (`path.a`, `.a.b`), pseudo-classes, attribute selectors, `*` and rules inside
///   at-rules (`@media`) apply to nothing;
/// - an element type's rule beats an id's, which beats a class's, whatever their order; among rules of one kind the
///   later wins;
/// - `!important` is read but changes nothing (style="" still wins);
/// - presentation attributes beat rules (fill="#000" wins over a class's fill:none), and style="" beats both.
///   `transform` is not taken from CSS.
struct SVGStyleSheet {
    struct Rule {
        var kind: Int            // 0 class, 1 id, 2 element type: the higher wins
        var name: String
        var order: Int
        var declarations: [(String, String)]
    }
    var rules: [Rule] = []
    var skipped: [String: Int] = [:]

    init(_ text: String) {
        guard text.contains("<style") else { return }
        let blocks = try! NSRegularExpression(pattern: #"<style\b(?:[^>]*[^/>])?>(.*?)</style>"#, options: [.dotMatchesLineSeparators])
        let ns = text as NSString
        var css = ""
        for m in blocks.matches(in: text, range: NSRange(location: 0, length: ns.length)) { css += ns.substring(with: m.range(at: 1)) + "\n" }
        css = css.replacingOccurrences(of: "<![CDATA[", with: "").replacingOccurrences(of: "]]>", with: "")
        css = css.replacingOccurrences(of: #"/\*.*?\*/"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
        var rest = Substring(css)
        var order = 0
        while let open = rest.firstIndex(of: "{") {
            let selectors = rest[..<open].trimmingCharacters(in: .whitespacesAndNewlines)
            // The block, with nested braces (an at-rule's) skipped as a whole.
            var depth = 0, i = open
            while i < rest.endIndex {
                if rest[i] == "{" { depth += 1 } else if rest[i] == "}" { depth -= 1; if depth == 0 { break } }
                i = rest.index(after: i)
            }
            let body = rest[rest.index(after: open)..<min(i, rest.endIndex)]
            rest = i < rest.endIndex ? rest[rest.index(after: i)...] : ""
            if selectors.hasPrefix("@") { skipped["CSS at-rule", default: 0] += 1; continue }
            let declarations: [(String, String)] = body.split(separator: ";").compactMap { part in
                let kv = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                guard kv.count == 2, !kv[0].isEmpty, kv[0] != "transform" else { return nil }
                var v = kv[1]
                if v.lowercased().hasSuffix("!important") { v = String(v.dropLast(10)).trimmingCharacters(in: .whitespaces) }
                return (kv[0].lowercased(), v)
            }
            for selector in selectors.split(separator: ",") {
                let last = selector.split(whereSeparator: { " \t\n\r>+~".contains($0) }).last.map(String.init) ?? ""
                if let (kind, name) = Self.simple(last) {
                    rules.append(Rule(kind: kind, name: name, order: order, declarations: declarations))
                } else {
                    skipped["CSS selector", default: 0] += 1
                }
                order += 1
            }
        }
        rules.sort { ($0.kind, $0.order) < ($1.kind, $1.order) }   // lowest priority first
    }

    /// `.name` (0), `#name` (1) or a type (2); nil for anything else.
    private static func simple(_ s: String) -> (Int, String)? {
        func plain(_ t: Substring) -> Bool { !t.isEmpty && t.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } }
        if s.hasPrefix(".") { return plain(s.dropFirst()) ? (0, String(s.dropFirst())) : nil }
        if s.hasPrefix("#") { return plain(s.dropFirst()) ? (1, String(s.dropFirst())) : nil }
        return plain(Substring(s)) ? (2, s) : nil
    }

    /// The declarations of the rules matching this element, lowest priority first.
    func declarations(name: String, attributes: [String: String]) -> [(String, String)] {
        guard !rules.isEmpty else { return [] }
        let classes = Set((attributes["class"] ?? "").split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).map(String.init))
        var out: [(String, String)] = []
        for r in rules {
            let matches = switch r.kind {
            case 0: classes.contains(r.name)
            case 1: attributes["id"] == r.name
            default: name == r.name
            }
            if matches { out += r.declarations }
        }
        return out
    }
}

// MARK: - Layers from an SVG

enum SVGLayers {
    /// One vector layer per shape. The viewBox is centred on the canvas, so SVGs exported from the same document line
    /// up. With `natural` (an icon: the page's own size, as Icon Composer places an added image, at scale 1) the page
    /// gets that size; otherwise it is scaled down to fit 90% of the canvas (never up). `crossings` is a suggestion for
    /// the group's style.
    static func make(_ svg: SVGDocument, canvas: CGSize, natural: CGSize? = nil) -> (layers: [LayerModel], crossings: CrossingStyle) {
        let vb = svg.viewBox
        let k = natural.map { min($0.width / max(vb.width, 1), $0.height / max(vb.height, 1)) }
            ?? min(1, canvas.width * 0.9 / max(vb.width, 1), canvas.height * 0.9 / max(vb.height, 1))
        let ox = (canvas.width - vb.width * k) / 2 - vb.minX * k, oy = (canvas.height - vb.height * k) / 2 - vb.minY * k
        var place = CGAffineTransform(scaleX: k, y: k).concatenating(CGAffineTransform(translationX: ox, y: oy))
        var layers: [LayerModel] = []
        var openStrokes = false
        for shape in svg.shapes {
            guard let path = shape.path.copy(using: &place) else { continue }
            let width = shape.strokeWidth * k
            let stroked = shape.stroke != nil && width > 0
            var box = shape.fill != nil ? path.boundingBoxOfPath : .null
            if stroked {
                let outline = path.copy(strokingWithWidth: width, lineCap: CGLineCap(rawValue: Int32(shape.lineCap)) ?? .butt,
                                        lineJoin: CGLineJoin(rawValue: Int32(shape.lineJoin)) ?? .miter, miterLimit: shape.miterLimit)
                box = box.union(outline.boundingBoxOfPath)
                if !PathData.openEnds(path).isEmpty { openStrokes = true }
            }
            guard !box.isNull, box.width > 0 || box.height > 0 else { continue }
            box = box.insetBy(dx: -1, dy: -1).integral
            var shift = CGAffineTransform(translationX: -box.minX, y: -box.minY)
            guard let local = path.copy(using: &shift) else { continue }
            let art = VectorArt(d: PathData.string(local), boxWidth: box.width, boxHeight: box.height, fill: shape.fill,
                                stroke: stroked ? shape.stroke : nil, strokeWidth: width, lineCap: shape.lineCap,
                                lineJoin: shape.lineJoin, miterLimit: shape.miterLimit, evenOdd: shape.evenOdd)
            var layer = LayerModel(name: shape.id, kind: .vector, x: box.midX, y: box.midY)
            layer.width = box.width
            layer.height = box.height
            layer.opacity = shape.opacity
            layer.vector = art
            layers.append(layer)
        }
        return (layers, openStrokes ? .overlap : .merge)
    }
}

// MARK: - Untagged colours as Display P3

enum SVGColors {
    /// An SVG's text with its untagged colours (hex, rgb(), names; in attributes and style="") written as
    /// `color(display-p3 r g b)`: what Icon Composer's "Use Display P3 if untagged" makes of them (measured with ictool:
    /// the setting and the explicit colours give the same pixels; actool compiles either as a P3 vector), and what a
    /// vector compiled as Display P3 holds (CoreSVG writes it back out as plain hex, which reads as sRGB).
    static func displayP3(_ text: String) -> String {
        let ns = text as NSString
        var out = "", last = 0
        for m in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let value = ns.substring(with: m.range(at: 2))
            let lower = value.lowercased()
            guard !["none", "transparent", "currentcolor", "inherit", "freeze", "remove"].contains(lower),
                  !lower.hasPrefix("color("),   // already tagged
                  let c = SVGReader.color(value, current: "black") else { continue }
            var p3 = "color(display-p3 " + [c.r, c.g, c.b].map { String(format: "%.5f", $0) }.joined(separator: " ")
            if c.a < 1 { p3 += String(format: " %.5f", c.a) }   // alpha as a fourth number: CoreSVG paints `/ alpha` black
            p3 += ")"
            out += ns.substring(with: NSRange(location: last, length: m.range(at: 2).location - last)) + p3
            last = m.range(at: 2).location + m.range(at: 2).length
        }
        out += ns.substring(from: last)
        return out
    }

    /// A colour value as the SVG reader reads it (hex, rgb(), names), with its alpha; nil when it isn't one.
    static func color(_ value: String) -> RGBA? { SVGReader.color(value, current: "black") }

    private static let pattern = try! NSRegularExpression(pattern:
        #"((?<![\w-])(?:fill|stroke|stop-color|flood-color|lighting-color)\s*[=:]\s*["']?\s*)(#[0-9a-fA-F]{3,8}\b|rgba?\([^)]*\)|[a-zA-Z]+(?![\w(-]))"#)
}

// MARK: - Gradients as the renderer mixes them

enum SVGGradients {
    /// An SVG's text with its gradients given 16 stops between each pair of its own, mixed as Icon Composer's renderer
    /// mixes them (measured with ictool): in gamma-encoded extended sRGB, colours premultiplied by their opacity. CoreSVG
    /// (and NSImage, which draws with it) mixes in another space and unpremultiplied: a #3A7CD6 → #D66439 gradient's
    /// middle came out (144, 111, 143) where the renderer has (136, 112, 136), and one fading out to opacity 0 showed
    /// the far colour half way where the renderer shows almost none. With stops this close, how CoreSVG mixes between
    /// them no longer shows. For Vitro's own bitmaps of SVG layers; the renderer gets the file as it is.
    static func densified(_ text: String) -> String? {
        let ns = text as NSString
        var out = "", last = 0, changed = false
        for m in gradient.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let inner = m.range(at: 3)
            let body = ns.substring(with: inner) as NSString
            let stops = stop.matches(in: body as String, range: NSRange(location: 0, length: body.length))
            guard stops.count >= 2 else { continue }
            let parsed = stops.compactMap { parse(body.substring(with: $0.range)) }
            guard parsed.count == stops.count else { continue }
            var made: [String] = []
            for i in parsed.indices {
                made.append(parsed[i].tag)
                guard i + 1 < parsed.count else { continue }
                let a = parsed[i], b = parsed[i + 1]
                guard b.offset > a.offset else { continue }
                for k in 1..<steps {
                    let t = Double(k) / Double(steps)
                    let alpha = a.alpha + (b.alpha - a.alpha) * t
                    var c = [0.0, 0, 0]
                    for j in 0..<3 {
                        let pre = a.rgb[j] * a.alpha + (b.rgb[j] * b.alpha - a.rgb[j] * a.alpha) * t
                        c[j] = alpha > 1e-6 ? pre / alpha : a.rgb[j] + (b.rgb[j] - a.rgb[j]) * t
                    }
                    made.append(tag(offset: a.offset + (b.offset - a.offset) * t, rgb: c, alpha: alpha, p3: a.p3 || b.p3))
                }
            }
            // The new stops where the first stood; the others go (what else the gradient holds stays).
            var rebuilt = "", at = 0
            for (n, s) in stops.enumerated() {
                rebuilt += body.substring(with: NSRange(location: at, length: s.range.location - at))
                if n == 0 { rebuilt += made.joined(separator: "") }
                at = s.range.location + s.range.length
            }
            rebuilt += body.substring(from: at)
            out += ns.substring(with: NSRange(location: last, length: inner.location - last)) + rebuilt
            last = inner.location + inner.length
            changed = true
        }
        guard changed else { return nil }
        return out + ns.substring(from: last)
    }

    private static let steps = 16
    private static let gradient = try! NSRegularExpression(pattern: #"(<(linearGradient|radialGradient)\b[^>]*[^/]>)(.*?)(</\2>)"#,
                                                           options: [.dotMatchesLineSeparators])
    private static let stop = try! NSRegularExpression(pattern: #"<stop\b[^>]*?(?:/>|>\s*</stop>)"#)
    private static let p3 = CGColorSpace(name: CGColorSpace.displayP3)!

    /// A stop's offset (0…1), colour in extended sRGB (gamma-encoded), opacity, and whether its colour was Display P3.
    private static func parse(_ tag: String) -> (offset: Double, rgb: [Double], alpha: Double, p3: Bool, tag: String)? {
        var props: [String: String] = [:]
        let attr = try! NSRegularExpression(pattern: #"([\w:-]+)\s*=\s*"([^"]*)"|([\w:-]+)\s*=\s*'([^']*)'"#)
        let ns = tag as NSString
        for m in attr.matches(in: tag, range: NSRange(location: 0, length: ns.length)) {
            let double = m.range(at: 1).location != NSNotFound
            props[ns.substring(with: m.range(at: double ? 1 : 3))] = ns.substring(with: m.range(at: double ? 2 : 4))
        }
        if let style = props["style"] { for (k, v) in SVGReader.styleProperties(style) { props[k] = v } }
        let rawOffset = props["offset"]?.trimmingCharacters(in: .whitespaces) ?? "0"
        let offset = rawOffset.hasSuffix("%") ? (Double(rawOffset.dropLast()) ?? 0) / 100 : Double(rawOffset) ?? 0
        let opacity = props["stop-opacity"].flatMap(SVGReader.fraction) ?? 1
        let value = (props["stop-color"] ?? "black").trimmingCharacters(in: .whitespaces)
        if value.lowercased().hasPrefix("color(display-p3") {
            let inside = value.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }
            let parts = inside.split(whereSeparator: { $0 == " " || $0 == "/" }).compactMap { Double($0) }
            guard parts.count >= 3, let c = CGColor(colorSpace: p3, components: [parts[0], parts[1], parts[2], 1])?
                    .converted(to: Rasterizer.extendedSRGB, intent: .defaultIntent, options: nil)?.components, c.count >= 3 else { return nil }
            return (min(max(offset, 0), 1), [c[0], c[1], c[2]].map(Double.init), opacity, true, tag)
        }
        // A stop colour's own alpha (rgba(), a fourth number) is ignored by CoreSVG (ictool: rgba(0,200,0,0.5) draws as
        // rgb(0,200,0)); only stop-opacity counts.
        guard let c = SVGReader.color(value, current: "black") else { return nil }
        return (min(max(offset, 0), 1), [c.r, c.g, c.b], opacity, false, tag)
    }

    private static func tag(offset: Double, rgb: [Double], alpha: Double, p3 useP3: Bool) -> String {
        let colour: String
        if useP3, let c = CGColor(colorSpace: Rasterizer.extendedSRGB, components: [rgb[0], rgb[1], rgb[2], 1].map { CGFloat($0) })?
            .converted(to: p3, intent: .defaultIntent, options: nil)?.components {
            colour = "color(display-p3 " + c.prefix(3).map { String(format: "%.5f", Double($0)) }.joined(separator: " ") + ")"
        } else {
            // Hex: CoreSVG misreads percentages under 1 in rgb() (0.319% came out as about 32%).
            colour = "#" + rgb.map { String(format: "%02X", Int((min(max($0, 0), 1) * 255).rounded())) }.joined()
        }
        return String(format: "<stop offset=\"%.5f\" stop-color=\"%@\" stop-opacity=\"%.5f\"/>", offset, colour, alpha)
    }
}

// MARK: - Shapes for a filled layer

enum SVGShapes {
    /// An SVG's text with every opacity above 0 made 1 (opacity, fill-, stroke- and stop-opacity, in attributes and
    /// style=""): what the renderer draws for a layer with a fill of its own (solid, gradient, System Light or Dark),
    /// which takes the SVG as a shape (measured with ictool: rects at opacity 0.3 and fill-opacity 0.3 came out in the
    /// fill's full colour, as an opaque one did; opacity 0 stays invisible). Apps' search bar, a path at opacity 0.3
    /// under a grey fill, came out a third as strong in Vitro's own bitmap of it.
    static func opaque(_ text: String) -> String? {
        let ns = text as NSString
        var out = "", last = 0, changed = false
        for m in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let r = m.range(at: 2)
            let v = ns.substring(with: r)
            let n = v.hasSuffix("%") ? (Double(v.dropLast()) ?? 0) / 100 : Double(v) ?? 0
            guard n > 0, n < 1 else { continue }
            out += ns.substring(with: NSRange(location: last, length: r.location - last)) + "1"
            last = r.location + r.length
            changed = true
        }
        guard changed else { return nil }
        return out + ns.substring(from: last)
    }

    private static let pattern = try! NSRegularExpression(pattern:
        #"((?<![\w-])(?:opacity|fill-opacity|stroke-opacity|stop-opacity)\s*[=:]\s*["']?\s*)([0-9]*\.?[0-9]+%?)"#)
}
