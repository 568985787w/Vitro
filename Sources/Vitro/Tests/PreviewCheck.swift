import AppKit
import CoreGraphics
import GlassRenderer
import IOSurface

extension SelfTest {
    /// --previewcheck [x.icon]: verifies the preview grid's fast paths:
    /// 1. Double-buffered 'RGhA' IOSurface pixel-square replication (`BlockSurfacePool`) matches `PreviewCanvasNSView.blocks`
    ///    bit for bit and ping-pongs its two surfaces without reallocating.
    /// 2. Batched single-pass Clear/Tinted live follow rendering (`GRRenderer.render(_:)`) matches fresh two-pass live
    ///    renders over moving picture backdrops across all four Mono appearances.
    static func runPreviewCheck() {
        if let problem = GRRenderer.loadProblem() { print("FAIL \(problem)"); exit(3) }
        var failed = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { failed += 1 }
            print("\(ok ? "ok" : "FAIL") \(name)\(detail.isEmpty ? "" : " (\(detail))")")
            fflush(stdout)
        }

        let iconPath = value("--previewcheck").flatMap { $0.hasPrefix("-") ? nil : $0 } ?? "Resources/AppIcon.icon"
        var doc: SceneDocument
        if let loaded = try? IconFile.read(URL(fileURLWithPath: iconPath)) {
            doc = loaded
        } else {
            doc = IconFile.newDocument()
            doc.groups = [GroupModel(name: "Shape", layers: [LayerModel(name: "Circle", kind: .shape, x: 512, y: 512, width: 560, height: 560, radius: 280)])]
        }
        doc.showCurrent()

        // 1. BlockSurfacePool bit-for-bit check against CGContext blocks(image, n) + double-buffer reuse.
        let engine = RenderEngine()
        if let small = engine.render(doc, scale: 32.0 / doc.previewCanvas.width, cached: true).image {
            let pool = BlockSurfacePool()
            let n = 7
            let s1 = pool.make(small, n)
            let s2 = pool.make(small, n)
            let s3 = pool.make(small, n)
            check("block surface double-buffering ping-pongs two IOSurfaces",
                  s1 != nil && s2 != nil && s3 != nil && s1 !== s2 && s1 === s3)
            if let s1, let ref = PreviewCanvasNSView.blocks(small, n), let refHalf = HalfImage(ref) {
                s1.lock(options: [.readOnly], seed: nil)
                let stride = s1.bytesPerRow / 2
                let base = s1.baseAddress.assumingMemoryBound(to: Float16.self)
                var maxDiff: Float = 0
                for y in 0..<refHalf.height {
                    for x in 0..<refHalf.width {
                        let o = y * stride + x * 4
                        let got = SIMD4<Float>(Float(base[o]), Float(base[o + 1]), Float(base[o + 2]), Float(base[o + 3]))
                        let d = got - refHalf.pixel(x, y)
                        maxDiff = max(maxDiff, max(abs(d.x), abs(d.y), abs(d.z), abs(d.w)))
                    }
                }
                s1.unlock(options: [.readOnly], seed: nil)
                check("block IOSurface matches CGContext blocks bit-for-bit", maxDiff == 0, String(format: "max %.6f", maxDiff))
            } else {
                check("block IOSurface and reference blocks created", false)
            }
        } else {
            check("small icon render succeeded", false)
        }

        // 2. Batched single-pass Clear/Tinted live follow vs fresh two-pass renderScene over shifted picture backdrops.
        if GRRenderer.liveProblem() == nil {
            let pic: CGImage = {
                let w = 240, h = 240
                let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: Rasterizer.sRGB, bitmapInfo: Rasterizer.bgra)!
                for y in 0..<h {
                    let t = CGFloat(y) / CGFloat(h)
                    ctx.setFillColor(CGColor(srgbRed: 0.15 + 0.75 * t, green: 0.65 - 0.4 * t, blue: 0.9 - 0.5 * t, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: y, width: w, height: 1))
                }
                ctx.setFillColor(CGColor(srgbRed: 0.98, green: 0.45, blue: 0.2, alpha: 1))
                ctx.fillEllipse(in: CGRect(x: 40, y: 50, width: 140, height: 140))
                return ctx.makeImage()!
            }()
            let monos: [Appearance] = [.clear, .clearDark, .tinted, .tintedDark]
            let engines = monos.map { _ in RenderEngine() }
            let scale = 40.0 / doc.previewCanvas.width
            func backdrop(_ shift: CGFloat) -> IconBackdrop {
                var b = IconBackdrop(color: CGColor(gray: 0.5, alpha: 1), picture: pic,
                                     pictureRect: CGRect(x: -200 - shift, y: -160 - shift * 0.5, width: 2200, height: 2200))
                b.space = CGColorSpace(name: CGColorSpace.displayP3)
                return b
            }
            // Warm initial cache entries (first render uses 2 passes).
            for (i, a) in monos.enumerated() {
                var d = doc; d.appearance = a; d.showCurrent()
                engines[i].iconBackdrop = backdrop(0)
                _ = engines[i].render(d, scale: scale, cached: true)
            }
            // Pan step: batched 1-pass renderScenes must hit gLiveCache for all 4 Mono appearances (0 finalizations).
            var scenes: [GRScene] = []
            for (i, a) in monos.enumerated() {
                var d = doc; d.appearance = a; d.showCurrent()
                if let s = engines[i].capturedScene(d, scale: scale) {
                    engines[i].updateBackdrop(backdrop(180), on: s, canvasWidth: d.previewCanvas.width)
                    scenes.append(s)
                }
            }
            var finalizes = 0
            GRSetFinalizeObserver { _, before in if before { finalizes += 1 } }
            let t0 = CFAbsoluteTimeGetCurrent()
            let batch = GRRenderer.render(scenes)
            let batchMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            GRSetFinalizeObserver(nil)
            check("batched live render produced all 4 Mono appearances", batch.count == 4 && !batch.contains(where: { $0 is NSNull }),
                  String(format: "%.1f ms for 4 tiles", batchMs))
            check("batched live render hit cache for Clear and Tinted without re-finalizing", finalizes == 0,
                  "finalizes \(finalizes)")
            var worstMean = 0.0, worstMax = 0.0
            for (i, a) in monos.enumerated() where i < batch.count && !(batch[i] is NSNull) {
                let got = batch[i] as! CGImage
                // The plate must visibly move, then agree with a newly built scene at the same position.
                var d0 = doc; d0.appearance = a; d0.showCurrent()
                let freshEngine = RenderEngine()
                freshEngine.iconBackdrop = backdrop(0)
                let unshifted = freshEngine.render(d0, scale: scale, cached: false).image
                if let x = HalfImage(got), let u = unshifted.flatMap(HalfImage.init), x.width == u.width, x.height == u.height {
                    var movedDiff = 0.0
                    for y in 0..<x.height {
                        for col in 0..<x.width {
                            let delta = x.pixel(col, y) - u.pixel(col, y)
                            movedDiff = max(movedDiff, Double(max(abs(delta.x), abs(delta.y), abs(delta.z))))
                        }
                    }
                    check("\(a.rawValue) batched 1-pass plate followed shifted backdrop", movedDiff > 0.02,
                          String(format: "change %.3f", movedDiff))
                }
                freshEngine.iconBackdrop = backdrop(180)
                let second = freshEngine.render(d0, scale: scale, cached: false).image
                if let second, let x = HalfImage(got), let y = HalfImage(second), x.width == y.width, x.height == y.height {
                    var sum = 0.0, top = 0.0
                    for row in 0..<x.height {
                        for col in 0..<x.width {
                            let delta = x.pixel(col, row) - y.pixel(col, row)
                            let e = Double(max(abs(delta.x), abs(delta.y), abs(delta.z), abs(delta.w)))
                            sum += e; top = max(top, e)
                        }
                    }
                    let mean = sum / Double(x.width * x.height)
                    worstMean = max(worstMean, mean); worstMax = max(worstMax, top)
                } else {
                    check("\(a.rawValue) fresh reference has matching dimensions", false)
                }
            }
            // RenderBox's specialised pipeline warms on the first draw in a process (see SelfTest.swift: up to 0.035 max).
            check("batched 1-pass plate matches fresh shifted render", worstMean < 0.002 && worstMax < 0.02,
                  String(format: "mean %.5f max %.4f", worstMean, worstMax))
        }
        exit(failed == 0 ? 0 : 1)
    }
}
