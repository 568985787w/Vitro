import AppKit
import GlassRenderer
import ImageIO

/// --residualcheck dir a.icon… [--lightangle deg] [--dispersion k] [--generation 26] [--fade direction]: gives each icon a
/// Vitro-only effect, saves it with its effects baked (dir/name.icon) and without (dir/name-plain.icon), and compares
/// ictool's renders of both with Vitro's (Display P3 PNGs, so out-of-P3 colours clip on both sides): Default and Dark
/// should come close to Vitro's, Clear and Tinted stay as the plain icon's, and so do macOS's and watchOS's edges.
extension SelfTest {
    static func runResidualCheck() {
        if let problem = GRRenderer.loadProblem() { print(problem); exit(3) }
        guard let i = arguments.firstIndex(of: "--residualcheck"), i + 1 < arguments.count else { exit(2) }
        let dir = URL(fileURLWithPath: arguments[i + 1])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let developer = (try? shell("/usr/bin/xcode-select", ["-p"]))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "/Applications/Xcode.app/Contents/Developer"
        let ictool = URL(fileURLWithPath: developer).deletingLastPathComponent()
            .appendingPathComponent("Applications/Icon Composer.app/Contents/Executables/ictool").path
        let engine = RenderEngine()
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!   // compared as ictool writes them
        for path in arguments[(i + 2)...] where path.hasSuffix(".icon") {
            let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            guard var doc = try? IconFile.read(URL(fileURLWithPath: path)) else { print(name, "unreadable"); continue }
            if let a = value("--lightangle").flatMap(Double.init) { doc.lightAngle = a * .pi / 180 }
            if let k = value("--dispersion").flatMap(Double.init) {
                for g in doc.groups.indices where doc.groups[g].refractionOn { doc.groups[g].dispersion = k }
            }
            if let g = value("--generation").flatMap(Int.init) { doc.generation = g }
            if let f = value("--fade").flatMap(TranslucencyDirection.init(rawValue:)) {
                for g in doc.groups.indices where doc.groups[g].translucencyOn { doc.groups[g].fade.direction = f }
            }
            let baked = dir.appendingPathComponent(name + ".icon"), plainURL = dir.appendingPathComponent(name + "-plain.icon")
            for u in [baked, plainURL] { try? FileManager.default.removeItem(at: u) }
            do {
                var plain = doc
                plain.bakeEffects = nil
                try IconFile.write(plain, to: plainURL)
                doc.bakeEffects = true
                try IconFile.write(doc, to: baked)
                let t0 = CFAbsoluteTimeGetCurrent()
                let report = try Residual.bake(doc, into: baked, engine: engine)
                let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                let shares = report.changed.sorted { $0.key.rawValue < $1.key.rawValue }
                    .map { "\($0.key.rawValue) \(String(format: "%.1f%%", $0.value * 100))" }.joined(separator: ", ")
                print(name, "baked:", report.baked.map(\.rawValue), "changed:", shares, String(format: "%.0f ms", ms), report.problem ?? "")
                // Reading the baked file back gives the scene without the group.
                let again = try IconFile.read(baked)
                if again.groups.count != doc.groups.count || again.bakeEffects != true { print("  read back: \(again.groups.count) groups, bake \(String(describing: again.bakeEffects))") }
                // Saved again over itself (as ⌘S does), then with the option off: no images pile up, none are left.
                func effects() -> (groups: Int, files: [String]) {
                    let root = (try? JSONSerialization.jsonObject(with: Data(contentsOf: baked.appendingPathComponent("icon.json")))) as? [String: Any]
                    let groups = (root?["groups"] as? [[String: Any]] ?? []).filter(Residual.isEffects).count
                    let files = ((try? FileManager.default.contentsOfDirectory(atPath: baked.appendingPathComponent("Assets").path)) ?? []).filter { $0.hasPrefix(Residual.groupName) }
                    return (groups, files.sorted())
                }
                let first = effects()
                try IconFile.write(again, to: baked)
                try Residual.bake(again, into: baked, engine: engine)
                let second = effects()
                var off = again
                off.bakeEffects = nil
                try IconFile.write(off, to: baked)
                let third = effects()
                let offRoot = (try? JSONSerialization.jsonObject(with: Data(contentsOf: baked.appendingPathComponent("icon.json")))) as? [String: Any]
                print("  saves: baked \(first.groups) group \(first.files), again \(second.groups) \(second.files), off \(third.groups) \(third.files), root vitro \(offRoot?["vitro"] as Any)")
                try IconFile.write(again, to: baked)   // back to baked for the renders below
                try Residual.bake(again, into: baked, engine: engine)
            } catch {
                print(name, "failed:", error); continue
            }
            func ic(_ icon: URL, _ rendition: String, _ platform: String = "iOS") -> [Float]? {
                let out = dir.appendingPathComponent("\(icon.deletingPathExtension().lastPathComponent)_\(platform)_\(rendition).png")
                _ = try? shell(ictool, [icon.path, "--export-image", "--output-file", out.path, "--platform", platform,
                                        "--rendition", rendition, "--width", "1024", "--height", "1024", "--scale", "1"])
                return CGImageSourceCreateWithURL(out as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }.flatMap { Residual.pixels($0, space: p3) }
            }
            func vitro(_ a: Appearance, native: Bool = false) -> [Float]? {
                var d = native ? ((try? IconFile.read(plainURL, plain: true)) ?? doc) : doc
                d.appearance = a
                d.showCurrent()
                // Through a PNG, as ictool's: ImageIO writes it as Display P3. (Drawing the render into a P3 bitmap with
                // Core Graphics treats its colours outside sRGB differently: Finder's blue came out 19 levels off.)
                guard let image = engine.render(d, scale: 1, cached: true).image else { return nil }
                let out = dir.appendingPathComponent("\(name)_vitro\(native ? "_native" : "")_\(a.rawValue).png")
                guard Rasterizer.writePNG(image, to: out) else { return nil }
                return CGImageSourceCreateWithURL(out as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }.flatMap { Residual.pixels($0, space: p3) }
            }
            func diff(_ a: [Float]?, _ b: [Float]?) -> String {
                guard let a, let b, a.count == b.count else { return "–" }
                var sum = 0.0, n = 0.0, most: Float = 0, big = 0.0
                for p in stride(from: 0, to: a.count, by: 4) where min(a[p + 3], b[p + 3]) >= 0.98 {
                    var d: Float = 0
                    for c in 0..<3 { d = max(d, abs(a[p + c] - b[p + c]) * 255) }
                    sum += Double(d); n += 1; most = max(most, d); if d > 3 { big += 1 }
                }
                return String(format: "%.2f (max %.0f, >3: %.2f%%)", sum / max(n, 1), most, big / max(n, 1) * 100)
            }
            // How well the effects carry over: ictool's baked − plain against Vitro's own effects (target − native).
            func carried(_ t: [Float]?, _ n: [Float]?, _ b: [Float]?, _ p: [Float]?) -> String {
                guard let t, let n, let b, let p, t.count == b.count else { return "–" }
                var want = t, got = t
                for k in stride(from: 0, to: t.count, by: 4) {
                    for c in 0..<3 { want[k + c] = 0.5 + t[k + c] - n[k + c]; got[k + c] = 0.5 + b[k + c] - p[k + c] }
                    want[k + 3] = min(t[k + 3], n[k + 3], b[k + 3], p[k + 3]); got[k + 3] = want[k + 3]
                }
                return diff(want, got)
            }
            for (a, r) in [(Appearance.default, "Default"), (.dark, "Dark")] {
                let target = vitro(a), native = vitro(a, native: true), plain = ic(plainURL, r), bakedIC = ic(baked, r)
                print("  \(r): Vitro's effects \(diff(target, native)); left after baking \(carried(target, native, bakedIC, plain)); Vitro vs plain \(diff(target, plain)), vs baked \(diff(target, bakedIC))")
            }
            for r in ["ClearLight", "ClearDark", "TintedLight", "TintedDark"] {
                print("  \(r): baked vs plain \(diff(ic(plainURL, r), ic(baked, r)))")
            }
            print("  watchOS Default: baked vs plain \(diff(ic(plainURL, "Default", "watchOS"), ic(baked, "Default", "watchOS")))")
            print("  macOS Default: plain vs baked \(diff(ic(plainURL, "Default", "macOS"), ic(baked, "Default", "macOS")))")
        }
    }

    @discardableResult
    static func shell(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
