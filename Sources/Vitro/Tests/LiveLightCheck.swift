import AppKit
import GlassRenderer

// --livelightcheck: a live Clear or Tinted tile given another light in place (GRLiveTile.setLightAngle) draws as a tile
// made at that light does. The preview turns its live tiles this way while the light is dragged, rather than
// finalizing a new icon for each step (each stays in memory).
extension SelfTest {
    static func runLiveLightCheck() {
        if let problem = GRRenderer.liveProblem() { print("FAIL \(problem)"); exit(3) }
        var failed = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { failed += 1 }
            print("\(ok ? "ok" : "FAIL") \(name)\(detail.isEmpty ? "" : " (\(detail))")")
            fflush(stdout)
        }
        let path = value("--livelightcheck").flatMap { $0.hasPrefix("-") ? nil : $0 } ?? "Resources/AppIcon.icon"
        var doc = (try? IconFile.read(URL(fileURLWithPath: path))) ?? IconFile.newDocument()
        doc.showCurrent()
        let points = 128.0
        let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.45, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let backdrop = ctx.makeImage()!

        func pixels(_ image: CGImage) -> [UInt8] {
            let w = image.width, h = image.height
            var out = [UInt8](repeating: 0, count: w * h * 4)
            let c = CGContext(data: &out, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return out
        }
        func diff(_ a: [UInt8], _ b: [UInt8]) -> (mean: Double, max: Int) {
            var sum = 0, most = 0
            for i in 0..<min(a.count, b.count) { let d = abs(Int(a[i]) - Int(b[i])); sum += d; most = max(most, d) }
            return (Double(sum) / Double(max(1, a.count)), most)
        }

        for appearance in [Appearance.clear, .tinted] {
            var from = doc, to = doc
            from.appearance = appearance; to.appearance = appearance
            from.lightAngle = 0.3; to.lightAngle = 2.4
            to.lightIntensity = max(0.2, doc.lightIntensity * 0.6)
            let engine = RenderEngine()
            guard let turned = engine.liveTile(from, points: points, scale: 1)?.tile,
                  let fresh = RenderEngine().liveTile(to, points: points, scale: 1)?.tile else { check("\(appearance.rawValue) live tiles", false); continue }
            for t in [turned, fresh] { t.setBackdrop(backdrop, rect: CGRect(x: -10, y: -10, width: points + 20, height: points + 20)) }
            guard let before = drawLayer(turned.layer, points: points, margin: 0).map(pixels) else { check("\(appearance.rawValue) drawn", false); continue }
            turned.setLightAngle(to.lightAngle, intensity: to.lightIntensity)
            guard let after = drawLayer(turned.layer, points: points, margin: 0).map(pixels),
                  let made = drawLayer(fresh.layer, points: points, margin: 0).map(pixels) else { check("\(appearance.rawValue) drawn", false); continue }
            let moved = diff(before, made), same = diff(after, made)
            check("\(appearance.rawValue): the light shows (old light against new)", moved.mean > 0.3, String(format: "mean %.2f max %d", moved.mean, moved.max))
            check("\(appearance.rawValue): turned in place draws as made at that light", same.mean < 0.05 && same.max <= 3,
                  String(format: "mean %.3f max %d", same.mean, same.max))
        }
        print(failed == 0 ? "live light check: all ok" : "live light check: \(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }
}
