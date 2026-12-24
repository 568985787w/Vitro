import AppKit
import GlassRenderer

/// Command-line hooks for checking the app without a person at the mouse.
///   --snapshot out.png [--scale S] [--clear] [--bench N] [--notext]   render headlessly and exit
///   --selftest [--clear] [--nosel] [--fade direction]                                    animate the window for 4 s, print stats, exit
enum SelfTest {
    static var arguments: [String] { CommandLine.arguments }
    private static var activity: NSObjectProtocol?

    static func value(_ flag: String) -> String? {
        guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    static func sampleDocument() -> SceneDocument {
        var doc = SceneDocument.starter()
        if !arguments.contains("--notext") {
            doc.groups.append(GroupModel(name: "Text", layers: [LayerModel(name: "Text", kind: .text, x: 960, y: 860)]))
        }
        if let list = value("--svg") {   // --svg a.svg,b.svg: one group of vector layers instead of the sample
            var group = GroupModel(name: "SVG")
            for path in list.split(separator: ",") {
                if let svg = try? SVGDocument.load(URL(fileURLWithPath: String(path))) {
                    let made = SVGLayers.make(svg, canvas: doc.canvas)
                    group.layers += made.layers
                    group.crossings = made.crossings
                }
            }
            if let s = value("--crossings").flatMap(CrossingStyle.init(rawValue:)) { group.crossings = s }
            group.translucency = 0.6
            doc.groups = [group]
        }
        if arguments.contains("--clear") { doc.appearance = .clear; doc.showCurrent() }
        if let a = value("--lightAngle").flatMap(Double.init) { doc.lightAngle = a }
        if let d = value("--fade").flatMap(TranslucencyDirection.init(rawValue:)) {   // --fade bottomToTop etc.
            doc.groups[0].translucency = 1
            doc.groups[0].fade.direction = d
        }
        if let y = value("--capsuleY").flatMap(Double.init) {   // e.g. 1000: the capsule runs past the bottom
            doc.groups[0].layers[0].y = y
            doc.groups[0].refractionOn = true
        }
        if let c = value("--curve").flatMap(FadeCurve.Preset.init(rawValue:)) {   // --curve easeIn etc.
            doc.groups[0].translucency = 1
            doc.groups[0].fade.curve = c == .custom ? FadeCurve(x1: 0.1, y1: 0.8, x2: 0.5, y2: 0.2) : c.curve
        }
        return doc
    }

    /// --fadecheck [dir]: compare the translucency blend with the renderer's own top-to-bottom fade (default,
    /// clear, generation 26), time it, and write one PNG per direction into dir.
    /// --lendcheck [dir]: generation 26 with 27's refraction. The blend itself (N27 + (R27 − N27) gives back R27), the
    /// cases where it must change nothing, how far the result is from 26 and from 27, the render cost, and PNGs.
    static func runLendCheck() {
        if let problem = GRRenderer.loadProblem() { print(problem); exit(3) }
        let engine = RenderEngine()
        func diff(_ a: CGImage?, _ b: CGImage?) -> (mean: Double, max: Double) {
            guard let x = a.flatMap(HalfImage.init), let y = b.flatMap(HalfImage.init), x.width == y.width, x.height == y.height else { return (.nan, .nan) }
            var sum = 0.0, top = 0.0
            for j in 0..<x.height { for i in 0..<x.width {
                let d = x.pixel(i, j) - y.pixel(i, j); let e = Double(max(abs(d.x), abs(d.y), abs(d.z), abs(d.w))); sum += e; top = max(top, e) } }
            return (sum / Double(x.width * x.height), top)
        }
        var doc = SceneDocument.starter()
        for gi in doc.groups.indices { doc.groups[gi].refractionOn = true; doc.groups[gi].refractionStrength = 0.8; doc.groups[gi].refractionHeight = 0.7 }
        if arguments.contains("--capsule-over-text") {   // the capsule moved over the test card's text, light at 4°
            doc.groups[0].layers[0].x = 614; doc.groups[0].layers[0].y = 873; doc.lightAngle = 4 * .pi / 180
            doc.groups[0].refractionStrength = 0.7; doc.groups[0].refractionHeight = 0.6
        }
        _ = engine.render(doc, scale: 0.5, cached: false); _ = engine.render(doc, scale: 0.5, cached: false)   // warm up
        var d26 = doc; d26.generation = 26
        var lent = d26; lent.refractionFrom27 = true
        let g = engine.render(d26, scale: 0.5, cached: false)
        let t0 = CFAbsoluteTimeGetCurrent()
        let l = engine.render(lent, scale: 0.5, cached: false)
        let lentMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        let t1 = CFAbsoluteTimeGetCurrent()
        _ = engine.render(d26, scale: 0.5, cached: false)
        let plainMs = (CFAbsoluteTimeGetCurrent() - t1) * 1000
        var d27 = doc; d27.generation = 27
        let r = engine.render(d27, scale: 0.5, cached: false)
        var n27 = d27; n27.refractionStep = false
        let n = engine.render(n27, scale: 0.5, cached: false)
        // The blend on 27 itself: N + (R − N) = R.
        let identity = diff(n.image.flatMap { nImage in r.image.flatMap { RenderEngine.addDifference(nImage, $0, nImage) } }, r.image)
        // Must change nothing: no group refracts; generation 27 with the option on.
        var noRefraction = lent; for gi in noRefraction.groups.indices { noRefraction.groups[gi].refractionOn = false }
        var plainNoRefraction = d26; for gi in plainNoRefraction.groups.indices { plainNoRefraction.groups[gi].refractionOn = false }
        // (Each rendered twice: the first render of a scene after other scenes sometimes differs very slightly, up to
        // 0.013 here; the second is stable.)
        _ = engine.render(noRefraction, scale: 0.5, cached: false)
        let noRefractionImage = engine.render(noRefraction, scale: 0.5, cached: false).image
        _ = engine.render(plainNoRefraction, scale: 0.5, cached: false)
        let same1 = diff(noRefractionImage, engine.render(plainNoRefraction, scale: 0.5, cached: false).image)
        var lent27 = d27; lent27.refractionFrom27 = true
        let same2 = diff(engine.render(lent27, scale: 0.5, cached: false).image, r.image)
        print(String(format: "blend on 27 (N + (R − N) vs R): max %.4f", identity.max))
        print(String(format: "no group refracts: max %.4f · option in 27: max %.4f", same1.max, same2.max))
        let toPlain = diff(l.image, g.image), to27 = diff(l.image, r.image), plainTo27 = diff(g.image, r.image)
        print(String(format: "26 + 27 refraction vs 26: mean %.4f max %.3f · vs 27: mean %.4f max %.3f (26 vs 27: mean %.4f max %.3f)",
                     toPlain.mean, toPlain.max, to27.mean, to27.max, plainTo27.mean, plainTo27.max))
        print(String(format: "render 960×540: 26 %.1f ms · 26 + 27 refraction %.1f ms", plainMs, lentMs))
        // The blend alone, at the self-test's preview size (1440 × 810).
        do {
            let big = { (d: SceneDocument) in engine.render(d, scale: 0.75, cached: false).image! }
            var g0 = d26; g0.refractionStep = false
            let gb = big(g0), rb = big(d27), nb = big(n27)
            var times: [Double] = []
            for _ in 0..<10 { let t = CFAbsoluteTimeGetCurrent(); _ = RenderEngine.addDifference(gb, rb, nb); times.append((CFAbsoluteTimeGetCurrent() - t) * 1000) }
            print(String(format: "blend 1440×810: median %.1f ms", times.sorted()[5]))
            // A refraction drag at that size: the kept G and N, R rendered each frame; against 26 alone and 27 alone.
            func drag(_ base: SceneDocument) -> String {
                var ms: [Double] = []
                for k in 0..<20 {
                    var d = base; d.groups[0].refractionStrength = 0.4 + 0.02 * Double(k)
                    let t = CFAbsoluteTimeGetCurrent(); _ = engine.render(d, scale: 0.75, cached: true); ms.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
                }
                return String(format: "first %.1f · median %.1f · max %.1f ms", ms[0], ms.sorted()[10], ms.max()!)
            }
            print("refraction drag 1440×810 — 26 + 27: \(drag(lent)) | 26: \(drag(d26)) | 27: \(drag(d27))")
        }
        // The kept G and N: after a render, a new refraction strength / height reuses them (only R is rendered); the
        // result must equal a fresh engine's. Moving the layer must render all three again.
        var cacheOK = true
        do {
            let fresh = RenderEngine()
            _ = fresh.render(lent, scale: 0.5, cached: true); _ = fresh.render(lent, scale: 0.5, cached: true)   // warm up
            _ = engine.render(lent, scale: 0.5, cached: true)
            var tuned = lent; tuned.groups[0].refractionStrength = 0.35; tuned.groups[0].refractionHeight = 0.9
            var moved = tuned; moved.groups[0].layers[0].x += 30
            for (label, d) in [("refraction changed", tuned), ("layer moved", moved)] {
                let t = CFAbsoluteTimeGetCurrent()
                let a = engine.render(d, scale: 0.5, cached: true)
                let ms = (CFAbsoluteTimeGetCurrent() - t) * 1000
                let other = RenderEngine()
                _ = other.render(d, scale: 0.5, cached: false); _ = other.render(d, scale: 0.5, cached: false)
                let b = other.render(d, scale: 0.5, cached: false)
                let e = diff(a.image, b.image)
                if e.max != 0 { cacheOK = false }
                print(String(format: "kept G, N: %@ · %.1f ms · vs fresh max %.4f", label, ms, e.max))
            }
        }
        // Overshoot: the blend outside the range of both 26 and 27 by more than 0.05 (the dark rims).
        var g0 = d26; g0.refractionStep = false   // the blend starts from 26 with refraction off
        let gNoRefraction = engine.render(g0, scale: 0.5, cached: false)
        if let gi = gNoRefraction.image.flatMap(HalfImage.init), let li = l.image.flatMap(HalfImage.init), let ri = r.image.flatMap(HalfImage.init) {
            var over: [(Float, Int, Int)] = []
            for j in 0..<li.height { for i in 0..<li.width {
                let a = gi.pixel(i, j), b = ri.pixel(i, j), o = li.pixel(i, j)
                let lo = pointwiseMin(a, b), hi = pointwiseMax(a, b)
                let e = max((lo - o).max(), (o - hi).max())
                if e > 0.05 { over.append((e, i, j)) } } }
            over.sort { $0.0 > $1.0 }
            print("overshoot > 0.05: \(over.count) px; worst:", over.prefix(4).map { String(format: "(%d,%d) %.2f 26=%@ 27=%@ blend=%@", $0.1, $0.2, $0.0, "\(gi.pixel($0.1, $0.2))", "\(ri.pixel($0.1, $0.2))", "\(li.pixel($0.1, $0.2))") })
        }
        print("lend check \(identity.max < 0.002 && same1.max == 0 && same2.max == 0 && cacheOK ? "PASS" : "FAIL")")
        if let dir = value("--lendcheck").map({ URL(fileURLWithPath: $0) }), !dir.path.hasPrefix("-") {
            for (name, f) in [("26", g), ("26-with-27-refraction", l), ("27", r), ("27-no-refraction", n)] { if let im = f.image { _ = Rasterizer.writePNG(im, to: dir.appendingPathComponent("lend-\(name).png")) } }
        }
    }

    /// --stepcheck: the renderer's glass step (0x200) off against Refraction and Blur both at 0, per generation and
    /// appearance, and what each of the two changes on its own. The Render pane's Refraction and Blur switches rely on
    /// the first being equal.
    static func runStepCheck() {
        if let problem = GRRenderer.loadProblem() { print(problem); exit(3) }
        let engine = RenderEngine()
        func diff(_ a: RenderedFrame, _ b: RenderedFrame) -> (mean: Double, max: Double) {
            guard let x = a.image.flatMap(HalfImage.init), let y = b.image.flatMap(HalfImage.init), x.width == y.width, x.height == y.height else { return (.nan, .nan) }
            var sum = 0.0, top = 0.0
            for j in 0..<x.height { for i in 0..<x.width {
                let d = x.pixel(i, j) - y.pixel(i, j); let e = Double(max(abs(d.x), abs(d.y), abs(d.z), abs(d.w))); sum += e; top = max(top, e) } }
            return (sum / Double(x.width * x.height), top)
        }
        var doc = SceneDocument.starter()
        for gi in doc.groups.indices {
            doc.groups[gi].blurOn = true; doc.groups[gi].blur = 0.5
            doc.groups[gi].refractionOn = true; doc.groups[gi].refractionStrength = 0.7; doc.groups[gi].refractionHeight = 0.6
        }
        _ = engine.render(doc, scale: 0.5, cached: false)   // warm up (the first renders differ very slightly)
        for generation in [27, 26, 0] { for appearance in [Appearance.default, .dark, .clear] {
            var d = doc; d.generation = generation; d.appearance = appearance
            let full = engine.render(d, scale: 0.5, cached: false)
            var stepOff = d; stepOff.steps &= ~0x200
            var zeroed = d, noBlur = d, noRefraction = d
            for gi in d.groups.indices {
                zeroed.groups[gi].blurOn = false; zeroed.groups[gi].refractionOn = false
                noBlur.groups[gi].blurOn = false
                noRefraction.groups[gi].refractionOn = false
            }
            let a = diff(engine.render(stepOff, scale: 0.5, cached: false), engine.render(zeroed, scale: 0.5, cached: false))
            let b = diff(full, engine.render(noBlur, scale: 0.5, cached: false))
            let r = diff(full, engine.render(noRefraction, scale: 0.5, cached: false))
            var splitR = d; splitR.refractionStep = false
            var splitB = d; splitB.blurStep = false
            let sr = diff(engine.render(splitR, scale: 0.5, cached: false), engine.render(noRefraction, scale: 0.5, cached: false))
            let sb = diff(engine.render(splitB, scale: 0.5, cached: false), engine.render(noBlur, scale: 0.5, cached: false))
            print(String(format: "gen %2d %-7@  step off vs both 0: mean %.5f max %.4f | blur adds: max %.3f | refraction adds: max %.3f | split switches vs 0: %.4f %.4f",
                         generation, appearance.rawValue, a.mean, a.max, b.max, r.max, sr.max, sb.max))
        } }
        // How the split switches are stored: both off is the glass step off, as before the split.
        var d = SceneDocument.starter()
        let all = d.steps
        d.refractionStep = false; let r1 = d.steps == all | SceneDocument.Steps.refractionOff
        d.blurStep = false; let r2 = d.steps == all & ~SceneDocument.Steps.glass
        d.refractionStep = true; let r3 = d.steps == all | SceneDocument.Steps.blurOff && d.refractionStep && !d.blurStep
        d.blurStep = true; let r4 = d.steps == all
        var old = SceneDocument.starter(); old.steps &= ~0x200   // a scene saved before the split
        let r5 = !old.refractionStep && !old.blurStep
        print("split steps storage \([r1, r2, r3, r4, r5].allSatisfy { $0 } ? "PASS" : "FAIL") \([r1, r2, r3, r4, r5])")
    }

    static func runFadeCheck() {
        if let problem = GRRenderer.loadProblem() { print(problem); exit(3) }
        let engine = RenderEngine()
        func error(_ a: CGImage, _ b: CGImage) -> (mean: Double, max: Double) {
            guard let x = HalfImage(a), let y = HalfImage(b), x.width == y.width, x.height == y.height else { return (.nan, .nan) }
            var sum = 0.0, top = 0.0
            for j in stride(from: 0, to: x.height, by: 1) { for i in stride(from: 0, to: x.width, by: 1) {
                let d = x.pixel(i, j) - y.pixel(i, j); let e = Double(max(abs(d.x), abs(d.y), abs(d.z))); sum += e; top = max(top, e) } }
            return (sum / Double(x.width * x.height), top)
        }
        // The pass cache: after a render of the same scene, a new curve / direction / range / value reuses passes A and R;
        // the result must equal a render without the cache. A change elsewhere (a layer moved, the light) must not reuse them.
        do {
            var doc = SceneDocument.starter()
            doc.groups[0].translucency = 0.8
            doc.groups[0].fade = TranslucencyFade(direction: .bottomToTop, start: 0, end: 1, curve: FadeCurve.Preset.easeInOut.curve)
            let warm = RenderEngine()
            // The first renders in a process come out very slightly different from later ones (up to 0.035, mean 0.0001),
            // so warm up before the passes that get reused.
            FadeCompositor.cachesPasses = false
            _ = warm.render(doc, scale: 0.5, cached: false); _ = warm.render(doc, scale: 0.5, cached: false)
            FadeCompositor.cachesPasses = true
            _ = warm.render(doc, scale: 0.5, cached: false)
            var edits: [(String, SceneDocument)] = []
            var e = doc; e.groups[0].fade.curve = FadeCurve(x1: 0.1, y1: 0.9, x2: 0.3, y2: 1); edits.append(("curve", e))
            e.groups[0].fade.direction = .outsideIn; edits.append(("direction", e))
            e.groups[0].fade.start = 0.25; e.groups[0].fade.end = 0.7; edits.append(("range", e))
            e.groups[0].translucency = 0.4; edits.append(("value", e))
            e.groups[0].layers[0].x += 40; edits.append(("layer moved", e))
            e.lightAngle += 0.6; edits.append(("light", e))
            var worst = 0.0, hits = 0
            for (label, d) in edits {
                FadeCompositor.cachesPasses = true
                let cachedFrame = warm.render(d, scale: 0.5, cached: false)
                FadeCompositor.cachesPasses = false
                let fresh = RenderEngine().render(d, scale: 0.5, cached: false)
                FadeCompositor.cachesPasses = true
                guard let x = cachedFrame.image, let y = fresh.image else { print("pass cache: \(label) render failed"); continue }
                let reused = cachedFrame.renderMs == 0
                if reused { hits += 1 }
                let err = error(x, y)
                worst = max(worst, err.max)
                print(String(format: "pass cache: %@ %@ · vs fresh mean %.5f max %.4f", label, reused ? "reused A, R" : "rendered", err.mean, err.max))
            }
            print("pass cache \(worst == 0 && hits == 4 ? "PASS" : "FAIL"): reused \(hits) of 6 (expected the first 4), worst difference \(worst)")
        }
        for (name, appearance, generation) in [("default 27", Appearance.default, 27), ("clear 27", .clear, 27), ("default 26", .default, 26)] {
            var doc = SceneDocument.starter()
            doc.appearance = appearance; doc.generation = generation
            doc.groups[0].translucency = 0.8
            FadeCompositor.forceSynthesis = false
            let native = engine.render(doc, scale: 0.5, cached: false)
            FadeCompositor.forceSynthesis = true
            let synth = engine.render(doc, scale: 0.5, cached: false)
            FadeCompositor.forceSynthesis = false
            // A range that fits natively, against the same range blended.
            var ranged = doc; ranged.groups[0].fade = TranslucencyFade(direction: .topToBottom, start: 0.2, end: 0.8)
            let rn = engine.render(ranged, scale: 0.5, cached: false)
            FadeCompositor.forceSynthesis = true
            let rs = engine.render(ranged, scale: 0.5, cached: false)
            FadeCompositor.forceSynthesis = false
            guard let n = native.image, let s = synth.image, let a = rn.image, let b = rs.image else { print(name, "render failed"); continue }
            let e1 = error(n, s), e2 = error(a, b)
            if let dir = value("--fadecheck").map({ URL(fileURLWithPath: $0) }) {
                let tag = name.replacingOccurrences(of: " ", with: "-")
                _ = Rasterizer.writePNG(n, to: dir.appendingPathComponent("check-\(tag)-native.png"))
                _ = Rasterizer.writePNG(s, to: dir.appendingPathComponent("check-\(tag)-blend.png"))
                if let x = HalfImage(n), let y = HalfImage(s) {   // where the largest differences are
                    var worst: [(Double, Int, Int)] = []
                    for j in 0..<x.height { for i in 0..<x.width {
                        let d = x.pixel(i, j) - y.pixel(i, j); let e = Double(max(abs(d.x), abs(d.y), abs(d.z)))
                        if e > 0.05 { worst.append((e, i, j)) } } }
                    worst.sort { $0.0 > $1.0 }
                    print("  pixels off by > 0.05:", worst.count, "worst:", worst.prefix(5).map { String(format: "(%d,%d) %.2f a=%@ b=%@", $0.1, $0.2, $0.0, "\(x.pixel($0.1, $0.2))", "\(y.pixel($0.1, $0.2))") })
                }
            }
            print(String(format: "%@: blend vs renderer  full range mean %.5f max %.4f | range 20–80%% mean %.5f max %.4f",
                         name, e1.mean, e1.max, e2.mean, e2.max))
        }
        // Curves: transmission down the middle of the capsule (solid black vs white canvas), against the curve.
        for preset in [FadeCurve.Preset.default, .linear, .easeIn, .easeOut, .easeInOut] {
            var doc = SceneDocument.starter()
            doc.groups[0].translucency = 1
            doc.groups[0].refractionOn = false
            doc.groups[0].fade.curve = preset.curve
            var black = doc, white = doc
            black.background = Fill(kind: .solid, color: .black); white.background = Fill(kind: .solid, color: .white)
            guard let b = engine.render(black, scale: 0.5, cached: false).image.flatMap(HalfImage.init),
                  let w = engine.render(white, scale: 0.5, cached: false).image.flatMap(HalfImage.init) else { continue }
            let f = doc.frame(of: doc.groups[0].layers[0], in: doc.groups[0])
            let top = f.minY * 0.5, height = f.height * 0.5
            var line = String(format: "%-12@", preset.title), worst = 0.0
            for i in 1...9 {
                let v = Double(i) / 10, y = Int(top + v * height), x = Int(f.midX * 0.5)
                let d = w.pixel(x, y) - b.pixel(x, y), tau = Double(d.x + d.y + d.z) / 3
                line += String(format: " %.2f", tau)
                if let c = preset.curve { worst = max(worst, abs(tau - 0.994 * c.value(at: v))) }
            }
            print(line + (preset.curve == nil ? "  (renderer)" : String(format: "  max off curve %.3f", worst)))
        }
        // Timing at 1x, and one image per direction.
        let dir = value("--fadecheck").map { URL(fileURLWithPath: $0) }
        var doc = SceneDocument.starter()
        doc.groups[0].translucency = 1
        for d in TranslucencyDirection.allCases {
            doc.groups[0].fade = TranslucencyFade(direction: d)
            var times: [Double] = []
            var last: RenderedFrame?
            for i in 0..<12 {
                doc.groups[0].layers[0].x = 900 + Double(i)
                let t = CFAbsoluteTimeGetCurrent()
                last = engine.render(doc, scale: 1, cached: true)
                if i >= 2 { times.append((CFAbsoluteTimeGetCurrent() - t) * 1000) }
            }
            times.sort()
            print(String(format: "%-14@ median %.1f ms", d.title, times[times.count / 2]))
            if let dir, let image = last?.image {
                _ = Rasterizer.writePNG(image, to: dir.appendingPathComponent("fade-\(d.rawValue).png"))
            }
        }
    }

    /// --crossingcheck dir a.svg [b.svg …]: import the SVGs into one group, render every crossing style (and the
    /// appearances for Edge), print what was found and how long it took, write one PNG per case into dir.
    static func runCrossingCheck() {
        if let problem = GRRenderer.loadProblem() { print(problem); exit(3) }
        guard let i = arguments.firstIndex(of: "--crossingcheck"), i + 2 < arguments.count else { print("usage: --crossingcheck dir a.svg …"); return }
        let dir = URL(fileURLWithPath: arguments[i + 1])
        let svgs = arguments[(i + 2)...].prefix { !$0.hasPrefix("--") }
        var doc = SceneDocument()
        doc.background = Fill(kind: .gradient, color: RGBA(r: 0.99, g: 0.7, b: 0.3), color2: RGBA(r: 0.35, g: 0.45, b: 0.95))
        var group = GroupModel(name: "Art")
        for path in svgs {
            do {
                let svg = try SVGDocument.load(URL(fileURLWithPath: path))
                let made = SVGLayers.make(svg, canvas: doc.canvas)
                group.layers += made.layers
                if !svg.skipped.isEmpty { print("skipped in \(path): \(svg.skipped)") }
            } catch { print("\(path): \(error)") }
        }
        group.translucency = 0.6
        group.blurOn = true; group.blur = 0.08
        if let r = value("--refraction").flatMap(Double.init) { group.refractionOn = true; group.refractionStrength = r }
        doc.groups = [group]
        let finder = CrossingFinder()
        var t = CFAbsoluteTimeGetCurrent()
        let found = finder.find(group, document: doc)
        print(String(format: "%d layers · %d crossings · %d joins · found in %.1f ms", group.layers.count, found.crossings.count,
                     found.joins.count, (CFAbsoluteTimeGetCurrent() - t) * 1000))
        let names = Dictionary(uniqueKeysWithValues: group.layers.map { ($0.id, $0.name) })
        for c in found.crossings { print(String(format: "  crossing %@ × %@ at (%.0f, %.0f) size %.0f", names[c.lower]!, names[c.upper]!, c.center.x, c.center.y, c.size)) }
        for j in found.joins { print("  join \(names[j.0]!) – \(names[j.1]!)") }
        let scale = value("--scale").flatMap(Double.init) ?? 1
        var cases: [(String, CrossingStyle, Appearance)] = CrossingStyle.allCases.map { ($0.rawValue, $0, .default) }
        cases += [("edge-dark", .edge, .dark), ("edge-clear", .edge, .clear), ("overlap-clear", .overlap, .clear)]
        for (name, style, appearance) in cases {
            var d = doc
            d.groups[0].crossings = style
            d.appearance = appearance
            let engine = RenderEngine()
            var times: [Double] = []
            var last: RenderedFrame?
            for k in 0..<6 {
                d.lightAngle = Double(k) * 1e-4   // a new frame each time, bitmaps cached
                t = CFAbsoluteTimeGetCurrent()
                last = engine.render(d, scale: scale, cached: true)
                if k > 0 { times.append((CFAbsoluteTimeGetCurrent() - t) * 1000) }
            }
            times.sort()
            print(String(format: "%-14@ first+cached median %.1f ms (renderer %.1f ms)", name, times[times.count / 2], last?.renderMs ?? 0))
            if let image = last?.image { _ = Rasterizer.writePNG(image, to: dir.appendingPathComponent("x-\(name).png")) }
        }
        // A flipped and a merged crossing.
        if found.crossings.count >= 2 {
            var d = doc
            d.groups[0].crossings = .edge
            for (n, state) in [(0, CrossingState.flipped), (1, .merged)] {
                let c = found.crossings[n], p = CrossingFinder.local(c.center, in: d.groups[0], document: d)
                d.groups[0].overrides.append(CrossingOverride(a: c.lower, b: c.upper, x: p.x, y: p.y, state: state))
            }
            let frame = RenderEngine().render(d, scale: scale, cached: false)
            print("overrides:", frame.crossings.map(\.state.rawValue))
            if let image = frame.image { _ = Rasterizer.writePNG(image, to: dir.appendingPathComponent("x-edge-flipped.png")) }
        }
        // Cycling a crossing as a click on its dot does, three times round, after moving the group.
        do {
            var d = doc
            d.groups[0].crossings = .edge
            let engine = RenderEngine()
            var states: [String] = []
            for _ in 0..<3 {
                let m = engine.render(d, scale: 0.25, cached: true).crossings[2]
                d.cycleCrossing(m)
                d.groups[0].x += 30   // overrides follow the group
                states.append(engine.render(d, scale: 0.25, cached: true).crossings[2].state.rawValue)
            }
            print("cycling crossing 2:", states, "overrides left:", d.groups[0].overrides.count)
        }
        // Export for Icon Composer, then read the SVGs back as Icon Composer would show them (each its own layer).
        do {
            var d = doc
            d.groups[0].crossings = .edge
            let folder = dir.appendingPathComponent("ic")
            try? FileManager.default.removeItem(at: folder)
            let n = try ICExport.write(d, to: folder)
            print("exported \(n) SVGs:", (try? String(contentsOf: folder.appendingPathComponent("Notes.txt"), encoding: .utf8)) ?? "")
            var back = doc
            back.groups[0].layers = []
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() where name.hasSuffix(".svg") {
                let svg = try SVGDocument.load(folder.appendingPathComponent(name))
                // One layer per file, as Icon Composer imports it: the file's elements drawn into one image.
                let layers = SVGLayers.make(svg, canvas: back.canvas).layers
                guard let ctx = Rasterizer.context(back.canvasWidth, back.canvasHeight) else { continue }
                for l in layers {
                    guard let image = Rasterizer.image(for: l, pixelScale: 1) else { continue }
                    let f = back.frame(of: l, in: back.groups[0])
                    ctx.draw(image, in: CGRect(x: f.minX, y: back.canvasHeight - f.maxY, width: f.width, height: f.height))
                }
                let png = folder.appendingPathComponent(name + ".png")
                guard let flat = ctx.makeImage(), Rasterizer.writePNG(flat, to: png) else { continue }
                var layer = LayerModel(name: name, kind: .image, x: back.canvasWidth / 2, y: back.canvasHeight / 2)
                layer.path = png.path
                layer.width = back.canvasWidth; layer.height = back.canvasHeight
                back.groups[0].layers.append(layer)
            }
            back.groups[0].crossings = .off
            if let image = RenderEngine().render(back, scale: scale, cached: false).image {
                _ = Rasterizer.writePNG(image, to: dir.appendingPathComponent("x-ic-roundtrip.png"))
            }
        } catch { print("export failed: \(error)") }
        // Dragging a layer: the outlines and crossings are found again every frame.
        var d = doc
        d.groups[0].crossings = .edge
        let engine = RenderEngine()
        var times: [Double] = []
        for k in 0..<10 {
            d.groups[0].layers[0].x += 1
            t = CFAbsoluteTimeGetCurrent()
            _ = engine.render(d, scale: scale, cached: true)
            if k > 1 { times.append((CFAbsoluteTimeGetCurrent() - t) * 1000) }
        }
        times.sort()
        print(String(format: "dragging a layer (edge): median %.1f ms", times[times.count / 2]))
    }

    /// --arrangecheck: Copy / Paste Style, Align, Distribute and snapping on a small scene; prints PASS / FAIL lines.
    static func runArrangeCheck() {
        let store = Store()
        var doc = SceneDocument()
        var g = GroupModel(name: "Shapes")
        g.scale = 0.5   // positions sit before the group's scale: moves must account for it
        for (x, y, w) in [(300.0, 200.0, 100.0), (900.0, 500.0, 200.0), (1300.0, 350.0, 150.0)] {
            g.layers.append(LayerModel(name: "S", kind: .shape, x: x, y: y, width: w, height: w, radius: 10))
        }
        var other = GroupModel(name: "Other", layers: [LayerModel(name: "T", kind: .shape, x: 960, y: 540)])
        other.translucency = 0.1; other.shadow = .chromatic; other.refractionOn = true
        doc.groups = [g, other]
        store.document = doc
        func frames() -> [CGRect] { let d = store.document; return d.groups[0].layers.map { d.frame(of: $0, in: d.groups[0]) } }
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { print(ok ? "PASS" : "FAIL", name, detail) }
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.01 }

        store.selection = .layer(store.document.groups[0].layers[1].id)
        store.align(.left); check("layer align left to canvas", near(frames()[1].minX, 0), "\(frames()[1])")
        store.align(.bottom); check("layer align bottom to canvas", near(frames()[1].maxY, 1080), "\(frames()[1])")
        store.selection = .group(store.document.groups[0].id)
        store.align(.top); let f1 = frames()
        check("group align top", near(f1[0].minY, f1[1].minY) && near(f1[1].minY, f1[2].minY), "\(f1.map(\.minY))")
        store.distribute(.horizontalCenters); let f2 = frames().sorted { $0.midX < $1.midX }
        check("distribute horizontal centers", near(f2[1].midX - f2[0].midX, f2[2].midX - f2[1].midX), "\(f2.map(\.midX))")
        store.distribute(.horizontalSpace); let f3 = frames().sorted { $0.midX < $1.midX }
        check("distribute horizontal space", near(f3[1].minX - f3[0].maxX, f3[2].minX - f3[1].maxX), "\(f3.map { ($0.minX, $0.maxX) })")
        store.align(.middle); store.distribute(.verticalCenters)
        check("distribute needs spread", true)

        store.selection = .group(store.document.groups[1].id)
        store.copyStyle()
        store.selection = .layer(store.document.groups[0].layers[0].id)
        check("group style pastes into a layer's group", store.canPasteStyle)
        store.pasteStyle()
        let pasted = store.document.groups[0]
        check("paste group style", pasted.translucency == 0.1 && pasted.shadow == .chromatic && pasted.refractionOn && pasted.name == "Shapes" && pasted.layers.count == 3)
        store.editLayer(store.document.groups[0].layers[0].id) { $0.opacity = 0.3; $0.fill = Fill(kind: .solid, color: .black) }
        store.copyStyle()
        store.selection = .layer(store.document.groups[0].layers[2].id)
        store.pasteStyle()
        let l2 = store.document.groups[0].layers[2]
        check("paste layer style", l2.opacity == 0.3 && l2.fill.kind == .solid && l2.width == 150)
        store.selection = .group(store.document.groups[1].id)
        check("layer style does not paste onto a group", !store.canPasteStyle)

        // Snapping: a 100-wide frame whose centre is 3 units off the canvas centre snaps onto it.
        let snapped = store.snap(CGRect(x: 913, y: 100, width: 100, height: 50), dragging: UUID(), threshold: 6)
        check("snap to canvas centre", near(snapped.offset.width, -3) && snapped.guidesX.contains(960), "\(snapped)")
        let free = store.snap(CGRect(x: 700, y: 700, width: 10, height: 10), dragging: UUID(), threshold: 2)
        check("no snap when far", free.offset == .zero || !free.guidesX.isEmpty || !free.guidesY.isEmpty, "\(free)")
        store.showGrid = true
        let grid = store.snap(CGRect(x: IconGrid.snapLines(store.document.canvas).x[2] + 4, y: 9, width: 7, height: 7), dragging: UUID(), threshold: 6)
        check("snap to grid line", near(grid.offset.width, -4), "\(grid)")
        // A frame whose right edge is 3 units short of the big circle's right tangent point snaps onto it.
        let tangentX = IconGrid.tangents(store.document.canvas).x.max()!
        let touch = store.snap(CGRect(x: tangentX - 3 - 40, y: 300, width: 40, height: 7), dragging: UUID(), threshold: 6)
        check("snap to circle tangent", near(touch.offset.width, 3) && touch.guidesX.contains { abs($0 - tangentX) < 0.01 }, "\(touch)")
        store.showGrid = false

        // Fit to Grid: the selected shape to the 768 square (its longest side), centred; inside the 820 circle; Shift
        // keeps its centre. (Undo is not recorded without an event loop: checked in the app.)
        let shape = store.document.groups[0].layers[0]
        store.selection = .layer(shape.id)
        check("fit to grid enabled for a layer", store.canFitToGrid)
        let square = GridTarget.square768.rect(canvas: store.document.canvas)
        store.fitToGrid(.square768)
        if let e = store.document.fitExtent(.layer(shape.id)) {
            check("fit to the 768 square", near(max(e.box.width, e.box.height), square.width) && near(e.box.midX, square.midX) && near(e.box.midY, square.midY), "\(e.box) vs \(square)")
            let fitted = store.document.groups[0].layers[0]
            check("a shape fits by its size, not its scale", fitted.scale == shape.scale && fitted.width != shape.width)
        }
        let circle = GridTarget.circle820.rect(canvas: store.document.canvas)
        store.fitToGrid(.circle820)
        if let e = store.document.fitExtent(.layer(shape.id)) { check("fit inside the 820 circle (the default)", abs(e.reach - circle.width / 2) < 0.05, "reach \(e.reach) vs \(circle.width / 2)") }
        let at = store.document.fitExtent(.layer(shape.id))!.box
        store.fitToGrid(.square256, keepCentre: true)
        if let e = store.document.fitExtent(.layer(shape.id)) { check("Shift keeps the centre", near(e.box.midX, at.midX) && near(e.box.midY, at.midY), "\(e.box) vs \(at)") }
        // A rectangle dragged out a few units off the grid lines snaps to them, and the shape fits in it.
        let lines = IconGrid.snapLines(store.document.canvas)
        let region = IconGrid.region(from: CGPoint(x: lines.x[1] + 3, y: lines.y[5] - 2), to: CGPoint(x: lines.x[7] - 4, y: lines.y[7] + 5),
                                     canvas: store.document.canvas, tolerance: 6)
        check("a dragged region snaps to the grid", near(region.minX, lines.x[1]) && near(region.maxX, lines.x[7]) && near(region.minY, lines.y[5]) && near(region.maxY, lines.y[7]), "\(region)")
        store.fitToRegion(region)
        if let e = store.document.fitExtent(.layer(shape.id)) {
            let meets = min(abs(e.box.width - region.width), abs(e.box.height - region.height))
            check("fit into a region", meets < 0.01 && e.box.width <= region.width + 0.01 && e.box.height <= region.height + 0.01 && near(e.box.midX, region.midX) && near(e.box.midY, region.midY), "\(e.box) in \(region)")
        }
        print("undo steps recorded:", store.canUndo)
    }

    /// --edgecheck dir: glass running past each canvas edge, rendered with the grown canvas (and, with VITRO_NOPAD=1
    /// in the environment, without it for comparison); timings and one PNG per case.
    static func runEdgeCheck() {
        if let problem = GRRenderer.loadProblem() { print(problem); exit(3) }
        let dir = URL(fileURLWithPath: value("--edgecheck") ?? ".")
        let engine = RenderEngine()
        for (name, x, y) in [("inside", 960.0, 540.0), ("bottom", 960.0, 1000.0), ("left", 150.0, 540.0), ("corner", 1800.0, 60.0)] {
            var doc = SceneDocument.starter()
            doc.groups[0].refractionOn = true
            doc.groups[0].translucency = 1
            doc.groups[0].fade.direction = .uniform
            doc.groups[0].layers[0].x = x; doc.groups[0].layers[0].y = y
            var times: [Double] = []
            var last: RenderedFrame?
            for k in 0..<6 {
                doc.lightAngle = Double(k) * 1e-4
                let t = CFAbsoluteTimeGetCurrent()
                last = engine.render(doc, scale: 1, cached: true)
                if k > 0 { times.append((CFAbsoluteTimeGetCurrent() - t) * 1000) }
            }
            times.sort()
            if let image = last?.image { _ = Rasterizer.writePNG(image, to: dir.appendingPathComponent("edge-\(name).png")) }
            print(String(format: "%-7@ 1920×1080: median %.1f ms", name, times[times.count / 2]))
        }
    }

    /// --refrsize: does refraction depend on the canvas size? The capsule fully inside, canvas grown on the right
    /// and/or bottom (the capsule keeps its pixels); difference inside the original canvas.
    static func runRefractionSize() {
        if let problem = GRRenderer.loadProblem() { print(problem); exit(3) }
        let engine = RenderEngine()
        var base = SceneDocument.starter()
        base.groups[0].refractionOn = true
        base.background = Fill(kind: .image, imagePath: "")
        if let w = value("--w").flatMap(Double.init) { base.groups[0].layers[0].width = w }
        if let h = value("--h").flatMap(Double.init) { base.groups[0].layers[0].height = h; base.groups[0].layers[0].radius = h / 2 }
        let scale = value("--scale").flatMap(Double.init) ?? 0.5
        guard let bg = Rasterizer.background(base.background, canvas: base.canvas, pixelScale: scale) else { return }
        let dir = FileManager.default.temporaryDirectory
        func render(_ dw: Double, _ dh: Double, strength: Double? = nil, height: Double? = nil, blur: Double? = nil) -> HalfImage? {
            var d = base
            if let blur { d.groups[0].blurOn = true; d.groups[0].blur = blur }
            d.canvasWidth += dw; d.canvasHeight += dh
            if let strength { d.groups[0].refractionStrength = strength }
            if let height { d.groups[0].refractionHeight = height }
            let png = dir.appendingPathComponent("rs-\(dw)-\(dh).png")
            guard let wide = Rasterizer.extended(bg, pad: (0, 0, Int(dw * scale), Int(dh * scale))), Rasterizer.writePNG(wide, to: png) else { return nil }
            d.background = Fill(kind: .image, imagePath: png.path)
            let img = engine.render(d, scale: scale, cached: false).image
            if let img, let out = value("--refrsize") { _ = Rasterizer.writePNG(img, to: URL(fileURLWithPath: out).appendingPathComponent("rs-\(Int(dw))-\(Int(dh))-\(strength ?? -1)-\(height ?? -1).png")) }
            return img.flatMap(HalfImage.init)
        }
        guard let ref = render(0, 0) else { return }
        func diff(_ x: HalfImage?) -> Double {
            guard let x else { return .nan }
            var s = 0.0, n = 0
            for y in stride(from: 0, to: ref.height, by: 2) { for i in stride(from: 0, to: ref.width, by: 2) {
                let d = ref.pixel(i, y) - x.pixel(i, y); s += Double(max(abs(d.x), abs(d.y), abs(d.z))); n += 1 } }
            return s / Double(n)
        }
        let st = base.groups[0].refractionStrength, ht = base.groups[0].refractionHeight
        // Inside the capsule only (the backdrop's edges shift by a subpixel between canvas sizes).
        let f0 = base.frame(of: base.groups[0].layers[0], in: base.groups[0])
        let box = (x0: Int(f0.minX * scale) + 4, x1: Int(f0.maxX * scale) - 4, y0: Int(f0.minY * scale) + 4, y1: Int(f0.maxY * scale) - 4)
        func inner(_ x: HalfImage?) -> Double {
            guard let x else { return .nan }
            var s = 0.0, n = 0
            for y in stride(from: box.y0, to: box.y1, by: 1) { for i in stride(from: box.x0, to: box.x1, by: 1) {
                let d = ref.pixel(i, y) - x.pixel(i, y); s += Double(max(abs(d.x), abs(d.y), abs(d.z))); n += 1 } }
            return s / Double(n)
        }
        print(String(format: "inside capsule: refraction off vs on %.4f · canvas +1200 wide %.4f", inner(render(0, 0, strength: 0)), inner(render(1200, 0))))
        do {   // blur: does it follow the canvas size too?
            let f = 1920.0 / 1080
            var b = base; b.groups[0].blurOn = true; b.groups[0].blur = 0.5
            let refB = render(0, 0, blur: 0.5)
            func vs(_ x: HalfImage?) -> Double {
                guard let x, let r = refB else { return .nan }
                var s = 0.0, n = 0
                for y in box.y0..<box.y1 { for i in box.x0..<box.x1 { let d = r.pixel(i, y) - x.pixel(i, y); s += Double(max(abs(d.x), abs(d.y), abs(d.z))); n += 1 } }
                return s / Double(n)
            }
            print(String(format: "blur 0.5, +840 tall with refraction/f: blur kept %.4f · blur/f %.4f · blur off vs on (same canvas) %.4f",
                         vs(render(0, 840, strength: st / f, height: ht / f, blur: 0.5)), vs(render(0, 840, strength: st / f, height: ht / f, blur: 0.5 / f)),
                         vs(render(0, 0, blur: 0))))
        }
        for dh in [400.0, 840] {
            let f = (1080 + dh) / 1080
            var best = (9.0, 0.0, 0.0)
            var line = String(format: "+%.0f tall (×%.2f): none %.4f\n", dh, f, inner(render(0, dh)))
            for p in [0.5, 0.75, 1.0, 1.25, 1.5] {
                line += String(format: "  strength/f^%.2f:", p)
                for q in [0.0, 0.5, 1.0, 1.5, 2.0] {
                    let e = inner(render(0, dh, strength: st / pow(f, p), height: ht / pow(f, q)))
                    line += String(format: " h/f^%.1f %.4f", q, e)
                    if e < best.0 { best = (e, p, q) }
                }
                line += "\n"
            }
            print(line + String(format: "  best: strength/f^%.2f height/f^%.1f → %.4f", best.1, best.2, best.0))
        }
    }

    /// --neardiff dir: the capsule's bottom 0–10 px above the canvas bottom, one PNG each (compare with VITRO_NOPAD=1).
    static func runNearDiff() {
        if let problem = GRRenderer.loadProblem() { print(problem); exit(3) }
        let dir = URL(fileURLWithPath: value("--neardiff") ?? ".")
        let engine = RenderEngine()
        for g in [0.0, 1, 2, 3, 5, 10] {
            var doc = SceneDocument.starter()
            doc.groups[0].refractionOn = true
            doc.groups[0].translucency = 1
            doc.groups[0].fade.direction = .uniform
            doc.groups[0].layers[0].y = 1080 - 180 - g
            if let image = engine.render(doc, scale: 1, cached: false).image {
                _ = Rasterizer.writePNG(image, to: dir.appendingPathComponent("near-\(Int(g)).png"))
            }
        }
    }

    /// --iconcheck dir a.icon b.icon… [--clear] [--aa] [--iconscale s]: opens each .icon, writes Vitro's render (name.png) and saves it again unchanged
    /// (name.icon) into dir, for comparing with Icon Composer's ictool renders and the original icon.json.
    static func runIconCheck() {
        if let problem = GRRenderer.loadProblem() { print(problem); exit(3) }
        guard let i = arguments.firstIndex(of: "--iconcheck"), i + 1 < arguments.count else { exit(2) }
        let dir = URL(fileURLWithPath: arguments[i + 1])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let engine = RenderEngine()
        // --onbackdrop picture-path|grey|checker: draw Clear and Tinted over a backdrop as the canvas does (the picture fills
        // a view 1.8 times the canvas, centred on it); name.png is then the render over the backdrop.
        let onBackdrop = value("--onbackdrop")
        if arguments.contains("--fullbleed") { engine.fullBleed = true; engine.iconSteps = value("--fbsteps").flatMap { Int($0, radix: 16) } ?? 0x800 }   // Clear/Tinted: the encoded image
        for path in arguments[(i + 2)...] where path.hasSuffix(".icon") {
            let url = URL(fileURLWithPath: path)
            let name = url.deletingPathExtension().lastPathComponent
            do {
                var doc = try IconFile.read(url)
                if arguments.contains("--clear") { doc.appearance = .clear; doc.showCurrent() }   // compare with ictool's ClearLight
                if arguments.contains("--dark") { doc.appearance = .dark; doc.showCurrent() }   // compare with ictool's Dark
                // --appearance clearDark|tinted|tintedDark… [--tint position,strength] (ictool's --tint-color / --tint-strength)
                if let a = value("--appearance").flatMap(Appearance.init(rawValue:)) { doc.appearance = a; doc.showCurrent() }
                if value("--platform") == "watch" { doc.platform = .watch; doc.showCurrent() }   // ictool's --platform watchOS
                if arguments.contains("--rtl") { doc.rightToLeft = true }   // as in a right-to-left language
                // --crossings edge|overlap|…: every group with that Crossings style; prints the crossings found per group.
                if let c = value("--crossings").flatMap(CrossingStyle.init(rawValue:)) {
                    for gi in doc.groups.indices { doc.groups[gi].crossingStyle = c }
                    let finder = CrossingFinder()
                    for g in doc.groups.map(CrossingPieces.expanded) {
                        let found = finder.find(g, document: doc)
                        let names = Dictionary(uniqueKeysWithValues: g.layers.map { ($0.id, $0.name) })
                        print("\(name) / \(g.name): \(found.outlines.count) outlines, \(found.crossings.count) crossings, \(found.joins.count) joins"
                              + found.crossings.prefix(6).map { " [\(names[$0.lower] ?? "?") × \(names[$0.upper] ?? "?") at (\(Int($0.center.x)), \(Int($0.center.y)))]" }.joined())
                    }
                }
                // --weave [n]: Weave clicked n times (default once) on every group; prints which layer is over at each crossing.
                if arguments.contains("--weave") {
                    let clicks = value("--weave").flatMap(Int.init) ?? 1
                    for gi in doc.groups.indices {
                        for _ in 0..<clicks { if let o = doc.woven(doc.groups[gi].id) { doc.groups[gi].overrides = o } }
                        let g = CrossingPieces.expanded(doc.groups[gi])
                        let found = CrossingFinder().find(g, document: doc)
                        let names = Dictionary(uniqueKeysWithValues: g.layers.map { ($0.id, $0.name) })
                        print("\(name) / \(g.name) woven ×\(clicks): " + found.crossings.map {
                            "\(names[$0.over] ?? "?") over \(names[$0.under] ?? "?")\($0.state == .merged ? " (merged)" : "")"
                        }.joined(separator: ", "))
                    }
                }
                // --lightbench n [--benchscale s]: n frames turning the light, as dragging the light dial (cached, at s, default
                // 1.5 pixels per point); prints the median time per frame and the renderer's share.
                if let n = value("--lightbench").flatMap(Int.init), n > 1 {
                    let s = value("--benchscale").flatMap(Double.init) ?? 1.5
                    let bench = RenderEngine()
                    var total: [Double] = [], render: [Double] = [], finalize: [Double] = []
                    for k in 0..<(n + 2) {
                        var d = doc; d.lightAngle = doc.lightAngle + 0.05 * Double(k)
                        let t = CFAbsoluteTimeGetCurrent()
                        let f = bench.render(d, scale: s, cached: true)
                        guard k >= 2 else { continue }   // (warm-up)
                        total.append((CFAbsoluteTimeGetCurrent() - t) * 1000); render.append(f.renderMs); finalize.append(f.finalizeMs)
                    }
                    func med(_ a: [Double]) -> Double { a.sorted()[a.count / 2] }
                    print(String(format: "\(name) light bench ×%d at %.2f: median %.1f ms/frame (renderer %.1f, finalize %.1f, rest %.1f)",
                                 n, s, med(total), med(render), med(finalize), med(total) - med(render) - med(finalize)))
                }
                // --switchbench n: Default → Dark → Clear → Tinted → … n times, as clicking the appearance thumbnails
                // (cached); prints each switch's frame time.
                if let n = value("--switchbench").flatMap(Int.init), n > 0 {
                    let s = value("--benchscale").flatMap(Double.init) ?? 1.5
                    let bench = RenderEngine()
                    let cycle: [Appearance] = [.default, .dark, .clear, .tinted]
                    var line = "\(name) switch bench at \(s):"
                    for k in 0..<(n * cycle.count) {
                        var d = doc; d.appearance = cycle[k % cycle.count]; d.showCurrent()
                        let t = CFAbsoluteTimeGetCurrent()
                        let f = bench.render(d, scale: s, cached: true)
                        line += String(format: " %@ %.0f(%.0f)", "\(cycle[k % cycle.count])", (CFAbsoluteTimeGetCurrent() - t) * 1000, f.renderMs)
                    }
                    print(line)
                }
                if let g = value("--generation").flatMap(Int.init) { doc.generation = g }   // 26, 27, 0 = effects off
                if let a = value("--lightAngle").flatMap(Double.init) { doc.lightAngle = a }   // radians, as the document
                // --removelayer name: that layer taken out first; --intersect "a|b": an intersection layer of those two
                // (by name) added as the context menu adds it (Intersection.swift).
                if let gone = value("--removelayer") { for gi in doc.groups.indices { doc.groups[gi].layers.removeAll { $0.name == gone } } }
                if let pair = value("--intersect")?.split(separator: "|").map(String.init), pair.count == 2 {
                    let all = doc.groups.flatMap(\.layers)
                    if let a = all.first(where: { $0.name == pair[0] })?.id, let b = all.first(where: { $0.name == pair[1] })?.id, let made = doc.addIntersection(a, b),
                       let (gi, li) = doc.indices(ofLayer: made) {
                        print("intersection \(doc.groups[gi].layers[li].name) in group \(gi) at \(li)")
                    } else { print("no intersection of \(pair)") }
                }
                if let t = value("--tint")?.split(separator: ",").compactMap({ Double($0) }), t.count == 2 { doc.tint = Tint(position: t[0], strength: t[1]) }
                var backdropShown: (IconBackdrop, CGRect)?
                if let b = onBackdrop {
                    let c = doc.forPreview().canvas
                    let view = CGRect(x: -0.4 * c.width, y: -0.4 * c.height, width: 1.8 * c.width, height: 1.8 * c.height)
                    var backdrop = IconBackdrop(color: CGColor(gray: 0.5, alpha: 1))
                    if b == "checker" { backdrop.checker = (16, .zero) }
                    else if b != "grey", let pic = BackdropPicture.load(URL(fileURLWithPath: b), dark: doc.appearance.isDark) {
                        backdrop.picture = pic.image
                        backdrop.pictureRect = BackdropPicture.fill(CGSize(width: pic.image.width, height: pic.image.height), in: view)
                        backdrop.color = pic.average
                    }
                    engine.iconBackdrop = backdrop
                    backdropShown = (backdrop, CGRect(origin: .zero, size: c))
                }
                let t = CFAbsoluteTimeGetCurrent()
                let frame = engine.render(doc, scale: value("--iconscale").flatMap(Double.init) ?? 1, cached: false,
                                          supersample: value("--ss").flatMap(Int.init) ?? (arguments.contains("--aa") ? 2 : 1))   // --aa: 2× supersampled (as still frames and export were); --ss n: n×
                if var image = frame.image {
                    if let (b, c) = backdropShown, let ctx = Rasterizer.context(Double(image.width), Double(image.height)) {
                        let k = CGFloat(image.width) / c.width
                        ctx.saveGState()
                        ctx.translateBy(x: 0, y: CGFloat(image.height)); ctx.scaleBy(x: k, y: -k)
                        ctx.setFillColor(b.color); ctx.fill(c)
                        if let pic = b.picture {
                            ctx.translateBy(x: b.pictureRect.minX, y: b.pictureRect.maxY); ctx.scaleBy(x: 1, y: -1)
                            ctx.draw(pic, in: CGRect(origin: .zero, size: b.pictureRect.size))
                        }
                        ctx.restoreGState()
                        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                        image = ctx.makeImage() ?? image
                    }
                    _ = Rasterizer.writePNG(image, to: dir.appendingPathComponent(name + ".png"))
                }
                let out = dir.appendingPathComponent(name + ".icon")
                try? FileManager.default.removeItem(at: out)
                try IconFile.write(doc, to: out)
                let again = try IconFile.read(out)
                var a = doc, b = again   // the same scene apart from where the assets live
                for d in [0, 1] {
                    var x = d == 0 ? a : b
                    x.appearance = .default
                    x.tintSettings = nil   // preview settings, not part of the .icon
                    x.platformSetting = nil
                    x.generation = 27       // also a preview setting
                    x.showCurrent()
                    x.icon = nil
                    for gi in x.groups.indices {
                        x.groups[gi].icon = nil
                        x.groups[gi].id = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
                        for li in x.groups[gi].layers.indices {
                            x.groups[gi].layers[li].icon = nil
                            x.groups[gi].layers[li].path = URL(fileURLWithPath: x.groups[gi].layers[li].path).lastPathComponent
                            x.groups[gi].layers[li].id = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
                        }
                    }
                    if d == 0 { a = x } else { b = x }
                }
                print(String(format: "%@: %d groups, %d layers, %.0f ms, reopened %@", name, doc.groups.count,
                             doc.groups.reduce(0) { $0 + $1.layers.count }, (CFAbsoluteTimeGetCurrent() - t) * 1000, a == b ? "same" : "DIFFERENT"))
            } catch {
                print("\(name): \(error.localizedDescription)")
            }
        }
    }

    /// --iconedit in.icon out.icon render.png: edits an icon the way a person would, saves it, reopens it and
    /// reports what came back; render.png is Vitro's render of the edited scene (compare with ictool's of out.icon).
    static func runIconEdit() {
        if let problem = GRRenderer.loadProblem() { print(problem); exit(3) }
        guard let i = arguments.firstIndex(of: "--iconedit"), i + 3 < arguments.count else { exit(2) }
        let src = URL(fileURLWithPath: arguments[i + 1]), out = URL(fileURLWithPath: arguments[i + 2])
        do {
            var doc = try IconFile.read(src)
            let top = doc.groups.count - 1
            doc.groups[top].translucency = 0.8                      // a group value
            doc.groups[top].layers[0].x += 60                       // a layer position
            doc.groups[0].layers[0].fill = Fill(kind: .solid, color: RGBA(r: 1, g: 0.6, b: 0.1))   // a fill
            var g = GroupModel(name: "Added")
            g.crossings = .merge
            g.layers = [LayerModel(name: "Bar", kind: .shape, x: 512, y: 860, width: 600, height: 90, radius: 45),
                        LayerModel(name: "Label", kind: .text, x: 512, y: 150)]
            g.layers[1].fontSize = 120
            doc.groups.append(g)
            try? FileManager.default.removeItem(at: out)
            try IconFile.write(doc, to: out)
            let back = try IconFile.read(out)
            let added = back.groups.last!
            print("reopened: \(back.groups.count) groups; added group crossings \(added.crossings.rawValue); layers",
                  added.layers.map { "\($0.name):\($0.kind.rawValue)" }.joined(separator: ", "))
            print("top translucency \(back.groups[top].translucency), moved x \(back.groups[top].layers[0].x - doc.groups[top].layers[0].x + 60) → \(back.groups[top].layers[0].x)",
                  "fill \(back.groups[0].layers[0].fill.kind.rawValue)")
            print("ids kept:", back.groups.last!.layers.map(\.id) == g.layers.map(\.id))
            if let image = RenderEngine().render(doc, scale: 1, cached: false).image {
                _ = Rasterizer.writePNG(image, to: URL(fileURLWithPath: arguments[i + 3]))
            }
        } catch {
            print("failed: \(error)")
        }
    }

    /// --darkedit in.icon out.icon: per-appearance editing through the Store as the inspector does it (scopes, an
    /// existing Dark value, Remove Variation), saved while Dark is shown; prints what each step left and the layer's
    /// JSON in out.icon (render out.icon with ictool to compare).
    static func runDarkEdit() {
        guard let i = arguments.firstIndex(of: "--darkedit"), i + 2 < arguments.count else { exit(2) }
        let store = Store()
        store.open(URL(fileURLWithPath: arguments[i + 1]))
        guard let layer = store.document.groups.last?.layers.last else { print("no layer"); exit(1) }
        let id = layer.id
        func show(_ step: String) {
            guard let (gi, li) = store.document.indices(ofLayer: id) else { return }
            let l = store.document.groups[gi].layers[li]
            let v = l.variants.map { v in StyleVariants.order.compactMap { a in v.specialized[a].map { "\(a): \($0.keys.sorted())" } }.joined(separator: "; ") } ?? "none"
            print(String(format: "%-34@ %@ · opacity %.2f · blend %@ · fill %@ · variants %@", step as NSString,
                         store.document.appearance.rawValue, l.opacity, l.blendMode.title, l.fill.title, v))
        }
        show("opened")
        store.selection = .layer(id)
        store.document.appearance = .dark
        show("Dark")
        store.editLayer(id) { $0.opacity = 0.8 }
        show("opacity 0.8, All")
        store.scopes[.color] = .current
        store.editLayer(id) { $0.blendMode = .multiply }
        show("blend Multiply, scope Dark")
        store.scopes[.color] = .all
        store.editLayer(id) { $0.fill = Fill(kind: .solid, color: RGBA(r: 0.2, g: 0.8, b: 0.4)) }
        show("fill green, All (has Dark value)")
        store.scopes[.composition] = .current
        store.editLayer(id) { $0.x += 80 }
        show("moved, scope Dark")
        store.document.appearance = .default
        show("Default")
        store.document.appearance = .dark
        store.commitUndo()
        store.removeVariant("blend-mode", "dark")
        show("Dark, Remove Variation blend")
        store.undo()
        show("undo")
        store.redo()
        show("redo")
        let out = URL(fileURLWithPath: arguments[i + 2])
        try? FileManager.default.removeItem(at: out)
        do {
            try IconFile.write(store.document, to: out)
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: out.appendingPathComponent("icon.json"))) as? [String: Any]
            let groups = json?["groups"] as? [[String: Any]] ?? []
            if let l = (groups.first?["layers"] as? [[String: Any]])?.first,
               let data = try? JSONSerialization.data(withJSONObject: l, options: [.prettyPrinted, .sortedKeys]) {
                print(String(data: data, encoding: .utf8) ?? "")
            }
            var back = try IconFile.read(out)
            back.appearance = .dark
            back.showCurrent()
            var now = store.document
            now.showCurrent()
            let a = back.groups.last!.layers.last!, b = now.groups.last!.layers.last!
            let close = abs(a.fill.color.r - b.fill.color.r) + abs(a.fill.color.g - b.fill.color.g) + abs(a.fill.color.b - b.fill.color.b) < 1e-5
            print("reopened in Dark matches:", a.opacity == b.opacity && a.blendMode == b.blendMode && a.fill.kind == b.fill.kind && close && a.x == b.x)
        } catch {
            print("failed: \(error)")
        }
    }

    /// --strokeconvert in.icon out.icon: does what the layer inspector's Convert Strokes to Outlines does for every SVG
    /// layer that needs it, saves, reads the saved icon back and checks its assets, then undoes and checks the layers
    /// show the original files again.
    static func runStrokeConvert() {
        guard let i = arguments.firstIndex(of: "--strokeconvert"), i + 2 < arguments.count else { exit(2) }
        let store = Store()
        store.open(URL(fileURLWithPath: arguments[i + 1]))
        var before: [UUID: String] = [:]
        for g in store.document.groups {
            for l in g.layers where l.kind == .image {
                let r = SVGStrokes.report(path: l.path)
                print("\(l.name): \(URL(fileURLWithPath: l.path).lastPathComponent) strokes \(r.strokes) hidden \(r.hidden)")
                guard r.any else { continue }
                before[l.id] = l.path
                if let url = SVGStrokes.convert(path: l.path) { store.editLayer(l.id) { $0.path = url.path } }
            }
        }
        store.commitUndo()
        var ok = !before.isEmpty
        for (id, _) in before {
            guard let (gi, li) = store.document.indices(ofLayer: id) else { ok = false; continue }
            let l = store.document.groups[gi].layers[li]
            let r = SVGStrokes.report(path: l.path)
            print("  now \(URL(fileURLWithPath: l.path).lastPathComponent): strokes \(r.strokes) hidden \(r.hidden)")
            ok = ok && !r.any
        }
        let out = URL(fileURLWithPath: arguments[i + 2])
        try? FileManager.default.removeItem(at: out)
        do {
            try IconFile.write(store.document, to: out)
            let back = try IconFile.read(out)
            let assets = (try? FileManager.default.contentsOfDirectory(atPath: out.appendingPathComponent("Assets").path)) ?? []
            print("saved assets:", assets.sorted().joined(separator: ", "))
            for g in back.groups {
                for l in g.layers where l.kind == .image && SVGStrokes.report(path: l.path).any { print("  still affected after reading back: \(l.name)"); ok = false }
            }
        } catch {
            print("failed: \(error)"); ok = false
        }
        store.undo()
        for (id, path) in before {
            guard let (gi, li) = store.document.indices(ofLayer: id) else { ok = false; continue }
            if store.document.groups[gi].layers[li].path != path { print("  undo left \(store.document.groups[gi].layers[li].path)"); ok = false }
        }
        print(ok ? "PASS" : "FAIL")
    }

    /// --watchedit in.icon out.icon: on the watch preview, scales the top layer for watchOS only (scope set to the
    /// platform) and sets its opacity for all; saves and prints the layer's JSON (render out.icon with ictool on both
    /// platforms to compare).
    static func runWatchEdit() {
        guard let i = arguments.firstIndex(of: "--watchedit"), i + 2 < arguments.count else { exit(2) }
        let store = Store()
        store.open(URL(fileURLWithPath: arguments[i + 1]))
        guard let id = store.document.groups.last?.layers.last?.id else { print("no layer"); exit(1) }
        store.document.platform = .watch
        print("scope title on watch:", StyleVariants.title(store.document.chain.own))
        store.scopes[.composition] = .current
        store.editLayer(id) { $0.scale *= 0.7 }
        store.editLayer(id) { $0.opacity = 0.6 }   // Color stays All
        store.document.platform = .square
        let l = store.document.groups.last!.layers.last!
        print(String(format: "on iOS, macOS: scale %.2f opacity %.2f", l.scale, l.opacity))
        let out = URL(fileURLWithPath: arguments[i + 2])
        try? FileManager.default.removeItem(at: out)
        do {
            try IconFile.write(store.document, to: out)
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: out.appendingPathComponent("icon.json"))) as? [String: Any]
            if let l = ((json?["groups"] as? [[String: Any]])?.first?["layers"] as? [[String: Any]])?.first,
               let data = try? JSONSerialization.data(withJSONObject: l.filter { $0.key.hasPrefix("position") || $0.key.hasPrefix("opacity") }, options: [.prettyPrinted, .sortedKeys]) {
                print(String(data: data, encoding: .utf8) ?? "")
            }
        } catch {
            print("failed: \(error)")
        }
    }

    /// --platformcheck x.icon out.icon: the document inspector's Platforms, as Icon Composer writes them; the platform
    /// shown follows (undo and redo too); preview and export devices; the file written and read back.
    static func runPlatformCheck() {
        guard let i = arguments.firstIndex(of: "--platformcheck"), i + 2 < arguments.count else { exit(2) }
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { print(ok ? "PASS" : "FAIL", name, detail); fflush(stdout) }
        func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }   // (closes the undo manager's event group)
        func json(_ d: SceneDocument) -> String {
            let p = d.icon?.object["supported-platforms"] ?? NSNull()
            return (try? JSONSerialization.data(withJSONObject: p, options: [.sortedKeys, .fragmentsAllowed])).flatMap { String(data: $0, encoding: .utf8) } ?? "?"
        }
        let store = Store()
        store.open(URL(fileURLWithPath: arguments[i + 1]))
        spin()
        let groupsBefore = store.document.groups
        print("opened with", json(store.document))
        for (mode, want) in [(SquarePlatforms.unique, #"["iOS","macOS"]"#), (.iOS, #"["iOS"]"#), (.macOS, #"["macOS"]"#), (.shared, #""shared""#)] {
            store.setPlatforms(squares: mode, watch: true); store.commitUndo(); spin()
            check("\(mode.title) writes", json(store.document) == #"{"circles":["watchOS"],"squares":"# + want + "}", json(store.document))
            check("\(mode.title) reads back", IconFile.squares(of: store.document) == mode)
            let devices = Set(ExportColumn.all(for: store.document, custom: "").compactMap(\.device))
            check("\(mode.title) export devices", devices == [.shared: [.mac, .iPhone, .iPad, .watch], .unique: [.mac, .iPhone, .iPad, .watch],
                                                             .iOS: [.iPhone, .iPad, .watch], .macOS: [.mac, .watch]][mode], "\(devices.map(\.rawValue).sorted())")
            check("\(mode.title) platforms", IconFile.platforms(of: store.document) == mode.platforms + [.watch] && store.document.platform == mode.platforms[0],
                  "\(IconFile.platforms(of: store.document).map(\.title)), shown \(store.document.platform.title)")
        }
        let settings = PreviewSettings()
        settings.device = .mac
        store.setPlatforms(squares: .iOS, watch: true); store.commitUndo(); spin()
        check("iOS Only previews an iOS device", settings.shown(for: store.document.platform).device == .iPhone)
        store.setPlatforms(squares: .shared, watch: true); store.commitUndo(); spin()

        store.document.platform = .watch; spin()
        store.setPlatforms(squares: .shared, watch: false); store.commitUndo(); spin()
        check("watchOS off while shown shows iOS, macOS", store.document.platform == .square && json(store.document) == #"{"squares":"shared"}"#, json(store.document))
        store.setPlatforms(squares: nil, watch: false); spin()
        check("the last one stays on", IconFile.platforms(of: store.document) == [.square])
        store.setPlatforms(squares: .shared, watch: true); store.commitUndo(); spin()
        store.setPlatforms(squares: nil, watch: true); store.commitUndo(); spin()
        check("iOS, macOS off shows watchOS", store.document.platform == .watch && json(store.document) == #"{"circles":["watchOS"]}"#, json(store.document))
        store.undo(); spin()
        check("undo brings iOS, macOS back", IconFile.squares(of: store.document) == .shared, json(store.document))
        store.document.platform = .square; spin()
        store.redo(); spin()
        check("redo shows watchOS again", store.document.platform == .watch, "\(store.document.platform)")
        check("layers untouched", store.document.groups == groupsBefore)

        store.undo(); spin()
        store.setPlatforms(squares: .unique, watch: false); store.commitUndo(); spin()
        let out = URL(fileURLWithPath: arguments[i + 2])
        try? FileManager.default.removeItem(at: out)
        do {
            try IconFile.write(store.document, to: out)
            let read = try IconFile.read(out)
            check("saved and read back", json(read) == #"{"squares":["iOS","macOS"]}"#, json(read))
        } catch {
            check("saved", false, "\(error)")
        }
    }

    /// Runs before the UI starts. Returns true if the process should exit.
    static func runHeadlessIfRequested() -> Bool {
        if arguments.contains("--platformcheck") { runPlatformCheck(); return true }
        if arguments.contains("--explode") { runExplodeCheck(); return true }
        if arguments.contains("--mipmapcheck") { runMipmapCheck(); return true }
        if arguments.contains("--stackcheck") { runStackCheck(); return true }
        if arguments.contains("--planeedgecheck") { runPlaneEdgeCheck(); return true }
        if arguments.contains("--specularcheck") { runSpecularCheck(); return true }
        if arguments.contains("--motioncheck") { runMotionCheck(); return true }
        if arguments.contains("--repeatcheck") { runRepeatCheck(); return true }
        if let i = arguments.firstIndex(of: "--simroundtrip"), i + 2 < arguments.count { MainActor.assumeIsolated { runSimRoundTrip(arguments[i + 1], arguments[i + 2]) }; return true }
        if let i = arguments.firstIndex(of: "--simpos") { MainActor.assumeIsolated { runSimPosition(i + 1 < arguments.count ? arguments[i + 1] : "26.5") }; return true }
        if let i = arguments.firstIndex(of: "--iosprobe"), i + 1 < arguments.count { MainActor.assumeIsolated { runIOSurfaceProbe(arguments[i + 1]) }; return true }
        if let i = arguments.firstIndex(of: "--exportvideo"), i + 2 < arguments.count { MainActor.assumeIsolated { VideoExporter.runHeadless(arguments[i + 1], arguments[i + 2]) }; return true }
        if let i = arguments.firstIndex(of: "--regioncheck"), i + 2 < arguments.count { MainActor.assumeIsolated { runRegionCheck(arguments[i + 1], arguments[i + 2]) }; return true }
        if let i = arguments.firstIndex(of: "--backdropmoviecheck"), i + 1 < arguments.count { MainActor.assumeIsolated { runBackdropMovieCheck(arguments[i + 1]) }; return true }
        if let i = arguments.firstIndex(of: "--tilecheck"), i + 1 < arguments.count { MainActor.assumeIsolated { runTileCheck(arguments[i + 1]) }; return true }
        if let i = arguments.firstIndex(of: "--stackfile"), i + 2 < arguments.count { MainActor.assumeIsolated { runStackFile(arguments[i + 1], arguments[i + 2]) }; return true }
        if arguments.contains("--diffusionprobe") { MainActor.assumeIsolated { runDiffusionProbe() }; return true }
        if arguments.contains("--gencheck") { MainActor.assumeIsolated { runGenCheck() }; return true }
        if arguments.contains("--splitbench") { MainActor.assumeIsolated { runSplitBench() }; return true }
        if let out = value("--glassexport") { MainActor.assumeIsolated { runGlassExport(out) }; return true }
        if let out = value("--explodeglass") { MainActor.assumeIsolated { runExplodeGlassCheck(out) }; return true }
        if let input = value("--appearanceimagecheck"), let image = value("--image"), let out = value("--appearanceimageout") {
            MainActor.assumeIsolated { runAppearanceImageCheck(input, image: image, output: out) }; return true
        }
        if let input = value("--flipcheck"), let out = value("--flipout") { MainActor.assumeIsolated { runFlipCheck(input, out) }; return true }
        if let input = value("--svgeditcheck"), let other = value("--other"), let out = value("--svgeditout") {
            MainActor.assumeIsolated { runSVGEditCheck(input, other: other, folder: out) }; return true
        }
        if let input = value("--textcheck"), let out = value("--textout") { MainActor.assumeIsolated { runTextCheck(input, folder: out) }; return true }
        if let input = value("--pathopscheck"), let out = value("--pathopsout") { MainActor.assumeIsolated { runPathOpsCheck(input, folder: out) }; return true }
        if let input = value("--linkcheck"), let out = value("--linkout") { MainActor.assumeIsolated { runLinkCheck(input, folder: out) }; return true }
        if let input = value("--fillcheck"), let out = value("--fillout") { MainActor.assumeIsolated { runFillCheck(input, folder: out) }; return true }
        if let input = value("--framecheck"), let out = value("--frameout") { MainActor.assumeIsolated { IconFrame.runFrameCheck(input, folder: out) }; return true }
        if let input = value("--shapecheck"), let out = value("--shapeout") { MainActor.assumeIsolated { runShapeCheck(input, folder: out) }; return true }
        if let input = value("--clioptionscheck"), let out = value("--clioptionsout") { MainActor.assumeIsolated { runCLIOptionsCheck(input, folder: out) }; return true }
        if let out = value("--newcheck") { MainActor.assumeIsolated { runNewCheck(folder: out) }; return true }
        if let out = value("--savecheck") { MainActor.assumeIsolated { runSaveCheck(folder: out) }; return true }
        if let out = value("--compatcheck") { MainActor.assumeIsolated { runCompatCheck(folder: out) }; return true }
        if let out = value("--limitscheck") { MainActor.assumeIsolated { runLimitsCheck(folder: out) }; return true }
        if let out = value("--setcheck") { MainActor.assumeIsolated { runSetCheck(folder: out) }; return true }
        if let out = value("--structurecheck") { MainActor.assumeIsolated { runStructureCheck(folder: out) }; return true }
        if let out = value("--arrangecheck") { MainActor.assumeIsolated { runArrangeCheck(folder: out) }; return true }
        if let out = value("--effectscheck") { MainActor.assumeIsolated { runEffectsCheck(folder: out) }; return true }
        if let out = value("--drawcheck") { MainActor.assumeIsolated { runDrawCheck(folder: out) }; return true }
        if let out = value("--fitgridcheck") { MainActor.assumeIsolated { runFitGridCheck(folder: out) }; return true }
        if let out = value("--darkcheck") { MainActor.assumeIsolated { runDarkCheck(folder: out) }; return true }
        if let input = value("--splitcheck") { MainActor.assumeIsolated { runSplitCheck(input) }; return true }
        if let out = value("--cursorsheet") { MainActor.assumeIsolated { runCursorSheet(out) }; return true }
        if arguments.contains("--transformcheck") { MainActor.assumeIsolated { runTransformCheck() }; return true }
        if let out = value("--turncheck") { MainActor.assumeIsolated { runTurnCheck(folder: out) }; return true }
        if let input = value("--rotatecheck"), let out = value("--rotateout") { MainActor.assumeIsolated { runRotateCheck(input, out) }; return true }
        if arguments.contains("--sceneappearancecheck") { MainActor.assumeIsolated { runSceneAppearanceCheck() }; return true }
        if arguments.contains("--glasspresetcheck") { MainActor.assumeIsolated { runGlassPresetCheck() }; return true }
        if arguments.contains("--ringcheck") { runRingCheck(); return true }
        if arguments.contains("--highlightcheck") { runHighlightCheck(); return true }
        if arguments.contains("--strokeconvert") { runStrokeConvert(); return true }
        if let i = arguments.firstIndex(of: "--strokecheck") {
            // --strokecheck [--out dir] a.svg b.svg…: what generation 26 would fill in each SVG (SVGStrokes); with --out,
            // the converted copies are written there.
            let out = value("--out").map { URL(fileURLWithPath: $0) }
            if let out { try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true) }
            var flagged = 0, total = 0
            for path in arguments[(i + 1)...] where path.lowercased().hasSuffix(".svg") {
                total += 1
                let t = CFAbsoluteTimeGetCurrent()
                guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { print("\(path): unreadable"); continue }
                let c = SVGStrokes.converted(text)
                let ms = (CFAbsoluteTimeGetCurrent() - t) * 1000
                if let c {
                    flagged += 1
                    print(String(format: "%@: %d strokes, %d hidden (%.1f ms)", path, c.report.strokes, c.report.hidden, ms))
                    if let out { try? c.text.write(to: out.appendingPathComponent("\(flagged)-" + URL(fileURLWithPath: path).lastPathComponent), atomically: true, encoding: .utf8) }
                } else if arguments.contains("--all") {
                    print(String(format: "%@: fine (%.1f ms)", path, ms))
                }
            }
            print("\(flagged) of \(total) SVGs would change")
            return true
        }
        if arguments.contains("--svgsweep") {   // every layered app icon imported; with VITRO_SVGLOG, each SVG layer's round trip
            let folder = URL(fileURLWithPath: value("--svgsweep") ?? NSTemporaryDirectory()).appendingPathComponent("svgsweep")
            for item in MacApps.items() where item.kind == "Icon Composer" {
                guard case .app(let path) = item.what, let source = try? IconImport.source(for: URL(fileURLWithPath: path)),
                      let names = try? IconImport.stackNames(source.catalog) else { continue }
                guard let name = source.iconName.flatMap({ names.contains($0) ? $0 : nil }) ?? names.first else { continue }
                fputs("app: \(item.title)\n", stderr)
                _ = try? IconImport.makeIcon(catalog: source.catalog, name: name, title: item.title,
                                             in: folder.appendingPathComponent(UUID().uuidString), iconFile: source.iconFile)
            }
            fputs("sweep done\n", stderr)
            return true
        }
        if arguments.contains("--simgen") { runSimGenCheck(); return true }
        if let i = arguments.firstIndex(of: "--exportcheck"), i + 2 < arguments.count {   // --exportcheck x.icon dir [--every] [--plain] …
            guard let doc = try? IconFile.read(URL(fileURLWithPath: arguments[i + 1])) else { print("unreadable"); return true }
            let dir = URL(fileURLWithPath: arguments[i + 2])
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var settings = ExportSettings()
            let columns = ExportColumn.all(for: doc, custom: value("--custom") ?? "")
            if arguments.contains("--every") {   // every appearance at every size
                settings.cells = Set(Appearance.allCases.flatMap { a in columns.map { ExportSettings.key(a, $0) } })
            } else {   // every appearance full size, and Default and Dark at every size
                settings.cells = Set(Appearance.allCases.flatMap { a in columns.filter { $0.full || a == .default || a == .dark }.map { ExportSettings.key(a, $0) } })
            }
            settings.vitroEffects = !arguments.contains("--plain")
            settings.overview = arguments.contains("--overview")
            settings.icns = arguments.contains("--icns")
            settings.subfolders = arguments.contains("--subfolders")
            settings.macShadow = arguments.contains("--shadow")
            if arguments.contains("--both") { settings.direction = .both }
            let exporter = IconSetExporter()
            var finished: String?
            let name = URL(fileURLWithPath: arguments[i + 1]).deletingPathExtension().lastPathComponent
            let t0 = CFAbsoluteTimeGetCurrent()
            exporter.run(doc, name: name, settings: settings, backdrop: nil, folder: dir) { finished = $0 }
            while finished == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            print(finished!, String(format: "(%.1f s)", CFAbsoluteTimeGetCurrent() - t0))
            // Every file the right size?
            var wrong = 0, files = 0
            let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)
            while let url = e?.nextObject() as? URL {
                guard url.pathExtension == "png", !url.lastPathComponent.hasSuffix("Overview.png"),
                      let src = CGImageSourceCreateWithURL(url as CFURL, nil), let im = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
                files += 1
                let base = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "-RTL", with: "")
                guard let c = columns.first(where: { base.hasSuffix("-" + $0.token) }) else { continue }
                if im.width != c.pixels || im.height != c.pixels { wrong += 1; print("  wrong size: \(url.lastPathComponent) \(im.width)×\(im.height), expected \(c.pixels)") }
            }
            print("\(files) PNG files, \(wrong) of the wrong size")
            return true
        }
        if let i = arguments.firstIndex(of: "--fitcheck"), i + 1 < arguments.count {   // --fitcheck x.icon …: Fit to Grid on everything
            for path in arguments.dropFirst(i + 1) where path.hasSuffix(".icon") {
                guard let doc = try? IconFile.read(URL(fileURLWithPath: path)) else { print("\(path): unreadable"); continue }
                var subjects: [(String, FitSubject)] = [("canvas", .canvas)]
                for g in doc.groups { subjects.append(("group \(g.name)", .group(g.id))); for l in g.layers { subjects.append(("layer \(l.name)", .layer(l.id))) } }
                var worst = 0.0, worstAt = ""
                for (name, subject) in subjects where doc.canFit(subject) {
                    for t in GridTarget.allCases {
                        for (inside, keep) in [(false, false), (true, false), (false, true)] where !inside || t.isCircle {
                            guard let before = doc.fitExtent(subject), let after = doc.fitted(subject, to: t, keepCentre: keep, inside: inside),
                                  let e = after.fitExtent(subject) else { print("\(name) \(t.title): failed"); continue }
                            let r = t.rect(canvas: doc.canvas)
                            let size = inside ? 2 * e.reach : max(e.box.width, e.box.height)
                            let centre = keep ? CGPoint(x: before.box.midX, y: before.box.midY) : CGPoint(x: r.midX, y: r.midY)
                            let err = max(abs(size - r.width), abs(e.box.midX - centre.x), abs(e.box.midY - centre.y))
                            if err > worst { worst = err; worstAt = "\(name) → \(t.title)\(inside ? " inside" : "")\(keep ? " keep" : "")" }
                            if arguments.contains("--verbose") {
                                print(String(format: "%@ → %@%@%@: %.3f × %.3f at (%.3f, %.3f), reach %.3f", name, t.title, inside ? " inside" : "", keep ? " keep" : "",
                                             e.box.width, e.box.height, e.box.midX, e.box.midY, e.reach))
                            }
                        }
                    }
                }
                // Rectangles dragged out on the grid: the corner 2 × 2 cells, a landscape and a portrait one.
                let u = IconGrid.square(doc.canvas), s = u.width / 1024
                let regions = [("corner", CGRect(x: 640, y: 640, width: 256, height: 256)), ("landscape", CGRect(x: 128, y: 256, width: 768, height: 512)),
                               ("portrait", CGRect(x: 256, y: 128, width: 512, height: 768))]
                    .map { ($0.0, CGRect(x: u.minX + $0.1.minX * s, y: u.minY + $0.1.minY * s, width: $0.1.width * s, height: $0.1.height * s)) }
                for (name, subject) in subjects where doc.canFit(subject) {
                    for (rn, r) in regions {
                        guard let after = doc.fitted(subject, inRegion: r), let e = after.fitExtent(subject) else { print("\(name) \(rn): failed"); continue }
                        // As large as fits: one side meets the rectangle, the other within it; centred.
                        let meets = min(abs(e.box.width - r.width), abs(e.box.height - r.height))
                        let over = max(0, e.box.width - r.width, e.box.height - r.height)
                        let err = max(meets, over, abs(e.box.midX - r.midX), abs(e.box.midY - r.midY))
                        if err > worst { worst = err; worstAt = "\(name) → \(rn)" }
                    }
                }
                print(String(format: "%@: %d subjects, worst miss %.4f pt (%@)", (path as NSString).lastPathComponent, subjects.filter { doc.canFit($0.1) }.count, worst, worstAt))
                if let dir = value("--fitsave") {   // the whole icon fitted, effects off, to render with ictool; and without its layers
                    var plain = doc
                    for gi in plain.groups.indices {
                        plain.groups[gi].specular = .off; plain.groups[gi].shadow = .off
                        plain.groups[gi].translucencyOn = false; plain.groups[gi].blurOn = false; plain.groups[gi].refractionOn = false
                    }
                    let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
                    for (t, inside) in [(GridTarget.square768, false), (.square512, false), (.circle820, false), (.circle820, true), (.circle204, true)] {
                        guard let fitted = plain.fitted(.canvas, to: t, inside: inside), let e = fitted.fitExtent(.canvas) else { continue }
                        let tag = "\(name)-\(Int(t.size))\(t.isCircle ? "c" : "s")\(inside ? "i" : "")"
                        _ = try? IconFile.write(fitted, to: URL(fileURLWithPath: dir).appendingPathComponent(tag + ".icon"))
                        var hidden = fitted
                        for gi in hidden.groups.indices { for li in hidden.groups[gi].layers.indices { hidden.groups[gi].layers[li].visible = false } }
                        _ = try? IconFile.write(hidden, to: URL(fileURLWithPath: dir).appendingPathComponent(tag + "-hidden.icon"))
                        print(String(format: "  wrote %@: box %.2f %.2f %.2f %.2f, reach %.2f", tag, e.box.minX, e.box.minY, e.box.maxX, e.box.maxY, e.reach))
                    }
                }
            }
            return true
        }
        if let i = arguments.firstIndex(of: "--autogradient") {   // --autogradient r,g,b …: the renderer's two colours and Fill.automaticGradient's, 8-bit sRGB
            for arg in arguments.dropFirst(i + 1) {
                let v = arg.split(separator: ",").compactMap { Double($0) }
                let t0 = CFAbsoluteTimeGetCurrent()
                guard v.count == 3, let (t, b) = AutomaticGradient.colors(RGBA(r: v[0], g: v[1], b: v[2])) else { continue }
                let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                func q(_ c: RGBA) -> String { [c.r, c.g, c.b].map { String(format: "%.1f", $0 * 255) }.joined(separator: ",") }
                let (ft, fb) = Fill.automaticGradient(RGBA(r: v[0], g: v[1], b: v[2]))
                print("\(arg): top \(q(t)) bottom \(q(b))" + String(format: " (%.1f ms)", ms) + "; computed top \(q(ft)) bottom \(q(fb))")
            }
            return true
        }
        if arguments.contains("--stepcheck") { runStepCheck(); return true }
        if arguments.contains("--lendcheck") { runLendCheck(); return true }
        if arguments.contains("--fadecheck") { runFadeCheck(); return true }
        if arguments.contains("--crossingcheck") { runCrossingCheck(); return true }
        if arguments.contains("--piececheck") { runPieceCheck(); return true }
        if arguments.contains("--arrangecheck") { runArrangeCheck(); return true }
        if let i = arguments.firstIndex(of: "--placecheck"), i + 2 < arguments.count {
            // --placecheck out.icon image…: each image added to a new icon (nothing selected, so a group each), saved.
            let store = Store()
            store.document = IconFile.newDocument()
            for path in arguments[(i + 2)...] {
                store.selection = nil
                store.addImage(URL(fileURLWithPath: path))
            }
            for g in store.document.groups {
                for l in g.layers { print("\(g.name) / \(l.name): \(l.kind) \(store.document.frame(of: l, in: g).integral)") }
            }
            let out = URL(fileURLWithPath: arguments[i + 1])
            try? FileManager.default.removeItem(at: out)
            do { try IconFile.write(store.document, to: out); print("wrote \(out.path)") } catch { print("FAIL \(error)") }
            return true
        }
        if arguments.contains("--edgecheck") { runEdgeCheck(); return true }
        if arguments.contains("--refrsize") { runRefractionSize(); return true }
        if arguments.contains("--neardiff") { runNearDiff(); return true }
        if arguments.contains("--iconcheck") { runIconCheck(); return true }
        if arguments.contains("--dispersioncheck") { runDispersionCheck(); return true }
        if arguments.contains("--reusecheck") { runReuseCheck(); return true }
        if arguments.contains("--glassbench") { runGlassBench(); return true }
        if arguments.contains("--previewcheck") { runPreviewCheck(); return true }
        if arguments.contains("--morphmaskcheck") { runMorphMaskCheck(); return true }
        if arguments.contains("--livelightcheck") { runLiveLightCheck(); return true }
        if arguments.contains("--shadowcheck") { runShadowCheck(); return true }
        if arguments.contains("--residualcheck") { runResidualCheck(); return true }
        if arguments.contains("--iconedit") { runIconEdit(); return true }
        if arguments.contains("--darkedit") { runDarkEdit(); return true }
        if arguments.contains("--watchedit") { runWatchEdit(); return true }
        if arguments.contains("--importcheck") { runImportCheck(); return true }
        if arguments.contains("--importapp") { runImportApp(); return true }
        if arguments.contains("--simcheck") { runSimCheck(); return true }
        if arguments.contains("--graphiccheck") { runGraphicCheck(); return true }
        if arguments.contains("--simstacks") { runSimStacks(); return true }
        if arguments.contains("--langcheck") { runLangCheck(); return true }
        if arguments.contains("--calendarcheck") { runCalendarCheck(); return true }
        if arguments.contains("--clockcheck") { runClockCheck(); return true }
        if arguments.contains("--rtlcheck") { runRTLCheck(); return true }
        if arguments.contains("--importscleanup") {   // with -importsFolder dir: cleans dir as a launch would, lists what is left
            ImportsFolder.cleanUp()
            let left = (try? FileManager.default.contentsOfDirectory(atPath: ImportsFolder.root.path)) ?? []
            print("root \(ImportsFolder.root.path); session \(ImportsFolder.session.lastPathComponent); left: \(left.sorted())")
            return true
        }
        if let path = value("--iconbench") {   // render cost per preview resolution (VITRO_NOMASK=1 for the full-bleed path)
            guard let doc = try? IconFile.read(URL(fileURLWithPath: path)) else { exit(2) }
            let engine = RenderEngine()
            for g in doc.groups { for l in g.layers {   // each layer's bitmap at 2x, and the drawn-part scan
                let t = CFAbsoluteTimeGetCurrent()
                guard let image = Rasterizer.image(for: l, pixelScale: 2 * g.scale) else { continue }
                let t1 = CFAbsoluteTimeGetCurrent()
                _ = Rasterizer.contentRect(image)
                print(String(format: "  %@ (%@, fill %@): bitmap %.0f ms, scan %.0f ms, %dx%d", l.name, URL(fileURLWithPath: l.path).pathExtension, l.fill.kind.rawValue,
                             (t1 - t) * 1000, (CFAbsoluteTimeGetCurrent() - t1) * 1000, image.width, image.height))
            } }
            for scale in [0.75, 1, 1.5, 2] {
                let t0 = CFAbsoluteTimeGetCurrent()
                let first = engine.render(doc, scale: scale, cached: true)
                let t1 = CFAbsoluteTimeGetCurrent()
                var again: [Double] = []
                for _ in 0..<5 { let t = CFAbsoluteTimeGetCurrent(); _ = engine.render(doc, scale: scale, cached: true); again.append((CFAbsoluteTimeGetCurrent() - t) * 1000) }
                again.sort()
                var aa: [Double] = []
                for _ in 0..<4 { let t = CFAbsoluteTimeGetCurrent(); _ = engine.render(doc, scale: scale, cached: true, supersample: 2); aa.append((CFAbsoluteTimeGetCurrent() - t) * 1000) }
                aa.sort()
                print(String(format: "scale %.2f (%d px): new scale %.0f ms (finalize %.0f, render %.0f) · same scale again %.0f ms · still frame (2× AA) %.0f ms",
                             scale, Int(1024 * scale), (t1 - t0) * 1000, first.finalizeMs, first.renderMs, again[2], aa[1]))
            }
            return true
        }
        guard let out = value("--snapshot") else { return false }
        if let problem = GRRenderer.loadProblem() { print(problem); exit(3) }
        var doc = sampleDocument()
        let scale = value("--scale").flatMap(Double.init) ?? 1
        let frame = RenderEngine().render(doc, scale: scale, cached: false)
        print(GRRenderer.environmentInfo())
        guard let image = frame.image, Rasterizer.writePNG(image, to: URL(fileURLWithPath: out)) else { print("render failed"); exit(6) }
        if let n = value("--bench").flatMap(Int.init) {
            let engine = RenderEngine()
            var totals: [Double] = []
            for i in 0..<(n + 4) {
                doc.groups[0].layers[0].x = 500 + 900 * Double(i) / Double(n + 4)
                let t = CFAbsoluteTimeGetCurrent()
                _ = engine.render(doc, scale: scale, cached: true)
                if i >= 4 { totals.append((CFAbsoluteTimeGetCurrent() - t) * 1000) }
            }
            totals.sort()
            print(String(format: "bench %d frames: median %.2f ms, p95 %.2f ms", n, totals[n / 2], totals[Int(Double(n) * 0.95)]))
        }
        print("\(image.width)x\(image.height)  finalize \(String(format: "%.1f", frame.finalizeMs)) ms  render \(String(format: "%.1f", frame.renderMs)) ms")
        return true
    }

    /// --shot group|canvas|layer|none [--open x.icon | --import x.app] [--splitscene [--abovegen 26]] [--simsheet query [--simruntime 26.5] [--simimport]] [--pane render|arrange] [--dark] [--scope color|glass|composition] [--pads] [--gen26 [--lend]]: set up a
    /// static state, print the window id, quit. With --open the top group / its top layer is selected.
    static func runShotIfRequested(_ store: Store) -> Bool {
        if arguments.contains("--glasswall") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { runGlassWall() }; return true }
        if arguments.contains("--eyecheck") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { runEyeCheck(store) }; return true }
        if arguments.contains("--dropcheck") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { runDropCheck(store) }; return true }
        if let input = value("--appearancefadecheck") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { runAppearanceFadeCheck(store, input) }; return true }
        if arguments.contains("--editedcheck") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { runEditedCheck(store) }; return true }
        if arguments.contains("--blendpreviewcheck") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { runBlendPreviewCheck(store) }; return true }
        if arguments.contains("--outlinecheck") { DispatchQueue.global().async { runOutlineCheck() }; return true }
        if arguments.contains("--rendertput") { DispatchQueue.global().async { runRenderThroughput() }; return true }
        guard let what = value("--shot") else { return false }
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "screenshot")
        NSApp.activate()
        if let path = value("--import") {   // File ▸ Import Icon from App…
            store.importIcon(from: URL(fileURLWithPath: path))
            print("imported \(store.title), generation \(store.document.generation)"); fflush(stdout)
        }
        if let path = value("--open") {
            store.open(URL(fileURLWithPath: path))
            if let a = value("--lightAngle").flatMap(Double.init) { store.document.lightAngle = a }
        } else if value("--import") == nil { store.document = sampleDocument() }
        if arguments.contains("--splitscene") {   // a System Glass capsule between Icon Glass groups
            var d = splitScene()
            if let g = value("--abovegen").flatMap(Int.init) {   // the groups above it in a generation of their own
                for i in d.groups.indices where d.groups[i].name.hasPrefix("Above") { d.groups[i].generation = g }
            }
            store.document = d
        }
        if let k = value("--dispersion").flatMap(Double.init) {   // every group refracts and disperses by k
            for gi in store.document.groups.indices { store.document.groups[gi].refractionOn = true; store.document.groups[gi].dispersion = k }
        }
        if arguments.contains("--dark") { store.document.appearance = .dark }
        // --shotglass preset [--glassadjust name=v,…] [--glassoverride key=v,…]: the groups as System Glass, so changed
        // (with --glassopen Group,… and --glassfilter all|changed, how Advanced starts)
        if let p = value("--shotglass") {
            var s = SystemGlassSettings(preset: p)
            for (flag, isAdjust) in [("--glassadjust", true), ("--glassoverride", false)] {
                for pair in (value(flag) ?? "").split(separator: ",") {
                    let kv = pair.split(separator: "=")
                    guard kv.count == 2, let x = Double(kv[1]) else { continue }
                    if isAdjust { s.adjust[String(kv[0])] = x } else { s.overrides[String(kv[0])] = .number(x) }
                }
            }
            if let name = value("--glasscustom") {   // saved as the user's preset of that name (this copy's library), chosen
                let base = s
                let p = MainActor.assumeIsolated {
                    let lib = CustomGlassPresets.shared
                    let p = lib.all.first { $0.name == name } ?? CustomGlassPreset(name: name, from: base, tintAndLight: false)
                    lib.put(p)
                    return p
                }
                p.apply(to: &s)
            }
            for gi in store.document.groups.indices { store.document.groups[gi].renderer = .system; store.document.groups[gi].systemGlass = s }
        }
        if let a = value("--appearance").flatMap(Appearance.init(rawValue:)) { store.document.appearance = a }
        if value("--platform") == "watch" { store.document.platform = .watch }
        if arguments.contains("--gen26") { store.document.generation = 26 }   // (a bare "26" argument AppKit takes for a file to open)
        if arguments.contains("--lend") { store.document.refractionFrom27 = true }   // 26 with 27's refraction
        if let s = value("--scope").flatMap({ v in StyleSection.allCases.first { $0.rawValue.lowercased().hasPrefix(v) } }) { store.scopes[s] = .current }
        store.expanded = Set(store.document.groups.map(\.id))
        let opened = value("--open") != nil || value("--import") != nil
        switch what {
        case "group": store.selection = .group((opened ? store.document.groups.last : store.document.groups.first)!.id)
        case "canvas": store.selection = .canvas
        case "layer": store.selection = .layer((opened ? store.document.groups.last!.layers.last : store.document.groups[0].layers.first)!.id)
        default: store.selection = nil
        }
        // --edgehighlight outline|each: Insert ▸ Edge Highlight on the selection (with --shot canvas, every layer)
        if let m = value("--edgehighlight") { store.addEdgeHighlight(each: m == "each") }
        if arguments.contains("--pads"), case .group(let id)? = store.selection, let i = store.document.groups.firstIndex(where: { $0.id == id }) {
            // --pads: refraction on and a custom fade curve, so both pads show
            store.document.groups[i].refractionOn = true
            store.document.groups[i].fade.curve = FadeCurve.Preset.easeInOut.curve
        }
        if let pane = value("--pane").flatMap(InspectorPane.init(rawValue:)) { store.inspectorPane = pane }
        if let z = value("--zoom").flatMap(Double.init) { store.zoom = z }
        // --browser apps|graphic|types|stacks|dynamic|recent|sim[:runtime]|folder:/path [query] [--browserimport]: the icon browser
        // (File ▸ Import Icon…, without its reminder) on that source, searching, optionally selecting (--browserselect)
        // or importing the first match.
        // --simsheet query [--simruntime 26.5] [--simimport] and --graphicsheet query [--graphicimport] (the sheets
        // they replace) open it on the Simulator or Graphic Icons.
        var browser: (source: String, query: String?, first: Bool)?
        for (flag, src, imp) in [("--browser", "", "--browserimport"), ("--simsheet", "sim", "--simimport"), ("--graphicsheet", "graphic", "--graphicimport")] {
            guard let i = arguments.firstIndex(of: flag) else { continue }
            // (Not an option: "--…" is Vitro's, "-key value" sets a default for this run.)
            func word(_ k: Int) -> String? { k < arguments.count && !arguments[k].hasPrefix("-") ? arguments[k] : nil }
            var next = word(i + 1)
            var source = src
            if src.isEmpty { source = next ?? "apps"; next = next == nil ? nil : word(i + 2) }
            if src == "sim", let r = value("--simruntime") { source = "sim:" + r }
            browser = (source, next, arguments.contains(imp))
        }
        if let n = value("--browsercycle").flatMap(Int.init) {   // opened, looked at, closed: n times
            IconBrowserView.cycleTest = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.5))
                let warn = arguments.contains("--browsercyclewarn")   // the reminder shown and Continue clicked, as chosen
                for k in 1...n {
                    if warn {
                        let t = Timer(timeInterval: 0.6, repeats: false) { _ in
                            MainActor.assumeIsolated {
                                let all = cycleButtons(in: NSApp.modalWindow?.contentView)
                                all.first { $0.title == "Continue" }?.performClick(nil)
                            }
                        }
                        RunLoop.main.add(t, forMode: .common)
                        IconBrowser.open(store)
                    } else { IconBrowser.open(store, warn: false) }
                    try? await Task.sleep(for: .seconds(4))
                    if let t = IconBrowserView.coverFlowTracker {
                        print(String(format: "cycle %d: title %d, covers at %.3f, window %d", k, t.centre + 1, t.offset / 176 + 1,
                                     IconBrowser.window?.windowNumber ?? 0)); fflush(stdout)
                    }
                    try? await Task.sleep(for: .seconds(1.5))   // (a shot taken meanwhile)
                    if warn { IconBrowser.window?.performClose(nil) } else { IconBrowser.window?.close() }
                    try? await Task.sleep(for: .seconds(1.5))
                }
                print("cycle done"); fflush(stdout)
            }
        }
        if arguments.contains("--browserwarn") {   // File ▸ Import Icon… as chosen: the reminder first
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { IconBrowser.open(store) }
        }
        if let b = browser {
            IconBrowserView.initialSearch = b.query ?? ""
            IconBrowserView.importFirst = b.first
            IconBrowserView.selectFirst = arguments.contains("--browserselect")
            IconBrowserView.autoScroll = arguments.contains("--browserscroll")
            let codes: [String: UInt16] = ["left": 123, "right": 124, "down": 125, "up": 126, "return": 36]
            IconBrowserView.keys = (value("--browserkeys") ?? "").split(separator: ",").compactMap { codes[String($0)] }
            IconBrowserView.scrubTo = value("--browserscrub").flatMap(Double.init)
            IconBrowserView.flowTest = arguments.contains("--browserflow")
            IconBrowserView.toggleTest = arguments.contains("--browsertoggle")
            IconBrowserView.switchTest = arguments.contains("--browserswitch")
            IconBrowserView.reloadTest = arguments.contains("--browserreload")
            IconBrowserView.swipeTest = arguments.contains("--flowswipe")
            let named: [String: BrowserSource] = ["apps": .applications, "graphic": .graphic, "types": .types, "stacks": .systemStacks,
                                                  "dynamic": .dynamic, "recent": .recent]
            if b.source.hasPrefix("sim") {
                let q = b.source.split(separator: ":").dropFirst().first.map(String.init)
                let runtimes = SimulatorIcons.runtimes()
                IconBrowserView.initialSource = (q.flatMap { q in runtimes.first { $0.name.contains(q) || $0.build == q } }
                    ?? runtimes.first { $0.platform == "iOS" } ?? runtimes.first).map(BrowserSource.simulator)
            } else if b.source.hasPrefix("folder:") {
                IconBrowserView.initialSource = .folder(String(b.source.dropFirst(7)))
            } else {
                IconBrowserView.initialSource = named[b.source] ?? .applications
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { IconBrowser.open(store, warn: false) }
            if let s = value("--closemain").flatMap(Double.init) {   // the editor's window closed: does the browser go with it?
                DispatchQueue.main.asyncAfter(deadline: .now() + s) {
                    print("browser open before: \(IconBrowser.window != nil)")
                    IconBrowser.mainWindow?.performClose(nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { print("browser open after closing the editor: \(IconBrowser.window != nil)"); fflush(stdout) }
                }
            }
        }
        if arguments.contains("--choosepicture") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { store.choosingBackdropPicture = true } }
        if arguments.contains("--fixedbackdrop") { CanvasNSView.fixedBackdropOverride = true }
        if let b = value("--backdrop") {   // a picture backdrop, or "solid"
            if let kind = BackdropKind(rawValue: b) { store.backdropKind = kind }
            else { store.backdropURL = URL(fileURLWithPath: b); store.backdropKind = .picture }
        }
        if arguments.contains("--nostats") { store.showStats = false }   // no performance overlay (side-by-side UI captures)
        if let grid = value("--grid") { store.showGrid = true; store.gridStyle = GridStyle(rawValue: grid) ?? .dark }
        if let maps = value("--glassmaps") { store.glassMaps = GlassMapsView(rawValue: maps) ?? .height }   // View ▸ Glass Maps
        showPreviewIfRequested(store)
        if arguments.contains("--exploded") {   // the exploded view, entered once the window is up
            if let v = value("--explodeview")?.split(separator: ",").compactMap({ Double($0) }), v.count >= 2 {   // yaw,pitch[,spacing]
                store.explodeCamera.yaw = v[0]
                store.explodeCamera.pitch = v[1]
                if v.count > 2 { store.explodeCamera.spacing = v[2] }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { store.exploded = true }
            if let a = value("--lightLater").flatMap(Double.init) {   // the light turned once the view is up (relit, not rebuilt)
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { store.document.lightAngle = a }
            }
            if let after = value("--explodeleave").flatMap(Double.init) {   // and left again (the leave animation)
                DispatchQueue.main.asyncAfter(deadline: .now() + after) { store.toggleExploded() }
            }
            // --explodecycle n [--explodecycleevery s] [--explodecyclezoom]: out and in again n times, s seconds (4) each way;
            // with --explodecyclezoom at another zoom each time in
            if let n = value("--explodecycle").flatMap(Int.init) {
                let every = value("--explodecycleevery").flatMap(Double.init) ?? 4, zooming = arguments.contains("--explodecyclezoom")
                for i in 0..<(2 * n) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 6 + Double(i) * every) {
                        store.toggleExploded()
                        if zooming, i % 2 == 1 { store.explodeCamera.zoom = [1, 1.6, 2.2, 1.3][(i / 2) % 4] }
                    }
                }
            }
        }
        if let f = value("--inspectorscroll").flatMap(Double.init) {   // the inspector scrolled to f (0 top, 1 bottom)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                guard let root = NSApp.windows.first(where: { $0.isVisible && $0.frame.height > 200 })?.contentView else { return }
                func all(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? [] + v.subviews.flatMap(all) }
                guard let sv = all(root).filter({ $0.documentView != nil }).max(by: { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }),
                      let doc = sv.documentView else { return }
                let room = max(doc.frame.height - sv.contentView.bounds.height, 0)
                sv.contentView.scroll(to: NSPoint(x: 0, y: doc.isFlipped ? room * f : room * (1 - f)))
                sv.reflectScrolledClipView(sv.contentView)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.height > 200 }) { print("window \(window.windowNumber)") }
            for w in NSApp.windows where w.isVisible && String(describing: type(of: w)).contains("Popover") { print("popover \(w.windowNumber)") }
            fflush(stdout)
            if !arguments.contains("--stay") {   // --stay keeps the window open (for driving it with events)
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { NSApp.terminate(nil) }
            }
        }
        return true
    }

    /// --previewgrid: the preview, entered once the window is up. --previewsingle: the canvas's appearance alone (else a board
    /// for each of --previewappearances).
    private static func showPreviewIfRequested(_ store: Store) {
        guard arguments.contains("--previewgrid") else { return }
        // --previewappearances default,dark (raw values; else all), --previewdevice mac|iPhone|iPad,
        // --previewscale n, --previewhero points (the size in the large place)
        let ps = store.previewSettings
        ps.compare = !arguments.contains("--previewsingle")   // (the self-tests compare, as they did)
        ps.appearances = Set((value("--previewappearances")?.split(separator: ",").compactMap { Appearance(rawValue: String($0)) }) ?? Appearance.allCases)
        if let d = value("--previewdevice").flatMap(PreviewDevice.init(rawValue:)) { ps.device = d }
        if let s = value("--previewscale").flatMap(Int.init) { ps.scale = s }
        ps.hero = value("--previewhero").flatMap(Double.init)
        ps.cards = arguments.contains("--previewcards")
        let delay = value("--previewdelay").flatMap(Double.init) ?? 0.8
        // --previewfocus mac|iPhone|iPad|watch, --previewzoom 2: the camera moved once the tiles are in
        // --previewcenter x,y: that point of the canvas (points at zoom 1) in the middle
        let focus = value("--previewfocus").flatMap(PreviewDevice.init(rawValue:)), zoom = value("--previewzoom").flatMap(Double.init)
        let center = value("--previewcenter")?.split(separator: ",").compactMap { Double($0) }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            store.togglePreviewGrid()
            if focus != nil || zoom != nil || center != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    store.previewCanvas?.focus(focus, zoom: zoom, center: center.flatMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil })
                }
            }
        }
        if arguments.contains("--previewlightsizecheck") {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay + 3) {
                guard let canvas = store.previewCanvas else { print("FAIL no preview"); exit(1) }
                canvas.checkLightSizeChanges()
            }
        }
        if arguments.contains("--previewlightbench") {   // turns the light for 4 s: frame gaps and updates printed
            DispatchQueue.main.asyncAfter(deadline: .now() + (value("--previewbenchat").flatMap(Double.init) ?? 5)) { store.previewCanvas?.startLightBench() }
        }
        if arguments.contains("--previewbench") {   // pans for 4 s: frame times printed
            DispatchQueue.main.asyncAfter(deadline: .now() + (value("--previewbenchat").flatMap(Double.init) ?? 5)) { store.previewCanvas?.startBench() }
        }
        if let after = value("--previewleave").flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + after) { store.togglePreviewGrid() }
        }
        if let flip = value("--previewflip") {   // hero (16 pt or the smallest), scale, appearances (two fewer), device or cards, 3 s in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay + 3) {
                let s = store.previewSettings
                switch flip {
                case "hero": s.hero = s.shown(for: store.document.platform).device.sizes.last
                case "scale": s.scale = s.scale == 1 ? 2 : 1
                case "appearances": s.appearances = Set(Appearance.allCases.filter { s.appearances.contains($0) }.dropLast(2))
                case "device": s.device = s.device == .mac ? .iPhone : .mac
                default: s.cards.toggle()
                }
            }
        }
        if let n = value("--previewcycle").flatMap(Int.init) {   // in and out n times more, 3 s each way
            for i in 0..<(2 * n) { DispatchQueue.main.asyncAfter(deadline: .now() + delay + 3 + Double(i) * 3) { store.togglePreviewGrid() } }
        }
    }

    static func runIfRequested(_ store: Store) {
        // Tests and shots replace their documents with nobody to answer; --answerchanges tests the question itself.
        Store.answerChanges = value("--answerchanges")
        if Store.answerChanges == nil, arguments.contains(where: { ["--selftest", "--shot", "--listapps"].contains($0) || $0.hasPrefix("--memtag") }) {
            store.asksAboutChanges = false
        }
        if let path = value("--changetest") { runChangeTest(store, path: path); return }
        if arguments.contains("--listapps") {   // what Applications lists in the icon browser, and how long it takes
            let t = CFAbsoluteTimeGetCurrent()
            let items = MacApps.items()
            for i in items { print("app\t\(i.title)\t\(i.kind)\t\(i.detail)") }
            print(String(format: "apps: %d in %.2f s", items.count, CFAbsoluteTimeGetCurrent() - t)); fflush(stdout)
            exit(0)
        }
        if let i = arguments.firstIndex(of: "--systemglass") {   // the scene's groups as System Glass [with that preset]
            let preset = i + 1 < arguments.count && !arguments[i + 1].hasPrefix("--") ? arguments[i + 1] : SystemGlassPresets.regularID
            var d = store.document
            if arguments.contains("--glasstext") {   // and a text group above, to see a shape drawn as a distance field
                d.groups.append(GroupModel(name: "Text", layers: [LayerModel(name: "Text", kind: .text, x: 960, y: 820, text: "Glass", fontSize: 300, fontWeight: 8)]))
            }
            for gi in d.groups.indices { d.groups[gi].renderer = .system; d.groups[gi].systemGlass = SystemGlassSettings(preset: preset) }
            if arguments.contains("--glasssandwich") {   // Icon Glass below and above the System Glass capsule
                var below = GroupModel(name: "Below", layers: [LayerModel(name: "Square", kind: .shape, x: 760, y: 450, width: 420, height: 420, radius: 90)])
                below.translucency = 0.5
                below.refractionOn = true
                var above = GroupModel(name: "Above", layers: [LayerModel(name: "Text", kind: .text, x: 1100, y: 640, text: "Glass", fontSize: 300, fontWeight: 8)])
                above.translucency = 0.5
                above.refractionOn = true
                d.groups.insert(below, at: 0)
                d.groups.append(above)
            }
            if let s = value("--glassshift") {   // "dx,dy": the System Glass groups' layers moved (past the canvas's edge)
                let v = s.split(separator: ",").compactMap { Double($0) }
                for gi in d.groups.indices where d.groups[gi].usesSystemGlass {
                    for li in d.groups[gi].layers.indices { d.groups[gi].layers[li].x += v.first ?? 0; d.groups[gi].layers[li].y += v.count > 1 ? v[1] : 0 }
                }
            }
            if let a = value("--lightAngle").flatMap(Double.init) { d.lightAngle = a }   // radians, as the document
            if let t = value("--glasstint") { for gi in d.groups.indices where d.groups[gi].usesSystemGlass { d.groups[gi].systemGlass?.tint = GlassValue.rgba(t.split(separator: ",").compactMap { Double($0) }) } }
            store.document = d
        }
        if let n = value("--glassprops") { MainActor.assumeIsolated { SystemGlassProps.run(n) }; return }
        if let out = value("--glasssheet") { MainActor.assumeIsolated { SystemGlassCheck.sheet(out: out) }; return }
        if let out = value("--glasscompare") { MainActor.assumeIsolated { SystemGlassCheck.run(out: out) }; return }
        if let out = value("--glassoffscreen") { MainActor.assumeIsolated { SystemGlassCheck.offscreen(out: out) }; return }
        if runShotIfRequested(store) { return }
        guard arguments.contains("--selftest") else { return }
        // A background app's timers are throttled (App Nap), which made the numbers meaningless.
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "self-test")
        NSApp.activate()
        if let path = value("--open") {
            store.open(URL(fileURLWithPath: path))
            if let a = value("--lightAngle").flatMap(Double.init) { store.document.lightAngle = a }
        } else { store.document = sampleDocument() }
        if let k = value("--dispersion").flatMap(Double.init) {   // every group refracts and disperses by k
            for gi in store.document.groups.indices { store.document.groups[gi].refractionOn = true; store.document.groups[gi].dispersion = k }
        }
        store.expanded = Set(store.document.groups.map(\.id))
        if arguments.contains("--gen26") { store.document.generation = 26 }
        if arguments.contains("--lend") { store.document.refractionFrom27 = true }
        if let a = value("--appearance").flatMap(Appearance.init(rawValue:)) { store.document.appearance = a }
        let zooming = arguments.contains("--zoom")   // pinch in and out instead of dragging
        // --pan: pan the zoomed canvas in a circle instead (over a picture or checkerboard backdrop a Clear or
        // Tinted icon is drawn again for every pan step: --appearance clear --backdrop file)
        let panning = arguments.contains("--pan")
        if panning { store.zoom = value("--panzoom").flatMap(Double.init) ?? 0.6 }
        if let z = value("--dragzoom").flatMap(Double.init) { store.zoom = z }   // the drag at this zoom (0.5: Icon Composer's 100 %)
        if arguments.contains("--fixedbackdrop") { CanvasNSView.fixedBackdropOverride = true }
        if let b = value("--backdrop") {
            if let kind = BackdropKind(rawValue: b == "checker" ? "checkerboard" : b) { store.backdropKind = kind }
            else { store.backdropURL = URL(fileURLWithPath: b); store.backdropKind = .picture }
        }
        var scales: [Double] = []
        if arguments.contains("--noinspector") { store.inspectorVisible = false }
        showPreviewIfRequested(store)
        if let p = value("--preview").flatMap(Double.init) { store.previewResolution = p }
        if arguments.contains("--full") { store.reduceWhileDragging = false }
        if arguments.contains("--reduce") { store.reduceWhileDragging = true }
        if let fps = value("--cap").flatMap(Double.init) { store.engine.minFrameInterval = fps > 0 ? 1 / fps : 0 }
        if arguments.contains("--nodisplay") { store.frameSink = { _ in } }   // experiment: render but never show
        store.selection = arguments.contains("--nosel") ? nil : store.document.groups.last?.layers.first.map { .layer($0.id) }
        // --refraction: drag the selected group's refraction pad instead (strength and height change every tick)
        // --refraction: change the selected group's refraction every tick (the model path). --dragpad: drag its
        // refraction pad with real mouse events instead (the inspector's path; needs the app active, so open the
        // bundle with run.sh, and the default window size: the pad is at 1254, 485 from the top left)
        // --dragcurve: the same on the Bézier pad of a custom translucency curve (its first control point, 1234, 788)
        let dragCurve = arguments.contains("--dragcurve")
        let dragPad = arguments.contains("--dragpad") || dragCurve
        let refraction = arguments.contains("--refraction") || dragPad
        var dragDown = false
        if refraction, let g = store.document.groups.last {
            store.selection = .group(g.id)
            store.editGroup(g.id) { $0.refractionOn = true; if dragCurve { $0.fade.curve = FadeCurve.Preset.easeInOut.curve } }
        }
        let exploding = arguments.contains("--exploded")   // turn the exploded view's stack instead
        // (Entered at once, before the window was up, the view never prepared its planes: no frame in 13 s.)
        if exploding { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { store.exploded = true } }
        var explodedAt = 0
        // In the exploded view frames count once it is up (its first frame, and a second more), and with --light the light
        // turns from then: turned from the start, it changed while the planes were prepared and the view never came up.
        var lightFrom: Double? = exploding ? nil : 0
        // --explodeswap <folder of icons>: another of its icons every second while the stack turns. A frame of the icon
        // before may come after the next one is open; with more layers than that frame has planes, it crashed (0.2–0.2.3).
        let swaps = value("--explodeswap").map { f in ((try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: f), includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "icon" }.sorted { $0.path < $1.path }.compactMap { try? IconFile.read($0) } } ?? []
        var swapped = 0
        // --explodechanges hide,show,dark,…: a layer hidden (the middle one), the same shown again, another appearance, the
        // setting for layers at opacity 0 (every); one every --explodechangeevery seconds (1.5), while the stack stands
        // still or, with --explodeturn, turns.
        let changes = value("--explodechanges")?.split(separator: ",").map(String.init) ?? []
        let changeEvery = value("--explodechangeevery").flatMap(Double.init) ?? 1.5
        var changedAt: [Double] = [], hiddenLayer: UUID?
        // --platformflip <seconds>: the canvas goes between the icon's square platform and watchOS, one change each time.
        let platformEvery = value("--platformflip").flatMap(Double.init), platformAtStart = store.document.platform
        var platformFlips = 0
        // --appearanceflip default,dark,…: the canvas goes round these appearances, a change every --flipevery seconds (2);
        // --appearancefade <seconds>: each fade as long as that.
        let appearances = value("--appearanceflip")?.split(separator: ",").compactMap { Appearance(rawValue: String($0)) } ?? []
        let appearanceEvery = value("--flipevery").flatMap(Double.init) ?? 2
        if let s = value("--appearancefade").flatMap(Double.init) { CanvasNSView.appearanceFade = s }
        let start = CFAbsoluteTimeGetCurrent()
        let shownAtStart = store.shownFrames
        var lastTick = start
        var lastCPU = StallWatch.threadCPU()
        let cpuAtStart = lastCPU
        var probes: [(Double, Double)] = []   // VITRO_STALLTRACE: (time, µs of a fixed computation) every tick
        var gaps: [Double] = []   // main-thread timer gaps: long ones are stalls
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { store.latencyLog = [] }   // skip warm-up
        let capsule = store.document.groups.first?.layers.first?.id ?? UUID()
        StallWatch.start()
        StallWatch.origin = start
        if StallWatch.enabled {   // every Store change re-evaluates the views that observe the whole Store: log them
            StallWatch.keep = store.objectWillChange.sink { _ in
                print(String(format: "store changed at %.2f s", CFAbsoluteTimeGetCurrent() - start))
                Thread.callStackSymbols.dropFirst(1).prefix(12).filter { $0.contains("Vitro") }.forEach { print("    " + $0) }
            }
        }
        var flipPhase = "", flipWindow = 0
        let ticker = Timer(timeInterval: 1.0 / 120, repeats: true) { timer in
            let tickNow = CFAbsoluteTimeGetCurrent()
            StallWatch.heartbeat = tickNow
            let cpuNow = StallWatch.threadCPU()
            if StallWatch.enabled, tickNow - start > 0.5 { probes.append((tickNow - start, StallWatch.probe())) }
            if tickNow - start > 0.5 {
                gaps.append((tickNow - lastTick) * 1000)
                if tickNow - lastTick > 0.033 { print(String(format: "stall %.0f ms at %.2f s, zoom %.2f, renderScale %.2f, main thread on CPU %.0f ms", (tickNow - lastTick) * 1000, tickNow - start, store.zoom ?? 0, store.renderScale, cpuNow - lastCPU)) }
            }
            lastTick = tickNow
            lastCPU = cpuNow
            let t = tickNow - start
            if exploding {
                if lightFrom == nil, store.explodedFrames > 0 { lightFrom = t + 1 }
                if let from = lightFrom, t >= from, explodedAt == 0 { explodedAt = max(store.explodedFrames, 1) }
                if !swaps.isEmpty, let from = lightFrom, t >= from + Double(swapped) {
                    var next = swaps[swapped % swaps.count]
                    next.appearance = store.document.appearance
                    next.showCurrent()
                    store.document = next
                    swapped += 1
                }
                if changedAt.count < changes.count, let from = lightFrom, t >= from + Double(changedAt.count) * changeEvery {
                    let what = changes[changedAt.count]
                    changedAt.append(tickNow)
                    if let a = Appearance(rawValue: what) { store.document.appearance = a }
                    else if what == "every" { store.explodesEveryLayer.toggle() }   // (this run's only)
                    else if what == "hide", case let slots = ExplodedRenderer.layout(of: store.document), slots.count > 1 {
                        let s = slots[(slots.count + 1) / 2]
                        hiddenLayer = s.id
                        store.selection = .layer(s.id)   // (its outline goes with it)
                        store.document.groups[s.group].layers[s.layer].visible = false
                    } else if let (g, l) = hiddenLayer.flatMap({ store.document.indices(ofLayer: $0) }) { store.document.groups[g].layers[l].visible = true }
                }
                if t > 0.9, changes.isEmpty || arguments.contains("--explodeturn") {
                    if arguments.contains("--explodezoom") {   // pinch: zoom between 1 and 2.2 instead of turning
                        // --explodezoomrange a,b: between those zooms instead, slowly (every resolution step on the way)
                        if let r = value("--explodezoomrange")?.split(separator: ",").compactMap({ Double($0) }), r.count == 2 {
                            store.explodeCamera.zoom = r[0] + (r[1] - r[0]) * (0.5 - 0.5 * cos((t - 0.9) * 0.4))
                        } else {
                            store.explodeCamera.zoom = 1.6 - 0.6 * cos((t - 0.9) * 2.5)
                        }
                    } else if !arguments.contains("--light") {   // with --light, only the light turns
                        store.explodeCamera.yaw = -28 + 30 * sin((t - 0.9) * 1.5)
                    }
                }
            } else if let every = platformEvery {
                if t >= 2 + Double(platformFlips) * every {
                    platformFlips += 1
                    store.document.platform = store.document.platform == .watch ? platformAtStart : .watch
                    print(String(format: "platform %@ at %.3f", store.document.platform.title, Date().timeIntervalSince1970)); fflush(stdout)
                }
            } else if !appearances.isEmpty {
                if t >= 2 + Double(platformFlips) * appearanceEvery {
                    platformFlips += 1
                    store.document.appearance = appearances[platformFlips % appearances.count]
                    print(String(format: "appearance %@ at %.3f", store.document.appearance.rawValue, Date().timeIntervalSince1970)); fflush(stdout)
                }
            } else if panning, arguments.contains("--panflip") {
                // --panflip: rests at A (to 5.5 s: the window comes up), then at B (to 7.5 s), then jumps between them every 50 ms: a screenshot
                // taken while it jumps matches one of the two at rest when the glass and the backdrop are the same frame.
                let a = CGPoint(x: 0, y: 140), b = CGPoint(x: -150, y: -60)
                let phase = t < 5.5 ? "hold A" : t < 7.5 ? "hold B" : "flip"
                let shown = NSApp.windows.first { $0.isVisible && $0.frame.height > 200 }?.windowNumber ?? 0
                if phase != flipPhase || flipWindow != shown {
                    flipPhase = phase; flipWindow = shown
                    print("panflip: \(phase) window \(shown)"); fflush(stdout)
                    store.showStats = false
                }
                let atA = t < 5.5 || t >= 7.5 && Int(t * 20) % 2 == 0
                if arguments.contains("--zoomflip") { store.zoom = atA ? 0.6 : 0.9 }   // --zoomflip: between two zooms instead
                else { store.panSink?(atA ? a : b) }
            } else if panning {
                // --panpause: stops for 0.6 s at 2 s and 4 s (the still frame, then a new pan starts)
                let paused = arguments.contains("--panpause") && [2.0, 4.0].contains { t >= $0 && t < $0 + 0.6 }
                if !paused { store.panSink?(CGPoint(x: 220 * sin(t * 2), y: 140 * cos(t * 2))) }
            } else if zooming {
                store.zoom = 0.3 * pow(10, (1 - cos(t * 1.6)) / 2)   // 30 % … 300 %, like a pinch
                if scales.last != store.renderScale { scales.append(store.renderScale) }
            } else if dragPad, let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.height > 200 }) {
                let (cx, cy, rx, ry): (Double, Double, Double, Double) = dragCurve ? (1234, 788, 50, 30) : (1254, 485, 60, 30)
                let p = NSPoint(x: cx + (dragDown ? rx * sin(t * 3) : 0), y: window.frame.height - cy + (dragDown ? ry * cos(t * 3) - ry : 0))
                let type: NSEvent.EventType = t > 3.9 ? .leftMouseUp : dragDown ? .leftMouseDragged : .leftMouseDown
                if t > 0.5, dragDown || t <= 3.9, let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                    if type == .leftMouseDown { print("dragpad: window key \(window.isKeyWindow), app active \(NSApp.isActive)") }
                    NSApp.postEvent(e, atStart: false)
                    dragDown = type != .leftMouseUp
                }
            } else if refraction, case .group(let id)? = store.selection {
                store.editGroup(id) { $0.refractionStrength = 0.5 + 0.4 * sin(t * 2); $0.refractionHeight = 0.5 + 0.4 * cos(t * 2) }
            } else if arguments.contains("--recolor"), let (gi, li) = store.document.indices(ofLayer: capsule) {
                // The capsule's colour instead, as a colour picker dragged: its bitmap is drawn again every frame.
                store.document.groups[gi].layers[li].fill = Fill(kind: .solid, color: RGBA(r: 0.5 + 0.5 * sin(t * 3), g: 0.6, b: 0.5 + 0.5 * cos(t * 3)))
            } else if let (gi, li) = store.document.indices(ofLayer: capsule) {
                store.document.groups[gi].layers[li].x = 960 + 500 * sin(t * 2)
            }
            if arguments.contains("--light"), let from = lightFrom, t >= from { store.document.lightAngle = 0.01 + (t - from) * 2 }
            if t > (value("--duration").flatMap(Double.init) ?? 4) {   // --duration seconds (default 4)
                timer.invalidate()
                StallWatch.origin = nil
                if StallWatch.enabled {   // main-thread CPU over the test; the probe's time per 0.25 s (median and max)
                    print(String(format: "main thread CPU: %.0f ms per second over the test", (StallWatch.threadCPU() - cpuAtStart) / t))
                    var line = "probe µs per 0.25 s (median/max):"
                    for b in stride(from: 0.5, to: t, by: 0.25) {
                        let v = probes.filter { $0.0 >= b && $0.0 < b + 0.25 }.map(\.1).sorted()
                        if !v.isEmpty { line += String(format: " %.2f:%.0f/%.0f", b, v[v.count / 2], v.last!) }
                    }
                    print(line)
                }
                let s = store.stats
                for (n, at) in changedAt.enumerated() {
                    let until = n + 1 < changedAt.count ? changedAt[n + 1] : tickNow, times = store.explodedTimes.filter { $0.moves && $0.at >= at && $0.at < until }.map(\.at)
                    let gaps = zip(times, times.dropFirst()).map { ($1 - $0) * 1000 }.sorted()
                    guard let first = times.first, let last = times.last, !gaps.isEmpty else { print("change \(changes[n]): nothing moved"); continue }
                    print(String(format: "change %@: moves after %.0f ms, for %.0f ms · %.0f fps · frame gaps p50 %.1f / p95 %.1f / max %.1f ms, over 17 ms: %d of %d", changes[n], (first - at) * 1000,
                                 (last - first) * 1000, Double(gaps.count) / (last - first), gaps[gaps.count / 2], gaps[gaps.count * 95 / 100], gaps.last!, gaps.filter { $0 > 17 }.count, gaps.count))
                }
                if exploding {
                    print("exploded frames (scale total/masks/behind/renderer/cut): " + store.explodedLog.suffix(40).joined(separator: " | "))
                    print(String(format: "exploded: %d frames in %.1f s turning (~%.0f fps) · last frame: renderer %.1f ms, all planes %.1f ms",
                                 store.explodedFrames - explodedAt, t - (lightFrom ?? 0.9), Double(store.explodedFrames - explodedAt) / (t - (lightFrom ?? 0.9)), s.renderMs, s.renderMs + s.finalizeMs))
                }
                print(String(format: "selftest: %.0f×%.0f · finalize %.1f ms + render %.1f ms · ~%.0f fps · %d frames shown in 4 s",
                             s.pixelSize.width, s.pixelSize.height, s.finalizeMs, s.renderMs, s.fps, store.shownFrames - shownAtStart))
                func pct(_ a: [Double], _ p: Double) -> Double { let s = a.sorted(); return s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * p))] }
                let log = store.latencyLog ?? []
                if panning { print("pan frame times (ms): " + log.map { String(format: "%.0f", $0.render) }.joined(separator: " ")) }
                print(String(format: "frames %d · wait p50 %.1f / p95 %.1f · render p50 %.1f / p95 %.1f · deliver p50 %.1f / p95 %.1f · total p50 %.1f / p95 %.1f ms",
                             log.count, pct(log.map(\.wait), 0.5), pct(log.map(\.wait), 0.95), pct(log.map(\.render), 0.5), pct(log.map(\.render), 0.95),
                             pct(log.map(\.deliver), 0.5), pct(log.map(\.deliver), 0.95), pct(log.map(\.total), 0.5), pct(log.map(\.total), 0.95)))
                print(String(format: "main-thread timer gaps (target 8.3 ms): p50 %.1f · p95 %.1f · max %.1f · >33 ms: %d",
                             pct(gaps, 0.5), pct(gaps, 0.95), gaps.max() ?? 0, gaps.filter { $0 > 33 }.count))
                if zooming { print("render scales while zooming: \(scales)") }
                if let im = store.lastFrameImage {
                    print("frame image: \(im.width)×\(im.height) · \(im.bitsPerComponent) bpc / \(im.bitsPerPixel) bpp · alpha \(im.alphaInfo.rawValue) · bitmapInfo 0x\(String(im.bitmapInfo.rawValue, radix: 16)) · \(im.colorSpace?.name as String? ?? "no space") · provider \(im.dataProvider.map { String(describing: type(of: $0)) } ?? "none")")
                }
                print("state: renderScale \(store.renderScale) · preview \(store.previewResolution) · reduce \(store.reduceWhileDragging) · args \(arguments.dropFirst().joined(separator: " "))")
                if let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.height > 200 }) { print("window \(window.windowNumber)") }
                fflush(stdout)
                if !arguments.contains("--stay") {   // --stay keeps the window open (for driving it with events)
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { NSApp.terminate(nil) }
            }
            }
        }
        RunLoop.main.add(ticker, forMode: .common)   // keeps ticking while a control tracks the mouse
    }
}

/// The buttons in a view and its subviews (--browsercyclewarn clicks the reminder's Continue).
@MainActor private func cycleButtons(in view: NSView?) -> [NSButton] {
    guard let view else { return [] }
    var found: [NSButton] = []
    if let b = view as? NSButton { found.append(b) }
    for v in view.subviews { found += cycleButtons(in: v) }
    return found
}

extension SelfTest {
    /// --changetest file.icon: the question about unsaved changes, answered each way. Opens the icon (a copy: it is
    /// saved over), edits it, imports an app's icon (Cancel: the edit stays; Don't Save: replaced), opens it again, edits,
    /// imports (Save: written, then replaced), then quits (Cancel: still running; Don't Save: quits).
    static func runChangeTest(_ store: Store, path: String) {
        let url = URL(fileURLWithPath: path)
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { print(ok ? "PASS" : "FAIL", name, detail); fflush(stdout) }
        func edit() { store.document.groups[0].opacity = store.document.groups[0].opacity == 0.5 ? 0.6 : 0.5 }
        let app = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            store.asksAboutChanges = true
            store.open(url)
            check("opened, nothing to ask", !store.isEdited && store.title == url.deletingPathExtension().lastPathComponent)
            Store.answerChanges = "cancel"
            store.importIcon(from: app)   // not edited: no question
            check("an unedited icon is replaced without asking", store.title == "Calculator")
            store.open(url)
            edit()
            let edited = store.document
            var n = store.replacements
            store.importIcon(from: app)
            check("Cancel keeps the edited icon", store.document == edited && store.isEdited && store.replacements == n && store.title != "Calculator")
            Store.answerChanges = "discard"
            store.importIcon(from: app)
            check("Don’t Save replaces it", store.title == "Calculator" && !store.isEdited && store.replacements == n + 1)
            let unchanged = try? IconFile.read(url)
            check("the file was not written", unchanged?.groups[0].opacity != edited.groups[0].opacity)
            store.open(url)
            edit()
            let saved = store.document.groups[0].opacity
            Store.answerChanges = "save"
            n = store.replacements
            store.newIcon()
            let written = try? IconFile.read(url)
            check("Save writes the icon, then replaces it", written?.groups[0].opacity == saved && store.title == "Untitled" && store.replacements == n + 1,
                  "\(written?.groups[0].opacity ?? -1) vs \(saved)")
            store.document.lightAngle += 1   // (a new icon has no groups to edit)
            Store.answerChanges = "cancel"
            NSApp.terminate(nil)
            check("Cancel keeps Vitro running", true)
            Store.answerChanges = "discard"
            print("quitting (Don’t Save)"); fflush(stdout)
            NSApp.terminate(nil)
            check("Don’t Save quits", false, "still running")
        }
    }
}

extension SelfTest {
    /// --piececheck dir x.icon: crossings inside one SVG layer (CrossingPieces): each group with an SVG layer of several
    /// elements set to Edge; prints the pieces and crossings found, renders Off, Edge and Edge with the first crossing
    /// flipped, saves the flipped icon, reads it back and checks the flip is still there.
    static func runPieceCheck() {
        setvbuf(stdout, nil, _IOLBF, 0)
        if let problem = GRRenderer.loadProblem() { print(problem); exit(3) }
        guard let i = arguments.firstIndex(of: "--piececheck"), i + 2 < arguments.count else { print("usage: --piececheck dir x.icon"); exit(2) }
        let dir = URL(fileURLWithPath: arguments[i + 1])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard var doc = try? IconFile.read(URL(fileURLWithPath: arguments[i + 2])) else { print("cannot read"); exit(1) }
        guard let gi = doc.groups.firstIndex(where: { g in g.layers.contains { $0.kind == .image && Rasterizer.isSVG($0.path) && CrossingPieces.pieces(of: $0.path) != nil } }) else {
            print("no SVG layer of several elements"); exit(1)
        }
        let finder = CrossingFinder()
        func report(_ d: SceneDocument, _ label: String) -> CrossingFinder.Result {
            let g = CrossingPieces.expanded(d.groups[gi])
            let found = finder.find(g, document: d)
            print("\(label): \(g.layers.count) layers as pieces, \(found.crossings.count) crossings, \(found.joins.count) joins;",
                  found.crossings.map { "(\(Int($0.center.x)), \(Int($0.center.y))) \($0.state.rawValue)" }.joined(separator: ", "))
            return found
        }
        let engine = RenderEngine()
        func shot(_ d: SceneDocument, _ name: String) {
            let f = engine.render(d, scale: 1, cached: false)
            if let image = f.image { _ = Rasterizer.writePNG(image, to: dir.appendingPathComponent(name + ".png")) }
            print("\(name): \(f.crossings.count) markers")
        }
        if arguments.contains("--variants") {   // crossings close up and Specular placements, compared
            func img(_ d: SceneDocument) -> CGImage? { engine.render(d, scale: 2, cached: false).image }
            var d = doc
            for (name, style, gap) in [("v-off", CrossingStyle.off, 2.0), ("v-edge", .edge, 2), ("v-edge-gap0", .edge, 0), ("v-overlap", .overlap, 2)] {
                d.groups[gi].crossings = style; d.groups[gi].gap = gap
                if let i = img(d) { _ = Rasterizer.writePNG(i, to: dir.appendingPathComponent(name + ".png")) }
            }
            for style in [CrossingStyle.off, .edge] {
                d.groups[gi].crossings = style; d.groups[gi].gap = 2
                var shots: [SpecularKind: CGImage] = [:]
                for k in SpecularKind.allCases { d.groups[gi].specular = k; shots[k] = img(d) }
                func m(_ a: SpecularKind, _ b: SpecularKind) -> String {
                    guard let x = shots[a], let y = shots[b] else { return "?" }
                    let r = RenderEngine.meanDiff(x, y); return String(format: "%.3f (max %d)", r.mean, r.max)
                }
                print("specular, crossings \(style.rawValue): inside–outside \(m(.inside, .outside)), automatic–outside \(m(.automatic, .outside)), automatic–inside \(m(.automatic, .inside)), off–outside \(m(.off, .outside))")
                if let i = shots[.inside] { _ = Rasterizer.writePNG(i, to: dir.appendingPathComponent("spec-\(style.rawValue)-inside.png")) }
                if let o = shots[.outside] { _ = Rasterizer.writePNG(o, to: dir.appendingPathComponent("spec-\(style.rawValue)-outside.png")) }
            }
            exit(0)
        }
        doc.groups[gi].crossings = .off
        _ = report(doc, "off")
        shot(doc, "off")
        doc.groups[gi].crossings = .edge
        let found = report(doc, "edge")
        shot(doc, "edge")
        guard let first = engine.render(doc, scale: 1, cached: false).crossings.first else { print("FAIL no markers"); exit(1) }
        doc.cycleCrossing(first)
        print("flipped:", doc.groups[gi].overrides.map(\.state.rawValue))
        shot(doc, "edge-flipped")
        let out = dir.appendingPathComponent("flipped.icon")
        try? FileManager.default.removeItem(at: out)
        do { try IconFile.write(doc, to: out) } catch { print("FAIL save: \(error)"); exit(1) }
        guard let back = try? IconFile.read(out) else { print("FAIL reopen"); exit(1) }
        let again = report(back, "reopened")
        let ok = again.crossings.count == found.crossings.count && again.crossings.contains { $0.state == .flipped }
        print(ok ? "PASS flip kept after saving and reopening" : "FAIL flip lost")
        exit(ok ? 0 : 1)
    }

    /// `--diffusionprobe`: every SwiftUI glass read at nine points of the Liquid Glass slider (in a window off screen,
    /// not key: some values differ from a key window's, the slider's effect does not), against what
    /// `SystemGlassPreset.values(dark:diffusion:)` makes of the middle and the ends. Prints each value that is off.
    @MainActor static func runDiffusionProbe() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        guard GlassDiffusion.isAvailable else { print("diffusion: not on this system"); return }
        let w = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 200, height: 120), styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
        host.wantsLayer = true
        w.contentView = host
        w.orderFrontRegardless()
        let presets = SystemGlassReader.read(in: host).filter { $0.ends != nil }
        let amounts = [0.125, 0.25, 0.375, 0.625, 0.75, 0.875]
        var worst = 0.0, off = 0
        for x in amounts {
            let actual = SystemGlassReader.readValues(in: host, diffusion: x, appKit: false)
            for p in presets {
                guard let r = actual.first(where: { $0.id == p.id }) else { continue }
                for (dark, real) in [(false, r.light.values), (true, r.dark.values)] {
                    let made = p.values(dark: dark, diffusion: x)
                    for k in Set(made.keys).union(real.keys) {
                        let a = made[k]?.v ?? [], b = real[k]?.v ?? []
                        let d = a.count == b.count ? zip(a, b).map { abs($0 - $1) }.max() ?? 0 : .infinity
                        if d > 1e-4 {
                            off += 1
                            worst = max(worst, d.isFinite ? d : 0)
                            print(String(format: "%@ %@ at %.3f: %@ made %@ real %@", p.id, dark ? "dark" : "light", x, k,
                                         a.map { String(format: "%.4g", $0) }.joined(separator: ","), b.map { String(format: "%.4g", $0) }.joined(separator: ",")))
                        }
                    }
                }
            }
        }
        print("diffusion: \(presets.count) presets, \(amounts.count) amounts, \(off) values off, worst \(worst)")
    }
}

