import AppKit
import CryptoKit
import SwiftUI

extension SelfTest {
    /// `--linkcheck T.icon --linkout folder`: T's SVG layer linked to a copy of its file in `folder`, placed and styled
    /// apart; the file changed, saved and read back, split into its elements in the app (Store), changed again and
    /// watched, an element renamed and one added, a part recolored in Vitro, the file removed. Headless.
    @MainActor static func runLinkCheck(_ input: String, folder: String) {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { fails += 1 } }
        func spin(_ s: Double = 0.02) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        let out = URL(fileURLWithPath: folder)
        let drawn = out.appendingPathComponent("Drawn")
        try? FileManager.default.removeItem(at: drawn)
        try? FileManager.default.createDirectory(at: drawn, withIntermediateDirectories: true)
        guard var doc = try? IconFile.read(URL(fileURLWithPath: input)),
              let art = doc.groups.flatMap(\.layers).first(where: { $0.kind == .image && Rasterizer.isSVG($0.path) }) else { print("linkcheck: no SVG image layer in \(input)"); exit(3) }
        let file = drawn.appendingPathComponent("art.svg")
        try? FileManager.default.copyItem(at: URL(fileURLWithPath: art.path), to: file)
        func change(_ from: String, _ to: String) {
            guard let t = try? String(contentsOf: file, encoding: .utf8), t.contains(from) else { check(false, "the file has \(from)"); return }
            try? t.replacingOccurrences(of: from, with: to).write(to: file, atomically: true, encoding: .utf8)
        }
        func text(_ l: LayerModel?) -> String { l.flatMap { try? String(contentsOfFile: $0.path, encoding: .utf8) } ?? "" }
        func layer(_ d: SceneDocument, _ id: UUID) -> LayerModel? { d.indices(ofLayer: id).map { d.groups[$0.group].layers[$0.layer] } }

        // Linked, placed and styled apart.
        let (gi, li) = doc.indices(ofLayer: art.id)!
        doc.groups[gi].layers[li].x = 470
        doc.groups[gi].layers[li].scale = 0.9
        doc.groups[gi].layers[li].opacity = 0.8
        do { try doc.link(art.id, to: file.path, icon: true) } catch { check(false, "link: \(error)"); exit(1) }
        var l = layer(doc, art.id)!
        check(l.link?.file == file.path && l.path.contains("/Linked/") && LinkedFiles.holds(l), "linked: the layer shows a copy of the file")
        check(doc.refreshLinks().updated.isEmpty, "nothing to refresh while the file is as it was")

        // The file changes.
        change("#34c759", "#ff9500")
        var r = doc.refreshLinks()
        l = layer(doc, art.id)!
        check(r.updated == [art.name] && text(l).contains("#ff9500"), "the file changed: the layer shows it again")
        check(l.x == 470 && l.scale == 0.9 && l.opacity == 0.8 && l.glass == art.glass && l.fill == art.fill, "its place and style stay")
        check(doc.refreshLinks().updated.isEmpty, "refreshed once")

        // Saved and read back; the file changes meanwhile.
        let saved = out.appendingPathComponent("Linked.icon")
        try? FileManager.default.removeItem(at: saved)
        do { try IconFile.write(doc, to: saved) } catch { check(false, "write: \(error)") }
        guard var back = try? IconFile.read(saved) else { check(false, "read back"); exit(1) }
        let bl = layer(back, art.id) ?? back.groups.flatMap(\.layers).first { $0.link != nil }
        check(bl?.link?.file == file.path && bl?.link?.stamp == l.link?.stamp && bl.map(LinkedFiles.holds) == true, "read back: still linked")
        let plain = try? IconFile.read(saved, plain: true)
        check(plain?.groups.flatMap(\.layers).allSatisfy { $0.link == nil } == true, "Icon Composer's reading: a plain image layer")
        change("#ffcc00", "#5ac8fa")
        r = back.refreshLinks()
        check(r.updated.count == 1 && text(back.groups.flatMap(\.layers).first { $0.link != nil }).contains("#5ac8fa"), "read back, the file changed: shown again")

        // Split in the app: each part follows its piece by name.
        let store = Store()
        store.document = back
        store.commitUndo(); spin()
        let source = back.groups.flatMap(\.layers).first { $0.link != nil }!
        store.select([.layer(source.id)], primary: .layer(source.id))
        store.splitLayer(by: .elements)
        spin()
        let parts = store.document.groups.flatMap(\.layers).filter { $0.link?.part != nil }
        print("parts: " + parts.map { "\($0.name) ← \($0.link!.part!)" }.joined(separator: ", "))
        check(parts.count == 4 && Set(parts.compactMap(\.link?.part)) == ["sun", "ring", "leaves", "stroke"] && parts.allSatisfy { $0.link?.mode == .elements },
              "split: four parts, each following its element by name")
        func part(_ name: String) -> LayerModel? { store.document.groups.flatMap(\.layers).first { $0.link?.part == name } }
        let sunBefore = text(part("sun")), ringBefore = text(part("ring")), sunPath = part("sun")?.path

        // Watched: the ring's color changes in the file.
        change("fill=\"#007aff\" fill-rule", "fill=\"#af52de\" fill-rule")
        spin(1.6)
        check(text(part("ring")).contains("#af52de") && !ringBefore.contains("#af52de"), "watched: the ring part shows the new color")
        check(text(part("sun")) == sunBefore && text(part("stroke")).contains("#007aff") && part("sun")?.path == sunPath, "the other parts are as they were (the same files)")
        check(parts.allSatisfy { p in layer(store.document, p.id).map { $0.x == p.x && $0.scale == p.scale && $0.opacity == p.opacity } == true }, "every part stays where it was")
        store.undo(); spin()
        check(text(part("ring")) == ringBefore, "Undo: the ring as it was")
        store.redo(); spin()

        // An element renamed, one added.
        change("id=\"leaves\"", "id=\"foliage\"")
        change("</svg>", "  <circle id=\"dot\" cx=\"500\" cy=\"120\" r=\"20\" fill=\"#ff2d55\"/>\n</svg>")
        let leavesBefore = text(part("leaves"))
        let report = store.refreshLinkedLayers(only: nil)
        print(report.lines.joined(separator: "\n"))
        check(report.missingParts.count == 1 && report.missingParts[0].contains("leaves") && text(part("leaves")) == leavesBefore,
              "a renamed element: its part stays as it was, reported")
        check(report.newParts.count == 1 && report.newParts[0].contains("foliage") && report.newParts[0].contains("dot"), "new pieces reported")
        check(part("leaves").map { store.linkProblems[$0.id] != nil } == true, "the inspector notes it")

        // Edited in Vitro: the link ends.
        if let sun = part("sun") {
            let c = SVGEdit.colors(of: sun.path)
            if let first = c.first { store.recolorSVG(sun.id, from: first.color, at: 0, to: RGBA(r: 0.2, g: 0.2, b: 0.2)) }
            spin()
            check(layer(store.document, sun.id)?.link == nil && layer(store.document, sun.id)?.path != sun.path, "recolored in Vitro: no longer follows the file")
        } else { check(false, "the sun part") }

        // Saved with its parts, then the file gone.
        let partsFile = out.appendingPathComponent("Parts.icon")
        try? FileManager.default.removeItem(at: partsFile)
        _ = try? IconFile.write(store.document, to: partsFile)
        let reread = try? IconFile.read(partsFile)
        check(reread?.groups.flatMap(\.layers).filter { $0.link?.part != nil }.count == 3, "saved and read back: three parts still follow")
        try? FileManager.default.removeItem(at: file)
        let gone = store.refreshLinkedLayers(only: nil)
        check(gone.missingFiles.count == 3 && gone.updated.isEmpty, "the file removed: reported, the layers stay")
        try? FileManager.default.copyItem(at: URL(fileURLWithPath: art.path), to: file)   // (for the command line check)
        print(fails == 0 ? "all passed" : "\(fails) failed")
        exit(fails == 0 ? 0 : 1)
    }
}
