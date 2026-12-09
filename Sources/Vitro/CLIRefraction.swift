import Foundation
import CoreGraphics
import GlassRenderer

/// Where each refracting glass group takes what it shows, measured on the renderer's output (as --dispersioncheck
/// measures a scene): the group alone over black, white and four grey coordinate-coded plates in place of what lies
/// below it. The renderer mixes glass and what is behind it in encoded values, out = own + T·behind(offset), so black
/// gives the group's own colour, white − black how much of what is behind shows (T, per channel), and each coded
/// plate, less the black, the coordinate it came from (by least squares over the three channels, each counted by its
/// T: coloured glass passes some channels hardly at all). A ramp over the canvas (to a pixel or two in the renderer's
/// half floats) picks which period of a triangle wave (to a fraction of a pixel) it was. Only the group's glass counts:
/// where the group adds no colour and hides nothing beyond the icon with no group at all.
///
/// Checked against the icon itself (Maps, Preview, Game Center, Tips at 512 px): the groups below, sampled at these
/// offsets and mixed with the group's own colour by T, give the icon where the glass bends at least 2 px within
/// 0.6–1.4 levels (median; 1.4–49 at the 90th percentile), against 0.8–3.9 (1.5–116) without the offsets.
/// Misreadings are where the glass hides nearly all of what is behind it (T small) and on the shape's rim.
enum RefractionField {
    struct Field {
        let w: Int, h: Int
        var dx: [Float], dy: [Float]   // pixels, from each pixel to where its backdrop comes from (y down)
        var t: [Float]                 // how much of what is behind shows, 0…1 (0 where nothing was read)
    }

    /// A group whose glass bends what is behind it, when the renderer's refraction step is on.
    static func refracts(_ g: GroupModel, in d: SceneDocument) -> Bool {
        d.refractionStep && g.refractionOn && g.refractionStrength != 0 && g.layers.contains { $0.visible && $0.glass }
    }

    /// Each refracting group's field (keyed by its index in `shown`), the icon as drawn, and how many renders it took.
    static func measure(_ shown: SceneDocument, size: Int) -> (fields: [Int: Field], icon: CGImage?, renders: Int) {
        let scale = Double(size) / shown.canvasWidth
        let engine = RenderEngine()
        var renders = 0
        func render(_ d: SceneDocument, over plate: CGImage?) -> CGImage? {
            engine.backgroundOverride = plate
            defer { engine.backgroundOverride = nil }
            renders += 1
            return engine.render(d, scale: scale, cached: false).image
        }
        let icon = render(shown, over: nil)
        let groups = shown.groups.indices.filter { refracts(shown.groups[$0], in: shown) }
        guard let icon, !groups.isEmpty else { return ([:], icon, renders) }
        let w = icon.width, h = icon.height
        let period = Float(64 * max(1, size / 512))
        func tri(_ p: Float) -> Float { abs(2 * (p / period - (p / period).rounded(.down)) - 1) }
        // Grey plates, one coordinate each: coloured glass passes some channels far less than others (Game Center's
        // purple disc hardly any green, where y was read when the plates were x in red and y in green), so every
        // channel reads the coordinate and they are combined by how much each passes.
        var black = FloatPixels(w: w, h: h), white = black, coarseX = black, coarseY = black, fineX = black, fineY = black
        for y in 0..<h { for x in 0..<w {
            let px = Float(x) + 0.5, py = Float(y) + 0.5
            black.set(x, y, 0, 0, 0, 1); white.set(x, y, 1, 1, 1, 1)
            let cx = px / Float(w), cy = py / Float(h), fx = tri(px), fy = tri(py)
            coarseX.set(x, y, cx, cx, cx, 1); coarseY.set(x, y, cy, cy, cy, 1)
            fineX.set(x, y, fx, fx, fx, 1); fineY.set(x, y, fy, fy, fy, 1)
        } }
        let plates = [black, white, coarseX, coarseY, fineX, fineY].map { $0.image() }
        func unwrap(_ t: Float, near guess: Float) -> Float {
            let t = min(max(t, 0), 1), n = (guess / period).rounded(.down)
            var best = guess, bestD = Float.infinity
            for m in [n - 1, n, n + 1] { for f in [(1 - t) / 2, (1 + t) / 2] {
                let c = (m + f) * period
                if abs(c - guess) < bestD { bestD = abs(c - guess); best = c }
            } }
            return best
        }
        // Inside the icon's shape, away from its antialiased edge, and (below) on the group's glass: the renderer bends
        // a little along the canvas's edge for every refracting group (the weak bend generation 26 keeps), where
        // the group adds nothing of its own and hides nothing; drawn, it was a fringe of short ticks around the icon.
        let iconPixels = FloatPixels(icon)
        let margin = max(2, size * 4 / 512)
        var inside = [Bool](repeating: false, count: w * h)
        do {
            var solid = [Bool](repeating: false, count: w * h)
            for k in 0..<(w * h) { solid[k] = iconPixels.p[k * 4 + 3] > 0.999 }
            // Eroded by the margin: a pixel is inside when the square around it is solid (rows, then columns).
            var rows = [Bool](repeating: false, count: w * h)
            for y in 0..<h {
                var run = 0
                var last = [Int](repeating: 0, count: w)
                for x in 0..<w { run = solid[y * w + x] ? run + 1 : 0; last[x] = run }
                for x in 0..<w { let e = min(w - 1, x + margin); rows[y * w + x] = last[e] >= min(e, x + margin) - max(0, x - margin) + 1 }
            }
            for x in 0..<w {
                var run = 0
                var last = [Int](repeating: 0, count: h)
                for y in 0..<h { run = rows[y * w + x] ? run + 1 : 0; last[y] = run }
                for y in 0..<h { let e = min(h - 1, y + margin); inside[y * w + x] = last[e] >= min(e, y + margin) - max(0, y - margin) + 1 }
            }
        }
        func solid(_ x: Int, _ y: Int) -> Bool { iconPixels.p[(y * w + x) * 4 + 3] > 0.999 }
        // The icon with no group, over black and white: what every render has (the shape's own rim light), so that a
        // group's glass is what it adds or hides beyond that.
        var empty = shown
        empty.groups = []
        guard let e0 = render(empty, over: plates[0]).map({ FloatPixels($0) }),
              let e1 = render(empty, over: plates[1]).map({ FloatPixels($0) }), e0.w == w, e0.h == h else { return ([:], icon, renders) }
        var fields: [Int: Field] = [:]
        for gi in groups {
            var one = shown
            one.groups = [shown.groups[gi]]
            one.groups[0].blurOn = false   // the geometry only: the group's blur smears the fine wave
            let out = plates.map { render(one, over: $0).map { FloatPixels($0) } }
            guard let o0 = out[0], let o1 = out[1], let cX = out[2], let cY = out[3], let fX = out[4], let fY = out[5],
                  o0.w == w, o0.h == h else { continue }
            var f = Field(w: w, h: h, dx: .init(repeating: 0, count: w * h), dy: .init(repeating: 0, count: w * h),
                          t: .init(repeating: 0, count: w * h))
            let far = 0.4 * Float(w)   // bends are smooth and far smaller: longer ones are misreadings
            for y in 0..<h { for x in 0..<w {
                let k = y * w + x
                let t = (o1[x, y, 0] - o0[x, y, 0], o1[x, y, 1] - o0[x, y, 1], o1[x, y, 2] - o0[x, y, 2])
                let tt = t.0 * t.0 + t.1 * t.1 + t.2 * t.2
                guard tt > 0.0012 else { continue }   // (one channel at 0.02, as before)
                // out − own = T·v in each channel: v by least squares, each channel counted by how much it passes.
                func read(_ o: FloatPixels) -> Float {
                    (t.0 * (o[x, y, 0] - o0[x, y, 0]) + t.1 * (o[x, y, 1] - o0[x, y, 1]) + t.2 * (o[x, y, 2] - o0[x, y, 2])) / tt
                }
                let dx = unwrap(read(fX), near: read(cX) * Float(w)) - (Float(x) + 0.5)
                let dy = unwrap(read(fY), near: read(cY) * Float(h)) - (Float(y) + 0.5)
                guard dx * dx + dy * dy < far * far, inside[k] else { continue }
                // The glass: some colour of its own (over black), or less of what is behind it showing, than the icon
                // with no group.
                var differs = false
                for c in 0..<3 where abs(o0[x, y, c] - e0[x, y, c]) > 0.01 || abs((o1[x, y, c] - o0[x, y, c]) - (e1[x, y, c] - e0[x, y, c])) > 0.03 { differs = true }
                guard differs else { continue }
                let sx = Int((Float(x) + 0.5 + dx).rounded(.down)), sy = Int((Float(y) + 0.5 + dy).rounded(.down))
                guard sx >= 0, sy >= 0, sx < w, sy < h, solid(sx, sy) else { continue }   // taken from outside the icon: a misreading
                f.dx[k] = dx; f.dy[k] = dy; f.t[k] = min(1, (tt / 3).squareRoot())
            } }
            if getenv("VITRO_REFRLOG") != nil {   // how much of the backdrop shows where it bends, and the raw reading's roughness
                var ts: [Float] = [], rough: [Float] = []
                for y in 1..<(h - 1) { for x in 1..<(w - 1) {
                    let k = y * w + x
                    guard f.t[k] > 0.02, f.dx[k] * f.dx[k] + f.dy[k] * f.dy[k] > 4, f.t[k - 1] > 0.02, f.t[k + 1] > 0.02 else { continue }
                    ts.append(f.t[k])
                    rough.append(abs(f.dx[k - 1] + f.dx[k + 1] - 2 * f.dx[k]))   // second difference: noise, not bend
                } }
                ts.sort(); rough.sort()
                func q(_ a: [Float], _ p: Double) -> Float { a.isEmpty ? 0 : a[min(a.count - 1, Int(Double(a.count) * p))] }
                FileHandle.standardError.write(String(format: "group %d: T p10 %.2f median %.2f · roughness median %.2f p90 %.2f px over %d px\n",
                                                      gi, q(ts, 0.1), q(ts, 0.5), q(rough, 0.5), q(rough, 0.9), ts.count).data(using: .utf8)!)
            }
            // Averaged over about 1 % of the canvas, weighted by T²: the reading's noise grows as 1 / T (Game Center's
            // deep-coloured discs, T about 0.2, drew wandering contour lines where they magnify), and single misread
            // pixels (most at the rim) would break a grid line drawn through them. Refraction bends smoothly.
            let r = max(2, size * 6 / 512)
            let weight = f.t.map { $0 * $0 }
            f.dx = smooth(f.dx, weight: weight, w: w, h: h, r: r)
            f.dy = smooth(f.dy, weight: weight, w: w, h: h, r: r)
            fields[gi] = f
        }
        return (fields, icon, renders)
    }

    private static func smooth(_ a: [Float], weight wt: [Float], w: Int, h: Int, r: Int) -> [Float] {
        var sumX = [Float](repeating: 0, count: w * h), wX = sumX
        for y in 0..<h { for x in 0..<w {
            var s: Float = 0, n: Float = 0
            for i in max(0, x - r)...min(w - 1, x + r) { let k = y * w + i; s += a[k] * wt[k]; n += wt[k] }
            sumX[y * w + x] = s; wX[y * w + x] = n
        } }
        var out = a
        for y in 0..<h { for x in 0..<w {
            let k = y * w + x
            guard wt[k] > 0 else { out[k] = 0; continue }
            var s: Float = 0, n: Float = 0
            for j in max(0, y - r)...min(h - 1, y + r) { s += sumX[j * w + x]; n += wX[j * w + x] }
            out[k] = n > 0.01 ? s / n : 0
        } }
        return out
    }

    /// A square grid (32 cells across the canvas) as the glass shows it, drawn only where it bends, into premultiplied
    /// RGBA floats of `outW` × `outH` (the field is resampled to them). The grid fades in over the first pixels of
    /// bend and where the glass hides what is behind it. Lines are about a pixel wide on screen however much the glass
    /// magnifies: their distance is measured through the local stretch (as wide as unbent, lines where it magnifies
    /// were thick and showed the field's noise as blobs); where the field tears (a misreading) they thin out.
    /// Each line pixel takes `lineColour` of the icon under it (`under`, at the field's size, straight sRGB 0…1).
    static func drawGrid(_ f: Field, into px: inout [Float], outW: Int, outH: Int, under: FloatPixels) {
        let sx = Float(f.w) / Float(outW), sy = Float(f.h) / Float(outH)
        let cell = Float(f.w) / 32
        let unit = Float(f.w) / 512            // a pixel at 512 px, in field pixels
        func at(_ a: [Float], _ x: Float, _ y: Float) -> Float {
            let fx = min(max(x - 0.5, 0), Float(f.w - 1)), fy = min(max(y - 0.5, 0), Float(f.h - 1))
            let x0 = Int(fx), y0 = Int(fy), x1 = min(x0 + 1, f.w - 1), y1 = min(y0 + 1, f.h - 1)
            let ax = fx - Float(x0), ay = fy - Float(y0)
            return (a[y0 * f.w + x0] * (1 - ax) + a[y0 * f.w + x1] * ax) * (1 - ay) + (a[y1 * f.w + x0] * (1 - ax) + a[y1 * f.w + x1] * ax) * ay
        }
        // Where each output pixel's backdrop comes from, in field pixels.
        func source(_ x: Int, _ y: Int) -> (Float, Float) {
            let fx = (Float(x) + 0.5) * sx, fy = (Float(y) + 0.5) * sy
            return (fx + at(f.dx, fx, fy), fy + at(f.dy, fx, fy))
        }
        for y in 0..<outH { for x in 0..<outW {
            let fx = (Float(x) + 0.5) * sx, fy = (Float(y) + 0.5) * sy
            let t = at(f.t, fx, fy)
            guard t > 0.1 else { continue }
            let dx = at(f.dx, fx, fy), dy = at(f.dy, fx, fy)
            let m = (dx * dx + dy * dy).squareRoot() / unit
            let bend = max(0, min(1, (m - 0.75) / 1.5))
            guard bend > 0 else { continue }
            let qx = fx + dx, qy = fy + dy
            // How fast the source moves per output pixel, along each of its axes.
            let (ax, ay) = source(x + 1, y), (bx, by) = source(x, y + 1)
            let gX = ((ax - qx) * (ax - qx) + (bx - qx) * (bx - qx)).squareRoot()   // |∇qx|
            let gY = ((ay - qy) * (ay - qy) + (by - qy) * (by - qy)).squareRoot()   // |∇qy|
            let tear = 6 * sx   // a jump of six unbent pixels in one: torn, not bent
            func line(_ q: Float, _ g: Float) -> Float {
                guard g > 0.0001, g < tear else { return 0 }
                let d = abs(q / cell - (q / cell).rounded()) * cell / g   // output pixels from the line
                return max(0, min(1, 1.1 - d))
            }
            let a = max(line(qx, gX), line(qy, gY)) * bend * min(1, t / 0.3)
            guard a > 0.002 else { continue }
            func base(_ ch: Int) -> Float {   // the icon here, bilinear
                let ux = min(max(fx - 0.5, 0), Float(under.w - 1)), uy = min(max(fy - 0.5, 0), Float(under.h - 1))
                let x0 = Int(ux), y0 = Int(uy), x1 = min(x0 + 1, under.w - 1), y1 = min(y0 + 1, under.h - 1)
                let ax = ux - Float(x0), ay = uy - Float(y0)
                return (under[x0, y0, ch] * (1 - ax) + under[x1, y0, ch] * ax) * (1 - ay) + (under[x0, y1, ch] * (1 - ax) + under[x1, y1, ch] * ax) * ay
            }
            let c = lineColour((base(0), base(1), base(2)))
            let o = (y * outW + x) * 4, k = 1 - a
            px[o] = c.0 * a + px[o] * k; px[o + 1] = c.1 * a + px[o + 1] * k
            px[o + 2] = c.2 * a + px[o + 2] * k; px[o + 3] = a + px[o + 3] * k
        } }
    }
}

extension RefractionField {
    /// A grid line's colour over `b` (sRGB 0…1): its inverse where that stands out by WCAG's 3:1 for graphics (chosen
    /// over cyan, which hardly showed on blue glass or a pale cloud, and over white or cyan lines with a dark edge,
    /// busy where the grid is dense; compared on Game Center, Maps and Weather), else black or white, whichever
    /// stands out more (one of them always reaches about 4.6:1). The inverse of a middle grey is the same grey; between
    /// 2:1 and 3:1 the two are mixed, so a line does not jump from one colour to the other across a gradient.
    static func lineColour(_ b: (Float, Float, Float)) -> (Float, Float, Float) {
        let b = (min(max(b.0, 0), 1), min(max(b.1, 0), 1), min(max(b.2, 0), 1))
        let inv = (1 - b.0, 1 - b.1, 1 - b.2)
        func lum(_ c: (Float, Float, Float)) -> Float {
            func l(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * l(c.0) + 0.7152 * l(c.1) + 0.0722 * l(c.2)
        }
        func ratio(_ x: Float, _ y: Float) -> Float { (max(x, y) + 0.05) / (min(x, y) + 0.05) }
        let lb = lum(b), r = ratio(lum(inv), lb)
        if r >= 3 { return inv }
        let mono: (Float, Float, Float) = ratio(1, lb) >= ratio(0, lb) ? (1, 1, 1) : (0, 0, 0)
        let k = max(0, min(1, r - 2))   // 1 at 3:1, 0 at 2:1 and below
        return (inv.0 * k + mono.0 * (1 - k), inv.1 * k + mono.1 * (1 - k), inv.2 * k + mono.2 * (1 - k))
    }
}

/// `vitro refraction`: each refracting glass group's bend, measured on the renderer (RefractionField).
extension CLI {
    static func refraction(_ o: inout Options, _ r: Report) throws {
        if let problem = GRRenderer.loadProblem() { throw Failure(message: problem) }
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        let name = name(of: url)
        let list = try appearances(o.value("appearance"), default: [.default])
        guard list.count == 1, let appearance = list.first else { throw Failure.usage("--appearance takes one appearance") }
        let platform = try platform(o.value("platform"), of: doc)
        let size = try o.number("size").map { Int($0) } ?? 512
        guard (256...2048).contains(size) else { throw Failure.usage("--size is 256…2048 pixels") }
        if let g = try generation(o.value("generation")) { doc.generation = g }
        let folder = outputURL(o.value("output"), default: name + " Refraction")
        // --raw (the app's canvas overlay): per group one file of half floats, w × h × (x, y, T), instead of the PNGs.
        let raw = o.flag("raw")
        try o.finish()

        doc = try plain(doc)
        let fileOrder = doc.groups.map(\.id)
        let (shown, names) = Passes.prepare(doc, appearance: appearance, platform: platform, tint: nil)
        guard !shown.groups.isEmpty else { throw Failure(message: "no groups are shown in \(appearance.title)") }
        let started = CFAbsoluteTimeGetCurrent()
        let (fields, icon, renders) = RefractionField.measure(shown, size: size)
        guard let icon else { throw Failure(message: "the renderer drew nothing") }
        let w = icon.width, h = icon.height
        let points = Float(shown.canvasWidth) / Float(w)   // canvas points a pixel

        try makeFolder(folder)
        for f in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where f.hasSuffix(".png") || f.hasSuffix(".f16") {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(f))
        }
        var groups: [[String: Any]] = []
        var lines: [String] = []
        var grid = [Float](repeating: 0, count: w * h * 4)
        let under = FloatPixels(Rasterizer.sdr(icon))   // the icon, for the lines' colours
        for (gi, (g, label)) in zip(shown.groups, names).enumerated() {
            var entry: [String: Any] = ["name": label, "index": fileOrder.firstIndex(of: g.id) ?? -1]
            guard let f = fields[gi] else {
                if RefractionField.refracts(g, in: shown) { lines.append("  \(label): could not be measured") }
                continue
            }
            // How far it bends, where it shows what is behind it.
            var m: [Float] = []
            for k in 0..<(w * h) where f.t[k] > 0.05 { let d = (f.dx[k] * f.dx[k] + f.dy[k] * f.dy[k]).squareRoot() * points; if d >= 1 { m.append(d) } }
            m.sort()
            let p99 = m.isEmpty ? 0 : m[min(m.count - 1, m.count * 99 / 100)]
            entry["bendsOver"] = m.count
            entry["medianBend"] = m.isEmpty ? 0 : Double(m[m.count / 2]).rounded()
            entry["mostBend"] = Double(p99).rounded()
            if raw {
                let file = "group-\(groups.count).f16"
                var v = [Float16](repeating: 0, count: w * h * 3)
                for i in 0..<(w * h) { v[i * 3] = Float16(f.dx[i]); v[i * 3 + 1] = Float16(f.dy[i]); v[i * 3 + 2] = Float16(f.t[i]) }
                try v.withUnsafeBytes { Data($0) }.write(to: folder.appendingPathComponent(file))
                entry["raw"] = file
            } else {
                let file = String(label.map { "/:\\".contains($0) ? "-" : $0 }) + " refraction.png"
                var e = [Float](repeating: 0, count: w * h * 3)
                for i in 0..<(w * h) { e[i * 3] = 0.5 + f.dx[i] * points / 512; e[i * 3 + 1] = 0.5 + f.dy[i] * points / 512; e[i * 3 + 2] = f.t[i] }
                try GlassMaps.writeRGB16(e, w: w, h: h, to: folder.appendingPathComponent(file))
                entry["file"] = file
                RefractionField.drawGrid(f, into: &grid, outW: w, outH: h, under: under)
            }
            lines.append(m.isEmpty ? "  \(label): bends nothing it shows (less than 1 pt)"
                         : String(format: "  %@: bends up to %.0f pt (median %.0f pt where it bends)", label, p99, m[m.count / 2]))
            groups.append(entry)
        }
        if raw, !fields.isEmpty {   // the icon as rendered, for the overlay's line colours: w × h × RGB half floats
            var v = [Float16](repeating: 0, count: w * h * 3)
            for i in 0..<(w * h) { for c in 0..<3 { v[i * 3 + c] = Float16(min(max(under.p[i * 4 + c], 0), 1)) } }
            try v.withUnsafeBytes { Data($0) }.write(to: folder.appendingPathComponent("icon.f16"))
            r.json["iconRaw"] = "icon.f16"
        }
        if !raw, !fields.isEmpty {   // the icon with every group's grid over it
            var base = under
            for i in 0..<(w * h) {
                let a = grid[i * 4 + 3]
                for c in 0..<3 { base.p[i * 4 + c] = grid[i * 4 + c] + base.p[i * 4 + c] * (1 - a) }
            }
            _ = Rasterizer.writePNG(Rasterizer.sdr(base.image()), to: folder.appendingPathComponent("Refraction grid.png"))
            let meta: [String: Any] = [
                "icon": url.path, "platform": platform.idiom, "generation": shown.generation, "appearance": cliName(appearance),
                "canvas": [w, h], "groupsInFile": fileOrder.count, "groupsBottomToTop": groups,
                "encoding": [
                    "refraction": "16-bit RGB: R = 0.5 + x / 512, G = 0.5 + y / 512, in canvas points (y down), from each pixel to where the glass takes what it shows there; B = how much of what is behind shows (0 where nothing was read)",
                    "grid": "the icon with a grid as each group's glass shows it, drawn where it bends",
                    "placement": "every file is the whole canvas, at X 0, Y 0",
                ] as [String: Any],
            ]
            try (jsonString(meta) + "\n").write(to: folder.appendingPathComponent("refraction.json"), atomically: true, encoding: .utf8)
        }
        let what = fields.isEmpty ? "no group refracts in \(appearance.title)" + (shown.generation == 26 ? " (generation 26 does not refract)" : "")
                                  : "\(plural(fields.count, "refracting group")) measured in \(folder.path)"
        r.say(what + " (\(w) px, \(renders) renders, " + String(format: "%.1f s)", CFAbsoluteTimeGetCurrent() - started))
        r.lines += lines
        if !fields.isEmpty { r.json["folder"] = folder.path }
        r.json["groups"] = groups
        r.json["canvas"] = [w, h]
        r.json["groupsInFile"] = fileOrder.count
        r.json["renders"] = renders
    }
}
