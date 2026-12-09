//
//  CoverFlow.swift
//  Based on CoverFlow.swift in iPCoverflow by Kavsoft (05/05/26), from the Cover Flow tutorial:
//  https://www.youtube.com/watch?v=XCWYi34cmlY
//
//  Its layout is kept: covers turned about the vertical axis as they leave the centre (about their outer edge),
//  sliding over each other (the offset factor), the centre one in front, in a horizontal scroll view centred on the
//  active cover. Changed for Vitro on macOS:
//  - its numbers settled by eye (`CoverFlowConfig`: 45.3°, offset factor 1.5, the turning edge raised 5 pt), with two
//    of Vitro's: a little room either side of the centre cover and the side covers' scale;
//  - built from data in a LazyHStack, so only the covers near the view exist; the scroll view reaches as far past the
//    view as the side stacks need, so covers are made out of sight, not where they show;
//  - nearer the centre in front, on both sides (with Vitro's CoverCard, reflection and all);
//  - the reflection is part of each card (Vitro's CoverCard), not the original's Metal layer shader, which a SwiftPM
//    build does not compile into a library;
//  - the scroll position is Vitro's: the cover nearest the centre is the active one while it scrolls; a scroller can
//    set the position continuously (`scrub`, 0…1); when scrolling stops the nearest cover comes to the centre;
//  - the Mac's input: ← and → move one cover, a click on a cover brings it to the centre, a double-click or Return
//    opens it; a trackpad swipe scrolls as any horizontal scroll view.
//

import SwiftUI

struct CoverFlowConfig {
    var cardWidth: CGFloat
    // Settled by eye in Vitro's browser (2026-11-24); iPCoverflow's were 58°, 1.4, 1, 0.
    var rotation: CGFloat = 45.3       // degrees, the side covers (turned about their outer edge)
    var offsetFactor: CGFloat = 1.5    // each cover slides 1/factor of a cover over the next (larger: further apart)
    var perspective: CGFloat = 1
    var elevation: CGFloat = 5.14      // the side covers' turning edge raised towards the viewer, in points
    var gap: CGFloat = 0.0456          // more room either side of the centre cover, in covers
    var sideScale: CGFloat = 0.997     // the side covers' size

    /// Where a cover `p` places from the centre shows, in covers from the centre (no turning).
    func shown(_ p: CGFloat) -> CGFloat {
        let a = abs(p)
        let along = a * (1 - 1 / offsetFactor) + min(a, 1) * gap
        return p < 0 ? -along : along
    }
}

enum CoverFlowDebug { nonisolated(unsafe) static var on = CommandLine.arguments.contains("--flowdebug") }

/// Cover Flow's moment-to-moment state, changing on every frame while it moves: kept in an object of its own, read only by
/// what shows it (the covers' order, the scroller, the title), so the views around Cover Flow (the list under it, the
/// inspector, the window's split views) are not laid out again on every frame. Measured: with these in the views' state,
/// a smooth scroll ran at about 35 fps on a 60 Hz display, the main thread busy laying out the whole window.
@Observable final class CoverFlowTracker {
    var progress = 0.0      // where it is, 0 (first cover) … 1 (last)
    var centre = 0          // the cover nearest the centre, by index
    var scrub: Double?      // set while a scroller is dragged: scroll there, at once
    @ObservationIgnored var offset = 0.0   // covers scrolled, in points (0: the first in the centre)
}

struct CoverFlow<Item: Identifiable, Card: View>: View where Item.ID: Hashable {
    var config: CoverFlowConfig
    let items: [Item]
    /// The chosen cover. While the covers move it is set only when they stop (and at once by a click or the arrow keys):
    /// set for every cover passing the centre, the list and the inspector followed some 20 times a second.
    @Binding var active: Item.ID?
    let tracker: CoverFlowTracker
    /// Where the centre cover goes, in global coordinates (window points): the middle of the area between the window's
    /// sidebars when the covers reach under them. nil: the middle of the view.
    var centre: CGFloat? = nil
    let open: (Item) -> Void
    @ViewBuilder var card: (Item) -> Card
    @FocusState private var focused: Bool
    @State private var position = ScrollPosition(idType: Item.ID.self)
    @State private var settingActive = false  // `active` is being set from the scroll position (no scroll back)
    @State private var phase = ScrollPhase.idle
    @State private var resizing = false       // the width changed: the chosen cover is being put back in the centre
    @State private var going = false          // an animated scroll of Cover Flow's own to the chosen cover is under way

    private struct Placement: Equatable { var x: Double; var width: Double }

    /// How far the scroll view reaches past the view on each side, so the covers at the edges are made out of sight: the
    /// side stacks are compressed, so a cover shows far nearer the centre than its place in the scroll view.
    private func scrollWidth(_ view: CGFloat) -> CGFloat {
        let half = view / 2 / config.cardWidth   // in covers
        let step = max(1 - 1 / config.offsetFactor, 0.02)
        // A whole number of covers either side of the centre one: with a part of a cover in the padding, the scroll
        // position flipped between two places (a part of a cover either side of the centre one) on every layout, until
        // AppKit gave up on the window (offset factor 2.5 in a 670 pt stage: 5.17 covers).
        let lastShown = min((1 + max(0, half - config.gap) / step + 1).rounded(.up), 80)
        return max(view, (2 * lastShown + 1) * config.cardWidth)
    }

    var body: some View {
        GeometryReader { geo in
            // The centre cover where it is asked for; the scroll view reaches as far past the view's farther side.
            let c = centre.map { $0 - geo.frame(in: .global).minX } ?? geo.size.width / 2
            // In steps of 512 points: a sidebar shown or hidden moves the centre a few dozen points, and a reach that
            // followed it changed the padding as it slid, so the scroll view put another cover in the centre for a
            // frame or two before it was put back (a flash: Figma, 13 covers on, while the inspector slid in). Now the
            // scroll view stays as it is and only slides to the new centre; a window resized across a step still
            // changes it (and the chosen cover is put back, as before).
            let reach = (max(c, geo.size.width - c) / 512).rounded(.up) * 512
            let width = scrollWidth(2 * reach)
            let inset = max(0, (width - config.cardWidth) / 2)
            let current = tracker.centre
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        card(item)
                            .frame(width: config.cardWidth, height: geo.size.height)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { open(item) }
                            .simultaneousGesture(TapGesture().onEnded { move(to: item.id) })
                            .visualEffect { [config] content, proxy in
                                let values = Self.adjustment(proxy, config: config, inset: inset)
                                return content
                                    .rotation3DEffect(.init(degrees: values.rotation), axis: (x: 0, y: 1, z: 0),
                                                      anchor: values.anchor, anchorZ: values.anchorZ, perspective: config.perspective)
                                    .scaleEffect(values.scale)
                                    .offset(x: values.offset)
                            }
                            // Nearer the centre in front: a cover hides those behind it, reflection and all.
                            .zIndex(Double(10_000 - abs(index - current)))
                    }
                }
                .scrollTargetLayout()
                // Start and end at centre. Padding in the content, not the scroll view's safe area: with the safe area,
                // the offset counted from inside the padding, and a scroll position set by a point was put back on every
                // change of width with the padding left out — a sidebar or the inspector shown or hidden moved the
                // covers by the padding (nine covers), the moved cover became the selection when it settled, and a few
                // toggles walked the covers off the end, leaving the stage black. Here the offset is the covers scrolled
                // whatever the padding, so a change of width leaves the same cover in the centre.
                .padding(.horizontal, inset)
            }
            .scrollPosition($position, anchor: .center)
            .scrollTargetBehavior(CoverSnap(width: config.cardWidth, on: tracker.scrub == nil))
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: Placement.self, of: { Placement(x: $0.contentOffset.x, width: $0.contentSize.width) }) { old, new in
                // The padding changed with the view's width (a sidebar or the inspector shown or hidden, the window
                // resized): the scroll view then put the first cover at its leading edge, nine covers or so from where
                // it was. The chosen cover goes back to the centre at once, and the covers it passed are not counted.
                // (Always the chosen cover as it is now: holding on to the one chosen when the width changed, a choice
                // made just after, such as the list loading and then a cover being chosen, was scrolled back from.)
                // (The tracker says where the chosen cover is meanwhile: the title and which covers are in front
                // follow it, and left where the covers were before, a cover from far off was drawn over the centre one.)
                let chosen = active ?? (items.indices.contains(tracker.centre) ? items[tracker.centre].id : nil)
                let x = new.x
                if CoverFlowDebug.on {
                    print(String(format: "cf geometry %.3f: x %.1f → %.1f (%.2f covers), width %.0f → %.0f, n %d, chosen %d, phase %@, resizing %d, shown %d",
                                 CFAbsoluteTimeGetCurrent().truncatingRemainder(dividingBy: 1000), old.x, x, x / config.cardWidth, old.width, new.width, items.count,
                                 chosen.flatMap { c in items.firstIndex { $0.id == c } } ?? -1, "\(phase)", resizing ? 1 : 0,
                                 NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("iconBrowser") == true }?.isVisible == true ? 1 : 0)); fflush(stdout)
                }
                if let chosen, let i = items.firstIndex(where: { $0.id == chosen }), abs(x - Double(i) * config.cardWidth) >= 0.5,
                   resizing || abs(old.width - new.width) > 0.5 {
                    resizing = true
                    track(Double(i) * config.cardWidth)
                    scroll(to: chosen)   // (not there yet)
                    return
                }
                resizing = false   // there, or no longer among the covers
                // Nobody scrolled (no swipe, no scroller, no scroll of Cover Flow's own), yet the covers moved off the chosen
                // one: the scroll view applied its position again and counted the padding (20 covers, as the browser's
                // window closed — it is kept, hidden, and opened again as it was). Hidden, the covers were not placed
                // again, and opened, they stood where they had been, the first in the centre, while the scroll view was
                // 20 or 33 covers on: the order in front and the title were the scroll view's, and covers from the right
                // were drawn over the centre one. The chosen cover is put back.
                if let chosen, let i = items.firstIndex(where: { $0.id == chosen }) {
                    if abs(x - Double(i) * config.cardWidth) < 0.5 { going = false }
                    else if phase == .idle, tracker.scrub == nil, !going {
                        track(Double(i) * config.cardWidth)
                        scroll(to: chosen)
                        return
                    }
                }
                if phase == .idle { pin(at: x) }
                track(x)
            }
            .onScrollPhaseChange { _, new in
                phase = new
                if new == .interacting || new == .tracking { going = false }   // (a hand took over)
                if new == .idle, tracker.scrub == nil, !resizing { settle(); pin(at: tracker.offset) }
            }
            .onChange(of: active) { _, id in
                resizing = false   // a new choice: scrolled to as it is, not back to the one before
                if settingActive { settingActive = false; return }
                guard let id else { return }
                going = true
                withAnimation(.smooth(duration: 0.3)) { scroll(to: id) }
            }
            .onChange(of: tracker.scrub) { _, f in
                guard let f else { settle(); return }
                // (x counts from the first cover in the centre: the padding is not part of it)
                position.scrollTo(x: f * config.cardWidth * Double(max(items.count - 1, 0)))
            }
            .frame(width: width)
            .frame(width: geo.size.width)   // centred on the view, reaching past it on both sides
            .offset(x: c - geo.size.width / 2)
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onMoveCommand { direction in
                guard !items.isEmpty else { return }
                let i = items.firstIndex { $0.id == active } ?? 0
                switch direction {
                case .left: move(to: items[max(0, i - 1)].id)
                case .right: move(to: items[min(items.count - 1, i + 1)].id)
                default: break
                }
            }
            .onKeyPress(.return) {
                guard let item = items.first(where: { $0.id == active }) else { return .ignored }
                open(item)
                return .handled
            }
            .onChange(of: items.map(\.id)) { _, ids in
                // New covers in place (another source, a search): the chosen one, or the first, in the centre at once.
                guard !ids.isEmpty else { return }
                let id = active.flatMap { a in ids.contains(a) ? a : nil } ?? ids[0]
                if active != id { settingActive = true; active = id }
                track(Double(ids.firstIndex(of: id) ?? 0) * config.cardWidth)
                scroll(to: id)
            }
            .onAppear {
                focused = true
                if active == nil || !items.contains(where: { $0.id == active }) { active = items.first?.id }
                if let id = active { scroll(to: id) }
            }
        }
    }

    /// The tracker at x (covers scrolled, in points): the cover nearest the centre and the place along. With no covers, the
    /// first: a list emptied while it loads leaves no cover behind (one from the list before, the title and the order in
    /// front kept it, and the covers loaded in place did not scroll, so nothing put it right).
    private func track(_ x: Double) {
        tracker.offset = x
        let n = items.count
        tracker.progress = n > 1 ? min(max(x / (config.cardWidth * Double(n - 1)), 0), 1) : 0
        let i = n > 0 ? min(max(Int((x / config.cardWidth).rounded()), 0), n - 1) : 0
        if tracker.centre != i { tracker.centre = i }
    }

    private func move(to id: Item.ID) {
        focused = true
        if id == active { going = true; withAnimation(.smooth(duration: 0.3)) { scroll(to: id) } }
        else { active = id }   // (onChange scrolls there)
    }

    /// The nearest cover to the centre, exactly: a scroll could come to rest between two (lazily made covers left the
    /// scroll view's own view alignment without a target), and the scroller lets go anywhere.
    private func settle() {
        guard !items.isEmpty else { return }
        let offset = tracker.offset
        let i = min(max(Int((offset / config.cardWidth).rounded()), 0), items.count - 1)
        guard abs(offset - Double(i) * config.cardWidth) > 0.5 || active != items[i].id else { return }
        if active != items[i].id { settingActive = true; active = items[i].id }
        // On the next turn: in the same update as the scroller letting go, the scroll was dropped.
        let id = items[i].id
        going = true
        DispatchQueue.main.async { withAnimation(.smooth(duration: 0.25)) { scroll(to: id) } }
    }

    /// Once a scroll set by a point has come to rest on the chosen cover, the position is that cover (anchored at the
    /// centre) instead of the point. The scroll view applies its position again when the layout changes (a sidebar shown
    /// or hidden), and a point it applied counted the padding as well: the covers jumped by the padding (20 covers),
    /// and with the padding following the width, a cover or so on, for a frame, then back. A cover, applied again, is
    /// the same cover in the centre.
    private func pin(at x: Double) {
        guard let id = active, position.viewID(type: Item.ID.self) != id, let i = items.firstIndex(where: { $0.id == id }),
              abs(x - Double(i) * config.cardWidth) < 0.5 else { return }
        position.scrollTo(id: id, anchor: .center)
    }

    /// A cover in the centre, by its place (x counts from the first cover in the centre). By id, a scroll after one set by
    /// a point did not move (the scroller let go between two covers stayed there), and a cover far off is not made yet.
    private func scroll(to id: Item.ID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        position.scrollTo(x: Double(i) * config.cardWidth)
    }

    /// How a cover lies at its place in the scroll view: turned about its outer edge, slid over its neighbours, raised,
    /// set back (smaller).
    nonisolated private static func adjustment(_ proxy: GeometryProxy, config: CoverFlowConfig, inset: CGFloat)
        -> (rotation: CGFloat, anchor: UnitPoint, anchorZ: CGFloat, scale: CGFloat, offset: CGFloat) {
        let minX = proxy.frame(in: .scrollView(axis: .horizontal)).minX - inset   // 0: in the centre
        let p = minX / config.cardWidth           // covers from the centre (negative: left)
        let capped = max(-1, min(1, p))
        let rotation = -capped * config.rotation
        let anchor: UnitPoint = capped < 0 ? .leading : .trailing
        let scale = 1 - (1 - config.sideScale) * abs(capped)
        return (rotation, anchor, abs(capped) * config.elevation, scale, config.shown(p) * config.cardWidth - minX)
    }
}

/// Scrolling comes to rest with a cover in the centre: the target rounded to a whole number of covers. The target's x
/// counts from the first cover in the centre, as the scroll position's: rounded with the padding added (the scroll
/// view's, not a whole number of covers), covers came to rest a fixed share of a cover off the centre. Off while a
/// scroller drags the covers (they follow it, not cover by cover).
private struct CoverSnap: ScrollTargetBehavior {
    let width: CGFloat
    let on: Bool
    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard on else { return }
        target.rect.origin.x = (target.rect.minX / width).rounded() * width
    }
}
