import AppKit
import SwiftUI

/// The group inspector's renderer choice (a scene's groups only): Icon Glass or System Glass.
struct RendererRow: View {
    let g: GroupModel
    let ids: [UUID]
    let store: Store
    var body: some View {
        PropertyRow("Renderer", InspectorIcon(name: "cube.transparent")) {
            Picker("", selection: Binding(get: { g.renderer ?? .icon }, set: { r in
                store.editGroups(ids) { $0.renderer = r == .icon ? nil : r; if r == .system, $0.systemGlass == nil { $0.systemGlass = SystemGlassSettings() } }
            })) {
                ForEach(GroupRenderer.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden().fixedSize()
        }
    }
}

/// An Icon Glass group's own design generation (a scene's groups only, `GroupModel.generation`): Scene follows the
/// Render pane's. Groups of another generation than the ones below render as a part of their own over them.
struct GenerationRow: View {
    /// The row's icon shows the generation in effect: 27, 26, or effects off.
    static func symbol(_ generation: Int) -> String { generation == 0 ? "circle.slash" : "\(generation).circle" }

    let g: GroupModel
    let ids: [UUID]
    let store: Store
    var body: some View {
        PropertyRow("Design Generation", InspectorIcon(name: GenerationRow.symbol(g.generation ?? store.document.generation))) {
            Picker("", selection: Binding(get: { g.generation ?? -1 }, set: { v in
                store.editGroups(ids) { $0.generation = v < 0 ? nil : v }
            })) {
                Text("Scene").tag(-1)
                Divider()
                Text("27").tag(27)
                Text("26").tag(26)
                Text("Off").tag(0)
            }
            .labelsHidden().fixedSize()
        }
    }
}

/// A System Glass group's settings: the preset, its tint and light, the basic controls (`GlassAdjust`, a few values
/// moved together, relative to the preset), then Advanced: every value the system's glass has, by effect.
struct SystemGlassSections: View {
    let g: GroupModel
    let ids: [UUID]
    let store: Store
    @ObservedObject private var presets = SystemGlassPresets.shared
    @ObservedObject private var mine = CustomGlassPresets.shared
    @State private var lightResets = 0   // the Light dial's double-clicks (CircularSlider puts its knob back on each)
    @State private var simChanges = 0     // an iOS helper started or failed (its note changes)

    var body: some View {
        let s = g.glassSettings
        let ios = SimGlassID.isIOS(s.preset)
        let preset = presets.preset(s.preset)
        let dark = s.isDark(scene: store.document)
        let base = presets.values(SystemGlassSettings(preset: s.preset, tint: s.tint, diffusion: s.diffusion), dark: dark)   // the preset's (tint's, diffusion's)
        InspectorSection(title: "Liquid Glass", scope: (.glass, store), scopeDisabled: true) {
            RendererRow(g: g, ids: ids, store: store)
            if presets.presets.isEmpty {
                HStack { ProgressView().controlSize(.small); Text("Reading the system’s glass…").foregroundStyle(.secondary) }
                    .onAppear { presets.load() }
            } else {
                PropertyRow("Preset", InspectorIcon(name: "square.stack")) {
                    HStack(spacing: 8) {
                        if s.isModified {
                            // (a word and a button would push the menu onto a line of its own)
                            Button { edit { $0.reset() } } label: { Image(systemName: "arrow.uturn.backward") }
                                .buttonStyle(.borderless).controlSize(.small)
                                .help("Revert to \(s.custom.map { "“\($0.name)”" } ?? "Preset")")
                        }
                        SystemGlassPresetMenu(settings: s, ids: ids, store: store, choose: choose, manage: manage).fixedSize()
                    }
                }
                .help(preset.flatMap { p in p.aliases.isEmpty || s.custom != nil ? nil : "Same values: " + Self.names(p.aliases) } ?? "")
                if let c = s.custom {
                    Text("Based on \(preset?.name ?? Self.name(c.preset))" + (c.tintAndLight ? ", with its tint, light, appearance and scale" : "")
                         + (mine.preset(c.id) == nil ? ". Not in My Presets on this Mac: Save as Preset keeps it." : ""))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if ios {
                    // Drawn by the simulator: its kind, light or dark and tint are all it takes. What draws it is in
                    // the canvas's performance overlay; here only a problem (starting, not installed, failed).
                    let _ = simChanges   // (read again when a helper starts or fails)
                    Group {
                        if let status = SimGlass.status(s) {
                            Text(status).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: SimGlassClient.changed)) { _ in simChanges += 1 }
                }
                if let preset, !preset.extras.isEmpty {
                    Text("Not yet rebuilt: \(preset.extras.joined(separator: ", ")) layers")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                PropertyRow("Tint", InspectorIcon(name: "paintpalette")) {
                    HStack(spacing: 8) {
                        if let t = s.tint {
                            ColorPicker("", selection: Binding(get: {
                                Color(cgColor: CGColor(colorSpace: SystemGlass.space, components: GlassValue.rgba(t).map { CGFloat($0) })!)
                            }, set: { c in
                                let cg = NSColor(c).cgColor.converted(to: SystemGlass.space, intent: .defaultIntent, options: nil)
                                if let comps = cg?.components { edit { $0.tint = comps.map(Double.init) } }
                            }), supportsOpacity: true).labelsHidden()
                        }
                        RowSwitch(isOn: Binding(get: { s.tint != nil }, set: { on in edit { $0.tint = on ? [0, 0.533, 1, 1] : nil } }))
                    }
                }
                diffusionRow(s, ios: ios, preset: preset)
                // The group's own light, or the scene's (the toolbar's light dial; Auto is the system's, from the top).
                if !ios { PropertyRow("Light", InspectorIcon(name: "sun.max")) {
                    HStack(spacing: 8) {
                        if let a = s.light {
                            Text(verbatim: "\(LightDial.degrees(a))°").monospacedDigit()
                            CircularSlider(bearing: a, autoBearing: 0, resets: lightResets, changed: { b, _ in
                                edit { $0.light = SceneDocument.lightAngle(bearing: b) }
                            }, reset: {
                                lightResets += 1
                                edit { $0.light = 0 }
                            })
                            .frame(width: CircularSlider.side, height: CircularSlider.side)
                        } else {
                            Text("Scene").foregroundStyle(.secondary)
                        }
                        RowSwitch(isOn: Binding(get: { s.light != nil }, set: { on in
                            let scene = store.document.lightAngle
                            edit { $0.light = on ? scene : nil }
                        }))
                    }
                }
                .help("Double-click the dial to reset") }
                // The system glass's light or dark values: the document's appearance (Auto), or always one of them.
                PropertyRow("Appearance", InspectorIcon(name: "circle.lefthalf.filled")) {
                    Picker("", selection: Binding(get: { s.appearance?.rawValue ?? "auto" }, set: { v in
                        edit { $0.appearance = GlassAppearance(rawValue: v) }
                    })) {
                        Text("Auto").tag("auto")
                        Text("Light").tag(GlassAppearance.light.rawValue)
                        Text("Dark").tag(GlassAppearance.dark.rawValue)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                // The glass's lengths as a share of the system's (×1: the system's glass at the scene's size).
                let match = SystemGlassSettings.matchIconScale(preset: s.preset)
                PropertyRow("Scale", InspectorIcon(name: "arrow.down.left.and.arrow.up.right")) {
                    HStack(spacing: 8) {
                        OptionsMenu(help: "Scale Options") {
                            Button("Match Icon Renderer") { edit { $0.scale = match } }
                                .disabled(abs(s.glassScale - match) < 1e-4)
                                .help("Scale ×\(Self.format(match))")
                            Button("Reset to ×1") { edit { $0.scale = nil } }
                                .disabled(s.scale == nil)
                        }
                        NumberField(value: Binding(get: { s.glassScale }, set: { v in
                            let x = min(max(v, 0.25), 16)
                            edit { $0.scale = abs(x - 1) < 1e-4 ? nil : x }
                        }), unit: "×", factor: 1, range: 0.25...16, step: 0.1, digits: 2)
                    }
                }
                if !ios { basicRows(s, base: base) }
            }
        }
        if !presets.presets.isEmpty, !ios {
            SystemGlassAdvanced(settings: s, values: presets.values(s, dark: dark), adjusted: presets.values({ var a = s; a.overrides = [:]; return a }(), dark: dark),
                                base: base, params: presets.params, edit: edit)
        }
    }

    // MARK: Liquid Glass slider

    /// System Settings' Liquid Glass slider for this glass (`GlassDiffusion`): from clear to tinted, an icon at each end,
    /// a tick in the middle (the system's default, 0.5) that the knob snaps to, and the amount typed, 0 to 1. Not set,
    /// the glass follows this Mac's setting (shown); once set, the arrow goes back to it. AppKit's glasses and iOS 26's
    /// have no such setting.
    @ViewBuilder private func diffusionRow(_ s: SystemGlassSettings, ios: Bool, preset: SystemGlassPreset?) -> some View {
        let system = GlassDiffusion.system
        let available = ios ? (SimGlassID.parse(s.preset).flatMap { Int($0.version.split(separator: ".").first ?? "") } ?? 0) >= 27
                            : preset?.ends != nil
        // The slider's amount snaps to the middle and to hundredths; the field's is as typed.
        let amount = Binding(get: { s.diffusion ?? system }, set: { (v: Double) in
            let x = min(max(v, 0), 1)
            edit { $0.diffusion = abs(x - 0.5) < 0.04 ? 0.5 : (x * 100).rounded() / 100 }
        })
        // (A field leaving focus sets the value it shows: the Mac's, when not set, which would stop following it.)
        let typed = Binding(get: { s.diffusion ?? system }, set: { (v: Double) in
            guard abs(v - (s.diffusion ?? system)) > 1e-9 else { return }
            edit { $0.diffusion = min(max(v, 0), 1) }
        })
        // As System Settings' slider: the width of the inspector under the name, the amount typed on the name's line.
        VStack(spacing: 6) {
            PropertyRow("Diffusion", InspectorIcon(name: "square.on.square")) {
                HStack(spacing: 6) {
                    if s.diffusion != nil {
                        Button { edit { $0.diffusion = nil } } label: { Image(systemName: "arrow.uturn.backward") }
                            .buttonStyle(.borderless).controlSize(.small)
                            .accessibilityLabel("Use System Setting")
                            .help("Use system setting (\(Self.format(system)))")
                    }
                    NumberField(value: typed, unit: "", factor: 1, range: 0...1, step: 0.01, width: 52, digits: 2)
                }
            }
            Slider(value: amount, in: 0...1) {
                Text("Diffusion")
            } minimumValueLabel: {
                Image(systemName: "square.on.square").foregroundStyle(.secondary).help("Clear (0)").accessibilityLabel("Clear")
            } maximumValueLabel: {
                Image(systemName: "square.fill.on.square.fill").foregroundStyle(.secondary).help("Tinted (1)").accessibilityLabel("Tinted")
            } ticks: {
                SliderTick(0.5)
            }
            .labelsHidden()
            .controlSize(.small)
            .padding(.leading, 12)
        }
        .disabled(!available)
        .help(available ? "" : ios ? "Not available in iOS 26" : "Follows the system setting")
    }

    // MARK: Basic

    @ViewBuilder private func basicRows(_ s: SystemGlassSettings, base: [String: GlassValue]) -> some View {
        let blur = base["glass.inputBlurRadius"]?.number ?? 0
        PropertyRow("Blur", .blur) {
            HStack(spacing: 6) {
                resetButton(s, [.blur])
                NumberField(value: Binding(get: { max(blur + amount(s, .blur), 0) }, set: { setAdjust(.blur, $0 - blur) }),
                            unit: "pt", factor: 1, range: 0...40, step: 0.1)
            }
        }
        .help("Preset: \(Self.format(blur)) pt")
        let refracts = (base["glass.inputInnerRefractionAmount"]?.number ?? 0) != 0 || (base["glass.inputOuterRefractionAmount"]?.number ?? 0) != 0
        VStack(spacing: 6) {
            PropertyRow("Refraction", .refraction) {
                HStack(spacing: 6) {
                    resetButton(s, [.refraction, .refractionHeight])
                    if !refracts { Text("None in this preset").foregroundStyle(.secondary).font(.system(size: 11)) }
                }
            }
            RefractionPad(strength: amount(s, .refraction) / 2, height: amount(s, .refractionHeight) / 2, set: { strength, height in
                edit {
                    for (a, x) in [(GlassAdjust.refraction, strength * 2), (.refractionHeight, height * 2)] {
                        $0.adjust[a.rawValue] = abs(x - 1) < 0.005 ? nil : x
                    }
                }
            }, fieldFactor: 200, mark: CGPoint(x: 0.5, y: 0.5))
            .disabled(!refracts).opacity(refracts ? 1 : 0.45)
        }
        PropertyRow("Brightness", InspectorIcon(name: "sun.min")) {
            HStack(spacing: 6) {
                resetButton(s, [.brightness])
                NumberField(value: Binding(get: { amount(s, .brightness) }, set: { setAdjust(.brightness, $0) }),
                            range: GlassAdjust.brightness.range, step: 0.005)
            }
        }
        let saturation = base["glass.inputFaceColorMatrixSaturation"]?.number ?? 1
        PropertyRow("Saturation", InspectorIcon(name: "drop.halffull")) {
            HStack(spacing: 6) {
                resetButton(s, [.saturation])
                NumberField(value: Binding(get: { saturation * amount(s, .saturation) }, set: { setAdjust(.saturation, saturation > 0 ? $0 / saturation : 1) }),
                            range: 0...(saturation * 2), step: 0.01)
            }
        }
        .help("Preset: \(Int((saturation * 100).rounded()))%")
        factorRow(s, .highlight, "Highlight", InspectorIcon(name: "sparkles"), base: base)
        factorRow(s, .shadow, "Shadow", .shadow, base: base)
        factorRow(s, .dispersion, "Dispersion", InspectorIcon(name: "rainbow"), base: base)
    }

    /// A control that scales its values (0–200 % of the preset's); off when the preset has none of them.
    @ViewBuilder private func factorRow(_ s: SystemGlassSettings, _ a: GlassAdjust, _ title: String, _ icon: InspectorIcon,
                                        base: [String: GlassValue]) -> some View {
        let has = a.keys.contains { k in base[k].map { $0.number != 0 } ?? false }
        PropertyRow(title, icon) {
            HStack(spacing: 6) {
                resetButton(s, [a])
                if !has { Text("None in this preset").foregroundStyle(.secondary).font(.system(size: 11)) }
                NumberField(value: Binding(get: { amount(s, a) }, set: { setAdjust(a, $0) }), range: a.range, step: 0.01)
                    .disabled(!has)
            }
        }
        .opacity(has ? 1 : 0.6)
    }

    @ViewBuilder private func resetButton(_ s: SystemGlassSettings, _ adjusts: [GlassAdjust]) -> some View {
        if adjusts.contains(where: { s.adjust[$0.rawValue] != nil }) {
            Button { edit { for a in adjusts { $0.adjust[a.rawValue] = nil } } } label: { Image(systemName: "arrow.uturn.backward") }
                .buttonStyle(.borderless).controlSize(.small).help("Reset to Preset")
        }
    }

    private func amount(_ s: SystemGlassSettings, _ a: GlassAdjust) -> Double { s.adjust[a.rawValue] ?? a.neutral }

    private func setAdjust(_ a: GlassAdjust, _ x: Double) {
        let v = min(max(x, a.range.lowerBound), a.range.upperBound)
        edit { $0.adjust[a.rawValue] = abs(v - a.neutral) < 1e-4 ? nil : v }
    }

    static func format(_ x: Double) -> String { x.formatted(.number.precision(.fractionLength(0...2)).grouping(.never)) }

    /// The names, AppKit's numbers in runs: "AV Player, FaceTime, AppKit 2, 7–8".
    static func names(_ ids: [String]) -> String {
        let named = ids.filter { !$0.hasPrefix("appkit.") }.map(name)
        let numbers = ids.compactMap { $0.hasPrefix("appkit.") ? Int($0.dropFirst(7)) : nil }.sorted()
        var runs: [String] = []
        var i = 0
        while i < numbers.count {
            var j = i
            while j + 1 < numbers.count, numbers[j + 1] == numbers[j] + 1 { j += 1 }
            runs.append(j > i ? "\(numbers[i])–\(numbers[j])" : "\(numbers[i])")
            i = j + 1
        }
        return (named + (runs.isEmpty ? [] : ["AppKit " + runs.joined(separator: ", ")])).joined(separator: ", ")
    }

    /// "swiftui.controlCenter" → "Control Center", "appkit.6" → "AppKit 6".
    static func name(_ id: String) -> String {
        if id.hasPrefix("appkit.") { return "AppKit " + id.dropFirst(7) }
        if SimGlassID.isIOS(id) { return SimGlassID.name(id) }
        let n = String(id.drop { $0 != "." }.dropFirst())
        return SystemGlassPresets.shared.presets.first { $0.id == id }?.name
            ?? n.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).capitalized
    }

    /// Another preset: a system preset's drops Advanced's values and keeps the tint, the light and the basic controls
    /// (they are relative); a user's brings its own (`SystemGlassSettings.choosing`).
    private func choose(_ id: String) {
        let target = CustomGlassPreset.isCustom(id) ? id : presets.preset(id)?.id ?? id
        edit { $0 = $0.choosing(target) }
    }

    /// The preset menu's Save as Preset…, Update, Rename…, Delete for the user's presets.
    private func manage(_ action: SystemGlassPresetMenu.Manage) {
        let s = g.glassSettings
        switch action {
        case .save:
            let suggested = mine.freeName(s.custom?.name ?? "My " + (presets.preset(s.preset)?.name ?? (SimGlassID.isIOS(s.preset) ? SimGlassID.name(s.preset) : "Glass")))
            guard let (name, both) = Self.askName("Save as Preset", "Saved presets are available in every document.",
                                                  name: suggested, button: "Save", tintAndLight: s.custom?.tintAndLight ?? false) else { return }
            let p = CustomGlassPreset(name: mine.freeName(name), from: s, tintAndLight: both)
            mine.put(p)
            edit { p.apply(to: &$0) }
        case .update:
            guard let c = s.custom else { return }
            let p = CustomGlassPreset(name: c.name, from: s, tintAndLight: c.tintAndLight, id: c.id)
            mine.put(p)
            editUsing(c.id) { p.apply(to: &$0) }
        case .rename:
            guard let c = s.custom, let (name, _) = Self.askName("Rename “\(c.name)”", "", name: c.name, button: "Rename", tintAndLight: nil) else { return }
            var p = mine.preset(c.id) ?? c
            p.name = mine.freeName(name, except: c.id)
            mine.put(p)
            editUsing(c.id) { $0.custom?.name = p.name }
        case .delete:
            guard let c = s.custom else { return }
            let a = NSAlert()
            a.messageText = "Delete “\(c.name)”?"
            a.informativeText = "Groups that use it keep their current values."
            a.addButton(withTitle: "Delete")
            a.addButton(withTitle: "Cancel")
            a.buttons.first?.hasDestructiveAction = true
            guard a.runModal() == .alertFirstButtonReturn else { return }
            mine.delete(c.id)
            editUsing(c.id) { $0.custom = nil }
        }
    }

    /// Every group of the document with that user's preset (its copy follows a rename or an update).
    private func editUsing(_ id: String, _ change: @escaping (inout SystemGlassSettings) -> Void) {
        let using = store.document.groups.filter { $0.systemGlass?.custom?.id == id }.map(\.id)
        store.editGroups(Array(Set(using + ids))) { g in var s = g.glassSettings; change(&s); g.systemGlass = s }
    }

    /// A name, and with `tintAndLight` (its starting state) whether the tint and the light go too; nil when cancelled.
    static func askName(_ title: String, _ message: String, name: String, button: String, tintAndLight: Bool?) -> (String, Bool)? {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.addButton(withTitle: button)
        a.addButton(withTitle: "Cancel")
        let field = NSTextField(string: name)
        field.widthAnchor.constraint(equalToConstant: 260).isActive = true
        let stack = NSStackView(views: [field])
        stack.orientation = .vertical
        stack.alignment = .leading
        var check: NSButton?
        if let t = tintAndLight {
            let c = NSButton(checkboxWithTitle: "Include tint, light, appearance, and scale", target: nil, action: nil)
            c.state = t ? .on : .off
            stack.addArrangedSubview(c)
            check = c
        }
        stack.setFrameSize(stack.fittingSize)
        a.accessoryView = stack
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let n = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? nil : (n, check?.state == .on)
    }

    private func edit(_ change: @escaping (inout SystemGlassSettings) -> Void) {
        store.editGroups(ids) { g in var s = g.glassSettings; change(&s); g.systemGlass = s }
    }
}

/// Advanced: every value of the system's glass, by what it does, each with its unit and the preset's value marked on its
/// slider. A filter (the values that do something in this glass, the changed ones, all) and a search.
struct SystemGlassAdvanced: View {
    let settings: SystemGlassSettings
    let values: [String: GlassValue]     // what the glass shows
    let adjusted: [String: GlassValue]   // without Advanced's own values (what a value goes back to)
    let base: [String: GlassValue]       // the preset's (marked on the sliders)
    let params: [String: GlassParam]
    let edit: (@escaping (inout SystemGlassSettings) -> Void) -> Void
    @State private var open = Set((SelfTest.value("--glassopen") ?? "").split(separator: ",").map(String.init))
    @State private var query = ""
    @State private var filter = SelfTest.value("--glassfilter").flatMap { f in Filter.allCases.first { $0.rawValue.lowercased().hasPrefix(f) } } ?? .inUse

    enum Filter: String, CaseIterable { case inUse = "In Use", changed = "Changed", all = "All" }

    /// Groups by effect, from the reader's sections (`GlassParam.sections`).
    static let groups: [(name: String, sections: [String])] = [
        ("Refraction", ["Refraction", "Displacement"]),
        ("Blur and Frost", ["Blur", "Blur Fill"]),
        ("Face Color", ["Face", "Tint"]),
        ("Highlight", ["Highlight", "Highlight Layer"]),
        ("Shadow and Ring", ["Shadow", "Ring Shadow"]),
        ("Edge", ["Edge Bleed", "Foreground"]),
        ("Gradient", ["Gradient"]),
        ("Shape and Layers", ["Shape", "Other"]),
    ]

    var body: some View {
        let all = values.keys.map { params[$0] ?? GlassParam.of($0, values: values[$0].map { [$0.number] } ?? []) }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        InspectorSection(title: "Advanced") {
            // The search, then the filter, each the card's width.
            VStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
                    TextField("", text: $query, prompt: Text("Filter")).labelsHidden().textFieldStyle(.plain).font(.system(size: 12))
                        .multilineTextAlignment(.leading)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 6).frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.6)))
                Picker("", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { f in
                        Text(f == .changed && !settings.overrides.isEmpty ? "Changed \(settings.overrides.count)" : f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small)
            }
            ForEach(Self.groups, id: \.name) { group in
                let rows = all.filter { group.sections.contains($0.section) }
                let shown = rows.filter { p in
                    (q.isEmpty || Self.label(p).lowercased().contains(q) || p.key.lowercased().contains(q))
                        && (filter == .all || filter == .changed && settings.overrides[p.key] != nil || filter == .inUse && Self.inUse(p.key, values))
                }
                if !rows.isEmpty, !(shown.isEmpty && (!q.isEmpty || filter == .changed)) {
                    let changed = rows.filter { settings.overrides[$0.key] != nil }
                    let off = !rows.contains { p in Self.inUse(p.key, values) && !(Self.isGate(p.key) && values[p.key]?.number == 0) }
                    DisclosureGroup(isExpanded: Binding(get: { open.contains(group.name) || !q.isEmpty || filter == .changed },
                                                        set: { if $0 { open.insert(group.name) } else { open.remove(group.name) } })) {
                        ForEach(group.sections, id: \.self) { section in
                            let part = shown.filter { $0.section == section }.sorted { Self.order($0) < Self.order($1) }
                            if !part.isEmpty {
                                if section != group.name {   // (a group's own section needs no heading)
                                    Text(section).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).padding(.top, 2)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                ForEach(part) { p in
                                    GlassValueRow(param: p, label: Self.label(p), value: values[p.key]!, preset: base[p.key],
                                                  changed: settings.overrides[p.key] != nil, inUse: Self.inUse(p.key, values),
                                                  set: { v in set(p.key, v) }, reset: { edit { $0.overrides[p.key] = nil } })
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(group.name).fontWeight(.medium).foregroundStyle(off ? .secondary : .primary)
                            Spacer()
                            if !changed.isEmpty {
                                Text("\(changed.count) changed").font(.system(size: 11)).foregroundStyle(.secondary)
                                Button { edit { for p in changed { $0.overrides[p.key] = nil } } } label: { Image(systemName: "arrow.uturn.backward") }
                                    .buttonStyle(.borderless).controlSize(.small).help("Reset \(group.name)")
                            } else if off {
                                Text("Off in this preset").font(.system(size: 11)).foregroundStyle(.tertiary)
                            } else {
                                Text("\(shown.count)").font(.system(size: 11)).foregroundStyle(.tertiary).monospacedDigit()
                            }
                        }
                    }
                }
            }
        }
    }

    /// An Advanced value set: kept when it differs from what the glass would have without it.
    private func set(_ key: String, _ v: GlassValue) {
        edit { s in if v == adjusted[key] { s.overrides[key] = nil } else { s.overrides[key] = v } }
    }

    /// The values that turn a part of the glass on (its opacity or amount), by the keys they gate.
    static func gates(_ key: String) -> [String]? {
        let table: [(prefix: String, gates: [String])] = [
            ("glass.inputRingShadow", ["glass.inputRingShadowOpacity"]),
            ("glass.inputShadow", ["glass.inputShadowOpacity"]),
            ("glass.inputBleed", ["glass.inputBleedOpacity"]),
            ("glass.inputBlurFill", ["glass.inputBlurFillDarkenOpacity", "glass.inputBlurFillLightenOpacity", "glass.inputBlurFillNormalOpacity"]),
            ("glass.inputInnerRefraction", ["glass.inputInnerRefractionAmount"]),
            ("glass.inputOuterRefraction", ["glass.inputOuterRefractionAmount"]),
            ("glass.inputKeyFillHighlight", ["glass.inputKeyFillHighlightAmount"]),
            ("highlight.", ["highlight.opacity"]),
            ("foreground.inputAberration", ["foreground.inputAberrationAmount"]),
            ("foreground.inputEdge", ["foreground.inputEdgeOpacityStart", "foreground.inputEdgeOpacityEnd"]),
        ]
        return table.first { key.hasPrefix($0.prefix) }?.gates
    }

    static func isGate(_ key: String) -> Bool { gates(key)?.contains(key) ?? false }

    /// Whether the value does something in this glass: its part is on (a gate is always shown, to turn it on).
    static func inUse(_ key: String, _ values: [String: GlassValue]) -> Bool {
        guard let gates = gates(key), !gates.contains(key) else { return true }
        let present = gates.compactMap { values[$0] }
        return present.isEmpty || present.contains { $0.number != 0 }
    }

    /// The reader's label, shorter in its group: "Color Matrix White" → "White", "Inner Refraction Amount" → "Inner Amount".
    static func label(_ p: GlassParam) -> String {
        var l = p.label.replacingOccurrences(of: "Matrix Color Matrix", with: "Color Matrix").replacingOccurrences(of: "Color Matrix ", with: "")
        if p.section == "Refraction" { l = l.replacingOccurrences(of: "Refraction ", with: "") }
        if l == "Max Luma" { l = "Max Luma (HDR)" } else if l == "Max Luma SDR" { l = "Max Luma" }
        if l.isEmpty { l = p.label }
        return l.prefix(1).uppercased() + l.dropFirst()   // (the highlight layer's properties start lower case)
    }

    /// Gates first, then by label.
    static func order(_ p: GlassParam) -> String { (isGate(p.key) ? "0" : "1") + label(p) }
}

/// One Advanced value: a dot when changed, its label (the key in its help; ⌥-click copies it), its field with its unit,
/// a reset on hover, and under a number a slider with the preset's value marked.
struct GlassValueRow: View {
    let param: GlassParam
    let label: String
    let value: GlassValue
    let preset: GlassValue?
    let changed: Bool
    let inUse: Bool
    let set: (GlassValue) -> Void
    let reset: () -> Void
    @State private var hover = false

    /// How a value is shown: lengths in points, opacities in percent, angles in degrees, the rest plain.
    var unit: (name: String, factor: Double, digits: Int) {
        let k = param.key.lowercased(), bare = (param.key.split(separator: ".").last.map(String.init) ?? "").lowercased()
        if param.isLength { return ("pt", 1, 1) }
        if bare.contains("opacity") || bare.contains("blend") || bare.contains("alpha") { return ("%", 100, 0) }
        if (bare.contains("angle") || bare.contains("spread")) && !bare.contains("scale") && !k.hasPrefix("highlight.filter") { return ("°", 180 / .pi, 0) }
        return ("", 1, 2)
    }

    var body: some View {
        let u = unit
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Circle().fill(changed ? Color.accentColor : .clear).frame(width: 6, height: 6)
                Text(label).font(.system(size: 11)).lineLimit(1)
                    .foregroundStyle(inUse ? .primary : .secondary)
                    .help(param.key + (param.isLength ? " (a length: scales with the zoom)" : "") + (inUse ? "" : " — off in this glass") + ". ⌥-click to copy the key.")
                    .onTapGesture {
                        guard NSEvent.modifierFlags.contains(.option) else { return }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(param.key, forType: .string)
                    }
                Spacer(minLength: 4)
                if changed {
                    Button(action: reset) { Image(systemName: "arrow.uturn.backward") }
                        .buttonStyle(.borderless).controlSize(.small).help("Reset to Preset")
                        .opacity(hover ? 1 : 0)
                }
                switch value.kind {
                case .number:
                    NumberField(value: Binding(get: { value.number }, set: { set(.number($0)) }), unit: u.name, factor: u.factor,
                                range: Self.wide(param.range), step: (param.range.upperBound - param.range.lowerBound) / 300,
                                width: 76, digits: u.digits)
                case .color:
                    ColorPicker("", selection: Binding(get: {
                        Color(cgColor: CGColor(colorSpace: SystemGlass.space, components: GlassValue.rgba(value.v).map { CGFloat($0) })!)
                    }, set: { c in
                        let cg = NSColor(c).cgColor.converted(to: SystemGlass.space, intent: .defaultIntent, options: nil)
                        if let comps = cg?.components { set(GlassValue(kind: .color, v: comps.map(Double.init))) }
                    }), supportsOpacity: true).labelsHidden()
                case .size:
                    ForEach(0..<2, id: \.self) { i in
                        NumberField(value: Binding(get: { value.v[i] }, set: { var n = value; n.v[i] = $0; set(n) }),
                                    unit: "pt", factor: 1, range: -200...200, step: 0.2, prefix: i == 0 ? "x" : "y", width: 62)
                    }
                case .matrix:
                    Text("4×5 matrix").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            if value.kind == .number {
                PresetSlider(value: value.number, preset: preset?.number, range: param.range) { set(.number($0)) }
                    .padding(.leading, 12)
            }
        }
        .padding(.vertical, 1)
        .onHover { hover = $0 }
    }

    /// A field takes values past its slider's range.
    static func wide(_ r: ClosedRange<Double>) -> ClosedRange<Double> {
        let w = max(r.upperBound - r.lowerBound, 1)
        return (r.lowerBound < 0 ? r.lowerBound - w : 0)...(r.upperBound + w)
    }
}

/// A small slider with a tick at the preset's value, which the knob snaps to.
struct PresetSlider: View {
    let value: Double
    let preset: Double?
    let range: ClosedRange<Double>
    let set: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let lo = range.lowerBound, hi = range.upperBound, w = geo.size.width - 12
            let x = { (v: Double) in 6 + w * CGFloat((min(max(v, lo), hi) - lo) / max(hi - lo, 1e-9)) }
            ZStack(alignment: .topLeading) {
                Capsule().fill(.quaternary).frame(width: w, height: 3).offset(x: 6, y: 5.5)
                if let preset {
                    Rectangle().fill(.secondary).frame(width: 1.5, height: 9).position(x: x(preset), y: 7)
                }
                Circle().fill(Color(white: 0.96)).overlay(Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.25), radius: 0.8, y: 0.5)
                    .frame(width: 11, height: 11).position(x: x(value), y: 7)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                var v = lo + (hi - lo) * Double(min(max((g.location.x - 6) / w, 0), 1))
                if let preset, abs(x(v) - x(preset)) < 3 { v = preset }   // snap to the preset's
                set(v)
            })
        }
        .frame(height: 14)
    }
}

/// The preset menu: the glass with refraction, rim and highlights first, then the mostly frosted, the rest (invisible
/// on their own, or new in a later system) under More. Moving the pointer over an item shows it on the canvas
/// (`Store.systemGlassPreview`, as the Blend Mode menu previews a blend mode); choosing it sets it.
struct SystemGlassPresetMenu: NSViewRepresentable {
    let settings: SystemGlassSettings
    let ids: [UUID]
    let store: Store
    let choose: (String) -> Void
    let manage: (Manage) -> Void

    /// The user's presets' commands (under the presets).
    enum Manage: Int { case save = 1, update, rename, delete }

    /// Groups by preset id (SystemGlassPresets): checked on screen in an active window.
    static let glassy = ["swiftui.clear", "swiftui.controlCenter", "swiftui.dock", "swiftui.widgets", "swiftui.appIcons",
                         "swiftui.camera", "swiftui.monogram", "swiftui.control", "swiftui.loupe", "swiftui.slider"]
    static let frosted = ["swiftui.regular", "appkit.6", "swiftui.keyboard", "swiftui.menu", "swiftui.notificationCenter",
                          "swiftui.cartouchePopover", "swiftui.siri", "swiftui.siriSnippet", "appkit.18", "appkit.19"]

    final class Coordinator: NSObject, NSMenuDelegate {
        var parent: SystemGlassPresetMenu
        init(_ p: SystemGlassPresetMenu) { parent = p }
        // The chosen preset goes into the document before the preview goes: the other way round, the canvas drew the
        // old preset for a frame.
        @MainActor @objc func pick(_ item: NSMenuItem) {
            if let id = item.representedObject as? String { parent.choose(id) }
            parent.store.systemGlassPreview = nil
        }
        /// Save as Preset… and the rest: once the menu has gone (they may ask, in an alert).
        @MainActor @objc func manage(_ item: NSMenuItem) {
            guard let action = Manage(rawValue: item.tag) else { return }
            let manage = parent.manage
            DispatchQueue.main.async { MainActor.assumeIsolated { manage(action) } }
        }
        /// Clears asked for and not yet done: a later highlight or the menu's closing cancels them.
        private var clears = 0

        func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
            MainActor.assumeIsolated {
                clears += 1
                let store = parent.store
                if let id = item?.representedObject as? String { store.systemGlassPreview = (parent.ids, id); return }
                // Off the presets (a separator, More, outside) — or the end of the chosen item's blink: AppKit
                // unhighlights it some 25 ms before it closes the menu and sends the action (measured: Return, blink
                // 330 ms, highlight nil, 27 ms, menuDidClose, 1 ms, action). Cleared at once, the canvas showed the
                // document's old preset for those frames; a moment later, the close has cancelled it.
                let n = clears
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    MainActor.assumeIsolated { if self?.clears == n { store.systemGlassPreview = nil } }
                }
            }
        }
        /// An iOS runtime's submenu: its helper starts (seconds, the first time), so a preset previews soon.
        func menuWillOpen(_ menu: NSMenu) {
            MainActor.assumeIsolated {
                if let (version, _) = SimGlassID.parse(menu.title + "x"), let c = SimGlass.client(version), c.state == .idle { c.start() }
            }
        }
        func menuDidClose(_ menu: NSMenu) {
            // The chosen item's action comes after this, in the same turn: the preview goes a turn later, once `pick`
            // has set the preset (or at once in effect when nothing was chosen).
            MainActor.assumeIsolated {
                guard menu.supermenu == nil else { return }
                clears += 1
                let store = parent.store
                DispatchQueue.main.async { store.systemGlassPreview = nil }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let b = NSPopUpButton(frame: .zero, pullsDown: true)
        b.controlSize = .regular
        build(b, context.coordinator)
        return b
    }

    func updateNSView(_ b: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        build(b, context.coordinator)
    }

    private func build(_ b: NSPopUpButton, _ c: Coordinator) {
        let presets = SystemGlassPresets.shared
        let all = presets.presets
        let shown = presets.preset(settings.preset) ?? presets.preset(SystemGlassPresets.regularID)
        let custom = settings.custom
        let menu = NSMenu()
        menu.delegate = c
        menu.autoenablesItems = false   // (Update is off while nothing has changed)
        let ios = SimGlassID.isIOS(settings.preset) && custom == nil ? settings.preset : nil
        let title = NSMenuItem(title: custom?.name ?? ios.map(SimGlassID.name) ?? shown?.name ?? "Regular", action: nil, keyEquivalent: "")   // (a pull-down's title)
        menu.addItem(title)
        // The user's presets first (and this group's, when this Mac does not have it).
        let library = CustomGlassPresets.shared
        let mine = library.all + (custom.map { c in library.preset(c.id) == nil ? [c] : [] } ?? [])
        if !mine.isEmpty {
            menu.addItem(.sectionHeader(title: "My Presets"))
            for p in mine {
                let i = NSMenuItem(title: p.name, action: #selector(Coordinator.pick(_:)), keyEquivalent: "")
                i.target = c
                i.representedObject = p.id
                i.state = p.id == custom?.id ? .on : .off
                i.toolTip = "Based on \(presets.preset(p.preset)?.name ?? SystemGlassSections.name(p.preset))" + (p.tintAndLight ? ", with its tint, light, appearance and scale" : "")
                    + (library.preset(p.id) == nil ? ". From this document: not in My Presets on this Mac." : "")
                menu.addItem(i)
            }
            menu.addItem(.separator())
        }
        func item(_ p: SystemGlassPreset) -> NSMenuItem {
            let i = NSMenuItem(title: p.name, action: #selector(Coordinator.pick(_:)), keyEquivalent: "")
            i.target = c
            i.representedObject = p.id
            i.state = custom == nil && ios == nil && p.id == shown?.id ? .on : .off
            if !p.extras.isEmpty { i.toolTip = "Not yet rebuilt: \(p.extras.joined(separator: ", ")) layers" }
            return i
        }
        let glassy = Self.glassy.compactMap { id in all.first { $0.id == id } }
        let frosted = Self.frosted.compactMap { id in all.first { $0.id == id } }
        let rest = all.filter { p in !Self.glassy.contains(p.id) && !Self.frosted.contains(p.id) }
        menu.addItem(.sectionHeader(title: "Glass"))
        glassy.forEach { menu.addItem(item($0)) }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Frosted"))
        frosted.forEach { menu.addItem(item($0)) }
        if !rest.isEmpty {
            menu.addItem(.separator())
            let more = NSMenuItem(title: "More", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            sub.delegate = c
            rest.forEach { sub.addItem(item($0)) }
            more.submenu = sub
            if custom == nil, ios == nil, rest.contains(where: { $0.id == shown?.id }) { more.state = .mixed }
            menu.addItem(more)
        }
        // The iOS simulators' own glass (SimGlass.swift): a submenu per installed runtime.
        if SimGlass.isAvailable {
            menu.addItem(.separator())
            let top = NSMenuItem(title: "iOS Simulator", action: nil, keyEquivalent: "")
            let runtimes = NSMenu()
            runtimes.delegate = c
            for r in SimGlassRuntime.installed {
                let item = NSMenuItem(title: "iOS \(r.version)", action: nil, keyEquivalent: "")
                let sub = NSMenu(title: SimGlassID.make(version: r.version, kind: ""))   // (its helper starts as it opens)
                sub.delegate = c
                for kind in r.kinds {
                    let id = SimGlassID.make(version: r.version, kind: kind)
                    let i = NSMenuItem(title: SimGlassID.kindName(kind), action: #selector(Coordinator.pick(_:)), keyEquivalent: "")
                    i.target = c
                    i.representedObject = id
                    i.state = ios == id ? .on : .off
                    sub.addItem(i)
                }
                if ios.flatMap(SimGlassID.parse)?.version == r.version { item.state = .mixed }
                item.submenu = sub
                runtimes.addItem(item)
            }
            if ios != nil { top.state = .mixed }
            top.submenu = runtimes
            menu.addItem(top)
        }
        menu.addItem(.separator())
        func command(_ title: String, _ m: Manage, enabled: Bool = true) {
            let i = NSMenuItem(title: title, action: #selector(Coordinator.manage(_:)), keyEquivalent: "")
            i.target = c
            i.tag = m.rawValue
            i.isEnabled = enabled
            menu.addItem(i)
        }
        command("Save as Preset…", .save)
        if let custom, library.preset(custom.id) != nil {
            command("Update “\(custom.name)”", .update, enabled: settings.isModified)
            command("Rename “\(custom.name)”…", .rename)
            command("Delete “\(custom.name)”…", .delete)
        }
        b.menu = menu
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? { nsView.intrinsicContentSize }
}
