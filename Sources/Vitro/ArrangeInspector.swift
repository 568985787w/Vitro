import AppKit
import SwiftUI

// The Arrange inspector (Vitro's own third pane, after Icon Composer's Style and Document): the Arrange menu's commands
// as buttons, so what Vitro adds to arranging (rotate and flip, Fit to Grid, combining shapes, splitting and merging
// layers) has a place in view and not only in a menu. Every button runs the same Store action as its menu item and is
// enabled by the same rule (`CommandState`). The Arrange menu stays as it is.

struct ArrangePane: View {
    let store: Store
    @ObservedObject var state: Snapshot<CommandState>

    init(store: Store) {
        self.store = store
        state = store.commandState
    }

    var body: some View {
        let s = state.value
        InspectorForm {
            InspectorSection(title: "Arrange", first: true) {
                PropertyRow("Order", InspectorIcon(name: "square.3.layers.3d")) {
                    ArrangeButtons {
                        ArrangeButton("Send to Back", symbol: "square.3.layers.3d.bottom.filled", enabled: s.canDelete) { store.arrange(.back) }
                        ArrangeButton("Send Backward", symbol: "square.2.layers.3d.bottom.filled", enabled: s.canDelete) { store.arrange(.backward) }
                        ArrangeButton("Bring Forward", symbol: "square.2.layers.3d.top.filled", enabled: s.canDelete) { store.arrange(.forward) }
                        ArrangeButton("Bring to Front", symbol: "square.3.layers.3d.top.filled", enabled: s.canDelete) { store.arrange(.front) }
                    }
                }
                PropertyRow("Align", InspectorIcon(name: "align.horizontal.left")) {
                    ArrangeButtons {
                        ForEach(AlignEdge.allCases, id: \.self) { e in
                            if e == .top { ArrangeGap() }
                            ArrangeButton(e.title, symbol: e.symbol, enabled: s.canAlign) { store.align(e) }
                        }
                    }
                }
                PropertyRow("Distribute", InspectorIcon(name: "distribute.horizontal.center")) {
                    ArrangeButtons {
                        ForEach(Distribution.allCases, id: \.self) { d in
                            if d == .verticalSpace { ArrangeGap() }
                            ArrangeButton(d.title, symbol: d.symbol, enabled: s.canDistribute) { store.distribute(d) }
                        }
                    }
                }
                PropertyRow("Snap to Guides", InspectorIcon(name: "rectangle.and.hand.point.up.left")) {
                    RowSwitch(isOn: Binding(get: { s.snapToGuides }, set: { store.snapToGuides = $0 }))
                }
            }
            InspectorSection(title: "Rotate and Flip") {
                PropertyRow("Rotate", InspectorIcon(name: "rotate.right")) {
                    ArrangeButtons {
                        ArrangeButton("Rotate Left", symbol: "rotate.left", enabled: s.canRotate) { store.rotate(by: -90) }
                        ArrangeButton("Rotate Right", symbol: "rotate.right", enabled: s.canRotate) { store.rotate(by: 90) }
                    }
                }
                PropertyRow("Flip", InspectorIcon(name: "arrow.trianglehead.left.and.right.righttriangle.left.righttriangle.right")) {
                    ArrangeButtons {
                        ArrangeButton("Flip Horizontal", symbol: "arrow.trianglehead.left.and.right.righttriangle.left.righttriangle.right", enabled: s.canRotate) {
                            store.flip(horizontal: true)
                        }
                        ArrangeButton("Flip Vertical", symbol: "arrow.trianglehead.up.and.down.righttriangle.up.righttriangle.down", enabled: s.canRotate) {
                            store.flip(horizontal: false)
                        }
                    }
                }
            }
            if s.isIcon {
                InspectorSection(title: "Fit to Grid") {
                    // As the menu's: Shift keeps the selection's centre where it is.
                    PropertyRow("Squares", InspectorIcon(name: "square")) {
                        ArrangeButtons {
                            ForEach(GridTarget.allCases.filter { !$0.isCircle }) { t in
                                ArrangeButton(t.title, picture: GridTargetPicture(target: t), enabled: s.canFitToGrid) {
                                    store.fitToGrid(t, keepCentre: NSEvent.modifierFlags.contains(.shift))
                                }
                            }
                        }
                    }
                    PropertyRow("Circles", InspectorIcon(name: "circle")) {
                        ArrangeButtons {
                            ForEach(GridTarget.allCases.filter(\.isCircle)) { t in
                                ArrangeButton(t.title, picture: GridTargetPicture(target: t), enabled: s.canFitToGrid) {
                                    store.fitToGrid(t, keepCentre: NSEvent.modifierFlags.contains(.shift))
                                }
                            }
                        }
                    }
                    PropertyRow("Options", InspectorIcon(name: "slider.horizontal.3")) {
                        Menu("Fit") {
                            CircleFitPicker()
                            RingEdgePicker()
                        }
                        .fixedSize()
                    }
                    ArrangeNote("Option-click a grid square or circle to fit to it. Hold Shift to keep the center.")
                }
            }
            InspectorSection(title: "Combine Shapes") {
                PropertyRow("Outlines", InspectorIcon(name: "square.on.square.intersection.dashed")) {
                    ArrangeButtons {
                        ForEach(PathOperation.allCases) { op in
                            ArrangeButton(op.title, picture: PathOperationPicture(op: op), enabled: s.canCombine) {
                                store.combineSelectedLayers(op)
                            }
                        }
                    }
                }
                // Text layers as vector layers of their outlines (TextLayout.swift); also in the Text section.
                PropertyRow("Text", InspectorIcon(name: "textformat")) {
                    Button("Convert to Shape") { store.convertTextToShape() }
                        .disabled(!s.canConvertText)
                        .help("Text can’t be edited afterward")
                }
            }
            InspectorSection(title: "Layers") {
                PropertyRow("Split", InspectorIcon(name: "square.split.2x1")) {
                    Menu("Split into Layers") {
                        ForEach(SVGSplit.Mode.allCases, id: \.self) { m in Button(m.title) { store.splitLayer(by: m) } }
                    }
                    .fixedSize()
                    .disabled(!s.canSplit)
                }
                PropertyRow("Merge", InspectorIcon(name: "arrow.trianglehead.merge")) {
                    Button("Merge Layers") { store.mergeSelectedLayers() }
                        .disabled(!s.canMerge)
                }
                if s.canFitToFourGroups {
                    PropertyRow("Groups", InspectorIcon(name: "square.stack.3d.up")) {
                        Button("Fit to Four Groups") { store.fitToFourGroups() }
                            .help("Merge neighboring groups until four remain")
                    }
                    ArrangeNote("Icon Composer and Xcode support up to four groups.")
                }
            }
        }
        .animation(RowsKey.animation, value: [s.isIcon, s.canFitToFourGroups])
    }
}

extension AlignEdge {
    var symbol: String {
        switch self {
        case .left: "align.horizontal.left"
        case .center: "align.horizontal.center"
        case .right: "align.horizontal.right"
        case .top: "align.vertical.top"
        case .middle: "align.vertical.center"
        case .bottom: "align.vertical.bottom"
        }
    }
}

extension Distribution {
    var symbol: String {
        switch self {
        case .horizontalSpace: "distribute.horizontal"
        case .horizontalCenters: "distribute.horizontal.center"
        case .verticalSpace: "distribute.vertical"
        case .verticalCenters: "distribute.vertical.center"
        }
    }
}

/// A row's buttons, side by side.
struct ArrangeButtons<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View { HStack(spacing: 2) { content } }
}

/// A little space between two sets of buttons in one row (horizontal and vertical).
struct ArrangeGap: View {
    var body: some View { Color.clear.frame(width: 8, height: 1) }
}

/// A small explanation under a section's rows.
struct ArrangeNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One command as a 28 × 24 pt button: a symbol or a small picture, its title as its tooltip and its VoiceOver label.
struct ArrangeButton<Picture: View>: View {
    let title: String
    let picture: Picture
    let enabled: Bool
    let action: () -> Void
    @State private var hovered = false

    init(_ title: String, picture: Picture, enabled: Bool, action: @escaping () -> Void) {
        self.title = title
        self.picture = picture
        self.enabled = enabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            picture
                .frame(width: 28, height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(hovered && enabled ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .onHover { hovered = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}

extension ArrangeButton where Picture == ArrangeSymbol {
    init(_ title: String, symbol: String, enabled: Bool, action: @escaping () -> Void) {
        self.init(title, picture: ArrangeSymbol(name: symbol), enabled: enabled, action: action)
    }
}

struct ArrangeSymbol: View {
    let name: String
    var body: some View { Image(systemName: name).font(.system(size: 14)) }
}

/// A grid target in small: the icon's outline faint, the square or circle the selection is fitted to drawn over it.
struct GridTargetPicture: View {
    let target: GridTarget

    var body: some View {
        Canvas { ctx, size in
            let side = min(size.width, size.height)
            let box = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side).insetBy(dx: 0.5, dy: 0.5)
            ctx.stroke(Path(roundedRect: box, cornerRadius: box.width * 0.225, style: .continuous), with: .color(.primary.opacity(0.35)), lineWidth: 1)
            let s = box.width * target.size / 1024
            let r = CGRect(x: box.midX - s / 2, y: box.midY - s / 2, width: s, height: s).insetBy(dx: 0.5, dy: 0.5)
            ctx.stroke(target.isCircle ? Path(ellipseIn: r) : Path(r), with: .foreground, lineWidth: 1.5)
        }
        .frame(width: 18, height: 18)
    }
}

/// A path operation in small, as Illustrator's Pathfinder draws them: two overlapping squares, the result filled.
struct PathOperationPicture: View {
    let op: PathOperation

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height) * 0.66
            let back = CGRect(x: 0.5, y: 0.5, width: s, height: s)
            let front = CGRect(x: size.width - s - 0.5, y: size.height - s - 0.5, width: s, height: s)
            let a = Path(roundedRect: back, cornerRadius: 2), b = Path(roundedRect: front, cornerRadius: 2)
            let both = Path { $0.addPath(a); $0.addPath(b) }
            let overlap = back.intersection(front)
            switch op {
            case .union:
                ctx.fill(both, with: .foreground)
            case .subtract:
                var outside = ctx
                outside.clip(to: Path(roundedRect: front, cornerRadius: 2), options: .inverse)
                outside.fill(a, with: .foreground)
                ctx.stroke(b, with: .color(.primary.opacity(0.4)), lineWidth: 1)
            case .intersect:
                ctx.stroke(both, with: .color(.primary.opacity(0.4)), lineWidth: 1)
                ctx.fill(Path(overlap), with: .foreground)
            case .exclude:
                ctx.fill(both, with: .foreground, style: FillStyle(eoFill: true))
            case .divide:
                // Every piece filled, the outlines cut through them.
                ctx.drawLayer { layer in
                    layer.fill(both, with: .foreground)
                    layer.blendMode = .destinationOut
                    layer.stroke(Path(overlap), with: .color(.black), lineWidth: 1.5)
                }
            }
        }
        .frame(width: 18, height: 18)
    }
}
