import Foundation
import AppKit

/// The checks of `vitro new` and `vitro set`: each runs the commands in processes of their own, in a folder of its own
/// under the one given, and reads the icon.json they leave.
extension SelfTest {
    @MainActor private final class Bench {
        let work: URL
        var fails = 0

        init(_ folder: String, _ name: String) {
            work = URL(fileURLWithPath: folder).appendingPathComponent("\(name)-" + UUID().uuidString)
            do {
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                try Self.svg("<circle cx=\"200\" cy=\"200\" r=\"180\" fill=\"#FF8800\"/>", 400).write(to: file("disc.svg"), atomically: true, encoding: .utf8)
                try Self.svg("<rect width=\"300\" height=\"300\" fill=\"#2266FF\"/><circle cx=\"400\" cy=\"400\" r=\"90\" fill=\"#00AA55\"/>", 600)
                    .write(to: file("two, parts.svg"), atomically: true, encoding: .utf8)
                let ctx = CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0.5, alpha: 1))
                ctx.fill(CGRect(x: 20, y: 20, width: 280, height: 200))
                guard Rasterizer.writePNG(ctx.makeImage()!, to: file("photo.png")) else { throw CocoaError(.fileWriteUnknown) }
            } catch { print("FAIL setting up: \(error.localizedDescription)"); exit(3) }
        }

        static func svg(_ body: String, _ side: Int) -> String {
            "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(side)\" height=\"\(side)\" viewBox=\"0 0 \(side) \(side)\">\(body)</svg>\n"
        }

        func file(_ name: String) -> URL { work.appendingPathComponent(name) }
        func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { fails += 1 } }

        @discardableResult func vitro(_ arguments: String...) -> (code: Int32, json: [String: Any]) { vitroList(arguments) }

        @discardableResult func vitroList(_ arguments: [String]) -> (code: Int32, json: [String: Any]) {
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: Bundle.main.executablePath!)
            p.arguments = ["cli"] + arguments + ["--json"]
            p.currentDirectoryURL = work
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return (-1, [:]) }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
        }

        func data(_ icon: String) -> Data? { try? Data(contentsOf: file(icon).appendingPathComponent("icon.json")) }
        func root(_ icon: String) -> [String: Any] { data(icon).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:] }
        func group(_ icon: String, _ g: Int) -> [String: Any] { (root(icon)["groups"] as? [[String: Any]])?.dropFirst(g).first ?? [:] }
        func layer(_ icon: String, _ g: Int, _ l: Int) -> [String: Any] { (group(icon, g)["layers"] as? [[String: Any]])?.dropFirst(l).first ?? [:] }
        func assets(_ icon: String) -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: file(icon).appendingPathComponent("Assets").path)) ?? []) }

        func finish() -> Never {
            print(fails == 0 ? "all passed" : "\(fails) failed")
            try? FileManager.default.removeItem(at: work)
            exit(fails == 0 ? 0 : 1)
        }
    }

    private static func same(_ a: Any?, _ b: Any?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return (a as? NSObject)?.isEqual(b) == true
    }

    /// `--newcheck folder`. Headless.
    @MainActor static func runNewCheck(folder: String) {
        let b = Bench(folder, "new")
        var run = b.vitro("new", "Empty.icon")
        b.check(run.code == 0 && (b.root("Empty.icon")["groups"] as? [Any])?.isEmpty == true && b.root("Empty.icon")["fill"] as? String == "automatic", "an empty icon")

        run = b.vitro("new", "-o", "A.icon", "--group", "Front=disc.svg,photo.png", "--group", "two, parts.svg", "--background", "#1E3A8A", "--platform", "ios,macos")
        b.check(run.code == 0, "two groups, three layers: exit \(run.code) \(run.json["error"] ?? "")")
        b.check(b.group("A.icon", 0)["name"] as? String == "Front" && b.group("A.icon", 1)["name"] as? String == "two, parts", "groups top to bottom, named or after the file")
        b.check(b.layer("A.icon", 0, 0)["image-name"] as? String == "disc.svg" && b.layer("A.icon", 0, 1)["image-name"] as? String == "photo.png", "layers top to bottom")
        b.check(b.assets("A.icon") == ["disc.svg", "photo.png", "two, parts.svg"], "the files are in Assets, a comma in a name kept")
        b.check(same(b.root("A.icon")["fill"], ["solid": "srgb:0.11765,0.22745,0.54118,1.00000"]), "the background")
        b.check(same(b.root("A.icon")["supported-platforms"], ["squares": "shared"]), "iOS and macOS only")
        b.check(same(b.layer("A.icon", 0, 0)["position"], ["scale": 1, "translation-in-points": [0, 0]] as [String: Any]), "centered at scale 1")
        let doc = try? IconFile.read(b.file("A.icon"))
        b.check(doc?.groups.last?.layers.map(\.width) == [320, 400], "each at its file's size")
        if CLI.ictoolPath() != nil { b.check(b.vitro("verify", "A.icon", "--size", "512").code == 0, "actool compiles it and ictool draws it as Vitro does") }

        run = b.vitro("new", "V.icon", "--vector", "--group", "two, parts.svg")
        b.check(run.code == 0 && (b.group("V.icon", 0)["layers"] as? [Any])?.count == 2, "--vector: a layer per element")
        run = b.vitro("new", "L.icon", "--link", "--group", "disc.svg")
        try? Bench.svg("<circle cx=\"200\" cy=\"200\" r=\"100\" fill=\"#00FF00\"/>", 400).write(to: b.file("disc.svg"), atomically: true, encoding: .utf8)
        b.check(run.code == 0 && (b.vitro("refresh", "L.icon", "--in-place").json["updated"] as? [Any])?.count == 1, "--link: vitro refresh shows the changed file")
        b.vitro("new", "U.icon", "--squares", "unique")
        b.check(same(b.root("U.icon")["supported-platforms"], ["squares": ["iOS", "macOS"], "circles": ["watchOS"]] as [String: Any]), "--squares unique")

        let before = b.data("A.icon")
        b.check(b.vitro("new", "A.icon").code == 3 && b.data("A.icon") == before, "an existing icon stays without --force")
        for (bad, code) in [(["--group", "missing.svg"], 3), (["--group", "=disc.svg"], 2), (["--background", "red-ish"], 2), (["--platform", "tvos"], 2),
                            (["--platform", "ios", "--squares", "unique"], 2), (["--vector", "--link"], 2)] as [([String], Int32)] {
            let p = ["new", "X.icon"] + bad
            let code2 = b.vitroList(p).code
            b.check(code2 == code && !FileManager.default.fileExists(atPath: b.file("X.icon").path), "\(p.joined(separator: " ")): exit \(code2), nothing written")
        }
        b.check(b.vitro("new", "A.icon", "--force", "--group", "A.icon/Assets/disc.svg").code == 2 && b.data("A.icon") == before, "artwork inside the icon being replaced is refused")
        b.finish()
    }

    /// `--setcheck folder`. Headless.
    @MainActor static func runSetCheck(folder: String) {
        let b = Bench(folder, "set")
        guard b.vitro("new", "A.icon", "--group", "Front=disc.svg,photo.png", "--group", "Back=two, parts.svg").code == 0 else { print("FAIL vitro new"); exit(3) }

        // Reading and writing without a change gives the same file.
        let start = b.data("A.icon")
        if let doc = try? IconFile.read(b.file("A.icon")) { try? IconFile.write(doc, to: b.file("A.icon")) }
        b.check(start != nil && b.data("A.icon") == start, "read and written unchanged: the same bytes")

        /// Sets one value in place and compares the JSON of its key; everything else must stay.
        func set(_ where_: [String], _ value: String, _ key: String, _ expected: Any?, at: [Int], _ more: [String] = []) {
            let was = b.root("A.icon")
            let run = b.vitroList(["set", "A.icon"] + where_ + [value, "--in-place"] + more)
            let o = at.isEmpty ? b.root("A.icon") : at.count == 1 ? b.group("A.icon", at[0]) : b.layer("A.icon", at[0], at[1])
            b.check(run.code == 0 && same(o[key], expected), "\((where_ + [value] + more).joined(separator: " "))\(run.code == 0 ? "" : ": \(run.json["error"] ?? "")") → \(o[key] ?? "nothing")")
            func without(_ root: [String: Any]) -> [String: Any] {
                var root = root
                root["features"] = nil
                let plain = key.replacingOccurrences(of: "-specializations", with: "")
                func drop(_ o: inout [String: Any]) { o[plain] = nil; o[plain + "-specializations"] = nil }
                if at.isEmpty { drop(&root); return root }
                var groups = root["groups"] as! [[String: Any]]
                if at.count == 1 { drop(&groups[at[0]]) } else {
                    var layers = groups[at[0]]["layers"] as! [[String: Any]]
                    drop(&layers[at[1]])
                    groups[at[0]]["layers"] = layers
                }
                root["groups"] = groups
                return root
            }
            b.check(same(without(b.root("A.icon")), without(was)), "    nothing else changed")
        }
        let front = ["--group", "Front"], disc = ["--layer", "Front/disc"]
        set([], "fill=linear:#FF0000,#0000FF", "fill", ["linear-gradient": ["srgb:1.00000,0.00000,0.00000,1.00000", "srgb:0.00000,0.00000,1.00000,1.00000"],
                                                     "orientation": ["start": ["x": 0.5, "y": 0], "stop": ["x": 0.5, "y": 1]]] as [String: Any], at: [])
        set([], "fill=system-dark", "fill", "system-dark", at: [])
        set([], "platforms=macos", "supported-platforms", ["squares": ["macOS"]], at: [])
        set([], "platforms=ios,macos,watchos", "supported-platforms", ["squares": "shared", "circles": ["watchOS"]] as [String: Any], at: [])
        set([], "mirror-assets=on", "implicit-asset-mirroring", true, at: [])
        set([], "svg-display-p3=on", "color-space-for-untagged-svg-colors", "display-p3", at: [])
        set([], "svg-display-p3=off", "color-space-for-untagged-svg-colors", nil, at: [])
        set(front, "opacity=50%", "opacity", 0.5, at: [0])
        set(front, "blend-mode=plus-lighter", "blend-mode", "plus-lighter", at: [0])
        set(front, "lighting=combined", "lighting", "combined", at: [0])
        set(front, "specular=inside", "specular", "inside", at: [0])
        set(front, "blur-material=0.25", "blur-material", 0.25, at: [0])
        set(front, "translucency=off", "translucency", ["enabled": false, "value": 0.3] as [String: Any], at: [0])
        set(front, "translucency=0.6", "translucency", ["enabled": true, "value": 0.6] as [String: Any], at: [0])
        set(front, "refractivity=0.7,0.2", "refractivity", ["enabled": true, "strength": 0.7, "depth": 0.2] as [String: Any], at: [0])
        set(front, "shadow=chromatic:0.8", "shadow", ["kind": "layer-color", "opacity": 0.8] as [String: Any], at: [0])
        set(["--group", "1"], "hidden=on", "hidden", true, at: [1])
        set(["--group", "1"], "hidden=off", "hidden", false, at: [1])
        set(front, "scale=2", "position", ["scale": 2, "translation-in-points": [0, 0]] as [String: Any], at: [0])
        set(front, "position=40,-30", "position", ["scale": 2, "translation-in-points": [40, -30]] as [String: Any], at: [0])
        set(front, "scale=0.5", "position", ["scale": 0.5, "translation-in-points": [40, -30]] as [String: Any], at: [0])
        set(disc, "position=-10,20", "position", ["scale": 1, "translation-in-points": [-10, 20]] as [String: Any], at: [0, 0])
        set(disc, "scale=1.5", "position", ["scale": 1.5, "translation-in-points": [-10, 20]] as [String: Any], at: [0, 0])
        set(disc, "glass=off", "glass", false, at: [0, 0])
        set(front + ["--layer", "1"], "fill=#00FF0080", "fill", ["solid": "srgb:0.00000,1.00000,0.00000,0.50196"], at: [0, 1])
        set(disc, "fill=automatic-gradient:#336699", "fill", ["automatic-gradient": "srgb:0.20000,0.40000,0.60000,1.00000"], at: [0, 0])
        set(disc, "fill=linear:#FFFFFF,#000000@0,0,1,1", "fill", ["linear-gradient": ["srgb:1.00000,1.00000,1.00000,1.00000", "srgb:0.00000,0.00000,0.00000,1.00000"],
                                                                "orientation": ["start": ["x": 0, "y": 0], "stop": ["x": 1, "y": 1]]] as [String: Any], at: [0, 0])

        // One appearance's own value, beside the base; then the base; then without it.
        let dark: [String: Any] = ["appearance": "dark", "value": 0.2], mono: [String: Any] = ["appearance": "tinted", "value": 0.9]
        let watch: [String: Any] = ["idiom": "watchOS", "appearance": "dark", "value": 0.1]
        set(front, "opacity=0.2", "opacity-specializations", [["value": 0.5], dark] as [[String: Any]], at: [0], ["--appearance", "dark"])
        set(front, "opacity=0.9", "opacity-specializations", [["value": 0.5], dark, mono] as [[String: Any]], at: [0], ["--appearance", "mono"])
        set(front, "opacity=0.1", "opacity-specializations", [["value": 0.5], dark, mono, watch] as [[String: Any]], at: [0], ["--appearance", "dark", "--platform", "watchos"])
        set(front, "opacity=0.7", "opacity-specializations", [["value": 0.7], dark, mono, watch] as [[String: Any]], at: [0])
        let note = b.vitro("set", "A.icon", "--group", "Front", "opacity=0.6", "--dry-run").json["notes"] as? [String] ?? []
        b.check(note == ["Dark, Mono, watchOS Dark keep their own opacity"], "the base's note names the others: \(note)")
        set([], "fill=#101010", "fill-specializations", [["value": "system-dark"], ["appearance": "dark", "value": ["solid": "srgb:0.06275,0.06275,0.06275,1.00000"]]] as [[String: Any]],
            at: [], ["--appearance", "dark"])
        for a in [["--appearance", "dark", "--platform", "watchos"], ["--appearance", "mono"], ["--appearance", "dark"]] {
            b.check(b.vitroList(["set", "A.icon", "--group", "Front", "--unset", "opacity", "--in-place"] + a).code == 0, "--unset opacity \(a.joined(separator: " "))")
        }
        b.check(same(b.group("A.icon", 0)["opacity"], 0.7) && b.group("A.icon", 0)["opacity-specializations"] == nil, "only the base is left")

        // The listing is input: everything it prints, set again, changes nothing.
        let objects = b.vitro("set", "A.icon", "--list").json["objects"] as? [[String: Any]] ?? []
        b.check(objects.count == 6, "--list shows the icon, 2 groups and 3 layers")
        for o in objects {
            let values = o["values"] as? [String: [String: Any]] ?? [:]
            let place = (o["group"].map { ["--group", "\($0)"] } ?? []) + (o["layer"].map { ["--layer", "\($0)"] } ?? [])
            let run = b.vitroList(["set", "A.icon", "--dry-run"] + place + values.map { "\($0.key)=\($0.value["value"] ?? "")" })
            b.check(run.code == 0 && (run.json["changes"] as? [Any])?.isEmpty == true, "\(o["target"] ?? "") \(o["name"] ?? ""): its listed values set again change nothing \(run.json["error"] ?? run.json["changes"] ?? "")")
        }

        // Where it goes, and what is refused.
        let before = b.data("A.icon")
        b.check(b.vitro("set", "A.icon", "fill=#FF0000", "--dry-run").code == 0 && b.data("A.icon") == before && !FileManager.default.fileExists(atPath: b.file("A Edited.icon").path), "--dry-run writes nothing")
        b.check(b.vitro("set", "A.icon", "fill=#FF0000").code == 0 && b.data("A.icon") == before && b.data("A Edited.icon") != before && b.assets("A Edited.icon") == b.assets("A.icon"), "the default is a new icon beside it")
        b.check(b.vitro("set", "A.icon", "--group", "Front", "name=Top", "-o", "N.icon").code == 0 && b.group("N.icon", 0)["name"] as? String == "Top", "name=")
        for bad in [["opacity=0.5"], ["--group", "Front", "opacity=2"], ["--group", "Front", "opacity=nan"], ["--group", "Front", "opacity=0.4", "shadow=blue"], ["--group", "Front", "fill=#FFF"],
                    ["fill=none"], ["fill=#12"], ["--unset", "fill"], ["--group", "Front", "name=X", "--appearance", "dark"], ["fill=#FFF", "--appearance", "clear-dark"],
                    ["fill=#FFF", "--platform", "ios"], ["fill"], [], ["--list", "fill=#FFF"], ["--group", "Front", "opacity=0.1", "opacity=0.2"]] {
            let code = b.vitroList(["set", "A.icon", "--in-place"] + bad).code
            b.check(code == 2 && b.data("A.icon") == before, "set \(bad.joined(separator: " ")): exit \(code), nothing written")
        }
        b.check(b.vitro("set", "A.icon", "--group", "Nope", "opacity=1", "--in-place").code == 3, "an unknown group")
        // (With its own Dark background, #101010: Vitro drew System Dark there until the stack was marked as Dark.)
        if CLI.ictoolPath() != nil { b.check(b.vitro("verify", "A.icon", "--size", "512").code == 0, "actool compiles the result and ictool draws it as Vitro does") }
        b.finish()
    }

    /// `--darkcheck folder`: what Dark draws for backgrounds, groups and layers with and without Dark values of their own
    /// (`RenderEngine.appearanceRules`, and the plate), against ictool. Headless.
    @MainActor static func runDarkCheck(folder: String) {
        let b = Bench(folder, "dark")
        guard CLI.ictoolPath() != nil else { print("darkcheck: needs Icon Composer's ictool"); exit(3) }
        for art in ["white", "blue"] {
            try? Bench.svg("<circle cx=\"300\" cy=\"300\" r=\"260\" fill=\"\(art == "white" ? "#FFFFFF" : "#2266FF")\"/>", 600)
                .write(to: b.file(art + ".svg"), atomically: true, encoding: .utf8)
        }
        let group = ["--group", "G"], layer = ["--layer", "G/art"]
        // The artwork, the background, and what is set in Dark only.
        var cases: [(String, String, [String])] = [("white", "#FF2020", []), ("blue", "#FF2020", []), ("white", "#202020", []), ("white", "automatic", [])]
        for f in ["automatic", "system-light", "#101010", "#FF0000", "linear:#FF0000,#0000FF", "automatic-gradient:#336699"] { cases.append(("white", "#FF2020", ["fill=" + f])) }
        for f in ["automatic", "none", "system-light", "#FFFFFF80", "automatic-gradient:#F0F0F0", "#00AA55"] { cases.append(("white", "#FF2020", layer + ["fill=" + f])) }
        for v in ["opacity=0.5", "blend-mode=multiply", "translucency=0.8", "shadow=neutral:0.9"] { cases.append(("white", "#FF2020", group + [v])) }
        for v in ["opacity=0.5", "glass=off"] { cases.append(("white", "#FF2020", layer + [v])) }
        for (n, (art, background, dark)) in cases.enumerated() {
            let icon = "\(n).icon"
            b.vitro("new", icon, "--group", "G=\(art).svg", "--background", background)
            b.vitro("set", icon, "--layer", "0", "--group", "G", "name=art", "--in-place")
            let set = dark.isEmpty ? 0 : b.vitroList(["set", icon, "--in-place", "--appearance", "dark"] + dark).code
            let run = b.vitro("verify", icon, "--size", "256", "--appearance", "dark")
            b.check(set == 0 && run.code == 0, "\(art) on \(background)\(dark.isEmpty ? "" : ", in Dark " + dark.joined(separator: " "))")
        }
        b.finish()
    }
}
