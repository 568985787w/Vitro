import AppKit
import Metal
import QuartzCore

/// A layer tree drawn off screen with CARenderer, in this process (no window server): what System Glass needs for
/// exports, since its backdrop layers sample whatever is drawn below them in the same tree.
enum OffscreenLayers {
    static let device = MTLCreateSystemDefaultDevice()
    static let queue = device?.makeCommandQueue()

    /// Reusable offscreen render target (buffer + texture + CARenderer), kept 2 deep so repeated frames at the same
    /// size do not recreate CARenderer and its Metal pipelines every frame.
    private final class Target {
        let format: MTLPixelFormat
        let spaceName: CFString?
        let w: Int, h: Int, row: Int
        let buffer: MTLBuffer
        let texture: MTLTexture
        let renderer: CARenderer
        init?(device: MTLDevice, queue: MTLCommandQueue, w: Int, h: Int, format: MTLPixelFormat, bpp: Int, space: CGColorSpace) {
            let row = (w * bpp + 255) / 256 * 256
            guard let buffer = device.makeBuffer(length: row * h, options: .storageModeShared) else { return nil }
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            td.usage = [.renderTarget, .shaderRead]
            td.storageMode = .shared
            guard let texture = buffer.makeTexture(descriptor: td, offset: 0, bytesPerRow: row) else { return nil }
            self.format = format
            self.spaceName = space.name
            self.w = w; self.h = h; self.row = row
            self.buffer = buffer
            self.texture = texture
            self.renderer = CARenderer(mtlTexture: texture, options: [kCARendererColorSpace as String: space,
                                                                      kCARendererMetalCommandQueue as String: queue])
        }
    }

    private static let poolLock = NSLock()
    nonisolated(unsafe) private static var pool: [Target] = []

    private static func takeTarget(w: Int, h: Int, format: MTLPixelFormat, bpp: Int, space: CGColorSpace) -> Target? {
        guard let device, let queue else { return nil }
        let name = space.name
        poolLock.lock()
        if let i = pool.firstIndex(where: { $0.w == w && $0.h == h && $0.format == format && $0.spaceName == name }) {
            let t = pool.remove(at: i)
            poolLock.unlock()
            return t
        }
        poolLock.unlock()
        return Target(device: device, queue: queue, w: w, h: h, format: format, bpp: bpp, space: space)
    }

    private static func putTarget(_ t: Target) {
        t.renderer.layer = nil   // do not retain the caller's layer tree or its images
        poolLock.lock()
        pool.insert(t, at: 0)
        if pool.count > 2 { pool.removeLast(pool.count - 2) }
        poolLock.unlock()
    }

    /// `root` (its bounds the image, `size` pixels) drawn into a half-float image in `space` (extended, so values over 1
    /// survive). Layers are in pixels. `passes`: backdrops sample the previous frame's layers below them on the first
    /// frame in some trees, so a second frame is drawn by default.
    static func render(_ root: CALayer, size: CGSize, space: CGColorSpace = CGColorSpace(name: CGColorSpace.extendedSRGB)!,
                       passes: Int = 2) -> CGImage? {
        guard let queue else { return nil }
        let w = Int(size.width), h = Int(size.height)
        guard w > 0, h > 0, w <= 16384, h <= 16384,
              let target = takeTarget(w: w, h: h, format: .rgba16Float, bpp: 8, space: space) else { return nil }
        defer { putTarget(target) }
        target.renderer.layer = root
        target.renderer.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        for _ in 0..<max(passes, 1) {
            if let clear = queue.makeCommandBuffer(), let blit = clear.makeBlitCommandEncoder() {
                blit.fill(buffer: target.buffer, range: 0..<target.buffer.length, value: 0)
                blit.endEncoding()
                clear.commit()
            }
            CATransaction.flush()
            target.renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
            target.renderer.addUpdate(target.renderer.bounds)
            target.renderer.render()
            target.renderer.endFrame()
            let fence = queue.makeCommandBuffer()
            fence?.commit()
            fence?.waitUntilCompleted()
        }
        // The texture's first row is the bottom.
        let out = w * 8, row = target.row
        guard let data = CFDataCreateMutable(nil, out * h) else { return nil }
        CFDataSetLength(data, out * h)
        let dst = CFDataGetMutableBytePtr(data)!
        let src = target.buffer.contents()
        if h >= 64 {
            DispatchQueue.concurrentPerform(iterations: h) { y in
                memcpy(dst + (h - 1 - y) * out, src + y * row, out)
            }
        } else {
            for y in 0..<h { memcpy(dst + (h - 1 - y) * out, src + y * row, out) }
        }
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: out, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// `root` drawn directly into premultiplied RGBA8 sRGB bytes (top row first, `w * 4` bytes a row): half the memory
    /// of half-float and no CPU format conversion when the consumer is the 8-bit iOS simulator helper.
    static func renderRGBA8(_ root: CALayer, size: CGSize, space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!,
                            passes: Int = 1) -> Data? {
        guard let queue else { return nil }
        let w = Int(size.width), h = Int(size.height)
        guard w > 0, h > 0, w <= 16384, h <= 16384,
              let target = takeTarget(w: w, h: h, format: .rgba8Unorm, bpp: 4, space: space) else { return nil }
        defer { putTarget(target) }
        target.renderer.layer = root
        target.renderer.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        for _ in 0..<max(passes, 1) {
            if let clear = queue.makeCommandBuffer(), let blit = clear.makeBlitCommandEncoder() {
                blit.fill(buffer: target.buffer, range: 0..<target.buffer.length, value: 0)
                blit.endEncoding()
                clear.commit()
            }
            CATransaction.flush()
            target.renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
            target.renderer.addUpdate(target.renderer.bounds)
            target.renderer.render()
            target.renderer.endFrame()
            let fence = queue.makeCommandBuffer()
            fence?.commit()
            fence?.waitUntilCompleted()
        }
        let out = w * 4, row = target.row
        var data = Data(count: out * h)
        data.withUnsafeMutableBytes { dst in
            let base = dst.baseAddress!
            let src = target.buffer.contents()
            if h >= 64 {
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    memcpy(base + (h - 1 - y) * out, src + y * row, out)
                }
            } else {
                for y in 0..<h { memcpy(base + (h - 1 - y) * out, src + y * row, out) }
            }
        }
        return data
    }

    /// Renders `root` directly into a caller-provided `MTLTexture` (e.g. backed by a shared `IOSurface`) using a
    /// caller-owned `CARenderer`: zero intermediate buffer and zero CPU pixel copy.
    static func render(_ root: CALayer, into texture: MTLTexture, renderer: inout CARenderer?, space: CGColorSpace) -> Bool {
        guard let queue else { return false }
        let w = texture.width, h = texture.height
        guard w > 0, h > 0 else { return false }
        if let r = renderer {
            r.setDestination(texture)
        } else {
            renderer = CARenderer(mtlTexture: texture, options: [kCARendererColorSpace as String: space,
                                                                 kCARendererMetalCommandQueue as String: queue])
        }
        guard let r = renderer else { return false }
        r.layer = root
        r.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        defer { r.layer = nil }
        if let clear = queue.makeCommandBuffer() {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
            pass.colorAttachments[0].storeAction = .store
            if let enc = clear.makeRenderCommandEncoder(descriptor: pass) {
                enc.endEncoding()
            }
            clear.commit()
        }
        CATransaction.flush()
        r.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        r.addUpdate(r.bounds)
        r.render()
        r.endFrame()
        let fence = queue.makeCommandBuffer()
        fence?.commit()
        fence?.waitUntilCompleted()
        return true
    }
}
