import AppKit

// A layer's Image fill (Vitro's own; Icon Composer's fills are colours and gradients only): the layer is drawn as its
// shape, filled with another layer's artwork or a picture, laid on the canvas where that artwork lies (or the picture
// covering the canvas), as if seen through the shape. hello's Dark strokes show the Default background this way: the
// strokes stay their SVG, so Crossings, rims and specular work on them, where a bitmap of coloured strokes had none.
//
// The source layer is taken as the canvas shows it now, hidden or not (its position, size and own fill; not its opacity
// or its group's glass). Drawing goes through the layer's bitmap: an SVG with an image fill is handed to the renderer as
// a bitmap instead of vector artwork, like any image.
//
// In a .icon the fill is kept in the layer's "vitro" key ("image-fills": variant → {"layer": id} or {"image-name": …});
// Icon Composer reads "system-light" there. "Save Vitro Effects into Icon" bakes the difference into its effects group.

extension SceneDocument {
    /// Sets each layer image fill's `source` and `placement` (see `Fill`), for drawing.
    mutating func resolveImageFills() {
        guard groups.contains(where: { $0.layers.contains { $0.fill.kind == .image } }) else { return }
        let d = self
        for gi in groups.indices {
            for li in groups[gi].layers.indices where groups[gi].layers[li].fill.kind == .image {
                let l = groups[gi].layers[li], g = groups[gi]
                let target = d.frame(of: l, in: g)
                guard target.width > 0, target.height > 0, let (path, rect) = d.imageFillSource(l.fill) else { continue }
                groups[gi].layers[li].fill.source = path
                groups[gi].layers[li].fill.placement = [(rect.minX - target.minX) / target.width, (rect.minY - target.minY) / target.height,
                                                        rect.width / target.width, rect.height / target.height]
            }
        }
    }

    /// The file an image fill draws and where it lies on the canvas.
    func imageFillSource(_ f: Fill) -> (path: String, rect: CGRect)? {
        if let id = f.imageLayer {
            guard let (gi, li) = indices(ofLayer: id) else { return nil }
            var s = groups[gi].layers[li]
            let g = groups[gi]
            let rect = frame(of: s, in: g)
            if mirrored(s, in: g) { s.mirrored = true }
            // A picture in its own colours is drawn from its file; anything else from its bitmap.
            if s.kind == .image, [.automatic, .none].contains(s.fill.kind), s.mirrored != true, FileManager.default.fileExists(atPath: s.path) {
                return (s.path, rect)
            }
            if s.fill.kind == .image { s.fill = Fill(kind: .automatic) }   // a fill of a fill: its artwork's own colours
            return ImageFill.rendered(s).map { ($0, rect) }
        }
        guard !f.imagePath.isEmpty, FileManager.default.fileExists(atPath: f.imagePath),
              let size = Rasterizer.naturalSize(path: f.imagePath), size.width > 0, size.height > 0 else { return nil }
        let w = canvasWidth, h = canvasHeight, k = max(w / size.width, h / size.height)
        return (f.imagePath, CGRect(x: (w - size.width * k) / 2, y: (h - size.height * k) / 2, width: size.width * k, height: size.height * k))
    }

    /// Layers an image fill can show, for the inspector's menu: every layer but `except`, top first.
    func imageFillLayers(except id: UUID) -> [(id: UUID, name: String)] {
        groups.reversed().flatMap { g in g.layers.reversed().filter { $0.id != id && $0.highlight == nil }.map { ($0.id, $0.name) } }
    }

    /// Layer ids image fills point at (saved with their layers so the link survives).
    var imageFillLayerIDs: Set<UUID> {
        var out = Set<UUID>()
        for g in groups {
            for l in g.layers {
                if let id = l.fill.imageLayer { out.insert(id) }
                for (_, v) in l.variants?.overrides("fill") ?? [] { if case .fill(let f) = v, let id = f.imageLayer { out.insert(id) } }
                if case .fill(let f)? = l.variants?.base["fill"], let id = f.imageLayer { out.insert(id) }
            }
        }
        return out
    }
}

enum ImageFill {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var files: [String: String] = [:]

    /// A layer's artwork as a PNG in this launch's imports folder (about 2048 px on its long side), made once per look.
    static func rendered(_ l: LayerModel) -> String? {
        let size = l.contentSize
        guard size.width > 0, size.height > 0, l.scale > 0 else { return nil }
        let pixelScale = 2048 / (max(size.width, size.height) * l.scale)
        let key = Rasterizer.key(l, pixelScale: pixelScale)
        lock.lock()
        if let known = files[key], FileManager.default.fileExists(atPath: known) { lock.unlock(); return known }
        lock.unlock()
        guard let image = Rasterizer.image(for: l, pixelScale: pixelScale) else { return nil }
        let folder = ImportsFolder.session.appendingPathComponent("Image fills")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        lock.lock()
        let url = folder.appendingPathComponent("\(files.count + 1).png")
        lock.unlock()
        guard Rasterizer.writePNG(image, to: url) else { return nil }
        lock.lock()
        files[key] = url.path
        lock.unlock()
        return url.path
    }

    /// Fills `rect` of `ctx` (holding the layer's artwork) with the fill's source where the artwork is: its alpha kept,
    /// its colours replaced; outside the source, nothing.
    static func draw(_ fill: Fill, in ctx: CGContext, rect: CGRect) {
        guard fill.drawsImage, let p = fill.placement, let path = fill.source,
              let layer = CGContext(data: nil, width: ctx.width, height: ctx.height, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: ctx.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        // Placement is y down in the frame; CG's origin is bottom-left.
        let r = CGRect(x: rect.minX + p[0] * rect.width, y: rect.maxY - (p[1] + p[3]) * rect.height, width: p[2] * rect.width, height: p[3] * rect.height)
        layer.interpolationQuality = .high
        if Rasterizer.isSVG(path) {
            guard let svg = NSImage(contentsOfFile: Rasterizer.drawableSVG(path)) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: layer, flipped: false)
            svg.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            guard let image = Rasterizer.load(path: path) else { return }
            layer.draw(image, in: r)
        }
        guard let picture = layer.makeImage() else { return }
        ctx.saveGState()
        ctx.setBlendMode(.sourceIn)
        ctx.draw(picture, in: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        ctx.restoreGState()
    }
}
