import AppKit

/// `vitro patch`: Apple-style patch layers for a stroke that has to pass under a stroke of its own group.
///
/// Layers in one group fuse into one piece of glass, so where a stroke crosses another of its group the crossing gets
/// no cast shadow and no edge. Apple's icons (Developer, Music Classical) fix this with glass-off, Multiply shape layers
/// whose opacity is set per appearance. This builds those: from a reference .icon in which the upper stroke sits in a
/// group of its own (so the crossing has the system's shadow), it takes the darkening the icon lacks near the spots,
/// makes one black shape per appearance class (light, dark, and the clear and tinted appearances, which share one
/// setting in icon.json), and searches each one's opacity by rendering. Ported from the liquid-glass skill's
/// `lg patch --style param` (param_patch.py), which rendered every trial with ictool; Vitro's renderer draws the trials
/// here, and ictool, when found, checks the result.
///
/// - Light and dark: what the reference's upper group casts (Cast Shadow, Dark Edges in `Passes`) over what the icon's
///   upper group casts, as a factor, inside the spots.
/// - Clear and tinted: the reference's render itself inside the spots, except within the upper stroke (the reference
///   draws its overlap as two layers of glass).
/// One shape per class, not one shared: each appearance misses its line a pixel or two apart. Black, because multiply
/// with black only darkens and keeps each crossing's own hue (a fitted colour has to compromise between crossings).
///
/// Highlights (`lifts`, 12-06): black can only darken, and what most shows which stroke is over is lighter: in the
/// reference the upper stroke is a piece of glass of its own across the crossing, lighter there than the fused group,
/// its rim running on over the lower stroke. Around each lift point (the crossing itself), what the reference has
/// lighter than the patched icon becomes one white, Plus Lighter, glass-off shape per class, fitted the same way after
/// the shadows (the trefoil knot: 3.37 → 1.79 levels within 100 points of its crossings, and the strokes read as
/// over and under). The rim along the upper stroke's outline gets layers of its own, as the dark edge does. In Icon
/// Composer's clear and tinted these white layers add little, and nothing above about 0.1 opacity (the knot: 0.25 and 1
/// differ by 0.01 levels); there the dark edges show which stroke is over.
@MainActor
enum CrossingPatch {
    enum Class: String, CaseIterable {
        case light, dark, tinted
        /// The renditions the class's icon.json specialization covers.
        var appearances: [Appearance] {
            switch self {
            case .light: [.default]
            case .dark: [.dark]
            case .tinted: [.clear, .clearDark, .tinted, .tintedDark]
            }
        }
        /// icon.json's `appearance` key (nil: the default entry).
        var key: String? { self == .light ? nil : rawValue }
    }

    struct Settings {
        var reference: URL
        var upper: [Class: String]           // .light and .dark: the upper stroke's group (or a layer in it), per class
        var referenceUpper: [Class: String]
        var spots: [CGPoint]                 // canvas points, top-left origin
        var exclude: [(CGPoint, Double)]     // circles left alone (the reference's stroke ends)
        var radius = 28.0
        var feather = 12.0
        var lifts: [CGPoint] = []            // crossings to lighten as the reference has them (see above)
        var liftRadius = 80.0
        var group = 0                        // icon.json's group, 0 = the top one
        var name = "junction-shadow"
    }

    struct Outcome {
        var layers: [(name: String, cls: Class, opacity: Double, lift: Bool)]
        var before: [Appearance: Double]     // mean difference from the target inside the spots, 8-bit levels (Vitro)
        var after: [Appearance: Double]
        var ictool: [Appearance: (before: Double, after: Double)]?
        /// The same around the lift points, against the reference's render (nil without lifts).
        var liftBefore: [Appearance: Double]? = nil
        var liftAfter: [Appearance: Double]? = nil
        var liftICTool: [Appearance: (before: Double, after: Double)]? = nil
        var milliseconds: Double
    }

    struct Failure: Error { let message: String }

    static let size = 1024
    /// How far from the upper stroke's outline the dark edge reaches, in pixels at 1024: the rim lies about 2 outside it.
    static let edgeReach = 4
    /// How far inside the icon's own outline every shape stops, in pixels at 1024.
    static let outlineMargin = 2

    // MARK: Fitting

    static func fit(icon: URL, settings s: Settings, output: URL, work: URL, log: (String) -> Void) throws -> Outcome {
        let started = CFAbsoluteTimeGetCurrent()
        let doc = try read(icon), ref = try read(s.reference), square = square(doc)
        let unreadable = SVGLoops.looping(in: doc)   // ictool hangs or crashes on them
        let json = try iconJSON(icon)
        guard let groups = json["groups"] as? [[String: Any]], groups.indices.contains(s.group) else {
            throw Failure(message: "the icon has no group \(s.group) (0 is the top group)")
        }
        let n = size * size
        let mask = spotMask(s.spots, exclude: s.exclude, radius: s.radius, feather: s.feather)
        let inside = (0..<n).filter { mask[$0] > 0 }
        guard !inside.isEmpty else { throw Failure(message: "the spots lie outside the canvas") }
        let region = mask.map { $0 > 0 ? Float(1) : 0 }
        let engine = RenderEngine()
        let all = Class.allCases.flatMap(\.appearances)

        log("Rendering the icon and the reference…")
        var base: [Appearance: Passes.Pixels] = [:]
        for a in all { base[a] = try render(doc, a, engine) }

        // Targets: the icon as it should look near the spots.
        var target: [Appearance: Passes.Pixels] = [:]
        var interior = [Bool](repeating: false, count: n), near = [Bool](repeating: false, count: n)
        var solid = [Bool](repeating: true, count: n)
        for cls in [Class.light, .dark] {
            let a = cls.appearances[0]
            let mine = try groupPasses(doc, a, s.upper[cls]!, what: "the icon")
            let theirs = try groupPasses(ref, a, s.referenceUpper[cls]!, what: "the reference")
            if cls == .light, let body = theirs.first(where: { $0.part == "Body" }) {
                let inBody = body.pixels.a.map { $0 > 0.5 }
                interior = erode(inBody, times: 3)
                near = erode(inBody.map { !$0 }, times: edgeReach).map { !$0 }   // within edgeReach pixels of the upper stroke
            }
            // The icon's own stroke, less its outermost pixels: a shape reaching its outline darkened the notch where
            // two strands meet the background (the knot's top crossing in dark, at an edge opacity near 1).
            if cls == .light, let own = mine.first(where: { $0.part == "Body" }) {
                solid = erode(own.pixels.a.map { $0 > 0.5 }, times: outlineMargin)
            }
            var t = base[a]!
            for part in ["Cast Shadow", "Dark Edges"] {
                let want = effect(theirs.first { $0.part == part }), have = effect(mine.first { $0.part == part })
                for i in inside {
                    for k in 0..<3 {
                        let ratio = min(max(want[i * 3 + k] / max(have[i * 3 + k], 1e-4), 0), 1)
                        t.c[i * 3 + k] *= 1 - mask[i] * (1 - ratio)
                    }
                }
            }
            target[a] = t
        }
        for a in Class.tinted.appearances {
            let r = try render(ref, a, engine)
            var t = base[a]!
            for i in inside where !interior[i] {
                for k in 0..<3 {
                    let b = t.c[i * 3 + k]
                    t.c[i * 3 + k] = min(max(b + mask[i] * (r.c[i * 3 + k] - b), 0), 1)
                }
            }
            target[a] = t
        }

        // Two shapes per class: the share of brightness each rendition lacks, scaled so its 99th percentile is full,
        // split into the dark edge (within `edgeReach` pixels of the upper stroke: its rim, running on over the lower
        // one) and the shadow beyond. Shared, one opacity served both, and the fit settled on the broad shadow's,
        // which left the edge faint (12-06, the knot in clear). Neither goes on the upper stroke itself: where its rim
        // ends at the lower stroke's edge, the dark edge ran on into it as a black sliver in dark (fitted near 1).
        func shapes(edge: Bool) -> [Class: [Float]] {
            var out: [Class: [Float]] = [:]
            for cls in Class.allCases {
                var sum = [Float](repeating: 0, count: n), count = 0
                for a in cls.appearances {
                    var frac = [Float](repeating: 0, count: n)
                    for i in inside where !interior[i] && near[i] == edge && solid[i] {
                        let lb = lum(base[a]!, i), lt = lum(target[a]!, i)
                        frac[i] = min(max(1 - lt / max(lb, 1e-3), 0), 1) * region[i]
                    }
                    let positive = inside.map { frac[$0] }.filter { $0 > 0 }.sorted()
                    guard let top = positive.isEmpty ? nil : positive[Int(Double(positive.count - 1) * 0.99)], top > 0 else { continue }
                    for i in inside { sum[i] += min(frac[i] / top, 1) }
                    count += 1
                }
                guard count > 0 else { continue }
                var shape = sum.map { $0 / Float(count) }
                shape = shape.map { $0 > 0.03 ? $0 : 0 }
                guard let most = shape.max(), most > 0 else { continue }
                out[cls] = shape.map { Passes.quantize($0 / most) }
            }
            return out
        }
        let shadowShapes = shapes(edge: false), edgeShapes = shapes(edge: true)
        guard !shadowShapes.isEmpty || !edgeShapes.isEmpty else { throw Failure(message: "the reference casts nothing near the spots that the icon lacks") }
        let classes = Class.allCases.filter { shadowShapes[$0] != nil }
        let edgeClasses = Class.allCases.filter { edgeShapes[$0] != nil }
        let names = Dictionary(uniqueKeysWithValues: classes.map { ($0, "\(s.name)-\($0.rawValue)") })
        let edgeStem = s.name.hasSuffix("-shadow") ? String(s.name.dropLast("-shadow".count)) + "-edge" : s.name + "-edge"
        let edgeNames = Dictionary(uniqueKeysWithValues: edgeClasses.map { ($0, "\(edgeStem)-\($0.rawValue)") })
        /// The shadow and edge layers at these opacities (black, Multiply; shadows on top).
        func shadowLayers(_ shadow: [Class: Double], _ edge: [Class: Double]) -> [(String, Class, [Class: Double])] {
            classes.map { (names[$0]!, $0, shadow) } + edgeClasses.map { (edgeNames[$0]!, $0, edge) }
        }

        // The trial icon: a copy with the shapes in its Assets; icon.json is rewritten for each set of opacities.
        let trial = work.appendingPathComponent("trial.icon")
        try? FileManager.default.removeItem(at: trial)
        try FileManager.default.copyItem(at: icon, to: trial)
        var pngs: [URL] = []
        for (shape, name) in classes.map({ (shadowShapes[$0]!, names[$0]!) }) + edgeClasses.map({ (edgeShapes[$0]!, edgeNames[$0]!) }) {
            var p = Passes.Pixels(w: size, h: size)
            p.a = shape
            let url = work.appendingPathComponent(name + ".png")
            try Passes.writePNG(p, to: url)
            pngs.append(url)
            try install(url, into: trial)
        }

        func error(_ p: Passes.Pixels, _ a: Appearance) -> Double {
            var total = 0.0
            for i in inside {
                var m: Float = 0
                for k in 0..<3 { m = max(m, abs(p.c[i * 3 + k] - target[a]!.c[i * 3 + k])) }
                total += Double(m) * 255
            }
            return total / Double(inside.count)
        }
        var before: [Appearance: Double] = [:]
        for a in all { before[a] = error(base[a]!, a) }

        // Opacity per class: a coarse sweep, then a fine one around the best, from real renders (Icon Composer's
        // response is no simple formula: clear re-processes plain layers, values clip).
        // Shadows (edges off), then edges over them, then the shadows again over the edges.
        typealias Best = [Class: (cost: Double, opacity: Double, errors: [Appearance: Double])]
        func sweep(edges: Bool, fixed: [Class: Double]) throws -> Best {
            let list = edges ? edgeClasses : classes
            var best: Best = [:]
            func evaluate(_ opacity: [Class: Double]) throws {
                try writeJSON(json, layers: shadowLayers(edges ? fixed : opacity, edges ? opacity : fixed), group: s.group, to: trial)
                let d = try read(trial)
                for cls in list {
                    var errors: [Appearance: Double] = [:]
                    for a in cls.appearances { errors[a] = error(try render(d, a, engine), a) }
                    let cost = errors.values.reduce(0, +)
                    if cost < best[cls]?.cost ?? .infinity { best[cls] = (cost, opacity[cls]!, errors) }
                }
            }
            guard !list.isEmpty else { return best }
            for step in 0...10 { try evaluate(Dictionary(uniqueKeysWithValues: list.map { ($0, Double(step) / 10) })) }
            let coarse = best.mapValues(\.opacity)
            for step in -3...3 {
                try evaluate(Dictionary(uniqueKeysWithValues: list.map { ($0, min(max(coarse[$0]! + Double(step) * 0.025, 0), 1)) }))
            }
            return best
        }
        func rounded(_ b: Best) -> [Class: Double] { b.mapValues { ($0.opacity * 1000).rounded() / 1000 } }
        log("Searching opacities…")
        var best = try sweep(edges: false, fixed: [:])
        var edgeChosen: [Class: Double] = [:]
        if !edgeClasses.isEmpty {
            let edgeBest = try sweep(edges: true, fixed: rounded(best))
            edgeChosen = rounded(edgeBest)
            if classes.isEmpty { best = edgeBest } else { best = try sweep(edges: false, fixed: edgeChosen) }
            // Classes with an edge and no shadow keep the edge sweep's errors.
            for cls in edgeClasses where best[cls] == nil { best[cls] = edgeBest[cls] }
        }
        let chosen = classes.isEmpty ? [:] : rounded(best.filter { classes.contains($0.key) })

        // Highlights: what the reference has lighter than the icon with its shadows, around the lift points.
        // Two per class, as with the shadows: the rim (the edge zone along the upper stroke's outline, where its bright
        // edge should run on over the lower stroke) and the rest. Shared, one opacity served both and the fit settled
        // on the broad part's, so in clear the rim stayed faint and the crossing read the wrong way round (12-06).
        var liftLayers: [(String, Class, [Class: Double])] = [], liftFiles: [URL] = []
        var liftBefore: [Appearance: Double]?, liftAfter: [Appearance: Double]?
        var refRenders: [Appearance: Passes.Pixels] = [:]
        let liftMask = s.lifts.isEmpty ? [] : spotMask(s.lifts, exclude: s.exclude, radius: s.liftRadius, feather: s.feather)
        let liftInside = liftMask.isEmpty ? [] : (0..<n).filter { liftMask[$0] > 0 }
        func liftError(_ p: Passes.Pixels, _ a: Appearance) -> Double {
            var total = 0.0
            for i in liftInside {
                var m: Float = 0
                for k in 0..<3 { m = max(m, abs(p.c[i * 3 + k] - refRenders[a]!.c[i * 3 + k])) }
                total += Double(m) * 255
            }
            return total / Double(max(liftInside.count, 1))
        }
        // The shadows alone, for their own figures (the highlights reach into the spots).
        let shadowsOnly = work.appendingPathComponent("shadows.icon")
        if !liftInside.isEmpty {
            log("Fitting highlights…")
            try writeJSON(json, layers: shadowLayers(chosen, edgeChosen), group: s.group, to: trial)
            try? FileManager.default.removeItem(at: shadowsOnly)
            try FileManager.default.copyItem(at: trial, to: shadowsOnly)
            let shadowed = try read(trial)
            var current: [Appearance: Passes.Pixels] = [:]
            for a in all { refRenders[a] = try render(ref, a, engine); current[a] = try render(shadowed, a, engine) }
            liftBefore = Dictionary(uniqueKeysWithValues: all.map { ($0, liftError(base[$0]!, $0)) })
            let root = s.name.hasSuffix("-shadow") ? String(s.name.dropLast("-shadow".count)) : s.name
            var liftNames: [Bool: [Class: String]] = [false: [:], true: [:]], liftPNGs: [Bool: [Class: URL]] = [false: [:], true: [:]]
            for rim in [false, true] {
                let stem = root + (rim ? "-rim" : "-highlight")
                for cls in Class.allCases {
                    var sum = [Float](repeating: 0, count: n), count = 0
                    for a in cls.appearances {
                        var add = [Float](repeating: 0, count: n)
                        for i in liftInside where (near[i] && !interior[i]) == rim && solid[i] {
                            add[i] = max(lum(refRenders[a]!, i) - lum(current[a]!, i), 0) * liftMask[i]
                        }
                        let positive = liftInside.map { add[$0] }.filter { $0 > 0 }.sorted()
                        guard let top = positive.isEmpty ? nil : positive[Int(Double(positive.count - 1) * 0.99)], top > 1.0 / 255 else { continue }
                        for i in liftInside { sum[i] += min(add[i] / top, 1) }
                        count += 1
                    }
                    guard count > 0 else { continue }
                    let shape = sum.map { $0 / Float(count) > 0.03 ? $0 / Float(count) : 0 }
                    guard let most = shape.max(), most > 0 else { continue }
                    var p = Passes.Pixels(w: size, h: size)
                    p.a = shape.map { Passes.quantize($0 / most) }
                    let name = "\(stem)-\(cls.rawValue)"
                    let url = work.appendingPathComponent(name + ".png")
                    try Passes.writePNG(p, to: url)
                    liftNames[rim]![cls] = name
                    liftPNGs[rim]![cls] = url
                    try install(url, into: trial)
                }
            }
            /// The highlight layers at these opacities: the broad ones, then the rims.
            func highlights(_ body: [Class: Double], _ rim: [Class: Double]) -> [(String, Class, [Class: Double])] {
                Class.allCases.compactMap { c in liftNames[false]![c].map { ($0, c, body) } }
                    + Class.allCases.compactMap { c in liftNames[true]![c].map { ($0, c, rim) } }
            }
            // Fitted with ictool when it is there, as Icon Composer draws them. (Vitro drew a white Plus Lighter bitmap
            // in clear and tinted much brighter until 2026-12-06, when it began handing opaque fills to the renderer:
            // the knot's crossings were 1.31 levels from the reference in Vitro, 3.99 in ictool.)
            let checker = unreadable.isEmpty ? CLI.ictoolPath() : nil
            if checker != nil { log("  (fitted with ictool)") }
            func liftSweep(rim: Bool, fixed: [Class: Double]) throws -> [Class: Double] {
                let list = Class.allCases.filter { liftNames[rim]![$0] != nil }
                guard !list.isEmpty else { return [:] }
                var best: [Class: (cost: Double, opacity: Double)] = [:]
                func evaluate(_ opacity: [Class: Double]) throws {
                    try writeJSON(json, layers: shadowLayers(chosen, edgeChosen),
                                  lifts: rim ? highlights(fixed, opacity) : highlights(opacity, fixed), group: s.group, to: trial)
                    let d = try read(trial)
                    for cls in list {
                        var cost = 0.0
                        for a in cls.appearances { cost += liftError(try checker.flatMap { icRender($0, trial, a, work, on: square) } ?? render(d, a, engine), a) }
                        if cost < best[cls]?.cost ?? .infinity { best[cls] = (cost, opacity[cls]!) }
                    }
                }
                for step in 0...10 { try evaluate(Dictionary(uniqueKeysWithValues: list.map { ($0, Double(step) / 10) })) }
                let coarse = best.mapValues(\.opacity)
                for step in -3...3 {
                    try evaluate(Dictionary(uniqueKeysWithValues: list.map { ($0, min(max(coarse[$0]! + Double(step) * 0.025, 0), 1)) }))
                }
                return best.mapValues { ($0.opacity * 1000).rounded() / 1000 }
            }
            let off = Dictionary(uniqueKeysWithValues: Class.allCases.map { ($0, 0.0) })
            let body = try liftSweep(rim: false, fixed: off)
            let rims = try liftSweep(rim: true, fixed: body.merging(off) { a, _ in a })
            for (rim, opacity) in [(false, body), (true, rims)] {
                for cls in Class.allCases {
                    guard let name = liftNames[rim]![cls], let o = opacity[cls], o > 0 else { continue }
                    liftLayers.append((name, cls, opacity))
                    liftFiles.append(liftPNGs[rim]![cls]!)
                }
            }
        }

        // The result: a copy of the icon with the layers on top of the group.
        try FileManager.default.copyItem(at: icon, to: output)
        for url in pngs { try install(url, into: output) }
        for url in liftFiles { try install(url, into: output) }
        try writeJSON(json, layers: shadowLayers(chosen, edgeChosen), lifts: liftLayers, group: s.group, to: output)
        var after: [Appearance: Double] = [:]
        for (_, b) in best { for (a, e) in b.errors { after[a] = e } }
        for a in all where after[a] == nil { after[a] = before[a] }
        if !liftInside.isEmpty {
            let d = try read(output)
            liftAfter = Dictionary(uniqueKeysWithValues: try all.map { ($0, liftError(try render(d, $0, engine), $0)) })
        }

        // Icon Composer's renderer on the files, when it is there.
        var ictool: [Appearance: (Double, Double)]?, liftICTool: [Appearance: (before: Double, after: Double)]?
        if !unreadable.isEmpty { log("Not checked with ictool: " + CLI.ictoolCannotRead(unreadable)) }
        if unreadable.isEmpty, let tool = CLI.ictoolPath() {
            log("Checking with ictool…")
            var rows: [Appearance: (Double, Double)] = [:], liftRows: [Appearance: (Double, Double)] = [:]
            for a in all {
                guard let b = icRender(tool, icon, a, work, on: square), let p = icRender(tool, output, a, work, on: square) else { continue }
                if liftInside.isEmpty {
                    rows[a] = (error(b, a), error(p, a))
                } else {
                    if let q = icRender(tool, shadowsOnly, a, work, on: square) { rows[a] = (error(b, a), error(q, a)) }
                    liftRows[a] = (liftError(b, a), liftError(p, a))
                }
            }
            ictool = rows
            if !liftInside.isEmpty { liftICTool = liftRows }
        }
        var outcome = Outcome(layers: classes.map { (names[$0]!, $0, chosen[$0]!, false) } + edgeClasses.map { (edgeNames[$0]!, $0, edgeChosen[$0]!, false) }
                                + liftLayers.map { ($0.0, $0.1, $0.2[$0.1]!, true) },
                              before: before, after: after, ictool: ictool, milliseconds: 0)
        if !liftInside.isEmpty { outcome.liftBefore = liftBefore; outcome.liftAfter = liftAfter; outcome.liftICTool = liftICTool }
        outcome.milliseconds = (CFAbsoluteTimeGetCurrent() - started) * 1000
        return outcome
    }

    // MARK: Pieces

    static func read(_ url: URL) throws -> SceneDocument {
        do { return try IconFile.read(url, plain: true) } catch { throw Failure(message: "\(url.lastPathComponent): could not be read") }
    }

    /// The design patched: iOS's where iOS and macOS each have one.
    static func square(_ doc: SceneDocument) -> Platform { IconFile.platforms(of: doc).first { $0 != .watch } ?? .square }

    static func render(_ doc: SceneDocument, _ a: Appearance, _ engine: RenderEngine) throws -> Passes.Pixels {
        let column = CLI.column(pixels: size, platform: square(doc), doc: doc)
        guard let image = IconSetExporter.render(doc, a, column, rightToLeft: false, tint: doc.tint, settings: ExportSettings(),
                                                 backdrop: nil, engine: engine) else {
            throw Failure(message: "the renderer drew nothing for \(CLI.cliName(a))")
        }
        return Passes.pixels(image, w: size, h: size)
    }

    static func icRender(_ tool: String, _ icon: URL, _ a: Appearance, _ work: URL, on platform: Platform) -> Passes.Pixels? {
        let out = work.appendingPathComponent("ictool-\(UUID().uuidString).png")
        SelfTest.run(tool, [icon.path, "--export-image", "--output-file", out.path, "--platform", CLI.icName(platform), "--rendition", a.token,
                            "--width", String(size), "--height", String(size), "--scale", "1"])
        defer { try? FileManager.default.removeItem(at: out) }
        // Any depth (ictool writes tinted dark as 8 bits), converted to Display P3.
        guard let image = Rasterizer.load(path: out.path) else { return nil }
        return Passes.pixels(image, w: size, h: size)
    }

    /// The passes of the group that holds `name` (its name, or a layer shown in it) in one appearance.
    static func groupPasses(_ doc: SceneDocument, _ a: Appearance, _ name: String, what: String) throws -> [Passes.Layer] {
        let (shown, labels) = Passes.prepare(doc, appearance: a, platform: square(doc), tint: doc.tint)
        let wanted = name.trimmingCharacters(in: .whitespaces)
        guard let k = shown.groups.lastIndex(where: { g in
            g.name == wanted || g.layers.contains { $0.visible && $0.name == wanted }
        }) else {
            let known = shown.groups.flatMap { g in g.layers.filter(\.visible).map(\.name) }
            throw Failure(message: "\(what) shows no group with “\(name)” in \(CLI.cliName(a)); layers shown: "
                          + known.map { "“\($0)”" }.joined(separator: ", "))
        }
        let result: Passes.Result
        do { result = try Passes.run(shown, names: labels, size: size) } catch let e as Passes.Failure { throw Failure(message: e.message) }
        return result.layers.filter { $0.group == k }
    }

    /// What a Multiply pass does to what is below it, per channel (1: nothing).
    static func effect(_ layer: Passes.Layer?) -> [Float] {
        guard let p = layer?.pixels else { return [Float](repeating: 1, count: size * size * 3) }
        var e = [Float](repeating: 1, count: p.n * 3)
        for i in 0..<p.n { for k in 0..<3 { e[i * 3 + k] = 1 - p.a[i] * (1 - p.c[i * 3 + k]) } }
        return e
    }

    static func lum(_ p: Passes.Pixels, _ i: Int) -> Float { (p.c[i * 3] + p.c[i * 3 + 1] + p.c[i * 3 + 2]) / 3 }

    /// Feathered disks around the spots, minus feathered disks left alone.
    static func spotMask(_ spots: [CGPoint], exclude: [(CGPoint, Double)], radius: Double, feather: Double) -> [Float] {
        var m = [Float](repeating: 0, count: size * size)
        for y in 0..<size {
            for x in 0..<size {
                let px = Double(x) + 0.5, py = Double(y) + 0.5
                var v = 0.0
                for s in spots { v = max(v, min(max((radius + feather - hypot(px - s.x, py - s.y)) / feather, 0), 1)) }
                for (c, r) in exclude { v = min(v, min(max((hypot(px - c.x, py - c.y) - r) / feather, 0), 1)) }
                m[y * size + x] = Float(v)
            }
        }
        return m
    }

    static func erode(_ m: [Bool], times: Int) -> [Bool] {
        var m = m
        for _ in 0..<times {
            var next = m
            for y in 0..<size {
                for x in 0..<size where m[y * size + x] {
                    let i = y * size + x
                    if x == 0 || y == 0 || x == size - 1 || y == size - 1 || !m[i - 1] || !m[i + 1] || !m[i - size] || !m[i + size] {
                        next[i] = false
                    }
                }
            }
            m = next
        }
        return m
    }

    static func iconJSON(_ icon: URL) throws -> [String: Any] {
        guard let data = try? Data(contentsOf: icon.appendingPathComponent("icon.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure(message: "\(icon.lastPathComponent): no readable icon.json")
        }
        return json
    }

    static func install(_ png: URL, into icon: URL) throws {
        let assets = icon.appendingPathComponent("Assets")
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        let dest = assets.appendingPathComponent(png.lastPathComponent)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.copyItem(at: png, to: dest)
    }

    /// icon.json with the patch layers on top of `group`: black, Multiply, Liquid Glass off, each with opacity above 0
    /// only in its own class (the way Apple's covers.white7 and covers.red6 are set).
    /// `lifts`: the highlight layers, white and Plus Lighter, set the same way under the shadow layers.
    static func writeJSON(_ json: [String: Any], layers: [(String, Class, [Class: Double])], lifts: [(String, Class, [Class: Double])] = [],
                          group: Int, to icon: URL) throws {
        var json = json
        var groups = json["groups"] as! [[String: Any]]
        // Vitro's Crossings off: drawn by Vitro over the patch layers, each crossing got its shadow twice.
        for k in groups.indices {
            guard var v = groups[k]["vitro"] as? [String: Any] else { continue }
            for key in v.keys where key.hasPrefix("crossing") { v[key] = nil }
            groups[k]["vitro"] = v.isEmpty ? nil : v
        }
        var list = groups[group]["layers"] as? [[String: Any]] ?? []
        let all = layers.map { ($0.0, $0.1, $0.2, false) } + lifts.map { ($0.0, $0.1, $0.2, true) }
        for (name, cls, opacity, lift) in all.reversed() {
            let specs: [[String: Any]] = Class.allCases.map { other in
                var e: [String: Any] = ["value": NSDecimalNumber(string: String(other == cls ? opacity[cls] ?? 0 : 0))]
                if let key = other.key { e["appearance"] = key }
                return e
            }
            list.insert(["image-name": name + ".png", "name": name, "glass": false, "blend-mode": lift ? "plus-lighter" : "multiply",
                         "fill": ["solid": lift ? "display-p3:1.00000,1.00000,1.00000,1.00000" : "display-p3:0.00000,0.00000,0.00000,1.00000"],
                         "opacity-specializations": specs], at: 0)
        }
        groups[group]["layers"] = list
        json["groups"] = groups
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: icon.appendingPathComponent("icon.json"))
    }
}
