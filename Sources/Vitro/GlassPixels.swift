import CoreGraphics
import Foundation
import IOSurface

/// The pixel conversions around an iOS System Glass piece, done directly instead of through Core Graphics and Core
/// Image. The canvas is premultiplied RGBA half floats in extended sRGB; the helper takes and gives premultiplied RGBA8
/// in sRGB, the same curve: so going from one to the other is clipping and scaling each value, nothing else.
///
/// Measured 2026-12-04 at 3610 × 2030 (two iOS pieces of ~1500 × 1260 px, turning the light): drawing the piece's
/// backdrop into the helper's format took 12.5 ms a piece (Core Graphics' half-float conversion), laying the result
/// back 7–9 ms (Core Image's upload and readback); light turns went from 98 to 68 ms a frame. The backdrop comes out
/// byte for byte as Core Graphics drew it; the laid-back piece is the helper's values exactly, where Core Image's half
/// floats were up to 0.125 levels off (an Icon Glass group above can turn that into a few levels: measured with
/// `VITRO_DUMPPARTS`). `VITRO_GLASSPIXELS=cg` goes the old way for both, `fillcg` / `patchcg` for one of them.
enum GlassPixels {
    static let filling = !["cg", "fillcg"].contains(LaunchEnvironment.values["VITRO_GLASSPIXELS"] ?? "")
    static let patching = !["cg", "patchcg"].contains(LaunchEnvironment.values["VITRO_GLASSPIXELS"] ?? "")
    private static let u8ToHalf: [Float16] = (0..<256).map { Float16(Float($0) / 255) }

    /// `b`'s pixels. The last few pictures read are kept with their pixels: a stack part below that did not change (the
    /// background while a group is dragged or the light turns) gives the same image every frame, and reading a
    /// renderer's image copies the whole picture into new, zeroed memory (1.2 ms a frame at 1440 × 810, Instruments
    /// 2026-12-04). Pictures are immutable, so the same object has the same pixels.
    static func pixels(_ b: CGImage) -> CFData? {
        pixelLock.lock()
        if let hit = recentPixels.first(where: { $0.image === b }) { pixelLock.unlock(); return hit.data }
        pixelLock.unlock()
        guard let data = b.dataProvider?.data else { return nil }
        pixelLock.lock()
        recentPixels.append((b, data))
        if recentPixels.count > 2 { recentPixels.removeFirst(recentPixels.count - 2) }   // (each holds a copy of a picture: 66 MB at 4K)
        pixelLock.unlock()
        return data
    }
    private static let pixelLock = NSLock()
    nonisolated(unsafe) private static var recentPixels: [(image: CGImage, data: CFData)] = []

    /// A picture these conversions read and write: RGBA half floats, premultiplied, extended sRGB or sRGB, host order.
    static func isCanvasFormat(_ b: CGImage) -> Bool {
        guard b.bitsPerComponent == 16, b.bitsPerPixel == 64, b.bitmapInfo.contains(.floatComponents),
              b.alphaInfo == .premultipliedLast, let name = b.colorSpace?.name else { return false }
        let order = b.bitmapInfo.intersection(.byteOrderMask)
        guard order == .byteOrder16Little || order == [] else { return false }
        return name == CGColorSpace.extendedSRGB || name == CGColorSpace.sRGB
    }

    /// `rect` (pixels of `b`, y down, whole pixels) of `b` into `dst`: premultiplied RGBA8 sRGB, `rect`'s size, top row
    /// first, `dstBytesPerRow` bytes a row (default `w * 4`). What lies outside `b` is left as it is (zero: transparent).
    /// As Core Graphics draws an extended picture into an 8-bit sRGB context at headroom 1: each colour clipped to [0, alpha],
    /// then rounded. false: not a picture in the canvas format.
    /// `data`: `b`'s pixels if already read (for a renderer's image, reading them copies the whole picture).
    static func backdrop(_ b: CGImage, data known: CFData? = nil, rect: CGRect, into dst: UnsafeMutableRawPointer,
                         dstBytesPerRow: Int? = nil, w: Int, h: Int) -> Bool {
        guard isCanvasFormat(b), rect == rect.integral, Int(rect.width) == w, Int(rect.height) == h else { return false }
        let srcPtr: UnsafePointer<UInt8>
        let bpr: Int
        let videoSurface = VideoFrames.surface(of: b)
        let keptData: CFData?
        if let s = videoSurface {
            // VideoFrames.image keeps its IOSurface locked read-only while `b` lives: read directly with zero copy.
            srcPtr = UnsafePointer(s.baseAddress.assumingMemoryBound(to: UInt8.self))
            bpr = s.bytesPerRow
            keptData = nil
        } else {
            guard let data = known ?? pixels(b), CFDataGetLength(data) >= b.bytesPerRow * b.height,
                  let ptr = CFDataGetBytePtr(data) else { return false }
            srcPtr = ptr
            bpr = b.bytesPerRow
            keptData = data
        }
        defer { _ = keptData; _ = videoSurface }
        let r = rect.intersection(CGRect(x: 0, y: 0, width: b.width, height: b.height))
        let dstBpr = dstBytesPerRow ?? (w * 4)
        // Clear any border outside `b` when writing into a reused IOSurface.
        if r.isEmpty {
            if dstBpr == w * 4 { memset(dst, 0, dstBpr * h) } else { for y in 0..<h { memset(dst + y * dstBpr, 0, w * 4) } }
            return true
        }
        let x0 = Int(r.minX), y0 = Int(r.minY), pw = Int(r.width), ph = Int(r.height)
        let ox = x0 - Int(rect.minX), oy = y0 - Int(rect.minY)
        if ox > 0 || oy > 0 || ox + pw < w || oy + ph < h {
            if dstBpr == w * 4 { memset(dst, 0, dstBpr * h) } else { for y in 0..<h { memset(dst + y * dstBpr, 0, w * 4) } }
        }
        let out = dst.assumingMemoryBound(to: UInt8.self)
        let zero = SIMD4<Float>(repeating: 0)
        let scale = SIMD4<Float>(repeating: 255)
        let half = SIMD4<Float>(repeating: 0.5)
        DispatchQueue.concurrentPerform(iterations: ph) { row in
            let s = UnsafeRawPointer(srcPtr + (y0 + row) * bpr + x0 * 8).assumingMemoryBound(to: Float16.self)
            let d = out + (oy + row) * dstBpr + ox * 4
            for i in 0..<pw {
                let k = i * 4
                let a = min(max(Float(s[k + 3]), 0), 1)
                let v = SIMD4<Float>(Float(s[k]), Float(s[k + 1]), Float(s[k + 2]), a)
                let hi = SIMD4<Float>(a, a, a, 1)
                let q = pointwiseMin(pointwiseMax(v, zero), hi) * scale + half
                d[k] = UInt8(q.x)
                d[k + 1] = UInt8(q.y)
                d[k + 2] = UInt8(q.z)
                d[k + 3] = UInt8(q.w)
            }
        }
        return true
    }

    /// `b` with `rect` (pixels, y down) replaced by `piece` (the helper's: premultiplied RGBA8 sRGB, `rect`'s size),
    /// where it lies in `b`. nil (composite it the general way) when `b` is not in the canvas format or the piece is not
    /// opaque there: then it is not simply what is shown.
    static func patch(_ b: CGImage, data known: CFData? = nil, with piece: CGImage, at rect: CGRect) -> CGImage? {
        guard isCanvasFormat(b), rect == rect.integral, piece.width == Int(rect.width), piece.height == Int(rect.height),
              piece.bitsPerComponent == 8, piece.bitsPerPixel == 32, piece.alphaInfo == .premultipliedLast,
              !piece.bitmapInfo.contains(.floatComponents), piece.colorSpace?.name == CGColorSpace.sRGB,
              let pieceData = piece.dataProvider?.data, CFDataGetLength(pieceData) >= piece.bytesPerRow * piece.height,
              let p = CFDataGetBytePtr(pieceData) else { return nil }
        return patchBytes(b, data: known, piecePtr: p, pieceBpr: piece.bytesPerRow, pieceH: piece.height, flipped: false, at: rect)
    }

    /// As `patch(_:with:at:)`, reading directly from a locked `IOSurface` (`pair.output`, first row the bottom when `flipped`):
    /// skips the intermediate `Data` allocation, CPU row-flip copy and `CGImage` wrapper.
    static func patch(_ b: CGImage, data known: CFData? = nil, surface: IOSurfaceRef, w: Int, h: Int, flipped: Bool = true, at rect: CGRect) -> CGImage? {
        guard isCanvasFormat(b), rect == rect.integral, w == Int(rect.width), h == Int(rect.height) else { return nil }
        let p = IOSurfaceGetBaseAddress(surface).assumingMemoryBound(to: UInt8.self)
        return patchBytes(b, data: known, piecePtr: p, pieceBpr: IOSurfaceGetBytesPerRow(surface), pieceH: h, flipped: flipped, at: rect)
    }

    private static func patchBytes(_ b: CGImage, data known: CFData?, piecePtr p: UnsafePointer<UInt8>,
                                   pieceBpr pbr: Int, pieceH: Int, flipped: Bool, at rect: CGRect) -> CGImage? {
        let r = rect.intersection(CGRect(x: 0, y: 0, width: b.width, height: b.height))
        guard !r.isEmpty else { return b }
        let x0 = Int(r.minX), y0 = Int(r.minY), pw = Int(r.width), ph = Int(r.height)
        let ox = x0 - Int(rect.minX), oy = y0 - Int(rect.minY), bpr = b.bytesPerRow

        // Opaque where it lands: then compositing it over `b` is the piece itself. Rows in parallel, each writing only
        // its own flag (one shared flag written from every thread was a data race).
        var rowOpaque = [Bool](repeating: true, count: ph)
        rowOpaque.withUnsafeMutableBufferPointer { flags in
            DispatchQueue.concurrentPerform(iterations: ph) { row in
                let srcRow = flipped ? (pieceH - 1 - (oy + row)) : (oy + row)
                let s = UnsafeRawPointer(p + srcRow * pbr + ox * 4).assumingMemoryBound(to: UInt32.self)
                for i in 0..<pw where (s[i] & 0xFF00_0000) != 0xFF00_0000 { flags[row] = false; break }
            }
        }
        guard !rowOpaque.contains(false) else { return nil }

        let outBytes = bpr * b.height
        let out: CFMutableData
        if let s = VideoFrames.surface(of: b) {
            guard let buf = CFDataCreateMutable(nil, outBytes) else { return nil }
            CFDataSetLength(buf, outBytes)
            let dst = CFDataGetMutableBytePtr(buf)!
            let src = s.baseAddress
            let sbpr = s.bytesPerRow, rowBytes = b.width * 8, h = b.height
            let chunks = 8, rowsPerChunk = (h + chunks - 1) / chunks
            DispatchQueue.concurrentPerform(iterations: chunks) { c in
                let r0 = c * rowsPerChunk, r1 = min(r0 + rowsPerChunk, h)
                guard r0 < r1 else { return }
                if sbpr == bpr {
                    memcpy(dst + r0 * bpr, src + r0 * bpr, (r1 - r0) * bpr)
                } else {
                    for y in r0..<r1 { memcpy(dst + y * bpr, src + y * sbpr, rowBytes) }
                }
            }
            out = buf
        } else {
            guard let source = known ?? pixels(b), CFDataGetLength(source) >= outBytes,
                  let copy = CFDataCreateMutableCopy(nil, 0, source) else { return nil }
            out = copy
        }
        guard let dst = CFDataGetMutableBytePtr(out) else { return nil }
        u8ToHalf.withUnsafeBufferPointer { t in
            DispatchQueue.concurrentPerform(iterations: ph) { row in
                let srcRow = flipped ? (pieceH - 1 - (oy + row)) : (oy + row)
                let s = p + srcRow * pbr + ox * 4
                let d = UnsafeMutableRawPointer(dst + (y0 + row) * bpr + x0 * 8).assumingMemoryBound(to: Float16.self)
                for i in 0..<(pw * 4) { d[i] = t[Int(s[i])] }
            }
        }
        guard let provider = CGDataProvider(data: out) else { return nil }
        return CGImage(width: b.width, height: b.height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: bpr, space: b.colorSpace!,
                       bitmapInfo: b.bitmapInfo, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
