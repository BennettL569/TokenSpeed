// Draws the app icon: the panel's sky, one cloud, and the speed curve rising through its four colours.
// Usage: swift make_icon.swift <output.png>
import AppKit

let side = 1024.0
func color(_ hex: UInt32, _ alpha: Double = 1) -> CGColor {
    CGColor(srgbRed: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, alpha: alpha)
}
func gradient(_ stops: [(Double, CGColor)]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map(\.1) as CFArray, locations: stops.map { CGFloat($0.0) })!
}

let context = CGContext(data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)

context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x1C3A57, 0.28))
context.addPath(shape); context.setFillColor(color(0xFFFFFF)); context.fillPath()
context.restoreGState()

context.addPath(shape); context.clip()
context.drawLinearGradient(gradient([(0, color(0x8FC6F2)), (0.62, color(0xD3E8FA)), (1, color(0xF4FAFF))]),
                           start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])

// The cloud: a flat base with four puffs, like the ones in the panel.
context.saveGState()
context.setShadow(offset: .zero, blur: 26, color: color(0xFFFFFF, 0.9))
context.setFillColor(color(0xFFFFFF, 0.96))
let cloud = CGRect(x: 250, y: 560, width: 430, height: 430)
for (x, y, w, h) in [(0.50, 0.27, 0.92, 0.12), (0.22, 0.225, 0.30, 0.17), (0.41, 0.15, 0.34, 0.27), (0.62, 0.175, 0.30, 0.23), (0.80, 0.235, 0.26, 0.14)] {
    context.fillEllipse(in: CGRect(x: cloud.minX + (x - w / 2) * cloud.width, y: cloud.minY + (0.4 - y - h / 2) * cloud.width, width: w * cloud.width, height: h * cloud.width))
}
context.restoreGState()

// The curve, from slow to fast.
let curve = CGMutablePath()
curve.move(to: CGPoint(x: 60, y: 285))
curve.addCurve(to: CGPoint(x: 430, y: 375), control1: CGPoint(x: 200, y: 265), control2: CGPoint(x: 300, y: 395))
curve.addCurve(to: CGPoint(x: 964, y: 760), control1: CGPoint(x: 610, y: 345), control2: CGPoint(x: 690, y: 700))
let ground = curve.mutableCopy()!
ground.addLine(to: CGPoint(x: 964, y: 60)); ground.addLine(to: CGPoint(x: 60, y: 60)); ground.closeSubpath()
context.saveGState()
context.addPath(ground); context.clip()
context.drawLinearGradient(gradient([(0, color(0xFFFFFF, 0.45)), (1, color(0xFFFFFF, 0.95))]), start: CGPoint(x: 0, y: 760), end: CGPoint(x: 0, y: 200), options: [.drawsAfterEndLocation])
context.restoreGState()
context.addPath(curve.copy(strokingWithWidth: 58, lineCap: .round, lineJoin: .round, miterLimit: 1)); context.clip()
context.drawLinearGradient(gradient([(0, color(0xF0473D)), (0.34, color(0xF4AE00)), (0.63, color(0x23B56E)), (1, color(0x8A55F7))]),
                           start: CGPoint(x: 120, y: 280), end: CGPoint(x: 900, y: 720), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
