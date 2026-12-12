import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import GlassRenderer

/// `vitro maps`: the renderer's own glass maps for each group (GRMaps records them off the GPU while the icon is
/// finalized). Measured on macOS 27.2 (research probes, 2026-12):
///
/// - Per glass group, the renderer draws the group's shape, finds the distance to its edge with a jump flood (ten or
///   more RG16F passes), writes a half-float RGBA map of the group's region, and copies that onto a canvas-sized one
///   with a 1-pixel border (1026 px for a 1024 canvas): canvas pixel (x, y) is map pixel (x + 1, y + 1). Then a short
///   chain of small blurs ends in the edge blur, canvas-sized: one channel (R8) in Vitro's renders, which turn the
///   renderer's uber shader off; a BGRA8 colour image with it on.
/// - Channels: R height, 0.5 on the shape's edge, rising inside (to about 1 on a wide flat top) and falling outside;
///   G, B the direction into the shape (x right, y down), encoded 0.5 + 0.5 × v; A 1 over the group's region (its
///   bounds and a margin), not the shape. The edge blur is the shape's edge softened (at most about 0.34): what the
///   chromatic shadow is coloured through when the icon is drawn.
/// - The same in every appearance (Default, Dark, Clear and Tinted gave identical bytes); the platform (the watch's
///   round icon) and generation 26 change them.
/// - With the renderer's old insetting (Vitro turns it off: `useLegacyInsetting`), the maps were about 0.81 of the
///   canvas; the placement below follows the map's own size, so both work.
///
/// - At 256 px (257 is already as above; less was not measured) the renderer saves memory: the maps are RGB10A2 (ten bits a channel,
///   alpha two) and the shapes and fields before them an undocumented format, 550; the passes are otherwise the same.
///
/// The passes are recognised by their shape (formats and which texture feeds which), not by shader names, which are
/// hashes that change with the system.
enum GlassMaps {
    struct Failure: Error { let message: String }

    /// One group's maps as the renderer left them.
    struct Native {
        let w: Int, h: Int
        let rgba: [Float]          // w × h × 4: height, direction x, direction y, region; a 1-pixel border
        let edgeW: Int, edgeH: Int
        let edgeChannels: Int      // 1 (R8) or 4 (BGRA8, premultiplied)
        let edge: [UInt8]?
    }

    /// One group's maps on the canvas: what `vitro maps` writes.
    struct Canvas {
        let w: Int, h: Int
        var height: [Float]        // 0.5 on the edge
        var direction: [Float]     // w × h × 2, −1…1, into the shape (y down)
        var shape: [Float]         // coverage, from the height's 0.5 crossing
        var edge: [Float]?         // w × h × edgeChannels (1: grey; 4: RGBA straight)
        var edgeChannels: Int
    }

    struct Capture {
        let canvas: CGSize
        let maps: [String: Native]   // by group id (GroupModel.id)
        let passes: Int
    }

    static let rgba16Float: UInt = 115, rgb10a2: UInt = 90, packedWide: UInt = 550, bgra8: UInt = 80, rg16Float: UInt = 65, r8: UInt = 10

    /// Swaps Metal's methods for recording ones (GRMaps): only `vitro maps` calls this, before it renders anything.
    static func install() throws {
        if let p = GRMaps.install() { throw Failure(message: "can't record the renderer's passes: \(p)") }
    }

    /// Renders `doc` (shown as it should be drawn, its groups only) at `size` pixels wide and keeps its groups' maps.
    static func capture(_ doc: SceneDocument, size: Int) throws -> Capture {
        let engine = RenderEngine()
        engine.iconSteps = 0x001   // the icon's canvas without its mask, as passes draws it
        GRMaps.start()
        let frame = engine.render(doc, scale: Double(size) / doc.canvasWidth, cached: false)
        let records = GRMaps.stop()
        guard frame.image != nil else { throw Failure(message: "the renderer drew nothing") }
        if getenv("VITRO_MAPSLOG") != nil {
            for (k, r) in records.enumerated() {
                FileHandle.standardError.write("finalize \(k): \(Int(r.pixelSize.width))×\(Int(r.pixelSize.height)), \(r.groupTags.count) groups (\(r.groupTags.filter { !$0.isEmpty }.count) tagged), \(r.passes.count) passes\n".data(using: .utf8)!)
            }
        }
        guard let record = records.first(where: { r in r.groupTags.contains { !$0.isEmpty } }) else {
            throw Failure(message: "recorded no finalize: GRMaps isn't seeing the renderer's Metal work")
        }
        return try identify(record)
    }

    /// The maps in one finalize, matched to the scene's groups.
    static func identify(_ r: GRFinalizeRecord) throws -> Capture {
        let passes = r.passes
        if getenv("VITRO_MAPSLOG") != nil {   // the pass structure, to see what changed after a system update
            let names: [UInt: String] = [rgba16Float: "RGBA16F", rgb10a2: "RGB10A2", bgra8: "BGRA8", rg16Float: "RG16F", r8: "R8", 25: "R16F"]
            for p in passes {
                if let dir = getenv("VITRO_MAPSDUMP").map({ String(cString: $0) }), let d = p.pixels {
                    try? d.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(p.index)_\(p.pixelFormat)_\(p.width)x\(p.height).bin"))
                }
                FileHandle.standardError.write("\(p.index) in \(p.inputs.map(\.intValue)) out #\(p.output) \(p.width)×\(p.height) \(names[p.pixelFormat] ?? String(p.pixelFormat))\(p.pixels == nil ? "" : " ✓")\n".data(using: .utf8)!)
            }
        }
        var found: [Native] = []
        var foundOutputs: [Int] = []   // the texture each of `found` was written to
        var open = 0   // found[open...]: maps whose group's edge blur hasn't started, which a merge may still join
        var written = Set<Int>()   // every texture drawn into so far
        // A distance field's result: an RGBA16F (or packed) pass that reads the RG16F one just before it. A group's layers each get
        // one (Image Capture's two-layer platter: two, then a pass merging them).
        var fields = Set<Int>()
        let mapW = Int(r.pixelSize.width) + 2, mapH = Int(r.pixelSize.height) + 2
        func isWide(_ p: GRCapturedPass) -> Bool { [rgba16Float, rgb10a2, packedWide].contains(p.pixelFormat) }
        /// A map's pixels, when they were kept whole (format 550's are not).
        func mapPixels(_ p: GRCapturedPass) -> Data? {
            guard let data = p.pixels, data.count == p.width * p.height * (p.pixelFormat == rgb10a2 ? 4 : 8) else { return nil }
            return data
        }
        func decode(_ p: GRCapturedPass, _ data: Data) -> [Float] {
            data.withUnsafeBytes { raw in
                guard p.pixelFormat == rgb10a2 else { return raw.bindMemory(to: Float16.self).map(Float.init) }
                var out: [Float] = []
                out.reserveCapacity(p.width * p.height * 4)
                for v in raw.bindMemory(to: UInt32.self) {   // red in the lowest bits
                    out.append(Float(v & 1023) / 1023); out.append(Float(v >> 10 & 1023) / 1023)
                    out.append(Float(v >> 20 & 1023) / 1023); out.append(Float(v >> 30) / 3)
                }
                return out
            }
        }
        for (k, p) in passes.enumerated() {
            defer { written.insert(p.output) }
            if p.pixelFormat == bgra8 || p.pixelFormat == r8 { open = found.count; continue }
            if k > 0, isWide(p), passes[k - 1].pixelFormat == rg16Float,
               p.inputs.contains(NSNumber(value: passes[k - 1].output)) {
                fields.insert(p.output)
                continue
            }
            let mapSized = abs(p.width - mapW) <= 4 && abs(p.height - mapH) <= 4
            // A smaller pass made from a field counts as one: at 1024 px Create ML's two-layer group fits each layer's
            // field into a texture its own size (passes 79 and 95), merges those (96) and only then draws the
            // canvas-sized map (97), which reads no field itself.
            if isWide(p), !mapSized, p.inputs.contains(where: { fields.contains($0.intValue) }) {
                fields.insert(p.output)
                continue
            }
            // Layers that each cover most of the canvas get a canvas-sized map each, merged after the last: Grapher's
            // three-layer group at 1024 px, maps 41, 58 and 75, then pass 76 reads two of them into the third; at
            // 512 px the last layer's distance field goes into the merge as it is (pass 62 reads two maps and a
            // field). A merge reads at least one map and joins two or more of: the maps it reads or writes into, the
            // fields it reads. A pass reading one map into a new texture is something else (a copy, or Grapher's top
            // group's alpha-only pass). Only maps whose group's edge blur hasn't begun: the icon's last passes read
            // every group's map to draw the glass (Two's pass 50), with other textures drawn before them; a merge
            // reads nothing drawn in this finalize but the maps and fields (iCloud's pass 98 also reads pass 97's), and
            // joins the last maps found, with none after them left out (Blood Oxygen's last pass reads two groups' maps
            // but not the third group's, found after them; its groups have no edge-blur passes between). And it draws
            // into a new texture, a map or a field: iCloud's pass 121 at 1024 px reads its last two groups' maps into
            // the composite that passes 112–120 have drawn.
            if isWide(p), mapSized, let data = mapPixels(p) {
                let read = Set(p.inputs.map(\.intValue))
                let merged = foundOutputs.indices.filter { $0 >= open && read.contains(foundOutputs[$0]) }
                let into = foundOutputs.indices.filter { $0 >= open && foundOutputs[$0] == p.output && !merged.contains($0) }
                let readsField = !read.isDisjoint(with: fields)
                let openMaps = Set(foundOutputs[open...])
                let other = read.intersection(written).subtracting(openMaps).subtracting(fields)
                let parts = (merged + into).sorted()
                let fresh = !written.contains(p.output) || openMaps.contains(p.output) || fields.contains(p.output)
                if !merged.isEmpty, other.isEmpty, fresh, merged.count + into.count + (readsField ? 1 : 0) >= 2,
                   parts == Array((found.count - parts.count)..<found.count) {
                    fields.removeAll()
                    var m = found[parts[0]]
                    m = Native(w: p.width, h: p.height, rgba: decode(p, data), edgeW: m.edgeW, edgeH: m.edgeH,
                               edgeChannels: m.edgeChannels, edge: m.edge)
                    for i in parts.reversed() { found.remove(at: i); foundOutputs.remove(at: i) }
                    found.insert(m, at: parts[0]); foundOutputs.insert(p.output, at: parts[0])
                    if getenv("VITRO_MAPSLOG") != nil { FileHandle.standardError.write("pass \(p.index) merges \(parts.count) layer maps\n".data(using: .utf8)!) }
                    continue
                }
            }
            // The group's map: canvas-sized with a 1-pixel border (a watch icon's 1088 canvas: 1087 and a border),
            // made from the fields since the last one.
            guard isWide(p), mapSized, !fields.isEmpty,
                  p.inputs.contains(where: { fields.contains($0.intValue) }),
                  let data = mapPixels(p) else { continue }
            fields.removeAll()
            let rgba = decode(p, data)
            // The edge blur ends the chain of small passes that follows: the first canvas-sized R8 or BGRA8 output,
            // before the next group's shape.
            var edge: GRCapturedPass?
            for e in passes[(k + 1)...] {
                if isWide(e) && e.inputs.isEmpty { break }
                if e.pixelFormat == r8 || e.pixelFormat == bgra8, e.width >= mapW - 8, e.height >= mapH - 8, e.pixels != nil { edge = e; break }
            }
            found.append(Native(w: p.width, h: p.height, rgba: rgba, edgeW: edge?.width ?? 0, edgeH: edge?.height ?? 0,
                                edgeChannels: edge?.pixelFormat == r8 ? 1 : 4, edge: edge?.pixels.map { [UInt8]($0) }))
            foundOutputs.append(p.output)
        }
        // Which group each map belongs to: the groups with glass, bottom to top, in the order the maps were made.
        var glassy: [(tag: String, bounds: CGRect)] = []
        for k in r.groupTags.indices where !r.groupTags[k].isEmpty && r.groupHasGlass[k].boolValue {
            glassy.append((r.groupTags[k], r.groupBounds[k].rectValue))
        }
        // No layer with Liquid Glass on: the renderer makes no maps, and that is the answer (66 of 1406 icons scanned).
        if glassy.isEmpty, found.isEmpty { return Capture(canvas: r.pixelSize, maps: [:], passes: passes.count) }
        guard !found.isEmpty else {
            throw Failure(message: "found no glass maps among \(passes.count) render passes: the renderer works differently now (run vitro doctor)")
        }
        guard found.count == glassy.count else {
            throw Failure(message: "found \(found.count) glass maps for \(glassy.count) groups with Liquid Glass: the renderer works differently now (run vitro doctor)")
        }
        var maps: [String: Native] = [:]
        for (m, g) in zip(found, glassy) {
            // A check that the order holds: the map's region overlaps the group's layers.
            let c = regionBounds(m)
            if getenv("VITRO_MAPSLOG") != nil { FileHandle.standardError.write("map region \(c.integral) group bounds \(g.bounds.integral)\n".data(using: .utf8)!) }
            if !c.isNull, !g.bounds.isNull, !c.insetBy(dx: -2, dy: -2).intersects(g.bounds) {
                throw Failure(message: "a glass map lies away from its group: the renderer works differently now (run vitro doctor)")
            }
            maps[g.tag] = m
        }
        return Capture(canvas: r.pixelSize, maps: maps, passes: passes.count)
    }

    /// Where a map's region lies, in canvas pixels.
    static func regionBounds(_ m: Native) -> CGRect {
        var x0 = m.w, x1 = -1, y0 = m.h, y1 = -1
        for y in 0..<m.h { for x in 0..<m.w where m.rgba[(y * m.w + x) * 4 + 3] > 0.5 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        guard x1 >= 0 else { return .null }
        let p = place(m)
        return CGRect(x: (Double(x0) - p.ox) / p.k.x, y: (Double(y0) - p.oy) / p.k.y,
                      width: Double(x1 - x0 + 1) / p.k.x, height: Double(y1 - y0 + 1) / p.k.y)
    }

    /// The map's 1-pixel border and its scale against the canvas, `size` canvas pixels: map = canvas × k + offset.
    static func place(_ m: Native, canvas: CGSize? = nil) -> (k: CGPoint, ox: Double, oy: Double) {
        let content = CGSize(width: m.w - 2, height: m.h - 2)
        let c = canvas ?? content
        return (CGPoint(x: content.width / c.width, y: content.height / c.height), 1, 1)
    }

    // MARK: Onto the canvas

    /// The maps on a w × h canvas. At the renderer's size (the usual case) a copy without the border; otherwise
    /// bilinear, centred.
    static func onCanvas(_ m: Native, w: Int, h: Int) -> Canvas {
        let p = place(m, canvas: CGSize(width: w, height: h))
        var height = [Float](repeating: 0, count: w * h)
        var direction = [Float](repeating: 0, count: w * h * 2)
        m.rgba.withUnsafeBufferPointer { src in
            for y in 0..<h {
                let sy = (Double(y) + 0.5) * p.k.y - 0.5 + p.oy
                for x in 0..<w {
                    guard let v = bilinear(src, m.w, m.h, 4, (Double(x) + 0.5) * p.k.x - 0.5 + p.ox, sy), v[3] > 0 else { continue }
                    let i = y * w + x
                    let a = min(1, v[3])
                    // Outside the region the texture holds nothing: fade to "no height".
                    height[i] = v[0] * a
                    direction[i * 2] = (v[1] * 2 - 1) * a
                    direction[i * 2 + 1] = (v[2] * 2 - 1) * a
                }
            }
        }
        // The shape: where the height crosses 0.5, antialiased by how fast it changes there.
        var shape = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                guard height[i] > 0 else { continue }
                let gx = (height[y * w + min(x + 1, w - 1)] - height[y * w + max(x - 1, 0)]) / 2
                let gy = (height[min(y + 1, h - 1) * w + x] - height[max(y - 1, 0) * w + x]) / 2
                let g = (gx * gx + gy * gy).squareRoot()
                let d = height[i] - 0.5
                shape[i] = g > 1e-5 ? max(0, min(1, d / g + 0.5)) : (d >= 0 ? 1 : 0)
            }
        }
        var edge: [Float]?
        let n = m.edgeChannels
        if let e = m.edge, m.edgeW > 1, m.edgeH > 1 {
            // No border: the edge blur covers the canvas at its own size.
            let kx = Double(m.edgeW) / Double(w), ky = Double(m.edgeH) / Double(h)
            var out = [Float](repeating: 0, count: w * h * n)
            let values: [Float] = e.map { Float($0) / 255 }
            values.withUnsafeBufferPointer { src in
                for y in 0..<h {
                    let sy = (Double(y) + 0.5) * ky - 0.5
                    for x in 0..<w {
                        guard let v = bilinear(src, m.edgeW, m.edgeH, n, (Double(x) + 0.5) * kx - 0.5, sy) else { continue }
                        let o = (y * w + x) * n
                        if n == 1 { out[o] = v[0]; continue }
                        let a = v[3]   // BGRA, premultiplied → RGBA straight
                        guard a > 0 else { continue }
                        out[o] = min(1, v[2] / a); out[o + 1] = min(1, v[1] / a); out[o + 2] = min(1, v[0] / a); out[o + 3] = a
                    }
                }
            }
            edge = out
        }
        return Canvas(w: w, h: h, height: height, direction: direction, shape: shape, edge: edge, edgeChannels: n)
    }

    /// `channels` (1 or 4) at (sx, sy) in a w × h image, clamped to its edge pixels; nil well off it.
    static func bilinear(_ d: UnsafeBufferPointer<Float>, _ w: Int, _ h: Int, _ channels: Int, _ sx: Double, _ sy: Double) -> SIMD4<Float>? {
        guard sx > -1, sy > -1, sx < Double(w), sy < Double(h) else { return nil }
        let x0 = Int(floor(sx)), y0 = Int(floor(sy))
        let fx = Float(sx - Double(x0)), fy = Float(sy - Double(y0))
        func v(_ x: Int, _ y: Int) -> SIMD4<Float> {
            let o = (min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)) * channels
            return channels == 1 ? SIMD4(d[o], 0, 0, 0) : SIMD4(d[o], d[o + 1], d[o + 2], d[o + 3])
        }
        if fx == 0, fy == 0 { return v(x0, y0) }
        let top = v(x0, y0) * (1 - fx) + v(x0 + 1, y0) * fx
        let bottom = v(x0, y0 + 1) * (1 - fx) + v(x0 + 1, y0 + 1) * fx
        return top * (1 - fy) + bottom * fy
    }

    // MARK: Files

    /// 16-bit grey, the values as they are, tagged with the usual grey (gamma 2.2) so an editor shows 0.5 as mid grey and
    /// levels work on the numbers. Tagged linear, previews brightened 0.5 to about 0.73.
    static func writeGray(_ v: [Float], w: Int, h: Int, to url: URL) throws {
        var data = [UInt16](repeating: 0, count: w * h)
        for i in 0..<(w * h) { data[i] = UInt16((max(0, min(1, v[i])) * 65535).rounded()).bigEndian }
        try write(data.withUnsafeBytes { Data($0) }, w: w, h: h, channels: 1, bits: 16, alpha: false,
                  space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, to: url)
    }

    /// Direction as 16-bit RGB: R = 0.5 + 0.5 x, G = 0.5 + 0.5 y (y down), B 0.5; no direction is mid grey.
    static func writeDirection(_ v: [Float], w: Int, h: Int, to url: URL) throws {
        var data = [UInt16](repeating: 0, count: w * h * 3)
        func q(_ f: Float) -> UInt16 { UInt16((max(0, min(1, f)) * 65535).rounded()).bigEndian }
        for i in 0..<(w * h) {
            data[i * 3] = q(0.5 + 0.5 * v[i * 2]); data[i * 3 + 1] = q(0.5 + 0.5 * v[i * 2 + 1]); data[i * 3 + 2] = q(0.5)
        }
        try write(data.withUnsafeBytes { Data($0) }, w: w, h: h, channels: 3, bits: 16, alpha: false,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, to: url)
    }

    /// Three channels of values as 16-bit RGB (sRGB tag), each clamped to 0…1.
    static func writeRGB16(_ v: [Float], w: Int, h: Int, to url: URL) throws {
        var data = [UInt16](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h * 3) { data[i] = UInt16((max(0, min(1, v[i])) * 65535).rounded()).bigEndian }
        try write(data.withUnsafeBytes { Data($0) }, w: w, h: h, channels: 3, bits: 16, alpha: false,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, to: url)
    }

    /// The edge colour, 8-bit sRGB with straight alpha.
    static func writeColor(_ v: [Float], w: Int, h: Int, to url: URL) throws {
        var data = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h * 4) { data[i] = UInt8((max(0, min(1, v[i])) * 255).rounded()) }
        try write(Data(data), w: w, h: h, channels: 4, bits: 8, alpha: true, space: CGColorSpace(name: CGColorSpace.sRGB)!, to: url)
    }

    /// A grey map as written: its values, w × h.
    static func readGray(_ url: URL) -> (w: Int, h: Int, v: [Float])? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let im = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let ctx = CGContext(data: nil, width: im.width, height: im.height, bitsPerComponent: 16, bytesPerRow: im.width * 2,
                                  space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!,
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
              let data = ctx.data else { return nil }
        ctx.draw(im, in: CGRect(x: 0, y: 0, width: im.width, height: im.height))
        let p = data.bindMemory(to: UInt16.self, capacity: im.width * im.height)
        return (im.width, im.height, (0..<(im.width * im.height)).map { Float(p[$0]) / 65535 })
    }

    private static func write(_ bytes: Data, w: Int, h: Int, channels: Int, bits: Int, alpha: Bool, space: CGColorSpace, to url: URL) throws {
        var info = alpha ? CGImageAlphaInfo.last.rawValue : CGImageAlphaInfo.none.rawValue
        if bits == 16 { info |= CGBitmapInfo.byteOrder16Big.rawValue }
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: bits, bitsPerPixel: bits * channels, bytesPerRow: w * channels * bits / 8,
                                  space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw Failure(message: "could not write \(url.lastPathComponent)")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw Failure(message: "could not write \(url.lastPathComponent)") }
    }
}
