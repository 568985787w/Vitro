import Foundation

// A .icon is a folder, so writing one is many writes: a full disk, a missing picture or a crash part-way used to leave
// the icon on disk with some files of each version. Everything that writes a .icon goes through here: the new package is
// made whole in a temporary folder on the same disk and then takes the old one's place in one step. Until that step the
// old icon isn't touched, and pictures can still be read from it.

enum IconPackage {
    /// What becomes of an icon already at the destination.
    enum Existing {
        /// Saved in place: the new package starts as a copy of it, so files Vitro doesn't know stay.
        case update
        /// Another icon gives way: it goes to the Trash, once the new one is complete.
        case trash
    }

    /// Writes the .icon at `url`: `fill` gets the package to write into (`url`'s own content, `source`'s, or an empty
    /// folder). Nothing at `url` changes when `fill` throws.
    static func write(to url: URL, from source: URL? = nil, existing: Existing = .update, _ fill: (URL) throws -> Void) throws {
        let fm = FileManager.default
        let url = url.resolvingSymlinksInPath()   // (a link to an icon stays one)
        let parent = url.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let work = try workFolder(for: url)
        defer { try? fm.removeItem(at: work) }
        let staged = work.appendingPathComponent(url.lastPathComponent)
        let there = fm.fileExists(atPath: url.path)
        if let start = source ?? (there && existing == .update ? url : nil) {
            try fm.copyItem(at: start.resolvingSymlinksInPath(), to: staged)
        } else {
            try fm.createDirectory(at: staged, withIntermediateDirectories: true)
        }
        try fill(staged)
        if !there {
            try fm.moveItem(at: staged, to: url)
        } else if existing == .update {
            _ = try fm.replaceItemAt(url, withItemAt: staged)
        } else {
            var trashed: NSURL?
            try fm.trashItem(at: url, resultingItemURL: &trashed)
            do { try fm.moveItem(at: staged, to: url) } catch {
                if let trashed { try? fm.moveItem(at: trashed as URL, to: url) }
                throw error
            }
        }
    }

    /// A new folder on `url`'s disk, where a finished package can be moved from in one step.
    private static func workFolder(for url: URL) throws -> URL {
        let fm = FileManager.default
        if let dir = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url.deletingLastPathComponent(), create: true) { return dir }
        let dir = url.deletingLastPathComponent().appendingPathComponent(".vitro-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        return dir
    }

    static func writeJSON(_ root: [String: Any], into package: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: package.appendingPathComponent("icon.json"), options: .atomic)
    }

    /// How file names are compared: a Mac disk takes “Logo.svg” and “logo.svg” for one file, usually, and every disk
    /// an accented letter written in two ways (a Swift string compares those as equal already).
    static func fold(_ name: String) -> String { name.uppercased().lowercased() }
}

extension StringProtocol {
    /// The start of a name, at most `units` UTF-16 units of it as a file has it (an accent apart from its letter): a Mac
    /// disk takes 255 for a whole file name.
    func clipped(to units: Int) -> String {
        var s = String(prefix(units))
        while s.decomposedStringWithCanonicalMapping.utf16.count > units { s.removeLast() }
        return s
    }
}

/// Files a save needs that are gone: the icon would be saved without them.
struct MissingFiles: LocalizedError {
    var names: [String]
    var errorDescription: String? {
        names.count == 1 ? "\(names[0]) is missing." : "\(names.count) files are missing: " + names.joined(separator: ", ") + "."
    }
}

/// The names of the files in one save's Assets folder, each with what it holds.
struct AssetNames {
    private var taken: [String: (name: String, content: String)] = [:]   // by folded name

    /// `name`, or `name 2`, `name 3`… if something else in this save already took it. Layers showing the same file share it.
    /// A dot it starts with goes, and what it has over 240 characters: Xcode refuses an icon with such a file (250 is its
    /// most), and ImageIO writes a picture under a longer name first.
    mutating func claim(_ name: String, for content: String) -> String {
        let url = URL(fileURLWithPath: name)
        let base = url.deletingPathExtension().lastPathComponent.drop { $0 == "." }, ext = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
        var candidate = "", i = 1
        repeat {
            let end = (i == 1 ? "" : " \(i)") + ext
            candidate = (base.isEmpty ? "Image" : base).clipped(to: 240 - end.utf16.count) + end
            i += 1
        } while taken[IconPackage.fold(candidate)].map { $0.content != content } ?? false
        if let t = taken[IconPackage.fold(candidate)] { return t.name }
        taken[IconPackage.fold(candidate)] = (candidate, content)
        return candidate
    }

    var all: [(name: String, content: String)] { taken.values.sorted { $0.name < $1.name } }
}
