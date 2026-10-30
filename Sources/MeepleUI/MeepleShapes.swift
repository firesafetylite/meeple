import SwiftUI
import AppKit
import MeepleCore

/// The six mockup blobs (SVG symbols b1 to b6), drawn in a 48x48 box.
public enum MeepleGeometry {
    static func c(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGRect { CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2) }
    static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    public static func body(_ body: MeepleIcon.Body) -> Path {
        var path = Path()
        switch body {
        case .flower:
            for (x, y, r) in [(24, 24, 14), (24, 10, 9), (36, 17, 9), (36, 31, 9), (24, 38, 9), (12, 31, 9), (12, 17, 9)] as [(CGFloat, CGFloat, CGFloat)] {
                path.addEllipse(in: c(x, y, r))
            }
        case .blob:
            path.move(to: p(24, 4))
            path.addCurve(to: p(44, 23), control1: p(33, 5), control2: p(44, 9))
            path.addCurve(to: p(24, 44), control1: p(44, 35), control2: p(36, 44))
            path.addCurve(to: p(4, 23), control1: p(12, 44), control2: p(4, 35))
            path.addCurve(to: p(24, 4), control1: p(4, 11), control2: p(14, 3))
            path.closeSubpath()
        case .cloud:
            path.addEllipse(in: c(15, 28, 11)); path.addEllipse(in: c(27, 19, 13)); path.addEllipse(in: c(35, 30, 9))
            path.addRoundedRect(in: CGRect(x: 12, y: 24, width: 26, height: 15), cornerSize: CGSize(width: 7, height: 7))
        case .star:
            for (x, y, r) in [(24, 25, 13), (24, 9, 7), (39, 20, 7), (33, 38, 7), (15, 38, 7), (9, 20, 7)] as [(CGFloat, CGFloat, CGFloat)] {
                path.addEllipse(in: c(x, y, r))
            }
        case .ghost:
            path.move(to: p(9, 41)); path.addLine(to: p(9, 22))
            path.addCurve(to: p(24, 4), control1: p(9, 11), control2: p(15, 4))
            path.addCurve(to: p(39, 22), control1: p(33, 4), control2: p(39, 11))
            path.addLines([p(39, 22), p(39, 41), p(34, 37), p(29, 41), p(24, 37), p(19, 41), p(14, 37), p(9, 41)])
            path.closeSubpath()
        case .bean:
            path.move(to: p(8, 26))
            path.addCurve(to: p(27, 8), control1: p(8, 14), control2: p(16, 6))
            path.addCurve(to: p(39, 29), control1: p(37, 10), control2: p(42, 18))
            path.addCurve(to: p(17, 40), control1: p(36, 40), control2: p(27, 44))
            path.addCurve(to: p(8, 26), control1: p(11, 38), control2: p(8, 33))
            path.closeSubpath()
        }
        return path
    }

    /// The face: dark 3pt round-capped strokes.
    public static func face(_ body: MeepleIcon.Body) -> Path {
        var f = Path()
        func line(_ a: CGPoint, _ b: CGPoint) { f.move(to: a); f.addLine(to: b) }
        func dot(_ x: CGFloat, _ y: CGFloat) { line(p(x, y), p(x, y + 0.01)) }
        func quad(_ a: CGPoint, _ ctl: CGPoint, _ b: CGPoint) { f.move(to: a); f.addQuadCurve(to: b, control: ctl) }
        switch body {
        case .flower: line(p(19, 21), p(19, 25)); line(p(28, 21), p(28, 25))
        case .blob: dot(16, 22); dot(32, 22); quad(p(19, 31), p(24, 35), p(29, 31))
        case .cloud: line(p(20, 28), p(24, 28)); line(p(30, 28), p(34, 28))
        case .star: dot(19, 22); dot(29, 22); quad(p(21, 30), p(24, 32.5), p(27, 30))
        case .ghost: line(p(18, 21), p(18, 26)); line(p(30, 21), p(30, 26))
        case .bean: quad(p(19, 22), p(21, 19), p(23, 22)); quad(p(30, 24), p(32, 21), p(34, 24)); quad(p(23, 32), p(26, 34), p(29, 32))
        }
        return f
    }

    public static let faceLineWidth: CGFloat = 3.8

    /// Eye centres in the 48-unit space, for the awake face where the eyes are open.
    public static func eyeCenters(_ body: MeepleIcon.Body) -> [CGPoint] {
        switch body {
        case .flower: return [p(19, 23), p(28, 23)]
        case .blob: return [p(16, 22), p(32, 22)]
        case .cloud: return [p(22, 28), p(32, 28)]
        case .star: return [p(19, 22), p(29, 22)]
        case .ghost: return [p(18, 23.5), p(30, 23.5)]
        case .bean: return [p(21, 21), p(32, 23)]
        }
    }

    /// The mouth, for bodies that have one.
    public static func mouth(_ body: MeepleIcon.Body) -> Path {
        var f = Path()
        func quad(_ a: CGPoint, _ ctl: CGPoint, _ b: CGPoint) { f.move(to: a); f.addQuadCurve(to: b, control: ctl) }
        switch body {
        case .blob: quad(p(19, 31), p(24, 35), p(29, 31))
        case .star: quad(p(21, 30), p(24, 32.5), p(27, 30))
        case .bean: quad(p(23, 32), p(26, 34), p(29, 32))
        default: break
        }
        return f
    }
}

/// The blob silhouette as a Shape (scaled to fit, centered).
public struct MeepleBodyShape: Shape {
    public var body: MeepleIcon.Body
    public init(_ body: MeepleIcon.Body) { self.body = body }
    public func path(in rect: CGRect) -> Path {
        MeepleGeometry.body(body).applying(MeepleIconView.fit(rect))
    }
}

/// A flat blob in its tint with a small face. No gradients or shadows.
public struct MeepleIconView: View {
    public var icon: MeepleIcon
    public var color: Color
    public var faceColor: Color
    /// Shifts the face inside the blob, in the 48-unit drawing space (for looking around).
    public var lookOffset: CGSize
    /// nil draws the normal face. 0 to 1 draws open eyes (1 fully open, 0 mid-blink).
    public var eyeOpenness: CGFloat?
    public init(icon: MeepleIcon, color: Color, faceColor: Color = MeepleTheme.face, lookOffset: CGSize = .zero,
                eyeOpenness: CGFloat? = nil) {
        self.eyeOpenness = eyeOpenness
        self.lookOffset = lookOffset
        self.icon = icon
        self.color = color
        self.faceColor = faceColor
    }

    static func fit(_ rect: CGRect) -> CGAffineTransform {
        let side = min(rect.width, rect.height), k = side / 48
        return CGAffineTransform(translationX: rect.midX - side / 2, y: rect.midY - side / 2).scaledBy(x: k, y: k)
    }

    public var body: some View {
        Canvas { ctx, size in
            let t = Self.fit(CGRect(origin: .zero, size: size))
            ctx.fill(MeepleGeometry.body(icon.body).applying(t), with: .color(color))
            let shift = CGAffineTransform(translationX: lookOffset.width, y: lookOffset.height)
            let style = StrokeStyle(lineWidth: MeepleGeometry.faceLineWidth * t.a, lineCap: .round, lineJoin: .round)
            if let open = eyeOpenness {
                ctx.stroke(MeepleGeometry.mouth(icon.body).applying(shift).applying(t), with: .color(faceColor), style: style)
                for c in MeepleGeometry.eyeCenters(icon.body) {
                    let w = 6.4, h = 9.6 * open
                    if h < 3.4 {
                        // Closed: a thick rounded line.
                        var line = Path(); line.move(to: CGPoint(x: c.x - w / 2 + 1.2, y: c.y)); line.addLine(to: CGPoint(x: c.x + w / 2 - 1.2, y: c.y))
                        ctx.stroke(line.applying(shift).applying(t), with: .color(faceColor),
                                   style: StrokeStyle(lineWidth: 3.6 * t.a, lineCap: .round))
                    } else {
                        let r = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
                        ctx.fill(Path(ellipseIn: r).applying(shift).applying(t), with: .color(faceColor))
                    }
                }
            } else {
                ctx.stroke(MeepleGeometry.face(icon.body).applying(shift).applying(t), with: .color(faceColor), style: style)
            }
        }
        .accessibilityHidden(true)
    }
}

/// PNG of a blob, e.g. for notification attachments.
@MainActor
public enum MeepleRenderer {
    public static func pngData(icon: MeepleIcon, colorHex: String, size: CGFloat = 128) -> Data? {
        let renderer = ImageRenderer(content: MeepleIconView(icon: icon, color: Color(hex: BotPalette.tint(for: colorHex)))
            .frame(width: size, height: size))
        renderer.scale = 2
        guard let cg = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }
}
