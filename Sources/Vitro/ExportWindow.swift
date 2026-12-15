import AppKit
import SwiftUI

// File ▸ Export To ▸ Icon Set… (⌥⇧⌘E): a window of its own, as File ▸ Import Icon…'s browser, with a large preview of
// what is exported in front (`ExportStage`, as Premiere Pro's export preview), the appearances in a strip under it, each
// with a tick saying whether it is exported; the settings in the window's inspector (`ExportInspector`): a preset, then
// sections closed at first whose headers say what they are set to (as Lightroom's Export dialog), and the number of
// images and their size with the Export button at the bottom (as Final Cut's Share). The editor stays as it is.

enum ExportWindow {
    static let windowID = "exportIconSet"

    /// The export window, if it is open.
    static var window: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(windowID) == true && $0.isVisible }
    }

    /// Brings the window forward if it is open, else opens it.
    static func open(_ store: Store) {
        if let w = window { w.makeKeyAndOrderFront(nil); return }
        store.exportRequest += 1   // ContentView opens the window (openWindow needs a view's environment)
    }
}

/// The export window: the preview, and the settings in the inspector. The icon's name is its title; the toolbar has
/// the size shown (a pop-up), the platform (an icon for both), the background and, while the frame is cut, the full
/// frame to compare with, and the settings' own button over them.
///
/// (The toolbar must fit: when a button did not, at about this window's width, the toolbar laid itself out again every
/// frame and every animation in the window stuttered, 2026-12-09. So the size is a pop-up, not six segments as wide as
/// "1024 px" each, and the window is never narrower than the whole toolbar.)
struct ExportWindowView: View {
    let store: Store
    @ObservedObject var session: ExportSession
    @ObservedObject var doc: Snapshot<SceneDocument>
    @AppStorage("exportBackground") private var background = ExportBackground.automatic
    @AppStorage("exportShowSettings") private var showSettings = true

    init(store: Store) {
        self.store = store
        session = store.exportSession
        doc = store.exportDocument
    }

    private var platforms: [Platform] { ExportSession.platforms(doc.value) }
    private var platform: Platform { session.shownPlatform(doc.value) }
    private var frameCut: Bool { !(session.settings.frame ?? .full).isFull }

    /// A picture for the canvas background (the main window's Image Background too), shown on the preview.
    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        let done: (NSApplication.ModalResponse) -> Void = { r in
            guard r == .OK, let url = panel.url else { return }
            BackdropPictures.remember(url)
            store.backdropURL = url
            store.backdropKind = .picture
            background = .canvas
        }
        if let w = ExportWindow.window { panel.beginSheetModal(for: w, completionHandler: done) } else { done(panel.runModal()) }
    }

    var body: some View {
        ExportStage(store: store, session: session, doc: doc, backdrop: store.exportBackdrop)
            // (Wide enough for the title and the whole toolbar, the platform included: no button goes to the overflow.)
            .frame(minWidth: 620, minHeight: 560)
            .toolbar {
                ToolbarItem {
                    let full = ExportSession.fullPixels(doc.value, platform)
                    Menu {
                        Picker("Size", selection: $session.size) {
                            ForEach(ExportSession.sizes, id: \.self) { s in
                                Text(verbatim: s.map { "\($0) px" } ?? "Full Size, \(full) px").tag(s)
                                if s == nil { Divider() }
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Text(verbatim: "\(session.size ?? full) px").monospacedDigit()
                    }
                    .accessibilityLabel("Size")
                    .help("Preview size (⌘1–⌘6)")
                }
                if platforms.count > 1 {
                    ToolbarItem {
                        Menu {
                            Picker("Platform", selection: Binding(get: { platform }, set: { session.platform = $0 })) {
                                ForEach(platforms, id: \.self) { p in
                                    Text(p.title).tag(p)
                                }
                            }
                            .pickerStyle(.inline)
                        } label: {
                            Label("Platform", systemImage: [.iOS: "iphone", .macOS: "macbook", .watch: "applewatch"][platform] ?? "macbook.and.iphone")
                        }
                        .help("Platform")
                    }
                }
                ToolbarItem {
                    Menu {
                        Picker("Background", selection: $background) {
                            ForEach(ExportBackground.allCases, id: \.self) { b in
                                Label(b.title, systemImage: b.symbol).tag(b)
                                if b == .automatic { Divider() }
                            }
                        }
                        .pickerStyle(.inline)
                        Divider()
                        Button("Choose Image…") { chooseImage() }
                        Button("Reset Image Position") { store.backdropPlacement = BackdropPlacement() }
                    } label: {
                        Label("Background", systemImage: background.symbol)
                    }
                    .help("Preview background")
                }
                // Only while the frame is cut: dashed, the frame as exported; solid, the whole frame shown.
                if frameCut {
                    ToolbarItem {
                        Toggle(isOn: $session.compareFull) {
                            Label("Compare with Full Frame", systemImage: session.compareFull ? "app" : "app.dashed")
                        }
                        .toggleStyle(.button)
                        .help(session.compareFull ? "Show as exported" : "Compare with the full frame (or hold ⌥)")
                    }
                }
            }
            .inspector(isPresented: $showSettings) {
                ExportInspector(store: store)
                    .inspectorColumnWidth(min: 320, ideal: 340, max: 440)
                    .toolbar {
                        ToolbarItem {
                            Button { showSettings.toggle() } label: { Label("Settings", systemImage: "sidebar.trailing") }
                                .help(showSettings ? "Hide the settings" : "Show the settings")
                        }
                    }
            }
            .onChange(of: frameCut) { _, cut in if !cut { session.compareFull = false } }
            .navigationTitle(store.windowTitle)
            .navigationSubtitle("Export Icon Set")
            .onAppear { store.exportWindowOpen = true }
            .onDisappear { store.exportWindowOpen = false }
    }
}

/// What the export window shows and exports, kept by the store between visits (the settings between launches too).
final class ExportSession: ObservableObject {
    /// (Without the Mac's desktop shadow: the window has no switch for it, so one left on from before goes off.
    /// `vitro export iconset --mac-shadow` still draws it.)
    @Published var settings: ExportSettings = { var s = ExportSettings.load(); s.macShadow = false; return s }() {
        didSet { if settings != oldValue { settings.save() } }
    }
    @Published var appearance = Appearance.default   // the one in the large preview
    @Published var platform = Platform.square
    @Published var size: Int?                         // the preview's pixels; nil: the full canvas
    @Published var matrixOpen = false                 // Sizes ▸ Choose per Appearance…
    @Published var tiles: [Appearance: CGImage] = [:] // the strip's pictures, for the per-appearance sheet's heads too
    @Published var bytesPerPixel: [Appearance: Double] = [:]   // of the preview's PNG in each appearance seen, for the estimate
    var lastFolder: URL?
    let exporter = IconSetExporter()

    @Published var compareFull = false                // the toolbar's Compare with Full Frame (or ⌥ held)

    static let sizes: [Int?] = [nil, 256, 128, 64, 32, 16]

    /// What the icon is made for (its platform alone when it says nothing).
    static func platforms(_ d: SceneDocument) -> [Platform] {
        let p = IconFile.platforms(of: d)
        return p.isEmpty ? [d.platform] : p
    }
    /// The platform shown: the one picked, if the icon is still made for it.
    func shownPlatform(_ d: SceneDocument) -> Platform {
        let p = Self.platforms(d)
        return p.contains(platform) ? platform : p[0]
    }
    /// The full canvas's pixels: 1024, a watch icon's 1088.
    static func fullPixels(_ d: SceneDocument, _ p: Platform) -> Int {
        ExportColumn.all(for: d, custom: "").first { $0.full && $0.platforms.contains(p) }?.pixels ?? Int(d.canvasWidth)
    }
}

/// What the preview stands on, the whole stage. Automatic: light under a light appearance, dark under a dark one, and
/// the canvas's background under Clear and Tinted while they are drawn over it (Look ▸ Clear on Background), so the
/// stage goes on from what their glass shows. Canvas Background: the main window's colour or picture, placed as on the
/// canvas (a custom background is set there: one background, the one Clear on Background draws over). The export is
/// opaque inside the icon shape in every appearance (Automator Application Stub, 2026-12-09): only the corners outside
/// it are transparent, which the checkerboard shows.
enum ExportBackground: String, CaseIterable {
    case automatic, light, dark, canvas, checker
    var title: String {
        switch self {
        case .automatic: "Automatic"; case .light: "Light"; case .dark: "Dark"; case .canvas: "Canvas Background"; case .checker: "Checkerboard"
        }
    }
    var symbol: String {
        switch self {
        case .automatic: "circle.lefthalf.filled"; case .light: "sun.max"; case .dark: "moon"; case .canvas: "photo"
        case .checker: "rectangle.pattern.checkered"
        }
    }
    /// The one drawn: Automatic resolved for the appearance.
    func resolved(_ a: Appearance, clearOnBackground: Bool) -> ExportBackground {
        guard self == .automatic else { return self }
        if a.isMono && clearOnBackground { return .canvas }
        return a.isDark ? .dark : .light
    }
}

/// A preset: which appearances at which sizes.
struct ExportPreset: Identifiable {
    let id: String
    let title: String
    let pick: (Appearance, ExportColumn) -> Bool

    static func all(current: Appearance, platform: Platform) -> [ExportPreset] {
        [
            ExportPreset(id: "appStore", title: "App Store (Default, 1024 px)") { a, c in a == .default && c.id == "full" },
            ExportPreset(id: "current", title: "Current Appearance, Full Size") { a, c in a == current && c.full && c.platforms.contains(platform) },
            ExportPreset(id: "allFull", title: "All Appearances, Full Size") { _, c in c.full },
            ExportPreset(id: "mac", title: "Mac Set (Default)") { a, c in a == .default && c.device == .mac },
            ExportPreset(id: "ios", title: "iOS Set (Default)") { a, c in a == .default && (c.device == .iPhone || c.device == .iPad) },
            ExportPreset(id: "everything", title: "All Appearances, All Sizes") { _, _ in true },
        ]
    }

    func cells(_ columns: [ExportColumn]) -> Set<String> {
        Set(Appearance.allCases.flatMap { a in columns.filter { pick(a, $0) }.map { ExportSettings.key(a, $0) } })
    }
}

extension ExportSettings {
    /// The ticked cells among `columns` (a size typed in and taken out again leaves its cells behind).
    func cells(in columns: [ExportColumn]) -> Set<String> {
        Set(Appearance.allCases.flatMap { a in columns.map { Self.key(a, $0) } }).intersection(cells)
    }

    func exports(_ a: Appearance, _ columns: [ExportColumn]) -> Bool { columns.contains { cells.contains(Self.key(a, $0)) } }

    /// Ticks or unticks an appearance. Unticked, its sizes are put aside and come back when it is ticked again; ticked
    /// with none put aside, it gets the sizes the other appearances have (or the full size).
    mutating func setExports(_ a: Appearance, _ on: Bool, columns: [ExportColumn]) {
        let mine = Set(columns.map { Self.key(a, $0) })
        if on {
            let back = (parked ?? []).intersection(mine)
            if !back.isEmpty {
                cells.formUnion(back)
            } else {
                let others = columns.filter { c in Appearance.allCases.contains { $0 != a && cells.contains(Self.key($0, c)) } }
                let pick = others.isEmpty ? Array(columns.filter(\.full).prefix(1)) : others
                cells.formUnion(pick.map { Self.key(a, $0) })
            }
            parked?.subtract(mine)
        } else {
            let gone = cells.intersection(mine)
            cells.subtract(mine)
            parked = (parked ?? []).union(gone)
        }
        if parked?.isEmpty == true { parked = nil }
    }

    /// Whether a group of sizes is ticked for every exported appearance (true), none (false) or some (nil).
    func state(of group: [ExportColumn], columns: [ExportColumn]) -> Bool? {
        let exported = Appearance.allCases.filter { exports($0, columns) }
        let keys = exported.flatMap { a in group.map { Self.key(a, $0) } }
        let on = keys.filter(cells.contains).count
        return on == 0 ? false : on == keys.count ? true : nil
    }

    /// Ticks or unticks a group of sizes for every exported appearance (for `fallback` when none is).
    mutating func set(_ group: [ExportColumn], _ on: Bool, columns: [ExportColumn], fallback: Appearance) {
        var targets = Appearance.allCases.filter { exports($0, columns) }
        if targets.isEmpty { targets = [fallback] }
        let keys = targets.flatMap { a in group.map { Self.key(a, $0) } }
        if on { cells.formUnion(keys) } else { cells.subtract(keys) }
    }

    /// Only what changes how an image looks (the preview's key: ticking sizes must not render it again).
    var look: ExportSettings {
        var s = self
        s.cells = []; s.custom = ""; s.parked = nil; s.subfolders = false; s.overview = false; s.icns = false
        return s
    }

    /// The number of images an export writes.
    func imageCount(_ columns: [ExportColumn], mirrors: Bool) -> Int {
        let ticked = cells(in: columns)
        return columns.reduce(0) { n, c in n + Appearance.allCases.filter { ticked.contains(Self.key($0, c)) }.count * c.platforms.count }
            * (mirrors && direction == .both ? 2 : 1)
    }
}

extension ExportColumn {
    /// The columns grouped by section, in order.
    static func sections(_ columns: [ExportColumn]) -> [(String, [ExportColumn])] {
        var out: [(String, [ExportColumn])] = []
        for c in columns {
            if out.last?.0 == c.section { out[out.count - 1].1.append(c) } else { out.append((c.section, [c])) }
        }
        return out
    }
}

// MARK: - The preview

/// The large preview: the icon as exported, in the appearance picked in the strip under it, at
/// the full canvas or a small size shown magnified pixel by pixel; on a checkerboard, light or dark. Holding Option shows
/// the full frame when the shape or rim is left out.
struct ExportStage: View {
    let store: Store
    @ObservedObject var session: ExportSession
    @ObservedObject var doc: Snapshot<SceneDocument>
    @ObservedObject var backdrop: Snapshot<IconBackdrop?>   // the canvas's, as it tells its engine
    @StateObject private var renderer = ExportModeRenderer()
    @AppStorage("exportBackground") private var background = ExportBackground.automatic
    @State private var comparing = false
    @State private var pictureFrame = CGRect.zero   // the preview's, in the window: the canvas background follows it
    @State private var monitor: Any?
    @State private var hovering = false
    @State private var moveStart: BackdropPlacement?    // while dragging the picture
    @State private var zoomStart: BackdropPlacement?    // while pinching it
    @Environment(\.displayScale) private var displayScale

    private var platform: Platform { session.shownPlatform(doc.value) }
    private var columns: [ExportColumn] { ExportColumn.all(for: doc.value, custom: session.settings.custom) }
    private var frameCut: Bool { !(session.settings.frame ?? .full).isFull }
    /// The full frame shown: the toolbar's button, or ⌥ held.
    private var showingFull: Bool { frameCut && (comparing || session.compareFull) }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { g in
                picture(in: g.size)
                    .frame(width: g.size.width, height: g.size.height)
                    .contentShape(Rectangle())
            }
            .padding(.horizontal, 32)
            .padding(.top, 24)
            .padding(.bottom, 14)
            // The canvas background's picture: dragged to move it, pinched or scrolled to scale it, the icon still.
            .gesture(moveGesture, including: movable ? .all : .subviews)
            .simultaneousGesture(zoomGesture, including: movable ? .all : .subviews)
            .onHover { hovering = $0 }
            .pointerStyle(movable ? (moveStart == nil ? .grabIdle : .grabActive) : nil)
            caption
                .padding(.bottom, 10)
            strip
                .padding(.bottom, 16)
        }
        .background { stageBackground.ignoresSafeArea().animation(.easeInOut(duration: 0.25), value: shown) }
        .background { sizeShortcuts }
        .onAppear {
            request()
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .scrollWheel]) { e in
                if e.type == .flagsChanged { comparing = e.modifierFlags.contains(.option); return e }
                return scrolled(e) ? nil : e
            }
        }
        .onDisappear {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
        .onChange(of: key) { _, _ in request() }
        .onChange(of: renderer.bytesPerPixel) { _, v in if let v { session.bytesPerPixel[v.appearance] = v.bytes } }
        .onReceive(renderer.$tiles) { session.tiles = $0 }
    }

    private var fullPixels: Int { ExportSession.fullPixels(doc.value, platform) }

    // MARK: Moving the picture

    /// The canvas background's picture is on the stage: it can be moved and scaled there.
    private var movable: Bool { shown == .canvas && backdrop.value?.picture != nil }
    /// Stage points a canvas unit: the preview is the whole render, the canvas and its inset.
    private var pointsPerUnit: CGFloat {
        var d = doc.value
        d.platform = platform
        return pictureFrame.width / max(d.previewCanvas.width, 1)
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { v in
                let start = moveStart ?? store.backdropPlacement
                if moveStart == nil { moveStart = start }
                move(start, by: v.translation)
            }
            .onEnded { _ in moveStart = nil }
    }

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { v in
                let start = zoomStart ?? store.backdropPlacement
                if zoomStart == nil { zoomStart = start }
                zoom(start, to: start.scale * v.magnification)
            }
            .onEnded { _ in zoomStart = nil }
    }

    private func move(_ start: BackdropPlacement, by t: CGSize) {
        let k = max(pointsPerUnit, 0.0001)
        var p = start
        p.offset.width += t.width / k
        p.offset.height += t.height / k
        store.backdropPlacement = p
    }

    private func zoom(_ start: BackdropPlacement, to scale: Double) {
        store.backdropPlacement = start.scaled(to: min(max(scale, BackdropPlacement.scales.lowerBound), BackdropPlacement.scales.upperBound))
    }

    /// Over the preview, with the picture movable: a trackpad's two-finger scroll moves it, a mouse wheel scales it.
    private func scrolled(_ e: NSEvent) -> Bool {
        guard movable, hovering, e.window === ExportWindow.window else { return false }
        if e.hasPreciseScrollingDeltas {
            move(store.backdropPlacement, by: CGSize(width: e.scrollingDeltaX, height: e.scrollingDeltaY))
        } else {
            let p = store.backdropPlacement
            zoom(p, to: p.scale * exp(Double(e.scrollingDeltaY) * 0.04))
        }
        return true
    }

    /// The picture standing on the stage, its pixels under it. (A soft shadow, but none on the canvas background: the
    /// glass there goes on into it, as on the canvas.)
    @ViewBuilder private func picture(in size: CGSize) -> some View {
        let image = showingFull ? renderer.full ?? renderer.image : renderer.image
        if let image {
            let px = CGFloat(image.width), room = max(min(size.width, size.height - 22), 1)
            // The full canvas fits, never larger than its own pixels; a small size at a whole number of screen pixels a pixel.
            let side = session.size == nil ? min(room, px / displayScale) : px * max(1, (room * displayScale / px).rounded(.down)) / displayScale
            VStack(spacing: 10) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(session.size == nil ? .high : .none)
                    .frame(width: side, height: side)
                    .shadow(color: .black.opacity(shown == .canvas ? 0 : 0.16), radius: 10, y: 3)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { pictureFrame = $0 }
                    .accessibilityLabel("Preview, \(session.appearance.title)")
                Text(verbatim: "\(image.width) × \(image.height) px")
                    .font(.system(size: 11)).monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(.background.opacity(0.7)))
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    /// ⌘1 to ⌘6: the sizes in the toolbar's pop-up, in order.
    private var sizeShortcuts: some View {
        ZStack {
            ForEach(Array(ExportSession.sizes.enumerated()), id: \.offset) { i, s in
                Button("") { session.size = s }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    private var caption: some View {
        let exported = session.settings.exports(session.appearance, columns)
        var text = session.appearance.title
        if !exported { text += " · not exported" }
        return HStack(spacing: 10) {
            Text(text).foregroundStyle(.secondary)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(.background.opacity(0.7)))
    }

    // Every appearance: click to preview it, its tick to export it or not.
    private var strip: some View {
        HStack(spacing: 6) {
            ForEach(Appearance.allCases, id: \.self) { a in
                let selected = a == session.appearance
                let exported = session.settings.exports(a, columns)
                VStack(spacing: 4) {
                    Button { session.appearance = a } label: {
                        ZStack {
                            if let t = renderer.tiles[a] {
                                Image(decorative: t, scale: 2).interpolation(.high)
                            } else {
                                StripPlaceholder(circle: platform == .watch)
                            }
                        }
                        .frame(width: 44, height: 44)
                        .opacity(exported ? 1 : 0.4)
                        .padding(3)
                        .background(RoundedRectangle(cornerRadius: 12).fill(.primary.opacity(selected ? 0.08 : 0)))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: selected ? 2 : 0))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(a.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .overlay(alignment: .topTrailing) {
                        Button {
                            session.settings.setExports(a, !exported, columns: columns)
                        } label: {
                            Image(systemName: exported ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 14))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(exported ? Color.white : Color.secondary, exported ? Color.accentColor : Color.clear)
                                .background(Circle().fill(.background).padding(1))
                        }
                        .buttonStyle(.plain)
                        .offset(x: 5, y: -5)
                        .accessibilityLabel("Export \(a.title)")
                        .accessibilityValue(exported ? "On" : "Off")
                    }
                    Text(a.title)
                        .font(.system(size: 11))
                        .foregroundStyle(selected ? .primary : .secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
                .frame(minWidth: 64)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }

    private var shown: ExportBackground {
        background.resolved(session.appearance, clearOnBackground: session.settings.clearOnBackdrop)
    }

    /// The whole stage's background. The canvas's colour and picture are laid out as on the canvas, the preview over
    /// the canvas: the part behind the icon is the part its glass shows (Clear on Background). A small size is
    /// shown as large as the full one, so the background stays as it is.
    @ViewBuilder private var stageBackground: some View {
        switch shown {
        case .automatic, .light: Color(white: 0.94)
        case .dark: Color(white: 0.11)
        case .checker:
            Canvas { ctx, size in
                let side: CGFloat = 12
                for y in 0...Int(size.height / side) { for x in 0...Int(size.width / side) where (x + y) % 2 == 0 {
                    ctx.fill(Path(CGRect(x: CGFloat(x) * side, y: CGFloat(y) * side, width: side, height: side)), with: .color(.primary.opacity(0.07)))
                } }
            }
            .background(Color(nsColor: .textBackgroundColor))
        case .canvas:
            let b = backdrop.value
            var d = doc.value
            let _ = d.platform = platform
            let frame = pictureFrame
            GeometryReader { g in
                // (Both frames in the window's space: the background, under the toolbar too, is not inside the stage.)
                let me = g.frame(in: .global)
                Canvas { ctx, _ in
                    guard let b, let picture = b.picture, frame.width > 0 else { return }
                    // Canvas units to this view's points: the preview is the whole render, the canvas and its inset.
                    let k = frame.width / max(d.previewCanvas.width, 1)
                    let r = b.pictureRect
                    let rect = CGRect(x: frame.minX - me.minX + (r.minX + d.previewInset) * k, y: frame.minY - me.minY + (r.minY + d.previewInset) * k,
                                      width: r.width * k, height: r.height * k)
                    ctx.draw(Image(decorative: picture, scale: 1), in: rect)
                }
                .background(Color(cgColor: b?.color ?? CGColor(gray: 0.5, alpha: 1)))
            }
        }
    }

    private var key: ExportModeRenderer.Request {
        let s = session.settings
        let d = doc.value
        let rtl = s.direction == .rightToLeft || (s.direction == .both && d.rightToLeft == true)
        return .init(doc: d, look: s.look, appearance: session.appearance, platform: platform, pixels: session.size,
                     fullPixels: fullPixels, rightToLeft: rtl, backdrop: backdrop.value)
    }

    private func request() { renderer.request(key) }
}

/// Renders the export window's pictures off the main thread, one request at a time (a newer one replaces one not yet
/// started, and one under way stops between pictures): the large preview, the appearances' tiles, and the full frame
/// to compare with. Tiles and the full frame are rendered again only when what they show changed.
final class ExportModeRenderer: ObservableObject {
    struct Request: Equatable {
        var doc: SceneDocument
        var look: ExportSettings
        var appearance: Appearance
        var platform: Platform
        var pixels: Int?
        var fullPixels: Int
        var rightToLeft: Bool
        var backdrop: IconBackdrop?
    }

    @Published private(set) var image: CGImage?
    @Published private(set) var full: CGImage?   // the whole frame, while the shape or rim is left out
    @Published private(set) var tiles: [Appearance: CGImage] = [:]
    struct Measure: Equatable { var appearance: Appearance; var bytes: Double }
    @Published private(set) var bytesPerPixel: Measure?   // the large preview's PNG bytes a pixel

    private let queue = DispatchQueue(label: "vitro.export.mode", qos: .userInitiated)
    private let engine = RenderEngine()
    private let lock = NSLock()
    private var generation = 0
    private var tilesFor: Request?   // queue only: what the tiles show (appearance and size ignored)
    private var fullFor: Request?

    private func current(_ g: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return g == generation }

    func request(_ r: Request) {
        lock.lock(); generation += 1; let g = generation; lock.unlock()
        queue.async { [weak self] in
            guard let self, self.current(g) else { return }
            let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("Vitro Export Preview \(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: scratch) }
            var base = r.doc
            if !r.look.vitroEffects {
                try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
                guard let plain = IconSetExporter.plain(r.doc, in: scratch) else { return }
                base = plain
            }
            let px = r.pixels ?? r.fullPixels
            let column = ExportColumn(id: "preview", section: "", title: "", pixels: px, platform: r.platform,
                                      device: nil, full: r.pixels == nil, token: "")
            func render(_ a: Appearance, _ c: ExportColumn, _ s: ExportSettings) -> CGImage? {
                autoreleasepool {
                    IconSetExporter.render(base, a, c, rightToLeft: r.rightToLeft, tint: s.tint ?? base.tint, settings: s,
                                           backdrop: r.backdrop, engine: self.engine).flatMap(Self.ownCopy)
                }
            }
            // The large preview first.
            let image = render(r.appearance, column, r.look)
            // (Measured at the full size only: small images take more bytes a pixel, and the large ones make up the export.)
            let bpp = r.pixels == nil ? image.flatMap(Self.bytesPerPixel) : nil
            DispatchQueue.main.async { if self.current(g) { self.image = image; if let bpp { self.bytesPerPixel = Measure(appearance: r.appearance, bytes: bpp) } } }
            // The tiles: every appearance, 32 pt.
            var tileKey = r
            tileKey.appearance = .default; tileKey.pixels = nil
            if tilesFor != tileKey {
                var tiles: [Appearance: CGImage] = [:]
                let small = ExportColumn(id: "tile", section: "", title: "", pixels: StripIcons.pixels, platform: r.platform, device: nil, full: false, token: "")
                for a in Appearance.allCases {
                    guard current(g) else { return }
                    if let t = render(a, small, r.look) { tiles[a] = t }
                }
                tilesFor = tileKey
                DispatchQueue.main.async { if self.current(g) { self.tiles = tiles } }
            }
            // The full frame to compare with (only while the frame is cut).
            var whole = r.look
            whole.frame = nil
            if whole == r.look {
                fullFor = nil
                DispatchQueue.main.async { if self.current(g) { self.full = nil } }
            } else if fullFor != r, current(g) {
                let f = render(r.appearance, column, whole)
                fullFor = r
                DispatchQueue.main.async { if self.current(g) { self.full = f } }
            }
        }
    }

    /// The image drawn into pixels of its own (the renderer reuses its memory, and its image can be a part of a larger
    /// buffer). Display P3, 8 bits: only shown on screen.
    private static func ownCopy(_ image: CGImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.displayP3),
              let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()
    }

    /// The image's PNG bytes a pixel: the export's size is estimated from it.
    private static func bytesPerPixel(_ image: CGImage) -> Double? {
        guard image.width >= 64 else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return Double(data.length) / Double(image.width * image.height)
    }
}

// MARK: - The settings

/// The export window's inspector: a preset, then the export's sections, closed at first, each header saying what it
/// is set to; the number of images, their estimated size and the buttons at the bottom.
struct ExportInspector: View {
    let store: Store
    @ObservedObject var session: ExportSession
    @ObservedObject var doc: Snapshot<SceneDocument>
    @ObservedObject var exporter: IconSetExporter
    @AppStorage("exportOpenAppearances") private var openAppearances = false
    @AppStorage("exportOpenSizes") private var openSizes = false
    @AppStorage("exportOpenFrame") private var openFrame = false
    @AppStorage("exportOpenLook") private var openLook = false
    @AppStorage("exportOpenFiles") private var openFiles = false

    init(store: Store) {
        self.store = store
        session = store.exportSession
        doc = store.exportDocument
        exporter = store.exportSession.exporter
    }

    private var settings: ExportSettings { session.settings }
    private var columns: [ExportColumn] { ExportColumn.all(for: doc.value, custom: settings.custom) }
    private var mirrors: Bool { let d = doc.value; return d.groups.contains { g in g.layers.contains { d.mirrorable($0, in: g) } } }
    private var squares: Bool { columns.contains { $0.platform != .watch } }
    private var frame: IconFrame { settings.frame ?? .full }
    private var platform: Platform {
        let p = IconFile.platforms(of: doc.value)
        return p.contains(session.platform) ? session.platform : p.first ?? doc.value.platform
    }

    var body: some View {
        VStack(spacing: 0) {
            InspectorForm {
                InspectorSection(title: "Icon Set", first: true) {
                    PropertyRow("Preset", nil) { presetPicker }
                }
                appearances
                sizes
                frameSection
                look
                files
            }
            Divider()
            footer
        }
        .sheet(isPresented: $session.matrixOpen) { ExportMatrixSheet(session: session, columns: columns, mirrors: mirrors) }
    }

    // MARK: Preset

    private var presets: [ExportPreset] { ExportPreset.all(current: session.appearance, platform: platform) }

    private var presetPicker: some View {
        let ticked = settings.cells(in: columns)
        let matched = presets.first { p in let c = p.cells(columns); return !c.isEmpty && c == ticked }?.id ?? "custom"
        return Picker("Preset", selection: Binding(get: { matched }, set: { id in
            guard let p = presets.first(where: { $0.id == id }) else { return }
            session.settings.cells = p.cells(columns)
            session.settings.parked = nil
        })) {
            ForEach(presets) { Text($0.title).tag($0.id) }
            if matched == "custom" {
                Divider()
                Text("Custom").tag("custom")
            }
        }
        .labelsHidden()
        .fixedSize()
    }

    // MARK: Appearances

    @ViewBuilder private var appearances: some View {
        let n = Appearance.allCases.filter { settings.exports($0, columns) }.count
        Section {
            if openAppearances { ForEach(Appearance.allCases, id: \.self) { a in
                PropertyRow(a.title, nil) {
                    RowSwitch(isOn: Binding(get: { settings.exports(a, columns) }, set: { session.settings.setExports(a, $0, columns: columns) }))
                }
            } }
        } header: {
            DisclosureHeader(title: "Appearances", isOpen: $openAppearances,
                             detail: n == Appearance.allCases.count ? "All" : n == 0 ? "None" : "\(n) of \(Appearance.allCases.count)")
        } footer: {
            Color.clear.frame(height: 0)
        }
    }

    // MARK: Sizes

    @ViewBuilder private var sizes: some View {
        let ticked = settings.cells(in: columns)
        let used = columns.filter { c in Appearance.allCases.contains { ticked.contains(ExportSettings.key($0, c)) } }
        Section {
            if openSizes {
                ForEach(ExportColumn.sections(columns), id: \.0) { section in
                    let state = settings.state(of: section.1, columns: columns)
                    PropertyRow(section.0, nil) {
                        HStack(spacing: 8) {
                            if section.1.count > 1 {
                                Text("\(section.1.count) sizes").foregroundStyle(.secondary)
                            }
                            RowSwitch(isOn: Binding(get: { state == true }, set: { on in
                                session.settings.set(section.1, on, columns: columns, fallback: session.appearance)
                            }))
                            .environment(\.mixedValue, state == nil)
                        }
                    }
                    .help(section.1.map(\.title).joined(separator: "\n"))
                }
                PropertyRow("Other Sizes", nil) {
                    TextField("Other Sizes", text: $session.settings.custom, prompt: Text(verbatim: "e.g. 300, 180"))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 120)
                }
                PropertyRow("Per Appearance", nil) {
                    Button("Choose…") { session.matrixOpen = true }
                }
            }
        } header: {
            DisclosureHeader(title: "Sizes", isOpen: $openSizes, detail: sizesSummary(used))
        } footer: {
            Color.clear.frame(height: 0)
        }
    }

    private func sizesSummary(_ used: [ExportColumn]) -> String {
        if used.isEmpty { return "None" }
        if used.count == 1, used[0].full { return "Full Size" }
        return "\(used.count) sizes"
    }

    // MARK: Frame

    /// One of the frame's switches; the whole frame is stored as nil (older settings had none). The rim's show off
    /// without the shape, as it is exported, keeping what they were set to.
    private func frameSwitch(_ key: WritableKeyPath<IconFrame, Bool>) -> Binding<Bool> {
        Binding(get: { frame[keyPath: key] && (key == \.shape || frame.shape) }, set: {
            var f = frame
            f[keyPath: key] = $0
            session.settings.frame = f.isFull ? nil : f
        })
    }

    @ViewBuilder private var frameSection: some View {
        Section {
            if openFrame {
                PropertyRow("Icon Shape", nil) { RowSwitch(isOn: frameSwitch(\.shape)).accessibilityLabel("Icon Shape") }
                    .help("Off: square corners, not for app icons")
                // The rim goes with the shape: its switches show off and dim, keeping what they were set to.
                Group {
                    PropertyRow("Rim Highlights", nil) { RowSwitch(isOn: frameSwitch(\.rimHighlights)).accessibilityLabel("Rim Highlights") }
                        .help("The light along the icon’s edge")
                    PropertyRow("Rim Edges", nil) { RowSwitch(isOn: frameSwitch(\.rimEdges)).accessibilityLabel("Rim Edges") }
                        .help("The dark line along the icon’s edge")
                }
                .disabled(!frame.shape)
                .opacity(frame.shape ? 1 : 0.45)
            }
        } header: {
            DisclosureHeader(title: "Frame", isOpen: $openFrame, detail: frameSummary)
        } footer: {
            Color.clear.frame(height: 0)
        }
    }

    private var frameSummary: String {
        var parts: [String] = []
        if !frame.shape { parts.append("No Shape") }
        else if !frame.rimHighlights && !frame.rimEdges { parts.append("No Rim") }
        else if !frame.rimHighlights { parts.append("No Rim Highlights") }
        else if !frame.rimEdges { parts.append("No Rim Edges") }
        else { parts.append("Full") }
        return parts.joined(separator: ", ")
    }

    // MARK: Look

    @ViewBuilder private var look: some View {
        let tinted = session.appearance.isTinted || Appearance.allCases.contains { $0.isTinted && settings.exports($0, columns) }
        Section {
            if openLook {
                PropertyRow("Vitro Effects", nil) { RowSwitch(isOn: $session.settings.vitroEffects).accessibilityLabel("Vitro Effects") }
                    .help("Off: as Icon Composer draws it")
                PropertyRow("Clear on Background", nil) { RowSwitch(isOn: $session.settings.clearOnBackdrop).accessibilityLabel("Clear on Background") }
                    .help("Draw Clear and Tinted over the canvas background")
                if tinted {
                    // The main window's tint sliders (`MonoOptions`), flatter for a row.
                    let t = settings.tint ?? doc.value.tint
                    let hue = Tint(position: t.position, strength: 1).color
                    PropertyRow("Tint Color", nil) {
                        GlassSlider(value: tint(\.position), label: "Tint Color", knobColor: MonoOptions.washed(hue, 1), height: 12) {
                            LinearGradient(colors: MonoOptions.spectrum, startPoint: .leading, endPoint: .trailing)
                        }
                        .frame(width: 130)
                    }
                    PropertyRow("Tint Strength", nil) {
                        GlassSlider(value: tint(\.strength), label: "Tint Strength", reversed: true,
                                    knobColor: MonoOptions.washed(hue, 0.55 + 0.45 * t.strength), height: 12) {
                            LinearGradient(colors: [MonoOptions.washed(hue, 0.55), .white], startPoint: .leading, endPoint: .trailing)
                        }
                        .frame(width: 130)
                    }
                }
                if mirrors {
                    PropertyRow("Direction", nil) {
                        Picker("Direction", selection: $session.settings.direction) {
                            ForEach(ExportDirection.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                    }
                }
            }
        } header: {
            DisclosureHeader(title: "Look", isOpen: $openLook, detail: settings.vitroEffects ? "Vitro Effects" : "As Icon Composer")
        } footer: {
            Color.clear.frame(height: 0)
        }
    }

    private func tint(_ path: WritableKeyPath<Tint, Double>) -> Binding<Double> {
        Binding(get: { (settings.tint ?? doc.value.tint)[keyPath: path] }, set: {
            var t = settings.tint ?? doc.value.tint
            t[keyPath: path] = $0
            session.settings.tint = t
        })
    }

    // MARK: Files

    @ViewBuilder private var files: some View {
        Section {
            if openFiles {
                PropertyRow("Folder per Appearance", nil) { RowSwitch(isOn: $session.settings.subfolders).accessibilityLabel("Folder per Appearance") }
                PropertyRow("Overview Image", nil) { RowSwitch(isOn: $session.settings.overview).accessibilityLabel("Overview Image") }
                    .help("All exported images in one picture")
                if squares {
                    PropertyRow(".icns per Appearance", nil) { RowSwitch(isOn: $session.settings.icns).accessibilityLabel(".icns per Appearance") }
                }
            }
        } header: {
            DisclosureHeader(title: "Files", isOpen: $openFiles, detail: filesSummary)
        } footer: {
            Color.clear.frame(height: 0)
        }
    }

    private var filesSummary: String {
        var parts = ["PNG"]
        if settings.subfolders { parts.append("Folders") }
        if settings.overview { parts.append("Overview") }
        if settings.icns && squares { parts.append(".icns") }
        return parts.joined(separator: ", ")
    }

    // MARK: Footer

    private var imageCount: Int { settings.imageCount(columns, mirrors: mirrors) }
    private var icnsCount: Int {
        guard settings.icns, squares else { return 0 }
        return Appearance.allCases.filter { settings.exports($0, columns) }.count * (mirrors && settings.direction == .both ? 2 : 1)
    }

    /// "18 images, 2 .icns · about 14 MB": the PNG bytes a pixel of the preview times the pixels exported.
    private var summary: String {
        let n = imageCount
        var text = "\(n) image\(n == 1 ? "" : "s")"
        if icnsCount > 0 { text += ", \(icnsCount) .icns" }
        // Each appearance at the bytes a pixel its preview took (an appearance not previewed yet: the average of those
        // that were; the dark ones compress better).
        let seen = session.bytesPerPixel
        if !seen.isEmpty, n > 0 {
            let average = seen.values.reduce(0, +) / Double(seen.count)
            let byID = Dictionary(columns.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var bytes = settings.cells(in: columns).reduce(0.0) { sum, k in
                let parts = k.split(separator: "|", maxSplits: 1).map(String.init)
                guard parts.count == 2, let c = byID[parts[1]] else { return sum }
                let bpp = Appearance(rawValue: parts[0]).flatMap { seen[$0] } ?? average
                return sum + Double(c.pixels * c.pixels * c.platforms.count) * bpp
            }
            bytes *= mirrors && settings.direction == .both ? 2 : 1
            for a in Appearance.allCases where icnsCount > 0 && settings.exports(a, columns) {
                bytes += 1_726_720 * (seen[a] ?? average) * (mirrors && settings.direction == .both ? 2 : 1)   // the ten .icns sizes, 16 to 1024 px
            }
            text += " · about " + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        }
        return text
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if exporter.running {
                ProgressView(value: Double(exporter.done), total: Double(max(exporter.total, 1)))
                HStack {
                    Text("\(exporter.done) of \(exporter.total)").monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Button("Stop") { exporter.cancel() }
                }
            } else {
                Text(summary).foregroundStyle(.secondary)
                if let message = exporter.message {
                    HStack(alignment: .firstTextBaseline) {
                        Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        if let folder = session.lastFolder {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                                .controlSize(.small)
                        }
                    }
                }
                HStack {
                    Spacer()
                    Button("Close") { ExportWindow.window?.close() }
                        .keyboardShortcut(.cancelAction)
                    Button("Export…") { export() }
                        .buttonStyle(.borderedProminent)
                        .disabled(imageCount == 0)
                }
            }
        }
        .padding(16)
    }

    private func export() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = session.lastFolder
        panel.prompt = "Export"
        panel.message = "Choose the folder for the icon set."
        guard let window = ExportWindow.window else { return }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let folder = panel.url else { return }
            run(into: folder)
        }
    }

    private func run(into folder: URL) {
        session.lastFolder = folder
        let name = store.fileURL?.deletingPathExtension().lastPathComponent ?? store.title
        exporter.run(store.document, name: name, settings: settings, backdrop: store.engine.iconBackdrop, folder: folder) { _ in }
    }
}

/// Sizes ▸ Choose per Appearance…: every size for every appearance, ticked one by one.
/// Each size for each appearance on its own. A checkbox ticks or unticks many at once: an appearance's at its head, a
/// section's (Mac, iPhone…) in one appearance on the section's line, a size's in every appearance at the line's end,
/// everything in the corner; partly ticked shows as mixed, as Mac checkboxes do.
struct ExportMatrixSheet: View {
    @ObservedObject var session: ExportSession
    let columns: [ExportColumn]
    let mirrors: Bool
    @Environment(\.dismiss) private var dismiss

    private static let nameWidth: CGFloat = 200, cellWidth: CGFloat = 74, rowWidth: CGFloat = 44

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Sizes per Appearance").font(.headline)
                Spacer()
                let n = session.settings.imageCount(columns, mirrors: mirrors)
                Text("\(n) image\(n == 1 ? "" : "s")").foregroundStyle(.secondary).monospacedDigit()
            }
            VStack(spacing: 0) {
                head
                Divider()
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(ExportColumn.sections(columns), id: \.0) { section in
                            sectionLine(section.0, section.1)
                            ForEach(Array(section.1.enumerated()), id: \.element.id) { i, c in
                                sizeLine(c).background(i % 2 == 0 ? Color.primary.opacity(0.035) : .clear)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(height: 400)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5))
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .fixedSize(horizontal: true, vertical: false)
    }

    // The head: everything, then each appearance with its picture, then the rows' column.
    private var head: some View {
        HStack(spacing: 0) {
            check(all { _, _ in true }, "Every appearance at every size") {
                Text("All").fontWeight(.semibold)
            }
            .frame(width: Self.nameWidth, alignment: .leading)
            ForEach(Appearance.allCases, id: \.self) { a in
                VStack(spacing: 4) {
                    Group {
                        if let t = session.tiles[a] { Image(decorative: t, scale: 2).resizable().interpolation(.high) }
                        else { RoundedRectangle(cornerRadius: 5).fill(.quaternary) }
                    }
                    .frame(width: 22, height: 22)
                    Text(a.title).font(.caption.weight(.medium)).lineLimit(1).fixedSize()
                    check(all { b, _ in b == a }, "Every size in \(a.title)") { EmptyView() }
                }
                .frame(width: Self.cellWidth)
            }
            Text("Row").font(.caption).foregroundStyle(.secondary).frame(width: Self.rowWidth)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func sectionLine(_ title: String, _ cs: [ExportColumn]) -> some View {
        let ids = Set(cs.map(\.id))
        return HStack(spacing: 0) {
            Text(title).font(.subheadline.weight(.semibold)).frame(width: Self.nameWidth, alignment: .leading)
            ForEach(Appearance.allCases, id: \.self) { a in
                check(all { b, c in b == a && ids.contains(c.id) }, "Every \(title) size in \(a.title)") { EmptyView() }
                    .frame(width: Self.cellWidth)
            }
            check(all { _, c in ids.contains(c.id) }, "Every \(title) size in every appearance") { EmptyView() }
                .frame(width: Self.rowWidth)
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    private func sizeLine(_ c: ExportColumn) -> some View {
        // "512 pt @2x  (1024 px)": the points, then the pixels quieter.
        let name = c.title.components(separatedBy: " (").first?.trimmingCharacters(in: .whitespaces) ?? c.title
        return HStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(name)
                if name != c.title || c.full { Text(verbatim: "\(c.pixels) px").foregroundStyle(.secondary).monospacedDigit() }
            }
            .frame(width: Self.nameWidth, alignment: .leading)
            ForEach(Appearance.allCases, id: \.self) { a in
                check(all { b, d in b == a && d.id == c.id }, "\(c.title) in \(a.title)") { EmptyView() }
                    .frame(width: Self.cellWidth)
            }
            check(all { _, d in d.id == c.id }, "\(c.title) in every appearance") { EmptyView() }
                .frame(width: Self.rowWidth)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
    }

    /// The cells' keys an appearance and size pick out.
    private func all(_ pick: (Appearance, ExportColumn) -> Bool) -> [String] {
        Appearance.allCases.flatMap { a in columns.filter { pick(a, $0) }.map { ExportSettings.key(a, $0) } }
    }

    /// A checkbox for many cells: ticked when all are, mixed when some are; a click ticks all, or unticks all when all
    /// were ticked. (The mixed state is the checkbox's own, from two sources: "some ticked" and "all ticked". Both set
    /// every cell, in one change to the settings, so the second does nothing.)
    private func check<L: View>(_ keys: [String], _ help: String, @ViewBuilder label: () -> L) -> some View {
        func apply(_ on: Bool) {
            var cells = session.settings.cells
            if on { cells.formUnion(keys) } else { cells.subtract(keys) }
            if cells != session.settings.cells { session.settings.cells = cells }
        }
        let some = Binding(get: { keys.contains(where: session.settings.cells.contains) }, set: apply)
        let every = Binding(get: { !keys.isEmpty && keys.allSatisfy(session.settings.cells.contains) }, set: apply)
        return Toggle(sources: [some, every], isOn: \.self) { label() }
            .toggleStyle(.checkbox)
            .disabled(keys.isEmpty)
            .accessibilityLabel(help)
            .help(help)
    }
}
