import AppKit
import AVFoundation
import CoreImage
import IOSurface

/// Frames of background movies (`Fill.Kind.video`) for the render queues: the few the player showed last, posted as it
/// shows them, else read from the file at the time asked (a scene opened before it plays, exports, benches).
///
/// Measured 2026-12-04 on a 4K HEVC movie: decoding a frame is ~0.1 ms of the caller's time (hardware); covering a
/// 3840 × 2160 canvas with it in half floats through Core Image 8.6 ms, 1920 × 1080 2.9 ms. A frame then renders as a
/// light turn does: the glass above refracts a new background.
enum VideoFrames {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var recent: [(path: String, time: Double, buffer: CVPixelBuffer)] = []   // newest last
    nonisolated(unsafe) private static var assets: [String: (asset: AVURLAsset, orientation: CGImagePropertyOrientation)] = [:]
    nonisolated(unsafe) private static var surfaces: [(image: CGImage, surface: IOSurface)] = []   // last 2 half-float frames
    nonisolated(unsafe) static let context = CIContext(options: [.workingColorSpace: Rasterizer.extendedSRGB, .cacheIntermediates: false])

    /// The IOSurface backing a `VideoFrames.image` half-float frame, if still recent (lets `RenderEngine.surface`
    /// hand it straight to Core Animation and `GlassPixels` read it with zero copy).
    static func surface(of image: CGImage) -> IOSurface? {
        lock.lock()
        defer { lock.unlock() }
        return surfaces.last { $0.image === image }?.surface
    }

    /// The player showed `buffer` at `time` (seconds) of `path`.
    static func post(_ path: String, time: Double, buffer: CVPixelBuffer) {
        lock.lock()
        defer { lock.unlock() }
        recent.removeAll { $0.path == path && $0.time == time }
        recent.append((path, time, buffer))
        if recent.count > 8 { recent.removeFirst(recent.count - 8) }   // (two players: the scene's and the backdrop's)
    }

    static func forget(_ path: String) {
        lock.lock()
        defer { lock.unlock() }
        recent.removeAll { $0.path == path }
        surfaces.removeAll()
    }

    /// The frame at `time` (nil: the one the player showed last, else the first) covering `size` pixels as a picture
    /// background does: scaled to fill, centred. RGBA half floats, premultiplied, extended sRGB. nil: not a movie.
    /// `area`: only that part of the frame (pixels, y down, within `size`): the canvas zoomed in renders what it shows.
    static func image(_ path: String, time: Double?, size: CGSize, area: CGRect? = nil) -> CGImage? {
        guard size.width >= 1, size.height >= 1, var frame = source(path, time) else { return nil }
        let e = frame.extent
        let part = area.map { $0.integral.intersection(CGRect(origin: .zero, size: size)) }.flatMap { $0.isEmpty ? nil : $0 }
        let w = Int(part?.width ?? size.width), h = Int(part?.height ?? size.height)
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        if e.minX != 0 || e.minY != 0 || e.width != size.width || e.height != size.height {
            let k = max(size.width / e.width, size.height / e.height)
            if e.minX != 0 || e.minY != 0 {
                frame = frame.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY), highQualityDownsample: false)
            }
            if abs(k - 1) > 1e-6 {
                frame = frame.transformed(by: CGAffineTransform(scaleX: k, y: k), highQualityDownsample: k < 1)
            }
            let tx = (size.width - e.width * k) / 2, ty = (size.height - e.height * k) / 2
            if abs(tx) > 1e-6 || abs(ty) > 1e-6 {
                frame = frame.transformed(by: CGAffineTransform(translationX: tx, y: ty))
            }
        }
        // A part: moved to the origin (Core Image draws `bounds` where it lies; its y runs up, the part's rows from the bottom).
        if let part { frame = frame.transformed(by: CGAffineTransform(translationX: -part.minX, y: part.maxY - size.height)) }
        // Rendered directly into a half-float IOSurface tagged extended sRGB, with a CGImage reading the same memory:
        // Core Image writes straight into unified memory without a staging copy, Core Animation can display the surface
        // as-is (for bare-movie frames) with zero copy, and GlassPixels reads its base address directly.
        if let surface = IOSurface(properties: [.width: w, .height: h, .bytesPerElement: 8,
                                                .pixelFormat: kCVPixelFormatType_64RGBAHalf]) {
            if let tag = Rasterizer.extendedSRGB.copyPropertyList() { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, tag) }
            context.render(frame, to: surface, bounds: bounds, colorSpace: Rasterizer.extendedSRGB)
            surface.lock(options: .readOnly, seed: nil)
            let held = Unmanaged.passRetained(surface)
            if let provider = CGDataProvider(dataInfo: held.toOpaque(), data: surface.baseAddress, size: surface.bytesPerRow * h,
                                             releaseData: { info, _, _ in
                                                 let s = Unmanaged<IOSurface>.fromOpaque(info!).takeRetainedValue()
                                                 s.unlock(options: .readOnly, seed: nil)
                                             }),
               let image = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: surface.bytesPerRow,
                                   space: Rasterizer.extendedSRGB,
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
                lock.lock()
                surfaces.append((image, surface))
                if surfaces.count > 2 { surfaces.removeFirst(surfaces.count - 2) }
                lock.unlock()
                return image
            } else {
                held.release()
                surface.unlock(options: .readOnly, seed: nil)
            }
        }
        let rowBytes = w * 8
        guard let data = CFDataCreateMutable(nil, rowBytes * h) else { return nil }
        CFDataSetLength(data, rowBytes * h)
        context.render(frame, toBitmap: CFDataGetMutableBytePtr(data), rowBytes: rowBytes, bounds: bounds,
                       format: .RGBAh, colorSpace: Rasterizer.extendedSRGB)
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: rowBytes, space: Rasterizer.extendedSRGB,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// The frame at `time` as a picture backdrop's (`Store.backdropVideo`): 8-bit BGRA sRGB, opaque, the movie's own
    /// size down to `maxSide` pixels a side, rendered once into an IOSurface tagged sRGB, with a CGImage reading the
    /// same memory (the canvas cuts pieces of it for the live tile and draws it into the view's backdrop). Layers show
    /// the surface: a new CGImage as a layer's contents was colour-matched to the screen on the main thread at every
    /// frame (about two thirds of it while a 3072-pixel movie played behind Clear glass, 2026-12-04); an IOSurface is
    /// matched on the GPU. Each frame has a surface of its own, never written again: the CGImage keeps it locked for
    /// reading while it lives.
    static func picture(_ path: String, time: Double?, maxSide: CGFloat) -> (image: CGImage, surface: IOSurface)? {
        guard var frame = source(path, time) else { return nil }
        let e = frame.extent
        guard e.width >= 1, e.height >= 1 else { return nil }
        let k = min(1, maxSide / max(e.width, e.height))
        if e.minX != 0 || e.minY != 0 {
            frame = frame.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY), highQualityDownsample: false)
        }
        if k < 1 { frame = frame.transformed(by: CGAffineTransform(scaleX: k, y: k), highQualityDownsample: true) }
        let w = max(1, Int((e.width * k).rounded())), h = max(1, Int((e.height * k).rounded()))
        guard let surface = IOSurface(properties: [.width: w, .height: h, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA])
        else { return nil }
        if let tag = Rasterizer.sRGB.copyPropertyList() { IOSurfaceSetValue(surface, "IOSurfaceColorSpace" as CFString, tag) }
        context.render(frame, to: surface, bounds: CGRect(x: 0, y: 0, width: w, height: h), colorSpace: Rasterizer.sRGB)
        surface.lock(options: .readOnly, seed: nil)
        let held = Unmanaged.passRetained(surface)
        guard let provider = CGDataProvider(dataInfo: held.toOpaque(), data: surface.baseAddress, size: surface.bytesPerRow * h,
                                            releaseData: { info, _, _ in
                                                let s = Unmanaged<IOSurface>.fromOpaque(info!).takeRetainedValue()
                                                s.unlock(options: .readOnly, seed: nil)
                                            }) else {
            held.release()
            surface.unlock(options: .readOnly, seed: nil)
            return nil
        }
        guard let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: surface.bytesPerRow,
                                  space: Rasterizer.sRGB, bitmapInfo: CGBitmapInfo(rawValue: Rasterizer.bgra), provider: provider,
                                  decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }   // (the provider unlocks and lets go of the surface)
        return (image, surface)
    }

    /// The movie's first frame, small, for a chooser's tile.
    static func thumbnail(_ path: String, maxSide: CGFloat) -> CGImage? {
        guard let (asset, _) = movie(path) else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxSide, height: maxSide)
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var made: CGImage?
        generator.generateCGImageAsynchronously(for: .zero) { image, _, _ in
            made = image
            done.signal()
        }
        done.wait()
        return made
    }

    /// The movie's frame upright, as decoded (not scaled).
    private static func source(_ path: String, _ time: Double?) -> CIImage? {
        guard let (asset, orientation) = movie(path) else { return nil }
        lock.lock()
        let known = recent.last { $0.path == path && (time == nil || abs($0.time - time!) < 1e-4) }
        lock.unlock()
        if let known { return CIImage(cvPixelBuffer: known.buffer).oriented(orientation) }
        // Not shown by the player: read from the file, exactly at that time (the generator applies the orientation).
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var made: CGImage?
        generator.generateCGImageAsynchronously(for: CMTime(seconds: time ?? 0, preferredTimescale: 600)) { image, _, _ in
            made = image
            done.signal()
        }
        done.wait()
        return made.map { CIImage(cgImage: $0) }
    }

    /// The file as a movie with pictures, and how its frames stand (a phone's portrait movie is stored on its side).
    static func movie(_ path: String) -> (AVURLAsset, CGImagePropertyOrientation)? {
        lock.lock()
        if let known = assets[path] { lock.unlock(); return known }
        lock.unlock()
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var transform: CGAffineTransform?
        Task.detached {
            if let track = try? await asset.loadTracks(withMediaType: .video).first {
                transform = (try? await track.load(.preferredTransform)) ?? .identity
            }
            done.signal()
        }
        done.wait()
        guard let t = transform else { return nil }
        let orientation: CGImagePropertyOrientation =
            t.a == 0 && t.b == 1 && t.c == -1 && t.d == 0 ? .right
            : t.a == 0 && t.b == -1 && t.c == 1 && t.d == 0 ? .left
            : t.a == -1 && t.d == -1 ? .down : .up
        lock.lock()
        defer { lock.unlock() }
        assets[path] = (asset, orientation)
        return (asset, orientation)
    }
}

/// The canvas background's movie playing: muted, looping, its frames posted to `VideoFrames` and rendered as they come
/// (the render queue draws the latest only, so frames the renderer cannot keep up with are skipped). Each frame renders
/// at the screen's resolution, or half with Reduce While Dragging, as anything changing does; pausing renders the
/// frame shown at the render scale. Pauses while Vitro is in the background and goes on when it comes back.
final class BackgroundVideo: ObservableObject {
    /// Observed by the canvas's bar (`VideoControls`): `time` is published about 8 times a second while playing (the
    /// scrubber glides between).
    @Published private(set) var playing = false { didSet { if playing != oldValue { stateChanged?() } } }
    @Published private(set) var time = 0.0
    @Published private(set) var duration = 0.0
    @Published private(set) var path: String? { didSet { if path != oldValue { stateChanged?() } } }
    /// Playing or paused, a movie or none: the menus' Play/Pause (the Store's `CommandState`).
    var stateChanged: (() -> Void)?
    /// The time of the frame the canvas shows (the render copy's `Fill.videoTime`), exact.
    private(set) var frameTime = 0.0
    /// One frame's time (the video track's nominal rate; 1/30 until known): what Next and Previous Frame move by.
    private(set) var frameDuration = 1.0 / 30
    /// Where to start once the movie's length is known (`load(_:at:)`).
    private var startAt: Double?

    /// A new frame to show (the Store renders).
    var frameChanged: (() -> Void)?

    private var player: AVPlayer?
    private var output: AVPlayerItemVideoOutput?
    private var ticker: Timer?
    private var observers: [NSObjectProtocol] = []
    private var pausedInBackground = false
    private var lastPublished = 0.0

    init() {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.playing else { return }
                    self.pause()
                    self.pausedInBackground = true
                }
            },
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.pausedInBackground else { return }
                    self.pausedInBackground = false
                    self.play()
                }
            },
        ]
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// Shows `path` (nil: no movie), from its first frame (or the one at `start` seconds: where a saved scene was left),
    /// paused unless `play`.
    func load(_ path: String?, play: Bool = false, at start: Double? = nil) {
        guard path != self.path else { if play { self.play() }; return }
        stop()
        if let old = self.path { VideoFrames.forget(old) }
        self.path = path
        frameTime = 0
        time = 0
        duration = 0
        frameDuration = 1.0 / 30
        startAt = start.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        guard let path, FileManager.default.fileExists(atPath: path) else { return }
        let item = AVPlayerItem(url: URL(fileURLWithPath: path))
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()])
        output.suppressesPlayerRendering = true
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.actionAtItemEnd = .none
        player.preventsDisplaySleepDuringVideoPlayback = false
        self.player = player
        self.output = output
        observers.append(NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self, weak item] _ in
            MainActor.assumeIsolated {
                guard let self, let item, item === self.player?.currentItem else { return }
                self.player?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)   // loop
            }
        })
        Task { @MainActor [weak self] in
            let seconds = (try? await item.asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
            let track = try? await item.asset.loadTracks(withMediaType: .video).first
            let rate = (try? await track?.load(.nominalFrameRate)) ?? 0
            guard let self, self.path == path else { return }
            self.duration = seconds.isFinite ? seconds : 0
            if rate > 0, rate.isFinite { self.frameDuration = 1 / Double(rate) }
            if let start = self.startAt {
                self.startAt = nil
                self.seek(start)
            }
        }
        if play { self.play() }
    }

    func play() {
        guard let player, !playing else { return }
        pausedInBackground = false
        if duration > 0, time >= duration - 0.01 { player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) }
        player.play()
        playing = true
        startTicking()
    }

    func pause() {
        guard let player, playing else { return }
        player.pause()
        playing = false
        pausedInBackground = false
        // The frame shown stays: rendered again at the render scale (the Store's still frame after a change).
        tick()
        stopTickingSoon()
    }

    func toggle() { playing ? pause() : play() }

    /// Next (`by` > 0) or Previous Frame: paused, `by` frames on from the one shown, within the movie. A key held down
    /// goes on from the frame last asked for, not the one shown (the seek before it may not have landed yet).
    func step(by frames: Int) {
        guard player != nil, duration > 0 else { return }
        pause()
        let base = seeking ? time : frameTime
        let last = max(Int((duration / frameDuration).rounded(.up)) - 1, 0)
        let index = min(max(Int((base / frameDuration).rounded()) + frames, 0), last)
        // A little past the frame's start: an exact seek to its time may land on the frame before (rounding).
        seek((Double(index) + 0.25) * frameDuration)
    }

    /// Go to Beginning (or End: the last frame), playing or not.
    func jump(toEnd: Bool) {
        guard player != nil else { return }
        if toEnd {
            guard duration > 0 else { return }
            pause()
            seek(max(duration - frameDuration * 0.75, 0))
        } else {
            seek(0)
        }
    }

    /// Scrubbing: shows the frame at `seconds` exactly, playing or not. While a seek is on its way the newest time
    /// asked waits for it, so a fast drag does not pile up seeks the decoder never finishes (each exact seek decodes
    /// from the key frame before it).
    func seek(_ seconds: Double) {
        guard player != nil else { return }
        let t = min(max(seconds, 0), max(duration, 0))
        time = t
        startTicking()
        if seeking { waitingSeek = t } else { seekNow(t) }
    }

    private var seeking = false
    private var waitingSeek: Double?

    private func seekNow(_ t: Double) {
        guard let player else { seeking = false; return }
        seeking = true
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.tick()
                if let next = self.waitingSeek {
                    self.waitingSeek = nil
                    self.seekNow(next)
                } else {
                    self.seeking = false
                    if !self.playing { self.stopTickingSoon() }
                }
            }
        }
    }

    private func stop() {
        player?.pause()
        player = nil
        output = nil
        seeking = false
        waitingSeek = nil
        playing = false
        pausedInBackground = false
        ticker?.invalidate()
        ticker = nil
    }

    /// Asks the output for frames: every screen refresh while playing, for a moment after a pause or a seek (the frame
    /// it lands on arrives a little later).
    private func startTicking() {
        stopTicking?.cancel()
        stopTicking = nil
        guard ticker == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private var stopTicking: DispatchWorkItem?
    private func stopTickingSoon() {
        stopTicking?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.playing else { return }
            self.ticker?.invalidate()
            self.ticker = nil
        }
        stopTicking = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func tick() {
        guard let output, let player, let path else { return }
        let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: itemTime) else { return }
        var shown = CMTime.invalid
        guard let buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: &shown) else { return }
        let seconds = shown.isValid ? CMTimeGetSeconds(shown) : CMTimeGetSeconds(player.currentTime())
        VideoFrames.post(path, time: seconds, buffer: buffer)
        frameTime = seconds
        let now = CACurrentMediaTime()
        if !playing || now - lastPublished > 0.12 { time = seconds; lastPublished = now }
        frameChanged?()
    }
}
