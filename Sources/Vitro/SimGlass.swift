import AppKit
import Darwin
import IOSurface
import Metal
import QuartzCore

/// iOS System Glass: a group's glass drawn by an iOS simulator runtime's own SwiftUI and Core Animation, for the
/// presets under the preset menu's iOS Simulator. No simulator boots: Vitro.app/Contents/Helpers has a macOS host
/// (SimGlass/host.m) that serves the simulator's Metal and IOSurface and spawns the iOS helper (SimGlass/Helper.swift)
/// in the runtime; the helper builds the glass with `_UIHostingView` and draws it over the picture it is sent.
///
/// A preset's id is "ios<version>.<kind>" ("ios26.5.dock"). Where that runtime or the helper is missing (another Mac),
/// the group shows the macOS preset of the same name (`fallbackID`), as the 3D view and an export do until the helper
/// has started.
enum SimGlassID {
    static let prefix = "ios"

    static func make(version: String, kind: String) -> String { "\(prefix)\(version).\(kind)" }

    /// "ios26.5.dock" → ("26.5", "dock").
    static func parse(_ id: String) -> (version: String, kind: String)? {
        guard id.hasPrefix(prefix), let dot = id.lastIndex(of: "."), dot > id.index(id.startIndex, offsetBy: prefix.count) else { return nil }
        let version = String(id[id.index(id.startIndex, offsetBy: prefix.count)..<dot]), kind = String(id[id.index(after: dot)...])
        guard version.first?.isNumber == true, !kind.isEmpty else { return nil }
        return (version, kind)
    }

    static func isIOS(_ id: String) -> Bool { parse(id) != nil }

    /// The macOS preset standing in: SwiftUI's glass of the same name.
    static func fallbackID(_ id: String) -> String {
        guard let (_, kind) = parse(id) else { return id }
        return "swiftui." + kind
    }

    /// "Dock (iOS 26.5)".
    static func name(_ id: String) -> String {
        guard let (version, kind) = parse(id) else { return id }
        return "\(kindName(kind)) (iOS \(version))"
    }

    static func kindName(_ kind: String) -> String {
        kind.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).capitalized
            .replacingOccurrences(of: "Carplay", with: "CarPlay").replacingOccurrences(of: "Avplayer", with: "AVPlayer")
            .replacingOccurrences(of: "Facetime", with: "FaceTime")
    }
}

/// An iOS simulator runtime installed with Xcode, as the glass helper runs it (`SimRuntime`, the icon browser's, asks simctl:
/// slower, and it is needed while the preset menu is built).
struct SimGlassRuntime: Equatable {
    let version: String   // "26.5"
    let build: String     // "23F77"
    let root: String      // …/RuntimeRoot
    var major: Int { Int(version.split(separator: ".").first ?? "") ?? 0 }

    /// The glasses the menu offers for this runtime (the helper says which it has; one it lacks draws as Regular).
    var kinds: [String] {
        major >= 27
            ? ["regular", "clear", "identity", "appIcons", "camera", "cartouchePopover", "control", "controlCenter", "dock",
               "keyboard", "loupe", "menu", "monogram", "notificationCenter", "siri", "siriSnippet", "slider", "vibrantFill", "widgets"]
            : ["regular", "clear", "abuttedSidebar", "appIcons", "avplayer", "bubbles", "carplayUltra", "controlCenter", "dock",
               "facetime", "inspector", "monogram", "notificationCenter", "sidebar", "text", "widgets"]
    }

    /// The iOS runtimes on this Mac, newest first: the simulator runtimes' bundles where CoreSimulator mounts them
    /// (disk images under /Library/Developer/CoreSimulator/Volumes, cryptexes), one per iOS version.
    static let installed: [SimGlassRuntime] = {
        let fm = FileManager.default
        var bundles: [String] = []
        let tail = "Library/Developer/CoreSimulator/Profiles/Runtimes"
        for base in ["/Library/Developer/CoreSimulator/Volumes", "/private/var/run/com.apple.security.cryptexd/mnt"] {
            for v in (try? fm.contentsOfDirectory(atPath: base)) ?? [] {
                let dir = "\(base)/\(v)/\(tail)"
                for b in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where b.hasSuffix(".simruntime") { bundles.append("\(dir)/\(b)") }
            }
        }
        for b in (try? fm.contentsOfDirectory(atPath: "/\(tail)")) ?? [] where b.hasSuffix(".simruntime") { bundles.append("/\(tail)/\(b)") }
        var found: [String: (SimGlassRuntime, id: String)] = [:]
        for b in bundles {
            let root = b + "/Contents/Resources/RuntimeRoot"
            guard let sv = NSDictionary(contentsOfFile: root + "/System/Library/CoreServices/SystemVersion.plist"),
                  sv["ProductName"] as? String == "iPhone OS",
                  let version = sv["ProductVersion"] as? String, let build = sv["ProductBuildVersion"] as? String else { continue }
            let id = (NSDictionary(contentsOfFile: b + "/Contents/Info.plist")?["CFBundleIdentifier"] as? String) ?? b
            // A device's own runtime (…iOS-27-2-iPhone19-4) has the plain one's version: the plain one, the shorter id.
            if let have = found[version], have.id.count <= id.count { continue }
            found[version] = (SimGlassRuntime(version: version, build: build, root: root), id)
        }
        return found.values.map(\.0).sorted { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
    }()

    static func named(_ version: String) -> SimGlassRuntime? { installed.first { $0.version == version } }
}

/// One glass the helper draws: its kind, light or dark, tint and shapes (points; y down).
struct SimGlassRequest {
    enum Shape {
        case roundedRect(CGRect, radius: CGFloat, continuous: Bool)
        case path(CGPath)
    }
    var kind: String
    var dark: Bool
    var tint: [Double]?
    /// Where the key light comes from (radians clockwise from the top); nil: the runtime's own (from the top left).
    var light: Double? = nil
    /// Where on the Liquid Glass slider (0 clear … 1 tinted; `GlassDiffusion`). iOS 27 only: iOS 26 has no such setting.
    var diffusion: Double? = nil
    var shapes: [Shape]
    /// The group's Scale (`SystemGlassSettings.scale`): drawn as a glass this many times smaller, that many times the
    /// pixels a point (`forHelper`). Not sent.
    var scale: CGFloat = 1

    var json: [String: Any] {
        var g: [String: Any] = ["kind": kind, "dark": dark]
        if let tint, tint.count == 4 { g["tint"] = tint.map { min(max($0, 0), 1) } }
        if let light { g["light"] = light }
        if let diffusion { g["diffusion"] = min(max(diffusion, 0), 1) }
        g["shapes"] = shapes.map { s -> [String: Any] in
            switch s {
            case .roundedRect(let r, let radius, let c):
                return ["rect": [r.minX, r.minY, r.width, r.height].map(Double.init), "radius": Double(radius), "continuous": c]
            case .path(let p):
                var ops: [Double] = []
                p.applyWithBlock { e in
                    let pts = e.pointee.points
                    func add(_ code: Double, _ n: Int) {
                        ops.append(code)
                        for i in 0..<n { ops.append(Double(pts[i].x)); ops.append(Double(pts[i].y)) }
                    }
                    switch e.pointee.type {
                    case .moveToPoint: add(0, 1)
                    case .addLineToPoint: add(1, 1)
                    case .addQuadCurveToPoint: add(2, 2)
                    case .addCurveToPoint: add(3, 3)
                    case .closeSubpath: ops.append(4)
                    @unknown default: break
                    }
                }
                return ["path": ops]
            }
        }
        return g
    }

    /// Direct hash without allocating JSON dictionaries/Data (called on every canvas overlay update).
    func hash(into h: inout Hasher) {
        h.combine(kind)
        h.combine(dark)
        if let tint, tint.count == 4 {
            h.combine(true)
            for c in tint { h.combine(min(max(c, 0), 1)) }
        } else {
            h.combine(false)
        }
        h.combine(light)
        h.combine(diffusion.map { min(max($0, 0), 1) })
        h.combine(scale)
        h.combine(shapes.count)
        for s in shapes {
            switch s {
            case .roundedRect(let r, let radius, let c):
                h.combine(0 as UInt8)
                h.combine(r.minX); h.combine(r.minY); h.combine(r.width); h.combine(r.height)
                h.combine(radius); h.combine(c)
            case .path(let p):
                h.combine(1 as UInt8)
                p.applyWithBlock { e in
                    let pts = e.pointee.points
                    switch e.pointee.type {
                    case .moveToPoint: h.combine(0 as UInt8); h.combine(pts[0].x); h.combine(pts[0].y)
                    case .addLineToPoint: h.combine(1 as UInt8); h.combine(pts[0].x); h.combine(pts[0].y)
                    case .addQuadCurveToPoint:
                        h.combine(2 as UInt8); h.combine(pts[0].x); h.combine(pts[0].y); h.combine(pts[1].x); h.combine(pts[1].y)
                    case .addCurveToPoint:
                        h.combine(3 as UInt8); h.combine(pts[0].x); h.combine(pts[0].y); h.combine(pts[1].x); h.combine(pts[1].y); h.combine(pts[2].x); h.combine(pts[2].y)
                    case .closeSubpath: h.combine(4 as UInt8)
                    @unknown default: break
                    }
                }
            }
        }
    }

    var bounds: CGRect {
        shapes.map { s -> CGRect in
            switch s { case .roundedRect(let r, _, _): r; case .path(let p): p.boundingBoxOfPath }
        }.reduce(CGRect.null) { $0.union($1) }
    }

    /// The shapes scaled by `f` (about the origin).
    func scaled(by f: CGFloat) -> SimGlassRequest {
        var r = self
        var t = CGAffineTransform(scaleX: f, y: f)
        r.shapes = shapes.map { s in
            switch s {
            case .roundedRect(let rect, let radius, let c): .roundedRect(rect.applying(t), radius: radius * f, continuous: c)
            case .path(let p): .path(p.copy(using: &t) ?? p)
            }
        }
        return r
    }

    /// What the helper is sent for `glasses` at `k` pixels a point: with a Scale, the shapes that many times smaller
    /// and that many times the pixels a point, so its rim, blur, shadow and refraction come out that much larger.
    /// (One Scale for a request: the first glass's; a request has one glass.)
    static func forHelper(_ glasses: [SimGlassRequest], k: CGFloat) -> ([SimGlassRequest], CGFloat) {
        let s = glasses.first?.scale ?? 1
        guard s != 1, s > 0 else { return (glasses, k) }
        return (glasses.map { $0.scaled(by: 1 / s) }, k * s)
    }

    func offsetBy(dx: CGFloat, dy: CGFloat) -> SimGlassRequest {
        var r = self
        var t = CGAffineTransform(translationX: dx, y: dy)
        r.shapes = shapes.map { s in
            switch s {
            case .roundedRect(let rect, let radius, let c): .roundedRect(rect.offsetBy(dx: dx, dy: dy), radius: radius, continuous: c)
            case .path(let p): .path(p.copy(using: &t) ?? p)
            }
        }
        return r
    }
}

/// The helper of one runtime: started on first use, kept running, ended with Vitro (the host watches it). Requests go
/// one at a time on its own queue; the main thread waits for one with a timeout (`draw`) or not at all (`drawLatest`).
final class SimGlassClient: @unchecked Sendable {
    let runtime: SimGlassRuntime
    /// Posted on the main thread when a helper is ready or has failed.
    static let changed = Notification.Name("SimGlassClientChanged")

    enum State: Equatable { case idle, starting, ready, failed(String) }
    private let lock = NSLock()
    private var _state: State = .idle
    private var _kinds: [String] = []
    var state: State { lock.withLock { _state } }
    var kinds: [String] { lock.withLock { _kinds } }
    var isReady: Bool { state == .ready }

    private let io: DispatchQueue
    private var pid: pid_t = 0
    private var toHelper: Int32 = -1, fromHelper: Int32 = -1
    private var starts = 0

    init(runtime: SimGlassRuntime) {
        self.runtime = runtime
        io = DispatchQueue(label: "vitro.simglass.\(runtime.version)", qos: .userInitiated)
    }

    private func set(_ s: State) {
        lock.withLock { _state = s }
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: self) }
    }

    /// Starts the helper (once; again after it died, a few times) without waiting.
    func start() {
        guard state == .idle else { return }
        set(.starting)
        io.async { _ = self.ensureRunning() }
    }

    /// On `io`: the helper running and greeted, or false.
    private func ensureRunning() -> Bool {
        if pid > 0, toHelper >= 0 { return true }
        guard starts < 3 else { return false }
        starts += 1
        if state != .starting { set(.starting) }
        guard let helpers = Self.helpersDirectory, let simulator = Self.simulatorDirectory else {
            set(.failed("Vitro’s iOS Simulator helper is missing.")); return false
        }
        let home = Self.homeDirectory(runtime)
        var req: [Int32] = [0, 0], resp: [Int32] = [0, 0]
        guard pipe(&req) == 0, pipe(&resp) == 0 else { set(.failed("The iOS Simulator helper couldn’t start.")); return false }
        for fd in [req[1], resp[0]] { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        _ = fcntl(req[1], F_SETNOSIGPIPE, 1)
        var files: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&files)
        posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDONLY, 0)
        let log = Self.logPath(runtime)
        posix_spawn_file_actions_addopen(&files, 1, log, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        posix_spawn_file_actions_adddup2(&files, 1, 2)
        posix_spawn_file_actions_adddup2(&files, req[0], 3)
        posix_spawn_file_actions_adddup2(&files, resp[1], 4)
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
        let host = helpers.appendingPathComponent("vitro-simglass-host").path
        let args = [host, runtime.root, runtime.version, runtime.build, simulator.appendingPathComponent("vitro-simglass").path,
                    simulator.appendingPathComponent("vitro-simglass-shim.dylib").path, home]
        var cargs = args.map { strdup($0) } + [nil]
        var env = ["PATH=/usr/bin:/bin"]
        if LaunchEnvironment.values["SIMGLASS_VERBOSE"] != nil { env.append("SIMGLASS_VERBOSE=1") }
        if LaunchEnvironment.values["SIMGLASS_ALWAYSUPDATE"] != nil { env.append("SIMGLASS_ALWAYSUPDATE=1") }   // (comparisons)
        if let tree = LaunchEnvironment.values["SIMGLASS_TREE"] { env.append("SIMGLASS_TREE=" + tree) }   // (a file: the glass's layers)
        var cenv = env.map { strdup($0) } + [nil]
        var p: pid_t = 0
        let st = posix_spawn(&p, host, &files, &attr, &cargs, &cenv)
        cargs.forEach { free($0) }
        cenv.forEach { free($0) }
        posix_spawn_file_actions_destroy(&files)
        posix_spawnattr_destroy(&attr)
        close(req[0])
        close(resp[1])
        guard st == 0 else {
            close(req[1]); close(resp[0])
            set(.failed("The iOS Simulator helper couldn’t start (\(String(cString: strerror(st))))."))
            return false
        }
        pid = p
        toHelper = req[1]
        fromHelper = resp[0]
        // Its hello, once warmed up (the first run in a runtime compiles its shaders: seconds).
        guard let (hello, _) = receive(), hello["hello"] != nil else {
            stop()
            set(.failed("The iOS \(runtime.version) Simulator helper didn’t start (\(log))."))
            return false
        }
        lock.withLock { _kinds = hello["kinds"] as? [String] ?? [] }
        set(.ready)
        return true
    }

    private func stop() {
        shared.removeAll()
        snapshotRenderer = nil
        if toHelper >= 0 { close(toHelper) }
        if fromHelper >= 0 { close(fromHelper) }
        toHelper = -1
        fromHelper = -1
        if pid > 0 {
            kill(pid, SIGTERM)
            let p = pid
            DispatchQueue.global().async { var s: Int32 = 0; waitpid(p, &s, 0) }
        }
        pid = 0
    }

    private static func readAll(_ fd: Int32, _ p: UnsafeMutableRawPointer, _ n: Int) -> Bool {
        var got = 0
        while got < n {
            let r = read(fd, p + got, n - got)
            if r < 0, errno == EINTR { continue }
            if r <= 0 { return false }
            got += r
        }
        return true
    }
    private static func writeAll(_ fd: Int32, _ p: UnsafeRawPointer, _ n: Int) -> Bool {
        var put = 0
        while put < n {
            let r = write(fd, p + put, n - put)
            if r < 0, errno == EINTR { continue }
            if r <= 0 { return false }
            put += r
        }
        return true
    }

    private func receive() -> ([String: Any], Data)? {
        var len: UInt32 = 0
        guard Self.readAll(fromHelper, &len, 4) else { return nil }
        let n = Int(UInt32(littleEndian: len))
        guard n > 0, n < 1 << 20 else { return nil }
        var h = Data(count: n)
        guard h.withUnsafeMutableBytes({ Self.readAll(fromHelper, $0.baseAddress!, n) }),
              let header = (try? JSONSerialization.jsonObject(with: h)) as? [String: Any] else { return nil }
        let bytes = header["bytes"] as? Int ?? 0
        var payload = Data(count: bytes)
        guard bytes == 0 || payload.withUnsafeMutableBytes({ Self.readAll(fromHelper, $0.baseAddress!, bytes) }) else { return nil }
        return (header, payload)
    }

    private func send(_ header: [String: Any], _ payload: Data) -> Bool {
        var h = header
        h["bytes"] = payload.count
        guard let json = try? JSONSerialization.data(withJSONObject: h) else { return false }
        var len = UInt32(json.count).littleEndian
        return Self.writeAll(toHelper, &len, 4)
            && json.withUnsafeBytes { Self.writeAll(toHelper, $0.baseAddress!, json.count) }
            && payload.withUnsafeBytes { Self.writeAll(toHelper, $0.baseAddress!, payload.count) }
    }

    /// On `io`: `pixels` (premultiplied RGBA8 sRGB, `w` × `h`, top row first) with `glasses` drawn over it, or nil.
    private func exchange(w: Int, h: Int, k: CGFloat, glasses: [SimGlassRequest], pixels: Data) -> Data? {
        guard ensureRunning() else { return nil }
        let (glasses, k) = SimGlassRequest.forHelper(glasses, k: k)
        var header: [String: Any] = ["w": w, "h": h, "k": Double(k), "glasses": glasses.map(\.json)]
        let t0 = CFAbsoluteTimeGetCurrent()
        var how = "pipe"
        defer { if Self.timeLog { print(String(format: "simglass %d×%d: exchange %.1f ms (%@)", w, h, (CFAbsoluteTimeGetCurrent() - t0) * 1000, how)) } }
        func gone() -> Data? {
            // Gone (crashed?): started again next time.
            stop()
            set(.idle)
            return nil
        }
        let key = "\(w)x\(h)"
        if let i = shared.firstIndex(where: { $0.key == key }) {
            let pair = shared[i].pair
            Self.fill(pair.input, with: pixels, w: w, h: h)
            header["surface"] = true
            guard send(header, Data()), let (reply, _) = receive() else { return gone() }
            if reply["error"] as? String == "no surface" {
                shared.remove(at: i)   // (the helper let it go: the pipes, and a new pair)
            } else {
                if Self.timeLog { print(String(format: "simglass %d×%d: helper drew in %.1f ms", w, h, reply["ms"] as? Double ?? -1)) }
                how = "shared"
                guard reply["error"] == nil else { return nil }
                return Self.pixels(of: pair.output, w: w, h: h)
            }
            header["surface"] = nil
        }
        // A pair only for a size asked for before: a piece that changes size every frame (dragged against the canvas's
        // edge, resized) would have one made for each frame, never used again (+0.5 ms a frame).
        if sharing, seen.contains(key) { header["share"] = true }
        seen.removeAll { $0 == key }
        seen.append(key)
        if seen.count > 8 { seen.removeFirst() }
        guard send(header, pixels), let (reply, data) = receive() else { return gone() }
        if Self.timeLog { print(String(format: "simglass %d×%d: helper drew in %.1f ms", w, h, reply["ms"] as? Double ?? -1)) }
        guard reply["error"] == nil, data.count == w * h * 4 else { return nil }
        if sharing, let a = reply["in"] as? Int, let b = reply["out"] as? Int {
            if let i = IOSurfaceLookup(IOSurfaceID(a)), let o = IOSurfaceLookup(IOSurfaceID(b)),
               [i, o].allSatisfy({ IOSurfaceGetWidth($0) == w && IOSurfaceGetHeight($0) == h && IOSurfaceGetBytesPerElement($0) == 4 }) {
                shared.append((key, (i, o, Self.makeInputTexture(i, w: w, h: h))))
                if shared.count > 4 { shared.removeFirst(shared.count - 4) }
            } else {
                sharing = false
                print("simglass: the helper's surfaces could not be found: sending pictures through the pipe")
            }
        }
        return data
    }

    /// As `exchange`, but writes directly into `pair.input` via `fill` and optionally reads directly from `pair.output`
    /// via `onOutput` when a shared IOSurface pair is active (zero intermediate `Data` allocation and copy).
    private func exchangeDirect(w: Int, h: Int, k: CGFloat, glasses: [SimGlassRequest],
                                fill: (UnsafeMutableRawPointer, Int) -> Bool,
                                onOutput: ((IOSurfaceRef, Int, Int) -> CGImage?)?) -> (patched: CGImage?, data: Data?)? {
        guard ensureRunning() else { return nil }
        let (glasses, k) = SimGlassRequest.forHelper(glasses, k: k)
        var header: [String: Any] = ["w": w, "h": h, "k": Double(k), "glasses": glasses.map(\.json)]
        let t0 = CFAbsoluteTimeGetCurrent()
        var how = "pipe"
        defer { if Self.timeLog { print(String(format: "simglass %d×%d: exchange %.1f ms (%@)", w, h, (CFAbsoluteTimeGetCurrent() - t0) * 1000, how)) } }
        func gone() -> (patched: CGImage?, data: Data?)? {
            stop()
            set(.idle)
            return nil
        }
        let key = "\(w)x\(h)"
        if let i = shared.firstIndex(where: { $0.key == key }) {
            let pair = shared[i].pair
            IOSurfaceLock(pair.input, [], nil)
            let ok = fill(IOSurfaceGetBaseAddress(pair.input), IOSurfaceGetBytesPerRow(pair.input))
            IOSurfaceUnlock(pair.input, [], nil)
            guard ok else { return nil }
            header["surface"] = true
            guard send(header, Data()), let (reply, _) = receive() else { return gone() }
            if reply["error"] as? String == "no surface" {
                shared.remove(at: i)
            } else {
                if Self.timeLog { print(String(format: "simglass %d×%d: helper drew in %.1f ms", w, h, reply["ms"] as? Double ?? -1)) }
                how = "shared-direct"
                guard reply["error"] == nil else { return nil }
                if let onOutput {
                    IOSurfaceLock(pair.output, .readOnly, nil)
                    let patched = onOutput(pair.output, w, h)
                    IOSurfaceUnlock(pair.output, .readOnly, nil)
                    if let patched { return (patched, nil) }
                }
                return (nil, Self.pixels(of: pair.output, w: w, h: h))
            }
            header["surface"] = nil
        }
        var pixels = Data(count: w * h * 4)
        let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let base = buf.baseAddress else { return false }
            return fill(base, w * 4)
        }
        guard ok else { return nil }
        if sharing, seen.contains(key) { header["share"] = true }
        seen.removeAll { $0 == key }
        seen.append(key)
        if seen.count > 8 { seen.removeFirst() }
        guard send(header, pixels), let (reply, data) = receive() else { return gone() }
        if Self.timeLog { print(String(format: "simglass %d×%d: helper drew in %.1f ms", w, h, reply["ms"] as? Double ?? -1)) }
        guard reply["error"] == nil, data.count == w * h * 4 else { return nil }
        if sharing, let a = reply["in"] as? Int, let b = reply["out"] as? Int {
            if let i = IOSurfaceLookup(IOSurfaceID(a)), let o = IOSurfaceLookup(IOSurfaceID(b)),
               [i, o].allSatisfy({ IOSurfaceGetWidth($0) == w && IOSurfaceGetHeight($0) == h && IOSurfaceGetBytesPerElement($0) == 4 }) {
                shared.append((key, (i, o, Self.makeInputTexture(i, w: w, h: h))))
                if shared.count > 4 { shared.removeFirst(shared.count - 4) }
            } else {
                sharing = false
                print("simglass: the helper's surfaces could not be found: sending pictures through the pipe")
            }
        }
        return (nil, data)
    }

    /// Renders a detached canvas snapshot `root` directly into `pair.input`'s GPU texture when a shared pair exists
    /// (zero intermediate buffer, zero CPU copy, zero RGBA16F→RGBA8 conversion), or via RGBA8 `OffscreenLayers` on the
    /// first two frames of a new size; returns an `IOSurface` (or `CGImage` when `wantCGImage`) ready for `CALayer.contents`.
    private func exchangeSnapshot(w: Int, h: Int, k: CGFloat, glasses: [SimGlassRequest],
                                  root: CALayer, content: CALayer, view: CGRect,
                                  dump: ((CGImage?, CGImage?) -> Void)?) -> AnyObject? {
        guard ensureRunning() else { return nil }
        let (glasses, k) = SimGlassRequest.forHelper(glasses, k: k)
        var header: [String: Any] = ["w": w, "h": h, "k": Double(k), "glasses": glasses.map(\.json)]
        let t0 = CFAbsoluteTimeGetCurrent()
        var how = "pipe-rgba8"
        defer { if Self.timeLog { print(String(format: "simglass %d×%d: snapshot %.1f ms (%@)", w, h, (CFAbsoluteTimeGetCurrent() - t0) * 1000, how)) } }
        func gone() -> AnyObject? {
            stop()
            set(.idle)
            return nil
        }
        let key = "\(w)x\(h)"
        if dump == nil, let i = shared.firstIndex(where: { $0.key == key }), let inputTex = shared[i].pair.inputTexture {
            let pair = shared[i].pair
            // Flip `content` vertically so CARenderer (which writes bottom-up) puts top row of canvas at row 0 of `input`.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            content.position = CGPoint(x: 0, y: CGFloat(h))
            content.setAffineTransform(CGAffineTransform(scaleX: CGFloat(w) / view.width, y: -CGFloat(h) / view.height))
            CATransaction.commit()
            if OffscreenLayers.render(root, into: inputTex, renderer: &snapshotRenderer, space: Self.srgb) {
                header["surface"] = true
                guard send(header, Data()), let (reply, _) = receive() else { return gone() }
                if reply["error"] as? String == "no surface" {
                    shared.remove(at: i)
                    // Restore `content` orientation for fallback below.
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    content.position = .zero
                    content.setAffineTransform(CGAffineTransform(scaleX: CGFloat(w) / view.width, y: CGFloat(h) / view.height))
                    CATransaction.commit()
                } else {
                    if Self.timeLog { print(String(format: "simglass %d×%d: helper drew in %.1f ms", w, h, reply["ms"] as? Double ?? -1)) }
                    how = "shared-gpu"
                    guard reply["error"] == nil else { return nil }
                    return Self.outputSurface(from: pair.output, w: w, h: h) ?? Self.image(Self.pixels(of: pair.output, w: w, h: h), w: w, h: h)
                }
                header["surface"] = nil
            }
        }
        guard let pixels = OffscreenLayers.renderRGBA8(root, size: CGSize(width: w, height: h), space: Self.srgb, passes: 1) else { return nil }
        if sharing, seen.contains(key) { header["share"] = true }
        seen.removeAll { $0 == key }
        seen.append(key)
        if seen.count > 8 { seen.removeFirst() }
        guard send(header, pixels), let (reply, data) = receive() else { return gone() }
        if Self.timeLog { print(String(format: "simglass %d×%d: helper drew in %.1f ms", w, h, reply["ms"] as? Double ?? -1)) }
        guard reply["error"] == nil, data.count == w * h * 4 else { return nil }
        if sharing, let a = reply["in"] as? Int, let b = reply["out"] as? Int {
            if let i = IOSurfaceLookup(IOSurfaceID(a)), let o = IOSurfaceLookup(IOSurfaceID(b)),
               [i, o].allSatisfy({ IOSurfaceGetWidth($0) == w && IOSurfaceGetHeight($0) == h && IOSurfaceGetBytesPerElement($0) == 4 }) {
                shared.append((key, (i, o, Self.makeInputTexture(i, w: w, h: h))))
                if shared.count > 4 { shared.removeFirst(shared.count - 4) }
            } else {
                sharing = false
                print("simglass: the helper's surfaces could not be found: sending pictures through the pipe")
            }
        }
        if let dump {
            let outImg = Self.image(data, w: w, h: h)
            dump(Self.image(pixels, w: w, h: h), outImg)
            return outImg
        }
        return Self.surface(from: data, w: w, h: h) ?? Self.image(data, w: w, h: h)
    }

    // MARK: Shared surfaces

    /// The helper's IOSurfaces for a picture's size (SimGlass/Helper.swift), the last few sizes: the picture is written
    /// into `input` and the glass read from `output`, instead of both going through the pipes and, in the helper,
    /// through the simulator's Metal (each call an XPC message to the host): 1.9 → 0.8 ms a request at 600 × 516,
    /// 6.0 → 1.2 ms at 1440 × 810 (2026-12-04). Only on `io`. `VITRO_SIMPIPE=1`: always the pipes.
    private var shared: [(key: String, pair: (input: IOSurfaceRef, output: IOSurfaceRef, inputTexture: MTLTexture?))] = []
    private var snapshotRenderer: CARenderer?
    private var sharing = LaunchEnvironment.values["VITRO_SIMPIPE"] == nil
    private var seen: [String] = []   // the last few sizes sent through the pipes

    private static func makeInputTexture(_ s: IOSurfaceRef, w: Int, h: Int) -> MTLTexture? {
        guard let device = OffscreenLayers.device else { return nil }
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = .shared
        return device.makeTexture(descriptor: td, iosurface: s, plane: 0)
    }

    /// `pixels` (top row first, `w * 4` bytes a row) into `s`.
    private static func fill(_ s: IOSurfaceRef, with pixels: Data, w: Int, h: Int) {
        IOSurfaceLock(s, [], nil)
        defer { IOSurfaceUnlock(s, [], nil) }
        let bpr = IOSurfaceGetBytesPerRow(s), base = IOSurfaceGetBaseAddress(s), row = w * 4
        pixels.withUnsafeBytes { src in
            if bpr == row { base.copyMemory(from: src.baseAddress!, byteCount: row * h); return }
            for y in 0..<h { (base + y * bpr).copyMemory(from: src.baseAddress! + y * row, byteCount: row) }
        }
    }

    /// `s` (the helper's texture: first row the bottom) as pixels top row first, `w * 4` bytes a row.
    private static func pixels(of s: IOSurfaceRef, w: Int, h: Int) -> Data {
        IOSurfaceLock(s, .readOnly, nil)
        defer { IOSurfaceUnlock(s, .readOnly, nil) }
        let bpr = IOSurfaceGetBytesPerRow(s), base = UnsafeRawPointer(IOSurfaceGetBaseAddress(s)), row = w * 4
        var data = Data(count: row * h)
        data.withUnsafeMutableBytes { dst in
            let out = dst.baseAddress!
            if h >= 64 {
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    (out + y * row).copyMemory(from: base + (h - 1 - y) * bpr, byteCount: row)
                }
            } else {
                for y in 0..<h { (out + y * row).copyMemory(from: base + (h - 1 - y) * bpr, byteCount: row) }
            }
        }
        return data
    }

    /// Copies `s` (bottom-row-first `IOSurface`) into a fresh top-row-first `IOSurface` tagged sRGB for zero-upload `CALayer.contents`.
    private static func outputSurface(from s: IOSurfaceRef, w: Int, h: Int) -> IOSurface? {
        guard let dst = IOSurface(properties: [.width: w, .height: h, .bytesPerElement: 4, .pixelFormat: 0x5247_4241 /* 'RGBA' */]) else { return nil }
        IOSurfaceLock(s, .readOnly, nil)
        dst.lock(options: [], seed: nil)
        let sbpr = IOSurfaceGetBytesPerRow(s), dbpr = dst.bytesPerRow, row = w * 4
        let srcBase = UnsafeRawPointer(IOSurfaceGetBaseAddress(s)), dstBase = dst.baseAddress
        if h >= 64 {
            DispatchQueue.concurrentPerform(iterations: h) { y in
                (dstBase + y * dbpr).copyMemory(from: srcBase + (h - 1 - y) * sbpr, byteCount: row)
            }
        } else {
            for y in 0..<h { (dstBase + y * dbpr).copyMemory(from: srcBase + (h - 1 - y) * sbpr, byteCount: row) }
        }
        dst.unlock(options: [], seed: nil)
        IOSurfaceUnlock(s, .readOnly, nil)
        if let tag = srgb.copyPropertyList() { IOSurfaceSetValue(dst, kIOSurfaceColorSpace, tag) }
        return dst
    }

    /// Copies top-row-first RGBA8 `data` into a fresh `IOSurface` tagged sRGB for zero-upload `CALayer.contents`.
    private static func surface(from data: Data, w: Int, h: Int) -> IOSurface? {
        guard let dst = IOSurface(properties: [.width: w, .height: h, .bytesPerElement: 4, .pixelFormat: 0x5247_4241 /* 'RGBA' */]) else { return nil }
        dst.lock(options: [], seed: nil)
        let dbpr = dst.bytesPerRow, row = w * 4, dstBase = dst.baseAddress
        data.withUnsafeBytes { src in
            let srcBase = src.baseAddress!
            if dbpr == row {
                dstBase.copyMemory(from: srcBase, byteCount: row * h)
            } else if h >= 64 {
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    (dstBase + y * dbpr).copyMemory(from: srcBase + y * row, byteCount: row)
                }
            } else {
                for y in 0..<h { (dstBase + y * dbpr).copyMemory(from: srcBase + y * row, byteCount: row) }
            }
        }
        dst.unlock(options: [], seed: nil)
        if let tag = srgb.copyPropertyList() { IOSurfaceSetValue(dst, kIOSurfaceColorSpace, tag) }
        return dst
    }

    /// `picture` with `glasses` (points; `k` pixels a point) drawn over it by the helper: an image of the same size, or
    /// nil (no helper, or not within `timeout`: the result is dropped).
    func draw(_ glasses: [SimGlassRequest], over picture: CGImage, k: CGFloat, timeout: TimeInterval) -> CGImage? {
        guard let (w, h, pixels) = Self.pixels(picture) else { return nil }
        return draw(glasses, pixels: pixels, w: w, h: h, k: k, timeout: timeout)
    }

    /// As `draw(_:over:…)`, over `pixels` already in the helper's format (premultiplied RGBA8 sRGB, `w` × `h`, top row
    /// first, `w * 4` bytes a row).
    func draw(_ glasses: [SimGlassRequest], pixels: Data, w: Int, h: Int, k: CGFloat, timeout: TimeInterval) -> CGImage? {
        guard w > 0, h > 0, pixels.count == w * h * 4 else { return nil }
        let done = DispatchSemaphore(value: 0)
        let out = Box()
        io.async {
            out.data = self.exchange(w: w, h: h, k: k, glasses: glasses, pixels: pixels)
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success, let data = out.data else { return nil }
        return Self.image(data, w: w, h: h)
    }

    /// Zero-copy stack path: writes directly into the helper's shared input IOSurface and optionally patches directly
    /// from its shared output IOSurface.
    func drawDirect(_ glasses: [SimGlassRequest], w: Int, h: Int, k: CGFloat, timeout: TimeInterval,
                    fill: @escaping (UnsafeMutableRawPointer, Int) -> Bool,
                    onOutput: ((IOSurfaceRef, Int, Int) -> CGImage?)? = nil) -> (patched: CGImage?, piece: CGImage?)? {
        guard w > 0, h > 0 else { return nil }
        let done = DispatchSemaphore(value: 0)
        let out = DirectBox()
        io.async {
            out.result = self.exchangeDirect(w: w, h: h, k: k, glasses: glasses, fill: fill, onOutput: onOutput)
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success, let res = out.result else { return nil }
        if let patched = res.patched { return (patched, nil) }
        guard let data = res.data, let img = Self.image(data, w: w, h: h) else { return nil }
        return (nil, img)
    }

    /// As `draw`, without waiting: the result on the main thread. Only the latest request of a `slot` still waiting is
    /// sent (a drag asks for a frame per event).
    func drawLatest(_ glasses: [SimGlassRequest], over picture: CGImage, k: CGFloat, slot: String, completion: @escaping @MainActor (CGImage?) -> Void) {
        let ticket = lock.withLock { () -> Int in latest[slot, default: 0] += 1; return latest[slot]! }
        io.async {
            guard self.lock.withLock({ self.latest[slot] == ticket }) else { return }
            var image: CGImage?
            if let (w, h, pixels) = Self.pixels(picture),
               let data = self.exchange(w: w, h: h, k: k, glasses: glasses, pixels: pixels) {
                image = Self.image(data, w: w, h: h)
            }
            let result = image
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(result) } }
        }
    }

    /// Off-main-thread snapshot + helper draw: renders the detached `root` layer tree on `io` directly into the helper's
    /// shared IOSurface when available, skipping superseded frames before doing any GPU work.
    func drawLatest(_ glasses: [SimGlassRequest], root: CALayer, content: CALayer, view: CGRect, w: Int, h: Int, k: CGFloat,
                    slot: String, dump: ((CGImage?, CGImage?) -> Void)? = nil, completion: @escaping @MainActor (AnyObject?) -> Void) {
        let ticket = lock.withLock { () -> Int in latest[slot, default: 0] += 1; return latest[slot]! }
        io.async {
            guard self.lock.withLock({ self.latest[slot] == ticket }) else { return }
            let contents = self.exchangeSnapshot(w: w, h: h, k: k, glasses: glasses, root: root, content: content, view: view, dump: dump)
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(contents) } }
        }
    }
    private var latest: [String: Int] = [:]
    private final class Box: @unchecked Sendable { var data: Data? }
    private final class DirectBox: @unchecked Sendable { var result: (patched: CGImage?, data: Data?)? }

    // MARK: Pixels

    static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    static let timeLog = LaunchEnvironment.values["VITRO_SIMTIME"] != nil

    /// Draws `image` into the 8-bit sRGB `ctx` with extended values clipped, not tone mapped. The renderer's images
    /// say they have HDR content (content headroom 1.2), and since macOS 15 drawing such an image into an SDR context
    /// tone maps all of it, a few levels darker (255,224,75 → 249,218,75): the helper's piece laid back into the
    /// picture showed as a darker square around the glass. A copy that says SDR (headroom 1) is drawn as it is.
    /// (`draw(_:in:by:options:)` with no tone mapping draws nothing and returns false, whatever the image.)
    static func drawClipped(_ image: CGImage, in rect: CGRect, into ctx: CGContext) {
        ctx.draw(Rasterizer.sdr(image), in: rect)
    }

    /// An image as the helper takes it: premultiplied RGBA8 in sRGB, top row first (extended values clipped).
    static func pixels(_ image: CGImage) -> (Int, Int, Data)? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, w <= 16384, h <= 16384 else { return nil }
        var data = Data(count: w * h * 4)
        let ok = data.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: srgb,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            drawClipped(image, in: CGRect(x: 0, y: 0, width: w, height: h), into: ctx)
            return true
        }
        return ok ? (w, h, data) : nil
    }

    static func image(_ data: Data, w: Int, h: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: srgb,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: Files

    /// Contents/Helpers in the app; .build/simglass for a bare build's binary (somewhere under .build).
    static let helpersDirectory: URL? = {
        var candidates = [Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")]
        var dir = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        while let d = dir, d.path != "/" {
            if d.lastPathComponent == ".build" { candidates.append(d.appendingPathComponent("simglass")); break }
            dir = d.deletingLastPathComponent()
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.appendingPathComponent("vitro-simglass-host").path) }
    }()

    /// Where the two iOS-simulator files (vitro-simglass and its shim) are: beside the host in a development build; in a
    /// release (release.sh), unpacked from Contents/Resources/SimGlass.zip into Caches. A notarized app can't carry them
    /// as code: the notary service issues no ticket for iOS-simulator binaries, and Gatekeeper then rejects the whole
    /// app as unnotarized (2026-12-09). Unpacked without quarantine, as files the app made itself.
    static let simulatorDirectory: URL? = {
        let fm = FileManager.default
        func complete(_ dir: URL) -> Bool {
            fm.isExecutableFile(atPath: dir.appendingPathComponent("vitro-simglass").path)
                && fm.fileExists(atPath: dir.appendingPathComponent("vitro-simglass-shim.dylib").path)
        }
        if let helpers = helpersDirectory, complete(helpers) { return helpers }
        guard let zip = Bundle.main.url(forResource: "SimGlass", withExtension: "zip"),
              let size = (try? fm.attributesOfItem(atPath: zip.path))?[.size] as? Int,
              let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        let dir = caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "io.github.jhao941.Vitro")
            .appendingPathComponent("SimGlass/helper-\(build)-\(size)")
        if complete(dir) { return dir }
        // Unpacked beside it, then moved into place, so a half-written folder is never used.
        let partial = dir.deletingLastPathComponent().appendingPathComponent(".unpacking-\(getpid())")
        try? fm.removeItem(at: partial)
        try? fm.createDirectory(at: partial, withIntermediateDirectories: true)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", "--noqtn", zip.path, partial.path]
        guard (try? ditto.run()) != nil else { return nil }
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0, complete(partial) else { try? fm.removeItem(at: partial); return nil }
        try? fm.removeItem(at: dir)
        guard (try? fm.moveItem(at: partial, to: dir)) != nil || complete(dir) else { try? fm.removeItem(at: partial); return nil }
        try? fm.removeItem(at: partial)
        return dir
    }()

    /// The helper's home: Caches, so the shaders Metal compiles for a runtime stay for the next launch.
    static func homeDirectory(_ r: SimGlassRuntime) -> String {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "io.github.jhao941.Vitro").appendingPathComponent("SimGlass/iOS-\(r.version)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    static func logPath(_ r: SimGlassRuntime) -> String {
        (NSTemporaryDirectory() as NSString).appendingPathComponent("vitro-simglass-\(r.version).log")
    }
}

// MARK: - Vitro's side

@MainActor enum SimGlass {
    private static var clients: [String: SimGlassClient] = [:]

    /// Whether this Mac can draw iOS glass at all (a runtime and the helper).
    static var isAvailable: Bool { !SimGlassRuntime.installed.isEmpty && SimGlassClient.helpersDirectory != nil }

    /// The helper for `version`'s runtime (nil: not installed, or no helper).
    static func client(_ version: String) -> SimGlassClient? {
        if let c = clients[version] { return c }
        guard SimGlassClient.helpersDirectory != nil, let r = SimGlassRuntime.named(version) else { return nil }
        let c = SimGlassClient(runtime: r)
        clients[version] = c
        return c
    }

    /// The helper for a group's settings when its preset is an iOS one (started if it was not).
    static func client(for settings: SystemGlassSettings) -> SimGlassClient? {
        guard let (version, _) = SimGlassID.parse(settings.preset), let c = client(version) else { return nil }
        if c.state == .idle { c.start() }
        return c
    }

    /// The helper's glass for a group: kind, light or dark (as the macOS presets), tint.
    static func request(_ settings: SystemGlassSettings, scene: SceneDocument, shapes: [SimGlassRequest.Shape]) -> SimGlassRequest? {
        guard let (_, kind) = SimGlassID.parse(settings.preset) else { return nil }
        // The dial's Auto (0) keeps the runtime's own light; otherwise the key light comes from where the dial says, as
        // the Icon Glass groups' (the macOS presets, lit from the top, are turned by as much).
        let b = settings.lightBearing(scene: scene.lightAngle)
        // The Liquid Glass slider: the group's, else this Mac's (the simulator's own setting is not the user's).
        return SimGlassRequest(kind: kind, dark: settings.isDark(scene: scene), tint: settings.tint, light: b == 0 ? nil : b,
                               diffusion: settings.diffusion ?? GlassDiffusion.system, shapes: shapes, scale: CGFloat(settings.glassScale))
    }

    /// Every helper `doc`'s System Glass needs, started; `then` once each is ready or has failed (at most `timeout`).
    static func prepare(_ doc: SceneDocument, timeout: TimeInterval = 30, then done: @escaping @MainActor () -> Void) {
        let needed = doc.groups.filter { $0.usesSystemGlass && $0.visible }.compactMap { client(for: $0.glassSettings) }
        let waiting = needed.filter { $0.state == .starting || $0.state == .idle }
        guard !waiting.isEmpty else { return done() }
        let deadline = Date().addingTimeInterval(timeout)
        var token: NSObjectProtocol?
        var finished = false
        func check() {
            guard !finished else { return }
            if Date() >= deadline || waiting.allSatisfy({ $0.state == .ready || { if case .failed = $0.state { true } else { false } }($0) }) {
                finished = true
                token.map(NotificationCenter.default.removeObserver)
                done()
            }
        }
        token = NotificationCenter.default.addObserver(forName: SimGlassClient.changed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { check() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { MainActor.assumeIsolated { check() } }
        check()
    }

    /// A word on a group's iOS glass for the inspector: starting, failed, or nil (drawing, or not iOS).
    static func status(_ settings: SystemGlassSettings) -> String? {
        guard let (version, kind) = SimGlassID.parse(settings.preset) else { return nil }
        guard SimGlassRuntime.named(version) != nil else {
            return "iOS \(version) isn’t installed on this Mac (Xcode ▸ Settings ▸ Components): shown as macOS’s \(SimGlassID.kindName(kind))."
        }
        guard let c = client(version) else { return "Vitro’s simulator helper is missing: shown as macOS’s \(SimGlassID.kindName(kind))." }
        switch c.state {
        case .idle, .starting: return "Starting iOS \(version)… (macOS’s \(SimGlassID.kindName(kind)) meanwhile)"
        case .failed(let why): return why
        case .ready: return c.kinds.contains(kind) ? nil : "iOS \(version) has no \(SimGlassID.kindName(kind)) glass: drawn as Regular."
        }
    }
}

extension SceneDocument {
    /// The shapes of the group at `gi` for the helper, in scene units moved by `offset` (its visible layers: a shape as
    /// a rounded rectangle, anything else as its outline), as `systemGlassElements` has them.
    @MainActor func simGlassShapes(group gi: Int, offset: CGPoint) -> [SimGlassRequest.Shape] {
        let g = groups[gi]
        var t = CGAffineTransform(translationX: offset.x, y: offset.y)
        var shapes: [SimGlassRequest.Shape] = []
        for (li, l) in g.layers.enumerated() where l.visible {
            if l.kind == .shape, l.shapeKind == .rectangle {
                let f = frame(of: l, in: g)
                shapes.append(.roundedRect(f.offsetBy(dx: offset.x, dy: offset.y), radius: min(l.radius * l.scale * g.scale, min(f.width, f.height) / 2), continuous: l.shapeContinuous))
            } else if let p = ShapeOutlines.shared.shape(self, gi, li).copy(using: &t), !p.boundingBoxOfPath.isEmpty {
                shapes.append(.path(p))
            }
        }
        return shapes
    }

    /// The group at `gi` as the helper draws it, when its preset is an iOS one and the helper can: the request (scene
    /// units moved by `offset`) and the helper.
    @MainActor func simGlass(group gi: Int, settings: SystemGlassSettings, offset: CGPoint) -> (request: SimGlassRequest, client: SimGlassClient)? {
        guard let client = SimGlass.client(for: settings),
              let r = SimGlass.request(settings, scene: self, shapes: simGlassShapes(group: gi, offset: offset)), !r.shapes.isEmpty else { return nil }
        return (r, client)
    }
}

extension SimGlassRequest {
    /// The pixels these shapes draw in (theirs, with 64 units to spare for shadows and refraction), `k` pixels a unit,
    /// its width and height rounded up to a multiple of 32 pixels. A glass dragged by a fraction of a pixel made its
    /// piece a pixel wider or narrower from frame to frame (322, 321, 322 …), and each new size cost the helper a new
    /// texture and about 100 ms for the first frame drawn into it (2026-12-03): the glass jumped while the selection
    /// ring followed the pointer.
    func area(k: CGFloat) -> CGRect {
        let b = bounds
        guard !b.isNull else { return .null }
        let m = 64 * k * scale   // (a Scale's shadow reaches that much further)
        let r = CGRect(x: b.minX * k, y: b.minY * k, width: b.width * k, height: b.height * k).insetBy(dx: -m, dy: -m).integral
        let w = (r.width / 32).rounded(.up) * 32, h = (r.height / 32).rounded(.up) * 32
        return CGRect(x: r.minX - ((w - r.width) / 2).rounded(.down), y: r.minY - ((h - r.height) / 2).rounded(.down), width: w, height: h)
    }
}
