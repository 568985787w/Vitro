import Foundation
import GlassRenderer

// Every Icon Composer layer stack in the asset catalogs under some folders, and what refers to it. An app's own icon
// and the type icons are reached elsewhere (Import Icon from App…, the type declarations GraphicIcons reads); this finds
// the rest: alternate icons (iOS Health's nine category icons, CarPlay's Now Playing…) and stacks nothing names in a
// property list (SpringBoard's Home Screen and Smart Stack, Writing Tools, Home…). Measured on macOS 27.2 with the iOS
// 26.5 and 27.2 simulator runtimes: of 4720 catalogs, Apple's that hold stacks are 159 app icons on macOS, 2 type icons
// in Xcode and one other (PreviewShell); per iOS runtime 43–49 app icons, 19 alternates, 22–29 type icons and up to 9
// others.

struct FoundStack: Codable, Hashable {
    enum Role: String, Codable {
        case app          // the bundle's CFBundleIconName (primary icon)
        case alternate    // one of its CFBundleAlternateIcons
        case type         // a type declaration's UTTypeIconName in the same bundle
        case other        // nothing in the bundle's Info.plist names it
    }
    var catalog: String
    var bundle: String
    var bundleName: String
    var stack: String
    var role: Role
}

enum SystemStacks {
    static let bundleExtensions: Set<String> = ["app", "appex", "bundle", "framework", "prefPane", "plugin", "xpc", "systemextension", "devicekitplugin"]

    /// Bundles under each folder, `depth` bundles deep (plug-ins, extensions and frameworks inside them), as the type
    /// declarations are found; plain folders are entered only where named in `enter` (Utilities), or all of them when
    /// it is nil (an iOS runtime's System/Library). Walking all of macOS's /System/Library instead takes 8.5 s.
    static func bundles(in folder: String, depth: Int, enter: Set<String>? = ["Utilities"]) -> [String] {
        let fm = FileManager.default
        guard depth >= 0, let items = try? fm.contentsOfDirectory(atPath: folder) else { return [] }
        var out: [String] = []
        for item in items {
            let path = folder + "/" + item
            let ext = (item as NSString).pathExtension
            if ext == "framework" {
                out.append(path)
                for inner in ["Versions/A/PlugIns", "Versions/A/Resources", "Versions/A/Frameworks", "PlugIns", "Resources", "Frameworks"] {
                    out += bundles(in: path + "/" + inner, depth: depth - 1, enter: [])
                }
            } else if bundleExtensions.contains(ext) {
                out.append(path)
                for inner in ["Contents/PlugIns", "Contents/Extensions", "Contents/Applications", "Contents/SharedFrameworks", "Contents/Frameworks", "PlugIns"] {
                    out += bundles(in: path + "/" + inner, depth: depth - 1, enter: [])
                }
            } else if ext.isEmpty, enter?.contains(item) ?? true {
                out += bundles(in: path, depth: depth - 1, enter: enter == nil ? nil : [])
            }
        }
        return out
    }

    /// The catalogs in bundles' resource folders (macOS: Contents/Resources, a framework's Versions/A/Resources; iOS:
    /// the bundle's top level).
    static func catalogs(in bundles: [String]) -> [String] {
        let fm = FileManager.default
        var out: [String] = []
        for b in bundles {
            for folder in [b + "/Contents/Resources", b + "/Versions/A/Resources", b + "/Resources", b] {
                for f in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] where f.hasSuffix(".car") {
                    // A framework's Resources and Versions/A/Resources are one folder (symlinks): listed once.
                    out.append(URL(fileURLWithPath: folder + "/" + f).resolvingSymlinksInPath().path)
                }
            }
        }
        return Array(Set(out)).sorted()
    }

    /// Reads each catalog (in parallel) and lists its stacks. Catalogs without stacks cost one CoreUI open.
    static func scan(catalogs cars: [String]) -> [FoundStack] {
        var found = [[FoundStack]](repeating: [], count: cars.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: cars.count) { i in
            let car = cars[i]
            guard let catalog = try? GRCatalog(url: URL(fileURLWithPath: car)) else { return }
            let names = catalog.iconStackNames()
            guard !names.isEmpty else { return }
            let bundle = owner(of: car)
            let info = bundle.flatMap(plist) ?? [:]
            let refs = references(info)
            let bundleName = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String
                ?? bundle.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? "System"
            let rows = names.map { FoundStack(catalog: car, bundle: bundle ?? "", bundleName: bundleName, stack: $0, role: refs[$0] ?? .other) }
            lock.lock(); found[i] = rows; lock.unlock()
        }
        return found.flatMap { $0 }
    }

    /// The innermost bundle a file is in.
    static func owner(of path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        var best: String?
        for i in parts.indices where bundleExtensions.contains((String(parts[i]) as NSString).pathExtension) {
            best = parts[...i].joined(separator: "/")
        }
        return best
    }

    static func plist(_ bundle: String) -> [String: Any]? {
        for p in ["Contents/Info.plist", "Info.plist", "Resources/Info.plist", "Versions/A/Resources/Info.plist"] {
            if let d = NSDictionary(contentsOfFile: bundle + "/" + p) as? [String: Any] { return d }
        }
        return nil
    }

    /// Stack names an Info.plist refers to, and how.
    static func references(_ info: [String: Any]) -> [String: FoundStack.Role] {
        var out: [String: FoundStack.Role] = [:]
        for key in ["UTExportedTypeDeclarations", "UTImportedTypeDeclarations"] {
            for t in info[key] as? [[String: Any]] ?? [] {
                if let n = (t["UTTypeIcons"] as? [String: Any])?["UTTypeIconName"] as? String { out[n] = .type }
            }
        }
        for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            let icons = info[key] as? [String: Any] ?? [:]
            for (name, a) in icons["CFBundleAlternateIcons"] as? [String: Any] ?? [:] {
                out[(a as? [String: Any])?["CFBundleIconName"] as? String ?? name] = .alternate
            }
            if let n = (icons["CFBundlePrimaryIcon"] as? [String: Any])?["CFBundleIconName"] as? String { out[n] = .app }
        }
        if let n = info["CFBundleIconName"] as? String { out[n] = .app }
        return out
    }

    /// A small render of a stack that is the same for the same artwork and settings, for listing a stack once when
    /// catalogs repeat it (SafariCore's ClassroomAppIcon is CoreTypes', PassKit's GenericIcon is Wallet's).
    static func fingerprint(catalog: String, stack: String) -> Data? {
        guard let c = try? GRCatalog(url: URL(fileURLWithPath: catalog)),
              let image = c.renderStack(stack, dark: false, clear: false, pixels: 32, deviceClass: 7),
              let ctx = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128,
                                  space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 32))
        return Data(bytes: data, count: 32 * 128)
    }

    /// A title for a stack outside the type declarations: "Health: Blood Oxygen", "SpringBoard: Home Screen", or the
    /// stack alone when it already says the bundle's name ("Preview Shell").
    static func title(_ s: FoundStack) -> String {
        var stack = GraphicIcons.words(s.stack)   // "Air Drop App Icon", "Application Icon"
        for suffix in [" Application Icon", " App Icon", " Icon", "Application Icon", "App Icon", "Icon"] where stack.hasSuffix(suffix) {
            stack = String(stack.dropLast(suffix.count)); break
        }
        func fold(_ t: String) -> String { t.lowercased().filter { $0.isLetter || $0.isNumber } }
        if stack.trimmingCharacters(in: .whitespaces).isEmpty { return s.bundleName }
        return fold(stack).contains(fold(s.bundleName)) ? stack : s.bundleName + ": " + stack
    }
}
