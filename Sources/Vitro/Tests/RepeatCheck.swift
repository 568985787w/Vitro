import AppKit
import CryptoKit

/// --repeatcheck file.icon [--appearance a] [--times n] [--together k] [--scale s] [--warm other.icon[:n[:scale]]] [--save dir]:
/// renders the same icon n times, each with a fresh engine, k at once, and prints how many different results came back,
/// how far apart, and each render's time. (Found RenderBox's generic shader: see GlassRenderer.m, RB_UBER_SHADER.)
extension SelfTest {
    static func runRepeatCheck() {
        guard let i = arguments.firstIndex(of: "--repeatcheck"), i + 1 < arguments.count,
              var doc = try? IconFile.read(URL(fileURLWithPath: arguments[i + 1])) else { print("--repeatcheck file.icon"); exit(2) }
        if let a = value("--appearance").flatMap(Appearance.init(rawValue:)) { doc.appearance = a; doc.showCurrent() }
        let n = value("--times").flatMap(Int.init) ?? 24, k = value("--together").flatMap(Int.init) ?? 1
        let scale = value("--scale").flatMap(Double.init) ?? 0.5
        // --warm other.icon[:times][:scale]: render another icon first (does the renderer's warm-up carry over?)
        if let w = value("--warm")?.split(separator: ":").map(String.init), let other = try? IconFile.read(URL(fileURLWithPath: w[0])) {
            let times = w.count > 1 ? Int(w[1]) ?? 3 : 3, s = w.count > 2 ? Double(w[2]) ?? scale : scale
            for _ in 0..<times { _ = RenderEngine().render(other, scale: s, cached: false) }
        }
        var images = [CGImage?](repeating: nil, count: n)
        var times = [Double](repeating: 0, count: n)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: k) { w in
            for j in stride(from: w, to: n, by: k) {
                let t = CFAbsoluteTimeGetCurrent()
                let image = RenderEngine().render(doc, scale: scale, cached: false).image
                let ms = (CFAbsoluteTimeGetCurrent() - t) * 1000
                lock.lock(); images[j] = image; times[j] = ms; lock.unlock()
            }
        }
        func bytes(_ im: CGImage) -> Data { (im.dataProvider?.data as Data?) ?? Data() }
        var versions: [(hash: String, first: Int, count: Int)] = []
        for (j, im) in images.enumerated() {
            guard let im else { print("render \(j) failed"); continue }
            let h = SHA256.hash(data: bytes(im)).prefix(4).map { String(format: "%02x", $0) }.joined()
            if let v = versions.firstIndex(where: { $0.hash == h }) { versions[v].count += 1 } else { versions.append((h, j, 1)) }
        }
        print("\(versions.count) version(s) in \(n) renders, \(k) at once: " + versions.map { "\($0.hash)×\($0.count)" }.joined(separator: " "))
        if let dir = value("--save") {   // the first image of each version
            for v in versions { if let im = images[v.first] { _ = Rasterizer.writePNG(im, to: URL(fileURLWithPath: dir).appendingPathComponent("\(v.hash).png")) } }
        }
        print("render ms: " + times.map { String(format: "%.0f", $0) }.joined(separator: " "))
        guard let base = images[versions[0].first] else { return }
        for v in versions.dropFirst() {
            if let other = images[v.first] { print(String(format: "  %@ vs %@: mean diff %.6f", v.hash, versions[0].hash, meanDifference(other, base))) }
        }
    }
}

