import AppKit
import GlassRenderer
import SwiftUI

// File ▸ Import from iOS Simulator…: the apps of each installed simulator runtime that have an icon to import, with a
// small thumbnail, a search field, and the importer (IconImport.swift) behind it.
//
// - Runtimes come from `xcrun simctl list runtimes -j` (its runtimeRoot also finds the runtimes mounted as cryptexes
//   under /private/var/run, which the CoreSimulator/Volumes folders miss), plus those folders when simctl is missing.
// - An app is listed when it has an Assets.car holding a layered (Icon Composer) icon or at least a flat app icon;
//   runtimes thin some apps out to no catalog at all (Weather, Camera, Calculator, Notes…).
// - Thumbnails are the catalog's own flat renditions (prebuilt 1024 px PNGs), scaled down; nothing goes through the
//   system's icon renderer, which keeps every layer image it is handed.
// - Besides the apps: their alternate icons (Health's nine category icons, CarPlay's Now Playing) and every stack in the
//   runtime's system bundles (SpringBoard's Home Screen and Smart Stack, MobileCoreTypes' type icons, Writing Tools,
//   Home, settings bundles…), found by SystemStacks; the same artwork in several catalogs is listed once. Their
//   thumbnails are the catalog's flat rendition where it has one, else the stack drawn by IconRendering.
// - A runtime's contents are fixed for its build, so each scan is cached on disk by runtime identifier and build
//   (~/Library/Caches/<bundle id>/Simulator) and in memory: reopening is instant.

struct SimRuntime: Codable, Hashable, Identifiable {
    var identifier: String
    var name: String          // "iOS 26.5"
    var platform: String      // iOS, watchOS, tvOS, xrOS
    var version: String
    var build: String
    var root: String          // RuntimeRoot
    var id: String { identifier + "/" + build }
    var applications: URL { URL(fileURLWithPath: root).appendingPathComponent("Applications") }
    /// The Liquid Glass design generation its system draws icons in: 26 for the 26 releases (and earlier, the nearest),
    /// 27 from 27 on (version numbers are shared by iOS, watchOS, tvOS and visionOS since 26).
    var generation: Int { Self.generation(major: Int(version.split(separator: ".").first ?? "") ?? 27) }

    static func generation(major: Int) -> Int { major >= 27 ? 27 : 26 }

    /// The generation of the runtime a file lies in ("…/iOS 26.5.simruntime/…"), or nil outside a runtime: an app or
    /// a catalog chosen with Import from File… inside a runtime imports as its system draws it, as from the browser.
    static func generation(ofPath path: String) -> Int? {
        guard let r = path.range(of: #"(\d+)(\.\d+)*\.simruntime/"#, options: .regularExpression) else { return nil }
        let major = path[r].prefix { $0.isNumber }
        return Int(major).map(generation(major:))
    }
}

struct SimApp: Codable, Hashable, Identifiable {
    var name: String
    var path: String
    var layered: Bool         // has an Icon Composer layer stack
    var thumbnail: String?    // file name in the runtime's cache folder
    var stack: String?        // not the app's own icon: this stack in `catalog` (an alternate icon, a system bundle's)
    var catalog: String?
    var role: FoundStack.Role?
    var watch: Bool?          // a watchOS runtime's: drawn round
    var id: String { stack.map { (catalog ?? path) + "#" + $0 } ?? path }
    /// What the row says on its right.
    var kind: String {
        switch role {
        case nil: return layered ? "Icon Composer" : "Flat"
        case .alternate?: return "Alternate icon"
        case .type?: return "Type icon"
        default: return "System"
        }
    }
}

enum SimulatorIcons {
    static let cacheVersion = 3   // 3: watchOS stacks found (under the watch idiom), apps marked watch
    private static var memory: [String: [SimApp]] = [:]
    private static let lock = NSLock()

    static var cacheRoot: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Vitro").appendingPathComponent("Simulator")
    }

    private static var knownRuntimes: [SimRuntime]?

    /// Installed runtimes whose Applications folder can be read, by platform, newest first (asked once per launch:
    /// simctl takes 0.1–0.4 s).
    static func runtimes(refresh: Bool = false) -> [SimRuntime] {
        lock.lock()
        if !refresh, let k = knownRuntimes { lock.unlock(); return k }
        lock.unlock()
        let found = findRuntimes()
        lock.lock(); knownRuntimes = found; lock.unlock()
        return found
    }

    private static func findRuntimes() -> [SimRuntime] {
        var out: [SimRuntime] = []
        let r = SelfTest.run("/usr/bin/xcrun", ["simctl", "list", "runtimes", "-j"])
        if r.status == 0, let data = r.output.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for o in json["runtimes"] as? [[String: Any]] ?? [] where o["isAvailable"] as? Bool != false {
                guard let root = o["runtimeRoot"] as? String else { continue }
                out.append(SimRuntime(identifier: o["identifier"] as? String ?? root, name: o["name"] as? String ?? "",
                                      platform: o["platform"] as? String ?? "", version: o["version"] as? String ?? "",
                                      build: o["buildversion"] as? String ?? "", root: root))
            }
        }
        // Without simctl (or if it leaves one out): the runtimes CoreSimulator mounted as disk images.
        let volumes = URL(fileURLWithPath: "/Library/Developer/CoreSimulator/Volumes")
        for volume in (try? FileManager.default.contentsOfDirectory(at: volumes, includingPropertiesForKeys: nil)) ?? [] {
            let runtimes = volume.appendingPathComponent("Library/Developer/CoreSimulator/Profiles/Runtimes")
            for bundle in (try? FileManager.default.contentsOfDirectory(at: runtimes, includingPropertiesForKeys: nil)) ?? []
            where bundle.pathExtension == "simruntime" {
                let root = bundle.appendingPathComponent("Contents/Resources/RuntimeRoot").path
                guard !out.contains(where: { $0.root == root }) else { continue }
                let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
                let name = bundle.deletingPathExtension().lastPathComponent   // "iOS 26.5"
                let parts = name.split(separator: " ", maxSplits: 1).map(String.init)
                out.append(SimRuntime(identifier: info["CFBundleIdentifier"] as? String ?? name, name: name,
                                      platform: parts.first ?? "", version: parts.count > 1 ? parts[1] : "",
                                      build: volume.lastPathComponent, root: root))
            }
        }
        let order = ["iOS", "watchOS", "tvOS", "xrOS", "visionOS"]
        return out.filter { FileManager.default.fileExists(atPath: $0.applications.path) }.sorted {
            let a = order.firstIndex(of: $0.platform) ?? 9, b = order.firstIndex(of: $1.platform) ?? 9
            if a != b { return a < b }
            if $0.version != $1.version { return $0.version.compare($1.version, options: .numeric) == .orderedDescending }
            return $0.build > $1.build
        }
    }

    static func cacheFolder(_ r: SimRuntime) -> URL {
        let key = (r.identifier + "-" + r.build).map { "/:\\ ".contains($0) ? "_" : $0 }
        return cacheRoot.appendingPathComponent(String(key))
    }

    /// The runtime's importable apps, sorted by name: from memory, else the disk cache, else a scan (which fills both).
    static func apps(in r: SimRuntime, rescan: Bool = false) -> (apps: [SimApp], source: String) {
        lock.lock()
        if !rescan, let m = memory[r.id] { lock.unlock(); return (m, "memory") }
        lock.unlock()
        let folder = cacheFolder(r)
        let index = folder.appendingPathComponent("index.json")
        struct Index: Codable { var version: Int; var apps: [SimApp] }
        if !rescan, let data = try? Data(contentsOf: index), let i = try? JSONDecoder().decode(Index.self, from: data), i.version == cacheVersion {
            remember(r, i.apps)
            return (i.apps, "disk")
        }
        let apps = scan(r, into: folder)
        if let data = try? JSONEncoder().encode(Index(version: cacheVersion, apps: apps)) { try? data.write(to: index, options: .atomic) }
        remember(r, apps)
        return (apps, "scan")
    }

    /// Drops the in-memory cache (the self-test, to time the disk cache).
    static func forget() { lock.lock(); memory = [:]; otherMemory = [:]; lock.unlock() }

    private static func remember(_ r: SimRuntime, _ apps: [SimApp]) {
        lock.lock(); memory[r.id] = apps; lock.unlock()
    }

    /// Reads every app's catalog (in parallel) and writes 128 px thumbnails into `folder`.
    static func scan(_ r: SimRuntime, into folder: URL) -> [SimApp] {
        let fm = FileManager.default
        try? fm.removeItem(at: folder)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let bundles = ((try? fm.contentsOfDirectory(at: r.applications, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "app" && fm.fileExists(atPath: $0.appendingPathComponent("Assets.car").path) }
        var found = [SimApp?](repeating: nil, count: bundles.count)
        let results = NSLock()
        DispatchQueue.concurrentPerform(iterations: bundles.count) { i in
            let app = bundles[i]
            guard let source = try? IconImport.source(for: app), let car = source.catalog,
                  let catalog = try? GRCatalog(url: car) else { return }
            let stacks = catalog.iconStackNames()
            let name = source.iconName ?? (stacks.count == 1 ? stacks[0] : "AppIcon")
            let layered = stacks.contains(name)
            guard layered || source.iconName != nil else { return }   // a catalog without an app icon (view services…)
            let flat = catalog.flatIcon(name)
            guard layered || flat != nil else { return }
            var thumbnail: String?
            if let flat, let small = scaled(flat, to: 128) {
                let file = String(i) + ".png"
                if Rasterizer.writePNG(small, to: folder.appendingPathComponent(file)) { thumbnail = file }
            }
            results.lock()
            found[i] = SimApp(name: source.title, path: app.path, layered: layered, thumbnail: thumbnail,
                              watch: r.platform == "watchOS" ? true : nil)
            results.unlock()
        }
        return found.compactMap { $0 }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static var otherMemory: [String: [SimApp]] = [:]

    /// The runtime's other icons (`stacks`), cached apart from the apps (they take 4–10 s to find the first time: about
    /// 600 system catalogs), so the sheet lists the apps first.
    static func others(in r: SimRuntime, rescan: Bool = false) -> (apps: [SimApp], source: String) {
        lock.lock()
        if !rescan, let m = otherMemory[r.id] { lock.unlock(); return (m, "memory") }
        lock.unlock()
        let folder = URL(fileURLWithPath: cacheFolder(r).path + "-others")
        let index = folder.appendingPathComponent("index.json")
        struct Index: Codable { var version: Int; var apps: [SimApp] }
        if !rescan, let data = try? Data(contentsOf: index), let i = try? JSONDecoder().decode(Index.self, from: data), i.version == cacheVersion {
            lock.lock(); otherMemory[r.id] = i.apps; lock.unlock()
            return (i.apps, "disk")
        }
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let rows = stacks(r, into: folder)
        if let data = try? JSONEncoder().encode(Index(version: cacheVersion, apps: rows)) { try? data.write(to: index, options: .atomic) }
        lock.lock(); otherMemory[r.id] = rows; lock.unlock()
        return (rows, "scan")
    }

    /// The runtime's other stacks: apps' alternate (and unused) icons, and everything in its system bundles. The same
    /// artwork in several catalogs is listed once.
    static func stacks(_ r: SimRuntime, into folder: URL) -> [SimApp] {
        let bundles = SystemStacks.bundles(in: r.root + "/System/Library", depth: 3, enter: nil)
            + SystemStacks.bundles(in: r.applications.path, depth: 1)
        let topApps = Set(((try? FileManager.default.contentsOfDirectory(atPath: r.applications.path)) ?? []).map { r.applications.path + "/" + $0 })
        let found = SystemStacks.scan(catalogs: SystemStacks.catalogs(in: bundles))
            .filter { !($0.role == .app && topApps.contains($0.bundle)) }   // the app rows
            .sorted { ($0.role == .type ? 0 : 1, $0.catalog, $0.stack) < ($1.role == .type ? 0 : 1, $1.catalog, $1.stack) }
        var rows = [SimApp?](repeating: nil, count: found.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: found.count) { i in
            let f = found[i]
            guard let catalog = try? GRCatalog(url: URL(fileURLWithPath: f.catalog)) else { return }
            let image = catalog.flatIcon(f.stack) ?? catalog.renderStack(f.stack, dark: false, clear: false, pixels: 128, deviceClass: 0)
            var thumbnail: String?
            if let image, let small = scaled(image, to: 128) {
                let file = folder.appendingPathComponent("s\(i).png")
                if Rasterizer.writePNG(small, to: file) { thumbnail = file.path }   // a full path: not in the apps' folder
            }
            let row = SimApp(name: SystemStacks.title(f), path: f.bundle, layered: true, thumbnail: thumbnail, stack: f.stack, catalog: f.catalog, role: f.role)
            lock.lock(); rows[i] = row; lock.unlock()
        }
        var prints = Set<Data>(), out: [SimApp] = []
        for (i, row) in rows.enumerated() {
            guard let row else { continue }
            if let p = SystemStacks.fingerprint(catalog: found[i].catalog, stack: found[i].stack), !prints.insert(p).inserted { continue }
            out.append(row)
        }
        return out
    }

    static func scaled(_ image: CGImage, to side: Int) -> CGImage? {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.interpolationQuality = .high
        ctx?.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        return ctx?.makeImage()
    }
}

extension Store {
    /// One named stack from a catalog as a new untitled icon (a simulator row that is not an app's own icon).
    func importStack(catalog: URL, name: String, title: String, generation: Int? = nil) {
        do {
            let folder = IconImport.tempFolder.appendingPathComponent(UUID().uuidString)
            let result = try IconImport.makeIcon(catalog: catalog, name: name, title: title, in: folder)
            var doc = try IconFile.read(result.url)
            if let g = generation ?? SimRuntime.generation(ofPath: catalog.path) { doc.generation = g }
            guard replaceWithImport(doc, title: title) else { return }
            if !result.notes.isEmpty {
                let alert = NSAlert()
                alert.messageText = "Imported “\(title)”"
                alert.informativeText = result.notes.joined(separator: "\n")
                alert.runModal()
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
