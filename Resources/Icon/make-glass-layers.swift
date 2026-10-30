import AppKit
import CoreGraphics
// Writes transparent layers for the Icon Composer (liquid glass) icon.
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
func col(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}
let k: CGFloat = 640 / 48
func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: 512 + (x - 24) * k, y: 512 - (y - 24) * k) }
func layer(_ name: String, _ draw: (CGContext) -> Void) {
    let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(ctx)
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "MeepleGlass.icon/Assets/\(name).png"))
}
layer("flower") { ctx in
    ctx.setFillColor(col(0xCFC7EE))
    for (x, y, r) in [(24, 24, 14), (24, 10, 9), (36, 17, 9), (36, 31, 9), (24, 38, 9), (12, 31, 9), (12, 17, 9)] as [(CGFloat, CGFloat, CGFloat)] {
        let c = pt(x, y); ctx.fillEllipse(in: CGRect(x: c.x - r * k, y: c.y - r * k, width: r * 2 * k, height: r * 2 * k))
    }
}
layer("eyes") { ctx in
    ctx.setFillColor(col(0x1c1b19))
    for (x, y) in [(19.0, 23.0), (28.0, 23.0)] as [(CGFloat, CGFloat)] {
        let c = pt(x, y); let w = 6.4 * k, h = 9.6 * k
        ctx.fillEllipse(in: CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h))
    }
}
