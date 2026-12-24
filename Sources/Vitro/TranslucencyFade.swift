import AppKit
import GlassRenderer

// Translucency in other directions than Icon Composer's top to bottom.
//
// What the renderer does (measured, IconRendering-120): a group's translucency is a vertical fade over the union of
// its glass layers' frames (clipped to the canvas): opaque at the top, clearest at the bottom. The fade does not
// follow the light angle, the fill colour or the size; only the position in those bounds and the translucency value.
// A transparent glass layer stretches the bounds without changing any pixel, which moves the fade (native range).
//
// The result is a per-pixel blend, in the renderer's own gamma-encoded extended sRGB, between the opaque render A
// (translucency 0) and a "clear body" image C:  out = A + τ·(C − A). Predicting a real render this way is accurate to
// 0.0009 (full scale 1). So other directions render A, then R = the same scene with translucency 1 and the fade
// stretched upward (so τ is well above 0 over the whole shape), recover C − A = (R − A)/τ_R, and blend with our own
// mask:  out = A + (m/τ_R)·(R − A).

enum TranslucencyDirection: String, Codable, CaseIterable {
    case topToBottom, bottomToTop, outsideIn, insideOut, uniform, followLight

    var title: String {
        L { switch self {
        case .topToBottom: "Top to Bottom"
        case .bottomToTop: "Bottom to Top"
        case .outsideIn: "Outside In"
        case .insideOut: "Inside Out"
        case .uniform: "Uniform"
        case .followLight: "Follow Light"
        } }
    }

    var help: String {
        L { switch self {
        case .topToBottom, .bottomToTop, .outsideIn, .insideOut: ""
        case .uniform: "Unlike Opacity, edges and highlights remain"
        case .followLight: "Opaque on the side facing the light"
        } }
    }

    var usesRange: Bool { self != .uniform }
}

struct TranslucencyFade: Codable, Equatable {
    var direction = TranslucencyDirection.topToBottom
    /// Which part of the fade curve covers the shape: 0 = the curve's opaque end, 1 = its clear end.
    var start = 0.0
    var end = 1.0
    /// nil = the renderer's own curve (Default). Otherwise transmission follows this curve, from opaque up to the
    /// translucency value's clearest. Optional so scenes saved before it existed still open.
    var curve: FadeCurve?

    static let minimumSpan = 0.05
    var span: Double { max(end - start, Self.minimumSpan) }
}

/// A cubic Bézier from (0, 0) to (1, 1) with control points (x1, y1) and (x2, y2), all in 0…1 (as CSS's
/// cubic-bezier). x is the position along the fade, y how clear it is.
struct FadeCurve: Codable, Equatable {
    var x1, y1, x2, y2: Double

    enum Preset: String, CaseIterable {
        case `default`, linear, easeIn, easeOut, easeInOut, custom
        var title: String {
            L { switch self {
            case .default: "Default"
            case .linear: "Linear"
            case .easeIn: "Ease In"
            case .easeOut: "Ease Out"
            case .easeInOut: "Ease In Out"
            case .custom: "Custom"
            } }
        }
        /// Linear keeps its handles on the diagonal (not at the corners) so they can be grabbed.
        var curve: FadeCurve? {
            switch self {
            case .default, .custom: nil
            case .linear: FadeCurve(x1: 1.0 / 3, y1: 1.0 / 3, x2: 2.0 / 3, y2: 2.0 / 3)
            case .easeIn: FadeCurve(x1: 0.42, y1: 0, x2: 1, y2: 1)
            case .easeOut: FadeCurve(x1: 0, y1: 0, x2: 0.58, y2: 1)
            case .easeInOut: FadeCurve(x1: 0.42, y1: 0, x2: 0.58, y2: 1)
            }
        }
    }

    static func preset(of curve: FadeCurve?) -> Preset {
        guard let curve else { return .default }
        return Preset.allCases.first { p in
            guard let c = p.curve else { return false }
            return abs(c.x1 - curve.x1) < 1e-6 && abs(c.y1 - curve.y1) < 1e-6 && abs(c.x2 - curve.x2) < 1e-6 && abs(c.y2 - curve.y2) < 1e-6
        } ?? .custom
    }

    /// y at position x (Newton on the x polynomial, bisection as a fallback).
    func value(at x: Double) -> Double {
        let x = min(max(x, 0), 1)
        func bez(_ a: Double, _ b: Double, _ u: Double) -> Double {
            let v = 1 - u
            return 3 * v * v * u * a + 3 * v * u * u * b + u * u * u
        }
        func slope(_ a: Double, _ b: Double, _ u: Double) -> Double {
            let v = 1 - u
            return 3 * v * v * a + 6 * v * u * (b - a) + 3 * u * u * (1 - b)
        }
        var u = x
        for _ in 0..<8 {
            let d = slope(x1, x2, u)
            if abs(d) < 1e-6 { break }
            u = min(max(u - (bez(x1, x2, u) - x) / d, 0), 1)
        }
        if abs(bez(x1, x2, u) - x) > 1e-4 {
            var lo = 0.0, hi = 1.0
            for _ in 0..<30 { u = (lo + hi) / 2; if bez(x1, x2, u) < x { lo = u } else { hi = u } }
        }
        return bez(y1, y2, u)
    }
}

// MARK: - Measured transmission

/// τ(v, t): how much of the background shows through, by position v in the fade bounds (0 top … 1 bottom) and
/// translucency t. Measured once per generation / appearance by rendering a strip on black and on white.
final class TransmissionTable {
    static let samples = 256
    static let tSteps = 10   // t = 0, 0.1 … 1
    let rows: [[Float]]      // [t step][sample]

    private init(rows: [[Float]]) { self.rows = rows }

    // Dispersion draws its three colours at once (RenderEngine.renderDispersed), and several renders can run side by side:
    // unlocked, they wrote here together and crashed. Held while measuring, so that it is measured once.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var tables: [String: TransmissionTable] = [:]

    static func shared(generation: Int, mode: GRMode, dark: Bool) -> TransmissionTable? {
        let key = "\(generation)-\(mode.rawValue)-\(dark)"
        lock.lock(); defer { lock.unlock() }
        if let t = tables[key] { return t }
        guard let t = measure(generation: generation, mode: mode, dark: dark) else { return nil }
        tables[key] = t
        return t
    }

    /// The curve for one translucency value (linear between the measured steps).
    func curve(_ t: Double) -> [Float] {
        let x = min(max(t, 0), 1) * Double(Self.tSteps)
        let i = min(Int(x), Self.tSteps - 1), f = Float(x - Double(i))
        return zip(rows[i], rows[i + 1]).map { $0 + ($1 - $0) * f }
    }

    /// A user curve: from opaque to the value's own clearest (the renderer's τ at the bottom of the bounds).
    func curve(_ t: Double, shape: FadeCurve) -> [Float] {
        let clearest = curve(t).last ?? 0
        return (0..<Self.samples).map { i in clearest * Float(shape.value(at: (Double(i) + 0.5) / Double(Self.samples))) }
    }

    static func sample(_ curve: [Float], _ v: Double) -> Float {
        let x = min(max(v, 0), 1) * Double(samples) - 0.5
        if x <= 0 { return curve[0] * Float(max(x + 0.5, 0) * 2) }   // fades to 0 at v = 0
        let i = min(Int(x), samples - 2), f = Float(min(x - Double(i), 1))
        return curve[i] + (curve[i + 1] - curve[i]) * f
    }

    private static func measure(generation: Int, mode: GRMode, dark: Bool) -> TransmissionTable? {
        // The strip runs past the canvas at both ends: the fade bounds are clipped to the canvas, so they span exactly
        // the canvas height, and the strip's own edges (which have a rim) stay out of the measurement.
        let h = samples, top = 0, size = CGSize(width: 24, height: h)
        func solid(_ w: Int, _ h: Int, _ v: CGFloat) -> CGImage? {
            guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            c.setFillColor(CGColor(gray: v, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            return c.makeImage()
        }
        guard let black = solid(Int(size.width), Int(size.height), 0), let white = solid(Int(size.width), Int(size.height), 1),
              let strip = solid(16, h + 32, 1) else { return nil }
        func render(_ bg: CGImage, _ t: Double) -> HalfImage? {
            let scene = GRScene()
            scene.pixelSize = size; scene.designGeneration = generation; scene.mode = mode; scene.dark = dark
            let back = GRGroup()
            back.glass = false; back.specular = false; back.shadowStyle = 0; back.shadowOpacity = 0
            back.translucency = 0; back.blur = 0; back.refractionHeight = 0; back.refractionStrength = 0
            let bl = GRLayer(); bl.image = bg; bl.frame = CGRect(origin: .zero, size: size); bl.glass = false
            back.layers = [bl]
            let g = GRGroup()
            g.translucency = t; g.blur = 0; g.refractionHeight = 0; g.refractionStrength = 0
            g.shadowStyle = 0; g.shadowOpacity = 0; g.specular = false
            let l = GRLayer(); l.image = strip; l.frame = CGRect(x: 4, y: -16, width: 16, height: h + 32)
            g.layers = [l]
            scene.groups = [back, g]
            return GRRenderer.render(scene, finalizeMs: nil, renderMs: nil).flatMap(HalfImage.init)
        }
        guard let a0 = render(black, 0), let a1 = render(white, 0) else { return nil }
        var rows: [[Float]] = [Array(repeating: 0, count: h)]
        for step in 1...tSteps {
            guard let r0 = render(black, Double(step) / Double(tSteps)), let r1 = render(white, Double(step) / Double(tSteps)) else { return nil }
            var row: [Float] = (0..<h).map { i in
                let y = top + i
                let d = (r1.pixel(12, y) - r0.pixel(12, y)) - (a1.pixel(12, y) - a0.pixel(12, y))
                return max(0, (d.x + d.y + d.z) / 3)
            }
            // The last few rows at the canvas edge are opaque (an edge effect about 5 px wide, measured), not part of
            // the curve, which only rises: from the first drop on, hold the highest value.
            var peak: Float = 0
            for i in 0..<h {
                if i > h / 2 && row[i] < peak * 0.98 { row[i] = peak } else { peak = max(peak, row[i]) }
            }
            rows.append(row)
        }
        return TransmissionTable(rows: rows)
    }
}

/// The renderer's output: RGBA half floats, extended sRGB (gamma encoded), premultiplied.
struct HalfImage {
    let image: CGImage
    let data: CFData
    let width: Int, height: Int, rowHalves: Int

    init?(_ image: CGImage) {
        guard image.bitsPerComponent == 16, image.bitsPerPixel == 64, image.bitmapInfo.contains(.floatComponents),
              let data = image.dataProvider?.data else { return nil }
        self.image = image; self.data = data
        width = image.width; height = image.height; rowHalves = image.bytesPerRow / 2
    }

    func pixel(_ x: Int, _ y: Int) -> SIMD4<Float> {
        let p = CFDataGetBytePtr(data)!.withMemoryRebound(to: Float16.self, capacity: rowHalves * height) { $0 + y * rowHalves + x * 4 }
        return SIMD4(Float(p[0]), Float(p[1]), Float(p[2]), Float(p[3]))
    }
}

// MARK: - Planning and compositing

/// Renders a scene whose groups may use a fade other than the renderer's own.
final class FadeCompositor {
    /// One document group as the engine built it.
    struct Built {
        let model: GroupModel
        let group: GRGroup
        let glassLayers: [(image: CGImage, frame: CGRect, key: String)]   // frames in render pixels
    }

    /// A group that needs the two-pass blend.
    struct Synth {
        let built: Built
        let bounds: CGRect   // fade bounds in render pixels, clipped to the canvas
        let unclippedTop: CGFloat
        let fade: TranslucencyFade
        let translucency: Double
    }

    /// Cached per group: coverage and the direction's position map over the bounds.
    private struct Geometry {
        let rect: (x: Int, y: Int, w: Int, h: Int)
        let coverage: [UInt8]
        let position: [Float]   // 0 at the fade's opaque end, 1 at its clear end; empty for uniform
    }
    private var geometry: [UUID: (key: String, value: Geometry)] = [:]   // render queue only

    /// Passes A and R depend on everything in the scene except the blended groups' translucency value and fade
    /// (direction, range, curve): A renders them at 0 and R at 1, and those only shape the mask. So the two renders
    /// are kept for the last scenes (by `PassKey`), and while only those change (dragging the curve pad, the range,
    /// the value) each frame is just the mask and the blend.
    private struct PassKey: Equatable {
        let document: SceneDocument   // with the blended groups' translucency and fade neutralised, variants dropped
        let size: CGSize              // scene pixels (preview and still frames differ)
        let pass: Int                 // even = a scene, odd = its crossings' second scene; / 2 = RenderEngine's role
    }
    private struct Passes {
        let key: PassKey
        let a: CGImage, r: CGImage
    }
    private var passes: [Passes] = []   // newest first, at most 12 (preview / still frame × crossings × 26-with-27 renders); render queue only
    static var cachesPasses = LaunchEnvironment.values["VITRO_NOPASSCACHE"] == nil   // tests switch it off
    var skipsPassCache = false   // this render's background is not the document's (the exploded view's planes)

    private static func passKey(_ document: SceneDocument, blended: Set<UUID>, size: CGSize, pass: Int) -> PassKey {
        var d = document
        d.variants = nil   // per-appearance values: the fields already show the previewed appearance's
        for gi in d.groups.indices {
            d.groups[gi].variants = nil
            for li in d.groups[gi].layers.indices { d.groups[gi].layers[li].variants = nil }
            if blended.contains(d.groups[gi].id) {
                d.groups[gi].translucency = 0
                d.groups[gi].fade = TranslucencyFade()
            }
        }
        return PassKey(document: d, size: size, pass: pass)
    }

    /// For testing: send top-to-bottom groups through the blend too, to compare it with the renderer.
    static var forceSynthesis = false

    private static let transparent: CGImage? = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()

    /// A transparent glass layer that stretches a group's fade bounds; it changes no pixel by itself.
    static func stretch(_ group: GRGroup, to frame: CGRect) {
        let l = GRLayer()
        l.image = transparent
        l.frame = frame
        l.glass = true
        group.layers = [l] + group.layers
    }

    /// Renders the scene, applying every group's fade. `built` lists the scene's document groups.
    func render(_ scene: GRScene, built: [Built], document: SceneDocument, pass: Int = 0, frame: inout RenderedFrame) -> CGImage? {
        let synth = prepare(scene, built: built, document: document)
        guard !synth.isEmpty,
              let table = TransmissionTable.shared(generation: document.generation, mode: scene.mode, dark: scene.dark) else {
            return GRRenderer.render(scene, finalizeMs: &frame.finalizeMs, renderMs: &frame.renderMs)
        }
        return blend(scene, synth: synth, table: table, document: document, pass: pass, frame: &frame)
    }

    /// Gives each group with a top-to-bottom fade the renderer can draw its stretched bounds, and returns the groups
    /// whose fade has to be blended from two renders (none: the scene renders as it is, in one pass).
    func prepare(_ scene: GRScene, built: [Built], document: SceneDocument) -> [Synth] {
        let canvas = CGRect(origin: .zero, size: scene.pixelSize)
        var synth: [Synth] = []
        if document.generation != 0 {
            for b in built where b.model.translucencyOn && b.model.translucency > 0 {
                let fade = b.model.fade
                if fade == TranslucencyFade() && !Self.forceSynthesis { continue }
                let union = b.glassLayers.reduce(CGRect.null) { $0.union($1.frame) }
                let bounds = union.intersection(canvas)
                guard !bounds.isNull, bounds.height >= 1, bounds.width >= 1 else { continue }
                if fade.direction == .topToBottom && fade.curve == nil && !Self.forceSynthesis {
                    // Native: stretch the bounds so the shape covers [start, end] of the renderer's curve.
                    let total = bounds.height / fade.span
                    let top = bounds.minY - fade.start * total, bottom = top + total
                    if top >= -0.5 && bottom <= canvas.maxY + 0.5 {
                        Self.stretch(b.group, to: CGRect(x: bounds.minX, y: top, width: bounds.width, height: total))
                        continue
                    }
                }
                synth.append(Synth(built: b, bounds: bounds, unclippedTop: union.minY, fade: fade, translucency: b.model.translucency))
            }
        }
        return synth
    }

    private func blend(_ scene: GRScene, synth: [Synth], table: TransmissionTable, document: SceneDocument, pass: Int,
                       frame: inout RenderedFrame) -> CGImage? {

        // R's fade bounds: stretched upward so the shape's top sits at v ≈ 0.35 (τ ≈ 0.27, so the division by τ
        // amplifies at most about 4×). The canvas grows upward when there is no room above.
        // (Art above the canvas comes into the grown canvas, so the bounds start at it at the latest.)
        let lead = 0.35 / 0.65
        let topR = synth.map { s in min(s.bounds.minY - (s.bounds.height * lead).rounded(.up), s.unclippedTop) }
        let extra = max(0, -(topR.min() ?? 0)).rounded(.up)

        let key = Self.passKey(document, blended: Set(synth.map(\.built.model.id)), size: scene.pixelSize, pass: pass)
        let aImage: CGImage, rImage: CGImage
        if Self.cachesPasses, !skipsPassCache, let hit = passes.first(where: { $0.key == key }) {
            aImage = hit.a; rImage = hit.r
            frame.finalizeMs = 0; frame.renderMs = 0   // nothing rendered
        } else {
            // Pass A: these groups opaque.
            for s in synth { s.built.group.translucency = 0 }
            var f1 = 0.0, r1 = 0.0
            guard let a = GRRenderer.render(scene, finalizeMs: &f1, renderMs: &r1) else { return nil }
            // Pass R: translucency 1, fade stretched upward.
            for (n, s) in synth.enumerated() {
                s.built.group.translucency = 1
                Self.stretch(s.built.group, to: CGRect(x: s.bounds.minX, y: topR[n], width: s.bounds.width, height: s.bounds.maxY - topR[n]))
            }
            if extra > 0 {
                for g in scene.groups { for l in g.layers { l.frame = l.frame.offsetBy(dx: 0, dy: extra) } }
                scene.pixelSize.height += extra
            }
            var f2 = 0.0, r2 = 0.0
            guard let r = GRRenderer.render(scene, finalizeMs: &f2, renderMs: &r2) else { return a }
            aImage = a; rImage = r
            frame.finalizeMs = f1 + f2
            frame.renderMs = r1 + r2
            if Self.cachesPasses, !skipsPassCache {
                passes.removeAll { $0.key.size == key.size && $0.key.pass == key.pass }
                passes.insert(Passes(key: key, a: a, r: r), at: 0)
                if passes.count > 12 { passes.removeLast() }
            }
        }
        guard let a = HalfImage(aImage) else { return nil }
        guard let r = HalfImage(rImage) else { return aImage }

        // Blend weights k = m / τ_R, painted bottom to top by coverage.
        let w = a.width, h = a.height
        var k = [Float](repeating: 0, count: w * h)
        var box = (minX: w, minY: h, maxX: -1, maxY: -1)
        let one = table.curve(1)
        for (n, s) in synth.enumerated() {
            let geo = geometryFor(s, document: document)
            let curve = s.fade.curve.map { table.curve(s.translucency, shape: $0) } ?? table.curve(s.translucency)
            let uniform = Float(s.translucency)
            let startV = s.fade.start, spanV = s.fade.span
            let top = topR[n], bottom = s.bounds.maxY
            let (gx, gy, gw, gh) = geo.rect
            k.withUnsafeMutableBufferPointer { k in   // rows are independent: in parallel
                DispatchQueue.concurrentPerform(iterations: gh) { row in
                    let y = gy + row
                    guard y >= 0, y < h else { return }
                    let tauR = TransmissionTable.sample(one, (Double(y) + 0.5 - top) / (bottom - top))
                    let inv = 1 / max(tauR, 0.05)
                    for col in 0..<gw {
                        let c = geo.coverage[row * gw + col]
                        guard c > 0 else { continue }
                        let x = gx + col
                        guard x >= 0, x < w else { continue }
                        let m = geo.position.isEmpty ? uniform
                            : TransmissionTable.sample(curve, startV + spanV * Double(geo.position[row * gw + col]))
                        let cov = Float(c) / 255, i = y * w + x
                        k[i] += (m * inv - k[i]) * cov
                    }
                }
            }
            box = (min(box.minX, max(gx, 0)), min(box.minY, max(gy, 0)), max(box.maxX, min(gx + gw, w) - 1), max(box.maxY, min(gy + gh, h) - 1))
        }
        guard box.maxX >= box.minX, box.maxY >= box.minY,
              let out = CFDataCreateMutableCopy(nil, 0, a.data) else { return aImage }

        // out = A + k·(R − A), in place on a copy of A. R's rows are offset by the canvas extension.
        let shift = Int(extra)
        let dst = CFDataGetMutableBytePtr(out)!.withMemoryRebound(to: Float16.self, capacity: a.rowHalves * h) { $0 }
        let src = CFDataGetBytePtr(r.data)!.withMemoryRebound(to: Float16.self, capacity: r.rowHalves * r.height) { $0 }
        k.withUnsafeBufferPointer { k in   // in parallel by row
            DispatchQueue.concurrentPerform(iterations: box.maxY - box.minY + 1) { n in
                let y = box.minY + n
                let drow = dst + y * a.rowHalves, srow = src + (y + shift) * r.rowHalves
                for x in box.minX...box.maxX {
                    let kv = k[y * w + x]
                    guard kv != 0 else { continue }
                    let pa = drow + x * 4, pr = srow + x * 4
                    for c in 0..<4 {
                        let va = Float(pa[c])
                        pa[c] = Float16(va + kv * (Float(pr[c]) - va))
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: out), let space = aImage.colorSpace else { return aImage }
        return CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: aImage.bytesPerRow, space: space,
                       bitmapInfo: aImage.bitmapInfo, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private func geometryFor(_ s: Synth, document: SceneDocument) -> Geometry {
        let b = s.bounds
        let rect = (x: Int(b.minX.rounded(.down)), y: Int(b.minY.rounded(.down)),
                    w: Int(b.maxX.rounded(.up)) - Int(b.minX.rounded(.down)), h: Int(b.maxY.rounded(.up)) - Int(b.minY.rounded(.down)))
        var key = "\(s.fade.direction.rawValue) \(rect)"
        if s.fade.direction == .followLight { key += " \(document.lightBearing)" }
        for l in s.built.glassLayers { key += " \(l.key)@\(l.frame)" }
        if let hit = geometry[s.built.model.id], hit.key == key { return hit.value }

        // Coverage: the alpha of the group's glass layers.
        var coverage = [UInt8](repeating: 0, count: rect.w * rect.h)
        if let c = CGContext(data: nil, width: rect.w, height: rect.h, bitsPerComponent: 8, bytesPerRow: rect.w * 4,
                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            for l in s.built.glassLayers {   // memory row 0 is the top; CG's y axis points up
                let f = l.frame
                c.draw(l.image, in: CGRect(x: f.minX - CGFloat(rect.x), y: CGFloat(rect.h) - (f.maxY - CGFloat(rect.y)), width: f.width, height: f.height))
            }
            if let p = c.data?.assumingMemoryBound(to: UInt8.self) {
                for i in 0..<(rect.w * rect.h) { coverage[i] = p[i * 4 + 3] }
            }
        }

        var position: [Float] = []
        let (w, h) = (rect.w, rect.h)
        switch s.fade.direction {
        case .uniform:
            break
        case .topToBottom, .bottomToTop:
            let down = s.fade.direction == .topToBottom
            position = (0..<(w * h)).map { i in
                let v = (Float(i / w) + 0.5) / Float(h)
                return down ? v : 1 - v
            }
        case .followLight:
            // The opaque end faces the light (`lightBearing`: clockwise from the top; y down here). It used to follow
            // the dial's knob, which stood a quarter turn from the light (2026-11-29).
            let b = document.lightBearing
            let lx = Float(sin(b)), ly = Float(-cos(b))
            let corners = [(0, 0), (w, 0), (0, h), (w, h)].map { Float($0.0) * lx + Float($0.1) * ly }
            let hi = corners.max()!, lo = corners.min()!, range = max(hi - lo, 1)
            position = (0..<(w * h)).map { i in
                let p = (Float(i % w) + 0.5) * lx + (Float(i / w) + 0.5) * ly
                return (hi - p) / range
            }
        case .outsideIn, .insideOut:
            let d = Self.distanceToEdge(coverage, w, h)
            let far = max(d.max() ?? 1, 1)
            let inward = s.fade.direction == .outsideIn
            position = d.map { inward ? $0 / far : 1 - $0 / far }
        }
        let value = Geometry(rect: rect, coverage: coverage, position: position)
        geometry[s.built.model.id] = (key, value)
        return value
    }

    /// Distance (pixels) from each inside pixel to the nearest outside one: two-pass chamfer on a 1 px border.
    static func distanceToEdge(_ coverage: [UInt8], _ w: Int, _ h: Int) -> [Float] {
        let pw = w + 2, ph = h + 2, big: Float = 1e9
        var d = [Float](repeating: 0, count: pw * ph)
        for y in 0..<h { for x in 0..<w where coverage[y * w + x] >= 128 { d[(y + 1) * pw + x + 1] = big } }
        let diag: Float = 1.4142
        for y in 1..<(ph - 1) {
            for x in 1..<(pw - 1) where d[y * pw + x] > 0 {
                let i = y * pw + x
                d[i] = min(d[i], d[i - 1] + 1, d[i - pw] + 1, d[i - pw - 1] + diag, d[i - pw + 1] + diag)
            }
        }
        for y in stride(from: ph - 2, through: 1, by: -1) {
            for x in stride(from: pw - 2, through: 1, by: -1) where d[y * pw + x] > 0 {
                let i = y * pw + x
                d[i] = min(d[i], d[i + 1] + 1, d[i + pw] + 1, d[i + pw + 1] + diag, d[i + pw - 1] + diag)
            }
        }
        var out = [Float](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { out[y * w + x] = d[(y + 1) * pw + x + 1] } }
        return out
    }
}
