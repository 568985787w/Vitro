import AppKit
import QuartzCore

/// System Glass in an exported image. The canvas shows a System Glass group above every Icon Glass group as the
/// system's own layers over the render (the window server draws them); an export draws the same layers off screen
/// (`OffscreenLayers`), every group as one part of the scene's stack (`SceneDocument.stackParts`): each run of Icon
/// Glass groups rendered over the picture below it, each System Glass group drawn over it (`glassPiece`), as the
/// canvas draws the System Glass groups under Icon Glass groups.
@MainActor enum SystemGlassExport {
    /// Whether an export of `doc` has System Glass to draw: a scene's visible System Glass groups.
    static func applies(_ doc: SceneDocument) -> Bool {
        doc.icon == nil && SystemGlass.isAvailable && doc.groups.contains { $0.usesSystemGlass && $0.visible }
    }

    /// Renders `doc` at `scale` with `engine` (off the main thread), its System Glass drawn in: the image, on the main
    /// thread. Without System Glass, just the render. The system's presets are loaded and an iOS preset's simulator
    /// started first (the first start in a runtime takes seconds).
    static func render(_ doc: SceneDocument, scale: Double, engine: RenderEngine, completion: @escaping (CGImage?) -> Void) {
        guard applies(doc) else {
            engine.renderOnce(doc, scale: scale) { completion($0.image) }
            return
        }
        let go = { SimGlass.prepare(doc) { engine.renderOnce(doc, scale: scale, stack: doc.stackParts(all: true)) { completion($0.image) } } }
        let presets = SystemGlassPresets.shared
        if presets.presets.isEmpty { presets.load(then: go) } else { go() }
    }

    /// Only the glass of `doc`'s System Glass groups over `backdrop` (`scale` pixels per scene unit), drawn in the area
    /// they draw in: that piece, and where it goes in pixels (y down). The 3D view's planes, for every view: a full
    /// picture is several times the pixels. `size`: the picture's pixels (`scale` per unit), when the backdrop has
    /// fewer (it is stretched over it: the 3D view composites what is behind a plane at half detail while turning).
    /// `sim`: false skips the iOS helper (the caller already asked it, off the main thread: `simGlassJob`).
    static func glassPiece(_ doc: SceneDocument, scale: Double, over backdrop: CGImage, size: CGSize? = nil, passes: Int = 2,
                           sim: Bool = true) -> (image: CGImage, rect: CGRect)? {
        let size = size ?? CGSize(width: backdrop.width, height: backdrop.height)
        let k = CGFloat(scale)
        if sim, let job = simGlassJob(doc, k: k, size: size), let piece = job.draw(over: backdrop, size: size) { return piece }
        return macGlassJob(doc, k: k, size: size)?.draw(over: backdrop, size: size, passes: passes)
    }

    /// What `glassPiece` draws with the system's layers (macOS presets): every visible System Glass group's elements,
    /// area and values, and the piece's rect, read on the main thread; `MacGlassJob.draw` builds and renders the
    /// layers on any thread. nil when there is no glass in the picture.
    /// Where a piece may lie, in the picture's pixels: the picture; over a part of the canvas (`origin` not zero), the
    /// whole canvas, so that the piece is the one the whole picture gets (a piece cut to the part drew its glass a
    /// little differently all over: up to 5 levels on the iOS helper's). Outside the picture its backdrop is clear.
    private static func drawable(_ doc: SceneDocument, k: CGFloat, size: CGSize, origin: CGPoint) -> CGRect {
        guard origin != .zero else { return CGRect(origin: .zero, size: size) }
        let c = doc.previewCanvas
        return CGRect(x: -origin.x, y: -origin.y, width: (c.width * k).rounded(), height: (c.height * k).rounded())
    }

    /// `origin`: where the picture lies on the canvas (pixels; a part of it, `RenderEngine.region`).
    static func macGlassJob(_ doc: SceneDocument, k: CGFloat, size: CGSize, origin: CGPoint = .zero) -> MacGlassJob? {
        let o = doc.previewInset
        var glasses: [MacGlassJob.Glass] = []
        for (gi, g) in doc.groups.enumerated() where g.usesSystemGlass && g.visible {
            let elements = doc.systemGlassElements(group: gi, k: k) { r in
                CGRect(x: (r.minX + o) * k - origin.x, y: (r.minY + o) * k - origin.y, width: r.width * k, height: r.height * k)
            }
            let gs = CGFloat(g.glassSettings.glassScale)
            if let (area, local) = GlassElement.placed(elements, k: k, glassScale: gs) {
                glasses.append(.init(area: area, local: local, values: SystemGlassPresets.shared.shownValues(g.glassSettings, scene: doc), scale: gs))
            }
        }
        guard let first = glasses.first else { return nil }
        let rect = glasses.dropFirst().reduce(first.area) { $0.union($1.area) }.intersection(drawable(doc, k: k, size: size, origin: origin)).integral
        guard !rect.isEmpty else { return nil }
        return MacGlassJob(glasses: glasses, rect: rect, k: k, params: SystemGlassPresets.shared.params)
    }

    /// `glassPiece` for a scene whose System Glass group is an iOS one with its helper ready: what to ask the helper
    /// for (`SimGlassJob.draw`, on any thread). nil otherwise (a helper not ready yet is started, and the macOS preset
    /// of the same name draws meanwhile; `SimGlassClient.changed` says when it is).
    static func simGlassJob(_ doc: SceneDocument, k: CGFloat, size: CGSize, origin: CGPoint = .zero) -> SimGlassJob? {
        let o = doc.previewInset
        guard let gi = doc.groups.firstIndex(where: { $0.usesSystemGlass && $0.visible }),
              let (request, client) = doc.simGlass(group: gi, settings: doc.groups[gi].glassSettings,
                                                   offset: CGPoint(x: o - origin.x / k, y: o - origin.y / k)) else { return nil }
        guard client.isReady else { SimGlassJob.noteMiss(); return nil }
        let rect = request.area(k: k).intersection(drawable(doc, k: k, size: size, origin: origin)).integral
        guard !rect.isEmpty else { return nil }
        return SimGlassJob(request: request.offsetBy(dx: -rect.minX / k, dy: -rect.minY / k), client: client, rect: rect, k: k)
    }
}

/// The macOS System Glass of a piece (`SystemGlassExport.macGlassJob`): drawn by the system's layers in a tree of the
/// calling thread's own, off screen. The render queue draws it, not the main thread (10–15 ms a frame while the light
/// turns, which the main thread's events waited behind).
struct MacGlassJob: @unchecked Sendable {
    struct Glass { let area: CGRect; let local: [GlassElement]; let values: [String: GlassValue]; let scale: CGFloat }
    let glasses: [Glass]
    let rect: CGRect
    let k: CGFloat
    let params: [String: GlassParam]

    /// The glass over the piece of `backdrop` (stretched over `size`) it draws in, or nil.
    func draw(over backdrop: CGImage, size: CGSize, passes: Int) -> (image: CGImage, rect: CGRect)? {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: rect.size)
        root.isGeometryFlipped = true
        let content = CALayer()   // the full picture's pixels, moved so the piece is at the root's origin
        content.frame = CGRect(x: -rect.minX, y: -rect.minY, width: size.width, height: size.height)
        root.addSublayer(content)
        // Only the backdrop's pixels under the piece (and a little around, for the stretch's filtering): the layers
        // render the root's size anyway, and a full picture was uploaded and converted per frame of a drag.
        let picture = CALayer()
        let sx = CGFloat(backdrop.width) / size.width, sy = CGFloat(backdrop.height) / size.height
        let src = CGRect(x: rect.minX * sx, y: rect.minY * sy, width: rect.width * sx, height: rect.height * sy)
            .insetBy(dx: -2, dy: -2).integral.intersection(CGRect(x: 0, y: 0, width: backdrop.width, height: backdrop.height))
        if let cut = backdrop.cropping(to: src) {
            picture.frame = CGRect(x: src.minX / sx, y: src.minY / sy, width: src.width / sx, height: src.height / sy)
            picture.contents = cut
        } else {
            picture.frame = CGRect(origin: .zero, size: size)
            picture.contents = backdrop
        }
        picture.contentsGravity = .resize
        content.addSublayer(picture)
        for glass in glasses {
            let layer = SystemGlassLayer(offscreen: true)
            layer.anchorPoint = .zero
            content.addSublayer(layer)
            layer.apply(frame: glass.area, elements: glass.local, values: glass.values, k: k, params: params, glassScale: glass.scale)
        }
        CATransaction.commit()
        let space = backdrop.colorSpace ?? CGColorSpace(name: CGColorSpace.extendedSRGB)!
        return OffscreenLayers.render(root, size: rect.size, space: CGColorSpaceCreateExtended(space) ?? space, passes: passes).map { ($0, rect) }
    }
}

/// An iOS System Glass piece to ask the helper for: the glass (placed in the piece), the piece's rect in the picture's
/// pixels (y down). `draw` waits for the helper, so the render queue calls it, not the main thread (a drag's frames
/// waited there 20–50 ms each).
struct SimGlassJob: @unchecked Sendable {
    /// iOS glass that should have been drawn and was not (its helper not ready, or no answer in time): macOS's preset
    /// of the same name stood in. The canvas lives with that for a moment; a video export (`VideoExporter`) counts
    /// these around each frame and stops rather than mix the two.
    static var misses: Int { missLock.withLock { missCount } }
    static func noteMiss() { missLock.withLock { missCount += 1 } }
    private static let missLock = NSLock()
    nonisolated(unsafe) private static var missCount = 0

    let request: SimGlassRequest
    let client: SimGlassClient
    let rect: CGRect
    let k: CGFloat

    /// The glass over the piece of `backdrop` (stretched over `size`) it draws in, or nil.
    /// `data`: the backdrop's pixels if already read (`GlassPixels`).
    func draw(over backdrop: CGImage, data: CFData? = nil, size: CGSize) -> (image: CGImage, rect: CGRect)? {
        guard let res = drawOrPatch(over: backdrop, data: data, size: size, patchDirect: false), let piece = res.piece else { return nil }
        return (piece, rect)
    }

    /// As `draw`, optionally patching `backdrop` directly from the helper's shared output `IOSurface` when `patchDirect`
    /// is true (skipping the piece `Data` copy, row flip and `CGImage` wrapper).
    func drawOrPatch(over backdrop: CGImage, data: CFData? = nil, size: CGSize, patchDirect: Bool) -> (patched: CGImage?, piece: CGImage?, rect: CGRect)? {
        let w = Int(rect.width), h = Int(rect.height)
        guard w > 0, h > 0 else { return nil }
        let tlog = LaunchEnvironment.values["VITRO_GLASSTIME"] != nil
        let t0 = CACurrentMediaTime()
        let same = backdrop.width == Int(size.width) && backdrop.height == Int(size.height)
        let fill: (UnsafeMutableRawPointer, Int) -> Bool = { base, bpr in
            let tf = CACurrentMediaTime()
            let ok: Bool
            if GlassPixels.filling, same,
               GlassPixels.backdrop(backdrop, data: data, rect: rect, into: base, dstBytesPerRow: bpr, w: w, h: h) {
                ok = true
            } else if let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr, space: SimGlassClient.srgb,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                // `base` may be the helper's shared input surface, which still holds the last picture: drawing over
                // it would leave that showing wherever the backdrop is transparent.
                ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
                self.fill(ctx, from: backdrop, size: size)
                ok = true
            } else {
                ok = false
            }
            if tlog { print(String(format: "    fill %.1f ms", (CACurrentMediaTime() - tf) * 1000)) }
            return ok
        }
        let onOutput: ((IOSurfaceRef, Int, Int) -> CGImage?)? = patchDirect && same && GlassPixels.patching
            ? { surface, sw, sh in GlassPixels.patch(backdrop, data: data, surface: surface, w: sw, h: sh, flipped: true, at: rect) }
            : nil
        guard let res = client.drawDirect([request], w: w, h: h, k: k, timeout: 2, fill: fill, onOutput: onOutput) else { return nil }
        if tlog { print(String(format: "    helper round trip %.1f ms", (CACurrentMediaTime() - t0) * 1000)) }
        return (res.patched, res.piece, rect)
    }

    /// The piece's backdrop: `backdrop` (stretched over `size`) under `rect`, into `ctx` (the piece's pixels).
    private func fill(_ ctx: CGContext, from backdrop: CGImage, size: CGSize) {
        ctx.interpolationQuality = .medium
        // Only the backdrop's pixels under the piece (a little more for the stretch's filtering), not all of it per frame.
        let sx = CGFloat(backdrop.width) / size.width, sy = CGFloat(backdrop.height) / size.height
        let src = CGRect(x: rect.minX * sx, y: rect.minY * sy, width: rect.width * sx, height: rect.height * sy)
            .insetBy(dx: -2, dy: -2).integral.intersection(CGRect(x: 0, y: 0, width: backdrop.width, height: backdrop.height))
        if let cut = backdrop.cropping(to: src) {
            // `src` in the piece's pixels, y up.
            let x = src.minX / sx - rect.minX, top = src.minY / sy - rect.minY
            let dh = src.height / sy
            SimGlassClient.drawClipped(cut, in: CGRect(x: x, y: rect.height - top - dh, width: src.width / sx, height: dh), into: ctx)
        } else {
            SimGlassClient.drawClipped(backdrop, in: CGRect(x: -rect.minX, y: rect.maxY - size.height, width: size.width, height: size.height), into: ctx)
        }
    }
}
