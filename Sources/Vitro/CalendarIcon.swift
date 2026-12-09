import AppKit
import GlassRenderer
import SwiftUI

// File ▸ Import Calendar Icon…: Calendar's icon as the Dock shows it, for any date. The Calendar dock tile plug-in draws
// it with CalendarUIKit's -[ISIcon initWithDate:calendar:format:]: a CUIKIcon that builds an Icon Composer layer stack in
// this process (the base's system-light / system-dark background, a group with the weekday or month in red, a group
// with the day, each line a 1024 px bitmap) and hands it to IconRendering. GRGraphicIcon reads that stack for Default,
// Dark and Clear Light, as it does for graphic icons, and IconImport's builder writes it, so the material settings are
// the system's (Combined lighting; the day's group has highlights, a neutral shadow and 20 % translucency, the top
// line's has neither, and both differ by appearance). The weekday follows from the date, the text's language from the
// calendar's locale ("Fri", "周五", "金"), and the top line's colour from the locale's region: with JP or KR it is a small
// black line (as Japanese and Korean users see it), with any other region or none red (ja, ko and ja_US red; en_JP,
// zh_Hans_JP and de_KR black; JP and KR identical, the month too).

struct CalendarIconOptions: Hashable {
    var date = Date()
    var month = false          // the month above the day instead of the weekday
    var language: String?      // the text's language; nil: the system's
    var black = CalendarIconOptions.blackByDefault(nil)   // the top line black (Japan and Korea) instead of red
    var vectorText = true      // the lines as vector outlines (CalendarText) instead of the system's bitmaps

    /// Black where the system draws it so: Japanese and Korean, and the system's language when its region is JP or KR.
    static func blackByDefault(_ language: String?) -> Bool {
        guard let language else { return ["JP", "KR"].contains(Locale.current.region?.identifier ?? "") }
        return ["ja", "ko"].contains(Locale(identifier: language).language.languageCode?.identifier ?? "")
    }

    /// The calendar locale CalendarUIKit gets: the language (and its script) with region JP for a black top line;
    /// otherwise the language as chosen, without a JP or KR region.
    var localeIdentifier: String {
        let id = language ?? Locale.current.identifier
        let maximal = Locale.Language(identifier: id).maximalIdentifier.split(separator: "-").map(String.init)   // zh-Hant-TW
        let lang = maximal.first ?? "en", script = maximal.count > 2 ? maximal[1] : nil
        if black { return ([lang, script, "JP"] as [String?]).compactMap { $0 }.joined(separator: "_") }
        let region = Locale(identifier: id).region?.identifier
        if let region, !["JP", "KR"].contains(region) { return id }
        return ([lang, script] as [String?]).compactMap { $0 }.joined(separator: "_")
    }

    var title: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return "Calendar " + f.string(from: date) + (month ? " (month)" : "") + (language.map { " " + $0 } ?? "") + (black ? " black" : "")
            + (vectorText ? "" : " (pictures)")
    }
}

enum CalendarIcon {
    /// Languages offered for the text (nil: the system's).
    static let languages: [(id: String?, name: String)] = [
        (nil, "System"), ("en", "English"), ("zh_CN", "简体中文"), ("zh_TW", "繁體中文（台灣）"), ("zh_HK", "繁體中文（香港）"),
        ("ja", "日本語"), ("ko", "한국어"), ("de", "Deutsch"), ("fr", "Français"), ("es", "Español"), ("it", "Italiano"),
        ("pt_BR", "Português"), ("ru", "Русский"), ("ar", "العربية"), ("he", "עברית"), ("hi", "हिन्दी"), ("th", "ไทย"),
    ]

    /// The system's render of the icon at `points` (2×), as the Dock draws it.
    static func render(_ o: CalendarIconOptions, appearance: GRGraphicAppearance, points: CGFloat) -> CGImage? {
        var render: Unmanaged<CGImage>?
        _ = try? GRGraphicIcon.stack(for: o.date, locale: o.localeIdentifier, format: o.month ? 1 : 0, appearance: appearance, points: points, render: &render)
        return render?.takeRetainedValue()
    }

    /// Writes the icon as `folder/title.icon`, with the system's renders (1024 px) for comparing.
    static func makeIcon(_ o: CalendarIconOptions, in folder: URL) throws -> GraphicIcons.Converted {
        var stacks: [(variant: String, stack: [String: Any])] = []
        var renders: [GRGraphicAppearance: CGImage] = [:]
        for (variant, appearance) in [("light", GRGraphicAppearance.light), ("dark", .dark), ("tinted", .clearLight), ("", .clearDark)] {
            var render: Unmanaged<CGImage>?
            let raw = try GRGraphicIcon.stack(for: o.date, locale: o.localeIdentifier, format: o.month ? 1 : 0, appearance: appearance, points: 512, render: &render)
            if let r = render?.takeRetainedValue() { renders[appearance] = r }
            guard !variant.isEmpty, var stack = raw as? [String: Any] else { continue }
            if variant == "tinted" { stack = whitened(stack) }
            stacks.append((variant, stack))
        }
        name(&stacks, top: o.month ? "Month" : "Weekday")
        lastFit = []
        let fitted = o.vectorText ? vectorize(&stacks, o) : (fitted: 0, kept: 0)
        let out = folder.appendingPathComponent(IconImport.safe(o.title) + ".icon")
        var result = try IconImport.writeIcon(stacks: stacks, to: out)
        if fitted.kept > 0 { result.notes.append("\(fitted.kept) of Calendar’s lines didn’t match Vitro’s type and stay images.") }
        return GraphicIcons.Converted(result: result, vector: o.vectorText && fitted.kept == 0, vectorAppearances: 0, renders: renders)
    }

    /// The last import's fitted lines (`--calendarcheck` prints them): text and difference inside the ink.
    nonisolated(unsafe) static var lastFit: [String] = []

    /// Each line's bitmap replaced by the same text as vector outlines (CalendarText); a line that does not match keeps
    /// its bitmap. The same picture (a line shared by appearances) gets the same SVG, so it stays one layer.
    private static func vectorize(_ stacks: inout [(variant: String, stack: [String: Any])], _ o: CalendarIconOptions) -> (fitted: Int, kept: Int) {
        let locale = Locale(identifier: o.localeIdentifier)
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let day = CalendarText.Line(font: CalendarText.dayFont, tracking: CalendarText.dayTracking,
                                    strings: [CalendarText.dayString(o.date, calendar: calendar)])
        let top = CalendarText.Line(font: CalendarText.topFont, tracking: 0,
                                    strings: CalendarText.topStrings(o.date, month: o.month, locale: locale, calendar: calendar))
        var done: [Data: CalendarText.Fitted?] = [:]
        var fitted = 0, kept = 0
        for si in stacks.indices {
            var groups = stacks[si].stack["groups"] as? [[String: Any]] ?? []
            for gi in groups.indices where gi < 2 {
                var layers = groups[gi]["layers"] as? [[String: Any]] ?? []
                for li in layers.indices {
                    guard let raw = layers[li]["image"], CFGetTypeID(raw as CFTypeRef) == CGImage.typeID else { continue }
                    let image = raw as! CGImage
                    let key = (image.dataProvider?.data as Data?) ?? Data()
                    let result: CalendarText.Fitted?
                    if let known = done[key] { result = known } else {
                        result = CalendarText.fit(image, line: gi == 0 ? top : day)
                        done[key] = result
                        lastFit.append("\(layers[li]["name"] as? String ?? "?"): " + (result.map { String(format: "“%@” %.1f", $0.text, $0.error) } ?? "kept"))
                        if result == nil { kept += 1 } else { fitted += 1 }
                    }
                    guard let result else { continue }
                    layers[li]["image"] = nil
                    layers[li]["svg"] = result.svg
                    layers[li]["colorsP3"] = true
                }
                groups[gi]["layers"] = layers
            }
            stacks[si].stack["groups"] = groups
        }
        return (fitted, kept)
    }

    /// The stack for Icon Composer's Clear and Tinted (Mono) values. The system's Clear stack has Default's text, and
    /// IconRendering draws the day solid white there and the top line grey, red or black alike. Icon Composer makes a
    /// layer's Mono look from its brightness: black text came out as faint glass (Clear Light 10.7 levels off), white
    /// text white. So the black day becomes white and a black top line (Japan and Korea) the system's red, which comes
    /// out grey as the red one does (whitening it was 1.2–1.9 levels off on that line); red stays red.
    private static let topLineRed: [CGFloat] = [0.9882, 0.1137, 0.1843, 1]   // the red weekday's ink, in its bitmap's colour space

    private static func whitened(_ stack: [String: Any]) -> [String: Any] {
        var stack = stack
        var groups = stack["groups"] as? [[String: Any]] ?? []
        for gi in groups.indices {
            var layers = groups[gi]["layers"] as? [[String: Any]] ?? []
            for li in layers.indices {
                guard let raw = layers[li]["image"], CFGetTypeID(raw as CFTypeRef) == CGImage.typeID else { continue }
                let image = raw as! CGImage
                guard isDark(image) else { continue }
                let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
                guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
                let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
                ctx.clip(to: rect, mask: alphaMask(image) ?? image)
                ctx.setFillColor(gi == 0 ? CGColor(colorSpace: space, components: topLineRed)! : CGColor(gray: 1, alpha: 1))
                ctx.fill(rect)
                if let white = ctx.makeImage() { layers[li]["image"] = white }
            }
            groups[gi]["layers"] = layers
        }
        stack["groups"] = groups
        return stack
    }

    /// Whether the image's ink is near black (every channel of its average opaque colour under 0.25).
    private static func isDark(_ image: CGImage) -> Bool {
        let w = 128, h = 128
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok = px.withUnsafeMutableBytes { p -> Bool in
            guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return false }
        var sum = [Double](repeating: 0, count: 3), weight = 0.0
        for i in stride(from: 0, to: px.count, by: 4) where px[i + 3] > 128 {
            let a = Double(px[i + 3])
            for c in 0..<3 { sum[c] += Double(px[i + c]) / a * a }
            weight += a
        }
        guard weight > 0 else { return false }
        return sum.allSatisfy { $0 / weight < 0.25 }
    }

    /// The image's alpha as a grey image, for clipping (a mask image's grey is its coverage).
    private static func alphaMask(_ image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let bytes = Data(bytes: data, count: w * h)
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Names the groups (bottom to top: the top line, then the day) and their layers. A line drawn the same in several
    /// appearances is one layer; where it differs (the day is black in Default, white in Dark) each picture is a layer of
    /// its own, shown in its appearance only (the builder hides a layer where an appearance has none).
    private static func name(_ stacks: inout [(variant: String, stack: [String: Any])], top: String) {
        var names: [Data: String] = [:]
        for si in stacks.indices {
            var groups = stacks[si].stack["groups"] as? [[String: Any]] ?? []
            for gi in groups.indices {
                let base = gi == 0 ? top : gi == 1 ? "Day" : "Layer \(gi + 1)"
                groups[gi]["name"] = base
                var layers = groups[gi]["layers"] as? [[String: Any]] ?? []
                for li in layers.indices {
                    var name = layers.count > 1 ? "\(base) \(li + 1)" : base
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

    /// The date nearest `from` whose day of the month is `day` and whose weekday is `weekday` (1 = Sunday … 7), within
    /// 30 years either way (each combination comes round within a few years).
    static func date(day: Int, weekday: Int, near from: Date, calendar: Calendar = .current) -> Date? {
        guard let start = calendar.date(from: calendar.dateComponents([.year, .month], from: from)) else { return nil }
        for step in 0..<720 {
            let months = step % 2 == 0 ? step / 2 : -(step + 1) / 2
            guard let month = calendar.date(byAdding: .month, value: months, to: start),
                  let range = calendar.range(of: .day, in: .month, for: month), range.contains(day),
                  let d = calendar.date(bySetting: .day, value: day, of: month), calendar.component(.weekday, from: d) == weekday else { continue }
            return d
        }
        return nil
    }
}

extension Store {
    func importCalendarIcon(_ o: CalendarIconOptions) {
        do {
            let folder = IconImport.tempFolder.appendingPathComponent(UUID().uuidString)
            let converted = try CalendarIcon.makeIcon(o, in: folder)
            replaceWithImport(try IconFile.read(converted.result.url), title: o.title)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
