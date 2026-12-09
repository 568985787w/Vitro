import AppKit

/// View ▸ Glass Maps: what the renderer computes for each glass group (vitro maps), drawn over the canvas.
enum GlassMapsView: String, CaseIterable {
    case off, height, direction, edgeBlur, refraction
    var title: String {
        switch self {
        case .off: "Off"
        case .height: "Height"
        case .direction: "Direction"
        case .edgeBlur: "Edge Blur"
        case .refraction: "Refraction"
        }
    }
    /// What each shows (the inspector's tooltips).
    var help: String {
        switch self {
        case .off: ""
        case .height: "Glass height"
        case .direction: "Direction into the shape (red: across, green: down)"
        case .edgeBlur: "Softened edge used for the chromatic shadow"
        case .refraction: "Grid as seen through the glass"
        }
    }
}

/// The maps come from `vitro maps --raw` in a process of its own: reading them swaps Metal's methods for the whole
/// process, which the app must not do. Refraction comes from `vitro refraction --raw` the same way (six renders a
/// refracting group at 512 px, kept out of the app's renderer). Asked for after an edit has rested (0.35 s, as the live canvas waits), never
/// while dragging, and a newer edit ends a run that is under way. The process runs at utility priority; the overlay
/// itself is one still image, drawn once per result, view and selection.
@MainActor final class GlassMapsOverlay {
    enum Source {
        case maps, refraction
        var command: String { self == .maps ? "maps" : "refraction" }
        var channels: Int { self == .maps ? 4 : 3 }
        var none: String { self == .maps ? "No group has Liquid Glass on in this appearance" : "No group refracts in this appearance" }
    }
    struct Group {
        let index: Int          // in the file the process read (−1: not known)
        let name: String
        let values: [Float16]   // maps: w × h × (height, x, y, edge blur); refraction: w × h × (x, y, T)
    }
    struct Result {
        let doc: SceneDocument
        let w: Int, h: Int
        let groups: [Group]          // the groups with maps, bottom to top
        let groupsInFile: Int
        let note: String?            // why there is nothing to show
        var under: FloatPixels? = nil   // refraction: the icon as rendered, for the grid lines' colours
    }

    /// Called on the main thread when a result or an image lands.
    var changed: (() -> Void)?
    private(set) var result: Result?
    private(set) var busy = false
    let source: Source
    init(_ source: Source) { self.source = source }
    private var running: (doc: SceneDocument, process: Process?)?
    private var waiting: (doc: SceneDocument, work: DispatchWorkItem)?
    private var image: (key: ImageKey, image: CGImage?)?
    private var drawing: ImageKey?
    private static let queue = DispatchQueue(label: "glass-maps", qos: .utility)
    nonisolated private static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vitro-maps-\(getpid())")
    static let log = LaunchEnvironment.values["VITRO_MAPSOVERLAYLOG"] != nil

    private struct ImageKey: Equatable {
        let doc: SceneDocument
        let view: GlassMapsView
        let group: Int?
    }

    /// The maps of `doc` are wanted. Starts a run once `doc` has stayed the document for a moment.
    func want(_ doc: SceneDocument) {
        if result?.doc == doc || running?.doc == doc || waiting?.doc == doc { return }
        waiting?.work.cancel()
        if let r = running { r.process?.terminate(); running = nil }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.waiting?.doc == doc else { return }
            self.waiting = nil
            self.start(doc)
        }
        waiting = (doc, work)
        busy = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    /// Off: nothing runs, and the maps are let go (8 MB a group at 1024 px; on again, they take about 0.35 s).
    func stop() {
        guard waiting != nil || running != nil || result != nil || image != nil else { return }
        waiting?.work.cancel(); waiting = nil
        running?.process?.terminate(); running = nil
        busy = false
        result = nil
        image = nil
        drawing = nil
    }

    private func start(_ doc: SceneDocument) {
        running = (doc, nil)
        let started = CFAbsoluteTimeGetCurrent()
        let options = ["--appearance", CLI.cliName(doc.appearance),
                       "--platform", doc.platform == .watch ? "watchos" : "ios",
                       "--generation", doc.generation == 0 ? "off" : String(doc.generation)]
        let source = self.source
        Self.queue.async { [weak self] in
            let outcome = Self.run(doc, source: source, options: options) { process in
                DispatchQueue.main.async { if let self, self.running?.doc == doc { self.running = (doc, process) } else { process.terminate() } }
            }
            DispatchQueue.main.async {
                guard let self, self.running?.doc == doc else { return }   // a newer edit took over
                self.running = nil
                self.busy = self.waiting != nil
                if Self.log { print(String(format: "glass %@: %.0f ms, %@", source.command, (CFAbsoluteTimeGetCurrent() - started) * 1000, outcome.note ?? "\(outcome.groups.count) groups")); fflush(stdout) }
                self.result = outcome
                self.changed?()
            }
        }
    }

    /// Writes `doc` as an .icon and reads its maps with `vitro maps --raw`. Render queue.
    nonisolated private static func run(_ doc: SceneDocument, source: Source, options: [String], started: (Process) -> Void) -> Result {
        func fail(_ note: String) -> Result { Result(doc: doc, w: 0, h: 0, groups: [], groupsInFile: 0, note: note) }
        let fm = FileManager.default
        let work = folder.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: work) }
        let icon = work.appendingPathComponent("Overlay.icon"), out = work.appendingPathComponent("Maps")
        do { try IconFile.write(doc, to: icon) } catch { return fail("Couldn’t write the icon for the maps: \(error.localizedDescription)") }
        guard let exe = Bundle.main.executablePath else { return fail("Can’t find Vitro’s executable") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = ["cli", source.command, icon.path, "-o", out.path, "--raw", "--json"] + options
        p.qualityOfService = .utility
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return fail("Couldn’t start vitro \(source.command): \(error.localizedDescription)") }
        started(p)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationReason == .exit else { return fail("Stopped") }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return fail("vitro \(source.command) returned nothing") }
        guard json["ok"] as? Bool == true else { return fail((json["error"] as? String) ?? "vitro \(source.command) failed") }
        guard let canvas = json["canvas"] as? [Int], canvas.count == 2 else { return fail("vitro \(source.command) gave no canvas") }
        let w = canvas[0], h = canvas[1]
        var groups: [Group] = []
        for g in json["groups"] as? [[String: Any]] ?? [] {
            guard let file = g["raw"] as? String, let d = try? Data(contentsOf: out.appendingPathComponent(file)),
                  d.count == w * h * source.channels * 2 else { continue }
            let values = d.withUnsafeBytes { Array($0.bindMemory(to: Float16.self)) }
            groups.append(Group(index: g["index"] as? Int ?? -1, name: g["name"] as? String ?? "", values: values))
        }
        var under: FloatPixels?
        if let file = json["iconRaw"] as? String, let d = try? Data(contentsOf: out.appendingPathComponent(file)), d.count == w * h * 3 * 2 {
            var u = FloatPixels(w: w, h: h)
            d.withUnsafeBytes { b in
                let v = b.bindMemory(to: Float16.self)
                for i in 0..<(w * h) { u.p[i * 4] = Float(v[i * 3]); u.p[i * 4 + 1] = Float(v[i * 3 + 1]); u.p[i * 4 + 2] = Float(v[i * 3 + 2]); u.p[i * 4 + 3] = 1 }
            }
            under = u
        }
        return Result(doc: doc, w: w, h: h, groups: groups, groupsInFile: json["groupsInFile"] as? Int ?? 0,
                      note: groups.isEmpty ? source.none : nil, under: under)
    }

    /// The overlay for `view`: the group at `selected` (its index in the document) when it has maps, else every group.
    /// nil while it is drawn (`changed` follows) or when there is nothing to show.
    func image(_ view: GlassMapsView, selected: Int?) -> CGImage? {
        guard let r = result, !r.groups.isEmpty, view != .off else { return nil }
        // The file's groups are the document's when there are as many (Vitro's own effects can add some).
        let group = selected.flatMap { s in r.groupsInFile == r.doc.groups.count && r.groups.contains { $0.index == s } ? s : nil }
        let key = ImageKey(doc: r.doc, view: view, group: group)
        if let i = image, i.key == key { return i.image }
        guard drawing != key else { return image?.image }   // the previous one meanwhile
        drawing = key
        Self.queue.async { [weak self] in
            let im = Self.draw(r, view: view, group: group)
            DispatchQueue.main.async {
                guard let self, self.drawing == key else { return }
                self.drawing = nil
                self.image = (key, im)
                self.changed?()
            }
        }
        return image?.image
    }

    /// Height: contour lines every 0.05, the shape's edge (0.5) brighter and wider. Direction: the way into the shape
    /// as a hue, as strong as it is. Edge blur: its values as an orange veil.
    nonisolated private static func draw(_ r: Result, view: GlassMapsView, group: Int?) -> CGImage? {
        if view == .refraction {
            // Measured at 512 px; the grid is drawn at twice that, so its lines stay fine on the canvas.
            let w = r.w * 2, h = r.h * 2
            var px = [Float](repeating: 0, count: w * h * 4)
            let under = r.under ?? FloatPixels(w: r.w, h: r.h)   // (black without one: white lines)
            for g in r.groups where group == nil || g.index == group {
                let n = r.w * r.h
                var f = RefractionField.Field(w: r.w, h: r.h, dx: .init(repeating: 0, count: n), dy: .init(repeating: 0, count: n),
                                              t: .init(repeating: 0, count: n))
                for i in 0..<n { f.dx[i] = Float(g.values[i * 3]); f.dy[i] = Float(g.values[i * 3 + 1]); f.t[i] = Float(g.values[i * 3 + 2]) }
                RefractionField.drawGrid(f, into: &px, outW: w, outH: h, under: under)
            }
            return image(px, w: w, h: h)
        }
        let w = r.w, h = r.h
        var px = [Float](repeating: 0, count: w * h * 4)   // premultiplied RGBA
        func over(_ i: Int, _ c: (Float, Float, Float), _ a: Float) {
            guard a > 0.002 else { return }
            let o = i * 4, k = 1 - a
            px[o] = c.0 * a + px[o] * k; px[o + 1] = c.1 * a + px[o + 1] * k
            px[o + 2] = c.2 * a + px[o + 2] * k; px[o + 3] = a + px[o + 3] * k
        }
        for g in r.groups where group == nil || g.index == group {
            g.values.withUnsafeBufferPointer { v in
                func height(_ x: Int, _ y: Int) -> Float { Float(v[(min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)) * 4]) }
                for y in 0..<h {
                    for x in 0..<w {
                        let i = y * w + x
                        let hv = Float(v[i * 4])
                        guard hv > 0 else { continue }
                        switch view {
                        case .height:
                            // Outside the shape only down to 0.35, and not at the region's border, where the height
                            // drops to nothing in one pixel (every level would meet there: boxes around the shape).
                            guard hv >= 0.35 else { continue }
                            let l = height(x - 1, y), r = height(x + 1, y), u = height(x, y - 1), dn = height(x, y + 1)
                            guard l > 0, r > 0, u > 0, dn > 0 else { continue }
                            let gx = (r - l) / 2, gy = (dn - u) / 2
                            // The height is a distance field: it changes about 0.0024 a pixel at 1024 px (measured on
                            // Maps and Weather). Much flatter is a flat top (Maps' puck stays at 1), where a level it
                            // sits on would fill it; much steeper is the region's border, resampled for a watch
                            // canvas (the drop to nothing over a pixel or two): neither gets lines.
                            let slope = (gx * gx + gy * gy).squareRoot()
                            guard slope > 0.001, slope < 0.012 else { continue }
                            let step: Float = 0.05
                            let level = (hv / step).rounded() * step
                            let edge = abs(level - 0.5) < 0.01
                            let d = abs(hv - level) / slope                 // pixels from the line
                            let half: Float = edge ? 1.1 : 0.5              // half the line's width
                            let a = max(0, min(1, half + 0.5 - d)) * (edge ? 1 : hv >= 0.5 ? 0.8 : 0.4)
                            over(i, edge ? (1, 0.85, 0.1) : (0.2, 0.85, 1), a)
                        case .direction:
                            let dx = Float(v[i * 4 + 1]), dy = Float(v[i * 4 + 2])
                            let m = min(1, (dx * dx + dy * dy).squareRoot())
                            // Inside the shape and just outside its edge: the region around it points at the shape
                            // too, which drew boxes of colour.
                            // (From about 6 pixels outside the edge: further out the region's box cut it off.)
                            let near = max(0, min(1, (hv - 0.485) / 0.025))
                            guard m > 0.01, near > 0 else { continue }
                            over(i, hue(atan2(-dy, dx)), m * 0.75 * near)
                        case .edgeBlur:
                            // (Its faintest values fill the region's box: left out.)
                            over(i, (1, 0.5, 0.1), max(0, min(1, (Float(v[i * 4 + 3]) - 0.02) * 2.6)) * 0.85)
                        case .off, .refraction: break
                        }
                    }
                }
            }
        }
        return image(px, w: w, h: h)
    }

    nonisolated private static func image(_ px: [Float], w: Int, h: Int) -> CGImage? {
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h * 4) { bytes[i] = UInt8((max(0, min(1, px[i])) * 255).rounded()) }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: Rasterizer.sRGB,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// A fully saturated colour for an angle (radians): red right, yellow-green up, cyan left, violet down.
    nonisolated private static func hue(_ angle: Float) -> (Float, Float, Float) {
        var t = angle / (2 * .pi)
        if t < 0 { t += 1 }
        let s = t * 6, k = Int(s) % 6, f = s - Float(Int(s))
        switch k {
        case 0: return (1, f, 0)
        case 1: return (1 - f, 1, 0)
        case 2: return (0, 1, f)
        case 3: return (0, 1 - f, 1)
        case 4: return (f, 0, 1)
        default: return (1, 0, 1 - f)
        }
    }
}
