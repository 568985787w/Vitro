import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Icons Icon Composer or another tool wrote, with what Vitro doesn't write itself: read as Icon Composer reads them (Vitro's
/// drawing against ictool's), compiled by Xcode, and saved without losing any of it.
extension SelfTest {
    /// `--compatcheck folder`. Headless. Without Xcode's ictool only the files are checked.
    @MainActor static func runCompatCheck(folder: String) {
        let b = Bench(folder, "compat"), fm = FileManager.default
        let compares = CLI.ictoolPath() != nil
        if !compares { print("(no ictool: drawings not compared)") }
        let dark = ["appearance": "dark"], mono = ["appearance": "tinted"], light = ["appearance": "light"]
        let watch = ["idiom": "watchOS"], ios = ["idiom": "iOS"], mac = ["idiom": "macOS"], square = ["idiom": "square"]
        func at(_ place: [String: Any], _ value: Any) -> [String: Any] { place.merging(["value": value]) { $1 } }
        func color(_ r: Double, _ g: Double, _ b: Double) -> [String: Any] { ["solid": String(format: "srgb:%.5f,%.5f,%.5f,1.00000", r, g, b)] }
        func place(_ x: Double, _ y: Double, _ scale: Double = 1) -> [String: Any] { ["scale": scale, "translation-in-points": [x, y]] }

        let art = ["bar.svg": Bench.svg("<rect x=\"20\" y=\"140\" width=\"360\" height=\"120\" rx=\"30\" fill=\"#2266FF\"/>", 400),
                   "ring.svg": Bench.svg("<path fill-rule=\"evenodd\" d=\"M200 20a180 180 0 1 0 .1 0zM200 100a100 100 0 1 1 -.1 0z\" fill=\"#00AA55\"/>", 400),
                   "top.svg": Bench.svg("<path d=\"M200 40L360 340H40z\" fill=\"#CC33AA\"/>", 400)]
        /// Writes an icon: `layer` in the group “Top” (with `group`'s values) over a disc in “Bottom”, and the files.
        func make(_ name: String, layer: [String: Any], group: [String: Any] = [:], squares: Any = "shared", files: [String: Data] = [:]) {
            let assets = b.file(name).appendingPathComponent("Assets")
            try? fm.removeItem(at: b.file(name))
            try? fm.createDirectory(at: assets, withIntermediateDirectories: true)
            for (n, text) in art { try? Data(text.utf8).write(to: assets.appendingPathComponent(n)) }
            try? fm.copyItem(at: b.file("disc.svg"), to: assets.appendingPathComponent("disc.svg"))
            for (n, d) in files { try? d.write(to: assets.appendingPathComponent(n)) }
            let root: [String: Any] = ["fill": color(0.9, 0.9, 0.95), "supported-platforms": ["circles": ["watchOS"], "squares": squares],
                                       "groups": [group.merging(["name": "Top", "layers": [["name": "Mark"].merging(layer) { $1 }]]) { $1 },
                                                  ["name": "Bottom", "layers": [["name": "disc", "image-name": "disc.svg"]]]]]
            try? IconPackage.writeJSON(root, into: b.file(name))
        }
        /// Vitro's drawing against ictool's on the platforms, in every appearance (the watch: Default), and Xcode takes it.
        func draws(_ icon: String, _ what: String, on platforms: [String] = ["ios", "watchos"]) {
            guard compares else { return }
            for p in platforms {
                let r = b.vitroList(["verify", icon, "--size", "256", "--platform", p] + (p == "watchos" ? ["--appearance", "default"] : []))
                let means = (r.json["renders"] as? [[String: Any]] ?? []).map { (($0["withEffectsVsIctool"] as? [String: Any])?["mean"] as? Double) ?? 99 }
                let compiles = (r.json["actool"] as? [String: Any])?["ok"] as? Bool == true
                b.check(compiles && !means.isEmpty && means.max()! < 1, "\(what), \(p): \(compiles ? "" : "Xcode refuses it, ")\(String(format: "%.2f", means.max() ?? 99)) levels from ictool at most")
            }
        }
        func codes(_ icon: String) -> [String] { (b.vitro("check", icon).json["problems"] as? [[String: Any]] ?? []).compactMap { $0["code"] as? String } }
        func read(_ icon: String) -> SceneDocument { (try? IconFile.read(b.file(icon))) ?? SceneDocument() }
        func top(_ icon: String) -> [LayerModel] { read(icon).groups.last?.layers ?? [] }
        func copy(_ icon: String, _ name: String) { try? fm.removeItem(at: b.file(name)); try? fm.copyItem(at: b.file(icon), to: b.file(name)) }

        // A key as a plain value and by appearance: only the plain one counts, and it alone is left when it changes.
        make("Plain.icon", layer: ["image-name": "bar.svg", "fill": color(1, 0, 0), "fill-specializations": [at([:], color(0, 1, 0)), at(dark, color(0, 0, 1))]],
             group: ["opacity": 0.5, "opacity-specializations": [at([:], 1), at(dark, 0.1)]])
        draws("Plain.icon", "a plain value beside values by appearance")
        b.vitro("set", "Plain.icon", "--group", "Top", "blend-mode=multiply", "--in-place")
        b.check(b.group("Plain.icon", 0)["opacity-specializations"] != nil && b.layer("Plain.icon", 0, 0)["fill-specializations"] != nil, "another value changed: both stay as they were")
        b.vitro("set", "Plain.icon", "--group", "Top", "opacity=0.4", "--in-place")
        b.check(b.group("Plain.icon", 0)["opacity"] as? Double == 0.4 && b.group("Plain.icon", 0)["opacity-specializations"] == nil, "changed: the plain value alone")

        // The spelling before Icon Composer 27.
        make("Old.icon", layer: ["image-name": "bar.svg"], group: ["refractivity": true, "refractivity-strength": 0.8, "refractivity-depth": 0.4, "specular-highlight-placement": "inside"])
        let old = read("Old.icon").groups.last
        b.check(old?.refractionOn == true && old?.refractionStrength == 0.8 && old?.refractionHeight == 0.4 && old?.specular == .inside, "refraction and highlight placement in the old spelling")
        draws("Old.icon", "the old spelling")
        b.vitro("set", "Old.icon", "--group", "Top", "opacity=0.9", "--in-place")
        b.check(b.group("Old.icon", 0)["refractivity"] as? Bool == true && b.group("Old.icon", 0)["specular-highlight-placement"] != nil, "another value changed: the old spelling stays")
        b.vitro("set", "Old.icon", "--group", "Top", "refractivity=0.3,0.2", "--in-place")
        let new = b.group("Old.icon", 0)
        b.check((new["refractivity"] as? [String: Any])?["strength"] as? Double == 0.3 && new["refractivity-strength"] == nil && new["refractivity-depth"] == nil, "changed: today's spelling alone")

        // Automatic, by appearance and platform.
        make("Automatic.icon", layer: ["image-name": "bar.svg", "fill-specializations": [at([:], color(1, 0, 0)), at(dark, "automatic"), at(watch, "automatic")]])
        draws("Automatic.icon", "Automatic in Dark and on the watch")
        make("Light.icon", layer: ["image-name": "bar.svg", "fill-specializations": [at(light, color(1, 0, 0))]])
        draws("Light.icon", "a fill for Default alone")

        // Pictures Xcode takes otherwise than Icon Composer, and names it refuses.
        func picture(_ type: UTType, _ orientation: Int) -> Data {
            let ctx = CGContext(data: nil, width: 480, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.5, blue: 0.9, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 480, height: 300))
            ctx.setFillColor(CGColor(srgbRed: 1, green: 0.8, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 300))
            let data = NSMutableData(), dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
            CGImageDestinationFinalize(dest)
            return data as Data
        }
        let long = String(repeating: "n", count: 246) + ".svg"
        for (file, data, code) in [("photo.tiff", picture(.tiff, 1), "asset-type"), ("turned.jpg", picture(.jpeg, 6), "asset-orientation"),
                                   (".hidden.svg", Data(art["ring.svg"]!.utf8), "asset-name")] {
            make("Files.icon", layer: ["image-name": file], files: [file: data])
            b.check(codes("Files.icon").contains(code), "vitro check on \(file): \(codes("Files.icon").joined(separator: ", "))")
            b.vitro("fix", "files", "Files.icon", "-o", "Fixed.icon", "--force")
            let name = b.layer("Fixed.icon", 0, 0)["image-name"] as? String ?? "", shown = top("Fixed.icon").first, was = top("Files.icon").first
            b.check(!codes("Fixed.icon").contains(code) && b.assets("Fixed.icon").contains(name) && !name.hasPrefix(".") && shown?.width == was?.width && shown?.height == was?.height,
                    "vitro fix files: \(file) → \(name)")
            draws("Fixed.icon", "\(file) fixed", on: ["ios"])
            b.check((try? Data(contentsOf: b.file("Files.icon").appendingPathComponent("Assets/\(file)"))) == data, "the icon it came from is as it was")
        }
        make("Names.icon", layer: ["image-name": long, "name": String(repeating: "long ", count: 60)], files: [long: Data(art["ring.svg"]!.utf8)])
        b.check(codes("Names.icon").contains("long-name"), "a layer's name Xcode finds too long")
        b.vitro("fix", "files", "Names.icon", "--in-place")
        draws("Names.icon", "a long name cut", on: ["ios"])
        b.vitro("draw", "Names.icon", "ellipse", "--group", "Top", "--name", "." + String(repeating: "長い", count: 200), "--in-place")
        b.check(b.vitro("check", "Names.icon").json["errors"] as? Int == 0, "a drawn layer with a long name and a dot in front")

        // An image per appearance and platform: a layer for each in Vitro, one in the file again.
        let images: [String: Any] = ["image-name-specializations": [at([:], "bar.svg"), at(dark, "ring.svg"), at(watch, "top.svg")],
                                     "opacity-specializations": [at([:], 0.9), at(dark, 0.7)], "position": place(60, -80)]
        make("Images.icon", layer: images)
        b.check(top("Images.icon").map(\.name) == ["Mark", "Mark (Dark)", "Mark (watchOS)"], "a layer per image: \(top("Images.icon").map(\.name).joined(separator: ", "))")
        draws("Images.icon", "an image per appearance")
        let one = b.layer("Images.icon", 0, 0)
        copy("Images.icon", "Copy.icon")
        b.vitro("set", "Copy.icon", "--group", "Top", "opacity=0.8", "--in-place")
        b.check(same(b.layer("Copy.icon", 0, 0), one) && (b.group("Copy.icon", 0)["layers"] as? [Any])?.count == 1, "saved in place: the layer as it was")
        b.vitro("set", "Images.icon", "--group", "Top", "opacity=0.8", "-o", "Elsewhere.icon")
        b.check(same(b.layer("Elsewhere.icon", 0, 0), one) && b.assets("Elsewhere.icon") == ["bar.svg", "ring.svg", "top.svg", "disc.svg"],
                "saved elsewhere: the layer and all its images (\(b.assets("Elsewhere.icon").sorted().joined(separator: ", ")))")
        b.vitro("set", "Copy.icon", "--layer", "Mark (Dark)", "hidden=on", "--appearance", "dark", "--in-place")
        b.check((b.group("Copy.icon", 0)["layers"] as? [Any])?.count == 1 && same(b.layer("Copy.icon", 0, 0)["hidden-specializations"], [at([:], false), at(dark, true), at(watch, false)]),
                "hidden in Dark: still one layer")
        draws("Copy.icon", "hidden in Dark")
        b.vitro("set", "Images.icon", "--layer", "Mark (Dark)", "scale=1.4", "-o", "Apart.icon")
        let apart = (b.group("Apart.icon", 0)["layers"] as? [[String: Any]] ?? [])
        b.check(apart.count == 3 && apart.allSatisfy { $0["image-name"] != nil && $0["image-name-specializations"] == nil && $0["hidden-specializations"] != nil }, "one image's layer changed: three layers, each shown in its place")
        draws("Apart.icon", "three layers")
        // Without an image somewhere: Xcode needs one.
        make("Gap.icon", layer: ["image-name-specializations": [at(dark, "ring.svg"), at(watch, "top.svg")]])
        b.check(codes("Gap.icon") == ["missing-image"], "no image in Default and Mono: \(codes("Gap.icon").joined(separator: ", "))")
        b.vitro("fix", "files", "Gap.icon", "-o", "Filled.icon")
        b.check((b.group("Filled.icon", 0)["layers"] as? [Any])?.count == 1 && codes("Filled.icon").isEmpty, "vitro fix files: one layer, hidden there")
        draws("Filled.icon", "an image everywhere, hidden where there was none")

        // A design for iOS and one for macOS.
        let placed: [String: Any] = ["image-name": "bar.svg", "position-specializations": [at([:], place(0, 0)), at(ios, place(-150, -100)), at(mac, place(150, 100, 0.6))],
                                     "fill-specializations": [at([:], color(1, 0, 0)), at(square, color(0, 0.6, 0)), at(ios.merging(dark) { $1 }, color(1, 1, 0))]]
        make("Unique.icon", layer: placed, squares: ["iOS", "macOS"])
        b.check(IconFile.platforms(of: read("Unique.icon")) == [.iOS, .macOS, .watch], "Unique: iOS, macOS and watchOS apart")
        draws("Unique.icon", "Unique", on: ["ios", "macos", "watchos"])
        make("Shared.icon", layer: placed)
        draws("Shared.icon", "Shared: values for iOS or macOS alone don't count", on: ["watchos"])
        if compares {   // (Xcode builds them in all the same, so only the drawings are compared)
            let r = b.vitro("verify", "Shared.icon", "--size", "256", "--platform", "ios")
            let means = (r.json["renders"] as? [[String: Any]] ?? []).compactMap { ($0["vitroVsIctool"] as? [String: Any])?["mean"] as? Double }
            b.check((means.max() ?? 99) < 1, "Shared, ios: \(String(format: "%.2f", means.max() ?? 99)) levels from ictool at most")
        }
        func positions(_ icon: String) -> [[String: Any]] { b.layer(icon, 0, 0)["position-specializations"] as? [[String: Any]] ?? [] }
        b.vitro("set", "Unique.icon", "--layer", "Mark", "position=40,50", "--platform", "macos", "--in-place")
        b.check(same(positions("Unique.icon"), [at([:], place(0, 0)), at(ios, place(-150, -100)), at(mac, place(40, 50, 0.6))]), "vitro set --platform macos changes macOS's alone")
        b.check(b.vitro("set", "Shared.icon", "--layer", "Mark", "position=40,50", "--platform", "macos", "--in-place").code == 2, "refused in a shared design")
        // iOS's and macOS's own values left in a shared design: Icon Composer doesn't show them, Xcode builds them in.
        func leftovers(_ icon: String) -> [String] {
            (b.vitro("check", icon).json["problems"] as? [[String: Any]] ?? []).filter { $0["code"] as? String == "platform-leftovers" }.compactMap { $0["message"] as? String }
        }
        b.check(leftovers("Shared.icon") == ["layer “Mark” in “Top” has iOS and macOS values (fill, position) that the app’s icon uses, not the shared ones Icon Composer shows"],
                "vitro check: the values Xcode builds in (\(leftovers("Shared.icon").joined(separator: "; ")))")
        b.check(b.vitro("check", "Shared.icon").code == 0 && b.vitro("check", "Shared.icon", "--strict").code == 1, "a warning: exit 1 only with --strict")
        b.check(leftovers("Unique.icon").isEmpty, "none where iOS and macOS are Unique")
        make("Same.icon", layer: ["image-name": "bar.svg", "opacity-specializations": [at([:], 0.9), at(ios, 0.9), at(mac.merging(dark) { $1 }, 0.9)]])
        b.check(leftovers("Same.icon").isEmpty, "none when they are what the shared design shows")
        make("Root.icon", layer: ["image-name": "bar.svg"], group: ["opacity-specializations": [at([:], 1.0), at(ios.merging(mono) { $1 }, 0.5)]])
        if var root = (try? Data(contentsOf: b.file("Root.icon").appendingPathComponent("icon.json"))).flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] {
            root["fill"] = nil   // (a plain key would win)
            root["fill-specializations"] = [at([:], color(0.2, 0.4, 0.6)), at(mac, color(1, 0.5, 0))]
            try? JSONSerialization.data(withJSONObject: root).write(to: b.file("Root.icon").appendingPathComponent("icon.json"))
        }
        b.check(leftovers("Root.icon") == ["the background has macOS values (fill) that the app’s icon uses, not the shared ones Icon Composer shows",
                                           "group “Top” has iOS values (opacity) that the app’s icon uses, not the shared ones Icon Composer shows"],
                "the background's and a group's (\(leftovers("Root.icon").joined(separator: "; ")))")
        // Removed as Remove Variation does in the inspector: --unset with the platform, while shared too.
        copy("Shared.icon", "Removed.icon")
        b.check(b.vitro("set", "Removed.icon", "--layer", "Mark", "--platform", "ios", "--unset", "position", "--in-place").code == 0
                && b.vitro("set", "Removed.icon", "--layer", "Mark", "--platform", "macos", "--unset", "position", "--in-place").code == 0
                && b.vitro("set", "Removed.icon", "--layer", "Mark", "--platform", "ios", "--appearance", "dark", "--unset", "fill", "--in-place").code == 0,
                "vitro set --platform ios|macos --unset in a shared design")
        let removed = b.layer("Removed.icon", 0, 0)
        b.check(same(removed["position"], place(0, 0)) && removed["position-specializations"] == nil
                && same(removed["fill-specializations"], [at([:], color(1, 0, 0)), at(square, color(0, 0.6, 0))]) && leftovers("Removed.icon").isEmpty,
                "removed: what the shared design shows stays, and no warning")
        draws("Removed.icon", "the shared design, its leftovers removed")
        make("iOS only.icon", layer: placed, squares: ["iOS"])
        b.check(b.vitro("render", "iOS only.icon", "--platform", "macos", "-o", "none.png").code == 3 && !fm.fileExists(atPath: b.file("none.png").path), "not drawn for macOS when not made for it")
        let sizes = b.vitro("export", "iconset", "Unique.icon", "--sizes", "full", "--appearance", "default", "-o", "sizes").json["files"] as? [String] ?? []
        b.check(Set(sizes.map { ($0 as NSString).lastPathComponent }).count == 3 && ["iOS", "macOS"].allSatisfy { p in sizes.contains { $0.contains(p) } }, "Full Size: iOS's, macOS's and the watch's (\(sizes.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")))")
        // In the window: edits by what the scope menu says.
        let store = Store()
        store.open(b.file("Unique.icon"))
        if let id = store.document.groups.last?.layers.first?.id {
            func edited(_ scope: StyleScope, _ platform: Platform, _ appearance: Appearance, _ change: (inout LayerModel) -> Void) {
                store.document.platform = platform
                store.document.appearance = appearance
                store.scopes = [.composition: scope, .color: scope]
                store.editLayer(id, change)
            }
            b.check(store.document.platform == .iOS && store.document.groups.last!.layers[0].x == 362, "opens on iOS, with iOS's values")
            edited(.platform, .macOS, .default) { $0.x = 700 }
            edited(.current, .iOS, .dark) { $0.fill = Fill(kind: .solid, color: RGBA(r: 0, g: 1, b: 1)) }
            edited(.platform, .iOS, .tinted) { $0.fill = Fill(kind: .solid, color: RGBA(r: 1, g: 0, b: 1)) }
            edited(.current, .iOS, .dark) { $0.y = 300 }
            edited(.current, .macOS, .dark) { $0.fill = Fill(kind: .solid, color: RGBA(r: 0, g: 0, b: 1)) }
            edited(.current, .iOS, .default) { $0.x = 400 }
            edited(.all, .watch, .default) { $0.opacity = 0.5 }
            _ = try? IconFile.write(store.document, to: b.file("Edited.icon"))
            let l = b.layer("Edited.icon", 0, 0)
            let fills = l["fill-specializations"] as? [[String: Any]] ?? []
            b.check(same(positions("Edited.icon"), [at([:], place(0, 0)), at(ios, place(-112, -100)), at(ios.merging(dark) { $1 }, place(-150, -212)), at(mac, place(188, 50, 0.6))]),
                    "“macOS”: macOS's position alone; “Dark” and “Default” on iOS, which has a position of its own: each changes alone")
            b.check(fills.contains { same($0, at(square.merging(dark) { $1 }, color(0, 0, 1))) } && fills.contains { same($0, at(square, color(0, 0.6, 0))) },
                    "“Dark” on macOS, with a fill iOS and macOS share: theirs in Dark")
            b.check(fills.contains { same($0, at(ios.merging(dark) { $1 }, color(0, 1, 1))) } && !fills.contains { same($0["appearance"], "dark") && $0["idiom"] == nil },
                    "“Dark” on iOS, which has a fill of its own in Dark: that one")
            b.check(fills.contains { same($0, at(ios.merging(mono) { $1 }, color(1, 0, 1))) }, "“iOS Mono”: iOS's fill in Mono")
            b.check(l["opacity"] as? Double == 0.5, "All: the value for every platform")
            // Saved as a scene while macOS's design is shown: one that Vitro 0.2.1 and earlier read too.
            store.document.platform = .macOS
            store.document.showCurrent()
            store.write(to: b.file("Scene.json"))
            let scene = (try? Data(contentsOf: b.file("Scene.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            let again = Store()
            again.open(b.file("Scene.json"))
            b.check(scene != nil && scene?["platformSetting"] == nil && again.document.platform == .iOS && again.document.groups.last?.layers.first?.x == 400,
                    "a scene saved on macOS: the platform iOS and macOS share, opened on iOS's design")
        } else { b.check(false, "opened in a window") }
        // Effects of Vitro's own, baked for each.
        b.vitro("set", "Unique.icon", "--group", "Top", "refractivity=0.8,0.6", "dispersion=1", "--in-place")
        b.vitro("bake", "Unique.icon", "--in-place")
        let baked = (b.group("Unique.icon", 0)["layers"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        b.check(baked.contains { $0.contains("iOS") } && baked.contains { $0.contains("macOS") }, "Vitro Effects for iOS and for macOS (\(baked.joined(separator: ", ")))")
        draws("Unique.icon", "Vitro Effects baked", on: ["ios", "macos"])

        // Groups merged with all of that in them.
        let flat: [String: Any] = ["specular": false, "shadow": ["kind": "none", "opacity": 0.5], "translucency": ["enabled": false, "value": 0.5]]
        make("Groups.icon", layer: images.merging(["glass": false]) { $1 }, group: flat, squares: ["iOS", "macOS"])
        var root = b.root("Groups.icon"), groups: [[String: Any]] = []
        for i in 0..<6 {
            var g = flat, l = i % 2 == 0 ? images : placed
            l["name"] = "L\(i)"
            l["glass"] = false
            g["name"] = "G\(i)"
            g["layers"] = [l]
            let x = Double(i)
            g["position-specializations"] = [at([:], place(x * 30 - 90, 0, 0.8)), at(mac, place(0, x * 40 - 100, 0.7)), at(mono, place(20, 20, 0.9))]
            groups.append(g)
        }
        root["groups"] = groups
        try? IconPackage.writeJSON(root, into: b.file("Groups.icon"))
        b.check(codes("Groups.icon").contains("too-many-groups"), "six groups")
        b.vitro("fit-groups", "Groups.icon", "-o", "Fit.icon")
        b.check((b.root("Fit.icon")["groups"] as? [Any])?.count == 4 && codes("Fit.icon").isEmpty, "merged into four")
        for p in [Platform.iOS, .macOS, .watch] {
            let six = read("Groups.icon"), four = read("Fit.icon"), engine = RenderEngine()
            for a in p == .watch ? [Appearance.default] : [.default, .dark, .tinted] {
                let c = CLI.column(pixels: 256, platform: p, doc: six)
                guard let x = try? CLI.image(six, a, c, rtl: false, tint: six.tint, engine: engine), let y = try? CLI.image(four, a, c, rtl: false, tint: four.tint, engine: engine) else { b.check(false, "drawn"); continue }
                let d = levels(Rasterizer.sdr(x), Rasterizer.sdr(y), size: 256).mean
                b.check(d < 0.6, "\(p.title) \(a.title): \(String(format: "%.2f", d)) levels from the six")
            }
        }
        b.finish()
    }
}
