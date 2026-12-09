import CoreGraphics
import Foundation

// Generation 26's renderer (Icon Composer's 26 preview, ictool --design-generation 26, iOS 26 itself) takes a layer's
// shape from an SVG as if every path were filled: it ignores fill="none" (and fill-opacity 0, and dashes), and counts
// shapes with neither a fill nor a stroke too. A layer fill (system-light…) then paints that whole shape, so a
// handwritten stroke that curls round is filled in; without one the glass edge and translucency follow it faintly.
// Generation 27 and bitmaps draw the SVG as written.
//
// The way round it is the same artwork without those shapes: each unfilled stroke becomes the filled outline of the
// stroke (dashes and caps included), and shapes that draw nothing are left out. Vitro gives the renderer such a copy
// in generation 26 (`Rasterizer.rendererSVG`, which keeps it) and, because the icon still shows the problem on iOS 26 and in Icon
// Composer, the layer inspector says so and offers to put the converted copy in the icon (`convert`).
//
// Only the affected elements change; the rest of the file is kept as written. Styles from a <style> sheet count
// (`SVGStyleSheet`), so Illustrator's class-styled strokes are found; the converted element keeps its class, with its
// fill and stroke in style="" so the class's rule no longer turns the fill off.

enum SVGStrokes {
    struct Report: Equatable {
        var strokes = 0   // unfilled strokes the renderer would fill
        var hidden = 0    // shapes that draw nothing but have an area
        var any: Bool { strokes + hidden > 0 }
    }

    /// What generation 26 gets wrong in this SVG. Cached by path and modification date.
    static func report(path: String) -> Report {
        guard Rasterizer.isSVG(path) else { return Report() }
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(path)|\(modified)"
        lock.lock()
        if let known = reports[key] { lock.unlock(); return known }
        lock.unlock()
        let r = (try? String(contentsOfFile: path, encoding: .utf8)).flatMap { converted($0)?.report } ?? Report()
        lock.lock()
        reports[key] = r
        lock.unlock()
        return r
    }

    /// The SVG's text with the affected shapes converted, and what changed; nil when nothing needs to.
    static func converted(_ text: String) -> (text: String, report: Report)? {
        guard let doc = try? SVGDocument.load(data: Data(text.utf8)) else { return nil }
        let bytes = Array(text.utf8)
        let elements = scan(bytes)
        let area = pixels(doc.viewBox)
        var report = Report()
        var changes: [(Element, String)] = []
        for s in doc.shapes + doc.unpainted {
            guard s.element >= 0, s.element < elements.count else { continue }
            let e = elements[s.element]
            let fills = (s.fill?.a ?? 0) > 0
            let strokes = (s.stroke?.a ?? 0) > 0 && s.strokeWidth > 0
            if s.opacity <= 0 || (!fills && !strokes) {
                if uncovered(s.path, minus: nil, evenOdd: s.evenOdd, box: doc.viewBox) >= area { changes.append((e, "")); report.hidden += 1 }
            } else if !fills, !s.unusualStroke, let outline = outline(s) {
                var t = s.transform
                let shown = outline.copy(using: &t) ?? outline
                if uncovered(s.path, minus: shown, evenOdd: s.evenOdd, box: doc.viewBox) >= area {
                    changes.append((e, element(e, s, outline)))
                    report.strokes += 1
                }
            }
        }
        guard !changes.isEmpty else { return nil }
        var out = [UInt8]()
        out.reserveCapacity(bytes.count)
        var at = 0
        for (e, replacement) in changes.sorted(by: { $0.0.start < $1.0.start }) where e.start >= at {
            out += bytes[at..<e.start]
            out += Array(replacement.utf8)
            at = e.end
        }
        out += bytes[at...]
        return (String(decoding: out, as: UTF8.self), report)
    }

    /// Writes the converted SVG next to this launch's imports as "<name>-outlined.svg", for a layer to use instead.
    static func convert(path: String) -> URL? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8), let (changed, _) = converted(text) else { return nil }
        let base = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let dir = ImportsFolder.session.appendingPathComponent("Outlined " + UUID().uuidString.prefix(8), isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(base + "-outlined.svg")
        return (try? changed.write(to: url, atomically: true, encoding: .utf8)) != nil ? url : nil
    }

    nonisolated(unsafe) private static var reports: [String: Report] = [:]
    private static let lock = NSLock()

    // MARK: Geometry

    /// The stroke's outline in the element's own units.
    static func outline(_ s: SVGShape) -> CGPath? {
        guard var p = s.local, s.localStrokeWidth > 0 else { return nil }
        if !s.dash.isEmpty { p = p.copy(dashingWithPhase: s.dashOffset, lengths: s.dash.map { CGFloat($0) }) }
        let o = p.copy(strokingWithWidth: s.localStrokeWidth, lineCap: CGLineCap(rawValue: Int32(s.lineCap)) ?? .butt,
                       lineJoin: CGLineJoin(rawValue: Int32(s.lineJoin)) ?? .miter, miterLimit: s.miterLimit)
        return o.isEmpty ? nil : o
    }

    private static let side = 256.0   // the masks' longer side

    /// How many uncovered mask pixels make a difference worth changing: 0.1 % of the artwork's box.
    private static func pixels(_ box: CGRect) -> Int {
        let k = side / max(box.width, box.height, 1)
        return max(8, Int(box.width * k * box.height * k * 0.001))
    }

    /// Pixels of `fill` (filled) not covered by `minus` (filled, nonzero), on a mask of the viewBox.
    private static func uncovered(_ fill: CGPath, minus: CGPath?, evenOdd: Bool, box: CGRect) -> Int {
        let k = side / max(box.width, box.height, 1)
        let w = max(1, Int((box.width * k).rounded(.up))), h = max(1, Int((box.height * k).rounded(.up)))
        func mask(_ p: CGPath, _ eo: Bool) -> [UInt8]? {
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
            ctx.scaleBy(x: k, y: k)
            ctx.translateBy(x: -box.minX, y: -box.minY)
            ctx.addPath(p)
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fillPath(using: eo ? .evenOdd : .winding)
            guard let data = ctx.data else { return nil }
            return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: w * h))
        }
        guard let a = mask(fill, evenOdd) else { return 0 }
        let b = minus.flatMap { mask($0, false) }
        var n = 0
        for i in a.indices where a[i] > 127 && (b?[i] ?? 0) < 128 { n += 1 }
        return n
    }

    // MARK: Text

    struct Element {
        var start: Int                       // "<"
        var end: Int                         // after the element's end tag (or its "/>")
        var attributes: [(String, String)]   // as written, without the quotes
    }

    /// The file's elements in the order their start tags appear (the order XMLParser reports them).
    static func scan(_ b: [UInt8]) -> [Element] {
        var out: [Element] = []
        var open: [Int] = []
        var i = 0
        let n = b.count
        func find(_ s: String, from j: Int) -> Int {   // index after `s`, or n
            let t = Array(s.utf8)
            var k = j
            while k + t.count <= n {
                if b[k] == t[0] && Array(b[k..<k + t.count]) == t { return k + t.count }
                k += 1
            }
            return n
        }
        func starts(_ s: String, at j: Int) -> Bool {
            let t = Array(s.utf8)
            return j + t.count <= n && Array(b[j..<j + t.count]) == t
        }
        while i < n {
            guard b[i] == UInt8(ascii: "<"), i + 1 < n else { i += 1; continue }
            let c = b[i + 1]
            if starts("<!--", at: i) { i = find("-->", from: i + 4); continue }
            if starts("<![CDATA[", at: i) { i = find("]]>", from: i + 9); continue }
            if c == UInt8(ascii: "?") { i = find("?>", from: i + 2); continue }
            if c == UInt8(ascii: "!") {   // DOCTYPE, with an internal subset in brackets
                var depth = 0, j = i + 2
                while j < n { if b[j] == UInt8(ascii: "[") { depth += 1 } else if b[j] == UInt8(ascii: "]") { depth -= 1 } else if b[j] == UInt8(ascii: ">") && depth <= 0 { break }; j += 1 }
                i = j + 1
                continue
            }
            // A tag: up to the ">" outside quotes.
            var j = i + 1, quote: UInt8 = 0
            while j < n {
                if quote != 0 { if b[j] == quote { quote = 0 } }
                else if b[j] == UInt8(ascii: "\"") || b[j] == UInt8(ascii: "'") { quote = b[j] }
                else if b[j] == UInt8(ascii: ">") { break }
                j += 1
            }
            let end = min(j + 1, n)
            if c == UInt8(ascii: "/") {
                if let k = open.popLast() { out[k].end = end }
            } else {
                let selfClosing = j > i && b[j - 1] == UInt8(ascii: "/")
                let tag = String(decoding: b[i..<end], as: UTF8.self)
                out.append(Element(start: i, end: end, attributes: attributes(tag)))
                if !selfClosing { open.append(out.count - 1) }
            }
            i = end
        }
        return out
    }

    private static let attribute = try! NSRegularExpression(pattern: #"([^\s=/<>"']+)\s*=\s*(?:"([^"]*)"|'([^']*)')"#)

    private static func attributes(_ tag: String) -> [(String, String)] {
        let ns = tag as NSString
        return attribute.matches(in: tag, range: NSRange(location: 0, length: ns.length)).map { m in
            let value = m.range(at: 2).location != NSNotFound ? m.range(at: 2) : m.range(at: 3)
            return (ns.substring(with: m.range(at: 1)), ns.substring(with: value))
        }
    }

    /// Properties a converted stroke no longer has (its geometry, fill and stroke are written anew).
    private static let dropped: Set<String> = [
        "d", "x", "y", "width", "height", "rx", "ry", "cx", "cy", "r", "x1", "y1", "x2", "y2", "points", "pathLength",
        "fill", "fill-opacity", "fill-rule", "stroke", "stroke-width", "stroke-linecap", "stroke-linejoin",
        "stroke-miterlimit", "stroke-dasharray", "stroke-dashoffset", "stroke-opacity",
    ]

    /// A <path> filling the stroke's outline, keeping the element's other attributes (id, class, transform, opacity…).
    /// Fill and stroke go in style="" so a class's style sheet rule cannot turn the fill off again.
    private static func element(_ e: Element, _ s: SVGShape, _ outline: CGPath) -> String {
        var parts = ["<path"]
        var style: [String] = []
        for (k, v) in e.attributes where !dropped.contains(k) {
            if k == "style" {
                style = v.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { prop in
                    !prop.isEmpty && !dropped.contains(prop.split(separator: ":").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "")
                }
                continue
            }
            parts.append("\(k)=\"\(v.replacingOccurrences(of: "\"", with: "&quot;"))\"")
        }
        let paint = s.strokePaint.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
        style += ["fill:\(paint)", "fill-rule:nonzero", "stroke:none"]
        style.append("fill-opacity:\(number(CGFloat(s.strokeOpacity)))")   // always: a class rule may set one
        parts.append("style=\"\(style.joined(separator: ";").replacingOccurrences(of: "\"", with: "'"))\"")
        parts.append("d=\"\(pathData(outline))\"")
        return parts.joined(separator: " ") + "/>"
    }

    private static func number(_ v: CGFloat) -> String {
        var s = String(format: "%.3f", Double(v))
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s == "-0" ? "0" : s
    }

    static func pathData(_ p: CGPath) -> String {
        var s: [String] = []
        p.applyWithBlock { e in
            let pt = e.pointee.points
            func f(_ q: CGPoint) -> String { number(q.x) + " " + number(q.y) }
            switch e.pointee.type {
            case .moveToPoint: s.append("M" + f(pt[0]))
            case .addLineToPoint: s.append("L" + f(pt[0]))
            case .addQuadCurveToPoint: s.append("Q" + f(pt[0]) + " " + f(pt[1]))
            case .addCurveToPoint: s.append("C" + f(pt[0]) + " " + f(pt[1]) + " " + f(pt[2]))
            case .closeSubpath: s.append("Z")
            @unknown default: break
            }
        }
        return s.joined(separator: " ")
    }
}
