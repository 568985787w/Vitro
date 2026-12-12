import Foundation

extension SelfTest {
    /// `--clioptionscheck in.icon --clioptionsout folder`: each `vitro` command given an option it does not take, a flag
    /// with a value or an argument too many exits 2 and writes nothing; and `CLI.accepted` agrees with the help.
    /// Runs the commands in processes of their own, on a copy of the icon. Headless.
    @MainActor static func runCLIOptionsCheck(_ input: String, folder: String) {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { fails += 1 } }
        let fm = FileManager.default
        let work = URL(fileURLWithPath: folder).appendingPathComponent("cli-options-" + UUID().uuidString)
        defer { try? fm.removeItem(at: work) }
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            try fm.copyItem(at: URL(fileURLWithPath: input), to: work.appendingPathComponent("In.icon"))
            try Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8).write(to: work.appendingPathComponent("a.svg"))
        } catch { print("FAIL setting up: \(error.localizedDescription)"); exit(3) }

        func vitro(_ arguments: [String]) -> Int32 {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: Bundle.main.executablePath!)
            p.arguments = ["cli"] + arguments
            p.currentDirectoryURL = work
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return -1 }
            p.waitUntilExit()
            return p.terminationStatus
        }
        /// Every path in the folder with its contents.
        func snapshot() -> [String: Data] {
            var all: [String: Data] = [:]
            for path in fm.subpaths(atPath: work.path) ?? [] { all[path] = fm.contents(atPath: work.appendingPathComponent(path).path) ?? Data() }
            return all
        }

        // Command lines that would write if they ran.
        let lines: [String: [String]] = [
            "new": ["new", "out.icon"],
            "set": ["set", "In.icon", "fill=#FF0000", "--in-place"],
            "add": ["add", "In.icon", "a.svg", "--new-group", "N", "--in-place"],
            "remove": ["remove", "In.icon", "--group", "0", "--in-place"],
            "move": ["move", "In.icon", "--group", "0", "--back", "--in-place"],
            "duplicate": ["duplicate", "In.icon", "--group", "0", "--in-place"],
            "merge": ["merge", "In.icon", "--group", "0", "--in-place"],
            "replace": ["replace", "In.icon", "a.svg", "--layer", "0", "--group", "0", "--in-place"],
            "align": ["align", "In.icon", "left", "--group", "0", "--in-place"],
            "distribute": ["distribute", "In.icon", "horizontal", "--group", "0", "--in-place"],
            "flip": ["flip", "In.icon", "horizontal", "--group", "0", "--in-place"],
            "rotate": ["rotate", "In.icon", "15", "--group", "0", "--in-place"],
            "fit-grid": ["fit-grid", "In.icon", "circle:512", "--in-place"],
            "highlight": ["highlight", "In.icon", "--in-place"],
            "intersect": ["intersect", "In.icon", "--group", "0", "--layer", "0", "--layer", "1", "--in-place"],
            "draw": ["draw", "In.icon", "star", "--new-group", "N", "--in-place"],
            "combine": ["combine", "In.icon", "union", "--group", "0", "--in-place"],
            "outline": ["outline", "In.icon", "--group", "0", "--in-place"],
            "crossings": ["crossings", "In.icon", "--weave", "--in-place"],
            "render": ["render", "In.icon", "--size", "64", "-o", "out.png"],
            "export iconset": ["export", "iconset", "In.icon", "--sizes", "64", "-o", "out"],
            "export svg-layers": ["export", "svg-layers", "In.icon", "-o", "out"],
            "export car": ["export", "car", "In.icon", "-o", "out"],
            "export grid": ["export", "grid", "-o", "out.svg"],
            "passes": ["passes", "In.icon", "--size", "256", "-o", "out"],
            "maps": ["maps", "In.icon", "--size", "256", "-o", "out"],
            "refraction": ["refraction", "In.icon", "--size", "256", "-o", "out"],
            "patch": ["patch", "In.icon", "-o", "out.icon"],
            "doctor": ["doctor"],
            "import": ["import", "In.icon", "-o", "out.icon"],
            "import graphic": ["import", "graphic", "Accessibility", "-o", "out.icon"],
            "import simulator": ["import", "simulator", "Maps", "-o", "out.icon"],
            "import calendar": ["import", "calendar", "-o", "out.icon"],
            "import clock": ["import", "clock", "-o", "out.icon"],
            "info": ["info", "In.icon"],
            "check": ["check", "In.icon"],
            "fix": ["fix", "strokes", "In.icon", "--in-place"],
            "bake": ["bake", "In.icon", "--in-place"],
            "verify": ["verify", "In.icon", "-o", "out"],
            "fit-groups": ["fit-groups", "In.icon", "--max", "1", "--in-place"],
            "split": ["split", "In.icon", "--in-place"],
            "link": ["link", "In.icon", "a.svg", "--in-place"],
            "refresh": ["refresh", "In.icon", "--in-place"],
            "skill install": ["skill", "install", "--dir", "out"],
            "skill path": ["skill", "path"],
            "version": ["version"],
        ]
        check(Set(lines.keys) == Set(CLI.accepted.keys), "every command is tried")
        let before = snapshot()
        for (key, line) in lines.sorted(by: { $0.key < $1.key }) {
            let takes = CLI.accepted[key]!
            let foreign = ["dry-run", "strict"].first { !takes.options.contains($0) }!   // another command's option
            var cases = [line + ["--bogus", "x"], line + ["--bogus"], line + ["--\(foreign)"], line + ["--json=true"]]
            if let most = takes.arguments {
                let given = line.dropFirst().prefix { !$0.hasPrefix("-") }.count
                cases.append(line + Array(repeating: "extra", count: most - given + 1))
            }
            for c in cases {
                let code = vitro(c)
                let same = snapshot() == before
                check(code == 2 && same, "vitro \(c.joined(separator: " ")): exit \(code)\(same ? "" : ", files changed")")
            }
        }
        check(vitro(["export", "iconset", "In.icon", "--sizes", "nope", "-o", "out"]) == 2 && snapshot() == before, "a wrong --sizes leaves no folder")
        check(vitro(["render", "In.icon", "--size=64", "--plain", "--out=out.png"]) == 0 && fm.fileExists(atPath: work.appendingPathComponent("out.png").path),
              "a right command line still draws")

        // The help and the list name the same options.
        let internalOnly: Set<String> = ["raw"]
        for command in Set(CLI.accepted.keys.map { $0.split(separator: " ").first.map(String.init)! }).sorted() {
            let listed = CLI.accepted.filter { $0.key == command || $0.key.hasPrefix(command + " ") }.values
                .reduce(into: Set<String>()) { $0.formUnion($1.options) }.subtracting(internalOnly)
            let text = Help.text(for: command)
            let pattern = try! NSRegularExpression(pattern: "--([a-z][a-z-]*)")
            var named = Set(pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { String(text[Range($0.range(at: 1), in: text)!]) })
            if text.contains("-o ") { named.insert("output") }
            named.subtract(["json", "help"])
            check(named == listed, "help \(command) names its options" + (named == listed ? "" : ": only in the help \(named.subtracting(listed).sorted()), only in the list \(listed.subtracting(named).sorted())"))
        }
        print(fails == 0 ? "all passed" : "\(fails) failed")
        try? fm.removeItem(at: work)
        exit(fails == 0 ? 0 : 1)
    }
}
