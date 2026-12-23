import AppKit
import GlassRenderer
import UniformTypeIdentifiers

/// --explode file.icon outdir: the exploded view's renderer without a window. Writes the flat stack beside the canvas's
/// render, a few views and a turn as a GIF, and prints how close the flat stack is and the time per view. (Its pictures
/// are Default's and Dark's; `VITRO_APPEARANCE`, `VITRO_BACKDROP`.)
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
        func parts(_ f: ExplodedRenderer.Frame) -> String { String(format: "%.1f ms (measuring %.1f, the view %.1f, of that GPU %.1f)", f.totalMs, f.prepareMs, f.composeMs, f.gpuMs) }

        do {   // flat and together, the planes should give back the icon as the canvas renders it
            let scale = 0.5, size = CGSize(width: doc.previewCanvas.width * scale, height: doc.previewCanvas.height * scale)
            func flat(_ depths: [Double]) -> ExplodedRenderer.Request {
                let p = ExplodeProjection(canvas: doc.previewCanvas, k: scale, center: CGPoint(x: size.width / 2, y: size.height / 2), yaw: 0, pitch: 0, spacing: 0, depths: depths, distance: 1e9)
                return ExplodedRenderer.Request(document: doc, projection: p, viewport: size, scale: scale, stage: CGColor(gray: 0.36, alpha: 1))
            }
            // on the same stage, through the same Core Image path as the stack's picture
            guard let canvas = RenderEngine().render(doc, scale: scale, cached: false).image,
                  let reference = renderer.picture(ExplodedRenderer.Frame(slots: [0], images: [CIImage(cgImage: canvas)]), flat([0])) else { print("explode: no canvas picture"); return }
            _ = Rasterizer.writePNG(reference, to: dir.appendingPathComponent("flat-reference.png"))
            for (name, rest) in [("flat", 0.0), ("flat-rest", 1.0)] {
                var r = flat(depths)
                r.measuresRest = rest > 0
                r.rest = rest
                let frame = renderer.render(r)
                guard let picture = renderer.picture(frame, r) else { continue }
                _ = Rasterizer.writePNG(picture, to: dir.appendingPathComponent("\(name).png"))
                print(String(format: "%@ vs the canvas's render: mean diff %.4f; %@", name, meanDifference(picture, reference), parts(frame)))
            }
        }
        if arguments.contains("--flatonly") { return }
        for scale in [0.5, 0.75] {
            for (name, yaw, pitch) in [("left", -28.0, 16.0), ("right", 30.0, -10.0), ("side", -55.0, 10.0), ("steep", 70.0, 5.0)] {
                let r = request(yaw: yaw, pitch: pitch, spacing: 110, scale: scale)
                let first = renderer.render(r), frame = renderer.render(r)
                print("scale \(scale), \(name), \(count) planes: \(parts(frame)), first \(parts(first))")
                if scale == 0.75, let p = renderer.picture(frame, r) { _ = Rasterizer.writePNG(p, to: dir.appendingPathComponent("\(name).png")) }
            }
        }
        do {   // a long turn at the view's resolution: does a frame get slower over time?
            var times: [Double] = []
            for f in 0..<240 {
                var r = request(yaw: -28 + 30 * sin(Double(f) / 120 * 4.5), pitch: 16, spacing: 110, scale: 1, size: CGSize(width: 1400, height: 1500))
                r.moving = true
                times.append(autoreleasepool { renderer.render(r).totalMs })
            }
            print(String(format: "long turn: median %.1f ms a frame; per 20 frames: ", median(Array(times.dropFirst(20))))
                  + stride(from: 0, to: 240, by: 20).map { String(format: "%.1f", times[$0..<($0 + 20)].reduce(0, +) / 20) }.joined(separator: " "))
        }
        do {   // the light turning, and then at rest
            var times: [Double] = [], frame = ExplodedRenderer.Frame()
            for f in 0..<30 {
                var r = request(yaw: -28, pitch: 16, spacing: 110, scale: 1, size: CGSize(width: 1400, height: 1500))
                r.document.lightAngle = 0.01 + Double(min(f, 28)) * 0.05
                r.moving = f < 29
                frame = autoreleasepool { renderer.render(r) }
                times.append(frame.totalMs)
                for (name, wanted) in [("light-moving", f == 28), ("light-rest", f == 29)] where wanted {
                    if let p = renderer.picture(frame, r) { _ = Rasterizer.writePNG(p, to: dir.appendingPathComponent("\(name).png")) }
                }
            }
            print(String(format: "light turning: median %.1f ms a frame; at rest: ", median(Array(times[3..<29]))) + parts(frame))
        }
        if arguments.contains("--times") { return }
        let frames = 40
        if let gif = CGImageDestinationCreateWithURL(dir.appendingPathComponent("turn.gif") as CFURL, UTType.gif.identifier as CFString, frames, nil) {
            CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
            for f in 0..<frames {
                let s = Double(f) / Double(frames - 1)
                let r = request(yaw: -40 + 80 * (0.5 - 0.5 * cos(2 * .pi * s)), pitch: 12, spacing: 110, scale: 0.5, size: CGSize(width: 800, height: 600))
                if let p = renderer.picture(renderer.render(r), r) {
                    CGImageDestinationAddImage(gif, p, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.05]] as CFDictionary)
                }
            }
            CGImageDestinationFinalize(gif)
        }
        print("wrote \(dir.path)")
    }
}
