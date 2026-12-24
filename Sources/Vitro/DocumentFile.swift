import AppKit

// The open document's file: where it is now, whether another app changed it, and the pictures it and its undo steps need.
//
// A document holds its pictures as paths, so a save must not take away what one of them points at:
// - Saving in place may replace “tex.png” with another picture of that name. Undo steps from before the save still mean
//   the old one, so the save keeps a copy for them (`FileSteps`) while Vitro runs.
// - The file may be renamed in Finder while it is open: its pictures then have another path (`OpenFile`).
// - A scene is one .json naming its pictures. Those Vitro keeps only for now (imported icons, linked and edited files)
//   are copied into a folder beside it when it is saved (`SceneImages`).

extension SceneDocument {
    /// Changes the paths of the pictures (and the background's movie) the document shows.
    mutating func mapFiles(_ change: (String) throws -> String) rethrows {
        func map(_ f: inout Fill) throws {
            if !f.imagePath.isEmpty { f.imagePath = try change(f.imagePath) }
            if let v = f.videoPath, !v.isEmpty { f.videoPath = try change(v) }
        }
        try map(&background)
        if var v = variants {
            if case .fill(var f)? = v.base["fill"] { try map(&f); v.base["fill"] = .fill(f) }
            for k in Array(v.specialized.keys) {
                guard case .fill(var f)? = v.specialized[k]?["fill"] else { continue }
                try map(&f)
                v.specialized[k]?["fill"] = .fill(f)
            }
            variants = v
        }
        for gi in groups.indices {
            for li in groups[gi].layers.indices {
                let l = groups[gi].layers[li]
                if l.kind == .image, !l.path.isEmpty {
                    let path = try change(l.path)
                    groups[gi].layers[li].path = path
                    // A link holds for the same picture in another file, also one a save wrote anew (`IconPicture`).
                    if path != l.path, l.link?.content != nil, LinkedFiles.holds(l), let now = LinkedFiles.stamp(ofFile: path) {
                        groups[gi].layers[li].link?.content = now
                    }
                }
                try WrittenFills.mapImagePaths(&groups[gi].layers[li], change)
            }
        }
    }

    /// The paths of the pictures the document shows.
    var files: Set<String> {
        var out = Set<String>(), copy = self
        copy.mapFiles { out.insert($0); return $0 }
        return out
    }
}

/// Where the pictures undo steps mean are now. Each save that replaced some, and each move of the document, is a step;
/// an undo state from before it goes through it when it comes back.
struct FileSteps {
    private var steps: [(String) -> String] = []
    /// The pictures undo states show.
    private(set) var needed = Set<String>()
    var count: Int { steps.count }

    mutating func need(_ doc: SceneDocument) { needed.formUnion(doc.files) }

    mutating func add(_ step: @escaping (String) -> String) {
        steps.append(step)
        needed = Set(needed.map(step))
    }

    /// `doc`, kept when there were `count` steps, as it is found now.
    func current(_ doc: SceneDocument, from count: Int) -> SceneDocument {
        guard count < steps.count else { return doc }
        var d = doc
        d.mapFiles { path in steps[count...].reduce(path) { $1($0) } }
        return d
    }

    /// Copies of the needed pictures in the icon at `url` that `package`, about to take its place, no longer has as
    /// they are: path → copy.
    func kept(from url: URL, before package: URL) -> [String: String] {
        let fm = FileManager.default
        let assets = url.appendingPathComponent("Assets")
        var out: [String: String] = [:]
        for path in needed where (path as NSString).deletingLastPathComponent == assets.path {
            let name = (path as NSString).lastPathComponent
            guard fm.fileExists(atPath: path), !fm.contentsEqual(atPath: path, andPath: package.appendingPathComponent("Assets").appendingPathComponent(name).path) else { continue }
            let dir = ImportsFolder.session.appendingPathComponent("Replaced", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
            let copy = dir.appendingPathComponent(name)
            guard (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil, (try? fm.copyItem(atPath: path, toPath: copy.path)) != nil else { continue }
            out[path] = copy.path
        }
        return out
    }
}

/// The document's file held open (for its events only, so its disk can still be ejected): tells where it is after it was
/// renamed or moved.
final class OpenFile {
    private let descriptor: Int32

    init?(_ url: URL) {
        descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
    }

    deinit { close(descriptor) }

    /// Where the file is; nil when it was deleted.
    var url: URL? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return nil }
        let path = String(cString: buffer)
        var here = stat(), there = stat()
        guard fstat(descriptor, &here) == 0, stat(path, &there) == 0, here.st_ino == there.st_ino, here.st_dev == there.st_dev else { return nil }
        return URL(fileURLWithPath: path)
    }
}

/// Pictures of a saved scene that would otherwise go with Vitro's temporary files.
enum SceneImages {
    static func folder(for scene: URL) -> URL {
        scene.deletingLastPathComponent().appendingPathComponent(scene.deletingPathExtension().lastPathComponent + " Images", isDirectory: true)
    }

    /// Whether Vitro, or the system, may remove the file at `path` by itself.
    static func isTemporary(_ path: String) -> Bool {
        let fm = FileManager.default
        let roots = [ImportsFolder.root, ImportsFolder.defaultRoot, fm.temporaryDirectory] + fm.urls(for: .cachesDirectory, in: .userDomainMask)
        let p = URL(fileURLWithPath: path).standardizedFileURL.path
        return roots.contains { p.hasPrefix($0.standardizedFileURL.path + "/") }
    }

    /// Copies the temporary pictures of `doc` into the folder beside `scene`: path → copy. Nothing there is replaced: undo
    /// steps and other scenes may show it.
    static func keep(_ doc: SceneDocument, beside scene: URL) throws -> [String: String] {
        let fm = FileManager.default
        let folder = folder(for: scene)
        var out: [String: String] = [:]
        for path in doc.files.sorted() where isTemporary(path) && fm.fileExists(atPath: path) && !path.hasPrefix(folder.path + "/") {
            let name = URL(fileURLWithPath: path).lastPathComponent as NSString
            let ext = name.pathExtension
            var dest = folder.appendingPathComponent(name as String), i = 2
            while fm.fileExists(atPath: dest.path), !fm.contentsEqual(atPath: path, andPath: dest.path) {
                dest = folder.appendingPathComponent("\(name.deletingPathExtension) \(i)" + (ext.isEmpty ? "" : "." + ext))
                i += 1
            }
            if !fm.fileExists(atPath: dest.path) {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                try fm.copyItem(at: URL(fileURLWithPath: path).resolvingSymlinksInPath(), to: dest)
            }
            out[path] = dest.path
        }
        return out
    }

    /// A scene moved together with its folder finds its pictures there again.
    static func find(_ doc: inout SceneDocument, of scene: URL) {
        let fm = FileManager.default
        doc.mapFiles { path in
            guard !fm.fileExists(atPath: path) else { return path }
            let url = URL(fileURLWithPath: path), parent = url.deletingLastPathComponent().lastPathComponent
            guard parent.hasSuffix(" Images") else { return path }
            let moved = scene.deletingLastPathComponent().appendingPathComponent(parent).appendingPathComponent(url.lastPathComponent).path
            return fm.fileExists(atPath: moved) ? moved : path
        }
    }
}

/// What a save asks before it goes on.
enum SaveQuestion: Equatable {
    /// Another app (or `vitro`) wrote the file since it was opened or saved here.
    case changedOnDisk
    /// These pictures are gone: the layers would be saved without them.
    case missing([String])
}

enum SaveAnswer { case saveAnyway, revert, cancel }

extension Store {
    /// The hash of what the file at `url` says (an icon's icon.json, a scene's .json).
    static func contentStamp(of url: URL) -> String? {
        let file = url.pathExtension.lowercased() == "icon" ? url.appendingPathComponent("icon.json") : url
        return (try? Data(contentsOf: file)).map(LinkedFiles.stamp)
    }

    func ask(_ question: SaveQuestion) -> SaveAnswer {
        if let answer = answerSaving { return answer(question) }
        guard asksAboutChanges else { return .saveAnyway }
        switch saveAlert(question).runModal() {
        case .alertFirstButtonReturn: return .saveAnyway
        case .alertThirdButtonReturn: return .revert
        default: return .cancel
        }
    }

    func saveAlert(_ question: SaveQuestion) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        let save = alert.addButton(withTitle: L("Save Anyway"))
        alert.addButton(withTitle: L("Cancel")).keyEquivalent = "\u{1b}"
        save.keyEquivalent = ""   // (Return must not be the way to lose something)
        switch question {
        case .changedOnDisk:
            alert.messageText = L("“%@” was changed by another app.", windowTitle)
            alert.informativeText = L("If you save, your version replaces those changes. If you revert, the file opens as it is now and your unsaved changes are lost.")
            alert.addButton(withTitle: L("Revert"))
        case .missing(let names):
            alert.messageText = names.count == 1 ? L("“%@” is missing.", names[0]) : L("%lld images are missing.", names.count)
            let list = names.count == 1 ? "" : names.prefix(8).joined(separator: ", ") + (names.count > 8 ? "…" : "") + "\n\n"
            alert.informativeText = list + (names.count == 1
                ? L("Vitro can’t find this image, so layers that use it will be saved without artwork.")
                : L("Vitro can’t find these images, so layers that use them will be saved without artwork."))
        }
        return alert
    }
}
