import Foundation

/// `vitro patch`: Apple-style shadow layers for crossings a group cannot show (CrossingPatch.swift).
extension CLI {
    static func patch(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        guard o.positional.count == 1 else { throw Failure.usage("patch takes one .icon; the reference goes after --ref") }
        let refPath = o.value("ref")
        let spots = try o.values("spot").map { try point($0, option: "spot") }
        let exclude: [(CGPoint, Double)] = try o.values("exclude").map { v in
            let n = v.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard n.count == 3, n.allSatisfy(\.isFinite), n[2] > 0 else { throw Failure.usage("--exclude takes x,y,radius, not “\(v)”") }
            return (CGPoint(x: n[0], y: n[1]), n[2])
        }
        let lifts = try o.values("lift").map { try point($0, option: "lift") }
        let upperValues = o.values("upper"), refUpperValues = o.values("ref-upper")
        let radius = try o.number("radius"), feather = try o.number("feather"), liftRadius = try o.number("lift-radius"), group = try o.number("group")
        if let v = radius { guard (1...300).contains(v) else { throw Failure.usage("--radius is 1…300") } }
        if let v = feather { guard (1...200).contains(v) else { throw Failure.usage("--feather is 1…200") } }
        if let v = liftRadius { guard (1...400).contains(v) else { throw Failure.usage("--lift-radius is 1…400") } }
        // (Under a million before it becomes an Int, which traps past Int's range; the icon's own groups are checked later.)
        if let v = group { guard v >= 0, v == v.rounded(), v < 1_000_000 else { throw Failure.usage("--group is 0 (the top group), 1, …") } }
        let keepReference = o.flag("keep-reference")
        let bake = o.flag("bake")
        let name = o.value("name")
        if let v = name { guard !v.isEmpty, !v.contains("/") else { throw Failure.usage("--name: a layer name without /") } }
        let force = o.flag("force")
        let (out, same) = try destination(o.value("output"), source: url, inPlace: false, suffix: " Patched", force: force)
        guard !same else { throw Failure.usage("patch writes a new .icon: -o must not be the original") }
        try prepareIconOutput(out, force: force)
        // The reference kept beside the result: over one already there only with --force, as any output.
        let keptReference = out.deletingLastPathComponent().appendingPathComponent(out.deletingPathExtension().lastPathComponent
                                                                                    .replacingOccurrences(of: " Patched", with: "") + " Crossings Reference.icon")
        if keepReference, refPath == nil { try prepareIconOutput(keptReference, force: force) }

        let work = try scratchFolder("patch")
        let result = work.appendingPathComponent("Result.icon")   // takes its place when it is done
        var s: CrossingPatch.Settings
        var made: CrossingReference.Made?
        if let refPath {
            // A reference made by hand: everything as given.
            let ref = try iconURL(refPath)
            let upper = try perClass(upperValues, fallback: nil, option: "upper")
            let refUpper = try perClass(refUpperValues, fallback: upper, option: "ref-upper")
            guard !spots.isEmpty else { throw Failure.usage("--spot x,y: where a crossing lacks its shadow, in canvas points (repeat for more)") }
            s = CrossingPatch.Settings(reference: ref, upper: upper, referenceUpper: refUpper, spots: spots, exclude: exclude)
            s.lifts = lifts
        } else {
            // From the icon's Vitro crossings (CrossingReference.swift); what is given is added.
            guard refUpperValues.isEmpty else { throw Failure.usage("--ref-upper goes with --ref") }
            guard upperValues.count <= 1, !(upperValues.first ?? "").contains(":") else { throw Failure.usage("without --ref, --upper names the group with crossings") }
            if !o.json { FileHandle.standardError.write("Making the reference from the icon's crossings…\n".data(using: .utf8)!) }
            let m: CrossingReference.Made
            do { m = try CrossingReference.make(icon: url, groupName: upperValues.first, work: work) } catch let e as CrossingPatch.Failure { throw Failure(message: e.message) }
            made = m
            s = CrossingPatch.Settings(reference: m.reference, upper: [.light: m.iconUpper, .dark: m.iconUpper],
                                       referenceUpper: [.light: CrossingReference.overName, .dark: CrossingReference.overName],
                                       spots: m.spots + spots, exclude: m.exclude + exclude)
            s.lifts = m.lifts + lifts
            s.radius = m.radius
            s.feather = m.feather
            s.liftRadius = m.liftRadius
            s.group = m.group
        }
        if let v = radius { s.radius = v }
        if let v = feather { s.feather = v }
        if let v = liftRadius { s.liftRadius = v }
        if let v = group { s.group = Int(v) }
        if let v = name { s.name = v }
        let outcome: CrossingPatch.Outcome
        do {
            outcome = try CrossingPatch.fit(icon: url, settings: s, output: result, work: work) { if !o.json { FileHandle.standardError.write(($0 + "\n").data(using: .utf8)!) } }
        } catch let e as CrossingPatch.Failure { throw Failure(message: e.message) }

        r.say("\(out.path) (\(String(format: "%.0f", outcome.milliseconds / 1000)) s)")
        if let m = made {
            func f(_ v: Double) -> String { String(format: "%.0f", v) }
            var kept = m.reference
            if keepReference {
                kept = keptReference
                try IconPackage.write(to: kept, from: m.reference, existing: .trash) { _ in }
            }
            r.say("From Vitro's crossings of “\(m.iconUpper)”: \(m.crossings) crossing\(m.crossings == 1 ? "" : "s"); reference \(kept.path)")
            r.say("  --spot " + s.spots.map { "\(f($0.x)),\(f($0.y))" }.joined(separator: " --spot "))
            if !s.exclude.isEmpty { r.say("  --exclude " + s.exclude.map { "\(f($0.0.x)),\(f($0.0.y)),\(f($0.1))" }.joined(separator: " --exclude ")) }
            r.say("  --lift " + s.lifts.map { "\(f($0.x)),\(f($0.y))" }.joined(separator: " --lift ") + " --radius \(f(s.radius)) --feather \(f(s.feather)) --lift-radius \(f(s.liftRadius))")
            for n in m.notes { r.say("  note: \(n)") }
            r.json["reference"] = kept.path
            r.json["fromCrossings"] = ["group": m.iconUpper, "crossings": m.crossings, "notes": m.notes,
                                       "spots": s.spots.map { [round3($0.x, 1), round3($0.y, 1)] },
                                       "exclude": s.exclude.map { [round3($0.0.x, 1), round3($0.0.y, 1), round3($0.1, 1)] },
                                       "lifts": s.lifts.map { [round3($0.x, 1), round3($0.y, 1)] },
                                       "radius": s.radius, "feather": s.feather, "liftRadius": s.liftRadius]
        }
        r.say("  Vitro's Crossings are off in the result: the patch layers take their place")
        var bakedClasses: Set<CrossingPatch.Class> = []
        if bake {
            if !o.json { FileHandle.standardError.write("Baking the crossings…\n".data(using: .utf8)!) }
            let b = try bakeCrossings(icon: url, into: result, outcome: outcome, group: s.group, work: work)
            bakedClasses = b.classes
            if b.classes.isEmpty {
                r.say("  --bake: Vitro draws no crossings in an appearance it could bake (\(b.why)); the patch layers stay")
            } else {
                r.say("  --bake: Vitro's crossings baked for \(b.baked.map(\.title).joined(separator: " and ")) in “\(Residual.crossingsBakedName)”, near the crossings only; their patch layers removed")
            }
            r.json["baked"] = b.baked.map(cliName)
        }
        try IconPackage.write(to: out, from: result, existing: .trash) { _ in }
        var layers: [[String: Any]] = []
        for l in outcome.layers where !bakedClasses.contains(l.cls) {
            r.say(String(format: "  %@: %@, Liquid Glass off; opacity %.3f in %@, 0 elsewhere", l.name, l.lift ? "white, Plus Lighter" : "black, Multiply",
                         l.opacity, l.cls == .tinted ? "clear and tinted" : l.cls.rawValue))
            layers.append(["name": l.name, "appearance": l.cls.rawValue, "opacity": NSDecimalNumber(string: String(l.opacity)),
                           "kind": l.lift ? "highlight" : "shadow"])
        }
        r.say("Difference from the target inside the spots, 8-bit levels (before → after\(outcome.liftBefore == nil ? "" : ", the shadow layers alone")):")
        var rows: [[String: Any]] = []
        for a in CrossingPatch.Class.allCases.flatMap(\.appearances) {
            guard let b = outcome.before[a], let f = outcome.after[a] else { continue }
            var line = String(format: "  %@: Vitro %.2f → %.2f", cliName(a), b, f)
            var row: [String: Any] = ["appearance": cliName(a), "vitro": ["before": round3(b, 2), "after": round3(f, 2)]]
            if let ic = outcome.ictool?[a] {
                line += String(format: "; ictool %.2f → %.2f", ic.before, ic.after)
                row["ictool"] = ["before": round3(ic.before, 2), "after": round3(ic.after, 2)]
            }
            r.say(line)
            rows.append(row)
        }
        if let lb = outcome.liftBefore, let la = outcome.liftAfter {
            r.say("Difference from the reference around the lift points, 8-bit levels (before → after):")
            var liftRows: [[String: Any]] = []
            for a in CrossingPatch.Class.allCases.flatMap(\.appearances) {
                guard let b = lb[a], let f = la[a] else { continue }
                var line = String(format: "  %@: Vitro %.2f → %.2f", cliName(a), b, f)
                var row: [String: Any] = ["appearance": cliName(a), "vitro": ["before": round3(b, 2), "after": round3(f, 2)]]
                if let ic = outcome.liftICTool?[a] {
                    line += String(format: "; ictool %.2f → %.2f", ic.before, ic.after)
                    row["ictool"] = ["before": round3(ic.before, 2), "after": round3(ic.after, 2)]
                }
                r.say(line)
                liftRows.append(row)
            }
            r.json["liftDifference8bit"] = liftRows
        }
        if outcome.ictool == nil { r.say("ictool not found (Xcode's Icon Composer): checked with Vitro's renderer only") }
        r.json["output"] = out.path
        r.json["layers"] = layers
        r.json["difference8bit"] = rows
        r.json["group"] = s.group
    }

    /// `vitro patch --bake`: for the appearances Vitro's Crossings change (and the icon has room for a group), the patch
    /// layers give way to a picture of the crossings (`Residual.bake` near them only, an ordinary group); clear and tinted,
    /// which a picture cannot serve, and appearances Vitro draws no crossings in (the knot's Dark, a gradient bitmap) keep
    /// theirs. Tried on a copy without the light and dark layers first, to learn which appearances bake.
    static func bakeCrossings(icon url: URL, into out: URL, outcome: CrossingPatch.Outcome, group: Int, work: URL) throws
        -> (baked: [Appearance], classes: Set<CrossingPatch.Class>, why: String) {
        let doc = try readIcon(url)
        guard let near = Residual.crossingRegion(doc, margin: Residual.crossingMargin) else { return ([], [], "no crossings") }
        let jsonURL = out.appendingPathComponent("icon.json")
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: jsonURL)) as? [String: Any] ?? [:]
        func names(_ classes: Set<CrossingPatch.Class>) -> Set<String> { Set(outcome.layers.filter { classes.contains($0.cls) }.map(\.name)) }
        func without(_ classes: Set<CrossingPatch.Class>) throws -> Data {
            var r = root, groups = r["groups"] as? [[String: Any]] ?? []
            let gone = names(classes)
            groups[group]["layers"] = (groups[group]["layers"] as? [[String: Any]] ?? []).filter { !gone.contains($0["name"] as? String ?? "") }
            r["groups"] = groups
            return try JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        }
        func baking(_ into: URL, _ appearances: [Appearance]) throws -> Residual.Report {
            try Residual.bake(doc, into: into, engine: RenderEngine(), near: near.region, feather: Residual.crossingFeather * near.stroke,
                              quiet: Residual.crossingQuiet, name: Residual.crossingsBakedName, marked: false, appearances: appearances)
        }
        // Which appearances bake.
        let trial = work.appendingPathComponent("bake-trial.icon")
        try? FileManager.default.removeItem(at: trial)
        try FileManager.default.copyItem(at: out, to: trial)
        try without([.light, .dark]).write(to: trial.appendingPathComponent("icon.json"))
        let tried = try baking(trial, [.default, .dark])
        var classes: Set<CrossingPatch.Class> = []
        if tried.baked.contains(.default) { classes.insert(.light) }
        if tried.baked.contains(.dark) { classes.insert(.dark) }
        guard !classes.isEmpty else { return ([], [], tried.problem ?? "Icon Composer draws it as Vitro does") }
        // The result: those appearances' layers out, their files too, and the picture in.
        try without(classes).write(to: jsonURL)
        for n in names(classes) { try? FileManager.default.removeItem(at: out.appendingPathComponent("Assets/\(n).png")) }
        // Only those: another appearance's patch layers would be taken for Vitro's effects and baked away.
        let report = try baking(out, tried.baked)
        return (report.baked, classes, "")
    }

    /// `--upper nihao.1 --upper dark:nihao.1.gradient` → light and dark names (dark defaults to light's).
    static func perClass(_ values: [String], fallback: [CrossingPatch.Class: String]?, option: String) throws -> [CrossingPatch.Class: String] {
        var named: [CrossingPatch.Class: String] = [:]
        for v in values {
            if let colon = v.firstIndex(of: ":"), let cls = CrossingPatch.Class(rawValue: String(v[..<colon]).lowercased())
                ?? (v[..<colon].lowercased() == "default" ? .light : nil) {
                guard cls != .tinted else { throw Failure.usage("--\(option): light or dark (clear and tinted follow the reference's render)") }
                named[cls] = String(v[v.index(after: colon)...])
            } else {
                named[.light] = v
            }
        }
        named[.light] = named[.light] ?? fallback?[.light]
        named[.dark] = named[.dark] ?? fallback?[.dark] ?? named[.light]
        guard named[.light] != nil else {
            throw Failure.usage("--\(option) NAME: the upper stroke's group, or a layer in it (dark:NAME when dark shows another)")
        }
        return named
    }

    static func point(_ v: String, option: String) throws -> CGPoint {
        let n = v.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard n.count == 2, n.allSatisfy(\.isFinite) else { throw Failure.usage("--\(option) takes x,y, not “\(v)”") }
        return CGPoint(x: n[0], y: n[1])
    }
}
