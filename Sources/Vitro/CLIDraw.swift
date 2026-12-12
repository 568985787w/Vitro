import AppKit

/// `vitro draw`, `combine` and `outline`: Insert's shapes, text, concentric ring and blueprint grid, Arrange ▸ Combine
/// Shapes and Convert to Shape; and what such a layer has of its own as KEY=VALUE, for `vitro set` too.
extension CLI {
    // MARK: draw

    static let drawKinds = ShapeSpec.Kind.allCases.map(\.rawValue) + ["text", "ring", "grid"]

    static func draw(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        let kinds = drawKinds.joined(separator: ", ")
        guard o.positional.count > 1 else { throw Failure.usage("draw what? \(kinds)") }
        let kind = o.positional[1].lowercased()
        let name = try o.value("name").map { try checked($0, "--name") }
        var edits = try keyValues(o.positional.dropFirst(2))
        if edits.contains(where: { $0.key == "name" }) { throw Failure.usage("--name names the layer") }
        if edits.contains(where: { ["shape", "follows"].contains($0.key) }) { throw Failure.usage("shape= and follows= are for vitro set") }

        var layer: LayerModel
        switch kind {
        case "text": layer = doc.newText()
        case "ring": layer = doc.newRing(circle: watchOnly(doc))
        case "grid": layer = doc.newGrid(circle: watchOnly(doc))
        default:
            guard let k = ShapeSpec.Kind(rawValue: kind) else { throw Failure.usage("“\(o.positional[1])”: vitro draws \(kinds) (any other artwork: vitro add FILE)") }
            layer = doc.newShape(k)
            if !edits.contains(where: { $0.key == "size" }) { edits.append(("size", "420")) }   // (its regular form for the sides given)
        }
        if let name { layer.name = name }
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: " Edited", force: o.flag("force"))
        var notes: [String] = []
        try insert([layer], o, &doc, &notes)
        let (gi, li) = doc.indices(ofLayer: layer.id)!
        try checkKeys(edits.map(\.key), edits, .layer(gi, li), doc)
        notes += try edit(&doc, .layer(gi, li), edits, unset: [], "").notes
        doc.settleFollowers()
        try finish(doc, o, out, inPlace, "added", [.layer(layer.id)], notes, r)
    }

    /// Only for the watch: what follows the icon's edge follows its circle.
    private static func watchOnly(_ doc: SceneDocument) -> Bool { IconFile.squares(of: doc) == nil && IconFile.platforms(of: doc).contains(.watch) }

    // MARK: combine, outline

    static func combine(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        let names = PathOperation.allCases.map(\.rawValue).joined(separator: ", ")
        guard o.positional.count > 1 else { throw Failure.usage("combine how? \(names)") }
        guard let op = PathOperation(rawValue: o.positional[1].lowercased()) else { throw Failure.usage("“\(o.positional[1])”: combine is \(names)") }
        var (groups, layers) = try items(o, in: doc, "combine")
        if !groups.isEmpty {   // a group: all its layers
            guard groups.count == 1 else { throw Failure.usage("combine one group's layers at a time") }
            layers = doc.groups[doc.groupIndex(groups[0])!].layers.map(\.id)
            groups = []
        }
        guard layers.count >= 2 else { throw Failure.usage("combine needs two or more layers of one group: repeat --layer") }
        guard op != .divide || o.value("name") == nil else { throw Failure.usage("divide makes several layers, named after the ones they come from: leave out --name") }
        let name = try o.value("name").map { try checked($0, "--name") }
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: " Edited", force: o.flag("force"))
        let combined = doc.frontToBack(layers).map { title(.layer($0), doc) }
        let gone = Set(layers)
        var notes = doc.groups.filter { $0.overrides.contains { gone.contains($0.a) || gone.contains($0.b) } }.map { "crossings set by hand in “\($0.name)” with a combined layer no longer apply" }
        let made: (ids: [UUID], notes: [String])
        do { made = try doc.combineLayers(layers, op) } catch { throw Failure(message: error.localizedDescription) }
        notes += made.notes
        if let name, let (gi, li) = doc.indices(ofLayer: made.ids[0]) { doc.groups[gi].layers[li].name = name }
        doc.settleFollowers()
        r.say("\(op.title.lowercased()): \(combined.joined(separator: ", "))")
        r.json["combined"] = combined
        try finish(doc, o, out, inPlace, "made", made.ids.reversed().map { .layer($0) }, notes, r)
    }

    static func outline(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        var (groups, layers) = try items(o, in: doc, "outline")
        func model(_ id: UUID) -> LayerModel { doc.indices(ofLayer: id).map { doc.groups[$0.group].layers[$0.layer] }! }
        if let l = layers.map(model).first(where: { $0.kind != .text }) { throw Failure(message: "“\(l.name)” is a \(l.kind.rawValue) layer; only text is turned into outlines") }
        if !groups.isEmpty {
            layers = groups.flatMap { doc.groups[doc.groupIndex($0)!].layers }.filter { $0.kind == .text }.map(\.id)
            groups = []
            guard !layers.isEmpty else { throw Failure(message: "there is no text layer there") }
        }
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: " Edited", force: o.flag("force"))
        var notes = ["the text can't be edited as text any more"]
        for l in layers.map(model) {
            if l.typeFontMissing { notes.append("“\(l.typeFamily)” isn't installed on this Mac: “\(l.name)” has SF Pro's outlines") }
            guard doc.convertTextToShape(l.id) else { throw Failure(message: "“\(l.name)” draws nothing") }
        }
        doc.settleFollowers()
        try finish(doc, o, out, inPlace, "outlined", doc.frontToBack(layers).map { .layer($0) }, notes, r)
    }

    // MARK: A layer's own values

    /// Every key `contentKeys` gives; none is per appearance.
    static let allContentKeys: Set<String> = ["shape", "size", "corner", "continuous", "sides", "points", "inner", "exponent", "text", "font", "weight", "font-size", "italic",
                                              "underline", "strikethrough", "tracking", "line-height", "align", "edge", "corners", "distance", "thickness", "min-corner", "line-width"]

    /// What a layer's kind has of its own, in the order it is set: what decides about the others first.
    nonisolated static func contentKeys(_ l: LayerModel) -> [String] {
        switch l.kind {
        case .shape:
            let own: [String] = switch l.shapeKind {
            case .rectangle: ["corner", "continuous"]
            case .ellipse: []
            case .polygon: ["sides", "corner"]
            case .star: ["points", "inner", "corner"]
            case .superellipse: ["exponent"]
            }
            return ["shape"] + own + ["size"]
        case .text: return ["text", "font", "weight", "font-size", "italic", "underline", "strikethrough", "tracking", "line-height", "align"]
        case .ring: return ["edge"] + ((l.ring ?? RingSpec()).outline == .circle ? [] : ["corners", "min-corner"]) + ["distance", "thickness"]
        case .grid: return ["edge", "line-width"]
        case .vector: return l.followsOthers ? [] : ["size"]
        case .image: return []
        }
    }

    private static let edges: [(String, RingSpec.Outline)] = [("rounded-square", .roundedSquare), ("circle", .circle)]
    private static let ringCorners: [(String, RingSpec.Corners)] = [("concentric", .concentric), ("equal-gap", .equalGap)]

    private static func pick<T>(_ key: String, _ raw: String, _ from: [(String, T)]) throws -> T {
        guard let hit = from.first(where: { $0.0.lowercased() == raw.lowercased() }) else { throw Failure.usage("\(key) is \(from.map(\.0).joined(separator: ", ")), not “\(raw)”") }
        return hit.1
    }

    static func setContent(_ key: String, _ raw: String, _ l: inout LayerModel) throws {
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        func whole(_ range: ClosedRange<Int>) throws -> Double {
            guard let n = Int(s), range.contains(n) else { throw Failure.usage("\(key) is a whole number, \(range.lowerBound)…\(range.upperBound), not “\(raw)”") }
            return Double(n)
        }
        switch key {
        case "shape": l.shapeKind = try pick(key, s, ShapeSpec.Kind.allCases.map { ($0.rawValue, $0) })
        case "size":
            let p = try s.split(whereSeparator: { $0 == "x" || $0 == "×" }).map { try number(key, $0.trimmingCharacters(in: .whitespaces), 1...12288) }
            guard (1...2).contains(p.count), s.filter({ $0 == "x" || $0 == "×" }).count == p.count - 1 else { throw Failure.usage("size is WIDTHxHEIGHT in points, or one number, not “\(raw)”") }
            if p.count == 2 {
                (l.width, l.height) = (p[0], p[1])
            } else if l.kind == .shape {
                let size = Shapes.regularSize(l.shape ?? ShapeSpec(), p[0])
                (l.width, l.height) = (size.width, size.height)
            } else {   // a vector layer keeps its proportions
                let k = p[0] / max(l.width, l.height, 1e-6)
                (l.width, l.height) = (l.width * k, l.height * k)
            }
        case "corner": l.radius = try number(key, s, 0...6000)
        case "continuous": l.shapeContinuous = try onOff(key, s)
        case "sides", "points": l.shapeSides = try whole(ShapeSpec.sideRange)
        case "inner": l.shapeInner = try number(key, s, ShapeSpec.innerRange)
        case "exponent": l.shapeExponent = try number(key, s, ShapeSpec.exponentRange)

        case "text":
            guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.usage("text= needs a text") }
            l.text = unescaped(raw)
        case "font":
            let all = TypeStyle.systemFamilies.map(\.name) + TextFonts.families
            guard let family = all.first(where: { $0.lowercased() == s }) else {
                let near = all.filter { $0.lowercased().contains(s) }.prefix(8)
                throw Failure(message: "no font “\(raw)” on this Mac" + (near.isEmpty ? " (SF Pro, SF Pro Rounded, New York and SF Mono always are)" : "; there are: \(near.joined(separator: ", "))"))
            }
            if (l.typeFamily.isEmpty ? "SF Pro" : l.typeFamily) != family { l.typeFamily = family }
        case "weight":
            if systemType(l) {
                l.fontWeight = try pick(key, s, LayerModel.weights.enumerated().map { ($0.element.name.lowercased(), $0.offset) })
            } else {
                l.typeFace = try pick("\(l.typeFamily)'s weight", s, TextFonts.faces(l.typeFamily).map { ($0, $0) })
            }
        case "font-size": l.fontSize = try number(key, s, 4...2000)
        case "italic": l.typeItalic = try onOff(key, s)
        case "underline": l.typeUnderline = try onOff(key, s)
        case "strikethrough": l.typeStrikethrough = try onOff(key, s)
        case "tracking": l.typeTracking = try number(key, s, -0.5...1)
        case "line-height": l.typeLineHeight = try number(key, s, 0.5...3)
        case "align": l.typeAlignment = try pick(key, s, TextAlign.allCases.map { ($0.rawValue, $0) })

        case "edge":
            let edge = try pick(key, s, edges)
            if l.kind == .ring { var v = l.ring ?? RingSpec(); v.outline = edge; l.ring = v }
            else { var v = l.grid ?? BlueprintGridSpec(); v.outline = edge; l.grid = v }
            (l.width, l.height) = (l.contentSize.width, l.contentSize.height)
        case "corners", "distance", "thickness", "min-corner":
            var v = l.ring ?? RingSpec()
            switch key {
            case "corners": v.corners = try pick(key, s, ringCorners)
            case "distance": v.distance = try number(key, s, -300...500)
            case "thickness": v.thickness = try number(key, s, 1...500)
            default:
                let n = s == "off" ? 0 : try number(key, s, 0...512)
                v.minCorner = n > 0 ? n : nil
            }
            l.ring = v
        case "line-width":
            var v = l.grid ?? BlueprintGridSpec()
            v.lineWidth = try number(key, s, 0.5...100)
            l.grid = v
        default: throw Failure.usage("can't set “\(key)”")
        }
    }

    /// A value as `setContent` reads it.
    static func contentText(_ key: String, _ l: LayerModel) -> String {
        func on(_ b: Bool) -> String { b ? "on" : "off" }
        let ring = l.ring ?? RingSpec(), grid = l.grid ?? BlueprintGridSpec()
        switch key {
        case "shape": return l.shapeKind.rawValue
        case "size": return "\(num(l.width))x\(num(l.height))"
        case "corner": return num(l.radius)
        case "continuous": return on(l.shapeContinuous)
        case "sides", "points": return num(Double((l.shape ?? ShapeSpec()).sideCount))
        case "inner": return num(l.shapeInner)
        case "exponent": return num(l.shapeExponent)
        case "text": return escaped(l.text)
        case "font": return l.typeFamily.isEmpty ? "SF Pro" : l.typeFamily
        case "weight": return systemType(l) ? LayerModel.weights[min(max(l.fontWeight, 0), LayerModel.weights.count - 1)].name.lowercased() : l.typeFace.isEmpty ? TextFonts.defaultFace(l.typeFamily) : l.typeFace
        case "font-size": return num(l.fontSize)
        case "italic": return on(l.typeItalic)
        case "underline": return on(l.typeUnderline)
        case "strikethrough": return on(l.typeStrikethrough)
        case "tracking": return num(l.typeTracking)
        case "line-height": return num(l.typeLineHeight)
        case "align": return l.typeAlignment.rawValue
        case "edge": let e = l.kind == .ring ? ring.outline : grid.outline; return edges.first { $0.1 == e }!.0
        case "corners": return ringCorners.first { $0.1 == ring.corners }!.0
        case "distance": return num(ring.distance)
        case "thickness": return num(ring.thickness)
        case "min-corner": return ring.minCorner.map(num) ?? "off"
        case "line-width": return num(grid.lineWidth)
        default: return ""
        }
    }

    /// Drawn in one of the system font's designs (also when its own font is missing here): weights, not faces.
    private static func systemType(_ l: LayerModel) -> Bool { TypeStyle.systemDesign(l.typeFamily) != nil || l.typeFontMissing }

    /// A text on one line: \n between its lines, \\ for a backslash.
    private static func escaped(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\\n")
    }

    private static func unescaped(_ s: String) -> String {
        var out = "", slash = false
        for c in s {
            if slash { out += c == "n" ? "\n" : c == "\\" ? "\\" : "\\" + String(c); slash = false }
            else if c == "\\" { slash = true }
            else { out.append(c) }
        }
        return slash ? out + "\\" : out
    }
}
