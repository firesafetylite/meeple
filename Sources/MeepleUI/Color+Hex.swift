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
        if tint == BotPalette.offWhite { return (MeepleTheme.accent, MeepleTheme.onAccent) }
        return (Color(hex: tint), BotPalette.isDark(hex) ? MeepleTheme.lightFace : MeepleTheme.face)
    }

    /// A bot's chat bubble and the text color that reads on it: white on dark colors, near-black on light ones.
    /// Off white stays the neutral bubble so it never looks like your own.
    public static func bubble(for hex: String) -> (fill: Color, ink: Color) {
        let tint = BotPalette.tint(for: hex)
        if tint == BotPalette.offWhite { return (MeepleTheme.bubble, MeepleTheme.text) }
        return (Color(hex: tint), BotPalette.isDark(hex) ? Color.white : MeepleTheme.face)
    }

    /// How long falling asleep or waking up takes.
    static let transition: TimeInterval = 0.8

    @State private var blendFrom: Double = 0
    @State private var blendTo: Double = 0
    @State private var changedAt: Date = .distantPast
    @State private var running = false
    @State private var seeded = false

    private func blend(at now: Date) -> Double {
        let f = max(0, min(1, now.timeIntervalSince(changedAt) / Self.transition))
        let e = f * f * (3 - 2 * f)
        return blendFrom + (blendTo - blendFrom) * e
    }

    public var body: some View {
        let (fill, face) = Self.fill(for: colorHex)
        if awake == nil {
            MeepleIconView(icon: icon, color: fill, faceColor: face)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            // Asleep and awake are one animation: the eyes open and start looking around (or settle
            // and close) gradually, so nothing cuts off. The clock only runs while moving.
            TimelineView(.animation(paused: !running)) { context in
                let b = blend(at: context.date)
                let g = Gaze.sample(for: icon.body, at: context.date.timeIntervalSinceReferenceDate)
                MeepleIconView(icon: icon, color: fill, faceColor: face,
                               lookOffset: CGSize(width: g.offset.width * b, height: g.offset.height * b),
                               eyeOpenness: CGFloat(b) * g.openness)
                    .frame(width: size, height: size)
            }
            .accessibilityHidden(true)
            .onAppear {
                guard !seeded else { return }
                seeded = true
                blendFrom = awake == true ? 1 : 0
                blendTo = blendFrom
                running = awake == true
            }
            .onChange(of: awake) { _, now in
                guard let now else { return }
                let t = Date()
                blendFrom = blend(at: t)
                blendTo = now ? 1 : 0
                changedAt = t
                running = true
                if !now {
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(Self.transition + 0.1))
                        if awake == false { running = false }
                    }
                }
            }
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

/// Every kind of bot looks around in its own way while it works. Offsets are in the 48-unit drawing space.
public enum Gaze {
    typealias Key = (t: Double, x: Double, y: Double)

    static func interpolate(_ keys: [Key], period: Double, at time: Double) -> CGSize {
        let p = time.truncatingRemainder(dividingBy: period)
        for i in 1..<keys.count where p <= keys[i].t {
            let a = keys[i - 1], b = keys[i]
            let f = b.t == a.t ? 1 : (p - a.t) / (b.t - a.t)
            let e = f * f * (3 - 2 * f)
            return CGSize(width: a.x + (b.x - a.x) * e, height: a.y + (b.y - a.y) * e)
        }
        return .zero
    }

    /// Eyes close briefly at the given moments (seconds into the period).
    static func blink(period: Double, at time: Double, moments: [Double]) -> CGFloat {
        let p = time.truncatingRemainder(dividingBy: period)
        for m in moments where abs(p - m) < 0.1 { return CGFloat(abs(p - m) / 0.1) }
        return 1
    }

    public static func sample(for body: MeepleIcon.Body, at t: Double) -> (offset: CGSize, openness: CGFloat) {
        switch body {
        case .flower:  // reading: scans along a line, then jumps back to the start of the next line
            let keys: [Key] = [(0, -3, 1.2), (0.3, -3, 1.2), (1.8, 3, 1.2), (2.0, -3, 2.2), (2.3, -3, 2.2), (3.8, 3, 2.2), (4.0, -3, 1.2), (4.6, -3, 1.2)]
            return (interpolate(keys, period: 4.6, at: t), blink(period: 4.6, at: t, moments: [4.3]))
        case .blob:    // thinking: gazes up and to the side, holds, drifts across, comes back
            let keys: [Key] = [(0, 0, 0), (0.7, 2.8, -2.6), (2.6, 2.8, -2.6), (3.4, -2.8, -2.4), (5.2, -2.8, -2.4), (6.0, 0, 0), (7.0, 0, 0)]
            return (interpolate(keys, period: 7, at: t), blink(period: 7, at: t, moments: [3.0, 6.5]))
        case .cloud:   // scanning: quick darts left and right with short stops
            let keys: [Key] = [(0, 0, 0), (0.15, -3, 0), (0.7, -3, 0), (0.85, 3, 0), (1.5, 3, 0), (1.65, -1.5, 0.5), (2.1, -1.5, 0.5), (2.25, 0, 0), (3.2, 0, 0)]
            return (interpolate(keys, period: 3.2, at: t), blink(period: 3.2, at: t, moments: [2.9]))
        case .star:    // curious: eyes trace a slow circle
            let period = 4.0
            let a = t.truncatingRemainder(dividingBy: period) / period * 2 * .pi
            return (CGSize(width: 2.8 * cos(a), height: 2.2 * sin(a)), blink(period: period, at: t, moments: [3.5]))
        case .ghost:   // watchful: tiny quick glances, checking over each shoulder, with a double blink
            let keys: [Key] = [(0, 0, 0), (0.1, -3, -0.3), (0.6, -3, -0.3), (0.7, 0, 0), (1.2, 0, 0), (1.3, 3, -0.3), (1.8, 3, -0.3), (1.9, 0, 0), (3.6, 0, 0)]
            return (interpolate(keys, period: 3.6, at: t), blink(period: 3.6, at: t, moments: [2.8, 3.1]))
        case .bean:    // daydreaming: a slow lazy figure eight
            let period = 8.0
            let a = t.truncatingRemainder(dividingBy: period) / period * 2 * .pi
            return (CGSize(width: 3 * sin(a), height: 1.4 * sin(2 * a) + 0.4), blink(period: period, at: t, moments: [5.5]))
        }
    }
}
