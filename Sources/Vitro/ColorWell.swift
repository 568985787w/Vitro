import AppKit
import SwiftUI

// Icon Composer's colour control (its IconColorPicker), measured on its inspector (2× screen): a 64 × 22 pt swatch
// that opens the system colour panel (a blue ring while the panel edits it), and 8 pt to its right a 32 × 22 pt button
// with a chevron that opens a popover: "Standard", the system colours in three rows of five; "Recent", two rows of five;
// "Use Automatic Color" where the renderer can derive the colour; "Show Colors…".

/// Which swatch the shared colour panel edits.
@MainActor final class ColorPanelLink: NSObject, ObservableObject {
    static let shared = ColorPanelLink()
    @Published private(set) var active: UUID?
    private var set: ((RGBA) -> Void)?
    private var closeObserver: Any?

    func open(_ id: UUID, color: RGBA, set: @escaping (RGBA) -> Void) {
        let panel = NSColorPanel.shared
        self.set = nil   // (setting the panel's colour below would otherwise write it back)
        panel.showsAlpha = false   // the opacity is its own field, as Icon Composer's
        panel.color = NSColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: 1)
        panel.setTarget(self)
        panel.setAction(#selector(changed(_:)))
        panel.isContinuous = true
        self.set = set
        active = id
        panel.orderFront(nil)
        if closeObserver == nil {
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.end() }
            }
        }
    }

    /// The panel stops editing the swatch (another took it, the swatch went away, or the panel closed).
    func end(_ id: UUID? = nil) {
        guard id == nil || id == active else { return }
        if let a = active, let c = NSColorPanel.shared.color.usingColorSpace(.sRGB) { RecentColors.add(RGBA(r: c.redComponent, g: c.greenComponent, b: c.blueComponent)); _ = a }
        active = nil
        set = nil
    }

    @objc private func changed(_ sender: NSColorPanel) {
        guard let set, let c = sender.color.usingColorSpace(.sRGB) else { return }
        set(RGBA(r: c.redComponent, g: c.greenComponent, b: c.blueComponent, a: 1))
    }
}

/// The popover's recent colours (kept between launches, newest first).
enum RecentColors {
    private static let key = "recentColors"
    static var all: [RGBA] {
        (UserDefaults.standard.array(forKey: key) as? [[Double]] ?? []).compactMap { $0.count == 3 ? RGBA(r: $0[0], g: $0[1], b: $0[2]) : nil }
    }
    static func add(_ c: RGBA) {
        var list = all.filter { abs($0.r - c.r) + abs($0.g - c.g) + abs($0.b - c.b) > 0.004 }
        list.insert(RGBA(r: c.r, g: c.g, b: c.b), at: 0)
        UserDefaults.standard.set(list.prefix(10).map { [$0.r, $0.g, $0.b] }, forKey: key)
    }
}

/// Swatch plus options button. The colour's own alpha is left as it is (Icon Composer edits it in the field beside).
struct IconColorWell: View {
    @Binding var color: RGBA
    /// The colour is derived by the renderer (a gradient's "Use Automatic Color"): drawn from `shown`, not editable.
    var automatic = false
    var shown: RGBA? = nil
    /// Offers "Use Automatic Color" (true) or nothing; called with the new state.
    var setAutomatic: ((Bool) -> Void)? = nil
    var disabled = false
    @State private var id = UUID()
    @State private var options = false
    @ObservedObject private var link = ColorPanelLink.shared

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if automatic { return }
                if link.active == id { NSColorPanel.shared.orderFront(nil); return }
                let alpha = color.a
                link.open(id, color: color) { c in color = RGBA(r: c.r, g: c.g, b: c.b, a: alpha) }
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 5).fill((shown ?? color).opaque.color)
                    RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
                    if automatic {
                        Text("Auto").font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
                    }
                    if link.active == id {
                        RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2.5).padding(-2.5)
                    }
                }
                .frame(width: 64, height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(automatic ? "Derived from the other color" : "")
            Button { options.toggle() } label: {
                Image(systemName: "chevron.down")
                    .opacity(disabled ? 0.45 : 1)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 22)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Color Options")
            .help("Color Options")
            .popover(isPresented: $options, arrowEdge: .bottom) {
                ColorOptions(automatic: automatic, setAutomatic: setAutomatic) { c in
                    let alpha = color.a
                    color = RGBA(r: c.r, g: c.g, b: c.b, a: alpha)
                    if automatic { setAutomatic?(false) }
                    RecentColors.add(c)
                    options = false
                } showColors: {
                    options = false
                    if automatic { setAutomatic?(false) }
                    let alpha = color.a
                    link.open(id, color: shown ?? color) { c in color = RGBA(r: c.r, g: c.g, b: c.b, a: alpha) }
                }
            }
        }
        .allowsHitTesting(!disabled)   // (disabled, SwiftUI would dim the swatch too; Icon Composer keeps its colour)
        .onDisappear { link.end(id) }
    }
}

private extension RGBA {
    var opaque: RGBA { RGBA(r: r, g: g, b: b, a: 1) }
}

/// The options popover (measured on Icon Composer's: 246 pt wide, 15 pt margins, cells 43 × 30 pt and 28 pt for Recent).
private struct ColorOptions: View {
    let automatic: Bool
    let setAutomatic: ((Bool) -> Void)?
    let pick: (RGBA) -> Void
    let showColors: () -> Void

    private static let standard: [NSColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen, .systemMint,
                                             .systemBlue, .systemCyan, .systemTeal, .systemIndigo, .systemPurple,
                                             .white, NSColor(white: 0.75, alpha: 1), NSColor(white: 0.5, alpha: 1), NSColor(white: 0.25, alpha: 1), .black]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Standard").font(.system(size: 13)).foregroundStyle(.secondary).padding(.bottom, 6)
            grid(Self.standard.map { c in c.usingColorSpace(.sRGB).map { RGBA(r: $0.redComponent, g: $0.greenComponent, b: $0.blueComponent) } }, rows: 3, height: 30)
            Text("Recent").font(.system(size: 13)).foregroundStyle(.secondary).padding(.top, 17).padding(.bottom, 6)
            let recent = RecentColors.all
            grid((0..<10).map { $0 < recent.count ? recent[$0] : nil }, rows: 2, height: 28)
            if let setAutomatic, !automatic {
                Button { setAutomatic(true) } label: { Text("Use Automatic Color").frame(maxWidth: .infinity) }
                    .controlSize(.large)
                    .padding(.top, 14)
            }
            Button { showColors() } label: { Text("Show Colors…").frame(maxWidth: .infinity) }
                .controlSize(.large)
                .padding(.top, setAutomatic != nil && !automatic ? 13 : 14)
        }
        .padding(15)
        .frame(width: 246)
    }

    private func grid(_ colors: [RGBA?], rows: Int, height: CGFloat) -> some View {
        VStack(spacing: 1) {
            ForEach(0..<rows, id: \.self) { r in
                HStack(spacing: 1) {
                    ForEach(0..<5, id: \.self) { c in
                        let color = colors[r * 5 + c]
                        Button { if let color { pick(color) } } label: {
                            Rectangle()
                                .fill(color?.color ?? Color.white)
                                .overlay(Rectangle().strokeBorder(Color.black.opacity(color == nil ? 0.08 : 0.12), lineWidth: 1))
                                .frame(height: height)
                        }
                        .buttonStyle(.plain)
                        .disabled(color == nil)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.black.opacity(0.1), lineWidth: 1))
    }
}
