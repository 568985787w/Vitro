import AppKit
import SwiftUI

// System Glass: a group drawn with the glass the system's own interface uses (SwiftUI's `.glassEffect`, AppKit's
// NSGlassEffectView), built from the same private Core Animation pieces the system builds, so every value is ours:
//
//   root
//    ├ CABackdropLayer "@0"   filter glassBackground (refraction, blur, face, bleed, shadows, key/fill highlight …)
//    │   └ CASDFLayer "@0"     CASDFOutputEffect; smoothness merges the elements
//    │       └ holder          one CASDFElementLayer per layer of the group: `bounds` (a rounded rectangle) or
//    │                         `contents` (a signed distance field drawn into an image)
//    ├ "@1" tint (with a tint) a white CASDFGradientEffect under a backdrop-aware vibrantColorMatrix (the tint's colour
//    │                         is that matrix, applied to what is behind), cut to the shape by a destIn CASDFFillEffect
//    ├ CASDFLayer "@4"        Siri's gradient over the glass (CASDFGradientContourEffect), when the values have one
//    ├ CASDFLayer "@5"        Monogram's darker edge (CASDFGradientEffect + vibrantColorMatrix), when they have one
//    ├ fringe "@3"            glassForeground (edge colour fringes), when they have it; the lens "@0" displacementMap is
//    │                         first of all, under the glass, when they have one (Control, Slider)
//    └ CASDFLayer "@2"        CASDFKeyFillHighlightEffect + vibrantColorMatrix, through a portal of the holder
//
// The window server samples whatever is behind the layers, so the glass bends and blurs the canvas's picture, colour or
// checkerboard live. Presets are read from the system at run time (`SystemGlassPresets`), never written in here.

/// One parameter's value: a number, a colour (extended sRGB), a size, or a colour matrix.
struct GlassValue: Codable, Equatable, Hashable {
    enum Kind: String, Codable { case number, color, size, matrix }
    var kind: Kind
    var v: [Double]

    static func number(_ x: Double) -> GlassValue { GlassValue(kind: .number, v: [x]) }
    /// Red, green, blue, alpha from 3 or 4 components (alpha 1 when missing).
    static func rgba(_ c: [Double]) -> [Double] { c.count >= 4 ? Array(c.prefix(4)) : Array((c + [0, 0, 0]).prefix(3)) + [1] }
    var number: Double { v.first ?? 0 }

    init(kind: Kind, v: [Double]) { self.kind = kind; self.v = v }

    // A number is stored as a plain number, the others as {"color": […]} and so on.
    init(from decoder: Decoder) throws {
        if let c = try? decoder.singleValueContainer(), let x = try? c.decode(Double.self) { self = .number(x); return }
        let c = try decoder.container(keyedBy: Key.self)
        for k in [Kind.color, .size, .matrix] {
            if let v = try c.decodeIfPresent([Double].self, forKey: Key(stringValue: k.rawValue)!) { self.init(kind: k, v: v); return }
        }
        throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "glass value"))
    }

    func encode(to encoder: Encoder) throws {
        if kind == .number { var c = encoder.singleValueContainer(); try c.encode(number); return }
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(v, forKey: Key(stringValue: kind.rawValue)!)
    }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// From a value read off a system layer (NSNumber, CGColor, NSValue of a CGSize or CAColorMatrix).
    init?(system x: Any) {
        if let n = x as? NSNumber { self = .number(n.doubleValue); return }
        if CFGetTypeID(x as CFTypeRef) == CGColor.typeID {
            let c = x as! CGColor
            let e = c.converted(to: SystemGlass.space, intent: .defaultIntent, options: nil) ?? c
            self.init(kind: .color, v: (e.components ?? []).map(Double.init)); return
        }
        if let s = x as? NSValue {
            let t = String(cString: s.objCType)
            if t.hasPrefix("{CGSize") { self.init(kind: .size, v: [s.sizeValue.width, s.sizeValue.height]); return }
            if t.hasPrefix("{CAColorMatrix") {
                var a = [Float](repeating: 0, count: 20)
                s.getValue(&a, size: 80)
                self.init(kind: .matrix, v: a.map(Double.init)); return
            }
        }
        return nil
    }

    /// For a system layer: scaled by `k` when it is a length.
    func system(scale k: Double = 1) -> Any {
        switch kind {
        case .number: return NSNumber(value: number * k)
        case .color: return CGColor(colorSpace: SystemGlass.space, components: GlassValue.rgba(v).map { CGFloat($0) })!
        case .size: return NSValue(size: NSSize(width: (v.first ?? 0) * k, height: (v.dropFirst().first ?? 0) * k))
        case .matrix:
            var a = (v + [Double](repeating: 0, count: 20)).prefix(20).map(Float.init)
            return NSValue(bytes: &a, objCType: "{CAColorMatrix=ffffffffffffffffffff}")
        }
    }
}

/// A group's System Glass: which preset, and the values changed from it.
struct SystemGlassSettings: Codable, Equatable {
    var preset = SystemGlassPresets.regularID
    var overrides: [String: GlassValue] = [:]
    /// `.tint(colour)`: extended sRGB, red, green, blue, alpha. nil = none. Its values are the system's for that
    /// colour on this preset (`SystemGlassTints`), then the overrides.
    var tint: [Double]?
    /// The group's own light: where it comes from, clockwise from the top (radians). nil = the scene's, the toolbar's
    /// light dial.
    var light: Double?
    /// The basic panel's adjustments (`GlassAdjust`), by name: relative to the preset, so they stay when it changes.
    /// Applied before the overrides.
    var adjust: [String: Double] = [:]
    /// The user's preset these values came from (`CustomGlassPresets`), a copy kept in the document: what Modified and
    /// Reset compare with, and what the file brings to another Mac. nil = a system preset.
    var custom: CustomGlassPreset?
    /// The system glass's light or dark values (most presets have two sets: a dark face, other highlights). nil = Auto:
    /// the document's appearance (Dark, Clear Dark and Tinted Dark are dark). Before 2026-12-03 the app's appearance
    /// chose, so the appearance switcher left the glass as it was and an export depended on the Mac's setting.
    var appearance: GlassAppearance?
    /// The glass's lengths (rim, highlight, blur, shadow, refraction) as a share of the system's: nil = 1, the system's
    /// glass at the scene's size (a unit a point). Icon Glass draws as an icon of 1024 units, its rims several times
    /// a system glass's of the same size: "Match Icon Renderer" sets the share that looks alike (`matchIconScale`).
    var scale: Double?
    /// Where the glass is on System Settings' Liquid Glass slider, 0 (clear) to 1 (tinted): nil = the system's, as set
    /// on this Mac now (`GlassDiffusion`). SwiftUI's glasses on macOS and iOS 27; AppKit's and iOS 26's have no setting.
    var diffusion: Double?

    /// The Scale in effect.
    var glassScale: Double { scale ?? 1 }

    /// The Scale at which `preset`'s rim looks like Icon Glass's of the same generation (Icon Glass 26 for iOS 26,
    /// 27 for the rest), judged by eye on circles of the same size (2026-12-03): iOS's dark or bright rim at ×4 is as
    /// wide as Icon Glass's; the Mac's thin rim needs ×8 to read as clearly.
    static func matchIconScale(preset: String) -> Double { SimGlassID.isIOS(preset) ? 4 : 8 }

    /// Whether this glass shows its dark values in `scene`.
    func isDark(scene: SceneDocument) -> Bool { appearance.map { $0 == .dark } ?? scene.appearance.isDark }

    /// Where this glass is lit from, clockwise from the top (radians): its own light, or the scene's `lightAngle`. The
    /// dial's Auto (0) is the system glass's own light, from the top (the same in a light and a dark appearance).
    func lightBearing(scene lightAngle: Double) -> Double { light ?? lightAngle }

    /// Anything changed from the preset (the tint, the light, the appearance and the scale aside, unless the user's preset has them).
    var isModified: Bool { custom.map { !$0.matches(self) } ?? (!SimGlassID.isIOS(preset) && (!overrides.isEmpty || !adjust.isEmpty)) }   // (iOS: the simulator's values only)

    /// Back to the preset: the user's preset's values, or the system preset's (the basic controls and Advanced's cleared).
    mutating func reset() {
        if let custom { custom.apply(to: &self) } else { overrides = [:]; adjust = [:] }
    }

    /// The settings with another preset, as the menu chooses or previews it (`id`: a system preset's, or a user's):
    /// a system preset keeps the basic controls, the tint and the light (relative, or the scene's) and drops Advanced's;
    /// a user's preset brings its own. An unknown user's preset changes nothing.
    @MainActor func choosing(_ id: String) -> SystemGlassSettings {
        var s = self
        if CustomGlassPreset.isCustom(id) {
            (CustomGlassPresets.shared.preset(id) ?? (custom?.id == id ? custom : nil))?.apply(to: &s)
        } else {
            s.preset = id
            s.overrides = [:]
            s.custom = nil
        }
        return s
    }
}

/// A preset of the user's: a system preset with the basic controls and Advanced's values, and with `tintAndLight` the
/// tint and the light too. Kept in the app (`CustomGlassPresets`, every document) and copied into each group using it.
struct CustomGlassPreset: Codable, Equatable, Identifiable {
    var id: String          // "custom." + a UUID
    var name: String
    var preset: String      // the system preset it starts from
    var adjust: [String: Double] = [:]
    var overrides: [String: GlassValue] = [:]
    var diffusion: Double?     // the Liquid Glass slider's (nil: the system's)
    var tintAndLight = false   // with the tint, the light, the appearance and the scale
    var tint: [Double]?
    var light: Double?
    var appearance: GlassAppearance?
    var scale: Double?

    static func isCustom(_ id: String) -> Bool { id.hasPrefix("custom.") }

    /// A new one from a group's settings.
    init(name: String, from s: SystemGlassSettings, tintAndLight: Bool, id: String = "custom." + UUID().uuidString) {
        self.id = id
        self.name = name
        preset = s.preset
        adjust = s.adjust
        overrides = s.overrides
        diffusion = s.diffusion
        self.tintAndLight = tintAndLight
        tint = tintAndLight ? s.tint : nil
        light = tintAndLight ? s.light : nil
        appearance = tintAndLight ? s.appearance : nil
        scale = tintAndLight ? s.scale : nil
    }

    func apply(to s: inout SystemGlassSettings) {
        s.preset = preset
        s.adjust = adjust
        s.overrides = overrides
        s.diffusion = diffusion
        if tintAndLight { s.tint = tint; s.light = light; s.appearance = appearance; s.scale = scale }
        s.custom = self
    }

    /// The settings have exactly its values.
    func matches(_ s: SystemGlassSettings) -> Bool {
        s.preset == preset && s.adjust == adjust && s.overrides == overrides && s.diffusion == diffusion && (!tintAndLight || s.tint == tint && s.light == light && s.appearance == appearance && s.scale == scale)
    }

    private enum CodingKeys: String, CodingKey { case id, name, preset, adjust, overrides, diffusion, tintAndLight, tint, light, appearance, scale }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Preset"
        preset = try c.decodeIfPresent(String.self, forKey: .preset) ?? SystemGlassPresets.regularID
        adjust = try c.decodeIfPresent([String: Double].self, forKey: .adjust) ?? [:]
        overrides = try c.decodeIfPresent([String: GlassValue].self, forKey: .overrides) ?? [:]
        diffusion = try c.decodeIfPresent(Double.self, forKey: .diffusion)
        tintAndLight = try c.decodeIfPresent(Bool.self, forKey: .tintAndLight) ?? false
        tint = try c.decodeIfPresent([Double].self, forKey: .tint)
        light = try c.decodeIfPresent(Double.self, forKey: .light)
        appearance = try c.decodeIfPresent(GlassAppearance.self, forKey: .appearance)
        scale = try c.decodeIfPresent(Double.self, forKey: .scale)
    }
}

/// A System Glass group's own appearance (`SystemGlassSettings.appearance`; none: the document's).
enum GlassAppearance: String, Codable { case light, dark }

/// The user's presets, in the app's Application Support folder (`glass-presets.json`), for every document.
@MainActor final class CustomGlassPresets: ObservableObject {
    static let shared = CustomGlassPresets()
    @Published private(set) var all: [CustomGlassPreset] = []

    /// (per bundle id: a test copy keeps its own)
    static var fileURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "io.github.jhao941.Vitro", isDirectory: true)
            .appendingPathComponent("glass-presets.json")
    }

    init() {
        if let url = Self.fileURL, let data = try? Data(contentsOf: url),
           let list = try? JSONDecoder().decode([CustomGlassPreset].self, from: data) { all = list }
    }

    func preset(_ id: String) -> CustomGlassPreset? { all.first { $0.id == id } }

    /// Adds it, or replaces the one with its id.
    func put(_ p: CustomGlassPreset) {
        if let i = all.firstIndex(where: { $0.id == p.id }) { all[i] = p } else { all.append(p) }
        save()
    }

    func delete(_ id: String) {
        all.removeAll { $0.id == id }
        save()
    }

    /// A name not taken: "Name", "Name 2" …
    func freeName(_ name: String, except id: String? = nil) -> String {
        let taken = Set(all.filter { $0.id != id }.map(\.name))
        var n = name, i = 2
        while taken.contains(n) { n = "\(name) \(i)"; i += 1 }
        return n
    }

    private func save() {
        guard let url = Self.fileURL else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? e.encode(all).write(to: url, options: .atomic)
    }
}

extension SystemGlassSettings {
    private enum CodingKeys: String, CodingKey { case preset, overrides, tint, light, adjust, custom, appearance, scale, diffusion }
    // (documents saved before a field was added have none: its default)
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        preset = try c.decodeIfPresent(String.self, forKey: .preset) ?? SystemGlassPresets.regularID
        overrides = try c.decodeIfPresent([String: GlassValue].self, forKey: .overrides) ?? [:]
        tint = try c.decodeIfPresent([Double].self, forKey: .tint)
        light = try c.decodeIfPresent(Double.self, forKey: .light)
        adjust = try c.decodeIfPresent([String: Double].self, forKey: .adjust) ?? [:]
        custom = try c.decodeIfPresent(CustomGlassPreset.self, forKey: .custom)
        appearance = try c.decodeIfPresent(GlassAppearance.self, forKey: .appearance)
        scale = try c.decodeIfPresent(Double.self, forKey: .scale)
        diffusion = try c.decodeIfPresent(Double.self, forKey: .diffusion)
    }
}

/// The basic panel's controls: each moves a few of the glass's values together, relative to the preset (a factor, or
/// an amount added), so one control does what the system's glasses differ by.
enum GlassAdjust: String, CaseIterable {
    case blur                 // added to the blur radius (pt)
    case refraction           // × the inner and outer refraction amounts
    case refractionHeight     // × the inner and outer refraction heights
    case brightness           // added to the face's white and black points and its luma caps
    case saturation           // × the face's saturation
    case highlight            // × the highlights: the filter's own, and the highlight layer's (fading it below 1, its lights above)
    case shadow               // × the shadow's and the ring shadow's opacity
    case dispersion           // × the foreground's chromatic aberration (only glasses with a foreground have it)

    /// A factor (1 = the preset's) or an amount added (0).
    var isFactor: Bool { self != .blur && self != .brightness }
    var neutral: Double { isFactor ? 1 : 0 }
    var range: ClosedRange<Double> {
        switch self {
        case .blur: return -20...20
        case .brightness: return -0.5...0.5
        default: return 0...2
        }
    }

    /// The values it moves.
    var keys: [String] {
        switch self {
        case .blur: return ["glass.inputBlurRadius"]
        case .refraction: return ["glass.inputInnerRefractionAmount", "glass.inputOuterRefractionAmount"]
        case .refractionHeight: return ["glass.inputInnerRefractionHeight", "glass.inputOuterRefractionHeight"]
        case .brightness: return ["glass.inputFaceColorMatrixWhite", "glass.inputFaceColorMatrixBlack",
                                  "glass.inputFaceColorMatrixMaxLuma", "glass.inputFaceColorMatrixMaxLumaSDR"]
        case .saturation: return ["glass.inputFaceColorMatrixSaturation"]
        case .highlight: return ["highlight.opacity", "highlight.keyAmount", "highlight.fillAmount", "glass.inputKeyFillHighlightAmount"]
        case .shadow: return ["glass.inputShadowOpacity", "glass.inputRingShadowOpacity"]
        case .dispersion: return ["foreground.inputAberrationAmount"]
        }
    }

    /// `adjust` applied to `v` (the preset's values, or a tint's).
    static func apply(_ adjust: [String: Double], to v: inout [String: GlassValue]) {
        for (name, a) in adjust {
            guard let g = GlassAdjust(rawValue: name) else { continue }
            for key in g.keys {
                guard let x = v[key], x.kind == .number else { continue }
                // The highlight layer's lights at 0 draw a bright ring instead (CASDFKeyFillHighlightEffect, off screen,
                // 2026-12-02): less highlight fades the layer, more raises its lights.
                let f = key == "highlight.opacity" ? min(a, 1) : key.hasPrefix("highlight.") ? max(a, 1) : a
                var n = g.isFactor ? x.number * f : x.number + a
                switch true {
                case key.contains("MaxLuma") || key.lowercased().contains("opacity"): n = min(max(n, 0), 1)
                case key.hasSuffix("Amount") && key.contains("Refraction"): break
                default: n = max(n, 0)
                }
                v[key] = .number(n)
            }
        }
    }
}

/// The system's glass is lit from the top: its highlight layer's key light at 0, the fill light (as strong, in most
/// glasses) opposite at π, and the glassBackground filter's own key/fill highlight at π/2 (measured on screen,
/// 2026-12-02: brightest at the top and bottom edges, darkest at the sides). Another light turns all three by as much,
/// so a glass whose key is off the top (Keyboard's, 25°) keeps that offset.
enum SystemGlassLight {
    /// The angles' senses: the highlight layer's turn clockwise (y down), the filter's counter-clockwise.
    static let turns: [(key: String, sense: Double)] = [("highlight.keyAngle", 1), ("highlight.fillAngle", 1), ("glass.inputKeyFillHighlightAngle", -1)]

    static func turned(_ values: [String: GlassValue], bearing: Double) -> [String: GlassValue] {
        guard bearing != 0 else { return values }
        var v = values
        for (key, sense) in turns { if let x = v[key] { v[key] = .number(x.number + sense * bearing) } }
        return v
    }
}

/// Icon Glass (IconRendering, as Icon Composer) or System Glass. Only a scene that is not an icon offers the choice.
enum GroupRenderer: String, Codable, CaseIterable {
    case icon, system
    var title: String { self == .icon ? "Icon Glass" : "System Glass" }
}

extension GroupModel {
    /// System Glass is on (`renderer`), with its settings kept while Icon Glass is chosen.
    var usesSystemGlass: Bool { renderer == .system }
    var glassSettings: SystemGlassSettings {
        get { systemGlass ?? SystemGlassSettings() }
        set { systemGlass = newValue }
    }
}

extension SceneDocument {
    /// The scene the renderer draws: without the System Glass groups, which the canvas shows as system layers. An icon
    /// has none (the choice is a scene's only).
    var withoutSystemGlass: SceneDocument {
        guard icon == nil, groups.contains(where: \.usesSystemGlass) else { return self }
        var d = self
        d.groups.removeAll { $0.usesSystemGlass }
        return d
    }
}

/// One part of a scene, drawn bottom to top over the picture of the parts below it (`SceneDocument.stackParts`,
/// `RenderEngine`'s stack).
enum StackPart: Equatable {
    /// Icon Glass groups next to each other, drawn by the renderer: the first part over the scene's background, the
    /// others over the picture below (the renderer's background, `RenderEngine.backgroundOverride`).
    case icon(SceneDocument)
    /// One System Glass group (the scene with only it), drawn by the system's layers off screen, or by its iOS
    /// simulator (`SystemGlassExport.glassPiece`).
    case system(SceneDocument)
}

extension SceneDocument {
    /// A scene with System Glass groups under Icon Glass groups, as parts drawn one over another from the bottom: each
    /// run of Icon Glass groups rendered over the picture below it, each System Glass group drawn over it. The renderer
    /// takes the picture below as its background, so a group above bends and blurs everything under it, System Glass
    /// included (measured on the split scene: Icon Glass groups rendered over a render of the groups below them against
    /// one render of all, 0.06 levels on average, 4 at most; 12 + 15 ms against 35 for the one render).
    ///
    /// `all`: every System Glass group (an export, the 3D view's flat picture). Otherwise the canvas's: System Glass
    /// groups above the topmost Icon Glass group stay out, as the canvas shows them as system layers over the picture.
    /// Empty when nothing needs it: one render of the Icon Glass groups (`withoutSystemGlass`) is the picture.
    ///
    /// In Clear and Tinted the renderer recolours everything it draws, its background too, so a picture already
    /// recoloured came out recoloured twice (15–36 levels off): the parts under the topmost Icon Glass part are drawn
    /// in Default (Dark for the dark ones), and the top part recolours the lot once (0.2–0.6 levels on average; up to
    /// 100 on the lower groups' own glass, which is recoloured as flat colour, not as glass).
    func stackParts(all: Bool) -> [StackPart] {
        guard icon == nil else { return [] }
        let system = groups.contains { $0.usesSystemGlass && $0.visible }
        let shown = groups.filter { !$0.usesSystemGlass && $0.visible }
        let mixed = Set(shown.map { generation(of: $0) }).count > 1
        guard system || mixed else { return [] }
        let top = groups.lastIndex { !$0.usesSystemGlass && $0.visible } ?? -1
        if !all, !mixed, !groups[..<max(top, 0)].contains(where: { $0.usesSystemGlass && $0.visible }) { return [] }
        return parts(groups[..<(all ? groups.count : top + 1)], system: true)
    }

    /// The scene in parts by generation alone, every group as Icon Glass (`RenderEngine.render` for a scene whose groups
    /// have generations of their own; System Glass groups are left out before it). Empty when one render does.
    var generationParts: [StackPart] {
        guard icon == nil, Set(groups.filter(\.visible).map { generation(of: $0) }).count > 1 else { return [] }
        return parts(groups[...], system: false)
    }

    /// One part per run of Icon Glass groups of one generation, one per System Glass group (`system`).
    private func parts(_ slice: ArraySlice<GroupModel>, system: Bool) -> [StackPart] {
        var parts: [StackPart] = []
        var run: [GroupModel] = []
        var runGeneration: Int?   // the run's visible groups' (an invisible group goes with whichever run it is in)
        func flush() {
            // The first part draws the background even with no groups; later ones are drawn only with a group to show.
            defer { run = []; runGeneration = nil }
            guard parts.isEmpty || run.contains(where: \.visible) else { return }
            var d = self
            d.groups = run.map { var g = $0; g.generation = nil; return g }
            d.generation = runGeneration ?? generation
            if !parts.isEmpty { d.background = Fill(kind: .none) }   // (the picture below is its background)
            // The background alone does not change with the light: kept (cached) while it turns.
            if !run.contains(where: \.visible) { d.lightAngle = 0 }
            parts.append(.icon(d))
        }
        for g in slice {
            if system, g.usesSystemGlass {
                guard g.visible else { continue }
                flush()
                var d = self
                d.groups = [g]
                parts.append(.system(d))
            } else {
                if g.visible {
                    let own = generation(of: g)
                    if let r = runGeneration, r != own { flush() }
                    runGeneration = own
                }
                run.append(g)
            }
        }
        flush()
        return parts.count > 1 ? parts : []
    }
}

// MARK: - Parameters

/// What the inspector knows about a parameter: where it is listed, its range, whether it is a length (scaled with the
/// canvas's zoom, as the glass is drawn at the scene's size).
struct GlassParam: Identifiable {
    let key: String
    let section: String
    let label: String
    let range: ClosedRange<Double>
    let isLength: Bool
    var id: String { key }

    static let sections = ["Displacement", "Refraction", "Blur", "Face", "Edge Bleed", "Shadow", "Ring Shadow", "Highlight", "Blur Fill",
                           "Foreground", "Tint", "Highlight Layer", "Gradient", "Shape", "Other"]

    /// The description of a key read from the system (`glass.inputBlurRadius`, `highlight.keyAmount`, `shape.smoothness`).
    static func of(_ key: String, values: [Double]) -> GlassParam {
        let name = key.split(separator: ".").last.map(String.init) ?? key
        let bare = name.hasPrefix("input") ? String(name.dropFirst(5)) : name
        let section: String
        var label = bare
        func strip(_ p: String) { if label.hasPrefix(p), label.count > p.count { label = String(label.dropFirst(p.count)) } }
        if key.hasPrefix("highlight.") { section = "Highlight Layer" }
        else if key.hasPrefix("displacement.") { section = "Displacement"; label = key.dropFirst(13).replacingOccurrences(of: "backdrop.", with: "Backdrop ").replacingOccurrences(of: "input", with: "") }
        else if key.hasPrefix("foreground.") { section = "Foreground"; label = key.dropFirst(11).replacingOccurrences(of: "backdrop.", with: "Backdrop ").replacingOccurrences(of: "input", with: "") }
        else if key.hasPrefix("tint.") { section = "Tint"; label = bare.hasPrefix("input") ? String(bare.dropFirst(5)) : bare; label = label.prefix(1).uppercased() + label.dropFirst() }
        else if key.hasPrefix("contour.") || key.hasPrefix("edge.") {
            // Siri's gradient over the glass (CASDFGradientContourEffect), Monogram's darker edge (CASDFGradientEffect)
            section = "Gradient"
            let rest = key.hasPrefix("edge.filter.") ? "Matrix " + bare : bare
            label = (key.hasPrefix("contour.") ? "Contour " : "Edge ") + rest.prefix(1).uppercased() + rest.dropFirst()
        }
        else if key.hasPrefix("shape.") || key.hasPrefix("backdrop.") { section = "Shape" }
        else if bare.hasPrefix("RingShadow") { section = "Ring Shadow"; strip("RingShadow") }
        else if bare.hasPrefix("Shadow") { section = "Shadow"; strip("Shadow") }
        else if bare.hasPrefix("BlurFill") { section = "Blur Fill"; strip("BlurFill") }
        else if bare.hasPrefix("Blur") { section = "Blur"; strip("Blur") }
        else if bare.contains("Refraction") { section = "Refraction"; strip("Refraction") }
        else if bare.hasPrefix("Bleed") { section = "Edge Bleed"; strip("Bleed") }
        else if bare.hasPrefix("Face") { section = "Face"; strip("Face") }
        else if bare.hasPrefix("KeyFillHighlight") { section = "Highlight"; strip("KeyFillHighlight") }
        else { section = "Other" }
        if key.hasPrefix("highlight.filter.") { label = "Matrix " + label }
        if key.hasPrefix("backdrop.") { label = "Backdrop " + label }
        let words = label.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: "([A-Za-z])([0-9])", with: "$1 $2", options: .regularExpression)
        let lengthy = ["Amount", "Height", "Radius", "Distance", "Offset", "StrokeWidth"]
        let lensy = (key.hasPrefix("displacement.") || key.hasPrefix("foreground.")) && !key.contains("scale") && !key.contains("Aware")
            && !bare.contains("Opacity") && !bare.contains("Angle") && !bare.contains("curvature") && !bare.contains("angle")
        let gradient = key.hasPrefix("edge.distance")
            || key.hasPrefix("contour.") && ["radius", "gradientOffset", "shadowEffectOffset", "shadowGradientStart", "shadowGradientEnd"].contains(bare)
        let isLength = lensy || gradient || key.hasPrefix("tint.distance") || key == "tint.clipOffset" || key == "backdrop.marginWidth"
            || !key.hasPrefix("highlight.") && !key.hasPrefix("backdrop.") && !key.hasPrefix("tint.") && !key.hasPrefix("contour.") && !key.hasPrefix("edge.")
            && (key == "shape.smoothness" || key == "shape.maximum"
                || (!bare.contains("KeyFillHighlight") && !bare.contains("Opacity") && lengthy.contains { bare.contains($0) }))
        // A range around the usual values, widened to hold every preset's.
        var lo: Double, hi: Double
        switch true {
        case bare.contains("Opacity") || bare.contains("Blend") || bare.contains("Mask") || bare.contains("Enabled") || bare.contains("Clamp")
            || bare == "FaceColorMatrixWhite" || bare.hasSuffix("Black") || bare.hasSuffix("White") || bare.contains("MaxLuma"):
            lo = 0; hi = 1
        case bare.contains("Saturation"): lo = 0; hi = 2
        case bare.contains("Angle") || bare == "angle": lo = -Double.pi; hi = Double.pi
        case bare.contains("Spread"): lo = 0; hi = Double.pi
        case bare.contains("Refraction") && bare.contains("Amount"): lo = -150; hi = 150
        case bare.contains("Distance") || bare.contains("Offset"): lo = -50; hi = 50
        case bare.contains("Radius") || bare.contains("Height") || bare.contains("Amount") || bare.contains("Width"): lo = 0; hi = 60
        case key == "backdrop.scale": lo = 0.125; hi = 1
        case key == "shape.smoothness": lo = 0; hi = 40
        case key == "shape.maximum": lo = -10; hi = 10
        default: lo = 0; hi = 1
        }
        if let mn = values.min(), mn < lo { lo = mn < 0 ? mn * 1.5 : 0 }
        if let mx = values.max(), mx > hi { hi = mx > 1000 ? mx : mx * 1.5 }
        return GlassParam(key: key, section: section, label: words, range: lo...hi, isLength: isLength)
    }
}

// MARK: - Presets read from the system

struct SystemGlassPreset: Codable, Equatable, Identifiable {
    var id: String          // "swiftui.regular", "appkit.6"
    var name: String
    var aliases: [String] = []   // other names with exactly the same values
    var values: [String: GlassValue]   // in the light appearance
    var extras: [String] = []    // system layers this rebuild does not have (displacement, gradients …)
    /// In the dark appearance (the system's glass has other values there: darker face, other highlights).
    var dark: [String: GlassValue]?
    /// SwiftUI's glass at the ends of the Liquid Glass slider (`GlassDiffusion`): `values` and `dark` are at its middle.
    /// nil: AppKit's glass (no setting of its own), or a system without the slider.
    var ends: DiffusionEnds?

    struct DiffusionEnds: Codable, Equatable {
        var clear: [String: GlassValue]        // 0, light
        var tinted: [String: GlassValue]       // 1, light
        var darkClear: [String: GlassValue]?   // nil: the preset has no dark values
        var darkTinted: [String: GlassValue]?
    }

    func values(dark isDark: Bool) -> [String: GlassValue] { isDark ? (dark ?? values) : values }

    /// The values at `diffusion` (0…1) of the Liquid Glass slider: between the middle and an end.
    func values(dark isDark: Bool, diffusion: Double) -> [String: GlassValue] {
        let middle = values(dark: isDark)
        guard let e = ends, abs(diffusion - 0.5) > 1e-6 else { return middle }
        let clear = diffusion < 0.5
        let end = isDark ? ((clear ? e.darkClear : e.darkTinted) ?? (clear ? e.clear : e.tinted)) : (clear ? e.clear : e.tinted)
        return GlassDiffusion.mix(middle, end, min(abs(diffusion - 0.5) * 2, 1))
    }
}

/// SwiftUI's named glasses (`Glass.regular`, `.clear` and the private `_Glass` statics) and AppKit's
/// `NSGlassEffectView._variant` 0–39: each built once off screen, its layers' values read. Cached per system version,
/// so a system update brings its own values.
@MainActor final class SystemGlassPresets: ObservableObject {
    static let shared = SystemGlassPresets()
    nonisolated static let regularID = "swiftui.regular"

    @Published private(set) var presets: [SystemGlassPreset] = []
    /// Per key, its parameter (ranges across every preset).
    private(set) var params: [String: GlassParam] = [:]

    /// SwiftUI's private `_Glass` statics (their getters are called through their symbols; `Glass` is `_Glass` inside).
    static let swiftUINames = ["regular", "clear", "identity", "appIcons", "avplayer", "camera", "cartouchePopover", "control",
                               "controlCenter", "dock", "facetime", "focusBorder", "keyboard", "loupe", "menu", "monogram",
                               "notificationCenter", "sidebar", "siri", "siriSnippet", "slider", "vibrantFill",
                               "vibrantIdentity", "widgets"]

    func preset(_ id: String) -> SystemGlassPreset? {
        presets.first { $0.id == id } ?? presets.first { $0.aliases.contains(id) }
    }

    /// The values a group's settings stand for: the preset's (Regular when it is missing), then its own.
    /// The app's appearance is dark (what the inspector and the checks show; the canvas passes its own).
    static var appIsDark: Bool { (NSApp as NSApplication?)?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    func values(_ s: SystemGlassSettings, dark: Bool? = nil) -> [String: GlassValue] {
        let dark = dark ?? Self.appIsDark
        // (an iOS preset: the macOS one of the same name, until the simulator's helper draws it, or where it cannot)
        let base = preset(s.preset) ?? preset(SimGlassID.fallbackID(s.preset)) ?? preset(Self.regularID)
        let diffusion = s.diffusion ?? GlassDiffusion.system
        var v = base?.values(dark: dark, diffusion: diffusion) ?? [:]
        if let tint = s.tint, let id = base?.id, let tinted = SystemGlassTints.shared.values(id, tint: tint, dark: dark, diffusion: base?.ends == nil ? nil : diffusion) { v = tinted }
        GlassAdjust.apply(s.adjust, to: &v)
        for (k, x) in s.overrides { v[k] = x }
        return v
    }

    private static var cacheURL: URL? {
        let v = ProcessInfo.processInfo.operatingSystemVersionString.replacingOccurrences(of: "[^A-Za-z0-9.]+", with: "-", options: .regularExpression)
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "io.github.jhao941.Vitro", isDirectory: true).appendingPathComponent("system-glass-\(v)-7.json")
    }

    private var waiting: [() -> Void] = []
    private var observers: [NSObjectProtocol] = []

    /// Loads the cached values, or reads them from the system: in the key window of the active app, as the glass looks
    /// in the app in front. (In a window that is not key, SwiftUI and AppKit give the glass other values: no outer
    /// refraction, bleed or shadow, the highlight layer off, more blur; that is the flat glass of a window behind.)
    /// Until the app is active, waits. A cache from before the Liquid Glass slider (no `ends` on SwiftUI's glass) is
    /// used meanwhile and read again once the app is in front.
    /// `VITRO_PRESETS_OFFSCREEN=1` (headless checks): read in a window off screen, not key, and not kept.
    func load(then done: (() -> Void)? = nil) {
        if !presets.isEmpty && !stale { done?(); return }
        if presets.isEmpty, let url = Self.cacheURL, let d = try? Data(contentsOf: url), let p = try? JSONDecoder().decode([SystemGlassPreset].self, from: d), !p.isEmpty {
            publish(p)
            stale = GlassDiffusion.isAvailable && p.contains { $0.id.hasPrefix("swiftui.") && $0.ends == nil }
            done?()
            if !stale { return }
        } else if let done {
            if presets.isEmpty { waiting.append(done) } else { done() }
        }
        let read: [SystemGlassPreset]?
        if LaunchEnvironment.values["VITRO_PRESETS_OFFSCREEN"] != nil {
            let w = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 200, height: 120), styleMask: [.borderless], backing: .buffered, defer: false)
            let host = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
            host.wantsLayer = true
            w.contentView = host
            w.orderFrontRegardless()
            read = SystemGlassReader.read(in: host)
            w.orderOut(nil)
            stale = false
            publish(read!)
            let waiters = waiting
            waiting = []
            waiters.forEach { $0() }
            return
        } else {
            read = SystemGlassReader.read()
        }
        guard let p = read else {
            // Again when the app becomes active or a window key (either may come first).
            if observers.isEmpty {
                observers = [NSApplication.didBecomeActiveNotification, NSWindow.didBecomeKeyNotification].map { name in
                    NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                        DispatchQueue.main.async { MainActor.assumeIsolated { self?.load() } }
                    }
                }
            }
            return
        }
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        stale = false
        publish(p)
        if let url = Self.cacheURL, let d = try? JSONEncoder().encode(p) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? d.write(to: url)
        }
        let w = waiting
        waiting = []
        w.forEach { $0() }
    }

    /// The presets came from a cache without the Liquid Glass slider's ends: read again when the app is in front.
    private var stale = false

    private func publish(_ p: [SystemGlassPreset]) {
        var all: [String: [Double]] = [:]
        for preset in p { for (k, v) in preset.values.merging(preset.dark ?? [:], uniquingKeysWith: { a, _ in a }) where v.kind == .number { all[k, default: []].append(v.number) } }
        for preset in p { for (k, v) in preset.dark ?? [:] where v.kind == .number { all[k, default: []].append(v.number) } }
        for preset in p { for (k, v) in preset.values where all[k] == nil && v.kind != .number { all[k] = [] } }
        params = all.reduce(into: [:]) { $0[$1.key] = GlassParam.of($1.key, values: $1.value) }
        presets = p
    }
}

/// The system's values for a glass with `.tint(colour)` (SwiftUI) or `tintColor` (AppKit): one hidden glass of each
/// kind, given the colour and read at once (SwiftUI rebuilds the layers in the same update: under a millisecond).
/// Per preset and colour, kept.
@MainActor final class SystemGlassTints {
    static let shared = SystemGlassTints()
    private var container: NSView?
    private var hosting: NSHostingView<AnyView>?
    private var appKit: NSGlassEffectView?
    private var cache: [String: [String: GlassValue]] = [:]

    /// `diffusion`: SwiftUI's glass at that point of the Liquid Glass slider (nil: AppKit's, which has none).
    func values(_ id: String, tint c: [Double], dark: Bool, diffusion: Double? = nil) -> [String: GlassValue]? {
        let rgba = GlassValue.rgba(c)
        let key = id + (dark ? "|dark|" : "|light|") + rgba.map { String(format: "%.4f", $0) }.joined(separator: ",")
            + (diffusion.map { String(format: "|d%.3f", $0) } ?? "")
        if let hit = cache[key] { return hit }
        guard let color = CGColor(colorSpace: SystemGlass.space, components: rgba.map { CGFloat($0) }) else { return nil }
        let size = NSRect(x: 0, y: 0, width: 200, height: 120)
        // In the key window (see SystemGlassPresets.load); moved along when another window is key.
        guard let keyWindow = SystemGlassReader.keyWindow else { return nil }
        if container?.window !== keyWindow {
            container?.removeFromSuperview()
            guard let host = SystemGlassReader.container(in: keyWindow) else { return nil }
            let h = NSHostingView(rootView: AnyView(EmptyView()))
            h.frame = size
            host.addSubview(h)
            let g = NSGlassEffectView(frame: size)
            g.cornerRadius = 30
            host.addSubview(g)
            container = host; hosting = h; appKit = g
        }
        container?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let view: NSView?
        if id.hasPrefix("swiftui."), let glass = SystemGlassReader.swiftUIGlass(String(id.dropFirst(8))), let h = hosting {
            h.rootView = AnyView(Color.clear.frame(width: 200, height: 120).glassEffect(glass.tint(Color(cgColor: color)), in: RoundedRectangle(cornerRadius: 30))
                .glassDiffusion(diffusion ?? 0.5))
            view = h
        } else if id.hasPrefix("appkit."), let n = Int(id.dropFirst(7)), let g = appKit {
            g.setValue(n, forKey: "_variant")
            g.tintColor = NSColor(cgColor: color)
            view = g
        } else { view = nil }
        guard let view else { return nil }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        CATransaction.flush()
        guard let layer = view.layer else { return nil }
        let v = SystemGlassReader.values(of: layer).values
        guard v["tint.inputColorMatrix"] != nil else { return nil }
        if cache.count > 512 { cache.removeAll() }
        cache[key] = v
        return v
    }
}

/// Builds every system glass in a hidden view of the key window and reads its layers.
@MainActor enum SystemGlassReader {
    /// DesignLibrary's `GlassMaterialProvider.Variant`, in order: AppKit's `_variant` is one more (0 is unset; the public
    /// `style` sets `.regular` 1, `.clear` 2).
    static let appKitNames = ["regular", "clear", "dock", "appIcons", "widgets", "text", "avplayer", "facetime", "controlCenter",
                              "notificationCenter", "monogram", "bubbles", "identity", "focusBorder", "focusPlatter", "keyboard",
                              "sidebar", "abuttedSidebar", "inspector", "control", "loupe", "slider", "camera", "cartouchePopover"]

    /// The key window of the active app: glass there has the values it has in front.
    static var keyWindow: NSWindow? { (NSApp as NSApplication?)?.isActive == true ? NSApp.keyWindow : nil }

    /// A hidden view in a window to build glass in (its layers are made and given values all the same).
    static func container(in w: NSWindow) -> NSView? {
        guard let parent = w.contentView?.superview ?? w.contentView else { return nil }
        let c = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
        c.wantsLayer = true
        c.isHidden = true
        parent.addSubview(c)
        return c
    }

    /// The presets, or nil when no window of the app is key.
    static func read() -> [SystemGlassPreset]? {
        guard let key = keyWindow, let host = container(in: key) else { return nil }
        defer { host.removeFromSuperview() }
        return read(in: host)
    }

    /// Every system glass built in `host`, read. SwiftUI's at the middle of the Liquid Glass slider (0.5, whatever the
    /// system's is set to) and at its ends (`SystemGlassPreset.ends`); AppKit's at the system's (it has no setting of
    /// its own).
    static func read(in host: NSView) -> [SystemGlassPreset] {
        let pinned = GlassDiffusion.isAvailable
        let middle = readValues(in: host, diffusion: pinned ? 0.5 : nil, appKit: true)
        let clear = pinned ? readValues(in: host, diffusion: 0, appKit: false) : []
        let tinted = pinned ? readValues(in: host, diffusion: 1, appKit: false) : []
        func end(_ list: [Read], _ id: String) -> Read? { list.first { $0.id == id } }
        var out: [SystemGlassPreset] = []
        for v in middle {
            let r = v.light
            guard r.values.keys.contains(where: { $0.hasPrefix("glass.") }) else { continue }   // (focus border, platter: no glass)
            let d = v.dark.values == r.values ? nil : v.dark.values
            // The same values under several names: one preset, its other names kept. SwiftUI's names first.
            if let j = out.firstIndex(where: { $0.values == r.values && $0.dark == d }) { out[j].aliases.append(v.id); continue }
            var preset = SystemGlassPreset(id: v.id, name: v.name, values: r.values, extras: r.extras, dark: d)
            if let c = end(clear, v.id), let t = end(tinted, v.id) {
                preset.ends = .init(clear: c.light.values, tinted: t.light.values,
                                    darkClear: d == nil ? nil : c.dark.values, darkTinted: d == nil ? nil : t.dark.values)
            }
            out.append(preset)
        }
        return out
    }

    typealias Read = (id: String, name: String, light: (values: [String: GlassValue], extras: [String]), dark: (values: [String: GlassValue], extras: [String]))

    /// Each system glass built in `host` and read, in the light appearance and the dark. SwiftUI's at `diffusion` (nil:
    /// the system's); AppKit's too when `appKit`.
    static func readValues(in host: NSView, diffusion: Double?, appKit: Bool) -> [Read] {
        let size = host.bounds
        var views: [(id: String, name: String, view: NSView)] = []
        defer { views.forEach { $0.view.removeFromSuperview() } }
        for n in SystemGlassPresets.swiftUINames {
            guard let glass = swiftUIGlass(n) else { continue }
            let v = NSHostingView(rootView: Color.clear.frame(width: 200, height: 120).glassEffect(glass, in: RoundedRectangle(cornerRadius: 30))
                .glassDiffusion(diffusion))
            v.frame = size
            host.addSubview(v)
            views.append(("swiftui.\(n)", title(n), v))
        }
        for (i, n) in (appKit ? appKitNames : []).enumerated() {
            let g = NSGlassEffectView(frame: size)
            g.cornerRadius = 30
            g.setValue(i + 1, forKey: "_variant")
            host.addSubview(g)
            views.append(("appkit.\(i + 1)", title(n), g))
        }
        // Each in the light appearance, then the dark (the hidden view's own appearance: the system's stays).
        func settle(_ name: NSAppearance.Name) -> [(values: [String: GlassValue], extras: [String])] {
            host.appearance = NSAppearance(named: name)
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            CATransaction.flush()
            return views.map { v in v.view.layer.map { values(of: $0) } ?? ([:], []) }
        }
        let light = settle(.aqua), dark = settle(.darkAqua)
        host.appearance = nil
        return views.enumerated().map { i, v in (v.id, v.name, light[i], dark[i]) }
    }

    /// SwiftUI's glass of that name (`_Glass.controlCenter` …), through its getter's symbol: `Glass` is a `_Glass` inside
    /// (both 40 bytes, returned indirectly), so the getter's result is a `Glass`. Checked: nil when the sizes differ.
    static func swiftUIGlass(_ n: String) -> Glass? {
        guard MemoryLayout<Glass>.size == 40, let p = dlsym(dlopen(nil, RTLD_NOW), "$s7SwiftUI6_GlassV\(n.count)\(n)ACvgZ") else { return nil }
        return unsafeBitCast(p, to: (@convention(thin) () -> Glass).self)()
    }

    /// "notificationCenter" → "Notification Center".
    private static func title(_ n: String) -> String {
        let special = ["avplayer": "AV Player", "facetime": "FaceTime", "appIcons": "App Icons", "siriSnippet": "Siri Snippet"]
        if let s = special[n] { return s }
        let spaced = n.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
        return spaced.prefix(1).uppercased() + spaced.dropFirst()
    }

    /// The glassBackground filter's inputs, the backdrop's scale, the shape's smoothness and the highlight layer's
    /// effect, opacity and colour matrix.
    static func values(of root: CALayer) -> (values: [String: GlassValue], extras: [String]) {
        var out: [String: GlassValue] = [:]
        var extras: [String] = []
        func inputs(_ f: NSObject) -> [String: Any] {
            let keys = (f.perform(NSSelectorFromString("inputKeys"))?.takeUnretainedValue() as? [String]) ?? []
            return keys.reduce(into: [:]) { d, k in if let v = f.value(forKey: k) { d[k] = v } }
        }
        func properties(_ o: NSObject) -> [String: Any] {
            var d: [String: Any] = [:]
            var c: AnyClass? = type(of: o)
            while let k = c, k != NSObject.self {
                var n: UInt32 = 0
                if let list = class_copyPropertyList(k, &n) {
                    for i in 0..<Int(n) {
                        let p = String(cString: property_getName(list[i]))
                        if let v = o.value(forKey: p) { d[p] = v }
                    }
                    free(list)
                }
                c = class_getSuperclass(k)
            }
            return d
        }
        func backdropValues(_ l: CALayer, _ prefix: String) {
            if let s = l.value(forKey: "scale") as? NSNumber { out[prefix + "scale"] = .number(s.doubleValue) }
            if let m = l.value(forKey: "marginWidth") as? NSNumber { out[prefix + "marginWidth"] = .number(m.doubleValue) }
            if let a = l.value(forKey: "windowServerAware") as? NSNumber { out[prefix + "windowServerAware"] = .number(a.doubleValue) }
        }
        // `inside`: the filter of the backdrop a layer is in.
        func walk(_ l: CALayer, inside: String?) {
            let cls = String(describing: type(of: l))
            var inside = inside
            if cls == "CASDFElementLayer", out["shape.gradientOvalization"] == nil, let o = l.value(forKey: "gradientOvalization") as? NSNumber {
                out["shape.gradientOvalization"] = .number(o.doubleValue)
            }
            if cls == "CABackdropLayer", let f = (l.value(forKey: "filters") as? [NSObject])?.first, let name = f.value(forKey: "name") as? String {
                inside = name
                let effect = l.sublayers?.first?.value(forKey: "effect") as? NSObject   // (its CASDFLayer "@0")
                switch name {
                case "glassBackground":
                    for (k, v) in inputs(f) where k != "inputSourceSublayerName" { if let g = GlassValue(system: v) { out["glass." + k] = g } }
                    backdropValues(l, "backdrop.")
                case "displacementMap":
                    // The lens before the glass (Control, Slider): what is behind, displaced by the shape's height field.
                    for (k, v) in inputs(f) where k != "inputSourceSublayerName" { if let g = GlassValue(system: v) { out["displacement." + k] = g } }
                    backdropValues(l, "displacement.backdrop.")
                    for k in ["height", "curvature", "angle", "maskOffset"] { if let x = effect?.value(forKey: k) as? NSNumber { out["displacement." + k] = .number(x.doubleValue) } }
                case "glassForeground":
                    // Edge colour fringes over the glass.
                    for (k, v) in inputs(f) where k != "inputSourceSublayerName" { if let g = GlassValue(system: v) { out["foreground." + k] = g } }
                    backdropValues(l, "foreground.backdrop.")
                    if let m = effect?.value(forKey: "maximum") as? NSNumber { out["foreground.maximum"] = .number(m.doubleValue) }
                default:
                    extras.append(name)
                }
            } else if cls == "CASDFLayer", let e = l.value(forKey: "effect") as? NSObject {
                let en = String(describing: type(of: e))
                if inside == "displacementMap" || inside == "glassForeground" {
                    // (read with their backdrop)
                } else if en == "CASDFGlassDisplacementEffect" {
                    // The lens over the glass's content (a portal of it): a background glass has none.
                } else if en == "CASDFOutputEffect", out["shape.smoothness"] == nil {
                    if let s = l.value(forKey: "smoothness") as? NSNumber { out["shape.smoothness"] = .number(s.doubleValue) }
                    if let m = e.value(forKey: "maximum") as? NSNumber { out["shape.maximum"] = .number(m.doubleValue) }
                } else if en == "CASDFKeyFillHighlightEffect" {
                    out["highlight.opacity"] = .number(Double(l.opacity))
                    for (k, v) in properties(e) { if let g = GlassValue(system: v) { out["highlight." + k] = g } }
                    if let f = (l.value(forKey: "filters") as? [NSObject])?.first {
                        for (k, v) in inputs(f) { if let g = GlassValue(system: v) { out["highlight.filter." + k] = g } }
                    }
                } else if en == "CASDFGradientEffect", let f = (l.value(forKey: "filters") as? [NSObject])?.first,
                          (f.value(forKey: "name") as? String) == "vibrantColorMatrix", (f.value(forKey: "inputBackdropAware") as? NSNumber)?.boolValue == true {
                    // The tint: its colour is the matrix applied to what is behind; a white gradient says where.
                    for (k, v) in inputs(f) where k != "inputBackdropAware" { if let g = GlassValue(system: v) { out["tint." + k] = g } }
                    for (i, d) in ((e.value(forKey: "distances") as? [NSNumber]) ?? []).enumerated() { out["tint.distance\(i)"] = .number(d.doubleValue) }
                } else if en == "CASDFGradientContourEffect" {
                    // Siri's: a gradient over the glass along `angle` (black at the top to 20 % at the bottom).
                    for (k, v) in properties(e) { if let g = GlassValue(system: v) { out["contour." + k] = g } }
                    if l.opacity != 1 { out["contour.opacity"] = .number(Double(l.opacity)) }
                } else if en == "CASDFGradientEffect", out["edge.color0"] == nil {
                    // Monogram's: a gradient by distance from the edge (darker just inside it), under a colour matrix.
                    for (i, c) in ((e.value(forKey: "colors") as? [Any]) ?? []).enumerated() { if let g = GlassValue(system: c) { out["edge.color\(i)"] = g } }
                    for (i, d) in ((e.value(forKey: "distances") as? [NSNumber]) ?? []).enumerated() { out["edge.distance\(i)"] = .number(d.doubleValue) }
                    if let p = e.value(forKey: "premultiplied") as? NSNumber { out["edge.premultiplied"] = .number(p.doubleValue) }
                    if let f = (l.value(forKey: "filters") as? [NSObject])?.first, (f.value(forKey: "name") as? String) == "vibrantColorMatrix" {
                        for (k, v) in inputs(f) { if let g = GlassValue(system: v) { out["edge.filter." + k] = g } }
                    }
                } else if en == "CASDFFillEffect", (l.compositingFilter as? String) == "destIn" {
                    // The tint's cut to the shape: how far in (0 in a key window, −0.5 in one behind).
                    if let o = l.value(forKey: "effectOffset") as? NSNumber { out["tint.clipOffset"] = .number(o.doubleValue) }
                } else if en != "CASDFOutputEffect" {
                    extras.append(en.replacingOccurrences(of: "CASDF", with: "").replacingOccurrences(of: "Effect", with: ""))
                }
            }
            for s in l.sublayers ?? [] { walk(s, inside: inside) }
        }
        walk(root, inside: nil)
        return (out, Array(Set(extras)).sorted())
    }
}

// MARK: - A scene's glass

extension SceneDocument {
    /// The glass of the group at `gi`: its visible layers, a shape as a rounded rectangle and anything else as its
    /// outline's distance field, placed by `place` (scene units to the target's), `k` target units per scene unit.
    @MainActor func systemGlassElements(group gi: Int, k: CGFloat, place: (CGRect) -> CGRect) -> [GlassElement] {
        let g = groups[gi]
        var elements: [GlassElement] = []
        for (li, l) in g.layers.enumerated() where l.visible {
            if l.kind == .shape, l.shapeKind == .rectangle {
                let f = frame(of: l, in: g)
                elements.append(.roundedRect(place(f), radius: min(l.radius * l.scale * g.scale, min(f.width, f.height) / 2) * k, continuous: l.shapeContinuous))
            } else if let field = SignedDistanceField.of(ShapeOutlines.shared.shape(self, gi, li)) {
                elements.append(.field(field, place(field.rect), scale: k))
            }
        }
        return elements
    }
}

extension GlassElement {
    var rect: CGRect { switch self { case .roundedRect(let r, _, _): r; case .field(_, let r, _): r } }

    /// The area a glass of these elements draws in (theirs, with room for shadows and refraction: 64 scene units), and
    /// the elements in it. nil when there are none.
    /// `glassScale`: the group's Scale (its shadow reaches that much further).
    static func placed(_ elements: [GlassElement], k: CGFloat, glassScale: CGFloat = 1) -> (area: CGRect, local: [GlassElement])? {
        guard let first = elements.first else { return nil }
        let m = 64 * k * glassScale
        let area = elements.dropFirst().reduce(first.rect) { $0.union($1.rect) }.insetBy(dx: -m, dy: -m).integral
        let local = elements.map { e -> GlassElement in
            switch e {
            case .roundedRect(let r, let radius, let c): .roundedRect(r.offsetBy(dx: -area.minX, dy: -area.minY), radius: radius, continuous: c)
            case .field(let f, let r, let s): .field(f, r.offsetBy(dx: -area.minX, dy: -area.minY), scale: s)
            }
        }
        return (area, local)
    }
}

extension SystemGlassPresets {
    /// A group's values as drawn: its preset and changes in its appearance (its own, or the scene's), lit as the
    /// scene (the light dial) or the group's own light says.
    func shownValues(_ settings: SystemGlassSettings, scene: SceneDocument) -> [String: GlassValue] {
        SystemGlassLight.turned(values(settings, dark: settings.isDark(scene: scene)), bearing: settings.lightBearing(scene: scene.lightAngle))
    }
}

// MARK: - Layers

enum SystemGlass {
    static let space = CGColorSpace(name: CGColorSpace.extendedSRGB)!
    static var isAvailable: Bool {
        ["CABackdropLayer", "CAPortalLayer", "CASDFLayer", "CASDFElementLayer", "CASDFOutputEffect", "CASDFKeyFillHighlightEffect", "CAFilter"]
            .allSatisfy { NSClassFromString($0) != nil }
    }

    static func make(_ name: String) -> CALayer? { (NSClassFromString(name) as? CALayer.Type)?.init() }
    static func object(_ name: String) -> NSObject? { (NSClassFromString(name) as? NSObject.Type)?.init() }
    static func filter(_ type: String) -> NSObject? {
        guard let cls = NSClassFromString("CAFilter") as? NSObject.Type else { return nil }
        return cls.perform(NSSelectorFromString("filterWithType:"), with: type)?.takeUnretainedValue() as? NSObject
    }
}

/// One element of a group's glass, in view points: a rounded rectangle, or a distance field.
enum GlassElement: Equatable {
    case roundedRect(CGRect, radius: CGFloat, continuous: Bool = false)
    case field(SignedDistanceField, CGRect, scale: CGFloat)   // the field's rect in view points; `scale` view points per unit
}

/// The glass of one group: the system's layer tree, with our values.
final class SystemGlassLayer: CALayer {
    private let backdrop = SystemGlass.make("CABackdropLayer") ?? CALayer()
    private let shape = SystemGlass.make("CASDFLayer") ?? CALayer()
    private let holder = CALayer()
    private let lights = SystemGlass.make("CASDFLayer") ?? CALayer()
    private let tint = CALayer(), tintInner = CALayer()
    private let tintShape = SystemGlass.make("CASDFLayer") ?? CALayer(), tintClip = SystemGlass.make("CASDFLayer") ?? CALayer()
    // The lens before the glass (Control, Slider) and the edge fringes after it, when the values have them.
    private let lens = SystemGlass.make("CABackdropLayer") ?? CALayer(), lensShape = SystemGlass.make("CASDFLayer") ?? CALayer()
    private let fringe = SystemGlass.make("CABackdropLayer") ?? CALayer(), fringeShape = SystemGlass.make("CASDFLayer") ?? CALayer()
    // Siri's gradient and Monogram's edge, when the values have them: SDF layers through portals of the holder, as the
    // tint's and the highlight's.
    private let contour = SystemGlass.make("CASDFLayer") ?? CALayer(), edge = SystemGlass.make("CASDFLayer") ?? CALayer()
    /// Drawn off screen (an export, CARenderer), where a backdrop-aware filter on an ordinary layer does nothing: the
    /// tint is a backdrop layer of its own under the matrix, cut by the tint's gradient and shape as its mask.
    let offscreen: Bool
    private let tintBackdrop = SystemGlass.make("CABackdropLayer") ?? CALayer(), tintMask = CALayer()
    private var elements: [CALayer] = []
    private var shownValues: [String: GlassValue] = [:]
    private var shownScale: CGFloat = 0
    private var shownGlassScale: CGFloat = 0
    private var shownElements: [GlassElement] = []

    /// `group`: the backdrop group (one capture of what is behind for every backdrop in it); nil = this glass's own, so
    /// it sees other glass below it. The system puts all the glass of a SwiftUI hierarchy in one ("SwiftUI:…").
    init(group: String? = nil, offscreen: Bool = false) {
        self.offscreen = offscreen
        super.init()
        allowsGroupOpacity = false
        setValue(false, forKey: "allowsGroupBlending")
        // One capture of what is behind for all of this glass's backdrops, as SwiftUI's (its "SwiftUI:…" group); each
        // glass its own, so one sees another below it.
        let group = group ?? "vitro.glass.\(UUID().uuidString)"
        for b in [lens, backdrop, fringe] {
            b.allowsGroupOpacity = false
            b.setValue(false, forKey: "allowsGroupBlending")
            b.setValue(true, forKey: "sourceSublayerDefinesBounds")
            b.setValue(true, forKey: "allowsFilteredLuma")
            b.setValue(group, forKey: "groupName")
        }
        lens.name = "@0"
        lensShape.name = "@0"
        lens.addSublayer(lensShape)
        lens.isHidden = true
        addSublayer(lens)
        backdrop.name = "@0"
        shape.name = "@0"
        holder.frame = .zero
        holder.anchorPoint = .zero
        shape.addSublayer(holder)
        backdrop.addSublayer(shape)
        addSublayer(backdrop)
        @discardableResult func portal(into l: CALayer) -> CALayer? {
            guard let portal = SystemGlass.make("CAPortalLayer") else { return nil }
            portal.setValue(holder, forKey: "sourceLayer")
            portal.anchorPoint = .zero
            l.addSublayer(portal)
            return portal
        }
        tint.name = "@1"
        tint.setValue(false, forKey: "allowsGroupBlending")
        tintInner.name = "@0"
        tintShape.name = "@0"
        tintClip.name = "@1"
        tintClip.compositingFilter = "destIn"
        portal(into: tintShape)
        portal(into: tintClip)
        if offscreen {
            tintBackdrop.setValue(false, forKey: "allowsGroupBlending")
            tintMask.addSublayer(tintShape)
            tintMask.addSublayer(tintClip)
            tintBackdrop.mask = tintMask
            tintInner.addSublayer(tintBackdrop)
        } else {
            tintInner.addSublayer(tintShape)
            tintInner.addSublayer(tintClip)
        }
        tint.addSublayer(tintInner)
        tint.isHidden = true
        addSublayer(tint)
        // (The system's order: the tint, Siri's gradient, the content, Monogram's edge, the fringes, the highlight.)
        contour.name = "@4"
        edge.name = "@5"
        for l in [contour, edge] {
            portal(into: l)
            l.isHidden = true
            addSublayer(l)
        }
        fringe.name = "@3"
        fringeShape.name = "@0"
        portal(into: fringeShape)
        // The shape's source stays in the glass's own SDF layer, the lens's is a portal of it. (Moving the source into
        // the lens's SDF layer, as SwiftUI has it, with the glass's a portal of it, crashed the window server,
        // 2026-12-02: do not.)
        portal(into: lensShape)
        fringe.addSublayer(fringeShape)
        fringe.isHidden = true
        addSublayer(fringe)
        lights.name = "@2"
        portal(into: lights)
        addSublayer(lights)
    }
    override convenience init() { self.init(group: nil) }
    override init(layer: Any) { offscreen = (layer as? SystemGlassLayer)?.offscreen ?? false; super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    /// Places the glass: `bounds` the area it may draw in (the shapes and room for their shadows), elements in its
    /// coordinates, `k` view points per scene unit (lengths scale with it).
    /// `glassScale`: the group's Scale (`SystemGlassSettings.scale`): its lengths (rim, blur, shadow, refraction, …)
    /// that many times the system's, as a glass that much smaller seen that much larger; the shapes stay.
    @MainActor func update(frame: CGRect, elements new: [GlassElement], values: [String: GlassValue], k: CGFloat, glassScale: CGFloat = 1) {
        apply(frame: frame, elements: new, values: values, k: k, params: SystemGlassPresets.shared.params, glassScale: glassScale)
    }

    /// `update` on any thread, for a tree of this thread's own (`SystemGlassExport.MacGlassJob`, off screen):
    /// `params` the presets' (`SystemGlassPresets.params`, read on the main thread).
    func apply(frame: CGRect, elements new: [GlassElement], values: [String: GlassValue], k: CGFloat, params: [String: GlassParam],
               glassScale: CGFloat = 1) {
        self.frame = frame
        let b = CGRect(origin: .zero, size: frame.size)
        backdrop.frame = b
        shape.frame = b
        for l in [lights, tint, tintInner, tintShape, tintClip, lens, lensShape, fringe, fringeShape, contour, edge, tintBackdrop, tintMask] { l.frame = b }
        for l in [lights, tintShape, tintClip, lensShape, fringeShape, contour, edge] { for p in l.sublayers ?? [] { p.frame = b } }
        if new != shownElements || k != shownScale {
            while elements.count < new.count {
                let e = SystemGlass.make("CASDFElementLayer") ?? CALayer()
                e.setValue("union", forKey: "operation")
                e.setValue(true, forKey: "hitTestsAsFill")
                e.setValue(values["shape.gradientOvalization"]?.number ?? 0, forKey: "gradientOvalization")
                holder.addSublayer(e)
                elements.append(e)
            }
            while elements.count > new.count { elements.removeLast().removeFromSuperlayer() }
            for (e, el) in zip(elements, new) {
                switch el {
                case .roundedRect(let r, let radius, let continuous):
                    e.setValue("bounds", forKey: "mode")
                    e.contents = nil
                    e.frame = r
                    e.cornerRadius = min(radius, min(r.width, r.height) / 2)
                    e.cornerCurve = continuous ? .continuous : .circular   // (the canvas's shapes: circular, as Rasterizer draws them)
                case .field(let f, let r, let s):
                    e.setValue("contents", forKey: "mode")
                    e.contents = f.image
                    e.frame = r
                    e.cornerRadius = 0
                    // The image's 0 is `range` units outside, 1 as far inside.
                    e.setValue(f.range * s, forKey: "contentsZeroValueDistance")
                    e.setValue(-f.range * s, forKey: "contentsOneValueDistance")
                }
            }
            shownElements = new
        }
        guard values != shownValues || k != shownScale || glassScale != shownGlassScale else { return }
        shownValues = values
        shownScale = k
        shownGlassScale = glassScale
        let lk = Double(k * glassScale)   // lengths: points of the system's glass to the target's units
        func value(_ key: String) -> Any? {
            guard let v = values[key] else { return nil }
            return v.system(scale: (params[key] ?? GlassParam.of(key, values: [])).isLength ? lk : 1)
        }
        if let f = SystemGlass.filter("glassBackground") {
            for (key, _) in values where key.hasPrefix("glass.") { if let v = value(key) { f.setValue(v, forKey: String(key.dropFirst(6))) } }
            f.setValue("@0", forKey: "inputSourceSublayerName")
            backdrop.setValue([f], forKey: "filters")
        }
        backdrop.setValue(values["backdrop.scale"]?.number ?? 0.5, forKey: "scale")
        backdrop.setValue(value("backdrop.marginWidth") ?? 0.5, forKey: "marginWidth")
        backdrop.setValue((values["backdrop.windowServerAware"]?.number ?? 0) != 0, forKey: "windowServerAware")
        for e in elements { e.setValue(values["shape.gradientOvalization"]?.number ?? 0, forKey: "gradientOvalization") }
        shape.setValue(value("shape.smoothness") ?? 8, forKey: "smoothness")
        if let out = SystemGlass.object("CASDFOutputEffect") {
            out.setValue(-10000, forKey: "minimum")
            out.setValue(value("shape.maximum") ?? 1.5, forKey: "maximum")
            shape.setValue(out, forKey: "effect")
        }
        if let h = SystemGlass.object("CASDFKeyFillHighlightEffect") {
            for (key, _) in values where key.hasPrefix("highlight.") && !key.hasPrefix("highlight.filter.") && key != "highlight.opacity" {
                h.setValue(value(key), forKey: String(key.dropFirst(10)))
            }
            lights.setValue(h, forKey: "effect")
            lights.setValue(value("shape.smoothness") ?? 8, forKey: "smoothness")
        }
        if let m = SystemGlass.filter("vibrantColorMatrix") {
            for (key, _) in values where key.hasPrefix("highlight.filter.") { m.setValue(value(key), forKey: String(key.dropFirst(17))) }
            lights.setValue([m], forKey: "filters")
        }
        lights.opacity = Float(values["highlight.opacity"]?.number ?? 0)
        // The lens: what is behind, displaced by the shape's height field (CASDFGlassDisplacementEffect).
        lens.isHidden = values["displacement.inputAmount"] == nil
        if !lens.isHidden {
            if let f = SystemGlass.filter("displacementMap") {
                for (key, _) in values where key.hasPrefix("displacement.input") { f.setValue(value(key), forKey: String(key.dropFirst(13))) }
                f.setValue("@0", forKey: "inputSourceSublayerName")
                lens.setValue([f], forKey: "filters")
            }
            backdropValues(lens, "displacement.backdrop.")
            if let d = SystemGlass.object("CASDFGlassDisplacementEffect") {
                for k in ["height", "curvature", "angle", "maskOffset"] { if let v = value("displacement." + k) { d.setValue(v, forKey: k) } }
                lensShape.setValue(d, forKey: "effect")
            }
            lensShape.setValue(value("shape.smoothness") ?? 8, forKey: "smoothness")
        }
        // The fringes: glassForeground over the glass, its own output distance.
        fringe.isHidden = values["foreground.inputEdgeStart"] == nil && values["foreground.inputAberrationAmount"] == nil
        if !fringe.isHidden {
            if let f = SystemGlass.filter("glassForeground") {
                for (key, _) in values where key.hasPrefix("foreground.input") { f.setValue(value(key), forKey: String(key.dropFirst(11))) }
                f.setValue("@0", forKey: "inputSourceSublayerName")
                fringe.setValue([f], forKey: "filters")
            }
            backdropValues(fringe, "foreground.backdrop.")
            if let out = SystemGlass.object("CASDFOutputEffect") {
                out.setValue(-10000, forKey: "minimum")
                out.setValue(value("foreground.maximum") ?? 1, forKey: "maximum")
                fringeShape.setValue(out, forKey: "effect")
            }
            fringeShape.setValue(value("shape.smoothness") ?? 8, forKey: "smoothness")
        }
        func backdropValues(_ l: CALayer, _ prefix: String) {
            l.setValue(values[prefix + "scale"]?.number ?? 1, forKey: "scale")
            l.setValue(value(prefix + "marginWidth") ?? 0, forKey: "marginWidth")
            l.setValue((values[prefix + "windowServerAware"]?.number ?? 1) != 0, forKey: "windowServerAware")
        }
        // Siri's gradient over the glass.
        contour.isHidden = values["contour.startColor"] == nil
        if !contour.isHidden, let e = SystemGlass.object("CASDFGradientContourEffect") {
            for (key, _) in values where key.hasPrefix("contour.") && key != "contour.opacity" { e.setValue(value(key), forKey: String(key.dropFirst(8))) }
            contour.setValue(e, forKey: "effect")
            contour.setValue(value("shape.smoothness") ?? 8, forKey: "smoothness")
            contour.opacity = Float(values["contour.opacity"]?.number ?? 1)
        }
        // Monogram's edge: its colours at its distances from the edge, under a colour matrix.
        edge.isHidden = values["edge.color0"] == nil
        if !edge.isHidden, let g = SystemGlass.object("CASDFGradientEffect") {
            let n = (0..<16).prefix { values["edge.color\($0)"] != nil }.count
            g.setValue((0..<n).compactMap { value("edge.color\($0)") }, forKey: "colors")
            g.setValue((0..<n).compactMap { value("edge.distance\($0)") }, forKey: "distances")
            g.setValue([CAMediaTimingFunction](), forKey: "interpolations")
            g.setValue((values["edge.premultiplied"]?.number ?? 1) != 0, forKey: "premultiplied")
            edge.setValue(g, forKey: "effect")
            edge.setValue(value("shape.smoothness") ?? 8, forKey: "smoothness")
            if let m = SystemGlass.filter("vibrantColorMatrix") {
                for (key, _) in values where key.hasPrefix("edge.filter.") { m.setValue(value(key), forKey: String(key.dropFirst(12))) }
                edge.setValue([m], forKey: "filters")
            }
        }
        // The tint, as SwiftUI's `.tint`: the gradient white inside, fading out over the last distances; the matrix
        // makes the colour from what is behind.
        tint.isHidden = values["tint.inputColorMatrix"] == nil
        guard !tint.isHidden else { return }
        if let g = SystemGlass.object("CASDFGradientEffect") {
            let white = CGColor(colorSpace: SystemGlass.space, components: [1, 1, 1, 1])!, clear = CGColor(colorSpace: SystemGlass.space, components: [1, 1, 1, 0])!
            g.setValue([white, white, clear], forKey: "colors")
            g.setValue((0..<3).map { i in (value("tint.distance\(i)") as? NSNumber) ?? NSNumber(value: [-1.0, 0, 10][i] * lk) }, forKey: "distances")
            g.setValue([CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(controlPoints: 0.60938, 0.00663, 0.47124, 0.99115)], forKey: "interpolations")
            g.setValue(true, forKey: "premultiplied")
            tintShape.setValue(g, forKey: "effect")
        }
        if let m = SystemGlass.filter("vibrantColorMatrix") {
            m.setValue(value("tint.inputColorMatrix"), forKey: "inputColorMatrix")
            m.setValue(!offscreen, forKey: "inputBackdropAware")
            m.setValue(value("tint.inputClamp") ?? 1, forKey: "inputClamp")
            if offscreen { tintBackdrop.setValue([m], forKey: "filters") } else { tintShape.setValue([m], forKey: "filters") }
        }
        if let fill = SystemGlass.object("CASDFFillEffect") {
            fill.setValue(CGColor(colorSpace: SystemGlass.space, components: [1, 1, 1, 1])!, forKey: "color")
            tintClip.setValue(fill, forKey: "effect")
            tintClip.setValue(value("tint.clipOffset") ?? NSNumber(value: -0.5 * lk), forKey: "effectOffset")
        }
        for l in [tintShape, tintClip] { l.setValue(value("shape.smoothness") ?? 8, forKey: "smoothness") }
    }
}

// MARK: - Distance fields

/// A shape's signed distance, drawn into an image a `contents` SDF element reads: 0.5 on the edge, 0 at `range` units
/// outside, 1 as far inside. Computed exactly (Felzenszwalb's distance transform) from the filled path.
final class SignedDistanceField: Equatable {
    let image: CGImage
    let rect: CGRect      // in scene units, around the path with `range` to spare
    let range: CGFloat
    static func == (a: SignedDistanceField, b: SignedDistanceField) -> Bool { a === b }

    init(image: CGImage, rect: CGRect, range: CGFloat) { self.image = image; self.rect = rect; self.range = range }

    private static var cache: [String: SignedDistanceField] = [:]

    /// The field of a path in scene units (cached by the path's shape: moving it reuses the field).
    static func of(_ path: CGPath, range: CGFloat = 64) -> SignedDistanceField? {
        let box = path.boundingBoxOfPath
        guard box.width > 0, box.height > 0 else { return nil }
        var t = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        guard let local = path.copy(using: &t) else { return nil }
        let key = "\(local.hashValue)|\(box.width)|\(box.height)|\(range)"
        if let f = cache[key] { return f.moved(to: box.origin) }
        let rect = CGRect(origin: .zero, size: box.size).insetBy(dx: -range, dy: -range)
        let ppu = min(2, 2048 / max(rect.width, rect.height))   // pixels per unit
        let w = max(2, Int((rect.width * ppu).rounded(.up))), h = max(2, Int((rect.height * ppu).rounded(.up)))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        // y down, as the scene: the image's first row is the field's top.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: ppu, y: -ppu)
        ctx.translateBy(x: range, y: range)
        ctx.addPath(local)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fillPath()
        guard let data = ctx.data else { return nil }
        let px = data.assumingMemoryBound(to: UInt8.self)
        let n = w * h
        var inside = [Bool](repeating: false, count: n)
        for i in 0..<n { inside[i] = px[i] > 127 }
        let toInside = distances(inside, w, h, to: true), toOutside = distances(inside, w, h, to: false)
        for i in 0..<n {
            // Pixel centres: half a pixel off the edge on either side.
            let d = (inside[i] ? -(toOutside[i] - 0.5) : (toInside[i] - 0.5)) / Double(ppu)
            px[i] = UInt8(max(0, min(255, (0.5 - d / (2 * Double(range))) * 255 + 0.5)))
        }
        guard let image = ctx.makeImage() else { return nil }
        if cache.count > 64 { cache.removeAll() }
        let f = SignedDistanceField(image: image, rect: rect, range: range)
        cache[key] = f
        return f.moved(to: box.origin)
    }

    private func moved(to origin: CGPoint) -> SignedDistanceField {
        SignedDistanceField(image: image, rect: rect.offsetBy(dx: origin.x, dy: origin.y), range: range)
    }

    /// Distance in pixels from each pixel to the nearest pixel that is `inside == to`.
    private static func distances(_ inside: [Bool], _ w: Int, _ h: Int, to target: Bool) -> [Double] {
        let far = 1e12   // (a much larger "infinity" swallows the squares in the sums below)
        var g = [Double](repeating: 0, count: w * h)
        for i in 0..<(w * h) { g[i] = inside[i] == target ? 0 : far }
        let m = max(w, h)
        var f = [Double](repeating: 0, count: m), d = [Double](repeating: 0, count: m)
        var v = [Int](repeating: 0, count: m), z = [Double](repeating: 0, count: m + 1)
        func pass(_ n: Int) {
            var k = 0
            v[0] = 0; z[0] = -.infinity; z[1] = .infinity
            for q in 1..<max(n, 1) {
                var s = ((f[q] + Double(q * q)) - (f[v[k]] + Double(v[k] * v[k]))) / Double(2 * q - 2 * v[k])
                while s <= z[k] {
                    k -= 1
                    s = ((f[q] + Double(q * q)) - (f[v[k]] + Double(v[k] * v[k]))) / Double(2 * q - 2 * v[k])
                }
                k += 1; v[k] = q; z[k] = s; z[k + 1] = .infinity
            }
            k = 0
            for q in 0..<n {
                while z[k + 1] < Double(q) { k += 1 }
                d[q] = Double((q - v[k]) * (q - v[k])) + f[v[k]]
            }
        }
        for x in 0..<w {
            for y in 0..<h { f[y] = g[y * w + x] }
            pass(h)
            for y in 0..<h { g[y * w + x] = d[y] }
        }
        for y in 0..<h {
            for x in 0..<w { f[x] = g[y * w + x] }
            pass(w)
            for x in 0..<w { g[y * w + x] = d[x].squareRoot() }
        }
        return g
    }
}
