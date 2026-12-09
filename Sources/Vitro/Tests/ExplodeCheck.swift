import AppKit
import GlassRenderer
import UniformTypeIdentifiers

/// --explode file.icon outdir: the exploded view's renderer without a window. Writes a few views, a turn as a GIF,
/// the planes of one view, and prints the time per view and per plane.
extension SelfTest {
    /// Mean absolute difference per channel (0–1) of two images drawn into 8-bit sRGB.
    static func meanDifference(_ a: CGImage, _ b: CGImage) -> Double {
        let w = min(a.width, b.width), h = min(a.height, b.height)
        func bytes(_ im: CGImage) -> [UInt8] {
            var d = [UInt8](repeating: 0, count: w * h * 4)
            d.withUnsafeMutableBytes { p in
                let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: Rasterizer.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.draw(Rasterizer.sdr(im), in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            return d
        }
        let x = bytes(a), y = bytes(b)
        var sum = 0
        for i in x.indices { sum += abs(Int(x[i]) - Int(y[i])) }
        return Double(sum) / Double(max(x.count, 1)) / 255
    }

    static func runExplodeCheck() {
        guard let i = arguments.firstIndex(of: "--explode"), i + 2 < arguments.count,
              var doc = try? IconFile.read(URL(fileURLWithPath: arguments[i + 1])) else { print("--explode file.icon outdir"); exit(2) }
        if let name = LaunchEnvironment.values["VITRO_APPEARANCE"], let a = Appearance(rawValue: name) {   // another appearance
            doc.appearance = a
            doc.showCurrent()
        }
        if LaunchEnvironment.values["VITRO_NOSHADOW"] != nil { for g in doc.groups.indices { doc.groups[g].shadow = .off } }   // shadows off, for comparison
        let dir = URL(fileURLWithPath: arguments[i + 2])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let renderer = ExplodedRenderer()
        let viewport = CGSize(width: 1600, height: 1200)
        let depths = ExplodedRenderer.layout(of: doc).map(\.depth)
        let count = ExplodedRenderer.planes(of: doc).count + 1
        func request(yaw: Double, pitch: Double, spacing: Double, scale: Double, size: CGSize = viewport) -> ExplodedRenderer.Request {
            let canvas = doc.previewCanvas
            let k = 0.55 * size.height / canvas.height
            let p = ExplodeProjection(canvas: canvas, k: k, center: CGPoint(x: size.width / 2, y: size.height / 2),
                                      yaw: yaw * .pi / 180, pitch: pitch * .pi / 180, spacing: spacing * size.height / 1200,
                                      depths: depths, distance: 3.2 * max(canvas.width, canvas.height) * k)
            var r = ExplodedRenderer.Request(document: doc, projection: p, viewport: size, scale: scale, stage: CGColor(gray: 0.36, alpha: 1))
            if let picture = backdrop {   // VITRO_BACKDROP: a picture behind everything, filling the view
                r.stageRect = BackdropPicture.fill(CGSize(width: picture.image.width, height: picture.image.height), in: CGRect(origin: .zero, size: size))
                r.stageImage = BackdropPicture.surfaceImage(picture.image, pixels: r.stageRect.size)   // as the view does
            }
            return r
        }
        let backdrop = LaunchEnvironment.values["VITRO_BACKDROP"].flatMap { BackdropPicture.load(URL(fileURLWithPath: $0), dark: doc.appearance.isDark) }
        func median(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.sorted()[v.count / 2] }

        if arguments.contains("--turnonly") {   // only the long turn below, and why each live plane is live: one line to sort by
            var times: [Double] = []
            var last = ExplodedRenderer.Frame()
            let t0 = CFAbsoluteTimeGetCurrent()
            for f in 0..<240 {
                var r = request(yaw: -28 + 30 * sin(Double(f) / 120 * 4.5), pitch: 16, spacing: 110, scale: 1, size: CGSize(width: 1400, height: 1500))
                r.parallel = true
                r.baked = true
                let t = CFAbsoluteTimeGetCurrent()
                last = renderer.render(r, surfaces: true)
                times.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
            }
            let steady = Array(times[40...]).sorted()
            let mean = steady.reduce(0, +) / Double(steady.count)
            let kinds = renderer.planeKinds()
            let adding = ExplodedRenderer.additive(doc)
            var reasons: [String] = []
            for slot in ExplodedRenderer.layout(of: doc) where slot.group >= 0 && !slot.shadow {
                let g = doc.groups[slot.group], l = g.layers[slot.layer]
                guard let k = kinds[l.id], !k.still, !adding.contains(l.id) else { continue }
                var why: [String] = []
                if l.glass && g.refractionOn { why.append("refraction") }
                if l.glass && g.blurOn { why.append("blur") }
                if g.blendMode != .normal { why.append("group \(g.blendMode.title)") }
                if l.blendMode != .normal { why.append("layer \(l.blendMode.title)") }
                if why.isEmpty { why.append(l.glass ? "glass" : "other") }
                reasons.append("\(l.name) [\(why.joined(separator: ", ")); error \(String(format: "%.3f", k.error))]")
            }
            print(String(format: "TURN\t%@\t%d\t%d\t%d\t%d\t%.1f\t%.1f\t%.1f\t%.0f\t%@", URL(fileURLWithPath: arguments[i + 1]).deletingPathExtension().lastPathComponent,
                         count - 1, last.dynamic, last.replayed, adding.count, steady[steady.count / 2], mean, steady[steady.count * 9 / 10], times[0],
                         reasons.joined(separator: "; ")))
            print(String(format: "turn: %.1f s in all", CFAbsoluteTimeGetCurrent() - t0))
            return
        }
        do {   // flat and together, the planes should give back the icon as the canvas renders it
            let scale = 0.5, size = CGSize(width: doc.previewCanvas.width * scale, height: doc.previewCanvas.height * scale)
            let p = ExplodeProjection(canvas: doc.previewCanvas, k: scale, center: CGPoint(x: size.width / 2, y: size.height / 2),
                                      yaw: 0, pitch: 0, spacing: 0, depths: depths, distance: 1e9)
            var r = ExplodedRenderer.Request(document: doc, projection: p, viewport: size, scale: scale, stage: CGColor(gray: 0.36, alpha: 1))
            r.residual = true
            let t = CFAbsoluteTimeGetCurrent()
            let flatFrame = renderer.render(r, surfaces: false)
            let flatMs = (CFAbsoluteTimeGetCurrent() - t) * 1000
            let flat = renderer.picture(flatFrame, r)!
            let slots = ExplodedRenderer.layout(of: doc)
            print("planes: " + flatFrame.ids.enumerated().map { n, id in
                let s = slots.first { $0.id == id }!
                return "\(n) " + (s.group < 0 ? "background" : doc.groups[s.group].layers[s.layer].name + (s.shadow ? " shadow" : ""))
            }.joined(separator: ", "))
            let missing = slots.filter { s in !flatFrame.ids.contains(s.id) }
            if !missing.isEmpty { print("planes that drew nothing: " + missing.map { $0.group < 0 ? "background" : doc.groups[$0.group].layers[$0.layer].name + ($0.shadow ? " shadow" : "") }.joined(separator: ", ")) }
            for (n, image) in flatFrame.images.enumerated() {   // each plane on its own
                if let im = renderer.picture(ExplodedRenderer.Frame(images: [image]), r) { _ = Rasterizer.writePNG(im, to: dir.appendingPathComponent("plane-\(n).png")) }
            }
            let e = RenderEngine()
            // on the same stage, through the same Core Image path as the planes' picture
            let reference = renderer.picture(ExplodedRenderer.Frame(images: [CIImage(cgImage: e.render(doc, scale: scale, cached: false).image!)]),
                                             ExplodedRenderer.Request(document: doc, projection: ExplodeProjection(canvas: doc.previewCanvas, k: scale, center: CGPoint(x: size.width / 2, y: size.height / 2), yaw: 0, pitch: 0, spacing: 0, depths: [0], distance: 1e9),
                                                                      viewport: size, scale: scale, stage: CGColor(gray: 0.36, alpha: 1)))!
            _ = Rasterizer.writePNG(flat, to: dir.appendingPathComponent("flat.png"))
            _ = Rasterizer.writePNG(reference, to: dir.appendingPathComponent("flat-reference.png"))
            print(String(format: "flat planes vs the canvas render: mean diff %.4f", meanDifference(flat, reference)))
            if let res = flatFrame.residual {   // with the residual plane over them, as the view shows the flat stack
                if let alone = renderer.picture(ExplodedRenderer.Frame(images: [res.image]), r) { _ = Rasterizer.writePNG(alone, to: dir.appendingPathComponent("residual.png")) }
                var with = flatFrame
                with.images.append(res.image)
                with.slots.append(slots.count - 1)
                if let w = renderer.picture(with, r) {
                    _ = Rasterizer.writePNG(w, to: dir.appendingPathComponent("flat-residual.png"))
                    print(String(format: "flat planes with the residual plane vs the canvas render: mean diff %.4f (first frame %.0f ms)", meanDifference(w, reference), flatMs))
                }
                // Made again from a frame that is not flat (an extra pass of the planes laid flat), as when leaving.
                let fresh = ExplodedRenderer()
                var q = request(yaw: -28, pitch: 16, spacing: 110, scale: scale)
                q.residual = true
                let t2 = CFAbsoluteTimeGetCurrent()
                if let res2 = fresh.render(q, surfaces: false).residual {
                    var w2 = flatFrame
                    w2.images.append(res2.image)
                    w2.slots.append(slots.count - 1)
                    if let w = renderer.picture(w2, r) {
                        print(String(format: "   residual made from a turned view: vs the canvas render %.4f (frame %.0f ms)", meanDifference(w, reference), (CFAbsoluteTimeGetCurrent() - t2) * 1000))
                    }
                }
                // Entering as the view does (flat, moving: replays), on a fresh renderer, with and without the residual.
                var times: [String] = []
                for withResidual in [false, true] {
                    var e = r
                    e.parallel = true; e.baked = true; e.residual = withResidual
                    let fresh = ExplodedRenderer(), t = CFAbsoluteTimeGetCurrent()
                    _ = fresh.render(e, surfaces: true)
                    let first = (CFAbsoluteTimeGetCurrent() - t) * 1000, t1 = CFAbsoluteTimeGetCurrent()
                    _ = fresh.render(e, surfaces: true)
                    times.append(String(format: "%@ %.0f ms, next %.0f ms", withResidual ? "with" : "without", first, (CFAbsoluteTimeGetCurrent() - t1) * 1000))
                }
                print("   entering, first frame: " + times.joined(separator: "; "))
            } else {
                print("no residual plane")
            }
        }
        if LaunchEnvironment.values["VITRO_LIGHTTEST"] != nil {   // a frame after the light turns, and is it right?
            var r = request(yaw: -28, pitch: 16, spacing: 110, scale: 1, size: CGSize(width: 1400, height: 1500))
            r.baked = true; r.parallel = true; r.backdropDetail = 0.5
            _ = renderer.render(r, surfaces: true)
            _ = renderer.render(r, surfaces: true)
            var times: [String] = []
            for k in 1...6 {
                r.document.lightAngle = doc.lightAngle + Double(k) * 0.2
                let t = CFAbsoluteTimeGetCurrent()
                _ = renderer.render(r, surfaces: true)
                times.append(String(format: "%.0f", (CFAbsoluteTimeGetCurrent() - t) * 1000))
                if k == 6 {   // relit planes against planes made afresh under this light (moving: replays; still: renderer)
                    for baked in [true, false] {
                        var q = r
                        q.baked = baked; q.parallel = baked
                        let fresh = ExplodedRenderer()
                        _ = fresh.render(q, surfaces: true)
                        let a = renderer.picture(renderer.render(q, surfaces: true), q), b = fresh.picture(fresh.render(q, surfaces: true), q)
                        if let a, let b { print(String(format: "   relit vs made afresh (%@): mean diff %.4f", baked ? "moving" : "still", meanDifference(a, b))) }
                    }
                }
            }
            print("frames after the light turns, ms: " + times.joined(separator: " "))
            return
        }
        if arguments.contains("--flatonly") { return }
        if LaunchEnvironment.values["VITRO_SHAPECHECK"] != nil, doc.appearance.isMono {
            // Clear/Tinted as the canvas shows them (planes blended over an icon backdrop): how much of each plane lies
            // outside the icon's shape (the plate's plane), as a share of the plane's own coverage.
            var r = request(yaw: 0, pitch: 0, spacing: 0, scale: 0.5)
            r.iconBackdrop = IconBackdrop(color: CGColor(gray: 0.5, alpha: 1))
            r.stage = CGColor(gray: 0.5, alpha: 1)   // the same grey all round (the plate shows the stage behind it)
            let fr = renderer.render(r, surfaces: true)
            let layout = ExplodedRenderer.layout(of: doc)
            func alpha(_ s: IOSurface?) -> [Float]? {
                guard let s, let im = renderer.image(of: s) else { return nil }
                let p = FloatPixels(im)
                return stride(from: 3, to: p.p.count, by: 4).map { p.p[$0] }
            }
            guard let bi = fr.slots.firstIndex(of: 0), let plate = alpha(fr.surfaces[bi]) else { print("shapecheck: no plate"); return }
            for (n, slot) in fr.slots.enumerated() where slot != 0 {
                let sl = layout[slot]
                if let surface = fr.surfaces[n], let im = renderer.image(of: surface) {   // the plane as the view gets it
                    _ = Rasterizer.writePNG(im, to: dir.appendingPathComponent("shape-plane-\(n).png"))
                }
                guard let a = alpha(fr.surfaces[n]), a.count == plate.count else { continue }
                var outside: Float = 0, all: Float = 0
                for i in a.indices { all += a[i]; if plate[i] < 0.01 { outside += a[i] } }
                print(String(format: "shapecheck %@: %.2f %% of it outside the icon", doc.groups[sl.group].layers[sl.layer].name + (sl.shadow ? " shadow" : ""), all > 0 ? outside / all * 100 : 0))
            }
            // The planes laid flat and blended as the view blends them, against the canvas's Clear render over the same
            // backdrop: the 3D view's Clear as it would look flat, without a window.
            let grey = CGColor(gray: 0.5, alpha: 1)
            let size = CGSize(width: doc.previewCanvas.width * 0.5, height: doc.previewCanvas.height * 0.5)
            let rest = fr.slots.indices.filter { fr.slots[$0] != 0 }.compactMap { fr.surfaces[$0] }
            if let flat = GRRenderer.compositeClearBackground(grey, plate: fr.surfaces[bi], planes: rest, filter: fr.blendFilter, size: size) {
                let engine = RenderEngine()
                engine.iconBackdrop = IconBackdrop(color: grey)
                if let drawn = engine.render(doc, scale: 0.5, cached: false).image, let ctx = Rasterizer.context(size.width, size.height) {
                    // Over the same grey as the planes' frame: outside the icon the render is transparent.
                    ctx.setFillColor(grey)
                    ctx.fill(CGRect(origin: .zero, size: size))
                    ctx.draw(drawn, in: CGRect(origin: .zero, size: size))
                    guard let canvas = ctx.makeImage() else { return }
                    _ = Rasterizer.writePNG(flat, to: dir.appendingPathComponent("clear-3d-flat.png"))
                    _ = Rasterizer.writePNG(canvas, to: dir.appendingPathComponent("clear-2d.png"))
                    print(String(format: "shapecheck flat 3D vs 2D Clear: mean diff %.4f", meanDifference(flat, canvas)))
                }
            }
            return
        }
        if LaunchEnvironment.values["VITRO_APPMOVE"] != nil {   // a turn as the view makes it: still, then moving frames, then still
            var last: ExplodedRenderer.Request?
            let ms = Double(LaunchEnvironment.values["VITRO_APPMOVE"] ?? "") ?? 0.75   // plane pixels per canvas unit
            _ = renderer.render(request(yaw: -28, pitch: 16, spacing: 110, scale: ms), surfaces: true)
            for f in 1...8 {
                var r = request(yaw: -28 + Double(f) * 5, pitch: 16, spacing: 110 + Double(f) * 6, scale: ms)
                r.baked = true; r.parallel = true; r.backdropDetail = 0.5
                let fr = renderer.render(r, surfaces: true)
                if f == 8, let p = renderer.picture(fr, r) { _ = Rasterizer.writePNG(p, to: dir.appendingPathComponent("move-moving.png")); print("moving frame: \(fr.replayed) of \(fr.dynamic) replayed") }
                if f == 8 || f == 1 {   // each plane as the view gets it (IOSurface, masked for live planes) against its recipe
                    let layout = ExplodedRenderer.layout(of: doc)
                    for (n, image) in fr.images.enumerated() {
                        let sl = layout[fr.slots[n]]
                        let name = sl.group < 0 ? "background" : doc.groups[sl.group].layers[sl.layer].name + (sl.shadow ? " shadow" : "")
                        guard let s = fr.surfaces[n], let shown = renderer.image(of: s),
                              let recipe = renderer.picture(ExplodedRenderer.Frame(images: [image]), ExplodedRenderer.Request(
                                document: doc, projection: ExplodeProjection(canvas: doc.previewCanvas, k: ms, center: CGPoint(x: doc.previewCanvas.width * ms / 2, y: doc.previewCanvas.height * ms / 2),
                                                                             yaw: 0, pitch: 0, spacing: 0, depths: [0], distance: 1e9),
                                viewport: CGSize(width: shown.width, height: shown.height), scale: ms, stage: CGColor(gray: 0, alpha: 0))) else { continue }
                        let mask = fr.masks.indices.contains(n) ? fr.masks[n] : nil
                        print(String(format: "  frame %d plane %@: surface vs recipe %.4f%@", f, name, meanDifference(shown, recipe), mask != nil ? " (masked live plane)" : ""))
                        if f == 8 && name.contains("screen") && !name.contains("shadow") {
                            _ = Rasterizer.writePNG(shown, to: dir.appendingPathComponent("screen-surface.png"))
                            _ = Rasterizer.writePNG(recipe, to: dir.appendingPathComponent("screen-recipe.png"))
                            if let m = mask, let mi = renderer.image(of: m) { _ = Rasterizer.writePNG(mi, to: dir.appendingPathComponent("screen-mask.png")) }
                        }
                    }
                }
                last = r
            }
            if var r = last {
                r.baked = false; r.parallel = false; r.backdropDetail = 1
                let fr = renderer.render(r, surfaces: true)
                if let p = renderer.picture(fr, r) { _ = Rasterizer.writePNG(p, to: dir.appendingPathComponent("move-still.png")) }
            }
            print("wrote move-moving.png and move-still.png")
            return
        }
        for scale in [0.5, 0.75] {
            var totals: [Double] = [], renders: [Double] = [], parts: [String] = []
            for (name, yaw, pitch) in [("left", -28.0, 16.0), ("right", 30.0, -10.0), ("side", -55.0, 10.0), ("steep", 70.0, 5.0)] {
                let r = request(yaw: yaw, pitch: pitch, spacing: 110, scale: scale)
                var frame = renderer.render(r, surfaces: true)
                for _ in 0..<3 { frame = renderer.render(r, surfaces: true); totals.append(frame.totalMs); renders.append(frame.renderMs) }
                parts.append(String(format: "%@: %d of %d planes rendered for the view · prepare %.1f behind %.1f renderer %.1f cut+surface %.1f", name, frame.dynamic, count - 1,
                                    frame.maskMs, frame.behindMs, frame.renderMs, frame.cutMs))
                if scale == 0.75, name == "left", let s = frame.surfaces.last ?? nil, let shown = renderer.image(of: s),
                   let recipe = renderer.picture(ExplodedRenderer.Frame(images: [frame.images.last!]), ExplodedRenderer.Request(
                    document: doc, projection: ExplodeProjection(canvas: doc.previewCanvas, k: 0.75, center: CGPoint(x: doc.previewCanvas.width * 0.375, y: doc.previewCanvas.height * 0.375),
                                                                 yaw: 0, pitch: 0, spacing: 0, depths: [0], distance: 1e9),
                    viewport: CGSize(width: shown.width, height: shown.height), scale: scale, stage: CGColor(gray: 0, alpha: 0))) {
                    // the top plane as the view gets it (IOSurface) against its recipe drawn flat: the same way up?
                    print(String(format: "   top plane surface vs recipe: mean diff %.4f", meanDifference(shown, recipe)))
                }
                if scale == 0.75, let p = renderer.picture(frame, r) { _ = Rasterizer.writePNG(p, to: dir.appendingPathComponent("\(name).png")) }
                if let exact = renderer.picture(frame, r) {   // the same view replayed from the planes' measured response
                    var rb = r
                    rb.baked = true
                    if LaunchEnvironment.values["VITRO_APPMOVE"] != nil {   // as the view asks while it moves
                        rb.parallel = true; rb.backdropDetail = 0.5
                    }
                    var bf = renderer.render(rb, surfaces: true)
                    var times: [Double] = []
                    for _ in 0..<3 { bf = renderer.render(rb, surfaces: true); times.append(bf.totalMs) }
                    if let replayed = renderer.picture(bf, rb) {
                        if scale == 0.75 { _ = Rasterizer.writePNG(replayed, to: dir.appendingPathComponent("\(name)-baked.png")) }
                        parts.append(String(format: "%@ replayed: %d of %d live planes · all planes %.1f ms (renderer path %.1f) · picture vs the renderer's: mean diff %.4f",
                                            name, bf.replayed, bf.dynamic, median(times), frame.totalMs, meanDifference(replayed, exact)))
                    }
                }
            }
            print(String(format: "scale %.2f, %d planes: all planes %.1f ms (renderer %.1f ms)", scale, count, median(totals), median(renders)))
            for p in parts { print("   " + p) }
        }
        do {   // a long turn at the view's resolution: does a frame get slower over time?
            var times: [Double] = [], parts = [0.0, 0.0, 0.0, 0.0]
            let detail = Double(LaunchEnvironment.values["VITRO_DETAIL"] ?? "1") ?? 1
            let turnScale = Double(LaunchEnvironment.values["VITRO_TURNSCALE"] ?? "1") ?? 1
            for f in 0..<240 {
                var r = request(yaw: -28 + 30 * sin(Double(f) / 120 * 4.5), pitch: 16, spacing: 110, scale: turnScale, size: CGSize(width: 1400, height: 1500))
                r.backdropDetail = detail
                r.parallel = LaunchEnvironment.values["VITRO_SERIAL"] == nil
                r.baked = LaunchEnvironment.values["VITRO_NOBAKE"] == nil
                let t = CFAbsoluteTimeGetCurrent()
                let fr = renderer.render(r, surfaces: true)
                times.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
                if f >= 20 { parts[0] += fr.maskMs; parts[1] += fr.behindMs; parts[2] += fr.renderMs; parts[3] += fr.cutMs }
            }
            print(String(format: "long turn parts per frame: prepare %.1f behind %.1f renderer %.1f cut+surface %.1f", parts[0] / 220, parts[1] / 220, parts[2] / 220, parts[3] / 220))
            print("long turn (scale 1, surfaces), ms per 20 frames: " + stride(from: 0, to: 240, by: 20).map { String(format: "%.0f", times[$0..<($0 + 20)].reduce(0, +) / 20) }.joined(separator: " "))
        }
        let frames = 40
        if let gif = CGImageDestinationCreateWithURL(dir.appendingPathComponent("turn.gif") as CFURL, UTType.gif.identifier as CFString, frames, nil) {
            CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
            for f in 0..<frames {
                let s = Double(f) / Double(frames - 1)
                let r = request(yaw: -40 + 80 * (0.5 - 0.5 * cos(2 * .pi * s)), pitch: 12, spacing: 110, scale: 0.5, size: CGSize(width: 800, height: 600))
                if let p = renderer.picture(renderer.render(r, surfaces: false), r) {
                    CGImageDestinationAddImage(gif, p, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.05]] as CFDictionary)
                }
            }
            CGImageDestinationFinalize(gif)
        }
        print("wrote \(dir.path)")
    }
}
