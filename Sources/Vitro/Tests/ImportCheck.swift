import AppKit
import GlassRenderer

/// Self-tests for IconImport.
///   --importcheck dir a.icon b.icon… [--keep]   round trip: compile each icon with actool, import the catalog, save it
///       with Vitro (dir/name.icon), then compare the values each appearance shows and ictool's six renders
///       (dir/renders) with the original's. Levels are 8-bit Display P3 per channel; "mean" is over every pixel.
///   --importapp dir x.app y.ipa z.car… [--stack name]   imports each app's icon (or the stack named), saves dir/name.icon and renders it with ictool
///       (dir/renders), next to the flat icon the catalog holds for the app where it has one (name-catalog.png).
extension SelfTest {
    static let ictool = "/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
    static let renditions = ["Default", "Dark", "ClearLight", "ClearDark", "TintedLight", "TintedDark"]

    @discardableResult
    static func run(_ tool: String, _ args: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    static func ictoolRender(_ icon: URL, rendition: String, platform: String, to out: URL, size: Int = 1024) -> CGImage? {
        try? FileManager.default.removeItem(at: out)
        run(ictool, [icon.path, "--export-image", "--output-file", out.path, "--platform", platform, "--rendition", rendition,
                     "--width", String(size), "--height", String(size), "--scale", "1"])
        return Rasterizer.load(path: out.path)
    }

    /// `levels` for a rendition: inside the plate (24 px in from where both are opaque) for Default and Dark; whole,
    /// alpha included, for Clear and Tinted, whose renders are translucent everywhere (no pixel is opaque in both, so the
    /// inset comparison saw almost nothing and reported 0).
    static func levels(_ a: CGImage, _ b: CGImage, size: Int, rendition: String) -> (mean: Double, max: Int, over8: Double) {
        levels(a, b, size: size, inset: rendition.hasPrefix("Clear") || rendition.hasPrefix("Tinted") ? 0 : 24)
    }

    /// Mean and largest difference in 8-bit levels (per channel, in Display P3 with alpha), and how many pixels are off by
    /// more than 8 levels.
    static func levels(_ a: CGImage, _ b: CGImage, size: Int = 1024, inset: Int = 0) -> (mean: Double, max: Int, over8: Double) {
        let w = size, h = size
        func bytes(_ im: CGImage) -> [UInt8] {
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            buf.withUnsafeMutableBytes { p in
                let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                ctx?.interpolationQuality = .high
                ctx?.draw(Rasterizer.sdr(im), in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            return buf
        }
        let x = bytes(a), y = bytes(b)
        // inset > 0: only pixels opaque in both and at least `inset` px inside the opaque part (along rows and columns).
        var sum = 0, top = 0, over = 0, n = 0
        for j in 0..<h {
            for i in 0..<w {
                let p = (j * w + i) * 4
                if inset > 0 {
                    func opaque(_ q: Int) -> Bool { x[q + 3] == 255 && y[q + 3] == 255 }
                    guard i >= inset, j >= inset, i < w - inset, j < h - inset,
                          [(-inset, 0), (inset, 0), (0, -inset), (0, inset), (0, 0)].allSatisfy({ opaque(((j + $0.1) * w + i + $0.0) * 4) }) else { continue }
                }
                var m = 0
                for c in 0..<4 { let d = abs(Int(x[p + c]) - Int(y[p + c])); sum += d; m = max(m, d) }
                top = max(top, m)
                if m > 8 { over += 1 }
                n += 1
            }
        }
        return (Double(sum) / Double(max(1, n) * 4), top, Double(over) / Double(max(1, n)))
    }

    /// What one appearance shows, group by group (visible ones, bottom to top), for comparing two documents.
    struct Shown {
        var group: [String: String]
        var layers: [(name: String, frame: CGRect, values: [String: String])]
    }

    static func shown(_ doc: SceneDocument, _ a: Appearance) -> (background: String, groups: [Shown]) {
        var d = doc
        d.appearance = a
        d.showCurrent()
        d = RenderEngine.appearanceRules(d)   // what Icon Composer shows in Dark without dark values of the file's own
        func f(_ v: Double) -> String { String(format: "%.3f", v) }
        func fill(_ x: Fill) -> String {
            switch x.kind {
            case .none, .automatic: return "automatic"
            case .solid: return "solid " + rgba(x.color)
            case .gradient: return x.isAutomaticGradient ? "auto-gradient " + rgba(x.color2)
                : "gradient " + rgba(x.color) + " " + rgba(x.color2) + " " + "\(x.axis ?? GradientAxis())"
            default: return x.kind.rawValue
            }
        }
        func rgba(_ c: RGBA) -> String { String(format: "%.3f,%.3f,%.3f,%.3f", c.r, c.g, c.b, c.a) }
        var groups: [Shown] = []
        for g in d.groups where g.visible {
            let layers = g.layers.filter { $0.visible && $0.opacity > 0 }
            guard !layers.isEmpty, g.opacity > 0 else { continue }
            var gv: [String: String] = [
                "opacity": f(g.opacity), "blend": g.blendMode.title, "lighting": g.individualLighting ? "individual" : "combined",
                "specular": g.specular.title, "shadow": g.shadow == .off ? "off" : "\(g.shadow) \(f(g.shadowOpacity))",
                "translucency": f(g.translucencyOn ? g.translucency : 0), "blur": f(g.blurOn ? g.blur : 0),
                "refraction": g.refractionOn ? "\(f(g.refractionStrength)) \(f(g.refractionHeight))" : "off",
            ]
            if layers.allSatisfy({ !$0.glass }) { gv["specular"] = nil; gv["lighting"] = nil }   // nothing for them to act on
            groups.append(Shown(group: gv, layers: layers.map { l in
                (URL(fileURLWithPath: l.path).deletingPathExtension().lastPathComponent, d.frame(of: l, in: g),
                 ["opacity": f(l.opacity), "blend": l.blendMode.title, "glass": "\(l.glass)", "fill": fill(l.fill)])
            }))
        }
        return (fill(d.background), groups)
    }

    /// Differences between what two documents show, per appearance; and the largest frame difference in points.
    static func compare(_ a: SceneDocument, _ b: SceneDocument) -> (problems: [String], framePoints: Double, worst: String) {
        var problems: [String] = [], worst = 0.0, worstName = ""
        for ap in [Appearance.default, .dark, .tinted] {
            let x = shown(a, ap), y = shown(b, ap)
            if x.background != y.background { problems.append("\(ap.variant) background: \(x.background) ≠ \(y.background)") }
            guard x.groups.count == y.groups.count else {
                problems.append("\(ap.variant): \(x.groups.count) groups ≠ \(y.groups.count)"); continue
            }
            for (gi, (g, h)) in zip(x.groups, y.groups).enumerated() {
                for (k, v) in g.group where h.group[k] != v { problems.append("\(ap.variant) group \(gi + 1) \(k): \(v) ≠ \(h.group[k] ?? "-")") }
                guard g.layers.count == h.layers.count else {
                    problems.append("\(ap.variant) group \(gi + 1): \(g.layers.count) layers ≠ \(h.layers.count)"); continue
                }
                for (l, m) in zip(g.layers, h.layers) {
                    for (k, v) in l.values where m.values[k] != v { problems.append("\(ap.variant) \(l.name) \(k): \(v) ≠ \(m.values[k] ?? "-")") }
                    let e = max(abs(l.frame.minX - m.frame.minX), abs(l.frame.minY - m.frame.minY), abs(l.frame.maxX - m.frame.maxX), abs(l.frame.maxY - m.frame.maxY))
                    if e > worst { worst = e; worstName = l.name }
                }
            }
        }
        return (problems, worst, worstName)
    }

    static func runImportCheck() {
        guard let i = arguments.firstIndex(of: "--importcheck"), i + 1 < arguments.count else { exit(2) }
        let dir = URL(fileURLWithPath: arguments[i + 1])
        let fm = FileManager.default
        try? fm.createDirectory(at: dir.appendingPathComponent("renders"), withIntermediateDirectories: true)
        let platform = value("--platform") ?? "iOS"
        var totals: [String: [Double]] = [:]
        for path in arguments[(i + 2)...] where path.hasSuffix(".icon") {
            let original = URL(fileURLWithPath: path)
            let name = original.deletingPathExtension().lastPathComponent
            let work = dir.appendingPathComponent("work").appendingPathComponent(name)
            try? fm.removeItem(at: work)
            try? fm.createDirectory(at: work, withIntermediateDirectories: true)
            // actool wants an icon name it can use as a file name; copy the icon under a plain one.
            let plain = "Icon" + String(abs(name.hashValue) % 100000)
            let source = work.appendingPathComponent(plain + ".icon")
            do {
                try fm.copyItem(at: original, to: source)
                let compiled = work.appendingPathComponent("car")
                try fm.createDirectory(at: compiled, withIntermediateDirectories: true)
                let r = run("/usr/bin/xcrun", ["actool", source.path, "--compile", compiled.path, "--platform", "macosx",
                                                "--minimum-deployment-target", "26.0", "--app-icon", plain,
                                                "--output-partial-info-plist", compiled.appendingPathComponent("p.plist").path])
                let car = compiled.appendingPathComponent("Assets.car")
                guard fm.fileExists(atPath: car.path) else {
                    print("\(name): actool failed (\(r.status)): \(r.output.split(separator: "\n").filter { $0.contains("error") }.prefix(3).joined(separator: " "))")
                    continue
                }
                let imported = try IconImport.makeIcon(catalog: car, name: plain, title: name, in: work.appendingPathComponent("imported"))
                let doc = try IconFile.read(imported.url)
                let saved = dir.appendingPathComponent(name + ".icon")
                try? fm.removeItem(at: saved)
                try IconFile.write(doc, to: saved)
                let (problems, points, worst) = compare(try IconFile.read(original), try IconFile.read(saved))
                var line = String(format: "%@: values %@, frames within %.2f pt%@; ictool", name,
                                  problems.isEmpty ? "same" : "\(problems.count) differ", points, points > 0.01 ? " (\(worst))" : "")
                for rendition in renditions {
                    let ra = ictoolRender(original, rendition: rendition, platform: platform,
                                          to: dir.appendingPathComponent("renders/\(name)-\(rendition)-original.png"))
                    let rb = ictoolRender(saved, rendition: rendition, platform: platform,
                                          to: dir.appendingPathComponent("renders/\(name)-\(rendition)-imported.png"))
                    guard let ra, let rb else { line += " \(rendition) ?"; continue }
                    let d = levels(ra, rb)
                    totals[rendition, default: []].append(d.mean)
                    line += String(format: " %@ %.2f (max %d, %.2f%% >8)", rendition, d.mean, d.max, d.over8 * 100)
                }
                print(line)
                for p in problems.prefix(12) { print("    " + p) }
                if problems.count > 12 { print("    … \(problems.count - 12) more") }
                for n in imported.notes { print("    note: " + n) }
            } catch {
                print("\(name): \(error.localizedDescription)")
            }
            if !arguments.contains("--keep") { try? fm.removeItem(at: work) }
        }
        print("mean levels off, averaged over the icons:", renditions.map { r in
            String(format: "%@ %.2f", r, (totals[r] ?? []).reduce(0, +) / Double(max(1, totals[r]?.count ?? 0)))
        }.joined(separator: ", "))
    }

    static func runImportApp() {
        guard let i = arguments.firstIndex(of: "--importapp"), i + 1 < arguments.count else { exit(2) }
        let dir = URL(fileURLWithPath: arguments[i + 1])
        let fm = FileManager.default
        try? fm.createDirectory(at: dir.appendingPathComponent("renders"), withIntermediateDirectories: true)
        let stack = value("--stack")
        for path in arguments[(i + 2)...] where !path.hasPrefix("--") && path != stack {
            let url = URL(fileURLWithPath: path)
            do {
                let t = CFAbsoluteTimeGetCurrent()
                let source = try IconImport.source(for: url)
                let names = try IconImport.stackNames(source.catalog)
                let name = stack ?? source.iconName.flatMap { names.contains($0) ? $0 : nil } ?? names.first ?? source.iconName ?? "AppIcon"
                let mac = source.mac
                let kind = url.pathExtension == "car" ? "car" : url.pathExtension == "ipa" ? "ipa" : mac ? "macOS" : source.watch ? "watchOS" : "iOS"
                let title = kind + " " + (stack ?? source.title)
                let result = try IconImport.makeIcon(catalog: source.catalog, name: name, title: title,
                                                     in: dir.appendingPathComponent("work"), iconFile: source.iconFile, watch: source.watch)
                let doc = try IconFile.read(result.url)
                let saved = dir.appendingPathComponent(IconImport.safe(title) + ".icon")
                try? fm.removeItem(at: saved)
                try IconFile.write(doc, to: saved)
                let ms = (CFAbsoluteTimeGetCurrent() - t) * 1000
                var line = String(format: "%@ (%@ of %d stacks): %d groups, %d layers, %.0f ms", title, name, names.count, doc.groups.count,
                                  doc.groups.reduce(0) { $0 + $1.layers.count }, ms)
                for rendition in renditions {
                    let out = dir.appendingPathComponent("renders/\(IconImport.safe(title))-\(rendition).png")
                    let watch = IconFile.platforms(of: doc) == [.watch]
                    let image = ictoolRender(saved, rendition: rendition, platform: watch ? "watchOS" : mac ? "macOS" : "iOS", to: out)
                    if image == nil { line += " \(rendition) ?" }
                    if rendition == "Default", let car = source.catalog, let flat = (try? GRCatalog(url: car))?.flatIcon(name) {
                        // For looking at side by side only: macOS catalogs keep the icon with its margins and shadow.
                        _ = Rasterizer.writePNG(flat, to: dir.appendingPathComponent("renders/\(IconImport.safe(title))-catalog.png"))
                    }
                }
                print(line)
                for n in result.notes { print("    note: " + n) }
            } catch {
                print("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }
}

extension SelfTest {
    /// --simcheck [dir] [--imports n]: lists the simulator runtimes; per runtime times a fresh scan, the disk cache and the
    /// memory cache, and checks they agree; imports the first n (default 5) layered apps into dir (if given) and reports.
    static func runSimCheck() {
        let i = arguments.firstIndex(of: "--simcheck")!
        let dir = i + 1 < arguments.count && !arguments[i + 1].hasPrefix("--") ? URL(fileURLWithPath: arguments[i + 1]) : nil
        let n = value("--imports").flatMap(Int.init) ?? 5
        func ms(_ t: CFAbsoluteTime) -> String { String(format: "%.0f ms", (CFAbsoluteTimeGetCurrent() - t) * 1000) }
        var t = CFAbsoluteTimeGetCurrent()
        let runtimes = SimulatorIcons.runtimes()
        print("\(runtimes.count) runtimes (\(ms(t))): " + runtimes.map { "\($0.name) \($0.build)" }.joined(separator: ", "))
        for r in runtimes {
            t = CFAbsoluteTimeGetCurrent()
            let scanned = SimulatorIcons.apps(in: r, rescan: true)
            let tScan = ms(t)
            t = CFAbsoluteTimeGetCurrent()
            let memory = SimulatorIcons.apps(in: r)
            let tMemory = ms(t)
            SimulatorIcons.forget()
            t = CFAbsoluteTimeGetCurrent()
            let disk = SimulatorIcons.apps(in: r)
            let tDisk = ms(t)
            let apps = scanned.apps
            let all = ((try? FileManager.default.contentsOfDirectory(atPath: r.applications.path)) ?? []).filter { $0.hasSuffix(".app") }
            let thumbs = apps.filter { $0.thumbnail != nil }.count
            print("\(r.name) \(r.build): \(all.count) apps, \(apps.count) with an icon (\(apps.filter(\.layered).count) layered, \(thumbs) thumbnails); "
                  + "scan \(tScan), disk cache \(tDisk) (\(disk.source)), memory \(tMemory) (\(memory.source)); "
                  + "caches agree: \(disk.apps == apps && memory.apps == apps)")
            print("    " + apps.map { $0.name + ($0.layered ? "" : " (flat)") }.joined(separator: ", "))
            guard let dir else { continue }
            for app in apps.filter(\.layered).prefix(n) {
                t = CFAbsoluteTimeGetCurrent()
                do {
                    let source = try IconImport.source(for: URL(fileURLWithPath: app.path))
                    let result = try IconImport.makeIcon(catalog: source.catalog, name: source.iconName ?? "AppIcon",
                                                         title: "\(r.name) \(app.name)", in: dir, iconFile: source.iconFile)
                    let doc = try IconFile.read(result.url)
                    print("    import \(app.name): \(doc.groups.count) groups, \(doc.groups.reduce(0) { $0 + $1.layers.count }) layers, \(ms(t))")
                } catch {
                    print("    import \(app.name): \(error.localizedDescription)")
                }
            }
        }
    }
}

extension SelfTest {
    /// --graphiccheck dir [--filter text] [--limit n] [--bitmap] [--keep]: converts every graphic icon recipe, renders the
    /// saved .icon with ictool (macOS) and compares Default, Dark, Clear Light and Clear Dark with the system's renders;
    /// prints each recipe's levels off, a summary per appearance and the worst ones (their renders kept in dir/renders).
    static func runGraphicCheck() {
        let i = arguments.firstIndex(of: "--graphiccheck")!
        guard i + 1 < arguments.count else { exit(2) }
        let dir = URL(fileURLWithPath: arguments[i + 1])
        let fm = FileManager.default
        try? fm.createDirectory(at: dir.appendingPathComponent("renders"), withIntermediateDirectories: true)
        if let problem = GRGraphicIcon.loadProblem() { print(problem); exit(3) }
        var t = CFAbsoluteTimeGetCurrent()
        var recipes = GraphicIcons.recipes(rescan: true).recipes
        print(String(format: "%d recipes (scan %.0f ms)", recipes.count, (CFAbsoluteTimeGetCurrent() - t) * 1000))
        if let f = value("--filter") { recipes = recipes.filter { $0.id.contains(f) || $0.title.localizedCaseInsensitiveContains(f) || $0.symbol.contains(f) } }
        if let n = value("--limit").flatMap(Int.init) { recipes = Array(recipes.prefix(n)) }
        let checked: [(GRGraphicAppearance, String)] = [(.light, "Default"), (.dark, "Dark"), (.clearLight, "ClearLight"), (.clearDark, "ClearDark")]
        // means/maxes: inside the plate (24 px in from its edge, where the two renderers' icon shapes differ); plate: all of it.
        var results: [(recipe: GraphicRecipe, vector: Bool, means: [Double], maxes: [Int], plate: [Double])] = []
        var failures: [String] = []
        var convertMs: [Double] = []
        var vectorCounts: [Int: Int] = [:]   // appearances (of Default, Dark, Mono) with a vector symbol → recipes
        for r in recipes {
            do {
                t = CFAbsoluteTimeGetCurrent()
                let c = try GraphicIcons.makeIcon(r, in: dir.appendingPathComponent("work"), bitmapOnly: arguments.contains("--bitmap"))
                convertMs.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
                let saved = dir.appendingPathComponent(IconImport.safe(r.id) + ".icon")
                try? fm.removeItem(at: saved)
                try IconFile.write(try IconFile.read(c.result.url), to: saved)
                var means: [Double] = [], maxes: [Int] = [], plate: [Double] = []
                for (appearance, rendition) in checked {
                    let out = dir.appendingPathComponent("renders/\(IconImport.safe(r.id))-\(rendition).png")
                    // The system draws the macOS icon grid: the plate in the middle 824 of 1024 px, its shadow around it.
                    // ictool's plate fills its image, so it renders at 824 px and is compared with that part.
                    // The system's render is extended-range half float with headroom: drawn straight into 8 bits it is tone mapped
                    // (3.4 levels off in Default), so it goes through a Display P3 PNG first, as ictool writes its own.
                    let systemFile = dir.appendingPathComponent("renders/\(IconImport.safe(r.id))-\(rendition)-system.png")
                    guard let full = c.renders[appearance], full.width == 1024,
                          let crop = full.cropping(to: CGRect(x: 100, y: 100, width: 824, height: 824)),
                          Rasterizer.writePNG(crop, to: systemFile), let system = Rasterizer.load(path: systemFile.path),
                          let ours = ictoolRender(saved, rendition: rendition, platform: "macOS", to: out, size: 824) else {
                        means.append(.nan); maxes.append(0); plate.append(.nan); continue
                    }
                    let d = levels(system, ours, size: 824), inner = levels(system, ours, size: 824, inset: 24)
                    means.append(inner.mean); maxes.append(inner.max); plate.append(d.mean)
                }
                results.append((r, c.vector, means, maxes, plate))
                if r.stack == nil { vectorCounts[c.vectorAppearances, default: 0] += 1 }
                print("\(r.title) (\(r.id), " + (r.stack.map { "layered \($0)" } ?? "\(r.symbol), vector in \(c.vectorAppearances) of 3") + "): "
                      + checked.indices.map { String(format: "%@ %.2f (plate %.2f)", checked[$0].1, means[$0], plate[$0]) }.joined(separator: " "))
            } catch {
                failures.append("\(r.id): \(error.localizedDescription)")
            }
        }
        print("---")
        for (k, (_, rendition)) in checked.enumerated() {
            let m = results.map { $0.means[k] }.filter { !$0.isNaN }
            let within1 = m.filter { $0 <= 1 }.count
            let p = results.map { $0.plate[k] }.filter { !$0.isNaN }
            print(String(format: "%@: inside the plate mean %.2f levels, median %.2f, %d of %d within 1 level, worst %.2f; whole plate mean %.2f", rendition,
                         m.reduce(0, +) / Double(max(1, m.count)), m.sorted()[safe: m.count / 2] ?? .nan, within1, m.count, m.max() ?? .nan,
                         p.reduce(0, +) / Double(max(1, p.count))))
        }
        print(String(format: "vector symbol in all three appearances: %d, in two: %d, in one: %d, bitmap only: %d; converting took %.0f ms median",
                     vectorCounts[3] ?? 0, vectorCounts[2] ?? 0, vectorCounts[1] ?? 0, vectorCounts[0] ?? 0, convertMs.sorted()[safe: convertMs.count / 2] ?? 0))
        print("worst:")
        func worst(_ m: [Double]) -> Double { m.filter { !$0.isNaN }.max() ?? 0 }
        for x in results.sorted(by: { worst($0.means) > worst($1.means) }).prefix(15) {
            let keys: [String] = x.recipe.recipe.map { "\($0.key)=\($0.value)" }.sorted()
            var parts: [String] = []
            for k in checked.indices { parts.append(String(format: "%@ %.2f/%d", checked[k].1, x.means[k], x.maxes[k])) }
            print("  \(x.recipe.title) (\(x.recipe.id), \(x.recipe.stack.map { "layered " + $0 } ?? keys.joined(separator: " ")))\(x.vector ? "" : " bitmap"): " + parts.joined(separator: " "))
        }
        for f in failures { print("failed: " + f) }
        if !arguments.contains("--keep") { try? fm.removeItem(at: dir.appendingPathComponent("work")) }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

extension SelfTest {
    /// --simstacks dir [--simruntime name] [--filter word] [--ios]: rescans a simulator runtime and imports every row that
    /// is not an app's own icon (alternates, system bundles' stacks), then compares ictool's renders of each with the
    /// catalog's stack drawn by IconRendering, inside the plate, as --graphiccheck does: macOS at 824 px. (--ios: ictool's
    /// iOS render at 1024 px. It draws the system-light / system-dark backgrounds 3–8 levels off IconRendering's, for
    /// any device class, while the .icon keeps the same named background.)
    static func runSimStacks() {
        let i = arguments.firstIndex(of: "--simstacks")!
        guard i + 1 < arguments.count else { exit(2) }
        let dir = URL(fileURLWithPath: arguments[i + 1])
        let fm = FileManager.default
        try? fm.createDirectory(at: dir.appendingPathComponent("renders"), withIntermediateDirectories: true)
        let runtimes = SimulatorIcons.runtimes()
        guard let r = value("--simruntime").flatMap({ q in runtimes.first { $0.name.contains(q) || $0.build == q } })
                ?? runtimes.first(where: { $0.platform == "iOS" }) else { print("no runtime"); exit(3) }
        var t = CFAbsoluteTimeGetCurrent()
        var rows = SimulatorIcons.others(in: r, rescan: true).apps
        print(String(format: "%@ (%@): %d other icons (scan %.0f ms)", r.name, r.build, rows.count, (CFAbsoluteTimeGetCurrent() - t) * 1000))
        if let f = value("--filter") { rows = rows.filter { $0.name.localizedCaseInsensitiveContains(f) || $0.stack!.localizedCaseInsensitiveContains(f) } }
        let checked: [(String, Bool, Bool)] = [("Default", false, false), ("Dark", true, false), ("ClearLight", false, true), ("ClearDark", true, true)]
        var means = [[Double]](repeating: [], count: checked.count)
        for row in rows {
            guard let stack = row.stack, let car = row.catalog, let catalog = try? GRCatalog(url: URL(fileURLWithPath: car)) else { continue }
            do {
                t = CFAbsoluteTimeGetCurrent()
                let name = IconImport.safe(row.name)
                let result = try IconImport.makeIcon(catalog: URL(fileURLWithPath: car), name: stack, title: row.name, in: dir.appendingPathComponent("work"))
                let saved = dir.appendingPathComponent(name + ".icon")
                try? fm.removeItem(at: saved)
                try IconFile.write(try IconFile.read(result.url), to: saved)
                let ms = (CFAbsoluteTimeGetCurrent() - t) * 1000
                var parts: [String] = []
                for (k, (rendition, dark, clear)) in checked.enumerated() {
                    let systemFile = dir.appendingPathComponent("renders/\(name)-\(rendition)-system.png")
                    let ios = arguments.contains("--ios"), side = ios ? 1024 : 824
                    guard let full = catalog.renderStack(stack, dark: dark, clear: clear, pixels: CGFloat(side), deviceClass: ios ? 0 : 7),
                          Rasterizer.writePNG(full, to: systemFile), let system = Rasterizer.load(path: systemFile.path),
                          let ours = ictoolRender(saved, rendition: rendition, platform: ios ? "iOS" : "macOS",
                                                  to: dir.appendingPathComponent("renders/\(name)-\(rendition).png"), size: side) else {
                        parts.append("\(rendition) –"); continue
                    }
                    let d = levels(system, ours, size: side, rendition: rendition)
                    means[k].append(d.mean)
                    parts.append(String(format: "%@ %.2f/%d", rendition, d.mean, d.max))
                }
                print(String(format: "%@ (%@, %@, %.0f ms): ", row.name, stack, row.kind, ms) + parts.joined(separator: " "))
            } catch {
                print("\(row.name): failed: \(error.localizedDescription)")
            }
        }
        print("---")
        for (k, (rendition, _, _)) in checked.enumerated() {
            let m = means[k]
            print(String(format: "%@: %@ mean %.2f levels, %d of %d within 1 level, worst %.2f", rendition,
                         rendition.hasPrefix("Clear") ? "whole icon (alpha included)" : "inside the plate", m.reduce(0, +) / Double(max(1, m.count)), m.filter { $0 <= 1 }.count, m.count, m.max() ?? .nan))
        }
        if !arguments.contains("--keep") { try? fm.removeItem(at: dir.appendingPathComponent("work")) }
    }
}

extension SelfTest {
    /// --langcheck dir a.app…: imports each app's icon with every language (IconImport.localize), then per localization
    /// (and the default) shows that language's layers, hides the others, and compares ictool's macOS renders (Default,
    /// Dark, Clear Light, 824 px) with the catalog's stack drawn by IconRendering in that localization.
    static func runLangCheck() {
        let i = arguments.firstIndex(of: "--langcheck")!
        guard i + 1 < arguments.count else { exit(2) }
        let dir = URL(fileURLWithPath: arguments[i + 1])
        let fm = FileManager.default
        try? fm.createDirectory(at: dir.appendingPathComponent("renders"), withIntermediateDirectories: true)
        print("system language", Locale.preferredLanguages.first ?? "–")
        for path in arguments[(i + 2)...] where !path.hasPrefix("--") {
            do {
                let source = try IconImport.source(for: URL(fileURLWithPath: path))
                guard let car = source.catalog, let catalog = try? GRCatalog(url: car) else { print(path, "no catalog"); continue }
                let names = catalog.iconStackNames()
                let name = source.iconName.flatMap { names.contains($0) ? $0 : nil } ?? names.first ?? "AppIcon"
                let locs = catalog.localizations
                let system = try IconImport.makeIcon(catalog: car, name: name, title: source.title + " system", in: dir.appendingPathComponent("work"), languages: .system)
                let result = try IconImport.makeIcon(catalog: car, name: name, title: source.title, in: dir.appendingPathComponent("work"), languages: .all)
                print("\(source.title) (\(name)): \(locs.count) localizations \(locs); system import shows \(IconImport.systemLocalization(locs) ?? "default")")
                for n in system.notes + result.notes { print("    note: " + n) }
                let jsonURL = result.url.appendingPathComponent("icon.json")
                guard let root = try JSONSerialization.jsonObject(with: Data(contentsOf: jsonURL)) as? [String: Any] else { continue }
                // Layer names "base (langs)" → base → [(name, langs)].
                var copies: [String: [(name: String, langs: [String])]] = [:]
                for g in root["groups"] as? [[String: Any]] ?? [] {
                    for l in g["layers"] as? [[String: Any]] ?? [] {
                        guard let n = l["name"] as? String, n.hasSuffix(")"), let open = n.range(of: " (", options: .backwards) else { continue }
                        let base = String(n[..<open.lowerBound]), langs = n[open.upperBound...].dropLast().components(separatedBy: ", ")
                        copies[base, default: []].append((n, langs))
                    }
                }
                print("    localized layers: " + copies.map { "\($0.key) ×\($0.value.count)" }.sorted().joined(separator: ", "))
                var worst = [String: Double]()
                for loc in [String?.none] + locs.map(Optional.some) {
                    let tag = loc ?? "default"
                    var r = root
                    var groups = r["groups"] as? [[String: Any]] ?? []
                    for gi in groups.indices {
                        var layers = groups[gi]["layers"] as? [[String: Any]] ?? []
                        for li in layers.indices {
                            guard let n = layers[li]["name"] as? String else { continue }
                            for (_, list) in copies where list.contains(where: { $0.name == n }) {
                                let pick = list.first { $0.langs.contains(tag) } ?? list.first { $0.langs.contains("default") }
                                layers[li]["hidden"] = pick?.name != n
                            }
                        }
                        groups[gi]["layers"] = layers
                    }
                    r["groups"] = groups
                    let variant = dir.appendingPathComponent("\(IconImport.safe(source.title))-\(tag).icon")
                    try? fm.removeItem(at: variant)
                    try fm.copyItem(at: result.url, to: variant)
                    try JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]).write(to: variant.appendingPathComponent("icon.json"))
                    var parts: [String] = []
                    for (rendition, dark, clear) in [("Default", false, false), ("Dark", true, false), ("ClearLight", false, true)] {
                        let systemFile = dir.appendingPathComponent("renders/\(IconImport.safe(source.title))-\(tag)-\(rendition)-system.png")
                        guard let sys = catalog.renderStack(name, dark: dark, clear: clear, pixels: 824, deviceClass: 7, localization: loc),
                              Rasterizer.writePNG(sys, to: systemFile), let reference = Rasterizer.load(path: systemFile.path),
                              let ours = ictoolRender(variant, rendition: rendition, platform: "macOS",
                                                      to: dir.appendingPathComponent("renders/\(IconImport.safe(source.title))-\(tag)-\(rendition).png"), size: 824) else {
                            parts.append("\(rendition) –"); continue
                        }
                        let d = levels(reference, ours, size: 824, rendition: rendition)
                        worst[rendition] = max(worst[rendition] ?? 0, d.mean)
                        parts.append(String(format: "%@ %.2f/%d", rendition, d.mean, d.max))
                    }
                    print("    \(tag): " + parts.joined(separator: " "))
                }
                print("    worst: " + worst.sorted { $0.key < $1.key }.map { String(format: "%@ %.2f", $0.key, $0.value) }.joined(separator: ", "))
            } catch {
                print(path, "failed:", error.localizedDescription)
            }
        }
        if !arguments.contains("--keep") { try? fm.removeItem(at: dir.appendingPathComponent("work")) }
    }
}

extension SelfTest {
    /// --calendarcheck dir: imports Calendar's dated icon for several dates, top lines and languages, and compares ictool's
    /// macOS renders with the system's (IconServices' render of the same date) in Default, Dark, Clear Light and Clear
    /// Dark, inside the plate, as --graphiccheck does. Also checks CalendarIcon.date(day:weekday:near:).
    static func runCalendarCheck() {
        let i = arguments.firstIndex(of: "--calendarcheck")!
        guard i + 1 < arguments.count else { exit(2) }
        let dir = URL(fileURLWithPath: arguments[i + 1])
        let fm = FileManager.default
        try? fm.createDirectory(at: dir.appendingPathComponent("renders"), withIntermediateDirectories: true)
        if let problem = GRGraphicIcon.loadProblem() { print(problem); exit(3) }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let cases: [CalendarIconOptions] = [
            CalendarIconOptions(date: Date()),
            CalendarIconOptions(date: f.date(from: "2026-12-25")!),
            CalendarIconOptions(date: f.date(from: "2026-12-25")!, month: true),
            CalendarIconOptions(date: f.date(from: "2027-01-05")!),
            CalendarIconOptions(date: f.date(from: "2027-03-31")!, language: "zh_CN", black: false),
            CalendarIconOptions(date: f.date(from: "2027-03-31")!, month: true, language: "zh_CN", black: false),
            CalendarIconOptions(date: f.date(from: "2027-03-31")!, language: "zh_TW", black: true),
            CalendarIconOptions(date: f.date(from: "2026-11-23")!, language: "ja", black: true),
            CalendarIconOptions(date: f.date(from: "2026-11-23")!, language: "ja", black: false),
            CalendarIconOptions(date: f.date(from: "2026-11-23")!, month: true, language: "ko", black: true),
            CalendarIconOptions(date: f.date(from: "2026-11-23")!, language: "en", black: true),
            CalendarIconOptions(date: f.date(from: "2026-11-22")!, language: "ar", black: false),
            CalendarIconOptions(date: f.date(from: "2026-11-22")!, language: "de", black: false),
            CalendarIconOptions(date: f.date(from: "2026-11-22")!, language: "de", black: false, vectorText: false),
        ]
        let checked: [(GRGraphicAppearance, String)] = [(.light, "Default"), (.dark, "Dark"), (.clearLight, "ClearLight"), (.clearDark, "ClearDark")]
        var worst = [String: Double]()
        for o in cases {
            do {
                let t = CFAbsoluteTimeGetCurrent()
                let c = try CalendarIcon.makeIcon(o, in: dir.appendingPathComponent("work"))
                let ms = (CFAbsoluteTimeGetCurrent() - t) * 1000
                let name = IconImport.safe(o.title)
                let saved = dir.appendingPathComponent(name + ".icon")
                try? fm.removeItem(at: saved)
                let doc = try IconFile.read(c.result.url)
                try IconFile.write(doc, to: saved)
                var parts: [String] = []
                for (appearance, rendition) in checked {
                    let systemFile = dir.appendingPathComponent("renders/\(name)-\(rendition)-system.png")
                    guard let full = c.renders[appearance], full.width == 1024,
                          let crop = full.cropping(to: CGRect(x: 100, y: 100, width: 824, height: 824)),
                          Rasterizer.writePNG(crop, to: systemFile), let system = Rasterizer.load(path: systemFile.path),
                          let ours = ictoolRender(saved, rendition: rendition, platform: "macOS", to: dir.appendingPathComponent("renders/\(name)-\(rendition).png"), size: 824) else {
                        parts.append("\(rendition) –"); continue
                    }
                    let d = levels(system, ours, size: 824, rendition: rendition)
                    worst[rendition] = max(worst[rendition] ?? 0, d.mean)
                    parts.append(String(format: "%@ %.2f/%d", rendition, d.mean, d.max))
                }
                let layers = doc.groups.flatMap { g in g.layers.map { g.name + "/" + $0.name } }
                print(String(format: "%@ [%@] (%.0f ms, %d groups: %@): ", o.title, o.localeIdentifier, ms, doc.groups.count, layers.joined(separator: ", ")) + parts.joined(separator: " "))
                print("   text: " + CalendarIcon.lastFit.joined(separator: "; "))
            } catch {
                print("\(o.title): failed: \(error.localizedDescription)")
            }
        }
        print("worst: " + worst.sorted { $0.key < $1.key }.map { String(format: "%@ %.2f", $0.key, $0.value) }.joined(separator: ", "))
        // Every weekday for the 31st and the 29th of February: found, right day and weekday, nearest first.
        let cal = Calendar.current
        var misses: [String] = []
        for day in [1, 13, 29, 31] {
            for w in 1...7 {
                guard let d = CalendarIcon.date(day: day, weekday: w, near: Date(), calendar: cal),
                      cal.component(.day, from: d) == day, cal.component(.weekday, from: d) == w else { misses.append("\(day)/\(w)"); continue }
            }
        }
        let leap = CalendarIcon.date(day: 29, weekday: 2, near: f.date(from: "2026-02-10")!, calendar: cal)
        print("date(day:weekday:near:): \(misses.isEmpty ? "all 28 found" : "missed \(misses)"); 29th on a Monday near 2026-02-10: \(leap.map { f.string(from: $0) } ?? "none")")
        if !arguments.contains("--keep") { try? fm.removeItem(at: dir.appendingPathComponent("work")) }
    }
}

extension SelfTest {
    /// --clockcheck dir: imports Clock's icon at several times, angles and numerals, and compares ictool's macOS renders
    /// with the system's (IconServices' render of the same hands) in Default, Dark, Clear Light and Clear Dark, as
    /// --calendarcheck does. A case with the second hand is imported too (the system draws none to compare with), and
    /// the time ↔ angles conversions are checked.
    static func runClockCheck() {
        let i = arguments.firstIndex(of: "--clockcheck")!
        guard i + 1 < arguments.count else { exit(2) }
        let dir = URL(fileURLWithPath: arguments[i + 1])
        let fm = FileManager.default
        try? fm.createDirectory(at: dir.appendingPathComponent("renders"), withIntermediateDirectories: true)
        if let problem = GRGraphicIcon.loadProblem() { print(problem); exit(3) }
        func time(_ h: Int, _ m: Int, _ s: Int = 0, _ n: ClockIconOptions.Numerals = .latin) -> ClockIconOptions {
            var o = ClockIconOptions(); o.hour = h; o.minute = m; o.second = s; o.numerals = n; return o
        }
        func angles(_ h: Double, _ m: Double, _ s: Double = 180, second: Bool = false) -> ClockIconOptions {
            var o = ClockIconOptions(); o.mode = .angles; o.hourAngle = h; o.minuteAngle = m; o.secondAngle = s; o.secondHand = second; o.numerals = .latin; return o
        }
        let cases: [ClockIconOptions] = [
            time(10, 31), time(0, 0), time(3, 0), time(6, 30), time(21, 47, 12), time(10, 9, 30, .arabic), time(4, 20, 0, .devanagari),
            angles(306, 54), angles(300, 60), angles(90, 90),
        ]
        let checked: [(GRGraphicAppearance, String)] = [(.light, "Default"), (.dark, "Dark"), (.clearLight, "ClearLight"), (.clearDark, "ClearDark")]
        var worst = [String: Double]()
        for o in cases + [angles(306, 54, 180, second: true)] {
            do {
                let t = CFAbsoluteTimeGetCurrent()
                let c = try ClockIcon.makeIcon(o, in: dir.appendingPathComponent("work"))
                let ms = (CFAbsoluteTimeGetCurrent() - t) * 1000
                let name = IconImport.safe(o.title)
                let saved = dir.appendingPathComponent(name + ".icon")
                try? fm.removeItem(at: saved)
                let doc = try IconFile.read(c.result.url)
                try IconFile.write(doc, to: saved)
                var parts: [String] = []
                for (appearance, rendition) in checked {
                    let systemFile = dir.appendingPathComponent("renders/\(name)-\(rendition)-system.png")
                    guard let full = c.renders[appearance], full.width == 1024,
                          let crop = full.cropping(to: CGRect(x: 100, y: 100, width: 824, height: 824)),
                          Rasterizer.writePNG(crop, to: systemFile), let system = Rasterizer.load(path: systemFile.path),
                          let ours = ictoolRender(saved, rendition: rendition, platform: "macOS", to: dir.appendingPathComponent("renders/\(name)-\(rendition).png"), size: 824) else {
                        parts.append("\(rendition) –"); continue
                    }
                    if o.secondHand { parts.append("\(rendition) rendered"); continue }
                    let d = levels(system, ours, size: 824, rendition: rendition)
                    worst[rendition] = max(worst[rendition] ?? 0, d.mean)
                    parts.append(String(format: "%@ %.2f/%d", rendition, d.mean, d.max))
                }
                let layers = doc.groups.flatMap { g in g.layers.map { g.name + "/" + $0.name } }
                let a = o.angles
                print(String(format: "%@ [%.1f° %.1f°] (%.0f ms, %d groups: %@): ", o.title, a.hour, a.minute, ms, doc.groups.count, layers.joined(separator: ", "))
                      + parts.joined(separator: " ") + (c.result.notes.isEmpty ? "" : " notes: \(c.result.notes)"))
            } catch {
                print("\(o.title): failed: \(error.localizedDescription)")
            }
        }
        print("worst: " + worst.sorted { $0.key < $1.key }.map { String(format: "%@ %.2f", $0.key, $0.value) }.joined(separator: ", "))
        // Time → angles → time gives the time back, for every minute of a day and a few seconds.
        var misses = 0
        for h in 0..<24 { for m in 0..<60 { for s in [0, 17, 59] {
            var o = time(h, m, s); o.takeAngles(); o.takeTime()
            if (o.hour % 12, o.minute, o.second) != (h % 12, m, s) { misses += 1 }
        } } }
        print("time ↔ angles: \(misses == 0 ? "all 4320 times round-trip" : "\(misses) times off")")
        if !arguments.contains("--keep") { try? fm.removeItem(at: dir.appendingPathComponent("work")) }
    }

    /// --rtlcheck dir a.app…: imports each app's icon and renders it left to right and right to left in Default and Dark,
    /// beside IconServices' own renders of the app (languageDirection 1 and 2). Prints which layers mirror, each Vitro
    /// render's difference from the system's in the same direction, and, for scale, the system's left-to-right render's
    /// difference from its right-to-left one. The .icon files and renders stay in dir.
    static func runRTLCheck() {
        let i = arguments.firstIndex(of: "--rtlcheck")!
        guard i + 1 < arguments.count else { exit(2) }
        let dir = URL(fileURLWithPath: arguments[i + 1])
        let fm = FileManager.default
        try? fm.createDirectory(at: dir.appendingPathComponent("renders"), withIntermediateDirectories: true)
        if let problem = GRGraphicIcon.loadProblem() { print(problem); exit(3) }
        let engine = RenderEngine()
        var worst = [String: Double]()
        for path in arguments[(i + 2)...] where !path.hasPrefix("--") {
            let app = URL(fileURLWithPath: path)
            do {
                let source = try IconImport.source(for: app)
                guard let car = source.catalog, let catalog = try? GRCatalog(url: car) else { print(path, "no catalog"); continue }
                let names = catalog.iconStackNames()
                let name = source.iconName.flatMap { names.contains($0) ? $0 : nil } ?? names.first ?? "AppIcon"
                let result = try IconImport.makeIcon(catalog: car, name: name, title: source.title, in: dir.appendingPathComponent("work"))
                let saved = dir.appendingPathComponent(IconImport.safe(source.title) + ".icon")
                try? fm.removeItem(at: saved)
                var doc = try IconFile.read(result.url)
                try IconFile.write(doc, to: saved)
                doc = try IconFile.read(saved)   // as saved: the mirroring went through icon.json
                let mirrored = doc.groups.flatMap { g in g.layers.filter { doc.mirrorable($0, in: g) }.map(\.name) }
                let all = doc.groups.reduce(0) { $0 + $1.layers.count }
                var parts: [String] = []
                for (appearance, a) in [(GRGraphicAppearance.light, Appearance.default), (.dark, .dark)] {
                    var system: [Bool: CGImage] = [:], ours: [Bool: CGImage] = [:]
                    for rtl in [false, true] {
                        let tag = "\(IconImport.safe(source.title))-\(a.rawValue)-\(rtl ? "rtl" : "ltr")"
                        let file = dir.appendingPathComponent("renders/\(tag)-system.png")
                        if let full = GRGraphicIcon.renderApp(app, appearance: appearance, rightToLeft: rtl, points: 512), full.width == 1024,
                           let crop = full.cropping(to: CGRect(x: 100, y: 100, width: 824, height: 824)),
                           Rasterizer.writePNG(crop, to: file) { system[rtl] = Rasterizer.load(path: file.path) }
                        var d = doc
                        d.appearance = a
                        d.showCurrent()
                        d.rightToLeft = rtl ? true : nil
                        if let image = engine.render(d, scale: 824.0 / 1024, cached: false, supersample: 2).image {
                            let out = dir.appendingPathComponent("renders/\(tag).png")
                            if Rasterizer.writePNG(image, to: out) { ours[rtl] = Rasterizer.load(path: out.path) }
                        }
                    }
                    guard let sl = system[false], let sr = system[true], let vl = ours[false], let vr = ours[true] else {
                        parts.append("\(a.title) –"); continue
                    }
                    let rendition = a == .dark ? "Dark" : "Default"
                    let l = levels(sl, vl, size: 824, rendition: rendition), r = levels(sr, vr, size: 824, rendition: rendition)
                    let unflipped = levels(sr, vl, size: 824, rendition: rendition), scale = levels(sl, sr, size: 824, rendition: rendition)
                    worst[a.title + " LTR"] = max(worst[a.title + " LTR"] ?? 0, l.mean)
                    worst[a.title + " RTL"] = max(worst[a.title + " RTL"] ?? 0, r.mean)
                    parts.append(String(format: "%@ LTR %.2f RTL %.2f (unmirrored %.2f; system LTR↔RTL %.2f)", a.title, l.mean, r.mean, unflipped.mean, scale.mean))
                }
                print("\(source.title): \(mirrored.count)/\(all) layers mirror [\(mirrored.joined(separator: ", "))]; " + parts.joined(separator: "; "))
            } catch {
                print("\(path): failed: \(error.localizedDescription)")
            }
        }
        print("worst: " + worst.sorted { $0.key < $1.key }.map { String(format: "%@ %.2f", $0.key, $0.value) }.joined(separator: ", "))
        print("crossings: " + rtlCrossings())
        if !arguments.contains("--keep") { try? fm.removeItem(at: dir.appendingPathComponent("work")) }
    }

    /// Two text layers that cross, one crossing flipped: right to left, the mirror image of that crossing is the flipped
    /// one, and flipping a crossing there is stored where it lies left to right.
    static func rtlCrossings() -> String {
        var doc = IconFile.newDocument()
        var a = LayerModel(name: "F", kind: .text, x: 512, y: 512)
        a.text = "F"; a.fontSize = 700
        var b = LayerModel(name: "Z", kind: .text, x: 512, y: 512)
        b.text = "Z"; b.fontSize = 700
        var g = GroupModel(name: "Group", layers: [a, b])
        g.crossingStyle = .edge
        g.mirror = true
        doc.groups = [g]
        let finder = CrossingFinder()
        let ltr = finder.find(doc.groups[0], document: doc).crossings
        guard ltr.count >= 2, let pick = ltr.min(by: { $0.center.x < $1.center.x }), abs(pick.center.x - 512) > 20 else { return "no off-centre crossing to test (\(ltr.count))" }
        doc.cycleCrossing(CrossingMarker(group: g.id, lower: pick.lower, upper: pick.upper, center: pick.center, size: pick.size, state: pick.state))
        doc.rightToLeft = true
        let rtl = finder.find(doc.groups[0], document: doc).crossings
        let flipped = rtl.filter { $0.state == .flipped }
        guard flipped.count == 1, let f = flipped.first, abs(f.center.x - (1024 - pick.center.x)) < 2, abs(f.center.y - pick.center.y) < 2 else {
            return "FAILED: flipped right to left at \(flipped.map(\.center)), expected (\(1024 - pick.center.x), \(pick.center.y))"
        }
        // Flip it back right to left: left to right it is unflipped again.
        doc.cycleCrossing(CrossingMarker(group: g.id, lower: f.lower, upper: f.upper, center: f.center, size: f.size, state: f.state))
        doc.cycleCrossing(CrossingMarker(group: g.id, lower: f.lower, upper: f.upper, center: f.center, size: f.size, state: .merged))
        doc.rightToLeft = nil
        let back = finder.find(doc.groups[0], document: doc).crossings
        guard back.allSatisfy({ $0.state == .normal }) else { return "FAILED: left to right after cycling right to left: \(back.map(\.state))" }
        return "ok (\(ltr.count) crossings; (\(Int(pick.center.x)), \(Int(pick.center.y))) flipped shows at (\(Int(f.center.x)), \(Int(f.center.y))) right to left)"
    }
}
