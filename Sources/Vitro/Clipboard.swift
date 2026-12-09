import AppKit

// Icon Composer's Edit menu and context menus (measured 2026-11-28 on its menus): Cut, Copy, Paste of a group or a
// layer, Delete, Select All; Duplicate; Copy Style, Paste Style; Select Parent (⌘↑); Copy Icon as Image (⇧⌘C).
//
// The menu's Cut, Copy, Paste, Delete and Select All are Vitro's own items. While a text field is being edited (a
// value in the inspector, a name in the sidebar) they go to the field as usual; otherwise they act on the selection.

/// A group or a layer on the pasteboard (Vitro's own type: it pastes into Vitro, with its artwork referenced by path).
enum CopiedItem: Codable {
    case group(GroupModel)
    case layer(LayerModel)

    static let type = NSPasteboard.PasteboardType("io.github.jhao941.vitro.item")
    /// Several (a multiple selection): a list of items, front first. One alone keeps `type`.
    static let listType = NSPasteboard.PasteboardType("io.github.jhao941.vitro.items")
}

extension Store {
    /// A text field is being edited: the Edit menu's items are the field's.
    static var editingText: Bool { NSApp.keyWindow?.firstResponder is NSText }

    /// Sends a text editing action to the field being edited.
    static func sendToText(_ action: Selector) { NSApp.sendAction(action, to: nil, from: nil) }

    var canPasteItem: Bool { NSPasteboard.general.availableType(from: [CopiedItem.listType, CopiedItem.type]) != nil }

    func copySelection() {
        if isMultiSelection {
            // Every selected group and layer, front first (as the sidebar lists them).
            let groups = document.groups.reversed().filter { selectedGroupIDs.contains($0.id) }.map { CopiedItem.group($0) }
            let layers = Store.frontToBack(selectedLayerIDs, in: document).compactMap { id in
                document.indices(ofLayer: id).map { CopiedItem.layer(document.groups[$0.group].layers[$0.layer]) }
            }
            guard let data = try? JSONEncoder().encode(groups + layers) else { return }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setData(data, forType: CopiedItem.listType)
            syncPanels()
            return
        }
        let item: CopiedItem
        switch selection {
        case .group(let id):
            guard let gi = document.groupIndex(id) else { return }
            item = .group(document.groups[gi])
        case .layer(let id):
            guard let (gi, li) = document.indices(ofLayer: id) else { return }
            item = .layer(document.groups[gi].layers[li])
        default:
            return
        }
        guard let data = try? JSONEncoder().encode(item) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: CopiedItem.type)
        syncPanels()
    }

    func cutSelection() {
        copySelection()
        deleteSelection()
    }

    /// A group goes in front of the selected group (on top without one); a layer in front of the selected layer, at the
    /// top of the selected group, or of the top group. Each paste gets new identities, so pasting twice gives two.
    func pasteItem() {
        // Several: each pasted in turn (in front of the one pasted before), all selected after.
        if let data = NSPasteboard.general.data(forType: CopiedItem.listType), let items = try? JSONDecoder().decode([CopiedItem].self, from: data) {
            commitUndo()
            var pasted: [Selection] = []
            for item in items.reversed() {   // back first, so the front one ends up in front
                paste(item)
                if let s = selection { pasted.append(s) }
            }
            commitUndo()
            select(pasted, primary: pasted.last)
            return
        }
        guard let data = NSPasteboard.general.data(forType: CopiedItem.type),
              let item = try? JSONDecoder().decode(CopiedItem.self, from: data) else { return }
        paste(item)
    }

    private func paste(_ item: CopiedItem) {
        switch item {
        case .group(var g):
            g.id = UUID()
            g.layers = g.layers.map { var l = $0; l.id = UUID(); return l }
            let at = selectedGroupIndex.map { $0 + 1 } ?? document.groups.count
            document.groups.insert(g, at: at)
            expanded.insert(g.id)
            selection = .group(g.id)
        case .layer(var l):
            l.id = UUID()
            if case .layer(let id)? = selection, let (gi, li) = document.indices(ofLayer: id) {
                document.groups[gi].layers.insert(l, at: li + 1)
            } else if let gi = selectedGroupIndex ?? (document.groups.isEmpty ? nil : document.groups.count - 1) {
                document.groups[gi].layers.append(l)
                expanded.insert(document.groups[gi].id)
            } else {
                var g = GroupModel(name: "Group")
                g.layers = [l]
                document.groups.append(g)
                expanded.insert(g.id)
            }
            selection = .layer(l.id)
        }
    }

    /// The selected layer's group, a group's icon (the canvas).
    var canSelectParent: Bool {
        switch selection {
        case .group, .layer: true
        default: false
        }
    }

    /// The arrow keys on the canvas: the selected layers and groups move by (dx, dy) in their Layout fields' units (y
    /// down): the groups, and the layers not in a selected group. False when nothing movable is selected (the canvas,
    /// a ring or an edge highlight, which follow others).
    @discardableResult
    func nudge(_ dx: Double, _ dy: Double) -> Bool {
        var doc = document
        let groups = selectedGroupIDs.filter { doc.groupIndex($0) != nil }
        let layers = selectedLayerIDs.filter { id in
            guard let (gi, li) = doc.indices(ofLayer: id) else { return false }
            return !doc.groups[gi].layers[li].followsOthers && !groups.contains(doc.groups[gi].id)
        }
        guard !groups.isEmpty || !layers.isEmpty else { return false }
        for id in groups { if let gi = doc.groupIndex(id) { doc.groups[gi].x += dx; doc.groups[gi].y += dy } }
        for id in layers { if let (gi, li) = doc.indices(ofLayer: id) { doc.groups[gi].layers[li].x += dx; doc.groups[gi].layers[li].y += dy } }
        document = doc
        return true
    }

    func selectParent() {
        switch selection {
        case .layer(let id): if let (gi, _) = document.indices(ofLayer: id) { selection = .group(document.groups[gi].id) }
        case .group: selection = .canvas
        default: break
        }
    }

    /// The icon as the canvas shows it (appearance, platform, generation), at 1×, as an image on the pasteboard.
    func copyIconAsImage() {
        let document = document, engine = engine
        MainActor.assumeIsolated {   // (from the menu)
            SystemGlassExport.render(document, scale: 1, engine: engine) { image in   // (System Glass drawn in; on the main thread)
                guard let image else { return }
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.writeObjects([NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))])
            }
        }
    }
}
