import AppKit

// Fills only Vitro draws, written into the layer's artwork when an icon is saved (2026-12-07): an image fill
// (ImageFill.swift) and a gradient of more than two colours (GradientStops.swift). icon.json has neither, so the layer
// is saved as the bitmap Vitro draws it from (its artwork with the fill, cropped to what it draws) with a fill of None,
// which shows a bitmap's own colours in every appearance (Automatic would let Dark give light artwork the icon's fill,
// and a Dark "automatic" would draw the base fill instead). Icon Composer, ictool and the system then show it as Vitro
// does, natively; before, image fills read System Light there unless baked into an effects group.
//
// One layer has one artwork, but its fill may differ by appearance (hello's strokes take the Default background only
// in Dark). So the appearances (Default, Dark, Mono, on each platform the icon is made for) are sorted by the artwork
// they need: the layer's own (its fill Automatic or None there), a bitmap with the fill (one per different bitmap), or
// either (a colour or two-colour fill paints over any artwork alike; a hidden layer). The layer is saved once per
// artwork, each copy shown only in its appearances, as Replace for Dark does (AppearanceImage.swift): icon.json has no
// per-appearance image, but per-appearance "hidden" is honoured.
//
// The layer itself is kept in its "vitro" key ("written": the asset it was saved as, the layer, its own image's file),
// so Vitro reads it back as it was, and the added copies ("copy-of") are dropped. A file whose layer was changed in
// Icon Composer (a different image) reads as Icon Composer shows it.

enum WrittenFills {
    /// What a save writes in place of the document's layers: the document with written layers and their copies, the
    /// layers they stand for (by id; the first copy keeps the layer's id), and the copies added (copy → layer).
    struct Plan {
        var doc: SceneDocument
        var originals: [UUID: LayerModel] = [:]
        var copies: [UUID: UUID] = [:]
    }

    /// The artwork an appearance needs.
    enum Need: Hashable {
        case either
        case own
        case written(String)   // the bitmap's key
    }

    /// A bitmap written for a layer: its file, its size in pixels, layer units per pixel, and where its centre lies from
    /// the centre of the layer's page (layer units, y down).
    struct Written {
        var url: URL
        var size: CGSize
        var unit: Double
        var dx: Double
        var dy: Double
    }

    static var folder: URL { ImportsFolder.session.appendingPathComponent("Written fills", isDirectory: true) }

    /// Whether `path` is a bitmap written here (its file is the save's own, not the user's).
    static func isWritten(_ path: String) -> Bool { path.hasPrefix(folder.path + "/") }

    /// The appearances an icon has, per platform it is made for.
    static func combos(_ doc: SceneDocument) -> [(platform: Platform, appearance: Appearance)] {
        let platforms = IconFile.platforms(of: doc)
        return (platforms.isEmpty ? [.square] : platforms).flatMap { p in [Appearance.default, .dark, .tinted].map { (p, $0) } }
    }

    /// The specialization key for a combination: the appearance alone for an icon made for iOS and macOS only.
    static func key(_ c: (platform: Platform, appearance: Appearance), single: Bool) -> String {
        single ? c.appearance.variant : "\(c.platform.idiom)/\(c.appearance.variant)"
    }

    static func needsWriting(_ l: LayerModel) -> Bool {
        if l.fill.needsArtwork { return true }
        guard let v = l.variants else { return false }
        if case .fill(let f)? = v.base["fill"], f.needsArtwork { return true }
        return v.specialized.values.contains { if case .fill(let f)? = $0["fill"] { f.needsArtwork } else { false } }
    }

    static func prepare(_ doc: SceneDocument) -> Plan {
        var plan = Plan(doc: doc)
        guard doc.groups.contains(where: { $0.layers.contains(where: needsWriting) }) else { return plan }
        let combos = Self.combos(doc)
        let single = Set(combos.map(\.platform)) == [.square]
        // The document as each combination shows it, with image fills resolved: made once, when a layer needs it.
        var shown: [Int: SceneDocument] = [:]
        func showing(_ i: Int) -> SceneDocument {
            if let d = shown[i] { return d }
            var d = doc
            d.platform = combos[i].platform
            d.appearance = combos[i].appearance
            d.rightToLeft = nil
            d.showCurrent()
            // As the canvas draws it (SceneDocument.forPreview): rotations first, as an image fill shows its source
            // layer drawn; an SVG read as Display P3 where the icon says so.
            d = d.materializingRotations()
            d.resolveImageFills()
            for g in d.groups.indices {
                for l in d.groups[g].layers.indices where d.svgDisplayP3 == true && d.groups[g].layers[l].kind == .image
                    && Rasterizer.isSVG(d.groups[g].layers[l].path) { d.groups[g].layers[l].displayP3 = true }
            }
            shown[i] = d
            return d
        }
        var written: [String: Written] = [:]

        for gi in doc.groups.indices {
            var out: [LayerModel] = []
            for (li, l) in doc.groups[gi].layers.enumerated() {
                guard needsWriting(l) else { out.append(l); continue }
                let chains = combos.map { VariantChain(platform: $0.platform, appearance: $0.appearance) }
                let views = chains.map { l.showing($0) }
                // Pixels per layer unit: twice the layer's largest size on the canvas, at most 4096 pixels across.
                let largest = chains.indices.map { views[$0].scale * doc.groups[gi].showing(chains[$0]).scale }.max() ?? 1
                let content = l.contentSize
                let pixelScale = min(max(2 * largest, 0.25), 4096 / max(content.width, content.height, 1))

                var needs: [Need] = []
                for i in combos.indices {
                    let v = views[i]
                    if !v.visible { needs.append(.either); continue }
                    if v.fill.needsArtwork {
                        var drawn = showing(i).groups[gi].layers[li]
                        drawn.scale = 1
                        let k = Rasterizer.key(drawn, pixelScale: pixelScale)
                        if written[k] == nil, let w = write(drawn, pixelScale: pixelScale, name: l.name, key: k) { written[k] = w }
                        needs.append(written[k] != nil ? .written(k) : .own)
                    } else {
                        needs.append([.automatic, .none].contains(v.fill.kind) ? .own : .either)
                    }
                }
                var artworks: [Need] = []
                for n in needs where n != .either && !artworks.contains(n) { artworks.append(n) }
                guard artworks.contains(where: { if case .written = $0 { true } else { false } }) else { out.append(l); continue }
                let primary = needs[0] != .either ? needs[0] : artworks[0]
                artworks.removeAll { $0 == primary }
                artworks.insert(primary, at: 0)
                let shownIn = { (i: Int) in needs[i] == .either ? primary : needs[i] }

                for (n, artwork) in artworks.enumerated() {
                    var copy = l
                    var v = copy.variants ?? StyleVariants(base: copy.styleValues())
                    // Shown only where this artwork is needed (and the layer is visible).
                    for k in Array(v.specialized.keys) { v.specialized[k]?["hidden"] = nil }
                    for i in combos.indices {
                        v.specialized[key(combos[i], single: single), default: [:]]["hidden"] = .bool(shownIn(i) == artwork && views[i].visible)
                    }
                    v.base["hidden"] = v.specialized[key(combos[0], single: single)]?["hidden"]
                    if case .written(let k) = artwork, let w = written[k] {
                        copy.kind = .image
                        copy.path = w.url.path
                        copy.width = w.size.width
                        copy.height = w.size.height
                        copy.rotation = nil
                        copy.flipped = nil
                        copy.stretch = nil
                        copy.shape = nil
                        copy.vector = nil
                        copy.ring = nil
                        copy.grid = nil
                        copy.highlight = nil
                        copy.intersection = nil
                        copy.displayP3 = nil
                        // The bitmap's own colours wherever it shows.
                        v.base["fill"] = .fill(Fill(kind: .none))
                        for k in Array(v.specialized.keys) { v.specialized[k]?["fill"] = nil }
                        // The bitmap's pixels at the layer's scale, its centre where the drawn part's is.
                        func place(_ value: StyleValue?) -> StyleValue? {
                            guard case .position(let x, let y, let s)? = value else { return value }
                            return .position(x + w.dx * s, y + w.dy * s, s * w.unit)
                        }
                        v.base["position"] = place(v.base["position"])
                        for k in Array(v.specialized.keys) {
                            guard let p = v.specialized[k]?["position"] else { continue }
                            v.specialized[k]?["position"] = place(p)
                        }
                    }
                    for k in Array(v.specialized.keys) where v.specialized[k]?.isEmpty == true { v.specialized[k] = nil }
                    copy.variants = v
                    copy = copy.showing(doc.chain)
                    if n == 0 {
                        plan.originals[l.id] = l
                    } else {
                        copy.id = UUID()
                        copy.icon = nil
                        let titles = combos.indices.filter { shownIn($0) == artwork }.map { combos[$0].appearance.title }
                        copy.name = "\(l.name) (\(Array(NSOrderedSet(array: titles)).compactMap { $0 as? String }.joined(separator: ", ")))"
                        plan.copies[copy.id] = l.id
                    }
                    out.append(copy)
                }
            }
            plan.doc.groups[gi].layers = out
        }
        return plan
    }

    /// The layer as Vitro draws it (its artwork with its fill, at `pixelScale` pixels per unit), cropped to what it
    /// draws, as a PNG.
    private static func write(_ l: LayerModel, pixelScale: Double, name: String, key: String) -> Written? {
        guard let image = Rasterizer.image(for: l, pixelScale: pixelScale) else { return nil }
        let page = l.contentSize   // (rotations are already materialized)
        guard image.width > 0, page.width > 0, let rect = Rasterizer.contentRect(image), rect.width > 0, rect.height > 0,
              let cropped = image.cropping(to: rect.integral) else { return nil }
        let unit = page.width / Double(image.width)
        let r = rect.integral
        let hash = String(key.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }, radix: 16)
        let dir = folder.appendingPathComponent(hash, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = String(name.map { "/:\\".contains($0) ? "-" : $0 })
        let url = dir.appendingPathComponent("\(safe.isEmpty ? "Layer" : safe) fill.png")
        guard Rasterizer.writePNG(cropped, to: url) else { return nil }
        return Written(url: url, size: CGSize(width: cropped.width, height: cropped.height), unit: unit,
                       dx: (r.midX - Double(image.width) / 2) * unit, dy: (r.midY - Double(image.height) / 2) * unit)
    }

    // MARK: Reading back

    /// The layer a written layer's "vitro" key keeps, if its image is still the one written.
    static func original(_ o: [String: Any], imageName: String, assets: URL) -> LayerModel? {
        guard let v = o["vitro"] as? [String: Any], let w = v["written"] as? [String: Any], w["asset"] as? String == imageName,
              let saved = w["layer"] as? [String: Any], var l: LayerModel = IconFile.decode(saved) else { return nil }
        if let id = (v["id"] as? String).flatMap(UUID.init) { l.id = id }
        if l.kind == .image, let source = w["source"] as? String { l.path = assets.appendingPathComponent(source).path }
        mapImagePaths(&l) { $0.hasPrefix("/") ? $0 : assets.appendingPathComponent($0).path }
        return l
    }

    /// Changes the picture files of the layer's image fills, in every appearance (saved by their name in Assets).
    static func mapImagePaths(_ l: inout LayerModel, _ change: (String) throws -> String) rethrows {
        func map(_ f: inout Fill) throws { if f.kind == .image, !f.imagePath.isEmpty { f.imagePath = try change(f.imagePath) } }
        try map(&l.fill)
        guard var v = l.variants else { return }
        if case .fill(var f)? = v.base["fill"] { try map(&f); v.base["fill"] = .fill(f) }
        for k in Array(v.specialized.keys) {
            guard case .fill(var f)? = v.specialized[k]?["fill"] else { continue }
            try map(&f)
            v.specialized[k]?["fill"] = .fill(f)
        }
        l.variants = v
    }

    /// A group's layer objects without the copies of layers that read back as themselves.
    static func withoutCopies(_ layers: [[String: Any]]) -> [[String: Any]] {
        var restored = Set<String>()
        for o in layers {
            guard let v = o["vitro"] as? [String: Any], let w = v["written"] as? [String: Any], let id = v["id"] as? String,
                  w["asset"] as? String == o["image-name"] as? String else { continue }
            restored.insert(id)
        }
        return layers.filter { o in
            guard let of = (o["vitro"] as? [String: Any])?["copy-of"] as? String else { return true }
            return !restored.contains(of)
        }
    }
}
