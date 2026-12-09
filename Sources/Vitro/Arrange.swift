import AppKit

// Icon Composer's Edit ▸ Copy Style / Paste Style, Arrange ▸ Align / Distribute, Snap to Guides and the icon grid.
//
// Vitro selects one item at a time, so Align and Distribute act on what that item contains or sits in:
// a selected layer aligns to the canvas; a selected group aligns and distributes its own layers among themselves.

/// A copied style: a group's material, or a layer's colour and effects.
enum CopiedStyle {
    case group(GroupModel)
    case layer(LayerModel)

    /// Everything Copy Style carries for a group (not its name, layers, position or crossing flips).
    static func apply(_ s: GroupModel, to g: inout GroupModel) {
        g.opacity = s.opacity
        g.blendMode = s.blendMode
        g.individualLighting = s.individualLighting
        g.specular = s.specular
        g.blurOn = s.blurOn
        g.blur = s.blur
        g.refractionOn = s.refractionOn
        g.refractionStrength = s.refractionStrength
        g.refractionHeight = s.refractionHeight
        g.chromaticDispersion = s.chromaticDispersion
        g.translucencyOn = s.translucencyOn
        g.translucency = s.translucency
        g.translucencyFade = s.translucencyFade
        g.crossingStyle = s.crossingStyle
        g.crossingGap = s.crossingGap
        g.shadow = s.shadow
        g.shadowOpacity = s.shadowOpacity
    }

    static func apply(_ s: LayerModel, to l: inout LayerModel) {
        l.opacity = s.opacity
        l.blendMode = s.blendMode
        l.fill = s.fill
        l.glass = s.glass
    }
}

enum AlignEdge: CaseIterable {
    case left, center, right, top, middle, bottom
    var title: String {
        switch self {
        case .left: "Align Left"
        case .center: "Align Center"
        case .right: "Align Right"
        case .top: "Align Top"
        case .middle: "Align Middle"
        case .bottom: "Align Bottom"
        }
    }
    var horizontal: Bool { self == .left || self == .center || self == .right }
}

enum Distribution: CaseIterable {
    case horizontalSpace, horizontalCenters, verticalSpace, verticalCenters
    var title: String {
        switch self {
        case .horizontalSpace: "Distribute Horizontal Space"
        case .horizontalCenters: "Distribute Horizontal Centers"
        case .verticalSpace: "Distribute Vertical Space"
        case .verticalCenters: "Distribute Vertical Centers"
        }
    }
}

/// Icon Composer's grid line colour (its toolbar menu).
enum GridStyle: String, CaseIterable {
    case light, dark
    var title: String { self == .light ? "Light" : "Dark" }
    var color: CGColor { self == .light ? CGColor(gray: 1, alpha: 0.55) : CGColor(gray: 0, alpha: 0.5) }
}

enum IconGrid {
    /// The square the grid covers: the canvas, or its centred square when the canvas is not square.
    static func square(_ canvas: CGSize) -> CGRect {
        let s = min(canvas.width, canvas.height)
        return CGRect(x: (canvas.width - s) / 2, y: (canvas.height - s) / 2, width: s, height: s)
    }

    /// Icon Composer's app icon grid (its `appicongrid.square` and `appicongrid.circle` artwork in IconComposerKit, read as
    /// SVG): on the 1024 pt artwork, lines every 128 pt from the centre, both diagonals, circles of radius 102, 256 and
    /// 410 pt around the centre. The watch grid (`circle`, for the 1088 pt watch canvas) is the same grid, not scaled:
    /// its lines run across the whole 1088 pt and fall at 32, 160 … 1056, so it also has lines on the artwork's edges.
    /// `unit` is the 1024 pt square in view coordinates; `area` is what the lines cover (the unit square, or the watch
    /// canvas around it). Its lines are 4 pt of the artwork wide (the SVGs' stroke), so they scale with the zoom.
    static let lineWidth = 4.0
    static let radii = [102.0, 256, 410]

    static func path(unit: CGRect, area: CGRect? = nil) -> CGPath {
        let a = area ?? unit
        let p = CGMutablePath(), s = unit.width / 1024
        let step = 128 * s
        // Every 128 pt from the centre, inside the area (its own edges are not lines).
        func positions(_ centre: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> [CGFloat] {
            let n = Int(((centre - lo) / step).rounded(.up)) + 1
            return (-n...n).map { centre + CGFloat($0) * step }.filter { $0 > lo + 0.01 * s && $0 < hi - 0.01 * s }
        }
        for x in positions(unit.midX, a.minX, a.maxX) { p.move(to: CGPoint(x: x, y: a.minY)); p.addLine(to: CGPoint(x: x, y: a.maxY)) }
        for y in positions(unit.midY, a.minY, a.maxY) { p.move(to: CGPoint(x: a.minX, y: y)); p.addLine(to: CGPoint(x: a.maxX, y: y)) }
        p.move(to: CGPoint(x: a.minX, y: a.minY)); p.addLine(to: CGPoint(x: a.maxX, y: a.maxY))
        p.move(to: CGPoint(x: a.maxX, y: a.minY)); p.addLine(to: CGPoint(x: a.minX, y: a.maxY))
        for r in radii {
            let rr = r * s
            p.addEllipse(in: CGRect(x: unit.midX - rr, y: unit.midY - rr, width: 2 * rr, height: 2 * rr))
        }
        return p
    }

    /// Lines a dragged layer can snap to while the grid shows (canvas units).
    static func snapLines(_ canvas: CGSize) -> (x: [CGFloat], y: [CGFloat]) {
        let r = square(canvas)
        let steps = (0...8).map { CGFloat($0) * r.width / 8 }
        return (steps.map { r.minX + $0 }, steps.map { r.minY + $0 })
    }
}

/// Snapping a dragged frame to guides: canvas edges and centre, other layers' edges and centres, grid lines.
enum Snapping {
    struct Result {
        var offset: CGSize          // to add to the frame
        var guidesX: [CGFloat] = [] // vertical guide lines to draw (canvas units)
        var guidesY: [CGFloat] = []
    }

    static func snap(_ frame: CGRect, targetsX: [CGFloat], targetsY: [CGFloat], threshold: CGFloat) -> Result {
        func best(_ edges: [CGFloat], _ targets: [CGFloat]) -> (CGFloat, CGFloat)? {   // (shift, target)
            var found: (CGFloat, CGFloat)?
            for e in edges { for t in targets where abs(t - e) <= threshold && abs(t - e) < abs(found?.0 ?? .infinity) { found = (t - e, t) } }
            return found
        }
        var r = Result(offset: .zero)
        if let (dx, _) = best([frame.minX, frame.midX, frame.maxX], targetsX) {
            r.offset.width = dx
            let moved = frame.offsetBy(dx: dx, dy: 0)
            r.guidesX = Array(Set(targetsX.filter { t in [moved.minX, moved.midX, moved.maxX].contains { abs($0 - t) < 0.01 } }))
        }
        if let (dy, _) = best([frame.minY, frame.midY, frame.maxY], targetsY) {
            r.offset.height = dy
            let moved = frame.offsetBy(dx: 0, dy: dy)
            r.guidesY = Array(Set(targetsY.filter { t in [moved.minY, moved.midY, moved.maxY].contains { abs($0 - t) < 0.01 } }))
        }
        return r
    }
}

extension Store {
    // MARK: Copy Style / Paste Style

    var canCopyStyle: Bool {
        guard !isMultiSelection else { return false }   // a style is copied from one
        switch selection {
        case .group, .layer: return true
        default: return false
        }
    }

    var canPasteStyle: Bool {
        switch (copiedStyle, selection) {
        case (.group?, .group?), (.group?, .layer?), (.layer?, .layer?): true
        default: false
        }
    }

    func copyStyle() {
        switch selection {
        case .group(let id): if let gi = document.groupIndex(id) { copiedStyle = .group(document.groups[gi]) }
        case .layer(let id): if let (gi, li) = document.indices(ofLayer: id) { copiedStyle = .layer(document.groups[gi].layers[li]) }
        default: return
        }
        syncPanels()
    }

    /// A group's style pastes into the selected group (or the selected layer's group); a layer's onto a layer. Several
    /// selected: onto each of them (a group's style onto the selected groups, a layer's onto the selected layers).
    func pasteStyle() {
        if isMultiSelection {
            switch copiedStyle {
            case .group(let s)?: editGroups(selectedGroupIDs) { CopiedStyle.apply(s, to: &$0) }
            case .layer(let s)?: editLayers(selectedLayerIDs) { CopiedStyle.apply(s, to: &$0) }
            case nil: break
            }
            return
        }
        switch (copiedStyle, selection) {
        case (.group(let s)?, _):
            guard let gi = selectedGroupIndex else { return }
            CopiedStyle.apply(s, to: &document.groups[gi])
        case (.layer(let s)?, .layer(let id)?):
            guard let (gi, li) = document.indices(ofLayer: id) else { return }
            CopiedStyle.apply(s, to: &document.groups[gi].layers[li])
        default:
            return
        }
    }

    // MARK: Align and distribute

    var canAlign: Bool {
        switch selection {
        case .layer: true
        case .group(let id): (document.groupIndex(id).map { document.groups[$0].layers.filter(\.visible).count } ?? 0) >= 2
        default: false
        }
    }

    var canDistribute: Bool {
        if case .group(let id) = selection, let gi = document.groupIndex(id) { return document.groups[gi].layers.filter(\.visible).count >= 3 }
        return false
    }

    func align(_ edge: AlignEdge) {
        var doc = document
        func shift(_ f: CGRect, to box: CGRect) -> CGSize {
            switch edge {
            case .left: CGSize(width: box.minX - f.minX, height: 0)
            case .center: CGSize(width: box.midX - f.midX, height: 0)
            case .right: CGSize(width: box.maxX - f.maxX, height: 0)
            case .top: CGSize(width: 0, height: box.minY - f.minY)
            case .middle: CGSize(width: 0, height: box.midY - f.midY)
            case .bottom: CGSize(width: 0, height: box.maxY - f.maxY)
            }
        }
        switch selection {
        case .layer(let id):
            guard let (gi, li) = doc.indices(ofLayer: id) else { return }
            let d = shift(doc.drawnFrame(of: doc.groups[gi].layers[li], in: doc.groups[gi]), to: CGRect(origin: .zero, size: doc.canvas))
            let s = doc.groups[gi].scale
            doc.groups[gi].layers[li].x += d.width / s
            doc.groups[gi].layers[li].y += d.height / s
        case .group(let id):
            guard let gi = doc.groupIndex(id) else { return }
            let g = doc.groups[gi]
            let visible = g.layers.indices.filter { g.layers[$0].visible }
            let box = visible.map { doc.drawnFrame(of: g.layers[$0], in: g) }.reduce(CGRect.null) { $0.union($1) }
            for li in visible {
                let d = shift(doc.drawnFrame(of: g.layers[li], in: g), to: box)
                doc.groups[gi].layers[li].x += d.width / g.scale
                doc.groups[gi].layers[li].y += d.height / g.scale
            }
        default:
            return
        }
        document = doc   // one change, one undo step
    }

    func distribute(_ how: Distribution) {
        guard case .group(let id) = selection, let gi = document.groupIndex(id) else { return }
        var doc = document
        let g = doc.groups[gi]
        let horizontal = how == .horizontalSpace || how == .horizontalCenters
        var items = g.layers.indices.filter { g.layers[$0].visible }.map { ($0, doc.drawnFrame(of: g.layers[$0], in: g)) }
        guard items.count >= 3 else { return }
        items.sort { horizontal ? $0.1.midX < $1.1.midX : $0.1.midY < $1.1.midY }
        let first = items.first!.1, last = items.last!.1
        var targets: [CGFloat] = []   // new min edge (space) or centre (centres) per item, in order
        switch how {
        case .horizontalCenters, .verticalCenters:
            let a = horizontal ? first.midX : first.midY, b = horizontal ? last.midX : last.midY
            targets = items.indices.map { a + (b - a) * CGFloat($0) / CGFloat(items.count - 1) }
        case .horizontalSpace, .verticalSpace:
            let span = horizontal ? last.maxX - first.minX : last.maxY - first.minY
            let sizes = items.map { horizontal ? $0.1.width : $0.1.height }
            let gap = (span - sizes.reduce(0, +)) / CGFloat(items.count - 1)
            var edge = horizontal ? first.minX : first.minY
            for s in sizes { targets.append(edge); edge += s + gap }
        }
        for (k, (li, f)) in items.enumerated() {
            let current: CGFloat = switch how {
            case .horizontalCenters: f.midX
            case .verticalCenters: f.midY
            case .horizontalSpace: f.minX
            case .verticalSpace: f.minY
            }
            let d = targets[k] - current
            if horizontal { doc.groups[gi].layers[li].x += d / g.scale } else { doc.groups[gi].layers[li].y += d / g.scale }
        }
        document = doc
    }

    // MARK: Snapping

    /// Where a layer being dragged should go: `proposed` is its frame at the mouse; returns the offset to apply and
    /// the guides to show. Targets are the canvas edges and centre, every other visible layer's edges and centre,
    /// and while the grid shows its lines and the circles' tangent points.
    func snap(_ proposed: CGRect, dragging id: UUID, threshold: CGFloat) -> Snapping.Result {
        let lines = snapTargets(excluding: [id])
        return Snapping.snap(proposed, targetsX: lines.x, targetsY: lines.y, threshold: threshold)
    }

    /// What a dragged edge or centre snaps to: the canvas's sides and centre, the other visible layers' drawn sides and
    /// centres, and (grid shown) the grid's lines and where its circles touch them.
    func snapTargets(excluding ids: Set<UUID>) -> (x: [CGFloat], y: [CGFloat]) {
        let d = document
        var xs: [CGFloat] = [0, d.canvasWidth / 2, d.canvasWidth], ys: [CGFloat] = [0, d.canvasHeight / 2, d.canvasHeight]
        for g in d.groups where g.visible {
            for l in g.layers where l.visible && !ids.contains(l.id) {
                let f = d.drawnFrame(of: l, in: g)
                xs += [f.minX, f.midX, f.maxX]
                ys += [f.minY, f.midY, f.maxY]
            }
        }
        if showGrid {
            let lines = IconGrid.snapLines(d.canvas), tangents = IconGrid.tangents(d.canvas)
            xs += lines.x + tangents.x   // and where the circles touch their tangents
            ys += lines.y + tangents.y
        }
        return (xs, ys)
    }
}
