import Foundation

// Adding, removing, moving and copying layers and groups, for the sidebar and menus (Store, MultiSelection.swift) and
// the command line (CLIStructure.swift). Groups and layers are bottom to top in the document; a “front index” counts
// from the top, as the sidebar lists them, before anything is moved.

extension SceneDocument {
    /// `ids` in the sidebar's order: front group first, front layer first.
    func frontToBack(_ ids: [UUID]) -> [UUID] {
        let set = Set(ids)
        return groups.reversed().flatMap { $0.layers.reversed().map(\.id) }.filter { set.contains($0) }
    }

    /// Takes layers out, front first. Their groups stay, also when left empty, as in Icon Composer.
    private mutating func take(_ ordered: [UUID]) -> [LayerModel] {
        ordered.compactMap { id in indices(ofLayer: id).map { groups[$0.group].layers.remove(at: $0.layer) } }
    }

    /// Moves layers into a group, before its `frontIndex`th layer, keeping their order.
    mutating func moveLayers(_ ids: [UUID], toGroup gid: UUID, frontIndex: Int) {
        let ordered = frontToBack(ids)
        guard !ordered.isEmpty, let ti = groupIndex(gid) else { return }
        // Where to insert, counted among the target's layers that stay.
        let target = Array(groups[ti].layers.reversed())
        let before = target.prefix(max(0, min(frontIndex, target.count))).filter { !ordered.contains($0.id) }.count
        let moved = take(ordered)
        var front = Array(groups[ti].layers.reversed())
        front.insert(contentsOf: moved, at: min(before, front.count))
        groups[ti].layers = front.reversed()
    }

    /// Moves layers into a new group placed `frontIndex`th among the groups: below them all when it is their number.
    /// The group takes the settings of the group the frontmost of them came from. Returns its id.
    @discardableResult
    mutating func moveLayersToNewGroup(_ ids: [UUID], named name: String = "Group", frontIndex: Int) -> UUID? {
        let ordered = frontToBack(ids)
        guard let first = ordered.first, let (sg, _) = indices(ofLayer: first) else { return nil }
        var group = groups[sg]
        group.id = UUID()
        group.name = name
        group.overrides = []   // (crossings of the layers it had)
        group.layers = take(ordered).reversed()
        // Front first, inserted before the group at `frontIndex` (above it in the stack): in the document, after it.
        groups.insert(group, at: groups.count - max(0, min(frontIndex, groups.count)))
        return group.id
    }

    /// Moves groups to `frontIndex` among the groups, keeping their order.
    mutating func moveGroups(_ ids: [UUID], toFrontIndex frontIndex: Int) {
        var front = Array(groups.reversed())
        let before = front.prefix(max(0, min(frontIndex, front.count))).filter { !ids.contains($0.id) }.count
        let moved = front.filter { ids.contains($0.id) }
        guard !moved.isEmpty else { return }
        front.removeAll { ids.contains($0.id) }
        front.insert(contentsOf: moved, at: min(before, front.count))
        groups = front.reversed()
    }

    /// Removes groups and layers.
    mutating func remove(groups gone: Set<UUID>, layers: Set<UUID>) {
        groups.removeAll { gone.contains($0.id) }
        for gi in groups.indices { groups[gi].layers.removeAll { layers.contains($0.id) } }
    }

    /// Puts rings back in the center and edge highlights and intersections on their sources, as Store does after every edit.
    mutating func settleFollowers() {
        centreRings()
        followHighlights()
    }

    /// A copy of the group just above it. Returns its id.
    mutating func duplicateGroup(_ id: UUID) -> UUID? {
        guard let gi = groupIndex(id) else { return nil }
        let copy = groups[gi].copied()
        groups.insert(copy, at: gi + 1)
        return copy.id
    }

    /// A copy of the layer just above it, `offset` points down and right of it. Returns its id.
    mutating func duplicateLayer(_ id: UUID, offset: Double) -> UUID? {
        guard let (gi, li) = indices(ofLayer: id) else { return nil }
        var copy = groups[gi].layers[li]
        copy.id = UUID()
        copy.x += offset; copy.y += offset
        groups[gi].layers.insert(copy, at: li + 1)
        return copy.id
    }
}

extension GroupModel {
    /// The group with identities of its own. What its layers refer to within the group (an edge highlight's and an
    /// intersection's sources, an image fill's layer, the crossings set by hand) are the copies; the rest stays.
    func copied() -> GroupModel {
        var g = self
        g.id = UUID()
        let ids = Dictionary(layers.map { ($0.id, UUID()) }, uniquingKeysWith: { a, _ in a })
        func own(_ id: UUID) -> UUID { ids[id] ?? id }
        func own(_ v: StyleValue) -> StyleValue {
            guard case .fill(var f) = v, let id = f.imageLayer else { return v }
            f.imageLayer = own(id)
            return .fill(f)
        }
        for li in g.layers.indices {
            g.layers[li].id = own(g.layers[li].id)
            if let s = g.layers[li].highlight?.sources { g.layers[li].highlight!.sources = s.map(own) }
            if let s = g.layers[li].intersection?.sources { g.layers[li].intersection!.sources = s.map(own) }
            if let id = g.layers[li].fill.imageLayer { g.layers[li].fill.imageLayer = own(id) }
            if var v = g.layers[li].variants {
                if let b = v.base["fill"] { v.base["fill"] = own(b) }
                for k in v.specialized.keys { if let f = v.specialized[k]?["fill"] { v.specialized[k]!["fill"] = own(f) } }
                g.layers[li].variants = v
            }
        }
        g.overrides = overrides.map { var o = $0; o.a = own(o.a); o.b = own(o.b); return o }
        return g
    }
}
