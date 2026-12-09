import CoreGraphics
import Foundation

// Weave (2026-11-29): one click sets every crossing of a group so that each stroke goes over and under in turn along
// its length, as in a woven or knotted figure. Apple's App Store and Developer icons are three bars in such a cycle
// (each over the next and under the one before, which groups stacked in a fixed order cannot show), cut into pieces and
// groups by hand; here it is any number of strokes, and the result is the group's flips, as if clicked one by one, so
// it saves, bakes and undoes as they do and each crossing can still be clicked afterwards.
//
// Each crossing is one choice (which of its two strokes is over). Two crossings next to each other along a stroke must
// differ for that stroke, which ties the two choices together; the ties form a graph solved with parity union-find. A
// tie that contradicts the ones before (a figure that cannot alternate everywhere, such as three strokes through one
// crossing each way round an odd loop) is dropped, so that stroke repeats there. Each connected set of crossings has two
// solutions, one the other's opposite: Weave takes the one that flips fewer crossings from the layer order, and when
// the group already shows it, the opposite one (so a second click turns the weave inside out). Merged crossings stay
// merged and break the stroke's sequence there.
//
// Layers that continue each other end to end (the parts a stroke that crosses itself is cut into, CrossingPieces) are
// one stroke here: their crossings are taken in turn along the chain of parts, round it when it closes (12-06: the
// trefoil knot drawn as one loop is six parts with one pass each, and part by part nothing tied them together).

extension SceneDocument {
    /// The group's crossing overrides once woven; nil when it has no group by that id.
    func woven(_ id: UUID) -> [CrossingOverride]? {
        guard let gi = groupIndex(id) else { return nil }
        let g = groups[gi]
        let expanded = CrossingPieces.expanded(g)   // (a crossing's layers may be an SVG's pieces)
        let found = CrossingFinder().find(expanded, document: self)
        let flips = Weave.solve(found)
        var out = g.overrides.filter { $0.state == .merged }
        for (c, over) in zip(found.crossings, flips) where c.state != .merged && !over {
            let p = CrossingFinder.stored(CrossingFinder.local(c.center, in: g, document: self), c.lower, c.upper, in: expanded, document: self)
            out.append(CrossingOverride(a: c.lower, b: c.upper, x: p.x, y: p.y, state: .flipped))
        }
        return out
    }
}

enum Weave {
    /// For each crossing, whether its upper layer (by layer order) goes over once woven. Merged crossings keep `true`.
    static func solve(_ found: CrossingFinder.Result) -> [Bool] {
        let cs = found.crossings
        guard !cs.isEmpty else { return [] }
        // Each layer's crossings in order along it.
        var along: [UUID: [(t: Double, i: Int)]] = [:]
        for (i, c) in cs.enumerated() {
            for id in [c.lower, c.upper] { along[id, default: []].append((position(c.center, on: found.outlines[id]), i)) }
        }
        // v[i] = 1: the upper layer is over. For layer s at crossing i, s is over when v[i] ^ n(s, i) is 1.
        func n(_ s: UUID, _ i: Int) -> Int { s == cs[i].upper ? 0 : 1 }
        var parent = Array(cs.indices), parity = [Int](repeating: 0, count: cs.count)   // parity to the parent
        func root(_ x: Int) -> (root: Int, parity: Int) {
            var x = x, p = 0
            while parent[x] != x { p ^= parity[x]; x = parent[x] }
            return (x, p)
        }
        for run in runs(found, along: along) {
            let list = run.passes
            var pairs = Array(zip(list, list.dropFirst()))
            if run.closed, list.count > 2, let last = list.last, let first = list.first { pairs.append((last, first)) }
            for (p, q) in pairs {
                let i = p.i, j = q.i
                guard i != j, cs[i].state != .merged, cs[j].state != .merged else { continue }
                // p.s over at i and q.s under at j or the other way round: v[i] ^ v[j] = 1 ^ n(p.s, i) ^ n(q.s, j).
                let want = 1 ^ n(p.s, i) ^ n(q.s, j)
                let a = root(i), b = root(j)
                guard a.root != b.root else { continue }   // already tied (kept) or contradicting (dropped)
                parent[b.root] = a.root
                parity[b.root] = a.parity ^ b.parity ^ want
            }
        }
        // Per connected set, the solution with fewer flips (a tie takes value 1).
        let active = cs.indices.filter { cs[$0].state != .merged }
        var flipsIfZero: [Int: Int] = [:], size: [Int: Int] = [:]
        for i in active {
            let r = root(i)
            size[r.root, default: 0] += 1
            if r.parity == 0 { flipsIfZero[r.root, default: 0] += 1 }   // v = parity ^ value: with value 0, parity 0 flips
        }
        var value: [Int: Int] = [:]
        for (r, count) in size { value[r] = (flipsIfZero[r] ?? 0) * 2 >= count ? 1 : 0 }
        func solution(_ invert: Bool) -> [Bool] {
            cs.indices.map { i in
                guard cs[i].state != .merged else { return true }
                let r = root(i)
                return ((r.parity ^ value[r.root]!) ^ (invert ? 1 : 0)) == 1
            }
        }
        let plain = solution(false)
        let shown = active.allSatisfy { plain[$0] == (cs[$0].state != .flipped) }
        return shown ? solution(true) : plain
    }

    /// The crossings in turn along each stroke: a layer's own, or a chain of layers that continue each other end to end
    /// (their seams), each part's crossings in the direction the chain runs through it. `closed`: the chain is a loop.
    private static func runs(_ found: CrossingFinder.Result, along: [UUID: [(t: Double, i: Int)]]) -> [(passes: [(s: UUID, i: Int)], closed: Bool)] {
        func near(_ a: CGPoint, _ b: CGPoint) -> Bool { hypot(a.x - b.x, a.y - b.y) < 1 }
        // The layer whose seam is at `p`, other than `from`.
        func next(at p: CGPoint, from: UUID) -> UUID? {
            found.seams.first { $0.key != from && found.outlines[$0.key]?.spine.count ?? 0 >= 2 && $0.value.contains { near($0, p) } }?.key
        }
        var done = Set<UUID>(), out: [(passes: [(s: UUID, i: Int)], closed: Bool)] = []
        for s in along.keys.sorted(by: { $0.uuidString < $1.uuidString }) where !done.contains(s) {
            func own(_ id: UUID, forward: Bool) -> [(s: UUID, i: Int)] {
                let list = (along[id] ?? []).sorted { $0.t < $1.t }.map { (s: id, i: $0.i) }
                return forward ? list : list.reversed()
            }
            guard let spine = found.outlines[s]?.spine, spine.count >= 2, found.seams[s] != nil else {
                done.insert(s); out.append((own(s, forward: true), false)); continue
            }
            // Forward from s's end, then back from its start; a loop comes back to s.
            var chain: [(id: UUID, forward: Bool)] = [(s, true)], closed = false
            var seen: Set<UUID> = [s]
            var id = s, exit = spine.last!
            while let n = next(at: exit, from: id), let sp = found.outlines[n]?.spine {
                if n == s { closed = true; break }
                guard !seen.contains(n) else { break }
                let forward = near(sp.first!, exit) || !near(sp.last!, exit) && hypot(sp.first!.x - exit.x, sp.first!.y - exit.y) <= hypot(sp.last!.x - exit.x, sp.last!.y - exit.y)
                chain.append((n, forward)); seen.insert(n)
                id = n; exit = forward ? sp.last! : sp.first!
            }
            if !closed {
                id = s; exit = spine.first!
                while let n = next(at: exit, from: id), let sp = found.outlines[n]?.spine, !seen.contains(n) {
                    // Walked backwards: the part runs into s's start, forward when its end is there.
                    let forward = near(sp.last!, exit) || !near(sp.first!, exit) && hypot(sp.last!.x - exit.x, sp.last!.y - exit.y) <= hypot(sp.first!.x - exit.x, sp.first!.y - exit.y)
                    chain.insert((n, forward), at: 0); seen.insert(n)
                    id = n; exit = forward ? sp.first! : sp.last!
                }
            }
            done.formUnion(seen)
            out.append((chain.flatMap { own($0.id, forward: $0.forward) }, closed))
        }
        return out
    }

    /// How far along a layer a point lies: along its centre line when it is one stroke, else along its longer side.
    static func position(_ p: CGPoint, on o: LayerOutline?) -> Double {
        guard let o else { return p.x }
        let s = o.spine
        guard s.count >= 2 else {
            let b = o.path.boundingBoxOfPath
            return b.width >= b.height ? p.x : p.y
        }
        var best = (d: Double.infinity, t: 0.0), run = 0.0
        for k in 1..<s.count {
            let a = s[k - 1], b = s[k]
            let dx = b.x - a.x, dy = b.y - a.y, len = hypot(dx, dy)
            let u = len > 0 ? max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / (len * len))) : 0
            let d = hypot(a.x + u * dx - p.x, a.y + u * dy - p.y)
            if d < best.d { best = (d, run + u * len) }
            run += len
        }
        return best.t
    }
}
