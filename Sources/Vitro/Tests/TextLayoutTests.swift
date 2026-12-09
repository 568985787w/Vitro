import AppKit
import CoreText
import SwiftUI

extension SelfTest {
    /// `--textcheck T.icon --textout folder`: one line of default type is laid out as before TypeStyle (size and
    /// outline); families, faces, italic (real and slanted), tracking, lines, alignment, underline and strikethrough
    /// change the outline as they should; a text layer's type survives a save; Convert to Shape keeps the outline.
    /// Writes Text.icon (T's canvas, a group of styled texts) and Shapes.icon (them converted) for `vitro render`.
    @MainActor static func runTextCheck(_ input: String, folder: String) {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { fails += 1 } }
        func near(_ a: CGRect, _ b: CGRect, _ e: Double = 1e-6) -> Bool {
            abs(a.minX - b.minX) <= e && abs(a.minY - b.minY) <= e && abs(a.width - b.width) <= e && abs(a.height - b.height) <= e
        }
        let out = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        guard var doc = try? IconFile.read(URL(fileURLWithPath: input)) else { print("textcheck: cannot read \(input)"); exit(3) }

        // One line, default type: as before.
        var same = 0, total = 0, grown = 0
        for text in ["Glass", "Vitro 26", "fjord gy", "Aa", "日本語", ""] {
            for weight in [0, 3, 6, 8] {
                for size in [64.0, 220, 513.5] {
                    let l = LayerModel(name: "T", kind: .text, x: 0, y: 0, text: text, fontSize: size, fontWeight: weight)
                    let old = Rasterizer.textSize(text, font: l.font)
                    let new = l.contentSize
                    var a = Outlines.singleLineTextPath(l)?.boundingBoxOfPath, b = Outlines.textPath(l)?.boundingBoxOfPath
                    // About the box's centre (a box grown for ink past it grows evenly).
                    let cut = a.map { $0.minX < 0 || $0.minY < 0 || $0.maxX > old.width || $0.maxY > old.height } ?? false
                    a = a?.offsetBy(dx: -old.width / 2, dy: -old.height / 2); b = b?.offsetBy(dx: -new.width / 2, dy: -new.height / 2)
                    total += 1
                    if cut { grown += 1 }
                    if (old == new || cut) && ((a == nil && b == nil) || (a != nil && b != nil && near(a!, b!, 1e-4))) { same += 1 }
                    else { print("     differs: \(text.debugDescription) w\(weight) \(size): \(old) → \(new), \(String(describing: a)) → \(String(describing: b))") }
                }
            }
        }
        check(same == total, "one line of default type: outline as before about the centre, box as before unless ink was cut off (\(same)/\(total), \(grown) grown)")

        func layer(_ text: String, _ change: (inout LayerModel) -> Void = { _ in }) -> LayerModel {
            var l = LayerModel(name: text, kind: .text, x: 512, y: 512, text: text, fontSize: 160, fontWeight: 6)
            change(&l)
            return l
        }
        func box(_ l: LayerModel) -> CGRect { TextLayout.layout(l).path?.boundingBoxOfPath ?? .null }
        let plain = layer("Vitro")

        // Fonts.
        check(TextFonts.font(layer("Vitro") { $0.typeFamily = "SF Pro Rounded" }).font.fontName.contains("Rounded"), "SF Pro Rounded")
        check(TextFonts.font(layer("Vitro") { $0.typeFamily = "New York" }).font.fontName.contains("NewYork"), "New York")
        let roundItalic = TextFonts.font(layer("Vitro") { $0.typeFamily = "SF Pro Rounded"; $0.typeItalic = true })
        check(roundItalic.slant, "SF Pro Rounded italic is slanted by hand (it has no italic)")
        let sfItalic = TextFonts.font(layer("Vitro") { $0.fontWeight = 7; $0.typeItalic = true })
        check(!sfItalic.slant && sfItalic.font.fontName.contains("HeavyItalic"), "SF Pro Heavy Italic: \(sfItalic.font.fontName)")
        if !TextFonts.members("Helvetica Neue").isEmpty {
            let bold = TextFonts.font(layer("Vitro") { $0.typeFamily = "Helvetica Neue"; $0.typeFace = "Bold" })
            check(bold.font.fontName == "HelveticaNeue-Bold", "Helvetica Neue Bold: \(bold.font.fontName)")
            let boldItalic = TextFonts.font(layer("Vitro") { $0.typeFamily = "Helvetica Neue"; $0.typeFace = "Bold"; $0.typeItalic = true })
            check(boldItalic.font.fontName == "HelveticaNeue-BoldItalic" && !boldItalic.slant, "Helvetica Neue Bold Italic: \(boldItalic.font.fontName)")
            check(!TextFonts.faces("Helvetica Neue").contains { $0.contains("Italic") }, "the face menu has no italics")
        }
        let missing = layer("Vitro") { $0.typeFamily = "No Such Family 123" }
        check(missing.typeFontMissing && missing.contentSize == plain.contentSize, "a missing family is drawn in SF Pro")

        // Tracking: each gap between letters grows by tracking × size.
        let tracked = layer("Vitro") { $0.typeTracking = 0.1 }
        check(abs(tracked.contentSize.width - plain.contentSize.width - 4 * 16) <= 1.01, "tracking 10%: 4 gaps × 16 wider (\(plain.contentSize.width) → \(tracked.contentSize.width))")
        // Lines.
        let two = layer("Liquid\nGlass")
        let one = layer("Liquid")
        let advance = { (l: LayerModel) in let f = TextFonts.font(l).font; return f.ascender - f.descender + f.leading }
        check(abs(two.contentSize.height - one.contentSize.height - advance(two)) <= 1.01, "two lines: one line height taller")
        let tall = layer("Liquid\nGlass") { $0.typeLineHeight = 1.5 }
        check(abs(tall.contentSize.height - two.contentSize.height - 0.5 * advance(two)) <= 1.01, "line height 1.5")
        let left = layer("Liquid\nGo") { $0.typeAlignment = .left }, right = layer("Liquid\nGo") { $0.typeAlignment = .right }
        let centre = layer("Liquid\nGo")
        func lowest(_ l: LayerModel) -> CGRect {   // the bottom line's glyphs: the part of the outline below the first line
            guard let p = TextLayout.layout(l).path else { return .null }
            let cut = CGPath(rect: CGRect(x: -1000, y: -1000, width: 4000, height: 1000 + advance(l) * 0.6), transform: nil)
            return p.intersection(cut).boundingBoxOfPath
        }
        check(lowest(left).minX < lowest(centre).minX && lowest(centre).minX < lowest(right).minX, "alignment moves the shorter line: left < centre < right")
        check(abs(lowest(right).maxX - box(right).maxX) < 20, "right-aligned lines end together")
        // Marks.
        let under = layer("Vitro") { $0.typeUnderline = true }, strike = layer("Vitro") { $0.typeStrikethrough = true }
        check(PathOps.measure(TextLayout.layout(under).path!).area > PathOps.measure(TextLayout.layout(plain).path!).area * 1.05, "underline adds to the outline")
        check(PathOps.measure(TextLayout.layout(strike).path!).area > PathOps.measure(TextLayout.layout(plain).path!).area * 1.05, "strikethrough adds to the outline")
        check(box(under).minY < box(plain).minY, "underline under the baseline")
        let slanted = layer("Vitro") { $0.typeFamily = "SF Pro Rounded"; $0.typeItalic = true }
        check(box(slanted).maxX > box(layer("Vitro") { $0.typeFamily = "SF Pro Rounded" }).maxX + 10, "hand slant leans right")
        let serif = layer("Serif") { $0.typeFamily = "New York"; $0.typeItalic = true }
        let ink = box(serif)
        check(ink.minX >= 0 && ink.minY >= 0 && ink.maxX <= serif.contentSize.width && ink.maxY <= serif.contentSize.height,
              "New York Italic’s f inside its box (\(ink) in \(serif.contentSize))")

        // The Font menu: every family, each drawn in itself unless it can't show its name.
        let started = CFAbsoluteTimeGetCurrent()
        let entries = TextFonts.familyEntries(current: "SF Pro", missing: false)
        let seconds = CFAbsoluteTimeGetCurrent() - started
        let items = entries.compactMap { e -> NSAttributedString? in if case .item(_, _, let look) = e { return look }; return nil }
        check(items.count >= TextFonts.families.count + TypeStyle.systemFamilies.count, "Font menu: \(items.count) families in \(String(format: "%.2f", seconds)) s")
        func fontName(_ a: NSAttributedString, at i: Int = 0) -> String { (a.attribute(.font, at: i, effectiveRange: nil) as? NSFont)?.fontName ?? "" }
        let rounded = TextFonts.preview("SF Pro Rounded"), helvetica = TextFonts.preview("Helvetica Neue")
        check(fontName(rounded).contains("Rounded") && (TextFonts.members("Helvetica Neue").isEmpty || fontName(helvetica) == "HelveticaNeue"),
              "families drawn in themselves (\(fontName(rounded)), \(fontName(helvetica)))")
        if !TextFonts.members("Webdings").isEmpty {
            let w = TextFonts.preview("Webdings")
            check(fontName(w) != "Webdings" && w.string.hasPrefix("Webdings") && fontName(w, at: w.length - 1) == "Webdings",
                  "a symbol font: its name in the system font, then a sample in it")
        }
        let zapfino = TextFonts.faceEntries("Zapfino")
        if case .item(_, _, let look?)? = zapfino.first, let f = look.attribute(.font, at: 0, effectiveRange: nil) as? NSFont {
            check(f.ascender - f.descender + f.leading <= 20.01, "a tall font is made smaller in the menu (Zapfino at \(String(format: "%.1f", f.pointSize)) pt)")
        }
        check(TextRows.summary(layer("Vitro") { $0.typeFamily = "SF Pro Rounded"; $0.fontWeight = 7 }, mixed: MixedValues()) == "SF Pro Rounded · Heavy · 160 pt",
              "the closed section's summary")

        // Saved and read again.
        var group = GroupModel(name: "Text")
        let colours = [RGBA(r: 0.95, g: 0.3, b: 0.35), RGBA(r: 0.2, g: 0.5, b: 0.95), RGBA(r: 0.25, g: 0.7, b: 0.4), RGBA(r: 0.95, g: 0.65, b: 0.1)]
        var made = [
            layer("Vitro") { $0.y = 230; $0.fontWeight = 8 },
            layer("Liquid\nGlass") { $0.y = 500; $0.typeFamily = "SF Pro Rounded"; $0.fontWeight = 7; $0.typeLineHeight = 0.9; $0.typeAlignment = .left },
            layer("Serif") { $0.y = 760; $0.x = 330; $0.fontSize = 130; $0.typeFamily = "New York"; $0.typeItalic = true; $0.typeUnderline = true },
            layer("WIDE") { $0.y = 760; $0.x = 730; $0.fontSize = 110; $0.typeTracking = 0.2; $0.typeStrikethrough = true; $0.fontWeight = 4 },
        ]
        for i in made.indices { made[i].fill = Fill(kind: .solid, color: colours[i]) }
        group.layers = made
        doc.groups = [group]
        let url = out.appendingPathComponent("Text.icon")
        try? FileManager.default.removeItem(at: url)
        do {
            try IconFile.write(doc, to: url)
            let back = try IconFile.read(url)
            let read = back.groups.first?.layers ?? []
            check(read.map(\.kind) == made.map(\.kind) && read.map(\.typeStyle) == made.map(\.typeStyle) && read.map(\.text) == made.map(\.text),
                  "type survives a save")
            check(zip(read, made).allSatisfy { $0.contentSize == $1.contentSize }, "the same boxes after a save")
        } catch { check(false, "write Text.icon: \(error)") }

        // One line of default type only: `vitro render` it with the build before TypeStyle to compare.
        var plainDoc = doc
        plainDoc.groups = [GroupModel(name: "Plain", layers: [
            layer("Vitro") { $0.y = 260; $0.fontWeight = 8; $0.fill = Fill(kind: .solid, color: colours[0]) },
            layer("Glass") { $0.y = 520; $0.fontWeight = 3; $0.fontSize = 200; $0.fill = Fill(kind: .solid, color: colours[1]) },
            layer("fjord") { $0.y = 780; $0.fontWeight = 0; $0.fontSize = 180; $0.fill = Fill(kind: .solid, color: colours[2]) },
        ])]
        let plainURL = out.appendingPathComponent("Plain.icon")
        try? FileManager.default.removeItem(at: plainURL)
        do { try IconFile.write(plainDoc, to: plainURL) } catch { check(false, "write Plain.icon: \(error)") }

        // Convert to Shape.
        var shapes = doc
        var kept = 0
        for l in made {
            let before = EdgeHighlights.outline(l, in: doc.groups[0], document: doc)!.normalized()
            guard shapes.convertTextToShape(l.id), let (gi, li) = shapes.indices(ofLayer: l.id) else { continue }
            let v = shapes.groups[gi].layers[li]
            let after = EdgeHighlights.outline(v, in: shapes.groups[gi], document: shapes)!.normalized()
            if v.kind == .vector && v.fill == l.fill && near(before.boundingBoxOfPath, after.boundingBoxOfPath, 0.01)
                && abs(PathOps.measure(before).area - PathOps.measure(after).area) < 0.5 { kept += 1 }
            else { print("     \(l.name): \(before.boundingBoxOfPath) → \(after.boundingBoxOfPath)") }
        }
        check(kept == made.count, "Convert to Shape keeps the outline, place, id and fill (\(kept)/\(made.count))")
        let shapesURL = out.appendingPathComponent("Shapes.icon")
        try? FileManager.default.removeItem(at: shapesURL)
        do { try IconFile.write(shapes, to: shapesURL) } catch { check(false, "write Shapes.icon: \(error)") }

        print(fails == 0 ? "textcheck: all passed" : "textcheck: \(fails) failed"); fflush(stdout)
        exit(fails == 0 ? 0 : 1)
    }
}
