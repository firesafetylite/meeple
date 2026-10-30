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

/// A bot's meeple on a soft tile of its color. Used in the sidebar, chat header and settings.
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

    public var body: some View {
        MeepleIconView(icon: icon, color: Color(hex: colorHex))
            .padding(size * 0.12)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .fill(Color(hex: colorHex).opacity(0.16))
            )
            .accessibilityHidden(true)
    }
}
