import AppKit
import GlassRenderer
import Metal

/// Clear and Tinted in the exploded view. Each layer is measured once (`prepare`): rendered alone, over nothing and over
/// white, with and without its highlight, shadow and lens, which tells apart what it is made of. A view of the stack is
/// then put together from those parts on the GPU (`compose`), by the rules the renderer puts the flat icon together
/// with, each layer on its own plane; the system renders nothing for it.
///
/// The rules, read off the renderer's pictures of 82 icons (`--clearedgecheck` compares; about 0.001 off):
/// - The icon is one grey picture (white in its red channel, dark edges and shade in the green; in Tinted Dark the grey
///   times one colour), blended onto what is behind it as a whole.
/// - A group's fills go over one another first, then the group onto the groups below it, with its blend mode.
/// - Its highlights and dark edges lie over all its fills. An upper glass hides those of the glass under it.
/// - Its glass shows the picture of the groups below bent, blurred, or bent and then blurred; never its own group's.
/// - Shadows darken the groups below, before the blend.
/// - In Tinted Dark the plate's own light is part of the picture, under every layer (drawn with the plate, it shone
///   through the layers that cover it: up to 0.02 lighter at the top).
///
/// Used on the render queue of the `ExplodedRenderer` it belongs to.
final class MonoStack {
    /// What a layer is made of, and where it lies.
    struct Layer {
        var id: UUID
        var slot: Int                          // its plane
        var group: Int
        var mode: BlendMode, groupMode: BlendMode
        var glass: Bool
        var bends = false                      // shows what is below bent…
        var blur = 0.0                         // …or blurred: sigma, as a share of the canvas
        /// fill, cover, artwork's cover, artwork's fill | highlight, its cover, shadow, dark edge | shade, shape, opacity, glass
        var parts: [MTLTexture] = []
        var box = SIMD4<Float>(0, 0, 1, 1)     // the part of the canvas they hold: x, y, width, height, as shares of it
        var origin = SIMD2<UInt32>(0, 0)       // …and where it starts, in pixels
        var map: MTLTexture?                   // where its glass takes each pixel from: offset (share of the canvas), inside, known
    }

    /// The stack, measured: the same from every view.
    struct Prepared {
        var layers: [Layer]                    // bottom to top
        var shape: MTLTexture?                 // the icon's, which cuts every plane
        var light: MTLTexture?                 // the plate's (Tinted Dark)
        var reading: Reading
        var exact: Bool                        // the highlights in full (see `prepare`'s `quick`)
        var renders = 0, ms = 0.0
    }

    /// How a full-bleed picture reads as greys, and what the finished grey becomes.
    struct Reading {
        /// Clear and Tinted Light: the red channel. Tinted Dark: along the tint.
        var weights = SIMD4<Float>(1, 0, 0, 0)
        var veil: Float = 0.85059              // what white reads as
        var dark: Float = 1                    // 1 when the green channel holds the dark edges
        var tint = SIMD4<Float>(0, 0, 0, 0)    // Tinted Dark's colour (w 1)
    }

    private static let device = MTLCreateSystemDefaultDevice()
    private let queue: MTLCommandQueue
    private let pipelines: Pipelines
    private var device: MTLDevice { queue.device }

    /// nil where the GPU can't run it (the view falls back on `ExplodedRenderer`'s planes without a backdrop).
    init?() {
        guard let pipelines = Pipelines.shared, let queue = Self.device?.makeCommandQueue() else { return nil }
        self.pipelines = pipelines
        self.queue = queue
    }

    /// The shaders, compiled once.
    private struct Pipelines {
        let light, begin, layer, end, finish: MTLRenderPipelineState
        let parts, relight, box, bend, grow, gather, blur, unlit: MTLComputePipelineState

        static let shared: Pipelines? = {
            guard let device = MonoStack.device else { return nil }
            do { return try Pipelines(device) } catch { print("MonoStack: \(error)"); return nil }
        }()

        private init(_ device: MTLDevice) throws {
            let library = try device.makeLibrary(source: MonoStack.shaders, options: nil)
            func draw(_ vertex: String, _ fragment: String, targets: Int) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = library.makeFunction(name: vertex)
                d.fragmentFunction = library.makeFunction(name: fragment)
                for i in 0..<targets { d.colorAttachments[i].pixelFormat = .rgba16Float }
                return try device.makeRenderPipelineState(descriptor: d)
            }
            func compute(_ name: String) throws -> MTLComputePipelineState {
                guard let f = library.makeFunction(name: name) else { throw CocoaError(.featureUnsupported) }
                return try device.makeComputePipelineState(function: f)
            }
            light = try draw("planeView", "addPlateLight", targets: 4)
            begin = try draw("wholeView", "beginGroup", targets: 4)
            layer = try draw("planeView", "addLayer", targets: 4)
            end = try draw("wholeView", "endGroup", targets: 4)
            finish = try draw("wholeView", "finishView", targets: 1)
            parts = try compute("measureParts")
            relight = try compute("measureLight")
            box = try compute("measureBox")
            bend = try compute("measureBend")
            grow = try compute("growBend")
            gather = try compute("gatherBelow")
            blur = try compute("blurBelow")
            unlit = try compute("takeLight")
        }
    }
    /// Compiles the shaders ahead of the first view.
    static func warm() { DispatchQueue.global(qos: .utility).async { _ = Pipelines.shared } }

    // MARK: What is kept

    private struct Kept {
        var one: SceneDocument, still: SceneDocument   // the layer's plane, and without its light
        var scale: Double
        var veil: Float
        var exact: Bool
        var layer: Layer
    }
    private var kept: [UUID: Kept] = [:]                                        // each layer as last measured
    private var maps: [UUID: (key: SceneDocument, map: MTLTexture)] = [:]       // a glass bends the same whatever its colour, light and scale
    private var engines: [UUID: (parts: RenderEngine, map: RenderEngine)] = [:]
    private let colourEngine = RenderEngine()
    private var reading: (key: SceneDocument, reading: Reading)?
    private var light: (key: SceneDocument, scale: Double, light: MTLTexture?)?
    private var targets: [MTLTexture] = []                                      // the view's (`compose`)
    private var blurred: [String: MTLTexture] = [:]
    private var pool: [(surface: IOSurface, texture: MTLTexture)] = []
    private var turn = 0
    private(set) var gpuMs = 0.0

    /// Frees the measured parts and the view's textures. The engines stay, as `ExplodedRenderer.releasePlanes` says.
    func release() {
        kept = [:]
        maps = [:]
        light = nil
        targets = []
        blurred = [:]
        pool = []
    }

    // MARK: Measuring the layers

    /// Icon steps of a full-bleed picture: the plate step (0x1) on, without the plate's rim (the bottom plane's). It
    /// draws no plate here, but without it glass edges are encoded with white light over their dark edges.
    static let bleedSteps = 0x801
    static var leavesPlateStepOut = false   // --clearedgecheck only: as if it were off

    /// At most this many layers measured at once: all at once was a sixth faster, but an icon of 20 layers took 2.8 GB
    /// meanwhile (three: 1.6 GB). Zoomed in, a render has up to four times the pixels.
    private static func lanes(at scale: Double) -> Int { scale > 1.25 ? 2 : 3 }

    /// Every layer's parts. `white`, `black`: pictures of the planes' size (`ExplodedRenderer.veil`); `shape`: the icon's.
    /// A layer unchanged since the last time is taken over, one under another light only has its highlight and edges
    /// measured again. `quick`: while the light turns, that takes one render instead of three, the highlight's cover
    /// guessed from its brightness (0.0006 off on average).
    func prepare(_ d: SceneDocument, slots: [ExplodedRenderer.Slot], scale: Double, white: CGImage, black: CGImage,
                 shape: IOSurface?, quick: Bool = false) -> Prepared {
        let start = CFAbsoluteTimeGetCurrent()
        let list = slots.enumerated().filter { $0.element.group >= 0 && !$0.element.shadow }
        for (_, s) in list where engines[s.id] == nil { engines[s.id] = (RenderEngine(), RenderEngine()) }
        engines = engines.filter { id, _ in list.contains { $0.element.id == id } }
        for (_, e) in engines { for e in [e.parts, e.map] { Self.setUp(e) } }

        let reading = reading(of: d)
        let ground = d.appearance == .tintedDark ? black : nil   // keeps the plate's light out of the picture
        let before = kept
        var made = [(kept: Kept, renders: Int)?](repeating: nil, count: list.count)
        made.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let out = out
            // A lane's layers one after another, in a pool each (what the renders leave autoreleased piles up otherwise).
            let next = NSLock()
            nonisolated(unsafe) var k = 0
            let known = list.allSatisfy { before[$0.element.id].map { $0.scale == scale && $0.one.appearance == d.appearance } ?? false }
            let lanes = known ? list.count : Self.lanes(at: scale)   // (known: only what changed is measured, the light or a layer)
            DispatchQueue.concurrentPerform(iterations: min(lanes, list.count)) { _ in
                while true {
                    next.lock(); let i = k; k += 1; next.unlock()
                    guard i < list.count else { return }
                    autoreleasepool {
                        let (slot, s) = list[i]
                        out[i] = self.measure(d, s, slot: slot, lowest: s.group == list[0].element.group, scale: scale, reading: reading,
                                              white: white, ground: ground, before: before[s.id], quick: quick)
                    }
                }
            }
        }
        kept = Dictionary(uniqueKeysWithValues: made.compactMap { $0.map { ($0.kept.layer.id, $0.kept) } })
        maps = maps.filter { kept[$0.key] != nil }
        return Prepared(layers: made.compactMap { $0?.kept.layer }, shape: shape.flatMap { texture($0) }, light: plateLight(of: d, scale: scale), reading: reading,
                        exact: made.allSatisfy { $0?.kept.exact ?? true }, renders: made.reduce(0) { $0 + ($1?.renders ?? 0) },
                        ms: (CFAbsoluteTimeGetCurrent() - start) * 1000)
    }

    private static func setUp(_ e: RenderEngine) {
        e.fullBleed = true
        e.iconSteps = leavesPlateStepOut ? 0x800 : bleedSteps
    }

    /// A layer's documents, each leaving something out.
    private struct Variants {
        let one: SceneDocument                 // as it is
        var noLens: SceneDocument              // without blur and refraction,
        var bright: SceneDocument              // …without its shadow,
        var quiet: SceneDocument               // …without its highlight
        var shaded: SceneDocument              // without lens and highlight: with its shadow
        var artwork: SceneDocument             // not glass at all
        var solid: SceneDocument               // its shape, white
        var clear: SceneDocument               // its glass alone: the artwork may hide all that lies below

        init(_ one: SceneDocument) {
            func isReal(_ l: LayerModel) -> Bool { l.id != RenderEngine.invisibleLayerID }
            func with(_ d: SceneDocument, _ change: (inout GroupModel) -> Void) -> SceneDocument {
                var d = d
                change(&d.groups[0])
                return d
            }
            self.one = one
            noLens = with(one) { $0.blurOn = false; $0.refractionOn = false }
            bright = with(noLens) { $0.shadowOpacity = 0 }
            quiet = with(bright) { $0.specular = .off }
            shaded = with(noLens) { $0.specular = .off }
            artwork = with(bright) { g in
                g.opacity = 1
                g.translucencyOn = false
                for i in g.layers.indices { g.layers[i].glass = false; g.layers[i].blendMode = .normal }
            }
            solid = with(artwork) { g in
                g.layers.removeAll { !isReal($0) }
                for i in g.layers.indices { g.layers[i].opacity = 1; g.layers[i].fill = Fill(kind: .solid, color: .white) }
            }
            clear = with(one) { g in
                g.blurOn = false
                g.opacity = 1
                for i in g.layers.indices where isReal(g.layers[i]) { g.layers[i].opacity = 0; g.layers[i].blendMode = .normal }
            }
        }
    }

    /// An engine's renders of one layer; the same picture isn't made twice.
    private final class Shots {
        private let stack: MonoStack, engine: RenderEngine, scale: Double
        private var made: [(d: SceneDocument, over: CGImage?, picture: MTLTexture)] = []
        private(set) var count = 0
        init(_ stack: MonoStack, _ engine: RenderEngine, scale: Double) { self.stack = stack; self.engine = engine; self.scale = scale }

        func callAsFunction(_ d: SceneDocument, over: CGImage?) -> MTLTexture? {
            if let old = made.first(where: { $0.over === over && $0.d == d }) { return old.picture }
            engine.backgroundOverride = over
            defer { engine.backgroundOverride = nil }
            count += 1
            guard let picture = engine.render(d, scale: scale, cached: true).image.flatMap(RenderEngine.surface).flatMap({ stack.texture($0) }) else { return nil }
            made.append((d, over, picture))
            return picture
        }
    }

    /// `lowest`: of the lowest group, whose glass has nothing to show.
    private func measure(_ d: SceneDocument, _ s: ExplodedRenderer.Slot, slot: Int, lowest: Bool, scale: Double, reading: Reading,
                         white: CGImage, ground: CGImage?, before: Kept?, quick: Bool) -> (Kept, Int)? {
        let g = d.groups[s.group], l = g.layers[s.layer]
        var one = ExplodedRenderer.plane(d, group: s.group, layer: s.layer, keepsTranslucency: g.individualLighting, keepsShadow: true)
        one.groups[0].blendMode = .normal
        if !l.glass { one.groups[0].specular = .off; one.groups[0].blurOn = false; one.groups[0].refractionOn = false }
        let still = ExplodedRenderer.geometry(one)
        var layer = Layer(id: s.id, slot: slot, group: s.group, mode: l.blendMode, groupMode: g.blendMode, glass: l.glass)
        if l.glass, !lowest {
            layer.bends = ExplodedRenderer.refracts(d, group: s.group)
            layer.blur = ExplodedRenderer.blurs(d, group: s.group) ? g.blur / 16 : 0
        }
        let shot = Shots(self, engines[s.id]!.parts, scale: scale)

        if let before, before.scale == scale, before.veil == reading.veil, before.still == still, !layer.bends || before.layer.map != nil {
            (layer.parts, layer.box, layer.origin, layer.map) = (before.layer.parts, before.layer.box, before.layer.origin, before.layer.map)
            var now = Kept(one: one, still: still, scale: scale, veil: reading.veil, exact: true, layer: layer)
            if !l.glass { return (now, 0) }
            if before.one == one, before.exact || quick { now.exact = before.exact; return (now, 0) }
            guard let parts = relight(layer, Variants(one), shot, reading: reading, white: white, ground: ground, quick: quick) else { return nil }
            now.layer.parts = parts
            now.exact = !quick
            return (now, shot.count)
        }

        let v = Variants(one)
        guard measureParts(&layer, v, shot, reading: reading, white: white, ground: ground) else { return nil }
        var count = shot.count
        if layer.bends {
            guard let (map, renders) = bend(s.id, v, reading: reading, black: ground == nil ? nil : Self.levels.black) else { return nil }
            layer.map = map
            count += renders
        }
        return (Kept(one: one, still: still, scale: scale, veil: reading.veil, exact: true, layer: layer), count)
    }

    /// The layer's parts, from its renders over nothing (black in Tinted Dark) and over white: what it lets through of
    /// the white is what it doesn't cover.
    private func measureParts(_ layer: inout Layer, _ v: Variants, _ shot: Shots, reading: Reading, white: CGImage, ground: CGImage?) -> Bool {
        guard let own0 = shot(v.one, over: ground), let own1 = shot(v.one, over: white),
              let quiet0 = shot(v.quiet, over: ground), let quiet1 = shot(v.quiet, over: white),
              let art0 = shot(v.artwork, over: ground), let art1 = shot(v.artwork, over: white) else { return false }
        var glass = (quiet0, quiet1, quiet0, art0)
        if layer.glass {
            guard let bright0 = shot(v.bright, over: ground), let bright1 = shot(v.bright, over: white),
                  let shaded = shot(v.shaded, over: ground), let solid = shot(v.solid, over: ground) else { return false }
            glass = (bright0, bright1, shaded, solid)
        }
        let w = own0.width, h = own0.height
        guard let whole = make(3, w, h), let bounds = device.makeBuffer(bytes: [UInt32.max, UInt32.max, 0, 0], length: 16, options: .storageModeShared) else { return false }
        run { c in
            c.setComputePipelineState(pipelines.parts)
            for (i, t) in ([own0, own1, art0, art1, quiet0, quiet1, glass.0, glass.1, glass.2, glass.3] + whole).enumerated() { c.setTexture(t, index: i) }
            set(c, reading, layer.glass ? 1 : 0)
            dispatch(c, w, h)
            c.setComputePipelineState(pipelines.box)
            for (i, t) in whole.enumerated() { c.setTexture(t, index: i) }
            c.setBuffer(bounds, offset: 0, index: 0)
            dispatch(c, w, h)
        }
        // Only the part of the canvas the layer draws on is kept (a little more, for the smaller mipmaps).
        let b = bounds.contents().assumingMemoryBound(to: UInt32.self), margin = 6
        let empty = b[0] == .max
        let x = empty ? 0 : max(Int(b[0]) - margin, 0), y = empty ? 0 : max(Int(b[1]) - margin, 0)
        let cw = empty ? 1 : min(Int(b[2]) + margin + 1, w) - x, ch = empty ? 1 : min(Int(b[3]) + margin + 1, h) - y
        guard let parts = make(3, cw, ch, mipmaps: true), let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else { return false }
        for (from, to) in zip(whole, parts) {
            blit.copy(from: from, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: x, y: y, z: 0), sourceSize: MTLSize(width: cw, height: ch, depth: 1),
                      to: to, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            if to.mipmapLevelCount > 1 { blit.generateMipmaps(for: to) }
        }
        blit.endEncoding()
        finish(cb)
        layer.parts = parts
        layer.origin = SIMD2(UInt32(x), UInt32(y))
        layer.box = SIMD4(Float(x) / Float(w), Float(y) / Float(h), Float(cw) / Float(w), Float(ch) / Float(h))
        return true
    }

    /// The parts under another light: the highlight and dark edges again, the rest as it was.
    private func relight(_ layer: Layer, _ v: Variants, _ shot: Shots, reading: Reading, white: CGImage, ground: CGImage?, quick: Bool) -> [MTLTexture]? {
        guard let bright0 = shot(v.bright, over: ground), let own = quick ? bright0 : shot(v.one, over: ground),
              let bright1 = quick ? bright0 : shot(v.bright, over: white) else { return nil }
        let w = layer.parts[0].width, h = layer.parts[0].height
        guard let fresh = make(2, w, h, mipmaps: true) else { return nil }
        run(mipmaps: fresh) { c in
            c.setComputePipelineState(pipelines.relight)
            for (i, t) in ([own, bright0, bright1] + layer.parts + fresh).enumerated() { c.setTexture(t, index: i) }
            set(c, reading, quick ? 1 : 0)
            var origin = layer.origin
            c.setBytes(&origin, length: 8, index: 3)
            dispatch(c, w, h)
        }
        return [layer.parts[0]] + fresh
    }

    // MARK: Where a glass takes each pixel from

    private static let side = 512                       // the test pictures' and the map's
    private static let periods: [Float] = [512, 64]     // of the waves, pixels: the long one finds the pixel, the short one sharpens it
    private static let levels: (white: CGImage, black: CGImage) = (test { _, _ in 1 }, test { _, _ in 0 })
    /// Waves over the canvas, in both directions, as cosine and sine: what a glass shows of them is the phase, and that
    /// the place, of what it bends there.
    private static let waves: [CGImage] = periods.flatMap { p in
        let k = 2 * Float.pi / p
        return [test { x, _ in 0.5 + 0.5 * cos(k * x) }, test { x, _ in 0.5 + 0.5 * sin(k * x) },
                test { _, y in 0.5 + 0.5 * cos(k * y) }, test { _, y in 0.5 + 0.5 * sin(k * y) }]
    }
    /// A grey picture, but its outermost pixels (see `ExplodedRenderer.veil`).
    private static func test(_ grey: (Float, Float) -> Float) -> CGImage {
        var px = FloatPixels(w: side, h: side)
        for y in 1..<(side - 1) { for x in 1..<(side - 1) { let v = grey(Float(x) + 0.5, Float(y) + 0.5); px.set(x, y, v, v, v, 1) } }
        return px.image()
    }
    private static func testScale(_ d: SceneDocument) -> Double { Double(side) / max(d.previewCanvas.width, 1) }

    private let mapLock = NSLock()
    private func bend(_ id: UUID, _ v: Variants, reading: Reading, black: CGImage?) -> (MTLTexture, renders: Int)? {
        let key = ExplodedRenderer.geometry(v.clear)
        mapLock.lock(); let old = maps[id]; mapLock.unlock()
        if let old, old.key == key { return (old.map, 0) }
        let shot = Shots(self, engines[id]!.map, scale: Self.testScale(v.clear))
        guard let low = shot(v.clear, over: black), let high = shot(v.clear, over: Self.levels.white), let shape = shot(v.solid, over: black) else { return nil }
        let seen = Self.waves.compactMap { shot(v.clear, over: $0) }
        guard seen.count == Self.waves.count, let maps = make(2, low.width, low.height) else { return nil }
        run { c in
            c.setComputePipelineState(pipelines.bend)
            for (i, t) in ([low, high, shape, maps[0]] + seen).enumerated() { c.setTexture(t, index: i) }
            set(c, reading, Float(Self.periods.count))
            c.setBytes(Self.periods, length: 4 * Self.periods.count, index: 1)
            dispatch(c, low.width, low.height)
            c.setComputePipelineState(pipelines.grow)
            for (i, t) in [maps[0], maps[1], shape].enumerated() { c.setTexture(t, index: i) }
            dispatch(c, low.width, low.height)
        }
        mapLock.lock(); self.maps[id] = (key, maps[1]); mapLock.unlock()
        return (maps[1], shot.count)
    }

    // MARK: Reading the pictures

    /// What white comes out as in this appearance and, in Tinted Dark, the colour everything is a grey of. That colour
    /// differs a little with glass in the scene and without; the weights read white as 1 off either.
    private func reading(of d: SceneDocument) -> Reading {
        let key = ExplodedRenderer.geometry(d)
        if let reading, reading.key == key { return reading.reading }
        Self.setUp(colourEngine)
        func brightest(_ x: SceneDocument) -> SIMD4<Float>? {
            colourEngine.backgroundOverride = Self.levels.white
            defer { colourEngine.backgroundOverride = nil }
            guard let s = colourEngine.render(x, scale: Self.testScale(x), cached: true).image.flatMap(RenderEngine.surface) else { return nil }
            s.lock(options: .readOnly, seed: nil)
            defer { s.unlock(options: .readOnly, seed: nil) }
            var best = SIMD4<Float>(repeating: 0)
            for y in stride(from: 4, to: s.height - 4, by: 8) {
                let row = (s.baseAddress + y * s.bytesPerRow).assumingMemoryBound(to: Float16.self)
                for x in stride(from: 4, to: s.width - 4, by: 8) {
                    let c = SIMD4(Float(row[x * 4]), Float(row[x * 4 + 1]), Float(row[x * 4 + 2]), 0)
                    if c.sum() > best.sum() { best = c }
                }
            }
            return best
        }
        var bare = d
        bare.groups = []
        var r = Reading()
        let plain = brightest(bare) ?? SIMD4(r.veil, 0, 0, 0)
        if d.appearance == .tintedDark, let first = d.groups.first(where: { !$0.layers.isEmpty }) {
            var g = first, clear = LayerModel(name: "clear", kind: .shape, x: d.canvasWidth / 2, y: d.canvasHeight / 2)
            clear.id = RenderEngine.invisibleLayerID
            clear.fill = Fill(kind: .solid, color: RGBA(r: 0, g: 0, b: 0, a: 0))
            clear.width = d.canvasWidth
            clear.height = d.canvasHeight
            clear.radius = 0
            clear.glass = true
            g.layers = [clear]
            g.visible = true
            g.opacity = 1
            g.blendMode = .normal
            g.blurOn = false
            g.refractionOn = false
            g.translucencyOn = false
            if g.specular == .off { g.specular = .automatic }
            var glassy = bare
            glassy.groups = [g]
            let glass = brightest(glassy) ?? plain, apart = glass - plain, n = (apart * apart).sum()
            let along = n > 1e-6 ? plain - apart * ((plain * apart).sum() / n) : plain
            r = Reading(weights: along / max((along * along).sum(), 1e-6), veil: 1, dark: 0)
            // The icon's own: the one its picture lies on.
            let own = brightest(d) ?? glass
            func off(_ c: SIMD4<Float>) -> Float { let e = own - c * ((own * c).sum() / max((c * c).sum(), 1e-6)); return (e * e).sum() }
            r.tint = off(plain) < off(glass) ? plain : glass
            r.tint.w = 1
        } else {
            r.veil = max(plain.x, 0.05)
        }
        reading = (key, r)
        return r
    }

    /// The light the plate adds in Tinted Dark (the picture of the icon with nothing on it); there is none in the others.
    private func plateLight(of d: SceneDocument, scale: Double) -> MTLTexture? {
        guard d.appearance == .tintedDark else { return nil }
        var bare = d
        bare.groups = []
        let key = ExplodedRenderer.geometry(bare)   // (it stays where it is when the light turns)
        if let light, light.key == key, light.scale == scale { return light.light }
        let made = colourEngine.render(bare, scale: scale, cached: true).image.flatMap(RenderEngine.surface).flatMap { texture($0) }
        light = (key, scale, made)
        return made
    }

    /// The plate without the light `compose` draws under the layers: that light on it is the plate again.
    func withoutLight(_ plate: IOSurface, _ s: Prepared) -> IOSurface? {
        guard let light = s.light, light.width == plate.width, light.height == plate.height, let from = texture(plate),
              let out = IOSurface(properties: [.width: plate.width, .height: plate.height, .bytesPerElement: 8, .pixelFormat: kCVPixelFormatType_64RGBAHalf]),
              let to = texture(out, usage: .shaderWrite) else { return nil }
        run { c in
            var tint = s.reading.tint
            c.setComputePipelineState(pipelines.unlit)
            for (i, t) in [from, light, to].enumerated() { c.setTexture(t, index: i) }
            set(c, s.reading, 0)
            c.setBytes(&tint, length: 16, index: 1)
            dispatch(c, plate.width, plate.height)
        }
        if let space = Rasterizer.extendedSRGB.copyPropertyList() { IOSurfaceSetValue(out, kIOSurfaceColorSpace, space) }
        return out
    }

    // MARK: A view

    /// A layer's plane as the shaders take it.
    private struct Plane {
        var x, y, origin: SIMD4<Float>   // the canvas's sides and corner, in homogeneous view pixels
        var view: SIMD4<Float>           // width, height, 1 / width, 1 / height
        var veil: Float
        var mode: Int32, glass: Int32
        var look: Int32                  // 1 bends, 2 blurs, 3 both, 0 neither
        var box: SIMD4<Float>
    }

    /// The stack as `p` sees it (in pixels of `size`): the encoded picture the view blends onto the stage and the plate.
    func compose(_ s: Prepared, _ p: ExplodeProjection, size: CGSize) -> IOSurface? {
        let width = Int(size.width), height = Int(size.height)
        guard width > 0, height > 0, let out = surface(width, height), let cb = queue.makeCommandBuffer() else { return nil }
        if targets.first?.width != width || targets.first?.height != height {
            // Two pictures (a group's glass reads the one below while it is drawn into the other), and what is known of
            // the group being drawn, which never leaves the GPU's tiles.
            guard let pictures = make(2, width, height, usage: [.shaderRead, .renderTarget]),
                  let group = make(3, width, height, usage: .renderTarget, storage: .memoryless) else { targets = []; return nil }
            targets = pictures + group
        }
        let view = CGRect(origin: .zero, size: CGSize(width: width, height: height))
        let planes = s.layers.map { plane($0, p, view.size, veil: s.reading.veil) }
        let places = s.layers.map { place($0, p, in: view) }
        let base = Layer(id: ExplodedRenderer.backgroundID, slot: 0, group: -1, mode: .normal, groupMode: .normal, glass: false)
        let lit = s.light == nil ? .zero : place(base, p, in: view)
        let area = (places + [lit]).reduce(CGRect.null) { $1.isEmpty ? $0 : $0.union($1) }
        guard !area.isNull else { return clear(out, cb) }

        func clip(_ e: MTLRenderCommandEncoder, _ r: CGRect) {
            e.setScissorRect(MTLScissorRect(x: Int(r.minX), y: Int(r.minY), width: Int(r.width), height: Int(r.height)))
        }
        func draw(into picture: MTLTexture) -> MTLRenderCommandEncoder {
            let d = MTLRenderPassDescriptor()
            for (i, t) in ([picture] + targets[2...]).enumerated() {
                d.colorAttachments[i].texture = t
                d.colorAttachments[i].loadAction = .clear
                d.colorAttachments[i].storeAction = i == 0 ? .store : .dontCare
                d.colorAttachments[i].clearColor = MTLClearColorMake(0, 0, 0, i == 0 ? 1 : 0)
            }
            let e = cb.makeRenderCommandEncoder(descriptor: d)!
            clip(e, area)
            return e
        }
        var now = 0   // the picture being drawn
        var e = draw(into: targets[now])
        if let light = s.light, !lit.isEmpty {
            var u = plane(base, p, view.size, veil: s.reading.veil), weights = s.reading.weights
            e.setRenderPipelineState(pipelines.light)
            e.setVertexBytes(&u, length: MemoryLayout<Plane>.stride, index: 0)
            e.setFragmentBytes(&weights, length: 16, index: 0)
            e.setFragmentTexture(light, index: 0)
            e.setFragmentTexture(s.shape, index: 3)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        var n = 0
        while n < s.layers.count {
            var m = n
            while m < s.layers.count, s.layers[m].group == s.layers[n].group { m += 1 }
            defer { n = m }
            let here = places[n..<m].reduce(CGRect.null) { $1.isEmpty ? $0 : $0.union($1) }
            if here.isNull { continue }
            let looks = n > 0 && (n..<m).contains { planes[$0].look > 0 && !places[$0].isEmpty }
            var soft: [Int: MTLTexture] = [:]
            if looks {   // its glass shows the picture so far
                e.endEncoding()
                let below = targets[now]
                now = 1 - now
                for j in n..<m where s.layers[j].blur > 0 && !places[j].isEmpty { soft[j] = blurBelow(s.layers[j], planes[j], at: j, below, cb) }
                e = draw(into: targets[now])
                e.setFragmentTexture(below, index: 4)   // (carried over whole first)
            } else {
                e.setFragmentTexture(targets[1 - now], index: 4)
                clip(e, here)
            }
            var carries: Int32 = looks ? 1 : 0
            e.setRenderPipelineState(pipelines.begin)
            e.setFragmentBytes(&carries, length: 4, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            clip(e, here)
            e.setRenderPipelineState(pipelines.layer)
            for j in n..<m where !places[j].isEmpty {
                let l = s.layers[j], none = l.parts[2]
                var u = planes[j]
                if !looks { u.look = 0 }
                e.setVertexBytes(&u, length: MemoryLayout<Plane>.stride, index: 0)
                e.setFragmentBytes(&u, length: MemoryLayout<Plane>.stride, index: 0)
                for (i, t) in l.parts.enumerated() { e.setFragmentTexture(t, index: i) }
                e.setFragmentTexture(s.shape, index: 3)
                e.setFragmentTexture(l.map ?? none, index: 5)
                e.setFragmentTexture(soft[j] ?? none, index: 6)
                e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            var group = SIMD4<Float>(s.reading.veil, Float(s.layers[n].groupMode.number), 0, 0)
            e.setRenderPipelineState(pipelines.end)
            e.setFragmentBytes(&group, length: 16, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            clip(e, area)
        }
        e.endEncoding()
        return clear(out, cb) { e in
            clip(e, area)
            var tint = s.reading.tint
            e.setRenderPipelineState(self.pipelines.finish)
            e.setFragmentBytes(&tint, length: 16, index: 0)
            e.setFragmentTexture(self.targets[now], index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
    }

    /// The finished picture: black (nothing), with what `draw` draws.
    private func clear(_ out: (surface: IOSurface, texture: MTLTexture), _ cb: MTLCommandBuffer, _ draw: ((MTLRenderCommandEncoder) -> Void)? = nil) -> IOSurface? {
        let d = MTLRenderPassDescriptor()
        d.colorAttachments[0].texture = out.texture
        d.colorAttachments[0].loadAction = .clear
        d.colorAttachments[0].storeAction = .store
        d.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        guard let e = cb.makeRenderCommandEncoder(descriptor: d) else { return nil }
        draw?(e)
        e.endEncoding()
        finish(cb)
        gpuMs = (cb.gpuEndTime - cb.gpuStartTime) * 1000
        return cb.error == nil ? out.surface : nil
    }

    private func plane(_ l: Layer, _ p: ExplodeProjection, _ view: CGSize, veil: Float) -> Plane {
        let o = p.homogeneous(0, 0, plane: l.slot), x = p.homogeneous(p.canvas.width, 0, plane: l.slot), y = p.homogeneous(0, p.canvas.height, plane: l.slot)
        let w = Float(view.width), h = Float(view.height)
        return Plane(x: SIMD4(Float(x.x - o.x), Float(x.y - o.y), Float(x.w - o.w), 0), y: SIMD4(Float(y.x - o.x), Float(y.y - o.y), Float(y.w - o.w), 0),
                     origin: SIMD4(Float(o.x), Float(o.y), Float(o.w), 0), view: SIMD4(w, h, 1 / w, 1 / h), veil: veil,
                     mode: Int32(l.mode.number), glass: l.glass ? 1 : 0, look: (l.bends ? 1 : 0) + (l.blur > 0 ? 2 : 0), box: l.box)
    }

    /// Where a layer lies in the view, in whole pixels.
    private func place(_ l: Layer, _ p: ExplodeProjection, in view: CGRect) -> CGRect {
        var r = CGRect.null
        for (x, y) in [(0, 0), (1, 0), (0, 1), (1, 1)] as [(Float, Float)] {
            let h = p.homogeneous(Double(l.box.x + x * l.box.z) * p.canvas.width, Double(l.box.y + y * l.box.w) * p.canvas.height, plane: l.slot)
            guard h.w > 0.001 else { return view }   // a corner behind the camera
            r = r.union(CGRect(x: h.x / h.w, y: h.y / h.w, width: 0.01, height: 0.01))
        }
        let shown = r.insetBy(dx: -3, dy: -3).integral.intersection(view)
        return shown.isNull ? .zero : shown
    }

    /// What a blurring glass shows of the picture below, laid out in its own plane: bent first, if it bends too, then
    /// blurred within the glass.
    private func blurBelow(_ l: Layer, _ plane: Plane, at j: Int, _ below: MTLTexture, _ cb: MTLCommandBuffer) -> MTLTexture? {
        // As fine as the blur needs: 10 pixels to its sigma.
        let side = min(max(Int((10 / l.blur / 32).rounded(.up)) * 32, 128), 1024)
        func picture(_ k: Int) -> MTLTexture? {
            let key = "\(j) \(k) \(side)"
            if blurred[key] == nil { blurred[key] = make(1, side, side)?[0] }
            return blurred[key]
        }
        guard let a = picture(0), let b = picture(1), let c = cb.makeComputeCommandEncoder() else { return nil }
        var u = plane
        c.setComputePipelineState(pipelines.gather)
        for (i, t) in [below, a, l.map ?? l.parts[2]].enumerated() { c.setTexture(t, index: i) }
        c.setBytes(&u, length: MemoryLayout<Plane>.stride, index: 0)
        dispatch(c, side, side)
        let sigma = l.blur * Double(side), reach = min(Int((sigma * 2.2).rounded(.up)), 63)   // (the renderer's ends there too)
        let bell = (0...reach).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }, sum = bell[0] + 2 * bell.dropFirst().reduce(0, +)
        let weights = bell.map { Float($0 / sum) }
        c.setComputePipelineState(pipelines.blur)
        c.setBytes(weights, length: weights.count * 4, index: 1)
        for (from, to, x, y) in [(a, b, 1, 0), (b, a, 0, 1)] {
            var info = SIMD4<Int32>(Int32(x), Int32(y), Int32(reach), Int32(side))
            c.setTexture(from, index: 0)
            c.setTexture(to, index: 1)
            c.setBytes(&info, length: 16, index: 0)
            dispatch(c, side, side)
        }
        c.endEncoding()
        return a
    }

    // MARK: Metal

    private func texture(_ s: IOSurface, usage: MTLTextureUsage = .shaderRead) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: s.width, height: s.height, mipmapped: false)
        d.usage = usage
        d.storageMode = .shared
        return s.bytesPerElement == 8 ? device.makeTexture(descriptor: d, iosurface: s, plane: 0) : nil
    }

    private func make(_ n: Int, _ w: Int, _ h: Int, mipmaps: Bool = false, usage: MTLTextureUsage = [.shaderRead, .shaderWrite],
                      storage: MTLStorageMode = .private) -> [MTLTexture]? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: mipmaps)
        d.usage = usage
        d.storageMode = storage
        let made = (0..<n).compactMap { _ in device.makeTexture(descriptor: d) }
        return made.count == n ? made : nil
    }

    /// Compute work, waited for; then the mipmaps of `mipmaps`.
    private func run(mipmaps: [MTLTexture] = [], _ work: (MTLComputeCommandEncoder) -> Void) {
        guard let cb = queue.makeCommandBuffer(), let c = cb.makeComputeCommandEncoder() else { return }
        work(c)
        c.endEncoding()
        let levels = mipmaps.filter { $0.mipmapLevelCount > 1 }
        if !levels.isEmpty, let b = cb.makeBlitCommandEncoder() {
            for t in levels { b.generateMipmaps(for: t) }
            b.endEncoding()
        }
        finish(cb)
    }
    private func finish(_ cb: MTLCommandBuffer) {
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { print("MonoStack: \(error)") }
    }
    private func dispatch(_ c: MTLComputeCommandEncoder, _ w: Int, _ h: Int) {
        c.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
    }
    /// How to read the pictures, and one number of the kernel's own.
    private func set(_ c: MTLComputeCommandEncoder, _ r: Reading, _ own: Float) {
        var info = SIMD4<Float>(r.veil, own, r.dark, 0), weights = r.weights
        c.setBytes(&info, length: 16, index: 0)
        c.setBytes(&weights, length: 16, index: 2)
    }

    /// One the window server doesn't hold.
    private func surface(_ w: Int, _ h: Int) -> (surface: IOSurface, texture: MTLTexture)? {
        if pool.first?.surface.width != w || pool.first?.surface.height != h { pool = [] }
        turn += 1
        if pool.count > 2 {
            for i in pool.indices { let q = pool[(turn + i) % pool.count]; if !q.surface.isInUse { return q } }
        }
        guard let s = IOSurface(properties: [.width: w, .height: h, .bytesPerElement: 8, .pixelFormat: kCVPixelFormatType_64RGBAHalf]),
              let t = texture(s, usage: [.shaderRead, .renderTarget]) else { return nil }
        pool.append((s, t))
        return (s, t)
    }
}

private extension BlendMode {
    /// Its case in the shaders' `mixed`.
    var number: Int {
        switch self {
        case .normal: 0
        case .darken: 1
        case .multiply: 2
        case .plusDarker: 3
        case .lighten: 4
        case .screen: 5
        case .plusLighter: 6
        case .overlay: 7
        case .hardLight: 8
        case .softLight: 9
        }
    }
}
