import Foundation

/// `vitro crossings`: a group's crossings one by one, as a click on their marks on the canvas, Weave and Reset set them.
extension CLI {
    private struct Mark { var crossing: Crossing, over: String, under: String }

    /// A group's crossings from the top down, then left to right; a crossing's number is its place here.
    private static func marks(_ doc: SceneDocument, _ gi: Int) -> [Mark] {
        let g = CrossingPieces.expanded(doc.groups[gi])
        let names = Dictionary(g.layers.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return CrossingFinder().find(g, document: doc).crossings
            .sorted { ($0.center.y.rounded(), $0.center.x) < ($1.center.y.rounded(), $1.center.x) }
            .map { Mark(crossing: $0, over: names[$0.over] ?? "?", under: names[$0.under] ?? "?") }
    }

    static func crossings(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        let given = Array(o.positional.dropFirst()), weave = o.flag("weave"), reset = o.flag("reset")
        let changing = !given.isEmpty || weave || reset
        guard (given.isEmpty ? 0 : 1) + (weave ? 1 : 0) + (reset ? 1 : 0) < 2 else { throw Failure.usage("NUMBER=STATE, --weave or --reset: one at a time") }
        if o.flag("list"), changing { throw Failure.usage("--list only shows the crossings") }
        if !changing, o.flag("dry-run") || o.flag("in-place") || o.flag("force") || o.value("output") != nil { throw Failure.usage("change what? NUMBER=normal|flipped|merged, --weave or --reset") }
        guard o.values("group").count < 2 else { throw Failure.usage("one --group at a time") }

        let marked = doc.groups.indices.filter { doc.groups[$0].crossings.marksCrossings }
        let chosen: [Int]
        if let name = o.value("group") {
            let gi = try find(name, doc.groups.map(\.name), "group")
            guard marked.contains(gi) else {
                throw Failure(message: "“\(doc.groups[gi].name)” has crossings=\(doc.groups[gi].crossings.title.lowercased()): its crossings show with overlap (vitro set … --group \"\(doc.groups[gi].name)\" crossings=overlap)")
            }
            chosen = [gi]
        } else {
            guard !marked.isEmpty else { throw Failure(message: "no group has crossings=overlap (vitro set … --group G crossings=overlap)") }
            guard !changing || marked.count == 1 else { throw Failure.usage("which group? --group " + marked.reversed().map { "“\(doc.groups[$0].name)”" }.joined(separator: ", ")) }
            chosen = marked.reversed()
        }

        func json(_ gi: Int, _ marks: [Mark]) -> [String: Any] {
            ["group": doc.groups.count - 1 - gi, "name": doc.groups[gi].name, "crossings": marks.enumerated().map { n, m in
                ["number": n, "over": m.over, "under": m.under, "center": [m.crossing.center.x, m.crossing.center.y], "state": m.crossing.state.rawValue] as [String: Any]
            }]
        }
        func line(_ n: Int, _ m: Mark) -> String { String(format: "    %d  “%@” over “%@” at %.0f, %.0f: ", n, m.over, m.under, m.crossing.center.x, m.crossing.center.y) }
        guard changing else {
            var all: [[String: Any]] = []
            for gi in chosen {
                let list = marks(doc, gi)
                r.say("group \(doc.groups.count - 1 - gi) “\(doc.groups[gi].name)”" + (list.isEmpty ? ": no layers with Liquid Glass cross in it" : ""))
                for (n, m) in list.enumerated() { r.say(line(n, m) + m.crossing.state.rawValue) }
                all.append(json(gi, list))
            }
            r.json["groups"] = all
            return
        }

        let gi = chosen[0], before = marks(doc, gi), overrides = doc.groups[gi].overrides
        guard !before.isEmpty || reset else { throw Failure(message: "no layers with Liquid Glass cross in “\(doc.groups[gi].name)”") }
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: " Edited", force: o.flag("force"))
        if reset {
            doc.groups[gi].overrides = []
        } else if weave {
            doc.groups[gi].overrides = doc.woven(doc.groups[gi].id) ?? overrides
        } else {
            var seen = Set<Int>()
            for s in given {
                let p = s.split(separator: "=", omittingEmptySubsequences: false).map(String.init)
                guard p.count == 2, let n = Int(p[0]), let state = CrossingState(rawValue: p[1].lowercased()) else { throw Failure.usage("“\(s)”: a crossing is set as NUMBER=normal, flipped or merged") }
                guard before.indices.contains(n) else { throw Failure(message: "no crossing \(n) in “\(doc.groups[gi].name)”: they are 0…\(before.count - 1) (vitro crossings … --list)") }
                guard seen.insert(n).inserted else { throw Failure.usage("crossing \(n) is given twice") }
                let c = before[n].crossing
                guard c.state != state else { continue }
                doc.setCrossing(CrossingMarker(group: c.group, lower: c.lower, upper: c.upper, center: c.center, size: c.size, state: c.state), to: state)
            }
        }
        let after = marks(doc, gi)
        var changes: [[String: Any]] = []
        r.say("group \(doc.groups.count - 1 - gi) “\(doc.groups[gi].name)”")
        for (n, (a, b)) in zip(before, after).enumerated() {
            let (was, now) = (a.crossing.state, b.crossing.state)
            r.say(line(n, b) + (was == now ? now.rawValue : "\(was.rawValue) → \(now.rawValue)"))
            if was != now { changes.append(["number": n, "before": was.rawValue, "after": now.rawValue]) }
        }
        let notes = doc.bakeEffects == true ? [] : ["Icon Composer and the system leave this out unless it is baked in (vitro bake, or vitro set … bake-effects=on)"]
        r.json["groups"] = [json(gi, after)]
        r.json["changes"] = changes
        r.json["path"] = NSNull()
        r.json["notes"] = notes
        guard doc.groups[gi].overrides != overrides else { r.say("nothing to change: the crossings are already so"); return }
        for n in notes { r.say("note: " + n) }
        if o.flag("dry-run") { r.say("dry run: nothing written"); return }
        try writeEdited(doc, out, inPlace: inPlace, force: o.flag("force"), r)
    }
}
