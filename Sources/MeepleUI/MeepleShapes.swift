import SwiftUI
import AppKit
import MeepleCore

/// Bot heads and faces, drawn in a 48x48 box (y down). Every head is one flat color with the same
/// minimal sleepy face as the Meeple mascot: half-closed lid eyes and a small mouth. Each head shape
/// tunes the face a little (spacing, droop, mouth) so bots look related but not the same.
public enum MeepleGeometry {
    static func c(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGRect { CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2) }
    static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    /// A polygon with rounded corners (one radius per corner, or one for all).
    static func roundedPolygon(_ pts: [CGPoint], radii: [CGFloat]) -> Path {
        var path = Path()
        let n = pts.count
        let last = pts[n - 1], first = pts[0]
        path.move(to: p((last.x + first.x) / 2, (last.y + first.y) / 2))
        for i in 0..<n {
            path.addArc(tangent1End: pts[i], tangent2End: pts[(i + 1) % n], radius: radii[i % radii.count])
        }
        path.closeSubpath()
        return path
    }

    /// A smooth closed curve through the points (Catmull-Rom turned into cubic curves).
    static func smoothClosed(_ pts: [CGPoint]) -> Path {
        var path = Path()
        let n = pts.count
        path.move(to: pts[0])
        for i in 0..<n {
            let p0 = pts[(i - 1 + n) % n], p1 = pts[i], p2 = pts[(i + 1) % n], p3 = pts[(i + 2) % n]
            let c1 = p(p1.x + (p2.x - p0.x) / 6, p1.y + (p2.y - p0.y) / 6)
            let c2 = p(p2.x - (p3.x - p1.x) / 6, p2.y - (p3.y - p1.y) / 6)
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        path.closeSubpath()
        return path
    }

    static func ring(center: CGPoint, radii: [CGFloat], start: Double = -90) -> [CGPoint] {
        radii.enumerated().map { i, r in
            let a = (start + Double(i) * 360 / Double(radii.count)) * .pi / 180
            return p(center.x + r * CGFloat(cos(a)), center.y + r * CGFloat(sin(a)))
        }
    }

    public static func body(_ body: MeepleIcon.Body) -> Path {
        var path = Path()
        switch body {
        case .round:
            // A slightly squished circle, like the mascot.
            path.addEllipse(in: CGRect(x: 4, y: 5.5, width: 40, height: 37))
        case .blob:
            return smoothClosed(ring(center: p(24, 24.5), radii: [19.6, 18.2, 20.8, 17.4, 20.2, 18.8, 17.6], start: -75))
        case .triangle:
            return roundedPolygon([p(24, 3.5), p(45, 42.5), p(3, 42.5)], radii: [8, 8, 8])
        case .square:
            path.addRoundedRect(in: CGRect(x: 5, y: 5, width: 38, height: 38), cornerSize: CGSize(width: 11, height: 11), style: .continuous)
        case .egg:
            return smoothClosed([p(24, 3), p(34.5, 9.5), p(40, 25), p(36, 39.5), p(24, 45), p(12, 39.5), p(8, 25), p(13.5, 9.5)])
        case .bean:
            path.move(to: p(8, 26))
            path.addCurve(to: p(27, 8), control1: p(8, 14), control2: p(16, 6))
            path.addCurve(to: p(39, 29), control1: p(37, 10), control2: p(42, 18))
            path.addCurve(to: p(17, 40), control1: p(36, 40), control2: p(27, 44))
            path.addCurve(to: p(8, 26), control1: p(11, 38), control2: p(8, 33))
            path.closeSubpath()
        case .hexagon:
            return roundedPolygon(ring(center: p(24, 24), radii: Array(repeating: 21.5, count: 6), start: 0), radii: [6])
        case .cloud:
            path.addEllipse(in: c(15, 28, 11)); path.addEllipse(in: c(27, 19, 13)); path.addEllipse(in: c(35, 30, 9))
            path.addRoundedRect(in: CGRect(x: 12, y: 24, width: 26, height: 15), cornerSize: CGSize(width: 7, height: 7))
        case .drop:
            path.move(to: p(24, 3))
            path.addCurve(to: p(40, 29), control1: p(30, 11), control2: p(40, 19))
            path.addCurve(to: p(24, 45), control1: p(40, 38.8), control2: p(32.8, 45))
            path.addCurve(to: p(8, 29), control1: p(15.2, 45), control2: p(8, 38.8))
            path.addCurve(to: p(24, 3), control1: p(8, 19), control2: p(18, 11))
            path.closeSubpath()
        case .star:
            let pts = ring(center: p(24, 25.5), radii: [22.5, 14.5, 22.5, 14.5, 22.5, 14.5, 22.5, 14.5, 22.5, 14.5])
            return roundedPolygon(pts, radii: [4.5, 6])
        case .flower:
            for (x, y, r) in [(24, 24, 14), (24, 10, 9), (36, 17, 9), (36, 31, 9), (24, 38, 9), (12, 31, 9), (12, 17, 9)] as [(CGFloat, CGFloat, CGFloat)] {
                path.addEllipse(in: c(x, y, r))
            }
        case .ghost:
            path.move(to: p(9, 41)); path.addLine(to: p(9, 22))
            path.addCurve(to: p(24, 4), control1: p(9, 11), control2: p(15, 4))
            path.addCurve(to: p(39, 22), control1: p(33, 4), control2: p(39, 11))
            path.addLines([p(39, 22), p(39, 41), p(34, 37), p(29, 41), p(24, 37), p(19, 41), p(14, 37), p(9, 41)])
            path.closeSubpath()
        }
        return path
    }

    /// The small mouth under the eyes.
    public enum Mouth: Equatable, Sendable {
        /// A short curve that lifts on one side (+1 lifts right, -1 lifts left). The mascot's.
        case smirk(CGFloat)
        case smile
        case flat
        /// A small round "o".
        case o
    }

    /// How a head's face is laid out. Units are the 48-unit box.
    public struct Face: Equatable, Sendable {
        /// Midpoint between the eyes.
        public var center: CGPoint
        /// Half the distance between the eye centers.
        public var gap: CGFloat
        public var eyeWidth: CGFloat
        /// How far the lid bulges down below its flat top, fully open (sleepy eyes stay small).
        public var lid: CGFloat
        /// The right eye sits this much lower than the left (a little asymmetry).
        public var tilt: CGFloat
        public var mouth: Mouth
        /// Mouth position relative to `center`.
        public var mouthOffset: CGSize
        /// How much of the look-around shift this head has room for (small heads keep the face in).
        public var room: CGFloat
    }

    public static func face(_ body: MeepleIcon.Body) -> Face {
        func f(_ cx: CGFloat, _ cy: CGFloat, gap: CGFloat, w: CGFloat, lid: CGFloat, tilt: CGFloat = 0,
               mouth: Mouth, mx: CGFloat = 0, my: CGFloat, room: CGFloat) -> Face {
            Face(center: p(cx, cy), gap: gap, eyeWidth: w, lid: lid, tilt: tilt, mouth: mouth,
                 mouthOffset: CGSize(width: mx, height: my), room: room)
        }
        switch body {
        case .round:    return f(23.5, 22.5, gap: 6.5, w: 5.6, lid: 3.0, mouth: .smirk(1), mx: 3, my: 8.5, room: 0.8)
        case .blob:     return f(24, 22.5, gap: 7, w: 5.6, lid: 3.4, tilt: -0.6, mouth: .smile, my: 8, room: 0.7)
        case .triangle: return f(24, 30, gap: 5.5, w: 4.8, lid: 2.6, mouth: .flat, mx: 0.8, my: 6.5, room: 0.4)
        case .square:   return f(24, 22, gap: 7.5, w: 6, lid: 2.4, mouth: .flat, my: 8.5, room: 0.75)
        case .egg:      return f(24, 25, gap: 5.5, w: 5.2, lid: 3.4, mouth: .o, my: 8, room: 0.5)
        case .bean:     return f(26, 22, gap: 5.5, w: 5.2, lid: 3.0, tilt: 1.2, mouth: .smirk(1), mx: 1.5, my: 8.5, room: 0.45)
        case .hexagon:  return f(24, 22.5, gap: 7, w: 5.6, lid: 3.0, mouth: .smile, my: 8, room: 0.7)
        case .cloud:    return f(26, 26, gap: 5.5, w: 5.2, lid: 2.8, mouth: .smirk(-1), mx: -2, my: 6.5, room: 0.45)
        case .drop:     return f(24, 29.5, gap: 6, w: 5.2, lid: 3.2, mouth: .smile, my: 7, room: 0.4)
        case .star:     return f(24, 24.5, gap: 4.8, w: 4.5, lid: 2.6, mouth: .o, my: 6, room: 0.3)
        case .flower:   return f(24, 22.5, gap: 5.5, w: 4.8, lid: 3.0, mouth: .smirk(1), mx: 1, my: 7.5, room: 0.45)
        case .ghost:    return f(24, 22, gap: 6, w: 5.2, lid: 3.6, mouth: .o, my: 8, room: 0.45)
        }
    }

    /// Lid outline width; a closed eye is a line this thick.
    public static let eyeLineWidth: CGFloat = 2.1
    public static let mouthLineWidth: CGFloat = 2.3

    /// Eye centers (top of the lid), left then right.
    public static func eyeCenters(_ body: MeepleIcon.Body) -> [CGPoint] {
        let f = face(body)
        return [p(f.center.x - f.gap, f.center.y - f.tilt / 2), p(f.center.x + f.gap, f.center.y + f.tilt / 2)]
    }

    /// Both eyes as filled half-moons with a flat top. `open` 1 is the normal sleepy look, 0 is shut (a flat line).
    public static func eyes(_ body: MeepleIcon.Body, open: CGFloat) -> Path {
        let f = face(body), o = max(0, min(1, open))
        var path = Path()
        for e in eyeCenters(body) {
            let w = f.eyeWidth, h = f.lid * o
            path.move(to: p(e.x - w / 2, e.y))
            path.addLine(to: p(e.x + w / 2, e.y))
            // A round bowl under the flat lid: a cubic with both controls at 4/3 h reaches h deep.
            path.addCurve(to: p(e.x - w / 2, e.y), control1: p(e.x + w / 2, e.y + h * 4 / 3), control2: p(e.x - w / 2, e.y + h * 4 / 3))
            path.closeSubpath()
        }
        return path
    }

    /// The mouth as a stroked line, and (for "o") a filled dot.
    public static func mouth(_ body: MeepleIcon.Body) -> (stroke: Path, fill: Path) {
        let f = face(body)
        let mx = f.center.x + f.mouthOffset.width, my = f.center.y + f.mouthOffset.height
        var s = Path(), fill = Path()
        switch f.mouth {
        case .smirk(let dir):
            s.move(to: p(mx - 2.8 * dir, my))
            s.addQuadCurve(to: p(mx + 2.8 * dir, my - 0.9), control: p(mx - 0.2 * dir, my + 2.3))
        case .smile:
            s.move(to: p(mx - 3.2, my))
            s.addQuadCurve(to: p(mx + 3.2, my), control: p(mx, my + 2.8))
        case .flat:
            s.move(to: p(mx - 2.6, my))
            s.addQuadCurve(to: p(mx + 2.6, my + 0.2), control: p(mx, my + 1.0))
        case .o:
            fill.addEllipse(in: CGRect(x: mx - 1.7, y: my - 1.4, width: 3.4, height: 3.6))
        }
        return (s, fill)
    }

    /// Each face part's area (strokes included), before any look-around shift: left eye, right eye, mouth.
    public static func faceParts(_ body: MeepleIcon.Body) -> [CGRect] {
        let f = face(body), m = mouth(body), e = eyeLineWidth / 2
        var parts = eyeCenters(body).map { c in
            CGRect(x: c.x - f.eyeWidth / 2 - e, y: c.y - e, width: f.eyeWidth + 2 * e, height: f.lid + 2 * e)
        }
        if !m.stroke.isEmpty { parts.append(m.stroke.boundingRect.insetBy(dx: -mouthLineWidth / 2, dy: -mouthLineWidth / 2)) }
        if !m.fill.isEmpty { parts.append(m.fill.boundingRect) }
        return parts
    }

    /// The biggest look-around shift from `Gaze` (face offset), before `room` scales it down.
    public static let maxLook = CGSize(width: 7, height: 5)
}

/// The head silhouette as a Shape (scaled to fit, centered).
public struct MeepleBodyShape: Shape {
    public var body: MeepleIcon.Body
    public init(_ body: MeepleIcon.Body) { self.body = body }
    public func path(in rect: CGRect) -> Path {
        MeepleGeometry.body(body).applying(MeepleIconView.fit(rect))
    }
}

/// A flat colored head with a small sleepy face. No gradients or shadows.
public struct MeepleIconView: View {
    public var icon: MeepleIcon
    public var color: Color
    public var faceColor: Color
    /// Shifts the face inside the head, in the 48-unit drawing space (for looking around).
    public var lookOffset: CGSize
    /// nil draws the normal face. 0 to 1: 1 is the normal sleepy eyes, 0 is shut (mid-blink or asleep).
    public var eyeOpenness: CGFloat?
    public init(icon: MeepleIcon, color: Color, faceColor: Color = MeepleTheme.faceInk, lookOffset: CGSize = .zero,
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
            let b = icon.body
            ctx.fill(MeepleGeometry.body(b).applying(t), with: .color(color))
            let room = MeepleGeometry.face(b).room
            let shift = CGAffineTransform(translationX: lookOffset.width * room, y: lookOffset.height * room)
            let ink = GraphicsContext.Shading.color(faceColor)
            let eyes = MeepleGeometry.eyes(b, open: eyeOpenness ?? 1).applying(shift).applying(t)
            ctx.fill(eyes, with: ink)
            ctx.stroke(eyes, with: ink, style: StrokeStyle(lineWidth: MeepleGeometry.eyeLineWidth * t.a, lineCap: .round, lineJoin: .round))
            let m = MeepleGeometry.mouth(b)
            ctx.stroke(m.stroke.applying(shift).applying(t), with: ink,
                       style: StrokeStyle(lineWidth: MeepleGeometry.mouthLineWidth * t.a, lineCap: .round, lineJoin: .round))
            ctx.fill(m.fill.applying(shift).applying(t), with: ink)
        }
        .accessibilityHidden(true)
    }
}

/// The Meeple mascot: a soft lavender round head with a sleepy, deadpan face. Draws at any size.
public struct MascotFace: View {
    public static let lavender = Color(red: 0xA9 / 255, green: 0x9B / 255, blue: 0xF7 / 255)
    public static let ink = MeepleTheme.faceInk
    var size: CGFloat
    public init(size: CGFloat = 52) { self.size = size }
    public var body: some View {
        MeepleIconView(icon: MeepleIcon(body: .round), color: Self.lavender, faceColor: Self.ink)
            .frame(width: size, height: size)
            .accessibilityElement()
            .accessibilityLabel("Meeple")
    }
}

/// PNG of a bot head, e.g. for notification attachments.
@MainActor
public enum MeepleRenderer {
    public static func pngData(icon: MeepleIcon, colorHex: String, size: CGFloat = 128) -> Data? {
        let (fill, face) = BotAvatar.fill(for: colorHex)
        let renderer = ImageRenderer(content: MeepleIconView(icon: icon, color: fill, faceColor: face)
            .frame(width: size, height: size))
        renderer.scale = 2
        guard let cg = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }
}
