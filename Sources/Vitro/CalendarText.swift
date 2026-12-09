import AppKit
import CoreText

// Calendar's lines as vector text. CalendarUIKit draws each line of the dated icon (the weekday or month, the day) into
// a 1024 px bitmap of its own; imported as they are, they blurred when enlarged and were not paths Icon Composer could
// scale. Each bitmap is replaced by an SVG of the same text in the same place: its glyphs' outlines, in the bitmap's ink
// colour. The type was fitted to the bitmaps (2026-11-25, macOS 27.2; CalendarUIKit's own CUIKIconDrawObject reports
// other fonts, from the icon before the layered one): the day SF Pro Regular 638.5 pt, the top line SF Pro Semibold
// 202.4 pt (other scripts in the system's fallback fonts); the system's corners are a touch rounder (about a pixel).
// Each line is placed by its ink's centre of mass, then each glyph along the line where it matches best (the system
// spaces the day's digits its own way), and checked against its bitmap; a line that does not match (another system's
// type, a script drawn otherwise) keeps its bitmap.
enum CalendarText {
    struct Line {
        let font: NSFont
        let tracking: CGFloat
        let strings: [String]
    }

    struct Fitted {
        let svg: Data
        let text: String
        let error: Double   // mean difference inside the ink (0–255 levels of coverage)
    }

    static let dayFont = NSFont.systemFont(ofSize: 638.5, weight: .regular)
    static let dayTracking: CGFloat = -20
    static let topFont = NSFont.systemFont(ofSize: 202.4, weight: .semibold)

    /// The most a fitted line may differ from its bitmap, in levels of coverage averaged inside the ink: measured 7–12
    /// for the fitted lines (antialiasing; the bitmaps' edges are softer), 40 and more for a wrong string or type.
    static let tolerance = 25.0

    /// The day's text as CalendarUIKit writes it (its digits for the calendar's locale).
    static func dayString(_ date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day, .weekday, .era], from: date)
        if let cls = NSClassFromString("CUIKMacIconGenerator") as AnyObject?,
           cls.responds(to: NSSelectorFromString("_dayNumberStringFromDateComponents:calendar:")),
           let s = cls.perform(NSSelectorFromString("_dayNumberStringFromDateComponents:calendar:"), with: comps, with: calendar)?
               .takeUnretainedValue() as? String {
            return s
        }
        return "\(comps.day ?? 1)"
    }

    /// The top line's possible texts: the weekday's or month's names, short and long, as written and capitalised.
    static func topStrings(_ date: Date, month: Bool, locale: Locale, calendar: Calendar) -> [String] {
        let f = DateFormatter()
        f.locale = locale
        f.calendar = calendar
        var out: [String] = []
        for format in month ? ["MMM", "LLL", "MMMM", "LLLL"] : ["EEE", "ccc", "EEEE", "cccc", "EEEEE"] {
            f.dateFormat = format
            let s = f.string(from: date)
            for v in [s, s.uppercased(with: locale), s.capitalized(with: locale)] where !out.contains(v) { out.append(v) }
        }
        return out
    }

    /// The best of `line`'s strings over `bitmap`, as an SVG of the bitmap's size; nil when none matches.
    static func fit(_ bitmap: CGImage, line: Line) -> Fitted? {
        let n = bitmap.width, m = bitmap.height
        guard n > 0, m > 0, let target = coverage(bitmap) else { return nil }
        guard let (tx, ty) = centroid(target, n, m) else { return nil }
        var best: (error: Double, text: String, glyphs: [Glyph])?
        for text in line.strings {
            var glyphs = self.glyphs(self.line(text, line.font, line.tracking))
            guard !glyphs.isEmpty else { continue }
            // (Laid out from the origin, the glyphs stand above the page: drawn first at a point inside it.)
            for k in glyphs.indices { glyphs[k].offset.x += 0.1 * Double(n); glyphs[k].offset.y += 0.7 * Double(m) }
            // The whole line where its ink's centre meets the bitmap's, then each glyph moved along the line to where it
            // matches best, left to right: the system spaces the day's digits its own way (25, 31, 23 and 22 came 22, 28,
            // 14 and 16 px closer than CoreText sets them, no one tracking for all), while the glyphs are the same.
            guard let p = centroid(draw(glyphs, n, m), n, m) else { continue }
            for k in glyphs.indices { glyphs[k].offset = CGPoint(x: glyphs[k].offset.x + tx - p.0, y: glyphs[k].offset.y + ty - p.1) }
            if glyphs.count > 1 { place(&glyphs, on: target, n, m) }
            let error = inkDifference(draw(glyphs, n, m), target)
            if best == nil || error < best!.error { best = (error, text, glyphs) }
        }
        guard let best, best.error <= tolerance, let colour = inkColour(bitmap) else { return nil }
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="\(n)" height="\(m)" viewBox="0 0 \(n) \(m)">\
        <path fill="\(colour)" d="\(pathData(best.glyphs))"/></svg>
        """
        return Fitted(svg: Data(svg.utf8), text: best.text, error: best.error)
    }

    /// A glyph's outline (y down, its origin at 0) and where it is drawn on the page.
    struct Glyph {
        let path: CGPath
        var offset: CGPoint
    }

    /// The line's glyphs as laid out by CoreText, its baseline start at the page's origin.
    private static func glyphs(_ line: CTLine) -> [Glyph] {
        var out: [Glyph] = []
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let font = attributes[kCTFontAttributeName as String] else { continue }
            let ctFont = font as! CTFont
            let count = CTRunGetGlyphCount(run)
            var ids = [CGGlyph](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &ids)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            for k in 0..<count {
                var flip = CGAffineTransform(scaleX: 1, y: -1)   // glyph space is y up from the baseline
                guard let g = CTFontCreatePathForGlyph(ctFont, ids[k], &flip), !g.boundingBoxOfPath.isEmpty else { continue }
                out.append(Glyph(path: g, offset: CGPoint(x: positions[k].x, y: -positions[k].y)))
            }
        }
        return out.sorted { $0.offset.x < $1.offset.x }
    }

    /// Each glyph moved along the line, left to right, to where the line matches the bitmap best around it.
    private static func place(_ glyphs: inout [Glyph], on target: [Float], _ n: Int, _ m: Int) {
        for k in glyphs.indices {
            let box = glyphs[k].path.boundingBoxOfPath.offsetBy(dx: glyphs[k].offset.x, dy: glyphs[k].offset.y)
            let x0 = max(0, Int(box.minX) - 60), x1 = min(n, Int(box.maxX) + 60)
            let y0 = max(0, Int(box.minY) - 8), y1 = min(m, Int(box.maxY) + 8)
            guard x1 > x0, y1 > y0 else { continue }
            let window = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
            func error(_ dx: CGFloat) -> Double {
                var trial = glyphs
                for j in k..<trial.count { trial[j].offset.x += dx }   // the glyphs after it move with it
                let drawn = draw(trial, in: window)
                let w = x1 - x0
                var sum = 0.0
                for y in y0..<y1 { for x in x0..<x1 { sum += Double(abs(drawn[(y - y0) * w + (x - x0)] - target[y * n + x])) } }
                return sum
            }
            var dx: CGFloat = 0, bestError = error(0)
            for step in [8.0, 2.0, 0.5, 0.125] as [CGFloat] {
                var moved = true
                while moved {
                    moved = false
                    for d in [dx - step, dx + step] where abs(d) <= 80 {
                        let e = error(d)
                        if e < bestError - 1e-6 { bestError = e; dx = d; moved = true }
                    }
                }
            }
            for j in k..<glyphs.count { glyphs[j].offset.x += dx }
        }
    }

    // MARK: Drawing and measuring

    private static func line(_ text: String, _ font: NSFont, _ tracking: CGFloat) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .kern: tracking]))
    }

    /// Coverage (0–1) of the glyphs drawn where they are (y down), rows from the top.
    private static func draw(_ glyphs: [Glyph], _ n: Int, _ m: Int) -> [Float] {
        draw(glyphs, in: CGRect(x: 0, y: 0, width: n, height: m))
    }

    /// The same, of a part of the page only (its rows and columns).
    private static func draw(_ glyphs: [Glyph], in window: CGRect) -> [Float] {
        let n = Int(window.width), m = Int(window.height)
        guard let ctx = CGContext(data: nil, width: n, height: m, bitsPerComponent: 8, bytesPerRow: n, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return [] }
        // Row 0 at the window's top, as the bitmaps are read.
        ctx.translateBy(x: -window.minX, y: CGFloat(m) + window.minY)
        ctx.scaleBy(x: 1, y: -1)
        for g in glyphs {
            var t = CGAffineTransform(translationX: g.offset.x, y: g.offset.y)
            if let p = g.path.copy(using: &t) { ctx.addPath(p) }
        }
        ctx.fillPath()
        guard let d = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        return (0..<(n * m)).map { Float(d[($0 / n) * ctx.bytesPerRow + $0 % n]) / 255 }
    }

    private static func coverage(_ image: CGImage) -> [Float]? {
        let n = image.width, m = image.height
        guard let ctx = CGContext(data: nil, width: n, height: m, bitsPerComponent: 8, bytesPerRow: n, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: m))
        guard let d = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        return (0..<(n * m)).map { Float(d[($0 / n) * ctx.bytesPerRow + $0 % n]) / 255 }
    }

    /// The coverage's centre of mass, in pixels from the top left (pixel centres at +0.5).
    private static func centroid(_ a: [Float], _ n: Int, _ m: Int) -> (Double, Double)? {
        guard a.count == n * m else { return nil }
        var sx = 0.0, sy = 0.0, s = 0.0
        for i in 0..<a.count where a[i] > 0 {
            let w = Double(a[i])
            sx += w * Double(i % n); sy += w * Double(i / n); s += w
        }
        return s > 0 ? (sx / s + 0.5, sy / s + 0.5) : nil
    }

    /// Mean difference in coverage where either has ink, in levels.
    private static func inkDifference(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count else { return 255 }
        var sum = 0.0, count = 0
        for i in 0..<a.count where a[i] > 0.02 || b[i] > 0.02 {
            sum += Double(abs(a[i] - b[i])); count += 1
        }
        return count > 0 ? sum / Double(count) * 255 : 255
    }

    /// The bitmap's ink colour (its opaque pixels' mean), as Display P3 in hex: the SVG is marked P3 when imported
    /// (`colorsP3`), so a red outside sRGB keeps its numbers.
    private static func inkColour(_ image: CGImage) -> String? {
        guard let p3 = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
        let w = 256, h = 256
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok = px.withUnsafeMutableBytes { p -> Bool in
            guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: p3,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var sum = [Double](repeating: 0, count: 3), count = 0.0
        for i in stride(from: 0, to: px.count, by: 4) where px[i + 3] > 250 {   // the ink's inside, not its edges
            for c in 0..<3 { sum[c] += Double(px[i + c]) / Double(px[i + 3]) }
            count += 1
        }
        guard count > 0 else { return nil }
        return "#" + sum.map { String(format: "%02x", Int(($0 / count * 255).rounded())) }.joined()
    }

    /// The glyphs' outlines where they are, in the page's coordinates (y down), as SVG path data.
    private static func pathData(_ glyphs: [Glyph]) -> String {
        let path = CGMutablePath()
        for g in glyphs {
            var t = CGAffineTransform(translationX: g.offset.x, y: g.offset.y)
            if let p = g.path.copy(using: &t) { path.addPath(p) }
        }
        var d = ""
        func f(_ v: CGFloat) -> String { String(format: "%.2f", v) }
        path.applyWithBlock { e in
            let p = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: d += "M\(f(p[0].x)) \(f(p[0].y))"
            case .addLineToPoint: d += "L\(f(p[0].x)) \(f(p[0].y))"
            case .addQuadCurveToPoint: d += "Q\(f(p[0].x)) \(f(p[0].y)) \(f(p[1].x)) \(f(p[1].y))"
            case .addCurveToPoint: d += "C\(f(p[0].x)) \(f(p[0].y)) \(f(p[1].x)) \(f(p[1].y)) \(f(p[2].x)) \(f(p[2].y))"
            case .closeSubpath: d += "Z"
            @unknown default: break
            }
        }
        return d
    }
}
