import SwiftUI
import MeepleCore

extension Color {
    /// "#RRGGBB" -> Color. Falls back to gray.
    public init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else {
            self = .gray
            return
        }
        self = Color(red: Double((v >> 16) & 0xFF) / 255,
                     green: Double((v >> 8) & 0xFF) / 255,
                     blue: Double(v & 0xFF) / 255)
    }
}

/// A bot's blob in its tint. Off white follows the app accent (dark gray in light mode).
public struct BotAvatar: View {
    let colorHex: String
    let icon: MeepleIcon
    var size: CGFloat
    /// nil: a still face. true: awake and glancing around. false: asleep, eyes closed, breathing slowly.
    var awake: Bool?

    public init(colorHex: String, icon: String, size: CGFloat = 28, awake: Bool? = nil) {
        self.awake = awake
        self.colorHex = colorHex
        self.icon = MeepleIcon.migrate(icon)
        self.size = size
    }

    public init(bot: Bot, size: CGFloat = 28, awake: Bool? = nil) {
        self.init(colorHex: bot.colorHex, icon: bot.icon, size: size, awake: awake)
    }

    public static func fill(for hex: String) -> (Color, Color) {
        let tint = BotPalette.tint(for: hex)
        return tint == BotPalette.offWhite ? (MeepleTheme.accent, MeepleTheme.onAccent) : (Color(hex: tint), MeepleTheme.face)
    }

    public var body: some View {
        let (fill, face) = Self.fill(for: colorHex)
        if awake == false {
            MeepleIconView(icon: icon, color: fill, faceColor: face, eyeOpenness: 0)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else if awake == true {
            TimelineView(.animation) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                let m = BotMotion.pose(for: icon.body, at: t, awake: true)
                MeepleIconView(icon: icon, color: fill, faceColor: face,
                               lookOffset: LookAround.offset(at: t + m.phase),
                               eyeOpenness: LookAround.eyeOpenness(at: t + m.phase))
                    .frame(width: size, height: size)
                    .scaleEffect(x: m.scaleX, y: m.scaleY, anchor: .bottom)
                    .rotationEffect(.degrees(m.rotation), anchor: m.anchor)
                    .offset(x: m.dx * size, y: m.dy * size)
            }
            .accessibilityHidden(true)
        } else {
            MeepleIconView(icon: icon, color: fill, faceColor: face)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

/// A slow glance left, then right, then back to centre, repeating every six seconds.
public enum LookAround {
    static let keyframes: [(t: Double, x: Double, y: Double)] = [
        (0, 0, 0), (1.4, 0, 0), (1.9, -3, -0.6), (3.0, -3, -0.6),
        (3.6, 3, 0), (4.6, 3, 0), (5.1, 0, 0), (6, 0, 0),
    ]

    /// Eyes stay open and blink briefly every four seconds.
    public static func eyeOpenness(at time: TimeInterval) -> CGFloat {
        let p = time.truncatingRemainder(dividingBy: 4)
        guard p > 3.7, p < 3.9 else { return 1 }
        return CGFloat(abs(p - 3.8) / 0.1)
    }

    public static func offset(at time: TimeInterval) -> CGSize {
        let p = time.truncatingRemainder(dividingBy: 6)
        for i in 1..<keyframes.count where p <= keyframes[i].t {
            let a = keyframes[i - 1], b = keyframes[i]
            let f = (p - a.t) / (b.t - a.t)
            let e = f * f * (3 - 2 * f)
            return CGSize(width: a.x + (b.x - a.x) * e, height: a.y + (b.y - a.y) * e)
        }
        return .zero
    }
}

/// Three dots that rise and fade in turn while a bot is thinking.
public struct ThinkingDots: View {
    public init() {}
    public var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { i in
                    let wave = (sin(t * 6 - Double(i) * 0.9) + 1) / 2
                    Circle()
                        .fill(MeepleTheme.muted)
                        .frame(width: 6, height: 6)
                        .opacity(0.35 + 0.65 * wave)
                        .offset(y: -3 * wave)
                }
            }
            .frame(height: 16)
        }
        .accessibilityLabel("Thinking")
    }
}

/// The green dot when a bot is working, a grey one when it is asleep.
public struct StatusDot: View {
    let awake: Bool
    var size: CGFloat
    public init(awake: Bool, size: CGFloat = 6) { self.awake = awake; self.size = size }
    public var body: some View {
        Circle()
            .fill(awake ? Color(red: 0.40, green: 0.80, blue: 0.50) : MeepleTheme.muted)
            .frame(width: size, height: size)
            .animation(.easeInOut(duration: 0.3), value: awake)
    }
}

/// Each kind of bot has its own way of moving: awake it is lively, asleep it only breathes in its own style.
public enum BotMotion {
    public struct Pose {
        var scaleX: CGFloat = 1, scaleY: CGFloat = 1
        var rotation: Double = 0
        var dx: CGFloat = 0, dy: CGFloat = 0
        var anchor: UnitPoint = .bottom
        var phase: Double = 0
    }

    public static func pose(for body: MeepleIcon.Body, at t: Double, awake: Bool) -> Pose {
        let k: Double = awake ? 1 : 0.35   // sleeping is calmer
        var p = Pose()
        switch body {
        case .flower:   // sways like it is on a stem
            p.rotation = 5 * k * sin(t * (awake ? 2.2 : 0.9)); p.anchor = .bottom; p.phase = 0
        case .blob:     // squishes and bounces
            let s = sin(t * (awake ? 4 : 1.3))
            p.scaleX = 1 + 0.05 * k * s; p.scaleY = 1 - 0.07 * k * s; p.phase = 1.1
        case .cloud:    // drifts side to side
            p.dx = 0.05 * k * sin(t * (awake ? 1.6 : 0.6)); p.dy = -0.015 * k * sin(t * (awake ? 3.2 : 1.2)); p.phase = 2.3
        case .star:     // pulses and twirls a little
            let s = 1 + 0.06 * k * sin(t * (awake ? 3.4 : 1.1))
            p.scaleX = s; p.scaleY = s; p.rotation = 4 * k * sin(t * (awake ? 1.3 : 0.5)); p.anchor = .center; p.phase = 3.4
        case .ghost:    // floats up and down
            p.dy = -0.06 * k * (sin(t * (awake ? 2.6 : 0.9)) + 1) / 2; p.phase = 4.5
        case .bean:     // wobbles from side to side
            p.rotation = 8 * k * sin(t * (awake ? 2.4 : 1.0)); p.anchor = .bottomLeading; p.phase = 5.6
        }
        return p
    }
}
