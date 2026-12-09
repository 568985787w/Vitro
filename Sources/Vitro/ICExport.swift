import AppKit

// Export for Icon Composer: one SVG per "chain" of layers, ready to drop into one Icon Composer group.
//
// Icon Composer draws a rim around every layer, so strokes that join (or crossings the user merged) go into one SVG
// and read as one stroke. At crossings Vitro shows with a cut (Edge, Overlap + Edge), the lower chain is exported as
// a filled outline with the gap cut out, so Icon Composer's own rims show the crossing. What Icon Composer cannot
// do is listed in the notes: a chain crossing itself, and Overlap (the upper chain has to go into a group above).

enum ICExport {
    struct File {
        let name: String
        let svg: String
    }

    static func files(for document: SceneDocument) -> (files: [File], notes: [String]) {
        var document = document
        document.rightToLeft = nil   // the artwork as it is: Icon Composer mirrors the layers set to mirror itself
        var files: [File] = []
        var notes: [String] = []
        let finder = CrossingFinder()
        var groupNumber = 0
        for g in document.groups where g.visible {
            groupNumber += 1
            let layers = g.layers.filter { $0.visible && $0.glass }
            var outlines: [UUID: LayerOutline] = [:]
            // Images (an SVG's outline is only its area, without its colours) are left for Icon Composer as they are.
            for l in layers where l.kind != .image { if let o = Outlines.outline(l, in: g, document: document) { outlines[l.id] = o } }
            let skipped = layers.filter { outlines[$0.id] == nil }.map(\.name) + g.layers.filter { $0.visible && !$0.glass }.map(\.name)
            if !skipped.isEmpty { notes.append("\(g.name): not exported (images or layers without glass): \(skipped.joined(separator: ", "))") }
            let members = layers.filter { outlines[$0.id] != nil }
            guard !members.isEmpty else { continue }

            // Chains: layers that join, or cross at a merged crossing, stay together.
            var parent = Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0.id) })
            func root(_ id: UUID) -> UUID { var r = id; while parent[r]! != r { r = parent[r]! }; return r }
            func unite(_ a: UUID, _ b: UUID) { let ra = root(a), rb = root(b); if ra != rb { parent[rb] = ra } }
            let style = g.crossings
            let found = style.fuses ? finder.find(g, document: document) : CrossingFinder.Result(crossings: [], joins: [], outlines: [:])
            if style == .merge {
                for m in members.dropFirst() { unite(members[0].id, m.id) }
            } else if style.fuses {
                for (a, b) in found.joins where parent[a] != nil && parent[b] != nil { unite(a, b) }
                for c in found.crossings where c.state == .merged && parent[c.lower] != nil && parent[c.upper] != nil { unite(c.lower, c.upper) }
            }

            // Cuts at crossings between chains.
            var cuts: [UUID: CGPath] = [:]   // chain root → area to remove
            let names = Dictionary(uniqueKeysWithValues: g.layers.map { ($0.id, $0.name) })
            if style.marksCrossings {
                for c in found.crossings where c.state != .merged {
                    guard parent[c.over] != nil, parent[c.under] != nil, let over = outlines[c.over] else { continue }
                    let under = root(c.under)
                    if under == root(c.over) {
                        notes.append("\(g.name): \(names[c.under]!) and \(names[c.over]!) join and also cross; Icon Composer cannot show this crossing")
                        continue
                    }
                    if style.splitsGroup {
                        notes.append("\(g.name): for Overlap, put \(names[c.over]!) into a group above the others in Icon Composer")
                    }
                    if style.cuts {
                        let gap = g.gap
                        let reach = Outlines.grown(c.region, by: gap + 0.5 * c.size + 2)
                        let knock = Outlines.grown(over.path.intersection(Outlines.grown(reach, by: gap + 1)), by: gap).intersection(reach)
                        cuts[under] = cuts[under].map { $0.union(knock) } ?? knock
                    }
                }
            }

            // One SVG per chain, bottom to top (a chain sits at its lowest layer).
            var seen = Set<UUID>()
            var chainNumber = 0
            for m in members {
                let r = root(m.id)
                guard seen.insert(r).inserted else { continue }
                chainNumber += 1
                let chain = members.filter { root($0.id) == r }
                var body = ""
                if let cut = cuts[r] {
                    let area = chain.dropFirst().reduce(outlines[chain[0].id]!.path) { $0.union(outlines[$1.id]!.path) }.subtracting(cut)
                    body = "  <path d=\"\(PathData.string(area))\" fill=\"\(hex(color(of: chain[0])))\"\(opacity(chain[0]))/>\n"
                } else {
                    for l in chain { body += element(l, in: g, document: document, outline: outlines[l.id]!) }
                }
                let svg = """
                <?xml version="1.0" encoding="UTF-8"?>
                <!-- Exported by Vitro for Icon Composer -->
                <svg viewBox="0 0 \(num(document.canvasWidth)) \(num(document.canvasHeight))" xmlns="http://www.w3.org/2000/svg">
                \(body)</svg>

                """
                let label = chain.count == 1 ? chain[0].name : "\(chain[0].name) +\(chain.count - 1)"
                files.append(File(name: String(format: "%02d-%02d %@ - %@.svg", groupNumber, chainNumber, safe(g.name), safe(label)), svg: svg))
            }
        }
        return (files, notes)
    }

    /// Writes the files and a notes file into `folder`.
    static func write(_ document: SceneDocument, to folder: URL) throws -> Int {
        let (files, notes) = files(for: document)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for f in files { try f.svg.write(to: folder.appendingPathComponent(f.name), atomically: true, encoding: .utf8) }
        var text = """
        Exported by Vitro for Icon Composer.
        Each SVG is one layer. Files starting with the same first number belong in one Icon Composer group;
        add them in order, the first at the bottom.

        """
        text += notes.isEmpty ? "Nothing needs fixing by hand.\n" : "Needs a hand:\n" + Set(notes).sorted().map { "- " + $0 }.joined(separator: "\n") + "\n"
        try text.write(to: folder.appendingPathComponent("Notes.txt"), atomically: true, encoding: .utf8)
        return files.count
    }

    // MARK: Elements

    private static func element(_ l: LayerModel, in g: GroupModel, document: SceneDocument, outline: LayerOutline) -> String {
        let c = hex(color(of: l))
        guard l.kind == .vector, let art = l.vector, l.fill.kind == .automatic || l.fill.kind == .solid else {
            return "  <path d=\"\(PathData.string(outline.path))\" fill=\"\(c)\"\(opacity(l))/>\n"
        }
        let f = document.frame(of: l, in: g)
        let (local, width) = art.fitted(to: f.size)
        var t = CGAffineTransform(translationX: f.minX, y: f.minY)
        let path = local.copy(using: &t) ?? local
        let solid = l.fill.kind == .solid ? hex(l.fill.color) : nil
        return "  <path d=\"\(PathData.string(path))\" \(paint(art, strokeWidth: width, solid: solid))\(opacity(l))/>\n"
    }

    /// SVG fill and stroke attributes for vector art; `solid` replaces both colours.
    static func paint(_ art: VectorArt, strokeWidth width: Double, solid: String?) -> String {
        var attrs = "fill=\"\(art.fill.map { solid ?? hex($0) } ?? "none")\""
        if art.evenOdd { attrs += " fill-rule=\"evenodd\"" }
        if let stroke = art.stroke, width > 0 {
            attrs += " stroke=\"\(solid ?? hex(stroke))\" stroke-width=\"\(num(width))\""
            attrs += " stroke-linecap=\"\(["butt", "round", "square"][min(art.lineCap, 2)])\""
            attrs += " stroke-linejoin=\"\(["miter", "round", "bevel"][min(art.lineJoin, 2)])\""
            if art.lineJoin == 0 { attrs += " stroke-miterlimit=\"\(num(art.miterLimit))\"" }
        }
        return attrs
    }

    private static func color(of l: LayerModel) -> RGBA {
        switch l.fill.kind {
        case .solid, .gradient: return l.fill.color
        default: return l.vector?.stroke ?? l.vector?.fill ?? .white
        }
    }

    private static func opacity(_ l: LayerModel) -> String { l.opacity < 1 ? " opacity=\"\(num(l.opacity))\"" : "" }

    static func hex(_ c: RGBA) -> String {
        func b(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", b(c.r), b(c.g), b(c.b))
    }

    static func num(_ v: Double) -> String {
        let r = (v * 1000).rounded() / 1000
        return r == r.rounded() ? String(Int(r)) : String(r)
    }

    private static func safe(_ s: String) -> String {
        String(s.map { "/:\\".contains($0) ? "-" : $0 })
    }
}
