import AppKit
import CoreImage
import ImageIO
import IOSurface
import UniformTypeIdentifiers

/// A picture behind the canvas and the exploded view (the preview's backdrop, not part of the scene): an image file,
/// or one of macOS's wallpapers. A dynamic wallpaper (HEIC with Apple's desktop metadata) shows the frame for the
/// time of day, or for light or dark, as the desktop would: `apr` holds a light and a dark frame, `h24` frames by the
/// time of day, `solar` frames by the sun's height and direction (estimated from the clock, the location unknown).
/// Icon Composer's own backgrounds (six 8192-pixel pictures in its IconComposerKit framework), read from the
/// installed app where it is; nothing of them is copied into Vitro.
enum ICBackgrounds {
    static let urls: [URL] = {
        var apps: [URL] = []
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.IconComposer") { apps.append(app) }
        apps.append(URL(fileURLWithPath: "/Applications/Xcode.app/Contents/Applications/Icon Composer.app"))
        for app in apps {
            let folder = app.appendingPathComponent("Contents/Frameworks/IconComposerKit.framework/Resources/Backgrounds")
            let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { ["jpeg", "jpg", "png", "heic"].contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            if !files.isEmpty { return files }
        }
        return []
    }()

    static func contains(_ url: URL) -> Bool {
        let p = url.resolvingSymlinksInPath().path
        return urls.contains { $0.resolvingSymlinksInPath().path == p }
    }

    /// A picture's name for its tooltip: "1 - sine-purple-orange.jpeg" → "sine purple orange".
    static func title(_ url: URL) -> String {
        var name = url.deletingPathExtension().lastPathComponent
        if urls.contains(url), let dash = name.range(of: " - ") { name = String(name[dash.upperBound...]).replacingOccurrences(of: "-", with: " ") }
        return name
    }
}

/// Where the picture backdrop is moved to and how far it is scaled, set by dragging and pinching it on the export
/// window's preview (one background: the canvas, the 3D view and Clear on Background's exports all show it there).
/// The offset in canvas units, the scale about the canvas's middle. Kept between launches; a new picture starts at none.
struct BackdropPlacement: Codable, Equatable {
    var offset = CGSize.zero
    var scale = 1.0
    var isNone: Bool { self == BackdropPlacement() }

    /// `r`, where the picture lies in view points with the canvas at Fit (its middle at `middle`, `fit` points a
    /// canvas unit), moved and scaled.
    func apply(_ r: CGRect, middle: CGPoint, fit: CGFloat) -> CGRect {
        let s = CGFloat(scale)
        return CGRect(x: middle.x + (r.minX - middle.x) * s + offset.width * fit, y: middle.y + (r.minY - middle.y) * s + offset.height * fit,
                      width: r.width * s, height: r.height * s)
    }

    /// Scaled to `scale` about the canvas's middle: what lies behind the icon's middle stays there.
    func scaled(to new: Double) -> BackdropPlacement {
        let k = new / max(scale, 0.0001)
        return BackdropPlacement(offset: CGSize(width: offset.width * k, height: offset.height * k), scale: new)
    }

    static let scales = 0.1...20.0
}

enum BackdropPicture {
    /// What lies behind `r` (view points) in `image`, the backdrop as a view `viewWidth` points wide shows it, for a
    /// live tile's plate, and where that piece lies. Past the image's edge, `standIn` (handed only the part inside the
    /// view, the system's plate drew its glass over part of a tile that crossed the edge, the rest showing the
    /// backdrop bare). At most 4096 pixels a side: a tile zoomed far in gets its backdrop at a lower resolution,
    /// stretched over it by the plate.
    static func piece(of image: CGImage, viewWidth: CGFloat, rect r: CGRect, standIn: CGColor) -> (CGImage, CGRect)? {
        let scale = CGFloat(image.width) / max(viewWidth, 1)
        let px = CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale).integral
        let rect = CGRect(x: px.minX / scale, y: px.minY / scale, width: px.width / scale, height: px.height / scale)
        let inside = px.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !inside.isNull, inside.width >= 1, inside.height >= 1, let part = image.cropping(to: inside) else { return nil }
        if inside == px { return (part, rect) }
        let f = min(1, 4096 / max(px.width, px.height))
        let w = max(1, Int((px.width * f).rounded())), h = max(1, Int((px.height * f).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: Rasterizer.sRGB,
                                  bitmapInfo: Rasterizer.bgra) else { return nil }
        ctx.interpolationQuality = f < 1 ? .medium : .none
        ctx.setFillColor(standIn)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(part, in: CGRect(x: (inside.minX - px.minX) * f, y: (px.maxY - inside.maxY) * f, width: inside.width * f, height: inside.height * f))
        return ctx.makeImage().map { ($0, rect) }
    }

    struct Loaded {
        let url: URL
        let image: CGImage
        let dynamic: Bool
        let average: CGColor   // the toolbar's edge and the 3D view's stage around the picture
        var pixels: CGSize = .zero   // the file's own size (`image` may be read smaller)
        /// A movie's frame as `image` shows it, for layers to show (`contents(for:)`).
        var surface: IOSurface?
        /// Which picture this is, for keys of what was made from it: a movie's frames come one after another, and a
        /// new frame's image may take the memory (the identity) of one gone before.
        var serial = Loaded.next()

        private static let lock = NSLock()
        nonisolated(unsafe) private static var count = 0
        private static func next() -> Int { lock.lock(); defer { lock.unlock() }; count += 1; return count }
    }

    /// What a layer showing `picture` takes as its contents: the movie frame's IOSurface when `picture` is the frame
    /// `loaded` holds (matched to the screen on the GPU), else the picture.
    static func contents(for picture: CGImage, _ loaded: Loaded?) -> AnyObject {
        if let loaded, loaded.image === picture, let s = loaded.surface { return s }
        return picture
    }

    /// A movie file: the backdrop plays it (`Store.backdropVideo`), muted and looping.
    static func isMovie(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) ?? false
    }

    /// The frame to show now: dark for a dark appearance where the wallpaper has one.
    static func load(_ url: URL, dark: Bool, at date: Date = Date()) -> Loaded? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        var index = 0
        var dynamic = false
        if count > 1, let meta = CGImageSourceCopyMetadataAtIndex(source, 0, nil) {
            func plist(_ name: String) -> [String: Any]? {
                guard let tag = CGImageMetadataCopyTagWithPath(meta, nil, "apple_desktop:\(name)" as CFString),
                      let text = CGImageMetadataTagCopyValue(tag) as? String, let data = Data(base64Encoded: text) else { return nil }
                return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
            }
            let calendar = Calendar.current
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            let hours = Double(parts.hour ?? 12) + Double(parts.minute ?? 0) / 60
            if let apr = plist("apr") {
                index = (dark ? apr["d"] : apr["l"]) as? Int ?? 0
                dynamic = true
            } else if let h24 = plist("h24"), let entries = h24["ti"] as? [[String: Any]] {
                // the last frame whose time of day (a fraction of the day) has passed
                let now = hours / 24
                let sorted = entries.compactMap { e -> (Double, Int)? in
                    guard let t = e["t"] as? Double, let i = e["i"] as? Int else { return nil }
                    return (t, i)
                }.sorted { $0.0 < $1.0 }
                index = (sorted.last { $0.0 <= now } ?? sorted.last)?.1 ?? 0
                dynamic = true
            } else if let solar = plist("solar") {
                if let ap = solar["ap"] as? [String: Any], let i = (dark ? ap["d"] : ap["l"]) as? Int, dark {
                    index = i
                } else if let entries = solar["si"] as? [[String: Any]] {
                    // The sun from the clock: up from 6 to 18, highest at noon, from the east in the morning.
                    let altitude = 60 * sin((hours - 6) / 12 * .pi)
                    let azimuth = 90 + 180 * (hours - 6) / 12
                    var best = (distance: Double.infinity, index: 0)
                    for e in entries {
                        guard let a = e["a"] as? Double, let z = e["z"] as? Double, let i = e["i"] as? Int else { continue }
                        let d = pow(a - altitude, 2) + pow((z - azimuth) / 3, 2)
                        if d < best.distance { best = (d, i) }
                    }
                    index = best.index
                }
                dynamic = true
            }
        }
        // A very large single picture (Icon Composer's backgrounds are 8192 pixels a side, 256 MB decoded) is read at
        // 4096 pixels: the backdrop never needs more.
        let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let side = max(props?[kCGImagePropertyPixelWidth] as? Int ?? 0, props?[kCGImagePropertyPixelHeight] as? Int ?? 0)
        let options: CFDictionary? = side > 6144 ? [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 4096,
                                                    kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary : nil
        guard index < count, let image = options.map({ CGImageSourceCreateThumbnailAtIndex(source, index, $0) }) ?? CGImageSourceCreateImageAtIndex(source, index, nil)
        else { return nil }
        return Loaded(url: url, image: image, dynamic: dynamic, average: average(image),
                      pixels: side > 0 ? CGSize(width: props?[kCGImagePropertyPixelWidth] as? Int ?? image.width,
                                                height: props?[kCGImagePropertyPixelHeight] as? Int ?? image.height)
                                       : CGSize(width: image.width, height: image.height))
    }

    static func average(_ image: CGImage) -> CGColor {
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: Rasterizer.sRGB,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return CGColor(srgbRed: Double(px[0]) / 255, green: Double(px[1]) / 255, blue: Double(px[2]) / 255, alpha: 1)
    }

    /// macOS's wallpapers that are image files on this Mac: the system's, those it has downloaded, and the current
    /// desktop picture (when it is an image file).
    static func systemWallpapers() -> [URL] {
        let fm = FileManager.default
        var found: [URL] = []
        let folders = [URL(fileURLWithPath: "/System/Library/Desktop Pictures"), URL(fileURLWithPath: "/Library/Desktop Pictures"),
                       fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/com.apple.mobileAssetDesktop")]
        for folder in folders {
            let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            found += files.filter { ["heic", "jpg", "jpeg", "png"].contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
        if let screen = NSScreen.main, let current = NSWorkspace.shared.desktopImageURL(for: screen),
           fm.fileExists(atPath: current.path), CGImageSourceCreateWithURL(current as CFURL, nil) != nil,
           !found.contains(current) {
            found.insert(current, at: 0)
        }
        return found
    }

    private static var thumbnails: [String: CGImage] = [:]

    /// A small picture for the chooser (the first frame), made once; `zoom` above 1 keeps only the middle (Icon
    /// Composer shows its backgrounds' middle, about 2.75 times closer in its chooser and 2 times on the toolbar).
    static func thumbnail(_ url: URL, zoom: Double = 1) -> CGImage? {
        let key = "\(url.path)|\(zoom)"
        if let known = thumbnails[key] { return known }
        if isMovie(url) {   // its first frame
            guard let frame = VideoFrames.thumbnail(url.path, maxSide: 160 * max(zoom, 1)) else { return nil }
            thumbnails[key] = frame
            return frame
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                          kCGImageSourceThumbnailMaxPixelSize: Int(160 * max(zoom, 1)),
                                                                          kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
        var out = image
        if zoom > 1 {
            let w = Double(image.width) / zoom, h = Double(image.height) / zoom
            out = image.cropping(to: CGRect(x: (Double(image.width) - w) / 2, y: (Double(image.height) - h) / 2, width: w, height: h).integral) ?? image
        }
        thumbnails[key] = out
        return out
    }

    /// The picture at `pixels` in an IOSurface, for Core Image to read every frame (a 6K wallpaper as a CGImage was
    /// taken in again each time: a turn of the 3D view went from about 15 to 200–500 ms a frame).
    static func surfaceImage(_ image: CGImage, pixels: CGSize) -> CIImage? {
        let w = Int(min(4096, pixels.width.rounded())), h = Int(min(4096, pixels.height.rounded()))
        guard w >= 1, h >= 1, let surface = IOSurface(properties: [.width: w, .height: h, .bytesPerElement: 4,
                                                                   .pixelFormat: kCVPixelFormatType_32BGRA]) else { return nil }
        surface.lock(options: [], seed: nil)
        if let ctx = CGContext(data: surface.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: surface.bytesPerRow,
                               space: Rasterizer.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        surface.unlock(options: [], seed: nil)
        return CIImage(ioSurface: surface, options: [.colorSpace: Rasterizer.sRGB])
    }

    /// Where a picture of `size` lands filling `bounds` (cut to its middle, as the desktop does).
    /// Where the backdrop picture lies in a view (points, y down) whose canvas sits centred in `area` at `fit` points a
    /// unit (the canvas at Fit): Icon Composer's own backgrounds as Icon Composer lays them out (`onCanvas`); any other
    /// picture filling the view, as before. The canvas and the 3D view both place it so.
    static func inView(_ loaded: Loaded, bounds: CGRect, area: CGRect, canvas: CGSize, fit: CGFloat) -> CGRect {
        let size = CGSize(width: loaded.image.width, height: loaded.image.height)
        guard ICBackgrounds.contains(loaded.url) else { return fill(size, in: bounds) }
        let u = onCanvas(pixels: loaded.pixels.width > 0 ? loaded.pixels : size, canvas: canvas)
        let x = area.midX - canvas.width * fit / 2, y = area.midY - canvas.height * fit / 2
        return CGRect(x: x + u.minX * fit, y: y + u.minY * fit, width: u.width * fit, height: u.height * fit)
    }

    /// Where a picture lies on the canvas (canvas units, the canvas's top-left at the origin), as Icon Composer lays
    /// its background out (measured 2026-11-29 against its 8192-pixel backgrounds and a 2048-pixel picture, at two
    /// window sizes and three zooms): one of the picture's pixels to a canvas unit, but at least six canvases across
    /// (covering a square that size), centred on the canvas, and panned and zoomed with it.
    static func onCanvas(pixels: CGSize, canvas: CGSize) -> CGRect {
        let k = max(1, 6 * max(canvas.width, canvas.height) / max(min(pixels.width, pixels.height), 1))
        let w = pixels.width * k, h = pixels.height * k
        return CGRect(x: canvas.width / 2 - w / 2, y: canvas.height / 2 - h / 2, width: w, height: h)
    }

    static func fill(_ size: CGSize, in bounds: CGRect) -> CGRect {
        let k = max(bounds.width / max(size.width, 1), bounds.height / max(size.height, 1))
        let w = size.width * k, h = size.height * k
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }
}
