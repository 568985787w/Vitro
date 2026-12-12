import AppKit

// Edge highlights: a glass layer that draws nothing but its edge — the specular highlight and the dark rim — over
// other layers, as Apple's own icons do. Step-by-Step Help puts the whole paper's outline (1_paper-full) on top of its
// pieces, Xcode a hammer silhouette over the hammer's parts, Tips the bulb; Passwords copies each key into a top group
// (4.keyblue, 3.keygreen, 2.keyyellow); Fitness puts a vector outline of its bitmap rings above them (5.speculars).
// The layer is made invisible by a fill of alpha 0 (Step-by-Step, iCloud, Music, Preview) or an opacity of 0
// (Passwords, Xcode): either way the renderer still draws its glass edge.
//
// Vitro's edge highlight is a vector layer whose path follows its source layers' outlines (`Outlines.outline`): one
// layer for their union (Outline), or one per source (Each Layer). It is rebuilt whenever a source or the highlight
// itself changes (`SceneDocument.followHighlights`, run with every edit, as rings are kept centred), so moving,
// scaling or editing the artwork carries its highlight along; a source that is deleted drops out. In the .icon it is
// an ordinary SVG layer (Icon Composer sees the shape), with the link kept in Vitro's own "vitro" entry.

/// The layers an edge highlight follows.
struct EdgeHighlight: Codable, Equatable, Hashable {
    var sources: [UUID]
}

extension LayerModel {
    /// Placed by Vitro rather than by hand: a concentric ring or blueprint grid (centred on the canvas) or an edge
    /// highlight (on its sources). Fits and grid snapping leave them out; they follow on their own.
    var followsOthers: Bool { kind == .ring || kind == .grid || highlight != nil || intersection != nil }
}

enum EdgeHighlights {
    /// What the new group starts with: Apple's own settings for these layers. Glass on, a fill of alpha 0, specular
    /// on the inner rim (Passwords, Xcode, iCloud, Music), no shadow and no translucency (all of them).
    static func group(name: String, layers: [LayerModel]) -> GroupModel {
        var g = GroupModel(name: name, layers: layers)
        g.specular = .inside
        g.shadow = .off
        g.translucencyOn = false
        g.translucency = 0
        g.individualLighting = true
        return g
    }

    static func layer(name: String, sources: [UUID]) -> LayerModel {
        var l = LayerModel(name: name, kind: .vector, x: 0, y: 0)
        l.highlight = EdgeHighlight(sources: sources)
        l.glass = true
        l.fill = Fill(kind: .solid, color: RGBA(r: 1, g: 1, b: 1, a: 0))
        return l
    }

    /// The union of `paths`, in pairs (one long chain of unions grows a path every later union has to walk).
    static func union(_ paths: [CGPath]) -> CGPath? {
        var pieces = paths
        guard !pieces.isEmpty else { return nil }
        while pieces.count > 1 {
            var next: [CGPath] = []
            for i in stride(from: 0, to: pieces.count, by: 2) {
                next.append(i + 1 < pieces.count ? pieces[i].union(pieces[i + 1]) : pieces[i])
            }
            pieces = next
        }
        return pieces[0]
    }

    // Each highlight's last-built inputs: rebuilt only when they change (edits come many times a second while dragging).
    private static let lock = NSLock()
    nonisolated(unsafe) private static var built: [UUID: Int] = [:]

    static func needsBuild(_ id: UUID, signature: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if built[id] == signature { return false }
        built[id] = signature
        return true
    }
}

extension SceneDocument {
    /// Keeps every edge highlight on its sources: its path is their outline (or union of outlines) and its frame is
    /// where that lies on the canvas, whatever moves or scales the highlight or its group. Sources that no longer
    /// exist drop out; with none left the layer keeps its last shape and becomes ordinary vector art. Intersection
    /// layers the same, on their two sources' overlap (with either gone, plain vector art).
    mutating func followHighlights() {
        for gi in groups.indices {
            for li in groups[gi].layers.indices {
                if var link = groups[gi].layers[li].intersection {
                    let found = link.sources.filter { indices(ofLayer: $0) != nil }
                    if found != link.sources {
                        link.sources = found
                        groups[gi].layers[li].intersection = found.count == 2 ? link : nil
                        if found.count < 2 { continue }
                    }
                } else {
                    guard var link = groups[gi].layers[li].highlight else { continue }
                    let found = link.sources.filter { indices(ofLayer: $0) != nil }
                    if found != link.sources {
                        link.sources = found
                        groups[gi].layers[li].highlight = found.isEmpty ? nil : link
                        if found.isEmpty { continue }
                    }
                }
                // Built left to right, as saved: in a right-to-left preview, an edit rebuilt it on the mirrored sources
                // and that went into the file (`forPreview` lays it on them as drawn).
                var ltr = self
                ltr.rightToLeft = nil
                let l = groups[gi].layers[li]
                guard EdgeHighlights.needsBuild(l.id, signature: ltr.highlightSignature(gi, li)) else { continue }
                if let built = ltr.highlightLayer(l, in: groups[gi]), built != l {
                    groups[gi].layers[li] = built
                    ltr.groups[gi].layers[li] = built
                }
                // The rebuild changed its own placement: remember the rebuilt state so the next edit skips it.
                _ = EdgeHighlights.needsBuild(l.id, signature: ltr.highlightSignature(gi, li))
            }
        }
    }

    /// Everything a highlight's path and placement depend on: its own placement and its group's, and its sources.
    private func highlightSignature(_ gi: Int, _ li: Int) -> Int {
        let g = groups[gi], l = g.layers[li]
        var h = Hasher()
        h.combine(l.x); h.combine(l.y); h.combine(l.scale); h.combine(l.width); h.combine(l.height)
        h.combine(l.vector); h.combine(g.x); h.combine(g.y); h.combine(g.scale)
        h.combine(canvasWidth); h.combine(canvasHeight)
        for id in l.intersection?.sources ?? l.highlight?.sources ?? [] {
            guard let (sg, sl) = indices(ofLayer: id) else { continue }
            sourceSignature(groups[sg].layers[sl], in: groups[sg], into: &h)
        }
        return h.finalize()
    }

    /// Everything about a source that its outline depends on.
    private func sourceSignature(_ l: LayerModel, in g: GroupModel, into h: inout Hasher) {
        h.combine(l.id); h.combine(l.kind); h.combine(l.x); h.combine(l.y); h.combine(l.scale)
        h.combine(l.width); h.combine(l.height); h.combine(l.radius); h.combine(l.shape)
        h.combine(l.text); h.combine(l.fontSize); h.combine(l.fontWeight); h.combine(l.typeStyle)
        h.combine(l.path); h.combine(l.vector); h.combine(l.ring); h.combine(l.grid)
        h.combine(g.x); h.combine(g.y); h.combine(g.scale)
        h.combine(mirrored(l, in: g))
        if l.kind == .image {   // the file can change under the same name (Replace, an external edit)
            h.combine((try? FileManager.default.attributesOfItem(atPath: l.path)[.modificationDate] as? Date)?.timeIntervalSince1970)
        }
    }

    /// The highlight layer rebuilt on its sources' outlines, placed so its frame is where they lie on the canvas
    /// whatever its group's offset and scale. nil when no source has an outline (bitmaps have none). An intersection
    /// layer the same on its two sources' overlap; nil when they no longer overlap (it keeps its last shape).
    func highlightLayer(_ l: LayerModel, in g: GroupModel) -> LayerModel? {
        guard let sources = l.intersection?.sources ?? l.highlight?.sources else { return nil }
        let paths = sources.compactMap { id -> CGPath? in
            guard let (sg, sl) = indices(ofLayer: id) else { return nil }
            return EdgeHighlights.outline(groups[sg].layers[sl], in: groups[sg], document: self)
        }
        let found: CGPath?
        if l.intersection != nil {
            found = paths.count == 2 ? Intersections.overlap(paths[0], paths[1]) : nil
        } else {
            found = EdgeHighlights.union(paths)
        }
        guard let area = found else { return nil }
        let box = area.boundingBoxOfPath
        guard !box.isNull, box.width > 0, box.height > 0 else { return nil }
        var shift = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        guard let local = area.copy(using: &shift) else { return nil }
        var out = l
        let old = out.vector
        out.vector = VectorArt(d: PathData.string(local), boxWidth: box.width, boxHeight: box.height, fill: .white)
        if old?.d == out.vector?.d, old?.boxWidth == box.width { out.vector = old }   // unchanged: keep the cached path
        out.width = box.width
        out.height = box.height
        let s = g.scale != 0 ? g.scale : 1
        out.scale = 1 / s
        out.x = canvasWidth / 2 + (box.midX - canvasWidth / 2) / s - g.x
        out.y = canvasHeight / 2 + (box.midY - canvasHeight / 2) / s - g.y
        return out
    }
}

extension SceneDocument {
    /// Whether a layer named on its own can have an edge highlight: it has an outline and is not a highlight itself.
    func canHighlight(_ id: UUID) -> Bool {
        guard let (gi, li) = indices(ofLayer: id) else { return false }
        return groups[gi].layers[li].highlight == nil && EdgeHighlights.outline(groups[gi].layers[li], in: groups[gi], document: self) != nil
    }

    /// The layers of some groups (nil: of all) an edge highlight follows: those shown. Invisible glass (opacity 0 or a
    /// fill of alpha 0) is itself a helper — another highlight, or a refraction-only layer as Passwords' `.refraction`
    /// copies — and is left out.
    func highlightable(in ids: [UUID]?) -> [UUID] {
        groups.filter { ids?.contains($0.id) ?? true }.flatMap { g in
            g.layers.filter { l in
                let invisible = l.opacity == 0 || (l.fill.kind == .solid && l.fill.color.a == 0)
                return l.visible && g.visible && !invisible && canHighlight(l.id)
            }.map(\.id)
        }
    }

    /// A new top group with one highlight layer per source (`each`) or one for their union. Its id, or nil when none of
    /// them has an outline.
    mutating func addEdgeHighlight(_ sources: [UUID], each: Bool, name: String = "Edge Highlight") -> UUID? {
        guard !sources.isEmpty else { return nil }
        let names = Dictionary(groups.flatMap(\.layers).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let layers: [LayerModel] = each
            ? sources.map { EdgeHighlights.layer(name: (names[$0] ?? "Layer") + " Highlight", sources: [$0]) }
            : [EdgeHighlights.layer(name: sources.count == 1 ? (names[sources[0]] ?? "Layer") + " Highlight" : "Outline Highlight", sources: sources)]
        var group = EdgeHighlights.group(name: name, layers: [])
        group.layers = layers.compactMap { highlightLayer($0, in: group) }
        guard !group.layers.isEmpty else { return nil }
        groups.append(group)
        return group.id
    }

    /// The groups an edge highlight's sources are in, other than its own.
    func highlightSourceGroups(_ id: UUID) -> [UUID] {
        guard let (gi, li) = indices(ofLayer: id), let link = groups[gi].layers[li].highlight else { return [] }
        var out: [UUID] = []
        for s in link.sources {
            if let (sg, _) = indices(ofLayer: s), sg != gi, !out.contains(groups[sg].id) { out.append(groups[sg].id) }
        }
        return out
    }
}

extension Store {
    /// The layers an edge highlight made now would follow: the selected layer; the selected group's layers; with the
    /// canvas or nothing selected, every layer. Hidden and invisible ones and other highlights are left out (a layer
    /// selected on its own is taken unless it is a highlight).
    var edgeHighlightSources: [UUID] {
        switch selection {
        case .layer(let id): document.canHighlight(id) ? [id] : []
        case .group(let id): document.highlightable(in: [id])
        case .canvas, nil: document.highlightable(in: nil)
        }
    }

    /// Insert ▸ Edge Highlight: a new top group of invisible glass that draws only its edge over the selection.
    /// `each`: one highlight layer per source (Passwords' keys); otherwise one for their union (Step-by-Step's paper).
    func addEdgeHighlight(each: Bool) {
        var doc = document
        guard let group = doc.addEdgeHighlight(edgeHighlightSources, each: each) else { NSSound.beep(); return }
        commitUndo()
        document = doc
        commitUndo()
        expanded.insert(group)
        selection = each ? .group(group) : .layer(doc.groups.last!.layers[0].id)
    }

    /// The groups an edge highlight's sources are in, other than its own.
    func highlightSourceGroups(_ id: UUID) -> [UUID] {
        document.highlightSourceGroups(id)
    }

    /// Turns the specular highlight off in the groups the highlight's sources are in, so the edge is drawn once, by the
    /// highlight (as Step-by-Step Help's paper pieces have it off).
    func turnOffSourceSpecular(_ id: UUID) {
        let ids = highlightSourceGroups(id)
        guard !ids.isEmpty else { return }
        commitUndo()
        for gid in ids { editGroup(gid) { $0.specular = .off } }
        commitUndo()
    }

    /// Stops following the sources: the layer keeps its shape as plain vector art.
    func unlinkHighlight(_ id: UUID) {
        editLayer(id) { $0.highlight = nil }
    }
}

// MARK: - Outlines, bitmaps included

extension EdgeHighlights {
    /// The area a layer covers in canvas units: `Outlines.outline` for vector artwork, and for a bitmap its traced
    /// alpha (`BitmapOutline`), as Xcode's hammer and Fitness's rings are bitmaps Apple drew a vector outline for.
    static func outline(_ l0: LayerModel, in g: GroupModel, document: SceneDocument) -> CGPath? {
        let l = LayerRotation.materialized(l0)   // a rotated layer: its rotated file (Rotation.swift)
        if l.kind != .image || Rasterizer.isSVG(l.path) { return Outlines.outline(l, in: g, document: document)?.path }
        var f = document.frame(of: l, in: g)
        guard f.width > 0, f.height > 0, let traced = BitmapOutline.load(l.path) else { return nil }
        // Being transformed (LayerRotation.previewing): the unturned bitmap's outline, turned in memory.
        var turn = CGAffineTransform.identity
        if l.rotates, let tn = LayerRotation.turn(l) {
            let grown = f
            f = document.frame(of: LayerRotation.unturned(l, tn), in: g)
            turn = LayerRotation.canvasTransform(tn, page: f, grown: grown)
        }
        // The bitmap is drawn stretched over its frame (Rasterizer); a mirrored one flipped in it.
        let mirrored = document.mirrored(l, in: g)
        let kx = f.width / traced.size.width, ky = f.height / traced.size.height
        var t = CGAffineTransform(a: mirrored ? -kx : kx, b: 0, c: 0, d: ky, tx: mirrored ? f.maxX : f.minX, ty: f.minY).concatenating(turn)
        return traced.area.copy(using: &t)
    }
}

/// A bitmap's outline: where its alpha crosses one half, traced with marching squares (each crossing interpolated
/// between pixel centres, so the edge is smooth to a fraction of a pixel), simplified to within a quarter pixel. In the
/// bitmap's pixels, y down. Kept per file and modification date.
struct BitmapOutline {
    let size: CGSize
    let area: CGPath

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: BitmapOutline?] = [:]

    static func load(_ path: String) -> BitmapOutline? {
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(path)|\(modified)"
        lock.lock()
        if let hit = cache[key] { lock.unlock(); return hit }
        lock.unlock()
        let made = Rasterizer.load(path: path).flatMap { trace($0) }
        lock.lock()
        cache[key] = made
        lock.unlock()
        return made
    }

    static func trace(_ image: CGImage, threshold: Double = 0.5) -> BitmapOutline? {
        // Alpha at up to 2048 pixels on the long side, with a transparent border so every contour closes.
        let k = min(1, 2048 / Double(max(image.width, image.height)))
        let w = max(1, Int((Double(image.width) * k).rounded())), h = max(1, Int((Double(image.height) * k).rounded()))
        let W = w + 2, H = h + 2
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 1, y: 1, width: w, height: h))   // rows come out top first
        guard let data = ctx.data else { return nil }
        let rowBytes = ctx.bytesPerRow
        var alpha = [UInt8](repeating: 0, count: W * H)
        for y in 0..<H { memcpy(&alpha[y * W], data + y * rowBytes, W) }
        let level = threshold * 255
        func a(_ x: Int, _ y: Int) -> Double { Double(alpha[y * W + x]) }

        // Corners are pixel centres (x, y); edge ids: horizontal (x,y)–(x+1,y) = 2·(y·W + x), vertical (x,y)–(x,y+1) = +1.
        func point(_ e: Int) -> CGPoint {
            let i = e >> 1, x = i % W, y = i / W
            let (x2, y2) = e & 1 == 0 ? (x + 1, y) : (x, y + 1)
            let v0 = a(x, y), v1 = a(x2, y2)
            let t = v1 != v0 ? (level - v0) / (v1 - v0) : 0.5
            return CGPoint(x: Double(x) + t * Double(x2 - x) - 1 + 0.5, y: Double(y) + t * Double(y2 - y) - 1 + 0.5)
        }
        var next: [Int: Int] = [:]   // each segment from one edge to the next, inside on the left
        next.reserveCapacity(4096)
        for y in 0..<(H - 1) {
            for x in 0..<(W - 1) {
                let tl = a(x, y) > level, tr = a(x + 1, y) > level, br = a(x + 1, y + 1) > level, bl = a(x, y + 1) > level
                let c = (tl ? 8 : 0) | (tr ? 4 : 0) | (br ? 2 : 0) | (bl ? 1 : 0)
                if c == 0 || c == 15 { continue }
                let top = 2 * (y * W + x), bottom = 2 * ((y + 1) * W + x), left = 2 * (y * W + x) + 1, right = 2 * (y * W + x + 1) + 1
                func seg(_ from: Int, _ to: Int) { next[from] = to }
                switch c {   // y down: walking with the inside on the left goes round each shape counter-clockwise on screen
                case 1: seg(bottom, left)
                case 2: seg(right, bottom)
                case 3: seg(right, left)
                case 4: seg(top, right)
                case 5:
                    if (a(x, y) + a(x + 1, y) + a(x + 1, y + 1) + a(x, y + 1)) / 4 > level { seg(top, left); seg(bottom, right) }
                    else { seg(top, right); seg(bottom, left) }
                case 6: seg(top, bottom)
                case 7: seg(top, left)
                case 8: seg(left, top)
                case 9: seg(bottom, top)
                case 10:
                    if (a(x, y) + a(x + 1, y) + a(x + 1, y + 1) + a(x, y + 1)) / 4 > level { seg(left, bottom); seg(right, top) }
                    else { seg(left, top); seg(right, bottom) }
                case 11: seg(right, top)
                case 12: seg(left, right)
                case 13: seg(bottom, right)
                case 14: seg(left, bottom)
                default: break
                }
            }
        }
        guard !next.isEmpty else { return nil }
        let path = CGMutablePath()
        var left = next
        while let (start, _) = left.first {
            var loop: [CGPoint] = []
            var e = start
            while let n = left.removeValue(forKey: e) { loop.append(point(e)); e = n }
            guard loop.count >= 3 else { continue }
            let simple = simplified(loop, tolerance: 0.25)
            guard simple.count >= 3 else { continue }
            path.addLines(between: simple.map { CGPoint(x: $0.x / k, y: $0.y / k) })
            path.closeSubpath()
        }
        guard !path.isEmpty else { return nil }
        return BitmapOutline(size: CGSize(width: image.width, height: image.height), area: path.normalized(using: .evenOdd))
    }

    /// Douglas–Peucker on a closed loop: split at the point farthest from the first, simplify both halves.
    static func simplified(_ loop: [CGPoint], tolerance: Double) -> [CGPoint] {
        guard loop.count > 4 else { return loop }
        let p0 = loop[0]
        let far = loop.indices.max { hypot(loop[$0].x - p0.x, loop[$0].y - p0.y) < hypot(loop[$1].x - p0.x, loop[$1].y - p0.y) }!
        func dp(_ pts: ArraySlice<CGPoint>) -> [CGPoint] {
            guard pts.count > 2, let a = pts.first, let b = pts.last else { return Array(pts) }
            let dx = b.x - a.x, dy = b.y - a.y, len = max(hypot(dx, dy), 1e-9)
            var best = 0.0, at = pts.startIndex
            for i in pts.indices.dropFirst().dropLast() {
                let d = abs((pts[i].x - a.x) * dy - (pts[i].y - a.y) * dx) / len
                if d > best { best = d; at = i }
            }
            if best <= tolerance { return [a, b] }
            return Array(dp(pts[pts.startIndex...at]).dropLast()) + dp(pts[at...])
        }
        let first = dp(loop[0...far]), second = dp(ArraySlice(loop[far...] + [loop[0]]))
        return Array(first.dropLast()) + Array(second.dropLast())
    }
}
