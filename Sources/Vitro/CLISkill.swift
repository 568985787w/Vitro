import Foundation

// `vitro skill …`: the app-icons agent skill that ships inside Vitro.app (Contents/Resources/Skills/app-icons, copied
// there by run.sh from Skills/app-icons). `install` copies it into an agent's skills folder and writes this copy's
// `vitro` path into SKILL.md; `path` prints where the bundled skill is.

extension CLI {
    static let skillName = "app-icons"
    /// The path SKILL.md names before installation; `install` replaces it with this app's launcher.
    static let skillDefaultVitro = "/Applications/Vitro.app/Contents/Resources/vitro"
    /// Written into an installed skill, so a later install knows the folder is Vitro's to replace.
    static let skillMarker = ".vitro-skill"

    static func skill(_ o: inout Options, _ r: Report) throws {
        guard let source = Bundle.main.resourceURL?.appendingPathComponent("Skills/\(skillName)"),
              FileManager.default.fileExists(atPath: source.appendingPathComponent("SKILL.md").path) else {
            throw Failure(message: "this copy of Vitro has no bundled skill (Contents/Resources/Skills/\(skillName))")
        }
        switch o.positional.first {
        case "path":
            r.say(source.path)
            r.json["path"] = source.path
        case "install":
            try installSkill(from: source, &o, r)
        default:
            throw Failure.usage("vitro skill install [--dir PATH] [--force] · vitro skill path")
        }
    }

    private static func installSkill(from source: URL, _ o: inout Options, _ r: Report) throws {
        let fm = FileManager.default
        let folder = o.value("dir").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/skills")
        let destination = folder.appendingPathComponent(skillName)
        let force = o.flag("force")
        var replaced = false
        if fm.fileExists(atPath: destination.path) {
            // Vitro's own earlier install is replaced (removed: it is only a copy); anything else only with --force, to the Trash.
            let ours = fm.fileExists(atPath: destination.appendingPathComponent(skillMarker).path)
            guard ours || force else {
                throw Failure(message: "\(destination.path) exists and was not installed by Vitro (--force moves it to the Trash first)")
            }
            if ours { try fm.removeItem(at: destination) } else { try fm.trashItem(at: destination, resultingItemURL: nil) }
            replaced = true
        }
        try makeFolder(folder)
        try fm.copyItem(at: source, to: destination)

        // This copy's launcher, so an agent finds `vitro` without it being on the PATH.
        let launcher = Bundle.main.resourceURL!.appendingPathComponent("vitro").resolvingSymlinksInPath().path
        let skillFile = destination.appendingPathComponent("SKILL.md")
        let text = try String(contentsOf: skillFile, encoding: .utf8)
        try text.replacingOccurrences(of: skillDefaultVitro, with: launcher).write(to: skillFile, atomically: true, encoding: .utf8)

        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "-"
        let marker = jsonString(["skill": skillName, "version": version, "build": build, "vitro": launcher])
        try (marker + "\n").write(to: destination.appendingPathComponent(skillMarker), atomically: true, encoding: .utf8)

        r.say("\(replaced ? "Replaced" : "Installed") the \(skillName) skill (Vitro \(version)) at \(destination.path)")
        r.say("vitro: \(launcher)")
        r.json["path"] = destination.path
        r.json["vitro"] = launcher
        r.json["replaced"] = replaced
        r.json["version"] = version
    }
}
