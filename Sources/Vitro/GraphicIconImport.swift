import AppKit
import GlassRenderer
import SwiftUI
import UniformTypeIdentifiers

// File ▸ Import System Graphic Icon…: macOS "graphic icons" (System Settings panes, many document and device types),
// which IconServices draws at run time from a recipe instead of shipping artwork. A recipe is an
// ISGraphicIconConfiguration in a type declaration's UTTypeIcons (or inline in a bundle's CFBundleIcons):
// ISSymbolName, ISEnclosureColor, ISSymbolColor, ISRenderingMode and rarely ISSymbolVariant (macOS 27.2: 409 recipes,
// 219 of them in CoreTypes.bundle, 109 in ExtensionKit extensions).
//
// The importer reads back what the system builds from a recipe (GRGraphicIcon.m): per appearance, the Icon Composer
// layer stack it hands to IconRendering, and turns those into an icon.json with IconImport's builder, so material
// settings (lighting, specular, shadow, translucency, Glass) are the system's own, not Vitro's defaults. The symbol is
// a bitmap in the system's stack; when it is drawn in one colour it becomes an SVG of the system's own outline with that
// colour as the layer's fill, else the bitmap stays (hierarchical and multicolour symbols).
//
// Appearances: Default and Dark are the system's (0, 0) and (1, 0); Icon Composer's Mono ("tinted") values, which Clear
// and Tinted show, come from Clear Light (0, 2). The system draws Tinted when the icon is shown, so only Default, Dark,
// Clear Light and Clear Dark have a system render to compare with.
//
// The list also holds the system's layered icons that are not apps: a type declaration whose UTTypeIconName names an
// Icon Composer layer stack in its bundle's catalog (macOS 27.2: 27 in CoreTypes.bundle, among them AirDrop, Apple
// Intelligence, Siri, Passwords and iCloud's). Those import like an app's icon (IconImport); IconServices' render of the
// type is what they are compared with. Stacks that no type declaration names (alternate icons, and those nothing names:
// SystemStacks.swift) are listed too, from a scan of every catalog; their reference is the catalog's own stack drawn by
// IconRendering (GRCatalog.renderStack), which is what IconServices does with a type's stack.

struct GraphicRecipe: Codable, Hashable, Identifiable {
    var id: String            // the type identifier, or the bundle identifier for a recipe inside CFBundleIcons
    var title: String
    var recipe: [String: String]
    var source: String        // the Info.plist it came from
    var stack: String?        // a layered icon instead: the stack's name in `catalog` (the recipe is empty)
    var catalog: String?
    var role: FoundStack.Role?   // for a stack: .type when a type declaration names it (`id` is that type)
    var symbol: String { recipe["ISSymbolName"] ?? "" }
    /// What the list shows under the title: the symbol, or the layer stack.
    var detail: String {
        guard let stack else { return symbol }
        switch role {
        case .alternate?: return "Alternate icon: " + stack
        case .other?: return "Layered icon (unused): " + stack
        default: return "Layered icon: " + stack
        }
    }
}

enum GraphicIcons {
    static let cacheVersion = 4
    private static let lock = NSLock()
    private static var known: [GraphicRecipe]?

    static var cacheFolder: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let build = ProcessInfo.processInfo.operatingSystemVersionString.filter { $0.isLetter || $0.isNumber || $0 == "." }
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Vitro").appendingPathComponent("GraphicIcons")
            .appendingPathComponent(build)
    }

    /// Every recipe on this Mac, by title: from memory, else the disk cache (per OS build), else a scan.
    static func recipes(rescan: Bool = false) -> (recipes: [GraphicRecipe], source: String) {
        lock.lock()
        if !rescan, let k = known { lock.unlock(); return (k, "memory") }
        lock.unlock()
        struct Index: Codable { var version: Int; var recipes: [GraphicRecipe] }
        let index = cacheFolder.appendingPathComponent("index.json")
        if !rescan, let data = try? Data(contentsOf: index), let i = try? JSONDecoder().decode(Index.self, from: data), i.version == cacheVersion {
            lock.lock(); known = i.recipes; lock.unlock()
            return (i.recipes, "disk")
        }
        let found = scan()
        try? FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(Index(version: cacheVersion, recipes: found)) { try? data.write(to: index, options: .atomic) }
        lock.lock(); known = found; lock.unlock()
        return (found, "scan")
    }

    /// Reads the Info.plists where recipes live: CoreTypes.bundle, ExtensionKit extensions, CoreServices and system apps
    /// with their plug-ins, and the plug-ins inside frameworks.
    static func scan() -> [GraphicRecipe] {
        let fm = FileManager.default
        var plists: [URL] = [URL(fileURLWithPath: "/System/Library/CoreServices/CoreTypes.bundle/Contents/Info.plist")]
        var walked = [("/System/Library/ExtensionKit/Extensions", 1), ("/System/Library/CoreServices", 2), ("/System/Library/PreferencePanes", 1),
                      ("/System/Applications", 2), ("/System/Library/PrivateFrameworks", 2), ("/System/Library/Frameworks", 2)]
            .flatMap { SystemStacks.bundles(in: $0.0, depth: $0.1) }
        // Xcode's own types (Xcode Cloud, Xcode Intelligence) and the stacks in its apps and plug-ins.
        for x in ((try? fm.contentsOfDirectory(atPath: "/Applications")) ?? []) where x.hasPrefix("Xcode") && x.hasSuffix(".app") {
            walked += ["/Applications/" + x] + SystemStacks.bundles(in: "/Applications/" + x + "/Contents", depth: 2, enter: ["Applications", "SharedFrameworks", "PlugIns", "Frameworks"])
        }

        for b in walked where !b.hasSuffix(".framework") {
            let info = b + "/Contents/Info.plist"
            if fm.fileExists(atPath: info) { plists.append(URL(fileURLWithPath: info)) }
        }
        var out: [String: GraphicRecipe] = [:]
        var stacks: [String: Set<String>] = [:]       // catalog → its layer stacks' names
        var stacksTaken = Set<String>()               // catalog/stack, listed once (SiriIcon serves two types)
        for url in plists {
            guard let p = NSDictionary(contentsOf: url) as? [String: Any] else { continue }
            let catalog = url.deletingLastPathComponent().appendingPathComponent("Resources/Assets.car").path
            func take(_ icons: Any?, id: String?, title: String) {
                guard let id else { return }
                // A document type that names an app's stack with text, a badge or a background (macOS Help bundles:
                // Tips' AppIcon and "HELP") is drawn as a page with the icon on it, not as the stack.
                let typeIcons = icons as? [String: Any] ?? [:]
                if let name = typeIcons["UTTypeIconName"] as? String, out[id] == nil,
                   !["UTTypeIconText", "UTTypeIconBadgeName", "UTTypeIconBackgroundName"].contains(where: { typeIcons[$0] != nil }) {
                    if stacks[catalog] == nil {
                        stacks[catalog] = fm.fileExists(atPath: catalog) ? Set((try? IconImport.stackNames(URL(fileURLWithPath: catalog))) ?? []) : []
                    }
                    if stacks[catalog]!.contains(name), stacksTaken.insert(catalog + "/" + name).inserted {
                        out[id] = GraphicRecipe(id: id, title: layeredTitle(title, stack: name), recipe: [:], source: url.path, stack: name,
                                                catalog: catalog, role: .type)
                    }
                    return
                }
                guard let config = (icons as? [String: Any])?["ISGraphicIconConfiguration"] as? [String: Any],
                      config["ISSymbolName"] is String else { return }
                var recipe: [String: String] = [:]
                for (k, v) in config { if let s = v as? String { recipe[k] = s } else if let n = v as? NSNumber { recipe[k] = n.stringValue } }
                if out[id] == nil { out[id] = GraphicRecipe(id: id, title: title, recipe: recipe, source: url.path) }
            }
            for key in ["UTExportedTypeDeclarations", "UTImportedTypeDeclarations"] {
                for t in p[key] as? [[String: Any]] ?? [] {
                    let id = t["UTTypeIdentifier"] as? String
                    take(t["UTTypeIcons"], id: id, title: title(type: id, declared: t["UTTypeDescription"] as? String))
                }
            }
            let name = p["CFBundleDisplayName"] as? String ?? p["CFBundleName"] as? String ?? url.deletingLastPathComponent().deletingLastPathComponent().deletingPathExtension().lastPathComponent
            take(p["CFBundleIcons"], id: p["CFBundleIdentifier"] as? String, title: name)
        }
        // Some layered icons are in two catalogs (CoreTypes and iCloud's) under one title: listed once, CoreTypes' first.
        var titles = Set<String>()
        let layered = out.values.filter { $0.stack != nil }.sorted { ($0.source.contains("CoreTypes") ? 0 : 1, $0.id) < ($1.source.contains("CoreTypes") ? 0 : 1, $1.id) }
        for r in layered where !titles.insert(r.title).inserted { out[r.id] = nil }
        // The stacks no type declaration names: alternate icons, unused ones, and the own icons of bundles that are not
        // apps (extensions, plug-ins: Import Icon from App takes apps only).
        for f in SystemStacks.scan(catalogs: SystemStacks.catalogs(in: walked))
        where (f.role != .type && (f.role != .app || !f.bundle.hasSuffix(".app"))) && stacksTaken.insert(f.catalog + "/" + f.stack).inserted {
            let id = f.catalog + "#" + f.stack
            out[id] = GraphicRecipe(id: id, title: SystemStacks.title(f), recipe: [:], source: f.bundle, stack: f.stack, catalog: f.catalog, role: f.role)
        }
        // The same stack in several catalogs is listed once: type icons first, then CoreTypes', then by path.
        var prints = Set<Data>()
        let order = out.values.filter { $0.stack != nil }.sorted {
            ($0.role == .type ? 0 : 1, $0.source.contains("CoreTypes") ? 0 : 1, $0.id) < ($1.role == .type ? 0 : 1, $1.source.contains("CoreTypes") ? 0 : 1, $1.id)
        }
        for r in order {
            guard let c = r.catalog, let s = r.stack, let p = SystemStacks.fingerprint(catalog: c, stack: s) else { continue }
            if !prints.insert(p).inserted { out[r.id] = nil }
        }
        // Different stacks under one title (PassKitCore's and PassKitUI's Wallet): the bundle's name after it.
        let titled = Dictionary(grouping: out.values.filter { $0.stack != nil && $0.role != .type }, by: \.title)
        for (_, rs) in titled where rs.count > 1 {
            for r in rs { out[r.id]?.title += " (" + URL(fileURLWithPath: r.source).lastPathComponent + ")" }
        }
        return out.values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// A type's localized description without " Graphic Icon"; for the generic ones some declarations use ("data",
    /// "Graphic Icon"), its identifier's last part in words ("…screentime.pickups" → "Pickups").
    private static func title(type: String?, declared: String?) -> String {
        var t = type.flatMap { UTType($0)?.localizedDescription } ?? declared ?? ""
        for suffix in [" Graphic Icon", " graphic icon"] where t.hasSuffix(suffix) { t = String(t.dropLast(suffix.count)) }
        if ["", "data", "graphic icon", "content"].contains(t.lowercased()) || t == type {
            t = words(type?.split(separator: ".").last.map(String.init) ?? "Icon")
        }
        return t
    }

    /// "AirDrop Application Icon" → "AirDrop", "Siri Application Icon Gen 2" → "Siri Gen 2"; the stack's name in words
    /// when the description is only that.
    private static func layeredTitle(_ t: String, stack: String) -> String {
        var t = t
        for word in [" Application Icon", " App Icon"] { t = t.replacingOccurrences(of: word, with: "") }
        if t.hasSuffix(" Icon") { t = String(t.dropLast(5)) }
        return t.isEmpty || t.contains(".") ? words(stack) : t
    }

    /// "passcodeActivity" → "Passcode Activity", "ask-to-buy" → "Ask To Buy".
    static func words(_ s: String) -> String {
        var out = "", previous: Character?
        for c in s {
            if c == "-" || c == "_" { out.append(" ") }
            else if c.isUppercase, let p = previous, p.isLowercase { out.append(" "); out.append(c) }
            else { out.append(c) }
            previous = c
        }
        return out.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    // MARK: Converting

    struct Converted {
        var result: IconImport.Result
        var vector: Bool          // the symbol became an SVG in every appearance
        var vectorAppearances = 0
        var renders: [GRGraphicAppearance: CGImage]
    }

    /// Writes `recipe` as `folder/title.icon`, with the system's renders (1024 px) for comparing.
    static func makeIcon(_ recipe: GraphicRecipe, in folder: URL, bitmapOnly: Bool = false) throws -> Converted {
        if let stack = recipe.stack, let catalog = recipe.catalog {
            let result = try IconImport.makeIcon(catalog: URL(fileURLWithPath: catalog), name: stack, title: recipe.title, in: folder)
            var renders: [GRGraphicAppearance: CGImage] = [:]
            for a in [GRGraphicAppearance.light, .dark, .clearLight, .clearDark] {
                renders[a] = systemRender(recipe, appearance: a, points: 512)
            }
            return Converted(result: result, vector: true, vectorAppearances: 3, renders: renders)
        }
        var stacks: [(variant: String, stack: [String: Any])] = []
        var renders: [GRGraphicAppearance: CGImage] = [:]
        for (variant, appearance) in [("light", GRGraphicAppearance.light), ("dark", .dark), ("tinted", .clearLight), ("", .clearDark)] {
            var render: Unmanaged<CGImage>?
            let raw = try GRGraphicIcon.stack(forRecipe: recipe.recipe, appearance: appearance, points: 512, render: &render)
            if let r = render?.takeRetainedValue() { renders[appearance] = r }
            guard !variant.isEmpty, var stack = raw as? [String: Any] else { continue }
            // Dark's background reaches IconRendering as a one-colour gradient of grey 0.1922 (device RGB), which it
            // draws as System Dark (31 → 15 of 255 top to bottom, see Fill.systemDarkColors): ictool would derive a lighter gradient from it.
            if appearance == .dark, var bg = stack["background"] as? [String: Any], (bg["gradientType"] as? NSNumber)?.intValue == 0,
               let c = (bg["colors"] as? [Any])?.first.map({ $0 as! CGColor }), let k = c.components, k.count >= 3,
               k[0...2].allSatisfy({ abs($0 - 0.1922) < 0.003 }) {
                bg["name"] = "system-dark"
                stack["background"] = bg
            }
            stacks.append((variant, stack))
        }
        let vectorIn = artwork(&stacks, vector: !bitmapOnly)
        let out = folder.appendingPathComponent(IconImport.safe(recipe.title) + ".icon")
        var result = try IconImport.writeIcon(stacks: stacks, to: out)
        if vectorIn < stacks.count {
            result.notes.append(vectorIn == 0
                ? "The symbol was imported as the system’s image, not as a vector: its outline doesn’t match that image, or it’s drawn in several colors."
                : "In some appearances the symbol is drawn in several colors; there it’s the system’s image, as a layer of its own.")
        }
        return Converted(result: result, vector: vectorIn == stacks.count, vectorAppearances: vectorIn, renders: renders)
    }

    /// Names the group ("Symbol") and the symbol's layers (the symbol's name), and picks each appearance's artwork: the
    /// system's outline as an SVG with the colour as the layer's fill where the symbol is drawn in one colour and the
    /// outline covers the same pixels as the system's bitmap; else that bitmap. Layers with different artwork get
    /// different names, so they come in as layers of their own, each shown in its appearances only (the importer hides a
    /// layer where an appearance has none). Returns in how many appearances every layer is vector.
    private static func artwork(_ stacks: inout [(variant: String, stack: [String: Any])], vector: Bool) -> Int {
        func png(_ raw: Any?) -> Data? {
            guard let raw, CFGetTypeID(raw as CFTypeRef) == CGImage.typeID else { return nil }
            let out = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, "public.png" as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, raw as! CGImage, nil)
            return CGImageDestinationFinalize(dest) ? out as Data : nil
        }
        var sharedSVG: [String: Data] = [:]      // layer position → the SVG the first vector appearance made
        var bitmapNames: [Data: String] = [:]    // a bitmap's PNG → the layer name it goes under
        var vectorStacks = 0
        for si in stacks.indices {
            var stack = stacks[si].stack
            let symbol = stack["symbolName"] as? String ?? "Symbol"
            let path = stack["symbolPath"].flatMap { CFGetTypeID($0 as CFTypeRef) == CGPath.typeID ? ($0 as! CGPath) : nil }
            var groups = stack["groups"] as? [[String: Any]] ?? []
            var allVector = true
            for gi in groups.indices {
                groups[gi]["name"] = "Symbol"
                var layers = groups[gi]["layers"] as? [[String: Any]] ?? []
                for li in layers.indices {
                    let key = "\(gi)/\(li)"
                    var name = layers.count > 1 ? "\(symbol) \(li + 1)" : symbol
                    if vector, let raw = layers[li]["image"], CFGetTypeID(raw as CFTypeRef) == CGImage.typeID,
                       let path, let frame = layers[li]["frame"] as? [Double], frame.count == 4,
                       let color = singleColor(raw as! CGImage) {
                        let image = raw as! CGImage
                        if sharedSVG[key] == nil, let fitted = fit(path, to: image) {
                            sharedSVG[key] = Data(svg(fitted, pixels: CGSize(width: image.width, height: image.height),
                                                      points: CGSize(width: frame[2], height: frame[3])).utf8)
                        }
                        if let data = sharedSVG[key], fit(path, to: image) != nil {
                            layers[li]["svg"] = data
                            layers[li]["image"] = nil
                            layers[li]["fill"] = ["color": color]
                            layers[li]["name"] = name
                            continue
                        }
                    }
                    allVector = false
                    if let data = png(layers[li]["image"]) {
                        if let n = bitmapNames[data] { name = n } else {
                            let n = name + " " + stacks[si].variant   // apart from the vector layer and other bitmaps
                            bitmapNames[data] = n
                            name = n
                        }
                    }
                    layers[li]["name"] = name
                }
                groups[gi]["layers"] = layers
            }
            stack["groups"] = groups
            stacks[si].stack = stack
            if allVector { vectorStacks += 1 }
        }
        return vectorStacks
    }

    /// The SVG of a path in a bitmap's pixels (y down), `points` big.
    static func svg(_ path: CGPath, pixels: CGSize, points: CGSize) -> String {
        let d = PathData.string(path)
        func n(_ v: CGFloat) -> String { ICExport.num(v) }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!-- The system's outline of this symbol, written by Vitro -->
        <svg xmlns="http://www.w3.org/2000/svg" width="\(n(points.width))" height="\(n(points.height))" viewBox="0 0 \(n(pixels.width)) \(n(pixels.height))">
          <path d="\(d)" fill="#FFFFFF"/>
        </svg>

        """
    }

    /// The symbol's outline placed over the system's bitmap of it, in the bitmap's pixels (y down), or nil when it does not
    /// cover the same pixels (to within 1 % of the drawn area: the outlines that fit came within 0.02–0.9 %, and those
    /// between 1 and 3 % were up to 1.2 levels off in ictool). The glyph's path is neither in the bitmap's pixels nor
    /// always the same way up (measured: Bedtime's is y down and about 3 % larger), so it is fitted: of both ways up,
    /// the scale and offset that match the drawn area and its centroid.
    static func fit(_ path: CGPath, to image: CGImage) -> CGPath? {
        let w = image.width, h = image.height
        guard let target = coverage(w, h, { ctx in ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h)) }) else { return nil }
        func moments(_ a: [Float]) -> (area: Double, x: Double, y: Double) {
            var s = 0.0, sx = 0.0, sy = 0.0
            for j in 0..<h { for i in 0..<w { let v = Double(a[j * w + i]); s += v; sx += v * (Double(i) + 0.5); sy += v * (Double(j) + 0.5) } }
            return (s, s > 0 ? sx / s : 0, s > 0 ? sy / s : 0)
        }
        let goal = moments(target)
        guard goal.area > 0 else { return nil }
        var best: (error: Double, path: CGPath)?
        for upsideDown in [false, true] {
            var orient = upsideDown ? CGAffineTransform(scaleX: 1, y: -1) : .identity
            guard let p0 = path.copy(using: &orient) else { continue }
            let b = p0.boundingBoxOfPath
            guard b.width > 0, b.height > 0 else { continue }
            var scale = min(Double(w) / b.width, Double(h) / b.height)
            var tx = (Double(w) - b.width * scale) / 2 - b.minX * scale, ty = (Double(h) - b.height * scale) / 2 - b.minY * scale
            var placed: CGPath?, error = Double.infinity
            for _ in 0..<4 {
                var t = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty)
                guard let p = p0.copy(using: &t), let got = coverage(w, h, { ctx in
                    ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)   // the path is y down, the context y up
                    ctx.addPath(p); ctx.setFillColor(gray: 1, alpha: 1); ctx.fillPath()
                }) else { break }
                var diff = 0.0
                for k in got.indices { diff += Double(abs(got[k] - target[k])) }
                error = diff / goal.area
                placed = p
                let m = moments(got)
                guard m.area > 0 else { break }
                let k = (goal.area / m.area).squareRoot()
                scale *= k
                tx = goal.x - k * (m.x - tx)
                ty = goal.y - k * (m.y - ty)
            }
            if let placed, error < best?.error ?? .infinity { best = (error, placed) }
        }
        guard let best, best.error < 0.01 else { return nil }
        return best.path
    }

    /// Alpha of what `draw` paints into a w × h 8-bit context, row 0 at the top.
    private static func coverage(_ w: Int, _ h: Int, _ draw: (CGContext) -> Void) -> [Float]? {
        var px = [UInt8](repeating: 0, count: w * h)
        let ok = px.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
            draw(ctx)
            return true
        }
        return ok ? px.map { Float($0) / 255 } : nil
    }

    /// The one colour a bitmap is drawn in (every visible pixel the same, to within half a level), in extended sRGB.
    static func singleColor(_ image: CGImage) -> CGColor? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.extendedSRGB) else { return nil }
        var px = [Float](repeating: 0, count: w * h * 4)
        let ok = px.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 32, bytesPerRow: w * 16, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                                        | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var sum = [Double](repeating: 0, count: 3), count = 0.0
        var lo = [Float](repeating: .infinity, count: 3), hi = [Float](repeating: -.infinity, count: 3)
        for i in stride(from: 0, to: px.count, by: 4) where px[i + 3] > 0.5 {
            let a = px[i + 3]
            for c in 0..<3 { let v = px[i + c] / a; lo[c] = min(lo[c], v); hi[c] = max(hi[c], v); sum[c] += Double(v) }
            count += 1
        }
        guard count > 0, (0..<3).allSatisfy({ hi[$0] - lo[$0] < 2 / 255 }) else { return nil }
        return CGColor(colorSpace: space, components: [CGFloat(sum[0] / count), CGFloat(sum[1] / count), CGFloat(sum[2] / count), 1])
    }

    /// The system's render of a layered entry at `points` (2×), laid out as IconServices draws a macOS icon: a type's icon
    /// from IconServices; another stack drawn by IconRendering, its plate (824 of 1024) centred on a clear canvas.
    static func systemRender(_ r: GraphicRecipe, appearance a: GRGraphicAppearance, points: CGFloat) -> CGImage? {
        // --catalogrender (self-test): a type's stack drawn like the others, to check this path against IconServices.
        if r.role == .type || r.role == nil, !SelfTest.arguments.contains("--catalogrender") {
            return GRGraphicIcon.renderType(r.id, appearance: a, points: points)
        }
        guard let stack = r.stack, let car = r.catalog, let catalog = try? GRCatalog(url: URL(fileURLWithPath: car)) else { return nil }
        let side = Int(points * 2), plate = Int((Double(side) * 824 / 1024).rounded())
        guard let image = catalog.renderStack(stack, appearance: a, pixels: CGFloat(plate), deviceClass: 7),
              let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 16, bytesPerRow: 0,
                                  space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.extendedSRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                                    | CGBitmapInfo.byteOrder16Little.rawValue) else { return nil }
        let inset = (side - plate) / 2
        ctx.draw(image, in: CGRect(x: inset, y: inset, width: plate, height: plate))
        return ctx.makeImage()
    }

    // MARK: Thumbnails

    private static let thumbnailQueue = DispatchQueue(label: "vitro.graphic-thumbnails")

    /// The system's render of a recipe at 128 px, cached on disk.
    static func thumbnail(_ r: GraphicRecipe) -> NSImage? {
        let file = cacheFolder.appendingPathComponent("thumbs").appendingPathComponent(
            String(r.id.map { "/:\\ ".contains($0) ? "_" : $0 }) + ".png")
        if let image = NSImage(contentsOf: file) { return image }
        return thumbnailQueue.sync {
            if r.stack != nil {
                guard let image = systemRender(r, appearance: .light, points: 64) else { return nil }
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                _ = Rasterizer.writePNG(image, to: file)
                return NSImage(cgImage: image, size: NSSize(width: 64, height: 64))
            }
            var render: Unmanaged<CGImage>?
            guard (try? GRGraphicIcon.stack(forRecipe: r.recipe, appearance: .light, points: 64, render: &render)) != nil,
                  let image = render?.takeRetainedValue() else { return nil }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = Rasterizer.writePNG(image, to: file)
            return NSImage(cgImage: image, size: NSSize(width: 64, height: 64))
        }
    }
}

extension Store {
    /// Opens a recipe as a new untitled icon (from the graphic icon sheet).
    func importGraphicIcon(_ recipe: GraphicRecipe) {
        do {
            let folder = IconImport.tempFolder.appendingPathComponent(UUID().uuidString)
            let converted = try GraphicIcons.makeIcon(recipe, in: folder)
            let doc = try IconFile.read(converted.result.url)
            guard replaceWithImport(doc, title: recipe.title) else { return }
            if !converted.result.notes.isEmpty {
                let alert = NSAlert()
                alert.messageText = "Imported “\(recipe.title)”"
                alert.informativeText = converted.result.notes.joined(separator: "\n")
                alert.runModal()
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
