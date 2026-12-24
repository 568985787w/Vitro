import AppKit
import SwiftUI

/// Right pane. Style mirrors Icon Composer's Color / Liquid Glass / Composition sections; Render holds
/// this tool's own settings (light, effects generation, render steps, preview, stats overlay).
///
/// Every property is its own Form row (so the Form draws its separators and row heights), wrapped in `Keyed`
/// so SwiftUI skips rows whose values did not change. Rows write through `Store.editGroup` / `editLayer`,
/// which change one property of the current document, never a stale copy of the whole object.
struct Inspector: View {
    @ObservedObject var store: Store   // pane only (document changes do not publish here)
    @ObservedObject var content: Snapshot<InspectorContent>
    @ObservedObject var scopes: Snapshot<[StyleSection: StyleScope]>
    @ObservedObject var toolbar: Snapshot<ToolbarState>

    init(store: Store) {
        self.store = store
        content = store.inspectorState
        scopes = store.scopeState
        toolbar = store.toolbarState
    }

    var body: some View {
        Group {
            switch store.inspectorPane {
            case .style: style
            case .render: RenderPane(store: store)
            case .arrange: ArrangePane(store: store)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.monoAppearance, toolbar.value.appearance.isMono)
        .environment(\.marksVitroOnly, store.isIcon)
    }

    @ViewBuilder private var style: some View {
        let shown = VariantPresentation(chain: toolbar.value.chain, scopes: scopes.value)
        switch content.value {
        // `.id`: rows are `Keyed`, so SwiftUI skips a row whose value did not change, and the skipped row keeps the
        // bindings it was built with. Selecting another group or layer with the same value (two groups with
        // Specular Automatic) left the row writing to the one selected before; a new identity per object rebuilds them.
        // `.animation(value: RowsKey…)`: rows that come and go with a setting (a fill kind's rows, a fade's range)
        // fade in and out and the rows below slide, keyed on which rows there are, so a value dragged never lags.
        case .layer(let layer, let mirrors, let icon):
            InspectorForm { LayerSections(l: shown.presented(layer), shown: shown, inheritedMirror: icon ? mirrors : nil, store: store) }
                .animation(RowsKey.animation, value: RowsKey.of(shown.presented(layer)))
                .id(layer.id)
        case .group(let group, let generation, let mono, let mirrors, let icon):
            InspectorForm { GroupSections(g: shown.presented(group), shown: shown, generation: generation, mono: mono, inheritedMirror: icon ? mirrors : nil, store: store) }
                .animation(RowsKey.animation, value: RowsKey.of(shown.presented(group)))
                .id(group.id)
        case .layers(let layers, let mirrors, let icon):
            let presented = layers.map { shown.presented($0) }
            InspectorForm {
                LayerSections(l: presented[0], shown: shown, inheritedMirror: icon ? mirrors : nil, store: store,
                              ids: layers.map(\.id), mixed: MixedValues.of(presented, fields: LayerSections.fields))
            }
            .animation(RowsKey.animation, value: presented.map(RowsKey.of))
            .id(layers.map(\.id.uuidString).joined(separator: ","))
        case .groups(let groups, let generation, let mono, let mirrors, let icon):
            let presented = groups.map { shown.presented($0) }
            InspectorForm {
                GroupSections(g: presented[0], shown: shown, generation: generation, mono: mono, inheritedMirror: icon ? mirrors : nil, store: store,
                              ids: groups.map(\.id), mixed: MixedValues.of(presented, fields: GroupSections.fields))
            }
            .animation(RowsKey.animation, value: presented.map(RowsKey.of))
            .id(groups.map(\.id.uuidString).joined(separator: ","))
        case .items(let layers, let groups, let icon):
            InspectorForm { CommonSections(layers: layers.map { shown.presented($0) }, groups: groups.map { shown.presented($0) }, icon: icon, store: store) }
                .id((layers.map(\.id) + groups.map(\.id)).map(\.uuidString).joined(separator: ","))
        case .canvas(let background, let variants):
            InspectorForm { CanvasSections(background: background, variants: variants, shown: shown, store: store) }
                .animation(RowsKey.animation, value: "\(background.kind)")
        case .none:
            Color.clear   // a selection just deleted, until the inspector shows the icon's
        }
    }
}

/// Which conditional rows a group's or layer's inspector shows (not their values).
enum RowsKey {
    static let animation = Animation.easeInOut(duration: 0.2)
    static func of(_ l: LayerModel) -> String {
        "\(l.kind)|\(l.fill.kind)|\(l.followsOthers)|\(l.ring.map { "\($0.outline)" } ?? "-")|\(l.vector?.stroke != nil)"
    }
    static func of(_ g: GroupModel) -> String {
        "\(g.usesSystemGlass)|\(g.crossingsMenu.marksCrossings)|\(g.fade.direction.usesRange)|\(g.fade.curve != nil)"
    }
}

/// Grouped form on the inspector's glass (no opaque form background).
struct InspectorForm<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
    }
}

/// A section with Icon Composer's spacing: 40 pt between a card and the next heading. Sections whose values can
/// differ per appearance have Icon Composer's scope menu at the trailing end of the heading.
struct InspectorSection<Content: View>: View {
    let title: String
    var first = false
    var scope: (section: StyleSection, store: Store)? = nil
    /// The scope menu shown but off: the section has one value for every appearance (System Glass). Its heading stays
    /// the same as with the menu on, so changing the renderer does not move the section.
    var scopeDisabled = false
    @ViewBuilder var content: Content

    var body: some View {
        Section {
            content
        } header: {
            HStack {
                Text(L(title))
                Spacer()
                if let scope {
                    ScopePicker(section: scope.section, store: scope.store, off: scopeDisabled)
                }
            }
            .padding(.top, first ? 0 : 27.5)   // measured against Icon Composer's (2026-11-27)
        }
    }
}

/// Icon Composer's section scope menu: the appearance on the canvas, or All. With the appearance chosen, edits in the
/// section change only that appearance; with All, they change every appearance that has no value of its own. Where iOS
/// and macOS are shown apart, the platform too (Icon Composer has it in place of the appearance, for Composition alone).
struct ScopePicker: View {
    let section: StyleSection
    let store: Store
    var off = false   // shown on All, disabled
    @ObservedObject var scopes: Snapshot<[StyleSection: StyleScope]>
    @ObservedObject var toolbar: Snapshot<ToolbarState>

    init(section: StyleSection, store: Store, off: Bool = false) {
        self.section = section
        self.store = store
        self.off = off
        scopes = store.scopeState
        toolbar = store.toolbarState
    }

    var body: some View {
        let chain = toolbar.value.chain
        let appearance = StyleVariants.title(chain.own), platform = chain.ownPlatform.map(StyleVariants.title)
        let chosen = scopes.value[section] ?? .initial(section)
        let scope: StyleScope = off ? .all : chosen == .platform && platform == nil ? .current : chosen   // (as `VariantChain.target`)
        Picker("", selection: Binding(get: { scope }, set: {
            store.scopes[section] = $0
            if section == .color { UserDefaults.standard.set($0 != .all, forKey: "colorScopeFocused") }
        })) {
            Text(appearance).tag(StyleScope.current)
            if let platform { Text(platform).tag(StyleScope.platform) }
            Text("All").tag(StyleScope.all)
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .buttonStyle(.borderless)
        .controlSize(.small)
        .fixedSize()
        .textCase(nil)
        .disabled(off)
        .help(off ? "System Glass applies to all appearances"
              : platform.map { "Apply edits to \(appearance) only, to \($0) only, or to all appearances" } ?? "Apply edits to \(appearance) only or to all appearances")
    }
}

/// Below a property that differs per appearance, with its section's scope on All: each appearance's own value, as
/// Icon Composer lists them (measured on its inspector): the appearance's name dimmed where the property's name
/// starts, its value in the same control as the property's. The row whose value the canvas shows (`inEffect`) is
/// enabled and edits that value; the others are dimmed and disabled, as the property's own row, which holds the base
/// value, is while an appearance's value is shown (`VariantPresentation`). (Icon Composer's divider above them starts
/// where the names start; a grouped Form's separators here cannot be inset, measured: listRowSeparatorLeading moves
/// nothing.) With the scope on the shown appearance, nothing. Remove Variation is in the row's context menu.
struct VariantRows: View {
    let key: String
    let variants: StyleVariants?
    /// The variant the canvas shows the property from (nil: the base, or the scope is on the shown appearance).
    let inEffect: String?
    let store: Store
    var layerFill = true
    var mixed = MixedValues()   // several selected: their appearances' values that differ show "Multiple"
    var origin = CGPoint.zero   // what positions count from, as the property's own row shows them
    /// An icon whose iOS and macOS share one design: the properties whose iOS or macOS rows the app's icon uses in place
    /// of the shared values, with those platforms (`Styled.unsharedValues`). Their rows get a note.
    var leftovers: [String: [Platform]] = [:]
    @ObservedObject var scopes: Snapshot<[StyleSection: StyleScope]>

    init(_ key: String, _ variants: StyleVariants?, inEffect: String? = nil, store: Store, layerFill: Bool = true, mixed: MixedValues = MixedValues(),
         origin: CGPoint = .zero, leftovers: [String: [Platform]] = [:]) {
        self.key = key
        self.variants = variants
        self.inEffect = inEffect
        self.store = store
        self.layerFill = layerFill
        self.mixed = mixed
        self.origin = origin
        self.leftovers = leftovers
        scopes = store.scopeState
    }

    private var section: StyleSection { Self.section(of: key) }

    private static func section(of key: String) -> StyleSection {
        switch key {
        case "opacity", "blend-mode", "fill": .color
        case "hidden", "position": .composition
        default: .glass
        }
    }

    /// The properties with appearance rows, in the inspector's order.
    private static let order = ["opacity", "blend-mode", "fill", "lighting", "specular", "blur-material", "refractivity", "translucency", "shadow",
                                "glass", "hidden", "position"]

    /// After the section's last row of iOS's or macOS's own, when the app's icon uses some instead of the shared values:
    /// those rows, the names they show and how many there are.
    private var leftoverRows: (names: [String], count: Int)? {
        guard !leftovers.isEmpty else { return nil }
        // The rows of iOS's or macOS's own a property lists: its own, and those several selected differ in ("Multiple").
        let rows = { (k: String) in Set((variants?.overrides(k).map(\.variant) ?? []) + (mixed.variants[k] ?? [])).filter(StyleVariants.isPlatformOnly) }
        let here = Self.order.filter { Self.section(of: $0) == section }
        guard !rows(key).isEmpty, !here.drop(while: { $0 != key }).dropFirst().contains(where: { !rows($0).isEmpty }) else { return nil }
        let used = here.flatMap { k in rows(k).filter { v in leftovers[k]?.contains { v.hasPrefix($0.idiom) } == true } }
        guard !used.isEmpty else { return nil }
        return (StyleVariants.order.filter(used.contains).map(StyleVariants.title), used.count)
    }

    var body: some View {
        let own = variants?.overrides(key) ?? []
        let differing = mixed.variants[key] ?? []
        if (scopes.value[section] ?? .initial(section)) == .all, !own.isEmpty || !differing.isEmpty {
            // Ids carry the key: a section's rows share one list, so two properties' "dark" rows would be taken for one.
            ForEach(own.filter { !differing.contains($0.variant) }.map { (id: key + "/" + $0.variant, variant: $0.variant, value: $0.value) }, id: \.id) { v in
                row(StyleVariants.title(v.variant), v.value, active: v.variant == inEffect)
                    .contextMenu { Button("Remove Variation") { store.removeVariant(key, v.variant) } }
            }
            // Several selected whose values for an appearance differ (or only some have one): "Multiple", as Icon Composer's.
            ForEach(StyleVariants.order.filter { differing.contains($0) }, id: \.self) { variant in
                PropertyRow(StyleVariants.title(variant), nil) { Text("Multiple").foregroundStyle(.secondary) }
                    .foregroundStyle(.secondary)
                    .padding(.vertical, -2)
            }
            if let rows = leftoverRows { PlatformLeftoversNote(rows: rows.names, count: rows.count) }
        }
    }

    @ViewBuilder private func row(_ title: String, _ value: StyleValue, active: Bool) -> some View {
        Group {
            switch value {
            case .fill(let f):
                FillEditor(fill: active ? Binding(get: { f }, set: { store.editStyle(key, .fill($0)) }) : .constant(f),
                           kinds: active ? Self.fillKinds(layerFill, icon: store.isIcon) : [f.kind], opacity: layerFill, disabled: !active, title: title, icon: nil, dimTitle: true,
                           layers: layerFill ? store.document.imageFillLayers(except: selectedLayer ?? UUID()) : nil, chooseFile: { store.chooseImage()?.path })
            default:
                PropertyRow(title, nil) {
                    control(value, active: active)
                        .foregroundStyle(active ? .primary : .secondary)
                }
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, -2)   // Icon Composer's rows of an appearance are 40 pt, a property's 43
        .accessibilityElement(children: active ? .contain : .combine)
        .accessibilityLabel("\(title): \(value.summary(key, from: origin))")
    }

    private var selectedLayer: UUID? { if case .layer(let id) = store.selection { id } else { nil } }

    /// A layer's fill kinds, or the background's: an icon's only those icon.json holds (a picture or movie behind an
    /// icon is the toolbar's canvas background), a scene's with a picture or a movie.
    static func fillKinds(_ layer: Bool, icon: Bool = false) -> [Fill.Kind] {
        if layer { return [.none, .automatic, .solid, .gradient, .systemLight, .systemDark, .image] }
        return icon ? [.solid, .gradient, .systemLight, .systemDark] : [.image, .video, .solid, .gradient, .systemLight, .systemDark, .none]
    }

    /// The property's own control: bound to the shown value when `active`, else a dimmed copy of the appearance's value.
    @ViewBuilder private func control(_ value: StyleValue, active: Bool) -> some View {
        let set = { (v: StyleValue) in store.editStyle(key, v) }
        Group {
            switch value {
            case .number(let v):
                NumberField(value: Binding(get: { v }, set: { set(.number($0)) }))
                    .opacity(active ? 1 : 0.5)
            case .blend(let b):
                BlendModePicker(mode: Binding(get: { b }, set: { set(.blend($0)) }))
            case .bool(let on) where key == "lighting":
                Picker("", selection: Binding(get: { on }, set: { set(.bool($0)) })) {
                    Text("Individual").tag(true)
                    Text("Combined").tag(false)
                }
                .labelsHidden().fixedSize()
            case .bool(let on):   // "hidden" holds whether it is shown (Visible), as the model's field
                RowSwitch(isOn: Binding(get: { on }, set: { set(.bool($0)) }))
            case .specular(let k):
                Picker("", selection: Binding(get: { k }, set: { set(.specular($0)) })) {
                    ForEach(SpecularKind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().fixedSize()
            case .toggle(let on, let v):
                HStack(spacing: 12) {
                    RowSwitch(isOn: Binding(get: { on }, set: { set(.toggle($0, v)) }))
                    NumberField(value: Binding(get: { v }, set: { set(.toggle(on, $0)) }))
                        .disabled(!on).opacity(active ? 1 : 0.5)
                }
            case .shadow(let k, let v):
                HStack(spacing: 8) {
                    Picker("", selection: Binding(get: { k }, set: { set(.shadow($0, v)) })) {
                        Section { ForEach([ShadowKind.neutral, .chromatic], id: \.self) { Text($0.title).tag($0) } }
                        Section { Text(ShadowKind.off.title).tag(ShadowKind.off) }   // a line above Off, as Icon Composer's
                    }
                    .labelsHidden().fixedSize()
                    NumberField(value: Binding(get: { v }, set: { set(.shadow(k, $0)) }))
                        .disabled(k == .off).opacity(active ? 1 : 0.5)
                }
            default:   // refraction and layout: their value as text (the property's own row edits them on the shown appearance's scope)
                Text(value.summary(key, from: origin)).lineLimit(1)
            }
        }
        .disabled(!active)
    }
}

/// Redraws its content only when `key` changes.
struct Keyed<Key: Equatable, Content: View>: View, Equatable {
    let key: Key
    let content: Content
    init(_ key: Key, @ViewBuilder content: () -> Content) {
        self.key = key
        self.content = content()
    }
    static func == (a: Self, b: Self) -> Bool { a.key == b.key }
    var body: some View { content }
}

/// Bindings that read the value a row shows and write one property of the current document.
/// A field's binding: shows `value` (the first selected one's), and sets every selected group (several selected:
/// all of them, in one edit).
struct GroupBinder {
    let ids: [UUID]
    let store: Store
    init(id: UUID, store: Store) { ids = [id]; self.store = store }
    init(ids: [UUID], store: Store) { self.ids = ids; self.store = store }
    func callAsFunction<T>(_ path: WritableKeyPath<GroupModel, T>, _ value: T) -> Binding<T> {
        Binding(get: { value }, set: { v in store.editGroups(ids) { $0[keyPath: path] = v } })
    }
}

struct LayerBinder {
    let ids: [UUID]
    let store: Store
    init(id: UUID, store: Store) { ids = [id]; self.store = store }
    init(ids: [UUID], store: Store) { self.ids = ids; self.store = store }
    func callAsFunction<T>(_ path: WritableKeyPath<LayerModel, T>, _ value: T) -> Binding<T> {
        Binding(get: { value }, set: { v in store.editLayers(ids) { $0[keyPath: path] = v } })
    }
}

/// Which of the selected objects' values differ (several selected): a style key ("opacity"), a part of a compound one
/// ("position.x", "blur-material.on", "shadow.value"), an appearance's value ("opacity/dark"), or another field
/// ("width", "path"). Their rows show "--" or "Multiple", as Icon Composer's.
struct MixedValues: Equatable {
    var keys: Set<String> = []
    func callAsFunction(_ key: String) -> Bool { keys.contains(key) }
    /// The appearances whose values for `key` some of the objects have and the first does not, or that differ.
    var variants: [String: Set<String>] = [:]

    static func of<M: Styled>(_ ms: [M], fields: [String: (M) -> AnyHashable] = [:]) -> MixedValues {
        var out = MixedValues()
        guard ms.count > 1 else { return out }
        func differ<V: Hashable>(_ f: (M) -> V) -> Bool { Set(ms.map(f)).count > 1 }
        for k in M.styleKeys {
            let values = ms.map { k.get($0) }
            if Set(values).count > 1 { out.keys.insert(k.key) }
            func part<V: Hashable>(_ name: String, _ f: (StyleValue) -> V) { if Set(values.map(f)).count > 1 { out.keys.insert(k.key + name) } }
            switch values[0] {
            case .toggle:
                part(".on") { v -> Bool in if case .toggle(let on, _) = v { return on }; return false }
                part(".value") { v -> Double in if case .toggle(_, let x) = v { return x }; return 0 }
            case .shadow:
                part(".kind") { v -> ShadowKind in if case .shadow(let s, _) = v { return s }; return .off }
                part(".value") { v -> Double in if case .shadow(_, let x) = v { return x }; return 0 }
            case .position:
                part(".x") { v -> Double in if case .position(let x, _, _) = v { return x }; return 0 }
                part(".y") { v -> Double in if case .position(_, let y, _) = v { return y }; return 0 }
                part(".scale") { v -> Double in if case .position(_, _, let sc) = v { return sc }; return 0 }
            case .refraction:
                part(".on") { v -> Bool in if case .refraction(let on, _, _) = v { return on }; return false }
                part(".strength") { v -> Double in if case .refraction(_, let x, _) = v { return x }; return 0 }
                part(".height") { v -> Double in if case .refraction(_, _, let x) = v { return x }; return 0 }
            case .fill:
                part(".kind") { v -> Fill.Kind in if case .fill(let f) = v { return f.kind }; return .none }
            default: break
            }
            // Appearances' own values.
            let byObject = ms.map { m in Dictionary(uniqueKeysWithValues: (m.variants?.overrides(k.key) ?? []).map { ($0.variant, $0.value) }) }
            for v in Set(byObject.flatMap(\.keys)) where Set(byObject.map { $0[v] }).count > 1 {
                out.keys.insert(k.key + "/" + v)
                out.variants[k.key, default: []].insert(v)
            }
        }
        for (name, f) in fields where differ(f) { out.keys.insert(name) }
        return out
    }
}

// MARK: - Rows

/// Icon Composer's asset mirroring for a group or layer ("asset-mirroring"): whether its artwork is mirrored in
/// right-to-left languages. Inherited takes the group's, else the document's "Mirror Assets" (its value in brackets).
struct MirrorRow: View {
    @Binding var mirror: Bool?
    let inherited: Bool
    @Environment(\.mixedValue) private var mixed

    var body: some View {
        PropertyRow("Right to Left", InspectorIcon(name: "arrow.trianglehead.left.and.right.righttriangle.left.righttriangle.right")) {
            Picker("", selection: $mirror) {
                Text(inherited ? "Inherited (Mirror)" : "Inherited (Fixed)").tag(Bool?.none)
                Text("Fixed").tag(Bool?.some(false))
                Text("Mirror").tag(Bool?.some(true))
            }
            .labelsHidden().fixedSize()
            .mixedMenu(mixed)
        }
    }
}

/// Leading symbol in Icon Composer's style: secondary colour, 14 pt column. Icon Composer's own custom symbols
/// (Fill, Mode, Specular, …) are loaded from its framework when Xcode is installed; SF Symbols stand in otherwise.
/// A 32 × 22 pt options button holding a menu, drawn as Icon Composer's colour options button (`ColorWell`).
struct OptionsMenu<Items: View>: View {
    var help: String
    @ViewBuilder var items: Items
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Menu { items } label: {
            Image(systemName: "chevron.down")   // (a menu reads its label's image to VoiceOver)
                .accessibilityLabel(L(help))
                .opacity(enabled ? 1 : 0.45)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 22)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L(help))
        .help(L(help))
    }
}

struct InspectorIcon: View {
    let name: String
    var fallback: String? = nil

    static let kit: Bundle? = {
        let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.IconComposer")
            ?? URL(fileURLWithPath: "/Applications/Xcode.app/Contents/Applications/Icon Composer.app")
        return Bundle(url: app.appendingPathComponent("Contents/Frameworks/IconComposerKit.framework"))
    }()

    private static var available: [String: Bool] = [:]
    private static func hasCustom(_ name: String) -> Bool {
        if let known = available[name] { return known }
        let found = kit.map { NSImage(symbolName: name, bundle: $0, variableValue: 0) != nil } ?? false
        available[name] = found
        return found
    }

    var body: some View {
        Group {
            if let fallback {
                if Self.hasCustom(name), let kit = Self.kit { Image(name, bundle: kit) } else { Image(systemName: fallback) }
            } else {
                Image(systemName: name)
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .frame(width: 14)
        .accessibilityHidden(true)   // decoration: the row's name says what it is (the symbol read its own name)
    }

    static let opacity = InspectorIcon(name: "square.on.square.intersection.dashed")
    static let blend = InspectorIcon(name: "square.2.layers.3d")
    static let fill = InspectorIcon(name: "custom.image.fill", fallback: "paintpalette")
    static let mode = InspectorIcon(name: "custom.image.mode", fallback: "circle.circle")
    static let specular = InspectorIcon(name: "custom.image.specular", fallback: "light.max")
    static let blur = InspectorIcon(name: "custom.image.blur", fallback: "aqi.medium")
    static let refraction = InspectorIcon(name: "custom.image.refraction", fallback: "drop")
    static let translucency = InspectorIcon(name: "custom.image.translucency", fallback: "square.stack")
    static let shadow = InspectorIcon(name: "custom.image.shadow", fallback: "shadow")
    static let effects = InspectorIcon(name: "effects", fallback: "fx")
    static let visible = InspectorIcon(name: "eye")
    static let image = InspectorIcon(name: "photo")
    static let layout = InspectorIcon(name: "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left")
}

/// Icon Composer style row: leading symbol and label, trailing control.
extension EnvironmentValues {
    /// The row holds a property's base value while an appearance's own value is the one shown (`VariantPresentation`):
    /// its control is disabled and dimmed, its name stays as it is (Icon Composer's).
    @Entry var inactiveValue = false
    /// The canvas shows Clear or Tinted (Icon Composer's Mono): the inspector's switches are grey instead of the accent.
    @Entry var monoAppearance = false
    /// The document is an icon, saved for Icon Composer: Vitro's badges show (a scene is Vitro's own throughout).
    @Entry var marksVitroOnly = false
    /// Several objects selected whose values for this control differ (`MixedValues`): a field shows "--", a switch and
    /// a menu "Multiple", as Icon Composer's. Editing sets them all.
    @Entry var mixedValue = false
}

extension View {
    /// A menu (Picker) whose objects' values differ: "Multiple" in place of its value, the menu still there to set them
    /// all to one.
    @ViewBuilder func mixedMenu(_ mixed: Bool) -> some View {
        if mixed {
            self.opacity(0.011).overlay(alignment: .trailing) {
                // As Icon Composer's: the word, then the pop-up's round indicator.
                HStack(spacing: 8) {
                    Text("Multiple").foregroundStyle(.secondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(.quaternary))
                }
                .allowsHitTesting(false)
            }
        } else {
            self
        }
    }
}

struct PropertyRow<Trailing: View>: View {
    let title: String
    let icon: InspectorIcon?
    @ViewBuilder var trailing: Trailing
    @Environment(\.inactiveValue) private var inactive

    init(_ title: String, _ icon: InspectorIcon?, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.icon = icon
        self.trailing = trailing()
    }

    /// Inside another Form row (a property with its appearances' rows, `WithVariants`): spread out by hand, as a
    /// LabeledContent is only laid out in two columns as a row of its own.
    var nested = false

    var body: some View {
        if nested {
            HStack(spacing: 8) {
                label
                Spacer(minLength: 8)
                trailing.disabled(inactive)
            }
        } else {
            LabeledContent {
                // Centre the control on the label (a switch has no text baseline and would sit low).
                trailing.disabled(inactive).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            } label: {
                label
            }
            .padding(.vertical, 1)      // rows of about 43 pt
        }
    }

    private var label: some View {
        HStack(spacing: 8) {
            if let icon { icon } else { Color.clear.frame(width: 14, height: 1) }
            Text(L(title))
            if let vitroOnly { VitroBadge(kind: vitroOnly, what: vitroWhat) }
        }
        .padding(.leading, 4)   // Icon Composer's symbols sit 14 pt inside the card
    }

    var vitroOnly: VitroOnly? = nil
    var vitroWhat: String? = nil

    /// The row with Vitro's badge after its name while `kind` is non-nil (pass nil while the value is one Icon
    /// Composer keeps); `what` names the parts it is about when the row holds more than those.
    func vitro(_ kind: VitroOnly?, _ what: String? = nil) -> Self {
        var row = self
        row.vitroOnly = kind
        row.vitroWhat = what
        return row
    }
}

/// What Vitro's badge says about a value Icon Composer cannot keep as it is. The badge is
/// shown only while such a value is in use, so a row's badge also says what the saved icon needs baked.
enum VitroOnly {
    /// Drawn by Vitro alone: in the .icon only as the extra group File ▸ Save Vitro Effects into Icon writes.
    case effect
    /// Saved into the layer's artwork: Icon Composer shows it but cannot edit it.
    case artwork

    var help: String {
        switch self {
        case .effect: "Vitro only · Kept with File ▸ Save Vitro Effects into Icon"
        case .artwork: "Vitro only · Saved into the layer’s artwork"
        }
    }
}

/// The small V after a property's name (VitroOnly).
struct VitroBadge: View {
    let kind: VitroOnly
    var what: String? = nil
    @Environment(\.marksVitroOnly) private var marks

    var body: some View {
        if marks { badge }
    }

    private var badge: some View {
        Image(systemName: "v.circle")
            .foregroundStyle(.secondary)
            .help(what.map { "\(L($0)): " + L(kind.help) } ?? L(kind.help))
            .accessibilityLabel("Vitro only")
    }
}

/// Icon Composer's small switch.
struct RowSwitch: View {
    @Binding var isOn: Bool
    @Environment(\.monoAppearance) private var mono
    @Environment(\.mixedValue) private var mixed
    var body: some View {
        HStack(spacing: 8) {
            if mixed { Text("Multiple").foregroundStyle(.secondary) }   // (Icon Composer's: on some, off others)
            if mixed {
                // On some and off others: AppKit's own mixed switch (a dash on its track), as Icon Composer's; a click
                // turns them all on.
                MixedSwitch { isOn = true }
                    .controlSize(.mini)   // (SwiftUI hands its control size to the switch: the form's made it regular)
            } else {
                Toggle("", isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                    .tint(mono ? Color(white: 144 / 255) : nil)   // Icon Composer's switches go grey in Mono (measured 2026-11-28)
            }
        }
    }
}

/// An NSSwitch in its mixed state (SwiftUI's Toggle has none): mini, as RowSwitch's.
struct MixedSwitch: NSViewRepresentable {
    let turnOn: () -> Void
    func makeNSView(context: Context) -> NSSwitch {
        let s = NSSwitch()
        s.controlSize = .mini
        s.target = context.coordinator
        s.action = #selector(Coordinator.changed(_:))
        s.state = .mixed
        return s
    }
    func updateNSView(_ s: NSSwitch, context: Context) {
        context.coordinator.turnOn = turnOn
        s.controlSize = .mini
        s.state = .mixed
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSwitch, context: Context) -> CGSize? {
        nsView.controlSize = .mini
        return nsView.fittingSize
    }
    func makeCoordinator() -> Coordinator { Coordinator(turnOn: turnOn) }
    final class Coordinator: NSObject {
        var turnOn: () -> Void
        init(turnOn: @escaping () -> Void) { self.turnOn = turnOn }
        @MainActor @objc func changed(_ sender: NSSwitch) { turnOn() }
    }
}

/// Numeric field with a unit suffix. `factor` maps the stored value to the shown one (0.5 → 50 %).
/// Dragging the field horizontally scrubs the value.
struct NumberField: View {
    @Binding var value: Double
    var unit = "%"
    var factor = 100.0
    var range: ClosedRange<Double> = 0...1
    var step = 0.01
    var prefix: String? = nil
    var symbol: String? = nil
    var width: CGFloat = 72
    var digits = 1   // decimals shown at most
    @State private var scrubStart: Double?
    @State private var draft = ""
    @State private var typed: Double?   // a typed value out of range, applied (clamped) on Return
    @FocusState private var focused: Bool
    @Environment(\.inactiveValue) private var inactive
    @Environment(\.mixedValue) private var mixed

    var body: some View {
        HStack(spacing: 2) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 9)).foregroundStyle(.secondary)
            } else if let prefix {
                Text(prefix).foregroundStyle(.secondary).font(.system(size: 11))
            }
            if mixed {
                // The objects' values differ: "--" until one is typed, which they all take.
                TextField("", text: $draft, prompt: Text("--"))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .textFieldStyle(.plain)
                    .monospacedDigit()
                    .onSubmit {
                        // "nan" and "inf" read as numbers, which no field takes (NaN passed the clamp: a scale of NaN crashed).
                        if let v = Double(draft.replacingOccurrences(of: ",", with: ".")), v.isFinite { value = min(max(v / factor, range.lowerBound), range.upperBound) }
                        draft = ""
                    }
            } else {
                // The field writes the value at every keystroke. One out of range stays in the field, unapplied, until
                // Return clamps and applies it (leaving the field drops it): clamped at once, the "1" of "12" in a
                // 2…20 field became 2 and the field read "2", then "25". The binding must give the typed value back,
                // or the field reverts to the old one before Return. The number format reads "NaN" (and "∞") as a number:
                // dropped, the field goes back to the value (NaN passed the clamp below: a scale of NaN crashed).
                TextField("", value: Binding(get: { (typed ?? value) * factor }, set: {
                    let v = $0 / factor
                    guard v.isFinite else { typed = nil; return }
                    if range.contains(v) { typed = nil; value = v } else { typed = v }
                }), format: .number.precision(.fractionLength(0...digits)).grouping(.never))
                    .labelsHidden()   // outside a LabeledContent, a Form would give the empty label a column
                    .multilineTextAlignment(.trailing)
                    .textFieldStyle(.plain)
                    .monospacedDigit()
                    .focused($focused)
                    .onSubmit { if let t = typed { typed = nil; value = min(max(t, range.lowerBound), range.upperBound) } }
                    .onChange(of: focused) { if !focused { typed = nil } }
            }
            if !unit.isEmpty { Text(unit).foregroundStyle(.secondary).font(.system(size: 11)).padding(.leading, 3) }
        }
        .padding(.horizontal, 6)
        .frame(width: width, height: 24)
        .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.6)))
        .opacity(inactive ? 0.5 : 1)   // as an appearance's dimmed value (VariantRows)
        .gesture(DragGesture(minimumDistance: 3).onChanged { g in
            if scrubStart == nil { scrubStart = value; typed = nil }
            value = min(max((scrubStart ?? value) + Double(g.translation.width) * step, range.lowerBound), range.upperBound)
        }.onEnded { _ in scrubStart = nil })
    }
}

struct BlendModePicker: View {
    @Binding var mode: BlendMode
    @Environment(\.mixedValue) private var mixed
    var body: some View {
        Picker("", selection: $mode) {
            ForEach(BlendMode.menuGroups, id: \.self) { group in   // Icon Composer's sections, a line between them
                Section { ForEach(group) { Text($0.title).tag($0) } }
            }
        }
        .labelsHidden()
        .fixedSize()
        .mixedMenu(mixed)
    }
}

/// Fill kind menu plus the colours it needs, as Icon Composer's: one row, the colours under the menu without labels
/// or dividers (measured: rows 30 pt apart, the first 31 pt under the menu), each a swatch and an options button
/// (`IconColorWell`) and, for a layer, its opacity (the colour's alpha) in a 72 pt field 8 pt to the right. The
/// canvas's background has no opacity fields (Icon Composer's has none).
struct FillEditor: View {
    @Binding var fill: Fill
    let kinds: [Fill.Kind]
    var imageAction: (() -> Void)? = nil
    /// The canvas's movie: choosing one (it plays from the bar at the bottom of the canvas, `VideoControls`).
    var videoAction: (() -> Void)? = nil
    var opacity = true
    var disabled = false
    var title = "Fill"
    var icon: InspectorIcon? = .fill
    /// The name dimmed with the controls (an appearance's row) or kept (a base value while an appearance's is shown).
    var dimTitle: Bool? = nil
    /// A layer's fill: the layers its Image can show (ImageFill.swift), and how to pick a picture instead.
    var layers: [(id: UUID, name: String)]? = nil
    var chooseFile: (() -> String?)? = nil
    /// A layer's fill: Vitro's badge while it is one Icon Composer cannot hold (saved into the artwork).
    var marksVitroOnly = false
    @Environment(\.mixedValue) private var mixedKind   // several layers whose fills are of different kinds

    /// Icon Composer's sections of the kind menu (None, Automatic | Solid, Gradient | System Light, System Dark; measured
    /// 2026-11-28), each run of neighbours in `kinds` that share one. Vitro's Image is a section of its own.
    static func sections(_ kinds: [Fill.Kind]) -> [[Fill.Kind]] {
        func group(_ k: Fill.Kind) -> Int {
            switch k {
            case .none, .automatic: 0
            case .solid, .gradient: 1
            case .systemLight, .systemDark: 2
            default: 3
            }
        }
        var out: [[Fill.Kind]] = []
        for k in kinds {
            if let last = out.last?.last, group(last) == group(k) { out[out.count - 1].append(k) } else { out.append([k]) }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    if let icon { icon } else { Color.clear.frame(width: 14, height: 1) }
                    Text(title)
                    if marksVitroOnly && fill.needsArtwork { VitroBadge(kind: .artwork) }
                }
                .padding(.leading, 4)
                .foregroundStyle((dimTitle ?? disabled) ? .secondary : .primary)
                Spacer(minLength: 8)
                Picker("", selection: kindBinding) {
                    // Icon Composer's groups, a line between them (plain dividers: its Blend Mode menu's sections draw more)
                    let sections = Self.sections(kinds)
                    ForEach(sections.indices, id: \.self) { i in
                        if i > 0 { Divider() }
                        ForEach(sections[i], id: \.self) { kind in Text(Fill(kind: kind).title).tag(kind) }
                    }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(disabled)
                .mixedMenu(mixedKind)
            }
            switch mixedKind ? Fill.Kind.none : fill.kind {
            case .solid:
                stop($fill.color)
            case .gradient:
                // Icon Composer's "Use Automatic Color": the top colour follows the bottom one (the renderer derives it for
                // an icon's background; elsewhere Vitro draws a close match).
                if !fill.isMultiStop {
                    stop($fill.color, automatic: fill.isAutomaticGradient, shown: fill.isAutomaticGradient ? fill.drawnColors?.0 ?? fill.color2 : nil) { on in
                        if on { edit { $0.automaticColor = true; $0.stops = nil } } else { edit { $0.color = $0.drawnColors?.0 ?? $0.color2; $0.automaticColor = nil } }
                    }
                    stop($fill.color2)
                }
                // A layer's gradient can have more colours (GradientStops.swift); the background's has two.
                if opacity, !fill.isAutomaticGradient {
                    GradientStopsBar(fill: $fill, disabled: disabled)
                }
            case .image where layers != nil:
                let layers = layers ?? []
                Menu(imageTitle(layers)) {
                    ForEach(layers, id: \.id) { s in
                        Button(s.name) { edit { $0.imageLayer = s.id; $0.imagePath = "" } }
                    }
                    if !layers.isEmpty { Divider() }
                    Button("Choose Image…") { if let p = chooseFile?() { edit { $0.imagePath = p; $0.imageLayer = nil } } }
                }
                .fixedSize()
                .disabled(disabled)
            case .image:
                Button(fill.imagePath.isEmpty ? "Choose Image…" : URL(fileURLWithPath: fill.imagePath).lastPathComponent) { choose(.image) }
                    .help("Choose another image")
                    .fixedSize()
            case .video:
                Button(fill.videoPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Choose Video…") { choose(.video) }
                    .help("Choose another video")
                    .fixedSize()
            case .none, .automatic, .systemLight, .systemDark:
                EmptyView()
            }
        }
        .allowsHitTesting(!disabled)
        .foregroundStyle(disabled ? .secondary : .primary)
    }

    /// The kind menu's selection. The background's Image and Video ask for their file first and stay unchosen if that
    /// is cancelled: there is no empty picture or movie (the test card the renderer draws for one is the self-tests').
    private var kindBinding: Binding<Fill.Kind> {
        Binding(get: { fill.kind }, set: { k in
            guard layers == nil, k != fill.kind else { fill.kind = k; return }
            switch k {
            case .image where fill.imagePath.isEmpty, .video where fill.videoPath == nil:
                DispatchQueue.main.async { choose(k) }   // (not inside the menu's own update)
            default:
                fill.kind = k
            }
        })
    }

    /// The background's picture or movie: the inspector's own action when it has one (the canvas's row, which also
    /// starts the movie), else a panel here (an appearance's row).
    private func choose(_ k: Fill.Kind) {
        if k == .image, let imageAction { imageAction(); return }
        if k == .video, let videoAction { videoAction(); return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = k == .video ? [.movie] : [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        edit { f in
            f.kind = k
            if k == .video { f.videoPath = url.path } else { f.imagePath = url.path }
        }
    }

    /// Changes several fields in one write: the inspector's bindings read a snapshot of the fill, so a second write
    /// in a row would start from the old fill and undo the first (choosing an image fill's layer flashed and reverted).
    private func edit(_ change: (inout Fill) -> Void) {
        var f = fill
        change(&f)
        fill = f
    }

    private func imageTitle(_ layers: [(id: UUID, name: String)]) -> String {
        if let id = fill.imageLayer { return layers.first { $0.id == id }?.name ?? "Missing Layer" }
        return fill.imagePath.isEmpty ? "Choose…" : URL(fileURLWithPath: fill.imagePath).lastPathComponent
    }

    private func stop(_ color: Binding<RGBA>, automatic: Bool = false, shown: RGBA? = nil, setAutomatic: ((Bool) -> Void)? = nil) -> some View {
        HStack(spacing: 8) {
            IconColorWell(color: color, automatic: automatic, shown: shown, setAutomatic: setAutomatic, disabled: disabled)
            if opacity {
                NumberField(value: Binding(get: { color.wrappedValue.a }, set: { color.wrappedValue.a = $0 }), symbol: "square.on.square.intersection.dashed")
                    .opacity(disabled ? 0.5 : 1)
            }
        }
        .frame(height: 22)
    }
}

/// Refraction pad: x = strength, y = height, with the two values as fields beside it (200 × 100 pt, as in
/// Icon Composer). Shown dimmed while refraction is off or in generation 26, which has no refraction.
///
/// The values come from the inspector's snapshot, which refreshes at most 20 times a second. While dragging, the knob
/// shows the pad's own latest point instead, so it follows the pointer at the display's rate, and each move writes
/// strength and height in one edit. That point lives in an `@Observable` read only by the knob, so a move redraws the
/// knob and not the pad (measured: re-running the pad's body on every event cost about 4 ms of main thread each).
struct RefractionPad: View {
    let strength: Double
    let height: Double
    let set: (_ strength: Double, _ height: Double) -> Void
    /// Several groups selected: the others' points (drawn as Icon Composer does, a dot each), and which values differ.
    var others: [CGPoint] = []
    var mixed: (strength: Bool, height: Bool) = (false, false)
    /// The fields' value per pad unit (100: 0–100 %), and a point to mark (a System Glass preset's own, hollow).
    var fieldFactor = 100.0
    var mark: CGPoint? = nil
    @State private var drag = PadDrag()

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5))
                    Path { p in
                        for i in 0...20 {
                            let x = 8 + (w - 16) * Double(i) / 20
                            let major = i % 5 == 0
                            p.move(to: CGPoint(x: x, y: h - (major ? 8 : 4))); p.addLine(to: CGPoint(x: x, y: h))
                        }
                        for i in 0...10 {
                            let y = 8 + (h - 16) * Double(i) / 10
                            let major = i % 5 == 0
                            p.move(to: CGPoint(x: w / 2 - (major ? 4 : 2), y: y)); p.addLine(to: CGPoint(x: w / 2 + (major ? 4 : 2), y: y))
                        }
                    }
                    .stroke(.secondary.opacity(0.5), lineWidth: 1)
                    PadKnob(drag: drag, value: CGPoint(x: strength, y: height), size: geo.size)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    if !drag.lifted { drag.lifted = true }
                    let shown = drag.point ?? CGPoint(x: strength, y: height)
                    var s = min(max((g.location.x - 8) / (w - 16), 0), 1), t = min(max(1 - (g.location.y - 8) / (h - 16), 0), 1)
                    if NSEvent.modifierFlags.contains(.shift) {   // lock to the dominant axis
                        if abs(g.translation.width) > abs(g.translation.height) { t = shown.y } else { s = shown.x }
                    }
                    let point = CGPoint(x: s, y: t)
                    guard point != drag.point else { return }
                    drag.point = point
                    set(s, t)
                }.onEnded { _ in
                    drag.lifted = false
                    if drag.point == CGPoint(x: strength, y: height) { drag.point = nil }
                })
            }
            .frame(width: 196, height: 100)
            .overlay(alignment: .topLeading) {
                if let mark {
                    Circle().strokeBorder(.secondary, lineWidth: 1).frame(width: 8, height: 8)
                        .position(x: 8 + (196 - 16) * mark.x, y: 8 + (100 - 16) * (1 - mark.y))
                        .allowsHitTesting(false)
                }
                // The other selected groups' points.
                ForEach(others.indices, id: \.self) { i in
                    Circle().fill(Color.accentColor).overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                        .frame(width: 10, height: 10)
                        .position(x: 8 + (196 - 16) * others[i].x, y: 8 + (100 - 16) * (1 - others[i].y))
                        .allowsHitTesting(false)
                }
            }
            .padding(.leading, -4)   // the pad starts 10 pt inside the card, left of the symbol column
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 4) {
                NumberField(value: Binding(get: { strength }, set: { drag.point = nil; set($0, height) }), factor: fieldFactor, symbol: "gauge.chart.lefthalf.righthalf", width: 72)
                    .environment(\.mixedValue, mixed.strength)
                    .help("Strength")
                NumberField(value: Binding(get: { height }, set: { drag.point = nil; set(strength, $0) }), factor: fieldFactor, symbol: "arrow.up.and.down", width: 72)
                    .environment(\.mixedValue, mixed.height)
                    .help("Height")
            }
        }
        // Back to the snapshot once it has the pad's value, or on any change after the drag (undo, the fields).
        .onChange(of: CGPoint(x: strength, y: height)) { _, now in
            if now == drag.point || !drag.lifted { drag.point = nil }
        }
    }
}

/// The refraction pad's knob while it is dragged: the pad's own latest point and whether it is lifted.
@Observable final class PadDrag {
    var point: CGPoint?   // (strength, height), until the snapshot has it
    var lifted = CommandLine.arguments.contains("--liftknobs")
}

/// The only view that reads `PadDrag`, so a drag redraws just this knob.
private struct PadKnob: View {
    let drag: PadDrag
    let value: CGPoint
    let size: CGSize

    var body: some View {
        let p = drag.point ?? value
        LiftingKnob(color: .accentColor, lifted: drag.lifted, rest: 16, lift: 30)
            .position(x: 8 + p.x * (size.width - 16), y: 8 + (1 - p.y) * (size.height - 16))
            .allowsHitTesting(false)
    }
}

/// Layout: x / y on the first line, scale under them (Icon Composer's arrangement).
struct LayoutRow: View {
    @Binding var x: Double
    @Binding var y: Double
    @Binding var scale: Double
    var mixed: (x: Bool, y: Bool, scale: Bool) = (false, false, false)   // several selected: which differ ("--")
    /// A layer's rotation in degrees (Vitro's own, Rotation.swift), beside the scale; nil: not shown.
    var rotation: Binding<Double>? = nil
    /// A stretched layer's stretch along its width and its height (Free Transform, Rotation.swift); nil: not shown.
    var stretch: (width: Binding<Double>, height: Binding<Double>)? = nil
    /// What the layer has that Icon Composer cannot (rotation, stretch, flip): Vitro's badge after the name.
    var vitroParts: [String] = []
    @Environment(\.inactiveValue) private var inactive

    var body: some View {
        LabeledContent {
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 8) {
                    NumberField(value: $x, unit: "pt", factor: 1, range: -20000...20000, step: 1, prefix: "x", width: 70)
                        .environment(\.mixedValue, mixed.x)
                    NumberField(value: $y, unit: "pt", factor: 1, range: -20000...20000, step: 1, prefix: "y", width: 70)
                        .environment(\.mixedValue, mixed.y)
                }
                HStack(spacing: 8) {
                    if let rotation {
                        NumberField(value: rotation, unit: "°", factor: 1, range: -180...180, step: 1, symbol: "rotate.right", width: 70)
                            .environment(\.mixedValue, false)
                            .help("Rotation")
                    }
                    NumberField(value: $scale, range: 0.01...20, step: 0.005, symbol: "arrow.down.left.and.arrow.up.right", width: rotation == nil ? 72 : 70)
                        .environment(\.mixedValue, mixed.scale)
                        .help("Scale")
                }
                if let stretch {
                    HStack(spacing: 8) {
                        NumberField(value: stretch.width, range: 0.01...20, step: 0.005, symbol: "arrow.left.and.right", width: 70, digits: 0)
                        NumberField(value: stretch.height, range: 0.01...20, step: 0.005, symbol: "arrow.up.and.down", width: 70, digits: 0)
                    }
                    .environment(\.mixedValue, false)
                    .help("Stretch")
                }
            }
            .disabled(inactive)
        } label: {
            HStack(spacing: 8) {
                InspectorIcon.layout
                Text("Layout")
                if !vitroParts.isEmpty { VitroBadge(kind: .artwork, what: vitroParts.joined(separator: ", ")) }
            }
            .padding(.leading, 4)
            .frame(height: 24)
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }
}

struct CrossingRowsKey: Equatable {
    let style: CrossingStyle
    let gap: Double
    let changed: Int
}


/// Crossings menu, the gap for the styles that cut one, and a reset for crossings flipped or merged on the canvas.
struct CrossingRows: View {
    @Binding var style: CrossingStyle
    @Binding var gap: Double
    let changed: Int
    let reset: () -> Void
    let weave: () -> Void
    var mixedStyle = false   // several groups selected, with different styles
    static let showsGap = false

    var body: some View {
        PropertyRow("Crossings", InspectorIcon(name: "point.topleft.down.to.point.bottomright.curvepath")) {
            HStack(spacing: 6) {
                if style.marksCrossings {
                    Button("Weave", action: weave).controlSize(.small)
                        .help("Alternate over and under along each stroke")
                }
                Picker("", selection: $style) {
                    ForEach(CrossingStyle.menu, id: \.self) { s in
                        Text(s.title).tag(s)
                        if s == .off || s == .merge { Divider() }
                    }
                }
                .labelsHidden().fixedSize()
                .mixedMenu(mixedStyle)
                .help(mixedStyle ? "" : style.help)
            }
        }
        .vitro(style != .off || mixedStyle ? .effect : nil)
        // Overlap's gap (the cut into the lower stroke) looked odd, so its row is hidden (2026-11-29); a file that has one
        // still draws it, and choosing Overlap again from another style starts without one.
        if style.splitsGroup && Self.showsGap {
            PropertyRow("Gap", nil) {
                NumberField(value: $gap, unit: "pt", factor: 1, range: 0...40, step: 0.1)
                    .help("Gap around the upper stroke (0 for none)")
            }
        }
        if style.marksCrossings && changed > 0 {
            PropertyRow(changed == 1 ? "1 crossing changed" : "\(changed) crossings changed", nil) {
                Button("Reset", action: reset).controlSize(.small)
                    .help("Restore all crossings to layer order")
            }
        }
    }
}

struct TranslucencyRowsKey: Equatable {
    let on: Bool
    let fade: TranslucencyFade
}

/// Direction menu, then the range (from / to, in % of the renderer's fade curve) unless the fade is uniform.
struct TranslucencyFadeRows: View {
    @Binding var fade: TranslucencyFade
    let enabled: Bool
    /// Several groups selected: which of their fades' parts differ.
    var mixed: (direction: Bool, start: Bool, end: Bool, curve: Bool) = (false, false, false, false)

    var body: some View {
        PropertyRow("Direction", nil) {
            Picker("", selection: $fade.direction) {
                ForEach(TranslucencyDirection.allCases, id: \.self) { d in
                    Text(d.title).tag(d)
                    if d == .bottomToTop || d == .insideOut { Divider() }
                }
            }
            .labelsHidden().fixedSize()
            .mixedMenu(mixed.direction)
            .help(fade.direction.help)
        }
        .vitro(fade != TranslucencyFade() ? .effect : nil)
        .disabled(!enabled)
        if fade.direction.usesRange {
            PropertyRow("Range", nil) {
                HStack(spacing: 8) {
                    NumberField(value: Binding(get: { fade.start }, set: { fade.start = min($0, fade.end - TranslucencyFade.minimumSpan) }),
                                width: 64)
                        .environment(\.mixedValue, mixed.start)
                        .help("Start")
                    NumberField(value: Binding(get: { fade.end }, set: { fade.end = max($0, fade.start + TranslucencyFade.minimumSpan) }),
                                width: 64)
                        .environment(\.mixedValue, mixed.end)
                        .help("End")
                }
            }
            .disabled(!enabled)
            // Curve: Default keeps the renderer's own; anything else opens the Bézier pad (one card row with it).
            VStack(spacing: 6) {
                PropertyRow("Curve", nil) {
                    Picker("", selection: Binding(get: { FadeCurve.preset(of: fade.curve) }, set: { p in
                        switch p {
                        case .default: fade.curve = nil
                        case .custom: if fade.curve == nil { fade.curve = FadeCurve.Preset.easeInOut.curve }
                        default: fade.curve = p.curve
                        }
                    })) {
                        ForEach(FadeCurve.Preset.allCases, id: \.self) { p in
                            Text(p.title).tag(p)
                            if p == .default || p == .easeInOut { Divider() }
                        }
                    }
                    .labelsHidden().fixedSize()
                    .mixedMenu(mixed.curve)
                }
                if let curve = fade.curve, !mixed.curve {
                    CurvePad(curve: Binding(get: { curve }, set: { fade.curve = $0 }))
                }
            }
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.45)
        }
    }
}

/// Bézier pad in the refraction pad's style: drag either control point (the nearer one to where the drag starts);
/// the four values sit beside it (x, y of the first point, then of the second).
///
/// The binding reads the inspector's snapshot, which lags edits (panels refresh at most 20 times a second). So every
/// edit writes the whole curve once, built from the pad's own latest value, and the curve and knobs show that value
/// until the snapshot catches up. (Writing x and y separately made each write restore the other from the stale
/// snapshot.) As in `RefractionPad`, the latest value lives in an `@Observable` read only by the drawn curve and knobs,
/// so a drag redraws those and not the whole pad.
struct CurvePad: View {
    @Binding var curve: FadeCurve
    @State private var drag = CurveDrag()

    private func set(_ change: (inout FadeCurve) -> Void) {
        var c = drag.live ?? curve
        change(&c)
        drag.live = c
        curve = c
    }

    private func field(_ path: WritableKeyPath<FadeCurve, Double>) -> Binding<Double> {
        Binding(get: { curve[keyPath: path] }, set: { v in drag.released = true; set { $0[keyPath: path] = v } })
    }

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5))
                    Path { p in   // ticks along the bottom and the left edge
                        for i in 0...20 {
                            let x = 8 + (w - 16) * Double(i) / 20, major = i % 5 == 0
                            p.move(to: CGPoint(x: x, y: h - (major ? 8 : 4))); p.addLine(to: CGPoint(x: x, y: h))
                        }
                        for i in 0...10 {
                            let y = 8 + (h - 16) * Double(i) / 10, major = i % 5 == 0
                            p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: major ? 8 : 4, y: y))
                        }
                    }
                    .stroke(.secondary.opacity(0.5), lineWidth: 1)
                    CurveDrawing(drag: drag, curve: curve, size: geo.size)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    if drag.dragging == nil {
                        let c = drag.live ?? curve
                        let p1 = CurveDrawing.point(c.x1, c.y1, geo.size), p2 = CurveDrawing.point(c.x2, c.y2, geo.size)
                        let d1 = hypot(g.startLocation.x - p1.x, g.startLocation.y - p1.y)
                        let d2 = hypot(g.startLocation.x - p2.x, g.startLocation.y - p2.y)
                        drag.dragging = d1 <= d2 ? 1 : 2
                    }
                    let x = min(max((g.location.x - 8) / (w - 16), 0), 1), y = min(max(1 - (g.location.y - 8) / (h - 16), 0), 1)
                    if drag.released { drag.released = false }
                    let first = drag.dragging == 1
                    let c = drag.live ?? curve
                    guard first ? (c.x1, c.y1) != (x, y) : (c.x2, c.y2) != (x, y) else { return }
                    set { c in if first { c.x1 = x; c.y1 = y } else { c.x2 = x; c.y2 = y } }
                }.onEnded { _ in drag.dragging = nil; drag.released = true; if curve == drag.live { drag.live = nil } })
            }
            .frame(width: 184, height: 100)
            .padding(.leading, -4)   // like the refraction pad: starts 10 pt inside the card
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 4) {
                    NumberField(value: field(\.x1), unit: "", width: 42).help("First control point: position")
                    NumberField(value: field(\.y1), unit: "", width: 42).help("First control point: clearness")
                }
                HStack(spacing: 4) {
                    NumberField(value: field(\.x2), unit: "", width: 42).help("Second control point: position")
                    NumberField(value: field(\.y2), unit: "", width: 42).help("Second control point: clearness")
                }
            }
        }
        // Back to the snapshot once it has the pad's value, or on any change after the drag (undo, a preset).
        .onChange(of: curve) { _, now in
            if now == drag.live || (drag.released && drag.dragging == nil) { drag.live = nil }
        }
    }
}

/// The Bézier pad's drag state: its latest curve until the snapshot has it, and which control point is held.
@Observable final class CurveDrag {
    var live: FadeCurve?
    var dragging: Int?   // 1 or 2
    var released = false
}

/// The parts of the Bézier pad that move: handles, curve and the two knobs. The only view that reads `CurveDrag`.
private struct CurveDrawing: View {
    static let liftAll = CommandLine.arguments.contains("--liftknobs")   // screenshots
    let drag: CurveDrag
    let curve: FadeCurve
    let size: CGSize

    static func point(_ x: Double, _ y: Double, _ size: CGSize) -> CGPoint {
        CGPoint(x: 8 + x * (size.width - 16), y: 8 + (1 - y) * (size.height - 16))
    }

    var body: some View {
        let c = drag.live ?? curve
        let p0 = Self.point(0, 0, size), p3 = Self.point(1, 1, size)
        let p1 = Self.point(c.x1, c.y1, size), p2 = Self.point(c.x2, c.y2, size)
        ZStack(alignment: .topLeading) {
            Path { p in p.move(to: p0); p.addLine(to: p1); p.move(to: p3); p.addLine(to: p2) }
                .stroke(.secondary.opacity(0.8), lineWidth: 1)
            Path { p in p.move(to: p0); p.addCurve(to: p3, control1: p1, control2: p2) }
                .stroke(Color.accentColor, lineWidth: 2)
            ForEach(0..<2, id: \.self) { i in
                LiftingKnob(color: .accentColor, lifted: drag.dragging == i + 1 || Self.liftAll, rest: 16, lift: 30)
                    .position(i == 0 ? p1 : p2)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}

// MARK: - Group

struct GroupSections: View {
    let g: GroupModel   // as the property rows show it (VariantPresentation.presented)
    let shown: VariantPresentation
    let generation: Int
    let mono: Bool   // Clear or Tinted: no dispersion
    let inheritedMirror: Bool?   // the document's Mirror Assets; nil when not an icon
    let store: Store
    /// Several selected (the first is `g`): edits set them all; `mixed` says which values differ.
    var ids: [UUID] = []
    var mixed = MixedValues()

    /// The fields besides style keys whose differences show (MixedValues).
    static let fields: [String: (GroupModel) -> AnyHashable] = [
        "dispersion": { $0.dispersion }, "mirror": { $0.mirror }, "crossings": { String(describing: $0.crossingsMenu) },
        "fade.direction": { String(describing: $0.fade.direction) }, "fade.start": { $0.fade.start }, "fade.end": { $0.fade.end },
        "fade.curve": { String(describing: $0.fade.curve) },
    ]

    var body: some View {
        let b = GroupBinder(ids: ids.isEmpty ? [g.id] : ids, store: store)
        let multi = ids.count > 1
        let m = mixed
        let selected = ids.isEmpty ? [g.id] : ids
        let leftovers = store.isIcon && IconFile.squares(of: store.document) == .shared
            ? GroupModel.unsharedValues(store.document.groups.filter { selected.contains($0.id) }) : [:]
        let v = { (key: String) in VariantRows(key, g.variants, inEffect: shown.inEffect(g, key), store: store, mixed: m, leftovers: leftovers) }
        let off = { (key: String) in shown.inEffect(g, key) != nil }   // an appearance's row is the enabled one
        InspectorSection(title: "Color", first: true, scope: (.color, store)) {
            Keyed(g.opacity) { PropertyRow("Opacity", .opacity) { NumberField(value: b(\.opacity, g.opacity)) } }.equatable()
                .environment(\.inactiveValue, off("opacity")).environment(\.mixedValue, m("opacity"))
            v("opacity")
            Keyed(g.blendMode) { PropertyRow("Blend Mode", .blend) { BlendModePicker(mode: b(\.blendMode, g.blendMode)) } }.equatable()
                .environment(\.inactiveValue, off("blend-mode")).environment(\.mixedValue, m("blend-mode"))
            v("blend-mode")
        }
        // A scene's group drawn with the system's interface glass has its own values (SystemGlassInspector.swift).
        if inheritedMirror == nil, g.usesSystemGlass {
            SystemGlassSections(g: g, ids: ids.isEmpty ? [g.id] : ids, store: store)
        } else {
            InspectorSection(title: "Liquid Glass", scope: (.glass, store)) {
                if inheritedMirror == nil {
                    RendererRow(g: g, ids: ids.isEmpty ? [g.id] : ids, store: store)
                    GenerationRow(g: g, ids: ids.isEmpty ? [g.id] : ids, store: store)
                }
                Keyed(g.individualLighting) {
                    PropertyRow("Mode", .mode) {
                        Picker("", selection: b(\.individualLighting, g.individualLighting)) {
                            Text("Individual").tag(true)
                            Text("Combined").tag(false)
                        }
                        .labelsHidden().fixedSize()
                        .mixedMenu(m("lighting"))
                    }
                }.equatable().environment(\.inactiveValue, off("lighting"))
                v("lighting")
                // Vitro's addition: how overlapping layers meet (see Crossings.swift). Several groups: the style set on all,
                // Weave and Reset on each (each its own crossings), the count of all their changed crossings.
                let all = ids.isEmpty ? [g.id] : ids
                let changed = all.reduce(0) { n, id in n + (store.document.groupIndex(id).map { store.document.groups[$0].overrides.count } ?? 0) }
                Keyed(CrossingRowsKey(style: g.crossingsMenu, gap: g.overlapGap, changed: changed)) {
                    CrossingRows(style: b(\.crossingsMenu, g.crossingsMenu), gap: b(\.overlapGap, g.overlapGap), changed: changed,
                                 reset: { store.editGroups(all) { $0.overrides = [] } },
                                 weave: {
                                     var doc = store.document
                                     for id in all { if let o = doc.woven(id), let gi = doc.groupIndex(id) { doc.groups[gi].overrides = o } }
                                     store.document = doc
                                 }, mixedStyle: m("crossings"))
                }.equatable()
                Keyed(g.specular) {
                    PropertyRow("Specular", .specular) {
                        Picker("", selection: b(\.specular, g.specular)) {
                            ForEach(SpecularKind.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                        .mixedMenu(m("specular"))
                    }
                }.equatable().environment(\.inactiveValue, off("specular"))
                v("specular")
                Keyed([g.blurOn ? 1 : 0, g.blur]) {
                    PropertyRow("Blur", .blur) {
                        HStack(spacing: 12) {
                            RowSwitch(isOn: b(\.blurOn, g.blurOn)).environment(\.mixedValue, m("blur-material.on"))
                            NumberField(value: b(\.blur, g.blur)).disabled(!g.blurOn).environment(\.mixedValue, m("blur-material.value"))
                        }
                    }
                }.equatable().environment(\.inactiveValue, off("blur-material"))
                v("blur-material")
                // One card row holds the switch and the pad, as in Icon Composer. Generation 26 has no refraction:
                // the row stays, with a "27" badge. The pad and Dispersion show only while refraction can be set
                // (on, in 27, in effect for this appearance); several groups, some on: shown.
                let refracts = (g.refractionOn || m("refractivity.on")) && generation != 26 && !off("refractivity")
                Keyed([g.refractionOn ? 1 : 0, g.refractionStrength, g.refractionHeight, Double(generation), g.dispersion, mono ? 1 : 0, refracts ? 1 : 0]) {
                    VStack(spacing: 6) {
                        PropertyRow("Refraction", generation == 26 ? InspectorIcon(name: "27.circle") : .refraction) {
                            RowSwitch(isOn: b(\.refractionOn, g.refractionOn)).environment(\.mixedValue, m("refractivity.on"))
                        }
                        .help(generation == 26 ? "Requires Design Generation 27" : "")
                        if refracts {
                            // Several: a field sets only its own value on them all (the pad, a point, sets both).
                            RefractionPad(strength: g.refractionStrength, height: g.refractionHeight, set: { strength, height in
                                let s0 = g.refractionStrength, h0 = g.refractionHeight
                                store.editGroups(ids.isEmpty ? [g.id] : ids) {
                                    if strength != s0 || !multi { $0.refractionStrength = strength }
                                    if height != h0 || !multi { $0.refractionHeight = height }
                                }
                            }, others: ids.dropFirst().compactMap { id in
                                store.document.groupIndex(id).map { CGPoint(x: store.document.groups[$0].refractionStrength, y: store.document.groups[$0].refractionHeight) }
                            }, mixed: (m("refractivity.strength"), m("refractivity.height")))
                            .transition(.opacity)
                            // Vitro's addition: colours split as the glass bends (RenderEngine.renderDispersed).
                            PropertyRow("Dispersion", InspectorIcon(name: "rainbow")) {
                                NumberField(value: b(\.dispersion, g.dispersion)).disabled(mono).environment(\.mixedValue, m("dispersion"))
                            }
                            .vitro(g.dispersion > 0 || m("dispersion") ? .effect : nil)
                            .opacity(mono ? 0.45 : 1)
                            .help(mono ? "Not shown in Clear and Tinted" : "")
                            .transition(.opacity)
                        }
                    }
                    .animation(RowsKey.animation, value: refracts)
                }.equatable().environment(\.inactiveValue, off("refractivity"))
                v("refractivity")
                Keyed([g.translucencyOn ? 1 : 0, g.translucency]) {
                    PropertyRow("Translucency", .translucency) {
                        HStack(spacing: 12) {
                            RowSwitch(isOn: b(\.translucencyOn, g.translucencyOn)).environment(\.mixedValue, m("translucency.on"))
                            NumberField(value: b(\.translucency, g.translucency)).disabled(!g.translucencyOn).environment(\.mixedValue, m("translucency.value"))
                        }
                    }
                }.equatable().environment(\.inactiveValue, off("translucency"))
                v("translucency")
                // Vitro's additions: the fade's direction and which part of the renderer's fade covers the shape.
                // Several groups: only the part of the fade changed goes to each (their other parts stay theirs).
                Keyed(TranslucencyRowsKey(on: g.translucencyOn, fade: g.fade)) {
                    TranslucencyFadeRows(fade: multi ? Binding(get: { g.fade }, set: { new in
                        let old = g.fade
                        store.editGroups(ids) { group in
                            if new.direction != old.direction { group.fade.direction = new.direction }
                            if new.start != old.start { group.fade.start = new.start }
                            if new.end != old.end { group.fade.end = new.end }
                            if new.curve != old.curve { group.fade.curve = new.curve }
                        }
                    }) : b(\.fade, g.fade), enabled: g.translucencyOn,
                    mixed: (m("fade.direction"), m("fade.start"), m("fade.end"), m("fade.curve")))
                }.equatable()
                Keyed([Double(g.shadow.rawValue), g.shadowOpacity]) {
                    PropertyRow("Shadow", .shadow) {
                        HStack(spacing: 8) {
                            Picker("", selection: b(\.shadow, g.shadow)) {
                                Section { ForEach([ShadowKind.neutral, .chromatic], id: \.self) { Text($0.title).tag($0) } }
                            Section { Text(ShadowKind.off.title).tag(ShadowKind.off) }   // a line above Off, as Icon Composer's
                            }
                            .labelsHidden().fixedSize()
                            .mixedMenu(m("shadow.kind"))
                            NumberField(value: b(\.shadowOpacity, g.shadowOpacity)).disabled(g.shadow == .off).environment(\.mixedValue, m("shadow.value"))
                        }
                    }
                }.equatable().environment(\.inactiveValue, off("shadow"))
                v("shadow")
            }
        }
        InspectorSection(title: "Composition", scope: (.composition, store)) {
            Keyed(g.visible) { PropertyRow("Visible", .visible) { RowSwitch(isOn: b(\.visible, g.visible)) } }.equatable()
                .environment(\.inactiveValue, off("hidden")).environment(\.mixedValue, m("hidden"))
            v("hidden")
            Keyed([g.x, g.y, g.scale]) {
                LayoutRow(x: b(\.x, g.x), y: b(\.y, g.y), scale: b(\.scale, g.scale), mixed: (m("position.x"), m("position.y"), m("position.scale")))
            }.equatable().environment(\.inactiveValue, off("position"))
            v("position")
            if let inheritedMirror {
                Keyed([g.mirror.map { $0 ? 1.0 : 0 } ?? -1, inheritedMirror ? 1 : 0]) {
                    MirrorRow(mirror: b(\.mirror, g.mirror), inherited: inheritedMirror)
                }.equatable().environment(\.mixedValue, m("mirror"))
            }
        }
    }
}

// MARK: - Layer

struct LayerSections: View {
    let l: LayerModel   // as the property rows show it (VariantPresentation.presented)
    let shown: VariantPresentation
    let inheritedMirror: Bool?   // the group's or the document's mirroring; nil when not an icon
    let store: Store
    /// Several selected (the first is `l`): edits set them all; `mixed` says which values differ.
    var ids: [UUID] = []
    var mixed = MixedValues()
    @AppStorage("showTextSection") private var showText = true

    /// The fields besides style keys whose differences show (MixedValues).
    static let fields: [String: (LayerModel) -> AnyHashable] = [
        "kind": { String(describing: $0.kind) }, "width": { $0.width }, "height": { $0.height }, "radius": { $0.radius },
        "shapeKind": { $0.shapeKind.rawValue }, "shapeContinuous": { $0.shapeContinuous }, "shapeSides": { $0.shapeSides },
        "shapeInner": { $0.shapeInner }, "shapeExponent": { $0.shapeExponent },
        "text": { $0.text }, "fontSize": { $0.fontSize }, "fontWeight": { $0.fontWeight }, "path": { $0.path }, "mirror": { $0.mirror },
        "typeFamily": { $0.typeFamily }, "typeFace": { $0.typeFace }, "typeItalic": { $0.typeItalic },
        "typeUnderline": { $0.typeUnderline }, "typeStrikethrough": { $0.typeStrikethrough }, "typeTracking": { $0.typeTracking },
        "typeLineHeight": { $0.typeLineHeight }, "typeAlignment": { $0.typeAlignment.rawValue },
        // A vector layer's role (plain art, edge highlight, intersection): their rows differ.
        "role": { $0.highlight != nil ? "highlight" : $0.intersection != nil ? "intersection" : "plain" },
        "strokeWidth": { $0.vector?.strokeWidth ?? -1 }, "sources": { ($0.highlight?.sources ?? $0.intersection?.sources ?? []).map(\.uuidString) },
        "ring.outline": { String(describing: $0.ring?.outline) }, "ring.corners": { String(describing: $0.ring?.corners) },
        "ring.distance": { $0.ring?.distance ?? 0 }, "ring.thickness": { $0.ring?.thickness ?? 0 }, "ring.minCorner": { $0.ring?.minCorner ?? 0 },
        "grid.outline": { String(describing: $0.grid?.outline) }, "grid.lineWidth": { $0.grid?.lineWidth ?? 0 },
        "grid.rimInset": { $0.grid?.rimInset ?? 0 }, "grid.rimWidth": { $0.grid?.rimWidth ?? 0 },
        "grid.bendStart": { $0.grid?.bendStart ?? 0 }, "grid.bendReach": { $0.grid?.bendReach ?? 0 },
    ]

    var body: some View {
        let b = LayerBinder(ids: ids.isEmpty ? [l.id] : ids, store: store)
        let multi = ids.count > 1
        let m = mixed
        let selected = ids.isEmpty ? [l.id] : ids
        let leftovers = store.isIcon && IconFile.squares(of: store.document) == .shared
            ? LayerModel.unsharedValues(store.document.groups.flatMap(\.layers).filter { selected.contains($0.id) }) : [:]
        let v = { (key: String) in VariantRows(key, l.variants, inEffect: shown.inEffect(l, key), store: store, mixed: m, leftovers: leftovers) }
        let off = { (key: String) in shown.inEffect(l, key) != nil }   // an appearance's row is the enabled one
        // Text layers (Vitro's own, so outside Icon Composer's order): their type first, as Pixelmator Pro's Type.
        let text = l.kind == .text && !(multi && (m("kind") || m("role")))
        if text {
            Section {
                if showText { TextRows(l: l, b: b, store: store, mixed: m) }   // TextLayout.swift
            } header: {
                DisclosureHeader(title: "Text", isOpen: $showText, detail: TextRows.summary(l, mixed: m), first: true, vitroOnly: .artwork)
            } footer: {
                Color.clear.frame(height: 0)   // as Render Steps' (keeps the next section's header a header)
            }
        }
        InspectorSection(title: "Color", first: !text, scope: (.color, store)) {
            Keyed(l.opacity) { PropertyRow("Opacity", .opacity) { NumberField(value: b(\.opacity, l.opacity)) } }.equatable()
                .environment(\.inactiveValue, off("opacity")).environment(\.mixedValue, m("opacity"))
            v("opacity")
            Keyed(l.blendMode) { PropertyRow("Blend Mode", .blend) { BlendModePicker(mode: b(\.blendMode, l.blendMode)) } }.equatable()
                .environment(\.inactiveValue, off("blend-mode")).environment(\.mixedValue, m("blend-mode"))
            v("blend-mode")
            FillEditor(fill: b(\.fill, l.fill), kinds: VariantRows.fillKinds(true), disabled: off("fill"), dimTitle: false,
                       layers: store.document.imageFillLayers(except: l.id), chooseFile: { store.chooseImage()?.path }, marksVitroOnly: true)
                .environment(\.mixedValue, m("fill.kind"))
            v("fill")
        }
        InspectorSection(title: "Liquid Glass", scope: (.glass, store)) {
            Keyed(l.glass) { PropertyRow("Effects", .effects) { RowSwitch(isOn: b(\.glass, l.glass)) } }.equatable()
                .environment(\.inactiveValue, off("glass")).environment(\.mixedValue, m("glass"))
            v("glass")
        }
        InspectorSection(title: "Composition", scope: (.composition, store)) {
            Keyed(l.visible) { PropertyRow("Visible", .visible) { RowSwitch(isOn: b(\.visible, l.visible)) } }.equatable()
                .environment(\.inactiveValue, off("hidden")).environment(\.mixedValue, m("hidden"))
            v("hidden")
            // Several selected: the kind's own rows when they are all of one kind (and role), their differing values
            // marked; of different kinds, only what they share (as Icon Composer's).
            let all = ids.isEmpty ? [l.id] : ids
            if multi && (m("kind") || m("role")) {
                EmptyView()
            } else if multi && l.kind == .image {
                PropertyRow("Image", .image) {
                    Menu(m("path") ? "Multiple" : URL(fileURLWithPath: l.path).lastPathComponent) {
                        Button("Replace…") {   // every selected image layer takes the picture
                            if let url = store.chooseImage() { store.editLayers(ids) { $0.path = url.path } }
                        }
                    }
                    .fixedSize()
                }
            } else {
            switch l.kind {
            case .shape:
                Keyed([l.width, l.height]) {
                    PropertyRow("Size", InspectorIcon(name: "rectangle")) {
                        HStack(spacing: 8) {
                            NumberField(value: b(\.width, l.width), unit: "pt", factor: 1, range: 1...12288, step: 1, prefix: "w", width: 70)
                                .environment(\.mixedValue, m("width"))
                            NumberField(value: b(\.height, l.height), unit: "pt", factor: 1, range: 1...12288, step: 1, prefix: "h", width: 70)
                                .environment(\.mixedValue, m("height"))
                        }
                    }
                }.equatable()
                ShapeRows(l: l, b: b, mixed: m)   // Shapes.swift
            case .text:
                EmptyView()   // the Text section, at the top
            case .vector where l.intersection != nil:
                IntersectionRows(ids: all, names: m("sources") ? nil : (l.intersection?.sources ?? []).map { s in
                    store.document.indices(ofLayer: s).map { store.document.groups[$0.group].layers[$0.layer].name } ?? "?"
                }, store: store)
            case .vector where l.highlight != nil:
                HighlightRows(ids: all, sources: m("sources") ? nil : l.highlight?.sources.count ?? 0, store: store)
            case .vector:
                Keyed([l.width, l.height]) {
                    PropertyRow("Size", InspectorIcon(name: "rectangle")) {
                        HStack(spacing: 8) {
                            NumberField(value: b(\.width, l.width), unit: "pt", factor: 1, range: 1...12288, step: 1, prefix: "w", width: 70)
                                .environment(\.mixedValue, m("width"))
                            NumberField(value: b(\.height, l.height), unit: "pt", factor: 1, range: 1...12288, step: 1, prefix: "h", width: 70)
                                .environment(\.mixedValue, m("height"))
                        }
                    }
                }.equatable()
                if let art = l.vector, art.stroke != nil {
                    Keyed(art.strokeWidth) {
                        PropertyRow("Stroke", InspectorIcon(name: "pencil.line")) {
                            NumberField(value: Binding(get: { art.strokeWidth }, set: { w in store.editLayers(all) { if $0.vector?.stroke != nil { $0.setStrokeWidth(w) } } }),
                                        unit: "pt", factor: 1, range: 0...2000, step: 1)
                        }
                    }.equatable().environment(\.mixedValue, m("strokeWidth"))
                }
            case .ring:
                RingRows(ids: all, spec: l.ring ?? RingSpec(), store: store, mixed: m)
            case .grid:
                BlueprintGridRows(ids: all, spec: l.grid ?? BlueprintGridSpec(), store: store, mixed: m)
            case .image:
                Keyed(l.path) {
                    PropertyRow("Image", .image) {
                        Menu(URL(fileURLWithPath: l.path).lastPathComponent) {
                            Button("Replace…") {
                                if let url = store.chooseImage() {
                                    let size = AppearanceImage.size(of: url.path, like: l, icon: store.isIcon)
                                    store.editLayer(l.id) { $0.path = url.path; $0.width = size.width; $0.height = size.height }
                                }
                            }
                            if all.count == 1 {   // another image in one appearance (AppearanceImage.swift)
                                ForEach(AppearanceImage.appearances(icon: store.isIcon), id: \.self) { a in
                                    Button("Replace for \(StyleVariants.title(a))…") { store.replaceImage(of: l.id, in: a) }
                                }
                            }
                            Button("Copy Image") { ImageClipboard.copy(path: l.path) }
                            if all.count == 1 {   // a file drawn elsewhere, followed (LinkedFiles.swift)
                                Divider()
                                if let link = l.link {
                                    Text("Follows \(link.title)")
                                    Button("Show Linked File in Finder") { store.revealLinkedFile() }
                                    Button("Reload Linked Files") { store.reloadLinks() }
                                    Button("Unlink") { store.unlinkSelectedLayer() }
                                } else {
                                    Button("Link to File…") { store.linkSelectedLayer() }
                                }
                            }
                            if all.count == 1, Rasterizer.isSVG(l.path), !l.followsOthers {
                                Divider()
                                Menu("Split into Layers") {   // SVGSplit.swift
                                    ForEach(SVGSplit.Mode.allCases, id: \.self) { m in Button(m.title) { store.splitLayer(by: m) } }
                                }
                            }
                        }
                        .fixedSize()
                    }
                }.equatable()
                if all.count == 1, let link = l.link { LinkedRow(id: l.id, link: link, problems: store.linkProblemsState) }   // LinkedFiles.swift
                if all.count == 1, Rasterizer.isSVG(l.path), !l.followsOthers { SVGContentRows(id: l.id, path: l.path, showsColors: SVGEdit.showsOwnColors(l), store: store) }   // SVGEdit.swift
                if store.isIcon { SVGLoopsNote(path: l.path); SVGStrokesNote(id: l.id, path: l.path, store: store) }
            }
            }
            if !l.followsOthers {   // a ring stays centred at its size (centreRings), a highlight on its sources (followHighlights)
                // An icon's layers are placed from the canvas's centre, as Icon Composer shows them (icon.json's
                // translation-in-points); other scenes' from the top left corner.
                let o = store.isIcon ? CGPoint(x: store.document.canvasWidth / 2, y: store.document.canvasHeight / 2) : .zero
                let st = LayerRotation.stretch(l)
                let stretched = all.count == 1 && LayerRotation.stretched(l)   // shown once stretched (Free Transform)
                let vitroParts = [l.rotation.map { _ in "Rotation" }, LayerRotation.stretched(l) ? "Stretch" : nil, l.flipped == true ? "Flip" : nil]
                    .compactMap { $0 }
                Keyed([l.x, l.y, l.scale, o.x, o.y, l.rotation ?? 0, st.width, st.height, stretched ? 1 : 0, l.flipped == true ? 1 : 0]) {
                    LayoutRow(x: Binding(get: { l.x - o.x }, set: { b(\.x, l.x).wrappedValue = $0 + o.x }),
                              y: Binding(get: { l.y - o.y }, set: { b(\.y, l.y).wrappedValue = $0 + o.y }), scale: b(\.scale, l.scale),
                              mixed: (m("position.x"), m("position.y"), m("position.scale")),
                              rotation: Binding(get: { l.rotation ?? 0 }, set: { v in
                                  let a = LayerRotation.normalized(v)
                                  store.editLayer(l.id) { $0.rotation = abs(a) < 1e-9 ? nil : a }
                              }),
                              stretch: stretched ? (Binding(get: { st.width }, set: { v in
                                  store.editLayer(l.id) { $0.stretch = LayerRotation.stretchValue(CGSize(width: v, height: st.height)) }
                              }), Binding(get: { st.height }, set: { v in
                                  store.editLayer(l.id) { $0.stretch = LayerRotation.stretchValue(CGSize(width: st.width, height: v)) }
                              })) : nil, vitroParts: vitroParts)
                }.equatable().environment(\.inactiveValue, off("position"))
                VariantRows("position", l.variants, inEffect: shown.inEffect(l, "position"), store: store, mixed: m, origin: o, leftovers: leftovers)
            }
            if let inheritedMirror {
                Keyed([l.mirror.map { $0 ? 1.0 : 0 } ?? -1, inheritedMirror ? 1 : 0]) {
                    MirrorRow(mirror: b(\.mirror, l.mirror), inherited: inheritedMirror)
                }.equatable().environment(\.mixedValue, m("mirror"))
            }
        }
    }
}

/// Groups and layers selected together: only what they share, as Icon Composer's (Opacity, Visible, Layout), each
/// showing "--" or "Multiple" where they differ; an edit sets them all.
struct CommonSections: View {
    let layers: [LayerModel]
    let groups: [GroupModel]
    let icon: Bool
    let store: Store

    private func set(_ layer: @escaping (inout LayerModel) -> Void, _ group: @escaping (inout GroupModel) -> Void) {
        var doc = store.document
        for l in layers { if let (gi, li) = doc.indices(ofLayer: l.id) { layer(&doc.groups[gi].layers[li]) } }
        for g in groups { if let gi = doc.groupIndex(g.id) { group(&doc.groups[gi]) } }
        store.document = doc
    }

    var body: some View {
        // A layer's place in an icon is from the canvas's centre (as its own Layout field shows); a group's is an offset.
        let o = icon ? CGPoint(x: store.document.canvasWidth / 2, y: store.document.canvasHeight / 2) : .zero
        let values = layers.map { (op: $0.opacity, vis: $0.visible, x: $0.x - o.x, y: $0.y - o.y, s: $0.scale) }
            + groups.map { (op: $0.opacity, vis: $0.visible, x: $0.x, y: $0.y, s: $0.scale) }
        let first = values[0]
        let differ = { (f: ((op: Double, vis: Bool, x: Double, y: Double, s: Double)) -> AnyHashable) -> Bool in Set(values.map(f)).count > 1 }
        // Opacity's appearances (Dark, Mono…): a row each that some of them have; "Multiple" where they differ.
        let own = layers.map { Dictionary(uniqueKeysWithValues: ($0.variants?.overrides("opacity") ?? []).map { ($0.variant, $0.value) }) }
            + groups.map { Dictionary(uniqueKeysWithValues: ($0.variants?.overrides("opacity") ?? []).map { ($0.variant, $0.value) }) }
        let shownVariants = StyleVariants.order.filter { v in own.contains { $0[v] != nil } }
        InspectorSection(title: "Color", first: true, scope: (.color, store)) {
            PropertyRow("Opacity", .opacity) {
                NumberField(value: Binding(get: { first.op }, set: { v in set({ $0.opacity = v }, { $0.opacity = v }) }))
            }
            .environment(\.mixedValue, differ { $0.op })
            ForEach(shownVariants, id: \.self) { v in
                let values = Set(own.map { $0[v] })
                PropertyRow(StyleVariants.title(v), nil) {
                    Text(values.count > 1 ? "Multiple" : (values.first.flatMap { $0 }?.summary("opacity") ?? "")).foregroundStyle(.secondary)
                }
                .foregroundStyle(.secondary)
                .padding(.vertical, -2)
            }
        }
        InspectorSection(title: "Composition", scope: (.composition, store)) {
            PropertyRow("Visible", .visible) {
                RowSwitch(isOn: Binding(get: { first.vis }, set: { v in set({ $0.visible = v }, { $0.visible = v }) }))
            }
            .environment(\.mixedValue, differ { $0.vis })
            LayoutRow(x: Binding(get: { first.x }, set: { v in set({ $0.x = v + o.x }, { $0.x = v }) }),
                      y: Binding(get: { first.y }, set: { v in set({ $0.y = v + o.y }, { $0.y = v }) }),
                      scale: Binding(get: { first.s }, set: { v in set({ $0.scale = v }, { $0.scale = v }) }),
                      mixed: (differ { $0.x }, differ { $0.y }, differ { $0.s }))
        }
    }
}

/// Under an SVG layer's image: generation 26 (iOS 26, Icon Composer's 26 preview) fills this SVG's unfilled strokes
/// or invisible shapes (`SVGStrokes`); Vitro's own 26 preview draws it as meant, so say so and offer the converted copy.
struct SVGStrokesNote: View {
    let id: UUID
    let path: String
    let store: Store

    var body: some View {
        let r = SVGStrokes.report(path: path)
        if r.any {
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    Text(message(r)).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                Button("Convert Strokes to Outlines") {
                    if let url = SVGStrokes.convert(path: path) { store.editLayer(id) { $0.path = url.path } }
                }
                .controlSize(.small)
                .help("Uses a converted copy; the original file is unchanged")
            }
            .padding(.vertical, 4)
        }
    }

    private func message(_ r: SVGStrokes.Report) -> String {
        var what: [String] = []
        if r.strokes > 0 { what.append(r.strokes == 1 ? "1 unfilled stroke" : "\(r.strokes) unfilled strokes") }
        if r.hidden > 0 { what.append(r.hidden == 1 ? "1 invisible shape" : "\(r.hidden) invisible shapes") }
        // iOS 26 and Icon Composer's 26 preview fill them in; Vitro's 26 preview draws the SVG as it is.
        return "In iOS 26, this SVG’s " + what.joined(separator: " and ") + (r.strokes + r.hidden == 1 ? " is" : " are") + " drawn filled."
    }
}

/// Under an SVG layer whose `<use>` elements show themselves (`SVGLoops`): Vitro draws it without them, but Icon Composer
/// and Xcode hang or fail on the file itself.
struct SVGLoopsNote: View {
    let path: String

    var body: some View {
        let r = SVGLoops.report(path: path)
        if r.loops {
            Label {
                Text(r.uses == 1 ? "A <use> element in this SVG shows itself in a loop. Vitro leaves it out; Icon Composer and Xcode can’t read the file."
                                 : "\(r.uses) <use> elements in this SVG show themselves in a loop. Vitro leaves them out; Icon Composer and Xcode can’t read the file.")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.vertical, 4)
        }
    }
}

/// Under iOS's and macOS's own rows in an icon whose iOS and macOS share one design: Icon Composer and Vitro draw the
/// shared values, Xcode builds these into the app (`Styled.unsharedValues`; `vitro check` warns of them).
struct PlatformLeftoversNote: View {
    let rows: [String]   // the rows' names ("iOS", "iOS Dark", …)
    let count: Int       // how many rows (two properties' "iOS" rows are two)

    var body: some View {
        let names = ListFormatter.localizedString(byJoining: rows)
        Label {
            Text(count == 1
                 ? "The app’s icon uses the \(names) value above, not the shared one the canvas shows: Xcode builds it in. Control-click it and choose Remove Variation, or make iOS and macOS Unique."
                 : "The app’s icon uses the \(names) values above, not the shared ones the canvas shows: Xcode builds them in. Control-click one and choose Remove Variation, or make iOS and macOS Unique.")
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.vertical, 4)
    }
}

// MARK: - Canvas root

struct CanvasSections: View {
    let background: Fill
    let variants: StyleVariants?
    let shown: VariantPresentation
    let store: Store
    @ObservedObject var toolbar: Snapshot<ToolbarState>

    init(background: Fill, variants: StyleVariants?, shown: VariantPresentation, store: Store) {
        self.background = background
        self.variants = variants
        self.shown = shown
        self.store = store
        toolbar = store.toolbarState
    }

    var body: some View {
        if toolbar.value.appearance.isMono && store.isIcon {
            // As in Icon Composer: Clear and Tinted draw the renderer's own plate instead of the background.
            Section {
                Text("The background layer cannot be edited in Mono mode.")   // primary, as Icon Composer's (2026-11-28)
            } header: {
                Text("Color")
            }
        } else {
            colorSection
        }
    }

    @ViewBuilder private var colorSection: some View {
        Section {
            // With the scope on All and an appearance's own background shown, this row holds the base one (VariantPresentation).
            let inEffect = shown.listsVariants(.color) ? shown.chain.keys.first { variants?.specialized[$0]?["fill"] != nil } : nil
            let base: Fill = { if inEffect != nil, case .fill(let f)? = variants?.base["fill"] { f } else { background } }()
            FillEditor(fill: Binding(get: { base }, set: { store.document.background = $0 }),
                       kinds: VariantRows.fillKinds(false, icon: store.isIcon), imageAction: {
                if let url = store.chooseImage() { store.setBackgroundImage(path: url.path) }
            }, videoAction: {
                if let url = store.chooseVideo() { store.setBackgroundVideo(path: url.path) }
            }, opacity: false, disabled: inEffect != nil, dimTitle: false)
            .help(store.isIcon ? "" : "None: transparent; the canvas background isn’t exported")
            VariantRows("fill", variants, inEffect: inEffect, store: store, layerFill: false,
                        leftovers: store.isIcon && IconFile.squares(of: store.document) == .shared ? SceneDocument.unsharedValues([store.document]) : [:])
        } header: {
            HStack {
                Text("Color")
                Spacer()
                ScopePicker(section: .color, store: store)
            }
        }
    }
}

// MARK: - Document settings

/// The second tab's document settings, as Icon Composer's Document inspector: the canvas, and for an icon its
/// platforms, SVG colours and right to left.
struct DocumentSections: View {
    let state: RenderState
    let store: Store
    @ObservedObject var toolbar: Snapshot<ToolbarState>

    init(state: RenderState, store: Store) {
        self.state = state
        self.store = store
        toolbar = store.toolbarState
    }

    static let presets: [(String, Double, Double)] = [
        ("1920 × 1080 Landscape", 1920, 1080), ("2560 × 1440 Landscape", 2560, 1440), ("3840 × 2160 Landscape", 3840, 2160),
        ("1080 × 1920 Portrait", 1080, 1920), ("1080 × 1350 Portrait 4:5", 1080, 1350),
        ("1080 × 1080 Square", 1080, 1080), ("1024 × 1024 Icon", 1024, 1024),
    ]

    var body: some View {
        let canvas = state.canvas
        let displayP3: Bool? = state.icon ? state.displayP3 : nil
        let mirrorAssets: Bool?? = state.icon ? .some(state.mirrorAssets) : nil
        InspectorSection(title: "Canvas", first: true) {
            PropertyRow("Size", InspectorIcon(name: "aspectratio")) {
                HStack(spacing: 8) {
                    NumberField(value: Binding(get: { canvas.width }, set: { store.setCanvas(width: $0.rounded(), height: canvas.height) }),
                                unit: "pt", factor: 1, range: 16...12288, step: 2, prefix: "w", width: 78)
                    NumberField(value: Binding(get: { canvas.height }, set: { store.setCanvas(width: canvas.width, height: $0.rounded()) }),
                                unit: "pt", factor: 1, range: 16...12288, step: 2, prefix: "h", width: 78)
                }
            }
            PropertyRow("Presets", nil) {
                Menu("Choose") {
                    ForEach(Self.presets, id: \.0) { p in Button(p.0) { store.setCanvas(width: p.1, height: p.2) } }
                }
                .fixedSize()
            }
        }
        if displayP3 != nil { platformsSection }
        if let displayP3 {
            // Icon Composer's document inspector, "SVG Colors".
            Section {
                PropertyRow("Use Display P3 if untagged", InspectorIcon(name: "paintpalette")) {
                    RowSwitch(isOn: Binding(get: { displayP3 }, set: { store.document.svgDisplayP3 = $0 ? true : nil }))
                }
            } header: {
                Text("SVG Colors").padding(.top, 27.5)
            } footer: {
                Color.clear.frame(height: 0)
            }
        }
        if let mirrorAssets {
            Section {
                PropertyRow("Mirror Assets", InspectorIcon(name: "arrow.trianglehead.left.and.right.righttriangle.left.righttriangle.right")) {
                    RowSwitch(isOn: Binding(get: { mirrorAssets == true }, set: { store.document.mirrorAssets = $0 ? true : nil }))
                }
                // Vitro's own preview (Icon Composer has none), here beside what it shows rather than on the toolbar,
                // where it was until 2026-11-29: it is seldom wanted. Also View ▸ Right to Left (⌥⌘R).
                // Disabled while nothing mirrors: it would show the icon unchanged.
                let can = toolbar.value.canPreviewRightToLeft
                PropertyRow("Preview", nil) {
                    RowSwitch(isOn: Binding(get: { toolbar.value.rightToLeft }, set: { store.document.rightToLeft = $0 ? true : nil }))
                }
                .disabled(!can)
                .opacity(can ? 1 : 0.45)
                .help(can ? "" : "No layers are set to Mirror")
            } header: {
                Text("Right to Left").padding(.top, 27.5)
            } footer: {
                // The file's "implicit-asset-mirroring" / "asset-mirroring": actool compiles them (measured), Apple
                // documents neither, so they may change or stop working.
                Text("Apple hasn’t documented this setting. It may change or stop working in a future release.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Icon Composer's document inspector, "Platforms" (measured 2026-12-01): the square icon in one of four modes, or
    /// off; the watch icon on or off. Turning the square icon back on brings Shared, as there. Vitro keeps one on (Icon
    /// Composer lets both go, leaving an icon for nothing). As there, no row icons and no footer.
    @ViewBuilder private var platformsSection: some View {
        let s = toolbar.value
        let squares = s.squares, watch = s.platforms.contains(.watch)
        Section {
            PropertyRow("iOS, macOS", nil) {
                HStack(spacing: 8) {
                    if let squares {
                        Picker("", selection: Binding(get: { squares }, set: { store.setPlatforms(squares: $0, watch: watch) })) {
                            Text(SquarePlatforms.shared.title).tag(SquarePlatforms.shared)
                            Text(SquarePlatforms.unique.title).tag(SquarePlatforms.unique)
                            Divider()
                            Text(SquarePlatforms.iOS.title).tag(SquarePlatforms.iOS)
                            Text(SquarePlatforms.macOS.title).tag(SquarePlatforms.macOS)
                        }
                        .labelsHidden().fixedSize()
                    }
                    RowSwitch(isOn: Binding(get: { squares != nil }, set: { store.setPlatforms(squares: $0 ? .shared : nil, watch: watch) }))
                        .disabled(squares != nil && !watch)
                        .help(squares != nil && !watch ? "At least one platform is required" : "")
                }
            }
            PropertyRow("watchOS", nil) {
                RowSwitch(isOn: Binding(get: { watch }, set: { store.setPlatforms(squares: squares, watch: $0) }))
                    .disabled(watch && squares == nil)
                    .help(watch && squares == nil ? "At least one platform is required" : "")
            }
        } header: {
            Text("Platforms").padding(.top, 27.5)
        }
    }
}

// MARK: - Render pane

/// The second pane, the Document inspector (Icon Composer's name): the document's settings. App-wide ones (preview
/// resolution, the performance overlay) are in Settings.
struct RenderPane: View {
    let store: Store   // writes only
    @ObservedObject var state: Snapshot<RenderState>
    @AppStorage("showRenderSteps") private var showSteps = false
    @AppStorage("showGlassMapsSection") private var showMaps = false

    init(store: Store) {
        self.store = store
        state = store.renderState
    }

    var body: some View {
        let s = state.value
        InspectorForm {
            DocumentSections(state: s, store: store)
            InspectorSection(title: "Lighting") {
                PropertyRow("Angle", InspectorIcon(name: "sun.max")) {
                    NumberField(value: angleDegrees, unit: "°", factor: 1, range: 0...359.9, step: 1)
                }
                PropertyRow("Intensity", InspectorIcon(name: "sun.max.fill")) {
                    NumberField(value: Binding(get: { s.lightIntensity }, set: { store.document.lightIntensity = $0 }), range: 0...2)
                }
            }
            InspectorSection(title: "Effects") {
                PropertyRow("Design Generation", InspectorIcon(name: GenerationRow.symbol(s.generation))) {
                    Picker("", selection: Binding(get: { s.generation }, set: { store.document.generation = $0 })) {
                        Text("27").tag(27)
                        Text("26").tag(26)
                        Text("Off").tag(0)
                    }
                    .labelsHidden().fixedSize()
                }
                if s.uses26 {
                    // Dimmed while no group in 26 refracts, as other settings that would do nothing (the stored value is
                    // kept). A group's Refraction switch still works in 26, so this never locks itself out.
                    PropertyRow("27 Refraction", InspectorIcon(name: "drop")) {
                        RowSwitch(isOn: Binding(get: { s.refractionFrom27 }, set: { store.document.refractionFrom27 = $0 ? true : nil }))
                    }
                    .vitro(s.refractionFrom27 ? .effect : nil)
                    .disabled(!s.refracts26)
                    .opacity(s.refracts26 ? 1 : 0.45)
                    .help(s.refracts26 ? "Apply Design Generation 27 refraction" : "No group uses Refraction")
                }
            }
            // The renderer's steps, to see what each adds: the document keeps them, but they are seldom wanted, so the
            // section starts closed (as a Keynote inspector's disclosure).
            Section {
                // A step the generation does not have shows off and dimmed; its stored setting is kept for when
                // the generation changes back.
                if showSteps { ForEach(StepToggle.all, id: \.name) { step in
                    let generation = step.name == "Refraction" && s.generation == 26 && s.refractionFrom27 ? 27 : s.generation
                    let supported = step.supported(in: generation)
                    PropertyRow(step.name, nil) {
                        RowSwitch(isOn: Binding(
                            get: { supported && step.isOn(s.steps) },
                            set: { on in step.set(&store.document, on) }))
                    }
                    .disabled(!supported)
                    .opacity(supported ? 1 : 0.45)
                    .help(step.help(in: generation))
                } }
            } header: {
                // Closed, it still says when steps are off: they change what the canvas shows.
                let off = StepToggle.all.filter { step in
                    let generation = step.name == "Refraction" && s.generation == 26 && s.refractionFrom27 ? 27 : s.generation
                    return step.supported(in: generation) && !step.isOn(s.steps)
                }.count
                DisclosureHeader(title: "Render Steps", isOpen: $showSteps, detail: off > 0 ? "\(off) Off" : nil)
            } footer: {
                // Closed, the section has no rows, and the form gives the header after a section with neither rows
                // nor footer the footer's style (lighter, not bold): an empty footer keeps Glass Maps' header a header.
                Color.clear.frame(height: 0)
            }
            glassMapsSection(s)
        }
        .animation(.easeInOut(duration: 0.2), value: rowsKey)
    }

    /// View ▸ Glass Maps, under Render Steps: one map at a time (or none) drawn over the canvas. A view setting, as the
    /// menu's, not the document's: closed at first, as Render Steps, its header naming the map shown.
    @ViewBuilder private func glassMapsSection(_ s: RenderState) -> some View {
        Section {
            // Rows as Render Steps' (an inline Picker restyles the section's header and is not indented as they are),
            // each with a radio button: one map at a time.
            if showMaps { ForEach(GlassMapsView.allCases, id: \.self) { v in
                PropertyRow(v.title, nil) {
                    RadioButton(title: v.title, isOn: s.glassMaps == v) { store.glassMaps = v }.fixedSize()
                }
                .contentShape(Rectangle())
                .onTapGesture { if s.icon { store.glassMaps = v } }
                .help(v.help)
                .disabled(!s.icon)
                .opacity(s.icon ? 1 : 0.45)
            } }
        } header: {
            DisclosureHeader(title: "Glass Maps", isOpen: $showMaps, detail: s.glassMaps == .off ? nil : s.glassMaps.title)
        } footer: {
            if showMaps {
                Text(s.icon ? "Select a group to show only its maps." : "Available for icons only.")
            } else {
                Color.clear.frame(height: 0)   // as Render Steps' (for a section after this one)
            }
        }
    }

    /// Which rows the pane has: when it changes, rows fade in and out and the rest slide (not for value changes, which
    /// would lag behind a drag).
    private var rowsKey: [Bool] { [state.value.uses26] }

    private var angleDegrees: Binding<Double> {
        // Where the light comes from, clockwise from the top (the dial's reading; Auto shows its direction).
        Binding(get: {
            let s = state.value
            return Double(LightDial.degrees(s.lightAngle == 0 ? SceneDocument.defaultLightBearing(generation: s.generation) : s.lightAngle))
        }, set: { store.document.lightAngle = SceneDocument.lightAngle(bearing: $0 * .pi / 180) })
    }
}

/// A section header that opens and closes the section, as Keynote's inspector disclosures: the form's own disclosure
/// sat at the inspector's edge, above the title (the title's top padding is the space between sections), so the
/// chevron is the header's own, at its end, and the whole header is the button. Closed, `detail` says what the hidden
/// rows are set to when that changes what the canvas shows.
struct DisclosureHeader: View {
    let title: String
    @Binding var isOpen: Bool
    var detail: String?
    var first = false   // the pane's first section: no space above
    var vitroOnly: VitroOnly? = nil

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { isOpen.toggle() }
        } label: {
            HStack {
                Text(L(title))
                if let vitroOnly { VitroBadge(kind: vitroOnly) }
                Spacer()
                if !isOpen, let detail { Text(L(detail)).foregroundStyle(.secondary) }
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L(title))
        .accessibilityValue(L(isOpen ? "Expanded" : "Collapsed"))
        .padding(.top, first ? 0 : 27.5)
    }
}

/// AppKit's radio button, alone (its title only for VoiceOver): SwiftUI draws radio buttons only as a whole group.
struct RadioButton: NSViewRepresentable {
    let title: String
    let isOn: Bool
    let action: () -> Void

    func makeNSView(context: Context) -> NSButton {
        let b = NSButton(radioButtonWithTitle: "", target: context.coordinator, action: #selector(Coordinator.click))
        b.setAccessibilityLabel(L(title))
        return b
    }

    func updateNSView(_ b: NSButton, context: Context) {
        context.coordinator.action = action
        b.state = isOn ? .on : .off
        b.setAccessibilityLabel(L(title))
    }

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func click() { action() }
    }
}

enum RendererInfo {
    static let text: String = GlassRendererInfo()
}

struct StepToggle {
    let name: String
    var help = ""
    /// The generations in which the step changes anything (26, 27, or 0 = effects off).
    var generations: Set<Int> = [26, 27]
    let isOn: (Int) -> Bool
    let set: (inout SceneDocument, Bool) -> Void

    /// One of the renderer's own steps.
    static func renderer(_ name: String, bit: Int, generations: Set<Int> = [26, 27]) -> StepToggle {
        StepToggle(name: name, generations: generations, isOn: { $0 & bit != 0 },
                   set: { d, on in d.steps = on ? d.steps | bit : d.steps & ~bit })
    }

    /// Measured with each step off, in Default, Dark and Clear at two light angles: Darklights changes nothing in 26;
    /// with effects off, Highlights, Darklights, Shadow and Translucency change nothing.
    /// The renderer's glass step (0x200) is what the glass shows of what is behind it, and off renders exactly as
    /// Refraction and Blur both at 0 (--stepcheck: 26, 27 and effects off, Default / Dark / Clear; 27 Clear within
    /// 0.005), so it is shown as two steps that zero one each (`SceneDocument.Steps`). Refraction still changes a
    /// little in 26 and with effects off (at most 0.036 and 0.057 of full scale on the test scene), so it stays
    /// available there.
    static let all = [
        renderer("Highlights", bit: 0x20),
        renderer("Darklights", bit: 0x40, generations: [27]),
        renderer("Shadow", bit: 0x80),
        renderer("Translucency", bit: 0x100),
        StepToggle(name: "Refraction", help: "", generations: [0, 26, 27],
                   isOn: { SceneDocument.stepOn($0, off: SceneDocument.Steps.refractionOff) }, set: { d, on in d.refractionStep = on }),
        StepToggle(name: "Blur", help: "", generations: [0, 26, 27],
                   isOn: { SceneDocument.stepOn($0, off: SceneDocument.Steps.blurOff) }, set: { d, on in d.blurStep = on }),
    ]

    func supported(in generation: Int) -> Bool { generations.contains(generation) }

    func help(in generation: Int) -> String {
        if supported(in: generation) {
            if name == "Refraction", generation != 27 {
                return generation == 0 ? "Effects are off; little changes" : "Generation 26 has no refraction: this changes very little"
            }
            return help
        }
        return generation == 0 ? "Effects are off" : "Generation 26 has no \(name.lowercased())"
    }
}

/// A concentric ring's settings (ConcentricRing.swift): which edge it follows, how its corners are made, how far in it
/// starts and how wide it is.
struct RingRows: View {
    let ids: [UUID]   // several rings selected: a field sets only its own value on each
    let spec: RingSpec
    let store: Store
    var mixed = MixedValues()

    private func bind<T>(_ key: WritableKeyPath<RingSpec, T>) -> Binding<T> {
        Binding(get: { spec[keyPath: key] }, set: { v in store.editLayers(ids) { var r = $0.ring ?? RingSpec(); r[keyPath: key] = v; $0.ring = r } })
    }

    var body: some View {
        Keyed([Double(RingSpec.Outline.allCases.firstIndex(of: spec.outline) ?? 0), Double(RingSpec.Corners.allCases.firstIndex(of: spec.corners) ?? 0)]) {
            PropertyRow("Edge", InspectorIcon(name: "app")) {
                HStack(spacing: 8) {
                    Picker("", selection: bind(\.outline)) {
                        ForEach(RingSpec.Outline.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    .mixedMenu(mixed("ring.outline"))
                    Picker("", selection: bind(\.corners)) {
                        ForEach(RingSpec.Corners.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    .mixedMenu(mixed("ring.corners"))
                    .disabled(spec.outline == .circle)
                }
            }
            .vitro(.artwork)
        }.equatable()
        Keyed([spec.distance, spec.thickness]) {
            PropertyRow("Ring", InspectorIcon(name: "circle.circle")) {
                HStack(spacing: 8) {
                    NumberField(value: bind(\.distance), unit: "pt", factor: 1, range: -300...500, step: 1, prefix: "in", width: 70)
                        .environment(\.mixedValue, mixed("ring.distance"))
                    NumberField(value: bind(\.thickness), unit: "pt", factor: 1, range: 1...500, step: 1, prefix: "w", width: 70)
                        .environment(\.mixedValue, mixed("ring.thickness"))
                }
            }
        }.equatable()
        if spec.outline == .roundedSquare {
            Keyed(spec.minCorner ?? 0) {
                PropertyRow("Least Corner", InspectorIcon(name: "square.dashed")) {
                    NumberField(value: Binding(get: { spec.minCorner ?? 0 }, set: { v in store.editLayers(ids) { var r = $0.ring ?? RingSpec(); r.minCorner = v > 0 ? v : nil; $0.ring = r } }),
                                unit: "pt", factor: 1, range: 0...512, step: 1)
                        .environment(\.mixedValue, mixed("ring.minCorner"))
                        .help("Minimum corner radius")
                }
            }.equatable()
        }
    }
}

/// A blueprint grid's settings (BlueprintGrid.swift): which edge it follows, its lines, the corner cells' rim and how
/// the lines bend into it. The rest (the rim's change towards the diagonal, the bend's handles) stay at their defaults
/// here; `vitro export grid` sets them all.
struct BlueprintGridRows: View {
    let ids: [UUID]
    let spec: BlueprintGridSpec
    let store: Store
    var mixed = MixedValues()

    private func bind(_ key: WritableKeyPath<BlueprintGridSpec, Double>) -> Binding<Double> {
        Binding(get: { spec[keyPath: key] }, set: { v in store.editLayers(ids) { var g = $0.grid ?? BlueprintGridSpec(); g[keyPath: key] = v; $0.grid = g } })
    }

    var body: some View {
        Keyed(Double(RingSpec.Outline.allCases.firstIndex(of: spec.outline) ?? 0)) {
            PropertyRow("Edge", InspectorIcon(name: "app")) {
                Picker("", selection: Binding(get: { spec.outline }, set: { v in store.editLayers(ids) { var g = $0.grid ?? BlueprintGridSpec(); g.outline = v; $0.grid = g } })) {
                    ForEach(RingSpec.Outline.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().fixedSize()
                .mixedMenu(mixed("grid.outline"))
            }
            .vitro(.artwork)
        }.equatable()
        Keyed(spec.lineWidth) {
            PropertyRow("Lines", InspectorIcon(name: "grid")) {
                NumberField(value: bind(\.lineWidth), unit: "pt", factor: 1, range: 0.5...100, step: 0.1, prefix: "w", width: 70)
                    .environment(\.mixedValue, mixed("grid.lineWidth"))
            }
        }.equatable()
        Keyed([spec.rimInset, spec.rimWidth]) {
            PropertyRow("Rim", InspectorIcon(name: "app.dashed")) {
                HStack(spacing: 8) {
                    NumberField(value: bind(\.rimInset), unit: "pt", factor: 1, range: -50...200, step: 0.1, prefix: "in", width: 70)
                        .environment(\.mixedValue, mixed("grid.rimInset"))
                    NumberField(value: bind(\.rimWidth), unit: "pt", factor: 1, range: 0.5...100, step: 0.1, prefix: "w", width: 70)
                        .environment(\.mixedValue, mixed("grid.rimWidth"))
                }
            }
        }.equatable()
        Keyed([spec.bendStart, spec.bendReach]) {
            PropertyRow("Bend", InspectorIcon(name: "arrow.turn.up.left")) {
                HStack(spacing: 8) {
                    NumberField(value: bind(\.bendStart), unit: "pt", factor: 1, range: 1...200, step: 1, prefix: "from", width: 70)
                        .environment(\.mixedValue, mixed("grid.bendStart"))
                        .help("Bend start")
                    NumberField(value: bind(\.bendReach), unit: "pt", factor: 1, range: 1...240, step: 1, prefix: "to", width: 70)
                        .environment(\.mixedValue, mixed("grid.bendReach"))
                        .help("Bend depth")
                }
            }
        }.equatable()
    }
}

/// An edge highlight's link (EdgeHighlight.swift): how many layers it follows, and turning their groups' specular off
/// (so the edge is drawn once, by the highlight) or stopping following them.
struct HighlightRows: View {
    let ids: [UUID]      // several selected: each one's sources, each stops following
    let sources: Int?    // nil: they follow different numbers of layers ("Multiple")
    let store: Store

    var body: some View {
        Keyed(Double(sources ?? -1)) {
            PropertyRow("Follows", InspectorIcon(name: "sparkle")) {
                Menu(sources.map { $0 == 1 ? "1 layer" : "\($0) layers" } ?? "Multiple") {
                    Button("Turn Off Specular in Their Groups") { for id in ids { store.turnOffSourceSpecular(id) } }
                    Button("Stop Following") { for id in ids { store.unlinkHighlight(id) } }
                }
                .fixedSize()
            }
            .vitro(.artwork)
        }.equatable()
    }
}

/// The image menu's Copy Image (Icon Composer's): the artwork as an image, and its file.
enum ImageClipboard {
    static func copy(path: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        var items: [NSPasteboardWriting] = []
        if let image = NSImage(contentsOfFile: Rasterizer.drawableSVG(path)) { items.append(image) }
        items.append(URL(fileURLWithPath: path) as NSURL)
        pb.writeObjects(items)
    }
}

