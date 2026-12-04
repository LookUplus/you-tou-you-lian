import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// The Icon Composer layers and the legacy exports share the same artwork.
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let assetOutput = CommandLine.arguments.dropFirst(2).first.map { URL(fileURLWithPath: $0, isDirectory: true) }
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

func canvas() -> CGContext {
    CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 4096,
              space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

func rounded(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func fill(_ ctx: CGContext, _ path: CGPath, _ hex: UInt32) {
    ctx.setFillColor(color(hex))
    ctx.addPath(path)
    ctx.fillPath()
}

func gradient(_ ctx: CGContext, _ path: CGPath, top: UInt32, bottom: UInt32, upper: CGFloat, lower: CGFloat) {
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let colors = [color(top), color(bottom)] as CFArray
    let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 340, y: upper), end: CGPoint(x: 640, y: lower),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

func highlight(_ ctx: CGContext, _ path: CGPath, width: CGFloat, opacity: CGFloat) {
    ctx.setStrokeColor(color(0xF2F1F6).copy(alpha: opacity)!)
    ctx.setLineWidth(width)
    ctx.addPath(path)
    ctx.strokePath()
}

let card = rounded(216, 300, 592, 424, 93)

func drawCard(_ ctx: CGContext) {
    gradient(ctx, card, top: 0x585967, bottom: 0x2D3142, upper: 724, lower: 300)
}

func drawDetails(_ ctx: CGContext) {
    let portrait = CGRect(x: 279, y: 416, width: 192, height: 192)
    let circle = CGPath(ellipseIn: portrait, transform: nil)
    gradient(ctx, circle, top: 0xFCE6DD, bottom: 0xEF8354, upper: 608, lower: 416)
    ctx.saveGState()
    ctx.addPath(circle)
    ctx.clip()
    fill(ctx, CGPath(ellipseIn: CGRect(x: 345, y: 514, width: 60, height: 60), transform: nil), 0x2D3142)
    fill(ctx, rounded(322, 425, 106, 76, 38), 0x2D3142)
    ctx.restoreGState()
    fill(ctx, rounded(512, 552, 208, 30, 15), 0xF2F1F6)
    fill(ctx, rounded(512, 490, 148, 25, 12.5), 0xFCE6DD)
}

func drawBadge(_ ctx: CGContext) {
    let disk = CGPath(ellipseIn: CGRect(x: 618, y: 266, width: 171, height: 171), transform: nil)
    gradient(ctx, disk, top: 0xFFA579, bottom: 0xEF8354, upper: 437, lower: 266)
    ctx.setStrokeColor(color(0x2D3142))
    ctx.setLineWidth(16)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.move(to: CGPoint(x: 667, y: 352))
    ctx.addLine(to: CGPoint(x: 693, y: 326))
    ctx.addLine(to: CGPoint(x: 742, y: 375))
    ctx.strokePath()
}

func save(_ ctx: CGContext, to url: URL) {
    let image = ctx.makeImage()!
    let imageOutput = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(imageOutput, image, nil)
    precondition(CGImageDestinationFinalize(imageOutput), "Cannot write \(url.path)")
}

if let assets = assetOutput {
    for (name, draw) in [("Card", drawCard), ("Details", drawDetails), ("Verified", drawBadge)] {
        let ctx = canvas()
        draw(ctx)
        save(ctx, to: assets.appendingPathComponent(name + ".png"))
    }
}

for dark in [false, true] {
    let ctx = canvas()
    let tile = rounded(80, 80, 864, 864, 192)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x2D3142).copy(alpha: 0.22))
    fill(ctx, tile, dark ? 0x161616 : 0x585967)
    ctx.restoreGState()
    gradient(ctx, tile, top: dark ? 0x222222 : 0x585967, bottom: dark ? 0x101010 : 0x2D3142, upper: 944, lower: 80)
    if !dark { highlight(ctx, tile, width: 5, opacity: 0.36) }
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 20, color: color(0x2D3142).copy(alpha: 0.24))
    drawCard(ctx)
    ctx.restoreGState()
    if !dark { highlight(ctx, card, width: 5, opacity: 0.30) }
    drawDetails(ctx)
    drawBadge(ctx)
    save(ctx, to: output.appendingPathComponent(dark ? "AppIcon-dark.png" : "AppIcon.png"))
}
