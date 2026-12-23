import AppKit
import GlassRenderer

/// --planeedgecheck x.icon [--appearances default,dark]: the 3D view's planes out to the edge of the canvas, which an icon's
/// shape reaches in the middle of each side: as light there as the canvas's icon, at every size the planes are drawn at,
/// as a square and as a watch's circle. (A row of pixels the measuring missed came out black: a short dark line on each
/// side of the circle. `--stackcheck` leaves the edges out.) For an icon whose layers leave its edge free: one that
/// fills it hides the icon's rim in the 3D view.
extension SelfTest {
    static func runPlaneEdgeCheck() {
        guard let i = arguments.firstIndex(of: "--planeedgecheck"), i + 1 < arguments.count,
              let icon = try? IconFile.read(URL(fileURLWithPath: arguments[i + 1])) else { print("usage: --planeedgecheck x.icon"); exit(2) }
        if let problem = GRRenderer.liveProblem() { print("FAIL \(problem)"); exit(3) }
        let appearances = value("--appearances").map { $0.split(separator: ",").compactMap { Appearance(rawValue: String($0)) } } ?? Appearance.allCases
        let grey = CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        var failed = false
        for platform in [Platform.square, .watch] {
            for appearance in appearances {
                var d = icon
                d.platform = platform
                d.appearance = appearance
                d.showCurrent()
                if let top = d.groups.last(where: { $0.visible }) { d.groups = [top] }   // (every layer is measured the same way)
                let renderer = ExplodedRenderer(), engine = RenderEngine()
                engine.iconBackdrop = IconBackdrop(color: grey)
                for scale in ExplodedNSView.scaleSteps where scale >= 0.25 {
                    let size = CGSize(width: (d.previewCanvas.width * scale).rounded(), height: (d.previewCanvas.height * scale).rounded())
                    let p = ExplodeProjection(canvas: d.previewCanvas, k: scale, center: CGPoint(x: size.width / 2, y: size.height / 2), yaw: 0, pitch: 0,
                                              spacing: 0, depths: ExplodedRenderer.layout(of: d).map(\.depth), distance: 1e9)
                    var r = ExplodedRenderer.Request(document: d, projection: p, viewport: size, scale: scale, stage: grey)
                    r.iconBackdrop = IconBackdrop(color: grey)
                    let name = "\(platform.title), \(appearance.title), \(Int(size.width)) pixels"
                    guard let canvas = engine.render(d, scale: scale, cached: false).image.map({ FloatPixels($0) }),
                          let stack = renderer.render(r).picture.flatMap(FloatPixels.init(raw:)), stack.w == canvas.w, stack.h == canvas.h else {
                        print("FAIL \(name): nothing drawn"); failed = true; continue
                    }
                    // The three outermost pixels in the middle of each side, over the grey.
                    func light(_ px: FloatPixels, _ side: Int, _ n: Int) -> Float {
                        let (x, y) = [(px.w / 2, n), (px.w / 2, px.h - 1 - n), (n, px.h / 2), (px.w - 1 - n, px.h / 2)][side], j = (y * px.w + x) * 4
                        return (0..<3).reduce(0) { $0 + (px.p[j + $1] + (1 - px.p[j + 3]) * 0.5) / 3 }
                    }
                    var most: Float = 0, at = ""
                    for side in 0..<4 { for n in 0..<3 {
                        let off = light(stack, side, n) - light(canvas, side, n)
                        if abs(off) > abs(most) { most = off; at = " (\(["top", "bottom", "left", "right"][side]), pixel \(n))" }
                    } }
                    let ok = abs(most) < 0.12
                    if !ok { failed = true }
                    print("\(ok ? "ok" : "FAIL") \(name): \(String(format: "%+.3f", most)) off the canvas's edge at most\(at)")
                    fflush(stdout)
                }
            }
        }
        exit(failed ? 1 : 0)
    }
}
