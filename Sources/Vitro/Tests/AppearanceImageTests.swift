import AppKit

extension SelfTest {
    /// `--appearanceimagecheck in.icon --image other.svg --appearanceimageout out.icon`: the first image layer gets
    /// `other.svg` for Dark, saved; read back, the two layers' visibility per appearance. Compare the renders with
    /// ictool (`vitro verify out.icon`). Headless.
    @MainActor static func runAppearanceImageCheck(_ input: String, image: String, output: String) {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { fails += 1 } }
        guard var doc = try? IconFile.read(URL(fileURLWithPath: input)),
              let source = doc.groups.flatMap(\.layers).first(where: { $0.kind == .image }) else { print("appearanceimagecheck: no image layer in \(input)"); exit(3) }
        guard let made = doc.replaceImage(of: source.id, in: "dark", with: image, icon: true) else { print("FAIL replace"); exit(1) }
        check(doc.replaceImage(of: made, in: "dark", with: image, icon: true) == made, "replacing again for Dark changes the Dark layer itself")
        let out = URL(fileURLWithPath: output)
        try? FileManager.default.removeItem(at: out)
        do { try IconFile.write(doc, to: out) } catch { print("FAIL write: \(error)"); exit(1) }
        guard var back = try? IconFile.read(out) else { print("FAIL read back"); exit(1) }
        let copyName = doc.groups.flatMap(\.layers).first { $0.id == made }?.name ?? ""
        print("layers: “\(source.name)” and “\(copyName)”")
        func visible(_ name: String, _ a: Appearance) -> Bool? {   // (ids are saved only when something links to them)
            back.appearance = a
            back.showCurrent()
            return back.groups.flatMap(\.layers).first { $0.name == name }?.visible
        }
        check(visible(source.name, .default) == true && visible(copyName, .default) == false, "Default: the original image")
        check(visible(source.name, .dark) == false && visible(copyName, .dark) == true, "Dark: the new image")
        check(visible(source.name, .tinted) == true && visible(copyName, .tinted) == false, "Mono: the original image")
        let json = (try? String(contentsOf: out.appendingPathComponent("icon.json"), encoding: .utf8)) ?? ""
        check(json.contains("hidden-specializations") && !json.contains("image-name-specializations"), "saved as per-appearance hidden")
        print(fails == 0 ? "all passed" : "\(fails) failed")
        exit(fails == 0 ? 0 : 1)
    }
}
