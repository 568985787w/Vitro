import AppKit
import GlassRenderer
import SwiftUI

// File ▸ Import Clock Icon…: Clock's icon as the Dock shows it, at any time or with its hands at any angles. The Clock
// dock tile plug-in rotates its hour and minute hands (1024 px bitmaps) into a layer group each and has IconServices draw
// them over CoreTypes' ClockBaseIcon (the dial, a vector stack; Arabic-Indic and Devanagari numerals are other stacks of
// it); GRGraphicIcon reads the stack that reaches IconRendering for each appearance, as for Calendar, and IconImport's
// builder writes it. The angles are the plug-in's: clockwise from 12, the hour hand's including the minutes, the minute
// hand's the seconds. The Dock draws no second hand in the icon, so the optional one is Clock's app icon's (an orange
// vector in a group of its own, pointing at 6 there), rotated: the SVG's content turns about the canvas centre.

struct ClockIconOptions: Hashable {
    enum Mode: String, Hashable { case time, angles }
    enum Numerals: String, Hashable, CaseIterable {
        case latin, arabic, devanagari
        /// The catalog stack's type suffix ("arab", "deva"), nil for the Latin dial.
        var suffix: String? { self == .arabic ? "arab" : self == .devanagari ? "deva" : nil }
        var name: String { self == .latin ? "12 3 6 9" : self == .arabic ? "١٢ ٣ ٦ ٩" : "१२ ३ ६ ९" }
        /// The dial the system shows for the current locale's numbering system, as the dock tile chooses it.
        static var system: Numerals {
            switch Locale.current.numberingSystem.identifier {
            case "arab": return .arabic
            case "deva": return .devanagari
            default: return .latin
            }
        }
    }

    var mode = Mode.time
    var hour = 10, minute = 9, second = 30     // time mode (hour 0–23)
    var hourAngle = 306.0, minuteAngle = 54.0, secondAngle = 180.0   // angles mode, degrees clockwise from 12
    var secondHand = false
    var numerals = Numerals.system

    init(now: Date = Date()) {
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: now)
        hour = c.hour ?? 10; minute = c.minute ?? 9; second = c.second ?? 30
    }

    /// The hands' angles in degrees: from the time as the dock tile computes them, or as set.
    var angles: (hour: Double, minute: Double, second: Double) {
        guard mode == .time else { return (hourAngle, minuteAngle, secondAngle) }
        return ((Double(hour % 12) + Double(minute) / 60) * 30, (Double(minute) + Double(second) / 60) * 6, Double(second) * 6)
    }

    /// Angles mode from the time shown.
    mutating func takeAngles() {
        (hourAngle, minuteAngle, secondAngle) = angles
        mode = .angles
    }

    /// Time mode at the time nearest the angles: the hour from the hour hand, the minutes and seconds from theirs.
    mutating func takeTime() {
        if mode == .angles {
            second = Int((ClockIcon.normalized(secondAngle) / 6).rounded()) % 60
            // The minute hand includes the seconds.
            let m = ((Int((ClockIcon.normalized(minuteAngle) / 6 - Double(second) / 60).rounded()) % 60) + 60) % 60
            // The hour hand includes the minutes: take the hour whose hand position with these minutes is nearest.
            let h = Int(((ClockIcon.normalized(hourAngle) - Double(m) / 2) / 30).rounded())
            hour = ((h % 12) + 12) % 12 + (hour >= 12 ? 12 : 0)
            minute = m
        }
        mode = .time
    }

    var title: String {
        var t: String
        if mode == .time {
            t = String(format: "Clock %02d.%02d", hour, minute) + (secondHand ? String(format: ".%02d", second) : "")
        } else {
            let a = angles
            t = "Clock " + [a.hour, a.minute] .map { ClockIcon.degrees($0) }.joined(separator: " ")
            if secondHand { t += " " + ClockIcon.degrees(a.second) }
        }
        return t + (numerals == .latin ? "" : " " + numerals.rawValue)
    }
}

enum ClockIcon {
    /// Where the app icon's second hand points as drawn (at 6), in degrees clockwise from 12.
    static let secondHandRest = 180.0

    static func normalized(_ degrees: Double) -> Double { (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) }
    static func degrees(_ d: Double) -> String {
        let n = normalized(d)
        return (n == n.rounded() ? String(Int(n)) : String(format: "%.1f", n)) + "°"
    }

    private static func stack(_ o: ClockIconOptions, appearance: GRGraphicAppearance, points: CGFloat, render: inout Unmanaged<CGImage>?) throws -> NSDictionary {
        let a = o.angles
        return try GRGraphicIcon.stack(forClockHour: a.hour * .pi / 180, minute: a.minute * .pi / 180, numerals: o.numerals.suffix,
                                       appearance: appearance, points: points, render: &render) as NSDictionary
    }

    /// The system's render of the icon at `points` (2×), as the Dock draws it (without a second hand).
    static func render(_ o: ClockIconOptions, appearance: GRGraphicAppearance, points: CGFloat) -> CGImage? {
        var render: Unmanaged<CGImage>?
        _ = try? stack(o, appearance: appearance, points: points, render: &render)
        return render?.takeRetainedValue()
    }

    /// Writes the icon as `folder/title.icon`, with the system's renders (1024 px) for comparing.
    static func makeIcon(_ o: ClockIconOptions, in folder: URL) throws -> GraphicIcons.Converted {
        var stacks: [(variant: String, stack: [String: Any])] = []
        var renders: [GRGraphicAppearance: CGImage] = [:]
        for (variant, appearance) in [("light", GRGraphicAppearance.light), ("dark", .dark), ("tinted", .clearLight), ("", .clearDark)] {
            var render: Unmanaged<CGImage>?
            let raw = try stack(o, appearance: appearance, points: 512, render: &render)
            if let r = render?.takeRetainedValue() { renders[appearance] = r }
            guard !variant.isEmpty, let stack = raw as? [String: Any] else { continue }
            stacks.append((variant, stack))
        }
        name(&stacks)
        let out = folder.appendingPathComponent(IconImport.safe(o.title) + ".icon")
        var result = try IconImport.writeIcon(stacks: stacks, to: out)
        if o.secondHand {
            do { try addSecondHand(at: o.angles.second, to: out) } catch { result.notes.append("No second hand: \(error.localizedDescription)") }
        }
        return GraphicIcons.Converted(result: result, vector: false, vectorAppearances: 0, renders: renders)
    }

    /// Names the groups (bottom to top: the dial, the hour hand, the minute hand) and the hands' layers. A layer whose
    /// picture differs between appearances gets one layer per picture, as for Calendar.
    private static func name(_ stacks: inout [(variant: String, stack: [String: Any])]) {
        var names: [Data: String] = [:]
        for si in stacks.indices {
            var groups = stacks[si].stack["groups"] as? [[String: Any]] ?? []
            for gi in groups.indices {
                let base = gi == 0 ? "Dial" : gi == 1 ? "Hour" : gi == 2 ? "Minute" : "Layer \(gi + 1)"
                groups[gi]["name"] = base
                guard gi > 0 else { continue }   // the dial's vector layers keep their names
                var layers = groups[gi]["layers"] as? [[String: Any]] ?? []
                for li in layers.indices {
                    var name = base + " hand" + (layers.count > 1 ? " \(li + 1)" : "")
                    if let raw = layers[li]["image"], CFGetTypeID(raw as CFTypeRef) == CGImage.typeID,
                       let data = (raw as! CGImage).dataProvider?.data as Data? {
                        if let n = names[data] { name = n }
                        else {
                            if names.values.contains(name) { name += " " + stacks[si].variant }
                            names[data] = name
                        }
                    }
                    layers[li]["name"] = name
                }
                groups[gi]["layers"] = layers
            }
            stacks[si].stack["groups"] = groups
        }
    }

    // MARK: The second hand

    /// Clock's app icon's Seconds group (its icon.json entry) and its SVG, from an import of Clock.app's icon (once).
    private static func appSecondHand() throws -> (group: [String: Any], svg: String) { try appHand.get() }
    private static let appHand = Result { try loadAppSecondHand() }
    private static func loadAppSecondHand() throws -> (group: [String: Any], svg: String) {
        let folder = IconImport.tempFolder.appendingPathComponent("Clock app icon")
        let icon = try IconImport.makeIcon(catalog: URL(fileURLWithPath: "/System/Applications/Clock.app/Contents/Resources/Assets.car"),
                                           name: "AppIcon", title: "Clock", in: folder, languages: .system).url
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: icon.appendingPathComponent("icon.json"))) as? [String: Any]
        guard let group = (json?["groups"] as? [[String: Any]])?.first(where: { ($0["layers"] as? [[String: Any]])?
                  .contains { ($0["image-name"] as? String)?.contains("secondhand") == true } == true }),
              let file = (group["layers"] as? [[String: Any]])?.first?["image-name"] as? String else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "Clock’s app icon has no second hand."])
        }
        return (group, try String(contentsOf: icon.appendingPathComponent("Assets").appendingPathComponent(file), encoding: .utf8))
    }

    /// The SVG with its content turned `degrees` clockwise about the canvas centre (the icon's, as its layer sits at the
    /// origin at scale 1).
    static func rotated(_ svg: String, by degrees: Double) -> String {
        guard let open = svg.range(of: "<svg"), let end = svg[open.upperBound...].range(of: ">"), let close = svg.range(of: "</svg>", options: .backwards) else { return svg }
        let body = svg[end.upperBound..<close.lowerBound]
        return String(svg[..<end.upperBound]) + String(format: "\n <g transform=\"rotate(%.4f 512 512)\">", degrees) + body + " </g>\n" + String(svg[close.lowerBound...])
    }

    /// Adds the app icon's second hand at `degrees`, above the minute hand.
    private static func addSecondHand(at degrees: Double, to icon: URL) throws {
        var (group, svg) = try appSecondHand()
        let file = "Second hand.svg"
        try rotated(svg, by: degrees - secondHandRest).write(to: icon.appendingPathComponent("Assets").appendingPathComponent(file), atomically: true, encoding: .utf8)
        svg = ""
        group["name"] = "Second"
        group["hidden"] = false
        group["layers"] = (group["layers"] as? [[String: Any]] ?? []).prefix(1).map { layer -> [String: Any] in
            var l = layer
            l["image-name"] = file
            l["name"] = "Second hand"
            return l
        }
        let jsonURL = icon.appendingPathComponent("icon.json")
        guard var json = try JSONSerialization.jsonObject(with: Data(contentsOf: jsonURL)) as? [String: Any] else { return }
        var groups = json["groups"] as? [[String: Any]] ?? []
        groups.insert(group, at: 0)   // icon.json lists groups top first
        json["groups"] = groups
        try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]).write(to: jsonURL)
    }

    /// The second hand drawn over a render of the icon at `points` (for the sheet's previews).
    static func previewSecondHand(on image: CGImage, degrees: Double, dark: Bool) -> NSImage {
        let size = NSSize(width: image.width, height: image.height)
        return NSImage(size: size, flipped: false) { rect in
            NSGraphicsContext.current?.cgContext.draw(image, in: rect)
            guard let svg = try? appSecondHand().svg, let data = rotated(svg, by: degrees - secondHandRest).data(using: .utf8),
                  let hand = NSImage(data: data) else { return true }
            // The icon's 1024-point canvas sits 100 points in from each side of the system's render.
            let inset = rect.width * 100 / 1024
            hand.draw(in: rect.insetBy(dx: inset, dy: inset))
            return true
        }
    }
}

extension Store {
    func importClockIcon(_ o: ClockIconOptions) {
        do {
            let folder = IconImport.tempFolder.appendingPathComponent(UUID().uuidString)
            let converted = try ClockIcon.makeIcon(o, in: folder)
            replaceWithImport(try IconFile.read(converted.result.url), title: o.title)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
