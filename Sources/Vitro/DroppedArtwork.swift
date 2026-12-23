import AppKit
import UniformTypeIdentifiers

// Pictures and folders dragged in from the Finder, as Icon Composer takes them (measured 2026-12-23 on a copy of it):
// - Each picture is a layer named after its file, on the canvas as in the sidebar. They are sorted by name as the Finder
//   does, the last one in front (1-back.svg, 2-front.svg, 10-top.svg).
// - Folders alone are groups of their names, a folder in a folder a group of its own in front of it. Dropped together
//   with loose pictures they are not: all the pictures are then layers in one group.
// - Anything else is passed over.

/// The pictures among dropped files, back to front.
struct DroppedArtwork {
    struct Folder {
        var name: String
        var files: [URL]
    }
    var files: [URL] = []
    var folders: [Folder] = []
    var isEmpty: Bool { files.isEmpty && folders.isEmpty }

    init(_ urls: [URL]) {
        for url in Self.sorted(urls) {
            if Self.isFolder(url) { folders += Self.folders(url) } else if Self.isPicture(url) { files.append(url) }
        }
        if !files.isEmpty {
            files = Self.sorted(files + folders.flatMap(\.files))
            folders = []
        }
    }

    /// The folder, if it has pictures, then those in it.
    private static func folders(_ url: URL) -> [Folder] {
        let inside = sorted((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .contentTypeKey],
                                                                          options: .skipsHiddenFiles)) ?? [])
        let own = Folder(name: url.lastPathComponent, files: inside.filter(isPicture))
        return (own.files.isEmpty ? [] : [own]) + inside.filter(isFolder).flatMap(folders)
    }

    private static func sorted(_ urls: [URL]) -> [URL] {
        urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func isFolder(_ url: URL) -> Bool {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return v?.isDirectory == true && v?.isPackage != true && !isIcon(url)
    }
    static func isPicture(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.conforms(to: .image) == true
    }
    static func isIcon(_ url: URL) -> Bool { url.pathExtension.lowercased() == "icon" }

    /// The files of a drag that Vitro takes: icons, pictures and folders.
    static func files(_ drag: NSDraggingInfo) -> [URL] {
        let urls = drag.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { isIcon($0) || isPicture($0) || isFolder($0) }
    }

    /// Where it goes, counted front first as the sidebar lists it: pictures into `group` (a new one when nil) before its
    /// `layer`th layer; folders, and that new group, before the `index`th group.
    struct Place: Equatable {
        var group: UUID?
        var layer = 0
        var index = 0
    }
}

extension SceneDocument {
    /// Where artwork dropped on the canvas goes: in front of the selected layer or into the selected group, else into the
    /// frontmost one; folders in front of that group. (Icon Composer puts it behind everything while the icon's own row
    /// is selected, as it is when an icon opens; Vitro in front, where it can be seen.)
    func dropPlace(_ selection: Selection?) -> DroppedArtwork.Place {
        var at: (group: Int, layer: Int)?
        switch selection {
        case .layer(let id)?: at = indices(ofLayer: id).map { ($0.group, groups[$0.group].layers.count - 1 - $0.layer) }
        case .group(let id)?: at = groupIndex(id).map { ($0, 0) }
        default: break
        }
        guard let (gi, li) = at ?? (groups.isEmpty ? nil : (groups.count - 1, 0)) else { return .init() }
        return .init(group: groups[gi].id, layer: li, index: groups.count - 1 - gi)
    }

    /// Adds the artwork. Returns what it made, front to back: layers, or groups for folders.
    mutating func add(_ art: DroppedArtwork, at place: DroppedArtwork.Place) -> [Selection] {
        func layers(_ files: [URL]) -> [LayerModel] {
            files.filter { Rasterizer.naturalSize(path: $0.path) != nil }   // (a file that can't be read)
                .map { imageLayer($0.path, name: $0.deletingPathExtension().lastPathComponent, icon: icon != nil) }
        }
        func position(_ index: Int, of count: Int) -> Int { count - max(0, min(index, count)) }   // front first → bottom to top
        let made = layers(art.files)
        if !made.isEmpty {
            if let gi = place.group.flatMap(groupIndex) {
                groups[gi].layers.insert(contentsOf: made, at: position(place.layer, of: groups[gi].layers.count))
            } else {
                groups.insert(GroupModel(name: "Group", layers: made), at: position(place.index, of: groups.count))
            }
            return made.reversed().map { .layer($0.id) }
        }
        let folders = art.folders.map { GroupModel(name: $0.name, layers: layers($0.files)) }.filter { !$0.layers.isEmpty }
        groups.insert(contentsOf: folders, at: position(place.index, of: groups.count))
        return folders.reversed().map { .group($0.id) }
    }
}

extension Store {
    /// Files dropped on the canvas, or at a place in the sidebar: an icon opens, artwork is added and selected. On a
    /// scene's canvas a picture is its background. False when there was nothing to take.
    func drop(_ files: [URL], at place: DroppedArtwork.Place? = nil) -> Bool {
        guard let first = files.first else { return false }
        if DroppedArtwork.isIcon(first) { open(first); return true }
        if place == nil, document.icon == nil, DroppedArtwork.isPicture(first) {
            guard Rasterizer.naturalSize(path: first.path) != nil else { return false }
            setBackgroundImage(path: first.path)
            return true
        }
        var doc = document
        let made = doc.add(DroppedArtwork(files), at: place ?? doc.dropPlace(selection))
        guard !made.isEmpty else { return false }
        commit(doc)
        for case .group(let id) in made { expanded.insert(id) }
        if case .layer(let id)? = made.first, let gi = doc.indices(ofLayer: id)?.group { expanded.insert(doc.groups[gi].id) }
        select(made, primary: made.first)
        return true
    }
}
