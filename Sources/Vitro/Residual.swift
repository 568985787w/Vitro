import AppKit
import ImageIO
import UniformTypeIdentifiers

// Vitro's effects baked into a .icon: what Icon Composer cannot draw (Crossings, fades in other directions, dispersion,
// lighting angles, 26 with 27's refraction…) goes into one extra group on top, so ictool, actool and the system show it.
//
// The group holds an image per appearance and blends it with Hard Light: where the image is 50 % grey nothing changes,
// darker greys darken (2·b·s), lighter ones lighten (1 − 2·(1 − b)·(1 − s)). Measured with ictool on grey ramps over
// flat backgrounds: the renderer blends gamma-encoded extended sRGB, channel by channel, with what lies below unclamped
// (a Display P3 blue has a red of −0.35 there). So the image is solved from Vitro's own renders, which keep those values;
// ictool's PNGs are Display P3 and clip them. The group has no glass, highlights, shadow or translucency, and Combined
// lighting, so the image reaches the icon unchanged.
//
// One group serves Default and Dark: each layer is hidden except in its appearance (layer "hidden" specializations
// work; a plain "hidden": true beside them hides the layer everywhere). Clear and Tinted recolour the icon, so the
// effects are hidden there, and on watchOS (a platform value beats an appearance value). Where iOS and macOS each have a
// design and the effects differ, each has layers of its own. actool takes at most four groups visible in any appearance,
// so an icon that already shows four cannot take the group.
//
// What the images assume: the design generation the system draws (27: macOS 27's ictool and system), the default
// lighting, the icon as saved. Editing the icon in Icon Composer leaves them stale until Vitro saves it again.

enum Residual {
    static let groupName = "Vitro Effects"

    /// Whether a group object from icon.json is one this file wrote.
    static func isEffects(_ group: [String: Any]) -> Bool {
        (group["vitro"] as? [String: Any])?["effects"] as? Bool == true
    }

    /// Image names the effects groups in the .icon at `url` use (before it is written again).
    static func assets(in url: URL) -> [String] {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("icon.json")),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return (root["groups"] as? [[String: Any]] ?? []).filter(isEffects)
            .flatMap { ($0["layers"] as? [[String: Any]] ?? []).compactMap { $0["image-name"] as? String } }
    }

    /// Groups visible in some appearance or on some platform, as actool counts them.
    static func visibleGroups(_ groups: [[String: Any]]) -> Int { groups.filter(GroupFit.shown).count }

    /// Whether a scene has room for the group: a rough count from the model (the save counts icon.json's groups).
    static func hasRoom(_ doc: SceneDocument) -> Bool {
        doc.groups.filter { $0.visible || $0.variants != nil }.count < 4
    }

    struct Report {
        var baked: [Appearance] = []
        var problem: String?          // why nothing could be baked
        var changed: [Appearance: Double] = [:]   // share of the icon's pixels the effects change
    }

    /// Adds the effects group to the .icon `doc` was just written to at `url`. Nothing is added when Vitro draws the
    /// icon as Icon Composer does.
    @discardableResult
    ///
    ///
    /// `near` (canvas points): only there, its edge feathered over `feather` points, and only where Vitro's render differs
    /// by more than `quiet` 8-bit levels; elsewhere the pictures stay 50 % grey (`crossingRegion`: the crossings alone,
    /// `vitro patch --bake`). `marked` false: an ordinary group named `name`, which Vitro reads and keeps like any other
    /// (its own effects group it leaves out on reading and bakes again on saving).
    static func bake(_ doc: SceneDocument, into url: URL, engine: RenderEngine, near: CGPath? = nil, feather: Double = 0,
                     quiet: Double = 0.5, name: String = groupName, marked: Bool = true,
                     appearances: [Appearance] = [.default, .dark]) throws -> Report {
        var report = Report()
        guard doc.icon != nil else { return report }
        let jsonURL = url.appendingPathComponent("icon.json")
        guard var root = try JSONSerialization.jsonObject(with: Data(contentsOf: jsonURL)) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: jsonURL.path])
        }
        var groups = root["groups"] as? [[String: Any]] ?? []
        let squares = IconFile.platforms(of: doc).filter { $0 != .watch }
        guard !squares.isEmpty else {
            report.problem = "Vitro bakes its effects for iOS and macOS; this icon is for watchOS only."
            return report
        }
        guard visibleGroups(groups) < 4 else {
            report.problem = "The icon already has four groups, the most Xcode supports, so there’s no room for Vitro Effects."
            return report
        }
        let plain = try IconFile.read(url, plain: true)
        let assets = url.appendingPathComponent("Assets")
        var layers: [[String: Any]] = []
        var taken = Set(((try? FileManager.default.contentsOfDirectory(atPath: assets.path)) ?? []).map(IconPackage.fold))
        /// The icon with Vitro's effects and without, in an appearance on a platform.
        func rendered(_ appearance: Appearance, _ platform: Platform) -> (t: [Float], n: [Float], w: Int, h: Int)? {
            func image(_ d: SceneDocument) -> CGImage? {
                var d = d
                d.platform = platform
                d.appearance = appearance
                d.showCurrent()
                return engine.render(d, scale: 1, cached: true).image
            }
            guard let tImage = image(doc), let nImage = image(plain), tImage.width == nImage.width, tImage.height == nImage.height,
                  let t = pixels(tImage), let n = pixels(nImage) else { return nil }
            return (t, n, tImage.width, tImage.height)
        }
        for (appearance, platform) in appearances.flatMap({ a in squares.map { (a, $0) } }) {
            guard let (t, n, w, h) = rendered(appearance, platform) else { continue }
            // iOS's and macOS's own layers only where the two differ (the first's serves both).
            let shared = platform == squares[0]
                ? squares.dropFirst().allSatisfy { p in rendered(appearance, p).map { $0.t == t && $0.n == n } ?? false }
                : rendered(appearance, squares[0]).map { $0.t == t && $0.n == n } ?? false
            if shared && platform != squares[0] { continue }
            let k = Double(doc.canvasWidth) / Double(w)   // points per pixel
            var (b, share) = solve(target: t, native: n, quiet: Float(quiet / 255))
            if let near {
                let weight = mask(near, width: w, height: h, pointsPerPixel: k, feather: feather / k)
                for p in 0..<w * h where weight[p] < 1 {
                    for c in 0..<3 { b[p * 4 + c] = 0.5 + weight[p] * (b[p * 4 + c] - 0.5) }
                }
                share = changedShare(b, target: t, native: n)
            }
            report.changed[appearance] = max(report.changed[appearance] ?? 0, share)
            guard share >= 0.001 else { continue }
            guard let image = cropped(b, width: w, height: h) else { continue }
            let rect = image.1
            let stem = name + (shared ? "" : " " + platform.title) + (appearance == .default ? "" : " Dark")
            var file = stem + ".png"
            var i = 2
            while taken.contains(IconPackage.fold(file)) { file = stem + " \(i).png"; i += 1 }
            taken.insert(IconPackage.fold(file))
            guard write16(image, to: assets.appendingPathComponent(file)) else { throw CocoaError(.fileWriteUnknown) }
            layers.append([
                "name": stem,
                "image-name": file,
                "glass": false,
                "position": ["scale": k, "translation-in-points": [rect.midX * k - doc.canvasWidth / 2, rect.midY * k - doc.canvasHeight / 2]],
                "hidden-specializations": shared ? [
                    ["value": true],
                    ["appearance": appearance.variant, "value": false],
                    ["idiom": "watchOS", "value": true],
                ] : [
                    ["value": true],
                    ["idiom": platform.idiom, "appearance": appearance.variant, "value": false],
                ],
            ])
            if !report.baked.contains(appearance) { report.baked.append(appearance) }
        }
        guard !layers.isEmpty else { return report }
        var group: [String: Any] = [
            "name": name,
            "blend-mode": "hard-light",
            "lighting": "combined",
            "specular": false,
            "shadow": ["kind": "none", "opacity": 0.5],
            "translucency": ["enabled": false, "value": 0.5],
            "layers": layers,
        ]
        if marked { group["vitro"] = ["effects": true] }
        groups.insert(group, at: 0)   // icon.json lists groups top first
        root["groups"] = groups
        try IconPackage.writeJSON(root, into: url)
        return report
    }

    // MARK: Solving

    /// Pixels as unpremultiplied RGBA floats in gamma-encoded extended sRGB, top row first.
    static func pixels(_ image: CGImage, space: CGColorSpace = Rasterizer.extendedSRGB) -> [Float]? {
        let w = image.width, h = image.height
        var p = [Float](repeating: 0, count: w * h * 4)
        let ok = p.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 32, bytesPerRow: w * 16,
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        for i in stride(from: 0, to: p.count, by: 4) where p[i + 3] > 0 {
            let a = p[i + 3]
            p[i] /= a; p[i + 1] /= a; p[i + 2] /= a
        }
        return p
    }

    /// The Hard Light image that turns `native` into `target`, over the whole render, and the share of the icon's pixels
    /// Vitro's effects change by more than 2 levels. (Refining it on renders of the icon with the group, Newton steps per
    /// pixel, fit Vitro's outer rim and missed ictool's: Finder at a 60° light, Default 0.64 → 2.3 levels off.)
    static func solve(target t: [Float], native n: [Float], quiet: Float = 0.5 / 255) -> (image: [Float], changed: Double) {
        var b = [Float](repeating: 0.5, count: t.count)
        var changed = 0, covered = 0
        let loud: Float = 2 / 255
        for i in stride(from: 0, to: t.count, by: 4) {
            b[i + 3] = 1
            guard min(t[i + 3], n[i + 3]) > 1.0 / 255 else { continue }
            covered += 1
            var biggest: Float = 0
            for c in 0..<3 {
                let s = n[i + c], v = t[i + c], d = v - s
                biggest = max(biggest, abs(d))
                guard abs(d) > quiet else { continue }
                b[i + c] = hardLight(over: s, toward: v)
            }
            if biggest > loud { changed += 1 }
        }
        return (b, covered > 0 ? Double(changed) / Double(covered) : 0)
    }

    /// The share of the icon's pixels a (masked) image still changes by more than 2 levels.
    static func changedShare(_ b: [Float], target t: [Float], native n: [Float]) -> Double {
        var changed = 0, covered = 0
        for i in stride(from: 0, to: t.count, by: 4) where min(t[i + 3], n[i + 3]) > 1.0 / 255 {
            covered += 1
            if (0..<3).contains(where: { abs(b[i + $0] - 0.5) > 0.25 / 255 && abs(t[i + $0] - n[i + $0]) > 2 / 255 }) { changed += 1 }
        }
        return covered > 0 ? Double(changed) / Double(covered) : 0
    }

    /// `path` (canvas points, top-left origin) as weights 0…1 per pixel, top row first, its edge blurred over `feather`
    /// pixels (three box blurs, close to a Gaussian) outward and inward.
    static func mask(_ path: CGPath, width w: Int, height h: Int, pointsPerPixel k: Double, feather: Double) -> [Float] {
        var bytes = [UInt8](repeating: 0, count: w * h)
        bytes.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1 / k, y: -1 / k)
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.addPath(path)
            ctx.fillPath()
        }
        var m = bytes.map { Float($0) / 255 }
        let r = Int((feather / 3).rounded())
        guard r > 0 else { return m }
        func box(_ m: inout [Float], along horizontal: Bool) {
            let lines = horizontal ? h : w, length = horizontal ? w : h
            var line = [Float](repeating: 0, count: length), sums = [Float](repeating: 0, count: length + 1)
            for j in 0..<lines {
                for i in 0..<length { line[i] = m[horizontal ? j * w + i : i * w + j] }
                for i in 0..<length { sums[i + 1] = sums[i] + line[i] }
                for i in 0..<length {
                    let a = max(0, i - r), b = min(length, i + r + 1)
                    m[horizontal ? j * w + i : i * w + j] = (sums[b] - sums[a]) / Float(b - a)
                }
            }
        }
        for _ in 0..<3 { box(&m, along: true); box(&m, along: false) }
        return m
    }

    /// Baking the crossings alone (`vitro patch --bake`): how far past a crossing's reach, in strokes (the knot: half a
    /// stroke lost the shading around its crossings, 1.23 levels from the reference against 0.89 baked whole; one stroke
    /// kept it all); the edge's feather, in strokes; and the smallest difference baked, in 8-bit levels.
    static let crossingMargin = 1.0
    static let crossingsBakedName = "Crossings Baked"
    static let crossingFeather = 0.25
    static let crossingQuiet = 1.0

    /// Where Vitro's Crossings change the icon: each crossing's reach (merged ones too: Vitro draws them as one) grown by
    /// `margin` strokes, in canvas points, and the crossings' median stroke. Nil when no group marks crossings.
    @MainActor
    static func crossingRegion(_ doc: SceneDocument, margin: Double) -> (region: CGPath, stroke: Double)? {
        let region = CGMutablePath()
        let finder = CrossingFinder()
        var sizes: [Double] = []
        for g in doc.groups where g.visible && g.crossings.marksCrossings {
            for c in finder.find(CrossingPieces.expanded(g), document: doc).crossings {
                region.addPath(c.reach)
                region.addPath(c.reach.copy(strokingWithWidth: 2 * margin * c.size, lineCap: .round, lineJoin: .round, miterLimit: 1))
                sizes.append(c.size)
            }
        }
        guard !sizes.isEmpty else { return nil }
        return (region, sizes.sorted()[sizes.count / 2])
    }

    /// The b in 0…1 whose Hard Light over s comes closest to t. As b runs 0 → ½ → 1 the result runs in straight lines
    /// 0 → s → 1 (s may lie outside 0…1 in extended sRGB, so the ends are not always the darkest and lightest).
    static func hardLight(over s: Float, toward t: Float) -> Float {
        func along(_ from: Float, _ to: Float) -> Float? {   // where t falls between from and to, 0…1
            guard abs(to - from) > 1e-5 else { return nil }
            let u = (t - from) / (to - from)
            return u >= 0 && u <= 1 ? u : nil
        }
        if let u = along(0, s) { return 0.5 * u }
        if let u = along(s, 1) { return 0.5 + 0.5 * u }
        let ends: [(b: Float, v: Float)] = [(0, 0), (0.5, s), (1, 1)]
        return ends.min { abs($0.v - t) < abs($1.v - t) }!.b
    }

    /// The image cropped to where it is not 50 % grey (pixels, where it sits in the render, size); nil when it is all grey.
    static func cropped(_ b: [Float], width w: Int, height h: Int) -> ([Float], CGRect, Int, Int)? {
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                if abs(b[i] - 0.5) > 0.25 / 255 || abs(b[i + 1] - 0.5) > 0.25 / 255 || abs(b[i + 2] - 0.5) > 0.25 / 255 {
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        guard maxX >= minX else { return nil }
        let cw = maxX - minX + 1, ch = maxY - minY + 1
        var crop = [Float](repeating: 0, count: cw * ch * 4)
        for y in 0..<ch {
            let from = ((minY + y) * w + minX) * 4
            crop.replaceSubrange(y * cw * 4..<(y + 1) * cw * 4, with: b[from..<from + cw * 4])
        }
        return (crop, CGRect(x: minX, y: minY, width: cw, height: ch), cw, ch)
    }

    /// A 16-bit sRGB PNG (the renderer blends in sRGB's encoding, so the values reach it as written).
    static func write16(_ image: ([Float], CGRect, Int, Int), to url: URL, space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!) -> Bool {
        let (p, _, w, h) = image
        var d = [UInt16](repeating: 0, count: w * h * 4)
        for i in 0..<d.count { d[i] = UInt16((min(max(p[i], 0), 1) * 65535).rounded()) }
        guard let provider = CGDataProvider(data: Data(bytes: d, count: d.count * 2) as CFData),
              let cg = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: w * 8,
                               space: space,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return false }
        return Rasterizer.writePNG(cg, to: url)
    }
}
