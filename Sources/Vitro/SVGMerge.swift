import AppKit

// Merge Layers (2026-12-07, split phase two): several SVG layers of one group (SVG images, or shape, text and vector
// layers, which are saved as SVG) become one SVG image layer, the reverse of Split into Layers.
//
// The merged file's page is the layers' frames together, in the group's points, so the merged layer sits at scale 1
// where they were. Each layer's artwork (as saved: rotated, flipped) goes in as a <g> placing its page on its frame,
// in stacking order, bottom first. Its ids and classes get a prefix of their own, so gradients and <style> rules of
// different files do not collide. The <g> takes the root's presentation attributes; the root's namespaces move to
// the merged root.
//
// One layer has one fill and one glass. When the layers' fills are the same, the merged layer keeps it. Otherwise a
// solid fill is written into that layer's artwork as its colors, an automatic one keeps the artwork's colors, and a
// gradient or image fill can't be kept (noted). Other styles (opacity, blend mode, glass…) are the bottom layer's;
// differences are noted. Content outside a layer's page, which the page cut off, may show in the merged layer.

enum SVGMerge {
    /// The words the file names of all `layers` start with (“art” for “art stroke.svg” and “art.svg”), or nil when
    /// they share none or a layer has no file (a shape, text or vector layer).
    static func commonStem(_ layers: [LayerModel]) -> String? {
        guard layers.allSatisfy({ $0.kind == .image && !$0.path.isEmpty }) else { return nil }
        let words = layers.map { URL(fileURLWithPath: $0.path).deletingPathExtension().lastPathComponent.split(separator: " ", omittingEmptySubsequences: false) }
        guard var common = words.first else { return nil }
        for w in words.dropFirst() {
            common = Array(zip(common, w).prefix { $0 == $1 }.map(\.0))
        }
        let stem = common.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return stem.isEmpty ? nil : stem
    }

    static func mergeable(_ l: LayerModel) -> Bool {
        guard !l.followsOthers else { return false }
        return l.kind == .image ? Rasterizer.isSVG(l.path) && FileManager.default.fileExists(atPath: l.path) : [.shape, .text, .vector].contains(l.kind)
    }

    /// The layer's artwork as saved and its page in points (rotated and flipped layers: as they are drawn).
    static func artwork(_ l: LayerModel) -> (text: String, size: CGSize)? {
        let m = LayerRotation.materialized(l, preview: false)
        if m.kind == .image {
            guard let text = try? String(contentsOfFile: m.path, encoding: .utf8) else { return nil }
            return (text, CGSize(width: m.width, height: m.height))
        }
        guard let text = IconFile.svg(for: m) else { return nil }
        return (text, m.contentSize)
    }

    private static let attribute = try! NSRegularExpression(pattern: #"([\w:.-]+)\s*=\s*(?:"([^"]*)"|'([^']*)')"#)

    /// The artwork as a <g> drawing its page onto `frame` (merged-page units), ids and classes prefixed with `prefix`,
    /// and the namespaces its root declared.
    static func embed(_ text: String, size: CGSize, frame: CGRect, prefix: String) -> (group: String, namespaces: [String: String])? {
        guard let open = text.range(of: #"<svg\b[^>]*>"#, options: .regularExpression) else { return nil }
        let tag = String(text[open])
        let selfClosing = tag.hasSuffix("/>")
        let inner: String
        if selfClosing { inner = "" } else {
            guard let close = text.range(of: "</svg>", options: .backwards), close.lowerBound >= open.upperBound else { return nil }
            inner = String(text[open.upperBound..<close.lowerBound])
        }
        var attrs: [(String, String)] = []
        let ns = tag as NSString
        for m in attribute.matches(in: tag, range: NSRange(location: 0, length: ns.length)) {
            let v = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : ns.substring(with: m.range(at: 3))
            attrs.append((ns.substring(with: m.range(at: 1)), v))
        }
        func value(_ name: String) -> String? { attrs.first { $0.0 == name }?.1 }
        func length(_ s: String?) -> Double? {
            guard let s, !s.hasSuffix("%") else { return nil }
            return Double(s.trimmingCharacters(in: CharacterSet(charactersIn: "0123456789.-eE").inverted))
        }
        var box = CGRect(origin: .zero, size: size)
        if let v = value("viewBox") {
            let n = v.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
            if n.count == 4, n[2] > 0, n[3] > 0 { box = CGRect(x: n[0], y: n[1], width: n[2], height: n[3]) }
        } else if let w = length(value("width")), let h = length(value("height")), w > 0, h > 0 {
            box = CGRect(x: 0, y: 0, width: w, height: h)
        }
        // The page onto the frame: stretched with preserveAspectRatio="none", else fitted and centred (the default).
        var sx = frame.width / box.width, sy = frame.height / box.height
        var tx = frame.minX, ty = frame.minY
        if !(value("preserveAspectRatio") ?? "").hasPrefix("none") {
            let s = min(sx, sy)
            tx += (frame.width - box.width * s) / 2
            ty += (frame.height - box.height * s) / 2
            sx = s; sy = s
        }
        tx -= box.minX * sx
        ty -= box.minY * sy
        let place = "translate(\(ICExport.num(tx)) \(ICExport.num(ty))) scale(\(ICExport.num(sx)) \(ICExport.num(sy)))"
        var namespaces: [String: String] = [:]
        var kept: [String] = []
        let dropped: Set<String> = ["xmlns", "version", "baseProfile", "width", "height", "viewBox", "x", "y", "preserveAspectRatio",
                                    "enable-background", "zoomAndPan", "contentScriptType", "contentStyleType"]
        var transform = place
        for (k, v) in attrs {
            if k.hasPrefix("xmlns:") { namespaces[k] = v; continue }
            if dropped.contains(k) { continue }
            if k == "transform" { transform += " " + v; continue }
            kept.append("\(k)=\"\(v.replacingOccurrences(of: "\"", with: "&quot;"))\"")
        }
        let group = "<g transform=\"\(transform)\"" + (kept.isEmpty ? "" : " " + kept.joined(separator: " ")) + ">" + inner + "</g>"
        return (prefixed(group, prefix), namespaces)
    }

    private static let idAttribute = try! NSRegularExpression(pattern: #"(?<![\w:-])id\s*=\s*(["'])([^"']*)\1"#)
    private static let urlReference = try! NSRegularExpression(pattern: #"url\(\s*(['"]?)#([^)'"\s]+)\1\s*\)"#)
    private static let hrefReference = try! NSRegularExpression(pattern: #"((?:xlink:)?href)\s*=\s*(["'])#([^"']*)\2"#)
    private static let classAttribute = try! NSRegularExpression(pattern: #"(?<![\w:-])class\s*=\s*(["'])([^"']*)\1"#)
    private static let styleBlock = try! NSRegularExpression(pattern: #"(<style\b[^>]*>)(.*?)(</style>)"#, options: [.dotMatchesLineSeparators])

    /// `text` with its ids, references to them, classes and <style> selectors prefixed.
    static func prefixed(_ text: String, _ p: String) -> String {
        func replace(_ re: NSRegularExpression, in s: String, _ make: (NSTextCheckingResult, NSString) -> String) -> String {
            let ns = s as NSString
            var out = "", last = 0
            for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last)) + make(m, ns)
                last = m.range.location + m.range.length
            }
            return out + ns.substring(from: last)
        }
        var s = replace(idAttribute, in: text) { m, ns in "id=\(ns.substring(with: m.range(at: 1)))\(p)\(ns.substring(with: m.range(at: 2)))\(ns.substring(with: m.range(at: 1)))" }
        s = replace(urlReference, in: s) { m, ns in "url(#\(p)\(ns.substring(with: m.range(at: 2))))" }
        s = replace(hrefReference, in: s) { m, ns in
            let q = ns.substring(with: m.range(at: 2))
            return "\(ns.substring(with: m.range(at: 1)))=\(q)#\(p)\(ns.substring(with: m.range(at: 3)))\(q)"
        }
        s = replace(classAttribute, in: s) { m, ns in
            let q = ns.substring(with: m.range(at: 1))
            let names = ns.substring(with: m.range(at: 2)).split(separator: " ").map { p + $0 }.joined(separator: " ")
            return "class=\(q)\(names)\(q)"
        }
        // Selectors (outside the braces) of <style> rules: .class and #id.
        s = replace(styleBlock, in: s) { m, ns in
            let css = ns.substring(with: m.range(at: 2))
            var out = "", depth = 0, selector = ""
            func flush() {
                out += selector.replacingOccurrences(of: #"([.#])(-?[_a-zA-Z][\w-]*)"#, with: "$1\(p)$2", options: .regularExpression)
                selector = ""
            }
            for ch in css {
                if depth == 0 && ch != "{" { selector.append(ch); continue }
                if ch == "{" { if depth == 0 { flush() }; depth += 1 } else if ch == "}" { depth -= 1 }
                out.append(ch)
            }
            flush()
            return ns.substring(with: m.range(at: 1)) + out + ns.substring(with: m.range(at: 3))
        }
        return s
    }
}

extension SceneDocument {
    /// Replaces layers `ids` (two or more SVG layers of one group) by one SVG image layer drawing them all, where the
    /// topmost of them was. Returns its id and notes on what changed.
    mutating func mergeLayers(_ ids: [UUID], stem: String = "Merged") throws -> (id: UUID, notes: [String]) {
        let found = ids.compactMap { indices(ofLayer: $0) }
        guard found.count >= 2, found.count == ids.count else { throw SVGSplit.Failure(message: "Select two or more layers.") }
        guard Set(found.map(\.group)).count == 1 else { throw SVGSplit.Failure(message: "The layers must be in the same group.") }
        let gi = found[0].group
        let order = found.map(\.layer).sorted()
        let layers = order.map { groups[gi].layers[$0] }
        if let bad = layers.first(where: { !SVGMerge.mergeable($0) }) {
            throw SVGSplit.Failure(message: "“\(bad.name)” isn’t an SVG layer. Only SVG images and shape, text and vector layers can be merged.")
        }

        var notes: [String] = []
        let base = layers[0]
        func fills(_ l: LayerModel) -> [String: StyleValue] {
            var out: [String: StyleValue] = ["": .fill(l.baseValue("fill").flatMap { if case .fill(let f) = $0 { f } else { nil } } ?? l.fill)]
            for (v, value) in l.variants?.overrides("fill") ?? [] { out[v] = value }
            return out
        }
        let sameFill = layers.allSatisfy { fills($0) == fills(base) }
        // Each layer's frame in the group's points, and the page around them all.
        var frames: [CGRect] = []
        var parts: [(text: String, size: CGSize)] = []
        for l in layers {
            guard var art = SVGMerge.artwork(l) else { throw SVGSplit.Failure(message: "“\(l.name)” can’t be read.") }
            if !sameFill {
                let f = l.baseValue("fill").flatMap { v -> Fill? in if case .fill(let f) = v { f } else { nil } } ?? l.fill
                switch f.kind {
                case .solid: art.text = SVGEdit.recolored(art.text, from: nil, to: RGBA(r: f.color.r, g: f.color.g, b: f.color.b))
                case .automatic: break
                default: notes.append("“\(l.name)”’s fill (\(f.title)) can’t be kept; its own colors show.")
                }
                if l.variants?.overrides("fill").isEmpty == false { notes.append("“\(l.name)”’s fill per appearance can’t be kept.") }
            }
            let m = LayerRotation.materialized(l, preview: false)
            let w = art.size.width * l.scale, h = art.size.height * l.scale
            frames.append(CGRect(x: m.x - w / 2, y: m.y - h / 2, width: w, height: h))
            parts.append(art)
        }
        let page = frames.reduce(CGRect.null) { $0.union($1) }
        var namespaces: [String: String] = ["xmlns:xlink": "http://www.w3.org/1999/xlink"]
        var body = ""
        for (k, part) in parts.enumerated() {
            guard let e = SVGMerge.embed(part.text, size: part.size, frame: frames[k].offsetBy(dx: -page.minX, dy: -page.minY), prefix: "m\(k + 1)-")
            else { throw SVGSplit.Failure(message: "“\(layers[k].name)” isn’t an SVG Vitro can merge.") }
            for (key, v) in e.namespaces where namespaces[key] == nil { namespaces[key] = v }
            body += "\n" + e.group
        }
        let root = "<svg xmlns=\"http://www.w3.org/2000/svg\" " + namespaces.sorted { $0.key < $1.key }.map { "\($0.key)=\"\($0.value)\"" }.joined(separator: " ")
            + " width=\"\(ICExport.num(page.width))\" height=\"\(ICExport.num(page.height))\" viewBox=\"0 0 \(ICExport.num(page.width)) \(ICExport.num(page.height))\">"
        let text = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" + root + body + "\n</svg>\n"
        // Parts of one file (split, or an extracted element and the rest) are named after it again: their files
        // are “art stroke.svg”, “art leaves.svg”, or “art sun.svg” and “art.svg”.
        let common = SVGMerge.commonStem(layers)
        let url = try SVGEdit.write(Array(text.utf8), like: (common ?? stem) + ".svg")

        // Styles other than fill and position that differ from the bottom layer's.
        var differing = Set<String>()
        for l in layers.dropFirst() {
            for k in LayerModel.styleKeys where k.key != "fill" && k.key != "position" {
                if l.baseValue(k.key) != base.baseValue(k.key) || l.variants?.overrides(k.key).map(\.variant) != base.variants?.overrides(k.key).map(\.variant)
                    || zip(l.variants?.overrides(k.key) ?? [], base.variants?.overrides(k.key) ?? []).contains(where: { $0.value != $1.value }) {
                    differing.insert(k.title)
                }
            }
        }
        if !differing.isEmpty {
            notes.append("The merged layer has “\(base.name)”’s " + differing.sorted().joined(separator: ", ").lowercased() + "; the other layers’ differed.")
        }

        var merged = base
        merged.id = UUID()
        merged.kind = .image
        merged.name = common ?? (layers.count <= 3 ? layers.map(\.name).joined(separator: " + ") : "\(base.name) + \(layers.count - 1) more")
        merged.path = url.path
        merged.width = page.width
        merged.height = page.height
        merged.x = page.midX
        merged.y = page.midY
        merged.scale = 1
        merged.rotation = nil
        merged.flipped = nil
        merged.stretch = nil
        merged.vector = nil
        merged.highlight = nil
        merged.intersection = nil
        if !sameFill {
            merged.fill = Fill(kind: .automatic)
            if merged.variants != nil {
                merged.variants!.base["fill"] = .fill(Fill(kind: .automatic))
                for v in merged.variants!.specialized.keys { merged.variants!.specialized[v]?["fill"] = nil }
            }
        }
        if merged.variants != nil {
            merged.variants!.base["position"] = .position(page.midX, page.midY, 1)
            if merged.variants!.specialized.values.contains(where: { $0["position"] != nil }) { notes.append("Positions per appearance can’t be kept.") }
            for v in merged.variants!.specialized.keys { merged.variants!.specialized[v]?["position"] = nil }
            merged.variants!.specialized = merged.variants!.specialized.filter { !$0.value.isEmpty }
            merged = merged.showing(chain)
        }
        let top = order.last!
        for li in order.reversed() { groups[gi].layers.remove(at: li) }
        groups[gi].layers.insert(merged, at: top - (order.count - 1))
        // Layers following the merged ones follow the merged layer; an intersection keeps its shape.
        let gone = Set(ids)
        for g in groups.indices {
            for n in groups[g].layers.indices {
                if var h = groups[g].layers[n].highlight, h.sources.contains(where: gone.contains) {
                    h.sources = h.sources.filter { !gone.contains($0) } + [merged.id]
                    groups[g].layers[n].highlight = h
                }
                if let x = groups[g].layers[n].intersection, x.sources.contains(where: gone.contains) {
                    groups[g].layers[n].intersection = nil
                    notes.append("“\(groups[g].layers[n].name)” no longer follows the merged layers and keeps its shape.")
                }
            }
        }
        return (merged.id, notes)
    }
}

extension Store {
    /// Arrange ▸ Merge Layers: two or more SVG layers of one group selected.
    var canMerge: Bool {
        let ids = selectedLayerIDs
        guard ids.count >= 2 else { return false }
        let found = ids.compactMap { document.indices(ofLayer: $0) }
        return found.count == ids.count && Set(found.map(\.group)).count == 1
            && found.allSatisfy { SVGMerge.mergeable(document.groups[$0.group].layers[$0.layer]) }
    }

    func mergeSelectedLayers() {
        var doc = document
        do {
            let (id, notes) = try doc.mergeLayers(selectedLayerIDs)
            commitUndo()
            document = doc
            commitUndo()
            select([.layer(id)], primary: .layer(id))
            if !notes.isEmpty {
                let a = NSAlert()
                a.messageText = "The layers are merged."
                a.informativeText = notes.joined(separator: "\n\n")
                a.runModal()
            }
        } catch { alert("These layers can’t be merged.", error) }
    }
}
