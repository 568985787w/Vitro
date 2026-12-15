import AppKit
import SwiftUI

// Light edits to an SVG image layer's file (2026-12-07, split phase two). The inspector lists the SVG's own colors
// (each one recolored everywhere it is written: attributes, style="", <style> rules, gradient stops) and its elements
// (the units an element split makes: Delete, or Extract to Layer). Each edit writes a new copy of the file, which the
// layer then shows; saving copies it into the icon's Assets beside the original, which stays as it is. Undo goes back
// to the file before.

enum SVGEdit {
    // MARK: Colors

    /// One color the file writes (its alpha aside), in the order it first appears.
    struct PaletteColor: Equatable {
        var color: RGBA     // opaque
        var count: Int
    }

    private static let token = try! NSRegularExpression(pattern:
        #"((?<![\w-])(?:fill|stroke|stop-color|flood-color|lighting-color)\s*[=:]\s*["']?\s*)(#[0-9a-fA-F]{3,8}\b|rgba?\([^)]*\)|color\([^)]*\)|[a-zA-Z]+(?![\w(-]))"#)
    private static let p3 = CGColorSpace(name: CGColorSpace.displayP3)!

    /// A written color: sRGB (opaque), its alpha, and whether it was written as Display P3.
    private static func read(_ value: String) -> (rgb: RGBA, alpha: Double, p3: Bool)? {
        let lower = value.lowercased()
        if ["none", "transparent", "currentcolor", "inherit", "freeze", "remove"].contains(lower) { return nil }
        if lower.hasPrefix("color(") {
            guard lower.hasPrefix("color(display-p3") else { return nil }
            let inside = value.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }
            let n = inside.split(whereSeparator: { $0 == " " || $0 == "/" }).compactMap { Double($0) }
            guard n.count >= 3, let c = CGColor(colorSpace: p3, components: [n[0], n[1], n[2], 1])?
                    .converted(to: Rasterizer.sRGB, intent: .defaultIntent, options: nil)?.components, c.count >= 3 else { return nil }
            return (RGBA(r: Double(c[0]), g: Double(c[1]), b: Double(c[2])), n.count >= 4 ? n[3] : 1, true)
        }
        guard let c = SVGColors.color(value) else { return nil }
        return (RGBA(r: c.r, g: c.g, b: c.b), c.a, false)
    }

    static func same(_ a: RGBA, _ b: RGBA) -> Bool { ICExport.hex(a) == ICExport.hex(b) }

    /// Whether the layer shows its artwork's own colors in some appearance: its fill there is Automatic or None. A
    /// solid, gradient or image fill paints over them.
    static func showsOwnColors(_ l: LayerModel) -> Bool {
        func own(_ f: Fill) -> Bool { f.kind == .automatic || f.kind == .none }
        let base = l.baseValue("fill").flatMap { v -> Fill? in if case .fill(let f) = v { f } else { nil } } ?? l.fill
        return own(base) || (l.variants?.overrides("fill") ?? []).contains { if case .fill(let f) = $0.value { own(f) } else { false } }
    }

    /// The colors an SVG writes, plus black when a drawn shape is black without saying so (the default fill).
    static func palette(_ text: String) -> [PaletteColor] {
        var out: [PaletteColor] = []
        let ns = text as NSString
        for m in token.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let c = read(ns.substring(with: m.range(at: 2))) else { continue }
            if let k = out.firstIndex(where: { same($0.color, c.rgb) }) { out[k].count += 1 } else { out.append(PaletteColor(color: c.rgb, count: 1)) }
        }
        if !out.contains(where: { same($0.color, .black) }), let doc = try? SVGDocument.load(data: Data(text.utf8)),
           doc.shapes.contains(where: { s in s.opacity > 0 && (s.fill.map { same(RGBA(r: $0.r, g: $0.g, b: $0.b), .black) } ?? false) }) {
            out.append(PaletteColor(color: .black, count: 1))
        }
        return out
    }

    /// The text with every color written as `from` (alpha aside) written as `to`, keeping each one's alpha and form
    /// (Display P3 stays P3). `to: nil` maps every color to `all` instead (a layer's solid fill, for merging).
    static func recolored(_ text: String, from: RGBA?, to: RGBA) -> String {
        let ns = text as NSString
        var out = "", last = 0
        for m in token.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let value = ns.substring(with: m.range(at: 2))
            guard let c = read(value), from.map({ same($0, c.rgb) }) ?? true else { continue }
            out += ns.substring(with: NSRange(location: last, length: m.range(at: 2).location - last)) + written(to, alpha: c.alpha, p3: c.p3, like: value)
            last = m.range(at: 2).location + m.range(at: 2).length
        }
        out += ns.substring(from: last)
        // Shapes drawn black by default: the root's fill, which they inherit.
        if from.map({ same($0, .black) }) ?? true, let open = out.range(of: #"<svg\b[^>]*>"#, options: .regularExpression),
           out[open].range(of: #"(?<![\w-])fill\s*="#, options: .regularExpression) == nil {
            let tag = out[open]
            let at = tag.hasSuffix("/>") ? out.index(open.upperBound, offsetBy: -2) : out.index(before: open.upperBound)
            out.insert(contentsOf: " fill=\"\(ICExport.hex(to))\"", at: at)
        }
        return out
    }

    private static func written(_ c: RGBA, alpha: Double, p3 useP3: Bool, like value: String) -> String {
        func n(_ v: Double) -> String { String(format: "%.5f", v) }
        if useP3, let p = CGColor(colorSpace: Rasterizer.sRGB, components: [c.r, c.g, c.b, 1].map { CGFloat($0) })?
            .converted(to: p3, intent: .defaultIntent, options: nil)?.components, p.count >= 3 {
            return "color(display-p3 \(n(Double(p[0]))) \(n(Double(p[1]))) \(n(Double(p[2])))" + (alpha < 1 ? " \(n(alpha)))" : ")")
        }
        let hex = ICExport.hex(c)
        if alpha < 1 {
            if value.hasPrefix("#") { return hex + String(format: "%02X", Int((alpha * 255).rounded())) }
            func b(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
            return "rgba(\(b(c.r)), \(b(c.g)), \(b(c.b)), \(n(alpha)))"
        }
        return hex
    }

    // MARK: Elements

    /// The file's elements as an element split cuts them, bottom to top: name and number.
    static func elements(of path: String) -> [String] {
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(path)|\(modified)"
        lock.lock()
        if let known = cache[key] { lock.unlock(); return known.names }
        lock.unlock()
        var made = (names: [String](), colors: [PaletteColor]())
        if let p = try? SVGSplit.parse(path) {
            made.names = p.units.enumerated().map { p.name($1, number: $0 + 1) }
            made.colors = palette(p.text)
        }
        lock.lock()
        cache[key] = made
        lock.unlock()
        return made.names
    }

    /// The file's palette, cached as `elements(of:)`.
    static func colors(of path: String) -> [PaletteColor] {
        _ = elements(of: path)
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        lock.lock()
        defer { lock.unlock() }
        return cache["\(path)|\(modified)"]?.colors ?? []
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: (names: [String], colors: [PaletteColor])] = [:]

    /// The file without element `k` (of `elements(of:)`).
    static func removing(_ k: Int, from path: String) throws -> URL {
        let p = try SVGSplit.parse(path)
        let units = p.units
        guard units.indices.contains(k) else { throw SVGSplit.Failure(message: "The element no longer exists.") }
        guard units.count > 1 else { throw SVGSplit.Failure(message: "It’s the only element; delete the layer instead.") }
        let r = p.elements[units[k]].start..<p.elements[units[k]].end
        return try write(SVGSplit.removing([r], from: p.bytes), like: path)
    }

    /// Element `k` on its own, and the file without it.
    static func extracting(_ k: Int, from path: String) throws -> (rest: URL, part: URL, name: String) {
        let p = try SVGSplit.parse(path)
        let units = p.units
        guard units.indices.contains(k) else { throw SVGSplit.Failure(message: "The element no longer exists.") }
        guard units.count > 1 else { throw SVGSplit.Failure(message: "It’s the only element; the layer already holds just it.") }
        let ranges = units.map { p.elements[$0].start..<p.elements[$0].end }
        let name = p.name(units[k], number: k + 1)
        let rest = try write(SVGSplit.removing([ranges[k]], from: p.bytes), like: path)
        let part = try write(SVGSplit.removing(ranges.enumerated().filter { $0.offset != k }.map(\.element), from: p.bytes), like: path, suffix: name)
        return (rest, part, name)
    }

    /// Writes an edited copy of `path` as “stem.svg” (or “stem suffix.svg”) in a folder of its own named by content.
    static func write(_ bytes: [UInt8], like path: String, suffix: String? = nil) throws -> URL {
        var stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        if let suffix { stem += " " + String(suffix.map { "/:\\".contains($0) ? "-" : $0 }.prefix(60)) }
        let hash = String(bytes.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }, radix: 16)
        let dir = ImportsFolder.session.appendingPathComponent("Edited", isDirectory: true).appendingPathComponent(hash, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(stem.clipped(to: 250) + ".svg")
        if !FileManager.default.fileExists(atPath: url.path) { try Data(bytes).write(to: url, options: .atomic) }
        return url
    }
}

// MARK: - The document and the app

extension SceneDocument {
    /// Element `k` of SVG image layer `id` as a layer of its own, styled and placed as the layer, just above it (or just
    /// below, for the bottom element); the layer keeps the rest. Returns the new layer's id.
    mutating func extractElement(_ k: Int, of id: UUID) throws -> UUID {
        guard let (gi, li) = indices(ofLayer: id), SVGSplit.splittable(groups[gi].layers[li]) else { throw SVGSplit.Failure(message: "Not an SVG image layer.") }
        var source = groups[gi].layers[li]
        let made = try SVGEdit.extracting(k, from: source.path)
        var part = source
        part.id = UUID()
        part.name = made.name
        part.path = made.part.path
        source.path = made.rest.path
        groups[gi].layers[li] = source
        groups[gi].layers.insert(part, at: k == 0 ? li : li + 1)
        for g in groups.indices {
            for n in groups[g].layers.indices where groups[g].layers[n].highlight?.sources.contains(id) == true {
                groups[g].layers[n].highlight!.sources.append(part.id)
            }
        }
        return part.id
    }
}

extension Store {
    /// Recolors `from` (the color swatch `k` last set) throughout the layer's file. When the file no longer has it (Undo
    /// went back past the swatch's last change), the swatch's color in the file as it is now is recolored instead.
    func recolorSVG(_ id: UUID, from: RGBA, at k: Int, to: RGBA) {
        guard let (gi, li) = document.indices(ofLayer: id) else { return }
        let path = document.groups[gi].layers[li].path
        var from = from
        let now = SVGEdit.colors(of: path)
        if !now.contains(where: { SVGEdit.same($0.color, from) }), now.indices.contains(k) { from = now[k].color }
        guard let text = try? String(contentsOfFile: path, encoding: .utf8),
              let url = try? SVGEdit.write(Array(SVGEdit.recolored(text, from: from, to: to).utf8), like: path) else { NSSound.beep(); return }
        editLayer(id) { $0.path = url.path }
    }

    func deleteSVGElement(_ k: Int, of id: UUID) {
        guard let (gi, li) = document.indices(ofLayer: id) else { return }
        do {
            let url = try SVGEdit.removing(k, from: document.groups[gi].layers[li].path)
            commitUndo()
            editLayer(id) { $0.path = url.path }
            commitUndo()
        } catch { alert("This element can’t be deleted.", error) }
    }

    func extractSVGElement(_ k: Int, of id: UUID) {
        var doc = document
        do {
            let made = try doc.extractElement(k, of: id)
            commitUndo()
            document = doc
            commitUndo()
            select([.layer(made)], primary: .layer(made))
        } catch { alert("This element can’t be extracted.", error) }
    }

    func alert(_ message: String, _ error: Error) {
        let a = NSAlert()
        a.messageText = message
        a.informativeText = error.localizedDescription
        a.runModal()
    }
}

/// The inspector's rows for an SVG image layer's own content: its colors and its elements.
struct SVGContentRows: View {
    let id: UUID
    let path: String
    /// The layer's fill leaves the artwork's colors showing in some appearance (`SVGEdit.showsOwnColors`).
    let showsColors: Bool
    let store: Store

    var body: some View {
        let colors = showsColors ? SVGEdit.colors(of: path) : []
        let elements = SVGEdit.elements(of: path)
        if !colors.isEmpty {
            PropertyRow("Colors", InspectorIcon(name: "paintpalette")) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(22), spacing: 6), count: 6), alignment: .leading, spacing: 6) {
                    ForEach(Array(colors.prefix(24).enumerated()), id: \.offset) { k, c in
                        SVGColorSwatch(color: c.color) { from, to in store.recolorSVG(id, from: from, at: k, to: to) }
                    }
                }
                .help("Click a color to change it throughout the file")
            }
        }
        if elements.count > 1 {
            PropertyRow("Elements", InspectorIcon(name: "square.3.layers.3d")) {
                Menu("\(elements.count) Elements") {
                    ForEach(Array(elements.enumerated().reversed()), id: \.offset) { k, name in
                        Menu(name) {
                            Button("Extract to Layer") { store.extractSVGElement(k, of: id) }
                            Button("Delete") { store.deleteSVGElement(k, of: id) }
                        }
                    }
                }
                .fixedSize()
            }
        }
    }
}

/// A small swatch for one of an SVG's colors; the Colors panel recolors it as it changes.
struct SVGColorSwatch: View {
    let color: RGBA
    let change: (RGBA, RGBA) -> Void
    @State private var id = UUID()
    @ObservedObject private var link = ColorPanelLink.shared

    var body: some View {
        Button {
            var current = color
            link.open(id, color: color) { c in
                let to = RGBA(r: c.r, g: c.g, b: c.b)
                change(current, to)
                current = to
            }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(color.color)
                RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
                if link.active == id { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2.5).padding(-2.5) }
            }
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(ICExport.hex(color))
        .help(ICExport.hex(color))
    }
}
