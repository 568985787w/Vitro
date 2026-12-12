import Foundation

// Layers made from picture files, as Insert ▸ Image…, Insert ▸ Linked Image… (Store) and `vitro new` add them.

extension SceneDocument {
    /// An image layer showing the file at `path`, centred. An icon places it as Icon Composer does: its own size at
    /// scale 1 (the size a .icon's image layer reads at, `Rasterizer.naturalSize`). A scene fits it into 60% of the canvas.
    func imageLayer(_ path: String, name: String, icon: Bool) -> LayerModel {
        var layer = LayerModel(name: name, kind: .image, x: canvasWidth / 2, y: canvasHeight / 2)
        layer.path = path
        if let natural = Rasterizer.naturalSize(path: path), natural.width > 0, natural.height > 0 {
            let k = icon ? 1 : min(1, min(canvasWidth * 0.6 / natural.width, canvasHeight * 0.6 / natural.height))
            layer.width = natural.width * k
            layer.height = natural.height * k
        }
        return layer
    }

    /// The same, following the file (LinkedFiles.swift).
    func linkedImageLayer(_ url: URL, icon: Bool) throws -> LayerModel {
        let snap = try LinkedFiles.snapshot(url.path)
        var layer = imageLayer(snap.path, name: url.deletingPathExtension().lastPathComponent, icon: icon)
        layer.link = LayerLink(file: url.path, stamp: snap.stamp, content: LinkedFiles.stamp(ofFile: snap.path))
        return layer
    }

    /// One vector layer per SVG element, bottom to top, and the crossings style suggested for their group.
    func vectorLayers(_ url: URL, icon: Bool) throws -> (layers: [LayerModel], crossings: CrossingStyle) {
        let svg = try SVGDocument.load(url)
        return SVGLayers.make(svg, canvas: canvas, natural: icon ? Rasterizer.naturalSize(path: url.path) : nil)
    }
}
