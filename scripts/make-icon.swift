// Tekent het app-icoon van Meter: een meter met drie bogen (geheugen, CPU, schijf) op een donkere tegel.
// Gebruik: swift scripts/make-icon.swift <uitvoer.png>
import AppKit

let size: CGFloat = 1024
let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

// De tegel volgt de maten van macOS-iconen: 824 pt binnen een vlak van 1024, met schaduw eronder.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: color(0x000000, 0.35))
context.addPath(tilePath)
context.setFillColor(color(0x1A2132))
context.fillPath()
context.restoreGState()

context.saveGState()
context.addPath(tilePath)
context.clip()
let background = CGGradient(colorsSpace: space, colors: [color(0x2E3A55), color(0x161C2B)] as CFArray, locations: [0, 1])!
context.drawLinearGradient(background, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
// Zacht licht van boven, zoals bij de iconen van macOS zelf.
let shine = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0.10), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
context.drawLinearGradient(shine, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 560), options: [])
context.restoreGState()

// Rand van de tegel.
context.addPath(tilePath)
context.setStrokeColor(color(0xFFFFFF, 0.08))
context.setLineWidth(2)
context.strokePath()

// Drie bogen van 240 graden, open aan de onderkant, elk tot een andere stand.
let center = CGPoint(x: 512, y: 440)
let start = CGFloat.pi * (-30.0 / 180)
let end = CGFloat.pi * (210.0 / 180)
let rings: [(radius: CGFloat, fill: CGFloat, hex: UInt32)] = [
    (300, 0.78, 0x4C82F0),   // geheugen
    (232, 0.55, 0x86A7F0),   // CPU
    (164, 0.92, 0xF08C3A),   // schijf
]
let width: CGFloat = 46

for ring in rings {
    context.setLineCap(.round)
    context.setLineWidth(width)
    context.setStrokeColor(color(0xFFFFFF, 0.10))
    context.addArc(center: center, radius: ring.radius, startAngle: end, endAngle: start, clockwise: true)
    context.strokePath()

    let stop = end - (end - start) * ring.fill
    context.setStrokeColor(color(ring.hex))
    context.addArc(center: center, radius: ring.radius, startAngle: end, endAngle: stop, clockwise: true)
    context.strokePath()
}

// Het midden: een kleine witte stip waar de naald van een meter zou draaien.
context.setFillColor(color(0xFFFFFF, 0.92))
context.fillEllipse(in: CGRect(x: center.x - 34, y: center.y - 34, width: 68, height: 68))

let image = context.makeImage()!
let bitmap = NSBitmapImageRep(cgImage: image)
try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
print("Geschreven: \(output)")
