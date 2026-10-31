import XCTest
import SwiftUI
import AppKit
@testable import MeepleUI
@testable import MeepleCore

@MainActor
final class MeepleUITests: XCTestCase {
    func testEntriesOpenRightTab() {
        let id = UUID()
        XCTAssertEqual(BotSettingsEntry.chatHeaderMemory(id).request?.tab, .memory)
        XCTAssertEqual(BotSettingsEntry.botsMenuMemory(id).request?.tab, .memory)
        XCTAssertEqual(BotSettingsEntry.contextMenuSettings(id).request?.tab, .general)
        XCTAssertNil(BotSettingsEntry.botsMenuSettings(nil).request)
    }

    func testEveryHeadHasAShapeInsideTheBox() {
        XCTAssertGreaterThanOrEqual(MeepleIcon.Body.allCases.count, 8)
        for b in MeepleIcon.Body.allCases {
            let path = MeepleGeometry.body(b)
            XCTAssertFalse(path.isEmpty, "\(b)")
            let r = path.boundingRect
            XCTAssertFalse(r.isEmpty, "\(b)")
            XCTAssertTrue(CGRect(x: -1, y: -1, width: 50, height: 50).contains(r), "\(b) \(r)")
            XCTAssertFalse(MeepleGeometry.eyes(b, open: 1).isEmpty, "\(b)")
            XCTAssertFalse(MeepleGeometry.eyes(b, open: 0).isEmpty, "\(b) closed eyes still draw a line")
        }
        // The shapes really differ from each other.
        let outlines = Set(MeepleIcon.Body.allCases.map { MeepleGeometry.body($0).description })
        XCTAssertEqual(outlines.count, MeepleIcon.Body.allCases.count)
    }

    /// A coarse 32x32 silhouette of a head (filled solid), as it reads at small sizes.
    static func mask(_ path: Path, n: Int = 32) -> [Bool] {
        (0..<(n * n)).map { i in
            let x = (CGFloat(i % n) + 0.5) * 48 / CGFloat(n), y = (CGFloat(i / n) + 0.5) * 48 / CGFloat(n)
            return path.contains(CGPoint(x: x, y: y))
        }
    }

    static func iou(_ a: [Bool], _ b: [Bool]) -> Double {
        let both = zip(a, b).filter { $0 && $1 }.count, either = zip(a, b).filter { $0 || $1 }.count
        return either == 0 ? 0 : Double(both) / Double(either)
    }

    /// No two heads share a silhouette, and only Round reads as a circle.
    func testHeadSilhouettesAreDistinct() {
        let bodies = MeepleIcon.Body.allCases
        let masks = bodies.map { Self.mask(MeepleGeometry.body($0)) }
        var report: [String] = []
        for i in bodies.indices { for j in bodies.indices where j > i {
            let v = Self.iou(masks[i], masks[j])
            report.append("\(bodies[i])-\(bodies[j]) \(String(format: "%.2f", v))")
            XCTAssertLessThan(v, 0.85, "\(bodies[i]) and \(bodies[j]) look alike (IoU \(v))")
        } }
        // Roundness: how much the outline's distance from the middle of the head changes around it.
        // A circle barely changes; corners, points, ears, lobes and stems all change it a lot.
        for b in bodies {
            let path = MeepleGeometry.body(b), box = path.boundingRect
            let mid = CGPoint(x: box.midX, y: box.midY)
            let radii = (0..<72).map { k -> CGFloat in
                let a = Double(k) * .pi / 36
                var r: CGFloat = 0
                for step in 0..<300 {
                    let t = CGFloat(step) * 0.1
                    if path.contains(CGPoint(x: mid.x + t * CGFloat(cos(a)), y: mid.y + t * CGFloat(sin(a)))) { r = t }
                }
                return r
            }
            let spread = Double((radii.max()! - radii.min()!) / radii.max()!)
            report.append("\(b)~spread \(String(format: "%.2f", spread))")
            if b == .round { XCTAssertLessThan(spread, 0.15, "the plain round head should stay round") }
            else { XCTAssertGreaterThan(spread, 0.18, "\(b) reads as a circle (outline spread \(spread))") }
        }
        print("SILHOUETTE " + report.joined(separator: ", "))
    }

    /// The face stays on the head even at the far ends of looking around.
    func testFaceStaysOnTheHeadWhileLooking() {
        for b in MeepleIcon.Body.allCases {
            let head = MeepleGeometry.body(b)
            let room = MeepleGeometry.face(b).room
            for f in MeepleGeometry.faceParts(b) { for dx in [-1.0, 0, 1] { for dy in [-1.0, 0, 1] {
                let r = f.offsetBy(dx: dx * MeepleGeometry.maxLook.width * room, dy: dy * MeepleGeometry.maxLook.height * room)
                for pt in [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)] {
                    XCTAssertTrue(head.contains(pt), "\(b) face leaves the head at \(pt) (look \(dx),\(dy))")
                }
            } } }
        }
    }

    func testBlinkClosesTheLids() {
        for b in MeepleIcon.Body.allCases {
            XCTAssertLessThan(MeepleGeometry.eyes(b, open: 0).boundingRect.height, abs(MeepleGeometry.face(b).tilt) + 0.01, "\(b)")
            XCTAssertGreaterThan(MeepleGeometry.eyes(b, open: 1).boundingRect.height, 1.5, "\(b)")
        }
    }

    static func png(_ view: some View, scale: CGFloat = 2) throws -> Data {
        let r = ImageRenderer(content: view)
        r.scale = scale
        let cg = try XCTUnwrap(r.cgImage)
        return try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
    }

    /// Writes contact sheets of every head (36pt and 128pt, each palette color) and the mascot to /tmp/meeple-faces.
    func testRenderFaceSheets() throws {
        let dir = URL(fileURLWithPath: "/tmp/meeple-faces")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let bodies = MeepleIcon.Body.allCases
        let colors = BotPalette.colors
        for (scheme, bg, cs) in [("dark", Color(white: 0.13), ColorScheme.dark), ("light", Color(white: 0.97), ColorScheme.light)] {
            let small = VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(colors.enumerated()), id: \.offset) { i, hex in
                    HStack(spacing: 8) {
                        ForEach(Array(bodies.enumerated()), id: \.offset) { j, body in
                            BotAvatar(colorHex: hex, icon: MeepleIcon(body: body).string, size: 36)
                        }
                    }
                }
            }.padding(16).background(bg).environment(\.colorScheme, cs)
            try Self.png(small).write(to: dir.appendingPathComponent("sheet-36-\(scheme).png"))
        }
        let big = VStack(spacing: 14) {
            ForEach(0..<3, id: \.self) { row in
                HStack(spacing: 14) {
                    ForEach(0..<3, id: \.self) { col in
                        let i = row * 3 + col
                        VStack(spacing: 4) {
                            BotAvatar(colorHex: colors[(i % (colors.count - 1)) + 1], icon: MeepleIcon(body: bodies[i]).string, size: 128)
                            Text(bodies[i].label).font(.system(size: 12)).foregroundStyle(.white)
                        }
                    }
                }
            }
        }.padding(20).background(Color(white: 0.13))
        try Self.png(big, scale: 1).write(to: dir.appendingPathComponent("sheet-128.png"))
        // Mid-blink and looking around, to check the face moves inside the head.
        let poses: [(CGSize, CGFloat)] = [(.zero, 1), (.zero, 0.4), (.zero, 0), (CGSize(width: -7, height: -5), 1), (CGSize(width: 7, height: 5), 1)]
        let motion = VStack(spacing: 8) {
            ForEach(Array(bodies.enumerated()), id: \.offset) { _, body in
                HStack(spacing: 8) {
                    ForEach(Array(poses.enumerated()), id: \.offset) { _, pose in
                        MeepleIconView(icon: MeepleIcon(body: body), color: Color(hex: "#9CC8F0"), lookOffset: pose.0, eyeOpenness: pose.1)
                            .frame(width: 64, height: 64)
                    }
                }
            }
        }.padding(16).background(Color(white: 0.13))
        try Self.png(motion, scale: 1).write(to: dir.appendingPathComponent("motion.png"))
        try Self.png(MascotFace(size: 256).padding(40).background(Color(white: 0.13)), scale: 1)
            .write(to: dir.appendingPathComponent("mascot.png"))
    }

    /// A motion strip: a few heads over four seconds of working motion, plus the extreme poses, into
    /// /tmp/meeple-faces/motion-live.png. Each cell is the avatar's own frame (dashed) with room around it.
    func testRenderMotionStrip() throws {
        let dir = URL(fileURLWithPath: "/tmp/meeple-faces")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let bodies: [MeepleIcon.Body] = [.round, .cat, .mushroom, .drop, .ghost, .square]
        let times = (0..<12).map { 400 + Double($0) * 0.35 }
        let extremes = [
            GazePose(offset: CGSize(width: 7, height: 5), openness: 1, tilt: Gaze.maxTilt, sway: CGSize(width: Gaze.maxSway.width, height: -Gaze.maxSway.height), squash: Gaze.squashRange.upperBound),
            GazePose(offset: CGSize(width: -7, height: -5), openness: 1, tilt: -Gaze.maxTilt, sway: CGSize(width: -Gaze.maxSway.width, height: 3), squash: Gaze.squashRange.lowerBound),
        ]
        func cell(_ body: MeepleIcon.Body, _ pose: GazePose, _ size: CGFloat) -> some View {
            PosedAvatar(icon: MeepleIcon(body: body), fill: Color(hex: "#9CC8F0"), face: MeepleTheme.faceInk, size: size, pose: pose)
                .frame(width: size, height: size)
                .overlay(Rectangle().stroke(Color.white.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                .padding(size * 0.3)
        }
        let strip = VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(bodies.enumerated()), id: \.offset) { i, body in
                HStack(spacing: 0) {
                    ForEach(Array(times.enumerated()), id: \.offset) { _, t in
                        cell(body, BotAvatar.pose(for: body, at: t, seed: UInt64(i + 1), busy: 1), 56)
                    }
                    Rectangle().fill(Color.white.opacity(0.3)).frame(width: 1, height: 80)
                    ForEach(Array(extremes.enumerated()), id: \.offset) { _, g in cell(body, g, 56) }
                    ForEach(Array(times.prefix(4).enumerated()), id: \.offset) { _, t in
                        cell(body, BotAvatar.pose(for: body, at: t + 1, seed: UInt64(i + 1), busy: 1), 28)
                    }
                }
            }
        }.padding(12).background(Color(white: 0.13))
        try Self.png(strip, scale: 1).write(to: dir.appendingPathComponent("motion-live.png"))
    }

    /// The app icon: a flat 1024 master plus the two Icon Composer layers (head, face), into /tmp/meeple-faces/icon.
    /// `Resources/Icon/make-icon.sh` runs this and copies the results into the repo.
    func testRenderAppIcon() throws {
        let dir = URL(fileURLWithPath: "/tmp/meeple-faces/icon")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let bg = Color(red: 0x26 / 255, green: 0x25 / 255, blue: 0x23 / 255)
        let head = MascotFace.lavender, ink = MascotFace.ink
        let span: CGFloat = 700
        // macOS grid: an 824pt tile inside 1024 with ~185pt continuous corners.
        let master = ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous).fill(bg).frame(width: 824, height: 824)
            MeepleIconView(icon: MeepleIcon(body: .round), color: head, faceColor: ink).frame(width: span * 0.82, height: span * 0.82)
        }.frame(width: 1024, height: 1024)
        try Self.png(master, scale: 1).write(to: dir.appendingPathComponent("AppIcon-1024.png"))
        let headLayer = MeepleIconView(icon: MeepleIcon(body: .round), color: head, faceColor: .clear)
            .frame(width: span, height: span).frame(width: 1024, height: 1024)
        try Self.png(headLayer, scale: 1).write(to: dir.appendingPathComponent("head.png"))
        let faceLayer = MeepleIconView(icon: MeepleIcon(body: .round), color: .clear, faceColor: ink)
            .frame(width: span, height: span).frame(width: 1024, height: 1024)
        try Self.png(faceLayer, scale: 1).write(to: dir.appendingPathComponent("face.png"))
    }
}

@MainActor
final class MentionHighlightTests: XCTestCase {
    func testOnlyRealMentionsAreEmphasized() {
        let out = MarkdownText.inline("hey @Team Leader and @Teamster, mail a@team.com", mentions: ["Team Leader", "Team"], highlight: .red)
        var emphasized: [String] = []
        for run in out.runs where run.inlinePresentationIntent == .stronglyEmphasized {
            emphasized.append(String(out[run.range].characters))
        }
        XCTAssertEqual(emphasized, ["@Team Leader"])
    }

    func testBubbleInkIsReadable() {
        // Off white stays the neutral bubble; dark custom colors get white text.
        let dark = BotAvatar.bubble(for: "custom:#333333")
        XCTAssertEqual(dark.ink, Color.white)
        XCTAssertNotEqual(BotAvatar.bubble(for: "#F5A09A").ink, Color.white)
    }
}
