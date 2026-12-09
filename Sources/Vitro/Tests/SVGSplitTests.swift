import AppKit

extension SelfTest {
    /// `--splitcheck in.icon`: the first SVG image layer split by element in the app (Store), with an edge highlight
    /// on it; then undone. Headless.
    @MainActor static func runSplitCheck(_ input: String) {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { fails += 1 } }
        func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }   // (closes the undo manager's event group)
        guard let doc = try? IconFile.read(URL(fileURLWithPath: input)),
              let source = doc.groups.flatMap(\.layers).first(where: SVGSplit.splittable) else { print("splitcheck: no SVG image layer in \(input)"); exit(3) }
        let store = Store()
        store.document = doc
        store.commitUndo(); spin()
        store.select([.layer(source.id)], primary: .layer(source.id))
        check(store.canSplit, "Split into Layers is offered for “\(source.name)”")
        store.addEdgeHighlight(each: false)
        store.commitUndo(); spin()
        let highlightID = store.document.groups.flatMap(\.layers).first { $0.highlight?.sources == [source.id] }?.id
        check(highlightID != nil, "an edge highlight follows it")
        store.select([.layer(source.id)], primary: .layer(source.id))
        let before = store.document
        store.splitLayer(by: .elements)
        spin()
        let after = store.document
        check(after.indices(ofLayer: source.id) == nil, "the layer is gone")
        let (gi, li) = before.indices(ofLayer: source.id)!
        let parts = Array(after.groups[gi].layers[li..<(li + after.groups[gi].layers.count - before.groups[gi].layers.count + 1)])
        print("parts, bottom to top: " + parts.map(\.name).joined(separator: ", "))
        check(parts.count >= 2, "\(parts.count) parts in its place")
        check(parts.allSatisfy { $0.kind == .image && $0.x == source.x && $0.y == source.y && $0.scale == source.scale && $0.fill == source.fill
            && $0.glass == source.glass && $0.opacity == source.opacity && $0.blendMode == source.blendMode && $0.variants == source.variants },
              "each part is placed and styled as the layer")
        let page = LayerRotation.materialized(source)   // (rotated: the turned page)
        check(parts.allSatisfy { FileManager.default.fileExists(atPath: $0.path) && $0.width == page.width && $0.height == page.height && $0.rotation == nil },
              "each part's file exists, at the layer's page size, not rotated again")
        check(Set(store.selectedLayerIDs) == Set(parts.map(\.id)), "the parts are selected")
        let followed = after.groups.flatMap(\.layers).first { $0.id == highlightID }?.highlight?.sources
        check(followed == parts.map(\.id), "the edge highlight follows the parts")
        store.undo(); spin()
        check(store.document.indices(ofLayer: source.id) != nil && store.document.groups.flatMap(\.layers).count == before.groups.flatMap(\.layers).count,
              "Undo brings the layer back")
        print(fails == 0 ? "all passed" : "\(fails) failed")
        exit(fails == 0 ? 0 : 1)
    }
}
