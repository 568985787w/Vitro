import SwiftUI

/// A value a panel shows. Publishes only when the value really changes, so a panel observes exactly what it
/// displays. Observing the whole Store made every document change re-lay-out the toolbar, sidebar, inspector
/// and menu bar (40–80 ms on the main thread, 20 times a second while dragging).
final class Snapshot<T: Equatable>: ObservableObject {
    @Published private(set) var value: T
    init(_ value: T) { self.value = value }
    func update(_ new: T) { if new != value { value = new } }
}

/// The light dial's own state (its own snapshot: turning it must not re-lay-out the toolbar): the renderer's angle, and
/// the generation, whose default light the dial shows while the angle is 0 (Auto).
struct LightState: Equatable {
    var angle = 0.0
    var generation = 27
}

struct ToolbarState: Equatable {
    var generation = 27
    var showGrid = false
    var gridStyle = GridStyle.dark
    var canvas = CGSize(width: 1920, height: 1080)
    var appearance = Appearance.default
    var tint = Tint()
    var platform = Platform.square
    var platforms: [Platform] = []   // what the icon is made for (empty: not an icon)
    var squares: SquarePlatforms?   // its "iOS, macOS" mode (nil: off, or not an icon)
    var rightToLeft = false
    var canPreviewRightToLeft = false   // some layer mirrors (`SceneDocument.anythingMirrors`)
    var chain: VariantChain { VariantChain(platform: platform, appearance: appearance) }
}

struct RenderState: Equatable {
    var lightAngle = 0.0
    var lightIntensity = 1.0
    var generation = 27
    var refractionFrom27 = false
    var uses26 = false   // some group renders in 26 (the scene's generation or a group's own)
    var refracts26 = false   // some visible group in 26 has refraction on: 27 Refraction has something to do
    var steps = 0x7f8
    var showStats = false
    // The document settings at the top of the pane (`DocumentSections`).
    var canvas = CGSize(width: 1920, height: 1080)
    var icon = false
    var mirrorAssets: Bool?
    var displayP3 = false
    var glassMaps = GlassMapsView.off   // View ▸ Glass Maps, also in the Document pane (`RenderPane.glassMapsSection`)
}

struct CommandState: Equatable {
    var canUndo = false, canRedo = false, canDelete = false
    var showStats = false, inspectorVisible = true
    var canCopyStyle = false, canPasteStyle = false, canAlign = false, canDistribute = false, canFitToGrid = false
    var canRotate = false, canSplit = false, canMerge = false, canCombine = false, canConvertText = false
    var canTransform = false, transforming = false
    var canFitToFourGroups = false
    var showGrid = false, snapToGuides = true
    var exploded = false
    var previewGrid = false
    var isIcon = false, bakeEffects = false
    var rightToLeft = false
    var canPreviewRightToLeft = false
    var backdropFollows = true
    var sidebarVisible = true
    var generation = 27
    var canSelectParent = false
    var hasVideo = false, videoPlaying = false   // the movie Playback works (the scene's, else the backdrop's)
    var sceneVideo = false                       // the scene's background is a movie (Export Video…)
    var glassMaps = GlassMapsView.off
}

/// What the sidebar shows: structure, names, visibility and thumbnail sources. A thumbnail shows its layer where it
/// lies on the canvas, as Icon Composer's do; that place (`spot`, the frame in the unit square) is kept on the
/// thumbnail's own pixel grid, so dragging a layer refreshes the sidebar only when its thumbnail would change.
struct SidebarState: Equatable {
    struct Layer: Equatable, Identifiable { var id: UUID; var name: String; var visible: Bool; var thumb: LayerModel; var spot: CGRect }
    struct Group: Equatable, Identifiable { var id: UUID; var name: String; var visible: Bool; var layers: [Layer] }
    var title = "Untitled"     // the root row shows the scene's name, like Icon Composer's icon row
    var groups: [Group] = []   // bottom to top, like the document
    var tooManyGroups = false  // an icon showing more than four: the Fit to Four Groups button under the list

    init() {}
    init(_ d: SceneDocument, title: String, tooManyGroups: Bool = false) {
        self.title = title
        self.tooManyGroups = tooManyGroups
        groups = d.groups.map { g in
            Group(id: g.id, name: g.name, visible: g.visible, layers: g.layers.map { l in
                var thumb = l
                (thumb.x, thumb.y, thumb.scale, thumb.opacity, thumb.name) = (0, 0, 1, 1, "")
                let f = d.frame(of: l, in: g), grid = ThumbnailView.pixels
                func snap(_ v: Double, _ size: Double) -> Double { (v / size * grid).rounded() / grid }
                let spot = CGRect(x: snap(f.minX, d.canvasWidth), y: snap(f.minY, d.canvasHeight),
                                  width: snap(f.width, d.canvasWidth), height: snap(f.height, d.canvasHeight))
                return Layer(id: l.id, name: l.name, visible: l.visible, thumb: thumb, spot: spot)
            })
        }
    }
}

/// The zoom menu's reading: the canvas's zoom in whole percent, and whether it is at Fit.
struct ZoomReading: Equatable {
    var percent: Int
    var fitted: Bool
}

enum InspectorContent: Equatable {
    case none                           // the selection is gone (for the moment until it is updated)
    case canvas(Fill, StyleVariants?)   // the root's Color, also with nothing selected (its document settings are in the Document pane: RenderState)
    case group(GroupModel, generation: Int, mono: Bool, mirrors: Bool, icon: Bool)   // layers left out: moving a layer does not touch the group's sections
    case layer(LayerModel, mirrors: Bool, icon: Bool)   // mirrors: what the layer inherits (its group's or the document's)
    // Several selected (MultiSelection.swift), the one last clicked first: layers, groups, or both (then only what
    // they share: Opacity, Visible, Layout, as Icon Composer's).
    case layers([LayerModel], mirrors: Bool, icon: Bool)
    case groups([GroupModel], generation: Int, mono: Bool, mirrors: Bool, icon: Bool)
    case items(layers: [LayerModel], groups: [GroupModel], icon: Bool)
}
