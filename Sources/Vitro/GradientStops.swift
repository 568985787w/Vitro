import SwiftUI

// Gradients with more than two colours (2026-12-07). icon.json's "linear-gradient" takes exactly two (ictool: "Linear
// gradients require exactly 2 colors" for three), so a layer's gradient with more stops, or two not at the ends of its
// axis, is Vitro's own: drawn by Vitro into the layer's bitmap (not handed to the renderer as a fill) and written into
// the layer's artwork when the icon is saved (WrittenFills.swift), where Icon Composer and the system show it as is.
// The icon's background takes two colours only (it has no artwork to write them into).

/// One colour of a gradient and where it lies along the axis (0 the start, 1 the end).
struct GradientStop: Codable, Equatable, Hashable {
    var color: RGBA
    var location: Double
}

extension Fill {
    /// The gradient's stops, sorted: its own, or its two colours at the ends.
    var allStops: [GradientStop] {
        if let stops, stops.count >= 2, !isAutomaticGradient { return stops }
        let (a, b) = drawnColors ?? (color, color2)
        return [GradientStop(color: a, location: 0), GradientStop(color: b, location: 1)]
    }

    /// A gradient icon.json cannot hold: more than two stops, or two not at 0 and 1.
    var isMultiStop: Bool {
        guard kind == .gradient, !isAutomaticGradient, let stops, stops.count >= 2 else { return false }
        return stops.count > 2 || stops[0].location != 0 || stops[1].location != 1
    }

    /// A fill only Vitro draws: written into the layer's artwork on saving (WrittenFills.swift).
    var needsArtwork: Bool { kind == .image || isMultiStop }

    /// Sets the stops (sorted, locations kept in 0…1); `color` and `color2` follow the first and last. Two stops at the
    /// ends are Icon Composer's own gradient again.
    mutating func setStops(_ new: [GradientStop]) {
        var s = new.map { GradientStop(color: $0.color, location: min(max($0.location, 0), 1)) }
        s.sort { $0.location < $1.location }
        guard s.count >= 2 else { return }
        automaticColor = nil
        color = s[0].color
        color2 = s[s.count - 1].color
        stops = s.count == 2 && s[0].location == 0 && s[1].location == 1 ? nil : s
    }

    /// The colour at `t` along the gradient, mixed straight between its neighbours (for a new stop).
    func colorAt(_ t: Double) -> RGBA {
        let s = allStops
        guard let after = s.firstIndex(where: { $0.location >= t }) else { return s[s.count - 1].color }
        guard after > 0 else { return s[0].color }
        let a = s[after - 1], b = s[after]
        let k = b.location > a.location ? (t - a.location) / (b.location - a.location) : 0
        return RGBA(r: a.color.r + (b.color.r - a.color.r) * k, g: a.color.g + (b.color.g - a.color.g) * k,
                    b: a.color.b + (b.color.b - a.color.b) * k, a: a.color.a + (b.color.a - a.color.a) * k)
    }

    /// Colour components (r, g, b, a each) and locations for a CGGradient: each run between two stops eased as Icon
    /// Composer eases a layer's two colours (smoothstep), or straight; the end colours held from 0 and to 1.
    func gradientComponents(eased: Bool) -> (components: [CGFloat], locations: [CGFloat]) {
        var s = allStops
        if s[0].location > 0 { s.insert(GradientStop(color: s[0].color, location: 0), at: 0) }
        if s[s.count - 1].location < 1 { s.append(GradientStop(color: s[s.count - 1].color, location: 1)) }
        var components: [CGFloat] = [], locations: [CGFloat] = []
        let n = eased ? 33 : 2
        for i in 0..<(s.count - 1) {
            let a = s[i], b = s[i + 1]
            let c0 = [a.color.r, a.color.g, a.color.b, a.color.a], c1 = [b.color.r, b.color.g, b.color.b, b.color.a]
            for j in (i == 0 ? 0 : 1)..<n {
                let t = Double(j) / Double(n - 1), k = eased ? t * t * (3 - 2 * t) : t
                for c in 0..<4 { components.append(c0[c] + (c1[c] - c0[c]) * k) }
                locations.append(a.location + (b.location - a.location) * t)
            }
        }
        return (components, locations)
    }
}

/// A layer gradient's stops under its colours: the gradient as a bar with a handle per stop. Click the bar to add a
/// stop (in the colour there), drag a handle along it to move the stop; with more than two, the selected stop's
/// colour, location and a button to remove it show below.
struct GradientStopsBar: View {
    @Binding var fill: Fill
    var disabled = false
    @State private var selected = 0
    @State private var dragging: (index: Int, start: Double)?

    private let handle: CGFloat = 12

    var body: some View {
        let stops = fill.allStops
        VStack(alignment: .trailing, spacing: 8) {
            GeometryReader { geo in
                let w = max(1, geo.size.width - handle)
                ZStack(alignment: .topLeading) {
                    LinearGradient(stops: stops.map { Gradient.Stop(color: $0.color.color, location: $0.location) },
                                   startPoint: .leading, endPoint: .trailing)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator))
                        .frame(height: 14)
                        .padding(.horizontal, handle / 2)
                        .contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded { e in add(at: (e.location.x - handle / 2) / w) })
                    ForEach(stops.indices, id: \.self) { i in
                        Circle()
                            .fill(stops[i].color.color)
                            .overlay(Circle().stroke(.white, lineWidth: 2))
                            .overlay(Circle().stroke(i == selected ? Color.accentColor : Color.black.opacity(0.35), lineWidth: i == selected ? 2 : 0.5)
                                .padding(-1.5))
                            .frame(width: handle, height: handle)
                            .offset(x: stops[i].location * w, y: 15)
                            .gesture(DragGesture(minimumDistance: 0)
                                .onChanged { g in
                                    if dragging == nil { dragging = (i, stops[i].location); selected = i }
                                    guard let d = dragging else { return }
                                    move(d.index, to: d.start + g.translation.width / w)
                                }
                                .onEnded { _ in dragging = nil })
                    }
                }
            }
            .frame(height: 30)
            .disabled(disabled)
            if fill.isMultiStop, stops.indices.contains(selected) {
                HStack(spacing: 8) {
                    Button { remove(selected) } label: { Image(systemName: "minus") }
                        .buttonStyle(.borderless)
                        .disabled(disabled || stops.count <= 2)
                        .help("Remove color")
                    NumberField(value: Binding(get: { fill.allStops[min(selected, fill.allStops.count - 1)].location },
                                               set: { move(selected, to: $0) }),
                                range: 0...1, symbol: "arrow.left.and.right")
                    IconColorWell(color: Binding(get: { fill.allStops[min(selected, fill.allStops.count - 1)].color },
                                                 set: { c in edit { f in var s = f.allStops; s[min(selected, s.count - 1)].color = c; f.setStops(s) } }),
                                  disabled: disabled)
                    NumberField(value: Binding(get: { fill.allStops[min(selected, fill.allStops.count - 1)].color.a },
                                               set: { a in edit { f in var s = f.allStops; s[min(selected, s.count - 1)].color.a = a; f.setStops(s) } }),
                                symbol: "square.on.square.intersection.dashed")
                }
                .frame(height: 22)
            }
        }
        .help("Click to add a color")
    }

    private func edit(_ change: (inout Fill) -> Void) {
        var f = fill
        change(&f)
        fill = f
    }

    private func add(at t: Double) {
        let t = min(max(t, 0), 1)
        edit { f in
            var s = f.allStops
            s.append(GradientStop(color: f.colorAt(t), location: t))
            f.setStops(s)
            selected = f.allStops.firstIndex { $0.location == t } ?? 0
        }
    }

    /// Moves stop `i` to `t`, keeping it selected as it passes others.
    private func move(_ i: Int, to t: Double) {
        let t = min(max(t, 0), 1)
        edit { f in
            var s = f.allStops
            guard s.indices.contains(i) else { return }
            let moved = s[i]
            s[i].location = t
            f.setStops(s)
            let now = f.allStops
            selected = now.firstIndex { $0.location == t && $0.color == moved.color } ?? selected
            if dragging != nil { dragging?.index = selected }
        }
    }

    private func remove(_ i: Int) {
        edit { f in
            var s = f.allStops
            guard s.count > 2, s.indices.contains(i) else { return }
            s.remove(at: i)
            f.setStops(s)
        }
        selected = max(0, min(selected, fill.allStops.count - 1))
    }
}
