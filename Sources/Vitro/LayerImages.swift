import Foundation

// A layer with another image in some appearance or on some platform ("image-name-specializations" in icon.json; Icon
// Composer, ictool and actool show it, 2026-12-15). Vitro's layers have one image each, so it reads as a layer per image,
// each shown only where its image is, as Replace for Dark makes them (AppearanceImage.swift): every command works on
// them as on any other. Saved, they are the one layer of the file again while only what it can hold was changed (their
// images, and every other value alike); changed apart, they are saved as the layers they are, which draw the same.

struct LayerImages {
    /// The layer object as the file has it.
    let object: [String: Any]
    /// The images shown somewhere, by their names in Assets: Default's on iOS and macOS first.
    let files: [String]
    private let shown: [Int?]   // per place: which of `files` it shows
    private let named: (base: Any?, variants: [String: Any])

    /// A platform in Default, Dark or Mono.
    struct Place {
        let platform: Platform
        let appearance: Appearance
        let chain: VariantChain
        var keys: [String] { chain.keys }
    }

    /// Every place a value can differ (whatever the icon is made for: that can change).
    static let places: [Place] = Platform.allCases.flatMap { p in
        [Appearance.default, .dark, .tinted].map { Place(platform: p, appearance: $0, chain: VariantChain(platform: p, appearance: $0)) }
    }

    /// Nil for a layer whose image is the same everywhere, or that has none at all.
    init?(_ object: [String: Any]) {
        guard object["image-name"] == nil, object["image-name-specializations"] != nil else { return nil }
        let named = IconFile.entries(object, "image-name")
        var files: [String] = []
        let shown = Self.places.map { place -> Int? in
            guard let name = (place.keys.lazy.compactMap { named.variants[$0] }.first ?? named.base) as? String, !name.isEmpty else { return nil }
            if let i = files.firstIndex(of: name) { return i }
            files.append(name)
            return files.count - 1
        }
        guard !files.isEmpty else { return nil }
        (self.object, self.files, self.shown, self.named) = (object, files, shown, named)
    }

    /// Whether a group or layer object is shown, per place.
    static func visible(_ o: [String: Any]) -> [Bool] {
        let hidden = IconFile.entries(o, "hidden")
        return places.map { p in !(IconFile.bool(p.keys.lazy.compactMap { hidden.variants[$0] }.first ?? hidden.base) ?? false) }
    }

    /// The places without an image that keep Xcode from taking an icon made for `platforms`: one that shows the layer in
    /// some appearance needs an image in every one (actool, 2026-12-15; the watch has only Default, and iOS and macOS are
    /// built apart, by their own values, even where they share a design). `visible`: where the layer is shown.
    func gaps(on platforms: [Platform], visible: [Bool]) -> [Place] {
        let built = platforms.flatMap { $0 == .square ? [.iOS, .macOS] : [$0] }
        let used = Self.places.indices.filter { i in
            let p = Self.places[i]
            return built.contains(p.platform) && (p.platform != .watch || p.appearance == .default)
        }
        let showing = Set(used.filter { visible[$0] }.map { Self.places[$0].platform })
        return used.filter { shown[$0] == nil && showing.contains(Self.places[$0].platform) }.map { Self.places[$0] }
    }

    /// "Dark", "iOS Dark", "watchOS".
    static func title(of gaps: [Place]) -> String {
        var out: [String] = []
        for p in gaps {
            let a = StyleVariants.title(p.appearance.variant)
            let both = [Platform.iOS, .macOS].allSatisfy { s in gaps.contains { $0.platform == s && $0.appearance == p.appearance } }
            let title = p.platform == .watch ? p.platform.title : both ? a : "\(p.platform.title) \(a)"
            if !out.contains(title) { out.append(title) }
        }
        return out.joined(separator: ", ")
    }

    /// The name of the layer that shows image `i`: the layer's own for the first, "Logo (Dark)" for another.
    func name(_ i: Int, of name: String) -> String {
        guard i > 0 else { return name }
        var places = StyleVariants.order.filter { named.variants[$0] as? String == files[i] }.map(StyleVariants.title)
        if places.isEmpty {   // (the base's, where Default has an image of its own)
            places = zip(Self.places, shown).filter { $0.1 == i }.map { StyleVariants.title($0.0.keys.last!) }
            places = places.enumerated().filter { places.firstIndex(of: $1) == $0 }.map(\.element)
        }
        return "\(name) (\(places.joined(separator: ", ")))"
    }

    // MARK: Reading

    /// A layer object as objects with one image each: itself, or one per image.
    static func apart(_ o: [String: Any]) -> [[String: Any]] {
        guard let images = LayerImages(o) else { return [o] }
        let whole = IconFile.layer(o, assets: URL(fileURLWithPath: "/"), plain: true)
        let visible = visible(o)
        return images.files.indices.map { i in
            var one = o
            one["name"] = images.name(i, of: whole.name)
            one["image-name"] = images.files[i]
            one["image-name-specializations"] = nil
            one["hidden"] = nil
            one["hidden-specializations"] = IconFile.hiddenJSON(shownWhere: zip(images.shown, visible).map { $0 == i && $1 })
            if i > 0, var v = one["vitro"] as? [String: Any] {   // the first is the layer Vitro knows
                v["id"] = nil
                v["link"] = nil
                one["vitro"] = v.isEmpty ? nil : v
            }
            return one
        }
    }

    /// The layers of an object.
    static func read(_ o: [String: Any], assets: URL, plain: Bool) -> [LayerModel] {
        guard LayerImages(o) != nil else { return [IconFile.layer(o, assets: assets, plain: plain)] }
        return apart(o).map { one in
            var l = IconFile.layer(one, assets: assets, plain: plain)
            l.icon = IconJSON(o)   // (what they are saved as again)
            return l
        }
    }

    // MARK: Saving

    /// A layer as it is saved: one of the group's, or several that are one layer of the file.
    struct Saved {
        var layer: LayerModel
        var together: Together?
    }

    struct Together {
        var images: LayerImages
        var members: [LayerModel]
        /// An image everywhere, the layer hidden where it had none (`gaps`).
        var filled: Bool
    }

    /// The group's layers (bottom to top) as they are saved, in an icon made for `platforms`. `written`: their fill goes
    /// into their artwork (WrittenFills.swift); `linked`: another layer names them.
    static func saved(_ g: GroupModel, on platforms: [Platform], written: Set<UUID>, linked: Set<UUID>) -> [Saved] {
        let linked = g.overrides.isEmpty ? linked : Set(g.layers.map(\.id))   // (crossings name them too)
        var out: [Saved] = []
        var i = 0
        while i < g.layers.count {
            let one = together(g, at: i, on: platforms, written: written, linked: linked) ?? Saved(layer: g.layers[i])
            out.append(one)
            i += one.together?.members.count ?? 1
        }
        return out
    }

    /// The layers from `start` on as the one layer of the file they were read from. Nil when they can't be saved as one:
    /// something it can't hold differs, one of them is gone, or another layer names one.
    private static func together(_ g: GroupModel, at start: Int, on platforms: [Platform], written: Set<UUID>, linked: Set<UUID>) -> Saved? {
        let first = g.layers[start]
        guard let icon = first.icon, let images = LayerImages(icon.object), start + images.files.count <= g.layers.count else { return nil }
        let members = Array(g.layers[start ..< start + images.files.count])
        let whole = IconFile.layer(images.object, assets: URL(fileURLWithPath: "/"), plain: true)
        for (i, l) in members.enumerated() {
            guard l.icon == icon, l.kind == .image, !l.path.isEmpty, !l.rotates, l.mirror == first.mirror, !written.contains(l.id) else { return nil }
            guard i > 0 else { continue }
            guard !linked.contains(l.id), l.link == nil, [whole.name, first.name].contains(where: { images.name(i, of: $0) == l.name }) else { return nil }
            for k in LayerModel.styleKeys where k.key != "hidden" {
                guard l.baseValue(k.key) == first.baseValue(k.key), l.overrides(k.key) == first.overrides(k.key) else { return nil }
            }
        }
        // Each shown only where its image is.
        var visible: [Bool] = []
        for (place, image) in zip(places, images.shown) {
            for (i, l) in members.enumerated() where i != image { guard !l.isVisible(place) else { return nil } }
            visible.append(image.map { members[$0].isVisible(place) } ?? whole.isVisible(place))
        }
        let filled = !images.gaps(on: platforms, visible: zip(places, visible).map { g.showing($0.chain).visible && $1 }).isEmpty
        if filled { visible = zip(visible, images.shown).map { $0 && $1 != nil } }
        var layer = first
        if visible == places.map({ whole.isVisible($0) }) { layer.setVisible(as: whole) } else { layer.setVisible(visible) }
        return Saved(layer: layer, together: Together(images: images, members: members, filled: filled))
    }
}

extension LayerImages.Together {
    /// Writes the members' images into `o` (`copy` puts a file into the icon and returns its name there) and returns
    /// the first's name. An image that nothing shows is kept, or left out when its file is gone.
    func put(into o: inout [String: Any], copy: (String) throws -> String) rethrows -> String {
        let names = try members.map { try copy($0.path) }
        let unshown = IconFile.imageNames(images.object).filter { !images.files.contains($0) }
        guard names != images.files || !unshown.isEmpty || filled else { return names[0] }
        var renamed = Dictionary(uniqueKeysWithValues: zip(images.files, names)), gone = Set<String>()
        let folders = members.map { URL(fileURLWithPath: $0.path).deletingLastPathComponent() }.filter { $0.lastPathComponent == "Assets" }
        for file in unshown {
            let path = folders.lazy.map { $0.appendingPathComponent(file).path }.first { FileManager.default.fileExists(atPath: $0) }
            if let path { renamed[file] = try copy(path) } else { gone.insert(file) }
        }
        var entries = (o["image-name-specializations"] as? [[String: Any]] ?? []).compactMap { e -> [String: Any]? in
            guard let file = e["value"] as? String, !file.isEmpty else { return filled ? nil : e }
            if gone.contains(file) { return nil }
            return e.merging(["value": renamed[file] ?? file]) { $1 }
        }
        if filled, !entries.contains(where: { $0["appearance"] == nil && $0["idiom"] == nil }) { entries.insert(["value": names[0]], at: 0) }
        o["image-name-specializations"] = entries
        return names[0]
    }
}

extension LayerModel {
    /// Whether it is shown at a place.
    func isVisible(_ place: LayerImages.Place) -> Bool { showing(place.chain).visible }

    fileprivate func overrides(_ key: String) -> [String: StyleValue] {
        (variants?.specialized ?? [:]).compactMapValues { $0[key] }
    }

    /// Shown where `on` says, per place of `LayerImages.places`.
    fileprivate mutating func setVisible(_ on: [Bool]) {
        let (base, own) = IconFile.visibility(on)
        setVisible(base, own.mapValues { .bool($0) })
    }

    /// Shown where `o` is, by the same values.
    fileprivate mutating func setVisible(as o: LayerModel) {
        guard case .bool(let base)? = o.baseValue("hidden") else { return }
        setVisible(base, o.overrides("hidden"))
    }

    private mutating func setVisible(_ base: Bool, _ own: [String: StyleValue]) {
        var v = variants ?? StyleVariants(base: styleValues())
        v.base["hidden"] = .bool(base)
        for k in Array(v.specialized.keys) {
            v.specialized[k]?["hidden"] = nil
            if v.specialized[k]?.isEmpty == true { v.specialized[k] = nil }
        }
        for (k, value) in own { v.specialized[k, default: [:]]["hidden"] = value }
        variants = v.specialized.isEmpty ? nil : v
        visible = base
    }
}

extension IconFile {
    /// "hidden-specializations" that show a layer where `on` says, per place of `LayerImages.places`.
    static func hiddenJSON(shownWhere on: [Bool]) -> [[String: Any]] {
        let (base, own) = visibility(on)
        return [["value": !base]] + StyleVariants.order.compactMap { v in own[v].map { entry(v, !$0) } }
    }

    /// The base and the fewest values of their own that give `on` at `LayerImages.places`: an appearance's, else a
    /// platform's, else both.
    static func visibility(_ on: [Bool]) -> (base: Bool, own: [String: Bool]) {
        let places = LayerImages.places, per = 3   // appearances a platform
        let base = on[0]
        var own: [String: Bool] = [:]
        for p in stride(from: 0, to: places.count, by: per) {
            let now = (p ..< p + per).map { i in places[i].keys.lazy.compactMap { own[$0] }.first ?? base }
            let wanted = Array(on[p ..< p + per])
            guard now != wanted else { continue }
            if p == 0 {
                for i in 1..<per where wanted[i] != base { own[places[i].keys.last!] = wanted[i] }
            } else if Set(wanted).count == 1 {
                own[places[p].keys[1]] = wanted[0]
            } else {
                for i in 0..<per where now[i] != wanted[i] { own[places[p + i].keys[0]] = wanted[i] }
            }
        }
        return (base, own)
    }
}
