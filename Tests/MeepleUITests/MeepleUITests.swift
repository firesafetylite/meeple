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

    func testEveryBodyHasAShapeInsideTheBox() {
        for b in MeepleIcon.Body.allCases {
            let r = MeepleGeometry.body(b).boundingRect
            XCTAssertFalse(r.isEmpty, "\(b)")
            XCTAssertTrue(CGRect(x: -1, y: -1, width: 50, height: 50).contains(r), "\(b) \(r)")
        }
    }

    /// Writes preview PNGs to /tmp/meeple-renders (icon grid only; panes need a window).
    func testRenderIconGrid() throws {
        let dir = URL(fileURLWithPath: "/tmp/meeple-renders")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let colors = BotPalette.colors
        for (scheme, bg) in [("dark", Color(white: 0.13)), ("light", Color(white: 0.97))] {
            let grid = VStack(spacing: 10) {
                ForEach(Array(colors.enumerated()), id: \.offset) { _, hex in
                    HStack(spacing: 10) {
                        ForEach(MeepleIcon.Body.allCases, id: \.self) { body in
                            MeepleIconView(icon: MeepleIcon(body: body), color: Color(hex: hex))
                                .frame(width: 64, height: 64)
                        }
                    }
                }
            }
            .padding(20).background(bg)
            let r = ImageRenderer(content: grid)
            r.scale = 2
            let cg = try XCTUnwrap(r.cgImage)
            let png = try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
            try png.write(to: dir.appendingPathComponent("icons-\(scheme).png"))
        }
        let hero = ImageRenderer(content: MeepleIconView(icon: .default, color: .white)
            .frame(width: 200, height: 200).padding(40).background(Color(white: 0.13)))
        hero.scale = 2
        let cg = try XCTUnwrap(hero.cgImage)
        try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
            .write(to: dir.appendingPathComponent("default-icon.png"))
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
