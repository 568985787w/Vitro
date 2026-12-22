import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import GlassRenderer
import SwiftUI

// The exploded view: every visible layer is a plane in 3D, the canvas background the bottom one. A plane's glass is
// the renderer's own: each plane is rendered over what is behind it as the camera sees it (the planes below,
// composited in perspective, then mapped back onto the plane), so its refraction and blur follow the view.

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
    var depths: [Double]     // each plane's depth, the background (0) included; a shadow at its layer's
    var distance: Double     // camera distance, points

    func z(_ i: Int) -> Double { (depths[i] - (depths.last ?? 0) / 2) * spacing }

    /// Homogeneous view coordinates (X, Y, W) of a canvas point on plane i.
    func homogeneous(_ u: Double, _ v: Double, plane i: Int) -> (x: Double, y: Double, w: Double) {
        var x = (u - canvas.width / 2) * k, y = (v - canvas.height / 2) * k, z = z(i)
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

    /// The same for a plane at any depth (in steps, as `depths`).
    func transform(depth: Double) -> CATransform3D {
        var p = self
        p.depths = [depth] + depths   // (the stack's middle stays: it is taken from the last depth)
        return p.transform(plane: 0)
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

/// Renders the planes' textures off the main thread. Requests coalesce: only the newest waiting one runs.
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
        var backdropDetail = 1.0            // what live planes see behind them is composited at this fraction of their resolution
        var parallel = false                // moving: live planes at once, over the last frame's live planes
        var baked = false                   // moving: live planes whose response was measured replay it (`Baked`) instead of rendering
        var view: ExplodeProjection?        // the same projection in view points (the view lays the planes out with the frame)
        var iconBackdrop: IconBackdrop?     // what the canvas has behind the icon (Clear and Tinted are drawn over it)
        var residual = false                // make the residual plane if this document has none yet (see `updateResidual`)
        var requestedAt = CFAbsoluteTimeGetCurrent()
    }

    /// One plane: the background, a layer, or a layer's shadow.
    struct Slot: Equatable {
        let id: UUID
        let depth: Double
        let group: Int, layer: Int     // -1 for the background
        let shadow: Bool
    }

    /// The planes of a document, bottom to top: the background, then each visible layer of a visible group, with its
    /// group's shadow (if it has one) just under it on the same sheet: the same depth, drawn first (the view draws its
    /// planes in order). A third of a step under it, the shadow showed as a sheet of its own, which turned the stack
    /// into twice as many planes as layers (Maps: 28).
    static func layout(of d: SceneDocument) -> [Slot] {
        var out = [Slot(id: backgroundID, depth: 0, group: -1, layer: -1, shadow: false)]
        for (n, p) in planes(of: d).enumerated() {
            let g = d.groups[p.group], id = g.layers[p.layer].id
            if g.shadow != .off, g.shadowOpacity > 0, !isSystemGlass(d, p.group) {
                var u = id.uuid
                u.15 ^= 0x5a
                out.append(Slot(id: UUID(uuid: u), depth: Double(n + 1), group: p.group, layer: p.layer, shadow: true))
            }
            out.append(Slot(id: id, depth: Double(n + 1), group: p.group, layer: p.layer, shadow: false))
        }
        return out
    }

    struct Frame {
        var ids: [UUID] = []          // the slots' ids, bottom to top
        var slots: [Int] = []         // each image's slot in the layout (its depth); slots that drew nothing are left out
        var images: [CIImage] = []    // the planes as Core Image recipes (compositing, headless pictures)
        var surfaces: [IOSurface?] = []   // the same, rendered (what the view shows)
        var masks: [IOSurface?] = []      // live planes: their surface is the whole render, shown through this mask
        var parallel = false              // live planes rendered at once (moving)
        var documentKey: SceneDocument?   // the document it was made for
        var scale = 1.0
        var renderMs = 0.0, totalMs = 0.0, maskMs = 0.0, behindMs = 0.0, cutMs = 0.0
        var dynamic = 0               // planes rendered for this view (the others are the same from every view)
        var replayed = 0              // of those, replayed from their measured response
        var blended = false           // Clear/Tinted: the planes above the plate are full-bleed images for clearIconBlendMode
        var blendFilter = ExplodedRenderer.iconBlend(.clear)   // …or, in Tinted Dark, screenBlendMode
        var lensed = Set<UUID>()      // of those, refracting layers' planes bent for this view: laid over the planes below
        var view: ExplodeProjection?  // the view the frame was made for, in view points
        var requestedAt = 0.0
        /// Default and Dark: what turns the planes laid flat into the canvas's render, laid over the stack while it is
        /// (nearly) flat (see `updateResidual`). nil when there is none for this document.
        var residual: (image: CIImage, surface: IOSurface?)?
    }

    /// The planes of a document, bottom to top: (group, layer) indices of every visible layer of a visible group, but
    /// the layers its group covers (`covered`).
    static func planes(of d: SceneDocument) -> [(group: Int, layer: Int)] {
        let hidden = covered(d)
        var out: [(Int, Int)] = []
        for (gi, g) in d.groups.enumerated() where g.visible {
            if isSystemGlass(d, gi) {   // one glass: one plane, under its top layer's id
                if let li = g.layers.lastIndex(where: \.visible) { out.append((gi, li)) }
                continue
            }
            for (li, l) in g.layers.enumerated() where l.visible && !hidden.contains(l.id) { out.append((gi, li)) }
        }
        return out
    }

    /// A scene's System Glass group (SystemGlass.swift): one glass of all its shapes, the system's, drawn off screen over
    /// what is behind it from the camera for every view (`systemGlassPlane`, `systemGlass(_:over:scale:)`), as the
    /// renderer's glass is. Its plane is the whole group (its shapes meet as on the canvas), with no shadow sheet (the
    /// glass casts its own).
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

    /// Planes whose blend is not linear in what is behind (Darken, Lighten, Overlay, Soft Light, Hard Light), on layers
    /// without glass. Every other plane is C + K·behind, read from renders over black and over white; for these that
    /// says nothing: Soft Light white over black stays black and over white stays white, so a Soft Light grid (Vitro's
    /// own icon) came out as no plane at all. Such a plane is baked instead: what the layer makes of what lies under it
    /// as the icon lies flat, cut to the layer's shape (`bakedDocuments`). The same from every view.
    static let nonlinearBlends: Set<BlendMode> = [.darken, .lighten, .overlay, .softLight, .hardLight]
    /// The compositing filter the system's icon layer blends an icon's content with (ICRIconRenderingLayer, read off the
    /// live icon's layers): `clearIconBlendMode` for an encoded image, in Clear and Tinted light and dark, but Tinted Dark,
    /// whose image is the tinted colour itself, which it screens onto what is behind.
    static func iconBlend(_ a: Appearance) -> String { a == .tintedDark ? "screenBlendMode" : "clearIconBlendMode" }
    static func baked(_ one: SceneDocument) -> Bool {
        guard !one.appearance.isMono, let g = one.groups.first, let l = g.layers.last, !l.glass else { return false }
        return nonlinearBlends.contains(g.blendMode) || (g.layers.count > 1 && nonlinearBlends.contains(l.blendMode))
    }
    /// For a baked plane: the document as far as the layer (every group under its own, and in its group the layers up to
    /// it), with and without it.
    static func bakedDocuments(_ original: SceneDocument, group gi: Int, layer id: UUID) -> (below: SceneDocument, with: SceneDocument)? {
        guard let li = original.groups[gi].layers.firstIndex(where: { $0.id == id }) else { return nil }
        var with = original
        with.groups = Array(original.groups[0...gi])
        with.groups[gi].layers = Array(original.groups[gi].layers[0...li])
        var below = with
        below.groups[gi].layers.removeLast()
        return (below, with)
    }

    /// The planes that add light: layers without glass in a Plus Lighter group (Instruments' glows, 113 of 1277 icons
    /// use Plus Lighter). Plus Lighter adds the group to what is behind it (capped at white), which no plane of the
    /// form C + K·behind can be: over white it caps, and such a plane looked opaque to the test (`isStill`), so every
    /// one was rendered for every view (Instruments: 13 of 14 planes, about 10 fps), and drawn as a pale opaque sheet
    /// instead of light over what is behind it. Such a plane is its own light, the same from every view (its render
    /// over black), added by the view (Core Animation's `plusL`) and by every composite here to what is behind it from
    /// the camera. Layers with glass keep the test (their glass may bend what is behind). Not Clear or Tinted, whose
    /// planes the system blends its own way.
    static func additive(_ d: SceneDocument) -> Set<UUID> {
        guard !d.appearance.isMono else { return [] }
        var out = Set<UUID>()
        for g in d.groups where g.visible && g.blendMode == .plusLighter {
            for l in g.layers where l.visible && !l.glass { out.insert(l.id) }
        }
        return out
    }

    /// The layout's slots (indices) of those planes.
    static func additiveSlots(_ d: SceneDocument) -> Set<Int> {
        let ids = additive(d)
        guard !ids.isEmpty else { return [] }
        return Set(layout(of: d).enumerated().filter { !$0.element.shadow && ids.contains($0.element.id) }.map(\.offset))
    }

    /// A plane laid over what is under it: source over, or added (capped at white) for a plane that adds light.
    static func lay(_ image: CIImage, over base: CIImage, adding: Bool) -> CIImage {
        guard adding, let k = addKernel else { return image.composited(over: base) }
        return k.apply(extent: image.extent.union(base.extent), arguments: [image, base]) ?? image.composited(over: base)
    }

    /// Light added, as Core Animation's `plusL` adds it over an opaque backdrop: the colours summed and capped at white,
    /// on premultiplied values. (CIAdditionCompositing then CIColorClamp unpremultiplied first: with the alphas summed
    /// to 2, white ticks over the dark icon came out grey, 0.55.) The alpha is source-over's, so it never passes 1. A
    /// colour kernel (premultiplied samples), so Core Image runs it in the same pass as the planes' placing and the
    /// composites around it (a general kernel with two samplers was a pass of its own for each plane: Instruments
    /// turned at 22 fps, not 48).
    private static let addKernel: CIColorKernel? = {
        let source = """
        #include <metal_stdlib>
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        [[stitchable]] float4 vitroAddLight(coreimage::sample_t s, coreimage::sample_t d) {
            float alpha = d.a + s.a * (1.0 - d.a);
            return float4(min(s.rgb + d.rgb, float3(alpha)), alpha);
        }
        """
        do {
            let k = try CIKernel.kernels(withMetalString: source).first { $0.name == "vitroAddLight" }
            if k as? CIColorKernel == nil { print("add kernel: not a colour kernel (\(String(describing: k)))") }
            return k as? CIColorKernel
        } catch {
            print("add kernel: \(error)")
            return nil
        }
    }()

    /// The document with only one layer, in its group, without the group's shadow (it would fall on the plane
    /// below, which is rendered apart).
    static func plane(_ d: SceneDocument, group gi: Int, layer li: Int, blendsBehind: Bool = false, keepsTranslucency: Bool = false,
                      keepsShadow: Bool = false) -> SceneDocument {
        if isSystemGlass(d, gi) {
            var one = d
            one.groups = [d.groups[gi]]
            return one
        }
        var one = d
        var g = d.groups[gi]
        g.layers = [g.layers[li]]
        if !keepsShadow { g.shadowOpacity = 0 }
        // A layer's blend mode blends with the layers under it in its group, which on a plane of its own are gone (a
        // Multiply layer over its group's glass came out pale). Where it lies on those layers (`blendsBehind`), the
        // plane's group takes it instead: the layer then blends with everything behind the plane, which, flat, starts
        // with those layers. (Where nothing of its group is under it, the blend does nothing in Icon Composer either.)
        if blendsBehind, g.blendMode == .normal, g.layers[0].blendMode != .normal {
            g.blendMode = g.layers[0].blendMode
            g.layers[0].blendMode = .normal
        }
        if keepsTranslucency, g.translucencyOn, g.translucency > 0 {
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

    init() { warmRelight() }

    /// Each layer plane's kind as last decided (headless checks): the same from every view, and the test's error.
    func planeKinds() -> [UUID: (still: Bool, error: Float)] { still.mapValues { ($0.still, $0.error) } }

    private let queue = DispatchQueue(label: "glass.explode", qos: .userInteractive)
    private let lock = NSLock()
    private var pending: Request?      // guarded by lock
    private var running = false        // guarded by lock
    // Compositing in the encoded (gamma) space, as Core Animation blends the plane layers (measured: half-alpha white
    // over 50 % grey shows 191, not the 204 of blending in linear light). In linear light the composite behind glass,
    // and the checks' pictures, were not what the view shows (Default Maps flat 0.0109; 0.0058 encoded).
    private static let working: [CIContextOption: Any] = [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedSRGB)!]
    private let ci = CIContext(options: working.merging([.cacheIntermediates: false]) { $1 })
    // Replayed planes: intermediates kept, so the planes below (the same surfaces from frame to frame) are not
    // taken in again for every frame.
    private let replayCI = CIContext(options: working.merging([.cacheIntermediates: true]) { $1 })
    var onFrame: ((Frame) -> Void)?    // main thread

    // Render queue only. One engine per plane and scale, so each keeps its layer's bitmap between frames.
    private let backgroundEngine = RenderEngine()
    private let classifyEngine = RenderEngine()      // small renders deciding whether a plane depends on the view
    private let residualEngine = RenderEngine()      // the canvas's render of the scene (what the residual plane makes of the flat stack)
    private var residual: (key: SceneDocument, scale: Double, image: CIImage?, surface: IOSurface?)?
    private var engines: [UUID: [(scale: Double, engine: RenderEngine)]] = [:]
    private var backgrounds: [Cached] = []          // the background plane, for the two scales in use
    private var prepared: [UUID: [Prepared]] = [:]  // each plane, for the two scales in use
    private var still: [UUID: (key: SceneDocument, still: Bool, error: Float, lit: Bool)] = [:]   // whether a plane depends on what is behind it, and on the light
    private var fixed: [String: CGImage] = [:]      // black, white and test backdrops
    // Held while a backdrop or pattern is looked up and made, so planes measured in parallel wait for one image instead
    // of each making its own: every copy handed to the renderer stays (AirBuild's view held 90 patterns, 12 needed).
    private let fixedMaking = NSLock()
    private var lastLive: [UUID: CIImage] = [:]     // each live plane as the last frame left it
    private var blendLayers: (key: SceneDocument, ids: Set<UUID>)?   // see `blendsBehind`
    private var bakes: [UUID: [(key: SceneDocument, scale: Double, bake: Baked?)]] = [:]   // live planes' measured response (nil: it did not fit)
    static let bakeLimit: Float = Float(LaunchEnvironment.values["VITRO_BAKELIMIT"] ?? "") ?? 0.05   // the most a replay may differ from the renderer over the test pattern, where the plane shows
    private var emptyKey: (key: SceneDocument, scale: Double, e0: FloatPixels, e1: FloatPixels)?
    private var emptyRaw: (e0: CIImage, e1: CIImage)?   // the same, raw on the GPU (relighting)   // the scene without layers over black and white

    private struct Cached { var key: SceneDocument; var scale: Double; var image: CIImage; var surface: IOSurface? }

    /// What a plane needs before any frame: where it is (mask), and if it does not depend on what is behind it,
    /// its texture, which then serves every view.
    private struct Prepared {
        var key: SceneDocument
        var scale: Double
        var mask: CIImage          // alpha: the layer's coverage, or what it draws around it, inside the icon shape
        var maskSurface: IOSurface?
        var texture: CIImage?      // view-independent planes only
        var surface: IOSurface?
        var shadow: CIImage?       // the group's shadow without the layer (the same from every view)
        var shadowSurface: IOSurface?
    }

    /// The document without its light: what a plane's mask, its kind (still or live) and its glass's offsets depend on.
    /// A turn of the light keeps them and renders only what the light changes.
    static func geometry(_ d: SceneDocument) -> SceneDocument {
        var g = d
        g.lightAngle = 0
        g.lightIntensity = 1
        return g
    }

    private static func remember(_ c: Cached, in list: inout [Cached]) {
        list.removeAll { $0.scale == c.scale }
        list.insert(c, at: 0)
        if list.count > 2 { list.removeLast() }
    }

    /// The icon steps a plane renders with: the composited icon path without the rim (which the background plane
    /// carries). Clear and Tinted draw their own plate with 0x1, which would put a plate on every plane.
    private static func planeSteps(_ d: SceneDocument) -> Int { d.appearance.isMono ? 0x800 : 0x801 }

    func schedule(_ request: Request) {
        lock.lock()
        pending = request
        let start = !running
        running = true
        lock.unlock()
        if start { queue.async { self.drain() } }
    }

    /// The view gone a while (Store's `releaseExplodedPlanes`): drops what this renderer made for its frames (each
    /// plane's mask, texture and shadow surfaces, the background planes, the bakes, the residual plane, Clear and
    /// Tinted's stack) and keeps what it handed the system's renderer (the planes' engines with their layer bitmaps,
    /// the test backdrops), which stays in memory whatever happens here: made again, each would be one more copy (a
    /// new renderer each visit used to pile them up). The next visit prepares its planes again, as the first did. On
    /// the render queue, after any frame in progress; skipped when another frame was asked for meanwhile.
    func releasePlanes(done: (() -> Void)? = nil) {
        queue.async { [self] in
            lock.lock(); let busy = running || pending != nil; lock.unlock()
            if !busy {
                prepared = [:]
                backgrounds = []
                bakes = [:]
                residual = nil
                lastLive = [:]
                emptyKey = nil
                emptyRaw = nil
                monoStack = nil
                monoOpacity = nil
                lastPlate = nil
                ci.clearCaches()
                replayCI.clearCaches()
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
                let frame = render(request, surfaces: true)
                DispatchQueue.main.async { self.onFrame?(frame) }
                return true
            }
            if !more { return }
        }
    }

    /// Renders one request on the calling thread (the render queue, or a headless check).
    func render(_ r: Request, surfaces: Bool) -> Frame {
        let t0 = CFAbsoluteTimeGetCurrent()
        let d = r.document
        let slots = Self.layout(of: d)
        let size = CGSize(width: (d.previewCanvas.width * r.scale).rounded(), height: (d.previewCanvas.height * r.scale).rounded())
        var frame = Frame(scale: r.scale, requestedAt: r.requestedAt)
        frame.documentKey = d
        frame.view = r.view
        if d.appearance.isMono { return renderMono(r, frame: frame, slots: slots, size: size, t0: t0) }

        // The bottom plane: the canvas background (an icon's fill, cut to the icon shape with its rim).
        var bottom = d
        bottom.groups = []
        if !backgrounds.contains(where: { $0.key == bottom && $0.scale == r.scale }) {
            backgroundEngine.iconSteps = 0x807
            if let image = backgroundEngine.render(bottom, scale: r.scale, cached: true).image,
               let made = materialize(CIImage(cgImage: image), size: size, surface: true) {
                Self.remember(Cached(key: bottom, scale: r.scale, image: made.image, surface: made.surface), in: &backgrounds)
            }
        }
        guard let background = backgrounds.first(where: { $0.key == bottom && $0.scale == r.scale }) else { return frame }
        frame.ids.append(Self.backgroundID)
        frame.slots.append(0)
        frame.images.append(background.image)
        frame.surfaces.append(background.surface)
        frame.masks.append(nil)

        var t = CFAbsoluteTimeGetCurrent()
        func lap(_ total: inout Double) { let now = CFAbsoluteTimeGetCurrent(); total += (now - t) * 1000; t = now }

        // Every plane prepared first (in order: it fills the caches), and those that look the same from every view placed.
        struct Live { let one: SceneDocument; let key: SceneDocument; let layerID: UUID; let engine: RenderEngine; let mask: CIImage; let maskSurface: IOSurface? }
        struct Entry { let slot: Int; let id: UUID; var image: CIImage?; var surface: IOSurface?; var mask: IOSurface?; var live: Live? }
        // Each layer's plane: from the cache, relit (the same plane under another light), or made; those to make, at
        // once (each layer has its own engine).
        struct Job { let id: UUID; let gi: Int; let li: Int; let one: SceneDocument; let key: SceneDocument; let engine: RenderEngine; var prep: Prepared? }
        var jobs: [Job] = []
        let blended = blendsBehind(d)
        for (n, slot) in slots.enumerated() where n > 0 {
            let layer = d.groups[slot.group].layers[slot.layer]
            guard !jobs.contains(where: { $0.id == layer.id }) else { continue }
            // Kept for every resolution step used (at most the 12 steps): an engine let go of leaks its layer bitmaps,
            // which the renderer still holds, and zooming back and forth across three steps made new ones each time.
            var list = engines[layer.id] ?? []
            let engine = list.first { $0.scale == r.scale }?.engine ?? RenderEngine()
            list.removeAll { $0.scale == r.scale }
            list.insert((r.scale, engine), at: 0)
            engines[layer.id] = list
            engine.iconSteps = Self.planeSteps(d)
            let one = Self.plane(d, group: slot.group, layer: slot.layer, blendsBehind: blended.contains(layer.id))
            // A baked plane depends on everything under it too: that is its key. A System Glass plane's mask does not
            // depend on the light.
            let key = Self.isSystemGlass(d, slot.group) ? Self.geometry(one)
                : Self.baked(one) ? (Self.bakedDocuments(d, group: slot.group, layer: layer.id)?.with ?? one) : Self.prepareKey(one, original: d, group: slot.group)
            jobs.append(Job(id: layer.id, gi: slot.group, li: slot.layer, one: one, key: key, engine: engine,
                            prep: prepared[layer.id]?.first { $0.key == key && $0.scale == r.scale }))
        }
        for i in jobs.indices where jobs[i].prep == nil && Self.isSystemGlass(jobs[i].one, 0) {
            jobs[i].prep = systemGlassPlane(jobs[i].one, key: jobs[i].key, scale: r.scale, size: size)
            if let p = jobs[i].prep {
                var list = prepared[jobs[i].id] ?? []
                list.removeAll { $0.scale == r.scale }
                list.insert(p, at: 0)
                prepared[jobs[i].id] = Array(list.prefix(2))
            }
        }
        let toMake = jobs.indices.filter { jobs[$0].prep == nil && !Self.isSystemGlass(jobs[$0].one, 0) }
        if !toMake.isEmpty {
            let w = Int(size.width), h = Int(size.height)
            var kinds: [Bool] = []
            var lit: [Bool] = []
            let adding = Self.additive(d)
            for i in toMake {   // (small renders on one engine)
                kinds.append(adding.contains(jobs[i].id) ? isStill(jobs[i].one, id: jobs[i].id, additive: true) : isStill(jobs[i].one, id: jobs[i].id))
                lit.append(still[jobs[i].id]?.lit ?? true)
            }
            var empty = d
            empty.groups = []
            // (The scene without layers is the plate and the icon's cut, which the light does not touch: kept when only
            // the light turns.)
            if emptyKey.map({ Self.geometry($0.key) != Self.geometry(empty) || $0.scale != r.scale }) ?? true {
                let e = jobs[toMake[0]].engine
                guard let e0 = Self.render(e, empty, scale: r.scale, over: backdrop("black", w, h)),
                      let e1 = Self.render(e, empty, scale: r.scale, over: backdrop("white", w, h)) else { return frame }
                emptyKey = (empty, r.scale, e0, e1)
                emptyRaw = Self.rawSurface(e0).flatMap { a in Self.rawSurface(e1).map { b in
                    (CIImage(ioSurface: a, options: [.colorSpace: NSNull()]), CIImage(ioSurface: b, options: [.colorSpace: NSNull()])) } }
            }
            let raw = emptyRaw
            let e = (emptyKey!.e0, emptyKey!.e1)
            let previous = toMake.map { i in prepared[jobs[i].id]?.first { Self.geometry($0.key) == Self.geometry(jobs[i].key) && $0.scale == r.scale } }
            if !kinds.allSatisfy({ !$0 }) || previous.contains(where: { $0 == nil }) { _ = backdrop("pattern", w, h) }
            // Moving, measured glass the light changes is relit at the same time (it needs no plane made: a live plane
            // under another light keeps its mask).
            var relights: [(k: Int, bake: Baked)] = []
            if r.baked, Self.bakedKernel != nil {
                for (k, i) in toMake.enumerated() where !kinds[k] && lit[k] && previous[k] != nil {
                    let job = jobs[i]
                    if let before = bakes[job.id]?.first(where: { Self.geometry($0.key) == Self.geometry(job.key) && $0.scale == r.scale && $0.key != job.key }),
                       let b = before.bake { relights.append((k, b)) }
                }
            }
            var made = [Prepared?](repeating: nil, count: toMake.count)
            var relit = [Baked?](repeating: nil, count: relights.count)
            let snapshot = jobs
            made.withUnsafeMutableBufferPointer { out in
            relit.withUnsafeMutableBufferPointer { lo in
                DispatchQueue.concurrentPerform(iterations: toMake.count + relights.count) { n in
                    if n < toMake.count {
                        let job = snapshot[toMake[n]]
                        if kinds[n], lit[n], !adding.contains(job.id), !Self.baked(job.one), let before = previous[n], let raw,   // (relit on the GPU as C + K·behind)
                           let relit = relightStill(before, job.one, key: job.key, original: d, group: job.gi, empty: raw, scale: r.scale, size: size, engine: job.engine) {
                            out[n] = relit
                            return
                        }
                        out[n] = makePlane(job.one, key: job.key, original: d, group: job.gi, still: kinds[n], lit: lit[n], previous: previous[n],
                                           empty: e, scale: r.scale, size: size, engine: job.engine, adding: adding.contains(job.id))
                    } else {
                        let t = relights[n - toMake.count], job = snapshot[toMake[t.k]]
                        lo[n - toMake.count] = relight(t.bake, job.one, key: job.key, scale: r.scale, size: size, engine: job.engine)
                    }
                }
            }
            }
            for (t, b) in zip(relights, relit) {
                let job = jobs[toMake[t.k]]
                var list = bakes[job.id] ?? []
                list.removeAll { $0.scale == r.scale }
                list.insert((job.key, r.scale, b), at: 0)
                bakes[job.id] = Array(list.prefix(2))
            }
            for (k, i) in toMake.enumerated() {
                jobs[i].prep = made[k]
                guard let p = made[k] else { continue }
                var list = prepared[jobs[i].id] ?? []
                list.removeAll { $0.scale == r.scale }
                list.insert(p, at: 0)
                prepared[jobs[i].id] = Array(list.prefix(2))
            }
        }
        var entries: [Entry] = []
        for (n, slot) in slots.enumerated() where n > 0 {
            let layer = d.groups[slot.group].layers[slot.layer]
            guard let job = jobs.first(where: { $0.id == layer.id }), let prep = job.prep else { continue }
            if slot.shadow {   // shadows are the same from every view
                if let texture = prep.shadow { entries.append(Entry(slot: n, id: slot.id, image: texture, surface: prep.shadowSurface)) }
            } else if let texture = prep.texture {
                entries.append(Entry(slot: n, id: slot.id, image: texture, surface: prep.surface))
            } else {
                entries.append(Entry(slot: n, id: slot.id, live: Live(one: job.one, key: prep.key, layerID: layer.id, engine: job.engine, mask: prep.mask, maskSurface: prep.maskSurface)))
            }
        }
        // Moving: live planes measured once (in parallel, each with its own engine), to be replayed.
        func knownBake(_ l: Live) -> (found: Bool, bake: Baked?) {
            if Self.isSystemGlass(l.one, 0) { return (true, nil) }   // (its blur is no displacement: always drawn)
            guard let hit = bakes[l.layerID]?.first(where: { $0.key == l.key && $0.scale == r.scale }) else { return (false, nil) }
            return (true, hit.bake)
        }
        if r.baked, Self.bakedKernel != nil {
            let missing = entries.compactMap { e -> Live? in
                guard let l = e.live, !knownBake(l).found else { return nil }
                return l
            }
            // The same glass under another light: what it shows of the backdrop (offsets, blur) stays.
            let relit = missing.map { l in bakes[l.layerID]?.first { Self.geometry($0.key) == Self.geometry(l.key) && $0.scale == r.scale } }
            let litNow = missing.map { still[$0.layerID]?.lit ?? true }
            if !missing.isEmpty {
                _ = backdrop("soft", Int(size.width), Int(size.height))
                var made = [Baked?](repeating: nil, count: missing.count)
                made.withUnsafeMutableBufferPointer { out in
                    DispatchQueue.concurrentPerform(iterations: missing.count) { n in
                        let l = missing[n]
                        if let before = relit[n] {
                            if litNow[n] { out[n] = before.bake.flatMap { relight($0, l.one, key: l.key, scale: r.scale, size: size, engine: l.engine) } }
                            else { out[n] = before.bake.map { var b = $0; b.key = l.key; return b } }
                        } else {
                            out[n] = bake(l.one, key: l.key, mask: l.mask, scale: r.scale, size: size, engine: l.engine)
                        }
                    }
                }
                for (l, b) in zip(missing, made) {
                    var list = bakes[l.layerID] ?? []
                    list.removeAll { $0.scale == r.scale }
                    list.insert((l.key, r.scale, b.flatMap { $0.error <= Self.bakeLimit && $0.farShare <= 0.005 ? $0 : nil }), at: 0)
                    bakes[l.layerID] = Array(list.prefix(2))
                }
            }
        }
        lap(&frame.maskMs)

        // A live plane: rendered over what is behind it from the camera, mapped onto it. The view shows the render
        // through the plane's mask (a Core Animation mask); planes above see it cut by the same mask.
        func render(_ e: Entry, below: [Entry], timing: inout (behind: Double, render: Double, cut: Double)) -> Entry {
            var out = e
            guard let live = e.live else { return out }
            var under = Frame()
            under.images = [background.image]
            under.slots = [0]
            for b in below { if let image = b.image { under.images.append(image); under.slots.append(b.slot) } }
            var c = CFAbsoluteTimeGetCurrent()
            guard let backdrop = behind(under, under: e.slot, r, size: size, into: live.engine.backdropCanvas) else { return out }
            timing.behind += (CFAbsoluteTimeGetCurrent() - c) * 1000; c = CFAbsoluteTimeGetCurrent()
            let lit: CGImage?
            if Self.isSystemGlass(live.one, 0) {
                lit = Self.systemGlass(live.one, over: backdrop, scale: r.scale, size: size)
            } else {
                live.engine.backgroundOverride = backdrop
                lit = live.engine.render(live.one, scale: r.scale, cached: true).image
                live.engine.backgroundOverride = nil
            }
            timing.render += (CFAbsoluteTimeGetCurrent() - c) * 1000; c = CFAbsoluteTimeGetCurrent()
            // Copied now (one memcpy into an IOSurface): Core Image reads lazily, and a later render may reuse the
            // renderer's memory.
            guard let lit else { return out }
            // Copied now (one memcpy into an IOSurface, which both the view and Core Image take): Core Image reads
            // lazily, and a later render may reuse the renderer's memory. Images other than half floats go through
            // Core Image.
            guard let surface = RenderEngine.surface(lit) ?? materialize(CIImage(cgImage: lit), size: size, surface: true)?.surface else { return out }
            out.surface = surface
            let pixels = CIImage(ioSurface: surface, options: [.colorSpace: Rasterizer.extendedSRGB])
            out.mask = live.maskSurface
            out.image = pixels.applyingFilter("CIBlendWithAlphaMask", parameters: [
                kCIInputBackgroundImageKey: CIImage(color: .clear), kCIInputMaskImageKey: live.mask])
                .cropped(to: live.mask.extent)   // (an endless image placed in perspective drew nothing)
            timing.cut += (CFAbsoluteTimeGetCurrent() - c) * 1000
            return out
        }
        let allLive = entries.indices.filter { entries[$0].live != nil }
        let bakedIndices = r.baked ? allLive.filter { knownBake(entries[$0].live!).bake != nil } : []
        let liveIndices = allLive.filter { !bakedIndices.contains($0) }   // drawn by the renderer
        var timing = (behind: 0.0, render: 0.0, cut: 0.0)
        // Moving, live planes render at once, each seeing the live planes below it as the last frame left them (where
        // they are is this frame's; only what their glass shows is a frame old). Still, one after another, exact.
        let lastKnown = allLive.allSatisfy { lastLive[entries[$0].id] != nil }
        let lastLive = self.lastLive
        // The renderer's planes, from a copy of the planes: at once over the last frame's live planes (moving), or one
        // after another (replayed planes below them as the last frame left them: they are drawn after).
        func renderPlanes(_ base: [Entry]) -> (planes: [Entry], timing: (behind: Double, render: Double, cut: Double), parallel: Bool) {
            var planes = base
            var timing = (behind: 0.0, render: 0.0, cut: 0.0)
            if r.parallel, liveIndices.count > 1, lastKnown {
                var seen = base
                for i in allLive { seen[i].image = lastLive[base[i].id] }
                var results = [Entry?](repeating: nil, count: liveIndices.count)
                var timings = [(behind: Double, render: Double, cut: Double)](repeating: (0, 0, 0), count: liveIndices.count)
                results.withUnsafeMutableBufferPointer { out in
                    timings.withUnsafeMutableBufferPointer { tm in
                        DispatchQueue.concurrentPerform(iterations: liveIndices.count) { k in
                            let i = liveIndices[k]
                            out[k] = render(base[i], below: Array(seen[..<i]), timing: &tm[k])
                        }
                    }
                }
                for (k, i) in liveIndices.enumerated() { if let e = results[k] { planes[i] = e } }
                timing = timings.reduce((0, 0, 0)) { ($0.0 + $1.0, $0.1 + $1.1, $0.2 + $1.2) }
                return (planes, timing, true)
            }
            for i in liveIndices {
                var below = Array(planes[..<i])
                for b in bakedIndices where b < i { below[b].image = lastLive[base[b].id] }
                planes[i] = render(planes[i], below: below, timing: &timing)
            }
            return (planes, timing, false)
        }
        // Moving with planes of both kinds: the renderer's at the same time as the replays, which see the renderer's
        // planes as the last frame left them (as planes rendered at once see each other).
        let overlap = r.parallel && lastKnown && !bakedIndices.isEmpty && !liveIndices.isEmpty
        var rendered: (planes: [Entry], timing: (behind: Double, render: Double, cut: Double), parallel: Bool)?
        let group = DispatchGroup()
        if overlap {
            let base = entries
            DispatchQueue.global(qos: .userInteractive).async(group: group) { rendered = renderPlanes(base) }
            for i in liveIndices { entries[i].image = lastLive[entries[i].id] }
        } else if !liveIndices.isEmpty {
            rendered = renderPlanes(entries)
            for i in liveIndices { entries[i] = rendered!.planes[i] }
        }
        // Replayed planes, one after another over this frame's planes below (cheap: no renderer, nothing read back).
        var pendingTasks: [CIRenderTask] = []
        for i in bakedIndices {
            guard let live = entries[i].live, let b = knownBake(live).bake else { continue }
            var under = Frame()
            under.images = [background.image]
            under.slots = [0]
            for e in entries[..<i] { if let image = e.image { under.images.append(image); under.slots.append(e.slot) } }
            let c = CFAbsoluteTimeGetCurrent()
            // At the plane's full resolution (the replay costs about the same either way; at half, fine lines seen
            // through glass shimmered while turning).
            guard let back = behindImage(under, under: entries[i].slot, r, size: size, detail: 1),
                  let image = replay(b, over: back, size: size) else { continue }
            // Started, not waited for: the next plane's render reads this surface on the same queue, after it.
            guard let (surface, task) = startSurface(image, size: size) else { continue }
            pendingTasks.append(task)
            entries[i].surface = surface
            entries[i].mask = live.maskSurface
            entries[i].image = CIImage(ioSurface: surface, options: [.colorSpace: Rasterizer.extendedSRGB])
                .applyingFilter("CIBlendWithAlphaMask", parameters: [kCIInputBackgroundImageKey: CIImage(color: .clear), kCIInputMaskImageKey: live.mask])
                .cropped(to: live.mask.extent)
            timing.render += (CFAbsoluteTimeGetCurrent() - c) * 1000
        }
        group.wait()
        if overlap, let rendered { for i in liveIndices { entries[i] = rendered.planes[i] } }
        if let rendered {
            timing = (timing.behind + rendered.timing.behind, timing.render + rendered.timing.render, timing.cut + rendered.timing.cut)
            frame.parallel = rendered.parallel || overlap
        }
        for t in pendingTasks { _ = try? t.waitUntilCompleted() }
        frame.replayed = bakedIndices.count
        for i in allLive { self.lastLive[entries[i].id] = entries[i].image }
        frame.behindMs = timing.behind
        if LaunchEnvironment.values["VITRO_EXPLODEMEM"] != nil {   // what the view keeps, per frame
            func mb(_ s: IOSurface?) -> Double { s.map { Double($0.allocationSize) / 1048576 } ?? 0 }
            var m = 0.0, t = 0.0, sh = 0.0, n = 0, scales = Set<Double>()
            for list in prepared.values { for p in list { m += mb(p.maskSurface); t += mb(p.surface); sh += mb(p.shadowSurface); n += 1; scales.insert(p.scale) } }
            var bk = 0.0, nb = 0
            for list in bakes.values { for b in list { if let b = b.bake { bk += b.surfaces.reduce(0) { $0 + mb($1) }; nb += 1 } } }
            let ne = engines.values.reduce(0) { $0 + $1.count }
            print(String(format: "MEM scale %.3f prepared %d (scales %@): mask %.0f texture %.0f shadow %.0f MB; bakes %d %.0f MB; engines %d; fixed %d",
                         r.scale, n, scales.sorted().map { String($0) }.joined(separator: ","), m, t, sh, nb, bk, ne, fixed.count))
        }
        frame.renderMs = timing.render
        frame.cutMs = timing.cut
        frame.dynamic = allLive.count

        for e in entries {
            guard let image = e.image else { continue }
            frame.ids.append(e.id)
            frame.slots.append(e.slot)
            frame.images.append(image)
            frame.surfaces.append(e.surface)
            frame.masks.append(e.mask)
        }
        if r.residual { updateResidual(r, frame: frame, size: size) }
        if let res = residual, res.key == d, let image = res.image { frame.residual = (image, res.surface) }
        // Planes that left the document keep nothing.
        let live = Set(slots.dropFirst().map { d.groups[$0.group].layers[$0.layer].id })
        prepared = prepared.filter { live.contains($0.key) }
        engines = engines.filter { live.contains($0.key) }
        bakes = bakes.filter { live.contains($0.key) }
        let ids = Set(slots.map(\.id))
        self.lastLive = self.lastLive.filter { ids.contains($0.key) }
        still = still.filter { live.contains($0.key) }
        frame.totalMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        return frame
    }

    /// The residual plane (Default and Dark): what the canvas's render adds to the planes laid flat. Flat, the planes
    /// leave out what the renderer draws over the whole icon: the rim's highlight lay on the bottom plane, under the
    /// layers that reach the edge (Maps: none along the top, where the canvas has it over the green and blue), and the
    /// view showed the canvas again at once when it closed, so the rim came back in a jump (entering, the view fades
    /// in over the canvas, and it went gently). Laid over the stack, fading out as it opens, it makes the flat stack
    /// the canvas's render (Maps 1.63 levels off on average, 52 at most, without it), so entering and leaving join the
    /// canvas without a jump. One per document: made from a frame that is flat and exact (the first one, entering),
    /// or else from one more pass of the planes laid flat, only when the view asks (while it opens or closes, or once
    /// it rests: dragging an inspector slider with the stack open renders no more than before).
    private func updateResidual(_ r: Request, frame: Frame, size: CGSize) {
        let d = r.document
        if let res = residual, res.key == d, res.scale == r.scale { return }
        let p = r.projection
        var planes = (images: frame.images, slots: frame.slots)
        if !(p.yaw == 0 && p.pitch == 0 && p.spacing == 0 && !r.parallel && !r.baked) {
            // The planes laid flat, those with glass rendered over what is under them flat, one after another (exact).
            var q = r
            q.projection = ExplodeProjection(canvas: d.previewCanvas, k: r.scale, center: CGPoint(x: size.width / 2, y: size.height / 2),
                                             yaw: 0, pitch: 0, spacing: 0, depths: p.depths, distance: 1e9)
            q.viewport = size
            q.parallel = false; q.baked = false; q.residual = false
            q.stageImage = nil; q.backdropDetail = 1; q.view = nil
            let kept = lastLive   // (what the view's next moving frame sees under its glass)
            let again = render(q, surfaces: false)
            planes = (again.images, again.slots)
            lastLive = kept
        }
        var flat = CIImage.empty()
        let adding = Self.additiveSlots(d)
        for (image, j) in zip(planes.images, planes.slots) where !image.extent.isEmpty { flat = Self.lay(image, over: flat, adding: adding.contains(j)) }
        let rect = CGRect(origin: .zero, size: size)
        residual = (d, r.scale, nil, nil)
        guard let before = ci.createCGImage(flat.cropped(to: rect), from: rect, format: .RGBAh, colorSpace: Rasterizer.extendedSRGB),
              let target = canvasPicture(d, scale: r.scale),
              target.width == Int(size.width), target.height == Int(size.height) else { return }
        let below = FloatPixels(before)
        var canvas = FloatPixels(target)
        // Along the icon's outline the stack's soft edge covers about as much as the canvas's, or a little more (the
        // plate's and a layer's soft edges over each other). A plane laid over a pixel only part covered cannot change
        // its colour without covering more of it, nor take coverage away: there it came out opaque in a darkened colour,
        // a dark line around the icon. Those pixels stay as the stack has them. So do those less than 3 levels off (the
        // renderer's gradients come out a level or so apart, all over the icon): flat they do not show, but brightening
        // a channel near its top takes an opaque pixel, and while the stack opens such pixels lay over the planes as
        // speckles. What is left is the rim and what really differs.
        canvas.p.withUnsafeMutableBufferPointer { c in
            below.p.withUnsafeBufferPointer { b in
                DispatchQueue.concurrentPerform(iterations: below.h) { y in
                    for x in 0..<below.w {
                        let j = (y * below.w + x) * 4
                        let soft = b[j + 3] < 0.999 && c[j + 3] < b[j + 3] + 0.002
                        let close = max(abs(c[j] - b[j]), abs(c[j + 1] - b[j + 1]), abs(c[j + 2] - b[j + 2]), abs(c[j + 3] - b[j + 3])) < 3 / 255
                        if soft || close { for k in 0..<4 { c[j + k] = b[j + k] } }
                    }
                }
            }
        }
        let change = Self.change(from: below, to: canvas)
        let drawn = Self.drawn(change)
        guard !drawn.isEmpty, let made = materialize(CIImage(cgImage: change.image()), size: size, surface: true) else { return }
        residual = (d, r.scale, made.image.cropped(to: drawn), made.surface)
    }

    /// What the canvas shows of `d`: the render, with a scene's System Glass groups drawn in as an export has them (the
    /// scene's parts one over another, `SceneDocument.stackParts`).
    private func canvasPicture(_ d: SceneDocument, scale: Double) -> CGImage? {
        let stack = d.stackParts(all: true)
        guard !stack.isEmpty else { return residualEngine.render(d, scale: scale, cached: true).image }
        return residualEngine.renderStack(stack, scale: scale, cached: false).image
    }

    /// A fixed backdrop (black, white, a colour pattern) of a size, made once.
    private func backdrop(_ name: String, _ w: Int, _ h: Int) -> CGImage {
        fixedMaking.lock(); defer { fixedMaking.unlock() }
        let key = "\(name)|\(w)x\(h)"
        lock.lock(); let known = fixed[key]; lock.unlock()
        if let known { return known }
        var px = FloatPixels(w: w, h: h)
        for y in 0..<h { for x in 0..<w {
            switch name {
            case "black": px.set(x, y, 0, 0, 0, 1)
            case "white": px.set(x, y, 1, 1, 1, 1)
            case "grey": px.set(x, y, 0.5, 0.5, 0.5, 1)
            case "soft":   // broader colour waves, about as fine as what glass shows behind it (the check of a baked plane)
                let f = 512 / Float(w)
                px.set(x, y, 0.5 + 0.4 * sin(Float(x) * 0.11 * f), 0.5 + 0.4 * sin(Float(y) * 0.13 * f), 0.5 + 0.4 * sin(Float(x + y) * 0.07 * f), 1)
            case "fine":   // the same three times as fine: blurred glass shows it smoothed (the baked plane's blur check)
                let f = 3 * 512 / Float(w)
                px.set(x, y, 0.5 + 0.4 * sin(Float(x) * 0.11 * f), 0.5 + 0.4 * sin(Float(y) * 0.13 * f), 0.5 + 0.4 * sin(Float(x + y) * 0.07 * f), 1)
            default: px.set(x, y, 0.5 + 0.4 * sin(Float(x) * 0.57), 0.5 + 0.4 * sin(Float(y) * 0.49), 0.5 + 0.4 * sin(Float(x + y) * 0.37), 1)
            }
        } }
        let image = Self.halfFloat(px.image())
        lock.lock(); fixed[key] = image; lock.unlock()
        return image
    }

    /// A test backdrop as half floats, half the float image's memory. The renderer keeps every image it is handed for
    /// good (live allocations: the float backdrops were about 1.2 GB of a turning AirBuild view), and half floats come
    /// out the same to the pixel in every exploded view checked (8-bit did not: the bakes' ramps lost precision).
    static func halfFloat(_ image: CGImage) -> CGImage {
        if LaunchEnvironment.values["VITRO_FLOATBACKDROPS"] != nil { return image }   // comparison
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 16, bytesPerRow: 0, space: Rasterizer.extendedSRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        else { return image }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage() ?? image
    }

    private static func render(_ engine: RenderEngine, _ doc: SceneDocument, scale: Double, over b: CGImage) -> FloatPixels? {
        engine.backgroundOverride = b
        defer { engine.backgroundOverride = nil }
        return engine.render(doc, scale: scale, cached: true).image.map(FloatPixels.init)
    }

    /// Whether a plane is the same from every view, decided once per plane (small renders, its own engine). Per
    /// pixel the renderer gives out = C + K·behind for such a plane, with the icon path's own treatment of the
    /// whole picture (out = a·picture + b near the icon's edge: the scene without layers over black gives b, over
    /// white a + b). So the plane over black (C) and white (K) predicts it over a fine colour pattern, given the
    /// renderer's own take on the pattern; where that fails something is bent or blurred, and the plane is live.
    private func isStill(_ one: SceneDocument, id: UUID, additive: Bool = false) -> Bool {
        if let known = still[id], Self.geometry(known.key) == Self.geometry(one) { return known.still }
        if additive {   // its own light, the same from every view (see `additive`); only whether the light changes it is asked
            let scale = 0.25
            let w = Int((one.previewCanvas.width * scale).rounded()), h = Int((one.previewCanvas.height * scale).rounded())
            let e = classifyEngine
            e.iconSteps = Self.planeSteps(one)
            var turned = one
            turned.lightAngle += 2
            turned.lightIntensity = one.lightIntensity > 0.5 ? one.lightIntensity * 0.5 : 1
            let black = backdrop("black", w, h)
            var lit = true
            if let c0 = Self.render(e, one, scale: scale, over: black), let t0 = Self.render(e, turned, scale: scale, over: black), c0.w == t0.w, c0.h == t0.h {
                var most: Float = 0
                for j in 0..<(c0.w * c0.h * 4) { most = max(most, abs(t0.p[j] - c0.p[j])) }
                lit = most > 0.002
            }
            still[id] = (one, true, 0, lit)
            if LaunchEnvironment.values["VITRO_EXPLODELOG"] != nil {
                print("plane \(one.groups[0].layers[0].name): adds light (Plus Lighter, no glass)\n   \(one.groups[0].layers[0].name): \(lit ? "lit" : "not lit")")
            }
            return true
        }
        defer { if LaunchEnvironment.values["VITRO_EXPLODELOG"] != nil, let k = still[id] { print("   \(one.groups[0].layers[0].name): \(k.lit ? "lit" : "not lit")") } }
        let scale = 0.25
        let w = Int((one.previewCanvas.width * scale).rounded()), h = Int((one.previewCanvas.height * scale).rounded())
        let e = classifyEngine
        e.iconSteps = Self.planeSteps(one)
        let black = backdrop("black", w, h), white = backdrop("white", w, h), pattern = backdrop("pattern", w, h)
        var empty = one
        empty.groups = []
        guard let c0 = Self.render(e, one, scale: scale, over: black), let c1 = Self.render(e, one, scale: scale, over: white),
              let actual = Self.render(e, one, scale: scale, over: pattern), let e0 = Self.render(e, empty, scale: scale, over: black),
              let e1 = Self.render(e, empty, scale: scale, over: white), let passed = Self.render(e, empty, scale: scale, over: pattern),
              c0.w == w, c0.h == h else { return false }
        var err: Float = 0, spread: Float = 0, n = 0
        for i in 0..<(w * h) {
            let j = i * 4
            guard c0.p[j + 3] > 0.99 else { continue }   // inside the icon shape
            var changes = false
            for c in 0..<3 where abs(c0.p[j + c] - e0.p[j + c]) > 0.003 || abs(c1.p[j + c] - e1.p[j + c]) > 0.003 { changes = true }
            guard changes else { continue }   // only where the layer changes the picture
            var k = (Float(0), Float(0), Float(0))
            for c in 0..<3 {
                let a = max(e1.p[j + c] - e0.p[j + c], 0.05)
                let kc = (c1.p[j + c] - c0.p[j + c]) / a
                if c == 0 { k.0 = kc } else if c == 1 { k.1 = kc } else { k.2 = kc }
                let behind = (passed.p[j + c] - e0.p[j + c]) / a
                err += abs(c0.p[j + c] + (c1.p[j + c] - c0.p[j + c]) * behind - actual.p[j + c])
            }
            spread += abs(k.0 - k.1) + abs(k.1 - k.2)
            n += 1
        }
        let mean = n > 0 ? err / Float(n * 3) : 0, sp = n > 0 ? spread / Float(n * 2) : 0
        let result = mean < 0.004 && sp < 0.01
        // Whether the light changes the plane at all (its highlights): one without any keeps its texture when the light
        // turns (most of Maps' planes; a turn of the light remade every one of them).
        var turned = one
        turned.lightAngle += 2
        turned.lightIntensity = one.lightIntensity > 0.5 ? one.lightIntensity * 0.5 : 1
        var lit = true
        if let t0 = Self.render(e, turned, scale: scale, over: black), let t1 = Self.render(e, turned, scale: scale, over: white), t0.w == w, t0.h == h {
            var most: Float = 0
            for j in 0..<(w * h * 4) { most = max(most, abs(t0.p[j] - c0.p[j]), abs(t1.p[j] - c1.p[j])) }
            lit = most > 0.002
        }
        still[id] = (one, result, mean, lit)
        if LaunchEnvironment.values["VITRO_EXPLODELOG"] != nil {
            print(String(format: "plane %@: %@ (prediction error %.4f, channel spread %.4f, %d px)", one.groups[0].layers[0].name, result ? "still" : "live", mean, sp, n))
        }
        return result
    }

    /// A plane's mask, and if it is the same from every view its texture; its group's shadow without the layer.
    /// Renders the plane over black and over white (C and K as in `isStill`); a live plane also over the colour
    /// pattern, which shows where clear glass bends or blurs.
    /// The plane with its group's shadow settings: a change to the shadow prepares it again.
    private static func prepareKey(_ one: SceneDocument, original: SceneDocument, group gi: Int) -> SceneDocument {
        var key = one
        key.groups[0].shadow = original.groups[gi].shadow
        key.groups[0].shadowOpacity = original.groups[gi].shadowOpacity
        return key
    }

    /// Makes a plane (see `Prepared`); thread-safe, the caller keeps it. With `previous`, the same plane under another
    /// light: its mask and kind stay, a live plane needs nothing rendered, a still one its texture and shadow again.
    private func makePlane(_ one: SceneDocument, key: SceneDocument, original: SceneDocument, group gi: Int, still: Bool, lit: Bool, previous: Prepared?,
                           empty e: (e0: FloatPixels, e1: FloatPixels), scale: Double, size: CGSize, engine: RenderEngine, adding: Bool = false) -> Prepared? {
        if var kept = previous, !still || !lit {
            kept.key = key
            return kept
        }
        let w = Int(size.width), h = Int(size.height)
        let black = backdrop("black", w, h), white = backdrop("white", w, h)
        func render(_ doc: SceneDocument, over b: CGImage) -> FloatPixels? { Self.render(engine, doc, scale: scale, over: b) }
        guard let c0 = render(one, over: black), let c1 = render(one, over: white), c0.w == w, c0.h == h, c1.w == w, c1.h == h else { return nil }
        let bakes = still && Self.baked(one)
        let cover = previous == nil || bakes ? Self.coverage(one, scale: scale, size: size) : nil
        // A baked plane (`baked`): the icon as far as this layer, flat; laid at the layer's coverage over the planes below
        // (which show the same icon without it), it is what the layer does to them.
        var flatWith: FloatPixels?
        if bakes, let docs = Self.bakedDocuments(original, group: gi, layer: one.groups[0].layers[one.groups[0].layers.count - 1].id) {
            // Without a picture behind it: given one (the black and white the planes are read over), the renderer leaves
            // out the icon's plate, and a Hard Light grid over Swiftcord's orange fill came out black.
            flatWith = engine.render(docs.with, scale: scale, cached: true).image.map(FloatPixels.init)
        }
        // Relit, the mask is the one made before (the shadow is cut by it too).
        let keptMask = previous.flatMap { p in p.maskSurface.flatMap { self.image(of: $0, format: .RGBAf) }.map(FloatPixels.init) }
        let e0 = e.e0, e1 = e.e1
        var empty = one
        empty.groups = []
        var shaded = one   // with the group's shadow, for the shadow plane
        shaded.groups[0].shadowOpacity = original.groups[gi].shadowOpacity
        // (A Plus Lighter group casts no shadow: ictool's Instruments comes out the same to the pixel with its shadow
        // off. Measured over white, where it caps, its shadow plane took the glow's colour and darkened what was behind.)
        let hasShadow = original.groups[gi].shadow != .off && original.groups[gi].shadowOpacity > 0 && !adding
        let s1 = hasShadow ? render(shaded, over: white) : nil, s0 = s1 != nil ? c0 : nil   // a shadow over black is black
        var actual: FloatPixels?, passed: FloatPixels?
        if !still, previous == nil {
            let pattern = backdrop("pattern", w, h)
            actual = render(one, over: pattern)
            passed = render(empty, over: pattern)
        }

        // Mask: inside the icon shape, wherever the plane changes the picture (over black, white or the pattern), or
        // its drawn part (1 − K), or its artwork (an SVG's own opacity can be low where the glass still is), the most.
        // (Relit, the mask made before is kept: no new one, only each pixel's value, which the shadow is cut by.)
        var mask = FloatPixels(w: previous == nil ? w : 0, h: previous == nil ? h : 0)
        var texture = FloatPixels(w: still ? w : 0, h: still ? h : 0)
        var shadow = FloatPixels(w: s0 != nil ? w : 0, h: s0 != nil ? h : 0)
        let rows = 16
        mask.p.withUnsafeMutableBufferPointer { mp in
        texture.p.withUnsafeMutableBufferPointer { tbuf in
        shadow.p.withUnsafeMutableBufferPointer { sbuf in
        let mbase = previous == nil ? mp.baseAddress : nil
        let tp = still ? tbuf.baseAddress : nil, sp = s0 != nil ? sbuf.baseAddress : nil
        DispatchQueue.concurrentPerform(iterations: (h + rows - 1) / rows) { chunk in
            for y in (chunk * rows)..<min(h, chunk * rows + rows) { for x in 0..<w {
                let j = (y * w + x) * 4
                let a = c0.p[j + 3]
                guard a > 0.001 else { continue }
                var k: Float = 0
                for c in 0..<3 { k += (c1.p[j + c] - c0.p[j + c]) / max(e1.p[j + c] - e0.p[j + c], 0.05 * a) }
                let drawn = min(1, max(0, 1 - k / 3))
                var changed: Float = 0
                for c in 0..<3 {
                    changed = max(changed, abs(c0.p[j + c] - e0.p[j + c]), abs(c1.p[j + c] - e1.p[j + c]))
                    if let actual, let passed { changed = max(changed, abs(actual.p[j + c] - passed.p[j + c])) }
                }
                let m = keptMask.map { $0.p[j + 3] } ?? a * max(drawn, min(1, (cover?.p[j + 3] ?? 0) * 4), min(1, max(0, (changed - 0.004) / 0.03)))
                if let mbase { mbase[j] = m; mbase[j + 1] = m; mbase[j + 2] = m; mbase[j + 3] = m }
                // Over the planes below (which carry b already): colour c0 − K·b, coverage 1 − K. A plane that adds
                // light: what it adds over black (c0 − b), its alpha the most of that (added too, it only caps).
                if let tp, let fw = flatWith, fw.w == w, fw.h == h {
                    let cv = min(1, max(0, cover?.p[j + 3] ?? 0))
                    for c in 0..<3 { tp[j + c] = fw.p[j + c] * cv }
                    tp[j + 3] = fw.p[j + 3] * cv
                    if let mbase { mbase[j] = fw.p[j + 3] * cv; mbase[j + 1] = mbase[j]; mbase[j + 2] = mbase[j]; mbase[j + 3] = mbase[j] }
                } else if let tp, adding {
                    var most: Float = 0
                    for c in 0..<3 { let v = max(0, c0.p[j + c] - e0.p[j + c]); tp[j + c] = v; most = max(most, v) }
                    tp[j + 3] = min(1, most)
                } else if let tp {
                    let kb = 1 - drawn
                    for c in 0..<3 { tp[j + c] = c0.p[j + c] - kb * e0.p[j + c] }
                    tp[j + 3] = a * drawn
                }
                // The shadow: what the shaded render darkens, without the layer itself.
                if let sp, let s0, let s1 {
                    var ks: Float = 0
                    for c in 0..<3 { ks += (s1.p[j + c] - s0.p[j + c]) / max(e1.p[j + c] - e0.p[j + c], 0.05 * a) }
                    ks = min(1, max(0, ks / 3))
                    let keep = 1 - m / max(a, 0.001)
                    for c in 0..<3 { sp[j + c] = (s0.p[j + c] - ks * e0.p[j + c]) * keep }
                    sp[j + 3] = a * (1 - ks) * keep
                }
            } }
        }
        }
        }
        }
        // Kept on the GPU (IOSurfaces of half floats): a CGImage of floats was uploaded again for every frame.
        let t = still ? materialize(CIImage(cgImage: texture.image()), size: size, surface: true) : nil
        let sh = s0 != nil ? materialize(CIImage(cgImage: shadow.image()), size: size, surface: true) : nil
        let m: (image: CIImage, surface: IOSurface?)
        if let previous { m = (previous.mask, previous.maskSurface) } else {
            guard let made = materialize(CIImage(cgImage: mask.image()), size: size, surface: true) else { return nil }
            m = (made.image.cropped(to: Self.drawn(mask)), made.surface)
        }
        // Each cut to what it draws: compositing reads every plane below a live one for every frame.
        return Prepared(key: key, scale: scale, mask: m.image, maskSurface: m.surface,
                        texture: t.map { $0.image.cropped(to: Self.drawn(texture)) }, surface: t?.surface,
                        shadow: sh.map { $0.image.cropped(to: Self.drawn(shadow)) }, shadowSurface: sh?.surface)
    }

    // MARK: System Glass

    /// The System Glass group in `one` drawn over `b` (the plane's picture of what is behind it, `scale` pixels per scene
    /// unit), as an export draws it (`SystemGlassExport.glassPiece`: the system's layers, off screen). Those layers and
    /// the values are the main thread's: from the render queue, the render waits for it there. `size`: the plane's
    /// pixels; `b` may have fewer (moving, what is behind is composited at half detail) and is stretched over it, as
    /// the renderer stretches its background (the glass was placed for the full size over the half one, outside it,
    /// and vanished while turning).
    /// `origin`: where `b` lies on the canvas (pixels at `scale`), when it is a part of it (`RenderEngine.region`).
    static func systemGlass(_ one: SceneDocument, over b: CGImage, scale: Double, size: CGSize? = nil, origin: CGPoint = .zero) -> CGImage? {
        let size = size ?? CGSize(width: b.width, height: b.height)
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
        var base = CIImage(cgImage: b)
        if b.width != Int(size.width) || b.height != Int(size.height) {
            base = base.samplingLinear().transformed(by: CGAffineTransform(scaleX: size.width / CGFloat(b.width), y: size.height / CGFloat(b.height)))
        }
        let full = CGRect(origin: .zero, size: size)
        // The picture's pixels, read once for the helper's backdrop and the patch (a renderer's image copies them all).
        let same = b.width == Int(size.width) && b.height == Int(size.height)
        let data = same && sim != nil && VideoFrames.surface(of: b) == nil && GlassPixels.isCanvasFormat(b) && (GlassPixels.filling || GlassPixels.patching) ? GlassPixels.pixels(b) : nil
        let simResult = sim?.drawOrPatch(over: b, data: data, size: size, patchDirect: same && GlassPixels.patching)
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
        // An opaque piece over a picture of the same size: its pixels, converted (GlassPixels).
        if GlassPixels.patching, same, let patched = GlassPixels.patch(b, data: data, with: piece.image, at: piece.rect) { return patched }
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

    /// A System Glass plane: always drawn for the view (live), shown where the glass changes anything over black, white
    /// or the colour pattern (its face, rim, highlights, shadow, and what it bends or blurs), a little wider; elsewhere it
    /// is what is behind it anyway.
    private func systemGlassPlane(_ one: SceneDocument, key: SceneDocument, scale: Double, size: CGSize) -> Prepared? {
        let w = Int(size.width), h = Int(size.height)
        var mask = FloatPixels(w: w, h: h)
        for name in ["black", "white", "pattern"] {
            let b = backdrop(name, w, h)
            guard let out = Self.systemGlass(one, over: b, scale: scale) else { return nil }
            let o = FloatPixels(out), base = FloatPixels(b)
            guard o.w == w, o.h == h, base.w == w, base.h == h else { return nil }
            mask.p.withUnsafeMutableBufferPointer { m in
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    for x in 0..<w {
                        let j = (y * w + x) * 4
                        var changed: Float = 0
                        for c in 0..<3 { changed = max(changed, abs(o.p[j + c] - base.p[j + c])) }
                        let v = max(m[j + 3], min(1, max(0, (changed - 0.004) / 0.03)))
                        m[j] = v; m[j + 1] = v; m[j + 2] = v; m[j + 3] = v
                    }
                }
            }
        }
        let rect = CGRect(origin: .zero, size: size)
        let drawn = Self.drawn(mask)
        guard !drawn.isEmpty else { return nil }
        let wider = CIImage(cgImage: mask.image()).applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: 2]).cropped(to: rect)
        guard let made = materialize(wider, size: size, surface: true) else { return nil }
        if LaunchEnvironment.values["VITRO_EXPLODELOG"] != nil {
            print(String(format: "plane %@: System Glass, shown in %.0f × %.0f of %d × %d", one.groups[0].name, drawn.width, drawn.height, w, h))
        }
        return Prepared(key: key, scale: scale, mask: made.image.cropped(to: drawn.insetBy(dx: -3, dy: -3).intersection(rect)), maskSurface: made.surface,
                        texture: nil, surface: nil, shadow: nil, shadowSurface: nil)
    }

    // MARK: Clear and Tinted

    /// Clear and Tinted recolour everything in the scene, a background the renderer is given too (measured: a colour
    /// ramp comes back nearly flat grey in Clear, dark purple in Tinted Dark), so a plane cannot be rendered over what is
    /// behind it as in Default. The system does not need that: ICRIconLayer draws an icon's content as the renderer's
    /// full-bleed image (channel-encoded, black where it leaves what is behind as it is) and Core Animation blends it
    /// onto whatever is behind with its `clearIconBlendMode` (the compositing filter it gives its content layer), the
    /// same for Clear and Tinted, light and dark, but Tinted Dark: there the image is the tinted colour itself and the
    /// filter `screenBlendMode` (`iconBlend`; with the encoded blend the planes came out grey). So each layer's plane is its full-bleed image, rendered alone as a
    /// Default plane is, and the view gives the plane layer that compositing filter: the window server blends it onto
    /// the stage, the plate and the planes below as they lie from this view, every frame, without rendering. (Measured:
    /// the system's glass in these appearances does not refract what is behind it, only blends; inside an icon it
    /// refracts the layers below, which here are planes of their own.) The plate is the system's glass plate over what
    /// the camera sees behind it (`livePlate`), drawn for every view.
    ///
    /// Headless (no backdrop: no window server to blend), the earlier way: the icon rendered with its layers turned on
    /// one at a time, a plane being what its layer changes (the least opaque colour that, over the render before, gives
    /// the render after).
    private var monoStack: (key: SceneDocument, scale: Double, backdrop: IconBackdrop?, plate: SceneDocument, background: (CIImage, IOSurface?)?, planes: [UUID: (CIImage, IOSurface?)])?
    /// Refracting and blurring layers' planes (see `lensPlane`): the plane's document and where its layer is (coverage, 0–1).
    private var monoLens: [UUID: (one: SceneDocument, coverage: CIImage, engine: RenderEngine, below: ReusedBitmap)] = [:]
    private let monoEngine = RenderEngine()    // the plate (and the headless way)
    /// The layers' full-bleed images, all at once: an engine per layer (it keeps that layer's bitmaps), and one for the
    /// veil alone. (Three engines taking turns: Image Playground's light turned at 14 fps, against 23.)
    private var bleedEngines: [UUID: RenderEngine] = [:]
    private func bleedEngine(_ id: UUID) -> RenderEngine {
        let e = bleedEngines[id] ?? RenderEngine()
        e.fullBleed = true
        e.iconSteps = Self.bleedSteps
        bleedEngines[id] = e
        return e
    }
    /// The icon steps of a full-bleed image: the plate step (0x1) on, without the plate's rim (the bottom plane's). The
    /// step draws no plate here, but without it glass edges are encoded with white light over their dark edges, and the
    /// planes lost every dark outline (even a single layer's; `--clearedgecheck`), and in Tinted Dark a blur came out far
    /// too bright. Only Tinted Dark's image gets the plate's light with it, where nothing opaque lies (`ground`).
    static var bleedSteps: Int { leavesPlateStepOut ? 0x800 : 0x801 }
    static var leavesPlateStepOut = false   // --clearedgecheck only: the planes as they were without it
    /// What a layer's full-bleed image is rendered over: nothing, but in Tinted Dark black, which keeps the plate's light
    /// out of it (the bottom plane has it; every plane would add it again). Its outermost pixels, where the black cannot
    /// reach (see `whiteVeil`), are cut off the planes (`inset`).
    private func ground(_ a: Appearance, _ size: CGSize) -> CGImage? { a == .tintedDark ? veil(0, size) : nil }
    private static func inset(_ image: CIImage, _ a: Appearance, _ size: CGSize) -> CIImage {
        a == .tintedDark ? image.cropped(to: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)) : image
    }
    /// Clear/Tinted: each layer plane's opacity (1 − K), with the document as it was without its light angle and what the
    /// renderer made of the white veil alone. How much of what is below a layer lets through does not change with the
    /// light, so turning it renders each layer once (alone) instead of twice (alone and over the veil).
    private var monoOpacity: (unlit: SceneDocument, veilAlone: CGImage?, opacity: [UUID: CIImage])?
    /// The colour a full veil comes out as in this appearance (raw), read off `veilAlone`: the lens kernels' `veil`.
    private var veilColour = CIVector(x: 0.851, y: 0, z: 0)
    private func measureVeil(_ veilAlone: CGImage?) {
        guard let veilAlone else { return }
        let image = CIImage(cgImage: veilAlone, options: [.colorSpace: NSNull()])
        var px = [Float](repeating: 0, count: 4)
        ci.render(image, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: veilAlone.width / 2, y: veilAlone.height / 2, width: 1, height: 1),
                  format: .RGBAf, colorSpace: nil)
        if px[0] + px[1] + px[2] > 0.05 { veilColour = CIVector(x: CGFloat(px[0]), y: CGFloat(px[1]), z: CGFloat(px[2])) }
    }
    private var lastPlate: (CIImage, IOSurface?)?

    private func renderMono(_ r: Request, frame: Frame, slots: [Slot], size: CGSize, t0: Double) -> Frame {
        var frame = frame
        let d = r.document
        let blends = r.iconBackdrop != nil && GRRenderer.liveProblem() == nil
        if monoStack?.key != d || monoStack?.scale != r.scale || monoStack?.backdrop != r.iconBackdrop {
            let t = CFAbsoluteTimeGetCurrent()
            let layers = slots.filter { !$0.shadow && $0.group >= 0 }
            var planes: [UUID: (CIImage, IOSurface?)] = [:]
            monoEngine.backgroundOverride = nil
            monoEngine.iconSteps = 0x807
            func surfaced(_ image: CGImage) -> (CIImage, IOSurface?)? {
                if let surface = RenderEngine.surface(image) { return (CIImage(ioSurface: surface, options: [.colorSpace: Rasterizer.extendedSRGB]), surface) }
                return materialize(CIImage(cgImage: image), size: size, surface: true).map { ($0.image, $0.surface) }
            }
            if blends {
                // The plate: the icon with nothing on it (layers left out: a layer at opacity 0 still has its rim drawn).
                var bare = d
                bare.groups = []
                let blended = blendsBehind(d)
                var unlit = d
                unlit.lightAngle = 0
                // Only the light changed: the planes' opacities and the refracting layers' coverage stay.
                let lightOnly = monoOpacity?.unlit == unlit && monoStack?.scale == r.scale && monoStack?.backdrop == r.iconBackdrop
                let kept = lightOnly ? monoOpacity : nil
                let veil = whiteVeil(size), ground = ground(d.appearance, size)
                // What the renderer makes of a white veil (a grey layer) alone, to read each layer's K against.
                var veilAlone = kept?.veilAlone
                if kept == nil {
                    // Under a clear glass layer: in Tinted Dark a veil in a scene without glass comes out in another tint
                    // (0.702 blue for 0.678), against which every plane read 3 % opaque where it was empty, and Maps'
                    // 14 planes darkened its roads.
                    let e = bleedEngine(Self.backgroundID)
                    var empty = bare
                    if let first = layers.first {
                        var g = d.groups[first.group], clear = LayerModel(name: "clear", kind: .shape, x: 0, y: 0)
                        clear.id = RenderEngine.invisibleLayerID
                        clear.fill = Fill(kind: .solid, color: RGBA(r: 0, g: 0, b: 0, a: 0))
                        clear.radius = 0
                        clear.width = d.canvasWidth
                        clear.height = d.canvasHeight
                        g.layers = [clear]
                        g.opacity = 1
                        g.blendMode = .normal
                        g.blurOn = false
                        g.refractionOn = false
                        g.translucencyOn = false
                        empty.groups = [g]
                    }
                    e.backgroundOverride = veil
                    veilAlone = e.render(empty, scale: r.scale, cached: true).image
                    e.backgroundOverride = nil
                }
                measureVeil(veilAlone)
                let firstLayer = layers.first?.id
                let lensBefore = monoLens
                let shape = iconShape(d, scale: r.scale, size: size).map { Self.inset($0, d.appearance, size) }
                typealias Lens = (one: SceneDocument, coverage: CIImage, engine: RenderEngine, below: ReusedBitmap)
                var made = [(plane: (CIImage, IOSurface?)?, opacity: CIImage?, lens: Lens?)](repeating: (nil, nil, nil), count: layers.count)
                bleedEngines = bleedEngines.filter { id, _ in id == Self.backgroundID || layers.contains { $0.id == id } }
                let engines = layers.map { bleedEngine($0.id) }
                made.withUnsafeMutableBufferPointer { out in
                    // In a pool each: what the renders leave autoreleased on these threads otherwise piled up while the
                    // light turned (gigabytes of surfaces in seconds).
                    DispatchQueue.concurrentPerform(iterations: layers.count) { k in autoreleasepool {
                        let s = layers[k], e = engines[k]
                        let layer = d.groups[s.group].layers[s.layer]
                        // The group's shadow stays on its layers' planes: in Clear it is part of the encoded image (the
                        // darkening channel), and without it the layers came out paler than flat, without their dark edges.
                        let one = Self.plane(d, group: s.group, layer: s.layer, blendsBehind: blended.contains(layer.id), keepsTranslucency: true, keepsShadow: true)
                        e.backgroundOverride = ground
                        defer { e.backgroundOverride = nil }
                        guard let image = e.render(one, scale: r.scale, cached: true).image,
                              image.width == Int(size.width), image.height == Int(size.height) else { return }
                        // Over a white veil too: how much of what is below the layer lets through (K). The plane is its
                        // veil C at opacity 1 − K, which the view lays over the planes below: C + K·below, as the renderer
                        // combines a layer with those under it in the icon, near enough (Icon-Composer: 0.061 off where
                        // the larger value was 0.078, and the layer above hides the outline of the one below as flat).
                        var opacity = kept?.opacity[s.id]
                        if opacity == nil {
                            e.backgroundOverride = veil
                            let overVeil = e.render(one, scale: r.scale, cached: true).image
                            e.backgroundOverride = ground
                            opacity = self.opacity(image, overVeil, veilAlone, size: size)
                        }
                        let plane = opacity.flatMap { withOpacity(image, $0, size: size, shape: shape) } ?? cut(image, to: shape, size: size) ?? surfaced(image)
                        var lens: Lens?
                        let bends = Self.refracts(d, group: s.group)
                        if bends || Self.blurs(d, group: s.group), layer.glass, s.id != firstLayer {
                            if kept != nil {
                                if let before = lensBefore[s.id] { lens = (one, before.coverage, before.engine, before.below) }
                            } else if let coverage = coverage(one, engine: e, scale: r.scale, size: size, shape: shape),
                                      bends || blurShows(coverage, opacity, blur: d.groups[s.group].blur) {
                                let engine = RenderEngine()   // its own: moving, the refracting planes render at once
                                engine.fullBleed = true
                                engine.iconSteps = Self.bleedSteps
                                lens = (one, coverage, engine, ReusedBitmap())
                            }
                        }
                        out[k] = (plane, opacity, lens)
                    } }
                }
                monoLens = [:]
                var opacities: [UUID: CIImage] = [:]
                for (s, m) in zip(layers, made) {
                    if let p = m.plane { planes[s.id] = p }
                    if let o = m.opacity { opacities[s.id] = o }
                    if let l = m.lens { monoLens[s.id] = l }
                }
                monoOpacity = (unlit, veilAlone, opacities)
                monoStack = (d, r.scale, r.iconBackdrop, bare, nil, planes)
            } else {
                var doc = d
                for s in layers { doc.groups[s.group].layers[s.layer].opacity = 0 }
                monoEngine.iconBackdrop = nil
                func render(_ x: SceneDocument) -> FloatPixels? {
                    monoEngine.render(x, scale: r.scale, cached: true).image.map(FloatPixels.init)
                }
                guard var before = render(doc), before.w == Int(size.width), before.h == Int(size.height),
                      let base = materialize(CIImage(cgImage: before.image()), size: size, surface: true) else { return frame }
                let plate = doc
                monoOpacity = nil
                for s in layers {
                    doc.groups[s.group].layers[s.layer].opacity = d.groups[s.group].layers[s.layer].opacity
                    guard let after = render(doc), after.w == before.w, after.h == before.h else { continue }
                    let change = Self.change(from: before, to: after)
                    if let made = materialize(CIImage(cgImage: change.image()), size: size, surface: true) {
                        planes[s.id] = (made.image.cropped(to: Self.drawn(change)), made.surface)
                    }
                    before = after
                }
                monoStack = (d, r.scale, r.iconBackdrop, plate, (base.image, base.surface), planes)
            }
            lastPlate = nil
            frame.maskMs = (CFAbsoluteTimeGetCurrent() - t) * 1000
            if LaunchEnvironment.values["VITRO_EXPLODELOG"] != nil {
                print(String(format: "Clear/Tinted planes (%@): %d renders in %.0f ms", blends ? "blended" : "changes", layers.count + 1, frame.maskMs))
            }
        }
        guard let stack = monoStack else { return frame }
        var background = stack.background
        // The plate for this view, drawn while the refracting planes bend (they do not see it); where the view gives no
        // picture behind it (edge on), the last one.
        let plateDone = DispatchGroup()
        var plate: (CIImage, IOSurface?)?
        if blends {
            DispatchQueue.global(qos: .userInteractive).async(group: plateDone) { autoreleasepool { plate = self.livePlate(r, plate: stack.plate, size: size) } }
            frame.dynamic = 1
            frame.blended = true
            frame.blendFilter = Self.iconBlend(d.appearance)
        }
        func placePlate() {
            guard blends else { return }
            plateDone.wait()
            if let plate { lastPlate = plate }
            background = lastPlate
        }
        if !blends || monoLens.isEmpty || LaunchEnvironment.values["VITRO_NOLENS"] != nil { placePlate() }
        frame.renderMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        let plateLater = blends && !monoLens.isEmpty && LaunchEnvironment.values["VITRO_NOLENS"] == nil
        if !plateLater, let background {
            frame.ids.append(Self.backgroundID)
            frame.slots.append(0)
            frame.images.append(background.0)
            frame.surfaces.append(background.1)
            frame.masks.append(nil)
        }
        for (n, s) in slots.enumerated() where n > 0 && !s.shadow {   // (a group's shadow comes with its layers)
            guard let p = stack.planes[s.id], !p.0.extent.isEmpty else { continue }
            frame.ids.append(s.id)
            frame.slots.append(n)
            frame.images.append(p.0)
            frame.surfaces.append(p.1)
            frame.masks.append(nil)
        }
        // Refracting glass layers bend the layers below them as they lie from this view (bottom to top, at rest: a
        // refracting layer above another sees it already bent).
        if blends, !monoLens.isEmpty, LaunchEnvironment.values["VITRO_NOLENS"] == nil {
            let start = CFAbsoluteTimeGetCurrent()
            let lensing = frame.ids.indices.filter { monoLens[frame.ids[$0]] != nil }
            func below(_ i: Int, _ images: [CIImage], bent: Set<UUID>) -> [(image: CIImage, slot: Int, bent: Bool)] {
                (0..<i).filter { frame.ids[$0] != Self.backgroundID }.map { (images[$0], frame.slots[$0], bent.contains(frame.ids[$0])) }
            }
            if r.parallel, lensing.count > 1 {
                // Moving: all at once, each seeing the refracting planes below it unbent (as they were made). Seeing the
                // last frame's bent planes instead, a bent plane above another showed it a frame late: the layers
                // behind it shook as the view turned. At rest they are bent one after another.
                var made = [(CIImage, IOSurface?)?](repeating: nil, count: lensing.count)
                let snapshot = frame
                made.withUnsafeMutableBufferPointer { out in
                    DispatchQueue.concurrentPerform(iterations: lensing.count) { k in autoreleasepool {
                        let i = lensing[k], lens = monoLens[snapshot.ids[i]]!
                        out[k] = lensPlane(r, one: lens.one, coverage: lens.coverage, engine: lens.engine, canvas: lens.below, slot: snapshot.slots[i],
                                           below: below(i, snapshot.images, bent: []), size: size)
                    } }
                }
                for (k, i) in lensing.enumerated() {
                    guard let m = made[k] else { continue }
                    frame.images[i] = m.0
                    frame.surfaces[i] = m.1
                    frame.lensed.insert(frame.ids[i])
                }
            } else {
                for i in lensing {
                    let lens = monoLens[frame.ids[i]]!
                    let under = below(i, frame.images, bent: frame.lensed)
                    guard !under.isEmpty, let made = lensPlane(r, one: lens.one, coverage: lens.coverage, engine: lens.engine, canvas: lens.below, slot: frame.slots[i], below: under, size: size) else { continue }
                    frame.images[i] = made.0
                    frame.surfaces[i] = made.1
                    frame.lensed.insert(frame.ids[i])
                }
            }
            placePlate()
            if let background {
                frame.ids.insert(Self.backgroundID, at: 0)
                frame.slots.insert(0, at: 0)
                frame.images.insert(background.0, at: 0)
                frame.surfaces.insert(background.1, at: 0)
                frame.masks.insert(nil, at: 0)
            }
            frame.dynamic += frame.lensed.count
            frame.behindMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
            if LaunchEnvironment.values["VITRO_PLATELOG"] != nil { print(String(format: "lensing %d planes %.1f ms", frame.lensed.count, frame.behindMs)) }
        }
        frame.totalMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        return frame
    }

    /// A white layer over the whole plane but its outermost pixels (opaque over the whole canvas, the renderer takes a
    /// layer for the background, which Clear leaves out): a grey veil of 0.851 under a layer.
    private func whiteVeil(_ size: CGSize) -> CGImage { veil(1, size) }
    private func veil(_ grey: CGFloat, _ size: CGSize) -> CGImage {
        // One per size: the system's finaliser keeps every layer image it is handed (see ReusedBitmap).
        if let v = veilImages[grey], v.width == Int(size.width), v.height == Int(size.height) { return v }
        let w = Int(size.width), h = Int(size.height)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: Rasterizer.sRGB,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: grey, alpha: 1))
        ctx.fill(CGRect(x: 1, y: 1, width: w - 2, height: h - 2))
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

    /// A layer's plane for the "over" combination: its full-bleed image as the colour, 1 − K as the opacity, K from the
    /// layer over the white veil (see renderMono). Raw values: the view hands them to the blend as they are.
    /// A layer plane's opacity for the "over" combination, 1 − K, K = (over the veil − alone) / veil; raw, on the GPU.
    private func opacity(_ alone: CGImage, _ overVeil: CGImage?, _ veilAlone: CGImage?, size: CGSize) -> CIImage? {
        guard let overVeil, let veilAlone, let kernel = Self.lensKernels["vitroOpacity"] else { return nil }
        let raw: [CIImageOption: Any] = [.colorSpace: NSNull()]
        let a = CIImage(cgImage: alone, options: raw), b = CIImage(cgImage: overVeil, options: raw), g = CIImage(cgImage: veilAlone, options: raw)
        guard let out = kernel.apply(extent: a.extent, roiCallback: { _, r in r }, arguments: [a, b, g]), let s = rawSurface(out, size: size) else { return nil }
        return CIImage(ioSurface: s, options: [.colorSpace: NSNull()])
    }

    /// The icon's shape (its alpha) at the planes' size: the icon with nothing on it, in Default (where the renderer's
    /// mask step cuts it), over white. The full-bleed images the Clear and Tinted planes are made of are not cut to it
    /// (the mask step leaves them whole: Maps' roads ran past the corners in the 3D view), so the planes are cut here.
    private func iconShape(_ d: SceneDocument, scale: Double, size: CGSize) -> CIImage? {
        var bare = d
        bare.groups = []
        bare.appearance = .default
        bare.showCurrent()
        // An opaque white picture behind it, cut by the mask step. Not a white fill: since fills go to the renderer as
        // its plate (`RenderEngine.plate`), which the mask step alone does not draw, that came back empty, and every
        // Clear/Tinted plane but the refracting ones was cut away to nothing.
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
    private let shapeEngine = RenderEngine()

    /// A recipe cut to the icon's shape: its raw values multiplied by the shape's alpha (nothing outside, so the blend
    /// leaves what is behind as it is). Cut before the recipe is rendered: a half-float IOSurface read back into Core Image
    /// comes back opaque (alpha 1), which made every cut plane cover the whole icon.
    private func masked(_ image: CIImage, by shape: CIImage?) -> CIImage {
        guard LaunchEnvironment.values["VITRO_NOSHAPECUT"] == nil, let shape, let kernel = Self.lensKernels["vitroMasked"],
              let out = kernel.apply(extent: image.extent, roiCallback: { _, r in r }, arguments: [image, shape]) else { return image }
        return out
    }
    /// A layer's full-bleed image as its plane, cut to the icon's shape (when there is no opacity to give it).
    private func cut(_ image: CGImage, to shape: CIImage?, size: CGSize) -> (CIImage, IOSurface?)? {
        guard shape != nil, LaunchEnvironment.values["VITRO_NOSHAPECUT"] == nil,
              let s = rawSurface(masked(CIImage(cgImage: image, options: [.colorSpace: NSNull()]), by: shape), size: size) else { return nil }
        return (CIImage(ioSurface: s, options: [.colorSpace: Rasterizer.extendedSRGB]), s)
    }

    /// The plane: the layer's colour C (alone) at that opacity. Raw values: the view hands them to the blend as they are.
    private func withOpacity(_ alone: CGImage, _ opacity: CIImage, size: CGSize, shape: CIImage? = nil) -> (CIImage, IOSurface?)? {
        guard let kernel = Self.lensKernels["vitroWithOpacity"] else { return nil }
        let a = CIImage(cgImage: alone, options: [.colorSpace: NSNull()])
        guard let out = kernel.apply(extent: a.extent, roiCallback: { _, r in r }, arguments: [a, opacity]),
              let s = rawSurface(masked(out, by: shape), size: size) else { return nil }
        return (CIImage(ioSurface: s, options: [.colorSpace: Rasterizer.extendedSRGB]), s)
    }

    /// A refracting glass layer, in Clear and Tinted: its group refracts (and the Render pane's refraction step is on),
    /// inwards or, below 0, outwards.
    private static func refracts(_ d: SceneDocument, group gi: Int) -> Bool {
        let g = d.groups[gi]
        return d.refractionStep && g.refractionOn && g.refractionStrength != 0 && g.layers.contains { $0.visible && $0.glass }
    }
    /// Glass that blurs what is behind it: drawn over the planes below as they lie from the view, like a refracting layer.
    /// Laid over them as it is, a layer blurred away in the flat icon showed through it sharp.
    private static func blurs(_ d: SceneDocument, group gi: Int) -> Bool {
        let g = d.groups[gi]
        return d.blurStep && g.blurOn && g.blur > 0
    }
    /// Whether a blur makes a visible difference: how much of what is below shows through the layer, beyond its soft
    /// edges, times the blur. Glass that only blurs and hides nearly all behind it, or blurs it a little, needs no render
    /// for each view, which nearly halves the frame rate (Knot Reference 0.014, Image Capture's arrow 0.10: no visible
    /// difference in the flat icon; AwesomePost's folder 0.60).
    private func blurShows(_ coverage: CIImage, _ opacity: CIImage?, blur: Double) -> Bool {
        guard let opacity, let kernel = Self.lensKernels["vitroPasses"],
              let out = kernel.apply(extent: coverage.extent, roiCallback: { _, r in r }, arguments: [coverage, opacity]) else { return true }
        var px = [Float](repeating: 0, count: 4)
        rawCI.render(out.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: coverage.extent)]),
                     toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        return Double(px[0]) * min(blur, 1) > 0.15 * Double(px[1])
    }

    /// Where a plane's layer is (0–1), from its full-bleed image as a plain white layer: the renderer encodes a flat
    /// white layer of alpha a as a veil of a known curve (measured, below), read back to a.
    private func coverage(_ one: SceneDocument, engine: RenderEngine, scale: Double, size: CGSize, shape: CIImage? = nil) -> CIImage? {
        var white = one
        guard var layer = white.groups[0].layers.last else { return nil }
        layer.fill = Fill(kind: .solid, color: .white)
        layer.glass = false
        layer.opacity = 1
        white.groups[0].layers = [layer]
        guard let image = engine.render(white, scale: scale, cached: true).image, let kernel = Self.lensKernels["vitroCoverage"] else { return nil }
        let veil = CIImage(cgImage: image, options: [.colorSpace: NSNull()])
        guard let out = kernel.apply(extent: veil.extent, roiCallback: { _, r in r }, arguments: [veil, veilColour]) else { return nil }
        return materialize(masked(out, by: shape), size: size, surface: true)?.image
    }

    /// A refracting layer's plane for this view: the veils of the planes below it (their full-bleed images, combined
    /// with the larger value as the view combines them) as the camera sees them behind it, rectified into the plane, go
    /// back to the renderer as a grey layer under the layer (an opaque grey v encodes as a veil of 0.851·v, measured;
    /// where nothing is, transparent: an opaque layer over the whole canvas would be taken for the background, which
    /// Clear leaves out). The renderer bends them with the layer's refraction and combines them with it as it does in
    /// the flat icon (measured on a striped layer under a glass circle: 0.012 off, against the renderer with the real
    /// layer). The result is kept where the layer is, and the view lays it over the planes below instead of combining
    /// it with them (it shows them bent in their place).
    private func lensPlane(_ r: Request, one: SceneDocument, coverage: CIImage, engine: RenderEngine, canvas: ReusedBitmap, slot i: Int,
                           below: [(image: CIImage, slot: Int, bent: Bool)], size: CGSize) -> (CIImage, IOSurface?)? {
        guard let grey = Self.lensKernels["vitroVeilToGrey"] else { return nil }
        let log = LaunchEnvironment.values["VITRO_PLATELOG"] != nil
        var lap = CFAbsoluteTimeGetCurrent()
        func mark(_ what: String) { if log { let now = CFAbsoluteTimeGetCurrent(); print(String(format: "    %@ %.1f ms", what, (now - lap) * 1000)); lap = now } }
        var screen = CIImage(color: .black)
        // As the view combines them, each over what is under it (combined with the larger value, a plane bent this frame
        // and the layers under it showed together, bent and straight: thick outlines).
        for (image, j, _) in below where !image.extent.isEmpty {
            screen = place(image, plane: j, r).composited(over: screen)
        }
        let q = corners(plane: i, r)
        let f = CIFilter.perspectiveCorrection()
        f.inputImage = screen
        f.topLeft = q[0]; f.topRight = q[1]; f.bottomLeft = q[2]; f.bottomRight = q[3]
        f.crop = true
        guard let rectified = f.outputImage, !rectified.extent.isInfinite, rectified.extent.width > 0, rectified.extent.height > 0 else { return nil }
        let e = rectified.extent
        let veil = rectified.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)
            .concatenating(CGAffineTransform(scaleX: size.width / e.width, y: size.height / e.height)))
            .cropped(to: CGRect(origin: .zero, size: size))
        guard let greyImage = grey.apply(extent: veil.extent, roiCallback: { _, r in r }, arguments: [veil, veilColour, one.appearance == .tintedDark ? 1 : 0]),
              let layerBelow = canvas.draw(Self.inset(greyImage, one.appearance, size), size: size, context: ci) else { return nil }
        mark("veil")
        engine.backgroundOverride = layerBelow
        defer { engine.backgroundOverride = nil }
        let rendered = engine.render(one, scale: r.scale, cached: true)
        guard let image = rendered.image else { return nil }
        mark(String(format: "render (finalize %.1f, renderer %.1f)", rendered.finalizeMs, rendered.renderMs))
        // Laid over the planes below at the layer's coverage a, the plane is what the render adds to the veil it was
        // given where the layer is not: bent − (1 − a)·veil. Inside it replaces them; outside it keeps the layer's dark
        // rim and shadow, which lie just beyond its shape (cut to the coverage, they were gone: no dark outline).
        guard let lensKernel = Self.lensKernels["vitroLensPlane"],
              let bent = lensKernel.apply(extent: CGRect(origin: .zero, size: size), roiCallback: { _, r in r },
                                          arguments: [CIImage(cgImage: image, options: [.colorSpace: NSNull()]), veil, coverage, veilColour]) else { return nil }
        guard let s = rawSurface(Self.inset(bent, one.appearance, size), size: size) else { return nil }
        mark("cut")
        return (CIImage(ioSurface: s, options: [.colorSpace: Rasterizer.extendedSRGB]), s)
    }

    private static let lensKernels: [String: CIKernel] = {
        let source = """
        #include <metal_stdlib>
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        // `veil` below is the colour a full veil comes out as (an opaque white layer under nothing): (0.851, 0, 0) in
        // Clear and Tinted, where the veil is the red channel; the tint colour times 0.851 in Tinted Dark, where the
        // renderer's full-bleed image is the tinted colour itself (for screenBlendMode). How much veil a pixel holds is
        // its colour along that one (0–1).
        float veilAmount(float3 s, float3 veil) { return dot(s, veil) / max(dot(veil, veil), 0.0001); }
        // A veil (full-bleed red) as the grey that encodes to it; where there is none, transparent, or black (`ground` 1).
        [[stitchable]] float4 vitroVeilToGrey(coreimage::sample_t s, float3 veil, float ground) {
            float v = clamp(veilAmount(s.rgb, veil), 0.0, 1.0);
            return v > 0.002 || ground > 0.5 ? float4(v, v, v, 1.0) : float4(0.0);
        }
        // A refracting layer's plane: the render over the veil, less the veil where the layer is not (coverage a); the
        // grey under the layer encoded the veil only (its red in Clear), up to a full veil.
        [[stitchable]] float4 vitroLensPlane(coreimage::sample_t bent, coreimage::sample_t below, coreimage::sample_t cov, float3 veil) {
            float a = clamp(cov.a, 0.0, 1.0);
            float v = clamp(veilAmount(below.rgb, veil), 0.0, 1.0);
            return float4(bent.rgb - (1.0 - a) * v * veil, a);
        }
        // A layer's plane for the "over" combination: colour C (alone), opacity 1 − K, K = (over the veil − alone) / veil
        // (along the veil's colour: in Tinted Dark the red alone is the tint's, often its smallest part). Where there is
        // no veil to read K against (the white layer leaves the outermost pixels out, see whiteVeil), the plane is clear:
        // read as K = 0 there, every plane had an opaque black edge, which the turned view showed as a row of fine dark
        // lines across the bright layers (a plane's edge in front of them, one per plane).
        [[stitchable]] float4 vitroOpacity(coreimage::sample_t c, coreimage::sample_t w, coreimage::sample_t g) {
            float gg = dot(g.rgb, g.rgb);
            float o = gg < 0.01 ? 0.0 : 1.0 - clamp(dot(w.rgb - c.rgb, g.rgb) / gg, 0.0, 1.0);
            return float4(o, o, o, 1.0);
        }
        // What shows through a layer beyond its soft edges (coverage a, opacity o), and its coverage: see letsThrough.
        [[stitchable]] float4 vitroPasses(coreimage::sample_t a, coreimage::sample_t o) {
            return float4(max(a.a - o.r, 0.0), a.a, 0.0, 1.0);
        }
        [[stitchable]] float4 vitroWithOpacity(coreimage::sample_t c, coreimage::sample_t o) {
            return float4(c.rgb, o.r);
        }
        // A plane cut to the icon's shape (its alpha): nothing outside, so the blend leaves what is behind as it is.
        [[stitchable]] float4 vitroMasked(coreimage::sample_t c, coreimage::sample_t m) {
            return c * clamp(m.a, 0.0, 1.0);
        }
        // A white layer's veil back to its alpha (measured at alpha 0, 1/8 … 1).
        [[stitchable]] float4 vitroCoverage(coreimage::sample_t s, float3 veil) {
            const float r[9] = {0.0, 0.107, 0.293, 0.503, 0.678, 0.785, 0.834, 0.848, 0.851};
            float v = clamp(veilAmount(s.rgb, veil), 0.0, 1.0) * 0.851;
            float a = 1.0;
            for (int i = 1; i < 9; i++) {
                if (v <= r[i]) { a = (float(i - 1) + (v - r[i - 1]) / max(r[i] - r[i - 1], 0.0001)) / 8.0; break; }
            }
            return float4(a, a, a, a);
        }
        """
        do {
            return Dictionary(uniqueKeysWithValues: try CIKernel.kernels(withMetalString: source).map { ($0.name, $0) })
        } catch {
            print("lens kernels: \(error)")
            return [:]
        }
    }()

    /// The Clear or Tinted plate (the icon with no layer on) over what plane 0 has behind it from the camera, rectified
    /// into the plane with a margin around it for the plate's edges. Only the plate draws again: the system layers of the
    /// same icon are kept (GlassRenderer), so a frame is the composite, its readback, and the plate's redraw.
    private func livePlate(_ r: Request, plate: SceneDocument, size: CGSize) -> (CIImage, IOSurface?)? {
        guard GRRenderer.liveProblem() == nil else { return nil }
        let t0 = CFAbsoluteTimeGetCurrent()
        defer { if LaunchEnvironment.values["VITRO_PLATELOG"] != nil { print(String(format: "plate %.1f ms", (CFAbsoluteTimeGetCurrent() - t0) * 1000)) } }
        let c = r.document.previewCanvas
        // The margin the engine wants (8 % of the plate's shorter side), so the picture is handed over as it is. Moving,
        // at the live planes' backdrop detail (half): the plate redraws from a new picture every frame, and its time
        // goes with the picture's pixels.
        let m = Double((0.08 * min(size.width, size.height)).rounded()) / r.scale
        guard let back = behindImage(Frame(), under: 0, r, size: size, detail: r.backdropDetail, margin: m),
              let picture = ci.createCGImage(back, from: CGRect(origin: .zero, size: back.extent.size), format: .RGBA8, colorSpace: Rasterizer.sRGB)
        else { return nil }
        if LaunchEnvironment.values["VITRO_PLATELOG"] != nil { print(String(format: "  behind %.1f ms %dx%d", (CFAbsoluteTimeGetCurrent() - t0) * 1000, picture.width, picture.height)) }
        monoEngine.iconBackdrop = IconBackdrop(color: r.stage, picture: picture,
                                               pictureRect: CGRect(x: -m, y: -m, width: c.width + 2 * m, height: c.height + 2 * m),
                                               space: r.iconBackdrop?.space)
        let rendered = monoEngine.render(plate, scale: r.scale, cached: true)
        guard let image = rendered.image else { return nil }
        if LaunchEnvironment.values["VITRO_PLATELOG"] != nil {
            print(String(format: "  render %.1f ms (renderer %.1f)", (CFAbsoluteTimeGetCurrent() - t0) * 1000, rendered.renderMs))
        }
        // One memcpy into an IOSurface (through Core Image it took several milliseconds more).
        if let surface = RenderEngine.surface(image) {
            return (CIImage(ioSurface: surface, options: [.colorSpace: image.colorSpace ?? Rasterizer.extendedSRGB]), surface)
        }
        return materialize(CIImage(cgImage: image), size: size, surface: true).map { ($0.image, $0.surface) }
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

    // MARK: Relighting on the GPU

    /// The same arithmetic as `makePlane` and `relight`, for a plane under another light, on the GPU: the renders go
    /// into IOSurfaces as they come (a memcpy) and are combined there. (On the CPU each render was drawn into floats,
    /// the old mask read back, every pixel worked out and the result uploaded again: about 75 ms of a lit plane's.)
    private static let relightKernels: [String: CIKernel] = {
        let source = """
        #include <metal_stdlib>
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        // A still plane: colour c0 − (1 − drawn)·e0, coverage a·drawn, drawn = 1 − K (K from over black and white).
        [[stitchable]] float4 vitroRelightTexture(coreimage::sample_t c0, coreimage::sample_t c1, coreimage::sample_t e0, coreimage::sample_t e1) {
            float a = c0.a;
            if (a <= 0.001) return float4(0.0);
            float3 k3 = (c1.rgb - c0.rgb) / max(e1.rgb - e0.rgb, float3(0.05 * a));
            float drawn = clamp(1.0 - (k3.r + k3.g + k3.b) / 3.0, 0.0, 1.0);
            return float4(c0.rgb - (1.0 - drawn) * e0.rgb, a * drawn);
        }
        // Its group's shadow: what the shaded render darkens, without the layer (cut by the plane's mask).
        [[stitchable]] float4 vitroRelightShadow(coreimage::sample_t s1, coreimage::sample_t c0, coreimage::sample_t e0, coreimage::sample_t e1, coreimage::sample_t m) {
            float a = c0.a;
            if (a <= 0.001) return float4(0.0);
            float3 k3 = (s1.rgb - c0.rgb) / max(e1.rgb - e0.rgb, float3(0.05 * a));
            float ks = clamp((k3.r + k3.g + k3.b) / 3.0, 0.0, 1.0);
            float keep = 1.0 - m.a / max(a, 0.001);
            return float4((c0.rgb - ks * e0.rgb) * keep, a * (1.0 - ks) * keep);
        }
        // Measured glass: how much it lets through, over white less over black.
        [[stitchable]] float4 vitroRelightK(coreimage::sample_t c0, coreimage::sample_t c1) {
            return float4(c1.rgb - c0.rgb, 1.0);
        }
        """
        do {
            return Dictionary(uniqueKeysWithValues: try CIKernel.kernels(withMetalString: source).map { ($0.name, $0) })
        } catch {
            print("relight kernels: \(error)")
            return [:]
        }
    }()

    /// A render of `doc` over `b` copied as it is into an IOSurface (raw: no colour management when read).
    private static func renderRaw(_ engine: RenderEngine, _ doc: SceneDocument, scale: Double, over b: CGImage) -> (image: CIImage, surface: IOSurface)? {
        engine.backgroundOverride = b
        defer { engine.backgroundOverride = nil }
        guard let image = engine.render(doc, scale: scale, cached: true).image, let surface = RenderEngine.surface(image) else { return nil }
        return (CIImage(ioSurface: surface, options: [.colorSpace: NSNull()]), surface)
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

    /// The relighting kernels used once on a pixel, in the background: their first use compiled them, half a second
    /// that the first turn of the light waited for.
    private func warmRelight() {
        DispatchQueue.global(qos: .utility).async { [rawCI] in
            let one = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
            for (_, k) in Self.relightKernels {
                let inputs = [Any](repeating: one, count: k.name == "vitroRelightK" ? 2 : k.name == "vitroRelightShadow" ? 5 : 4)
                guard let out = k.apply(extent: one.extent, roiCallback: { _, r in r }, arguments: inputs) else { continue }
                var px = [Float](repeating: 0, count: 4)
                rawCI.render(out, toBitmap: &px, rowBytes: 16, bounds: one.extent, format: .RGBAf, colorSpace: nil)
            }
        }
    }

    /// A still plane under another light, from its renders over black and white (and shaded over white), on the GPU.
    private func relightStill(_ previous: Prepared, _ one: SceneDocument, key: SceneDocument, original: SceneDocument, group gi: Int,
                              empty: (e0: CIImage, e1: CIImage), scale: Double, size: CGSize, engine: RenderEngine) -> Prepared? {
        guard let tk = Self.relightKernels["vitroRelightTexture"], let sk = Self.relightKernels["vitroRelightShadow"] else { return nil }
        let w = Int(size.width), h = Int(size.height), rect = CGRect(origin: .zero, size: size)
        guard let c0 = Self.renderRaw(engine, one, scale: scale, over: backdrop("black", w, h))?.image,
              let c1 = Self.renderRaw(engine, one, scale: scale, over: backdrop("white", w, h))?.image,
              c0.extent.size == size, c1.extent.size == size,
              let t = tk.apply(extent: rect, roiCallback: { _, r in r }, arguments: [c0, c1, empty.e0, empty.e1]), let ts = rawSurface(t, size: size) else { return nil }
        var out = previous
        out.key = key
        out.surface = ts
        out.texture = CIImage(ioSurface: ts, options: [.colorSpace: Rasterizer.extendedSRGB]).cropped(to: previous.texture?.extent ?? rect)
        if previous.shadow != nil {
            var shaded = one
            shaded.groups[0].shadowOpacity = original.groups[gi].shadowOpacity
            guard let s1 = Self.renderRaw(engine, shaded, scale: scale, over: backdrop("white", w, h))?.image, s1.extent.size == size,
                  let mask = previous.maskSurface.map({ CIImage(ioSurface: $0, options: [.colorSpace: NSNull()]) }),
                  let sh = sk.apply(extent: rect, roiCallback: { _, r in r }, arguments: [s1, c0, empty.e0, empty.e1, mask]), let ss = rawSurface(sh, size: size) else { return nil }
            out.shadowSurface = ss
            out.shadow = CIImage(ioSurface: ss, options: [.colorSpace: Rasterizer.extendedSRGB]).cropped(to: previous.shadow?.extent ?? rect)
        }
        return out
    }

    // MARK: Baked glass

    /// A live plane's response to what is behind it, measured once (see `bake`): per pixel out = C + K ⊙ backdrop seen
    /// at an offset, blurred by `blur`. Replayed on the GPU for frames while the view moves (`replay`); the renderer
    /// itself draws the frame after it stops.
    struct Baked {
        var key: SceneDocument
        var scale: Double
        var c: CIImage, k: CIImage, offset: CIImage   // raw values (no colour management): encoded premultiplied C and K, offsets in pixels (y up)
        var surfaces: [IOSurface]                       // what the three images read
        var reach: Double                               // the largest offset, pixels
        var blur: Double                                // Gaussian σ in plane pixels, beyond the renderer's own resampling
        var error: Float                                // the replay against the renderer over the test pattern, where the plane shows
        var farShare: Float = 0                         // of that, the part more than 0.2 off (a patch looks wrong however small the mean)
    }

    /// The backdrop levels a live plane's response is measured between (`bake`, `relight`): black and white, but for a
    /// group that adds light (Plus Lighter, capped at white) black and middle grey, and for one that takes it away (Plus
    /// Darker, capped at black) middle grey and white. Over white the light a Plus Lighter plane adds is gone, so its K
    /// (white less black) came out as a plane laid over shows, not one adding: Apple Diagnostics' backing circle (a
    /// 13 % white glass disc, Plus Lighter at half opacity) replayed darker than the renderer drew it (0.041 off where
    /// it shows, under the 0.05 the check allows), and the disc dimmed while the stack opened or closed, then came back
    /// when the view rested and the renderer drew it.
    static func bakeRange(_ one: SceneDocument) -> (lo: Float, hi: Float) {
        switch one.groups.first?.blendMode {
        case .plusLighter: (0, 0.5)
        case .plusDarker: (0.5, 1)
        default: (0, 1)
        }
    }

    private func level(_ v: Float, _ w: Int, _ h: Int) -> CGImage {
        backdrop(v <= 0 ? "black" : v >= 1 ? "white" : "grey", w, h)
    }

    private static let bakedKernel: CIKernel? = {
        let source = """
        #include <metal_stdlib>
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        [[stitchable]] float4 vitroBakedGlass(coreimage::sampler back, coreimage::sampler c, coreimage::sampler k, coreimage::sampler o, float4 bounds, coreimage::destination dest) {
            float2 p = dest.coord();
            float4 cc = c.sample(c.transform(p));
            float4 kk = k.sample(k.transform(p));
            float2 off = o.sample(o.transform(p)).xy;
            float4 b = back.sample(back.transform(clamp(p + off, bounds.xy, bounds.zw)));   // the renderer stretches the backdrop's edges
            float3 seen = b.a > 0.0001 ? b.rgb / b.a : float3(0.0);
            // The renderer's own space, which is also the working space: encoded, premultiplied. Held in range: added
            // light caps at white, light taken away at black (Plus Lighter, Plus Darker: see bakeRange).
            return cc.a > 0.0001 ? float4(clamp(cc.rgb + kk.rgb * seen, 0.0, cc.a), cc.a) : float4(0.0);
        }
        """
        do { return try CIKernel.kernels(withMetalString: source).first { $0.name == "vitroBakedGlass" } } catch {
            print("baked glass kernel: \(error)")
            return nil
        }
    }()

    /// The plane as the renderer would draw it over `backdrop` (a Core Image recipe in the plane's pixels, y up).
    private func replay(_ b: Baked, over backdrop: CIImage, size: CGSize) -> CIImage? {
        guard let kernel = Self.bakedKernel else { return nil }
        let rect = CGRect(origin: .zero, size: size)
        // The backdrop may come at a fraction of the plane's resolution; samples stay on it (edges stretched outward).
        var back = backdrop.extent.size == size ? backdrop
            : backdrop.transformed(by: CGAffineTransform(scaleX: size.width / backdrop.extent.width, y: size.height / backdrop.extent.height))
        if b.blur > 0.75 {   // (less is the renderer's own resampling: not worth a pass)
            back = back.clampedToExtent().applyingGaussianBlur(sigma: b.blur).cropped(to: rect)
        }
        let bounds = CIVector(x: 0.5, y: 0.5, z: size.width - 0.5, w: size.height - 0.5)
        return kernel.apply(extent: rect, roiCallback: { i, r in i == 0 ? rect : r }, arguments: [back, b.c, b.k, b.offset, bounds])
    }

    /// Measures how a live plane shows what is behind it, from renders over test backdrops: black (C) and white (K),
    /// grey ramps across and down (where each pixel looks, to a few pixels: the renderer takes its backdrop in 8 bits),
    /// and sine and cosine waves across and down (the same to a twentieth of a pixel from their phase; how much they
    /// fade gives the blur). Checked against the renderer over a colour pattern; a plane the model does not fit (thin
    /// glass that bends sharply) stays with the renderer.
    private func bake(_ one: SceneDocument, key: SceneDocument, mask: CIImage, scale: Double, size: CGSize, engine: RenderEngine) -> Baked? {
        let w = Int(size.width), h = Int(size.height)
        let P = Float(64 * scale)   // wave period, pixels
        let (lo, hi) = Self.bakeRange(one), span = hi - lo   // every test backdrop between these (see bakeRange)
        func fill(_ name: String, _ f0: @escaping (Int, Int) -> Float) -> CGImage {
            fixedMaking.lock(); defer { fixedMaking.unlock() }
            let f: (Int, Int) -> Float = { x, y in lo + span * f0(x, y) }
            let k = "\(name)|\(w)x\(h)|\(P)|\(lo)-\(hi)"
            lock.lock(); let known = fixed[k]; lock.unlock()
            if let known { return known }
            var px = FloatPixels(w: w, h: h)
            px.p.withUnsafeMutableBufferPointer { b in
                let base = b.baseAddress!
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    for x in 0..<w { let v = f(x, y), j = (y * w + x) * 4; base[j] = v; base[j + 1] = v; base[j + 2] = v; base[j + 3] = 1 }
                }
            }
            let image = Self.halfFloat(px.image())
            lock.lock(); fixed[k] = image; lock.unlock()
            return image
        }
        func over(_ b: CGImage) -> FloatPixels? { Self.render(engine, one, scale: scale, over: b) }
        let fw = Float(w - 1), fh = Float(h - 1)
        // Long waves (8 periods' length) step between the ramps and the short waves: where little of the backdrop shows,
        // the ramps alone were off by more than half a short period, and whole patches looked a period away (Campo:
        // a crescent of the base replayed from the stage below it, only while turning).
        let P2 = P * 8
        func wave(_ t: Int, _ cosine: Bool, _ period: Float) -> Float { let a = 2 * Float.pi * Float(t) / period; return 0.5 + 0.5 * (cosine ? cos(a) : sin(a)) }
        // Black and white are backdrop()'s own images (the same pixels under another key made a second copy of each,
        // which the renderer keeps once handed).
        guard let c0 = over(level(lo, w, h)), let c1 = over(level(hi, w, h)),
              let ru = over(fill("rampx") { x, _ in Float(x) / fw }), let rv = over(fill("rampy") { _, y in Float(y) / fh }),
              let su = over(fill("sinx") { x, _ in wave(x, false, P) }), let cu = over(fill("cosx") { x, _ in wave(x, true, P) }),
              let sv = over(fill("siny") { _, y in wave(y, false, P) }), let cv = over(fill("cosy") { _, y in wave(y, true, P) }),
              let lsu = over(fill("lsinx") { x, _ in wave(x, false, P2) }), let lcu = over(fill("lcosx") { x, _ in wave(x, true, P2) }),
              let lsv = over(fill("lsiny") { _, y in wave(y, false, P2) }), let lcv = over(fill("lcosy") { _, y in wave(y, true, P2) }),
              c0.w == w, c0.h == h, c1.w == w, c1.h == h else { return nil }
        var kPx = FloatPixels(w: w, h: h), oPx = FloatPixels(w: w, h: h)
        var sigmas = [Float](repeating: -1, count: w * h)
        var sigmaWeights = [Float](repeating: 0, count: w * h)   // how much of the backdrop shows there
        var reaches = [Float](repeating: 0, count: h)
        kPx.p.withUnsafeMutableBufferPointer { kb in
        oPx.p.withUnsafeMutableBufferPointer { ob in
        sigmas.withUnsafeMutableBufferPointer { sb in
        sigmaWeights.withUnsafeMutableBufferPointer { wb in
        reaches.withUnsafeMutableBufferPointer { rb in
            let kp = kb.baseAddress!, op = ob.baseAddress!, sp = sb.baseAddress!, wp = wb.baseAddress!, rp = rb.baseAddress!
            DispatchQueue.concurrentPerform(iterations: h) { y in
                var reach: Float = 0
                for x in 0..<w {
                    let p = y * w + x, j = p * 4
                    var ks: Float = 0, du: Float = 0, dv: Float = 0, s1: Float = 0, k1: Float = 0, s2: Float = 0, k2: Float = 0
                    var ls1: Float = 0, lk1: Float = 0, ls2: Float = 0, lk2: Float = 0
                    for ch in 0..<3 {
                        let base = c0.p[j + ch]
                        kp[j + ch] = (c1.p[j + ch] - base) / span
                        ks += c1.p[j + ch] - base; du += ru.p[j + ch] - base; dv += rv.p[j + ch] - base
                        s1 += su.p[j + ch] - base; k1 += cu.p[j + ch] - base; s2 += sv.p[j + ch] - base; k2 += cv.p[j + ch] - base
                        ls1 += lsu.p[j + ch] - base; lk1 += lcu.p[j + ch] - base; ls2 += lsv.p[j + ch] - base; lk2 += lcv.p[j + ch] - base
                    }
                    kp[j + 3] = 1
                    op[j + 3] = 1
                    guard ks > 0.09 * span else { continue }   // the backdrop hardly shows: no offset
                    var u = du / ks * fw, v = dv / ks * fh
                    let ax = hypot(s1 / ks - 0.5, k1 / ks - 0.5) * 2, ay = hypot(s2 / ks - 0.5, k2 / ks - 0.5) * 2
                    func refine(_ coarse: Float, _ s: Float, _ k: Float, _ period: Float) -> Float {
                        let phase = atan2(s / ks - 0.5, k / ks - 0.5) / (2 * .pi) * period
                        return ((coarse - phase) / period).rounded() * period + phase
                    }
                    let lax = hypot(ls1 / ks - 0.5, lk1 / ks - 0.5) * 2, lay = hypot(ls2 / ks - 0.5, lk2 / ks - 0.5) * 2
                    if lax > 0.2 { u = refine(u, ls1, lk1, P2) }
                    if lay > 0.2 { v = refine(v, ls2, lk2, P2) }
                    if ax > 0.2 { u = refine(u, s1, k1, P) }
                    if ay > 0.2 { v = refine(v, s2, k2, P) }
                    op[j] = u - Float(x)
                    op[j + 1] = -(v - Float(y))   // Core Image's y points up
                    reach = max(reach, abs(op[j]), abs(op[j + 1]))
                    let fade = max(min((ax + ay) / 2, 1), 0.001)
                    // Where little shows the waves' fade is noise; a translucent frosted plane (Keynote's screen: the
                    // backdrop at 0.1–0.2 of its strength) shows that little nearly everywhere.
                    if ks > 0.15 * span { sp[p] = sqrt(max(0, -2 * log(fade))) / (2 * .pi / P); wp[p] = ks / span }
                }
                rp[y] = reach
            }
        }
        }
        }
        }
        }
        // One blur for the plane: the typical one where the plane shows and the backdrop shows through it, each pixel
        // counting by how much of the backdrop it shows (at least the renderer's own resampling, ~0.5 px). Counting only
        // where nearly all of it shows left a frosted, translucent plane with its rim alone, where the backdrop shows
        // whole and sharp: Keynote's screen came out unblurred while the view moved.
        let rect = CGRect(origin: .zero, size: size)
        guard let maskImage = ci.createCGImage(mask, from: rect, format: .RGBAf, colorSpace: Rasterizer.extendedSRGB) else { return nil }
        let m = FloatPixels(maskImage)
        var shown: [(sigma: Float, weight: Float)] = []
        for p in 0..<(w * h) where sigmas[p] >= 0 && m.p[p * 4 + 3] > 0.5 { shown.append((sigmas[p], sigmaWeights[p])) }
        if shown.isEmpty { shown = (0..<(w * h)).filter { sigmas[$0] >= 0 }.map { (sigmas[$0], sigmaWeights[$0]) } }
        shown.sort { $0.sigma < $1.sigma }
        let half = shown.reduce(0) { $0 + $1.weight } / 2
        var running: Float = 0
        let typical = Double(shown.first { running += $0.weight; return running >= half }?.sigma ?? 0)
        let blur = typical
        // C: what it shows over black, C + K·lo less K·lo when measured from a grey.
        var cPx = c0
        if lo > 0 { for p in 0..<(w * h) { for ch in 0..<3 { cPx.p[p * 4 + ch] -= kPx.p[p * 4 + ch] * lo } } }
        guard let cs = Self.rawSurface(cPx), let ksf = Self.rawSurface(kPx), let os = Self.rawSurface(oPx) else { return nil }
        func raw(_ s: IOSurface) -> CIImage { CIImage(ioSurface: s, options: [.colorSpace: NSNull()]) }
        var made = Baked(key: key, scale: scale, c: raw(cs), k: raw(ksf), offset: raw(os), surfaces: [cs, ksf, os],
                         reach: Double(reaches.max() ?? 0), blur: blur, error: 1)

        // The check: the replay and the renderer over colour patterns, where the plane shows (its mask). The soft one
        // checks the offsets; the fine one (three times the detail) the blur, which the soft one hardly shows.
        var checked: (got: FloatPixels, actual: FloatPixels)?
        made.error = 0; made.farShare = 0
        for name in ["soft", "fine"] {
            let patternImage = backdrop(name, w, h)
            guard let actual = over(patternImage),
                  let replayed = replay(made, over: CIImage(cgImage: patternImage), size: size),
                  let mine = ci.createCGImage(replayed, from: rect, format: .RGBAf, colorSpace: Rasterizer.extendedSRGB) else { return nil }
            let got = FloatPixels(mine)
            var sum: Float = 0, weight: Float = 0, far: Float = 0
            for p in 0..<(w * h) {
                let j = p * 4, mw = m.p[j + 3]
                guard mw > 0.05 else { continue }
                let e = (abs(got.p[j] - actual.p[j]) + abs(got.p[j + 1] - actual.p[j + 1]) + abs(got.p[j + 2] - actual.p[j + 2])) / 3
                sum += mw * e
                if e > 0.2 { far += mw }
                weight += mw
            }
            made.error = max(made.error, weight > 0 ? sum / weight : 0)
            // Far-off patches only over the soft pattern: over the fine one a Gaussian blur and the renderer's differ
            // by a little everywhere the waves are steep (Keynote's screen: 1 % of it past 0.2, mean 0.006).
            if name == "soft" { made.farShare = weight > 0 ? far / weight : 0 }
            if name == "soft" { checked = (got, actual) }
        }
        guard let (got, actual) = checked else { return nil }
        if let dir = LaunchEnvironment.values["VITRO_BAKEDUMP"] {   // checks: the replay and the renderer over the pattern
            let name = one.groups[0].layers[0].name + "-\(Int(scale * 100))"
            _ = Rasterizer.writePNG(got.image(), to: URL(fileURLWithPath: "\(dir)/\(name)-replay.png"))
            _ = Rasterizer.writePNG(actual.image(), to: URL(fileURLWithPath: "\(dir)/\(name)-renderer.png"))
            _ = Rasterizer.writePNG(m.image(), to: URL(fileURLWithPath: "\(dir)/\(name)-mask.png"))
        }
        if LaunchEnvironment.values["VITRO_EXPLODELOG"] != nil {
            print(String(format: "baked %@ at %.3f: replay vs renderer %.4f where it shows (%.2f %% far off), reach %.0f px, blur %.1f px (typical %.1f)",
                         one.groups[0].layers[0].name, scale, made.error, made.farShare * 100, made.reach, blur, typical))
        }
        return made
    }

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

    /// A measured glass under another light: its colour (C) and how much it lets through (K, which the light's
    /// highlights change too: measured up to 0.25 at a highlight) rendered again; where it looks stays.
    private func relight(_ b: Baked, _ one: SceneDocument, key: SceneDocument, scale: Double, size: CGSize, engine: RenderEngine) -> Baked? {
        let w = Int(size.width), h = Int(size.height)
        let (lo, hi) = Self.bakeRange(one), span = hi - lo
        if lo == 0, hi == 1, let kk = Self.relightKernels["vitroRelightK"],
           let c0 = Self.renderRaw(engine, one, scale: scale, over: backdrop("black", w, h)),
           let c1 = Self.renderRaw(engine, one, scale: scale, over: backdrop("white", w, h)), c0.image.extent.size == size, c1.image.extent.size == size,
           let k = kk.apply(extent: CGRect(origin: .zero, size: size), roiCallback: { _, r in r }, arguments: [c0.image, c1.image]), let ks = rawSurface(k, size: size) {
            let cs = c0.surface
            var out = b
            out.key = key
            out.c = c0.image
            out.k = CIImage(ioSurface: ks, options: [.colorSpace: NSNull()])
            out.surfaces = [cs, ks, b.surfaces[2]]
            return out
        }
        guard var c0 = Self.render(engine, one, scale: scale, over: level(lo, w, h)),
              let c1 = Self.render(engine, one, scale: scale, over: level(hi, w, h)), c0.w == w, c0.h == h, c1.w == w, c1.h == h else { return nil }
        var k = FloatPixels(w: w, h: h)
        for p in 0..<(w * h) {
            let j = p * 4
            for c in 0..<3 { k.p[j + c] = (c1.p[j + c] - c0.p[j + c]) / span; c0.p[j + c] -= k.p[j + c] * lo }
            k.p[j + 3] = 1
        }
        guard let cs = Self.rawSurface(c0), let ksf = Self.rawSurface(k) else { return nil }
        var out = b
        out.key = key
        out.c = CIImage(ioSurface: cs, options: [.colorSpace: NSNull()])
        out.k = CIImage(ioSurface: ksf, options: [.colorSpace: NSNull()])
        out.surfaces = [cs, ksf, b.surfaces[2]]
        return out
    }

    /// Float pixels written as they are into an IOSurface of half floats (no colour management), for raw data.
    private static func rawSurface(_ px: FloatPixels) -> IOSurface? {
        guard let s = IOSurface(properties: [.width: px.w, .height: px.h, .bytesPerElement: 8, .pixelFormat: kCVPixelFormatType_64RGBAHalf]) else { return nil }
        s.lock(options: [], seed: nil)
        let row = s.bytesPerRow, base = s.baseAddress
        px.p.withUnsafeBufferPointer { src in
            DispatchQueue.concurrentPerform(iterations: px.h) { y in
                let dst = (base + y * row).assumingMemoryBound(to: Float16.self)
                for i in 0..<(px.w * 4) { dst[i] = Float16(src[y * px.w * 4 + i]) }
            }
        }
        s.unlock(options: [], seed: nil)
        return s
    }

    /// Layers with a blend mode that lie on the layers under them in their group (most of what they draw, 90 %, over
    /// what those draw): on a plane of their own they blend with what is behind them. Decided once per document, on
    /// small bitmaps.
    private func blendsBehind(_ d: SceneDocument) -> Set<UUID> {
        if let known = blendLayers, Self.geometry(known.key) == Self.geometry(d) { return known.ids }
        var ids = Set<UUID>()
        let scale = 0.125
        let size = CGSize(width: (d.previewCanvas.width * scale).rounded(), height: (d.previewCanvas.height * scale).rounded())
        for (gi, g) in d.groups.enumerated() where g.visible && g.blendMode == .normal && !Self.isSystemGlass(d, gi) {
            for (li, l) in g.layers.enumerated() where l.visible && l.opacity > 0 && l.blendMode != .normal {
                let under = g.layers[..<li].indices.filter { g.layers[$0].visible && g.layers[$0].opacity > 0 }
                guard !under.isEmpty, let mine = Self.coverage(Self.plane(d, group: gi, layer: li), scale: scale, size: size) else { continue }
                var below = [Float](repeating: 0, count: mine.w * mine.h)
                for u in under {
                    guard let c = Self.coverage(Self.plane(d, group: gi, layer: u), scale: scale, size: size), c.w == mine.w, c.h == mine.h else { continue }
                    for p in below.indices { below[p] = max(below[p], c.p[p * 4 + 3]) }
                }
                var on: Float = 0, all: Float = 0
                for p in below.indices { let a = mine.p[p * 4 + 3]; all += a; on += a * below[p] }
                if all > 0, on / all >= 0.9 { ids.insert(l.id) }
            }
        }
        blendLayers = (d, ids)
        return ids
    }

    /// Where the plane's only layer is: its artwork drawn at its place, alpha only.
    private static func coverage(_ one: SceneDocument, scale: Double, size: CGSize) -> FloatPixels? {
        let d = one.forPreview()
        guard let g = d.groups.first, var l = g.layers.first else { return nil }
        l.opacity = 1
        var fill = Fill(kind: .solid)   // the shape, whatever its fill's own opacity
        fill.color = RGBA.white
        l.fill = fill
        guard let bitmap = Rasterizer.image(for: l, pixelScale: scale * g.scale) else { return nil }
        let f = d.frame(of: l, in: g)
        var px = FloatPixels(w: Int(size.width), h: Int(size.height))
        px.draw(bitmap, in: CGRect(x: f.minX * scale, y: size.height - f.maxY * scale, width: f.width * scale, height: f.height * scale))
        return px
    }

    /// A recipe rendered now: into an IOSurface for the view (and read back from it), or into a CGImage of its own.
    private func materialize(_ image: CIImage, size: CGSize, surface: Bool) -> (image: CIImage, surface: IOSurface?)? {
        if surface {
            guard let s = self.surface(image, size: size) else { return nil }
            return (CIImage(ioSurface: s, options: [.colorSpace: Rasterizer.extendedSRGB]), s)
        }
        guard let copy = ci.createCGImage(image, from: CGRect(origin: .zero, size: size), format: .RGBAh, colorSpace: Rasterizer.extendedSRGB) else { return nil }
        return (CIImage(cgImage: copy), nil)
    }

    /// A Core Image recipe rendered into an IOSurface of half floats, which Core Animation shows as it is.
    private func surface(_ image: CIImage, size: CGSize) -> IOSurface? {
        guard let s = IOSurface(properties: [.width: Int(size.width), .height: Int(size.height), .bytesPerElement: 8,
                                             .pixelFormat: kCVPixelFormatType_64RGBAHalf]) else { return nil }
        if let list = Rasterizer.extendedSRGB.copyPropertyList() { IOSurfaceSetValue(s, kIOSurfaceColorSpace, list) }
        let destination = CIRenderDestination(ioSurface: s)
        destination.colorSpace = Rasterizer.extendedSRGB
        destination.isFlipped = true
        do { try ci.startTask(toRender: image, from: CGRect(origin: .zero, size: size), to: destination, at: .zero).waitUntilCompleted() } catch { return nil }
        return s
    }

    /// The same, started and not waited for.
    private func startSurface(_ image: CIImage, size: CGSize) -> (IOSurface, CIRenderTask)? {
        guard let s = IOSurface(properties: [.width: Int(size.width), .height: Int(size.height), .bytesPerElement: 8,
                                             .pixelFormat: kCVPixelFormatType_64RGBAHalf]) else { return nil }
        if let list = Rasterizer.extendedSRGB.copyPropertyList() { IOSurfaceSetValue(s, kIOSurfaceColorSpace, list) }
        let destination = CIRenderDestination(ioSurface: s)
        destination.colorSpace = Rasterizer.extendedSRGB
        destination.isFlipped = true
        guard let task = try? replayCI.startTask(toRender: image, from: CGRect(origin: .zero, size: size), to: destination, at: .zero) else { return nil }
        return (s, task)
    }

    /// A plane's corners in Core Image's coordinates (y up): top left, top right, bottom left, bottom right.
    /// Plane i's corners on the screen (Core Image's y up), or those of its rect grown by `margin` canvas units.
    private func corners(plane i: Int, _ r: Request, margin m: Double = 0) -> [CGPoint] {
        let w = r.document.previewCanvas.width, h = r.document.previewCanvas.height
        return [(-m, -m), (w + m, -m), (-m, h + m), (w + m, h + m)].map { c in
            let p = r.projection.point(c.0, c.1, plane: i)
            return CGPoint(x: p.x, y: r.viewport.height - p.y)
        }
    }

    /// The planes composited as the camera sees them (headless checks).
    func picture(_ frame: Frame, _ r: Request) -> CGImage? {
        var image = stage(r)
        let slots = frame.slots.count == frame.images.count ? frame.slots : Array(frame.images.indices)
        let adding = frame.slots.count == frame.images.count ? Self.additiveSlots(r.document) : []
        for (plane, j) in zip(frame.images, slots) where !plane.extent.isEmpty { image = Self.lay(place(plane, plane: j, r), over: image, adding: adding.contains(j)) }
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

    /// What is behind plane i from the camera, in the plane's own pixels: each plane below, carried onto plane i
    /// along the view rays (plane j → screen → plane i is a homography, so four corners place it), over the stage.
    /// Drawn into the plane engine's own image (`ReusedBitmap`): a new one every frame leaked a frame's worth.
    private func behind(_ below: Frame, under i: Int, _ r: Request, size: CGSize, into canvas: ReusedBitmap) -> CGImage? {
        let d = r.backdropDetail, small = CGSize(width: (size.width * d).rounded(), height: (size.height * d).rounded())
        guard let out = behindImage(below, under: i, r, size: size, detail: d) else { return nil }
        // Handed over as it is: the renderer stretches the background over the plane (a quarter of the pixels to read
        // back and upload when composited at half the resolution).
        return canvas.draw(out, size: small, context: ci)
    }

    /// The same as a Core Image recipe, at a fraction of the plane's resolution: the stage and the planes below as
    /// the camera sees them (on the screen), with plane i's own quadrilateral on the screen rectified into the plane.
    /// (Carrying each plane below, and the stage's rectangle, straight onto plane i went wrong at steep angles: corners
    /// beyond plane i's horizon land on the half of its plane behind the camera, the quadrilateral folds, and Core
    /// Image drew nothing; glass showed only the stage's average colour, opaque.)
    private func behindImage(_ below: Frame, under i: Int, _ r: Request, size: CGSize, detail d: Double, margin: Double = 0) -> CIImage? {
        let grow = margin > 0 ? 1 + 2 * margin / max(r.document.previewCanvas.width, 1) : 1
        let small = CGSize(width: (size.width * d * grow).rounded(), height: (size.height * d * grow).rounded())
        var screen = stage(r)
        let adding = Self.additiveSlots(r.document)
        for (image, j) in zip(below.images, below.slots) where !image.extent.isEmpty {
            screen = Self.lay(place(image, plane: j, r), over: screen, adding: adding.contains(j))
        }
        let q = corners(plane: i, r, margin: margin)
        let f = CIFilter.perspectiveCorrection()
        f.inputImage = screen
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
    private let veil = CALayer()          // Clear and Tinted: the layers' planes, blended onto what is behind as one (arrangePlanes)
    private let veilBase = CALayer()
    /// Default and Dark: the residual plane (`ExplodedRenderer.updateResidual`), drawn over all the planes: whole while
    /// the stack lies flat as the canvas, gone once it is 30 % open.
    private let residualLayer: CALayer = {
        let l = CALayer()
        l.anchorPoint = .zero
        l.position = .zero
        l.contentsGravity = .resize
        l.isDoubleSided = true
        l.isHidden = true
        return l
    }()
    private var veiled = false
    private var veilFilter = ExplodedRenderer.iconBlend(.clear)
    private var adding = Set<UUID>()   // planes that add light (Plus Lighter): composited with plusL
    private var planes: [UUID: CALayer] = [:]
    private var mipmapped = Set<UUID>()   // planes that keep their texture: trilinear where it fits (filterPlanes)
    private var outlines: [UUID: CAShapeLayer] = [:]
    private var order: [UUID] = []                     // slot ids, bottom to top
    private var slots: [ExplodedRenderer.Slot] = []
    private var shownDocument: SceneDocument?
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
        veil.anchorPoint = .zero
        backdropLayer.contentsGravity = .resizeAspectFill
        backdropLayer.minificationFilter = .trilinear
        backdropLayer.isHidden = true
        // The stage is in the planes' layer, under them: the Clear blend (arrangePlanes) blends onto what that layer
        // holds, and with the stage beside it the planes beyond the plate had nothing to blend with.
        host.addSublayer(backdropLayer)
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
        veil.frame = host.bounds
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

    private func projection() -> ExplodeProjection? {
        guard let store, let camera else { return nil }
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
        let crowding = min(1, 5 / Double(max((slots.last?.depth ?? 1), 1)))
        return ExplodeProjection(canvas: canvas, k: k, center: center,
                                 yaw: camera.yaw * deg * t, pitch: camera.pitch * deg * t,
                                 spacing: camera.spacing * camera.zoom * crowding * t * k / max(apartK, 0.0001), depths: slots.map(\.depth),
                                 distance: 3.2 * max(canvas.width, canvas.height) * k)
    }

    private func storeChanged() {
        guard let store else { return }
        let d = store.document
        if d != shownDocument {
            shownDocument = d
            rebuildPlanes()
            requestRender(interactive: true)
        }
        layer?.backgroundColor = stage
        host.backgroundColor = stage
        if updateBackdrop() { requestRender(interactive: false) }   // glass shows the new picture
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
        // place: full-resolution glass, no replay, the residual plane again; 13 fps against a picture's 20.)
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
        guard let d = shownDocument else { return }
        slots = ExplodedRenderer.layout(of: d)
        let ids = slots.map(\.id)
        let nowAdding = ExplodedRenderer.additive(d)
        if nowAdding != adding, ids == order {
            adding = nowAdding
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            arrangePlanes()
            CATransaction.commit()
        }
        adding = nowAdding
        if ids != order {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (id, l) in planes where !ids.contains(id) { l.removeFromSuperlayer(); outlines[id]?.removeFromSuperlayer(); planes[id] = nil; outlines[id] = nil; mipmapped.remove(id) }
            for id in ids where planes[id] == nil {
                let l = CALayer()
                l.anchorPoint = .zero
                l.position = .zero
                l.contentsGravity = .resize
                l.magnificationFilter = .linear
                l.minificationFilter = .linear
                l.isDoubleSided = true
                let outline = CAShapeLayer()   // beside the plane, not in it: a live plane has a mask
                outline.fillColor = nil
                outline.anchorPoint = .zero
                outline.position = .zero
                planes[id] = l
                outlines[id] = outline
            }
            order = ids
            arrangePlanes()
            CATransaction.commit()
        }
        layoutPlanes()
    }

    /// The plane layers in order, bottom to top, each with its outline. Clear and Tinted (`veiled`): the layers' planes
    /// (encoded veils at an opacity, see ExplodedRenderer.renderMono) go into one layer over the plate, laid over each
    /// other on black, and that layer is blended onto the plate and the stage with the system's `clearIconBlendMode`,
    /// as the system blends an icon's content (each plane blended on its own, two layers on each other came out whiter
    /// than the icon). The planes keep their place: the veil layer covers the host exactly.
    private func arrangePlanes() {
        veil.frame = host.bounds
        veil.compositingFilter = veiled ? veilFilter : nil
        veil.removeFromSuperlayer()
        veilBase.frame = veil.bounds
        veilBase.backgroundColor = CGColor(gray: 0, alpha: 1)   // black: no veil; the planes lie over it, the layer is opaque
        for id in order {
            guard let plane = planes[id] else { continue }
            let inVeil = veiled && id != ExplodedRenderer.backgroundID
            // A plane that adds light (see ExplodedRenderer.additive): added to what is behind it from this view.
            let filter: String? = !veiled && adding.contains(id) ? "plusL" : nil
            if plane.compositingFilter as? String != filter { plane.compositingFilter = filter }
            if inVeil {
                if veil.superlayer == nil { host.addSublayer(veil); veil.addSublayer(veilBase) }
                veil.addSublayer(plane)
            } else {
                host.addSublayer(plane)
            }
        }
        host.addSublayer(residualLayer)   // over the planes
        for id in order { if let o = outlines[id] { host.addSublayer(o) } }   // above everything
    }

    private func layoutPlanes(_ given: ExplodeProjection? = nil) {
        guard let d = shownDocument, let p = given ?? projection() else { return }
        shownProjection = p
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, id) in order.enumerated() {
            guard let l = planes[id] else { continue }
            l.bounds = CGRect(origin: .zero, size: d.previewCanvas)
            l.transform = p.transform(plane: i)
            outlines[id]?.bounds = l.bounds
            outlines[id]?.transform = l.transform
        }
        residualLayer.bounds = CGRect(origin: .zero, size: d.previewCanvas)
        // Halfway up the stack: it is mostly the rim, which lies on the icon's outline, and every plane has that outline
        // at its own depth; on the top plane it floated twice as far off the lowest layers' edges as the stack opened.
        residualLayer.transform = p.transform(depth: (p.depths.last ?? 0) / 2)
        // Over the first part of the opening only: apart, its pieces float off the layers they belong to.
        residualLayer.opacity = Float(max(0, 1 - (camera?.amount ?? 1) / 0.3))
        filterPlanes()
        CATransaction.commit()
        updateOutlines()
    }

    /// Planes that keep their texture get mipmaps (trilinear): fine lines of a plane seen at an angle shimmered with
    /// linear filtering. Not from the views where Core Animation would shrink them far too much
    /// (`ExplodeProjection.mipmapsFit`). Planes rendered for every frame stay linear.
    private func filterPlanes() {
        guard let p = shownProjection else { return }
        let origin = convert(CGPoint.zero, to: nil)
        for (id, l) in planes {
            let filter: CALayerContentsFilter = mipmapped.contains(id) && p.mipmapsFit(l.transform, origin: origin) ? .trilinear : .linear
            if l.minificationFilter != filter { l.minificationFilter = filter }
        }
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
            outline.path = ShapeOutlines.shared.grownEdge(d, item, by: (ShapeOutlines.gap + width / 2) / stepped)
            outline.lineWidth = width / k
            outline.lineJoin = .round
            outline.fillColor = nil
            outline.strokeColor = on ? colors.selection : colors.hover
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

    /// With planes rendered for the view (glass), the planes move with the frame made for their view, not before it:
    /// moved at once, what their glass shows lagged their place by the render and slid against the planes around
    /// it (fine lines seen through glass jittered while turning). Without, or when no frame has come for 100 ms (a
    /// new resolution being prepared), they move at once.
    private var shownProjection: ExplodeProjection?
    private var waitingSince: Double?
    private var stalled = false
    private var syncsWithFrames: Bool { ready && lastFrame.dynamic > 0 && !stalled }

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
        guard let store, let d = shownDocument, let p = projection(), bounds.width > 1 else { return }
        let backing = window?.backingScaleFactor ?? 2
        // Plane pixels per canvas unit: the screen's, in steps so the planes' footprints and bitmaps stay cached. The
        // composite behind the planes is made at the same density.
        // Moving at full resolution, what live planes see behind them is composited at half of it (their glass blurs
        // and bends it anyway); the frame after the view stops has it whole.
        // From the stack apart (not the enter animation's larger flat planes, which would prepare every plane twice),
        // at most one plane pixel per canvas unit times the zoom: preparing a plane costs about its pixel count.
        let apart = fitScale() * 0.7 * (camera?.zoom ?? 1)
        let wanted = min(2, (camera?.zoom ?? 1), apart * backing)
        let target = Self.scaleSteps.first { $0 >= wanted * 0.95 } ?? 2
        // While the view moves the step stays where the movement began: a new step prepares (and measures) every plane
        // again, a second or more, and meanwhile the glass showed what it saw before (over a picture backdrop, the
        // wrong part of it while zooming). Core Animation scales the planes in between; the step follows once the view
        // has rested a little.
        if !interactive { heldScale = nil } else if heldScale == nil { heldScale = target }
        let scale = interactive ? heldScale ?? target : target
        let s = scale / max(p.k, 0.01)
        let stageRect = stagePicture.map { pic -> CGRect in
            let r = pictureRect() ?? BackdropPicture.fill(CGSize(width: pic.image.width, height: pic.image.height), in: bounds)
            return CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s)
        } ?? .zero
        renderer.schedule(.init(document: d, projection: p.scaled(s),
                                viewport: CGSize(width: (bounds.width * s).rounded(), height: (bounds.height * s).rounded()),
                                scale: scale, stage: stage, stageImage: stagePicture?.ci, stageRect: stageRect,
                                backdropDetail: interactive ? 0.5 : 1, parallel: interactive,
                                baked: interactive && LaunchEnvironment.values["VITRO_NOBAKE"] == nil, view: p, iconBackdrop: store.engine.iconBackdrop,
                                // The residual plane while the stack opens or closes, or once it rests (not every frame
                                // of an edit made with the stack open: the plane needs a pass of its own then).
                                residual: (camera?.amount ?? 1) < 1 || !interactive))   // VITRO_NOBAKE: live planes rendered every frame (comparison)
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
        let syncing = ready && frame.dynamic > 0 && !stalled
        lastFrame = frame
        waitingSince = nil
        if stalled { stalled = false }   // (this frame may be older than where the planes are now: not moved back)
        // (Not to the view of a frame made for another document: it may have fewer planes than this one.)
        else if syncing, let v = frame.view, v.depths.count == order.count { layoutPlanes(v) }
        frames += 1
        store?.explodedFrames += 1
        if SelfTest.arguments.contains("--exploded") {
            store?.explodedLog.append(String(format: "%.3f %.0f/%.0f/%.0f/%.0f/%.0f lat %.0f", frame.scale, frame.totalMs, frame.maskMs, frame.behindMs, frame.renderMs, frame.cutMs,
                                             (CFAbsoluteTimeGetCurrent() - frame.requestedAt) * 1000))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { if !ready, frame.documentKey == shownDocument { becomeReady() } }
        if frame.blended != veiled || frame.blended && frame.blendFilter != veilFilter {
            veiled = frame.blended
            veilFilter = frame.blendFilter
            arrangePlanes()
        }
        // (Another document's, or none: hidden, until this one's comes.)
        let residual = frame.documentKey == shownDocument ? frame.residual?.surface : nil
        residualLayer.isHidden = residual == nil
        if let residual, (residualLayer.contents as? IOSurface) !== residual { residualLayer.contents = residual }
        for (i, id) in frame.ids.enumerated() {
            guard let plane = planes[id] else { continue }
            // Only what changed: most planes keep their surface from frame to frame, and setting it again still makes
            // Core Animation take the layer in again.
            if let surface = frame.surfaces[i], (plane.contents as? IOSurface) !== surface {
                // A full-bleed image is not colours but the blend's inputs (one per channel): tagged as the window's own
                // space, Core Animation hands it over as it is. Tagged extended sRGB, it was matched to the display's
                // (Display P3), which mixed some of the white veil (red) into the darkening (green): planes beyond the
                // plate came out darker than the wallpaper.
                if frame.blended, id != ExplodedRenderer.backgroundID, let space = window?.colorSpace?.cgColorSpace ?? window?.screen?.colorSpace?.cgColorSpace,
                   let list = space.copyPropertyList() {
                    IOSurfaceSetValue(surface, kIOSurfaceColorSpace, list)
                }
                plane.contents = surface
                if frame.masks[i] == nil { mipmapped.insert(id) } else { mipmapped.remove(id) }
            }
            if let mask = frame.masks[i] {
                if let m = plane.mask {
                    if (m.contents as? IOSurface) !== mask { m.contents = mask }
                    if m.frame != plane.bounds { m.frame = plane.bounds }
                } else {
                    let m = CALayer()
                    m.anchorPoint = .zero
                    m.frame = plane.bounds
                    m.contentsGravity = .resize
                    m.contents = mask
                    plane.mask = m
                }
            } else if plane.mask != nil {
                plane.mask = nil
            }
        }
        filterPlanes()
        CATransaction.commit()
        if let stats = store?.stats {
            stats.renderMs = frame.renderMs
            stats.finalizeMs = frame.totalMs - frame.renderMs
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
        let slow = SelfTest.value("--slowanim").flatMap(Double.init) ?? 1   // checks: watch a transition slowly
        animation = ((c.yaw, c.pitch, c.amount), target, CACurrentMediaTime(), duration * slow, done)
    }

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
        for (i, id) in order.enumerated().reversed() where !slots[i].shadow {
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

/// 8-bit sRGB images over one buffer of their own that is drawn again in place, for a layer image that changes every
/// frame. The system's icon finaliser keeps one reference to every layer image it is handed and never lets it go
/// (measured headless: 4.3 MB more per render with a new 1024-pixel background each time; `leaks` lists those images as
/// root leaks), so a new bitmap each frame leaked: about 190 MB a second while a Clear exploded view with a refracting
/// layer turned. Each frame is a new image over the same pixels: the renderer keeps what it read by image (without the
/// legacy inset, the same image drawn again showed the first frame's stage behind every plane), and only the image
/// header is kept for good (no growth over 200 renders at 1024 px). Used by one thread at a time.
final class ReusedBitmap {
    private var buffer: UnsafeMutableRawPointer?
    private var size = CGSize.zero
    /// Buffers of earlier sizes: never freed, since the finaliser still holds images over them.
    private var retired: [UnsafeMutableRawPointer] = []

    func draw(_ picture: CIImage, size: CGSize, context: CIContext) -> CGImage? {
        let w = Int(size.width), h = Int(size.height)
        guard w > 0, h > 0 else { return nil }
        if size != self.size || buffer == nil {
            if let b = buffer { retired.append(b) }
            buffer = UnsafeMutableRawPointer.allocate(byteCount: w * 4 * h, alignment: 64)
            self.size = size
        }
        guard let buffer else { return nil }
        context.render(picture, toBitmap: buffer, rowBytes: w * 4, bounds: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: Rasterizer.sRGB)
        // A new image over the same pixels each time: the renderer keeps what it read by image (without the legacy
        // inset, the plane showed the stage of the first frame), and an image header a frame is all the finaliser keeps.
        guard let provider = CGDataProvider(dataInfo: nil, data: buffer, size: w * 4 * h, releaseData: { _, _, _ in }) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: Rasterizer.sRGB,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
