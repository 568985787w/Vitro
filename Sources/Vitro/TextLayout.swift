import AppKit
import CoreText
import SwiftUI

/// A text layer's type beyond its size and weight: the font family and face, italic, underline and strikethrough,
/// tracking, and, for several lines, their alignment and line height. Everything here ends up in the glyph outlines
/// (the SVG the .icon keeps), so Icon Composer shows it as Vitro draws it; only Vitro can edit it again (the layer's
/// "vitro" key). nil on a layer = all defaults, so scenes saved before it existed open unchanged.
struct TypeStyle: Codable, Equatable, Hashable {
    /// "" = SF Pro; `TypeStyle.systemFamilies` are the system font's designs; anything else a family installed on the Mac.
    var family = ""
    /// A face of a family that is not the system font's, by its style name ("Condensed Bold"); "" = its regular face.
    /// The system font's designs take `LayerModel.fontWeight` instead.
    var face = ""
    var italic = false
    var underline = false
    var strikethrough = false
    /// Added between letters, as a fraction of the font size (Pixelmator's and Adobe's tracking is this × 1000).
    var tracking = 0.0
    /// Several lines: the distance between baselines, a multiple of the font's own line height.
    var lineHeight = 1.0
    var alignment = TextAlign.center

    init() {}

    init(from decoder: Decoder) throws {   // every key optional, so later additions still read older files
        let c = try decoder.container(keyedBy: CodingKeys.self)
        family = try c.decodeIfPresent(String.self, forKey: .family) ?? ""
        face = try c.decodeIfPresent(String.self, forKey: .face) ?? ""
        italic = try c.decodeIfPresent(Bool.self, forKey: .italic) ?? false
        underline = try c.decodeIfPresent(Bool.self, forKey: .underline) ?? false
        strikethrough = try c.decodeIfPresent(Bool.self, forKey: .strikethrough) ?? false
        tracking = try c.decodeIfPresent(Double.self, forKey: .tracking) ?? 0
        lineHeight = try c.decodeIfPresent(Double.self, forKey: .lineHeight) ?? 1
        alignment = try c.decodeIfPresent(TextAlign.self, forKey: .alignment) ?? .center
    }

    /// The system font's designs, shown first in the family menu.
    static let systemFamilies: [(name: String, design: NSFontDescriptor.SystemDesign)] = [
        ("SF Pro", .default), ("SF Pro Rounded", .rounded), ("New York", .serif), ("SF Mono", .monospaced),
    ]

    static func systemDesign(_ family: String) -> NSFontDescriptor.SystemDesign? {
        family.isEmpty ? .default : systemFamilies.first { $0.name == family }?.design
    }
}

enum TextAlign: String, Codable, CaseIterable, Identifiable {
    case left, center, right
    var id: String { rawValue }
    var symbol: String { switch self { case .left: "text.alignleft"; case .center: "text.aligncenter"; case .right: "text.alignright" } }
    var title: String { switch self { case .left: "Left"; case .center: "Center"; case .right: "Right" } }
}

extension LayerModel {
    private mutating func setType<T>(_ k: WritableKeyPath<TypeStyle, T>, _ v: T) {
        var s = typeStyle ?? TypeStyle()
        s[keyPath: k] = v
        typeStyle = s == TypeStyle() ? nil : s
    }

    var typeFamily: String {
        get { typeStyle?.family ?? "" }
        set {
            var s = typeStyle ?? TypeStyle()
            s.family = newValue == "SF Pro" ? "" : newValue
            s.face = ""   // a face is the old family's
            typeStyle = s == TypeStyle() ? nil : s
        }
    }
    var typeFace: String { get { typeStyle?.face ?? "" } set { setType(\.face, newValue) } }
    var typeItalic: Bool { get { typeStyle?.italic ?? false } set { setType(\.italic, newValue) } }
    var typeUnderline: Bool { get { typeStyle?.underline ?? false } set { setType(\.underline, newValue) } }
    var typeStrikethrough: Bool { get { typeStyle?.strikethrough ?? false } set { setType(\.strikethrough, newValue) } }
    var typeTracking: Double { get { typeStyle?.tracking ?? 0 } set { setType(\.tracking, newValue) } }
    var typeLineHeight: Double { get { typeStyle?.lineHeight ?? 1 } set { setType(\.lineHeight, newValue) } }
    var typeAlignment: TextAlign { get { typeStyle?.alignment ?? .center } set { setType(\.alignment, newValue) } }

    /// The text's lines (Option-Return in the Text field starts one).
    var textLines: [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    /// The family is set but not installed on this Mac: drawn in SF Pro instead.
    var typeFontMissing: Bool {
        let f = typeFamily
        return TypeStyle.systemDesign(f) == nil && TextFonts.members(f).isEmpty
    }
}

/// Fonts for text layers.
enum TextFonts {
    struct Member {
        let postScript: String
        let style: String
        let weight: Double   // −1…1, the font's own weight trait
        let width: Double    // −1…1, 0 = normal
        let italic: Bool
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var membersCache: [String: [Member]] = [:]

    /// A family's faces, as the Mac has them; empty when it is not installed.
    static func members(_ family: String) -> [Member] {
        lock.lock(); defer { lock.unlock() }
        if let m = membersCache[family] { return m }
        var out: [Member] = []
        for m in NSFontManager.shared.availableMembers(ofFontFamily: family) ?? [] {
            guard m.count >= 2, let ps = m[0] as? String, let style = m[1] as? String, let font = NSFont(name: ps, size: 12) else { continue }
            let t = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any] ?? [:]
            out.append(Member(postScript: ps, style: style, weight: (t[.weight] as? NSNumber)?.doubleValue ?? 0,
                              width: (t[.width] as? NSNumber)?.doubleValue ?? 0, italic: font.fontDescriptor.symbolicTraits.contains(.italic)))
        }
        membersCache[family] = out
        return out
    }

    /// The faces a family's face menu offers: its upright ones (Italic is a switch of its own), narrow to wide, light
    /// to heavy.
    static func faces(_ family: String) -> [String] {
        let m = members(family)
        let upright = m.filter { !$0.italic }
        return (upright.isEmpty ? m : upright).sorted { ($0.width, $0.weight) < ($1.width, $1.weight) }.map(\.style)
    }

    static var families: [String] { NSFontManager.shared.availableFontFamilies }

    /// The layer's font, and whether its italic must be slanted by hand (the family has no italic face).
    static func font(_ l: LayerModel) -> (font: NSFont, slant: Bool) {
        let size = l.fontSize
        let weight = LayerModel.weights[min(max(l.fontWeight, 0), LayerModel.weights.count - 1)].weight
        let italic = l.typeItalic
        let family = l.typeFamily
        let all = TypeStyle.systemDesign(family) == nil ? members(family) : []
        if all.isEmpty {   // the system font, one of its designs, or a family this Mac does not have
            let design = TypeStyle.systemDesign(family) ?? .default
            let plain = NSFont.systemFont(ofSize: size, weight: weight)
            guard italic || design != .default else { return (plain, false) }
            var d = plain.fontDescriptor
            if italic {
                d = d.addingAttributes([.traits: [NSFontDescriptor.TraitKey.weight: weight.rawValue,
                                                  NSFontDescriptor.TraitKey.symbolic: NSFontDescriptor.SymbolicTraits.italic.rawValue]])
            }
            if design != .default, let designed = d.withDesign(design) { d = designed }
            guard let f = NSFont(descriptor: d, size: size) else { return (plain, italic) }
            return (f, italic && !f.fontDescriptor.symbolicTraits.contains(.italic))
        }
        let upright = all.filter { !$0.italic }
        let base = upright.first { $0.style == l.typeFace }
            ?? upright.min { (abs($0.width), abs($0.weight)) < (abs($1.width), abs($1.weight)) }
            ?? all[0]
        var pick = base
        var slant = false
        if italic && !base.italic {
            let close = all.filter { $0.italic && abs($0.width - base.width) < 0.01 }
            if let m = close.min(by: { abs($0.weight - base.weight) < abs($1.weight - base.weight) }), abs(m.weight - base.weight) < 0.05 {
                pick = m
            } else {
                slant = true
            }
        }
        return (NSFont(name: pick.postScript, size: size) ?? .systemFont(ofSize: size, weight: weight), slant)
    }
}

/// A text layer laid out: its glyphs (and underline, strikethrough) as one outline in the layer's own unscaled
/// coordinates, y up, and the size of its box. The canvas, the .icon's SVG and every outline use come from this, so
/// they agree. One line with the default type is laid out exactly as before TypeStyle (box = the line's typographic
/// width × ascent + descent, rounded up; baseline at the descent), unless ink reaches past that box.
enum TextLayout {
    struct Result {
        var path: CGPath?   // nil = nothing to draw (spaces only)
        var size: CGSize
    }

    /// Hand-made italic: 12°, as the system's synthesized oblique.
    static let slant = tan(12 * Double.pi / 180)

    private struct Key: Hashable {
        var text: String, size: Double, weight: Int, style: TypeStyle?
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [Key: Result] = [:]

    static func layout(_ l: LayerModel) -> Result {
        let key = Key(text: l.text, size: l.fontSize, weight: l.fontWeight, style: l.typeStyle)
        lock.lock()
        if let r = cache[key] { lock.unlock(); return r }
        lock.unlock()
        let r = make(l)
        lock.lock()
        if cache.count > 256 { cache.removeAll() }
        cache[key] = r
        lock.unlock()
        return r
    }

    private struct Line {
        var line: CTLine
        var width: Double
        var ascent: Double
        var descent: Double
        var empty: Bool
    }

    private static func make(_ l: LayerModel) -> Result {
        let (font, slanted) = TextFonts.font(l)
        let kern = l.typeTracking * l.fontSize
        var attrs: [NSAttributedString.Key: Any] = [.font: font]
        if kern != 0 { attrs[.kern] = kern }
        let lines: [Line] = l.textLines.map { s in
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: s.isEmpty ? " " : s, attributes: attrs))
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            var width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            if kern != 0 { width -= kern }   // the tracking after the last letter
            return Line(line: line, width: max(width, 0), ascent: ascent, descent: descent, empty: s.isEmpty)
        }
        let advance = (font.ascender - font.descender + font.leading) * l.typeLineHeight
        // An empty line measures a space (one line of nothing keeps a box to select) but adds no width among several.
        let widest = lines.count == 1 ? lines[0].width : lines.filter { !$0.empty }.map(\.width).max() ?? 0
        let boxWidth = ceil(widest)
        let first = lines[0], last = lines[lines.count - 1]
        let boxHeight = ceil(max(first.ascent + Double(lines.count - 1) * advance + last.descent, 1))

        let glyphs = CGMutablePath()
        let marks = CGMutablePath()
        let shear = CGAffineTransform(a: 1, b: 0, c: slanted ? slant : 0, d: 1, tx: 0, ty: 0)
        for (i, line) in lines.enumerated() where !line.empty {
            // Baselines measured from the bottom of the box: the last line's sits at its descent (the rounding up of
            // the box's height is left at the top, as a single line always had it).
            let baseline = last.descent + Double(lines.count - 1 - i) * advance
            let room = lines.count == 1 ? 0 : boxWidth - line.width
            let x: Double = switch l.typeAlignment {
            case .left: 0
            case .center: room / 2
            case .right: room
            }
            for run in CTLineGetGlyphRuns(line.line) as! [CTRun] {
                let runAttrs = CTRunGetAttributes(run) as NSDictionary
                let runFont = runAttrs[kCTFontAttributeName] as! CTFont
                let n = CTRunGetGlyphCount(run)
                var ids = [CGGlyph](repeating: 0, count: n), positions = [CGPoint](repeating: .zero, count: n)
                CTRunGetGlyphs(run, CFRange(location: 0, length: n), &ids)
                CTRunGetPositions(run, CFRange(location: 0, length: n), &positions)
                for k in 0..<n {
                    guard let g = CTFontCreatePathForGlyph(runFont, ids[k], nil) else { continue }
                    let t = shear.concatenating(CGAffineTransform(translationX: x + positions[k].x, y: baseline + positions[k].y))
                    glyphs.addPath(g, transform: t)
                }
            }
            if line.width > 0 && (l.typeUnderline || l.typeStrikethrough) {
                let thick = max(font.underlineThickness, l.fontSize * 0.04)
                if l.typeUnderline {
                    marks.addRect(CGRect(x: x, y: baseline + font.underlinePosition - thick / 2, width: line.width, height: thick))
                }
                if l.typeStrikethrough {
                    marks.addRect(CGRect(x: x, y: baseline + font.xHeight / 2 - thick / 2, width: line.width, height: thick))
                }
            }
        }
        var path: CGPath? = glyphs.isEmpty ? nil : glyphs.normalized()
        if !marks.isEmpty { path = path.map { $0.union(marks) } ?? marks.normalized() }
        // Ink past the typographic box (an italic f's hook, a slant, a swash) would be cut off in the bitmap and the
        // SVG: the box grows by as much on both sides, so the text stays where it was about the layer's centre.
        var size = CGSize(width: boxWidth, height: boxHeight)
        if let p = path {
            let ink = p.boundingBoxOfPath
            let mx = ceil(max(0, -ink.minX, ink.maxX - boxWidth)), my = ceil(max(0, -ink.minY, ink.maxY - boxHeight))
            if mx > 0 || my > 0 {
                var t = CGAffineTransform(translationX: mx, y: my)
                path = p.copy(using: &t)
                size = CGSize(width: boxWidth + 2 * mx, height: boxHeight + 2 * my)
            }
        }
        return Result(path: path, size: size)
    }
}

// MARK: - Convert to Shape

extension SceneDocument {
    /// Text layer `id` as a vector layer of its outlines, in its place, with its id (so layers following it still do)
    /// and its style.
    mutating func convertTextToShape(_ id: UUID) -> Bool {
        guard let (gi, li) = indices(ofLayer: id), groups[gi].layers[li].kind == .text else { return false }
        let l = groups[gi].layers[li]
        guard let o = EdgeHighlights.outline(l, in: groups[gi], document: self), PathOps.visible(o) else { return false }
        var notes: [String] = []
        guard var v = vectorLayer(o.normalized(), paint: .white, like: l, in: gi, name: l.name, notes: &notes) else { return false }
        v.id = l.id
        v.typeStyle = nil
        groups[gi].layers[li] = v
        return true
    }
}

extension Store {
    var canConvertTextToShape: Bool {
        !selectedLayerIDs.isEmpty && selectedLayerIDs.allSatisfy { id in
            document.indices(ofLayer: id).map { document.groups[$0.group].layers[$0.layer].kind == .text } ?? false
        }
    }

    /// Text layers as vector layers of their outlines (Arrange ▸ Convert to Shape, the text inspector's button).
    func convertTextToShape() {
        var doc = document
        var changed = false
        for id in selectedLayerIDs where doc.convertTextToShape(id) { changed = true }
        guard changed else { return }
        commitUndo()
        document = doc
        commitUndo()
    }
}

// MARK: - Inspector

/// A text layer's rows: the inspector's Text section, at the top.
struct TextRows: View {
    let l: LayerModel
    let b: LayerBinder
    let store: Store
    var mixed = MixedValues()

    var body: some View {
        let m = mixed
        Keyed([l.text, m("text") ? "mixed" : ""]) {
            PropertyRow("Text", InspectorIcon(name: "textformat")) {
                // Several texts that differ: empty with "Multiple" until typed into, which sets them all.
                TextField("", text: m("text") ? Binding(get: { "" }, set: { v in b(\.text, l.text).wrappedValue = v }) : b(\.text, l.text),
                          prompt: m("text") ? Text("Multiple") : nil, axis: .vertical)
                    .lineLimit(1...6)
                    .multilineTextAlignment(.trailing).frame(maxWidth: 160)
                    .help("Option-Return starts a new line.")
            }
        }.equatable()
        let family = l.typeFamily
        let missing = l.typeFontMissing
        let shownFamily = family.isEmpty ? "SF Pro" : family
        Keyed([family, m("typeFamily") ? "mixed" : ""]) {
            PropertyRow("Font", InspectorIcon(name: "textformat.characters")) {
                FontMenuButton(label: m("typeFamily") ? "Multiple" : missing ? family + " (missing)" : shownFamily,
                               selected: m("typeFamily") ? "" : shownFamily,
                               entries: { TextFonts.familyEntries(current: shownFamily, missing: missing) },
                               choose: { name in
                                   TextFonts.noteRecent(name)
                                   b(\.typeFamily, family).wrappedValue = name
                               })
            }
        }.equatable()
        if missing && !m("typeFamily") {
            Text("“\(family)” isn’t installed on this Mac: the text is drawn in SF Pro.")
                .font(.system(size: 11)).foregroundStyle(.orange)
        }
        let system = TypeStyle.systemDesign(family) != nil || missing
        Keyed([Double(l.fontWeight), l.fontSize, system ? 1 : 0, m("typeFamily") ? 1 : 0, m("fontWeight") ? 1 : 0, m("typeFace") ? 1 : 0, m("fontSize") ? 1 : 0, Double(l.typeFace.hashValue), Double(family.hashValue)]) {
            PropertyRow(system ? "Weight" : "Face", InspectorIcon(name: "textformat.size")) {
                HStack(spacing: 8) {
                    if m("typeFamily") {
                        EmptyView()
                    } else if system {
                        let design = TypeStyle.systemDesign(family) ?? .default
                        let weight = min(max(l.fontWeight, 0), LayerModel.weights.count - 1)
                        FontMenuButton(label: m("fontWeight") ? "Multiple" : LayerModel.weights[weight].name,
                                       selected: m("fontWeight") ? "" : String(weight),
                                       entries: { LayerModel.weights.indices.map { i -> FontMenuEntry in
                                           .styled(LayerModel.weights[i].name, String(i), TextFonts.systemFont(13, LayerModel.weights[i].weight, design))
                                       } },
                                       choose: { b(\.fontWeight, l.fontWeight).wrappedValue = Int($0) ?? l.fontWeight })
                    } else {
                        let face = l.typeFace.isEmpty || !TextFonts.faces(family).contains(l.typeFace) ? TextFonts.defaultFace(family) : l.typeFace
                        FontMenuButton(label: m("typeFace") ? "Multiple" : face,
                                       selected: m("typeFace") ? "" : face,
                                       entries: { TextFonts.faceEntries(family) },
                                       choose: { b(\.typeFace, l.typeFace).wrappedValue = $0 })
                    }
                    NumberField(value: b(\.fontSize, l.fontSize), unit: "pt", factor: 1, range: 4...2000, step: 1)
                        .environment(\.mixedValue, m("fontSize"))
                }
            }
        }.equatable()
        Keyed([l.typeItalic, l.typeUnderline, l.typeStrikethrough, m("typeItalic"), m("typeUnderline"), m("typeStrikethrough")]) {
            PropertyRow("Style", InspectorIcon(name: "bold.italic.underline")) {
                HStack(spacing: 2) {
                    StyleToggle(symbol: "italic", help: "Italic", isOn: b(\.typeItalic, l.typeItalic), mixed: m("typeItalic"))
                    StyleToggle(symbol: "underline", help: "Underline", isOn: b(\.typeUnderline, l.typeUnderline), mixed: m("typeUnderline"))
                    StyleToggle(symbol: "strikethrough", help: "Strikethrough", isOn: b(\.typeStrikethrough, l.typeStrikethrough), mixed: m("typeStrikethrough"))
                }
            }
        }.equatable()
        Keyed([l.typeTracking, m("typeTracking") ? 1 : 0]) {
            PropertyRow("Tracking", InspectorIcon(name: "character.textbox")) {
                NumberField(value: b(\.typeTracking, l.typeTracking), unit: "%", factor: 100, range: -0.5...1, step: 0.005)
                    .environment(\.mixedValue, m("typeTracking"))
            }
        }.equatable()
        if l.textLines.count > 1 || m("text") {
            Keyed([l.typeAlignment.rawValue, m("typeAlignment") ? "mixed" : ""]) {
                PropertyRow("Alignment", InspectorIcon(name: l.typeAlignment.symbol)) {
                    Picker("", selection: b(\.typeAlignment, l.typeAlignment)) {
                        ForEach(TextAlign.allCases) { Image(systemName: $0.symbol).help($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    .opacity(m("typeAlignment") ? 0.5 : 1)
                }
            }.equatable()
            Keyed([l.typeLineHeight, m("typeLineHeight") ? 1 : 0]) {
                PropertyRow("Line Height", InspectorIcon(name: "arrow.up.and.down.text.horizontal")) {
                    NumberField(value: b(\.typeLineHeight, l.typeLineHeight), unit: "", factor: 1, range: 0.5...3, step: 0.05, digits: 2)
                        .environment(\.mixedValue, m("typeLineHeight"))
                }
            }.equatable()
        }
        HStack {
            Spacer()
            Button("Convert to Shape") { store.convertTextToShape() }
                .help("Text can’t be edited afterward")
        }
    }
}

extension TextRows {
    /// The closed Text section's header: "SF Pro Rounded · Heavy · 160 pt".
    static func summary(_ l: LayerModel, mixed m: MixedValues) -> String? {
        if m("typeFamily") { return "Multiple" }
        let family = l.typeFamily.isEmpty ? "SF Pro" : l.typeFamily
        let system = TypeStyle.systemDesign(l.typeFamily) != nil || l.typeFontMissing
        let face = m(system ? "fontWeight" : "typeFace") ? nil
            : system ? LayerModel.weights[min(max(l.fontWeight, 0), LayerModel.weights.count - 1)].name
            : (l.typeFace.isEmpty ? TextFonts.defaultFace(l.typeFamily) : l.typeFace)
        let size = m("fontSize") ? nil : (l.fontSize.rounded() == l.fontSize ? String(Int(l.fontSize)) : String(format: "%.1f", l.fontSize)) + " pt"
        return ([family] + [face, size].compactMap { $0 }).joined(separator: " · ")
    }
}

extension TextFonts {
    /// The face a family's "" stands for: its most regular upright one.
    static func defaultFace(_ family: String) -> String {
        let all = members(family)
        let upright = all.filter { !$0.italic }
        return (upright.isEmpty ? all : upright).min { (abs($0.width), abs($0.weight)) < (abs($1.width), abs($1.weight)) }?.style ?? "Regular"
    }

    static func systemFont(_ size: CGFloat, _ weight: NSFont.Weight, _ design: NSFontDescriptor.SystemDesign) -> NSFont {
        let plain = NSFont.systemFont(ofSize: size, weight: weight)
        guard design != .default, let d = plain.fontDescriptor.withDesign(design) else { return plain }
        return NSFont(descriptor: d, size: size) ?? plain
    }

    // MARK: Recent fonts

    private static let recentKey = "textRecentFonts"
    static let recentCount = 5

    /// The families last chosen in the Font menu, newest first (installed ones and the system font's designs).
    static var recent: [String] {
        (UserDefaults.standard.stringArray(forKey: recentKey) ?? []).filter { TypeStyle.systemDesign($0 == "SF Pro" ? "" : $0) != nil || !members($0).isEmpty }
    }

    static func noteRecent(_ family: String) {
        var r = UserDefaults.standard.stringArray(forKey: recentKey) ?? []
        r.removeAll { $0 == family }
        r.insert(family, at: 0)
        UserDefaults.standard.set(Array(r.prefix(recentCount)), forKey: recentKey)
    }

    // MARK: Menus

    /// The Font menu: recent families, the system font's designs, every family, each in its own font.
    static func familyEntries(current: String, missing: Bool) -> [FontMenuEntry] {
        var out: [FontMenuEntry] = []
        if missing { out += [.item(current + " (missing)", current, nil), .separator] }
        let recent = self.recent
        if !recent.isEmpty {
            out.append(.header("Recent"))
            out += recent.map { .item($0, $0, preview($0)) }
            out.append(.separator)
        }
        out += TypeStyle.systemFamilies.map { .item($0.name, $0.name, preview($0.name)) }
        out.append(.separator)
        out += families.map { .item($0, $0, preview($0)) }
        return out
    }

    /// The Face menu of a family that is not the system font's: its upright faces, each drawn in itself.
    static func faceEntries(_ family: String) -> [FontMenuEntry] {
        let all = members(family)
        let upright = all.filter { !$0.italic }
        return (upright.isEmpty ? all : upright).sorted { ($0.width, $0.weight) < ($1.width, $1.weight) }.map { m in
            .styled(m.style, m.style, NSFont(name: m.postScript, size: 13).map(menuSized))
        }
    }

    /// A font at a size whose line stays within a menu row's height (Zapfino's would be several rows tall).
    private static func menuSized(_ f: NSFont) -> NSFont {
        let line = f.ascender - f.descender + f.leading
        let limit: CGFloat = 20
        return line > limit ? NSFont(descriptor: f.fontDescriptor, size: f.pointSize * limit / line) ?? f : f
    }

    nonisolated(unsafe) private static var previews: [String: NSAttributedString] = [:]

    /// A family's name in the family's own font; when that font can't show its name (a symbol font, a script without
    /// Latin letters), the name in the system font followed by a sample in the font.
    static func preview(_ family: String) -> NSAttributedString {
        if let p = previews[family] { return p }
        let plain = NSFont.menuFont(ofSize: 13)
        var font: NSFont?
        if let design = TypeStyle.systemDesign(family == "SF Pro" ? "" : family) {
            font = systemFont(13, .regular, design)
        } else if let m = members(family).first(where: { $0.style == defaultFace(family) }) ?? members(family).first {
            font = NSFont(name: m.postScript, size: 13)
        }
        let out = NSMutableAttributedString()
        if let f = font.map(menuSized) {
            let ct = f as CTFont
            let symbolic = CTFontGetSymbolicTraits(ct).rawValue & CTFontSymbolicTraits.traitClassMask.rawValue == CTFontStylisticClass.symbolicClass.rawValue
            func covers(_ s: String) -> Bool {
                let chars = Array(s.replacingOccurrences(of: " ", with: "").utf16)
                var glyphs = [CGGlyph](repeating: 0, count: chars.count)
                return !chars.isEmpty && CTFontGetGlyphsForCharacters(ct, chars, &glyphs, chars.count) && !glyphs.contains(0)
            }
            if !symbolic && covers(family) {
                out.append(NSAttributedString(string: family, attributes: [.font: f]))
            } else {
                out.append(NSAttributedString(string: family, attributes: [.font: plain]))
                let sample = covers("Abc") ? "Abc" : nil
                if let sample { out.append(NSAttributedString(string: "   " + sample, attributes: [.font: f, .foregroundColor: NSColor.secondaryLabelColor])) }
            }
        } else {
            out.append(NSAttributedString(string: family, attributes: [.font: plain]))
        }
        previews[family] = out
        return out
    }
}

/// One line of a FontMenuButton's menu.
enum FontMenuEntry {
    case item(String, String, NSAttributedString?)   // title (for typing to jump and VoiceOver), value, how it looks
    case separator
    case header(String)

    static func styled(_ title: String, _ value: String, _ font: NSFont?) -> FontMenuEntry {
        .item(title, value, font.map { NSAttributedString(string: title, attributes: [.font: $0]) })
    }
}

/// AppKit's pop-up button with a menu of fonts drawn in themselves (SwiftUI's Picker draws its items in the menu
/// font). The button shows `label` in the system font, as Pixelmator's; the menu is made when it opens, so the
/// inspector redrawing does not load every font.
struct FontMenuButton: NSViewRepresentable {
    let label: String
    let selected: String
    var maxWidth: CGFloat = 180
    let entries: () -> [FontMenuEntry]
    let choose: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSPopUpButton {
        let b = NSPopUpButton(frame: .zero, pullsDown: false)
        b.autoenablesItems = false
        let menu = NSMenu()
        menu.delegate = context.coordinator
        b.menu = menu
        (b.cell as? NSPopUpButtonCell)?.usesItemFromMenu = false
        b.target = context.coordinator
        b.action = #selector(Coordinator.changed(_:))
        b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        context.coordinator.button = b
        return b
    }

    func updateNSView(_ b: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        if (b.cell as? NSPopUpButtonCell)?.menuItem?.title != label {
            (b.cell as? NSPopUpButtonCell)?.menuItem = NSMenuItem(title: label, action: nil, keyEquivalent: "")
            b.invalidateIntrinsicContentSize()
            b.needsDisplay = true
        }
        b.setAccessibilityValue(label)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
        let text = (label as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]).width
        let width = min(ceil(text) + 38, maxWidth, proposal.width ?? maxWidth)
        return CGSize(width: width, height: nsView.intrinsicContentSize.height)
    }

    final class Coordinator: NSObject, NSMenuDelegate {
        var parent: FontMenuButton?
        weak var button: NSPopUpButton?

        func menuNeedsUpdate(_ menu: NSMenu) {
            guard let p = parent else { return }
            menu.removeAllItems()
            var chosen: NSMenuItem?
            for e in p.entries() {
                switch e {
                case .separator:
                    menu.addItem(.separator())
                case .header(let title):
                    menu.addItem(.sectionHeader(title: title))
                case .item(let title, let value, let look):
                    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                    if let look { item.attributedTitle = look }
                    item.representedObject = value
                    item.isEnabled = true
                    if value == p.selected && chosen == nil { item.state = .on; chosen = item }
                    menu.addItem(item)
                }
            }
            if let chosen { button?.select(chosen) }
        }

        // The menu is made only to be shown: not for every key press looking for a shortcut.
        func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                                  action: UnsafeMutablePointer<Selector?>) -> Bool { false }

        @objc func changed(_ sender: NSPopUpButton) {
            guard let value = sender.selectedItem?.representedObject as? String, value != parent?.selected else { return }
            parent?.choose(value)
        }
    }
}

/// One of the Style row's switches: an SF Symbol button, on or off.
private struct StyleToggle: View {
    let symbol: String
    let help: String
    @Binding var isOn: Bool
    var mixed = false

    var body: some View {
        Toggle(isOn: $isOn) { Image(systemName: symbol).frame(width: 22) }
            .toggleStyle(.button)
            .opacity(mixed ? 0.5 : 1)
            .help(help)
    }
}
