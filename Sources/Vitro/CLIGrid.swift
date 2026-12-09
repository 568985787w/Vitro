import Foundation

/// `vitro export grid`: Vitro's blueprint grid (BlueprintGrid.swift) as an SVG, from its parameters; no .icon needed.
extension CLI {
    static func exportGrid(_ o: inout Options, _ r: Report) throws {
        guard o.positional.count <= 1 else { throw Failure.usage("export grid takes no .icon (vitro help export)") }
        var spec = BlueprintGridSpec()
        switch o.value("platform")?.lowercased() {
        case nil, "ios", "ipados", "macos", "shared", "square": spec.outline = .roundedSquare
        case "watchos", "watch", "circle": spec.outline = .circle
        case let p?: throw Failure.usage("--platform is ios, macos or watchos, not “\(p)”")
        }
        let numbers: [(String, WritableKeyPath<BlueprintGridSpec, Double>, ClosedRange<Double>)] = [
            ("line-width", \.lineWidth, 0.1...200), ("rim-inset", \.rimInset, -100...300),
            ("rim-inset-diagonal", \.rimInsetToDiagonal, -100...100), ("rim-width", \.rimWidth, 0.1...200),
            ("rim-thinning", \.rimThinning, -100...100), ("bend-start", \.bendStart, 1...300),
            ("bend-reach", \.bendReach, 1...250), ("line-handle", \.lineHandle, 0...300), ("rim-handle", \.rimHandle, 0...300),
        ]
        for (name, key, range) in numbers {
            guard let v = try o.number(name) else { continue }
            guard range.contains(v) else { throw Failure.usage("--\(name) is \(range.lowerBound)…\(range.upperBound)") }
            spec[keyPath: key] = v
        }
        guard spec.rimWidth - spec.rimThinning > 0 else { throw Failure.usage("--rim-thinning must leave the rim some width") }
        let color = o.value("color") ?? "#FFFFFF"
        guard color.range(of: #"^#([0-9A-Fa-f]{3}|[0-9A-Fa-f]{6})$"#, options: .regularExpression) != nil else {
            throw Failure.usage("--color is a hex colour such as #FFFFFF")
        }
        let url = outputURL(o.value("output") ?? o.positional.first, default: "Blueprint Grid.svg")
        guard url.pathExtension.lowercased() == "svg" else { throw Failure.usage("\(url.lastPathComponent): the output must end in .svg") }
        try o.finish()
        let svg = BlueprintGrid.svg(spec).replacingOccurrences(of: "fill=\"#FFFFFF\"", with: "fill=\"\(color.uppercased())\"")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try svg.write(to: url, atomically: true, encoding: .utf8)
        let page = Int(BlueprintGrid.size(spec.outline).width)
        r.say("\(url.path) (\(page) pt, \(spec.outline == .circle ? "watchOS circle" : "rounded square"))")
        r.json["file"] = url.path
        r.json["size"] = page
        r.json["outline"] = spec.outline.rawValue
        var parameters: [String: Any] = [:]
        for (name, key, _) in numbers { parameters[name] = NSDecimalNumber(string: String(spec[keyPath: key])) }
        r.json["parameters"] = parameters
    }
}
