import AppKit
import GlassRenderer
import SwiftUI

@main
struct VitroApp: App {
    @StateObject private var store = Store()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // One window shares one Store: nothing to restore but that window, which the scene opens anyway. The saved
        // state still held every extra window ever opened (see AppDelegate's Open Documents) and brought them back
        // each launch; neither the scene's `restorationBehavior(.disabled)` nor the delegate's
        // shouldRestoreApplicationState stopped it.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
        CLI.runIfRequested()   // `vitro <command>`: runs and exits
        if SelfTest.runHeadlessIfRequested() { exit(0) }
        DispatchQueue.global(qos: .utility).async { ImportsFolder.cleanUp() }
    }

    var body: some Scene {
        // WindowGroup, not Window: built against the macOS 27 SDK, a `Window` scene was never opened at launch.
        WindowGroup("Vitro") {
            ContentView(store: store)
                .frame(minWidth: 1284, minHeight: 704)   // Icon Composer's minimum content size
                .task {
                    AppDelegate.store = store
                    if let url = AppDelegate.pending { AppDelegate.pending = nil; store.open(url) }
                    SelfTest.runIfRequested(store)
                    if LaunchEnvironment.values["VITRO_MULTICHECK"] != nil { await MultiCheck.run(store) }
                }
        }
        .defaultSize(width: 1620, height: 960)            // Icon Composer's ideal size
        .commands { AppCommands(store: store, state: store.commandState) }
        // File ▸ Import Icon…: opened from there only (after its reminder), so not listed in the Window menu, and not
        // brought back at launch.
        Window("Icon Browser", id: IconBrowser.windowID) {
            IconBrowserView(store: store)
        }
        .defaultSize(width: 1180, height: 760)
        .restorationBehavior(.disabled)
        .commandsRemoved()
        // File ▸ Export To ▸ Icon Set… (ExportWindow.swift): a large preview of the export with its settings beside it.
        Window("Export Icon Set", id: ExportWindow.windowID) {
            ExportWindowView(store: store)
        }
        .defaultSize(width: 1180, height: 800)
        .restorationBehavior(.disabled)
        .commandsRemoved()
        // App-wide preferences (the inspector holds the document's): as in Apple's apps, a tab per topic.
        Settings {
            TabView {
                GeneralSettingsView(store: store).tabItem { Label("General", systemImage: "gearshape") }
                ImportsSettingsView().tabItem { Label("Imports", systemImage: "tray.and.arrow.down") }
                AdvancedSettingsView(store: store).tabItem { Label("Advanced", systemImage: "gearshape.2") }
            }
        }
    }
}

struct AppCommands: Commands {
    let store: Store   // actions only
    @ObservedObject var state: Snapshot<CommandState>

    var body: some Commands {
        let s = state.value
        // File, Edit and View in Icon Composer's order, separators and shortcuts (measured on its menus, 2026-11-28),
        // with Vitro's own items in their places: Import Icon after Open Recent and more exports under Export To. Adding
        // groups and layers has a menu of its own, Insert.
        CommandGroup(replacing: .appInfo) {
            Button("About Vitro") { AboutVitro.show() }
        }
        CommandGroup(replacing: .help) {
            Button("Vitro Help") { NSWorkspace.shared.open(AboutVitro.readme) }
        }
        CommandGroup(replacing: .newItem) {   // also removes "New Window": one window shares one Store
            Button("New Icon") { store.newIcon() }.keyboardShortcut("n")
            Button("New Scene") { store.newScene() }.keyboardShortcut("n", modifiers: [.command, .option])
            Button("Open…") { store.open() }.keyboardShortcut("o")
            Menu("Open Recent") {
                ForEach(NSDocumentController.shared.recentDocumentURLs, id: \.self) { url in
                    Button(url.lastPathComponent) { store.open(url) }
                }
                Divider()
                Button("Clear Menu") { NSDocumentController.shared.clearRecentDocuments(nil) }
            }
            // Every import (apps, the system's icons, Calendar and Clock, the Simulator, icon files) in the icon browser.
            Button("Import Icon…") { IconBrowser.open(store) }.keyboardShortcut("i", modifiers: [.command, .shift])
            // Close and Save in this group: as a group of their own, an empty one of the system's came between (two lines).
            Divider()
            Button("Close") { NSApp.keyWindow.map { EditorWindow.close($0) } }.keyboardShortcut("w")
            Button("Close All") { NSApp.windows.filter(\.isVisible).forEach { EditorWindow.close($0) } }.keyboardShortcut("w", modifiers: [.command, .option])
            Button("Save") { store.save() }.keyboardShortcut("s")
            Button("Save As…") { store.saveAs() }.keyboardShortcut("s", modifiers: [.command, .option, .shift])
            Toggle("Save Vitro Effects into Icon", isOn: Binding(get: { s.bakeEffects }, set: { store.setBakeEffects($0) }))
                .disabled(!s.isIcon)
        }
        CommandGroup(replacing: .saveItem) {}
        CommandGroup(replacing: .importExport) {
            // Icon Composer's Export… (the icon as images); Vitro's other exports one level down.
            Button("Export…") { store.exportPNG() }.keyboardShortcut("e", modifiers: [.command, .shift])
            Menu("Export To") {
                Button("Video…") { store.exportVideo() }.disabled(!s.sceneVideo)
                Button("Icon Set…") { ExportWindow.open(store) }.keyboardShortcut("e", modifiers: [.command, .option, .shift]).disabled(!s.isIcon)
                Button("SVG Layers for Icon Composer…") { store.exportForIconComposer() }
            }
        }
        CommandGroup(replacing: .printItem) {}
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { store.undo() }.keyboardShortcut("z").disabled(!s.canUndo)
            Button("Redo") { store.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!s.canRedo)
        }
        // Vitro's own Cut, Copy, Paste, Delete and Select All (Clipboard.swift): the field's while a text field is edited.
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { Store.editingText ? Store.sendToText(#selector(NSText.cut(_:))) : store.cutSelection() }.keyboardShortcut("x")
            Button("Copy") { Store.editingText ? Store.sendToText(#selector(NSText.copy(_:))) : store.copySelection() }.keyboardShortcut("c")
            Button("Paste") { Store.editingText ? Store.sendToText(#selector(NSText.paste(_:))) : store.pasteItem() }.keyboardShortcut("v")
            Button("Delete") {
                if Store.editingText { Store.sendToText(#selector(NSText.deleteToBeginningOfLine(_:))) } else if store.canDelete { store.deleteSelection() }
            }
            .keyboardShortcut(.delete)
            Button("Select All") { if Store.editingText { Store.sendToText(#selector(NSText.selectAll(_:))) } }.keyboardShortcut("a")
            Divider()
            Button("Duplicate") { store.duplicateSelection() }.keyboardShortcut("d").disabled(!s.canDelete)
            Divider()
            Button("Copy Style") { store.copyStyle() }.keyboardShortcut("c", modifiers: [.command, .option]).disabled(!s.canCopyStyle)
            Button("Paste Style") { store.pasteStyle() }.keyboardShortcut("v", modifiers: [.command, .option]).disabled(!s.canPasteStyle)
            Divider()
            Button("Select Parent") {
                if Store.editingText { Store.sendToText(#selector(NSText.moveToBeginningOfDocument(_:))) } else { store.selectParent() }
            }
            .keyboardShortcut(.upArrow)
            .disabled(!s.canSelectParent)
            Divider()
            Button("Copy Icon as Image") { store.copyIconAsImage() }.keyboardShortcut("c", modifiers: [.command, .shift])
        }
        CommandGroup(after: .toolbar) {
            Button("Zoom In") { store.zoomIn() }.keyboardShortcut("=")
            Button("Zoom Out") { store.zoomOut() }.keyboardShortcut("-")
            Button("Zoom to Fit") { store.zoomToFit() }.keyboardShortcut("0", modifiers: [.command, .shift])   // (⌘0 is Hide Sidebar)
            Divider()
            // The canvas movie's (or, without one, the backdrop's). Their keys have no modifier, so the canvas's key monitor
            // takes them first (`Store.handleVideoKey`) and hands the ones it leaves (typing in a text field, a focused
            // button, another window) straight to their window, past these items, which would otherwise take them.
            Menu("Playback") {
                Button(s.videoPlaying ? "Pause" : "Play") { store.playback.toggle() }.keyboardShortcut(.space, modifiers: [])
                Divider()
                Button("Previous Frame") { store.playback.step(by: -1) }.keyboardShortcut(",", modifiers: [])
                Button("Next Frame") { store.playback.step(by: 1) }.keyboardShortcut(".", modifiers: [])
                Divider()
                Button("Go to Beginning") { store.playback.jump(toEnd: false) }.keyboardShortcut(.home, modifiers: [])
                Button("Go to End") { store.playback.jump(toEnd: true) }.keyboardShortcut(.end, modifiers: [])
            }
            .disabled(!s.hasVideo)
            Divider()
            Menu("Effects") {   // Icon Composer's View ▸ Effects (a preview: not an edit)
                Toggle("Design Generation 27", isOn: Binding(get: { s.generation == 27 }, set: { if $0 { store.document.generation = 27 } }))
                Toggle("Design Generation 26", isOn: Binding(get: { s.generation == 26 }, set: { if $0 { store.document.generation = 26 } }))
                Toggle("Effects Disabled", isOn: Binding(get: { s.generation == 0 }, set: { store.document.generation = $0 ? 0 : 27 }))
                    .keyboardShortcut("e", modifiers: [.command, .option])
            }
            Divider()
            Toggle("Show Grid", isOn: Binding(get: { s.showGrid }, set: { store.showGrid = $0 }))
                .keyboardShortcut("g", modifiers: [.command, .option])
            Menu("Glass Maps") {   // vitro maps over the canvas
                ForEach(GlassMapsView.allCases, id: \.self) { v in
                    if v == .height || v == .refraction { Divider() }   // Off · the maps · the measured bend
                    Toggle(v.title, isOn: Binding(get: { s.glassMaps == v }, set: { if $0 { store.glassMaps = v } }))
                }
            }
            .disabled(!s.isIcon)
            Toggle("Background Moves with Canvas", isOn: Binding(get: { s.backdropFollows }, set: { store.backdropFollowsCanvas = $0 }))
            Button(s.showStats ? "Hide Performance Overlay" : "Show Performance Overlay") { store.setPerformanceOverlay(!store.showStats) }
            Button(s.exploded ? "Hide Exploded View" : "Show Exploded View") { store.toggleExploded() }
                .keyboardShortcut("e", modifiers: [.command, .control])   // (⌥⌘E is Effects Disabled)
            Button(s.previewGrid ? "Hide Preview" : "Show Preview") { store.togglePreviewGrid() }
                .keyboardShortcut("p", modifiers: [.command, .option])
            Toggle("Right to Left", isOn: Binding(get: { s.rightToLeft }, set: { store.document.rightToLeft = $0 ? true : nil }))
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(!s.canPreviewRightToLeft)
            Divider()
            Button(s.sidebarVisible ? "Hide Sidebar" : "Show Sidebar") {
                store.columnVisibility = store.columnVisibility == .detailOnly ? .all : .detailOnly
            }
            .keyboardShortcut("0")
            Divider()
            Menu("Inspectors") {
                Button("Style") { store.inspectorPane = .style; store.inspectorVisible = true }.keyboardShortcut("1", modifiers: [.command, .option])
                Button("Document") { store.inspectorPane = .render; store.inspectorVisible = true }.keyboardShortcut("2", modifiers: [.command, .option])
                Button("Arrange") { store.inspectorPane = .arrange; store.inspectorVisible = true }.keyboardShortcut("3", modifiers: [.command, .option])
                Divider()
                Button(s.inspectorVisible ? "Hide Inspector" : "Show Inspector") { store.inspectorVisible.toggle() }
                    .keyboardShortcut("0", modifiers: [.command, .option])
            }
            Divider()
        }
        // What can be added to the icon, with Icon Composer's shortcuts for a group and an image.
        CommandMenu("Insert") {
            Button("Group") { store.addGroup() }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Image…") { store.addImage() }.keyboardShortcut("i", modifiers: [.command, .option])
            Button("Linked Image…") { store.addLinkedImage() }   // follows its file (LinkedFiles.swift)
            Divider()
            Button("Shape") { store.addShape() }.keyboardShortcut("1", modifiers: [.command, .control])
            // Vitro's own shapes besides the rounded rectangle (Shapes.swift).
            Menu("More Shapes") {
                ForEach(ShapeSpec.Kind.allCases.filter { $0 != .rectangle }) { k in Button(k.title) { store.addShape(k) } }
            }
            Button("Text") { store.addText() }.keyboardShortcut("2", modifiers: [.command, .control])
            Button("Concentric Ring") { store.addConcentricRing() }
            Button("Blueprint Grid") { store.addBlueprintGrid() }
            Menu("Edge Highlight") {
                Button("Around Selection") { store.addEdgeHighlight(each: false) }
                Button("For Each Layer") { store.addEdgeHighlight(each: true) }
            }
        }
        // Icon Composer's Arrange menu, with its shortcuts (Show Grid is in View: it changes what is shown).
        CommandMenu("Arrange") {
            Toggle("Snap to Guides", isOn: Binding(get: { s.snapToGuides }, set: { store.snapToGuides = $0 }))
            Divider()
            Button("Bring Forward") { store.arrange(.forward) }.keyboardShortcut("f", modifiers: [.command, .shift]).disabled(!s.canDelete)
            Button("Bring to Front") { store.arrange(.front) }.keyboardShortcut("f", modifiers: [.command, .shift, .option]).disabled(!s.canDelete)
            Button("Send Backward") { store.arrange(.backward) }.keyboardShortcut("b", modifiers: [.command, .shift]).disabled(!s.canDelete)
            Button("Send to Back") { store.arrange(.back) }.keyboardShortcut("b", modifiers: [.command, .shift, .option]).disabled(!s.canDelete)
            Divider()
            ForEach(AlignEdge.allCases, id: \.self) { e in
                Button(e.title) { store.align(e) }.disabled(!s.canAlign)
                if e == .right { Divider() }
            }
            Divider()
            ForEach(Distribution.allCases, id: \.self) { d in
                Button(d.title) { store.distribute(d) }.disabled(!s.canDistribute)
            }
            Divider()
            // Vitro's own: Icon Composer has no rotation; a rotated layer is saved as its artwork rotated (Rotation.swift).
            // Vitro's own: a box with handles on the canvas to move, scale and turn the selection (FreeTransform.swift).
            Button(s.transforming ? "Apply Transform" : "Free Transform") { store.toggleFreeTransform() }
                .keyboardShortcut("t").disabled(!s.canTransform && !s.transforming)
            Button("Rotate Left") { store.rotate(by: -90) }.disabled(!s.canRotate)
            Button("Rotate Right") { store.rotate(by: 90) }.disabled(!s.canRotate)
            Button("Flip Horizontal") { store.flip(horizontal: true) }.disabled(!s.canRotate)
            Button("Flip Vertical") { store.flip(horizontal: false) }.disabled(!s.canRotate)
            // Vitro's own: an SVG image layer as one layer per element, shape or color (SVGSplit.swift).
            Menu("Split into Layers") {
                ForEach(SVGSplit.Mode.allCases, id: \.self) { m in Button(m.title) { store.splitLayer(by: m) } }
            }.disabled(!s.canSplit)
            Button("Merge Layers") { store.mergeSelectedLayers() }.disabled(!s.canMerge)   // SVGMerge.swift
            // Vitro's own: the selected layers' outlines united, subtracted, intersected, excluded or divided (PathOps.swift).
            Menu("Combine Shapes") {
                ForEach(PathOperation.allCases) { op in
                    if op == .divide { Divider() }
                    Button(op.title) { store.combineSelectedLayers(op) }
                }
            }.disabled(!s.canCombine)
            // Vitro's own: text layers as vector layers of their outlines (TextLayout.swift).
            Button("Convert Text to Shape") { store.convertTextToShape() }.disabled(!s.canConvertText)
            Divider()
            // Vitro's own: the selection scaled to one of the grid's squares or circles and centred on the grid.
            // Shift keeps its centre where it is. In the canvas, Option-click a square or circle of the grid.
            Menu("Fit to Grid") {
                ForEach(GridTarget.allCases) { t in
                    Button(t.title) { store.fitToGrid(t, keepCentre: NSEvent.modifierFlags.contains(.shift)) }
                    if t == .square256 { Divider() }
                }
                Divider()
                CircleFitPicker()
                RingEdgePicker()
            }
            .disabled(!s.canFitToGrid)
            Divider()
            // `vitro fit-groups`: neighbouring groups merged until four are shown, as Icon Composer and Xcode take.
            Button("Fit to Four Groups") { store.fitToFourGroups() }.disabled(!s.canFitToFourGroups)
        }
    }
}

struct ContentView: View {
    @ObservedObject var store: Store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // The inspector wraps the whole split view (as in Icon Composer), so it gets its own toolbar section and
        // the canvas's toolbar items end at the inspector's edge.
        NavigationSplitView(columnVisibility: $store.columnVisibility) {
            Sidebar(store: store)
                .navigationSplitViewColumnWidth(min: 250, ideal: 330, max: 480)
        } detail: {
            detail
                .toolbar { CanvasToolbar(store: store, state: store.toolbarState) }
        }
        .inspector(isPresented: $store.inspectorVisible) {
            Inspector(store: store)
                .inspectorColumnWidth(min: 330, ideal: 330, max: 500)
                .toolbar { InspectorButtons(store: store) }
        }
        .navigationTitle(store.windowTitle)
        .navigationSubtitle(store.isEdited ? "Edited" : "")
        // The file as the window's document: its icon by the title, and the title's menu (rename, move, …), as a
        // document window's (Icon Composer's is one). Set from an empty background view: on the split view itself,
        // `NavigationDocument`'s if/else gave the whole window new identity whenever a file was opened into an
        // untitled window (or the reverse), and SwiftUI then swapped in a new toolbar: the title and the sidebar's
        // contents slid under the toolbar, its items went to the left, and once AppKit threw while swapping (12-09).
        .background { Color.clear.modifier(NavigationDocument(url: store.fileURL)) }
        .onChange(of: store.browserRequest) { openWindow(id: IconBrowser.windowID) }
        // The editor's window closing takes the icon browser with it (it imports into this window; Vitro keeps running
        // with no window, as before, and the browser stayed on its own).
        .onDisappear { IconBrowser.window?.close() }
        .background(EditorWindow.Reader(store: store))
        .onChange(of: store.exportRequest) { openWindow(id: ExportWindow.windowID) }
    }

    /// The canvas fills the window under the toolbar and both glass sidebars; the safe area marks the part
    /// between them, where the canvas fits and the overlays sit.
    @ViewBuilder private var detail: some View {
        if let problem = store.problem {
            ContentUnavailableView("Renderer Unavailable", systemImage: "exclamationmark.triangle", description: Text(problem))
        } else {
            // The detail's root ignores the safe area, so the split view lays it out under both sidebars; the
            // overlay still respects the safe area and lands in the visible corner.
            ZStack {
                CanvasView(store: store)
                if store.exploded {
                    ExplodedView(store: store)
                        .transition(.opacity.animation(.easeOut(duration: 0.15)))
                }
                PreviewGridView(store: store, visibility: store.previewVisibility, toolbar: store.toolbarState)
            }
                .ignoresSafeArea()
                .overlay(alignment: .bottom) {
                    if store.exploded {
                        ExplodeControls(camera: store.explodeCamera)
                            .padding(.bottom, 16)
                    }
                }
                .overlay(alignment: .top) {   // at the top: the platform and appearance switchers keep the bottom corners
                    // Comes out of a blur, growing a little, and goes back into it. (Not a GlassEffectContainer's
                    // materialize: with the bar's segmented controls in it, AppKit's constraint passes came round again
                    // and again until the window gave up: about one entry in two crashed, or the bar never showed.)
                    PreviewVisibility(state: store.previewBar) { visible in
                        if visible {
                            PreviewControls(store: store, settings: store.previewSettings, state: store.toolbarState)
                                .transition(.blurReplace.combined(with: .scale(0.94, anchor: .top)))
                                .padding(.top, 10)
                        }
                    }
                }
                .overlay(alignment: .bottom) {   // the canvas's movie (between the platform and appearance switchers)
                    PreviewVisibility(state: store.previewVisibility) { visible in
                        if !visible && !store.exploded {
                            CanvasVideoBar(video: store.video, backdrop: store.backdropVideo)
                                .padding(.bottom, 16)
                        }
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    AppearanceSwitcher(store: store, state: store.toolbarState)
                        .padding(.trailing, 24)   // Icon Composer's: the Default icon at 870 pt in a 1360 pt window
                        .padding(.bottom, 16)
                }
                .overlay(alignment: .bottomLeading) {
                    PlatformSwitcher(store: store, state: store.toolbarState)
                        .padding(.leading, 24)   // Icon Composer's: the iOS icon 32 pt in from the canvas's edge
                        .padding(.bottom, 16)
                }
        }
    }
}

/// Subscribe only the affected control or overlay to its presentation state.
private struct PreviewVisibility<Content: View>: View {
    @ObservedObject var state: Snapshot<Bool>
    @ViewBuilder let content: (Bool) -> Content

    var body: some View { content(state.value) }
}

/// Middle-area toolbar in Icon Composer's order: Effects, (this tool's light wheel), background, preview
/// zoom. (The preview resolution is in the Render inspector's Preview section.)
struct CanvasToolbar: ToolbarContent {
    @ObservedObject var store: Store                 // editor settings (zoom, backdrop, …); rare changes
    @ObservedObject var state: Snapshot<ToolbarState> // document-derived; publishes only on real change

    var body: some ToolbarContent {
        let s = state.value
        ToolbarItem {
            Picker("Effects", selection: Binding(get: { s.generation }, set: { store.document.generation = $0 })) {
                // Labels, not bare images: the bar shows the symbols, the overflow menu and VoiceOver the titles.
                // (Segments read their symbol's name to VoiceOver unless labelled again.)
                Label("Off", systemImage: "slash.circle").accessibilityLabel("Effects Off").tag(0)
                Label("Generation 26", systemImage: "26.circle").accessibilityLabel("Design Generation 26").tag(26)
                Label("Generation 27", systemImage: "27.circle").accessibilityLabel("Design Generation 27").tag(27)
            }
            .pickerStyle(.segmented)
            .help("Effects")
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            // Its own snapshot: turning the wheel must not re-lay-out the whole toolbar.
            ToolbarTitle("Light Angle") { LightDial(state: store.lightAngleState) { store.document.lightAngle = $0 } }
                .help("Double-click to reset to Auto")
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            ToolbarTitle("Background") { BackdropControl(store: store) }
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            ToolbarTitle("Grid") { GridControl(store: store, state: s) }
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            Toggle(isOn: Binding(get: { store.exploded }, set: { _ in store.toggleExploded() })) {
                Label("Exploded View", systemImage: "square.3.layers.3d")
            }
            .toggleStyle(.button)
            .help("Show layers in 3D")
        }
        ToolbarItem {
            PreviewVisibility(state: store.previewVisibility) { visible in
                Toggle(isOn: Binding(get: { visible }, set: { _ in store.togglePreviewGrid() })) {
                    Label("Preview", systemImage: "square.grid.3x3.square")
                }
                .toggleStyle(.button)
                .disabled(!store.isIcon)
                .help("Show all appearances at actual size")
            }
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            ToolbarTitle("Zoom") {
                Menu {
                    ZoomMenuItems(store: store, canvas: store.zoomState, preview: store.previewSettings.zoomReadout)
                } label: {
                    // The preview's zoom while it is up (the preview had a zoom menu of its own, the canvas's hidden under it
                    // still zoomed by this one).
                    PreviewVisibility(state: store.previewVisibility) { visible in
                        if visible { PreviewZoomLabel(readout: store.previewSettings.zoomReadout) } else { ZoomLabel(state: store.zoomState) }
                    }
                }
                .menuIndicator(.hidden)
                .help("Change zoom level")
            }
        }
    }
}

/// The zoom menu's items: Zoom to Fit ticked while the canvas (or the preview, while it is up) is at Fit, which the
/// label shows only as its percentage.
struct ZoomMenuItems: View {
    let store: Store
    @ObservedObject var canvas: Snapshot<ZoomReading>
    @ObservedObject var preview: PreviewZoomReadout

    var body: some View {
        Toggle("Zoom to Fit", isOn: Binding(get: { store.previewGrid ? preview.fitted : canvas.value.fitted }, set: { _ in store.zoomToFit() }))
        Divider()
        ForEach([0.25, 0.5, 1, 2, 4, 8], id: \.self) { z in
            Button("\(Int(z * 100))%") { store.zoom(to: z) }
        }
    }
}

/// The zoom menu's label while the preview is up: its camera's zoom, at Fit too.
struct PreviewZoomLabel: View {
    @ObservedObject var readout: PreviewZoomReadout

    var body: some View {
        HStack(spacing: 4) {
            Text("\(readout.percent)%").monospacedDigit()
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
        }
    }
}

/// The zoom menu's label, at Fit too (the menu ticks Zoom to Fit). Its own snapshot, so zooming redraws only this
/// text, not the toolbar.
struct ZoomLabel: View {
    @ObservedObject var state: Snapshot<ZoomReading>

    var body: some View {
        HStack(spacing: 4) {
            Text("\(state.value.percent)%").monospacedDigit()
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
        }
    }
}

/// Icon Composer's grid control: a switch for the icon grid and a menu for its colour, in one capsule.
struct GridControl: View {
    let store: Store
    let state: ToolbarState

    var body: some View {
        HStack(spacing: 0) {
            Button { store.showGrid.toggle() } label: {
                GridSymbol()
                    .foregroundStyle(state.showGrid ? Color.accentColor : Color.primary)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(.primary.opacity(state.showGrid ? 0.48 : 0)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 4)
            .accessibilityLabel("Grid")
            .accessibilityValue(state.showGrid ? "Grid visible" : "Grid hidden")
            .help("Show or hide the grid")
            Menu {
                Picker("Grid", selection: Binding(get: { state.gridStyle }, set: { store.gridStyle = $0 })) {
                    ForEach(GridStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                // (A menu reads its label's image to VoiceOver: the chevron was "Go Down".)
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).accessibilityLabel("Grid Color")
            }
            .menuIndicator(.hidden)
            .frame(width: 36, height: 36)
            .accessibilityLabel("Grid Color")
            .help("Grid color")
        }
    }
}

/// Icon Composer's own grid symbol when Xcode is installed; an SF Symbol otherwise. The symbol image carries uneven
/// padding, and as a font glyph it was 27 px wide, so centring it in the 28 pt circle left it half a pixel right and
/// down. It is drawn once, cropped to the ink, and shown at 14 pt: 7 pt each side, whole pixels at 1x and 2x.
struct GridSymbol: View {
    private static let image: CGImage? = {
        let custom = InspectorIcon.kit.flatMap { NSImage(symbolName: "icon.grid", bundle: $0, variableValue: 0) }
        guard let symbol = (custom ?? NSImage(systemSymbolName: "squareshape.split.3x3", accessibilityDescription: nil))?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 96, weight: .regular)) else { return nil }
        let w = Int(symbol.size.width.rounded(.up)), h = Int(symbol.size.height.rounded(.up))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: Rasterizer.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        symbol.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self), let full = ctx.makeImage() else { return nil }
        var x0 = w, x1 = -1, y0 = h, y1 = -1   // ink bounds; memory row 0 is the top
        for y in 0..<h { for x in 0..<w where data[(y * w + x) * 4 + 3] > 8 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        guard x1 >= x0, y1 >= y0 else { return full }
        let side = max(x1 - x0, y1 - y0) + 1   // a square around the ink's centre
        let cx = (x0 + x1 + 1) / 2, cy = (y0 + y1 + 1) / 2
        return full.cropping(to: CGRect(x: cx - side / 2, y: cy - side / 2, width: side, height: side))
    }()

    var body: some View {
        if let image = Self.image {
            Image(decorative: image, scale: 1).renderingMode(.template).resizable().interpolation(.high).frame(width: 14, height: 14)
        }
    }
}

/// Icon Composer's background control: a solid-colour swatch and a picture swatch in one toolbar capsule, their outer
/// ends round and concentric with the capsule's, their inner corners small. Clicking the other swatch switches to it;
/// clicking the selected one opens its choices, and hovering it shows a round chevron saying so (measured in Icon
/// Composer 2026-11-29: a 78 × 36 capsule, 30 × 22.5 swatches, a 2.5 pt ring with a 1 pt white line inside it).
struct BackdropControl: View {
    @ObservedObject var store: Store
    @State private var picking = false
    @State private var hovered: BackdropKind?

    private static let size = CGSize(width: 30, height: 22.5)
    private static let inset = (36 - size.height) / 2           // from the capsule's edge
    private static let outer = 18 - inset                         // concentric with the capsule's round end
    private static let inner = 4.0

    var body: some View {
        HStack(spacing: 3.5) {
            swatch(.solid, label: "Solid Color") {
                Rectangle().fill(store.backdropColor.color)
            } open: {
                if store.backdropKind == .solid { picking = true } else { store.backdropKind = .solid }
            }
            .popover(isPresented: $picking, arrowEdge: .bottom) { BackdropColors(store: store) }
            swatch(.picture, label: "Image") {
                if let url = store.backdropURL ?? ICBackgrounds.urls.first,
                   let thumb = BackdropPicture.thumbnail(url, zoom: ICBackgrounds.contains(url) ? 2 : 1) {
                    Image(decorative: thumb, scale: 1).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Rectangle().fill(.quaternary).overlay(Image(systemName: "photo").font(.system(size: 10)).foregroundStyle(.secondary))
                }
            } open: {
                if store.backdropKind == .picture { store.choosingBackdropPicture = true; return }
                if store.backdropURL == nil, let first = ICBackgrounds.urls.first { store.backdropURL = first }
                if store.backdropURL == nil { store.choosingBackdropPicture = true } else { store.backdropKind = .picture }
            }
            .popover(isPresented: $store.choosingBackdropPicture, arrowEdge: .bottom) { BackdropPictures(store: store, video: store.backdropVideo) }
        }
        .padding(.horizontal, Self.inset)
        .frame(height: 36)
    }

    /// The swatch's shape: round on its outer end (the solid swatch's left, the picture's right), `grow` points larger.
    private static func shape(_ kind: BackdropKind, grow: CGFloat = 0) -> UnevenRoundedRectangle {
        let o = outer + grow, i = inner + grow
        return kind == .solid
            ? UnevenRoundedRectangle(topLeadingRadius: o, bottomLeadingRadius: o, bottomTrailingRadius: i, topTrailingRadius: i)
            : UnevenRoundedRectangle(topLeadingRadius: i, bottomLeadingRadius: i, bottomTrailingRadius: o, topTrailingRadius: o)
    }

    private func swatch<S: View>(_ kind: BackdropKind, label: String, @ViewBuilder _ content: () -> S, open: @escaping () -> Void) -> some View {
        let selected = store.backdropKind == kind
        return Button(action: open) {
            content()
                .frame(width: Self.size.width, height: Self.size.height)
                .clipShape(Self.shape(kind))
                .overlay(Self.shape(kind).strokeBorder(.white, lineWidth: 1).opacity(selected ? 1 : 0))
                .overlay(Self.shape(kind, grow: 2.5).strokeBorder(Color.accentColor, lineWidth: 2.5).padding(-2.5).opacity(selected ? 1 : 0))
                .overlay {
                    if selected && hovered == kind {
                        Circle().fill(Color(white: 0.56).opacity(0.92)).frame(width: 13, height: 13)
                            .overlay(Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).foregroundStyle(.white))
                    }
                }
                .contentShape(Self.shape(kind))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? kind : (hovered == kind ? nil : hovered) }
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("Choose background")
    }
}

/// The picture backdrop's choices, as Icon Composer's: its own backgrounds and the pictures added here, then macOS's
/// wallpapers, and Add Background… for any image file. Vitro's own: a movie added here plays as the backdrop (a play
/// mark on its tile); while one is chosen, a Play/Pause button under the pictures (the canvas's play bar works it too
/// when the scene has no movie of its own).
struct BackdropPictures: View {
    @ObservedObject var store: Store
    @ObservedObject var video: BackgroundVideo   // the backdrop's
    @State private var wallpapers: [URL] = []
    @State private var added: [URL] = BackdropPictures.addedPictures

    static let addedKey = "backdropAdded"
    static var addedPictures: [URL] {
        (UserDefaults.standard.stringArray(forKey: addedKey) ?? []).map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let own = ICBackgrounds.urls + added
            if !own.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(72), spacing: 18), count: 3), spacing: 18) {
                    ForEach(own, id: \.self) { url in tile(url, size: CGSize(width: 72, height: 72)) }
                }
                .padding(4)
            }
            if !wallpapers.isEmpty {
                Text("Wallpapers").font(.caption).foregroundStyle(.secondary).padding(.leading, 4)
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(72), spacing: 18), count: 3), spacing: 12) {
                        ForEach(wallpapers, id: \.self) { url in tile(url, size: CGSize(width: 72, height: 48)) }
                    }
                    .padding(4)
                }
                .frame(height: min(CGFloat((wallpapers.count + 2) / 3) * 60 + 8, 200))
            }
            if video.path != nil, store.backdropKind == .picture {
                Button { video.toggle() } label: {
                    Label(video.playing ? "Pause Video" : "Play Video", systemImage: video.playing ? "pause.fill" : "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
            }
            Button { add() } label: { Text("Add Background…").frame(maxWidth: .infinity) }
                .controlSize(.large)
        }
        .padding(16)
        .frame(width: 300)
        .onAppear { wallpapers = BackdropPicture.systemWallpapers() }
    }

    private func tile(_ url: URL, size: CGSize) -> some View {
        let selected = store.backdropURL == url && store.backdropKind == .picture
        return Button {
            store.backdropURL = url
            store.backdropKind = .picture
        } label: {
            Group {
                if let thumb = BackdropPicture.thumbnail(url, zoom: ICBackgrounds.contains(url) ? 2.75 : 1) {
                    Image(decorative: thumb, scale: 1).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Rectangle().fill(.quaternary)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .bottomLeading) {
                if BackdropPicture.isMovie(url) {
                    Image(systemName: "play.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                        .padding(4).background(.black.opacity(0.45), in: Circle()).padding(4)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.white, lineWidth: 1).opacity(selected ? 1 : 0))
            .overlay(RoundedRectangle(cornerRadius: 8.5).strokeBorder(Color.accentColor, lineWidth: 2.5).padding(-2.5).opacity(selected ? 1 : 0))
        }
        .buttonStyle(.plain)
        .help(ICBackgrounds.title(url))
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .movie]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if !ICBackgrounds.contains(url) && !wallpapers.contains(url) {
            added = [url] + added.filter { $0 != url }
            UserDefaults.standard.set(added.prefix(9).map(\.path), forKey: Self.addedKey)
        }
        store.backdropURL = url
        store.backdropKind = .picture
    }

    /// A picture chosen elsewhere (the export window's Choose Image…) among the added ones, as Add Background… keeps it.
    static func remember(_ url: URL) {
        guard !ICBackgrounds.contains(url) else { return }
        let added = (UserDefaults.standard.stringArray(forKey: addedKey) ?? []).filter { $0 != url.path }
        UserDefaults.standard.set(Array(([url.path] + added).prefix(9)), forKey: addedKey)
    }
}

struct BackdropColors: View {
    @ObservedObject var store: Store
    static let swatches: [RGBA] = [1, 0.86, 0.72, 0.58, 0.48, 0.4, 0.24, 0.12, 0].map { RGBA(r: $0, g: $0, b: $0) } + [
        RGBA(r: 0.85, g: 0.33, b: 0.31), RGBA(r: 0.93, g: 0.55, b: 0.24), RGBA(r: 0.96, g: 0.78, b: 0.27),
        RGBA(r: 0.36, g: 0.72, b: 0.42), RGBA(r: 0.26, g: 0.67, b: 0.75), RGBA(r: 0.27, g: 0.49, b: 0.89),
        RGBA(r: 0.38, g: 0.36, b: 0.82), RGBA(r: 0.62, g: 0.38, b: 0.84), RGBA(r: 0.88, g: 0.4, b: 0.62),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(22), spacing: 6), count: 9), spacing: 6) {
                ForEach(Self.swatches, id: \.self) { c in
                    Button { store.backdropColor = c } label: {
                        RoundedRectangle(cornerRadius: 5).fill(c.color)
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.2), lineWidth: 0.5))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2).padding(-3)
                                .opacity(store.backdropColor == c ? 1 : 0))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                }
            }
            ColorPicker("Custom Color", selection: Binding(get: { store.backdropColor.color }, set: { var c = RGBA(); c.color = $0; store.backdropColor = c }))
        }
        .padding(14)
    }
}

/// The inspector's own toolbar section, built like Icon Composer's: two 36 × 36 buttons sharing one capsule (Vitro adds a third, Arrange). The open
/// pane gets a 28 pt circle, concentric with the capsule's round ends.
struct InspectorButtons: ToolbarContent {
    @ObservedObject var store: Store

    var body: some ToolbarContent {
        ToolbarSpacer(.flexible)
        // Two items sharing one capsule (as neighbouring items do): in one item, SwiftUI read the first button's
        // label to VoiceOver for both, and the overflow menu had one entry for the two.
        ToolbarItem {
            ToolbarTitle("Style Inspector") {
                button(.style, symbol: "paintbrush", label: "Style Inspector", help: "Show or hide the Style inspector")
            }
        }
        ToolbarItem {
            ToolbarTitle("Document Inspector") {
                button(.render, symbol: "slider.horizontal.3", label: "Document Inspector", help: "Show or hide the Document inspector")
            }
        }
        // Vitro's own, after Icon Composer's two (ArrangeInspector.swift).
        ToolbarItem {
            ToolbarTitle("Arrange Inspector") {
                button(.arrange, symbol: "rectangle.3.group", label: "Arrange Inspector", help: "Show or hide the Arrange inspector")
            }
        }
    }

    /// Like Icon Composer: picks the pane; clicking the open pane's button hides the inspector.
    private func button(_ pane: InspectorPane, symbol: String, label: String, help: String) -> some View {
        let open = store.inspectorVisible && store.inspectorPane == pane
        return Button {
            if open { store.inspectorVisible = false } else { store.inspectorPane = pane; store.inspectorVisible = true }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .frame(width: 36, height: 36)
                .background(Circle().fill(.primary.opacity(open ? 0.48 : 0)).padding(4))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(open ? .isSelected : [])
        .help(help)
    }
}

/// Bottom-trailing appearance switch, as in Icon Composer: Default / Dark / Mono thumbnails (the document rendered in
/// each, `StripIcons`) under one name tag. As Icon Composer's (watched 2026-11-29): the tag names the thumbnail under
/// the pointer, else the selected one; over the selected Mono it reads "Options…", and clicking that thumbnail opens
/// the tint options (Light or Dark, Tinted, the tint's colour and strength), the tag hidden while they are open. A scene
/// shows Default and Dark only (Clear and Tinted are icons' alone).
struct AppearanceSwitcher: View {
    let store: Store
    @ObservedObject var state: Snapshot<ToolbarState>
    @State private var lastMono = Appearance.clear
    @State private var hovered: Kind?
    @State private var lastTagged: Kind?   // where the tag was before this update: its text fades only where it stays
    @State private var showingOptions = CommandLine.arguments.contains("--monooptions")   // --shot … --monooptions: opened

    private enum Kind: CaseIterable { case light, dark, mono }

    var body: some View {
        let current = state.value.appearance
        let selectedKind = Self.kind(current)
        let tagged = showingOptions ? nil : (hovered ?? selectedKind)
        HStack(spacing: 0) {
            ForEach(state.value.platforms.isEmpty ? [.light, .dark] : Kind.allCases, id: \.self) { kind in
                let selected = kind == selectedKind
                let shown: Appearance = kind == .light ? .default : kind == .dark ? .dark : (current.isMono ? current : lastMono)
                VStack(spacing: 2) {
                    tag(kind == .mono && selected && hovered == .mono ? "Options…" : Self.title(kind))
                        .transaction { if lastTagged != kind { $0.animation = nil } }   // arriving: its text as it ends up
                        .opacity(tagged == kind ? 1 : 0)
                        .frame(width: 48)   // the tag may be wider than its column; it stays centred over the thumbnail
                    Button {
                        if kind == .mono && selected { showingOptions.toggle() } else { store.document.appearance = shown }
                    } label: {
                        StripIcon(icons: store.stripIcons, key: .init(platform: state.value.platform, appearance: shown)) { StripPlaceholder(circle: state.value.platform == .watch) }
                            .frame(width: 48, height: 48)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(kind == .mono ? (current.isMono ? current.title : "Clear and Tinted") : Self.title(kind))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .onHover { inside in
                        if inside { hovered = kind } else if hovered == kind { hovered = nil }
                    }
                    .help(kind == .mono && !selected ? "Clear and Tinted" : "")
                    .popover(isPresented: Binding(get: { kind == .mono && showingOptions }, set: { if kind == .mono { showingOptions = $0 } }), arrowEdge: .top) {
                        MonoOptions(store: store, appearance: current, tint: state.value.tint)
                    }
                }
                .frame(width: 48)
            }
        }
        // As Icon Composer's: the tag leaving fades out while the one arriving fades in, about a quarter second
        // (watched 2026-11-29). "Mono" turning into "Options…" fades too, and the tag's width follows (Icon Composer
        // swaps it at once).
        .animation(.easeInOut(duration: 0.25), value: tagged)
        .animation(.easeInOut(duration: 0.2), value: hovered == .mono && selectedKind == .mono)
        .onChange(of: current) { _, a in if a.isMono { lastMono = a } else { showingOptions = false } }
        .onChange(of: tagged, initial: true) { _, t in lastTagged = t }
    }

    private static func title(_ k: Kind) -> String { k == .light ? "Default" : k == .dark ? "Dark" : "Mono" }

    private func tag(_ text: String) -> some View {
        Text(text)
            .contentTransition(.opacity)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.black.opacity(0.75))
            .padding(.horizontal, 9.75)   // Icon Composer's tag: "iOS, macOS" 83 pt wide
            .frame(height: 18)
            .background(Capsule().fill(.white.opacity(0.78)))
            .fixedSize()
    }

    private static func kind(_ a: Appearance) -> Kind { a == .default ? .light : a == .dark ? .dark : .mono }
}

/// Icon Composer's tint options popover: Appearance Light / Dark, Tinted, and for Tinted the spectrum position and the
/// strength, each on a slider whose knob shows the current colour and turns into a Liquid Glass lens while dragged.
struct MonoOptions: View {
    let store: Store
    let appearance: Appearance
    let tint: Tint
    @State private var live: Tint?   // while dragging (the snapshot the popover reads lags behind)

    var body: some View {
        let t = live ?? tint
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Appearance")
                Spacer()
                Picker("Appearance", selection: Binding(get: { appearance.isDark },
                                                       set: { store.document.appearance = appearance.mono(tinted: appearance.isTinted, dark: $0) })) {
                    Text("Light").tag(false)
                    Text("Dark").tag(true)
                }
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()
                .labelsHidden()
                .fixedSize()
            }
            HStack {
                Text("Tinted")
                Spacer()
                Toggle("Tinted", isOn: Binding(get: { appearance.isTinted },
                                               set: { store.document.appearance = appearance.mono(tinted: $0, dark: appearance.isDark) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            // As in Icon Composer the tracks stay while Tinted is off, without knobs.
            GlassSlider(value: binding(\.position, t), label: "Tint Color", enabled: appearance.isTinted,
                        knobColor: Self.washed(Tint(position: t.position, strength: 1).color, 1)) {
                LinearGradient(colors: Self.spectrum, startPoint: .leading, endPoint: .trailing)
            }
            // Strongest at the coloured (left) end, as Icon Composer's: its knob at the left is the deepest tint.
            GlassSlider(value: binding(\.strength, t), label: "Tint Strength", enabled: appearance.isTinted, reversed: true,
                        knobColor: Self.washed(Tint(position: t.position, strength: 1).color, 0.55 + 0.45 * t.strength)) {
                LinearGradient(colors: [Self.washed(Tint(position: t.position, strength: 1).color, 0.55), .white],
                               startPoint: .leading, endPoint: .trailing)
            }
        }
        .padding(20)
        .frame(width: 300)
    }

    /// The spectrum as the tint follows it (Oklab between Icon Composer's stops), a little washed out as Icon Composer
    /// draws its track.
    static let spectrum: [Color] = stride(from: 0.0, through: 1.0, by: 1.0 / 36).map { washed(Tint(position: $0, strength: 1).color, 0.82) }

    static func washed(_ c: RGBA, _ amount: Double) -> Color {
        func m(_ v: Double) -> Double { min(max(v, 0), 1) * amount + (1 - amount) }
        return Color(.sRGB, red: m(c.r), green: m(c.g), blue: m(c.b))
    }

    private func binding(_ path: WritableKeyPath<Tint, Double>, _ t: Tint) -> Binding<Double> {
        Binding(get: { (live ?? tint)[keyPath: path] }, set: { v in
            var n = live ?? tint
            n[keyPath: path] = v
            live = n
            store.document.tint = n
        })
    }
}

/// A 0…1 slider in the style of Icon Composer's tint options: a capsule track drawn by the caller and a round knob that is
/// solid white with the current colour while at rest and becomes a Liquid Glass lens (`LiquidLensView`) while dragged,
/// as macOS's own slider thumbs do.
struct GlassSlider<Track: View>: View {
    @Binding var value: Double
    let label: String
    var enabled = true
    var reversed = false   // 1 at the left end
    var knobColor: Color? = nil
    var height: CGFloat = 24
    @ViewBuilder var track: Track
    @State private var dragging = CommandLine.arguments.contains("--liftknobs")   // --shot … --liftknobs: knobs lifted

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = height
            let shown = min(max(value, 0), 1)
            let x = h / 2 + (w - h) * (reversed ? 1 - shown : shown)
            ZStack(alignment: .topLeading) {
                track
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(.black.opacity(0.12), lineWidth: 0.5))
                if enabled {
                    LiftingKnob(color: knobColor, lifted: dragging, rest: h * 1.1, lift: h * 1.5)
                        .position(x: x, y: h / 2)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .allowsHitTesting(enabled)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    dragging = true
                    let p = min(max((v.location.x - h / 2) / max(w - h, 1), 0), 1)
                    value = reversed ? 1 - p : p
                }
                .onEnded { _ in dragging = false })
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel(label)
        .disabled(!enabled)
        .accessibilityValue("\(Int((value * 100).rounded())) %")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(value + 0.05, 1)
            case .decrement: value = max(value - 0.05, 0)
            @unknown default: break
            }
        }
    }
}

/// A `GlassKnob` that is `rest` points wide at rest and springs to `lift` points while lifted (laid out at the lifted
/// size and scaled down, so the lens is built once).
struct LiftingKnob: View {
    var color: Color?
    var lifted: Bool
    var rest: CGFloat
    var lift: CGFloat

    var body: some View {
        GlassKnob(color: color, lifted: lifted)
            .frame(width: lift, height: lift)
            .scaleEffect(lifted ? 1 : rest / lift)
            .animation(.spring(duration: 0.3, bounce: 0.35), value: lifted)
    }
}

/// A round slider knob: at rest a solid white disc with the current colour on top; lifted, a see-through Liquid Glass
/// lens. The lens is `LiquidLens` (AppKit's slider-thumb lens rebuilt from Core Animation's private glass filters);
/// where those are missing it falls back to clear glass.
struct GlassKnob: View {
    var color: Color?
    var lifted: Bool

    var body: some View {
        ZStack {
            Group {
                if LiquidLens.isAvailable { LiquidLensView() } else { Circle().fill(.clear).glassEffect(.clear, in: Circle()) }
            }
            .opacity(lifted ? 1 : 0)
            ZStack {
                Circle().fill(.white)
                    .shadow(color: .black.opacity(0.22), radius: 2.5, y: 1)
                if let color {
                    Circle().fill(color).padding(5)
                        .overlay(Circle().strokeBorder(.black.opacity(0.08), lineWidth: 0.5).padding(5))
                }
            }
            .opacity(lifted ? 0 : 1)
        }
    }
}

/// Bottom-leading platform switch, as in Icon Composer: "iOS, macOS" (rounded square; "iOS" and "macOS" where each has a
/// design) and "watchOS" (circle), shown when the icon is made for more than one.
struct PlatformSwitcher: View {
    let store: Store
    @ObservedObject var state: Snapshot<ToolbarState>
    @Namespace private var tagSpace

    var body: some View {
        let s = state.value
        if s.platforms.count > 1 {
            HStack(spacing: 0) {
                ForEach(s.platforms, id: \.self) { p in
                    VStack(spacing: 2) {
                        // One tag, sliding to the platform picked, its width and its words following (it showed over the
                        // other at once).
                        ZStack {
                            if p == s.platform {
                                Text(p.title)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.black.opacity(0.75))
                                    .padding(.horizontal, 9.75)
                                    .frame(height: 18)
                                    .background(Capsule().fill(.white.opacity(0.78)))
                                    .fixedSize()
                                    .matchedGeometryEffect(id: "tag", in: tagSpace)
                            }
                        }
                        .frame(width: 48, height: 18)
                        Button { store.document.platform = p } label: {
                            StripIcon(icons: store.stripIcons, key: .init(platform: p, appearance: s.appearance)) { StripPlaceholder(circle: p == .watch) }
                                .frame(width: 48, height: 48)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(p.title)
                        .accessibilityAddTraits(p == s.platform ? .isSelected : [])
                    }
                    .frame(width: 48)
                }
            }
            .animation(.spring(response: 0.38, dampingFraction: 0.86), value: s.platform)
        }
    }
}

/// A bottom switch's picture: the document rendered in that choice (`StripIcons`), 32 pt as Icon Composer's, or the
/// empty slot (`StripPlaceholder`) until the render is there.
struct StripIcon<Placeholder: View>: View {
    @ObservedObject var icons: StripIcons
    let key: StripIcons.Key
    @ViewBuilder let placeholder: () -> Placeholder

    var body: some View {
        if let image = icons.image(key) {
            Image(nsImage: image).interpolation(.high).frame(width: 32, height: 32)
        } else {
            placeholder()
        }
    }
}

/// A bottom switch's picture before its render is there (or when it fails): Icon Composer's empty slot, a dashed
/// outline of the icon, 1 pt on a 29 pt square (a circle for watchOS).
struct StripPlaceholder: View {
    let circle: Bool

    var body: some View {
        let style = StrokeStyle(lineWidth: 1, lineCap: .round, dash: [2.25, 1.75])
        Group {
            if circle {
                Circle().inset(by: 1.5).stroke(.secondary, style: style)
            } else {
                RoundedRectangle(cornerRadius: 5.5, style: .continuous).inset(by: 1.5).stroke(.secondary, style: style)
            }
        }
        .frame(width: 32, height: 32)
    }
}

/// Light direction: AppKit's circular slider plus the angle in the same capsule. The knob points where the light comes
/// from, the reading is that direction clockwise from the top (0° the top, 90° the right), and Auto is the system's
/// default light (the renderer's angle 0: from the top left in Design Generation 26, from the top in 27), the knob then
/// at its direction. A double-click anywhere on the capsule goes back to Auto (see `SceneDocument.lightBearing`).
struct LightDial: View {
    @ObservedObject var state: Snapshot<LightState>
    let set: (Double) -> Void
    @State private var live: Double?   // while turning; the snapshot lags (panels refresh ≤ 20×/s)
    /// Double-clicks so far: each puts the knob back at Auto's direction itself. A double-click's first click turns the
    /// knob, and it and the reset can both come before the snapshot refreshes: the angle it shows then never changed
    /// (0 before, 0 after) and the knob was not redrawn, left where the first click put it.
    @State private var resets = 0

    static func degrees(_ radians: Double) -> Int {
        let d = Int((radians * 180 / .pi).rounded()) % 360
        return d < 0 ? d + 360 : d
    }

    var body: some View {
        let angle = live ?? state.value.angle
        let auto = angle == 0
        let bearing = auto ? SceneDocument.defaultLightBearing(generation: state.value.generation) : angle
        // The dial matches the Effects control's selected circle: 28 pt (the large dial), concentric with the
        // capsule's left end (4 pt all round), with the same slightly darker fill.
        HStack(spacing: 4) {
            CircularSlider(bearing: bearing, autoBearing: SceneDocument.defaultLightBearing(generation: state.value.generation), resets: resets, changed: { b, done in
                let a = SceneDocument.lightAngle(bearing: b)
                live = done ? nil : a
                set(a)
            }, reset: reset)
            .frame(width: CircularSlider.side, height: CircularSlider.side)
            .overlay(Circle().fill(.primary.opacity(0.035)).allowsHitTesting(false))
            .padding(4)
            // The widest readings ("359°", "Auto") reserve the width, so it never wraps or moves.
            ZStack(alignment: .trailing) {
                Text(verbatim: "359°").hidden()
                Text(verbatim: "Auto").hidden()
                Text(verbatim: auto ? "Auto" : "\(Self.degrees(bearing))°")
            }
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .padding(.trailing, 11)
        }
        .frame(height: 36)
        .contentShape(Capsule())
        .onTapGesture(count: 2, perform: reset)   // (the dial's own double-click: FixedDial)
    }

    private func reset() {
        live = nil
        resets += 1
        set(0)
    }
}

/// NSSlider with the circular style: 0 at the top, clockwise, in degrees; given and reported as a bearing in radians.
struct CircularSlider: NSViewRepresentable {
    static let side: CGFloat = 28   // NSSlider circular, large
    let bearing: Double
    let autoBearing: Double               // where a double-click puts the knob (Auto's direction)
    let resets: Int                       // LightDial's double-clicks: a new count puts the knob there
    let changed: (Double, Bool) -> Void   // bearing, tracking ended
    var reset: () -> Void = {}            // a double-click on the dial

    /// The toolbar sets its controls to its own (extra large) size, which drew the dial 35 pt wide; this one
    /// stays large (28 pt).
    final class FixedDial: NSSlider {
        var doubleClicked: (() -> Void)?
        override var controlSize: NSControl.ControlSize {
            get { .large }
            set { super.controlSize = .large }
        }
        // Each click turns the knob there, as any click; after the second, back to Auto. (The second click is tracked
        // as usual first: left out, the slider kept drawing its knob where the first one put it, whatever its value.)
        override func mouseDown(with event: NSEvent) {
            super.mouseDown(with: event)
            if event.clickCount >= 2 { doubleClicked?() }
        }
    }

    func makeNSView(context: Context) -> NSSlider {
        let slider = FixedDial(value: 0, minValue: 0, maxValue: 360, target: context.coordinator, action: #selector(Coordinator.moved(_:)))
        slider.sliderType = .circular
        slider.isContinuous = true
        slider.setAccessibilityLabel("Light Angle")
        return slider
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSlider, context: Context) -> CGSize? {
        CGSize(width: Self.side, height: Self.side)
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.changed = changed
        (slider as? FixedDial)?.doubleClicked = reset
        if resets != context.coordinator.resets {
            context.coordinator.resets = resets
            // Once the double-click's mouse-down is over: set during it, the value changed but the knob was not redrawn
            // (and setting the same value again later did nothing).
            let value = Self.dialValue(autoBearing)
            DispatchQueue.main.async { slider.doubleValue = value }
            return
        }
        guard NSEvent.pressedMouseButtons == 0 else { return }   // do not fight the user's drag
        let value = Self.dialValue(bearing)
        if abs(slider.doubleValue - value) > 0.01 { slider.doubleValue = value }
    }

    func makeCoordinator() -> Coordinator { Coordinator(changed: changed) }

    /// Bearing (radians) ↔ dial degrees: the same direction, 0 at the top, clockwise.
    static func dialValue(_ bearing: Double) -> Double {
        let d = (bearing * 180 / .pi).truncatingRemainder(dividingBy: 360)
        return d < 0 ? d + 360 : d
    }

    static func bearing(_ dial: Double) -> Double { dial * .pi / 180 }

    final class Coordinator: NSObject {
        var changed: (Double, Bool) -> Void
        var resets = 0
        init(changed: @escaping (Double, Bool) -> Void) { self.changed = changed }

        @objc func moved(_ sender: NSSlider) {
            let ended = NSApp.currentEvent?.type == .leftMouseUp
            changed(CircularSlider.bearing(sender.doubleValue), ended)
        }
    }
}

/// Preview resolution choices, like an editor's playback resolution (Settings ▸ General, the performance overlay).
enum PreviewResolution {
    static let choices: [(String, Double)] = [("Automatic", 0), ("Full Size", 1), ("75%", 0.75), ("50%", 0.5), ("25%", 0.25)]

    static func label(_ value: Double) -> String {
        switch value {
        case 0: "Auto"
        case 1: "Full Size"
        default: "\(Int(value * 100))%"
        }
    }
}

/// Files opened from the Finder (Open With) or `open -a Vitro x.icon`: one window shares one Store, so the file
/// replaces the current scene. A file that arrives before the window exists opens when it appears.
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var store: Store?
    static var pending: URL?

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        guard let store = Self.store else { Self.pending = url; return }
        guard NSApp.modalWindow != nil else { store.open(url); return }
        // A question or a panel is up: opened once it is answered (default mode does not run until then), and only the
        // last file asked for. Opening now put another question on top of it for every file.
        let waiting = Self.pending != nil
        Self.pending = url
        NSApp.activate()
        guard !waiting else { return }
        RunLoop.main.perform(inModes: [.default]) {
            MainActor.assumeIsolated {
                guard let url = Self.pending else { return }
                Self.pending = nil
                Self.store?.open(url)
            }
        }
    }

    // SwiftUI answers the Open Documents event itself by opening another WindowGroup window for each file (on top of
    // calling `application(_:open:)`), and `handlesExternalEvents` did not stop it. Those windows shared the one
    // Store: all titled with the last file, the older ones showing a canvas that no longer updated, and edits made
    // in one landing in the document of another. Taking the event over keeps it to the one window.
    func applicationWillFinishLaunching(_ notification: Notification) { takeOverOpenDocuments() }
    func applicationDidFinishLaunching(_ notification: Notification) { takeOverOpenDocuments() }

    private func takeOverOpenDocuments() {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(openDocuments(_:reply:)),
                                                     forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEOpenDocuments))
    }

    @objc private func openDocuments(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let list = event.paramDescriptor(forKeyword: keyDirectObject) else { return }
        let items = list.numberOfItems > 0 ? (1...list.numberOfItems).compactMap { list.atIndex($0) } : [list]
        let urls = items.compactMap { $0.coerce(toDescriptorType: typeFileURL)?.fileURLValue }
        application(NSApp, open: urls)
    }

    /// Quitting with unsaved changes asks first, as a document does.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store = Self.store else { return .terminateNow }
        return store.mayDiscardChanges("Quitting Vitro closes it.") ? .terminateNow : .terminateCancel
    }
}

/// The editor's window closes as a document window does: its close button and File ▸ Close ask about unsaved changes
/// first (Save, Don't Save, Cancel, as quitting does), and the closed icon does not come back in the next window. The
/// window's delegate is SwiftUI's, so the close button is pointed here instead of at windowShouldClose.
@MainActor
enum EditorWindow {
    private static weak var store: Store?
    private static weak var window: NSWindow?

    /// Closes `w`; the editor's window only once its document may go.
    static func close(_ w: NSWindow) {
        if w === window, let store {
            guard store.closeDocument() else { return }
            w.close()
        } else {
            w.performClose(nil)
        }
    }

    @MainActor private final class Target: NSObject {
        @objc func close(_ sender: NSButton) { sender.window.map { EditorWindow.close($0) } }
    }
    private static let target = Target()

    /// Finds the editor's window (each time one opens) and takes over its close button.
    struct Reader: NSViewRepresentable {
        let store: Store
        func makeNSView(context: Context) -> NSView { View(store: store) }
        func updateNSView(_ nsView: NSView, context: Context) {}

        final class View: NSView {
            let store: Store
            init(store: Store) { self.store = store; super.init(frame: .zero) }
            required init?(coder: NSCoder) { fatalError() }
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                guard let w = window else { return }
                EditorWindow.store = store
                EditorWindow.window = w
                ToolbarOverflow.install(w, store: store)
                MenuTidy.install()
                let b = w.standardWindowButton(.closeButton)
                b?.target = EditorWindow.target
                b?.action = #selector(Target.close(_:))
            }
        }
    }
}

/// `navigationDocument` only when there is a file. Its if/else changes the identity of what it wraps, so wrap only an
/// empty view (see ContentView).
struct NavigationDocument: ViewModifier {
    let url: URL?
    func body(content: Content) -> some View {
        if let url { content.navigationDocument(url) } else { content }
    }
}

/// The standard About panel with credits: what Vitro is, and where the work it builds on is acknowledged.
@MainActor enum AboutVitro {
    /// Help ▸ Vitro Help: the project's README.
    static let readme = URL(string: "https://github.com/jhao941/Vitro#readme")!
    /// The README's Credits section.
    static let creditsPage = URL(string: "https://github.com/jhao941/Vitro#credits")!

    static func show() {
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    private static var credits: NSAttributedString {
        let body = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        centred.paragraphSpacing = 6
        let plain: [NSAttributedString.Key: Any] = [.font: body, .foregroundColor: NSColor.labelColor, .paragraphStyle: centred]
        let out = NSMutableAttributedString()
        func add(_ text: String, _ extra: [NSAttributedString.Key: Any] = [:]) {
            out.append(NSAttributedString(string: text, attributes: plain.merging(extra) { $1 }))
        }
        add("An editor for Liquid Glass icons and Icon Composer files.\n")
        // The projects Vitro builds on, with their licences, are listed in the README (one place to keep up to date).
        add("Acknowledgments and licenses: see ")
        add("Credits", [.link: creditsPage])
        add(" in the README.\n")
        add("Vitro is not affiliated with Apple. Liquid Glass, Icon Composer and the system’s icons belong to Apple Inc. and their other owners.", [.foregroundColor: NSColor.secondaryLabelColor])
        return out
    }
}
