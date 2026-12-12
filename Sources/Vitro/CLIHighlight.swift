import Foundation

/// `vitro highlight` and `vitro intersect`: layers that follow others, as Insert ▸ Edge Highlight and New Layer from
/// Intersection make them (EdgeHighlight.swift, Intersection.swift).
extension CLI {
    static func highlight(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        let all = o.values("group").isEmpty && o.values("layer").isEmpty
        let (groups, layers) = all ? ([], []) : try items(o, in: doc, "highlight")
        let name = try o.value("name").map { try checked($0, "--name") }
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: " Edited", force: o.flag("force"))
        if let id = layers.first(where: { !doc.canHighlight($0) }) {
            let (g, l) = doc.indices(ofLayer: id)!
            throw Failure(message: "“\(doc.groups[g].layers[l].name)” " + (doc.groups[g].layers[l].highlight != nil ? "is an edge highlight itself" : "has no outline to follow"))
        }
        let sources = layers.isEmpty ? doc.highlightable(in: all ? nil : groups) : doc.frontToBack(layers).reversed()
        guard !sources.isEmpty, let made = doc.addEdgeHighlight(sources, each: o.flag("each"), name: name ?? "Edge Highlight"), let gi = doc.groupIndex(made) else {
            throw Failure(message: "no layer there is shown and has an outline to follow")
        }
        var notes = ["follows " + sources.reversed().map { address($0, doc) }.joined(separator: ", ")]
        if o.flag("only-edge") {
            let ids = Set(doc.groups[gi].layers.flatMap { doc.highlightSourceGroups($0.id) })
            for g in doc.groups.indices where ids.contains(doc.groups[g].id) {
                doc.groups[g].specular = .off
                if var v = doc.groups[g].variants {   // in every appearance
                    v.base["specular"] = .specular(.off)
                    for k in v.specialized.keys { v.specialized[k]!["specular"] = nil }
                    v.specialized = v.specialized.filter { !$0.value.isEmpty }
                    doc.groups[g].variants = v
                }
                notes.append("the specular highlight of “\(doc.groups[g].name)” is off")
            }
            doc.showCurrent()
        }
        doc.settleFollowers()
        try finish(doc, o, out, inPlace, "added", [.group(made)], notes, r)
    }

    static func intersect(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        let (groups, layers) = try items(o, in: doc, "intersect")
        guard groups.isEmpty, layers.count == 2 else { throw Failure.usage("intersect takes two layers: --layer A --layer B") }
        let name = try o.value("name").map { try checked($0, "--name") }
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: " Edited", force: o.flag("force"))
        let names = layers.map { id in doc.indices(ofLayer: id).map { doc.groups[$0.group].layers[$0.layer] }! }
        if let h = names.first(where: { $0.highlight != nil }) { throw Failure(message: "“\(h.name)” is an edge highlight; it has no area to intersect") }
        guard let made = doc.addIntersection(layers[0], layers[1]), let (gi, li) = doc.indices(ofLayer: made) else {
            throw Failure(message: "“\(names[0].name)” and “\(names[1].name)” don't overlap")
        }
        if let name { doc.groups[gi].layers[li].name = name }
        doc.settleFollowers()
        try finish(doc, o, out, inPlace, "added", [.layer(made)], ["follows " + layers.map { address($0, doc) }.joined(separator: " and ")], r)
    }
}
