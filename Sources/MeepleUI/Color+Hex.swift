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
    /// nil or false: a still face (idle, no clock running). true: working, lively and bouncy.
    var awake: Bool?
    /// A paused bot dozes: still, eyes shut (where the avatar shows live state).
    var sleeping: Bool
    /// Makes each bot move differently from the others.
    var seed: UInt64

    public init(colorHex: String, icon: String, size: CGFloat = 28, awake: Bool? = nil, seed: UInt64? = nil, sleeping: Bool = false) {
        self.awake = awake
        self.sleeping = sleeping
        self.seed = seed ?? Gaze.seed(from: colorHex + icon)
        self.colorHex = colorHex
        self.icon = MeepleIcon.migrate(icon)
        self.size = size
    }

    public init(bot: Bot, size: CGFloat = 28, awake: Bool? = nil) {
        self.init(colorHex: bot.colorHex, icon: bot.icon, size: size, awake: awake, seed: Gaze.seed(from: "\(bot.id)"), sleeping: bot.paused)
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

    /// How long speeding up into work, or calming back down, takes.
    static let transition: TimeInterval = 0.8

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var blendFrom: Double = 0
    @State private var blendTo: Double = 0
    @State private var changedAt: Date = .distantPast
    @State private var seeded = false
    @State private var running = false

    private func blend(at now: Date) -> Double {
        let f = max(0, min(1, now.timeIntervalSince(changedAt) / Self.transition))
        let e = f * f * (3 - 2 * f)
        return blendFrom + (blendTo - blendFrom) * e
    }

    /// The pose at time `t`. `busy` 0 is idle: exactly the rest pose (still, eyes open). 1 is working: the full
    /// lively motion. In between (the 0.8s ramp up or down) the motion grows from, or settles back to, rest.
    public static func pose(for body: MeepleIcon.Body, at t: Double, seed: UInt64, busy: Double,
                            reduceMotion: Bool = false) -> GazePose {
        let k = max(0, min(1, busy))
        guard k > 0 else { return GazePose() }
        var g = Gaze.sample(for: body, at: t, seed: seed, energy: Gaze.busy)
        // Reduce Motion: blinks and a faint drift only.
        if reduceMotion { g = g.damped(0.12) }
        var out = g.damped(k)
        out.openness = 1 + (g.openness - 1) * CGFloat(k)
        return out
    }

    public var body: some View {
        let (fill, face) = Self.fill(for: colorHex)
        if awake == nil || sleeping || (!running && blendTo == 0) {
            // Idle, paused or a plain picture: a still face, and no clock running. Paused bots doze with eyes shut.
            MeepleIconView(icon: icon, color: fill, faceColor: face, eyeOpenness: awake != nil && sleeping ? 0 : nil)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
                .onAppear(perform: start)
                .onChange(of: awake) { _, now in change(now) }
        } else {
            // Working: the full motion, ramping up over 0.8s and back down to rest when the bot finishes.
            TimelineView(.animation(minimumInterval: reduceMotion ? 1.0 / 20 : 1.0 / 60, paused: !running)) { context in
                let g = Self.pose(for: icon.body, at: context.date.timeIntervalSinceReferenceDate, seed: seed,
                                  busy: blend(at: context.date), reduceMotion: reduceMotion)
                PosedAvatar(icon: icon, fill: fill, face: face, size: size, pose: g)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
            .onAppear(perform: start)
            .onChange(of: awake) { _, now in change(now) }
        }
    }

    private func start() {
        guard !seeded else { return }
        seeded = true
        blendFrom = awake == true ? 1 : 0
        blendTo = blendFrom
        running = awake == true
    }

    private func change(_ now: Bool?) {
        let active = now == true
        let t = Date()
        blendFrom = blend(at: t)
        blendTo = active ? 1 : 0
        changedAt = t
        if active { running = true; return }
        // Settle back to rest, then stop the clock.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.transition + 0.1))
            if awake != true { running = false }
        }
    }
}

/// One frame of a bot's head in a pose: the face slides inside the head, the head leans, shifts, hops and squashes.
public struct PosedAvatar: View {
    let icon: MeepleIcon, fill: Color, face: Color, size: CGFloat, pose: GazePose
    public init(icon: MeepleIcon, fill: Color, face: Color, size: CGFloat, pose: GazePose) {
        self.icon = icon; self.fill = fill; self.face = face; self.size = size; self.pose = pose
    }
    public var body: some View {
        let k = size / 48, g = pose
        MeepleIconView(icon: icon, color: fill, faceColor: face, lookOffset: g.offset, eyeOpenness: g.openness)
            .frame(width: size, height: size)
            .scaleEffect(x: 1 + (1 - g.squash) * 0.6, y: g.squash, anchor: .bottom)
            .rotationEffect(.degrees(g.tilt), anchor: UnitPoint(x: 0.5, y: 0.8))
            .offset(x: g.sway.width * k, y: g.sway.height * k)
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

    /// The same pose with every movement scaled by `k` (blinks kept).
    public func damped(_ k: Double) -> GazePose {
        GazePose(offset: CGSize(width: offset.width * k, height: offset.height * k), openness: openness, tilt: tilt * k,
                 sway: CGSize(width: sway.width * k, height: sway.height * k), squash: 1 + (squash - 1) * k)
    }

    /// Part way (`e`, 0 to 1) from this pose to `b`.
    public func mixed(with b: GazePose, _ e: Double) -> GazePose {
        func m(_ x: Double, _ y: Double) -> Double { x + (y - x) * e }
        return GazePose(offset: CGSize(width: m(offset.width, b.offset.width), height: m(offset.height, b.offset.height)),
                        openness: CGFloat(m(Double(openness), Double(b.openness))),
                        tilt: m(tilt, b.tilt),
                        sway: CGSize(width: m(sway.width, b.sway.width), height: m(sway.height, b.sway.height)),
                        squash: CGFloat(m(Double(squash), Double(b.squash))))
    }
}

/// Every kind of bot moves in its own way and never repeats itself: time is cut into short beats, each beat
/// picks a random new pose (from a fixed seed, so it is predictable in tests), and the bot snaps to it with a
/// small overshoot. Underneath it always breathes and sways; on top it hops, shakes, nods, wiggles, looks
/// around or holds a curious tilt. A working bot (higher energy) moves faster, bigger and bounces.
public enum Gaze {
    /// Energy for a bot that is just sitting there, and for one that is working.
    public static let idle = 0.8
    public static let busy = 1.4

    /// The biggest values a pose ever reaches.
    public static let maxTilt = 28.0
    public static let maxSway = CGSize(width: 5.5, height: 7)   // up to ~11% sideways and ~15% up of the avatar
    public static let squashRange: ClosedRange<CGFloat> = 0.87...1.12

    /// How a kind of bot likes to move. Ranges are the biggest swing in each direction.
    struct Personality {
        var lookX: Double, lookY: Double      // face shift
        var tilt: Double                      // degrees
        var sway: Double, lift: Double        // body shift
        var pace: Double                      // above 1 is livelier
        var hop: Double, shake: Double, nod: Double   // chance per beat
        var rest: Double                      // chance a beat is a calm, near-centre pose
        var big: Double = 0.14                // chance per beat of a bigger move
    }

    static func personality(_ body: MeepleIcon.Body) -> Personality {
        switch body {
        case .round:    return Personality(lookX: 6.0, lookY: 4.0, tilt: 18, sway: 3.6, lift: 2.0, pace: 0.85, hop: 0.16, shake: 0.12, nod: 0.24, rest: 0.12)   // calm, like the mascot
        case .flower:   return Personality(lookX: 6.2, lookY: 3.6, tilt: 17, sway: 3.4, lift: 2.0, pace: 1.0, hop: 0.16, shake: 0.10, nod: 0.26, rest: 0.10)    // reading
        case .mushroom: return Personality(lookX: 6.6, lookY: 2.6, tilt: 15, sway: 4.6, lift: 1.6, pace: 1.3, hop: 0.14, shake: 0.16, nod: 0.12, rest: 0.06)    // scanning, quick
        case .ghost:    return Personality(lookX: 6.4, lookY: 3.0, tilt: 20, sway: 4.4, lift: 3.0, pace: 1.2, hop: 0.24, shake: 0.26, nod: 0.08, rest: 0.06)    // watchful, jumpy
        case .cat:      return Personality(lookX: 5.8, lookY: 3.8, tilt: 24, sway: 3.8, lift: 1.6, pace: 0.75, hop: 0.12, shake: 0.08, nod: 0.30, rest: 0.12, big: 0.2)   // daydreaming, curious
        case .square:   return Personality(lookX: 6.4, lookY: 3.2, tilt: 15, sway: 3.2, lift: 1.6, pace: 0.9, hop: 0.12, shake: 0.14, nod: 0.32, rest: 0.12)    // steady, nods along
        case .pill:     return Personality(lookX: 5.6, lookY: 4.4, tilt: 19, sway: 3.6, lift: 2.6, pace: 0.95, hop: 0.20, shake: 0.10, nod: 0.20, rest: 0.10)   // wobbly, looks up
        case .diamond:  return Personality(lookX: 6.6, lookY: 3.4, tilt: 16, sway: 4.2, lift: 2.0, pace: 1.1, hop: 0.16, shake: 0.20, nod: 0.14, rest: 0.08)   // busy, methodical
        case .drop:     return Personality(lookX: 5.8, lookY: 4.0, tilt: 23, sway: 4.0, lift: 2.8, pace: 1.0, hop: 0.30, shake: 0.08, nod: 0.16, rest: 0.08)    // springy, sways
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

    /// The personality for this body, nudged per bot (so two Round bots still differ) and by energy.
    static func tuned(_ body: MeepleIcon.Body, _ seed: UInt64, _ energy: Double) -> Personality {
        var p = personality(body)
        let pace = 0.85 + 0.35 * rand(seed, Int.min, 90), amp = 0.85 + 0.3 * rand(seed, Int.min, 91)
        let e = max(0.1, energy)
        p.pace *= pace * (0.5 + 0.5 * e)
        let a = amp * (0.55 + 0.45 * e)
        p.lookX *= a; p.lookY *= a; p.tilt *= a; p.sway *= a; p.lift *= a
        p.hop *= e; p.shake *= e; p.nod *= e; p.big *= e
        p.rest /= e
        return p
    }

    private static func target(_ p: Personality, _ seed: UInt64, _ beat: Int) -> GazePose {
        if rand(seed, beat, 1) < p.rest {
            // A calm beat: nearly centred, a small drift so it never looks frozen.
            return GazePose(offset: CGSize(width: (rand(seed, beat, 2) - 0.5) * 2, height: (rand(seed, beat, 3) - 0.5) * 1.4))
        }
        // Push targets toward the edges so most beats are a clear move, not a nudge.
        func wide(_ r: Double) -> Double { let s = r * 2 - 1; return s < 0 ? -pow(-s, 0.6) : pow(s, 0.6) }
        let x = wide(rand(seed, beat, 4)) * p.lookX
        let y = wide(rand(seed, beat, 5)) * p.lookY
        // The head leans the way it looks, most of the time.
        let lean = rand(seed, beat, 6) < 0.8 ? 1.0 : -1.0
        let tilt = lean * (x / p.lookX) * p.tilt * (0.6 + 0.4 * rand(seed, beat, 7))
        let sway = CGSize(width: (x / p.lookX) * p.sway * (0.5 + 0.5 * rand(seed, beat, 8)),
                          height: -rand(seed, beat, 9) * p.lift)
        let squash = 1 + (rand(seed, beat, 10) - 0.5) * 0.1
        return GazePose(offset: CGSize(width: x, height: y), openness: 1, tilt: tilt, sway: sway, squash: CGFloat(squash))
    }

    /// 0 to 1 with a small overshoot: rushes past the target, then settles back. Zero speed at both ends.
    static func snap(_ f: Double, overshoot o: Double = 0.12) -> Double {
        func s(_ x: Double) -> Double { x * x * (3 - 2 * x) }
        if f <= 0 { return 0 }
        if f >= 1 { return 1 }
        if f < 0.65 { return (1 + o) * s(f / 0.65) }
        return 1 + o - o * s((f - 0.65) / 0.35)
    }

    /// 0 at the edges of a window, 1 in the middle, smooth in and out.
    private static func bump(_ x: Double) -> Double { let s = sin(.pi * max(0, min(1, x))); return s * s }

    /// A hop over x in 0...1: up and stretched, then a squashed landing.
    private static func hop(_ pose: inout GazePose, _ x: Double, height: Double) {
        guard x > 0, x < 1 else { return }
        if x < 0.75 {
            let u = x / 0.75
            pose.sway.height -= height * sin(.pi * u)
            pose.squash += CGFloat(0.06 * sin(.pi * u) * (1 - u))
        } else {
            pose.squash -= CGFloat(0.1 * sin(.pi * (x - 0.75) / 0.25))
        }
    }

    /// The extras started in `beat`, at `phase` seconds after that beat began.
    private static func extras(_ pose: inout GazePose, _ p: Personality, _ seed: UInt64, _ beat: Int, _ phase: Double, _ slot: Double) {
        guard phase >= 0 else { return }
        if rand(seed, beat, 20) < p.hop {
            let start = rand(seed, beat, 21) * slot * 0.6, w = 0.6 / sqrt(p.pace)
            hop(&pose, (phase - start) / w, height: 2.4 + 1.4 * p.lift)
        }
        if rand(seed, beat, 30) < p.shake {
            let start = rand(seed, beat, 31) * slot * 0.5, w = 0.9 / sqrt(p.pace)
            let x = (phase - start) / w
            if x > 0, x < 1 {
                let wave = sin(2 * .pi * 2 * x) * bump(x)
                pose.tilt += 0.6 * p.tilt * wave
                pose.offset.width += 3 * wave
            }
        }
        if rand(seed, beat, 40) < p.nod {
            let start = rand(seed, beat, 41) * slot * 0.5, w = 0.8 / sqrt(p.pace)
            let x = (phase - start) / w
            if x > 0, x < 1 {
                let dip = sin(2 * .pi * 2 * x) * bump(x)
                pose.offset.height += 3 * dip
                pose.sway.height += 1.6 * dip
                pose.squash -= CGFloat(0.04 * dip)
            }
        }
        if rand(seed, beat, 60) < p.big {
            let start = rand(seed, beat, 61) * slot * 0.5
            let side = rand(seed, beat, 63) < 0.5 ? -1.0 : 1.0
            switch Int(rand(seed, beat, 62) * 5) {
            case 0: // spin-wiggle: a fast side-to-side wiggle
                let x = (phase - start) / 1.1
                if x > 0, x < 1 {
                    let wave = sin(2 * .pi * 2.5 * x) * bump(x)
                    pose.tilt += 0.85 * p.tilt * wave
                    pose.sway.width += 0.6 * p.sway * wave
                    pose.offset.width -= 2.5 * wave
                }
            case 1: // double hop
                let w = 0.45
                let x = (phase - start) / w
                hop(&pose, x, height: 3 + 1.4 * p.lift)
                hop(&pose, x - 1, height: 2.2 + p.lift)
            case 2: // a slow look all the way round
                let x = (phase - start) / 1.6
                if x > 0, x < 1 {
                    let env = bump(x)
                    pose.offset.width += side * 5 * sin(2 * .pi * x) * env
                    pose.offset.height -= 1.5 * env
                    pose.tilt += side * 0.5 * p.tilt * sin(2 * .pi * x) * env
                }
            case 3: // a big nod
                let x = (phase - start) / 0.7
                if x > 0, x < 1 {
                    let dip = bump(x)
                    pose.offset.height += 4 * dip
                    pose.sway.height += 2.4 * dip
                    pose.squash -= CGFloat(0.06 * dip)
                }
            default: // a curious head tilt, held a moment
                let x = (phase - start) / 1.7
                if x > 0, x < 1 {
                    let env = x < 0.25 ? snap(x / 0.25) : (x > 0.78 ? 1 - snap((x - 0.78) / 0.22, overshoot: 0) : 1)
                    pose.tilt += side * 0.9 * p.tilt * env
                    pose.offset.height -= 2 * env
                    pose.offset.width += side * 2 * env
                }
            }
        }
    }

    /// The pose of a bot of this kind, `t` seconds in, for this seed. `energy` 1 is normal, see `idle` and `busy`.
    public static func sample(for body: MeepleIcon.Body, at t: Double, seed: UInt64 = 1, energy: Double = 1) -> GazePose {
        let p = tuned(body, seed, energy)
        let slotLen = 1.0 / p.pace
        let beat = Int((t / slotLen).rounded(.down))
        let phase = t - Double(beat) * slotLen

        // Snap from the last beat's pose to this beat's, starting after a random pause.
        let delay = rand(seed, beat, 11) * 0.35 * slotLen
        let dur = min(slotLen * 0.65, 0.42 + 0.3 * rand(seed, beat, 12))
        var pose = target(p, seed, beat - 1).mixed(with: target(p, seed, beat), snap((phase - delay) / dur))
        pose.openness = 1

        // Extras started this beat or in the two before (so a long move is never cut off at a beat edge).
        for back in 0...2 { extras(&pose, p, seed, beat - back, phase + Double(back) * slotLen, slotLen) }

        // Always alive: breathing and a slow sway, on their own clocks per bot.
        let breath = 2.6 + rand(seed, Int.min, 92) * 1.2, swayP = 3.4 + rand(seed, Int.min, 93) * 1.6
        let ph1 = rand(seed, Int.min, 94) * 2 * .pi, ph2 = rand(seed, Int.min, 95) * 2 * .pi
        let e = max(0.1, energy)
        pose.squash += CGFloat(0.035 * sin(2 * .pi * t * e / breath + ph1))
        pose.tilt += 3.5 * sin(2 * .pi * t / swayP + ph2)
        pose.sway.width += 0.8 * sin(2 * .pi * t / swayP + ph2)

        // Working: a quick, steady bounce on top of everything.
        if energy > 1 {
            let k = min(1, (energy - 1) / 0.4)
            let b = abs(sin(.pi * t * 2.4 + ph1))
            pose.sway.height -= 2.0 * k * b
            pose.squash += CGFloat(0.03 * k * (b - 0.5))
        }

        // Blinks at random moments, sometimes twice in a row.
        if rand(seed, beat, 50) < 0.6 {
            let m = 0.15 + rand(seed, beat, 51) * max(0.1, slotLen - 0.35)
            var moments = [m]
            if rand(seed, beat, 52) < 0.2 { moments.append(m + 0.25) }
            for mm in moments where abs(phase - mm) < 0.08 { pose.openness = min(pose.openness, CGFloat(abs(phase - mm) / 0.08)) }
        }

        // Keep everything in bounds: the face stays inside the head, the head near its spot.
        func clamp(_ v: Double, _ m: Double) -> Double { max(-m, min(m, v)) }
        pose.offset = CGSize(width: clamp(pose.offset.width, MeepleGeometry.maxLook.width),
                             height: clamp(pose.offset.height, MeepleGeometry.maxLook.height))
        pose.tilt = clamp(pose.tilt, maxTilt)
        pose.sway = CGSize(width: clamp(pose.sway.width, maxSway.width), height: max(-maxSway.height, min(3, pose.sway.height)))
        pose.squash = max(squashRange.lowerBound, min(squashRange.upperBound, pose.squash))
        return pose
    }
}
