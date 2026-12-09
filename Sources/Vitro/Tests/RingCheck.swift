import AppKit

/// --ringcheck dir: concentric rings (ConcentricRing) measured against the icon's edge — the gap all round the ring's
/// outer and inner edges, and where their corner curves leave the straight top edge — and written as .icon files
/// (dir/ring-….icon, a ring over a grey fill) for comparing with ictool (`--iconcheck`).
extension SelfTest {
    static func runRingCheck() {
        guard let i = arguments.firstIndex(of: "--ringcheck"), i + 1 < arguments.count else { print("--ringcheck dir"); exit(2) }
        let dir = URL(fileURLWithPath: arguments[i + 1])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        func samples(_ path: CGPath, _ step: CGFloat = 0.5) -> [[CGPoint]] {
            var subpaths: [[CGPoint]] = [], cur = CGPoint.zero
            path.applyWithBlock { e in
                let p = e.pointee.points
                func add(_ q: CGPoint) { subpaths[subpaths.count - 1].append(q) }
                switch e.pointee.type {
                case .moveToPoint: subpaths.append([p[0]]); cur = p[0]
                case .addLineToPoint:
                    let n = max(1, Int(hypot(p[0].x - cur.x, p[0].y - cur.y) / step))
                    for k in 1...n { let t = CGFloat(k) / CGFloat(n); add(CGPoint(x: cur.x + (p[0].x - cur.x) * t, y: cur.y + (p[0].y - cur.y) * t)) }
                    cur = p[0]
                case .addCurveToPoint:
                    for k in 1...200 {
                        let t = CGFloat(k) / 200, u = 1 - t
                        add(CGPoint(x: u*u*u*cur.x + 3*u*u*t*p[0].x + 3*u*t*t*p[1].x + t*t*t*p[2].x,
                                    y: u*u*u*cur.y + 3*u*u*t*p[0].y + 3*u*t*t*p[1].y + t*t*t*p[2].y))
                    }
                    cur = p[2]
                case .addQuadCurveToPoint:
                    for k in 1...200 {
                        let t = CGFloat(k) / 200, u = 1 - t
                        add(CGPoint(x: u*u*cur.x + 2*u*t*p[0].x + t*t*p[1].x, y: u*u*cur.y + 2*u*t*p[0].y + t*t*p[1].y))
                    }
                    cur = p[1]
                case .closeSubpath: if let f = subpaths.last?.first { add(f) }
                @unknown default: break
                }
            }
            return subpaths
        }
        func distance(_ p: CGPoint, to poly: [CGPoint]) -> CGFloat {
            var best = CGFloat.infinity
            for k in 1..<poly.count {
                let a = poly[k - 1], b = poly[k], dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
                let t = l2 > 0 ? max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2)) : 0
                best = min(best, hypot(p.x - a.x - t * dx, p.y - a.y - t * dy))
            }
            return best
        }

        let page = CGRect(origin: .zero, size: ConcentricRing.size(.roundedSquare))
        let edge = samples(ConcentricRing.continuous(page, ConcentricRing.cornerRadius))[0]
        // Where a contour leaves its straight top edge (the top-left corner's side): the smallest x still on that line.
        func curveStart(_ contour: [CGPoint]) -> CGFloat {
            let top = contour.map(\.y).min() ?? 0
            return contour.filter { abs($0.y - top) < 1e-6 }.map(\.x).min() ?? 0
        }
        let edgeStart = curveStart(edge)
        print(String(format: "icon edge: continuous corner %.2f, the curve leaves the top edge %.2f from the corner", ConcentricRing.cornerRadius, edgeStart))

        var cases: [(String, RingSpec)] = []
        for corners in RingSpec.Corners.allCases {
            for (d, t) in [(32.0, 32.0), (64.0, 48.0), (120.0, 40.0), (200.0, 60.0)] {
                var s = RingSpec(); s.corners = corners; s.distance = d; s.thickness = t
                cases.append(("\(corners.rawValue)-\(Int(d))-\(Int(t))", s))
            }
        }
        var circle = RingSpec(outline: .circle); circle.distance = 64; circle.thickness = 48
        cases.append(("circle-64-48", circle))

        for (name, spec) in cases {
            let contours = samples(ConcentricRing.path(spec, in: CGRect(origin: .zero, size: ConcentricRing.size(spec.outline))))
            if spec.outline == .roundedSquare {
                var line = name + ":"
                for (k, c) in contours.enumerated() {
                    let want = spec.distance + (k == 0 ? 0 : spec.thickness)
                    let gaps = stride(from: 0, to: c.count, by: 3).map { distance(c[$0], to: edge) }
                    line += String(format: "  %@ edge %.0f: gap %.2f…%.2f, curve starts %.1f (icon's %.1f)", k == 0 ? "outer" : "inner", want,
                                   gaps.min() ?? 0, gaps.max() ?? 0, curveStart(c), edgeStart)
                }
                print(line)
            }
            var doc = IconFile.newDocument()
            doc.platform = spec.outline == .circle ? .watch : .square
            doc.background = Fill(kind: .solid, color: RGBA(r: 0.35, g: 0.45, b: 0.6))
            var ring = LayerModel(name: "Concentric Ring", kind: .ring, x: doc.canvasWidth / 2, y: doc.canvasHeight / 2)
            ring.ring = spec
            ring.width = ring.contentSize.width; ring.height = ring.contentSize.height
            ring.glass = false
            var group = GroupModel(name: "Ring", layers: [ring])
            group.shadow = .off
            doc.groups = [group]
            if spec.outline == .circle, let icon = doc.icon {   // a watch icon
                var o = icon.object
                o["supported-platforms"] = ["circles": ["watchOS"], "squares": "shared"]
                doc.icon = IconJSON(o)
            }
            do { try IconFile.write(doc, to: dir.appendingPathComponent("ring-\(name).icon")) } catch { print("write \(name): \(error)") }
        }
        print("wrote \(cases.count) icons to \(dir.path)")
        runRingFitCheck(samples: samples)
    }

    /// Fit to Grid for rings (each target and edge choice puts that edge on the line), and rings staying centred
    /// when their group is fitted, moved or scaled, or they are dragged. Prints PASS / FAIL lines.
    private static func runRingFitCheck(samples: (CGPath, CGFloat) -> [[CGPoint]]) {
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { print(ok ? "PASS" : "FAIL", name, detail) }
        let store = Store()
        var doc = IconFile.newDocument()
        var shape = LayerModel(name: "S", kind: .shape, x: 400, y: 450, width: 300, height: 200, radius: 40)
        shape.glass = false
        var ring = LayerModel(name: "Ring", kind: .ring, x: 512, y: 512)
        ring.ring = RingSpec()
        ring.width = 1024; ring.height = 1024
        doc.groups = [GroupModel(name: "G", layers: [shape, ring])]
        store.document = doc
        let canvas = store.document.canvas
        func ringLayer() -> (LayerModel, GroupModel) { let g = store.document.groups[0]; return (g.layers[1], g) }
        // The ring's contours in canvas units: its page placed where its frame is.
        func contours() -> [[CGPoint]] {
            let (l, g) = ringLayer()
            let f = store.document.frame(of: l, in: g)
            return samples(ConcentricRing.path(l.ring!, in: f), 0.5)
        }
        func top(_ c: [CGPoint]) -> CGFloat { c.map(\.y).min() ?? 0 }
        func radius(_ c: [CGPoint]) -> CGFloat { (c.map(\.x).max()! - c.map(\.x).min()!) / 2 }

        store.selection = .layer(store.document.groups[0].layers[1].id)
        check("fit to grid is offered for a ring", store.canFitToGrid)
        for edge in RingEdge.allCases {
            UserDefaults.standard.set(edge.rawValue, forKey: RingEdge.defaultsKey)
            for target in GridTarget.allCases {
                store.fitToGrid(target)
                let c = contours(), (l, g) = ringLayer()
                let want = target.rect(canvas: canvas)
                let got: CGFloat
                let line: CGFloat
                if target.isCircle {
                    let r = c.map(radius)
                    got = edge == .inside ? r[0] : edge == .outside ? r[1] : (r[0] + r[1]) / 2
                    line = want.width / 2
                } else {
                    let t = c.map(top)
                    got = edge == .inside ? t[0] : edge == .outside ? t[1] : (t[0] + t[1]) / 2
                    line = want.minY
                }
                let centred = abs(store.document.frame(of: l, in: g).midX - canvas.width / 2) < 0.01 && l.scale * g.scale == 1
                check("\(edge.rawValue) on \(target.title)", abs(got - line) < 0.05 && centred && l.ring!.thickness == 48
                      && l.ring!.outline == (target.isCircle ? .circle : .roundedSquare),
                      String(format: "edge at %.2f, line at %.2f, distance %.1f", got, line, l.ring!.distance))
            }
        }
        UserDefaults.standard.removeObject(forKey: RingEdge.defaultsKey)
        store.fitToGrid(.square768)
        let before = contours()

        // The group fitted to a square: the shape is measured and scaled, the ring is not.
        store.selection = .group(store.document.groups[0].id)
        store.fitToGrid(.square512)
        let (l1, g1) = ringLayer()
        let shapeBox = store.document.fitExtent(.layer(store.document.groups[0].layers[0].id))!.box
        check("group fit measures the shape, not the ring", abs(max(shapeBox.width, shapeBox.height) - 512) < 0.05, "\(shapeBox)")
        check("group fit leaves the ring as it was", g1.scale != 1 && contours().first?.first.map { p in abs(p.x - before[0][0].x) < 0.01 && abs(p.y - before[0][0].y) < 0.01 } == true,
              "group scale \(g1.scale), ring scale \(l1.scale)")
        // Dragging the ring, moving the group: the ring stays.
        store.document.groups[0].layers[1].x += 120
        store.document.groups[0].x += 60
        store.document.groups[0].scale *= 1.3
        check("dragging the ring or moving and scaling its group leaves it centred", contours().first?.first.map { p in abs(p.x - before[0][0].x) < 0.01 && abs(p.y - before[0][0].y) < 0.01 } == true)
        // Least corner: at the 512 square Concentric's corner is 266.24 − 256 = 10; with a least corner of 60 it is 60,
        // so its curve leaves the edge 1.525 × 60 from the corner.
        store.selection = .layer(store.document.groups[0].layers[1].id)
        UserDefaults.standard.set(RingEdge.inside.rawValue, forKey: RingEdge.defaultsKey)
        store.fitToGrid(.square512)
        store.document.groups[0].layers[1].ring!.minCorner = 60
        let outer = contours()[0], t = top(outer)
        let start = outer.filter { abs($0.y - t) < 1e-6 }.map(\.x).min()! - GridTarget.square512.rect(canvas: canvas).minX
        check("least corner 60 at the 512 square", abs(start - 1.525 * 60) < 1, String(format: "curve starts %.1f from the corner", start))
        UserDefaults.standard.removeObject(forKey: RingEdge.defaultsKey)
    }
}
