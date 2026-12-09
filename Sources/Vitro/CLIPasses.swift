import Foundation

/// `vitro passes`: the icon's render split into layered PNGs for Pixelmator Pro (Passes.swift).
extension CLI {
    static func passes(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        let name = name(of: url)
        let list = try appearances(o.value("appearance"), default: [.default])
        guard list.count == 1, let appearance = list.first else { throw Failure.usage("--appearance takes one appearance") }
        let platform = try platform(o.value("platform"), of: doc)
        let size = try o.number("size").map { Int($0) } ?? 1024
        guard (256...4096).contains(size) else { throw Failure.usage("--size is 256…4096 pixels") }
        let generationOption = o.value("generation")
        if let g = try generation(generationOption) { doc.generation = g }
        if o.flag("plain") { doc = try plain(doc) }
        let tint = try CLI.tint(o.value("tint"), doc: doc)
        let pixelmator = o.flag("pixelmator")
        let withMaps = o.flag("maps")
        let suffix = appearance == .default ? "" : "-" + cliName(appearance)
        let folder = outputURL(o.value("output"), default: name + suffix + " Passes")
        try o.finish()

        let (shown, groups) = Passes.prepare(doc, appearance: appearance, platform: platform, tint: tint)
        let started = CFAbsoluteTimeGetCurrent()
        let result: Passes.Result
        do { result = try Passes.run(shown, names: groups, size: size) } catch let e as Passes.Failure { throw Failure(message: e.message) }

        try makeFolder(folder)
        for f in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where f.hasSuffix(".png") {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(f))
        }
        let reference = "00 Reference.png"
        var files: [(String, Passes.Blend)] = []
        do {
            try Passes.writePNG(Passes.anchored(result.final, .normal), to: folder.appendingPathComponent(reference))
            for (i, l) in result.layers.enumerated() {
                let file = Passes.fileName(i + 1, l.label, l.blend)
                try Passes.writePNG(l.pixels, to: folder.appendingPathComponent(file))
                files.append((file, l.blend))
            }
        } catch let e as Passes.Failure { throw Failure(message: e.message) }

        // The files as an editor reads them, stacked again: what the PNGs hold, not what was computed.
        var stacked = Passes.Pixels(w: result.final.w, h: result.final.h)
        for f in files {
            guard let p = Passes.readPNG(folder.appendingPathComponent(f.0)) else { throw Failure(message: "could not read back \(f.0)") }
            stacked = Passes.composite(stacked, p, f.1)
        }
        let fileErr = Passes.errorMap(stacked, result.final)
        let err = Passes.errorMap(result.recomposed, result.final)
        let maxErr = Double(err.max() ?? 0), meanErr = Double(err.reduce(0, +)) / Double(max(err.count, 1))
        let over = err.filter { $0 > 1 }.count
        let error: [String: Any] = ["max": round3(maxErr), "mean": round3(meanErr, 4), "pixelsOver1Level": over,
                                    "fromFilesMax": round3(Double(fileErr.max() ?? 0)),
                                    "fromFilesMean": round3(Double(fileErr.reduce(0, +)) / Double(max(fileErr.count, 1)), 4)]
        let manifest: [[String: Any]] = files.map { ["file": $0.0, "blend": $0.1.rawValue] }
        let meta: [String: Any] = ["icon": url.path, "appearance": cliName(appearance), "platform": platform.idiom,
                                   "size": [result.final.w, result.final.h], "groups": result.groupNames,
                                   "layersBottomToTop": manifest, "recomposeError8bit": error,
                                   "vitroEffects": !o.flag("plain")]
        try (jsonString(meta) + "\n").write(to: folder.appendingPathComponent("layers.json"), atomically: true, encoding: .utf8)
        try readme(files: files.map(\.0), size: size, appearance: appearance, maxErr: maxErr, meanErr: meanErr)
            .write(to: folder.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)

        r.say("\(plural(files.count, "layer")) in \(folder.path) (\(appearance.title), \(result.final.w) px, "
              + String(format: "stacked back: max %.2f, mean %.4f levels; %.1f s)", maxErr, meanErr, CFAbsoluteTimeGetCurrent() - started))
        for f in files { r.say("  \(f.0)") }
        r.json["folder"] = folder.path
        r.json["layers"] = manifest
        r.json["recomposeError8bit"] = error
        r.json["groups"] = result.groupNames
        // The glass maps, from vitro maps in a process of its own, in a subfolder.
        var mapFiles: [String] = []
        if withMaps {
            let mapsFolder = folder.appendingPathComponent("Maps")
            var options = ["--appearance", cliName(appearance), "--platform", platform == .watch ? "watchos" : "ios", "--size", String(size)]
            if let g = generationOption { options += ["--generation", g] }
            let (json, problem) = mapsInOwnProcess(url, folder: mapsFolder, options: options)
            if let problem {
                r.say("Maps: " + problem)
                r.json["maps"] = problem
                r.code = 1
            } else {
                for g in (json?["groups"] as? [[String: Any]]) ?? [] {
                    let f = (g["files"] as? [String: String]) ?? [:]
                    mapFiles += ["height", "direction", "shape", "edgeBlur", "edgeColor"].compactMap { f[$0] }.map { "Maps/" + $0 }
                }
                r.say("\(plural(mapFiles.count, "map")) in \(mapsFolder.path)")
                r.json["maps"] = mapFiles
            }
        }
        if pixelmator {
            do {
                try Passes.assembleInPixelmator(folder: folder, files: files, reference: reference, maps: mapFiles)
                r.say("Stacked in Pixelmator Pro (not saved); the reference is a hidden layer on top" + (mapFiles.isEmpty ? "." : ", the maps a hidden group “Maps” above it."))
                r.json["pixelmator"] = true
            } catch let e as Passes.Failure {
                r.say("Pixelmator Pro: " + e.message)
                r.json["pixelmator"] = e.message
                r.code = 1
            }
        }
    }

    static func round3(_ v: Double, _ places: Int = 3) -> Double {
        let k = pow(10, Double(places))
        return (v * k).rounded() / k
    }

    static func readme(files: [String], size: Int, appearance: Appearance, maxErr: Double, meanErr: Double) -> String {
        var lines = [
            "Liquid Glass passes (\(size) px, 16-bit Display P3), \(appearance.title)",
            "",
            "Quickest: run vitro passes with --pixelmator to stack every layer in Pixelmator Pro, with 00 Reference as a",
            "hidden layer on top.",
            "",
            "By hand: open 01 as a document, add the rest in order (higher numbers on top) and set each layer's blend mode",
            "to the one in its file name. Every layer is the whole canvas at X 0, Y 0. 00 Reference is the complete render,",
            "for comparison only.",
            "",
            "Layers, bottom to top:",
        ]
        lines += files.map { "  " + $0 }
        lines += ["", String(format: "Stacked back unchanged, they differ from the render by at most %.2f 8-bit levels (mean %.4f).", maxErr, meanErr)]
        if !appearance.isMono {
            lines += [
                "",
                "Back into Icon Composer: the layers are the icon inside its shape's square, without the rim highlight or",
                "outer shadow, which Icon Composer adds again. Merge the edited result into one PNG and add it as a layer at",
                "scale 100 percent, centred, with Liquid Glass off; turn its group's shadow, specular and translucency off.",
                "Adding the layers separately (Multiply as Multiply, Linear Dodge as Plus Lighter) is close but Icon",
                "Composer's blending differs slightly from Pixelmator's.",
            ]
        } else {
            lines += [
                "",
                "Clear and tinted: a merged image doesn't work as a layer in Icon Composer; these appearances treat it as",
                "content and brighten it. Change them with patch layers instead.",
            ]
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
