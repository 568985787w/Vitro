import AppKit
import CoreImage
import CoreVideo
import IOSurface
import GlassRenderer
import simd

struct RenderedFrame {
    var image: CGImage?
    var pixelSize: CGSize
    var finalizeMs = 0.0
    var renderMs = 0.0
    var finishedAt = 0.0   // CFAbsoluteTime when rendering ended
    var requestedAt = 0.0  // when the document state in this frame was scheduled
    var startedAt = 0.0    // when the render queue picked it up
    var crossings: [CrossingMarker] = []   // canvas units
    var supersample = 1                     // rendered at this many times the pixels, then averaged down
    var document: SceneDocument?            // what the render queue was handed for it (`schedule`)
    var surface: IOSurface?                 // `image` for the canvas layer (see RenderEngine.surface)
    /// The part of the canvas `image` shows (render pixels, y down), when only that part was rendered
    /// (`RenderEngine.region`); nil: all of it. `pixelSize` is the whole canvas's either way.
    var region: CGRect?
    /// A whole frame at a lower resolution, for the canvas to show around a part while it pans (`schedule(base:)`).
    var base = false
}

/// What is behind an icon on the canvas (in canvas units), for Clear and Tinted: there the system's glass plate
/// refracts and blurs it (`GRScene.backdrop`), as on the desktop.
struct IconBackdrop: Equatable {
    var color: CGColor                     // a solid backdrop, and the picture's surroundings
    var checker: (size: CGFloat, origin: CGPoint)?   // checkerboard: square size and a square corner, canvas units
    var picture: CGImage?
    var pictureRect = CGRect.zero          // where the picture lies, canvas units
    var space: CGColorSpace?               // the window's: Clear is blended there (see GRScene.compositingSpace)

    static func == (a: IconBackdrop, b: IconBackdrop) -> Bool {
        a.color == b.color && a.space?.name == b.space?.name && a.checker?.size == b.checker?.size && a.checker?.origin == b.checker?.origin
            && a.picture === b.picture && (a.picture == nil || a.pictureRect == b.pictureRect)
    }
}

/// Renders scenes on a background queue. Requests only replace the latest pending state, and the
/// queue moves straight on to it after each frame, so rendering never waits for the main thread.
final class RenderEngine {
    private let queue = DispatchQueue(label: "glass.render", qos: .userInteractive)
    private let lock = NSLock()
    private var running = false                 // guarded by lock
    private struct Request {
        var document: SceneDocument, scale: Double, supersample: Int, requestedAt: Double, slot: Int, stack: [StackPart]
        var region: CGRect?, base: Bool
    }
    private var pending: Request?   // guarded by lock
    /// The stack's parts last drawn (render queue only): a part drawn over the same picture as last time is not drawn
    /// again (an edit above leaves the parts below as they were).
    private var stackCache: [(part: StackPart, scale: Double, epoch: Int, input: CGImage?, frame: RenderedFrame, region: CGRect?)] = []
    private var stackEpoch = 0   // guarded by lock; `forgetStack`
    private var undelivered: RenderedFrame?         // guarded by lock; newest frame not yet shown
    // Layer bitmaps and the drawn part of SVG bitmaps (pixels), one set for preview frames and one for supersampled
    // still frames, so that switching between the two does not re-rasterize everything. Render queue only.
    // A third set for the frames while a backdrop moves (`schedule(slot: 2)`), at the screen's resolution between still
    // frames at the render scale: with one set, each switch drew every layer again and the live Clear render started
    // over (about 110 ms when a pan started, 130 when it stopped). A fourth for the canvas's base frames (`schedule(base:)`).
    private var caches: [[String: CGImage]] = [[:], [:], [:], [:]]
    private var rectCaches: [[String: CGRect]] = [[:], [:], [:], [:]]
    private var slot = 0
    private var cache: [String: CGImage] { get { caches[slot] } set { caches[slot] = newValue } }
    private var contentRects: [String: CGRect] { get { rectCaches[slot] } set { rectCaches[slot] = newValue } }
    var onFrame: ((RenderedFrame) -> Void)?      // called on the main thread
    /// Minimum time between render starts (0 = as fast as changes arrive). Measured: capping at 60 fps made
    /// each frame slower (8 → 15 ms) and latency worse (11 → 20 ms), because the GPU clocks down while it
    /// waits between frames. Kept at 0; `--cap N` in the self-test re-runs the experiment.
    var minFrameInterval = 0.0
    private var lastStart = 0.0                  // render queue only
    private let fader = FadeCompositor()         // render queue only
    private let displayQueue = DispatchQueue(label: "glass.display", qos: .userInteractive)
    private let crossings = CrossingCompositor() // render queue only
    /// The exploded view's planes: what is behind a plane, seen from the camera and mapped back onto it, replaces the
    /// canvas background (and an icon's plate, and the Clear/Tinted rule that an icon has no background group).
    var backgroundOverride: CGImage?
    /// The part of the canvas to render (render pixels, y down; nil: all of it): the canvas zoomed in renders what it
    /// shows and a margin, a frame then the size of that part. A background override is then that part's too.
    /// Render queue only (set by `drain` for one frame).
    var region: CGRect?
    /// What is behind the icon on the canvas (set on the main thread). Clear and Tinted icons are then drawn as the
    /// system shows them, its glass plate over this backdrop, instead of the flat render's grey plate. Exports and
    /// engines without one render flat, as ictool does.
    var iconBackdrop: IconBackdrop? {
        get { lock.lock(); defer { lock.unlock() }; return _iconBackdrop }
        set { lock.lock(); if _iconBackdrop != newValue { _iconBackdrop = newValue; backdropSerial += 1 }; lock.unlock() }
    }
    private var _iconBackdrop: IconBackdrop?   // guarded by lock
    private var backdropSerial = 0             // guarded by lock; tells kept renders over another backdrop apart
    private var exporting = false              // render queue only: renderOnce draws flat
    /// Clear and Tinted as the renderer's full-bleed image (see `GRScene.fullBleed`): the exploded view's planes, which
    /// Core Animation blends onto what is behind them with the system's Clear blend mode.
    var fullBleed = false
    private var drawnBackdrop: (backdrop: IconBackdrop, reach: CGRect, size: CGSize, image: CGImage)?   // render queue only
    private var smallPicture: (source: CGImage, image: CGImage)?   // render queue only
    private let scaledLock = NSLock()
    private var scaled: (source: CGImage, color: CGColor, size: CGSize, image: CGImage)?   // guarded by scaledLock
    private var scaling: (source: CGImage, size: CGSize)?   // guarded by scaledLock: being drawn
    private var lastPictureSize: CGSize?   // render queue only
    private static let scaleQueue = DispatchQueue(label: "glass.backdrop", qos: .userInitiated)
    /// The steps an icon renders with on top of the document's: plate (0x1: the composited icon path, which also gives
    /// the glass its darker edges and stronger refraction), rim highlights (0x2), rim dark edges (0x4), icon mask
    /// (0x800). 0 renders an icon as a plain scene. The exploded view's planes use 0x801 (no rim on every plane).
    var iconSteps = 0x807
    /// When the latest `schedule` came (a frame's `requestedAt` from then on is of that scene or a later one).
    private(set) var lastScheduledAt = 0.0
    /// Nothing rendering or waiting to.
    var isIdle: Bool { lock.lock(); defer { lock.unlock() }; return !running }

    /// `supersample` as in `render`; `slot` 2 keeps the bitmaps apart from the other frames' (see `caches`).
    /// `stack`: a scene's parts (`SceneDocument.stackParts`), drawn one over another instead of `document` rendered once.
    /// `region`: only that part of the canvas (render pixels at `scale`, y down; a scene's, not an icon's), as the canvas
    /// zoomed in shows it (`RenderedFrame.region`). `base`: a whole frame for the canvas to show around such parts, its
    /// bitmaps kept apart (slot 3).
    func schedule(_ document: SceneDocument, scale: Double, supersample: Int = 1, slot: Int = 0, stack: [StackPart] = [],
                  region: CGRect? = nil, base: Bool = false) {
        lock.lock()
        let now = CFAbsoluteTimeGetCurrent()
        pending = Request(document: document, scale: scale, supersample: supersample, requestedAt: now, slot: base ? 3 : slot,
                          stack: stack, region: supersample > 1 || base ? nil : region, base: base)
        lastScheduledAt = now
        let start = !running
        running = true
        lock.unlock()
        if start { queue.async { self.drain() } }
    }

    /// Renders until nothing is pending. Each frame in an autorelease pool of its own: the loop does not return while
    /// changes keep coming, and what a frame left autoreleased (the renderer's Metal work, its surfaces) was freed only
    /// when it did: turning the light for 10 s grew the app by 12 GB (Default) to 30 GB (Clear).
    private func drain() {
        while true {
            let more: Bool = autoreleasepool {
                // Pace: wait out the rest of the frame interval before picking up work, so whatever arrives
                // meanwhile replaces the pending state and only the newest one is rendered.
                if minFrameInterval > 0 {
                    let wait = lastStart + minFrameInterval - CFAbsoluteTimeGetCurrent()
                    if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                }
                lock.lock()
                guard let r = pending else { running = false; lock.unlock(); return false }
                pending = nil
                lock.unlock()
                let (document, scale, supersample, stack) = (r.document, r.scale, r.supersample, r.stack)
                lastStart = CFAbsoluteTimeGetCurrent()
                slot = supersample > 1 ? 0 : r.slot
                region = document.icon == nil ? r.region : nil
                var frame = stack.isEmpty ? render(document, scale: scale, cached: true, supersample: supersample)
                                          : renderStack(stack, scale: scale, cached: true)
                if stack.isEmpty { stackCache = [] }
                // (What the image covers: the part as `renderFrame` cuts it; all of it is no part.)
                let whole = CGRect(origin: .zero, size: frame.pixelSize)
                frame.region = region.map { $0.integral.intersection(whole) }.flatMap { $0.isEmpty || $0 == whole ? nil : $0 }
                frame.base = r.base
                region = nil
                slot = 0
                frame.finishedAt = CFAbsoluteTimeGetCurrent()
                frame.requestedAt = r.requestedAt
                frame.startedAt = lastStart
                frame.document = document
                deliver(frame)
                return true
            }
            if !more { return }
        }
    }

    /// A scene's parts (`SceneDocument.stackParts`) drawn bottom to top, each over the picture of the ones below: Icon
    /// Glass parts by the renderer with that picture as their background, System Glass parts by the system's layers or
    /// an iOS simulator (`ExplodedRenderer.systemGlass`, which draws on the main thread: this waits for it there).
    /// `cached`: a part drawn over the same picture as last time is taken as it was (`stackCache`). The frame is the
    /// last Icon Glass part's, its image the whole picture, its crossings all the parts'.
    /// VITRO_STACKTIME=1: each part's time printed as the stack is drawn (a debugging aid).
    static let stackTime = LaunchEnvironment.values["VITRO_STACKTIME"] != nil
    func renderStack(_ parts: [StackPart], scale: Double, cached: Bool) -> RenderedFrame {
        lock.lock(); let epoch = stackEpoch; lock.unlock()
        var picture: CGImage?
        var frame = RenderedFrame(pixelSize: .zero)
        var crossings: [CrossingMarker] = []
        var kept: [(part: StackPart, scale: Double, epoch: Int, input: CGImage?, frame: RenderedFrame, region: CGRect?)] = []
        let saved = backgroundOverride
        defer { backgroundOverride = saved }
        for (i, part) in parts.enumerated() {
            if cached, i < stackCache.count, stackCache[i].part == part, stackCache[i].scale == scale, stackCache[i].epoch == epoch,
               stackCache[i].input === picture, stackCache[i].region == region {
                let hit = stackCache[i]
                kept.append(hit)
                if case .icon = part { frame = hit.frame; crossings += hit.frame.crossings }
                picture = hit.frame.image
                continue
            }
            let input = picture
            var drawn: RenderedFrame
            let partStart = CFAbsoluteTimeGetCurrent()
            defer { if Self.stackTime { print(String(format: "  stack part %d: %.1f ms", i, (CFAbsoluteTimeGetCurrent() - partStart) * 1000)) } }
            switch part {
            case .icon(let d) where i == 0 && saved == nil && Self.bareMovie(d):
                // The movie alone, as the renderer would hand it back (VITRO_MOVIEPART=renderer: through it, to compare).
                let whole = CGSize(width: (d.canvasWidth * scale).rounded(), height: (d.canvasHeight * scale).rounded())
                let area = region.map { $0.integral.intersection(CGRect(origin: .zero, size: whole)) }.flatMap { $0.isEmpty ? nil : $0 }
                let movie = area.map { a in
                    Rasterizer.backgroundPart(d.background, canvas: d.canvas, pixelScale: scale, area: a) {
                        Rasterizer.background(d.background, canvas: d.canvas, pixelScale: scale)
                    }
                } ?? Rasterizer.background(d.background, canvas: d.canvas, pixelScale: scale)
                drawn = RenderedFrame(image: movie, pixelSize: whole)
                frame = drawn
            case .icon(let d):
                backgroundOverride = input ?? saved
                drawn = autoreleasepool { render(d, scale: scale, cached: cached) }
                crossings += drawn.crossings
                frame = drawn
            case .system(let d):
                drawn = frame
                // (Over a part of the canvas: the glass moved by as much, `region`'s origin.)
                drawn.image = input.flatMap { b in autoreleasepool { ExplodedRenderer.systemGlass(d, over: b, scale: scale, origin: region?.integral.origin ?? .zero) } } ?? input
                drawn.crossings = []
            }
            picture = drawn.image
            // VITRO_DUMPPARTS=dir: each part's output, raw (n<count>-part<i>-<w>x<h>-<rowbytes>.raw, for rawdiff).
            if let dir = LaunchEnvironment.values["VITRO_DUMPPARTS"], let img = picture, let data = img.dataProvider?.data {
                Self.partDumps += 1
                FileManager.default.createFile(atPath: "\(dir)/n\(Self.partDumps)-part\(i)-\(img.width)x\(img.height)-\(img.bytesPerRow).raw", contents: data as Data)
            }
            kept.append((part, scale, epoch, input, drawn, region))
        }
        if cached { stackCache = kept }
        frame.image = picture
        frame.crossings = crossings
        if let picture, region == nil { frame.pixelSize = CGSize(width: picture.width, height: picture.height) }   // (a part: the canvas's still)
        return frame
    }

    /// A stack's first part that is only a movie background (no group shown on it, a canvas): its frame is what the renderer gives back for it, so it is used as it is. A new frame came every time and
    /// went through the renderer for nothing: 5 ms of the 27 a frame of five parts took at 1440 × 810 (2026-12-04).
    static func bareMovie(_ d: SceneDocument) -> Bool {
        guard moviePart, d.icon == nil, d.background.kind == .video, d.background.videoPath != nil else { return false }
        return !d.groups.contains { $0.visible }
    }
    static let moviePart = LaunchEnvironment.values["VITRO_MOVIEPART"] != "renderer"

    /// The stack's parts are drawn again, all of them (an iOS simulator became ready: its glass replaces the macOS
    /// preset drawn meanwhile).
    nonisolated(unsafe) static var partDumps = 0   // VITRO_DUMPPARTS's count
    func forgetStack() {
        lock.lock(); stackEpoch += 1; lock.unlock()
    }

    /// Hands a frame to the main thread. If the previous one has not been picked up yet, it is replaced. On the way
    /// the image is copied into an IOSurface for the canvas (`surface`) on a queue of its own, so the next render
    /// starts meanwhile.
    private func deliver(_ frame: RenderedFrame) {
        guard LaunchEnvironment.values["VITRO_RAWFRAMES"] == nil else { return post(frame) }   // A/B timing
        displayQueue.async {
            var shown = frame
            shown.surface = frame.image.flatMap(Self.surface)
            self.post(shown)
        }
    }

    /// The renderer's images are RGBA half floats in extended sRGB. As a CGImage, Core Animation cannot use that as
    /// layer contents: it redrew each frame on the main thread while committing (`CA::Render::create_image_by_rendering`,
    /// about a third of the main thread while dragging, and most of the stalls). An IOSurface of the same half floats
    /// ('RGhA', tagged extended sRGB) it takes as it is, so the frame is copied, not converted: one memcpy per row.
    /// (Redrawing it as 8-bit Display P3 here instead worked too, but colour-matching each pixel took longer than a
    /// frame.)
    static func surface(_ image: CGImage) -> IOSurface? { surface(image, into: nil) }

    /// The same into `old`, if it has the size (nothing may read it any more).
    static func surface(_ image: CGImage, into old: IOSurface?) -> IOSurface? {
        if let existing = VideoFrames.surface(of: image) { return existing }
        guard image.bitsPerComponent == 16, image.bitsPerPixel == 64, image.bitmapInfo.contains(.floatComponents),
              image.alphaInfo == .premultipliedLast, let data = image.dataProvider?.data, let space = image.colorSpace,
              let surface = old?.width == image.width && old?.height == image.height && old?.bytesPerElement == 8 ? old
                  : IOSurface(properties: [.width: image.width, .height: image.height, .bytesPerElement: 8, .pixelFormat: kCVPixelFormatType_64RGBAHalf]) else { return nil }
        surface.lock(options: [], seed: nil)
        let rowBytes = image.width * 8, dst = surface.baseAddress, src = CFDataGetBytePtr(data)!
        let dstStride = surface.bytesPerRow, srcStride = image.bytesPerRow, h = image.height
        if h >= 128 {
            let chunks = 8
            let rowsPerChunk = (h + chunks - 1) / chunks
            DispatchQueue.concurrentPerform(iterations: chunks) { c in
                let y0 = c * rowsPerChunk, y1 = min(y0 + rowsPerChunk, h)
                guard y0 < y1 else { return }
                if dstStride == rowBytes && srcStride == rowBytes {
                    memcpy(dst + y0 * rowBytes, src + y0 * rowBytes, (y1 - y0) * rowBytes)
                } else {
                    for y in y0..<y1 { memcpy(dst + y * dstStride, src + y * srcStride, rowBytes) }
                }
            }
        } else if dstStride == rowBytes && srcStride == rowBytes {
            memcpy(dst, src, rowBytes * h)
        } else {
            for y in 0..<h { memcpy(dst + y * dstStride, src + y * srcStride, rowBytes) }
        }
        surface.unlock(options: [], seed: nil)
        if let list = space.copyPropertyList() { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, list) }
        return surface
    }

    /// The parts of a frame's surface lighter than white cut as the window server cuts them (each channel in Display P3).
    /// It doesn't cut a layer that is fading, nor any while another in the window is for HDR (a Clear icon's): a Default
    /// icon's highlights, up to 1.086, lit up as a fade began and went dark at its end.
    static func cutAtWhite(_ s: IOSurface) -> IOSurface {
        guard s.pixelFormat == kCVPixelFormatType_64RGBAHalf,
              let out = IOSurface(properties: [.width: s.width, .height: s.height, .bytesPerElement: 8, .pixelFormat: kCVPixelFormatType_64RGBAHalf]) else { return s }
        s.lock(options: .readOnly, seed: nil)
        out.lock(options: [], seed: nil)
        let from = s.baseAddress, to = out.baseAddress, (a, b, w) = (s.bytesPerRow, out.bytesPerRow, s.width)
        DispatchQueue.concurrentPerform(iterations: s.height) { y in
            memcpy(to + y * b, from + y * a, w * 8)
            cutRow(to + y * b, w)
        }
        out.unlock(options: [], seed: nil)
        s.unlock(options: .readOnly, seed: nil)
        if let space = IOSurfaceCopyValue(s, kIOSurfaceColorSpace) { IOSurfaceSetValue(out, kIOSurfaceColorSpace, space) }
        return out
    }

    /// The same for a render as it comes (half floats; any other image stays as it is).
    static func cutAtWhite(_ image: CGImage) -> CGImage {
        guard image.bitsPerComponent == 16, image.bitsPerPixel == 64, image.bitmapInfo.contains(.floatComponents), image.alphaInfo == .premultipliedLast,
              let space = image.colorSpace, let data = image.dataProvider?.data, CFDataGetLength(data) >= image.bytesPerRow * image.height,
              let out = CFDataCreateMutableCopy(nil, 0, data), let to = CFDataGetMutableBytePtr(out) else { return image }
        let row = image.bytesPerRow, w = image.width
        DispatchQueue.concurrentPerform(iterations: image.height) { cutRow(UnsafeMutableRawPointer(to) + $0 * row, w) }
        guard let provider = CGDataProvider(data: out) else { return image }
        return CGImage(width: w, height: image.height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: row, space: space, bitmapInfo: image.bitmapInfo,
                       provider: provider, decode: nil, shouldInterpolate: image.shouldInterpolate, intent: image.renderingIntent) ?? image
    }

    /// A row of `w` half-float pixels in extended sRGB.
    private static func cutRow(_ row: UnsafeMutableRawPointer, _ w: Int) {
        // Linear sRGB → linear P3 and back (its rows sum to 1 and none is negative: no part under 1 in sRGB is over 1 in P3).
        let toP3 = simd_float3x3(rows: [SIMD3(0.8224620, 0.1775380, 0), SIMD3(0.0331942, 0.9668058, 0), SIMD3(0.0170826, 0.0723974, 0.9105199)])
        let toSRGB = toP3.inverse
        func linear(_ v: Float) -> Float { let a = abs(v); return copysign(a <= 0.04045 ? a / 12.92 : powf((a + 0.055) / 1.055, 2.4), v) }
        func encoded(_ v: Float) -> Float { let a = abs(v); return copysign(a <= 0.0031308 ? a * 12.92 : 1.055 * powf(a, 1 / 2.4) - 0.055, v) }
        func each(_ v: SIMD3<Float>, _ f: (Float) -> Float) -> SIMD3<Float> { SIMD3(f(v.x), f(v.y), f(v.z)) }
        let p = row.assumingMemoryBound(to: Float16.self)
        for x in stride(from: 0, to: w * 4, by: 4) where p[x] > 1 || p[x + 1] > 1 || p[x + 2] > 1 {
            let p3 = toP3 * each(SIMD3(Float(p[x]), Float(p[x + 1]), Float(p[x + 2])), linear)
            let cut = each(toSRGB * simd_min(p3, SIMD3(repeating: 1)), encoded)
            (p[x], p[x + 1], p[x + 2]) = (Float16(cut.x), Float16(cut.y), Float16(cut.z))
        }
    }

    private func post(_ frame: RenderedFrame) {
        lock.lock()
        let post = undelivered == nil
        undelivered = frame
        lock.unlock()
        guard post else { return }
        DispatchQueue.main.async {
            self.lock.lock()
            let latest = self.undelivered
            self.undelivered = nil
            self.lock.unlock()
            if let latest { self.onFrame?(latest) }
        }
    }

    /// One-off render (export). Does not disturb the live preview's bitmap cache.
    /// `stack`: a scene's parts drawn one over another instead (`SceneDocument.stackParts`, for an export: SystemGlassExport).
    func renderOnce(_ document: SceneDocument, scale: Double, stack: [StackPart] = [], completion: @escaping (RenderedFrame) -> Void) {
        queue.async {
            self.exporting = true
            let frame = stack.isEmpty ? self.render(document, scale: scale, cached: false) : self.renderStack(stack, scale: scale, cached: false)
            self.exporting = false
            DispatchQueue.main.async { completion(frame) }
        }
    }

    /// `supersample` k renders k times the pixels each way and averages them down (up to 4096 × 4096 rendered pixels;
    /// beyond that the frame is rendered as is). Nothing renders this way now: it was for isolated rim-light specks and
    /// soft small sizes, both from the renderer's old layer inset (see GlassRenderer), and ictool does not supersample.
    /// Kept for comparisons (`--iconcheck --ss n`).
    func render(_ document: SceneDocument, scale: Double, cached: Bool, supersample: Int = 1) -> RenderedFrame {
        // Groups with generations of their own (a scene's, `GroupModel.generation`): one part per generation, each over
        // the one below; all of one generation: that generation.
        if document.icon == nil {
            let parts = document.generationParts
            if !parts.isEmpty { return renderStack(parts, scale: scale, cached: cached) }
            if let g = document.groups.first(where: \.visible), document.generation(of: g) != document.generation {
                var d = document
                d.generation = d.generation(of: g)
                for i in d.groups.indices { d.groups[i].generation = nil }
                return render(d, scale: scale, cached: cached, supersample: supersample)
            }
        }
        let document = Self.appearanceRules(document.forPreview())
        let k = Double(max(supersample, 1))
        let big = CGSize(width: (document.canvasWidth * scale * k).rounded(), height: (document.canvasHeight * scale * k).rounded())
        guard supersample > 1, big.width * big.height <= 4096 * 4096, max(big.width, big.height) <= 12288 else {
            return renderDispersed(document, scale: scale, cached: cached)
        }
        slot = 1
        defer { slot = 0 }
        var frame = renderDispersed(document, scale: scale * k, cached: cached)
        if let image = frame.image, let small = Self.downsample(image, by: supersample) {
            frame.image = small
            frame.pixelSize = CGSize(width: small.width, height: small.height)
            frame.supersample = supersample
        }
        return frame
    }

    /// k×k box average of a renderer image (RGBA half floats, gamma-encoded: averaged as they are).
    static func downsample(_ image: CGImage, by k: Int) -> CGImage? {
        guard let src = HalfImage(image), let space = image.colorSpace else { return nil }
        let w = src.width / k, h = src.height / k
        guard w > 0, h > 0, let out = CFDataCreateMutable(nil, w * h * 8) else { return nil }
        CFDataSetLength(out, w * h * 8)
        let dst = UnsafeMutableRawPointer(CFDataGetMutableBytePtr(out)!).assumingMemoryBound(to: Float16.self)
        let from = UnsafeRawPointer(CFDataGetBytePtr(src.data)!).assumingMemoryBound(to: Float16.self)
        let row = src.rowHalves, n = Float(k * k)
        DispatchQueue.concurrentPerform(iterations: h) { y in
            for x in 0..<w {
                var sum = SIMD4<Float>(repeating: 0)
                for dy in 0..<k {
                    let p = from + (y * k + dy) * row + x * k * 4
                    for dx in 0..<k {
                        let q = p + dx * 4
                        sum += SIMD4(Float(q[0]), Float(q[1]), Float(q[2]), Float(q[3]))
                    }
                }
                let o = dst + (y * w + x) * 4
                let avg = sum / n
                o[0] = Float16(avg.x); o[1] = Float16(avg.y); o[2] = Float16(avg.z); o[3] = Float16(avg.w)
            }
        }
        guard let provider = CGDataProvider(data: out) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: w * 8, space: space,
                       bitmapInfo: image.bitmapInfo, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Vitro's own chromatic dispersion (`GroupModel.dispersion`): glass bends blue more than red, so the scene is
    /// rendered three times, each dispersing group refracting at strength s·(1 − k) for red, s for green and s·(1 + k)
    /// for blue, and each channel is taken from its own render. The refraction, its shape and edges stay the renderer's;
    /// highlights, fills and shadows are the same in all three, so only what the glass bends splits into colours.
    /// (Compared with sampling a measured offset field at nine wavelengths, --dispersioncheck: smoother colours there,
    /// but softer and noisy where the glass hides most of what is behind it.)
    /// The renderer bends no further past strength 1 (measured on the capsule: mean offset 93 px at 0.9, 103 px at 1.0,
    /// 1.35 and 1.8), so blue stops at 1 and red takes the rest of the spread: green stays the scene as set.
    /// Default and Dark only: Clear and Tinted recolour everything into one tone.
    private func renderDispersed(_ document: SceneDocument, scale: Double, cached: Bool) -> RenderedFrame {
        let dispersing = Self.dispersing(document)
        guard !dispersing.isEmpty else { return renderLending(document, scale: scale, cached: cached) }
        var red = document, blue = document
        for gi in dispersing {
            let s = document.groups[gi].refractionStrength, spread = s * document.groups[gi].dispersion
            let b = min(s + spread, max(s, 1))
            blue.groups[gi].refractionStrength = b
            red.groups[gi].refractionStrength = max(0, b - 2 * spread)
        }
        // All three at once: red and blue on engines of their own (with their own bitmaps and caches), set up as this one.
        // One after another, the capsule dragged at 34 fps against 97 with refraction alone.
        let engines = [self] + spectrum
        for e in spectrum {
            e.backgroundOverride = backgroundOverride
            e.region = region
            e.fullBleed = fullBleed
            e.iconSteps = iconSteps
            e.exporting = exporting
            e.slot = slot
        }
        let docs = [document, red, blue]
        var made = [RenderedFrame?](repeating: nil, count: 3)
        made.withUnsafeMutableBufferPointer { out in
            DispatchQueue.concurrentPerform(iterations: 3) { i in
                autoreleasepool { out[i] = engines[i].renderLending(docs[i], scale: scale, cached: cached) }
            }
        }
        guard var frame = made[0] else { return renderLending(document, scale: scale, cached: cached) }
        guard let r = made[1], let b = made[2], let gi = frame.image, let ri = r.image, let bi = b.image,
              let out = Self.channels(ri, gi, bi) else { return frame }
        frame.image = out
        frame.finalizeMs += r.finalizeMs + b.finalizeMs
        frame.renderMs += r.renderMs + b.renderMs
        return frame
    }

    /// Layer bitmaps drawn again in place. The system's icon finaliser keeps one reference to every layer image it is
    /// handed and never lets it go (measured headless: 4.3 MB more per render with a new 1024-pixel background each time;
    /// `leaks` lists those images as root leaks), so a layer whose content changed every frame (a colour dragged) leaked a
    /// bitmap a frame: about 70 MB a second on the canvas, 55 in the exploded view. Each layer, at each pixel scale and
    /// cache slot, keeps one buffer: a new rasterisation of it is copied into those pixels and handed out as a new image
    /// over the same buffer (the renderer keeps what it read by image: without the legacy inset it showed the old content
    /// of an image drawn again in place), its version goes up (the live Clear renders are kept by image identity and
    /// version), and cache entries that still point to the old image under the old content's key are dropped (another
    /// layer with that content draws its own).
    /// A buffer goes only with its engine and the last image over it (`Pages`), and the finaliser may keep images for long,
    /// so it is not kept to one size either: it has
    /// room for half as much again, and the layer drawn at another size that fits goes on in it (a scale typed or
    /// dragged), its pages past the bitmap given back. One its slot's frames stopped using is spare: all its pages go
    /// back, and the next bitmap that fits is drawn into it. That is after a frame at other pixel scales (the canvas
    /// zoomed: each step its own), a size it was too small for, or `idleFrames` frames at its own (a layer hidden or
    /// gone; the renders that take turns on an engine). A new buffer for each size and pixel scale, the old one kept,
    /// took 5 MB a scale typed on a 420 pt layer and 500 MB zooming in and out five steps twelve times.
    private final class Reused {
        var image: CGImage
        let pages: Pages
        let slot: Int
        let pixelScale: Double
        var version = 0
        var frame: Int   // the last frame of its slot that used it
        init(image: CGImage, pages: Pages, slot: Int, pixelScale: Double, frame: Int) {
            self.image = image; self.pages = pages; self.slot = slot; self.pixelScale = pixelScale; self.frame = frame
        }
    }
    /// Memory for layer bitmaps. Each image over it holds it (`wrap`), so it is unmapped only once its engine and every
    /// such image have let go: an engine let go of kept its buffers for good, 116 MB after B1 was drawn at three scales
    /// six times by new engines (an icon set's export makes one per size). Pages the engine doesn't need meanwhile go back
    /// to the system: an image still over them reads zeros (or what was there).
    private final class Pages {
        let base: UnsafeMutableRawPointer
        let capacity: Int
        private var held: Int   // bytes from `base` not given back
        /// Room for `bytes` and half as much again.
        init?(_ bytes: Int) {
            let page = Int(getpagesize())
            capacity = (bytes + bytes / 2 + page - 1) / page * page
            guard let mapped = mmap(nil, capacity, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
                  mapped != UnsafeMutableRawPointer(bitPattern: -1) else { return nil }
            base = mapped
            held = capacity
            Pages.count(capacity)
        }
        deinit {
            munmap(base, capacity)
            Pages.count(-capacity)
        }
        /// Bytes mapped by all engines' buffers (`--limitscheck`).
        static var mapped: Int { lock.lock(); defer { lock.unlock() }; return total }
        private static let lock = NSLock()
        nonisolated(unsafe) private static var total = 0   // guarded by lock
        private static func count(_ bytes: Int) { lock.lock(); total += bytes; lock.unlock() }
        /// Ready for a bitmap of `bytes`, the pages past it given back (0: all of them).
        func hold(_ bytes: Int) {
            let page = Int(getpagesize()), need = min(capacity, (bytes + page - 1) / page * page)
            if need > held { madvise(base + held, need - held, MADV_FREE_REUSE) }
            if need < held { madvise(base + need, held - need, MADV_FREE_REUSABLE) }
            held = need
        }
    }
    private var reused: [String: Reused] = [:]            // render queue only
    private var retired: [Reused] = []                    // render queue only: replaced, its image maybe still another layer's
    private var spare: [Pages] = []                       // render queue only
    private var slotFrames = [0, 0, 0, 0]                 // render queue only: frames drawn with each cache slot
    private static let idleFrames = 4
    /// Bytes of layer buffers all engines have mapped now (`--limitscheck`).
    static var mappedBufferBytes: Int { Pages.mapped }
    /// Bytes of layer buffers this engine has mapped, all told (`--limitscheck`).
    private(set) var bufferBytes = 0
    private let noReuse = LaunchEnvironment.values["VITRO_NOREUSE"] != nil   // comparison: a new bitmap each time
    private var reusedVersions: [ObjectIdentifier: Int] = [:]   // render queue only
    /// `inUse`: the bitmaps this frame has already handed out (another layer with the old content may hold this one).
    private func reuse(_ image: CGImage, layer: UUID, pixelScale: Double, inUse: [String: CGImage]) -> CGImage {
        guard !noReuse, let data = image.dataProvider?.data, let space = image.colorSpace else { return image }
        let key = "\(layer)|\(pixelScale)|\(slot)", bytes = image.bytesPerRow * image.height
        guard CFDataGetLength(data) >= bytes else { return image }
        let old = reused[key]
        if let r = old, bytes <= r.pages.capacity, !inUse.values.contains(where: { $0 === r.image }) {
            guard let again = Self.wrap(r.pages, like: image, space: space) else { return image }
            forget(r.image)
            r.pages.hold(bytes)
            memcpy(r.pages.base, CFDataGetBytePtr(data), bytes)
            reusedVersions[ObjectIdentifier(r.image)] = nil
            r.image = again
            r.version += 1
            r.frame = slotFrames[slot]
            reusedVersions[ObjectIdentifier(again)] = r.version
            return again
        }
        // Other pages: the smallest spare ones it fits in, or new ones. The old ones stay as they are while their image
        // may still be another layer's (`sweep`).
        let pages: Pages
        if let i = spare.indices.filter({ spare[$0].capacity >= bytes }).min(by: { spare[$0].capacity < spare[$1].capacity }) {
            pages = spare.remove(at: i)
        } else {
            guard let new = Pages(bytes) else { return image }
            pages = new
            bufferBytes += new.capacity
        }
        pages.hold(bytes)
        memcpy(pages.base, CFDataGetBytePtr(data), bytes)
        guard let copy = Self.wrap(pages, like: image, space: space) else {
            pages.hold(0)
            spare.append(pages)
            return image
        }
        if let old {
            reusedVersions[ObjectIdentifier(old.image)] = nil
            retired.append(old)
        }
        reused[key] = Reused(image: copy, pages: pages, slot: slot, pixelScale: pixelScale, frame: slotFrames[slot])
        reusedVersions[ObjectIdentifier(copy)] = 0
        return copy
    }

    /// Drops `image` from this slot's cache, with the parts cut from it (`key|content`), before its pixels change: a
    /// part cut from an image is drawn from the same pixels.
    private func forget(_ image: CGImage) {
        for key in caches[slot].filter({ $0.value === image }).map(\.key) {
            caches[slot][key] = nil
            caches[slot][key + "|content"] = nil
        }
    }

    /// After a frame, with its bitmaps `used` (the cache now): this slot's layer buffers it doesn't use become spare, a
    /// frame later when replaced or at another pixel scale, `idleFrames` frames later at the same.
    private func sweep(_ used: [String: CGImage]) {
        slotFrames[slot] += 1
        let now = slotFrames[slot], shown = Set(used.values.map(ObjectIdentifier.init))
        let scales = Set(reused.values.filter { $0.slot == slot && shown.contains(ObjectIdentifier($0.image)) }.map(\.pixelScale))
        /// Whether `r` goes. (A frame's grace: the canvas's live Clear tile stays up until the one after it has drawn.)
        func idle(_ r: Reused, replaced: Bool = false) -> Bool {
            guard r.slot == slot else { return false }
            if shown.contains(ObjectIdentifier(r.image)) { r.frame = now; return false }
            return now - r.frame > (replaced || !scales.contains(r.pixelScale) ? 1 : Self.idleFrames)
        }
        func give(_ r: Reused) {
            reusedVersions[ObjectIdentifier(r.image)] = nil
            r.pages.hold(0)
            spare.append(r.pages)
        }
        for (key, r) in reused where idle(r) {
            reused[key] = nil
            give(r)
        }
        retired.removeAll { r in
            guard idle(r, replaced: true) else { return false }
            give(r)
            return true
        }
    }

    /// A new image over `pages` (not copied) with `image`'s layout; it holds the pages until it goes.
    private static func wrap(_ pages: Pages, like image: CGImage, space: CGColorSpace) -> CGImage? {
        let info = Unmanaged.passRetained(pages).toOpaque()
        guard let provider = CGDataProvider(dataInfo: info, data: pages.base, size: image.bytesPerRow * image.height,
                                            releaseData: { info, _, _ in info.map { Unmanaged<Pages>.fromOpaque($0).release() } }) else {
            Unmanaged<Pages>.fromOpaque(info).release()
            return nil
        }
        return CGImage(width: image.width, height: image.height, bitsPerComponent: image.bitsPerComponent, bitsPerPixel: image.bitsPerPixel,
                       bytesPerRow: image.bytesPerRow, space: space, bitmapInfo: image.bitmapInfo, provider: provider,
                       decode: nil, shouldInterpolate: image.shouldInterpolate, intent: image.renderingIntent)
    }

    /// The desktop's drop shadow under an icon, as the relative inset that makes room for it (`GRScene.shadowInset`):
    /// 0 draws none, as Icon Composer and the canvas do. Set by whoever owns this engine.
    var shadowInset = 0.0

    /// Set while `liveTile` builds a scene: the scene goes here instead of to the renderer, with whether it renders
    /// exactly as it is.
    private var sceneCapture: ((GRScene, Bool) -> Void)?

    /// An icon in Clear or Tinted as on-screen system layers (`GRLiveTile`), its artwork `points` wide at `scale`
    /// pixels per point, and how far the tile reaches past the artwork on each side (a watch icon's larger canvas).
    /// nil when the scene is not exactly what one render of it draws (crossings, a fade Vitro blends): the system's
    /// layers would leave that out.
    func liveTile(_ document: SceneDocument, points: Double, scale: Double) -> (tile: GRLiveTile, inset: Double)? {
        capturedScene(document, scale: points * scale / document.previewCanvas.width)
            .flatMap { GRLiveTile(scene: $0, points: points) }.map { ($0, 0) }
    }

    /// The `GRScene` for `document` at `scale` when one render draws it as is (nil when crossings or a blended fade need
    /// several passes, or `renderLending` / `renderDispersed` combines renders).
    func capturedScene(_ document: SceneDocument, scale: Double) -> GRScene? {
        guard !document.lends27Refraction, Self.dispersing(document).isEmpty else { return nil }
        var scene: GRScene?
        sceneCapture = { captured, exact in if exact { scene = captured } }
        defer { sceneCapture = nil }
        _ = render(document, scale: scale, cached: true)
        return scene
    }

    /// Engines for the red and blue renders of `renderDispersed`, made the first time a group disperses.
    private lazy var spectrum = [RenderEngine(), RenderEngine()]

    /// The groups that disperse: visible, refracting, with dispersion on, in an appearance and generation that refract.
    static func dispersing(_ d: SceneDocument) -> [Int] {
        guard !d.appearance.isMono, d.refractionStep, d.generation == 27 || d.lends27Refraction else { return [] }
        return d.groups.indices.filter { let g = d.groups[$0]; return g.visible && g.refractionOn && g.refractionStrength > 0 && g.dispersion > 0 }
    }

    /// Red from one renderer image, green and alpha from another, blue from a third (RGBA half floats, same size).
    static func channels(_ red: CGImage, _ green: CGImage, _ blue: CGImage) -> CGImage? {
        guard let r = HalfImage(red), let g = HalfImage(green), let b = HalfImage(blue),
              r.width == g.width, b.width == g.width, r.height == g.height, b.height == g.height,
              let out = CFDataCreateMutableCopy(nil, 0, g.data), let space = green.colorSpace else { return nil }
        let dst = UnsafeMutableRawPointer(CFDataGetMutableBytePtr(out)!).assumingMemoryBound(to: Float16.self)
        let rp = UnsafeRawPointer(CFDataGetBytePtr(r.data)!).assumingMemoryBound(to: Float16.self)
        let bp = UnsafeRawPointer(CFDataGetBytePtr(b.data)!).assumingMemoryBound(to: Float16.self)
        let w = g.width
        DispatchQueue.concurrentPerform(iterations: g.height) { y in
            let o = dst + y * g.rowHalves, ro = rp + y * r.rowHalves, bo = bp + y * b.rowHalves
            for x in 0..<w { o[x * 4] = ro[x * 4]; o[x * 4 + 2] = bo[x * 4 + 2] }
        }
        guard let provider = CGDataProvider(data: out) else { return nil }
        return CGImage(width: w, height: g.height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: g.rowHalves * 2, space: space,
                       bitmapInfo: green.bitmapInfo, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Generation 26 with generation 27's refraction (`SceneDocument.refractionFrom27`). The renderer's 26 ignores
    /// refraction (all but a faint edge effect), so it is carried over: the scene in 26 with refraction off (G), in 27
    /// (R) and in 27 with refraction off (N), and out = G + (R − N), what refraction changes in 27 added to 26, kept
    /// between G and R (see `addDifference`). Same idea as the translucency fades' blend. Only while some visible
    /// group refracts. G and N do not depend on any refraction setting, so they are kept (`lendCache`): while only
    /// refraction changes (the refraction pad) each frame renders R alone.
    private func renderLending(_ document: SceneDocument, scale: Double, cached: Bool) -> RenderedFrame {
        guard document.lends27Refraction, document.refractionStep,
              document.groups.contains(where: { $0.visible && $0.refractionOn && $0.refractionStrength > 0 }) else {
            return renderFrame(document, scale: scale, cached: cached)
        }
        var noRefraction = document
        noRefraction.refractionStep = false
        var key = Self.lendKey(document, scale: scale)
        key.background = backgroundOverride
        key.region = region
        if liveBackdrop(document) != nil { lock.lock(); key.backdrop = backdropSerial; lock.unlock() }
        let kept = cached ? lendCache.first(where: { $0.key == key }) : nil
        var d27 = document
        d27.generation = 27
        var frame = renderFrame(d27, scale: scale, cached: cached, role: 1)   // R
        let g: RenderedFrame, n: RenderedFrame
        if let kept {
            (g, n) = (kept.g, kept.n)
        } else {
            g = renderFrame(noRefraction, scale: scale, cached: cached)
            var n27 = noRefraction
            n27.generation = 27
            n = renderFrame(n27, scale: scale, cached: cached, role: 2)
            if cached {
                lendCache.removeAll { $0.key.scale == scale }
                lendCache.insert((key, g, n), at: 0)
                if lendCache.count > 2 { lendCache.removeLast() }   // the preview and the still frame
            }
        }
        guard let ri = frame.image, let gi = g.image, let ni = n.image, let out = Self.addDifference(gi, ri, ni) else { return frame }
        frame.image = out
        frame.crossings = g.crossings
        if kept == nil {
            frame.finalizeMs += g.finalizeMs + n.finalizeMs
            frame.renderMs += g.renderMs + n.renderMs
        }
        return frame
    }

    private struct LendKey: Equatable {
        let document: SceneDocument   // refraction settings neutralised, variants dropped
        let scale: Double
        var backdrop = 0              // backdropSerial when the icon is drawn over the backdrop
        var background: CGImage?      // the background in place of the scene's (a stack's picture below): the same one
        var region: CGRect?
        static func == (a: LendKey, b: LendKey) -> Bool {
            a.document == b.document && a.scale == b.scale && a.backdrop == b.backdrop && a.background === b.background && a.region == b.region
        }
    }
    private var lendCache: [(key: LendKey, g: RenderedFrame, n: RenderedFrame)] = []   // render queue only

    private static func lendKey(_ document: SceneDocument, scale: Double) -> LendKey {
        var d = document
        d.variants = nil   // the fields already show the previewed appearance's values
        for gi in d.groups.indices {
            d.groups[gi].variants = nil
            for li in d.groups[gi].layers.indices { d.groups[gi].layers[li].variants = nil }
            d.groups[gi].refractionOn = false
            d.groups[gi].refractionStrength = 0
            d.groups[gi].refractionHeight = 0
        }
        d.steps &= ~SceneDocument.Steps.refractionOff
        return LendKey(document: d, scale: scale)
    }

    /// base + (plus − minus), per channel, on the renderer's half floats, kept between base and plus. The shapes of 26
    /// and 27 do not quite line up (26's is a few pixels smaller, with an inner rim; 27's has a dark outline), and
    /// what refraction changes at 27's edge, moved onto 26's edge, came out darker or brighter than either render:
    /// a dark line along the rim. Inside, the blend falls between the two anyway.
    static func addDifference(_ base: CGImage, _ plus: CGImage, _ minus: CGImage) -> CGImage? {
        guard let b = HalfImage(base), let p = HalfImage(plus), let m = HalfImage(minus),
              b.width == p.width, b.width == m.width, b.height == p.height, b.height == m.height,
              let out = CFDataCreateMutableCopy(nil, 0, b.data), let space = base.colorSpace else { return nil }
        let dst = CFDataGetMutableBytePtr(out)!.withMemoryRebound(to: Float16.self, capacity: b.rowHalves * b.height) { $0 }
        let pp = CFDataGetBytePtr(p.data)!.withMemoryRebound(to: Float16.self, capacity: p.rowHalves * p.height) { $0 }
        let mp = CFDataGetBytePtr(m.data)!.withMemoryRebound(to: Float16.self, capacity: m.rowHalves * m.height) { $0 }
        DispatchQueue.concurrentPerform(iterations: b.height) { y in
            let d = dst + y * b.rowHalves, q = pp + y * p.rowHalves, r = mp + y * m.rowHalves
            for x in 0..<b.width {
                let i = x * 4
                let base = SIMD4<Float>(Float(d[i]), Float(d[i + 1]), Float(d[i + 2]), Float(d[i + 3]))
                let with = SIMD4<Float>(Float(q[i]), Float(q[i + 1]), Float(q[i + 2]), Float(q[i + 3]))
                let minus = SIMD4<Float>(Float(r[i]), Float(r[i + 1]), Float(r[i + 2]), Float(r[i + 3]))
                let v = base + with - minus
                let lo = pointwiseMin(base, with), hi = pointwiseMax(base, with)
                let c = pointwiseMin(pointwiseMax(v, lo), hi)
                d[i] = Float16(c.x); d[i + 1] = Float16(c.y); d[i + 2] = Float16(c.z); d[i + 3] = Float16(c.w)
            }
        }
        guard let provider = CGDataProvider(data: out) else { return nil }
        return CGImage(width: b.width, height: b.height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: base.bytesPerRow, space: space,
                       bitmapInfo: base.bitmapInfo, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Background bitmaps shared by every engine (the exploded view has one per plane and scale, the preview one per
    /// tile size): each had made its own of the same picture, and the renderer keeps every image it is handed, so
    /// AirBuild's exploded view held 21 of them (about 590 MB). The last 16 kept here; engines keep theirs as before.
    private static let sharedLock = NSLock()
    private static var sharedBackgrounds: [String: CGImage] = [:]
    private static var sharedOrder: [String] = []   // last used first

    static func sharedBackground(_ key: String, _ make: () -> CGImage?) -> CGImage? {
        sharedLock.lock()
        if let known = sharedBackgrounds[key] {
            if sharedOrder.first != key { sharedOrder.removeAll { $0 == key }; sharedOrder.insert(key, at: 0) }
            sharedLock.unlock()
            return known
        }
        sharedLock.unlock()
        guard let image = make() else { return nil }
        sharedLock.lock()
        defer { sharedLock.unlock() }
        if let raced = sharedBackgrounds[key] { return raced }   // another engine made it meanwhile
        sharedBackgrounds[key] = image
        sharedOrder.insert(key, at: 0)
        for old in sharedOrder.dropFirst(16) { sharedBackgrounds[old] = nil }
        sharedOrder = Array(sharedOrder.prefix(16))
        return image
    }

    /// `role` tells the fade compositor's pass cache which of renderLending's renders this is (0 = the scene itself).
    private func renderFrame(_ document: SceneDocument, scale: Double, cached: Bool, role: Int = 0) -> RenderedFrame {
        let pixelSize = CGSize(width: (document.canvasWidth * scale).rounded(), height: (document.canvasHeight * scale).rounded())
        var used: [String: CGImage] = [:]
        var usedRects: [String: CGRect?] = [:]
        func bitmap(_ key: String, _ make: () -> CGImage?) -> CGImage? {
            if let image = used[key] ?? (cached ? cache[key] : nil) ?? make() { used[key] = image; return image }
            return nil
        }

        // The canvas root's fill: a flat, effect-free group that the glass above refracts. An icon's fill is the
        // renderer's own plate instead, as Icon Composer compiles it (`plate(_:)`).
        let icon = document.icon != nil
        // (With no icon steps the renderer draws no plate: the fill is then the plain background group, as VITRO_NOMASK.)
        let plate = backgroundOverride != nil || iconSteps == 0 ? nil : Self.plate(document)
        let bgKey = Rasterizer.backgroundKey(document.background, canvas: document.canvas, pixelScale: scale, icon: icon)
        // (A movie's frames are not shared: each is a key of its own, and the shared ones are kept 16 deep.)
        func wholeBackground() -> CGImage? {
            bitmap(bgKey) {
                document.background.kind == .video ? Rasterizer.background(document.background, canvas: document.canvas, pixelScale: scale, icon: icon)
                    : Self.sharedBackground(bgKey) { Rasterizer.background(document.background, canvas: document.canvas, pixelScale: scale, icon: icon) }
            }
        }
        // Only a part of the canvas (`region`): the scene stays the whole canvas, finalized as it is (the renderer sizes
        // shadows, rims, blur and refraction by the canvas's shorter side), and RenderBox draws only that part
        // (`GRScene.region`). (Without the renderer's hook: the whole, the part cut out.)
        let whole = CGRect(origin: .zero, size: pixelSize)
        let wanted = icon ? nil : region.map { $0.integral.intersection(whole) }.flatMap { $0.isEmpty || $0 == whole ? nil : $0 }

        // Bitmaps this frame needs and the cache lacks, made in parallel: a new preview resolution re-rasterizes every
        // layer (measured: an icon's six 2048 px layers took ~170 ms one after another), and so does opening a file.
        var missing: [(key: String, layer: LayerModel, pixelScale: Double)] = []
        var seen = Set<String>()
        for g in document.groups where g.visible {
            for l0 in g.layers where l0.visible {
                let l = Self.translucentFill(l0) ? Self.opaqueShape(l0) : Self.inGeneration(l0, document.generation)   // as placed below
                let key = Rasterizer.key(l, pixelScale: scale * g.scale)
                if (cached ? cache[key] : nil) == nil, seen.insert(key).inserted { missing.append((key, l, scale * g.scale)) }
            }
        }
        if missing.count > 1 {
            var made = [(CGImage?, CGRect??)](repeating: (nil, nil), count: missing.count)
            made.withUnsafeMutableBufferPointer { out in
                DispatchQueue.concurrentPerform(iterations: missing.count) { i in
                    let m = missing[i]
                    let image = Rasterizer.image(for: m.layer, pixelScale: m.pixelScale)
                    let svg = m.layer.kind == .image && Rasterizer.isSVG(m.layer.path)
                    out[i] = (image, svg ? .some(image.flatMap(Rasterizer.contentRect)) : nil)
                }
            }
            for (m, (image, rect)) in zip(missing, made) {
                if let image { used[m.key] = cached ? reuse(image, layer: m.layer.id, pixelScale: m.pixelScale, inUse: used) : image }
                if let rect { usedRects[m.key] = rect }
            }
        }

        var plans: [CrossingCompositor.Plan] = []
        var markers: [CrossingMarker] = []
        for g0 in document.groups where g0.visible {
            let g = CrossingPieces.expanded(g0)   // an SVG layer's elements cross each other (CrossingPieces.swift)
            var placed: [PlacedLayer] = []
            for l0 in g.layers where l0.visible {
                let pixelScale = scale * g.scale
                // A bitmap, shape or text with a solid fill that is partly transparent: the renderer gets the shape in the
                // colour, opaque, and fills it with the colour itself, alpha and all, as a compiled icon's image layer
                // has it. Painted into the bitmap, a fill of alpha 0 (Preview's clear lens glass, Frame 2) left nothing
                // for the glass to be made of.
                let translucentFill = Self.translucentFill(l0)
                let l = translucentFill ? Self.opaqueShape(l0) : Self.inGeneration(l0, document.generation)
                let key = Rasterizer.key(l, pixelScale: pixelScale)
                guard var image = bitmap(key, { Rasterizer.image(for: l, pixelScale: pixelScale).map { cached ? reuse($0, layer: l.id, pixelScale: pixelScale, inUse: used) : $0 } }) else { continue }
                let f = document.frame(of: l, in: g)
                var frame = CGRect(x: f.minX * scale, y: f.minY * scale, width: f.width * scale, height: f.height * scale)
                let page = frame
                // Icon Composer places an SVG by what it draws, not its page (measured: translucency fades over the
                // drawn part), so hand the renderer only that part. Bitmaps keep their whole size, as there.
                if l.kind == .image, Rasterizer.isSVG(l.path) {
                    let rect: CGRect?
                    if let known = usedRects[key] { rect = known } else { rect = contentRects[key] ?? Rasterizer.contentRect(image) }
                    usedRects[key] = rect
                    if let rect, rect.size != CGSize(width: image.width, height: image.height),
                       let cropped = bitmap(key + "|content", { image.cropping(to: rect) }) {
                        let k = frame.width / CGFloat(image.width)
                        frame = CGRect(x: frame.minX + rect.minX * k, y: frame.minY + rect.minY * k, width: rect.width * k, height: rect.height * k)
                        image = cropped
                    }
                }
                var p = PlacedLayer(id: l.id, image: image, frame: frame,
                                    opacity: l.opacity, blend: Int32(l.blendMode.rawValue), glass: l.glass, key: key,
                                    version: reusedVersions[ObjectIdentifier(image)] ?? 0)
                // An image fill or a gradient of more than two colours is drawn into the bitmap (ImageFill.swift,
                // GradientStops.swift): the renderer's vector path only takes a colour or two.
                // (A layer being transformed is turned in its bitmap, LayerRotation.previewing: not its file's vector artwork.)
                // So is one over 16384 pixels a side, Vitro's smaller bitmap standing in: the renderer drew the SVG at the
                // layer's whole size, 42000 pixels a side for an ellipse at 20000% in a 512-pixel render, and ran out of memory.
                if !Self.bitmapSVGs, !l.rotates, l.kind == .image, Rasterizer.isSVG(l.path), !l.fill.drawsImage, !l.fill.isMultiStop,
                   max(page.width, page.height) <= 16384 {
                    p.vector = Self.vector(l, page: page, generation: document.generation)
                }
                if translucentFill { (p.color, p.gradient) = Self.rendererFill(l0, generation: document.generation) }
                placed.append(p)
            }
            if placed.isEmpty { continue }
            plans.append(crossings.plan(g, layers: placed, document: document, scale: scale, bitmap: bitmap, markers: &markers))
        }

        // A part of the canvas renders as the whole would, except where the result depends on more than what is near:
        // crossings are blended by canvas position, and a fade drawn from two renders spans its group's bounds clipped
        // to the canvas. Those render whole and the part is cut out (a background override, a part's picture, is
        // stretched over the canvas for it).
        let custom = document.generation != 0 && plans.contains { p in
            let g = p.base.model
            return g.translucencyOn && g.translucency > 0 && (g.fade != TranslucencyFade() || FadeCompositor.forceSynthesis)
        }
        let area = wanted != nil && GRRenderer.canRenderRegion && !custom && !plans.contains(where: { $0.variant != nil }) ? wanted! : whole
        let regional = area != whole
        let background: CGImage?
        if let override = backgroundOverride {
            if let w = wanted, !regional {
                background = Rasterizer.extended(Self.sized(override, w.size),
                                                 pad: (Int(w.minX), Int(w.minY), Int(whole.maxX - w.maxX), Int(whole.maxY - w.maxY)))
            } else {
                background = override
            }
        } else if plate != nil {
            background = nil
        } else {
            background = wholeBackground()
        }

        if cached {   // drop bitmaps the scene no longer needs
            cache = used
            contentRects = usedRects.compactMapValues { $0 }
            sweep(used)
        }

        var frame = RenderedFrame(image: nil, pixelSize: pixelSize)
        frame.crossings = markers
        // A Clear or Tinted icon with nothing on it is still its plate and rim (the exploded view's bottom plane).
        let bareIcon = icon && document.appearance.isMono
        guard !plans.isEmpty || background != nil || plate != nil || bareIcon else { return frame }

        // Glass that runs past the canvas: the renderer only knows the canvas, so the cut-off side lost its
        // refraction, rim and shadow. Render on a canvas grown on those sides (backdrop edges stretched outward),
        // then cut the canvas back out.
        // (A part: the grown canvas's, drawn where the part is; a background override, the part's picture, lies there.)
        let pad = Self.padding(plans, canvas: pixelSize, scale: scale, icon: icon)
        let grown = pad.l + pad.t + pad.r + pad.b > 0
        let renderSize = CGSize(width: pixelSize.width + CGFloat(pad.l + pad.r), height: pixelSize.height + CGFloat(pad.t + pad.b))
        let sceneRegion: CGRect? = regional ? area.offsetBy(dx: CGFloat(pad.l), dy: CGFloat(pad.t)) : nil
        let backgroundFrame: CGRect? = backgroundOverride != nil ? sceneRegion : nil
        let backdrop = backgroundFrame != nil ? background : grown ? background.flatMap { bg in
            backgroundOverride != nil ? Rasterizer.extended(Self.sized(bg, pixelSize), pad: pad) : bitmap(bgKey + "|pad\(pad)") { Rasterizer.extended(bg, pad: pad) }
        } : background
        // (The pass cache knows a render by its size, not which part of the canvas it is.)
        fader.skipsPassCache = backgroundOverride != nil || liveBackdrop(document) != nil || regional
        if grown, cached { cache = used }
        func shift(_ specs: [GroupSpec]) -> [GroupSpec] { grown ? specs.map { $0.offset(by: CGFloat(pad.l), CGFloat(pad.t)) } : specs }
        func crop(_ image: CGImage?) -> CGImage? {
            guard grown, !regional, let image else { return image }
            return Self.cropHalf(image, CGRect(x: pad.l, y: pad.t, width: Int(pixelSize.width), height: Int(pixelSize.height))) ?? image
        }

        // The renderer sizes refraction and blur by the canvas's shorter side (measured: strength, height and blur
        // divided by how much that side grew give back the canvas-sized look), so they shrink by as much.
        let effectScale = grown ? Double(min(renderSize.width, renderSize.height) / min(pixelSize.width, pixelSize.height)) : 1
        let (scene, built) = makeScene(document, pixelSize: renderSize, background: backdrop, groups: shift(plans.map(\.base)),
                                       effectScale: effectScale, plate: plate, backgroundFrame: backgroundFrame, region: sceneRegion)
        if let capture = sceneCapture {
            // Exact as one scene: no crossings blended from a second render, no fade blended from two.
            capture(scene, !plans.contains { $0.variant != nil } && fader.prepare(scene, built: built, document: document).isEmpty)
            return frame
        }
        frame.image = crop(fader.render(scene, built: built, document: document, pass: role * 2, frame: &frame))

        // Crossings: a second render with the upper strokes apart, blended in around each crossing.
        if plans.contains(where: { $0.variant != nil }), let base = frame.image {
            let (scene2, built2) = makeScene(document, pixelSize: renderSize, background: backdrop,
                                             groups: shift(plans.flatMap { $0.variant ?? [$0.base] }), effectScale: effectScale, plate: plate, backgroundFrame: backgroundFrame, region: sceneRegion)
            var second = RenderedFrame(image: nil, pixelSize: pixelSize)
            if let variant = crop(fader.render(scene2, built: built2, document: document, pass: role * 2 + 1, frame: &second)) {
                if let out = LaunchEnvironment.values["VITRO_VARIANTPNG"] {   // (debug: the crossing render before blending)
                    _ = Rasterizer.writePNG(variant, to: URL(fileURLWithPath: out))
                    _ = Rasterizer.writePNG(base, to: URL(fileURLWithPath: out.replacingOccurrences(of: ".png", with: "-base.png")))
                }
                let tb = CFAbsoluteTimeGetCurrent()
                frame.image = crossings.blend(base: base, variant: variant, plans: plans)
                if LaunchEnvironment.values["VITRO_PASSLOG"] != nil {
                    print(String(format: "pass 1: render %.1f finalize %.1f blend %.1f ms", second.renderMs, second.finalizeMs, (CFAbsoluteTimeGetCurrent() - tb) * 1000))
                }
                frame.finalizeMs += second.finalizeMs
                frame.renderMs += second.renderMs
            }
            // Crossings that need a render apart (CrossingCompositor.plan): one more render each, blended in turn.
            for k in 0..<(plans.map(\.more.count).max() ?? 0) {
                guard let current = frame.image else { break }
                let (scene3, built3) = makeScene(document, pixelSize: renderSize, background: backdrop,
                                                 groups: shift(plans.flatMap { k < $0.more.count ? $0.more[k].variant ?? [$0.base] : [$0.base] }),
                                                 effectScale: effectScale, plate: plate, backgroundFrame: backgroundFrame, region: sceneRegion)
                var more = RenderedFrame(image: nil, pixelSize: pixelSize)
                guard let variant = crop(fader.render(scene3, built: built3, document: document, pass: 100 + role * 16 + k, frame: &more)) else { break }
                let tb = CFAbsoluteTimeGetCurrent()
                frame.image = crossings.blend(base: current, variant: variant, plans: plans.compactMap { k < $0.more.count ? $0.more[k] : nil })
                if LaunchEnvironment.values["VITRO_PASSLOG"] != nil {
                    print(String(format: "pass %d: render %.1f finalize %.1f blend %.1f ms", k + 2, more.renderMs, more.finalizeMs, (CFAbsoluteTimeGetCurrent() - tb) * 1000))
                }
                frame.finalizeMs += more.finalizeMs
                frame.renderMs += more.renderMs
            }
        }
        if let w = wanted, !regional { frame.image = frame.image.flatMap { Rasterizer.cutOut($0, w) } }   // rendered whole: the part
        return frame
    }

    /// A bitmap, shape or text layer whose fill the renderer applies to its shape, as a compiled icon's image layer has
    /// it (an SVG's fill goes to the renderer anyway): any solid, gradient, System Light or System Dark fill.
    /// - Partly transparent: painted into the bitmap, a fill of alpha 0 left nothing for the glass to be made of.
    /// - An automatic gradient: the renderer derives its other colour (drawn with Vitro's approximation it was up to 12
    ///   levels off, a purple 0.6, 0.3, 0.9).
    /// - Opaque (2026-12-06): in Clear and Tinted the renderer turns a fill and pixels of the same colour into different
    ///   greys. A white, glass-off, Plus Lighter bitmap over glass (`vitro patch`'s highlights) brightened the glass by
    ///   up to 63 levels where Icon Composer adds 1.5 at any opacity; with the fill handed over, the same to 0.1 level in
    ///   all appearances. `VITRO_BAKEDFILLS=1` paints opaque fills into the bitmap again, for comparisons.
    static func translucentFill(_ l: LayerModel) -> Bool {
        // An SVG goes to the renderer as vector artwork with its fill; drawn as a bitmap instead it is like any other layer.
        guard bitmapSVGs || l.rotates || !(l.kind == .image && Rasterizer.isSVG(l.path)), l.id != invisibleLayerID else { return false }
        // More than two colours: drawn into the bitmap, which keeps them, as the artwork they are saved into does.
        if l.fill.isMultiStop { return false }
        if bakedFills {
            switch l.fill.kind {
            case .solid: return l.fill.color.a < 1
            case .gradient: return l.fill.color.a < 1 || l.fill.color2.a < 1 || (l.fill.isAutomaticGradient && !drawnAutomatic)
            default: return false
            }
        }
        switch l.fill.kind {
        case .solid, .gradient, .systemLight, .systemDark: return true
        default: return false
        }
    }
    static let bakedFills = LaunchEnvironment.values["VITRO_BAKEDFILLS"] != nil

    /// A helper layer that must change no pixel: the 3D view's transparent glass layer that keeps a group's translucency
    /// range on a plane of its own. Handed to the renderer as clear glass, it showed as a grey, blurred box (Image
    /// Capture's arrow in Clear), so its fill stays painted into its (then empty) bitmap.
    static let invisibleLayerID = UUID(uuidString: "5E1F0000-0000-4000-8000-000000000001")!

    /// That layer as its opaque shape: drawn in its fill's colours at full alpha (the renderer applies the fill's alpha).
    /// A layer as drawn in `generation`: in 26 a System Light or Dark fill is 26's own greys (`Fill.systemLightColors26`),
    /// written out as a gradient so bitmaps, vectors and Crossings all draw them.
    static func inGeneration(_ l: LayerModel, _ generation: Int) -> LayerModel {
        guard generation == 26, l.fill.kind == .systemLight || l.fill.kind == .systemDark,
              let (a, b) = l.fill.gradientColors(generation: 26) else { return l }
        var o = l
        o.fill = Fill(kind: .gradient, color: a, color2: b)
        return o
    }

    static func opaqueShape(_ l: LayerModel) -> LayerModel {
        var o = l
        o.fill.color.a = 1
        o.fill.color2.a = 1
        return o
    }

    /// Icon Composer's Dark for an icon whose fill has no Dark value of its own, as IconComposerFoundation does it (its
    /// Dark adaptation, checked with ictool): the background is System Dark; and when the fill is not dark (the mean HSL
    /// lightness of its colours at least 0.2, see `fillColors`), layers that are light take that fill instead, spread
    /// over the layer like a layer fill. Light: an Automatic fill on an SVG that paints in light colours only
    /// (`Rasterizer.svgIsLight`; Vitro's shapes and text are white), or a fill of the layer's own whose colours are all
    /// light (`Rasterizer.isLight`: HSL lightness 0.85 in Display P3). A fill of None, bitmaps and coloured artwork keep
    /// their colours, and so does a layer with a Dark fill of its own. Audio MIDI Setup's white keys on its black fill
    /// stayed white there and turned black here.
    static func appearanceRules(_ d: SceneDocument) -> SceneDocument {
        let chain = d.chain
        guard d.icon != nil, d.appearance == .dark else { return d }
        var out = d
        if d.source("fill", chain)?.hasSuffix("dark") == true {
            // A Dark fill of its own is the background, and layers keep their colours; one left Automatic is System Dark
            // (measured), not the System Light that Automatic is in Default.
            if d.background.isRootAutomatic { out.background = Fill(kind: .systemDark) }
            return out
        }
        out.background = Fill(kind: .systemDark)
        let colors = fillColors(d.background)
        guard !colors.isEmpty, colors.map(Rasterizer.lightness).reduce(0, +) / Double(colors.count) >= 0.2 else { return out }
        var fill = d.background
        fill.axis = nil
        for gi in out.groups.indices {
            // A Dark opacity or blend mode of the layer's own, or of its group's, also keeps its colours (measured; a Dark
            // visibility, glass or position does not, nor any other value of a group's).
            let g = out.groups[gi]
            guard !["opacity", "blend-mode"].contains(where: { g.source($0, chain)?.hasSuffix("dark") ?? false }) else { continue }
            for li in out.groups[gi].layers.indices {
                let l = out.groups[gi].layers[li]
                let own = { (key: String) in l.source(key, chain)?.hasSuffix("dark") ?? false }
                guard !own("opacity"), !own("blend-mode") else { continue }
                // So does a Dark fill of its own, light or not (an icon's white letters turned its background's red:
                // 11.03 grey levels from ictool, now 0.3). One left Automatic draws the fill below it, which is replaced.
                guard !(l.drawnVariant("fill", chain)?.hasSuffix("dark") ?? false) else { continue }
                let light: Bool
                var alpha = 1.0
                switch l.fill.kind {
                case .automatic:   // the artwork's own colours
                    switch l.kind {
                    case .shape, .text, .ring, .grid: light = true
                    case .vector: light = [l.vector?.fill, l.vector?.stroke].compactMap { $0 }.allSatisfy { Rasterizer.isLight($0) }
                    case .image: light = Rasterizer.svgIsLight(path: l.path)
                    }
                // A fill of the layer's own whose colours are all light does the same (System Light, white, grey 0.9,
                // light yellow, a white-to-0.9 gradient, an automatic gradient from grey 0.9 take the icon's fill; grey
                // 0.8, an automatic gradient from 0.84, red, System Dark keep theirs). A partly transparent fill keeps its
                // alpha.
                // A gradient of more than two colours is saved into the layer's artwork, a bitmap with a fill of None
                // (WrittenFills.swift): it keeps its colours, as an image fill does.
                case .gradient where l.fill.isMultiStop:
                    light = false
                case .solid, .gradient, .systemLight:
                    let own = fillColors(l.fill)
                    light = !own.isEmpty && own.allSatisfy { Rasterizer.isLight($0) }
                    alpha = own.map(\.a).max() ?? 1
                default: light = false
                }
                if light {
                    var f = fill
                    f.color.a *= alpha
                    f.color2.a *= alpha
                    out.groups[gi].layers[li].fill = f
                }
            }
        }
        return out
    }

    /// A fill's colours as Icon Composer's Dark rules read them: a solid's colour, a gradient's two, an automatic
    /// gradient's own colour (not the two the renderer derives from it: an icon fill from grey 0.21 is not dark, one
    /// from 0.19 is; a layer's from 0.9 is light, from 0.84 not), System Light's and System Dark's greys. None for
    /// Automatic, None and an image, and for the icon's own fill left Automatic (`Fill.isRootAutomatic`): those icons
    /// keep their layers' colours.
    static func fillColors(_ f: Fill) -> [RGBA] {
        if f.isRootAutomatic { return [] }
        return switch f.kind {
        case .solid: [f.color]
        case .gradient: f.isAutomaticGradient ? [f.color2] : [f.color, f.color2]
        case .systemLight: [Fill.systemLightColors.0, Fill.systemLightColors.1]
        case .systemDark: [Fill.systemDarkColors.0, Fill.systemDarkColors.1]
        default: []
        }
    }

    /// An icon's background as the renderer's plate, as Icon Composer compiles the icon's fill (not in Clear or Tinted,
    /// which have their own plate): a solid colour as a named colour; an automatic gradient as its one colour (the
    /// renderer derives the other); a gradient, System Light and System Dark as two colours, top to bottom. Drawn as a
    /// flat group below the glass instead, blur in glass reaching past the icon's edge took in the icon's rim (Image
    /// Capture's top and bottom cells 2.10 grey levels from ictool). Automatic gradient against ictool: Privacy.icon
    /// 1.35 → 0.29 grey levels (generation 27), the watch-only Multi-Group-Probe 1.64 → 0.55. VITRO_BGGROUP=1 draws
    /// the other fills as the group again, for comparisons.
    static func plate(_ d: SceneDocument) -> (colors: [CGColor], solid: Bool)? {
        guard d.icon != nil, !d.appearance.isMono, LaunchEnvironment.values["VITRO_NOMASK"] == nil else { return nil }
        func cg(_ c: RGBA) -> CGColor { CGColor(colorSpace: Rasterizer.extendedSRGB, components: [c.r, c.g, c.b, c.a])! }
        let f = d.background
        if f.isAutomaticGradient { return ([cg(f.color2)], false) }
        if LaunchEnvironment.values["VITRO_BGGROUP"] != nil { return nil }
        switch f.kind {
        case .solid: return ([cg(f.color)], true)   // (a two-stop gradient of it renders the same)
        // In generation 26 System Light and Dark are its own greys (Default against ictool 26: System Dark backgrounds
        // 6.29 → 0.15 grey levels, System Light 2.40 → 0.12).
        case .gradient, .systemLight, .systemDark: return f.gradientColors(generation: d.generation).map { ([cg($0.0), cg($0.1)], false) }
        default: return nil
        }
    }

    /// What Automatic is for the highlights in an icon: Inside where its plate has a colour as light as white, Outside on any
    /// other, whatever colours the layers have. For a layer drawn without the plate, which the renderer reads it from.
    /// Measured 2026-12-23: HSL lightness 0.99 in Display P3, of one of the plate's colours (`--specularcheck`).
    static func automaticSpecular(_ d: SceneDocument) -> SpecularKind {
        plate(d)?.colors.contains { (Rasterizer.lightness($0) ?? 0) >= 0.99 } == true ? .inside : .outside
    }

    /// Whether shadows in a layer's colour are multiplied onto what they fall on. Where the icon's plate has a colour
    /// as dark as this they lie over it instead (measured: plain at a lightness of 0.200, multiplied at 0.205).
    static func multipliesShadows(_ d: SceneDocument) -> Bool {
        plate(d)?.colors.allSatisfy { (Rasterizer.lightness($0) ?? 0) > 0.2005 } ?? false
    }

    static let transparentPixel: CGImage = Rasterizer.context(1, 1)!.makeImage()!
    static let opaquePixel: CGImage = {
        let ctx = Rasterizer.context(1, 1)!
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return ctx.makeImage()!
    }()

    static let bitmapSVGs = LaunchEnvironment.values["VITRO_BITMAPSVG"] != nil   // for comparisons
    /// VITRO_DRAWNAUTO: layers' automatic gradients drawn by Vitro (Fill.automaticGradient), not derived by the renderer.
    static let drawnAutomatic = LaunchEnvironment.values["VITRO_DRAWNAUTO"] != nil

    /// An SVG layer's vector description for the renderer, with its fill as Icon Composer passes it.
    static func vector(_ l: LayerModel, page: CGRect, generation: Int = 27) -> VectorLayer {
        let (color, gradient) = rendererFill(l, generation: generation)
        // Generation 26 fills an SVG's unfilled strokes and invisible shapes (see Rasterizer.rendererSVG); 27 as in Icon Composer.
        // (Without <use> elements that show themselves, which CoreSVG follows for ever: SVGLoops.)
        let file = Rasterizer.drawableSVG(l.path)
        var url = generation == 26 ? Rasterizer.rendererSVG(path: file) : URL(fileURLWithPath: file)
        if l.displayP3 == true { url = Rasterizer.displayP3SVG(url) }   // "Use Display P3 if untagged"
        if l.mirrored == true { url = Rasterizer.mirroredSVG(url) }   // right to left: the page flipped, the fill as it is
        return VectorLayer(url: url, page: page, color: color, gradient: gradient)
    }

    /// A layer's fill as the renderer takes it on a layer (a colour, or a two-colour gradient in the layer's unit square).
    static func rendererFill(_ l: LayerModel, generation: Int = 27) -> (color: CGColor?, gradient: (colors: [CGColor], start: CGPoint, end: CGPoint)?) {
        func cg(_ c: RGBA) -> CGColor { CGColor(colorSpace: Rasterizer.extendedSRGB, components: [c.r, c.g, c.b, c.a])! }
        var color: CGColor?
        var gradient: (colors: [CGColor], start: CGPoint, end: CGPoint)?
        switch l.fill.kind {
        case .solid: color = cg(l.fill.color)
        case .gradient where l.fill.isAutomaticGradient && !drawnAutomatic:
            // "Use Automatic Color": as actool compiles it, one colour and the renderer derives the other.
            let axis = l.fill.axis ?? GradientAxis()
            gradient = ([cg(l.fill.color2)], CGPoint(x: axis.x0, y: axis.y0), CGPoint(x: axis.x1, y: axis.y1))
        case .gradient, .systemLight, .systemDark:
            // System Light / Dark with the colours measured on Icon Composer's renders: closer to ictool than the
            // Gamma 2.2 greys its compiled icons carry (1 → 0.925, 0.192 → 0.078): plus.icon 0.67 vs 1.86 levels.
            if let (a, b) = l.fill.gradientColors(generation: generation) {
                let axis = l.fill.kind == .gradient ? l.fill.axis ?? GradientAxis() : GradientAxis()
                gradient = ([cg(a), cg(b)], CGPoint(x: axis.x0, y: axis.y0), CGPoint(x: axis.x1, y: axis.y1))
            }
        default: break
        }
        return (color, gradient)
    }

    /// Pixels to add on each side so that glass reaching past (or up to) the canvas edge is whole: how far the glass
    /// layers that touch the canvas reach out, plus a margin for their rim and shadow; at most half the canvas per side and
    /// the renderer's 12288 px.
    static func padding(_ plans: [CrossingCompositor.Plan], canvas: CGSize, scale: Double, icon: Bool = false) -> (l: Int, t: Int, r: Int, b: Int) {
        if LaunchEnvironment.values["VITRO_NOPAD"] != nil { return (0, 0, 0, 0) }   // for comparisons
        // An icon is cut to its shape inside the canvas, and Icon Composer renders it at exactly the canvas size.
        if icon { return (0, 0, 0, 0) }
        let bounds = CGRect(origin: .zero, size: canvas)
        var reach = CGRect.null
        for p in plans {
            for spec in [p.base] + (p.variant ?? []) + p.more.flatMap({ $0.variant ?? [] }) {
                for l in spec.layers where l.glass && l.frame.intersects(bounds) { reach = reach.union(l.frame) }
            }
        }
        guard !reach.isNull else { return (0, 0, 0, 0) }
        let margin = (32 * scale).rounded(.up)
        // Touching counts too: once the shape's pixels reach the canvas's outermost row the renderer takes it to go on
        // past the edge (measured: a 1 px gap still loses the rim, 2 px keeps it).
        let near: CGFloat = 2.5
        func side(_ over: CGFloat, _ limit: CGFloat) -> Int { over > -near ? Int(min(max(over, 0) + margin, limit / 2).rounded(.up)) : 0 }
        var pad = (l: side(-reach.minX, canvas.width), t: side(-reach.minY, canvas.height),
                   r: side(reach.maxX - canvas.width, canvas.width), b: side(reach.maxY - canvas.height, canvas.height))
        let maxSide = 12288
        if Int(canvas.width) + pad.l + pad.r > maxSide { let k = Double(maxSide - Int(canvas.width)) / Double(pad.l + pad.r); pad.l = Int(Double(pad.l) * k); pad.r = Int(Double(pad.r) * k) }
        if Int(canvas.height) + pad.t + pad.b > maxSide { let k = Double(maxSide - Int(canvas.height)) / Double(pad.t + pad.b); pad.t = Int(Double(pad.t) * k); pad.b = Int(Double(pad.b) * k) }
        return pad
    }

    /// A part of a renderer image (RGBA half floats), copied into an image of its own.
    /// An image at a pixel size (a background override may come smaller: the renderer stretches it over the canvas,
    /// but growing the canvas pads it by pixels).
    static func sized(_ image: CGImage, _ size: CGSize) -> CGImage {
        guard CGSize(width: image.width, height: image.height) != size, let ctx = Rasterizer.context(like: image, size.width, size.height) else { return image }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(origin: .zero, size: size))
        return ctx.makeImage() ?? image
    }

    static func cropHalf(_ image: CGImage, _ rect: CGRect) -> CGImage? {
        guard let src = HalfImage(image) else { return image.cropping(to: rect) }
        let x0 = Int(rect.minX), y0 = Int(rect.minY), w = Int(rect.width), h = Int(rect.height)
        guard x0 >= 0, y0 >= 0, x0 + w <= src.width, y0 + h <= src.height, let out = CFDataCreateMutable(nil, w * h * 8) else { return nil }
        CFDataSetLength(out, w * h * 8)
        let dst = CFDataGetMutableBytePtr(out)!, from = CFDataGetBytePtr(src.data)!
        let dstRow = w * 8, srcRow = src.rowHalves * 2, xOff = x0 * 8
        if h >= 128 {
            let chunks = 8, rowsPerChunk = (h + chunks - 1) / chunks
            DispatchQueue.concurrentPerform(iterations: chunks) { c in
                let r0 = c * rowsPerChunk, r1 = min(r0 + rowsPerChunk, h)
                for y in r0..<r1 { memcpy(dst + y * dstRow, from + (y0 + y) * srcRow + xOff, dstRow) }
            }
        } else {
            for y in 0..<h { memcpy(dst + y * dstRow, from + (y0 + y) * srcRow + xOff, dstRow) }
        }
        guard let provider = CGDataProvider(data: out), let space = image.colorSpace else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: w * 8, space: space,
                       bitmapInfo: image.bitmapInfo, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// The backdrop a Clear or Tinted icon is drawn over, when it is (see `iconBackdrop`).
    static let backdropLog = LaunchEnvironment.values["VITRO_BDLOG"] != nil
    private func liveBackdrop(_ d: SceneDocument) -> IconBackdrop? {
        guard d.icon != nil, d.appearance.isMono, backgroundOverride == nil, !exporting, !fullBleed, GRRenderer.liveProblem() == nil else { return nil }
        return iconBackdrop
    }

    /// Reuse the icon's captured layers on the serial preview queue. Only the
    /// plate and its sampling rectangle change during a pan or pinch.
    func updateBackdrop(_ b: IconBackdrop, on scene: GRScene, canvasWidth: Double, reuseWallpaper: Bool = false) {
        // Each pan supplies a different short-lived crop. The canvas's
        // asynchronous wallpaper scale cache would never reuse it.
        (scene.backdrop, scene.backdropRect) = backdropImage(b, canvasWidth: canvasWidth, pixelSize: scene.pixelSize, allowCrop: reuseWallpaper)
        scene.compositingSpace = b.space
    }

    /// The backdrop behind the canvas and a margin around it (the plate's edges refract what lies just outside), in
    /// render pixels; kept while neither it nor the size changes.
    private func backdropImage(_ b: IconBackdrop, canvasWidth: Double, pixelSize: CGSize, allowCrop: Bool = true) -> (CGImage, CGRect) {
        let k = pixelSize.width / max(canvasWidth, 1)   // render pixels per canvas unit
        let margin = (0.08 * min(pixelSize.width, pixelSize.height)).rounded()
        let reach = CGRect(origin: .zero, size: pixelSize).insetBy(dx: -margin, dy: -margin)
        if let d = drawnBackdrop, d.backdrop == b, d.reach == reach, d.size == pixelSize { return (d.image, reach) }
        // A picture that is exactly the reach (the exploded view's plate) goes as it is: the plate stretches it.
        if let picture = b.picture, abs(b.pictureRect.minX * k + margin) < 0.5, abs(b.pictureRect.minY * k + margin) < 0.5,
           abs(b.pictureRect.width * k - reach.width) < 0.5, abs(b.pictureRect.height * k - reach.height) < 0.5 {
            return (picture, reach)
        }
        if allowCrop, let picture = b.picture, b.checker == nil, let cut = croppedPicture(picture, b, k: k, margin: margin, reach: reach) {
            if LaunchEnvironment.values["VITRO_CROPCHECK"] != nil {   // the crop against the reach drawn as before
                let drawn = backdropImage(b, canvasWidth: canvasWidth, pixelSize: pixelSize, allowCrop: false).0
                print(String(format: "crop check %d×%d: mean |Δ| %.2f levels, max %d", cut.width, cut.height, Self.meanDiff(cut, drawn).mean, Self.meanDiff(cut, drawn).max))
            }
            drawnBackdrop = (b, reach, pixelSize, cut)
            return (cut, reach)
        }
        if b.picture == nil { scaledLock.lock(); scaled = nil; scaledLock.unlock() }
        let w = Int(reach.width), h = Int(reach.height)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: Rasterizer.sRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return (Self.transparentPixel, reach) }
        // Canvas units, top-left origin → this image's pixels (CG's origin is at the bottom).
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: margin, y: margin)
        ctx.scaleBy(x: k, y: k)
        let shown = CGRect(x: -margin / k, y: -margin / k, width: reach.width / k, height: reach.height / k)
        ctx.setFillColor(b.color)
        ctx.fill(shown)
        if let c = b.checker, c.size > 0 {
            ctx.setFillColor(CGColor(gray: 0.82, alpha: 1)); ctx.fill(shown)
            ctx.setFillColor(CGColor(gray: 0.66, alpha: 1))
            let i0 = Int(((shown.minX - c.origin.x) / c.size).rounded(.down)), i1 = Int(((shown.maxX - c.origin.x) / c.size).rounded(.up))
            let j0 = Int(((shown.minY - c.origin.y) / c.size).rounded(.down)), j1 = Int(((shown.maxY - c.origin.y) / c.size).rounded(.up))
            for j in j0...j1 { for i in i0...i1 where (i + j) & 1 == 1 {
                ctx.fill(CGRect(x: c.origin.x + CGFloat(i) * c.size, y: c.origin.y + CGFloat(j) * c.size, width: c.size, height: c.size))
            } }
        }
        if let picture = b.picture {
            // A wallpaper is many times the canvas: draw from a copy about the screen's size.
            let small = smallVersion(picture)
            ctx.interpolationQuality = .medium
            // Drawn upright in the flipped space: flip it back around its own rect.
            let r = b.pictureRect
            ctx.saveGState()
            ctx.translateBy(x: r.minX, y: r.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(small, in: CGRect(origin: .zero, size: r.size))
            ctx.restoreGState()
        }
        let image = ctx.makeImage() ?? Self.transparentPixel
        drawnBackdrop = (b, reach, pixelSize, image)
        return (image, reach)
    }

    /// Test only: mean and largest difference of two images of one size, 8-bit RGBA levels.
    static func meanDiff(_ a: CGImage, _ b: CGImage) -> (mean: Double, max: Int) {
        guard a.width == b.width, a.height == b.height else { return (-1, -1) }
        func bytes(_ i: CGImage) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: i.width * i.height * 4)
            let c = CGContext(data: &out, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: i.width * 4, space: Rasterizer.sRGB,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.draw(Rasterizer.sdr(i), in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
            return out
        }
        let x = bytes(a), y = bytes(b)
        var sum = 0, m = 0
        for i in 0..<x.count { let d = abs(Int(x[i]) - Int(y[i])); sum += d; m = max(m, d) }
        return (Double(sum) / Double(x.count), m)
    }

    /// A wallpaper is many times the canvas: drawn from a copy about the screen's size. Render queue only.
    private func smallVersion(_ picture: CGImage) -> CGImage {
        if let s = smallPicture, s.source === picture { return s.image }
        let f = min(1, 3200 / CGFloat(max(picture.width, picture.height)))
        let sw = Int(CGFloat(picture.width) * f), sh = Int(CGFloat(picture.height) * f)
        var small = picture
        if f < 1, let c = CGContext(data: nil, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: 0, space: Rasterizer.sRGB,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            c.interpolationQuality = .high
            c.draw(picture, in: CGRect(x: 0, y: 0, width: sw, height: sh))
            small = c.makeImage() ?? picture
        }
        smallPicture = (picture, small)
        return small
    }

    /// Panning over a picture: the picture keeps its size in render pixels and only moves, so it is drawn at that size
    /// once (in the background, when the same size comes a second time: while zooming it changes every frame) and each
    /// frame is a crop of it. Drawing the reach every frame took 15 ms of the 44 a Clear frame took at 1536 px.
    /// nil: draw it as before (the size is new, the drawing is not ready, or the reach runs past the picture).
    private func croppedPicture(_ picture: CGImage, _ b: IconBackdrop, k: CGFloat, margin: CGFloat, reach: CGRect) -> CGImage? {
        let r = b.pictureRect
        let size = CGSize(width: (r.width * k).rounded(), height: (r.height * k).rounded())
        guard size.width >= 1, size.height >= 1, size.width * size.height <= 40_000_000 else { return nil }
        // The picture's top left in the reach image's pixels (top-left origin, as a crop counts).
        let x = (r.minX * k + margin).rounded(), y = (r.minY * k + margin).rounded()
        let crop = CGRect(x: -x, y: -y, width: reach.width, height: reach.height)
        guard crop.minX >= 0, crop.minY >= 0, crop.maxX <= size.width, crop.maxY <= size.height else { return nil }
        scaledLock.lock()
        let ready = scaled, busy = scaling
        scaledLock.unlock()
        if let ready, ready.source === picture, ready.size == size, ready.color == b.color { return ready.image.cropping(to: crop) }
        defer { lastPictureSize = size }
        guard lastPictureSize == size, !(busy?.source === picture && busy?.size == size) else { return nil }
        scaledLock.lock(); scaling = (picture, size); scaledLock.unlock()
        let small = smallVersion(picture), color = b.color
        Self.scaleQueue.async { [weak self] in
            let w = Int(size.width), h = Int(size.height)
            guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: Rasterizer.sRGB,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            c.setFillColor(color)
            c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            c.interpolationQuality = .medium   // as the reach is drawn
            c.draw(small, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let image = c.makeImage(), let self else { return }
            self.scaledLock.lock()
            self.scaled = (picture, color, size, image)
            if self.scaling?.source === picture, self.scaling?.size == size { self.scaling = nil }
            self.scaledLock.unlock()
        }
        return nil
    }

    /// A renderer scene from group descriptions. Every call makes new objects: the fade compositor edits them.
    private func makeScene(_ document: SceneDocument, pixelSize: CGSize, background: CGImage?,
                           groups specs: [GroupSpec], effectScale: Double = 1, plate: (colors: [CGColor], solid: Bool)? = nil,
                           backgroundFrame: CGRect? = nil, region: CGRect? = nil) -> (GRScene, [FadeCompositor.Built]) {
        let scene = GRScene()
        scene.pixelSize = pixelSize
        if let region { scene.region = region }
        scene.lightAngle = document.lightAngle
        scene.lightIntensity = document.lightIntensity
        scene.dark = document.appearance.isDark
        scene.mode = document.appearance.isTinted ? .tint : document.appearance.isMono ? .clear : .color
        if document.appearance.isTinted { scene.tintColor = document.tint.cgColor }
        scene.designGeneration = document.generation
        scene.deviceClass = document.icon != nil ? document.platform.deviceClass : 0
        scene.plateColors = plate?.colors
        scene.plateSolid = plate?.solid ?? false
        scene.shadowInset = document.icon != nil ? shadowInset : 0
        if let b = liveBackdrop(document) {
            let t0 = CFAbsoluteTimeGetCurrent()
            updateBackdrop(b, on: scene, canvasWidth: document.canvasWidth, reuseWallpaper: true)
            if Self.backdropLog { print(String(format: "backdrop image %.1f ms (%.0f×%.0f)", (CFAbsoluteTimeGetCurrent() - t0) * 1000, scene.backdropRect.width, scene.backdropRect.height)) }
        }
        scene.fullBleed = fullBleed && document.appearance.isMono
        scene.steps = GRSteps(rawValue: document.steps & SceneDocument.Steps.renderer)
        if document.icon != nil, iconSteps != 0, LaunchEnvironment.values["VITRO_NOMASK"] == nil {
            // An icon shows as in Icon Composer: cut to the icon shape with its rim. The composited icon render does
            // that once the plate (0x1), rim (0x2 highlights, 0x4 dark edges) and mask (0x800) steps are on. The plate
            // stays clear in Default (the background group below the glass is the fill; measured against ictool 0.75
            // grey levels on average); in Clear the renderer draws its own glass plate (0.24 levels for a one-group icon).
            scene.icon = true
            scene.steps = GRSteps(rawValue: (document.steps & SceneDocument.Steps.renderer) | iconSteps)
        }
        var groups: [GRGroup] = []
        var built: [FadeCompositor.Built] = []
        // An icon in Clear or Tinted has no background: the renderer's plate (clear glass, or the tint) takes its place.
        if let background, backgroundOverride != nil || !(document.icon != nil && document.appearance.isMono) {
            let group = GRGroup()
            group.glass = false; group.specular = false; group.shadowStyle = 0; group.shadowOpacity = 0
            group.translucency = 0; group.blur = 0; group.refractionHeight = 0; group.refractionStrength = 0
            let layer = GRLayer()
            layer.image = background
            layer.frame = backgroundFrame ?? CGRect(origin: .zero, size: pixelSize)
            layer.glass = false
            group.layers = [layer]
            groups.append(group)
        }
        for spec in specs {
            let g = spec.model
            let group = GRGroup()
            group.glass = true
            group.opacity = g.opacity
            group.blendMode = Int32(g.blendMode.rawValue)
            group.individualLighting = g.individualLighting
            group.specular = g.specular != .off
            group.specularPlacement = g.specular.placement
            // The Render pane's Refraction and Blur steps (SceneDocument.Steps) switch them off for the whole scene. With
            // effects off (generation 0) the renderer still bent what lay under a refracting group near its edges
            // (Accessibility Inspector's lens: the arm under it broken, up to 156 levels off), where Icon Composer shows
            // it flat: no refraction then (2026-11-29).
            let blurOn = g.blurOn && document.blurStep
            let refractionOn = g.refractionOn && document.refractionStep && document.generation != 0
            group.blur = blurOn ? g.blur / effectScale : 0
            group.refractionStrength = refractionOn ? g.refractionStrength / effectScale : 0
            group.refractionHeight = refractionOn ? g.refractionHeight / effectScale : 0
            group.translucency = g.translucencyOn ? g.translucency : 0
            group.shadowStyle = g.shadow.rawValue
            group.shadowOpacity = g.shadowOpacity
            group.tag = g.id.uuidString
            group.layers = spec.layers.map { l in
                let layer = GRLayer()
                layer.image = l.image
                layer.imageVersion = UInt(l.version)
                layer.frame = l.frame
                if let v = l.vector {
                    layer.svgURL = v.url
                    layer.frame = v.page
                    layer.fillColor = v.color
                    if let g = v.gradient { layer.gradientColors = g.colors; layer.gradientStart = g.start; layer.gradientEnd = g.end }
                } else {
                    layer.fillColor = l.color
                    if let g = l.gradient { layer.gradientColors = g.colors; layer.gradientStart = g.start; layer.gradientEnd = g.end }
                }
                layer.opacity = l.opacity
                layer.glass = l.glass
                layer.blendMode = l.blend
                return layer
            }
            if let stretch = spec.stretch { FadeCompositor.stretch(group, to: stretch) }
            groups.append(group)
            built.append(.init(model: g, group: group, glassLayers: spec.fadeLayers))
        }
        if groups.isEmpty, plate != nil || (document.icon != nil && document.appearance.isMono) {   // the renderer needs a group to draw anything, the plate included
            let group = GRGroup()
            group.glass = false; group.specular = false; group.shadowStyle = 0; group.shadowOpacity = 0
            let layer = GRLayer()
            layer.image = Self.transparentPixel
            layer.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
            layer.glass = false
            group.layers = [layer]
            groups.append(group)
        }
        scene.groups = groups
        return (scene, built)
    }
}

/// e.g. "IconRendering-120 using hardware renderer".
func GlassRendererInfo() -> String { GRRenderer.environmentInfo() }
