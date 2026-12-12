import AppKit

/// --mipmapcheck: a plane of the exploded view turned through its range, drawn by Core Animation with the filter the
/// view picks (`ExplodeProjection.mipmapsFit`) and with linear filtering: never much coarser. Trilinear everywhere must
/// fail, or the check no longer sees what it is for.
extension SelfTest {
    static func runMipmapCheck() {
        let side = 1024, u = Double(side)
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: Rasterizer.sRGB,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 0.1, alpha: 1))
        ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: u, height: u), cornerWidth: u * 0.22, cornerHeight: u * 0.22, transform: nil))
        ctx.fillPath()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
        ctx.setLineWidth(60)
        ctx.strokeEllipse(in: CGRect(x: u * 0.2, y: u * 0.2, width: u * 0.6, height: u * 0.6))
        ctx.strokeLineSegments(between: [CGPoint(x: u * 0.3, y: u * 0.25), CGPoint(x: u * 0.7, y: u * 0.75)])
        let image = ctx.makeImage()!

        var failed = false
        func check(_ name: String, _ ok: Bool, _ detail: String) {
            if !ok { failed = true }
            print("\(ok ? "ok" : "FAIL") \(name): \(detail)")
        }
        // Views of a window's shape, in pixels; the stack in the middle, and off it (the sidebars, the view panned).
        for (size, center) in [(CGSize(width: 1475, height: 860), CGPoint(x: 737, y: 430)), (CGSize(width: 1100, height: 860), CGPoint(x: 700, y: 520))] {
            let root = CALayer()
            root.anchorPoint = .zero
            root.bounds = CGRect(origin: .zero, size: size)
            root.isGeometryFlipped = true   // as a flipped view in a window
            root.backgroundColor = CGColor(gray: 0.5, alpha: 1)
            let plane = CALayer()
            plane.anchorPoint = .zero
            plane.bounds = CGRect(x: 0, y: 0, width: u, height: u)
            plane.contentsGravity = .resize
            plane.contents = image
            root.addSublayer(plane)
            let k = 0.487
            func draw(_ filter: CALayerContentsFilter, _ m: CATransform3D) -> CGImage? {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                plane.minificationFilter = filter
                plane.transform = m
                CATransaction.commit()
                return OffscreenLayers.render(root, size: size)
            }
            var picked = (error: 0.0, at: ""), always = (error: 0.0, at: ""), views = 0, trilinear = 0
            for yaw in stride(from: -80.0, through: 80, by: 4) {
                for pitch in [-40.0, -16, -8, 0, 8, 12, 15, 16, 18, 20, 24, 40] {
                    let p = ExplodeProjection(canvas: CGSize(width: u, height: u), k: k, center: center, yaw: yaw * .pi / 180, pitch: pitch * .pi / 180,
                                              spacing: 0, depths: [0], distance: 3.2 * u * k)
                    let m = p.transform(plane: 0)
                    let fits = p.mipmapsFit(m, origin: CGPoint(x: 0, y: size.height))
                    guard let linear = draw(.linear, m), let mip = draw(.trilinear, m) else { print("FAIL nothing drawn"); exit(1) }
                    let e = meanDifference(linear, mip), at = "yaw \(Int(yaw)) pitch \(Int(pitch))"
                    views += 1
                    if fits { trilinear += 1 }
                    if fits, e > picked.error { picked = (e, at) }
                    if e > always.error { always = (e, at) }
                }
            }
            let name = "\(Int(size.width))×\(Int(size.height))"
            check("\(name) as picked", picked.error < 0.0015, String(format: "at most %.5f from linear (%@), trilinear in %d of %d views", picked.error, picked.at, trilinear, views))
            check("\(name) always trilinear is caught", always.error > 0.003, String(format: "%.5f at %@", always.error, always.at))
        }
        // The default view keeps its mipmaps (fine lines shimmer without).
        let d = ExplodeProjection(canvas: CGSize(width: u, height: u), k: 0.487, center: CGPoint(x: 737, y: 430), yaw: ExplodeCamera.defaultYaw * .pi / 180,
                                  pitch: ExplodeCamera.defaultPitch * .pi / 180, spacing: 110, depths: [0, 1, 2], distance: 3.2 * u * 0.487)
        check("default view", (0..<3).allSatisfy { d.mipmapsFit(d.transform(plane: $0), origin: CGPoint(x: 0, y: 860)) }, "trilinear")
        exit(failed ? 1 : 0)
    }
}
