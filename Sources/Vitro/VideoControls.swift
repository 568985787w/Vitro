import SwiftUI

/// The canvas movie's bar at the bottom of the canvas (`BackgroundVideo`), in the glass of the preview's bar: play or
/// pause, the time gone, a scrubber, the time left. Shown while the canvas's background is a movie.
struct VideoControls: View {
    @ObservedObject var video: BackgroundVideo
    /// Seconds while the scrubber is held; the player was playing when it was taken (it goes on after).
    @State private var scrub: Double?
    @State private var resume = false

    var body: some View {
        let duration = max(video.duration, 0)
        let t = min(scrub ?? video.time, duration)
        HStack(spacing: 10) {
            Button { video.toggle() } label: {
                Image(systemName: video.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 14))
                    .frame(width: 18, height: 18)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.borderless)
            .help(video.playing ? "Pause (Space)" : "Play (Space)")
            .accessibilityLabel(video.playing ? "Pause" : "Play")
            Group {
                Text(verbatim: Self.clock(t))
                    .frame(minWidth: 30, alignment: .trailing)
                VideoScrubber(fraction: duration > 0 ? t / duration : 0, held: scrub != nil) { phase, fraction in
                    let seconds = fraction * duration
                    switch phase {
                    case .began:
                        resume = video.playing
                        video.pause()
                        scrub = seconds
                        video.seek(seconds)
                    case .moved:
                        scrub = seconds
                        video.seek(seconds)
                    case .ended:
                        video.seek(seconds)
                        scrub = nil
                        if resume { video.play() }
                    }
                }
                .frame(width: 240)
                .disabled(duration <= 0)
                // (The time is published every few frames while playing: the played part glides between.)
                .animation(video.playing && scrub == nil ? .linear(duration: 0.13) : nil, value: t)
                // Time left, as Apple Music shows it: with the time gone it makes the whole.
                Text(verbatim: "−" + Self.clock((duration - t).rounded(.up)))
                    .frame(minWidth: 36, alignment: .leading)
            }
            .foregroundStyle(scrub != nil ? .primary : .secondary)
        }
        .font(.system(size: 11, weight: .medium))
        .monospacedDigit()
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .animation(.easeOut(duration: 0.2), value: scrub != nil)
    }

    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.isFinite ? seconds : 0))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Apple Music's scrubber: a thin track with no knob; held, it grows thicker and a little longer and the part played
/// turns solid. Dragging moves the time by how far the pointer goes (not to where it is); a click without dragging
/// goes to the time under it.
struct VideoScrubber: View {
    enum Phase { case began, moved, ended }
    let fraction: Double
    let held: Bool
    let change: (Phase, Double) -> Void
    @State private var start: Double?
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let f = min(max(fraction, 0), 1)
            ZStack(alignment: .leading) {
                // (Color.primary, the label colour: `.primary` is relative to the foreground style, which the bar's
                // times set to secondary, and dimmed the scrubber with them.)
                Rectangle().fill(Color.primary.opacity(held ? 0.28 : 0.2))
                Rectangle().fill(Color.primary.opacity(held ? 1 : hovering ? 0.8 : 0.62))
                    .frame(width: (w + (held ? 8 : 0)) * f)
            }
            .frame(height: held ? 9 : 5)
            .clipShape(Capsule())
            .padding(.horizontal, held ? -4 : 0)   // longer at both ends
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if start == nil {
                        start = f
                        change(.began, f)
                    } else {
                        change(.moved, min(max(start! + (g.location.x - g.startLocation.x) / w, 0), 1))
                    }
                }
                .onEnded { g in
                    let moved = abs(g.translation.width) > 2
                    let to = moved ? (start ?? f) + g.translation.width / w : g.startLocation.x / w
                    start = nil
                    change(.ended, min(max(to, 0), 1))
                })
            .onHover { hovering = $0 && enabled }
        }
        .frame(height: 16)
        .animation(.spring(response: 0.3, dampingFraction: 0.72), value: held)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .accessibilityElement()
        .accessibilityLabel("Time")
        .accessibilityValue("\(Int(fraction * 100)) percent")
        .accessibilityAdjustableAction { direction in
            let step = 0.05
            let to = min(max(fraction + (direction == .increment ? step : -step), 0), 1)
            change(.began, fraction)
            change(.ended, to)
        }
    }
}

/// `VideoControls` while the canvas's background is a movie, or else the backdrop is one (`Store.playback`): it comes
/// out of a blur as the preview's bar does.
struct CanvasVideoBar: View {
    @ObservedObject var video: BackgroundVideo      // the scene's
    @ObservedObject var backdrop: BackgroundVideo   // the backdrop's

    var body: some View {
        let shown = video.path != nil ? video : backdrop.path != nil ? backdrop : nil
        ZStack {
            if let shown {
                VideoControls(video: shown)
                    .transition(.blurReplace.combined(with: .scale(0.94, anchor: .bottom)))
            }
        }
        .animation(Store.previewBarMotion, value: shown != nil)
    }
}
