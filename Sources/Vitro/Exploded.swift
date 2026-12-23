import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import GlassRenderer
import SwiftUI

// The exploded view: every visible layer is a plane in 3D, the canvas background the bottom one. Each layer is measured
// once with the system's renderer; what the camera sees, its glass bending and blurring the planes behind it, is put
// together from that on the GPU (`MeasuredStack`).

/// Where the exploded view looks from. Changes call `onChange` (the view lays its planes out and asks for a render).
@Observable final class ExplodeCamera {
    static let defaultYaw = -28.0, defaultPitch = 16.0, defaultSpacing = 110.0
    var yaw = defaultYaw { didSet { onChange?() } }          // degrees, about the vertical axis
    var pitch = defaultPitch { didSet { onChange?() } }      // degrees, about the horizontal axis
    var spacing = defaultSpacing { didSet { onChange?() } }  // points between planes at zoom 1
    var zoom = 1.0 { didSet { onChange?() } }
    var pan = CGPoint.zero { didSet { onChange?() } }        // points
    var amount = 0.0 { didSet { onChange?() } }              // 0 flat (as the canvas) … 1 apart; the enter/leave animation
    var preparing = false   // the first frame is being made (the controls show it)
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var onReset: (() -> Void)?           // the view animates back to the default angle
}

/// The planes' perspective: canvas units on plane i (at depth `depths[i]`, in steps of `spacing`) → view points
/// (y down). The view hands each plane layer
/// `transform(plane:)`, and the renderer uses `point(_:_:plane:)` on the same numbers, so the two always agree.
struct ExplodeProjection {
    var canvas: CGSize       // canvas units
    var k: Double            // points per canvas unit
    var center: CGPoint      // where the stack's middle lands
    var yaw: Double          // radians
    var pitch: Double
    var spacing: Double      // points between planes
    var depths: [Double]     // each plane's depth, the background (0) included
    var distance: Double     // camera distance, points
    // Planes on their way (`ExplodeMotion`):
    var top: Double?         // the stack's depth, if not its last plane's
    var out: [Double] = []   // how far each plane is pulled out, up in its own plane: 0 in the stack … 1 gone

    var stackTop: Double { top ?? depths.last ?? 0 }
    func z(_ i: Int) -> Double { (depths[i] - stackTop / 2) * spacing }
    /// Canvas units a plane is moved up, and how much of it shows: it fades on the second half of its way.
    func lift(_ i: Int) -> Double { out.isEmpty ? 0 : out[i] * canvas.height * 1.05 }
    func fade(_ i: Int) -> Double {
        guard !out.isEmpty else { return 1 }
        let t = min(max((0.96 - out[i]) / 0.5, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Homogeneous view coordinates (X, Y, W) of a canvas point on plane i.
    func homogeneous(_ u: Double, _ v: Double, plane i: Int) -> (x: Double, y: Double, w: Double) {
        var x = (u - canvas.width / 2) * k, y = (v - lift(i) - canvas.height / 2) * k, z = z(i)
        (x, z) = (x * cos(yaw) + z * sin(yaw), -x * sin(yaw) + z * cos(yaw))
        (y, z) = (y * cos(pitch) - z * sin(pitch), y * sin(pitch) + z * cos(pitch))
        let w = 1 - z / distance
        return (center.x * w + x, center.y * w + y, w)
    }

    func point(_ u: Double, _ v: Double, plane i: Int) -> CGPoint {
        let h = homogeneous(u, v, plane: i)
        return CGPoint(x: h.x / h.w, y: h.y / h.w)
    }

    /// The layer transform that draws a plane layer (anchor and position at the origin, bounds in canvas units)
    /// where `point` puts it: the projection is projective in (u, v) for a fixed plane, which a CATransform3D holds.
    func transform(plane i: Int) -> CATransform3D {
        let o = homogeneous(0, 0, plane: i), a = homogeneous(1, 0, plane: i), b = homogeneous(0, 1, plane: i)
        var m = CATransform3DIdentity
        m.m11 = a.x - o.x; m.m12 = a.y - o.y; m.m13 = 0; m.m14 = a.w - o.w
        m.m21 = b.x - o.x; m.m22 = b.y - o.y; m.m23 = 0; m.m24 = b.w - o.w
        m.m31 = 0; m.m32 = 0; m.m33 = 1; m.m34 = 0
        m.m41 = o.x; m.m42 = o.y; m.m43 = 0; m.m44 = o.w
        return m
    }

    /// Whether Core Animation's trilinear filter shrinks a plane drawn with `m` (one of `transform`'s) about as much as
    /// the plane is drawn smaller. It first reduces the contents along each axis to the length of the matrix's column
    /// for that axis, without the perspective, and the perspective puts the plane's place in the window into those
    /// columns: turned about 66° left and tilted 15° in a large window, the plane's own width cancels out, and its
    /// contents came down to a few columns of pixels (the TV icon in blocks, 2026-12-13). `origin`: the view's top left
    /// in the window (y up), where Core Animation's coordinates start.
    func mipmapsFit(_ m: CATransform3D, origin: CGPoint) -> Bool {
        func column(_ x: Double, _ y: Double, _ w: Double) -> Double { hypot(x + origin.x * w, origin.y * w - y) / abs(m.m44) }
        // What the middle of the plane is really drawn at.
        let u = canvas.width / 2, v = canvas.height / 2
        let w = m.m14 * u + m.m24 * v + m.m44
        let x = (m.m11 * u + m.m21 * v + m.m41) / w, y = (m.m12 * u + m.m22 * v + m.m42) / w
        func drawn(_ a: Double, _ b: Double, _ c: Double) -> Double { hypot(a - x * c, b - y * c) / abs(w) }
        return column(m.m11, m.m12, m.m14) >= 0.6 * drawn(m.m11, m.m12, m.m14)
            && column(m.m21, m.m22, m.m24) >= 0.6 * drawn(m.m21, m.m22, m.m24)
    }

    /// The canvas point of plane i under a view point.
    func unproject(_ p: CGPoint, plane i: Int) -> CGPoint? {
        let o = homogeneous(0, 0, plane: i), a = homogeneous(1, 0, plane: i), b = homogeneous(0, 1, plane: i)
        let ex = (a.x - o.x) - p.x * (a.w - o.w), fx = (b.x - o.x) - p.x * (b.w - o.w), gx = o.x - p.x * o.w
        let ey = (a.y - o.y) - p.y * (a.w - o.w), fy = (b.y - o.y) - p.y * (b.w - o.w), gy = o.y - p.y * o.w
        let det = ex * fy - fx * ey
        guard abs(det) > 1e-12 else { return nil }
        return CGPoint(x: (-gx * fy + fx * gy) / det, y: (-ex * gy + ey * gx) / det)
    }

    /// The same view in pixels (`s` pixels per point).
    func scaled(_ s: Double) -> ExplodeProjection {
        var p = self
        p.k *= s; p.center = CGPoint(x: center.x * s, y: center.y * s); p.spacing *= s; p.distance *= s
        return p
    }
}

/// Renders the view's pictures off the main thread. Requests coalesce: only the newest waiting one runs.
final class ExplodedRenderer {
    static let backgroundID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    struct Request {
        var document: SceneDocument
        var projection: ExplodeProjection   // pixels
        var viewport: CGSize                // pixels
        var scale: Double                   // plane pixels per canvas unit
        var stage: CGColor                  // what is behind everything
        var stageImage: CIImage?            // or a picture (the backdrop) over it, filling `stageRect`
        var stageRect = CGRect.zero         // viewport pixels, y down
        var moving = false                  // a frame of a movement: what costs most is done quickly, and in full once it rests
        /// The same view in points, with the planes it has (the view lays its outlines out with the frame).
        var view: (ids: [UUID], projection: ExplodeProjection)?
        var iconBackdrop: IconBackdrop?     // what the canvas has behind the icon (Clear and Tinted are drawn over it)
        /// The view in the pixels its picture is shown at (nil: `projection` and `viewport`).
        var display: (projection: ExplodeProjection, size: CGSize)?
        /// Default and Dark: measure what the canvas shows more than the flat stack (`MeasuredStack.rest`) if this document
        /// has it not yet, and how much of it to show (1 flat as the canvas, 0 once the stack is open).
        var measuresRest = false, rest = 0.0
        /// The stack this one takes the place of, while its planes leave and then its picture fades to this one's (`fade`,
        /// 0 its picture … 1 this one's). Its projection is in the display's pixels.
        var before: (document: SceneDocument, projection: ExplodeProjection)?
        var fade = 1.0
        var requestedAt = CFAbsoluteTimeGetCurrent()
        var every = ExplodedRenderer.showsEveryLayer   // the layers it has planes of (`planes`)
        var halvesLight = ExplodedRenderer.halvesTurningLight   // `moving`, under another light
    }

    /// One plane: the background or a layer.
    struct Slot: Equatable {
        let id: UUID
        let depth: Double
        let group: Int, layer: Int     // -1 for the background
    }

    /// The planes of a document, bottom to top: the background, then each visible layer of a visible group.
    static func layout(of d: SceneDocument, every: Bool = showsEveryLayer) -> [Slot] {
        [Slot(id: backgroundID, depth: 0, group: -1, layer: -1)] + planes(of: d, every: every).enumerated().map { n, p in
            Slot(id: d.groups[p.group].layers[p.layer].id, depth: Double(n + 1), group: p.group, layer: p.layer)
        }
    }

    struct Frame {
        var picture: IOSurface?           // the view's, to lay over the stage (`MeasuredStack`)
        var mono = false                  // …one of Clear's or Tinted's
        /// With `Request.before`: its picture, over which `picture` fades in (`fade`); whether the planes both stacks have look
        /// different in them (nil: that stack is not measured any more, and the new one is shown alone).
        var under: (picture: IOSurface, mono: Bool)?
        var fade = 1.0
        var differs: Bool?
        // Without it, the planes the view lays out itself (`renderChanges`).
        var ids: [UUID] = []              // the slots' ids, bottom to top
        var slots: [Int] = []             // each image's slot in the layout (its depth); slots that drew nothing are left out
        var images: [CIImage] = []        // as Core Image recipes (compositing, headless pictures)
        var surfaces: [IOSurface?] = []   // the same, rendered (what the view shows)
        var documentKey: SceneDocument?   // the document it was made for
        var scale = 1.0
        var prepareMs = 0.0, composeMs = 0.0, gpuMs = 0.0, totalMs = 0.0
        var view: (ids: [UUID], projection: ExplodeProjection)?   // the request's
        var requestedAt = 0.0, startedAt = CFAbsoluteTimeGetCurrent()
        // The pictures', which may still be on the GPU, one after another; they are this frame's as long as it has these.
        var drawings: [MeasuredStack.Drawing] = []

        func finished() -> Frame {
            guard !drawings.isEmpty else { return self }
            var f = self
            f.gpuMs = drawings.reduce(0) { $0 + $1.gpuMs }
            f.totalMs = (CFAbsoluteTimeGetCurrent() - startedAt) * 1000
            return f
        }
    }

    /// The planes of a document, bottom to top: (group, layer) indices of every visible layer of a visible group, but
    /// the layers its group covers (`covered`) and those that show nothing: at opacity 0 without glass, or in a group at
    /// opacity 0. (In a compiled icon a layer hidden in some appearances is one at opacity 0 there. Glass at opacity 0
    /// still bends and lights what is behind it.) `every`: those too.
    static func planes(of d: SceneDocument, every: Bool = showsEveryLayer) -> [(group: Int, layer: Int)] {
        let hidden = covered(d)
        var out: [(Int, Int)] = []
        for (gi, g) in d.groups.enumerated() where g.visible && (every || g.opacity > 0) {
            if isSystemGlass(d, gi) {   // one glass: one plane, under its top layer's id
                if let li = g.layers.lastIndex(where: \.visible) { out.append((gi, li)) }
                continue
            }
            for (li, l) in g.layers.enumerated() where l.visible && (every || l.opacity > 0 || l.glass) && !hidden.contains(l.id) { out.append((gi, li)) }
        }
        return out
    }

    /// Settings ▸ General: layers that show nothing at opacity 0 have planes too. The main thread's
    /// (`Store.explodesEveryLayer`); a request brings what it was made with.
    nonisolated(unsafe) static var showsEveryLayer = UserDefaults.standard.bool(forKey: "explodeEveryLayer")

    /// Settings ▸ General: highlights at half the resolution while the light turns (`Store.explodesHalfLight`).
    nonisolated(unsafe) static var halvesTurningLight = UserDefaults.standard.bool(forKey: "explodeHalfLight")

    /// A scene's System Glass group (SystemGlass.swift): one glass of all its shapes, the system's, drawn off screen over
    /// what is behind it from the camera for every view (`systemGlass(_:over:scale:)`). Its plane is the whole group (its
    /// shapes meet as on the canvas).
    static func isSystemGlass(_ d: SceneDocument, _ gi: Int) -> Bool {
        d.icon == nil && d.groups.indices.contains(gi) && d.groups[gi].usesSystemGlass && SystemGlass.isAvailable   // (a scene: never Clear or Tinted)
    }

    /// Layers drawn over, in their group, by an opaque copy of themselves: the same vector artwork in the same place,
    /// opaque (opacity 1, an opaque fill), blending normally. The renderer stacks a group's layers into one picture before its
    /// glass, refraction and the group's opacity and blend mode (checked with ictool: a layer does not bend the layers
    /// under it in its group, and they do not show through it at the group's opacity), so such a layer adds nothing.
    /// On a plane of its own it did: Game Center's pink group (opacity 0.79, refraction −0.2) keeps a second "3.pink"
    /// under the first for Tinted, and in the 3D view the top one let it through and shrank it, a second circle even
    /// laid flat. Such a layer has no plane (in this appearance: Tinted, where the copy over it is clear, keeps it).
    static func covered(_ d: SceneDocument) -> Set<UUID> {
        func opaque(_ f: Fill) -> Bool {
            switch f.kind {
            case .solid: f.color.a >= 1
            case .gradient: f.color.a >= 1 && f.color2.a >= 1
            default: false   // the artwork's own colours, which may let it through
            }
        }
        func same(_ a: LayerModel, _ b: LayerModel) -> Bool {
            // Vectors only: a bitmap's soft edges let the copy under it through (TestFlight's propeller shine and wind,
            // PNGs: two of them are denser than one, and leaving one out took the 3D view further from the canvas).
            // (An .icon's SVG assets are image layers with an .svg path.)
            func vector(_ l: LayerModel) -> Bool { l.kind == .vector || (l.kind == .image && l.path.lowercased().hasSuffix(".svg")) }
            return a.kind == b.kind && vector(a) && a.path == b.path && a.vector == b.vector
                && a.x == b.x && a.y == b.y && a.scale == b.scale && a.width == b.width && a.height == b.height
                && a.mirror == b.mirror && a.mirrored == b.mirrored
        }
        var out = Set<UUID>()
        if LaunchEnvironment.values["VITRO_KEEPCOVERED"] != nil { return out }   // (to compare, in checks)
        for g in d.groups where g.visible {
            for (j, low) in g.layers.enumerated() where low.visible {
                let above = g.layers.dropFirst(j + 1)
                if above.contains(where: { $0.visible && $0.opacity >= 1 && $0.blendMode == .normal && opaque($0.fill) && same($0, low) }) {
                    out.insert(low.id)
                }
            }
        }
        return out
    }

    /// The document with only one layer, in its group (a System Glass group: whole).
    static func plane(_ d: SceneDocument, group gi: Int, layer li: Int) -> SceneDocument {
        var one = d
        one.groups = [d.groups[gi]]
        if isSystemGlass(d, gi) { return one }
        var g = d.groups[gi]
        g.layers = [g.layers[li]]
        if g.individualLighting, g.translucencyOn, g.translucency > 0 {
            // The renderer runs a group's translucency over the union of its glass layers' frames: alone, a layer would
            // take the whole range. A fully transparent glass layer over that union keeps it (it changes no pixel).
            let glass = d.groups[gi].layers.filter { $0.visible && $0.glass }.map { d.drawnFrame(of: $0, in: d.groups[gi]) }
            if let first = glass.first {
                let u = glass.dropFirst().reduce(first) { $0.union($1) }
                var keep = LayerModel(name: "translucency range", kind: .shape, x: 0, y: 0)
                keep.id = RenderEngine.invisibleLayerID   // stays an empty bitmap (see RenderEngine.translucentFill)
                keep.fill = Fill(kind: .solid, color: RGBA(r: 0, g: 0, b: 0, a: 0))
                keep.radius = 0
                keep.width = u.width / g.scale
                keep.height = u.height / g.scale
                keep.x = (u.midX - d.canvasWidth / 2) / g.scale - g.x + d.canvasWidth / 2
                keep.y = (u.midY - d.canvasHeight / 2) / g.scale - g.y + d.canvasHeight / 2
                g.layers.insert(keep, at: 0)
            }
        }
        one.groups = [g]
        return one
    }

    init() { MeasuredStack.warm() }

    private let queue = DispatchQueue(label: "glass.explode", qos: .userInteractive)
    private let lock = NSLock()
    private var pending: Request?      // guarded by lock
    private var running = false        // guarded by lock
    // Compositing in the encoded (gamma) space, as Core Animation blends the plane layers (measured: half-alpha white
    // over 50 % grey shows 191, not the 204 of blending in linear light).
    private static let working: [CIContextOption: Any] = [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedSRGB)!]
    private let ci = CIContext(options: working.merging([.cacheIntermediates: false]) { $1 })
    var onFrame: ((Frame) -> Void)?    // main thread

    // Render queue only.
    private let stack = MeasuredStack()
    /// Stacks as last measured, the newest first: a layer shown again, or an appearance gone back to, is there at once.
    private var measured: [(key: SceneDocument, every: Bool, scale: Double, stack: MeasuredStack.Prepared, triedRest: Bool)] = []
    /// What those besides the newest may hold on the GPU, and for how long after the last change (seconds).
    private static let keptBytes = 300 << 20, keptFor = 20.0
    private var changesMade = 0
    private var shape: (key: SceneDocument, scale: Double, surface: IOSurface?)?
    private struct PlateKey: Equatable { var icon: SceneDocument, scale: Double, stage: CGColor, backdrop: IconBackdrop? }
    private var plates: [Appearance: PlateKey] = [:]   // what the stack has the plates of
    private var stagePictures: [Bool: (image: CIImage, rect: CGRect, size: CGSize, stage: CGColor, space: CGColorSpace, surface: IOSurface)] = [:]   // Clear's and Tinted's, and the others'
    private var changes: (key: SceneDocument, scale: Double, background: (CIImage, IOSurface?), planes: [UUID: (CIImage, IOSurface?)])?
    private var plateEngines: [Appearance: RenderEngine] = [:]
    private let changesEngine = RenderEngine()
    private let shapeEngine = RenderEngine()
    private let canvasEngine = RenderEngine()  // the canvas's render of the scene (`MeasuredStack.rest`)

    /// The document without its light: what a layer's shape and its glass's offsets depend on. A turn of the light keeps
    /// them and renders only what the light changes.
    static func geometry(_ d: SceneDocument) -> SceneDocument {
        var g = d
        g.lightAngle = 0
        g.lightIntensity = 1
        return g
    }

    func schedule(_ request: Request) {
        lock.lock()
        pending = request
        let start = !running
        running = true
        lock.unlock()
        if start { queue.async { self.drain() } }
    }

    /// The view gone a while (Store's `releaseExplodedPlanes`): drops what this renderer made for its frames and keeps
    /// what it handed the system's renderer (the engines with their layer bitmaps, the test pictures), which stays in
    /// memory whatever happens here: made again, each would be one more copy (a new renderer each visit used to pile
    /// them up). The next visit measures its layers again, as the first did. On the render queue, after any frame in
    /// progress; skipped when another frame was asked for meanwhile.
    func releasePlanes(done: (() -> Void)? = nil) {
        queue.async { [self] in
            lock.lock(); let busy = running || pending != nil; lock.unlock()
            if !busy {
                stack?.release()
                measured = []
                shape = nil
                plates = [:]
                stagePictures = [:]
                changes = nil
                ci.clearCaches()
            }
            if let done { DispatchQueue.main.async(execute: done) }
        }
    }

    private func drain() {
        while true {
            // A pool per frame, as RenderEngine's loop (what a frame left autoreleased was freed only once the view stopped).
            let more: Bool = autoreleasepool {
                lock.lock()
                guard let request = pending else { running = false; lock.unlock(); return false }
                pending = nil
                lock.unlock()
                let frame = start(request)
                (frame.drawings.last?.done ?? DispatchGroup()).notify(queue: .main) { self.onFrame?(frame.finished()) }
                return true
            }
            if !more { return }
        }
    }

    /// Renders one request on the calling thread (headless checks).
    func render(_ r: Request) -> Frame {
        let frame = start(r)
        frame.drawings.last?.done.wait()
        return frame.finished()
    }

    /// Renders one request on the render queue; the GPU may still be at the frame's picture (`Frame.drawing`). Without a
    /// backdrop Clear and Tinted (headless), and anything where the GPU's part or the system's plate can't be had:
    /// `renderChanges`.
    ///
    /// Clear and Tinted recolour everything in the scene, a background the renderer is given too (measured: a colour
    /// ramp comes back nearly flat grey in Clear, dark purple in Tinted Dark). The system draws such an icon's content as
    /// the renderer's full-bleed image (channel-encoded, black where it leaves what is behind as it is; in Tinted Dark the
    /// tinted colour itself) and blends it onto whatever is behind. So their layers are put together into one such picture
    /// as the camera sees them, and that is blended the same way onto the stage and the plate, the system's glass plate
    /// over what the camera sees behind it (`livePlate`), in the space the canvas's icon is blended in, the window's.
    ///
    /// While the stack takes another's place (`Request.before`), that one's picture is made the same way: alone while its
    /// planes leave, then both, the new one's with the stage in it, to fade in over the other.
    private func start(_ r: Request) -> Frame {
        let t0 = CFAbsoluteTimeGetCurrent()
        let d = r.document, mono = d.appearance.isMono
        let slots = Self.layout(of: d, every: r.every)
        let size = CGSize(width: (d.previewCanvas.width * r.scale).rounded(), height: (d.previewCanvas.height * r.scale).rounded())
        var frame = Frame(documentKey: d, scale: r.scale, view: r.view, requestedAt: r.requestedAt)
        defer { frame.totalMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000 }
        let withPlate = mono || r.before?.document.appearance.isMono == true
        guard let stack, !withPlate || r.iconBackdrop != nil && GRRenderer.liveProblem() == nil else {
            renderChanges(r, into: &frame, slots: slots, size: size)
            frame.totalMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            return frame
        }
        let old = r.before.flatMap { b in measured.first { $0.key == b.document && $0.every == r.every }.map { (parts: $0.stack, document: b.document, projection: b.projection) } }
        var waits: [Appearance: () -> Void] = [:]
        if let old, r.fade < 1, old.document.appearance.isMono { waits[old.document.appearance] = startPlate(r, old.document, size: size) }
        if mono, waits[d.appearance] == nil { waits[d.appearance] = startPlate(r, d, size: size) }
        let now = parts(r, slots: slots, size: size, frame: &frame)
        let start = CFAbsoluteTimeGetCurrent()
        let display = r.display ?? (r.projection, r.viewport)
        func draw(_ parts: MeasuredStack.Prepared, _ d: SceneDocument, _ p: ExplodeProjection, rest: Double = 0, whole: Bool = false) -> IOSurface? {
            let mono = d.appearance.isMono
            let made = stack.compose(parts, p, size: display.size, over: stage(r, mono: mono, size: display.size), rest: rest, whole: whole,
                                     plateOf: mono ? d.appearance : nil, plateDone: waits[d.appearance])
            if made != nil, let drawing = stack.drawing { frame.drawings.append(drawing) }
            return made
        }
        if let old {
            frame.differs = !now.looksLike(old.parts)
            frame.fade = r.fade
        }
        if let old, r.fade < 1, let picture = draw(old.parts, old.document, old.projection) {
            (frame.picture, frame.mono) = (picture, old.document.appearance.isMono)
            if r.fade > 0, let over = draw(now, d, display.projection, whole: true) {
                frame.under = (picture, frame.mono)
                (frame.picture, frame.mono) = (over, mono)
            }
        } else {
            (frame.picture, frame.mono) = (draw(now, d, display.projection, rest: r.rest), mono)
        }
        for wait in waits.values { wait() }
        if r.before == nil {   // (what only the stack before needed)
            plates = plates.filter { $0.key == d.appearance }
            plateEngines = plateEngines.filter { $0.key == d.appearance }
            stack.keepPlates([d.appearance])
            stack.shrinkPool()
            stagePictures = stagePictures.filter { $0.key == mono }
        }
        frame.composeMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        frame.totalMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        return frame
    }

    /// The document's layers measured, now if they aren't: what changed since the last times. While the light turns its
    /// highlights are measured quickly, and in full once it rests.
    private func parts(_ r: Request, slots: [Slot], size: CGSize, frame: inout Frame) -> MeasuredStack.Prepared {
        let d = r.document, stack = stack!
        if let i = measured.firstIndex(where: { $0.key == d && $0.every == r.every && $0.scale == r.scale && (r.moving || $0.stack.exact) }) {
            if i > 0 {
                measured.insert(measured.remove(at: i), at: 0)
                forgetLater()
            }
        } else {
            var bare = d   // (the same shape in every appearance)
            bare.groups = []
            bare.appearance = .default
            bare.showCurrent()
            let outline = Self.geometry(bare)
            if shape?.key != outline || shape?.scale != r.scale {
                shape = (outline, r.scale, d.icon == nil ? nil : iconShape(d, scale: r.scale, size: size).flatMap { rawSurface($0, size: size) })
            }
            stack.halvesLight = r.halvesLight
            let made = stack.prepare(d, slots: slots, scale: r.scale, white: veil(1, size), black: veil(0, size), shape: shape?.surface,
                                     known: measured.map(\.stack), quick: r.moving)
            // It takes the place of the one with the same planes (an edit, another light), and of those at another scale. The
            // others stay as long as there is room.
            let ids = made.layers.map(\.id)
            measured.removeAll {
                $0.key != r.before?.document && (!$0.stack.exact || $0.scale != r.scale
                    || $0.key.appearance == d.appearance && $0.key.platform == d.platform && $0.stack.layers.map(\.id) == ids)
            }
            measured.insert((d, r.every, r.scale, made, false), at: 0)
            var counted = Set<ObjectIdentifier>(), bytes = 0
            _ = made.size(&counted)
            measured = measured.enumerated().filter { i, m in
                guard i > 0 else { return true }
                let more = m.stack.size(&counted), stays = m.key == r.before?.document || bytes + more < Self.keptBytes
                if stays { bytes += more }
                return stays
            }.map(\.element)
            forgetLater()
            frame.prepareMs = made.ms
            if LaunchEnvironment.values["VITRO_EXPLODELOG"] != nil {
                print(String(format: "layers: %d measured in %d renders, %.0f ms%@", made.layers.count, made.renders, made.ms, made.exact ? "" : " (quick)")
                      + String(format: ", %d stacks kept, %d MB besides", measured.count, bytes >> 20))
            }
        }
        // (Not at every frame of an edit made with the stack open: it takes a render of the canvas.)
        if r.measuresRest, r.before == nil, !d.appearance.isMono, !measured[0].triedRest {
            measured[0].stack.rest = canvasPicture(d, scale: r.scale).flatMap { stack.rest(of: measured[0].stack, $0, depths: slots.map(\.depth)) }
            measured[0].triedRest = true
        }
        return measured[0].stack
    }

    /// Lets the stacks besides the newest go once nothing has changed for a while.
    private func forgetLater() {
        changesMade += 1
        guard measured.count > 1 else { return }
        let now = changesMade
        queue.asyncAfter(deadline: .now() + Self.keptFor) { [weak self] in
            guard let self, self.changesMade == now else { return }
            self.measured.removeLast(max(self.measured.count - 1, 0))
        }
    }

    /// Starts drawing the document's glass plate (the icon with nothing on it) for this view, unless the stack has it: over
    /// one colour it looks the same from every view. Returns what waits for it. Where the view gives no picture behind it
    /// (edge on), it stays as it was.
    private func startPlate(_ r: Request, _ d: SceneDocument, size: CGSize) -> () -> Void {
        var bare = d
        bare.groups = []
        let key = PlateKey(icon: bare, scale: r.scale, stage: r.stage, backdrop: r.iconBackdrop), a = d.appearance
        guard r.stageImage != nil || plates[a] != key else { return {} }
        let engine = plateEngines[a] ?? RenderEngine()
        plateEngines[a] = engine
        let before = stack?.drawing, done = DispatchGroup()
        nonisolated(unsafe) var isNew = false
        DispatchQueue.global(qos: .userInteractive).async(group: done) { autoreleasepool {
            isNew = self.livePlate(r, plate: bare, engine: engine, size: size, after: before)
        } }
        return {
            done.wait()
            if isNew { self.plates[a] = key }
        }
    }

    /// What the canvas shows of `d`: the render, with a scene's System Glass groups drawn in as an export has them (the
    /// scene's parts one over another, `SceneDocument.stackParts`).
    private func canvasPicture(_ d: SceneDocument, scale: Double) -> CGImage? {
        let stack = d.stackParts(all: true)
        guard !stack.isEmpty else { return canvasEngine.render(d, scale: scale, cached: true).image }
        return canvasEngine.renderStack(stack, scale: scale, cached: false).image
    }

    /// A picture as RGBA half floats in extended sRGB, the renderer's own kind.
    static func halfFloat(_ image: CGImage) -> CGImage {
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 16, bytesPerRow: 0, space: Rasterizer.extendedSRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        else { return image }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage() ?? image
    }

    // MARK: System Glass

    /// The System Glass group in `one` drawn over `b` (the plane's picture of what is behind it, `scale` pixels per scene
    /// unit), as an export draws it (`SystemGlassExport.glassPiece`: the system's layers, off screen). Those layers and
    /// the values are the main thread's: from the render queue, the render waits for it there.
    /// `origin`: where `b` lies on the canvas (pixels at `scale`), when it is a part of it (`RenderEngine.region`).
    static func systemGlass(_ one: SceneDocument, over b: CGImage, scale: Double, origin: CGPoint = .zero) -> CGImage? {
        let size = CGSize(width: b.width, height: b.height)
        // The main thread only says what to draw (the scene's glass and the presets' values are its): the iOS
        // helper's piece or the system's layers are drawn here, on the render queue (20–50 ms a piece for the helper
        // then, 10–15 ms for the layers, which the main thread's events waited behind).
        func onMain<T>(_ f: @escaping @MainActor () -> T) -> T {
            Thread.isMainThread ? MainActor.assumeIsolated(f) : DispatchQueue.main.sync { MainActor.assumeIsolated(f) }
        }
        let k = CGFloat(scale)
        let tlog = LaunchEnvironment.values["VITRO_GLASSTIME"] != nil
        var t = CACurrentMediaTime()
        func lap(_ what: String) { if tlog { let n = CACurrentMediaTime(); print(String(format: "    %@ %.1f ms", what, (n - t) * 1000)); t = n } }
        let sim = onMain { SystemGlassExport.simGlassJob(one, k: k, size: size, origin: origin) }
        lap("job")
        // (An iOS helper that gives nothing: the macOS preset of the same name, as before it was ready.)
        func mac() -> (image: CGImage, rect: CGRect)? { onMain { SystemGlassExport.macGlassJob(one, k: k, size: size, origin: origin) }?.draw(over: b, size: size, passes: 1) }
        let base = CIImage(cgImage: b)
        let full = CGRect(origin: .zero, size: size)
        // The picture's pixels, read once for the helper's backdrop and the patch (a renderer's image copies them all).
        let data = sim != nil && VideoFrames.surface(of: b) == nil && GlassPixels.isCanvasFormat(b) && (GlassPixels.filling || GlassPixels.patching) ? GlassPixels.pixels(b) : nil
        let simResult = sim?.drawOrPatch(over: b, data: data, size: size, patchDirect: GlassPixels.patching)
        if let patched = simResult?.patched {
            lap("piece+patch")
            return patched
        }
        let simPiece: (image: CGImage, rect: CGRect)? = simResult.flatMap { r in r.piece.map { ($0, r.rect) } }
        if sim != nil, simPiece == nil { SimGlassJob.noteMiss() }   // (macOS's glass instead: a video export stops)
        guard let piece = simPiece ?? mac() else {
            return glassContext.createCGImage(base.cropped(to: full), from: full, format: .RGBAh, colorSpace: b.colorSpace ?? Rasterizer.extendedSRGB)
        }
        lap("piece")
        defer { lap("patch") }
        // An opaque piece: its pixels, converted (GlassPixels).
        if GlassPixels.patching, let patched = GlassPixels.patch(b, data: data, with: piece.image, at: piece.rect) { return patched }
        // Laid into the picture (Core Image: y up).
        let image = CIImage(cgImage: piece.image).transformed(by: CGAffineTransform(translationX: piece.rect.minX, y: size.height - piece.rect.maxY))
            .composited(over: base)
        if let patched = patch(b, with: image, in: piece.rect, size: size) { return patched }
        return glassContext.createCGImage(image, from: full, format: .RGBAh,
                                          colorSpace: piece.image.colorSpace ?? Rasterizer.extendedSRGB)
    }

    /// `b` with only `rect` (pixels, y down) replaced by `image` there, in `b`'s own format and colour space: the rest
    /// copied as it is. Core Image drew the whole picture before (2026-12-03), uploading it and reading it back for a
    /// piece a tenth of it: more than half of a System Glass part's time while dragging or turning the light. That also
    /// tagged the result as the piece's colour space (sRGB from the iOS helper), clipping the picture's extended values.
    /// nil (draw it all) for a picture that is not RGBA half floats of `size`.
    static func patch(_ b: CGImage, with image: CIImage, in rect: CGRect, size: CGSize) -> CGImage? {
        let w = b.width, h = b.height
        guard w == Int(size.width), h == Int(size.height), b.bitsPerComponent == 16, b.bitsPerPixel == 64,
              b.bitmapInfo.contains(.floatComponents), b.alphaInfo == .premultipliedLast, let space = b.colorSpace,
              let source = b.dataProvider?.data, CFDataGetLength(source) >= b.bytesPerRow * h else { return nil }
        let r = rect.integral.intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard !r.isEmpty else { return b }
        guard let piece = glassContext.createCGImage(image, from: CGRect(x: r.minX, y: CGFloat(h) - r.maxY, width: r.width, height: r.height),
                                                     format: .RGBAh, colorSpace: space),
              let pieceData = piece.dataProvider?.data, let out = CFDataCreateMutableCopy(nil, 0, source) else { return nil }
        let x0 = Int(r.minX), y0 = Int(r.minY), pw = Int(r.width), ph = Int(r.height)
        guard piece.width == pw, piece.height == ph else { return nil }
        let dst = CFDataGetMutableBytePtr(out)!, src = CFDataGetBytePtr(pieceData)!
        for y in 0..<ph {
            memcpy(dst + (y0 + y) * b.bytesPerRow + x0 * 8, src + y * piece.bytesPerRow, pw * 8)
        }
        guard let provider = CGDataProvider(data: out) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: b.bytesPerRow, space: space,
                       bitmapInfo: b.bitmapInfo, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
    private static let glassContext = CIContext(options: working.merging([.cacheIntermediates: false]) { $1 })

    // MARK: The planes' own pictures

    /// The icon rendered with its layers turned on one at a time, a plane being what its layer changes (the least opaque
    /// colour that, over the render before, gives the render after).
    private func renderChanges(_ r: Request, into frame: inout Frame, slots: [Slot], size: CGSize) {
        let t0 = CFAbsoluteTimeGetCurrent()
        let d = r.document
        if changes?.key != d || changes?.scale != r.scale {
            let layers = slots.filter { $0.group >= 0 }
            var planes: [UUID: (CIImage, IOSurface?)] = [:]
            var doc = d
            for s in layers { doc.groups[s.group].layers[s.layer].opacity = 0 }
            changesEngine.iconBackdrop = nil
            changesEngine.iconSteps = 0x807
            func render(_ x: SceneDocument) -> FloatPixels? {
                changesEngine.render(x, scale: r.scale, cached: true).image.map(FloatPixels.init)
            }
            guard var before = render(doc), before.w == Int(size.width), before.h == Int(size.height),
                  let base = materialize(CIImage(cgImage: before.image()), size: size) else { return }
            for s in layers {
                doc.groups[s.group].layers[s.layer].opacity = d.groups[s.group].layers[s.layer].opacity
                guard let after = render(doc), after.w == before.w, after.h == before.h else { continue }
                let change = Self.change(from: before, to: after)
                if let made = materialize(CIImage(cgImage: change.image()), size: size) {
                    planes[s.id] = (made.image.cropped(to: Self.drawn(change)), made.surface)
                }
                before = after
            }
            changes = (d, r.scale, (base.image, base.surface), planes)
            frame.prepareMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            if LaunchEnvironment.values["VITRO_EXPLODELOG"] != nil { print(String(format: "planes (changes): %d renders in %.0f ms", layers.count + 1, frame.prepareMs)) }
        }
        guard let changes else { return }
        for (n, s) in slots.enumerated() {
            guard let p = n == 0 ? changes.background : changes.planes[s.id], !p.0.extent.isEmpty else { continue }
            frame.ids.append(s.id)
            frame.slots.append(n)
            frame.images.append(p.0)
            frame.surfaces.append(p.1)
        }
    }

    /// One grey over the whole plane but the pixels in its corners (opaque over the whole canvas, the renderer takes a layer
    /// for the background, which Clear leaves out). Without its outermost pixels all around, the renderer drew it another
    /// pixel smaller on a watch's canvas, and where the circle reaches the edge every layer had a short black line.
    private func veil(_ grey: CGFloat, _ size: CGSize) -> CGImage {
        // One per size: the system's finaliser keeps every layer image it is handed (`RenderEngine.reuse`).
        if let v = veilImages[grey], v.width == Int(size.width), v.height == Int(size.height) { return v }
        let w = Int(size.width), h = Int(size.height)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: Rasterizer.sRGB,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: grey, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        for (x, y) in [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)] { ctx.clear(CGRect(x: x, y: y, width: 1, height: 1)) }
        let v = ctx.makeImage()!
        veilImages[grey] = v
        return v
    }
    private var veilImages: [CGFloat: CGImage] = [:]
    private func shapeWhite(_ size: CGSize) -> CGImage {
        if let v = shapeWhiteImage, v.width == Int(size.width), v.height == Int(size.height) { return v }
        let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: Rasterizer.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        let v = ctx.makeImage()!
        shapeWhiteImage = v
        return v
    }
    private var shapeWhiteImage: CGImage?

    /// The icon's shape (its alpha) at the planes' size: the icon with nothing on it, in Default (where the renderer's
    /// mask step cuts it), over white. The images the layers are measured from are not cut to it (the mask step leaves the
    /// full-bleed ones of Clear and Tinted whole: Maps' roads ran past the corners in the 3D view), so `MeasuredStack` cuts
    /// the planes.
    private func iconShape(_ d: SceneDocument, scale: Double, size: CGSize) -> CIImage? {
        var bare = d
        bare.groups = []
        bare.appearance = .default
        bare.showCurrent()
        // An opaque white picture behind it, cut by the mask step. Not a white fill: since fills go to the renderer as
        // its plate (`RenderEngine.plate`), which the mask step alone does not draw, that came back empty, and every layer was cut away to nothing.
        shapeEngine.backgroundOverride = shapeWhite(size)
        shapeEngine.iconSteps = 0x800
        guard let image = shapeEngine.render(bare, scale: scale, cached: false).image,
              image.width == Int(size.width), image.height == Int(size.height),
              // Copied into a plain 8-bit image of its own (the renderer reuses its images' memory; an IOSurface read back
              // into Core Image loses the alpha this is for).
              let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage().map { CIImage(cgImage: $0, options: [.colorSpace: NSNull()]) }
    }

    /// A refracting glass layer: its group refracts (and the Render pane's refraction step is on), inwards or, below 0,
    /// outwards.
    static func refracts(_ d: SceneDocument, group gi: Int) -> Bool {
        let g = d.groups[gi]
        return d.refractionStep && g.refractionOn && g.refractionStrength != 0 && g.layers.contains { $0.visible && $0.glass }
    }
    /// Glass that blurs what is behind it.
    static func blurs(_ d: SceneDocument, group gi: Int) -> Bool {
        let g = d.groups[gi]
        return d.blurStep && g.blurOn && g.blur > 0
    }

    /// The Clear or Tinted plate (the icon with no layer on) over what plane 0 has behind it from the camera, rectified
    /// into the plane with a margin around it for the plate's edges. Only the plate draws again: the system layers of the
    /// same icon are kept (GlassRenderer), so a frame is the composite, its readback, and the plate's redraw.
    private func livePlate(_ r: Request, plate: SceneDocument, engine plateEngine: RenderEngine, size: CGSize, after before: MeasuredStack.Drawing?) -> Bool {
        guard let stack, GRRenderer.liveProblem() == nil else { return false }
        let t0 = CFAbsoluteTimeGetCurrent()
        defer { if LaunchEnvironment.values["VITRO_PLATELOG"] != nil { print(String(format: "plate %.1f ms", (CFAbsoluteTimeGetCurrent() - t0) * 1000)) } }
        let c = r.document.previewCanvas
        // The margin the engine wants (8 % of the plate's shorter side), so the picture is handed over as it is. Moving,
        // at half its detail: the plate redraws from a new picture every frame, and its time goes with the picture's pixels.
        let m = Double((0.08 * min(size.width, size.height)).rounded()) / r.scale
        guard let back = behindImage(r, size: size, detail: r.moving ? 0.5 : 1, margin: m),
              let picture = ci.createCGImage(back, from: CGRect(origin: .zero, size: back.extent.size), format: .RGBA8, colorSpace: Rasterizer.sRGB)
        else { return false }
        if LaunchEnvironment.values["VITRO_PLATELOG"] != nil { print(String(format: "  behind %.1f ms %dx%d", (CFAbsoluteTimeGetCurrent() - t0) * 1000, picture.width, picture.height)) }
        plateEngine.iconSteps = 0x807
        plateEngine.iconBackdrop = IconBackdrop(color: r.stage, picture: picture,
                                               pictureRect: CGRect(x: -m, y: -m, width: c.width + 2 * m, height: c.height + 2 * m),
                                               space: r.iconBackdrop?.space)
        let rendered = plateEngine.render(plate, scale: r.scale, cached: true)
        guard let image = rendered.image else { return false }
        if LaunchEnvironment.values["VITRO_PLATELOG"] != nil {
            print(String(format: "  render %.1f ms (renderer %.1f)", (CFAbsoluteTimeGetCurrent() - t0) * 1000, rendered.renderMs))
        }
        return stack.setPlate(image, for: plate.appearance, after: before)
    }

    /// The least opaque premultiplied colour T with after = T + (1 − T.alpha)·before, per pixel.
    private static func change(from before: FloatPixels, to after: FloatPixels) -> FloatPixels {
        var out = FloatPixels(w: before.w, h: before.h)
        out.p.withUnsafeMutableBufferPointer { o in
            let op = o.baseAddress!
            DispatchQueue.concurrentPerform(iterations: before.h) { y in
                for x in 0..<before.w {
                    let j = (y * before.w + x) * 4
                    let ba = before.p[j + 3], aa = after.p[j + 3]
                    var a: Float = ba < 0.999 ? max(0, (aa - ba) / (1 - ba)) : 0
                    for c in 0..<3 {
                        let b = before.p[j + c], v = after.p[j + c]
                        if v < b - 0.0005 { a = max(a, 1 - v / max(b, 0.0001)) }   // darker: covers some of it
                        else if v > b + 0.0005 { a = max(a, (v - b) / max(ba - b, 0.0001)) }   // lighter, up to before's alpha (white over it)
                    }
                    a = min(1, a)
                    guard a > 0.0005 else { continue }
                    for c in 0..<3 { op[j + c] = after.p[j + c] - (1 - a) * before.p[j + c] }
                    op[j + 3] = a
                }
            }
        }
        return out
    }

    /// A raw recipe rendered into an IOSurface of half floats, tagged extended sRGB for the view.
    private func rawSurface(_ image: CIImage, size: CGSize) -> IOSurface? {
        guard let s = IOSurface(properties: [.width: Int(size.width), .height: Int(size.height), .bytesPerElement: 8,
                                             .pixelFormat: kCVPixelFormatType_64RGBAHalf]) else { return nil }
        if let list = Rasterizer.extendedSRGB.copyPropertyList() { IOSurfaceSetValue(s, kIOSurfaceColorSpace, list) }
        let destination = CIRenderDestination(ioSurface: s)
        destination.colorSpace = nil   // as it is
        destination.isFlipped = true
        do { try rawCI.startTask(toRender: image, from: CGRect(origin: .zero, size: size), to: destination, at: .zero).waitUntilCompleted() } catch { return nil }
        return s
    }
    private let rawCI = CIContext(options: [.workingColorSpace: NSNull(), .workingFormat: CIFormat.RGBAf, .cacheIntermediates: false])

    /// The part of an image that draws anything (alpha above zero), in Core Image's coordinates (y up), a pixel wider.
    private static func drawn(_ px: FloatPixels) -> CGRect {
        guard px.w > 0, px.h > 0 else { return .zero }
        var rows = [(lo: Int, hi: Int)](repeating: (Int.max, -1), count: px.h)
        rows.withUnsafeMutableBufferPointer { out in
            px.p.withUnsafeBufferPointer { p in
                DispatchQueue.concurrentPerform(iterations: px.h) { y in
                    var lo = Int.max, hi = -1
                    for x in 0..<px.w where p[(y * px.w + x) * 4 + 3] > 0.0005 { lo = min(lo, x); hi = x }
                    out[y] = (lo, hi)
                }
            }
        }
        guard let top = rows.firstIndex(where: { $0.hi >= 0 }), let bottom = rows.lastIndex(where: { $0.hi >= 0 }) else { return .zero }
        let lo = rows.map(\.lo).min()!, hi = rows.map(\.hi).max()!
        return CGRect(x: lo - 1, y: px.h - bottom - 2, width: hi - lo + 3, height: bottom - top + 3)
            .intersection(CGRect(x: 0, y: 0, width: px.w, height: px.h))
    }

    /// A recipe rendered into a surface for the view, and read back from it.
    private func materialize(_ image: CIImage, size: CGSize) -> (image: CIImage, surface: IOSurface?)? {
        surface(image, size: size).map { (CIImage(ioSurface: $0, options: [.colorSpace: Rasterizer.extendedSRGB]), $0) }
    }

    /// A Core Image recipe rendered into an IOSurface of half floats, which Core Animation shows as it is.
    private func surface(_ image: CIImage, size: CGSize, space: CGColorSpace = Rasterizer.extendedSRGB) -> IOSurface? {
        guard let s = IOSurface(properties: [.width: Int(size.width), .height: Int(size.height), .bytesPerElement: 8,
                                             .pixelFormat: kCVPixelFormatType_64RGBAHalf]) else { return nil }
        if let list = space.copyPropertyList() { IOSurfaceSetValue(s, kIOSurfaceColorSpace, list) }
        let destination = CIRenderDestination(ioSurface: s)
        destination.colorSpace = space
        destination.isFlipped = true
        do { try ci.startTask(toRender: image, from: CGRect(origin: .zero, size: size), to: destination, at: .zero).waitUntilCompleted() } catch { return nil }
        return s
    }

    /// Plane i's corners on the screen (Core Image's y up), or those of its rect grown by `margin` canvas units.
    private func corners(plane i: Int, _ r: Request, margin m: Double = 0) -> [CGPoint] {
        let w = r.document.previewCanvas.width, h = r.document.previewCanvas.height
        return [(-m, -m), (w + m, -m), (-m, h + m), (w + m, h + m)].map { c in
            let p = r.projection.point(c.0, c.1, plane: i)
            return CGPoint(x: p.x, y: r.viewport.height - p.y)
        }
    }

    /// The view as the camera sees it (headless checks).
    func picture(_ frame: Frame, _ r: Request) -> CGImage? {
        var image = stage(r)
        for (plane, j) in zip(frame.images, frame.slots) where !plane.extent.isEmpty { image = place(plane, plane: j, r).composited(over: image) }
        func lay(_ made: IOSurface, mono: Bool, opacity: Double = 1) {
            let over = CIImage(ioSurface: made, options: [.colorSpace: Self.space(r, mono: mono)])
                .transformed(by: CGAffineTransform(scaleX: r.viewport.width / Double(made.width), y: r.viewport.height / Double(made.height)))
            let shown = CIVector(x: 0, y: 0, z: 0, w: opacity)
            image = (opacity == 1 ? over : over.applyingFilter("CIColorMatrix", parameters: ["inputAVector": shown])).composited(over: image)
        }
        if let under = frame.under { lay(under.picture, mono: under.mono) }
        if let made = frame.picture { lay(made, mono: frame.mono, opacity: frame.under == nil ? 1 : frame.fade) }
        return ci.createCGImage(image, from: CGRect(origin: .zero, size: r.viewport), format: .RGBA8, colorSpace: Rasterizer.sRGB)
    }

    /// A plane's whole image in its own pixels.
    private static func planeRect(_ r: Request) -> CGRect {
        CGRect(x: 0, y: 0, width: (r.document.previewCanvas.width * r.scale).rounded(), height: (r.document.previewCanvas.height * r.scale).rounded())
    }

    private func place(_ image: CIImage, plane i: Int, _ r: Request) -> CIImage {
        let q = corners(plane: i, r)
        let f = CIFilter.perspectiveTransformWithExtent()   // the whole plane's corners (its image may be cut to what it draws)
        f.inputImage = image
        f.extent = Self.planeRect(r)
        f.topLeft = q[0]; f.topRight = q[1]; f.bottomLeft = q[2]; f.bottomRight = q[3]
        return f.outputImage ?? image
    }

    /// The stage in the viewport's pixels (Core Image's y up): its colour, and the picture over it.
    private func stage(_ r: Request) -> CIImage {
        var out = CIImage(color: CIColor(cgColor: r.stage))
        if let picture = r.stageImage, !r.stageRect.isEmpty {
            let e = picture.extent, rect = r.stageRect
            let placed = picture.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)
                .concatenating(CGAffineTransform(scaleX: rect.width / e.width, y: rect.height / e.height))
                .concatenating(CGAffineTransform(translationX: rect.minX, y: r.viewport.height - rect.maxY)))
            out = placed.composited(over: out)
        }
        return out
    }

    /// The space the view's picture is in: Clear's and Tinted's the one the canvas's icon is blended in (`GRScene.compositingSpace`).
    private static func space(_ r: Request, mono: Bool) -> CGColorSpace {
        (mono ? r.iconBackdrop?.space : nil).flatMap { CGColorSpaceCreateExtended($0) } ?? Rasterizer.extendedSRGB
    }

    /// The same for the stack (`MeasuredStack`), its picture in the pixels the stack is composed at, drawn when it changes.
    private func stage(_ r: Request, mono: Bool, size: CGSize) -> MeasuredStack.Stage {
        let space = Self.space(r, mono: mono), c = r.stage.converted(to: space, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, 1]
        var made = MeasuredStack.Stage(colour: SIMD4(Float(c[0]), Float(c[1]), Float(c[2]), 1), space: space)
        guard let picture = r.stageImage, !r.stageRect.isEmpty else { stagePictures = [:]; return made }
        let k = CGAffineTransform(scaleX: size.width / r.viewport.width, y: size.height / r.viewport.height), rect = r.stageRect.applying(k)
        // (It comes from the projection, and turning, a rounding of it drew the picture again every other frame: 5 ms.)
        func near(_ a: CGRect, _ b: CGRect) -> Bool { max(abs(a.minX - b.minX), abs(a.minY - b.minY), abs(a.maxX - b.maxX), abs(a.maxY - b.maxY)) < 0.05 }
        if let s = stagePictures[mono], s.image === picture, s.size == size, s.stage == r.stage, s.space == space, near(s.rect, rect) {} else {
            stagePictures[mono] = surface(stage(r).transformed(by: k), size: size, space: space).map { (picture, rect, size, r.stage, space, $0) }
        }
        made.picture = stagePictures[mono].flatMap { stack?.texture($0.surface) }
        return made
    }

    /// What is behind the bottom plane from the camera, in the plane's own pixels with a margin around it, as a Core Image
    /// recipe at a fraction of the plane's resolution: the stage as the camera sees it (on the screen), with the plane's
    /// own quadrilateral on the screen rectified into the plane. (Carrying the stage's rectangle straight onto the plane
    /// went wrong at steep angles: corners beyond the plane's horizon land on the half of its plane behind the camera, the
    /// quadrilateral folds, and Core Image drew nothing.)
    private func behindImage(_ r: Request, size: CGSize, detail d: Double, margin: Double) -> CIImage? {
        let grow = 1 + 2 * margin / max(r.document.previewCanvas.width, 1)
        let small = CGSize(width: (size.width * d * grow).rounded(), height: (size.height * d * grow).rounded())
        let q = corners(plane: 0, r, margin: margin)
        let f = CIFilter.perspectiveCorrection()
        f.inputImage = stage(r)
        f.topLeft = q[0]; f.topRight = q[1]; f.bottomLeft = q[2]; f.bottomRight = q[3]
        f.crop = true
        guard let rectified = f.outputImage, !rectified.extent.isInfinite, rectified.extent.width > 0, rectified.extent.height > 0 else { return nil }
        let e = rectified.extent
        return rectified.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)
                                        .concatenating(CGAffineTransform(scaleX: small.width / e.width, y: small.height / e.height)))
            .cropped(to: CGRect(origin: .zero, size: small))
    }

    /// A rendered plane as an image (headless checks: is what the view shows the recipe?).
    func image(of surface: IOSurface, format: CIFormat = .RGBA8) -> CGImage? {
        let image = CIImage(ioSurface: surface, options: [.colorSpace: Rasterizer.extendedSRGB])
        return ci.createCGImage(image, from: image.extent, format: format, colorSpace: format == .RGBA8 ? Rasterizer.sRGB : Rasterizer.extendedSRGB)
    }
}

// MARK: - View

/// The exploded view: plane layers drawn with `ExplodeProjection`, their textures from `ExplodedRenderer`.
/// Drag turns the stack, pinch zooms, scrolling pans, a click selects a layer, a double click resets the view.
final class ExplodedNSView: NSView {
    weak var store: Store?
    private let renderer: ExplodedRenderer   // the store's, kept between visits
    private let host = CALayer()
    private let stack = CALayer()         // the layers' picture (`ExplodedRenderer.Frame.picture`), over the whole view
    private let over = CALayer()          // the next stack's while it fades in over that (`Frame.under`)
    private var planes: [(id: UUID, layer: CALayer)] = []   // instead of it, laid out here (`renderChanges`)
    private var outlines: [UUID: CAShapeLayer] = [:]   // each slot's
    private var order: [UUID] = []                     // the planes' ids, bottom to top (those on their way out too)
    private var motion: ExplodeMotion?                 // where the planes are; the stack drawn may still be the one before
    private var shownDocument: SceneDocument?
    private var shownEvery = ExplodedRenderer.showsEveryLayer
    private var hovered: UUID?
    private var refine: DispatchWorkItem?
    private var link: CADisplayLink?
    private var animation: (from: (Double, Double, Double), to: (Double, Double, Double), start: Double, duration: Double, done: (() -> Void)?)?
    private var dragStart: (point: CGPoint, yaw: Double, pitch: Double)?
    private var dragged = false
    var lastFrame = ExplodedRenderer.Frame()   // self-test
    private(set) var frames = 0               // delivered frames (self-test)

    override var isFlipped: Bool { true }

    init(renderer: ExplodedRenderer) {
        self.renderer = renderer
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        host.anchorPoint = .zero
        stack.anchorPoint = .zero
        stack.contentsGravity = .resize
        over.anchorPoint = .zero
        over.contentsGravity = .resize
        over.isHidden = true
        backdropLayer.contentsGravity = .resizeAspectFill
        backdropLayer.minificationFilter = .trilinear
        backdropLayer.isHidden = true
        host.addSublayer(backdropLayer)
        host.addSublayer(stack)
        host.addSublayer(over)
        layer?.addSublayer(host)
        renderer.onFrame = { [weak self] frame in self?.show(frame) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    var camera: ExplodeCamera? { store?.explodeCamera }

    func attach(_ store: Store) {
        self.store = store
        store.explodeCamera.onChange = { [weak self] in self?.cameraChanged() }
        store.explodeCamera.onReset = { [weak self] in self?.animate(to: (ExplodeCamera.defaultYaw, ExplodeCamera.defaultPitch, 1), duration: 0.45) }
        store.explodedSink = { [weak self] in self?.storeChanged() }
        store.leaveExploded = { [weak self] done in
            guard let self, let camera = self.camera else { done(); return }
            self.motion?.finish()
            self.rebuildPlanes()
            self.animate(to: (camera.yaw, camera.pitch, 0), duration: 0.45, done: done)
        }
        // Enter: the canvas stays in view while the planes are prepared (a second or so the first time for an icon
        // of many layers); then the flat planes, which look like the canvas, open up.
        waitingToEnter = store.explodeCamera.amount < 1
        store.explodeCamera.preparing = true
        layer?.opacity = 0
        storeChanged()
        // An iOS System Glass group shows the macOS preset of its name until its simulator's helper is ready.
        if simObserver == nil {
            simObserver = NotificationCenter.default.addObserver(forName: SimGlassClient.changed, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.requestRender(interactive: false) }
            }
        }
    }
    private var simObserver: NSObjectProtocol?

    private var waitingToEnter = false
    private var ready = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        link = displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    private var laidOutSize = CGSize.zero

    override func layout() {
        super.layout()
        guard bounds.size != laidOutSize else { return }   // SwiftUI lays the view out again for unrelated changes
        laidOutSize = bounds.size
        host.frame = bounds
        stack.frame = host.bounds
        over.frame = host.bounds
        updateBackdrop()
        layoutPlanes()
        requestRender(interactive: true)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        requestRender(interactive: false)
    }

    // MARK: Geometry

    private var clearArea: CGRect {
        let i = safeAreaInsets
        return CGRect(x: i.left, y: i.top, width: max(bounds.width - i.left - i.right, 1), height: max(bounds.height - i.top - i.bottom, 1))
    }
    private var lastInsets = NSEdgeInsetsZero

    /// Points per canvas unit at which the canvas fits the clear area (the flat stack's size).
    private func fitScale() -> Double {
        guard let store else { return 1 }
        let canvas = store.document.previewCanvas, v = clearArea
        return min(max(v.width - 96, 1) / canvas.width, max(v.height - 96, 1) / canvas.height)
    }

    /// The view of the planes `ids`, of all there are without.
    private func projection(_ ids: [UUID]? = nil) -> ExplodeProjection? {
        guard let store, let camera, let motion else { return nil }
        let canvas = store.document.previewCanvas
        let v = clearArea
        // Flat, the planes sit where the canvas shows the scene, at its zoom and pan (so entering and leaving join the
        // canvas wherever it is); apart, the stack fits a little smaller than the canvas at Fit, at the view's own zoom
        // and pan. In between, both move from one to the other.
        let fit = min(max(v.width - 96, 1) / canvas.width, max(v.height - 96, 1) / canvas.height)
        let t = camera.amount
        // (Flat at the canvas's own Fit, which keeps an icon at Icon Composer's size: the window's `fit` made the flat
        // stack larger than the canvas it replaces, 2026-11-28.)
        let flatK = store.zoom ?? Double(CanvasNSView.fitScale(store.document, in: v)), apartK = fit * 0.7 * camera.zoom
        let k = flatK + (apartK - flatK) * t
        let flat = CGPoint(x: v.midX + store.canvasPan.x, y: v.midY + store.canvasPan.y)
        let apart = CGPoint(x: v.midX + camera.pan.x, y: v.midY + camera.pan.y)
        let center = CGPoint(x: flat.x + (apart.x - flat.x) * t, y: flat.y + (apart.y - flat.y) * t)
        let deg = Double.pi / 180
        // Many layers: closer together, so the stack stays about as deep as five layers apart.
        let crowding = min(1, 5 / max(motion.top.value, 1))
        let p = ExplodeProjection(canvas: canvas, k: k, center: center,
                                 yaw: camera.yaw * deg * t, pitch: camera.pitch * deg * t,
                                 spacing: camera.spacing * camera.zoom * crowding * t * k / max(apartK, 0.0001), depths: [],
                                 distance: 3.2 * max(canvas.width, canvas.height) * k)
        return motion.placed(ids ?? order, in: p)
    }

    private func storeChanged() {
        guard let store else { return }
        let d = store.document
        if shownEvery != ExplodedRenderer.showsEveryLayer {   // (the setting: at once)
            shownEvery = ExplodedRenderer.showsEveryLayer
            shownDocument = d
            motion = ExplodeMotion(d)
            rebuildPlanes()
            requestRender(interactive: false)
        } else if d != shownDocument {
            shownDocument = d
            // Planes that come and go are seen doing so once the stack is open.
            let moves = ready && lastFrame.picture != nil && (camera?.amount ?? 0) > 0.999 && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if motion == nil { motion = ExplodeMotion(d) } else { motion?.change(to: d, moves: moves) }
            rebuildPlanes()
            requestRender(interactive: true)
        }
        let stage = stage, recoloured = host.backgroundColor != stage
        layer?.backgroundColor = stage
        host.backgroundColor = stage
        if updateBackdrop() || recoloured { requestRender(interactive: false) }   // glass shows it
        updateOutlines()
    }

    private let backdropLayer = CALayer()   // the picture backdrop, filling the view as on the canvas
    private var stagePicture: (image: CGImage, ci: CIImage, pixels: CGSize)?

    /// The picture backdrop's layer; whether the picture changed.
    @discardableResult private func updateBackdrop() -> Bool {
        let picture = store?.backdropKind == .picture ? store?.backdrop?.image : nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdropLayer.isHidden = picture == nil
        let rect = pictureRect() ?? bounds
        backdropLayer.frame = rect
        let contents = picture.map { BackdropPicture.contents(for: $0, store?.backdrop) }
        if (backdropLayer.contents as AnyObject?) !== contents { backdropLayer.contents = contents }
        CATransaction.commit()
        let scale = window?.backingScaleFactor ?? 2
        let wanted = picture == nil ? .zero : rect.size
        let pixels = CGSize(width: min(4096, (wanted.width * scale).rounded()), height: min(4096, (wanted.height * scale).rounded()))
        // (With no picture, `stagePicture?.ci.extent.size` is nil, never .zero: the solid backdrop read as a new picture
        // at every change, and each turn of the light asked for a frame at rest besides the moving one, which took its
        // place: the highlights measured in full; 13 fps against a picture's 20.)
        guard stagePicture?.image !== picture || (stagePicture?.pixels ?? .zero) != pixels else { return false }
        // At the view's pixels, in an IOSurface: the composite behind glass reads it every frame. A movie's frame is in
        // one already (`BackdropPicture.Loaded.surface`): read from there and scaled on the GPU (drawing each frame
        // into a surface of the view's size took most of the main thread while a movie played, 2026-12-04).
        stagePicture = picture.flatMap { image in
            if let loaded = store?.backdrop, loaded.image === image, let surface = loaded.surface, pixels.width >= 1, pixels.height >= 1 {
                let sx = pixels.width / CGFloat(surface.width), sy = pixels.height / CGFloat(surface.height)
                let ci = CIImage(ioSurface: surface, options: [.colorSpace: Rasterizer.sRGB])
                    .transformed(by: CGAffineTransform(scaleX: sx, y: sy), highQualityDownsample: true)
                    .cropped(to: CGRect(origin: .zero, size: pixels))
                return (image, ci, pixels)
            }
            return BackdropPicture.surfaceImage(image, pixels: pixels).map { (image, $0, pixels) }
        }
        return true
    }

    /// Where the picture backdrop lies (view points), as on the canvas at Fit (`BackdropPicture.inView`).
    private func pictureRect() -> CGRect? {
        guard let store, store.backdropKind == .picture, let loaded = store.backdrop else { return nil }
        let fit = CanvasNSView.fitScale(store.document, in: clearArea)
        let r = BackdropPicture.inView(loaded, bounds: bounds, area: clearArea, canvas: store.document.previewCanvas, fit: fit)
        return store.backdropPlacement.apply(r, middle: CGPoint(x: clearArea.midX, y: clearArea.midY), fit: fit)
    }

    private func rebuildPlanes() {
        guard let ids = motion?.planes.map(\.id) else { return }
        if ids != order {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (id, o) in outlines where !ids.contains(id) { o.removeFromSuperlayer(); outlines[id] = nil }
            for id in ids where outlines[id] == nil {
                let outline = CAShapeLayer()
                outline.fillColor = nil
                outline.anchorPoint = .zero
                outline.position = .zero
                outlines[id] = outline
            }
            order = ids
            for id in order { host.addSublayer(outlines[id]!) }   // above everything
            CATransaction.commit()
        }
        layoutPlanes()
    }

    /// A frame's picture in its layer, and how light it may get.
    private static func show(_ picture: IOSurface?, mono: Bool, in layer: CALayer) {
        layer.showsLighterThanWhite(mono)
        if (layer.contents as? IOSurface) !== picture { layer.contents = picture }
    }

    /// The layers for a frame: its planes, bottom to top.
    private func arrange(_ frame: ExplodedRenderer.Frame) {
        guard frame.ids != planes.map(\.id) else { return }
        let before = planes
        planes = frame.ids.map { id in
            if let known = before.first(where: { $0.id == id }) { return known }
            let l = CALayer()
            l.anchorPoint = .zero
            l.position = .zero
            l.contentsGravity = .resize
            l.magnificationFilter = .linear
            l.isDoubleSided = true
            return (id, l)
        }
        for (_, l) in before { l.removeFromSuperlayer() }
        for (_, l) in planes { host.insertSublayer(l, below: stack) }
    }

    private func layoutPlanes(_ given: ExplodeProjection? = nil) {
        guard let d = shownDocument, let p = given ?? projection() else { return }
        shownProjection = p
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let canvas = CGRect(origin: .zero, size: d.previewCanvas), origin = convert(CGPoint.zero, to: nil)
        for (i, id) in order.enumerated() {
            let transform = p.transform(plane: i)
            outlines[id]?.bounds = canvas
            outlines[id]?.transform = transform
            guard let l = planes.first(where: { $0.id == id })?.layer else { continue }
            l.bounds = canvas
            l.transform = transform
            // Mipmaps: fine lines of a plane seen at an angle shimmered with linear filtering. Not from the views where
            // Core Animation would shrink them far too much (`ExplodeProjection.mipmapsFit`).
            let filter: CALayerContentsFilter = p.mipmapsFit(transform, origin: origin) ? .trilinear : .linear
            if l.minificationFilter != filter { l.minificationFilter = filter }
        }
        CATransaction.commit()
        updateOutlines()
    }

    /// As the canvas's outlines (`ShapeOutlines`: around each layer's own shape, the background's the icon's edge, 4 pt
    /// out, the selection's 6 pt wide in the accent's blue, the hover's 3 pt lighter), on their planes. Unlike the
    /// canvas (Icon Composer's, only while something is hovered) the selection's stays: apart and turned, the planes
    /// are hard to tell otherwise. Drawn whole (the canvas fades the parts under layers above; apart, nothing is over
    /// them). A stroke along the shape's edge grown by gap + width / 2, `width / k` units wide, so turning and zooming
    /// only change the line's width; the grown edge is made again when the scale changes by an eighth of an octave.
    private func updateOutlines() {
        guard let store, let d = shownDocument, let p = shownProjection ?? projection() else { return }
        var selected = Set<UUID>()
        switch store.selection {
        case .layer(let id): selected = [id]
        case .group(let id): selected = Set(d.groups.first { $0.id == id }?.layers.map(\.id) ?? [])
        case .canvas: selected = [ExplodedRenderer.backgroundID]
        case nil: break
        }
        // A System Glass group's plane (its top layer's id) is selected with the group or any of its layers.
        var glassGroup: [UUID: GroupModel] = [:]
        for (gi, g) in d.groups.enumerated() where ExplodedRenderer.isSystemGlass(d, gi) {
            guard let top = g.layers.last(where: \.visible) else { continue }
            glassGroup[top.id] = g
            if g.layers.contains(where: { selected.contains($0.id) }) { selected.insert(top.id) }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let colors = ShapeOutlines.colors()
        let k = max(p.k, 0.01)
        let stepped = pow(2, (log2(k) * 8).rounded() / 8)   // (the grown edge's scale, in steps)
        let hoveredOther = hovered.flatMap { selected.contains($0) ? nil : $0 }
        for (id, outline) in outlines {
            let on = selected.contains(id), hover = hoveredOther == id
            outline.isHidden = !(on || hover) || store.explodeCamera.amount < 0.05
            guard !outline.isHidden else { continue }
            let width = on ? ShapeOutlines.selectionWidth : ShapeOutlines.hoverWidth
            let item: Selection = id == ExplodedRenderer.backgroundID ? .canvas : glassGroup[id].map { .group($0.id) } ?? .layer(id)
            // (On its way out: its shape as it was, the document has it hidden or no more.)
            let from = motion.flatMap { m in m.slots.contains { $0.id == id } ? nil : m.before?.document } ?? d
            outline.path = ShapeOutlines.shared.grownEdge(from, item, by: (ShapeOutlines.gap + width / 2) / stepped)
            outline.lineWidth = width / k
            outline.lineJoin = .round
            outline.fillColor = nil
            outline.strokeColor = on ? colors.selection : colors.hover
            outline.opacity = order.firstIndex(of: id).map { $0 < p.depths.count ? Float(p.fade($0)) : 1 } ?? 1   // (fades with its plane)
        }
        CATransaction.commit()
    }

    private var stage: CGColor {
        guard let store else { return CGColor(gray: 0.4, alpha: 1) }
        switch store.backdropKind {
        case .solid: return store.backdropColor.cgColor
        case .picture: return store.backdrop?.average ?? CGColor(gray: 0.4, alpha: 1)
        }
    }

    // MARK: Rendering

    /// The outlines move with the picture made for their view, not before it: moved at once, they ran ahead of the
    /// layers by a frame. Without a picture (`renderChanges`), or when no frame has come for 100 ms (a new
    /// resolution being prepared), they move at once.
    private var shownProjection: ExplodeProjection?
    private var waitingSince: Double?
    private var stalled = false
    private var syncsWithFrames: Bool { ready && lastFrame.picture != nil && !stalled }

    private func cameraChanged() {
        if syncsWithFrames {
            if waitingSince == nil { waitingSince = CACurrentMediaTime() }
        } else {
            layoutPlanes()
        }
        requestRender(interactive: true)
    }

    /// While the view moves, frames come at the step where the movement began; one sharp frame follows 150 ms after it
    /// stops. (A switch for planes at about a third of the resolution while moving was removed 2026-11-29.)
    private func requestRender(interactive: Bool) {
        guard let store, let motion, let all = projection(), let p = projection(motion.slots.map(\.id)), bounds.width > 1 else { return }
        let backing = window?.backingScaleFactor ?? 2
        // Plane pixels per canvas unit: the screen's, in steps so the measured layers are kept.
        // From the stack apart (not the enter animation's larger flat planes, which would prepare every plane twice),
        // at most one plane pixel per canvas unit times the zoom: preparing a plane costs about its pixel count.
        let apart = fitScale() * 0.7 * (camera?.zoom ?? 1)
        let wanted = min(2, (camera?.zoom ?? 1), apart * backing)
        let target = Self.scaleSteps.first { $0 >= wanted * 0.95 } ?? 2
        // While the view moves the step stays where the movement began: a new step measures every layer again, and no
        // frame comes meanwhile. The step follows once the view has rested a little.
        if !interactive { heldScale = nil } else if heldScale == nil { heldScale = target }
        let scale = interactive ? heldScale ?? target : target
        let s = scale / max(p.k, 0.01)
        let stageRect = stagePicture.map { pic -> CGRect in
            let r = pictureRect() ?? BackdropPicture.fill(CGSize(width: pic.image.width, height: pic.image.height), in: bounds)
            return CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s)
        } ?? .zero
        renderer.schedule(.init(document: motion.document, projection: p.scaled(s),
                                viewport: CGSize(width: (bounds.width * s).rounded(), height: (bounds.height * s).rounded()),
                                scale: scale, stage: stage, stageImage: stagePicture?.ci, stageRect: stageRect,
                                moving: interactive, view: (order, all), iconBackdrop: store.engine.iconBackdrop,
                                display: (p.scaled(backing), CGSize(width: (bounds.width * backing).rounded(), height: (bounds.height * backing).rounded())),
                                measuresRest: (camera?.amount ?? 1) < 1 || !interactive, rest: max(0, 1 - (camera?.amount ?? 1) / 0.3),
                                before: motion.before.flatMap { b in projection(b.slots.map(\.id)).map { (b.document, $0.scaled(backing)) } }, fade: motion.shownFade))
        refine?.cancel()
        refine = nil
        if interactive {
            let work = DispatchWorkItem { [weak self] in self?.requestRender(interactive: false) }
            refine = work
            // A new step waits for a longer rest (a pinch pauses now and then), the same step comes back sharp sooner.
            let still = Self.scaleSteps.first { $0 >= min(2, (camera?.zoom ?? 1), apart * backing) * 0.95 } ?? 2
            DispatchQueue.main.asyncAfter(deadline: .now() + (still == scale ? 0.15 : 0.4), execute: work)
        }
    }

    private var heldScale: Double?   // the step while the view moves (see `requestRender`)

    static let scaleSteps = [0.125, 0.25, 0.375, 0.5, 0.625, 0.75, 0.875, 1, 1.25, 1.5, 1.75, 2]

    private func show(_ frame: ExplodedRenderer.Frame) {
        let syncing = ready && frame.picture != nil && !stalled
        lastFrame = frame
        waitingSince = nil
        if stalled { stalled = false }   // (this frame may be older than where the planes are now: not moved back)
        // (Not to the view of a frame made for another document: it may have fewer planes than this one.)
        else if syncing, let v = frame.view, v.ids == order { layoutPlanes(v.projection) }
        if motion?.waits == true, let d = frame.documentKey, frame.picture == nil || frame.differs != nil { motion?.measured(d, differs: frame.differs ?? true) }
        if motion?.moving == true, frame.differs == nil, frame.documentKey == motion?.document, motion?.before != nil {   // (nothing to come from)
            motion?.finish()
            rebuildPlanes()
            requestRender(interactive: true)
        }
        frames += 1
        store?.explodedFrames += 1
        if SelfTest.arguments.contains("--exploded") {
            store?.explodedTimes.append((CFAbsoluteTimeGetCurrent(), motion?.moving == true && motion?.waits == false))
            store?.explodedLog.append(String(format: "%.3f %.0f/%.0f/%.0f/%.0f lat %.0f", frame.scale, frame.totalMs, frame.prepareMs, frame.composeMs, frame.gpuMs,
                                             (CFAbsoluteTimeGetCurrent() - frame.requestedAt) * 1000))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { if !ready, frame.documentKey == shownDocument { becomeReady() } }
        arrange(frame)
        Self.show(frame.under?.picture ?? frame.picture, mono: frame.under?.mono ?? frame.mono, in: stack)
        over.isHidden = frame.under == nil
        Self.show(frame.under == nil ? nil : frame.picture, mono: frame.mono, in: over)
        over.opacity = Float(frame.fade)
        // Only what changed: setting a surface again still makes Core Animation take the layer in again.
        for (i, plane) in planes.enumerated() { if let s = frame.surfaces[i], (plane.layer.contents as? IOSurface) !== s { plane.layer.contents = s } }
        layoutPlanes(shownProjection)   // (new planes have no place yet)
        CATransaction.commit()
        if let stats = store?.stats {
            stats.renderMs = frame.prepareMs + frame.composeMs
            stats.finalizeMs = frame.totalMs - stats.renderMs
            stats.pixelSize = CGSize(width: frame.scale * (shownDocument?.previewCanvas.width ?? 0), height: frame.scale * (shownDocument?.previewCanvas.height ?? 0))
        }
    }

    /// The first frame of the shown document is up: show the planes and open them.
    private func becomeReady() {
        ready = true
        camera?.preparing = false
        // Once faded in (this fade and SwiftUI's), the canvas's glass layers under the view can go.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.ready, self.window != nil, let store = self.store, store.exploded, !store.leaving else { return }
            store.explodedCovers = true
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = 0.12
        layer?.add(fade, forKey: "appear")
        layer?.opacity = 1
        if waitingToEnter, let c = camera {
            waitingToEnter = false
            animate(to: (c.yaw, c.pitch, 1), duration: 0.6)
        }
    }

    // MARK: Animation

    private func animate(to target: (Double, Double, Double), duration: Double, done: (() -> Void)? = nil) {
        guard let c = camera else { done?(); return }
        animation?.done?()
        animation = ((c.yaw, c.pitch, c.amount), target, CACurrentMediaTime(), duration * Self.slowness, done)
    }
    private static let slowness = SelfTest.value("--slowanim").flatMap(Double.init) ?? 1   // checks: watch a transition slowly
    private var lastTick = 0.0

    @objc private func tick() {
        if let w = waitingSince, CACurrentMediaTime() - w > 0.1 {   // no frame for a while: follow the camera directly
            stalled = true
            waitingSince = nil
        }
        if stalled, let p = projection(), p.k != shownProjection?.k || p.yaw != shownProjection?.yaw || p.pitch != shownProjection?.pitch
            || p.center != shownProjection?.center || p.spacing != shownProjection?.spacing {
            layoutPlanes()
        }
        if !NSEdgeInsetsEqual(safeAreaInsets, lastInsets) {   // the sidebars slide: follow them, as the canvas does
            lastInsets = safeAreaInsets
            layoutPlanes()
            requestRender(interactive: true)
        }
        let now = link?.targetTimestamp ?? CACurrentMediaTime(), step = now - lastTick
        lastTick = now
        if motion?.moving == true, motion?.waits == false {
            motion?.advance(by: step / Self.slowness)
            if motion?.planes.map(\.id) != order { rebuildPlanes() }
            requestRender(interactive: true)
        }
        guard let a = animation, let c = camera else { return }
        let t = min(1, (CACurrentMediaTime() - a.start) / a.duration)
        let e = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2   // ease in-out
        func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * e }
        let onChange = c.onChange
        c.onChange = nil   // one layout and one render request per tick, not three
        if dragStart == nil || !dragged {   // a drag during the animation turns the stack itself
            c.yaw = mix(a.from.0, a.to.0)
            c.pitch = mix(a.from.1, a.to.1)
        }
        c.amount = mix(a.from.2, a.to.2)
        c.onChange = onChange
        cameraChanged()
        if t >= 1 {
            animation = nil
            a.done?()
        }
    }

    // MARK: Mouse

    private func plane(at point: CGPoint) -> UUID? {
        guard let d = shownDocument, let p = projection() else { return nil }
        // By shape, as the canvas (`ShapeOutlines`): a layer's own shape, the background's the icon's.
        let inset = d.previewInset
        for (i, id) in order.enumerated().reversed() where p.fade(i) > 0.5 {
            guard let u = p.unproject(point, plane: i) else { continue }
            if id == ExplodedRenderer.backgroundID {
                if ShapeOutlines.shared.path(d, .canvas)?.contains(u) ?? false { return id }
            } else if let (gi, li) = d.indices(ofLayer: id) {
                // (a System Glass plane is its whole group: any of its shapes)
                let layers = ExplodedRenderer.isSystemGlass(d, gi) ? Array(d.groups[gi].layers.indices.filter { d.groups[gi].layers[$0].visible }) : [li]
                if layers.contains(where: { ShapeOutlines.shared.contains(d, gi, $0, CGPoint(x: u.x - inset, y: u.y - inset)) }) { return id }
            }
        }
        return nil
    }

    override func mouseMoved(with event: NSEvent) {
        let id = plane(at: convert(event.locationInWindow, from: nil))
        if id != hovered { hovered = id; updateOutlines() }
    }

    override func mouseExited(with event: NSEvent) {
        if hovered != nil { hovered = nil; updateOutlines() }
    }

    override func mouseDown(with event: NSEvent) {
        guard let c = camera else { return }
        let p = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2, plane(at: p) == nil { c.onReset?(); return }
        dragStart = (p, c.yaw, c.pitch)
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let c = camera, let s = dragStart else { return }
        let p = convert(event.locationInWindow, from: nil)
        if !dragged, hypot(p.x - s.point.x, p.y - s.point.y) < 3 { return }
        dragged = true
        let onChange = c.onChange
        c.onChange = nil
        c.yaw = min(80, max(-80, s.yaw + (p.x - s.point.x) * 0.4))
        c.pitch = min(70, max(-70, s.pitch - (p.y - s.point.y) * 0.4))
        c.onChange = onChange
        cameraChanged()
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil }
        guard !dragged, let store else { return }
        let id = plane(at: convert(event.locationInWindow, from: nil))
        if id == ExplodedRenderer.backgroundID { store.selection = .canvas }
        else if let id, let d = shownDocument, let (gi, _) = d.indices(ofLayer: id), ExplodedRenderer.isSystemGlass(d, gi) { store.selection = .group(d.groups[gi].id) }
        else if let id { store.selection = .layer(id) }
    }

    override func magnify(with event: NSEvent) {
        guard let c = camera else { return }
        c.zoom = min(4, max(0.25, c.zoom * (1 + event.magnification)))
    }

    override func scrollWheel(with event: NSEvent) {
        guard let c = camera else { return }
        c.pan = CGPoint(x: c.pan.x + event.scrollingDeltaX, y: c.pan.y + event.scrollingDeltaY)
    }
}

struct ExplodedView: NSViewRepresentable {
    let store: Store

    func makeNSView(context: Context) -> ExplodedNSView {
        let view = ExplodedNSView(renderer: store.explodedRenderer)
        view.attach(store)
        return view
    }

    func updateNSView(_ view: ExplodedNSView, context: Context) {}
}

/// The exploded view's controls, under the canvas: spacing between planes and a reset.
struct ExplodeControls: View {
    let camera: ExplodeCamera

    var body: some View {
        HStack(spacing: 10) {
            if camera.preparing {
                ProgressView().controlSize(.small).frame(width: 17)
            } else {
                Image(systemName: "square.3.layers.3d")
                    .foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { camera.spacing }, set: { camera.spacing = $0 }), in: 0...300)
                .frame(width: 160)
                .help("Space between layers")
            Button { camera.onReset?() } label: { Image(systemName: "arrow.counterclockwise") }
                .buttonStyle(.borderless)
                .help("Reset the view")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .glassEffect(.regular, in: .capsule)
    }
}

/// Premultiplied RGBA floats in extended sRGB (the renderer's output space), for per-pixel work on renderer images.
struct FloatPixels {
    let w: Int, h: Int
    var p: [Float]
    init(w: Int, h: Int) { self.w = w; self.h = h; p = [Float](repeating: 0, count: w * h * 4) }
    init(_ image: CGImage) {
        self.init(w: image.width, h: image.height)
        draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    subscript(x: Int, y: Int, c: Int) -> Float { p[(y * w + x) * 4 + c] }
    mutating func set(_ x: Int, _ y: Int, _ r: Float, _ g: Float, _ b: Float, _ a: Float) {
        let i = (y * w + x) * 4
        p[i] = r; p[i + 1] = g; p[i + 2] = b; p[i + 3] = a
    }
    private static let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    /// Draws an image into these pixels (rect in Core Graphics coordinates, y up).
    mutating func draw(_ image: CGImage, in rect: CGRect) {
        let (w, h) = (self.w, self.h)
        p.withUnsafeMutableBytes { b in
            let ctx = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 32, bytesPerRow: w * 16,
                                space: Rasterizer.extendedSRGB, bitmapInfo: Self.info)!
            ctx.draw(image, in: rect)
        }
    }
    func image() -> CGImage {
        var copy = p
        let (w, h) = (self.w, self.h)
        return copy.withUnsafeMutableBytes { b in
            CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 32, bytesPerRow: w * 16,
                      space: Rasterizer.extendedSRGB, bitmapInfo: Self.info)!.makeImage()!
        }
    }
}
