import AppKit
import CoreGraphics

let S: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func col(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}
// Squircle tile (macOS icon grid: 824 inside 1024).
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
ctx.addPath(CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil))
ctx.setFillColor(col(0x262523)); ctx.fillPath()
// Flower blob in lavender, 48-unit space (y down) scaled to the tile.
let k: CGFloat = 640 / 48
func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: 512 + (x - 24) * k, y: 512 - (y - 24) * k) }
ctx.setFillColor(col(0xCFC7EE))
for (x, y, r) in [(24, 24, 14), (24, 10, 9), (36, 17, 9), (36, 31, 9), (24, 38, 9), (12, 31, 9), (12, 17, 9)] as [(CGFloat, CGFloat, CGFloat)] {
    let c = pt(x, y); ctx.fillEllipse(in: CGRect(x: c.x - r * k, y: c.y - r * k, width: r * 2 * k, height: r * 2 * k))
}
// Open eyes.
ctx.setFillColor(col(0x1c1b19))
for (x, y) in [(19.0, 23.0), (28.0, 23.0)] as [(CGFloat, CGFloat)] {
    let c = pt(x, y); let w = 6.4 * k, h = 9.6 * k
    ctx.fillEllipse(in: CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h))
}
let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "AppIcon-1024.png"))
