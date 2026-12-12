import AppKit
import Metal

/// `vitro doctor`: whether the private renderer and Xcode's tools still behave as Vitro expects, after a macOS or
/// Xcode update. Ported from the liquid-glass skill's `lg doctor`: a small test icon (an orange disc) split into passes
/// must stack back, Vitro's render must match Icon Composer's (ictool) inside the icon, and `vitro maps` must find
/// the disc's glass maps.
extension CLI {
    static func doctor(_ o: inout Options, _ r: Report) throws {
        var checks: [[String: Any]] = []
        var failed = 0
        func check(_ id: String, _ label: String, _ ok: Bool, _ detail: String = "", required: Bool = true) {
            if !ok && required { failed += 1 }
            r.say("\(ok ? "✓" : required ? "✗" : "·") \(label)" + (detail.isEmpty ? "" : ": " + detail))
            checks.append(["id": id, "ok": ok, "required": required, "detail": detail])
        }

        let framework = "/System/Library/PrivateFrameworks/IconRendering.framework"
        check("iconrendering", "IconRendering (private framework)", FileManager.default.fileExists(atPath: framework), framework)
        let gpu = MTLCreateSystemDefaultDevice()
        check("gpu", "Metal GPU", gpu != nil, gpu?.name ?? "none")
        let ictool = ictoolPath()
        check("ictool", "ictool (Icon Composer, in Xcode)", ictool != nil, ictool ?? "not found; verify and patch compare with Vitro only", required: false)
        let actool = SelfTest.run("/usr/bin/xcrun", ["--find", "actool"]).output.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasActool = !actool.isEmpty && FileManager.default.isExecutableFile(atPath: actool)
        check("actool", "actool (Xcode)", hasActool, hasActool ? actool : "not found; export car and verify need Xcode", required: false)

        // The test icon.
        let work = try scratchFolder("doctor")
        let icon = work.appendingPathComponent("Doctor.icon")
        try makeFolder(icon.appendingPathComponent("Assets"))
        try ##"<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024"><circle cx="512" cy="512" r="300" fill="#ff7a00"/></svg>"##
            .write(to: icon.appendingPathComponent("Assets/disc.svg"), atomically: true, encoding: .utf8)
        try #"{"fill":"automatic","groups":[{"shadow":{"kind":"neutral","opacity":0.5},"translucency":{"enabled":true,"value":0.4},"layers":[{"image-name":"disc.svg","name":"disc"}]}],"supported-platforms":{"squares":"shared"}}"#
            .write(to: icon.appendingPathComponent("icon.json"), atomically: true, encoding: .utf8)
        let doc = try readIcon(icon)
        let engine = RenderEngine()
        let size = 1024
        let column = column(pixels: size, platform: .square, doc: doc)
        for (a, limit) in [(Appearance.default, 1.5), (.dark, 1.5), (.clear, 2.0)] {
            let name = cliName(a)
            let (shown, groups) = Passes.prepare(doc, appearance: a, platform: .square, tint: doc.tint)
            do {
                let result = try Passes.run(shown, names: groups, size: size)
                let err = Double(Passes.errorMap(result.recomposed, result.final).max() ?? .infinity)
                check("passes-\(name)", "\(name): passes stack back", err < 1, String(format: "at most %.2f levels", err))
            } catch let e as Passes.Failure {
                check("passes-\(name)", "\(name): passes", false, e.message)
            }
            if a == .default {
                // A render measured in 8 bits (SelfTest.levels and the other checks) must read as its PNG does: the
                // renderer's images say HDR headroom, and drawn straight into 8 bits they are tone mapped (4 levels).
                let raw = try image(doc, a, column, rtl: false, tint: doc.tint, engine: engine)
                let file = try readBack(raw, work.appendingPathComponent("headroom-\(a.token).png"))
                let l = SelfTest.levels(raw, file, size: size, inset: 0)
                check("headroom", "8-bit measuring reads a render as its PNG", l.mean < 0.2,
                      String(format: "%.2f levels mean (headroom %.2f)", l.mean, raw.contentHeadroom))
            }
            guard let ictool else { continue }
            let out = work.appendingPathComponent("ictool-\(a.token).png")
            SelfTest.run(ictool, [icon.path, "--export-image", "--output-file", out.path, "--platform", "iOS", "--rendition", a.token,
                                  "--width", String(size), "--height", String(size), "--scale", "1"])
            guard let ic = Rasterizer.load(path: out.path) else { check("ictool-\(name)", "\(name): ictool render", false, "ictool drew nothing"); continue }
            let theirs = Passes.pixels(ic, w: size, h: size)
            let mine = Passes.pixels(try image(doc, a, column, rtl: false, tint: doc.tint, engine: engine), w: size, h: size)
            // Inside the icon (150…874), premultiplied colour, as lg compared.
            var total = 0.0, count = 0
            for y in 150..<874 {
                for x in 150..<874 {
                    let i = y * size + x
                    var m: Float = 0
                    for k in 0..<3 { m = max(m, abs(mine.c[i * 3 + k] * mine.a[i] - theirs.c[i * 3 + k] * theirs.a[i])) }
                    total += Double(m) * 255; count += 1
                }
            }
            let mean = total / Double(count)
            check("ictool-\(name)", "\(name): Vitro and ictool agree inside the icon", mean < limit, String(format: "%.2f levels mean", mean))
        }

        // vitro maps reads the renderer's GPU work, the part most likely to change with a system update: in its own
        // process, the test disc's shape map must be the disc (centre 512, 512, radius 300).
        // At 256 px too, where the renderer uses other pixel formats.
        for (id, size) in [("maps", 1024), ("maps-256", 256)] {
            let label = "vitro maps reads the glass maps at \(size) px"
            let folder = work.appendingPathComponent("Maps \(size)")
            let (json, problem) = mapsInOwnProcess(icon, folder: folder, options: ["--size", String(size)])
            if let problem {
                check(id, label, false, problem)
            } else if let groups = json?["groups"] as? [[String: Any]], let files = groups.first?["files"] as? [String: String],
                      let shape = files["shape"], let m = GlassMaps.readGray(folder.appendingPathComponent(shape)) {
                var area = 0.0, cx = 0.0, cy = 0.0
                for y in 0..<m.h { for x in 0..<m.w { let v = Double(m.v[y * m.w + x]); area += v; cx += v * (Double(x) + 0.5); cy += v * (Double(y) + 0.5) } }
                let k = Double(size) / 1024
                let off = area > 0 ? hypot(cx / area - 512 * k, cy / area - 512 * k) : .infinity
                let areaErr = abs(area / (Double.pi * 300 * 300 * k * k) - 1) * 100
                check(id, label, off < 0.5 && areaErr < 2,
                      String(format: "the disc's shape map: centre off by %.2f px, area off by %.2f%%", off, areaErr))
            } else {
                check(id, label, false, "no shape map for the test disc")
            }
        }

        let pixelmator = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.pixelmator")
        check("pixelmator", "Pixelmator Pro (optional, passes --pixelmator)", pixelmator != nil, pixelmator?.path ?? "not installed", required: false)
        r.say(failed == 0 ? "All checks passed." : "\(plural(failed, "check")) failed: after a macOS or Xcode update the private interfaces may have changed; don't trust passes, maps, patch or verify until this is fixed.")
        r.json["checks"] = checks
        if failed > 0 { r.code = 1 }
    }
}
