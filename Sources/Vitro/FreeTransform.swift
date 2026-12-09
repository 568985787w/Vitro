import AppKit

// Arrange ▸ Free Transform (⌘T, 2026-12-09): a box with handles around the selection on the canvas, as in Pixelmator
// Pro and Photoshop. Dragging inside it moves the selection, a handle scales it, anywhere outside turns it. Return, ⌘T
// again or a double-click inside applies it; Escape puts everything back as it was when the box appeared.
//
// - One layer stretches freely from any of the eight handles; Shift keeps its proportions. A shape or vector layer
//   changes its width and height; an image, SVG or text layer its `stretch` (second round, 2026-12-09: saved as the
//   artwork stretched, Rotation.swift), or its scale when kept in proportion. Several layers and groups scale in
//   proportion, from the four corners (layer and group scale: Icon Composer stores no other). Option scales about the
//   centre; Shift while turning keeps to 15° steps.
// - Snapping (Snap to Guides; Command off, as when moving): the edges a handle moves catch the canvas, other layers and
//   the grid when the box is not turned, with the same guides; a turn catches every 45° within 3°.
// - One layer's box is its drawn part turned with it: turning about that part's centre is how the rotated file turns
//   it (Rotation.swift). Several layers' box is around them all, and they turn about its centre, each by the same
//   angle, along their way round it. A group has no rotation in Icon Composer: with a group selected the box scales and
//   moves only.
// - While a handle is dragged the layers are drawn turned in memory (`LayerRotation.setPreviewing`): no rotated file is
//   written until the drag ends.

struct FreeTransform {
    /// A rectangle turned `angle` degrees clockwise about its centre (canvas units, y down).
    struct Box: Equatable {
        var center: CGPoint
        var half: CGSize
        var angle: Double

        private var turn: CGAffineTransform { CGAffineTransform(rotationAngle: angle * .pi / 180) }
        /// The point at (ux, uy) in the box, each -1…1 from one side to the other.
        func point(_ ux: Double, _ uy: Double) -> CGPoint {
            let p = CGPoint(x: ux * half.width, y: uy * half.height).applying(turn)
            return CGPoint(x: center.x + p.x, y: center.y + p.y)
        }
        /// A canvas point in the box's own unturned coordinates, from its centre.
        func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - center.x, y: p.y - center.y).applying(turn.inverted()) }
        func contains(_ p: CGPoint) -> Bool { let q = local(p); return abs(q.x) <= half.width && abs(q.y) <= half.height }
        var corners: [CGPoint] { [point(-1, -1), point(1, -1), point(1, 1), point(-1, 1)] }
    }

    /// A layer transformed on its own (not in a selected group).
    struct LayerItem {
        var id: UUID
        var center: CGPoint    // the centre of what it draws: what it turns about (canvas units)
        var offset: CGVector   // from its page's centre (its position) to that centre, at its scale now
        var scale: Double
        var width: Double, height: Double, radius: Double
        var rotation: Double   // degrees
        var kind: LayerModel.Kind
        var stretch = CGSize(width: 1, height: 1)
        /// Stretches by its width and height (else by `stretch`).
        var sized: Bool { kind == .shape || kind == .vector }
    }

    struct GroupItem {
        var id: UUID
        var x: Double, y: Double, scale: Double
    }

    let start: SceneDocument
    let layers: [LayerItem]
    let groups: [GroupItem]
    let box: Box
    /// The layers it moves: its own, and those in its groups (what snapping leaves out).
    var movedLayerIDs: Set<UUID> {
        var ids = Set(layers.map(\.id))
        for g in groups { if let gi = start.groupIndex(g.id) { ids.formUnion(start.groups[gi].layers.map(\.id)) } }
        return ids
    }
    /// One layer: stretches from any handle.
    var stretches: Bool { groups.isEmpty && layers.count == 1 }
    /// Layers only: a group has no rotation.
    var turns: Bool { groups.isEmpty }
    /// The handles shown, as (ux, uy): the corners, and the sides' middles when the selection stretches.
    var handles: [(Int, Int)] {
        let corners = [(-1, -1), (1, -1), (1, 1), (-1, 1)]
        return stretches ? corners + [(0, -1), (1, 0), (0, 1), (-1, 0)] : corners
    }

    /// The transform of the selected layers and groups, as the document stands. nil when nothing selected can be
    /// transformed (a ring or edge highlight follows others; the canvas).
    static func begin(_ doc: SceneDocument, layerIDs: [UUID], groupIDs: [UUID]) -> FreeTransform? {
        let groupSet = Set(groupIDs.filter { doc.groupIndex($0) != nil })
        var layers: [LayerItem] = []
        var bounds = CGRect.null
        var turnedBox: Box?
        for id in layerIDs {
            guard let (gi, li) = doc.indices(ofLayer: id), !groupSet.contains(doc.groups[gi].id) else { continue }
            let g = doc.groups[gi], l = g.layers[li]
            guard !l.followsOthers, !layers.contains(where: { $0.id == id }) else { continue }
            // Unturned, at the same place: its page and the part it draws.
            var art = l
            art.rotation = nil
            art.flipped = nil
            art.stretch = nil
            let page = doc.frame(of: art, in: g), drawn = doc.drawnFrame(of: art, in: g)
            guard drawn.width > 0, drawn.height > 0 else { continue }
            let angle = l.rotates ? LayerRotation.normalized(l.rotation ?? 0) : 0
            // Stretched about the drawn part's centre: the box is that part stretched, and the page's centre (the
            // layer's position) stays the same distance from it.
            let st = LayerRotation.rotatable(l) ? LayerRotation.stretch(l) : CGSize(width: 1, height: 1)
            layers.append(LayerItem(id: id, center: CGPoint(x: drawn.midX, y: drawn.midY),
                                    offset: CGVector(dx: drawn.midX - page.midX, dy: drawn.midY - page.midY),
                                    scale: l.scale, width: l.width, height: l.height, radius: l.radius, rotation: angle, kind: l.kind, stretch: st))
            turnedBox = Box(center: CGPoint(x: drawn.midX, y: drawn.midY),
                            half: CGSize(width: drawn.width * st.width / 2, height: drawn.height * st.height / 2), angle: angle)
            bounds = bounds.union(doc.drawnFrame(of: l, in: g))
        }
        var groups: [GroupItem] = []
        for id in groupIDs {
            guard let gi = doc.groupIndex(id), !groups.contains(where: { $0.id == id }) else { continue }
            let g = doc.groups[gi]
            var area = CGRect.null
            for l in g.layers where !l.followsOthers && l.visible { area = area.union(doc.drawnFrame(of: l, in: g)) }   // what it shows
            guard !area.isNull, area.width > 0, area.height > 0 else { continue }
            groups.append(GroupItem(id: id, x: g.x, y: g.y, scale: g.scale != 0 ? g.scale : 1))
            bounds = bounds.union(area)
        }
        guard !layers.isEmpty || !groups.isEmpty, !bounds.isNull, bounds.width > 0, bounds.height > 0 else { return nil }
        let box = groups.isEmpty && layers.count == 1 ? turnedBox!
            : Box(center: CGPoint(x: bounds.midX, y: bounds.midY), half: CGSize(width: bounds.width / 2, height: bounds.height / 2), angle: 0)
        return FreeTransform(start: doc, layers: layers, groups: groups, box: box)
    }

    // MARK: Scaling

    /// Lines to snap to (canvas units) and how near counts.
    struct Snap {
        var x: [CGFloat], y: [CGFloat]
        var threshold: Double
    }

    /// Handle (ux, uy) dragged to `p`: the document and the box then, and the guides it lines up with (`snap`; only
    /// while the box is not turned). `proportional`: Shift (always, for what does not stretch); `fromCentre`: Option.
    func scaled(handle: (Int, Int), to p: CGPoint, proportional: Bool, fromCentre: Bool, snap: Snap? = nil)
        -> (SceneDocument, Box, guides: (x: [CGFloat], y: [CGFloat])) {
        let (ux, uy) = (Double(handle.0), Double(handle.1))
        let q = box.local(p)
        let hw = box.half.width, hh = box.half.height
        let a = fromCentre ? CGPoint.zero : CGPoint(x: -ux * hw, y: -uy * hh)   // what stays put, in the box
        let h = CGPoint(x: ux * hw, y: uy * hh)                                  // the handle, before
        let least = 0.01
        var sx = 1.0, sy = 1.0
        if proportional || !stretches {
            let d = CGPoint(x: h.x - a.x, y: h.y - a.y)
            var s: Double
            if ux != 0 && uy != 0 {
                s = ((q.x - a.x) * d.x + (q.y - a.y) * d.y) / max(d.x * d.x + d.y * d.y, 1e-9)
            } else if ux != 0 {
                s = (q.x - a.x) / d.x
            } else {
                s = (q.y - a.y) / d.y
            }
            s = max(s, least)
            (sx, sy) = (s, s)
        } else {
            if ux != 0 { sx = max((q.x - a.x) / (h.x - a.x), least) }
            if uy != 0 { sy = max((q.y - a.y) / (h.y - a.y), least) }
        }
        // Snapping: the sides that move, onto the nearest line within reach (in proportion: the nearest of either way).
        var guides: (x: [CGFloat], y: [CGFloat]) = ([], [])
        if let snap, abs(box.angle) < 1e-6 {
            let together = proportional || !stretches
            func best(_ sides: [Double], _ a: Double, _ f: Double, _ lines: [CGFloat], _ c: Double) -> (factor: Double, distance: Double)? {
                var found: (Double, Double)?
                for e in sides where abs(e - a) > 1e-9 {
                    for t in lines {
                        let local = Double(t) - c, d = abs(a + f * (e - a) - local), k = (local - a) / (e - a)
                        if d <= snap.threshold, k > least, d < (found?.1 ?? .infinity) { found = (k, d) }
                    }
                }
                return found
            }
            let bx = together || ux != 0 ? best([-hw, hw], a.x, sx, snap.x, box.center.x) : nil
            let by = together || uy != 0 ? best([-hh, hh], a.y, sy, snap.y, box.center.y) : nil
            if together {
                if let k = [bx, by].compactMap({ $0 }).min(by: { $0.distance < $1.distance })?.factor { (sx, sy) = (k, k) }
            } else {
                if let bx { sx = bx.factor }
                if let by { sy = by.factor }
            }
            let x0 = box.center.x + a.x, y0 = box.center.y + a.y
            let xs = [x0 + sx * (-hw - a.x), x0 + sx * (-a.x), x0 + sx * (hw - a.x)]
            let ys = [y0 + sy * (-hh - a.y), y0 + sy * (-a.y), y0 + sy * (hh - a.y)]
            guides.x = Array(Set(snap.x.filter { t in xs.contains { abs($0 - Double(t)) < 0.01 } }))
            guides.y = Array(Set(snap.y.filter { t in ys.contains { abs($0 - Double(t)) < 0.01 } }))
        }
        let turn = CGAffineTransform(rotationAngle: box.angle * .pi / 180)
        let shift = CGPoint(x: a.x * (1 - sx), y: a.y * (1 - sy)).applying(turn)
        let center = CGPoint(x: box.center.x + shift.x, y: box.center.y + shift.y)
        let anchor = { let v = a.applying(turn); return CGPoint(x: box.center.x + v.x, y: box.center.y + v.y) }()
        var doc = start
        if stretches, let item = layers.first, item.sized {
            // Its width and height: the box's sides, turned with it. A corner radius scales with a proportional drag.
            update(&doc, item) { l in
                l.width = item.width * sx
                l.height = item.height * sy
                if sx == sy { l.radius = item.radius * sx }
            }
            place(&doc, item, center: center, offsetScale: 1)
        } else if stretches, let item = layers.first, sx != sy {
            // Out of proportion: stretched along its own sides (the page grows about its centre, so the offset stays).
            update(&doc, item) { l in
                l.stretch = LayerRotation.stretchValue(CGSize(width: item.stretch.width * sx, height: item.stretch.height * sy))
            }
            place(&doc, item, center: center, offsetScale: 1)
        } else {
            let s = sx
            for item in layers {
                let c = CGPoint(x: anchor.x + s * (item.center.x - anchor.x), y: anchor.y + s * (item.center.y - anchor.y))
                update(&doc, item) { $0.scale = item.scale * s }
                place(&doc, item, center: c, offsetScale: s)
            }
            for g in groups {
                // A group's offset is before its scale: the layers' places scale about the anchor with it.
                guard let gi = doc.groupIndex(g.id) else { continue }
                doc.groups[gi].scale = g.scale * s
                doc.groups[gi].x = g.x + (anchor.x - doc.canvasWidth / 2) * (1 - s) / (s * g.scale)
                doc.groups[gi].y = g.y + (anchor.y - doc.canvasHeight / 2) * (1 - s) / (s * g.scale)
            }
        }
        return (doc, Box(center: center, half: CGSize(width: hw * sx, height: hh * sy), angle: box.angle), guides)
    }

    // MARK: Turning

    /// Turned by dragging from `grab` to `p` about the box's centre; `snap` (Shift): to 15° steps (one layer: its angle);
    /// `catches` (Snap to Guides): within 3° of a 45° step, onto it.
    func turned(grab: CGPoint, to p: CGPoint, snap: Bool, catches: Bool = false) -> (SceneDocument, Box) {
        let c = box.center
        var delta = (atan2(p.y - c.y, p.x - c.x) - atan2(grab.y - c.y, grab.x - c.x)) * 180 / .pi
        let base = layers.count == 1 && groups.isEmpty ? layers[0].rotation : 0
        if snap {
            delta = ((base + delta) / 15).rounded() * 15 - base
        } else if catches {
            let step = ((base + delta) / 45).rounded() * 45
            if abs(step - (base + delta)) <= 3 { delta = step - base }
        }
        let turn = CGAffineTransform(rotationAngle: delta * .pi / 180)
        var doc = start
        for item in layers {
            let v = CGPoint(x: item.center.x - c.x, y: item.center.y - c.y).applying(turn)
            update(&doc, item) { l in
                let a = LayerRotation.normalized(item.rotation + delta)
                l.rotation = abs(a) < 1e-9 ? nil : a
            }
            place(&doc, item, center: CGPoint(x: c.x + v.x, y: c.y + v.y), offsetScale: 1)
        }
        return (doc, Box(center: c, half: box.half, angle: LayerRotation.normalized(box.angle + delta)))
    }

    // MARK: Applying

    private func update(_ doc: inout SceneDocument, _ item: LayerItem, _ change: (inout LayerModel) -> Void) {
        guard let (gi, li) = doc.indices(ofLayer: item.id) else { return }
        change(&doc.groups[gi].layers[li])
    }

    /// Puts a layer's drawn centre at `center` (canvas units): its position is its page's centre, `offset` away (an
    /// SVG drawing off its page's centre), which scales with the layer and does not turn (Rotation.swift: the page
    /// grows evenly about its centre and the drawing turns about its own).
    private func place(_ doc: inout SceneDocument, _ item: LayerItem, center: CGPoint, offsetScale: Double) {
        guard let (gi, li) = doc.indices(ofLayer: item.id) else { return }
        let g = doc.groups[gi], s = g.scale != 0 ? g.scale : 1
        let page = CGPoint(x: center.x - item.offset.dx * offsetScale, y: center.y - item.offset.dy * offsetScale)
        // frame(of:): centre = W/2 + (x + g.x − W/2) · g.scale.
        doc.groups[gi].layers[li].x = (page.x - doc.canvasWidth / 2) / s - g.x + doc.canvasWidth / 2
        doc.groups[gi].layers[li].y = (page.y - doc.canvasHeight / 2) / s - g.y + doc.canvasHeight / 2
    }
}

extension Store {
    /// Arrange ▸ Free Transform: something selected that the box can hold.
    var canFreeTransform: Bool {
        FreeTransform.begin(document, layerIDs: selectedLayerIDs, groupIDs: selectedGroupIDs) != nil
    }

    /// ⌘T: the box appears (the canvas draws it and takes the keyboard), or is applied.
    func toggleFreeTransform() {
        if freeTransforming { endFreeTransform(cancel: false); return }
        guard canFreeTransform else { return }
        commitUndo()
        freeTransformStart = document
        freeTransforming = true
    }

    /// The box goes: kept as it is, or (`cancel`, Escape) everything put back as it was when it appeared.
    func endFreeTransform(cancel: Bool) {
        guard freeTransforming else { return }
        LayerRotation.setPreviewing([])
        if cancel, var start = freeTransformStart, start != document {
            start.takePreview(from: document)   // the appearance, light… stay as they are now
            document = start
        }
        commitUndo()
        freeTransformStart = nil
        freeTransforming = false
    }
}
