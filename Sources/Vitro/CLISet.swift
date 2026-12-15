import Foundation

/// `vitro set`: the inspector's values from the command line, named and written as icon.json has them. Every edit goes
/// through the model (Variants.swift) and `IconFile.write`, which rewrites only what changed.
extension CLI {
    enum Target: Equatable {
        case icon, group(Int), layer(Int, Int)

        func keys(_ doc: SceneDocument) -> [String] {
            switch self {
            case .icon: ["fill", "platforms", "squares", "mirror-assets", "svg-display-p3", "bake-effects"]
            case .group: ["name", "opacity", "blend-mode", "lighting", "specular", "blur-material", "refractivity", "translucency", "shadow", "hidden", "position", "scale", "dispersion", "translucency-fade", "crossings"]
            case .layer(let g, let l): contentKeys(doc.groups[g].layers[l]) + ["name", "opacity", "blend-mode", "fill", "glass", "hidden", "position", "scale", "follows"]
            }
        }

        func title(_ doc: SceneDocument) -> String {
            switch self {
            case .icon: "icon"
            case .group(let g): "“\(doc.groups[g].name)”"
            case .layer(let g, let l): "“\(doc.groups[g].name)” ▸ “\(doc.groups[g].layers[l].name)”"
            }
        }
    }

    /// Values that are not per appearance.
    private static let plainKeys = Set(["name", "platforms", "squares", "mirror-assets", "svg-display-p3", "bake-effects",
                                                  "dispersion", "translucency-fade", "crossings", "follows"]).union(allContentKeys)
    /// A group's effects only Vitro draws.
    private static let effectKeys: Set<String> = ["dispersion", "translucency-fade", "crossings"]
    /// The model's key for one of `Target.keys`: Layout holds position and scale together.
    private static func styleKey(_ key: String) -> String { key == "scale" ? "position" : key }

    static func set(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        let target = try target(o, in: doc)
        let edits = try keyValues(o.positional.dropFirst())
        let unset = o.values("unset")
        if o.flag("list") {
            guard edits.isEmpty, unset.isEmpty else { throw Failure.usage("--list only shows the values; leave out KEY=VALUE and --unset") }
            guard !o.flag("dry-run"), !o.flag("in-place"), !o.flag("force"), o.value("output") == nil, o.value("appearance") == nil, o.value("platform") == nil else {
                throw Failure.usage("--list takes only --group and --layer")
            }
            list(doc, target, r)
            return
        }
        guard !edits.isEmpty || !unset.isEmpty else { throw Failure.usage("set what? KEY=VALUE, with KEY one of: \(target.keys(doc).joined(separator: ", ")) (or --list)") }
        let seen = try checkKeys(edits.map(\.key) + unset, edits, target, doc, unset: unset)
        if unset.map(styleKey).contains("position"), seen.contains("scale") { throw Failure.usage("position and scale share one value: set them or unset them") }

        let variant = try variant(o, doc, removing: edits.isEmpty)
        if variant.isEmpty, !unset.isEmpty { throw Failure.usage("--unset drops one appearance's own value: add --appearance dark or mono, or --platform") }
        if !variant.isEmpty, let k = (edits.map(\.key) + unset).first(where: plainKeys.contains) { throw Failure.usage("“\(k)” is the same in every appearance: leave out --appearance and --platform") }
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: " Edited", force: o.flag("force"))

        // Everything is applied to the model first; a wrong value ends here, before any file is touched.
        let title = target.title(doc)
        let (changes, notes) = try edit(&doc, target, edits, unset: unset, variant)

        let place = variant.isEmpty ? "" : " (\(StyleVariants.title(variant)))"
        for c in changes { r.say("\(title) \(c.key)\(place): \(c.before) → \(c.after)") }
        for n in notes { r.say("note: " + n) }
        r.json["target"] = title
        r.json["variant"] = variant.isEmpty ? NSNull() : variant
        r.json["changes"] = changes.map { ["key": $0.key, "before": $0.before, "after": $0.after] }
        r.json["notes"] = notes
        r.json["path"] = NSNull()
        guard !changes.isEmpty else { r.say("nothing to change: the values are already set"); return }
        if o.flag("dry-run") { r.say("dry run: nothing written"); return }

        try writeEdited(doc, out, inPlace: inPlace, force: o.flag("force"), r)
    }

    static func keyValues(_ args: some Sequence<String>) throws -> [(key: String, value: String)] {
        try args.map { s in
            guard let eq = s.firstIndex(of: "="), eq != s.startIndex else { throw Failure.usage("“\(s)”: values are given as KEY=VALUE (vitro help set)") }
            return (String(s[..<eq]), String(s[s.index(after: eq)...]))
        }
    }

    /// Whether the target has every key, each given once. A layer's keys are those of the shape and edge it gets.
    @discardableResult
    static func checkKeys(_ keys: [String], _ edits: [(key: String, value: String)], _ target: Target, _ doc: SceneDocument, unset: [String] = []) throws -> Set<String> {
        var probe = doc
        for (key, value) in edits where ["shape", "edge"].contains(key) && target.keys(doc).contains(key) { _ = try setPlain(key, value, &probe, target) }
        let known = target.keys(probe)
        for k in keys {
            guard known.contains(k) else { throw Failure.usage("\(noun(target, probe)) has no “\(k)”; it has: \(known.joined(separator: ", "))") }
        }
        var seen = Set<String>()
        if let twice = (edits.map(\.key) + Set(unset.map(styleKey))).first(where: { !seen.insert($0).inserted }) { throw Failure.usage("“\(twice)” is given twice") }
        return seen
    }

    /// Applies checked values to the model. A wrong one throws, and `doc` is then not to be written.
    static func edit(_ doc: inout SceneDocument, _ target: Target, _ edits: [(key: String, value: String)], unset: [String], _ variant: String) throws -> (changes: [Change], notes: [String]) {
        var changes: [Change] = [], notes: [String] = []
        if case .layer(let g, let l) = target, doc.groups[g].layers[l].followsOthers, !edits.contains(where: { $0.key == "follows" }),
           (edits.map(\.key) + unset).contains(where: { styleKey($0) == "position" }) {
            let m = doc.groups[g].layers[l]
            throw Failure(message: "“\(m.name)” follows the icon's edge or other layers: it can't be placed by hand" + (m.kind == .vector ? " (follows=off first)" : ""))
        }
        // What decides about the others first: the shape before its size, the font before its weight.
        var order = target.keys(doc)
        if edits.contains(where: { ["shape", "edge"].contains($0.key) }) { order = ["shape", "edge", "sides", "points", "inner", "exponent"] }
        func rank(_ key: String) -> Int { key == "size" ? .max : order.firstIndex(of: key) ?? order.count }
        for (key, value) in edits.filter({ plainKeys.contains($0.key) }).sorted(by: { rank($0.key) < rank($1.key) }) {
            if let c = try setPlain(key, value, &doc, target) { changes.append(c) }
        }
        let styled = edits.filter { !plainKeys.contains($0.key) }
        let whole = doc   // (image fills name other layers)
        switch target {
        case .icon: try apply(styled, unset: unset, variant, to: &doc, root: doc.icon, target, whole, &changes, &notes)
        case .group(let g): try apply(styled, unset: unset, variant, to: &doc.groups[g], root: doc.groups[g].icon, target, whole, &changes, &notes)
        case .layer(let g, let l): try apply(styled, unset: unset, variant, to: &doc.groups[g].layers[l], root: doc.groups[g].layers[l].icon, target, whole, &changes, &notes)
        }
        doc.showCurrent()
        // Rings, edge highlights and intersections follow what they lie on, as after an edit in Vitro.
        if changes.contains(where: { styleKey($0.key) == "position" || allContentKeys.contains($0.key) }) { doc.settleFollowers() }
        notes += vitroNotes(Set(changes.map(\.key)), doc, target, variant)
        return (changes, notes)
    }

    /// Writes an edited icon. One saved with Vitro's effects baked in gets them anew, as in Vitro (writing leaves the old
    /// pictures out).
    static func writeEdited(_ doc: SceneDocument, _ out: URL, inPlace: Bool, force: Bool, _ r: Report) throws {
        let baked = try writeIcon(doc, out, inPlace: inPlace, force: force, r)
        r.json["path"] = out.path
        if let p = baked?.problem {
            r.say("Vitro's effects not baked: " + p)
            r.json["bakeProblem"] = p
            r.code = 1
        }
        r.say(out.path)
    }

    struct Change { var key: String, before: String, after: String }

    private static func noun(_ t: Target, _ doc: SceneDocument) -> String {
        switch t {
        case .icon: return "the icon itself"
        case .group: return "a group"
        case .layer(let g, let l):
            let m = doc.groups[g].layers[l]
            return m.kind == .shape ? "\("aeiou".contains(m.shapeKind.rawValue.first!) ? "an" : "a") \(m.shapeKind.rawValue)" : "\(m.kind == .image ? "an" : "a") \(m.kind.rawValue) layer"
        }
    }

    // MARK: Which object, which appearance

    /// --group and --layer: a name, a number counted from the top, or “Group/Layer”.
    private static func target(_ o: Options, in doc: SceneDocument) throws -> Target {
        guard o.values("group").count < 2, o.values("layer").count < 2 else { throw Failure.usage("one --group and one --layer at a time") }
        return try locate(group: o.value("group"), layer: o.value("layer"), in: doc)
    }

    /// The index in `names` (bottom to top) of a name or a number from the top.
    static func find(_ value: String, _ names: [String], _ what: String) throws -> Int {
        let hits = names.indices.filter { names[$0] == value }
        let numbered = names.enumerated().map { "\(names.count - 1 - $0.offset) “\($0.element)”" }.reversed().joined(separator: ", ")
        if hits.count > 1 { throw Failure.usage("more than one \(what) is named “\(value)”: use its number (\(numbered))") }
        if let i = hits.first { return i }
        if let n = Int(value), names.indices.contains(n) { return names.count - 1 - n }
        throw Failure(message: "no \(what) “\(value)”" + (names.isEmpty ? "" : "; there are: \(numbered)"))
    }

    static func locate(group: String?, layer: String?, in doc: SceneDocument) throws -> Target {
        let groupNames = doc.groups.map(\.name)
        let group = try group.map { try find($0, groupNames, "group") }
        guard let layer else { return group.map { .group($0) } ?? .icon }
        if let g = group { return .layer(g, try find(layer, doc.groups[g].layers.map(\.name), "layer")) }
        var hits: [(Int, Int)] = []
        for g in doc.groups.indices { for l in doc.groups[g].layers.indices where doc.groups[g].layers[l].name == layer { hits.append((g, l)) } }
        if hits.count == 1 { return .layer(hits[0].0, hits[0].1) }
        if hits.count > 1 {
            throw Failure.usage("more than one layer is named “\(layer)”: add --group ("
                                + hits.reversed().map { "\(doc.groups.count - 1 - $0.0) “\(groupNames[$0.0])”" }.joined(separator: ", ") + ")")
        }
        for slash in layer.indices where layer[slash] == "/" {
            let name = String(layer[..<slash]), rest = String(layer[layer.index(after: slash)...])
            guard let g = try? find(name, groupNames, "group") else { continue }
            return .layer(g, try find(rest, doc.groups[g].layers.map(\.name), "layer"))
        }
        if Int(layer) != nil, doc.groups.count == 1 { return .layer(0, try find(layer, doc.groups[0].layers.map(\.name), "layer")) }
        let all = doc.groups.reversed().flatMap { g in g.layers.reversed().map { "“\(g.name)/\($0.name)”" } }
        throw Failure(message: "no layer “\(layer)”" + (Int(layer) != nil ? " (a layer's number needs --group)" : "") + (all.isEmpty ? "" : "; there are: \(all.joined(separator: ", "))"))
    }

    /// The specialization --appearance and --platform name; "" is the base, which Default shows (Icon Composer writes no
    /// "light" values either). Where iOS and macOS share one design, ios and macos only remove values left from a Unique
    /// design (as Remove Variation on their rows in the inspector; see `Styled.unsharedValues`).
    private static func variant(_ o: Options, _ doc: SceneDocument, removing: Bool) throws -> String {
        var parts: [String] = []
        if let p = o.value("platform") {
            var here = try platform(p, of: doc)
            if here == .square, removing, IconFile.squares(of: doc) == .shared,
               let own = ["ios": Platform.iOS, "ipados": .iOS, "macos": .macOS][p.lowercased()] { here = own }
            guard here != .square else { throw Failure.usage("the icon has one design for iOS and macOS: --platform watchos sets the watch's own value, --platform ios or macos theirs with squares=unique (--unset also removes them while shared); leave it out for every platform") }
            parts.append(here.idiom)
        }
        switch o.value("appearance")?.lowercased() {
        case nil, "default", "light", "all": break
        case "dark": parts.append("dark")
        case "mono", "tinted", "clear": parts.append("tinted")
        case let a?: throw Failure.usage("--appearance is default, dark or mono (Clear and Tinted share Mono's values), not “\(a)”")
        }
        return parts.joined(separator: "/")
    }

    // MARK: Editing

    private static func apply<M: Styled>(_ edits: [(key: String, value: String)], unset: [String], _ variant: String, to m: inout M, root: IconJSON?,
                                         _ target: Target, _ doc: SceneDocument, _ changes: inout [Change], _ notes: inout [String]) throws {
        /// What the variant shows: its own value, else the platform's, the appearance's, the base.
        func current(_ key: String) -> StyleValue? {
            for v in VariantChain.keys(of: variant) { if let own = m.variants?.specialized[v]?[key] { return own } }
            return m.baseValue(key)
        }
        for (key, raw) in edits {
            let k = styleKey(key)
            guard let before = current(k) else { continue }
            let after = try parse(key, raw, before, target, doc)
            let own = variant.isEmpty || m.variants?.specialized[variant]?[k] != nil
            let was = text(key, before, target, doc), now = text(key, after, target, doc)
            guard (after != before && now != was) || !own else { continue }   // (a listed value is rounded)
            changes.append(Change(key: key, before: was, after: now))
            if variant.isEmpty {
                if m.variants != nil { m.variants!.base[k] = after } else { M.styleKey(k)!.set(&m, after) }
            } else {
                var v = m.variants ?? StyleVariants(base: m.styleValues())
                v.specialized[variant, default: [:]][k] = after
                m.variants = v
            }
            if variant.isEmpty {
                let own = (m.variants?.overrides(k) ?? []).map { StyleVariants.title($0.variant) } + IconFile.otherVariants(root?.object ?? [:], k)
                let note = "\(own.joined(separator: ", ")) \(own.count == 1 ? "keeps its" : "keep their") own \(k)"
                if !own.isEmpty, !notes.contains(note) { notes.append(note) }
            }
        }
        for key in Array(Set(unset.map(styleKey))).sorted() {
            guard let before = m.variants?.specialized[variant]?[key] else {
                notes.append("\(StyleVariants.title(variant)) has no own \(key)")
                continue
            }
            m.variants!.specialized[variant]![key] = nil
            if m.variants!.specialized[variant]!.isEmpty { m.variants!.specialized[variant] = nil }
            let after = current(key)!
            changes.append(Change(key: key, before: text(key, before, target, doc), after: text(key, after, target, doc) + " (not its own)"))
        }
        // No own values left: the fields are the base again.
        if let v = m.variants, v.specialized.isEmpty {
            m.variants = nil
            for k in M.styleKeys { if let b = v.base[k.key] { k.set(&m, b) } }
        }
    }

    /// Returns nil when the value is already set.
    private static func setPlain(_ key: String, _ value: String, _ doc: inout SceneDocument, _ target: Target) throws -> Change? {
        let before = plainText(key, doc, target)
        guard value != before else { return nil }
        switch key {
        case "name":
            guard !value.trimmingCharacters(in: .whitespaces).isEmpty else { throw Failure.usage("name= needs a name") }
            switch target {
            case .icon: break
            case .group(let g): doc.groups[g].name = value
            case .layer(let g, let l): doc.groups[g].layers[l].name = value
            }
        case "platforms":
            let p = try platforms(value, squares: nil, was: IconFile.squares(of: doc))
            if p.squares != IconFile.squares(of: doc) || p.watch != IconFile.platforms(of: doc).contains(.watch) {
                IconFile.setPlatforms(&doc, squares: p.squares, watch: p.watch)
            }
        case "squares":
            let p = try platforms(plainText("platforms", doc, target), squares: value, was: nil)
            if p.squares != IconFile.squares(of: doc) { IconFile.setPlatforms(&doc, squares: p.squares, watch: p.watch) }
        case "mirror-assets": doc.mirrorAssets = try onOff(key, value) ? true : nil
        case "bake-effects": doc.bakeEffects = try onOff(key, value) ? true : nil
        case "dispersion", "translucency-fade", "crossings":
            guard case .group(let g) = target else { break }
            let s = value.lowercased()
            if key == "dispersion" {
                doc.groups[g].dispersion = s == "off" ? 0 : try number(key, s, 0...1)
            } else if key == "translucency-fade" {
                doc.groups[g].fade = try fade(s)
            } else {
                switch s {
                case "off": doc.groups[g].crossings = .off
                case "merge": doc.groups[g].crossings = .merge
                case "overlap": doc.groups[g].crossings = .overlap
                default: throw Failure.usage("crossings is off, merge or overlap, not “\(value)”")
                }
            }
        case "follows":
            guard case .layer(let g, let l) = target else { break }
            guard value.lowercased() == "off" else { throw Failure.usage("follows only takes off: vitro highlight and vitro intersect make layers that follow others") }
            guard ![.ring, .grid].contains(doc.groups[g].layers[l].kind) else { throw Failure(message: "a \(doc.groups[g].layers[l].kind.rawValue) layer always follows the icon's edge") }
            doc.groups[g].layers[l].highlight = nil
            doc.groups[g].layers[l].intersection = nil
        default:
            if allContentKeys.contains(key) {
                guard case .layer(let g, let l) = target else { break }
                try setContent(key, value, &doc.groups[g].layers[l])
            } else {
                doc.svgDisplayP3 = try onOff(key, value) ? true : nil
            }
        }
        let after = plainText(key, doc, target)
        return after == before ? nil : Change(key: key, before: before, after: after)
    }

    private static func plainText(_ key: String, _ doc: SceneDocument, _ target: Target) -> String {
        let squares = IconFile.squares(of: doc)
        switch key {
        case "name":
            switch target {
            case .icon: return ""
            case .group(let g): return doc.groups[g].name
            case .layer(let g, let l): return doc.groups[g].layers[l].name
            }
        case "platforms":
            let s = squares == .iOS ? ["ios"] : squares == .macOS ? ["macos"] : squares == nil ? [] : ["ios", "macos"]
            return (s + (IconFile.platforms(of: doc).contains(.watch) ? ["watchos"] : [])).joined(separator: ",")
        case "squares": return squares == .unique ? "unique" : squares == .shared ? "shared" : "-"
        case "mirror-assets": return doc.mirrorAssets == true ? "on" : "off"
        case "bake-effects": return doc.bakeEffects == true ? "on" : "off"
        case "dispersion", "translucency-fade", "crossings":
            guard case .group(let g) = target else { return "" }
            let m = doc.groups[g]
            if key == "dispersion" { return num(m.dispersion) }
            if key == "translucency-fade" { return fadeText(m.fade) }
            return m.crossings == .overlapEdge ? "overlap:\(num(m.gap))" : m.crossings.title.lowercased()
        case "follows":
            guard case .layer(let g, let l) = target else { return "" }
            let m = doc.groups[g].layers[l]
            if m.kind == .ring || m.kind == .grid { return "the icon's edge" }
            let sources = m.intersection?.sources ?? m.highlight?.sources ?? []
            return sources.isEmpty ? "off" : sources.map { address($0, doc) }.joined(separator: m.intersection != nil ? " ∩ " : " + ")
        default:
            if case .layer(let g, let l) = target { return contentText(key, doc.groups[g].layers[l]) }
            return doc.svgDisplayP3 == true ? "on" : "off"
        }
    }

    // MARK: Values

    static func onOff(_ key: String, _ s: String) throws -> Bool {
        switch s.lowercased() {
        case "on", "true", "yes": return true
        case "off", "false", "no": return false
        default: throw Failure.usage("\(key) is on or off, not “\(s)”")
        }
    }

    static func number(_ key: String, _ s: String, _ range: ClosedRange<Double>) throws -> Double {
        let percent = s.hasSuffix("%")
        guard let n = Double(percent ? String(s.dropLast()) : s), n.isFinite else { throw Failure.usage("\(key) takes a number, not “\(s)”") }
        let v = percent ? n / 100 : n
        guard range.contains(v) else { throw Failure.usage("\(key) is \(num(range.lowerBound))…\(num(range.upperBound)), not \(s)") }
        return v
    }

    /// Up to five decimals, without trailing zeros.
    static func num(_ v: Double) -> String {
        let r = (v * 100_000).rounded() / 100_000
        return r == r.rounded() && abs(r) < 1e9 ? String(Int(r)) : String(r)
    }

    /// `raw` as a value of `key`; what it leaves out (a shadow's opacity…) stays as in `now`.
    private static func parse(_ key: String, _ raw: String, _ now: StyleValue, _ target: Target, _ doc: SceneDocument) throws -> StyleValue {
        let s = raw.lowercased(), unit = 0.0...1.0
        switch (key, now) {
        case ("opacity", _): return .number(try number(key, s, unit))
        case ("blend-mode", _):
            guard let b = IconFile.blend(s) else { throw Failure.usage("blend-mode is \(BlendMode.menuOrder.map(IconFile.blendName).joined(separator: ", ")), not “\(raw)”") }
            return .blend(b)
        case ("fill", _): return .fill(try fill(raw, root: target == .icon, in: doc, of: target))
        case ("hidden", _): return .bool(!(try onOff(key, s)))   // (the model keeps "visible")
        case ("glass", _): return .bool(try onOff(key, s))
        case ("lighting", _):
            guard ["individual", "combined"].contains(s) else { throw Failure.usage("lighting is individual or combined, not “\(raw)”") }
            return .bool(s == "individual")
        case ("specular", _):
            switch s {
            case "off", "false": return .specular(.off)
            case "on", "true", "automatic": return .specular(.automatic)
            case "inside": return .specular(.inside)
            case "outside": return .specular(.outside)
            default: throw Failure.usage("specular is on, off, inside or outside, not “\(raw)”")
            }
        case (_, .toggle(_, let amount)):
            if let on = try? onOff(key, s) { return .toggle(on, amount) }
            return .toggle(true, try number(key, s, unit))
        case (_, .refraction(_, let strength, let depth)):
            if let on = try? onOff(key, s) { return .refraction(on, strength, depth) }
            let p = s.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard p.count <= 2 else { throw Failure.usage("refractivity is on, off or STRENGTH[,DEPTH], not “\(raw)”") }
            return .refraction(true, try number(key, p[0], unit), p.count > 1 ? try number(key, p[1], unit) : depth)
        case (_, .shadow(_, let opacity)):
            let p = s.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            let kinds: [String: ShadowKind] = ["off": .off, "none": .off, "neutral": .neutral, "chromatic": .chromatic, "layer-color": .chromatic]
            guard p.count <= 2, let kind = kinds[p[0]], p.count == 1 || kind != .off else { throw Failure.usage("shadow is off, neutral[:OPACITY] or chromatic[:OPACITY], not “\(raw)”") }
            return .shadow(kind, p.count > 1 ? try number(key, p[1], unit) : opacity)
        case ("scale", .position(let x, let y, let was)):
            let v = try number(key, s, 0.01...20)
            // A group's offset is kept before its scale; icon.json's translation is after it, and stays.
            if case .group = target { return .position(x * was / v, y * was / v, v) }
            return .position(x, y, v)
        case ("position", .position(_, _, let scale)):
            let p = try s.split(separator: ",", omittingEmptySubsequences: false).map { try number(key, $0.trimmingCharacters(in: .whitespaces), -10000...10000) }
            guard p.count == 2 else { throw Failure.usage("position is X,Y in points from the center, y down, not “\(raw)”") }
            if case .group = target { return .position(p[0] / scale, p[1] / scale, scale) }
            return .position(p[0] + IconFile.canvas / 2, p[1] + IconFile.canvas / 2, scale)
        default: throw Failure.usage("can't set “\(key)”")
        }
    }

    /// A value as `parse` reads it.
    private static func text(_ key: String, _ v: StyleValue, _ target: Target, _ doc: SceneDocument) -> String {
        switch v {
        case .bool(let b): return key == "lighting" ? (b ? "individual" : "combined") : (key == "hidden" ? !b : b) ? "on" : "off"
        case .number(let n): return num(n)
        case .fill(let f): return fillText(f, root: target == .icon, doc)
        case .blend(let b): return IconFile.blendName(b)
        case .specular(let k): return k == .automatic ? "on" : k.title.lowercased()
        case .toggle(let on, let n): return on ? num(n) : "off"
        case .refraction(let on, let s, let d): return on ? "\(num(s)),\(num(d))" : "off"
        case .shadow(let k, let n): return k == .off ? "off" : "\(k.title.lowercased()):\(num(n))"
        case .position(let x, let y, let s):
            if key == "scale" { return num(s) }
            if case .group = target { return "\(num(x * s)),\(num(y * s))" }
            return "\(num(x - IconFile.canvas / 2)),\(num(y - IconFile.canvas / 2))"
        }
    }

    /// A fill: automatic, none, system-light, system-dark, a color, linear:TOP,BOTTOM or automatic-gradient:COLOR.
    /// Read through icon.json's own form, so it is exactly what a file with it would give.
    /// A layer's can also hold what only Vitro draws: more colors with positions, image:FILE and layer:GROUP/LAYER.
    static func fill(_ raw: String, root: Bool, in doc: SceneDocument? = nil, of target: Target? = nil) throws -> Fill {
        let s = raw.trimmingCharacters(in: .whitespaces), lower = s.lowercased()
        if lower.hasPrefix("image:") || lower.hasPrefix("layer:") {
            guard !root, let doc else { throw Failure.usage("an icon's background is a color or a gradient; for a picture behind the artwork, add it as a layer (vitro add)") }
            let name = String(s.dropFirst("image:".count))
            var f = Fill(kind: .image)
            if lower.hasPrefix("image:") {
                let file = file(name)
                guard isFile(name) else { throw Failure(message: "\(name): no such file") }
                guard let size = Rasterizer.naturalSize(path: file.path), size.width > 0, size.height > 0 else { throw Failure(message: "\(file.lastPathComponent): not a picture Vitro can read") }
                f.imagePath = file.path
            } else {
                guard case .layer(let g, let l) = try locate(group: nil, layer: name, in: doc) else { throw Failure.usage("fill=layer:GROUP/LAYER") }
                guard .layer(g, l) != target else { throw Failure.usage("a layer can't be filled with itself") }
                guard doc.groups[g].layers[l].highlight == nil else { throw Failure(message: "“\(doc.groups[g].layers[l].name)” is an edge highlight: it has no artwork to show") }
                f.imageLayer = doc.groups[g].layers[l].id
            }
            return f
        }
        let json: Any
        var more: [GradientStop]?
        if ["automatic", "none", "system-light", "system-dark"].contains(lower) {
            guard !(root && lower == "none") else { throw Failure.usage("an icon always has a background: automatic, system-light, system-dark, a color or a gradient") }
            json = lower
        } else if lower.hasPrefix("automatic-gradient:") {
            json = ["automatic-gradient": IconFile.colorString(try color(String(s.dropFirst("automatic-gradient:".count))))]
        } else if lower.hasPrefix("linear:") {
            let body = s.dropFirst("linear:".count).split(separator: "@", omittingEmptySubsequences: false)
            // Colors written with commas of their own (display-p3:1,0,0,1) are separated by a semicolon.
            let stops = try stops(body[0].split(separator: body[0].contains(";") ? ";" : ",").map(String.init), raw)
            guard body.count <= 2 else { throw Failure.usage("a gradient is linear:COLOR,COLOR (top, bottom), not “\(raw)”") }
            let several = stops.count > 2 || stops[0].location != 0 || stops[1].location != 1
            guard !(root && several) else { throw Failure.usage("a background's gradient has two colors, top and bottom") }
            if several { more = stops }
            let colors = [stops[0].color, stops[stops.count - 1].color]
            var o: [String: Any] = ["linear-gradient": colors.map(IconFile.colorString)]
            if body.count == 2 {
                guard !root else { throw Failure.usage("a background's gradient always runs top to bottom (leave out @…)") }
                let p = try body[1].split(separator: ",", omittingEmptySubsequences: false).map { try number("a gradient's @X0,Y0,X1,Y1", String($0), -10...10) }
                guard p.count == 4 else { throw Failure.usage("a gradient's direction is @X0,Y0,X1,Y1, each 0…1 across the layer") }
                o["orientation"] = ["start": ["x": p[0], "y": p[1]], "stop": ["x": p[2], "y": p[3]]]
            }
            json = o
        } else {
            json = ["solid": IconFile.colorString(try color(s))]
        }
        var f = root ? IconFile.background(["fill": json]) : IconFile.fill(json)
        if let more { f.setStops(more) }
        return f
    }

    /// `COLOR [POSITION]` each: a position is 0…1 or 40%, rising; colors without one lie evenly between their neighbors.
    private static func stops(_ parts: [String], _ raw: String) throws -> [GradientStop] {
        guard parts.count >= 2 else { throw Failure.usage("a gradient is linear:COLOR,COLOR (top, bottom), not “\(raw)”") }
        var colors: [RGBA] = [], at: [Double?] = []
        for p in parts {
            let words = p.split(separator: " ").map(String.init)
            guard (1...2).contains(words.count) else { throw Failure.usage("“\(p)”: a gradient's color is COLOR or COLOR POSITION, such as #FF0000 40%") }
            colors.append(try color(words[0]))
            at.append(words.count == 2 ? try number("a gradient color's position", words[1], 0...1) : nil)
        }
        if at[0] == nil { at[0] = 0 }
        if at[at.count - 1] == nil { at[at.count - 1] = 1 }
        var i = 0
        while i < at.count - 1 {
            var j = i + 1
            while at[j] == nil { j += 1 }
            for k in (i + 1)..<max(j, i + 1) { at[k] = at[i]! + (at[j]! - at[i]!) * Double(k - i) / Double(j - i) }
            guard at[j]! > at[i]! else { throw Failure.usage("a gradient's positions rise from the first color to the last, not “\(raw)”") }
            i = j
        }
        return zip(colors, at).map { GradientStop(color: $0, location: $1!) }
    }

    // MARK: What only Vitro draws

    private static let directions: [(String, TranslucencyDirection)] = [("top-to-bottom", .topToBottom), ("bottom-to-top", .bottomToTop), ("outside-in", .outsideIn),
                                                                        ("inside-out", .insideOut), ("uniform", .uniform), ("follow-light", .followLight)]
    private static let curves: [(String, FadeCurve.Preset)] = [("default", .default), ("linear", .linear), ("ease-in", .easeIn), ("ease-out", .easeOut), ("ease-in-out", .easeInOut)]

    /// `DIRECTION[:START,END[:CURVE]]`; what is left out is the default (0,1 and Icon Composer's own curve).
    private static func fade(_ s: String) throws -> TranslucencyFade {
        let p = s.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard p.count <= 3, let d = directions.first(where: { $0.0 == p[0] })?.1 else {
            throw Failure.usage("translucency-fade is \(directions.map(\.0).joined(separator: ", ")), then :START,END and :CURVE if wanted, not “\(s)”")
        }
        var f = TranslucencyFade()
        f.direction = d
        guard d.usesRange || p.count == 1 else { throw Failure.usage("a uniform translucency has no range or curve") }
        if p.count > 1 {
            let r = try p[1].split(separator: ",", omittingEmptySubsequences: false).map { try number("translucency-fade's range", String($0), 0...1) }
            guard r.count == 2, r[1] - r[0] >= TranslucencyFade.minimumSpan - 1e-9 else { throw Failure.usage("translucency-fade's range is START,END, at least \(num(TranslucencyFade.minimumSpan)) apart, not “\(p[1])”") }
            f.start = r[0]
            f.end = r[1]
        }
        if p.count > 2 {
            if let c = curves.first(where: { $0.0 == p[2] })?.1 {
                f.curve = c.curve
            } else {
                let c = p[2].split(separator: ",", omittingEmptySubsequences: false).compactMap { Double($0) }
                guard c.count == 4, c.allSatisfy((0...1).contains) else { throw Failure.usage("translucency-fade's curve is \(curves.map(\.0).joined(separator: ", ")) or X1,Y1,X2,Y2, each 0…1, not “\(p[2])”") }
                f.curve = FadeCurve(x1: c[0], y1: c[1], x2: c[2], y2: c[3])
            }
        }
        return f
    }

    private static func fadeText(_ f: TranslucencyFade) -> String {
        let d = directions.first { $0.1 == f.direction }!.0
        guard f.direction.usesRange, f.start != 0 || f.end != 1 || f.curve != nil else { return d }
        let curve = f.curve.map { c in curves.first { $0.1 == FadeCurve.preset(of: c) }?.0 ?? [c.x1, c.y1, c.x2, c.y2].map(num).joined(separator: ",") }
        return "\(d):\(num(f.start)),\(num(f.end))" + (curve.map { ":" + $0 } ?? "")
    }

    /// A layer as --layer takes it: Group/Layer, with numbers from the top where names repeat.
    static func address(_ id: UUID, _ doc: SceneDocument) -> String {
        guard let (g, l) = doc.indices(ofLayer: id) else { return "a removed layer" }
        func part(_ names: [String], _ i: Int) -> String { names.filter { $0 == names[i] }.count == 1 ? names[i] : String(names.count - 1 - i) }
        return part(doc.groups.map(\.name), g) + "/" + part(doc.groups[g].layers.map(\.name), l)
    }

    /// Why a change may not show, and where Icon Composer won't show it.
    private static func vitroNotes(_ changed: Set<String>, _ doc: SceneDocument, _ target: Target, _ variant: String) -> [String] {
        var out: [String] = []
        switch target {
        case .icon: break
        case .group(let gi):
            let g = doc.groups[gi], keys = changed.intersection(effectKeys)
            func on(_ key: String, _ test: (StyleValue) -> Bool) -> Bool { ([g.baseValue(key)] + (g.variants?.overrides(key).map { Optional($0.value) } ?? [])).contains { $0.map(test) ?? false } }
            if keys.contains("dispersion"), g.dispersion > 0 {
                if !on("refractivity", { if case .refraction(true, _, _) = $0 { true } else { false } }) { out.append("dispersion shows only with refraction (refractivity=0.5,0.5)") }
                else { out.append("dispersion isn't shown in Clear and Tinted, or in Design Generation 26") }
            }
            if keys.contains("translucency-fade"), g.fade != TranslucencyFade(), !on("translucency", { if case .toggle(true, _) = $0 { true } else { false } }) {
                out.append("the fade shows only with translucency on (translucency=0.5)")
            }
            let used = (keys.contains("dispersion") && g.dispersion > 0) || (keys.contains("translucency-fade") && g.fade != TranslucencyFade()) || (keys.contains("crossings") && g.crossings != .off)
            if used, doc.bakeEffects != true { out.append("Icon Composer and the system leave this out unless it is baked in (vitro bake, or vitro set … bake-effects=on)") }
        case .layer(let g, let l):
            let m = doc.groups[g].layers[l]
            let v = variant.isEmpty ? m.baseValue("fill") : m.variants?.specialized[variant]?["fill"]
            if changed.contains("fill"), case .fill(let f)? = v, f.needsArtwork { out.append("icon.json has no such fill: the layer is saved as a picture of it, and Vitro keeps the original to edit") }
        }
        return out
    }

    /// #RGB, #RRGGBB, #RRGGBBAA (sRGB), or icon.json's own form (display-p3:r,g,b,a…).
    private static func color(_ raw: String) throws -> RGBA {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if let c = IconFile.color(s.lowercased()) { return c }
        var hex = String(s.dropFirst())
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        if hex.count == 6 { hex += "ff" }
        guard s.hasPrefix("#"), hex.count == 8, hex.allSatisfy(\.isHexDigit), let n = UInt32(hex, radix: 16) else {
            throw Failure.usage("“\(raw)” is not a fill or color: #RRGGBB, #RRGGBBAA or display-p3:r,g,b,a (vitro help set)")
        }
        return RGBA(r: Double(n >> 24) / 255, g: Double(n >> 16 & 255) / 255, b: Double(n >> 8 & 255) / 255, a: Double(n & 255) / 255)
    }

    private static func fillText(_ f: Fill, root: Bool, _ doc: SceneDocument) -> String {
        func color(_ c: RGBA) -> String {
            let v = [c.r, c.g, c.b, c.a].map { $0 * 255 }
            guard v.allSatisfy({ $0 > -0.01 && $0 < 255.01 && abs($0 - $0.rounded()) < 0.01 }) else { return IconFile.colorString(c) }
            let hex = v.map { String(format: "%02X", Int($0.rounded())) }
            return "#" + hex.prefix(3).joined() + (hex[3] == "FF" ? "" : hex[3])
        }
        switch f.kind {
        case .automatic: return "automatic"
        case .none: return "none"
        case .systemLight: return root && f.isRootAutomatic ? "automatic" : "system-light"
        case .systemDark: return "system-dark"
        case .solid: return color(f.color)
        case .gradient where f.isMultiStop:
            let stops = f.allStops.map { "\(color($0.color)) \(num($0.location * 100))%" }
            return "linear:" + stops.joined(separator: stops.contains { $0.contains(",") } ? ";" : ",")
                + (f.axis.map { "@" + [$0.x0, $0.y0, $0.x1, $0.y1].map(num).joined(separator: ",") } ?? "")
        case .gradient where f.isAutomaticGradient: return "automatic-gradient:" + color(f.color2)
        case .gradient:
            let c = [color(f.color), color(f.color2)]
            return "linear:" + c.joined(separator: c.contains { $0.contains(",") } ? ";" : ",")
                + (f.axis.map { "@" + [$0.x0, $0.y0, $0.x1, $0.y1].map(num).joined(separator: ",") } ?? "")
        case .image: return f.imageLayer.map { "layer:" + address($0, doc) } ?? "image:" + f.imagePath
        case .video: return "a movie"
        }
    }

    // MARK: --list

    private static func list(_ doc: SceneDocument, _ target: Target, _ r: Report) {
        var all: [[String: Any]] = []
        func styled<M: Styled>(_ m: M, _ t: Target, _ key: String) -> (String, [(String, String)]) {
            let k = styleKey(key)
            return (m.baseValue(k).map { text(key, $0, t, doc) } ?? "", (m.variants?.overrides(k) ?? []).map { ($0.variant, text(key, $0.value, t, doc)) })
        }
        func show(_ t: Target, _ heading: String) {
            r.say(heading)
            var values: [String: Any] = [:]
            for key in t.keys(doc) where key != "name" && !(key == "follows" && plainText(key, doc, t) == "off") {
                let v: (String, [(String, String)])
                if plainKeys.contains(key) {
                    v = (plainText(key, doc, t), [])
                } else {
                    switch t {
                    case .icon: v = styled(doc, t, key)
                    case .group(let g): v = styled(doc.groups[g], t, key)
                    case .layer(let g, let l): v = styled(doc.groups[g].layers[l], t, key)
                    }
                }
                r.say("    \(key)=\(v.0)" + v.1.map { "  (\(StyleVariants.title($0.0)): \($0.1))" }.joined())
                values[key] = ["value": v.0, "variants": Dictionary(uniqueKeysWithValues: v.1)] as [String: Any]
            }
            var o: [String: Any] = ["values": values]
            switch t {
            case .icon: o["target"] = "icon"
            case .group(let g): o["target"] = "group"; o["group"] = doc.groups.count - 1 - g; o["name"] = doc.groups[g].name
            case .layer(let g, let l):
                o["target"] = "layer"; o["group"] = doc.groups.count - 1 - g
                o["layer"] = doc.groups[g].layers.count - 1 - l; o["name"] = doc.groups[g].layers[l].name
            }
            all.append(o)
        }
        func layer(_ g: Int, _ l: Int) { show(.layer(g, l), "layer \(doc.groups[g].layers.count - 1 - l) \(Target.layer(g, l).title(doc))") }
        func group(_ g: Int) {
            show(.group(g), "group \(doc.groups.count - 1 - g) \(Target.group(g).title(doc))")
            for l in doc.groups[g].layers.indices.reversed() { layer(g, l) }
        }
        switch target {
        case .icon:
            show(.icon, "icon")
            for g in doc.groups.indices.reversed() { group(g) }
        case .group(let g): group(g)
        case .layer(let g, let l): layer(g, l)
        }
        r.json["objects"] = all
    }
}
