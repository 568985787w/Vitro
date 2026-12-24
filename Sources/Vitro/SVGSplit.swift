import AppKit

// Split into Layers (2026-12-07): one SVG image layer becomes several, so each part can have its own glass, fill,
// opacity and group. An icon made elsewhere often arrives as one SVG holding the whole artwork.
//
// Every part is the file with the other parts taken out (as CrossingPieces cuts a file), so its page, styles,
// gradients, clip paths and transforms are the file's as written and the parts overlay exactly where the source drew.
// Each part is an image layer placed and styled as the source (position, scale, fill, glass, opacity, blend mode,
// per-appearance values); the parts take the source's place in its group, the first drawn at the bottom.
//
// - By element: each child of the SVG's root (a top-level <g> is one part). When the root holds a single group, its
//   children are the parts instead (and so on down).
// - By shape: each separate shape of each drawn element: a path's subpaths, holes kept with the shape around them
//   (a stroke without fill: each subpath).
// - By color: the drawn elements of one color together (the fill, else the stroke).
//
// A layer fill that is a gradient spans each part's own drawing, so the colors change; the app asks first.

enum SVGSplit {
    enum Mode: String, CaseIterable, Codable {
        case elements, shapes, colors

        var title: String {
            L { switch self {
            case .elements: "By Element"
            case .shapes: "By Shape"
            case .colors: "By Color"
            } }
        }
    }

    struct Part {
        var name: String?   // the element's id or label, or the color; nil: the caller numbers it
        var url: URL
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Whether a layer is an SVG image layer (what can be split).
    static func splittable(_ l: LayerModel) -> Bool {
        l.kind == .image && Rasterizer.isSVG(l.path) && !l.followsOthers && FileManager.default.fileExists(atPath: l.path)
    }

    /// Whether the layer's fill is a gradient in any appearance (then each part's gradient spans only that part).
    static func hasGradientFill(_ l: LayerModel) -> Bool {
        func gradient(_ f: Fill) -> Bool { [.gradient, .systemLight, .systemDark].contains(f.kind) }
        if gradient(l.fill) { return true }
        return l.variants?.overrides("fill").contains { if case .fill(let f) = $0.value { gradient(f) } else { false } } ?? false
    }

    // MARK: Splitting a file

    static let containers: Set<String> = ["defs", "clipPath", "mask", "symbol", "pattern", "linearGradient",
                                                  "radialGradient", "filter", "marker", "style", "title", "desc", "metadata"]
    /// Drawn content the SVG reader does not see as shapes: kept whole in an element split, refused otherwise.
    private static let unread: Set<String> = ["text", "image", "use", "foreignObject"]

    /// The parts of an SVG, bottom to top, written as files of their own named “stem part.svg” (stem: the file's
    /// own name unless given); notes on what changes.
    /// A file read for cutting: its bytes, elements (start-tag order), tags, parents, drawn shapes and unread content.
    struct Parsed {
        let file: String
        let text: String
        let bytes: [UInt8]
        let elements: [SVGStrokes.Element]
        let tags: [String]
        let parent: [Int]
        let shapesOf: [Int: [SVGShape]]
        let drawn: [Int]
        let others: [Int]

        /// The element units of an element split: the root's children holding something drawn (a single group's
        /// children instead, and so on down), bottom to top.
        var units: [Int] {
            var marked = Set<Int>()
            for c in drawn + others {
                var p = c
                while p >= 0, marked.insert(p).inserted { p = parent[p] }
            }
            func units(of i: Int) -> [Int] { elements.indices.filter { parent[$0] == i && marked.contains($0) && !SVGSplit.containers.contains(tags[$0]) } }
            var root = elements.indices.first { tags[$0] == "svg" } ?? 0
            var list = units(of: root)
            while list.count == 1, ["g", "a", "svg", "switch"].contains(tags[list[0]]), units(of: list[0]).count >= 1 {
                root = list[0]
                list = units(of: root)
            }
            return list
        }

        /// What a drawing app calls unit `i`: its label, or its tag and number.
        func name(_ i: Int, number: Int) -> String { SVGSplit.label(elements[i]) ?? "\(tags[i]) \(number)" }
    }

    static func parse(_ path: String) throws -> Parsed {
        let file = URL(fileURLWithPath: path).lastPathComponent
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { throw Failure(message: "“\(file)” can’t be read.") }
        guard let doc = try? SVGDocument.load(data: Data(text.utf8)) else { throw Failure(message: "“\(file)” isn’t an SVG Vitro can read.") }
        let bytes = Array(text.utf8)
        let elements = SVGStrokes.scan(bytes)
        guard !elements.isEmpty else { throw Failure(message: "“\(file)” has no elements.") }
        let tags = elements.map { tag(bytes, $0) }
        var parent = [Int](repeating: -1, count: elements.count)
        var open: [Int] = []
        for i in elements.indices {
            while let top = open.last, elements[i].start >= elements[top].end { open.removeLast() }
            parent[i] = open.last ?? -1
            open.append(i)
        }
        func inContainer(_ i: Int) -> Bool {
            var p = i
            while p >= 0 { if containers.contains(tags[p]) { return true }; p = parent[p] }
            return false
        }
        var shapesOf: [Int: [SVGShape]] = [:]
        for s in doc.shapes where s.opacity > 0 && s.element >= 0 && s.element < elements.count { shapesOf[s.element, default: []].append(s) }
        let others = elements.indices.filter { unread.contains(tags[$0]) && !inContainer($0) }
        return Parsed(file: file, text: text, bytes: bytes, elements: elements, tags: tags, parent: parent, shapesOf: shapesOf,
                      drawn: shapesOf.keys.sorted(), others: others)
    }

    static func split(_ path: String, by mode: Mode, stem given: String? = nil) throws -> (parts: [Part], notes: [String]) {
        let parsed = try parse(path)
        let file = parsed.file, text = parsed.text, bytes = parsed.bytes, elements = parsed.elements, tags = parsed.tags
        let parent = parsed.parent, shapesOf = parsed.shapesOf, drawn = parsed.drawn, others = parsed.others

        var pieces: [(name: String?, bytes: [UInt8])] = []
        var notes: [String] = []
        switch mode {
        case .elements:
            let list = parsed.units
            let ranges = list.map { elements[$0].start..<elements[$0].end }
            for (k, u) in list.enumerated() {
                pieces.append((label(elements[u]), removing(ranges.enumerated().filter { $0.offset != k }.map(\.element), from: bytes)))
            }
        case .shapes, .colors:
            if !others.isEmpty {
                throw Failure(message: "“\(file)” has text, images or linked elements, which can only be split by element.")
            }
            let ranges = drawn.map { elements[$0].start..<elements[$0].end }
            func keeping(_ keep: [Int: String?]) -> [UInt8] {   // drawn element → its new d (nil: as written)
                var out = [UInt8]()
                out.reserveCapacity(bytes.count)
                var at = 0
                for (k, e) in drawn.enumerated() {
                    let r = ranges[k]
                    guard r.lowerBound >= at else { continue }
                    out += bytes[at..<r.lowerBound]
                    if let d = keep[e] { out += d.map { withD(Array(bytes[r]), $0) } ?? Array(bytes[r]) }
                    at = r.upperBound
                }
                out += bytes[at...]
                return withoutUnusedPaints(out)
            }
            if mode == .shapes {
                for e in drawn {
                    let s = shapesOf[e]!
                    // Named after the element, or the group it is in.
                    var name = label(elements[e])
                    var up = parent[e]
                    while name == nil, up >= 0, tags[up] != "svg" { name = label(elements[up]); up = parent[up] }
                    let filled = s.contains { $0.fill != nil }
                    guard tags[e] == "path", let local = s.first?.local,
                          case let groups = shapes(local, evenOdd: s.contains { $0.evenOdd }, filled: filled), groups.count > 1 else {
                        pieces.append((name, keeping([e: String?.none])))
                        continue
                    }
                    for (k, g) in groups.enumerated() {
                        pieces.append((name.map { "\($0) \(k + 1)" }, keeping([e: PathData.string(g)])))
                    }
                }
            } else {
                var order: [String] = []
                var members: [String: [Int]] = [:]
                for e in drawn {
                    let s = shapesOf[e]!
                    let c = s.first(where: { $0.fill != nil })?.fill ?? s.first(where: { $0.stroke != nil })?.stroke ?? .black
                    let key = colorName(c)
                    if members[key] == nil { order.append(key) }
                    members[key, default: []].append(e)
                }
                for key in order {
                    pieces.append((key, keeping(Dictionary(uniqueKeysWithValues: members[key]!.map { ($0, String?.none) }))))
                }
                // A color drawn both under and over another where they overlap stacks as one layer now.
                let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
                var keyOf: [Int: String] = [:]
                for (k, list) in members { for e in list { keyOf[e] = k } }
                let boxes = Dictionary(uniqueKeysWithValues: drawn.map { e in (e, shapesOf[e]!.reduce(CGRect.null) { $0.union($1.path.boundingBoxOfPath) }) })
                var reordered = false
                outer: for (i, a) in drawn.enumerated() {
                    for b in drawn[(i + 1)...] where rank[keyOf[a]!]! > rank[keyOf[b]!]! && boxes[a]!.intersects(boxes[b]!) {
                        reordered = true
                        break outer
                    }
                }
                if reordered {
                    notes.append("Some colors are drawn both below and above another color where they overlap. Each color is one layer now, stacked where the color first appears, so those overlaps may look different.")
                }
            }
        }
        guard pieces.count >= 2 else {
            let what = switch mode { case .elements: "element"; case .shapes: "shape"; case .colors: "color" }
            throw Failure(message: "“\(file)” draws only one \(what), so there is nothing to split.")
        }

        // Names that repeat (two elements of one group) are numbered.
        var counts: [String: Int] = [:], seen: [String: Int] = [:]
        for p in pieces { if let n = p.name { counts[n, default: 0] += 1 } }
        for k in pieces.indices {
            guard let n = pieces[k].name, counts[n]! > 1 else { continue }
            seen[n, default: 0] += 1
            pieces[k].name = "\(n) \(seen[n]!)"
        }

        let stem = given ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let hash = String(format: "%08x", UInt32(truncatingIfNeeded: (path + "|" + mode.rawValue + "|\(text.hashValue)").hashValue))
        let dir = ImportsFolder.session.appendingPathComponent("Split", isDirectory: true).appendingPathComponent("\(hash)-\(stem)".clipped(to: 255), isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var taken = Set<String>()
        var parts: [Part] = []
        for (n, p) in pieces.enumerated() {
            var base = "\(stem) \(safe(p.name ?? String(n + 1)))".clipped(to: 200)
            if taken.contains(base.lowercased()) { base += " \(n + 1)" }
            taken.insert(base.lowercased())
            let url = dir.appendingPathComponent(base + ".svg")
            try Data(p.bytes).write(to: url, options: .atomic)
            parts.append(Part(name: p.name, url: url))
        }
        return (parts, notes)
    }

    /// The file's bytes without `ranges` (sorted, not overlapping).
    /// Gradients and patterns no longer drawn by anything are dropped as well (`withoutUnusedPaints`).
    static func removing(_ ranges: [Range<Int>], from bytes: [UInt8]) -> [UInt8] {
        withoutUnusedPaints(cutting(ranges, from: bytes))
    }

    /// `bytes` without the gradients and patterns nothing refers to any more: a cut leaves the paints of what it took
    /// behind, and their colors would still be listed as the layer's own (and recolored for nothing). A paint is kept
    /// while "#id" follows anything outside it (`url(#id)`, `href="#id"`, a CSS rule); one only an unused paint referred
    /// to goes in a later pass.
    static func withoutUnusedPaints(_ bytes: [UInt8]) -> [UInt8] {
        var b = bytes
        for _ in 0..<8 {
            var drop: [Range<Int>] = []
            for e in SVGStrokes.scan(b) where ["linearGradient", "radialGradient", "pattern"].contains(tag(b, e)) {
                guard let id = e.attributes.first(where: { $0.0 == "id" })?.1, !id.isEmpty else { continue }
                if !referenced(Array(("#" + id).utf8), in: b, outside: e.start..<e.end) { drop.append(e.start..<e.end) }
            }
            if drop.isEmpty { break }
            b = cutting(drop, from: b)
        }
        return b
    }

    private static func referenced(_ needle: [UInt8], in b: [UInt8], outside skip: Range<Int>) -> Bool {
        guard needle.count <= b.count else { return false }
        let idChar = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.:".utf8)
        var i = 0
        while i <= b.count - needle.count {
            if b[i] == needle[0], !skip.contains(i), b[i..<i + needle.count].elementsEqual(needle),
               i + needle.count == b.count || !idChar.contains(b[i + needle.count]) { return true }
            i += 1
        }
        return false
    }

    private static func cutting(_ ranges: [Range<Int>], from bytes: [UInt8]) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(bytes.count)
        var at = 0
        for r in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) where r.lowerBound >= at {
            out += bytes[at..<r.lowerBound]
            at = r.upperBound
        }
        out += bytes[at...]
        return out
    }

    /// An element's tag name, without a namespace prefix.
    private static func tag(_ b: [UInt8], _ e: SVGStrokes.Element) -> String {
        var j = e.start + 1
        var name = [UInt8]()
        while j < e.end, !" \t\r\n/>".utf8.contains(b[j]) { name.append(b[j]); j += 1 }
        let s = String(decoding: name, as: UTF8.self)
        return s.split(separator: ":").last.map(String.init) ?? s
    }

    /// What a drawing app calls an element: its id, or its label.
    static func label(_ e: SVGStrokes.Element) -> String? {
        for key in ["inkscape:label", "data-name", "id"] {
            if let v = e.attributes.first(where: { $0.0 == key })?.1.trimmingCharacters(in: .whitespaces), !v.isEmpty { return v }
        }
        return nil
    }

    private static func colorName(_ c: RGBA) -> String {
        let hex = ICExport.hex(RGBA(r: c.r, g: c.g, b: c.b, a: 1)).uppercased()
        return c.a < 0.999 ? "\(hex) \(Int((c.a * 100).rounded()))%" : hex
    }

    private static func safe(_ s: String) -> String {
        let t = String(s.map { "/:\\".contains($0) ? "-" : $0 }).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "part" : String(t.prefix(60))
    }

    /// An element's text with its `d` attribute set to `d`.
    private static func withD(_ element: [UInt8], _ d: String) -> [UInt8] {
        let text = String(decoding: element, as: UTF8.self)
        let ns = text as NSString
        guard let m = dAttribute.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return element }
        return Array(ns.replacingCharacters(in: m.range, with: " d=\"\(d)\"").utf8)
    }
    private static let dAttribute = try! NSRegularExpression(pattern: #"\sd\s*=\s*(?:"[^"]*"|'[^']*')"#)

    // MARK: Separate shapes

    /// A path's separate shapes in its own order: each subpath with the holes inside it (a filled path), or each
    /// subpath (a stroke). A shape inside a hole is a shape of its own.
    static func shapes(_ path: CGPath, evenOdd: Bool, filled: Bool) -> [CGPath] {
        var subs: [CGMutablePath] = []
        var points: [[CGPoint]] = []
        path.applyWithBlock { e in
            let p = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint:
                subs.append(CGMutablePath()); points.append([p[0]])
                subs[subs.count - 1].move(to: p[0])
            case .addLineToPoint:
                guard !subs.isEmpty else { return }
                subs[subs.count - 1].addLine(to: p[0]); points[points.count - 1].append(p[0])
            case .addQuadCurveToPoint:
                guard !subs.isEmpty else { return }
                subs[subs.count - 1].addQuadCurve(to: p[1], control: p[0]); points[points.count - 1].append(p[1])
            case .addCurveToPoint:
                guard !subs.isEmpty else { return }
                subs[subs.count - 1].addCurve(to: p[2], control1: p[0], control2: p[1]); points[points.count - 1].append(p[2])
            case .closeSubpath:
                guard !subs.isEmpty else { return }
                subs[subs.count - 1].closeSubpath()
            @unknown default: break
            }
        }
        // A lone moveto draws nothing: it goes with the subpath before it.
        var kept: [(path: CGMutablePath, points: [CGPoint])] = []
        for (s, p) in zip(subs, points) {
            if p.count < 2, let last = kept.indices.last { kept[last].path.addPath(s); continue }
            kept.append((s, p))
        }
        guard kept.count > 1 else { return [path] }
        guard filled else { return kept.map(\.path) }
        let boxes = kept.map { $0.path.boundingBoxOfPath }
        func area(_ r: CGRect) -> CGFloat { r.width * r.height }
        // a inside b: its box inside b's, and most of its points inside b's outline.
        func inside(_ a: Int, _ b: Int) -> Bool {
            guard a != b, boxes[b].insetBy(dx: -0.01, dy: -0.01).contains(boxes[a]), area(boxes[b]) > area(boxes[a]) else { return false }
            let pts = kept[a].points
            let n = pts.filter { kept[b].path.contains($0, using: .winding) }.count
            return n * 2 > pts.count
        }
        var depth = [Int](repeating: 0, count: kept.count)
        var container = [Int](repeating: -1, count: kept.count)
        for a in kept.indices {
            for b in kept.indices where inside(a, b) {
                depth[a] += 1
                if container[a] < 0 || area(boxes[b]) < area(boxes[container[a]]) { container[a] = b }
            }
        }
        // Even depth: a shape; odd: a hole of the smallest shape around it.
        var groupOf = [Int](repeating: -1, count: kept.count)
        var groups: [[Int]] = []
        for a in kept.indices where depth[a] % 2 == 0 { groupOf[a] = groups.count; groups.append([a]) }
        for a in kept.indices where depth[a] % 2 == 1 {
            var c = container[a]
            while c >= 0, depth[c] % 2 == 1 { c = container[c] }
            if c >= 0, groupOf[c] >= 0 { groups[groupOf[c]].append(a) } else { groupOf[a] = groups.count; groups.append([a]) }
        }
        return groups.map { g in
            let out = CGMutablePath()
            for a in g.sorted() { out.addPath(kept[a].path) }
            return out
        }
    }
}

// MARK: - The document

extension SceneDocument {
    /// Replaces the SVG image layer `id` by its parts (`SVGSplit`), the first drawn at the bottom. Returns the parts'
    /// ids, bottom to top, and notes on what changes.
    mutating func splitLayer(_ id: UUID, by mode: SVGSplit.Mode) throws -> (ids: [UUID], notes: [String]) {
        guard let (gi, li) = indices(ofLayer: id) else { throw SVGSplit.Failure(message: "The layer no longer exists.") }
        let source = groups[gi].layers[li]
        guard SVGSplit.splittable(source) else { throw SVGSplit.Failure(message: "Only an SVG image layer can be split.") }
        // A rotated layer splits as it is drawn: the parts are cut from the rotated file and have no rotation.
        let base = LayerRotation.materialized(source)
        let (parts, cutNotes) = try SVGSplit.split(base.path, by: mode, stem: URL(fileURLWithPath: source.path).deletingPathExtension().lastPathComponent)
        var made: [LayerModel] = []
        // A layer following a file: each part follows its piece of the file (LinkedFiles.swift). A part split again doesn't.
        let following = source.link.flatMap { LinkedFiles.holds(source) && $0.part == nil ? $0 : nil }
        var notes = cutNotes
        if source.link?.part != nil { notes.append("The new layers don’t follow \(source.link!.fileName): only the parts of a split file do.") }
        for (n, p) in parts.enumerated() {
            var l = base
            l.id = UUID()
            l.name = p.name ?? "\(source.name) \(n + 1)"
            l.path = p.url.path
            l.rotation = nil
            l.flipped = nil
            l.stretch = nil
            l.link = following.map {
                LayerLink(file: $0.file, part: LinkedFiles.key(p, number: n), mode: mode, turn: source.rotation, flipped: source.flipped,
                          stamp: $0.stamp, content: LinkedFiles.stamp(ofFile: p.url.path),
                          stretch: source.stretch.map { [$0.width, $0.height] })
            }
            made.append(l)
        }
        groups[gi].layers.replaceSubrange(li...li, with: made)
        let ids = made.map(\.id)
        // Layers following the source: an edge highlight follows the parts; an intersection keeps its shape.
        var notes2 = notes
        for g in groups.indices {
            for k in groups[g].layers.indices {
                if var h = groups[g].layers[k].highlight, h.sources.contains(id) {
                    h.sources = h.sources.flatMap { $0 == id ? ids : [$0] }
                    groups[g].layers[k].highlight = h
                }
                if let x = groups[g].layers[k].intersection, x.sources.contains(id) {
                    groups[g].layers[k].intersection = nil
                    notes2.append("“\(groups[g].layers[k].name)” no longer follows “\(source.name)” and keeps its shape.")
                }
            }
        }
        return (ids, notes2)
    }
}

// MARK: - The app

extension Store {
    /// The selected layer when it alone is selected and is an SVG image layer.
    var splittableLayer: LayerModel? {
        guard !isMultiSelection, case .layer(let id)? = selection, let (gi, li) = document.indices(ofLayer: id) else { return nil }
        let l = document.groups[gi].layers[li]
        return SVGSplit.splittable(l) ? l : nil
    }

    var canSplit: Bool { splittableLayer != nil }

    /// Split into Layers: the selected SVG image layer becomes one layer per element, shape or color.
    func splitLayer(by mode: SVGSplit.Mode) {
        guard let l = splittableLayer else { NSSound.beep(); return }
        if SVGSplit.hasGradientFill(l) {
            let alert = NSAlert()
            alert.messageText = "Split “\(l.name)” into layers?"
            alert.informativeText = "The layer’s fill is a gradient. After the split, each layer’s gradient spans only that layer, so the colors change."
            alert.addButton(withTitle: "Split")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        var doc = document
        do {
            let (ids, notes) = try doc.splitLayer(l.id, by: mode)
            commitUndo()
            document = doc
            commitUndo()
            select(ids.reversed().map { .layer($0) }, primary: .layer(ids.last!))
            if !notes.isEmpty {
                let alert = NSAlert()
                alert.messageText = "“\(l.name)” is now \(ids.count) layers."
                alert.informativeText = notes.joined(separator: "\n\n")
                alert.runModal()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "“\(l.name)” can’t be split \(mode.title.lowercased())."
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}
