// Draws the app icon (1024×1024 PNG): blue rounded tile, white battery with green charge bars,
// wireless arcs above. Original artwork drawn with Core Graphics (no SF Symbols or logos).
// Usage: swift scripts/make-icon.swift <output.png>
import AppKit

let canvas: CGFloat = 1024
// macOS icon grid: the tile is 824pt inside a 1024pt canvas, corner radius ~22.5% of the tile.
let tileInset: CGFloat = 100
let tileRadius: CGFloat = 185

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func drawTile(_ ctx: CGContext) {
    let tile = CGRect(x: tileInset, y: tileInset, width: canvas - 2 * tileInset, height: canvas - 2 * tileInset)
    let path = CGPath(roundedRect: tile, cornerWidth: tileRadius, cornerHeight: tileRadius, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x000000, 0.3))
    ctx.addPath(path)
    ctx.setFillColor(color(0x1E5BD8))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: [color(0x4FB8FF), color(0x1E5BD8)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])
    ctx.restoreGState()
}

func drawBattery(_ ctx: CGContext) {
    let body = CGRect(x: 221, y: 300, width: 520, height: 270)
    let lineWidth: CGFloat = 34
    ctx.setStrokeColor(color(0xFFFFFF))
    ctx.setLineWidth(lineWidth)
    ctx.addPath(CGPath(roundedRect: body, cornerWidth: 64, cornerHeight: 64, transform: nil))
    ctx.strokePath()

    // Terminal nub on the right.
    let nub = CGRect(x: body.maxX + 22, y: body.midY - 55, width: 40, height: 110)
    ctx.setFillColor(color(0xFFFFFF))
    ctx.addPath(CGPath(roundedRect: nub, cornerWidth: 18, cornerHeight: 18, transform: nil))
    ctx.fillPath()

    // Three charge bars inside.
    let inner = body.insetBy(dx: lineWidth / 2 + 26, dy: lineWidth / 2 + 26)
    let gap: CGFloat = 22
    let barWidth = (inner.width - 2 * gap) / 3
    ctx.setFillColor(color(0x34C759))
    for i in 0..<3 {
        let bar = CGRect(x: inner.minX + CGFloat(i) * (barWidth + gap), y: inner.minY, width: barWidth, height: inner.height)
        ctx.addPath(CGPath(roundedRect: bar, cornerWidth: 22, cornerHeight: 22, transform: nil))
    }
    ctx.fillPath()
}

func drawWirelessArcs(_ ctx: CGContext) {
    let center = CGPoint(x: canvas / 2, y: 600)
    ctx.setStrokeColor(color(0xFFFFFF))
    ctx.setLineCap(.round)
    ctx.setLineWidth(30)
    for radius: CGFloat in [110, 190] {
        ctx.addArc(center: center, radius: radius, startAngle: .pi * 0.28, endAngle: .pi * 0.72, clockwise: false)
        ctx.strokePath()
    }
    ctx.setFillColor(color(0xFFFFFF))
    ctx.fillEllipse(in: CGRect(x: center.x - 26, y: center.y + 34, width: 52, height: 52))
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: swift make-icon.swift <output.png>\n".utf8))
    exit(1)
}
guard let ctx = CGContext(data: nil, width: Int(canvas), height: Int(canvas), bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
else { fatalError("cannot create bitmap context") }
drawTile(ctx)
drawBattery(ctx)
drawWirelessArcs(ctx)

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
let url = URL(fileURLWithPath: CommandLine.arguments[1])
do {
    try rep.representation(using: .png, properties: [:])!.write(to: url)
} catch {
    FileHandle.standardError.write(Data("failed to write \(url.path): \(error)\n".utf8))
    exit(1)
}
