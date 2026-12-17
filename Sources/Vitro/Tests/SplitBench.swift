import AppKit
import Darwin

/// `--splitbench [--scale s] [--times n]`: what the canvas's stack costs. A scene of six Icon Glass groups with one
/// System Glass group in the middle; render times (median of n) and the process's memory for: one render of every Icon
/// Glass group (the System Glass left out); the stack, every part drawn; and edits, the parts below the edit kept.
extension SelfTest {
    /// Six Icon Glass groups with one System Glass group (a capsule) in the middle: three shapes below, text and
    /// shapes above.
    static func splitScene() -> SceneDocument {
        var doc = SceneDocument.starter()
        doc.groups = []
        func group(_ name: String, _ layers: [LayerModel]) -> GroupModel {
            var g = GroupModel(name: name, layers: layers); g.translucency = 0.6; g.refractionOn = true; return g
        }
        for i in 0..<3 {   // below: three shapes
            doc.groups.append(group("Below \(i)", [LayerModel(name: "S", kind: .shape, x: 400 + Double(i) * 500, y: 380, width: 420, height: 300, radius: 80)]))
        }
        doc.groups.append(group("System", [LayerModel(name: "Capsule", kind: .shape, x: 960, y: 540, width: 900, height: 360, radius: 180)]))
        doc.groups[3].renderer = .system
        for i in 0..<3 {   // above: text and shapes
            doc.groups.append(group("Above \(i)", [LayerModel(name: "T", kind: .text, x: 400 + Double(i) * 560, y: 760, text: "Glass", fontSize: 200, fontWeight: 7),
                                                   LayerModel(name: "S", kind: .shape, x: 400 + Double(i) * 560, y: 920, width: 360, height: 120, radius: 60)]))
        }
        return doc
    }

    /// `--glassexport out.png [--glasspreset id] [--glassadjust name=v,…] [--glassoverride key=v,…] [--scale s] [--lightAngle radians] [--dark] [--glassappearance light|dark]`:
    /// `splitScene` exported
    /// as File ▸ Export draws it (SystemGlassExport), without a window: the render, its split, the glass off screen.
    @MainActor static func runGlassExport(_ out: String) {
        let scale = value("--scale").flatMap(Double.init) ?? 1
        var doc = splitScene()
        if let p = value("--glasspreset") { doc.groups[3].systemGlass = SystemGlassSettings(preset: p) }
        if arguments.contains("--glasstextabove") {   // the first text above as System Glass too, with the same preset
            doc.groups[4].layers.removeLast()
            doc.groups[4].renderer = .system
            doc.groups[4].systemGlass = doc.groups[3].systemGlass
        }
        for pair in (value("--glassadjust") ?? "").split(separator: ",") {   // the basic panel's controls (GlassAdjust)
            let kv = pair.split(separator: "=")
            if kv.count == 2, let x = Double(kv[1]) { doc.groups[3].systemGlass = { var s = $0 ?? SystemGlassSettings(); s.adjust[String(kv[0])] = x; return s }(doc.groups[3].systemGlass) }
        }
        for pair in (value("--glassoverride") ?? "").split(separator: ",") {   // Advanced's values: key=number
            let kv = pair.split(separator: "=")
            if kv.count == 2, let x = Double(kv[1]) { doc.groups[3].systemGlass = { var s = $0 ?? SystemGlassSettings(); s.overrides[String(kv[0])] = .number(x); return s }(doc.groups[3].systemGlass) }
        }
        if let a = value("--lightAngle").flatMap(Double.init) { doc.lightAngle = a }
        if arguments.contains("--dark") { doc.appearance = .dark }   // the document's (Auto glass follows it)
        if let a = value("--glassappearance") { doc.groups[3].systemGlass = { var s = $0 ?? SystemGlassSettings(); s.appearance = GlassAppearance(rawValue: a); return s }(doc.groups[3].systemGlass) }   // the group's own
        let engine = RenderEngine()
        SystemGlassPresets.shared.load()
        waitForSimulators(doc)
        let t = CFAbsoluteTimeGetCurrent()
        guard let full = engine.render(doc.withoutSystemGlass, scale: scale, cached: false).image else { print("glassexport: no render"); return }
        let t1 = CFAbsoluteTimeGetCurrent()
        let image = engine.renderStack(doc.stackParts(all: true), scale: scale, cached: false).image
        let t2 = CFAbsoluteTimeGetCurrent()
        if SimGlassID.isIOS(doc.groups[3].glassSettings.preset) {   // an iOS preset: drawn by its simulator, or why not
            print("glassexport: iOS runtimes \(SimGlassRuntime.installed.map(\.version)), helper \(SimGlassClient.helpersDirectory?.path ?? "missing"); "
                  + (SimGlass.status(doc.groups[3].glassSettings) ?? "drawn by the simulator"))
        }
        print(String(format: "glassexport: %@; one render without System Glass %.0f ms, the stack %.0f ms", image.map { "\($0.width) × \($0.height)" } ?? "nothing", (t1 - t) * 1000, (t2 - t1) * 1000))
        if let image { _ = Rasterizer.writePNG(image, to: URL(fileURLWithPath: out)) }
        // The same scene without its System Glass, for comparison: what an export was before.
        _ = Rasterizer.writePNG(full, to: URL(fileURLWithPath: (out as NSString).deletingPathExtension + "-without.png"))
    }

    /// The iOS simulators `doc`'s System Glass groups need, started and waited for (at most 60 s), the run loop turning
    /// meanwhile (no window: the stack draws iOS glass only with its simulator ready).
    @MainActor static func waitForSimulators(_ doc: SceneDocument) {
        let clients = doc.groups.filter { $0.usesSystemGlass && $0.visible }.compactMap { SimGlass.client(for: $0.glassSettings) }
        let deadline = Date().addingTimeInterval(60)
        while clients.contains(where: { $0.state == .starting || $0.state == .idle }), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
    }

    /// `--glasspresetcheck`: the user's presets without a window: saved, applied, Modified and Reset, a system preset
    /// chosen after one, the document's copy through JSON, the library through its file (this copy's own, then removed).
    /// `--sceneappearancecheck`: a scene keeps to Default and Dark (`SceneDocument.keepSceneAppearance`); an icon keeps all six.
    @MainActor static func runSceneAppearanceCheck() {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { fails += 1 } }
        for (a, want) in [(Appearance.default, Appearance.default), (.dark, .dark), (.clear, .default), (.clearDark, .dark),
                          (.tinted, .default), (.tintedDark, .dark)] {
            var scene = SceneDocument.starter()
            scene.appearance = a
            scene.keepSceneAppearance()
            check(scene.appearance == want, "a scene in \(a): \(scene.appearance)")
            var icon = scene
            icon.icon = IconJSON([:])
            icon.appearance = a
            icon.keepSceneAppearance()
            check(icon.appearance == a, "an icon in \(a) keeps it")
        }
        print(fails == 0 ? "all passed" : "\(fails) failed")
    }

    @MainActor static func runGlassPresetCheck() {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { fails += 1 } }
        let lib = CustomGlassPresets.shared
        var s = SystemGlassSettings(preset: "swiftui.clear")
        s.adjust = ["refraction": 1.4, "blur": 2]
        s.overrides = ["glass.inputShadowOpacity": .number(0.3)]
        s.tint = [1, 0, 0, 1]
        let p = CustomGlassPreset(name: lib.freeName("Check"), from: s, tintAndLight: false)
        lib.put(p)
        var g = SystemGlassSettings()
        g.tint = [0, 0, 1, 1]
        g = g.choosing(p.id)
        check(g.preset == "swiftui.clear" && g.adjust == s.adjust && g.overrides == s.overrides && g.custom == p, "applied")
        check(g.tint == [0, 0, 1, 1], "its tint kept (the preset has none)")
        check(!g.isModified, "not modified")
        g.adjust["blur"] = 5
        check(g.isModified, "modified after a change")
        g.reset()
        check(!g.isModified && g.adjust["blur"] == 2, "reset to the user's preset")
        let data = try! JSONEncoder().encode(g)
        let back = try! JSONDecoder().decode(SystemGlassSettings.self, from: data)
        check(back == g && back.custom?.name == p.name, "the document's copy through JSON")
        let old = try! JSONDecoder().decode(SystemGlassSettings.self, from: Data(#"{"preset":"swiftui.regular","overrides":{}}"#.utf8))
        check(old.custom == nil && old.adjust.isEmpty, "a document from before decodes")
        let sys = g.choosing("swiftui.regular")
        check(sys.custom == nil && sys.overrides.isEmpty && sys.adjust == s.adjust, "a system preset after it: controls kept, Advanced cleared")
        let both = CustomGlassPreset(name: "Both", from: s, tintAndLight: true)
        var h = SystemGlassSettings()
        both.apply(to: &h)
        check(h.tint == [1, 0, 0, 1] && !h.isModified, "with its tint")
        h.tint = nil
        check(h.isModified, "its tint changed is a change")
        let reread = CustomGlassPresets()
        check(reread.preset(p.id) == p, "the library through its file (\(CustomGlassPresets.fileURL?.path ?? "-"))")
        check(lib.freeName(p.name) != p.name, "a taken name gets a number")
        lib.delete(p.id)
        check(CustomGlassPresets().preset(p.id) == nil, "deleted")
        var orphan = g   // on a Mac without it: still chosen from the group's copy
        orphan.adjust = [:]
        check(orphan.choosing(p.id).adjust == s.adjust, "a group's copy when this Mac lacks it")
        // Light or dark values: the group's own appearance, or the document's.
        var scene = SceneDocument.starter()
        var auto = SystemGlassSettings()
        check(!auto.isDark(scene: scene), "Auto in a Default document: light")
        scene.appearance = .dark
        check(auto.isDark(scene: scene), "Auto in a Dark document: dark")
        auto.appearance = .light
        check(!auto.isDark(scene: scene), "Light in a dark document: light")
        let presets = SystemGlassPresets.shared
        presets.load()
        scene.appearance = .default
        var forced = SystemGlassSettings()
        forced.appearance = .dark
        check(presets.shownValues(forced, scene: scene)["glass.inputFaceColorMatrixMaxLuma"]?.number ?? 1 < 0.5, "Dark: Regular's dark face in a Default document")
        let darkBack = try! JSONDecoder().decode(SystemGlassSettings.self, from: try! JSONEncoder().encode(forced))
        check(darkBack.appearance == .dark, "the appearance through JSON")
        var withLook = s
        withLook.appearance = .dark
        let look = CustomGlassPreset(name: "Look", from: withLook, tintAndLight: true)
        var m = SystemGlassSettings()
        look.apply(to: &m)
        check(m.appearance == .dark && !m.isModified, "a preset with its appearance")
        m.appearance = nil
        check(m.isModified, "its appearance changed is a change")
        let plain = CustomGlassPreset(name: "Plain", from: withLook, tintAndLight: false)
        var n = SystemGlassSettings()
        n.appearance = .light
        plain.apply(to: &n)
        check(n.appearance == .light, "a preset without it keeps the group's")
        // The Scale: nil is ×1, kept in the file and in a preset with its tint and light, a change from it.
        var big = SystemGlassSettings()
        check(big.glassScale == 1 && SystemGlassSettings.matchIconScale(preset: SimGlassID.make(version: "26.5", kind: "regular")) == 4
              && SystemGlassSettings.matchIconScale(preset: big.preset) == 8, "Scale: ×1 by default, Match Icon Renderer ×4 on iOS, ×8 on the Mac")
        big.scale = 4
        let bigBack = try! JSONDecoder().decode(SystemGlassSettings.self, from: try! JSONEncoder().encode(big))
        check(bigBack.glassScale == 4, "the Scale through JSON")
        let sized = CustomGlassPreset(name: "Sized", from: big, tintAndLight: true)
        var q = SystemGlassSettings()
        sized.apply(to: &q)
        check(q.glassScale == 4 && !q.isModified, "a preset with its Scale")
        q.scale = nil
        check(q.isModified, "its Scale changed is a change")
        var r = SystemGlassSettings()
        r.scale = 2
        CustomGlassPreset(name: "Plain", from: big, tintAndLight: false).apply(to: &r)
        check(r.glassScale == 2, "a preset without it keeps the group's Scale")
        print(fails == 0 ? "glasspresetcheck: all passed" : "glasspresetcheck: \(fails) failed")
    }

    /// `--explodeglass outdir [--glasspreset id]`: `splitScene` (a System Glass capsule between Icon Glass groups) in the
    /// exploded view's renderer, without a window: flat against the canvas (with and without the residual plane), a few
    /// views, and the time per frame of a turn (still frames, one after another).
    @MainActor static func runExplodeGlassCheck(_ out: String) {
        var doc = splitScene()
        if let p = value("--glasspreset") { doc.groups[3].systemGlass = SystemGlassSettings(preset: p) }
        if arguments.contains("--glasstextabove") {   // the first text above as System Glass too, with the same preset
            doc.groups[4].layers.removeLast()
            doc.groups[4].renderer = .system
            doc.groups[4].systemGlass = doc.groups[3].systemGlass
        }
        SystemGlassPresets.shared.load()
        let dir = URL(fileURLWithPath: out)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let renderer = ExplodedRenderer()
        let slots = ExplodedRenderer.layout(of: doc), depths = slots.map(\.depth)
        print("planes: " + slots.map { $0.group < 0 ? "background" : doc.groups[$0.group].name + ($0.shadow ? " shadow" : "") + (ExplodedRenderer.isSystemGlass(doc, $0.group) ? " (System Glass)" : "") }.joined(separator: ", "))
        let stage = CGColor(gray: 0.36, alpha: 1)
        func request(yaw: Double, pitch: Double, spacing: Double, scale: Double, size: CGSize) -> ExplodedRenderer.Request {
            let canvas = doc.previewCanvas, k = 0.55 * size.height / canvas.height
            let p = ExplodeProjection(canvas: canvas, k: k, center: CGPoint(x: size.width / 2, y: size.height / 2), yaw: yaw * .pi / 180, pitch: pitch * .pi / 180,
                                      spacing: spacing * size.height / 1200, depths: depths, distance: 3.2 * max(canvas.width, canvas.height) * k)
            return ExplodedRenderer.Request(document: doc, projection: p, viewport: size, scale: scale, stage: stage)
        }
        // Flat: the stack against what the canvas shows (the render with the System Glass drawn in).
        let scale = 0.5, size = CGSize(width: doc.previewCanvas.width * scale, height: doc.previewCanvas.height * scale)
        let flatP = ExplodeProjection(canvas: doc.previewCanvas, k: scale, center: CGPoint(x: size.width / 2, y: size.height / 2),
                                      yaw: 0, pitch: 0, spacing: 0, depths: depths, distance: 1e9)
        var r = ExplodedRenderer.Request(document: doc, projection: flatP, viewport: size, scale: scale, stage: stage)
        r.residual = true
        var t = CFAbsoluteTimeGetCurrent()
        let flatFrame = renderer.render(r, surfaces: false)
        print(String(format: "first flat frame: %.0f ms", (CFAbsoluteTimeGetCurrent() - t) * 1000))
        let engine = RenderEngine()
        waitForSimulators(doc)
        guard let canvas = engine.renderStack(doc.stackParts(all: true), scale: scale, cached: false).image,
              let flat = renderer.picture(flatFrame, r),
              let reference = renderer.picture(ExplodedRenderer.Frame(images: [CIImage(cgImage: canvas)]), r) else { print("explodeglass: no pictures"); return }
        _ = Rasterizer.writePNG(flat, to: dir.appendingPathComponent("flat.png"))
        _ = Rasterizer.writePNG(reference, to: dir.appendingPathComponent("flat-canvas.png"))
        print(String(format: "flat planes vs the canvas: mean diff %.4f", meanDifference(flat, reference)))
        if let res = flatFrame.residual {
            var with = flatFrame
            with.images.append(res.image)
            with.slots.append(slots.count - 1)
            if let w = renderer.picture(with, r) {
                _ = Rasterizer.writePNG(w, to: dir.appendingPathComponent("flat-residual.png"))
                print(String(format: "with the residual plane: mean diff %.4f", meanDifference(w, reference)))
            }
        } else { print("no residual plane") }
        // Views.
        let view = CGSize(width: 1400, height: 1000)
        for (n, v) in [(-28.0, 16.0), (30, 10), (0, 55)].enumerated() {
            let q = request(yaw: v.0, pitch: v.1, spacing: 110, scale: 1, size: view)
            _ = renderer.render(q, surfaces: true)
            t = CFAbsoluteTimeGetCurrent()
            let f = renderer.render(q, surfaces: true)
            let ms = (CFAbsoluteTimeGetCurrent() - t) * 1000
            if let im = renderer.picture(f, q) { _ = Rasterizer.writePNG(im, to: dir.appendingPathComponent("view-\(n).png")) }
            print(String(format: "view %d (yaw %.0f, pitch %.0f): %.0f ms, %d live planes", n, v.0, v.1, ms, f.dynamic))
        }
        // Moving, as the view renders while turning (backdrops at half detail, live planes at once, measured glass
        // replayed), off the main thread like the view's render queue (System Glass waits for the main thread there).
        do {
            let still = request(yaw: -28, pitch: 16, spacing: 110, scale: 1, size: view)
            var q = still
            q.backdropDetail = 0.5; q.parallel = true; q.baked = true
            var moving: CGImage?, done = false
            // Lend this renderer to a single job until the main loop receives the result.
            let work = DispatchWorkItem { [q] in
                for _ in 0..<3 { _ = renderer.render(q, surfaces: true) }
                let f = renderer.render(q, surfaces: true)
                let image = renderer.picture(f, q)
                DispatchQueue.main.async { moving = image; done = true }
            }
            DispatchQueue.global(qos: .userInteractive).async(execute: work)
            while !done { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
            let f = renderer.render(still, surfaces: true)
            if let moving, let s = renderer.picture(f, still) {
                _ = Rasterizer.writePNG(moving, to: dir.appendingPathComponent("view-moving.png"))
                print(String(format: "moving view 0 vs still: mean diff %.4f", meanDifference(moving, s)))
            }
        }
        // A turn: still frames one after another.
        var times: [Double] = []
        for f in 0..<24 {
            let q = request(yaw: -28 + 30 * sin(Double(f) / 6), pitch: 16, spacing: 110, scale: 1, size: view)
            t = CFAbsoluteTimeGetCurrent()
            _ = renderer.render(q, surfaces: true)
            times.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
        }
        let sorted = times.dropFirst(4).sorted()
        print(String(format: "turn: median %.0f ms, 90th %.0f ms a frame", sorted[sorted.count / 2], sorted[sorted.count * 9 / 10]))
        // The glass alone, per frame (its main-thread part).
        if let b = engine.render(doc.withoutSystemGlass, scale: 1, cached: false).image {
            var one = doc
            one.groups = [doc.groups[3]]
            var g: [Double] = []
            for _ in 0..<10 { t = CFAbsoluteTimeGetCurrent(); _ = ExplodedRenderer.systemGlass(one, over: b, scale: scale * 2); g.append((CFAbsoluteTimeGetCurrent() - t) * 1000) }
            print(String(format: "System Glass alone at scale 1: median %.1f ms", g.sorted()[5]))
            var m: [Double] = []
            for _ in 0..<10 { t = CFAbsoluteTimeGetCurrent(); _ = SystemGlassExport.glassPiece(one, scale: scale * 2, over: b); m.append((CFAbsoluteTimeGetCurrent() - t) * 1000) }
            print(String(format: "  of which the main thread's (the piece): median %.1f ms", m.sorted()[5]))
            var m1: [Double] = []
            for _ in 0..<10 { t = CFAbsoluteTimeGetCurrent(); _ = SystemGlassExport.glassPiece(one, scale: scale * 2, over: b, passes: 1); m1.append((CFAbsoluteTimeGetCurrent() - t) * 1000) }
            if let two = SystemGlassExport.glassPiece(one, scale: scale * 2, over: b),
               let single = SystemGlassExport.glassPiece(one, scale: scale * 2, over: b, passes: 1) {
                print(String(format: "  one pass: median %.1f ms, mean difference from two passes %.4f", m1.sorted()[5], SelfTest.meanDifference(two.image, single.image)))
            }
        }
    }

    @MainActor static func runSplitBench() {
        let scale = value("--scale").flatMap(Double.init) ?? 1
        let n = value("--times").flatMap(Int.init) ?? 9
        let doc = splitScene()
        let all = doc.withoutSystemGlass   // one render of the Icon Glass groups (the System Glass left out)
        let engine = RenderEngine()
        SystemGlassPresets.shared.load()
        func footprint() -> Double {
            var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
            return Double(info.phys_footprint) / 1_048_576
        }
        func median(_ work: (Int) -> CGImage?) -> (ms: Double, image: CGImage?) {
            var ts: [Double] = [], image: CGImage?
            for i in 0..<n {
                let t = CFAbsoluteTimeGetCurrent()
                image = autoreleasepool { work(i) }
                ts.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
            }
            return (ts.sorted()[n / 2], image)
        }
        let m0 = footprint()
        let a = median { _ in engine.render(all, scale: scale, cached: true).image }, m1 = footprint()
        // The canvas's stack: the groups below, the System Glass capsule off screen, the groups above over that.
        let stack = doc.stackParts(all: false)
        let whole = median { _ in engine.renderStack(stack, scale: scale, cached: false).image }, m2 = footprint()
        let px = a.image.map { "\($0.width)×\($0.height), \(String(format: "%.1f", Double($0.width * $0.height * 8) / 1_048_576)) MB a frame" } ?? "?"
        print(String(format: "splitbench scale %.2f (%@), %d parts", scale, px, stack.count))
        print(String(format: "  one render without the System Glass:   %6.1f ms", a.ms))
        print(String(format: "  the stack, every part drawn:           %6.1f ms", whole.ms))
        // Edits, the parts below the edit kept. Every edit below the top part hands the renderer a new background.
        func edits(_ move: @escaping (inout SceneDocument, Double) -> Void) -> Double {
            median { i in
                var d = doc
                move(&d, Double(i + 1))
                return engine.renderStack(d.stackParts(all: false), scale: scale, cached: true).image
            }.ms
        }
        _ = engine.renderStack(stack, scale: scale, cached: true)
        let up = edits { d, x in d.groups[4].x = x }, m3 = footprint()
        let mid = edits { d, x in d.groups[3].x = x }, m4 = footprint()
        let down = edits { d, x in d.groups[0].x = x }, m5 = footprint()
        print(String(format: "  a group above moving: %6.1f ms; the System Glass: %6.1f ms; a group below: %6.1f ms", up, mid, down))
        print(String(format: "  memory: start %.0f MB, one render %.0f, the stack %.0f, edits above %.0f, System Glass %.0f, below %.0f MB",
                     m0, m1, m2, m3, m4, m5))
        fflush(stdout)
    }

    /// `--gencheck [out dir]`: per-group generations (`GroupModel.generation`) on the split scene without its System Glass,
    /// and with it. One generation set on every group renders as the scene in that generation; mixed generations render
    /// as parts (the engine's own `render` and the canvas's stack give the same picture); a part's groups keep their
    /// generation; with System Glass the parts split at both.
    @MainActor static func runGenCheck() {
        let out = arguments.firstIndex(of: "--gencheck").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }.flatMap { $0.hasPrefix("-") ? nil : $0 }
        let engine = RenderEngine()
        SystemGlassPresets.shared.load()
        var plain = splitScene()
        plain.groups.removeAll { $0.usesSystemGlass }
        var failed = 0
        func check(_ name: String, _ ok: Bool, _ note: String = "") { print("\(ok ? "ok  " : "FAIL") \(name)\(note.isEmpty ? "" : ": " + note)"); if !ok { failed += 1 } }
        func render(_ d: SceneDocument) -> CGImage? { engine.render(d, scale: 1, cached: false).image }
        func save(_ im: CGImage?, _ name: String) { if let out, let im { _ = Rasterizer.writePNG(im, to: URL(fileURLWithPath: out).appendingPathComponent(name)) } }
        // Every group 26 in a 27 scene = the scene in 26.
        var all26 = plain; for i in all26.groups.indices { all26.groups[i].generation = 26 }
        var scene26 = plain; scene26.generation = 26
        if let a = render(all26), let b = render(scene26) { check("every group 26 = the scene in 26", meanDifference(a, b) < 0.0005, String(format: "%.5f", meanDifference(a, b))) }
        // Every group set to the scene's own generation = nothing set.
        var all27 = plain; for i in all27.groups.indices { all27.groups[i].generation = 27 }
        if let a = render(all27), let b = render(plain) { check("every group 27 in a 27 scene = unset", meanDifference(a, b) < 0.0005, String(format: "%.5f", meanDifference(a, b))) }
        // Lower groups 27, upper 26.
        var mixed = plain
        for i in mixed.groups.indices where mixed.groups[i].name.hasPrefix("Above") { mixed.groups[i].generation = 26 }
        let parts = mixed.stackParts(all: true)
        let gens = parts.compactMap { p -> Int? in if case .icon(let d) = p { d.generation } else { nil } }
        check("mixed: two parts, 27 then 26", gens == [27, 26], "\(gens)")
        check("mixed: generationParts = stackParts without System Glass", mixed.generationParts == parts)
        let viaRender = render(mixed), viaStack = engine.renderStack(parts, scale: 1, cached: false).image
        if let a = viaRender, let b = viaStack { check("mixed: render = the stack", meanDifference(a, b) < 0.0005, String(format: "%.5f", meanDifference(a, b))) }
        if let a = viaRender, let b = render(plain) { check("mixed differs from all 27", meanDifference(a, b) > 0.001, String(format: "%.4f", meanDifference(a, b))) }
        save(viaRender, "mixed.png"); save(render(plain), "all27.png"); save(render(scene26), "all26.png")
        // Upper 26 lending 27's refraction.
        var lend = mixed; lend.refractionFrom27 = true
        check("lend: 26 part lends 27 refraction", lend.stackParts(all: true).contains { if case .icon(let d) = $0 { d.lends27Refraction } else { false } })
        // An invisible group of another generation does not split.
        var hidden = plain; hidden.groups[1].generation = 26; hidden.groups[1].visible = false
        check("an invisible group does not split", hidden.stackParts(all: true).isEmpty && hidden.generationParts.isEmpty)
        // With the System Glass back: below 27 | System | above 26 → three parts; above split again by generation.
        var sys = splitScene()
        for i in sys.groups.indices where sys.groups[i].name.hasPrefix("Above") { sys.groups[i].generation = 26 }
        sys.groups[sys.groups.count - 1].generation = 27
        let sp = sys.stackParts(all: true).map { p -> String in switch p { case .icon(let d): "icon \(d.generation) ×\(d.groups.count)"; case .system: "system" } }
        check("System Glass and generations", sp == ["icon 27 ×3", "system", "icon 26 ×2", "icon 27 ×1"], "\(sp)")
        // The canvas's stack: no System Glass below the top Icon Glass group, mixed generations still split.
        check("canvas stack splits by generation alone", mixed.stackParts(all: false).count == 2)
        // In an icon the group's generation is ignored.
        var icon = plain; icon.icon = IconJSON([:]); for i in icon.groups.indices { icon.groups[i].generation = 26 }
        check("an icon ignores group generations", icon.generation(of: icon.groups[0]) == icon.generation && icon.stackParts(all: true).isEmpty)
        // Saved and read back.
        if let data = try? JSONEncoder().encode(mixed), let back = try? JSONDecoder().decode(SceneDocument.self, from: data) {
            check("through JSON", back.groups.map(\.generation) == mixed.groups.map(\.generation))
        }
        // Times: one render vs the two parts, warm caches.
        func ms(_ work: () -> Void) -> Double { var t: [Double] = []; for _ in 0..<7 { let s = CFAbsoluteTimeGetCurrent(); work(); t.append((CFAbsoluteTimeGetCurrent() - s) * 1000) }; return t.sorted()[3] }
        let one = ms { _ = engine.render(plain, scale: 1, cached: true) }
        let two = ms { _ = engine.renderStack(mixed.stackParts(all: false), scale: 1, cached: false) }
        _ = engine.renderStack(mixed.stackParts(all: false), scale: 1, cached: true)
        var x = 0.0
        let up = ms { x += 1; var d = mixed; d.groups[d.groups.count - 1].x = x; _ = engine.renderStack(d.stackParts(all: false), scale: 1, cached: true) }
        print(String(format: "times at 1920×1080: one render %.1f ms, two parts %.1f ms, a 26 group moving %.1f ms", one, two, up))
        print(failed == 0 ? "gencheck: all passed" : "gencheck: \(failed) failed")
        fflush(stdout)
    }

    /// `--stackfile scene.json outdir [--scale s] [--light degrees]`: a saved scene drawn as the canvas's stack, part by part: each part's
    /// time (median of 5, the parts below kept) and picture, the whole, and the scene without System Glass.
    @MainActor static func runStackFile(_ path: String, _ out: String) {
        guard let data = FileManager.default.contents(atPath: path), var doc = try? JSONDecoder().decode(SceneDocument.self, from: data) else {
            print("stackfile: cannot read \(path)"); return
        }
        if let d = value("--light").flatMap(Double.init) { doc.lightAngle = SceneDocument.lightAngle(bearing: d * .pi / 180) }   // degrees clockwise from the top
        let scale = value("--scale").flatMap(Double.init) ?? 1
        let dir = URL(fileURLWithPath: out)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        SystemGlassPresets.shared.load()
        waitForSimulators(doc)
        let engine = RenderEngine()
        let parts = doc.stackParts(all: true)
        print("stackfile: \(parts.count) parts, light \(doc.lightAngle)")
        var below: CGImage?
        for (i, part) in parts.enumerated() {
            var ts: [Double] = [], image: CGImage?
            for _ in 0..<5 {
                let t = CFAbsoluteTimeGetCurrent()
                switch part {
                case .icon(let d):
                    let saved = engine.backgroundOverride
                    engine.backgroundOverride = below
                    image = engine.render(d, scale: scale, cached: false).image
                    engine.backgroundOverride = saved
                case .system(let d):
                    image = below.flatMap { ExplodedRenderer.systemGlass(d, over: $0, scale: scale) }
                }
                ts.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
            }
            let name: String
            switch part {
            case .icon(let d): name = "icon gen \(d.generation) [\(d.groups.map(\.name).joined(separator: ", "))]"
            case .system(let d): name = "system \(d.groups[0].glassSettings.preset) [\(d.groups[0].name)]"
            }
            print(String(format: "  part %d %@: %.1f ms", i, name, ts.sorted()[2]))
            if let image { _ = Rasterizer.writePNG(image, to: dir.appendingPathComponent("part\(i).png")) }
            below = image
        }
        if let full = engine.render(doc.withoutSystemGlass, scale: scale, cached: false).image {
            _ = Rasterizer.writePNG(full, to: dir.appendingPathComponent("without.png"))
        }
        // --turns n: the canvas's stack (cached, as the render queue draws it) with the light turned 3° a frame.
        if let n = value("--turns").flatMap(Int.init), n > 0 {
            var d = doc, ts: [Double] = []
            _ = engine.renderStack(d.stackParts(all: false), scale: scale, cached: true)
            for i in 1...n {
                d.lightAngle = SceneDocument.lightAngle(bearing: Double(i) * 3 * .pi / 180)
                let t = CFAbsoluteTimeGetCurrent()
                let f = autoreleasepool { engine.renderStack(d.stackParts(all: false), scale: scale, cached: true) }
                ts.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
                dumpFrame(f.image, "turn", i)
            }
            ts.sort()
            print(String(format: "  light turning, %d frames: p50 %.1f ms, p95 %.1f ms (~%.0f fps)", n, ts[n / 2], ts[n * 95 / 100], 1000 / ts[n / 2]))
        }
        // --drag n: the canvas's stack (cached) with the first System Glass group (an iOS one if there is) moved 2 points
        // a frame, as a drag redraws it: its part and every part above.
        if let n = value("--drag").flatMap(Int.init), n > 0,
           let gi = doc.groups.firstIndex(where: { $0.usesSystemGlass && SimGlassID.isIOS($0.glassSettings.preset) })
                ?? doc.groups.firstIndex(where: \.usesSystemGlass) {
            var d = doc, ts: [Double] = []
            let step = value("--dragstep").flatMap(Double.init) ?? 2   // points a frame (a fraction: off the pixel grid)
            let gap = value("--draggap").flatMap(Double.init) ?? 0      // ms idle between frames (as a hand's events come)
            _ = engine.renderStack(d.stackParts(all: false), scale: scale, cached: true)
            for i in 1...n {
                d.groups[gi].x = doc.groups[gi].x + Double(i % 40 < 20 ? i % 20 : 20 - i % 20) * step
                let t = CFAbsoluteTimeGetCurrent()
                let f = autoreleasepool { engine.renderStack(d.stackParts(all: false), scale: scale, cached: true) }
                ts.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
                dumpFrame(f.image, "drag", i)
                if gap > 0 { Thread.sleep(forTimeInterval: gap / 1000) }
            }
            ts.sort()
            print(String(format: "  dragging %@, %d frames: p50 %.1f ms, p95 %.1f ms (~%.0f fps)", doc.groups[gi].name, n, ts[n / 2], ts[n * 95 / 100], 1000 / ts[n / 2]))
        }
        fflush(stdout)
    }

    /// `--iosprobe scene.json`: whether an Icon Glass part takes an IOSurface-backed background without a copy: the
    /// first Icon Glass part above a System Glass part rendered over the part below as a plain CGImage and as one made
    /// from an IOSurface (`CGImageCreateFromIOSurface`), 10 times each; times, whether the two match, and whether the
    /// renderer's own output has an IOSurface (`CGImageProviderCopyIOSurface`).
    @MainActor static func runIOSurfaceProbe(_ path: String) {
        guard let data = FileManager.default.contents(atPath: path), let doc = try? JSONDecoder().decode(SceneDocument.self, from: data) else { return }
        let scale = value("--scale").flatMap(Double.init) ?? 1
        SystemGlassPresets.shared.load()
        waitForSimulators(doc)
        let engine = RenderEngine()
        let parts = doc.stackParts(all: true)
        var below: CGImage?
        for (i, part) in parts.enumerated() {
            switch part {
            case .system(let d):
                below = below.flatMap { ExplodedRenderer.systemGlass(d, over: $0, scale: scale) }
            case .icon(let d):
                if i > 0, case .system = parts[i - 1], let plain = below, let surface = RenderEngine.surface(plain),
                   let viaSurface = CGImageCreateFromIOSurface(surface, nil)?.takeRetainedValue() {
                    // A new image each time (the renderer keeps a texture per image object: the same one again costs nothing).
                    func fresh(_ bg: CGImage) -> CGImage {
                        if bg === viaSurface, let s = RenderEngine.surface(plain), let i = CGImageCreateFromIOSurface(s, nil)?.takeRetainedValue() { return i }
                        guard let d = plain.dataProvider?.data, let copy = CFDataCreateCopy(nil, d), let p = CGDataProvider(data: copy),
                              let i = CGImage(width: plain.width, height: plain.height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: plain.bytesPerRow,
                                              space: plain.colorSpace!, bitmapInfo: plain.bitmapInfo, provider: p, decode: nil, shouldInterpolate: true,
                                              intent: .defaultIntent) else { return bg }
                        return i
                    }
                    func time(_ bg: CGImage) -> (Double, CGImage?) {
                        var ts: [Double] = [], out: CGImage?
                        for _ in 0..<10 {
                            engine.backgroundOverride = fresh(bg)
                            let t = CFAbsoluteTimeGetCurrent()
                            out = autoreleasepool { engine.render(d, scale: scale, cached: false).image }
                            ts.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
                        }
                        engine.backgroundOverride = nil
                        return (ts.sorted()[5], out)
                    }
                    if let mode = LaunchEnvironment.values["IOSPROBE_ONLY"] {   // one kind, 800 times (to sample)
                        let (t, _) = (0..<80).map { _ in time(mode == "surface" ? viaSurface : plain) }.min { $0.0 < $1.0 }!
                        print(String(format: "iosprobe %@ only: %.1f ms", mode, t)); fflush(stdout); return
                    }
                    let (tp, op) = time(plain), (ts, os) = time(viaSurface), (tp2, _) = time(plain)
                    let same = op.flatMap { $0.dataProvider?.data } == os.flatMap { $0.dataProvider?.data }
                    print(String(format: "iosprobe part %d: plain %.1f / %.1f ms, IOSurface background %.1f ms; outputs %@", i, tp, tp2, ts, same ? "identical" : "DIFFERENT"))
                    print("iosprobe: background via IOSurface is \(viaSurface.width)×\(viaSurface.height) \(viaSurface.bitsPerComponent) bpc, info \(viaSurface.bitmapInfo.rawValue), \(viaSurface.colorSpace?.name as String? ?? "?")")
                    if let op, let provider = CGImageGetImageProvider(op) {
                        let s = CGImageProviderCopyIOSurface(provider)?.takeRetainedValue()
                        print("iosprobe: the renderer's output \(s.map { "has an IOSurface \(IOSurfaceGetWidth($0))×\(IOSurfaceGetHeight($0)), format \(IOSurfaceGetPixelFormat($0))" } ?? "has an image provider, no IOSurface")")
                    } else {
                        print("iosprobe: the renderer's output has no image provider")
                    }
                    fflush(stdout)
                    return
                }
                engine.backgroundOverride = below
                below = engine.render(d, scale: scale, cached: false).image
                engine.backgroundOverride = nil
            }
        }
        print("iosprobe: no Icon Glass part above a System Glass part")
    }

    /// `--simpos [version]`: where the helper puts a glass, as its position moves by tenths of a point: a 120-point
    /// circle over flat grey at several scales (pixels a point); the centre of what the glass changes against where
    /// the circle is (points). A glass that lands where it is asked moves with it at every scale (the errors equal).
    @MainActor static func runSimPosition(_ version: String) {
        guard let client = SimGlass.client(version) else { print("simpos: no iOS \(version)"); return }
        client.start()
        let deadline = Date().addingTimeInterval(60)
        while !client.isReady, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        guard client.isReady else { print("simpos: helper not ready"); return }
        for k in [0.75, 1, 1.25, 1.3, 1.5, 2] as [CGFloat] {
            let side = Int((240 * k).rounded()), n = side * side * 4
            var flat = Data(count: n)
            flat.withUnsafeMutableBytes { b in for i in stride(from: 0, to: n, by: 4) { b[i] = 120; b[i + 1] = 124; b[i + 2] = 132; b[i + 3] = 255 } }
            var errs: [(Double, Double)] = []
            for step in 0..<10 {
                let dx = CGFloat(step) / 10, dy: CGFloat = 0.37
                let circle = CGRect(x: 60 + dx, y: 60 + dy, width: 120, height: 120)
                let req = SimGlassRequest(kind: "regular", dark: false, tint: nil, shapes: [.roundedRect(circle, radius: 60, continuous: false)])
                guard let img = client.draw([req], pixels: flat, w: side, h: side, k: k, timeout: 10), let d = img.dataProvider?.data else { continue }
                let p = CFDataGetBytePtr(d)!, row = img.bytesPerRow
                var sw = 0.0, sx = 0.0, sy = 0.0
                for y in 0..<side { for x in 0..<side {
                    let i = y * row + x * 4
                    let w = abs(Double(p[i]) - 120) + abs(Double(p[i + 1]) - 124) + abs(Double(p[i + 2]) - 132)
                    sw += w; sx += w * (Double(x) + 0.5); sy += w * (Double(y) + 0.5)
                } }
                errs.append((sx / sw / Double(k) - Double(circle.midX), sy / sw / Double(k) - Double(circle.midY)))
            }
            let ex = errs.map(\.0), ey = errs.map(\.1)
            print(String(format: "simpos k %.2f: x error %+.3f…%+.3f pt (spread %.3f), y error %+.3f…%+.3f pt (spread %.3f)", k,
                         ex.min()!, ex.max()!, ex.max()! - ex.min()!, ey.min()!, ey.max()!, ey.max()! - ey.min()!))
            fflush(stdout)
        }
    }

    /// VITRO_DUMPFRAMES=dir: every fifth frame of `--turns` and `--drag` written as its raw pixels (RGBA half floats,
    /// `name-i-w×h-rowbytes.raw`) with its colour space's name in a `.txt`, to compare two builds exactly.
    static func dumpFrame(_ image: CGImage?, _ name: String, _ i: Int) {
        guard i % 5 == 0, let dir = LaunchEnvironment.values["VITRO_DUMPFRAMES"], let image, let data = image.dataProvider?.data else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let base = "\(dir)/\(name)-\(i)-\(image.width)x\(image.height)-\(image.bytesPerRow)"
        FileManager.default.createFile(atPath: base + ".raw", contents: data as Data)
        try? "\(image.colorSpace?.name as String? ?? "?") \(image.bitmapInfo.rawValue)".write(toFile: base + ".txt", atomically: true, encoding: .utf8)
    }

    /// `--simroundtrip scene.json outdir`: the scene's first iOS System Glass group's helper given the picture below it
    /// with no glass and with the glass (in.png, none.png, glass.png: outside the glass the three should match), and
    /// the helper's time for the piece at 1x and 2x (VITRO_SIMTIME=1 also prints its own drawing time).
    @MainActor static func runSimRoundTrip(_ path: String, _ out: String) {
        guard let data = FileManager.default.contents(atPath: path), let doc = try? JSONDecoder().decode(SceneDocument.self, from: data),
              let gi = doc.groups.firstIndex(where: { $0.usesSystemGlass && SimGlassID.isIOS($0.glassSettings.preset) }) else { print("simroundtrip: no iOS group"); return }
        let dir = URL(fileURLWithPath: out)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        SystemGlassPresets.shared.load()
        waitForSimulators(doc)
        var below = doc; below.groups = Array(doc.groups[..<gi]).filter { !$0.usesSystemGlass }
        guard let picture = RenderEngine().render(below, scale: 1, cached: false).image,
              let (request, client) = doc.simGlass(group: gi, settings: doc.groups[gi].glassSettings, offset: CGPoint(x: doc.previewInset, y: doc.previewInset)),
              client.isReady else { print("simroundtrip: helper not ready"); return }
        let rect = request.area(k: 1).intersection(CGRect(x: 0, y: 0, width: picture.width, height: picture.height)).integral
        guard let ctx = CGContext(data: nil, width: Int(rect.width), height: Int(rect.height), bitsPerComponent: 8, bytesPerRow: 0, space: SimGlassClient.srgb,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        let r = CGRect(x: -rect.minX, y: rect.maxY - CGFloat(picture.height), width: CGFloat(picture.width), height: CGFloat(picture.height))
        SimGlassClient.drawClipped(picture, in: r, into: ctx)   // as the app sends it (a plain draw tone maps: a darker square)
        guard let piece = ctx.makeImage() else { return }
        _ = Rasterizer.writePNG(piece, to: dir.appendingPathComponent("in.png"))
        let req = request.offsetBy(dx: -rect.minX, dy: -rect.minY)
        if let none = client.draw([], over: piece, k: 1, timeout: 10) { _ = Rasterizer.writePNG(none, to: dir.appendingPathComponent("none.png")) }
        if let glass = client.draw([req], over: piece, k: 1, timeout: 10) { _ = Rasterizer.writePNG(glass, to: dir.appendingPathComponent("glass.png")) }
        for k in [1.0, 2.0] {
            let big = CGSize(width: rect.width * k, height: rect.height * k)
            guard let c2 = CGContext(data: nil, width: Int(big.width), height: Int(big.height), bitsPerComponent: 8, bytesPerRow: 0, space: SimGlassClient.srgb,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            c2.draw(piece, in: CGRect(origin: .zero, size: big))
            guard let p2 = c2.makeImage() else { continue }
            func ms(_ g: [SimGlassRequest]) -> Double { var t: [Double] = []; for _ in 0..<7 { let s = CFAbsoluteTimeGetCurrent(); _ = client.draw(g, over: p2, k: CGFloat(k), timeout: 10); t.append((CFAbsoluteTimeGetCurrent() - s) * 1000) }; return t.sorted()[3] }
            let t0 = CFAbsoluteTimeGetCurrent(); _ = SimGlassClient.pixels(p2); let tp = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            print(String(format: "  %d×%d: no glass %.1f ms, glass %.1f ms (pixels() %.1f ms)", Int(big.width), Int(big.height), ms([]), ms([req]), tp))
        }
        print("simroundtrip: \(doc.groups[gi].glassSettings.preset), piece \(Int(rect.width))×\(Int(rect.height)) at \(Int(rect.minX)),\(Int(rect.minY))")
        fflush(stdout)
    }

    private static func transparentCorner(_ im: CGImage) -> String {
        guard let h = HalfImage(im) else { return "?" }
        let p = UnsafeRawPointer(CFDataGetBytePtr(h.data)!).assumingMemoryBound(to: Float16.self)
        return String(format: "%.3f", Float(p[3]))
    }
}

// Core Graphics SPI for the IOSurface probe.
@_silgen_name("CGImageCreateFromIOSurface") func CGImageCreateFromIOSurface(_ surface: IOSurfaceRef, _ options: CFDictionary?) -> Unmanaged<CGImage>?
@_silgen_name("CGImageGetImageProvider") func CGImageGetImageProvider(_ image: CGImage) -> OpaquePointer?
@_silgen_name("CGImageProviderCopyIOSurface") func CGImageProviderCopyIOSurface(_ provider: OpaquePointer) -> Unmanaged<IOSurfaceRef>?
