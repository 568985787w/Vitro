import AVFoundation
import AppKit
import CoreImage
import VideoToolbox

/// File ▸ Export To ▸ Video…: the scene over every frame of its background movie, as a movie of the movie's length and
/// frame times. Each frame is the PNG export's (`SystemGlassExport.render`: the whole stack, System Glass drawn in),
/// over that frame of the movie read in order from the file (`AVAssetReader`), and encoded as it comes
/// (`AVAssetWriter`, the hardware encoders) while the next one renders.
///
/// SDR: the picture's values above 1 (the glass's highlights, which an XDR display shows on the canvas) are clipped, as
/// each colour to its alpha, then 8 bits. HDR (HEVC Main 10 or ProRes, not H.264): HLG with BT.2020 primaries, the
/// picture converted by ColorSync (Core Image) as macOS shows HLG: the canvas's white (1.0) is HLG 0.75, the BT.2100
/// reference white of 203 nits, so an SDR player shows the movie as the SDR export, and an HDR one adds the highlights
/// (the renderer's, at most its headroom of 1.2 linear: HLG 0.78, far from HLG's 1000-nit top). Colours outside sRGB
/// (negative values) are kept in BT.2020's wider gamut.
///
/// iOS System Glass that the helper does not draw (not started, no answer in time) is drawn by macOS's preset of the
/// same name on the canvas for that moment; an export stops instead (`SimGlassJob.misses`), rather than mix the two.
@MainActor final class VideoExporter {
    enum Format: Int, CaseIterable {
        case hevc, h264, prores422
        var title: String {
            switch self {
            case .hevc: "HEVC"
            case .h264: "H.264"
            case .prores422: "Apple ProRes 422"
            }
        }
        var codec: AVVideoCodecType {
            switch self {
            case .hevc: .hevc
            case .h264: .h264
            case .prores422: .proRes422
            }
        }
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    let document: SceneDocument
    let moviePath: String
    let engine: RenderEngine
    let scale: Double
    let format: Format
    /// HLG, 10 bits (`format` not H.264: `problem`).
    let hdr: Bool
    let url: URL
    /// Done so far (0…1) and the frames written.
    var progress: ((Double, Int) -> Void)?
    /// The end: nil written, else why not; cancelled: no call.
    var finished: ((Error?) -> Void)?

    init(document: SceneDocument, moviePath: String, engine: RenderEngine, scale: Double, format: Format, hdr: Bool = false, url: URL) {
        self.document = document
        self.moviePath = moviePath
        self.engine = engine
        self.scale = scale
        self.format = format
        self.hdr = hdr
        self.url = url
    }

    /// The movie's pixels at `scale` (even: 4:2:0 codecs take nothing else; an odd canvas loses its last column or row).
    static func pixelSize(_ doc: SceneDocument, scale: Double) -> (Int, Int) {
        (Int(doc.previewCanvas.width * scale) & ~1, Int(doc.previewCanvas.height * scale) & ~1)
    }

    /// Why `format` cannot take `doc` at `scale` (the encoders' largest pictures), or nil.
    static func problem(_ doc: SceneDocument, scale: Double, format: Format, hdr: Bool = false) -> String? {
        let (w, h) = pixelSize(doc, scale: scale)
        let most = format == .h264 ? 4096 : 8192
        guard w >= 16, h >= 16 else { return "The canvas is too small for a movie." }
        guard !hdr || format != .h264 else { return "H.264 is exported in SDR only. Choose HEVC or Apple ProRes 422 for HDR." }
        guard max(w, h) <= most else { return "\(format.title) takes pictures up to \(most) pixels a side; this one is \(w) × \(h). Choose 1x or another format." }
        return nil
    }

    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    /// Created and started on main, then used exclusively on encodeQueue.
    /// Finish/cancel wait for both in-flight frames. Only the result crosses back to main.
    private struct WriterSession: @unchecked Sendable {
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
    }
    private var session: WriterSession?
    private let encodeQueue = DispatchQueue(label: "vitro.videoexport.encode", qos: .userInitiated)
    private var duration = 0.0
    private var frameDuration = CMTime(value: 1, timescale: 30)
    private var lastTime = CMTime.zero
    private var started = false
    private var cancelled = false
    private var failure: Error?
    private var encoding = 0          // frames rendered, not yet encoded (at most 2: 66 MB each at 4K)
    private var waitingForEncoder = false
    private var written = 0
    private var ended = false
    private var withSystemGlass = false

    /// Reads the movie, opens the file and starts (the System Glass presets and helpers ready first).
    func start() {
        Task { @MainActor [self] in
            do {
                try await open()
            } catch {
                end(error)
                return
            }
            withSystemGlass = SystemGlassExport.applies(document)
            guard withSystemGlass else { step(); return }
            SystemGlassExport.prepare(document) { [weak self] problem in
                guard let self else { return }
                if let problem { self.end(Failure(message: problem)); return }
                self.step()
            }
        }
    }

    func cancel() {
        guard !ended else { return }
        cancelled = true
    }

    private func open() async throws {
        let asset = AVURLAsset(url: URL(fileURLWithPath: moviePath))
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw Failure(message: "“\((moviePath as NSString).lastPathComponent)” has no video.")
        }
        let seconds = CMTimeGetSeconds(try await asset.load(.duration))
        duration = seconds.isFinite && seconds > 0 ? seconds : 1
        let rate = try await track.load(.nominalFrameRate)
        if rate > 0, rate.isFinite { frameDuration = CMTime(seconds: 1 / Double(rate), preferredTimescale: 60000) }

        let reader = try AVAssetReader(asset: asset)
        // The decoder's 4:2:0 (the player's too): Core Image turns it to RGB with the movie's own matrix.
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Failure(message: "The movie can’t be read.") }
        reader.add(output)

        try? FileManager.default.removeItem(at: url)   // (the save panel asked)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let (w, h) = Self.pixelSize(document, scale: scale)
        var settings: [String: Any] = [
            AVVideoCodecKey: format.codec,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            // SDR: the canvas's values are sRGB: so tagged, a player shows them as the canvas does (BT.709's own curve
            // would be shown a little darker by QuickTime).
            AVVideoColorPropertiesKey: hdr ? [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ] : [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        if format != .prores422 {
            var compression: [String: Any] = [
                AVVideoQualityKey: 0.85,
                AVVideoExpectedSourceFrameRateKey: rate > 0 ? Double(rate) : 30,
            ]
            if hdr { compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String }
            settings[AVVideoCompressionPropertiesKey] = compression
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            // HDR: HLG values in half floats (the encoders take them as they are, and make 10 bits or ProRes's 12).
            kCVPixelBufferPixelFormatTypeKey as String: hdr ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w,
            kCVPixelBufferHeightKey as String: h,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        guard writer.canAdd(input) else { throw Failure(message: "\(format.title) can’t be written at \(w) × \(h).") }
        writer.add(input)
        guard reader.startReading() else { throw reader.error ?? Failure(message: "The movie can’t be read.") }
        guard writer.startWriting() else { throw writer.error ?? Failure(message: "The movie can’t be written.") }
        (self.reader, self.output) = (reader, output)
        session = WriterSession(writer: writer, input: input, adaptor: adaptor)
    }

    /// The next frame: read, rendered (on the render queue), handed to the encoder; then the one after. Waits while
    /// two rendered frames are still being encoded.
    private func step() {
        if cancelled || failure != nil { return stop() }
        if encoding >= 2 { waitingForEncoder = true; return }
        guard let output, let reader else { return }
        guard let sample = output.copyNextSampleBuffer() else {
            if reader.status == .failed { failure = reader.error ?? Failure(message: "The movie couldn’t be read to its end.") }
            return finish()
        }
        guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return step() }   // (no picture in it)
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        if !started {
            session?.writer.startSession(atSourceTime: time)
            started = true
        }
        lastTime = time
        let seconds = CMTimeGetSeconds(time)
        // The renderer takes the movie's frame where the player leaves it: by path and time (`VideoFrames.source`).
        VideoFrames.post(moviePath, time: seconds, buffer: buffer)
        var d = document
        d.background.videoTime = seconds
        let misses = SimGlassJob.misses
        engine.renderOnce(d, scale: scale, stack: withSystemGlass ? d.stackParts(all: true) : []) { [weak self] frame in
            MainActor.assumeIsolated {
                guard let self else { return }
                if SimGlassJob.misses != misses {
                    self.failure = Failure(message: String(format: "System Glass couldn’t be drawn at %.2f s because the iOS Simulator didn’t respond. Try again.", seconds))
                } else if let image = frame.image {
                    self.encode(image, at: time, seconds: seconds)
                } else {
                    self.failure = Failure(message: String(format: "The frame at %.2f s couldn’t be rendered.", seconds))
                }
                self.step()
            }
        }
    }

    private func encode(_ image: CGImage, at time: CMTime, seconds: Double) {
        guard let session else { return }
        encoding += 1
        let (w, h) = Self.pixelSize(document, scale: scale)
        let hdr = self.hdr
        encodeQueue.async { [weak self] in
            let ok = Self.append(image, w: w, h: h, hdr: hdr, at: time, input: session.input, adaptor: session.adaptor, writer: session.writer)
            let error = ok ? nil : session.writer.error
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.encoding -= 1
                    if ok {
                        self.written += 1
                        self.progress?(min(max(seconds / self.duration, 0), 1), self.written)
                    } else if self.failure == nil {
                        self.failure = error ?? Failure(message: String(format: "The frame at %.2f s couldn’t be encoded.", seconds))
                    }
                    if self.waitingForEncoder {
                        self.waitingForEncoder = false
                        self.step()
                    }
                }
            }
        }
    }

    /// `image` into a pixel buffer of the writer's and appended (on the encode queue, waiting for the encoder).
    nonisolated private static func append(_ image: CGImage, w: Int, h: Int, hdr: Bool, at time: CMTime, input: AVAssetWriterInput,
                                           adaptor: AVAssetWriterInputPixelBufferAdaptor, writer: AVAssetWriter) -> Bool {
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing else { return false }
            usleep(1000)
        }
        guard writer.status == .writing, let pool = adaptor.pixelBufferPool else { return false }
        var made: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let buffer = made else { return false }
        if hdr {
            fillHLG(buffer, from: image, w: w, h: h)
        } else {
            CVPixelBufferLockBaseAddress(buffer, [])
            let drew = fill(buffer, from: image, w: w, h: h)
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard drew else { return false }
        }
        // VITRO_EXPORTDUMP=dir: what the encoder is given at whole seconds, raw BGRA or (HDR) RGBA half floats of HLG
        // values (t<seconds>-<w>x<h>-<rowbytes>.raw).
        if let dir = LaunchEnvironment.values["VITRO_EXPORTDUMP"], abs(CMTimeGetSeconds(time).rounded() - CMTimeGetSeconds(time)) < 0.001 {
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            let bpr = CVPixelBufferGetBytesPerRow(buffer)
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                FileManager.default.createFile(atPath: "\(dir)/t\(Int(CMTimeGetSeconds(time).rounded()))-\(w)x\(h)-\(bpr).raw", contents: Data(bytes: base, count: bpr * h))
            }
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        }
        if hdr {
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_2100_HLG, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
        } else {
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        }
        return adaptor.append(buffer, withPresentationTime: time)
    }

    /// The HDR export's conversion (on the GPU, colour managed as ColorSync does it): no tone mapping, HLG's own range.
    nonisolated private static let hlgContext = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false,
    ])
    nonisolated private static let hlg = CGColorSpace(name: CGColorSpace.itur_2100_HLG)!

    /// The picture (any format; the canvas's says extended sRGB) into an RGBA half-float buffer of HLG values, BT.2020:
    /// its top `h` rows and left `w` columns, as `fill` takes them.
    nonisolated private static func fillHLG(_ buffer: CVPixelBuffer, from image: CGImage, w: Int, h: Int) {
        // (Core Image's y is up: the picture's top rows are its highest.)
        let picture = CIImage(cgImage: image).transformed(by: CGAffineTransform(translationX: 0, y: CGFloat(h - image.height)))
        hlgContext.render(picture, to: buffer, bounds: CGRect(x: 0, y: 0, width: w, height: h), colorSpace: hlg)
    }

    /// The picture (the canvas's format: premultiplied RGBA half floats in extended sRGB) into a BGRA8 buffer: each
    /// colour clipped to [0, alpha] and rounded, as `GlassPixels` and Core Graphics at headroom 1 do. Any other format
    /// is drawn by Core Graphics (clipped, not tone mapped: `SimGlassClient.drawClipped`).
    nonisolated private static func fill(_ buffer: CVPixelBuffer, from image: CGImage, w: Int, h: Int) -> Bool {
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return false }
        let bpr = CVPixelBufferGetBytesPerRow(buffer)
        if GlassPixels.isCanvasFormat(image), image.width >= w, image.height >= h,
           let data = image.dataProvider?.data, CFDataGetLength(data) >= image.bytesPerRow * image.height, let bytes = CFDataGetBytePtr(data) {
            // concurrentPerform joins before unlock. Source bytes are read-only
            // and every worker owns a distinct destination row.
            nonisolated(unsafe) let src = bytes
            nonisolated(unsafe) let out = base.assumingMemoryBound(to: UInt8.self)
            defer { withExtendedLifetime(data) {} }
            let sbpr = image.bytesPerRow
            DispatchQueue.concurrentPerform(iterations: h) { y in
                let s = UnsafeRawPointer(src + y * sbpr).assumingMemoryBound(to: Float16.self)
                let d = out + y * bpr
                for x in 0..<w {
                    let a = min(max(Float(s[x * 4 + 3]), 0), 1)
                    let r = min(max(Float(s[x * 4]), 0), a), g = min(max(Float(s[x * 4 + 1]), 0), a), b = min(max(Float(s[x * 4 + 2]), 0), a)
                    d[x * 4] = UInt8(b * 255 + 0.5)
                    d[x * 4 + 1] = UInt8(g * 255 + 0.5)
                    d[x * 4 + 2] = UInt8(r * 255 + 0.5)
                    d[x * 4 + 3] = UInt8(a * 255 + 0.5)
                }
            }
            return true
        }
        guard let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr, space: SimGlassClient.srgb,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
        SimGlassClient.drawClipped(image, in: CGRect(x: 0, y: CGFloat(h - image.height), width: CGFloat(image.width), height: CGFloat(image.height)), into: ctx)
        return true
    }

    /// The last frame read: once the encoder has the frames, the file is closed (the last frame lasting one frame).
    private func finish() {
        guard let session else { return }
        if encoding > 0 { waitingForEncoder = true; return }   // (step comes back here when they are done)
        guard failure == nil, !cancelled else { return stop() }
        guard started else { return end(Failure(message: "The movie has no frames.")) }
        let end = CMTimeAdd(lastTime, frameDuration)
        encodeQueue.async { [weak self] in
            session.input.markAsFinished()
            session.writer.endSession(atSourceTime: end)
            session.writer.finishWriting {
                let error = session.writer.status == .completed ? nil : session.writer.error ?? Failure(message: "The movie couldn’t be finished.")
                DispatchQueue.main.async { self?.end(error) }
            }
        }
    }

    /// Cancelled or failed: nothing left behind.
    private func stop() {
        guard !ended else { return }
        if encoding > 0 { waitingForEncoder = true; return }
        reader?.cancelReading()
        let session = self.session, url = self.url
        encodeQueue.async {
            if let session, session.writer.status == .writing { session.writer.cancelWriting() }
            try? FileManager.default.removeItem(at: url)
        }
        end(cancelled ? nil : failure, cancelled: cancelled)
    }

    private func end(_ error: Error?, cancelled: Bool = false) {
        guard !ended else { return }
        ended = true
        if error != nil { try? FileManager.default.removeItem(at: url) }
        if !cancelled { finished?(error) }
    }
}

extension SystemGlassExport {
    /// The presets read and the scene's iOS helpers started (seconds the first time in a runtime), then `done` on the
    /// main thread: nil, or why an iOS glass the scene uses cannot be drawn (its helper did not start).
    static func prepare(_ doc: SceneDocument, then done: @escaping @MainActor (String?) -> Void) {
        let go = {
            SimGlass.prepare(doc) {
                let failed = doc.groups.filter { $0.usesSystemGlass && $0.visible }.compactMap { g -> String? in
                    guard let client = SimGlass.client(for: g.glassSettings), !client.isReady else { return nil }
                    return "“\(g.name)” (\(SimGlassID.name(g.glassSettings.preset)))"
                }
                done(failed.isEmpty ? nil : "The iOS Simulator helper didn’t start for " + failed.joined(separator: ", ") + ", so its System Glass can’t be drawn.")
            }
        }
        let presets = SystemGlassPresets.shared
        if presets.presets.isEmpty { presets.load(then: go) } else { go() }
    }
}

extension VideoExporter {
    /// `--exportvideo scene.json out.mov [--scale s] [--format hevc|h264|prores] [--hdr]`: File ▸ Export To ▸ Video… without the
    /// window, timed.
    static func runHeadless(_ scenePath: String, _ out: String) {
        guard let data = FileManager.default.contents(atPath: scenePath), var doc = try? JSONDecoder().decode(SceneDocument.self, from: data),
              doc.background.kind == .video, let movie = doc.background.videoPath else {
            print("exportvideo: \(scenePath) is not a scene with a movie behind it"); return
        }
        doc.background.videoTime = nil
        doc.keepSceneAppearance()
        let scale = SelfTest.value("--scale").flatMap(Double.init) ?? 1
        let format: Format = switch SelfTest.value("--format") { case "h264": .h264; case "prores": .prores422; default: .hevc }
        let hdr = CommandLine.arguments.contains("--hdr")
        if let problem = problem(doc, scale: scale, format: format, hdr: hdr) { print("exportvideo: \(problem)"); return }
        let exporter = VideoExporter(document: doc, moviePath: movie, engine: RenderEngine(), scale: scale, format: format,
                                     hdr: hdr, url: URL(fileURLWithPath: out))
        let t0 = CFAbsoluteTimeGetCurrent()
        var done = false, frames = 0
        var first = 0.0
        exporter.progress = { _, n in frames = n; if n == 1 { first = CFAbsoluteTimeGetCurrent() } }
        exporter.finished = { error in
            let s = CFAbsoluteTimeGetCurrent() - t0
            if let error { print("exportvideo: failed after \(frames) frames: \(error.localizedDescription)") }
            else {
                let steady = (CFAbsoluteTimeGetCurrent() - first) * 1000 / Double(max(frames - 1, 1))
                print(String(format: "exportvideo: %d frames in %.1f s (first after %.1f s, then %.1f ms a frame) → %@", frames, s, first - t0, steady, out))
            }
            done = true
        }
        exporter.start()
        while !done { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
    }
}

// MARK: File ▸ Export To ▸ Video…

extension Store {
    /// The scene over its whole background movie (`VideoExporter`): scale and format beside the save panel, then a sheet
    /// with the progress and Cancel. The canvas's movie pauses meanwhile.
    func exportVideo() { MainActor.assumeIsolated { exportVideoNow() } }   // (from the menu)

    @MainActor private func exportVideoNow() {
        guard document.background.kind == .video, let movie = video.path else { return }
        let window = NSApp.mainWindow
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.quickTimeMovie]
        panel.nameFieldStringValue = title + ".mov"
        let scalePopup = NSPopUpButton()
        for k in 1...2 {
            let (w, h) = VideoExporter.pixelSize(document, scale: Double(k))
            scalePopup.addItem(withTitle: "\(k)x  (\(w) × \(h) px)")
            scalePopup.lastItem?.tag = k
        }
        scalePopup.selectItem(withTag: videoExportScale)
        let formatPopup = NSPopUpButton()
        for f in VideoExporter.Format.allCases {
            formatPopup.addItem(withTitle: f.title)
            formatPopup.lastItem?.tag = f.rawValue
        }
        formatPopup.selectItem(withTag: videoExportFormat.rawValue)
        // HDR: HLG (HEVC Main 10, ProRes); H.264 is SDR only, so the box is off and dimmed while it is chosen.
        let hdrBox = NSButton(checkboxWithTitle: "HDR (HLG)", target: nil, action: nil)
        hdrBox.toolTip = "10-bit HLG, BT.2020"
        let formatChanged = PanelAction { [weak formatPopup, weak hdrBox] in
            guard let formatPopup, let hdrBox else { return }
            let sdrOnly = formatPopup.selectedTag() == VideoExporter.Format.h264.rawValue
            hdrBox.isEnabled = !sdrOnly
            hdrBox.state = !sdrOnly && self.videoExportHDR ? .on : .off
        }
        let hdrChanged = PanelAction { [weak hdrBox] in self.videoExportHDR = hdrBox?.state == .on }
        formatPopup.target = formatChanged; formatPopup.action = #selector(PanelAction.run)
        hdrBox.target = hdrChanged; hdrBox.action = #selector(PanelAction.run)
        let savedHDR = videoExportHDR
        formatChanged.run()
        let row = NSStackView(views: [NSTextField(labelWithString: "Scale:"), scalePopup, NSTextField(labelWithString: "Format:"), formatPopup, hdrBox])
        row.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
        panel.accessoryView = row
        let answer = withExtendedLifetime((formatChanged, hdrChanged)) { panel.runModal() }   // (targets are weak)
        guard answer == .OK, let url = panel.url else { videoExportHDR = savedHDR; return }
        videoExportScale = max(scalePopup.selectedTag(), 1)
        videoExportFormat = VideoExporter.Format(rawValue: formatPopup.selectedTag()) ?? .hevc
        let hdr = hdrBox.isEnabled && hdrBox.state == .on
        var doc = document
        doc.background.videoTime = nil
        if let problem = VideoExporter.problem(doc, scale: Double(videoExportScale), format: videoExportFormat, hdr: hdr) {
            let alert = NSAlert()
            alert.messageText = "The movie can’t be exported."
            alert.informativeText = problem
            alert.runModal()
            return
        }
        video.pause()
        // An engine of its own: the canvas's caches and its frames stay as they are.
        let exporter = VideoExporter(document: doc, moviePath: movie, engine: RenderEngine(), scale: Double(videoExportScale),
                                     format: videoExportFormat, hdr: hdr, url: url)
        let sheet = VideoExportSheet(name: url.lastPathComponent) { exporter.cancel() }
        exporter.progress = { fraction, frames in sheet.show(fraction, frames: frames) }
        exporter.finished = { error in
            sheet.close()
            guard let error else { return }
            let alert = NSAlert()
            alert.messageText = "The movie wasn’t exported."
            alert.informativeText = error.localizedDescription
            if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
        }
        sheet.cancelled = { sheet.close() }
        if let window { window.beginSheet(sheet.window) } else { sheet.window.makeKeyAndOrderFront(nil) }
        videoExporter = exporter   // (kept until it ends)
        let done = exporter.finished
        exporter.finished = { [weak self] error in done?(error); self?.videoExporter = nil }
        let close = sheet.cancelled
        sheet.cancelled = { [weak self] in close?(); self?.videoExporter = nil }
        exporter.start()
    }
}

/// A save panel control's action as a closure (kept by the caller while the panel runs).
final class PanelAction: NSObject {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func run() { action() }
}

/// The export's sheet: "Exporting “name”…", a progress bar, the frames written, Cancel.
@MainActor final class VideoExportSheet: NSObject {
    let window: NSWindow
    private let bar = NSProgressIndicator()
    private let detail = NSTextField(labelWithString: "Preparing…")
    private let onCancel: () -> Void
    var cancelled: (() -> Void)?

    init(name: String, cancel: @escaping () -> Void) {
        onCancel = cancel
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 120), styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        let title = NSTextField(labelWithString: "Exporting “\(name)”…")
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        title.lineBreakMode = .byTruncatingMiddle
        bar.isIndeterminate = true
        bar.minValue = 0
        bar.maxValue = 1
        bar.startAnimation(nil)
        detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detail.textColor = .secondaryLabelColor
        let button = NSButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        button.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [NSView(), button])
        let stack = NSStackView(views: [title, bar, detail, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 16, right: 20)
        for v in [bar, buttons] { v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true }
        window.contentView = stack
    }

    func show(_ fraction: Double, frames: Int) {
        if bar.isIndeterminate { bar.stopAnimation(nil); bar.isIndeterminate = false }
        bar.doubleValue = fraction
        detail.stringValue = "\(frames) frame\(frames == 1 ? "" : "s") · \(Int((fraction * 100).rounded()))%"
    }

    func close() {
        if let parent = window.sheetParent { parent.endSheet(window) } else { window.orderOut(nil) }
    }

    @objc private func cancel(_ sender: Any?) {
        onCancel()
        cancelled?()
    }
}
