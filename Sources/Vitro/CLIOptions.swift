import Foundation

/// What each `vitro` command takes, checked before the command runs: a mistyped or unsupported option must not be
/// reported after the command has written its files (with --in-place, over the icon itself).
/// A new option goes here, in the command and in its help; `--clioptionscheck` compares this list with the help.
extension CLI {
    struct Accepted {
        var options: Set<String>
        /// The most arguments that are not options (a subcommand's name counts); nil = any number (names with spaces).
        var arguments: Int?

        init(_ options: String = "", arguments: Int? = 1) {
            self.options = Set(options.split(separator: " ").map(String.init))
            self.arguments = arguments
        }
    }

    nonisolated private static let written = "output in-place force"
    nonisolated private static let frameOptions = "no-shape no-rim-highlights no-rim-edges"

    /// Keyed by the command, or “command subcommand”.
    nonisolated static let accepted: [String: Accepted] = [
        "new": Accepted("output group background platform squares vector link force"),
        "set": Accepted("group layer unset list appearance platform dry-run " + written, arguments: nil),
        "add": Accepted("group new-group above below front back vector link dry-run " + written, arguments: nil),
        "remove": Accepted("layer group dry-run " + written),
        "move": Accepted("layer group to new-group above below front back forward backward dry-run " + written),
        "duplicate": Accepted("layer group name dry-run " + written),
        "merge": Accepted("layer group name dry-run " + written),
        "replace": Accepted("layer group appearance dry-run " + written, arguments: 2),
        "align": Accepted("layer group to together dry-run " + written, arguments: 3),
        "distribute": Accepted("layer group by dry-run " + written, arguments: 2),
        "flip": Accepted("layer group together dry-run " + written, arguments: 2),
        "rotate": Accepted("layer group to together dry-run " + written, arguments: 2),
        "fit-grid": Accepted("layer group keep-center longest-side ring-edge dry-run " + written, arguments: 2),
        "highlight": Accepted("layer group each only-edge name dry-run " + written),
        "intersect": Accepted("layer group name dry-run " + written),
        "draw": Accepted("group new-group above below front back name dry-run " + written, arguments: nil),
        "combine": Accepted("layer group name dry-run " + written, arguments: 2),
        "outline": Accepted("layer group dry-run " + written),
        "crossings": Accepted("group list weave reset dry-run " + written, arguments: nil),
        "render": Accepted("output appearance size platform generation plain rtl tint overview " + frameOptions),
        "export iconset": Accepted("output appearance sizes icns overview plain direction subfolders mac-shadow tint " + frameOptions, arguments: 2),
        "export svg-layers": Accepted("output", arguments: 2),
        "export car": Accepted("output platform", arguments: 2),
        "export grid": Accepted("output platform color line-width rim-inset rim-inset-diagonal rim-width rim-thinning bend-start bend-reach line-handle rim-handle", arguments: 2),
        "passes": Accepted("output appearance size platform plain generation tint pixelmator maps"),
        "maps": Accepted("output size platform generation appearance raw"),
        "refraction": Accepted("output size platform generation appearance raw"),
        "patch": Accepted("ref upper ref-upper spot exclude lift radius feather lift-radius group name keep-reference bake output force"),
        "doctor": Accepted(arguments: 0),
        "import": Accepted("output stack list force", arguments: nil),
        "import graphic": Accepted("output list force", arguments: nil),
        "import simulator": Accepted("output runtime list force", arguments: nil),
        "import calendar": Accepted("output date month language black red force"),
        "import clock": Accepted("output time second-hand numerals force"),
        "info": Accepted(),
        "check": Accepted("strict"),
        "fix": Accepted(written, arguments: 2),
        "bake": Accepted(written),
        "verify": Accepted("output appearance platform size"),
        "fit-groups": Accepted("max dry-run appearance " + written),
        "split": Accepted("layer group by " + written),
        "link": Accepted("layer group unlink " + written, arguments: 2),
        "refresh": Accepted(written),
        "skill install": Accepted("dir force", arguments: 2),
        "skill path": Accepted(arguments: 2),
        "version": Accepted(arguments: 0),
    ]

    /// Every option some command takes; anything else is a typo, whichever the command.
    nonisolated static let allOptions = accepted.values.reduce(into: Set(["json", "help"])) { $0.formUnion($1.options) }

    /// The `accepted` key for a command line; nil when the command or subcommand does not exist (the command says so).
    static func acceptedKey(_ command: String, _ positional: [String]) -> String? {
        let sub = positional.first?.lowercased() ?? ""
        switch command {
        case "fit": return "fit-groups"
        case "export":
            switch sub {
            case "iconset", "icon-set", "set": return "export iconset"
            case "svg-layers", "svg", "ic", "icon-composer": return "export svg-layers"
            case "car", "assets", "actool": return "export car"
            case "grid": return "export grid"
            default: return nil
            }
        case "import":
            switch sub {
            case "graphic", "graphics", "system": return "import graphic"
            case "simulator", "sim": return "import simulator"
            case "calendar", "clock": return "import " + sub
            default: return "import"
            }
        case "skill": return accepted["skill " + sub] == nil ? nil : "skill " + sub
        default: return accepted[command] == nil ? nil : command
        }
    }

    /// Throws for an option the command does not take and for arguments it would ignore. Nothing has run yet.
    static func checkArguments(_ command: String, _ options: Options) throws {
        guard let key = acceptedKey(command, options.positional), let takes = accepted[key] else { return }
        if let unknown = options.names.subtracting(takes.options).subtracting(["json", "help"]).sorted().first {
            throw Failure.usage("\(key) does not take --\(unknown == "output" ? "output (-o)" : unknown) (vitro help \(command))")
        }
        if let most = takes.arguments, options.positional.count > most {
            throw Failure.usage("unexpected argument “\(options.positional[most])” (vitro help \(command))")
        }
    }
}
