import AppKit
import GlassRenderer
import SwiftUI

/// AppKit canvas. Frames go straight into a CALayer (no SwiftUI diffing, no CPU readback); overlays
/// (selection, stats) are Core Animation layers updated without SwiftUI.
///
/// Like Icon Composer's canvas, the view fills the whole window, under the toolbar and both glass sidebars;
/// the view's safe area (AppKit's: SwiftUI reports none to a view that ignores it) marks the part between them,
/// which fit, centring and overlays use.
final class CanvasNSView: NSView {
    weak var store: Store?
    private var visibleInsets: NSEdgeInsets { safeAreaInsets }
    private var lastInsets = NSEdgeInsetsZero
    var lastInsetsSeen: NSEdgeInsets { lastInsets }
    private let imageLayer = CALayer()
    /// Zoomed in, a frame of only the part of the canvas shown (`RenderedFrame.region`), over the last whole frame.
    private let tileLayer = CALayer()
    private var tilePart: CGRect?   // where on the canvas (fractions of it, y down); nil: no part shown
    private let backdropLayer = CALayer()         // the picture backdrop, filling the whole view as a desktop does
    private let selectionLayer = CAShapeLayer()   // the selection's outline (accent), around its shape
    private let hoverLayer = CAShapeLayer()       // the item under the pointer (here or in the sidebar), lighter
    private let selectionUnder = CAShapeLayer()   // their parts under layers above the item, seen through their glass
    private let gradientDots = [CALayer(), CALayer()]   // a selected layer's gradient: its start and end, draggable
    private var dotDrag: (layer: UUID, end: Int)?
    private let hoverUnder = CAShapeLayer()
    private let statsLayer = CATextLayer()
    private let markerLayer = CALayer()           // crossing dots of the selected group
    private let gridLayer = CAShapeLayer()        // Icon Composer's icon grid
    private let mapsLayer = CALayer()             // View ▸ Glass Maps
    private let mapsNote = CATextLayer()          // which maps they are, or why there are none
    private let glassMaps = GlassMapsOverlay(.maps)
    private let refractionMaps = GlassMapsOverlay(.refraction)   // View ▸ Glass Maps ▸ Refraction
    private let guideLayer = CAShapeLayer()       // snap guides while dragging
    private var guides: (x: [CGFloat], y: [CGFloat]) = ([], [])   // canvas units
    private let fitLayer = CAShapeLayer()         // Option over the grid: the square or circle a click fits to
    private var fitTarget: GridTarget?
    private var regionStart: CGPoint?             // Option-drag on the grid: where it began (canvas units)
    private var region: CGRect?                   // and the rectangle so far, snapped to the grid
    private var flagsMonitor: Any?
    private var videoKeys: Any?
    private var shownMarkers: [(marker: CrossingMarker, at: CGPoint)] = []   // view points

    private var pan = CGPoint.zero            // view points, applied after fit/zoom
    /// A drag on the canvas: the selected layers and groups move with the layer grabbed (MultiSelection.swift).
    private struct Drag {
        var grab: CGPoint                          // canvas units
        var primary: UUID                          // the layer grabbed: snapping follows it
        var layers: [(id: UUID, start: CGPoint)]
        var groups: [(id: UUID, start: CGPoint)]
        var alone: Selection?                      // a plain click on one of several selected: it alone, unless dragged
        var moved = false
    }
    private var drag: Drag?
    private static let margin: CGFloat = 48

    // Arrange ▸ Free Transform (FreeTransform.swift): the box, its handles, and the drag of one.
    private let transformLine = CAShapeLayer()
    private let transformHandles = CAShapeLayer()
    private var transform: FreeTransform?         // as the document stands (or stood when the drag began)
    private var transformBox: FreeTransform.Box?  // the box shown: during a drag, where it has gone
    private enum TransformOp { case scale((Int, Int)), turn(CGPoint) }
    private var transformOp: TransformOp?
    private var wasTransforming = false
    private var transformCursor = false

    override var isFlipped: Bool { true }

    /// For outside tools (the UI comparison's probe): where the icon is drawn, in window points, bottom-left origin.
    @objc var iconRectInWindow: NSRect { convert(store?.canvasIconRect ?? .zero, to: nil) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        // Linear filtering: trilinear would build mipmaps for every new frame.
        imageLayer.magnificationFilter = .linear
        imageLayer.minificationFilter = .linear
        imageLayer.contentsGravity = .resize
        tileLayer.magnificationFilter = .linear
        tileLayer.minificationFilter = .linear
        tileLayer.contentsGravity = .resize
        tileLayer.isHidden = true
        backdropLayer.contentsGravity = .resize
        backdropLayer.anchorPoint = .zero
        backdropLayer.minificationFilter = .trilinear   // a wallpaper is many times the view's size
        backdropLayer.isHidden = true
        layer?.addSublayer(backdropLayer)
        layer?.addSublayer(imageLayer)
        layer?.addSublayer(tileLayer)
        systemGlassHost.anchorPoint = .zero
        layer?.addSublayer(systemGlassHost)
        for l in [selectionLayer, hoverLayer, selectionUnder, hoverUnder] { l.strokeColor = nil }
        selectionUnder.opacity = Float(Self.underOpacity)
        hoverUnder.opacity = Float(Self.underOpacity)
        mapsLayer.contentsGravity = .resize
        mapsLayer.magnificationFilter = .linear
        mapsLayer.minificationFilter = .trilinear
        mapsLayer.isHidden = true
        layer?.addSublayer(mapsLayer)
        glassMaps.changed = { [weak self] in self?.updateOverlays() }
        refractionMaps.changed = { [weak self] in self?.updateOverlays() }
        gridLayer.fillColor = nil
        gridLayer.lineWidth = 1
        layer?.addSublayer(gridLayer)
        layer?.addSublayer(selectionUnder)
        layer?.addSublayer(hoverUnder)
        layer?.addSublayer(hoverLayer)
        layer?.addSublayer(selectionLayer)
        guideLayer.fillColor = nil
        guideLayer.lineWidth = 1
        guideLayer.strokeColor = NSColor.systemYellow.cgColor
        layer?.addSublayer(guideLayer)
        transformLine.fillColor = nil
        transformLine.lineWidth = 1
        transformHandles.lineWidth = 1
        transformHandles.fillColor = CGColor(gray: 1, alpha: 1)
        layer?.addSublayer(transformLine)
        layer?.addSublayer(transformHandles)
        fitLayer.fillColor = nil
        fitLayer.strokeColor = NSColor.systemYellow.cgColor   // as the snap guides: it shows on any icon colour
        fitLayer.isHidden = true
        layer?.addSublayer(fitLayer)
        for dot in gradientDots {
            // Measured on Icon Composer's: 16 pt, a 2 pt white ring around the stop's colour.
            dot.bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
            dot.cornerRadius = 8
            dot.backgroundColor = CGColor(gray: 1, alpha: 1)
            dot.isHidden = true
            let inner = CALayer()
            inner.frame = CGRect(x: 2, y: 2, width: 12, height: 12)
            inner.cornerRadius = 6
            dot.addSublayer(inner)
            layer?.addSublayer(dot)
        }
        layer?.addSublayer(markerLayer)
        // Stats overlay: plain dark plate, not a glass material (glass would re-sample the changing canvas every frame).
        statsLayer.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        statsLayer.fontSize = 11
        statsLayer.foregroundColor = CGColor(gray: 1, alpha: 0.92)
        statsLayer.backgroundColor = CGColor(gray: 0, alpha: 0.55)
        statsLayer.cornerRadius = 7
        statsLayer.alignmentMode = .left
        statsLayer.isWrapped = false
        statsLayer.contentsScale = 2
        layer?.addSublayer(statsLayer)
        mapsNote.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        mapsNote.fontSize = 11
        mapsNote.foregroundColor = CGColor(gray: 1, alpha: 0.92)
        mapsNote.backgroundColor = CGColor(gray: 0, alpha: 0.55)
        mapsNote.cornerRadius = 7
        mapsNote.alignmentMode = .left
        mapsNote.contentsScale = 2
        mapsNote.isHidden = true
        layer?.addSublayer(mapsNote)
        registerForDraggedTypes([.fileURL])
    }

    // The sidebars slide over the canvas: the safe area changes every frame of their animation, but AppKit does
    // not lay this view out again, so it follows the safe area on a display link (a comparison per frame when
    // nothing moves) and the canvas glides with the sidebars, as in Icon Composer.
    private var insetsLink: CADisplayLink?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        insetsLink?.invalidate()
        insetsLink = nil
        if let m = flagsMonitor { NSEvent.removeMonitor(m); flagsMonitor = nil }
        if let m = videoKeys { NSEvent.removeMonitor(m); videoKeys = nil }
        guard window != nil else { return }
        // The movie's keys (Space, , . Home End): wherever the window's keyboard is, but for text being typed. The
        // ones not taken go to their window directly: through the app they would reach View ▸ Playback's items,
        // whose key equivalents are these keys without a modifier.
        videoKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, let store = self.store else { return e }
            if e.window === self.window, store.handleVideoKey(e, in: self.window) { return nil }
            guard Store.isPlaybackKey(e), let w = e.window else { return e }
            w.sendEvent(e)
            return nil
        }
        insetsLink = displayLink(target: self, selector: #selector(followInsets))
        insetsLink?.add(to: .main, forMode: .common)
        // Option pressed or let go without moving the mouse still shows or hides the grid target under it.
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            self?.updateFitTarget(flags: e.modifierFlags)
            return e
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        updateTransformCursor(event)
        updateFitTarget(flags: event.modifierFlags)
        updateHover(at: convert(event.locationInWindow, from: nil))
    }
    override func mouseExited(with event: NSEvent) {
        updateFitTarget(flags: [])
        // (The UI comparison posts moves while the real pointer is elsewhere; AppKit then reports an exit.)
        if LaunchEnvironment.values["VITRO_KEEPHOVER"] == nil { updateHover(at: nil) }
    }

    /// Fit to Grid in the canvas: while Option is held over the grid with something selected, the grid square or
    /// circle nearest the pointer lights up; clicking fits the selection to it.
    private func updateFitTarget(flags: NSEvent.ModifierFlags) {
        var found: GridTarget?
        if let store, let window, store.showGrid, flags.contains(.option), store.canFitToGrid {
            let v = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if bounds.contains(v) {
                let rect = canvasRect, k = viewScale, o = store.document.previewInset
                let p = CGPoint(x: (v.x - rect.minX) / k - o, y: (v.y - rect.minY) / k - o)
                found = GridTarget.nearest(to: p, canvas: store.document.canvas, tolerance: 10 / k)
            }
        }
        guard found != fitTarget else { return }
        fitTarget = found
        updateOverlays()
    }

    @objc private func followInsets() {
        guard !NSEdgeInsetsEqual(safeAreaInsets, lastInsets) else { return }
        lastInsets = safeAreaInsets
        updateOverlays()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateOverlays()   // (System Glass has other values in the dark appearance)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        statsLayer.contentsScale = window?.backingScaleFactor ?? 2
        mapsNote.contentsScale = window?.backingScaleFactor ?? 2
        updateOverlays()
    }

    func show(_ frame: RenderedFrame?) {
        // (One commit: the new picture never shows without the old one going out over it.)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var image: Any? = frame.flatMap { $0.surface ?? $0.image }
        let drawn = frame?.base == true ? frame?.document : store?.lastFrameDocument
        if image != nil, window != nil, let store, let was = shownScene, let now = drawn {
            // The first frame of the other platform (iOS and macOS: a rounded square on a 1024 canvas; watchOS: a circle
            // on 1088): the shape morphs from the one to the other. The first of another appearance: the old one fades
            // out over it, but under the 3D view or the preview, which hand over the finished picture. (Both start once
            // the layer has its new size: `startMorph`.)
            if Self.isWatch(was) != Self.isWatch(now) {
                endMorph()
                pendingMorph = takeShown(turns: true)
            } else if was.appearance != now.appearance, Self.sameLayers(was, now), !store.exploded, !store.previewGrid,
                      !morph.contains(where: \.turns) {
                pendingMorph = takeShown(turns: false)
            }
            // With another picture going out over it: as it shows alone (`takeShown`).
            if !Self.isMono(now), pendingMorph != nil || !morph.isEmpty, let s = image as? IOSurface { image = RenderEngine.cutAtWhite(s) }
        }
        if image != nil, let drawn { shownScene = drawn }
        // A part of the canvas: over the whole frame shown, where it lies. A base frame goes under the part; any other
        // whole frame replaces both.
        if let f = frame, let r = f.region, f.pixelSize.width > 0, f.pixelSize.height > 0 {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            tileLayer.contents = image
            tileLayer.showsLighterThanWhite(Self.isMono(store?.lastFrameDocument))
            tilePart = CGRect(x: r.minX / f.pixelSize.width, y: r.minY / f.pixelSize.height,
                              width: r.width / f.pixelSize.width, height: r.height / f.pixelSize.height)
            placeTile()
            CATransaction.commit()
            return
        }
        if frame?.base != true, tilePart != nil {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            tilePart = nil
            tileLayer.contents = nil
            placeTile()
            CATransaction.commit()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // (System Glass under Icon Glass groups is in the picture: the render queue drew the scene's parts one over
        // another, `SceneDocument.stackParts`. The groups above them are system layers: `updateSystemGlass`.)
        imageLayer.contents = image
        if image != nil { imageLayer.showsLighterThanWhite(Self.isMono(drawn)) }   // (the live glass may show next, or have shown)
        if let drawn { shownCanvas = drawn.previewCanvas }
        CATransaction.commit()
        // A tile showing an older scene waits for a newer render (`updateLive`); iOS glass sees the new one.
        if pendingMorph != nil || live != nil && (liveStaleSince != nil || liveWarmUntil != nil || live?.doc != store?.document) { updateOverlays() }
        else if !simShown.isEmpty { updateOverlays() }
    }

    // MARK: Geometry

    /// The part of the view between the toolbar and the two sidebars.
    private var clearArea: CGRect {
        let i = visibleInsets
        return CGRect(x: i.left, y: i.top, width: max(bounds.width - i.left - i.right, 1),
                      height: max(bounds.height - i.top - i.bottom, 1))
    }

    /// Canvas unit → view point scale. Zoom 100% = one canvas unit per point.
    private var viewScale: CGFloat {
        guard let store else { return 1 }
        if let zoom = store.zoom { return zoom }
        return fitScale
    }

    /// Fit: the canvas in the area between the sidebars, an icon at most as large as Icon Composer shows it at 100 %
    /// (half a point per canvas unit: a 1024 icon 512 pt, 1024 pixels on a 2× screen). Filling the window it was about
    /// 714 pt in a default window, twice the pixels to render: dragging a layer of Create ML 30 fps instead of 59.
    static let iconFitLimit: CGFloat = 0.5
    var fitScale: CGFloat {
        guard let doc = store?.document else { return 1 }
        return Self.fitScale(doc, in: clearArea)
    }

    /// The canvas's Fit scale in a clear area (the exploded view's flat stack uses it too, so entering and leaving
    /// 3D join the canvas exactly).
    static func fitScale(_ doc: SceneDocument, in v: CGRect) -> CGFloat {
        let w = max(v.width - margin * 2, 1), h = max(v.height - margin * 2, 1)
        let fit = min(w / doc.previewCanvas.width, h / doc.previewCanvas.height)
        return doc.icon != nil ? min(fit, iconFitLimit) : fit
    }

    private var canvasRect: CGRect {
        guard let doc = store?.document else { return .zero }
        let k = viewScale
        let w = doc.previewCanvas.width * k, h = doc.previewCanvas.height * k
        let v = clearArea
        return CGRect(x: v.midX - w / 2 + pan.x, y: v.midY - h / 2 + pan.y, width: w, height: h)
    }

    private var wasZoomed = false

    /// The canvas the shown render was drawn for: until the other platform's first frame comes, the render keeps its
    /// own size (stretched to the new canvas, a rounded square showed 6 % too large for a frame or two).
    private var shownCanvas: CGSize?
    private var renderPlace = CGRect.null   // where the render's layer was put (its own `frame` comes back rounded)
    private var shownScene: SceneDocument?   // the scene of the last frame shown
    /// The old icon's layer and where it lies; whether its shape turns into the other platform's (`watch`: from watchOS);
    /// the live tile it is, if it is one (kept while it shows).
    private struct Leaving {
        var old: CALayer, rect: CGRect, turns: Bool, watch: Bool, tile: GRLiveTile?
    }
    private var pendingMorph: Leaving?
    /// What is on its way out, over the new one. Of appearances changed quickly, each: the next one comes in under them
    /// all, so nothing jumps.
    private var morph: [Leaving] = []
    /// Seconds an appearance takes to fade into another (a self-test slows it down).
    static var appearanceFade = 0.3
    // For the self-test (`--appearancefadecheck`).
    var leaving: [CALayer] { morph.map(\.old) }
    var renderLayer: CALayer { imageLayer }
    var liveTileLayer: CALayer? { live?.tile.layer }
    var shownAppearance: Appearance? { shownScene?.appearance }

    private static func isWatch(_ d: SceneDocument) -> Bool { d.icon != nil && d.platform == .watch }
    /// Whether they are one icon (or scene): another document's layers are others.
    private static func sameLayers(_ a: SceneDocument, _ b: SceneDocument) -> Bool {
        let (x, y) = (Set(a.groups.flatMap { $0.layers.map(\.id) }), Set(b.groups.flatMap { $0.layers.map(\.id) }))
        return x == y || !x.isDisjoint(with: y)
    }
    private static func isMono(_ d: SceneDocument?) -> Bool { d?.icon != nil && d?.appearance.isMono == true }

    /// The render's layer where its own canvas lies (centred where the canvas is).
    private func renderRect(_ canvas: CGRect, doc: SceneDocument) -> CGRect {
        shownCanvas.map { Self.rect(of: $0, in: canvas, doc: doc) } ?? canvas
    }
    private static func rect(of drawn: CGSize, in canvas: CGRect, doc: SceneDocument) -> CGRect {
        guard drawn != doc.previewCanvas, drawn.width > 0 else { return canvas }
        let k = canvas.width / doc.previewCanvas.width
        return CGRect(x: canvas.midX - drawn.width * k / 2, y: canvas.midY - drawn.height * k / 2, width: drawn.width * k, height: drawn.height * k)
    }

    /// The icon's outline in a rect: a rounded square (iOS, macOS) or a circle (watchOS), as one path of four lines
    /// and four curves either way, so Core Animation can carry the one into the other.
    private static func outline(_ r: CGRect, circle: Bool) -> CGPath {
        let radius = circle ? r.width / 2 : r.width * 0.225, c = radius * 0.5523
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.minX + radius, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - radius, y: r.minY))
        p.addCurve(to: CGPoint(x: r.maxX, y: r.minY + radius), control1: CGPoint(x: r.maxX - radius + c, y: r.minY), control2: CGPoint(x: r.maxX, y: r.minY + radius - c))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - radius))
        p.addCurve(to: CGPoint(x: r.maxX - radius, y: r.maxY), control1: CGPoint(x: r.maxX, y: r.maxY - radius + c), control2: CGPoint(x: r.maxX - radius + c, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + radius, y: r.maxY))
        p.addCurve(to: CGPoint(x: r.minX, y: r.maxY - radius), control1: CGPoint(x: r.minX + radius - c, y: r.maxY), control2: CGPoint(x: r.minX, y: r.maxY - radius + c))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + radius))
        p.addCurve(to: CGPoint(x: r.minX + radius, y: r.minY), control1: CGPoint(x: r.minX, y: r.minY + radius - c), control2: CGPoint(x: r.minX + radius - c, y: r.minY))
        p.closeSubpath()
        return p
    }

    /// What the canvas shows, taken from it to go out over the next picture: the live tile itself (a Clear or Tinted icon
    /// over a picture), or a copy of the render's layer. Parts lighter than white stay so in a Clear or Tinted icon; any
    /// other picture shows them as white, and has them cut (`RenderEngine.cutAtWhite`): in a fade the window server doesn't.
    private func takeShown(turns: Bool) -> Leaving? {
        let watch = shownScene.map(Self.isWatch) ?? false
        if imageLayer.isHidden, let l = live {
            retiring?.tile.layer.removeFromSuperlayer(); retiring = nil
            live = nil
            liveStaleSince = nil
            return Leaving(old: l.tile.layer, rect: l.shown, turns: turns, watch: watch, tile: l.tile)
        }
        guard imageLayer.contents != nil, !imageLayer.isHidden else { return nil }
        func copy(_ l: CALayer) -> CALayer {
            let c = CALayer(), lighter = l.preferredDynamicRange == .high
            c.contents = lighter ? l.contents : (l.contents as? IOSurface).map(RenderEngine.cutAtWhite) ?? l.contents
            c.contentsGravity = l.contentsGravity
            c.magnificationFilter = l.magnificationFilter
            c.minificationFilter = l.minificationFilter
            c.contentsScale = l.contentsScale
            c.showsLighterThanWhite(lighter)
            return c
        }
        let old = copy(imageLayer), rect = imageLayer.frame
        if !tileLayer.isHidden {   // (zoomed in, the part shown over it)
            let part = copy(tileLayer)
            part.frame = tileLayer.frame.offsetBy(dx: -rect.minX, dy: -rect.minY)
            old.addSublayer(part)
        }
        return Leaving(old: old, rect: rect, turns: turns, watch: watch, tile: nil)
    }

    /// Another platform: the old render over the new, both cut by one outline that goes from the old shape to the new
    /// (0.42 s), the old fading out over the new. The artwork does not move: both are drawn at one scale about
    /// one centre; only the outline turns from a rounded square into a circle, 6 % larger (or back). With Reduce Motion,
    /// a crossfade alone. Another appearance: always that (the old one opaque at first over the new one, so neither the
    /// backdrop nor a jump shows, wherever the change comes).
    private func startMorph(_ m: Leaving) {
        let (old, oldRect) = (m.old, m.rect), newRect = imageLayer.frame
        guard let host = imageLayer.superlayer, oldRect.width > 1, newRect.width > 1 else { old.removeFromSuperlayer(); return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if m.tile == nil { old.frame = oldRect }   // (a live tile lies there, scaled)
        // Under those already on their way out.
        if let below = morph.last?.old { host.insertSublayer(old, below: below) } else { host.insertSublayer(old, above: tileLayer) }
        let duration = m.turns ? 0.42 : Self.appearanceFade
        let ease = CAMediaTimingFunction(controlPoints: 0.32, 0, 0.2, 1)
        let fadeOut = CABasicAnimation(keyPath: "opacity")
        fadeOut.fromValue = 1; fadeOut.toValue = 0; fadeOut.duration = m.turns ? duration * 0.8 : duration
        fadeOut.timingFunction = CAMediaTimingFunction(name: m.turns ? .easeIn : .easeInEaseOut)
        fadeOut.fillMode = .forwards; fadeOut.isRemovedOnCompletion = false
        if m.turns, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            // The outline in each layer's own coordinates, from the old shape (the old canvas) to the new.
            let from = Self.outline(oldRect, circle: m.watch), to = Self.outline(newRect, circle: !m.watch)
            for l in [old, imageLayer] {
                let r = l === old ? oldRect : newRect, k = l.bounds.width / r.width
                var shift = CGAffineTransform(scaleX: k, y: k).translatedBy(x: -r.minX, y: -r.minY)
                // (A live tile's own mask stays, and is what the outline cuts: `PreviewCanvasNSView.outlineHost`.)
                let host = PreviewCanvasNSView.outlineHost(l)
                let mask = CAShapeLayer()
                mask.name = PreviewCanvasNSView.outlineName
                mask.frame = host.bounds
                mask.fillColor = CGColor(gray: 0, alpha: 1)
                mask.path = to.copy(using: &shift)
                let shape = CABasicAnimation(keyPath: "path")
                shape.fromValue = from.copy(using: &shift)
                shape.toValue = mask.path
                shape.duration = duration
                shape.timingFunction = ease
                mask.add(shape, forKey: "morph")
                host.mask = mask
            }
        }
        old.add(fadeOut, forKey: "morph")   // (the new one under it opaque: both fading, the backdrop showed through)
        CATransaction.commit()   // (the outlines too without actions: with them, a Clear icon went dark for a moment as it turned)
        morph.append(m)
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.02) { [weak self] in
            guard let self, let i = self.morph.firstIndex(where: { $0.old === old }) else { return }
            if self.morph.count > 1 { old.removeFromSuperlayer(); self.morph.remove(at: i); return }
            self.endMorph()
            if self.live != nil { self.updateOverlays() }
        }
    }

    /// The part's layer where its part of the shown frame lies.
    private func placeTile() {
        guard let p = tilePart else { tileLayer.isHidden = true; return }
        let r = imageLayer.frame
        tileLayer.frame = CGRect(x: r.minX + p.minX * r.width, y: r.minY + p.minY * r.height, width: p.width * r.width, height: p.height * r.height)
        tileLayer.isHidden = imageLayer.isHidden
    }

    private func endMorph() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for m in morph { m.old.removeFromSuperlayer() }
        morph = []
        imageLayer.mask = nil
        CATransaction.commit()
    }

    func updateOverlays() {
        guard let store else { return }
        if store.zoom == nil, wasZoomed { pan = .zero }   // back to Fit: centred again
        wasZoomed = store.zoom != nil
        store.canvasPan = store.zoom != nil ? pan : .zero
        let doc = store.document
        store.fitScale = Double(fitScale)
        let rect = canvasRect
        let k = viewScale
        do {   // the part of the canvas the view shows (under the sidebars too: they show it through their glass)
            let seen = bounds.intersection(rect), o = doc.previewInset
            let all = seen.isEmpty || (seen.width >= rect.width - 0.5 && seen.height >= rect.height - 0.5)
            store.setVisibleCanvas(all ? nil : CGRect(x: (seen.minX - rect.minX) / k - o, y: (seen.minY - rect.minY) / k - o,
                                                      width: seen.width / k, height: seen.height / k))
        }
        store.setDisplayScale(k * (window?.backingScaleFactor ?? 2))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let shownRect = renderRect(rect, doc: doc)
        if !morph.isEmpty, renderPlace != shownRect { endMorph() }   // (zoomed or panned meanwhile)
        renderPlace = shownRect
        imageLayer.frame = shownRect
        if let m = pendingMorph {
            pendingMorph = nil
            CATransaction.commit()
            startMorph(m)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
        }
        do {   // where the icon itself shows (the preview grid's tiles leave from and return to it)
            let o = store.document.previewInset * viewScale
            store.canvasIconRect = rect.insetBy(dx: o, dy: o)
            store.canvasClearArea = clearArea
        }
        layer?.backgroundColor = Self.backdropColor(store)
        let picture = store.backdropKind == .picture ? store.backdrop?.image : nil
        let anchored = anchoredBackdrop(store, picture: picture)
        placeBackdrop(store, picture: picture, anchored: anchored, canvas: rect, k: k)
        let live = updateLive(store, canvas: rect, picture: picture, anchored: anchored)
        imageLayer.isHidden = live
        placeTile()
        updateSystemGlass(store, canvas: rect, k: k)
        updateIconBackdrop(store, canvas: rect, k: k, picture: picture, anchored: anchored, live: live)
        // The toolbar's scroll edge effect fades toward the scroll view's background: give it the backdrop, so the
        // toolbar over an empty canvas area matches it (as in Icon Composer) instead of the window's grey.
        if let scroll = enclosingScrollView {
            let color = NSColor(cgColor: Self.backdropColor(store)) ?? .windowBackgroundColor
            if !scroll.drawsBackground { scroll.drawsBackground = true }
            if scroll.backgroundColor != color { scroll.backgroundColor = color }
        }

        updateOutlines(store, canvas: rect, k: k)
        updateGradientDots(store, canvas: rect, k: k)

        gridLayer.isHidden = !store.showGrid
        if store.showGrid {
            let sq = IconGrid.square(doc.canvas).offsetBy(dx: doc.previewInset, dy: doc.previewInset)
            let unit = CGRect(x: rect.minX + sq.minX * k, y: rect.minY + sq.minY * k, width: sq.width * k, height: sq.height * k)
            // A watch icon's grid covers the whole watch canvas, as Icon Composer's does.
            gridLayer.path = IconGrid.path(unit: unit, area: doc.previewInset > 0 ? rect : nil)
            gridLayer.lineWidth = IconGrid.lineWidth * sq.width / 1024 * k
            gridLayer.strokeColor = store.gridStyle.color
        }
        updateGlassMaps(store, canvas: rect, doc: doc)
        let guidePath = CGMutablePath()
        let o = doc.previewInset   // the document's coordinates sit this far in on a watch canvas
        // A guide at a circle's tangent point is that tangent: a short line through the point, one grid cell long.
        let tangents: (x: [CGFloat], y: [CGFloat]) = store.showGrid ? IconGrid.tangents(doc.canvas) : ([], [])
        let unit = IconGrid.square(doc.canvas), half = unit.width / 16
        for x in guides.x {
            if tangents.x.contains(where: { abs($0 - x) < 0.01 }) {
                guidePath.move(to: CGPoint(x: rect.minX + (x + o) * k, y: rect.minY + (unit.midY - half + o) * k))
                guidePath.addLine(to: CGPoint(x: rect.minX + (x + o) * k, y: rect.minY + (unit.midY + half + o) * k))
            } else {
                guidePath.move(to: CGPoint(x: rect.minX + (x + o) * k, y: rect.minY)); guidePath.addLine(to: CGPoint(x: rect.minX + (x + o) * k, y: rect.maxY))
            }
        }
        for y in guides.y {
            if tangents.y.contains(where: { abs($0 - y) < 0.01 }) {
                guidePath.move(to: CGPoint(x: rect.minX + (unit.midX - half + o) * k, y: rect.minY + (y + o) * k))
                guidePath.addLine(to: CGPoint(x: rect.minX + (unit.midX + half + o) * k, y: rect.minY + (y + o) * k))
            } else {
                guidePath.move(to: CGPoint(x: rect.minX, y: rect.minY + (y + o) * k)); guidePath.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + (y + o) * k))
            }
        }
        guideLayer.path = guidePath
        if let r = region ?? fitTarget.map({ $0.rect(canvas: doc.canvas) }), store.showGrid {
            let v = CGRect(x: rect.minX + (r.minX + o) * k, y: rect.minY + (r.minY + o) * k, width: r.width * k, height: r.height * k)
            fitLayer.path = region == nil && fitTarget?.isCircle == true ? CGPath(ellipseIn: v, transform: nil) : CGPath(rect: v, transform: nil)
            fitLayer.lineWidth = IconGrid.lineWidth * IconGrid.square(doc.canvas).width / 1024 * k + 2   // over the grid line
            fitLayer.isHidden = false
        } else {
            fitLayer.isHidden = true
        }
        updateMarkers(store, canvas: rect, k: k)
        updateTransform(store, canvas: rect, k: k)

        statsLayer.isHidden = !store.showStats
        if store.showStats {
            let s = store.stats
            let fps = s.fps > 0 ? String(format: "%.0f fps", s.fps) : "— fps"
            let preview = "Preview " + PreviewResolution.label(store.previewResolution) + (store.reduceWhileDragging ? " · half while dragging" : "")
                + (live ? " · system glass" : "")
            let aa = s.supersample > 1 ? " · \(s.supersample)× AA" : ""
            var text = String(format: " %.0f×%.0f%@ · %@\n finalize %.1f ms · render %.1f ms\n %@",
                              s.pixelSize.width, s.pixelSize.height, aa, fps, s.finalizeMs, s.renderMs, preview)
            // What draws the iOS System Glass groups (the inspector only says when something is wrong).
            var versions: [String] = []
            for g in doc.groups where g.visible && g.usesSystemGlass {
                if let (version, _) = SimGlassID.parse(g.glassSettings.preset), !versions.contains(version) { versions.append(version) }
            }
            if !versions.isEmpty {
                text += "\n System Glass: iOS " + versions.sorted().joined(separator: ", ") + " Simulator’s SwiftUI"
            }
            statsLayer.string = text
            let lines = text.split(separator: "\n").map(String.init)
            let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            let wide = lines.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
            let v = clearArea
            statsLayer.frame = CGRect(x: v.minX + 12, y: v.minY + 12, width: max(220, ceil(wide) + 10), height: CGFloat(lines.count) * 15 + 4)
        }
        CATransaction.commit()
    }

    /// View ▸ Glass Maps: the maps of the document as it stands, over the whole canvas (they cover it, at 0, 0). While
    /// newer ones are worked out the last ones stay, faint; nothing is asked for until an edit rests.
    private func updateGlassMaps(_ store: Store, canvas rect: CGRect, doc: SceneDocument) {
        let view = store.glassMaps
        // One source at a time: the other lets its results go.
        let glassMaps = view == .refraction ? refractionMaps : self.glassMaps
        (view == .refraction ? self.glassMaps : refractionMaps).stop()
        guard view != .off, doc.icon != nil, !store.exploded else {
            if view == .off { glassMaps.stop() }
            mapsLayer.isHidden = true
            mapsNote.isHidden = true
            return
        }
        glassMaps.want(doc)
        let result = glassMaps.result
        let image = glassMaps.image(view, selected: store.selectedGroupIndex)
        if (mapsLayer.contents as AnyObject?) !== image { mapsLayer.contents = image }
        mapsLayer.isHidden = image == nil
        mapsLayer.frame = rect
        let current = result?.doc == doc
        mapsLayer.opacity = current ? 1 : 0.35
        // The note goes with the performance overlay; only a failure (nothing drawn) shows without it.
        var lines: [String] = []
        if let r = result, !r.groups.isEmpty {
            guard store.showStats else { mapsNote.isHidden = true; return }
            let selected = store.selectedGroupIndex.flatMap { s in r.groupsInFile == r.doc.groups.count ? r.groups.first { $0.index == s } : nil }
            lines.append("Glass Maps: \(view.title) · " + (selected.map { $0.name } ?? (view == .refraction ? "every refracting group" : "every glass group")))
            lines.append("Without Vitro Effects")
        } else if let note = result?.note, current {
            lines.append("Glass Maps: " + note)
        }
        if !current, store.showStats { lines.append(glassMaps.busy ? "Working…" : "Updating…") }
        let text = lines.map { " " + $0 }.joined(separator: "\n")
        mapsNote.isHidden = text.isEmpty
        if !text.isEmpty {
            if (mapsNote.string as? String) != text { mapsNote.string = text }
            let font = NSFont.systemFont(ofSize: 11, weight: .medium)
            let wide = lines.map { (" " + $0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
            let v = clearArea, w = ceil(wide) + 12
            mapsNote.frame = CGRect(x: v.maxX - w - 12, y: v.minY + 12, width: w, height: CGFloat(lines.count) * 15 + 4)
        }
    }

    /// Tells the engine what lies behind the canvas, in canvas units: a Clear or Tinted icon is drawn with the system's
    /// glass plate over it. A picture fixed to the view moves under the canvas as it pans and zooms,
    /// so then the icon is drawn again (unless the system's layers show it); one anchored to the canvas does not move.
    private func updateIconBackdrop(_ store: Store, canvas: CGRect, k: CGFloat, picture: CGImage?, anchored: CGRect?, live: Bool) {
        func units(_ r: CGRect) -> CGRect {
            CGRect(x: (r.minX - canvas.minX) / k, y: (r.minY - canvas.minY) / k, width: r.width / k, height: r.height / k)
        }
        var b = IconBackdrop(color: Self.backdropColor(store))
        b.space = window?.colorSpace?.cgColorSpace
        switch store.backdropKind {
        case .picture:
            if let picture {
                b.picture = picture
                b.pictureRect = anchored ?? units(pictureAtFit(store, picture: picture))
            }
        case .solid: break
        }
        store.exportBackdrop.update(b)
        let engine = store.engine
        let was = engine.iconBackdrop
        guard was != b else { return }
        engine.iconBackdrop = b
        // The system's layers show the icon: they follow the backdrop themselves (a frame rendered later, after an edit,
        // takes the backdrop set here). But not while they are the platform's before: the render on its way was asked for
        // with the backdrop where that one's canvas had it.
        guard store.document.icon != nil, store.document.appearance.isMono,
              !live || self.live.map({ Self.isWatch($0.doc) != Self.isWatch(store.document) }) == true else { return }
        // Only moved (a pan): the picture keeps its size.
        let moved = was.map { $0.picture === b.picture && $0.color == b.color && $0.pictureRect.size == b.pictureRect.size
                                && $0.picture != nil } ?? false
        if moved { store.renderBackdropMove() } else { store.render() }
    }

    // MARK: Backdrop moving with the canvas

    /// Self-test only (`--fixedbackdrop`): the backdrop fixed to the view, whatever the setting says.
    static var fixedBackdropOverride = false

    /// Where a picture lies in canvas units when it moves with the canvas (nil: fixed to the view, or nothing to place):
    /// where it lies at Fit (`pictureAtFit`), from where it pans and zooms with the canvas, as in Icon Composer.
    private func anchoredBackdrop(_ store: Store, picture: CGImage?) -> CGRect? {
        guard store.backdropFollowsCanvas, !Self.fixedBackdropOverride, store.backdropKind == .picture, let picture else { return nil }
        let r = pictureAtFit(store, picture: picture)
        let doc = store.document, f = fitScale, v = clearArea
        let origin = CGPoint(x: v.midX - doc.previewCanvas.width * f / 2, y: v.midY - doc.previewCanvas.height * f / 2)
        return CGRect(x: (r.minX - origin.x) / f, y: (r.minY - origin.y) / f, width: r.width / f, height: r.height / f)
    }

    /// Where the picture lies with the canvas at Fit (view points): Icon Composer's backgrounds as Icon Composer lays
    /// them out, other pictures filling the view (`BackdropPicture.inView`; the 3D view places it the same way).
    /// Moved and scaled as the export window's preview set it (`Store.backdropPlacement`).
    private func pictureAtFit(_ store: Store, picture: CGImage) -> CGRect {
        let r: CGRect
        if let loaded = store.backdrop, loaded.image === picture {
            r = BackdropPicture.inView(loaded, bounds: bounds, area: clearArea, canvas: store.document.previewCanvas, fit: fitScale)
        } else {
            r = BackdropPicture.fill(CGSize(width: picture.width, height: picture.height), in: bounds)
        }
        return store.backdropPlacement.apply(r, middle: CGPoint(x: clearArea.midX, y: clearArea.midY), fit: fitScale)
    }

    /// The backdrop layer: fixed to the view, or (anchored) laid out in points at Fit and scaled with the canvas.
    private func placeBackdrop(_ store: Store, picture: CGImage?, anchored: CGRect?, canvas: CGRect, k: CGFloat) {
        backdropLayer.isHidden = picture == nil
        guard let picture else { return }
        let contents = BackdropPicture.contents(for: picture, store.backdrop)
        if (backdropLayer.contents as AnyObject?) !== contents { backdropLayer.contents = contents }
        backdropLayer.backgroundColor = nil
        if let a = anchored {
            let f = fitScale   // in points at Fit, scaled to the zoom
            backdropLayer.transform = CATransform3DMakeScale(k / f, k / f, 1)
            backdropLayer.bounds = CGRect(x: 0, y: 0, width: a.width * f, height: a.height * f)
            backdropLayer.position = CGPoint(x: canvas.minX + a.minX * k, y: canvas.minY + a.minY * k)
        } else {
            backdropLayer.transform = CATransform3DIdentity
            let r = pictureAtFit(store, picture: picture)
            backdropLayer.bounds = CGRect(origin: .zero, size: r.size)
            backdropLayer.position = r.origin
        }
    }

    // MARK: System Glass

    // A scene's System Glass groups above its topmost Icon Glass group (SystemGlass.swift): the system's glass layers
    // over the render, one tree per group, sampling what the window shows behind them. Those under an Icon Glass group
    // are in the render (drawn off screen, `SceneDocument.stackParts`).
    private let systemGlassHost = CALayer()
    private var systemGlass: [UUID: SystemGlassLayer] = [:]

    private func updateSystemGlass(_ store: Store, canvas rect: CGRect, k: CGFloat) {
        let doc = store.document
        let top = doc.groups.lastIndex { !$0.usesSystemGlass && $0.visible } ?? -1
        let groups = doc.icon == nil && !store.canvasCovered && !store.previewGrid && SystemGlass.isAvailable
            ? doc.groups.enumerated().filter { $0.offset > top && $0.element.usesSystemGlass && $0.element.visible } : []
        let presets = SystemGlassPresets.shared
        if !groups.isEmpty, presets.presets.isEmpty {
            presets.load { [weak self] in self?.updateOverlays() }
            return
        }
        // Cut at the canvas's edge, as the render, an export and the 3D view have it (glass reaching past the edge
        // showed there, bending the window's background, but nothing else does). Its own coordinates stay the view's.
        let clip = rect.integral
        systemGlassHost.masksToBounds = true
        systemGlassHost.frame = clip
        systemGlassHost.bounds.origin = clip.origin
        var kept = Set<UUID>()
        var order: [CALayer] = []   // bottom to top: each group's glass
        var simKept = Set<UUID>()
        for (gi, g) in groups {
            let o = doc.previewInset
            var settings = g.glassSettings
            if let p = store.systemGlassPreview, p.groups.contains(g.id) { settings = settings.choosing(p.preset) }
            if let ios = simGlassLayer(store, gi: gi, id: g.id, settings: settings, canvas: rect, k: k, below: order) {
                // An iOS preset, drawn by its simulator (SimGlass.swift).
                simKept.insert(g.id)
                order.append(ios)
            } else {
                if SimGlassID.isIOS(settings.preset) { simKept.insert(g.id) }   // (its first picture on the way)
                let elements = doc.systemGlassElements(group: gi, k: k) { r in
                    CGRect(x: rect.minX + (r.minX + o) * k, y: rect.minY + (r.minY + o) * k, width: r.width * k, height: r.height * k)
                }
                let gs = CGFloat(settings.glassScale)
                guard let (area, local) = GlassElement.placed(elements, k: k, glassScale: gs) else { continue }
                let layer = systemGlass[g.id] ?? {
                    let l = SystemGlassLayer()
                    l.anchorPoint = .zero
                    systemGlassHost.addSublayer(l)
                    systemGlass[g.id] = l
                    return l
                }()
                // In the group's appearance, or the document's (not the window's: see `SystemGlassSettings.appearance`).
                layer.update(frame: area, elements: local, values: presets.shownValues(settings, scene: doc), k: k, glassScale: gs)
                kept.insert(g.id)
                order.append(layer)
            }
        }
        for (id, l) in systemGlass where !kept.contains(id) { l.removeFromSuperlayer(); systemGlass[id] = nil }
        for id in simShown.keys where !simKept.contains(id) { simShown[id] = nil }
        if (systemGlassHost.sublayers ?? []) != order { systemGlassHost.sublayers = order }
    }

    // MARK: iOS System Glass

    // A group with an iOS preset: its simulator's helper draws the glass over a picture of what the canvas shows
    // below it (the backdrop, the render, the iOS glass under it; not a macOS System Glass group's live
    // layers), shown as an image moving with the canvas until the next one comes. Requests go without waiting, the
    // latest only. Until the helper is ready (seconds, the first time), the macOS preset of the same name shows.
    private final class SimShown {
        var key = 0
        var contents: AnyObject?
        var area = CGRect.zero   // the image's, in scene units (with the preview inset)
        let layer: CALayer = {
            let l = CALayer()
            l.anchorPoint = .zero
            l.magnificationFilter = .linear
            l.minificationFilter = .linear
            l.contentsGravity = .resize
            return l
        }()
    }
    private var simShown: [UUID: SimShown] = [:]
    private var simObserver: NSObjectProtocol?

    private func simGlassLayer(_ store: Store, gi: Int, id: UUID, settings: SystemGlassSettings, canvas rect: CGRect, k: CGFloat,
                               below: [CALayer]) -> CALayer? {
        let doc = store.document
        let o = doc.previewInset
        guard let (request, client) = doc.simGlass(group: gi, settings: settings, offset: CGPoint(x: o, y: o)) else { return nil }
        if simObserver == nil {
            simObserver = NotificationCenter.default.addObserver(forName: SimGlassClient.changed, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateOverlays() }
            }
        }
        guard client.isReady else { return nil }
        let rawArea = request.bounds.insetBy(dx: -64 * request.scale, dy: -64 * request.scale)
        guard rawArea.width > 0, rawArea.height > 0 else { return nil }
        let px = min(k * (window?.backingScaleFactor ?? 2), 4096 / max(rawArea.width, rawArea.height))   // pixels a unit
        // Round pixel dimensions up to a multiple of 32 (as `SimGlassRequest.area(k:)` does), expanding `area`
        // symmetrically so fractional motion does not thrash the helper's textures or shared IOSurface pairs.
        let rw = max(1, (rawArea.width * px).rounded()), rh = max(1, (rawArea.height * px).rounded())
        let w = min(4096, Int((rw / 32).rounded(.up) * 32)), h = min(4096, Int((rh / 32).rounded(.up) * 32))
        let aw = CGFloat(w) / px, ah = CGFloat(h) / px
        let area = CGRect(x: rawArea.midX - aw / 2, y: rawArea.midY - ah / 2, width: aw, height: ah)
        let view = CGRect(x: rect.minX + area.minX * k, y: rect.minY + area.minY * k, width: area.width * k, height: area.height * k)
        let size = CGSize(width: w, height: h)
        let shown = simShown[id] ?? SimShown()
        simShown[id] = shown
        let below = below.filter { !($0 is SystemGlassLayer) }
        // Asked again when anything it draws or sees changed.
        var hasher = Hasher()
        request.hash(into: &hasher)
        for v in [area.minX, area.minY, area.width, area.height, px, view.minX, view.minY] { hasher.combine(v) }
        hasher.combine(layer?.backgroundColor.map { $0.components ?? [] } ?? [])
        for l in [backdropLayer, imageLayer, tileLayer] + below {
            hasher.combine(l.isHidden)
            hasher.combine((l.contents as AnyObject?).map(ObjectIdentifier.init))
            hasher.combine((l.mask?.contents as AnyObject?).map(ObjectIdentifier.init))
            for v in [l.frame.minX, l.frame.minY, l.frame.width, l.frame.height] { hasher.combine(v) }
        }
        let key = hasher.finalize()
        if shown.key != key {
            shown.key = key
            // Once this transaction is over: build only the lightweight detached CALayer tree on the main thread;
            // GPU rendering and helper I/O run off the main thread on `client`'s `io` queue.
            let req = request.offsetBy(dx: -area.minX, dy: -area.minY)
            DispatchQueue.main.async { [weak self, weak shown] in
                MainActor.assumeIsolated {
                    guard let self, let shown, shown.key == key else { return }
                    let (root, content) = self.makeSnapshotLayers(view: view, size: size, below: below)
                    let dumpPath = LaunchEnvironment.values["SIMGLASS_DUMP"]   // (a folder: what goes to the helper and back)
                    let dump: ((CGImage?, CGImage?) -> Void)? = dumpPath.map { dir in
                        { belowImg, glassImg in
                            if let belowImg { _ = Rasterizer.writePNG(belowImg, to: URL(fileURLWithPath: dir + "/\(gi)-below.png")) }
                            if let glassImg { _ = Rasterizer.writePNG(glassImg, to: URL(fileURLWithPath: dir + "/\(gi)-glass.png")) }
                        }
                    }
                    client.drawLatest([req], root: root, content: content, view: view, w: w, h: h, k: size.width / area.width,
                                      slot: id.uuidString, dump: dump) { [weak self, weak shown] contents in
                        guard let self, let shown, let contents else { return }
                        shown.contents = contents
                        shown.area = area
                        self.updateOverlays()
                    }
                }
            }
        }
        guard let contents = shown.contents else { return nil }
        shown.layer.contents = contents
        shown.layer.frame = CGRect(x: rect.minX + shown.area.minX * k, y: rect.minY + shown.area.minY * k,
                                   width: shown.area.width * k, height: shown.area.height * k)
        return shown.layer
    }

    /// Lightweight detached layer tree of what the canvas shows in `view` (view points) below an iOS glass, `size`
    /// pixels: the backdrop, the render and `below` (rendered off the main thread on `SimGlassClient`'s `io` queue).
    private func makeSnapshotLayers(view: CGRect, size: CGSize, below: [CALayer]) -> (root: CALayer, content: CALayer) {
        func copy(_ l: CALayer) -> CALayer {
            let c = CALayer()
            c.anchorPoint = l.anchorPoint
            c.bounds = l.bounds
            c.position = l.position
            c.transform = l.transform
            c.contents = l.contents
            c.contentsGravity = l.contentsGravity
            c.contentsRect = l.contentsRect
            c.backgroundColor = l.backgroundColor
            c.opacity = l.opacity
            c.cornerRadius = l.cornerRadius
            c.masksToBounds = l.masksToBounds
            c.minificationFilter = l.minificationFilter
            c.magnificationFilter = l.magnificationFilter
            if let m = l.mask { c.mask = copy(m) }
            return c
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: size)
        root.isGeometryFlipped = true
        root.backgroundColor = layer?.backgroundColor
        let content = CALayer()   // in view points, scaled to the picture's pixels
        content.anchorPoint = .zero
        content.bounds = view
        content.position = .zero
        content.setAffineTransform(CGAffineTransform(scaleX: size.width / view.width, y: size.height / view.height))
        root.addSublayer(content)
        for l in [backdropLayer, imageLayer, tileLayer] + below where !l.isHidden { content.addSublayer(copy(l)) }
        CATransaction.commit()
        return (root, content)
    }

    // MARK: Live glass

    // A Clear or Tinted icon over a picture is the system's own layers (GRLiveTile, as the
    // preview's tiles and the Dock's icons): the icon drawn once and blended over its glass plate by the window
    // server, the plate (RenderBox) drawing what is behind it. Pan and zoom move the layers in the same transaction as
    // the backdrop; with the backdrop moving with the canvas, what is behind the icon never changes and the plate
    // draws nothing new at all. Nothing renders off screen meanwhile. The offscreen render shows while a new tile is
    // made after an edit, and where a tile cannot show the scene (crossings, fades Vitro blends).

    static let liveGlass = LaunchEnvironment.values["VITRO_NOLIVECANVAS"] == nil
    static let liveLog = LaunchEnvironment.values["VITRO_LIVELOG"] != nil
    private struct LiveCanvas {
        var tile: GRLiveTile
        var doc: SceneDocument
        var points: CGFloat        // the tile's width in points at scale 1 (the canvas's width when it was made)
        var scale: CGFloat         // its pixels per point
        var shown = CGRect.null    // where it was last placed, with `shownKey`'s backdrop
        var shownKey = ""
    }
    private var live: LiveCanvas?
    private var retiring: LiveCanvas?   // the tile a new one replaces, over it until the new one has drawn
    private var liveWarmUntil: CFAbsoluteTime?   // a tile for a new scene drawing its first frame under the render
    private var liveStaleSince: Double?          // the tile shows an older scene: the render asked for from then on replaces it
    private var liveBuild = false       // a tile being made
    private var liveRetry: (work: DispatchWorkItem, pixels: CGFloat)?
    private var liveEdit: (work: DispatchWorkItem, doc: SceneDocument)?   // a tile once the edits rest
    private var liveFailed: SceneDocument?   // no tile for this document (crossings, a fade): the render shows
    private let liveQueue = DispatchQueue(label: "glass.canvas.live", qos: .userInteractive)
    private let liveEngine = RenderEngine()   // its own: the store's renders on the store's queue
    private var shownBackdrop: (key: String, image: CGImage)?

    /// Places the live tile over the canvas, or asks for one; whether it shows.
    private func updateLive(_ store: Store, canvas rect: CGRect, picture: CGImage?, anchored: CGRect?) -> Bool {
        let doc = store.document
        let wanted = Self.liveGlass && doc.icon != nil && doc.appearance.isMono && !store.canvasCovered && !store.previewGrid
            && store.blendPreview == nil   // (a previewed blend mode is only in the render)
            && picture != nil && rect.width > 1 && window != nil
        guard wanted, let window else {
            // Leaving Clear or Tinted: the tile stays until the render shows the new appearance.
            if var old = live, let window, !renderCaughtUp(store), !store.canvasCovered, !store.previewGrid, picture != nil, rect.width > 1 {
                place(&old, store, canvas: rect, picture: picture, anchored: anchored, scale: window.backingScaleFactor)
                live = old
                return true
            }
            live?.tile.layer.removeFromSuperlayer(); live = nil
            retiring?.tile.layer.removeFromSuperlayer(); retiring = nil
            liveWarmUntil = nil
            liveStaleSince = nil
            return false
        }
        // The tile at the screen's pixels, at most 4096 a side; zooming scales it until the zoom rests.
        requestLive(doc, points: rect.width, scale: min(window.backingScaleFactor, 4096 / rect.width))
        guard var l = live, l.doc == doc else {
            // The scene changed (an edit, another appearance). The tile keeps showing until a render asked for after
            // the change has come: before that the render's layer still held whatever it last drew, maybe from long
            // before, and flashed it (switching Clear and Tinted flashed twice). Not until the render shows the scene
            // as it is now: while a slider moves it never quite does, and the tile stayed, the icon still.
            if var old = live, !renderCaughtUp(store) {
                place(&old, store, canvas: rect, picture: picture, anchored: anchored, scale: window.backingScaleFactor)
                live = old
                return true
            }
            live?.tile.layer.isHidden = true
            return false
        }
        let waited = l.tile.layer.isHidden
        place(&l, store, canvas: rect, picture: picture, anchored: anchored, scale: window.backingScaleFactor)
        live = l
        liveStaleSince = nil
        // The render turns from the old platform's shape into this one, or fades from the old appearance, or has yet to
        // come: the tile, which is there already, waits.
        if !morph.isEmpty || shownScene.map({ $0.appearance != doc.appearance || Self.isWatch($0) != Self.isWatch(doc) }) == true {
            l.tile.layer.isHidden = true
            return false
        }
        if waited { warmLive() }
        if var r = retiring {
            place(&r, store, canvas: rect, picture: picture, anchored: anchored, scale: window.backingScaleFactor)
            retiring = r
        }
        // A new tile draws its first frame (empty) under the render, which shows the same scene.
        if let until = liveWarmUntil {
            if CFAbsoluteTimeGetCurrent() < until, store.canvasFrameIsCurrent { return false }
            liveWarmUntil = nil
        }
        return true
    }

    /// Whether the render has a frame asked for since the tile went out of date (noted the first time this is asked).
    private func renderCaughtUp(_ store: Store) -> Bool {
        let since = liveStaleSince ?? store.lastScheduledAt
        liveStaleSince = since
        return store.lastFrameRequestedAt >= since
    }

    /// The live tile draws its first frame (empty) under the render, and shows after it.
    private func warmLive() {
        liveWarmUntil = CFAbsoluteTimeGetCurrent() + 0.15
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in self?.updateOverlays() }
    }

    /// One tile over the canvas, handed what is behind it. Of the platform before, until the other's first render comes:
    /// where its own canvas lies.
    private func place(_ l: inout LiveCanvas, _ store: Store, canvas: CGRect, picture: CGImage?, anchored: CGRect?, scale: CGFloat) {
        let own = l.doc.previewCanvas, now = store.document.previewCanvas
        let rect = Self.rect(of: own, in: canvas, doc: store.document)
        let anchored = anchored?.offsetBy(dx: (own.width - now.width) / 2, dy: (own.height - now.height) / 2)
        let k = rect.width / l.points
        let moved = rect != l.shown
        l.shown = rect
        l.tile.layer.isHidden = false
        l.tile.layer.position = rect.origin
        l.tile.layer.transform = CATransform3DMakeScale(k, k, 1)
        if let anchored {
            // Anchored to the canvas: the same piece however the canvas pans and zooms (again when the window's size
            // moves the backdrop).
            let key = "\(store.backdropKind) \(Self.pictureKey(store, picture)) \(anchored)"
            guard key != l.shownKey else { return }
            let pw = own.width, t = l.points / pw   // tile points per canvas unit
            let m = pw * 0.08   // reaching 8 % past it: the plate's edges refract what lies just outside
            let reach = CGRect(x: -m, y: -m, width: pw + 2 * m, height: own.height + 2 * m)
            if let (crop, c) = anchoredPiece(store, picture: picture, anchored: anchored, reach: reach, pixelsPerUnit: t * l.scale) {
                l.tile.setBackdrop(crop, rect: CGRect(x: c.minX * t, y: c.minY * t, width: c.width * t, height: c.height * t))
            }
            l.shownKey = key
        } else if let backdrop = viewBackdrop(store, picture: picture, scale: scale), moved || backdrop.key != l.shownKey {
            let m = rect.width * 0.08
            if let (crop, c) = BackdropPicture.piece(of: backdrop.image, viewWidth: bounds.width, rect: rect.insetBy(dx: -m, dy: -m),
                                                     standIn: Self.stageColor(store)) {
                l.tile.setBackdrop(crop, rect: CGRect(x: (c.minX - rect.minX) / k, y: (c.minY - rect.minY) / k,
                                                      width: c.width / k, height: c.height / k))
            }
            l.shownKey = backdrop.key
        }
    }

    /// A new tile when the document changed (at once, one at a time) or the zoom has rested at a size the tile is not
    /// made for (it scales meanwhile).
    private func requestLive(_ doc: SceneDocument, points: CGFloat, scale: CGFloat) {
        guard liveFailed != doc else { return }
        let pixels = points * scale
        if let l = live, l.doc == doc, abs(l.points * l.scale - pixels) <= 0.02 * pixels {
            liveRetry?.work.cancel(); liveRetry = nil
            return
        }
        guard !liveBuild else { return }   // asked again when it lands
        if let l = live, l.doc != doc {
            // An edit (a drag, a slider): the offscreen render shows while it goes on, and the tile is made once it
            // rests. A tile for every change (230 in 8 s of dragging a layer) fought the render for the GPU (render
            // 30 → 63 ms a frame) and stalled the main thread putting each one in (16 instead of 34 fps).
            if let p = liveEdit, p.doc == doc { return }
            liveEdit?.work.cancel()
            let work = DispatchWorkItem { [weak self] in self?.liveEdit = nil; self?.buildLive(doc, points: points, scale: scale) }
            liveEdit = (work, doc)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
            return
        }
        if live?.doc == doc {
            if let r = liveRetry, r.pixels == pixels { return }   // a pan meanwhile: still waiting for the same size
            liveRetry?.work.cancel()
            let work = DispatchWorkItem { [weak self] in self?.liveRetry = nil; self?.buildLive(doc, points: points, scale: scale) }
            liveRetry = (work, pixels)
            if Self.liveLog { print(String(format: "live canvas: %.0f px wanted, tile %.0f px: waiting for the zoom to rest", pixels, (live?.points ?? 0) * (live?.scale ?? 0))); fflush(stdout) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
            return
        }
        liveRetry?.work.cancel(); liveRetry = nil
        liveEdit?.work.cancel(); liveEdit = nil
        buildLive(doc, points: points, scale: scale)
    }

    private func buildLive(_ doc: SceneDocument, points: CGFloat, scale: CGFloat) {
        guard !liveBuild, store?.document == doc else { updateOverlays(); return }
        liveBuild = true
        let engine = liveEngine
        let started = CFAbsoluteTimeGetCurrent()
        liveQueue.async { [weak self] in
            let tile = autoreleasepool { engine.liveTile(doc, points: Double(points), scale: Double(scale))?.tile }
            let ms = (CFAbsoluteTimeGetCurrent() - started) * 1000
            DispatchQueue.main.async {
                guard let self else { return }
                self.liveBuild = false
                if Self.liveLog { print(String(format: "live canvas: tile %.0f pt × %.2f in %.0f ms%@", points, scale, ms, tile == nil ? " (none)" : "")); fflush(stdout) }
                if let tile {
                    self.liveFailed = nil
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    // Under the tile it replaces, which goes once the new one has drawn (a new tile's first frame is empty).
                    // A tile of another scene does not cover it: it showed the old scene again for a moment (switching
                    // Clear and Tinted); the render, which shows the new scene, covers it instead.
                    if let old = self.live, old.doc != doc {
                        old.tile.layer.removeFromSuperlayer()
                        self.retiring?.tile.layer.removeFromSuperlayer()
                        self.retiring = nil
                        tile.layer.isHidden = true   // (`updateLive` lets it draw under the render first: `warmLive`)
                        self.layer?.insertSublayer(tile.layer, above: self.backdropLayer)
                    } else if let old = self.live, old.tile.layer.superlayer != nil {
                        self.retiring?.tile.layer.removeFromSuperlayer()
                        self.retiring = old
                        self.layer?.insertSublayer(tile.layer, below: old.tile.layer)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                            guard let self, let r = self.retiring, r.tile === old.tile else { return }
                            r.tile.layer.removeFromSuperlayer()
                            self.retiring = nil
                        }
                    } else {
                        self.live?.tile.layer.removeFromSuperlayer()
                        tile.layer.isHidden = true
                        self.layer?.insertSublayer(tile.layer, above: self.backdropLayer)
                    }
                    self.live = LiveCanvas(tile: tile, doc: doc, points: points, scale: scale)
                    CATransaction.commit()
                } else {
                    self.liveFailed = doc
                }
                self.updateOverlays()
            }
        }
    }

    /// What lies behind `reach` (canvas units) of the anchored backdrop, and where that piece lies (canvas units).
    private func anchoredPiece(_ store: Store, picture: CGImage?, anchored a: CGRect, reach: CGRect, pixelsPerUnit: CGFloat) -> (CGImage, CGRect)? {
        if let picture {
            return BackdropPicture.piece(of: picture, viewWidth: a.width, rect: reach.offsetBy(dx: -a.minX, dy: -a.minY),
                                         standIn: Self.stageColor(store)).map { ($0.0, $0.1.offsetBy(dx: a.minX, dy: a.minY)) }
        }
        return nil
    }

    /// Which picture `picture` is, for the keys above: the backdrop's serial (a movie's next frame may take the memory of
    /// one gone before, so its identity alone could pass for a frame already shown), else its identity.
    private static func pictureKey(_ store: Store, _ picture: CGImage?) -> String {
        guard let picture else { return "-" }
        if let b = store.backdrop, b.image === picture { return "#\(b.serial)" }
        return "\(ObjectIdentifier(picture))"
    }

    /// The backdrop fixed to the view as the view shows it, at the screen's pixels: what the live tile is handed
    /// pieces of.
    private func viewBackdrop(_ store: Store, picture: CGImage?, scale: CGFloat) -> (key: String, image: CGImage)? {
        let w = Int((bounds.width * scale).rounded()), h = Int((bounds.height * scale).rounded())
        guard w > 0, h > 0 else { return nil }
        let key = "\(store.backdropKind) \(Self.pictureKey(store, picture)) \(w)×\(h) \(store.backdropPlacement)"
        if let b = shownBackdrop, b.key == key { return b }
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: Rasterizer.sRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        let all = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.setFillColor(Self.stageColor(store))
        ctx.fill(all)
        if let picture {   // (the view is flipped; the bitmap's origin is its bottom-left)
            let r = pictureAtFit(store, picture: picture)
            ctx.draw(picture, in: CGRect(x: r.minX * scale, y: CGFloat(h) - r.maxY * scale, width: r.width * scale, height: r.height * scale))
        }
        guard let image = ctx.makeImage() else { return nil }
        shownBackdrop = (key, image)
        return shownBackdrop
    }

    // MARK: Outlines

    // As Icon Composer's canvas: while the pointer is over an item (a layer's shape on the canvas, or a row in the
    // sidebar), the selection is outlined around its own shape in the accent colour (the document's is the icon's
    // edge) and the hovered item, when it is another, in a light colour. Nothing otherwise: at rest, over the canvas's
    // empty parts or the rest of the window. Shapes, sizes and colours: `ShapeOutlines` (shared with the exploded view).
    // Clicking picks the topmost layer whose shape (not its frame) is under the pointer, as Icon Composer's.

    private var hovered: Selection?       // on the canvas
    private var ringCache: [String: CGPath] = [:]   // outlines at a zoom, in view points from the canvas's corner
    private static let selectionWidth = ShapeOutlines.selectionWidth, hoverWidth = ShapeOutlines.hoverWidth, outlineGap = ShapeOutlines.gap
    /// Icon Composer draws an outline at its item's depth: under the layers above it, seen through their glass. Vitro's
    /// icon is one image, so the parts under those layers' shapes are drawn faint instead: measured where the
    /// selection's outline passes under Create ML's front letters, (103, 223, 253) over (128, 249, 251), 28 % of it.
    private static let underOpacity: CGFloat = 0.28

    private static func outlineColors() -> (selection: CGColor, hover: CGColor) { ShapeOutlines.colors() }
    private func shape(_ doc: SceneDocument, _ gi: Int, _ li: Int) -> CGPath { ShapeOutlines.shared.shape(doc, gi, li) }
    private func shapeHit(_ doc: SceneDocument, at p: CGPoint) -> (group: Int, layer: Int)? { ShapeOutlines.shared.hit(doc, at: p) }
    private func shapePath(_ doc: SceneDocument, _ item: Selection) -> CGPath? { ShapeOutlines.shared.path(doc, item) }

    /// The layers above an item, as one area in preview units (nil: none).
    private func above(_ doc: SceneDocument, _ item: Selection) -> CGPath? {
        var from: (Int, Int)
        switch item {
        case .canvas: return nil
        case .group(let id): guard let gi = doc.groupIndex(id) else { return nil }; from = (gi + 1, 0)
        case .layer(let id): guard let (gi, li) = doc.indices(ofLayer: id) else { return nil }; from = (gi, li + 1)
        }
        let o = doc.previewInset
        let t = CGAffineTransform(translationX: o, y: o)
        let all = CGMutablePath()
        for gi in from.0..<doc.groups.count where doc.groups[gi].visible {
            for li in (gi == from.0 ? from.1 : 0)..<doc.groups[gi].layers.count where doc.groups[gi].layers[li].visible {
                all.addPath(shape(doc, gi, li), transform: t)
            }
        }
        return all.isEmpty ? nil : all
    }

    /// An outline in two parts, view points from the canvas's corner: where nothing lies over it, and under the
    /// layers above its item.
    private func outline(_ doc: SceneDocument, _ item: Selection, k: CGFloat, width: CGFloat) -> (clear: CGPath, under: CGPath?)? {
        guard let band = ring(doc, item, k: k, width: width) else { return nil }
        guard let over = above(doc, item) else { return (band, nil) }
        var t = CGAffineTransform(scaleX: k, y: k)
        guard let cover = over.copy(using: &t)?.normalized() else { return (band, nil) }
        let key = "under \(item) \(k) \(width) \(band.boundingBoxOfPath) \(cover.boundingBoxOfPath)"
        if let c = ringCache[key], let u = ringCache[key + " u"] { return (c, u.isEmpty ? nil : u) }
        let clear = band.subtracting(cover), under = band.intersection(cover)
        ringCache[key] = clear
        ringCache[key + " u"] = under
        return (clear, under.isEmpty ? nil : under)
    }

    /// The band `width` points wide around an item's shape, outside it, in view points from the canvas's corner.
    private func ring(_ doc: SceneDocument, _ item: Selection, k: CGFloat, width: CGFloat) -> CGPath? {
        let key = "\(item) \(k) \(width) \(doc.previewInset)"
        guard let path = shapePath(doc, item) else { return nil }
        var t = CGAffineTransform(scaleX: k, y: k)
        guard let scaled = path.copy(using: &t) else { return nil }
        let cacheKey = key + " \(scaled.boundingBoxOfPath)"   // (moved or resized: another box)
        if let r = ringCache[cacheKey] { return r }
        let filled = scaled.normalized()   // the shapes as one area (a group's layers overlap)
        func grown(_ d: CGFloat) -> CGPath { filled.copy(strokingWithWidth: 2 * d, lineCap: .round, lineJoin: .round, miterLimit: 10).union(filled) }
        let band = grown(Self.outlineGap + width).subtracting(grown(Self.outlineGap))
        if ringCache.count > 64 { ringCache.removeAll() }
        ringCache[cacheKey] = band
        return band
    }

    private func updateHover(at v: CGPoint?) {
        guard let store else { return }
        var found: Selection?
        var at = CGPoint.zero
        if let v, canvasRect.contains(v) {
            let rect = canvasRect, k = viewScale, doc = store.document, o = doc.previewInset
            let p = CGPoint(x: (v.x - rect.minX) / k - o, y: (v.y - rect.minY) / k - o)
            at = p
            if let (gi, li) = shapeHit(doc, at: p) { found = .layer(doc.groups[gi].layers[li].id) }
        }
        guard found != hovered else { return }
        if LaunchEnvironment.values["VITRO_HOVERLOG"] != nil {
            let name: String = switch found {
            case .layer(let id)?: store.document.indices(ofLayer: id).map { store.document.groups[$0.group].layers[$0.layer].name } ?? "?"
            case .canvas?: "canvas"
            default: "-"
            }
            print("hover: \(name) at \(at)"); fflush(stdout)
        }
        hovered = found
        updateOverlays()
    }

    private func updateOutlines(_ store: Store, canvas rect: CGRect, k: CGFloat) {
        let doc = store.document
        let hover = hovered ?? store.sidebarHover
        let selected = store.selectedItems
        let colors = Self.outlineColors()
        // As Icon Composer's (measured, pointer at rest over each part of the window): outlines only while an item is
        // hovered (a layer's shape on the canvas, or a row in the sidebar): the selection's, and the hovered one's
        // when it is another. Nothing over the canvas's empty parts or anywhere else.
        let showSelected = hover != nil && !selected.isEmpty
        for l in [selectionLayer, hoverLayer, selectionUnder, hoverUnder] { l.frame = CGRect(origin: rect.origin, size: .zero) }
        selectionLayer.fillColor = colors.selection
        selectionUnder.fillColor = colors.selection
        hoverLayer.fillColor = colors.hover
        hoverUnder.fillColor = colors.hover
        // Every selected item's outline (several selected: each its own).
        var sel: (clear: CGMutablePath, under: CGMutablePath)?
        if showSelected {
            for item in selected {
                guard let o = outline(doc, item, k: k, width: Self.selectionWidth) else { continue }
                if sel == nil { sel = (CGMutablePath(), CGMutablePath()) }
                sel!.clear.addPath(o.clear)
                if let u = o.under { sel!.under.addPath(u) }
            }
        }
        let hov = hover.map { !selected.contains($0) } == true ? hover.flatMap { outline(doc, $0, k: k, width: Self.hoverWidth) } : nil
        selectionLayer.path = sel?.clear
        selectionUnder.path = sel.map { $0.under.isEmpty ? nil : $0.under } ?? nil
        hoverLayer.path = hov?.clear
        hoverUnder.path = hov?.under
    }

    // MARK: Free Transform

    private func updateTransform(_ store: Store, canvas rect: CGRect, k: CGFloat) {
        let on = store.freeTransforming
        if on != wasTransforming {
            wasTransforming = on
            if on, window?.firstResponder !== self { window?.makeFirstResponder(self) }   // Return and Escape come here
        }
        if on && transformOp == nil {   // at rest: the box follows the document (undo, the inspector, the arrow keys)
            transform = FreeTransform.begin(store.document, layerIDs: store.selectedLayerIDs, groupIDs: store.selectedGroupIDs)
            transformBox = transform?.box
            if transform == nil { DispatchQueue.main.async { [weak store] in store?.endFreeTransform(cancel: false) } }
        }
        guard on, let t = transform, let box = transformBox else {
            transform = nil
            transformBox = nil
            transformOp = nil
            transformLine.path = nil
            transformHandles.path = nil
            if transformCursor { transformCursor = false; NSCursor.arrow.set() }
            return
        }
        let accent = NSColor.controlAccentColor.cgColor
        transformLine.strokeColor = accent
        transformHandles.strokeColor = accent
        let line = CGMutablePath()
        line.addLines(between: box.corners.map { transformView($0, rect: rect, k: k) })
        line.closeSubpath()
        transformLine.path = line
        let handles = CGMutablePath()
        for (ux, uy) in t.handles {
            let v = transformView(box.point(Double(ux), Double(uy)), rect: rect, k: k)
            handles.addRect(CGRect(x: v.x - 4, y: v.y - 4, width: 8, height: 8))
        }
        transformHandles.path = handles
    }

    private func transformView(_ p: CGPoint, rect: CGRect, k: CGFloat) -> CGPoint {
        let o = store?.document.previewInset ?? 0
        return CGPoint(x: rect.minX + (p.x + o) * k, y: rect.minY + (p.y + o) * k)
    }

    /// The handle under a view point.
    private func transformHandle(at v: CGPoint) -> (Int, Int)? {
        guard let t = transform, let box = transformBox else { return nil }
        let rect = canvasRect, k = viewScale
        return t.handles.first { h in
            let p = transformView(box.point(Double(h.0), Double(h.1)), rect: rect, k: k)
            return abs(p.x - v.x) <= 6 && abs(p.y - v.y) <= 6
        }
    }

    /// Over a handle: the system's frame resize cursor pointing the way the handle faces on screen (a turned box's
    /// handles turn with it); outside a box that turns: a turning arrow (the system has no rotation cursor).
    private func updateTransformCursor(_ event: NSEvent) {
        guard let store, store.freeTransforming, let t = transform, let box = transformBox else { return }
        let v = convert(event.locationInWindow, from: nil)
        if let h = transformHandle(at: v) { Self.resizeCursor(box, h).set() }
        else if !box.contains(canvasPoint(event)) && t.turns {
            let p = canvasPoint(event)
            Self.turnCursor(facing: atan2(p.y - box.center.y, p.x - box.center.x)).set()
        }
        else { NSCursor.arrow.set() }
        transformCursor = true
    }

    private static func resizeCursor(_ box: FreeTransform.Box, _ h: (Int, Int)) -> NSCursor {
        // The handle's direction from the centre, unstretched (a corner is diagonal however long the box), turned.
        let a = atan2(Double(h.1), Double(h.0)) + box.angle * .pi / 180
        // Eight sectors of 45° from the right, clockwise (y down).
        let positions: [NSCursor.FrameResizePosition] = [.right, .bottomRight, .bottom, .bottomLeft, .left, .topLeft, .top, .topRight]
        let sector = Int(((a / (.pi / 4)).rounded()).truncatingRemainder(dividingBy: 8) + 8) % 8
        return NSCursor.frameResize(position: positions[sector], directions: .all)
    }

    /// The turning cursor, its arc bowing away from the box (`facing`: the pointer's direction from the box's centre,
    /// radians, y down), in 45° steps; one image per step.
    private static func turnCursor(facing: Double) -> NSCursor {
        let step = Int(((facing + .pi / 2) / (.pi / 4)).rounded()) & 7
        if let known = turnCursors[step] { return known }
        let cursor = NSCursor(image: turnArrow(turn: Double(step) * .pi / 4), hotSpot: NSPoint(x: 12, y: 12))
        turnCursors[step] = cursor
        return cursor
    }
    private static var turnCursors: [Int: NSCursor] = [:]

    /// A curved double-headed arrow drawn as macOS draws its cursors: black lines, a white outline round them and a
    /// soft shadow (no disc behind). Drawn bowing up, then turned `turn` clockwise about its centre. 24 × 24 pt, vector:
    /// sharp at any backing scale.
    static func turnArrow(turn: Double) -> NSImage {
        NSImage(size: NSSize(width: 24, height: 24), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            // The arc: upper part of a circle about (12, 18.3), radius 8.6, from 140° to 40° (y down, so up is −sin). Each
            // end runs on straight along the arc's tangent before its head: a head on the curve itself had its inner
            // stroke nearer the line than its outer one (the curve bends towards one side).
            let c = CGPoint(x: 12, y: 18.3), r = 8.6, ends = (140.0, 40.0), straight = 3.0, leg = 4.2   // centred on (12, 12): turns in place
            func point(_ deg: Double) -> CGPoint { let a = deg * .pi / 180; return CGPoint(x: c.x + r * cos(a), y: c.y - r * sin(a)) }
            let path = CGMutablePath()
            path.addArc(center: c, radius: r, startAngle: -ends.0 * .pi / 180, endAngle: -ends.1 * .pi / 180, clockwise: false)
            for deg in [ends.0, ends.1] {
                let end = point(deg), a = deg * .pi / 180
                let out = deg > 90 ? CGVector(dx: -sin(a), dy: -cos(a)) : CGVector(dx: sin(a), dy: cos(a))   // along the arc, outward
                let tip = CGPoint(x: end.x + straight * out.dx, y: end.y + straight * out.dy)
                path.move(to: end)
                path.addLine(to: tip)
                // The head: two strokes from the tip, 45° either side of straight back.
                let back = atan2(-out.dy, -out.dx)
                for side in [-1.0, 1.0] {
                    let b = back + side * .pi / 4
                    path.move(to: tip)
                    path.addLine(to: CGPoint(x: tip.x + leg * cos(b), y: tip.y + leg * sin(b)))
                }
            }
            var t = CGAffineTransform(translationX: 12, y: 12).rotated(by: turn).translatedBy(x: -12, y: -12)
            guard let turned = path.copy(using: &t) else { return false }
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 2, color: CGColor(gray: 0, alpha: 0.35))
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
            ctx.setLineWidth(4.6)
            ctx.addPath(turned)
            ctx.strokePath()
            ctx.restoreGState()
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
            ctx.setLineWidth(2)
            ctx.addPath(turned)
            ctx.strokePath()
            return true
        }
    }

    // MARK: Gradient dots

    /// The selected layer's gradient as Icon Composer's canvas shows it: a dot at its start and one at its end (the
    /// axis in the layer's drawn frame), each in its colour; dragging one moves that end.
    private func gradientEnds(_ doc: SceneDocument, _ id: UUID) -> (fill: Fill, frame: CGRect, mirrored: Bool)? {
        guard let (gi, li) = doc.indices(ofLayer: id), doc.groups[gi].visible else { return nil }
        let g = doc.groups[gi], l = g.layers[li]
        guard l.visible, l.fill.kind == .gradient else { return nil }
        return (l.fill, doc.drawnFrame(of: l, in: g), doc.mirrored(l, in: g))
    }

    private func dotPoint(_ axis: GradientAxis, end: Int, frame f: CGRect, mirrored: Bool) -> CGPoint {
        var x = end == 0 ? axis.x0 : axis.x1
        if mirrored { x = 1 - x }
        return CGPoint(x: f.minX + x * f.width, y: f.minY + (end == 0 ? axis.y0 : axis.y1) * f.height)
    }

    private func updateGradientDots(_ store: Store, canvas rect: CGRect, k: CGFloat) {
        let doc = store.document, o = doc.previewInset
        guard case .layer(let id)? = store.selection, let g = gradientEnds(doc, id) else {
            for d in gradientDots { d.isHidden = true }
            return
        }
        let colors = g.fill.drawnColors ?? (g.fill.color, g.fill.color2)
        for (i, dot) in gradientDots.enumerated() {
            let p = dotPoint(g.fill.axis ?? GradientAxis(), end: i, frame: g.frame, mirrored: g.mirrored)
            dot.isHidden = false
            dot.position = CGPoint(x: rect.minX + (p.x + o) * k, y: rect.minY + (p.y + o) * k)
            let c = i == 0 ? colors.0 : colors.1
            dot.sublayers?.first?.backgroundColor = CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
        }
    }

    /// A press on one of the dots: which end.
    private func dotHit(_ v: CGPoint) -> Int? {
        gradientDots.indices.first { i in !gradientDots[i].isHidden && hypot(gradientDots[i].position.x - v.x, gradientDots[i].position.y - v.y) <= 9 }
    }

    /// Dots on the crossings of the selected group (or the selected layer's group) when its style marks them:
    /// white = layer order, accent = flipped, hollow = merged.
    private func updateMarkers(_ store: Store, canvas: CGRect, k: CGFloat) {
        var groupID: UUID?
        switch store.selection {
        case .group(let id): groupID = id
        case .layer(let id): groupID = store.document.indices(ofLayer: id).map { store.document.groups[$0.group].id }
        default: break
        }
        let doc = store.document
        let markers = groupID.flatMap { id -> [CrossingMarker]? in
            guard let gi = doc.groupIndex(id), doc.groups[gi].visible, doc.groups[gi].crossings.marksCrossings else { return nil }
            return store.crossingMarkers.filter { $0.group == id }
        } ?? []
        let points = markers.map { CGPoint(x: canvas.minX + $0.center.x * k, y: canvas.minY + $0.center.y * k) }
        let changed = shownMarkers.count != markers.count || zip(shownMarkers, zip(markers, points)).contains { $0.marker != $1.0 || $0.at != $1.1 }
        guard changed else { return }
        shownMarkers = Array(zip(markers, points))
        markerLayer.sublayers = shownMarkers.map { m, p in
            let dot = CAShapeLayer()
            let r: CGFloat = 6
            dot.path = CGPath(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r), transform: nil)
            dot.lineWidth = 2
            switch m.state {
            case .normal:
                dot.fillColor = CGColor(gray: 1, alpha: 0.95); dot.strokeColor = CGColor(gray: 0, alpha: 0.55)
            case .flipped:
                dot.fillColor = NSColor.controlAccentColor.cgColor; dot.strokeColor = CGColor(gray: 1, alpha: 0.95)
            case .merged:
                dot.fillColor = CGColor(gray: 0, alpha: 0.25); dot.strokeColor = CGColor(gray: 1, alpha: 0.9)
                dot.lineDashPattern = [2, 2]
            }
            dot.shadowOpacity = 0.3; dot.shadowRadius = 1.5; dot.shadowOffset = .zero
            return dot
        }
        removeAllToolTips()
        for (m, p) in shownMarkers {
            let tip = switch m.state {
            case .normal: "Click to flip"
            case .flipped: "Click to merge"
            case .merged: "Click to restore layer order"
            }
            addToolTip(CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16), owner: tip as NSString, userData: nil)
        }
    }


    /// The stage as one colour (a picture's average): the preview grid's background.
    static func stageColor(_ store: Store) -> CGColor {
        switch store.backdropKind {
        case .solid: store.backdropColor.cgColor
        case .picture: store.backdrop?.average ?? store.backdropColor.cgColor
        }
    }

    private static func backdropColor(_ store: Store) -> CGColor {
        switch store.backdropKind {
        case .solid: store.backdropColor.cgColor
        case .picture: store.backdrop?.average ?? store.backdropColor.cgColor
        }
    }

    override func layout() {
        super.layout()
        lastInsets = safeAreaInsets
        updateOverlays()
    }

    // MARK: Mouse

    private func canvasPoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        let rect = canvasRect, k = viewScale, o = store?.document.previewInset ?? 0
        return CGPoint(x: (p.x - rect.minX) / k - o, y: (p.y - rect.minY) / k - o)
    }

    // MARK: Keys

    // Icon Composer's canvas: a click gives it the keyboard, and the arrow keys move the selected layer by a point
    // (its Layout field by one), ten with Shift. Vitro moves a selected group the same way (Edit ▸ Select Parent, ⌘↑,
    // goes from a layer to its group and leaves the canvas the keyboard); Icon Composer's arrow keys do nothing to a
    // group. Presses within half a second of each other undo together, as any run of edits. A selection made in the
    // sidebar leaves the keyboard there: the arrow keys go through its rows, as in Icon Composer.
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if let store, store.freeTransforming, [36, 76, 53].contains(event.keyCode) {   // Return, Enter: applied; Escape: put back
            store.endFreeTransform(cancel: event.keyCode == 53)
            return
        }
        let mods = event.modifierFlags.intersection([.command, .option, .control])
        let step: Double = event.modifierFlags.contains(.shift) ? 10 : 1
        let d: (Double, Double)? = switch event.keyCode {
        case 123: (-step, 0)
        case 124: (step, 0)
        case 125: (0, step)    // y down, as icon.json's translation-in-points and the Layout field
        case 126: (0, -step)
        default: nil
        }
        guard mods.isEmpty, let d, let store, store.nudge(d.0, d.1) else { super.keyDown(with: event); return }
        showNudgeGuides()
    }

    private var nudgeGuidesOff: DispatchWorkItem?
    /// After a press: the guides the moved layer now lines up with exactly (Snap to Guides on), for a moment.
    private func showNudgeGuides() {
        guard let store, store.snapToGuides, case .layer(let id)? = store.selection,
              let (gi, li) = store.document.indices(ofLayer: id) else { return }
        let g = store.document.groups[gi]
        let found = store.snap(store.document.drawnFrame(of: g.layers[li], in: g), dragging: id, threshold: 0.01)
        guides = (found.guidesX, found.guidesY)
        updateOverlays()
        nudgeGuidesOff?.cancel()
        let off = DispatchWorkItem { [weak self] in
            guard let self, self.drag == nil else { return }
            self.guides = ([], []); self.updateOverlays()
        }
        nudgeGuidesOff = off
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: off)
    }

    override func mouseDown(with event: NSEvent) {
        guard let store else { return }
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        if store.freeTransforming, let t = transform, let box = transformBox {
            let v = convert(event.locationInWindow, from: nil), p = canvasPoint(event)
            // A handle scales, outside turns: drawn turned in memory until the drag ends (no rotated files meanwhile).
            if let h = transformHandle(at: v) {
                transformOp = .scale(h)
                LayerRotation.setPreviewing(Set(t.layers.map(\.id)))
                return
            }
            if box.contains(p) {   // inside: moves the selection as any drag does; a double-click applies
                if event.clickCount == 2 { store.endFreeTransform(cancel: false); return }
                if let primary = t.layers.first?.id ?? t.groups.first?.id { drag = makeDrag(grab: p, primary: primary, alone: nil) }
                return
            }
            if t.turns {
                transformOp = .turn(p)
                LayerRotation.setPreviewing(Set(t.layers.map(\.id)))
                return
            }
            store.endFreeTransform(cancel: false)   // outside a box that cannot turn: applied, and the click goes on
        }
        // Fit to Grid with Option: a click on a square or circle fits to it (on mouse up); a drag fits into the
        // rectangle dragged out.
        if event.modifierFlags.contains(.option), store.showGrid, store.canFitToGrid {
            regionStart = canvasPoint(event)
            region = nil
            drag = nil
            return
        }
        let v = convert(event.locationInWindow, from: nil)
        if let end = dotHit(v), case .layer(let id)? = store.selection {
            dotDrag = (id, end)
            drag = nil
            return
        }
        if let hit = shownMarkers.min(by: { hypot($0.at.x - v.x, $0.at.y - v.y) < hypot($1.at.x - v.x, $1.at.y - v.y) }),
           hypot(hit.at.x - v.x, hit.at.y - v.y) <= 9 {
            store.cycleCrossing(hit.marker)
            drag = nil
            return
        }
        let p = canvasPoint(event)
        if let (gi, li) = shapeHit(store.document, at: p) {
            // ⌘ or ⇧ adds the layer to the selection or takes it out (Icon Composer's canvas); a plain click selects it
            // alone, unless it is already among several selected, which then all move with it.
            let item = Selection.layer(store.document.groups[gi].layers[li].id)
            let toggling = !event.modifierFlags.intersection([.command, .shift]).isEmpty
            if toggling {
                store.toggleSelected(item)
                guard store.selectedItems.contains(item) else { drag = nil; return }
            } else if !store.selectedItems.contains(item) {
                store.selection = item
            }
            drag = makeDrag(grab: p, primary: store.document.groups[gi].layers[li].id, alone: !toggling && store.isMultiSelection ? item : nil)
        } else {
            let inside = CGRect(origin: .zero, size: store.document.canvas).contains(p)
            store.selection = inside ? .canvas : nil
            drag = nil
        }
    }

    /// Icon Composer's canvas context menu: the layer under the pointer is selected first (the canvas outside them).
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let store else { return nil }
        let p = canvasPoint(event)
        if let (gi, li) = shapeHit(store.document, at: p) {
            let item = Selection.layer(store.document.groups[gi].layers[li].id)
            if !store.selectedItems.contains(item) { store.selection = item }
        } else if CGRect(origin: .zero, size: store.document.canvas).contains(p) {
            store.selection = .canvas
        } else {
            return nil
        }
        return CanvasMenu.make(store)
    }

    override func mouseDragged(with event: NSEvent) {
        if let op = transformOp, let t = transform, let store {
            let p = canvasPoint(event), flags = event.modifierFlags
            // Snap to Guides, as when moving; holding Command drags freely.
            let snapping = store.snapToGuides && !flags.contains(.command)
            let doc: SceneDocument, box: FreeTransform.Box
            switch op {
            case .scale(let h):
                let lines = snapping ? store.snapTargets(excluding: t.movedLayerIDs) : nil
                let snap = lines.map { FreeTransform.Snap(x: $0.x, y: $0.y, threshold: 6 / viewScale) }
                let r = t.scaled(handle: h, to: p, proportional: flags.contains(.shift), fromCentre: flags.contains(.option), snap: snap)
                (doc, box) = (r.0, r.1)
                guides = (r.guides.x, r.guides.y)
            case .turn(let grab):
                (doc, box) = t.turned(grab: grab, to: p, snap: flags.contains(.shift), catches: snapping)
            }
            transformBox = box
            store.document = doc
            updateOverlays()
            return
        }
        if let d = dotDrag, let store, let g = gradientEnds(store.document, d.layer), g.frame.width > 0, g.frame.height > 0 {
            let p = canvasPoint(event)
            var x = (p.x - g.frame.minX) / g.frame.width, y = (p.y - g.frame.minY) / g.frame.height
            if g.mirrored { x = 1 - x }
            var axis = g.fill.axis ?? GradientAxis()
            if d.end == 0 { axis.x0 = x; axis.y0 = y } else { axis.x1 = x; axis.y1 = y }
            store.editLayer(d.layer) { $0.fill.axis = axis }
            return
        }
        if let start = regionStart, let store {
            let r = IconGrid.region(from: start, to: canvasPoint(event), canvas: store.document.canvas, tolerance: 10 / viewScale)
            region = r.width * viewScale >= 4 && r.height * viewScale >= 4 ? r : nil
            updateOverlays()
            return
        }
        guard let store, var d = drag else { return }
        let p = canvasPoint(event)
        // Whole canvas units, as before (layer positions stayed whole while dragging); a snap may add a fraction.
        let dx = (p.x - d.grab.x).rounded(), dy = (p.y - d.grab.y).rounded()
        if dx != 0 || dy != 0 { d.moved = true; drag = d }
        func moved(_ dx: Double, _ dy: Double) -> SceneDocument {
            var doc = store.document
            for g in d.groups {   // a group's offset is before its scale
                guard let gi = doc.groupIndex(g.id) else { continue }
                let s = doc.groups[gi].scale != 0 ? doc.groups[gi].scale : 1
                doc.groups[gi].x = g.start.x + dx / s
                doc.groups[gi].y = g.start.y + dy / s
            }
            for l in d.layers {   // layer positions are before their group's scale
                guard let (gi, li) = doc.indices(ofLayer: l.id) else { continue }
                let s = doc.groups[gi].scale != 0 ? doc.groups[gi].scale : 1
                doc.groups[gi].layers[li].x = l.start.x + dx / s
                doc.groups[gi].layers[li].y = l.start.y + dy / s
            }
            return doc
        }
        var doc = moved(dx, dy)
        guides = ([], [])
        // Snap to Guides (Arrange menu), on the layer grabbed; holding Command drags freely.
        if store.snapToGuides && !event.modifierFlags.contains(.command), let (gi, li) = doc.indices(ofLayer: d.primary) {
            let snapped = store.snap(doc.drawnFrame(of: doc.groups[gi].layers[li], in: doc.groups[gi]), dragging: d.primary, threshold: 6 / viewScale)
            if snapped.offset != .zero { doc = moved(dx + snapped.offset.width, dy + snapped.offset.height) }
            guides = (snapped.guidesX, snapped.guidesY)
        }
        store.document = doc
        updateOverlays()
    }

    /// The drag of the selection, grabbed at `grab` by `primary`: the selected groups, and the selected layers not in
    /// them (a ring or edge highlight follows others and is left out).
    private func makeDrag(grab: CGPoint, primary: UUID, alone: Selection?) -> Drag? {
        guard let store else { return nil }
        let doc = store.document
        let groupIDs = store.selectedGroupIDs.filter { doc.groupIndex($0) != nil }
        var layers: [(UUID, CGPoint)] = []
        for id in Set(store.selectedLayerIDs + [primary]) {
            guard let (gi, li) = doc.indices(ofLayer: id), !groupIDs.contains(doc.groups[gi].id) else { continue }
            let l = doc.groups[gi].layers[li]
            if !l.followsOthers { layers.append((id, CGPoint(x: l.x, y: l.y))) }
        }
        let groups = groupIDs.compactMap { id in doc.groupIndex(id).map { (id, CGPoint(x: doc.groups[$0].x, y: doc.groups[$0].y)) } }
        return Drag(grab: grab, primary: primary, layers: layers, groups: groups, alone: alone)
    }

    override func mouseUp(with event: NSEvent) {
        dotDrag = nil
        if transformOp != nil {
            // The drag is over: drawn from the rotated file again, made once, for the angle it ended on.
            transformOp = nil
            guides = ([], [])
            LayerRotation.setPreviewing([])
            store?.commitUndo()
            store?.render()
            updateOverlays()
        }
        if regionStart != nil {
            if let r = region { store?.fitToRegion(r) }
            else if let t = fitTarget { store?.fitToGrid(t, keepCentre: event.modifierFlags.contains(.shift)) }
            regionStart = nil
            region = nil
            updateOverlays()
        }
        if let d = drag, !d.moved, let alone = d.alone { store?.selection = alone }   // clicked, not dragged: it alone
        drag = nil
        if !guides.x.isEmpty || !guides.y.isEmpty { guides = ([], []); updateOverlays() }
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            zoom(by: 1 + event.scrollingDeltaY * 0.01, at: convert(event.locationInWindow, from: nil))
        } else if store?.zoom != nil {   // Fit keeps the canvas centred
            pan.x += event.scrollingDeltaX
            pan.y += event.scrollingDeltaY
            updateOverlays()
        }
    }

    /// Self-test only (`--pan`): pans as scrolling does.
    func setPan(_ p: CGPoint) {
        guard store?.zoom != nil else { return }
        pan = p
        updateOverlays()
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, at: convert(event.locationInWindow, from: nil))
    }

    /// Zooms around a view point; switches from Fit to an explicit zoom.
    private func zoom(by factor: CGFloat, at point: CGPoint) {
        guard let store else { return }
        let old = viewScale
        let new = min(max(old * factor, 0.05), 8)
        let rect = canvasRect
        let anchor = CGPoint(x: (point.x - rect.minX) / old, y: (point.y - rect.minY) / old)
        store.zoom = new
        let after = canvasRect   // keep the canvas point under the cursor in place
        pan.x += point.x - (after.minX + anchor.x * new)
        pan.y += point.y - (after.minY + anchor.y * new)
        updateOverlays()
    }

    // Files from the Finder (DroppedArtwork.swift).
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { DroppedArtwork.files(sender).isEmpty ? [] : .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { store?.drop(DroppedArtwork.files(sender)) ?? false }
}

/// Holds the canvas as the document of a scroll view that never scrolls (the canvas pans and zooms itself), so
/// the toolbar draws its standard scroll edge effect over the canvas, as over Icon Composer's. The scroll view takes
/// the window's insets (the toolbar, the glass sidebars) as Icon Composer's does, and the canvas, always the whole
/// clip view, lies under them: content under the toolbar is what turns the edge effect on (with no insets nothing
/// was under it and the toolbar had no band; Icon Composer's is 0.43 over its 0.4 canvas).
final class CanvasScrollView: NSScrollView {
    let canvas = CanvasNSView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        hasVerticalScroller = false
        hasHorizontalScroller = false
        verticalScrollElasticity = .none
        horizontalScrollElasticity = .none
        automaticallyAdjustsContentInsets = true
        documentView = canvas
    }

    required init?(coder: NSCoder) { fatalError() }

    override func tile() {
        super.tile()
        canvas.frame = contentView.bounds   // the document is always exactly the visible area: nothing to scroll
    }
}

struct CanvasView: NSViewRepresentable {
    @ObservedObject var store: Store

    func makeNSView(context: Context) -> CanvasScrollView {
        let scroll = CanvasScrollView()
        let view = scroll.canvas
        view.store = store
        store.frameSink = { [weak view] image in view?.show(image) }
        BlendMenuPreview.start(store)
        store.canvasSink = { [weak view] in view?.updateOverlays() }
        store.panSink = { [weak view] p in view?.setPan(p) }
        store.resendFrame()
        return scroll
    }

    func updateNSView(_ scroll: CanvasScrollView, context: Context) {
        let view = scroll.canvas
        if !NSEdgeInsetsEqual(view.safeAreaInsets, view.lastInsetsSeen) { view.needsLayout = true }
        view.updateOverlays()
    }
}

/// The canvas's context menu (Icon Composer's, measured 2026-11-28): the sidebar's items, then Bring and Send for the
/// layer, with Option for its group (alternate items).
@MainActor enum CanvasMenu {
    final class Item: NSMenuItem {
        var run: () -> Void = {}
        convenience init(_ title: String, enabled: Bool = true, alternate: Bool = false, _ run: @escaping () -> Void) {
            self.init(title: L(title), action: #selector(fire), keyEquivalent: "")
            target = self
            isEnabled = enabled
            self.run = run
            if alternate { isAlternate = true; keyEquivalentModifierMask = .option } else { keyEquivalentModifierMask = [] }
        }
        @objc func fire() { run() }
    }

    static func make(_ store: Store) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let item: Bool = { if case .layer? = store.selection { true } else if case .group? = store.selection { true } else { false } }()
        menu.addItem(Item("Cut", enabled: item) { store.cutSelection() })
        menu.addItem(Item("Copy", enabled: item) { store.copySelection() })
        menu.addItem(Item("Paste", enabled: store.canPasteItem) { store.pasteItem() })
        menu.addItem(Item("Duplicate", enabled: item) { store.duplicateSelection() })
        menu.addItem(.separator())
        menu.addItem(Item("Delete", enabled: item) { store.deleteSelection() })
        menu.addItem(.separator())
        menu.addItem(Item("Copy Style", enabled: item) { store.copyStyle() })
        if store.copiedStyle != nil { menu.addItem(Item("Paste Style", enabled: store.canPasteStyle) { store.pasteStyle() }) }
        guard case .layer(let id)? = store.selection else { return menu }
        menu.addItem(.separator())
        // New Layer from Intersection ▸ the layers this one overlaps (Intersection.swift).
        let partners = store.intersectionPartners(id)
        let sub = NSMenu()
        sub.autoenablesItems = false
        for p in partners { sub.addItem(Item(p.name) { store.addIntersection(id, p.id) }) }
        let parent = NSMenuItem(title: L("New Layer from Intersection"), action: nil, keyEquivalent: "")
        parent.submenu = sub
        parent.isEnabled = !partners.isEmpty
        menu.addItem(parent)
        menu.addItem(.separator())
        let group = store.document.indices(ofLayer: id).map { store.document.groups[$0.group].id }
        func onGroup(_ how: Store.Arrange) {
            guard let group else { return }
            store.selection = .group(group)
            store.arrange(how)
            store.selection = .layer(id)
        }
        for (title, how) in [("Bring {} Forward", Store.Arrange.forward), ("Bring {} to Front", .front),
                             ("Send {} Backward", .backward), ("Send {} to Back", .back)] {
            menu.addItem(Item(title.replacingOccurrences(of: "{}", with: "Layer")) { store.arrange(how) })
            menu.addItem(Item(title.replacingOccurrences(of: "{}", with: "Group"), enabled: group != nil, alternate: true) { onGroup(how) })
        }
        return menu
    }
}
