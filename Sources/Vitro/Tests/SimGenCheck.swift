import AppKit
import GlassRenderer

/// --simgen [runtime name, default 26.5] [--save dir]: each layered app icon of a simulator runtime rendered by this
/// Mac's IconRendering in design generation 26 and 27, against the runtime's own pre-rendered flat icon (compiled when
/// the runtime was built: that system's own render, Default only). Mean RGB difference in levels over the icon's
/// inside (where the render is opaque), at 256 px.
extension SelfTest {
    static func runSimGenCheck() {
        let want = arguments.drop { $0 != "--simgen" }.dropFirst().first { !$0.hasPrefix("-") } ?? "26.5"
        guard let r = SimulatorIcons.runtimes().first(where: { $0.name.hasSuffix(want) }) else { print("no runtime \(want)"); return }
        let save = value("--save").map { URL(fileURLWithPath: $0) }
        if let save { try? FileManager.default.createDirectory(at: save, withIntermediateDirectories: true) }
        let side = 256
        func pixels(_ im: CGImage) -> [UInt8] {
            var px = [UInt8](repeating: 0, count: side * side * 4)
            let ctx = CGContext(data: &px, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.interpolationQuality = .high
            ctx.draw(Rasterizer.sdr(im), in: CGRect(x: 0, y: 0, width: side, height: side))
            return px
        }
        var totals = (g26: 0.0, g27: 0.0, n: 0), wins26 = 0
        print("\(r.name) (\(r.build)): app, gen 26 vs its own render, gen 27 vs its own render (levels)")
        for app in SimulatorIcons.apps(in: r).apps where app.layered && app.stack == nil {
            guard let source = try? IconImport.source(for: URL(fileURLWithPath: app.path)), let car = source.catalog,
                  let c = try? GRCatalog(url: car) else { continue }
            let names = c.iconStackNames()
            guard let name = source.iconName.flatMap({ names.contains($0) ? $0 : nil }) ?? names.first,
                  let flat = c.flatIcon(name) else { continue }
            let px = CGFloat(flat.width)
            guard let r26 = c.renderStack(name, appearance: .light, pixels: px, deviceClass: 0, generation: 26),
                  let r27 = c.renderStack(name, appearance: .light, pixels: px, deviceClass: 0, generation: 27) else { continue }
            let f = pixels(flat), a = pixels(r26), b = pixels(r27)
            var d26 = 0.0, d27 = 0.0, n = 0
            for i in stride(from: 0, to: f.count, by: 4) where a[i + 3] == 255 && b[i + 3] == 255 {
                for j in 0..<3 { d26 += abs(Double(a[i + j]) - Double(f[i + j])); d27 += abs(Double(b[i + j]) - Double(f[i + j])) }
                n += 3
            }
            guard n > 0 else { continue }
            d26 /= Double(n); d27 /= Double(n)
            totals.g26 += d26; totals.g27 += d27; totals.n += 1
            if d26 < d27 { wins26 += 1 }
            print(String(format: "  %-28@ %6.2f  %6.2f%@", app.name as NSString, d26, d27, d26 < d27 ? "  (26 closer)" : ""))
            if let save {
                for (tag, im) in [("own", flat), ("g26", r26), ("g27", r27)] {
                    _ = Rasterizer.writePNG(im, to: save.appendingPathComponent("\(app.name)-\(tag).png"))
                }
            }
        }
        guard totals.n > 0 else { print("no layered apps"); return }
        print(String(format: "%d apps: mean gen 26 %.2f, gen 27 %.2f; gen 26 closer for %d", totals.n,
                     totals.g26 / Double(totals.n), totals.g27 / Double(totals.n), wins26))
    }
}
