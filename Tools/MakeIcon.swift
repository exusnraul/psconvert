// Renders the PS Convert app icon (see BRAND.md) into an .iconset folder.
// Usage: make-icon output.iconset
import AppKit
import CoreGraphics

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func roundedRect(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// Draws the icon on a 1024-point canvas (y up), scaled to `pixels`.
func render(pixels: Int) -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    context.interpolationQuality = .high

    // macOS icon grid: 824×824 body, 100 pt margin, continuous-ish corner.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = roundedRect(body, 185)

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
    context.addPath(bodyPath)
    context.setFillColor(color(0x0B1530))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(bodyPath)
    context.clip()
    let navy = CGGradient(colorsSpace: space, colors: [color(0x18306A), color(0x0A1430)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(navy, start: CGPoint(x: 200, y: 924), end: CGPoint(x: 824, y: 100), options: [])
    // Soft teal glow behind the front frame.
    let glow = CGGradient(colorsSpace: space, colors: [color(0x19D3C5, 0.30), color(0x19D3C5, 0)] as CFArray, locations: [0, 1])!
    context.drawRadialGradient(glow, startCenter: CGPoint(x: 590, y: 420), startRadius: 0,
                               endCenter: CGPoint(x: 590, y: 420), endRadius: 420, options: [])
    context.restoreGState()

    // Rear frame: quiet outline, up and to the left.
    let rear = CGRect(x: 214, y: 470, width: 420, height: 290)
    context.addPath(roundedRect(rear, 54))
    context.setStrokeColor(color(0xFFFFFF, 0.42))
    context.setLineWidth(30)
    context.strokePath()

    // Motion cue between the frames.
    context.setLineCap(.round)
    context.setLineWidth(26)
    for (index, y) in [CGFloat(430), 370, 310].enumerated() {
        context.setStrokeColor(color(0x5FA8FF, 0.9 - CGFloat(index) * 0.25))
        context.move(to: CGPoint(x: 214 + CGFloat(index) * 26, y: y))
        context.addLine(to: CGPoint(x: 330, y: y))
        context.strokePath()
    }

    // Front frame: solid blue→teal, down and to the right.
    let front = CGRect(x: 384, y: 236, width: 430, height: 300)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: color(0x000000, 0.45))
    context.addPath(roundedRect(front, 56))
    context.setFillColor(color(0x2F7BFF))
    context.fillPath()
    context.restoreGState()
    context.saveGState()
    context.addPath(roundedRect(front, 56))
    context.clip()
    let accent = CGGradient(colorsSpace: space, colors: [color(0x2F7BFF), color(0x19D3C5)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(accent, start: CGPoint(x: front.minX, y: front.maxY), end: CGPoint(x: front.maxX, y: front.minY), options: [])
    context.restoreGState()

    // Play triangle cut out of the front frame as negative space.
    let center = CGPoint(x: front.midX + 12, y: front.midY)
    let triangle = CGMutablePath()
    triangle.move(to: CGPoint(x: center.x - 52, y: center.y + 72))
    triangle.addLine(to: CGPoint(x: center.x + 74, y: center.y))
    triangle.addLine(to: CGPoint(x: center.x - 52, y: center.y - 72))
    triangle.closeSubpath()
    context.addPath(triangle)
    context.setFillColor(color(0x0E1B3D))
    context.fillPath()

    let image = context.makeImage()!
    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
}

let output = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset")
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try render(pixels: base).write(to: output.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(pixels: base * 2).write(to: output.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
print("Wrote \(output.path)")
