import AppKit

// Several items selected at once, as Icon Composer allows (measured 2026-11-30 on its copy): in the sidebar ⌘-click
// adds or removes a row and ⇧-click selects a run of rows (AppKit's outline view, as Icon Composer's own sidebar is
// an NSOutlineView: `LayerOutlineView`, `ICOutlineView`); on the canvas ⌘ and ⇧ both add or remove the layer clicked.
// Groups and layers can be selected together. The selected layers move together (dragging any of them, the arrow
// keys), and dragged in the sidebar they go together: onto a group, between layers, or below the groups, where they
// make a new group (Icon Composer's copies the settings of the group they came from).
//
// `selection` stays the item last clicked; `alsoSelected` holds the others. Code that sets `selection` alone selects
// that item only, as before.

extension SceneDocument {
    func contains(_ s: Selection) -> Bool {
        switch s {
        case .canvas: true
        case .group(let id): groupIndex(id) != nil
        case .layer(let id): indices(ofLayer: id) != nil
        }
    }
}

extension Store {
    /// Every selected item, the one last clicked first.
    var selectedItems: [Selection] { (selection.map { [$0] } ?? []) + alsoSelected }
    var isMultiSelection: Bool { !alsoSelected.isEmpty }
    var selectedLayerIDs: [UUID] { selectedItems.compactMap { if case .layer(let id) = $0 { id } else { nil } } }
    var selectedGroupIDs: [UUID] { selectedItems.compactMap { if case .group(let id) = $0 { id } else { nil } } }

    /// Selects `items`, `primary` (one of them) as the one last clicked. The canvas (root row) is selected only alone.
    func select(_ items: [Selection], primary: Selection?) {
        var items = items.reduce(into: [Selection]()) { if !$0.contains($1) { $0.append($1) } }
        if items.count > 1 { items.removeAll { $0 == .canvas } }
        let first = primary.flatMap { items.contains($0) ? $0 : nil } ?? items.first
        let others = items.filter { $0 != first }
        guard first != selection || others != alsoSelected else { return }
        keepingOthers = true
        alsoSelected = others
        selection = first
        keepingOthers = false
    }

    /// ⌘- or ⇧-click on the canvas: the item joins the selection, or leaves it if it was in it.
    func toggleSelected(_ item: Selection) {
        var items = selectedItems
        if let i = items.firstIndex(of: item) {
            items.remove(at: i)
            select(items, primary: items.first)
        } else {
            items.removeAll { $0 == .canvas }
            items.append(item)
            select(items, primary: item)
        }
    }

    /// The selected layers and the layers of the selected groups, each once, as (group, layer) indices.
    var movableLayerIndices: [(group: Int, layer: Int)] {
        var out: [(Int, Int)] = []
        var seen = Set<UUID>()
        for s in selectedItems {
            switch s {
            case .layer(let id):
                if let (gi, li) = document.indices(ofLayer: id), seen.insert(id).inserted { out.append((gi, li)) }
            case .group(let id):
                if let gi = document.groupIndex(id) {
                    for (li, l) in document.groups[gi].layers.enumerated() where seen.insert(l.id).inserted { out.append((gi, li)) }
                }
            case .canvas: break
            }
        }
        return out
    }

    // MARK: Moving in the sidebar (front-first indices, as the sidebar lists them)

    /// Moves layers into a group, before its `frontIndex`th layer (front first), keeping their order front to back.
    func moveLayers(_ ids: [UUID], toGroup gid: UUID, frontIndex: Int) {
        var doc = document
        let ordered = Self.frontToBack(ids, in: doc)
        guard !ordered.isEmpty, let target = doc.groupIndex(gid) else { return }
        // Where to insert, counted among the target's layers that stay.
        let targetFront = Array(doc.groups[target].layers.reversed())
        let before = targetFront.prefix(max(0, min(frontIndex, targetFront.count))).filter { !ordered.contains($0.id) }.count
        var moved: [LayerModel] = []
        for id in ordered {
            guard let (gi, li) = doc.indices(ofLayer: id) else { continue }
            moved.append(doc.groups[gi].layers.remove(at: li))
        }
        guard let ti = doc.groupIndex(gid) else { return }
        var front = Array(doc.groups[ti].layers.reversed())
        front.insert(contentsOf: moved, at: min(before, front.count))
        doc.groups[ti].layers = front.reversed()
        commit(doc)
        expanded.insert(gid)
        select(moved.map { .layer($0.id) }, primary: selection)
    }

    /// Moves layers into a new group placed `frontIndex`th among the groups (front first): below them all when it is
    /// the number of groups. The group takes the settings of the group the frontmost of them came from.
    func moveLayersToNewGroup(_ ids: [UUID], frontIndex: Int) {
        var doc = document
        let ordered = Self.frontToBack(ids, in: doc)
        guard let first = ordered.first, let (sg, _) = doc.indices(ofLayer: first) else { return }
        var group = doc.groups[sg]
        group.id = UUID()
        group.name = "Group"
        group.overrides = []   // (crossings of the layers it had)
        group.layers = []
        // Placed among the groups as they are now (none is removed: a group left empty stays, as in Icon Composer).
        let frontGroups = Array(doc.groups.reversed())
        let anchor: UUID? = frontIndex < frontGroups.count ? frontGroups[max(0, frontIndex)].id : nil
        var moved: [LayerModel] = []
        for id in ordered {
            guard let (gi, li) = doc.indices(ofLayer: id) else { continue }
            moved.append(doc.groups[gi].layers.remove(at: li))
        }
        group.layers = moved.reversed()   // bottom to top
        // Front first, inserted before `anchor` (above it in the stack): in the document, just after it.
        if let anchor, let ai = doc.groupIndex(anchor) { doc.groups.insert(group, at: ai + 1) } else { doc.groups.insert(group, at: 0) }
        commit(doc)
        expanded.insert(group.id)
        select(moved.map { .layer($0.id) }, primary: selection)
    }

    /// Moves groups to `frontIndex` among the groups (front first), keeping their order.
    func moveGroups(_ ids: [UUID], toFrontIndex frontIndex: Int) {
        var doc = document
        var front = Array(doc.groups.reversed())
        let before = front.prefix(max(0, min(frontIndex, front.count))).filter { !ids.contains($0.id) }.count
        let moved = front.filter { ids.contains($0.id) }
        guard !moved.isEmpty else { return }
        front.removeAll { ids.contains($0.id) }
        front.insert(contentsOf: moved, at: min(before, front.count))
        doc.groups = front.reversed()
        commit(doc)
        select(moved.map { .group($0.id) }, primary: selection)
    }

    /// Duplicate with several selected: each selected group and layer gets a copy next to it (a layer's 40 points
    /// down and right, as one alone), and the copies are selected.
    func duplicateAll() {
        var doc = document
        var made: [Selection] = []
        for id in selectedGroupIDs {
            guard let gi = doc.groupIndex(id) else { continue }
            var copy = doc.groups[gi]
            copy.id = UUID()
            copy.layers = copy.layers.map { var l = $0; l.id = UUID(); return l }
            doc.groups.insert(copy, at: gi + 1)
            expanded.insert(copy.id)
            made.append(.group(copy.id))
        }
        for id in selectedLayerIDs {
            guard let (gi, li) = doc.indices(ofLayer: id) else { continue }
            var copy = doc.groups[gi].layers[li]
            copy.id = UUID()
            copy.x += 40; copy.y += 40
            doc.groups[gi].layers.insert(copy, at: li + 1)
            made.append(.layer(copy.id))
        }
        commit(doc)
        select(made, primary: made.first)
    }

    /// One undo step.
    private func commit(_ doc: SceneDocument) {
        commitUndo()
        document = doc
        commitUndo()
    }

    /// `ids` in the sidebar's order: front group first, front layer first.
    static func frontToBack(_ ids: [UUID], in doc: SceneDocument) -> [UUID] {
        let set = Set(ids)
        return doc.groups.reversed().flatMap { $0.layers.reversed().map(\.id) }.filter { set.contains($0) }
    }
}
