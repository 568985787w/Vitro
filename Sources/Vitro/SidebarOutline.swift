import AppKit
import SwiftUI

// The sidebar's rows (2026-11-30): an AppKit outline view with SwiftUI cells, as Icon Composer's own sidebar is
// (`LayerOutlineView`: an `NSOutlineView` subclass, `ICOutlineView`, whose cells are SwiftUI `MemberCellView`s in
// hosting views). It was a SwiftUI List; the outline view gives what Icon Composer's does without more: ⌘-click and
// ⇧-click selection, dragging several rows at once, and a drop that knows whether it lands in a group, between
// layers or below the groups (where dragged layers make a new group).
//
// Geometry measured on Icon Composer's (its view tree, 2026-11-30): the root row 32 pt high, its cell from x 17;
// group rows 32 pt, the disclosure triangle at 25 (13 wide), the cell from 38 (name at 61.5); layer rows 42 pt, the
// cell from 51 (name at 91); cells end 16 pt before the row's end. Rows touch (no spacing between them).

struct SidebarOutline: NSViewRepresentable {
    let store: Store
    let state: SidebarState
    let selected: [Selection]
    let expanded: Set<UUID>
    let renaming: UUID?

    func makeCoordinator() -> Coordinator { Coordinator(store: store) }

    func makeNSView(context: Context) -> NSScrollView {
        let c = context.coordinator
        let outline = MemberOutlineView()
        outline.coordinator = c
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("member"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.allowsMultipleSelection = true
        outline.allowsEmptySelection = true
        outline.backgroundColor = .clear
        outline.indentationPerLevel = 13
        outline.intercellSpacing = .zero
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.autosaveExpandedItems = false
        outline.dataSource = c
        outline.delegate = c
        outline.target = c
        outline.doubleAction = #selector(Coordinator.doubleClicked(_:))
        outline.registerForDraggedTypes([Coordinator.memberType, .fileURL])
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = true
        scroll.additionalSafeAreaInsets = NSEdgeInsets(top: 10, left: 0, bottom: 0, right: 0)   // the root row 10 pt below the toolbar, as Icon Composer's
        c.outline = outline
        c.update(self)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(self)
    }

    // MARK: -

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        static let memberType = NSPasteboard.PasteboardType("io.github.jhao941.vitro.sidebar-member")
        let store: Store
        weak var outline: MemberOutlineView?
        private var model: SidebarOutline?
        private var syncing = false

        /// A row. Kept per id (and group, for a layer) so the outline view sees the same object across updates.
        final class Item: NSObject {
            enum Kind: Equatable { case root, group(UUID), layer(UUID, group: UUID) }
            let kind: Kind
            init(_ kind: Kind) { self.kind = kind }
            var selection: Selection {
                switch kind {
                case .root: .canvas
                case .group(let id): .group(id)
                case .layer(let id, _): .layer(id)
                }
            }
        }
        private let root = Item(.root)
        private var items: [String: Item] = [:]
        private var groups: [SidebarState.Group] = []   // front first, their layers front first
        private var structure: [[UUID]] = []

        init(store: Store) { self.store = store }

        private func item(group id: UUID) -> Item {
            let key = "g\(id)"
            if let i = items[key] { return i }
            let i = Item(.group(id)); items[key] = i; return i
        }
        private func item(layer id: UUID, group: UUID) -> Item {
            let key = "l\(id)|\(group)"
            if let i = items[key] { return i }
            let i = Item(.layer(id, group: group)); items[key] = i; return i
        }
        func item(for s: Selection) -> Item? {
            switch s {
            case .canvas: return root
            case .group(let id): return groups.contains { $0.id == id } ? item(group: id) : nil
            case .layer(let id):
                guard let g = groups.first(where: { $0.layers.contains { $0.id == id } }) else { return nil }
                return item(layer: id, group: g.id)
            }
        }

        // MARK: Updates

        func update(_ m: SidebarOutline) {
            model = m
            guard let outline else { return }
            groups = m.state.groups.reversed().map { g in
                var g = g
                g.layers.reverse()
                return g
            }
            let shape = groups.map { [$0.id] + $0.layers.map(\.id) }
            syncing = true
            defer { syncing = false }
            var animate = outline.window != nil   // not while the list is first put up
            var reloaded = false
            if shape != structure {
                let old = structure
                structure = shape
                items = items.filter { key, _ in groups.contains { g in key == "g\(g.id)" || g.layers.contains { key == "l\($0.id)|\(g.id)" } } }
                // Edits (add, delete, group, drag, undo) move the rows that changed, as Finder's and Icon Composer's
                // sidebars do; another document (no group in common) is a new list.
                if animate, Set(old.map { $0[0] }).isDisjoint(with: shape.map { $0[0] }) == false {
                    animateChange(from: old, to: shape, in: outline)
                } else {
                    outline.reloadData()
                    reloaded = true
                    animate = false
                }
            }
            if !reloaded {
                // Names, thumbnails, visibility, the selected and renamed rows: the cells in view take their new contents
                // (rows that stayed or moved keep their cells).
                for row in outline.rows(in: outline.visibleRect).lowerBound..<outline.rows(in: outline.visibleRect).upperBound {
                    guard let it = outline.item(atRow: row) as? Item,
                          let v = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSHostingView<AnyView> else { continue }
                    v.rootView = cell(it)
                }
            }
            // Opened or closed from elsewhere (a new group, a layer selected on the canvas, Arrange's commands): animated
            // as a click on the triangle is, except when the list was just loaded.
            let target = animate ? outline.animator() : outline
            for g in groups {
                let it = item(group: g.id)
                if m.expanded.contains(g.id), !outline.isItemExpanded(it) { target.expandItem(it) }
                if !m.expanded.contains(g.id), outline.isItemExpanded(it) { target.collapseItem(it) }
            }
            var rows = IndexSet()
            for s in m.selected { if let it = item(for: s) { let r = outline.row(forItem: it); if r >= 0 { rows.insert(r) } } }
            if outline.selectedRowIndexes != rows {
                outline.selectRowIndexes(rows, byExtendingSelection: false)
                if let first = m.selected.first, let it = item(for: first) { outline.scrollRowToVisible(outline.row(forItem: it)) }
            }
        }

        /// Takes the outline view from `old` to `new` (each a group's id, then its layers', front first) by removing,
        /// moving and inserting just the rows that changed, in one animated batch. The rows are counted afterwards; if
        /// they came out wrong the list is reloaded.
        private func animateChange(from old: [[UUID]], to new: [[UUID]], in outline: NSOutlineView) {
            outline.beginUpdates()
            var groupIDs = old.map { $0[0] }
            apply(&groupIDs, to: new.map { $0[0] }, in: outline, parent: nil, offset: 1)   // after the root row
            // The layers of the groups that were there before (a new group comes with its own).
            let before = Dictionary(old.map { ($0[0], Array($0.dropFirst())) }, uniquingKeysWith: { a, _ in a })
            for g in new {
                guard var layers = before[g[0]] else { continue }
                apply(&layers, to: Array(g.dropFirst()), in: outline, parent: item(group: g[0]), offset: 0)
            }
            outline.endUpdates()
            let rows = new.reduce(1) { n, g in n + 1 + (outline.isItemExpanded(item(group: g[0])) ? g.count - 1 : 0) }
            if outline.numberOfRows != rows { outline.reloadData() }
        }

        /// One level's rows from `current` to `target`, step by step (each step's indices are those after the last):
        /// the rows that went, then from the top each row put in its place, moved if it was there before.
        private func apply(_ current: inout [UUID], to target: [UUID], in outline: NSOutlineView, parent: Item?, offset: Int) {
            let keep = Set(target)
            for i in current.indices.reversed() where !keep.contains(current[i]) {
                outline.removeItems(at: [i + offset], inParent: parent, withAnimation: [.effectFade, .slideUp])
                current.remove(at: i)
            }
            for (i, id) in target.enumerated() {
                if i < current.count, current[i] == id { continue }
                if let j = current.firstIndex(of: id) {   // below i: the rows above are in place
                    outline.moveItem(at: j + offset, inParent: parent, to: i + offset, inParent: parent)
                    current.insert(current.remove(at: j), at: i)
                } else {
                    outline.insertItems(at: [i + offset], inParent: parent, withAnimation: [.effectFade, .slideDown])
                    current.insert(id, at: i)
                }
            }
        }

        private func cell(_ it: Item) -> AnyView {
            guard let m = model else { return AnyView(EmptyView()) }
            let selected = m.selected.contains(it.selection)
            let end: (Bool) -> Void = { [weak self] byKey in
                self?.store.renaming = nil
                if byKey, let o = self?.outline { o.window?.makeFirstResponder(o) }
            }
            switch it.kind {
            case .root:
                return AnyView(RootCell(store: store, title: m.state.title))
            case .group(let id):
                guard let g = groups.first(where: { $0.id == id }) else { return AnyView(EmptyView()) }
                return AnyView(GroupCell(store: store, group: g, selected: selected, renaming: m.renaming == id, endRename: end))
            case .layer(let id, let gid):
                guard let l = groups.first(where: { $0.id == gid })?.layers.first(where: { $0.id == id }) else { return AnyView(EmptyView()) }
                return AnyView(LayerCell(store: store, layer: l, selected: selected, renaming: m.renaming == id, endRename: end))
            }
        }

        // MARK: Data source

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            guard let it = item as? Item else { return 1 + groups.count }
            if case .group(let id) = it.kind { return groups.first { $0.id == id }?.layers.count ?? 0 }
            return 0
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            guard let it = item as? Item else { return index == 0 ? root : self.item(group: groups[index - 1].id) }
            if case .group(let id) = it.kind, let g = groups.first(where: { $0.id == id }) {
                return self.item(layer: g.layers[index].id, group: id)
            }
            return root
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            if case .group = (item as? Item)?.kind { return true }
            return false
        }

        // MARK: Delegate

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let it = item as? Item else { return nil }
            let id = NSUserInterfaceItemIdentifier("cell")
            let v = (outlineView.makeView(withIdentifier: id, owner: nil) as? NSHostingView<AnyView>) ?? {
                let h = NSHostingView(rootView: AnyView(EmptyView()))
                h.identifier = id
                h.sizingOptions = []
                return h
            }()
            v.rootView = cell(it)
            return v
        }

        func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
            if case .layer = (item as? Item)?.kind { return 42 }
            return 32
        }

        /// The root row (the canvas) is selected only on its own.
        func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
            let rootRow = outlineView.row(forItem: root)
            guard proposed.count > 1, proposed.contains(rootRow) else { return proposed }
            return outlineView.selectedRowIndexes.contains(rootRow) ? proposed.subtracting([rootRow]) : [rootRow]
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !syncing, let outline else { return }
            let chosen = outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? Item)?.selection }
            let primary = (outline.item(atRow: outline.selectedRow) as? Item)?.selection
            store.select(chosen, primary: primary)
        }

        func outlineViewItemDidExpand(_ notification: Notification) {
            guard !syncing, case .group(let id)? = (notification.userInfo?["NSObject"] as? Item)?.kind else { return }
            store.expanded.insert(id)
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard !syncing, case .group(let id)? = (notification.userInfo?["NSObject"] as? Item)?.kind else { return }
            store.expanded.remove(id)
        }

        // MARK: Drag and drop

        func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
            guard let it = item as? Item else { return nil }
            let p = NSPasteboardItem()
            switch it.kind {
            case .root: return nil
            case .group(let id), .layer(let id, _): p.setString(id.uuidString, forType: Self.memberType)
            }
            return p
        }

        /// What is being dragged: groups, or layers (not both); nil for anything else.
        private func dragged(_ info: NSDraggingInfo) -> (groups: [UUID], layers: [UUID])? {
            guard let src = info.draggingSource as? NSOutlineView, src === outline else { return nil }
            let ids = (info.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: Self.memberType).flatMap(UUID.init) }
            let doc = store.document
            let g = ids.filter { doc.groupIndex($0) != nil }, l = ids.filter { doc.indices(ofLayer: $0) != nil }
            guard !ids.isEmpty, g.isEmpty != l.isEmpty else { return nil }
            return (g, l)
        }

        /// The files being dragged in from the Finder (read once for each drag: a drop is proposed at every move).
        private var filesDragged: (drag: Int, files: [URL])?
        private func draggedFiles(_ info: NSDraggingInfo) -> [URL] {
            guard info.draggingSource == nil else { return [] }
            if let f = filesDragged, f.drag == info.draggingSequenceNumber { return f.files }
            let files = DroppedArtwork.files(info)
            filesDragged = (info.draggingSequenceNumber, files)
            return files
        }

        func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
            let it = item as? Item
            let groupCount = groups.count
            func groupRowIndex(_ id: UUID) -> Int { (groups.firstIndex { $0.id == id } ?? 0) + 1 }
            let files = draggedFiles(info)
            if let first = files.first {
                if DroppedArtwork.isIcon(first) {   // opens: the whole list
                    outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
                    return .copy
                }
                let folders = files.allSatisfy(DroppedArtwork.isFolder)
                switch it?.kind {
                case .group(let id)? where folders: outlineView.setDropItem(nil, dropChildIndex: groupRowIndex(id) + 1)
                case .layer(_, let gid)? where folders: outlineView.setDropItem(nil, dropChildIndex: groupRowIndex(gid) + 1)
                case .group?: break   // between its layers, or onto it: its back, as in Icon Composer
                default: retarget()
                }
                return .copy
            }
            guard let what = dragged(info) else { return [] }
            if !what.groups.isEmpty {
                // Groups move among groups (top level; index 0 is the root row).
                switch it?.kind {
                case nil: outlineView.setDropItem(nil, dropChildIndex: index < 0 ? groupCount + 1 : max(1, index))
                case .root?: outlineView.setDropItem(nil, dropChildIndex: 1)
                case .group(let id)?: outlineView.setDropItem(nil, dropChildIndex: groupRowIndex(id) + (index > 0 ? 1 : 0))
                case .layer(_, let gid)?: outlineView.setDropItem(nil, dropChildIndex: groupRowIndex(gid))
                }
                return .move
            }
            retarget()
            return .move

            /// Layers: where they go.
            func retarget() {
                switch it?.kind {
                case nil:   // between groups or below them all: a new group there
                    outlineView.setDropItem(nil, dropChildIndex: index < 0 ? groupCount + 1 : max(1, index))
                case .root?:
                    outlineView.setDropItem(nil, dropChildIndex: 1)
                case .group?:
                    if index < 0 { outlineView.setDropItem(item, dropChildIndex: 0) }   // onto the group: its front
                case .layer(let lid, let gid)?:   // onto a layer: just above it
                    let at = groups.first { $0.id == gid }?.layers.firstIndex { $0.id == lid } ?? 0
                    outlineView.setDropItem(self.item(group: gid), dropChildIndex: at)
                }
            }
        }

        func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
            let it = item as? Item
            let files = draggedFiles(info)
            if !files.isEmpty {
                var place = DroppedArtwork.Place(index: max(0, index - 1))
                if case .group(let gid)? = it?.kind, let group = groups.first(where: { $0.id == gid }) {
                    place = .init(group: gid, layer: index < 0 ? group.layers.count : index)
                }
                return store.drop(files, at: place)
            }
            guard let what = dragged(info) else { return false }
            if !what.groups.isEmpty {
                store.moveGroups(what.groups, toFrontIndex: max(0, index - 1))
                return true
            }
            switch it?.kind {
            case nil:
                store.moveLayersToNewGroup(what.layers, frontIndex: max(0, index - 1))
            case .group(let gid)?:
                store.moveLayers(what.layers, toGroup: gid, frontIndex: max(0, index))
            default:
                return false
            }
            return true
        }

        // MARK: Clicks, keys and the menu

        @objc func doubleClicked(_ sender: Any?) {
            guard let outline, outline.clickedRow >= 0, outline.renamesOnDoubleClick,
                  let it = outline.item(atRow: outline.clickedRow) as? Item else { return }
            switch it.kind {
            case .group(let id), .layer(let id, _): store.renaming = id
            case .root: break
            }
        }

        /// The eye at a row's end (shown on hover): the click hides or shows the item without selecting it.
        func toggleVisibility(row: Int) -> Bool {
            guard let it = outline?.item(atRow: row) as? Item else { return false }
            switch it.kind {
            case .group(let id): if let gi = store.document.groupIndex(id) { store.document.groups[gi].visible.toggle() }
            case .layer(let id, _): store.editLayer(id) { $0.visible.toggle() }
            case .root: return false
            }
            return true
        }

        func isRoot(row: Int) -> Bool { (outline?.item(atRow: row) as? Item)?.kind == .root }
        func kind(row: Int) -> Item.Kind? { (outline?.item(atRow: row) as? Item)?.kind }

        func renameSelected() -> Bool {
            switch store.selection {
            case .group(let id), .layer(let id):
                guard store.renaming == nil, !store.isMultiSelection else { return false }
                store.renaming = id
                return true
            default: return false
            }
        }

        /// Icon Composer's context menu: on a row (selected first, unless it is already among the selection), or below
        /// the rows (the selection's). The root row's has everything off.
        func menu(row: Int) -> NSMenu {
            if row >= 0, let it = outline?.item(atRow: row) as? Item, !store.selectedItems.contains(it.selection) {
                store.selection = it.selection
            }
            let target = store.selection
            let item = target.map { $0 != .canvas } ?? false
            typealias Entry = CanvasMenu.Item
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.addItem(Entry("Cut", enabled: item) { [store] in store.cutSelection() })
            menu.addItem(Entry("Copy", enabled: item) { [store] in store.copySelection() })
            menu.addItem(Entry("Paste", enabled: store.canPasteItem) { [store] in store.pasteItem() })
            menu.addItem(Entry("Duplicate", enabled: item) { [store] in store.duplicateSelection() })
            menu.addItem(.separator())
            menu.addItem(Entry("Delete", enabled: item) { [store] in store.deleteSelection() })
            menu.addItem(.separator())
            menu.addItem(Entry("Copy Style", enabled: item && !store.isMultiSelection) { [store] in store.copyStyle() })
            if let copied = store.copiedStyle {
                menu.addItem(Entry("Paste Style", enabled: Self.pastes(copied, onto: target)) { [store] in store.pasteStyle() })
            }
            if store.canMerge || store.canCombine || store.canConvertTextToShape { menu.addItem(.separator()) }
            if store.canConvertTextToShape {   // TextLayout.swift
                menu.addItem(Entry("Convert to Shape") { [store] in store.convertTextToShape() })
            }
            if store.canMerge {   // Merge Layers (SVGMerge.swift)
                menu.addItem(Entry("Merge Layers") { [store] in store.mergeSelectedLayers() })
            }
            if store.canCombine {   // Combine Shapes ▸ (PathOps.swift)
                let sub = NSMenu()
                sub.autoenablesItems = false
                for op in PathOperation.allCases {
                    if op == .divide { sub.addItem(.separator()) }
                    sub.addItem(Entry(op.title) { [store] in store.combineSelectedLayers(op) })
                }
                let parent = NSMenuItem(title: L("Combine Shapes"), action: nil, keyEquivalent: "")
                parent.submenu = sub
                menu.addItem(parent)
            }
            if case .layer(let id)? = target, !store.isMultiSelection {
                // New Layer from Intersection ▸ the layers this one overlaps (Intersection.swift).
                let partners = store.intersectionPartners(id)
                let sub = NSMenu()
                sub.autoenablesItems = false
                for p in partners { sub.addItem(Entry(p.name) { [store] in store.addIntersection(id, p.id) }) }
                let parent = NSMenuItem(title: L("New Layer from Intersection"), action: nil, keyEquivalent: "")
                parent.submenu = sub
                parent.isEnabled = !partners.isEmpty
                menu.addItem(.separator())
                menu.addItem(parent)
                if store.canSplit {   // Split into Layers ▸ By Element, By Shape, By Color (SVGSplit.swift)
                    let modes = NSMenu()
                    modes.autoenablesItems = false
                    for m in SVGSplit.Mode.allCases { modes.addItem(Entry(m.title) { [store] in store.splitLayer(by: m) }) }
                    let split = NSMenuItem(title: L("Split into Layers"), action: nil, keyEquivalent: "")
                    split.submenu = modes
                    menu.addItem(split)
                }
            }
            return menu
        }

        /// Store.canPasteStyle's rule, for the row the menu is on.
        static func pastes(_ style: CopiedStyle, onto selection: Selection?) -> Bool {
            switch (style, selection) {
            case (.group, .group?), (.group, .layer?), (.layer, .layer?): true
            default: false
            }
        }
    }
}

/// The outline view: Icon Composer's cell and disclosure placement, the eye at a row's end, Return to rename, Delete
/// to remove, and the context menu.
final class MemberOutlineView: NSOutlineView {
    weak var coordinator: SidebarOutline.Coordinator?

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        var f = super.frameOfCell(atColumn: column, row: row)
        let x: CGFloat = switch coordinator?.kind(row: row) {
        case .root?: 17
        case .group?: 38
        case .layer?: 51
        case nil: f.minX
        }
        f.size.width = max(0, bounds.width - (coordinator?.kind(row: row) == .root ? 24 : 16) - x)   // (the root's ends 8 pt sooner)
        f.origin.x = x
        return f
    }

    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        guard case .group? = coordinator?.kind(row: row) else { return .zero }
        let r = rect(ofRow: row)
        return NSRect(x: 25, y: r.minY, width: 13, height: r.height)
    }

    /// Clicks in the rows are the outline view's (selection with ⌘ and ⇧, dragging, the eye, the context menu): the
    /// SwiftUI cells took them first, and their name's double-click gesture made every click a plain one there. Only
    /// a name being edited keeps its clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if let hit, hit is NSText || hit is NSTextField { return hit }
        if let hit, hit !== self, hit.isDescendant(of: self), !(hit is NSButton) { return self }
        return hit
    }

    /// Whether the current double-click renames: both clicks on the same row, without ⌘ or ⇧. A click on one row and
    /// a quick ⌘-click on another (adding it to the selection) came as a double-click and renamed the second row.
    private(set) var renamesOnDoubleClick = true
    private var lastDownRow = -1

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let row = self.row(at: p)
        renamesOnDoubleClick = event.clickCount < 2
            || (row == lastDownRow && event.modifierFlags.intersection([.command, .shift]).isEmpty)
        lastDownRow = row
        // The eye button (20 pt, 4 from the cell's end): toggles without selecting, as Icon Composer's. Every click
        // toggles, quick ones too: a second click within the double-click time (clickCount 2) went on to the outline,
        // whose double-click renamed the row (2026-12-02).
        if row >= 0, event.modifierFlags.intersection([.command, .shift]).isEmpty {
            let cell = frameOfCell(atColumn: 0, row: row)
            if p.x >= cell.maxX - 26, p.x <= cell.maxX - 2, coordinator?.toggleVisibility(row: row) == true { return }
        }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        coordinator?.menu(row: row(at: convert(event.locationInWindow, from: nil)))
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76:   // Return, Enter: rename the selected row
            if coordinator?.renameSelected() == true { return }
        case 51, 117:  // Delete, forward delete
            if let store = coordinator?.store, store.canDelete { store.deleteSelection(); return }
        default: break
        }
        super.keyDown(with: event)
    }
}

// MARK: - Cells

/// The root row: the icon's name.
struct RootCell: View {
    let store: Store
    let title: String

    var body: some View {
        HStack(spacing: 9.5) {   // Icon Composer's root row: the symbol 12 pt at 18.5, the name at 40
            Image(systemName: "app").font(.system(size: 13)).frame(width: 12.5).accessibilityHidden(true)
            Text(title).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.leading, 1.5)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { store.sidebarHover(.canvas, $0) }
    }
}

struct GroupCell: View {
    let store: Store   // actions only
    let group: SidebarState.Group
    let selected: Bool
    let renaming: Bool
    let endRename: (_ byKey: Bool) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "folder")   // 14.5 × 12 pt, as Icon Composer's
                .font(.system(size: 13))
                .frame(width: 14)
                .accessibilityHidden(true)
            RenamableText(name: group.name, requested: renaming, began: { store.renaming = group.id }, ended: endRename) { name in
                if let gi = store.document.groupIndex(group.id) { store.document.groups[gi].name = name }
            }
            .padding(.leading, 9.5)   // the name at 23.5 in the cell (61.5 in the row)
            .opacity(group.visible ? 1 : 0.45)
            Spacer(minLength: 4)
            VisibilityButton(visible: group.visible, shown: hovering || selected) {}
                .allowsHitTesting(false)   // (the outline view takes the click: MemberOutlineView.mouseDown)
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering = $0; store.sidebarHover(.group(group.id), $0) }
    }
}

struct LayerCell: View {
    let store: Store   // actions only
    let layer: SidebarState.Layer
    let selected: Bool
    let renaming: Bool
    let endRename: (_ byKey: Bool) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {   // the thumbnail at 51, the name at 91 (Icon Composer's)
            ThumbnailView(layer: layer.thumb, spot: layer.spot)
                .opacity(layer.visible ? 1 : 0.45)
            RenamableText(name: layer.name, requested: renaming, began: { store.renaming = layer.id }, ended: endRename) { name in
                if let (gi, li) = store.document.indices(ofLayer: layer.id) { store.document.groups[gi].layers[li].name = name }
            }
            .opacity(layer.visible ? 1 : 0.45)
            Spacer(minLength: 4)
            VisibilityButton(visible: layer.visible, shown: hovering || selected) {}
                .allowsHitTesting(false)
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering = $0; store.sidebarHover(.layer(layer.id), $0) }
    }
}
