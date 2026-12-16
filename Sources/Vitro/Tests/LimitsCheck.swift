import AppKit

/// Numbers past what Vitro takes, from a file, an option or an SVG, and SVGs CoreSVG can't finish reading: none may
/// crash Vitro, hang it or have it take gigabytes.
extension SelfTest {
    /// `--limitscheck folder`. Headless. Whatever would hang (CoreSVG on a `<use>` loop) runs in a `vitro` process that is
    /// stopped after a minute.
    @MainActor static func runLimitsCheck(folder: String) {
        let b = Bench(folder, "limits"), fm = FileManager.default
        func write(_ name: String, _ text: String) { try? text.write(to: b.file(name), atomically: true, encoding: .utf8) }
        /// A `vitro` run that gives up after `seconds`: its status, or nil when it had to be stopped.
        func vitro(_ arguments: [String], seconds: Double = 60) -> Int32? {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: Bundle.main.executablePath!)
            p.arguments = ["cli"] + arguments
            p.currentDirectoryURL = b.work
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return -1 }
            let end = Date().addingTimeInterval(seconds)
            while p.isRunning, Date() < end { usleep(20_000) }
            guard !p.isRunning else { p.terminate(); p.waitUntilExit(); return nil }
            return p.terminationReason == .uncaughtSignal ? -p.terminationStatus : p.terminationStatus
        }

        // Bitmaps: none of a size that is not a number, none past 16384 pixels a side.
        b.check(Rasterizer.context(.nan, 10) == nil && Rasterizer.context(10, .infinity) == nil && Rasterizer.context(1e10, 1e10) == nil
                && Rasterizer.extendedContext(.nan, .nan) == nil && Rasterizer.context(1e19, 1) == nil, "no bitmap of a size that is not a number, or too large")
        b.check(Rasterizer.context(0, -5).map { $0.width == 1 && $0.height == 1 } == true, "an empty size is still one pixel")
        let disc = LayerModel(name: "Disc", kind: .shape, x: 960, y: 540, width: 400, height: 400, radius: 200)
        func side(_ l: LayerModel, _ pixelScale: Double) -> Int? { Rasterizer.image(for: l, pixelScale: pixelScale).map { max($0.width, $0.height) } }
        for s in [Double.nan, .infinity, 1e308] {
            var l = disc
            l.scale = s
            b.check(side(l, 1) == nil, "a layer at scale \(s) draws nothing (it crashed)")
        }
        var huge = disc
        huge.scale = 100_000
        b.check(side(huge, 1) == 8192, "a layer at 10,000,000% is 8192 pixels a side (\(side(huge, 1) ?? 0))")
        b.check(side(huge, 1.0 / 16) == 1024, "… and 1024 in a render of 1/16 (\(side(huge, 1.0 / 16) ?? 0))")
        var twenty = disc
        twenty.scale = 20
        b.check(side(twenty, 1) == 8000, "a layer at 2000% keeps its 8000 pixels (\(side(twenty, 1) ?? 0))")
        b.check(side(twenty, 2) == 8192, "… and gets 8192 at twice the size (\(side(twenty, 2) ?? 0))")
        if let ctx = Rasterizer.context(9000, 40) {
            ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.9, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 9000, height: 40))
            _ = ctx.makeImage().map { Rasterizer.writePNG($0, to: b.file("wide.png")) }
        }
        var wide = LayerModel(name: "Wide", kind: .image, x: 960, y: 540, width: 9000, height: 40)
        wide.path = b.file("wide.png").path
        b.check(side(wide, 1) == 8192 && side(wide, 0.5) == 4500, "a 9000-pixel picture: 8192 pixels, 4500 in a render of half (\(side(wide, 1) ?? 0), \(side(wide, 0.5) ?? 0))")
        // The whole render, reusing bitmaps as the canvas does.
        var g = GroupModel(name: "G", layers: [huge, disc])
        var nan = disc
        nan.scale = .nan
        g.layers.append(nan)
        var doc = SceneDocument()
        doc.groups = [g]
        let engine = RenderEngine()
        b.check(engine.render(doc, scale: 0.25, cached: true).image != nil && engine.render(doc, scale: 0.25, cached: true).image != nil,
                "a scene with layers at 10,000,000% and NaN renders, twice")

        // The layer bitmaps an engine keeps for the next frame (RenderEngine.reuse): a buffer for each size and pixel
        // scale, kept for good, took 5 MB a scale typed and 1.2 GB over six zooms in and out. The same edits again now
        // take no more, and a frame drawn into kept buffers is the one drawn from new bitmaps.
        write("spot.svg", "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"400\" height=\"400\"><circle cx=\"150\" cy=\"170\" r=\"90\"/></svg>")
        var spot = LayerModel(name: "Spot", kind: .image, x: 700, y: 540, width: 400, height: 400)
        spot.path = b.file("spot.svg").path
        var stops = Fill(kind: .gradient)   // drawn from Vitro's bitmap, not the renderer's vector
        stops.setStops([GradientStop(color: RGBA(r: 0.9, g: 0.2, b: 0.1), location: 0.2), GradientStop(color: RGBA(r: 0.1, g: 0.3, b: 0.9), location: 0.8)])
        spot.fill = stops
        var twin = spot   // the same artwork: one bitmap for both, the first one's, cut to what it draws
        twin.id = UUID()
        twin.x = 1220
        var pair = SceneDocument()
        pair.groups = [GroupModel(name: "Pair", layers: [spot, twin, disc])]
        /// The largest difference between `d` drawn by `engine` and by a new engine without kept bitmaps (nil: no render).
        func drift(_ engine: RenderEngine, _ d: SceneDocument, _ scale: Double) -> Int? {
            guard let a = engine.render(d, scale: scale, cached: true).image, let c = RenderEngine().render(d, scale: scale, cached: false).image else { return nil }
            return levels(a, c, size: a.width).max
        }
        for (what, change) in [("recoloured", { (l: inout LayerModel) in
                                   l.fill.setStops([GradientStop(color: RGBA(r: 0.1, g: 0.8, b: 0.2), location: 0.2), GradientStop(color: RGBA(r: 1, g: 0.9, b: 0), location: 0.8)]) }),
                               ("made smaller", { (l: inout LayerModel) in l.scale = 0.9 })] as [(String, (inout LayerModel) -> Void)] {
            let engine = RenderEngine()
            _ = engine.render(pair, scale: 0.5, cached: true)
            var d = pair
            change(&d.groups[0].layers[0])
            let off = drift(engine, d, 0.5)
            b.check(off == 0, "one of two layers with the same artwork \(what): the other keeps its own pixels (\(off.map { "\($0) levels" } ?? "no render"))")
        }
        let typed = RenderEngine()
        var edited = pair, first = 0
        for round in 0..<6 {
            for s in stride(from: 0.5, through: 1.5, by: 0.1) {
                edited.groups[0].layers[0].scale = s
                _ = typed.render(edited, scale: 0.5, cached: true)
            }
            if round == 0 { first = typed.bufferBytes }
        }
        func mb(_ n: Int) -> String { String(format: "%.1f MB", Double(n) / 1_048_576) }
        b.check(first > 0 && typed.bufferBytes - first <= first / 4,
                "a layer's scale typed over and over: little more memory after the first time (\(mb(first)), then \(mb(typed.bufferBytes)))")
        /// Zoomed in and out once, each frame at a pixel scale of its own, as the canvas zooms (`round` bends the steps: each
        /// round's scales are new). Each frame in an autorelease pool of its own, as the app's (`RenderEngine.drain`).
        func zoomRound(_ engine: RenderEngine, _ d: SceneDocument, _ round: Int) {
            let steps = 12
            for i in 0...(2 * steps) {
                let t = Double(min(i, 2 * steps - i)) / Double(steps)
                autoreleasepool { _ = engine.render(d, scale: 0.1 + 0.4 * pow(t, 1 + Double(round) * 0.07), cached: true) }
            }
        }
        // Zooming takes a few more buffers the second time in and out and none after that (measured over 40 rounds, with
        // the same pixel scales each round or not).
        let zoomed = RenderEngine()
        var second = 0
        first = 0
        for round in 0..<6 {
            zoomRound(zoomed, pair, round)
            if round == 0 { first = zoomed.bufferBytes }
            if round == 1 { second = zoomed.bufferBytes }
        }
        b.check(first > 0 && second - first <= first / 2 && zoomed.bufferBytes - second <= first / 4,
                "zoomed in and out six times: little more memory after the second time (\(mb(first)), \(mb(second)), then \(mb(zoomed.bufferBytes)))")
        let after = drift(zoomed, pair, 0.3)
        b.check(after == 0, "… and the next frame is the one drawn from new bitmaps (\(after.map { "\($0) levels" } ?? "no render"))")
        // Engines let go of give their buffers back once nothing holds the images over them: they kept them for good, 116 MB
        // after B1 was drawn at three scales six times by new engines (an icon set's export makes one per size).
        let mappedBefore = RenderEngine.mappedBufferBytes
        var mappedDrawn = 0
        for _ in 0..<6 {
            autoreleasepool {
                let e = RenderEngine()
                for s in [0.25, 0.5, 1.0] { autoreleasepool { _ = e.render(pair, scale: s, cached: true) } }
                mappedDrawn = max(mappedDrawn, RenderEngine.mappedBufferBytes - mappedBefore)
            }
        }
        let letGo = Date()
        while RenderEngine.mappedBufferBytes > mappedBefore, Date().timeIntervalSince(letGo) < 20 { usleep(50_000) }
        let mappedLeft = RenderEngine.mappedBufferBytes - mappedBefore
        b.check(mappedDrawn > 0 && mappedLeft <= 0,
                "six engines let go of give their buffers back (\(mb(mappedDrawn)) while drawing, \(mb(mappedLeft)) left after \(String(format: "%.1f", Date().timeIntervalSince(letGo))) s)")

        // vitro check renders an icon twice over to measure Vitro's own effects; an icon without a "vitro" key has none.
        // 61 layers of a 30,000-element SVG took it 144 s and 9 GB (a render of that icon takes ictool 32 s and 5 GB),
        // then 5 s to read the SVG's size for each layer.
        let pixels = (0..<30_000).map { i in "<rect x=\"\(i % 200)\" y=\"\(i / 200)\" width=\"1\" height=\"1\" fill=\"#\(String(format: "%02x", i % 256))4080\"/>" }
        let heavy = b.file("Heavy.icon")
        try? fm.removeItem(at: heavy)
        try? fm.createDirectory(at: heavy.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        try? ("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"200\" height=\"150\">" + pixels.joined() + "</svg>")
            .write(to: heavy.appendingPathComponent("Assets/pixels.svg"), atomically: true, encoding: .utf8)
        let layers = (0..<20).map { i in "{\"name\": \"P\(i)\", \"image-name\": \"pixels.svg\", \"position\": {\"scale\": 1, \"translation-in-points\": [\(i * 10 - 100), \(i * 10 - 100)]}}" }
        try? ("{\"groups\": [{\"layers\": [" + layers.joined(separator: ", ") + "]}], \"supported-platforms\": {\"circles\": [\"watchOS\"], \"squares\": \"shared\"}}")
            .write(to: heavy.appendingPathComponent("icon.json"), atomically: true, encoding: .utf8)
        let started = Date()
        let checked = vitro(["check", "Heavy.icon"], seconds: 120)
        let took = Date().timeIntervalSince(started)
        b.check(checked == 0 && took < 10, String(format: "vitro check on 20 layers of a 30,000-element SVG, no Vitro keys: %@ in %.1f s",
                                                   checked.map { "exit \($0)" } ?? "stopped", took))
        b.check(!CLI.hasVitroKeys(heavy), "… which it reads as having no \u{201C}vitro\u{201D} key")
        try? #"{"groups": [{"layers": [{"name": "A", "vitro": {"crossings": "lens"}}]}]}"#.write(to: heavy.appendingPathComponent("icon.json"), atomically: true, encoding: .utf8)
        b.check(CLI.hasVitroKeys(heavy), "… and one deep in a layer as one")

        // Options: a number that is not one, or past Int, is a usage error (exit 2); they crashed.
        b.vitro("new", "-o", "Base.icon", "--group", "G=disc.svg")
        for v in ["nan", "inf", "-inf", "1e400", "1e308", "9223372036854775808"] {
            let lines = [["render", "Base.icon", "--size", v, "-o", "r.png"], ["passes", "Base.icon", "--size", v, "-o", "p"],
                         ["maps", "Base.icon", "--size", v, "-o", "m"], ["refraction", "Base.icon", "--size", v, "-o", "f"],
                         ["fit-groups", "Base.icon", "--max", v, "--dry-run"], ["verify", "Base.icon", "--size", v],
                         ["patch", "Base.icon", "--spot", "500,500", "--group", v]]
            let codes = lines.map { vitro($0) }
            b.check(codes.allSatisfy { $0 == 2 }, "--size, --max and --group \(v): usage errors (\(codes.map { $0.map(String.init) ?? "hung" }.joined(separator: " ")))")
        }

        let points = [["patch", "Base.icon", "--spot", "nan,500"], ["patch", "Base.icon", "--spot", "500,500", "--exclude", "500,500,inf"],
                      ["patch", "Base.icon", "--spot", "500,500", "--lift", "inf,0"]].map { vitro($0) }
        b.check(points.allSatisfy { $0 == 2 }, "--spot, --exclude and --lift with nan or inf: usage errors (\(points.map { $0.map(String.init) ?? "hung" }.joined(separator: " ")))")

        // A file's scale past Vitro's 2000%: an SVG layer at 20000% (the renderer drew the SVG 42000 pixels a side), a picture at 20000%.
        for (name, art) in [("Scaled", "disc.svg"), ("ScaledPhoto", "photo.png")] {
            b.vitro("new", "-o", name + ".icon", "--group", "G=" + art)
            let json = b.file(name + ".icon").appendingPathComponent("icon.json")
            if var root = (try? Data(contentsOf: json)).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
               var groups = root["groups"] as? [[String: Any]], var layers = groups.first?["layers"] as? [[String: Any]], !layers.isEmpty {
                layers[0]["position"] = ["scale": 200, "translation-in-points": [0, 0]]
                groups[0]["layers"] = layers
                root["groups"] = groups
                try? JSONSerialization.data(withJSONObject: root).write(to: json)
            }
            let drawn = [vitro(["render", name + ".icon", "-o", name + ".png", "--size", "512"]), vitro(["check", name + ".icon"])]
            b.check(drawn[0] == 0 && drawn[1].map { $0 <= 1 } == true, "\(art) at 20000% from a file: rendered and checked in a minute (\(drawn.map { $0.map(String.init) ?? "hung" }.joined(separator: " ")))")
        }

        // SVG sizes that are not numbers: the default box, as with none (vitro check crashed on them).
        let sizes = ["width=\"nan\" height=\"nan\"", "viewBox=\"0 0 nan nan\"", "viewBox=\"0 0 1e400 1e400\"", "width=\"inf\" height=\"10\"",
                     "width=\"1e400px\" height=\"1e400px\""]
        for (i, attributes) in sizes.enumerated() {
            let text = "<svg xmlns=\"http://www.w3.org/2000/svg\" \(attributes)><path d=\"M0 0 L1e400 0 L10 10 Z\" fill=\"none\" stroke=\"#000\"/>"
                + "<circle cx=\"50\" cy=\"50\" r=\"40\" fill=\"#F80\"/></svg>"
            write("n\(i).svg", text)
            let box = (try? SVGDocument.load(data: Data(text.utf8)))?.viewBox
            b.check(box.map { [$0.minX, $0.minY, $0.width, $0.height].allSatisfy(\.isFinite) } == true, "\(attributes): a box of numbers (\(box.map { "\($0)" } ?? "none"))")
            _ = SVGStrokes.report(path: b.file("n\(i).svg").path)   // crashed
            let made = vitro(["new", "-o", "N\(i).icon", "--group", "G=n\(i).svg"])
            let checked = vitro(["check", "N\(i).icon"])
            b.check(made == 0 && (checked == 0 || checked == 1), "\(attributes): vitro new and check finish (\(made.map(String.init) ?? "hung"), \(checked.map(String.init) ?? "hung"))")
        }

        // <use> loops: CoreSVG follows them for ever, so Vitro hands it a copy without them.
        let svg = { (body: String) in "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"400\" height=\"400\" viewBox=\"0 0 400 400\">\(body)</svg>" }
        let rect = "<rect x=\"20\" y=\"20\" width=\"120\" height=\"120\" fill=\"#2266FF\"/>"
        let cases: [(name: String, body: String, loops: Bool, uses: Int)] = [
            ("in-itself", "<g id=\"a\">\(rect)<use href=\"#a\"/></g><use href=\"#a\" x=\"200\" y=\"200\"/>", true, 1),
            ("two", "<defs><g id=\"a\">\(rect)<use xlink:href=\"#b\"/></g><g id=\"b\"><use xlink:href=\"#a\"/></g></defs><use xlink:href=\"#a\" x=\"200\"/>", true, 2),
            ("symbol", "<symbol id=\"s\">\(rect)<use href=\"#s\"/></symbol><use href=\"#s\" y=\"200\"/>", true, 1),
            ("each-other", "<g id=\"a\">\(rect)<use href=\"#b\"/></g><g id=\"b\"><use href=\"#a\"/></g>", true, 2),
            ("own-group", "<g id=\"a\">\(rect)<use href=\"#a\"/></g>", false, 0),   // CoreSVG leaves the use out
            ("itself", "\(rect)<use id=\"u\" href=\"#u\"/>", false, 0),
            ("plain", "<defs><circle id=\"c\" cx=\"60\" cy=\"60\" r=\"50\" fill=\"#F80\"/></defs><use href=\"#c\"/><use href=\"#c\" x=\"200\"/>", false, 0),
            ("chain", "<g id=\"a\"><use href=\"#b\"/></g><g id=\"b\">\(rect)</g><use href=\"#a\" x=\"200\"/>", false, 0),
        ]
        for c in cases {
            let text = svg(c.body)
            write(c.name + ".svg", text)
            let r = SVGLoops.report(text)
            b.check(r.loops == c.loops && r.uses == c.uses, "\(c.name): \(c.loops ? "loops, \(c.uses) uses" : "no loop") (\(r.loops), \(r.uses))")
            if c.loops { b.check(SVGLoops.broken(text).map { !SVGLoops.report($0).loops } == true, "\(c.name): the copy has no loop") }
            let path = b.file(c.name + ".svg").path
            b.check((Rasterizer.drawableSVG(path) == path) != c.loops, "\(c.name): \(c.loops ? "drawn from a copy" : "drawn from the file itself")")
        }
        // The app opened such an icon for ever; Vitro now draws it as the copy, and says so.
        write("cut.svg", svg("<g id=\"a\">\(rect)</g><use href=\"#a\" x=\"200\" y=\"200\"/>"))
        let made = [vitro(["new", "-o", "Loop.icon", "--group", "G=in-itself.svg"]), vitro(["new", "-o", "Cut.icon", "--group", "G=cut.svg"]),
                    vitro(["new", "-o", "Own.icon", "--group", "G=own-group.svg"])]
        let renders = [vitro(["render", "Loop.icon", "-o", "loop.png", "--size", "256"]), vitro(["render", "Cut.icon", "-o", "cut.png", "--size", "256"])]
        b.check(made.allSatisfy { $0 == 0 } && renders.allSatisfy { $0 == 0 }, "an icon with the loop is made and rendered (\((made + renders).map { $0.map(String.init) ?? "hung" }.joined(separator: " ")))")
        if let a = Rasterizer.load(path: b.file("loop.png").path), let c = Rasterizer.load(path: b.file("cut.png").path) {
            let l = levels(a, c, size: 256, inset: 0)
            b.check(l.max == 0, "… and looks as the SVG without the looping use does (\(l.max) levels at most)")
        } else { b.check(false, "… and looks as the SVG without the looping use does (no render)") }
        let warned = b.vitro("check", "Loop.icon"), own = b.vitro("check", "Own.icon")
        func codes(_ json: [String: Any]) -> [String] { (json["problems"] as? [[String: Any]] ?? []).compactMap { $0["code"] as? String } }
        b.check(codes(warned.json).contains("svg-loops") && warned.code == 1, "vitro check: the loop is an error (\(codes(warned.json)))")
        b.check(!codes(own.json).contains("svg-loops"), "vitro check: a use inside its own group is not (\(codes(own.json)))")
        // (verify, fit-groups and patch don't hand such an icon to ictool, which hangs or crashes on it.)
        let unreadable = (try? IconFile.read(b.file("Loop.icon"))).map(SVGLoops.looping) ?? []
        let readable = (try? IconFile.read(b.file("Own.icon"))).map(SVGLoops.looping)
        b.check(unreadable.count == 1 && readable == [], "ictool is not given the icon with the loop (\(unreadable)), but is the other")
        try? fm.removeItem(at: b.file("p"))
        b.finish()
    }
}
