import AppKit
import SwiftUI

/// sRGB colour stored as plain numbers so scenes stay readable JSON.
struct RGBA: Codable, Equatable, Hashable {
    var r = 1.0, g = 1.0, b = 1.0, a = 1.0

    static let white = RGBA()
    static let black = RGBA(r: 0, g: 0, b: 0)

    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

    var color: Color {
        get { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
        set {
            guard let c = NSColor(newValue).usingColorSpace(.sRGB) else { return }
            self = RGBA(r: c.redComponent, g: c.greenComponent, b: c.blueComponent, a: c.alphaComponent)
        }
    }
}

/// Icon Composer's blend modes, stored as the CGBlendMode value the renderer takes.
enum BlendMode: Int, Codable, CaseIterable, Identifiable {
    case normal = 0, darken = 4, multiply = 1, plusDarker = 26, lighten = 5, screen = 2,
         plusLighter = 27, overlay = 3, softLight = 8, hardLight = 9
    var id: Int { rawValue }
    /// Icon Composer's menu order.
    static let menuOrder: [BlendMode] = [.normal, .darken, .multiply, .plusDarker, .lighten, .screen,
                                         .plusLighter, .overlay, .softLight, .hardLight]
    /// Icon Composer's menu sections (separated by lines).
    static let menuGroups: [[BlendMode]] = [[.normal], [.darken, .multiply, .plusDarker], [.lighten, .screen, .plusLighter],
                                            [.overlay, .softLight, .hardLight]]
    var title: String {
        L { switch self {
        case .normal: "Normal"
        case .darken: "Darken"
        case .multiply: "Multiply"
        case .plusDarker: "Plus Darker"
        case .lighten: "Lighten"
        case .screen: "Screen"
        case .plusLighter: "Plus Lighter"
        case .overlay: "Overlay"
        case .softLight: "Soft Light"
        case .hardLight: "Hard Light"
        } }
    }
}

/// Fill applied to a layer's artwork (or the canvas background).
struct Fill: Codable, Equatable, Hashable {
    enum Kind: String, Codable, CaseIterable {
        case none, automatic, solid, gradient
        case image   // the canvas: a picture behind the icon; a layer: another layer's artwork or a picture (ImageFill.swift)
        case systemLight, systemDark   // Icon Composer's system gradients
        case video   // the canvas: a movie behind the icon, looping (BackgroundVideo.swift). Vitro's own.
    }
    var kind: Kind = .automatic
    var color = RGBA.white
    var color2 = RGBA(r: 0.75, g: 0.75, b: 0.78)   // gradient end (bottom)
    var imagePath = ""                              // .image: a picture file
    /// .image on a layer: the layer whose artwork shows through (instead of `imagePath`). Vitro's own (ImageFill.swift).
    var imageLayer: UUID?
    /// Set for drawing only (`SceneDocument.resolvingImageFills`): the file an image fill draws, and where it lies in the
    /// layer's frame (x, y, width, height in units of the frame, y down).
    var source: String?
    var placement: [Double]?
    var axis: GradientAxis?                          // nil = top to bottom
    /// A layer's gradient with more than two colours, or two not at the ends (GradientStops.swift): Vitro's own, as
    /// icon.json takes exactly two. Sorted by location; `color` and `color2` follow the first and last. nil = the two.
    var stops: [GradientStop]?
    /// Gradient: the first colour is Icon Composer's "Use Automatic Color", derived from the second by the renderer
    /// (icon.json's "automatic-gradient"). nil = false.
    var automaticColor: Bool?
    /// The icon's own fill left Automatic (no fill, "automatic" or "none" in icon.json): drawn as System Light, as Icon
    /// Composer draws it, but it has no colours of its own, so Dark leaves the layers' colours alone (an explicit
    /// System Light gives them its greys; checked with ictool). Only while the kind is still System Light. nil = false.
    var rootAutomatic: Bool?
    /// .video: the movie file.
    var videoPath: String?
    /// .video, set for drawing only (`Store`'s render copy): the movie's time in seconds the frame shows. nil: the
    /// frame the player last showed, else the first.
    var videoTime: Double?

    var isAutomaticGradient: Bool { kind == .gradient && automaticColor == true }
    /// An image fill on a layer, resolved for drawing: the layer is drawn as its shape filled with `source`.
    var drawsImage: Bool { kind == .image && source != nil && placement?.count == 4 }
    var isRootAutomatic: Bool { kind == .systemLight && rootAutomatic == true }

    /// The two colours drawn where the renderer does not derive them itself (layers fused for Crossings, thumbnails, the
    /// inspector's swatch, canvases), top and bottom: `automaticGradient(_:)` of the one colour.
    var drawnColors: (RGBA, RGBA)? {
        guard isAutomaticGradient else { return gradientColors }
        return Self.automaticGradient(color2)
    }

    /// IconRendering's automatic gradient ("Use Automatic Color"), as the renderer derives it (read from its code, with
    /// `ICRRenderingParameters.default.fills.automaticGradient`), top and bottom. In Display P3: the colour's Rec. 709 luma
    /// Y picks a lightening k (Y ≤ 0.25: 0.04, ≤ 0.5: 0.08, ≤ 0.75: 0.15, above: −0.05); each channel moves away from Y
    /// by the saturation boost, c + 0.2 (c − Y), then towards white by k (c + k (1 − c)) or, for a negative k, towards
    /// black (c (1 + k)), and is clamped to 0…1. The new colour is at the top when k > 0 (the colour at the bottom),
    /// at the bottom otherwise. Against the renderer's own render (`--autogradient`, 23 colours and greys): within 0.21
    /// levels on average, 1.1 at most. Before, an approximation from ictool renders (4.2 CIELAB L* lighter or darker,
    /// split at HSL lightness 0.5) was used where the renderer could not be asked, and a render per colour otherwise.
    static func automaticGradient(_ c: RGBA) -> (RGBA, RGBA) {
        let p3 = CGColorSpace(name: CGColorSpace.extendedDisplayP3)!
        guard let k = CGColor(colorSpace: Rasterizer.extendedSRGB, components: [c.r, c.g, c.b, 1])?
                .converted(to: p3, intent: .defaultIntent, options: nil)?.components, k.count >= 3 else { return (c, c) }
        let y = 0.2126 * k[0] + 0.7152 * k[1] + 0.0722 * k[2]
        let lighten = y <= 0.25 ? 0.04 : y <= 0.5 ? 0.08 : y <= 0.75 ? 0.15 : -0.05
        let boost = 0.2
        let o: [CGFloat] = k[0...2].map { v in
            let s = v + boost * (v - y)
            let t = lighten > 0 ? s + lighten * (1 - s) : s * (1 + lighten)
            return min(max(t, 0), 1)
        }
        guard let back = CGColor(colorSpace: p3, components: o + [1])?
                .converted(to: Rasterizer.extendedSRGB, intent: .defaultIntent, options: nil)?.components, back.count >= 3
        else { return (c, c) }
        let made = RGBA(r: back[0], g: back[1], b: back[2], a: c.a)
        return lighten > 0 ? (made, c) : (c, made)
    }

    var title: String {
        L { switch kind {
        case .none: "None"
        case .automatic: "Automatic"
        case .solid: "Solid"
        case .gradient: "Gradient"
        case .image: "Image"
        case .systemLight: "System Light"
        case .systemDark: "System Dark"
        case .video: "Video"
        } }
    }

    /// Icon Composer's System Light and System Dark: vertical greys over the filled area, IconRendering's own
    /// (`ICRRenderingParameters.default.fills`: 255 → 245 and 31 → 15 of 255; measured with ictool before, 0.961 and
    /// 0.123 → 0.059).
    static let systemLightColors = (RGBA(r: 1, g: 1, b: 1), RGBA(r: 245.0 / 255, g: 245.0 / 255, b: 245.0 / 255))
    static let systemDarkColors = (RGBA(r: 31.0 / 255, g: 31.0 / 255, b: 31.0 / 255), RGBA(r: 15.0 / 255, g: 15.0 / 255, b: 15.0 / 255))
    /// The same backgrounds in generation 26, as ictool --design-generation 26 draws them (and as compiled icons carry
    /// them): 1 → 0.925 and 0.192 → 0.078, top to bottom of the icon shape or the layer. For the plate and layer fills
    /// alike (Font Book's, Contacts' and Photo Booth's System Dark layers in Dark, Audio MIDI Setup's).
    static let systemLightColors26 = (RGBA(r: 1, g: 1, b: 1), RGBA(r: 0.925, g: 0.925, b: 0.925))
    static let systemDarkColors26 = (RGBA(r: 0.192, g: 0.192, b: 0.192), RGBA(r: 0.078, g: 0.078, b: 0.078))

    /// The two gradient colours this fill draws with, if it is a gradient of any kind.
    var gradientColors: (RGBA, RGBA)? {
        switch kind {
        case .gradient: automaticColor == true ? drawnColors : (color, color2)
        case .systemLight: Self.systemLightColors
        case .systemDark: Self.systemDarkColors
        default: nil
        }
    }

    /// The same, as the renderer takes them in `generation`: System Light and Dark have their own greys in 26.
    func gradientColors(generation: Int) -> (RGBA, RGBA)? {
        guard generation == 26 else { return gradientColors }
        switch kind {
        case .systemLight: return Self.systemLightColors26
        case .systemDark: return Self.systemDarkColors26
        default: return gradientColors
        }
    }
}

/// Where a gradient runs, in unit coordinates of the filled area (y down), as Icon Composer stores it.
struct GradientAxis: Codable, Equatable, Hashable {
    var x0 = 0.5, y0 = 0.0, x1 = 0.5, y1 = 1.0
}

enum ShadowKind: Int, Codable, CaseIterable {
    case neutral = 3, chromatic = 2, off = 0
    var title: String { L { switch self { case .neutral: "Neutral"; case .chromatic: "Chromatic"; case .off: "Off" } } }
}

/// Icon Composer's Specular menu.
enum SpecularKind: Int, Codable, CaseIterable {
    case off, automatic, inside, outside
    var title: String { L { switch self { case .off: "Off"; case .automatic: "Automatic"; case .inside: "Inside"; case .outside: "Outside" } } }
    /// The renderer's placement, as a compiled icon's (GRCatalog): 0 automatic, 1 inside, 2 outside. Measured
    /// 2026-11-28 on hello.icon's strokes, against ictool: Automatic draws there as Inside, Outside differently; Vitro
    /// sent Outside as 0 (and assumed 0 was the outer rim), so Inside, Outside and Automatic all looked the same.
    var placement: Int {
        switch self {
        case .off, .automatic: 0
        case .inside: 1
        case .outside: 2
        }
    }
}

/// What the canvas shows: Icon Composer's six renditions. Clear and Tinted (Icon Composer's Mono) share one set of
/// per-appearance values; Tinted is drawn in the document's tint colour.
enum Appearance: String, Codable, CaseIterable {
    case `default`, dark
    case clear              // Clear Light (the raw value scenes were saved with)
    case clearDark, tinted, tintedDark
    var title: String {
        L { switch self {
        case .default: "Default"
        case .dark: "Dark"
        case .clear: "Clear Light"
        case .clearDark: "Clear Dark"
        case .tinted: "Tinted Light"
        case .tintedDark: "Tinted Dark"
        } }
    }
    var isDark: Bool { self == .dark || self == .clearDark || self == .tintedDark }
    var isMono: Bool { self != .default && self != .dark }
    var isTinted: Bool { self == .tinted || self == .tintedDark }
    /// The same kind (Clear or Tinted) in light or dark.
    func mono(tinted: Bool, dark: Bool) -> Appearance { tinted ? (dark ? .tintedDark : .tinted) : (dark ? .clearDark : .clear) }
}

/// Which kind of device the icon is previewed on: iPhone, iPad and Mac where they share one design (Icon Composer's
/// "iOS, macOS", a rounded square), iOS or macOS where each has its own or the icon is made for one of them, or Apple
/// Watch (a circle).
enum Platform: String, Codable, CaseIterable {
    case square, iOS, macOS, watch
    var title: String {
        switch self {
        case .square: "iOS, macOS"
        case .iOS: "iOS"
        case .macOS: "macOS"
        case .watch: "watchOS"
        }
    }
    /// icon.json's idioms for values that differ on this platform, the one that counts first (measured with ictool:
    /// "square" is iOS's and macOS's alike; theirs alone count only while "supported-platforms" lists them).
    var idioms: [String] {
        switch self {
        case .square: ["square"]
        case .iOS: ["iOS", "square"]
        case .macOS: ["macOS", "square"]
        case .watch: ["watchOS"]
        }
    }
    var idiom: String { idioms[0] }
    /// The renderer's device class (measured: 5 draws the round watch icon; 0–4 and 6 the rounded square).
    var deviceClass: Int { self == .watch ? 5 : 0 }
}

/// Icon Composer's tint for Tinted: a position on its colour spectrum and a strength (measured from IconComposerFoundation:
/// `RenderingConfiguration.tintLogicalSpectrum`, `tintLogicalAlphaRange` 0.25…1, defaults 0.75 and alpha 0.625).
struct Tint: Codable, Equatable, Hashable {
    var position = 0.75   // 0…1 along `spectrum`
    var strength = 0.5    // 0…1, the renderer's alpha 0.25…1

    /// Red, orange, yellow, green, blue, purple, red: evenly spaced stops, sRGB.
    static let spectrum: [RGBA] = [
        RGBA(r: 1, g: 0.0549, b: 0), RGBA(r: 1, g: 0.6078, b: 0), RGBA(r: 1, g: 0.8314, b: 0), RGBA(r: 0, g: 0.8431, b: 0.1294),
        RGBA(r: 0, g: 0.0275, b: 1), RGBA(r: 0.6314, g: 0, b: 0.949), RGBA(r: 1, g: 0.0549, b: 0),
    ]

    /// The colour at `position` (extended sRGB, may leave 0…1), with the strength as its alpha: what Icon Composer hands
    /// the renderer, which takes it as Display P3 components (see GlassRenderer). The spectrum is interpolated in Oklab
    /// (measured against ictool: sRGB and linear-light mixes came out darker between stops).
    var color: RGBA {
        let p = min(max(position, 0), 1) * Double(Self.spectrum.count - 1)
        let i = min(Int(p), Self.spectrum.count - 2), f = p - Double(i)
        let a = Oklab(Self.spectrum[i]), b = Oklab(Self.spectrum[i + 1])
        var c = Oklab(l: a.l + (b.l - a.l) * f, a: a.a + (b.a - a.a) * f, b: a.b + (b.b - a.b) * f).rgba
        c.a = 0.25 + 0.75 * min(max(strength, 0), 1)
        return c
    }

    var cgColor: CGColor { let c = color; return CGColor(colorSpace: Rasterizer.extendedSRGB, components: [c.r, c.g, c.b, c.a])! }
}

/// Björn Ottosson's Oklab, from and to (extended) sRGB.
struct Oklab {
    var l, a, b: Double

    init(l: Double, a: Double, b: Double) { self.l = l; self.a = a; self.b = b }

    init(_ c: RGBA) {
        func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let r = lin(c.r), g = lin(c.g), bl = lin(c.b)
        let l1 = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * bl)
        let m1 = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * bl)
        let s1 = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * bl)
        l = 0.2104542553 * l1 + 0.7936177850 * m1 - 0.0040720468 * s1
        a = 1.9779984951 * l1 - 2.4285922050 * m1 + 0.4505937099 * s1
        b = 0.0259040371 * l1 + 0.7827717662 * m1 - 0.8086757660 * s1
    }

    var rgba: RGBA {
        let l1 = pow(l + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m1 = pow(l - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s1 = pow(l - 0.0894841775 * a - 1.2914855480 * b, 3)
        func gam(_ v: Double) -> Double { v < 0 ? -gam(-v) : v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        return RGBA(r: gam(4.0767416621 * l1 - 3.3077115913 * m1 + 0.2309699292 * s1),
                    g: gam(-1.2684380046 * l1 + 2.6097574011 * m1 - 0.3413193965 * s1),
                    b: gam(-0.0041960863 * l1 - 0.7034186147 * m1 + 1.7076147010 * s1))
    }
}

/// One piece of artwork. Position is the centre, in canvas units with the origin at the top-left.
struct LayerModel: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case shape, text, image, vector, ring, grid }

    var id = UUID()
    var name: String
    var kind: Kind
    var visible = true
    var opacity = 1.0
    var blendMode = BlendMode.normal
    var fill = Fill()
    var glass = true
    var x: Double
    var y: Double
    var scale = 1.0
    /// Degrees, clockwise on the canvas, about the centre of what the layer draws; nil = none. Icon Composer has no
    /// rotation: a rotated layer is saved as its artwork rotated (Rotation.swift).
    var rotation: Double?
    /// Mirrored left to right about the same centre before it turns (Flip Horizontal; Flip Vertical is this and a half
    /// turn); nil = not. Saved like a rotation, as the artwork flipped (Rotation.swift).
    var flipped: Bool?
    /// Stretched along the layer's own sides (width, height factors) about the same centre, before it flips and turns;
    /// nil = not. Icon Composer scales a layer evenly only: saved like a rotation, as the artwork stretched (Rotation.swift).
    /// Shapes and vector layers change their width and height instead.
    var stretch: CGSize?
    // Content
    var width = 400.0      // shape: size; image: size at scale 1
    var height = 200.0
    var radius = 100.0     // shape: its corners (a rectangle's, a polygon's, a star's)
    var shape: ShapeSpec?    // shape: which (Shapes.swift); nil = a rounded rectangle
    var text = "Glass"
    var fontSize = 220.0
    var fontWeight = 6     // index into LayerModel.weights (the system font's designs)
    var typeStyle: TypeStyle?   // text: family, face, italic, tracking, lines… (TextLayout.swift); nil = the defaults
    var path = ""          // image
    var vector: VectorArt?   // vector (imported SVG paths); optional so older scenes still open
    var ring: RingSpec?      // ring (a concentric ring along the icon's edge, ConcentricRing.swift)
    var grid: BlueprintGridSpec?   // grid (a blueprint grid, BlueprintGrid.swift)
    var highlight: EdgeHighlight?   // vector: an edge highlight following other layers' outlines (EdgeHighlight.swift)
    var intersection: Intersection? // vector: where two other layers overlap, following them (Intersection.swift)
    var icon: IconJSON?      // the layer's entry in the .icon it came from, kept for what Vitro does not edit
    var variants: StyleVariants?   // per-appearance values (Variants.swift); the fields show the current appearance
    /// Icon Composer's "Mirror Assets in Right to Left" ("asset-mirroring"): nil = as its group.
    var mirror: Bool?
    /// Set by `SceneDocument.forPreview` in a right-to-left preview: the artwork is drawn mirrored (see `mirrored(_:in:)`).
    var mirrored: Bool?
    /// Set by `SceneDocument.forPreview` when the document reads untagged SVG colours as Display P3 (`svgDisplayP3`).
    var displayP3: Bool?
    /// An image layer following a file drawn elsewhere (LinkedFiles.swift).
    var link: LayerLink?

    static let weights: [(name: String, weight: NSFont.Weight)] = [
        ("Ultralight", .ultraLight), ("Thin", .thin), ("Light", .light), ("Regular", .regular),
        ("Medium", .medium), ("Semibold", .semibold), ("Bold", .bold), ("Heavy", .heavy), ("Black", .black),
    ]

    var font: NSFont { TextFonts.font(self).font }

    /// Unscaled artwork size in canvas units.
    var contentSize: CGSize {
        switch kind {
        case .text: TextLayout.layout(self).size
        case .ring: ConcentricRing.size(ring?.outline ?? .roundedSquare)
        case .grid: BlueprintGrid.size(grid?.outline ?? .roundedSquare)
        default: CGSize(width: width, height: height)
        }
    }

    var symbol: String {
        switch kind {
        case .shape: shapeKind.symbol   // as the Shape menu's
        case .text: "textformat"
        case .image: "photo"
        case .vector: highlight != nil ? "sparkle" : intersection != nil ? "square.on.square.intersection.dashed" : "scribble.variable"
        case .ring: "circle.circle"
        case .grid: "grid"
        }
    }
}

/// Layers in a group fuse into one piece of glass and share its material (Icon Composer's model).
struct GroupModel: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var visible = true
    // Color
    var opacity = 1.0
    var blendMode = BlendMode.normal
    // Liquid Glass
    var individualLighting = true   // Mode: Individual / Combined
    var specular = SpecularKind.automatic
    var blurOn = false
    var blur = 0.5
    // Icon Composer's initial values (IconComposerFoundation's `Refractivity.initial`, `Translucency.initial`, the group
    // property initializers): refraction off at strength 0.5 and depth 0, translucency on at 0.3, blur off at 0.5,
    // neutral shadow at 0.5, specular on, opacity 1.
    var refractionOn = false
    var refractionStrength = 0.5
    var refractionHeight = 0.0
    var chromaticDispersion: Double?        // Vitro's own (`dispersion`); nil = off, so older scenes still open
    var translucencyOn = true
    var translucency = 0.3
    var translucencyFade: TranslucencyFade?   // optional so scenes saved before it existed still open
    var crossingStyle: CrossingStyle?        // nil = off; optional so older scenes still open
    var crossingGap: Double?                 // canvas units; nil = 2
    var crossingOverrides: [CrossingOverride]?
    var shadow = ShadowKind.neutral
    var shadowOpacity = 0.5
    // Composition
    var x = 0.0      // offset from the layers' own positions
    var y = 0.0
    var scale = 1.0  // around the canvas centre
    var layers: [LayerModel] = []   // bottom to top
    var icon: IconJSON?             // the group's entry in the .icon it came from (without its layers)
    var variants: StyleVariants?    // per-appearance values (Variants.swift); the fields show the current appearance
    /// Icon Composer's "Mirror Assets in Right to Left" ("asset-mirroring"): nil = as the document.
    var mirror: Bool?
    /// Vitro's own, in a scene that is not an icon: drawn with the system's interface glass (SystemGlass.swift) instead of
    /// IconRendering. nil = Icon Glass; the System Glass settings stay when switched back.
    var renderer: GroupRenderer?
    var systemGlass: SystemGlassSettings?
    /// Vitro's own, in a scene that is not an icon: this Icon Glass group's design generation (26 or 27, 0 = effects
    /// off). nil = the scene's. Groups of different generations render as separate parts, one over another
    /// (`SceneDocument.stackParts`). Ignored in an icon, where the generation is the icon's.
    var generation: Int?

    /// How overlapping layers meet (Vitro's addition; Icon Composer draws every layer's own edges: Off).
    /// Edge and Overlap + Edge are folded into Overlap (2026-11-29): a file that has them reads as Overlap, with a gap
    /// when it had one (Edge's own look, the upper stroke's rim in the fused glass, told too little from Overlap's).
    var crossings: CrossingStyle {
        get {
            switch crossingStyle ?? .off {
            case .edge, .overlapEdge: gap > 0 ? .overlapEdge : .overlap
            case let s: s
            }
        }
        set { crossingStyle = newValue == .off ? nil : newValue }
    }
    /// The inspector's choice: Off, Merge or Overlap (with or without a gap).
    var crossingsMenu: CrossingStyle {
        get { crossings == .overlapEdge ? .overlap : crossings }
        set { crossings = newValue == .overlap && crossings == .overlapEdge ? .overlapEdge : newValue }
    }
    /// Overlap's gap cut into the lower stroke: 0 = none (Overlap), more cuts one (stored as Overlap + Edge).
    var overlapGap: Double {
        get { crossings == .overlapEdge ? gap : 0 }
        set {
            guard crossings.splitsGroup else { return }
            if newValue > 0 { gap = newValue; crossings = .overlapEdge } else { crossings = .overlap }
        }
    }
    var gap: Double {
        get { crossingGap ?? 2 }
        set { crossingGap = newValue == 2 ? nil : newValue }
    }
    var overrides: [CrossingOverride] {
        get { crossingOverrides ?? [] }
        set { crossingOverrides = newValue.isEmpty ? nil : newValue }
    }

    /// How much the glass splits colours as it bends what is behind it, 0–1 (Vitro's addition; Icon Composer has none):
    /// red bends by refraction strength × (1 − this), blue by × (1 + this). See `RenderEngine.renderDispersed`.
    var dispersion: Double {
        get { chromaticDispersion ?? 0 }
        set { chromaticDispersion = newValue <= 0 ? nil : min(newValue, 1) }
    }

    /// Direction and range of the translucency fade (Vitro's addition; Icon Composer only has top to bottom).
    var fade: TranslucencyFade {
        get { translucencyFade ?? TranslucencyFade() }
        set { translucencyFade = newValue == TranslucencyFade() ? nil : newValue }
    }
}

struct SceneDocument: Codable, Equatable {
    var canvasWidth = 1920.0
    var canvasHeight = 1080.0
    var background = Fill(kind: .image)   // the canvas root's fill; empty image path = built-in test card
    var groups: [GroupModel] = []          // bottom to top
    // Rendering
    var lightAngle = 0.0       // radians: the renderer's (see `lightBearing`); 0 = the system's default light
    var lightIntensity = 1.0
    var generation = 27        // 26, 27, or 0 = effects disabled
    var appearance = Appearance.default
    var tintSettings: Tint?    // nil = Icon Composer's default tint; a preview setting like `appearance`
    var platformSetting: Platform?   // nil = iOS, macOS together; a preview setting like `appearance`
    var steps = 0x7f8          // GRSteps mask, plus Vitro's own bits (`Steps`)
    /// Vitro's own: in generation 26, add generation 27's refraction (RenderEngine.renderLending). nil = off, and scenes
    /// saved before it existed open with it off. Icon Composer's 26 has no refraction, so this is not written to .icon.
    var refractionFrom27: Bool?
    /// Vitro's own: saving a .icon also writes what Icon Composer cannot show as a group of its own (Residual.swift).
    /// nil = off. Kept in icon.json's top-level "vitro" key.
    var bakeEffects: Bool?
    var icon: IconJSON?        // icon.json's top level (without groups) when the scene came from a .icon
    var variants: StyleVariants?   // the root fill's per-appearance values (Variants.swift)
    /// Icon Composer's "Automatically mirror assets for right-to-left languages" ("implicit-asset-mirroring").
    var mirrorAssets: Bool?
    /// Shows the icon as in a right-to-left language: a preview setting like `appearance`. nil = left to right.
    var rightToLeft: Bool?
    /// Icon Composer's "Use Display P3 if untagged" ("color-space-for-untagged-svg-colors": "display-p3"): colours in
    /// SVG layers without a colour profile are Display P3 values. nil = sRGB, as without the key.
    var svgDisplayP3: Bool?

    var canvas: CGSize { CGSize(width: canvasWidth, height: canvasHeight) }

    /// Render-step bits of Vitro's own, above the renderer's: its glass step (0x200) is refraction and blur together
    /// (off renders exactly as both at 0, measured with --stepcheck), so the Render pane splits it by zeroing one of
    /// them while the step stays on. Both off is stored as the step off, as scenes saved before the split have it.
    enum Steps {
        static let glass = 0x200
        static let refractionOff = 0x10000
        static let blurOff = 0x20000
        static let renderer = 0xffff   // what goes to the renderer
    }

    /// Whether a split glass step (`Steps.refractionOff` or `.blurOff`) is on in a steps mask.
    static func stepOn(_ steps: Int, off bit: Int) -> Bool { steps & Steps.glass != 0 && steps & bit == 0 }

    /// Generation 26 showing generation 27's refraction (see `refractionFrom27`).
    var lends27Refraction: Bool { generation == 26 && refractionFrom27 == true }   // (a stack part's `generation` is its groups')

    /// The generation whose refraction the scene shows: 27 when 26 borrows it.
    var refractionGeneration: Int { lends27Refraction ? 27 : generation }

    /// A group's generation: its own in a scene (`GroupModel.generation`), the document's otherwise.
    func generation(of g: GroupModel) -> Int { icon == nil ? g.generation ?? generation : generation }

    /// The generation whose refraction a group shows (`refractionGeneration` for its own generation).
    func refractionGeneration(of g: GroupModel) -> Int {
        let own = generation(of: g)
        return own == 26 && refractionFrom27 == true ? 27 : own
    }

    /// Whether any group renders in generation 26 (the scene's or a group's own), for the 27 Refraction switch.
    var uses26: Bool { generation == 26 || (icon == nil && groups.contains { $0.generation == 26 && !$0.usesSystemGlass }) }

    /// Whether 27 Refraction would change anything: a visible Icon Glass group in 26 with refraction on.
    var refracts26: Bool { groups.contains { $0.visible && $0.refractionOn && !$0.usesSystemGlass && generation(of: $0) == 26 } }

    var refractionStep: Bool {
        get { Self.stepOn(steps, off: Steps.refractionOff) }
        set { setGlassSteps(refraction: newValue, blur: blurStep) }
    }

    var blurStep: Bool {
        get { Self.stepOn(steps, off: Steps.blurOff) }
        set { setGlassSteps(refraction: refractionStep, blur: newValue) }
    }

    private mutating func setGlassSteps(refraction: Bool, blur: Bool) {
        steps &= ~(Steps.glass | Steps.refractionOff | Steps.blurOff)
        guard refraction || blur else { return }
        steps |= Steps.glass
        if !refraction { steps |= Steps.refractionOff }
        if !blur { steps |= Steps.blurOff }
    }

    /// Icon Composer draws a watch icon on a 1088 pt canvas with the 1024 pt artwork in its middle (measured with
    /// ictool: at 1088 px the artwork is 1:1 and 32 pt in from the edge; its size menu says "Full size (1088pt)").
    static let watchCanvas = 1088.0
    /// How far the artwork sits in from the edge of what the canvas shows (non-zero only for a watch icon).
    var previewInset: Double { icon != nil && platform == .watch ? max(0, (Self.watchCanvas - canvasWidth) / 2) : 0 }
    var previewCanvas: CGSize { CGSize(width: canvasWidth + 2 * previewInset, height: canvasHeight + 2 * previewInset) }

    /// The scene as the canvas shows it: for a watch icon on Icon Composer's larger watch canvas, and in a right-to-left
    /// preview with the mirrored layers marked.
    func forPreview() -> SceneDocument {
        var d = materializingRotations()   // first: an image fill shows its source layer as drawn
        d.resolveImageFills()   // before the watch canvas moves the layers: a picture covers the icon's own canvas
        return d.placedForPreview()
    }

    private func placedForPreview() -> SceneDocument {
        let o = previewInset
        guard o > 0 || rightToLeft == true || svgDisplayP3 == true else { return self }
        var d = self
        d.canvasWidth += 2 * o
        d.canvasHeight += 2 * o
        for gi in d.groups.indices {
            for li in d.groups[gi].layers.indices {
                d.groups[gi].layers[li].x += o
                d.groups[gi].layers[li].y += o
                if mirrored(d.groups[gi].layers[li], in: d.groups[gi]) { d.groups[gi].layers[li].mirrored = true }
                if svgDisplayP3 == true, d.groups[gi].layers[li].kind == .image, Rasterizer.isSVG(d.groups[gi].layers[li].path) {
                    d.groups[gi].layers[li].displayP3 = true
                }
            }
        }
        // Right to left, an edge highlight lies on its sources as they are drawn: rebuilt on them, mirrored or not, and
        // not mirrored itself. Flipping the left-to-right highlight went wrong when it was mirrored and its sources
        // not, or the other way round (Step-by-Step Help's paper with only its groups mirrored: 48% of the area off).
        if rightToLeft == true {
            for gi in d.groups.indices {
                for li in d.groups[gi].layers.indices where d.groups[gi].layers[li].highlight != nil || d.groups[gi].layers[li].intersection != nil {
                    var l = d.groups[gi].layers[li]
                    l.mirrored = nil
                    l.mirror = false
                    if let built = d.highlightLayer(l, in: d.groups[gi]) { l = built }
                    d.groups[gi].layers[li] = l
                }
            }
        }
        return d
    }

    /// Whether a layer's artwork is mirrored in right-to-left languages: its own setting, else its group's, else the
    /// document's (measured with actool: the compiled asset is then Flippable).
    func mirrorable(_ l: LayerModel, in g: GroupModel) -> Bool { l.mirror ?? g.mirror ?? mirrorAssets ?? false }

    /// Whether any layer is mirrored in right-to-left languages: the right-to-left preview shows something only then.
    /// (Checked 2026-11-29 in the iOS 27.2 simulator in Arabic: an icon written with Mirror Assets on shows mirrored on
    /// the Home Screen, the same icon without it does not.)
    var anythingMirrors: Bool { groups.contains { g in g.layers.contains { mirrorable($0, in: g) } } }

    /// Whether the layer's artwork is drawn mirrored now. As the system draws an icon in a right-to-left language
    /// (measured with IconServices, languageDirection 2): the asset's whole page is flipped where the layer stands; its
    /// position, its fill (a gradient keeps its direction) and the lighting stay.
    func mirrored(_ l: LayerModel, in g: GroupModel) -> Bool { l.mirrored == true || (rightToLeft == true && mirrorable(l, in: g)) }
    var platform: Platform {
        get { platformSetting ?? .square }
        set { platformSetting = newValue == .square ? nil : newValue }
    }
    var tint: Tint {
        get { tintSettings ?? Tint() }
        set { tintSettings = newValue == Tint() ? nil : newValue }
    }

    /// File ▸ New Scene: the 1920 × 1080 canvas on System Light, nothing on it.
    static func newScene() -> SceneDocument {
        var doc = SceneDocument()
        doc.background = Fill(kind: .systemLight)
        return doc
    }

    /// The self-tests' scene (and what Vitro opened with until 2026-12-09): a glass capsule over the test card.
    static func starter() -> SceneDocument {
        var doc = SceneDocument()
        doc.groups = [
            GroupModel(name: "Capsule", layers: [
                LayerModel(name: "Capsule", kind: .shape, x: 960, y: 540, width: 900, height: 360, radius: 180),
            ]),
        ]
        doc.groups[0].translucency = 0.8   // the demo scene's look (new groups start at Icon Composer's 0.3)
        return doc
    }

    /// Where a layer ends up on the canvas once its group's offset and scale apply.
    /// Concentric rings (and blueprint grids) stay centred on the canvas at their own size, whatever moves or scales them or their group
    /// (dragging, aligning, distributing, a group's position or scale, Fit to Grid on a group or the canvas): they
    /// follow the icon's edge, which does not move. Their position and scale are set to undo their group's.
    mutating func centreRings() {
        for gi in groups.indices {
            let g = groups[gi]
            for li in g.layers.indices where g.layers[li].kind == .ring || g.layers[li].kind == .grid {
                let x = canvasWidth / 2 - g.x, y = canvasHeight / 2 - g.y, scale = g.scale != 0 ? 1 / g.scale : 1
                if groups[gi].layers[li].x != x { groups[gi].layers[li].x = x }
                if groups[gi].layers[li].y != y { groups[gi].layers[li].y = y }
                if groups[gi].layers[li].scale != scale { groups[gi].layers[li].scale = scale }
            }
        }
    }

    func frame(of layer: LayerModel, in group: GroupModel) -> CGRect {
        let size = LayerRotation.drawnSize(layer)   // a rotated layer: its grown page
        let w = size.width * layer.scale * group.scale, h = size.height * layer.scale * group.scale
        let cx = canvasWidth / 2 + (layer.x + group.x - canvasWidth / 2) * group.scale
        let cy = canvasHeight / 2 + (layer.y + group.y - canvasHeight / 2) * group.scale
        return CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
    }

    /// The part of a layer's frame its artwork covers: an SVG's page is often the whole canvas, so selecting, snapping
    /// and aligning go by what it draws (as Icon Composer places it). Other layers fill their frame.
    func drawnFrame(of layer0: LayerModel, in group: GroupModel) -> CGRect {
        let layer = LayerRotation.materialized(layer0)
        let f = frame(of: layer, in: group)
        // Being transformed (LayerRotation.previewing): what its turned outline covers, as its file would draw it.
        if layer.rotates, let t = LayerRotation.turn(layer) {
            if t.bitmap { return f }
            if let o = Outlines.outline(layer, in: group, document: self)?.path.boundingBoxOfPath, !o.isNull, o.intersects(f) { return o.intersection(f) }
            let u = t.drawnOnGrown
            return CGRect(x: f.minX + u.minX * f.width, y: f.minY + u.minY * f.height, width: u.width * f.width, height: u.height * f.height)
        }
        guard layer.kind == .image, var u = Rasterizer.svgDrawnArea(path: layer.path) else { return f }
        if mirrored(layer, in: group) { u.origin.x = 1 - u.maxX }
        return CGRect(x: f.minX + u.minX * f.width, y: f.minY + u.minY * f.height, width: u.width * f.width, height: u.height * f.height)
    }

    /// Topmost visible layer under a canvas point.
    func layerHit(at point: CGPoint) -> (group: Int, layer: Int)? {
        for gi in groups.indices.reversed() where groups[gi].visible {
            for li in groups[gi].layers.indices.reversed() where groups[gi].layers[li].visible {
                if drawnFrame(of: groups[gi].layers[li], in: groups[gi]).contains(point) { return (gi, li) }
            }
        }
        return nil
    }

    func indices(ofLayer id: UUID) -> (group: Int, layer: Int)? {
        for (gi, group) in groups.enumerated() {
            if let li = group.layers.firstIndex(where: { $0.id == id }) { return (gi, li) }
        }
        return nil
    }

    func groupIndex(_ id: UUID) -> Int? { groups.firstIndex { $0.id == id } }
}

// The light's direction. The renderer's lightAngle (ICRGlobalConfiguration's and the icon layer's), measured 2026-11-29
// with a glass disc turned every 30°: where the light comes from, clockwise from the top, in radians (+45° from the top
// right, −45° from the top left), the same in Design Generation 26 and 27. Exactly 0 is not the top but the system's
// default light: from the top left in 26 (the same to the pixel as −45°), from the top in 27; a millionth off 0 is
// already the top in 26. Icon Composer has no light control and draws with that default.
extension SceneDocument {
    static func defaultLightBearing(generation: Int) -> Double { generation == 26 ? -.pi / 4 : 0 }
    /// Where the light comes from, clockwise from the top (radians), the default resolved.
    var lightBearing: Double { lightAngle == 0 ? Self.defaultLightBearing(generation: generation) : lightAngle }
    /// The renderer's angle for a light from `bearing` (radians clockwise from the top): in −π…π, and never exactly 0,
    /// which would be the default light (from the top left in 26).
    static func lightAngle(bearing: Double) -> Double {
        var a = bearing.truncatingRemainder(dividingBy: 2 * .pi)
        if a > .pi { a -= 2 * .pi }
        if a <= -.pi { a += 2 * .pi }
        return abs(a) < 1e-7 ? 1e-6 : a
    }
}

extension SceneDocument {
    /// A scene has Default and Dark only (2026-12-06): Clear and Tinted are what the system does to icons on the Home
    /// Screen, and nothing draws a scene's controls so (the system's own clear or tinted glass is System Glass's
    /// Diffusion). A scene saved in one, or switched there any way, shows the light or dark it was in.
    mutating func keepSceneAppearance() {
        guard icon == nil, appearance.isMono else { return }
        appearance = appearance.isDark ? .dark : .default
        showCurrent()
    }
}
