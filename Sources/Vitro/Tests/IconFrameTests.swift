import AppKit

extension IconFrame {
    /// `--framecheck X.icon --frameout folder`: exports without the icon shape and without the rim. Against the whole
    /// icon: the corners filled, everything inside unchanged, the rim options cut to the shape; in Dark no line where
    /// the shape's edge was, at several sizes and with a glass layer across that edge. Writes the images to `folder`.
    @MainActor static func runFrameCheck(_ input: String, folder: String) {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { fails += 1 } }
        let out = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        guard let doc = try? IconFile.read(URL(fileURLWithPath: input)) else { print("framecheck: cannot read \(input)"); exit(3) }
        let engine = RenderEngine()

        /// 8-bit sRGB pixels of a render (through the PNG, as a file holds it), top row first.
        func pixels(_ d: SceneDocument, _ a: Appearance, _ px: Int, _ frame: IconFrame?, _ name: String, platform: Platform? = nil) -> (w: Int, p: [UInt8])? {
            var settings = ExportSettings()
            settings.frame = frame
            let p = platform ?? d.platform
            let canvas = p == .watch ? Int(SceneDocument.watchCanvas) : Int(d.canvasWidth)
            let c = ExportColumn(id: "check", section: "", title: "", pixels: px, platform: p, device: nil, full: px == canvas, token: "")
            guard let image = IconSetExporter.render(d, a, c, rightToLeft: false, tint: d.tint, settings: settings, backdrop: nil, engine: engine) else { return nil }
            let url = out.appendingPathComponent("\(name)-\(a.token)-\(px).png")
            guard Rasterizer.writePNG(image, to: url), let back = Rasterizer.load(path: url.path),
                  let ctx = CGContext(data: nil, width: back.width, height: back.height, bitsPerComponent: 8, bytesPerRow: back.width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.draw(back, in: CGRect(x: 0, y: 0, width: back.width, height: back.height))
            guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            return (back.width, Array(UnsafeBufferPointer(start: data, count: back.width * back.height * 4)))
        }
        func alpha(_ i: (w: Int, p: [UInt8]), _ x: Int, _ y: Int) -> UInt8 { i.p[(y * i.w + x) * 4 + 3] }
        /// Largest and mean channel difference over a region (fractions of the width), and the share over 8 levels.
        func diff(_ a: (w: Int, p: [UInt8]), _ b: (w: Int, p: [UInt8]), from f0: Double = 0, to f1: Double = 1) -> (max: Int, mean: Double, over8: Double) {
            let w = a.w, x0 = Int(Double(w) * f0), x1 = Int(Double(w) * f1)
            var m = 0, sum = 0, n = 0, over = 0
            for y in x0..<x1 { for x in x0..<x1 {
                let i = (y * w + x) * 4
                let d = (0..<3).map { abs(Int(a.p[i + $0]) - Int(b.p[i + $0])) }.max()!
                m = max(m, d); sum += d; n += 1; if d > 8 { over += 1 }
            } }
            return (m, Double(sum) / Double(max(n, 1)), Double(over) / Double(max(n, 1)))
        }
        let none = IconFrame(shape: false, rimHighlights: false, rimEdges: false)

        // 1. The icon: corners filled, inside as the whole icon, in every appearance.
        for a in Appearance.allCases {
            guard let whole = pixels(doc, a, 512, nil, "whole"), let bare = pixels(doc, a, 512, none, "noshape") else { check(false, "\(a.title): rendered"); continue }
            let corners = [(0, 0), (511, 0), (0, 511), (511, 511)]
            check(corners.allSatisfy { alpha(whole, $0.0, $0.1) == 0 } && corners.allSatisfy { alpha(bare, $0.0, $0.1) == 255 },
                  "\(a.title): the whole icon's corners empty, without the shape filled")
            let inside = diff(whole, bare, from: 0.125, to: 0.875)
            check(inside.mean < 0.1 && inside.over8 == 0, String(format: "%@: inside as the whole icon (mean %.2f levels, %.1f%% over 8)", a.title, inside.mean, inside.over8 * 100))
        }

        // 2. The rim options: cut to the shape, inside unchanged, the edge different from the whole icon's.
        for (frame, what) in [(IconFrame(shape: true, rimHighlights: false, rimEdges: true), "no rim highlights"),
                              (IconFrame(shape: true, rimHighlights: true, rimEdges: false), "no rim dark edges"),
                              (IconFrame(shape: true, rimHighlights: false, rimEdges: false), "no rim")] {
            for a in [Appearance.default, .dark] {
                guard let whole = pixels(doc, a, 512, nil, "whole"), let cut = pixels(doc, a, 512, frame, what.replacingOccurrences(of: " ", with: "-")) else { continue }
                let inside = diff(whole, cut, from: 0.125, to: 0.875), all = diff(whole, cut)
                check(alpha(cut, 0, 0) == 0 && alpha(cut, 256, 256) == 255 && inside.over8 == 0 && all.max > 8,
                      String(format: "%@, %@: cut to the shape, inside unchanged (%.2f), the edge changed (largest %d levels)", what, a.title, inside.mean, all.max))
            }
        }

        // 3. Default and Dark, the background alone: without the shape it is the plain background everywhere, at every
        //    size (the plate's line was 20 levels over it at 512 px in Dark). The plain background: the icon drawn as a
        //    scene (no icon steps).
        var empty = doc
        empty.groups = []
        empty.showCurrent()
        for a in [Appearance.default, .dark] { for px in [64, 512, 1024] {
            guard let bare = pixels(empty, a, px, none, "background") else { check(false, "background \(px): rendered"); continue }
            engine.iconSteps = 0
            var d = empty; d.appearance = a; d.showCurrent()
            guard let plainImage = engine.render(d, scale: Double(px) / d.previewCanvas.width, cached: false).image else { check(false, "plain background \(px)"); continue }
            engine.iconSteps = 0x807
            let url = out.appendingPathComponent("plain-background-\(px).png")
            _ = Rasterizer.writePNG(plainImage, to: url)
            guard let back = Rasterizer.load(path: url.path), let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4,
                                                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  back.width == px else { check(false, "plain background \(px) read back"); continue }
            ctx.draw(back, in: CGRect(x: 0, y: 0, width: px, height: px))
            let plain = (px, Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: px * px * 4)))
            let all = diff(bare, plain)
            // (Up to 5 levels spread over the whole square: the plate's gradient steps against the plain background's.)
            check(all.max <= 8, "\(a.title) \(px) px, background alone: no line where the shape's edge was (largest \(all.max) levels from the plain background)")
        } }

        // 3b. A watch icon (a circle) without its shape: the square filled to every edge pixel, in Dark too.
        if let watch = pixels(empty, .dark, 400, none, "watch", platform: .watch) {
            let w = watch.w
            let edge = (0..<w).flatMap { i in [(i, 0), (i, w - 1), (0, i), (w - 1, i)] }
            check(edge.allSatisfy { alpha(watch, $0.0, $0.1) == 255 }, "watch, Dark, without the shape: every edge pixel filled")
        }

        // 4. Dark with a glass disc across the bottom-left corner of the shape's edge: written for a look, and the
        //    band against the image without the fix.
        if var g = doc.groups.first {
            var crossing = doc
            var l = LayerModel(name: "Disc", kind: .shape, x: 80, y: 944, width: 300, height: 300, radius: 0)
            l.shape = ShapeSpec(kind: .ellipse)
            l.fill = Fill(kind: .solid)
            l.fill.color = RGBA(r: 0.3, g: 0.6, b: 1)
            g.id = UUID()
            g.layers = [l]
            crossing.groups.append(g)
            crossing.showCurrent()
            if let fixed = pixels(crossing, .dark, 512, none, "crossing"), let whole = pixels(crossing, .dark, 512, nil, "crossing-whole") {
                let inside = diff(whole, fixed, from: 0.125, to: 0.875)
                check(inside.over8 == 0, String(format: "glass across the edge, Dark: inside as the whole icon (%.2f levels)", inside.mean))
            }
            // 4b. A white disc there, in Default and Dark (the Automator Application Stub's body): where the shape's edge
            //     crosses it, as the plain scene (the plate drew a grey arc over it in Default, up to 31 levels).
            crossing.groups[crossing.groups.count - 1].layers[0].fill.color = RGBA(r: 1, g: 1, b: 1)
            crossing.showCurrent()
            for a in [Appearance.default, .dark] {
                guard let fixed = pixels(crossing, a, 512, none, "white-disc") else { check(false, "white disc \(a.title): rendered"); continue }
                engine.iconSteps = 0
                var d = crossing; d.appearance = a; d.showCurrent()
                let plainImage = engine.render(d, scale: 512 / d.previewCanvas.width, cached: false).image
                engine.iconSteps = 0x807
                let url = out.appendingPathComponent("white-disc-plain-\(a.token).png")
                guard let plainImage, Rasterizer.writePNG(plainImage, to: url), let back = Rasterizer.load(path: url.path), back.width == 512,
                      let ctx = CGContext(data: nil, width: 512, height: 512, bitsPerComponent: 8, bytesPerRow: 512 * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                    check(false, "white disc \(a.title): plain scene"); continue
                }
                ctx.draw(back, in: CGRect(x: 0, y: 0, width: 512, height: 512))
                let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
                // The bottom-left corner, where the disc crosses the edge (top row first: rows 400…511, columns 0…111).
                var largest = 0
                for y in 400..<512 { for x in 0..<112 {
                    let i = (y * 512 + x) * 4
                    largest = max(largest, (0..<3).map { abs(Int(fixed.p[i + $0]) - Int(p[i + $0])) }.max()!)
                } }
                check(largest <= 8, "white disc across the edge, \(a.title): no line over it (largest \(largest) levels from the plain scene)")
            }
        }

        // 5. Settings saved before the frame option still read, as the whole frame.
        let old = #"{"cells":["default|full"],"custom":"","vitroEffects":true,"direction":"leftToRight","clearOnBackdrop":false,"macShadow":false,"subfolders":false,"overview":false,"icns":false}"#
        let read = try? JSONDecoder().decode(ExportSettings.self, from: Data(old.utf8))
        check(read != nil && read?.frame == nil, "export settings saved before the frame option read as the whole frame")

        print(fails == 0 ? "framecheck: all passed (\(out.path))" : "framecheck: \(fails) failed")
        exit(fails == 0 ? 0 : 1)
    }
}
