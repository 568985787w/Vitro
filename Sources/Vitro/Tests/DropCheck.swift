import AppKit

/// --dropcheck: files dropped on the canvas and in the sidebar make the layers and groups Icon Composer makes of them
/// (its results, 2026-12-23: a copy of it given the same drops), leave the background alone, are one undo step and are
/// saved. In its own window, on files it makes and removes.
extension SelfTest {
    @MainActor static func runDropCheck(_ store: Store) {
        setvbuf(stdout, nil, _IOLBF, 0)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dropcheck-\(ProcessInfo.processInfo.processIdentifier)")
        for name in ["1-circle.svg", "2-bar.svg", "10-ten.svg", "aa.svg", "Folder/a.svg", "Folder/b.svg", "Folder2/c.svg", "Nest/x.svg", "Nest/Sub/y.svg",
                     "Empty/notes.txt", "notes.txt", "base/top1.svg", "base/top2.svg", "base/bottom1.svg", "base/bottom2.svg"] {
            let file = folder.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? #"<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024"><circle cx="512" cy="512" r="300" fill="red"/></svg>"#
                .write(to: file, atomically: true, encoding: .utf8)
        }
        var failed = false
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { failed = true }
            print(ok ? "ok" : "FAIL", name, detail)
        }
        func outline(_ d: SceneDocument) -> String {
            d.groups.reversed().map { "\($0.name)[" + $0.layers.reversed().map(\.name).joined(separator: " ") + "]" }.joined(separator: " ")
        }
        func find<V: NSView>(_ v: NSView, _: V.Type) -> V? { (v as? V) ?? v.subviews.lazy.compactMap { find($0, V.self) }.first }

        let empty = IconFile.newDocument()
        var icon = empty
        for name in ["bottom", "top"] {
            icon.groups.append(GroupModel(name: name.capitalized, layers: [2, 1].map { k in
                empty.imageLayer(folder.appendingPathComponent("base/\(name)\(k).svg").path, name: "\(name)\(k)", icon: true)
            }))
        }
        var scene = icon
        scene.icon = nil

        enum Spot { case canvas(selected: Int?), row(Int, Double) }   // rows as the sidebar lists them, 0 the icon's; 99 below them
        struct Case { var name: String, document: SceneDocument, spot: Spot, files: [String], expected: String, background = false }
        let rest = "Top[top1 top2] Bottom[bottom1 bottom2]"
        let cases = [
            Case(name: "canvas, a file", document: icon, spot: .canvas(selected: nil), files: ["1-circle.svg"], expected: "Top[1-circle top1 top2] Bottom[bottom1 bottom2]"),
            Case(name: "canvas, sorted by name", document: icon, spot: .canvas(selected: nil), files: ["10-ten.svg", "1-circle.svg", "2-bar.svg"],
                 expected: "Top[10-ten 2-bar 1-circle top1 top2] Bottom[bottom1 bottom2]"),
            Case(name: "canvas, a group selected", document: icon, spot: .canvas(selected: 4), files: ["1-circle.svg", "2-bar.svg"],
                 expected: "Top[top1 top2] Bottom[2-bar 1-circle bottom1 bottom2]"),
            Case(name: "canvas, a layer selected", document: icon, spot: .canvas(selected: 6), files: ["1-circle.svg", "2-bar.svg"],
                 expected: "Top[top1 top2] Bottom[bottom1 2-bar 1-circle bottom2]"),
            Case(name: "canvas, a folder", document: icon, spot: .canvas(selected: nil), files: ["Folder"], expected: "Folder[b a] \(rest)"),
            Case(name: "canvas, two folders", document: icon, spot: .canvas(selected: nil), files: ["Folder", "Folder2"], expected: "Folder2[c] Folder[b a] \(rest)"),
            Case(name: "canvas, a folder in a folder", document: icon, spot: .canvas(selected: nil), files: ["Nest"], expected: "Sub[y] Nest[x] \(rest)"),
            Case(name: "canvas, a folder, a group selected", document: icon, spot: .canvas(selected: 4), files: ["Folder"],
                 expected: "Top[top1 top2] Folder[b a] Bottom[bottom1 bottom2]"),
            Case(name: "canvas, a folder, a layer selected", document: icon, spot: .canvas(selected: 5), files: ["Folder"],
                 expected: "Top[top1 top2] Folder[b a] Bottom[bottom1 bottom2]"),
            Case(name: "canvas, a folder and a file", document: icon, spot: .canvas(selected: nil), files: ["Folder", "aa.svg"],
                 expected: "Top[b aa a top1 top2] Bottom[bottom1 bottom2]"),
            Case(name: "canvas, a text file too", document: icon, spot: .canvas(selected: nil), files: ["notes.txt", "1-circle.svg"],
                 expected: "Top[1-circle top1 top2] Bottom[bottom1 bottom2]"),
            Case(name: "canvas, only a text file", document: icon, spot: .canvas(selected: nil), files: ["notes.txt"], expected: rest),
            Case(name: "canvas, a folder without pictures", document: icon, spot: .canvas(selected: nil), files: ["Empty"], expected: rest),
            Case(name: "empty icon, canvas", document: empty, spot: .canvas(selected: nil), files: ["1-circle.svg", "2-bar.svg"], expected: "Group[2-bar 1-circle]"),
            Case(name: "empty icon, canvas, a folder", document: empty, spot: .canvas(selected: nil), files: ["Folder"], expected: "Folder[b a]"),
            Case(name: "empty icon, canvas, a folder and a file", document: empty, spot: .canvas(selected: nil), files: ["Folder", "1-circle.svg"], expected: "Group[b a 1-circle]"),
            Case(name: "empty icon, sidebar", document: empty, spot: .row(99, 0.5), files: ["1-circle.svg", "2-bar.svg"], expected: "Group[2-bar 1-circle]"),
            Case(name: "sidebar, onto a group", document: icon, spot: .row(4, 0.5), files: ["1-circle.svg", "2-bar.svg"],
                 expected: "Top[top1 top2] Bottom[bottom1 bottom2 2-bar 1-circle]"),
            Case(name: "sidebar, between layers", document: icon, spot: .row(6, 0.05), files: ["1-circle.svg", "2-bar.svg"],
                 expected: "Top[top1 top2] Bottom[bottom1 2-bar 1-circle bottom2]"),
            Case(name: "sidebar, onto a layer", document: icon, spot: .row(6, 0.5), files: ["1-circle.svg"], expected: "Top[top1 top2] Bottom[bottom1 1-circle bottom2]"),
            Case(name: "sidebar, below the groups", document: icon, spot: .row(99, 0.5), files: ["1-circle.svg", "2-bar.svg"], expected: "\(rest) Group[2-bar 1-circle]"),
            Case(name: "sidebar, onto the icon", document: icon, spot: .row(0, 0.5), files: ["1-circle.svg"], expected: "Group[1-circle] \(rest)"),
            Case(name: "sidebar, a folder onto a group", document: icon, spot: .row(1, 0.5), files: ["Folder"],
                 expected: "Top[top1 top2] Folder[b a] Bottom[bottom1 bottom2]"),
            Case(name: "sidebar, a folder between layers", document: icon, spot: .row(6, 0.05), files: ["Folder"], expected: "\(rest) Folder[b a]"),
            Case(name: "sidebar, a folder below the groups", document: icon, spot: .row(99, 0.5), files: ["Folder"], expected: "\(rest) Folder[b a]"),
            Case(name: "sidebar, a folder onto the icon", document: icon, spot: .row(0, 0.5), files: ["Folder"], expected: "Folder[b a] \(rest)"),
            Case(name: "scene, canvas", document: scene, spot: .canvas(selected: nil), files: ["1-circle.svg"], expected: rest, background: true),
            Case(name: "scene, sidebar", document: scene, spot: .row(4, 0.5), files: ["1-circle.svg"], expected: "Top[top1 top2] Bottom[bottom1 bottom2 1-circle]"),
        ]

        /// An undo step ends with the event it was made in, and here there are none.
        func endEvent() async {
            if let e = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                NSApp.postEvent(e, atStart: false)
            }
            try? await Task.sleep(for: .seconds(0.05))
        }
        Task { @MainActor in
            for c in cases {
                store.document = c.document
                store.commitUndo()
                store.expanded = Set(c.document.groups.map(\.id))
                let rows = [Selection.canvas] + c.document.groups.reversed().flatMap { g in [.group(g.id)] + g.layers.reversed().map { .layer($0.id) } }
                if case .canvas(let k?) = c.spot { store.select([rows[k]], primary: nil) } else { store.select([], primary: nil) }
                await endEvent()
                try? await Task.sleep(for: .seconds(0.35))   // (the sidebar follows)
                guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView.flatMap { find($0, MemberOutlineView.self) } != nil }),
                      let list = window.contentView.flatMap({ find($0, MemberOutlineView.self) }), let canvas = window.contentView.flatMap({ find($0, CanvasNSView.self) }) else {
                    check(c.name, false, "no window"); break
                }
                if list.numberOfRows != rows.count { check(c.name, false, "\(list.numberOfRows) rows in the sidebar, not \(rows.count)"); continue }
                let drag = FinderDrag(c.files.map(folder.appendingPathComponent), over: window)
                let target: NSView
                switch c.spot {
                case .canvas: target = canvas
                case .row(let r, let part):
                    target = list
                    let rect = r < rows.count ? list.rect(ofRow: r) : list.rect(ofRow: rows.count - 1).offsetBy(dx: 0, dy: 90)
                    drag.draggingLocation = list.convert(NSPoint(x: 90, y: rect.minY + rect.height * part), to: nil)
                }
                var takes = target.draggingEntered(drag)
                if target === list { takes = target.draggingUpdated(drag) }
                if takes == [] { target.draggingExited(drag) } else if target.prepareForDragOperation(drag) {
                    _ = target.performDragOperation(drag)
                    target.concludeDragOperation(drag)
                }
                let d = store.document
                let old = Set(rows)
                let made = d.groups.reversed().flatMap { g in old.contains(.group(g.id)) || !c.files.allSatisfy { !$0.contains(".") }
                    ? g.layers.reversed().map { Selection.layer($0.id) }.filter { !old.contains($0) } : [.group(g.id)] }
                check(c.name, outline(d) == c.expected, outline(d) + (outline(d) == c.expected ? "" : ", not \(c.expected)"))
                if c.background { check("\(c.name): the background", d.background.kind == .image); continue }
                check("\(c.name): the background is left alone", d.background == c.document.background)
                if made.isEmpty { continue }
                check("\(c.name): what was added is selected", Set(store.selectedItems) == Set(made))
                if d.icon != nil {
                    let file = folder.appendingPathComponent("saved.icon")
                    try? FileManager.default.removeItem(at: file)
                    let read = (try? IconFile.write(d, to: file)).flatMap { _ in try? IconFile.read(file) }
                    check("\(c.name): saved", read.map(outline) == c.expected && read?.background.kind == c.document.background.kind)
                }
                await endEvent()
                store.undo()
                check("\(c.name): one undo step", outline(store.document) == outline(c.document), outline(store.document))
            }
            try? FileManager.default.removeItem(at: folder)
            exit(failed ? 1 : 0)
        }
    }

    /// A drag of files from the Finder, as a view is told of it.
    @MainActor private final class FinderDrag: NSObject, NSDraggingInfo {
        private static var drags = 100_000
        let draggingPasteboard = NSPasteboard.withUniqueName()
        let draggingSequenceNumber: Int
        weak var draggingDestinationWindow: NSWindow?
        var draggingLocation = NSPoint.zero
        var draggingFormation = NSDraggingFormation.default, animatesToDestination = false, numberOfValidItemsForDrop = 0
        var draggingSourceOperationMask: NSDragOperation { .every }
        var draggedImageLocation: NSPoint { draggingLocation }
        nonisolated var draggedImage: NSImage? { nil }
        var draggingSource: Any? { nil }
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }

        init(_ files: [URL], over window: NSWindow) {
            Self.drags += 1
            draggingSequenceNumber = Self.drags
            draggingDestinationWindow = window
            draggingLocation = NSPoint(x: window.frame.width / 2, y: window.frame.height / 2)
            super.init()
            draggingPasteboard.writeObjects(files.map { ($0 as NSURL).fileReferenceURL() as NSURL? ?? $0 as NSURL })   // (as the Finder gives them)
        }
        func slideDraggedImage(to screenPoint: NSPoint) {}
        func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                    using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
        func resetSpringLoading() {}
    }
}
