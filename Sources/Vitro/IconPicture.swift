import Foundation

// The picture files an icon can hold (measured 2026-12-15 with Xcode 27.2). Icon Composer draws any picture ImageIO reads,
// turned as its EXIF orientation says. Xcode (actool) refuses an icon with a picture file of another type than these, told
// by its extension whatever is in it, and draws a photo's pixels unturned, squashed into the turned photo's frame. So a
// save writes every other picture anew, as an upright PNG: the layer looks the same in Vitro, Icon Composer and the app.

enum IconPicture {
    enum Problem {
        case type     // Xcode doesn't take the file
        case turned   // Xcode ignores its EXIF orientation
    }

    private static let types: Set<String> = ["svg", "png", "jpg", "jpeg", "jpe", "heic", "heif"]

    /// Why Xcode can't use the file at `path` as it is.
    static func problem(_ path: String) -> Problem? {
        guard types.contains((path as NSString).pathExtension.lowercased()) else { return .type }
        return Rasterizer.turned(path) ? .turned : nil
    }

    /// Why a save writes the picture at `path` anew; nil where the file goes in as it is (also one that can't be read).
    static func rewritten(_ path: String) -> Problem? { problem(path).flatMap { Rasterizer.load(path: path) == nil ? nil : $0 } }

    /// The file name of the picture at `path` in an icon.
    static func name(_ path: String) -> String {
        let url = URL(fileURLWithPath: path)
        return rewritten(path) == nil ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent + ".png"
    }

    /// Writes the picture at `path` to `dest`, an upright PNG.
    static func write(_ path: String, to dest: URL) throws {
        guard let image = Rasterizer.load(path: path),
              // (A PNG holds no CMYK.)
              Rasterizer.writePNG(image, to: dest) || Rasterizer.rgb(image).map({ Rasterizer.writePNG($0, to: dest) }) == true else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: dest.path])
        }
    }
}
