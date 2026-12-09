import AppKit
import CryptoKit
import SwiftUI

// Linked files (2026-12-07): an image layer that follows a file drawn elsewhere (Illustrator, Figma, Inkscape, Sketch).
// When the file changes, the layer shows it again; its place, size, glass, fill, opacity and appearances stay as they
// are. The idea is GIMP's link layers; the code is Vitro's own.
//
// - The layer shows a copy of the file (`snapshot`, in the session's Imports folder, named as the file), so the icon
//   keeps working without it and saves it into Assets like any image.
// - A linked SVG split into layers (Split into Layers) keeps the link: each part remembers its name in the file (its id
//   or label, as the split names it) and how the file was split. When the file changes it is split again the same way
//   and each part takes the piece with its name; a piece no longer there leaves the part as it was (reported), new
//   pieces are reported.
// - The link holds only while the layer shows what it made (`content`, a hash of the artwork): an edit to the artwork
//   in Vitro (recolor, delete or extract an element, replace the image) ends it, as editing a GIMP link layer does.
// - The app watches the linked files (Store, once a second); `vitro refresh` does it on the command line.
// - Saved under the layer's `vitro` key (`link`), which Icon Composer ignores.

/// What an image layer follows.
struct LayerLink: Codable, Hashable {
    /// The file, as an absolute path.
    var file: String
    /// A part of a split file: its name there (the element's id or label, the color, or "#n" for the nth unnamed piece).
    var part: String?
    /// How the file was split, for a part.
    var mode: SVGSplit.Mode?
    /// The layer's rotation and flip when it was split: the file is turned the same way before it is split again.
    var turn: Double?
    var flipped: Bool?
    /// The file's content when it was last read (a hash).
    var stamp: String?
    /// The artwork the link made (a hash): while the layer shows it, the link holds.
    var content: String?
    /// The layer's stretch (width, height factors) when it was split, applied the same way before it is split again.
    var stretch: [Double]? = nil

    var fileName: String { URL(fileURLWithPath: file).lastPathComponent }
    var title: String { part.map { "“\($0)” in \(fileName)" } ?? fileName }
}

enum LinkedFiles {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// What a refresh did.
    struct Report {
        var updated: [String] = []        // layers showing the file again
        var missingFiles: [String] = []   // linked files not found
        var missingParts: [String] = []   // parts no longer in their file
        var newParts: [String] = []       // pieces of a split file no layer shows
        var unlinked: [String] = []       // layers whose artwork was edited in Vitro
        /// Per layer: why it does not follow its file now.
        var problems: [UUID: String] = [:]

        var lines: [String] {
            var out: [String] = []
            if !updated.isEmpty { out.append("Updated from their files: " + updated.map { "“\($0)”" }.joined(separator: ", ") + ".") }
            out += missingFiles + missingParts + newParts
            if !unlinked.isEmpty { out.append("No longer linked (their artwork was edited in Vitro): " + unlinked.map { "“\($0)”" }.joined(separator: ", ") + ".") }
            return out
        }
    }

    // MARK: Content

    static func stamp(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stamps: [String: (key: String, stamp: String)] = [:]

    /// The hash of a file's content (remembered while its date and size stay the same); nil when it can't be read.
    static func stamp(ofFile path: String) -> String? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        let key = "\((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)|\(a[.size] as? Int ?? -1)"
        lock.lock()
        if let s = stamps[path], s.key == key { lock.unlock(); return s.stamp }
        lock.unlock()
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        let s = stamp(data)
        lock.lock()
        stamps[path] = (key, s)
        lock.unlock()
        return s
    }

    /// A copy of `file` as it is now, named as the file, in a folder of its own content: (its path, the file's hash).
    static func snapshot(_ file: String) throws -> (path: String, stamp: String) {
        let url = URL(fileURLWithPath: file)
        guard let data = try? Data(contentsOf: url) else { throw Failure(message: "\(url.lastPathComponent) can’t be read.") }
        let s = stamp(data)
        let dir = ImportsFolder.session.appendingPathComponent("Linked", isDirectory: true).appendingPathComponent(s, isDirectory: true)
        let dest = dir.appendingPathComponent(url.lastPathComponent)
        if !FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: dest, options: .atomic)
        }
        return (dest.path, s)
    }

    /// The key a split piece is linked by: its name, else its number.
    static func key(_ part: SVGSplit.Part, number n: Int) -> String { part.name ?? "#\(n + 1)" }

    /// Whether the layer still shows what its link made.
    static func holds(_ l: LayerModel) -> Bool {
        guard let link = l.link else { return false }
        guard let c = link.content else { return true }
        return stamp(ofFile: l.path) == c
    }
}

extension SceneDocument {
    /// Layer `id` (an image layer) shows `file` and follows it; its size becomes the file's as a replaced image's does.
    mutating func link(_ id: UUID, to file: String, icon: Bool) throws {
        guard let (gi, li) = indices(ofLayer: id), groups[gi].layers[li].kind == .image else { throw LinkedFiles.Failure(message: "Only an image layer can follow a file.") }
        let snap = try LinkedFiles.snapshot(file)
        var l = groups[gi].layers[li]
        let size = AppearanceImage.size(of: snap.path, like: l, icon: icon)
        l.path = snap.path
        l.width = size.width
        l.height = size.height
        l.link = LayerLink(file: file, stamp: snap.stamp, content: LinkedFiles.stamp(ofFile: snap.path))
        groups[gi].layers[li] = l
    }

    mutating func unlink(_ id: UUID) {
        guard let (gi, li) = indices(ofLayer: id) else { return }
        groups[gi].layers[li].link = nil
    }

    /// Ends the links of layers whose artwork an edit changed (compared with `old`): recolored, an element deleted or
    /// taken out, the image replaced. A copy showing other artwork (an appearance's image) does not follow either.
    mutating func dropEditedLinks(from old: SceneDocument) {
        var before: [UUID: (String, LayerLink?)] = [:]
        for g in old.groups { for l in g.layers where l.link != nil { before[l.id] = (l.path, l.link) } }
        for gi in groups.indices {
            for li in groups[gi].layers.indices where groups[gi].layers[li].link != nil {
                let l = groups[gi].layers[li]
                if let (path, link) = before[l.id], path == l.path, link == l.link { continue }
                if !LinkedFiles.holds(l) { groups[gi].layers[li].link = nil }
            }
        }
    }

    /// The linked files, each once.
    var linkedFiles: [String] {
        var seen = Set<String>(), out: [String] = []
        for g in groups { for l in g.layers { if let f = l.link?.file, seen.insert(f).inserted { out.append(f) } } }
        return out
    }

    /// Each linked layer whose file changed shows it again (`only`: just these files). Parts are cut again from the
    /// file split as before and matched by name.
    mutating func refreshLinks(only: Set<String>? = nil) -> LinkedFiles.Report {
        var report = LinkedFiles.Report()
        var splits: [String: [(key: String, url: URL)]] = [:]   // file|mode|turn|flip|stamp → pieces
        var splitFailures: [String: String] = [:]
        var linkedKeys: [String: Set<String>] = [:]              // file|mode|turn|flip → parts linked
        for gi in groups.indices {
            for li in groups[gi].layers.indices {
                guard var link = groups[gi].layers[li].link else { continue }
                var l = groups[gi].layers[li]
                guard LinkedFiles.holds(l) else {
                    groups[gi].layers[li].link = nil
                    report.unlinked.append(l.name)
                    continue
                }
                let family = "\(link.file)|\(link.mode?.rawValue ?? "")|\(link.turn ?? 0)|\(link.flipped == true)|\(link.stretch ?? [])"
                if let p = link.part { linkedKeys[family, default: []].insert(p) }
                if let only, !only.contains(link.file) { continue }
                guard FileManager.default.fileExists(atPath: link.file) else {
                    report.missingFiles.append("\(link.fileName), which “\(l.name)” follows, is missing.")
                    report.problems[l.id] = "\(link.fileName) is missing"
                    continue
                }
                guard let now = LinkedFiles.stamp(ofFile: link.file), now != link.stamp else { continue }
                guard let snap = try? LinkedFiles.snapshot(link.file) else {
                    report.problems[l.id] = "\(link.fileName) can’t be read"
                    continue
                }
                var path = snap.path
                if let part = link.part {
                    let key = family + "|" + snap.stamp
                    if splits[key] == nil, splitFailures[key] == nil {
                        var t = l
                        t.path = snap.path
                        t.rotation = link.turn
                        t.flipped = link.flipped
                        t.stretch = link.stretch.flatMap { $0.count == 2 ? CGSize(width: $0[0], height: $0[1]) : nil }
                        let base = LayerRotation.materialized(t, preview: false)
                        do {
                            let pieces = try SVGSplit.split(base.path, by: link.mode ?? .elements,
                                                            stem: URL(fileURLWithPath: link.file).deletingPathExtension().lastPathComponent).parts
                            splits[key] = pieces.enumerated().map { (LinkedFiles.key($0.element, number: $0.offset), $0.element.url) }
                        } catch { splitFailures[key] = error.localizedDescription }
                    }
                    guard let found = splits[key]?.first(where: { $0.key == part }) else {
                        report.missingParts.append("“\(l.name)”: \(link.fileName) no longer has “\(part)”, so the layer stays as it was.")
                        report.problems[l.id] = "“\(part)” is no longer in \(link.fileName)"
                        continue
                    }
                    path = found.url.path
                }
                // Its piece unchanged (another part of the file changed): the layer stays as it is.
                let made = LinkedFiles.stamp(ofFile: path)
                if made != nil, made == link.content {
                    link.stamp = snap.stamp
                    groups[gi].layers[li].link = link
                    continue
                }
                // A page of another size: the layer keeps its scale, so it grows or shrinks with the page.
                if let o = Rasterizer.naturalSize(path: l.path), let n = Rasterizer.naturalSize(path: path), o.width > 0, o.height > 0, o != n {
                    l.width *= n.width / o.width
                    l.height *= n.height / o.height
                }
                l.path = path
                link.stamp = snap.stamp
                link.content = made
                l.link = link
                groups[gi].layers[li] = l
                report.updated.append(l.name)
            }
        }
        // Pieces of a split file that no layer shows (added in the drawing app).
        for (key, pieces) in splits {
            let family = key.components(separatedBy: "|").dropLast().joined(separator: "|")
            let new = pieces.map(\.key).filter { !(linkedKeys[family]?.contains($0) ?? false) }
            if !new.isEmpty, let file = family.components(separatedBy: "|").first {
                report.newParts.append("\(URL(fileURLWithPath: file).lastPathComponent) has new parts no layer shows: " + new.map { "“\($0)”" }.joined(separator: ", ") + ".")
            }
        }
        return report
    }
}

// MARK: - The app

extension Store {
    /// The selected image layer, when it alone is selected.
    var selectedImageLayer: LayerModel? {
        guard !isMultiSelection, case .layer(let id)? = selection, let (gi, li) = document.indices(ofLayer: id) else { return nil }
        let l = document.groups[gi].layers[li]
        return l.kind == .image && !l.followsOthers ? l : nil
    }

    var canLink: Bool { selectedImageLayer != nil }
    var selectedLink: LayerLink? { selectedImageLayer?.link }

    /// Link to File…: the selected image layer shows a file and follows it.
    func linkSelectedLayer() {
        guard let l = selectedImageLayer, let url = chooseImage() else { return }
        var doc = document
        do {
            try doc.link(l.id, to: url.path, icon: isIcon)
            commitUndo()
            document = doc
            commitUndo()
        } catch { alert("“\(l.name)” can’t follow this file.", error) }
    }

    /// Insert ▸ Linked Image…: a new image layer following a file.
    func addLinkedImage() {
        guard let url = chooseImage() else { return }
        do {
            let snap = try LinkedFiles.snapshot(url.path)
            var layer = LayerModel(name: url.deletingPathExtension().lastPathComponent, kind: .image, x: center.x, y: center.y)
            layer.path = snap.path
            if let natural = Rasterizer.naturalSize(path: snap.path), natural.width > 0, natural.height > 0 {
                // An icon places it at its own size, as Icon Composer does; a scene fits it into 60% of the canvas.
                let k = isIcon ? 1 : min(1, min(document.canvasWidth * 0.6 / natural.width, document.canvasHeight * 0.6 / natural.height))
                layer.width = natural.width * k
                layer.height = natural.height * k
            }
            layer.link = LayerLink(file: url.path, stamp: snap.stamp, content: LinkedFiles.stamp(ofFile: snap.path))
            insert(layer, groupName: layer.name)
        } catch { alert("This file can’t be linked.", error) }
    }

    func unlinkSelectedLayer() {
        guard let l = selectedImageLayer, l.link != nil else { return }
        commitUndo()
        editLayer(l.id) { $0.link = nil }
        commitUndo()
        linkProblems[l.id] = nil
    }

    func revealLinkedFile() {
        guard let f = selectedLink?.file else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f)])
    }

    /// Reload Linked Files: every linked layer shows its file as it is now; what can't be followed is reported.
    func reloadLinks() {
        let report = refreshLinkedLayers(only: nil)
        let alert = NSAlert()
        if report.lines.isEmpty {
            alert.messageText = document.linkedFiles.isEmpty ? "No layer follows a file." : "The linked layers already show their files."
        } else {
            alert.messageText = report.updated.isEmpty ? "The linked layers weren’t updated." : "Linked layers updated."
            alert.informativeText = report.lines.joined(separator: "\n\n")
        }
        alert.runModal()
    }

    /// Refreshes linked layers as one undo step; notes what can't be followed per layer (shown in the inspector).
    @discardableResult func refreshLinkedLayers(only: Set<String>?) -> LinkedFiles.Report {
        var doc = document
        let report = doc.refreshLinks(only: only)
        if doc != document {
            commitUndo()
            document = doc
            commitUndo()
        }
        var problems: [UUID: String] = [:]
        for g in document.groups {
            for l in g.layers where l.link != nil {
                let inScope = only.map { $0.contains(l.link!.file) } ?? true
                problems[l.id] = inScope ? report.problems[l.id] : linkProblems[l.id]
            }
        }
        if problems != linkProblems { linkProblems = problems }
        return report
    }

    /// Watches the linked files: a change (its date or size) refreshes the layers following it, once a second. Started
    /// with the Store; a document opened sees its files afresh (`linkSeen` cleared), so files changed meanwhile show.
    func watchLinks() {
        guard linkTimer == nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkLinkedFiles() } }
        RunLoop.main.add(t, forMode: .common)
        linkTimer = t
    }

    func checkLinkedFiles() {
        let files = document.linkedFiles
        guard !files.isEmpty else { linkSeen = [:]; return }
        var changed = Set<String>()
        var seen: [String: String] = [:]
        for f in files {
            let a = try? FileManager.default.attributesOfItem(atPath: f)
            let key = a.map { "\(($0[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)|\($0[.size] as? Int ?? -1)" } ?? "missing"
            seen[f] = key
            if linkSeen[f] != key { changed.insert(f) }
        }
        linkSeen = seen
        if !changed.isEmpty { refreshLinkedLayers(only: changed) }
    }
}

/// The inspector's Linked row: the file (and part) a layer follows, or why it can't follow it now. It observes the
/// problems itself: they change while the layer doesn't (the file renamed back, found again).
struct LinkedRow: View {
    let id: UUID
    let link: LayerLink
    @ObservedObject var problems: Snapshot<[UUID: String]>

    var body: some View {
        let problem = problems.value[id]
        PropertyRow("Linked", InspectorIcon(name: "link")) {
            Text(problem ?? link.title)
                .foregroundStyle(problem == nil ? Color.secondary : Color.orange)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(problem.map { "\($0). The layer shows the file as it last was." } ?? "")
        }
    }
}
