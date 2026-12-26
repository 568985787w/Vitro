import AppKit
import GlassRenderer

/// --stackcheck <file.icon> … [--appearances default,dark,…] [--out folder]: the exploded view's picture (`MeasuredStack`),
/// for each icon and appearance, and in Default and Dark for a scene with a wide canvas and chromatic dispersion and for
/// two of glows that add their light, over grey (where they end, the glow under them must not lose a line) and over white
/// (lighter than white, as a group above shows); and in all for icons of blended glass over glass, with a neutral shadow
/// and with one in its colour, in Default on a light background and a dark one (under blended glass its shadow shows);
/// and in Default for three groups of glass with the same outline on a red background, and for one that lets it through:
/// - laid flat, as its view shows it over grey, against the canvas's render over the same grey: little difference on
///   average, nothing drawn outside the icon; in Clear and Tinted hardly any pixel much lighter (glass edges keep their
///   dark outlines). Not at an icon's own outline: its rim is the bottom plane's, under the layers that reach it. In
///   Default and Dark, with what the canvas shows more (`MeasuredStack.rest`), the canvas's picture;
/// - in Clear and Tinted also over a strong colour in Display P3, as in a window on such a screen;
/// - turned with no space between the layers: still the flat picture, seen at an angle;
/// - with the Render pane's Refraction and Blur steps off (not in Tinted), against the canvas again;
/// - apart, nothing on a plane away from its layer (a highlight along the icon's outline went into every layer's picture);
/// - with the same outline, the dark band around the glass alone, too few pixels for the average: as dark as the canvas's,
///   not darker for each group, and as red; through the clear glass, its highlights alone: as red as the canvas's;
/// - under another light: measured quickly (while it turns) nearly, at half the resolution and in full, and once it rests
///   the same as measured afresh.
/// Measured without the plate step (`MeasuredStack.bleedSteps`), Clear Light must fail for one of the icons at least, or
/// the check no longer sees what it is for (an icon without dark glass edges shows no difference).
/// `--out`: the canvas's picture and the stack's side by side, and five times their difference.
extension SelfTest {
    static func runStackCheck() {
        guard let i = arguments.firstIndex(of: "--stackcheck") else { return }
        if let problem = GRRenderer.liveProblem() { print("FAIL \(problem)"); exit(3) }
        let wanted = value("--appearances").map { $0.split(separator: ",").compactMap { Appearance(rawValue: String($0)) } } ?? Appearance.allCases
        let out = value("--out").map { URL(fileURLWithPath: $0) }
        if let out { try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true) }
        var failed = false
        func check(_ name: String, _ ok: Bool, _ detail: String) {
            if !ok { failed = true }
            print("\(ok ? "ok" : "FAIL") \(name): \(detail)")
        }
        let grey = CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1), scale = 0.5   // (gray: 0.5 is another grey, 0.57 here)
        var most: Double?   // without the plate step

        enum Edges: String { case dark = "dark band", light = "highlights" }
        func run(_ d: SceneDocument, _ title: String, within limit: Double = 0.016, edges: Edges? = nil) {
            let mono = d.appearance.isMono
            let size = CGSize(width: d.previewCanvas.width * scale, height: d.previewCanvas.height * scale)
            func view(yaw: Double = 0, pitch: Double = 0, _ size: CGSize) -> ExplodeProjection {
                ExplodeProjection(canvas: d.previewCanvas, k: scale, center: CGPoint(x: size.width / 2, y: size.height / 2), yaw: yaw * .pi / 180, pitch: pitch * .pi / 180,
                                  spacing: 0, depths: ExplodedRenderer.layout(of: d).map(\.depth), distance: yaw == 0 ? 1e9 : 3.2 * d.previewCanvas.width * scale)
            }
            func request(_ d: SceneDocument, _ p: ExplodeProjection? = nil, _ viewport: CGSize? = nil) -> ExplodedRenderer.Request {
                var r = ExplodedRenderer.Request(document: d, projection: p ?? view(size), viewport: viewport ?? size, scale: scale, stage: grey)
                r.iconBackdrop = IconBackdrop(color: grey)
                return r
            }
            let engine = RenderEngine()
            engine.iconBackdrop = IconBackdrop(color: grey)
            func laid(_ px: FloatPixels, over stage: [CGFloat] = [0.5, 0.5, 0.5]) -> FloatPixels {   // (in floats: drawn into 8 bits the renders are tone mapped, `Rasterizer.sdr`)
                var out = px
                for j in stride(from: 0, to: px.p.count, by: 4) {
                    for c in 0..<3 { out.p[j + c] += (1 - px.p[j + 3]) * Float(stage[c]) }
                    out.p[j + 3] = 1
                }
                return out
            }
            func onCanvas(_ d: SceneDocument) -> (icon: FloatPixels, whole: FloatPixels)? {
                engine.render(d, scale: scale, cached: false).image.map { let px = FloatPixels($0); return (px, laid(px)) }
            }
            /// A frame as its view shows it.
            func shown(_ frame: ExplodedRenderer.Frame) -> FloatPixels? { frame.picture.flatMap(FloatPixels.init(raw:)).map { laid($0) } }
            guard let (shape, canvas) = onCanvas(d) else { check(title, false, "nothing drawn"); return }
            // Inside the icon, away from its outline: the render covers the pixels this far off in every direction too.
            let band = d.icon == nil ? 2 : shape.w / 40
            func all(_ x: Int, _ y: Int, by band: Int, _ covered: (Float) -> Bool) -> Bool {
                for (dx, dy) in [(0, -1), (0, 1), (-1, 0), (1, 0), (-1, -1), (1, -1), (-1, 1), (1, 1)] {
                    let u = x + dx * band, v = y + dy * band
                    guard u >= 0, v >= 0, u < shape.w, v < shape.h, covered(shape.p[(v * shape.w + u) * 4 + 3]) else { return false }
                }
                return true
            }
            /// Pixels more than 0.3 lighter than the canvas's, per 10,000, the mean difference, and the most drawn outside.
            func compare(_ frame: ExplodedRenderer.Frame, _ canvas: FloatPixels, over stage: [CGFloat] = [0.5, 0.5, 0.5]) -> (lighter: Double, mean: Double, outside: Float) {
                guard let picture = frame.picture.flatMap(FloatPixels.init(raw:)), case let px = laid(picture, over: stage),
                      px.p.count == canvas.p.count, shape.p.count == canvas.p.count, picture.p.count == canvas.p.count else { return (.infinity, .infinity, .infinity) }
                var n = 0, sum = 0.0, count = 0, outside: Float = 0
                let top = mono ? Float(MeasuredStack.lightest) : 1
                for y in 0..<px.h { for x in 0..<px.w {
                    let j = (y * px.w + x) * 4
                    if x > 1, y > 1, x < px.w - 2, y < px.h - 2, all(x, y, by: 2, { $0 < 0.001 }) { outside = max(outside, picture.p[j + 3]) }
                    guard all(x, y, by: band, { $0 > 0.99 }) else { continue }
                    var off: Float = 0, lighter: Float = 0
                    for c in 0..<3 {   // (as light as each is shown)
                        let v = min(max(px.p[j + c], 0), top) - min(max(canvas.p[j + c], 0), top)
                        off += abs(v) / 3
                        lighter = max(lighter, v)
                    }
                    if lighter > 0.3 { n += 1 }
                    sum += Double(off)
                    count += 1
                } }
                return (Double(n) / Double(px.w * px.h) * 10_000, sum / Double(max(count, 1)), outside)
            }
            let renderer = ExplodedRenderer()
            let flat = renderer.render(request(d)), found = compare(flat, canvas)
            check(title, mono ? found.lighter < 4 && found.mean < 0.006 : found.mean < limit,
                  String(format: "%.2f of 10,000 pixels much lighter than the canvas, %.4f off on average", found.lighter, found.mean))
            check("\(title), outside the icon", found.outside < 0.01, String(format: "%.3f at most", found.outside))
            func write(_ name: String, _ made: [FloatPixels?]) {   // side by side, and five times what each is off the first
                guard let first = made.first ?? nil else { return }
                let pictures = made + made.dropFirst().map { other -> FloatPixels? in
                    guard var px = other, px.p.count == first.p.count else { return nil }
                    for j in px.p.indices { px.p[j] = j % 4 == 3 ? 1 : abs(px.p[j] - first.p[j]) * 5 }
                    return px
                }
                guard let out, let ctx = Rasterizer.context(size.width * Double(pictures.count), size.height) else { return }
                for (n, px) in pictures.enumerated() {
                    if let image = px?.image() { ctx.draw(Rasterizer.sdr(image), in: CGRect(origin: CGPoint(x: size.width * Double(n), y: 0), size: size)) }
                }
                if let sheet = ctx.makeImage() { _ = Rasterizer.writePNG(sheet, to: out.appendingPathComponent("\(name).png")) }
            }
            write(title, [canvas, shown(flat)])
            if let edges, let px = shown(flat), px.p.count == canvas.p.count {
                let k = edges == .dark ? 0 : 1, ground = canvas[canvas.w / 6, canvas.h / 2, k]
                var sum: Float = 0, count = 0
                for y in canvas.h / 6..<canvas.h * 5 / 6 { for x in canvas.w / 6..<canvas.w * 5 / 6 where edges == .dark ? canvas[x, y, k] < ground - 0.04 : canvas[x, y, k] > ground + 0.04 {
                    for c in 0..<3 { sum += abs(min(max(px[x, y, c], 0), 1) - min(max(canvas[x, y, c], 0), 1)) / 3 }
                    count += 1
                } }
                let mean = sum / Float(max(count, 1))
                check("\(title), \(edges.rawValue)", count > 200 && mean < (edges == .dark ? 0.03 : 0.01), String(format: "%.3f off on average, in %d pixels", mean, count))
            }
            if mono {   // (the system's blend mixes the colours of what is behind)
                let orange = CGColor(srgbRed: 0.85, green: 0.4, blue: 0.1, alpha: 1), space = CGColorSpace(name: CGColorSpace.displayP3)!
                var r = request(d)
                r.stage = orange
                r.iconBackdrop = IconBackdrop(color: orange, space: space)
                engine.iconBackdrop = r.iconBackdrop
                let made = engine.render(d, scale: scale, cached: false).image.flatMap(RenderEngine.surface)   // (in that space too)
                let frame = renderer.render(r), stage = orange.converted(to: space, intent: .defaultIntent, options: nil)!.components!
                engine.iconBackdrop = IconBackdrop(color: grey)
                if let canvas = made.flatMap(FloatPixels.init(raw:)) {
                    let mean = compare(frame, laid(canvas, over: stage), over: stage).mean
                    write("\(title), over a colour", [laid(canvas, over: stage), frame.picture.flatMap(FloatPixels.init(raw:)).map { laid($0, over: stage) }])
                    check("\(title), over a colour", mean < 0.006, String(format: "%.4f off on average", mean))
                } else { check("\(title), over a colour", false, "nothing drawn") }
            } else {
                var whole = request(d)
                whole.measuresRest = true
                whole.rest = 1
                let frame = renderer.render(whole), mean = compare(frame, canvas).mean
                write("\(title), as the canvas shows it", [canvas, shown(frame)])
                check("\(title), as the canvas shows it", mean < 0.002, String(format: "%.4f off on average", mean))
            }

            // Turned.
            guard let flatShown = shown(flat) else { return }
            let room = CGSize(width: size.width * 1.25, height: size.height * 1.25)
            for (yaw, pitch) in [(-28.0, 16.0), (50.0, -30.0)] {
                let p = view(yaw: yaw, pitch: pitch, room)
                guard let turned = shown(renderer.render(request(d, p, room))) else { check("\(title), turned", false, "nothing drawn"); continue }
                var sum = 0.0, count = 0
                for y in 0..<turned.h { for x in 0..<turned.w {
                    guard let q = p.unproject(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5), plane: 0) else { continue }
                    let u = q.x * scale - 0.5, v = q.y * scale - 0.5
                    guard u > 0, v > 0, u < 1e5, v < 1e5 else { continue }
                    let a = Int(u), b = Int(v)
                    guard a > band, b > band, a < shape.w - band, b < shape.h - band, all(a, b, by: band, { $0 > 0.99 }) else { continue }
                    let s = Float(u - Double(a)), t = Float(v - Double(b))
                    for c in 0..<3 {
                        let there = (flatShown[a, b, c] * (1 - s) + flatShown[a + 1, b, c] * s) * (1 - t) + (flatShown[a, b + 1, c] * (1 - s) + flatShown[a + 1, b + 1, c] * s) * t
                        sum += Double(abs(turned[x, y, c] - there)) * 2 / 3
                    }
                    count += 1
                } }
                let mean = sum / Double(max(count, 1))
                check("\(title), turned \(Int(yaw))°, \(Int(pitch))°", count > 0 && mean < (mono ? 0.01 : 0.016), String(format: "%.4f off the flat picture seen at an angle", mean))
            }

            // Apart, with the layers shrunk to the middle: nothing around them but the bottom plane.
            if d.icon != nil {
                var small = d, bare = d
                for g in small.groups.indices { small.groups[g].scale *= 0.05 }
                bare.groups = []
                var p = view(room)
                (p.spacing, p.distance) = (0.15 * size.width, 3.2 * size.width)
                let frame = renderer.render(request(small, p, room)), empty = renderer.render(request(bare, p, room))
                if let a = shown(frame), let b = shown(empty), a.p.count == b.p.count {
                    var most: Float = 0
                    for y in 0..<a.h { for x in 0..<a.w where abs(x - a.w / 2) > a.w / 4 || abs(y - a.h / 2) > a.h / 4 {
                        for c in 0..<3 { most = max(most, abs(a[x, y, c] - b[x, y, c])) }
                    } }
                    check("\(title), planes empty", most < 0.01, String(format: "%.4f at most away from the layers", most))
                    write("\(title), planes empty", [a])
                } else { check("\(title), planes empty", false, "nothing drawn") }
            }

            // Under another light.
            var lit = d
            lit.lightAngle += 1.2
            var turning = request(lit)
            (turning.moving, turning.halvesLight) = (true, true)
            func off(_ a: FloatPixels, _ b: FloatPixels) -> Double { zip(a.p, b.p).reduce(0) { $0 + Double(abs($1.0 - $1.1)) } / Double(a.w * a.h) }
            // (Turned there: the frame before was made under nearly the same light.)
            turning.document.lightAngle -= 0.03
            _ = renderer.render(turning)
            turning.document.lightAngle = lit.lightAngle
            let halved = shown(renderer.render(turning))
            // (In full, each of its two renders made once under this light and once before.)
            turning.halvesLight = false
            turning.document.lightAngle -= 0.03
            _ = renderer.render(turning)
            turning.document.lightAngle = lit.lightAngle
            let full = shown(renderer.render(turning))
            if let quick = halved, let full, let rests = shown(renderer.render(request(lit))), let afresh = shown(ExplodedRenderer().render(request(lit))) {
                write("\(title), another light", [afresh, rests, quick, full])
                let limit = d.icon == nil ? 0.015 : mono ? 0.008 : 0.005
                check("\(title), another light", off(quick, afresh) < limit && off(full, afresh) < limit && off(rests, afresh) < (mono ? 0.0015 : 0.002),
                      String(format: "%.5f off while it turns, %.5f in full, %.5f at rest (the light changes %.5f)", off(quick, afresh), off(full, afresh), off(rests, afresh), off(flatShown, afresh)))
            } else { check("\(title), another light", false, "nothing drawn") }

            if d.appearance == .clear, d.icon != nil {
                MeasuredStack.leavesPlateStepOut = true
                let without = compare(ExplodedRenderer().render(request(d)), canvas).lighter
                MeasuredStack.leavesPlateStepOut = false
                if without.isFinite { most = max(most ?? 0, without) }
            }
            if d.appearance == .clear || !mono {
                // The Render pane's Refraction and Blur steps off: the glass shows what is below as it is.
                var plain = d
                plain.refractionStep = false
                plain.blurStep = false
                let off = onCanvas(plain).map { compare(renderer.render(request(plain)), $0.whole).mean } ?? .infinity
                check("\(title), Refraction and Blur off", off < (mono ? 0.006 : 0.016), String(format: "%.4f off on average", off))
            }
        }

        for path in arguments[(i + 1)...].prefix(while: { !$0.hasPrefix("-") }) {
            let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            guard let icon = try? IconFile.read(URL(fileURLWithPath: path)) else { check(name, false, "could not be read"); continue }
            for appearance in wanted {
                autoreleasepool {
                    var d = icon
                    d.appearance = appearance
                    d.showCurrent()
                    run(d, "\(name), \(appearance.title)")
                }
            }
        }
        func blended(_ mode: BlendMode, on ground: RGBA) -> SceneDocument {
            func glass(_ name: String, _ x: Double, _ y: Double, _ side: Double, _ colour: RGBA, _ shadow: ShadowKind, _ mode: BlendMode) -> GroupModel {
                var l = LayerModel(name: name, kind: .shape, x: x, y: y, width: side, height: side, radius: 80)
                l.fill = Fill(kind: .solid, color: colour)
                var g = GroupModel(name: name, layers: [l])
                (g.blendMode, g.shadow, g.shadowOpacity, g.translucencyOn, g.refractionOn, g.blurOn) = (mode, shadow, 1, false, false, false)
                return g
            }
            var d = IconFile.newDocument()
            d.background = Fill(kind: .solid, color: ground)
            d.groups = [glass("Below", 420, 420, 480, RGBA(r: 0.9, g: 0.5, b: 0.2), .neutral, .normal),
                        glass("Colour", 640, 380, 420, RGBA(r: 0.7, g: 0.75, b: 0.3), .chromatic, mode),
                        glass("Neutral", 400, 680, 420, RGBA(r: 0.3, g: 0.5, b: 0.8), .neutral, mode)]
            return d
        }
        // (Only Default draws the icon's own background.)
        let light = RGBA(r: 0.45, g: 0.55, b: 0.65), dark = RGBA(r: 0.1, g: 0.12, b: 0.18)
        for appearance in wanted {
            for mode in [BlendMode.multiply, .overlay, .plusLighter] {
                for (name, ground) in appearance == .default ? [("light", light), ("dark", dark)] : [("its background", light)] {
                    autoreleasepool {
                        var d = blended(mode, on: ground)
                        d.appearance = appearance
                        run(d, "\(mode.title) over glass on \(name), \(appearance.title)", within: 0.005)
                    }
                }
            }
        }
        if wanted.contains(.default) {
            var d = blended(.normal, on: RGBA(r: 0.85, g: 0.25, b: 0.2))
            for i in d.groups.indices {
                (d.groups[i].shadow, d.groups[i].layers[0].fill.color) = (.off, RGBA(r: 1, g: 1, b: 1))
                (d.groups[i].layers[0].x, d.groups[i].layers[0].y) = (512, 512)
                (d.groups[i].layers[0].width, d.groups[i].layers[0].height) = (480, 480)
            }
            run(d, "glass on glass, Default", within: 0.005, edges: .dark)
            // (Filled with the background's colour, nothing but its edges differs from it.)
            d.groups = [d.groups[0]]
            d.background.color = RGBA(r: 0.5, g: 0.15, b: 0.1)
            d.groups[0].layers[0].fill.color = RGBA(r: 0.5, g: 0.15, b: 0.1, a: 0.1)
            run(d, "clear glass, Default", within: 0.005, edges: .light)
        }
        if let most { check("without the plate step", most > 10, String(format: "%.1f of 10,000 (must be many)", most)) }

        for appearance in wanted where !appearance.isMono {
            var d = splitScene()
            d.groups[3].renderer = nil   // (System Glass: --explodeglass)
            d.groups[5].dispersion = 0.6
            d.appearance = appearance
            run(d, "a scene, \(appearance.title)")

            func glow(_ name: String, _ x: Double, _ colour: RGBA, to end: Double) -> LayerModel {
                var l = LayerModel(name: name, kind: .shape, x: x, y: 540, width: 700, height: 600, radius: 0)
                l.glass = false
                l.blendMode = .plusLighter
                l.fill = Fill(kind: end == colour.a ? .solid : .gradient, color: colour, color2: RGBA(r: colour.r, g: colour.g, b: colour.b, a: end))
                return l
            }
            // The faintest end of a glow over another; a colour whose red is below 0 (added to the scene, it takes none away).
            var glows = GroupModel(name: "Glows", layers: [glow("Beyond sRGB", 1500, RGBA(r: -0.3, g: 0.4, b: 0.5), to: 1), glow("Glow", 700, RGBA(r: 0.05, g: 0.75, b: 0.95), to: 0),
                                                           glow("Faint", 500, RGBA(r: 0.05, g: 0.75, b: 0.95, a: 0.01), to: 0.01)])
            glows.layers[0].blendMode = .normal
            glows.layers[2].opacity = 0.2
            glows.blendMode = .plusLighter
            (glows.translucencyOn, glows.translucency, glows.specular, glows.shadow) = (true, 0.4, .off, .off)
            d.groups = [glows]
            d.background = Fill(kind: .solid, color: RGBA(r: 0.4, g: 0.4, b: 0.4))
            run(d, "glows, \(appearance.title)", within: 0.0015)

            // A glow over white is lighter than white, which shows where a group above it darkens (left) or is cut to white
            // (right); a group that adds its light and lets some of what is below through, with a layer half over another.
            func part(_ name: String, _ x: Double, _ y: Double, _ mode: BlendMode, _ layers: [LayerModel]) -> GroupModel {
                var g = GroupModel(name: name, layers: layers.map { l in
                    var l = l
                    (l.x, l.y, l.width, l.height) = (x, y, 500, 300)
                    return l
                })
                (g.blendMode, g.specular, g.shadow) = (mode, .off, .off)
                return g
            }
            let blue = RGBA(r: 0, g: 0.41, b: 0.794), white = RGBA(r: 1, g: 1, b: 1)
            func plain(_ colour: RGBA, _ opacity: Double = 1) -> LayerModel {
                var l = glow("Plain", 0, colour, to: 1)
                (l.blendMode, l.opacity) = (.normal, opacity)
                return l
            }
            var half = part("Added", 1550, 540, .plusLighter, [plain(white), plain(blue, 0.5)]), lit = part("Lit", 500, 540, .normal, [plain(white), glow("Glow", 0, blue, to: 1)])
            (half.translucencyOn, half.translucency) = (true, 0.5)
            for i in lit.layers.indices { (lit.layers[i].width, lit.layers[i].height) = (900, 800) }
            lit.layers[1].opacity = 0.48
            d.groups = [lit, half, part("Soft", 700, 700, .softLight, [plain(RGBA(r: 0.1, g: 0.6, b: 0.9))]), part("Darker", 300, 400, .plusDarker, [plain(RGBA(r: 0.1, g: 0.6, b: 1))])]
            run(d, "light over white, \(appearance.title)", within: 0.0003)
        }
        exit(failed ? 1 : 0)
    }
}

extension FloatPixels {
    /// A half-float surface's own values, no colour management.
    init?(raw s: IOSurface) {
        guard s.bytesPerElement == 8 else { return nil }
        self.init(w: s.width, h: s.height)
        s.lock(options: .readOnly, seed: nil)
        defer { s.unlock(options: .readOnly, seed: nil) }
        for y in 0..<h {
            let row = (s.baseAddress + y * s.bytesPerRow).assumingMemoryBound(to: Float16.self)
            for x in 0..<(w * 4) { p[y * w * 4 + x] = Float(row[x]) }
        }
    }
}
