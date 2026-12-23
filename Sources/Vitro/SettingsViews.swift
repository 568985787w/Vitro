import AppKit
import SwiftUI

/// Settings ▸ General: how the canvas and the exploded view show things (it never changes what is exported).
struct GeneralSettingsView: View {
    @ObservedObject var store: Store

    var body: some View {
        Form {
            Section {
                Picker("Preview resolution", selection: Binding(get: { store.previewResolution }, set: { store.setPreviewResolution($0) })) {
                    ForEach(PreviewResolution.choices, id: \.1) { Text($0.0).tag($0.1) }
                }
                Toggle("Reduce resolution while dragging", isOn: Binding(get: { store.reduceWhileDragging }, set: { store.setReduceWhileDragging($0) }))
            } header: {
                Text("Canvas")
            } footer: {
                Text("Exports always render at full size.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Show layers with opacity 0", isOn: Binding(get: { store.explodesEveryLayer }, set: { store.setExplodesEveryLayer($0) }))
            } header: {
                Text("Exploded View")
            } footer: {
                Text("Layers that only some appearances show then stay in place instead of sliding in and out.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Settings ▸ Advanced: for looking into the renderer.
struct AdvancedSettingsView: View {
    @ObservedObject var store: Store

    var body: some View {
        Form {
            Section {
                Toggle("Show performance overlay", isOn: Binding(get: { store.showStats }, set: { store.setPerformanceOverlay($0) }))
            }
            Section {
                LabeledContent("Renderer") { Text(RendererInfo.text).textSelection(.enabled) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A folder's path as Finder shows it (its icons and names, the middle shortened when long); clicking a part shows it
/// in Finder.
struct PathControl: NSViewRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSPathControl {
        let control = NSPathControl()
        control.pathStyle = .standard
        control.isEditable = false
        control.focusRingType = .none
        control.target = context.coordinator
        control.action = #selector(Coordinator.clicked(_:))
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        control.url = url
        return control
    }

    func updateNSView(_ control: NSPathControl, context: Context) {
        if control.url != url { control.url = url }
    }

    final class Coordinator: NSObject {
        @objc func clicked(_ sender: NSPathControl) {
            guard let url = sender.clickedPathItem?.url ?? sender.url else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}
