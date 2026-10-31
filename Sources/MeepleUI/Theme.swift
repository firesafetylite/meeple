import SwiftUI
import AppKit

/// Flat colors from the mockup. Each one flips between dark and light mode.
public enum MeepleTheme {
    static func dyn(_ dark: NSColor, _ light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
    static func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: a)
    }

    public static let window = dyn(rgb(0x1e1e1e), rgb(0xfbfaf8))
    public static let sidebar = dyn(rgb(0x262523), rgb(0xefede9))
    public static let field = dyn(rgb(0x2b2a28), rgb(0xf1efeb))
    public static let hairline = dyn(NSColor(white: 1, alpha: 0.09), NSColor(white: 0, alpha: 0.10))
    public static let text = dyn(rgb(0xece9e2), rgb(0x1f1e1c))
    public static let muted = dyn(rgb(0x8f8c85), rgb(0x85827b))
    public static let bubble = dyn(rgb(0x2e2d2a), rgb(0xecebe6))
    /// The only accent: off white, warm dark gray in light mode.
    public static let accent = dyn(rgb(0xe9e6df), rgb(0x2d2c29))
    public static let onAccent = dyn(rgb(0x1c1b19), rgb(0xf5f3ee))
    /// Lavender: unread counts, live dot, switch on, selection rings only.
    public static let pastel = dyn(rgb(0xb9a6f5), rgb(0xbfaef7))
    public static let onPastel = dyn(rgb(0x241c3d), rgb(0x2a2147))
    public static let selection = dyn(NSColor(white: 1, alpha: 0.08), NSColor(white: 0, alpha: 0.07))
    public static let danger = Color(red: 0xd9 / 255, green: 0x77 / 255, blue: 0x6f / 255)
    /// Face color on a pastel blob.
    public static let face = Color(red: 0x1c / 255, green: 0x1b / 255, blue: 0x19 / 255)
    /// Dark navy for the features on a bot's head (eyes and mouth).
    public static let faceInk = Color(red: 0x1d / 255, green: 0x1a / 255, blue: 0x33 / 255)
    /// Face color on a dark custom color.
    public static let lightFace = Color(red: 0xf3 / 255, green: 0xf1 / 255, blue: 0xec / 255)
}

/// Shared sizes so windows, sheets and chat rows line up. Spacing sticks to a 2/4/6/8/12/16 grid.
public enum MeepleMetrics {
    /// Window and pane title bars (chat header, Activity Log, Team Feed, Team Activity).
    public static let headerHeight: CGFloat = 52
    /// Inside every sheet (New Bot, Edit Bot, routines, groups, connectors).
    public static let sheetInsets = EdgeInsets(top: 16, leading: 22, bottom: 16, trailing: 22)
    /// Text inside a chat bubble.
    public static let bubbleH: CGFloat = 12
    public static let bubbleV: CGFloat = 8
    public static let bubbleRadius: CGFloat = 16
    /// Cards (approval, notice, composer, mention list).
    public static let cardRadius: CGFloat = 12
    /// Small controls and fields.
    public static let controlRadius: CGFloat = 8
}

/// A 1pt line in the hairline color.
public struct Hairline: View {
    var vertical = false
    public init(vertical: Bool = false) { self.vertical = vertical }
    public var body: some View {
        Rectangle().fill(MeepleTheme.hairline)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

/// Small push button: plain (field + hairline) or primary (accent fill).
public struct MeepleButtonStyle: ButtonStyle {
    var primary: Bool
    public init(primary: Bool = false) { self.primary = primary }
    public func makeBody(configuration: Configuration) -> some View {
        MeepleButtonBody(configuration: configuration, primary: primary)
    }
    struct MeepleButtonBody: View {
        let configuration: Configuration
        let primary: Bool
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .fontWeight(primary ? .medium : .regular)
                .padding(.horizontal, 12)
                .frame(height: 24)
                .foregroundStyle(primary ? MeepleTheme.onAccent : MeepleTheme.text)
                .background(RoundedRectangle(cornerRadius: 5).fill(primary ? MeepleTheme.accent : MeepleTheme.field))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(primary ? .clear : MeepleTheme.hairline))
                .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
                .contentShape(Rectangle())
        }
    }
}

/// Quiet icon+label button (sidebar footer, chat header).
public struct MeepleQuietButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { BodyView(configuration: configuration) }
    struct BodyView: View {
        let configuration: Configuration
        @State private var hover = false
        var body: some View {
            configuration.label
                .labelStyle(.titleAndIcon)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .foregroundStyle(hover ? MeepleTheme.text : MeepleTheme.muted)
                .background(RoundedRectangle(cornerRadius: 5).fill(hover || configuration.isPressed ? MeepleTheme.selection : .clear))
                .contentShape(Rectangle())
                .onHover { hover = $0 }
        }
    }
}

/// The mockup's 30x18 switch: lavender when on.
public struct MeepleSwitchStyle: ToggleStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration)
    }
    struct BodyView: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            HStack(spacing: 12) {
                configuration.label.frame(maxWidth: .infinity, alignment: .leading)
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule().fill(configuration.isOn ? MeepleTheme.pastel : MeepleTheme.selection)
                    Circle().fill(.white).frame(width: 14, height: 14).padding(2)
                }
                .frame(width: 30, height: 18)
                .opacity(enabled ? 1 : 0.6)
                .onTapGesture { if enabled { withAnimation(.easeOut(duration: 0.12)) { configuration.isOn.toggle() } } }
                .accessibilityAddTraits(.isButton)
                .accessibilityValue(configuration.isOn ? "On" : "Off")
            }
        }
    }
}
