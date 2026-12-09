import AppKit

// A different image in one appearance (2026-12-07). icon.json has no per-appearance image: ictool draws a layer's
// "image-name-specializations" with the base image in every appearance (measured: a red square in Default with a blue
// circle for Dark rendered the red square in both). What Icon Composer and the system do honour is per-appearance
// "hidden". So Replace for Dark (or Mono, which Clear and Tinted share) adds a copy of the layer showing the new
// image, shown only in that appearance, and hides the original there: two layers, both drawn natively (ictool:
// Default the square, Dark the circle).

enum AppearanceImage {
    /// The appearances an image can be replaced in: Dark, and Mono in an icon (scenes have Default and Dark).
    static func appearances(icon: Bool) -> [String] { icon ? ["dark", "tinted"] : ["dark"] }

    /// The layer's size at scale 1 for a new image: its own size in an icon (as Icon Composer reads it), else the
    /// image fitted to the layer's height.
    static func size(of path: String, like l: LayerModel, icon: Bool) -> CGSize {
        guard let natural = Rasterizer.naturalSize(path: path), natural.width > 0, natural.height > 0 else { return CGSize(width: l.width, height: l.height) }
        return icon ? natural : CGSize(width: natural.width * l.height / natural.height, height: l.height)
    }
}

extension SceneDocument {
    /// Shows `path` in place of layer `id`'s image in `appearance` ("dark", "tinted"): a copy of the layer just above
    /// it, shown only there, the layer hidden there. A layer already shown only in that appearance takes the image
    /// itself. Returns the id of the layer showing the new image.
    mutating func replaceImage(of id: UUID, in appearance: String, with path: String, icon: Bool) -> UUID? {
        guard let (gi, li) = indices(ofLayer: id), groups[gi].layers[li].kind == .image else { return nil }
        let chain = self.chain
        var l = groups[gi].layers[li]
        let size = AppearanceImage.size(of: path, like: l, icon: icon)
        if l.variants?.specialized[appearance]?["hidden"] == .bool(true), l.baseValue("hidden") == .bool(false) {
            l.path = path
            l.width = size.width
            l.height = size.height
            groups[gi].layers[li] = l
            return l.id
        }
        var v = l.variants ?? StyleVariants(base: l.styleValues())
        // The copy: hidden except in the appearance (its other appearances' own visibility goes; platforms' stays).
        var copy = l
        var cv = v
        for a in StyleVariants.appearances { cv.specialized[a]?["hidden"] = nil; if cv.specialized[a]?.isEmpty == true { cv.specialized[a] = nil } }
        cv.base["hidden"] = .bool(false)
        cv.specialized[appearance, default: [:]]["hidden"] = .bool(true)
        copy.id = UUID()
        copy.name = "\(l.name) (\(StyleVariants.title(appearance)))"
        copy.path = path
        copy.link = nil   // shows another image (LinkedFiles.swift)
        copy.width = size.width
        copy.height = size.height
        copy.variants = cv
        copy = copy.showing(chain)
        // The layer: hidden in the appearance.
        v.specialized[appearance, default: [:]]["hidden"] = .bool(false)
        l.variants = v
        l = l.showing(chain)
        groups[gi].layers[li] = l
        groups[gi].layers.insert(copy, at: li + 1)
        return copy.id
    }
}

extension Store {
    /// The inspector's Image ▸ Replace for Dark… / Mono…: picks an image and shows it in that appearance only.
    func replaceImage(of id: UUID, in appearance: String) {
        guard let url = chooseImage() else { return }
        var doc = document
        guard let shown = doc.replaceImage(of: id, in: appearance, with: url.path, icon: isIcon) else { NSSound.beep(); return }
        commitUndo()
        document = doc
        commitUndo()
        select([.layer(shown)], primary: .layer(shown))
    }
}
