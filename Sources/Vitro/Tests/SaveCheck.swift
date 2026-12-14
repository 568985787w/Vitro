import AppKit

/// What a save must never do: lose a picture, leave half an icon, or go over another app's changes unasked.
extension SelfTest {
    /// `--savecheck folder`. Headless.
    @MainActor static func runSaveCheck(folder: String) {
        let b = Bench(folder, "save"), fm = FileManager.default
        func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        func bytes(_ path: String) -> Data? { try? Data(contentsOf: URL(fileURLWithPath: path)) }
        /// A picture of its own content at `name` (folders made).
        func png(_ name: String, _ red: CGFloat) -> URL {
            let url = b.file(name), ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(srgbRed: red, green: 0.4, blue: 0.2, alpha: 1))
            ctx.fill(CGRect(x: 4, y: 4, width: 56, height: 56))
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = Rasterizer.writePNG(ctx.makeImage()!, to: url)
            return url
        }
        func svg(_ name: String, _ color: String) -> URL {
            let url = b.file(name)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Bench.svg("<circle cx=\"200\" cy=\"200\" r=\"150\" fill=\"\(color)\"/>", 400).write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        func layers(_ icon: String) -> [LayerModel] { ((try? IconFile.read(b.file(icon)))?.groups ?? []).flatMap(\.layers) }
        /// How many layers of the icon show exactly `file`.
        func showing(_ icon: String, _ file: URL) -> Int { let d = bytes(file.path); return layers(icon).filter { $0.kind == .image && d != nil && bytes($0.path) == d }.count }
        /// Every image icon.json names is in Assets, spelled so.
        func complete(_ icon: String) -> Bool {
            let named = (b.root(icon)["groups"] as? [[String: Any]] ?? []).flatMap { $0["layers"] as? [[String: Any]] ?? [] }.compactMap { $0["image-name"] as? String }
            return !named.isEmpty && Set(named).isSubset(of: b.assets(icon))
        }
        /// Files and their contents, to see that nothing changed.
        func snapshot(_ icon: String) -> [String: Data] {
            var out: [String: Data] = [:]
            for f in fm.enumerator(atPath: b.file(icon).path)?.compactMap({ $0 as? String }) ?? [] { out[f] = bytes(b.file(icon).appendingPathComponent(f).path) ?? Data() }
            return out
        }
        func copy(_ icon: String, _ name: String) -> URL { try? fm.copyItem(at: b.file(icon), to: b.file(name)); return b.file(name) }

        let red = png("one/tex.png", 1), blue = png("two/tex.png", 0.1), upper = png("three/Tex.png", 0.5)
        let logo = svg("one/logo.svg", "#FF0000"), logo2 = svg("two/logo.svg", "#0000FF"), logoUpper = svg("three/Logo.svg", "#00FF00")
        b.vitro("new", "-o", "Base.icon", "--group", "G=one/logo.svg")
        b.vitro("new", "-o", "BaseP.icon", "--group", "G=one/tex.png")

        // Names.
        for side in ["--front", "--back"] {
            let n = "case\(side).icon"
            _ = copy("Base.icon", n)
            let r = b.vitro("add", n, "three/Logo.svg", "--group", "G", side, "--in-place")
            b.check(r.code == 0 && showing(n, logo) == 1 && showing(n, logoUpper) == 1 && complete(n), "Logo.svg added \(side) beside logo.svg: both kept (\(b.assets(n).sorted().joined(separator: ", ")))")
        }
        b.vitro("new", "-o", "Both.icon", "--group", "G=one/logo.svg,three/Logo.svg")
        b.check(showing("Both.icon", logo) == 1 && showing("Both.icon", logoUpper) == 1 && complete("Both.icon"), "a new icon with logo.svg and Logo.svg")
        _ = copy("Base.icon", "Text.icon")
        b.vitro("draw", "Text.icon", "text", "text=Hi", "--group", "G", "--name", "Logo", "--in-place")
        b.check(showing("Text.icon", logo) == 1 && complete("Text.icon") && b.assets("Text.icon").count == 2, "a text named Logo leaves logo.svg alone")
        _ = copy("Base.icon", "Shape.icon")
        b.vitro("draw", "Shape.icon", "ellipse", "--group", "G", "--name", "Circle", "--in-place")
        b.check(complete("Shape.icon"), "a drawn Circle")
        if var doc = try? IconFile.read(b.file("Shape.icon")), let li = doc.groups[0].layers.firstIndex(where: { $0.kind != .image }) {
            doc.groups[0].layers[li].name = "circle"
            _ = try? IconFile.write(doc, to: b.file("Shape.icon"))
            b.check(b.assets("Shape.icon").contains("circle.svg") && !b.assets("Shape.icon").contains("Circle.svg") && complete("Shape.icon"), "renamed circle: its file is there under the new name")
        } else { b.check(false, "no drawn layer to rename") }

        // Pictures of fills.
        _ = copy("Base.icon", "Fill.icon")
        b.vitro("set", "Fill.icon", "--layer", "logo", "fill=image:one/tex.png", "--in-place")
        b.vitro("add", "Fill.icon", "two/tex.png", "--group", "G", "--front", "--in-place")
        let filled = layers("Fill.icon").first { $0.fill.kind == .image }
        b.check(filled != nil && bytes(filled!.fill.imagePath) == bytes(red.path) && showing("Fill.icon", blue) == 1, "a layer's tex.png beside a fill's tex.png")
        _ = copy("Base.icon", "Stops.icon")
        b.vitro("set", "Stops.icon", "--layer", "logo", "fill=linear:#F00,#0F0 40%,#00F", "--in-place")
        b.vitro("add", "Stops.icon", "two/logo.svg", "--group", "G", "--front", "--in-place")
        b.check(showing("Stops.icon", logo) == 1 && showing("Stops.icon", logo2) == 1, "the artwork under a written gradient beside another logo.svg")

        // Whole or not at all.
        let before = snapshot("Base.icon")
        if var doc = try? IconFile.read(b.file("Base.icon")) {
            let locked = png("locked/new.png", 0.7)
            try? fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
            var l = doc.groups[0].layers[0]
            l.id = UUID(); l.icon = nil; l.name = "new"; l.path = locked.path
            doc.groups[0].layers[0].path = logo2.path
            doc.groups[0].layers.insert(l, at: 0)
            var failed = false
            do { _ = try IconFile.write(doc, to: b.file("Base.icon")) } catch { failed = true }
            b.check(failed && snapshot("Base.icon") == before, "a save that fails part-way leaves the icon as it was")
            failed = false
            do { _ = try IconFile.write(doc, to: b.file("Base.icon"), existing: .trash) } catch { failed = true }
            b.check(failed && snapshot("Base.icon") == before, "and one over another icon, too")
            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path)
            var kept = b.file("Base.icon").appendingPathComponent("Assets/notes.txt")
            try? "mine".write(to: kept, atomically: true, encoding: .utf8)
            let n = copy("Base.icon", "Extra.icon")
            if let again = try? IconFile.read(n) { _ = try? IconFile.write(again, to: n) }
            b.check(bytes(n.appendingPathComponent("Assets/notes.txt").path) != nil, "a file Vitro doesn’t know stays in the icon")
            try? fm.removeItem(at: kept)
            kept = n
            b.check((try? fm.contentsOfDirectory(atPath: b.work.path))?.contains(where: { $0.hasPrefix(".vitro-") }) == false, "no temporary folder left")
        }

        // Missing pictures, and layers without one.
        _ = copy("BaseP.icon", "Gone.icon")
        try? fm.removeItem(at: b.file("Gone.icon/Assets/tex.png"))
        let gone = b.vitro("set", "Gone.icon", "--group", "G", "opacity=0.5", "-o", "Gone 2.icon")
        b.check(gone.code == 1 && gone.json["missingAssets"] as? [String] == ["tex.png"], "a missing picture is told (exit \(gone.code))")
        _ = copy("Base.icon", "NoImage.icon")
        if var root = b.root("NoImage.icon") as [String: Any]?, var groups = root["groups"] as? [[String: Any]], var list = groups[0]["layers"] as? [[String: Any]] {
            list.append(["name": "Empty"])
            groups[0]["layers"] = list
            root["groups"] = groups
            try? IconPackage.writeJSON(root, into: b.file("NoImage.icon"))
        }
        let none = b.vitro("set", "NoImage.icon", "--group", "G", "opacity=0.5", "--in-place")
        b.check(none.code == 0 && b.assets("NoImage.icon") == ["logo.svg"] && b.layer("NoImage.icon", 0, 1)["name"] as? String == "Empty" && b.layer("NoImage.icon", 0, 1)["image-name"] == nil,
                "a layer without an image stays one")
        _ = copy("Shape.icon", "NoFile.icon")
        try? fm.removeItem(at: b.file("NoFile.icon/Assets/circle.svg"))
        b.check(CLI.missingAssets(b.file("NoFile.icon")) == ["circle.svg"], "vitro check sees a drawn layer’s missing file")

        // Others' pictures in an output folder.
        let mine = png("Pictures/holiday.png", 0.9), listed = png("Pictures/G height.png", 0.2)
        try? #"{"groupsBottomToTop":[{"files":{"height":"G height.png"}}]}"#.write(to: b.file("Pictures/maps.json"), atomically: true, encoding: .utf8)
        CLI.removeListed(in: b.file("Pictures"), by: "maps.json")
        b.check(fm.fileExists(atPath: mine.path) && !fm.fileExists(atPath: listed.path), "vitro maps clears only its own pictures from a folder")

        // The app.
        var asked: [SaveQuestion] = []
        func open(_ url: URL, _ answer: SaveAnswer = .saveAnyway) -> Store {
            let s = Store()
            s.asksAboutChanges = false
            s.answerSaving = { asked.append($0); return answer }
            asked = []
            s.open(url)
            spin()
            return s
        }
        func settle(_ s: Store) { s.commitUndo(); spin() }
        func shows(_ s: Store, _ file: URL) -> Int { let d = bytes(file.path); return s.document.groups.flatMap(\.layers).filter { $0.kind == .image && bytes($0.path) == d }.count }

        var u = copy("BaseP.icon", "App1.icon"), s = open(u)
        s.addImage(blue); settle(s)
        s.addImage(upper); settle(s)
        s.save()
        b.check(shows(s, red) == 1 && shows(s, blue) == 1 && shows(s, upper) == 1 && !s.isEdited, "three pictures of one name, saved: the document shows each")
        s.document.groups[0].opacity = 0.4; settle(s)
        s.save()
        b.check(showing("App1.icon", red) == 1 && showing("App1.icon", blue) == 1 && showing("App1.icon", upper) == 1 && asked.isEmpty, "and after a second save")

        u = copy("BaseP.icon", "App2.icon"); s = open(u)
        s.document.groups[0].layers[0].path = blue.path; settle(s)
        s.save()
        b.check(showing("App2.icon", blue) == 1 && b.assets("App2.icon") == ["tex.png"], "a picture replaced by one of its name")
        s.undo(); spin()
        b.check(shows(s, red) == 1, "Undo after the save shows the old one")
        s.save()
        b.check(showing("App2.icon", red) == 1, "and saves it")
        s.redo(); spin()
        b.check(shows(s, blue) == 1, "Redo after that shows the new one")
        s.save()
        s.undo(); spin()
        b.check(showing("App2.icon", blue) == 1 && shows(s, red) == 1, "and so on")

        u = copy("BaseP.icon", "App3.icon"); s = open(u)
        s.document.groups[0].opacity = 0.4; settle(s)
        let renamed = b.file("App3 renamed.icon")
        try? fm.moveItem(at: u, to: renamed)
        s.save()
        b.check(s.fileURL?.lastPathComponent == "App3 renamed.icon" && !fm.fileExists(atPath: u.path) && showing("App3 renamed.icon", red) == 1 && !s.isEdited && asked.isEmpty,
                "renamed in Finder while open: the save follows it")
        s.undo(); spin()
        b.check(shows(s, red) == 1, "and so does Undo")

        u = copy("BaseP.icon", "App4.icon"); s = open(u, .cancel)
        s.document.groups[0].opacity = 0.4; settle(s)
        try? fm.removeItem(at: u)
        s.save()
        b.check(asked == [.missing(["tex.png"])] && s.isEdited && !fm.fileExists(atPath: u.path), "deleted while open: asked, and Cancel saves nothing")

        for answer in [SaveAnswer.cancel, .revert, .saveAnyway] {
            u = copy("BaseP.icon", "App5 \(answer).icon"); s = open(u, answer)
            b.vitro("set", u.lastPathComponent, "--group", "G", "opacity=0.25", "--in-place")
            s.document.groups[0].blendMode = .multiply; settle(s)
            s.save(); spin()
            let g = b.group(u.lastPathComponent, 0)
            let theirs = g["opacity"] as? Double == 0.25, ours = g["blend-mode"] as? String == "multiply"
            switch answer {
            case .cancel: b.check(asked == [.changedOnDisk] && theirs && !ours && s.isEdited, "changed by another app, Cancel: theirs stays")
            case .revert: b.check(asked == [.changedOnDisk] && theirs && s.document.groups[0].opacity == 0.25 && !s.isEdited, "Revert: the document is theirs")
            case .saveAnyway:
                b.check(asked == [.changedOnDisk] && !theirs && ours && !s.isEdited, "Save Anyway: ours")
                s.document.groups[0].opacity = 0.7; settle(s)
                s.save()
                b.check(asked.count == 1 && !s.isEdited, "and the next save doesn’t ask")
            }
        }

        u = copy("BaseP.icon", "App6.icon"); s = open(u)
        let other = copy("BaseP.icon", "App6 other.icon")
        s.document.groups[0].layers[0].path = other.appendingPathComponent("Assets/tex.png").path; settle(s)
        // As Save As over it, stopped just before the old icon would go to the Trash.
        var whole = false
        _ = try? IconFile.write(s.document, to: other, existing: .trash, refusingMissing: true) { package in
            whole = bytes(package.appendingPathComponent("Assets/tex.png").path) == bytes(red.path)
            throw CocoaError(.userCancelled)
        }
        b.check(whole && showing("App6 other.icon", red) == 1, "saved over the icon a picture comes from: the new one has it")

        // Scenes.
        let imported = ImportsFolder.session.appendingPathComponent("savecheck")
        try? fm.createDirectory(at: imported, withIntermediateDirectories: true)
        try? fm.copyItem(at: b.file("BaseP.icon"), to: imported.appendingPathComponent("App.icon"))
        s = open(b.file("Base.icon"))
        if let doc = try? IconFile.read(imported.appendingPathComponent("App.icon")) { _ = s.replaceWithImport(doc, title: "App") }
        spin()
        if let link = try? LinkedFiles.snapshot(logo.path) {
            var l = s.document.imageLayer(link.path, name: "linked", icon: true)
            l.link = LayerLink(file: logo.path, stamp: link.stamp, content: link.stamp)
            s.document.groups[0].layers.append(l); settle(s)
        }
        let scene = b.file("Scene.json")
        s.write(to: scene); spin()
        try? fm.removeItem(at: ImportsFolder.session)
        s = open(scene)
        b.check(shows(s, red) == 1 && shows(s, logo) == 1 && s.document.linkedFiles == [logo.path], "a scene keeps its imported and linked pictures beside it")
        s.document.groups[0].opacity = 0.4; settle(s)
        s.save()
        b.check(Set((try? fm.contentsOfDirectory(atPath: b.file("Scene Images").path)) ?? []) == ["tex.png", "logo.svg"] && !s.isEdited, "and doesn’t copy them again")
        let moved = b.file("Moved")
        try? fm.createDirectory(at: moved, withIntermediateDirectories: true)
        for n in ["Scene.json", "Scene Images"] { try? fm.moveItem(at: b.file(n), to: moved.appendingPathComponent(n)) }
        s = open(moved.appendingPathComponent("Scene.json"))
        b.check(shows(s, red) == 1 && shows(s, logo) == 1, "moved together, they are found again")
        b.finish()
    }
}
