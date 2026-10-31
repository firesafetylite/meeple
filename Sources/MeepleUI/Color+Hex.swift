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

/// A bot's head in its tint. Off white follows the app accent (dark gray in light mode).
public struct BotAvatar: View {
    let colorHex: String
    let icon: MeepleIcon
    var size: CGFloat
    /// nil: a still face. true: awake and glancing around. false: asleep, eyes closed, breathing slowly.
    var awake: Bool?
    /// Makes each bot move differently from the others.
    var seed: UInt64

    public init(colorHex: String, icon: String, size: CGFloat = 28, awake: Bool? = nil, seed: UInt64? = nil) {
        self.awake = awake
        self.seed = seed ?? Gaze.seed(from: colorHex + icon)
        self.colorHex = colorHex
        self.icon = MeepleIcon.migrate(icon)
        self.size = size
    }

    public init(bot: Bot, size: CGFloat = 28, awake: Bool? = nil) {
        self.init(colorHex: bot.colorHex, icon: bot.icon, size: size, awake: awake, seed: Gaze.seed(from: "\(bot.id)"))
    }

    public static func fill(for hex: String) -> (Color, Color) {
        let tint = BotPalette.tint(for: hex)
        if tint == BotPalette.offWhite { return (MeepleTheme.accent, MeepleTheme.onAccent) }
        return (Color(hex: tint), BotPalette.isDark(hex) ? MeepleTheme.lightFace : MeepleTheme.faceInk)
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
                let g = Gaze.sample(for: icon.body, at: context.date.timeIntervalSinceReferenceDate, seed: seed)
                let k = size / 48
                MeepleIconView(icon: icon, color: fill, faceColor: face,
                               lookOffset: CGSize(width: g.offset.width * b, height: g.offset.height * b),
                               eyeOpenness: CGFloat(b) * g.openness)
                    .frame(width: size, height: size)
                    .scaleEffect(x: 1 + (1 - g.squash) * 0.5 * b, y: 1 + (g.squash - 1) * b, anchor: .bottom)
                    .rotationEffect(.degrees(g.tilt * b), anchor: .bottom)
                    .offset(x: g.sway.width * k * b, y: g.sway.height * k * b)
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

/// What a bot's face and head are doing at one moment. Offsets are in the 48-unit drawing space.
public struct GazePose: Equatable {
    /// Where the face sits inside the body (the head turning).
    public var offset: CGSize = .zero
    /// 1 is open, 0 is mid-blink.
    public var openness: CGFloat = 1
    /// The whole body leaning, in degrees. Positive leans right.
    public var tilt: Double = 0
    /// The whole body shifting sideways, and lifting (negative y is up).
    public var sway: CGSize = .zero
    /// Vertical stretch of the body, 1 is normal.
    public var squash: CGFloat = 1
}

/// Every kind of bot moves in its own way while it works, and never repeats itself: time is cut into short
/// beats, each beat picks a random new pose (from a fixed seed, so it is predictable in tests), and the bot
/// eases from one pose to the next. Now and then it nods, hops or shakes its head.
public enum Gaze {
    /// How a kind of bot likes to move. Ranges are the biggest swing in each direction.
    struct Personality {
        var lookX: Double, lookY: Double      // face shift
        var tilt: Double                      // degrees
        var sway: Double, lift: Double        // body shift
        var pace: Double                      // above 1 is livelier
        var hop: Double, shake: Double, nod: Double   // chance per beat
        var rest: Double                      // chance a beat is a calm, near-centre pose
    }

    static func personality(_ body: MeepleIcon.Body) -> Personality {
        switch body {
        case .round:    return Personality(lookX: 4.2, lookY: 2.6, tilt: 12, sway: 1.8, lift: 1.0, pace: 0.85, hop: 0.10, shake: 0.08, nod: 0.22, rest: 0.25)   // calm, like the mascot
        case .flower:   return Personality(lookX: 4.5, lookY: 2.2, tilt: 11, sway: 1.6, lift: 1.0, pace: 1.0, hop: 0.10, shake: 0.06, nod: 0.25, rest: 0.20)    // reading
        case .blob:     return Personality(lookX: 4.0, lookY: 4.2, tilt: 14, sway: 1.8, lift: 1.2, pace: 0.8, hop: 0.12, shake: 0.14, nod: 0.12, rest: 0.25)    // thinking, glances up
        case .cloud:    return Personality(lookX: 4.8, lookY: 1.2, tilt: 9, sway: 2.6, lift: 0.8, pace: 1.4, hop: 0.08, shake: 0.10, nod: 0.10, rest: 0.10)     // scanning, quick
        case .star:     return Personality(lookX: 4.2, lookY: 3.2, tilt: 16, sway: 1.8, lift: 1.8, pace: 1.1, hop: 0.30, shake: 0.08, nod: 0.18, rest: 0.12)    // curious, bouncy
        case .ghost:    return Personality(lookX: 4.6, lookY: 1.6, tilt: 12, sway: 2.4, lift: 1.8, pace: 1.3, hop: 0.16, shake: 0.22, nod: 0.06, rest: 0.12)    // watchful, jumpy
        case .bean:     return Personality(lookX: 4.0, lookY: 2.4, tilt: 18, sway: 2.0, lift: 0.8, pace: 0.65, hop: 0.06, shake: 0.05, nod: 0.30, rest: 0.22)   // daydreaming, lazy
        case .triangle: return Personality(lookX: 4.4, lookY: 2.0, tilt: 15, sway: 2.2, lift: 1.4, pace: 1.2, hop: 0.20, shake: 0.12, nod: 0.10, rest: 0.12)    // sharp, alert
        case .square:   return Personality(lookX: 4.6, lookY: 1.8, tilt: 9, sway: 1.4, lift: 0.8, pace: 0.9, hop: 0.06, shake: 0.10, nod: 0.28, rest: 0.25)     // steady, nods along
        case .egg:      return Personality(lookX: 3.8, lookY: 3.6, tilt: 13, sway: 1.6, lift: 1.4, pace: 0.95, hop: 0.14, shake: 0.06, nod: 0.18, rest: 0.20)   // wobbly, looks up
        case .hexagon:  return Personality(lookX: 4.8, lookY: 2.0, tilt: 10, sway: 2.2, lift: 1.0, pace: 1.15, hop: 0.10, shake: 0.16, nod: 0.12, rest: 0.15)  // busy, methodical
        case .drop:     return Personality(lookX: 4.0, lookY: 2.8, tilt: 17, sway: 2.0, lift: 1.6, pace: 1.05, hop: 0.22, shake: 0.06, nod: 0.14, rest: 0.16)   // springy, sways
        }
    }

    /// A stable 0 to 1 random number for (seed, beat, slot).
    static func rand(_ seed: UInt64, _ beat: Int, _ k: UInt64) -> Double {
        var z = seed &+ UInt64(bitPattern: Int64(beat)) &* 0x9E3779B97F4A7C15 &+ k &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z = z ^ (z >> 31)
        return Double(z >> 11) / Double(1 << 53)
    }

    /// A stable seed from any text, such as a bot's id.
    public static func seed(from text: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in text.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h
    }

    private static func target(_ p: Personality, _ seed: UInt64, _ beat: Int) -> GazePose {
        if rand(seed, beat, 1) < p.rest {
            // A calm beat: nearly centred, a small drift so it never looks frozen.
            return GazePose(offset: CGSize(width: (rand(seed, beat, 2) - 0.5) * 1.2, height: (rand(seed, beat, 3) - 0.5) * 0.8))
        }
        let x = (rand(seed, beat, 4) * 2 - 1) * p.lookX
        let y = (rand(seed, beat, 5) * 2 - 1) * p.lookY
        // The head leans the way it looks, most of the time.
        let lean = rand(seed, beat, 6) < 0.8 ? 1.0 : -1.0
        let tilt = lean * (x / p.lookX) * p.tilt * (0.6 + 0.4 * rand(seed, beat, 7))
        let sway = CGSize(width: (x / p.lookX) * p.sway * (0.5 + 0.5 * rand(seed, beat, 8)),
                          height: -rand(seed, beat, 9) * p.lift)
        let squash = 1 + (rand(seed, beat, 10) - 0.5) * 0.08
        return GazePose(offset: CGSize(width: x, height: y), openness: 1, tilt: tilt, sway: sway, squash: CGFloat(squash))
    }

    private static func mix(_ a: GazePose, _ b: GazePose, _ e: Double) -> GazePose {
        func m(_ x: Double, _ y: Double) -> Double { x + (y - x) * e }
        return GazePose(offset: CGSize(width: m(a.offset.width, b.offset.width), height: m(a.offset.height, b.offset.height)),
                        openness: 1,
                        tilt: m(a.tilt, b.tilt),
                        sway: CGSize(width: m(a.sway.width, b.sway.width), height: m(a.sway.height, b.sway.height)),
                        squash: CGFloat(m(Double(a.squash), Double(b.squash))))
    }

    /// The pose of a bot of this kind, `t` seconds in, for this seed.
    public static func sample(for body: MeepleIcon.Body, at t: Double, seed: UInt64 = 1) -> GazePose {
        let p = personality(body)
        let slotLen = 1.5 / p.pace
        let beat = Int((t / slotLen).rounded(.down))
        let phase = t - Double(beat) * slotLen

        // Ease from the last beat's pose to this beat's, starting after a random pause.
        let delay = rand(seed, beat, 11) * 0.45 * slotLen
        let dur = (0.25 + 0.4 * rand(seed, beat, 12)) / p.pace
        let f = max(0, min(1, (phase - delay) / dur))
        let e = f * f * (3 - 2 * f)
        var pose = mix(target(p, seed, beat - 1), target(p, seed, beat), e)

        // Occasionally: a hop, a head shake, or a nod. These ride on top of the move.
        if rand(seed, beat, 20) < p.hop {
            let start = rand(seed, beat, 21) * slotLen * 0.5, w = 0.5 / p.pace
            if phase >= start, phase <= start + w {
                let x = (phase - start) / w
                pose.sway.height -= (1.4 + p.lift) * sin(.pi * x)
                pose.squash += CGFloat(0.05 * sin(2 * .pi * x))
            }
        }
        if rand(seed, beat, 30) < p.shake {
            let start = rand(seed, beat, 31) * slotLen * 0.4, w = 1.0 / p.pace
            if phase >= start, phase <= start + w {
                let x = (phase - start) / w
                pose.tilt += 12 * sin(2 * .pi * 2 * x) * (1 - x)
                pose.offset.width += 2.2 * sin(2 * .pi * 2 * x) * (1 - x)
            }
        }
        if rand(seed, beat, 40) < p.nod {
            let start = rand(seed, beat, 41) * slotLen * 0.4, w = 0.9 / p.pace
            if phase >= start, phase <= start + w {
                let x = (phase - start) / w
                let dip = sin(2 * .pi * 2 * x) * (1 - x)
                pose.offset.height += 2.2 * dip
                pose.sway.height += 0.9 * dip
                pose.tilt += 3 * dip
            }
        }

        // Blinks at random moments, sometimes twice in a row.
        if rand(seed, beat, 50) < 0.6 {
            let m = 0.2 + rand(seed, beat, 51) * max(0.1, slotLen - 0.4)
            var moments = [m]
            if rand(seed, beat, 52) < 0.2 { moments.append(m + 0.3) }
            for mm in moments where abs(phase - mm) < 0.1 { pose.openness = CGFloat(abs(phase - mm) / 0.1) }
        }
        return pose
    }
}
