import AppKit
import GlassRenderer
import Metal

/// The exploded view's picture. Each layer is measured once (`prepare`): rendered alone, over black (or nothing) and over
/// white, with and without its highlight, shadow and lens, which tells apart what it is made of. A view of the stack is
/// then put together from those parts on the GPU (`compose`), by the rules the renderer puts the flat icon together
/// with, each layer on its own plane; the system renders nothing for it.
///
/// The rules, read off the renderer's pictures of 82 icons in all appearances (`--stackcheck` compares):
/// - A group's fills go over one another first, then the group onto the groups below it, with its blend mode.
/// - Its highlights and dark edges lie over all its fills. An upper glass hides those of the glass under it. In Default and
///   Dark they make the colours under them more vivid, those seen through the glass too.
/// - Default and Dark: the dark band around a glass lies over what is below it, more vivid there too. Bands of several
///   groups don't add up: the darkest counts.
/// - Its glass shows the picture of the groups below bent, blurred, or bent and then blurred; never its own group's.
/// - Shadows darken the groups below, before the blend: in a layer's colour they are multiplied onto them, or lie over them
///   if the icon's background is dark. Under a group with a blend mode they show inside its glass too (`Cast`).
/// - Default and Dark: the picture starts with what is behind the icon and the icon's background, in colour. How much a
///   layer covers, its shadow and its glass are one number a pixel for all three colours (per colour they came out the same).
/// - Clear and Tinted: the picture is one grey (white in its red channel, dark edges and shade in the green; in Tinted
///   Dark the grey times one colour), blended onto what is behind it, the glass plate and the stage, as a whole. In Tinted
///   Dark the plate's own light is part of it, under every layer (drawn with the plate, it shone through the layers that
///   cover it: up to 0.02 lighter at the top).
///
/// A System Glass group of a scene can't be measured: the system draws it for every view over the picture so far.
///
/// Used on the render queue of the `ExplodedRenderer` it belongs to.
final class MeasuredStack {
    /// What a layer is made of, and where it lies.
    struct Layer {
        var id: UUID
        var slot: Int                          // its plane
        var group: Int
        var mode: BlendMode, groupMode: BlendMode
        var glass: Bool
        var bends = false                      // shows what is below bent…
        var blur = 0.0                         // …or blurred: sigma, as a share of the canvas's shorter side
        var groupOpacity = 1.0
        var cast = Cast.asDrawn
        var filled = 0.0                       // the opacity of the colour a bitmap or shape is filled with; 0: it has its own colours
        /// Its fill and cover (a grey's: fill, dark edge, shade, cover) | its highlight and that one's cover | its shadow,
        /// the artwork's cover, its opacity, its glass | the artwork's fill (only for a blend mode).
        var parts: [MTLTexture] = []
        var castColour: MTLTexture?            // its shadow's, over nothing (only for a shadow in its colour that needs it)
        var box = SIMD4<Float>(0, 0, 1, 1)     // the part of the canvas they hold: x, y, width, height, as shares of it
        /// Where its glass takes each pixel from: offset (shares of the canvas), inside, known. With chromatic dispersion
        /// green's, red's and blue's.
        var maps: [MTLTexture] = []
        var system: SceneDocument?             // a System Glass group (`parts`: where it changes what is behind it)

        fileprivate func looksLike(_ o: Layer) -> Bool {
            func same(_ a: [MTLTexture], _ b: [MTLTexture]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { $0 === $1 } }
            return mode == o.mode && groupMode == o.groupMode && groupOpacity == o.groupOpacity && bends == o.bends && blur == o.blur
                && cast == o.cast && filled == o.filled && castColour === o.castColour && same(parts, o.parts) && same(maps, o.maps) && system == o.system
        }
    }

    /// How a layer's shadow is measured and drawn.
    enum Cast: Int32 {
        case asDrawn        // with the layer: a colour's lies over what is below, as if in its fill
        case multiplied     // the same, but its colour is multiplied onto what is below
        // Of a group with a blend mode, which shows it through its glass, and takes none of it on itself: measured alone.
        case alone, aloneMultiplied, aloneOver   // (grey; in a colour)
        var isAlone: Bool { rawValue >= Cast.alone.rawValue }
    }

    /// A view on its way: its picture can be shown once `done` is empty. Nothing else is drawn into that picture as long
    /// as someone holds this.
    final class Drawing: @unchecked Sendable {
        let done = DispatchGroup()
        fileprivate(set) var gpuMs = 0.0
        private let picture: Picture
        fileprivate init(_ p: Picture) { picture = p }
    }
    fileprivate final class Picture: @unchecked Sendable {
        let surface: IOSurface, texture: MTLTexture
        init(_ s: IOSurface, _ t: MTLTexture) { surface = s; texture = t }
    }

    /// The stack, measured: the same from every view.
    struct Prepared {
        var layers: [Layer]                    // bottom to top
        var canvas: CGSize, scale: Double
        var shape: MTLTexture?                 // the icon's, which cuts every plane
        var base: MTLTexture?                  // the bottom plane: the background (in Tinted Dark the plate's light)
        var rest: MTLTexture?                  // what the canvas shows more than the stack laid flat (`measureRest`)
        var reading: Reading
        var exact: Bool                        // the highlights in full (see `prepare`'s `quick`)
        var renders = 0, ms = 0.0
        fileprivate var kept: [UUID: Kept] = [:]   // how each layer was measured, for the next time

        /// What its layers hold on the GPU, but `counted`, bytes.
        func size(_ counted: inout Set<ObjectIdentifier>) -> Int {
            var sum = 0
            for t in layers.flatMap({ $0.parts + $0.maps + [$0.castColour].compactMap { $0 } }) + [base, rest].compactMap({ $0 }) where counted.insert(ObjectIdentifier(t)).inserted { sum += t.allocatedSize }
            return sum
        }

        /// Whether the planes both stacks have look the same in them.
        func looksLike(_ other: Prepared) -> Bool {
            let theirs = Dictionary(uniqueKeysWithValues: other.layers.map { ($0.id, $0) })
            return reading == other.reading && base === other.base && layers.allSatisfy { l in theirs[l.id].map { l.looksLike($0) } ?? true }
        }
    }

    /// What is behind the stack: a colour, and a picture of the view's size over it. For Clear and Tinted in `space`, the
    /// one they are blended in, which the finished picture is in then too.
    struct Stage {
        var colour: SIMD4<Float>
        var picture: MTLTexture?
        var space = Rasterizer.extendedSRGB
        static let black = Stage(colour: SIMD4(0, 0, 0, 1))
    }

    /// How a picture reads, and what the finished one becomes.
    struct Reading: Equatable {
        var colour = false                     // Default and Dark: as it is
        /// A grey's: in Clear and Tinted Light the red channel, in Tinted Dark along the tint. (In colour: for the shape
        /// and offsets of glass, which are the same in all three.)
        var weights = SIMD4<Float>(1, 0, 0, 0)
        var veil: Float = 0.85059              // what white reads as
        var dark: Float = 1                    // 1 when the green channel holds the dark edges
        var tint = SIMD4<Float>(0, 0, 0, 0)    // Tinted Dark's colour (w 1)

        static let colours = Reading(colour: true, weights: SIMD4(1 / 3, 1 / 3, 1 / 3, 0), veil: 1, dark: 0)
    }

    private static let device = MTLCreateSystemDefaultDevice()
    private let queue: MTLCommandQueue
    private let pipelines: (grey: Pipelines, colour: Pipelines)
    private var device: MTLDevice { queue.device }

    /// nil where the GPU can't run it (the view falls back on `ExplodedRenderer.renderChanges`).
    init?() {
        guard let pipelines = Self.shared, let queue = Self.device?.makeCommandQueue() else { return nil }
        self.pipelines = pipelines
        self.queue = queue
    }

    /// The shaders, compiled once for each kind of picture.
    private static let shared: (grey: Pipelines, colour: Pipelines)? = {
        guard let device else { return nil }
        do {
            let library = try device.makeLibrary(source: shaders, options: nil)
            return (try Pipelines(library, colour: false), try Pipelines(library, colour: true))
        } catch { print("MeasuredStack: \(error)"); return nil }
    }()
    /// Compiles the shaders ahead of the first view.
    static func warm() { DispatchQueue.global(qos: .utility).async { _ = shared } }

    private struct Pipelines {
        let stage, base, begin, layer, system, end, rest, plate, finish: MTLRenderPipelineState
        let parts, light, edges, box, bend, grow, change, difference, gather, blur: MTLComputePipelineState

        init(_ library: MTLLibrary, colour: Bool) throws {
            let kind = MTLFunctionConstantValues()
            var colour = colour
            kind.setConstantValue(&colour, type: .bool, index: 0)
            func draw(_ vertex: String, _ fragment: String) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = try library.makeFunction(name: vertex, constantValues: kind)
                d.fragmentFunction = try library.makeFunction(name: fragment, constantValues: kind)
                for i in 0..<5 { d.colorAttachments[i].pixelFormat = .rgba16Float }
                return try library.device.makeRenderPipelineState(descriptor: d)
            }
            func compute(_ name: String) throws -> MTLComputePipelineState {
                try library.device.makeComputePipelineState(function: library.makeFunction(name: name, constantValues: kind))
            }
            stage = try draw("wholeView", "addStage")
            base = try draw("planeView", "addBase")
            begin = try draw("wholeView", "beginGroup")
            layer = try draw("planeView", "addLayer")
            system = try draw("planeView", "addSystemGlass")
            end = try draw("wholeView", "endGroup")
            rest = try draw("planeView", "addRest")
            plate = try draw("planeView", "addPlate")
            finish = try draw("wholeView", "finishView")
            parts = try compute("measureParts")
            light = try compute("measureLight")
            edges = try compute("measureEdges")
            box = try compute("measureBox")
            bend = try compute("measureBend")
            grow = try compute("growBend")
            change = try compute("measureChange")
            difference = try compute("measureRest")
            gather = try compute("gatherBelow")
            blur = try compute("blurBelow")
        }
    }
    private func pipelines(_ r: Reading) -> Pipelines { r.colour ? pipelines.colour : pipelines.grey }

    // MARK: What is kept

    fileprivate struct Kept {
        var one: SceneDocument, still: SceneDocument   // the layer's plane, and without its light
        var scale: Double
        var veil: Float
        var exact: Bool
        var layer: Layer
        var spare: [MTLTexture] = []           // while the light turns: the parts before its last change,
        var pair = Pair()                      // …and the renders they were made from
    }
    private var maps: [UUID: (key: SceneDocument, maps: [MTLTexture])] = [:]    // a glass bends the same whatever its colour, light and scale
    private var engines: [UUID: (parts: RenderEngine, map: RenderEngine)] = [:]
    private let plainEngine = RenderEngine()                                    // the icon with nothing on it
    private var reading: (key: SceneDocument, reading: Reading)?
    private var base: (key: SceneDocument, scale: Double, picture: MTLTexture?)?
    private var under: [UUID: IOSurface] = [:]                                  // what each System Glass group has behind it
    private var targets: [MTLTexture] = []                                      // the view's (`compose`)
    /// Clear's and Tinted's glass plate: as handed over (`setPlate`), and with its smaller versions.
    private struct Plate { var surface: IOSurface, texture: MTLTexture, waits: Bool, small: MTLTexture? }
    private var plates: [Appearance: Plate] = [:]                               // guarded by plateLock
    private let plateLock = NSLock()
    private var blurred: [String: MTLTexture] = [:]
    private var pool: [Picture] = []
    private(set) var drawing: Drawing?                                          // the last view, perhaps still on the GPU

    /// Frees the measured parts and the view's textures. The engines stay, as `ExplodedRenderer.releasePlanes` says.
    func release() {
        maps = [:]
        base = nil
        under = [:]
        targets = []
        keepPlates([])
        blurred = [:]
        pool = []
    }

    // MARK: Measuring the layers

    /// Icon steps of Clear's and Tinted's full-bleed pictures: the plate step (0x1) on, without the plate's rim (the bottom
    /// plane's). It draws no plate here, but without it glass edges are encoded with white light over their dark edges.
    static let bleedSteps = 0x801
    /// Default's and Dark's: none. The stack cuts the planes to the icon's shape itself, and with the plate step every
    /// layer's picture had a highlight along the icon's outline (a faint line around each plane, and none as small as its
    /// artwork).
    static let colourSteps = 0
    static var leavesPlateStepOut = false   // --stackcheck only: as if it were off

    /// At most this many layers measured at once: all at once was a sixth faster, but an icon of 20 layers took 2.8 GB
    /// meanwhile (three: 1.6 GB). Zoomed in, a render has up to four times the pixels.
    private static func lanes(at scale: Double) -> Int { scale > 1.25 ? 2 : 3 }

    /// Every layer's parts. `white`, `black`: pictures of the planes' size (`ExplodedRenderer.veil`); `shape`: the icon's.
    /// A layer as it was in one of `known` (the newest first) is taken over, one under another light only has its highlight
    /// and edges measured again. `quick`: while the light turns, that takes one render instead of three (`Pair`), a small
    /// one with `halvesLight`.
    func prepare(_ d: SceneDocument, slots: [ExplodedRenderer.Slot], scale: Double, white: CGImage, black: CGImage,
                 shape: IOSurface?, known: [Prepared] = [], quick: Bool = false) -> Prepared {
        let start = CFAbsoluteTimeGetCurrent()
        let list = slots.enumerated().filter { $0.element.group >= 0 }
        for (_, s) in list where engines[s.id] == nil { engines[s.id] = (RenderEngine(), RenderEngine()) }
        engines = engines.filter { id, _ in list.contains { $0.element.id == id } }
        for (_, e) in engines { for e in [e.parts, e.map] { Self.setUp(e, for: d) } }

        let reading = reading(of: d)
        let onBlack = reading.colour || d.appearance == .tintedDark   // (keeps the plate's light out of the picture)
        let ruled = RenderEngine.appearanceRules(d)   // (Dark may colour layers from the icon's fill, which a plane is without)
        let before = Dictionary(uniqueKeysWithValues: list.map { s in (s.element.id, known.compactMap { $0.kept[s.element.id] }) })
        nonisolated(unsafe) var bottom: MTLTexture?
        var made = [(kept: Kept, renders: Int)?](repeating: nil, count: list.count)
        // System Glass first, on this thread: it waits for the main one, which may be this one (headless), waiting for the lanes.
        for (i, (slot, s)) in list.enumerated() where ExplodedRenderer.isSystemGlass(d, s.group) {
            made[i] = measureSystemGlass(ExplodedRenderer.plane(d, group: s.group, layer: s.layer), s, slot: slot, scale: scale, before: before[s.id] ?? [])
        }
        made.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let out = out
            // The bottom plane and the layers, a lane's one after another, in a pool each (what the renders leave autoreleased piles up otherwise).
            let next = NSLock()
            nonisolated(unsafe) var k = -1   // (-1: the bottom plane)
            let few = list.allSatisfy { before[$0.element.id]?.contains { $0.scale == scale && $0.one.appearance == d.appearance } ?? false }
            let lanes = few ? .max : Self.lanes(at: scale)   // (few: only what changed is measured, the light or a layer)
            DispatchQueue.concurrentPerform(iterations: min(lanes, list.count + 1)) { _ in
                while true {
                    next.lock(); let i = k; k += 1; next.unlock()
                    guard i < list.count else { return }
                    autoreleasepool {
                        if i < 0 { bottom = self.base(of: d, scale: scale); return }
                        let (slot, s) = list[i]
                        if ExplodedRenderer.isSystemGlass(d, s.group) { return }
                        out[i] = self.measure(ruled, s, slot: slot, lowest: !reading.colour && s.group == list[0].element.group, scale: scale, reading: reading,
                                              white: white, black: black, onBlack: onBlack, before: before[s.id] ?? [], quick: quick)
                    }
                }
            }
        }
        maps = maps.filter { id, _ in list.contains { $0.element.id == id } }
        return Prepared(layers: made.compactMap { $0?.kept.layer }, canvas: d.previewCanvas, scale: scale, shape: shape.flatMap { texture($0) },
                        base: bottom, reading: reading,
                        exact: made.allSatisfy { $0?.kept.exact ?? true }, renders: made.reduce(0) { $0 + ($1?.renders ?? 0) },
                        ms: (CFAbsoluteTimeGetCurrent() - start) * 1000, kept: Dictionary(uniqueKeysWithValues: made.compactMap { $0.map { ($0.kept.layer.id, $0.kept) } }))
    }

    private static func setUp(_ e: RenderEngine, for d: SceneDocument) {
        e.fullBleed = d.appearance.isMono
        e.iconSteps = !d.appearance.isMono ? colourSteps : leavesPlateStepOut ? 0x800 : bleedSteps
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
        var clear: SceneDocument               // its glass alone, without highlight: the artwork may hide all that lies below
        // Its shadow under its glass too: white and multiplied, it leaves what is below as it is but for the shadow, a
        // neutral one (one in its colour would be white; it is twice as strong). `own`: the same in its own colours.
        // `tint`, the shadow's colour: half there and adding its light, so nothing is cut at white. Each with the shadow
        // and without.
        var cast: (with: SceneDocument, without: SceneDocument)
        var own: (with: SceneDocument, without: SceneDocument)
        var tint: (with: SceneDocument, without: SceneDocument)

        /// Whether painting it white may change how transparent it is.
        var clears: Bool { one.groups[0].layers.contains { $0.kind == .image && Rasterizer.isSVG($0.path) } }

        init(_ whole: SceneDocument, _ kind: Cast) {
            func isReal(_ l: LayerModel) -> Bool { l.id != RenderEngine.invisibleLayerID }
            func with(_ d: SceneDocument, _ change: (inout GroupModel) -> Void) -> SceneDocument {
                var d = d
                change(&d.groups[0])
                return d
            }
            let one = kind.isAlone ? with(whole) { $0.shadowOpacity = 0 } : whole
            self.one = one
            func shadowed(_ mode: BlendMode, _ change: (inout LayerModel) -> Void) -> (SceneDocument, SceneDocument) {
                let d = with(whole) { g in
                    (g.blurOn, g.refractionOn, g.specular, g.blendMode) = (false, false, .off, mode)
                    for i in g.layers.indices where isReal(g.layers[i]) { g.layers[i].blendMode = .normal; change(&g.layers[i]) }
                }
                return (d, with(d) { $0.shadowOpacity = 0 })
            }
            cast = shadowed(.multiply) { $0.fill = Fill(kind: .solid, color: .white) }
            own = shadowed(.multiply) { _ in }
            cast.with.groups[0].shadow = .neutral
            own.with.groups[0].shadow = .neutral
            tint = shadowed(.plusLighter) { $0.opacity /= 2 }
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
                g.specular = .off
                g.opacity = 1
                for i in g.layers.indices where isReal(g.layers[i]) { g.layers[i].opacity = 0; g.layers[i].blendMode = .normal }
            }
        }
    }

    /// An engine's renders of one layer; the same picture isn't made twice.
    private final class Shots {
        private let stack: MeasuredStack, engine: RenderEngine
        let scale: Double
        private var made: [(d: SceneDocument, over: CGImage?, picture: MTLTexture)] = []
        private(set) var count = 0
        init(_ stack: MeasuredStack, _ engine: RenderEngine, scale: Double) { self.stack = stack; self.engine = engine; self.scale = scale }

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

    /// `lowest`: of the lowest group, whose glass has nothing to show (Clear and Tinted).
    private func measure(_ d: SceneDocument, _ s: ExplodedRenderer.Slot, slot: Int, lowest: Bool, scale: Double, reading: Reading,
                         white: CGImage, black: CGImage, onBlack: Bool, before: [Kept], quick: Bool) -> (Kept, Int)? {
        let g = d.groups[s.group], l = g.layers[s.layer]
        var one = ExplodedRenderer.plane(d, group: s.group, layer: s.layer)
        one.groups[0].blendMode = .normal
        if reading.colour {
            if one.groups[0].specular == .automatic { one.groups[0].specular = RenderEngine.automaticSpecular(d) }
            one.background = Fill(kind: .none)   // (not in these pictures: another one measures nothing again)
            one.generation = d.generation(of: g)
            one.groups[0].generation = nil
        }
        if !l.glass { one.groups[0].specular = .off; one.groups[0].blurOn = false; one.groups[0].refractionOn = false }
        let still = ExplodedRenderer.geometry(one)
        var layer = Layer(id: s.id, slot: slot, group: s.group, mode: l.blendMode, groupMode: g.blendMode, glass: l.glass)
        if l.glass, !lowest {
            layer.bends = ExplodedRenderer.refracts(d, group: s.group)
            layer.blur = ExplodedRenderer.blurs(d, group: s.group) ? g.blur / 16 : 0
        }
        layer.groupOpacity = g.opacity
        if RenderEngine.translucentFill(l) { layer.filled = l.opacity * (l.fill.kind == .solid ? l.fill.color.a : 1) }
        if l.glass, g.shadowOpacity > 0, g.shadow != .off {
            let coloured = reading.colour && g.shadow == .chromatic, multiplied = coloured && RenderEngine.multipliesShadows(d)
            layer.cast = g.blendMode == .normal ? (multiplied ? .multiplied : .asDrawn) : multiplied ? .aloneMultiplied : coloured ? .aloneOver : .alone
        }
        let known = before.filter { $0.scale == scale && $0.veil == reading.veil && $0.still == still && $0.layer.cast == layer.cast && (!layer.bends || !$0.layer.maps.isEmpty) }
        if let before = known.first(where: { $0.exact && $0.one == one }) ?? known.first {
            (layer.parts, layer.box, layer.maps, layer.castColour) = (before.layer.parts, before.layer.box, before.layer.maps, before.layer.castColour)
            var now = Kept(one: one, still: still, scale: scale, veil: reading.veil, exact: true, layer: layer)
            if !l.glass { return (now, 0) }
            if before.one == one, before.exact || quick { (now.exact, now.spare, now.pair) = (before.exact, before.spare, before.pair); return (now, 0) }
            var pair = before.pair
            guard let (parts, renders) = relight(layer, Variants(one, layer.cast), engines[s.id]!, scale: scale, reading: reading, white: white, black: black, onBlack: onBlack,
                                                 spare: before.spare, pair: &pair, quick: quick) else { return nil }
            // (Nothing draws with a quick one's parts any more: the next light's go there. Another stack may hold those in full.)
            if quick { (now.spare, now.pair) = (before.exact ? [] : before.layer.parts, pair) }
            now.layer.parts = parts
            now.exact = !quick
            return (now, renders)
        }

        let v = Variants(one, layer.cast), shot = Shots(self, engines[s.id]!.parts, scale: scale)
        guard measureParts(&layer, v, shot, reading: reading, white: white, ground: onBlack ? black : nil) else { return nil }
        var count = shot.count
        if layer.bends {
            guard let (maps, renders) = bend(s.id, v, reading: reading, onBlack: onBlack) else { return nil }
            layer.maps = maps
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
        var cast: [MTLTexture] = []   // its shadow: white with it and without, over nothing (a grey's), its own colours with and without, the shadow's colour
        let coloured = layer.cast != .asDrawn && layer.cast != .alone, art = layer.mode != .normal
        if layer.cast != .asDrawn {
            guard let with = shot(v.cast.with, over: white), let without = shot(v.cast.without, over: white),
                  let nothing = reading.colour ? with : shot(v.own.with, over: ground) else { return false }
            cast = [with, without, nothing, with, without]
            if v.clears, let with = shot(v.own.with, over: white), let without = shot(v.own.without, over: white) { cast[3...4] = [with, without] }
            if coloured {
                guard let with = shot(v.tint.with, over: ground), let without = shot(v.tint.without, over: ground) else { return false }
                cast += [with, without]
            }
        }
        let w = own0.width, h = own0.height
        guard let whole = make(5, w, h), let bounds = device.makeBuffer(bytes: [UInt32.max, UInt32.max, 0, 0], length: 16, options: .storageModeShared) else { return false }
        run { c in
            c.setComputePipelineState(pipelines(reading).parts)
            for (i, t) in ([own0, own1, art0, art1, quiet0, quiet1, glass.0, glass.1, glass.2, glass.3] + whole + cast).enumerated() { c.setTexture(t, index: i) }
            set(c, reading, layer.glass ? 1 : 0)
            var kind = layer.cast.rawValue
            c.setBytes(&kind, length: 4, index: 1)
            dispatch(c, w, h)
            c.setComputePipelineState(pipelines(reading).box)
            for (i, t) in whole[..<3].enumerated() { c.setTexture(t, index: i) }
            c.setBuffer(bounds, offset: 0, index: 0)
            dispatch(c, w, h)
        }
        // Only the part of the canvas the layer draws on is kept (a little more, for the smaller mipmaps).
        let b = bounds.contents().assumingMemoryBound(to: UInt32.self), margin = 6
        let empty = b[0] == .max
        let x = empty ? 0 : max(Int(b[0]) - margin, 0), y = empty ? 0 : max(Int(b[1]) - margin, 0)
        let cw = empty ? 1 : min(Int(b[2]) + margin + 1, w) - x, ch = empty ? 1 : min(Int(b[3]) + margin + 1, h) - y
        guard let parts = make(3 + (art ? 1 : 0) + (coloured ? 1 : 0), cw, ch, mipmaps: true), let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else { return false }
        for (from, to) in zip(whole[..<3] + (art ? [whole[3]] : []) + (coloured ? [whole[4]] : []), parts) {
            blit.copy(from: from, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: x, y: y, z: 0), sourceSize: MTLSize(width: cw, height: ch, depth: 1),
                      to: to, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            if to.mipmapLevelCount > 1 { blit.generateMipmaps(for: to) }
        }
        blit.endEncoding()
        finish(cb)
        layer.parts = Array(parts[..<(art ? 4 : 3)])
        layer.castColour = coloured ? parts.last : nil
        layer.box = SIMD4(Float(x) / Float(w), Float(y) / Float(h), Float(cw) / Float(w), Float(ch) / Float(h))
        return true
    }

    /// A quick relight at half the size, but no smaller than the test pictures.
    var halvesLight = false

    /// A quick relight's two renders: over nothing (or black) and over white. A frame renders one of them again, in turn:
    /// from one frame to the next the light turns little.
    fileprivate struct Pair {
        var pictures: [MTLTexture] = [], lights: [SIMD2<Double>] = [], older = 0
        func near(_ light: SIMD2<Double>) -> Bool { !lights.isEmpty && lights.allSatisfy { abs($0.x - light.x) < 0.2 && abs($0.y - light.y) < 0.2 } }
    }

    /// The parts under another light: the highlight and dark edges again, the rest as it was. `quick`: from `pair`.
    private func relight(_ layer: Layer, _ v: Variants, _ engines: (parts: RenderEngine, map: RenderEngine), scale: Double, reading: Reading,
                         white: CGImage, black: CGImage, onBlack: Bool, spare: [MTLTexture], pair: inout Pair, quick: Bool) -> (parts: [MTLTexture], renders: Int)? {
        let small = halvesLight ? min(scale, max(scale / 2, Tests.of(v.one).scale)) : scale, ground = onBlack ? black : nil
        let shot = quick && small < scale ? Shots(self, engines.map, scale: small) : Shots(self, engines.parts, scale: scale)
        let own, bright0, bright1: MTLTexture
        if quick {
            // (In Default and Dark as it is: the highlight is another without the lens. In Clear and Tinted the dark edges are
            // read from the one without.)
            let d = reading.colour ? v.one : v.bright, light = SIMD2(d.lightAngle, d.lightIntensity)
            if pair.near(light), pair.pictures[0].width == Int((v.one.previewCanvas.width * shot.scale).rounded()) {
                guard let again = shot(d, over: pair.older == 0 ? ground : white) else { return nil }
                (pair.pictures[pair.older], pair.lights[pair.older]) = (again, light)
                pair.older = 1 - pair.older
            } else {
                guard let low = shot(d, over: ground), let high = shot(d, over: white) else { return nil }
                pair = Pair(pictures: [low, high], lights: [light, light])
            }
            (own, bright0, bright1) = (pair.pictures[0], pair.pictures[0], pair.pictures[1])
        } else {
            guard let a = shot(v.one, over: ground), let b = shot(v.bright, over: ground), let c = shot(v.bright, over: white) else { return nil }
            (own, bright0, bright1) = (a, b, c)
        }
        let w = layer.parts[0].width, h = layer.parts[0].height, k = shot.scale / scale
        let lw = max(Int((Double(w) * k).rounded(.up)), 1), lh = max(Int((Double(h) * k).rounded(.up)), 1)
        func texture(_ i: Int, _ w: Int, _ h: Int) -> MTLTexture? { spare.count > i && spare[i].width == w && spare[i].height == h ? spare[i] : make(1, w, h, mipmaps: true)?[0] }
        guard let light = texture(1, lw, lh), let fill = reading.colour ? layer.parts[0] : texture(0, w, h) else { return nil }
        run(mipmaps: reading.colour ? [light] : [fill, light]) { c in
            var box = layer.box
            c.setBytes(&box, length: 16, index: 3)
            set(c, reading, layer.cast.isAlone ? 2 : quick ? 1 : 0)
            for (i, t) in [own, bright0, bright1, layer.parts[0], light, layer.parts[2]].enumerated() { c.setTexture(t, index: i) }
            c.setComputePipelineState(pipelines(reading).light)
            dispatch(c, lw, lh)
            if reading.colour { return }
            c.setComputePipelineState(pipelines(reading).edges)
            c.setTexture(fill, index: 4)
            dispatch(c, w, h)
        }
        return ([fill, light] + layer.parts[2...], shot.count)
    }

    // MARK: Where a glass takes each pixel from

    private static let side = 512                       // the test pictures' longer side, and the map's
    private static let periods: [Float] = [512, 64]     // of the waves, pixels: the long one finds the pixel, the short one sharpens it
    /// The test pictures for a canvas: white and black, and waves over it in both directions, as cosine and sine. What a
    /// glass shows of those is the phase, and that the place, of what it bends there.
    private struct Tests {
        let scale: Double, white: CGImage, black: CGImage, waves: [CGImage]

        init(_ canvas: CGSize) {
            scale = Double(MeasuredStack.side) / max(canvas.width, canvas.height, 1)
            let w = Int((canvas.width * scale).rounded()), h = Int((canvas.height * scale).rounded())
            /// A grey picture, but the pixels in its corners (see `ExplodedRenderer.veil`).
            func test(_ grey: (Float, Float) -> Float) -> CGImage {
                var px = FloatPixels(w: w, h: h)
                for y in 0..<h { for x in 0..<w where !((x == 0 || x == w - 1) && (y == 0 || y == h - 1)) {
                    let v = grey(Float(x) + 0.5, Float(y) + 0.5)
                    px.set(x, y, v, v, v, 1)
                } }
                return px.image()
            }
            white = test { _, _ in 1 }
            black = test { _, _ in 0 }
            waves = MeasuredStack.periods.flatMap { p in
                let k = 2 * Float.pi / p
                return [test { x, _ in 0.5 + 0.5 * cos(k * x) }, test { x, _ in 0.5 + 0.5 * sin(k * x) },
                        test { _, y in 0.5 + 0.5 * cos(k * y) }, test { _, y in 0.5 + 0.5 * sin(k * y) }]
            }
        }

        /// Made once for a shape of canvas: the renderer keeps every picture it is handed.
        static func of(_ d: SceneDocument) -> Tests {
            let c = d.previewCanvas, key = "\(c.width / max(c.height, 1))"
            lock.lock(); defer { lock.unlock() }
            if let known = made[key], known.scale == Double(MeasuredStack.side) / max(c.width, c.height, 1) { return known }
            let tests = Tests(c)
            made[key] = tests
            return tests
        }
        private static let lock = NSLock()
        nonisolated(unsafe) private static var made: [String: Tests] = [:]
    }

    private let mapLock = NSLock()
    /// One map, or with chromatic dispersion green's, red's and blue's.
    private func bend(_ id: UUID, _ v: Variants, reading: Reading, onBlack: Bool) -> ([MTLTexture], renders: Int)? {
        let key = ExplodedRenderer.geometry(v.clear)
        mapLock.lock(); let old = maps[id]; mapLock.unlock()
        if let old, old.key == key { return (old.maps, 0) }
        let tests = Tests.of(v.clear), shot = Shots(self, engines[id]!.map, scale: tests.scale), black = onBlack ? tests.black : nil
        guard let low = shot(v.clear, over: black), let high = shot(v.clear, over: tests.white), let shape = shot(v.solid, over: black) else { return nil }
        let seen = tests.waves.compactMap { shot(v.clear, over: $0) }
        guard seen.count == tests.waves.count else { return nil }
        var readings = [reading]
        if !RenderEngine.dispersing(v.clear).isEmpty { readings = [1, 0, 2].map { c in var r = reading; r.weights = .zero; r.weights[c] = 1; return r } }
        var made: [MTLTexture] = []
        for reading in readings {
            guard let maps = make(2, low.width, low.height) else { return nil }
            run { c in
                c.setComputePipelineState(pipelines(reading).bend)
                for (i, t) in ([low, high, shape, maps[0]] + seen).enumerated() { c.setTexture(t, index: i) }
                set(c, reading, Float(Self.periods.count))
                c.setBytes(Self.periods, length: 4 * Self.periods.count, index: 1)
                dispatch(c, low.width, low.height)
                c.setComputePipelineState(pipelines(reading).grow)
                for (i, t) in [maps[0], maps[1], shape].enumerated() { c.setTexture(t, index: i) }
                dispatch(c, low.width, low.height)
            }
            made.append(maps[1])
        }
        mapLock.lock(); self.maps[id] = (key, made); mapLock.unlock()
        return (made, shot.count)
    }

    // MARK: System Glass

    /// Where a System Glass group changes what is behind it (its face, rim, highlights, shadow, and what it bends or
    /// blurs): over black, over white and over waves. Elsewhere it shows what is behind it anyway.
    private func measureSystemGlass(_ one: SceneDocument, _ s: ExplodedRenderer.Slot, slot: Int, scale: Double, before: [Kept]) -> (Kept, Int)? {
        let still = ExplodedRenderer.geometry(one)
        var layer = Layer(id: s.id, slot: slot, group: s.group, mode: .normal, groupMode: .normal, glass: false)
        layer.system = one
        func kept(_ l: Layer) -> Kept { Kept(one: one, still: still, scale: scale, veil: 1, exact: true, layer: l) }
        if let before = before.first(where: { $0.scale == scale && $0.still == still }) {
            (layer.parts, layer.box) = (before.layer.parts, before.layer.box)
            return (kept(layer), 0)
        }
        let tests = Tests.of(one)
        var pairs: [MTLTexture] = []
        for b in [tests.black, tests.white, tests.waves[4]].map(ExplodedRenderer.halfFloat) {
            guard let out = ExplodedRenderer.systemGlass(one, over: b, scale: tests.scale), let from = picture(b), let to = picture(out),
                  to.width == from.width, to.height == from.height else { return nil }
            pairs += [from, to]
        }
        guard let changed = make(1, pairs[0].width, pairs[0].height) else { return nil }
        run { c in
            c.setComputePipelineState(pipelines.colour.change)
            for (i, t) in (pairs + changed).enumerated() { c.setTexture(t, index: i) }
            dispatch(c, changed[0].width, changed[0].height)
        }
        layer.parts = changed
        return (kept(layer), 3)
    }

    /// The System Glass group over the picture so far, as its plane has that behind it.
    private func drawSystemGlass(_ l: Layer, _ plane: Plane, _ below: MTLTexture, _ s: Prepared, _ cb: MTLCommandBuffer) -> MTLTexture? {
        let w = Int((s.canvas.width * s.scale).rounded()), h = Int((s.canvas.height * s.scale).rounded())
        if under[l.id]?.width != w || under[l.id]?.height != h { under[l.id] = Self.halfFloats(w, h) }
        guard let one = l.system, let surface = under[l.id], let behind = texture(surface, usage: [.shaderRead, .shaderWrite]), let c = cb.makeComputeCommandEncoder() else { return nil }
        gather(below, behind, l, plane, c)
        c.endEncoding()
        finish(cb)
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        guard let bytes = CGDataProvider(dataInfo: nil, data: surface.baseAddress, size: surface.bytesPerRow * h, releaseData: { _, _, _ in }),
              let image = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: surface.bytesPerRow, space: Rasterizer.extendedSRGB,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                                  provider: bytes, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return ExplodedRenderer.systemGlass(one, over: image, scale: s.scale).flatMap { picture($0) }
    }

    // MARK: Reading the pictures

    /// What white comes out as in this appearance and, in Tinted Dark, the colour everything is a grey of. That colour
    /// differs a little with glass in the scene and without; the weights read white as 1 off either.
    private func reading(of d: SceneDocument) -> Reading {
        guard d.appearance.isMono else { return .colours }
        let key = ExplodedRenderer.geometry(d)
        if let reading, reading.key == key { return reading.reading }
        Self.setUp(plainEngine, for: d)
        let tests = Tests.of(d)
        func brightest(_ x: SceneDocument) -> SIMD4<Float>? {
            plainEngine.backgroundOverride = tests.white
            defer { plainEngine.backgroundOverride = nil }
            guard let s = plainEngine.render(x, scale: tests.scale, cached: true).image.flatMap(RenderEngine.surface) else { return nil }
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
        } else if d.appearance == .tintedDark {   // nothing on it: the plate's light alone
            r = Reading(weights: plain / max((plain * plain).sum(), 1e-6), veil: 1, dark: 0, tint: SIMD4(plain.x, plain.y, plain.z, 1))
        } else {
            r.veil = max(plain.x, 0.05)
        }
        reading = (key, r)
        return r
    }

    /// The bottom plane. Default and Dark: the canvas's background (an icon's, cut to its shape with its rim). Tinted
    /// Dark: the light the plate adds (the picture of the icon with nothing on it). None in the others, whose plate the
    /// view draws.
    private func base(of d: SceneDocument, scale: Double) -> MTLTexture? {
        let colour = !d.appearance.isMono
        guard colour || d.appearance == .tintedDark else { return nil }
        var bare = d
        bare.groups = []
        let key = colour ? bare : ExplodedRenderer.geometry(bare)   // (the plate's light stays where it is when the light turns)
        if let base, base.key == key, base.scale == scale { return base.picture }
        Self.setUp(plainEngine, for: d)
        if colour { plainEngine.iconSteps = 0x807 }
        var made = plainEngine.render(bare, scale: scale, cached: true).image.flatMap { picture($0) }
        if colour, let whole = made, let cb = queue.makeCommandBuffer() {
            made = mipmapped(whole, cb)
            finish(cb)
        }
        base = (key, scale, made)
        return made
    }

    /// A copy of a picture with its smaller versions, in `old` if it fits.
    private func mipmapped(_ whole: MTLTexture, _ cb: MTLCommandBuffer, into old: MTLTexture? = nil) -> MTLTexture? {
        let fits = old?.width == whole.width && old?.height == whole.height
        guard let small = fits ? old : make(1, whole.width, whole.height, mipmaps: true)?[0], let blit = cb.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: whole, sourceSlice: 0, sourceLevel: 0, to: small, destinationSlice: 0, destinationLevel: 0, sliceCount: 1, levelCount: 1)
        if small.mipmapLevelCount > 1 { blit.generateMipmaps(for: small) }
        blit.endEncoding()
        return small
    }

    /// What the canvas shows more than the stack laid flat (Default and Dark), where it is opaque: the rim's highlight
    /// over the layers that reach the edge, which here lies on the bottom plane under them, and what the rules leave.
    /// `compose` adds it while the stack is nearly flat, so entering and leaving join the canvas without a jump.
    func rest(of s: Prepared, _ canvas: CGImage, depths: [Double]) -> MTLTexture? {
        let size = CGSize(width: canvas.width, height: canvas.height)
        let flat = ExplodeProjection(canvas: s.canvas, k: s.scale, center: CGPoint(x: size.width / 2, y: size.height / 2), yaw: 0, pitch: 0, spacing: 0, depths: depths, distance: 1e9)
        guard let stack = compose(s, flat, size: size).flatMap({ texture($0) }), let shown = picture(canvas), let out = make(1, canvas.width, canvas.height)?[0] else { return nil }
        run { c in
            c.setComputePipelineState(pipelines.colour.difference)
            for (i, t) in [stack, shown, out].enumerated() { c.setTexture(t, index: i) }
            dispatch(c, canvas.width, canvas.height)
        }
        return out
    }

    // MARK: A view

    /// A layer's plane as the shaders take it.
    private struct Plane {
        var x, y, origin: SIMD4<Float>   // the canvas's sides and corner, in homogeneous view pixels
        var view: SIMD4<Float>           // width, height, 1 / width, 1 / height
        var veil: Float
        var mode: Int32, glass: Int32
        var look: Int32                  // 1 bends, 2 blurs, 4 splits colours
        var box: SIMD4<Float>
        var fade: Float                  // how much of it shows (a plane on its way out or in)
        var cast: Int32 = 0              // `Cast`
        var filled: Float = 0            // `Layer.filled`
    }

    /// An appearance's glass plate for the views from now on (Clear and Tinted). On any thread, before `plateDone` returns. Always in
    /// one surface: over a picture it is drawn for every view, and a new one each time took 3 ms to hand to the GPU.
    /// `before`: the view before (`drawing`), which reads the plate it replaces.
    func setPlate(_ image: CGImage, for appearance: Appearance, after before: Drawing?) -> Bool {
        before?.done.wait()
        let old = plate(appearance)
        guard let surface = RenderEngine.surface(image, into: old?.surface) else { return false }
        guard let made = surface === old?.surface ? old?.texture : texture(surface) else { return false }
        plateLock.withLock { plates[appearance] = Plate(surface: surface, texture: made, waits: true, small: old?.small) }
        return true
    }
    private func plate(_ a: Appearance) -> Plate? { plateLock.withLock { plates[a] } }
    /// Lets go of the other appearances' plates.
    func keepPlates(_ wanted: Set<Appearance>) { plateLock.withLock { plates = plates.filter { wanted.contains($0.key) } } }

    /// How light Clear and Tinted get, white being 1 (`blended` in the shaders).
    static let lightest = 1.0859

    /// The stack as `p` sees it (in pixels of `size`): a picture to lay over `stage`, which its glass and blend modes take
    /// in. `rest` (Default and Dark): how much of `Prepared.rest` it shows. `plateDone` (Clear and Tinted): waits for the
    /// glass plate (`setPlate`), which may still be being drawn while the layers are. The GPU is still at the picture when
    /// this returns (`drawing`): the next view's plate is drawn meanwhile (waiting for it here, a stack over a picture
    /// turned at 60 frames a second instead of 90). `whole`: the stage in the picture too, which is opaque then.
    func compose(_ s: Prepared, _ p: ExplodeProjection, size: CGSize, over stage: Stage = .black, rest: Double = 0, whole: Bool = false,
                 plateOf appearance: Appearance? = nil, plateDone: (() -> Void)? = nil) -> IOSurface? {
        let width = Int(size.width), height = Int(size.height), colour = s.reading.colour, pipelines = pipelines(s.reading)
        drawing?.done.wait()   // (one at a time: they share the pictures)
        drawing = nil
        guard width > 0, height > 0, let out = surface(width, height), var cb = queue.makeCommandBuffer() else { return nil }
        let drawing = Drawing(out)
        if targets.first?.width != width || targets.first?.height != height {
            // Two pictures (a group's glass reads the one below while it is drawn into the other), and what is known of
            // the group being drawn, which never leaves the GPU's tiles.
            guard let pictures = make(2, width, height, usage: [.shaderRead, .renderTarget]),
                  let group = make(4, width, height, usage: .renderTarget, storage: .memoryless) else { targets = []; return nil }
            targets = pictures + group
        }
        let view = CGRect(origin: .zero, size: CGSize(width: width, height: height))
        let planes = s.layers.map { plane($0, p, view.size, veil: s.reading.veil) }
        let places = s.layers.map { place($0, p, in: view) }
        let bottom = Layer(id: ExplodedRenderer.backgroundID, slot: 0, group: -1, mode: .normal, groupMode: .normal, glass: false)
        let ground = colour && s.base == nil ? .zero : place(bottom, p, in: view)
        // What is drawn. (Over a picture the whole view: a glass may show any of it.)
        let area = whole || colour && stage.picture != nil ? view : (places + [ground]).reduce(CGRect.null) { $1.isEmpty ? $0 : $0.union($1) }

        func clip(_ e: MTLRenderCommandEncoder, _ r: CGRect) {
            e.setScissorRect(MTLScissorRect(x: Int(r.minX), y: Int(r.minY), width: Int(r.width), height: Int(r.height)))
        }
        let nothing = MTLClearColorMake(0, 0, 0, 0)
        let empty = colour ? MTLClearColorMake(Double(stage.colour.x), Double(stage.colour.y), Double(stage.colour.z), 0) : MTLClearColorMake(0, 0, 0, 1)
        func draw(into picture: MTLTexture, _ empty: MTLClearColor) -> MTLRenderCommandEncoder {
            let d = MTLRenderPassDescriptor()
            for (i, t) in ([picture] + targets[2...]).enumerated() {
                d.colorAttachments[i].texture = t
                d.colorAttachments[i].loadAction = .clear
                d.colorAttachments[i].storeAction = i == 0 ? .store : .dontCare
                d.colorAttachments[i].clearColor = i == 0 ? empty : nothing
            }
            let e = cb.makeRenderCommandEncoder(descriptor: d)!
            if !area.isNull { clip(e, area) }
            return e
        }
        guard !area.isNull else {
            draw(into: out.texture, nothing).endEncoding()
            finish(cb)
            self.drawing = drawing
            return out.surface
        }
        func cover(_ e: MTLRenderCommandEncoder) { e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }
        func sheet(_ e: MTLRenderCommandEncoder, _ plane: Plane) {
            var u = plane
            e.setVertexBytes(&u, length: MemoryLayout<Plane>.stride, index: 0)
            e.setFragmentBytes(&u, length: MemoryLayout<Plane>.stride, index: 0)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        /// Starts a group: the pixel's picture as what it lies on. `carries`: that is in the other picture (texture 4).
        func begin(_ e: MTLRenderCommandEncoder, carries: Bool) {
            var carries: Int32 = carries ? 1 : 0
            e.setRenderPipelineState(pipelines.begin)
            e.setFragmentBytes(&carries, length: 4, index: 0)
            cover(e)
        }

        var now = 0   // the picture being drawn
        var e = draw(into: targets[now], empty)
        if colour, let picture = stage.picture {
            e.setRenderPipelineState(pipelines.stage)
            e.setFragmentTexture(picture, index: 0)
            cover(e)
        }
        if let base = s.base, !ground.isEmpty {
            var u = plane(bottom, p, view.size, veil: s.reading.veil), weights = s.reading.weights
            e.setRenderPipelineState(pipelines.base)
            e.setVertexBytes(&u, length: MemoryLayout<Plane>.stride, index: 0)
            e.setFragmentBytes(&weights, length: 16, index: 0)
            e.setFragmentTexture(base, index: 0)
            e.setFragmentTexture(colour ? nil : s.shape, index: 3)   // (the background is cut to it already)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        var n = 0
        while n < s.layers.count {
            var m = n
            while m < s.layers.count, s.layers[m].group == s.layers[n].group { m += 1 }
            defer { n = m }
            let here = places[n..<m].reduce(CGRect.null) { $1.isEmpty ? $0 : $0.union($1) }
            if here.isNull { continue }
            if s.layers[n].system != nil {   // drawn by the system over the picture so far
                e.endEncoding()
                let made = drawSystemGlass(s.layers[n], planes[n], targets[now], s, cb)
                guard let next = queue.makeCommandBuffer() else { return nil }
                cb = next
                let below = targets[now]
                now = 1 - now
                e = draw(into: targets[now], empty)
                e.setFragmentTexture(below, index: 4)
                begin(e, carries: true)
                guard let made else { continue }
                clip(e, here)
                e.setRenderPipelineState(pipelines.system)
                e.setFragmentTexture(made, index: 0)
                e.setFragmentTexture(s.layers[n].parts[0], index: 1)
                sheet(e, planes[n])
                clip(e, area)
                continue
            }
            let looks = (colour || n > 0) && (n..<m).contains { planes[$0].look > 0 && !places[$0].isEmpty }
            var soft: [Int: MTLTexture] = [:]
            if looks {   // its glass shows the picture so far
                e.endEncoding()
                let below = targets[now]
                now = 1 - now
                for j in n..<m where s.layers[j].blur > 0 && !places[j].isEmpty { soft[j] = blurBelow(s.layers[j], planes[j], at: j, below, s, cb) }
                e = draw(into: targets[now], empty)
                e.setFragmentTexture(below, index: 4)   // (carried over whole first)
            } else {
                e.setFragmentTexture(targets[1 - now], index: 4)
                clip(e, here)
            }
            if looks {
                begin(e, carries: true)
                clip(e, here)
            }
            begin(e, carries: false)   // (only here: elsewhere the picture stays as it is)
            e.setRenderPipelineState(pipelines.layer)
            for j in n..<m where !places[j].isEmpty {
                let l = s.layers[j], none = l.parts[2]
                var u = planes[j]
                if !looks { u.look = 0 }
                u.cast = l.cast.rawValue
                u.filled = Float(l.filled)
                for i in 0..<3 { e.setFragmentTexture(l.parts[i], index: i) }
                e.setFragmentTexture(s.shape, index: 3)
                for (i, t) in [(5, l.maps.first), (6, soft[j]), (7, l.parts.count > 3 ? l.parts[3] : nil), (8, l.maps.count > 1 ? l.maps[1] : nil), (9, l.maps.last), (10, l.castColour)] { e.setFragmentTexture(t ?? none, index: i) }
                sheet(e, u)
            }
            var group = SIMD4<Float>(s.reading.veil, Float(s.layers[n].groupMode.number), Float(s.layers[n].groupOpacity), 0)
            e.setRenderPipelineState(pipelines.end)
            e.setFragmentBytes(&group, length: 16, index: 0)
            cover(e)
            clip(e, area)
        }
        if rest > 0, let picture = s.rest, !ground.isEmpty {
            // Halfway up the stack: it is mostly the rim, which lies on the icon's outline, and every plane has that outline
            // at its own depth; on the top plane it floated twice as far off the lowest layers' edges as the stack opened.
            var half = p, strength = Float(rest)
            half.top = p.stackTop
            half.depths = [p.stackTop / 2] + p.depths
            half.out = []
            var u = plane(bottom, half, view.size, veil: 1)
            e.setRenderPipelineState(pipelines.rest)
            e.setVertexBytes(&u, length: MemoryLayout<Plane>.stride, index: 0)
            e.setFragmentBytes(&strength, length: 4, index: 0)
            e.setFragmentTexture(picture, index: 0)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        e.endEncoding()
        var layers: MTLCommandBuffer?, plate: MTLTexture?
        if let plateDone, let appearance {
            cb.commit()
            layers = cb
            plateDone()
            guard let next = queue.makeCommandBuffer() else { return nil }
            cb = next
            if var made = self.plate(appearance) {
                if made.waits {
                    made.small = mipmapped(made.texture, cb, into: made.small)
                    made.waits = false
                    plateLock.withLock { plates[appearance] = made }
                }
                plate = made.small
            }
        }
        e = draw(into: out.texture, nothing)
        var behind = stage.colour, tint = s.reading.tint, weights = s.reading.weights
        if tint.w > 0, let c = Self.colour(tint, in: stage.space) { tint = c }
        if layers != nil, let plate, !ground.isEmpty {
            e.setRenderPipelineState(pipelines.plate)
            e.setFragmentBytes(&tint, length: 16, index: 1)
            e.setFragmentTexture(plate, index: 0)
            e.setFragmentTexture(s.base, index: 1)
            e.setFragmentTexture(s.shape, index: 3)
            var u = plane(bottom, p, view.size, veil: s.reading.veil)
            e.setVertexBytes(&u, length: MemoryLayout<Plane>.stride, index: 0)
            e.setFragmentBytes(&weights, length: 16, index: 0)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        e.setRenderPipelineState(pipelines.finish)
        e.setFragmentBytes(&behind, length: 16, index: 0)
        e.setFragmentBytes(&tint, length: 16, index: 1)
        var opaque: Int32 = whole ? 1 : 0
        e.setFragmentBytes(&opaque, length: 4, index: 2)
        e.setFragmentTexture(targets[now], index: 0)
        e.setFragmentTexture(stage.picture, index: 1)
        cover(e)
        e.endEncoding()
        drawing.done.enter()
        cb.addCompletedHandler { [layers] cb in
            for b in [layers, cb] {
                if let error = b?.error { print("MeasuredStack: \(error)") }
                drawing.gpuMs += b.map { ($0.gpuEndTime - $0.gpuStartTime) * 1000 } ?? 0
            }
            drawing.done.leave()
        }
        cb.commit()
        self.drawing = drawing
        if let list = stage.space.copyPropertyList() { IOSurfaceSetValue(out.surface, kIOSurfaceColorSpace, list) }
        return out.surface
    }

    /// A colour in extended sRGB, in another space.
    private static func colour(_ c: SIMD4<Float>, in space: CGColorSpace) -> SIMD4<Float>? {
        let made = CGColor(colorSpace: Rasterizer.extendedSRGB, components: [CGFloat(c.x), CGFloat(c.y), CGFloat(c.z), 1])?.converted(to: space, intent: .defaultIntent, options: nil)
        return made?.components.map { SIMD4(Float($0[0]), Float($0[1]), Float($0[2]), c.w) }
    }

    private func plane(_ l: Layer, _ p: ExplodeProjection, _ view: CGSize, veil: Float) -> Plane {
        let o = p.homogeneous(0, 0, plane: l.slot), x = p.homogeneous(p.canvas.width, 0, plane: l.slot), y = p.homogeneous(0, p.canvas.height, plane: l.slot)
        let w = Float(view.width), h = Float(view.height)
        return Plane(x: SIMD4(Float(x.x - o.x), Float(x.y - o.y), Float(x.w - o.w), 0), y: SIMD4(Float(y.x - o.x), Float(y.y - o.y), Float(y.w - o.w), 0),
                     origin: SIMD4(Float(o.x), Float(o.y), Float(o.w), 0), view: SIMD4(w, h, 1 / w, 1 / h), veil: veil,
                     mode: Int32(l.mode.number), glass: l.glass ? 1 : 0, look: (l.bends ? 1 : 0) + (l.blur > 0 ? 2 : 0) + (l.maps.count > 1 ? 4 : 0), box: l.box, fade: Float(p.fade(l.slot)))
    }

    /// Where a layer lies in the view, in whole pixels.
    private func place(_ l: Layer, _ p: ExplodeProjection, in view: CGRect) -> CGRect {
        guard p.fade(l.slot) > 0 else { return .zero }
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
    private func blurBelow(_ l: Layer, _ plane: Plane, at j: Int, _ below: MTLTexture, _ s: Prepared, _ cb: MTLCommandBuffer) -> MTLTexture? {
        // As fine as the blur needs: 10 pixels to its sigma.
        let side = min(max(Int((10 / l.blur / 32).rounded(.up)) * 32, 128), 1024), short = min(s.canvas.width, s.canvas.height)
        let w = Int((Double(side) * s.canvas.width / short).rounded()), h = Int((Double(side) * s.canvas.height / short).rounded())
        func picture(_ k: Int) -> MTLTexture? {
            let key = "\(j) \(k) \(w) \(h)"
            if blurred[key] == nil { blurred[key] = make(1, w, h)?[0] }
            return blurred[key]
        }
        guard let a = picture(0), let b = picture(1), let c = cb.makeComputeCommandEncoder() else { return nil }
        gather(below, a, l, plane, c)
        let sigma = l.blur * Double(side), reach = min(Int((sigma * 2.2).rounded(.up)), 63)   // (the renderer's ends there too)
        let bell = (0...reach).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }, sum = bell[0] + 2 * bell.dropFirst().reduce(0, +)
        let weights = bell.map { Float($0 / sum) }
        c.setComputePipelineState(pipelines.colour.blur)
        c.setBytes(weights, length: weights.count * 4, index: 1)
        for (from, to, x, y) in [(a, b, 1, 0), (b, a, 0, 1)] {
            var info = SIMD4<Int32>(Int32(x), Int32(y), Int32(reach), 0)
            c.setTexture(from, index: 0)
            c.setTexture(to, index: 1)
            c.setBytes(&info, length: 16, index: 0)
            dispatch(c, w, h)
        }
        c.endEncoding()
        return a
    }

    /// The picture below as a plane has it behind it, bent as its glass bends it.
    private func gather(_ below: MTLTexture, _ out: MTLTexture, _ l: Layer, _ plane: Plane, _ c: MTLComputeCommandEncoder) {
        var u = plane
        let none = l.parts[0]
        c.setComputePipelineState(pipelines.colour.gather)
        for (i, t) in [below, out, l.maps.first ?? none, l.maps.count > 1 ? l.maps[1] : none, l.maps.last ?? none].enumerated() { c.setTexture(t, index: i) }
        c.setBytes(&u, length: MemoryLayout<Plane>.stride, index: 0)
        dispatch(c, out.width, out.height)
    }

    // MARK: Metal

    func texture(_ s: IOSurface, usage: MTLTextureUsage = .shaderRead) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: s.width, height: s.height, mipmapped: false)
        d.usage = usage
        d.storageMode = .shared
        return s.bytesPerElement == 8 ? device.makeTexture(descriptor: d, iosurface: s, plane: 0) : nil
    }

    /// A picture of the renderer's (or the system's) as a texture.
    private func picture(_ image: CGImage) -> MTLTexture? {
        (RenderEngine.surface(image) ?? RenderEngine.surface(ExplodedRenderer.halfFloat(image))).flatMap { texture($0) }
    }
    private static func halfFloats(_ w: Int, _ h: Int) -> IOSurface? {
        IOSurface(properties: [.width: w, .height: h, .bytesPerElement: 8, .pixelFormat: kCVPixelFormatType_64RGBAHalf])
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
    @discardableResult private func finish(_ cb: MTLCommandBuffer) -> Double {   // ms on the GPU
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { print("MeasuredStack: \(error)") }
        return (cb.gpuEndTime - cb.gpuStartTime) * 1000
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

    private var freePicture: Int? { pool.indices.first { isKnownUniquelyReferenced(&pool[$0]) && !pool[$0].surface.isInUse } }
    /// Lets go of the pictures a fade needed besides.
    func shrinkPool() { while pool.count > 3, let i = freePicture { pool.remove(at: i) } }

    /// One that is neither on the screen nor in a frame on its way there (`Drawing`): while the picture fades a frame has
    /// two, and taking only the window server's word for it, both were drawn into the same one.
    private func surface(_ w: Int, _ h: Int) -> Picture? {
        if pool.first?.surface.width != w || pool.first?.surface.height != h { pool = [] }
        if pool.count > 2, let i = freePicture {   // (the one unused for longest)
            pool.append(pool.remove(at: i))
            return pool.last
        }
        guard let s = Self.halfFloats(w, h), let t = texture(s, usage: [.shaderRead, .renderTarget]) else { return nil }
        let p = Picture(s, t)
        pool.append(p)
        return p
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

extension CALayer {
    /// Whether its picture may be lighter than white: Clear's and Tinted's lightest parts are, and the system's layers
    /// (the canvas's live glass) show them so on a display that can. Without a headroom Core Animation cuts a picture at
    /// white, and those parts lit up or went dark wherever one took over from the other.
    func showsLighterThanWhite(_ on: Bool) {
        let range: CALayer.DynamicRange = on ? .high : .standard
        guard preferredDynamicRange != range else { return }
        preferredDynamicRange = range
        contentsHeadroom = on ? MeasuredStack.lightest : 0
        toneMapMode = on ? .never : .automatic   // (cut at white where the display can't, as the system's layers)
    }
}
