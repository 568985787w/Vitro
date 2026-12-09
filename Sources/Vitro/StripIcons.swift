import AppKit
import SwiftUI

/// The icon itself on the canvas's bottom switches (platform and appearance), as Icon Composer draws them: a 32 pt
/// render of the document in each choice. Rendered off the main thread at 64 px once the document has been still for a
/// moment (an edit, a drag), and not again while nothing they show changed.
///
/// Every platform gets Default, Dark and a Mono one, so clicking an appearance finds each switch's picture ready (only
/// the shown platform had all three, and the watch's switch went blank and came back a moment after the others,
/// 2026-11-29). Another appearance or tint with the same scene renders only what is missing (another appearance at
/// once); until a Mono
/// picture for the new choice is there, the last Mono one stands in (`image`), not the empty slot.
final class StripIcons: ObservableObject {
    struct Key: Hashable { let platform: Platform; let appearance: Appearance }
    @Published private(set) var images: [Key: NSImage] = [:]

    private let queue = DispatchQueue(label: "vitro.strip-icons", qos: .utility)
    private let engine = RenderEngine()
    private var pending: DispatchWorkItem?
    private var last: (SceneDocument, Appearance)?
    private var shownScene: SceneDocument?   // the scene `images` show (`content`), with this tint
    private var shownTint: Tint?
    private var generation = 0               // the latest update: an older render that lands later is dropped
    static let pixels = 64   // 32 pt at 2×

    /// The picture for a switch, or the platform's last Mono one standing in for another Mono choice.
    func image(_ k: Key) -> NSImage? {
        if let i = images[k] { return i }
        guard k.appearance.isMono else { return nil }
        return images.first { $0.key.platform == k.platform && $0.key.appearance.isMono }?.value
    }

    /// The scene apart from the appearance and tint shown.
    private static func content(_ d: SceneDocument) -> SceneDocument {
        var c = d
        c.appearance = .default
        c.tintSettings = nil
        c.showCurrent()
        return c
    }

    func update(_ d: SceneDocument, mono: Appearance, backdrop: CGColor) {
        if let last, last.0 == d, last.1 == mono { return }
        last = (d, mono)
        pending?.cancel()
        generation += 1
        let gen = generation, scene = Self.content(d)
        let platforms = IconFile.platforms(of: d).isEmpty ? [d.platform] : IconFile.platforms(of: d)
        var wanted = Set<Key>()
        for p in Set(platforms + [d.platform]) {
            // (A scene: Default and Dark only.)
            for a in d.icon == nil ? [Appearance.default, .dark] : [Appearance.default, .dark, d.appearance.isMono ? d.appearance : mono] {
                wanted.insert(Key(platform: p, appearance: a))
            }
        }
        // The same scene in another appearance or tint: the pictures it does not change stay.
        let sameScene = shownScene == scene
        var kept: [Key: NSImage] = [:]
        if sameScene {
            for (k, v) in images where wanted.contains(k) && (shownTint == d.tint || !k.appearance.isTinted) { kept[k] = v }
        }
        let todo = wanted.subtracting(kept.keys)
        guard !todo.isEmpty else { images = kept; return }
        let tint = d.tint
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            var out = kept
            var settings = ExportSettings()
            settings.clearOnBackdrop = true
            for k in todo {
                let column = ExportColumn(id: "strip", section: "", title: "", pixels: Self.pixels, platform: k.platform, device: nil, full: false, token: "")
                guard let image = IconSetExporter.render(d, k.appearance, column, rightToLeft: false, tint: d.tint, settings: settings,
                                                   backdrop: IconBackdrop(color: backdrop), engine: self.engine) else { continue }
                out[k] = NSImage(cgImage: image, size: NSSize(width: image.width / 2, height: image.height / 2))
            }
            DispatchQueue.main.async {
                guard gen == self.generation else { return }
                self.images = out
                self.shownScene = scene
                self.shownTint = tint
            }
        }
        pending = work
        // At once for another appearance; a tint moving (its slider dragged) waits for it to rest, as an edit does:
        // a set of renders for every step of the drag took the GPU from the canvas.
        queue.asyncAfter(deadline: .now() + (sameScene && shownTint == tint ? 0 : 0.4), execute: work)
    }
}
