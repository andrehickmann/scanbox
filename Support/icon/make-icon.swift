// Renders the app icon (1024 × 1024 PNG). Usage: swift make-icon.swift out.png [--ios]
import AppKit
import CoreGraphics

let size = 1024.0
// iOS rounds the corners itself and wants an opaque, full-bleed square.
let ios = CommandLine.arguments.contains("--ios")
let context = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: (ios ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)!
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ hex: UInt32, _ alpha: Double = 1) -> CGColor {
    CGColor(srgbRed: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255, alpha: alpha)
}
func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)!
}

// Squircle-like tile following Apple's macOS icon grid (824 pt shape on a 1024 canvas).
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = ios ? CGPath(rect: tile, transform: nil) : CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
if ios {
    // Scales the tile up to fill the canvas.
    context.translateBy(x: size / 2, y: size / 2)
    context.scaleBy(x: size / tile.width, y: size / tile.width)
    context.translateBy(x: -size / 2, y: -size / 2)
}

context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
context.addPath(tilePath)
context.setFillColor(color(0x2756C5))
context.fillPath()
context.restoreGState()

context.saveGState()
context.addPath(tilePath)
context.clip()
context.drawLinearGradient(gradient([color(0x4C8DF6), color(0x1F3F9F)], [0, 1]),
                           start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

func sheet(center: CGPoint, angle: Double, fill: CGColor, lines: Bool) {
    let width = 440.0, height = 580.0, fold = 90.0
    context.saveGState()
    context.translateBy(x: center.x, y: center.y)
    context.rotate(by: angle * .pi / 180)
    let rect = CGRect(x: -width / 2, y: -height / 2, width: width, height: height)
    let outline = CGMutablePath()
    outline.move(to: CGPoint(x: rect.minX, y: rect.minY))
    outline.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
    outline.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - fold))
    outline.addLine(to: CGPoint(x: rect.maxX - fold, y: rect.maxY))
    outline.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
    outline.closeSubpath()

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x0A1A4A, 0.35))
    context.addPath(outline)
    context.setFillColor(fill)
    context.fillPath()
    context.restoreGState()

    // Folded corner.
    let corner = CGMutablePath()
    corner.move(to: CGPoint(x: rect.maxX - fold, y: rect.maxY))
    corner.addLine(to: CGPoint(x: rect.maxX - fold, y: rect.maxY - fold))
    corner.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - fold))
    corner.closeSubpath()
    context.addPath(corner)
    context.setFillColor(color(0xC9D3E6))
    context.fillPath()

    if lines {
        func bar(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ c: CGColor) {
            context.addPath(CGPath(roundedRect: CGRect(x: rect.minX + x, y: rect.maxY - y, width: w, height: h),
                                   cornerWidth: h / 2, cornerHeight: h / 2, transform: nil))
            context.setFillColor(c)
            context.fillPath()
        }
        let ink = color(0x2B3A55), light = color(0xA9B4C8)
        bar(50, 90, 150, 22, ink)               // sender
        bar(50, 160, 190, 14, light)            // address block
        bar(50, 188, 160, 14, light)
        bar(50, 216, 120, 14, light)
        for (index, width) in [330.0, 300, 340, 260, 320, 210].enumerated() {
            bar(50, 290 + Double(index) * 36, width, 14, light)
        }
        bar(50, 530, 120, 14, ink)              // signature
    }
    context.restoreGState()
}

sheet(center: CGPoint(x: 470, y: 520), angle: 8, fill: color(0xCFE0FF), lines: false)
sheet(center: CGPoint(x: 540, y: 490), angle: -4, fill: color(0xFFFFFF), lines: true)

// Scan beam: a soft glow band with a bright core line.
let beamY = 610.0
context.saveGState()
context.setBlendMode(.screen)
context.drawLinearGradient(gradient([color(0x5BF3E4, 0), color(0x5BF3E4, 0.55), color(0x5BF3E4, 0)], [0, 0.5, 1]),
                           start: CGPoint(x: 0, y: beamY - 70), end: CGPoint(x: 0, y: beamY + 70), options: [])
context.restoreGState()
context.setFillColor(color(0xB9FFF6))
context.fill(CGRect(x: tile.minX, y: beamY - 4, width: tile.width, height: 8))

// Subtle top highlight on the tile.
context.drawLinearGradient(gradient([color(0xFFFFFF, 0.18), color(0xFFFFFF, 0)], [0, 1]),
                           start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 640), options: [])
context.restoreGState()

let image = context.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(filePath: CommandLine.arguments[1]))
