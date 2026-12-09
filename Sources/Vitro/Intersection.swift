import AppKit
import SwiftUI

// Intersection layers (2026-11-29): a vector layer whose shape is where two other layers overlap, as Apple draws in
// its own icons to make an overlap read: System Settings puts the spokes ∩ the gear (4.intersection) in the gear's
// group, just above it, plain white, no glass (Dark 0.4, Tinted 0.5), so the overlap shows brighter through the
// translucent spokes; App Store puts the diagonals ∩ the crossbar (1.intersection) above the crossbar, Plus Lighter,
// shown only in Dark; iCloud+ gives each pair of bubbles' overlap a group of its own between theirs (Plus Lighter,
// Plus Darker or glass); Digital Color Meter the dropper ∩ a dot. Each is the two shapes' overlap exactly (IoU 1.00
// at 1024 px, a few antialiased pixels apart). Journal's page fold and SF Symbols' star face are overlaps too.
//
// Made from a layer's context menu (New Layer from Intersection ▸ the layers it overlaps), placed as Settings and
// App Store have it, just above the lower of the two in its group, white and without glass; its blend mode, opacity,
// fill and glass are then the inspector's. Like an edge highlight it follows its sources (`followHighlights`): moving,
// scaling or editing either one carries it along; a source deleted leaves it as plain vector art. In the .icon it is
// an ordinary SVG layer, the link kept in Vitro's own "vitro" entry.

/// The two layers an intersection layer is the overlap of.
struct Intersection: Codable, Equatable, Hashable {
    var sources: [UUID]
}

enum Intersections {
    /// The overlap of two outlines, nil when it is empty (or too small to see: under a square point).
    static func overlap(_ a: CGPath, _ b: CGPath) -> CGPath? {
        let area = a.intersection(b)
        let box = area.boundingBoxOfPath
        guard !area.isEmpty, !box.isNull, box.width * box.height >= 1 else { return nil }
        return area
    }

    static func layer(name: String, sources: [UUID]) -> LayerModel {
        var l = LayerModel(name: name, kind: .vector, x: 0, y: 0)
        l.intersection = Intersection(sources: sources)
        l.glass = false   // Settings' and Digital Color Meter's: the overlap drawn plain over the glass below it
        return l
    }
}

extension SceneDocument {
    /// Adds the layer where `a` and `b` overlap just above the lower of the two (drawn first: an earlier group, or
    /// earlier in the same group), named after both; its id, or nil when they do not overlap.
    mutating func addIntersection(_ a: UUID, _ b: UUID) -> UUID? {
        guard let pa = indices(ofLayer: a), let pb = indices(ofLayer: b), a != b else { return nil }
        let (lower, upper) = (pa.group, pa.layer) < (pb.group, pb.layer) ? (pa, pb) : (pb, pa)
        let below = groups[lower.group].layers[lower.layer], above = groups[upper.group].layers[upper.layer]
        let made = Intersections.layer(name: "\(above.name) ∩ \(below.name)", sources: [below.id, above.id])
        guard let built = highlightLayer(made, in: groups[lower.group]) else { return nil }
        groups[lower.group].layers.insert(built, at: lower.layer + 1)
        return built.id
    }
}

extension Store {
    /// The layers `id` overlaps (an intersection layer can be made with each), front to back as the sidebar lists them.
    /// Edge highlights are left out (they draw only an edge), and so are layers hidden or with no outline.
    func intersectionPartners(_ id: UUID) -> [(id: UUID, name: String)] {
        let doc = document
        guard let (gi, li) = doc.indices(ofLayer: id), let mine = EdgeHighlights.outline(doc.groups[gi].layers[li], in: doc.groups[gi], document: doc)
        else { return [] }
        let box = mine.boundingBoxOfPath
        var out: [(UUID, String)] = []
        for g in doc.groups.reversed() {
            for l in g.layers.reversed() where l.id != id && l.highlight == nil && l.visible && g.visible {
                guard let other = EdgeHighlights.outline(l, in: g, document: doc), other.boundingBoxOfPath.intersects(box),
                      Intersections.overlap(mine, other) != nil else { continue }
                out.append((l.id, l.name))
            }
        }
        return out
    }

    /// New Layer from Intersection: where `a` and `b` overlap, as a layer just above the lower of the two in its group.
    func addIntersection(_ a: UUID, _ b: UUID) {
        var doc = document
        guard let made = doc.addIntersection(a, b), let (gi, _) = doc.indices(ofLayer: made) else { NSSound.beep(); return }
        commitUndo()
        document = doc
        commitUndo()
        expanded.insert(doc.groups[gi].id)
        selection = .layer(made)
    }

    /// Stops following the two layers: the layer keeps its shape as plain vector art.
    func unlinkIntersection(_ id: UUID) {
        editLayer(id) { $0.intersection = nil }
    }
}

/// The inspector's row for an intersection layer: which two layers it follows, and Stop Following.
struct IntersectionRows: View {
    let ids: [UUID]          // several selected: each stops following
    let names: [String]?     // nil: they follow different layers ("Multiple")
    let store: Store

    var body: some View {
        Keyed(names ?? []) {
            PropertyRow("Follows", InspectorIcon(name: "square.on.square.intersection.dashed")) {
                Menu(names?.joined(separator: " ∩ ") ?? "Multiple") {
                    Button("Stop Following") { for id in ids { store.unlinkIntersection(id) } }
                }
                .fixedSize()
            }
            .vitro(.artwork)
        }.equatable()
    }
}
