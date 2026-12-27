// Draws the app icon: doto's ring, ticked, on violet. Usage: swift icon.swift <out.iconset>
import AppKit

let out = URL(filePath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(_ pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let context = NSGraphicsContext.current!.cgContext
    let unit = CGFloat(pixels) / 1024
    context.scaleBy(x: unit, y: unit)
    // Apple's grid: an 824 pt tile centred on a 1024 pt canvas.
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    context.addPath(tile)
    context.clip()
    let colours = [CGColor(srgbRed: 0.49, green: 0.29, blue: 0.95, alpha: 1), CGColor(srgbRed: 0.31, green: 0.09, blue: 0.77, alpha: 1)] as CFArray
    context.drawLinearGradient(CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colours, locations: [0, 1])!, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    context.setStrokeColor(.white)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setLineWidth(52)
    context.strokeEllipse(in: CGRect(x: 292, y: 292, width: 440, height: 440))
    context.setLineWidth(60)
    context.move(to: CGPoint(x: 422, y: 508))
    context.addLine(to: CGPoint(x: 488, y: 440))
    context.addLine(to: CGPoint(x: 606, y: 582))
    context.strokePath()
    return bitmap.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
    try draw(points).write(to: out.appending(path: "icon_\(points)x\(points).png"))
    try draw(points * 2).write(to: out.appending(path: "icon_\(points)x\(points)@2x.png"))
}
