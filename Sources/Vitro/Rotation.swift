import AppKit

// Rotated and flipped layers (2026-12-07).
//
// Icon Composer's icon.json places a layer by scale and translation only: it has no rotation. So a rotated layer is
// the same artwork rotated in a file of its own: an SVG (an SVG image, or the SVG Vitro writes for a shape, text or
// vector layer) gets its contents wrapped in `rotate()`, a bitmap is redrawn rotated. Vitro draws that file, and saving
// writes it as the layer's asset, so Icon Composer, Xcode and the system show exactly what Vitro does, in every
// appearance; the angle and the unrotated source are kept under the layer's "vitro" key to edit again.
//
// - The artwork turns about the centre of what it draws (an SVG's page is often the whole canvas), clockwise on the
//   canvas. The new page grows evenly about the old page's centre until the turned artwork fits, so the layer's
//   position (icon.json's translation, the centre) does not change.
// - The fill keeps its direction (top to bottom), as the system fills the saved asset; the light stays where it is.
// - Rings, blueprint grids, edge highlights and intersection layers do not rotate (they follow the icon's edge or
//   other layers).
// - Flips (2026-12-07, round one): `flipped` mirrors the artwork left to right about the same centre before it turns.
//   Flip Vertical is that and a half turn, so any mix of flips and turns is one flag and one angle; flipping a turned
//   layer changes the sign of its angle (as in other design tools). The page does not grow for a flip alone.
// - Stretches (2026-12-09, Free Transform's second round): `stretch` scales the artwork along the layer's own sides
//   about the same centre, before it flips and turns; the page is stretched with it about its own centre. Icon
//   Composer scales a layer evenly only, so an image, SVG or text layer pulled out of proportion is saved like a turn:
//   the artwork stretched in a file of its own. (A shape or vector layer changes its width and height instead.)

extension LayerModel {
    /// Whether the layer is drawn rotated or flipped: an angle other than a whole turn, or a flip, on a layer that can turn.
    var rotates: Bool {
        let turned = rotation.map { abs(LayerRotation.normalized($0)) > 1e-6 } ?? false
        return (turned || flipped == true || LayerRotation.stretched(self)) && LayerRotation.rotatable(self)
    }
}

enum LayerRotation {
    static func rotatable(_ l: LayerModel) -> Bool { !l.followsOthers }

    /// The layer's stretch along its own sides (1 × 1: none).
    static func stretch(_ l: LayerModel) -> CGSize {
        guard let s = l.stretch, s.width > 0, s.height > 0 else { return CGSize(width: 1, height: 1) }
        return s
    }
    static func stretched(_ l: LayerModel) -> Bool {
        let s = stretch(l)
        return abs(s.width - 1) > 1e-6 || abs(s.height - 1) > 1e-6
    }
    /// A stretch as kept (nil for none, to the 1e-6).
    static func stretchValue(_ s: CGSize) -> CGSize? {
        abs(s.width - 1) > 1e-6 || abs(s.height - 1) > 1e-6 ? s : nil
    }
    /// A w × h bitmap's pixels once stretched (whole pixels, at least one).
    static func stretchedPixels(_ w: Double, _ h: Double, _ s: CGSize) -> (Double, Double) {
        (max(1, (w * s.width).rounded()), max(1, (h * s.height).rounded()))
    }

    /// An angle in degrees as -180 < a ≤ 180.
    static func normalized(_ degrees: Double) -> Double {
        var a = degrees.truncatingRemainder(dividingBy: 360)
        if a <= -180 { a += 360 }
        if a > 180 { a -= 360 }
        return a
    }

    /// The layer as the system draws it once saved: an image layer showing the rotated artwork, at the size of its
    /// grown page, at the same place. The layer itself when it does not rotate (or the file could not be made).
    ///
    /// A layer being transformed (`previewing`) stays as it is: Rasterizer, frames and outlines turn it in memory
    /// (`turn(_:)`), so a drag writes no file; `preview: false` for what needs the file now (merging, splitting).
    static func materialized(_ l: LayerModel, preview: Bool = true) -> LayerModel {
        guard l.rotates, !(preview && previewing(l)), let made = asset(for: l) else { return l }
        var m = l
        m.kind = .image
        m.path = made.url.path
        m.width = made.size.width
        m.height = made.size.height
        m.rotation = nil
        m.flipped = nil
        m.stretch = nil
        m.vector = nil
        return m
    }

    // MARK: The rotated file

    private static let lock = NSLock()
    nonisolated(unsafe) private static var made: [String: (url: URL, size: CGSize)?] = [:]

    static var folder: URL { ImportsFolder.session.appendingPathComponent("Rotated", isDirectory: true) }

    /// The rotated file for a layer and its page size in points; made once per content and angle.
    static func asset(for l: LayerModel) -> (url: URL, size: CGSize)? {
        let angle = normalized(l.rotation ?? 0)
        let flip = l.flipped == true
        let st = stretch(l)
        let key = contentKey(l) + "|\(angle)" + (flip ? "|flipped" : "") + (stretched(l) ? "|stretch|\(st.width)|\(st.height)" : "")
        lock.lock()
        if let known = made[key] { lock.unlock(); return known }
        lock.unlock()
        var out: (url: URL, size: CGSize)?
        let name = String(key.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }, radix: 16)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if l.kind == .image, !Rasterizer.isSVG(l.path) {
            out = rotatedBitmap(l, angle: angle, flipped: flip, stretch: st, to: folder.appendingPathComponent(name + ".png"))
        } else if let text = l.kind == .image ? try? String(contentsOfFile: l.path, encoding: .utf8) : IconFile.svg(for: l) {
            let drawn = l.kind == .image ? Rasterizer.svgDrawnArea(path: l.path) : nil
            if let (rotated, size) = rotatedSVG(text, degrees: angle, flipped: flip, stretch: st, drawn: drawn) {
                let stem = l.kind == .image ? URL(fileURLWithPath: l.path).deletingPathExtension().lastPathComponent : "layer"
                let url = folder.appendingPathComponent("\(name)-\(stem).svg")
                if (try? rotated.write(to: url, atomically: true, encoding: .utf8)) != nil { out = (url, size) }
            }
        }
        lock.lock()
        made[key] = out
        lock.unlock()
        return out
    }

    /// What the rotated file depends on besides the angle.
    private static func contentKey(_ l: LayerModel) -> String {
        switch l.kind {
        case .image:
            let modified = (try? FileManager.default.attributesOfItem(atPath: l.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "image|\(l.path)|\(modified)|\(l.width)|\(l.height)"
        default:
            var c = l
            c.fill = Fill()
            c.scale = 1
            c.mirrored = nil
            c.displayP3 = nil
            c.rotation = nil   // (Rasterizer.key materializes a rotated layer)
            c.flipped = nil
            c.stretch = nil
            return Rasterizer.key(c, pixelScale: 1)
        }
    }

    /// An SVG's contents turned `degrees` clockwise about the centre of what it draws (`drawn`, a fraction of the page,
    /// y down; nil: the page's centre), mirrored left to right about it first when `flipped`, its page grown evenly
    /// until they fit. The text and the new page in points.
    static func rotatedSVG(_ text: String, degrees: Double, flipped: Bool = false, stretch: CGSize = CGSize(width: 1, height: 1),
                           drawn: CGRect?) -> (String, CGSize)? {
        guard let open = text.range(of: #"<svg\b[^>]*>"#, options: .regularExpression),
              let close = text.range(of: "</svg>", options: .backwards), close.lowerBound >= open.upperBound else { return nil }
        guard let geometry = svgGeometry(text, degrees: degrees, stretch: stretch, drawn: drawn) else { return nil }
        let (pivot, grown, size) = (geometry.pivot, geometry.grown, geometry.size)
        var tag = String(text[open])
        func set(_ name: String, _ value: String) {
            if let r = tag.range(of: #"(?<![-\w])"# + name + #"\s*=\s*["'][^"']*["']"#, options: .regularExpression) {
                tag.replaceSubrange(r, with: "\(name)=\"\(value)\"")
            } else {
                let end = tag.hasSuffix("/>") ? tag.index(tag.endIndex, offsetBy: -2) : tag.index(before: tag.endIndex)
                tag.insert(contentsOf: " \(name)=\"\(value)\"", at: end)
            }
        }
        set("viewBox", [grown.minX, grown.minY, grown.width, grown.height].map(ICExport.num).joined(separator: " "))
        set("width", ICExport.num(size.width))
        set("height", ICExport.num(size.height))
        var rotate = abs(degrees) > 1e-9 ? "rotate(\(ICExport.num(degrees)) \(ICExport.num(pivot.x)) \(ICExport.num(pivot.y)))" : ""
        if flipped { rotate += (rotate.isEmpty ? "" : " ") + "matrix(-1 0 0 1 \(ICExport.num(2 * pivot.x)) 0)" }
        if abs(stretch.width - 1) > 1e-9 || abs(stretch.height - 1) > 1e-9 {   // stretched first, about the same pivot
            rotate += (rotate.isEmpty ? "" : " ") + "matrix(\(ICExport.num(stretch.width)) 0 0 \(ICExport.num(stretch.height)) "
                + "\(ICExport.num(pivot.x * (1 - stretch.width))) \(ICExport.num(pivot.y * (1 - stretch.height))))"
        }
        let body = String(text[..<open.lowerBound]) + tag + "<g transform=\"\(rotate)\">"
            + String(text[open.upperBound..<close.lowerBound]) + "</g>" + String(text[close.lowerBound...])
        return (body, size)
    }

    /// An SVG's page in user units and points per user unit (x, y), from its root's viewBox, width and height.
    static func svgPage(_ text: String) -> (page: CGRect, kx: Double, ky: Double)? {
        guard let open = text.range(of: #"<svg\b[^>]*>"#, options: .regularExpression) else { return nil }
        let tag = String(text[open])
        func attribute(_ name: String) -> String? {
            guard let r = tag.range(of: #"(?<![-\w])"# + name + #"\s*=\s*["']([^"']*)["']"#, options: .regularExpression) else { return nil }
            let m = String(tag[r])
            guard let q = m.firstIndex(where: { $0 == "\"" || $0 == "'" }) else { return nil }
            return String(m[m.index(after: q)...].dropLast())
        }
        func length(_ s: String?) -> Double? {
            guard let s, !s.hasSuffix("%") else { return nil }
            return Double(s.trimmingCharacters(in: CharacterSet(charactersIn: "0123456789.-eE").inverted))
        }
        // The page in user units, and points per user unit.
        var box: CGRect?
        if let v = attribute("viewBox") {
            let n = v.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
            if n.count == 4, n[2] > 0, n[3] > 0 { box = CGRect(x: n[0], y: n[1], width: n[2], height: n[3]) }
        }
        let w = length(attribute("width")), h = length(attribute("height"))
        if box == nil, let w, let h, w > 0, h > 0 { box = CGRect(x: 0, y: 0, width: w, height: h) }
        guard let page = box else { return nil }
        return (page, (w ?? page.width) / page.width, (h ?? page.height) / page.height)
    }

    /// Where an SVG turned `degrees` about the centre of what it draws (`drawn`, a fraction of the page, y down; nil:
    /// the page's centre) goes: the pivot and the grown page in user units, the grown page in points.
    static func svgGeometry(_ text: String, degrees: Double, stretch: CGSize = CGSize(width: 1, height: 1), drawn: CGRect?)
        -> (page: CGRect, kx: Double, ky: Double, pivot: CGPoint, grown: CGRect, size: CGSize)? {
        guard let (page, kx, ky) = svgPage(text) else { return nil }
        let area = drawn ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let d = CGRect(x: page.minX + area.minX * page.width, y: page.minY + area.minY * page.height,
                       width: area.width * page.width, height: area.height * page.height)
        let pivot = CGPoint(x: d.midX, y: d.midY)
        let a = degrees * .pi / 180
        let t = CGAffineTransform(translationX: -pivot.x, y: -pivot.y)
            .concatenating(CGAffineTransform(scaleX: stretch.width, y: stretch.height))
            .concatenating(CGAffineTransform(rotationAngle: a))
            .concatenating(CGAffineTransform(translationX: pivot.x, y: pivot.y))
        let turned = d.applying(t)
        let c = CGPoint(x: page.midX, y: page.midY)
        // The page stretched about its centre, grown evenly until the turned artwork fits.
        let hx = max(page.width * stretch.width / 2, c.x - turned.minX, turned.maxX - c.x)
        let hy = max(page.height * stretch.height / 2, c.y - turned.minY, turned.maxY - c.y)
        let grown = CGRect(x: c.x - hx, y: c.y - hy, width: 2 * hx, height: 2 * hy)
        return (page, kx, ky, pivot, grown, CGSize(width: grown.width * kx, height: grown.height * ky))
    }

    /// A pw × ph bitmap's canvas, in pixels, once turned `angle` degrees: grown evenly until it fits (the centre stays
    /// on the same spot); a quarter turn swaps the sides.
    static func bitmapGrown(_ pw: Double, _ ph: Double, angle: Double) -> (Double, Double) {
        if abs(angle.truncatingRemainder(dividingBy: 90)) < 1e-9 {
            let odd = Int((abs(angle) / 90).rounded()) % 2 == 1
            return odd ? (ph, pw) : (pw, ph)
        }
        let a = angle * .pi / 180
        let bw = pw * abs(cos(a)) + ph * abs(sin(a)), bh = pw * abs(sin(a)) + ph * abs(cos(a))
        return (max(pw, pw + 2 * ((bw - pw) / 2).rounded(.up)), max(ph, ph + 2 * ((bh - ph) / 2).rounded(.up)))
    }

    /// A bitmap turned about its centre onto a canvas grown evenly until it fits, in the file's own colour space and
    /// depth. Quarter turns move pixels without resampling.
    private static func rotatedBitmap(_ l: LayerModel, angle: Double, flipped: Bool, stretch: CGSize, to url: URL) -> (url: URL, size: CGSize)? {
        guard let source = Rasterizer.load(path: l.path), l.width > 0, l.height > 0 else { return nil }
        let pw = Double(source.width), ph = Double(source.height)
        let (bw, bh) = stretchedPixels(pw, ph, stretch)   // stretched first: resampled to whole pixels
        let a = angle * .pi / 180
        let quarter = abs(angle.truncatingRemainder(dividingBy: 90)) < 1e-9 && bw == pw && bh == ph
        let (W, H) = bitmapGrown(bw, bh, angle: angle)
        let space = source.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? Rasterizer.sRGB
        let deep = source.bitsPerComponent > 8
        guard let ctx = CGContext(data: nil, width: Int(W), height: Int(H), bitsPerComponent: deep ? 16 : 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | (deep ? CGBitmapInfo.byteOrder16Little.rawValue : 0))
        else { return nil }
        ctx.interpolationQuality = quarter ? .none : .high
        ctx.translateBy(x: W / 2, y: H / 2)
        ctx.rotate(by: -a)   // clockwise on the canvas (y down) is clockwise on screen: negative in Core Graphics' y up
        if flipped { ctx.scaleBy(x: -1, y: 1) }   // mirrored first, then turned
        ctx.draw(source, in: CGRect(x: -bw / 2, y: -bh / 2, width: bw, height: bh))
        guard let image = ctx.makeImage(), Rasterizer.writePNG(image, to: url) else { return nil }
        // The layer's size in points per pixel, as before (a bitmap is drawn stretched over width × height).
        return (url, CGSize(width: W * l.width / pw, height: H * l.height / ph))
    }
}

extension SceneDocument {
    /// Rotated layers replaced by the image layers they become when saved (`LayerRotation.materialized`): what the
    /// renderer, exports and outlines draw.
    func materializingRotations() -> SceneDocument {
        guard groups.contains(where: { $0.layers.contains(where: \.rotates) }) else { return self }
        var d = self
        for gi in d.groups.indices {
            for li in d.groups[gi].layers.indices where d.groups[gi].layers[li].rotates {
                d.groups[gi].layers[li] = LayerRotation.materialized(d.groups[gi].layers[li])
            }
        }
        return d
    }
}

extension Store {
    /// After an edit: layers whose angle changed are drawn turned in memory until edits rest (`previewBriefly`), so
    /// scrubbing the Rotation field writes no file per step.
    func followTurnEdits(from old: SceneDocument) {
        var ids: Set<UUID> = []
        for g in document.groups {
            for l in g.layers where l.rotates {
                guard let (gi, li) = old.indices(ofLayer: l.id) else { continue }
                let was = old.groups[gi].layers[li]
                if was.rotation != l.rotation || was.stretch != l.stretch { ids.insert(l.id) }
            }
        }
        guard !ids.isEmpty else { return }
        MainActor.assumeIsolated { LayerRotation.previewBriefly(ids) { [weak self] in self?.render() } }
    }

    /// Arrange ▸ Rotate Left / Right: a selected layer that can turn.
    var canRotate: Bool {
        selectedLayerIDs.contains { id in
            document.indices(ofLayer: id).map { LayerRotation.rotatable(document.groups[$0.group].layers[$0.layer]) } ?? false
        }
    }

    /// Arrange ▸ Flip Horizontal / Vertical: each selected layer mirrored about its own centre, as it is shown (a
    /// turned layer's angle changes sign; vertical is horizontal and a half turn).
    func flip(horizontal: Bool) {
        editLayers(selectedLayerIDs) { l in
            guard LayerRotation.rotatable(l) else { return }
            let a = l.rotation ?? 0
            let n = LayerRotation.normalized(horizontal ? -a : 180 - a)
            l.rotation = abs(n) < 1e-9 ? nil : n
            l.flipped = l.flipped == true ? nil : true
        }
    }

    /// Turns each selected layer about its own centre (positive: clockwise).
    func rotate(by degrees: Double) {
        editLayers(selectedLayerIDs) { l in
            guard LayerRotation.rotatable(l) else { return }
            let a = LayerRotation.normalized((l.rotation ?? 0) + degrees)
            l.rotation = abs(a) < 1e-9 ? nil : a
        }
    }
}

// MARK: - Turned in memory while being transformed

// A ⌘T drag (FreeTransform.swift) changes a layer's angle or size many times a second. The rotated file is made per
// content and angle, so each step wrote a file (and a bitmap's was resampled and encoded). While the drag goes on, the
// layers it moves are `previewing`: drawn, measured and outlined here, turned in memory with the same geometry the
// file would have; when it ends, the file is made once, for the angle it ended on. At rest the file is what is drawn,
// as the system draws it (a rotated shape is an SVG image then, which the renderer takes as vector artwork).

extension LayerRotation {
    private static let previewLock = NSLock()
    nonisolated(unsafe) private static var previewIDs: Set<UUID> = []

    /// The layers a transform drag is moving now (empty when none).
    static func setPreviewing(_ ids: Set<UUID>) {
        previewLock.lock()
        previewIDs = ids
        previewLock.unlock()
    }

    static func previewing(_ l: LayerModel) -> Bool {
        previewLock.lock()
        defer { previewLock.unlock() }
        return previewIDs.contains(l.id) || briefIDs.contains(l.id)
    }

    // An angle edited elsewhere (the inspector's Rotation field scrubbed, typed or stepped): turned in memory too,
    // until the edits rest; then drawn from the file, made once.
    nonisolated(unsafe) private static var briefIDs: Set<UUID> = []
    nonisolated(unsafe) private static var briefEnd: DispatchWorkItem?

    @MainActor static func previewBriefly(_ ids: Set<UUID>, then done: @escaping () -> Void) {
        previewLock.lock()
        briefIDs.formUnion(ids)
        previewLock.unlock()
        briefEnd?.cancel()
        let work = DispatchWorkItem {
            previewLock.lock()
            briefIDs = []
            previewLock.unlock()
            briefEnd = nil
            done()
        }
        briefEnd = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// How a layer's page turns: the page it is drawn on unturned and the grown one, in points, and the map from the
    /// first to the second (y down, origins at the pages' top-left corners).
    struct Turn {
        var page: CGSize
        var grown: CGSize
        var transform: CGAffineTransform
        var bitmap: Bool   // a bitmap's file is a bitmap; anything else's is an SVG
        /// Where the artwork draws on the page, as a fraction (y down): an SVG's drawn part, else the whole page.
        var drawn: CGRect

        /// `transform` for bitmaps of `scale` pixels per point, y up (Core Graphics').
        func pixelTransform(scale: Double) -> CGAffineTransform {
            CGAffineTransform(scaleX: 1 / scale, y: 1 / scale)
                .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: page.height))
                .concatenating(transform)
                .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: grown.height))
                .concatenating(CGAffineTransform(scaleX: scale, y: scale))
        }

        /// Where the artwork draws on the grown page, as a fraction (y down).
        var drawnOnGrown: CGRect {
            let r = CGRect(x: drawn.minX * page.width, y: drawn.minY * page.height, width: drawn.width * page.width, height: drawn.height * page.height)
                .applying(transform)
            return CGRect(x: r.minX / grown.width, y: r.minY / grown.height, width: r.width / grown.width, height: r.height / grown.height)
        }
    }

    nonisolated(unsafe) private static var svgTexts: [String: String] = [:]
    nonisolated(unsafe) private static var pixelSizes: [String: CGSize] = [:]

    /// The turn of a layer that turns, as its rotated file would have it (`rotatedSVG`, `rotatedBitmap`).
    static func turn(_ l: LayerModel) -> Turn? {
        guard l.rotates else { return nil }
        let degrees = normalized(l.rotation ?? 0)
        let a = degrees * .pi / 180
        let flip = l.flipped == true ? CGAffineTransform(scaleX: -1, y: 1) : .identity
        let st = stretch(l)
        if l.kind == .image, !Rasterizer.isSVG(l.path) {
            let key = l.path + "|" + String(describing: (try? FileManager.default.attributesOfItem(atPath: l.path)[.modificationDate]) ?? "")
            previewLock.lock()
            var px = pixelSizes[key]
            previewLock.unlock()
            if px == nil {
                px = CGImageSourceCreateWithURL(URL(fileURLWithPath: l.path) as CFURL, nil)
                    .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
                    .flatMap { p in (p[kCGImagePropertyPixelWidth] as? Double).flatMap { w in (p[kCGImagePropertyPixelHeight] as? Double).map { CGSize(width: w, height: $0) } } }
                previewLock.lock()
                pixelSizes[key] = px
                previewLock.unlock()
            }
            guard let px, px.width > 0, px.height > 0, l.width > 0, l.height > 0 else { return nil }
            let (bw, bh) = stretchedPixels(px.width, px.height, st)
            let (W, H) = bitmapGrown(bw, bh, angle: degrees)
            let sx = l.width / px.width, sy = l.height / px.height
            let t = CGAffineTransform(scaleX: 1 / sx, y: 1 / sy)
                .concatenating(CGAffineTransform(translationX: -px.width / 2, y: -px.height / 2))
                .concatenating(CGAffineTransform(scaleX: bw / px.width, y: bh / px.height))
                .concatenating(flip)
                .concatenating(CGAffineTransform(rotationAngle: a))
                .concatenating(CGAffineTransform(translationX: W / 2, y: H / 2))
                .concatenating(CGAffineTransform(scaleX: sx, y: sy))
            return Turn(page: CGSize(width: l.width, height: l.height), grown: CGSize(width: W * sx, height: H * sy), transform: t,
                        bitmap: true, drawn: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        let text: String?
        var drawn: CGRect?
        if l.kind == .image {
            previewLock.lock()
            text = svgTexts[l.path]
            previewLock.unlock()
            let read = text ?? (try? String(contentsOfFile: l.path, encoding: .utf8))
            if text == nil, let read { previewLock.lock(); svgTexts[l.path] = read; previewLock.unlock() }
            drawn = Rasterizer.svgDrawnArea(path: l.path)
            guard let read, let g = svgGeometry(read, degrees: degrees, stretch: st, drawn: drawn) else { return nil }
            return svgTurn(g, flip: flip, stretch: st, a: a, drawn: drawn)
        }
        // A shape, text or vector layer: its SVG's page is its content size, turned about its centre.
        let size = l.contentSize
        guard size.width > 0, size.height > 0 else { return nil }
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(size.width)\" height=\"\(size.height)\" viewBox=\"0 0 \(size.width) \(size.height)\"/>"
        guard let g = svgGeometry(svg, degrees: degrees, stretch: st, drawn: nil) else { return nil }
        return svgTurn(g, flip: flip, stretch: st, a: a, drawn: nil)
    }

    private static func svgTurn(_ g: (page: CGRect, kx: Double, ky: Double, pivot: CGPoint, grown: CGRect, size: CGSize),
                                flip: CGAffineTransform, stretch: CGSize, a: Double, drawn: CGRect?) -> Turn {
        // Points on the page → user units → flipped and turned about the pivot → the grown page's points.
        let t = CGAffineTransform(scaleX: 1 / g.kx, y: 1 / g.ky)
            .concatenating(CGAffineTransform(translationX: g.page.minX - g.pivot.x, y: g.page.minY - g.pivot.y))
            .concatenating(CGAffineTransform(scaleX: stretch.width, y: stretch.height))
            .concatenating(flip)
            .concatenating(CGAffineTransform(rotationAngle: a))
            .concatenating(CGAffineTransform(translationX: g.pivot.x - g.grown.minX, y: g.pivot.y - g.grown.minY))
            .concatenating(CGAffineTransform(scaleX: g.kx, y: g.ky))
        return Turn(page: CGSize(width: g.page.width * g.kx, height: g.page.height * g.ky), grown: g.size, transform: t,
                    bitmap: false, drawn: drawn ?? CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// The size a layer is drawn at, turned or not (Model's frames).
    static func drawnSize(_ l: LayerModel) -> CGSize {
        guard l.rotates else { return l.contentSize }
        if previewing(l) { return turn(l)?.grown ?? l.contentSize }
        return materialized(l).contentSize
    }

    /// The layer unturned on its page (what `turn`'s transform turns), for drawing and outlines.
    static func unturned(_ l: LayerModel, _ t: Turn) -> LayerModel {
        var art = l
        art.rotation = nil
        art.flipped = nil
        art.stretch = nil
        art.width = t.page.width
        art.height = t.page.height
        return art
    }

    /// Canvas units of the unturned layer's frame → the turned layer's (both centred on the layer's place).
    static func canvasTransform(_ t: Turn, page: CGRect, grown: CGRect) -> CGAffineTransform {
        let k = page.width / max(t.page.width, 1e-9)
        return CGAffineTransform(translationX: -page.minX, y: -page.minY)
            .concatenating(CGAffineTransform(scaleX: 1 / k, y: 1 / k))
            .concatenating(t.transform)
            .concatenating(CGAffineTransform(scaleX: k, y: k))
            .concatenating(CGAffineTransform(translationX: grown.minX, y: grown.minY))
    }
}
