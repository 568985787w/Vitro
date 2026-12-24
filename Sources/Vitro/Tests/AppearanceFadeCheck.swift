import AppKit
import GlassRenderer

/// --appearancefadecheck <file.icon>: on the canvas, another appearance fades in: what was shown goes out over the new picture, and
/// nothing changes at either end of it. In its own window, with the icon over a colour and over a picture:
/// - what goes out is what was shown (the live tile of a Clear or Tinted icon over a picture), above the new picture, and
///   is taken away after;
/// - each keeps its own setting for parts lighter than white, and a Default or Dark icon has none in a fade
///   (`RenderEngine.cutAtWhite`), another platform's included;
/// - appearances changed quickly stay over each other; the live tile waits for the end;
/// - an edit, another document, and a change under the 3D view or the preview don't fade; another platform still morphs;
/// - the preview's own large icon does the same.
extension SelfTest {
    @MainActor static func runAppearanceFadeCheck(_ store: Store, _ input: String) {
        setvbuf(stdout, nil, _IOLBF, 0)
        var failed = false
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { failed = true }
            print(ok ? "ok" : "FAIL", name, detail)
        }
        func find<V: NSView>(_ v: NSView, _: V.Type) -> V? { (v as? V) ?? v.subviews.lazy.compactMap { find($0, V.self) }.first }
        /// The most any channel of a layer's picture has in Display P3, and what it has at all (to compare).
        func pixels(_ contents: Any?) -> [Float16] {
            guard let s = contents as? IOSurface else { return [] }
            s.lock(options: .readOnly, seed: nil); defer { s.unlock(options: .readOnly, seed: nil) }
            var out: [Float16] = []
            for y in 0..<s.height { out += UnsafeBufferPointer(start: (s.baseAddress + y * s.bytesPerRow).assumingMemoryBound(to: Float16.self), count: s.width * 4) }
            return out
        }
        func most(_ p: [Float16]) -> Float {   // (of the lightest pixels: the rest can't be it)
            var most: Float = 0
            let space = CGColorSpace(name: CGColorSpace.extendedSRGB)!, p3 = CGColorSpace(name: CGColorSpace.extendedDisplayP3)!
            var seen = Set<[Float16]>()
            for q in stride(from: 0, to: p.count, by: 4) where max(p[q], p[q + 1], p[q + 2]) > 1 {
                let c = [p[q], p[q + 1], p[q + 2]]
                guard seen.insert(c).inserted, seen.count < 20000, let k = CGColor(colorSpace: space, components: c.map { CGFloat($0) } + [1])?.converted(to: p3, intent: .relativeColorimetric, options: nil)?.components else { continue }
                most = max(most, Float(k[0]), Float(k[1]), Float(k[2]))
            }
            return max(most, 0)
        }

        // The cut itself.
        let colours: [(String, [Float16], [Float]?)] = [
            ("a white of 1.06", [1.06, 1.06, 1.06, 1], [1, 1, 1]), ("a light yellow", [1.07, 0.98, 0.6, 1], [0.99936, 0.98305, 0.61]),
            ("P3 red, in range", [1.093, -0.2267, -0.1501, 1], [1.093, -0.2267, -0.1501]), ("under white", [0.98, 0.5, 0.1, 1], nil)]
        let sample = IOSurface(properties: [.width: colours.count, .height: 1, .bytesPerElement: 8, .pixelFormat: kCVPixelFormatType_64RGBAHalf])!
        sample.lock(options: [], seed: nil)
        for (i, c) in colours.enumerated() { for k in 0..<4 { sample.baseAddress.assumingMemoryBound(to: Float16.self)[i * 4 + k] = c.1[k] } }
        sample.unlock(options: [], seed: nil)
        let cut = pixels(RenderEngine.cutAtWhite(sample))
        for (i, c) in colours.enumerated() {
            let got = Array(cut[(i * 4)..<(i * 4 + 4)])
            let ok = c.2.map { want in zip(got, want).allSatisfy { abs(Float($0) - $1) < 0.012 } && most(got) < 1.002 } ?? (got == c.1)
            check("cut at white: \(c.0)", ok, "\(got)")
        }

        guard var icon = try? IconFile.read(URL(fileURLWithPath: input)), !icon.groups.isEmpty else { print("appearancefadecheck: cannot read \(input)"); exit(3) }
        icon.appearance = .default
        icon.showCurrent()
        CanvasNSView.appearanceFade = 0.8   // (long enough to look at)
        let kept = (store.backdropKind, store.backdropURL)
        let picture = FileManager.default.temporaryDirectory.appendingPathComponent("appearancefadecheck-\(ProcessInfo.processInfo.processIdentifier).png")
        if let c = CGContext(data: nil, width: 640, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: Rasterizer.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            for x in 0..<16 { c.setFillColor(CGColor(srgbRed: Double(x) / 16, green: 0.5, blue: 1 - Double(x) / 16, alpha: 1)); c.fill(CGRect(x: x * 40, y: 0, width: 40, height: 400)) }
            if let image = c.makeImage() { _ = Rasterizer.writePNG(image, to: picture) }
        }
        @MainActor func wait(_ seconds: Double = 4, for ready: () -> Bool) async -> Bool {
            let end = CFAbsoluteTimeGetCurrent() + seconds
            while CFAbsoluteTimeGetCurrent() < end { if ready() { return true }; try? await Task.sleep(for: .seconds(0.004)) }
            return ready()
        }
        Task { @MainActor in
            guard let canvas = NSApp.windows.lazy.filter(\.isVisible).compactMap({ $0.contentView.flatMap { find($0, CanvasNSView.self) } }).first else { print("FAIL no window"); exit(1) }
            /// The document's own first frame is up, and everything has come to rest.
            @MainActor func rest(_ d: SceneDocument? = nil) async {
                if let d { store.document = d }
                _ = await wait { store.canvasFrameIsCurrent && canvas.leaving.isEmpty }
                try? await Task.sleep(for: .seconds(0.7))
            }
            /// Another appearance, until its first frame shows.
            @MainActor func turn(_ a: Appearance) async -> Bool {
                store.document.appearance = a
                return await wait { store.lastFrameDocument?.appearance == a && canvas.shownAppearance == a }
            }
            for backdrop in ["a colour", "a picture"] {
                if backdrop == "a picture" { store.backdropURL = picture; store.backdropKind = .picture } else { store.backdropKind = .solid }
                let live = backdrop == "a picture" && CanvasNSView.liveGlass
                await rest(icon)
                var from = Appearance.default
                for to in [Appearance.dark, .clear, .tintedDark, .default, .tinted, .dark] {
                    let name = "over \(backdrop), \(from.rawValue) → \(to.rawValue)"
                    let render = canvas.renderLayer, was = render.contents as AnyObject?, tile = canvas.liveTileLayer
                    if live, from.isMono { check("\(name): the live tile shows before", tile != nil && render.isHidden) }
                    guard await turn(to), let old = canvas.leaving.first, canvas.leaving.count == 1 else { check(name, false, "\(canvas.leaving.count) going out"); await rest(); from = to; continue }
                    if live, from.isMono { check("\(name): the live tile goes out", old === tile) }
                    else { check("\(name): what was shown goes out", (old.contents as AnyObject?) === was || pixels(old.contents) == pixels(RenderEngine.cutAtWhite(was as! IOSurface))) }
                    let order = render.superlayer?.sublayers ?? [], fade = old.animation(forKey: "morph") as? CABasicAnimation
                    check("\(name): over the new picture, fading", (order.firstIndex { $0 === old } ?? 0) > (order.firstIndex { $0 === render } ?? .max) && !render.isHidden && render.mask == nil
                            && fade?.keyPath == "opacity" && fade?.fromValue as? Int == 1 && fade?.toValue as? Int == 0)
                    check("\(name): the new picture's own light", (render.preferredDynamicRange == .high) == to.isMono, "\(render.preferredDynamicRange.rawValue)")
                    if !(live && from.isMono) { check("\(name): the old picture's own light", (old.preferredDynamicRange == .high) == from.isMono, "\(old.preferredDynamicRange.rawValue)") }
                    for (a, layer) in [(from, old), (to, render)] where !a.isMono {
                        let m = most(pixels(layer.contents))
                        check("\(name): \(a.rawValue) has nothing lighter than white", m > 0.5 ? m < 1.002 : m == 0, String(format: "%.4f", m))
                    }
                    let shown = await wait { canvas.leaving.isEmpty }
                    check("\(name): gone after", shown && old.superlayer == nil)
                    if live, to.isMono { check("\(name): then the live tile", await wait { canvas.liveTileLayer != nil && render.isHidden }) }
                    else { check("\(name): the new picture stays", !render.isHidden) }
                    await rest()
                    from = to
                }
            }
            store.backdropKind = .solid
            await rest(icon)

            // At a size that isn't whole points (a small window's Fit).
            store.zoom = 0.3337
            await rest()
            check("at a broken size: fades", await turn(.dark) && canvas.leaving.count == 1)
            canvas.updateOverlays()
            check("at a broken size: isn't cut short", canvas.leaving.count == 1)
            store.zoom = nil
            await rest(icon)

            // Quickly: each over the next.
            var gone: [CALayer] = []
            for a in [Appearance.dark, .clear, .default] {
                guard await turn(a), let new = canvas.leaving.last else { check("quickly to \(a.rawValue)", false); continue }
                gone.append(new)
            }
            let order = canvas.renderLayer.superlayer?.sublayers ?? [], places = gone.compactMap { g in order.firstIndex { $0 === g } }
            check("changed quickly: each goes out over the next", places.count == 3 && places == places.sorted(by: >), "\(places)")
            check("changed quickly: all gone after", await wait { canvas.leaving.isEmpty } && gone.allSatisfy { $0.superlayer == nil })
            await rest()

            // What doesn't fade.
            store.document.groups[0].layers[0].x += 40
            _ = await wait { store.canvasFrameIsCurrent }
            check("an edit doesn't fade", canvas.leaving.isEmpty)
            var other = IconFile.newDocument()
            other.groups = [GroupModel(name: "A", layers: [LayerModel(name: "Text", kind: .text, x: 512, y: 512, text: "A", fontSize: 400, fontWeight: 8)])]
            other.appearance = .dark
            other.showCurrent()
            store.document = other
            _ = await wait { store.canvasFrameIsCurrent }
            check("another document doesn't fade", canvas.leaving.isEmpty)

            // A scene, whole and zoomed in (a part over the whole).
            var scene = sampleDocument()
            scene.appearance = .default
            await rest(scene)
            check("a scene fades", await turn(.dark) && canvas.leaving.count == 1)
            await rest(scene)
            store.zoom = 4
            await rest()
            check("a scene zoomed in fades, the part shown with it", await turn(.dark) && canvas.leaving.first?.sublayers?.count == 1, "\(canvas.leaving.first?.sublayers?.count ?? 0)")
            store.zoom = nil

            // In the preview, over a picture: Default and Dark icons have nothing lighter than white (a Clear one beside or
            // under them made it show), another appearance comes as soon as it is drawn, and changed quickly, whole icons
            // stay under those fading in.
            store.backdropURL = picture; store.backdropKind = .picture
            await rest(icon)
            store.previewSettings.compare = false
            store.togglePreviewGrid()
            _ = await wait { store.previewCanvas?.largeIcon.layers.isEmpty == false }
            try? await Task.sleep(for: .seconds(2))
            for a in [Appearance.default, .clear, .dark, .tinted, .default] {
                store.document.appearance = a
                let asked = CFAbsoluteTimeGetCurrent()
                if a != .default || store.previewCanvas?.largeIcon.appearance != a {
                    let came = await wait { store.previewCanvas.map { $0.largeIcon.appearance == a && $0.largeIcon.layers.count > 1 } == true }
                    let after = CFAbsoluteTimeGetCurrent() - asked
                    check("in the preview, \(a.rawValue): fades in at once", came && after < 0.6, String(format: "after %.2f s", after))
                }
                try? await Task.sleep(for: .seconds(0.8))
                let layers = store.previewCanvas?.largeIcon.layers ?? []
                check("in the preview, \(a.rawValue): alone after", layers.count == 1 && layers[0].opacity == 1)
                if !a.isMono, let l = layers.first { let m = most(pixels(l.contents)); check("in the preview, \(a.rawValue): nothing lighter than white", pixels(l.contents).count > 0 && m < 1.002, String(format: "%.4f", m)) }
            }
            // (Each new one over it comes with its fade: without, it showed whole until the next frame, a flash.)
            var bare = 0, came = 0, deepest = 0, seen = Set<ObjectIdentifier>()
            for a in [Appearance.dark, .default, .clear, .dark, .clear, .default, .dark] {
                store.document.appearance = a
                let until = CFAbsoluteTimeGetCurrent() + 0.12
                while CFAbsoluteTimeGetCurrent() < until {
                    let layers = store.previewCanvas?.largeIcon.layers ?? []
                    if let new = store.previewCanvas?.largeIcon.own, layers.count > 1, seen.insert(ObjectIdentifier(new)).inserted {
                        came += 1
                        if (new.animation(forKey: "vitro.fadeIn") as? CAKeyframeAnimation)?.values?.first as? Double ?? 1 > 0.02 { bare += 1 }
                    }
                    if layers.first?.opacity != 1 { bare += 1 }
                    deepest = max(deepest, layers.count)
                    try? await Task.sleep(for: .seconds(0.004))
                }
            }
            check("in the preview, changed quickly: each fades in over a whole icon", bare == 0 && came > 3 && deepest > 2, "\(bare) of \(came) at once, \(deepest) at most")
            // Back to Clear before the other is in: its glass, still under that one, comes back as that one goes.
            store.document.appearance = .clear
            try? await Task.sleep(for: .seconds(1))
            var jump = 0.0, shown = 1.0, before = CACurrentMediaTime(), least = 1.0
            if let glass = store.previewCanvas?.largeIcon.own {
                for (a, time) in [(Appearance.default, 0.2), (.clear, 0.1), (.default, 0.15), (.clear, 0.6)] {
                    store.document.appearance = a
                    let until = CACurrentMediaTime() + time
                    while CACurrentMediaTime() < until {
                        CATransaction.flush()
                        var part = 0.0
                        for l in store.previewCanvas?.largeIcon.layers ?? [] {
                            let o = Double((l.presentation() ?? l).opacity)
                            part = l === glass ? o : part * (1 - o)
                        }
                        let now = CACurrentMediaTime()
                        jump = max(jump, abs(part - shown) - 8 * (now - before))   // (a fade's fastest: 6 a second)
                        (shown, before, least) = (part, now, min(least, part))
                        try? await Task.sleep(for: .seconds(0.004))
                    }
                }
            }
            check("in the preview, back to Clear midway: no jump", jump < 0.1 && least < 0.7 && shown == 1, String(format: "jump %.2f, down to %.2f, %.2f at the end", jump, least, shown))
            store.togglePreviewGrid()
            _ = await wait { !store.previewGrid }
            store.backdropKind = .solid

            // Under the preview, and another platform.
            await rest(icon)
            store.togglePreviewGrid()
            store.document.appearance = .dark
            try? await Task.sleep(for: .seconds(1))
            store.togglePreviewGrid()
            _ = await wait { store.canvasFrameIsCurrent }
            check("under the preview it doesn't fade", store.previewGrid && canvas.leaving.isEmpty && canvas.shownAppearance == .dark)
            check("the preview leaves", await wait { !store.previewGrid })
            await rest(icon)
            store.document.platform = .watch
            let turned = await wait { !canvas.leaving.isEmpty }
            check("another platform still morphs", turned && canvas.renderLayer.mask != nil)
            check("another platform: nothing lighter than white", ([canvas.renderLayer] + canvas.leaving).allSatisfy { most(pixels($0.contents)) < 1.002 })
            await rest(icon)

            (store.backdropKind, store.backdropURL) = kept
            try? FileManager.default.removeItem(at: picture)
            exit(failed ? 1 : 0)
        }
    }
}
