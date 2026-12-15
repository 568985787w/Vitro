import Foundation

// Values that differ per appearance, as in Icon Composer ("<key>-specializations" in icon.json).
//
// A group's, layer's or the root's own fields always hold what the canvas shows, so drawing, dragging and every
// inspector row work on plain values. Next to them, `variants` keeps the base value of every property that can
// differ and the values that override it, keyed by appearance ("light" = Default, "dark", "tinted" = Mono, which
// Clear and Tinted share), platform ("square" = iOS and macOS, either alone where an icon has a design for each,
// "watchOS"), or both ("watchOS/dark"). It is nil while nothing is overridden: then the fields are the base values.
//
// What the canvas shows picks its values through a `VariantChain`, most specific first (measured with ictool:
// platform + appearance, then platform, then appearance, then the base; iOS and macOS go on to what they share before
// the appearance; an Automatic fill in Dark or Mono goes on to what Default shows, see `drawnVariant`). Store routes
// each change of a field (see `routeEdits`): to the value the property is shown from, or, when the inspector section's
// scope is the shown appearance (or platform), to that one's own (see `VariantChain.target`).

/// The value of one property that can differ per appearance, in the model's terms.
enum StyleValue: Codable, Hashable {
    case bool(Bool)
    case number(Double)
    case fill(Fill)
    case blend(BlendMode)
    case specular(SpecularKind)
    case toggle(Bool, Double)               // blur, translucency: on/off and amount
    case refraction(Bool, Double, Double)   // on, strength, depth
    case shadow(ShadowKind, Double)
    case position(Double, Double, Double)   // x, y, scale

    /// The same value, its numbers read from the file or from the text kept of it (`IconJSON`), which may differ in the
    /// last bit.
    func isSame(as o: StyleValue) -> Bool {
        func near(_ pairs: (Double, Double)...) -> Bool { pairs.allSatisfy { abs($0 - $1) <= 1e-12 * max(1, abs($0), abs($1)) } }
        return switch (self, o) {
        case let (.number(a), .number(b)): near((a, b))
        case let (.toggle(on, a), .toggle(other, b)): on == other && near((a, b))
        case let (.refraction(on, a, c), .refraction(other, b, d)): on == other && near((a, b), (c, d))
        case let (.shadow(kind, a), .shadow(other, b)): kind == other && near((a, b))
        case let (.position(a, c, e), .position(b, d, f)): near((a, b), (c, d), (e, f))
        default: self == o
        }
    }

    /// Short text for the inspector's variant rows; a position as counted from `origin`.
    func summary(_ key: String, from origin: CGPoint = .zero) -> String {
        func percent(_ v: Double) -> String { "\(Int((v * 100).rounded())) %" }
        switch self {
        case .bool(let b):
            switch key {
            case "hidden": return b ? "Shown" : "Hidden"
            case "lighting": return b ? "Individual" : "Combined"
            default: return b ? "On" : "Off"
            }
        case .number(let v): return percent(v)
        case .fill(let f): return f.title
        case .blend(let b): return b.title
        case .specular(let s): return s.title
        case .toggle(let on, let v): return on ? percent(v) : "Off"
        case .refraction(let on, let s, let d): return on ? "\(percent(s)), depth \(percent(d))" : "Off"
        case .shadow(let k, let v): return k == .off ? "Off" : "\(k.title) \(percent(v))"
        case .position(let x, let y, let s): return "\(Int((x - origin.x).rounded())), \(Int((y - origin.y).rounded())) · \(percent(s))"
        }
    }
}

/// The inspector sections, each with its own scope menu.
enum StyleSection: String, CaseIterable { case color = "Color", glass = "Liquid Glass", composition = "Composition" }

/// What edits in a section change: the shown appearance only, the shown platform only (iOS or macOS, where an icon has a
/// design for each), or every appearance without its own value.
enum StyleScope: Hashable {
    case all, current, platform
    /// Icon Composer starts its sections on All, and keeps the Color section's choice between launches (its
    /// "appearance-focused" default); so does Vitro ("colorScopeFocused").
    static func initial(_ section: StyleSection) -> StyleScope {
        section == .color && UserDefaults.standard.bool(forKey: "colorScopeFocused") ? .current : .all
    }
}

/// Which of a property's rows the inspector enables, as Icon Composer's (measured 2026-11-28 on its accessibility tree,
/// Maps.icon's layer with Mono opacity and blend mode): with the section's scope on All, the property's own row holds
/// the base value and the appearances' rows follow; only the row whose value the canvas shows is enabled (Default and
/// Dark: the property's row; Mono: the Mono row), the others are dimmed. With the scope on the shown appearance the
/// property's row shows and edits what the canvas shows, and no appearance rows are listed.
struct VariantPresentation: Equatable {
    var chain: VariantChain
    var scopes: [StyleSection: StyleScope]

    func listsVariants(_ section: StyleSection) -> Bool { (scopes[section] ?? .initial(section)) == .all }

    /// The variant the canvas shows `key` from, while the property's rows are listed (nil: the base, or not listed).
    func inEffect<M: Styled>(_ m: M, _ key: String) -> String? {
        guard let k = M.styleKey(key), listsVariants(k.section) else { return nil }
        return m.source(key, chain)
    }

    /// `m` as the inspector's property rows show it: the base value of every property shown from an appearance's own
    /// value (also one that isn't the shown appearance's: Dark draws Default's own fill where it has none, see
    /// `Styled.drawnVariant`).
    func presented<M: Styled>(_ m: M) -> M {
        guard m.variants != nil else { return m }
        var p = m
        for k in M.styleKeys where listsVariants(k.section) && (m.source(k.key, chain) ?? m.drawnVariant(k.key, chain)) != nil {
            if let base = m.baseValue(k.key) { k.set(&p, base) }
        }
        return p
    }
}

/// One property that can differ per appearance.
struct StyleKey<Model> {
    let key: String            // icon.json's key
    let title: String
    let section: StyleSection
    let get: (Model) -> StyleValue
    let set: (inout Model, StyleValue) -> Void
}

struct StyleVariants: Codable, Equatable {
    var base: [String: StyleValue] = [:]                       // every property's base value
    var specialized: [String: [String: StyleValue]] = [:]      // variant ("dark", "watchOS", "square/dark", …) → key → value

    static let appearances = ["light", "dark", "tinted"]
    static let idioms = ["square", "iOS", "macOS", "watchOS"]
    /// Every variant Vitro reads and writes, in the order they are listed and written.
    static let order = appearances + idioms.flatMap { i in [i] + appearances.map { "\(i)/\($0)" } }

    static func title(_ variant: String) -> String {
        let names = ["light": "Default", "dark": "Dark", "tinted": "Mono", "square": "iOS, macOS"]
        return variant.split(separator: "/").map { names[String($0)] ?? String($0) }.joined(separator: " ")
    }

    /// Appearances with their own value for `key`, in Icon Composer's order.
    func overrides(_ key: String) -> [(variant: String, value: StyleValue)] {
        Self.order.compactMap { v in specialized[v]?[key].map { (v, $0) } }
    }
}

protocol Styled {
    static var styleKeys: [StyleKey<Self>] { get }
    var variants: StyleVariants? { get set }
}

extension Styled {
    static func styleKey(_ key: String) -> StyleKey<Self>? { styleKeys.first { $0.key == key } }

    /// Every property's value as the fields hold it.
    func styleValues() -> [String: StyleValue] {
        Dictionary(uniqueKeysWithValues: Self.styleKeys.map { ($0.key, $0.get(self)) })
    }

    /// The base value of a property (what appearances without their own value show).
    func baseValue(_ key: String) -> StyleValue? {
        variants?.base[key] ?? Self.styleKey(key)?.get(self)
    }

    /// The variant a property's shown value comes from (nil: the base).
    func source(_ key: String, _ chain: VariantChain) -> String? { source(key, chain.keys) }

    private func source(_ key: String, _ keys: [String]) -> String? {
        keys.first { variants?.specialized[$0]?[key] != nil }
    }

    /// This object with its fields set to what `chain` shows.
    func showing(_ chain: VariantChain) -> Self {
        guard let v = variants else { return self }
        var m = self
        for k in Self.styleKeys {
            if let value = shown(k.key, chain) ?? v.base[k.key] { k.set(&m, value) }
        }
        return m
    }

    /// The variant's own value for `key` that the canvas draws (nil: the base).
    private func shown(_ key: String, _ chain: VariantChain) -> StyleValue? {
        drawnVariant(key, chain).flatMap { variants?.specialized[$0]?[key] }
    }

    /// The variant that value is from (nil: the base): the most specific one, except that an Automatic fill in Dark or
    /// Mono, the base's too, draws what Default shows on the same platform, whatever lies between (measured with ictool:
    /// base red, Dark "automatic" → red; base Automatic, Default's own red → red in Dark and Mono; base red, Dark green,
    /// the platform's Dark "automatic" → red). Automatic there as well, it is the artwork's own colours; so it is in
    /// Default itself (base red, Default's own "automatic" → the artwork). "None" is the artwork's colours anywhere.
    func drawnVariant(_ key: String, _ chain: VariantChain) -> String? {
        let first = source(key, chain.keys)
        let value = first.map { variants?.specialized[$0]?[key] } ?? variants?.base[key]
        guard chain.keys != chain.defaults, case .fill(let f)? = value, f.kind == .automatic else { return first }
        return source(key, chain.defaults)
    }

    /// Records where the fields changed since `old` (both showing `chain`) belong: see the top of this file.
    /// An object whose variants changed too was replaced as a whole (undo, paste, removing a variant) and is left alone.
    mutating func routeEdits(from old: Self, chain: VariantChain, scope: (StyleSection) -> StyleScope) {
        guard variants == old.variants else { return }
        for k in Self.styleKeys {
            let after = k.get(self)
            guard k.get(old) != after else { continue }
            if let target = chain.target(from: source(k.key, chain), scope(k.section)) {
                var v = variants ?? StyleVariants(base: old.styleValues())
                v.specialized[target, default: [:]][k.key] = after
                variants = v
            } else if variants != nil {
                variants!.base[k.key] = after
            }
        }
    }

    /// Drops `variant`'s own value for `key`; the fields then show what `chain` shows without it.
    mutating func removeVariant(_ key: String, _ variant: String, shown chain: VariantChain) {
        guard var v = variants, v.specialized[variant]?[key] != nil else { return }
        v.specialized[variant]?[key] = nil
        if v.specialized[variant]?.isEmpty == true { v.specialized[variant] = nil }
        variants = v
        self = showing(chain)
        if v.specialized.isEmpty { variants = nil }
    }
}

extension StyleVariants {
    /// iOS's or macOS's own value ("iOS", "macOS/dark", …), which only an icon with a design for each shows.
    static func isPlatformOnly(_ variant: String) -> Bool { variant.hasPrefix("iOS") || variant.hasPrefix("macOS") }
}

extension Styled {
    /// In an icon whose iOS and macOS share one design, the properties whose own iOS or macOS value (left from a Unique
    /// design) Xcode builds into the app in place of what the shared design shows, with the platforms where it does:
    /// Icon Composer and ictool ignore those values there, actool doesn't (measured, Xcode 27.2 and 27.3). A value
    /// equal to the shared one changes nothing and isn't listed.
    func unsharedValues() -> [(key: String, platforms: [Platform])] {
        guard let v = variants, v.specialized.keys.contains(where: StyleVariants.isPlatformOnly) else { return [] }
        let looks = { (p: Platform) in [Appearance.default, .dark, .tinted].map { a in showing(VariantChain(platform: p, appearance: a)) } }
        let shared = looks(.square), own = [Platform.iOS, .macOS].map { p in (platform: p, looks: looks(p)) }
        return Self.styleKeys.compactMap { k in
            let platforms = own.filter { o in zip(o.looks, shared).contains { mine, theirs in k.get(mine) != k.get(theirs) } }.map(\.platform)
            return platforms.isEmpty ? nil : (k.key, platforms)
        }
    }

    /// `unsharedValues` of several objects (those selected), by property.
    static func unsharedValues(_ ms: [Self]) -> [String: [Platform]] {
        var out: [String: [Platform]] = [:]
        for u in ms.flatMap({ $0.unsharedValues() }) {
            out[u.key] = [Platform.iOS, .macOS].filter { p in out[u.key]?.contains(p) == true || u.platforms.contains(p) }
        }
        return out
    }
}

/// Which variants the canvas shows, most specific first, and where edits for "this appearance only" go.
struct VariantChain: Equatable {
    var keys: [String]
    /// The same for Default on this platform.
    var defaults: [String]
    var own: String
    /// The same for "this platform only": iOS or macOS, shown on its own.
    var ownPlatform: String?
    private var appearance: String

    /// Icon Composer's watchOS has no appearances (ictool renders every rendition as Default, light values included);
    /// Vitro still previews watch icons dark, clear and tinted, from the watch's and the appearance's own values.
    init(platform: Platform, appearance: Appearance) {
        let a = appearance.variant, i = platform.idiom
        keys = Self.keys(platform.idioms, a)
        defaults = Self.keys(platform.idioms, "light")
        let here = a == "light" ? i : "\(i)/\(a)"
        own = platform == .watch ? here : a
        ownPlatform = platform == .iOS || platform == .macOS ? here : nil
        self.appearance = a
    }

    private static func keys(_ idioms: [String], _ appearance: String) -> [String] {
        idioms.flatMap { ["\($0)/\(appearance)", $0] } + [appearance]
    }

    /// Where a variant's value comes from when it has none of its own, itself first ("iOS/dark": iOS's, then what iOS and
    /// macOS share, then Dark's).
    static func keys(of variant: String) -> [String] {
        let parts = variant.split(separator: "/").map(String.init)
        let appearance = parts.first(where: StyleVariants.appearances.contains)
        let idioms = Platform.allCases.first { $0.idiom == parts.first }?.idioms ?? []
        return idioms.flatMap { i in [appearance.map { "\(i)/\($0)" }, i].compactMap { $0 } } + [appearance].compactMap { $0 }
    }

    /// Where an edit in `scope` goes, for a property shown from `source` (nil: the base). Default's own scope edits the
    /// base, as Icon Composer's (its "Default" writes no "light" specialization: 12 among 60 000 in the .icon files at
    /// hand). The scope's own value doesn't show where a platform's counts before it: Default then edits the platform's,
    /// Dark and Mono add one for that platform in that appearance, so that Default keeps its own (Icon Composer's, measured).
    func target(from source: String?, _ scope: StyleScope) -> String? {
        let mine: String
        switch scope {
        case .all: return source
        case .current: mine = own
        case .platform: mine = ownPlatform ?? own
        }
        guard let source else { return mine == "light" ? nil : mine }
        let rank = { (v: String) in keys.firstIndex(of: v) ?? keys.count }
        guard rank(source) <= rank(mine) else { return mine }
        return appearance == "light" || source.hasSuffix(appearance) ? source : "\(source)/\(appearance)"
    }
}

// MARK: The properties

private func boolKey<M>(_ key: String, _ title: String, _ section: StyleSection, _ path: WritableKeyPath<M, Bool>) -> StyleKey<M> {
    StyleKey(key: key, title: title, section: section, get: { .bool($0[keyPath: path]) },
             set: { m, v in if case .bool(let b) = v { m[keyPath: path] = b } })
}

private func numberKey<M>(_ key: String, _ title: String, _ section: StyleSection, _ path: WritableKeyPath<M, Double>) -> StyleKey<M> {
    StyleKey(key: key, title: title, section: section, get: { .number($0[keyPath: path]) },
             set: { m, v in if case .number(let n) = v { m[keyPath: path] = n } })
}

private func blendKey<M>(_ path: WritableKeyPath<M, BlendMode>) -> StyleKey<M> {
    StyleKey(key: "blend-mode", title: "Blend Mode", section: .color, get: { .blend($0[keyPath: path]) },
             set: { m, v in if case .blend(let b) = v { m[keyPath: path] = b } })
}

private func fillKey<M>(_ path: WritableKeyPath<M, Fill>) -> StyleKey<M> {
    StyleKey(key: "fill", title: "Fill", section: .color, get: { .fill($0[keyPath: path]) },
             set: { m, v in if case .fill(let f) = v { m[keyPath: path] = f } })
}

private func toggleKey<M>(_ key: String, _ title: String, _ on: WritableKeyPath<M, Bool>, _ value: WritableKeyPath<M, Double>) -> StyleKey<M> {
    StyleKey(key: key, title: title, section: .glass, get: { .toggle($0[keyPath: on], $0[keyPath: value]) },
             set: { m, v in if case .toggle(let b, let n) = v { m[keyPath: on] = b; m[keyPath: value] = n } })
}

private func positionKey<M>(_ x: WritableKeyPath<M, Double>, _ y: WritableKeyPath<M, Double>, _ scale: WritableKeyPath<M, Double>) -> StyleKey<M> {
    StyleKey(key: "position", title: "Layout", section: .composition, get: { .position($0[keyPath: x], $0[keyPath: y], $0[keyPath: scale]) },
             set: { m, v in if case .position(let a, let b, let s) = v { m[keyPath: x] = a; m[keyPath: y] = b; m[keyPath: scale] = s } })
}

extension GroupModel: Styled {
    static let styleKeys: [StyleKey<GroupModel>] = [
        numberKey("opacity", "Opacity", .color, \.opacity),
        blendKey(\.blendMode),
        boolKey("lighting", "Mode", .glass, \.individualLighting),
        StyleKey(key: "specular", title: "Specular", section: .glass, get: { .specular($0.specular) },
                 set: { m, v in if case .specular(let s) = v { m.specular = s } }),
        toggleKey("blur-material", "Blur", \.blurOn, \.blur),
        StyleKey(key: "refractivity", title: "Refraction", section: .glass,
                 get: { .refraction($0.refractionOn, $0.refractionStrength, $0.refractionHeight) },
                 set: { m, v in if case .refraction(let on, let s, let d) = v { m.refractionOn = on; m.refractionStrength = s; m.refractionHeight = d } }),
        toggleKey("translucency", "Translucency", \.translucencyOn, \.translucency),
        StyleKey(key: "shadow", title: "Shadow", section: .glass, get: { .shadow($0.shadow, $0.shadowOpacity) },
                 set: { m, v in if case .shadow(let k, let o) = v { m.shadow = k; m.shadowOpacity = o } }),
        boolKey("hidden", "Visible", .composition, \.visible),
        positionKey(\.x, \.y, \.scale),
    ]
}

extension LayerModel: Styled {
    static let styleKeys: [StyleKey<LayerModel>] = [
        numberKey("opacity", "Opacity", .color, \.opacity),
        blendKey(\.blendMode),
        fillKey(\.fill),
        boolKey("glass", "Effects", .glass, \.glass),
        boolKey("hidden", "Visible", .composition, \.visible),
        positionKey(\.x, \.y, \.scale),
    ]
}

/// The document's own variants are the icon root's: its fill (the background).
extension SceneDocument: Styled {
    static let styleKeys: [StyleKey<SceneDocument>] = [fillKey(\.background)]

    /// What the canvas shows: the platform and the appearance.
    var chain: VariantChain { VariantChain(platform: platform, appearance: appearance) }

    /// Shows the current platform and appearance everywhere: the root, every group and every layer.
    mutating func showCurrent() {
        let v = chain
        if variants != nil { self = showing(v) }
        for gi in groups.indices {
            if groups[gi].variants != nil { groups[gi] = groups[gi].showing(v) }
            for li in groups[gi].layers.indices where groups[gi].layers[li].variants != nil {
                groups[gi].layers[li] = groups[gi].layers[li].showing(v)
            }
        }
    }

    /// Fields changed without going through Store (scripts, self-tests) recorded as edits with scope All, so that
    /// `variants` agrees with them. Writing a file starts with this.
    func settled() -> SceneDocument {
        let v = chain
        func settle<M: Styled>(_ m: inout M) {
            guard m.variants != nil else { return }
            let expected = m.showing(v)
            m.routeEdits(from: expected, chain: v) { _ in .all }
        }
        var d = self
        settle(&d)
        for gi in d.groups.indices {
            settle(&d.groups[gi])
            for li in d.groups[gi].layers.indices { settle(&d.groups[gi].layers[li]) }
        }
        return d
    }

    /// Routes every changed field since `old` (see the top of this file). Objects that are new are left as they are.
    mutating func routeEdits(from old: SceneDocument, scope: (StyleSection) -> StyleScope) {
        let v = chain
        var me = self
        me.routeEdits(from: old, chain: v, scope: scope)   // the root's fill (Styled's routing)
        var oldGroups: [UUID: GroupModel] = [:], oldLayers: [UUID: LayerModel] = [:]
        for g in old.groups {
            oldGroups[g.id] = g
            for l in g.layers { oldLayers[l.id] = l }
        }
        for gi in me.groups.indices {
            if let o = oldGroups[me.groups[gi].id] { me.groups[gi].routeEdits(from: o, chain: v, scope: scope) }
            for li in me.groups[gi].layers.indices {
                if let o = oldLayers[me.groups[gi].layers[li].id] { me.groups[gi].layers[li].routeEdits(from: o, chain: v, scope: scope) }
            }
        }
        self = me
    }
}

extension Appearance {
    /// The specialization this appearance shows: Clear and Tinted share Icon Composer's Mono ("tinted") values.
    var variant: String {
        switch self {
        case .default: "light"
        case .dark: "dark"
        case .clear, .clearDark, .tinted, .tintedDark: "tinted"
        }
    }
}

// MARK: Preview settings

extension SceneDocument {
    /// How the canvas shows the icon, not the icon: the platform, appearance and tint (Icon Composer's previews), right
    /// to left, the design generation (Icon Composer's View ▸ Effects: no undo step, no "Edited", not in icon.json;
    /// measured 2026-11-28), and Vitro's light and render steps (in neither format's icon). Changing them is not an
    /// edit and undo leaves them as they are; Vitro's own scene file still keeps them.
    mutating func takePreview(from o: SceneDocument) {
        appearance = o.appearance
        platformSetting = o.platformSetting
        tintSettings = o.tintSettings
        rightToLeft = o.rightToLeft
        generation = o.generation
        lightAngle = o.lightAngle
        lightIntensity = o.lightIntensity
        steps = o.steps
        refractionFrom27 = o.refractionFrom27
        showCurrent()
    }

    func samePreview(as o: SceneDocument) -> Bool {
        appearance == o.appearance && platformSetting == o.platformSetting && tintSettings == o.tintSettings
            && rightToLeft == o.rightToLeft && generation == o.generation && lightAngle == o.lightAngle
            && lightIntensity == o.lightIntensity && steps == o.steps && refractionFrom27 == o.refractionFrom27
    }
}
