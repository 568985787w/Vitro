import SwiftUI

/// Left pane, laid out like Icon Composer's outline: the root row, then groups (front first) with their layers
/// (SidebarOutline.swift: an AppKit outline view with SwiftUI cells, as Icon Composer's), and the add and remove
/// buttons under it.
struct Sidebar: View {
    @ObservedObject var store: Store   // selection, expansion and renaming (document changes do not publish here)
    @ObservedObject var state: Snapshot<SidebarState>

    init(store: Store) {
        self.store = store
        state = store.sidebarState
    }

    var body: some View {
        VStack(spacing: 0) {
            SidebarOutline(store: store, state: state.value, selected: store.selectedItems, expanded: store.expanded, renaming: store.renaming)
            if state.value.tooManyGroups { fitGroups }
            bar
        }
    }

    /// Under the list while the icon shows more than four groups: `vitro fit-groups` as a button.
    private var fitGroups: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Icon Composer and Xcode support up to four groups.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Fit to Four Groups") { store.fitToFourGroups() }
                .controlSize(.small)
                .help("Merge neighboring groups until four remain")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    /// Add and remove, under the list: Icon Composer's list stops above them, where Vitro's rows ran on under the bar.
    private var bar: some View {
            HStack(spacing: 0) {
                Menu {
                    Button("Group") { store.addGroup() }
                    Button("Image…") { store.addImage() }
                    Divider()
                    Button("Shape") { store.addShape() }
                    Menu("More Shapes") {
                        ForEach(ShapeSpec.Kind.allCases.filter { $0 != .rectangle }) { k in Button(k.title) { store.addShape(k) } }
                    }
                    Button("Text") { store.addText() }
                    Button("Concentric Ring") { store.addConcentricRing() }
                    Button("Blueprint Grid") { store.addBlueprintGrid() }
                    Menu("Edge Highlight") {
                        Button("Around Selection") { store.addEdgeHighlight(each: false) }
                        Button("For Each Layer") { store.addEdgeHighlight(each: true) }
                    }
                } label: {
                    Image(systemName: "plus").frame(width: 26, height: 32).contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .menuIndicator(.hidden)
                .frame(width: 26, height: 32)
                .help("Add a group or layer")
                Button { store.deleteSelection() } label: {
                    Image(systemName: "minus").frame(width: 32, height: 40).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(!store.canDelete)
                .help("Remove the selected group or layer")
                Spacer()
            }
            .padding(.leading, 4)
            .frame(height: 40)
            .frame(height: 48, alignment: .bottom)
    }
}

/// Icon Composer's eye at the end of a sidebar row: shown on hover and on the selected row, and always while the
/// item is hidden (as a crossed-out eye).
struct VisibilityButton: View {
    let visible: Bool
    let shown: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Image(systemName: visible ? "eye" : "eye.slash")
                .font(.system(size: 12))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .opacity(shown || !visible ? 1 : 0)
        .padding(.trailing, 4)
        .help(visible ? "Hide" : "Show")
        .accessibilityLabel(visible ? "Hide" : "Show")
    }
}

/// Icon Composer's layer thumbnail (measured on its captures): 34 pt with a 1 pt border, inside it the whole canvas as
/// a 5 × 5 checkerboard and the layer where it lies on it. Cached by the bitmap key and the place, so panel refreshes
/// stay cheap.
struct ThumbnailView: View {
    let layer: LayerModel
    let spot: CGRect   // the layer's frame on the canvas, unit square
    static let side: CGFloat = 32           // inside the border
    static let pixels: Double = 64          // the canvas's width on the thumbnail, in pixels (2×)
    private static let cache = NSCache<NSString, NSImage>()
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        ZStack {
            Checkerboard(cells: 5, light: Color(white: dark ? 0.173 : 0.906), dark: Color(white: dark ? 0.282 : 0.737))
                .frame(width: Self.side, height: Self.side)
            if let image = thumbnail {
                Image(nsImage: image).interpolation(.high).frame(width: Self.side, height: Self.side)
            }
        }
        .padding(1)
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color(white: dark ? 0.467 : 0.518), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .frame(width: 34, height: 34)
    }

    private var thumbnail: NSImage? {
        var plain = layer
        plain.scale = 1
        let key = (Rasterizer.key(plain, pixelScale: 0) + "|\(spot.minX),\(spot.minY),\(spot.width),\(spot.height)") as NSString
        if let hit = Self.cache.object(forKey: key) { return hit }
        guard let image = Rasterizer.thumbnail(for: layer, at: spot, pixels: Self.pixels) else { return nil }
        Self.cache.setObject(image, forKey: key)
        return image
    }
}

/// Mid-grey checkerboard (light enough to read dark art, dark enough for white art): squares of `size`, or `cells`
/// squares across (the top left one `light`).
struct Checkerboard: View {
    var size: CGFloat = 5
    var cells: Int? = nil
    var light = Color(white: 0.72)
    var dark = Color(white: 0.56)
    var body: some View {
        Canvas { context, canvasSize in
            let size = cells.map { canvasSize.width / CGFloat($0) } ?? size
            context.fill(Path(CGRect(origin: .zero, size: canvasSize)), with: .color(light))
            var path = Path()
            var y: CGFloat = 0, row = 0
            while y < canvasSize.height - 0.01 {
                var x: CGFloat = row % 2 == 0 ? size : 0
                while x < canvasSize.width - 0.01 { path.addRect(CGRect(x: x, y: y, width: size, height: size)); x += size * 2 }
                y += size; row += 1
            }
            context.fill(path, with: .color(dark))
        }
    }
}

/// A name that becomes editable on double-click or when `requested` (Return on the selected row), as Icon
/// Composer renames in place. Return or leaving the field keeps the new name, Escape keeps the old one.
struct RenamableText: View {
    let name: String
    var requested = false
    var began: () -> Void = {}
    var ended: (_ byKey: Bool) -> Void = { _ in }
    let commit: (String) -> Void
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if editing {
                TextField("", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { finish(keep: true, byKey: true) }
                    .onExitCommand { finish(keep: false, byKey: true) }
                    .onChange(of: focused) { _, now in if !now { finish(keep: true, byKey: false) } }
                    .onAppear { focused = true }
            } else {
                Text(name)
                    .lineLimit(1)
                    .onTapGesture(count: 2) { start(); began() }
            }
        }
        .onAppear { if requested { start() } }
        .onChange(of: requested) { _, now in if now { start() } }
    }

    private func start() {
        guard !editing else { return }
        draft = name
        editing = true
    }

    private func finish(keep: Bool, byKey: Bool) {
        guard editing else { return }
        editing = false
        ended(byKey)
        let trimmed = draft.trimmingCharacters(in: .whitespaces)
        if keep, !trimmed.isEmpty, trimmed != name { commit(trimmed) }
    }
}
