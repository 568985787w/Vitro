import AppKit
import GlassRenderer
import SwiftUI
import UniformTypeIdentifiers

enum Selection: Hashable {
    case canvas            // the root row: canvas size and background
    case group(UUID)
    case layer(UUID)
}

enum InspectorPane: String { case style, render, arrange }   // arrange: Vitro's own (ArrangeInspector.swift)

/// What the canvas area shows around the canvas and through its transparent parts: Icon Composer's toolbar
/// background control (a solid colour or a pattern). Display only: not refracted, not exported.
/// The canvas background. (A checkerboard was the third, until 2026-11-29; a saved "checkerboard" reads as solid.)
enum BackdropKind: String { case solid, picture }

/// Per-frame readouts live apart from Store so a new frame never touches SwiftUI.
final class FrameStats {
    var pixelSize = CGSize.zero
    var finalizeMs = 0.0
    var renderMs = 0.0
    var fps = 0.0
    var supersample = 1
}

/// App state: the scene, editor state, undo, and the render loop that follows every change.
final class Store: ObservableObject {
    /// Not @Published: every change renders the canvas immediately, but SwiftUI panels are told at most
    /// 20 times a second. SwiftUI draws through the same RenderBox GPU queue as the glass renderer, so
    /// refreshing the panels on every mouse event halved the preview frame rate.
    var document = Store.launchDocument() {
        didSet {
            guard document != oldValue else { return }
            if document.icon == nil, document.appearance.isMono { document.keepSceneAppearance() }
            // The movie playing is the background's as the canvas shows it, a per-appearance value included: checked
            // once the document has settled (`showCurrent` below puts the new appearance's background in place).
            defer { followBackgroundVideo(from: oldValue.background) }
            // The right-to-left preview goes off once nothing mirrors (it would show nothing, its switch disabled).
            if document.rightToLeft == true, !document.anythingMirrors { document.rightToLeft = nil }
            // A dynamic wallpaper shows its dark frame for a dark appearance (however the document changed: a switch,
            // undo, another file).
            if document.appearance.isDark != oldValue.appearance.isDark, backdrop?.dynamic == true { refreshBackdrop() }
            // Per-appearance values (Variants.swift): a new appearance shows its own values; any other change is
            // recorded as the base's or the shown appearance's.
            if applyingUndo || replacing {
                // A whole document from undo or a file: already consistent.
            } else if !document.samePreview(as: oldValue) {
                if document.chain != oldValue.chain { document.showCurrent() }
                // Switching the platform, appearance, tint, design generation, light or render steps previews, as
                // Icon Composer's appearance and generation do: not an edit, not an undo step (`SceneDocument.preview`).
                var previewed = oldValue
                previewed.takePreview(from: document)
                if previewed == document {
                    render()
                    canvasSink?()
                    notifyPanels()   // (throttled: the light dial turns this 60 times a second)
                    return
                }
            } else {
                document.centreRings()   // (assigning here does not run didSet again)
                document.followHighlights()
                document.dropEditedLinks(from: oldValue)   // LinkedFiles.swift
                document.routeEdits(from: oldValue) { [scopes] in scopes[$0] ?? .initial($0) }
                followTurnEdits(from: oldValue)   // Rotation.swift: no rotated file per step of a scrubbed angle
            }
            recordUndo(from: oldValue)
            render()
            canvasSink?()
            if !isEdited { isEdited = true }   // publishes once, not on every change
            notifyPanels()   // throttled; panels observe their own snapshots, not the Store
        }
    }

    // Editor state (not part of the document, not undoable)
    /// The selected item, or with several the one last clicked (MultiSelection.swift): what single-item commands and,
    /// until the inspector edits several, the inspector act on. Setting it on its own selects only it.
    @Published var selection: Selection? {
        didSet { if !keepingOthers { alsoSelected = [] }; canvasSink?(); explodedSink?(); syncPanels() }
    }
    /// The other selected items (⌘ or ⇧ in the sidebar or on the canvas), never `selection` itself.
    /// Arrange ▸ Free Transform (FreeTransform.swift): the canvas shows the box around the selection.
    var freeTransforming = false { didSet { if freeTransforming != oldValue { canvasSink?(); syncPanels() } } }
    var freeTransformStart: SceneDocument?
    @Published var alsoSelected: [Selection] = [] { didSet { if alsoSelected != oldValue { canvasSink?(); syncPanels() } } }
    var keepingOthers = false
    @Published var expanded: Set<UUID> = []
    /// The group or layer whose name the sidebar is editing (Return on the selected row; the row clears it).
    @Published var renaming: UUID?
    @Published var inspectorVisible = true { didSet { syncPanels() } }
    @Published var inspectorPane = InspectorPane.style
    /// nil = fit to window. Not @Published: a pinch changes it 100+ times a second, and publishing re-ran every
    /// view that observes the Store and re-laid-out the window (measured: 23 ms of main thread per change, 40 fps;
    /// 8.3 ms without). The canvas follows through `canvasSink`, the toolbar's label through `zoomState`.
    var zoom: Double? = nil {
        didSet {
            guard zoom != oldValue else { return }
            canvasSink?()
            updateZoomLabel()
        }
    }
    /// The canvas's scale at Fit (CanvasNSView.fitScale: it changes with the window, the sidebars and the platform),
    /// so that Fit shows its percentage and Zoom In and Out go on from it.
    var fitScale = 0.5 {
        didSet { if zoom == nil, fitScale != oldValue { updateZoomLabel() } }
    }
    /// The toolbar's zoom label: whole percent, also at Fit. At most 10 times a second plus the final value.
    let zoomState = Snapshot(ZoomReading(percent: 50, fitted: true))
    private var zoomReading: ZoomReading { ZoomReading(percent: Int(((zoom ?? fitScale) * 100).rounded()), fitted: zoom == nil) }
    private var zoomLabelAt = 0.0
    private var zoomLabelPending = false

    private func updateZoomLabel() {
        let now = CFAbsoluteTimeGetCurrent()
        if now - zoomLabelAt >= 0.1 {
            zoomLabelAt = now
            zoomState.update(zoomReading)
        } else if !zoomLabelPending {
            zoomLabelPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self else { return }
                self.zoomLabelPending = false
                self.zoomLabelAt = CFAbsoluteTimeGetCurrent()
                self.zoomState.update(self.zoomReading)
            }
        }
    }
    @Published var backdropKind = BackdropKind(rawValue: UserDefaults.standard.string(forKey: "backdropKind") ?? "") ?? .solid {
        didSet { UserDefaults.standard.set(backdropKind.rawValue, forKey: "backdropKind"); refreshBackdrop(); canvasSink?(); explodedSink?() }
    }
    /// Settings ▸ General: a picture or checkerboard backdrop moves and zooms with the canvas, as Icon Composer's (on),
    /// or stays where it is, as a desktop behind icons (off). Moving with the canvas, what lies behind the icon never
    /// changes.
    @Published var backdropFollowsCanvas = UserDefaults.standard.object(forKey: "backdropFollowsCanvas") as? Bool ?? true {
        didSet { UserDefaults.standard.set(backdropFollowsCanvas, forKey: "backdropFollowsCanvas"); canvasSink?() }
    }
    /// The picture backdrop's file (an image, or a macOS wallpaper), kept between launches.
    @Published var backdropURL: URL? = UserDefaults.standard.string(forKey: "backdropPath").map { URL(fileURLWithPath: $0) } {
        didSet {
            UserDefaults.standard.set(backdropURL?.path, forKey: "backdropPath")
            if backdropURL != oldValue { backdropPlacement = BackdropPlacement() }   // a new picture where it lies at first
            refreshBackdrop(); canvasSink?(); explodedSink?()
        }
    }
    /// The picture backdrop moved and scaled (on the export window's preview), kept between launches.
    @Published var backdropPlacement: BackdropPlacement = UserDefaults.standard.data(forKey: "backdropPlacement")
        .flatMap { try? JSONDecoder().decode(BackdropPlacement.self, from: $0) } ?? BackdropPlacement() {
        didSet {
            guard backdropPlacement != oldValue else { return }
            UserDefaults.standard.set(try? JSONEncoder().encode(backdropPlacement), forKey: "backdropPlacement")
            canvasSink?(); explodedSink?()
        }
    }
    /// What the canvas has behind the icon, for the export window (its preview's background, and Clear and Tinted
    /// drawn over it): set where the canvas tells its engine.
    let exportBackdrop = Snapshot<IconBackdrop?>(nil)
    /// The picture now: a dynamic wallpaper's frame for the time of day, or for the document's light or dark appearance.
    private(set) var backdrop: BackdropPicture.Loaded?
    @Published var browserRequest = 0               // goes up to open the icon browser (IconBrowser.open; ContentView opens it)
    @Published var exportRequest = 0                // goes up to open the export window (ExportWindow.open; ContentView opens it)
    /// The export window is open (ExportWindow.swift): `exportDocument` follows the document meanwhile.
    var exportWindowOpen = false {
        didSet {
            guard exportWindowOpen, !oldValue else { return }
            exportDocument.update(document)
            exportSession.appearance = document.appearance
            exportSession.platform = document.platform
        }
    }
    let exportSession = ExportSession()
    let exportDocument = Snapshot(Store.launchDocument())
    @Published var choosingBackdropPicture = false   // the picture chooser is open
    private var backdropTimer: Timer?

    /// The backdrop picture loaded again if what it shows may have changed (another file, light or dark, the hour).
    func refreshBackdrop() {
        guard backdropKind == .picture, let url = backdropURL else {
            backdrop = nil
            backdropTimer?.invalidate()
            backdropTimer = nil
            backdropVideo.load(nil)
            return
        }
        if BackdropPicture.isMovie(url) {   // playing: its frames come in `backdropFrame`
            backdropTimer?.invalidate()
            backdropTimer = nil
            if backdropVideo.path != url.path {
                backdrop = nil
                backdropVideo.load(url.path, play: true)
            }
            return
        }
        backdropVideo.load(nil)
        let dark = document.appearance.isDark
        if backdrop?.url != url || backdrop?.dynamic == true { backdrop = BackdropPicture.load(url, dark: dark) }
        if backdrop?.dynamic == true, backdropTimer == nil {   // a time-of-day wallpaper moves on now and then
            backdropTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.backdrop = nil
                self.refreshBackdrop()
                self.canvasSink?()
                self.explodedSink?()
            }
        } else if backdrop?.dynamic != true {
            backdropTimer?.invalidate()
            backdropTimer = nil
        }
    }
    /// A movie as the picture backdrop (chosen among the backdrop's pictures): muted, looping, playing from the start
    /// when chosen; not part of the document, so nothing of it is saved or undone. Each frame it shows becomes
    /// `backdrop`, as a picture would: the canvas, its live Clear and Tinted glass and the 3D view take it from there.
    let backdropVideo = BackgroundVideo()
    private var backdropAverageAt = 0.0
    private let backdropQueue = DispatchQueue(label: "vitro.backdrop.video", qos: .userInteractive)
    private let backdropLock = NSLock()
    private var backdropPending: (url: URL, path: String, time: Double, needAverage: Bool, fallbackAverage: CGColor?)?
    private var backdropRunning = false

    /// The longest side of a backdrop movie's frames: the canvas's backdrop fills the view (2880 pixels across a
    /// 1440-point window on a Retina screen).
    static let backdropFrameSide: CGFloat = 3072

    private func backdropFrame() {
        guard backdropKind == .picture, let url = backdropURL, let path = backdropVideo.path, url.path == path else { return }
        let now = CACurrentMediaTime()
        let existingAvg = backdrop?.url == url ? backdrop?.average : nil
        let needAverage = existingAvg == nil || now - backdropAverageAt > 1
        if needAverage { backdropAverageAt = now }
        let time = backdropVideo.frameTime
        backdropLock.lock()
        backdropPending = (url, path, time, needAverage, existingAvg)
        let start = !backdropRunning
        backdropRunning = true
        backdropLock.unlock()
        guard start else { return }
        backdropQueue.async { [weak self] in
            self?.drainBackdropFrames()
        }
    }

    private func drainBackdropFrames() {
        while true {
            let more: Bool = autoreleasepool {
                backdropLock.lock()
                guard let req = backdropPending else { backdropRunning = false; backdropLock.unlock(); return false }
                backdropPending = nil
                backdropLock.unlock()
                guard let (image, surface) = VideoFrames.picture(req.path, time: req.time, maxSide: Self.backdropFrameSide) else { return true }
                let average = req.needAverage ? BackdropPicture.average(image) : (req.fallbackAverage ?? BackdropPicture.average(image))
                let loaded = BackdropPicture.Loaded(url: req.url, image: image, dynamic: false, average: average,
                                                    pixels: CGSize(width: image.width, height: image.height), surface: surface)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.backdropKind == .picture, self.backdropURL == req.url, self.backdropVideo.path == req.path else { return }
                    self.backdrop = loaded
                    self.canvasSink?()
                    self.explodedSink?()
                }
                return true
            }
            if !more { return }
        }
    }

    /// The movie the play bar, the Playback menu and the movie keys work: the scene's, else the backdrop's.
    var playback: BackgroundVideo { video.path != nil || backdropVideo.path == nil ? video : backdropVideo }

    private func playbackChanged() {
        var c = commandState.value
        (c.hasVideo, c.videoPlaying, c.sceneVideo) = (playback.path != nil, playback.playing, video.path != nil)
        commandState.update(c)
    }

    // Icon Composer's canvas grey (its scroll view's background, read off its view tree: 0.4).
    @Published var backdropColor = RGBA(r: 0.4, g: 0.4, b: 0.4) { didSet { canvasSink?() } }
    @Published private(set) var fileURL: URL? {
        didSet {
            // File ▸ Open Recent (the system's list; not for self-tests, which open files of their own)
            if let fileURL, fileURL != oldValue, Store.answerChanges == nil { NSDocumentController.shared.noteNewRecentDocumentURL(fileURL) }
            syncPanels()
        }
    }
    /// The sidebar column (View ▸ Hide Sidebar, ⌘0, as Icon Composer's).
    @Published var columnVisibility = NavigationSplitViewVisibility.all { didSet { syncPanels() } }
    @Published private(set) var isEdited = false
    /// Each inspector section's scope menu: edits change every appearance without its own value (All), or only the
    /// one on the canvas. View state, not saved; back to All for a new document.
    var scopes: [StyleSection: StyleScope] = [:] { didSet { scopeState.update(scopes) } }
    let scopeState = Snapshot<[StyleSection: StyleScope]>([:])
    var exportScale = 1   // chosen in the export panel
    var videoExportScale = 1, videoExportFormat = VideoExporter.Format.hevc, videoExportHDR = false   // chosen in Export Video's panel
    var videoExporter: VideoExporter?   // the one running
    /// The canvas's performance overlay: off until turned on (`setPerformanceOverlay`), then kept.
    @Published var showStats = UserDefaults.standard.bool(forKey: "showPerformanceOverlay") { didSet { canvasSink?(); syncPanels() } }

    /// Settings ▸ Advanced: remembered for the next launch (tests that hide the overlay set `showStats` and leave the
    /// setting alone).
    func setPerformanceOverlay(_ on: Bool) {
        showStats = on
        UserDefaults.standard.set(on, forKey: "showPerformanceOverlay")
    }
    /// Preview resolution as a fraction of the canvas size (like an editor's playback resolution); 0 = Auto,
    /// which renders at the pixels the canvas covers on screen.
    @Published var previewResolution = UserDefaults.standard.double(forKey: "previewResolution") { didSet { updateRenderScale() } }
    /// While changes keep coming, render at half the preview resolution; one sharp frame follows 150 ms later.
    @Published var reduceWhileDragging = UserDefaults.standard.bool(forKey: "reduceWhileDragging") { didSet { renderFull() } }
    /// Settings ▸ General: the two above, remembered for the next launch (tests that set them leave the settings alone).
    func setPreviewResolution(_ value: Double) {
        previewResolution = value
        UserDefaults.standard.set(value, forKey: "previewResolution")
    }
    func setReduceWhileDragging(_ on: Bool) {
        reduceWhileDragging = on
        UserDefaults.standard.set(on, forKey: "reduceWhileDragging")
    }
    /// Settings ▸ General: layers that show nothing at opacity 0 have planes in the exploded view.
    @Published var explodesEveryLayer = ExplodedRenderer.showsEveryLayer {
        didSet { ExplodedRenderer.showsEveryLayer = explodesEveryLayer; explodedSink?() }
    }
    func setExplodesEveryLayer(_ on: Bool) {
        explodesEveryLayer = on
        UserDefaults.standard.set(on, forKey: "explodeEveryLayer")
    }
    /// Settings ▸ General: in the exploded view, highlights at half the resolution while the light turns.
    @Published var explodesHalfLight = ExplodedRenderer.halvesTurningLight {
        didSet { ExplodedRenderer.halvesTurningLight = explodesHalfLight }
    }
    func setExplodesHalfLight(_ on: Bool) {
        explodesHalfLight = on
        UserDefaults.standard.set(on, forKey: "explodeHalfLight")
    }
    @Published var problem: String?
    /// The exploded 3D view in place of the canvas (Exploded.swift). The canvas does not render meanwhile.
    @Published var exploded = false {
        didSet {
            if !exploded, oldValue { render(); releaseExplodedPlanes(after: Self.explodedKeep) }
            if exploded { explodedVisited = true; explodedRelease?.cancel(); explodedRelease = nil }
            if exploded != oldValue { explodedCovers = false }
            syncPanels()
        }
    }
    /// The 3D view's first frame is up and covers the canvas (set by the view once it has faded in; cleared as it
    /// starts to leave). Until then the canvas keeps its system glass layers (System Glass groups, a Clear or Tinted
    /// icon's live tile): they went as soon as the view was asked for, while it was still preparing its planes, see-
    /// through, and the glass vanished for a moment on the way in. Leaving, they come back under the view, so the canvas
    /// has them by the time it fades out.
    var explodedCovers = false { didSet { if explodedCovers != oldValue { canvasSink?() } } }
    /// Whether the canvas is hidden under the 3D view (its system glass layers can go).
    var canvasCovered: Bool { exploded && explodedCovers }
    /// How long the 3D view's planes outlive it: going back within that is instant, later it prepares them again
    /// (VITRO_EXPLODEKEEP seconds, a test; 60).
    static let explodedKeep = Double(LaunchEnvironment.values["VITRO_EXPLODEKEEP"] ?? "") ?? 60
    private var explodedRelease: DispatchWorkItem?
    private var explodedVisited = false
    /// Frees the 3D view's planes (`ExplodedRenderer.releasePlanes`) `after` seconds, unless the view comes back first;
    /// 0: now (a new document, memory pressure). Nothing while the view is up.
    func releaseExplodedPlanes(after: Double) {
        explodedRelease?.cancel()
        explodedRelease = nil
        guard explodedVisited, !exploded else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.exploded else { return }
            self.explodedRelease = nil
            self.explodedRenderer.releasePlanes { if LaunchEnvironment.values["VITRO_EXPLODEMEM"] != nil { print("MEM released the 3D view's planes"); fflush(stdout) } }
        }
        explodedRelease = work
        DispatchQueue.main.asyncAfter(deadline: .now() + after, execute: work)
    }
    /// The exploded view's leave animation is on: the canvas renders meanwhile, so its frame is the scene as it is
    /// when it comes back. (It rendered only after, and showed the frame from before the 3D view a moment: an
    /// appearance changed in the 3D view flashed back to the old one.) `leaveWaits`: the animation is over and the
    /// canvas's frame not here yet, so the 3D view stays a little longer.
    private(set) var leaving = false
    private var leaveWaits = false
    let explodeCamera = ExplodeCamera()
    var panSink: ((CGPoint) -> Void)?   // self-test only: sets the canvas's pan (--pan)
    var canvasPan = CGPoint.zero   // the canvas's pan (view points; zero at Fit): the exploded view lies flat where the canvas shows the icon
    var explodedFrames = 0   // frames the exploded view has shown (self-test)
    var explodedLog: [String] = []   // self-test: per frame scale, times
    var explodedTimes: [(at: Double, moves: Bool)] = []   // self-test: when each came, and whether planes were on their way
    var explodedSink: (() -> Void)?                              // the exploded view: the document or selection changed
    var leaveExploded: ((@escaping () -> Void) -> Void)?         // the exploded view's leave animation, then the canvas

    func toggleExploded() {
        if exploded, let leave = leaveExploded {
            leaving = true
            explodedCovers = false
            render()
            leave { [weak self] in self?.finishLeaving() }
        } else {
            if previewGrid { previewGrid = false }
            exploded.toggle()
        }
    }

    private func finishLeaving() {
        guard leaving else { return }
        if canvasFrameIsCurrent { leaving = false; exploded = false; return }
        leaveWaits = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.leaveWaits else { return }
            self.leaveWaits = false; self.leaving = false; self.exploded = false
        }
    }

    /// Whether the canvas's last frame shows the scene as it is now.
    var canvasFrameIsCurrent: Bool { lastFrame?.document == rendered }
    /// The scene the canvas's last frame shows (another platform's until its first frame comes).
    var lastFrameDocument: SceneDocument? { lastFrame?.document }
    /// When the canvas's last frame was asked for, and when the latest one was (`RenderEngine.lastScheduledAt`).
    var lastFrameRequestedAt: Double { lastFrame?.requestedAt ?? 0 }
    var lastScheduledAt: Double { engine.lastScheduledAt }

    /// The preview grid in place of the canvas (PreviewGrid.swift): the icon in each appearance and at its point sizes.
    /// The canvas does not render meanwhile.
    /// Publish visibility only to the preview, its controls and the movie bar.
    /// Invalidating the whole editor here also lays out the sidebar and inspector.
    let previewVisibility = Snapshot(false)
    var previewGrid: Bool {
        get { previewVisibility.value }
        set {
            guard newValue != previewGrid else { return }
            previewVisibility.update(newValue)
            if !newValue {
                if !canvasFrameIsCurrent { render() }
                previewBar.update(false)
            }
            canvasSink?()
            syncPanels()
        }
    }
    /// The preview's bar at the top: it materializes as the preview comes and goes as the preview starts leaving (not
    /// once the boards have flown back).
    let previewBar = Snapshot(false)
    /// The preview flying back into the canvas: the canvas renders again from the start of it (while the preview is
    /// up it does not; an appearance chosen there came back as the old frame, then jumped to the new one).
    private(set) var previewLeaving = false
    static let previewBarMotion = Animation.smooth(duration: 0.4)
    let previewSettings = PreviewSettings()
    weak var previewCanvas: PreviewCanvasNSView?                // while the preview is up
    /// The preview's renderer and its engines, kept between visits: the system's finaliser keeps every layer bitmap it is
    /// handed, so new engines each time would pile up new bitmaps.
    let previewRenderer = PreviewTileRenderer()
    /// The exploded view's renderer, kept between visits for the same reason: a new one each time made its planes'
    /// engines, layer bitmaps and test backdrops again, and the renderer kept every copy (a few minutes of going in and
    /// out and zooming held about 1.5 GB of test backdrops alone).
    lazy var explodedRenderer = ExplodedRenderer()
    var previewSink: (() -> Void)?                               // the preview grid: the document changed
    var leavePreview: ((@escaping () -> Void) -> Void)?          // the grid's leave animation, then the canvas
    /// Where the canvas shows the icon (view points, top-left origin): the grid's tiles leave from it and return to it.
    var canvasIconRect = CGRect.zero
    /// The sidebar row under the pointer: the canvas outlines that item, as Icon Composer's. Not published (only the
    /// canvas draws it).
    var sidebarHover: Selection? { didSet { if sidebarHover != oldValue { canvasSink?() } } }
    func sidebarHover(_ item: Selection, _ hovering: Bool) {
        if hovering { sidebarHover = item } else if sidebarHover == item { sidebarHover = nil }
    }
    var canvasClearArea = CGRect.zero   // the part of the view between the toolbar and the sidebars

    // The toolbar's zoom menu and View ▸ Zoom In, Zoom Out, Zoom to Fit: the preview's camera while it is up (its own
    // zoom menu went into the toolbar's), else the canvas's.
    private var previewCamera: ((PreviewCommand) -> Void)? { previewGrid ? previewSettings.command : nil }
    func zoomIn() { if let c = previewCamera { c(.zoomIn) } else { zoom = (zoom ?? fitScale) * 1.25 } }
    func zoomOut() { if let c = previewCamera { c(.zoomOut) } else { zoom = (zoom ?? fitScale) / 1.25 } }
    func zoomToFit() { if let c = previewCamera { c(.fit) } else { zoom = nil } }
    func zoom(to z: Double) { if let c = previewCamera { c(.zoomTo(z)) } else { zoom = z } }

    func togglePreviewGrid() {
        guard previewGrid || isIcon else { return }   // point sizes and appearances are an icon's
        // (The preview opens on each device's largest size in the large place.)
        if previewGrid, let leave = leavePreview {
            withAnimation(Self.previewBarMotion) { previewBar.update(false) }
            if !previewLeaving { previewLeaving = true; if !canvasFrameIsCurrent { render() } }
            leave { [weak self] in self?.previewLeaving = false; self?.previewGrid = false; self?.previewSettings.hero = nil }
        } else if previewGrid {
            withAnimation(Self.previewBarMotion) { previewBar.update(false) }
            previewGrid = false
            previewSettings.hero = nil
        } else {
            if exploded { exploded = false }
            previewGrid = true
            // The bar has its own transaction. Let it lay out before the first spring tick.
            withAnimation(Self.previewBarMotion) { previewBar.update(true) }
        }
    }
    // Arrange menu and the grid control (view settings, kept between launches; not part of the scene)
    var showGrid = UserDefaults.standard.bool(forKey: "showGrid") {
        didSet { UserDefaults.standard.set(showGrid, forKey: "showGrid"); canvasSink?(); syncPanels() }
    }
    var gridStyle = GridStyle(rawValue: UserDefaults.standard.string(forKey: "gridStyle") ?? "") ?? .dark {
        didSet { UserDefaults.standard.set(gridStyle.rawValue, forKey: "gridStyle"); canvasSink?(); syncPanels() }
    }
    /// View ▸ Glass Maps (for this session; the canvas runs `vitro maps` while it is on).
    var glassMaps = GlassMapsView.off {
        didSet { canvasSink?(); syncPanels() }
    }
    var snapToGuides = UserDefaults.standard.object(forKey: "snapToGuides") as? Bool ?? true {
        didSet { UserDefaults.standard.set(snapToGuides, forKey: "snapToGuides"); syncPanels() }
    }
    var copiedStyle: CopiedStyle?

    // Panel snapshots (see PanelState.swift)
    let toolbarState = Snapshot(ToolbarState())
    let stripIcons = StripIcons()   // the bottom switches' icon renders
    var stripMono = Appearance.clear   // the Mono switch's appearance while another one is shown
    let lightAngleState = Snapshot(LightState())
    let renderState = Snapshot(RenderState())
    let commandState = Snapshot(CommandState())
    let sidebarState = Snapshot(SidebarState())
    let inspectorState = Snapshot(InspectorContent.none)

    let engine = RenderEngine()
    /// Renders Vitro's effects for a .icon's save (Residual.swift): its own, so the live preview's bitmaps stay put.
    private lazy var bakeEngine = RenderEngine()
    private var bakeWarned = Set<URL>()
    let stats = FrameStats()
    var frameSink: ((RenderedFrame?) -> Void)?   // the canvas view (layer contents: IOSurface or CGImage); frames bypass SwiftUI
    var canvasSink: (() -> Void)?           // the canvas view; overlays follow every change
    private(set) var shownFrames = 0
    private(set) var crossingMarkers: [CrossingMarker] = []   // from the latest frame
    private(set) var renderScale = 1.0     // output pixels per canvas unit, chosen from the displayed size
    private var lastFrameTime = 0.0
    private(set) var lastFrame: RenderedFrame?
    /// The whole frame the canvas shows under a part of it (`RenderedFrame.region`): the last whole frame, or a base frame.
    private var baseFrame: RenderedFrame?
    var lastFrameImage: CGImage? { lastFrame?.region == nil ? lastFrame?.image : baseFrame?.image }   // self-test
    var lastFrameSurface: IOSurface? { lastFrame?.region == nil ? lastFrame?.surface : baseFrame?.surface }
    private var lastPanelNotice = 0.0
    private var panelNoticeScheduled = false

    /// Memory pressure from the system: the 3D view's planes go now if it is not up (see `releaseExplodedPlanes`).
    private var pressure: DispatchSourceMemoryPressure?

    // Linked files (LinkedFiles.swift): the watch, each file's date and size when last looked at, and per layer why it
    // does not follow its file now.
    var linkTimer: Timer?
    var linkSeen: [String: String] = [:]
    var linkProblems: [UUID: String] = [:] { didSet { linkProblemsState.update(linkProblems) } }
    let linkProblemsState = Snapshot([UUID: String]())   // the inspector's Linked row observes it

    init() {
        problem = GRRenderer.loadProblem()
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in self?.releaseExplodedPlanes(after: 0) }
        source.activate()
        pressure = source
        engine.onFrame = { [weak self] frame in self?.received(frame) }
        video.frameChanged = { [weak self] in self?.render() }
        video.stateChanged = { [weak self] in self?.playbackChanged() }
        backdropVideo.frameChanged = { [weak self] in self?.backdropFrame() }
        backdropVideo.stateChanged = { [weak self] in self?.playbackChanged() }
        // The Mac's Liquid Glass slider moved while Vitro was behind: glass following it renders again. Renamed in Finder
        // meanwhile, the document follows its file.
        diffusionObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.followMovedFile()
                guard GlassDiffusion.refresh(), let self else { return }
                self.render()
                self.canvasSink?()
                self.notifyPanels()
            }
        }
        expanded = Set(document.groups.map(\.id))
        selection = document.groups.last?.layers.last.map { .layer($0.id) }
        refreshBackdrop()
        syncPanels()
        renderFull()
        watchLinks()   // LinkedFiles.swift
    }

    /// The document inspector's Platforms: what the icon is made for, one undo step. At least one stays on.
    func setPlatforms(squares: SquarePlatforms?, watch: Bool) {
        guard squares != nil || watch else { return }
        var d = document
        IconFile.setPlatforms(&d, squares: squares, watch: watch)
        document = d
    }

    func syncPanels() {
        let d = document
        // Items that left the document leave the selection (deleted, undone, another document).
        let kept = alsoSelected.filter { d.contains($0) }
        if kept != alsoSelected { alsoSelected = kept; return }   // (its didSet comes back here)
        toolbarState.update(ToolbarState(generation: d.generation, showGrid: showGrid, gridStyle: gridStyle, canvas: d.canvas, appearance: d.appearance, tint: d.tint,
                                         platform: d.platform, platforms: IconFile.platforms(of: d), squares: IconFile.squares(of: d), rightToLeft: d.rightToLeft == true,
                                         canPreviewRightToLeft: d.anythingMirrors))
        lightAngleState.update(LightState(angle: d.lightAngle, generation: d.generation))
        renderState.update(RenderState(lightAngle: d.lightAngle, lightIntensity: d.lightIntensity, generation: d.generation,
                                       refractionFrom27: d.refractionFrom27 == true, uses26: d.uses26, refracts26: d.refracts26, steps: d.steps, showStats: showStats,
                                       canvas: d.canvas, icon: d.icon != nil, mirrorAssets: d.mirrorAssets, displayP3: d.svgDisplayP3 == true,
                                       glassMaps: glassMaps))
        let fitGroups = canFitToFourGroups
        commandState.update(CommandState(canUndo: canUndo, canRedo: canRedo, canDelete: canDelete,
                                         inspectorVisible: inspectorVisible,
                                         canCopyStyle: canCopyStyle, canPasteStyle: canPasteStyle, canAlign: canAlign,
                                         canDistribute: canDistribute, canFitToGrid: canFitToGrid, canRotate: canRotate, canSplit: canSplit, canMerge: canMerge, canCombine: canCombine, canConvertText: canConvertTextToShape, canTransform: canFreeTransform, transforming: freeTransforming, canFitToFourGroups: fitGroups, showGrid: showGrid, snapToGuides: snapToGuides, exploded: exploded,
                                         previewGrid: previewGrid, isIcon: isIcon, bakeEffects: d.bakeEffects == true,
                                         rightToLeft: d.rightToLeft == true, canPreviewRightToLeft: d.anythingMirrors,
                                         sidebarVisible: columnVisibility != .detailOnly, generation: d.generation, canSelectParent: canSelectParent,
                                         hasVideo: playback.path != nil, videoPlaying: playback.playing, sceneVideo: video.path != nil,
                                         glassMaps: glassMaps))
        sidebarState.update(SidebarState(d, title: title, tooManyGroups: fitGroups))
        inspectorState.update(inspectorContent(d))
        if exportWindowOpen { if isIcon { exportDocument.update(d) } else { ExportWindow.window?.close() } }   // (an icon's alone)
        if d.appearance.isMono { stripMono = d.appearance }
        stripIcons.update(d, mono: stripMono, backdrop: backdropColor.cgColor)
    }

    private func inspectorContent(_ d: SceneDocument) -> InspectorContent {
        if isMultiSelection {
            let layers = selectedLayerIDs.compactMap { id in d.indices(ofLayer: id).map { d.groups[$0.group].layers[$0.layer] } }
            let groups = selectedGroupIDs.compactMap { id in d.groupIndex(id).map { gi -> GroupModel in var g = d.groups[gi]; g.layers = []; return g } }
            if groups.isEmpty, let first = layers.first, let (gi, _) = d.indices(ofLayer: first.id) {
                return .layers(layers, mirrors: d.groups[gi].mirror ?? d.mirrorAssets ?? false, icon: d.icon != nil)
            }
            if layers.isEmpty, !groups.isEmpty {
                return .groups(groups, generation: groups.first.map { d.refractionGeneration(of: $0) } ?? d.refractionGeneration, mono: d.appearance.isMono, mirrors: d.mirrorAssets ?? false, icon: d.icon != nil)
            }
            if !layers.isEmpty || !groups.isEmpty { return .items(layers: layers, groups: groups, icon: d.icon != nil) }
        }
        switch selection {
        case .canvas: return .canvas(d.background, d.variants)
        case .group(let id):
            guard let gi = d.groupIndex(id) else { return .none }
            var g = d.groups[gi]
            g.layers = []
            return .group(g, generation: d.refractionGeneration(of: g), mono: d.appearance.isMono,   // only its refraction row reads it
                          mirrors: d.mirrorAssets ?? false, icon: d.icon != nil)
        case .layer(let id):
            guard let (gi, li) = d.indices(ofLayer: id) else { return .none }
            return .layer(d.groups[gi].layers[li], mirrors: d.groups[gi].mirror ?? d.mirrorAssets ?? false, icon: d.icon != nil)
        case nil: return .canvas(d.background, d.variants)   // nothing selected: the icon's own, as Icon Composer's inspector
        }
    }

    /// Writes a group's own settings back without touching its layers (the inspector's copy has none).
    func updateGroupSettings(_ new: GroupModel) {
        guard let gi = document.groupIndex(new.id) else { return }
        var g = new
        g.layers = document.groups[gi].layers
        document.groups[gi] = g
    }

    func updateLayer(_ new: LayerModel) {
        if let (gi, li) = document.indices(ofLayer: new.id) { document.groups[gi].layers[li] = new }
    }

    /// Changes one property of a group in the current document. The inspector edits through these, so a row
    /// that SwiftUI skipped redrawing can never write back an older copy of the rest of the group.
    func editGroup(_ id: UUID, _ change: (inout GroupModel) -> Void) {
        if let gi = document.groupIndex(id) { change(&document.groups[gi]) }
    }

    func editLayer(_ id: UUID, _ change: (inout LayerModel) -> Void) {
        if let (gi, li) = document.indices(ofLayer: id) { change(&document.groups[gi].layers[li]) }
    }

    /// Sets what the canvas shows for `key` on the selected object (the inspector's enabled appearance row); the edit is
    /// routed to the value it is shown from, as every field edit (Variants.swift).
    func editStyle(_ key: String, _ value: StyleValue) {
        switch selection {
        case .canvas: if let k = SceneDocument.styleKey(key) { k.set(&document, value) }
        case .group: if let k = GroupModel.styleKey(key) { editGroups(selectedGroupIDs) { k.set(&$0, value) } }   // every selected group
        case .layer: if let k = LayerModel.styleKey(key) { editLayers(selectedLayerIDs) { k.set(&$0, value) } }
        case nil: break
        }
    }

    /// One change to several groups or layers (the selection's), in one edit.
    func editGroups(_ ids: [UUID], _ change: (inout GroupModel) -> Void) {
        var doc = document
        for id in ids { if let gi = doc.groupIndex(id) { change(&doc.groups[gi]) } }
        document = doc
    }

    func editLayers(_ ids: [UUID], _ change: (inout LayerModel) -> Void) {
        var doc = document
        for id in ids { if let (gi, li) = doc.indices(ofLayer: id) { change(&doc.groups[gi].layers[li]) } }
        document = doc
    }

    /// Icon Composer's Remove Variation: `variant` goes back to the base value of `key` for the selected object.
    func removeVariant(_ key: String, _ variant: String) {
        let shown = document.chain
        switch selection {
        case .canvas: document.removeVariant(key, variant, shown: shown)
        case .group(let id): editGroup(id) { $0.removeVariant(key, variant, shown: shown) }
        case .layer(let id): editLayer(id) { $0.removeVariant(key, variant, shown: shown) }
        case nil: break
        }
    }

    /// The window title: the scene file's name, like a document window.
    var title: String { fileURL?.deletingPathExtension().lastPathComponent ?? untitledName ?? "Untitled" }

    /// The open file was renamed or moved: an icon's pictures went with it.
    func fileMoved(to url: URL) {
        guard let old = fileURL, old != url else { fileURL = url; return }
        if isIcon {
            let from = old.path + "/", to = url.path + "/"
            repoint { $0.hasPrefix(from) ? to + $0.dropFirst(from.count) : $0 }
        }
        fileURL = url
    }

    /// Follows the open file when it was renamed or moved in Finder (not into the Trash).
    func followMovedFile() {
        guard let url = fileURL, !FileManager.default.fileExists(atPath: url.path), let now = openFile?.url, now != url,
              now.pathExtension.lowercased() == url.pathExtension.lowercased(), !now.path.contains("/.Trash") else { return }
        fileMoved(to: now)
    }

    /// The pictures' paths changed, not the pictures: no edit, and nothing to undo. Undo steps follow.
    private func repoint(_ step: @escaping (String) -> String) {
        fileSteps.add(step)
        var doc = document
        doc.mapFiles(step)
        show(doc)
        if var base = undoBase { base.mapFiles(step); undoBase = base }
    }

    private func show(_ doc: SceneDocument) {
        guard doc != document else { return }
        applyingUndo = true
        document = doc
        applyingUndo = false
        refreshEdited()
    }

    /// The open file, and what it said when it was last opened or saved here.
    private var openFile: OpenFile?
    private var fileStamp: String?
    /// Missing pictures the user chose to save without: asked about once.
    private var acceptedMissing = Set<String>()
    private var fileSteps = FileSteps()
    /// Answers what a save asks (`ask`), for tests.
    var answerSaving: ((SaveQuestion) -> SaveAnswer)?

    /// The window's title: the file's name with its extension, as Icon Composer's window shows it ("Maps.icon").
    var windowTitle: String { fileURL?.lastPathComponent ?? title }
    /// The name an imported icon is saved under first (its app's name).
    @Published private(set) var untitledName: String? { didSet { syncPanels() } }

    // MARK: Rendering

    /// Every change renders at once, at the screen's resolution (Auto) or the chosen one, with `reduceWhileDragging`
    /// at half of that, followed by one frame at the render scale 150 ms after the last change.
    ///
    /// Auto renders still frames at the step above the screen's pixels (`updateRenderScale`), so small zooms do not
    /// rasterize everything again. Frames while something changes (a layer dragged, a slider, a pan over a picture)
    /// are rendered at the screen's own pixels instead, in their own cache slot: the renderer's time goes with the
    /// pixels (Maps at 1536 px 19.5 ms, at 1430 15.6), and what the screen shows is the same pixels it would have
    /// shown scaled down. Dragging a layer: 42 → 50 fps (Default).
    func render() {
        guard problem == nil else { return }
        if exploded && !leaving { explodedSink?(); return }
        if previewGrid && !previewLeaving { previewSink?(); return }
        let screen = (displayScale * 100).rounded(.up) / 100   // (steady while dragging: the same layer bitmaps every frame)
        let atScreen = previewResolution == 0 && screen < renderScale
        let full = atScreen ? screen : renderScale
        let interactive = reduceWhileDragging ? max(0.125, min(full, renderScale / 2)) : full
        lastInteractiveWidth = (document.previewCanvas.width * interactive).rounded()
        let previewed = withBlendPreview
        let scene = previewed.withoutSystemGlass, stack = previewed.stackParts(all: false)
        // Only the values of System Glass groups the canvas shows as system layers changed: the render would be the same.
        let part = tile(previewed)
        if scene.groups.count < document.groups.count, let last = lastSystemGlassRender, last.scene == scene, last.stack == stack,
           last.scale == interactive, last.part == part { return }
        guard readyForStack(stack) else { return }
        lastSystemGlassRender = scene.groups.count < document.groups.count ? (scene, stack, interactive, part) : nil
        shownPart = part
        engine.schedule(stack.isEmpty ? scene : previewed, scale: interactive, slot: atScreen && interactive == screen ? 2 : 0, stack: stack,
                        region: part.map { Self.pixels($0, interactive) })
        refine?.cancel()
        refine = nil
        guard interactive < renderScale else { return }   // the frame is already the still frame
        let work = DispatchWorkItem { [weak self] in self?.renderFull() }
        refine = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// A blend mode shown on the canvas but not set: the Blend Mode menu's highlighted item, as Icon Composer previews
    /// it while the pointer moves over the menu (`BlendMenuPreview`). Not an edit, no undo.
    var blendPreview: BlendMode? {
        didSet { guard blendPreview != oldValue else { return }; render(); canvasSink?() }
    }

    /// What the canvas renders: the document, with the blend mode being previewed on the selection.
    /// A System Glass preset shown on the canvas for these groups while the pointer is over it in the preset menu
    /// (SystemGlassPresetMenu): not an edit, no undo; only the system layers change, nothing renders.
    var systemGlassPreview: (groups: [UUID], preset: String)? { didSet { canvasSink?() } }

    private var lastSystemGlassRender: (scene: SceneDocument, stack: [StackPart], scale: Double, part: CGRect?)?
    private var simObserver: NSObjectProtocol?

    /// What a stack's System Glass parts need before the render queue draws them: the system's presets (loaded, then
    /// rendered again), an iOS preset's simulator (started; when it is ready, or fails, the parts are drawn again: the
    /// macOS preset of the same name draws meanwhile).
    private func readyForStack(_ stack: [StackPart]) -> Bool {
        let systems = stack.compactMap { part -> GroupModel? in if case .system(let d) = part { d.groups.first } else { nil } }
        guard !systems.isEmpty else { return true }
        return MainActor.assumeIsolated { readyForSystems(systems) }
    }
    @MainActor private func readyForSystems(_ systems: [GroupModel]) -> Bool {
        let presets = SystemGlassPresets.shared
        if presets.presets.isEmpty {
            presets.load { [weak self] in self?.render() }
            return false
        }
        for g in systems where SimGlassID.isIOS(g.glassSettings.preset) {
            _ = SimGlass.client(for: g.glassSettings)
            if simObserver == nil {
                let refresh: @MainActor @Sendable () -> Void = { [weak self] in
                    guard let self else { return }
                    self.engine.forgetStack()
                    self.lastSystemGlassRender = nil
                    self.render()
                }
                simObserver = NotificationCenter.default.addObserver(forName: SimGlassClient.changed, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { refresh() }
                }
            }
        }
        return true
    }

    /// System Glass groups are system layers on the canvas (SystemGlass.swift), not in the render.
    var rendered: SceneDocument { withBlendPreview.withoutSystemGlass }

    private var withBlendPreview: SceneDocument {
        var d = document
        // System Glass following the Mac's Liquid Glass slider: its setting now, so a new one is a change to render.
        for gi in d.groups.indices where d.groups[gi].systemGlass != nil && d.groups[gi].systemGlass?.diffusion == nil {
            d.groups[gi].systemGlass?.diffusion = GlassDiffusion.system
        }
        // The movie's frame the player shows (a key of its own for the render caches: each frame renders anew).
        if d.background.kind == .video, video.path != nil, video.path == d.background.videoPath { d.background.videoTime = video.frameTime }
        guard let mode = blendPreview else { return d }
        switch selection {
        case .layer(let id): if let (gi, li) = d.indices(ofLayer: id) { d.groups[gi].layers[li].blendMode = mode }
        case .group(let id): if let gi = d.groupIndex(id) { d.groups[gi].blendMode = mode }
        default: break
        }
        return d
    }

    /// The backdrop moved under a Clear or Tinted icon (a pan over a picture or a checkerboard fixed to the view, the
    /// zoom unchanged): rendered as any change, at the screen's resolution while it moves (33 → 51 fps panning over a
    /// wallpaper), the still frame after.
    func renderBackdropMove() { render() }

    private func renderFull() {
        guard problem == nil, !exploded, !previewGrid else { return }
        refine?.cancel()
        refine = nil
        let previewed = withBlendPreview
        let stack = previewed.stackParts(all: false)
        guard readyForStack(stack) else { return }
        let part = tile(previewed)
        shownPart = part
        engine.schedule(stack.isEmpty ? previewed.withoutSystemGlass : previewed, scale: renderScale, stack: stack,
                        region: part.map { Self.pixels($0, renderScale) })   // the still frame, after a drag drawn at reduced resolution
    }

    // MARK: Zoomed in: the part of the canvas shown

    /// The part of the canvas the view shows (canvas units; nil: all of it), reported by the canvas.
    private var visibleCanvas: CGRect?
    /// The part of the canvas the latest frame asked for covers (canvas units; nil: all of it).
    private var shownPart: CGRect?
    private var baseWork: DispatchWorkItem?
    /// VITRO_WHOLECANVAS=1: zoomed in, the whole canvas renders still (to compare).
    private static let wholeCanvas = LaunchEnvironment.values["VITRO_WHOLECANVAS"] != nil
    /// Canvas units around what the view shows: the effects of glass just outside it, and room to pan before the next part.
    static let tileMargin = 128.0

    /// Called by the canvas with the part of the canvas it shows. Panned or zoomed out past the part rendered: render again.
    func setVisibleCanvas(_ r: CGRect?) {
        guard r != visibleCanvas else { return }
        visibleCanvas = r
        guard let shown = shownPart else { return }   // all of it rendered
        if let r, shown.contains(r) { return }
        render()
    }

    /// What a scene renders zoomed in (canvas units): the part the view shows and `tileMargin` around it, grown to every
    /// glass shape it touches, whole (a shape cut by the part renders otherwise: gen 27's rim, the iOS helper's piece;
    /// and the parts below give its glass nothing outside the part to refract). The renderer still sizes the effects
    /// by the whole canvas (`RenderEngine.region`). nil: all of it, when the part would be most of it anyway.
    private func tile(_ d: SceneDocument) -> CGRect? {
        guard !Self.wholeCanvas, d.icon == nil, let v = visibleCanvas, GRRenderer.canRenderRegion else { return nil }
        let r = d.glassCovering(v.insetBy(dx: -Self.tileMargin, dy: -Self.tileMargin), reach: Self.tileMargin)
        return r.width * r.height < 0.75 * d.canvasWidth * d.canvasHeight ? r : nil
    }

    private static func pixels(_ r: CGRect, _ scale: Double) -> CGRect {
        CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale)
    }

    /// A part shown: once the scene rests, the whole canvas at half the resolution, if the one under the part is of
    /// another scene, for the canvas to show around the part while it pans (until the next part comes).
    private func scheduleBase() {
        baseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, problem == nil, !exploded, !previewGrid, let shown = lastFrame, shown.region != nil,
                  baseFrame?.document != shown.document, engine.isIdle else { return }
            let previewed = withBlendPreview
            let stack = previewed.stackParts(all: false)
            guard readyForStack(stack) else { return }
            engine.schedule(stack.isEmpty ? previewed.withoutSystemGlass : previewed, scale: max(0.25, renderScale / 2), stack: stack, base: true)
        }
        baseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private var refine: DispatchWorkItem?
    private var lastInteractiveWidth = Double.infinity   // pixel width of interactive frames, to tell refines apart

    private var displayScale = 1.0   // screen pixels per canvas unit, reported by the canvas

    /// Called by the canvas with the screen pixels per canvas unit.
    func setDisplayScale(_ k: Double) {
        guard abs(k - displayScale) > 0.001 else { return }
        displayScale = k
        if previewResolution == 0 { updateRenderScale() }
    }

    /// Auto renders at the next step up from the on-screen size (capped at 4K pixels) so small zoom changes do
    /// not re-rasterize; a fixed preview resolution is a fraction of the canvas, capped at the renderer's limit.
    private func updateRenderScale() {
        var chosen: Double
        if previewResolution > 0 {
            chosen = previewResolution
            let longest = max(document.previewCanvas.width, document.previewCanvas.height)
            if longest * chosen > 12288 { chosen = 12288 / longest }
        } else {
            let steps = [0.25, 0.375, 0.5, 0.75, 1, 1.5, 2]
            let maxPixels = 3840.0 * 2160
            chosen = steps.first { $0 >= displayScale * 0.98 } ?? 2
            while chosen > 0.25, document.previewCanvas.width * document.previewCanvas.height * chosen * chosen > maxPixels {
                chosen = steps.last { $0 < chosen } ?? 0.25
            }
        }
        guard chosen != renderScale else { return }
        renderScale = chosen
        render()   // a frame at the new resolution
        canvasSink?()
    }

    /// Self-test only: per-frame timings (ms) — queue wait, render, main-thread delivery, end to end.
    var latencyLog: [(wait: Double, render: Double, deliver: Double, total: Double)]?
    private let frameLog = LaunchEnvironment.values["VITRO_FRAMELOG"] != nil   // each frame as it arrives

    private func received(_ frame: RenderedFrame) {
        let receivedAt = CFAbsoluteTimeGetCurrent()
        latencyLog?.append(((frame.startedAt - frame.requestedAt) * 1000, (frame.finishedAt - frame.startedAt) * 1000,
                            (receivedAt - frame.finishedAt) * 1000, (receivedAt - frame.requestedAt) * 1000))
        if frame.base {   // under the part shown (`scheduleBase`)
            baseFrame = frame
            frameSink?(frame)
            return
        }
        lastFrame = frame
        if frame.region == nil { baseFrame = frame; baseWork?.cancel() } else { scheduleBase() }
        crossingMarkers = frame.crossings
        frameSink?(frame)
        if leaveWaits, frame.document == rendered { leaveWaits = false; leaving = false; exploded = false }
        if frameLog, let d = frame.document {
            print(String(format: "frame %.3f %@ %@ %.0f×%.0f · %.0f ms after the request (queue %.1f, render %.1f, to main %.1f)",
                         receivedAt.truncatingRemainder(dividingBy: 1000), "\(d.appearance)", "\(d.platform)",
                         frame.pixelSize.width, frame.pixelSize.height, (receivedAt - frame.requestedAt) * 1000,
                         (frame.startedAt - frame.requestedAt) * 1000, (frame.finishedAt - frame.startedAt) * 1000,
                         (receivedAt - frame.finishedAt) * 1000)); fflush(stdout)
        }
        let now = frame.finishedAt
        let still = frame.pixelSize.width > lastInteractiveWidth || frame.supersample > 1   // the refine after a pause
        if still, lastFrameTime > 0 {
            // The full-resolution frame after a pause: not part of the interactive rate.
        } else if lastFrameTime > 0, now - lastFrameTime < 0.2, now > lastFrameTime {   // continuous: ≥ 5 fps
            let instant = 1 / (now - lastFrameTime)
            stats.fps = stats.fps == 0 ? instant : stats.fps * 0.8 + 0.2 * instant
        } else {
            stats.fps = 0   // first frame after a pause: no rate to report yet
        }
        if !still || lastFrameTime == 0 { lastFrameTime = now }
        stats.pixelSize = frame.pixelSize
        stats.finalizeMs = frame.finalizeMs
        stats.renderMs = frame.renderMs
        stats.supersample = frame.supersample
        shownFrames += 1
        canvasSink?()
    }

    func resendFrame() {
        if lastFrame?.region != nil, let baseFrame { frameSink?(baseFrame) }
        frameSink?(lastFrame)
    }

    private func notifyPanels() {
        let interval = 1.0 / 20
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastPanelNotice >= interval {
            lastPanelNotice = now
            syncPanels()
        } else if !panelNoticeScheduled {
            panelNoticeScheduled = true   // trailing notice so the panels end on the final value
            DispatchQueue.main.asyncAfter(deadline: .now() + interval - (now - lastPanelNotice)) { [weak self] in
                guard let self else { return }
                self.panelNoticeScheduled = false
                self.lastPanelNotice = CFAbsoluteTimeGetCurrent()
                self.syncPanels()
            }
        }
    }

    // MARK: Undo
    // A burst of changes (a drag, a slider move) becomes one undo step: it closes after 0.5 s without changes.

    let undoManager = UndoManager()
    private var undoBase: SceneDocument?
    // Edited as a document's change count (NSDocument's, as Icon Composer's): each undo step counts one, undoing it
    // takes it back, so undoing to the state last opened or saved clears "Edited". A new step after undoing past
    // that state makes it unreachable.
    private var changeCount = 0
    private var savedChangeCount: Int? = 0
    private func refreshEdited() {
        let edited = undoBase != nil || changeCount != savedChangeCount
        if edited != isEdited { isEdited = edited }
    }
    private func markSaved() {
        savedChangeCount = changeCount
        refreshEdited()
    }
    private var undoCommit: DispatchWorkItem?
    private var applyingUndo = false

    private func recordUndo(from old: SceneDocument) {
        guard !applyingUndo else { return }
        if undoBase == nil { undoBase = old }
        undoCommit?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.commitUndo() }
        undoCommit = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Ends the current undo step now (changes within 0.5 s of each other otherwise undo together).
    func commitUndo() {
        undoCommit?.cancel()
        undoCommit = nil
        guard let base = undoBase else { return }
        undoBase = nil
        if let saved = savedChangeCount, saved > changeCount { savedChangeCount = nil }
        changeCount += 1
        registerRestore(base)
        refreshEdited()
        syncPanels()
    }

    private func registerRestore(_ state: SceneDocument) {
        fileSteps.need(state)
        let step = fileSteps.count
        undoManager.registerUndo(withTarget: self) { store in
            let current = store.document
            store.changeCount += store.undoManager.isUndoing ? -1 : 1
            store.applyingUndo = true
            var restored = store.fileSteps.current(state, from: step)
            restored.takePreview(from: current)   // undo leaves the appearance, generation, light… as they are
            restored.fitPlatform()                 // …but not a platform the icon is no longer made for
            store.document = restored
            store.applyingUndo = false
            store.registerRestore(current)
            store.validateSelection()
            store.refreshEdited()
        }
    }

    func undo() { commitUndo(); undoManager.undo(); syncPanels() }
    func redo() { undoManager.redo(); syncPanels() }
    var canUndo: Bool { undoBase != nil || undoManager.canUndo }
    var canRedo: Bool { undoManager.canRedo }

    private func validateSelection() {
        switch selection {
        case .group(let id) where document.groupIndex(id) == nil: selection = nil
        case .layer(let id) where document.indices(ofLayer: id) == nil: selection = nil
        default: break
        }
    }

    // MARK: Selection helpers

    var selectedLayerIndices: (group: Int, layer: Int)? {
        if case .layer(let id) = selection { return document.indices(ofLayer: id) }
        return nil
    }

    var selectedGroupIndex: Int? {
        switch selection {
        case .group(let id): document.groupIndex(id)
        case .layer(let id): document.indices(ofLayer: id)?.group
        default: nil
        }
    }

    // MARK: Editing

    var center: (x: Double, y: Double) { (document.canvasWidth / 2, document.canvasHeight / 2) }

    /// Adds a layer to the selected group, or to a new group when nothing (or the canvas) is selected.
    func insert(_ layer: LayerModel, groupName: String) {
        if let gi = selectedGroupIndex {
            document.groups[gi].layers.append(layer)
        } else {
            let group = GroupModel(name: groupName, layers: [layer])
            document.groups.append(group)
            expanded.insert(group.id)
        }
        selection = .layer(layer.id)
    }

    func addGroup() {
        let group = GroupModel(name: "Group")
        document.groups.append(group)
        expanded.insert(group.id)
        selection = .group(group.id)
    }

    /// A concentric ring along the icon's edge (its own, for the platform shown).
    func addConcentricRing() { insert(document.newRing(circle: document.platform == .watch), groupName: "Ring") }

    /// A blueprint grid on the icon's edge for the platform shown.
    func addBlueprintGrid() { insert(document.newGrid(circle: document.platform == .watch), groupName: "Grid") }

    func addText() { insert(document.newText(), groupName: "Text") }

    func addImage() {
        guard let url = chooseImage() else { return }
        addImage(url)
    }

    func addImage(_ url: URL) {
        if url.pathExtension.lowercased() == "svg" { importSVG(url); return }
        let name = url.deletingPathExtension().lastPathComponent
        insert(document.imageLayer(url.path, name: name, icon: document.icon != nil), groupName: name)
    }

    /// One vector layer per SVG element, into the selected group or a new one named after the file.
    func importSVG(_ url: URL) {
        do {
            let (layers, style) = try document.vectorLayers(url, icon: document.icon != nil)   // in an icon, its own size
            guard !layers.isEmpty else { return }
            let name = url.deletingPathExtension().lastPathComponent
            if let gi = selectedGroupIndex {
                document.groups[gi].layers += layers
            } else {
                var group = GroupModel(name: name, layers: layers)
                group.crossings = style
                document.groups.append(group)
                expanded.insert(group.id)
            }
            selection = .layer(layers.last!.id)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// Clicking a crossing's dot: layer order → flipped → merged → layer order.
    func cycleCrossing(_ m: CrossingMarker) { document.cycleCrossing(m) }

    func setBackgroundImage(path: String) {
        document.background.kind = .image
        document.background.imagePath = path
    }

    /// The canvas background's movie (`BackgroundVideo`): each frame renders as it plays.
    let video = BackgroundVideo()
    /// While a scene opens: the time its movie was saved at.
    private var videoStart: Double?

    /// The movie's keys, in the document's window when no text is being typed and no sheet is up (a menu key
    /// equivalent without modifiers would take them from text fields too):
    ///   Space            Play / Pause
    ///   , and .          Previous / Next Frame (Shift: 10 frames)
    ///   Home, ⌥←         Go to Beginning
    ///   End, ⌥→          Go to End
    /// True: handled.
    /// A key that is also a View ▸ Playback item's key equivalent (no modifier).
    static func isPlaybackKey(_ e: NSEvent) -> Bool {
        e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty && [49, 43, 47, 115, 119].contains(e.keyCode)
    }

    func handleVideoKey(_ e: NSEvent, in window: NSWindow?) -> Bool {
        let video = playback
        guard video.path != nil, let window, window.attachedSheet == nil else { return false }
        if let r = window.firstResponder {
            if let t = r as? NSText, t.isEditable { return false }
            if r is NSButton || r is NSSegmentedControl { return false }   // (Full Keyboard Access: Space presses it)
        }
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (e.keyCode, mods) {
        case (49, []):
            if !e.isARepeat { video.toggle() }
        case (43, []), (43, .shift): video.step(by: mods.isEmpty ? -1 : -10)
        case (47, []), (47, .shift): video.step(by: mods.isEmpty ? 1 : 10)
        case (115, []), (123, .option): video.jump(toEnd: false)
        case (119, []), (124, .option): video.jump(toEnd: true)
        default: return false
        }
        return true
    }
    private var diffusionObserver: NSObjectProtocol?

    /// The player follows the background the canvas shows: loaded when it becomes a movie (another movie, or an
    /// appearance whose own background is one), dropped when it stops being one.
    private func followBackgroundVideo(from old: Fill) {
        let b = document.background
        guard b.kind != old.kind || b.videoPath != old.videoPath else { return }
        video.load(b.kind == .video ? b.videoPath : nil, at: videoStart)
    }

    /// A movie behind the scene, playing.
    func setBackgroundVideo(path: String) {
        var f = document.background
        f.kind = .video
        f.videoPath = path
        document.background = f
        video.load(path, play: true)
    }

    func chooseVideo() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie]
        return panel.runModal() == .OK ? panel.url : nil
    }

    var canDelete: Bool { selectedItems.contains { $0 != .canvas } }

    /// Removes every selected group and layer, in one edit.
    func deleteSelection() {
        let groups = Set(selectedGroupIDs), layers = Set(selectedLayerIDs)
        guard !groups.isEmpty || !layers.isEmpty else { return }
        var doc = document
        doc.remove(groups: groups, layers: layers)
        document = doc
        selection = nil
    }

    func duplicateSelection() {
        if isMultiSelection { duplicateAll(); return }
        switch selection {
        case .group(let id):
            var doc = document
            guard let copy = doc.duplicateGroup(id) else { return }
            document = doc
            expanded.insert(copy)
            selection = .group(copy)
        case .layer(let id):
            var doc = document
            guard let copy = doc.duplicateLayer(id, offset: 40) else { return }
            document = doc
            selection = .layer(copy)
        default:
            return
        }
    }

    enum Arrange { case forward, backward, front, back }

    /// Arrange menu: moves the selected group among groups, or the selected layer within its group.
    func arrange(_ how: Arrange) {
        func move<T>(_ array: inout [T], from i: Int) {
            let target: Int = switch how {
            case .forward: min(i + 1, array.count - 1)
            case .backward: max(i - 1, 0)
            case .front: array.count - 1
            case .back: 0
            }
            guard target != i else { return }
            let item = array.remove(at: i)
            array.insert(item, at: target)
        }
        switch selection {
        case .group(let id):
            if let gi = document.groupIndex(id) { move(&document.groups, from: gi) }
        case .layer(let id):
            if let (gi, li) = document.indices(ofLayer: id) { move(&document.groups[gi].layers, from: li) }
        default:
            break
        }
    }

    func setCanvas(width: Double, height: Double) {
        guard width >= 16, height >= 16, width <= 12288, height <= 12288 else { return }
        var doc = document
        let sx = width / doc.canvasWidth, sy = height / doc.canvasHeight
        doc.canvasWidth = width
        doc.canvasHeight = height
        for gi in doc.groups.indices {
            doc.groups[gi].x *= sx
            doc.groups[gi].y *= sy
            for li in doc.groups[gi].layers.indices {
                doc.groups[gi].layers[li].x *= sx
                doc.groups[gi].layers[li].y *= sy
            }
        }
        document = doc
    }

    // MARK: Files

    func chooseImage() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// The editor's window closing (its close button, File ▸ Close): unsaved changes are asked about first, as a
    /// document window's are, and the window that opens next (the Dock icon, File ▸ New) starts from the empty icon
    /// Vitro starts with, not the closed one. False when the question was cancelled (the window stays).
    func closeDocument() -> Bool {
        guard mayDiscardChanges("") else { return false }
        replace(with: Store.launchDocument(), url: nil, because: nil)
        selection = nil
        return true
    }

    /// What Vitro starts with: an empty icon, as File ▸ New Icon makes (Icon Composer starts so too). A test run
    /// (any `--` argument, or MultiCheck) keeps the starter scene its checks were written against.
    static func launchDocument() -> SceneDocument {
        let testing = CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") } || LaunchEnvironment.values["VITRO_MULTICHECK"] != nil
        return testing ? .starter() : IconFile.newDocument()
    }

    /// File ▸ New Icon: an empty Icon Composer icon, the 1024 pt canvas on System Light, saved as .icon.
    func newIcon() {
        replace(with: IconFile.newDocument(), url: nil, because: "A new icon replaces it.")
    }

    /// File ▸ New Scene: an empty canvas for glass over a picture or a movie, saved as a Vitro scene.
    func newScene() {
        replace(with: SceneDocument.newScene(), url: nil, because: "A new scene replaces it.")
    }

    /// Opens a Vitro scene (.json) or an Icon Composer icon (.icon).
    func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.iconComposer, .json]
        panel.treatsFilePackagesAsDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    func open(_ url: URL) {
        open(url, because: "Opening “\(url.deletingPathExtension().lastPathComponent)” replaces it.")
    }

    /// `because`: see `mayDiscardChanges`; nil doesn't ask.
    private func open(_ url: URL, because: String?) {
        do {
            let stamp = Self.contentStamp(of: url)
            let icon = url.pathExtension.lowercased() == "icon"
            var doc = icon ? try IconFile.read(url) : try JSONDecoder().decode(SceneDocument.self, from: Data(contentsOf: url))
            if !icon {
                SceneImages.find(&doc, of: url)
                let was = doc.platform
                doc.fitPlatform()   // (an icon with a design each for iOS and macOS, see `writeScene`)
                if doc.platform != was { doc.showCurrent() }
            }
            // The movie's place when it was saved: where it starts (the document itself never has one, see `write`).
            videoStart = doc.background.videoTime
            doc.background.videoTime = nil
            defer { videoStart = nil }
            if replace(with: doc, url: url, because: because) { fileStamp = stamp }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// File ▸ Import Icon from App…: a compiled Liquid Glass icon from a .app, an .ipa or an Assets.car, as a new untitled icon.
    func importIcon() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle] + ["ipa", "car"].compactMap { UTType(filenameExtension: $0) }
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.message = "Choose an app (.app or .ipa) or an asset catalog (Assets.car) to import its icon"
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importIcon(from: url)
    }

    /// `generation`: the design generation the icon's system draws in (a simulator runtime's: 26 for iOS 26), which the
    /// document is shown in; nil: from the file's place (inside a runtime), else 27.
    func importIcon(from url: URL, generation: Int? = nil) {
        do {
            let source = try IconImport.source(for: url)
            let names = try IconImport.stackNames(source.catalog)
            var name = source.iconName.flatMap { names.contains($0) ? $0 : nil } ?? (names.count == 1 ? names[0] : nil)
            if name == nil || names.count > 1 {
                if names.isEmpty {
                    name = source.iconName ?? "AppIcon"   // a flat icon from before Icon Composer, if there is one
                } else {
                    guard let picked = Self.pickStack(names, preferred: name, app: source.title) else { return }
                    name = picked
                }
            }
            let folder = IconImport.tempFolder.appendingPathComponent(UUID().uuidString)
            let title = names.count <= 1 || name == source.iconName ? source.title : source.title + " " + name!
            let result = try IconImport.makeIcon(catalog: source.catalog, name: name!, title: title, in: folder, iconFile: source.iconFile, watch: source.watch)
            var doc = try IconFile.read(result.url)
            // Drawn as its system draws it: an iOS 26 app's glass and highlights are 26's, not 27's.
            if let g = generation ?? SimRuntime.generation(ofPath: url.path) { doc.generation = g }
            guard replaceWithImport(doc, title: title) else { return }
            if !result.notes.isEmpty {
                let alert = NSAlert()
                alert.messageText = "Imported “\(title)”"
                alert.informativeText = result.notes.joined(separator: "\n")
                alert.runModal()
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// An imported icon as a new untitled document, saved under `title` first. False when the question about unsaved
    /// changes was cancelled (the document stays).
    @discardableResult
    func replaceWithImport(_ doc: SceneDocument, title: String) -> Bool {
        guard replace(with: doc, url: nil, because: "Importing “\(title)” replaces it.") else { return false }
        untitledName = title
        return true
    }

    /// Asked before unsaved changes go (the document replaced, Vitro quitting): Save, Don't Save or Cancel, as a Mac
    /// document asks. True to go on: nothing unsaved, Don't Save, or saved (not when the save panel was cancelled or
    /// the save failed). Self-tests and shots never ask (`asksAboutChanges`).
    func mayDiscardChanges(_ because: String) -> Bool {
        guard isEdited, asksAboutChanges else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("Do you want to save the changes you made to “%@”?", title)
        alert.informativeText = (because.isEmpty ? "" : L(because) + " ") + L("Your changes will be lost if you don’t save them.")
        alert.addButton(withTitle: L("Save"))
        alert.addButton(withTitle: L("Cancel")).keyEquivalent = "\u{1b}"
        let discard = alert.addButton(withTitle: L("Don’t Save"))
        discard.keyEquivalent = "d"
        discard.keyEquivalentModifierMask = .command
        if Self.answerChanges != nil {   // (--answerchanges, a test; a timer: the main queue may be busy running this)
            RunLoop.main.add(Timer(timeInterval: 0.3, repeats: false) { _ in MainActor.assumeIsolated { Self.answer(alert) } }, forMode: .modalPanel)
        }
        switch alert.runModal() {
        case .alertFirstButtonReturn: save(); return !isEdited
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }
    /// Off for self-tests and shots, which replace their documents without anyone to answer.
    var asksAboutChanges = true
    /// --answerchanges save|discard|cancel: the question answered by a click on that button (to test it).
    static var answerChanges: String?
    private static func answer(_ alert: NSAlert) {
        let title = ["save": "Save", "discard": "Don’t Save", "cancel": "Cancel"][answerChanges ?? ""] ?? ""
        print("asked: \(alert.messageText) — \(alert.informativeText) → \(title)"); fflush(stdout)
        alert.buttons.first { $0.title == title }?.performClick(nil)
    }

    /// Asks which of a catalog's icons to import (an app's alternate icons, or a catalog of several).
    private static func pickStack(_ names: [String], preferred: String?, app: String) -> String? {
        let alert = NSAlert()
        alert.messageText = L("Which icon from “%@”?", app)
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26))
        popup.addItems(withTitles: names)
        if let p = preferred, let i = names.firstIndex(of: p) { popup.selectItem(at: i) }
        alert.accessoryView = popup
        alert.addButton(withTitle: L("Import"))
        alert.addButton(withTitle: L("Cancel"))
        return alert.runModal() == .alertFirstButtonReturn ? popup.titleOfSelectedItem : nil
    }

    private var replacing = false
    /// How many times the document has been replaced (opened, imported): the icon browser closes after an import only
    /// when one happened (not when its question was cancelled or it failed).
    private(set) var replacements = 0

    @discardableResult
    private func replace(with doc: SceneDocument, url: URL?, because: String?) -> Bool {
        if let because { guard mayDiscardChanges(because) else { return false } }   // nil: already asked
        replacements += 1
        replacing = true
        document = doc
        replacing = false
        linkSeen = [:]   // its linked files are looked at afresh (LinkedFiles.swift)
        linkProblems = [:]
        // A new document starts its own undo history (Undo used to bring back the one before it).
        undoCommit?.cancel()
        undoCommit = nil
        undoBase = nil
        undoManager.removeAllActions()
        fileSteps = FileSteps()
        acceptedMissing = []
        fileStamp = nil
        openFile = url.flatMap(OpenFile.init)
        scopes = [:]
        expanded = Set(document.groups.map(\.id))
        selection = nil
        zoom = nil
        releaseExplodedPlanes(after: 0)   // (the old document's: none would be used again)
        fileURL = url
        untitledName = nil
        changeCount = 0
        markSaved()
        return true
    }

    var isIcon: Bool { fileURL.map { $0.pathExtension.lowercased() == "icon" } ?? (document.icon != nil) }

    /// Saves where the document came from; asks where the first time.
    func save() {
        followMovedFile()
        if let url = fileURL { write(to: url) } else { saveAs() }
    }

    /// File ▸ Save Vitro Effects into Icon: each save of the .icon also writes what Icon Composer cannot draw as a group
    /// of its own (Residual.swift).
    func setBakeEffects(_ on: Bool) {
        if on, !Residual.hasRoom(document) {
            let alert = NSAlert()
            alert.messageText = L("No Room for Vitro Effects")
            alert.informativeText = L("Vitro Effects need a group of their own, and the icon already has four, the most Xcode supports. Hide or merge a group first.")
            alert.runModal()
            return
        }
        document.bakeEffects = on ? true : nil
    }

    func saveAs() {
        let panel = NSSavePanel()
        let formats: [(title: String, type: UTType, ext: String)] = [("Icon Composer Icon", .iconComposer, "icon"), ("Vitro Scene", .json, "json")]
        var chosen = isIcon ? 0 : 1
        let base = title
        panel.allowedContentTypes = [formats[chosen].type]
        panel.nameFieldStringValue = base + "." + formats[chosen].ext
        let popup = NSPopUpButton()
        for f in formats { popup.addItem(withTitle: f.title) }
        popup.selectItem(at: chosen)
        let target = PopupTarget { [weak panel] index in
            chosen = index
            panel?.allowedContentTypes = [formats[index].type]
            let name = URL(fileURLWithPath: panel?.nameFieldStringValue ?? base).deletingPathExtension().lastPathComponent
            panel?.nameFieldStringValue = name + "." + formats[index].ext
        }
        popup.target = target
        popup.action = #selector(PopupTarget.changed(_:))
        let row = NSStackView(views: [NSTextField(labelWithString: "Format:"), popup])
        row.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
        panel.accessoryView = row
        guard panel.runModal() == .OK, let url = panel.url else { return }
        withExtendedLifetime(target) {}
        write(to: url)
    }

    /// Saves at `url`, whole or not at all: an error, or Cancel to a question, leaves the file there as it was.
    func write(to url: URL) {
        commitUndo()   // (its state's pictures are those from before the save)
        let own = url.standardizedFileURL == fileURL?.standardizedFileURL
        if own, let fileStamp, let now = Self.contentStamp(of: url), now != fileStamp {
            switch ask(.changedOnDisk) {
            case .saveAnyway: break
            case .revert: open(url, because: nil); return
            case .cancel: return
            }
        }
        do {
            guard url.pathExtension.lowercased() == "icon" ? try writeIcon(to: url, own: own) : try writeScene(to: url) else { return }
            fileURL = url
            openFile = OpenFile(url)
            fileStamp = Self.contentStamp(of: url)
            markSaved()
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// Whether to save although `names` are gone; asked once about the same pictures.
    private func mayLeaveOut(_ names: [String]) -> Bool {
        if Set(names).isSubset(of: acceptedMissing) { return true }
        guard ask(.missing(names)) == .saveAnyway else { return false }
        acceptedMissing.formUnion(names)
        return true
    }

    /// False when the user cancelled.
    private func writeIcon(to url: URL, own: Bool) throws -> Bool {
        var problem: String?, kept: [String: String] = [:]
        func save(refusingMissing: Bool) throws -> IconFile.Saved {
            // Saving over a different .icon replaces it (the save panel asked); our own is updated in place.
            try IconFile.write(document, to: url, existing: own ? .update : .trash, refusingMissing: refusingMissing) { package in
                if document.bakeEffects == true { problem = try Residual.bake(document, into: package, engine: bakeEngine).problem }
                kept = fileSteps.kept(from: url, before: package)
            }
        }
        let saved: IconFile.Saved
        do { saved = try save(refusingMissing: true) } catch let gone as MissingFiles {
            guard mayLeaveOut(gone.names) else { return false }
            saved = try save(refusingMissing: false)
        }
        if !kept.isEmpty { fileSteps.add { [kept] in kept[$0] ?? $0 } }
        // Pictures now live in this icon's Assets folder: show them from there (not an edit, not undoable).
        let assets = url.appendingPathComponent("Assets")
        var doc = document
        doc.mapFiles { path in
            guard let name = saved.names[path], !saved.missing.contains(name) else { return path }
            return assets.appendingPathComponent(name).path
        }
        show(doc)
        if let problem, bakeWarned.insert(url.standardizedFileURL).inserted {
            let alert = NSAlert()
            alert.messageText = "Vitro Effects weren’t saved into the icon."
            alert.informativeText = problem + " The icon was saved without them."
            alert.runModal()
        }
        return true
    }

    /// False when the user cancelled.
    private func writeScene(to url: URL) throws -> Bool {
        // (A scene names its other files where they are: one that is gone may come back.)
        let gone = document.files.filter { SceneImages.isTemporary($0) && !FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0).lastPathComponent }.sorted()
        guard gone.isEmpty || mayLeaveOut(gone) else { return false }
        let kept = try SceneImages.keep(document, beside: url)
        var doc = document
        doc.mapFiles { kept[$0] ?? $0 }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // The movie's frame shown goes into the file (opened there again), not into the document: playing, pausing or
        // stepping is not an edit (nothing to undo or save).
        var saved = doc
        if saved.background.kind == .video, video.path != nil, video.path == document.background.videoPath, video.frameTime > 0 {
            saved.background.videoTime = video.frameTime
        }
        // Vitro 0.2.1 and earlier can't read a scene that shows iOS's or macOS's own design of an icon.
        if [.iOS, .macOS].contains(saved.platform) {
            saved.platform = .square
            saved.showCurrent()
        }
        try encoder.encode(saved).write(to: url, options: .atomic)
        show(doc)
        return true
    }

    /// One SVG per chain of layers, for Icon Composer (see ICExport.swift), in a new folder.
    func exportForIconComposer() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        guard panel.runModal() == .OK, let base = panel.url else { return }
        let folder = base.appendingPathComponent(title + " for Icon Composer")
        do {
            _ = try ICExport.write(document, to: folder)
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    var exportPixelSize: CGSize {
        CGSize(width: document.previewCanvas.width * Double(exportScale), height: document.previewCanvas.height * Double(exportScale))
    }

    /// Save panel with the export scale beside it (the toolbar's 1x menu became the preview resolution).
    func exportPNG() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled") + ".png"
        let popup = NSPopUpButton()
        for k in 1...3 {
            popup.addItem(withTitle: "\(k)x  (\(Int(document.previewCanvas.width) * k) × \(Int(document.previewCanvas.height) * k) px)")
            popup.lastItem?.tag = k
        }
        popup.selectItem(withTag: exportScale)
        let label = NSTextField(labelWithString: "Scale:")
        // An icon whose layers mirror: left to right, or as in a right-to-left language (the canvas's setting first).
        let direction = NSPopUpButton()
        direction.addItems(withTitles: ["Left to Right", "Right to Left"])
        direction.selectItem(at: document.rightToLeft == true ? 1 : 0)
        let mirrors = document.groups.contains { g in g.layers.contains { document.mirrorable($0, in: g) } }
        let row = NSStackView(views: mirrors ? [label, popup, NSTextField(labelWithString: "Direction:"), direction] : [label, popup])
        row.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
        panel.accessoryView = row
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportScale = max(popup.selectedTag(), 1)
        let size = exportPixelSize
        guard size.width <= 12288, size.height <= 12288 else {
            let alert = NSAlert()
            alert.messageText = "Export Size Too Large"
            alert.informativeText = "The renderer supports up to 12288 pixels per side. Choose a smaller scale or canvas."
            alert.runModal()
            return
        }
        var exported = document
        if mirrors { exported.rightToLeft = direction.indexOfSelectedItem == 1 ? true : nil }
        MainActor.assumeIsolated {   // (from the menu)
            SystemGlassExport.render(exported, scale: Double(exportScale), engine: engine) { image in   // (System Glass drawn in)
                let ok = image.map { Rasterizer.writePNG($0, to: url) } ?? false
                if !ok { NSAlert(error: CocoaError(.fileWriteUnknown)).runModal() }
            }
        }
    }
}

/// Target for an AppKit pop-up button in a save panel's accessory view.
final class PopupTarget: NSObject {
    let onChange: (Int) -> Void
    init(_ onChange: @escaping (Int) -> Void) { self.onChange = onChange }
    @objc func changed(_ sender: NSPopUpButton) { onChange(sender.indexOfSelectedItem) }
}
