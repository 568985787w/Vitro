import AppKit

/// `--backdropmoviecheck movie [--seconds s]`: a movie as the canvas's picture backdrop, without a window. It plays
/// (`Store.backdropFrame`: each frame read on the backdrop queue, at most `backdropFrameSide` across, with its
/// IOSurface), the main thread stays free meanwhile, and choosing a picture again stops it and no late movie frame
/// replaces the picture. The backdrop settings are the app's own (UserDefaults): put back as they were at the end.
extension SelfTest {
    @MainActor static func runBackdropMovieCheck(_ movie: String) {
        let defaults = UserDefaults.standard
        let savedKind = defaults.string(forKey: "backdropKind"), savedPath = defaults.string(forKey: "backdropPath")
        defer {
            defaults.set(savedKind, forKey: "backdropKind")
            defaults.set(savedPath, forKey: "backdropPath")
            print("backdropmoviecheck: backdrop settings put back (\(savedKind ?? "none"), \(savedPath.map { ($0 as NSString).lastPathComponent } ?? "none"))")
            fflush(stdout)
        }
        var fails = 0
        func check(_ what: String, _ ok: Bool, _ detail: String = "") {
            print("\(ok ? "ok" : "FAIL") \(what)\(detail.isEmpty ? "" : ": \(detail)")")
            if !ok { fails += 1 }
        }
        let seconds = value("--seconds").flatMap(Double.init) ?? 4
        let store = Store()
        let movieURL = URL(fileURLWithPath: movie)
        store.backdropKind = .picture
        store.backdropURL = movieURL

        // Play: count the frames that become the backdrop, and the main thread's timer gaps meanwhile.
        var serials = Set<Int>(), sizes = Set<String>(), surfaces = 0
        var gaps: [Double] = []
        var last = CFAbsoluteTimeGetCurrent()
        let start = last
        var firstAt: Double?
        while CFAbsoluteTimeGetCurrent() - start < seconds {
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 120))
            let now = CFAbsoluteTimeGetCurrent()
            gaps.append((now - last) * 1000)
            last = now
            if let b = store.backdrop, b.url == movieURL, !serials.contains(b.serial) {
                serials.insert(b.serial)
                sizes.insert("\(b.image.width)×\(b.image.height)")
                if b.surface != nil { surfaces += 1 }
                if firstAt == nil { firstAt = now - start }
            }
        }
        let fps = Double(serials.count) / (seconds - (firstAt ?? seconds))
        check("the movie plays as the backdrop", serials.count > 10 && store.backdropVideo.playing,
              String(format: "%d frames, %.1f fps after the first at %.2f s", serials.count, fps, firstAt ?? -1))
        check("frames at most \(Int(Store.backdropFrameSide)) across, each with a surface",
              surfaces == serials.count && sizes.allSatisfy { s in s.split(separator: "×").compactMap { Double($0) }.allSatisfy { $0 <= Store.backdropFrameSide } },
              sizes.sorted().joined(separator: ", "))
        let sorted = gaps.sorted()
        let p95 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        check("the main thread stays free", (sorted.last ?? 0) < 50,
              String(format: "timer gaps (target 8.3 ms): p95 %.1f, max %.1f ms, %d over 33 ms", p95, sorted.last ?? 0, gaps.filter { $0 > 33 }.count))

        // A picture again: the movie stops, and no frame of it comes after.
        if let picture = savedPath.map(URL.init(fileURLWithPath:)), !BackdropPicture.isMovie(picture), FileManager.default.fileExists(atPath: picture.path) {
            store.backdropURL = picture
            let until = Date().addingTimeInterval(1)
            var replaced = false
            while Date() < until {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                if store.backdrop?.url == movieURL { replaced = true }
            }
            check("a picture again stops the movie", store.backdropVideo.path == nil && store.backdrop?.url == picture && !replaced,
                  "player \(store.backdropVideo.path == nil ? "unloaded" : "still loaded"), backdrop \(store.backdrop.map { $0.url.lastPathComponent } ?? "none")")
        }
        store.backdropURL = savedPath.map(URL.init(fileURLWithPath:))
        store.backdropKind = BackdropKind(rawValue: savedKind ?? "") ?? .solid
        print(fails == 0 ? "backdropmoviecheck: all passed" : "backdropmoviecheck: \(fails) failed")
    }
}
