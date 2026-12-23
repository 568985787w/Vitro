import AppKit
import GlassRenderer

/// --specularcheck x.icon … [--appearances default,dark]: where glass has its highlights, Inside or Outside, as each looks
/// on the canvas.
/// - What Automatic is on backgrounds just under and over the limit (`RenderEngine.automaticSpecular`), as the renderer
///   itself draws it there; with the first icon.
/// - The 3D view's, for each group set to Automatic, Inside and Outside: Automatic as the one the canvas draws, and
///   Inside nearer to the canvas's Inside than Outside is.
extension SelfTest {
    static func runSpecularCheck() {
        guard let i = arguments.firstIndex(of: "--specularcheck") else { return }
        if let problem = GRRenderer.liveProblem() { print("FAIL \(problem)"); exit(3) }
        let wanted = value("--appearances").map { $0.split(separator: ",").compactMap { Appearance(rawValue: String($0)) } } ?? Appearance.allCases
        let engine = RenderEngine(), renderer = ExplodedRenderer(), scale = 0.5
        let grey = CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        engine.iconBackdrop = IconBackdrop(color: grey)
        var failed = false
        func check(_ name: String, _ ok: Bool, _ detail: String) {
            if !ok { failed = true }
            print("\(ok ? "ok" : "FAIL") \(name): \(detail)")
        }
        /// Over the grey, cut at white.
        func laid(_ px: FloatPixels) -> [Float] {
            px.p.indices.map { j in j % 4 == 3 ? 1 : min(max(px.p[j] + (1 - px.p[j | 3]) * 0.5, 0), 1) }
        }
        func canvas(_ d: SceneDocument) -> [Float]? { engine.render(d, scale: scale, cached: false).image.map { laid(FloatPixels($0)) } }
        /// The 3D view, laid flat.
        func stack(_ d: SceneDocument) -> [Float]? {
            let size = CGSize(width: d.previewCanvas.width * scale, height: d.previewCanvas.height * scale)
            let p = ExplodeProjection(canvas: d.previewCanvas, k: scale, center: CGPoint(x: size.width / 2, y: size.height / 2), yaw: 0, pitch: 0,
                                      spacing: 0, depths: ExplodedRenderer.layout(of: d).map(\.depth), distance: 1e9)
            var r = ExplodedRenderer.Request(document: d, projection: p, viewport: size, scale: scale, stage: grey)
            r.iconBackdrop = IconBackdrop(color: grey)
            return renderer.render(r).picture.flatMap(FloatPixels.init(raw:)).map(laid)
        }
        func apart(_ a: [Float], _ b: [Float]) -> Double { zip(a, b).reduce(0) { max($0, Double(abs($1.0 - $1.1))) } }
        /// Where a picture lies between the canvas's Outside (0) and Inside (1); nil where the two look much the same.
        func place(_ px: [Float], _ inside: [Float], _ outside: [Float]) -> Double? {
            guard px.count == inside.count, px.count == outside.count, apart(inside, outside) > 0.08 else { return nil }
            var a = 0.0, b = 0.0
            for j in px.indices { let d = Double(inside[j] - outside[j]); a += Double(px[j] - outside[j]) * d; b += d * d }
            return a / b
        }

        for (n, path) in arguments[(i + 1)...].prefix(while: { !$0.hasPrefix("-") }).enumerated() {
            let icon = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            guard let read = try? IconFile.read(URL(fileURLWithPath: path)) else { check(icon, false, "could not be read"); continue }
            if n == 0 {
                func limit(_ name: String, _ fill: Fill) {
                    func with(_ k: SpecularKind) -> SceneDocument {
                        var d = read
                        for g in d.groups.indices { d.groups[g].specular = k }
                        d.background = fill
                        return d
                    }
                    guard let inside = canvas(with(.inside)), let outside = canvas(with(.outside)), let own = canvas(with(.automatic)),
                          let at = place(own, inside, outside) else { check("Automatic on \(name)", false, "nothing to see"); return }
                    let rule = RenderEngine.automaticSpecular(with(.automatic))
                    check("Automatic on \(name)", abs(at - (rule == .inside ? 1 : 0)) < 0.05, String(format: "%@, drawn %.2f of the way to Inside", rule.title, at))
                }
                func colour(_ r: Double, _ g: Double, _ b: Double) -> RGBA { RGBA(r: r, g: g, b: b) }
                let black = colour(0, 0, 0)
                for v in [0.989, 0.991] {
                    limit("grey \(v)", Fill(kind: .solid, color: colour(v, v, v)))
                    limit("a gradient from grey \(v)", Fill(kind: .gradient, color: colour(v, v, v), color2: black))
                    limit("a gradient to grey \(v)", Fill(kind: .gradient, color: black, color2: colour(v, v, v)))
                }
                for v in [0.975, 0.977] { limit("a little red less, \(v)", Fill(kind: .solid, color: colour(v, 1, 1))) }
                for v in [0.98, 0.982] { limit("a little green less, \(v)", Fill(kind: .solid, color: colour(1, v, 1))) }
                for v in [0.977, 0.979] { limit("a little blue less, \(v)", Fill(kind: .solid, color: colour(1, 1, v))) }
                limit("System Light", Fill(kind: .systemLight))
                limit("System Dark", Fill(kind: .systemDark))
            }
            for appearance in wanted {
                var d = read
                d.appearance = appearance
                d.showCurrent()
                for g in d.groups.indices where d.groups[g].visible && d.groups[g].layers.contains(where: { $0.visible && $0.glass }) {
                    func with(_ k: SpecularKind) -> SceneDocument { var t = d; t.groups[g].specular = k; return t }
                    let name = "\(icon), \(appearance.title), group \(g + 1)"
                    guard let inside = canvas(with(.inside)), let outside = canvas(with(.outside)), let own = canvas(with(.automatic)),
                          let at = place(own, inside, outside) else { continue }
                    guard let a = stack(with(.inside)), let b = stack(with(.outside)), let c = stack(with(.automatic)),
                          let x = place(a, inside, outside), let y = place(b, inside, outside) else { check(name, false, "nothing drawn"); continue }
                    let off = apart(c, at > 0.5 ? a : b)
                    check("\(name), Automatic", off < 0.02, String(format: "%@ on the canvas, %.3f off that in 3D", at > 0.5 ? "Inside" : "Outside", off))
                    check("\(name), Inside and Outside", x - y > 0.1, String(format: "%.2f and %.2f of the way to the canvas’s Inside", x, y))
                }
            }
        }
        exit(failed ? 1 : 0)
    }
}
