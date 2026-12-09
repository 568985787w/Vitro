import AppKit
import CoreImage
// glow out.png rainbow|vitro cx size radius blur [width]: a rounded square centred at (cx, 400) on a 1280×800 canvas, blurred into a glow.
// rainbow: prism.icon's six colours as bands tilted like the beams, red and purple wider so they show past the folder.
// vitro: the app icon's own colours, blue at the top left, pink at the right, white at the bottom.
let a = CommandLine.arguments
let mode = a[2], cx = CGFloat(Double(a[3])!), S = CGFloat(Double(a[4])!), R = CGFloat(Double(a[5])!), B = Double(a[6])!
let BW = a.count > 7 ? CGFloat(Double(a[7])!) : S   // wider than tall: the middle bands show at the folder's sides
let W = 1280, H = 800, cy: CGFloat = 400
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.translateBy(x: 0, y: CGFloat(H)); ctx.scaleBy(x: 1, y: -1)   // top-left origin, as the scene
func color(_ h: Int, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: CGFloat(h >> 16) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a) }
let box = CGRect(x: cx - BW / 2, y: cy - S / 2, width: BW, height: S)
ctx.addPath(CGPath(roundedRect: box, cornerWidth: R, cornerHeight: R, transform: nil)); ctx.clip()
if mode == "rainbow" {
    let hex = [0xd1232e, 0xe07a26, 0xf9dd00, 0x57a243, 0x009acc, 0x8f6fe0]   // purple lifted: screened over the dark it barely shows
    let weight: [CGFloat] = [1.25, 0.9, 0.8, 1.1, 1.25, 1.4]
    ctx.translateBy(x: cx, y: cy); ctx.rotate(by: atan2(107.2, 565.7))   // the beams' slope
    var y = -S / 2; let unit = S / weight.reduce(0, +)
    for (i, h) in hex.enumerated() {
        let top = i == 0 ? -S : y, bottom = i == 5 ? S : y + weight[i] * unit   // the outer bands run on past the corners
        ctx.setFillColor(color(h)); ctx.fill(CGRect(x: -BW, y: top, width: 2 * BW, height: bottom - top + 0.5))
        y += weight[i] * unit
    }
} else {
    let g = CGGradient(colorsSpace: cs, colors: [color(0x3f7cf2), color(0x9d9cf0), color(0xf08cc4)] as CFArray, locations: [0, 0.5, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: box.minX, y: box.minY), end: CGPoint(x: box.maxX, y: box.midY), options: [])
    let w = CGGradient(colorsSpace: cs, colors: [color(0xffffff, 0), color(0xffffff, 0.85)] as CFArray, locations: [0.35, 1])!
    ctx.drawLinearGradient(w, start: CGPoint(x: cx, y: box.minY), end: CGPoint(x: cx, y: box.maxY), options: [])
}
let img = CIImage(cgImage: ctx.makeImage()!)
let out = img.clampedToExtent().applyingGaussianBlur(sigma: B).cropped(to: img.extent)
let rep = NSBitmapImageRep(cgImage: CIContext().createCGImage(out, from: img.extent, format: .RGBA8, colorSpace: cs)!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[1]))
