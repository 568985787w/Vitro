import AppKit

extension SelfTest {
    /// `--svgeditcheck T.icon --other I.icon --svgeditout folder [--noglass]`: the first SVG image layer of T recolored,
    /// an element deleted (and undone), one extracted; T split by element and merged back; T's and I's SVG layers and a
    /// shape merged. Writes each before/after pair as icons into the folder for render comparisons. Headless.
    @MainActor static func runSVGEditCheck(_ input: String, other: String, folder: String) {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { fails += 1 } }
        func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let out = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let noGlass = arguments.contains("--noglass")
        func read(_ p: String) -> SceneDocument {
            guard var d = try? IconFile.read(URL(fileURLWithPath: p)) else { print("svgeditcheck: cannot read \(p)"); exit(3) }
            if noGlass { for g in d.groups.indices { for l in d.groups[g].layers.indices { d.groups[g].layers[l].glass = false } } }
            return d
        }
        func save(_ d: SceneDocument, _ name: String) {
            let url = out.appendingPathComponent(name + ".icon")
            try? FileManager.default.removeItem(at: url)
            do { try IconFile.write(d, to: url) } catch { check(false, "write \(name): \(error)") }
        }
        let doc = read(input)
        guard let source = doc.groups.flatMap(\.layers).first(where: SVGSplit.splittable) else { print("svgeditcheck: no SVG image layer"); exit(3) }
        save(doc, "Original")
        let store = Store()
        store.document = doc
        store.commitUndo(); spin()

        // Colors.
        let before = SVGEdit.colors(of: source.path).map { ICExport.hex($0.color) }
        print("colors: " + before.joined(separator: " "))
        check(before.count >= 2, "the SVG's colors are listed")
        let k = before.count - 1
        let from = SVGEdit.colors(of: source.path)[k].color, to = RGBA(r: 1, g: 0.584, b: 0)
        store.recolorSVG(source.id, from: from, at: k, to: to)
        store.commitUndo(); spin()
        let recolored = store.document.groups.flatMap(\.layers).first { $0.id == source.id }!
        let after = SVGEdit.colors(of: recolored.path).map { ICExport.hex($0.color) }
        check(recolored.path != source.path && after.contains("#FF9500") && !after.contains(ICExport.hex(from)) && after.count == before.count,
              "recolored \(ICExport.hex(from)) → #FF9500: " + after.joined(separator: " "))
        save(store.document, "Recolored")
        store.undo(); spin()
        // The swatch still remembers #FF9500, which Undo took away: its color in the file as it is now changes.
        store.recolorSVG(source.id, from: to, at: k, to: RGBA(r: 0.345, g: 0.337, b: 0.839))
        store.commitUndo(); spin()
        let again = SVGEdit.colors(of: store.document.groups.flatMap(\.layers).first { $0.id == source.id }!.path).map { ICExport.hex($0.color) }
        check(again.contains("#5856D6") && !again.contains(ICExport.hex(from)), "after Undo the swatch recolors \(ICExport.hex(from)) again: " + again.joined(separator: " "))
        store.undo(); spin()
        // The colors are shown while the fill leaves them showing somewhere.
        var filled = source
        filled.fill = Fill(kind: .solid, color: .white)
        filled.variants = nil
        check(SVGEdit.showsOwnColors(source) == [.automatic, .none].contains(source.fill.kind) && !SVGEdit.showsOwnColors(filled), "a solid fill hides the colors")
        filled.variants = StyleVariants(specialized: ["dark": ["fill": .fill(Fill(kind: .automatic))]])
        check(SVGEdit.showsOwnColors(filled), "an Automatic fill in Dark shows them")
        // A cut drops the paints only what it took used.
        let paints = Array(##"<svg><defs><linearGradient id="a" href="#b"/><linearGradient id="b"><stop stop-color="red"/></linearGradient><linearGradient id="c"/></defs><rect fill="url(#c)"/></svg>"##.utf8)
        let pruned = String(decoding: SVGSplit.withoutUnusedPaints(paints), as: UTF8.self)
        check(!pruned.contains("id=\"a\"") && !pruned.contains("id=\"b\"") && pruned.contains("id=\"c\""), "unused paints dropped, chains too: " + pruned)

        // Elements: delete (undone), extract.
        let names = SVGEdit.elements(of: source.path)
        print("elements: " + names.joined(separator: ", "))
        store.deleteSVGElement(names.count - 1, of: source.id); spin()
        let cut = store.document.groups.flatMap(\.layers).first { $0.id == source.id }!
        check(SVGEdit.elements(of: cut.path) == Array(names.dropLast()), "deleted “\(names.last!)”")
        store.undo(); spin()
        check(store.document.groups.flatMap(\.layers).first { $0.id == source.id }?.path == source.path, "Undo brings it back")
        store.extractSVGElement(0, of: source.id); spin()
        let layersNow = store.document.groups.flatMap(\.layers)
        check(layersNow.count == doc.groups.flatMap(\.layers).count + 1 && layersNow.contains { $0.name == names[0] }, "extracted “\(names[0])” to a layer")
        save(store.document, "Extracted")
        if let part = layersNow.first(where: { $0.name == names[0] }), let rest = layersNow.first(where: { $0.id == source.id }) {
            let p = Set(SVGEdit.colors(of: part.path).map { ICExport.hex($0.color) }), r = Set(SVGEdit.colors(of: rest.path).map { ICExport.hex($0.color) })
            print("colors: extracted " + p.sorted().joined(separator: " ") + ", the rest " + r.sorted().joined(separator: " "))
            check(p.union(r) == Set(before) && r.count < before.count, "the rest lists only the colors it still draws")
            // Merged back, they are named after the file again.
            var back = store.document
            if let id = (try? back.mergeLayers([part.id, rest.id]))?.id {
                let m = back.groups.flatMap(\.layers).first { $0.id == id }!
                let stem = URL(fileURLWithPath: source.path).deletingPathExtension().lastPathComponent
                check(m.name == stem && URL(fileURLWithPath: m.path).lastPathComponent == stem + ".svg", "merged back as “\(m.name)”")
            } else { check(false, "merge the extracted element back") }
        }

        // Split by element, then merged back.
        var split = doc
        guard let parts = try? split.splitLayer(source.id, by: .elements).ids else { print("FAIL split"); exit(1) }
        save(split, "Split")
        do {
            let (id, notes) = try split.mergeLayers(parts)
            check(notes.isEmpty, "merged back without notes \(notes)")
            let name = split.groups.flatMap(\.layers).first { $0.id == id }?.name ?? ""
            check(name == URL(fileURLWithPath: source.path).deletingPathExtension().lastPathComponent, "the split parts merged back as “\(name)”")
            save(split, "Remerged")
        } catch { check(false, "merge back: \(error.localizedDescription)") }

        // Two files and a shape, placed apart, merged.
        var mixed = doc
        let otherDoc = read(other)
        if let gi = mixed.groups.firstIndex(where: { $0.layers.contains { $0.id == source.id } }),
           var o = otherDoc.groups.flatMap(\.layers).first(where: SVGSplit.splittable) {
            o.id = UUID(); o.x += 180; o.y -= 120; o.scale *= 0.6
            var shape = LayerModel(name: "Bar", kind: .shape, x: 512, y: 820, width: 500, height: 90, radius: 45)
            shape.fill = Fill(kind: .solid, color: RGBA(r: 0.2, g: 0.7, b: 0.4))
            shape.glass = !noGlass
            mixed.groups[gi].layers += [o, shape]
            save(mixed, "Mixed")
            do {
                let ids = mixed.groups[gi].layers.filter { SVGMerge.mergeable($0) }.map(\.id)
                let (id, notes) = try mixed.mergeLayers(ids)
                for n in notes { print("note: " + n) }
                let m = mixed.groups[gi].layers.first { $0.id == id }!
                let text = (try? String(contentsOfFile: m.path, encoding: .utf8)) ?? ""
                check(text.contains("m1-") && text.contains("m2-"), "ids and classes prefixed per layer")
                check(mixed.groups[gi].layers.filter { SVGMerge.mergeable($0) }.count == 1, "one SVG layer left in the group")
                save(mixed, "MixedMerged")
            } catch { check(false, "merge mixed: \(error.localizedDescription)") }
        }
        print(fails == 0 ? "all passed" : "\(fails) failed")
        exit(fails == 0 ? 0 : 1)
    }
}
