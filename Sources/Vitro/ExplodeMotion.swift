import Foundation

/// How the exploded view's planes move when its planes change. A layer that is hidden or removed is pulled out of the
/// stack, up in its own plane, one that is shown or added is pushed in, and the others close up or make room. Another
/// appearance may have other layers: first the planes only the old one has leave, then the picture fades from the old
/// one's to the new one's, and the new one's own planes come in. Edits that change no plane show at once.
///
/// A change on the way turns each plane round where it is.
struct ExplodeMotion {
    /// A value on its way to another, without swinging past it. Given another target, it keeps its speed.
    struct Spring: Equatable {
        var value: Double, target: Double, speed = 0.0
        init(_ value: Double, to target: Double? = nil) { self.value = value; self.target = target ?? value }
        var rests: Bool { value == target && speed == 0 }

        mutating func advance(_ dt: Double) {
            guard !rests else { return }
            let w = 2 * Double.pi / ExplodeMotion.response, off = value - target, along = speed + w * off, left = exp(-w * dt)
            value = target + (off + along * dt) * left
            speed = (speed - w * along * dt) * left
            if abs(value - target) < 0.0005, abs(speed) < 0.01 { value = target; speed = 0 }
        }
    }

    struct Plane: Equatable {
        let id: UUID
        var depth: Spring
        var presence: Spring    // 0 pulled out … 1 in the stack
        var delay = 0.0         // seconds until it leaves or comes
    }

    static let response = 0.45          // seconds, about what a spring takes
    static let fadeTime = 0.25          // …and the picture's fade
    private static let gone = 0.04      // a plane this little in the stack can't be seen (`ExplodeProjection.fade`)

    private(set) var document: SceneDocument                 // what the stack becomes
    private(set) var slots: [ExplodedRenderer.Slot]
    /// The stack it was, drawn until its planes that leave are out and the picture has faded (`fade`).
    private(set) var before: (document: SceneDocument, slots: [ExplodedRenderer.Slot])?
    private(set) var fade = 1.0                              // 0 the picture of `before` … 1 the document's
    private(set) var planes: [Plane]                         // both stacks', bottom to top
    private(set) var top: Spring                             // the depth of the stack, as its uppermost plane's
    private(set) var waits = false                           // until the new stack is measured
    private var looksDifferent = true                        // the planes both have
    private var next: SceneDocument?                         // changed again while the picture fades

    init(_ d: SceneDocument) {
        document = d
        slots = ExplodedRenderer.layout(of: d)
        planes = slots.map { Plane(id: $0.id, depth: Spring($0.depth), presence: Spring(1)) }
        top = Spring(slots.last?.depth ?? 0)
    }

    var moving: Bool { before != nil || !top.rests || planes.contains { !$0.depth.rests || !$0.presence.rests } }

    // MARK: Changes

    /// The document changed. `moves`: its planes may be seen moving (the view is up and apart).
    mutating func change(to d: SceneDocument, moves: Bool) {
        if Self.samePlanes(next ?? document, d) {
            if next != nil { next = d } else { document = d; slots = ExplodedRenderer.layout(of: d) }
            return
        }
        guard moves, Self.related(before?.document ?? document, d) else { self = ExplodeMotion(d); return }
        if before != nil, fade > 0 { next = d; return }
        if before == nil { before = (document, slots); fade = 0 }
        document = d
        slots = ExplodedRenderer.layout(of: d)
        waits = true
        plan()
    }

    /// The new stack is measured: the planes can move. `differs`: the planes that stay don't look the same in both.
    mutating func measured(_ d: SceneDocument, differs: Bool) {
        guard waits, d == document else { return }
        waits = false
        looksDifferent = differs
    }

    /// To where it all ends, at once.
    mutating func finish() { self = ExplodeMotion(next ?? document) }

    private static func samePlanes(_ a: SceneDocument, _ b: SceneDocument) -> Bool {
        a.appearance == b.appearance && a.platform == b.platform && ExplodedRenderer.layout(of: a).map(\.id) == ExplodedRenderer.layout(of: b).map(\.id)
    }

    /// Whether planes of one can become the other's: the same icon or scene, its layers in the same order.
    private static func related(_ a: SceneDocument, _ b: SceneDocument) -> Bool {
        func layers(_ d: SceneDocument) -> Set<UUID> { Set(d.groups.flatMap { $0.layers.map(\.id) }) }
        guard a.previewCanvas == b.previewCanvas, (a.icon == nil) == (b.icon == nil), !layers(a).isDisjoint(with: layers(b)) else { return false }
        let old = ExplodedRenderer.layout(of: a), new = ExplodedRenderer.layout(of: b), both = Set(old.map(\.id)).intersection(new.map(\.id))
        guard old.map(\.id).filter(both.contains) == new.map(\.id).filter(both.contains) else { return false }
        // A System Glass group is one plane, under the id of its top layer: with another one on top it is still the same.
        func glass(_ d: SceneDocument, _ s: [ExplodedRenderer.Slot]) -> [UUID: UUID] {
            Dictionary(uniqueKeysWithValues: s.filter { ExplodedRenderer.isSystemGlass(d, $0.group) }.map { (d.groups[$0.group].id, $0.id) })
        }
        let now = glass(b, new)
        return glass(a, old).allSatisfy { now[$0.key] == nil || now[$0.key] == $0.value }
    }

    /// Where each plane goes, from where it is.
    private mutating func plan() {
        guard let before else { return }
        let old = before.slots.map(\.id), new = slots.map(\.id), both = Set(old).intersection(new)
        let known = Dictionary(uniqueKeysWithValues: planes.map { ($0.id, $0) }), depths = Dictionary(uniqueKeysWithValues: slots.map { ($0.id, $0.depth) })
        // A plane that leaves goes along between its neighbours, and one that comes starts between them.
        let ends = Self.between(old, both) { depths[$0]! }, starts = Self.between(new, both) { known[$0]!.depth.value }
        func comes(_ id: UUID) -> Plane {
            var p = known[id] ?? Plane(id: id, depth: Spring(starts[id]!), presence: Spring(0))
            p.depth.target = depths[id]!
            p.presence.target = 1
            return p
        }
        func leaves(_ id: UUID) -> Plane {
            var p = known[id]!
            p.depth.target = ends[id]!
            p.presence.target = 0
            return p
        }
        planes = []
        var rest = new[...]
        for id in old {
            guard both.contains(id) else { planes.append(leaves(id)); continue }
            while let n = rest.popFirst(), n != id { planes.append(comes(n)) }
            planes.append(comes(id))
        }
        planes += rest.map(comes)
        top.target = slots.last?.depth ?? 0
        // One after another: out from the top, in from the bottom.
        func inTurn(_ list: [Int]) {
            let step = min(0.05, 0.2 / Double(max(list.count - 1, 1)))
            for (n, i) in list.enumerated() { planes[i].delay = planes[i].presence.speed != 0 ? 0 : Double(n) * step }
        }
        inTurn(planes.indices.reversed().filter { !new.contains(planes[$0].id) })
        inTurn(planes.indices.filter { !old.contains(planes[$0].id) })
        for i in planes.indices where both.contains(planes[i].id) { planes[i].delay = 0 }
    }

    /// Depths for the planes of `list` that aren't in `both`: evenly between those of the ones that are, `at`; above them all a step apart.
    private static func between(_ list: [UUID], _ both: Set<UUID>, _ at: (UUID) -> Double) -> [UUID: Double] {
        var out: [UUID: Double] = [:], run: [UUID] = [], low = 0.0
        for id in list {
            guard both.contains(id) else { run.append(id); continue }
            let high = at(id)
            for (n, r) in run.enumerated() { out[r] = low + (high - low) * Double(n + 1) / Double(run.count + 1) }
            (low, run) = (high, [])
        }
        for (n, r) in run.enumerated() { out[r] = low + Double(n + 1) }
        return out
    }

    // MARK: Time

    mutating func advance(by seconds: Double) {
        guard moving, !waits else { return }
        let dt = min(max(seconds, 0), 1.0 / 30)   // (a stall is not jumped over)
        let here = Set(slots.map(\.id))
        if before != nil {
            let left = planes.filter { !here.contains($0.id) }.map(\.presence.value).max() ?? 0
            if !looksDifferent { if left <= Self.gone { fade = 1 } }
            else if fade > 0 || left <= 0.35 { fade = min(1, fade + dt / Self.fadeTime) }
            if fade >= 1 {
                before = nil
                planes.removeAll { !here.contains($0.id) }
                if let next { self.next = nil; change(to: next, moves: true); return }
            }
        }
        let was = Set(before?.slots.map(\.id) ?? [])
        for i in planes.indices {
            planes[i].depth.advance(dt)
            if before != nil, fade == 0, !was.contains(planes[i].id) { continue }   // (it comes once the others are out)
            if planes[i].delay > 0 { planes[i].delay -= dt } else { planes[i].presence.advance(dt) }
        }
        top.advance(dt)
    }

    // MARK: The planes in the view

    /// `p` with these planes where they are now.
    func placed(_ ids: [UUID], in p: ExplodeProjection) -> ExplodeProjection {
        let known = Dictionary(uniqueKeysWithValues: planes.map { ($0.id, $0) })
        var p = p
        p.depths = ids.map { known[$0]?.depth.value ?? 0 }
        p.out = ids.map { 1 - min(max(known[$0]?.presence.value ?? 1, 0), 1) }
        p.top = top.value
        return p
    }

    /// How much of the document's picture shows over that of `before`.
    var shownFade: Double { fade * fade * (3 - 2 * fade) }
}
