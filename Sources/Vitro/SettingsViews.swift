import AppKit
import SwiftUI

/// The Settings window's tabs. The window takes each tab's height, its bottom edge moving there from the last one's.
struct SettingsTabs: View {
    let store: Store
    @State private var height: CGFloat?

    var body: some View {
        TabView {
            GeneralSettingsView(store: store).modifier(SettingsPage(height: $height))
                .tabItem { Label("General", systemImage: "gearshape") }
            ImportsSettingsView().modifier(SettingsPage(height: $height))
                .tabItem { Label("Imports", systemImage: "tray.and.arrow.down") }
            AdvancedSettingsView(store: store).modifier(SettingsPage(height: $height))
                .tabItem { Label("Advanced", systemImage: "gearshape.2") }
        }
        .windowResizeAnchor(.top)
    }
}

/// A tab at its own height, in the window's (`height`), which follows it. SwiftUI alone changes the window's height at
/// once, and with the tab's selection animated the new tab slides in from the middle and the window first jumps the
/// wrong way.
private struct SettingsPage: ViewModifier {
    @Binding var height: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            // A grouped form is a scroll view: this one has nothing to scroll, but showed its scroller on the way.
            .scrollDisabled(true)
            .scrollIndicators(.never)
            .scrollEdgeEffectHidden(true, for: .all)
            .frame(width: 520)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { new in
                guard height != new else { return }
                withAnimation(height == nil || reduceMotion ? nil : .easeInOut(duration: 0.25)) { height = new }
            }
            .modifier(SettingsHeight(height: height))
    }
}

/// The window's height on its way: laid out anew at each step, so the tab stays at the top (an animated `frame` alone
/// moves the toolbar's background along), and in whole points: between two, the form's scroll view goes in and out from
/// under the toolbar, which flickers.
private struct SettingsHeight: ViewModifier, Animatable {
    var height: CGFloat?
    var animatableData: CGFloat {
        get { height ?? 0 }
        set { if height != nil { height = newValue } }
    }

    func body(content: Content) -> some View {
        content.transaction { $0.animation = nil }.frame(height: height?.rounded(.up), alignment: .top)
    }
}

/// Settings ▸ General: how the canvas and the exploded view show things (it never changes what is exported).
struct GeneralSettingsView: View {
    @ObservedObject var store: Store

    var body: some View {
        Form {
            Section {
                Toggle("Background moves with canvas", isOn: $store.backdropFollowsCanvas)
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
                Toggle(isOn: Binding(get: { store.explodesEveryLayer }, set: { store.setExplodesEveryLayer($0) })) {
                    Text("Show layers with opacity 0")
                    Text("Layers that only some appearances show then stay in place instead of sliding in and out.")
                }
                Toggle(isOn: Binding(get: { store.explodesHalfLight }, set: { store.setExplodesHalfLight($0) })) {
                    Text("Reduce resolution while turning the light")
                    Text("Highlights move more smoothly in icons with many layers, but look rough until the light stops.")
                }
            } header: {
                Text("Exploded View")
            }
        }
        .formStyle(.grouped)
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
