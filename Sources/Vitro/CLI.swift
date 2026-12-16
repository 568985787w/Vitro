import AppKit
import GlassRenderer

// `vitro <command> …`: the icon side of Vitro from the command line, without a window. Each command reads its own
// arguments, prints what it did (or, with --json, one JSON object on stdout) and exits: 0 done, 1 the icon has
// problems (check, verify), 2 a usage error, 3 a failure. The playground's scenes are not covered.
//
// Started as `Vitro cli <command>` (Resources/vitro does that) or `Vitro <command>`. Never writes over the icon it
// reads unless told to (--in-place), nor over an existing output (--force moves the old one to the Trash).

@MainActor enum CLI {
    static let commands = ["new", "set", "add", "remove", "move", "duplicate", "merge", "replace", "align", "distribute", "flip", "rotate", "fit-grid", "highlight", "intersect", "draw", "combine", "outline", "crossings", "render", "export", "passes", "maps", "refraction", "patch", "doctor", "import", "info", "check", "fix", "bake", "verify", "fit-groups", "split", "link", "refresh", "skill", "help", "version"]

    /// Runs the command named on the command line and exits; returns at once when there is none (the app starts).
    static func runIfRequested() {
        var args = Array(CommandLine.arguments.dropFirst())
        if args.first == "cli" { args.removeFirst(); if args.isEmpty { args = ["help"] } } else {
            guard let first = args.first, commands.contains(first) else { return }
        }
        relaunchWithAppEnvironment()
        let code = run(args)
        try? FileManager.default.removeItem(at: ImportsFolder.session)   // (outputs are written elsewhere, with their assets)
        try? FileManager.default.removeItem(at: scratch)
        fflush(stdout)
        exit(code)
    }

    /// The variables Info.plist gives the app (LSEnvironment), which a process started from a shell does not get:
    /// without RB_UBER_SHADER=0 the renderer's first images differ from its later ones by up to 2 levels.
    private static func relaunchWithAppEnvironment() {
        guard getenv("VITRO_CLI_ENV") == nil, let path = Bundle.main.executablePath else { return }
        setenv("VITRO_CLI_ENV", "1", 1)
        setenv("RB_UBER_SHADER", "0", 1)
        setenv("MallocLargeCache", "0", 1)
        var argv = CommandLine.arguments.map { strdup($0) }
        argv.append(nil)
        execv(path, argv)   // returns only if it failed: carry on as we are
    }

    static let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("vitro-cli-\(getpid())")

    // MARK: Running

    struct Failure: Error {
        var message: String
        var code: Int32 = 3
        static func usage(_ m: String) -> Failure { Failure(message: m, code: 2) }
    }

    /// What a command reports: lines for people, an object for --json.
    final class Report {
        var lines: [String] = []
        var json: [String: Any] = [:]
        var code: Int32 = 0
        func say(_ s: String) { lines.append(s) }
    }

    static func run(_ argv: [String]) -> Int32 {
        guard let command = argv.first else { print(Help.overview); return 0 }
        var options: Options
        do { options = try Options(Array(argv.dropFirst())) } catch let f as Failure { return fail(f, json: argv.contains("--json")) } catch { return 3 }
        if options.flag("help") || command == "help" {
            let topic = command == "help" ? options.positional.first : command
            print(Help.text(for: topic))
            return 0
        }
        let report = Report()
        do {
            try checkArguments(command, options)   // before the command runs: it may write files
            switch command {
            case "version": version(report)
            case "new": try new(&options, report)
            case "set": try set(&options, report)
            case "add": try add(&options, report)
            case "remove": try remove(&options, report)
            case "move": try move(&options, report)
            case "duplicate": try duplicate(&options, report)
            case "merge": try merge(&options, report)
            case "replace": try replace(&options, report)
            case "align": try align(&options, report)
            case "distribute": try distribute(&options, report)
            case "flip": try flip(&options, report)
            case "rotate": try rotate(&options, report)
            case "fit-grid": try fitGrid(&options, report)
            case "highlight": try highlight(&options, report)
            case "intersect": try intersect(&options, report)
            case "draw": try draw(&options, report)
            case "combine": try combine(&options, report)
            case "outline": try outline(&options, report)
            case "crossings": try crossings(&options, report)
            case "render": try render(&options, report)
            case "export": try export(&options, report)
            case "passes": try passes(&options, report)
            case "maps": try maps(&options, report)
            case "refraction": try refraction(&options, report)
            case "patch": try patch(&options, report)
            case "doctor": try doctor(&options, report)
            case "import": try importIcon(&options, report)
            case "info": try info(&options, report)
            case "check": try check(&options, report)
            case "fix": try fix(&options, report)
            case "bake": try bake(&options, report)
            case "verify": try verify(&options, report)
            case "fit-groups", "fit": try fitGroups(&options, report)
            case "split": try split(&options, report)
            case "link": try link(&options, report)
            case "refresh": try refresh(&options, report)
            case "skill": try skill(&options, report)
            default: throw Failure.usage("unknown command “\(command)”. Try: vitro help")
            }
        } catch let f as Failure {
            return fail(f, json: options.json)
        } catch {
            return fail(Failure(message: error.localizedDescription), json: options.json)
        }
        if options.json {
            report.json["ok"] = report.code == 0
            print(jsonString(report.json))
        } else {
            for l in report.lines { print(l) }
        }
        return report.code
    }

    private static func fail(_ f: Failure, json: Bool) -> Int32 {
        if json { print(jsonString(["ok": false, "error": f.message])) }
        fputs("vitro: \(f.message)\n", stderr)
        return f.code
    }

    static func jsonString(_ o: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Arguments

    /// `--name value`, `--flag`, `-o value` and the rest in order. What each command takes is in `CLI.accepted`.
    struct Options {
        static let flags: Set<String> = ["json", "plain", "rtl", "overview", "icns", "force", "list", "subfolders", "mac-shadow",
                                         "month", "black", "red", "second-hand", "in-place", "help", "strict", "keep", "dry-run", "pixelmator", "maps", "raw", "keep-reference", "bake", "unlink",
                                         "no-shape", "no-rim-highlights", "no-rim-edges", "vector", "link", "front", "back", "forward", "backward", "together", "each", "only-edge", "weave", "reset", "keep-center", "longest-side"]
        var positional: [String] = []
        private var values: [String: String] = [:]
        private var repeated: [String: [String]] = [:]   // every value of an option given more than once (--spot)
        private var given: Set<String> = []

        init(_ args: [String]) throws {
            var i = 0
            while i < args.count {
                let a = args[i]
                if a == "-o" || a.hasPrefix("--") && a.count > 2 {
                    var name = a == "-o" ? "output" : String(a.dropFirst(2))
                    if let eq = name.firstIndex(of: "=") {
                        var key = String(name[..<eq])
                        let v = String(name[name.index(after: eq)...])
                        if key == "out" { key = "output" }
                        guard CLI.allOptions.contains(key) else { throw Failure.usage("there is no option --\(key) (vitro help)") }
                        guard !Self.flags.contains(key) else { throw Failure.usage("--\(key) takes no value") }
                        values[key] = v; repeated[key, default: []].append(v); i += 1; continue
                    }
                    if name == "out" { name = "output" }
                    guard CLI.allOptions.contains(name) else { throw Failure.usage("there is no option \(a) (vitro help)") }
                    if Self.flags.contains(name) { given.insert(name); i += 1; continue }
                    guard i + 1 < args.count else { throw Failure.usage("\(a) needs a value") }
                    values[name] = args[i + 1]
                    repeated[name, default: []].append(args[i + 1])
                    i += 2
                } else {
                    positional.append(a)
                    i += 1
                }
            }
        }

        var json: Bool { given.contains("json") }
        /// Every option given, by name.
        var names: Set<String> { Set(values.keys).union(given) }
        func flag(_ name: String) -> Bool { given.contains(name) }
        func value(_ name: String) -> String? { values[name] }
        /// Every value given for a repeatable option, in order.
        func values(_ name: String) -> [String] { repeated[name] ?? [] }
        func number(_ name: String) throws -> Double? {
            guard let v = value(name) else { return nil }
            // Double() reads "nan", "inf" and "1e400" (infinite) too, which no option takes.
            guard let d = Double(v), d.isFinite else { throw Failure.usage("--\(name) takes a number, not “\(v)”") }
            return d
        }
        /// A whole number in `range` (a fraction is cut off, as before), or `message`, which gives the range, as the
        /// usage error: checked before it becomes an Int, which traps past Int's own range (--size 1e308 crashed).
        func integer(_ name: String, in range: ClosedRange<Int>, _ message: String) throws -> Int? {
            guard let d = try number(name) else { return nil }
            guard d > Double(range.lowerBound) - 1, d < Double(range.upperBound) + 1, range.contains(Int(d)) else { throw Failure.usage(message) }
            return Int(d)
        }
    }

    // MARK: Shared pieces

    static func iconURL(_ path: String?) throws -> URL {
        guard let path else { throw Failure.usage("which .icon? (vitro help)") }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) else { throw Failure(message: "\(path): no such file") }
        guard dir.boolValue, url.pathExtension.lowercased() == "icon" else { throw Failure(message: "\(path): not an Icon Composer .icon") }
        return url
    }

    static func readIcon(_ url: URL) throws -> SceneDocument {
        do { return try IconFile.read(url) } catch { throw Failure(message: "\(url.lastPathComponent): could not be read (\(error.localizedDescription))") }
    }

    static func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

    static func name(of url: URL) -> String { url.deletingPathExtension().lastPathComponent }

    static func outputURL(_ path: String?, default fallback: String) -> URL {
        URL(fileURLWithPath: ((path ?? fallback) as NSString).expandingTildeInPath).standardizedFileURL
    }

    /// Whether a new .icon may go to `url`: over an existing one only with --force. (That one goes to the Trash when the
    /// new one is complete, IconPackage.swift.)
    static func prepareIconOutput(_ url: URL, force: Bool) throws {
        guard url.pathExtension.lowercased() == "icon" else { throw Failure.usage("\(url.lastPathComponent): the output must end in .icon") }
        let fm = FileManager.default
        guard force || !fm.fileExists(atPath: url.path) else { throw Failure(message: "\(url.path) exists (--force moves it to the Trash first)") }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    /// Writes an icon a command made or changed, with Vitro's effects baked in anew where it has them (what that did is
    /// returned). Pictures it names that aren't there are told: the icon is written without them.
    @discardableResult
    static func writeIcon(_ doc: SceneDocument, _ out: URL, inPlace: Bool, force: Bool, _ r: Report) throws -> Residual.Report? {
        if !inPlace { try prepareIconOutput(out, force: force) }
        var baked: Residual.Report?
        let saved = try IconFile.write(doc, to: out, existing: inPlace ? .update : .trash) { package in
            if doc.bakeEffects == true { baked = try Residual.bake(doc, into: package, engine: RenderEngine()) }
        }
        if !saved.missing.isEmpty {
            r.say("missing: " + saved.missing.joined(separator: ", ") + " (the icon names \(saved.missing.count == 1 ? "it, but its file is" : "them, but their files are") gone)")
            r.json["missingAssets"] = saved.missing
            r.code = 1
        }
        for p in saved.rewritten {
            r.say(p.why == .type ? "\(p.file) saved as \(p.name): Xcode takes PNG, JPEG, HEIC and SVG files" : "\(p.file) saved upright as \(p.name): Xcode ignores its EXIF orientation")
        }
        if !saved.rewritten.isEmpty { r.json["rewrittenAssets"] = saved.rewritten.map { ["file": $0.file, "name": $0.name] } }
        return baked
    }

    /// Removes the pictures an earlier run of a command wrote into `folder`, as its list there names them, and nothing
    /// else: the folder may be anyone's. (Every PNG in it went once: `-o ~/Pictures`.)
    static func removeListed(in folder: URL, by list: String) {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(list)), let root = try? JSONSerialization.jsonObject(with: data) else { return }
        func names(_ v: Any) -> [String] {
            if let s = v as? String { return s.hasSuffix(".png") && !s.contains("/") ? [s] : [] }
            if let a = v as? [Any] { return a.flatMap(names) }
            return (v as? [String: Any])?.values.flatMap(names) ?? []
        }
        for f in Set(names(root)) { try? FileManager.default.removeItem(at: folder.appendingPathComponent(f)) }
    }

    static func makeFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    static func scratchFolder(_ name: String) throws -> URL {
        let url = scratch.appendingPathComponent(name + "-" + UUID().uuidString)
        try makeFolder(url)
        return url
    }

    /// `--appearance default,dark` or `all` (the names ictool and Icon Composer's exports use, in any case).
    static func appearances(_ value: String?, default fallback: [Appearance]) throws -> [Appearance] {
        guard let value else { return fallback }
        if value.lowercased() == "all" { return Appearance.allCases }
        return try value.split(separator: ",").map { raw in
            let k = raw.lowercased().filter { $0.isLetter }
            switch k {
            case "default", "light": return .default
            case "dark": return .dark
            case "clear", "clearlight": return .clear
            case "cleardark": return .clearDark
            case "tinted", "tintedlight", "mono": return .tinted
            case "tinteddark": return .tintedDark
            default: throw Failure.usage("unknown appearance “\(raw)” (default, dark, clear-light, clear-dark, tinted-light, tinted-dark, all)")
            }
        }
    }

    static func cliName(_ a: Appearance) -> String {
        switch a {
        case .default: "default"
        case .dark: "dark"
        case .clear: "clear-light"
        case .clearDark: "clear-dark"
        case .tinted: "tinted-light"
        case .tintedDark: "tinted-dark"
        }
    }

    /// `--platform`: the round watch icon, or the square one: iOS's or macOS's own, or the one they share. Without it, the
    /// icon's first.
    static func platform(_ value: String?, of doc: SceneDocument) throws -> Platform {
        let has = IconFile.platforms(of: doc)
        guard let value else { return has.first ?? .square }
        let wanted: [Platform]
        switch value.lowercased() {
        case "watch", "watchos": wanted = [.watch]
        case "ios", "ipados": wanted = [.iOS, .square]
        case "macos": wanted = [.macOS, .square]
        case "square": wanted = [.square, .iOS, .macOS]
        default: throw Failure.usage("unknown platform “\(value)” (ios, macos, watchos)")
        }
        if has.isEmpty { return wanted.contains(.square) ? .square : .watch }
        guard let p = wanted.first(where: has.contains) else { throw Failure(message: "the icon is not made for \(wanted[0].title)") }
        return p
    }

    /// A platform as `--platform` takes it.
    static func cliName(_ p: Platform) -> String { p == .watch ? "watchos" : p == .macOS ? "macos" : "ios" }
    /// As ictool takes it: iOS for the square icon iOS and macOS share.
    static func icName(_ p: Platform) -> String { p == .square ? "iOS" : p.title }

    /// `--tint 0.75,0.5`: where on the spectrum (0…1) and how strong (0…1), as the Tinted options.
    static func tint(_ value: String?, doc: SceneDocument) throws -> Tint {
        guard let value else { return doc.tint }
        let parts = value.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, (0...1).contains(parts[0]), (0...1).contains(parts[1]) else { throw Failure.usage("--tint takes position,strength, each 0…1") }
        return Tint(position: parts[0], strength: parts[1])
    }

    static func generation(_ value: String?) throws -> Int? {
        guard let value else { return nil }
        switch value.lowercased() {
        case "27": return 27
        case "26": return 26
        case "0", "off", "none": return 0
        default: throw Failure.usage("--generation is 27, 26 or off")
        }
    }

    /// One size, the whole canvas (a watch icon's 1088 pt around the circle, as ictool's image) at `pixels`.
    static func column(pixels: Int?, platform: Platform, doc: SceneDocument) -> ExportColumn {
        let canvas = platform == .watch ? Int(SceneDocument.watchCanvas) : Int(doc.canvasWidth)
        let px = pixels ?? canvas
        return ExportColumn(id: "cli-\(px)", section: "", title: "\(px) px", pixels: px, platform: platform, device: nil,
                            full: px == canvas, token: "\(px)px")
    }

    /// The icon as Icon Composer and the system draw it: Vitro's own effects left out.
    static func plain(_ doc: SceneDocument) throws -> SceneDocument {
        guard var p = IconSetExporter.plain(doc, in: try scratchFolder("plain")) else { throw Failure(message: "could not read the icon without Vitro's effects") }
        p.generation = doc.generation   // read back from a file, which keeps no generation (--generation was lost)
        return p
    }

    static func image(_ doc: SceneDocument, _ a: Appearance, _ c: ExportColumn, rtl: Bool, tint: Tint, engine: RenderEngine,
                      settings: ExportSettings = ExportSettings()) throws -> CGImage {
        guard let im = IconSetExporter.render(doc, a, c, rightToLeft: rtl, tint: tint, settings: settings, backdrop: nil, engine: engine) else {
            throw Failure(message: "the renderer drew nothing for \(cliName(a))")
        }
        return im
    }

    /// --no-shape, --no-rim-highlights and --no-rim-edges: what the images keep of the icon's frame (nil: all of it).
    /// Without the shape the rim goes too (IconFrame).
    static func frame(_ o: inout Options) -> IconFrame? {
        var f = IconFrame()
        f.shape = !o.flag("no-shape")
        f.rimHighlights = f.shape && !o.flag("no-rim-highlights")
        f.rimEdges = f.shape && !o.flag("no-rim-edges")
        return f.isFull ? nil : f
    }

    /// The image as a PNG holds it: 16-bit Display P3, as ictool writes. Comparisons against ictool's files use these, so
    /// both sides went through the same encoder (the renderer's own image, drawn straight into 8 bits, was tone mapped
    /// 3–4 levels darker before `Rasterizer.sdr`; it now comes within 0.05 of this).
    static func readBack(_ image: CGImage, _ url: URL) throws -> CGImage {
        try write(image, url)
        guard let im = Rasterizer.load(path: url.path) else { throw Failure(message: "could not read back \(url.lastPathComponent)") }
        return im
    }

    static func write(_ image: CGImage, _ url: URL) throws {
        try makeFolder(url.deletingLastPathComponent())
        guard Rasterizer.writePNG(image, to: url) else { throw Failure(message: "could not write \(url.path)") }
    }

    // MARK: version

    static func version(_ r: Report) {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let b = info?["CFBundleVersion"] as? String ?? "-"
        r.say("Vitro \(v) (\(b))")
        r.json["version"] = v
        r.json["build"] = b
    }

    // MARK: render

    static func render(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        let list = try appearances(o.value("appearance"), default: [.default])
        let platform = try platform(o.value("platform"), of: doc)
        let size = try o.integer("size", in: 8...4096, "--size is 8…4096 pixels")
        if let g = try generation(o.value("generation")) { doc.generation = g }
        let tint = try tint(o.value("tint"), doc: doc)
        if o.flag("plain") { doc = try plain(doc) }
        let rtl = o.flag("rtl")
        let overview = o.flag("overview")
        let name = name(of: url)
        let out = o.value("output")
        // One appearance to a .png path: that file. Otherwise a folder of `name-Appearance.png`.
        let single = list.count == 1 && !overview && out?.lowercased().hasSuffix(".png") == true
        let folder = single ? nil : outputURL(out, default: name + "-renders")
        let c = column(pixels: size, platform: platform, doc: doc)
        let engine = RenderEngine()
        var settings = ExportSettings()
        settings.frame = frame(&o)
        var files: [[String: Any]] = []
        var images: [(String, [CGImage?])] = []
        for a in list {
            let im = try image(doc, a, c, rtl: rtl, tint: tint, engine: engine, settings: settings)
            let file = single ? outputURL(out, default: "") : folder!.appendingPathComponent("\(name)-\(a.token)\(rtl ? "-RTL" : "").png")
            try write(im, file)
            files.append(["appearance": cliName(a), "path": file.path, "pixels": im.width])
            images.append((a.title, [im]))
            r.say(file.path)
        }
        if overview, let folder, let sheet = IconSetExporter.overview(rows: images, columns: ["\(c.pixels) px"]) {
            let file = folder.appendingPathComponent("\(name)-Overview.png")
            try write(sheet, file)
            r.json["overview"] = file.path
            r.say(file.path)
        }
        r.json["files"] = files
    }

    // MARK: export

    static func export(_ o: inout Options, _ r: Report) throws {
        guard let what = o.positional.first else { throw Failure.usage("export what? iconset, svg-layers, car or grid (vitro help export)") }
        if what.lowercased() == "grid" { o.positional.removeFirst(); try exportGrid(&o, r); return }
        let url = try iconURL(o.positional.dropFirst().first)
        let doc = try readIcon(url)
        let name = name(of: url)
        switch what.lowercased() {
        case "iconset", "icon-set", "set":
            let folder = outputURL(o.value("output"), default: name + " Icon Set")
            var settings = ExportSettings()
            let list = try appearances(o.value("appearance"), default: Appearance.allCases)
            settings.custom = ""
            let sizes = o.value("sizes") ?? "full"
            var px: [Int] = [], picks: [(word: String, test: (ExportColumn) -> Bool)] = []
            for word in sizes.lowercased().split(whereSeparator: { ",; ".contains($0) }).map(String.init) {
                switch word {
                case "full": picks.append((word, { $0.full }))
                case "all": picks.append((word, { !$0.id.hasPrefix("custom-") }))
                case "mac", "macos": picks.append((word, { $0.device == .mac }))
                case "ios": picks.append((word, { $0.device == .iPhone || $0.device == .iPad }))
                case "watchos", "watch": picks.append((word, { $0.device == .watch }))
                default:
                    guard let n = Int(word), (8...4096).contains(n) else { throw Failure.usage("--sizes is full, all, mac, ios, watchos or pixel sizes, such as ios,1024,300; not “\(word)”") }
                    px.append(n)
                }
            }
            if !px.isEmpty { picks.append(("", { $0.id.hasPrefix("custom-") })) }
            guard !picks.isEmpty else { throw Failure.usage("--sizes is full, all, mac, ios, watchos or pixel sizes, such as ios,1024,300") }
            settings.custom = px.map(String.init).joined(separator: ",")
            let columns = ExportColumn.all(for: doc, custom: settings.custom)
            if let none = picks.first(where: { p in !columns.contains(where: p.test) }) { throw Failure(message: "“\(name)” isn't made for \(none.word): it has no such sizes (vitro set … platforms=)") }
            settings.cells = Set(list.flatMap { a in columns.filter { c in picks.contains { $0.test(c) } }.map { ExportSettings.key(a, $0) } })
            settings.vitroEffects = !o.flag("plain")
            settings.overview = o.flag("overview")
            settings.icns = o.flag("icns")
            settings.subfolders = o.flag("subfolders")
            settings.macShadow = o.flag("mac-shadow")
            settings.frame = frame(&o)
            switch o.value("direction")?.lowercased() {
            case nil, "ltr", "left-to-right": settings.direction = .leftToRight
            case "rtl", "right-to-left": settings.direction = .rightToLeft
            case "both": settings.direction = .both
            default: throw Failure.usage("--direction is ltr, rtl or both")
            }
            if let t = o.value("tint") { settings.tint = try tint(t, doc: doc) }
            try makeFolder(folder)
            let started = Date()
            let exporter = IconSetExporter()
            var finished: String?
            exporter.run(doc, name: name, settings: settings, backdrop: nil, folder: folder) { finished = $0 }
            while finished == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            let files = written(in: folder, since: started)
            r.say(finished!)
            for f in files { r.say(f) }
            r.json["folder"] = folder.path
            r.json["message"] = finished!
            r.json["files"] = files
        case "svg-layers", "svg", "ic", "icon-composer":
            let folder = outputURL(o.value("output"), default: name + " SVG Layers")
            try makeFolder(folder)
            let n = try ICExport.write(doc, to: folder)
            let files = written(in: folder, since: .distantPast)
            r.say(n == 0 ? "no shape, text or vector layers to export (picture layers are files already): \(folder.path)"
                         : "\(plural(n, "SVG layer")) in \(folder.path)")
            for f in files { r.say(f) }
            r.json["folder"] = folder.path
            r.json["layers"] = n
            r.json["files"] = files
        case "car", "assets", "actool":
            let folder = outputURL(o.value("output"), default: name + " Compiled")
            let result = try compile(url, platform: o.value("platform") ?? "macos", into: folder)
            r.json["folder"] = folder.path
            r.json["files"] = result.files
            r.json["errors"] = result.errors
            r.json["warnings"] = result.warnings
            for f in result.files { r.say(f) }
            for w in result.warnings { r.say("warning: " + w) }
            for e in result.errors { r.say("error: " + e) }
            if !result.errors.isEmpty || result.files.isEmpty { r.code = 1 }
        default:
            throw Failure.usage("export iconset, svg-layers, car or grid, not “\(what)”")
        }
    }

    /// Files under `folder` written since `date`, sorted.
    static func written(in folder: URL, since date: Date) -> [String] {
        let fm = FileManager.default
        var out: [String] = []
        for case let f as URL in fm.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]) ?? FileManager.DirectoryEnumerator() {
            let v = try? f.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard v?.isRegularFile == true, (v?.contentModificationDate ?? .distantPast) >= date.addingTimeInterval(-1) else { continue }
            out.append(f.path)
        }
        return out.sorted()
    }

    /// actool's compile of the icon (as Xcode builds it into an app): Assets.car (and the .icns for macOS).
    static func compile(_ icon: URL, platform: String, into folder: URL) throws -> (files: [String], errors: [String], warnings: [String]) {
        let target: [String]
        switch platform.lowercased() {
        case "macos", "macosx", "mac": target = ["--platform", "macosx"]
        case "ios", "iphoneos", "iphone", "ipados": target = ["--platform", "iphoneos", "--target-device", "iphone", "--target-device", "ipad"]
        case "watchos", "watch": target = ["--platform", "watchos", "--target-device", "watch"]
        default: throw Failure.usage("--platform is macos, ios or watchos")
        }
        // actool names the icon after the file, which it wants to be a plain name.
        let work = try scratchFolder("actool")
        let plainName = "AppIcon"
        let source = work.appendingPathComponent(plainName + ".icon")
        try FileManager.default.copyItem(at: icon, to: source)
        let compiled = work.appendingPathComponent("out")
        try makeFolder(compiled)
        let run = SelfTest.run("/usr/bin/xcrun", ["actool", source.path, "--compile", compiled.path] + target +
                                ["--minimum-deployment-target", "26.0", "--app-icon", plainName,
                                 "--output-partial-info-plist", work.appendingPathComponent("partial.plist").path])
        let lines = run.output.split(separator: "\n").map(String.init)
        let errors = lines.filter { $0.contains("error:") }.map(actoolMessage)
        let warnings = lines.filter { $0.contains("warning:") }.map(actoolMessage)
        var files: [String] = []
        let items = (try? FileManager.default.contentsOfDirectory(at: compiled, includingPropertiesForKeys: nil)) ?? []
        if !items.isEmpty { try makeFolder(folder) }
        for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let dest = folder.appendingPathComponent(item.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: item, to: dest)
            files.append(dest.path)
        }
        if files.isEmpty && errors.isEmpty { return (files, ["actool wrote nothing (status \(run.status))"], warnings) }
        return (files, errors, warnings)
    }

    private static func actoolMessage(_ line: String) -> String {
        let s = line.replacingOccurrences(of: "AppIcon.icon", with: "the icon")
        if let r = s.range(of: "error: ") ?? s.range(of: "warning: ") { return String(s[r.upperBound...]) }
        return s
    }

    // MARK: import

    static func importIcon(_ o: inout Options, _ r: Report) throws {
        guard let first = o.positional.first else { throw Failure.usage("import what? an app, .ipa or Assets.car, or graphic, simulator, calendar, clock (vitro help import)") }
        let list = o.flag("list")
        let force = o.flag("force")
        let folder = try scratchFolder("import")
        var made: (url: URL, title: String, notes: [String])?
        switch first.lowercased() {
        case "graphic", "graphics", "system":
            let query = o.positional.dropFirst().joined(separator: " ")
            let recipes = GraphicIcons.recipes().recipes
            let found = matches(recipes, query: query, title: \.title, also: \.id)
            if list || query.isEmpty {
                listing(found.map { ($0.title, $0.id + ($0.stack.map { "  [stack " + $0 + "]" } ?? "")) }, r)
                return
            }
            let recipe = try pick(found, query: query, title: \.title, also: \.id, what: "graphic icon")
            let c = try GraphicIcons.makeIcon(recipe, in: folder)
            made = (c.result.url, recipe.title, c.result.notes)
        case "simulator", "sim":
            let runtimes = SimulatorIcons.runtimes()
            guard !runtimes.isEmpty else { throw Failure(message: "no iOS simulator runtime is installed") }
            let wanted = o.value("runtime")
            let runtime: SimRuntime
            if let wanted {
                guard let rt = runtimes.first(where: { $0.version == wanted || $0.name.localizedCaseInsensitiveContains(wanted) }) else {
                    throw Failure(message: "no runtime “\(wanted)”: \(runtimes.map(\.version).joined(separator: ", "))")
                }
                runtime = rt
            } else {
                runtime = runtimes.max { $0.version.compare($1.version, options: .numeric) == .orderedAscending }!
            }
            let query = o.positional.dropFirst().joined(separator: " ")
            let apps = SimulatorIcons.apps(in: runtime).apps + SimulatorIcons.others(in: runtime).apps
            let found = matches(apps, query: query, title: \.name, also: \.path)
            if list || query.isEmpty {
                r.say("runtime \(runtime.name) (\(runtime.version))")
                listing(found.map { ($0.name, $0.kind) }, r)
                r.json["runtime"] = runtime.version
                return
            }
            let app = try pick(found, query: query, title: \.name, also: \.path, what: "simulator icon")
            let result: IconImport.Result
            if let stack = app.stack, let catalog = app.catalog {
                result = try IconImport.makeIcon(catalog: URL(fileURLWithPath: catalog), name: stack, title: app.name, in: folder)
            } else {
                let source = try IconImport.source(for: URL(fileURLWithPath: app.path))
                let names = try IconImport.stackNames(source.catalog)
                let n = source.iconName.flatMap { names.contains($0) ? $0 : nil } ?? names.first ?? source.iconName ?? "AppIcon"
                result = try IconImport.makeIcon(catalog: source.catalog, name: n, title: app.name, in: folder, iconFile: source.iconFile, watch: source.watch)
            }
            made = (result.url, app.name, result.notes + ["The iOS \(runtime.version) system draws this icon in generation \(SimRuntime.generation(major: Int(runtime.version.split(separator: ".").first ?? "") ?? 27))."])
        case "calendar":
            var c = CalendarIconOptions()
            if let d = o.value("date") {
                let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
                guard let date = f.date(from: d) else { throw Failure.usage("--date is YYYY-MM-DD") }
                c.date = date
            }
            c.month = o.flag("month")
            if let l = o.value("language") { c.language = l; c.black = CalendarIconOptions.blackByDefault(l) }
            if o.flag("black") { c.black = true }
            if o.flag("red") { c.black = false }
            let conv = try CalendarIcon.makeIcon(c, in: folder)
            made = (conv.result.url, "Calendar", conv.result.notes)
        case "clock":
            var c = ClockIconOptions()
            if let t = o.value("time") {
                let p = t.split(separator: ":").compactMap { Int($0) }
                guard (2...3).contains(p.count), (0...23).contains(p[0]), (0...59).contains(p[1]), p.count < 3 || (0...59).contains(p[2]) else {
                    throw Failure.usage("--time is HH:MM or HH:MM:SS")
                }
                c.hour = p[0]; c.minute = p[1]; c.second = p.count > 2 ? p[2] : 0
            }
            c.secondHand = o.flag("second-hand")
            if let n = o.value("numerals") {
                guard let v = ClockIconOptions.Numerals(rawValue: n.lowercased()) else { throw Failure.usage("--numerals is latin, arabic or devanagari") }
                c.numerals = v
            }
            let conv = try ClockIcon.makeIcon(c, in: folder)
            made = (conv.result.url, "Clock", conv.result.notes)
        default:
            // A file (.app, .ipa, Assets.car), else an app on this Mac by name.
            let path = (first as NSString).expandingTildeInPath
            var url = URL(fileURLWithPath: path)
            if !FileManager.default.fileExists(atPath: url.path) {
                let query = o.positional.joined(separator: " ")
                let apps = MacApps.items().compactMap { item -> (String, String)? in if case .app(let p) = item.what { (item.title, p) } else { nil } }
                let found = matches(apps, query: query, title: \.0, also: \.1)
                if list { listing(found.map { ($0.0, $0.1) }, r); return }
                url = URL(fileURLWithPath: try pick(found, query: query, title: \.0, also: \.1, what: "app").1)
            } else if o.positional.count > 1 {
                throw Failure.usage("unexpected argument “\(o.positional[1])” (vitro help import)")
            }
            let source = try IconImport.source(for: url)
            let names = try IconImport.stackNames(source.catalog)
            if list { listing(names.map { ($0, $0 == source.iconName ? "the app's icon" : "") }, r); return }
            let stack = o.value("stack")
            if let stack, !names.contains(stack) { throw Failure(message: "no stack “\(stack)”: \(names.joined(separator: ", "))") }
            let n = stack ?? source.iconName.flatMap { names.contains($0) ? $0 : nil } ?? names.first ?? source.iconName ?? "AppIcon"
            let title = stack.map { source.title + " " + $0 } ?? source.title
            let result = try IconImport.makeIcon(catalog: source.catalog, name: n, title: title, in: folder, iconFile: source.iconFile, watch: source.watch)
            made = (result.url, title, result.notes)
        }
        guard let made else { return }
        let doc = try readIcon(made.url)
        let out = outputURL(o.value("output"), default: IconImport.safe(made.title) + ".icon")
        try writeIcon(doc, out, inPlace: false, force: force, r)
        r.say(out.path)
        for n in made.notes { r.say("note: " + n) }
        r.json["path"] = out.path
        r.json["title"] = made.title
        r.json["groups"] = doc.groups.count
        r.json["layers"] = doc.groups.reduce(0) { $0 + $1.layers.count }
        r.json["notes"] = made.notes
    }

    /// Exact title first, then titles containing the query, then other fields containing it.
    static func matches<T>(_ items: [T], query: String, title: KeyPath<T, String>, also: KeyPath<T, String>) -> [T] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return items }
        let exact = items.filter { $0[keyPath: title].compare(q, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        if !exact.isEmpty { return exact }
        let exactAlso = items.filter { $0[keyPath: also].compare(q, options: .caseInsensitive) == .orderedSame }
        if !exactAlso.isEmpty { return exactAlso }
        let inTitle = items.filter { $0[keyPath: title].localizedCaseInsensitiveContains(q) }
        if !inTitle.isEmpty { return inTitle }
        return items.filter { $0[keyPath: also].localizedCaseInsensitiveContains(q) }
    }

    /// The one item the query names. Several with one title (the same app installed twice…) may also be named by
    /// what tells them apart: `vitro import graphic com.apple.graphic-icon.accessibility`.
    static func pick<T>(_ found: [T], query: String, title: KeyPath<T, String>, also: KeyPath<T, String>, what: String) throws -> T {
        guard let one = found.first else { throw Failure(message: "no \(what) matches “\(query)” (add --list to see them)") }
        if found.count == 1 { return one }
        if let exact = found.first(where: { $0[keyPath: also].compare(query, options: .caseInsensitive) == .orderedSame }) { return exact }
        let sameTitle = Set(found.map { $0[keyPath: title] }).count == 1
        let names = found.prefix(12).map { sameTitle ? $0[keyPath: also] : $0[keyPath: title] }.joined(separator: ", ")
        throw Failure(message: "\(found.count) \(what)s match “\(query)”: \(names)\(found.count > 12 ? "…" : "") (be more exact, or --list)")
    }

    static func listing(_ rows: [(String, String)], _ r: Report) {
        for (t, d) in rows { r.say(d.isEmpty ? t : t + "  —  " + d) }
        r.json["items"] = rows.map { ["title": $0.0, "detail": $0.1] }
    }

    // MARK: info

    static func info(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        let doc = try readIcon(url)
        let summary = describe(doc, url: url)
        r.json.merge(summary) { $1 }
        let layers = summary["layerCount"] as? Int ?? 0
        r.say("\(url.lastPathComponent): \(summary["platforms"] as? String ?? ""), \(plural(doc.groups.count, "group")), \(plural(layers, "layer"))")
        if summary["bakedEffects"] as? Bool == true { r.say("Vitro's effects are baked in: a “\(Residual.groupName)” group of pictures (not listed below)") }
        if let visible = summary["visibleGroups"] as? [String: Int] {
            r.say("visible groups: " + Appearance.allCases.map { "\(cliName($0)) \(visible[cliName($0)] ?? 0)" }.joined(separator: ", "))
        }
        for g in (summary["groups"] as? [[String: Any]] ?? []).reversed() {
            r.say("group “\(g["name"] ?? "")”\(g["visible"] as? Bool == false ? " (hidden)" : ""): \(g["material"] ?? "")")
            if let v = g["vitroOnly"] as? [String], !v.isEmpty { r.say("    Vitro only: " + v.joined(separator: ", ")) }
            for l in (g["layers"] as? [[String: Any]] ?? []).reversed() {
                var line = "    layer “\(l["name"] ?? "")” \(l["kind"] ?? "")"
                if let a = l["asset"] as? String { line += " \(a)" }
                line += ", \(l["fill"] ?? "")"
                if l["glass"] as? Bool == false { line += ", glass off" }
                if l["visible"] as? Bool == false { line += ", hidden" }
                r.say(line)
                if let v = l["vitroOnly"] as? [String], !v.isEmpty { r.say("        Vitro only: " + v.joined(separator: ", ")) }
            }
        }
    }

    static func describe(_ doc: SceneDocument, url: URL) -> [String: Any] {
        var out: [String: Any] = ["path": url.path]
        out["platforms"] = IconFile.platforms(of: doc).map(\.title).joined(separator: " + ")
        out["background"] = doc.background.title
        out["mirrorAssets"] = doc.mirrorAssets == true
        out["svgDisplayP3"] = doc.svgDisplayP3 == true
        out["bakeEffects"] = doc.bakeEffects == true
        out["bakedEffects"] = !Residual.assets(in: url).isEmpty
        var visible: [String: Int] = [:]
        for a in Appearance.allCases {
            var d = doc
            d.appearance = a
            d.showCurrent()
            visible[cliName(a)] = d.groups.filter(\.visible).count
        }
        out["visibleGroups"] = visible
        var layerCount = 0
        out["groups"] = doc.groups.map { g -> [String: Any] in
            var material = [g.blendMode == .normal ? nil : g.blendMode.title,
                            g.opacity < 1 ? String(format: "opacity %.0f%%", g.opacity * 100) : nil,
                            g.individualLighting ? "individual lighting" : "combined lighting",
                            "specular \(g.specular.title.lowercased())",
                            g.blurOn ? String(format: "blur %.0f%%", g.blur * 100) : nil,
                            g.translucencyOn ? String(format: "translucency %.0f%%", g.translucency * 100) : nil,
                            g.shadow == .off ? "no shadow" : String(format: "%@ shadow %.0f%%", g.shadow.title.lowercased(), g.shadowOpacity * 100),
                            g.refractionOn ? String(format: "refraction %.0f%% / %.0f%%", g.refractionStrength * 100, g.refractionHeight * 100) : nil]
                .compactMap { $0 }.joined(separator: ", ")
            if material.isEmpty { material = "plain" }
            var vitro: [String] = []
            if (g.chromaticDispersion ?? 0) > 0 { vitro.append(String(format: "dispersion %.2f", g.chromaticDispersion!)) }
            if g.crossings != .off { vitro.append("crossings \(g.crossings.title.lowercased())") }
            if let f = g.translucencyFade, f != TranslucencyFade() { vitro.append("translucency fade") }
            if let gen = g.generation { vitro.append("generation \(gen)") }
            layerCount += g.layers.count
            return [
                "name": g.name, "visible": g.visible, "material": material, "vitroOnly": vitro,
                "layers": g.layers.map { l -> [String: Any] in
                    var o: [String: Any] = ["name": l.name, "kind": l.kind.rawValue, "visible": l.visible, "glass": l.glass,
                                            "fill": l.fill.title, "opacity": l.opacity, "blend": l.blendMode.title]
                    if l.kind == .image { o["asset"] = URL(fileURLWithPath: l.path).lastPathComponent }
                    var v: [String] = []
                    func isImage(_ s: StyleValue?) -> Bool { if case .fill(let f)? = s { f.kind == .image } else { false } }
                    let fills = [("", l.baseValue("fill"))] + (l.variants?.overrides("fill") ?? []).map { ($0.0, Optional($0.1)) }
                    let withImage = fills.filter { isImage($0.1) }.map { $0.0.isEmpty ? "all" : $0.0 }
                    if !withImage.isEmpty { v.append("image fill (\(withImage.joined(separator: ", ")); saved into the artwork)") }
                    func isMultiStop(_ s: StyleValue?) -> Bool { if case .fill(let f)? = s { f.isMultiStop } else { false } }
                    let withStops = fills.filter { isMultiStop($0.1) }.map { $0.0.isEmpty ? "all" : $0.0 }
                    if !withStops.isEmpty {
                        v.append("gradient Icon Composer cannot hold (\(withStops.joined(separator: ", ")); saved into the artwork)")
                    }
                    if l.ring != nil { v.append("concentric ring (saved as SVG)") }
                    if l.grid != nil { v.append("blueprint grid (saved as SVG)") }
                    if l.highlight != nil { v.append("edge highlight (saved as SVG)") }
                    if l.intersection != nil { v.append("intersection (saved as SVG)") }
                    if l.kind == .shape || l.kind == .text { v.append("\(l.kind.rawValue) (saved as " + (l.fill.needsArtwork ? "the filled artwork)" : "SVG)")) }
                    if let link = l.link {   // LinkedFiles.swift
                        let state = !FileManager.default.fileExists(atPath: link.file) ? "missing"
                            : LinkedFiles.stamp(ofFile: link.file) != link.stamp ? "changed since: vitro refresh" : "up to date"
                        v.append("follows \(link.title) (\(state))")
                        o["link"] = ["file": link.file, "part": link.part.map { $0 as Any } ?? NSNull(), "state": state] as [String: Any]
                    }
                    if l.rotates {
                        let a = LayerRotation.normalized(l.rotation ?? 0)
                        let st = LayerRotation.stretch(l), stretched = LayerRotation.stretched(l)
                        let what = [stretched ? String(format: "stretched %g × %g", st.width, st.height) : nil, l.flipped == true ? "flipped" : nil,
                                    abs(a) > 1e-6 ? String(format: "rotated %g°", a) : nil].compactMap { $0 }
                        v.append(what.joined(separator: " and ") + " (saved as the artwork " + (abs(a) > 1e-6 ? "rotated" : l.flipped == true ? "flipped" : "stretched") + ")")
                        if abs(a) > 1e-6 { o["rotation"] = a }
                        if l.flipped == true { o["flipped"] = true }
                        if stretched { o["stretch"] = [st.width, st.height] }
                    }
                    o["vitroOnly"] = v
                    return o
                },
            ]
        }
        out["layerCount"] = layerCount
        return out
    }

    // MARK: check

    struct Problem {
        enum Severity: String { case error, warning, info }
        var severity: Severity
        var code: String
        var message: String
        var fix: String?
        var json: [String: Any] { ["severity": severity.rawValue, "code": code, "message": message, "fix": fix as Any? ?? NSNull()] }
    }

    static func check(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        let doc = try readIcon(url)
        let strict = o.flag("strict")
        var problems = structureProblems(doc, url: url)
        // Vitro's own effects: what Icon Composer and the system would not draw (measured, small). Not measured for an
        // icon without a "vitro" key, which is all Icon Composer's: four renders for nothing, and 144 s and 9 GB for one
        // with 61 layers of a 30000-element SVG (a render of it takes ictool 32 s and 5 GB).
        let effects = hasVitroKeys(url) ? try effectsDifference(doc) : (max: 0, share: 0)
        let baked = !Residual.assets(in: url).isEmpty
        if effects.max >= 3 {
            let note = baked ? ", so they are baked into the file (the “\(Residual.groupName)” group; vitro verify compares it with Icon Composer)"
                : doc.bakeEffects == true ? "; Vitro bakes them in when it saves the icon" : ""
            problems.append(Problem(severity: baked ? .info : .warning, code: "vitro-effects",
                                    message: String(format: "Vitro's own effects change %.1f%% of the icon (up to %d levels); Icon Composer and the system do not draw them",
                                                    effects.share * 100, effects.max) + note,
                                    fix: baked ? nil : "vitro bake (adds them to the icon as a group of pictures)"))
        } else if baked {
            problems.append(Problem(severity: .info, code: "stale-bake",
                                    message: "the file has a “\(Residual.groupName)” group, but Vitro's own effects no longer change the icon",
                                    fix: "vitro bake again, or remove the group"))
        }
        let errors = problems.filter { $0.severity == .error }.count
        let warnings = problems.filter { $0.severity == .warning }.count
        r.json["path"] = url.path
        r.json["problems"] = problems.map(\.json)
        r.json["errors"] = errors
        r.json["warnings"] = warnings
        if problems.isEmpty { r.say("\(url.lastPathComponent): no problems") }
        for p in problems { r.say("\(p.severity.rawValue): \(p.message)" + (p.fix.map { "  (fix: \($0))" } ?? "")) }
        if errors > 0 || (strict && warnings > 0) { r.code = 1 }
    }

    /// What check finds without rendering: too many groups, missing or soft pictures, SVG strokes.
    static func structureProblems(_ doc: SceneDocument, url: URL) -> [Problem] {
        var problems: [Problem] = []
        let fm = FileManager.default
        let platforms = IconFile.platforms(of: doc)

        // Groups Xcode takes: at most four shown in any one appearance (actool counts them in icon.json).
        if let root = try? JSONSerialization.jsonObject(with: Data(contentsOf: url.appendingPathComponent("icon.json"))) as? [String: Any] {
            let groups = root["groups"] as? [[String: Any]] ?? []   // a baked “Vitro Effects” group counts too
            let n = Residual.visibleGroups(groups)
            if n > 4 {
                problems.append(Problem(severity: .error, code: "too-many-groups",
                                        message: "\(n) groups are shown; Xcode (actool) takes at most 4 in any appearance",
                                        fix: "vitro fit-groups"))
            }
            // A layer with an image per appearance that has none somewhere (LayerImages.swift).
            for g in groups {
                let group = LayerImages.visible(g)
                for l in g["layers"] as? [[String: Any]] ?? [] {
                    guard let images = LayerImages(l) else { continue }
                    let gaps = images.gaps(on: platforms, visible: zip(group, LayerImages.visible(l)).map { $0 && $1 })
                    guard !gaps.isEmpty else { continue }
                    problems.append(Problem(severity: .error, code: "missing-image",
                                            message: "layer “\(l["name"] as? String ?? images.files[0])” in “\(g["name"] as? String ?? "Group")” has no image in \(LayerImages.title(of: gaps)); Xcode needs one in every appearance",
                                            fix: "vitro fix files"))
                }
            }
        }
        // iOS's and macOS's own values in an icon whose iOS and macOS share one design (`Styled.unsharedValues`).
        if IconFile.squares(of: doc) == .shared {
            func leftovers<M: Styled>(_ m: M, _ what: String) {
                let u = m.unsharedValues()
                guard !u.isEmpty else { return }
                let platforms = [Platform.iOS, .macOS].filter { p in u.contains { $0.platforms.contains(p) } }
                problems.append(Problem(severity: .warning, code: "platform-leftovers",
                                        message: "\(what) has \(platforms.map(\.title).joined(separator: " and ")) values (\(u.map(\.key).joined(separator: ", "))) that the app’s icon uses, not the shared ones Icon Composer shows",
                                        fix: "vitro set --platform \(platforms.map { $0 == .iOS ? "ios" : "macos" }.joined(separator: "|")) --unset KEY, or squares=unique to show them"))
            }
            leftovers(doc, "the background")
            for g in doc.groups {
                leftovers(g, "group “\(g.name)”")
                for l in g.layers { leftovers(l, "layer “\(l.name)” in “\(g.name)”") }
            }
        }
        for name in doc.groups.flatMap({ [$0.name] + $0.layers.map(\.name) }) where name.count > IconFile.longestName {
            problems.append(Problem(severity: .error, code: "long-name", message: "Xcode takes names of at most \(IconFile.longestName) characters; “\(name.prefix(40))…” has \(name.count)",
                                    fix: "vitro fix files"))
        }
        for g in doc.groups {
            if g.layers.isEmpty { problems.append(Problem(severity: .info, code: "empty-group", message: "group “\(g.name)” has no layers")) }
            for l in g.layers where l.kind == .image {
                let where_ = "layer “\(l.name)” in “\(g.name)”"
                guard !l.path.isEmpty else {
                    let shown = LayerImages.places.contains { (platforms.isEmpty || platforms.contains($0.platform)) && g.showing($0.chain).visible && l.isVisible($0) }
                    problems.append(Problem(severity: shown ? .error : .info, code: "missing-asset", message: "\(where_) names no image" + (shown ? "" : "; it is hidden everywhere")))
                    continue
                }
                guard fm.fileExists(atPath: l.path) else {
                    problems.append(Problem(severity: .error, code: "missing-asset", message: "\(where_): \(URL(fileURLWithPath: l.path).lastPathComponent) is missing"))
                    continue
                }
                if l.path.lowercased().hasSuffix(".svg") {
                    let loops = SVGLoops.report(path: l.path)
                    if loops.loops {
                        problems.append(Problem(severity: .error, code: "svg-loops",
                                                message: "\(where_): " + (loops.uses == 1 ? "a <use> element of the SVG shows itself in a loop (Vitro leaves it out)"
                                                                                         : "\(loops.uses) <use> elements of the SVG show themselves in a loop (Vitro leaves them out)")
                                                    + "; Icon Composer and Xcode can’t read the file"))
                    }
                    let s = SVGStrokes.report(path: l.path)
                    if s.any {
                        var what: [String] = []
                        if s.strokes > 0 { what.append("\(s.strokes) unfilled stroke\(s.strokes == 1 ? "" : "s")") }
                        if s.hidden > 0 { what.append("\(s.hidden) invisible shape\(s.hidden == 1 ? "" : "s")") }
                        problems.append(Problem(severity: .warning, code: "svg-strokes",
                                                message: "\(where_): iOS 26 draws the SVG's " + what.joined(separator: " and ") + " filled",
                                                fix: "vitro fix strokes"))
                    }
                } else if l.scale > 1.01 {
                    problems.append(Problem(severity: .warning, code: "upscaled-image",
                                            message: String(format: "%@: the picture is drawn at %.2f× its pixels, so it is soft", where_, l.scale),
                                            fix: "use a larger picture, or an SVG"))
                }
            }
        }
        // Files Xcode can't use, or draws otherwise than Icon Composer (`IconPicture`).
        for (name, layer) in namedAssets(url).sorted(by: { $0.key < $1.key }) {
            let path = url.appendingPathComponent("Assets").appendingPathComponent(name).path
            guard fm.fileExists(atPath: path) else { continue }
            let what = "layer “\(layer)”: Xcode "
            if name.hasPrefix(".") || name.unicodeScalars.count > 250 {
                problems.append(Problem(severity: .error, code: "asset-name", message: what + (name.hasPrefix(".") ? "refuses \(name), as its name starts with a dot"
                                                                                                : "refuses \(name.prefix(40))…, as its name is longer than 250 characters"),
                                        fix: "vitro fix files"))
            }
            switch IconPicture.problem(path) {
            case .type?:
                problems.append(Problem(severity: .error, code: "asset-type", message: what + "refuses \(name); it takes PNG, JPEG, HEIC and SVG files",
                                        fix: IconPicture.rewritten(path) == nil ? nil : "vitro fix files"))
            case .turned?:
                problems.append(Problem(severity: .warning, code: "asset-orientation",
                                        message: what + "ignores the EXIF orientation of \(name), so the app’s icon doesn’t show it upright",
                                        fix: "vitro fix files"))
            case nil: break
            }
        }
        // What Vitro draws itself (text, shapes) it reads from its own settings; Icon Composer needs the file.
        for name in missingAssets(url) where !problems.contains(where: { $0.code == "missing-asset" && $0.message.contains(name) }) {
            problems.append(Problem(severity: .error, code: "missing-asset", message: "\(name) is missing"))
        }
        return problems
    }

    /// The images icon.json names, each with the first layer that shows it.
    private static func namedAssets(_ url: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("icon.json")),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        for l in (root["groups"] as? [[String: Any]] ?? []).flatMap({ $0["layers"] as? [[String: Any]] ?? [] }) {
            for name in IconFile.imageNames(l) where out[name] == nil { out[name] = l["name"] as? String ?? name }
        }
        return out
    }

    /// The images icon.json names that aren't in Assets.
    static func missingAssets(_ url: URL) -> [String] {
        namedAssets(url).keys.sorted().filter { !FileManager.default.fileExists(atPath: url.appendingPathComponent("Assets").appendingPathComponent($0).path) }
    }

    /// Whether the .icon at `url` holds anything only Vitro reads, a "vitro" key anywhere in its icon.json. Without one
    /// Vitro reads it as Icon Composer does (`IconFile.read(_:plain:)` the same either way). True when it can't tell.
    static func hasVitroKeys(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("icon.json")),
              let root = try? JSONSerialization.jsonObject(with: data) else { return true }
        func has(_ v: Any) -> Bool {
            if let d = v as? [String: Any] { return d["vitro"] != nil || d.values.contains(where: has) }
            return (v as? [Any])?.contains(where: has) ?? false
        }
        return has(root)
    }

    /// How far the icon with Vitro's effects is from the plain one, Default and Dark at 256 px: the largest difference
    /// in 8-bit levels and the share of pixels more than 8 levels apart.
    static func effectsDifference(_ doc: SceneDocument) throws -> (max: Int, share: Double) {
        let plainDoc = try plain(doc)
        let p = IconFile.platforms(of: doc).first ?? .square
        let c = column(pixels: 256, platform: p, doc: doc)
        let engine = RenderEngine()
        var worst = 0, share = 0.0
        let work = try scratchFolder("check")
        for a in [Appearance.default, .dark] {
            let x = try readBack(try image(doc, a, c, rtl: false, tint: doc.tint, engine: engine), work.appendingPathComponent("\(a.token).png"))
            let y = try readBack(try image(plainDoc, a, c, rtl: false, tint: doc.tint, engine: engine), work.appendingPathComponent("\(a.token)-plain.png"))
            let l = SelfTest.levels(x, y, size: 256, inset: 0)
            worst = max(worst, l.max)
            share = max(share, l.over8)
        }
        return (worst, share)
    }

    // MARK: fix

    static func fix(_ o: inout Options, _ r: Report) throws {
        guard let what = o.positional.first else { throw Failure.usage("fix what? strokes or files (vitro help fix)") }
        let files = ["files", "file"].contains(what.lowercased())
        guard files || ["strokes", "stroke", "svg"].contains(what.lowercased()) else { throw Failure.usage("fix strokes or files, not “\(what)”") }
        let url = try iconURL(o.positional.dropFirst().first)
        var doc = try readIcon(url)
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: " Fixed", force: o.flag("force"))
        if files {   // every save does it (`IconPicture`, `AssetNames`)
            guard structureProblems(doc, url: url).contains(where: { $0.fix == "vitro fix files" }) else { r.say("nothing to fix"); r.json["path"] = NSNull(); return }
            return try writeEdited(doc, out, inPlace: inPlace, force: o.flag("force"), r)
        }
        var changed: [[String: Any]] = []
        for gi in doc.groups.indices {
            for li in doc.groups[gi].layers.indices where doc.groups[gi].layers[li].kind == .image {
                let l = doc.groups[gi].layers[li]
                guard l.path.lowercased().hasSuffix(".svg") else { continue }
                let s = SVGStrokes.report(path: l.path)
                guard s.any, let new = SVGStrokes.convert(path: l.path) else { continue }
                doc.groups[gi].layers[li].path = new.path
                changed.append(["layer": l.name, "group": doc.groups[gi].name, "strokes": s.strokes, "hidden": s.hidden, "asset": new.lastPathComponent])
                r.say("“\(l.name)”: \(s.strokes) strokes outlined, \(s.hidden) invisible shapes removed → \(new.lastPathComponent)")
            }
        }
        r.json["changed"] = changed
        guard !changed.isEmpty else { r.say("nothing to fix"); r.json["path"] = NSNull(); return }
        try writeEdited(doc, out, inPlace: inPlace, force: o.flag("force"), r)
    }

    /// Where a changed icon goes: -o, the icon itself with --in-place, else beside it with `suffix`.
    static func destination(_ output: String?, source: URL, inPlace: Bool, suffix: String, force: Bool) throws -> (URL, Bool) {
        if inPlace {
            guard output == nil else { throw Failure.usage("-o and --in-place: one or the other") }
            return (source, true)
        }
        let fallback = source.deletingLastPathComponent().appendingPathComponent(name(of: source) + suffix + ".icon").path
        let out = outputURL(output, default: fallback)
        if out == source.standardizedFileURL { return (source, true) }
        return (out, false)
    }

    // MARK: bake

    static func bake(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        let force = o.flag("force")
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: " Baked", force: force)
        doc.bakeEffects = true
        let report = try writeIcon(doc, out, inPlace: inPlace, force: force, r) ?? Residual.Report()
        r.json["path"] = out.path
        r.json["baked"] = report.baked.map(cliName)
        r.json["changed"] = Dictionary(uniqueKeysWithValues: report.changed.map { (cliName($0.key), $0.value) })
        if let p = report.problem {
            r.json["problem"] = p
            r.say("not baked: " + p)
            r.code = 1
        } else if report.baked.isEmpty {
            r.say("nothing to bake: Icon Composer draws this icon as Vitro does")
        } else {
            r.say("baked Vitro's effects for " + report.baked.map(\.title).joined(separator: " and ") + " into a group of pictures")
        }
        r.say(out.path)
    }

    // MARK: split

    /// An SVG image layer as one layer per element, shape or color (SVGSplit.swift).
    static func split(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        let force = o.flag("force")
        let by = o.value("by") ?? "elements"
        let aliases: [String: SVGSplit.Mode] = ["element": .elements, "elements": .elements, "shape": .shapes, "shapes": .shapes,
                                                "color": .colors, "colors": .colors, "colour": .colors, "colours": .colors]
        guard let mode = aliases[by.lowercased()] else { throw Failure.usage("--by elements, shapes or colors, not “\(by)”") }
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: " Split", force: force)
        let group = o.value("group")
        var candidates: [(group: String, layer: LayerModel)] = []
        for g in doc.groups where group == nil || g.name == group {
            for l in g.layers where SVGSplit.splittable(l) { candidates.append((g.name, l)) }
        }
        let wanted = o.value("layer")
        let matches = wanted.map { w in candidates.filter { $0.layer.name == w } } ?? candidates
        func list() -> String { candidates.map { "“\($0.group)” ▸ “\($0.layer.name)”" }.joined(separator: ", ") }
        guard !candidates.isEmpty else { throw Failure(message: "\(url.lastPathComponent) has no SVG image layer\(group.map { " in “\($0)”" } ?? "") to split") }
        guard let target = matches.first else { throw Failure(message: "no SVG image layer named “\(wanted ?? "")”; there are: \(list())") }
        guard matches.count == 1 else {
            throw Failure.usage(wanted == nil ? "which layer? --layer NAME (and --group NAME if names repeat): \(list())"
                                              : "more than one layer named “\(wanted!)”: add --group NAME (\(list()))")
        }
        if SVGSplit.hasGradientFill(target.layer) {
            r.say("note: the layer's fill is a gradient; each new layer's gradient spans only that layer, so the colors change")
        }
        let made: (ids: [UUID], notes: [String])
        do { made = try doc.splitLayer(target.layer.id, by: mode) } catch { throw Failure(message: error.localizedDescription) }
        let names = made.ids.compactMap { id in doc.indices(ofLayer: id).map { doc.groups[$0.group].layers[$0.layer].name } }
        r.say("“\(target.layer.name)” split \(mode.title.lowercased()) into \(plural(names.count, "layer")), bottom to top: " + names.map { "“\($0)”" }.joined(separator: ", "))
        for n in made.notes { r.say("note: " + n) }
        try writeEdited(doc, out, inPlace: inPlace, force: force, r)
        r.json["layer"] = target.layer.name
        r.json["group"] = target.group
        r.json["by"] = mode.rawValue
        r.json["layers"] = names
        r.json["notes"] = made.notes
        r.json["gradientFill"] = SVGSplit.hasGradientFill(target.layer)
    }

    // MARK: link, refresh

    static func link(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        let force = o.flag("force")
        let unlink = o.flag("unlink")
        let file = o.positional.dropFirst().first.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        if !unlink {
            guard let file else { throw Failure.usage("link to what? vitro link X.icon FILE --layer NAME") }
            guard FileManager.default.fileExists(atPath: file) else { throw Failure(message: "\(file) doesn’t exist") }
        }
        let group = o.value("group"), wanted = o.value("layer")
        var candidates: [(group: String, layer: LayerModel)] = []
        for g in doc.groups where group == nil || g.name == group {
            for l in g.layers where l.kind == .image && !l.followsOthers && (!unlink || l.link != nil) { candidates.append((g.name, l)) }
        }
        func list() -> String { candidates.map { "“\($0.group)” ▸ “\($0.layer.name)”" }.joined(separator: ", ") }
        guard !candidates.isEmpty else { throw Failure(message: "\(url.lastPathComponent) has no \(unlink ? "linked " : "")image layer\(group.map { " in “\($0)”" } ?? "")") }
        let matches = wanted.map { w in candidates.filter { $0.layer.name == w } } ?? candidates
        guard let target = matches.first else { throw Failure(message: "no \(unlink ? "linked " : "")image layer named “\(wanted ?? "")”; there are: \(list())") }
        guard matches.count == 1 else {
            throw Failure.usage(wanted == nil ? "which layer? --layer NAME (and --group NAME if names repeat): \(list())"
                                              : "more than one layer named “\(wanted!)”: add --group NAME (\(list()))")
        }
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: unlink ? " Unlinked" : " Linked", force: force)
        if unlink {
            doc.unlink(target.layer.id)
            r.say("“\(target.layer.name)” no longer follows \(target.layer.link!.title)")
        } else {
            do { try doc.link(target.layer.id, to: file!, icon: true) } catch { throw Failure(message: error.localizedDescription) }
            r.say("“\(target.layer.name)” follows \(URL(fileURLWithPath: file!).lastPathComponent)")
        }
        try writeEdited(doc, out, inPlace: inPlace, force: force, r)
        r.json["layer"] = target.layer.name
        r.json["group"] = target.group
        r.json["file"] = unlink ? NSNull() : file!
    }

    static func refresh(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        var doc = try readIcon(url)
        let force = o.flag("force")
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: " Refreshed", force: force)
        guard !doc.linkedFiles.isEmpty else { r.say("no layer follows a file"); r.json["path"] = NSNull(); return }
        let report = doc.refreshLinks()
        for line in report.lines { r.say(line) }
        r.json["updated"] = report.updated
        r.json["missingFiles"] = report.missingFiles
        r.json["missingParts"] = report.missingParts
        r.json["newParts"] = report.newParts
        r.json["unlinked"] = report.unlinked
        if !report.missingFiles.isEmpty || !report.missingParts.isEmpty { r.code = 1 }
        guard !report.updated.isEmpty || !report.unlinked.isEmpty else {
            if report.lines.isEmpty { r.say("the linked layers already show their files") }
            r.json["path"] = NSNull()
            return
        }
        try writeEdited(doc, out, inPlace: inPlace, force: force, r)
    }

    // MARK: fit-groups

    static func fitGroups(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        let force = o.flag("force")
        let dryRun = o.flag("dry-run")
        let maximum = try o.integer("max", in: 1...4, "--max is 1…4") ?? GroupFit.maximum
        let (out, inPlace) = try destination(o.value("output"), source: url, inPlace: o.flag("in-place"), suffix: " Fitted", force: force)
        let list = try appearances(o.value("appearance"), default: Appearance.allCases)
        let data = try Data(contentsOf: url.appendingPathComponent("icon.json"))
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure(message: "\(url.lastPathComponent): unreadable icon.json") }
        var plan = GroupFit.fit(root, maximum: maximum)
        r.json["before"] = plan.before
        r.json["after"] = plan.after
        r.json["merges"] = plan.merges.map { ["groups": $0.names, "material": $0.into, "reason": $0.reason] }
        r.say("\(url.lastPathComponent): \(plural(plan.before, "group")) shown" + (plan.merges.isEmpty ? ", nothing to merge" : " → \(plan.after)"))
        for m in plan.merges {
            r.say("merge " + m.names.map { "“\($0)”" }.joined(separator: " + ") + " with “\(m.into)”'s material (\(m.reason))")
        }
        if dryRun || plan.merges.isEmpty && plan.notes.isEmpty {
            for n in plan.notes { r.say("note: " + n) }
            r.json["notes"] = plan.notes
            r.json["path"] = NSNull()
            return
        }

        // Renders of the original to measure against: Icon Composer's renderer (ictool draws more than four groups), or
        // else Vitro drawing it as Icon Composer would.
        let doc = try readIcon(url)
        let platform = IconFile.platforms(of: doc).first ?? .square
        let icPlatform = icName(platform)
        let unreadable = SVGLoops.looping(in: doc)   // ictool hangs or crashes on them
        let tool = unreadable.isEmpty ? ictoolPath() : nil
        let engine = RenderEngine()
        let work = try scratchFolder("fit")
        let original = work.appendingPathComponent("original.icon")
        try FileManager.default.copyItem(at: url, to: original)
        var counter = 0
        func draw(_ icon: URL, _ a: Appearance, size: Int) throws -> CGImage {
            counter += 1
            let file = work.appendingPathComponent("r\(counter)-\(a.token).png")
            if let tool {
                SelfTest.run(tool, [icon.path, "--export-image", "--output-file", file.path, "--platform", icPlatform, "--rendition", a.token,
                                    "--width", String(size), "--height", String(size), "--scale", "1"])
                guard let im = Rasterizer.load(path: file.path) else { throw Failure(message: "ictool drew nothing for \(cliName(a))") }
                return im
            }
            let d = try plain(try readIcon(icon))
            return try readBack(try image(d, a, column(pixels: size, platform: platform, doc: d), rtl: false, tint: d.tint, engine: engine), file)
        }

        try GroupFit.refine(&plan, root: root, source: original, work: work, platform: platform, draw: draw)
        for n in plan.notes { r.say("note: " + n) }
        r.json["notes"] = plan.notes

        if !inPlace { try prepareIconOutput(out, force: force) }
        try GroupFit.write(url, to: out, result: plan)
        r.say(out.path)
        r.json["path"] = out.path

        // How close it stays, each appearance against the original.
        let size = 512
        var rows: [[String: Any]] = []
        for a in list {
            let l = SelfTest.levels(try draw(original, a, size: size), try draw(out, a, size: size), size: size, rendition: a.token)
            rows.append(["appearance": cliName(a), "mean": l.mean, "max": l.max, "over8": l.over8])
            r.say(String(format: "%@: %.2f levels mean, %.1f%% of pixels over 8 (%d max)", cliName(a), l.mean, l.over8 * 100, l.max))
        }
        r.json["renderer"] = tool == nil ? "vitro" : "ictool"
        r.json["differences"] = rows
        if tool == nil { r.say(unreadable.isEmpty ? "(compared with Vitro's renders: ictool not found)" : "(compared with Vitro's renders: " + ictoolCannotRead(unreadable) + ")") }
        let compiled = try compile(out, platform: cliName(platform), into: try scratchFolder("fit-car"))
        r.say(compiled.errors.isEmpty ? "actool: compiles" : "actool: " + compiled.errors.joined(separator: "; "))
        r.json["actool"] = ["ok": compiled.errors.isEmpty, "errors": compiled.errors, "warnings": compiled.warnings]
        if !compiled.errors.isEmpty { r.code = 1 }
    }

    // MARK: verify

    static func verify(_ o: inout Options, _ r: Report) throws {
        let url = try iconURL(o.positional.first)
        let doc = try readIcon(url)
        let list = try appearances(o.value("appearance"), default: Appearance.allCases)
        let platformName = o.value("platform")?.lowercased()
        let platform = try platform(platformName, of: doc)
        let size = try o.integer("size", in: 8...4096, "--size is 8…4096 pixels") ?? 1024
        let keepFolder = o.value("output").map { outputURL($0, default: "") }
        if let keepFolder { try makeFolder(keepFolder) }
        var problems = 0

        // 1. Xcode takes it.
        // (iOS and macOS draw the square icon they share alike: the one asked for.)
        let mac = platform == .macOS || platform == .square && platformName?.hasPrefix("mac") == true
        let compilePlatform = mac ? "macos" : cliName(platform)
        let compiled = try compile(url, platform: compilePlatform, into: try scratchFolder("verify-car"))
        r.json["actool"] = ["platform": compilePlatform, "ok": compiled.errors.isEmpty, "errors": compiled.errors, "warnings": compiled.warnings]
        r.say(compiled.errors.isEmpty ? "actool (\(compilePlatform)): compiles" : "actool (\(compilePlatform)): fails")
        for e in compiled.errors { r.say("  error: " + e) }
        for w in compiled.warnings { r.say("  warning: " + w) }
        if !compiled.errors.isEmpty { problems += 1 }

        // 2. Icon Composer's renderer (ictool) against Vitro's, without and with Vitro's effects.
        let unreadable = SVGLoops.looping(in: doc)
        if !unreadable.isEmpty { problems += 1 }
        guard unreadable.isEmpty, let ictool = ictoolPath() else {
            r.say(unreadable.isEmpty ? "ictool not found (Xcode's Icon Composer): renders not compared" : ictoolCannotRead(unreadable) + ": renders not compared")
            r.json["renders"] = NSNull()
            if problems > 0 { r.code = 1 }
            return
        }
        let plainDoc = try plain(doc)
        let baked = !Residual.assets(in: url).isEmpty
        let c = column(pixels: size, platform: platform, doc: doc)
        let engine = RenderEngine()
        let icPlatform = mac ? "macOS" : icName(platform)
        let work = try scratchFolder("verify")
        var rows: [[String: Any]] = []
        for a in list {
            let icURL = (keepFolder ?? work).appendingPathComponent("\(name(of: url))-\(a.token)-ictool.png")
            try? FileManager.default.removeItem(at: icURL)
            SelfTest.run(ictool, [url.path, "--export-image", "--output-file", icURL.path, "--platform", icPlatform, "--rendition", a.token,
                                  "--width", String(size), "--height", String(size), "--scale", "1"])
            guard let ic = Rasterizer.load(path: icURL.path) else { r.say("\(cliName(a)): ictool drew nothing"); problems += 1; continue }
            // Compared as written (16-bit Display P3 PNG, as ictool's): see readBack.
            let folder = keepFolder ?? work
            let mine = try readBack(try image(plainDoc, a, c, rtl: false, tint: doc.tint, engine: engine),
                                    folder.appendingPathComponent("\(name(of: url))-\(a.token)-vitro.png"))
            let full = try readBack(try image(doc, a, c, rtl: false, tint: doc.tint, engine: engine),
                                    folder.appendingPathComponent("\(name(of: url))-\(a.token)-vitro-effects.png"))
            let same = SelfTest.levels(mine, ic, size: size, rendition: a.token)
            let effects = SelfTest.levels(full, ic, size: size, rendition: a.token)
            let changes = SelfTest.levels(full, mine, size: size, rendition: a.token).over8 > 0.001   // Vitro's effects show here
            // ictool draws the file: a baked group in it holds Vitro's effects, so then it should match Vitro with them.
            let expected = baked && changes ? effects : same
            let off = expected.over8 > 0.02 || expected.mean > 4
            rows.append(["appearance": cliName(a), "matches": !off, "baked": baked && changes,
                         "vitroVsIctool": ["mean": same.mean, "max": same.max, "over8": same.over8],
                         "withEffectsVsIctool": ["mean": effects.mean, "max": effects.max, "over8": effects.over8]])
            var line = String(format: "%@: %@ %.2f levels mean, %.1f%% of pixels over 8", cliName(a),
                              baked && changes ? "Vitro (effects baked in) and ictool" : "Vitro and ictool", expected.mean, expected.over8 * 100)
            if off { line += "  ← differ" }
            if changes && !baked { line += String(format: "; Vitro's own effects change %.1f%% more (the system leaves them out unless baked: vitro bake)", max(0, effects.over8 - same.over8) * 100) }
            r.say(line)
            if off { problems += 1 }
        }
        if platformName == nil, platform == .iOS, IconFile.platforms(of: doc).contains(.macOS) {
            r.say("(iOS's design; the icon has one of its own for macOS: --platform macos)")
        }
        r.json["renders"] = rows
        r.json["size"] = size
        if let keepFolder { r.json["folder"] = keepFolder.path }
        if problems > 0 { r.code = 1 }
    }

    /// Icon Composer's command-line renderer, in the selected Xcode (or an Icon Composer installed on its own).
    /// Why ictool isn't run on an icon with SVGs whose `<use>` elements loop (`SVGLoops`): it hangs or crashes on them.
    static func ictoolCannotRead(_ files: [String]) -> String {
        "ictool can’t read " + files.joined(separator: ", ") + " (<use> elements in a loop)"
    }

    static func ictoolPath() -> String? {
        var candidates: [String] = []
        let dev = SelfTest.run("/usr/bin/xcode-select", ["-p"]).output.trimmingCharacters(in: .whitespacesAndNewlines)
        if !dev.isEmpty { candidates.append((dev as NSString).deletingLastPathComponent + "/Applications/Icon Composer.app/Contents/Executables/ictool") }
        candidates += [SelfTest.ictool, "/Applications/Icon Composer.app/Contents/Executables/ictool"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

// MARK: - Help

enum Help {
    static let overview = """
    vitro: Vitro's icon tools on the command line (Icon Composer .icon files).

    Commands:
      new      an .icon from SVG and picture files: groups, background, platforms
      set      change an icon's, group's or layer's values (--list shows them), for every appearance or one
      add      put SVG and picture files into an icon, in a group or a new one
      remove   take layers or groups out
      move     reorder layers or groups, move layers to another or a new group
      duplicate  copy layers or groups in place
      merge    SVG layers of one group into one SVG layer (the reverse of split)
      replace  another file in an image layer, in every appearance or only in Dark or Mono
      align    layers to the canvas, to each other, or together to the canvas
      distribute  even gaps between layers
      flip     layers or whole groups, left to right or top to bottom
      rotate   layers or whole groups, by any angle
      fit-grid  a layer, a group or all artwork scaled to one of the icon grid's squares or circles
      highlight  a group on top that draws only the edges of other layers, and follows them
      intersect  a layer where two layers overlap, which follows them
      draw     a shape, text, concentric ring or blueprint grid as a layer (vitro set changes it later)
      combine  layers of one group united, subtracted, intersected, excluded or divided
      outline  text layers into shapes
      crossings  which stroke goes over at each crossing of a group, one by one or woven
      render   draw the icon in appearances, at a size, to PNG
      export   iconset (PNG sizes, .icns) · svg-layers (for Icon Composer) · car (actool's Assets.car) · grid (blueprint grid SVG)
      passes   the render split into layered PNGs for Pixelmator Pro (body, shadows, dark edges, highlights)
      maps     each glass group's height, direction, shape and edge blur, as the renderer computes them
      refraction  where each refracting glass group takes what it shows: offsets and a bent grid, measured
      patch    layers for crossings a group cannot show, from its Vitro crossings or a reference (Apple's way)
      import   an app, .ipa or Assets.car; system graphic icons; simulator icons; Calendar and Clock
      info     what the icon holds: platforms, groups, layers, materials, Vitro-only features
      check    problems: too many groups, missing assets, SVG strokes iOS 26 fills, soft pictures, Vitro's effects
      fix      strokes: SVG strokes to outlines, invisible shapes removed · files: pictures and names Xcode can't use
      bake     Vitro's own effects saved into the icon as a group of pictures
      verify   compiles with actool and compares Vitro's renders with Icon Composer's (ictool)
      fit-groups  merges neighbouring groups until 4 are shown, as Xcode requires
      split    an SVG image layer as one layer per element, shape or color
      link     an image layer follows a file drawn elsewhere (or --unlink)
      refresh  linked layers show their files again
      skill    install the app-icons agent skill that ships with Vitro
      doctor   checks the private renderer and Xcode's tools still behave (run after macOS or Xcode updates)
      version  Vitro's version

    Every command takes --json (one JSON object on stdout). `vitro help <command>` for its options.
    Exit status: 0 done, 1 problems found (check, verify, a failed bake, or an icon written without a missing image), 2 usage, 3 failure.
    Appearances: default, dark, clear-light, clear-dark, tinted-light, tinted-dark, or all.
    """

    static func text(for topic: String?) -> String {
        switch topic {
        case "new": return """
            vitro new X.icon [--group [NAME=]FILE[,FILE…]]… [--background FILL] [--platform ios,macos,watchos]
                      [--squares shared|unique] [--vector | --link] [--force]
              An icon from artwork (-o X.icon works too). Each --group is a group, top to bottom, and its files are its
              layers, top to bottom; named after the first file unless NAME= is given. Files are copied into the icon and
              drawn at their own size, centered, as Icon Composer adds them. Without --group: an empty icon.
              --background  a fill as in vitro set (default automatic: System Light)
              --platform    default all three; --squares unique lets iOS and macOS differ
              --vector      each SVG as Vitro vector layers, one per element (Insert ▸ Image…), not one image layer
              --link        the layers follow their files (vitro refresh)
            Prints the groups and layers with the numbers vitro set takes, and what vitro check finds without rendering.
            """
        case "set": return """
            vitro set X.icon [--group G] [--layer L] KEY=VALUE… [--appearance dark|mono] [--platform watchos|ios|macos]
                      [-o out.icon | --in-place] [--force] [--dry-run]
            vitro set X.icon [--group G] [--layer L] --unset KEY [--appearance dark|mono] [--platform watchos|ios|macos]
            vitro set X.icon [--group G] [--layer L] --list
              Changes the icon itself, a group (--group) or a layer (--layer). G and L are names or numbers from the top
              (0 first); --layer "Group/Layer" names both. Keys are icon.json's:
                icon    fill (the background), platforms=ios,macos,watchos, squares=shared|unique, mirror-assets, svg-display-p3,
                        bake-effects
                group   name, opacity, blend-mode, lighting=individual|combined, specular=on|off|inside|outside,
                        blur-material, translucency, refractivity=STRENGTH[,DEPTH], shadow=neutral|chromatic[:OPACITY],
                        hidden, position, scale, dispersion, translucency-fade, crossings=off|merge|overlap
                layer   name, opacity, blend-mode, fill, glass, hidden, position, scale, follows=off;
                        a shape, text, ring or grid also its own (vitro help draw); a shape shape=KIND; vector art size
              Amounts are 0…1 or 50%; blur-material, translucency, refractivity and shadow also take off, switches on or
              off. position is X,Y in points from the center of the 1024 pt canvas, y down.
              fill is automatic, none, system-light, system-dark, a color (#RRGGBB, #RRGGBBAA, display-p3:r,g,b,a),
              linear:TOP,BOTTOM (a ; between colors with commas; on a layer, @X0,Y0,X1,Y1 for its direction) or
              automatic-gradient:COLOR.
              Vitro's own, the same in every appearance: dispersion is 0…1 and needs refractivity; translucency-fade is
              top-to-bottom, bottom-to-top, outside-in, inside-out, uniform or follow-light, then :START,END and :CURVE
              if wanted (outside-in:0.2,0.8:ease-out; a curve is linear, ease-in, ease-out, ease-in-out or X1,Y1,X2,Y2);
              crossings is how overlapping layers meet. Icon Composer draws these once baked in (vitro bake, or
              bake-effects=on for every save). follows=off frees an edge highlight or intersection, as it is now.
              A layer's fill can also be a gradient of more colors, "linear:#F00,#0F0 40%,#00F", image:FILE (a picture
              across the canvas) or layer:Group/Layer (that layer's artwork, where it lies): saved as a picture.
              Without --appearance the value for every appearance changes; appearances with their own keep it (noted).
              --appearance dark or mono (Clear and Tinted) gives that appearance its own value, --platform watchos the
              watch, ios or macos either of them in an icon with a design for each (squares=unique); --unset drops it,
              also iOS's or macOS's own value left in a shared icon (vitro check: platform-leftovers).
              All values are checked before anything is written. --dry-run only prints the changes.
              Default output: “X Edited.icon”.
            """
        case "add": return """
            vitro add X.icon FILE… (--group G | --new-group NAME) [--above X | --below X | --front | --back]
                      [--vector | --link] [-o out.icon | --in-place] [--force] [--dry-run]
              Puts files into an icon as layers, in the order given, top to bottom, sized as vitro new does (--vector,
              --link: see vitro help new). They go to the top of the group, or where --above or --below a layer of it,
              --front or --back says. --new-group makes a group for them, on top of the others unless placed
              (--above and --below then name a group). Default output: “X Edited.icon”.
            """
        case "remove": return """
            vitro remove X.icon --layer L… | --group G… [-o out.icon | --in-place] [--force] [--dry-run]
              Takes layers or whole groups out. A group left empty stays, as in Icon Composer. Layers that followed a
              removed one (edge highlights, intersections, image fills) are listed.
              G and L are names or numbers from the top, or --layer "Group/Layer", as in vitro set; repeat them for
              several. Numbers count in the icon as it was. Default output: “X Edited.icon”.
            """
        case "move": return """
            vitro move X.icon --layer L… [--to G | --new-group NAME] [--front | --back | --forward | --backward | --above X | --below X]
            vitro move X.icon --group G… --front | --back | --forward | --backward | --above X | --below X
                      [-o out.icon | --in-place] [--force] [--dry-run]
              Reorders layers in their group, or moves them to another (--to; to its top unless placed). Several keep
              their order and end up together. --new-group puts them in a new group with the settings of the group the
              topmost came from, just above it unless placed. --group moves whole groups.
              Layers keep their position values: when the new group has another position or scale they are drawn
              elsewhere, and the output says by how much. Default output: “X Edited.icon”.
            """
        case "duplicate": return """
            vitro duplicate X.icon --layer L… | --group G… [--name NAME] [-o out.icon | --in-place] [--force] [--dry-run]
              A copy of each, just above its original and exactly over it, named “NAME copy” unless --name is given.
              In a copied group, edge highlights, intersections and image fills follow the copied layers.
              Default output: “X Edited.icon”.
            """
        case "merge": return """
            vitro merge X.icon --layer L --layer L… | --group G [--name NAME] [-o out.icon | --in-place] [--force] [--dry-run]
              Two or more SVG layers of one group (or, with --group, all of it) become one SVG image layer where the
              topmost was: the reverse of vitro split. Shapes, text and vector layers can be merged too, bitmaps can't.
              One layer has one fill: layers with the same fill keep it; otherwise solid fills are written into the
              artwork, and gradient or image fills are lost. What is lost is listed. Default output: “X Edited.icon”.
            """
        case "replace": return """
            vitro replace X.icon FILE --layer L [--appearance dark|mono] [-o out.icon | --in-place] [--force] [--dry-run]
              Shows another SVG or picture in an image layer, which keeps its place, scale and style. With --appearance
              only Dark, or only Mono (Clear and Tinted), shows it: icon.json has one image for a layer, so a copy
              named “L (Dark)” is added above, shown only there, and L is hidden there. Replace that copy's image to
              change it again. L as in vitro set (--group G where names repeat). Default output: “X Edited.icon”.
            """
        case "align": return """
            vitro align X.icon [left|center|right] [top|middle|bottom] --layer L… | --group G… [--to canvas | --together]
                        [-o out.icon | --in-place] [--force] [--dry-run]
              Lines layers up by what they draw, not by their files' pages. One layer aligns to the canvas, several
              (or a group's) to each other; --to canvas aligns each to the canvas, and --together moves them all as one
              piece, so vitro align X.icon center middle --group G --together centers a whole group's artwork.
              An appearance with a position of its own keeps it. Default output: “X Edited.icon”.
            """
        case "distribute": return """
            vitro distribute X.icon horizontal|vertical --layer L… | --group G [--by space|centers]
                             [-o out.icon | --in-place] [--force] [--dry-run]
              Spreads three or more layers evenly between the first and the last, which stay: with even gaps, or with
              --by centers even steps from center to center. Default output: “X Edited.icon”.
            """
        case "flip": return """
            vitro flip X.icon horizontal|vertical --layer L… [--together] | --group G… [-o out.icon | --in-place] [--force] [--dry-run]
              Mirrors layers left to right (horizontal) or top to bottom: each about its own center, or with --together
              as one piece; a group always as one piece. Icon Composer can't flip a layer, so the flipped artwork is
              written into the icon; Vitro keeps the original beside it. Default output: “X Edited.icon”.
            """
        case "rotate": return """
            vitro rotate X.icon DEGREES --layer L… [--together] | --group G… [-o out.icon | --in-place] [--force] [--dry-run]
            vitro rotate X.icon --to DEGREES --layer L…
              Turns layers clockwise (a negative angle: counterclockwise), each about its own center, or with --together
              as one piece; a group always as one piece. --to sets the angle instead of adding to it (0: upright).
              Icon Composer can't rotate a layer, so the turned artwork is written into the icon; Vitro keeps the
              original beside it. Default output: “X Edited.icon”.
            """
        case "fit-grid": return """
            vitro fit-grid X.icon TARGET [--layer L | --group G] [--keep-center] [--longest-side]
                           [--ring-edge inside|center|outside] [-o out.icon | --in-place] [--force] [--dry-run]
              Scales a layer, a group's artwork or (neither given) all that Default shows, evenly, until it is as big as
              TARGET, and centers it on the icon grid: canvas, square:768, square:512, square:256, circle:820,
              circle:512 or circle:204. In a square the longest side is the square's; in a circle all of the artwork
              lies inside, or with --longest-side its longest side is the diameter. --keep-center scales it where it is.
              A concentric ring (--layer) keeps its thickness and moves in or out, its outer edge on the line
              (--ring-edge center: its middle, outside: its inner edge). Default output: “X Edited.icon”.
            """
        case "highlight": return """
            vitro highlight X.icon [--layer L… | --group G…] [--each] [--only-edge] [--name NAME]
                            [-o out.icon | --in-place] [--force] [--dry-run]
              Adds a group on top, “Edge Highlight” (or --name), of invisible glass that draws only its edge over the
              layers named (default: all that are shown), and follows them when they move or change. One outline around
              all of them, or with --each one per layer. --only-edge turns off the specular highlight of the layers' own
              groups, so that the edge is drawn once. vitro set … follows=off frees it. Default output: “X Edited.icon”.
            """
        case "intersect": return """
            vitro intersect X.icon --layer A --layer B [--name NAME] [-o out.icon | --in-place] [--force] [--dry-run]
              Adds a layer where the two overlap, just above the lower one in its group: white, without glass, and
              following both. Give it a fill, opacity or blend mode with vitro set; follows=off frees it. Layers are
              named as in vitro set (--group G where both are in one group).
              Default output: “X Edited.icon”.
            """
        case "draw": return """
            vitro draw X.icon KIND [KEY=VALUE…] (--group G | --new-group NAME) [--above X | --below X | --front | --back]
                       [--name NAME] [-o out.icon | --in-place] [--force] [--dry-run]
              Adds a layer as Vitro's Insert menu does, centered, 420 pt across, placed in the group as vitro add does.
              KINDs and what each has of its own; vitro set changes the same keys later, for every appearance:
                rectangle     size, corner, continuous=on (Apple's corners)
                ellipse       size
                polygon       size, corner, sides=3…60
                star          size, corner, points=3…60, inner=0.05…0.95 (the inner corners' distance from the center)
                superellipse  size, exponent=2…20 (2 is an ellipse, about 5 an app icon)
                text          text (\\n starts a line), font, weight (a font's own faces for other than the system's),
                              font-size, italic, underline, strikethrough, tracking (of the size: 0.02 or 2%),
                              line-height, align=left|center|right
                ring          distance (in from the icon's edge) and thickness, corners=concentric|equal-gap,
                              min-corner, edge=rounded-square|circle
                grid          line-width, edge
              size is 420x300, or one number for the regular shape that wide or high. Lengths are points of the 1024 pt
              canvas. The other layer keys of vitro set work too (fill, opacity, position…); a ring or grid always lies
              on the icon's edge and has no position. Other paths: write an SVG and vitro add it.
              Default output: “X Edited.icon”.
            """
        case "combine": return """
            vitro combine X.icon union|subtract|intersect|exclude|divide --layer L --layer L… | --group G [--name NAME]
                          [-o out.icon | --in-place] [--force] [--dry-run]
              Makes one shape of two or more layers of a group (with --group alone, all of them). The bottom one is worked
              on and gives its style; subtract takes the others out of it. divide cuts them into the pieces their outlines
              make, a layer each. Layers that follow others, and bitmaps without an outline, can't be combined. To keep
              the layers and have their overlap follow them: vitro intersect. Default output: “X Edited.icon”.
            """
        case "outline": return """
            vitro outline X.icon --layer L… | --group G… [-o out.icon | --in-place] [--force] [--dry-run]
              Turns text layers (in a group, all of them) into shapes of the same look and style, which need no font but
              can't be edited as text. Default output: “X Edited.icon”.
            """
        case "crossings": return """
            vitro crossings X.icon [--group G] [--list]
            vitro crossings X.icon [--group G] NUMBER=normal|flipped|merged… | --weave | --reset
                            [-o out.icon | --in-place] [--force] [--dry-run]
              Lists where layers of a group with crossings=overlap cross, or sets which goes over: normal as the layers
              are stacked, flipped the other way, merged into one piece. Numbers count from the top down, then left to
              right, from 0, and change when layers move: list them again first. --weave makes every stroke go over and
              under in turn (again: the opposite way); --reset makes all normal. --group can be left out when one group
              has such crossings. Default output: “X Edited.icon”.
            """
        case "render": return """
            vitro render X.icon [-o out.png | -o folder] [options]
              --appearance LIST   default (default), a list such as default,dark, or all
              --size PX           8…4096 (default: the whole canvas, 1024; a watch icon's 1088)
              --platform P        ios, macos or watchos (default: the icon's first)
              --generation G      27 (default), 26 or off: the design generation drawn
              --plain             as Icon Composer and the system draw it, without Vitro's own effects
              --rtl               right to left (mirrored layers flipped)
              --tint POS,STR      the Tinted colour: position on the spectrum and strength, each 0…1
              --overview          also a sheet of every appearance drawn
              --no-shape          not cut to the icon shape: the whole square, background to the corners, every other
                                  glass effect kept (the rim goes with the shape)
              --no-rim-highlights cut to the icon shape without the rim's highlights
              --no-rim-edges      cut to the icon shape without the rim's dark edges
            One appearance with -o x.png writes that file; otherwise a folder (default “X-renders”) of X-Appearance.png.
            """
        case "export": return """
            vitro export iconset X.icon [-o folder] [--appearance LIST] [--sizes LIST] [--icns] [--overview]
                                        [--plain] [--direction ltr|rtl|both] [--subfolders] [--mac-shadow] [--tint POS,STR]
                                        [--no-shape | --no-rim-highlights --no-rim-edges]
              PNGs as File ▸ Export To ▸ Icon Set: --sizes is one or more of full
              (the canvas size, the default), all (with every device size Icon Composer lists), mac, ios (iPhone and
              iPad), watchos and pixel sizes: --sizes ios,300. The window's presets: App Store is --appearance default,
              Mac Set --sizes mac --appearance default, iOS Set --sizes ios --appearance default.
              --no-shape and the rim options as in vitro render (not an icon the system shows: images for elsewhere).
            vitro export svg-layers X.icon [-o folder]
              Vitro's shapes, text and vector layers as SVGs to build the icon in Icon Composer (with Notes.txt).
            vitro export car X.icon [-o folder] [--platform macos|ios|watchos]
              Compiles the icon with Xcode's actool, as an app build does: Assets.car (and AppIcon.icns for macOS).
            vitro export grid [-o file.svg] [--platform ios|macos|watchos] [--color #RRGGBB] [--line-width 9.4]
                              [--rim-inset 6] [--rim-inset-diagonal 1.6] [--rim-width 4.6] [--rim-thinning 1]
                              [--bend-start 43] [--bend-reach 77] [--line-handle 34] [--rim-handle 45]
              Vitro's blueprint grid as one filled SVG on the icon's page (1024 pt; watchOS 1088): the middle cross, the
              lines at 256 and 768 and four closed corner cells whose rim follows the icon's edge, made from these
              values (default “Blueprint Grid.svg”). Insert ▸ Blueprint Grid adds the same grid as a layer.
            """
        case "passes": return """
            vitro passes X.icon [-o folder] [--appearance A] [--size 1024] [--platform ios|macos|watchos] [--plain]
                         [--generation 27|26|off] [--tint POS,STR] [--pixelmator] [--maps]
              The render split into layered PNGs (16-bit Display P3, the whole canvas, straight alpha) that stack back to
              it with Pixelmator Pro's blend modes: the background, then per group from the bottom its body, drop shadow,
              cast shadow and dark edges (Multiply) and highlights (Linear Dodge), and a correction layer. Also 00
              Reference (the render), layers.json and README.txt. The icon inside its shape's square, without the rim or
              outer shadow; one appearance at a time (default: default). --plain: without Vitro's own effects.
              --pixelmator stacks them in Pixelmator Pro (opened in the background; nothing saved). --maps adds each
              group's glass maps (vitro maps) in a Maps subfolder, and with --pixelmator as a hidden group “Maps”.
              Default folder: “X Passes” (“X-dark Passes” for dark…).
            """
        case "maps": return """
            vitro maps X.icon [-o folder] [--size 1024] [--platform ios|macos|watchos] [--generation 27|26]
                      [--appearance default]
              What the renderer computes for each glass group before it draws, read off the GPU in a process of its
              own: per group, bottom to top, “height” (16-bit grey, 0.5 on the shape's edge, higher inside),
              “direction” (16-bit RGB, into the shape: R x, G y down, 0.5 none), “shape” (where the height reaches 0.5)
              and “edge blur” (the softened edge the chromatic shadow is coloured through), plus maps.json and
              README.txt. Each is the whole canvas at --size (default 1024). The maps are the same in every appearance;
              --appearance only picks which groups show. Drawn as Icon Composer draws the icon (without Vitro's own
              effects). Default folder: “X Maps”. Run vitro doctor after a macOS update before trusting them.
            """
        case "refraction": return """
            vitro refraction X.icon [-o folder] [--size 512] [--platform ios|macos|watchos] [--generation 27|26]
                             [--appearance default]
              How each glass group with Refraction on bends what is behind it, measured on the renderer's output (each
              group alone over black, white and grey coordinate-coded backdrops): per group, bottom to top, “refraction”
              (16-bit RGB, the whole canvas: R = 0.5 + x / 512, G = 0.5 + y / 512, the offset in canvas points from
              each pixel to where the glass takes what it shows there, y down; B how much of what is behind shows),
              plus “Refraction grid.png” (the icon with a grid as each group's glass shows it, drawn where it bends,
              its lines the icon's colours inverted, or black or white where that would not stand out)
              and refraction.json. Six renders a refracting group and three for the icon, about 10 ms each at 512 px
              (Game Center's four groups: 0.6 s in all). Only where the group's glass is, inside the icon's shape.
              Drawn as Icon Composer draws the icon (without Vitro's own effects). Generation 26 hardly refracts.
              Default folder: “X Refraction”.
            """
        case "doctor": return """
            vitro doctor
              Checks what passes, maps, patch and verify rely on: the IconRendering private framework, the GPU, ictool
              and actool, and on a test icon (default, dark, clear light) that its passes stack back within a level,
              Vitro's render matches ictool's inside the icon and vitro maps finds its glass maps where the disc is. Run it after a macOS or Xcode update. Exit 1 when a
              required check fails; ictool, actool and Pixelmator Pro are reported but optional.
            """
        case "patch": return """
            vitro patch X.icon [--upper GROUP] [--keep-reference] [--bake] [--spot x,y…] [--exclude x,y,r…] [--lift x,y…]
                        [--radius R] [--feather F] [--lift-radius L] [--name junction-shadow] [-o out.icon] [--force]
            vitro patch X.icon --ref R.icon --upper NAME [--upper dark:NAME] [--ref-upper NAME] [--ref-upper dark:NAME]
                        --spot x,y [--spot x,y…] [--exclude x,y,r…] [--radius 28] [--feather 12] [--group 0]
                        [--lift x,y…] [--lift-radius 80] [--name junction-shadow] [-o out.icon] [--force]
              For a stroke that passes under a stroke of its own group, where the fused glass shows no shadow.
              Without --ref, from the icon's Vitro crossings (Overlap, flipped or woven as wanted): it makes a
              reference version with the pieces over at each crossing in a group of their own above, so the crossing
              has the system's shadow, and places spots on the lower stroke on both sides of each crossing, leaves
              out the reference's piece ends and lightens each crossing; what --spot, --exclude and --lift give is
              added, and the sizes scale with the stroke unless given. It prints what it used; --keep-reference keeps
              the reference as “X Crossings Reference.icon”. --upper names the group when several have crossings.
              --bake: where Vitro draws the crossings (Default, and Dark unless a bitmap shows there), a Hard Light
              picture of them near the crossings only, “Crossings Baked”, takes the place of that appearance's patch
              layers: closer to the crossing as Vitro draws it, without the whole bake's noise along the outlines;
              clear and tinted keep the patch layers. Needs room for one more group.
              With --ref, a reference made by hand: --upper names the upper stroke's group (or a layer in it) in X,
              --ref-upper in R (default: the same); dark:NAME when dark shows another one. --spot: the centre of each
              place lacking the shadow, on the lower stroke beside the upper one, in canvas points from the top left;
              --exclude leaves circles alone (R's stroke ends); --lift: a crossing's centre.
              Writes “X Patched.icon”: on top of --group (0 = the top), per appearance class (light, dark, clear and
              tinted) black, Multiply, Liquid Glass off layers for the shadow and for the dark edge along the upper
              stroke, and within --lift-radius of each lift point white, Plus Lighter layers for what the reference
              shows lighter (the upper stroke's own glass, and its rim apart), which black alone cannot give (little in
              clear and tinted, where the dark edges show the crossing). Each opacity is fitted by rendering and above
              0 only in its class; adjust them in Icon Composer. Vitro's Crossings are off in the result. ictool fits
              the highlights and checks the result when found.
            """
        case "import": return """
            vitro import PATH.app|PATH.ipa|Assets.car [-o out.icon] [--stack NAME] [--list] [--force]
            vitro import NAME                          an app on this Mac by name (Maps, Xcode…); --list to search
            vitro import graphic NAME [--list]          the system's graphic icons (System Settings panes, types…)
            vitro import simulator NAME [--runtime 26.5] [--list]
            vitro import calendar [--date YYYY-MM-DD] [--month] [--language ja] [--black|--red]
            vitro import clock [--time HH:MM[:SS]] [--second-hand] [--numerals latin|arabic|devanagari]
              Writes an .icon (default: the title in the current folder). Imported icons are for study and reference:
              they belong to their owners.
            """
        case "info": return """
            vitro info X.icon [--json]
              Platforms, background, groups shown per appearance, each group's material and each layer, and what only
              Vitro draws (crossings, dispersion, translucency fades…; image fills and gradients of more than two colours are saved into the artwork).
            """
        case "check": return """
            vitro check X.icon [--strict] [--json]
              Errors: more than 4 groups shown (Xcode refuses), missing assets, files and names Xcode refuses, layers with no
              image in some appearance (vitro fix files).
              Warnings: photos whose EXIF orientation Xcode ignores (vitro fix files), SVG strokes and invisible shapes
              that iOS 26 fills (vitro fix strokes), pictures drawn larger than their pixels, iOS and macOS values a
              shared icon doesn't show but Xcode builds in (vitro set removes them: see vitro help set), Vitro's own
              effects that the system does not draw (vitro bake). Exit 1 on errors (--strict: on warnings too).
            """
        case "fix": return """
            vitro fix strokes|files X.icon [-o out.icon | --in-place] [--force]
              strokes   each SVG with unfilled strokes or invisible shapes gets a copy with the strokes as filled outlines
                        and the invisible shapes removed
              files     what Xcode can't use as it is: pictures of other types than PNG, JPEG, HEIC and SVG, and photos
                        turned by their EXIF orientation, become upright PNGs; file names lose a dot they start with, and
                        layer and group names what they have over 240 characters; a layer with an image per appearance
                        gets one in every appearance, hidden where it had none (every save by Vitro does all this)
              Default output: “X Fixed.icon” beside it.
            """
        case "bake": return """
            vitro bake X.icon [-o out.icon | --in-place] [--force]
              Saves Vitro's own effects into the icon (Default and Dark) as a group of pictures, so Icon Composer, Xcode
              and the system show them. Needs room for one more group (at most 4). Default output: “X Baked.icon”.
            """
        case "verify": return """
            vitro verify X.icon [-o folder] [--appearance LIST] [--platform P] [--size PX]
              Compiles with actool and renders every appearance with ictool (Icon Composer's renderer), comparing each with
              Vitro's (8-bit levels, Display P3). -o keeps the images. Exit 1 if actool fails or a render differs (over 2% of
              pixels more than 8 levels apart, or 4 levels on average). A baked icon is compared with its effects.
            """
        case "fit-groups", "fit": return """
            vitro fit-groups X.icon [-o out.icon | --in-place] [--max N] [--dry-run] [--appearance LIST] [--force]
              Xcode takes at most 4 groups shown in any appearance. This merges neighbouring groups (the stacking stays)
              until N (default 4) are left: groups with the same material first, then groups without glass layers, then
              glass groups. Each group's opacity, blend mode, hidden and position move onto its layers; the merged group
              keeps the glassier group's material. Then it renders each appearance before and after (ictool) and compiles
              with actool. --dry-run only prints the plan. Default output: “X Fitted.icon”.
            """
        case "link": return """
            vitro link X.icon FILE --layer NAME [--group NAME] [-o out.icon | --in-place] [--force]
            vitro link X.icon --unlink --layer NAME [--group NAME] [-o out.icon | --in-place]
              The image layer shows FILE (an SVG or a picture drawn in Illustrator, Figma, Inkscape…) and follows it:
              vitro refresh, and Vitro while the icon is open, show the file again when it changes, keeping the layer's
              place, glass and fill. Split a linked SVG layer (vitro split) and each part follows its piece of the file
              by name. Saved under the layer's "vitro" key; Icon Composer shows the file as it was when last saved.
              Default output: “X Linked.icon” beside it.
            """
        case "refresh": return """
            vitro refresh X.icon [-o out.icon | --in-place] [--force]
              Each linked layer whose file changed shows it again; split parts are cut again and matched by name.
              Reports missing files, parts no longer in their file and new parts no layer shows. Exit 1 when something
              can't be followed. Default output: “X Refreshed.icon” beside it.
            """
        case "split": return """
            vitro split X.icon [--layer NAME] [--group NAME] [--by elements|shapes|colors] [-o out.icon | --in-place] [--force]
              Splits an SVG image layer into several image layers that overlay exactly where it drew, each placed and
              styled as the layer was (position, scale, fill, glass, opacity, blend mode, appearances), in its place in
              the group, the first drawn at the bottom. --by elements (default): each child of the SVG's root, a top-level
              <g> as one; shapes: each separate shape, holes kept with the shape around them; colors: the elements of
              one color together. Layers are named after the element's id or label, or the color. --layer can be left
              out when the icon has one SVG image layer. A gradient fill now spans each part on its own (noted). Default
              output: “X Split.icon”.
            """
        case "skill": return """
            vitro skill install [--dir PATH] [--force]
              Copies the app-icons agent skill (how to design, build, check and deliver app icons with Icon Composer and
              vitro) into PATH/app-icons, by default ~/.claude/skills/app-icons, with this copy's vitro path in SKILL.md.
              An earlier install by Vitro is replaced; any other folder there only with --force (moved to the Trash).
            vitro skill path
              Where the skill bundled in this copy of Vitro is.
            """
        case "version": return "vitro version: Vitro's version and build."
        default: return overview
        }
    }
}
