// Renders the app icon: a corner orb with the fan of choices around it.
// Usage: swift scripts/make-icon.swift <output.png>
import AppKit

let size: CGFloat = 1024
let output = CommandLine.arguments.dropFirst().first ?? "AppIcon.png"
let context = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

// macOS icon grid: 824 pt body centered in 1024.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: CGColor(gray: 0, alpha: 0.35))
context.addPath(shape)
context.setFillColor(CGColor(srgbRed: 0.09, green: 0.10, blue: 0.13, alpha: 1))
context.fillPath()
context.restoreGState()

context.saveGState()
context.addPath(shape)
context.clip()
let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [
    CGColor(srgbRed: 0.16, green: 0.18, blue: 0.23, alpha: 1),
    CGColor(srgbRed: 0.07, green: 0.08, blue: 0.10, alpha: 1),
] as CFArray, locations: [0, 1])!
context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])

// The orb sits in the lower-right corner; arcs of choices fan out from it.
let orb = CGPoint(x: 720, y: 304)
let accent = CGColor(srgbRed: 0.24, green: 0.56, blue: 1.0, alpha: 1)
for (index, radius) in [220.0, 360.0, 500.0].enumerated() {
    let count = [3, 4, 5][index]
    for i in 0..<count {
        let t = Double(i) / Double(count - 1)
        let angle = (95 + t * 80) * Double.pi / 180
        let center = CGPoint(x: orb.x + CGFloat(cos(angle) * radius), y: orb.y + CGFloat(sin(angle) * radius))
        let r: CGFloat = 46 - CGFloat(index) * 6
        let highlighted = index == 1 && i == 1
        context.setFillColor(highlighted ? accent : CGColor(gray: 1, alpha: 0.82 - CGFloat(index) * 0.2))
        context.fillEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
    }
}
context.setFillColor(CGColor(gray: 1, alpha: 1))
context.fillEllipse(in: CGRect(x: orb.x - 92, y: orb.y - 92, width: 184, height: 184))
context.setStrokeColor(accent)
context.setLineWidth(22)
context.strokeEllipse(in: CGRect(x: orb.x - 58, y: orb.y - 58, width: 116, height: 116))
context.restoreGState()

let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
