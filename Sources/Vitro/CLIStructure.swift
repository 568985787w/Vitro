import Foundation

/// `vitro add`, `remove`, `move`, `duplicate` and `merge`: an icon's groups and layers, as the sidebar and the Arrange
/// menu edit them (StructureEdits.swift, SVGMerge.swift). Numbers count from the top, in the icon as it was.
extension CLI {
    private static let places = ["front", "back", "forward", "backward"]

    // MARK: add

    static func add(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        let names = Array(o.positional.dropFirst())
        guard !names.isEmpty else { throw Failure.usage("add what? vitro add X.icon artwork.svg --group G (or --new-group NAME)") }
        let vector = o.flag("vector"), link = o.flag("link")
        guard !(vector && link) else { throw Failure.usage("--vector or --link: only image layers follow a file") }
        try checkHome(o, doc)
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: " Edited", force: o.flag("force"))
        for n in names where !isFile(n) { throw Failure(message: "\(n): no such file") }
        let files = names.map(file)
        if !inPlace, let inside = files.first(where: { $0.path.hasPrefix(out.path + "/") }) { throw Failure.usage("\(inside.path) is inside the icon being replaced") }

        var notes: [String] = []
        let made = try layers(files, in: doc, vector: vector, link: link, &notes)
        try insert(made.layers, crossings: made.crossings, o, &doc, &notes)
        doc.settleFollowers()
        try finish(doc, o, out, inPlace, "added", made.layers.reversed().map { .layer($0.id) }, notes, r)
    }

    private static func checkHome(_ o: Options, _ doc: SceneDocument) throws {
        guard o.values("group").count < 2 else { throw Failure.usage("one --group: the group the layers go into") }
        guard (o.value("group") == nil) != (o.value("new-group") == nil) else {
            throw Failure.usage("into which group? --group G (\(groupList(doc))) or --new-group NAME")
        }
    }

    /// Puts new layers (bottom to top) into the group --group or --new-group names, where --above, --below, --front or
    /// --back says.
    static func insert(_ layers: [LayerModel], crossings: CrossingStyle? = nil, _ o: Options, _ doc: inout SceneDocument, _ notes: inout [String]) throws {
        try checkHome(o, doc)
        if let name = o.value("new-group") {
            let at = try groupPlace(o, doc, moving: []) ?? 0
            var group = GroupModel(name: try checked(name, "--new-group"), layers: layers)
            if let crossings { group.crossings = crossings }
            doc.groups.insert(group, at: doc.groups.count - at)
        } else {
            let gi = try find(o.value("group")!, doc.groups.map(\.name), "group")
            let at = try layerPlace(o, doc, group: gi, moving: []) ?? 0
            doc.groups[gi].layers.insert(contentsOf: layers, at: doc.groups[gi].layers.count - at)
            let g = doc.groups[gi]
            if g.x != 0 || g.y != 0 || g.scale != 1, layers.contains(where: { !$0.followsOthers }) { notes.append("“\(g.name)” is moved or scaled, and the new layers with it") }
        }
    }

    // MARK: remove

    static func remove(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        let (groups, layers) = try items(o, in: doc, "remove")
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: " Edited", force: o.flag("force"))
        let goneGroups = Set(groups), gone = Set(layers + doc.groups.filter { goneGroups.contains($0.id) }.flatMap { $0.layers.map(\.id) })
        let removed = groups.map { title(.group($0), doc) } + layers.map { title(.layer($0), doc) }

        // What the layers that stay lose with them.
        var notes: [String] = []
        for g in doc.groups where !goneGroups.contains(g.id) {
            for l in g.layers where !gone.contains(l.id) {
                let name = "“\(g.name)” ▸ “\(l.name)”"
                if let s = l.intersection?.sources, s.contains(where: gone.contains) {
                    notes.append("\(name) was an intersection with a removed layer; it keeps its shape and follows nothing now")
                } else if let s = l.highlight?.sources, s.contains(where: gone.contains) {
                    notes.append(s.allSatisfy(gone.contains) ? "\(name) was the edge highlight of a removed layer; it keeps its shape and follows nothing now"
                                                             : "\(name), an edge highlight, follows only its other layers now")
                }
                let fills = [l.baseValue("fill")] + (l.variants?.overrides("fill").map { Optional($0.value) } ?? [])
                if fills.contains(where: { if case .fill(let f)? = $0, let id = f.imageLayer { gone.contains(id) } else { false } }) {
                    notes.append("\(name)’s fill showed a removed layer (vitro set … fill= gives it another)")
                }
            }
        }
        doc.remove(groups: goneGroups, layers: Set(layers))
        doc.settleFollowers()
        for t in removed { r.say("removed \(t)") }
        r.json["removed"] = removed
        try finish(doc, o, out, inPlace, nil, [], notes, r)
    }

    // MARK: move

    static func move(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        let before = doc
        let (groups, layers) = try items(o, in: doc, "move")
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: " Edited", force: o.flag("force"))
        let hasPlace = places.contains(where: o.flag) || o.value("above") != nil || o.value("below") != nil
        guard hasPlace || o.value("to") != nil || o.value("new-group") != nil else {
            throw Failure.usage("move where? --front, --back, --forward, --backward, --above X, --below X, --to GROUP or --new-group NAME")
        }
        guard o.value("to") == nil || o.value("new-group") == nil else { throw Failure.usage("--to or --new-group: one or the other") }

        var notes: [String] = []
        if !groups.isEmpty {
            guard o.value("to") == nil, o.value("new-group") == nil else { throw Failure.usage("--to and --new-group take layers (--layer), not groups") }
            doc.moveGroups(groups, toFrontIndex: try groupPlace(o, doc, moving: groups)!)
        } else if let name = o.value("new-group") {
            // Where nothing says otherwise: just above the group the frontmost of them came from.
            let home = doc.groups.count - 1 - doc.indices(ofLayer: doc.frontToBack(layers)[0])!.group
            doc.moveLayersToNewGroup(layers, named: try checked(name, "--new-group"), frontIndex: try groupPlace(o, doc, moving: []) ?? home)
        } else {
            let homes = Set(layers.map { doc.indices(ofLayer: $0)!.group })
            let gi: Int
            if let to = o.value("to") { gi = try find(to, doc.groups.map(\.name), "group") }
            else if homes.count == 1 { gi = homes.first! }
            else { throw Failure.usage("the layers are in different groups: say which one they go to (--to GROUP or --new-group NAME)") }
            doc.moveLayers(layers, toGroup: doc.groups[gi].id, frontIndex: try layerPlace(o, doc, group: gi, moving: layers) ?? 0)
        }
        doc.settleFollowers()

        // A group's position and scale apply to its layers: in another group they may lie elsewhere.
        for id in doc.frontToBack(layers) {
            let (a, b) = (before.indices(ofLayer: id)!, doc.indices(ofLayer: id)!)
            let was = before.frame(of: before.groups[a.group].layers[a.layer], in: before.groups[a.group])
            let now = doc.frame(of: doc.groups[b.group].layers[b.layer], in: doc.groups[b.group])
            if max(abs(was.midX - now.midX), abs(was.midY - now.midY), abs(was.width - now.width), abs(was.height - now.height)) > 0.05 {
                notes.append(String(format: "“%@” is drawn elsewhere now, as its new group has another position or scale: its center moved by %.1f, %.1f pt, its width %.1f → %.1f pt",
                                    doc.groups[b.group].layers[b.layer].name, now.midX - was.midX, now.midY - was.midY, was.width, now.width))
            }
        }
        for g in before.groups {
            let left = doc.groups.first { $0.id == g.id }?.layers.map(\.id) ?? []
            if g.overrides.contains(where: { o in !left.contains(o.a) || !left.contains(o.b) }) { notes.append("crossings set by hand in “\(g.name)” with a moved layer no longer apply") }
        }
        let same = doc.groups.map(\.id) == before.groups.map(\.id) && zip(doc.groups, before.groups).allSatisfy { $0.layers.map(\.id) == $1.layers.map(\.id) }
        let moved: [Selection] = groups.isEmpty ? doc.frontToBack(layers).map { .layer($0) } : doc.groups.reversed().map(\.id).filter(groups.contains).map { .group($0) }
        if same {
            r.json["path"] = NSNull()
            sayOutline(doc, r)
            r.say("nothing to change: already there")
            return
        }
        try finish(doc, o, out, inPlace, "moved", moved, notes, r)
    }

    // MARK: duplicate

    static func duplicate(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        let (groups, layers) = try items(o, in: doc, "duplicate")
        if o.value("name") != nil, groups.count + layers.count > 1 { throw Failure.usage("--name names one copy; duplicate them one at a time") }
        let name = try o.value("name").map { try checked($0, "--name") }
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: " Edited", force: o.flag("force"))

        // A name of its own, so that the copy can be named in the next command.
        func free(_ name: String, _ taken: [String]) -> String {
            var n = name + " copy", k = 2
            while taken.contains(n) { n = "\(name) copy \(k)"; k += 1 }
            return n
        }
        var made: [Selection] = []
        for id in groups {
            guard let copy = doc.duplicateGroup(id), let gi = doc.groupIndex(copy) else { continue }
            doc.groups[gi].name = name ?? free(doc.groups[gi].name, doc.groups.map(\.name))
            made.append(.group(copy))
        }
        for id in layers {
            guard let copy = doc.duplicateLayer(id, offset: 0), let (gi, li) = doc.indices(ofLayer: copy) else { continue }
            doc.groups[gi].layers[li].name = name ?? free(doc.groups[gi].layers[li].name, doc.groups[gi].layers.map(\.name))
            made.append(.layer(copy))
        }
        doc.settleFollowers()
        try finish(doc, o, out, inPlace, "copied as", made, ["a copy lies exactly over its original (vitro set … position=X,Y moves it)"], r)
    }

    // MARK: merge

    static func merge(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        var (groups, layers) = try items(o, in: doc, "merge")
        if !groups.isEmpty {   // a group: all its layers
            guard groups.count == 1 else { throw Failure.usage("merge one group's layers at a time") }
            layers = doc.groups[doc.groupIndex(groups[0])!].layers.map(\.id)
            groups = []
        }
        guard layers.count >= 2 else { throw Failure.usage("merge needs two or more layers of one group: repeat --layer") }
        let name = try o.value("name").map { try checked($0, "--name") }
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: " Edited", force: o.flag("force"))
        let merged = doc.frontToBack(layers).map { title(.layer($0), doc) }
        let made: (id: UUID, notes: [String])
        do { made = try doc.mergeLayers(layers, stem: name ?? "Merged") } catch { throw Failure(message: error.localizedDescription) }
        if let name, let (gi, li) = doc.indices(ofLayer: made.id) { doc.groups[gi].layers[li].name = name }
        doc.settleFollowers()
        r.say("merged \(merged.joined(separator: ", "))")
        r.json["merged"] = merged
        try finish(doc, o, out, inPlace, "into", [.layer(made.id)], made.notes, r)
    }

    // MARK: Shared

    /// The groups, or the layers, that --group and --layer (each repeatable) name. With --layer, one --group says where
    /// its layers are.
    static func items(_ o: Options, in doc: SceneDocument, _ verb: String) throws -> (groups: [UUID], layers: [UUID]) {
        let groups = o.values("group"), layers = o.values("layer")
        guard !groups.isEmpty || !layers.isEmpty else { throw Failure.usage("\(verb) what? --layer L or --group G (both can be repeated)") }
        guard layers.isEmpty || groups.count < 2 else { throw Failure.usage("with --layer, one --group; for layers of several groups write --layer “Group/Layer”") }
        func once(_ ids: [UUID], _ what: String) throws -> [UUID] {
            guard Set(ids).count == ids.count else { throw Failure.usage("the same \(what) is given twice") }
            return ids
        }
        if layers.isEmpty {
            return (try once(try groups.map { doc.groups[try find($0, doc.groups.map(\.name), "group")].id }, "group"), [])
        }
        return ([], try once(try layers.map { l in
            guard case .layer(let g, let i) = try locate(group: groups.first, layer: l, in: doc) else { throw Failure.usage("--layer \(l)") }
            return doc.groups[g].layers[i].id
        }, "layer"))
    }

    /// Where --front, --back, --forward, --backward, --above or --below puts things among `ids` (top first): the index
    /// before which they go, counted before they move. nil when none is given.
    private static func place(_ o: Options, _ ids: [UUID], moving: [UUID], find: (String) throws -> Int) throws -> Int? {
        let given = places.filter(o.flag) + ["above", "below"].filter { o.value($0) != nil }
        guard given.count < 2 else { throw Failure.usage("one place at a time: --\(given[0]) or --\(given[1])") }
        guard let how = given.first else { return nil }
        let at = moving.compactMap(ids.firstIndex(of:))
        switch how {
        case "front": return 0
        case "back": return ids.count
        case "forward", "backward":
            guard at.count == moving.count, let top = at.min(), let bottom = at.max() else { throw Failure.usage("--\(how) is one step among the same neighbors: it needs something already there") }
            return how == "forward" ? max(0, top - 1) : min(ids.count, bottom + 2)
        default:
            let k = ids.count - 1 - (try find(o.value(how)!))
            guard !moving.contains(ids[k]) else { throw Failure.usage("--\(how) “\(o.value(how)!)”: that is being moved itself") }
            return how == "above" ? k : k + 1
        }
    }

    private static func groupPlace(_ o: Options, _ doc: SceneDocument, moving: [UUID]) throws -> Int? {
        try place(o, doc.groups.reversed().map(\.id), moving: moving) { try find($0, doc.groups.map(\.name), "group") }
    }

    private static func layerPlace(_ o: Options, _ doc: SceneDocument, group gi: Int, moving: [UUID]) throws -> Int? {
        try place(o, doc.groups[gi].layers.reversed().map(\.id), moving: moving) { try find($0, doc.groups[gi].layers.map(\.name), "layer in “\(doc.groups[gi].name)”") }
    }

    static func checked(_ name: String, _ option: String) throws -> String {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { throw Failure.usage("\(option) needs a name") }
        return name
    }

    private static func groupList(_ doc: SceneDocument) -> String {
        doc.groups.isEmpty ? "the icon has none yet" : doc.groups.reversed().enumerated().map { "\($0.offset) “\($0.element.name)”" }.joined(separator: ", ")
    }

    static func title(_ s: Selection, _ doc: SceneDocument) -> String {
        switch s {
        case .canvas: return "icon"
        case .group(let id): return doc.groupIndex(id).map { Target.group($0).title(doc) } ?? ""
        case .layer(let id): return doc.indices(ofLayer: id).map { Target.layer($0.group, $0.layer).title(doc) } ?? ""
        }
    }

    /// Says what was made of `items`, the icon's new outline and its problems, and writes it unless --dry-run.
    static func finish(_ doc: SceneDocument, _ o: Options, _ out: URL, _ inPlace: Bool, _ verb: String?, _ items: [Selection], _ notes: [String], _ r: Report) throws {
        if let verb {
            for i in items { r.say("\(verb) \(title(i, doc))") }
            r.json["items"] = items.compactMap { i -> [String: Any]? in
                switch i {
                case .canvas: nil
                case .group(let id): doc.groupIndex(id).map { ["group": doc.groups.count - 1 - $0, "name": doc.groups[$0].name] }
                case .layer(let id): doc.indices(ofLayer: id).map {
                    ["group": doc.groups.count - 1 - $0.group, "layer": doc.groups[$0.group].layers.count - 1 - $0.layer, "name": doc.groups[$0.group].layers[$0.layer].name]
                }
                }
            }
        }
        sayOutline(doc, r)
        r.json["path"] = NSNull()
        if o.flag("dry-run") {
            sayNotes(notes, [], r)
            r.say("dry run: nothing written")
            return
        }
        try writeEdited(doc, out, inPlace: inPlace, force: o.flag("force"), r)
        sayNotes(notes, structureProblems(doc, url: out), r)
    }
}
