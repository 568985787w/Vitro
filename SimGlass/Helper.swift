// vitro-simglass (iOS simulator): draws Liquid Glass with the simulator's own SwiftUI and Core Animation, for Vitro's
// iOS System Glass presets. Spawned by host.m, without a booted simulator, a window or a UIApplication: a
// `_UIHostingView` builds the glass's layers (`_renderForTest`), and CARenderer draws them over Vitro's picture.
//
// Protocol (fd 3 in, fd 4 out): a message is a little-endian UInt32 header length, a JSON header, then `bytes` bytes.
//   helper → Vitro, once warmed up: {"hello":1, "os":"27.2", "kinds":[…]}
//   Vitro → helper: {"w":px, "h":px, "k":px per point, "bytes":w*h*4, "glasses":[{"kind":"dock", "dark":false,
//                    "tint":[r,g,b,a]?, "light":radians clockwise from the top?, "diffusion":0…1 (iOS 27)?, "shapes":[{"rect":[x,y,w,h], "radius":r, "continuous":b} | {"path":[ops…]}]}]}
//                   + the picture behind: RGBA8, premultiplied, sRGB, first row the top.
//                   Shapes in points (y down); path ops: 0 x y move, 1 x y line, 2 cx cy x y quad, 3 c1x c1y c2x c2y x y
//                   curve, 4 close. Glasses are drawn bottom to top; each one's shapes merge as one glass.
//   helper → Vitro: {"w", "h", "bytes", "ms"} + the picture with the glass, as sent; or {"error": "…"}.
// Shared surfaces (2026-12-04): a request with "share":true is also answered with "in" and "out", the IDs of two global
// IOSurfaces of its size (RGBA8, premultiplied sRGB) that this helper keeps for a while (the last few sizes). Vitro
// then writes the picture into "in" itself and asks with "surface":true and no bytes; the glass is drawn into "out"
// (first row the bottom, as the texture) and the answer has no bytes either. {"error":"no surface"}: that size's
// pair is gone; ask the pipe way again. In the simulator these are real IOSurfaces, made by the host for us, so
// neither side copies the picture through the pipes or Metal's XPC (1.9 → 0.8 ms a request at 600 × 516).
// Ends when fd 3 closes.
import UIKit
import SwiftUI
import Metal
import IOSurface

setvbuf(stderr, nil, _IONBF, 0)
let verbose = getenv("SIMGLASS_VERBOSE") != nil
func log(_ s: String) { if verbose { FileHandle.standardError.write(("[simglass] " + s + "\n").data(using: .utf8)!) } }

// MARK: The runtime's glass

@_silgen_name("tramp_get") func tramp_get(_ fn: UnsafeRawPointer, _ out: UnsafeMutableRawPointer)
@_silgen_name("tramp_1") func tramp_1(_ fn: UnsafeRawPointer, _ out: UnsafeMutableRawPointer, _ arg: UnsafeRawPointer)

let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
let osVersion: String = {
    let v = ProcessInfo.processInfo.operatingSystemVersion
    return v.patchVersion > 0 ? "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)" : "\(v.majorVersion).\(v.minorVersion)"
}()
let me = dlopen(nil, RTLD_NOW)

/// A glass SwiftUI applies: `Glass` (iOS 27's private `_Glass` statics, or the public ones), or iOS 26's private
/// `Material._glass(_GlassVariant)`, which only takes a background.
enum Kind {
    case glass(Glass)
    case material(Material)
}

/// iOS 27 and later: `Glass._<name>` (a 40-byte struct, returned directly).
func privateGlass(_ n: String) -> Glass? {
    guard MemoryLayout<Glass>.size == 40, let p = dlsym(me, "$s7SwiftUI6_GlassV\(n.count)\(n)ACvgZ") else { return nil }
    return unsafeBitCast(p, to: (@convention(thin) () -> Glass).self)()
}
/// iOS 26: `Material._glass(Material._GlassVariant.<name>)`; both resilient (indirect results: tramp.s).
func glassMaterial(_ n: String) -> Material? {
    guard let get = dlsym(me, "$s7SwiftUI8MaterialV13_GlassVariantV\(n.count)\(n)AEvgZ"),
          let glass = dlsym(me, "$s7SwiftUI8MaterialV6_glassyA2C13_GlassVariantVFZ") else { return nil }
    let variant = UnsafeMutableRawPointer.allocate(byteCount: 1024, alignment: 16)
    tramp_get(get, variant)
    let m = UnsafeMutableRawPointer.allocate(byteCount: max(MemoryLayout<Material>.size, 16) + 64, alignment: 16)
    tramp_1(glass, m, variant)
    return m.load(as: Material.self)   // (both kept: the material may refer to the variant)
}

let candidates27 = ["regular", "clear", "identity", "appIcons", "camera", "cartouchePopover", "control", "controlCenter", "dock",
                    "keyboard", "loupe", "menu", "monogram", "notificationCenter", "siri", "siriSnippet", "slider", "vibrantFill", "widgets"]
let candidates26 = ["regular", "clear", "abuttedSidebar", "appIcons", "avplayer", "bubbles", "carplayUltra", "controlCenter", "dock",
                    "facetime", "inspector", "monogram", "notificationCenter", "sidebar", "text", "widgets"]

var kinds: [String: Kind] = [:]
func loadKinds() -> [String] {
    var names: [String] = []
    for n in major >= 27 ? candidates27 : candidates26 {
        var k: Kind?
        if major >= 27, let g = privateGlass(n) { k = .glass(g) }
        else if n == "regular" { k = .glass(.regular) }
        else if n == "clear" { k = .glass(.clear) }
        else if n == "identity" { k = .glass(.identity) }
        else if major < 27, let m = glassMaterial(n) { k = .material(m) }
        if let k { kinds[n] = k; names.append(n) }
    }
    return names
}

// MARK: Shapes

struct PathShape: Shape {
    var path: Path
    func path(in rect: CGRect) -> Path { path }
}

struct GlassShape {
    var frame: CGRect
    var shape: AnyShape
}

func shapes(_ list: [[String: Any]]) -> [GlassShape] {
    list.compactMap { s in
        if let r = s["rect"] as? [Double], r.count == 4 {
            let frame = CGRect(x: r[0], y: r[1], width: r[2], height: r[3])
            let radius = s["radius"] as? Double ?? 0
            let style: RoundedCornerStyle = (s["continuous"] as? Bool ?? false) ? .continuous : .circular
            return GlassShape(frame: frame, shape: AnyShape(RoundedRectangle(cornerRadius: radius, style: style)))
        }
        guard let ops = s["path"] as? [Double] else { return nil }
        var p = Path()
        var i = 0
        func pt(_ j: Int) -> CGPoint { CGPoint(x: ops[j], y: ops[j + 1]) }
        while i < ops.count {
            switch Int(ops[i]) {
            case 0 where i + 2 < ops.count: p.move(to: pt(i + 1)); i += 3
            case 1 where i + 2 < ops.count: p.addLine(to: pt(i + 1)); i += 3
            case 2 where i + 4 < ops.count: p.addQuadCurve(to: pt(i + 3), control: pt(i + 1)); i += 5
            case 3 where i + 6 < ops.count: p.addCurve(to: pt(i + 5), control1: pt(i + 1), control2: pt(i + 3)); i += 7
            case 4: p.closeSubpath(); i += 1
            default: i = ops.count
            }
        }
        let box = p.boundingRect
        guard box.width > 0, box.height > 0 else { return nil }
        return GlassShape(frame: box, shape: AnyShape(PathShape(path: p.offsetBy(dx: -box.minX, dy: -box.minY))))
    }
}

/// One glass: its shapes, placed in a view the size of the picture (points).
func glassView(_ g: [String: Any], size: CGSize) -> AnyView {
    let kind = kinds[g["kind"] as? String ?? ""] ?? kinds["regular"]!
    let dark = g["dark"] as? Bool ?? false
    let tint = (g["tint"] as? [Double]).flatMap { t in t.count == 4 ? Color(.sRGB, red: t[0], green: t[1], blue: t[2], opacity: t[3]) : nil }
    let list = shapes(g["shapes"] as? [[String: Any]] ?? [])
    func placed(_ s: GlassShape) -> some View {
        Color.clear.frame(width: s.frame.width, height: s.frame.height)
    }
    let body: AnyView
    switch kind {
    case .glass(let glass):
        let tinted = tint.map { glass.tint($0) } ?? glass
        body = AnyView(GlassEffectContainer(spacing: 0) {
            ZStack(alignment: .topLeading) {
                ForEach(list.indices, id: \.self) { i in
                    placed(list[i]).glassEffect(tinted, in: list[i].shape).position(x: list[i].frame.midX, y: list[i].frame.midY)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        })
    case .material(let material):
        body = AnyView(ZStack(alignment: .topLeading) {
            ForEach(list.indices, id: \.self) { i in
                placed(list[i]).background(material, in: list[i].shape).position(x: list[i].frame.midX, y: list[i].frame.midY)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading))
    }
    // SwiftUI rounds positions and sizes to its pixels, here whole points (no screen). The piece's origin is a whole
    // pixel of the picture, a fraction of a point at most scales, so a glass landed up to half a point off, and
    // differently at each scale: it jumped as the frames while something changes (the screen's pixels) gave way to
    // the still frame (the render scale), and back (2026-12-03). At 64 pixels a point it lands within 1/64 of where
    // it is asked, at every scale (--simpos); the glass is drawn the same (only rounding uses this, not the layers'
    // resolution: the same time and memory).
    let diffusion = g["diffusion"] as? Double
    return AnyView(body.environment(\.colorScheme, dark ? .dark : .light).environment(\.displayScale, 64)
        .transformEnvironment(\.self) { env in if let diffusion { Diffusion.set(diffusion, in: &env) } })
}

// MARK: Layer tree (SIMGLASS_TREE=file: written once, to find what the light turns)

let dumpTree = getenv("SIMGLASS_TREE") != nil
var dumped = false
var treeText = ""
func dump(_ l: CALayer, _ depth: Int = 0) {
    var line = String(repeating: "  ", count: depth) + String(describing: type(of: l))
    for key in ["effect", "highlightEffect", "fillEffect", "material"] where l.responds(to: NSSelectorFromString(key)) {
        if let v = l.value(forKey: key) as? NSObject { line += " \(key)=\(type(of: v))" + angles(v) }
    }
    if let fs = l.filters as? [NSObject] {
        for f in fs { line += " filter " + ((f.value(forKey: "name") as? String) ?? "?") + angles(f) }
    }
    if let fs = l.backgroundFilters as? [NSObject] {
        for f in fs { line += " bgfilter " + ((f.value(forKey: "name") as? String) ?? "?") + angles(f) }
    }
    if let fs = l.filters as? [NSObject] {
        for f in fs {
            let n = (f.value(forKey: "name") as? String) ?? "?"
            for k in ["inputKeyFillHighlightAngle", "inputKeyFillHighlightEffectOffset", "inputKeyFillHighlightIntensity"] {
                if let v = l.value(forKeyPath: "filters.\(n).\(k)") { line += " [\(n).\(k)=\(v)]" }
            }
        }
    }
    treeText += line + "\n"
    for c in l.sublayers ?? [] { dump(c, depth + 1) }
}
func angles(_ o: NSObject) -> String {
    var out = ""
    var cls: AnyClass? = type(of: o)
    var names: [String] = []
    while let c = cls, c != NSObject.self {
        var n: UInt32 = 0
        if let props = class_copyPropertyList(c, &n) { for i in 0..<Int(n) { names.append(String(cString: property_getName(props[i]))) }; free(props) }
        cls = class_getSuperclass(c)
    }
    if o.responds(to: NSSelectorFromString("inputKeys")), let keys = o.value(forKey: "inputKeys") as? [String] { names += keys }
    let everything = String(describing: type(of: o)).contains("Highlight") || String(describing: type(of: o)).contains("CAFilter")
    for k in Set(names).sorted() where everything || k.lowercased().contains("angle") || k.lowercased().contains("light") {
        guard o.responds(to: NSSelectorFromString(k)) || names.contains(k) else { continue }
        if let v = o.value(forKey: k) { out += " \(k)=\(v)" }
    }
    return out
}

// MARK: Light

/// Turns the glass in `layer`'s tree to a light from `bearing` (radians clockwise from the top), or back to the
/// runtime's own light (nil). The highlight (`CASDFKeyFillHighlightEffect`: key and fill angles, clockwise, iOS's own
/// key from the top left) gets its key light from `bearing` and the fill turned as much; the `glassBackground`
/// filter's highlight angle (counter-clockwise) turns as much the other way, as Vitro turns the macOS layers. The
/// hosts are reused, so the runtime's own angles are kept on the layer and only taken anew when SwiftUI set others.
func turnLight(_ layer: CALayer, bearing: Double?) {
    func number(_ o: NSObject, _ k: String) -> Double? { (o.value(forKey: k) as? NSNumber)?.doubleValue }
    func own(_ l: CALayer, _ key: String, current: Double) -> Double {
        if let set = (l.value(forKey: "vitro.\(key).set") as? NSNumber)?.doubleValue, abs(set - current) < 1e-9,
           let base = (l.value(forKey: "vitro.\(key).own") as? NSNumber)?.doubleValue { return base }
        l.setValue(current, forKey: "vitro.\(key).own")
        return current
    }
    func walk(_ l: CALayer, turn: inout Double?) {
        if let effect = (l.value(forKey: "effect") as? NSObject).flatMap({ String(describing: type(of: $0)) == "CASDFKeyFillHighlightEffect" ? $0 : nil }),
           let key = number(effect, "keyAngle"), let fill = number(effect, "fillAngle") {
            let key0 = own(l, "key", current: key), fill0 = own(l, "fill", current: fill)
            let t = bearing.map { $0 - key0 } ?? 0
            if turn == nil { turn = t }
            if let e = effect.copy() as? NSObject {
                e.setValue(key0 + t, forKey: "keyAngle")
                e.setValue(fill0 + t, forKey: "fillAngle")
                l.setValue(e, forKey: "effect")
                l.setValue(key0 + t, forKey: "vitro.key.set")
                l.setValue(fill0 + t, forKey: "vitro.fill.set")
            }
        }
        for c in l.sublayers ?? [] { walk(c, turn: &turn) }
    }
    func filters(_ l: CALayer, turn: Double) {
        // (iOS 26.5's SwiftUI leaves it unset, and set or not it changes nothing in an SDR picture: only turned when set.)
        if let fs = l.filters as? [NSObject], fs.contains(where: { ($0.value(forKey: "name") as? String) == "glassBackground" }),
           let a = (l.value(forKeyPath: "filters.glassBackground.inputKeyFillHighlightAngle") as? NSNumber)?.doubleValue {
            let a0 = own(l, "filter", current: a)
            l.setValue(a0 - turn, forKeyPath: "filters.glassBackground.inputKeyFillHighlightAngle")
            l.setValue(a0 - turn, forKey: "vitro.filter.set")
        }
        for c in l.sublayers ?? [] { filters(c, turn: turn) }
    }
    var turn: Double?
    walk(layer, turn: &turn)
    filters(layer, turn: turn ?? 0)
}

// MARK: Drawing

let device = MTLCreateSystemDefaultDevice()!
let queue = device.makeCommandQueue()!
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

final class Drawer {
    /// SIMGLASS_ALWAYSUPDATE=1: SwiftUI updates every glass on every request (as before 2026-12-04), to compare.
    static let alwaysUpdate = getenv("SIMGLASS_ALWAYSUPDATE") != nil
    let container = UIView()
    let picture = CALayer()
    var hosts: [_UIHostingView<AnyView>] = []
    /// What each host last drew, and at what size: a request that changes only the picture behind (a movie playing,
    /// a part below changed) leaves the glass as it is, and SwiftUI's update (0.5–0.7 ms a glass) is skipped. Its
    /// backdrop is read by Core Animation when it renders, so the new picture shows through all the same.
    var drawn: [(glass: NSDictionary, size: CGSize)?] = []
    var texture: MTLTexture?
    var renderer: CARenderer?
    var destination: MTLTexture?
    let root = CALayer()

    /// A size's shared surfaces: the picture behind (in), the picture with the glass (out, and its texture).
    final class Pair {
        let input: IOSurfaceRef, output: IOSurfaceRef, texture: MTLTexture
        init?(w: Int, h: Int) {
            func make() -> IOSurfaceRef? {
                let props: [String: Any] = ["IOSurfaceWidth": w, "IOSurfaceHeight": h, "IOSurfaceBytesPerElement": 4,
                                            "IOSurfacePixelFormat": 0x5247_4241 /* 'RGBA' */, "IOSurfaceIsGlobal": true]
                guard let s = IOSurfaceCreate(props as CFDictionary) else { return nil }
                if let space = srgb.copyPropertyList() { IOSurfaceSetValue(s, "IOSurfaceColorSpace" as CFString, space) }
                return s
            }
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
            td.usage = [.renderTarget, .shaderRead]
            td.storageMode = .shared
            guard let i = make(), let o = make(), let t = device.makeTexture(descriptor: td, iosurface: o, plane: 0) else { return nil }
            input = i; output = o; texture = t
        }
    }
    /// The last few sizes' pairs, the latest used last (a drag's piece keeps its size; resizing goes through many).
    var pairs: [(key: String, pair: Pair)] = []
    func pair(w: Int, h: Int, make: Bool) -> Pair? {
        let key = "\(w)x\(h)"
        if let i = pairs.firstIndex(where: { $0.key == key }) {
            let p = pairs.remove(at: i)
            pairs.append(p)
            return p.pair
        }
        guard make, let p = Pair(w: w, h: h) else { return nil }
        pairs.append((key, p))
        if pairs.count > 4 { pairs.removeFirst(pairs.count - 4) }
        return p
    }

    init() {
        container.layer.anchorPoint = .zero
        container.layer.position = .zero
        container.layer.addSublayer(picture)
        root.addSublayer(container.layer)
        root.anchorPoint = .zero
        // CARenderer draws into the texture y up (its first row the bottom), so contents (a CGImage, the glass's
        // rasterized shapes) came out upside down against the geometry: flipped as a whole, read back bottom up.
        root.isGeometryFlipped = true
    }

    /// `pixels` (premultiplied RGBA8, w × h) with `glasses` over it, into `out`; or, with `shared`, its input with
    /// the glass over it into its output.
    func draw(w: Int, h: Int, k: CGFloat, glasses: [[String: Any]], pixels: UnsafeRawPointer?, out: UnsafeMutableRawPointer?, shared: Pair? = nil) -> Bool {
        if shared == nil, texture?.width != w || texture?.height != h {
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
            td.usage = [.renderTarget, .shaderRead]
            td.storageMode = .shared
            guard let t = device.makeTexture(descriptor: td) else { return false }
            texture = t
        }
        guard let target = shared?.texture ?? texture else { return false }
        // One renderer, its destination changed: a new renderer's first frame took about 100 ms (its layer tree and the
        // glass's textures made again), every time a dragged piece came a pixel wider or narrower.
        if let renderer {
            if destination !== target { renderer.setDestination(target) }
        } else {
            renderer = CARenderer(mtlTexture: target, options: [kCARendererMetalCommandQueue as String: queue, kCARendererColorSpace as String: srgb])
            renderer?.layer = root
        }
        destination = target
        guard let renderer else { return false }
        var marks: [(String, CFTimeInterval)] = [("start", CACurrentMediaTime())]
        let size = CGSize(width: CGFloat(w) / k, height: CGFloat(h) / k)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.frame = CGRect(x: 0, y: 0, width: w, height: h)
        renderer.bounds = root.bounds
        container.bounds = CGRect(origin: .zero, size: size)
        container.layer.setAffineTransform(CGAffineTransform(scaleX: k, y: k))
        picture.frame = CGRect(origin: .zero, size: size)
        if let shared {
            // The same surface, new pixels: Core Animation is told so (it would keep what it drew from it).
            picture.contents = shared.input
            picture.perform(Selector(("setContentsChanged")))
        } else if let pixels {
            let data = Data(bytes: pixels, count: w * h * 4) as CFData
            picture.contents = CGDataProvider(data: data).flatMap {
                CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: srgb,
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: $0,
                        decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            }
        }
        while hosts.count < glasses.count {
            let v = _UIHostingView(rootView: AnyView(EmptyView()))
            v.backgroundColor = .clear
            hosts.append(v)
        }
        for (i, v) in hosts.enumerated() {
            while drawn.count <= i { drawn.append(nil) }
            if i < glasses.count {
                let glass = glasses[i] as NSDictionary
                if let last = drawn[i], last.size == size, last.glass.isEqual(glass), v.superview != nil, !Self.alwaysUpdate {
                    marks.append(("same", CACurrentMediaTime()))
                    continue
                }
                v.frame = CGRect(origin: .zero, size: size)
                v.rootView = glassView(glasses[i], size: size)
                if v.superview == nil { container.addSubview(v) }
                v._renderForTest(interval: 0)
                turnLight(v.layer, bearing: glasses[i]["light"] as? Double)
                drawn[i] = (glass, size)
                marks.append(("swiftui", CACurrentMediaTime()))
            } else if v.superview != nil {
                v.rootView = AnyView(EmptyView())
                v.removeFromSuperview()
                drawn[i] = nil
            }
        }
        CATransaction.commit()
        CATransaction.flush()
        marks.append(("commit", CACurrentMediaTime()))
        if dumpTree, !dumped, glasses.count > 0, w > 100 {
            dumped = true
            dump(root)
            try? treeText.write(toFile: String(cString: getenv("SIMGLASS_TREE")), atomically: true, encoding: .utf8)
        }
        // Far ahead: any animation SwiftUI or UIKit started is over, the glass as it settles.
        renderer.beginFrame(atTime: CACurrentMediaTime() + 3600, timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        marks.append(("render", CACurrentMediaTime()))
        let fence = queue.makeCommandBuffer()
        fence?.commit()
        fence?.waitUntilCompleted()
        marks.append(("gpu", CACurrentMediaTime()))
        guard shared == nil, let out else {
            if verbose { log("\(w)×\(h) shared: " + zip(marks.dropFirst(), marks).map { String(format: "%@ %.1f", $0.0.0, ($0.0.1 - $0.1.1) * 1000) }.joined(separator: ", ")) }
            return true
        }
        let texture = target
        // One read (in the simulator each Metal call goes to the host: a read a row took 45 of 50 ms at 856²), then
        // the rows turned over in place (the texture's first row is the bottom).
        texture.getBytes(out, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let row = w * 4
        let tmp = UnsafeMutableRawPointer.allocate(byteCount: row, alignment: 16)
        for y in 0..<(h / 2) {
            let a = out + y * row, b = out + (h - 1 - y) * row
            tmp.copyMemory(from: a, byteCount: row)
            a.copyMemory(from: b, byteCount: row)
            b.copyMemory(from: tmp, byteCount: row)
        }
        tmp.deallocate()
        marks.append(("read", CACurrentMediaTime()))
        if verbose { log("\(w)×\(h): " + zip(marks.dropFirst(), marks).map { String(format: "%@ %.1f", $0.0.0, ($0.0.1 - $0.1.1) * 1000) }.joined(separator: ", ")) }
        return true
    }
}

// MARK: Messages

func readAll(_ fd: Int32, _ p: UnsafeMutableRawPointer, _ n: Int) -> Bool {
    var got = 0
    while got < n {
        let r = read(fd, p + got, n - got)
        if r < 0, errno == EINTR { continue }
        if r <= 0 { return false }
        got += r
    }
    return true
}
func writeAll(_ fd: Int32, _ p: UnsafeRawPointer, _ n: Int) -> Bool {
    var put = 0
    while put < n {
        let r = write(fd, p + put, n - put)
        if r < 0, errno == EINTR { continue }
        if r <= 0 { return false }
        put += r
    }
    return true
}
func send(_ header: [String: Any], _ payload: UnsafeRawPointer? = nil, count: Int = 0) {
    var h = header
    h["bytes"] = payload == nil ? 0 : count
    let json = try! JSONSerialization.data(withJSONObject: h)
    var len = UInt32(json.count).littleEndian
    guard writeAll(4, &len, 4), json.withUnsafeBytes({ writeAll(4, $0.baseAddress!, json.count) }) else { exit(0) }
    if let payload, count > 0, !writeAll(4, payload, count) { exit(0) }
}

signal(SIGPIPE, SIG_IGN)
let names = loadKinds()
log("iOS \(osVersion): \(names.joined(separator: " "))")
let drawer = Drawer()
// Warm up (Metal compiles the glass's shaders on the first frame) before saying hello.
do {
    let t = CACurrentMediaTime()
    let n = 64 * 64 * 4
    let a = UnsafeMutableRawPointer.allocate(byteCount: n, alignment: 16), b = UnsafeMutableRawPointer.allocate(byteCount: n, alignment: 16)
    memset(a, 0x80, n)
    let warm: [[String: Any]] = [["kind": "regular", "shapes": [["rect": [4, 4, 24, 24], "radius": 8]]],
                                 ["kind": "clear", "dark": true, "shapes": [["path": [0, 2, 2, 1, 28, 2, 1, 14, 28, 4]]]]]
    _ = drawer.draw(w: 64, h: 64, k: 2, glasses: warm, pixels: a, out: b)
    a.deallocate(); b.deallocate()
    log(String(format: "warmed up in %.0f ms", (CACurrentMediaTime() - t) * 1000))
}
send(["hello": 1, "os": osVersion, "kinds": names])

Thread.detachNewThread {
    var buffer = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 16), capacity = 1
    var output = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 16), outCapacity = 1
    while true {
        var len: UInt32 = 0
        guard readAll(3, &len, 4) else { exit(0) }
        let hn = Int(UInt32(littleEndian: len))
        guard hn > 0, hn < 64 << 20 else { exit(1) }
        var hdata = Data(count: hn)
        guard hdata.withUnsafeMutableBytes({ readAll(3, $0.baseAddress!, hn) }) else { exit(0) }
        guard let header = (try? JSONSerialization.jsonObject(with: hdata)) as? [String: Any] else { exit(1) }
        let bytes = header["bytes"] as? Int ?? 0
        if bytes > capacity { buffer.deallocate(); buffer = .allocate(byteCount: bytes, alignment: 16); capacity = bytes }
        guard bytes == 0 || readAll(3, buffer, bytes) else { exit(0) }
        let w = header["w"] as? Int ?? 0, h = header["h"] as? Int ?? 0
        let k = CGFloat(header["k"] as? Double ?? 1)
        let glasses = header["glasses"] as? [[String: Any]] ?? []
        if header["surface"] as? Bool == true {
            guard w > 0, h > 0, w <= 16384, h <= 16384, bytes == 0, k > 0 else { send(["error": "bad request \(w)×\(h)"]); continue }
            let t = CACurrentMediaTime()
            let result: String? = DispatchQueue.main.sync {
                autoreleasepool {
                    guard let p = drawer.pair(w: w, h: h, make: false) else { return "no surface" }
                    return drawer.draw(w: w, h: h, k: k, glasses: glasses, pixels: nil, out: nil, shared: p) ? nil : "could not draw \(w)×\(h)"
                }
            }
            if let result { send(["error": result]) } else { send(["w": w, "h": h, "ms": (CACurrentMediaTime() - t) * 1000]) }
            continue
        }
        guard w > 0, h > 0, w <= 16384, h <= 16384, bytes == w * h * 4, k > 0 else {
            send(["error": "bad request \(w)×\(h), \(bytes) bytes"])
            continue
        }
        if bytes > outCapacity { output.deallocate(); output = .allocate(byteCount: bytes, alignment: 16); outCapacity = bytes }
        let t = CACurrentMediaTime()
        let (pin, pout) = (UnsafeRawPointer(buffer), output)
        let share = header["share"] as? Bool == true
        let (ok, ids) = DispatchQueue.main.sync { () -> (Bool, [String: Any]) in
            autoreleasepool {
                let ok = drawer.draw(w: w, h: h, k: k, glasses: glasses, pixels: pin, out: pout)
                guard ok, share, let p = drawer.pair(w: w, h: h, make: true) else { return (ok, [:]) }
                return (ok, ["in": Int(IOSurfaceGetID(p.input)), "out": Int(IOSurfaceGetID(p.output))])
            }
        }
        if ok {
            send(["w": w, "h": h, "ms": (CACurrentMediaTime() - t) * 1000].merging(ids) { a, _ in a }, output, count: bytes)
        } else {
            send(["error": "could not draw \(w)×\(h)"])
        }
    }
}
RunLoop.main.run()


// MARK: The Liquid Glass slider (iOS 27)

/// Settings ▸ Display & Brightness's Liquid Glass slider, for one glass: SwiftUI's private environment value
/// `glassDiffusion` (`_Glass.Diffusion.amount(x)`, 0 clear … 1 tinted), through its symbols (tramp.s: the setter takes
/// the value by address and the environment in x20). iOS 26 has none. (Statics, not globals: this file's top-level
/// code runs the helper's loop, so globals declared below it would never be set.)
@_silgen_name("tramp_set") func tramp_set(_ fn: UnsafeRawPointer, _ me: UnsafeMutableRawPointer, _ value: UnsafeRawPointer)
@_silgen_name("tramp_float") func tramp_float(_ fn: UnsafeRawPointer, _ out: UnsafeMutableRawPointer, _ a: Float)
enum Diffusion {
    static let setter = dlsym(dlopen(nil, RTLD_NOW), "$s7SwiftUI17EnvironmentValuesVAAE14glassDiffusionAA6_GlassV0F0Vvs")
    static let amount = dlsym(dlopen(nil, RTLD_NOW), "$s7SwiftUI6_GlassV9DiffusionV6amountyAESfFZ")
    static func set(_ x: Double, in env: inout EnvironmentValues) {
        guard let setter, let amount else { return }
        var value = (UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0))   // 64 bytes (5 used)
        withUnsafeMutableBytes(of: &value) { out in
            tramp_float(amount, out.baseAddress!, Float(min(max(x, 0), 1)))
            withUnsafeMutablePointer(to: &env) { tramp_set(setter, UnsafeMutableRawPointer($0), out.baseAddress!) }
        }
    }
}
