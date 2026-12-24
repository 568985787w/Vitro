import AppKit
import SwiftUI

// File ▸ Export To ▸ Icon Set…: the icon in the appearances and sizes ticked, each size rendered at its own pixels (as
// the preview draws it, as ictool exports it), into a folder; with an overview sheet and .icns files if asked. The
// sizes are Icon Composer's (PreviewDevice), plus the full canvas and sizes typed in. The export window sets it
// up (ExportWindow.swift).

/// A size the icon can be exported at: the full canvas, one of a device's point sizes at a scale, or a pixel size.
struct ExportColumn: Identifiable, Hashable {
    let id: String
    let section: String
    let title: String
    let pixels: Int
    /// The designs drawn at this size: one, or iOS's and macOS's where each has its own and the size is no device's.
    let platforms: [Platform]
    var platform: Platform { platforms[0] }
    let device: PreviewDevice?
    /// The full canvas: for a watch icon the 1088 pt canvas around the artwork, as Icon Composer's "Full size".
    let full: Bool

    /// The file name part: "1024", "Watch-1088", "Mac-128@2x", "iPhone-40@2x" (iPhone and Apple Watch share sizes), "300px".
    let token: String

    init(id: String, section: String, title: String, pixels: Int, platforms: [Platform], device: PreviewDevice?, full: Bool, token: String) {
        (self.id, self.section, self.title, self.pixels) = (id, section, title, pixels)
        (self.platforms, self.device, self.full, self.token) = (platforms, device, full, token)
    }

    init(id: String, section: String, title: String, pixels: Int, platform: Platform, device: PreviewDevice?, full: Bool, token: String) {
        self.init(id: id, section: section, title: title, pixels: pixels, platforms: [platform], device: device, full: full, token: token)
    }

    /// The images it takes, an image a design: "iOS-1024" and "macOS-1024" for two.
    var designs: [ExportColumn] {
        platforms.count == 1 ? [self] : platforms.map {
            ExportColumn(id: "\(id)-\($0.rawValue)", section: section, title: title, pixels: pixels, platform: $0, device: device, full: full,
                         token: "\($0.title)-\(token)")
        }
    }

    static func all(for doc: SceneDocument, custom: String) -> [ExportColumn] {
        var platforms = IconFile.platforms(of: doc)
        if platforms.isEmpty { platforms = [doc.platform] }
        let squares = platforms.filter { $0 != .watch }   // iOS and macOS apart: their full size is one column
        var out: [ExportColumn] = []
        for p in platforms {
            let canvas = p == .watch ? Int(SceneDocument.watchCanvas) : Int(doc.canvasWidth)
            if p == .watch || p == squares[0] {
                out.append(ExportColumn(id: p == .watch ? "watch-full" : "full", section: p == .watch ? "Apple Watch" : "Full Size",
                                        title: "Full Size (\(canvas) px)", pixels: canvas, platforms: p == .watch ? [p] : squares, device: nil, full: true,
                                        token: p == .watch ? "Watch-\(canvas)" : "\(canvas)"))
            }
            for d in PreviewDevice.devices(for: p) {
                for pt in d.sizes {
                    for s in d.scales {
                        let px = Int((pt * Double(s)).rounded())
                        let name = pt == pt.rounded() ? "\(Int(pt))" : String(format: "%.1f", pt)
                        out.append(ExportColumn(id: "\(d.rawValue)-\(name)@\(s)", section: d.title, title: "\(name) pt @\(s)x (\(px) px)",
                                                pixels: px, platform: p, device: d, full: false, token: "\(d.fileToken)-\(name)@\(s)x"))
                    }
                }
            }
        }
        for v in Set(custom.split(whereSeparator: { ",; ".contains($0) }).compactMap { Int($0) }.filter { $0 >= 8 && $0 <= 4096 }).sorted(by: >) {
            out.append(ExportColumn(id: "custom-\(v)", section: "Custom", title: "\(v) px", pixels: v, platforms: squares.isEmpty ? platforms : squares,
                                    device: nil, full: false, token: "\(v)px"))
        }
        return out
    }
}

enum ExportDirection: String, Codable, CaseIterable {
    case leftToRight, rightToLeft, both
    var title: String { L { switch self { case .leftToRight: "Left to Right"; case .rightToLeft: "Right to Left"; case .both: "Both" } } }
}

/// What the export window exports (kept between launches).
struct ExportSettings: Codable, Equatable {
    var cells: Set<String> = ["default|full", "dark|full"]   // "appearance|column id"
    var custom = ""
    var vitroEffects = true
    var direction = ExportDirection.leftToRight
    var clearOnBackdrop = false
    var macShadow = false
    var subfolders = false
    var overview = false
    var icns = false
    var tint: Tint?   // nil: the document's
    var frame: IconFrame?   // nil: the whole frame (IconFrame.full)
    /// The cells of appearances unticked in the export window, given back when they are ticked again (ExportWindow.swift).
    var parked: Set<String>?

    static let defaultsKey = "exportIconSet"
    static func load() -> ExportSettings {
        UserDefaults.standard.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(ExportSettings.self, from: $0) } ?? ExportSettings()
    }
    func save() { if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.defaultsKey) } }

    static func key(_ a: Appearance, _ c: ExportColumn) -> String { "\(a.rawValue)|\(c.id)" }
}

extension PreviewDevice {
    /// For file names: "Mac", "iPhone", "iPad", "Watch".
    var fileToken: String { self == .watch ? "Watch" : title }
}

extension Appearance {
    /// For file names: "ClearLight".
    var token: String { title.replacingOccurrences(of: " ", with: "") }
}

/// Renders an export in the background: one engine per size, the sizes at once.
final class IconSetExporter: ObservableObject {
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    @Published private(set) var running = false
    @Published private(set) var message: String?
    private let lock = NSLock()
    private var cancelled = false

    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    struct Job {
        var appearance: Appearance
        var column: ExportColumn
        var rightToLeft: Bool
        var url: URL
    }

    /// The document as Icon Composer sees it (without Vitro's own effects), from a copy written to `dir` and read back.
    static func plain(_ doc: SceneDocument, in dir: URL) -> SceneDocument? {
        var d = doc
        d.bakeEffects = nil
        let url = dir.appendingPathComponent("plain.icon")
        do {
            try IconFile.write(d, to: url)
            var p = try IconFile.read(url, plain: true)
            p.appearance = doc.appearance; p.platformSetting = doc.platformSetting; p.tintSettings = doc.tintSettings
            return p
        } catch { return nil }
    }

    /// One image: the icon at `column`'s pixels in `appearance`.
    static func render(_ base: SceneDocument, _ appearance: Appearance, _ column: ExportColumn, rightToLeft: Bool, tint: Tint,
                       settings: ExportSettings, backdrop: IconBackdrop?, engine: RenderEngine) -> CGImage? {
        var d = base
        d.platform = column.platform
        d.appearance = appearance
        if appearance.isTinted { d.tint = tint }
        d.rightToLeft = rightToLeft ? true : nil
        d.showCurrent()
        let px = Double(column.pixels)
        // Mac sizes with the desktop's shadow: the renderer shrinks the icon inside the same pixels to leave it room.
        let frame = settings.frame ?? .full
        engine.iconSteps = frame.iconSteps
        // (Without the icon shape there is no icon to cast the desktop's shadow: the square fills its pixels.)
        engine.shadowInset = settings.macShadow && column.device == .mac && frame.shape ? PreviewLayout.shadowInset : 0
        engine.iconBackdrop = appearance.isMono && settings.clearOnBackdrop ? backdrop : nil
        // A size is the whole canvas: a watch icon's 1088 pt, the whole circle, as ictool exports it (its 1024 px watch
        // image is that canvas scaled down; cut to the 1024 pt artwork, the circle lost its sides).
        let scale = column.full ? 1 : px / d.previewCanvas.width
        // At its own pixels, not supersampled, as ictool renders: 2× now moves away from it (Privacy 16 px 1.5 → 4.3
        // levels, 1024 px 0.69 → 0.80). It only helped while the renderer's old inset blurred the layers (GlassRenderer).
        guard let image = engine.render(d, scale: scale, cached: true).image else { return nil }
        if !frame.shape, !appearance.isMono, d.icon != nil { return IconFrame.withoutOutline(image, d, scale: scale, engine: engine) ?? image }
        return image
    }

    /// Writes the ticked images (and the overview and .icns files if asked) into `folder`. `done` on the main thread.
    func run(_ doc: SceneDocument, name: String, settings: ExportSettings, backdrop: IconBackdrop?, folder: URL, done finished: @escaping (String) -> Void) {
        let columns = ExportColumn.all(for: doc, custom: settings.custom)
        let directions: [Bool] = settings.direction == .both ? [false, true] : [settings.direction == .rightToLeft]
        let mirrors = doc.groups.contains { g in g.layers.contains { doc.mirrorable($0, in: g) } }
        let rtls = mirrors ? directions : [false]
        var jobs: [Job] = []
        for rtl in rtls {
            for a in Appearance.allCases {
                for c in columns.filter({ settings.cells.contains(ExportSettings.key(a, $0)) }).flatMap(\.designs) {
                    var dir = folder
                    if settings.subfolders { dir = dir.appendingPathComponent(a.token) }
                    let file = "\(name)-\(a.token)-\(c.token)\(rtl ? "-RTL" : "").png"
                    jobs.append(Job(appearance: a, column: c, rightToLeft: rtl, url: dir.appendingPathComponent(file)))
                }
            }
        }
        // (.icns files are the Mac's: macOS's own design where it has one.)
        let squares = columns.flatMap(\.platforms).filter { $0 != .watch }
        let mac = squares.first { $0 == .macOS } ?? squares.first
        let icnsRows = settings.icns && mac != nil ? Appearance.allCases.filter { a in columns.contains { settings.cells.contains(ExportSettings.key(a, $0)) } } : []
        lock.lock(); cancelled = false; lock.unlock()
        running = true; done = 0; message = nil
        total = jobs.count + icnsRows.count * rtls.count * 10 + (settings.overview ? 1 : 0)
        let tint = settings.tint ?? doc.tint
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("Vitro Export \(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: scratch) }
            guard let base = settings.vitroEffects ? doc : Self.plain(doc, in: scratch) else {
                DispatchQueue.main.async { self.running = false; finished("The icon couldn’t be read.") }
                return
            }
            var written: [String: CGImage] = [:]   // job URL → image, for the overview
            let writtenLock = NSLock()
            var failed = 0
            func step() { DispatchQueue.main.async { self.done += 1 } }
            // One engine per size (it keeps that size's bitmaps), the sizes at once.
            let bySize = Dictionary(grouping: jobs, by: { $0.column.id }).map(\.value).sorted { $0[0].column.pixels > $1[0].column.pixels }
            DispatchQueue.concurrentPerform(iterations: bySize.count) { i in
                let engine = RenderEngine()
                for job in bySize[i] {
                    if isCancelled { return }
                    autoreleasepool {
                        try? FileManager.default.createDirectory(at: job.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                        if let image = Self.render(base, job.appearance, job.column, rightToLeft: job.rightToLeft, tint: tint,
                                                   settings: settings, backdrop: backdrop, engine: engine), Rasterizer.writePNG(image, to: job.url) {
                            if settings.overview { writtenLock.lock(); written[job.url.path] = image; writtenLock.unlock() }
                        } else {
                            writtenLock.lock(); failed += 1; writtenLock.unlock()
                        }
                    }
                    step()
                }
            }
            // .icns: the ten images macOS asks for, per appearance (and direction).
            var icnsWritten = 0
            if !isCancelled, !icnsRows.isEmpty {
                let engine = RenderEngine()
                let sizes: [(pt: Int, scale: Int)] = [16, 32, 128, 256, 512].flatMap { [($0, 1), ($0, 2)] }
                for rtl in rtls {
                    for a in icnsRows where !isCancelled {
                        let set = scratch.appendingPathComponent("\(a.token)\(rtl ? "-RTL" : "").iconset")
                        try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
                        for (pt, s) in sizes {
                            let column = ExportColumn(id: "icns", section: "", title: "", pixels: pt * s, platform: mac ?? .square, device: .mac, full: false, token: "")
                            if let image = Self.render(base, a, column, rightToLeft: rtl, tint: tint, settings: settings, backdrop: backdrop, engine: engine) {
                                _ = Rasterizer.writePNG(image, to: set.appendingPathComponent("icon_\(pt)x\(pt)\(s == 2 ? "@2x" : "").png"))
                            }
                            step()
                        }
                        let out = folder.appendingPathComponent("\(name)-\(a.token)\(rtl ? "-RTL" : "").icns")
                        let p = Process()
                        p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
                        p.arguments = ["-c", "icns", set.path, "-o", out.path]
                        try? p.run(); p.waitUntilExit()
                        if p.terminationStatus == 0 { icnsWritten += 1 } else { failed += 1 }
                    }
                }
            }
            var overviewWritten = false
            if settings.overview, !isCancelled {
                let columns = columns.flatMap(\.designs)
                let rows: [(String, [CGImage?])] = rtls.flatMap { rtl in
                    Appearance.allCases.compactMap { a -> (String, [CGImage?])? in
                        let row = columns.map { c in jobs.first { $0.appearance == a && $0.column.id == c.id && $0.rightToLeft == rtl }.flatMap { written[$0.url.path] } }
                        return row.contains { $0 != nil } ? (a.title + (rtl ? " (RTL)" : ""), row) : nil
                    }
                }
                let used = columns.indices.filter { i in rows.contains { $0.1[i] != nil } }
                if let sheet = Self.overview(rows: rows.map { row in (row.0, used.map { i in row.1[i] }) }, columns: used.map { columns[$0].token.replacingOccurrences(of: "-", with: " ") }) {
                    overviewWritten = Rasterizer.writePNG(sheet, to: folder.appendingPathComponent("\(name)-Overview.png"))
                }
                step()
            }
            let count = jobs.count - failed
            DispatchQueue.main.async {
                self.running = false
                var parts = ["\(count) image\(count == 1 ? "" : "s")"]
                if icnsWritten > 0 { parts.append("\(icnsWritten) .icns file\(icnsWritten == 1 ? "" : "s")") }
                if overviewWritten { parts.append("an overview") }
                let list = parts.count > 1 ? parts.dropLast().joined(separator: ", ") + " and " + parts.last! : parts[0]
                var text = self.isCancelled ? "Stopped. " : ""
                text += "Exported \(list) to “\(folder.lastPathComponent)”."
                if failed > 0 { text += " \(failed) image\(failed == 1 ? "" : "s") couldn’t be written." }
                self.message = text
                finished(text)
            }
        }
    }

    /// One picture of everything exported: a row per appearance, a column per size. Images up to 256 px are shown at
    /// their own pixels (the small sizes are what the overview is for); larger ones scaled down to 256.
    static func overview(rows: [(String, [CGImage?])], columns: [String]) -> CGImage? {
        guard !rows.isEmpty, !columns.isEmpty else { return nil }
        let pad = 16.0, labelW = 120.0, labelH = 34.0, cap = 256.0, minW = 76.0
        func shown(_ im: CGImage) -> CGSize {
            let k = min(1, cap / Double(max(im.width, im.height)))
            return CGSize(width: (Double(im.width) * k).rounded(), height: (Double(im.height) * k).rounded())
        }
        let widths = columns.indices.map { i in max(minW, rows.compactMap { $0.1[i].map { shown($0).width } }.max() ?? 0) }
        let heights = rows.map { r in r.1.compactMap { $0.map { shown($0).height } }.max() ?? 0 }
        let w = labelW + widths.reduce(0) { $0 + $1 + pad } + pad
        let h = labelH + heights.reduce(0) { $0 + $1 + pad } + pad
        guard let ctx = Rasterizer.context(w, h) else { return nil }
        ctx.setFillColor(gray: 0.9, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        func label(_ s: String, at p: CGPoint, size: CGFloat, width: CGFloat? = nil) {
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: NSColor(white: 0.25, alpha: 1)]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
            let lw = CTLineGetTypographicBounds(line, nil, nil, nil)
            ctx.textPosition = CGPoint(x: width.map { p.x + max(0, ($0 - lw) / 2) } ?? p.x, y: p.y)   // centred over its column
            CTLineDraw(line, ctx)
        }
        // Core Graphics' origin is at the bottom: lay out from the top.
        var x = labelW + pad
        for (i, title) in columns.enumerated() {
            label(title, at: CGPoint(x: x, y: h - labelH + 10), size: 11, width: widths[i])
            x += widths[i] + pad
        }
        var top = labelH
        for (r, row) in rows.enumerated() {
            label(row.0, at: CGPoint(x: pad, y: h - top - 18), size: 13)
            var cx = labelW + pad
            for (i, image) in row.1.enumerated() {
                if let image {
                    let s = shown(image)
                    ctx.draw(image, in: CGRect(x: cx + (widths[i] - s.width) / 2, y: h - top - s.height, width: s.width, height: s.height))
                }
                cx += widths[i] + pad
            }
            top += heights[r] + pad
        }
        return ctx.makeImage()
    }
}
