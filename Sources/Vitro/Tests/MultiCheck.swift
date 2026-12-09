import AppKit

/// VITRO_MULTICHECK=x.icon (with the app's window up, e.g. `--stay`): several selected, through the Store as the
/// sidebar, canvas and inspector drive it (MultiSelection.swift): what the inspector shows and which values it marks
/// as differing, an edit to them all, the arrow keys, dragging into a new group and undo, Duplicate, Copy and Paste,
/// Delete. Prints PASS or FAIL per check, then quits. (A path in the arguments keeps SwiftUI from opening the window.)
@MainActor
enum MultiCheck {
    static func run(_ store: Store) async {
        // Each step its own turn of the run loop, as clicks are: the undo manager groups what one turn does.
        func pause() async { try? await Task.sleep(nanoseconds: 150_000_000) }
        guard let path = LaunchEnvironment.values["VITRO_MULTICHECK"], let doc = try? IconFile.read(URL(fileURLWithPath: path)) else { return }
        store.asksAboutChanges = false
        store.document = doc
        store.commitUndo()
        var failed = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { failed += 1 }
            print("\(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : ": " + detail)"); fflush(stdout)
        }
        func layer(_ name: String) -> LayerModel? { store.document.groups.flatMap(\.layers).first { $0.name == name } }
        guard let a = layer("8.arrow"), let b = layer("7.blue.puck") else { print("FAIL needs Maps (8.arrow, 7.blue.puck)"); exit(1) }

        // Two layers: the inspector's content, and what differs.
        store.select([.layer(a.id), .layer(b.id)], primary: .layer(a.id))
        store.syncPanels()
        if case .layers(let ls, _, _) = store.inspectorState.value {
            let mixed = MixedValues.of(ls, fields: LayerSections.fields)
            check("two layers in the inspector", ls.map(\.id) == [a.id, b.id])
            print("   differ: \(mixed.keys.sorted().joined(separator: ", "))")
            check("their fills' kinds differ, their opacity not", mixed("fill.kind") && !mixed("opacity"))
            check("x the same, y not (Icon Composer: x 0, y --)", !mixed("position.x") && mixed("position.y"))
        } else { check("two layers in the inspector", false, "\(store.inspectorState.value)") }

        // An edit to both (the binder the inspector's Opacity field uses); the arrow's own Dark value stays.
        let darkBefore = layer("8.arrow")?.variants?.overrides("opacity").first { $0.variant == "dark" }?.value
        LayerBinder(ids: [a.id, b.id], store: store)(\.opacity, a.opacity).wrappedValue = 0.5
        await pause()
        check("Opacity set on both", layer("8.arrow")?.opacity == 0.5 && layer("7.blue.puck")?.opacity == 0.5)
        check("the arrow's Dark opacity kept", layer("8.arrow")?.variants?.overrides("opacity").first { $0.variant == "dark" }?.value == darkBefore)

        // The arrow keys.
        let ax = layer("8.arrow")!.x, bx = layer("7.blue.puck")!.x
        store.nudge(3, 0)
        await pause()
        check("arrow keys move both", layer("8.arrow")!.x == ax + 3 && layer("7.blue.puck")!.x == bx + 3)

        // Dragged below the groups: a new group with the settings of the one they came from; undo puts them back.
        store.commitUndo()
        let groupsBefore = store.document.groups.count
        let source = store.document.groups[store.document.indices(ofLayer: a.id)!.group]
        store.moveLayersToNewGroup([a.id, b.id], frontIndex: groupsBefore)
        await pause()
        let made = store.document.groups[0]
        check("new group at the back holds both", store.document.groups.count == groupsBefore + 1 && Set(made.layers.map(\.id)) == [a.id, b.id])
        check("new group copies the source group's settings", made.shadow == source.shadow && made.shadowOpacity == source.shadowOpacity
              && made.specular == source.specular && made.individualLighting == source.individualLighting && made.variants == source.variants)
        check("they stay selected", Set(store.selectedLayerIDs) == [a.id, b.id])
        store.undo()
        await pause()
        check("undo puts them back", store.document.groups.count == groupsBefore && store.document.indices(ofLayer: a.id)?.group == groupsBefore - 1)

        // Duplicate, Copy and Paste, Delete.
        store.select([.layer(a.id), .layer(b.id)], primary: .layer(a.id))
        let count = { store.document.groups.flatMap(\.layers).count }
        let n0 = count()
        store.duplicateSelection()
        await pause()
        check("Duplicate copies both and selects the copies", count() == n0 + 2 && store.selectedLayerIDs.count == 2 && !store.selectedLayerIDs.contains(a.id))
        store.copySelection()
        store.pasteItem()
        await pause()
        check("Copy and Paste give two more, selected", count() == n0 + 4 && store.selectedLayerIDs.count == 2)
        store.deleteSelection()
        await pause()
        check("Delete removes both", count() == n0 + 2)

        // A group and a layer: only what they share; two groups: the group inspector.
        guard store.document.groups.count >= 2 else { print("FAIL fewer than two groups left"); exit(1) }
        let g0 = store.document.groups[0].id, g1 = store.document.groups[1].id
        store.select([.group(g0), .layer(a.id)], primary: .group(g0))
        store.syncPanels()
        if case .items(let ls, let gs, _) = store.inspectorState.value { check("group and layer: shared rows", ls.count == 1 && gs.count == 1) }
        else { check("group and layer: shared rows", false, "\(store.inspectorState.value)") }
        store.select([.group(g0), .group(g1)], primary: .group(g0))
        store.syncPanels()
        if case .groups(let gs, _, _, _, _) = store.inspectorState.value {
            let mixed = MixedValues.of(gs, fields: GroupSections.fields)
            check("two groups in the inspector", gs.count == 2)
            print("   differ: \(mixed.keys.sorted().joined(separator: ", "))")
        } else { check("two groups in the inspector", false, "\(store.inspectorState.value)") }
        // The canvas is selected only alone.
        store.select([.canvas, .layer(a.id)], primary: .canvas)
        check("the canvas is not selected with others", store.selectedItems == [.layer(a.id)])

        print(failed == 0 ? "multicheck: all passed" : "multicheck: \(failed) failed"); fflush(stdout)
        exit(failed == 0 ? 0 : 1)
    }
}
