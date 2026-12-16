import Foundation

/// `<use>` elements that show themselves, as `<g id="a"><use href="#a"/></g><use href="#a"/>` does: the second use
/// shows the group, whose use shows the group again, and so on. CoreSVG, the system's SVG reader, follows them for ever:
/// the app hung opening the icon, or crashed when its stack ran out, and so do Icon Composer's ictool and Xcode's
/// actool. The same goes for two elements that show each other, through any number of uses.
///
/// A use inside the element it shows (the group above without the second use) CoreSVG leaves out by itself, and those
/// files open everywhere: they are only a loop once another use shows that element.
///
/// SVG counts such uses as errors. Vitro draws a copy without them (`Rasterizer.drawableSVG`); `vitro check` and the
/// inspector say the file itself can't be used in Icon Composer or Xcode.
enum SVGLoops {
    struct Report: Equatable {
        var loops = false   // CoreSVG would follow a use for ever
        var uses = 0        // uses that show themselves (taken out of the copy)
    }

    /// What the SVG's uses do.
    static func report(_ text: String) -> Report {
        let r = find(Array(text.utf8))
        return r.loops ? Report(loops: true, uses: r.cut.count) : Report()
    }

    /// The SVG's text without the uses that show themselves; nil when CoreSVG reads it as it is.
    static func broken(_ text: String) -> String? {
        let bytes = Array(text.utf8)
        let r = find(bytes)
        guard r.loops else { return nil }
        var out = [UInt8]()
        out.reserveCapacity(bytes.count)
        var at = 0
        for e in r.cut.sorted(by: { $0.start < $1.start }) where e.start >= at {
            out += bytes[at..<e.start]
            at = e.end
        }
        out += bytes[at...]
        return String(decoding: out, as: UTF8.self)
    }

    /// The report for the file at `path`, kept by path and modification date. Nothing for a file that isn't an SVG.
    static func report(path: String) -> Report {
        guard Rasterizer.isSVG(path) else { return Report() }
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(path)|\(modified)"
        lock.lock()
        if let known = reports[key] { lock.unlock(); return known }
        lock.unlock()
        let r = (try? String(contentsOfFile: path, encoding: .utf8)).map { report($0) } ?? Report()
        lock.lock()
        reports[key] = r
        lock.unlock()
        return r
    }

    /// The SVG files of the document's layers that CoreSVG would loop on (their names), so as not to hand them to
    /// Icon Composer's tools.
    static func looping(in doc: SceneDocument) -> [String] {
        var seen = Set<String>()
        return doc.groups.flatMap(\.layers).compactMap { l in
            guard l.kind == .image, seen.insert(l.path).inserted, report(path: l.path).loops else { return nil }
            return URL(fileURLWithPath: l.path).lastPathComponent
        }
    }

    nonisolated(unsafe) private static var reports: [String: Report] = [:]
    private static let lock = NSLock()

    /// Whether CoreSVG loops on the file, and the uses on a loop: each use whose element (or an element those show,
    /// and so on) holds the use itself.
    private static func find(_ b: [UInt8]) -> (loops: Bool, cut: [SVGStrokes.Element]) {
        guard mentionsUse(b) else { return (false, []) }   // most SVGs have no use
        let elements = SVGStrokes.scan(b)
        // Each element's parent: the elements come in the order their start tags do, each over its children's bytes.
        var parent = [Int](repeating: -1, count: elements.count)
        var open: [Int] = []
        for i in elements.indices {
            while let top = open.last, elements[top].end <= elements[i].start { open.removeLast() }
            parent[i] = open.last ?? -1
            open.append(i)
        }
        // The ids, as nodes (an id written twice is one node), and each use's target.
        var node: [String: Int] = [:]
        var idOf = [Int](repeating: -1, count: elements.count)   // element → node
        var uses: [(element: Int, target: String)] = []
        for (i, e) in elements.enumerated() {
            if let id = e.attributes.first(where: { $0.0 == "id" })?.1 {
                if node[id] == nil { node[id] = node.count }
                idOf[i] = node[id]!
            }
            guard name(b, at: e.start) == "use",
                  let href = e.attributes.first(where: { $0.0 == "href" || $0.0.hasSuffix(":href") })?.1 else { continue }
            let t = href.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("#"), t.count > 1 { uses.append((i, String(t.dropFirst()))) }
        }
        // An element leads to what each use in it (itself included) shows.
        var next = [Set<Int>](repeating: [], count: node.count)
        var chains: [(use: Int, target: Int, holders: [Int])] = []   // holders: the nodes of the use and its ancestors
        for u in uses {
            guard let t = node[u.target] else { continue }
            var holders: [Int] = []
            var i = u.element
            while i >= 0 { if idOf[i] >= 0 { holders.append(idOf[i]) }; i = parent[i] }
            for h in holders { next[h].insert(t) }
            chains.append((u.element, t, holders))
        }
        let component = components(next)
        var size = [Int: Int]()
        for c in component { size[c, default: 0] += 1 }
        // Nodes on a loop, and those that lead to one.
        var leads = (0..<node.count).map { size[component[$0]]! > 1 || next[$0].contains($0) }
        var back = [[Int]](repeating: [], count: node.count)
        for (a, targets) in next.enumerated() { for t in targets { back[t].append(a) } }
        var queue = leads.indices.filter { leads[$0] }
        while let n = queue.popLast() { for a in back[n] where !leads[a] { leads[a] = true; queue.append(a) } }
        var loops = false
        var cut: [SVGStrokes.Element] = []
        for c in chains {
            // A use inside what it shows: CoreSVG leaves it out, unless another use brings it in (below).
            if !c.holders.contains(c.target), leads[c.target] { loops = true }
            if c.holders.contains(where: { $0 == c.target || component[$0] == component[c.target] }) { cut.append(elements[c.use]) }
        }
        return (loops, cut)
    }

    /// The element's name at its "<", without a namespace prefix.
    private static func name(_ b: [UInt8], at start: Int) -> String {
        var j = start + 1
        while j < b.count, ![UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\n"), UInt8(ascii: "\r"), UInt8(ascii: "/"), UInt8(ascii: ">")].contains(b[j]) { j += 1 }
        let full = String(decoding: b[min(start + 1, j)..<j], as: UTF8.self)
        return full.split(separator: ":").last.map(String.init) ?? full
    }

    /// Whether a `use` element may be in the bytes: "use" after "<" or a namespace's ":", before a space, "/" or ">"
    /// (not the "userSpaceOnUse" of gradients).
    private static func mentionsUse(_ b: [UInt8]) -> Bool {
        guard b.count >= 5 else { return false }
        let before: Set<UInt8> = [UInt8(ascii: "<"), UInt8(ascii: ":")]
        let after: Set<UInt8> = [UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\n"), UInt8(ascii: "\r"), UInt8(ascii: "/"), UInt8(ascii: ">")]
        for i in 1...(b.count - 4) where b[i] == UInt8(ascii: "u") && b[i + 1] == UInt8(ascii: "s") && b[i + 2] == UInt8(ascii: "e")
            && before.contains(b[i - 1]) && after.contains(b[i + 3]) { return true }
        return false
    }

    /// Each node's strongly connected component (Tarjan's, without recursion: a long chain of uses ran the stack out).
    private static func components(_ next: [Set<Int>]) -> [Int] {
        let n = next.count
        let edges = next.map { Array($0) }
        var index = [Int](repeating: -1, count: n), low = [Int](repeating: 0, count: n)
        var onStack = [Bool](repeating: false, count: n), component = [Int](repeating: -1, count: n)
        var stack: [Int] = [], counter = 0, components = 0
        for root in 0..<n where index[root] < 0 {
            var work: [(node: Int, edge: Int)] = [(root, 0)]
            index[root] = counter; low[root] = counter; counter += 1
            stack.append(root); onStack[root] = true
            while let (v, e) = work.last {
                if e < edges[v].count {
                    work[work.count - 1].edge += 1
                    let w = edges[v][e]
                    if index[w] < 0 {
                        index[w] = counter; low[w] = counter; counter += 1
                        stack.append(w); onStack[w] = true
                        work.append((w, 0))
                    } else if onStack[w] {
                        low[v] = min(low[v], index[w])
                    }
                } else {
                    work.removeLast()
                    if let (parent, _) = work.last { low[parent] = min(low[parent], low[v]) }
                    if low[v] == index[v] {
                        while let w = stack.popLast() {
                            onStack[w] = false
                            component[w] = components
                            if w == v { break }
                        }
                        components += 1
                    }
                }
            }
        }
        return component
    }
}
