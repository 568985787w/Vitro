import AppKit
import GlassRenderer

/// --motioncheck <file.icon> … [--appearances default,dark,…] [--out folder]: the exploded view's planes on their way
/// (`ExplodeMotion`), a frame every 60th of a second without a window: for each icon, a scene and each appearance a layer hidden, shown
/// again, hidden and shown again on the way, made clear and back, and each other appearance:
/// - the first frame is the picture as it was, the last one the new stack's as it would be without any motion;
/// - no frame is far from the one before (a plane that appears, or a stack that changes at once);
/// - planes of a stack never pass through each other;
/// - what was measured before isn't measured again;
/// - no picture is drawn over another that is on the screen or on its way there.
/// `--out`: every fourth frame of each, side by side.
extension SelfTest {
    static func runMotionCheck() {
        guard let i = arguments.firstIndex(of: "--motioncheck") else { return }
        ExplodedRenderer.showsEveryLayer = false   // (whatever the setting is)
        if let problem = GRRenderer.liveProblem() { print("FAIL \(problem)"); exit(3) }
        let wanted = value("--appearances").map { $0.split(separator: ",").compactMap { Appearance(rawValue: String($0)) } } ?? [.default, .dark, .clear]
        let out = value("--out").map { URL(fileURLWithPath: $0) }
        if let out { try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true) }
        var failed = false
        func check(_ name: String, _ ok: Bool, _ detail: String) {
            if !ok { failed = true }
            print("\(ok ? "ok" : "FAIL") \(name): \(detail)")
        }
        let size = CGSize(width: 480, height: 420), scale = 0.375, stage = CGColor(srgbRed: 0.5, green: 0.55, blue: 0.62, alpha: 1)
        var documents = arguments[(i + 1)...].prefix(while: { !$0.hasPrefix("--") }).compactMap { path -> (String, SceneDocument)? in
            guard let icon = try? IconFile.read(URL(fileURLWithPath: path)) else { check(path, false, "can't be read"); return nil }
            return (URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent, icon)
        }
        documents.append(("a scene", splitScene()))   // (one of its groups is System Glass, which the system draws for every frame)
        for (title, icon) in documents {
            let possible = Appearance.allCases.filter { icon.icon != nil || !$0.isMono }, wanted = wanted.filter(possible.contains)
            func shown(_ d: SceneDocument, in a: Appearance) -> SceneDocument { var d = d; d.appearance = a; d.showCurrent(); return d }
            for appearance in wanted {
                let renderer = ExplodedRenderer(), whole = shown(icon, in: appearance)
                var motion = ExplodeMotion(whole)
                func view(_ ids: [UUID]) -> ExplodeProjection {
                    let c = whole.previewCanvas, k = Double(size.height) * 0.62 / c.height
                    return motion.placed(ids, in: ExplodeProjection(canvas: c, k: k, center: CGPoint(x: size.width / 2, y: size.height * 0.56), yaw: -28 * .pi / 180, pitch: 16 * .pi / 180,
                                                                    spacing: 50 * min(1, 5 / max(motion.top.value, 1)), depths: [], distance: 3.2 * c.width * k))
                }
                // As in the window: one frame is on the screen, which uses its pictures, and one on its way there.
                var onScreen: ExplodedRenderer.Frame?, waiting: ExplodedRenderer.Frame?, shared = 0
                func pictures(_ f: ExplodedRenderer.Frame) -> [IOSurface] { [f.under?.picture, f.picture].compactMap { $0 } }
                func frame() -> (made: ExplodedRenderer.Frame, picture: FloatPixels?) {
                    var r = ExplodedRenderer.Request(document: motion.document, projection: view(motion.slots.map(\.id)), viewport: size, scale: scale, stage: stage)
                    r.iconBackdrop = IconBackdrop(color: stage)
                    r.before = motion.before.map { ($0.document, view($0.slots.map(\.id))) }
                    r.fade = motion.shownFade
                    let made = renderer.render(r), ids = pictures(made).map(IOSurfaceGetID)
                    if Set(ids).count < ids.count || !Set(ids).isDisjoint(with: [onScreen, waiting].flatMap { $0.map(pictures) ?? [] }.map(IOSurfaceGetID)) { shared += 1 }
                    waiting.map(pictures)?.forEach { $0.incrementUseCount() }
                    onScreen.map(pictures)?.forEach { $0.decrementUseCount() }
                    (onScreen, waiting) = (waiting, made)
                    return (made, renderer.picture(made, r).map(FloatPixels.init))
                }
                func off(_ a: FloatPixels?, _ b: FloatPixels?) -> (mean: Double, most: Float) {
                    guard let a, let b, a.p.count == b.p.count else { return (.infinity, .infinity) }
                    var sum = 0.0, most: Float = 0
                    for j in a.p.indices where j % 4 != 3 { let d = abs(a.p[j] - b.p[j]); sum += Double(d); most = max(most, d) }
                    return (sum / Double(a.p.count) * 4 / 3, most)
                }
                /// Runs one change to its end; `turning`: another one comes after that many frames.
                func run(_ name: String, to d: SceneDocument, turning: (after: Int, to: SceneDocument)? = nil, measured: Bool = true) {
                    let full = "\(title) \(appearance.rawValue), \(name)", rest = frame().picture
                    shared = 0
                    motion.change(to: d, moves: true)
                    guard motion.moving else { check(full, false, "nothing moves"); return }
                    var last = rest, steps: [Double] = [], crossed = false, prepared = 0.0, strip: [FloatPixels] = [], ms: [Double] = []
                    for n in 0..<240 {
                        if let turning, n == turning.after { motion.change(to: turning.to, moves: true) }
                        let (made, picture) = frame()
                        if let differs = made.differs { motion.measured(made.documentKey!, differs: differs) } else if motion.before != nil { check(full, false, "the stack before is gone"); return }
                        prepared += made.prepareMs
                        if made.prepareMs == 0 { ms.append(made.totalMs) }
                        let step = off(last, picture)
                        if n == 0 { check("\(full), starts as it was", step.most < 0.02, String(format: "%.4f off at most", step.most)) }
                        steps.append(step.mean)
                        last = picture
                        if n % 4 == 0, let picture { strip.append(picture) }
                        for ids in [motion.slots.map(\.id), motion.before?.slots.map(\.id) ?? []] {   // (each stack is drawn by itself)
                            let depths = motion.planes.filter { ids.contains($0.id) }.map(\.depth.value)
                            if zip(depths, depths.dropFirst()).contains(where: { $0 >= $1 }) { crossed = true }
                        }
                        if !motion.moving { break }
                        motion.advance(by: 1.0 / 60)
                    }
                    let end = turning?.to ?? d, sum = steps.reduce(0, +), most = steps.max() ?? 0
                    check("\(full), arrives", !motion.moving && motion.document == end && motion.planes.map(\.depth.value) == ExplodedRenderer.layout(of: end).map(\.depth),
                          "\(steps.count) frames")
                    motion = ExplodeMotion(end)
                    let still = off(last, frame().picture)
                    check("\(full), ends as the new stack", still.most < 0.02, String(format: "%.4f off at most", still.most))
                    // (The share of the whole change in one frame: at 60 a second, half a second's motion has 30.)
                    check("\(full), without a jump", most < max(0.22 * sum, 0.002), String(format: "%.4f in one frame at most, %.4f in all", most, sum))
                    check("\(full), planes in order", !crossed, crossed ? "one passes through another" : "\(motion.planes.count) planes")
                    check("\(full), each picture its own", shared == 0, "\(shared) frames drawn over another's or their own")
                    if measured { check("\(full), measured already", prepared < 60, String(format: "%.0f ms", prepared)) }
                    ms.sort()
                    if !ms.isEmpty { print(String(format: "   a frame p50 %.1f, p95 %.1f ms; %.0f ms of measuring", ms[ms.count / 2], ms[ms.count * 95 / 100], prepared)) }
                    if let out, let first = strip.first, let ctx = Rasterizer.context(size.width * 6, size.height * CGFloat((strip.count + 5) / 6)) {
                        for (n, px) in strip.enumerated() {
                            ctx.draw(px.image(), in: CGRect(x: size.width * CGFloat(n % 6), y: CGFloat(ctx.height) - size.height * CGFloat(n / 6 + 1), width: CGFloat(first.w), height: CGFloat(first.h)))
                        }
                        if let sheet = ctx.makeImage() { _ = Rasterizer.writePNG(sheet, to: out.appendingPathComponent("\(full.replacingOccurrences(of: "/", with: "-")).png")) }
                    }
                }
                let slots = ExplodedRenderer.layout(of: whole).filter { $0.group >= 0 }
                if slots.count > 1 {
                    let s = slots[slots.count / 2]
                    var less = whole
                    less.groups[s.group].layers[s.layer].visible = false
                    run("a layer hidden", to: less, measured: false)
                    run("shown again", to: whole)
                    run("hidden, then shown on the way", to: less, turning: (10, whole))
                    var faint = whole
                    faint.groups[s.group].layers[s.layer].opacity = 0
                    faint.groups[s.group].layers[s.layer].glass = true
                    check("\(title) \(appearance.rawValue), glass at opacity 0 keeps its plane", ExplodedRenderer.planes(of: faint).count == ExplodedRenderer.planes(of: whole).count, "\(ExplodedRenderer.planes(of: faint).count) planes")
                    faint.groups[s.group].layers[s.layer].glass = false
                    run("a layer without glass at opacity 0", to: faint, measured: false)
                    run("opaque again", to: whole)
                }
                if let gi = whole.groups.indices.first(where: { ExplodedRenderer.isSystemGlass(whole, $0) }) {
                    var less = whole
                    less.groups[gi].visible = false
                    run("System Glass hidden", to: less, measured: false)
                    run("System Glass shown again", to: whole)
                }
                for other in possible where other != appearance && (wanted.contains(other) || other == .tintedDark) {
                    run("to \(other.rawValue)", to: shown(icon, in: other), measured: false)
                    run("back from \(other.rawValue)", to: whole)
                }
            }
        }
        exit(failed ? 1 : 0)
    }
}
