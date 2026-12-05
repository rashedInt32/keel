import AppKit
import ImageIO

// mkicon OUTDIR : draws the app icon into an .iconset folder.
// A dark tile with a hull, its deck line and the keel below it.
let out = CommandLine.arguments[1]
let cs = CGColorSpace(name: CGColorSpace.sRGB)!

func rgb(_ hex: Int) -> CGColor {
    CGColor(colorSpace: cs, components: [CGFloat((hex >> 16) & 0xff) / 255, CGFloat((hex >> 8) & 0xff) / 255, CGFloat(hex & 0xff) / 255, 1])!
}

func draw(_ px: Int, _ name: String) {
    let ctx = CGContext(
        data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(px) / 1024
    ctx.scaleBy(x: s, y: s)

    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    ctx.saveGState()
    ctx.addPath(tile)
    ctx.clip()
    let bg = CGGradient(colorsSpace: cs, colors: [rgb(0x16283f), rgb(0x040b15)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()

    let g = CGMutablePath()
    g.move(to: CGPoint(x: 286, y: 646))
    g.addLine(to: CGPoint(x: 738, y: 646))
    g.move(to: CGPoint(x: 286, y: 646))
    g.addCurve(to: CGPoint(x: 512, y: 432), control1: CGPoint(x: 296, y: 520), control2: CGPoint(x: 396, y: 432))
    g.addCurve(to: CGPoint(x: 738, y: 646), control1: CGPoint(x: 628, y: 432), control2: CGPoint(x: 728, y: 520))
    g.move(to: CGPoint(x: 512, y: 432))
    g.addLine(to: CGPoint(x: 512, y: 292))
    ctx.setLineWidth(48)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.addPath(g)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let ink = CGGradient(colorsSpace: cs, colors: [rgb(0xbf82ff), rgb(0xaef455)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(ink, start: CGPoint(x: 262, y: 512), end: CGPoint(x: 762, y: 512), options: [])

    let url = URL(fileURLWithPath: out).appendingPathComponent(name)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
}

for base in [16, 32, 128, 256, 512] {
    draw(base, "icon_\(base)x\(base).png")
    draw(base * 2, "icon_\(base)x\(base)@2x.png")
}
