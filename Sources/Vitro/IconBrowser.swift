import AppKit
import GlassRenderer
import QuickLookThumbnailing
import SwiftUI
import CryptoKit
import UniformTypeIdentifiers

// File ▸ Import Icon… (⇧⌘I): the icon browser, one window for every place Vitro takes icons from: the apps on this Mac,
// the system's graphic, type and other icons, Calendar and Clock as the Dock draws them, each installed Simulator
// runtime, and Icon Composer files (recently used ones, found with Spotlight once allowed, and folders added by hand).
// Before it opens, every time, it reminds that icons belong to their owners.
//
// Layout (Finder-like): sources in the sidebar; the icons as a grid or a list, with search; an inspector with the
// selected icon's larger preview, its details, its options (Calendar's date, Clock's time, all languages) and the Import
// (or Open) button. A double-click or Return imports; files dropped on the window are imported or opened.
// The importers behind it are the ones the separate sheets used before (IconImport, GraphicIcons, CalendarIcon,
// ClockIcon, SimulatorIcons): this only lists, previews and calls them.

enum IconBrowser {
    static let windowID = "iconBrowser"

    /// The browser's window, if it is open.
    static var window: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(windowID) == true && $0.isVisible }
    }

    /// The editor's window (where an import lands).
    static var mainWindow: NSWindow? {
        NSApp.windows.filter { $0.identifier?.rawValue.hasPrefix(windowID) != true && $0.canBecomeMain && $0.isVisible }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    /// After an import or open from the browser: the editor comes forward, and if the document was replaced (not
    /// cancelled, no error) the browser closes, its work done.
    static func finish(_ store: Store, after replacements: Int) {
        let imported = store.replacements != replacements
        mainWindow?.makeKeyAndOrderFront(nil)
        if imported { window?.close() }
    }

    /// Whether the browser was the window in use when Vitro last went to the back.
    private static var wasKey = false
    private static var watching = false

    /// Vitro coming back to the front with the browser left in use: the browser comes back in front of the editor too.
    /// (Clicking the editor's window to come back, macOS brought forward only that window, the browser left behind it.)
    private static func watchActivation() {
        guard !watching else { return }
        watching = true
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { wasKey = window?.isKeyWindow == true }
        }
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                guard wasKey else { return }
                wasKey = false
                // (After the click that brought Vitro back has put its own window forward.)
                DispatchQueue.main.async { window?.makeKeyAndOrderFront(nil) }
            }
        }
    }

    /// Opens the browser: brings it forward if it is open, else shows the reminder first and opens it on Browse Icons.
    static func open(_ store: Store, warn: Bool = true) {
        watchActivation()
        if let w = window { w.makeKeyAndOrderFront(nil); return }
        if warn {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L("Icons Here Belong to Their Owners")
            alert.informativeText = L("Icons imported from apps, the system or the Simulator are for study and reference only. Don’t redistribute them or use them in your own products: doing so may infringe their owners’ copyrights and trademarks.")
            alert.addButton(withTitle: L("Browse Icons"))   // what it does, as macOS alerts name their buttons
            alert.addButton(withTitle: L("Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        store.browserRequest += 1   // ContentView opens the window (openWindow needs a view's environment)
    }
}

// MARK: - Model

enum BrowserSource: Hashable {
    case applications, graphic, types, systemStacks, dynamic
    case simulator(SimRuntime)
    case recent
    case folder(String)

    var title: String {
        switch self {
        case .applications: L("Applications")
        case .graphic: L("Graphic Icons")
        case .types: L("Document & Type Icons")
        case .systemStacks: L("Other System Icons")
        case .dynamic: L("Calendar & Clock")
        case .simulator(let r): r.name
        case .recent: L("Recent")
        case .folder(let p): FileManager.default.displayName(atPath: p)
        }
    }

    var symbol: String {
        switch self {
        case .applications: "square.grid.3x3"
        case .graphic: "gearshape"
        case .types: "doc"
        case .systemStacks: "square.stack.3d.up"
        case .dynamic: "calendar"
        case .simulator(let r): ["watchOS": "applewatch", "tvOS": "appletv", "xrOS": "visionpro", "visionOS": "visionpro"][r.platform] ?? "iphone"
        case .recent: "clock"
        case .folder: "folder"
        }
    }
}

struct BrowserItem: Identifiable, Hashable {
    enum What: Hashable {
        case app(String)                 // a .app on this Mac
        case sim(SimApp, folder: String, generation: Int)   // a simulator runtime's app or stack, its thumbnail's folder,
                                                            // the design generation its system draws in
        case graphic(GraphicRecipe)
        case calendar, clock
        case file(String)                // an Icon Composer file
    }
    var id: String
    var title: String
    var kind: String     // what the list's Kind column says
    var detail: String   // where it comes from: a path, a type identifier, a symbol
    var what: What

    var isFile: Bool { if case .file = what { true } else { false } }
    /// Imported through IconImport (where "all languages" applies).
    var importsCatalog: Bool {
        switch what {
        case .app, .sim: true
        case .graphic(let r): r.stack != nil
        default: false
        }
    }
}

/// The apps on this Mac that have an icon to import, by name (scanned once per launch).
enum MacApps {
    private static var known: [BrowserItem]?
    private static let lock = NSLock()

    static func items() -> [BrowserItem] {
        lock.lock(); if let k = known { lock.unlock(); return k }; lock.unlock()
        let fm = FileManager.default
        var bundles: [String] = []
        func collect(_ dir: String, depth: Int) {
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where !name.hasPrefix(".") {
                let path = dir + "/" + name
                if name.hasSuffix(".app") { bundles.append(path) }
                else if depth > 1, (try? fm.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeDirectory { collect(path, depth: depth - 1) }
            }
        }
        collect("/Applications", depth: 2)
        collect("/System/Applications", depth: 2)
        collect(fm.homeDirectoryForCurrentUser.path + "/Applications", depth: 2)
        // Apps inside apps: Xcode keeps Icon Composer, Instruments, Create ML, Accessibility Inspector, FileMerge and
        // DeviceHub in Xcode.app/Contents/Applications (any Xcode, beta or not, and any other app doing the same).
        // (Only there: other apps' helpers elsewhere in them wear the app's own icon, or a crash reporter's.)
        for app in bundles { collect(app + "/Contents/Applications", depth: 1) }
        // The system's apps wherever they are: CoreServices and its Applications folder (Directory Utility, Keychain
        // Access…), Remote Management, Input Methods, Services, ColorSync's Display Calibrator, and the apps inside
        // frameworks and bundles (Live Captions, iCloud Drive, Accessibility Tutorial, Wish…).
        var system = Set<String>()
        for path in SystemApps.find("/System/Library", depth: 3) + SystemApps.find("/Library/Apple/System/Library", depth: 3) {
            let real = (path as NSString).resolvingSymlinksInPath   // (a framework's Resources is Versions/A/Resources)
            if system.insert(real).inserted { bundles.append(real) }
        }
        var found = [BrowserItem?](repeating: nil, count: bundles.count)
        let results = NSLock()
        DispatchQueue.concurrentPerform(iterations: bundles.count) { i in
            let path = bundles[i]
            guard let source = try? IconImport.source(for: URL(fileURLWithPath: path)) else { return }
            let names = (try? IconImport.stackNames(source.catalog)) ?? []
            let layered = source.iconName.map(names.contains) ?? (names.count == 1)
            let item = BrowserItem(id: path, title: source.title, kind: layered ? "Icon Composer" : "Flat",
                                   detail: path, what: .app(path))
            results.lock(); found[i] = item; results.unlock()
        }
        var seen = Set<String>()
        let out = found.compactMap { $0 }.filter { seen.insert($0.title + "|" + $0.detail).inserted }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        lock.lock(); known = out; lock.unlock()
        return out
    }
}

/// The apps in a part of the system: in its folders (`depth` levels of plain folders) and inside its bundles — a
/// framework's Resources, Support, Helpers… (in Versions/Current too), an app's Contents/Resources, a bundle's
/// Contents/Support — as far down as bundles go. Found as the folders lie, not by walking every file (2.5 s for
/// /System/Library); 0.7 s, every app a full walk finds.
enum SystemApps {
    private static let bundles: Set<String> = ["framework", "bundle", "prefPane", "fs", "app", "plugin", "appex"]
    private static let holders: Set<String> = ["Resources", "Support", "Helpers", "Agents", "SharedSupport", "Frameworks",
                                               "Applications", "PlugIns", "LoginItems", "Library"]

    static func find(_ dir: String, depth: Int) -> [String] {
        let names = list(dir).filter { $0 != "Templates" && $0 != "Caches" }   // (Templates: copies of /Library's)
        var parts = [[String]](repeating: [], count: names.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: names.count) { i in
            var out: [String] = []
            let n = names[i], p = dir + "/" + n, e = (n as NSString).pathExtension
            if e == "app" { out.append(p) }
            if bundles.contains(e) { level(p, holdersToo: true, into: &out) }
            else if depth > 1, e.isEmpty, (try? FileManager.default.attributesOfItem(atPath: p)[.type] as? FileAttributeType) == .typeDirectory {
                out += find(p, depth: depth - 1)
            }
            lock.lock(); parts[i] = out; lock.unlock()
        }
        return parts.flatMap { $0 }
    }

    private static func list(_ dir: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { !$0.hasPrefix(".") }
    }

    /// A level of a bundle (itself, Contents, Versions/Current, or one of the holders in them).
    private static func level(_ dir: String, holdersToo: Bool, into out: inout [String]) {
        for n in list(dir) {
            let p = dir + "/" + n, e = (n as NSString).pathExtension
            if e == "app" { out.append(p) }
            if bundles.contains(e) { level(p, holdersToo: true, into: &out) }
            else if holdersToo, holders.contains(n) { level(p, holdersToo: false, into: &out) }
            else if holdersToo, n == "Contents" { level(p, holdersToo: true, into: &out) }
            else if holdersToo, n == "Versions" { level(p + "/Current", holdersToo: true, into: &out) }
        }
    }
}

/// Icon Composer files: recently used ones (Spotlight, by last-used date) and those in a folder.
enum IconFiles {
    static let type = "com.apple.iconcomposer.icon"
    static let days = 90

    /// Folders whose files Recent leaves out: temporary ones always, others the user hid.
    static func hidden(_ path: String) -> Bool {
        let temp = [FileManager.default.temporaryDirectory.path, "/private/var/folders", "/var/folders", "/private/tmp",
                    ImportsFolder.root.path, SimulatorIcons.cacheRoot.deletingLastPathComponent().path]
        if temp.contains(where: { !$0.isEmpty && path.hasPrefix($0) }) || path.contains("/.Trash/") { return true }
        return hiddenFolders.contains { path.hasPrefix($0 + "/") }
    }

    static var hiddenFolders: [String] {
        get { UserDefaults.standard.stringArray(forKey: "browserHiddenFolders") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "browserHiddenFolders") }
    }

    static var folders: [String] {
        get { UserDefaults.standard.stringArray(forKey: "browserFolders") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "browserFolders") }
    }

    /// Spotlight's Icon Composer files used in the last `days` days, most recent first (the query Finder's Recents makes).
    @MainActor static func recent() async -> [BrowserItem] {
        let rows: [(String, Date)] = await withCheckedContinuation { done in
            let q = NSMetadataQuery()
            q.predicate = NSPredicate(fromMetadataQueryString: "kMDItemContentType == '\(type)' && kMDItemLastUsedDate >= $time.today(-\(days))")
            q.searchScopes = [NSMetadataQueryLocalComputerScope]
            var token: NSObjectProtocol?
            let finish: @MainActor @Sendable () -> Void = {
                guard let observer = token else { return }
                token = nil
                NotificationCenter.default.removeObserver(observer)
                q.disableUpdates()
                q.stop()
                var out: [(String, Date)] = []
                for case let item as NSMetadataItem in q.results {
                    guard let path = item.value(forAttribute: NSMetadataItemPathKey) as? String else { continue }
                    out.append((path, item.value(forAttribute: "kMDItemLastUsedDate") as? Date ?? .distantPast))
                }
                done.resume(returning: out)
            }
            token = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: q, queue: .main) { _ in
                MainActor.assumeIsolated { finish() }
            }
            if !q.start(), let observer = token {
                token = nil
                NotificationCenter.default.removeObserver(observer)
                done.resume(returning: [])
            }
        }
        let f = RelativeDateTimeFormatter()
        return rows.filter { !hidden($0.0) && FileManager.default.fileExists(atPath: $0.0) }.sorted { $0.1 > $1.1 }
            .map { item($0.0, kind: "Opened " + f.localizedString(for: $0.1, relativeTo: Date())) }
    }

    /// The Icon Composer files in a folder and its subfolders (not inside packages), by name.
    static func inFolder(_ path: String, limit: Int = 3000) -> [BrowserItem] {
        let fm = FileManager.default
        guard let walk = fm.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: nil,
                                       options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [BrowserItem] = []
        for case let url as URL in walk where url.pathExtension.lowercased() == "icon" {
            out.append(item(url.path, kind: "Icon file"))
            if out.count >= limit { break }
        }
        return out.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    static func item(_ path: String, kind: String) -> BrowserItem {
        let url = URL(fileURLWithPath: path)
        return BrowserItem(id: path, title: url.deletingPathExtension().lastPathComponent, kind: kind,
                           detail: (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath, what: .file(path))
    }
}

// MARK: - Pictures

/// What the browser's pictures show (the toolbar's Appearance): one of Icon Composer's six appearances, Tinted with the
/// editor's tint.
struct BrowserLook: Hashable {
    var appearance = Appearance.default
    var tint = Tint()
    var graphic: GRGraphicAppearance {
        switch appearance {
        case .default: .light
        case .dark: .dark
        case .clear: .clearLight
        case .clearDark: .clearDark
        case .tinted: .tintedLight
        case .tintedDark: .tintedDark
        }
    }
    var key: String { appearance == .default ? "" : "|" + appearance.rawValue + (appearance.isTinted ? "|\(tint.position)|\(tint.strength)" : "") }
}

private struct BrowserLookKey: EnvironmentKey { static let defaultValue = BrowserLook() }
extension EnvironmentValues {
    var browserLook: BrowserLook {
        get { self[BrowserLookKey.self] }
        set { self[BrowserLookKey.self] = newValue }
    }
}

/// Thumbnails (and the inspector's larger preview), made off the main thread and kept for the window's life.
enum BrowserPictures {
    private static let cache = NSCache<NSString, NSImage>()

    static func key(_ item: BrowserItem, points: CGFloat, calendar: CalendarIconOptions, clock: ClockIconOptions,
                    look: BrowserLook = BrowserLook()) -> String {
        switch item.what {
        case .calendar: "\(item.id)|\(points)|\(calendar.hashValue)" + look.key
        case .clock: "\(item.id)|\(points)|\(clock.hashValue)" + look.key
        default: "\(item.id)|\(points)" + look.key
        }
    }

    static func cached(_ key: String) -> NSImage? { cache.object(forKey: key as NSString) }

    private static let marginLock = NSLock()
    nonisolated(unsafe) private static var margins: [ObjectIdentifier: CGFloat] = [:]

    /// The clear part under a picture's artwork, as a share of its height: the rows under the lowest one that is more
    /// than half opaque (a soft shadow under it does not count).
    static func clearBelow(_ image: NSImage) -> CGFloat {
        let id = ObjectIdentifier(image)
        marginLock.lock(); if let m = margins[id] { marginLock.unlock(); return m }; marginLock.unlock()
        let side = 128
        var rect = CGRect(x: 0, y: 0, width: side, height: side)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return 0 }
        var alpha = [UInt8](repeating: 0, count: side * side)
        let found: CGFloat = alpha.withUnsafeMutableBytes { buf -> CGFloat in
            guard let ctx = CGContext(data: buf.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return 0 }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            let p = buf.bindMemory(to: UInt8.self)
            for row in (0..<side).reversed() {   // memory row 0 is the top
                for x in 0..<side where p[row * side + x] > 128 { return CGFloat(side - 1 - row) / CGFloat(side) }
            }
            return 0
        }
        marginLock.lock(); margins[id] = found; marginLock.unlock()
        return found
    }

    /// At most three pictures made at once, in the order asked for; one whose cell has scrolled out of view (its task
    /// cancelled) is skipped. Before, every cell a fast scroll passed started a render of its own at once.
    private static let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .userInitiated
        return q
    }()
    private final class Flag: @unchecked Sendable { var cancelled = false }
    private static let old = LaunchEnvironment.values["VITRO_BROWSEROLD"] != nil

    /// The item's picture about `points` wide (2× pixels), as a bitmap ready to draw.
    static func picture(_ item: BrowserItem, points: CGFloat, calendar: CalendarIconOptions, clock: ClockIconOptions,
                        look: BrowserLook = BrowserLook()) async -> NSImage? {
        let k = key(item, points: points, calendar: calendar, clock: clock, look: look)
        if let hit = cached(k) { return hit }
        if old {   // VITRO_BROWSEROLD: as before (comparison): every picture at once, drawn when shown
            let image = await Task.detached(priority: .userInitiated) { () -> NSImage? in
                return make(item, points: points, calendar: calendar, clock: clock, look: look)
            }.value
            if let image { cache.setObject(image, forKey: k as NSString) }
            return image
        }
        let flag = Flag()
        let image: NSImage? = await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                queue.addOperation {
                    guard !flag.cancelled else { done.resume(returning: nil); return }
                    done.resume(returning: decoded(make(item, points: points, calendar: calendar, clock: clock, look: look), points))
                }
            }
        } onCancel: { flag.cancelled = true }
        if let image { cache.setObject(image, forKey: k as NSString) }
        return image
    }

    /// Drawn here, off the main thread, into a bitmap of the pixels it shows at: an app's icon from NSWorkspace (and a
    /// PNG read from disk) is drawn only when first shown, which was on the main thread, while scrolling.
    private static func decoded(_ image: NSImage?, _ points: CGFloat) -> NSImage? {
        guard let image else { return nil }
        let px = Int(points * 2)
        var rect = CGRect(x: 0, y: 0, width: px, height: px)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil), cg.width > 0, cg.height > 0,
              let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return image }
        ctx.interpolationQuality = .high
        let k = min(Double(px) / Double(cg.width), Double(px) / Double(cg.height))
        let w = Double(cg.width) * k, h = Double(cg.height) * k
        ctx.draw(cg, in: CGRect(x: (Double(px) - w) / 2, y: (Double(px) - h) / 2, width: w, height: h))
        guard let out = ctx.makeImage() else { return image }
        return NSImage(cgImage: out, size: NSSize(width: points, height: points))
    }

    private static func ns(_ image: CGImage?, _ points: CGFloat) -> NSImage? {
        image.map { NSImage(cgImage: $0, size: NSSize(width: points, height: points)) }
    }

    /// One item's picture in `look`'s appearance: as the system draws it (IconServices for apps, type icons, graphic
    /// icons, Calendar and Clock; IconRendering for a catalog's stack), an Icon Composer file by Icon Composer's Quick
    /// Look in Default and by Vitro's renderer in the others (Quick Look draws Default only).
    private static func make(_ item: BrowserItem, points: CGFloat, calendar: CalendarIconOptions, clock: ClockIconOptions,
                             look: BrowserLook) -> NSImage? {
        let small = points <= 80, plain = look.appearance == .default, a = look.graphic
        if look.appearance.isTinted { GRGraphicIcon.setTintColor(look.tint.cgColor) }
        switch item.what {
        case .app(let path):
            if !plain { return ns(GRGraphicIcon.renderApp(URL(fileURLWithPath: path), appearance: a, rightToLeft: false, points: points), points) }
            let image = NSWorkspace.shared.icon(forFile: path)
            image.size = NSSize(width: points, height: points)
            return image
        case .sim(let app, let folder, let generation):
            // Drawn by the renderer at every size, in the runtime's own design generation (iOS 26: Gen 26). The
            // catalog's pre-rendered flat icon was the small picture: Apple renders those in Gen 26 whatever the
            // runtime (iOS 27.2's too, `--simgen`), so small and large pictures of iOS 27 apps did not match.
            // Kept on disk in the runtime's cache folder (a runtime does not change): drawn once, then read back as
            // quickly as the pre-rendered pictures were (drawn during a scroll, they arrived while it went on).
            let tint = look.appearance.isTinted ? "-\(look.tint.position)-\(look.tint.strength)" : ""
            let name = "v3-\(generation)-\(look.appearance.rawValue)\(tint)-\(Int(points * 2))-" + Self.digest(app.id) + ".png"
            let file = URL(fileURLWithPath: folder).appendingPathComponent("live").appendingPathComponent(name)
            if let kept = NSImage(contentsOf: file) { kept.size = NSSize(width: points, height: points); return kept }
            guard let made = simPicture(app, points: points, appearance: a, generation: generation) else { return nil }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = Rasterizer.writePNG(made, to: file)
            return ns(made, points)
        case .graphic(let r):
            if plain, small { return GraphicIcons.thumbnail(r) }
            if r.stack != nil { return ns(GraphicIcons.systemRender(r, appearance: a, points: points), points) }
            var render: Unmanaged<CGImage>?
            guard (try? GRGraphicIcon.stack(forRecipe: r.recipe, appearance: a, points: points, render: &render)) != nil else { return nil }
            return ns(render?.takeRetainedValue(), points)
        case .calendar:
            return ns(CalendarIcon.render(calendar, appearance: a, points: points), points)
        case .clock:
            guard let r = ClockIcon.render(clock, appearance: a, points: points) else { return nil }
            let image = clock.secondHand ? ClockIcon.previewSecondHand(on: r, degrees: clock.angles.second, dark: look.appearance.isDark)
                                         : NSImage(cgImage: r, size: NSSize(width: r.width, height: r.height))
            image.size = NSSize(width: points, height: points)
            return image
        case .file(let path):
            if plain { return fileThumbnail(path, points: points) }
            return fileRender(path, points: points, look: look)
        }
    }

    /// An Icon Composer file drawn by Vitro in `look` (its tint for Tinted), laid out as Quick Look draws it: the
    /// macOS icon body (824 of 1024) centred, so the appearances line up with the Default thumbnail.
    private static func fileRender(_ path: String, points: CGFloat, look: BrowserLook) -> NSImage? {
        guard var doc = try? IconFile.read(URL(fileURLWithPath: path)) else { return nil }
        doc.appearance = look.appearance
        doc.tint = look.tint
        doc.showCurrent()
        let side = Int(points * 2), body = Double(side) * 824 / 1024
        guard let image = RenderEngine().render(doc, scale: body / max(doc.canvasWidth, 1), cached: false).image,
              let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        let w = Double(image.width), h = Double(image.height), k = body / max(w, h)
        ctx.draw(image, in: CGRect(x: (Double(side) - w * k) / 2, y: (Double(side) - h * k) / 2, width: w * k, height: h * k))
        return ns(ctx.makeImage(), points)
    }

    private static func digest(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// A simulator row drawn by the renderer from its catalog (its layer stack, else its flat icon).
    /// A simulator app's picture laid out as macOS lays out an app icon: the icon (full bleed as iOS draws it) at 824 of
    /// 1024 points, centred, so it sits among the Mac's apps at their size (full bleed it was 1024 / 824, a quarter,
    /// larger: most visible in Cover Flow). A flat icon (the catalog's square) is cut to the icon's shape here.
    private static func simPicture(_ app: SimApp, points: CGFloat, appearance: GRGraphicAppearance, generation: Int) -> CGImage? {
        let side = Int(points * 2), body = (Double(side) * 824 / 1024).rounded()
        guard let icon = simRender(app, pixels: body, appearance: appearance, generation: generation),
              let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        let rect = CGRect(x: (Double(side) - body) / 2, y: (Double(side) - body) / 2, width: body, height: body)
        // (A watch app's: round, as watchOS draws it; the renderer draws a watch stack round itself.)
        if !app.layered && app.stack == nil {
            ctx.addPath(app.watch == true ? CGPath(ellipseIn: rect, transform: nil) : ConcentricRing.continuous(rect, body * 0.225))
            ctx.clip()
        }
        ctx.draw(icon, in: rect)
        return ctx.makeImage()
    }

    private static func simRender(_ app: SimApp, pixels: CGFloat, appearance: GRGraphicAppearance = .light, generation: Int = 27) -> CGImage? {
        var catalog: URL?, name: String?
        if let stack = app.stack, let car = app.catalog {
            catalog = URL(fileURLWithPath: car); name = stack
        } else if let source = try? IconImport.source(for: URL(fileURLWithPath: app.path)) {
            catalog = source.catalog
            let names = (try? IconImport.stackNames(source.catalog)) ?? []
            name = source.iconName.flatMap { names.contains($0) ? $0 : nil } ?? names.first ?? source.iconName
        }
        guard let catalog, let name, let c = try? GRCatalog(url: catalog) else { return nil }
        if c.iconStackNames().contains(name) {
            let deviceClass = c.isWatchStack(name) ? Platform.watch.deviceClass : 0   // (a watch stack: round)
            return c.renderStack(name, appearance: appearance, pixels: pixels, deviceClass: deviceClass, generation: generation)
        }
        return c.flatIcon(name)
    }

    /// Icon Composer's own thumbnail of a file (its Quick Look extension), else the file's icon. (On the picture queue:
    /// waits for Quick Look.)
    private static func fileThumbnail(_ path: String, points: CGFloat) -> NSImage? {
        let request = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: points, height: points),
                                                   scale: 2, representationTypes: .thumbnail)
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var made: NSImage?
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { t, _ in made = t?.nsImage; done.signal() }
        done.wait()
        if let made { return made }
        let image = NSWorkspace.shared.icon(forFile: path)
        image.size = NSSize(width: points, height: points)
        return image
    }
}

// MARK: - Window

enum BrowserLayout: String { case grid, list, coverFlow }

struct IconBrowserView: View {
    let store: Store
    // Self-test (--browser): where it starts, what it searches, whether it imports the first match.
    static var initialSource: BrowserSource?
    static var initialSearch = ""
    static var importFirst = false
    static var selectFirst = false
    static var autoScroll = false   // --browserscroll: scroll the grid through once loaded, timing the main thread
    static var keys: [UInt16] = []   // --browserkeys right,right,…: key presses sent to the window once loaded
    static var scrubTo: Double?      // --browserscrub f: Cover Flow's scroller dragged to f (0…1) over 2 s, held 4 s, let go
    static var flowTest = false      // --browserflow: Cover Flow scrolled smoothly twice, frames counted (FrameMeter)
    static var toggleTest = false    // --browsertoggle: the sidebar hidden and shown, then the inspector, 3 s apart
    static var switchTest = false    // --browserswitch: the source changed every 2.5 s (Applications, Graphic Icons, a simulator, Applications)
    static var reloadTest = false    // --browserreload: cover 21 chosen, then the list loaded again and another source shown
    static var coverFlowTracker: CoverFlowTracker?   // (Cover Flow's, for --browserreload)
    static var reloadStarted = false
    static var swipeTest = false     // --flowswipe: trackpad swipes sent to Cover Flow (in the app, not the system's input)
    static var cycleTest = false     // --browsercycle n: the browser opened and closed n times, as File ▸ Import Icon… does

    @State private var source: BrowserSource? = IconBrowserView.initialSource ?? .applications
    @State private var items: [BrowserItem] = []
    @State private var loading = false
    @State private var note = ""
    @State private var search = IconBrowserView.initialSearch
    @State private var selection: BrowserItem.ID?
    @State private var runtimes: [SimRuntime] = []
    @State private var folders = IconFiles.folders
    @State private var inspector = true
    @State private var columns = NavigationSplitViewVisibility.automatic
    @State private var calendarOptions = CalendarIconOptions()
    @State private var clockOptions = ClockIconOptions()
    @AppStorage("browserLayout") private var layout = BrowserLayout.grid
    @AppStorage("browserRecentAllowed") private var recentAllowed = false
    @AppStorage("browserAppearance") private var appearance = Appearance.default   // (a test sets it with -browserAppearance)
    @State private var reload = 0

    private var shown: [BrowserItem] {
        // Letters and digits only, so "wi-fi" finds the wifi symbol and "screen time" finds screen-time.
        func fold(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let q = fold(search)
        guard !q.isEmpty else { return items }
        // Names, kinds, symbols and identifiers; of a path only its last part ("app" found every app by its folder).
        func last(_ s: String) -> String { s.hasPrefix("/") || s.hasPrefix("~") ? URL(fileURLWithPath: s).lastPathComponent : s }
        return items.filter { fold($0.title).contains(q) || fold(last($0.detail)).contains(q) || fold($0.kind).contains(q) || fold(last($0.id)).contains(q) }
    }

    private var selected: BrowserItem? { selection.flatMap { id in items.first { $0.id == id } } }
    private var subtitle: String {
        loading ? "" : [note, appearance == .default ? "" : appearance.title].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebar
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 320)
        } detail: {
            content
                .navigationTitle(source?.title ?? "Icons")
                .navigationSubtitle(subtitle)
                .searchable(text: $search, placement: .toolbar, prompt: "Search")
                // Over Cover Flow the black stage reaches under the toolbar, where the window's title (drawn in the
                // window's light appearance) does not show: the same title is drawn light in its place.
                .toolbar(removing: layout == .coverFlow ? .title : nil)
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        Picker("View", selection: $layout) {
                            // (Segments read their symbol's name to VoiceOver unless labelled again.)
                            Label("Icons", systemImage: "square.grid.2x2").accessibilityLabel("Icons").tag(BrowserLayout.grid)
                            Label("List", systemImage: "list.bullet").accessibilityLabel("List").tag(BrowserLayout.list)
                            Label("Cover Flow", systemImage: "rectangle.stack").accessibilityLabel("Cover Flow").tag(BrowserLayout.coverFlow)
                        }
                        .pickerStyle(.segmented)
                        .help("Show as icons, as a list or in Cover Flow")
                    }
                    if layout == .coverFlow {
                        ToolbarItem(placement: .navigation) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(source?.title ?? "Icons").font(.headline)
                                if !subtitle.isEmpty { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
                            }
                            .lineLimit(1)
                            .padding(.leading, 6)
                            .environment(\.colorScheme, .dark)
                        }
                        .sharedBackgroundVisibility(.hidden)
                        ToolbarSpacer(.flexible)   // the buttons stay at the right, as with the window's title
                    }
                    ToolbarItem {
                        Menu {
                            Picker("Appearance", selection: $appearance) {
                                ForEach(Appearance.allCases, id: \.self) { a in
                                    Text(a.title).tag(a)
                                    if a == .dark || a == .clearDark { Divider() }
                                }
                            }
                            .pickerStyle(.inline)
                        } label: {
                            Label("Appearance", systemImage: appearance.isDark ? "circle.lefthalf.filled.inverse" : "circle.lefthalf.filled")
                        }
                        .help("Appearance")
                    }
                    ToolbarItem {
                        Button { store.importIcon() } label: { Label("Import from File…", systemImage: "document.badge.plus") }
                    }
                }
        }
        .inspector(isPresented: $inspector) {
            // The column sizes its contents. Switching from No Selection to the form as icons arrive
            // mustn't change the sizing constraints of the window's split view.
            Color.clear
                .overlay { BrowserInspector(item: selected, calendar: $calendarOptions, clock: $clockOptions, open: open) }
                .inspectorColumnWidth(min: 260, ideal: 290, max: 380)
                .toolbar {
                    ToolbarItem {
                        Button { inspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.trailing") }
                            .help(inspector ? "Hide the inspector" : "Show the inspector")
                    }
                }
        }
        .frame(minWidth: 860, minHeight: 520)
        .environment(\.browserLook, BrowserLook(appearance: appearance, tint: store.document.tint))
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            let before = store.replacements
            if url.pathExtension.lowercased() == "icon" { store.open(url) } else { store.importIcon(from: url) }
            IconBrowser.finish(store, after: before)
            return true
        }
        .task {
            // In front when it opens (opened from a background app, or after the reminder, it could stay behind).
            NSApp.activate()
            IconBrowser.window?.makeKeyAndOrderFront(nil)
            runtimes = await Task.detached { SimulatorIcons.runtimes() }.value
        }
        .task(id: LoadKey(source: source, reload: reload, allowed: recentAllowed)) { await load() }
        .task(id: runtimes.count) {   // --flowswipe
            guard IconBrowserView.swipeTest, !runtimes.isEmpty else { return }
            IconBrowserView.swipeTest = false
            try? await Task.sleep(for: .seconds(3))
            guard let w = IconBrowser.window, let view = w.contentView else { return }
            // The stage's middle, in the window: a third of the way down.
            let at = NSPoint(x: view.bounds.midX, y: view.bounds.height * 0.72)
            @MainActor func send(_ dx: Int32, phase: Int64, momentum: Int64) {
                guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: dx, wheel3: 0) else { return }
                cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
                cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
                cg.location = CGPoint(x: at.x, y: (NSScreen.screens.first?.frame.height ?? 0) - at.y)
                if let e = NSEvent(cgEvent: cg) { w.sendEvent(e) }
            }
            @MainActor func report(_ step: String) {
                guard let t = IconBrowserView.coverFlowTracker else { return }
                print(String(format: "%@: title %d, covers at %.3f, selected %d", step, t.centre + 1, t.offset / 176 + 1,
                             (items.firstIndex { $0.id == selection } ?? -1) + 1)); fflush(stdout)
            }
            for (name, dx, frames, momentumFrames) in [("slow swipe", Int32(-6), 40, 0), ("fling", Int32(-40), 12, 50), ("back", Int32(25), 15, 30)] {
                send(0, phase: 128, momentum: 0)   // may begin
                send(dx, phase: 1, momentum: 0)    // began
                for _ in 0..<frames { send(dx, phase: 2, momentum: 0); try? await Task.sleep(for: .milliseconds(16)) }
                send(0, phase: 4, momentum: 0)     // ended
                if momentumFrames > 0 {
                    var v = Double(dx)
                    send(Int32(v), phase: 0, momentum: 1)
                    for _ in 0..<momentumFrames { v *= 0.93; send(Int32(v.rounded()), phase: 0, momentum: 2); try? await Task.sleep(for: .milliseconds(16)) }
                    send(0, phase: 0, momentum: 3)
                }
                try? await Task.sleep(for: .seconds(2))
                report(name)
            }
            print("swipe done"); fflush(stdout)
        }
        .task(id: runtimes.count) {   // --browserreload
            guard IconBrowserView.reloadTest, !IconBrowserView.reloadStarted, !runtimes.isEmpty else { return }
            IconBrowserView.reloadStarted = true
            try? await Task.sleep(for: .seconds(3))
            guard items.count > 21 else { print("reload: too few items"); return }
            @MainActor func report(_ step: String) {
                guard let tracker = IconBrowserView.coverFlowTracker else { return }
                print(String(format: "%@: title %d, covers at %.3f", step, tracker.centre + 1, tracker.offset / 176 + 1)); fflush(stdout)
            }
            selection = items[20].id
            try? await Task.sleep(for: .seconds(2))
            report("chosen 21")
            reload += 1
            try? await Task.sleep(for: .seconds(3))
            report("loaded again")
            selection = items[20].id
            try? await Task.sleep(for: .seconds(2))
            report("chosen 21 again")
            // Closed and opened again, as after an import.
            let store = store
            Task { @MainActor in
                IconBrowser.window?.close()
                try? await Task.sleep(for: .seconds(1.5))
                IconBrowser.open(store, warn: false)
                for k in 1...3 {
                    try? await Task.sleep(for: .seconds(2))
                    report("reopened \(k)")
                }
                print("reload done"); fflush(stdout)
            }
        }
        .task(id: runtimes.count) {   // --browserswitch
            guard IconBrowserView.switchTest, !runtimes.isEmpty else { return }
            IconBrowserView.switchTest = false
            try? await Task.sleep(for: .seconds(3))
            if let w = IconBrowser.window, let screen = w.screen {   // top-left origin, as screencapture -R takes it
                let f = w.frame
                print(String(format: "browser frame %.0f,%.0f,%.0f,%.0f", f.minX, screen.frame.maxY - f.maxY, f.width, f.height)); fflush(stdout)
            }
            try? await Task.sleep(for: .seconds(1))
            for s in [BrowserSource.graphic, .simulator(runtimes[0]), .applications, .types] {
                print("switch to \(s.title)"); fflush(stdout)
                source = s
                try? await Task.sleep(for: .seconds(2.5))
            }
            print("switch done"); fflush(stdout)
        }
        .task(id: items.count) {   // --browsertoggle
            guard IconBrowserView.toggleTest, items.count > 40 else { return }
            IconBrowserView.toggleTest = false
            try? await Task.sleep(for: .seconds(2))
            if items.count > 45 { selection = items[44].id }   // a cover in the middle
            try? await Task.sleep(for: .seconds(2))
            print("toggle start, browser window \(IconBrowser.window?.windowNumber ?? 0)"); fflush(stdout)
            if let w = IconBrowser.window, let screen = w.screen {   // top-left origin, as screencapture -R takes it
                let f = w.frame
                print(String(format: "browser frame %.0f,%.0f,%.0f,%.0f", f.minX, screen.frame.maxY - f.maxY, f.width, f.height)); fflush(stdout)
            }
            for step in ["sidebar", "sidebar", "inspector", "inspector"] {
                if step == "sidebar" {
                    withAnimation { columns = columns == .detailOnly ? .all : .detailOnly }
                } else {
                    inspector.toggle()
                }
                print("toggled \(step), selected before: \(items.firstIndex { $0.id == selection }.map { $0 + 1 } ?? 0)"); fflush(stdout)
                try? await Task.sleep(for: .seconds(3))
            }
            print("toggle done, selected: \(items.firstIndex { $0.id == selection }.map { $0 + 1 } ?? 0)"); fflush(stdout)
        }
    }

    private struct LoadKey: Equatable { var source: BrowserSource?; var reload: Int; var allowed: Bool }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $source) {
            Section("This Mac") {
                ForEach([BrowserSource.applications, .graphic, .types, .systemStacks, .dynamic], id: \.self) { s in
                    Label(s.title, systemImage: s.symbol).tag(s)
                }
            }
            if !runtimes.isEmpty {
                Section("Simulator") {
                    ForEach(runtimes) { r in
                        // Two runtimes of one version (a beta and its release) are told apart by their builds.
                        let twin = runtimes.filter { $0.name == r.name }.count > 1
                        Label(twin ? "\(r.name) (\(r.build))" : r.name, systemImage: BrowserSource.simulator(r).symbol).tag(BrowserSource.simulator(r))
                            .help("\(r.name) (\(r.build))")
                    }
                }
            }
            Section("Icon Files") {
                Label("Recent", systemImage: "clock").tag(BrowserSource.recent)
                ForEach(folders, id: \.self) { f in
                    Label(BrowserSource.folder(f).title, systemImage: "folder").tag(BrowserSource.folder(f))
                        .help((f as NSString).abbreviatingWithTildeInPath)
                        .contextMenu {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f)]) }
                            Button("Remove from Sidebar") { removeFolder(f) }
                        }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button { addFolder() } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .help("Add a folder of Icon Composer files")
                Spacer()
            }
            .padding(10)
        }
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add"
        panel.message = "Choose a folder of Icon Composer files."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if !folders.contains(url.path) { folders.append(url.path); IconFiles.folders = folders }
        source = .folder(url.path)
    }

    private func removeFolder(_ f: String) {
        folders.removeAll { $0 == f }
        IconFiles.folders = folders
        if source == .folder(f) { source = .recent }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if source == .recent && !recentAllowed {
            RecentConsent { recentAllowed = true }
        } else if layout == .coverFlow {
            // Kept while a source loads or has nothing to show, its stage black with the message on it: swapped for the
            // light progress and empty views and back, the stage flashed at every change of source.
            BrowserCoverFlow(items: loading ? [] : shown, selection: $selection, calendar: calendarOptions, clock: clockOptions,
                             open: open, menu: menu, status: coverFlowStatus)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if source == .recent { recentFooter }
                }
        } else if loading {
            ProgressView(loadingText).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if items.isEmpty {
            ContentUnavailableView(emptyTitle, systemImage: source?.symbol ?? "questionmark", description: Text(emptyText))
        } else if shown.isEmpty {
            ContentUnavailableView.search(text: search)
        } else {
            Group {
                switch layout {
                case .grid: BrowserGrid(items: shown, selection: $selection, calendar: calendarOptions, clock: clockOptions, open: open, menu: menu)
                case .list: BrowserList(items: shown, selection: $selection, calendar: calendarOptions, clock: clockOptions, open: open, menu: menu)
                case .coverFlow: BrowserCoverFlow(items: shown, selection: $selection, calendar: calendarOptions, clock: clockOptions, open: open, menu: menu)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if source == .recent { recentFooter }
            }
        }
    }

    /// What Cover Flow's stage says in place of covers: loading, nothing here, nothing found.
    private var coverFlowStatus: CoverFlowStatus? {
        if loading { return CoverFlowStatus(title: loadingText, detail: nil, busy: true) }
        if items.isEmpty { return CoverFlowStatus(title: emptyTitle, detail: emptyText, busy: false) }
        if shown.isEmpty { return CoverFlowStatus(title: "No Results for “\(search)”", detail: "Check the spelling or try a new search.", busy: false) }
        return nil
    }

    @ViewBuilder private func menu(_ item: BrowserItem) -> some View {
        Button(item.isFile ? "Open" : "Import") { open(item) }
        Divider()
        switch item.what {
        case .app(let p), .file(let p):
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
        case .sim(let app, _, _):
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.catalog ?? app.path)]) }
        default: EmptyView()
        }
        if source == .recent, case .file(let p) = item.what {
            let folder = URL(fileURLWithPath: p).deletingLastPathComponent().path
            Button("Hide “\(FileManager.default.displayName(atPath: folder))” from Recent") {
                IconFiles.hiddenFolders.append(folder)
                reload += 1
            }
        }
    }

    private var recentFooter: some View {
        HStack {
            Text("Icon Composer files opened in the last \(IconFiles.days) days")
            Spacer()
            if !IconFiles.hiddenFolders.isEmpty {
                Button("Show Hidden Folders (\(IconFiles.hiddenFolders.count))") { IconFiles.hiddenFolders = []; reload += 1 }
                    .buttonStyle(.link)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.bar)
    }

    private var loadingText: String {
        switch source {
        case .applications?: "Reading the apps’ icons…"
        case .simulator?: "Reading the Simulator’s apps…"
        case .recent?: "Asking Spotlight…"
        case .folder?: "Looking for icon files…"
        default: "Finding icons…"
        }
    }

    private var emptyTitle: String {
        switch source {
        case .recent?: "No Recent Icon Files"
        case .folder?: "No Icon Files"
        default: "No Icons"
        }
    }

    private var emptyText: String {
        switch source {
        case .recent?: "Icon Composer files you open appear here."
        case .folder?: "This folder has no Icon Composer files."
        default: "There is nothing here to import."
        }
    }

    // MARK: Loading

    private func load() async {
        guard !Task.isCancelled else { return }
        guard let s = source, s != .recent || recentAllowed else {
            items = []
            selection = nil
            note = ""
            loading = false
            return
        }
        loading = true
        selection = nil
        let summary: String
        var found: [BrowserItem] = []
        switch s {
        case .applications:
            found = await Task.detached { MacApps.items() }.value
            summary = "\(found.count) apps · \(found.filter { $0.kind == "Icon Composer" }.count) Icon Composer"
        case .graphic, .types, .systemStacks:
            let recipes = await Task.detached { GraphicIcons.recipes().recipes }.value
            let picked = recipes.filter { r in
                switch s {
                case .graphic: r.stack == nil
                case .types: r.stack != nil && r.role == .type
                default: r.stack != nil && r.role != .type
                }
            }
            found = picked.map { r in
                BrowserItem(id: r.id, title: r.title, kind: r.stack == nil ? "Graphic icon" : kindName(r.role),
                            detail: r.stack == nil ? r.symbol : (r.stack ?? ""), what: .graphic(r))
            }
            summary = "\(found.count) icons"
        case .dynamic:
            found = [BrowserItem(id: "calendar", title: "Calendar", kind: "Any date", detail: "As the Dock draws it", what: .calendar),
                     BrowserItem(id: "clock", title: "Clock", kind: "Any time", detail: "As the Dock draws it", what: .clock)]
            summary = ""
        case .simulator(let r):
            let folder = SimulatorIcons.cacheFolder(r).path
            let apps = await Task.detached { SimulatorIcons.apps(in: r).apps }.value
            func rows(_ list: [SimApp]) -> [BrowserItem] {
                list.map { BrowserItem(id: $0.id, title: $0.name, kind: $0.kind, detail: $0.stack ?? URL(fileURLWithPath: $0.path).lastPathComponent,
                                       what: .sim($0, folder: folder, generation: r.generation)) }
            }
            guard !Task.isCancelled, self.source == s else { return }
            items = rows(apps)
            loading = false
            note = "\(apps.count) apps · finding other icons…"
            let others = await Task.detached { SimulatorIcons.others(in: r).apps }.value
            found = (rows(apps) + rows(others)).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            summary = "\(apps.count) apps · \(others.count) other icons"
        case .recent:
            found = await IconFiles.recent()
            summary = "\(found.count) files"
        case .folder(let path):
            found = await Task.detached { IconFiles.inFolder(path) }.value
            summary = "\(found.count) files"
        }
        // A detached scan may finish after a reload or a round trip to the same source.
        guard !Task.isCancelled, self.source == s else { return }
        note = summary
        items = found
        loading = false
        if Self.selectFirst, let first = shown.first { Self.selectFirst = false; selection = first.id }
        if !Self.keys.isEmpty, let w = IconBrowser.window {   // as typed: through the window, to whatever has focus
            let keys = Self.keys
            Self.keys = []
            try? await Task.sleep(for: .seconds(1.5))
            w.makeKeyAndOrderFront(nil)
            for code in keys {
                let chars: [UInt16: String] = [123: "\u{F702}", 124: "\u{F703}", 125: "\u{F701}", 126: "\u{F700}", 36: "\r"]
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: code == 36 ? [] : [.numericPad, .function],
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                                characters: chars[code] ?? "", charactersIgnoringModifiers: chars[code] ?? "", isARepeat: false, keyCode: code) {
                        NSApp.postEvent(e, atStart: false)
                    }
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
        if Self.importFirst, let first = shown.first {
            Self.importFirst = false
            selection = first.id
            try? await Task.sleep(for: .seconds(1))
            open(first)
        }
    }

    private func kindName(_ role: FoundStack.Role?) -> String {
        switch role {
        case .type?: "Type icon"
        case .alternate?: "Alternate icon"
        case .other?: "Unused icon"
        default: "System icon"
        }
    }

    // MARK: Import

    private func open(_ item: BrowserItem) {
        let c = calendarOptions, k = clockOptions
        // On the next turn: an importer may ask (which of a catalog's icons) or report, in an alert of its own.
        DispatchQueue.main.async {
            let before = store.replacements
            switch item.what {
            case .app(let path): store.importIcon(from: URL(fileURLWithPath: path))
            case .sim(let app, _, let generation):
                if let stack = app.stack, let car = app.catalog {
                    store.importStack(catalog: URL(fileURLWithPath: car), name: stack, title: app.name, generation: generation)
                } else {
                    store.importIcon(from: URL(fileURLWithPath: app.path), generation: generation)
                }
            case .graphic(let r): store.importGraphicIcon(r)
            case .calendar: store.importCalendarIcon(c)
            case .clock: store.importClockIcon(k)
            case .file(let path): store.open(URL(fileURLWithPath: path))
            }
            IconBrowser.finish(store, after: before)
        }
    }
}

/// Recent asks before it looks: Spotlight lists files from everywhere on the Mac.
private struct RecentConsent: View {
    let allow: () -> Void
    var body: some View {
        ContentUnavailableView {
            Label("Find Recent Icon Files?", systemImage: "clock")
        } description: {
            Text("Vitro uses Spotlight to find Icon Composer files opened in the last \(IconFiles.days) days. "
                 + "macOS may ask for access to folders such as Desktop and Documents.")
        } actions: {
            Button("Find Recent Icon Files", action: allow)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
    }
}

// MARK: - Grid and list

/// One item's picture, loaded when it shows.
struct BrowserThumbnail: View {
    let item: BrowserItem
    let points: CGFloat
    let calendar: CalendarIconOptions
    let clock: ClockIconOptions
    let look: BrowserLook
    @State private var image: NSImage?

    init(item: BrowserItem, points: CGFloat, calendar: CalendarIconOptions, clock: ClockIconOptions, look: BrowserLook = BrowserLook()) {
        self.item = item; self.points = points; self.calendar = calendar; self.clock = clock; self.look = look
        // From the cache when the cell is made: taken in its task, each cell scrolled into view laid out twice.
        _image = State(initialValue: BrowserPictures.cached(BrowserPictures.key(item, points: points, calendar: calendar, clock: clock, look: look)))
    }

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit) }
            else { RoundedRectangle(cornerRadius: points * 0.22, style: .continuous).fill(.quaternary).padding(points * 0.1) }
        }
        .frame(width: points, height: points)
        .task(id: BrowserPictures.key(item, points: points, calendar: calendar, clock: clock, look: look)) {
            let key = BrowserPictures.key(item, points: points, calendar: calendar, clock: clock, look: look)
            if let hit = BrowserPictures.cached(key) { if image !== hit { image = hit }; return }
            image = await BrowserPictures.picture(item, points: points, calendar: calendar, clock: clock, look: look)
        }
    }
}

private struct BrowserGrid<Menu: View>: View {
    let items: [BrowserItem]
    @Binding var selection: BrowserItem.ID?
    let calendar: CalendarIconOptions
    let clock: ClockIconOptions
    let open: (BrowserItem) -> Void
    @ViewBuilder let menu: (BrowserItem) -> Menu
    @FocusState private var focused: Bool
    @Environment(\.browserLook) private var look
    @State private var position = ScrollPosition(edge: .top)   // (the scroll self-test moves it)
    private static var cell: CGFloat { 116 }

    var body: some View {
        GeometryReader { geo in
            let columns = max(1, Int((geo.size.width - 24 + 8) / (Self.cell + 8)))
            ScrollViewReader { scroller in
                ScrollView {
                    // Top-aligned, as Finder lays out icons: a name on two lines does not move its icon off the row's line.
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.cell), spacing: 8, alignment: .top), count: columns), spacing: 12) {
                        ForEach(items) { item in
                            cell(item).id(item.id)
                        }
                    }
                    .padding(12)
                }
                .scrollPosition($position)
                .focusable()
                .focusEffectDisabled()
                .focused($focused)
                .onMoveCommand { direction in
                    guard !items.isEmpty else { return }
                    let i = selection.flatMap { id in items.firstIndex { $0.id == id } } ?? -1
                    var j = i
                    switch direction {
                    case .left: j = max(0, i - 1)
                    case .right: j = min(items.count - 1, i + 1)
                    case .up: j = i < 0 ? 0 : max(0, i - columns)
                    case .down: j = i < 0 ? 0 : min(items.count - 1, i + columns)
                    @unknown default: break
                    }
                    selection = items[j].id
                    scroller.scrollTo(items[j].id)
                }
                .onKeyPress(.return) {
                    if let item = items.first(where: { $0.id == selection }) { open(item); return .handled }
                    return .ignored
                }
                .onAppear { focused = true }
                .task(id: items.count) {
                    // --browserscroll: a row at a time, about 60 rows a second, as a fast scroll does; then how long the
                    // main thread went without a tick (it ticks every 4 ms when free).
                    guard IconBrowserView.autoScroll, items.count > columns else { return }
                    IconBrowserView.autoScroll = false
                    try? await Task.sleep(for: .seconds(1))
                    // As a trackpad scrolls: 14 points a frame at 120 frames a second, laid out every frame; pictures made
                    // as it goes, then once more from the cache.
                    let rows = (items.count + columns - 1) / columns
                    let height = Double(rows) * (Self.cell + 30) // about a row's height
                    for pass in ["loading", "loaded"] {
                        position.scrollTo(y: 0)
                        try? await Task.sleep(for: .seconds(pass == "loading" ? 0.2 : 2))
                        let watch = MainHitches()
                        var y = 0.0
                        while y < height {
                            y += 14
                            position.scrollTo(y: y)
                            try? await Task.sleep(for: .milliseconds(8))
                        }
                        try? await Task.sleep(for: .seconds(1))
                        watch.report("\(pass), \(items.count) items, \(Int(height)) pt")
                    }
                }
            }
        }
    }

    private func cell(_ item: BrowserItem) -> some View {
        let on = selection == item.id
        return VStack(spacing: 6) {
            BrowserThumbnail(item: item, points: 72, calendar: calendar, clock: clock, look: look)
                .padding(6)
                .background(on ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(item.title)
                .font(.callout)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .background(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .frame(width: Self.cell, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { selection = item.id; open(item) }
        .simultaneousGesture(TapGesture().onEnded { selection = item.id; focused = true })
        .contextMenu { menu(item) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct BrowserList<Menu: View>: View {
    let items: [BrowserItem]
    @Binding var selection: BrowserItem.ID?
    let calendar: CalendarIconOptions
    let clock: ClockIconOptions
    let open: (BrowserItem) -> Void
    @ViewBuilder let menu: (BrowserItem) -> Menu
    @Environment(\.browserLook) private var look

    var body: some View {
        Table(items, selection: $selection) {
            TableColumn("Name") { item in
                HStack(spacing: 8) {
                    BrowserThumbnail(item: item, points: 24, calendar: calendar, clock: clock, look: look)
                    Text(item.title)
                }
            }
            .width(min: 180, ideal: 260)
            TableColumn("Kind", value: \.kind).width(min: 90, ideal: 130)
            TableColumn("Where") { item in Text(item.detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
        }
        .contextMenu(forSelectionType: BrowserItem.ID.self) { ids in
            if let id = ids.first, let item = items.first(where: { $0.id == id }) { menu(item) }
        } primaryAction: { ids in
            if let id = ids.first, let item = items.first(where: { $0.id == id }) { open(item) }
        }
    }
}

/// Cover Flow over a list, as Finder had it: the covers on a black stage, fading out at both sides, with the centre
/// one's name and a scroller under them; the list below follows the covers and the covers follow the list.
private struct CoverFlowStatus: Equatable {
    var title: String
    var detail: String?
    var busy: Bool
}

private struct BrowserCoverFlow<Menu: View>: View {
    let items: [BrowserItem]
    @Binding var selection: BrowserItem.ID?
    let calendar: CalendarIconOptions
    let clock: ClockIconOptions
    let open: (BrowserItem) -> Void
    @ViewBuilder let menu: (BrowserItem) -> Menu
    var status: CoverFlowStatus? = nil
    @State private var tracker = CoverFlowTracker()
    private static var cover: CGFloat { 176 }
    @State private var middle: CGFloat?   // the middle of the stage between the sidebars, in window points

    var body: some View {
        VSplitView {
            VStack(spacing: 0) {
                CoverFlow(config: .init(cardWidth: Self.cover), items: items, active: $selection, tracker: tracker, centre: middle, open: open) { item in
                    CoverCard(item: item, points: Self.cover, calendar: calendar, clock: clock)
                        .contextMenu { menu(item) }
                }
                // The covers reach under the sidebar and the inspector, both glass over the content: they show
                // through, blurred, instead of fading out at the stage's edges. The centre cover stays in the middle
                // of the stage between them.
                .ignoresSafeArea(.container, edges: .horizontal)
                .overlay {
                    if let status {
                        VStack(spacing: 8) {
                            if status.busy { ProgressView().controlSize(.regular) }
                            Text(status.title).font(.headline).foregroundStyle(.white.opacity(status.busy ? 0.7 : 0.9))
                            if let d = status.detail {
                                Text(d).font(.callout).foregroundStyle(.white.opacity(0.55)).multilineTextAlignment(.center).frame(maxWidth: 360)
                            }
                        }
                        .padding(.horizontal, 24)
                    }
                }
                CoverFlowTitle(items: items, tracker: tracker)
                    .padding(.bottom, 10)
                CoverFlowScroller(count: items.count, tracker: tracker)
                    .frame(maxWidth: 520)
                    .padding(.horizontal, 40)
                    .padding(.bottom, 14)
            }
            .frame(minHeight: 280, idealHeight: 360)
            .task(id: items.count) {   // --browserflow: the covers scrolled smoothly, a step every display frame
                guard IconBrowserView.flowTest, items.count > 40, let view = IconBrowser.window?.contentView else { return }
                IconBrowserView.flowTest = false
                try? await Task.sleep(for: .seconds(3))
                for pass in ["first", "again (pictures made)"] {
                    let meter = FrameMeter()
                    await meter.run(on: view, seconds: 4) { t in tracker.scrub = 0.05 + 0.5 * min(t / 4, 1) }
                    meter.report("Cover Flow, \(pass)")
                    tracker.scrub = nil
                    try? await Task.sleep(for: .seconds(1.5))
                }
            }
            .task(id: items.count) {   // --browserscrub: the scroller dragged as a hand would, then let go
                guard let to = IconBrowserView.scrubTo, items.count > 1 else { return }
                IconBrowserView.scrubTo = nil
                try? await Task.sleep(for: .seconds(2))
                let from = tracker.progress
                for k in 1...60 {
                    tracker.scrub = from + (to - from) * Double(k) / 60
                    try? await Task.sleep(for: .milliseconds(33))
                    if k % 15 == 0 { print(String(format: "scrub %.3f: covers at %.3f, centre %@", tracker.scrub ?? 0, tracker.progress, items[tracker.centre].title)) }
                }
                try? await Task.sleep(for: .seconds(4))
                tracker.scrub = nil
                try? await Task.sleep(for: .seconds(1.5))
                let at = tracker.progress * Double(items.count - 1)
                print(String(format: "let go: covers at %.3f (cover %.3f), centre %@ (%d), selected %@", tracker.progress, at + 1, items[tracker.centre].title,
                             tracker.centre + 1, items.first { $0.id == selection }?.title ?? "-"))
                fflush(stdout)
            }
            // Black, as Cover Flow's stage: the covers' black backing (which hides what is behind them) does not show.
            // Under the sidebars too, where the covers reach, and under the toolbar (as `.background(.black)` was, which
            // fills every safe area): the window's top is black over Cover Flow.
            .background { Color.black.ignoresSafeArea(.container, edges: [.horizontal, .top]) }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).midX } action: { middle = $0 }
            .environment(\.colorScheme, .dark)
            .onAppear { IconBrowserView.coverFlowTracker = tracker }
            // Populating the empty loading table in place reenters NSTableView's delegate. Give the
            // results their own table, keeping the split pane (and its sizing constraints) in place.
            Color.clear
                .frame(minHeight: 120)
                .overlay {
                    BrowserList(items: items, selection: $selection, calendar: calendar, clock: clock, open: open, menu: menu)
                        .id(status?.busy == true)
                }
        }
    }
}

/// Cover Flow's scroller: a dark track with a light thumb about seven covers wide, where the covers are. Dragging the
/// thumb (or anywhere on the track) scrolls the covers along with it, as a swipe does; they settle on the nearest
/// cover when it is let go. A click on the track goes to that place.
/// The centre cover's name, kind and place, as the covers move (the selection follows only when they stop).
private struct CoverFlowTitle: View {
    let items: [BrowserItem]
    let tracker: CoverFlowTracker
    var body: some View {
        let current = items.indices.contains(tracker.centre) ? items[tracker.centre] : nil
        VStack(spacing: 2) {
            Text(current?.title ?? " ").font(.headline).foregroundStyle(.white)
            Text(current.map { "\($0.kind) · \(tracker.centre + 1) of \(items.count)" } ?? " ")
                .font(.callout).foregroundStyle(.white.opacity(0.6))
        }
        .lineLimit(1)
    }
}

private struct CoverFlowScroller: View {
    let count: Int
    let tracker: CoverFlowTracker
    @State private var grab: CGFloat?   // where in the thumb the drag took hold

    var body: some View {
        let progress = tracker.progress, scrub = tracker.scrub
        GeometryReader { g in
            let n = max(count, 1)
            let width = g.size.width
            let thumb = max(34, min(width, width * 7 / CGFloat(n)))
            let travel = max(width - thumb, 1)
            let x = travel * CGFloat(scrub ?? progress)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.08))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 1))
                Capsule().fill(LinearGradient(colors: [.white.opacity(0.62), .white.opacity(0.4)], startPoint: .top, endPoint: .bottom))
                    .overlay(Capsule().strokeBorder(.black.opacity(0.35), lineWidth: 0.5))
                    .frame(width: thumb)
                    .offset(x: x)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if grab == nil {   // on the thumb: hold it where it was taken; on the track: its middle
                        let start = v.startLocation.x
                        grab = start >= x && start <= x + thumb ? start - x : thumb / 2
                    }
                    tracker.scrub = Double(min(max((v.location.x - (grab ?? thumb / 2)) / travel, 0), 1))
                }
                .onEnded { _ in grab = nil; tracker.scrub = nil })
        }
        .frame(height: 13)
        .accessibilityElement()
        .accessibilityLabel("Cover Flow position")
        .accessibilityValue("\(Int((progress * Double(max(count - 1, 0))).rounded()) + 1) of \(count)")
    }
}

/// One cover: the artwork standing on the stage's floor with its reflection starting right under it, as Cover Flow
/// drew them. App icons have clear margins under the artwork (macOS's are about a tenth of the icon): the artwork's
/// lowest opaque row is found and put on the floor, so the reflection meets it and every cover stands on one line.
private struct CoverCard: View {
    let item: BrowserItem
    let points: CGFloat
    let calendar: CalendarIconOptions
    let clock: ClockIconOptions
    @State private var image: NSImage?
    @State private var margin: CGFloat = 0   // clear points under the artwork
    @Environment(\.browserLook) private var look

    var body: some View {
        let reflection = points * 0.42
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            ZStack(alignment: .top) {
                // Under the artwork and under its reflection, its shape in black (the stage's colour): the reflection
                // is faint and the artwork may be translucent, and Cover Flow's covers hide everything behind them.
                Group {
                    silhouette.offset(y: margin)
                    silhouette.scaleEffect(x: 1, y: -1).offset(y: points - margin)
                }
                .frame(width: points, height: points + reflection, alignment: .top)
                .mask(VStack(spacing: 0) { Color.black.frame(height: points + reflection) })
                picture
                    .offset(y: margin)
                    .frame(width: points, height: points + reflection, alignment: .top)
                picture
                    .scaleEffect(x: 1, y: -1)
                    .offset(y: points - margin)
                    .frame(width: points, height: points + reflection, alignment: .top)
                    .mask(VStack(spacing: 0) {
                        Color.clear.frame(height: points)
                        LinearGradient(colors: [.black.opacity(0.32), .clear], startPoint: .top, endPoint: .bottom).frame(height: reflection)
                    })
            }
            .clipped()
            .frame(width: points, height: points + reflection)
            Spacer(minLength: 0).frame(maxHeight: 6)
        }
        .task(id: BrowserPictures.key(item, points: points, calendar: calendar, clock: clock, look: look)) {
            let key = BrowserPictures.key(item, points: points, calendar: calendar, clock: clock, look: look)
            var got = BrowserPictures.cached(key)
            if got == nil { got = await BrowserPictures.picture(item, points: points, calendar: calendar, clock: clock, look: look) }
            guard let got else { return }
            let m = await Task.detached { BrowserPictures.clearBelow(got) }.value * points
            image = got
            margin = m
        }
    }

    @ViewBuilder private var silhouette: some View {
        if let image {
            Image(nsImage: image).renderingMode(.template).resizable().aspectRatio(contentMode: .fit)
                .foregroundStyle(.black).frame(width: points, height: points)
        }
    }

    @ViewBuilder private var picture: some View {
        Group {
            if let image { Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit) }
            else { RoundedRectangle(cornerRadius: points * 0.22, style: .continuous).fill(.white.opacity(0.08)).padding(points * 0.1) }
        }
        .frame(width: points, height: points)
    }
}

// MARK: - Inspector

/// The inspector's facts about an icon (read off the main thread): for a compiled icon its bundle, whether it is an Icon
/// Composer layer stack or a flat image, its groups and layers, which appearances its catalog has a stack for, and its
/// languages; for an Icon Composer file the same read from the file.
enum BrowserInfo {
    struct Row: Hashable { var label: String; var value: String }

    static func counted(_ groups: Int, _ layers: Int) -> String {
        "\(groups) \(groups == 1 ? "group" : "groups"), \(layers) \(layers == 1 ? "layer" : "layers")"
    }

    static func rows(_ item: BrowserItem) -> [Row] {
        var out: [Row] = []
        func add(_ l: String, _ v: String?) { if let v, !v.isEmpty { out.append(Row(label: l, value: v)) } }
        func bundle(_ path: String) {
            guard let b = Bundle(url: URL(fileURLWithPath: path)) else { return }
            add("Bundle ID", b.bundleIdentifier)
            let short = b.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            let build = b.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            add("Version", [short, build.flatMap { $0 == short ? nil : "(\($0))" }].compactMap { $0 }.joined(separator: " "))
        }
        func catalog(_ url: URL?, stack: String?) {
            guard let url, let c = try? GRCatalog(url: url) else { add("Icon", "Flat image (no asset catalog)"); return }
            guard let stack, c.iconStackNames().contains(stack) else { add("Icon", "Flat image"); return }
            add("Icon", "Icon Composer layer stack")
            // Which appearances the catalog compiled a stack for (Clear and Tinted share the tintable one).
            let kinds: [(String, [String])] = [("Default", ["NSAppearanceNameAqua", "UIAppearanceLight"]),
                                               ("Dark", ["NSAppearanceNameDarkAqua", "UIAppearanceDark"]),
                                               ("Clear and Tinted", ["ISAppearanceTintable"])]
            var first: [AnyHashable: Any]?
            var have: [String] = []
            for (title, names) in kinds {
                for n in names where c.appearanceNames.contains(n) {
                    if let st = c.iconStack(stack, appearance: n) { have.append(title); if first == nil { first = st }; break }
                }
            }
            if let groups = first?["groups"] as? [[String: Any]] {
                let layers = groups.reduce(0) { $0 + (($1["layers"] as? [Any])?.count ?? 0) }
                add("Groups", counted(groups.count, layers))
            }
            add("Appearances", have.isEmpty ? nil : have.joined(separator: ", "))
            if !have.contains("Dark") { add("Dark", "Derived by the system from Default") }
            if !c.localizations.isEmpty { add("Languages", "\(c.localizations.count): " + c.localizations.joined(separator: ", ")) }
        }
        switch item.what {
        case .app(let path):
            bundle(path)
            if let source = try? IconImport.source(for: URL(fileURLWithPath: path)) {
                let names = (try? IconImport.stackNames(source.catalog)) ?? []
                catalog(source.catalog, stack: source.iconName.flatMap { names.contains($0) ? $0 : nil } ?? (names.count == 1 ? names[0] : nil))
            }
        case .sim(let app, _, _):
            if let stack = app.stack, let car = app.catalog {
                catalog(URL(fileURLWithPath: car), stack: stack)
            } else {
                bundle(app.path)
                if let source = try? IconImport.source(for: URL(fileURLWithPath: app.path)) {
                    let names = (try? IconImport.stackNames(source.catalog)) ?? []
                    catalog(source.catalog, stack: source.iconName.flatMap { names.contains($0) ? $0 : nil } ?? names.first)
                }
            }
        case .graphic(let r):
            if let stack = r.stack, let car = r.catalog { catalog(URL(fileURLWithPath: car), stack: stack) }
            else {
                add("Icon", "Drawn by the system from a symbol recipe")
                add("Colors", [r.recipe["ISEnclosureColor"].map { "enclosure \($0)" }, r.recipe["ISSymbolColor"].map { "symbol \($0)" }].compactMap { $0 }.joined(separator: ", "))
            }
        case .calendar:
            add("Icon", "Icon Composer layer stack, built at run time")
        case .clock:
            add("Icon", "Built at run time from the Dock tile")
        case .file(let path):
            let url = URL(fileURLWithPath: path)
            guard let doc = try? IconFile.read(url) else { add("Icon", "Can’t be read"); break }
            add("Groups", counted(doc.groups.count, doc.groups.reduce(0) { $0 + $1.layers.count }))
            if let json = try? Data(contentsOf: url.appendingPathComponent("icon.json")), let text = String(data: json, encoding: .utf8) {
                add("Platforms", IconFile.platforms(of: doc).map(\.title).joined(separator: ", "))
                // Values of their own per appearance (icon.json's specializations).
                let compact = text.replacingOccurrences(of: " ", with: "")
                var own: [String] = []
                if compact.contains("\"appearance\":\"dark\"") { own.append("Dark") }
                if compact.contains("\"appearance\":\"tinted\"") { own.append("Clear and Tinted") }
                add("Own Values", own.isEmpty ? "None (every appearance derived)" : own.joined(separator: ", "))
            }
            if let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                add("Modified", date.formatted(date: .abbreviated, time: .shortened))
            }
        }
        return out
    }
}

private struct BrowserInspector: View {
    let item: BrowserItem?
    @Binding var calendar: CalendarIconOptions
    @Binding var clock: ClockIconOptions
    let open: (BrowserItem) -> Void
    @AppStorage("importAllLanguages") private var allLanguages = false   // IconImport.chosenLanguages
    @Environment(\.browserLook) private var look
    @State private var info: (item: String, rows: [BrowserInfo.Row]) = ("", [])

    var body: some View {
        if let item {
            VStack(spacing: 0) {
                Form {
                    Section {
                        VStack(spacing: 8) {
                            BrowserThumbnail(item: item, points: 168, calendar: calendar, clock: clock, look: look)
                                .frame(maxWidth: .infinity)
                            Text(item.title).font(.headline).multilineTextAlignment(.center)
                            Text(item.kind).font(.callout).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6)
                    }
                    Section("Details") {
                        details(item)
                    }
                    Section("Icon") {
                        if info.item == item.id {
                            ForEach(info.rows, id: \.self) { r in
                                LabeledContent(r.label) { Text(r.value).textSelection(.enabled).multilineTextAlignment(.trailing) }
                            }
                        } else {
                            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                        }
                    }
                    .task(id: item.id) {
                        let rows = await Task.detached(priority: .userInitiated) { BrowserInfo.rows(item) }.value
                        guard !Task.isCancelled else { return }
                        info = (item.id, rows)
                    }
                    switch item.what {
                    case .calendar: Section("Calendar") { CalendarOptionsForm(options: $calendar) }
                    case .clock: Section("Clock") { ClockOptionsForm(options: $clock) }
                    default: EmptyView()
                    }
                    if item.importsCatalog {
                        Section("Options") {
                            Toggle("Import all languages", isOn: $allLanguages)
                            Text("Each language becomes a layer; only the system language is shown.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .formStyle(.grouped)
                Divider()
                Button { open(item) } label: { Text(item.isFile ? "Open" : "Import").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .padding(12)
            }
        } else {
            ContentUnavailableView("No Selection", systemImage: "square.dashed", description: Text("Select an icon to preview it."))
        }
    }

    @ViewBuilder private func details(_ item: BrowserItem) -> some View {
        switch item.what {
        case .app(let path):
            LabeledContent("Location") { Text((path as NSString).abbreviatingWithTildeInPath).textSelection(.enabled) }
        case .sim(let app, _, _):
            LabeledContent("App") { Text(URL(fileURLWithPath: app.path).lastPathComponent).textSelection(.enabled) }
            if let stack = app.stack { LabeledContent("Layer Stack") { Text(stack).textSelection(.enabled) } }
        case .graphic(let r):
            LabeledContent(r.stack == nil ? "Type or Bundle" : "Identifier") { Text(r.id).textSelection(.enabled) }
            if r.stack == nil { LabeledContent("Symbol") { Text(r.symbol).textSelection(.enabled) } }
            else { LabeledContent("Layer Stack") { Text(r.stack ?? "").textSelection(.enabled) } }
            LabeledContent("From") { Text(URL(fileURLWithPath: r.source).lastPathComponent).textSelection(.enabled) }
        case .calendar, .clock:
            LabeledContent("Drawn") { Text("As the Dock draws it") }
        case .file(let path):
            LabeledContent("Folder") { Text((URL(fileURLWithPath: path).deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath).textSelection(.enabled) }
        }
    }
}

/// Calendar's options (date, top line, language), as the old sheet had them.
struct CalendarOptionsForm: View {
    @Binding var options: CalendarIconOptions
    private let calendar = Calendar.current

    /// The weekday of the chosen date; picking another moves the date to the nearest one with the same day and that weekday.
    private var weekday: Binding<Int> {
        Binding(get: { calendar.component(.weekday, from: options.date) }, set: { w in
            let day = calendar.component(.day, from: options.date)
            if let d = CalendarIcon.date(day: day, weekday: w, near: options.date, calendar: calendar) { options.date = d }
        })
    }

    var body: some View {
        DatePicker("Date", selection: $options.date, displayedComponents: .date)
        Picker("Weekday", selection: weekday) {
            ForEach(1...7, id: \.self) { w in Text(calendar.weekdaySymbols[w - 1]).tag(w) }
        }
        Picker("Top Line", selection: $options.month) {
            Text("Weekday").tag(false)
            Text("Month").tag(true)
        }
        .pickerStyle(.segmented)
        Picker("Language", selection: $options.language) {
            ForEach(CalendarIcon.languages, id: \.name) { l in Text(l.name).tag(l.id) }
        }
        .onChange(of: options.language) { _, l in options.black = CalendarIconOptions.blackByDefault(l) }
        Toggle("Black top line", isOn: $options.black)
            .help("As in Japan and Korea")
        Toggle("Vector text", isOn: $options.vectorText)
            .help("Off: uses the system’s images, closer to its rendering")
        Text("Picking a weekday moves the date to the nearest one with the same day of the month and that weekday.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

/// Clock's options (the time or the hands' angles, the second hand, the numerals), as the old sheet had them.
struct ClockOptionsForm: View {
    @Binding var options: ClockIconOptions

    private var time: Binding<Date> {
        Binding(get: {
            Calendar.current.date(bySettingHour: options.hour, minute: options.minute, second: options.second, of: Date()) ?? Date()
        }, set: { d in
            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
            options.hour = c.hour ?? 0; options.minute = c.minute ?? 0
        })
    }

    private var mode: Binding<ClockIconOptions.Mode> {
        Binding(get: { options.mode }, set: { m in
            if m == .angles, options.mode == .time { options.takeAngles() }
            if m == .time { options.takeTime() }
        })
    }

    private func angleRow(_ label: String, _ value: Binding<Double>) -> some View {
        LabeledContent(label) {
            HStack {
                Slider(value: value, in: 0...360)
                // The number format reads "NaN" and "∞" as numbers; a hand's angle of either crashed taking the time.
                TextField("", value: Binding(get: { value.wrappedValue }, set: { if $0.isFinite { value.wrappedValue = $0 } }),
                          format: .number.precision(.fractionLength(0...1)))
                    .frame(width: 48).multilineTextAlignment(.trailing)
                Text("°")
            }
        }
    }

    var body: some View {
        Picker("Set", selection: mode) {
            Text("Time").tag(ClockIconOptions.Mode.time)
            Text("Angles").tag(ClockIconOptions.Mode.angles)
        }
        .pickerStyle(.segmented)
        if options.mode == .time {
            LabeledContent("Time") {
                HStack {
                    DatePicker("", selection: time, displayedComponents: .hourAndMinute).labelsHidden()
                    Button("Now") { options = { var o = ClockIconOptions(); o.secondHand = options.secondHand; o.numerals = options.numerals; return o }() }
                }
            }
            if options.secondHand {
                Stepper(value: $options.second, in: 0...59) { Text("Seconds: \(options.second)") }
            }
        } else {
            angleRow("Hour Hand", $options.hourAngle)
            angleRow("Minute Hand", $options.minuteAngle)
            if options.secondHand { angleRow("Second Hand", $options.secondAngle) }
            LabeledContent("Presets") {
                Menu("Choose") {
                    Button("Clock App Icon") { (options.hourAngle, options.minuteAngle, options.secondAngle) = (306, 54, 180) }
                    Button("10:10, symmetric") { (options.hourAngle, options.minuteAngle, options.secondAngle) = (300, 60, 180) }
                    Button("Now") {
                        var o = ClockIconOptions(); o.takeAngles()
                        (options.hourAngle, options.minuteAngle, options.secondAngle) = (o.hourAngle, o.minuteAngle, o.secondAngle)
                    }
                }
                .fixedSize()
            }
        }
        Toggle("Second hand", isOn: $options.secondHand)
        Picker("Numerals", selection: $options.numerals) {
            ForEach(ClockIconOptions.Numerals.allCases, id: \.self) { n in Text(n.name).tag(n) }
        }
    }
}

/// Gaps between ticks of a 4 ms timer on the main thread (a self-test of the browser's scrolling).
/// Display frames while something moves (`--browserflow`): a display link on the view, each tick handed the time since
/// the start; afterwards how many frames came late (more than 1.5 frame intervals after the one before).
@MainActor final class FrameMeter: NSObject {
    private var link: CADisplayLink?
    private var start: CFTimeInterval = 0, last: CFTimeInterval = 0, seconds = 0.0
    private var step: ((Double) -> Void)?
    private var done: CheckedContinuation<Void, Never>?
    private(set) var intervals: [Double] = []
    private(set) var frame = 1.0 / 60

    func run(on view: NSView, seconds: Double, step: @escaping (Double) -> Void) async {
        self.seconds = seconds
        self.step = step
        await withCheckedContinuation { c in
            done = c
            let l = view.displayLink(target: self, selector: #selector(tick(_:)))
            l.add(to: .main, forMode: .common)
            link = l
        }
    }

    @objc private func tick(_ l: CADisplayLink) {
        if start == 0 { start = l.timestamp; last = l.timestamp; frame = max(l.targetTimestamp - l.timestamp, 1.0 / 240) }
        else { intervals.append(l.timestamp - last); last = l.timestamp }
        let t = l.timestamp - start
        step?(t)
        if t >= seconds { l.invalidate(); link = nil; done?.resume(); done = nil }
    }

    func report(_ label: String) {
        let late = intervals.filter { $0 > frame * 1.5 }
        let lost = late.reduce(0) { $0 + Int(($1 / frame).rounded()) - 1 }
        let total = intervals.reduce(0, +)
        print(String(format: "%@: %d frames in %.2f s (%.0f Hz display): %d late, %d frames lost, %.1f fps, worst %.1f ms",
                     label, intervals.count, total, 1 / frame, late.count, lost, Double(intervals.count) / max(total, 0.001),
                     (intervals.max() ?? 0) * 1000))
        fflush(stdout)
    }
}

final class MainHitches {
    private var timer: Timer?
    private var last = CACurrentMediaTime()
    private var gaps: [Double] = []
    private let start = CACurrentMediaTime()

    init() {
        let t = Timer(timeInterval: 0.004, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = CACurrentMediaTime()
            self.gaps.append((now - self.last) * 1000)
            self.last = now
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func report(_ label: String) {
        timer?.invalidate()
        let sorted = gaps.sorted()
        let over = { (ms: Double) in self.gaps.filter { $0 > ms }.count }
        print(String(format: "browser scroll (%@): %.1f s, worst gap %.0f ms, 99th %.0f ms, over 12 ms %d, over 20 ms %d, over 33 ms %d, time in gaps over 12 ms %.0f ms",
                     label, CACurrentMediaTime() - start, sorted.last ?? 0, sorted.isEmpty ? 0 : sorted[sorted.count * 99 / 100],
                     over(12), over(20), over(33), gaps.filter { $0 > 12 }.reduce(0, +)))
        fflush(stdout)
    }
}

