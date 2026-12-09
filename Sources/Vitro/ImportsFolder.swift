import AppKit
import SwiftUI

// Where imports live until they are saved: icons converted from apps, catalogs, graphic icons, Calendar and Clock (the
// untitled document's layers point at their files, so they stay while it is open) and unzipped .ipa files. By default a
// "Vitro Imports" folder in the temporary directory; Settings ▸ Imports can put it on another disk. Each launch writes into
// a folder of its own ("<pid>-<time>"); at launch, the folders of launches that have quit are removed (an earlier version's
// unnamed folders once they are a day old: a copy of it may still be running).

enum ImportsFolder {
    static let defaultsKey = "importsFolder"
    static var defaultRoot: URL { FileManager.default.temporaryDirectory.appendingPathComponent("Vitro Imports") }

    /// The folder chosen in Settings, or the default (also while the chosen folder's disk is not connected).
    static var root: URL {
        if let path = UserDefaults.standard.string(forKey: defaultsKey), !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path) { return url }
        }
        return defaultRoot
    }

    private static let sessionName: String = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return "\(getpid())-\(f.string(from: Date()))"
    }()

    /// This launch's folder in the current root.
    static var session: URL { root.appendingPathComponent(sessionName) }

    /// Removes what earlier launches left behind, in the current root and the default one.
    static func cleanUp() {
        let fm = FileManager.default
        for base in Set([root.standardizedFileURL, defaultRoot.standardizedFileURL]) {
            for item in (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
                let name = item.lastPathComponent
                if name == sessionName || name == "SVG" { continue }
                if let pid = Int32(name.split(separator: "-").first ?? ""), name.contains("-"), UUID(uuidString: name) == nil {
                    if kill(pid, 0) == 0 || errno == EPERM { continue }   // that launch is still running
                } else {
                    // An earlier version's folder (a UUID, "Clock app icon"): only once it has been left alone a day.
                    let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    if Date().timeIntervalSince(modified) < 24 * 3600 { continue }
                }
                try? fm.removeItem(at: item)
            }
        }
    }

    /// Bytes used under the current root.
    static func size() -> Int64 {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e {
            total += Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return total
    }
}

/// Settings ▸ Imports: where imported icons are kept until saved.
struct ImportsSettingsView: View {
    @AppStorage(ImportsFolder.defaultsKey) private var path = ""
    @State private var size: Int64?

    var body: some View {
        Form {
            LabeledContent("Imports folder") {
                VStack(alignment: .leading, spacing: 6) {
                    PathControl(url: ImportsFolder.root)
                    HStack {
                        Button("Choose…") { choose() }
                        Button("Use Default") { path = "" }.disabled(path.isEmpty)
                        Button("Show in Finder") {
                            try? FileManager.default.createDirectory(at: ImportsFolder.root, withIntermediateDirectories: true)
                            NSWorkspace.shared.activateFileViewerSelecting([ImportsFolder.root])
                        }
                    }
                }
            }
            Text("Unsaved imported icons are removed the next time Vitro opens.")
                .font(.caption).foregroundStyle(.secondary)
            if let size {
                LabeledContent("In use", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)   // the Settings window takes each tab's height
        .task(id: path) {
            let s = await Task.detached { ImportsFolder.size() }.value
            size = s
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use This Folder"
        panel.message = "Vitro keeps a “Vitro Imports” folder inside the folder you choose."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        path = url.appendingPathComponent("Vitro Imports").path
    }
}
