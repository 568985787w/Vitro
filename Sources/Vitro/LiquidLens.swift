import AppKit
import SwiftUI

/// The Liquid Glass lens macOS draws for a native slider thumb while it is dragged (AppKit's private
/// LiftLayer), rebuilt from the same private Core Animation pieces so the shape can be anything:
/// one SDF shape shared through portals, and backdrops with displacementMap (refraction),
/// glassBackground (inner refraction, shadow, ring shadow), glassForeground (edge aberration)
/// and a key/fill highlight. Values are AppKit's for a 30×25 lens; lengths scale with the size.
enum LiquidLens {
    static var isAvailable: Bool {
        ["CABackdropLayer", "CAPortalLayer", "CASDFLayer", "CASDFElementLayer", "CASDFGlassDisplacementEffect",
         "CASDFOutputEffect", "CASDFKeyFillHighlightEffect", "CAFilter"].allSatisfy { NSClassFromString($0) != nil }
    }

    /// A lens layer of `size`; `radius` nil makes a circle or capsule.
    static func layer(size: CGSize, radius: CGFloat? = nil, refraction: CGFloat = 1) -> CALayer {
        let bounds = CGRect(origin: .zero, size: size)
        let s = min(size.width, size.height) / 25
        let root = CALayer()
        root.frame = bounds
        root.allowsGroupOpacity = false
        root.setValue(false, forKey: "allowsGroupBlending")

        // The SDF source lives in the first shape layer; the others mirror it through portals.
        let source = CALayer()
        source.frame = .zero
        let element = make("CASDFElementLayer") ?? CALayer()
        element.frame = bounds
        element.cornerRadius = radius ?? min(size.width, size.height) / 2
        element.cornerCurve = .continuous
        element.setValue("bounds", forKey: "mode")
        element.setValue("union", forKey: "operation")
        element.setValue(true, forKey: "hitTestsAsFill")
        source.addSublayer(element)

        func shape(_ effect: NSObject?, name: String = "@0", owns: Bool = false) -> CALayer {
            let sdf = make("CASDFLayer") ?? CALayer()
            sdf.name = name
            sdf.frame = bounds
            if let effect { sdf.setValue(effect, forKey: "effect") }
            if owns { sdf.addSublayer(source) }
            else if let portal = make("CAPortalLayer") {
                portal.setValue(source, forKey: "sourceLayer")
                sdf.addSublayer(portal)
            }
            return sdf
        }
        func backdrop(_ name: String, _ filter: NSObject?, _ child: CALayer, margin: CGFloat, serverAware: Bool) -> CALayer {
            let b = make("CABackdropLayer") ?? CALayer()
            b.name = name
            b.frame = bounds
            b.allowsGroupOpacity = false
            b.setValue(false, forKey: "allowsGroupBlending")
            b.setValue(margin, forKey: "marginWidth")
            b.setValue(serverAware, forKey: "windowServerAware")
            b.setValue(true, forKey: "sourceSublayerDefinesBounds")
            b.setValue(true, forKey: "allowsFilteredLuma")
            if let filter { b.setValue([filter], forKey: "filters") }
            b.addSublayer(child)
            return b
        }

        let displacement = object("CASDFGlassDisplacementEffect", ["height": 0, "curvature": 1, "angle": 0, "maskOffset": 0])
        root.addSublayer(backdrop("@0", filter("displacementMap", ["inputAmount": 6.25 * s * refraction, "inputSourceSublayerName": "@0"]),
                                  shape(displacement, owns: true), margin: 6.25 * s * refraction, serverAware: true))

        var background: [String: Any] = [
            "inputBleedAmount": 0,
            "inputBleedBlurRadius": 0,
            "inputBleedColorMatrixBlack": 0,
            "inputBleedColorMatrixFillColor": color(0, 0, 0, 0),
            "inputBleedColorMatrixSaturation": 1,
            "inputBleedColorMatrixWhite": 1,
            "inputBleedDarkenBlend": 1,
            "inputBleedDistance0": 1,
            "inputBleedDistance1": 0,
            "inputBleedHeight": 0,
            "inputBleedOpacity": 0,
            "inputBlurDistance0": -10,
            "inputBlurDistance1": 0,
            "inputBlurDistance2": 0,
            "inputBlurDistance3": 0,
            "inputBlurFillBlurRadius": 0,
            "inputBlurFillDarkenOpacity": 0,
            "inputBlurFillLightenOpacity": 0,
            "inputBlurFillNormalOpacity": 0,
            "inputBlurOpacity0": 0,
            "inputBlurOpacity1": 0,
            "inputBlurOpacity2": 0,
            "inputBlurOpacity3": 0,
            "inputBlurRadius": 0,
            "inputFaceColorMatrixBlack": 0.1,
            "inputFaceColorMatrixFillColor": color(1, 1, 1, 0),
            "inputFaceColorMatrixMaxLuma": 1,
            "inputFaceColorMatrixMaxLumaSDR": 1,
            "inputFaceColorMatrixSaturation": 1,
            "inputFaceColorMatrixWhite": 1,
            "inputFaceOpacity": 1,
            "inputInnerRefractionAmount": -7.5,
            "inputInnerRefractionHeight": 4.500000000000001,
            "inputKeyFillHighlightAmount": 0.5,
            "inputKeyFillHighlightAngle": 1.570796326794897,
            "inputKeyFillHighlightColorBias": -0.3,
            "inputKeyFillHighlightEffectOffset": -1,
            "inputKeyFillHighlightHeight": 1,
            "inputKeyFillHighlightSpread": 1.570796326794897,
            "inputKeyFillHighlightSpreadSDR": 2.094395102393195,
            "inputMaxHeadroom": 9999,
            "inputOuterRefractionAmount": 0,
            "inputOuterRefractionHeight": 0,
            "inputRefractionDistance0": -1,
            "inputRefractionDistance1": 0,
            "inputRefractionOpacity": 0,
            "inputRingShadowBlurRadius": 3,
            "inputRingShadowMask": 0,
            "inputRingShadowOffset": 8,
            "inputRingShadowOpacity": 0.15,
            "inputRingShadowStrokeWidth": 4,
            "inputSDRGradientDistance0": 0,
            "inputSDRGradientDistance1": 0,
            "inputSDRHoldingToneEnabled": 0,
            "inputSDRHoldingToneWhite": 1,
            "inputSDRShadowOpacity": 0,
            "inputShadowAmount": 6.25,
            "inputShadowBlurRadius": 0,
            "inputShadowColorMatrixBlack": 0,
            "inputShadowColorMatrixFillColor": color(0.3375, 0.445147, 0.5625, 1),
            "inputShadowColorMatrixSaturation": 1,
            "inputShadowColorMatrixWhite": 1,
            "inputShadowDistanceOffset": 0,
            "inputShadowHeight": 0,
            "inputShadowOffset": NSValue(size: NSSize(width: 0, height: 7)),
            "inputShadowOpacity": 0.0018,
            "inputShadowRadius": 8,
            "inputShadowVibrancyContribution": 0
        ]
        for k in ["inputInnerRefractionAmount", "inputInnerRefractionHeight", "inputShadowAmount", "inputShadowRadius",
                  "inputRingShadowOffset", "inputRingShadowStrokeWidth", "inputRingShadowBlurRadius"] {
            if let v = background[k] as? Double { background[k] = v * s * (k.contains("Refraction") && k.contains("Amount") ? refraction : 1) }
        }
        background["inputShadowOffset"] = NSValue(size: NSSize(width: 0, height: 7 * s))
        background["inputSourceSublayerName"] = "@0"
        root.addSublayer(backdrop("@1", filter("glassBackground", background),
                                  shape(object("CASDFOutputEffect", ["minimum": -10000, "maximum": 8.950463938720569 * s])), margin: 1, serverAware: false))

        let foreground: [String: Any] = [
            "inputSourceSublayerName": "@0", "inputRefractionAmount": 0, "inputRefractionHeight": 0, "inputRefractionOffset": 0,
            "inputAberrationAmount": 0, "inputAberrationHeight": 0, "inputAberrationOffset": 13.88889 * s, "inputAberrationAngle": -0.2617993877991494,
            "inputEdgeStart": -5 * s, "inputEdgeEnd": 0, "inputEdgeOpacityStart": 1, "inputEdgeOpacityEnd": 0,
        ]
        root.addSublayer(backdrop("@3", filter("glassForeground", foreground),
                                  shape(object("CASDFOutputEffect", ["minimum": -10000, "maximum": 1])), margin: 0, serverAware: true))

        let white = color(1, 1, 1, 1)
        let highlight = object("CASDFKeyFillHighlightEffect", [
            "curvature": 0.75, "diffuseAmountScale": 0.15, "diffuseHeightScale": 8, "diffuseSpreadScale": 0.65, "global": 0,
            "fillAmount": 0.5, "fillAngle": Double.pi, "fillColor": white, "fillHeight": 1, "fillHeightOffset": 0, "fillHeightScale": 1,
            "fillSpread": 1.396263401595464, "fillSpreadOffset": 0, "fillSpreadScale": 1,
            "keyAmount": 0.5, "keyAngle": 0, "keyColor": white, "keyHeight": 1, "keyHeightOffset": 0, "keyHeightScale": 1,
            "keySpread": 1.396263401595464, "keySpreadOffset": 0, "keySpreadScale": 1,
        ])
        let lights = shape(highlight, name: "@4")
        var m: [Float] = [1.1202, -0.1894, -0.019, 0, 0.1471, -0.0563, 0.9871, -0.0191, 0, 0.1471, -0.0563, -0.1893, 1.1574, 0, 0.1471, 0, 0, 0, 1, 0]
        let matrix = NSValue(bytes: &m, objCType: "{CAColorMatrix=ffffffffffffffffffff}")
        if let f = filter("vibrantColorMatrix", ["inputColorMatrix": matrix, "inputClamp": 1]) { lights.setValue([f], forKey: "filters") }
        root.addSublayer(lights)
        return root
    }

    private static func make(_ name: String) -> CALayer? { (NSClassFromString(name) as? CALayer.Type)?.init() }
    private static func object(_ name: String, _ values: [String: Any]) -> NSObject? {
        guard let o = (NSClassFromString(name) as? NSObject.Type)?.init() else { return nil }
        for (k, v) in values { o.setValue(v, forKey: k) }
        return o
    }
    private static func filter(_ type: String, _ values: [String: Any]) -> NSObject? {
        guard let cls = NSClassFromString("CAFilter") as? NSObject.Type,
              let f = cls.perform(NSSelectorFromString("filterWithType:"), with: type)?.takeUnretainedValue() as? NSObject else { return nil }
        for (k, v) in values { f.setValue(v, forKey: k) }
        return f
    }
    private static func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.extendedSRGB)!, components: [r, g, b, a])!
    }
}

/// SwiftUI host for the lens; rebuilds when its size changes.
struct LiquidLensView: NSViewRepresentable {
    var radius: CGFloat? = nil
    final class Host: NSView {
        var radius: CGFloat?
        private var built: CGSize = .zero
        override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            guard bounds.size != built, bounds.width > 0 else { return }
            built = bounds.size
            layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
            layer?.addSublayer(LiquidLens.layer(size: bounds.size, radius: radius))
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Host { let h = Host(); h.radius = radius; return h }
    func updateNSView(_ v: Host, context: Context) {}
}
