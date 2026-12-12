import Foundation

// Align, Distribute, Flip and Rotate on the document, for the Arrange menu (Arrange.swift, Rotation.swift) and the command
// line (CLIArrange.swift). Everything is measured on the canvas by what the layers draw, so layers of groups with
// different positions and scales line up too.

extension SceneDocument {
    /// What the layers draw, together, in canvas units.
    func drawnBox(_ ids: [UUID]) -> CGRect {
        ids.compactMap(indices(ofLayer:)).map { drawnFrame(of: groups[$0.group].layers[$0.layer], in: groups[$0.group]) }.reduce(.null) { $0.union($1) }
    }

    /// The point a layer turns and flips about: the center of what it draws unturned. Turning leaves it where it is.
    func turningPoint(_ id: UUID) -> CGPoint? {
        guard let (gi, li) = indices(ofLayer: id) else { return nil }
        var l = groups[gi].layers[li]
        l.rotation = nil
        l.flipped = nil
        l.stretch = nil   // (stretched about the same point)
        let f = drawnFrame(of: l, in: groups[gi])
        return CGPoint(x: f.midX, y: f.midY)
    }

    /// Moves a layer by a distance on the canvas.
    mutating func shift(_ id: UUID, by d: CGSize) {
        guard let (gi, li) = indices(ofLayer: id) else { return }
        let s = groups[gi].scale != 0 ? groups[gi].scale : 1
        groups[gi].layers[li].x += d.width / s
        groups[gi].layers[li].y += d.height / s
    }

    /// Each layer's edge (or center) on that of `box`; `together`, the layers keep their arrangement and move as one.
    mutating func align(_ ids: [UUID], _ edge: AlignEdge, to box: CGRect, together: Bool = false) {
        func distance(_ f: CGRect) -> CGSize {
            switch edge {
            case .left: CGSize(width: box.minX - f.minX, height: 0)
            case .center: CGSize(width: box.midX - f.midX, height: 0)
            case .right: CGSize(width: box.maxX - f.maxX, height: 0)
            case .top: CGSize(width: 0, height: box.minY - f.minY)
            case .middle: CGSize(width: 0, height: box.midY - f.midY)
            case .bottom: CGSize(width: 0, height: box.maxY - f.maxY)
            }
        }
        let all = distance(drawnBox(ids))
        for id in ids { shift(id, by: together ? all : distance(drawnBox([id]))) }
    }

    /// Even gaps, or even steps between centers, from the first layer to the last (by where they are): three or more.
    mutating func distribute(_ ids: [UUID], _ how: Distribution) {
        let horizontal = how == .horizontalSpace || how == .horizontalCenters
        var items = ids.map { ($0, drawnBox([$0])) }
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
        for (k, (id, f)) in items.enumerated() {
            let current: CGFloat = switch how {
            case .horizontalCenters: f.midX
            case .verticalCenters: f.midY
            case .horizontalSpace: f.minX
            case .verticalSpace: f.minY
            }
            let d = targets[k] - current
            shift(id, by: horizontal ? CGSize(width: d, height: 0) : CGSize(width: 0, height: d))
        }
    }

    /// Flips each layer about its own center, or all of them as one piece about `center`.
    mutating func flip(_ ids: [UUID], horizontal: Bool, about center: CGPoint? = nil) {
        for id in ids {
            guard let (gi, li) = indices(ofLayer: id), LayerRotation.rotatable(groups[gi].layers[li]) else { continue }
            if let c = center, let p = turningPoint(id) {
                shift(id, by: horizontal ? CGSize(width: 2 * (c.x - p.x), height: 0) : CGSize(width: 0, height: 2 * (c.y - p.y)))
            }
            groups[gi].layers[li].flip(horizontal: horizontal)
        }
    }

    /// Turns each layer (positive: clockwise) about its own center, or all of them as one piece about `center`.
    mutating func rotate(_ ids: [UUID], by degrees: Double, about center: CGPoint? = nil) {
        for id in ids {
            guard let (gi, li) = indices(ofLayer: id), LayerRotation.rotatable(groups[gi].layers[li]) else { continue }
            if let c = center, let p = turningPoint(id) {
                let a = degrees * .pi / 180, dx = p.x - c.x, dy = p.y - c.y
                shift(id, by: CGSize(width: dx * cos(a) - dy * sin(a) - dx, height: dx * sin(a) + dy * cos(a) - dy))
            }
            groups[gi].layers[li].turn(by: degrees)
        }
    }
}

extension LayerModel {
    /// Mirrored as it is shown: a turned layer's angle changes sign; vertical is horizontal and a half turn.
    mutating func flip(horizontal: Bool) {
        let a = rotation ?? 0
        let n = LayerRotation.normalized(horizontal ? -a : 180 - a)
        rotation = abs(n) < 1e-9 ? nil : n
        flipped = flipped == true ? nil : true
    }

    mutating func turn(by degrees: Double) {
        let a = LayerRotation.normalized((rotation ?? 0) + degrees)
        rotation = abs(a) < 1e-9 ? nil : a
    }
}
