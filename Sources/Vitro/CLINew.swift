import Foundation

/// `vitro new`: an .icon from picture files, as File ▸ New Icon and Insert ▸ Image… (or Linked Image…) would build it.
extension CLI {
    static func new(_ o: inout Options, _ r: Report) throws {
        guard o.value("output") == nil || o.positional.isEmpty else { throw Failure.usage("the new icon's path once: vitro new X.icon or -o X.icon") }
        guard let path = o.value("output") ?? o.positional.first else { throw Failure.usage("where? vitro new X.icon --group artwork.svg") }
        let out = outputURL(path, default: "")
        guard out.pathExtension.lowercased() == "icon" else { throw Failure.usage("\(out.lastPathComponent): the output must end in .icon") }
        let vector = o.flag("vector"), link = o.flag("link"), force = o.flag("force")
        guard !(vector && link) else { throw Failure.usage("--vector or --link: only image layers follow a file") }

        var doc = IconFile.newDocument()
        if o.value("platform") != nil || o.value("squares") != nil {
            let p = try platforms(o.value("platform") ?? "ios,macos,watchos", squares: o.value("squares"), was: nil)
            IconFile.setPlatforms(&doc, squares: p.squares, watch: p.watch)
        }
        if let b = o.value("background") { doc.background = try fill(b, root: true) }

        // Groups and their files are given top to bottom, as the sidebar and icon.json list them; the model is bottom to top.
        var notes: [String] = []
        for given in o.values("group") {
            let (name, files) = try groupFiles(given)
            var group = GroupModel(name: name)
            for file in files {
                guard !file.path.hasPrefix(out.path + "/") else { throw Failure.usage("\(file.path) is inside the icon being made") }
            }
            let made = try layers(files, in: doc, vector: vector, link: link, &notes)
            group.layers = made.layers
            if let c = made.crossings { group.crossings = c }
            doc.groups.insert(group, at: 0)
        }

        try prepareIconOutput(out, force: force)
        try IconFile.write(doc, to: out)

        let made = try readIcon(out)
        r.say(out.path)
        r.json["path"] = out.path
        sayOutline(made, r)
        sayNotes(notes, structureProblems(made, url: out), r)
    }

    /// The layers the files make (given top to bottom, returned bottom to top), and the crossings `vector` suggests.
    static func layers(_ files: [URL], in doc: SceneDocument, vector: Bool, link: Bool, _ notes: inout [String]) throws -> (layers: [LayerModel], crossings: CrossingStyle?) {
        var out: [LayerModel] = [], crossings: CrossingStyle?
        for file in files.reversed() {
            let title = file.lastPathComponent
            guard let size = Rasterizer.naturalSize(path: file.path), size.width > 0, size.height > 0 else {
                throw Failure(message: "\(title): not a picture Vitro can read")
            }
            do {
                if vector && file.pathExtension.lowercased() == "svg" {
                    let made = try doc.vectorLayers(file, icon: true)
                    guard !made.layers.isEmpty else { throw Failure(message: "\(title) draws nothing") }
                    out += made.layers
                    if crossings != .overlap { crossings = made.crossings }
                } else if link {
                    out.append(try doc.linkedImageLayer(file, icon: true))
                } else {
                    out.append(doc.imageLayer(file.path, name: file.deletingPathExtension().lastPathComponent, icon: true))
                }
            } catch let e as Failure { throw e } catch { throw Failure(message: "\(title): \(error.localizedDescription)") }
            if size.width > doc.canvasWidth || size.height > doc.canvasHeight {
                notes.append(String(format: "%@ is %g × %g, larger than the %g pt canvas it is drawn on at scale 1 (vitro set … scale=%.3g)",
                                    title, size.width, size.height, doc.canvasWidth, doc.canvasWidth / max(size.width, size.height)))
            }
        }
        return (out, crossings)
    }

    /// The groups and layers with the numbers --group and --layer take.
    static func sayOutline(_ doc: SceneDocument, _ r: Report) {
        r.json["groups"] = outline(doc)
        for (gi, g) in doc.groups.reversed().enumerated() {
            r.say("group \(gi) “\(g.name)”")
            for (li, l) in g.layers.reversed().enumerated() {
                r.say("    layer \(li) “\(l.name)” \(l.kind.rawValue)" + (l.kind == .image ? " \(URL(fileURLWithPath: l.path).lastPathComponent)" : "")
                      + String(format: ", %.6g × %.6g", l.contentSize.width, l.contentSize.height) + (l.link.map { ", follows \($0.file)" } ?? ""))
            }
        }
    }

    static func sayNotes(_ notes: [String], _ problems: [Problem], _ r: Report) {
        for n in notes { r.say("note: " + n) }
        for p in problems { r.say("\(p.severity.rawValue): \(p.message)" + (p.fix.map { "  (fix: \($0))" } ?? "")) }
        r.json["notes"] = notes
        r.json["problems"] = problems.map(\.json)
    }

    /// A file given on the command line.
    static func file(_ s: String) -> URL { URL(fileURLWithPath: (s as NSString).expandingTildeInPath).standardizedFileURL }
    static func isFile(_ s: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: file(s).path, isDirectory: &dir) && !dir.boolValue
    }

    /// `[NAME=]FILE[,FILE…]`. A path that exists as it stands is taken whole, whatever commas or = it holds.
    private static func groupFiles(_ given: String) throws -> (name: String, files: [URL]) {
        var name: String?, list = given
        if !isFile(given), let eq = given.firstIndex(of: "=") {
            name = String(given[..<eq])
            list = String(given[given.index(after: eq)...])
            guard name?.isEmpty == false else { throw Failure.usage("--group \(given): the group's name is missing before =") }
        }
        let parts = isFile(list) ? [list] : list.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        for p in parts {
            guard !p.isEmpty else { throw Failure.usage("--group takes [NAME=]FILE[,FILE…], not “\(given)”") }
            guard isFile(p) else { throw Failure(message: "\(p): no such file") }
        }
        let files = parts.map(file)
        return (name ?? files[0].deletingPathExtension().lastPathComponent, files)
    }

    /// `ios,macos,watchos`, and shared or unique for iOS and macOS together (`was`: kept when not given).
    static func platforms(_ list: String, squares: String?, was: SquarePlatforms?) throws -> (squares: SquarePlatforms?, watch: Bool) {
        var ios = false, mac = false, watch = false
        for p in list.lowercased().split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch p {
            case "ios", "ipados": ios = true
            case "macos": mac = true
            case "watchos", "watch": watch = true
            default: throw Failure.usage("unknown platform “\(p)” (ios, macos, watchos)")
            }
        }
        guard ios || mac || watch else { throw Failure.usage("which platforms? ios, macos, watchos") }
        var mode: SquarePlatforms? = ios && mac ? (was == .unique ? .unique : .shared) : ios ? .iOS : mac ? .macOS : nil
        if let squares {
            guard ios && mac else { throw Failure.usage("shared or unique needs both ios and macos") }
            switch squares.lowercased() {
            case "shared": mode = .shared
            case "unique": mode = .unique
            default: throw Failure.usage("squares is shared or unique, not “\(squares)”")
            }
        }
        return (mode, watch)
    }

    /// The groups and layers top to bottom, with the numbers --group and --layer take.
    static func outline(_ doc: SceneDocument) -> [[String: Any]] {
        doc.groups.reversed().enumerated().map { gi, g in
            ["index": gi, "name": g.name, "layers": g.layers.reversed().enumerated().map { li, l -> [String: Any] in
                ["index": li, "name": l.name, "kind": l.kind.rawValue, "width": l.width, "height": l.height]
            }]
        }
    }
}
