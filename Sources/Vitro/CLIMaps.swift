import Foundation
import GlassRenderer

/// `vitro maps`: each glass group's height, direction, shape and edge-blur maps, as the renderer computes them
/// (GlassMaps.swift). Records Metal's work with swapped methods, so it runs in a process of its own: `passes --maps`
/// and `doctor` start it as one.
extension CLI {
    static func maps(_ o: inout Options, _ r: Report) throws {
        do { try GlassMaps.install() } catch let e as GlassMaps.Failure { throw Failure(message: e.message) }
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        let name = name(of: url)
        let list = try appearances(o.value("appearance"), default: [.default])
        guard list.count == 1, let appearance = list.first else { throw Failure.usage("--appearance takes one appearance") }
        let platform = try platform(o.value("platform"), of: doc)
        let size = try o.number("size").map { Int($0) } ?? 1024
        guard (256...4096).contains(size) else { throw Failure.usage("--size is 256…4096 pixels") }
        if let g = try generation(o.value("generation")) { doc.generation = g }
        let folder = outputURL(o.value("output"), default: name + " Maps")
        // --raw (the app's canvas overlay): per group one file of half floats, w × h × (height, x, y, edge blur),
        // instead of the PNGs.
        let raw = o.flag("raw")
        try o.finish()

        // As Icon Composer and the system draw it: Vitro's own effects would split groups into pieces.
        doc = try plain(doc)
        let fileOrder = doc.groups.map(\.id)   // to say which of the file's groups each is (the overlay's selection)
        let (shown, names) = Passes.prepare(doc, appearance: appearance, platform: platform, tint: nil)
        guard !shown.groups.isEmpty else { throw Failure(message: "no groups are shown in \(appearance.title)") }
        let started = CFAbsoluteTimeGetCurrent()
        let capture: GlassMaps.Capture
        do { capture = try GlassMaps.capture(shown, size: size) } catch let e as GlassMaps.Failure { throw Failure(message: e.message) }

        try makeFolder(folder)
        for f in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where f.hasSuffix(".png") || f.hasSuffix(".f16") {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(f))
        }
        let w = Int(capture.canvas.width), h = Int(capture.canvas.height)
        var groups: [[String: Any]] = []
        var lines: [String] = []
        var written = 0
        for (g, label) in zip(shown.groups, names) {
            let index = fileOrder.firstIndex(of: g.id) ?? -1
            guard let m = capture.maps[g.id.uuidString] else {
                lines.append("  \(label): no maps (Liquid Glass is off for its layers: the renderer makes none)")
                groups.append(["name": label, "index": index, "files": [String: String]()])
                continue
            }
            let c = GlassMaps.onCanvas(m, w: w, h: h)
            if raw {
                let file = "group-\(groups.count).f16"
                var v = [Float16](repeating: 0, count: w * h * 4)
                for i in 0..<(w * h) {
                    v[i * 4] = Float16(c.height[i])
                    v[i * 4 + 1] = Float16(c.direction[i * 2]); v[i * 4 + 2] = Float16(c.direction[i * 2 + 1])
                    if let e = c.edge { v[i * 4 + 3] = Float16(c.edgeChannels == 1 ? e[i] : e[i * 4 + 3]) }
                }
                try v.withUnsafeBytes { Data($0) }.write(to: folder.appendingPathComponent(file))
                written += 1
                groups.append(["name": label, "index": index, "raw": file, "files": [String: String]()])
                continue
            }
            let safe = String(label.map { "/:\\".contains($0) ? "-" : $0 })
            var files: [(key: String, file: String)] = []
            do {
                func put(_ key: String, _ suffix: String, _ write: (URL) throws -> Void) throws {
                    let file = safe + " " + suffix + ".png"
                    try write(folder.appendingPathComponent(file))
                    files.append((key, file))
                }
                try put("height", "height") { try GlassMaps.writeGray(c.height, w: w, h: h, to: $0) }
                try put("direction", "direction") { try GlassMaps.writeDirection(c.direction, w: w, h: h, to: $0) }
                try put("shape", "shape") { try GlassMaps.writeGray(c.shape, w: w, h: h, to: $0) }
                if let e = c.edge {
                    if c.edgeChannels == 1 {
                        try put("edgeBlur", "edge blur") { try GlassMaps.writeGray(e, w: w, h: h, to: $0) }
                    } else {
                        try put("edgeColor", "edge color") { try GlassMaps.writeColor(e, w: w, h: h, to: $0) }
                    }
                }
            } catch let e as GlassMaps.Failure { throw Failure(message: e.message) }
            written += files.count
            lines.append("  \(label): " + files.map(\.file).joined(separator: ", "))
            groups.append(["name": label, "index": index, "files": Dictionary(uniqueKeysWithValues: files.map { ($0.key, $0.file) }),
                           "rendererSize": [m.w, m.h]])
        }
        let meta: [String: Any] = [
            "icon": url.path, "platform": platform.idiom, "generation": shown.generation, "appearance": cliName(appearance),
            "canvas": [w, h], "groupsInFile": fileOrder.count, "groupsBottomToTop": groups, "renderPasses": capture.passes,
            "encoding": [
                "height": "16-bit grey, the values as they are: 0.5 on the shape's edge, higher inside, lower outside, 0 beyond the group's region",
                "direction": "16-bit RGB, the values as they are: R = 0.5 + 0.5 x, G = 0.5 + 0.5 y, the direction into the shape (y down); B 0.5",
                "shape": "16-bit grey: where the height is at least 0.5, antialiased",
                "edgeBlur": "16-bit grey: the shape's edge, blurred (at most about 0.34), which the chromatic shadow is coloured through",
                "placement": "every file is the whole canvas, at X 0, Y 0",
            ] as [String: Any],
        ]
        if !raw {
            try (jsonString(meta) + "\n").write(to: folder.appendingPathComponent("maps.json"), atomically: true, encoding: .utf8)
            try mapsReadme.write(to: folder.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)
        }
        r.say("\(plural(written, "map")) for \(plural(groups.count, "group")) in \(folder.path) (\(w) px, "
              + String(format: "%.1f s)", CFAbsoluteTimeGetCurrent() - started))
        r.lines += lines
        r.json["folder"] = folder.path
        r.json["groups"] = groups
        r.json["canvas"] = [w, h]
        r.json["groupsInFile"] = fileOrder.count
        r.json["renderPasses"] = capture.passes
    }

    /// `vitro maps` in a process of its own (its swapped Metal methods stay there): the --json object, or why not.
    static func mapsInOwnProcess(_ icon: URL, folder: URL, options: [String] = []) -> (json: [String: Any]?, problem: String?) {
        guard let exe = Bundle.main.executablePath else { return (nil, "can't find Vitro's executable") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = ["cli", "maps", icon.path, "-o", folder.path, "--json"] + options
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        do { try p.run() } catch { return (nil, "\(error)") }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        _ = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard p.terminationStatus == 0, let json, json["ok"] as? Bool == true else {
            return (json, (json?["error"] as? String) ?? "vitro maps exited with \(p.terminationStatus)")
        }
        return (json, nil)
    }

    static let mapsReadme = """
        Liquid Glass maps: what the renderer computes for each glass group before it draws (vitro maps)

        Every file is the whole canvas at X 0, Y 0. For each group, bottom to top:
          height      16-bit grey. The glass's height field: 0.5 exactly on the shape's edge, rising inside (towards 1 on
                      a wide flat top), falling outside. Levels or curves around 0.5 give a bevel mask that follows the
                      renderer's own rounding; use it to keep hand-drawn highlights and gradients on the glass.
          direction   16-bit RGB. Which way is into the shape: red is x, green is y (down), 0.5 is none. For light from
                      a chosen side, e.g. a gradient map on one channel.
          shape       16-bit grey. Where the height reaches 0.5: the group's shape as the renderer sees it.
          edge blur   16-bit grey. The shape's edge, softened: what the chromatic shadow is coloured through.

        The values are data, not tones: stored as they are (grey gamma 2.2 and sRGB tags, so 0.5 shows as mid grey).
        The maps are the same in every appearance; the platform (round watch icons) and generation 26 change them.
        They come from the GPU work of a private renderer, read in a process of their own: after a macOS update, run
        vitro doctor before trusting them.

        """
}
