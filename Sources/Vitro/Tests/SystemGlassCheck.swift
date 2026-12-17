import AppKit
import SwiftUI

/// `--glasscompare dir [--glassnames regular,clear,… | "clear@1,0,0;regular@0,0,1,0.5"]`: the system's own glass (SwiftUI `.glassEffect` with each named
/// glass) and ours (`SystemGlassLayer` with the values read from it) in the same places over the same striped picture,
/// in a window behind every other. The app cannot capture its own window (no screen recording permission), so a
/// script does: the app writes dir/wid and dir/stage-a, waits for dir/a.png, shows ours, writes dir/stage-b, waits for
/// dir/b.png. Then dir/compare.png: real | ours | difference × 4, one row per glass, and the mean difference per glass
/// (0–255 levels, over the glass's rectangle). `nd/glasscompare.sh` in the scratch folder drives it.
@MainActor enum SystemGlassCheck {
    private static var window: NSWindow?

    static func run(out dir: String) {
        let list = SelfTest.value("--glassnames")   // (separated by ";" when a tint's colour has commas)
        let names = list?.split(separator: list?.contains(";") == true ? ";" : ",").map(String.init)
            ?? ["regular", "clear", "controlCenter", "dock", "sidebar", "menu", "notificationCenter", "widgets"]
        let cell = CGSize(width: 260, height: 160), glass = CGRect(x: 30, y: 20, width: 200, height: 120)
        let cols = 4, rows = (names.count + cols - 1) / cols
        let size = CGSize(width: cell.width * CGFloat(cols), height: cell.height * CGFloat(rows))
        let w = window(size)
        let back = StripedBackdrop(frame: NSRect(origin: .zero, size: size))
        back.wantsLayer = true
        w.contentView = back
        show(w)
        trace("shown, key \(w.isKeyWindow)")
        func rect(_ i: Int) -> CGRect {   // window points, bottom-left origin
            CGRect(x: CGFloat(i % cols) * cell.width + glass.minX, y: size.height - CGFloat(i / cols + 1) * cell.height + glass.minY,
                   width: glass.width, height: glass.height)
        }
        var real: [NSView] = []
        for (i, n) in names.enumerated() {
            // "name@r,g,b[,a]": with that tint.
            let (name, tint) = parse(n)
            let v: NSView
            if name.hasPrefix("appkit."), let k = Int(name.dropFirst(7)) {   // "appkit.12": NSGlassEffectView's _variant
                let g = NSGlassEffectView(frame: rect(i))
                g.cornerRadius = 30
                g.setValue(k, forKey: "_variant")
                if let t = tint { g.tintColor = NSColor(cgColor: CGColor(colorSpace: SystemGlass.space, components: t.map { CGFloat($0) })!) }
                v = g
            } else {
                guard var g = SystemGlassReader.swiftUIGlass(name) else { print("glasscompare: no glass \(n)"); continue }
                if let t = tint { g = g.tint(Color(cgColor: CGColor(colorSpace: SystemGlass.space, components: t.map { CGFloat($0) })!)) }
                v = NSHostingView(rootView: Color.clear.frame(width: glass.width, height: glass.height).glassEffect(g, in: RoundedRectangle(cornerRadius: 30)))
            }
            v.frame = rect(i)
            back.addSubview(v)
            real.append(v)
        }
        func stage(_ name: String, then next: @escaping (CGImage?) -> Void) {
            try? "\(w.windowNumber)".write(toFile: dir + "/wid", atomically: true, encoding: .utf8)
            try? "".write(toFile: dir + "/stage-" + name, atomically: true, encoding: .utf8)
            let png = dir + "/" + name + ".png"
            @MainActor func poll() {
                if FileManager.default.fileExists(atPath: png + ".done") { next(load(png)); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { poll() }
            }
            poll()
        }
        trace("loading presets")
        SystemGlassPresets.shared.load {
            trace("presets loaded")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { stage("a") { a in
                real.forEach { $0.removeFromSuperview() }
                // Flipped, as the canvas (and SwiftUI's layers): lengths in y (a shadow's offset) point down.
                let host = FlippedView(frame: back.bounds)
                host.wantsLayer = true
                back.addSubview(host)
                for (i, n) in names.enumerated() {
                    let (name, tint) = parse(n)
                    var values = SystemGlassPresets.shared.values(SystemGlassSettings(preset: name.hasPrefix("appkit.") ? name : "swiftui." + name, tint: tint), dark: dark)
                    // `--glasslight degrees`: ours lit from there (clockwise from the top), as the light dial turns it
                    if let d = SelfTest.value("--glasslight").flatMap(Double.init) { values = SystemGlassLight.turned(values, bearing: d * .pi / 180) }
                    // `--sharedgroup`: all in one backdrop group, as SwiftUI's in one hierarchy
                    let l = SystemGlassLayer(group: SelfTest.arguments.contains("--sharedgroup") ? "vitro.glasscompare" : nil)
                    l.anchorPoint = .zero
                    host.layer?.addSublayer(l)
                    var r = rect(i)
                    r.origin.y = size.height - r.maxY   // (in the flipped host)
                    l.update(frame: r, elements: [.roundedRect(CGRect(origin: .zero, size: r.size), radius: 30, continuous: true)],
                             values: values, k: 1)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { stage("b") { b in
                    w.close()
                    guard let a, let b else { print("glasscompare: capture failed"); exit(1) }
                    report(a, b, names: names, rect: { i in
                        let r = rect(i), s = CGFloat(a.width) / size.width   // image pixels, top-left origin
                        let bar = CGFloat(a.height) - size.height * s   // (an active window's title bar)
                        return CGRect(x: r.minX * s, y: bar + (size.height - r.maxY) * s, width: r.width * s, height: r.height * s).integral
                    }, out: dir + "/compare.png")
                    exit(0)
                } }
            } }
        }
    }

    /// `--glasssheet dir`: every preset (ours, with the values read from the system) over the striped picture, named,
    /// with its blur radius; captured from outside as `--glasscompare` (dir/wid, dir/stage-a, dir/a.png).
    static func sheet(out dir: String) {
        let opener = window(CGSize(width: 200, height: 100))   // (a key window to read the presets in)
        show(opener)
        SystemGlassPresets.shared.load {
            opener.close()
            let presets = SystemGlassPresets.shared.presets
            let cell = CGSize(width: 230, height: 150), glass = CGRect(x: 15, y: 30, width: 200, height: 100)
            let cols = 6, rows = (presets.count + cols - 1) / cols
            let size = CGSize(width: cell.width * CGFloat(cols), height: cell.height * CGFloat(rows))
            let w = window(size)
            let back = StripedBackdrop(frame: NSRect(origin: .zero, size: size))
            back.wantsLayer = true
            w.contentView = back
            window = w
            let host = FlippedView(frame: back.bounds)   // (as the canvas: see `run`)
            host.wantsLayer = true
            back.addSubview(host)
            for (i, p) in presets.enumerated() {
                let x = CGFloat(i % cols) * cell.width, top = size.height - CGFloat(i / cols + 1) * cell.height
                let r = CGRect(x: x + glass.minX, y: CGFloat(i / cols) * cell.height + glass.minY, width: glass.width, height: glass.height)
                let l = SystemGlassLayer()
                l.anchorPoint = .zero
                host.layer?.addSublayer(l)
                l.update(frame: r, elements: [.roundedRect(CGRect(origin: .zero, size: r.size), radius: 28, continuous: true)], values: p.values(dark: dark), k: 1)
                let blur = p.values(dark: dark)["glass.inputBlurRadius"]?.number ?? 0
                let t = NSTextField(labelWithString: "\(p.name)  ·  blur \(String(format: "%g", blur))")
                t.font = .boldSystemFont(ofSize: 12)
                t.textColor = .white
                t.shadow = { let s = NSShadow(); s.shadowColor = .black; s.shadowBlurRadius = 3; return s }()
                t.frame = NSRect(x: x + glass.minX, y: top + cell.height - 24, width: cell.width - 20, height: 18)
                back.addSubview(t)
            }
            show(w)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                try? "\(w.windowNumber)".write(toFile: dir + "/wid", atomically: true, encoding: .utf8)
                try? "".write(toFile: dir + "/stage-a", atomically: true, encoding: .utf8)
                func poll() {
                    if FileManager.default.fileExists(atPath: dir + "/a.png.done") { exit(0) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: poll)
                }
                poll()
            }
        }
    }

    /// `--glassoffscreen dir [--glassnames …] [--light|--dark] [--flatbackdrop] [--glasslight degrees]`: ours drawn off
    /// screen (CARenderer, as an export draws System Glass) over the same striped picture in the same places as
    /// `--glasscompare`, at 2 pixels a point: dir/offscreen.png, and when dir/a.png is there (the real glass from a
    /// `--glasscompare` run with the same names) the comparison, dir/compare-offscreen.png.
    static func offscreen(out dir: String) {
        let list = SelfTest.value("--glassnames")
        let names = list?.split(separator: list?.contains(";") == true ? ";" : ",").map(String.init)
            ?? ["regular", "clear", "controlCenter", "dock", "sidebar", "menu", "notificationCenter", "widgets"]
        let cell = CGSize(width: 260, height: 160), glass = CGRect(x: 30, y: 20, width: 200, height: 120)
        let cols = 4, rows = (names.count + cols - 1) / cols
        let size = CGSize(width: cell.width * CGFloat(cols), height: cell.height * CGFloat(rows))
        let k: CGFloat = 2
        func rect(_ i: Int) -> CGRect {   // points, bottom-left origin
            CGRect(x: CGFloat(i % cols) * cell.width + glass.minX, y: size.height - CGFloat(i / cols + 1) * cell.height + glass.minY,
                   width: glass.width, height: glass.height)
        }
        // A key window: a tint's values are read from the system's glass in one (SystemGlassTints), as in the app.
        let w = window(CGSize(width: 240, height: 80))
        show(w)
        func whenKey(_ tries: Int, _ go: @escaping () -> Void) {
            if w.isKeyWindow || tries == 0 { go() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { whenKey(tries - 1, go) } }
        }
        whenKey(50) { SystemGlassPresets.shared.load {
            trace("key \(w.isKeyWindow)")
            // The picture, drawn as the window draws it.
            let px = CGSize(width: size.width * k, height: size.height * k)
            // In the screen's colour space, as the window draws (and the capture is): the backdrop, and the render.
            let space = NSScreen.main?.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.displayP3)!
            guard let cg = CGContext(data: nil, width: Int(px.width), height: Int(px.height), bitsPerComponent: 8, bytesPerRow: 0,
                                     space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }
            cg.scaleBy(x: k, y: k)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: false)
            StripedBackdrop(frame: NSRect(origin: .zero, size: size)).draw(NSRect(origin: .zero, size: size))
            NSGraphicsContext.restoreGraphicsState()
            let picture = cg.makeImage()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let root = CALayer()
            root.frame = CGRect(origin: .zero, size: px)
            root.isGeometryFlipped = true   // y down, as the canvas: the glass's lengths (a shadow's offset) point down
            let back = CALayer()
            back.frame = root.bounds
            back.contents = picture
            root.addSublayer(back)
            for (i, n) in names.enumerated() {
                let (name, tint) = parse(n)
                var values = SystemGlassPresets.shared.values(SystemGlassSettings(preset: name.hasPrefix("appkit.") ? name : "swiftui." + name, tint: tint), dark: dark)
                if let d = SelfTest.value("--glasslight").flatMap(Double.init) { values = SystemGlassLight.turned(values, bearing: d * .pi / 180) }
                let l = SystemGlassLayer(offscreen: true)
                l.anchorPoint = .zero
                root.addSublayer(l)
                let r = rect(i)
                let f = CGRect(x: r.minX * k, y: (size.height - r.maxY) * k, width: r.width * k, height: r.height * k)
                l.update(frame: f, elements: [.roundedRect(CGRect(origin: .zero, size: f.size), radius: 30 * k, continuous: true)], values: values, k: k)
            }
            CATransaction.commit()
            let t = CFAbsoluteTimeGetCurrent()
            guard let image = OffscreenLayers.render(root, size: px, space: CGColorSpaceCreateExtended(space) ?? space) else { print("glassoffscreen: render failed"); exit(1) }
            print(String(format: "glassoffscreen: %d × %d in %.0f ms", image.width, image.height, (CFAbsoluteTimeGetCurrent() - t) * 1000))
            _ = Rasterizer.writePNG(image, to: URL(fileURLWithPath: dir + "/offscreen.png"))
            if let a = load(dir + "/a.png") {
                // Ours where the real capture has the window's content (under its title bar).
                let ctx = CGContext(data: nil, width: a.width, height: a.height, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.draw(Rasterizer.sdr(image), in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                guard let b = ctx.makeImage() else { exit(1) }
                report(a, b, names: names, rect: { i in
                    let r = rect(i), s = CGFloat(a.width) / size.width
                    let bar = CGFloat(a.height) - size.height * s
                    return CGRect(x: r.minX * s, y: bar + (size.height - r.maxY) * s, width: r.width * s, height: r.height * s).integral
                }, out: dir + "/compare-offscreen.png")
            }
            exit(0)
        } }
    }

    /// An ordinary window made key, as glass looks in the app in front (and the presets are read: see
    /// SystemGlassPresets.load); with `--inactive` one behind every other (glass flat, as in a window behind).
    private static func window(_ size: CGSize) -> NSWindow {
        let active = !SelfTest.arguments.contains("--inactive")
        let w = NSWindow(contentRect: NSRect(origin: CGPoint(x: 40, y: 40), size: size), styleMask: active ? [.titled] : [.borderless], backing: .buffered, defer: false)
        if !active { w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow))) }
        w.isReleasedWhenClosed = false
        window = w
        return w
    }

    private static func show(_ w: NSWindow) {
        // `--light` / `--dark`: the window's appearance (the system's and the app's stay), for the real glass and ours.
        if let a = forcedDark { w.appearance = NSAppearance(named: a ? .darkAqua : .aqua) }
        if !SelfTest.arguments.contains("--inactive") {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
        } else {
            w.orderFrontRegardless()
        }
    }

    static func trace(_ s: String) { if SelfTest.arguments.contains("--trace") { print("glasscheck:", s); fflush(stdout) } }

    /// `--light` / `--dark`, else nil (the app's).
    static var forcedDark: Bool? {
        SelfTest.arguments.contains("--light") ? false : SelfTest.arguments.contains("--dark") ? true : nil
    }
    static var dark: Bool { forcedDark ?? SystemGlassPresets.appIsDark }

    private static func parse(_ n: String) -> (name: String, tint: [Double]?) {
        let parts = n.split(separator: "@")
        guard parts.count == 2 else { return (n, nil) }
        let c = parts[1].split(separator: ",").compactMap { Double($0) }
        return (String(parts[0]), GlassValue.rgba(c))
    }

    private static func load(_ path: String) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    private static func pixels(_ i: CGImage) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: i.width * i.height * 4)
        let ctx = CGContext(data: &px, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: i.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(Rasterizer.sdr(i), in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
        return px
    }

    private static func report(_ a: CGImage, _ b: CGImage, names: [String], rect: (Int) -> CGRect, out: String) {
        let pa = pixels(a), pb = pixels(b), w = a.width
        let pad = 40
        let r0 = rect(0)
        let cw = Int(r0.width) + 2 * pad, ch = Int(r0.height) + 2 * pad
        let sheet = CGContext(data: nil, width: cw * 3, height: ch * names.count, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for (i, n) in names.enumerated() {
            let r = rect(i)
            var sum = 0.0, count = 0.0, worst = 0, around = 0.0, aroundCount = 0.0, signed = 0.0
            var bands = [Double](repeating: 0, count: 5), bandCount = [Double](repeating: 0, count: 5)   // by distance outside, 8 px each
            var diff = [UInt8](repeating: 255, count: cw * ch * 4)
            for y in 0..<ch {
                for x in 0..<cw {
                    let sx = Int(r.minX) - pad + x, sy = Int(r.minY) - pad + y
                    guard sx >= 0, sy >= 0, sx < w, sy < a.height else { continue }
                    let o = (sy * w + sx) * 4, d = y * cw * 4 + x * 4
                    var m = 0
                    for c in 0..<3 { let e = abs(Int(pa[o + c]) - Int(pb[o + c])); m = max(m, e); diff[d + c] = UInt8(min(255, e * 4)) }
                    if r.contains(CGPoint(x: sx, y: sy)) { sum += Double(m); count += 1; worst = max(worst, m) } else {
                        around += Double(m); aroundCount += 1
                        // ours − real in luma: < 0 is ours darker
                        let la = 0.2126 * Double(pa[o]) + 0.7152 * Double(pa[o + 1]) + 0.0722 * Double(pa[o + 2])
                        let lb = 0.2126 * Double(pb[o]) + 0.7152 * Double(pb[o + 1]) + 0.0722 * Double(pb[o + 2])
                        signed += lb - la
                        let dx = max(r.minX - CGFloat(sx), CGFloat(sx) - r.maxX, 0), dy = max(r.minY - CGFloat(sy), CGFloat(sy) - r.maxY, 0)
                        let band = min(4, Int(max(dx, dy) / 8))
                        bands[band] += lb - la; bandCount[band] += 1
                    }
                }
            }
            print(String(format: "glasscompare %-20@ mean %.2f max %d, around it (shadow) %.2f", n as NSString, sum / max(count, 1), worst, around / max(aroundCount, 1))
                  + String(format: ", ours − real luma %+.2f; by 8 px out: ", signed / max(aroundCount, 1))
                  + zip(bands, bandCount).map { String(format: "%+.1f", $0 / max($1, 1)) }.joined(separator: " "))
            let crop = CGRect(x: r.minX - CGFloat(pad), y: r.minY - CGFloat(pad), width: CGFloat(cw), height: CGFloat(ch))
            let top = CGFloat(ch * (names.count - 1 - i))
            if let ca = a.cropping(to: crop) { sheet.draw(ca, in: CGRect(x: 0, y: top, width: CGFloat(cw), height: CGFloat(ch))) }
            if let cb = b.cropping(to: crop) { sheet.draw(cb, in: CGRect(x: CGFloat(cw), y: top, width: CGFloat(cw), height: CGFloat(ch))) }
            let dp = CGDataProvider(data: Data(diff) as CFData)!
            if let di = CGImage(width: cw, height: ch, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: cw * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: dp, decode: nil, shouldInterpolate: false, intent: .defaultIntent) {
                sheet.draw(di, in: CGRect(x: CGFloat(2 * cw), y: top, width: CGFloat(cw), height: CGFloat(ch)))
            }
        }
        if let img = sheet.makeImage(), let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, img, nil)
            CGImageDestinationFinalize(dest)
        }
        fflush(stdout)
    }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// A picture with detail for glass to bend and blur: a colour sweep, white diagonal stripes, thin dark lines.
final class StripedBackdrop: NSView {
    override func draw(_ r: NSRect) {
        if SelfTest.arguments.contains("--flatbackdrop") {   // one colour: only the glass's own light and shadow differ
            NSColor(srgbRed: 0.85, green: 0.62, blue: 0.40, alpha: 1).setFill()
            bounds.fill()
            return
        }
        NSGradient(colors: [.systemOrange, .systemPink, .systemPurple, .systemBlue, .systemTeal])!.draw(in: bounds, angle: -30)
        NSColor.white.withAlphaComponent(0.55).setStroke()
        let p = NSBezierPath(); p.lineWidth = 6
        var x = -bounds.height
        while x < bounds.width { p.move(to: NSPoint(x: x, y: 0)); p.line(to: NSPoint(x: x + bounds.height, y: bounds.height)); x += 22 }
        p.stroke()
        NSColor.black.withAlphaComponent(0.35).setStroke()
        let q = NSBezierPath(); q.lineWidth = 1
        var y = 0.0
        while y < bounds.height { q.move(to: NSPoint(x: 0, y: y)); q.line(to: NSPoint(x: bounds.width, y: y)); y += 14 }
        q.stroke()
    }
}

/// `--glassprops name`: SwiftUI's glass of that name and ours with its values, side by side in a key window, then every
/// property of their corresponding layers (the glassBackground backdrop, its SDF layer, the shape element, the
/// highlight layer, and the containers above the backdrop) that differs. For what the values alone do not explain.
@MainActor enum SystemGlassProps {
    private static var window: NSWindow?

    static func run(_ name: String) {
        let w = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 480, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 160))
        host.wantsLayer = true
        w.contentView = host
        window = w
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        SystemGlassPresets.shared.load {
            guard let g = SystemGlassReader.swiftUIGlass(name) else { print("glassprops: no glass \(name)"); exit(1) }
            let real = NSHostingView(rootView: Color.clear.frame(width: 200, height: 120).glassEffect(g, in: RoundedRectangle(cornerRadius: 30)))
            real.frame = NSRect(x: 20, y: 20, width: 200, height: 120)
            host.addSubview(real)
            let ours = SystemGlassLayer()
            ours.anchorPoint = .zero
            host.layer?.addSublayer(ours)
            ours.update(frame: CGRect(x: 260, y: 20, width: 200, height: 120),
                        elements: [.roundedRect(CGRect(x: 0, y: 0, width: 200, height: 120), radius: 30, continuous: true)],
                        values: SystemGlassPresets.shared.values(SystemGlassSettings(preset: "swiftui." + name)), k: 1)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                func find(_ root: CALayer, _ test: (CALayer) -> Bool) -> [CALayer] {
                    var out: [CALayer] = []
                    func walk(_ l: CALayer) { if test(l) { out.append(l) }; l.sublayers?.forEach(walk) }
                    walk(root)
                    return out
                }
                func cls(_ l: CALayer) -> String { String(describing: type(of: l)) }
                func isGlass(_ l: CALayer) -> Bool {
                    cls(l) == "CABackdropLayer" && ((l.value(forKey: "filters") as? [NSObject])?.first?.value(forKey: "name") as? String) == "glassBackground"
                }
                guard let rb = find(real.layer!, isGlass).first, let ob = find(ours, isGlass).first else { print("glassprops: no backdrop"); exit(1) }
                // Pairs: the backdrop and its first SDF layer, the elements, the highlight layers, and the chain of
                // containers from the backdrop up to the root (ours is shorter: compared as far as both go).
                var pairs: [(String, CALayer, CALayer)] = [("backdrop", rb, ob)]
                if let a = rb.sublayers?.first, let b = ob.sublayers?.first { pairs.append(("backdrop's SDF", a, b)) }
                let isElement = { (l: CALayer) in cls(l) == "CASDFElementLayer" }
                if let a = find(real.layer!, isElement).first, let b = find(ours, isElement).first { pairs.append(("element", a, b)) }
                let isLights = { (l: CALayer) in cls(l) == "CASDFLayer" && (l.value(forKey: "effect").map { String(describing: type(of: $0)) } == "CASDFKeyFillHighlightEffect") }
                if let a = find(real.layer!, isLights).first, let b = find(ours, isLights).first { pairs.append(("highlight", a, b)) }
                var ra = rb.superlayer, oa = ob.superlayer, depth = 1
                while let a = ra, let b = oa, a !== real.layer, b !== host.layer { pairs.append(("container \(depth) up", a, b)); ra = a.superlayer; oa = b.superlayer; depth += 1 }
                for (role, a, b) in pairs {
                    let pa = props(a), pb = props(b)
                    let keys = Set(pa.keys).union(pb.keys).filter { pa[$0] != pb[$0] }.sorted()
                    print("== \(role): \(cls(a)) vs \(cls(b)), \(keys.count) differ")
                    for k in keys { print("   \(k): real \(pa[k] ?? "-")  ours \(pb[k] ?? "-")") }
                }
                fflush(stdout)
                exit(0)
            }
        }
    }

    /// Every Objective-C property of a layer (and of its effect), as text; frames and identities left out.
    private static func props(_ o: NSObject) -> [String: String] {
        let skip: Set<String> = ["sublayers", "superlayer", "delegate", "layoutManager", "context", "contents", "presentationLayer", "modelLayer",
                                 "sourceLayer", "debugDescription", "description", "hash", "superclass", "animationKeys", "frame", "position",
                                 "bounds", "visibleRect", "quickLookFrame", "jet_focusedFrame", "currentLayer", "quickLookLayer",
                                 "unsafeUnretainedDelegate", "swiftUI_displayListID", "name", "groupName", "mask", "sourceLayerRenderId",
                                 "sourceContextId", "filters", "effect", "accessibilityFrame"]
        var out: [String: String] = [:]
        var c: AnyClass? = type(of: o)
        while let k = c, k != NSObject.self {
            var n: UInt32 = 0
            if let list = class_copyPropertyList(k, &n) {
                for i in 0..<Int(n) {
                    let p = String(cString: property_getName(list[i]))
                    if skip.contains(p) || out[p] != nil { continue }
                    if let v = o.value(forKey: p) { out[p] = "\(v)".replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "0x[0-9a-f]+", with: "", options: .regularExpression) }
                }
                free(list)
            }
            c = class_getSuperclass(k)
        }
        if let l = o as? CALayer, let e = l.value(forKey: "effect") as? NSObject, String(describing: type(of: l)).hasPrefix("CASDF") {
            for (k, v) in props(e) { out["effect." + k] = v }
        }
        return out
    }
}
