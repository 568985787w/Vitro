import Foundation

/// `vitro replace` (a layer's image, in every appearance or one), and `align`, `distribute`, `flip` and `rotate`, as the
/// inspector and the Arrange menu do them (AppearanceImage.swift, ArrangeEdits.swift).
extension CLI {
    // MARK: replace

    static func replace(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        guard let path = o.positional.dropFirst().first else { throw Failure.usage("replace with what? vitro replace X.icon new.svg --layer L") }
        guard o.values("layer").count < 2, o.values("group").count < 2 else { throw Failure.usage("one --layer at a time") }
        guard case .layer(let gi, let li) = try locate(group: o.value("group"), layer: o.value("layer"), in: doc) else { throw Failure.usage("which layer? --layer L") }
        let appearance: String? = switch o.value("appearance")?.lowercased() {
        case nil, "all": nil
        case "dark": "dark"
        case "mono", "tinted", "clear": "tinted"
        case "default", "light": throw Failure.usage("leave out --appearance to change the image everywhere; Dark and Mono can then show another (--appearance dark or mono)")
        case let a?: throw Failure.usage("--appearance is dark or mono (Clear and Tinted share Mono's image), not “\(a)”")
        }
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: " Edited", force: o.flag("force"))
        guard isFile(path) else { throw Failure(message: "\(path): no such file") }
        let file = file(path), was = doc.groups[gi].layers[li]
        if !inPlace, file.path.hasPrefix(out.path + "/") { throw Failure.usage("\(path) is inside the icon being replaced") }
        guard let size = Rasterizer.naturalSize(path: file.path), size.width > 0, size.height > 0 else { throw Failure(message: "\(file.lastPathComponent): not a picture Vitro can read") }
        guard was.kind == .image else { throw Failure(message: "“\(was.name)” is a \(was.kind.rawValue) layer; only image layers show a file") }

        var notes: [String] = []
        var shown = was.id
        if let a = appearance {
            let name = StyleVariants.title(a)
            // Already another layer's place there: replacing this one would show both.
            let own = was.variants?.specialized[a]?["hidden"] ?? was.baseValue("hidden")
            guard own != .bool(false) else {
                let other = "\(was.name) (\(name))"
                throw Failure(message: "“\(was.name)” is hidden in \(name)"
                              + (doc.groups[gi].layers.contains { $0.name == other } ? "; “\(other)” is shown there: replace its image (--layer \"\(other)\")" : ""))
            }
            guard let made = doc.replaceImage(of: was.id, in: a, with: file.path, icon: true) else { throw Failure(message: "“\(was.name)” could not take \(file.lastPathComponent)") }
            shown = made
            if made != was.id { notes.append("icon.json has one image for a layer, so \(name) shows a layer of its own, and “\(was.name)” is hidden there") }
            if was.variants?.specialized.keys.contains(where: { $0.hasSuffix("/" + a) && was.variants?.specialized[$0]?["hidden"] != nil }) == true {
                notes.append("“\(was.name)” has its own visibility for one platform in \(name); check it with vitro set --list")
            }
        } else {
            if let link = was.link { notes.append("“\(was.name)” no longer follows \(link.title) (vitro link makes it follow a file)") }
            doc.groups[gi].layers[li].path = file.path
            doc.groups[gi].layers[li].link = nil
            doc.groups[gi].layers[li].width = size.width
            doc.groups[gi].layers[li].height = size.height
        }
        if abs(size.width - was.width) > 0.5 || abs(size.height - was.height) > 0.5 {
            notes.append(String(format: "the new image is %g × %g, the old one %g × %g: at the same scale it is drawn at another size (vitro set … scale=)", size.width, size.height, was.width, was.height))
        }
        doc.settleFollowers()
        try finish(doc, o, out, inPlace, "\(file.lastPathComponent) is shown by", [.layer(shown)], notes, r)
    }

    // MARK: align, distribute

    static func align(_ o: inout Options, _ r: Report) throws {
        let edges = try o.positional.dropFirst().map { w -> AlignEdge in
            switch w.lowercased() {
            case "left": .left
            case "center", "centre": .center
            case "right": .right
            case "top": .top
            case "middle": .middle
            case "bottom": .bottom
            default: throw Failure.usage("“\(w)”: align left, center or right, and top, middle or bottom")
            }
        }
        guard !edges.isEmpty else { throw Failure.usage("align how? left, center or right, and top, middle or bottom (one of each at most)") }
        guard edges.filter(\.horizontal).count < 2, edges.filter({ !$0.horizontal }).count < 2 else {
            throw Failure.usage("one of left, center and right, and one of top, middle and bottom (center middle: both ways)")
        }
        let to = o.value("to")?.lowercased(), together = o.flag("together")
        guard [nil, "canvas"].contains(to) else { throw Failure.usage("--to canvas, or leave it out: several layers then align to each other") }
        try arrange(o, r, "align") { doc, ids, notes in
            let shown = ids.filter { doc.isShown($0) || !o.values("layer").isEmpty }
            notes += doc.unshown(ids, but: shown, together)
            guard !shown.isEmpty else { throw Failure(message: "nothing there is shown in Default: name the layers with --layer") }
            let canvas = CGRect(origin: .zero, size: doc.canvas)
            for e in edges {
                let box = shown.count == 1 || together || to == "canvas" ? canvas : doc.drawnBox(shown)
                if together {   // measured by what is shown, moved with the layers of other appearances
                    var moved = doc
                    moved.align(shown, e, to: box, together: true)
                    let a = doc.drawnBox(shown), b = moved.drawnBox(shown)
                    for id in ids { doc.shift(id, by: CGSize(width: b.midX - a.midX, height: b.midY - a.midY)) }
                } else {
                    doc.align(shown, e, to: box)
                }
            }
        }
    }

    static func distribute(_ o: inout Options, _ r: Report) throws {
        let by = o.value("by")?.lowercased() ?? "space"
        guard ["space", "centers", "centres"].contains(by) else { throw Failure.usage("--by is space (even gaps) or centers (even steps), not “\(by)”") }
        let how: Distribution
        switch o.positional.dropFirst().first?.lowercased() {
        case "horizontal": how = by == "space" ? .horizontalSpace : .horizontalCenters
        case "vertical": how = by == "space" ? .verticalSpace : .verticalCenters
        default: throw Failure.usage("distribute which way? vitro distribute X.icon horizontal (or vertical) --group G")
        }
        try arrange(o, r, "distribute") { doc, ids, notes in
            let shown = ids.filter { doc.isShown($0) || !o.values("layer").isEmpty }
            notes += doc.unshown(ids, but: shown, false)
            guard shown.count >= 3 else { throw Failure(message: "distribute needs three or more layers; the first and the last stay") }
            doc.distribute(shown, how)
        }
    }

    // MARK: flip, rotate

    static func flip(_ o: inout Options, _ r: Report) throws {
        let horizontal: Bool
        switch o.positional.dropFirst().first?.lowercased() {
        case "horizontal": horizontal = true
        case "vertical": horizontal = false
        default: throw Failure.usage("flip which way? vitro flip X.icon horizontal (left to right) or vertical --layer L")
        }
        let together = o.flag("together") || o.values("layer").isEmpty
        try arrange(o, r, "flip") { doc, ids, _ in
            doc.flip(ids, horizontal: horizontal, about: together ? doc.middle(ids) : nil)
        }
    }

    static func rotate(_ o: inout Options, _ r: Report) throws {
        let given = o.positional.dropFirst().first, to = try o.number("to")
        guard (given == nil) != (to == nil) else { throw Failure.usage("rotate by how much? vitro rotate X.icon 15 --layer L (degrees, clockwise), or --to 0 for an angle of its own") }
        let by = try given.map { s -> Double in
            guard let d = Double(s), d.isFinite else { throw Failure.usage("“\(s)” is not an angle in degrees") }
            return d
        }
        guard to?.isFinite != false else { throw Failure.usage("--to takes an angle in degrees") }
        let layers = o.values("layer"), together = o.flag("together") || layers.isEmpty
        guard to == nil || !together else { throw Failure.usage("--to gives each layer its angle: it takes --layer, without --together") }
        try arrange(o, r, "rotate") { doc, ids, _ in
            if let by {
                doc.rotate(ids, by: by, about: together ? doc.middle(ids) : nil)
            } else {
                for id in ids { if let (g, l) = doc.indices(ofLayer: id) { doc.rotate([id], by: to! - (doc.groups[g].layers[l].rotation ?? 0)) } }
            }
        }
    }

    // MARK: Shared

    /// Runs `edit` on the layers --layer and --group name (a group: its layers that can move), and writes what changed.
    private static func arrange(_ o: Options, _ r: Report, _ verb: String, _ edit: (inout SceneDocument, [UUID], inout [String]) throws -> Void) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        let before = doc
        let (groups, layers) = try items(o, in: doc, verb)
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: " Edited", force: o.flag("force"))
        func layer(_ id: UUID, _ d: SceneDocument) -> LayerModel { let (g, l) = d.indices(ofLayer: id)!; return d.groups[g].layers[l] }
        if let l = layers.map({ layer($0, doc) }).first(where: \.followsOthers) {
            throw Failure(message: "“\(l.name)” follows the icon's edge or other layers: it can't be placed by hand")
        }
        let ids = layers + groups.flatMap { doc.groups[doc.groupIndex($0)!].layers }.filter { !$0.followsOthers }.map(\.id)
        guard !ids.isEmpty else { throw Failure(message: "there is no layer to \(verb) there") }
        var notes: [String] = []
        try edit(&doc, ids, &notes)

        var changes: [[String: Any]] = []
        func round2(_ v: Double) -> Double { let n = (v * 100).rounded() / 100; return n == 0 ? 0 : n }
        func place(_ d: SceneDocument, _ id: UUID) -> [String: Any] {
            let l = layer(id, d), f = d.drawnBox([id])
            return ["center": [round2(f.midX), round2(f.midY)], "size": [round2(f.width), round2(f.height)],
                    "rotation": round2(LayerRotation.normalized(l.rotation ?? 0)), "flipped": l.flipped == true]
        }
        func words(_ p: [String: Any]) -> String {
            let c = p["center"] as! [Double], a = p["rotation"] as! Double
            return String(format: "center %g, %g", c[0], c[1]) + (a != 0 ? String(format: ", %g°", a) : "") + (p["flipped"] as! Bool ? ", flipped" : "")
        }
        var lines: [String] = []
        for id in doc.frontToBack(ids) {
            let a = layer(id, before), b = layer(id, doc)
            let moved = abs(a.x - b.x) > 1e-6 || abs(a.y - b.y) > 1e-6
            guard moved || a.rotation != b.rotation || a.flipped != b.flipped else { continue }
            let (g, l) = doc.indices(ofLayer: id)!
            if moved {   // every appearance without a place of its own follows the base
                if case .position(let x, let y, let s)? = b.variants?.base["position"] {
                    doc.groups[g].layers[l].variants!.base["position"] = .position(x + b.x - a.x, y + b.y - a.y, s)
                }
                let own = (a.variants?.overrides("position") ?? []).map { StyleVariants.title($0.variant) }
                if !own.isEmpty { notes.append("“\(a.name)” keeps its own position in \(own.joined(separator: ", ")) (vitro set … position= with --appearance or --platform)") }
            }
            let title = Target.layer(g, l).title(doc), was = place(before, id), now = place(doc, id)
            lines.append("\(title): \(words(was)) → \(words(now))")
            changes.append(["target": title, "before": was, "after": now])
        }
        doc.showCurrent()
        doc.settleFollowers()
        for l in lines { r.say(l) }
        for n in notes { r.say("note: " + n) }
        r.json["changes"] = changes
        r.json["notes"] = notes
        r.json["path"] = NSNull()
        guard !changes.isEmpty else { r.say("nothing to change: already there"); return }
        if o.flag("dry-run") { r.say("dry run: nothing written"); return }
        try writeEdited(doc, out, inPlace: inPlace, force: o.flag("force"), r)
    }
}

private extension SceneDocument {
    func isShown(_ id: UUID) -> Bool { indices(ofLayer: id).map { groups[$0.group].layers[$0.layer].visible } ?? false }

    /// The center of what the layers draw together, by those shown in Default when any is.
    func middle(_ ids: [UUID]) -> CGPoint {
        let shown = ids.filter(isShown)
        let b = drawnBox(shown.isEmpty ? ids : shown)
        return CGPoint(x: b.midX, y: b.midY)
    }

    /// What is said of a group's layers that only other appearances show.
    func unshown(_ ids: [UUID], but shown: [UUID], _ together: Bool) -> [String] {
        guard !together else { return [] }
        return ids.filter { !shown.contains($0) }.compactMap(indices(ofLayer:)).map { "“\(groups[$0.group].layers[$0.layer].name)” is hidden in Default and stays where it is (name it with --layer)" }
    }
}
