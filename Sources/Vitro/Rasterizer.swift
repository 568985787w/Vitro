import AppKit
import CoreText
import ImageIO
import UniformTypeIdentifiers
import GlassRenderer

/// Turns layer descriptions into bitmaps for the renderer. Pure functions; safe off the main thread.
enum Rasterizer {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    /// 8-bit premultiplied BGRA, the order the system draws and composites in.
    static let bgra = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    static let extendedSRGB = CGColorSpace(name: CGColorSpace.extendedSRGB)!

    static func context(_ width: Double, _ height: Double) -> CGContext? {
        guard let (w, h) = pixels(width, height) else { return nil }
        return CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// Half-float extended sRGB, for colours outside sRGB.
    static func extendedContext(_ width: Double, _ height: Double) -> CGContext? {
        guard let (w, h) = pixels(width, height) else { return nil }
        return CGContext(data: nil, width: w, height: h, bitsPerComponent: 16, bytesPerRow: 0, space: extendedSRGB,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
    }

    /// The most pixels a bitmap here has, 16384 × 16384. Past it a size is a mistake: CG made a 62 TB bitmap for a layer
    /// a file scaled 100000 times (lazily, until copying it failed), and a scale of 1e19 overflowed Int.
    static let maxPixels = 16384.0 * 16384

    /// A bitmap's size in whole pixels, at least 1 × 1; nil when it is not a number or over `maxPixels`.
    private static func pixels(_ width: Double, _ height: Double) -> (Int, Int)? {
        let w = max(1, width.rounded()), h = max(1, height.rounded())
        guard width.isFinite, height.isFinite, w * h <= maxPixels else { return nil }
        return (Int(w), Int(h))
    }

    /// The most pixels a side a layer's bitmap gets. Drawing one took about five times its memory at once (measured): over
    /// 5 GB at 16384 a side, more than an 8 GB Mac has, about 1.3 GB at 8192.
    /// With no limit, a 1024 pt SVG at 2000% passed 5 GB in the app, and a layer at 100000% crashed it.
    static let maxLayerSide = 8192.0

    /// The pixels per canvas unit to draw a layer whose page is `size` at, for a render of `pixelScale`: as asked, or
    /// fewer where its bitmap would get larger than `maxLayerSide` a side, or than 16384 canvas units (16 icon canvases)
    /// take in the render, so a small render of a huge layer draws a small bitmap. Such a layer is drawn softer than
    /// asked (in a 1024-pixel render, one over 8 canvases wide; 4 in a 2048-pixel one); an SVG the renderer draws from
    /// its file stays sharp up to 16384 pixels (`RenderEngine.renderFrame`). The renderer places the bitmap by the
    /// layer's frame, whatever its pixels. nil when the size is not a number.
    static func affordable(_ pixelScale: Double, page size: CGSize, layer l: LayerModel) -> Double? {
        let side = max(size.width, size.height) * pixelScale * l.scale
        guard side.isFinite, size.width.isFinite, size.height.isFinite else { return nil }
        let most = min(maxLayerSide, 16384 * pixelScale)
        return side > most ? pixelScale * most / side : pixelScale
    }

    /// `image` as an SDR picture: a copy that says content headroom 1 when it says more. The renderer's images say 1.2,
    /// and since macOS 15 drawing one into an 8-bit context tone maps all of it (3–4 levels darker in light appearances,
    /// about 1 in dark); the copy is drawn as it is, extended values clipped, as a PNG of it holds them (measured on
    /// vitro doctor's disc against ictool: 4.16 levels drawn straight, 0.29 from the copy, 0.27 from the PNG). Anything
    /// that draws a render into 8 bits to measure it goes through this; float contexts keep the values and need not.
    static func sdr(_ image: CGImage) -> CGImage {
        image.contentHeadroom > 1 ? CGImageCreateCopyWithContentHeadroom(1, image) ?? image : image
    }

    /// A context to redraw `image` into without losing its range: half floats for a float (extended) image, whose
    /// values an 8-bit context would tone map since macOS 15 (all of it a few levels darker), else 8-bit.
    static func context(like image: CGImage, _ width: Double, _ height: Double) -> CGContext? {
        image.bitmapInfo.contains(.floatComponents) || image.bitsPerComponent > 8 ? extendedContext(width, height) : context(width, height)
    }

    static func textSize(_ string: String, font: NSFont) -> CGSize {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string.isEmpty ? " " : string, attributes: [.font: font]))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        return CGSize(width: ceil(width), height: ceil(ascent + descent))
    }

    // MARK: Layers

    /// A cache key that changes whenever the bitmap would. `pixelScale` = output pixels per canvas unit.
    static func key(_ l0: LayerModel, pixelScale: Double) -> String {
        let l = LayerRotation.materialized(l0)   // a rotated layer: its rotated file (Rotation.swift)
        let s = pixelScale * l.scale
        let turned = l.rotates ? "|turn|\(LayerRotation.normalized(l.rotation ?? 0))|\(l.flipped == true)|\(LayerRotation.stretch(l))" : ""   // being transformed
        let content: String = switch l.kind {
        case .shape: "shape|\(l.width)|\(l.height)|\(l.radius)|\(String(describing: l.shape))"
        case .text: "text|\(l.text)|\(l.fontSize)|\(l.fontWeight)|\(String(describing: l.typeStyle))"
        case .image: "image|\(l.path)|\(l.width)|\(l.height)"
        case .vector: "vector|\(l.vector?.hashValue ?? 0)|\(l.width)|\(l.height)"
        case .ring: "ring|\((l.ring ?? RingSpec()).hashValue)"
        case .grid: "grid|\((l.grid ?? BlueprintGridSpec()).hashValue)"
        }
        return "\(content)|\(l.fill.hashValue)|\(s)" + turned + (l.mirrored == true ? "|mirrored" : "") + (l.displayP3 == true ? "|p3" : "")
    }

    /// Whether a layer's bitmap needs colours outside sRGB: Display P3 artwork (an SVG read as P3 or with colours tagged
    /// so, a bitmap in a wide colour space) or a fill outside sRGB. Those are drawn in half-float extended sRGB, as a
    /// wide background is; 8-bit sRGB clipped them before the renderer saw them (P3 (32, 96, 192) came out (40, 96, 192)).
    static func wide(_ l: LayerModel) -> Bool {
        if l.fill.kind == .solid || l.fill.kind == .gradient {
            let colours = l.fill.kind == .solid ? [l.fill.color] : l.fill.isMultiStop ? l.fill.allStops.map(\.color) : l.fill.gradientColors.map { [$0.0, $0.1] } ?? []
            if colours.contains(where: { c in [c.r, c.g, c.b].contains { $0 < 0 || $0 > 1 } }) { return true }
        }
        guard l.kind == .image else { return false }
        if isSVG(l.path) { return l.displayP3 == true || svgTagsColours(l.path) }
        return wideBitmaps(l.path)
    }

    /// Whether an SVG gives colours a colour space (`color(display-p3 …)`, as Vitro writes a P3 import's colours).
    private static func svgTagsColours(_ path: String) -> Bool {
        remembered("tagged|" + path) { (try? String(contentsOfFile: path, encoding: .utf8))?.contains("color(") ?? false }
    }

    /// Whether a bitmap file is in a colour space wider than sRGB (Display P3 and the like).
    private static func wideBitmaps(_ path: String) -> Bool {
        remembered("wide|" + path) { decoded(path)?.colorSpace?.isWideGamutRGB ?? false }
    }

    /// A yes or no about a file, worked out once per path and modification date.
    private static func remembered(_ key: String, _ work: () -> Bool) -> Bool {
        let path = String(key.drop { $0 != "|" }.dropFirst())
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let k = "\(key)|\(modified)"
        drawnAreaLock.lock()
        if let known = answers[k] { drawnAreaLock.unlock(); return known }
        drawnAreaLock.unlock()
        let value = work()
        drawnAreaLock.lock()
        answers[k] = value
        drawnAreaLock.unlock()
        return value
    }
    nonisolated(unsafe) private static var answers: [String: Bool] = [:]

    static func image(for l0: LayerModel, pixelScale: Double) -> CGImage? {
        let l = LayerRotation.materialized(l0)   // a rotated layer: its rotated file (Rotation.swift)
        // Being transformed (a ⌘T drag): turned here, in memory, instead of its rotated file (Rotation.swift).
        let turn = l.rotates ? LayerRotation.turn(l) : nil
        let size = turn?.grown ?? l.contentSize
        guard let density = affordable(pixelScale, page: size, layer: l) else { return nil }
        let scale = density * l.scale
        guard let ctx = wide(l) ? extendedContext(size.width * scale, size.height * scale)
                                : context(size.width * scale, size.height * scale) else { return nil }
        let w = Double(ctx.width), h = Double(ctx.height)
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        // Draw the artwork in its own colours (white for shapes and text), then recolour per fill. A mirrored layer
        // (right to left) flips its artwork's whole page; the fill keeps its direction, as the system draws it.
        if l.mirrored == true {
            ctx.saveGState()
            ctx.translateBy(x: w, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        }
        if let turn {
            var art = l
            art.rotation = nil
            art.flipped = nil
            art.stretch = nil
            art.mirrored = nil
            art.width = turn.page.width
            art.height = turn.page.height
            ctx.saveGState()
            ctx.concatenate(turn.pixelTransform(scale: scale))
            let drawn = drawArtwork(art, in: ctx, w: turn.page.width * scale, h: turn.page.height * scale, scale: scale)
            ctx.restoreGState()
            guard drawn else { return nil }
        } else {
            guard drawArtwork(l, in: ctx, w: w, h: h, scale: scale) else { return nil }
        }
        if l.mirrored == true { ctx.restoreGState() }
        // An SVG's gradient spans what it draws, not its page (as Icon Composer places SVGs by their drawn part).
        // A Crossings piece spans the whole SVG's drawing, as its layer does (CrossingPieces.source(of:)).
        var span = rect
        if turn.map({ !$0.bitmap }) ?? (l.kind == .image && isSVG(l.path)), l.fill.gradientColors != nil,
           let drawn = (turn == nil ? CrossingPieces.source(of: l.path) : nil).map({ wholeDrawing(l, source: $0, pixelScale: pixelScale) })
                       ?? ctx.makeImage().flatMap(contentRect) {
            span = CGRect(x: drawn.minX, y: h - drawn.maxY, width: drawn.width, height: drawn.height)
        }
        recolor(ctx, rect: rect, span: span, fill: l.fill)
        return ctx.makeImage()
    }

    /// Draws a layer's artwork in its own colours (white for shapes and text) filling a w × h pixel page (y up),
    /// `scale` pixels per canvas unit. False when there is nothing to draw it from.
    private static func drawArtwork(_ l: LayerModel, in ctx: CGContext, w: Double, h: Double, scale: Double) -> Bool {
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        switch l.kind {
        case .shape:
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            // Shapes are laid out y down (a star's point at the top), the bitmap y up: turn the outline over.
            var down = CGAffineTransform(translationX: 0, y: h).scaledBy(x: 1, y: -1)
            if let p = Shapes.path(l.shape, in: rect, radius: l.radius * scale).copy(using: &down) { ctx.addPath(p) }
            ctx.fillPath()
        case .ring:
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.addPath(ConcentricRing.path(l.ring ?? RingSpec(), in: rect))
            ctx.fillPath(using: .evenOdd)
        case .grid:
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.addPath(BlueprintGrid.path(l.grid ?? BlueprintGridSpec(), in: rect))
            ctx.fillPath(using: .evenOdd)
        case .text:
            // The glyph outlines the .icon's SVG has (TextLayout.swift), so the canvas and the file agree.
            if let glyphs = TextLayout.layout(l).path {
                ctx.saveGState()
                ctx.scaleBy(x: scale, y: scale)
                ctx.setFillColor(CGColor(gray: 1, alpha: 1))
                ctx.addPath(glyphs)
                ctx.fillPath()
                ctx.restoreGState()
            }
        case .image:
            if isSVG(l.path) {
                // Vector: draw at the output size so edges stay sharp at any zoom.
                // Gradients get the renderer's mixing (SVGGradients); colours their P3 reading first.
                let file = URL(fileURLWithPath: drawableSVG(l.path))
                var source = l.displayP3 == true ? displayP3SVG(file) : file
                // A layer with a fill of its own is the SVG's shape to the renderer: partial opacities count as full.
                if [.solid, .gradient, .systemLight, .systemDark].contains(l.fill.kind) || l.fill.drawsImage { source = shapeSVG(source) }
                guard let svg = NSImage(contentsOfFile: gradientSVG(source).path) else { return false }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                svg.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
                NSGraphicsContext.restoreGraphicsState()
            } else {
                guard let source = load(path: l.path) else { return false }
                ctx.interpolationQuality = .high
                ctx.draw(source, in: rect)
            }
        case .vector:
            guard let art = l.vector else { return false }
            ctx.translateBy(x: 0, y: h)   // the art is y-down, like the canvas
            ctx.scaleBy(x: 1, y: -1)
            drawVector(art, in: ctx, size: CGSize(width: w, height: h))
            ctx.scaleBy(x: 1, y: -1)
            ctx.translateBy(x: 0, y: -h)
        }
        return true
    }

    /// Where the SVG a piece was cut from draws, in the piece's bitmap (pixels, top-left origin): the same page, so the
    /// same bitmap size. Worked out once per look and size.
    private static func wholeDrawing(_ piece: LayerModel, source: String, pixelScale: Double) -> CGRect? {
        var whole = piece
        whole.path = source
        let key = "whole|" + Self.key(whole, pixelScale: pixelScale)
        drawnAreaLock.lock()
        if let known = wholeDrawings[key] { drawnAreaLock.unlock(); return known }
        drawnAreaLock.unlock()
        let rect = image(for: whole, pixelScale: pixelScale).flatMap(contentRect)
        drawnAreaLock.lock()
        wholeDrawings[key] = rect
        drawnAreaLock.unlock()
        return rect
    }
    nonisolated(unsafe) private static var wholeDrawings: [String: CGRect?] = [:]

    /// Draws vector art filling `size` (y-down coordinates), in its own colours.
    static func drawVector(_ art: VectorArt, in ctx: CGContext, size: CGSize, color: CGColor? = nil) {
        let (path, width) = art.fitted(to: size)
        if let fill = art.fill {
            ctx.setFillColor(color ?? fill.cgColor)
            ctx.addPath(path)
            ctx.fillPath(using: art.evenOdd ? .evenOdd : .winding)
        }
        if let stroke = art.stroke, width > 0 {
            ctx.setStrokeColor(color ?? stroke.cgColor)
            ctx.setLineWidth(width)
            ctx.setLineCap(art.cap)
            ctx.setLineJoin(art.join)
            ctx.setMiterLimit(art.miterLimit)
            ctx.addPath(path)
            ctx.strokePath()
        }
    }

    /// Keeps the artwork's alpha and replaces its colour. Automatic and None keep the original colours (Icon
    /// Composer's None: measured identical to Automatic in Default; unlike Automatic it keeps them in Dark too).
    private static func recolor(_ ctx: CGContext, rect: CGRect, span: CGRect, fill: Fill) {
        switch fill.kind {
        case .automatic, .none, .video:   // (no movies on layers)
            return
        case .image:   // a layer's image fill (ImageFill.swift); unresolved, the artwork keeps its colours
            ImageFill.draw(fill, in: ctx, rect: rect)
            return
        case .solid:
            ctx.setBlendMode(.sourceIn)
            let c = fill.color   // extended: a colour outside sRGB keeps it in a wide bitmap
            ctx.setFillColor(CGColor(colorSpace: extendedSRGB, components: [c.r, c.g, c.b, c.a])!)
            ctx.fill(rect)
        case .gradient, .systemLight, .systemDark:
            ctx.setBlendMode(.sourceIn)
            ctx.saveGState()
            ctx.clip(to: rect)
            drawGradient(ctx, fill, rect: span, eased: true)
            ctx.restoreGState()
        }
        ctx.setBlendMode(.normal)
    }

    /// Icon Composer eases a layer's gradient along its axis (smoothstep, measured with ictool); the background's runs
    /// straight.
    private static func drawGradient(_ ctx: CGContext, _ fill: Fill, rect: CGRect, eased: Bool = false, axis: GradientAxis? = nil) {
        guard let (c0, c1) = fill.gradientColors else { return }
        // Mixed in gamma-encoded extended sRGB, as Icon Composer does: colours outside sRGB are not clipped before
        // mixing (measured on a Display P3 gradient). More than two colours (GradientStops.swift): each run eased alike.
        var components: [CGFloat] = [], locations: [CGFloat] = []
        if fill.isMultiStop {
            (components, locations) = fill.gradientComponents(eased: eased)
        } else {
            let a0 = [c0.r, c0.g, c0.b, c0.a], a1 = [c1.r, c1.g, c1.b, c1.a]
            let n = eased ? 33 : 2
            for i in 0..<n {
                let t = Double(i) / Double(n - 1), k = eased ? t * t * (3 - 2 * t) : t
                for j in 0..<4 { components.append(a0[j] + (a1[j] - a0[j]) * k) }
                locations.append(t)
            }
        }
        guard let gradient = CGGradient(colorSpace: extendedSRGB, colorComponents: components, locations: locations, count: locations.count) else { return }
        // The axis is in unit coordinates, y down; CG's origin is bottom-left.
        let a = axis ?? (fill.kind == .gradient ? fill.axis ?? GradientAxis() : GradientAxis())
        func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: rect.minX + x * rect.width, y: rect.maxY - y * rect.height) }
        ctx.drawLinearGradient(gradient, start: point(a.x0, a.y0), end: point(a.x1, a.y1),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    // MARK: Background

    static func backgroundKey(_ fill: Fill, canvas: CGSize, pixelScale: Double, icon: Bool) -> String {
        "bg|\(fill.hashValue)|\(canvas.width)|\(canvas.height)|\(pixelScale)|\(icon)"
    }

    /// nil for a transparent background. For an icon, gradients run as in Icon Composer: top to bottom whatever the
    /// orientation, from 100 to 924 pt of the 1024 canvas (macOS's icon body), the end colours beyond (measured).
    /// `background`'s pixels in `area` only (render pixels, y down): a movie's frame is made for that part alone, anything
    /// else drawn whole and cut (the caller keeps the whole one).
    static func backgroundPart(_ fill: Fill, canvas: CGSize, pixelScale: Double, area: CGRect, whole: () -> CGImage?) -> CGImage? {
        if fill.kind == .video, let path = fill.videoPath,
           let frame = VideoFrames.image(path, time: fill.videoTime,
                                         size: CGSize(width: (canvas.width * pixelScale).rounded(), height: (canvas.height * pixelScale).rounded()),
                                         area: area) {
            return frame
        }
        return whole().flatMap { cutOut($0, area) }
    }

    /// A part of an image (pixels, y down) in an image of its own, in the same format: its own pixels, not a view
    /// into the larger image's (the renderer reads an image's pixels from its data provider).
    static func cutOut(_ image: CGImage, _ rect: CGRect) -> CGImage? {
        let r = rect.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !r.isEmpty else { return nil }
        if r.width == CGFloat(image.width), r.height == CGFloat(image.height) { return image }
        if HalfImage(image) != nil, let cut = RenderEngine.cropHalf(image, r) { return cut }
        guard let ctx = context(like: image, r.width, r.height) else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: -r.minX, y: r.maxY - CGFloat(image.height), width: CGFloat(image.width), height: CGFloat(image.height)))
        return ctx.makeImage()
    }

    static func background(_ fill: Fill, canvas: CGSize, pixelScale: Double, icon: Bool = false) -> CGImage? {
        if fill.kind == .none { return nil }
        // A movie's frame, made by Core Image straight in the canvas's format (no movie: the test card, below).
        if fill.kind == .video, let path = fill.videoPath,
           let frame = VideoFrames.image(path, time: fill.videoTime,
                                         size: CGSize(width: (canvas.width * pixelScale).rounded(), height: (canvas.height * pixelScale).rounded())) {
            return frame
        }
        // Colours outside sRGB (a Display P3 fill) need a bitmap that keeps them: 8-bit sRGB would clip them before the
        // renderer sees them (Finder.icon's P3 blue came out 7 levels off ictool's).
        let colours: [RGBA] = fill.kind == .solid || fill.kind == .automatic ? [fill.color]
            : fill.gradientColors.map { [$0.0, $0.1] } ?? []
        let wide = fill.kind != .image && colours.contains { c in [c.r, c.g, c.b].contains { $0 < 0 || $0 > 1 } }
        guard let ctx = wide ? extendedContext(canvas.width * pixelScale, canvas.height * pixelScale)
                             : context(canvas.width * pixelScale, canvas.height * pixelScale) else { return nil }
        let w = Double(ctx.width), h = Double(ctx.height), rect = CGRect(x: 0, y: 0, width: w, height: h)
        switch fill.kind {
        case .solid, .automatic:
            let c = fill.color
            ctx.setFillColor(CGColor(colorSpace: extendedSRGB, components: [c.r, c.g, c.b, c.a])!)
            ctx.fill(rect)
        case .gradient, .systemLight, .systemDark:
            if icon {
                let inset = h * 100 / 1024
                drawGradient(ctx, fill, rect: rect.insetBy(dx: 0, dy: inset), axis: GradientAxis())
            } else {
                drawGradient(ctx, fill, rect: rect)
            }
        case .video:
            drawTestCard(ctx, width: w, height: h)
        case .image:
            if !fill.imagePath.isEmpty, let source = load(path: fill.imagePath) {
                let sw = Double(source.width), sh = Double(source.height), k = max(w / sw, h / sh)
                ctx.interpolationQuality = .high
                ctx.draw(source, in: CGRect(x: (w - sw * k) / 2, y: (h - sh * k) / 2, width: sw * k, height: sh * k))
            } else {
                drawTestCard(ctx, width: w, height: h)
            }
        case .none:
            break
        }
        return ctx.makeImage()
    }

    /// The image on a larger bitmap, `pad` pixels more on each side (left, top, right, bottom), its edge rows and
    /// columns stretched outward: the backdrop for glass that runs past the canvas.
    static func extended(_ image: CGImage, pad: (l: Int, t: Int, r: Int, b: Int)) -> CGImage? {
        let w = image.width, h = image.height
        guard let ctx = context(like: image, Double(w + pad.l + pad.r), Double(h + pad.t + pad.b)) else { return nil }
        let W = CGFloat(ctx.width), H = CGFloat(ctx.height)
        // CG's origin is bottom-left: the image's top edge sits pad.t below the top.
        let x0 = CGFloat(pad.l), y0 = CGFloat(pad.b), iw = CGFloat(w), ih = CGFloat(h)
        ctx.interpolationQuality = .none
        func strip(_ r: CGRect, from src: CGRect) {   // src in image pixels, top-left origin
            if r.width > 0, r.height > 0, let piece = image.cropping(to: src) { ctx.draw(piece, in: r) }
        }
        let fw = CGFloat(w - 1), fh = CGFloat(h - 1)
        strip(CGRect(x: 0, y: y0, width: x0, height: ih), from: CGRect(x: 0, y: 0, width: 1, height: ih))               // left
        strip(CGRect(x: x0 + iw, y: y0, width: W - x0 - iw, height: ih), from: CGRect(x: fw, y: 0, width: 1, height: ih)) // right
        strip(CGRect(x: x0, y: y0 + ih, width: iw, height: H - y0 - ih), from: CGRect(x: 0, y: 0, width: iw, height: 1))   // top
        strip(CGRect(x: x0, y: 0, width: iw, height: y0), from: CGRect(x: 0, y: fh, width: iw, height: 1))                // bottom
        strip(CGRect(x: 0, y: y0 + ih, width: x0, height: H - y0 - ih), from: CGRect(x: 0, y: 0, width: 1, height: 1))     // corners
        strip(CGRect(x: x0 + iw, y: y0 + ih, width: W - x0 - iw, height: H - y0 - ih), from: CGRect(x: fw, y: 0, width: 1, height: 1))
        strip(CGRect(x: 0, y: 0, width: x0, height: y0), from: CGRect(x: 0, y: fh, width: 1, height: 1))
        strip(CGRect(x: x0 + iw, y: 0, width: W - x0 - iw, height: y0), from: CGRect(x: fw, y: fh, width: 1, height: 1))
        ctx.draw(image, in: CGRect(x: x0, y: y0, width: iw, height: ih))
        return ctx.makeImage()
    }

    static func load(path: String) -> CGImage? {
        if isSVG(path) {   // ImageIO does not read SVG; AppKit does
            guard let svg = NSImage(contentsOfFile: drawableSVG(path)), svg.size.width > 0, svg.size.height > 0 else { return nil }
            var rect = CGRect(origin: .zero, size: svg.size)
            return svg.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }
        return decoded(path)
    }

    /// Decoded bitmaps by file, so a new preview resolution only resamples (measured: re-reading the PNGs was the
    /// largest part of re-rasterizing an icon while zooming). Keyed by path and modification date.
    /// At most 256 MB of them (it had no limit: a file saved again added another copy under its new date); one dropped
    /// is decoded again from its file, the same pixels.
    private static let bitmaps: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.totalCostLimit = 256 << 20
        return c
    }()

    private static func decoded(_ path: String) -> CGImage? {
        let date = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(path)|\(date)" as NSString
        if let image = bitmaps.object(forKey: key) { return image }
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), let image = upright(source) else { return nil }
        bitmaps.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    /// A picture of an image file turned as the file says (its EXIF orientation), as Icon Composer draws it. It was drawn
    /// as its pixels lie: a photo taken upright lay on its side.
    static func upright(_ source: CGImageSource, _ index: Int = 0) -> CGImage? {
        guard orientation(source, index) != 1, let size = pixelSize(source, index) else {
            return CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        // A “thumbnail” of its own size: the same pixels, turned (its depth and color space stay).
        return CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(size.width, size.height), kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    /// The EXIF orientation of a picture, 1 (upright) to 8.
    private static func orientation(_ source: CGImageSource, _ index: Int) -> Int {
        let o = (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])?[kCGImagePropertyOrientation] as? Int ?? 1
        return (1...8).contains(o) ? o : 1
    }

    /// The size in pixels of a picture as `upright` gives it, without decoding it.
    static func pixelSize(_ source: CGImageSource, _ index: Int = 0) -> CGSize? {
        guard let p = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Double, let h = p[kCGImagePropertyPixelHeight] as? Double else { return nil }
        return orientation(source, index) >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    /// Whether a bitmap file's pixels lie turned or flipped in it (see `upright`).
    static func turned(_ path: String) -> Bool {
        !isSVG(path) && remembered("turned|" + path) {
            CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil).map { orientation($0, 0) != 1 } ?? false
        }
    }

    /// `image` in 8-bit sRGB.
    static func rgb(_ image: CGImage) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()
    }

    /// The part of a bitmap with anything drawn in it (pixels, top-left origin); nil if it is empty.
    static func contentRect(_ image: CGImage) -> CGRect? {
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: sRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = ctx.data else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let a = data.assumingMemoryBound(to: UInt8.self)
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        for y in 0..<h {
            let row = a + y * w * 4 + 3   // alpha
            var first = -1, last = -1
            for x in 0..<w where row[x * 4] != 0 { if first < 0 { first = x }; last = x }
            if first >= 0 { x0 = min(x0, first); x1 = max(x1, last); y0 = min(y0, y); y1 = y }
        }
        guard x1 >= 0 else { return nil }
        return CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)   // the context's rows run top to bottom in memory
    }

    private static let drawnAreaLock = NSLock()
    nonisolated(unsafe) private static var drawnAreas: [String: CGRect?] = [:]

    /// What an SVG draws, as a fraction of its page (y down); nil for other files, empty or unreadable SVGs. Cached.
    static func svgDrawnArea(path: String) -> CGRect? {
        guard isSVG(path) else { return nil }
        drawnAreaLock.lock()
        if let known = drawnAreas[path] { drawnAreaLock.unlock(); return known }
        drawnAreaLock.unlock()
        var area: CGRect?
        if let svg = NSImage(contentsOfFile: drawableSVG(path)), svg.size.width > 0, svg.size.height > 0 {
            let k = 1024 / max(svg.size.width, svg.size.height)
            let w = max(1, (svg.size.width * k).rounded()), h = max(1, (svg.size.height * k).rounded())
            if let ctx = context(w, h) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                svg.draw(in: CGRect(x: 0, y: 0, width: w, height: h), from: .zero, operation: .sourceOver, fraction: 1)
                NSGraphicsContext.restoreGraphicsState()
                if let r = ctx.makeImage().flatMap(contentRect) {
                    area = CGRect(x: r.minX / w, y: r.minY / h, width: r.width / w, height: r.height / h)
                }
            }
        }
        drawnAreaLock.lock()
        drawnAreas[path] = area
        drawnAreaLock.unlock()
        return area
    }

    /// Whether an SVG paints in light colours only, Icon Composer's test for giving an Automatic-filled layer the icon's
    /// fill in Dark (see `RenderEngine.appearanceRules`): every fill and stroke colour of every shape, and every stop of
    /// their gradients, as CoreSVG reads them (`GRSVGPaintColors`, IconComposerFoundation's own walk), is light, whether
    /// it shows or not. No colours (only `none` or `currentColor`) counts as light, as there. Checked with ictool: a dark
    /// shape hidden under a white one, at opacity 0 or 0.3, or a thin dark outline keep the artwork's colours; white at
    /// half opacity does not. Before, every opaque pixel was looked at (the first three counted as light).
    static func svgIsLight(path: String) -> Bool {
        guard isSVG(path) else { return false }
        drawnAreaLock.lock()
        if let known = lightSVGs[path] { drawnAreaLock.unlock(); return known }
        drawnAreaLock.unlock()
        var light = false
        if let data = FileManager.default.contents(atPath: drawableSVG(path)), let colors = GRSVGPaintColors(data) {
            light = colors.allSatisfy { isLight(($0 as! CGColor)) }
        }
        drawnAreaLock.lock()
        lightSVGs[path] = light
        drawnAreaLock.unlock()
        return light
    }

    nonisolated(unsafe) private static var lightSVGs: [String: Bool] = [:]

    /// HSL lightness, (max + min) / 2, of a colour in Display P3: the measure IconComposerFoundation's `Color.isBright`
    /// (≥ 0.85) and `isDark` (≤ 0.15) and its Dark rules use (the space fits ictool: #D9D9D9 and #FFBCBC count as light,
    /// #D6D6D6 and #FFB8B8 do not; in sRGB #FFB8B8 would).
    static func lightness(_ c: CGColor) -> Double? {
        guard let p3 = CGColorSpace(name: CGColorSpace.displayP3),
              let k = c.converted(to: p3, intent: .defaultIntent, options: nil)?.components, k.count >= 3 else { return nil }
        return (max(k[0], k[1], k[2]) + min(k[0], k[1], k[2])) / 2
    }
    static func lightness(_ c: RGBA) -> Double {
        let cg = CGColor(colorSpace: CGColorSpace(name: CGColorSpace.extendedSRGB)!, components: [c.r, c.g, c.b, 1])
        return cg.flatMap { lightness($0) } ?? (max(c.r, c.g, c.b) + min(c.r, c.g, c.b)) / 2
    }

    /// Icon Composer's `Color.isBright`: HSL lightness at least 0.85 in Display P3 (alpha ignored).
    static let lightArtwork = 0.85
    static func isLight(_ c: RGBA) -> Bool { lightness(c) >= lightArtwork }
    static func isLight(_ c: CGColor) -> Bool { (lightness(c) ?? 0) >= lightArtwork }

    static func isSVG(_ path: String) -> Bool { path.lowercased().hasSuffix(".svg") }

    /// The SVG to hand the renderer: the file itself, or a copy without fully transparent shapes. SF Symbols exports
    /// start with an invisible `<rect opacity="0">` the size of the symbol, and the renderer's generation 26 draws it as a
    /// white rectangle over the symbol (Icon Composer shows the same in its 26 preview; generation 27 and the bitmap
    /// drawing ignore it, and ictool's 27 export matches the file as it is, so only 26 gets the copy). The same copy has
    /// unfilled strokes as filled outlines and no other shapes that draw nothing, which 26 would fill (`SVGStrokes`).
    /// Copies are kept by path and modification date.
    static func rendererSVG(path: String) -> URL {
        let url = URL(fileURLWithPath: path)
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(path)|\(modified)"
        drawnAreaLock.lock()
        if let known = rendererSVGs[key] { drawnAreaLock.unlock(); return known }
        drawnAreaLock.unlock()
        var out = url
        if let text = try? String(contentsOf: url, encoding: .utf8) {
            var cleaned = text.replacingOccurrences(of: invisibleShape, with: "", options: .regularExpression)
            if let c = SVGStrokes.converted(cleaned) { cleaned = c.text }   // unfilled strokes as outlines, no invisible shapes
            if cleaned != text {
                let dir = ImportsFolder.root.appendingPathComponent("SVG", isDirectory: true)   // kept between launches
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                // FNV-1a: stable between launches (String.hashValue is not), so a file keeps one copy.
                let hash = key.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
                let copy = dir.appendingPathComponent(String(hash, radix: 16) + "-" + url.lastPathComponent.suffix(100))
                if (try? cleaned.write(to: copy, atomically: true, encoding: .utf8)) != nil { out = copy }
            }
        }
        drawnAreaLock.lock()
        rendererSVGs[key] = out
        drawnAreaLock.unlock()
        return out
    }

    nonisolated(unsafe) private static var rendererSVGs: [String: URL] = [:]

    /// A copy of an SVG with its page flipped left to right (a mirrored layer, see `SceneDocument.mirrored`), for the
    /// renderer: its content goes in a group mirrored about the viewBox's centre. Kept like `rendererSVG`'s copies.
    static func mirroredSVG(_ url: URL) -> URL { copy(of: url, tag: "mirrored", mirroredSVGText) }

    /// A copy of an SVG with its untagged colours written as Display P3 (`SVGColors.displayP3`), for a document that
    /// reads them so (`SceneDocument.svgDisplayP3`). Kept like `rendererSVG`'s copies.
    static func displayP3SVG(_ url: URL) -> URL { copy(of: url, tag: "p3") { SVGColors.displayP3($0) } }

    /// A copy of an SVG with its partial opacities made full (`SVGShapes.opaque`), for a layer with its own fill.
    static func shapeSVG(_ url: URL) -> URL { copy(of: url, tag: "shape") { SVGShapes.opaque($0) } }

    /// A copy of an SVG whose gradients mix as the renderer's do (`SVGGradients.densified`), for Vitro's own bitmaps.
    static func gradientSVG(_ url: URL) -> URL { copy(of: url, tag: "gradients") { SVGGradients.densified($0) } }

    /// The file to hand CoreSVG (AppKit's and the renderer's SVG reader) for an SVG: itself, or a copy without the `<use>`
    /// elements that show themselves (`SVGLoops`), which CoreSVG follows for ever. Anything else is itself.
    static func drawableSVG(_ path: String) -> String {
        guard isSVG(path) else { return path }
        return copy(of: URL(fileURLWithPath: path), tag: "unlooped") { SVGLoops.broken($0) }.path
    }

    /// An SVG's text changed by `change` in a copy kept in the imports folder's SVG folder (by path, modification date and
    /// `tag`); the file itself when `change` gives nothing or the same text.
    private static func copy(of url: URL, tag: String, _ change: (String) -> String?) -> URL {
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(tag)|\(url.path)|\(modified)"
        drawnAreaLock.lock()
        if let known = rendererSVGs[key] { drawnAreaLock.unlock(); return known }
        drawnAreaLock.unlock()
        var out = url
        if let text = try? String(contentsOf: url, encoding: .utf8), let changed = change(text), changed != text {
            let dir = ImportsFolder.root.appendingPathComponent("SVG", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let hash = key.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
            let copy = dir.appendingPathComponent(String(hash, radix: 16) + "-" + url.lastPathComponent.suffix(100))
            if (try? changed.write(to: copy, atomically: true, encoding: .utf8)) != nil { out = copy }
        }
        drawnAreaLock.lock()
        rendererSVGs[key] = out
        drawnAreaLock.unlock()
        return out
    }

    /// An SVG's text with everything inside its root element mirrored about the page's vertical centre line.
    static func mirroredSVGText(_ text: String) -> String? {
        guard let open = text.range(of: #"<svg\b[^>]*>"#, options: .regularExpression),
              let close = text.range(of: "</svg>", options: .backwards), close.lowerBound >= open.upperBound else { return nil }
        let tag = String(text[open])
        func attribute(_ name: String) -> String? {
            guard let r = tag.range(of: #"(?<![-\w])"# + name + #"\s*=\s*["']([^"']*)["']"#, options: .regularExpression) else { return nil }
            let m = String(tag[r])
            guard let q = m.firstIndex(where: { $0 == "\"" || $0 == "'" }) else { return nil }
            return String(m[m.index(after: q)...].dropLast())
        }
        var left = 0.0, width: Double?
        if let box = attribute("viewBox") {
            let n = box.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
            if n.count == 4 { left = n[0]; width = n[2] }
        }
        if width == nil, let w = attribute("width") { width = Double(w.trimmingCharacters(in: CharacterSet(charactersIn: "0123456789.-").inverted)) }
        guard let width, width > 0 else { return nil }
        return String(text[..<open.upperBound]) + "<g transform=\"matrix(-1 0 0 1 \(2 * left + width) 0)\">"
            + String(text[open.upperBound..<close.lowerBound]) + "</g>" + String(text[close.lowerBound...])
    }

    /// A self-closing shape element whose own `opacity` is 0 (not `fill-opacity` or `stroke-opacity`).
    private static let invisibleShape = #"<(?:rect|path|circle|ellipse|polygon|polyline|line)\b[^>]*?(?<![-\w])opacity\s*=\s*["']0*(?:\.0*)?["'][^>]*/>"#

    /// An image file's size in points, as Icon Composer places it: an SVG's own size, a bitmap's pixels. Kept for the
    /// file as it is: an icon's layers may share one (61 layers of a 30,000-element SVG took 5 s and 1.8 GB to open,
    /// the SVG read for each).
    static func naturalSize(path: String) -> CGSize? {
        let key = (try? FileManager.default.attributesOfItem(atPath: path)).map {
            "\(path)|\(($0[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)|\(($0[.size] as? NSNumber)?.intValue ?? -1)"
        }
        if let key {
            drawnAreaLock.lock()
            let known = naturalSizes[key]
            drawnAreaLock.unlock()
            if let known { return known }
        }
        let size: CGSize? = autoreleasepool {
            if isSVG(path) { return NSImage(contentsOfFile: drawableSVG(path)).map(\.size).flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil } }
            return load(path: path).map { CGSize(width: $0.width, height: $0.height) }
        }
        if let key {
            drawnAreaLock.lock()
            naturalSizes[key] = .some(size)
            drawnAreaLock.unlock()
        }
        return size
    }
    nonisolated(unsafe) private static var naturalSizes: [String: CGSize?] = [:]   // drawnAreaLock

    /// Gradient, hard edges and text: makes refraction and blur easy to judge. Laid out for 16:9, stretched otherwise.
    private static func drawTestCard(_ ctx: CGContext, width: Double, height: Double) {
        ctx.saveGState()
        ctx.scaleBy(x: width / 1920, y: height / 1080)
        let colors: [CGFloat] = [1.0, 0.36, 0.22, 1, 0.55, 0.25, 0.85, 1, 0.16, 0.36, 1.0, 1]
        if let gradient = CGGradient(colorSpace: sRGB, colorComponents: colors, locations: nil, count: 3) {
            ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 1080), end: CGPoint(x: 1920, y: 0), options: [])
        }
        ctx.setFillColor(red: 1, green: 0.88, blue: 0.3, alpha: 1)
        ctx.fillEllipse(in: CGRect(x: 380, y: 250, width: 560, height: 560))
        ctx.setFillColor(red: 0.06, green: 0.06, blue: 0.06, alpha: 1)
        for i in 0..<6 { ctx.fill(CGRect(x: 1180 + Double(i) * 90, y: 120, width: 40, height: 840)) }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Liquid Glass", attributes: [
            .font: NSFont.systemFont(ofSize: 190, weight: .bold),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ]))
        ctx.textPosition = CGPoint(x: 120, y: 120)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    // MARK: Output

    static func writePNG(_ image: CGImage, to url: URL) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }

    /// The sidebar's thumbnail as Icon Composer draws it: the whole canvas as a square of `pixels` (2×), the layer drawn
    /// where it lies on it (`spot`, its frame in the unit square). Drawn on the main thread.
    static func thumbnail(for l: LayerModel, at spot: CGRect, pixels: Double) -> NSImage? {
        let size = l.contentSize
        guard size.width > 0, size.height > 0, spot.width > 0, spot.height > 0 else { return nil }
        var copy = l
        copy.scale = 1
        if copy.fill.kind == .none { copy.fill.kind = .automatic }
        let k = spot.width * pixels / size.width
        if l.highlight != nil, var art = copy.vector {   // an edge highlight draws only its edge: shown as its outline
            art.fill = nil
            art.stroke = .white
            art.strokeWidth = 1.5 / k
            art.lineJoin = 1
            copy.vector = art
            copy.fill = Fill(kind: .automatic)
        }
        guard let image = image(for: copy, pixelScale: max(k, 0.001)) else { return nil }
        let n = Int(pixels)
        guard let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        // Canvas units run down from the top; the context's up from the bottom.
        ctx.draw(image, in: CGRect(x: spot.minX * pixels, y: (1 - spot.maxY) * pixels, width: spot.width * pixels, height: spot.height * pixels))
        guard let out = ctx.makeImage() else { return nil }
        return NSImage(cgImage: out, size: NSSize(width: pixels / 2, height: pixels / 2))
    }

    /// Small thumbnail for the sidebar, drawn on the main thread.
    static func thumbnail(for l: LayerModel, side: Double) -> NSImage? {
        let size = l.contentSize
        guard size.width > 0, size.height > 0 else { return nil }
        let k = side * 2 / max(size.width, size.height)   // 2× for Retina
        var copy = l
        copy.scale = 1
        if copy.fill.kind == .none { copy.fill.kind = .automatic }
        if l.highlight != nil, var art = copy.vector {   // an edge highlight draws only its edge: shown as its outline
            art.fill = nil
            art.stroke = .white
            art.strokeWidth = 3 / k
            art.lineJoin = 1
            copy.vector = art
            copy.fill = Fill(kind: .automatic)
        }
        if let u = svgDrawnArea(path: l.path) {   // an SVG's page is often the whole canvas: show what it draws
            let drawn = max(size.width * u.width, size.height * u.height)
            guard drawn > 0, var image = image(for: copy, pixelScale: side * 2 / drawn) else { return nil }
            let w = Double(image.width), h = Double(image.height)
            if let cropped = image.cropping(to: CGRect(x: u.minX * w, y: u.minY * h, width: u.width * w, height: u.height * h).integral) { image = cropped }
            return NSImage(cgImage: image, size: NSSize(width: Double(image.width) / 2, height: Double(image.height) / 2))
        }
        guard let image = image(for: copy, pixelScale: k) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: Double(image.width) / 2, height: Double(image.height) / 2))
    }
}
