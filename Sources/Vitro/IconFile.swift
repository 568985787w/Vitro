import AppKit
import UniformTypeIdentifiers

// Reading and writing Icon Composer documents (.icon: a folder with icon.json and an Assets folder).
//
// What icon.json holds, as measured with Icon Composer's ictool (Xcode 27.1):
// - The canvas is 1024 × 1024 points. groups and each group's layers are listed top to bottom.
// - A layer sits at the centre plus "translation-in-points" (y down), at its image's own size (an SVG's
//   width/height or viewBox, a bitmap's pixels) times "scale". A group's translation is not scaled by its
//   own scale; its layers' translations are: centre = 512 + group.t + group.scale × layer.t.
// - Missing keys mean: lighting individual, specular on, translucency on at 30 %, shadow neutral 50 %,
//   blur off, refraction off, layer glass on, fill = the artwork's own colours ("none" and "automatic" too); the
//   root's fill solid white (its "automatic" and "none" are System Light).
// - Objects must be complete: a translucency with only "enabled" makes the file unreadable.
// - A value that differs per appearance or platform moves into "<key>-specializations": the entry with neither
//   "appearance" nor "idiom" is the base value (missing: the key's default), entries with "appearance" light / dark /
//   tinted override it for Default / Dark / Mono, with "idiom" square / iOS / macOS / watchOS on that platform. Vitro
//   reads and writes those (Variants.swift) and leaves entries with other dimensions as they are. Beside a plain
//   "<key>", even a null one, they count for nothing.
// - Early versions spelled refraction and the highlights' place in other keys, which are still read (`modern`).
// - Unknown keys are ignored, so Vitro's own settings travel in a "vitro" key.
//
// Saving rewrites only the values that changed since the file was read, so everything Vitro does not edit
// (other appearances, platforms, colour spaces as written) comes back unchanged.

/// One JSON object from icon.json, kept as text so the model stays Codable and Equatable.
struct IconJSON: Codable, Equatable, Hashable {
    var text: String

    init(_ object: [String: Any]) {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        text = data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    var object: [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }
}

extension UTType {
    static let iconComposer = UTType("com.apple.iconcomposer.icon") ?? UTType(exportedAs: "com.apple.iconcomposer.icon", conformingTo: .package)
}

/// Icon Composer's "iOS, macOS" modes: one design for both, a design each (a value may differ by "iOS" or "macOS"
/// idiom), or one of them only. Values by those idioms count only for the platforms listed; the file keeps the others.
enum SquarePlatforms: String, CaseIterable {
    case shared, unique, iOS, macOS
    var title: String {
        switch self {
        case .shared: "Shared"
        case .unique: "Unique"
        case .iOS: "iOS Only"
        case .macOS: "macOS Only"
        }
    }
    /// The platforms shown for it, each with its own design.
    var platforms: [Platform] {
        switch self {
        case .shared: [.square]
        case .unique: [.iOS, .macOS]
        case .iOS: [.iOS]
        case .macOS: [.macOS]
        }
    }
    var json: Any {
        switch self {
        case .shared: "shared"
        case .unique: ["iOS", "macOS"]
        case .iOS: ["iOS"]
        case .macOS: ["macOS"]
        }
    }
}

extension SceneDocument {
    /// Shows a platform the icon is made for, when the one shown is no longer among them (a platform turned off, or
    /// undone while another was shown).
    mutating func fitPlatform() {
        let made = IconFile.platforms(of: self)
        if !made.isEmpty, !made.contains(platform) { platform = made[0] }
    }
}

enum IconFile {
    static let canvas = 1024.0
    static let defaultPlatforms: [String: Any] = ["circles": ["watchOS"], "squares": "shared"]

    /// A new, empty icon as Icon Composer starts one.
    static func newDocument() -> SceneDocument {
        var doc = SceneDocument()
        doc.canvasWidth = canvas
        doc.canvasHeight = canvas
        doc.background = Fill(kind: .systemLight, rootAutomatic: true)
        doc.icon = IconJSON(["fill": "automatic", "supported-platforms": defaultPlatforms])
        return doc
    }

    // MARK: Reading

    /// `plain`: as Icon Composer sees the file, without Vitro's own settings (its "vitro" keys): generated layers stay the
    /// SVGs in Assets, groups lose Crossings, fades and dispersion. Groups of baked effects (Residual.swift) are never read.
    static func read(_ url: URL, plain: Bool = false) throws -> SceneDocument {
        let data = try Data(contentsOf: url.appendingPathComponent("icon.json"))
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path])
        }
        let assets = url.appendingPathComponent("Assets")
        var doc = SceneDocument()
        doc.canvasWidth = canvas
        doc.canvasHeight = canvas
        let r = rootModel(root)
        doc.background = r.background
        doc.variants = r.variants
        doc.bakeEffects = (root["vitro"] as? [String: Any])?["bake-effects"] as? Bool == true ? true : nil
        doc.mirrorAssets = bool(root["implicit-asset-mirroring"])
        doc.svgDisplayP3 = root["color-space-for-untagged-svg-colors"] as? String == "display-p3" ? true : nil
        var top = root
        top["groups"] = nil
        doc.icon = IconJSON(top)
        let groups = root["groups"] as? [[String: Any]] ?? []
        doc.groups = groups.reversed().filter { !Residual.isEffects($0) }.map { group($0, assets: assets, plain: plain) }
        doc.fitPlatform()   // a watch-only icon opens on watchOS
        doc.showCurrent()   // the fields hold base values until now
        return doc
    }

    /// The root's fill and its per-appearance values.
    static func rootModel(_ root: [String: Any]) -> SceneDocument {
        func parse(_ o: [String: Any]) -> SceneDocument {
            var d = SceneDocument()
            d.background = background(o)
            return d
        }
        var d = parse(flattened(root, SceneDocument.self))
        d.variants = variants(root, base: d, parse: parse)
        return d
    }

    /// The background a root object (with plain keys, see `flattened`) describes.
    static func background(_ root: [String: Any]) -> Fill {
        switch root["fill"] {
        // No fill at all is Icon Composer's initial fill, solid white (`IconComposition.fill`'s initializer; ictool draws
        // it exactly as a solid white, in Dark too, where light layers take it), not Automatic. Unedited it is not written.
        case nil, is NSNull: return Fill(kind: .solid, color: .white)
        case let v?:
            var f = fill(v)
            if f.kind == .automatic || f.kind == .none {   // the root's Automatic is System Light in Default
                f.kind = .systemLight
                f.rootAutomatic = true
            }
            f.axis = nil   // Icon Composer draws the background top to bottom whatever the orientation says
            return f
        }
    }

    /// A group with its base values in the fields and its per-appearance values in `variants`.
    static func group(_ raw: [String: Any], assets: URL, plain: Bool = false) -> GroupModel {
        let o = modern(raw)
        var g = groupValues(flattened(o, GroupModel.self))
        g.variants = variants(o, base: g, parse: groupValues)
        if !plain, let v = o["vitro"] as? [String: Any], let extra: GroupExtras = decode(v) {
            g.crossingStyle = extra.crossingStyle
            g.crossingGap = extra.crossingGap
            g.crossingOverrides = extra.crossingOverrides
            g.translucencyFade = extra.translucencyFade
            g.chromaticDispersion = extra.chromaticDispersion
        }
        g.mirror = mirror(o)
        var kept = raw
        kept["layers"] = nil
        g.icon = IconJSON(kept)
        var layers = o["layers"] as? [[String: Any]] ?? []
        if !plain { layers = WrittenFills.withoutCopies(layers) }   // copies made for other appearances (WrittenFills.swift)
        g.layers = layers.reversed().flatMap { LayerImages.read($0, assets: assets, plain: plain) }
        return g
    }

    /// The values a group object with plain keys describes.
    private static func groupValues(_ o: [String: Any]) -> GroupModel {
        var g = GroupModel(name: o["name"] as? String ?? "Group")
        g.visible = !(bool(o["hidden"]) ?? false)
        g.opacity = number(o["opacity"]) ?? 1
        g.blendMode = blend(o["blend-mode"]) ?? .normal
        g.individualLighting = (o["lighting"] as? String) != "combined"
        g.specular = specular(o["specular"])
        if let b = number(o["blur-material"]) { g.blurOn = true; g.blur = b } else { g.blurOn = false }
        if let r = o["refractivity"] as? [String: Any] {
            g.refractionOn = bool(r["enabled"]) ?? false
            g.refractionStrength = number(r["strength"]) ?? g.refractionStrength
            g.refractionHeight = number(r["depth"]) ?? g.refractionHeight
        } else {
            g.refractionOn = false
        }
        if let t = o["translucency"] as? [String: Any] {
            g.translucencyOn = bool(t["enabled"]) ?? true
            g.translucency = number(t["value"]) ?? 0.3
        } else {
            g.translucencyOn = true
            g.translucency = 0.3
        }
        if let s = o["shadow"] as? [String: Any] {
            g.shadow = ["layer-color": .chromatic, "none": .off][s["kind"] as? String ?? ""] ?? .neutral
            g.shadowOpacity = number(s["opacity"]) ?? 0.5
        } else {
            g.shadow = .neutral
            g.shadowOpacity = 0.5
        }
        let (t, scale) = position(o["position"])
        g.scale = scale
        g.x = scale != 0 ? t.x / scale : 0
        g.y = scale != 0 ? t.y / scale : 0
        return g
    }

    /// A layer with one image (see `LayerImages` for another image per appearance).
    static func layer(_ o: [String: Any], assets: URL, plain: Bool = false) -> LayerModel {
        let imageName = o["image-name"] as? String ?? ""
        // A layer whose fill Vitro wrote into its artwork: the layer as it was (WrittenFills.swift).
        if !plain, var l = WrittenFills.original(o, imageName: imageName, assets: assets) {
            l.mirror = mirror(o)
            l.icon = IconJSON(o)
            return l
        }
        var l = LayerModel(name: layerName(o), kind: .image, x: canvas / 2, y: canvas / 2)
        // A layer Vitro wrote from a shape, text or vector layer: take that back, unless the image was replaced.
        if !plain, let v = o["vitro"] as? [String: Any] {
            if let id = (v["id"] as? String).flatMap(UUID.init) { l.id = id }
            if v["asset"] as? String == imageName, let saved = v["layer"] as? [String: Any], let content: LayerModel = decode(saved) {
                l.kind = content.kind
                l.width = content.width; l.height = content.height; l.radius = content.radius
                l.shape = content.shape
                l.text = content.text; l.fontSize = content.fontSize; l.fontWeight = content.fontWeight; l.typeStyle = content.typeStyle
                l.vector = content.vector
                l.ring = content.ring
                l.grid = content.grid
                l.highlight = content.highlight
                l.intersection = content.intersection
                l.rotation = content.rotation
                l.flipped = content.flipped
                l.stretch = content.stretch
            }
        }
        if l.kind == .image {
            // A rotated image Vitro wrote: its source, turned again (unless the image was replaced). A photo with an EXIF
            // orientation was turned from its pixels as they lay, before Vitro drew it upright: it stays as it was written.
            var file = imageName
            if !plain, let v = o["vitro"] as? [String: Any], v["rotated"] as? String == imageName, let source = v["source"] as? String,
               number(v["rotation"]) != nil || v["flipped"] as? Bool == true || v["stretch"] != nil,
               case let path = assets.appendingPathComponent(source).path, FileManager.default.fileExists(atPath: path), !Rasterizer.turned(path) {
                file = source
                l.rotation = number(v["rotation"])
                l.flipped = v["flipped"] as? Bool == true ? true : nil
                if let st = v["stretch"] as? [Any], st.count == 2, let w = number(st[0]), let h = number(st[1]), w > 0, h > 0 {
                    l.stretch = LayerRotation.stretchValue(CGSize(width: w, height: h))
                }
            }
            l.path = file.isEmpty ? "" : assets.appendingPathComponent(file).path   // (without an image it was the Assets folder)
            if !plain, let v = o["vitro"] as? [String: Any], let saved = v["link"], let link: LayerLink = decode(saved) { l.link = link }
            let size = Rasterizer.naturalSize(path: l.path) ?? CGSize(width: 100, height: 100)
            l.width = size.width
            l.height = size.height
        }
        func values(_ o: [String: Any]) -> LayerModel {
            var m = l
            m.visible = !(bool(o["hidden"]) ?? false)
            m.opacity = number(o["opacity"]) ?? 1
            m.blendMode = blend(o["blend-mode"]) ?? .normal
            m.fill = o["fill"].map(fill) ?? Fill(kind: .automatic)
            m.glass = bool(o["glass"]) ?? true
            let (t, scale) = position(o["position"])
            m.scale = scale
            m.x = canvas / 2 + t.x
            m.y = canvas / 2 + t.y
            return m
        }
        l = values(flattened(o, LayerModel.self))
        l.variants = variants(o, base: l, parse: values)
        if !plain, let fills = (o["vitro"] as? [String: Any])?["image-fills"] as? [String: Any] {
            for (variant, value) in fills {
                guard let j = value as? [String: Any] else { continue }
                var f = Fill(kind: .image)
                f.imageLayer = (j["layer"] as? String).flatMap(UUID.init)
                if let name = j["image-name"] as? String { f.imagePath = assets.appendingPathComponent(name).path }
                if variant.isEmpty {
                    l.fill = f
                    if l.variants != nil { l.variants!.base["fill"] = .fill(f) }
                } else if l.variants?.specialized[variant]?["fill"] != nil {
                    l.variants!.specialized[variant]!["fill"] = .fill(f)
                }
            }
        }
        l.mirror = mirror(o)
        l.icon = IconJSON(o)
        return l
    }

    /// A layer object's name, its image's when missing.
    private static func layerName(_ o: [String: Any]) -> String { o["name"] as? String ?? imageNames(o).first ?? "" }

    /// A group's or layer's "asset-mirroring" ({"mirrorable": Bool}; nil when missing: as its parent). Measured with
    /// actool: a layer's value wins over its group's, a group's over the root's "implicit-asset-mirroring"; an asset
    /// mirrored is compiled Flippable ("image-left-to-right-base.svg"). A base value in "-specializations" counts too.
    static func mirror(_ o: [String: Any]) -> Bool? {
        (entries(o, "asset-mirroring").base as? [String: Any]).flatMap { bool($0["mirrorable"]) }
    }

    /// Writes `value` as `o`'s "asset-mirroring" (removed for nil), keeping specializations of other dimensions.
    static func putMirror(_ o: inout [String: Any], _ value: Bool?) {
        guard mirror(o) != value || (value == nil && o["asset-mirroring"] != nil) else { return }
        let json: Any? = value.map { ["mirrorable": $0] }
        let others = specializations(o, "asset-mirroring").filter { variantKey($0) != "" }
        o["asset-mirroring"] = others.isEmpty ? json : nil
        o["asset-mirroring-specializations"] = others.isEmpty ? nil : (json.map { [["value": $0]] } ?? []) + others
    }

    // MARK: Older spellings

    /// A group object with refraction and the highlights' place as Icon Composer writes them today. Early versions had
    /// "refractivity": true beside "refractivity-strength" and "refractivity-depth", and "specular-highlight-placement";
    /// ictool still reads them, and its `--upgrade` rewrites them (the rules here are from that):
    /// - With a strength or a depth of its own, or where "refractivity" is only on or off, each appearance or platform any
    ///   of the three names gets its value from them alone: off, 50 % and 0 where they say nothing. The base isn't
    ///   inherited, and an object's own strength and depth don't count beside the old keys.
    /// - The old place counts only without a valid "specular".
    static func modern(_ o: [String: Any]) -> [String: Any] {
        var out = o
        /// A key's entries, a plain value as the base's.
        func list(_ key: String) -> [[String: Any]] { o[key].map { [["value": $0]] } ?? specializations(o, key) }
        func put(_ key: String, _ entries: [[String: Any]]) {
            let plain = entries.count == 1 && Set(entries[0].keys) == ["value"]
            out[key] = plain ? entries[0]["value"] : nil
            out[key + "-specializations"] = plain || entries.isEmpty ? nil : entries
        }
        func has(_ key: String) -> Bool { o[key] != nil || o[key + "-specializations"] != nil }

        let on = list("refractivity"), strength = list("refractivity-strength"), depth = list("refractivity-depth")
        let apart = has("refractivity-strength") || has("refractivity-depth")
        if apart || on.contains(where: { $0["value"] is NSNumber }) {
            func place(_ e: [String: Any]) -> IconJSON { IconJSON(e.filter { $0.key != "value" }) }
            func value(_ l: [[String: Any]], _ p: IconJSON) -> Any? { l.last { place($0) == p }?["value"] }
            var places: [IconJSON] = []
            for e in on + strength + depth where !places.contains(place(e)) { places.append(place(e)) }
            put("refractivity", places.map { p in
                let whole = value(on, p), object = whole as? [String: Any]
                var e = p.object
                e["value"] = object != nil && !apart ? object! : [
                    "enabled": bool(object?["enabled"] ?? whole) ?? false,
                    "strength": number(value(strength, p)) ?? 0.5,
                    "depth": number(value(depth, p)) ?? 0,
                ]
                return e
            })
            for k in oldKeys["refractivity"]! { out[k] = nil; out[k + "-specializations"] = nil }
        }

        let place = list("specular-highlight-placement")
        func valid(_ v: Any?) -> Bool { (v as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? ["inside", "outside", "automatic"].contains(v as? String) }
        if has("specular-highlight-placement") {
            let own = list("specular")
            if !(has("specular") && own.allSatisfy({ valid($0["value"]) })), !place.isEmpty,
               place.allSatisfy({ valid($0["value"]) && $0["value"] is String }) {
                put("specular", place.map { e in e.merging(["value": e["value"] as? String == "automatic" ? true : e["value"]!]) { $1 } })
            }
            for k in oldKeys["specular"]! { out[k] = nil; out[k + "-specializations"] = nil }
        }
        return out
    }

    /// The old keys a key stands for now: they go when it is written.
    private static let oldKeys = ["refractivity": ["refractivity-strength", "refractivity-depth"], "specular": ["specular-highlight-placement"]]

    // MARK: Per-appearance values

    /// The variant a specialization entry holds ("" for the base, "dark", "watchOS", "square/dark"…), nil for entries
    /// Vitro leaves alone (other idioms, localizations).
    private static func variantKey(_ e: [String: Any]) -> String? {
        guard Set(e.keys).isSubset(of: ["value", "appearance", "idiom"]) else { return nil }
        let a = e["appearance"] as? String, i = e["idiom"] as? String
        if (e["appearance"] != nil && a.map(StyleVariants.appearances.contains) != true)
            || (e["idiom"] != nil && i.map(StyleVariants.idioms.contains) != true) { return nil }
        return [i, a].compactMap { $0 }.joined(separator: "/")
    }

    /// The entries of a key's "-specializations". None where the plain key is there too, even as null: Icon Composer
    /// reads only that then (measured with ictool for every key).
    private static func specializations(_ o: [String: Any], _ key: String) -> [[String: Any]] {
        o[key] == nil ? o[key + "-specializations"] as? [[String: Any]] ?? [] : []
    }

    /// Titles of the values of `key` that Vitro keeps but does not edit (a localization's own…).
    static func otherVariants(_ o: [String: Any], _ key: String) -> [String] {
        specializations(o, key).filter { variantKey($0) == nil }.map { e in
            let parts = [e["idiom"], e["appearance"]].compactMap { $0 as? String }
            return parts.isEmpty ? "another variant" : parts.joined(separator: " ")
        }
    }

    static func entry(_ variant: String, _ value: Any) -> [String: Any] {
        var e: [String: Any] = ["value": value]
        for part in variant.split(separator: "/").map(String.init) {
            e[StyleVariants.idioms.contains(part) ? "idiom" : "appearance"] = part
        }
        return e
    }

    /// A key's base value (nil: missing) and its per-appearance / per-platform values.
    static func entries(_ o: [String: Any], _ key: String) -> (base: Any?, variants: [String: Any]) {
        var base = o[key], variants: [String: Any] = [:]
        for e in specializations(o, key) {
            guard let v = variantKey(e) else { continue }
            if v.isEmpty { base = e["value"] ?? NSNull() } else { variants[v] = e["value"] ?? NSNull() }
        }
        return (base, variants)
    }

    /// The platforms an icon is made for, from "supported-platforms" ("squares": "shared" or a list, "circles":
    /// ["watchOS"]); empty for a scene that is not an icon.
    static func platforms(of doc: SceneDocument) -> [Platform] {
        guard let p = doc.icon?.object["supported-platforms"] as? [String: Any] else { return [] }
        var out: [Platform] = []
        if let mode = squares(in: p) { out = mode.platforms } else if (p["squares"] as? [Any])?.isEmpty == false { out = [.square] }
        if let circles = p["circles"] as? [Any], !circles.isEmpty { out.append(.watch) }
        return out
    }

    /// Icon Composer's "iOS, macOS" setting ("squares"), nil when off or not an icon.
    static func squares(of doc: SceneDocument) -> SquarePlatforms? {
        (doc.icon?.object["supported-platforms"] as? [String: Any]).flatMap { squares(in: $0) }
    }

    private static func squares(in p: [String: Any]) -> SquarePlatforms? {
        if p["squares"] is String { return .shared }
        let list = p["squares"] as? [String] ?? []
        switch (list.contains("iOS"), list.contains("macOS")) {
        case (true, true): return .unique
        case (true, false): return .iOS
        case (false, true): return .macOS
        default: return nil
        }
    }

    /// Writes "supported-platforms" as Icon Composer's document inspector does (measured 2026-12-01): "squares" is
    /// "shared", ["iOS", "macOS"] (Unique), ["iOS"] or ["macOS"], or missing when off; "circles" is ["watchOS"] or
    /// missing. The rest of the file (per-idiom values among them) stays as it is.
    static func setPlatforms(_ doc: inout SceneDocument, squares: SquarePlatforms?, watch: Bool) {
        guard var root = doc.icon?.object else { return }
        var p: [String: Any] = [:]
        if let squares { p["squares"] = squares.json }
        if watch { p["circles"] = ["watchOS"] }
        root["supported-platforms"] = p
        doc.icon = IconJSON(root)
        doc.fitPlatform()
    }

    /// `o` with each of `M`'s keys holding its base value as a plain key.
    static func flattened<M: Styled>(_ o: [String: Any], _: M.Type) -> [String: Any] {
        var out = o
        for k in M.styleKeys {
            out[k.key + "-specializations"] = nil
            out[k.key] = entries(o, k.key).base.flatMap { plain($0, k.key) }
        }
        return out
    }

    /// A value as a plain key has it: a null counts as missing, but a null fill is None.
    private static func plain(_ value: Any, _ key: String) -> Any? { value is NSNull ? (key == "fill" ? "none" : nil) : value }

    /// The per-appearance values of an object whose base values `base` holds; `parse` reads values from plain keys.
    private static func variants<M: Styled>(_ o: [String: Any], base: M, parse: ([String: Any]) -> M) -> StyleVariants? {
        let flat = flattened(o, M.self)
        var v = StyleVariants()
        for k in M.styleKeys {
            for (name, value) in entries(o, k.key).variants {
                var one = flat
                one[k.key] = plain(value, k.key)
                v.specialized[name, default: [:]][k.key] = k.get(parse(one))
            }
        }
        guard !v.specialized.isEmpty else { return nil }
        v.base = base.styleValues()
        return v
    }

    /// Writes the properties whose base or per-appearance values differ from `old` (all of them when there is no
    /// `old`, apart from those `skip` leaves out). `json` gives a property's JSON from a model holding the value.
    private static func putStyles<M: Styled>(_ o: inout [String: Any], _ new: M, old: M?,
                                             skip: (String, StyleValue, [String: StyleValue]) -> Bool = { _, _, _ in false },
                                             json: (String, M) -> Any) {
        func overrides(_ m: M, _ key: String) -> [String: StyleValue] {
            Dictionary(uniqueKeysWithValues: (m.variants?.overrides(key) ?? []).map { ($0.variant, $0.value) })
        }
        for k in M.styleKeys {
            guard let base = new.baseValue(k.key) else { continue }
            let own = overrides(new, k.key)
            if let old {
                let was = overrides(old, k.key)
                if old.baseValue(k.key)?.isSame(as: base) == true, was.keys == own.keys, was.allSatisfy({ own[$0]!.isSame(as: $1) }) { continue }
            } else if skip(k.key, base, own) {
                continue
            }
            func value(_ v: StyleValue) -> Any {
                var m = new
                k.set(&m, v)
                return json(k.key, m)
            }
            if M.self == GroupModel.self, let old = oldKeys[k.key] {   // written in today's spelling
                let m = modern(o)
                for key in [k.key, k.key + "-specializations"] { o[key] = m[key] }
                for key in old { o[key] = nil; o[key + "-specializations"] = nil }
            }
            let others = specializations(o, k.key).filter { variantKey($0) == nil }
            if own.isEmpty && others.isEmpty {
                o[k.key] = value(base)
                o[k.key + "-specializations"] = nil
            } else {
                o[k.key] = nil
                o[k.key + "-specializations"] = [["value": value(base)]]
                    + StyleVariants.order.compactMap { v in own[v].map { entry(v, value($0)) } }
                    + others
            }
        }
    }

    // MARK: Writing

    /// What a save did with the files the document uses.
    struct Saved {
        /// Each picture's path in the document → its name in the icon's Assets folder.
        var names: [String: String] = [:]
        /// Files that were gone: icon.json names them, but Assets doesn't hold them.
        var missing: [String] = []
        /// Pictures written anew for Xcode, each by its file's name, its name in the icon and the reason.
        var rewritten: [Rewritten] = []
        typealias Rewritten = (file: String, name: String, why: IconPicture.Problem)
    }

    /// Writes `doc` as a .icon at `url`, whole or not at all (IconPackage.swift). Image files are copied into its Assets
    /// folder; shape, text and vector layers are written as SVGs there. `refusingMissing`: throws `MissingFiles` instead
    /// of saving without a picture that is gone. `finish` gets the new package before it takes its place.
    @discardableResult
    static func write(_ doc: SceneDocument, to url: URL, existing: IconPackage.Existing = .update, refusingMissing: Bool = false,
                      finish: (URL) throws -> Void = { _ in }) throws -> Saved {
        var saved = Saved()
        try IconPackage.write(to: url, existing: existing) { package in
            saved = try fill(package, with: doc, own: url.appendingPathComponent("Assets"))
            if refusingMissing, !saved.missing.isEmpty { throw MissingFiles(names: saved.missing) }
            try finish(package)
        }
        return saved
    }

    /// Writes `doc` into the package at `url`, which holds the icon as it is now when it is saved in place. `own`: the
    /// Assets folder of the icon being saved, untouched until the new package takes its place.
    private static func fill(_ url: URL, with doc: SceneDocument, own: URL) throws -> Saved {
        let settled = doc.settled()
        // Fills only Vitro draws go into the layers' artwork (WrittenFills.swift): the layers as they are saved.
        let plan = WrittenFills.prepare(settled)
        let doc = plan.doc
        let fm = FileManager.default
        let assets = url.appendingPathComponent("Assets")
        try fm.createDirectory(at: assets, withIntermediateDirectories: true)
        var root = doc.icon?.object ?? ["supported-platforms": defaultPlatforms]
        let fresh = doc.icon == nil
        var vitro = root["vitro"] as? [String: Any] ?? [:]
        vitro["bake-effects"] = doc.bakeEffects == true ? true : nil
        let writtenBefore = vitro["written-assets"] as? [String] ?? []
        vitro["written-assets"] = nil
        root["vitro"] = vitro.isEmpty ? nil : vitro
        if bool(root["implicit-asset-mirroring"]) != doc.mirrorAssets { root["implicit-asset-mirroring"] = doc.mirrorAssets }
        // Icon Composer reads only "display-p3" (anything else makes the file unreadable); missing is sRGB.
        root["color-space-for-untagged-svg-colors"] = doc.svgDisplayP3 == true ? "display-p3" : nil
        putStyles(&root, doc, old: fresh ? nil : rootModel(root)) { _, d in json(d.background, root: true) }

        // What Vitro wrote last time goes first: files it makes are made anew, and one it no longer needs is gone.
        var generatedBefore = Set(writtenBefore)   // bitmaps of fills written last time (WrittenFills.swift)
        // Saved in place, the file on disk tells what its last save generated (the app's document still holds what it
        // read when it was opened, before that save).
        if let data = try? Data(contentsOf: url.appendingPathComponent("icon.json")),
           let old = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            generatedBefore.formUnion((old["vitro"] as? [String: Any])?["written-assets"] as? [String] ?? [])
            for g in old["groups"] as? [[String: Any]] ?? [] {
                for l in g["layers"] as? [[String: Any]] ?? [] {
                    guard let v = l["vitro"] as? [String: Any] else { continue }
                    for k in ["asset", "rotated"] { if let a = v[k] as? String { generatedBefore.insert(a) } }
                }
            }
        }
        for g in doc.groups {
            for l in g.layers {
                guard let v = l.icon?.object["vitro"] as? [String: Any] else { continue }
                if let a = v["asset"] as? String { generatedBefore.insert(a) }
                if let a = v["rotated"] as? String { generatedBefore.insert(a) }   // a rotated image's file (Rotation.swift)
            }
        }
        // Effects baked by an earlier save are never read (Residual.swift); their images go too.
        for name in generatedBefore.union(Residual.assets(in: url)) { try? fm.removeItem(at: assets.appendingPathComponent(name)) }

        // Asset names: pictures keep theirs, those already in an icon before others, and all before a file Vitro makes
        // takes one. (Only image layers were counted once, and by exact name: “Logo.svg” went over “logo.svg”, and a new
        // layer's picture over another's fill.)
        let files = AssetWriter(own: own, folder: assets)
        var sources: [String] = []
        for g in doc.groups {
            for l in g.layers {
                for var m in [l, plan.originals[l.id]].compactMap({ $0 }) {
                    if m.kind == .image { sources.append(m.path) }
                    WrittenFills.mapImagePaths(&m) { sources.append($0); return $0 }
                }
            }
        }
        sources.removeAll(where: \.isEmpty)
        let inIcon = { (path: String) in URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent == "Assets" }
        for path in sources.filter(inIcon) + sources.filter({ !inIcon($0) }) { files.reserve(path) }

        var groups: [[String: Any]] = []
        // Layers other layers point at keep their ids: those image fills show, and the sources edge highlights and
        // intersection layers follow (a plain image layer has none otherwise, and a new one each time it is opened: an
        // intersection of two such layers lost its link at the first edit after reopening).
        // (The fills as they were before `WrittenFills` put them into the artwork: the layer kept beside it names its
        // source too, and lost it when every appearance had the fill.)
        let linked = doc.imageFillLayerIDs.union(settled.imageFillLayerIDs).union(doc.groups.flatMap { $0.layers.flatMap { ($0.highlight?.sources ?? []) + ($0.intersection?.sources ?? []) } })
        let filled = Set(plan.originals.keys).union(plan.copies.keys)
        for g in doc.groups.reversed() {
            var o = groupJSON(g, canvas: doc.canvas)
            var layers: [[String: Any]] = []
            for s in LayerImages.saved(g, on: platforms(of: doc), written: filled, linked: linked).reversed() {
                layers.append(try layerJSON(s.layer, in: g, canvas: doc.canvas, files: files, linked: linked,
                                            original: plan.originals[s.layer.id], copyOf: plan.copies[s.layer.id], together: s.together))
            }
            o["layers"] = layers
            groups.append(o)
        }
        root["groups"] = groups
        let written = files.names.all.filter { WrittenFills.isWritten($0.content) }.map(\.name)
        if !written.isEmpty {
            var v = root["vitro"] as? [String: Any] ?? [:]
            v["written-assets"] = written
            root["vitro"] = v
        }
        var features = root["features"] as? [String] ?? []
        func need(_ f: String) { if !features.contains(f) { features.append(f) } }
        for o in groups {
            if values(o, "specular").contains(where: { $0 is String }) { need("specular-location") }
            if values(o, "refractivity").contains(where: { bool(($0 as? [String: Any])?["enabled"]) == true }) { need("refractivity") }
        }
        if !features.isEmpty { root["features"] = features }

        try IconPackage.writeJSON(root, into: url)
        // Every file named is there, or known to be gone.
        for name in Array(files.copied.values) + files.made where !files.missing.contains(name) && !fm.fileExists(atPath: assets.appendingPathComponent(name).path) {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: own.appendingPathComponent(name).path])
        }
        return Saved(names: files.copied, missing: files.missing, rewritten: files.rewritten)
    }

    /// The Assets folder of an icon being written.
    private final class AssetWriter {
        let own: URL, folder: URL
        private(set) var names = AssetNames()
        /// Each picture's path → its name here.
        private(set) var copied: [String: String] = [:]
        private(set) var missing: [String] = []
        private(set) var rewritten: [Saved.Rewritten] = []
        /// Files Vitro makes.
        private(set) var made: [String] = []
        private let present: Set<String>

        init(own: URL, folder: URL) {
            (self.own, self.folder) = (own.standardizedFileURL, folder)
            present = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        }

        func reserve(_ path: String) {
            // (One written anew doesn't take the place of the icon's own file it is made from.)
            if isOwn(path), IconPicture.rewritten(path) != nil { _ = names.claim(URL(fileURLWithPath: path).lastPathComponent, for: "source:" + path) }
            _ = names.claim(IconPicture.name(path), for: path)
        }

        /// Whether the file at `path` is in the icon being saved.
        private func isOwn(_ path: String) -> Bool {
            let source = URL(fileURLWithPath: path)
            return present.contains(source.lastPathComponent) && source.deletingLastPathComponent().standardizedFileURL.path == own.path
        }

        /// A name for a file Vitro makes of `content`.
        func claim(_ name: String, for content: String) -> String {
            let n = names.claim(name, for: content)
            made.append(n)
            return n
        }

        /// Copies the file at `path` in, unless the package holds it already (an icon saved in place), or writes it as
        /// Xcode can use it (`IconPicture`). Returns its name.
        func copy(_ path: String) throws -> String {
            if let known = copied[path] { return known }
            let source = URL(fileURLWithPath: path)
            let name = names.claim(IconPicture.name(path), for: path)
            copied[path] = name
            var folderThere: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &folderThere), !folderThere.boolValue else { missing.append(name); return name }
            if let why = IconPicture.rewritten(path) {
                try IconPicture.write(path, to: folder.appendingPathComponent(name))
                rewritten.append((source.lastPathComponent, name, why))
            } else if source.lastPathComponent != name || !isOwn(path) {
                try put(source, as: name)
            }
            return name
        }

        /// Copies a file Vitro made in under a name claimed for it.
        func put(_ source: URL, as name: String) throws {
            let dest = folder.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: source.resolvingSymlinksInPath(), to: dest)
        }
    }

    /// Xcode can't compile an icon with a longer layer or group name (in characters; measured).
    static let longestName = 240

    private static func groupJSON(_ g: GroupModel, canvas: CGSize) -> [String: Any] {
        let fresh = g.icon == nil
        var o = g.icon?.object ?? [:]
        let name = String(g.name.prefix(longestName))
        if fresh || (o["name"] as? String ?? "Group") != name { o["name"] = name }   // read as "Group" when missing
        // Refraction is only written once it is used, so files stay readable by Icon Composer versions without it.
        putStyles(&o, g, old: fresh ? nil : group(o, assets: URL(fileURLWithPath: "/")),
                  skip: { key, base, own in key == "refractivity" && own.isEmpty && base == .refraction(false, g.refractionStrength, g.refractionHeight) }) { key, g in
            switch key {
            case "opacity": g.opacity
            case "blend-mode": blendName(g.blendMode)
            case "lighting": g.individualLighting ? "individual" : "combined"
            case "specular": specularJSON(g.specular)
            case "blur-material": g.blurOn ? g.blur : NSNull()
            case "refractivity": ["enabled": g.refractionOn, "strength": g.refractionStrength, "depth": g.refractionHeight]
            case "translucency": ["enabled": g.translucencyOn, "value": g.translucency]
            case "shadow": ["kind": [ShadowKind.chromatic: "layer-color", .off: "none"][g.shadow] ?? "neutral", "opacity": g.shadowOpacity]
            case "hidden": !g.visible
            case "position": ["scale": g.scale, "translation-in-points": [g.x * g.scale, g.y * g.scale]]
            default: NSNull()
            }
        }
        let extra = GroupExtras(crossingStyle: g.crossingStyle, crossingGap: g.crossingGap,
                                crossingOverrides: g.crossingOverrides, translucencyFade: g.translucencyFade,
                                chromaticDispersion: g.chromaticDispersion)
        o["vitro"] = extra.isEmpty ? nil : encode(extra)
        putMirror(&o, g.mirror)
        return o
    }

    private static func layerJSON(_ l: LayerModel, in g: GroupModel, canvas: CGSize, files: AssetWriter,
                                  linked: Set<UUID> = [],
                                  original: LayerModel? = nil, copyOf: UUID? = nil,
                                  together: LayerImages.Together? = nil) throws -> [String: Any] {
        let fresh = l.icon == nil
        var o = l.icon?.object ?? [:]
        let title = String(l.name.prefix(longestName))
        if fresh || layerName(o) != title { o["name"] = title }
        // Compared with the plain reading: a layer with an image fill always writes what Icon Composer reads.
        putStyles(&o, l, old: fresh ? nil : layer(o, assets: files.own, plain: true)) { key, l in
            switch key {
            case "opacity": l.opacity
            case "blend-mode": blendName(l.blendMode)
            case "fill": json(l.fill, root: false)
            case "glass": l.glass
            case "hidden": !l.visible
            case "position": ["scale": l.scale, "translation-in-points": [l.x - canvas.width / 2, l.y - canvas.height / 2]]
            default: NSNull()
            }
        }

        var vitro: [String: Any] = [:]
        if l.kind == .image, l.path.isEmpty {   // a layer without an image, as it was read
            if !g.overrides.isEmpty || linked.contains(l.id) { vitro["id"] = l.id.uuidString }
        } else if l.kind == .image {
            // Keep the file's name; copy it in when it lives somewhere else (a new image, or Save As).
            let name: String
            if let together {   // an image per appearance (LayerImages.swift)
                name = try together.put(into: &o, copy: files.copy)
            } else {
                name = try files.copy(l.path)
                o["image-name"] = name
            }
            if !g.overrides.isEmpty || linked.contains(l.id) { vitro["id"] = l.id.uuidString }
            if var link = l.link {   // the file it follows (LinkedFiles.swift)
                if files.rewritten.contains(where: { $0.name == name }), LinkedFiles.holds(l) { link.content = LinkedFiles.stamp(ofFile: files.folder.appendingPathComponent(name).path) }
                vitro["link"] = encode(link)
            }
            // Rotated (Rotation.swift): the layer shows the rotated file; the source stays beside it to rotate again.
            if l.rotates, let made = LayerRotation.asset(for: l) {
                let stem = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
                let turned = abs(LayerRotation.normalized(l.rotation ?? 0)) > 1e-6
                let how = turned ? "rotated" : l.flipped == true ? "flipped" : "stretched"
                let rotated = files.claim("\(stem) \(how).\(made.url.pathExtension)", for: "rotated:" + l.id.uuidString)
                try files.put(made.url, as: rotated)
                o["image-name"] = rotated
                vitro["id"] = l.id.uuidString
                vitro["source"] = name
                vitro["rotated"] = rotated
                vitro["rotation"] = turned ? LayerRotation.normalized(l.rotation ?? 0) : nil
                vitro["flipped"] = l.flipped == true ? true : nil
                let st = LayerRotation.stretch(l)
                vitro["stretch"] = LayerRotation.stretched(l) ? [st.width, st.height] : nil
            }
        } else {
            let name = files.claim(safe(l.name) + ".svg", for: "vitro:" + l.id.uuidString)
            if l.rotates, let made = LayerRotation.asset(for: l) {   // the artwork rotated (Rotation.swift)
                try files.put(made.url, as: name)
            } else {
                let dest = files.folder.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: dest)   // (one left over may be spelled in another case)
                try (svg(for: l) ?? emptySVG).write(to: dest, atomically: true, encoding: .utf8)
            }
            o["image-name"] = name
            var content = l
            content.icon = nil
            content.mirror = nil
            content.mirrored = nil
            content.displayP3 = nil
            vitro["id"] = l.id.uuidString
            vitro["asset"] = name
            vitro["layer"] = encode(content)
        }
        // Image fills (ImageFill.swift), per variant ("" the base): Icon Composer reads "system-light" in the fill.
        var fills: [String: Any] = [:]
        func imageFill(_ v: StyleValue?) throws -> [String: Any]? {
            guard case .fill(let f)? = v, f.kind == .image else { return nil }
            if let id = f.imageLayer { return ["layer": id.uuidString] }
            guard !f.imagePath.isEmpty else { return [:] }
            return ["image-name": try files.copy(f.imagePath)]
        }
        if let base = try imageFill(l.baseValue("fill")) { fills[""] = base }
        for (variant, value) in l.variants?.overrides("fill") ?? [] { if let f = try imageFill(value) { fills[variant] = f } }
        if !fills.isEmpty { vitro["image-fills"] = fills }
        // A layer saved with its fill written into its artwork (WrittenFills.swift): the layer as it was, and its own
        // image's file (kept in Assets even where no appearance shows it), to read back; a copy for other appearances.
        if let original {
            var w: [String: Any] = ["asset": o["image-name"] as? String ?? ""]
            if original.kind == .image, !original.path.isEmpty { w["source"] = try files.copy(original.path) }
            var content = original
            content.icon = nil
            content.mirror = nil
            content.mirrored = nil
            content.displayP3 = nil
            // Pictures its image fills show, copied in and named by their file in Assets.
            try WrittenFills.mapImagePaths(&content, files.copy)
            w["layer"] = encode(content)
            vitro["written"] = w
            vitro["id"] = original.id.uuidString
            vitro["asset"] = nil
            vitro["layer"] = nil
            vitro["image-fills"] = nil
            vitro["source"] = nil
            vitro["rotated"] = nil
            vitro["rotation"] = nil
            vitro["flipped"] = nil
            vitro["stretch"] = nil
        }
        if let copyOf {
            vitro = ["copy-of": copyOf.uuidString]
        }
        o["vitro"] = vitro.isEmpty ? nil : vitro
        // Its one image now takes the place of those the file had by appearance.
        if o["image-name"] != nil, l.icon?.object["image-name"] == nil { o["image-name-specializations"] = nil }
        putMirror(&o, l.mirror)
        return o
    }

    /// A layer's name as the name of a file made for it, without its extension (and with room for more words after it).
    static func safe(_ s: String) -> String {
        let t = String(s.map { "/:\\".contains($0) ? "-" : $0 }.drop { $0 == "." }).clipped(to: 200)
        return t.isEmpty ? "Layer" : t
    }

    // MARK: Layer artwork as SVG

    static let emptySVG = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1\" height=\"1\" viewBox=\"0 0 1 1\"/>\n"

    /// A shape, text or vector layer's artwork at its content size, in the colours Vitro draws it with before its fill.
    static func svg(for l: LayerModel) -> String? {
        let size = l.contentSize
        guard size.width > 0, size.height > 0 else { return nil }
        let body: String
        switch l.kind {
        case .image:
            return nil
        case .shape:
            let path = Shapes.path(l.shape, in: CGRect(origin: .zero, size: size), radius: l.radius)
            body = "  <path d=\"\(PathData.string(path))\" fill=\"#FFFFFF\"/>\n"
        case .ring:
            body = ConcentricRing.svgBody(l.ring ?? RingSpec())
        case .grid:
            body = BlueprintGrid.svgBody(l.grid ?? BlueprintGridSpec())
        case .text:
            guard let glyphs = Outlines.textPath(l) else { return nil }
            var flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height)   // y-up glyphs to y-down
            guard let path = glyphs.copy(using: &flip) else { return nil }
            body = "  <path d=\"\(PathData.string(path))\" fill=\"#FFFFFF\"/>\n"
        case .vector:
            guard let art = l.vector else { return nil }
            let (path, width) = art.fitted(to: size)
            body = "  <path d=\"\(PathData.string(path))\" \(ICExport.paint(art, strokeWidth: width, solid: nil))/>\n"
        }
        let w = ICExport.num(size.width), h = ICExport.num(size.height)
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!-- Written by Vitro -->
        <svg xmlns="http://www.w3.org/2000/svg" width="\(w)" height="\(h)" viewBox="0 0 \(w) \(h)">
        \(body)</svg>

        """
    }

    // MARK: Values

    /// A key's value and all its specializations' values.
    private static func values(_ o: [String: Any], _ key: String) -> [Any] {
        ((o[key].map { [$0] } ?? []) + specializations(o, key).compactMap { $0["value"] }).filter { !($0 is NSNull) }
    }

    /// The files a layer object names as its image, each once.
    static func imageNames(_ o: [String: Any]) -> [String] {
        var seen = Set<String>()
        return values(o, "image-name").compactMap { $0 as? String }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    static func number(_ v: Any?) -> Double? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n.doubleValue
    }

    static func bool(_ v: Any?) -> Bool? { (v as? NSNumber)?.boolValue }

    static func position(_ v: Any?) -> (CGPoint, Double) {
        guard let p = v as? [String: Any] else { return (.zero, 1) }
        let t = p["translation-in-points"] as? [Any] ?? []
        let x = t.count > 0 ? number(t[0]) ?? 0 : 0, y = t.count > 1 ? number(t[1]) ?? 0 : 0
        return (CGPoint(x: x, y: y), number(p["scale"]) ?? 1)
    }

    static func specular(_ v: Any?) -> SpecularKind {
        switch v {
        case let s as String: s == "inside" ? .inside : s == "outside" ? .outside : .automatic
        case let b as NSNumber where CFGetTypeID(b) == CFBooleanGetTypeID(): b.boolValue ? .automatic : .off
        default: .automatic
        }
    }

    static func specularJSON(_ k: SpecularKind) -> Any {
        switch k {
        case .off: false
        case .automatic: true
        case .inside: "inside"
        case .outside: "outside"
        }
    }

    static let blendNames: [BlendMode: String] = [
        .normal: "normal", .darken: "darken", .multiply: "multiply", .plusDarker: "plus-darker", .lighten: "lighten",
        .screen: "screen", .plusLighter: "plus-lighter", .overlay: "overlay", .softLight: "soft-light", .hardLight: "hard-light",
    ]
    static func blend(_ v: Any?) -> BlendMode? { (v as? String).flatMap { s in blendNames.first { $0.value == s }?.key } }
    static func blendName(_ b: BlendMode) -> String { blendNames[b] ?? "normal" }

    static func fill(_ v: Any) -> Fill {
        switch v {
        case let s as String:
            return Fill(kind: ["system-light": .systemLight, "system-dark": .systemDark, "none": .none][s] ?? .automatic)
        case let o as [String: Any]:
            if let c = (o["solid"] as? String).flatMap(color) { return Fill(kind: .solid, color: c) }
            if let stops = o["linear-gradient"] as? [String], stops.count >= 2, let a = color(stops[0]), let b = color(stops[stops.count - 1]) {
                var f = Fill(kind: .gradient, color: a, color2: b)
                if let orientation = o["orientation"] as? [String: Any],
                   let start = orientation["start"] as? [String: Any], let stop = orientation["stop"] as? [String: Any] {
                    let axis = GradientAxis(x0: number(start["x"]) ?? 0.5, y0: number(start["y"]) ?? 0,
                                            x1: number(stop["x"]) ?? 0.5, y1: number(stop["y"]) ?? 1)
                    f.axis = axis == GradientAxis() ? nil : axis
                }
                return f
            }
            if let c = (o["automatic-gradient"] as? String).flatMap(color) {
                // Icon Composer's Gradient with "Use Automatic Color": the renderer derives the other colour.
                var f = Fill(kind: .gradient, color2: c, automaticColor: true)
                f.color = f.drawnColors?.0 ?? c
                return f
            }
            return Fill(kind: .automatic)
        default:
            return Fill(kind: .automatic)
        }
    }

    static func json(_ f: Fill, root: Bool) -> Any {
        switch f.kind {
        case .automatic: return "automatic"
        case .none: return root ? "automatic" : "none"
        // Icon Composer has no background images or image fills. A layer's reads System Light there: Vitro draws it as Icon
        // Composer does (unlike Automatic on an SVG in Dark), so baked effects start from what ictool shows, and white
        // takes any colour under the effects group's Hard Light.
        case .image, .video: return "system-light"
        case .systemLight: return root && f.isRootAutomatic ? "automatic" : "system-light"
        case .systemDark: return "system-dark"
        case .solid: return ["solid": colorString(f.color)]
        case .gradient where f.isAutomaticGradient:
            return ["automatic-gradient": colorString(f.color2)]
        case .gradient:
            let a = f.axis ?? GradientAxis()
            return ["linear-gradient": [colorString(f.color), colorString(f.color2)],
                    "orientation": ["start": ["x": a.x0, "y": a.y0], "stop": ["x": a.x1, "y": a.y1]]]
        }
    }

    /// "srgb:r,g,b,a", "extended-srgb:…", "display-p3:…", "extended-display-p3:…", "gray:w,a", "extended-gray:…"
    static func color(_ s: String) -> RGBA? {
        let parts = s.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let c = parts[1].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }.map { CGFloat($0) }
        let name: CFString
        switch parts[0] {
        case "srgb": name = CGColorSpace.sRGB
        case "extended-srgb": name = CGColorSpace.extendedSRGB
        case "display-p3": name = CGColorSpace.displayP3
        case "extended-display-p3": name = CGColorSpace.extendedDisplayP3
        case "gray": name = CGColorSpace.genericGrayGamma2_2
        case "extended-gray": name = CGColorSpace.extendedGray
        default: return nil
        }
        guard let space = CGColorSpace(name: name), c.count == space.numberOfComponents + 1,
              let color = CGColor(colorSpace: space, components: c),
              let srgb = color.converted(to: CGColorSpace(name: CGColorSpace.extendedSRGB)!, intent: .defaultIntent, options: nil),
              let k = srgb.components, k.count == 4 else { return nil }
        return RGBA(r: k[0], g: k[1], b: k[2], a: k[3])
    }

    static func colorString(_ c: RGBA) -> String {
        let inRange = [c.r, c.g, c.b].allSatisfy { $0 >= 0 && $0 <= 1 }
        return String(format: "%@:%.5f,%.5f,%.5f,%.5f", inRange ? "srgb" : "extended-srgb", c.r, c.g, c.b, c.a)
    }

    // MARK: Vitro's own settings

    struct GroupExtras: Codable {
        var crossingStyle: CrossingStyle?
        var crossingGap: Double?
        var crossingOverrides: [CrossingOverride]?
        var translucencyFade: TranslucencyFade?
        var chromaticDispersion: Double?
        var isEmpty: Bool { crossingStyle == nil && crossingGap == nil && crossingOverrides == nil && translucencyFade == nil && chromaticDispersion == nil }
    }

    private static func encode<T: Encodable>(_ value: T) -> Any? {
        (try? JSONEncoder().encode(value)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }

    static func decode<T: Decodable>(_ object: Any) -> T? {
        (try? JSONSerialization.data(withJSONObject: object)).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
}
