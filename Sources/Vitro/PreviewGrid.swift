import SwiftUI
import AppKit
import Combine
import CoreImage
import CoreVideo
import IOSurface
import Observation
import GlassRenderer

// The preview: in place of the canvas, one canvas that zooms and pans, holding a board per appearance, as a type
// specimen shows a face: one size large and every other size of the device under it at their true relative scale (see
// PreviewLayout). Each tile is rendered at its own pixels: a small icon is not the large one scaled down (rendered at
// 64 px, Maps came out 11 grey levels off its 1024 px render scaled to 64, 19 at 32 px, with rims and highlights
// relatively thicker), and in the large place it is magnified, its pixels squares. Whatever changes what the boards
// show, tiles glide to where they now lie (a size picked swaps places with the large one).
//
// The user's backdrop stays fixed to the window, as the desktop stays behind icons; tiles move over it. Clear and
// Tinted tiles are the system's own layers (GRLiveTile): the window server draws their glass over what is behind
// them, handed to each tile as it moves. Default and Dark tiles are renders. Dark boards sit on a dimmed part of the
// backdrop (a dynamic wallpaper's dark frame), as a dark appearance is seen.

/// The devices of Icon Composer's preview strip and their point sizes, largest first (IconComposerFoundation's tables,
/// read from the binary, with the scales each is drawn at).
enum PreviewDevice: String, CaseIterable, Identifiable {
    case iPhone, iPad, mac, watch
    var id: String { rawValue }
    var title: String {
        switch self {
        case .iPhone: "iPhone"
        case .iPad: "iPad"
        case .mac: "Mac"
        case .watch: "Apple Watch"
        }
    }
    var sizes: [Double] {
        switch self {
        case .iPhone: [64, 60, 40, 38, 29, 20]
        case .iPad: [83.5, 76, 68]
        case .mac: [512, 256, 128, 32, 16]
        case .watch: [129, 117, 108, 98, 86, 54, 51, 50, 46, 44, 43.5, 40, 33, 32, 30, 29, 27.5, 24, 22]
        }
    }
    /// The scales Icon Composer draws these sizes at, largest first.
    var scales: [Int] {
        switch self {
        case .iPhone: [3, 2]
        case .iPad, .watch: [2]
        case .mac: [2, 1]
        }
    }
    static func devices(for platform: Platform) -> [PreviewDevice] {
        switch platform {
        case .square: [.mac, .iPhone, .iPad]
        case .iOS: [.iPhone, .iPad]
        case .macOS: [.mac]
        case .watch: [.watch]
        }
    }
}

/// What the preview shows (kept between launches, but the size in the large place), and the zoom it is at.
final class PreviewSettings: ObservableObject {
    /// Off (the default): one board, the canvas's appearance (the appearance switcher changes it). On: a board for
    /// each of `appearances`.
    @Published var compare = UserDefaults.standard.bool(forKey: "previewCompare") {
        didSet { UserDefaults.standard.set(compare, forKey: "previewCompare") }
    }
    /// The appearances compared, a board each.
    @Published var appearances: Set<Appearance> = PreviewSettings.savedAppearances {
        didSet { UserDefaults.standard.set(appearances.map(\.rawValue).sorted(), forKey: "previewBoards") }
    }
    /// The device whose sizes the boards show: iPhone, iPad or Mac (a watch icon's are always Apple Watch's).
    @Published var device: PreviewDevice = UserDefaults.standard.string(forKey: "previewDevice").flatMap(PreviewDevice.init(rawValue:)) ?? .mac {
        didSet { UserDefaults.standard.set(device.rawValue, forKey: "previewDevice") }
    }
    /// The scale every tile is drawn at (the device's largest when it has no such scale).
    @Published var scale: Int = UserDefaults.standard.object(forKey: "previewScale") as? Int ?? 2 {
        didSet { UserDefaults.standard.set(scale, forKey: "previewScale") }
    }
    /// The size in the boards' large place; nil: the device's largest. The preview opens on the largest.
    @Published var hero: Double?
    /// A material behind each board (light, or dark for a dark appearance); off, the boards are bare over the
    /// backdrop, their labels on glass.
    @Published var cards = UserDefaults.standard.bool(forKey: "previewCards") {
        didSet { UserDefaults.standard.set(cards, forKey: "previewCards") }
    }
    let zoomReadout = PreviewZoomReadout()
    /// Set by the canvas while it is up.
    var command: ((PreviewCommand) -> Void)?

    private static var savedAppearances: Set<Appearance> {
        let raw = UserDefaults.standard.stringArray(forKey: "previewBoards") ?? Appearance.allCases.map(\.rawValue)
        let set = Set(raw.compactMap(Appearance.init(rawValue:)))
        return set.isEmpty ? Set(Appearance.allCases) : set
    }

    /// The device, scale and large size the boards show for an icon of `platform`.
    func shown(for platform: Platform) -> (device: PreviewDevice, scale: Int, hero: Double) {
        let devices = PreviewDevice.devices(for: platform)
        let d: PreviewDevice = devices.contains(device) ? device : devices[0]
        let s = d.scales.contains(scale) ? scale : d.scales[0]
        let h = hero.flatMap { d.sizes.contains($0) ? $0 : nil } ?? d.sizes[0]
        return (d, s, h)
    }
}

enum PreviewCommand { case zoomIn, zoomOut, fit, actualSize, zoomTo(Double), focus(PreviewDevice) }

struct PreviewTileKey: Hashable {
    let appearance: Appearance
    let device: PreviewDevice
    let points: Double
    let scale: Int
    var shadow = false   // drawn with the desktop's drop shadow (the renderer can; the preview no longer asks)
    var ghost = false    // the size in the large place, dimmed in its own slot of the waterfall (always a render)
    var drawn = 0.0      // the pixels it is rendered at, when not its own (a ghost: its slot's)
    var pixels: Double { drawn > 0 ? drawn : (points * Double(scale)).rounded() }
}

/// Where everything lies on the preview canvas, in points at zoom 1: a board per appearance. Over each, a header
/// line (the appearance, and the size in the large place); under it that size large (rendered at its own pixels and
/// magnified, so a small size shows its pixels); under that every size of the device at their true relative scale,
/// largest first (a waterfall), each in a cell of one width over its label, the line exactly as wide as the large icon.
/// The size in the large place keeps its slot in the waterfall, dimmed: picking another only swaps two icons.
/// The boards fill the view's width, a row of up to as many as fit (no board taller than the view).
struct PreviewLayout {
    struct Tile {
        let key: PreviewTileKey
        let rect: CGRect      // the icon's artwork
        let row: Int, column: Int, block: Int   // row 0: the large place, 1: the waterfall (column: its slot); block: the board
    }
    /// A size's place in the waterfall.
    struct Slot {
        let points: Double
        let icon: CGRect      // its icon, at its true relative size
        let column: CGRect    // all it takes, icon and label (where a click picks it)
        let label: CGPoint    // the top middle of its label
        let block: Int
        let hero: Bool        // the size in the large place: dimmed
    }
    struct Board {
        let appearance: Appearance
        let rect: CGRect
        let place: CGRect     // the large icon
        let header: CGFloat   // the header line's middle
    }

    /// The drop shadow's relative inset (`GRScene.shadowInset`): the renderer shrinks the icon to 1 − 2 × inset of
    /// the canvas (measured, --shadowcheck: exactly) and the shadow reaches about 5 % of the icon past it.
    static let shadowInset = 0.06

    private(set) var tiles: [Tile] = []
    private(set) var slots: [Slot] = []
    private(set) var boards: [Board] = []
    private(set) var blocks: [PreviewDevice: CGRect] = [:]
    private(set) var bounds = CGRect.zero
    let anchor: PreviewTileKey   // the canvas's appearance (or the first board's) in the large place: where the canvas's icon goes
    let device: PreviewDevice
    let scale: Int
    let hero: Double
    let area: CGSize             // the view's room it was laid out for
    let label: Double            // a waterfall label's width (all one width)

    static let pad = 16.0, header = 28.0, headerGap = 12.0, fallGap = 20.0, gap = 22.0, minBoard = 240.0
    static var top: Double { pad + header + headerGap }   // the large icon's top, in its board
    static let labelHeight = 18.0, labelGap = 6.0, lineGap = 12.0, columnGap = 8.0
    static let labelFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)

    init(platform: Platform, current: Appearance, settings: PreviewSettings, area: CGSize) {
        let (device, scale, hero) = settings.shown(for: platform)
        self.device = device
        self.scale = scale
        self.hero = hero
        self.area = area
        let chosen = settings.compare ? Appearance.allCases.filter { settings.appearances.contains($0) } : []
        let appearances = chosen.isEmpty ? [current] : chosen
        func key(_ a: Appearance, _ points: Double) -> PreviewTileKey {
            PreviewTileKey(appearance: a, device: device, points: points, scale: scale)
        }
        anchor = key(appearances.contains(current) ? current : appearances[0], hero)
        let label = Self.labelWidth(device)
        self.label = label

        // The board's width: the view's in as many columns as boards of at least `minBoard` fit, and no board taller
        // than the view (one alone, wide and short, would otherwise run past its bottom).
        let w = area.width > 1 ? Double(area.width) : 1000, h = area.height > 1 ? Double(area.height) : 800
        let columns = max(1, min(appearances.count, Int((w + Self.gap) / (Self.minBoard + Self.gap))))
        var b = (w - Self.gap * Double(columns - 1)) / Double(columns)
        for _ in 0..<2 { b = min(b, max(Self.minBoard, b - (Self.height(b, device: device, label: label) - h))) }
        b = max(160, b)
        let boardHeight = Self.height(b, device: device, label: label)
        let s = b - 2 * Self.pad   // the large icon, square
        let fall = Self.fall(device.sizes, width: s, label: label)

        for (i, a) in appearances.enumerated() {
            let o = CGPoint(x: Double(i % columns) * (b + Self.gap), y: Double(i / columns) * (boardHeight + Self.gap))
            let place = CGRect(x: o.x + Self.pad, y: o.y + Self.top, width: s, height: s)
            tiles.append(Tile(key: key(a, hero), rect: place, row: 0, column: 0, block: i))
            for f in fall.slots {
                let at = CGPoint(x: place.minX + f.column.minX, y: place.maxY + Self.fallGap + f.column.minY)
                let icon = f.icon.offsetBy(dx: at.x - f.column.minX, dy: at.y - f.column.minY)
                let column = CGRect(origin: at, size: f.column.size)
                let p = f.points
                slots.append(Slot(points: p, icon: icon, column: column, label: CGPoint(x: column.midX, y: column.maxY - Self.labelHeight),
                                  block: i, hero: p == hero))
                var k = key(a, p)
                if p == hero { k.ghost = true; k.drawn = (icon.width * Double(scale)).rounded() }
                tiles.append(Tile(key: k, rect: icon, row: 1, column: slots.count - 1, block: i))
            }
            boards.append(Board(appearance: a, rect: CGRect(x: o.x, y: o.y, width: b, height: boardHeight), place: place,
                                header: o.y + Self.pad + Self.header / 2))
        }
        bounds = boards.reduce(CGRect.null) { $0.union($1.rect) }
        blocks = [device: bounds]
    }

    /// A waterfall label's width: the widest of the device's, and some room.
    static func labelWidth(_ device: PreviewDevice) -> Double {
        let widest = device.sizes.map { (points($0, unit: false) as NSString).size(withAttributes: [.font: labelFont]).width }.max() ?? 20
        return max(30, ceil(widest) + 14)
    }

    /// The waterfall, `width` wide, relative to its top left. On one line where the labels let it: each icon its real
    /// size (a point a point, at 100 %) up to an even share of the line, its column as wide as it or its label,
    /// whichever is wider, the columns spaced by one gap across the line (2026-12-01: in cells of one width, the
    /// small icons stood further and further apart: iPhone's gaps ran 9, 19, 30, 36, 45 pt). Else in a grid of one
    /// cell width (Apple Watch's 19: as many to a line as fit, the last line left short, lined up in columns). Standing
    /// on its line's foot.
    static func fall(_ sizes: [Double], width: Double, label: Double) -> (slots: [(points: Double, icon: CGRect, column: CGRect)], height: Double) {
        guard !sizes.isEmpty else { return ([], 0) }
        let fits = Double(sizes.count) * label + Double(sizes.count - 1) * columnGap <= width + 0.01
        let n = fits ? sizes.count : max(1, Int((width + columnGap) / (label + columnGap)))
        let cell = (width - columnGap * Double(n - 1)) / Double(n)
        var out: [(points: Double, icon: CGRect, column: CGRect)] = []
        if fits, sizes.count > 1 {
            let d = sizes.map { min($0, cell) }, w = d.map { max($0, label) }
            let gap = (width - w.reduce(0, +)) / Double(sizes.count - 1), tallest = d.max() ?? 0
            var x = 0.0
            for (i, p) in sizes.enumerated() {
                // (Its column reaches half the gap either side: where a click picks it.)
                out.append((p, CGRect(x: x + (w[i] - d[i]) / 2, y: tallest - d[i], width: d[i], height: d[i]),
                            CGRect(x: x - gap / 2, y: 0, width: w[i] + gap, height: tallest + labelGap + labelHeight)))
                x += w[i] + gap
            }
            return (out, tallest + labelGap + labelHeight)
        }
        var y = 0.0
        for start in stride(from: 0, to: sizes.count, by: n) {
            if start > 0 { y += lineGap }
            let line = Array(sizes[start..<min(sizes.count, start + n)])
            let tallest = line.map { min($0, cell) }.max() ?? 0
            for (c, p) in line.enumerated() {
                let x = Double(c) * (cell + columnGap), d = min(p, cell)
                out.append((p, CGRect(x: x + (cell - d) / 2, y: y + tallest - d, width: d, height: d),
                            CGRect(x: x, y: y, width: cell, height: tallest + labelGap + labelHeight)))
            }
            y += tallest + labelGap + labelHeight
        }
        return (out, y)
    }

    private static func height(_ b: Double, device: PreviewDevice, label: Double) -> Double {
        let s = b - 2 * pad
        return top + s + fallGap + fall(device.sizes, width: s, label: label).height + pad
    }

    static func points(_ s: Double, unit: Bool = true) -> String {
        (s == s.rounded() ? "\(Int(s))" : String(format: "%.1f", s)) + (unit ? " pt" : "")
    }
}

/// The preview's zoom for the toolbar's zoom menu (its title alone observes it): the whole percent, and whether the
/// camera is where Fit puts it. Published only when either changes (every scroll event republished the camera's zoom
/// and the whole window laid itself out again).
final class PreviewZoomReadout: ObservableObject {
    @Published private(set) var percent = 100
    @Published private(set) var fitted = true

    func update(_ zoom: CGFloat) {
        let next = Int((zoom * 100).rounded())
        if next != percent { percent = next }
    }

    func update(fitted now: Bool) {
        if now != fitted { fitted = now }
    }
}

/// What a tile shows: a render (with an IOSurface ready for Core Animation, reaching `pad` points past the artwork on
/// each side, for a shadow), or the system's live layers (reaching `pad` past it: a watch icon's larger canvas).
enum PreviewTileContent {
    case image(CGImage, surface: IOSurface?, pad: Double)
    case live(GRLiveTile, pad: Double)
}

/// A magnified render's pixel-square surface (or fallback bitmap) of `n × n` screen pixels per rendered pixel.
struct PreviewSquares {
    let contents: AnyObject
    let n: Int
}

/// Double-buffered 'RGhA' IOSurfaces for magnified pixel-square tiles: writing the next frame never touches the surface
/// currently on screen and never hands Core Animation a 64-bit float CGImage to convert on the main thread.
final class BlockSurfacePool {
    private var slots: [(w: Int, h: Int, space: CFString?, surface: IOSurface)?] = [nil, nil]
    private var next = 0

    func make(_ image: CGImage, _ n: Int) -> IOSurface? {
        guard n >= 2, image.bitsPerComponent == 16, image.bitsPerPixel == 64,
              image.bitmapInfo.contains(.floatComponents), image.alphaInfo == .premultipliedLast,
              let data = image.dataProvider?.data, let space = image.colorSpace else { return nil }
        let w = image.width, h = image.height, outW = w * n, outH = h * n
        guard w > 0, h > 0, CFDataGetLength(data) >= image.bytesPerRow * (h - 1) + w * 8 else { return nil }
        let i = next
        next = 1 - next
        let name = space.name
        let surface: IOSurface
        // A quick reversal can catch the compositor still reading the older slot.
        if let hit = slots[i], hit.w == outW, hit.h == outH, !IOSurfaceIsInUse(hit.surface) {
            surface = hit.surface
            if hit.space != name {
                if let list = space.copyPropertyList() { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, list) }
                slots[i] = (outW, outH, name, surface)
            }
        } else {
            guard let made = IOSurface(properties: [.width: outW, .height: outH, .bytesPerElement: 8,
                                                    .pixelFormat: kCVPixelFormatType_64RGBAHalf]) else { return nil }
            if let list = space.copyPropertyList() { IOSurfaceSetValue(made, kIOSurfaceColorSpace, list) }
            slots[i] = (outW, outH, name, made)
            surface = made
        }
        PreviewCanvasNSView.fillBlocks(image, data: data, n: n, into: surface)
        return surface
    }
}

/// Renders tiles in the background, newest request only: one engine per pixel size (it keeps that size's bitmaps), up
/// to four sizes at once, the largest first.
final class PreviewTileRenderer {
    private let queue = DispatchQueue(label: "glass.preview", qos: .userInitiated)
    private let lock = NSLock()
    private var generation = 0                                  // guarded by lock
    private var engines: [String: RenderEngine] = [:]           // queue only (each used by one job of a pass)
    private var renderPools: [PreviewTileKey: BlockSurfacePool] = [:]   // guarded by lock
    /// Live tiles made before, for the document they show (guarded by lock). The same tile comes back when the preview
    /// is shown again: each new one the system finalises stays in memory for good (about 45 MB a visit, measured).
    private var liveTiles: [PreviewTileKey: (doc: SceneDocument, tile: GRLiveTile, pad: Double)] = [:]
    /// Latest light per live tile, oldest request first (guarded by lock).
    private var wantedLights: [(tile: GRLiveTile, angle: Double, intensity: Double)] = []
    /// One finalized large icon each for Default and Dark, guarded by lock. A nil icon means
    /// this document needs multiple passes. Only one job per appearance uses it in a pass.
    private var lightIcons: [Appearance: (key: PreviewTileKey, doc: SceneDocument, icon: GRLightIcon?)] = [:]
    /// Renders made before, for the document they show (and, for Clear/Tinted on a solid backdrop, that backdrop's
    /// colour), guarded by lock: shown again at once with their IOSurface.
    private var images: [PreviewTileKey: (doc: SceneDocument, image: CGImage, surface: IOSurface?, pad: Double, solid: CGColor?)] = [:]
    /// The canvas's backdrop as last drawn for the preview (main thread): kept too, as the live tiles were handed
    /// pieces of it.
    var shownBackdrop: (key: String, pad: CGFloat, light: CGImage?, dark: CGImage?, materials: (light: CGImage?, dark: CGImage?))?

    func cancel() {
        lock.lock(); generation += 1; lock.unlock()
    }

    private func squares(for key: PreviewTileKey, content: PreviewTileContent, n: Int?, pool: BlockSurfacePool? = nil) -> PreviewSquares? {
        guard case .image(let image, _, _) = content, let n, n >= 2 else { return nil }
        let usedPool: BlockSurfacePool
        if let pool {
            usedPool = pool
        } else {
            lock.lock()
            if let hit = renderPools[key] { usedPool = hit } else { let p = BlockSurfacePool(); renderPools[key] = p; usedPool = p }
            lock.unlock()
        }
        return PreviewCanvasNSView.makeSquares(image, n, pool: usedPool)
    }

    /// Calls `done` on the main thread for each tile. A Clear or Tinted tile that cannot be the system's live layers
    /// is rendered over `backdrops[key]`, what is behind it now.
    func render(_ doc: SceneDocument, tiles: [PreviewTileKey], first: PreviewTileKey, backdrops: [PreviewTileKey: IconBackdrop],
                entering: Bool, movingBackdrop: Bool, stills: Set<PreviewTileKey> = [], blocks: [PreviewTileKey: Int] = [:],
                finished: ((Bool) -> Void)? = nil,
                done: @escaping (PreviewTileKey, PreviewTileContent, PreviewSquares?) -> Void) {
        lock.lock(); generation += 1; let mine = generation; lock.unlock()
        let asked = CFAbsoluteTimeGetCurrent()
        queue.async { [self] in
            defer {
                // (On the main thread after every tile's `done`: whether the pass ran to its end, not overtaken.)
                if let finished {
                    let whole = { lock.lock(); defer { lock.unlock() }; return generation == mine }()
                    DispatchQueue.main.async { finished(whole) }
                }
                if LaunchEnvironment.values["VITRO_PREVIEWLOG"] != nil {
                    print(String(format: "preview tiles: %d in %.0f ms", tiles.count, (CFAbsoluteTimeGetCurrent() - asked) * 1000))
                    fflush(stdout)
                }
            }
            func current() -> Bool { lock.lock(); defer { lock.unlock() }; return generation == mine }
            guard current() else { return }
            // A job a column of sizes, its tiles one after another on one engine; the large icons (the first's size)
            // each on their own, together: one job, they drew in turn (Default and Dark about 35 ms each at 1024 px), and
            // while the light was dragged they followed it 13 times a second.
            func large(_ k: PreviewTileKey) -> Bool { k.device == first.device && k.pixels == first.pixels }
            func column(_ k: PreviewTileKey) -> String {
                large(k) ? "\(k.device.rawValue) \(Int(k.pixels)) \(k.appearance.rawValue)"
                    : "\(k.device.rawValue) \(Int(k.pixels))"
            }
            var byColumn: [String: [PreviewTileKey]] = [:]
            for t in tiles { byColumn[column(t), default: []].append(t) }
            let jobs = byColumn.sorted { a, b in
                if a.value.contains(first) != b.value.contains(first) { return a.value.contains(first) }
                return a.value[0].pixels > b.value[0].pixels
            }.map { name, keys -> (RenderEngine, [PreviewTileKey]) in
                if engines[name] == nil { engines[name] = RenderEngine() }
                return (engines[name]!, keys.sorted { ($0 == first ? 0 : $0.appearance == first.appearance ? 1 : 2) < ($1 == first ? 0 : $1.appearance == first.appearance ? 1 : 2) })
            }
            guard !jobs.isEmpty else { return }
            // Leave headroom for the first SwiftUI layout and the canvas-to-grid flight.
            let workers = min(jobs.count, entering ? 2 : 4)
            let jobLock = NSLock()
            var nextJob = 0
            DispatchQueue.concurrentPerform(iterations: workers) { _ in
                while current() {
                    jobLock.lock()
                    let j = nextJob
                    if j < jobs.count { nextJob += 1 }
                    jobLock.unlock()
                    guard j < jobs.count else { break }
                    let (engine, keys) = jobs[j]
                    for key in keys {
                        guard current() else { return }
                        let built: (PreviewTileContent, PreviewSquares?)? = autoreleasepool {
                            let still = stills.contains(key)
                            let c: PreviewTileContent?
                            if still, !key.ghost, key.appearance.isMono, movingBackdrop {
                                // Live cache keys include layer bitmap identities. Draw the first
                                // frame on the same engine as subsequent pans, off the main thread.
                                c = followQueue.sync {
                                    followScenes[key] = nil
                                    return tile(doc, key: key, engine: followEngine(for: key), backdrop: backdrops[key], still: true)
                                }
                            } else {
                                c = tile(doc, key: key, engine: engine, backdrop: backdrops[key], still: still,
                                         hero: large(key) && !key.ghost)
                            }
                            guard let c else { return nil }
                            return (c, squares(for: key, content: c, n: blocks[key]))
                        }
                        if let (content, sq) = built { DispatchQueue.main.async { if current() { done(key, content, sq) } } }
                    }
                }
            }
        }
    }

    private let followQueue = DispatchQueue(label: "glass.preview.follow", qos: .userInteractive)
    private var followEngines: [PreviewTileKey: RenderEngine] = [:]   // followQueue only
    private var followPools: [PreviewTileKey: BlockSurfacePool] = [:] // followQueue only
    // Only the current preview revision, at most one hero per Mono appearance.
    private var sceneRevision: UUID?
    private var followScenes: [PreviewTileKey: GRScene] = [:]       // followQueue only
    private var followBusy = false                                    // main thread
    private var followNext: (() -> Void)?                             // main thread
    private var followSequence: UInt64 = 0                            // main thread
    private var deliveredSequence: UInt64 = 0                         // main thread

    private func followEngine(for key: PreviewTileKey) -> RenderEngine {
        if let engine = followEngines[key] { return engine }
        let engine = RenderEngine()
        followEngines[key] = engine
        return engine
    }

    /// One coalesced pass in flight, rendering all visible Clear/Tinted stills together in a single Core Animation flush
    /// and Metal fence (`GRRenderer.render(_:)`), with pixel-square IOSurfaces built off the main thread.
    func follow(_ doc: SceneDocument, revision: UUID, tiles: [PreviewTileKey], backdrops: [PreviewTileKey: IconBackdrop], blocks: [PreviewTileKey: Int] = [:],
                done: @escaping ([(PreviewTileKey, PreviewTileContent, PreviewSquares?)]) -> Void) {
        guard !followBusy else {
            followNext = { [weak self] in self?.follow(doc, revision: revision, tiles: tiles, backdrops: backdrops, blocks: blocks, done: done) }
            return
        }
        followNext = nil
        followBusy = true
        followSequence += 1
        let sequence = followSequence
        let asked = CFAbsoluteTimeGetCurrent()
        followQueue.async { [self] in
            if sceneRevision != revision {
                followScenes.removeAll(keepingCapacity: true)
                sceneRevision = revision
            }
            defer {
                if LaunchEnvironment.values["VITRO_PREVIEWLOG"] != nil {
                    print(String(format: "preview follow: %d in %.1f ms", tiles.count, (CFAbsoluteTimeGetCurrent() - asked) * 1000)); fflush(stdout)
                }
            }
            let built: [(PreviewTileKey, PreviewTileContent, PreviewSquares?)] = autoreleasepool {
                var results = [(PreviewTileKey, PreviewTileContent, PreviewSquares?)?](repeating: nil, count: tiles.count)
                var batchScenes: [GRScene] = []
                var batchIndices: [Int] = []
                var batchPads: [Double] = []
                var plates: [(RenderEngine, GRScene, IconBackdrop)] = []
                for (i, key) in tiles.enumerated() {
                    let engine = followEngine(for: key)
                    let pool: BlockSurfacePool
                    if let hit = followPools[key] { pool = hit } else { let p = BlockSurfacePool(); followPools[key] = p; pool = p }
                    let backdrop = backdrops[key]
                    if let scene = followScenes[key], let backdrop {
                        plates.append((engine, scene, backdrop))
                        batchScenes.append(scene)
                        batchIndices.append(i)
                        batchPads.append(0)
                        continue
                    }
                    var d = doc
                    d.appearance = key.appearance
                    d.showCurrent()
                    if let b = backdrop, b.picture == nil, b.checker == nil {
                        lock.lock(); let known = images[key]; lock.unlock()
                        if let known, known.doc == d, known.solid == b.color {
                            let c = PreviewTileContent.image(known.image, surface: known.surface, pad: known.pad)
                            results[i] = (key, c, squares(for: key, content: c, n: blocks[key], pool: pool))
                            continue
                        }
                    }
                    let grow = key.shadow ? 1 / (1 - 2 * PreviewLayout.shadowInset) : 1
                    engine.shadowInset = key.shadow ? PreviewLayout.shadowInset : 0
                    engine.iconBackdrop = key.appearance.isMono ? backdrop : nil
                    let scale = key.pixels * grow / d.previewCanvas.width
                    let pad = key.shadow ? key.points * (grow - 1) / 2 : 0
                    if let scene = engine.capturedScene(d, scale: scale) {
                        if scene.backdrop != nil, !key.shadow, d.background.kind != .video { followScenes[key] = scene }
                        batchScenes.append(scene)
                        batchIndices.append(i)
                        batchPads.append(pad)
                    } else if let c = tile(doc, key: key, engine: engine, backdrop: backdrop, still: true) {
                        results[i] = (key, c, squares(for: key, content: c, n: blocks[key], pool: pool))
                    }
                }
                if !batchScenes.isEmpty {
                    // There is one engine and scene per visible key. Prepare their
                    // independent crops in parallel, then submit one ordered batch.
                    let updates = plates
                    let width = doc.previewCanvas.width
                    DispatchQueue.concurrentPerform(iterations: updates.count) { i in
                        let (engine, scene, backdrop) = updates[i]
                        engine.updateBackdrop(backdrop, on: scene, canvasWidth: width)
                    }
                    let rendered = GRRenderer.render(batchScenes)
                    for (j, idx) in batchIndices.enumerated() where j < rendered.count {
                        let raw = rendered[j] as AnyObject
                        guard !(raw is NSNull) else { continue }
                        let image = raw as! CGImage
                        let key = tiles[idx], pad = batchPads[j]
                        // Magnified tiles present the block surface directly. Keep the
                        // source pixels for zooming back out, without copying them twice.
                        let sq = blocks[key].flatMap { PreviewCanvasNSView.makeSquares(image, $0, pool: followPools[key]!) }
                        let surface = sq == nil ? RenderEngine.surface(image) : nil
                        results[idx] = (key, .image(image, surface: surface, pad: pad), sq)
                    }
                }
                return results.compactMap { $0 }
            }
            DispatchQueue.main.async { [self] in
                if sequence > deliveredSequence {
                    deliveredSequence = sequence
                    done(built)
                }
                followBusy = false
                let next = followNext
                followNext = nil
                next?()
            }
        }
    }

    /// `still`: a Clear or Tinted tile rendered over its backdrop even where it could be the system's live layers (a
    /// small size in the large place: the system draws its live layers again at the size they show, smooth, where a
    /// render magnified shows its pixels as the other appearances' do).
    private func tile(_ doc: SceneDocument, key: PreviewTileKey, engine: RenderEngine, backdrop: IconBackdrop?,
                      still: Bool = false, hero: Bool = false) -> PreviewTileContent? {
        var d = doc
        d.appearance = key.appearance
        d.showCurrent()
        let px = key.pixels
        if key.appearance.isMono, !still, !key.ghost {
            lock.lock(); let known = liveTiles[key]; lock.unlock()
            if let known, known.doc == d { return .live(known.tile, pad: known.pad) }
            // Only the light changed (the light dragged): the same tile turned in place, drawn as one made at that
            // light (--livelightcheck), with no new finalized icon (each stays in memory) for every step of the drag.
            if let known, Self.differsInLightOnly(known.doc, d) {
                let tile = known.tile, angle = d.lightAngle, intensity = d.lightIntensity
                lock.lock()
                liveTiles[key] = (d, tile, known.pad)
                // A newer angle shouldn't send a waiting tile to the back of the queue.
                if let i = wantedLights.firstIndex(where: { $0.tile === tile }) {
                    wantedLights[i] = (tile, angle, intensity)
                } else {
                    wantedLights.append((tile, angle, intensity))
                }
                lock.unlock()
                return .live(tile, pad: known.pad)
            }
            if let live = engine.liveTile(d, points: key.points, scale: Double(key.scale)) {
                Self.nearest(live.tile.layer)
                lock.lock(); liveTiles[key] = (d, live.tile, live.inset); lock.unlock()
                return .live(live.tile, pad: live.inset)
            }
        }
        let solidColor = key.appearance.isMono ? backdrop.flatMap { $0.picture == nil && $0.checker == nil ? $0.color : nil } : nil
        if !key.appearance.isMono {
            lock.lock()
            let known = images[key]
            var baseHit: (doc: SceneDocument, image: CGImage, surface: IOSurface?, pad: Double, solid: CGColor?)?
            if known == nil || known?.doc != d, key.ghost {
                var base = key; base.ghost = false; base.drawn = 0
                baseHit = images[base]
            }
            lock.unlock()
            if let known, known.doc == d { return .image(known.image, surface: known.surface, pad: known.pad) }
            if let baseHit, baseHit.doc == d { return .image(baseHit.image, surface: baseHit.surface, pad: baseHit.pad) }
        } else if let solidColor {
            lock.lock(); let known = images[key]; lock.unlock()
            if let known, known.doc == d, known.solid == solidColor { return .image(known.image, surface: known.surface, pad: known.pad) }
        }
        // A render at the tile's own pixels, as ictool's export. With the shadow, on a canvas grown so the icon stays `px` wide.
        let grow = key.shadow ? 1 / (1 - 2 * PreviewLayout.shadowInset) : 1
        engine.shadowInset = key.shadow ? PreviewLayout.shadowInset : 0
        engine.iconBackdrop = key.appearance.isMono ? backdrop : nil
        // The whole canvas at `px`: a watch icon's is 1088 pt, the whole circle (as ictool exports a watch size: its
        // 1024 px is that canvas scaled down; cut to the 1024 pt artwork, the circle lost its sides).
        let scale = px * grow / d.previewCanvas.width
        var turned: CGImage?
        if hero, !key.appearance.isMono {
            // Changing the light only changes the render configuration. Reuse the finalized
            // artwork until the tile size or anything else in the document changes.
            lock.lock(); let known = lightIcons[key.appearance]; lock.unlock()
            let icon: GRLightIcon?
            if let known, known.key == key, known.doc == d || Self.differsInLightOnly(known.doc, d) {
                icon = known.icon
            } else {
                icon = engine.capturedScene(d, scale: scale).flatMap { GRLightIcon(scene: $0) }
                lock.lock(); lightIcons[key.appearance] = (key, d, icon); lock.unlock()
            }
            turned = icon?.render(angle: d.lightAngle, intensity: d.lightIntensity)
        }
        guard let drawn = turned ?? engine.render(d, scale: scale, cached: true).image else { return nil }
        // A Default or Dark icon as the canvas shows it: with a Clear or Tinted one beside it (or fading into it), its
        // highlights were lighter than white here, and lit up as that came.
        let shown = key.appearance.isMono ? drawn : RenderEngine.cutAtWhite(drawn)
        let surface = RenderEngine.surface(shown)
        let pad = key.shadow ? key.points * (grow - 1) / 2 : 0
        if !key.appearance.isMono {
            lock.lock(); images[key] = (d, shown, surface, pad, nil); lock.unlock()
        } else if let solidColor {
            lock.lock(); images[key] = (d, shown, surface, pad, solidColor); lock.unlock()
        }
        return .image(shown, surface: surface, pad: pad)
    }

    /// Puts the `count` oldest lights asked of live tiles on (main thread); whether more are waiting.
    func applyLight(_ count: Int) -> Bool {
        lock.lock()
        let next = wantedLights.prefix(count)
        wantedLights.removeFirst(next.count)
        let more = !wantedLights.isEmpty
        lock.unlock()
        guard !next.isEmpty else { return false }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for n in next {
            n.tile.setLightAngle(n.angle, intensity: n.intensity)
            if LaunchEnvironment.values["VITRO_PREVIEWLOG"] != nil {
                print("preview light applied: \(ObjectIdentifier(n.tile)) \(n.angle)")
            }
        }
        CATransaction.commit()
        return more
    }

    static func differsInLightOnly(_ a: SceneDocument, _ b: SceneDocument) -> Bool {
        guard a.lightAngle != b.lightAngle || a.lightIntensity != b.lightIntensity else { return false }
        var c = a
        c.lightAngle = b.lightAngle
        c.lightIntensity = b.lightIntensity
        return c == b
    }

    /// Pixels shown as squares once magnified, as Icon Composer previews a size.
    static func nearest(_ layer: CALayer) {
        layer.magnificationFilter = .nearest
        if let mask = layer.mask { nearest(mask) }   // (the icon's shape, at its pixels: its edge square too)
        for sub in layer.sublayers ?? [] { nearest(sub) }
    }
}

private func ease(_ t: Double) -> Double { t <= 0 ? 0 : t >= 1 ? 1 : t * t * (3 - 2 * t) }

/// The preview canvas (AppKit, Core Animation): zooms and pans, every layer placed in the view's own points each time
/// anything moves, so the live tiles can be handed what is behind them.
final class PreviewCanvasNSView: NSView {
    private weak var store: Store?
    private let settings: PreviewSettings
    private var plan: PreviewLayout
    private var renderer: PreviewTileRenderer { store?.previewRenderer ?? PreviewTileRenderer() }
    private var observers: Set<AnyCancellable> = []

    // Camera: a world point p is shown at origin + p × zoom.
    private var zoom: CGFloat = 1
    private var origin = CGPoint.zero
    private static let zoomRange: ClosedRange<CGFloat> = 0.04...24

    // Layers, bottom to top, in `stage`; the labels' views over it, in `overlay`.
    private let stage = PassThroughView()
    private let overlay = LabelsView()
    private let backLayer = CALayer()      // the backdrop as the window shows it
    private let lightMaterial = CALayer()  // a material over it (Background on), seen through the light boards' cards
    private let darkMaterial = CALayer()   // and the dark one, through the dark boards'
    private let lightMask = CALayer()
    private let darkMask = CALayer()
    private let cardHost = CALayer()       // the cards' hairlines and the waterfalls' empty slots, over the backdrop
    private let tileHost = CALayer()
    private let pictureLayer = CALayer()   // the canvas's picture over the canvas's tile while it flies

    private struct Placed {
        var layer: CALayer
        var live: GRLiveTile?
        var pad: Double = 0                // points past the artwork on each side, at zoom 1
        var ready = false
        var fallback = false               // Clear or Tinted drawn as a render (over what was behind it then)
        var movingThumbnail = false       // redraw the full glass plate on the first idle tick
        var shownRect = CGRect.null        // where it was last placed, view points
        var backdropToken = ""             // uniform backdrop key last handed to a live tile
        var points = 0.0                   // the size its layer is drawn for (another tile's, taken over: see `adopt`)
        var stale = false                  // showing the tile it took over, until its own comes (then crossfading)
        var fade: Fade?                    // its own just came, over the old
        var image: CGImage?                // its render (not live), as rendered
        var surface: IOSurface?            // `image` in an 'RGhA' IOSurface for Core Animation
        var blockPool: BlockSurfacePool?   // double-buffered 'RGhA' IOSurfaces when magnified at rest
        var blocks = 0                     // its pixels shown as squares of so many screen pixels (0: the render as is)
    }
    private var placed: [PreviewTileKey: Placed] = [:]
    /// A layer's opacity on its way from one to the other.
    private struct Fade {
        var start: CFTimeInterval, from = 0.0, to = 1.0
        func at(_ t: CFTimeInterval) -> Double { from + (to - from) * ease((t - start) / PreviewCanvasNSView.crossfade) }
    }
    /// The old layers of tiles that took another's over, where the tile is now, from the bottom: its own fades in over them
    /// (since `start`); changed again meanwhile, each is under the next, still fading in itself. Or, when its own is a live
    /// one still among them, those over that fade out.
    private struct Leaving { var layer: CALayer, points: Double, pad: Double, fade: Fade?, start: CFTimeInterval }
    private var leaving: [PreviewTileKey: [Leaving]] = [:]
    private static let crossfade = 0.25
    private static let fadeSlack = 0.1   // the window server's fade starts a little later: what is under stays so much longer
    private static let fadeName = "vitro.fadeIn"
    /// For the self-test (`--appearancefadecheck`): the large icon's layers from the bottom, its own, and its appearance.
    var largeIcon: (appearance: Appearance, layers: [CALayer], own: CALayer?) {
        let own = placed[plan.anchor]?.layer
        return (plan.anchor.appearance, fromBottom((leaving[plan.anchor] ?? []).map(\.layer) + (own.map { [$0] } ?? [])) { $0 }, own)
    }
    private func fromBottom<T>(_ a: [T], _ layer: (T) -> CALayer) -> [T] {
        guard a.count > 1, let all = tileHost.sublayers else { return a }
        let at = Dictionary(all.enumerated().map { (ObjectIdentifier($1), $0) }, uniquingKeysWith: { $1 })
        return a.sorted { at[ObjectIdentifier(layer($0))] ?? 0 < at[ObjectIdentifier(layer($1))] ?? 0 }
    }
    /// Another platform's shape (a rounded square, a circle) coming into a large place: the old icon and the new both
    /// cut by one outline that goes from the one shape to the other as the new crossfades in over the old (the old
    /// stays under it until the outline is there). The waterfalls crossfade as they did.
    private var shapeMorphs: [PreviewTileKey: (start: CFTimeInterval, fromCircle: Bool)] = [:]
    private var shapeMorphFrom: Bool?   // the platform changed: whether the old one's icons were circles
    private static let shapeMorph = 0.42
    private var pending: Set<PreviewTileKey> = []
    private var cutLayers: [Appearance: CALayer] = [:]    // each card's cut in its material's mask
    private struct Head {
        let box: BoardOverlayView
        let headerModel: BoardHeaderModel
        let pillsModel: BoardPillsModel
        let header: LabelHost<BoardHeader>
        let pills: LabelHost<BoardPills>
        let born: CFTimeInterval
        var plan = 0
    }
    /// Each board's labels (SwiftUI, laid out at 1× and scaled by AppKit/Core Animation).
    private var heads: [Appearance: Head] = [:]
    private var planCount = 0     // a new plan each layout: its labels move to their new places with the tiles

    /// The cards (0: none, 1: shown), crossfading when Background is switched.
    private var cardsFade: (from: Double, to: Double, start: CFTimeInterval) = (0, 0, 0)

    // The backdrop at the view's pixels (with a margin around the view on picture backdrops): what live tiles cut from.
    private static let backdropMargin: CGFloat = 160
    private var shownLight: CGImage?
    private var shownDark: CGImage?
    private var materialLight: CGImage?   // the materials (Background on): the backdrop blurred, lightened or darkened
    private var materialDark: CGImage?
    private var shownPad: CGFloat = 0
    private var shownKey = ""
    private var pictures: [String: CGImage] = [:]   // url + dark → picture

    // Animation.
    private enum Phase { case entering, resting, leaving }
    private var phase = Phase.entering
    private var phaseStart: CFTimeInterval = 0
    private var flights: [PreviewTileKey: Flight] = [:]
    private var cameraFlight: (from: (CGFloat, CGPoint), to: (CGFloat, CGPoint), start: CFTimeInterval)?
    private var finishLeaving: (() -> Void)?
    private var anchorReady: CFTimeInterval?
    private var link: CADisplayLink?
    private var settleWork: DispatchWorkItem?
    private var cameraDirty = false
    private var liveCatchUpNeeded = false
    private typealias Camera = (zoom: CGFloat, origin: CGPoint)
    // Input keeps accumulating at full precision. While a magnified plate is in flight,
    // keep the last complete frame on screen, then commit geometry and pixels together.
    private var lastFollowedCamera: Camera?
    private var displayedCamera: Camera = (1, .zero)
    private var following = false
    private var followRevision = UUID()
    private var followedRects: [PreviewTileKey: CGRect] = [:]
    private var bench: (start: CFTimeInterval, times: [Double], gaps: [Double], last: CFTimeInterval)?

    /// A change of what the boards show, at rest: tiles still shown glide from where they were (canvas points at
    /// zoom 1) to where they now lie, a board after the other; new ones fade in where they lie, gone ones fade out
    /// where they were (`buildTiles`); boards glide as their tiles do; labels fade in once the tiles have moved.
    private struct Move { var from: CGRect; var delay: Double; var appears: Bool }
    private var moves: [PreviewTileKey: Move] = [:]
    private var boardMoves: [Appearance: (from: CGRect, delay: Double)] = [:]
    private var moveStart: CFTimeInterval = 0
    private var newBoards: Set<Appearance> = []   // boards come with the last change: their labels fade in once the tiles have moved
    private static let stagger = 0.035
    fileprivate static let moveResponse = 0.5

    private struct Flight {
        var from: CGRect
        var to: CGRect
        var delay: Double
        var response: Double
        var fade: (from: Float, to: Float, delay: Double, duration: Double)
    }

    private static let flight = 0.5   // the canvas's tile's spring
    private static let spreadStart = flight * 0.55
    private static let top = 66.0, bottom = 76.0, side = 28.0   // room left for the controls and the switchers

    init(store: Store, settings: PreviewSettings) {
        self.store = store
        self.settings = settings
        plan = PreviewLayout(platform: store.document.platform, current: store.document.appearance, settings: settings, area: .zero)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        for v in [stage, overlay] {
            v.wantsLayer = true
            v.autoresizingMask = [.width, .height]
            addSubview(v)
        }
        overlay.alphaValue = 0
        let root = stage.layer!
        for l in [backLayer, lightMaterial, darkMaterial] {
            l.contentsGravity = .resize
            l.opacity = 0
            root.addSublayer(l)
        }
        lightMaterial.mask = lightMask
        darkMaterial.mask = darkMask
        cardHost.opacity = 0
        root.addSublayer(cardHost)
        root.addSublayer(tileHost)
        pictureLayer.contentsGravity = .resize
        pictureLayer.zPosition = 2
        tileHost.addSublayer(pictureLayer)
    }

    /// Prepare just the labels and the static wallpaper, never the document's
    /// icon layers. A click at any point takes over with the remaining boards.
    private func prepareLabels() {
        guard let store, !store.previewGrid, window?.isVisible == true, !bounds.isEmpty else { return }
        if inLiveResize || NSEvent.pressedMouseButtons != 0 {
            schedulePreparation()
            return
        }
        if layoutLabels(store, oneBoard: true) {
            schedulePreparation()
        } else if store.backdropKind == .picture, let picture = store.backdrop,
                  !picture.dynamic, store.backdropVideo.path == nil, !settings.cards {
            // Stage the same padded CGImage used by the glass. Its first upload
            // otherwise competes with the anchor's first frame.
            makeBackdrops()
        }
    }

    /// If the preview opens before the idle passes finish, lay out the remaining
    /// hosts together with the controls, before starting either animation.
    @discardableResult
    private func layoutLabels(_ store: Store, oneBoard: Bool) -> Bool {
        if heads.isEmpty || !oneBoard {
            plan = PreviewLayout(platform: store.document.platform, current: store.document.appearance, settings: settings, area: clearArea.size)
            displayedCamera = fitCamera(plan.bounds)
        }
        let missing = plan.boards.filter { heads[$0.appearance] == nil }
        guard !missing.isEmpty else { return false }
        for board in missing.prefix(oneBoard ? 1 : missing.count) {
            makeLabels(board.appearance, fadeIn: false)
        }
        placeChips(time: CACurrentMediaTime())
        return true
    }

    fileprivate func schedulePreparation() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in self?.prepareLabels() }
    }

    fileprivate func activate() {
        guard let store else { return }
        let on = settings.cards ? 1.0 : 0
        cardsFade = (on, on, 0)
        if window != nil {
            makeBackdrops()
            if settings.compare, settings.appearances.count > 1, !bounds.isEmpty {
                layoutLabels(store, oneBoard: false)
            }
        }
        store.previewCanvas = self
        store.previewSink = { [weak self] in self?.documentChanged() }
        store.leavePreview = { [weak self] finish in self?.leave(finish) }
        settings.command = { [weak self] in self?.perform($0) }
        // What is shown changes in place (each a glide, see Move): other boards or another device fit the view again;
        // another size in the large place or another scale leave the camera where it is.
        Publishers.CombineLatest3(settings.$appearances, settings.$device, settings.$compare)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.relayoutSoon(fit: true) }
            .store(in: &observers)
        Publishers.CombineLatest(settings.$hero, settings.$scale)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.relayoutSoon(fit: false) }
            .store(in: &observers)
        settings.$cards
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] on in self?.switchCards(on) }
            .store(in: &observers)
        if window != nil { enterAfterLayout() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, store?.previewCanvas === self { enterAfterLayout() }
    }

    private func enterAfterLayout() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil, self.store?.previewCanvas === self,
                  self.phase == .entering, self.phaseStart == 0 else { return }
            self.enter()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { if LaunchEnvironment.values["VITRO_PREVIEWLOG"] != nil { print("preview: canvas freed"); fflush(stdout) } }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { store?.previewCanvas === self }

    // MARK: Entering and leaving

    func detach() {
        stopAnchorSpring()
        settleWork?.cancel()
        lightSettle?.cancel()
        renderer.cancel()
        followRevision = UUID()
        link?.invalidate()
        link = nil
        settings.command = nil
        observers.removeAll()
        if store?.previewCanvas === self {
            store?.previewCanvas = nil
            store?.previewSink = nil
            store?.leavePreview = nil
        }
    }

    private var clearArea: CGRect {
        let known = store?.canvasClearArea ?? .zero
        let area = known.size == .zero ? bounds : known
        return CGRect(x: area.minX + Self.side, y: area.minY + Self.top, width: max(80, area.width - 2 * Self.side),
                      height: max(80, area.height - Self.top - Self.bottom))
    }

    private func enter() {
        guard let store else { return }
        if LaunchEnvironment.values["VITRO_PREVIEWLOG"] != nil { print("preview: clear area \(store.canvasClearArea) icon \(store.canvasIconRect) view \(bounds)") }
        makeBackdrops()
        plan = PreviewLayout(platform: store.document.platform, current: store.document.appearance, settings: settings, area: clearArea.size)
        (zoom, origin) = fitCamera(plan.bounds)
        settings.zoomReadout.update(zoom)
        settings.zoomReadout.update(fitted: true)
        labelsLater = true
        buildTiles()
        lastDocument = store.document
        refresh(all: true)
        // Without an implicit animation: a standalone layer fades new contents in over 0.25 s, the backdrop over the
        // canvas in 0.15, and the canvas's icon showed through half faded for a few frames.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        setPicture(canvasPictureContents)
        CATransaction.commit()
        // The canvas's tile leaves the canvas's icon and shrinks into its place; the others spread from there.
        let anchorTo = view(plan.anchor)
        let icon = store.canvasIconRect.width > 0 ? store.canvasIconRect : anchorTo
        flights = [:]
        for t in plan.tiles {
            let to = view(t.rect)
            if t.key == plan.anchor {
                flights[t.key] = Flight(from: icon, to: to, delay: 0, response: Self.flight, fade: (1, 1, 0, 0))
            } else {
                let delay = Self.spreadStart + Double(t.block) * 0.05 + Double(t.row) * 0.035 + Double(min(t.column, 12)) * 0.022
                let from = CGRect(x: anchorTo.midX - anchorTo.width / 2, y: anchorTo.midY - anchorTo.height / 2, width: anchorTo.width, height: anchorTo.height)
                flights[t.key] = Flight(from: from, to: to, delay: delay, response: Self.flight * 0.8, fade: (0, 1, delay, 0.18))
            }
        }
        phase = .entering
        phaseStart = CACurrentMediaTime()
        startAnchorSpring(pictureLayer)
        if Self.logging { perf = ([], [], 0, phaseStart) }
        startLink()
        place()
        if let at = LaunchEnvironment.values["VITRO_PANTEST"].flatMap(Double.init) {   // pans for 4 s, `at` s in
            DispatchQueue.main.asyncAfter(deadline: .now() + at) { [weak self] in self?.startBench() }
        }
    }

    /// The first spring is visible while SwiftUI lays out the controls and RenderBox warms
    /// its pipelines. Drive both copies from the same Core Animation clock through that work.
    private func startAnchorSpring(_ layer: CALayer, points: Double? = nil, pad: Double = 0) {
        guard phase == .entering, let flight = flights[plan.anchor] else { return }
        let duration = flight.response * 1.6
        guard CACurrentMediaTime() < phaseStart + duration else { return }
        func spring(_ key: String, _ from: Any, _ to: Any) -> CASpringAnimation {
            let a = CASpringAnimation(keyPath: key)
            let omega = 2 * Double.pi / flight.response
            a.mass = 1
            a.stiffness = omega * omega
            a.damping = 2 * 0.86 * omega
            a.fromValue = from
            a.toValue = to
            a.duration = duration
            return a
        }
        let group = CAAnimationGroup()
        let from = flight.from, to = flight.to
        if let points {
            let k0 = from.width / points, k1 = to.width / points
            group.animations = [
                spring("position", from.insetBy(dx: -pad * k0, dy: -pad * k0).origin, to.insetBy(dx: -pad * k1, dy: -pad * k1).origin),
                spring("transform.scale", k0, k1)
            ]
        } else {
            group.animations = [
                spring("position", CGPoint(x: from.midX, y: from.midY), CGPoint(x: to.midX, y: to.midY)),
                spring("bounds.size", from.size, to.size)
            ]
        }
        group.duration = duration
        group.beginTime = layer.convertTime(phaseStart, from: nil)
        layer.add(group, forKey: "previewEntry")
    }

    private func stopAnchorSpring() {
        pictureLayer.removeAnimation(forKey: "previewEntry")
        placed[plan.anchor]?.layer.removeAnimation(forKey: "previewEntry")
    }

    private func leave(_ finish: @escaping () -> Void) {
        guard let store, phase != .leaving else { return }
        stopAnchorSpring()
        for (key, l) in leaving { l.forEach { $0.layer.removeFromSuperlayer() }; leaving[key] = nil }
        for key in placed.keys { placed[key]!.fade = nil; placed[key]!.layer.removeAnimation(forKey: Self.fadeName) }
        settleWork?.cancel()
        renderer.cancel()
        arrivals.removeAll()
        followRevision = UUID()
        cameraDirty = false
        following = false
        cameraFlight = nil
        // The picture flying back: the canvas's frame if it shows the scene as it is now, else (another appearance or
        // platform chosen here: the canvas renders again only from now) the large icon's own render until that frame
        // comes (`place`), or nothing over the flying tile.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pictureStale = !store.canvasFrameIsCurrent
        if let pic = pictureStale ? anchorPictureContents : (canvasPictureContents ?? currentPictureContents) {
            setPicture(pic)
        } else {
            pictureLayer.contents = nil
        }
        CATransaction.commit()
        let anchorNow = view(plan.anchor)
        let icon = store.canvasIconRect.width > 0 ? store.canvasIconRect : anchorNow
        flights = [:]
        for t in plan.tiles {
            let now = view(t.rect)
            if t.key == plan.anchor {
                flights[t.key] = Flight(from: now, to: icon, delay: 0.12, response: Self.flight, fade: (1, 1, 0, 0))
            } else {
                flights[t.key] = Flight(from: now, to: anchorNow, delay: 0, response: Self.flight * 0.8, fade: (1, 0, 0, 0.14))
            }
        }
        finishLeaving = finish
        phase = .leaving
        phaseStart = CACurrentMediaTime()
        startLink()
    }

    private var pictureStale = false

    private typealias Picture = (contents: AnyObject, rect: CGRect, mono: Bool)

    private var currentPictureContents: Picture? {
        (pictureLayer.contents as AnyObject?).map { ($0, pictureLayer.contentsRect, pictureLayer.preferredDynamicRange == .high) }
    }

    private func setPicture(_ pic: Picture?) {
        pictureLayer.contents = pic?.contents
        pictureLayer.showsLighterThanWhite(pic?.mono == true)
        pictureLayer.contentsRect = pic?.rect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    /// The large icon's render in the canvas's appearance, cut to the icon via `contentsRect` (nil while it is live glass).
    private var anchorPictureContents: Picture? {
        guard let p = placed[plan.anchor], p.ready, !p.stale, let image = p.image else { return nil }
        let points = p.points > 0 ? p.points : plan.anchor.points, f = p.pad / max(points + 2 * p.pad, 1)
        let rect = f > 0 ? CGRect(x: f, y: f, width: 1 - 2 * f, height: 1 - 2 * f) : CGRect(x: 0, y: 0, width: 1, height: 1)
        return (p.surface ?? image, rect, plan.anchor.appearance.isMono)
    }

    /// The canvas's last frame (already an IOSurface), cut to the icon via `contentsRect`, and at white as the tiles are.
    private var canvasPictureContents: Picture? {
        guard let store else { return nil }
        let mono = (store.lastFrameDocument ?? store.document).appearance.isMono
        guard let contents: AnyObject = store.lastFrameSurface.map({ mono ? $0 : RenderEngine.cutAtWhite($0) })
                ?? store.lastFrameImage.map({ mono ? $0 : RenderEngine.cutAtWhite($0) }) else { return nil }
        let d = store.document, f = d.previewInset / max(d.previewCanvas.width, 1)
        let rect = f > 0 ? CGRect(x: f, y: f, width: 1 - 2 * f, height: 1 - 2 * f) : CGRect(x: 0, y: 0, width: 1, height: 1)
        return (contents, rect, mono)
    }

    // MARK: Tiles

    /// The layers for the plan: a tile's layer kept while its tile is still shown (`fadeOut`: the others fade out
    /// where they are, then go), the labels, and each board's plate, outline, rule and (dark boards) band.
    private func buildTiles(fadeOut: Bool = false) {
        // Without implicit animations: layers added to or removed from a standalone layer start a 0.25 s fade
        // transition of that whole layer, and the canvas's icon flew in half transparent.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let keys = Set(plan.tiles.map(\.key))
        for (key, p) in placed where !keys.contains(key) {
            placed[key] = nil
            guard fadeOut, !p.layer.isHidden else { p.layer.removeFromSuperlayer(); continue }
            let layer = p.layer
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = layer.opacity
            fade.toValue = 0
            fade.duration = 0.2
            layer.opacity = 0
            layer.add(fade, forKey: "fade")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
                // (Back in the plan meanwhile: it has a layer of its own again.) Without implicit actions: a sublayer
                // leaving the standalone tile layer started its 0.25 s fade transition, the tiles gliding then (the
                // size coming into the large place, the one leaving it) half faded, doubled.
                guard self?.placed.values.contains(where: { $0.layer === layer }) != true else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.removeFromSuperlayer()
                CATransaction.commit()
            }
        }
        pending.formIntersection(keys)
        for t in plan.tiles where placed[t.key] == nil {
            let l = CALayer()
            l.anchorPoint = .zero
            l.contentsGravity = .resize
            l.magnificationFilter = .nearest
            l.minificationFilter = .trilinear
            l.isHidden = true
            tileHost.addSublayer(l)
            placed[t.key] = Placed(layer: l)
        }
        // The large places above the waterfalls (a tile gliding up passes over the others).
        for t in plan.tiles { placed[t.key]?.layer.zPosition = t.row == 0 ? 1 : 0 }
        buildBoards(fadeIn: fadeOut)
        for (key, l) in leaving where !keys.contains(key) { l.forEach { $0.layer.removeFromSuperlayer() }; leaving[key] = nil }
        arrivals.removeAll { !keys.contains($0.key) }
    }

    /// Each board's card (its cut in its material's mask, and its hairline), its waterfall's empty slot and its labels.
    private func buildBoards(fadeIn: Bool) {
        let shown = Set(plan.boards.map(\.appearance))
        // One board of another appearance: its labels (the title rolls over to the new one) and its card, if as dark.
        if !settings.compare, let a = plan.boards.first?.appearance, plan.boards.count == 1 {
            if heads[a] == nil, let (was, h) = heads.first(where: { !shown.contains($0.key) }) { heads[was] = nil; heads[a] = h }
            if cutLayers[a] == nil, let (was, l) = cutLayers.first(where: { !shown.contains($0.key) && $0.key.isDark == a.isDark }) {
                cutLayers[was] = nil; cutLayers[a] = l
            }
        }
        for (a, l) in cutLayers where !shown.contains(a) { l.removeFromSuperlayer(); cutLayers[a] = nil }
        for (a, h) in heads where !shown.contains(a) { h.box.removeFromSuperview(); heads[a] = nil }
        planCount += 1
        chipState = nil
        for b in plan.boards {
            let a = b.appearance
            if cutLayers[a] == nil {
                let l = CALayer()
                l.backgroundColor = CGColor(gray: 0, alpha: 1)
                l.cornerCurve = .continuous
                (a.isDark ? darkMask : lightMask).addSublayer(l)
                cutLayers[a] = l
            }
            if heads[a] == nil, !(labelsLater && phase == .entering) { makeLabels(a, fadeIn: fadeIn) }
        }
    }

    /// An immediate entry can precede preparation. Finish one missing board
    /// per frame before their shared fade at 0.25 s.
    private var labelsLater = false

    private func makeLabels(_ a: Appearance, fadeIn: Bool) {
        let box = BoardOverlayView()
        box.wantsLayer = true
        let headerModel = BoardHeaderModel(), pillsModel = BoardPillsModel()
        let header = LabelHost(rootView: BoardHeader(model: headerModel)), pills = LabelHost(rootView: BoardPills(model: pillsModel))
        // (No safe area: under a sidebar, the window's safe area squeezed the labels against its edge.)
        header.sizingOptions = []; header.safeAreaRegions = []
        pills.sizingOptions = []; pills.safeAreaRegions = []
        box.addSubview(pills)
        box.addSubview(header)
        overlay.addSubview(box)
        chipState = nil
        heads[a] = Head(box: box, headerModel: headerModel, pillsModel: pillsModel, header: header, pills: pills, born: fadeIn ? CACurrentMediaTime() : 0)
    }

    private var backdropIsUniform: Bool { store?.backdropKind == .solid }

    /// Whether the backdrop is dark (labels and outlines on it light).
    private static func darkBackdrop(_ store: Store?) -> Bool {
        guard let store, let c = NSColor(cgColor: CanvasNSView.stageColor(store))?.usingColorSpace(.sRGB) else { return false }
        return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent <= 0.5
    }

    /// Screen-pixel square size for a magnified render tile (0 when unmagnified).
    private static func desiredBlocks(points: Double, pad: Double, width: CGFloat, imageWidth: Int, scale: CGFloat) -> Int {
        guard points > 0, imageWidth > 0 else { return 0 }
        let k = width / points
        let m = (points + 2 * pad) * k * scale / CGFloat(imageWidth)
        return m >= 1.5 ? min(Int(m), max(1, 2048 / imageWidth)) : 0
    }

    /// Asks for tiles: every one (the document changed), or those not drawn yet and the Clear and Tinted renders, whose
    /// backdrop moved.
    @discardableResult
    private func refresh(all: Bool, afterMotion: Bool = false, only: Set<PreviewTileKey>? = nil,
                         finished: ((Bool) -> Void)? = nil) -> Bool {
        guard let store else { return false }
        if !afterMotion {
            followRevision = UUID()
            followedRects.removeAll(keepingCapacity: true)
            lastFollowedCamera = nil
            following = false
        }
        let revision = followRevision
        let keys: [PreviewTileKey]
        if all {
            // A light pass supersedes the layout pass too. Carry over tiles that still
            // need a result, but leave those already waiting for the glide in the queue.
            var wanted = only
            if wanted != nil, !pending.isEmpty {
                wanted?.formUnion(pending.subtracting(arrivals.map(\.key)))
            }
            keys = plan.tiles.map(\.key).filter { wanted?.contains($0) ?? true }
        } else {
            // (and those to change between a live tile and a render: into or out of the large place)
            keys = plan.tiles.compactMap { tile in
                let k = tile.key
                guard let p = placed[k] else { return nil }
                if pending.contains(k) || !p.ready || p.stale { return k }
                if p.fallback && backdropIsUniform { return nil }
                if p.fallback && afterMotion && followedRects[k] == view(tile.rect) { return nil }
                return p.fallback || (k.appearance.isMono && (p.live == nil) != wantsStill(k)) ? k : nil
            }
        }
        guard !keys.isEmpty else { return false }
        pending.formUnion(keys)
        var backdrops: [PreviewTileKey: IconBackdrop] = [:]
        var blocks: [PreviewTileKey: Int] = [:]
        let stills = Set(keys.filter(wantsStill))
        let backing = window?.backingScaleFactor ?? 2
        let rects = Dictionary(plan.tiles.map { ($0.key, view($0.rect)) }, uniquingKeysWith: { a, _ in a })
        for key in keys {
            let vRect = rects[key] ?? .zero
            if key.appearance.isMono {
                backdrops[key] = iconBackdrop(for: key, at: vRect)
            }
            if !key.appearance.isMono || stills.contains(key) {
                let grow = key.shadow ? 1 / (1 - 2 * PreviewLayout.shadowInset) : 1
                let pad = key.shadow ? key.points * (grow - 1) / 2 : 0
                let n = Self.desiredBlocks(points: key.points, pad: pad, width: vRect.width, imageWidth: Int((key.pixels * grow).rounded()), scale: backing)
                if n >= 2 { blocks[key] = n }
            }
        }
        renderer.render(store.document, tiles: keys, first: plan.anchor, backdrops: backdrops, entering: phase == .entering, movingBackdrop: !backdropIsUniform, stills: stills, blocks: blocks,
                        finished: finished) { [weak self] key, content, squares in
            guard let self else { return }
            if stills.contains(key), let rect = rects[key] {
                guard self.followRevision == revision else { self.pending.remove(key); return }
                // An older settle pass must never replace a newer pan frame.
                if !self.backdropIsUniform && rect != self.view(key) && (afterMotion || self.placed[key]?.fallback == true && self.placed[key]?.stale == false) {
                    self.pending.remove(key)
                    return
                }
                self.followedRects[key] = rect
            }
            self.receive(key, content, squares: squares, paced: afterMotion)
        }
        return true
    }

    /// A Clear or Tinted tile drawn as a render, over what is behind it: dimmed in its slot (the size in the large
    /// place), or magnified in the large place past half again its pixels. (The system's live layers draw again at the
    /// size they show, smooth; rasterized at their own pixels they showed them, but while the canvas moved the system
    /// drew them unrasterized every other frame, smooth and square by turns. A render, drawn again as the canvas moves
    /// (`follow`), keeps the same pixels: compared pixel by pixel at 16 pt @1x.)
    private func wantsStill(_ key: PreviewTileKey) -> Bool {
        guard key.appearance.isMono else { return false }
        if key.ghost { return true }
        guard let t = plan.tiles.first(where: { $0.key == key }), t.row == 0 else { return false }
        return t.rect.width * (window?.backingScaleFactor ?? 2) > key.pixels * 1.5
    }

    /// What is behind a Clear or Tinted tile drawn as a render, in its canvas's units.
    private func iconBackdrop(for key: PreviewTileKey, at r: CGRect) -> IconBackdrop {
        let base = store.map { CanvasNSView.stageColor($0) } ?? CGColor(gray: 0.5, alpha: 1)
        var b = IconBackdrop(color: base)
        b.space = window?.colorSpace?.cgColorSpace
        if backdropIsUniform, !settings.cards, let store {
            b.color = store.backdropColor.cgColor
            return b
        }
        guard let doc = store?.document, r.width > 0, let (crop, c) = backdropCrop(r.insetBy(dx: -r.width * 0.08, dy: -r.height * 0.08), of: surface(key.appearance)) else { return b }
        let u = doc.canvasWidth / r.width
        b.picture = crop
        b.pictureRect = CGRect(x: (c.minX - r.minX) * u + doc.previewInset, y: (c.minY - r.minY) * u + doc.previewInset, width: c.width * u, height: c.height * u)
        return b
    }

    /// What is behind a board's tiles: its card's material, or the backdrop.
    private func surface(_ a: Appearance) -> CGImage? {
        if settings.cards {
            ensureMaterials()
            return a.isDark ? materialDark : materialLight
        }
        return shownLight
    }

    /// Background switched: the cards crossfade, the live tiles are handed what is now behind them and the Clear and
    /// Tinted renders drawn over it again.
    private func switchCards(_ on: Bool) {
        if on { ensureMaterials() }
        let now = CACurrentMediaTime()
        cardsFade = (cardsLevel(at: now), on ? 1 : 0, now)
        for key in placed.keys { placed[key]?.shownRect = .null; placed[key]?.backdropToken = "" }
        chipState = nil
        refresh(all: false)
        startLink()
        place()
    }

    private func cardsLevel(at time: CFTimeInterval) -> Double {
        cardsFade.from + (cardsFade.to - cardsFade.from) * ease((time - cardsFade.start) / 0.3)
    }

    /// Rendered tiles waiting to be put in (see `receive`), oldest first.
    private var arrivals: [(key: PreviewTileKey, content: PreviewTileContent, squares: PreviewSquares?)] = []

    private var gliding: Bool { phase == .resting && (!moves.isEmpty || !boardMoves.isEmpty) }

    /// A rendered tile, put in at once at rest; while a change glides, a few a frame (each new layer is committed to
    /// the window server with the frame it comes in: thirty at once took a frame of 33 to 67 ms), and the system's live
    /// layers once the glide is over (the tile they take over from glides in their place meanwhile). Coming into the
    /// preview, three a frame, live ones too, the first to fly out first (all at once, the first frame took 75 to 110 ms).
    private func receive(_ key: PreviewTileKey, _ content: PreviewTileContent, squares: PreviewSquares?, paced: Bool) {
        guard phase != .leaving else { return }
        if lightBench != nil, lightBench?.after == nil { lightBench?.delivered[key, default: 0] += 1 }
        if case .live = content { startLink() }   // (its light put on by `frame`)
        // (One to fade in over another only on a frame, which places it too: put in here, it showed whole until the next.)
        guard paced || gliding || phase == .entering || !arrivals.isEmpty || placed[key]?.stale == true else { install(key, content, squares: squares); return }
        arrivals.removeAll { $0.key == key }
        arrivals.append((key, content, squares))
        startLink()
    }

    private func installArrivals(elapsed: CFTimeInterval) {
        let glide = gliding
        var budget = glide ? 2 : phase == .entering ? 3 : 4
        var kept: [(key: PreviewTileKey, content: PreviewTileContent, squares: PreviewSquares?)] = []
        // Live layers are expensive at transaction commit, even when invisible.
        // Keep the anchor immediate. Stagger the rest just before the spread,
        // allowing extra installs if a tile is about to fly (e.g. on a watch).
        let lead = 0.06
        var installedLive = false
        if phase == .entering { arrivals.sort { (flights[$0.key]?.delay ?? 9) < (flights[$1.key]?.delay ?? 9) } }
        for a in arrivals {
            if budget == 0 { kept.append(a); continue }
            if case .live = a.content {
                if glide { kept.append(a); continue }
                if phase == .entering, let flight = flights[a.key], flight.delay > elapsed + lead,
                   elapsed < Self.spreadStart - lead || installedLive {
                    kept.append(a)
                    continue
                }
                installedLive = true
            }
            if !backdropIsUniform, !a.key.ghost, let rect = followedRects[a.key], rect != view(a.key),
               let current = placed[a.key], current.fallback && !current.stale {
                pending.remove(a.key)
                continue
            }
            install(a.key, a.content, squares: a.squares)
            budget -= 1
        }
        arrivals = kept
    }

    private func install(_ key: PreviewTileKey, _ content: PreviewTileContent, squares: PreviewSquares? = nil) {
        let began = CFAbsoluteTimeGetCurrent()
        defer { if perf != nil { perf?.installs += (CFAbsoluteTimeGetCurrent() - began) * 1000 } }
        guard var p = placed[key] else { return }
        pending.remove(key)
        // Reversing a scale or device change mid-glide can bring back the cached
        // live layer that is still standing in for this slot. Never crossfade a
        // layer with itself: the outgoing layer is removed when the fade ends.
        if case .live(let tile, _) = content, p.live === tile, p.layer.superlayer === tileHost {
            if p.stale {
                p.stale = false
                placed[key] = p
            }
            return
        }
        if case .image(let image, _, _) = content, p.ready, !p.stale, p.live == nil,
           p.image === image, p.blocks == (squares?.n ?? 0) { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let old = p.layer
        // Taken over from another tile (another device or scale): its own comes in a layer of its own, over the old
        // one, which fades out as it does.
        let fresh = p.stale && old.superlayer === tileHost
        p.stale = false
        if fresh {
            let now = CACurrentMediaTime()
            leaving[key] = fromBottom((leaving[key] ?? []) + [Leaving(layer: old, points: p.points, pad: p.pad, fade: p.fade, start: now)]) { $0.layer }
            p.fade = Fade(start: now)
            if let was = shapeMorphFrom, was != (plan.device == .watch), !key.ghost, plan.tiles.contains(where: { $0.key == key && $0.row == 0 }),
               !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                shapeMorphs[key] = (CACurrentMediaTime(), was)
                old.removeAnimation(forKey: Self.fadeName)   // (`place` fades it)
            }
        }
        func put(_ new: CALayer) {
            new.zPosition = old.zPosition
            Self.takeGeometry(of: old, to: new)
            // Drawn for another size than the old one: as large where it shows (its transform a scale about its corner).
            if p.points > 0, p.points != key.points, !old.isHidden {
                let f = p.points / key.points
                new.transform = CATransform3DScale(old.transform, f, f, 1)
            }
            if fresh || old.superlayer !== tileHost { tileHost.addSublayer(new) }
            else { tileHost.replaceSublayer(old, with: new) }
            p.layer = new
        }
        switch content {
        case .image(let image, let surface, let pad):
            if p.live != nil || fresh {   // was live (or is coming in over the old): a plain layer
                let l = CALayer()
                l.anchorPoint = .zero
                l.contentsGravity = .resize
                l.magnificationFilter = .nearest
                l.minificationFilter = .trilinear
                put(l)
                p.live = nil
            } else if p.points > 0, p.points != key.points, !old.isHidden {
                let f = p.points / key.points
                old.transform = CATransform3DScale(old.transform, f, f, 1)
            }
            p.layer.bounds = CGRect(x: 0, y: 0, width: key.points + 2 * pad, height: key.points + 2 * pad)
            p.layer.contents = squares?.contents ?? surface ?? image
            p.layer.showsLighterThanWhite(key.appearance.isMono)   // (as the system's live layers do)
            p.layer.magnificationFilter = squares != nil ? .linear : .nearest
            p.image = image
            p.surface = surface
            p.blocks = squares?.n ?? 0
            p.pad = pad
            p.fallback = key.appearance.isMono
        case .live(let tile, let pad):
            // A live layer reclaimed during a fade is no longer outgoing. Still in its own place, it stays where it is among
            // the others, and those over it fade out (whole at once, it flashed; fading in anew, it let the backdrop show).
            var back = false
            for k in leaving.keys { if let i = leaving[k]!.firstIndex(where: { $0.layer === tile.layer }) {
                let was = leaving[k]!.remove(at: i)
                guard k == key, shapeMorphs[key] == nil else { continue }
                back = true
                let now = CACurrentMediaTime()
                if !fresh { leaving[k]!.append(Leaving(layer: old, points: p.points, pad: p.pad, fade: p.fade, start: now)) }
                for j in leaving[k]!.indices {
                    leaving[k]![j].start = now
                    if j >= i { leaving[k]![j].fade = Fade(start: now, from: leaving[k]![j].fade?.at(now) ?? 1, to: 0) }
                }
                p.fade = was.fade.map { Fade(start: now, from: $0.at(now)) }
            } }
            tile.layer.removeAnimation(forKey: "fade")
            tile.layer.removeAnimation(forKey: Self.fadeName)
            Self.uncut(tile.layer)   // (kept from a morph it left mid-way)
            if back { p.layer = tile.layer } else { put(tile.layer) }
            p.image = nil
            p.surface = nil
            p.live = tile
            p.pad = pad
            p.fallback = false
            p.backdropToken = ""
        }
        p.points = key.points
        p.ready = true
        p.shownRect = .null   // placed again below, with its backdrop
        placed[key] = p
        runFade(key, p)
        CATransaction.commit()
        if key == plan.anchor {
            if anchorReady == nil { anchorReady = CACurrentMediaTime() }
            startAnchorSpring(p.layer, points: p.points, pad: p.pad)
        }
        if fresh { startLink() }
        if link == nil { place() }
    }

    /// A tile's own layer fades in over those it took over. The window server runs it: the main thread waits for the server
    /// now and then (a label drawn again while glass comes in), and a fade it ran stood still, then jumped.
    private func runFade(_ key: PreviewTileKey, _ p: Placed) {
        guard shapeMorphs[key] == nil else { return }
        let now = CACurrentMediaTime(), steps = 15, under = leaving[key] ?? []
        func run(_ layer: CALayer, from start: CFTimeInterval, _ opacity: (CFTimeInterval) -> Double) {
            let left = start + Self.crossfade - now
            guard left > 0 else { return }
            let a = CAKeyframeAnimation(keyPath: "opacity")
            a.values = (0...steps).map { opacity(now + left * Double($0) / Double(steps)) }
            a.duration = left
            a.fillMode = .backwards   // (shown a moment before it begins, the layer was whole)
            layer.add(a, forKey: Self.fadeName)
        }
        guard key.ghost else {
            if let f = p.fade { run(p.layer, from: f.start, f.at) }   // (those under it stay, whole)
            for l in under { if let f = l.fade, f.to == 0 { run(l.layer, from: f.start, f.at) } }
            return
        }
        // A dimmed tile's (always a render of its own, on top): each so much that the backdrop shows through them all as
        // through one.
        guard let f = p.fade else { return }
        let dim = 0.3
        run(p.layer, from: f.start) { dim * f.at($0) }
        for (i, l) in under.enumerated() {
            run(l.layer, from: f.start) { t in
                var above = f.at(t)
                for o in under[(i + 1)...].reversed() { above += (1 - above) * (o.fade?.at(t) ?? 1) }
                return dim * (1 - above) * (l.fade?.at(t) ?? 1) / (1 - dim * above)
            }
        }
    }

    /// A new tile shown at first by the one it stands in for (the same appearance, in the same place of its board: the
    /// large icon, or the same slot of the waterfall), which glides and grows to where the new one lies and crossfades
    /// into it once it is rendered: another device or scale morphs, rather than going and coming.
    private func adopt(from old: PreviewLayout, at rects: [PreviewTileKey: CGRect], delay: (PreviewLayout.Tile) -> Double) {
        let keys = Set(plan.tiles.map(\.key))
        var taken = Set<PreviewTileKey>()
        func role(_ t: PreviewLayout.Tile, in l: PreviewLayout) -> String {
            let slot = t.row == 0 ? -1 : l.slots[t.column].block == t.block ? t.column - (l.slots.firstIndex { $0.block == t.block } ?? 0) : 0
            // (One board: of whatever appearance, so another appearance crossfades in place.)
            return "\(settings.compare ? t.key.appearance.rawValue : "") \(t.row) \(slot) \(t.key.ghost)"
        }
        var before: [String: PreviewLayout.Tile] = [:]
        for t in old.tiles where !keys.contains(t.key) { before[role(t, in: old)] = t }
        for t in plan.tiles where placed[t.key] == nil {
            guard let was = before[role(t, in: plan)], !taken.contains(was.key), var p = placed[was.key], p.ready else { continue }
            taken.insert(was.key)
            placed[was.key] = nil
            leaving[t.key] = leaving.removeValue(forKey: was.key)
            pending.remove(was.key)
            p.stale = true
            placed[t.key] = p
            moves[t.key] = Move(from: rects[was.key] ?? was.rect, delay: delay(t), appears: false)
        }
    }

    /// A tile's new layer where its old one shows (placed again on the next frame), or hidden until placed: a live
    /// tile comes with wherever it was last (nowhere yet: the view's corner, at its full point size), and while an
    /// animation runs it is placed only on the next frame (a frame without it blinked).
    private static func takeGeometry(of old: CALayer, to new: CALayer) {
        new.opacity = old.opacity
        new.isHidden = old.isHidden
        guard !old.isHidden else { return }
        new.position = old.position
        new.transform = old.transform
    }

    private func documentChanged() {
        guard let store else { return }
        let watch = store.document.platform == .watch
        if watch != (plan.device == .watch) {
            // Another platform, as another device: each tile stands in for the one in its place (the large icon, the
            // waterfall's first, second…) and crossfades into it, rounded squares turning into circles; the rest come
            // and go (it was laid out again at once).
            relayout(fit: true, animated: true)
        } else if !settings.compare, plan.boards.count == 1, plan.boards[0].appearance != store.document.appearance {
            relayout(fit: false, animated: true)   // the one board turns into the other appearance, tile by tile
        } else if plan.anchor.appearance != store.document.appearance, plan.boards.contains(where: { $0.appearance == store.document.appearance }) {
            relayout(fit: false)   // the canvas's board is where its icon goes and comes back
        } else {
            // The light turned (dragged): only the large icons follow it; the waterfalls once it rests.
            let lightOnly = lastDocument.map { PreviewTileRenderer.differsInLightOnly($0, store.document) } ?? false
            lastDocument = store.document
            lightSettle?.cancel()
            lightSettle = nil
            if lightOnly {
                refreshDocument(heroes: true)
                let work = DispatchWorkItem { [weak self] in self?.lightSettle = nil; self?.refreshDocument(heroes: false) }
                lightSettle = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
            } else {
                refreshDocument(heroes: false)
            }
            return
        }
        lastDocument = store.document
    }

    /// The document as last asked for, and the waterfalls' pass once the light stops turning.
    private var lastDocument: SceneDocument?
    private var lightSettle: DispatchWorkItem?

    /// A document pass in flight, and whether the document changed again since it began (and whether every tile
    /// is wanted then, or the large ones).
    private var documentPass = (busy: false, again: false, all: false)

    /// Tiles drawn again for the document as it is: every one, or `heroes` the large icons. One pass at a time, the
    /// latest change taken when it is done: each change used to start a new pass that dropped the one in flight, so
    /// while the light was dragged no pass ever finished and the tiles changed only once it stopped.
    private func refreshDocument(heroes: Bool) {
        if documentPass.busy {
            documentPass.again = true
            if !heroes { documentPass.all = true }
            return
        }
        documentPass = (true, false, false)
        let only = heroes ? Set(plan.tiles.filter { $0.row == 0 && !$0.key.ghost }.map(\.key)) : nil
        let started = refresh(all: true, only: only) { [weak self] whole in
            guard let self else { return }
            // (Overtaken by another refresh: it may have lost this change.)
            let again = self.documentPass.again || !whole, all = self.documentPass.all || (!whole && !heroes)
            self.documentPass = (false, false, false)
            if again, self.store?.previewCanvas === self, self.phase != .leaving { self.refreshDocument(heroes: !all) }
        }
        if !started { documentPass = (false, false, false) }
    }

    private var relayoutPending: Bool?   // fit

    /// Lays the boards out again, animated, once for all the settings changed together (another device also puts the
    /// largest size back: laid out twice, the second found everything where it already lay and stopped the glide).
    private func relayoutSoon(fit: Bool) {
        if let was = relayoutPending { relayoutPending = was || fit; return }
        relayoutPending = fit
        DispatchQueue.main.async { [weak self] in
            guard let self, let fit = self.relayoutPending else { return }
            self.relayoutPending = nil
            self.relayout(fit: fit, animated: true)
        }
    }

    /// Where a tile of the plan shown is now, in canvas points at zoom 1 (gliding: part way).
    private func worldNow(_ t: PreviewLayout.Tile, at time: CFTimeInterval) -> CGRect {
        guard phase == .resting, let m = moves[t.key], !m.appears else { return t.rect }
        return Self.mix(m.from, t.rect, Self.spring(time - moveStart - m.delay, response: Self.moveResponse))
    }

    /// Lays the boards out again. `animated` (at rest): what moved glides there (see Move); `fit` then flies the camera
    /// to the new boards as they move; without, it is there at once (the window resized).
    private func relayout(fit: Bool, animated: Bool = false) {
        guard let store, phase != .leaving else { return }
        let began = CFAbsoluteTimeGetCurrent()
        defer { if Self.logging { print(String(format: "preview relayout: %.1f ms", (CFAbsoluteTimeGetCurrent() - began) * 1000)); fflush(stdout) } }
        if phase == .entering { stopAnchorSpring() }
        let old = plan
        plan = PreviewLayout(platform: store.document.platform, current: store.document.appearance, settings: settings, area: clearArea.size)
        let animate = animated && phase == .resting
        // (Rounded squares into circles or back: the large icons' outlines morph as their own come in.)
        // Only for this change: kept, every later size swapped into the large place morphed a square into a square.
        shapeMorphFrom = animate && (old.device == .watch) != (plan.device == .watch) ? old.device == .watch : nil
        // Changed again while gliding: from where everything is now.
        let time = CACurrentMediaTime()
        let before = Dictionary(old.tiles.map { ($0.key, worldNow($0, at: time)) }, uniquingKeysWith: { a, _ in a })
        let boardsBefore = Dictionary(old.boards.map { ($0.appearance, boardNow($0, at: time)) }, uniquingKeysWith: { a, _ in a })
        moves = [:]
        boardMoves = [:]
        if animate {
            adopt(from: old, at: before) { Double($0.block) * Self.stagger }
            for t in plan.tiles where moves[t.key] == nil {
                let delay = Double(t.block) * Self.stagger
                if let from = before[t.key] {
                    if from != t.rect { moves[t.key] = Move(from: from, delay: delay, appears: false) }
                } else {
                    // (the size in the large place dimmed in its slot: once the icon has left it)
                    moves[t.key] = Move(from: t.rect, delay: delay + (t.key.ghost ? 0.15 : 0), appears: true)
                }
            }
            // (Another appearance: each tile lies where its old one did. Nothing glides, and its live glass, which waits
            // for a glide to end, came a second late.)
            for t in plan.tiles { if let m = moves[t.key], !m.appears, m.from == t.rect { moves[t.key] = nil } }
            for (i, b) in plan.boards.enumerated() {
                if let was = boardsBefore[b.appearance], was != b.rect {
                    boardMoves[b.appearance] = (was, Double(i) * Self.stagger)
                }
            }
            moveStart = CACurrentMediaTime()
            newBoards = Set(plan.boards.map(\.appearance)).subtracting(old.boards.map(\.appearance))
        }
        let built = CFAbsoluteTimeGetCurrent()
        buildTiles(fadeOut: animate)
        if Self.logging, animate { perf = ([], [], 0, CACurrentMediaTime()); print(String(format: "preview relayout: build %.1f ms", (CFAbsoluteTimeGetCurrent() - built) * 1000)) }
        flights = [:]
        if phase == .entering { phase = .resting }
        refresh(all: false)   // the document is the same: only new tiles, and the Clear and Tinted renders that moved
        if fit, animate || phase != .resting {
            animateCamera(to: fitCamera(plan.bounds))
        } else if fit {
            cameraFlight = nil
            (zoom, origin) = fitCamera(plan.bounds)
            settings.zoomReadout.update(zoom)
            settings.zoomReadout.update(fitted: true)
        }
        place()
        if animate { startLink() }
    }

    // MARK: Camera

    private func view(_ r: CGRect, camera: Camera? = nil) -> CGRect {
        let (z, o) = camera ?? (zoom, origin)
        return CGRect(x: o.x + r.minX * z, y: o.y + r.minY * z, width: r.width * z, height: r.height * z)
    }

    private func view(_ key: PreviewTileKey) -> CGRect {
        plan.tiles.first { $0.key == key }.map { view($0.rect) } ?? .zero
    }

    private func fitCamera(_ r: CGRect) -> (CGFloat, CGPoint) {
        let area = clearArea
        guard r.width > 0, r.height > 0 else { return (1, area.origin) }
        // As wide as the view lets the boards be (no larger than their own size: they were made for it), their top
        // at the top when they are taller than the view, to scroll down through.
        let z = min(1, area.width / r.width)
        let y = r.height * z > area.height ? area.minY - r.minY * z : area.midY - r.midY * z
        return (z, CGPoint(x: area.midX - r.midX * z, y: y))
    }

    private func zoom(by factor: CGFloat, at point: CGPoint) {
        let z = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, zoom * factor))
        let world = CGPoint(x: (point.x - origin.x) / zoom, y: (point.y - origin.y) / zoom)
        settings.zoomReadout.update(fitted: false)
        zoom = z
        origin = CGPoint(x: point.x - world.x * z, y: point.y - world.y * z)
        cameraMoved()
    }

    /// The Clear and Tinted renders on screen drawn again over what is now behind them (see the renderer's `follow`).
    private var spent: (follow: Double, install: Double, n: Int) = (0, 0, 0)

    private func followStills() {
        guard let store, !backdropIsUniform else { return }
        let currentCamera = (zoom, origin)
        if let last = lastFollowedCamera, last.zoom == currentCamera.0, last.origin == currentCamera.1 { return }
        lastFollowedCamera = currentCamera
        let requested = CFAbsoluteTimeGetCurrent()
        defer { spent.follow += (CFAbsoluteTimeGetCurrent() - requested) * 1000 }
        // (not the sizes in the large places dimmed in their slots: drawn again once the canvas stops)
        let shown = plan.tiles.filter { t in !t.key.ghost && placed[t.key].map { $0.fallback && $0.ready && !$0.stale } == true && view(t.rect).intersects(bounds) }
        guard !shown.isEmpty else {
            if following { following = false; followRevision = UUID() }
            return
        }
        following = true
        let rects = Dictionary(uniqueKeysWithValues: shown.map { ($0.key, view($0.rect)) })
        let revision = followRevision
        let backdrops = rects.reduce(into: [PreviewTileKey: IconBackdrop]()) {
            $0[$1.key] = iconBackdrop(for: $1.key, at: $1.value)
        }
        let backing = window?.backingScaleFactor ?? 2
        let blocks = Dictionary(shown.compactMap { t -> (PreviewTileKey, Int)? in
            guard let p = placed[t.key] else { return nil }
            let n = Self.desiredBlocks(points: p.points > 0 ? p.points : t.key.points, pad: p.pad, width: rects[t.key]?.width ?? 0,
                                       imageWidth: p.image?.width ?? Int(t.key.pixels), scale: backing)
            return n >= 2 ? (t.key, n) : nil
        }, uniquingKeysWith: { a, _ in a })
        renderer.follow(store.document, revision: revision, tiles: shown.map(\.key), backdrops: backdrops, blocks: blocks) { [weak self] batch in
            guard let self, self.followRevision == revision, self.phase != .leaving else { return }
            let began = CFAbsoluteTimeGetCurrent()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            var deferred: [(PreviewTileKey, PreviewTileContent, PreviewSquares?)] = []
            for (key, content, squares) in batch {
                guard self.placed[key]?.fallback == true else { continue }
                self.pending.remove(key)
                self.arrivals.removeAll { $0.key == key }
                self.followedRects[key] = rects[key]
                if Self.followTiming {
                    print(String(format: "preview applied: %.6f %@ age %.1f ms", CFAbsoluteTimeGetCurrent(),
                                 key.appearance.rawValue, (CFAbsoluteTimeGetCurrent() - requested) * 1000))
                }
                if case .image(let image, let surface, let pad) = content, var p = self.placed[key], !p.stale, p.pad == pad {
                    p.layer.contents = squares?.contents ?? surface ?? image
                    p.layer.magnificationFilter = squares != nil ? .linear : .nearest
                    p.image = image
                    p.surface = surface
                    p.blocks = squares?.n ?? 0
                    self.placed[key] = p
                } else {
                    deferred.append((key, content, squares))
                }
                self.spent.n += 1
            }
            self.displayedCamera = currentCamera
            self.following = currentCamera != (self.zoom, self.origin)
            for (key, content, squares) in deferred { self.install(key, content, squares: squares) }
            self.spent.install += (CFAbsoluteTimeGetCurrent() - began) * 1000
            self.place(cameraCommit: true)
            if self.liveCatchUpNeeded { self.startLink() }
            CATransaction.commit()
        }
    }

    private func cameraMoved() {
        cameraDirty = true
        startLink()
        settleWork?.cancel()
        guard !backdropIsUniform, placed.values.contains(where: \.fallback) else { return }
        // Multiple wheel events can land in a single refresh. The display link
        // samples the accumulated camera before placing any layer.
        // Dimmed slot copies (and any tile whose last follow missed the final stop) catch up once motion rests.
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.phase == .resting, !self.gliding else { return }
            self.refresh(all: false, afterMotion: true)
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func animateCamera(to target: (CGFloat, CGPoint)) {
        // (The toolbar's zoom menu says Fit while the camera goes where Fit puts it.)
        let fit = fitCamera(plan.bounds)
        settings.zoomReadout.update(fitted: abs(target.0 - fit.0) < 0.0005 && abs(target.1.x - fit.1.x) < 0.5 && abs(target.1.y - fit.1.y) < 0.5)
        cameraFlight = ((zoom, origin), target, CACurrentMediaTime())
        startLink()
    }

    private func perform(_ command: PreviewCommand) {
        guard phase != .leaving else { return }
        let area = clearArea, middle = CGPoint(x: area.midX, y: area.midY)
        func zoomed(_ z: CGFloat) -> (CGFloat, CGPoint) {
            let z = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, z))
            let world = CGPoint(x: (middle.x - origin.x) / zoom, y: (middle.y - origin.y) / zoom)
            return (z, CGPoint(x: middle.x - world.x * z, y: middle.y - world.y * z))
        }
        switch command {
        case .zoomIn: animateCamera(to: zoomed(Self.step(zoom, up: true)))
        case .zoomOut: animateCamera(to: zoomed(Self.step(zoom, up: false)))
        case .actualSize: animateCamera(to: zoomed(1))
        case .zoomTo(let z): animateCamera(to: zoomed(CGFloat(z)))
        case .fit: animateCamera(to: fitCamera(plan.bounds))
        case .focus(let d): if let r = plan.blocks[d] { animateCamera(to: fitCamera(r.insetBy(dx: -20, dy: -20))) }
        }
    }

    /// The next zoom step: powers of two, and the halves between them.
    static func step(_ z: CGFloat, up: Bool) -> CGFloat {
        let steps: [CGFloat] = [0.04, 0.0625, 0.125, 0.1875, 0.25, 0.375, 0.5, 0.75, 1, 1.5, 2, 3, 4, 6, 8, 12, 16, 24]
        return up ? (steps.first { $0 > z * 1.01 } ?? steps.last!) : (steps.last { $0 < z / 1.01 } ?? steps.first!)
    }

    // MARK: Events

    override func scrollWheel(with event: NSEvent) {
        guard phase == .resting else { return }
        cameraFlight = nil
        let at = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) || !event.hasPreciseScrollingDeltas {
            zoom(by: exp(event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.08)), at: at)
        } else {
            origin.x += event.scrollingDeltaX
            origin.y += event.scrollingDeltaY
            cameraMoved()
        }
    }

    override func magnify(with event: NSEvent) {
        guard phase == .resting else { return }
        cameraFlight = nil
        zoom(by: 1 + event.magnification, at: convert(event.locationInWindow, from: nil))
    }

    private var dragFrom: CGPoint?
    private var downAt: CGPoint?   // a click (not a drag) picks the size under it

    /// The waterfall slot at a point: its column, label included (a 16 pt icon is a few points wide).
    private func slot(at p: CGPoint) -> PreviewLayout.Slot? {
        plan.slots.first { view($0.column).insetBy(dx: -2, dy: -4).contains(p) }
    }

    /// Another size in the large place (nil: the largest): every board swaps it in at once (see Move).
    private func pick(_ points: Double?) {
        let largest = store.map { settings.shown(for: $0.document.platform) }?.device.sizes.first
        let wanted = points == largest ? nil : points
        if settings.hero != wanted { settings.hero = wanted }
    }

    override func keyDown(with event: NSEvent) {
        guard phase == .resting, let store else { return super.keyDown(with: event) }
        let (device, _, hero) = settings.shown(for: store.document.platform)
        let i = device.sizes.firstIndex(of: hero) ?? 0
        switch event.keyCode {
        case 53 where settings.hero != nil: pick(nil)                                  // Esc: back to the largest
        case 123 where i > 0: pick(device.sizes[i - 1])                                 // ←: the next larger
        case 124 where i + 1 < device.sizes.count: pick(device.sizes[i + 1])            // →: the next smaller
        default: super.keyDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard phase == .resting else { return }
        let at = convert(event.locationInWindow, from: nil)
        window?.makeFirstResponder(self)
        if event.clickCount == 2, settings.hero != nil, plan.tiles.contains(where: { $0.row == 0 && view($0.rect).contains(at) }) {
            pick(nil)   // a large icon double-clicked: the largest back in its place
            return
        }
        if event.clickCount == 2, slot(at: at) != nil { return }   // (the first click picked it)
        if event.clickCount == 2 {
            // Twice as close (Option: half), about the point clicked.
            let z = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, zoom * (event.modifierFlags.contains(.option) ? 0.5 : 2)))
            let world = CGPoint(x: (at.x - origin.x) / zoom, y: (at.y - origin.y) / zoom)
            animateCamera(to: (z, CGPoint(x: at.x - world.x * z, y: at.y - world.y * z)))
            return
        }
        cameraFlight = nil
        dragFrom = at
        downAt = at
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let from = dragFrom else { return }
        let at = convert(event.locationInWindow, from: nil)
        if let d = downAt, hypot(at.x - d.x, at.y - d.y) > 3 { downAt = nil }
        origin.x += at.x - from.x
        origin.y += at.y - from.y
        dragFrom = at
        cameraMoved()
    }

    override func mouseUp(with event: NSEvent) {
        if dragFrom != nil { NSCursor.pop() }
        dragFrom = nil
        if let d = downAt, let s = slot(at: d) { pick(s.points) }
        downAt = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let at = convert(event.locationInWindow, from: nil)
        guard phase == .resting, let t = plan.tiles.first(where: { view($0.rect).contains(at) }) else { return nil }
        let menu = NSMenu()
        let pixels = Int(t.key.pixels)
        menu.addItem(withTitle: "\(t.key.device.title) · \(t.key.appearance.title) · \(Self.points(t.key.points)) @\(t.key.scale)x (\(pixels) × \(pixels) px)", action: nil, keyEquivalent: "").isEnabled = false
        let show = NSMenuItem(title: "Show \(t.key.appearance.title) in Canvas", action: #selector(showInCanvas(_:)), keyEquivalent: "")
        show.target = self
        show.representedObject = t.key.appearance.rawValue
        menu.addItem(show)
        return menu
    }

    @objc private func showInCanvas(_ item: NSMenuItem) {
        guard let store, let raw = item.representedObject as? String, let a = Appearance(rawValue: raw) else { return }
        store.document.appearance = a
        store.togglePreviewGrid()
    }

    private static func points(_ s: Double) -> String { s == s.rounded() ? "\(Int(s)) pt" : String(format: "%.1f pt", s) }

    // MARK: Placing

    override func layout() {
        super.layout()
        guard phaseStart > 0 else { return }
        makeBackdrops()
        // The boards made for the view's room again when it changes (the window resized, a sidebar shown or hidden).
        if phase == .resting, abs(clearArea.width - plan.area.width) > 0.5 || abs(clearArea.height - plan.area.height) > 0.5 {
            relayout(fit: true)
            return
        }
        place()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        shownKey = ""
        needsLayout = true
    }

    /// The backdrop as the window shows it, at the view's pixels (with a margin around the view on picture backdrops, so
    /// tiles crossing the window's edge still cut their piece with zero-copy `CGImage.cropping`). Card materials are
    /// blurred lazily when Cards is turned on.
    private func makeBackdrops() {
        guard let store, bounds.width >= 1, bounds.height >= 1 else { return }
        let scale = window?.backingScaleFactor ?? 2
        let uniform = store.backdropKind == .solid
        let key = uniform ? "solid \(store.backdropColor)" : "\(bounds.size) \(scale) \(store.backdropKind) \(store.backdropColor) \(store.backdropURL?.path ?? "")"
        guard key != shownKey else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for l in [backLayer, lightMaterial, darkMaterial, lightMask, darkMask] where l.frame != bounds { l.frame = bounds }
            CATransaction.commit()
            if settings.cards || cardsFade.from > 0 || cardsFade.to > 0 { ensureMaterials() }
            return
        }
        shownKey = key
        let padPt: CGFloat = uniform ? 0 : Self.backdropMargin
        shownPad = padPt
        let w = uniform ? 64 : Int((bounds.width * scale).rounded())
        let h = uniform ? 64 : Int((bounds.height * scale).rounded())
        let padPx = uniform ? 0 : Int((padPt * scale).rounded())
        let totalW = w + 2 * padPx, totalH = h + 2 * padPx
        let unitRect = padPx > 0
            ? CGRect(x: CGFloat(padPx) / CGFloat(totalW), y: CGFloat(padPx) / CGFloat(totalH),
                     width: CGFloat(w) / CGFloat(totalW), height: CGFloat(h) / CGFloat(totalH))
            : CGRect(x: 0, y: 0, width: 1, height: 1)
        if let kept = renderer.shownBackdrop, kept.key == key {
            shownPad = kept.pad
            shownLight = kept.light
            shownDark = kept.dark
            (materialLight, materialDark) = kept.materials
        } else {
            shownLight = drawBackdrop(dark: false, width: w, height: h, padPx: padPx)
            shownDark = nil
            materialLight = nil
            materialDark = nil
            renderer.shownBackdrop = (key, padPt, shownLight, nil, (nil, nil))
        }
        if settings.cards || cardsFade.from > 0 || cardsFade.to > 0 { ensureMaterials() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [backLayer, lightMaterial, darkMaterial, lightMask, darkMask] { l.frame = bounds }
        for l in [backLayer, lightMaterial, darkMaterial] { l.contentsRect = unitRect }
        backLayer.contents = shownLight
        lightMaterial.contents = materialLight
        darkMaterial.contents = materialDark
        CATransaction.commit()
        for k in placed.keys { placed[k]?.shownRect = .null; placed[k]?.backdropToken = "" }
    }

    private func drawBackdrop(dark: Bool, width w: Int, height h: Int, padPx: Int) -> CGImage? {
        guard let store else { return nil }
        func picture(dark: Bool) -> CGImage? {
            guard store.backdropKind == .picture, let url = store.backdropURL else { return nil }
            let name = url.path + (dark ? " dark" : "")
            if let known = pictures[name] { return known }
            if let shown = store.backdrop, shown.url == url, !shown.dynamic || store.document.appearance.isDark == dark {
                pictures[name] = shown.image
                return shown.image
            }
            let loaded = BackdropPicture.load(url, dark: dark)?.image
            pictures[name] = loaded
            return loaded
        }
        let totalW = w + 2 * padPx, totalH = h + 2 * padPx
        // (BGRA, the system's own order: pieces of it are handed to the live tiles as they move, and an RGBA piece
        // had its channels swapped every time.)
        guard let ctx = CGContext(data: nil, width: totalW, height: totalH, bitsPerComponent: 8, bytesPerRow: 0, space: Rasterizer.sRGB,
                                  bitmapInfo: Rasterizer.bgra) else { return nil }
        ctx.interpolationQuality = .high
        let all = CGRect(x: 0, y: 0, width: totalW, height: totalH)
        let inner = CGRect(x: padPx, y: padPx, width: w, height: h)
        switch store.backdropKind {
        case .solid:
            ctx.setFillColor(store.backdropColor.cgColor)
            ctx.fill(all)
        case .picture:
            ctx.setFillColor(CanvasNSView.stageColor(store))
            ctx.fill(all)
            if let p = picture(dark: dark) ?? picture(dark: !dark) {
                ctx.saveGState()
                ctx.clip(to: inner)
                ctx.draw(p, in: BackdropPicture.fill(CGSize(width: p.width, height: p.height), in: inner))
                ctx.restoreGState()
            }
        }
        if dark {   // dimmed, as a dark appearance dims what is behind
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.42))
            ctx.fill(all)
        }
        return ctx.makeImage()
    }

    private func ensureMaterials() {
        guard materialLight == nil || materialDark == nil, let store, bounds.width >= 1, bounds.height >= 1 else { return }
        let scale = window?.backingScaleFactor ?? 2
        let uniform = store.backdropKind == .solid
        let w = uniform ? 64 : Int((bounds.width * scale).rounded())
        let h = uniform ? 64 : Int((bounds.height * scale).rounded())
        let padPx = uniform ? 0 : Int((shownPad * scale).rounded())
        if shownLight == nil { shownLight = drawBackdrop(dark: false, width: w, height: h, padPx: padPx) }
        if shownDark == nil { shownDark = drawBackdrop(dark: true, width: w, height: h, padPx: padPx) }
        if materialLight == nil { materialLight = Self.material(shownLight, dark: false, scale: uniform ? 1 : scale) }
        if materialDark == nil { materialDark = Self.material(shownDark, dark: true, scale: uniform ? 1 : scale) }
        renderer.shownBackdrop = (shownKey, shownPad, shownLight, shownDark, (materialLight, materialDark))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lightMaterial.contents = materialLight
        darkMaterial.contents = materialDark
        CATransaction.commit()
    }

    private static let imaging = CIContext(options: [.cacheIntermediates: false])

    /// Copies `image`'s 64-bit half-float pixels directly into `surface`, replicating each pixel into an `n × n` square.
    fileprivate static func fillBlocks(_ image: CGImage, data: CFData, n: Int, into surface: IOSurface) {
        let w = image.width, h = image.height, outRowBytes = w * n * 8
        let srcBase = CFDataGetBytePtr(data)!, srcStride = image.bytesPerRow
        surface.lock(options: [], seed: nil)
        let dstBase = surface.baseAddress, dstStride = surface.bytesPerRow
        func fillRow(_ y: Int) {
            let srcRow = UnsafeRawPointer(srcBase + y * srcStride)
            let firstPtr = dstBase + (y * n) * dstStride
            let row0 = firstPtr.assumingMemoryBound(to: UInt64.self)
            var out = 0
            for x in 0..<w {
                let px = srcRow.loadUnaligned(fromByteOffset: x * 8, as: UInt64.self)
                for _ in 0..<n { row0[out] = px; out += 1 }
            }
            for dy in 1..<n { memcpy(firstPtr + dy * dstStride, firstPtr, outRowBytes) }
        }
        if w * n * h * n >= 512 * 512 && h >= 16 {
            let chunks = min(8, h), per = (h + chunks - 1) / chunks
            DispatchQueue.concurrentPerform(iterations: chunks) { c in
                let y0 = c * per, y1 = min(h, y0 + per)
                if y0 < y1 { for y in y0..<y1 { fillRow(y) } }
            }
        } else {
            for y in 0..<h { fillRow(y) }
        }
        surface.unlock(options: [], seed: nil)
    }

    fileprivate static func makeSquares(_ image: CGImage, _ n: Int, pool: BlockSurfacePool) -> PreviewSquares? {
        if let surface = pool.make(image, n) { return PreviewSquares(contents: surface, n: n) }
        return blocks(image, n).map { PreviewSquares(contents: $0, n: n) }
    }

    /// `image` with each pixel a square of n × n (fallback and check reference).
    static func blocks(_ image: CGImage, _ n: Int) -> CGImage? {
        let w = image.width * n, h = image.height * n
        // In the render's own format and colour space (drawn into another, every pixel was converted), else in its
        // colour space where a bitmap of 8-bit components can be (not an extended one).
        func context(_ space: CGColorSpace) -> CGContext? {
            CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: Rasterizer.bgra)
        }
        let same = image.colorSpace.flatMap { space in
            CGContext(data: nil, width: w, height: h, bitsPerComponent: image.bitsPerComponent, bytesPerRow: 0, space: space, bitmapInfo: image.bitmapInfo.rawValue)
        }
        guard let ctx = same ?? image.colorSpace.flatMap({ $0.model == .rgb ? context($0) : nil }) ?? context(Rasterizer.sRGB) else {
            if LaunchEnvironment.values["VITRO_PREVIEWLOG"] != nil { print("preview: no bitmap for \(w) × \(h), \(String(describing: image.colorSpace))") }
            return nil
        }
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// A card's material over `image` (the backdrop at the view's pixels): blurred, as a window's material blurs what
    /// is behind it, its colours livelier, and lightened (or, a dark board's, darkened further).
    private static func material(_ image: CGImage?, dark: Bool, scale: CGFloat) -> CGImage? {
        guard let image else { return nil }
        let source = CIImage(cgImage: image), all = source.extent
        let blurred = source.clampedToExtent().applyingGaussianBlur(sigma: 22 * scale).cropped(to: all)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.4])
        let tint = CIImage(color: dark ? CIColor(red: 0.09, green: 0.09, blue: 0.1, alpha: 0.45) : CIColor(red: 0.98, green: 0.98, blue: 0.99, alpha: 0.62)).cropped(to: all)
        return imaging.createCGImage(tint.composited(over: blurred), from: all, format: .RGBA8, colorSpace: Rasterizer.sRGB)
    }

    /// A piece of `image` (a backdrop at the view's pixels), `r` in view points, and where it lies.
    private func backdropCrop(_ r: CGRect, of image: CGImage?) -> (CGImage, CGRect)? {
        guard let image else { return nil }
        if backdropIsUniform { return (image, r) }
        let totalWidth = bounds.width + 2 * shownPad
        let scale = CGFloat(image.width) / max(totalWidth, 1)
        let sr = r.offsetBy(dx: shownPad, dy: shownPad)
        let px = CGRect(x: sr.minX * scale, y: sr.minY * scale, width: sr.width * scale, height: sr.height * scale)
            .integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !px.isNull, px.width >= 1, px.height >= 1, let crop = image.cropping(to: px) else { return nil }
        return (crop, CGRect(x: px.minX / scale - shownPad, y: px.minY / scale - shownPad, width: px.width / scale, height: px.height / scale))
    }

    /// What lies behind `r` (view points), all of it, for a live tile's plate: the pre-padded picture backdrop lets
    /// tiles crossing the view's edge still cut their piece with zero-copy `CGImage.cropping`.
    private func backdropPiece(_ r: CGRect, of image: CGImage?) -> (CGImage, CGRect)? {
        guard let image else { return nil }
        if backdropIsUniform { return (image, r) }
        let totalWidth = bounds.width + 2 * shownPad
        let scale = CGFloat(image.width) / max(totalWidth, 1)
        let sr = r.offsetBy(dx: shownPad, dy: shownPad)
        let px = CGRect(x: sr.minX * scale, y: sr.minY * scale, width: sr.width * scale, height: sr.height * scale).integral
        let imgBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        if imgBounds.contains(px), px.width >= 1, px.height >= 1, let crop = image.cropping(to: px) {
            return (crop, CGRect(x: px.minX / scale - shownPad, y: px.minY / scale - shownPad, width: px.width / scale, height: px.height / scale))
        }
        let standIn = store.map { CanvasNSView.stageColor($0) } ?? CGColor(gray: 0.5, alpha: 1)
        guard let (piece, pr) = BackdropPicture.piece(of: image, viewWidth: totalWidth, rect: sr, standIn: standIn) else { return nil }
        return (piece, pr.offsetBy(dx: -shownPad, dy: -shownPad))
    }

    /// Where a tile is now, in view points, and how opaque.
    private func now(_ t: PreviewLayout.Tile, at time: CFTimeInterval) -> (CGRect, Float) {
        let rest = view(t.rect, camera: displayedCamera)
        if phase == .resting, let m = moves[t.key] {
            let e = time - moveStart - m.delay
            if m.appears { return (rest, Float(ease(e / 0.25))) }
            return (view(Self.mix(m.from, t.rect, Self.spring(e, response: Self.moveResponse))), 1)
        }
        guard phase != .resting, let f = flights[t.key] else { return (rest, 1) }
        let elapsed = time - phaseStart
        let s = Self.spring(elapsed - f.delay, response: f.response)
        let to = phase == .entering ? rest : f.to
        let r = CGRect(x: f.from.minX + (to.minX - f.from.minX) * s, y: f.from.minY + (to.minY - f.from.minY) * s,
                       width: f.from.width + (to.width - f.from.width) * s, height: f.from.height + (to.height - f.from.height) * s)
        let fp = f.fade.duration > 0 ? min(1, max(0, (elapsed - f.fade.delay) / f.fade.duration)) : 1
        return (r, f.fade.from + (f.fade.to - f.fade.from) * Float(fp))
    }

    private static func mix(_ a: CGRect, _ b: CGRect, _ s: Double) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * s, y: a.minY + (b.minY - a.minY) * s,
               width: a.width + (b.width - a.width) * s, height: a.height + (b.height - a.height) * s)
    }

    /// Where a board is now (canvas points at zoom 1): gliding with its tiles.
    private func boardNow(_ b: PreviewLayout.Board, at time: CFTimeInterval) -> CGRect {
        guard phase == .resting, let m = boardMoves[b.appearance] else { return b.rect }
        return Self.mix(m.from, b.rect, Self.spring(time - moveStart - m.delay, response: Self.moveResponse))
    }

    /// A spring's progress (response in seconds, damping 0.86), 0 before it starts.
    private static func spring(_ t: Double, response: Double) -> Double {
        guard t > 0 else { return 0 }
        let zeta = 0.86, omega = 2 * Double.pi / response
        let wd = omega * sqrt(1 - zeta * zeta)
        return 1 - exp(-zeta * omega * t) * (cos(wd * t) + zeta * omega / wd * sin(wd * t))
    }

    /// The rounded square's corner radius, as a fraction of its side (the canvas's morph uses the same).
    private static let squircle = 0.225
    /// The canvas's morph's curve (a cubic Bézier, 0.32 0 0.2 1): x solved by Newton's method, then y.
    private static func morphEase(_ t: Double) -> Double {
        guard t > 0 else { return 0 }
        guard t < 1 else { return 1 }
        func bez(_ s: Double, _ p1: Double, _ p2: Double) -> Double { 3 * (1 - s) * (1 - s) * s * p1 + 3 * (1 - s) * s * s * p2 + s * s * s }
        var s = t
        for _ in 0..<6 {
            let x = bez(s, 0.32, 0.2) - t
            let d = 3 * (1 - s) * (1 - s) * 0.32 + 6 * (1 - s) * s * (0.2 - 0.32) + 3 * s * s * (1 - 0.2)
            if abs(d) < 1e-6 { break }
            s = min(1, max(0, s - x / d))
        }
        return bez(s, 0, 1)
    }

    /// A watch icon's circle over its artwork (its canvas, 1088, over the others', 1024; the canvas's morph the same).
    private static let circleOverArt = 1088.0 / 1024
    static let outlineName = "vitro.morphOutline"

    /// Where the morph's outline goes: a live tile's layer is already cut to its icon's shape by its own mask (its
    /// glass plate draws the backdrop it was handed, 8 % past the tile on each side), so the outline cuts that mask.
    /// Put in its place, and taken away after, it left the plate's backdrop square showing around the icon, over the
    /// tiles under it.
    static func outlineHost(_ layer: CALayer) -> CALayer {
        if let own = layer.mask, own.name != outlineName { return own }
        return layer
    }

    /// The morph's outline taken away, the tile's own mask (a live tile's) kept.
    static func uncut(_ layer: CALayer) {
        let host = outlineHost(layer)
        if host.mask?.name == outlineName { host.mask = nil }
    }

    /// A tile's layer in the morph: drawn so its artwork fills `art` (a circle's tile is its circle, 6 % past its
    /// artwork), and cut to the outline about the same centre, its corners a fraction of its side (four lines and
    /// four curves, a circle at a half).
    static func cut(_ layer: CALayer, points: Double, pad: Double, circle: Bool, outline o: (art: CGRect, side: CGFloat, radius: Double)) {
        let shape = o.art.width * (circle ? circleOverArt : 1), k = shape / points
        layer.position = CGPoint(x: o.art.midX - (points / 2 + pad) * k, y: o.art.midY - (points / 2 + pad) * k)
        layer.transform = CATransform3DMakeScale(k, k, 1)
        let host = outlineHost(layer)
        let mask = host.mask as? CAShapeLayer ?? {
            let m = CAShapeLayer()
            m.name = outlineName
            m.fillColor = CGColor(gray: 0, alpha: 1)
            host.mask = m
            return m
        }()
        mask.frame = host.bounds
        let side = o.side / k, mid = pad + points / 2
        let r = CGRect(x: mid - side / 2, y: mid - side / 2, width: side, height: side), radius = side * o.radius, c = radius * 0.5523
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.minX + radius, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - radius, y: r.minY))
        p.addCurve(to: CGPoint(x: r.maxX, y: r.minY + radius), control1: CGPoint(x: r.maxX - radius + c, y: r.minY), control2: CGPoint(x: r.maxX, y: r.minY + radius - c))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - radius))
        p.addCurve(to: CGPoint(x: r.maxX - radius, y: r.maxY), control1: CGPoint(x: r.maxX, y: r.maxY - radius + c), control2: CGPoint(x: r.maxX - radius + c, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + radius, y: r.maxY))
        p.addCurve(to: CGPoint(x: r.minX, y: r.maxY - radius), control1: CGPoint(x: r.minX + radius - c, y: r.maxY), control2: CGPoint(x: r.minX, y: r.maxY - radius + c))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + radius))
        p.addCurve(to: CGPoint(x: r.minX + radius, y: r.minY), control1: CGPoint(x: r.minX, y: r.minY + radius - c), control2: CGPoint(x: r.minX + radius - c, y: r.minY))
        p.closeSubpath()
        mask.path = p
    }

    private func place(at time: CFTimeInterval = CACurrentMediaTime(), cameraCommit: Bool = false) {
        // Nothing before the entering animation starts: laid out first, with no start time yet the backdrop came out
        // fully faded in, over the canvas's icon, before the canvas's picture was up (a frame with no icon at all).
        guard phaseStart > 0 else { return }
        if !following { displayedCamera = (zoom, origin) }
        let started = CFAbsoluteTimeGetCurrent()
        let elapsed = time - phaseStart
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The backdrop and the labels.
        var labels: Double
        switch phase {
        case .entering:
            // At once: it is the canvas's own backdrop, fixed to the window as there, so it only covers the canvas's
            // icon (faded in, that icon stayed behind the flying one as a ghost for 0.15 s).
            backLayer.opacity = 1
            labels = ease((elapsed - 0.25) / 0.25)
        case .resting:
            backLayer.opacity = 1
            labels = 1   // (they move with their boards; new ones fade in: placeChips)
        case .leaving:
            labels = 1 - ease(elapsed / 0.12)
            backLayer.opacity = Float(1 - ease((elapsed - Self.flight) / 0.12))
        }
        // Keep the overlay in layout at zero opacity. Each incoming board gets its real labels
        // and frames on its own tick, before the shared fade begins at 250 ms.
        if overlay.alphaValue != labels { overlay.alphaValue = labels }
        // The boards come with the tiles, and go first; the cards as Background has them.
        let boardsShown: Float = phase == .entering ? Float(ease((elapsed - 0.2) / 0.25)) : phase == .leaving ? Float(1 - ease(elapsed / 0.12)) : 1
        let cards = cardsLevel(at: time)
        lightMaterial.opacity = min(backLayer.opacity, boardsShown) * Float(cards)
        darkMaterial.opacity = lightMaterial.opacity
        cardHost.opacity = boardsShown
        // A hidden material does not need a moving mask. The first nonzero
        // frame of a cards transition places every cut at the current camera.
        for b in plan.boards where cards > 0 {
            let r = view(boardNow(b, at: time), camera: displayedCamera), radius = min(22, 22 * displayedCamera.zoom)
            if let cut = cutLayers[b.appearance] { cut.frame = r; cut.cornerRadius = radius }
        }
        var updated = 0
        var waterfallUpdates = 0
        liveCatchUpNeeded = false
        let paceWaterfallCatchUp = !cameraCommit && !following && !cameraDirty && bench == nil && cameraFlight == nil && phase == .resting
        let uniformBackdrop = backdropIsUniform
        // During a pan, refreshing a live tile beyond the clipped window
        // wastes a synchronous plate draw. Keep the margin for flying icons.
        let visible = cameraCommit && phase == .resting && !gliding ? bounds : bounds.insetBy(dx: -40, dy: -40)
        for t in plan.tiles {
            guard var p = placed[t.key] else { continue }
            let (r, opacity) = now(t, at: time)
            let points = p.points > 0 ? p.points : t.key.points
            let k = r.width / points   // its layer is its size's points (the large place magnifies it)
            let pad = p.pad * k
            let shows = p.ready && opacity > 0.001 && r.insetBy(dx: -pad, dy: -pad).intersects(visible)
            // The size in the large place, dimmed in its slot; a tile's own coming in over the one it took over.
            // (The fade itself is the window server's: `runFade`.)
            if let f = p.fade, time - f.start > Self.crossfade + Self.fadeSlack { p.fade = nil }
            // (Morphing: the new icon whole at once; the old, under it, fades where it reaches past it. With the new
            // one half there, the old's rim showed through it beside its own: the edge doubled.)
            if shapeMorphs[t.key] != nil { p.fade = nil }
            let morph = shapeMorphs[t.key]
            // The morph now: the artwork's square (view points) both icons are drawn to (a watch's circle is 6 % larger
            // than its artwork: at one size, the two showed their artwork 6 % apart, doubled), and the outline's side
            // and corner radius (a fraction of its side).
            var outline: (art: CGRect, side: CGFloat, radius: Double)?
            if let m = morph {
                let u = Self.morphEase((time - m.start) / Self.shapeMorph)
                if u >= 1 || !shows {
                    shapeMorphs[t.key] = nil
                    Self.uncut(p.layer)
                } else {
                    let toCircle = !m.fromCircle
                    func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * u }
                    let art = r.width * mix(m.fromCircle ? 1 / Self.circleOverArt : 1, toCircle ? 1 / Self.circleOverArt : 1)
                    let round = mix(m.fromCircle ? 1 : 0, toCircle ? 1 : 0)
                    outline = (CGRect(x: r.midX - art / 2, y: r.midY - art / 2, width: art, height: art),
                               art * (1 + (Self.circleOverArt - 1) * round), mix(m.fromCircle ? 0.5 : Self.squircle, toCircle ? 0.5 : Self.squircle))
                }
            }
            for l in leaving[t.key] ?? [] {
                if morph == nil ? time - l.start > Self.crossfade + Self.fadeSlack : outline == nil || !shows {
                    Self.uncut(l.layer)   // (a live tile's layer is kept, and may be shown again)
                    l.layer.removeFromSuperlayer()
                    leaving[t.key]!.removeAll { $0.layer === l.layer }
                } else {
                    let lk = r.width / l.points, lp = l.pad * lk
                    l.layer.isHidden = false
                    if let m = morph {   // fading as the canvas's morph's old one does (ease-in, over 80 % of it)
                        let g = min(1, max(0, (time - m.start) / (Self.shapeMorph * 0.8)))
                        l.layer.opacity = opacity * Float((l.fade?.at(time) ?? 1) * (1 - g * g * g))
                    } else {
                        l.layer.opacity = t.key.ghost || l.fade?.to == 0 ? 0 : opacity   // (once faded)
                    }
                    l.layer.position = CGPoint(x: r.minX - lp, y: r.minY - lp)
                    l.layer.transform = CATransform3DMakeScale(lk, lk, 1)
                    if let o = outline, let m = morph { Self.cut(l.layer, points: l.points, pad: l.pad, circle: m.fromCircle, outline: o) }
                }
            }
            p.layer.isHidden = !shows
            p.layer.opacity = opacity * (t.key.ghost ? 0.3 : 1)
            if shows {
                p.layer.position = CGPoint(x: r.minX - pad, y: r.minY - pad)
                p.layer.transform = CATransform3DMakeScale(k, k, 1)
                // Magnified: its pixels first made squares of whole screen pixels in an IOSurface, the rest smoothed.
                let flying = phase != .resting || moves[t.key] != nil
                if let image = p.image, p.live == nil, !flying {
                    let n = Self.desiredBlocks(points: points, pad: p.pad, width: r.width, imageWidth: image.width, scale: window?.backingScaleFactor ?? 2)
                    if n != p.blocks {
                        p.blocks = n
                        let pool = p.blockPool ?? { let b = BlockSurfacePool(); p.blockPool = b; return b }()
                        let squares = n >= 2 ? Self.makeSquares(image, n, pool: pool) : nil
                        if squares == nil, p.surface == nil { p.surface = RenderEngine.surface(image) }
                        p.layer.contents = squares?.contents ?? p.surface ?? image
                        p.layer.magnificationFilter = squares != nil ? .linear : .nearest
                    }
                }
                // Gliding (a change of what the boards show), a live tile keeps what was behind it, and gets what is
                // behind it once it rests. On a solid backdrop, once handed its colour it needs nothing while moving.
                let tileGliding = phase == .resting && moves[t.key].map { !$0.appears } == true
                let at = phase == .entering ? view(t.rect) : r
                if let live = p.live, !tileGliding, phase != .leaving {
                    if uniformBackdrop {
                        let token = "\(shownKey)|\(settings.cards)|\(points)"
                        if p.backdropToken != token {
                            let m = at.width * 0.08, ak = at.width / points
                            if let (crop, c) = backdropPiece(at.insetBy(dx: -m, dy: -m), of: surface(t.key.appearance)) {
                                live.setBackdrop(crop, rect: CGRect(x: (c.minX - at.minX) / ak + p.pad, y: (c.minY - at.minY) / ak + p.pad,
                                                                    width: c.width / ak, height: c.height / ak))
                                p.movingThumbnail = false
                                p.backdropToken = token
                                updated += 1
                            }
                        }
                        p.shownRect = at
                    } else if (p.movingThumbnail && !cameraCommit)
                        || abs(at.minX - p.shownRect.minX) > 0.05 || abs(at.minY - p.shownRect.minY) > 0.05
                        || abs(at.width - p.shownRect.width) > 0.05 {
                        if paceWaterfallCatchUp && t.row > 0 && waterfallUpdates >= 10 {
                            liveCatchUpNeeded = true
                        } else {
                            let m = at.width * 0.08, ak = at.width / points
                            if let (crop, c) = backdropPiece(at.insetBy(dx: -m, dy: -m), of: surface(t.key.appearance)) {
                                // A 512 pt Mac thumbnail can occupy only 50 pt. At
                                // quarter scale or smaller a 1x plate still samples
                                // at least twice per screen pixel on a Retina display.
                                let moving = cameraCommit && t.row > 0 && t.key.device == .mac && t.key.scale == 2
                                    && points >= 256 && ak <= 0.25 && !flying
                                let rect = CGRect(x: (c.minX - at.minX) / ak + p.pad, y: (c.minY - at.minY) / ak + p.pad,
                                                  width: c.width / ak, height: c.height / ak)
                                live.setBackdrop(crop, rect: rect, movingThumbnail: moving)
                                p.movingThumbnail = moving
                                if moving { startLink() }
                                updated += 1
                                if t.row > 0 { waterfallUpdates += 1 }
                            }
                            p.shownRect = at
                        }
                    }
                }
            }
            placed[t.key] = p
            if shows, let o = outline, let m = morph { Self.cut(p.layer, points: points, pad: p.pad, circle: !m.fromCircle, outline: o) }
            if t.key == plan.anchor { placePicture(r, time: time) }
        }
        CATransaction.commit()
        if !heads.isEmpty { placeChips(time: time) }
        if var b = bench {
            b.times.append((CFAbsoluteTimeGetCurrent() - started) * 1000)
            b.gaps.append((time - b.last) * 1000)
            b.last = time
            bench = b
        }
        _ = updated
    }

    /// The canvas's picture over the canvas's tile: while it flies, until its own render is in (then crossfading).
    private func placePicture(_ r: CGRect, time: CFTimeInterval) {
        if phase == .leaving, pictureStale, store?.canvasFrameIsCurrent == true, let picture = canvasPictureContents {
            setPicture(picture)   // (the canvas's new frame came)
            pictureStale = false
        }
        pictureLayer.frame = r
        let elapsed = time - phaseStart
        switch phase {
        case .entering:
            if let ready = anchorReady, elapsed > Self.flight * 0.7 {
                pictureLayer.opacity = Float(1 - ease((time - max(ready, phaseStart + Self.flight * 0.7)) / 0.2))
            } else {
                pictureLayer.opacity = 1
            }
        case .resting:
            pictureLayer.opacity = placed[plan.anchor]?.ready == true ? 0 : 1
        case .leaving:
            pictureLayer.opacity = Float(ease((elapsed - 0.12) / 0.15))
        }
        pictureLayer.isHidden = pictureLayer.opacity < 0.001
    }

    private var chipState: (zoom: CGFloat, plan: Int, cards: Bool, count: Int)?

    /// How far a label made with the last change has come in: once the tiles have moved.
    private func chipShown(born: CFTimeInterval, at time: CFTimeInterval) -> CGFloat {
        born == 0 ? 1 : CGFloat(ease((time - max(born, moveStart) - 0.3) / 0.2))
    }

    private func chipsFading(at time: CFTimeInterval) -> Bool {
        heads.values.contains { chipShown(born: $0.born, at: time) < 1 }
    }

    /// The labels where their boards are: laid out at 1× in SwiftUI and scaled to the board by AppKit's bounds transform,
    /// so panning, camera flights and board glides never re-evaluate SwiftUI views or rebuild glass capsules.
    private func placeChips(time: CFTimeInterval) {
        let (zoom, origin) = displayedCamera
        let boundsOrigin = CGPoint(x: -origin.x, y: -origin.y)
        if overlay.bounds.origin != boundsOrigin { overlay.setBoundsOrigin(boundsOrigin) }
        let onCards = settings.cards
        let fading = chipsFading(at: time)
        let state = (zoom: zoom, plan: planCount, cards: onCards, count: heads.count)
        let layoutChanged = chipState.map { $0 != state } ?? true
        if !layoutChanged && !gliding && !fading { return }
        let s = max(0.05, min(1, zoom)), u = zoom / s   // u == 1 whenever zoom <= 1
        let px = Int((plan.hero * Double(plan.scale)).rounded())
        let pxText = "· \(px) px"
        let fullSpec = Self.textWidth(PreviewLayout.points(plan.hero), 1, .medium) + Self.textWidth("@\(plan.scale)x", 1, .regular)
            + Self.textWidth(pxText, 1, .regular) + 32
        var blockSlots: [[PreviewLayout.Slot]] = Array(repeating: [], count: plan.boards.count)
        for slot in plan.slots where slot.block < blockSlots.count { blockSlots[slot.block].append(slot) }
        for (i, b) in plan.boards.enumerated() {
            let a = b.appearance
            guard let head = heads[a] else { continue }
            let now = boardNow(b, at: time)
            let boxFrame = CGRect(x: now.minX * zoom - 40 * s, y: now.minY * zoom - 10 * s,
                                  width: now.width * zoom + 80 * s, height: now.height * zoom + 20 * s)
            let boxBounds = CGRect(x: -40, y: -10, width: now.width * u + 80, height: now.height * u + 20)
            if head.box.frame != boxFrame { head.box.frame = boxFrame }
            if head.box.bounds != boxBounds { head.box.bounds = boxBounds }

            let shown = chipShown(born: head.born, at: time)
            if head.box.alphaValue != shown { head.box.alphaValue = shown }
            guard layoutChanged || head.plan != planCount else { continue }
            // Give each board its own update on the same stagger as its icons.
            if head.plan != 0 && head.plan != planCount && gliding && time - moveStart < Double(i) * Self.stagger { continue }

            let hm = head.headerModel, pm = head.pillsModel
            let rollDigits = plan.boards.count == 1
            if hm.rollDigits != rollDigits { hm.rollDigits = rollDigits }
            if pm.rollDigits != rollDigits { pm.rollDigits = rollDigits }
            if hm.title.isEmpty {
                hm.title = a.title; hm.note = a.isMono
            } else if hm.title != a.title {
                withAnimation(.smooth(duration: 0.25)) { hm.title = a.title; hm.note = a.isMono }
            }
            if hm.cards != onCards { hm.cards = onCards }
            if hm.dark != a.isDark { hm.dark = a.isDark }

            let placeWidth = b.place.width * u
            let titleWidth = Self.textWidth(a.title, 1, .semibold, digits: false) + 22
            let info = a.isMono ? BoardHeader.info + 6 : 0
            let roomy = titleWidth + info + 8 + fullSpec <= placeWidth - 6

            let headerFrame = CGRect(x: (b.place.minX - b.rect.minX) * u - 2, y: (b.header - b.rect.minY) * u - 15,
                                     width: placeWidth + 4, height: 30)
            if head.header.frame != headerFrame { head.header.frame = headerFrame }
            let d = BoardHeader.info
            head.header.hot = a.isMono ? CGRect(x: 2 + titleWidth + 6, y: (30 - d) / 2, width: d, height: d).insetBy(dx: -2, dy: -2) : nil
            let hideHeader = s < 0.4
            if head.header.isHidden != hideHeader { head.header.isHidden = hideHeader }

            if pm.cards != onCards { pm.cards = onCards }
            if pm.dark != a.isDark { pm.dark = a.isDark }
            let pills = blockSlots[i].enumerated().map { n, slot in
                BoardPillsModel.Pill(id: n, points: slot.points, x: (slot.label.x - b.rect.minX) * u, y: (slot.label.y - b.rect.minY) * u, selected: slot.hero)
            }
            // A slot keeps its identity across devices. Transition the text and glass
            // once per plan, never for the first layout or a zoom/drag update.
            let roll = phase == .resting && hm.points != 0 && head.plan != planCount
            let visible = overlay.bounds
            if head.plan != planCount { heads[a]?.plan = planCount }
            let motion = Animation.spring(response: Self.moveResponse, dampingFraction: 0.86)
            // Animate the text and its enclosing glass in the same transaction.
            // A camera-only move must not start a spring or remeasure any text.
            if hm.points != plan.hero || hm.scale != plan.scale || hm.pixels != px || hm.showScale != roomy {
                let headerVisible = !hideHeader && head.box.convert(headerFrame, to: overlay).intersects(visible)
                withAnimation(roll && headerVisible ? motion : nil) {
                    hm.points = plan.hero
                    hm.scale = plan.scale
                    hm.pixels = px
                    hm.showScale = roomy
                }
            }
            let rowsVisible = s >= 0.55 && pills.contains { pill in
                let r = CGRect(x: pill.x - plan.label / 2, y: pill.y, width: plan.label, height: PreviewLayout.labelHeight)
                return head.box.convert(r, to: overlay).intersects(visible)
            }
            if pm.pills != pills || pm.pillWidth != plan.label {
                withAnimation(roll && rowsVisible ? motion : nil) {
                    pm.pillWidth = plan.label
                    pm.pills = pills
                }
            }
            let pillFrame = CGRect(x: -40, y: -10, width: b.rect.width * u + 80, height: b.rect.height * u + 20)
            if head.pills.frame != pillFrame { head.pills.frame = pillFrame }
            let hidePills = s < 0.55
            if head.pills.isHidden != hidePills { head.pills.isHidden = hidePills }

            if phase == .entering && overlay.alphaValue == 0 { head.box.layoutSubtreeIfNeeded() }
        }
        chipState = state
    }

    /// A label's width as SwiftUI sets it (13 pt at the zoom), measured once.
    private static var widths: [String: CGFloat] = [:]
    private static func textWidth(_ text: String, _ k: CGFloat, _ weight: NSFont.Weight, digits: Bool = true) -> CGFloat {
        let key = "\(text)|\(k)|\(weight.rawValue)|\(digits)"
        if let w = widths[key] { return w }
        let font = digits ? NSFont.monospacedDigitSystemFont(ofSize: 13 * k, weight: weight) : NSFont.systemFont(ofSize: 13 * k, weight: weight)
        let w = (text as NSString).size(withAttributes: [.font: font]).width
        if widths.count > 2000 { widths = [:] }
        widths[key] = w
        return w
    }

    private static func ink(_ dark: Bool, _ level: Int) -> NSColor { NSColor(white: dark ? 1 : 0, alpha: dark ? [0.95, 0.72][level] : [0.88, 0.58][level]) }

    private static func size(_ points: Double, k: CGFloat, ink: NSColor, selected: Bool) -> NSAttributedString {
        NSAttributedString(string: PreviewLayout.points(points, unit: false),
                           attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11 * k, weight: selected ? .semibold : .medium), .foregroundColor: ink])
    }

    // MARK: Frames

    private func startLink() {
        guard link == nil else { return }
        let l = displayLink(target: self, selector: #selector(frame(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    // VITRO_PREVIEWLOG: frame gaps and placing times while a change glides.
    private var perf: (gaps: [Double], places: [Double], installs: Double, last: CFTimeInterval)?
    private static let followTiming = LaunchEnvironment.values["VITRO_FOLLOWTIMING"] != nil
    private static let logging = LaunchEnvironment.values["VITRO_PREVIEWLOG"] != nil

    @objc private func frame(_ l: CADisplayLink) {
        let time = CACurrentMediaTime()
        var busy = false
        let placeStarted = CFAbsoluteTimeGetCurrent()
        defer {
            if Self.logging, var p = perf {
                p.gaps.append((time - p.last) * 1000)
                if (time - p.last) * 1000 > 20 { print(String(format: "preview gap %.1f ms at %.0f ms, installs so far %.1f ms", (time - p.last) * 1000, (time - max(moveStart, phaseStart)) * 1000, p.installs)) }
                p.last = time
                p.places.append((CFAbsoluteTimeGetCurrent() - placeStarted) * 1000)
                perf = p
                if phase == .resting && moves.isEmpty && boardMoves.isEmpty {
                    let g = p.gaps.sorted(), q = p.places.sorted()
                    print(String(format: "preview glide: %d frames, gaps p50 %.1f max %.1f (over 20: %d), frame work p50 %.1f max %.1f ms, installs %.1f ms",
                                 p.gaps.count, g.isEmpty ? 0 : g[g.count / 2], g.last ?? 0, g.filter { $0 > 20 }.count, q[q.count / 2], q.last ?? 0, p.installs))
                    fflush(stdout)
                    perf = nil
                }
            }
        }
        if let c = cameraFlight {
            let s = ease((time - c.start) / 0.28)
            // Zoom in steps that feel even (by its logarithm), the middle of the view moving straight.
            let z = exp(log(c.from.0) + (log(c.to.0) - log(c.from.0)) * s)
            let area = clearArea
            let mid = CGPoint(x: area.midX, y: area.midY)
            let fromWorld = CGPoint(x: (mid.x - c.from.1.x) / c.from.0, y: (mid.y - c.from.1.y) / c.from.0)
            let toWorld = CGPoint(x: (mid.x - c.to.1.x) / c.to.0, y: (mid.y - c.to.1.y) / c.to.0)
            let w = CGPoint(x: fromWorld.x + (toWorld.x - fromWorld.x) * s, y: fromWorld.y + (toWorld.y - fromWorld.y) * s)
            zoom = z
            origin = CGPoint(x: mid.x - w.x * z, y: mid.y - w.y * z)
            if s >= 1 {
                zoom = c.to.0; origin = c.to.1; cameraFlight = nil
                if !gliding { cameraMoved() } else { settings.zoomReadout.update(zoom) }
            } else {
                busy = true
                if !gliding { cameraDirty = true } else { settings.zoomReadout.update(zoom) }
            }
        }
        if let b = bench {
            let t = time - b.start
            origin.x += 1.6 * cos(t * 1.7)
            origin.y += 0.8 * sin(t * 1.3)
            followStills()   // (as a drag does)
            busy = true
            if t > 4 { finishBench() }
        }
        let elapsed = time - phaseStart
        if labelsLater {   // (a board's a frame coming in; the rest at once once in)
            let missing = plan.boards.filter { heads[$0.appearance] == nil }
            for b in phase == .entering ? Array(missing.prefix(1)) : missing { makeLabels(b.appearance, fadeIn: false) }
            if missing.count <= 1 || phase != .entering { labelsLater = false }
        }
        switch phase {
        case .entering:
            let last = flights.values.map { $0.delay + $0.response * 1.6 }.max() ?? 0
            if elapsed > max(last, 0.6) && (anchorReady.map { time - $0 > 0.25 } ?? false || elapsed > 3) {
                phase = .resting
                flights = [:]
            } else { busy = true }
        case .leaving:
            if elapsed > Self.flight + 0.22 {
                let finish = finishLeaving
                finishLeaving = nil
                place(at: time)
                link?.invalidate(); link = nil
                finish?()
                return
            }
            busy = true
        case .resting:
            if !moves.isEmpty || !boardMoves.isEmpty {
                let last = (moves.values.map(\.delay) + boardMoves.values.map(\.delay)).max() ?? 0
                if time - moveStart > last + Self.moveResponse * 1.8 { moves = [:]; boardMoves = [:] } else { busy = true }
            }
            if time - cardsFade.start < 0.32 { busy = true }
            if leaving.contains(where: { !$0.value.isEmpty }) || !shapeMorphs.isEmpty || placed.values.contains(where: { $0.fade != nil }) { busy = true }
            if chipsFading(at: time) { busy = true }
        }
        // What comes in is placed with the same commit (`place`).
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if !arrivals.isEmpty { installArrivals(elapsed: elapsed); busy = true }
        // The four live appearances can now draw asynchronously in one transaction.
        // Keep pacing the waterfalls after release.
        if renderer.applyLight(lightSettle == nil ? 2 : 4) { busy = true }
        let movingCamera = cameraDirty
        if movingCamera {
            busy = true
            cameraDirty = false
            settings.zoomReadout.update(zoom)
            if phase == .resting && !gliding { followStills() }
        }
        if !following || liveCatchUpNeeded || leaving.contains(where: { !$0.value.isEmpty }) || !arrivals.isEmpty { place(at: time, cameraCommit: movingCamera) }
        if liveCatchUpNeeded { busy = true }
        if !busy { link?.invalidate(); link = nil }
    }

    // MARK: Self-test

    /// --shot canvas --previewgrid --previewlightsizecheck --stay. Reverse a scale
    /// change while the old tiles are still gliding, then magnify a small size.
    func checkLightSizeChanges() {
        let scale = plan.scale
        guard plan.device == .mac, let small = plan.device.sizes.last,
              let other = plan.device.scales.first(where: { $0 != scale }) else {
            print("FAIL requires --previewdevice mac"); exit(1)
        }
        func after(_ seconds: Double, _ work: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
        func verify(_ step: String) {
            let detached = placed.filter { $0.value.layer.superlayer !== tileHost }
            let unique = Set(placed.values.map { ObjectIdentifier($0.layer) })
            let outgoing = leaving.values.joined().map { ObjectIdentifier($0.layer) }
            let ok = detached.isEmpty && unique.count == placed.count && unique.isDisjoint(with: outgoing)
                && placed.count == plan.tiles.count && placed.values.allSatisfy { $0.ready && !$0.stale }
            print("\(ok ? "ok" : "FAIL") \(step): \(placed.count) tiles, detached \(detached.keys)")
            fflush(stdout)
            if !ok { exit(1) }
        }
        verify("before turning")
        startLightBench()
        after(0.2) { self.pick(small) }
        after(0.6) { self.pick(nil) }
        after(2.0) { verify("sizes reversed"); self.settings.scale = other }
        after(2.2) { self.settings.scale = scale }
        after(3.8) { verify("scale reversed"); self.pick(small) }
        after(6.5) { verify("small size after release"); self.pick(32) }
        after(8.5) { verify("next size"); exit(0) }
    }

    /// Pans the canvas for 4 s, every frame: how long placing everything takes, and the frame gaps.
    func startBench() {
        bench = (CACurrentMediaTime(), [], [], CACurrentMediaTime())
        startLink()
    }

    private func finishBench() {
        guard let b = bench else { return }
        bench = nil
        func pct(_ a: [Double], _ p: Double) -> Double { let s = a.sorted(); return s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * p))] }
        let live = placed.values.filter { $0.live != nil }.count, images = placed.values.filter { $0.ready && $0.live == nil }.count
        print(String(format: "preview bench: follow %.0f ms, %d installs %.0f ms", spent.follow, spent.n, spent.install)); spent = (0, 0, 0)
        print(String(format: "preview bench: %d tiles (%d live, %d renders) · %d frames in 4 s (%.0f fps) · place p50 %.1f / p95 %.1f ms · gaps p50 %.1f / p95 %.1f ms",
                     placed.count, live, images, b.times.count, Double(b.times.count) / 4, pct(b.times, 0.5), pct(b.times, 0.95), pct(b.gaps, 0.5), pct(b.gaps, 0.95)))
        fflush(stdout)
        cameraMoved()
    }

    /// Turns the light a step every display frame for 4 s (as a drag of the light does): the main thread's frame gaps,
    /// and how often the large icons and the rest were delivered.
    private var lightBench: (link: CADisplayLink, start: CFTimeInterval, last: CFTimeInterval, gaps: [Double], ms: [Double],
                             delivered: [PreviewTileKey: Int], after: Int?)?

    func startLightBench() {
        let l = displayLink(target: self, selector: #selector(lightTick(_:)))
        l.add(to: .main, forMode: .common)
        lightBench = (l, CACurrentMediaTime(), CACurrentMediaTime(), [], [], [:], nil)
    }

    @objc private func lightTick(_ l: CADisplayLink) {
        guard var b = lightBench, let store else { return }
        let now = CACurrentMediaTime()
        b.gaps.append((now - b.last) * 1000)
        b.last = now
        if now - b.start > 4 && now - b.start <= 6 {   // released: 2 s more for the settle pass
            if b.after == nil { b.after = b.gaps.count }
            lightBench = b
            return
        }
        if now - b.start > 6 {
            l.invalidate()
            let after = Array(b.gaps[(b.after ?? b.gaps.count)...]); b.gaps = Array(b.gaps[..<(b.after ?? b.gaps.count)])
            lightBench = nil
            func pct(_ a: [Double], _ p: Double) -> Double { let s = a.sorted(); return s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * p))] }
            let heroes = Set(plan.tiles.filter { $0.row == 0 && !$0.key.ghost }.map(\.key))
            if Self.logging {
                for (i, gap) in b.gaps.enumerated() where gap > 25 {
                    print(String(format: "preview light gap %.1f ms at frame %d", gap, i))
                }
            }
            let heroCounts = b.delivered.filter { heroes.contains($0.key) }.map(\.value)
            let rest = b.delivered.filter { !heroes.contains($0.key) }.values.reduce(0, +)
            let line = String(format: "light bench: %d frames in 4 s (%.0f fps) · gap p50 %.1f / p95 %.1f / max %.1f ms · change %.1f / p95 %.1f ms · large icons %d, each %.1f updates/s (min %.1f) · others %d",
                              b.gaps.count, Double(b.gaps.count) / 4, pct(b.gaps, 0.5), pct(b.gaps, 0.95), b.gaps.max() ?? 0,
                              pct(b.ms, 0.5), pct(b.ms, 0.95), heroes.count, Double(heroCounts.reduce(0, +)) / Double(max(1, heroCounts.count)) / 4,
                              Double(heroCounts.min() ?? 0) / 4, rest)
            let line2 = line + String(format: " · after release p95 %.1f / max %.1f ms, over 25 ms: %d", pct(after, 0.95), after.max() ?? 0, after.filter { $0 > 25 }.count)
            print(line2); fflush(stdout)
            if let out = LaunchEnvironment.values["VITRO_BENCHOUT"] { try? (line2 + "\n").appendLine(to: out) }
            return
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        var d = store.document
        d.lightAngle += 0.02
        store.document = d
        b.ms.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
        lightBench = b
    }

    /// Shows a device's block, as the controls' menu does (self-test).
    func focus(_ device: PreviewDevice?, zoom z: Double?, center: CGPoint? = nil) {
        if let device { perform(.focus(device)) }
        if z != nil || center != nil {
            let area = clearArea, middle = CGPoint(x: area.midX, y: area.midY)
            let target = cameraFlight?.to ?? (zoom, origin)
            let world = center ?? CGPoint(x: (middle.x - target.1.x) / target.0, y: (middle.y - target.1.y) / target.0)
            let k = z.map { CGFloat($0) } ?? target.0
            animateCamera(to: (k, CGPoint(x: middle.x - world.x * k, y: middle.y - world.y * k)))
        }
    }
}

/// A view the mouse goes through: the canvas under it takes every event.
final class PassThroughView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The labels' view: the mouse goes through to the canvas, but where a label takes it (`LabelHost.hot`).
final class LabelsView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, alphaValue > 0.5 else { return nil }   // (coming in or going)
        let v = super.hitTest(point)
        return v === self ? nil : v
    }
}

/// One board's label container: scaled via `bounds` when zoomed below 100 %, so its SwiftUI views stay laid out at 1×.
final class BoardOverlayView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, alphaValue > 0.5 else { return nil }
        let v = super.hitTest(point)
        return v === self ? nil : v
    }
}

/// A label's SwiftUI view, the mouse going through it but in `hot` (its own points): the note's button.
final class LabelHost<Content: View>: NSHostingView<Content> {
    var hot: CGRect?
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hot, !isHidden, alphaValue > 0.5, hot.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }
}

/// A board's header model, isolated from its waterfall pills so header updates never invalidate waterfall capsules.
@MainActor
@Observable
final class BoardHeaderModel {
    var rollDigits = true
    var title = ""
    var points = 0.0
    var scale = 2
    var pixels = 0
    var cards = false      // on a card: bare
    var dark = false       // a dark board
    var showScale = true   // the header has room for the scale
    var note = false       // a Clear or Tinted board: the note on solid backdrops, by its title
}

/// A board's waterfall size labels, laid out at 1×.
@MainActor
@Observable
final class BoardPillsModel {
    var rollDigits = true
    struct Pill: Identifiable, Equatable {
        let id: Int
        let points: Double
        let x: CGFloat, y: CGFloat
        let selected: Bool
    }
    var pills: [Pill] = []
    var pillWidth: CGFloat = 30
    var cards = false
    var dark = false
}

private extension View {
    /// Concurrent numeric transitions across multiple glass boards miss
    /// display deadlines. Keep the same width spring and fade their text.
    func previewNumber(_ value: Double, roll: Bool) -> some View {
        monospacedDigit()
            .contentTransition(roll ? .numericText(value: value) : .opacity)
    }

    /// A label’s capsule at 1×: light material, or bare on a card.
    func boardChip(bare: Bool) -> some View {
        padding(.horizontal, 11)
            .frame(height: 26)
            .pillSurface(bare: bare, tint: .white.opacity(0.35), in: Capsule())
    }
}

extension View {
    /// What a label sits on over the backdrop: a light material, always light (white with black text, whatever the
    /// system's appearance), under `tint`; bare on a card. (Liquid Glass here, one capsule per size label, made panning
    /// the preview stutter: the watch's All Appearances had the most. A material pans smoothly.)
    @ViewBuilder
    func pillSurface<S: Shape>(bare: Bool, tint: Color, in shape: S) -> some View {
        if bare {
            self
        } else {
            background { shape.fill(tint) }
                .background { shape.fill(.regularMaterial).environment(\.colorScheme, .light) }
        }
    }
}

/// The appearance on the left (a Clear or Tinted board's with the note's button), the size and scale on the right.
struct BoardHeader: View {
    let model: BoardHeaderModel
    static let info: CGFloat = 26   // the note's button, points at 100 %

    var body: some View {
        let light = model.cards && model.dark
        let ink = light ? Color.white.opacity(0.95) : Color.black.opacity(0.86)
        let soft = light ? Color.white.opacity(0.68) : Color.black.opacity(0.52)
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(model.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ink)
                    .contentTransition(.interpolate)
                    .boardChip(bare: model.cards)
                if model.note {
                    SolidBackdropNote(ink: soft, bare: model.cards)
                }
            }
            Spacer(minLength: 8)
            BoardSpecChip(points: model.points, scale: model.scale, pixels: model.pixels,
                          showScale: model.showScale, roll: model.rollDigits, bare: model.cards, ink: ink, soft: soft)
                .layoutPriority(1)
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .lineLimit(1)
    }
}

private struct BoardSpecChip: View {
    let points: Double
    let scale: Int
    let pixels: Int
    let showScale: Bool
    let roll: Bool
    let bare: Bool
    let ink: Color
    let soft: Color

    var body: some View {
        HStack(spacing: 5) {
            // Keep the units in the layout spring, outside each number's transition.
            HStack(spacing: 0) {
                Text(verbatim: PreviewLayout.points(points, unit: false))
                    .previewNumber(points, roll: roll)
                Text(verbatim: " pt")
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(ink)
            if showScale {
                HStack(spacing: 0) {
                    Text(verbatim: "@")
                    Text(verbatim: "\(scale)")
                        .previewNumber(Double(scale), roll: roll)
                    Text(verbatim: "x")
                }
                .font(.system(size: 13))
                .foregroundStyle(soft)
            }
            HStack(spacing: 0) {
                Text(verbatim: "· ")
                Text(verbatim: "\(pixels)")
                    .previewNumber(Double(pixels), roll: roll)
                Text(verbatim: " px")
            }
            .font(.system(size: 13))
            .foregroundStyle(soft)
        }
        .fixedSize()
        .boardChip(bare: bare)
        .accessibilityElement(children: .combine)
    }
}

/// A Clear or Tinted board's ⓘ: the note on solid backdrops, while the pointer rests on it, or clicked (until a
/// click elsewhere). (The canvas's tooltip came up only until the first click in the canvas, which picks sizes.)
private struct SolidBackdropNote: View {
    let ink: Color
    let bare: Bool
    @State private var shown = false
    @State private var pinned = false
    @State private var hovering = false

    var body: some View {
        Button {
            pinned.toggle()
            shown = pinned || hovering
        } label: {
            Image(systemName: "info")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ink)
                .frame(width: BoardHeader.info, height: BoardHeader.info)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .pillSurface(bare: bare, tint: .white.opacity(0.35), in: Circle())
        .onHover { inside in
            hovering = inside
            if inside {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if hovering { shown = true } }
            } else if !pinned {
                shown = false
            }
        }
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            Text("Small Clear and Tinted sizes are most accurate on a solid background.")
                .font(.callout)
                .lineLimit(nil)   // (the header's one line reaches in here)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 230, alignment: .leading)
                .padding(12)
        }
        .onChange(of: shown) { _, now in if !now { pinned = false } }
        .accessibilityLabel("About Clear and Tinted at small sizes")
    }
}

/// A waterfall’s labels at 1×: light material, the size in the large place on the accent colour; on a card bare.
struct BoardPills: View {
    let model: BoardPillsModel

    var body: some View {
        let bare = model.cards, light = bare && model.dark, width = model.pillWidth
        ZStack(alignment: .topLeading) {
            ForEach(model.pills) { p in
                BoardPillChip(points: p.points, selected: p.selected, width: width, roll: model.rollDigits, bare: bare, light: light)
                    .position(x: 40 + p.x, y: 10 + p.y + PreviewLayout.labelHeight / 2)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .lineLimit(1)
    }
}

private struct BoardPillChip: View {
    let points: Double
    let selected: Bool
    let width: CGFloat
    let roll: Bool
    let bare: Bool
    let light: Bool

    var body: some View {
        Text(verbatim: PreviewLayout.points(points, unit: false))
            .font(.system(size: 11, weight: selected ? .semibold : .medium))
            .foregroundStyle(selected ? Color.white : light ? Color.white.opacity(0.72) : Color.black.opacity(0.62))
            .previewNumber(points, roll: roll)
            .fixedSize()
            .frame(width: width, height: PreviewLayout.labelHeight)
            .background { if bare && selected { Capsule().fill(Color.accentColor) } }
            .pillSurface(bare: bare, tint: selected ? Color.accentColor : Color.white.opacity(0.35), in: Capsule())
    }
}

struct PreviewGridView: NSViewRepresentable {
    let store: Store
    @ObservedObject var visibility: Snapshot<Bool>
    @ObservedObject var toolbar: Snapshot<ToolbarState>

    final class Mount: NSView {
        private var canvas: PreviewCanvasNSView?
        private var active = false
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { active ? super.hitTest(point) : nil }

        func update(store: Store, visible: Bool, prepare: Bool) {
            if active && !visible { clear() }
            guard visible || prepare else { clear(); return }
            if canvas == nil {
                let view = PreviewCanvasNSView(store: store, settings: store.previewSettings)
                view.frame = bounds
                view.autoresizingMask = [.width, .height]
                canvas = view
                addSubview(view)
                if !visible { view.schedulePreparation() }
            }
            if visible && !active {
                active = true
                canvas?.activate()
            }
        }

        func clear() {
            if active { canvas?.detach() }
            active = false
            canvas?.removeFromSuperview()
            canvas = nil
        }
    }

    func makeNSView(context: Context) -> Mount { Mount() }

    func updateNSView(_ mount: Mount, context: Context) {
        let settings = store.previewSettings
        let prepare = !toolbar.value.platforms.isEmpty && settings.compare && settings.appearances.count > 1
        mount.update(store: store, visible: visibility.value, prepare: prepare)
    }

    static func dismantleNSView(_ mount: Mount, coordinator: ()) { mount.clear() }
}

/// The intrinsic size of a segmented control is independent of the proposal.
/// Cache it for this layout pass so the blur/scale transition can query the bar's
/// geometry without running AppKit's constraint solver for every proposal.
private struct SegmentLayout: Layout {
    func makeCache(subviews: Subviews) -> CGSize { subviews[0].sizeThatFits(.unspecified) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout CGSize) -> CGSize { cache }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout CGSize) {
        subviews[0].place(at: bounds.origin, proposal: .unspecified)
    }
}

/// The preview's controls, at the top: what to show, the Mac's drop shadow, and the zoom.
struct PreviewControls: View {
    let store: Store
    @ObservedObject var settings: PreviewSettings
    @ObservedObject var state: Snapshot<ToolbarState>

    var body: some View {
        let devices = PreviewDevice.devices(for: state.value.platform)
        let (device, scale, hero) = settings.shown(for: state.value.platform)
        let appearances = settings.compare ? Self.summary(settings.appearances) : "Current Appearance"
        HStack(spacing: 12) {
            if devices.count > 1 {
                SegmentLayout {
                    Picker("Device", selection: Binding(get: { device }, set: { settings.device = $0; settings.hero = nil })) {
                        ForEach(devices) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                // (Gone before the others slide over it; back once they have made room.)
                .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.18).delay(0.22)),
                                        removal: .opacity.animation(.easeOut(duration: 0.08))))
            }
            // The bar keeps its width from device to device: the size as wide as the widest of any device's, every
            // scale there (those the device has not dimmed).
            // (A menu of our own: a SwiftUI menu's title is plain text, without the room kept or the number rolling.)
            PopUpMenuButton(items: {
                device.sizes.map { size in
                    PopUpMenuItem(PreviewLayout.points(size), on: size == hero) { settings.hero = size == device.sizes.first ? nil : size }
                }
            }) {
                // The number rolls; the unit stays put (rolling with it, it came apart from the number as the bar
                // changed length).
                HStack(spacing: 0) {
                    ZStack(alignment: .trailing) {
                        Text(verbatim: Self.widestSizeLabel).hidden()
                        Text(verbatim: PreviewLayout.points(hero, unit: false))
                            .contentTransition(.numericText(value: hero))
                            .animation(.smooth(duration: 0.3), value: hero)
                    }
                    Text(verbatim: " pt")
                }
                .monospacedDigit()
            }
            .help("Size shown large")
            // (AppKit's: a segment of SwiftUI's segmented picker cannot be dimmed.)
            SegmentLayout {
                ScaleSegments(scales: [1, 2, 3], enabled: Set(device.scales), selected: scale) { settings.scale = $0 }
            }
            // (A menu of our own too: its title morphs into the next, the bar's glass stretching or shrinking with it.)
            PopUpMenuButton(items: {
                let settings = settings
                return [
                    PopUpMenuItem("Compare Appearances", on: settings.compare) { settings.compare.toggle() },
                    .separator,
                    PopUpMenuItem("All Appearances") { settings.appearances = Set(Appearance.allCases); settings.compare = true },
                    PopUpMenuItem("Light Appearances") { settings.appearances = Set(Appearance.allCases.filter { !$0.isDark }); settings.compare = true },
                    PopUpMenuItem("Dark Appearances") { settings.appearances = Set(Appearance.allCases.filter(\.isDark)); settings.compare = true },
                    .separator,
                ] + Appearance.allCases.map { a in
                    PopUpMenuItem(a.title, on: settings.compare && settings.appearances.contains(a)) {
                        if !settings.compare { settings.appearances = [a]; settings.compare = true; return }
                        if !settings.appearances.contains(a) { settings.appearances.insert(a) } else if settings.appearances.count > 1 { settings.appearances.remove(a) }
                    }
                }
            }) {
                Text(verbatim: appearances).contentTransition(.interpolate)
            }
            Toggle(isOn: $settings.cards) { Label("Cards", systemImage: "rectangle.on.rectangle") }
                .toggleStyle(.button)
                .labelStyle(.iconOnly)
                .help("Show each appearance on a card")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .frame(maxWidth: .infinity)   // (centred here, under the animation: the bar's ends both move, not one jumping)
        // The bar's length changes (the device picker comes or goes with the watch, the appearances' title): the glass
        // stretches or shrinks to it, the controls sliding along.
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: device == .watch)
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: devices)
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: appearances)
    }

    /// The widest size string across every device: keeps the size menu's title at one width without 33 hidden Text views.
    private static let widestSizeLabel: String = {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        let labels = Set([PreviewDevice.mac, .iPhone, .iPad, .watch].flatMap(\.sizes).map { PreviewLayout.points($0, unit: false) })
        return labels.max { ($0 as NSString).size(withAttributes: [.font: font]).width < ($1 as NSString).size(withAttributes: [.font: font]).width } ?? "83.5"
    }()

    /// The appearances chosen, for the menu's title: all, light or dark ones, one or two by name, or how many.
    private static func summary(_ chosen: Set<Appearance>) -> String {
        let all = Appearance.allCases
        if chosen.count == all.count { return "All Appearances" }
        if chosen == Set(all.filter { !$0.isDark }) { return "Light Appearances" }
        if chosen == Set(all.filter(\.isDark)) { return "Dark Appearances" }
        let named = all.filter(chosen.contains).map(\.title)
        return named.count <= 2 ? named.joined(separator: ", ") : "\(named.count) Appearances"
    }
}

/// An item of a `PopUpMenuButton`'s menu.
struct PopUpMenuItem {
    var title = ""
    var on = false
    var action: (() -> Void)?
    init(_ title: String, on: Bool = false, action: @escaping () -> Void) { self.title = title; self.on = on; self.action = action }
    private init() {}
    static let separator = PopUpMenuItem()
}

/// A title and a chevron that pop up a menu under them, as a borderless SwiftUI menu does, but with the title a view
/// (SwiftUI's makes it plain text).
struct PopUpMenuButton<Title: View>: View {
    let items: () -> [PopUpMenuItem]
    @ViewBuilder let title: () -> Title
    @State private var anchor = Anchor()
    @State private var hovering = false

    var body: some View {
        Button { anchor.pop(items()) } label: {
            HStack(spacing: 4) {
                title()
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(hovering ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .lineLimit(1)
        .fixedSize()
        .onHover { hovering = $0 }
        .background(AnchorView(anchor: anchor))
        .padding(.horizontal, -6)   // (the highlight reaching past the title, as a menu's does)
    }

    final class Anchor {
        weak var view: NSView?
        func pop(_ items: [PopUpMenuItem]) {
            guard let view else { return }
            let menu = NSMenu()
            for item in items {
                guard let action = item.action else { menu.addItem(.separator()); continue }
                let m = ClosureMenuItem(title: item.title, action: action)
                m.state = item.on ? .on : .off
                menu.addItem(m)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.height + 4 : -4), in: view)
        }
    }

    private struct AnchorView: NSViewRepresentable {
        let anchor: Anchor
        func makeNSView(context: Context) -> NSView { let v = NSView(); anchor.view = v; return v }
        func updateNSView(_ nsView: NSView, context: Context) { anchor.view = nsView }
    }
}

private final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void
    init(title: String, action: @escaping () -> Void) {
        run = action
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
}

/// The scales as segments, those the device has not dimmed.
struct ScaleSegments: NSViewRepresentable {
    let scales: [Int]
    let enabled: Set<Int>
    let selected: Int
    let pick: (Int) -> Void

    func makeNSView(context: Context) -> NSSegmentedControl {
        let c = NSSegmentedControl(labels: scales.map { "@\($0)x" }, trackingMode: .selectOne, target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        c.segmentDistribution = .fillEqually
        return c
    }

    func updateNSView(_ c: NSSegmentedControl, context: Context) {
        context.coordinator.scales = scales
        context.coordinator.pick = pick
        for (i, s) in scales.enumerated() { c.setEnabled(enabled.contains(s), forSegment: i) }
        c.selectedSegment = scales.firstIndex(of: selected) ?? -1
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject {
        var scales: [Int] = []
        var pick: (Int) -> Void = { _ in }
        @objc func changed(_ c: NSSegmentedControl) {
            guard scales.indices.contains(c.selectedSegment) else { return }
            pick(scales[c.selectedSegment])
        }
    }
}

private extension String {
    func appendLine(to path: String) throws {
        if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(Data(utf8)); h.closeFile() }
        else { try write(toFile: path, atomically: true, encoding: .utf8) }
    }
}
