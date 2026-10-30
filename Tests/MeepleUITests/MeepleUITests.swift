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
            XCTAssertTrue(CGRect(x: -1, y: -1, width: 102, height: 102).contains(r), "\(b) \(r)")
        }
    }

    /// Writes preview PNGs to /tmp/meeple-renders (icon grid only; panes need a window).
    func testRenderIconGrid() throws {
        let dir = URL(fileURLWithPath: "/tmp/meeple-renders")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let colors = BotPalette.colors
        for (scheme, bg) in [("dark", Color(white: 0.13)), ("light", Color(white: 0.97))] {
            let grid = VStack(spacing: 10) {
                ForEach(Array(MeepleIcon.Eyes.allCases.enumerated()), id: \.offset) { ei, eyes in
                    HStack(spacing: 10) {
                        ForEach(Array(MeepleIcon.Body.allCases.enumerated()), id: \.offset) { bi, body in
                            MeepleIconView(icon: MeepleIcon(body: body, eyes: eyes),
                                           color: Color(hex: colors[(bi + ei) % colors.count]))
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
