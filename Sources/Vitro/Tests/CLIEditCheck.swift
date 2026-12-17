import Foundation
import AppKit

/// The checks of `vitro new` and `vitro set`: each runs the commands in processes of their own, in a folder of its own
/// under the one given, and reads the icon.json they leave.
extension SelfTest {
    @MainActor final class Bench {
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

    /// The same JSON.
    static func same(_ a: Any?, _ b: Any?) -> Bool {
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
        if let doc = try? IconFile.read(b.file("A.icon")) { _ = try? IconFile.write(doc, to: b.file("A.icon")) }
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

    /// `--structurecheck folder`: `vitro add`, `remove`, `move`, `duplicate` and `merge`, and what a copied group's layers
    /// refer to. Headless.
    @MainActor static func runStructureCheck(folder: String) {
        let b = Bench(folder, "structure")
        for n in ["a", "b", "c", "d"] { try? Bench.svg("<circle cx=\"200\" cy=\"200\" r=\"150\" fill=\"#3366CC\"/>", 400).write(to: b.file(n + ".svg"), atomically: true, encoding: .utf8) }
        guard b.vitro("new", "S.icon", "--group", "One=a.svg,b.svg,c.svg", "--group", "Two=disc.svg,photo.png").code == 0,
              b.vitro("set", "S.icon", "--group", "One", "--in-place", "translucency=0.7", "shadow=chromatic:0.4").code == 0,
              b.vitro("set", "S.icon", "--layer", "One/b", "--in-place", "opacity=0.4", "--appearance", "dark").code == 0,
              b.vitro("set", "S.icon", "--layer", "One/b", "--in-place", "position=30,-20", "fill=#FF0000").code == 0 else { print("FAIL setting up"); exit(3) }

        func groups(_ icon: String) -> [[String: Any]] { b.root(icon)["groups"] as? [[String: Any]] ?? [] }
        func outline(_ icon: String) -> String {
            groups(icon).map { "\($0["name"] ?? "")(" + ($0["layers"] as? [[String: Any]] ?? []).map { "\($0["name"] ?? "")" }.joined(separator: ",") + ")" }.joined(separator: " ")
        }
        func layers(_ icon: String) -> [String: [String: Any]] {
            groups(icon).flatMap { $0["layers"] as? [[String: Any]] ?? [] }.reduce(into: [:]) { $0["\($1["name"] ?? "")"] = $1 }
        }
        func settings(_ g: [String: Any]?) -> [String: Any] { (g ?? [:]).filter { $0.key != "layers" && $0.key != "name" } }
        let start = "One(a,b,c) Two(disc,photo)"
        b.check(outline("S.icon") == start, "the icon to start from: \(outline("S.icon"))")

        /// One command on the same icon each time: its outline, and every layer and group that was there unchanged.
        func run(_ args: [String], _ expected: String, gone: Set<String> = [], code: Int32 = 0) {
            let out = "\(UUID().uuidString).icon"
            let r = b.vitroList([args[0], "S.icon"] + args.dropFirst() + ["-o", out])
            let was = layers("S.icon"), now = layers(out)
            let same = was.allSatisfy { gone.contains($0.key) ? now[$0.key] == nil : Self.same(now[$0.key], $0.value) }
            let kept = groups("S.icon").allSatisfy { g in groups(out).first { $0["name"] as? String == g["name"] as? String }.map { Self.same(settings($0), settings(g)) } ?? gone.contains("\(g["name"] ?? "")") }
            b.check(r.code == code && outline(out) == expected && same && kept,
                    "\(args.joined(separator: " ")) → \(outline(out))\(same && kept ? "" : ", something else changed") \(r.json["error"] ?? "")")
        }
        run(["move", "--layer", "a", "--backward"], "One(b,a,c) Two(disc,photo)")
        run(["move", "--layer", "a", "--back"], "One(b,c,a) Two(disc,photo)")
        run(["move", "--layer", "c", "--forward"], "One(a,c,b) Two(disc,photo)")
        run(["move", "--layer", "c", "--front"], "One(c,a,b) Two(disc,photo)")
        run(["move", "--layer", "a", "--below", "b"], "One(b,a,c) Two(disc,photo)")
        run(["move", "--layer", "c", "--above", "b"], "One(a,c,b) Two(disc,photo)")
        run(["move", "--layer", "a", "--layer", "c", "--back"], "One(b,a,c) Two(disc,photo)")
        run(["move", "--layer", "One/b", "--to", "Two"], "One(a,c) Two(b,disc,photo)")
        run(["move", "--group", "0", "--layer", "1", "--to", "1", "--below", "disc"], "One(a,c) Two(disc,b,photo)")
        run(["move", "--layer", "a", "--layer", "disc", "--new-group", "New"], "New(a,disc) One(b,c) Two(photo)")
        run(["move", "--layer", "photo", "--new-group", "New", "--back"], "One(a,b,c) Two(disc) New(photo)")
        run(["move", "--group", "One", "--back"], "Two(disc,photo) One(a,b,c)")
        run(["move", "--group", "Two", "--above", "One"], "Two(disc,photo) One(a,b,c)")
        run(["remove", "--layer", "a", "--layer", "Two/photo"], "One(b,c) Two(disc)", gone: ["a", "photo"])
        run(["remove", "--layer", "disc", "--layer", "photo"], "One(a,b,c) Two()", gone: ["disc", "photo"])
        run(["remove", "--group", "0"], "Two(disc,photo)", gone: ["One", "a", "b", "c"])
        run(["add", "d.svg", "--group", "Two"], "One(a,b,c) Two(d,disc,photo)")
        run(["add", "d.svg", "--group", "One", "--below", "a"], "One(a,d,b,c) Two(disc,photo)")
        run(["add", "d.svg", "--new-group", "New"], "New(d) One(a,b,c) Two(disc,photo)")
        run(["add", "d.svg", "--new-group", "New", "--below", "One"], "One(a,b,c) New(d) Two(disc,photo)")
        run(["duplicate", "--layer", "b"], "One(a,b copy,b,c) Two(disc,photo)")
        run(["duplicate", "--layer", "b", "--name", "glow"], "One(a,glow,b,c) Two(disc,photo)")
        run(["duplicate", "--group", "Two"], "One(a,b,c) Two copy(disc,photo) Two(disc,photo)")
        run(["merge", "--layer", "b", "--layer", "c", "--name", "m"], "One(a,m) Two(disc,photo)", gone: ["b", "c"])

        b.vitro("duplicate", "S.icon", "--layer", "b", "-o", "Copy.icon")
        let strip = { (l: [String: Any]?) in (l ?? [:]).filter { $0.key != "name" } }
        b.check(Self.same(strip(layers("Copy.icon")["b copy"]), strip(layers("S.icon")["b"])), "a copied layer has every value of its original, Dark's too")
        b.vitro("move", "S.icon", "--layer", "c", "--new-group", "New", "-o", "New.icon")
        b.check(Self.same(settings(groups("New.icon").first), settings(groups("S.icon").first)), "a new group has the settings of the one its layers came from")
        b.vitro("add", "S.icon", "a.svg", "d.svg", "--new-group", "Files", "-o", "Files.icon")
        b.check(outline("Files.icon") == "Files(a,d) " + start && b.assets("Files.icon").count == 7, "several files, top to bottom, one named as a file already there: \(outline("Files.icon")), \(b.assets("Files.icon").count) assets")

        // Positions stay as they are written; being drawn elsewhere is said.
        b.vitro("set", "S.icon", "--group", "Two", "scale=0.5", "position=100,0", "-o", "Off.icon")
        let notes = b.vitro("move", "Off.icon", "--layer", "a", "--to", "Two", "--in-place").json["notes"] as? [String] ?? []
        b.check(notes.count == 1 && notes[0].contains("100.0, 0.0") && notes[0].contains("400.0 → 200.0"), "to a group placed elsewhere: \(notes)")

        // Split and merged again: the same picture.
        b.vitro("new", "P.icon", "--group", "G=two, parts.svg")
        b.vitro("split", "P.icon", "-o", "Split.icon")
        let merge = b.vitro("merge", "Split.icon", "--group", "G", "-o", "Merged.icon")
        b.vitro("render", "P.icon", "--size", "512", "-o", "p.png"); b.vitro("render", "Merged.icon", "--size", "512", "-o", "m.png")
        func pixels(_ f: String) -> [UInt8] {
            guard let im = Rasterizer.load(path: b.file(f).path) else { return [] }
            var d = [UInt8](repeating: 0, count: im.width * im.height * 4)
            let ctx = CGContext(data: &d, width: im.width, height: im.height, bitsPerComponent: 8, bytesPerRow: im.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.draw(im, in: CGRect(x: 0, y: 0, width: im.width, height: im.height))
            return d
        }
        let (p, m) = (pixels("p.png"), pixels("m.png"))
        let most = zip(p, m).map { abs(Int($0) - Int($1)) }.max() ?? 255
        b.check(merge.code == 0 && !p.isEmpty && p.count == m.count && most <= 2, "split, then merged: at most \(most) levels from the original")
        b.vitro("new", "F.icon", "--group", "G=a.svg,b.svg")
        b.vitro("set", "F.icon", "--layer", "a", "fill=linear:#FF0000,#0000FF", "--in-place")
        let lost = b.vitro("merge", "F.icon", "--group", "G", "-o", "FM.icon").json["notes"] as? [String] ?? []
        b.check(lost.contains { $0.contains("“a”") && $0.contains("fill") }, "a gradient that is lost is said: \(lost)")

        // Refused, and nothing written.
        let before = b.data("S.icon")
        for (bad, code) in [(["move", "--layer", "a"], 2), (["move", "--layer", "a", "--above", "a"], 2), (["move", "--layer", "a", "--front", "--back"], 2), (["move", "--group", "One", "--to", "Two"], 2),
                            (["move", "--layer", "a", "--layer", "disc", "--back"], 2), (["move", "--layer", "a", "--to", "Nope"], 3), (["move", "--layer", "a", "--to", "Two", "--forward"], 2),
                            (["remove"], 2), (["remove", "--layer", "nope"], 3), (["remove", "--layer", "a", "--layer", "a"], 2), (["add", "d.svg"], 2), (["add", "--group", "One"], 2),
                            (["add", "none.svg", "--group", "One"], 3), (["add", "d.svg", "--group", "One", "--new-group", "N"], 2), (["merge", "--layer", "a"], 2),
                            (["merge", "--layer", "a", "--layer", "disc"], 3), (["merge", "--group", "Two"], 3), (["duplicate", "--group", "One", "--group", "Two", "--name", "x"], 2)] as [([String], Int32)] {
            let c = b.vitroList([bad[0], "S.icon"] + bad.dropFirst() + ["--in-place"]).code
            b.check(c == code && b.data("S.icon") == before, "\(bad.joined(separator: " ")): exit \(c), nothing written")
        }
        b.check(b.vitro("move", "S.icon", "--layer", "a", "--front", "--in-place").json["path"] is NSNull && b.data("S.icon") == before, "already there: nothing written")
        b.check(b.vitro("remove", "S.icon", "--layer", "a", "--dry-run", "--in-place").code == 0 && b.data("S.icon") == before, "--dry-run writes nothing")

        // A copied group's layers refer to each other, not to the originals (a highlight, an image fill, a crossing).
        var g = GroupModel(name: "G"), s1 = LayerModel(name: "s1", kind: .shape, x: 400, y: 512), s2 = LayerModel(name: "s2", kind: .shape, x: 600, y: 512)
        var h = LayerModel(name: "h", kind: .vector, x: 512, y: 512)
        h.highlight = EdgeHighlight(sources: [s1.id])
        s1.width = 300; s1.height = 300; s2.width = 300; s2.height = 300
        s2.fill = Fill(kind: .image); s2.fill.imageLayer = s1.id
        g.layers = [s1, s2, h]
        g.overrides = [CrossingOverride(a: s1.id, b: s2.id, x: 500, y: 512, state: .flipped)]
        let c = g.copied(), ids = c.layers.map(\.id)
        b.check(Set(ids).isDisjoint(with: g.layers.map(\.id)) && c.id != g.id && c.layers[2].highlight?.sources == [ids[0]] && c.layers[1].fill.imageLayer == ids[0]
                && c.overrides.first?.a == ids[0] && c.overrides.first?.b == ids[1], "a copied group's layers refer to the copies")
        var doc = IconFile.newDocument()
        doc.groups = [g]
        doc.settleFollowers()
        _ = try? IconFile.write(doc, to: b.file("H.icon"))
        let gone = b.vitro("remove", "H.icon", "--layer", "s1", "--in-place").json["notes"] as? [String] ?? []
        b.check(gone.contains { $0.contains("“h”") && $0.contains("edge highlight") } && gone.contains { $0.contains("“s2”") && $0.contains("fill") }, "removing a layer others follow: \(gone)")

        // The same edits from the sidebar and menus, through Store.
        let store = Store()
        store.document = doc
        let names = { store.document.groups.reversed().map { "\($0.name)(" + $0.layers.reversed().map(\.name).joined(separator: ",") + ")" }.joined(separator: " ") }
        let source = { (g: Int) in store.document.groups[g].layers.first { $0.name == "h" }?.highlight?.sources ?? [] }
        store.selection = .group(doc.groups[0].id)
        store.duplicateSelection()
        b.check(names() == "G(h,s2,s1) G(h,s2,s1)" && source(1) == [store.document.groups[1].layers[0].id] && source(0) == [store.document.groups[0].layers[0].id]
                && store.selection == .group(store.document.groups[1].id), "Duplicate on a group in the app: \(names())")
        store.deleteSelection()
        b.check(names() == "G(h,s2,s1)" && store.selection == nil, "Delete: \(names())")
        store.selection = .layer(doc.groups[0].layers[0].id)
        store.duplicateSelection()
        b.check(names() == "G(h,s2,s1,s1)" && store.document.groups[0].layers[1].x == 440, "Duplicate on a layer moves it 40 points: \(names())")
        store.moveLayersToNewGroup([doc.groups[0].layers[0].id], frontIndex: 1)
        b.check(names() == "G(h,s2,s1) Group(s1)" && store.document.groups[0].overrides.isEmpty, "dragged below the groups: \(names())")
        store.moveLayers([doc.groups[0].layers[0].id], toGroup: doc.groups[0].id, frontIndex: 1)
        store.moveGroups([store.document.groups[0].id], toFrontIndex: 0)
        b.check(names() == "Group() G(h,s1,s2,s1)", "layers and groups dragged: \(names())")

        if CLI.ictoolPath() != nil {
            for icon in ["New.icon", "Merged.icon", "Copy.icon"] { b.check(b.vitro("verify", icon, "--size", "512").code == 0, "\(icon): actool compiles it and ictool draws it as Vitro does") }
        }
        b.finish()
    }

    /// `--arrangecheck folder`: `vitro replace`, `align`, `distribute`, `flip` and `rotate`. Where layers end up is read
    /// from the saved icon without its "vitro" keys, as Icon Composer sees it. Headless.
    @MainActor static func runArrangeCheck(folder: String) {
        let b = Bench(folder, "arrange")
        // Artwork off the middle of its page, so that a page's center and the artwork's differ.
        try? Bench.svg("<rect x=\"100\" y=\"200\" width=\"200\" height=\"100\" fill=\"#FF3B30\"/>", 1024).write(to: b.file("a.svg"), atomically: true, encoding: .utf8)
        try? Bench.svg("<rect x=\"500\" y=\"300\" width=\"100\" height=\"200\" fill=\"#34C759\"/>", 1024).write(to: b.file("b.svg"), atomically: true, encoding: .utf8)
        try? Bench.svg("<rect x=\"700\" y=\"700\" width=\"50\" height=\"50\" fill=\"#007AFF\"/>", 1024).write(to: b.file("c.svg"), atomically: true, encoding: .utf8)
        guard b.vitro("new", "S.icon", "--group", "G=a.svg,b.svg,c.svg", "--group", "H=disc.svg,photo.png").code == 0 else { print("FAIL setting up"); exit(3) }

        /// What each layer draws, [x, y, width, height] on the canvas.
        func boxes(_ icon: String) -> [String: [Double]] {
            func plain(_ v: Any) -> Any {
                if let d = v as? [String: Any] { return d.filter { $0.key != "vitro" }.mapValues(plain) }
                return (v as? [Any])?.map(plain) ?? v
            }
            let copy = "plain-\(UUID().uuidString).icon"
            guard (try? FileManager.default.copyItem(at: b.file(icon), to: b.file(copy))) != nil,
                  let data = try? JSONSerialization.data(withJSONObject: plain(b.root(icon))),
                  (try? data.write(to: b.file(copy).appendingPathComponent("icon.json"))) != nil,
                  let doc = try? IconFile.read(b.file(copy)) else { return [:] }
            var out: [String: [Double]] = [:]
            for g in doc.groups { for l in g.layers { let f = doc.drawnFrame(of: l, in: g); out[l.name] = [f.minX, f.minY, f.width, f.height] } }
            return out
        }
        func close(_ x: [Double]?, _ y: [Double]) -> Bool { x?.count == y.count && zip(x ?? [], y).allSatisfy { abs($0 - $1) < 1 } }
        let start = boxes("S.icon")
        b.check(close(start["a"], [100, 200, 200, 100]) && close(start["b"], [500, 300, 100, 200]) && close(start["c"], [700, 700, 50, 50]) && close(start["disc"], [332, 332, 360, 360]), "the icon to start from: \(start)")

        func run(_ args: [String], from: String = "S.icon", _ expected: [String: [Double]], json: Bool = true) {
            let out = "\(UUID().uuidString).icon"
            let r = b.vitroList([args[0], from] + args.dropFirst() + ["-o", out])
            let now = boxes(out), was = boxes(from)
            let wrong = was.keys.filter { !close(now[$0], expected[$0] ?? was[$0]!) }.sorted()
            b.check(r.code == 0 && now.count == was.count && wrong.isEmpty, args.joined(separator: " ") + wrong.map { " \($0) \(now[$0] ?? [])" }.joined() + " \(r.json["error"] ?? "")")
        }
        run(["align", "left", "--layer", "a"], ["a": [0, 200, 200, 100]])
        run(["align", "center", "middle", "--layer", "a"], ["a": [412, 462, 200, 100]])
        run(["align", "bottom", "--layer", "a", "--layer", "b"], ["a": [100, 400, 200, 100]])
        run(["align", "right", "--group", "G"], ["a": [550, 200, 200, 100], "b": [650, 300, 100, 200]])
        run(["align", "top", "--group", "G", "--to", "canvas"], ["a": [100, 0, 200, 100], "b": [500, 0, 100, 200], "c": [700, 0, 50, 50]])
        run(["align", "center", "middle", "--group", "G", "--together"], ["a": [187, 237, 200, 100], "b": [587, 337, 100, 200], "c": [787, 737, 50, 50]])
        run(["align", "middle", "--layer", "a", "--layer", "disc", "--to", "canvas"], ["a": [100, 462, 200, 100]])
        run(["distribute", "horizontal", "--group", "G"], ["b": [450, 300, 100, 200]])
        run(["distribute", "vertical", "--group", "G", "--by", "centers"], ["b": [500, 387.5, 100, 200]])
        run(["flip", "horizontal", "--layer", "a"], [:])
        run(["flip", "horizontal", "--group", "G"], ["a": [550, 200, 200, 100], "b": [250, 300, 100, 200], "c": [100, 700, 50, 50]])
        run(["flip", "vertical", "--layer", "a", "--layer", "b", "--together"], ["a": [100, 400, 200, 100], "b": [500, 200, 100, 200]])
        run(["rotate", "90", "--layer", "a"], ["a": [150, 150, 100, 200]])
        run(["rotate", "90", "--group", "G"], ["a": [600, 150, 100, 200], "b": [400, 550, 200, 100], "c": [150, 750, 50, 50]])
        run(["rotate", "-90", "--layer", "a", "--layer", "b", "--together"], ["a": [200, 400, 100, 200], "b": [300, 100, 200, 100]])

        // In a group with a place and scale of its own the same holds on the canvas.
        b.vitro("set", "S.icon", "--group", "G", "scale=0.5", "position=40,-30", "-o", "Off.icon")
        let off = boxes("Off.icon")
        if let a = off["a"], let bb = off["b"] {
            run(["align", "center", "middle", "--layer", "a"], from: "Off.icon", ["a": [462, 487, 100, 50]])
            run(["align", "left", "--layer", "a", "--layer", "b"], from: "Off.icon", ["b": [a[0], bb[1], bb[2], bb[3]]])
            run(["align", "top", "--layer", "b", "--layer", "disc"], from: "Off.icon", bb[1] < 332 ? ["disc": [332, bb[1], 360, 360]] : ["b": [bb[0], 332, bb[2], bb[3]]])
        } else { b.check(false, "a scaled group: \(off)") }

        // Turned twice, set upright again, and flipped back: the original.
        b.vitro("rotate", "S.icon", "30", "--layer", "a", "-o", "T.icon")
        b.check((b.layer("T.icon", 0, 0)["vitro"] as? [String: Any])?["rotation"] as? Double == 30 && b.layer("T.icon", 0, 0)["image-name"] as? String == "a rotated.svg", "a turned layer shows a turned file")
        b.vitro("rotate", "T.icon", "15.5", "--layer", "a", "--in-place")
        b.check((b.layer("T.icon", 0, 0)["vitro"] as? [String: Any])?["rotation"] as? Double == 45.5, "turned again, from the original")
        b.vitro("rotate", "T.icon", "--to", "0", "--layer", "a", "--in-place")
        b.check(b.layer("T.icon", 0, 0)["image-name"] as? String == "a.svg" && close(boxes("T.icon")["a"], [100, 200, 200, 100]), "--to 0: the original file again")
        b.vitro("flip", "S.icon", "horizontal", "--group", "G", "-o", "F.icon")
        b.vitro("flip", "F.icon", "horizontal", "--group", "G", "--in-place")
        let back = boxes("F.icon")
        b.check(start.allSatisfy { close(back[$0.key], $0.value) } && b.assets("F.icon") == b.assets("S.icon"), "flipped twice: as it was")

        // An appearance's own position stays, the others follow.
        b.vitro("set", "S.icon", "--layer", "a", "position=5,5", "--appearance", "dark", "-o", "P.icon")
        let dark = { (icon: String) in ((b.layer(icon, 0, 0)["position-specializations"] as? [[String: Any]])?.first { $0["appearance"] as? String == "dark" }) }
        let own = dark("P.icon")
        let r = b.vitro("align", "P.icon", "left", "--layer", "a", "--in-place")
        b.check(own != nil && Self.same(own, dark("P.icon")) && close(boxes("P.icon")["a"], [0, 200, 200, 100]) && (r.json["notes"] as? [String])?.first?.contains("Dark") == true, "Dark's own position stays, and is said: \(r.json["notes"] ?? "")")

        // Another image.
        b.vitro("set", "S.icon", "--layer", "a", "opacity=0.5", "position=10,20", "-o", "R.icon")
        var replaced = b.vitro("replace", "R.icon", "b.svg", "--layer", "a", "-o", "R1.icon")
        let (old, new) = (b.layer("R.icon", 0, 0), b.layer("R1.icon", 0, 0))
        b.check(replaced.code == 0 && new["image-name"] as? String != "a.svg" && Self.same(old.filter { $0.key != "image-name" }, new.filter { $0.key != "image-name" }), "replace: the image alone changes (\(new["image-name"] ?? ""))")
        replaced = b.vitro("replace", "R.icon", "disc.svg", "--layer", "a", "--appearance", "dark", "-o", "R2.icon")
        func hidden(_ l: [String: Any]) -> [String: Bool] {
            var out: [String: Bool] = ["": l["hidden"] as? Bool ?? false]
            for s in l["hidden-specializations"] as? [[String: Any]] ?? [] { out[s["appearance"] as? String ?? ""] = s["value"] as? Bool }
            return out
        }
        let (twin, original) = (b.layer("R2.icon", 0, 0), b.layer("R2.icon", 0, 1))
        b.check(replaced.code == 0 && twin["name"] as? String == "a (Dark)" && twin["opacity"] as? Double == 0.5 && hidden(twin) == ["": true, "dark": false] && hidden(original) == ["": false, "dark": true]
                && (replaced.json["notes"] as? [String])?.count == 2, "replace for Dark: a copy shown only there, \(hidden(twin)) \(hidden(original))")
        let before = b.data("R2.icon")
        b.check(b.vitro("replace", "R2.icon", "b.svg", "--layer", "a", "--appearance", "dark", "--in-place").code == 3 && b.data("R2.icon") == before, "again on the original: refused, as it is hidden there")
        b.vitro("replace", "R2.icon", "b.svg", "--layer", "a (Dark)", "--in-place")
        b.check((b.group("R2.icon", 0)["layers"] as? [Any])?.count == 4 && Self.same(b.layer("R2.icon", 0, 1), original) && hidden(b.layer("R2.icon", 0, 0)) == ["": true, "dark": false], "the copy takes another image itself")
        let moved = b.vitro("align", "R2.icon", "left", "--group", "G", "-o", "R3.icon")
        b.check((moved.json["notes"] as? [String])?.contains { $0.contains("a (Dark)") } == true, "a layer only Dark shows is left out of a group's aligning, and said")
        b.vitro("link", "S.icon", "a.svg", "--layer", "a", "-o", "L.icon")
        let unlinked = b.vitro("replace", "L.icon", "b.svg", "--layer", "a", "--in-place").json["notes"] as? [String] ?? []
        b.check(unlinked.contains { $0.contains("no longer follows") } && (b.layer("L.icon", 0, 0)["vitro"] as? [String: Any])?["link"] == nil, "a linked layer's link goes: \(unlinked)")

        // Refused, and nothing written.
        let untouched = b.data("S.icon")
        for (bad, code) in [(["align", "--layer", "a"], 2), (["align", "sideways", "--layer", "a"], 2), (["align", "left", "right", "--layer", "a"], 2), (["align", "left"], 2), (["align", "left", "--layer", "a", "--to", "b"], 2),
                            (["distribute", "--group", "G"], 2), (["distribute", "horizontal", "--layer", "a", "--layer", "b"], 3), (["distribute", "horizontal", "--group", "G", "--by", "eye"], 2),
                            (["flip", "--layer", "a"], 2), (["rotate", "--layer", "a"], 2), (["rotate", "much", "--layer", "a"], 2), (["rotate", "10", "--to", "20", "--layer", "a"], 2), (["rotate", "--to", "20", "--group", "G"], 2),
                            (["replace", "--layer", "a"], 2), (["replace", "none.svg", "--layer", "a"], 3), (["replace", "b.svg"], 2), (["replace", "b.svg", "--layer", "a", "--appearance", "default"], 2)] as [([String], Int32)] {
            let c = b.vitroList([bad[0], "S.icon"] + bad.dropFirst() + ["--in-place"]).code
            b.check(c == code && b.data("S.icon") == untouched, "\(bad.joined(separator: " ")): exit \(c), nothing written")
        }
        b.check(b.vitro("align", "S.icon", "center", "middle", "--layer", "disc", "--in-place").json["path"] is NSNull && b.data("S.icon") == untouched, "already there: nothing written")
        b.check(b.vitro("rotate", "S.icon", "10", "--group", "G", "--dry-run", "--in-place").code == 0 && b.data("S.icon") == untouched, "--dry-run writes nothing")

        // The Arrange menu, through Store.
        let store = Store()
        if let doc = try? IconFile.read(b.file("S.icon")) {
            store.document = doc
            let box = { (n: String) -> [Double] in
                let d = store.document
                for g in d.groups { for l in g.layers where l.name == n { let f = d.drawnFrame(of: l, in: g); return [f.minX, f.minY, f.width, f.height] } }
                return []
            }
            let g = doc.groups.first { $0.name == "G" }!
            store.selection = .group(g.id)
            store.align(.right)
            store.distribute(.verticalCenters)
            b.check(close(box("a"), [550, 200, 200, 100]) && close(box("b"), [650, 387.5, 100, 200]), "the app: a group aligned and distributed")
            store.selection = .layer(g.layers.first { $0.name == "a" }!.id)
            store.align(.left)
            store.flip(horizontal: false)
            store.rotate(by: 90)
            let a = store.document.groups.flatMap(\.layers).first { $0.name == "a" }!
            b.check(a.rotation == -90 && a.flipped == true && close(box("a"), [50, 150, 100, 200]), "the app: a layer aligned, flipped and turned: \(a.rotation ?? 0)° \(box("a"))")
        } else { b.check(false, "reading S.icon") }

        if CLI.ictoolPath() != nil {
            b.vitro("rotate", "S.icon", "25", "--group", "G", "-o", "V.icon")
            for icon in ["V.icon", "R2.icon"] { b.check(b.vitro("verify", icon, "--size", "512").code == 0, "\(icon): actool compiles it and ictool draws it as Vitro does") }
        }
        b.finish()
    }

    /// `--effectscheck folder`: what only Vitro has in `vitro set` (a group's dispersion, fade and crossings, a layer's
    /// fills, bake-effects, follows), and `vitro highlight` and `intersect` against the app's. Headless.
    @MainActor static func runEffectsCheck(folder: String) {
        let b = Bench(folder, "effects")
        try? Bench.svg("<rect x=\"200\" y=\"400\" width=\"500\" height=\"200\" fill=\"#FF3B30\"/>", 1024).write(to: b.file("a.svg"), atomically: true, encoding: .utf8)
        try? Bench.svg("<rect x=\"400\" y=\"200\" width=\"200\" height=\"500\" fill=\"#34C759\"/>", 1024).write(to: b.file("b.svg"), atomically: true, encoding: .utf8)
        try? Bench.svg("<rect x=\"0\" y=\"0\" width=\"100\" height=\"100\" fill=\"#007AFF\"/>", 1024).write(to: b.file("far.svg"), atomically: true, encoding: .utf8)
        guard b.vitro("new", "S.icon", "--group", "Up=a.svg", "--group", "Low=b.svg,far.svg", "--background", "#1E3A8A").code == 0 else { print("FAIL setting up"); exit(3) }
        func read(_ icon: String) -> SceneDocument? { try? IconFile.read(b.file(icon)) }
        func layer(_ icon: String, _ name: String) -> LayerModel? { read(icon)?.groups.flatMap(\.layers).first { $0.name == name } }
        func group(_ icon: String, _ name: String) -> GroupModel? { read(icon)?.groups.first { $0.name == name } }
        func value(_ icon: String, _ target: [String], _ key: String, _ variant: String? = nil) -> String {
            let v = ((b.vitroList(["set", icon] + target + ["--list"]).json["objects"] as? [[String: Any]])?.first?["values"] as? [String: Any])?[key] as? [String: Any]
            return (variant.map { (v?["variants"] as? [String: String])?[$0] } ?? v?["value"] as? String) ?? "-"
        }
        func notes(_ r: (code: Int32, json: [String: Any])) -> String { (r.json["notes"] as? [String] ?? []).joined(separator: " | ") }

        /// Sets one value: it is listed as `listed`, and setting what is listed changes nothing.
        var n = 0
        @discardableResult func round(_ target: [String], _ key: String, _ given: String, _ listed: String? = nil, variant: [String] = []) -> String {
            n += 1
            let icon = "set\(n).icon"
            let r = b.vitroList(["set", "S.icon"] + target + ["\(key)=\(given)"] + variant + ["-o", icon])
            let now = value(icon, target, key, variant.isEmpty ? nil : "dark"), bytes = b.data(icon)
            let again = b.vitroList(["set", icon] + target + ["\(key)=\(now)"] + variant + ["--in-place"])
            b.check(r.code == 0 && now == (listed ?? given) && again.code == 0 && again.json["path"] is NSNull && b.data(icon) == bytes,
                    "\(key)=\(given)\(variant.isEmpty ? "" : " in Dark"): \(now) \(r.json["error"] ?? "")\(again.json["error"] ?? "")")
            return icon
        }
        let up = ["--group", "Up"], a = ["--layer", "a"]
        var icon = round(up, "dispersion", "40%", "0.4")
        b.check(group(icon, "Up")?.dispersion == 0.4, "dispersion is in the file")
        for f in ["bottom-to-top", "uniform", "outside-in:0.2,0.8", "inside-out:0,1:ease-in-out", "follow-light:0.1,0.9:0.2,0.1,0.8,0.7"] { round(up, "translucency-fade", f) }
        round(up, "translucency-fade", "outside-in:0,1", "outside-in")
        icon = round(up, "translucency-fade", "outside-in:0.2,0.8:ease-out")
        b.check(group(icon, "Up")?.fade == TranslucencyFade(direction: .outsideIn, start: 0.2, end: 0.8, curve: FadeCurve.Preset.easeOut.curve), "the fade is in the file")
        b.vitroList(["set", icon] + up + ["translucency-fade=top-to-bottom", "--in-place"])
        b.check((b.group(icon, 0)["vitro"]) == nil, "the default fade leaves nothing of it in the file")
        for c in ["merge", "overlap"] { round(up, "crossings", c) }
        round(a, "fill", "linear:#F00,#0F0 40%,#00F", "linear:#FF0000 0%,#00FF00 40%,#0000FF 100%")
        round(a, "fill", "linear:#F00,#0F0,#00F,#FFF@0,0,1,1", "linear:#FF0000 0%,#00FF00 33.33333%,#0000FF 66.66667%,#FFFFFF 100%@0,0,1,1")
        round(a, "fill", "linear:#F00 20%,#00F 0.8", "linear:#FF0000 20%,#0000FF 80%")
        round(a, "fill", "linear:#F00 0%,#00F 100%", "linear:#FF0000,#0000FF")
        round(a, "fill", "linear:#F00,#0F0 40%,#00F", "linear:#FF0000 0%,#00FF00 40%,#0000FF 100%", variant: ["--appearance", "dark"])
        round(a, "fill", "layer:b", "layer:Low/b")
        icon = round(a, "fill", "layer:Low/b", variant: ["--appearance", "dark"])
        b.check(layer(icon, "a")?.baseValue("fill") == .fill(Fill(kind: .automatic)), "only Dark's fill changes")
        b.vitroList(["set", "S.icon"] + a + ["fill=image:photo.png", "-o", "Photo.icon"])
        let listed = value("Photo.icon", a, "fill"), bytes = b.data("Photo.icon")
        b.check(listed.hasPrefix("image:") && listed.hasSuffix("Photo.icon/Assets/photo.png") && b.vitroList(["set", "Photo.icon"] + a + ["fill=" + listed, "--in-place"]).json["path"] is NSNull
                && b.data("Photo.icon") == bytes, "fill=image: \(listed)")
        round([], "bake-effects", "on")

        // What may not show is said.
        b.check(notes(b.vitroList(["set", "S.icon"] + up + ["dispersion=0.4", "--dry-run"])).contains("only with refraction"), "dispersion without refraction is said")
        let both = notes(b.vitroList(["set", "S.icon"] + up + ["dispersion=0.4", "refractivity=0.5,0.5", "--dry-run"]))
        b.check(!both.contains("only with refraction") && both.contains("vitro bake"), "with refraction, only that it must be baked")
        b.check(notes(b.vitroList(["set", "S.icon"] + up + ["translucency-fade=uniform", "translucency=off", "--dry-run"])).contains("only with translucency"), "a fade without translucency is said")

        // Highlights: as the app makes them, and following.
        b.vitro("highlight", "S.icon", "-o", "H.icon")
        func app(_ selection: (SceneDocument) -> Selection?, each: Bool) -> GroupModel? {
            let store = Store()
            store.document = read("S.icon")!
            store.selection = selection(store.document)
            store.addEdgeHighlight(each: each)
            _ = try? IconFile.write(store.document, to: b.file("App.icon"))
            return read("App.icon")?.groups.last
        }
        func alike(_ x: GroupModel?, _ y: GroupModel?) -> Bool {
            guard let x, let y, x.layers.count == y.layers.count else { return false }
            var p = x, q = y
            p.id = q.id; p.icon = nil; q.icon = nil
            for i in p.layers.indices {
                guard p.layers[i].highlight?.sources.count == q.layers[i].highlight?.sources.count else { return false }
                p.layers[i].id = q.layers[i].id
                p.layers[i].icon = nil; q.layers[i].icon = nil
                p.layers[i].highlight = nil; q.layers[i].highlight = nil
            }
            return p == q
        }
        b.check(alike(read("H.icon")?.groups.last, app({ _ in nil }, each: false)) && layer("H.icon", "Outline Highlight")?.highlight?.sources.count == 3, "highlight: the app's, around every layer")
        b.vitro("highlight", "S.icon", "--group", "Low", "--each", "-o", "Each.icon")
        b.check(alike(read("Each.icon")?.groups.last, app({ .group($0.groups.first { $0.name == "Low" }!.id) }, each: true)), "--each: the app's, one per layer")
        b.vitro("set", "S.icon", "--group", "Up", "specular=inside", "--appearance", "dark", "-o", "Spec.icon")
        b.vitro("highlight", "Spec.icon", "--layer", "a", "--only-edge", "--name", "Edge", "--in-place")
        b.check(group("Spec.icon", "Edge")?.specular == .inside && group("Spec.icon", "Up")?.specular == .off && group("Spec.icon", "Up")?.variants == nil && group("Spec.icon", "Low")?.specular == .automatic,
                "--only-edge: the sources' group draws no edge in any appearance, the others do")
        func box(_ icon: String, _ name: String) -> CGRect {
            guard let d = read(icon), let l = d.groups.flatMap(\.layers).first(where: { $0.name == name }) else { return .null }
            return d.drawnBox([l.id])
        }
        func close(_ r: CGRect, _ x: Double, _ y: Double, _ w: Double, _ h: Double) -> Bool { abs(r.minX - x) < 1 && abs(r.minY - y) < 1 && abs(r.width - w) < 1 && abs(r.height - h) < 1 }
        b.check(value("Spec.icon", ["--layer", "a Highlight"], "follows") == "Up/a", "follows is listed")
        b.vitro("set", "Spec.icon", "--layer", "a", "position=50,-20", "--in-place")
        b.check(close(box("Spec.icon", "a Highlight"), 250, 380, 500, 200), "a highlight follows its layer: \(box("Spec.icon", "a Highlight"))")
        b.vitro("rotate", "Spec.icon", "90", "--layer", "a", "--in-place")
        b.check(close(box("Spec.icon", "a Highlight"), 400, 230, 200, 500), "and turns with it: \(box("Spec.icon", "a Highlight"))")
        b.check(b.vitro("set", "Spec.icon", "--layer", "a Highlight", "position=0,0", "--in-place").code == 3, "it can't be placed by hand")
        b.vitro("set", "Spec.icon", "--layer", "a Highlight", "follows=off", "--in-place")
        b.vitro("set", "Spec.icon", "--layer", "a", "position=0,0", "--in-place")
        b.check(layer("Spec.icon", "a Highlight")?.highlight == nil && close(box("Spec.icon", "a Highlight"), 400, 230, 200, 500), "follows=off: it stays")

        // Intersections.
        b.vitro("intersect", "S.icon", "--layer", "a", "--layer", "b", "-o", "I.icon")
        let made = layer("I.icon", "a ∩ b")
        b.check(made?.glass == false && close(box("I.icon", "a ∩ b"), 400, 400, 200, 200) && read("I.icon")?.groups.first { $0.name == "Low" }?.layers.map(\.name) == ["far", "b", "a ∩ b"], "intersect: where they overlap, above the lower one")
        b.vitro("set", "I.icon", "--layer", "b", "position=100,0", "--in-place")
        b.check(close(box("I.icon", "a ∩ b"), 500, 400, 200, 200) && value("I.icon", ["--layer", "a ∩ b"], "follows") == "Low/b ∩ Up/a", "it follows: \(box("I.icon", "a ∩ b"))")
        b.vitro("intersect", "S.icon", "--layer", "b", "--layer", "a", "--name", "Cross", "-o", "I2.icon")
        b.check(layer("I2.icon", "Cross")?.vector?.d == made?.vector?.d, "either order, with a name")

        // Refused, and nothing written.
        let before = b.data("S.icon")
        for (bad, code) in [(["set", "dispersion=0.4"], 2), (["set", "--group", "Up", "dispersion=2"], 2), (["set", "--group", "Up", "dispersion=0.4", "--appearance", "dark"], 2),
                            (["set", "--group", "Up", "translucency-fade=sideways"], 2), (["set", "--group", "Up", "translucency-fade=outside-in:0.5,0.5"], 2), (["set", "--group", "Up", "translucency-fade=outside-in:0,1:wavy"], 2),
                            (["set", "--group", "Up", "translucency-fade=uniform:0,1"], 2), (["set", "--group", "Up", "crossings=knot"], 2), (["set", "--layer", "a", "follows=b"], 2),
                            (["set", "--layer", "a", "fill=linear:#F00"], 2), (["set", "--layer", "a", "fill=linear:#F00 50%,#0F0 20%,#00F"], 2), (["set", "fill=linear:#F00,#0F0,#00F"], 2), (["set", "fill=image:photo.png"], 2),
                            (["set", "--layer", "a", "fill=image:none.png"], 3), (["set", "--layer", "a", "fill=layer:none"], 3), (["set", "--layer", "a", "fill=layer:Up/a"], 2),
                            (["intersect", "--layer", "a"], 2), (["intersect", "--layer", "a", "--layer", "far"], 3), (["highlight", "--layer", "none"], 3)] as [([String], Int32)] {
            let c = b.vitroList([bad[0], "S.icon"] + bad.dropFirst() + ["--in-place"]).code
            b.check(c == code && b.data("S.icon") == before, "\(bad.joined(separator: " ")): exit \(c), nothing written")
        }

        if CLI.ictoolPath() != nil {
            // Fills written into the artwork, and the layers that follow: Icon Composer draws them as Vitro does.
            b.vitroList(["set", "S.icon"] + a + ["fill=linear:#F00,#0F0 40%,#00F", "-o", "Fills.icon"])
            b.vitro("set", "Fills.icon", "--layer", "b", "fill=image:photo.png", "--appearance", "dark", "--in-place")
            for icon in ["Fills.icon", "H.icon", "I.icon"] { b.check(b.vitro("verify", icon, "--size", "512").code == 0, "\(icon): ictool draws it as Vitro does") }
            // A group's effects, once baked.
            b.vitro("set", "S.icon", "--group", "Up", "refractivity=0.8,0.8", "dispersion=0.9", "translucency=0.8", "translucency-fade=bottom-to-top", "-o", "Fx.icon")
            let changed = b.vitro("check", "Fx.icon").json["problems"] as? [[String: Any]] ?? []
            b.check(changed.contains { $0["code"] as? String == "vitro-effects" }, "check says what Icon Composer leaves out")
            let baked = b.vitro("set", "Fx.icon", "bake-effects=on", "--in-place")
            b.check(baked.code == 0 && !Residual.assets(in: b.file("Fx.icon")).isEmpty && b.vitro("verify", "Fx.icon", "--size", "512", "--appearance", "default,dark").code == 0, "bake-effects=on: baked in, and drawn alike in Default and Dark")
            var crashed = 0
            for i in 0..<12 where b.vitro("render", "Fx.icon", "--size", "128", "-o", "fx\(i).png").code != 0 { crashed += 1 }
            b.check(crashed == 0, "dispersion with a fade, 12 times: \(crashed) crashed")
            b.vitro("set", "Fx.icon", "bake-effects=off", "--in-place")
            b.check(Residual.assets(in: b.file("Fx.icon")).isEmpty && group("Fx.icon", "Up")?.dispersion == 0.9, "off: the baked pictures go, the settings stay")
        }
        b.finish()
    }

    /// `--drawcheck folder`: `vitro draw`, `combine`, `outline` and `crossings`, and the keys a drawn layer has in
    /// `vitro set`: each as the app makes it, read back, and what --list shows set back unchanged. Headless.
    @MainActor static func runDrawCheck(folder: String) {
        let b = Bench(folder, "draw")
        b.vitro("new", "E.icon", "--background", "#1E3A8A")
        func read(_ icon: String) -> SceneDocument? { try? IconFile.read(b.file(icon)) }
        func layer(_ icon: String, _ name: String) -> LayerModel? { read(icon)?.groups.flatMap(\.layers).first { $0.name == name } }
        func values(_ icon: String, _ name: String) -> [String: String] {
            let v = (b.vitroList(["set", icon, "--layer", name, "--list"]).json["objects"] as? [[String: Any]])?.first?["values"] as? [String: Any] ?? [:]
            return v.compactMapValues { ($0 as? [String: Any])?["value"] as? String }
        }
        func plain(_ l: LayerModel?) -> LayerModel? { l.map { var m = $0; m.id = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!; m.icon = nil; m.name = ""; return m } }

        // Each kind as Insert makes it, saved and opened again as what it is.
        for kind in CLI.drawKinds {
            let r = b.vitro("draw", "E.icon", kind, "--new-group", "G", "--name", "L", "-o", "\(kind).icon")
            let store = Store()
            store.document = read("E.icon")!
            store.selection = nil
            switch kind {
            case "text": store.addText()
            case "ring": store.addConcentricRing()
            case "grid": store.addBlueprintGrid()
            default: store.addShape(ShapeSpec.Kind(rawValue: kind)!)
            }
            let app = store.document.groups.last?.layers.last
            b.check(r.code == 0 && plain(layer("\(kind).icon", "L")) != nil && plain(layer("\(kind).icon", "L")) == plain(app), "draw \(kind): the app's \(r.json["error"] ?? "")")

            // What is listed, set back one by one and all at once.
            let before = b.data("\(kind).icon"), all = values("\(kind).icon", "L")
            let own = layer("\(kind).icon", "L").map(CLI.contentKeys) ?? []
            b.check(!own.isEmpty && own.allSatisfy { all[$0] != nil }, "\(kind): \(own.map { "\($0)=\(all[$0] ?? "?")" }.joined(separator: " "))")
            let again = b.vitroList(["set", "\(kind).icon", "--layer", "L"] + own.map { "\($0)=\(all[$0] ?? "")" } + ["--in-place"])
            b.check(again.code == 0 && again.json["path"] is NSNull && b.data("\(kind).icon") == before, "\(kind): the listed values set back change nothing \(again.json["error"] ?? "")")
        }

        /// Draws with values, and gives those of them that are not listed as given.
        func differing(_ kind: String, _ given: [String: String], _ icon: String) -> String {
            let r = b.vitroList(["draw", "E.icon", kind] + given.map { "\($0.key)=\($0.value)" } + ["--new-group", "G", "--name", "L", "-o", icon])
            let now = values(icon, "L")
            return ((r.json["error"] as? String).map { [$0] } ?? []).joined() + given.filter { now[$0.key] != $0.value }.map { "\($0.key)=\(now[$0.key] ?? "?")" }.joined(separator: " ")
        }
        for (kind, given) in [("rectangle", ["size": "300x200", "corner": "40", "continuous": "on", "position": "10,-20", "opacity": "0.5"]),
                              ("ellipse", ["size": "300x200.5"]), ("polygon", ["size": "300x200", "sides": "8", "corner": "12"]),
                              ("star", ["size": "300x200", "points": "7", "inner": "0.3", "corner": "5", "fill": "#FFD60A"]), ("superellipse", ["size": "500x500", "exponent": "4.5"]),
                              ("text", ["text": "One\\nTwo \\\\ 三", "font": "New York", "weight": "bold", "font-size": "180", "italic": "on", "underline": "on", "strikethrough": "on", "tracking": "0.05", "line-height": "0.9", "align": "left"]),
                              ("text", ["text": "Aa", "font": "Helvetica Neue", "weight": "Condensed Bold"]),
                              ("ring", ["distance": "100", "thickness": "20", "corners": "equal-gap", "min-corner": "30"]), ("ring", ["edge": "circle", "distance": "-10"]),
                              ("grid", ["line-width": "4", "edge": "circle"])] as [(String, [String: String])] {
            let wrong = differing(kind, given, "v-\(kind)-\(given.count).icon")
            b.check(wrong.isEmpty, "draw \(kind) \(given.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " ")) \(wrong)")
        }
        b.check(layer("v-text-10.icon", "L")?.text == "One\nTwo \\ 三", "a text's lines and backslash")
        b.vitro("draw", "E.icon", "star", "points=6", "size=500", "--new-group", "G", "--name", "L", "-o", "Six.icon")
        let six = layer("Six.icon", "L")
        b.check(six?.height == 500 && six?.width == (500 * Shapes.regularAspect(ShapeSpec(kind: .star, sides: 6))).rounded(), "one size number: the regular star for its points, \(six?.width ?? 0) × \(six?.height ?? 0)")

        // Changing them, and what follows.
        b.vitro("draw", "E.icon", "rectangle", "size=400x200", "--new-group", "G", "--name", "a", "-o", "S.icon")
        b.vitro("draw", "S.icon", "rectangle", "size=200x400", "--group", "G", "--name", "b", "--in-place")
        b.vitro("draw", "S.icon", "ellipse", "size=100", "--group", "G", "--back", "--name", "c", "--in-place")
        b.check(read("S.icon")?.groups.first?.layers.map(\.name) == ["c", "a", "b"], "placed as add places")
        b.vitro("highlight", "S.icon", "--layer", "a", "-o", "H.icon")
        b.vitro("set", "H.icon", "--layer", "a", "shape=ellipse", "size=600x300", "--in-place")
        let h = read("H.icon"), hl = h?.groups.last?.layers.first
        b.check(hl.map { h!.drawnBox([$0.id]).width.rounded() } == 600 && layer("H.icon", "a")?.shapeKind == .ellipse, "shape= and size=, and a highlight follows")

        // Combine: as the model's, which the app calls.
        for op in PathOperation.allCases {
            let r = b.vitro("combine", "S.icon", op.rawValue, "--layer", "a", "--layer", "b", "-o", "c-\(op.rawValue).icon")
            var doc = read("S.icon")!
            let ids = doc.groups[0].layers.filter { ["a", "b"].contains($0.name) }.map(\.id)
            _ = try? doc.combineLayers(ids, op)
            let now = read("c-\(op.rawValue).icon")?.groups.first?.layers ?? []
            b.check(r.code == 0 && now.map(\.name) == doc.groups[0].layers.map(\.name) && now.map(\.vector?.d) == doc.groups[0].layers.map(\.vector?.d), "combine \(op.rawValue): \(now.map(\.name))")
        }
        b.vitro("combine", "S.icon", "union", "--group", "G", "--name", "All", "-o", "All.icon")
        b.check(read("All.icon")?.groups.first?.layers.map(\.name) == ["All"], "a whole group, with a name")
        let wide = values("All.icon", "All")["size"]
        b.vitro("set", "All.icon", "--layer", "All", "size=200", "--in-place")
        b.check(wide == "400x400" && values("All.icon", "All")["size"] == "200x200", "vector art has a size: \(wide ?? "?")")

        // Text into shapes: drawn in the same place, and the same but for the edges' antialiasing (the two layers' bitmaps
        // start at different fractions of a pixel: 0.26 levels at 512 px, 0.10 at 1024, 0.08 at 2048).
        func box(_ icon: String) -> CGRect { read(icon).flatMap { d in EdgeHighlights.outline(d.groups[0].layers[0], in: d.groups[0], document: d)?.boundingBoxOfPath } ?? .null }   // (a text's own box has room around its glyphs)
        let was = box("v-text-10.icon")
        b.vitro("render", "v-text-10.icon", "--size", "1024", "-o", "t1.png")
        b.vitro("outline", "v-text-10.icon", "--layer", "L", "--in-place")
        b.vitro("render", "v-text-10.icon", "--size", "1024", "-o", "t2.png")
        func pixels(_ name: String) -> [UInt8] {
            guard let s = CGImageSourceCreateWithURL(b.file(name) as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil),
                  let c = CGContext(data: nil, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: i.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
            c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
            return Array(UnsafeRawBufferPointer(start: c.data, count: i.width * 4 * i.height))
        }
        let t1 = pixels("t1.png"), t2 = pixels("t2.png")
        let mean = t1.isEmpty || t1.count != t2.count ? 255 : zip(t1, t2).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(t1.count)
        b.check(layer("v-text-10.icon", "L")?.kind == .vector && mean < 0.2, "outline: a vector layer drawn as the text was (\(mean) levels)")
        let now = box("v-text-10.icon")
        b.check(max(abs(was.minX - now.minX), abs(was.minY - now.minY), abs(was.maxX - now.maxX), abs(was.maxY - now.maxY)) < 0.01, "and where it was: \(was), \(now)")

        // Crossings: a # of four bars.
        b.vitro("new", "X.icon")
        for (n, (name, size, at)) in [("left", "80x600", "-120,0"), ("right", "80x600", "120,0"), ("top", "600x80", "0,-120"), ("bottom", "600x80", "0,120")].enumerated() {
            b.vitroList(["draw", "X.icon", "rectangle", "size=\(size)", "corner=0", "position=\(at)", "--name", name, "--in-place"] + (n == 0 ? ["--new-group", "G"] : ["--group", "G"]))
        }
        b.check(b.vitro("crossings", "X.icon", "--group", "G").code == 3, "a group whose crossings are off is refused")
        b.vitro("set", "X.icon", "--group", "G", "crossings=overlap", "--in-place")
        func crossings(_ icon: String) -> [[String: Any]] { (b.vitro("crossings", icon, "--list").json["groups"] as? [[String: Any]])?.first?["crossings"] as? [[String: Any]] ?? [] }
        func states(_ icon: String) -> [String] { crossings(icon).map { "\($0["over"] ?? "") \($0["state"] ?? "")" } }
        b.check(states("X.icon") == ["top normal", "top normal", "bottom normal", "bottom normal"]
                && crossings("X.icon").map { ($0["center"] as? [Double] ?? []).map { Int($0.rounded()) } } == [[392, 392], [632, 392], [392, 632], [632, 632]], "numbered from the top, then the left: \(states("X.icon"))")
        b.vitro("crossings", "X.icon", "1=flipped", "2=merged", "--in-place")
        b.check(states("X.icon") == ["top normal", "right flipped", "bottom merged", "bottom normal"], "set one by one: \(states("X.icon"))")
        let set = b.data("X.icon")
        b.check(b.vitro("crossings", "X.icon", "1=flipped", "--in-place").json["path"] is NSNull && b.data("X.icon") == set, "set again: nothing written")
        b.vitro("crossings", "X.icon", "1=normal", "--in-place")
        b.check(states("X.icon")[1] == "top normal", "back to normal")
        b.vitro("crossings", "X.icon", "--reset", "--in-place")
        b.vitro("crossings", "X.icon", "--weave", "-o", "W.icon")
        var woven = read("X.icon")!
        woven.groups[0].overrides = woven.woven(woven.groups[0].id) ?? []
        b.check(read("W.icon")?.groups[0].overrides == woven.groups[0].overrides && Set(states("W.icon").map { $0.split(separator: " ").first ?? "" }).count == 4, "--weave: the app's, each bar over once: \(states("W.icon"))")

        // Refused, and nothing written.
        b.vitro("draw", "S.icon", "ring", "--new-group", "R", "--in-place")
        b.vitro("draw", "S.icon", "ellipse", "size=20", "position=400,400", "--group", "G", "--name", "far", "--in-place")
        let before = b.data("S.icon"), x = b.data("X.icon")
        for (bad, code) in [("draw S.icon", 2), ("draw S.icon blob --group G", 2), ("draw S.icon star", 2), ("draw S.icon star --group None", 3), ("draw S.icon star sides=5 --group G", 2), ("draw S.icon star points=2 --group G", 2),
                            ("draw S.icon star points=5.5 --group G", 2), ("draw S.icon star size=3x4x5 --group G", 2), ("draw S.icon star size=0 --group G", 2), ("draw S.icon star size=x --group G", 2), ("draw S.icon star name=x --group G", 2),
                            ("draw S.icon star size=5 size=6 --group G", 2), ("draw S.icon ellipse corner=5 --group G", 2), ("draw S.icon text text= --group G", 2), ("draw S.icon text font=Nonesuch --group G", 3),
                            ("draw S.icon text weight=huge --group G", 2), ("draw S.icon ring position=5,5 --group G", 3), ("draw S.icon ring edge=circle corners=concentric --group G", 2), ("draw S.icon grid edge=oval --group G", 2),
                            ("set S.icon --layer a points=5", 2), ("set S.icon --layer a corner=5 --appearance dark", 2), ("set S.icon --layer a shape=blob", 2), ("set S.icon --group G size=5", 2),
                            ("combine S.icon --group G", 2), ("combine S.icon weld --group G", 2), ("combine S.icon union --layer a", 2), ("combine S.icon intersect --layer a --layer far", 3), ("combine S.icon divide --layer a --layer b --name n", 2),
                            ("combine S.icon union --layer G/a --layer R/0", 3), ("outline S.icon --layer a", 3), ("outline S.icon --group G", 3),
                            ("crossings X.icon 9=flipped", 3), ("crossings X.icon 1=over", 2), ("crossings X.icon 1=flipped 1=merged", 2), ("crossings X.icon 1=flipped --weave", 2), ("crossings X.icon --weave --list", 2), ("crossings S.icon --weave", 3)] as [(String, Int32)] {
            let c = b.vitroList(bad.split(separator: " ").map(String.init) + ["--in-place"]).code
            b.check(c == code && b.data("S.icon") == before && b.data("X.icon") == x, "\(bad): exit \(c), nothing written")
        }

        if CLI.ictoolPath() != nil {
            for icon in ["v-star-5.icon", "v-text-10.icon", "v-ring-4.icon", "grid.icon", "c-exclude.icon", "c-divide.icon"] {
                b.check(b.vitro("verify", icon, "--size", "512").code == 0, "\(icon): ictool draws it as Vitro does")
            }
        }
        b.finish()
    }

    /// `--fitgridcheck folder`: `vitro fit-grid` against Arrange ▸ Fit to Grid, and `export iconset --sizes` by device
    /// against the export window's presets. Headless.
    @MainActor static func runFitGridCheck(folder: String) {
        let b = Bench(folder, "fitgrid")
        try? Bench.svg("<rect x=\"100\" y=\"200\" width=\"300\" height=\"100\" fill=\"#FF3B30\"/>", 1024).write(to: b.file("a.svg"), atomically: true, encoding: .utf8)
        b.vitro("new", "S.icon", "--group", "G=a.svg,photo.png")
        b.vitro("draw", "S.icon", "star", "size=300", "position=90,-60", "corner=10", "--group", "G", "--name", "star", "--in-place")
        b.vitro("draw", "S.icon", "text", "text=Ag", "--new-group", "T", "--name", "text", "--in-place")
        b.vitro("draw", "S.icon", "ring", "--new-group", "R", "--name", "ring", "--in-place")
        b.vitro("highlight", "S.icon", "--layer", "star", "--in-place")
        b.vitro("set", "S.icon", "--group", "G", "position=30,10", "scale=0.8", "--in-place")
        func read(_ icon: String) -> SceneDocument { try! IconFile.read(b.file(icon)) }
        func layer(_ d: SceneDocument, _ name: String) -> LayerModel { d.groups.flatMap(\.layers).first { $0.name == name }! }

        /// Where everything lies, for comparing two documents.
        func places(_ d: SceneDocument) -> [Double] {
            d.groups.flatMap { g in [g.x, g.y, g.scale] + g.layers.flatMap { l -> [Double] in
                let f = ArtworkExtent.bounds(l, in: g, document: d)
                return [f.minX, f.minY, f.width, f.height, l.scale, l.radius, l.fontSize, l.ring?.distance ?? 0, l.ring?.thickness ?? 0]
            } }
        }
        func alike(_ x: SceneDocument, _ y: SceneDocument) -> Bool { let p = places(x), q = places(y); return p.count == q.count && zip(p, q).allSatisfy { abs($0 - $1) < 0.01 } }
        let targets: [(String, GridTarget)] = [("canvas", .canvas), ("square:768", .square768), ("square:512", .square512), ("square:256", .square256), ("circle:820", .circle820), ("circle:512", .circle512), ("circle:204", .circle204)]
        func run(_ name: String, _ target: GridTarget, _ who: [String], _ options: [String] = []) {
            let icon = "\(UUID().uuidString).icon"
            let r = b.vitroList(["fit-grid", "S.icon", name] + who + options + ["-o", icon])
            var doc = read("S.icon")
            let subject: FitSubject = who.isEmpty ? .canvas : who[0] == "--group" ? .group(doc.groups.first { $0.name == who[1] }!.id) : .layer(layer(doc, who[1]).id)
            let edge = options.firstIndex(of: "--ring-edge").flatMap { RingEdge(rawValue: options[$0 + 1]) } ?? .inside
            doc = doc.fittedToGrid(subject, target, keepCentre: options.contains("--keep-center"), inside: !options.contains("--longest-side"), ringEdge: edge)!
            doc.settleFollowers()
            let what = "\(name) \((who + options).joined(separator: " "))"
            guard r.code == 0, FileManager.default.fileExists(atPath: b.file(icon).path) else { b.check(false, "\(what): \(r.json["error"] ?? r.json)"); return }
            b.check(alike(read(icon), doc), "\(what): the app's")
            let bytes = b.data(icon)
            let again = b.vitroList(["fit-grid", icon, name] + who + options + ["--in-place"])
            b.check(again.code == 0 && again.json["path"] is NSNull && b.data(icon) == bytes, "\(what), again: nothing written")
        }
        for (name, target) in targets {
            run(name, target, ["--layer", "star"])
            run(name, target, ["--group", "G"])
            run(name, target, [])
            run(name, target, ["--layer", "ring"])
        }
        run("square:512", .square512, ["--layer", "a"])
        run("circle:512", .circle512, ["--layer", "photo"])
        run("square:512", .square512, ["--layer", "text"])
        run("circle:512", .circle512, ["--group", "G"], ["--longest-side"])
        run("square:512", .square512, ["--layer", "star"], ["--keep-center"])
        for e in RingEdge.allCases { run("circle:820", .circle820, ["--layer", "ring"], ["--ring-edge", e.rawValue]) }

        // What the menu offers: a ring too, but not a highlight.
        let menu = read("S.icon")
        b.check(["star", "text", "ring"].allSatisfy { menu.canFit(.layer(layer(menu, $0).id)) } && !menu.canFit(.layer(layer(menu, "star Highlight").id)), "Fit to Grid is offered for layers and a ring, not for a highlight")

        // The numbers themselves, without the model's help.
        b.vitro("fit-grid", "S.icon", "square:512", "--group", "G", "-o", "N.icon")
        let n = read("N.icon"), g = n.groups.first { $0.name == "G" }!
        let box = g.layers.map { ArtworkExtent.bounds($0, in: g, document: n) }.reduce(CGRect.null) { $0.union($1) }
        b.check(abs(max(box.width, box.height) - 512) < 0.1 && abs(box.midX - 512) < 0.1 && abs(box.midY - 512) < 0.1, "512 pt across, centered: \(box)")
        let star = ArtworkExtent.bounds(layer(n, "star"), in: g, document: n), mark = n.drawnBox([layer(n, "star Highlight").id])
        b.check(abs(star.midX - mark.midX) < 0.5 && abs(star.width - mark.width) < 0.5, "the star's highlight follows")

        // An appearance's own place stays, and the others follow the base.
        b.vitro("set", "S.icon", "--layer", "star", "position=0,200", "--appearance", "dark", "-o", "D.icon")
        let d = b.vitro("fit-grid", "D.icon", "square:512", "--layer", "star", "--in-place")
        let v = layer(read("D.icon"), "star").variants
        var plain = read("S.icon")
        plain = plain.fittedToGrid(.layer(layer(plain, "star").id), .square512, keepCentre: false, inside: true, ringEdge: .inside)!
        let want = layer(plain, "star"), own = v?.specialized["dark"]?["position"]
        if case .position(let x, let y, _)? = v?.base["position"], case .position(let dx, let dy, _)? = own {
            b.check(abs(x - want.x) < 0.01 && abs(y - want.y) < 0.01 && dx == 512 && dy == 712 && (d.json["notes"] as? [String])?.count == 1, "Dark keeps its own position, noted")
        } else { b.check(false, "Dark keeps its own position: \(String(describing: v))") }

        // Sizes by device: the files of the window's presets.
        func files(_ arguments: [String]) -> (code: Int32, names: Set<String>) {
            let r = b.vitroList(["export", "iconset"] + arguments)
            return (r.code, Set((r.json["files"] as? [String] ?? []).map { URL(fileURLWithPath: $0).lastPathComponent }))
        }
        let all = files(["E.icon", "-o", "none"]).code
        b.vitro("new", "E.icon", "--group", "G=disc.svg")
        let columns = ExportColumn.all(for: read("E.icon"), custom: "300")
        let presets = ExportPreset.all(current: .default, platform: .square)
        func count(_ id: String) -> Int { presets.first { $0.id == id }!.cells(ExportColumn.all(for: read("E.icon"), custom: "")).count }
        func tokens(_ names: Set<String>, _ test: (ExportColumn) -> Bool) -> Bool { let t = columns.filter(test).map(\.token); return names.count == t.count && t.allSatisfy { k in names.contains { $0.contains(k + ".") || $0.hasSuffix(k + ".png") } } }
        let mac = files(["E.icon", "--sizes", "mac", "--appearance", "default", "-o", "mac"]), ios = files(["E.icon", "--sizes", "ios", "--appearance", "default", "-o", "ios"])
        b.check(all == 3 && mac.names.count == count("mac") && tokens(mac.names) { $0.device == .mac }, "--sizes mac: the Mac Set, \(mac.names.count) files")
        b.check(ios.names.count == count("ios") && tokens(ios.names) { $0.device == .iPhone || $0.device == .iPad }, "--sizes ios: the iOS Set, \(ios.names.count) files")
        let some = files(["E.icon", "--sizes", "full,mac,300", "--appearance", "default", "-o", "some"])
        b.check(tokens(some.names) { $0.device == .mac || $0.full || $0.id == "custom-300" }, "--sizes full,mac,300: \(some.names.count) files")
        b.check(files(["E.icon", "--sizes", "64,32", "--appearance", "default", "-o", "px"]).names.count == 2, "--sizes 64,32, as before")
        b.vitro("new", "W.icon", "--group", "G=disc.svg", "--platform", "watchos")
        b.check(files(["W.icon", "--sizes", "mac", "-o", "w"]).code == 3 && files(["E.icon", "--sizes", "64,big", "-o", "w"]).code == 2 && !FileManager.default.fileExists(atPath: b.file("w").path),
                "sizes the icon has not, or no sizes, are refused, with no folder made")

        // Refused, and nothing written.
        let before = b.data("S.icon")
        for (bad, code) in [("", 2), ("circle", 2), ("square:500", 2), ("square:512 --longest-side", 2), ("square:512 --ring-edge inside", 2), ("square:512 --ring-edge top --layer ring", 2), ("square:512 --keep-center --layer ring", 2),
                            ("square:512 --layer star --layer a", 2), ("square:512 --layer none", 3), ("square:512 --group R", 3), ("square:512 --group R --layer ring --longest-side", 2)] as [(String, Int32)] {
            let c = b.vitroList(["fit-grid", "S.icon"] + bad.split(separator: " ").map(String.init) + ["--in-place"]).code
            b.check(c == code && b.data("S.icon") == before, "fit-grid \(bad): exit \(c), nothing written")
        }
        b.check(b.vitroList(["fit-grid", "S.icon", "square:512", "--layer", "star Highlight", "--in-place"]).code == 3 && b.data("S.icon") == before, "a highlight is refused")
        if CLI.ictoolPath() != nil { b.check(b.vitro("verify", "N.icon", "--size", "512").code == 0, "ictool draws it as Vitro does") }
        b.finish()
    }
}
