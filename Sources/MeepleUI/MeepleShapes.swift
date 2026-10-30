import SwiftUI
import MeepleCore

/// Vector meeples: every body is a soft rounded silhouette drawn in a 100×100 box.
public enum MeepleGeometry {
    /// Where the eyes go and how big they are, in the 100×100 box.
    public struct Face { public var center: CGPoint; public var scale: CGFloat }

    /// A polygon rounded by stroking it with round joins and merging the stroke in.
    static func soft(_ points: [CGPoint], radius: CGFloat) -> Path {
        var p = Path()
        p.addLines(points)
        p.closeSubpath()
        let stroke = p.strokedPath(StrokeStyle(lineWidth: radius * 2, lineCap: .round, lineJoin: .round))
        return p.union(stroke)
    }

    static func pts(_ xy: [(CGFloat, CGFloat)]) -> [CGPoint] { xy.map { CGPoint(x: $0.0, y: $0.1) } }

    public static func body(_ body: MeepleIcon.Body) -> Path {
        switch body {
        case .triangle:
            return soft(pts([(26, 20), (26, 80), (80, 50)]), radius: 14)
        case .round:
            return Path(ellipseIn: CGRect(x: 8, y: 9, width: 84, height: 84))
        case .square:
            return Path(roundedRect: CGRect(x: 9, y: 10, width: 82, height: 82), cornerRadius: 26, style: .continuous)
        case .ghost:
            var p = Path()
            p.move(to: CGPoint(x: 12, y: 88))
            p.addLine(to: CGPoint(x: 12, y: 46))
            p.addArc(center: CGPoint(x: 50, y: 46), radius: 38, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            p.addLine(to: CGPoint(x: 88, y: 88))
            p.addQuadCurve(to: CGPoint(x: 69, y: 88), control: CGPoint(x: 78.5, y: 100))
            p.addQuadCurve(to: CGPoint(x: 50, y: 88), control: CGPoint(x: 59.5, y: 76))
            p.addQuadCurve(to: CGPoint(x: 31, y: 88), control: CGPoint(x: 40.5, y: 100))
            p.addQuadCurve(to: CGPoint(x: 12, y: 88), control: CGPoint(x: 21.5, y: 76))
            p.closeSubpath()
            return p
        case .classic:
            let head = Path(ellipseIn: CGRect(x: 32, y: 4, width: 36, height: 36))
            let torso = soft(pts([(38, 42), (62, 42), (86, 52), (86, 58), (66, 60), (76, 88), (58, 88),
                                  (50, 76), (42, 88), (24, 88), (34, 60), (14, 58), (14, 52)]), radius: 7)
            return head.union(torso)
        case .tall:
            return Path(roundedRect: CGRect(x: 25, y: 5, width: 50, height: 90), cornerRadius: 25, style: .continuous)
        case .tiny:
            return Path(ellipseIn: CGRect(x: 18, y: 42, width: 64, height: 50))
        case .bump:
            let main = Path(ellipseIn: CGRect(x: 12, y: 22, width: 76, height: 72))
            let knob = Path(ellipseIn: CGRect(x: 38, y: 6, width: 24, height: 24))
            return main.union(knob)
        case .drop:
            let bottom = Path(ellipseIn: CGRect(x: 16, y: 30, width: 68, height: 66))
            let tip = soft(pts([(50, 12), (28, 50), (72, 50)]), radius: 6)
            return bottom.union(tip)
        }
    }

    public static func face(_ body: MeepleIcon.Body) -> Face {
        switch body {
        case .triangle: return Face(center: CGPoint(x: 44, y: 50), scale: 1)
        case .round: return Face(center: CGPoint(x: 50, y: 48), scale: 1.05)
        case .square: return Face(center: CGPoint(x: 50, y: 48), scale: 1.05)
        case .ghost: return Face(center: CGPoint(x: 50, y: 48), scale: 1)
        case .classic: return Face(center: CGPoint(x: 50, y: 22), scale: 0.62)
        case .tall: return Face(center: CGPoint(x: 50, y: 36), scale: 0.85)
        case .tiny: return Face(center: CGPoint(x: 50, y: 64), scale: 0.8)
        case .bump: return Face(center: CGPoint(x: 50, y: 58), scale: 1)
        case .drop: return Face(center: CGPoint(x: 50, y: 64), scale: 0.95)
        }
    }

    /// The eye parts: `ink` is filled dark, `white` is filled light, `lines` are dark strokes.
    public struct EyeParts { public var ink = Path(); public var white = Path(); public var lines = Path(); public var lineWidth: CGFloat = 0 }

    public static func eyes(_ style: MeepleIcon.Eyes, face: Face) -> EyeParts {
        let s = face.scale, c = face.center, gap: CGFloat = 11 * s
        let left = CGPoint(x: c.x - gap, y: c.y), right = CGPoint(x: c.x + gap, y: c.y)
        var e = EyeParts()
        e.lineWidth = 4.5 * s
        func pill(_ at: CGPoint) -> Path {
            Path(roundedRect: CGRect(x: at.x - 4.5 * s, y: at.y - 10 * s, width: 9 * s, height: 20 * s), cornerRadius: 4.5 * s)
        }
        func dot(_ at: CGPoint, _ r: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: at.x - r, y: at.y - r, width: r * 2, height: r * 2))
        }
        func arch(_ at: CGPoint) -> Path {
            var p = Path()
            p.addArc(center: CGPoint(x: at.x, y: at.y + 3 * s), radius: 6.5 * s, startAngle: .degrees(200), endAngle: .degrees(340), clockwise: false)
            return p
        }
        switch style {
        case .pills:
            e.ink.addPath(pill(left)); e.ink.addPath(pill(right))
        case .dots:
            e.ink.addPath(dot(left, 5.5 * s)); e.ink.addPath(dot(right, 5.5 * s))
        case .wide:
            e.white.addPath(dot(left, 9 * s)); e.white.addPath(dot(right, 9 * s))
            e.ink.addPath(dot(CGPoint(x: left.x + 1.5 * s, y: left.y + 2 * s), 4.5 * s))
            e.ink.addPath(dot(CGPoint(x: right.x + 1.5 * s, y: right.y + 2 * s), 4.5 * s))
        case .sleepy:
            for at in [left, right] {
                var p = Path()
                p.addArc(center: at, radius: 7 * s, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
                p.closeSubpath()
                e.ink.addPath(p)
            }
        case .happy:
            e.lines.addPath(arch(left)); e.lines.addPath(arch(right))
        case .wink:
            e.ink.addPath(pill(left)); e.lines.addPath(arch(right))
        }
        return e
    }
}

/// The body silhouette as a Shape (scaled to fit, centered).
public struct MeepleBodyShape: Shape {
    public var body: MeepleIcon.Body
    public init(_ body: MeepleIcon.Body) { self.body = body }
    public func path(in rect: CGRect) -> Path {
        MeepleGeometry.body(body).applying(MeepleIconView.fit(rect))
    }
}

/// A meeple filled with the bot's color, with its eyes.
public struct MeepleIconView: View {
    public var icon: MeepleIcon
    public var color: Color
    public init(icon: MeepleIcon, color: Color) {
        self.icon = icon
        self.color = color
    }

    static let ink = Color(red: 0.11, green: 0.11, blue: 0.13)

    static func fit(_ rect: CGRect) -> CGAffineTransform {
        let side = min(rect.width, rect.height), k = side / 100
        return CGAffineTransform(translationX: rect.midX - side / 2, y: rect.midY - side / 2).scaledBy(x: k, y: k)
    }

    public var body: some View {
        Canvas { ctx, size in
            let t = Self.fit(CGRect(origin: .zero, size: size))
            let shape = MeepleGeometry.body(icon.body).applying(t)
            ctx.fill(shape, with: .color(color))
            // Soft top highlight and a gentle bottom shade.
            let box = shape.boundingRect
            ctx.fill(shape, with: .linearGradient(
                Gradient(stops: [.init(color: .white.opacity(0.28), location: 0),
                                 .init(color: .white.opacity(0), location: 0.55),
                                 .init(color: .black.opacity(0.10), location: 1)]),
                startPoint: CGPoint(x: box.midX, y: box.minY), endPoint: CGPoint(x: box.midX, y: box.maxY)))
            let eyes = MeepleGeometry.eyes(icon.eyes, face: MeepleGeometry.face(icon.body))
            ctx.fill(eyes.white.applying(t), with: .color(.white))
            ctx.fill(eyes.ink.applying(t), with: .color(Self.ink))
            ctx.stroke(eyes.lines.applying(t), with: .color(Self.ink),
                       style: StrokeStyle(lineWidth: eyes.lineWidth * t.a, lineCap: .round))
        }
        .accessibilityHidden(true)
    }
}

/// PNG of a meeple, e.g. for notification attachments.
@MainActor
public enum MeepleRenderer {
    public static func pngData(icon: MeepleIcon, colorHex: String, size: CGFloat = 128) -> Data? {
        let renderer = ImageRenderer(content: MeepleIconView(icon: icon, color: Color(hex: colorHex)).frame(width: size, height: size))
        renderer.scale = 2
        guard let cg = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }
}
