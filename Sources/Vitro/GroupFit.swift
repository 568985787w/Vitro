import AppKit

// Fit to Icon Composer's four groups: Xcode (actool) refuses an icon with more than four groups shown in any
// appearance or on any platform ("Too many visible groups"). This merges neighbouring groups (never across one
// another, so the stacking stays) until four are left, working on icon.json itself so every Icon Composer value and
// specialization comes through as written.
//
// How, as Vitro's own app icon was brought from nine groups to four (2026-11-26): what a group does to its layers as
// a whole moves onto the layers (opacity multiplies, a blend mode goes to the layers that had none, hidden is either
// one's, the position composes), and the merged group keeps one group's material (lighting, specular, shadow,
// translucency, blur, refraction). Merging is exact for groups with the same material whose layers do not blend
// with one another; the rest is close, and `vitro fit-groups` measures each appearance against the original.
// Cheapest first: groups with the same material, then flat groups (no glass layer), then glass groups.
//
// Blend modes in a group only see the group's own layers: a soft-light grid that blended onto the icon's background
// fill finds nothing under it once it is in a group of its own at the bottom. So when the bottom group gets a layer
// that blends, it also gets a layer repeating the icon's background fill (Default and Dark; Clear and Tinted draw the
// background themselves).

enum GroupFit {
    static let maximum = 4

    struct Merge {
        var names: [String]   // top to bottom
        var into: String      // whose material the merged group keeps
        var reason: String
    }

    struct Result {
        var root: [String: Any]
        var merges: [Merge]
        var before: Int
        var after: Int
        var notes: [String]
        var newAssets: [String: String]   // name → contents (the background fill layer)
        /// Layers that blended across groups with their group's mode, by the group they came from: in Clear and Tinted
        /// each group is drawn on its own, so there they blended onto nothing; merged, they blend onto their new
        /// neighbours. Whether to hide them there is measured (`hidingInMono`).
        var crossBlends: [CrossBlend]
        /// The added background layer (group, layer), when there is one: what it shows in Default and Dark is measured.
        var backgroundLayer: (Int, Int)?
    }

    struct CrossBlend { var source: String; var group: Int; var layers: Range<Int> }

    /// What the background layer under blending layers shows in an appearance: nothing, the icon's own fill as the
    /// file says, or System Dark (what the Dark plate is drawn with, whatever the fill).
    enum FillChoice: String, CaseIterable { case none, root, systemDark }

    /// `root` with the background layer at `at` showing `light` in Default and `dark` in Dark (hidden in Clear and Tinted,
    /// which draw their own background).
    static func backgroundFill(_ root: [String: Any], root original: [String: Any], at: (Int, Int), light: FillChoice, dark: FillChoice) -> [String: Any] {
        var out = root
        var groups = root["groups"] as? [[String: Any]] ?? []
        var layers = groups[at.0]["layers"] as? [[String: Any]] ?? []
        var l = layers[at.1]
        let rootFill = entries(original, "fill")
        func value(_ c: FillChoice, _ appearance: String?) -> Any {
            switch c {
            case .systemDark: return "system-dark"
            case .none, .root:
                let v = resolve(rootFill, Key(appearance: appearance, idiom: nil), default: ["solid": "srgb:1.00000,1.00000,1.00000,1.00000"])
                if let s = v as? String, s == "automatic" || s == "none" { return appearance == "dark" ? "system-dark" : "system-light" }
                return v
            }
        }
        store([Key(appearance: nil, idiom: nil): value(light, nil), Key(appearance: "dark", idiom: nil): value(dark, "dark")], "fill", default: "automatic", in: &l)
        store([Key(appearance: nil, idiom: nil): light == .none, Key(appearance: "dark", idiom: nil): dark == .none,
               Key(appearance: "tinted", idiom: nil): true], "hidden", default: false, in: &l)
        layers[at.1] = l
        groups[at.0]["layers"] = layers
        out["groups"] = groups
        return out
    }

    /// `root` with the given layers hidden in Clear and Tinted (the "tinted" appearance).
    static func hidingInMono(_ root: [String: Any], _ c: CrossBlend) -> [String: Any] {
        var out = root
        var groups = root["groups"] as? [[String: Any]] ?? []
        var layers = groups[c.group]["layers"] as? [[String: Any]] ?? []
        for i in c.layers {
            let e = entries(layers[i], "hidden")
            var values: [Key: Any] = [:]
            for k in keys([e, [Key(appearance: "tinted", idiom: nil): true]]) {
                values[k] = k.appearance == "tinted" ? true : resolve(e, k, default: false)
            }
            store(values, "hidden", default: false, in: &layers[i])
        }
        groups[c.group]["layers"] = layers
        out["groups"] = groups
        return out
    }

    // MARK: Specializations

    /// Where a value applies: an appearance ("dark", "tinted"…) and an idiom ("watchOS"…), nil for any.
    struct Key: Hashable { var appearance: String?; var idiom: String? }

    /// `key` and `key-specializations` of `o` as values per Key (nil key → base). Beside the plain key the others count
    /// for nothing (`IconFile.entries`).
    static func entries(_ o: [String: Any], _ key: String) -> [Key: Any] {
        if let v = o[key] { return [Key(appearance: nil, idiom: nil): v] }
        var out: [Key: Any] = [:]
        for e in o[key + "-specializations"] as? [[String: Any]] ?? [] {
            guard let v = e["value"] else { continue }
            out[Key(appearance: e["appearance"] as? String, idiom: e["idiom"] as? String)] = v
        }
        return out
    }

    /// The value at `k` as Icon Composer picks it: platform and appearance, platform (iOS's or macOS's own, then what they
    /// share), appearance, base, default.
    static func resolve(_ e: [Key: Any], _ k: Key, default d: Any) -> Any {
        for idiom in (["iOS", "macOS"].contains(k.idiom) ? [k.idiom, "square"] : [k.idiom]) + [nil] {
            if let v = e[Key(appearance: k.appearance, idiom: idiom)] { return v }
            if idiom != nil, let v = e[Key(appearance: nil, idiom: idiom)] { return v }
        }
        return e[Key(appearance: nil, idiom: nil)] ?? d
    }

    static func keys(_ all: [[Key: Any]]) -> [Key] {
        let appearances = Set(all.flatMap { $0.keys.map(\.appearance) }).union([nil])
        let idioms = Set(all.flatMap { $0.keys.map(\.idiom) }).union([nil])
        return appearances.flatMap { a in idioms.map { Key(appearance: a, idiom: $0) } }
    }

    static func same(_ a: Any, _ b: Any) -> Bool { IconJSON(["v": a]) == IconJSON(["v": b]) }

    /// Writes per-Key values back as `key` (one value) or `key-specializations`, leaving out what the base gives.
    static func store(_ values: [Key: Any], _ key: String, default d: Any, in o: inout [String: Any]) {
        let base = values[Key(appearance: nil, idiom: nil)] ?? d
        var list: [[String: Any]] = []
        // Base first, then appearance only, then idiom only, then both (Icon Composer's precedence, low to high).
        let order = values.keys.sorted { a, b in
            func rank(_ k: Key) -> Int { (k.idiom != nil ? 2 : 0) + (k.appearance != nil ? 1 : 0) }
            return (rank(a), a.idiom ?? "", a.appearance ?? "") < (rank(b), b.idiom ?? "", b.appearance ?? "")
        }
        var kept: [Key: Any] = [Key(appearance: nil, idiom: nil): base]
        for k in order where k != Key(appearance: nil, idiom: nil) {
            let v = values[k]!
            if same(resolve(kept, k, default: d), v) { continue }
            kept[k] = v
            var e: [String: Any] = ["value": v]
            if let a = k.appearance { e["appearance"] = a }
            if let i = k.idiom { e["idiom"] = i }
            list.append(e)
        }
        o[key + "-specializations"] = nil
        if list.isEmpty {
            o[key] = same(base, d) ? nil : base
        } else {
            o[key] = nil
            o[key + "-specializations"] = [["value": base]] + list
        }
    }

    /// `key` of the layer combined with the group's at every Key either one names.
    static func combine(_ group: [String: Any], _ layer: inout [String: Any], _ key: String, default d: Any,
                        _ f: (_ group: Any, _ layer: Any) -> Any) {
        let g = entries(group, key), l = entries(layer, key)
        guard !g.isEmpty || key == "blend-mode" else { return }   // the group's default changes nothing (but see blend-mode)
        var out: [Key: Any] = [:]
        for k in keys([g, l]) { out[k] = f(resolve(g, k, default: d), resolve(l, k, default: d)) }
        store(out, key, default: d, in: &layer)
    }

    // MARK: Groups

    /// Keys that are the group's material: kept from one group when two merge. The rest move onto the layers.
    static let composite: Set<String> = ["name", "layers", "hidden", "opacity", "blend-mode", "position"]
    static let materialDefaults: [String: Any] = [
        "lighting": "individual", "specular": true,
        "shadow": ["kind": "neutral", "opacity": 0.5],
        "translucency": ["enabled": true, "value": 0.3],
    ]

    /// The group's material with Icon Composer's defaults filled in, comparable as text.
    static func material(_ g: [String: Any]) -> [String: Any] {
        var m: [String: Any] = [:]
        for (k, v) in g {
            let base = k.hasSuffix("-specializations") ? String(k.dropLast("-specializations".count)) : k
            if composite.contains(base) || (base != k && g[base] != nil) { continue }
            if k == "vitro", var v = v as? [String: Any] { v["id"] = nil; if !v.isEmpty { m[k] = v }; continue }
            m[k] = v
        }
        for (k, d) in materialDefaults where m[k] == nil && m[k + "-specializations"] == nil { m[k] = d }
        return m
    }

    /// Whether any layer of the group is glass in some appearance or on some platform.
    static func hasGlass(_ g: [String: Any]) -> Bool {
        (g["layers"] as? [[String: Any]] ?? []).contains { l in
            let e = entries(l, "glass")
            return keys([e]).contains { resolve(e, $0, default: true) as? Bool != false }
        }
    }

    /// Shown in some appearance or on some platform (a group so counts towards the four, as actool counts).
    static func shown(_ o: [String: Any]) -> Bool {
        let e = entries(o, "hidden")
        return keys([e]).contains { resolve(e, $0, default: false) as? Bool != true }
    }

    /// What merging two neighbours costs (lower first) and why.
    static func cost(_ upper: [String: Any], _ lower: [String: Any]) -> (Double, String) {
        let a = material(upper), b = material(lower)
        let differing = Set(a.keys).union(b.keys).filter { k in
            switch (a[k], b[k]) {
            case let (x?, y?): !same(x, y)
            case (nil, nil): false
            default: true
            }
        }
        if differing.isEmpty { return (0, "same material") }
        let what = differing.sorted().map { $0.replacingOccurrences(of: "-specializations", with: "") }
        let list = Array(Set(what)).sorted().joined(separator: ", ")
        if !hasGlass(upper) && !hasGlass(lower) { return (1 + 0.1 * Double(differing.count), "no glass layers; differ in \(list)") }
        return (3 + Double(differing.count), "glass; differ in \(list)")
    }

    /// The layers of `g` as they would be in a group with `target`'s position and no opacity, blend mode or hidden of
    /// its own.
    static func pushDown(_ g: [String: Any], into target: [String: Any]) -> [[String: Any]] {
        let layers = g["layers"] as? [[String: Any]] ?? []
        let single = layers.filter(shown).count <= 1
        let gp = entries(g, "position"), tp = entries(target, "position")
        let identity: [String: Any] = ["scale": 1.0, "translation-in-points": [0.0, 0.0]]
        return layers.enumerated().map { (i, layer) in
            var l = layer
            combine(g, &l, "opacity", default: 1.0) { a, b in (a as? Double ?? 1) * (b as? Double ?? 1) }
            combine(g, &l, "hidden", default: false) { a, b in (a as? Bool ?? false) || (b as? Bool ?? false) }
            // A layer that blended over nothing in its group (the bottom one, or the only one) showed the group's
            // blend mode; one that blended with the layers under it keeps its own.
            let bottom = i == layers.count - 1
            combine(g, &l, "blend-mode", default: "normal") { a, b in
                let gm = a as? String ?? "normal", lm = b as? String ?? "normal"
                if single || bottom { return gm }   // its own mode met nothing: the group's is what showed
                return gm == "normal" ? lm : lm == "normal" ? gm : lm
            }
            // centre = 512 + group.t + group.scale × layer.t, size × group.scale × layer.scale: re-expressed in the
            // target group's position.
            if !gp.isEmpty || !tp.isEmpty {
                let lp = entries(l, "position")
                var out: [Key: Any] = [:]
                for k in keys([gp, tp, lp]) {
                    func parts(_ v: Any) -> (Double, Double, Double) {
                        let p = v as? [String: Any] ?? [:]
                        let t = p["translation-in-points"] as? [Double] ?? [0, 0]
                        return (p["scale"] as? Double ?? 1, t.count > 0 ? t[0] : 0, t.count > 1 ? t[1] : 0)
                    }
                    let (gs, gx, gy) = parts(resolve(gp, k, default: identity))
                    let (ts, tx, ty) = parts(resolve(tp, k, default: identity))
                    let (ls, lx, ly) = parts(resolve(lp, k, default: identity))
                    let t = ts != 0 ? ts : 1
                    out[k] = ["scale": gs * ls / t, "translation-in-points": [(gx + gs * lx - tx) / t, (gy + gs * ly - ty) / t]]
                }
                store(out, "position", default: identity, in: &l)
            }
            return l
        }
    }

    /// Merges `run` (neighbouring groups, top to bottom) into one with `keeper`'s material and position.
    static func merged(_ run: [[String: Any]], keeper: Int) -> [String: Any] {
        var g = run[keeper]
        let layers = run.flatMap { pushDown($0, into: run[keeper]) }
        for k in ["hidden", "opacity", "blend-mode"] { g[k] = nil; g[k + "-specializations"] = nil }
        g["layers"] = layers
        return g
    }

    // MARK: Fitting

    /// Plans and applies the merges for icon.json's `root`.
    static func fit(_ root: [String: Any], maximum: Int = maximum) -> Result {
        var groups = (root["groups"] as? [[String: Any]] ?? []).map(IconFile.modern)
        var notes: [String] = []
        let shownNow = Residual.visibleGroups(groups)
        if shownNow <= maximum {
            return Result(root: root, merges: [], before: shownNow, after: shownNow, notes: [], newAssets: [:], crossBlends: [])
        }
        if groups.contains(where: Residual.isEffects) {
            groups.removeAll(where: Residual.isEffects)
            notes.append("removed the baked “\(Residual.groupName)” group (it no longer matches): bake again after fitting")
        }
        let before = Residual.visibleGroups(groups)
        // Each slot: the original groups it holds (top to bottom) and which one's material it keeps.
        struct Slot { var groups: [[String: Any]]; var keeper: Int; var hiddenOnly: Bool; var reasons: [String] = []
            var group: [String: Any] { groups.count == 1 ? groups[0] : GroupFit.merged(groups, keeper: keeper) } }
        var slots = groups.map { Slot(groups: [$0], keeper: 0, hiddenOnly: !shown($0)) }
        while slots.filter({ !$0.hiddenOnly }).count > maximum {
            let shownIndex = slots.indices.filter { !slots[$0].hiddenOnly }
            var best: (Double, Int, Int, String)?
            for (a, b) in zip(shownIndex, shownIndex.dropFirst()) {
                let (c, why) = cost(slots[a].group, slots[b].group)
                // Ties: lower in the icon first (backdrops before the subject).
                if best == nil || c <= best!.0 { best = (c, a, b, why) }
            }
            guard let (_, a, b, why) = best else { break }
            let upper = slots[a], lower = slots[b]
            // Keep the glassier group's material; between two alike, the one with more layers (the lower on a tie).
            func glassLayers(_ s: Slot) -> Int {
                (s.group["layers"] as? [[String: Any]] ?? []).filter { l in
                    let e = entries(l, "glass"); return keys([e]).contains { resolve(e, $0, default: true) as? Bool != false } }.count
            }
            func layerCount(_ s: Slot) -> Int { (s.group["layers"] as? [[String: Any]] ?? []).count }
            let keepUpper = (glassLayers(upper), layerCount(upper)) > (glassLayers(lower), layerCount(lower))
            let all = upper.groups + lower.groups
            let keeper = keepUpper ? upper.keeper : upper.groups.count + lower.keeper
            slots[a] = Slot(groups: all, keeper: keeper, hiddenOnly: false, reasons: upper.reasons + lower.reasons + [why])
            slots.remove(at: b)
            // (A hidden group between the two stays where it was: it draws nothing anyway.)
        }
        var merges: [Merge] = []
        var crossBlends: [CrossBlend] = []
        for (gi, slot) in slots.enumerated() where slot.groups.count > 1 {
            var why: [String] = []
            for r in slot.reasons where !why.contains(r) { why.append(r) }
            merges.append(Merge(names: slot.groups.map { $0["name"] as? String ?? "Group" },
                                into: slot.groups[slot.keeper]["name"] as? String ?? "Group", reason: why.joined(separator: "; ")))
            var start = 0
            for g in slot.groups {
                let n = (g["layers"] as? [[String: Any]] ?? []).count
                let blends = entries(g, "blend-mode").values.contains { ($0 as? String ?? "normal") != "normal" }
                if blends && n > 0 { crossBlends.append(CrossBlend(source: g["name"] as? String ?? "Group", group: gi, layers: start..<(start + n))) }
                start += n
            }
        }
        var out = root
        var newGroups = slots.map(\.group)
        var assets: [String: String] = [:]
        var backgroundLayer: (Int, Int)?
        // The bottom group: give blending layers the icon's background to blend onto (see the top of the file).
        if let bottom = newGroups.indices.last(where: { shown(newGroups[$0]) }),
           merges.contains(where: { m in m.names.contains(newGroups[bottom]["name"] as? String ?? "") }) {
            var g = newGroups[bottom]
            var layers = g["layers"] as? [[String: Any]] ?? []
            let blends = layers.contains { l in entries(l, "blend-mode").values.contains { ($0 as? String ?? "normal") != "normal" } }
            if blends {
                let name = "vitro-background-fill.svg"
                assets[name] = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1024\" height=\"1024\" viewBox=\"0 0 1024 1024\"><rect width=\"1024\" height=\"1024\" fill=\"#ffffff\"/></svg>"
                var fill: [String: Any] = ["name": "Background Fill", "image-name": name, "glass": false]
                // The whole canvas whatever the group's position: centre = 512 + g.t + g.scale × l.t, size × g.scale × l.scale.
                let gp = entries(g, "position")
                if !gp.isEmpty {
                    var pos: [Key: Any] = [:]
                    for k in keys([gp]) {
                        let p = resolve(gp, k, default: [:]) as? [String: Any] ?? [:]
                        let gs = p["scale"] as? Double ?? 1, t = p["translation-in-points"] as? [Double] ?? [0, 0]
                        let sc = gs != 0 ? gs : 1
                        pos[k] = ["scale": 1 / sc, "translation-in-points": [-(t.first ?? 0) / sc, -(t.count > 1 ? t[1] : 0) / sc]]
                    }
                    store(pos, "position", default: ["scale": 1.0, "translation-in-points": [0.0, 0.0]], in: &fill)
                }
                layers.append(fill)
                g["layers"] = layers
                newGroups[bottom] = g
                out["groups"] = newGroups
                out = backgroundFill(out, root: root, at: (bottom, layers.count - 1), light: .root, dark: .root)
                newGroups = out["groups"] as? [[String: Any]] ?? newGroups
                backgroundLayer = (bottom, layers.count - 1)
                notes.append("“\(g["name"] as? String ?? "")” has layers that blend: added a “Background Fill” layer under them (the icon's background) so they blend onto it as before")
            }
        }
        out["groups"] = newGroups
        return Result(root: out, merges: merges, before: before, after: Residual.visibleGroups(newGroups), notes: notes, newAssets: assets, crossBlends: crossBlends,
                      backgroundLayer: backgroundLayer)
    }

    /// The choices `fit` leaves to measurement, made by drawing candidates and comparing them with the original (`source`,
    /// the .icon `root` came from): what the added background layer shows in Default and Dark, and whether layers that
    /// blended across groups are hidden in Clear and Tinted. `draw` renders an .icon in an appearance at a size, as Icon
    /// Composer would (ictool on the command line, Vitro's renderer in the app).
    @MainActor
    static func refine(_ plan: inout Result, root: [String: Any], source: URL, work: URL, platform: Platform,
                       draw: (URL, Appearance, Int) throws -> CGImage) throws {
        var counter = 0
        // The background layer added under blending layers: what it shows in Default and in Dark, whichever is closest.
        if let at = plan.backgroundLayer {
            var chosen: [String] = []
            var light = FillChoice.root, dark = FillChoice.root
            for (a, options) in [(Appearance.default, [FillChoice.root, .none]), (.dark, [.root, .systemDark, .none])] {
                let reference = try draw(source, a, 256)
                var best: (Double, FillChoice)?
                for c in options {
                    var trial = plan
                    trial.root = backgroundFill(plan.root, root: root, at: at, light: a == .dark ? light : c, dark: a == .dark ? c : dark)
                    counter += 1
                    let icon = work.appendingPathComponent("fill\(counter).icon")
                    try write(source, to: icon, result: trial)
                    let m = SelfTest.levels(try draw(icon, a, 256), reference, size: 256, rendition: a.token).mean
                    if best == nil || m < best!.0 - 0.01 { best = (m, c) }
                }
                if a == .dark { dark = best!.1 } else { light = best!.1 }
                chosen.append("\(a.title): \(["none": "hidden", "root": "the icon's fill", "systemDark": "System Dark"][best!.1.rawValue]!)")
            }
            plan.root = backgroundFill(plan.root, root: root, at: at, light: light, dark: dark)
            plan.notes.append("the Background Fill layer shows " + chosen.joined(separator: ", ") + " (closest to the original)")
        }

        // Layers that blended across groups: hidden in Clear and Tinted where that is closer to the original.
        if !plan.crossBlends.isEmpty && platform != .watch {
            let mono: [Appearance] = [.clear, .clearDark, .tinted, .tintedDark]
            var reference: [Appearance: CGImage] = [:]
            for a in mono { reference[a] = try draw(source, a, 256) }
            func score(_ candidate: Result) throws -> Double {
                counter += 1
                let icon = work.appendingPathComponent("candidate\(counter).icon")
                try write(source, to: icon, result: candidate)
                return try mono.reduce(0) { $0 + SelfTest.levels(try draw(icon, $1, 256), reference[$1]!, size: 256, rendition: $1.token).mean }
            }
            var current = try score(plan)
            for c in plan.crossBlends {
                var trial = plan
                trial.root = hidingInMono(plan.root, c)
                let s = try score(trial)
                if s < current - 0.02 {
                    plan.root = trial.root
                    plan.notes.append("“\(c.source)” blended onto the groups under it, which Clear and Tinted draw apart: its layers are hidden there (\(String(format: "%.2f → %.2f", current / 4, s / 4)) levels)")
                    current = s
                }
            }
        }
    }

    /// Fits the .icon at `source` and writes it to `destination` (a copy of the package with the new icon.json).
    static func write(_ source: URL, to destination: URL, result r: Result) throws {
        let fm = FileManager.default
        let inPlace = source.standardizedFileURL == destination.standardizedFileURL
        try IconPackage.write(to: destination, from: source, existing: inPlace ? .update : .trash) { package in
            let assets = package.appendingPathComponent("Assets")
            try fm.createDirectory(at: assets, withIntermediateDirectories: true)
            for (name, text) in r.newAssets { try Data(text.utf8).write(to: assets.appendingPathComponent(name)) }
            // Assets only the removed effects group used go too.
            let used = Set((r.root["groups"] as? [[String: Any]] ?? []).flatMap { ($0["layers"] as? [[String: Any]] ?? []).flatMap(IconFile.imageNames) }.map(IconPackage.fold))
            for name in Residual.assets(in: source) where !used.contains(IconPackage.fold(name)) { try? fm.removeItem(at: assets.appendingPathComponent(name)) }
            try IconPackage.writeJSON(r.root, into: package)
        }
    }
}

extension SceneDocument {
    /// Groups shown in some appearance on some platform the icon is made for: what actool counts against its limit of
    /// four (`Residual.visibleGroups` counts the same in icon.json). Only worked out when there are more than four.
    var groupsShownSomewhere: Int {
        guard groups.count > GroupFit.maximum else { return groups.count }
        let platforms = IconFile.platforms(of: self)
        var shown = Set<UUID>()
        for p in platforms.isEmpty ? [Platform.square] : platforms {
            for a in Appearance.allCases {
                var d = self
                d.platform = p
                d.appearance = a
                d.showCurrent()
                for g in d.groups where g.visible { shown.insert(g.id) }
            }
        }
        return shown.count
    }
}

extension Store {
    /// Arrange ▸ Fit to Four Groups and the sidebar's button: shown when an icon has more groups than Icon Composer and
    /// Xcode take.
    var canFitToFourGroups: Bool { isIcon && document.groupsShownSomewhere > GroupFit.maximum }
}

@MainActor
extension Store {

    /// `vitro fit-groups` on the open icon: written to a temporary .icon, merged by the same code, and read back as one
    /// undo step. The measured choices use Vitro's renderer drawing as Icon Composer would (the command line uses
    /// ictool when it is there).
    func fitToFourGroups() {
        guard canFitToFourGroups else { return }
        commitUndo()
        let dir = ImportsFolder.session.appendingPathComponent("Fitted " + UUID().uuidString.prefix(8), isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let original = dir.appendingPathComponent("Original.icon")
            try IconFile.write(document, to: original)
            let data = try Data(contentsOf: original.appendingPathComponent("icon.json"))
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            var plan = GroupFit.fit(root)
            guard !plan.merges.isEmpty else { NSSound.beep(); return }
            let platform = IconFile.platforms(of: document).first ?? .square
            let engine = RenderEngine()
            try GroupFit.refine(&plan, root: root, source: original, work: dir, platform: platform) { icon, a, size in
                let d = try IconFile.read(icon, plain: true)
                let column = CLI.column(pixels: size, platform: platform, doc: d)
                guard let image = IconSetExporter.render(d, a, column, rightToLeft: false, tint: d.tint, settings: ExportSettings(),
                                                         backdrop: nil, engine: engine) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return image
            }
            let fitted = dir.appendingPathComponent("Fitted.icon")
            try GroupFit.write(original, to: fitted, result: plan)
            var doc = try IconFile.read(fitted)
            doc.takePreview(from: document)
            doc.fitPlatform()
            document = doc
            commitUndo()
            selection = nil
            expanded = Set(doc.groups.map(\.id))
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
