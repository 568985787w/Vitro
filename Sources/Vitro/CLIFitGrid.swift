import Foundation

/// `vitro fit-grid`: Arrange ▸ Fit to Grid (GridFit.swift). What the app keeps in its preferences (how a circle is met, a
/// ring's edge) are options here, so that a command does the same on every Mac.
extension CLI {
    private static let gridTargets: [(name: String, target: GridTarget)] = GridTarget.allCases.map {
        ($0 == .canvas ? "canvas" : "\($0.isCircle ? "circle" : "square"):\(Int($0.size))", $0)
    }

    static func fitGrid(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        let names = gridTargets.map(\.name).joined(separator: ", ")
        guard o.positional.count > 1 else { throw Failure.usage("fit to what? \(names)") }
        guard let target = gridTargets.first(where: { $0.name == o.positional[1].lowercased() })?.target else { throw Failure.usage("“\(o.positional[1])”: fit-grid takes \(names)") }
        guard o.values("group").count < 2, o.values("layer").count < 2 else { throw Failure.usage("one --layer or one --group at a time (neither: the whole icon)") }
        let keep = o.flag("keep-center"), longest = o.flag("longest-side")
        guard !longest || target.isCircle else { throw Failure.usage("--longest-side is for circles; in a square the longest side always is the square's") }
        let edge = try o.value("ring-edge").map { s in
            guard let e = RingEdge(rawValue: s.lowercased()) else { throw Failure.usage("--ring-edge is inside, center or outside, not “\(s)”") }
            return e
        }

        let what = try locate(group: o.value("group"), layer: o.value("layer"), in: doc)
        let subject: FitSubject
        var ring = false
        switch what {
        case .icon: subject = .canvas
        case .group(let g): subject = .group(doc.groups[g].id)
        case .layer(let g, let l):
            let m = doc.groups[g].layers[l]
            subject = .layer(m.id)
            ring = m.kind == .ring
            if m.followsOthers, !ring { throw Failure(message: "“\(m.name)” follows the icon's edge or other layers: it can't be fitted by hand") }
        }
        guard edge == nil || ring else { throw Failure.usage("--ring-edge is for a concentric ring, named with --layer") }
        guard !ring || !(keep || longest) else { throw Failure.usage("a concentric ring keeps its center and thickness: it takes only --ring-edge") }
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: " Edited", force: o.flag("force"))
        guard let fitted = doc.fittedToGrid(subject, target, keepCentre: keep, inside: !longest, ringEdge: edge ?? .inside) else {
            throw Failure(message: "there is nothing shown in Default to fit there")
        }

        let before = doc
        var notes: [String] = []
        doc = fitted
        // Every appearance without a place of its own follows the base.
        func base<M: Styled>(_ m: inout M, _ old: M, _ name: String) {
            guard m.variants != nil, case .position(let x, let y, let s)? = m.baseOrField, case .position(let x0, let y0, let s0)? = old.field, case .position(let x1, let y1, let s1)? = m.field,
                  (x0, y0, s0) != (x1, y1, s1) else { return }
            m.variants!.base["position"] = .position(x + x1 - x0, y + y1 - y0, s0 != 0 ? s * s1 / s0 : s1)
            let own = m.variants!.overrides("position").map { StyleVariants.title($0.variant) }
            if !own.isEmpty { notes.append("“\(name)” keeps its own position and scale in \(own.joined(separator: ", ")) (vitro set … --appearance or --platform)") }
        }
        for g in doc.groups.indices {
            base(&doc.groups[g], before.groups[g], doc.groups[g].name)
            for l in doc.groups[g].layers.indices { base(&doc.groups[g].layers[l], before.groups[g].layers[l], doc.groups[g].layers[l].name) }
        }
        doc.showCurrent()
        doc.settleFollowers()

        let title = what == .icon ? "the icon's artwork" : what.title(doc)
        func round2(_ v: Double) -> Double { let n = (v * 100).rounded() / 100; return n == 0 ? 0 : n }
        func place(_ d: SceneDocument) -> [String: Any] {
            if ring, case .layer(let g, let l) = what { return Dictionary(uniqueKeysWithValues: ["edge", "distance"].map { ($0, contentText($0, d.groups[g].layers[l])) }) }
            let box = d.fitExtent(subject)?.box ?? .zero
            return ["center": [round2(box.midX), round2(box.midY)], "size": [round2(box.width), round2(box.height)]]
        }
        func words(_ p: [String: Any]) -> String {
            if ring { return "edge=\(p["edge"]!) distance=\(p["distance"]!)" }
            let c = p["center"] as! [Double], s = p["size"] as! [Double]
            return String(format: "%g × %g, center %g, %g", s[0], s[1], c[0], c[1])
        }
        let was = place(before), now = place(doc), same = words(was) == words(now)
        if !same { r.say("\(title): \(words(was)) → \(words(now))") }
        for n in notes { r.say("note: " + n) }
        r.json["changes"] = same ? [] : [["target": title, "before": was, "after": now] as [String: Any]]
        r.json["notes"] = notes
        r.json["path"] = NSNull()
        guard !same else { r.say("nothing to change: already there"); return }
        if o.flag("dry-run") { r.say("dry run: nothing written"); return }
        try writeEdited(doc, out, inPlace: inPlace, force: o.flag("force"), r)
    }
}

private extension Styled {
    /// The position shown now, and the one every appearance starts from.
    var field: StyleValue? { var m = self; m.variants = nil; return m.baseValue("position") }
    var baseOrField: StyleValue? { variants?.base["position"] ?? field }
}
