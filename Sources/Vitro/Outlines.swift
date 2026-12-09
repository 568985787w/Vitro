import AppKit

/// Layers' shapes for outlines and clicks, shared by the canvas and the exploded view (one cache): Icon Composer's
/// canvas outlines an item around its own shape and picks the topmost layer whose shape is under the pointer.
///
/// Measured on Icon Composer's (2× screen, Create ML at 100 %): each outline is a band starting 4 pt out from the shape
/// (its rendered dark rim stays visible), the selection's 6 pt wide, the hover's 3 pt; colours with the system's blue
/// accent: (37, 160, 255) and (183, 223, 255). Neither is one of AppKit's named colours or an accent effect (the dark
/// appearance's pressed accent, (46, 168, 255), is nearest), so with another accent colour that effect is drawn.
@MainActor final class ShapeOutlines {
    static let shared = ShapeOutlines()
    static let selectionWidth: CGFloat = 6, hoverWidth: CGFloat = 3, gap: CGFloat = 4

    /// The selection's and the hover's colours (see above).
    static func colors() -> (selection: CGColor, hover: CGColor) {
        let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB)
        if let a = accent, abs(a.redComponent) < 0.02, abs(a.greenComponent - 122 / 255) < 0.02, a.blueComponent > 0.98 {
            return (CGColor(srgbRed: 37 / 255, green: 160 / 255, blue: 1, alpha: 1), CGColor(srgbRed: 183 / 255, green: 223 / 255, blue: 1, alpha: 1))
        }
        var pressed = NSColor.controlAccentColor
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance { pressed = NSColor.controlAccentColor.withSystemEffect(.pressed).usingColorSpace(.sRGB) ?? pressed }
        return (pressed.cgColor, (pressed.blended(withFraction: 0.7, of: .white) ?? pressed).cgColor)
    }

    private var cache: [UUID: (layer: LayerModel, group: GroupModel, mirrored: Bool, path: CGPath?)] = [:]
    private var grownCache: [String: CGPath] = [:]

    /// A layer's shape in document units: its outline (vector, or a bitmap's traced alpha), else its drawn frame.
    func shape(_ doc: SceneDocument, _ gi: Int, _ li: Int) -> CGPath {
        let g = doc.groups[gi], l = g.layers[li]
        let mirrored = doc.mirrored(l, in: g)
        if let c = cache[l.id], c.layer == l, c.mirrored == mirrored, c.group.scale == g.scale, c.group.x == g.x, c.group.y == g.y {
            return c.path ?? CGPath(rect: doc.drawnFrame(of: l, in: g), transform: nil)
        }
        let path = EdgeHighlights.outline(l, in: g, document: doc)
        cache[l.id] = (l, g, mirrored, path)
        return path ?? CGPath(rect: doc.drawnFrame(of: l, in: g), transform: nil)
    }

    /// Whether a document point is on a visible layer's shape.
    func contains(_ doc: SceneDocument, _ gi: Int, _ li: Int, _ p: CGPoint) -> Bool {
        let g = doc.groups[gi], l = g.layers[li]
        guard g.visible, l.visible, doc.drawnFrame(of: l, in: g).insetBy(dx: -1, dy: -1).contains(p) else { return false }
        return shape(doc, gi, li).contains(p)
    }

    /// The topmost visible layer whose shape is under a document point.
    func hit(_ doc: SceneDocument, at p: CGPoint) -> (group: Int, layer: Int)? {
        for gi in doc.groups.indices.reversed() {
            for li in doc.groups[gi].layers.indices.reversed() where contains(doc, gi, li, p) { return (gi, li) }
        }
        return nil
    }

    /// An item's shape in preview units (a watch canvas's document sits `previewInset` in); the canvas's is the icon's
    /// edge.
    func path(_ doc: SceneDocument, _ item: Selection) -> CGPath? {
        let o = doc.previewInset
        var t = CGAffineTransform(translationX: o, y: o)
        switch item {
        case .canvas:
            let c = doc.previewCanvas
            guard doc.icon != nil else { return CGPath(rect: CGRect(origin: .zero, size: c), transform: nil) }
            if o > 0 { return CGPath(ellipseIn: CGRect(origin: .zero, size: c), transform: nil) }   // the watch's circle
            let a = ConcentricRing.artwork
            return ConcentricRing.continuous(CGRect(x: (c.width - a) / 2, y: (c.height - a) / 2, width: a, height: a), ConcentricRing.cornerRadius)
        case .layer(let id):
            guard let (gi, li) = doc.indices(ofLayer: id), doc.groups[gi].visible, doc.groups[gi].layers[li].visible else { return nil }
            return shape(doc, gi, li).copy(using: &t)
        case .group(let id):
            guard let gi = doc.groupIndex(id), doc.groups[gi].visible else { return nil }
            let all = CGMutablePath()
            for li in doc.groups[gi].layers.indices where doc.groups[gi].layers[li].visible { all.addPath(shape(doc, gi, li), transform: t) }
            return all.isEmpty ? nil : all
        }
    }

    /// The edge of an item's shape grown by `d` preview units, to stroke: a stroke `w` wide along the edge grown by
    /// gap + w / 2 is the canvas's band from gap to gap + w. Cached per item, shape and `d` (callers step `d`).
    func grownEdge(_ doc: SceneDocument, _ item: Selection, by d: CGFloat) -> CGPath? {
        guard let p = path(doc, item) else { return nil }
        let key = "\(item) \(d) \(p.boundingBoxOfPath)"
        if let c = grownCache[key] { return c }
        let filled = p.normalized()
        let grown = filled.copy(strokingWithWidth: 2 * d, lineCap: .round, lineJoin: .round, miterLimit: 10).union(filled)
        if grownCache.count > 128 { grownCache.removeAll() }
        grownCache[key] = grown
        return grown
    }
}
