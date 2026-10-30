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

    public init(colorHex: String, icon: String, size: CGFloat = 28) {
        self.colorHex = colorHex
        self.icon = MeepleIcon.migrate(icon)
        self.size = size
    }

    public init(bot: Bot, size: CGFloat = 28) {
        self.init(colorHex: bot.colorHex, icon: bot.icon, size: size)
    }

    public static func fill(for hex: String) -> (Color, Color) {
        let tint = BotPalette.tint(for: hex)
        return tint == BotPalette.offWhite ? (MeepleTheme.accent, MeepleTheme.onAccent) : (Color(hex: tint), MeepleTheme.face)
    }

    public var body: some View {
        let (fill, face) = Self.fill(for: colorHex)
        MeepleIconView(icon: icon, color: fill, faceColor: face)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
