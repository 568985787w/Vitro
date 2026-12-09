import AppKit
import UniformTypeIdentifiers

/// `vitro passes`: an icon's render split into layered PNGs that stack back to it in Pixelmator Pro (or any editor
/// with W3C blend modes on encoded values): the background, then for each group from the bottom its body, drop shadow
/// (on transparent pixels), cast shadow and dark edges (Multiply) and highlights (Linear Dodge), and a correction
/// layer for what the blend modes cannot express. Ported from the liquid-glass skill's lg export (2026-10), which
/// rendered through actool and its own renderer; here Vitro's renderer draws the states from the document itself.
///
/// Each group takes four renders: alone (its coverage), with the groups below and its own shadow and specular off
/// (the body), with its shadow, and complete. Each layer is solved so that stacking it on what is below gives the next
/// state, with the least alpha it can (Normal) or as a tinted colour with alpha (Multiply, Linear Dodge). Pixels a
/// later group changes in a way the order cannot reach (its edge making a lower group's edge more transparent) are
/// "stuck": a second pass replaces every state there by the final look, so the first layer touching them settles them.
///
/// The images are the icon inside its shape's square without the rim, mask or outer shadow (renderer steps: plate
/// contents and the glyph steps), 16-bit Display P3 with straight alpha, as Icon Composer's canvas: a merged PNG goes
/// back into Icon Composer as one layer (scale 1, centred, Liquid Glass off; its group's shadow, specular and
/// translucency off). Two corner pixels of every layer have alpha 1/65535, so Pixelmator does not trim and recentre it.
enum Passes {
    static let opaque: Float = 1 - 0.5 / 65535
    static let eps: Float = 1e-7

    enum Blend: String { case normal = "Normal", multiply = "Multiply", linearDodge = "Linear Dodge" }

    /// Straight colour (3 per pixel) and alpha, Display P3 encoded values in 0…1.
    struct Pixels {
        let w: Int, h: Int
        var c: [Float]
        var a: [Float]
        init(w: Int, h: Int, c: Float = 0, a: Float = 0) {
            self.w = w; self.h = h
            self.c = [Float](repeating: c, count: w * h * 3)
            self.a = [Float](repeating: a, count: w * h)
        }
        var n: Int { w * h }
        var isEmpty: Bool { !a.contains { $0 > 0 } }
    }

    struct Layer {
        var label: String
        var blend: Blend
        var pixels: Pixels
        var group: Int? = nil   // index into the shown groups, bottom first; nil for the background and correction
        var part: String? = nil // "Body", "Drop Shadow", "Cast Shadow", "Dark Edges", "Highlights"
    }

    struct Result {
        var layers: [Layer]
        var final: Pixels
        var recomposed: Pixels
        var groupNames: [String]
        var renderMs: Double
    }

    struct Failure: Error { let message: String }

    // MARK: Compositing (W3C separable blending, source-over, straight alpha: Pixelmator's)

    @inline(__always) static func quantize(_ x: Float) -> Float {
        guard x.isFinite else { return 0 }
        return (min(max(x, 0), 1) * 65535).rounded() / 65535
    }

    static func composite(_ base: Pixels, _ layer: Pixels, _ mode: Blend) -> Pixels {
        var out = Pixels(w: base.w, h: base.h)
        for i in 0..<base.n {
            let ab = base.a[i], as_ = layer.a[i]
            let ar = as_ + ab * (1 - as_)
            out.a[i] = ar
            for k in 0..<3 {
                let cb = base.c[i * 3 + k], cs = layer.c[i * 3 + k]
                let b: Float
                switch mode {
                case .normal: b = cs
                case .multiply: b = cb * cs
                case .linearDodge: b = min(1, cb + cs)
                }
                let co = (1 - ab) * cs + ab * b
                out.c[i * 3 + k] = ar > eps ? (as_ * co + (1 - as_) * ab * cb) / max(ar, eps) : 0
            }
        }
        return out
    }

    /// A Normal layer that turns `base` into `target`, with the least alpha it can (at least `hint`) inside `region`.
    static func solveNormal(_ x: Pixels, _ t: Pixels, hint: [Float]?, region: [Float]) -> Pixels {
        var out = Pixels(w: x.w, h: x.h)
        for i in 0..<x.n {
            let ax = x.a[i], at = t.a[i]
            var alpha: Float
            if ax < opaque {
                alpha = (at - ax) / max(1 - ax, eps)
            } else {
                var m: Float = hint?[i] ?? 0
                for k in 0..<3 {
                    let ct = t.c[i * 3 + k], cx = x.c[i * 3 + k]
                    if ct > cx { m = max(m, (ct - cx) / max(1 - cx, eps)) }
                    if ct < cx { m = max(m, (cx - ct) / max(cx, eps)) }
                }
                alpha = m
            }
            alpha = quantize(min(max(alpha, 0), 1) * region[i])
            out.a[i] = alpha
            for k in 0..<3 {
                let ct = t.c[i * 3 + k], cx = x.c[i * 3 + k]
                out.c[i * 3 + k] = quantize(alpha > eps ? (ct * at - cx * ax * (1 - alpha)) / max(alpha, eps) : ct)
            }
        }
        return out
    }

    /// A Multiply layer stored as a tinted colour with alpha (transparent: no effect).
    static func solveMultiply(_ x: Pixels, _ t: Pixels, region: [Float]) -> Pixels {
        var out = Pixels(w: x.w, h: x.h)
        for i in 0..<x.n {
            var f: (Float, Float, Float) = (1, 1, 1)
            var most: Float = 0
            for k in 0..<3 {
                let cx = x.c[i * 3 + k], ct = t.c[i * 3 + k]
                let factor = cx > eps ? min(max(ct / max(cx, eps), 0), 1) : 1
                if k == 0 { f.0 = factor } else if k == 1 { f.1 = factor } else { f.2 = factor }
                most = max(most, 1 - factor)
            }
            let alpha = quantize(most * region[i])
            out.a[i] = alpha
            for (k, factor) in [f.0, f.1, f.2].enumerated() {
                out.c[i * 3 + k] = quantize(alpha > eps ? 1 - (1 - factor) / max(alpha, eps) : 1)
            }
        }
        return out
    }

    /// A Linear Dodge layer stored as colour with alpha, kept below the clamp.
    static func solveAdd(_ x: Pixels, _ t: Pixels, region: [Float]) -> Pixels {
        var out = Pixels(w: x.w, h: x.h)
        for i in 0..<x.n {
            var amount: (Float, Float, Float) = (0, 0, 0)
            var alpha: Float = 0
            for k in 0..<3 {
                let cx = x.c[i * 3 + k]
                let am = min(max(t.c[i * 3 + k] - cx, 0), 1)
                let need = am > 0 ? am / max(1 - cx, eps) : 0
                if k == 0 { amount.0 = am } else if k == 1 { amount.1 = am } else { amount.2 = am }
                alpha = max(alpha, need, am)
            }
            alpha = quantize(min(max(alpha, 0), 1) * region[i])
            out.a[i] = alpha
            for (k, am) in [amount.0, amount.1, amount.2].enumerated() {
                guard alpha > eps else { out.c[i * 3 + k] = 0; continue }
                // Where the sum clips at 1, any colour from 1 − base up gives the same result: use white, so a
                // highlight over bright glass looks like a highlight rather than the dark minimum.
                let c = am / alpha
                out.c[i * 3 + k] = quantize(c >= 1 - x.c[i * 3 + k] - 1e-4 ? 1 : c)
            }
        }
        return out
    }

    /// Two opposite corners get the least alpha, in the blend mode's neutral colour, so Pixelmator keeps the layer's
    /// full-canvas bounds (it trims transparent margins on import and recentres what is left).
    static func anchored(_ p: Pixels, _ mode: Blend) -> Pixels {
        var q = p
        let neutral: Float = mode == .multiply ? 1 : 0
        for i in [0, p.n - 1] where q.a[i] <= 0 {
            q.a[i] = 1 / 65535
            for k in 0..<3 { q.c[i * 3 + k] = neutral }
        }
        return q
    }

    /// Per-pixel difference in 8-bit levels (premultiplied colour and alpha).
    static func errorMap(_ x: Pixels, _ f: Pixels) -> [Float] {
        var e = [Float](repeating: 0, count: x.n)
        for i in 0..<x.n {
            var m = abs(x.a[i] - f.a[i])
            for k in 0..<3 { m = max(m, abs(x.c[i * 3 + k] * x.a[i] - f.c[i * 3 + k] * f.a[i])) }
            e[i] = m * 255
        }
        return e
    }

    // MARK: Rendering the states

    struct GroupStates { var alone, body, shadow, full: String }

    /// Renders the states lg export used, named "bg", "alone<k>", "body<k>", "shadow<k>", "full<k>", as needed.
    final class Renderer {
        let doc: SceneDocument      // shown in its appearance, only the groups drawn
        let scale: Double
        let w: Int, h: Int
        private let engine = RenderEngine()
        private var cache: [String: Pixels] = [:]
        private(set) var milliseconds = 0.0

        init(_ doc: SceneDocument, scale: Double) {
            self.doc = doc
            self.scale = scale
            w = Int((doc.canvasWidth * scale).rounded()); h = Int((doc.canvasHeight * scale).rounded())
        }

        func load(_ name: String) throws -> Pixels {
            if let p = cache[name] { return p }
            var d = doc
            var steps = 0x001   // the plate's contents (the icon's fill), no rim, no mask
            if name == "bg" {
                // The renderer draws nothing without a group: the bare background behind an invisible one.
                var g = d.groups[0]
                g.opacity = 0; g.shadow = .off; g.specular = .off
                d.groups = [g]
            } else {
                let k = Int(name.drop(while: { $0.isLetter }))!
                switch name.prefix(while: { $0.isLetter }) {
                case "alone":
                    d.groups = [d.groups[k]]
                    d.groups[0].shadow = .off; d.groups[0].specular = .off
                    d.background = Fill(kind: .none)
                    steps = 0   // a plain scene: only its coverage counts
                case "body":
                    d.groups = Array(d.groups[0...k])
                    d.groups[k].shadow = .off; d.groups[k].specular = .off
                case "shadow":
                    d.groups = Array(d.groups[0...k])
                    d.groups[k].specular = .off
                default:
                    d.groups = Array(d.groups[0...k])
                }
            }
            engine.iconSteps = steps
            let t0 = CFAbsoluteTimeGetCurrent()
            guard let image = engine.render(d, scale: scale, cached: true).image else { throw Failure(message: "the renderer drew nothing for \(name)") }
            milliseconds += (CFAbsoluteTimeGetCurrent() - t0) * 1000
            let p = Passes.pixels(image, w: w, h: h)
            cache[name] = p
            return p
        }

        /// Keeps only the states named (the decomposition moves up group by group).
        func keep(_ names: Set<String>) { cache = cache.filter { names.contains($0.key) } }
    }

    /// A rendered image as Display P3 straight colour and alpha (drawn into an extended-range float canvas, so not
    /// tone-mapped, then clipped and quantized to 16 bits as ImageIO writes it).
    static func pixels(_ image: CGImage, w: Int, h: Int) -> Pixels {
        var buf = [Float](repeating: 0, count: w * h * 4)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        buf.withUnsafeMutableBytes { b in
            let ctx = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 32, bytesPerRow: w * 16,
                                space: CGColorSpace(name: CGColorSpace.extendedDisplayP3)!, bitmapInfo: info)!
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var p = Pixels(w: w, h: h)
        for i in 0..<(w * h) {
            let a = min(max(buf[i * 4 + 3], 0), 1)
            p.a[i] = quantize(a)
            for k in 0..<3 { p.c[i * 3 + k] = quantize(a > eps ? buf[i * 4 + k] / max(a, eps) : 0) }
        }
        return p
    }

    // MARK: Decomposition

    static func decompose(_ r: Renderer, groups names: [String], stuck: [Bool]?) throws -> (layers: [Layer], final: Pixels, recomposed: Pixels) {
        let count = names.count
        let finalName = "full\(count - 1)"
        let finalState = try r.load(finalName)
        func load(_ name: String) throws -> Pixels {
            var s = try r.load(name)
            guard let stuck, !name.hasPrefix("alone") else { return s }
            for i in 0..<s.n where stuck[i] {
                s.a[i] = finalState.a[i]
                for k in 0..<3 { s.c[i * 3 + k] = finalState.c[i * 3 + k] }
            }
            return s
        }
        var x = Pixels(w: r.w, h: r.h)
        var out: [Layer] = []
        func push(_ label: String, _ mode: Blend, _ layer: Pixels, always: Bool = false, group: Int? = nil, part: String? = nil) {
            guard !layer.isEmpty else { return }
            let l = anchored(layer, mode)
            let result = composite(x, l, mode)
            if !always, (errorMap(result, x).max() ?? 0) < 1 { return }
            out.append(Layer(label: label, blend: mode, pixels: l, group: group, part: part))
            x = result
        }
        let ones = [Float](repeating: 1, count: r.w * r.h)
        let bg = try load("bg")
        push("Background", .normal, solveNormal(x, bg, hint: bg.a, region: ones))
        for k in 0..<count {
            r.keep([finalName, "bg", "alone\(k)", "body\(k)", "shadow\(k)", "full\(k)"])
            let name = names[k]
            let coverage = try r.load("alone\(k)").a
            let inside = coverage.map { $0 > 0.002 ? Float(1) : 0 }
            let body = try load("body\(k)"), shadow = try load("shadow\(k)"), full = try load("full\(k)")
            // Pixels this group leaves semi-transparent cannot be recoloured by blend modes without changing their
            // alpha: the body takes the finished look there.
            var bodyTarget = body
            for i in 0..<body.n where body.a[i] < opaque && inside[i] > 0 {
                bodyTarget.a[i] = full.a[i]
                for c in 0..<3 { bodyTarget.c[i * 3 + c] = full.c[i * 3 + c] }
            }
            push("\(name) Body", .normal, solveNormal(x, bodyTarget, hint: coverage, region: inside), group: k, part: "Body")
            var free = [Float](repeating: 0, count: x.n)
            for i in 0..<x.n { free[i] = (x.a[i] >= opaque ? 0 : 1) * (1 - inside[i]) }
            push("\(name) Drop Shadow", .normal, solveNormal(x, full, hint: nil, region: free), group: k, part: "Drop Shadow")
            var solid = [Float](repeating: 0, count: x.n)
            for i in 0..<x.n { solid[i] = x.a[i] >= opaque ? 1 : 0 }
            push("\(name) Cast Shadow", .multiply, solveMultiply(x, shadow, region: solid), group: k, part: "Cast Shadow")
            push("\(name) Dark Edges", .multiply, solveMultiply(x, full, region: solid), group: k, part: "Dark Edges")
            push("\(name) Highlights", .linearDodge, solveAdd(x, full, region: solid), group: k, part: "Highlights")
        }
        let final = try load(finalName)
        var fix = [Float](repeating: 0, count: x.n)
        for i in 0..<x.n {
            var m: Float = 0
            for k in 0..<3 { m = max(m, abs(x.c[i * 3 + k] * x.a[i] - final.c[i * 3 + k] * final.a[i])) }
            fix[i] = m + abs(x.a[i] - final.a[i]) > 0.5 / 255 ? 1 : 0
        }
        push("Correction", .normal, solveNormal(x, final, hint: nil, region: fix), always: true)
        return (out, final, x)
    }

    /// The document as the passes draw it: in `appearance` on `platform`, only the groups shown there (with a layer
    /// shown), bottom to top, and their display names.
    static func prepare(_ base: SceneDocument, appearance: Appearance, platform: Platform, tint: Tint?) -> (SceneDocument, [String]) {
        var d = base
        d.platform = platform
        d.appearance = appearance
        if appearance.isTinted, let tint { d.tint = tint }
        d.showCurrent()
        d.groups = d.groups.filter { g in g.visible && g.layers.contains { $0.visible } }
        // Numbered bottom to top, like the files. An unnamed group borrows its main layer's name: the top shown
        // layer with Liquid Glass on, else the top shown layer.
        let names = d.groups.enumerated().map { k, g in
            var n = g.name.trimmingCharacters(in: .whitespaces)
            if n.isEmpty || n == "Group" {
                let shown = g.layers.filter(\.visible)
                n = (shown.last { $0.glass } ?? shown.last)?.name.trimmingCharacters(in: .whitespaces) ?? ""
            }
            return "Group \(k + 1)" + (n.isEmpty ? "" : " \(n)")
        }
        return (d, names)
    }

    static func run(_ doc: SceneDocument, names: [String], size: Int) throws -> Result {
        guard !doc.groups.isEmpty else { throw Failure(message: "no groups are shown in this appearance") }
        let r = Renderer(doc, scale: Double(size) / doc.canvasWidth)
        var (layers, final, x) = try decompose(r, groups: names, stuck: nil)
        let stuck = errorMap(x, final).map { $0 > 0.5 }
        if stuck.contains(true) { (layers, final, x) = try decompose(r, groups: names, stuck: stuck) }
        return Result(layers: layers, final: final, recomposed: x, groupNames: names, renderMs: r.milliseconds)
    }

    // MARK: Files

    static func fileName(_ index: Int, _ label: String, _ blend: Blend) -> String {
        let safe = String(label.map { "/:\\".contains($0) ? "-" : $0 })
        return String(format: "%02d ", index) + safe + " (\(blend.rawValue)).png"
    }

    /// A 16-bit PNG with straight alpha in Display P3.
    static func writePNG(_ p: Pixels, to url: URL) throws {
        var data = [UInt16](repeating: 0, count: p.n * 4)
        for i in 0..<p.n {
            for k in 0..<3 { data[i * 4 + k] = UInt16((p.c[i * 3 + k] * 65535).rounded()).bigEndian }
            data[i * 4 + 3] = UInt16((p.a[i] * 65535).rounded()).bigEndian
        }
        let bytes = data.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: p.w, height: p.h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: p.w * 8,
                                  space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue | CGBitmapInfo.byteOrder16Big.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw Failure(message: "could not write \(url.lastPathComponent)")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw Failure(message: "could not write \(url.lastPathComponent)") }
    }

    /// Reads a PNG written by `writePNG` back (for checks).
    static func readPNG(_ url: URL) -> Pixels? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let im = CGImageSourceCreateImageAtIndex(src, 0, nil),
              im.bitsPerComponent == 16, let d = im.dataProvider?.data, let b = CFDataGetBytePtr(d) else { return nil }
        var p = Pixels(w: im.width, h: im.height)
        let premultiplied = im.alphaInfo == .premultipliedLast
        let big = im.bitmapInfo.contains(.byteOrder16Big) || !im.bitmapInfo.contains(.byteOrder16Little)
        for y in 0..<im.height {
            for x in 0..<im.width {
                let o = y * im.bytesPerRow + x * 8
                func v(_ k: Int) -> Float {
                    let raw = UInt16(b[o + k * 2]) << 8 | UInt16(b[o + k * 2 + 1])
                    return Float(big ? raw : raw.byteSwapped) / 65535
                }
                let i = y * im.width + x, a = v(3)
                p.a[i] = a
                for k in 0..<3 { p.c[i * 3 + k] = premultiplied ? (a > 0 ? v(k) / a : 0) : v(k) }
            }
        }
        return p
    }

    /// Stacks the files in Pixelmator Pro: the bottom one opened as a document, the rest added with their blend modes,
    /// the reference on top, hidden. Pixelmator opens in the background; nothing is saved.
    /// `maps` (paths in `folder`, from `vitro maps`) go into a hidden group “Maps” on top.
    static func assembleInPixelmator(folder: URL, files: [(String, Blend)], reference: String, maps: [String] = []) throws {
        let id = "com.apple.pixelmator"
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil else { throw Failure(message: "Pixelmator Pro is not installed") }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-g", "-b", id, folder.appendingPathComponent(files[0].0).path]
        try open.run(); open.waitUntilExit()
        let first = (files[0].0 as NSString).deletingPathExtension
        var ready = false
        for _ in 0..<60 {
            Thread.sleep(forTimeInterval: 0.5)
            if (try? osascript("tell application id \"\(id)\" to get name of front document", []))?.hasPrefix(first) == true { ready = true; break }
        }
        guard ready else { throw Failure(message: "Pixelmator Pro did not open the document (allow Vitro to control Pixelmator Pro in Privacy & Security ▸ Automation)") }
        let script = """
        on run argv
            set dir to item 1 of argv
            set AppleScript's text item delimiters to tab
            tell application id "\(id)"
                set d to front document
                tell d to set name of layer 1 to item 2 of argv
                set G to missing value
                repeat with i from 3 to count of argv
                    set f to text item 1 of (item i of argv)
                    set m to text item 2 of (item i of argv)
                    if m is "map" then
                        tell d
                            if G is missing value then set G to make new group layer at beginning of layers with properties {name:"Maps"}
                        end tell
                        tell G
                            set L to make new image layer at end of layers with properties {file:(POSIX file (dir & "/" & f))}
                        end tell
                        set name of L to text 1 thru -5 of (do shell script "basename " & quoted form of f)
                    else
                    tell d
                        set L to make new image layer with properties {file:(POSIX file (dir & "/" & f))}
                        set name of L to text 1 thru -5 of f
                        if m is "Multiply" then set blend mode of L to multiply
                        if m is "Linear Dodge" then set blend mode of L to linear dodge
                        if m is "hidden" then set visible of L to false
                    end tell
                    end if
                end repeat
                if G is not missing value then set visible of G to false
            end tell
        end run
        """
        var args = [folder.path, first]
        args += files.dropFirst().map { "\($0.0)\t\($0.1.rawValue)" }
        args.append("\(reference)\thidden")
        args += maps.map { "\($0)\tmap" }
        _ = try osascript(script, args)
    }

    @discardableResult
    static func osascript(_ script: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-"] + args
        let input = Pipe(), output = Pipe(), error = Pipe()
        p.standardInput = input; p.standardOutput = output; p.standardError = error
        try p.run()
        input.fileHandleForWriting.write(Data(script.utf8)); input.fileHandleForWriting.closeFile()
        p.waitUntilExit()
        let out = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard p.terminationStatus == 0 else {
            throw Failure(message: "AppleScript: " + String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return out
    }
}
