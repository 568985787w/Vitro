import AppKit
import SwiftUI
import GlassRenderer

/// The Liquid Glass slider of System Settings (macOS and iOS 27: from clear to tinted), for one glass.
///
/// The system's setting is the global default `NSGlassTintAmount`, 0…1, 0.5 the default; each app reads it once.
/// SwiftUI has it per view as well: the private environment value `glassDiffusion` (`_Glass.Diffusion`, a `Float?`:
/// `.amount(x)`, nil the system's). Measured 2026-12-04: a glass given an amount has the layer values the system's
/// slider gives at that amount. AppKit's `NSGlassEffectView` has no such setting. Neither is in the SDK: called through
/// the symbols (`GRSwiftSetIndirect`), as the private `_Glass` statics are.
enum GlassDiffusion {
    /// What the system's slider is set to (0.5 when it was never moved): as read at launch or by the last `refresh()`.
    static var system: Double {
        lock.lock()
        defer { lock.unlock() }
        if known == nil { known = read() }
        return known!
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: Double?

    /// Reads the system's setting again (Vitro coming to the front: it may have been moved meanwhile). True if it changed.
    @discardableResult
    static func refresh() -> Bool {
        let now = read()
        lock.lock()
        defer { lock.unlock() }
        let changed = known != nil && known != now
        known = now
        return changed
    }

    private static func read() -> Double {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        let v = CFPreferencesCopyValue("NSGlassTintAmount" as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        if let n = v as? NSNumber { return min(max(n.doubleValue, 0), 1) }
        if let s = v as? String, let x = Double(s) { return min(max(x, 0), 1) }
        return 0.5
    }

    private static let me = dlopen(nil, RTLD_NOW)
    private static let setter = dlsym(me, "$s7SwiftUI17EnvironmentValuesVAAE14glassDiffusionAA6_GlassV0F0Vvs")
    private static let amount = dlsym(me, "$s7SwiftUI6_GlassV9DiffusionV6amountyAESfFZ")
    /// The value's size, checked against what the setter is given (a `Float?`, 5 bytes, when measured).
    private static let fits: Bool = {
        typealias Accessor = @convention(c) (Int) -> UnsafeRawPointer
        guard let a = dlsym(me, "$s7SwiftUI6_GlassV9DiffusionVMa") else { return false }
        let metadata = unsafeBitCast(a, to: Accessor.self)(0)
        let witnesses = metadata.load(fromByteOffset: -8, as: UnsafeRawPointer.self)
        return witnesses.load(fromByteOffset: 64, as: Int.self) <= 64
    }()

    /// Whether this system's SwiftUI has the setting.
    static var isAvailable: Bool { setter != nil && amount != nil && fits }

    /// Values `t` of the way from `a` to `b`: numbers and the components of colours, sizes and matrices in a straight
    /// line, as the system's go between the slider's middle and either end (`--diffusionprobe`, 2026-12-04: 20 SwiftUI
    /// glasses at six points between, light and dark, all exact but two values). The blur fill's radius steps; the
    /// backdrop's capture scale steps between powers of two, here at the nearest (off by one step at 33 of 240 points:
    /// the sharpness of what the blur starts from); anything else, or a key only one side has, from the nearer side.
    static func mix(_ a: [String: GlassValue], _ b: [String: GlassValue], _ t: Double) -> [String: GlassValue] {
        if t <= 0 { return a }
        if t >= 1 { return b }
        var out = a
        for (k, y) in b {
            guard let x = a[k], x.kind == y.kind, x.v.count == y.v.count else { if t >= 0.5 || a[k] == nil { out[k] = y }; continue }
            if k.hasSuffix("inputBlurFillBlurRadius"), x.number == 0 || y.number == 0 {
                // The blur fill's radius is there as soon as the fill is (its opacity rises in a straight line).
                out[k] = .number(max(x.number, y.number))
            } else if k.hasSuffix("backdrop.scale"), x.number > 0, y.number > 0 {
                // What is behind is captured at a power of two of the resolution: the one nearest (by its exponent).
                out[k] = .number(pow(2, (log2(x.number) + (log2(y.number) - log2(x.number)) * t).rounded()))
            } else {
                out[k] = GlassValue(kind: x.kind, v: zip(x.v, y.v).map { $0 + ($1 - $0) * t })
            }
        }
        if t >= 0.5 { for k in a.keys where b[k] == nil { out[k] = nil } }
        return out
    }

    /// `env` with the glass's amount (0…1). False when the system has no such setting.
    @discardableResult
    static func set(_ x: Double, in env: inout EnvironmentValues) -> Bool {
        guard isAvailable, let setter, let amount else { return false }
        var value = (UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0))   // 64 bytes
        withUnsafeMutableBytes(of: &value) { out in
            GRSwiftStaticFloatIndirect(amount, out.baseAddress!, Float(min(max(x, 0), 1)))
            withUnsafeMutablePointer(to: &env) { GRSwiftSetIndirect(setter, UnsafeMutableRawPointer($0), out.baseAddress!) }
        }
        return true
    }
}

extension View {
    /// The glass in this view at `amount` of System Settings' Liquid Glass slider (nil: the system's).
    func glassDiffusion(_ amount: Double?) -> some View {
        transformEnvironment(\.self) { env in if let amount { GlassDiffusion.set(amount, in: &env) } }
    }
}
