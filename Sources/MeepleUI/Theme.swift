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
    // Both greys are the lightest that clear 4.5:1 on their own backgrounds at 11pt: 4.56:1 dark field,
    // 4.75:1 light sidebar. The old pair came in at 3.3–3.7:1 in light mode, under the floor for body text.
    public static let muted = dyn(rgb(0x94918a), rgb(0x6b6862))
    public static let bubble = dyn(rgb(0x2e2d2a), rgb(0xecebe6))
    /// The only accent: off white, warm dark gray in light mode.
    public static let accent = dyn(rgb(0xe9e6df), rgb(0x2d2c29))
    public static let onAccent = dyn(rgb(0x1c1b19), rgb(0xf5f3ee))
    /// Lavender: unread counts, live dot, switch on, selection rings only.
    public static let pastel = dyn(rgb(0xb9a6f5), rgb(0xbfaef7))
    public static let onPastel = dyn(rgb(0x241c3d), rgb(0x2a2147))
    public static let selection = dyn(NSColor(white: 1, alpha: 0.08), NSColor(white: 0, alpha: 0.07))
    // Light mode needs a deeper red than dark mode does: the old single #d9776f was 2.95:1 on the
    // light window. Now 4.82:1 dark on a bubble (its tightest), 5.16:1 light.
    public static let danger = dyn(rgb(0xdc7f77), rgb(0xb04a40))
    /// Face color on a pastel blob.
    public static let face = Color(red: 0x1c / 255, green: 0x1b / 255, blue: 0x19 / 255)
    /// Dark navy for the features on a bot's head (eyes and mouth).
    public static let faceInk = Color(red: 0x1d / 255, green: 0x1a / 255, blue: 0x33 / 255)
    /// Face color on a dark custom color.
    public static let lightFace = Color(red: 0xf3 / 255, green: 0xf1 / 255, blue: 0xec / 255)
}

/// Shared sizes so windows, sheets and chat rows line up.
///
/// Every value is on one grid — 2, 4, 6, 8, 12, 16, 20 — with 10 kept for compact rows (list items, small
/// chips, the footer of the quick launcher). Nothing here is a one-off: if a view needs a number that isn't
/// on this list, the layout is probably the thing that should change.
public enum MeepleMetrics {
    /// Window and pane title bars (chat header, Activity Log, Team Activity).
    public static let headerHeight: CGFloat = 52
    /// Inside every sheet (New Bot, Edit Bot, routines, groups, connectors).
    public static let sheetInsets = EdgeInsets(top: 16, leading: 22, bottom: 16, trailing: 22)
    public static let sheetWidth: CGFloat = 440
    /// The label column in a sheet row. Wide enough for "Message other bots"-length labels at 13pt, and
    /// shared so every value in a sheet starts on one edge.
    public static let formLabelWidth: CGFloat = 96
    public static let wideSheetWidth: CGFloat = 520
    /// How far a list's content sits from its pane edge. 16 for lists with 10pt rows inside (the numbers
    /// add up to the same 18pt header gutter the rest of the app uses), 12 for sheets that already have
    /// their own 22pt inset.
    public static let listGutter: CGFloat = 16
    public static let sheetListGutter: CGFloat = 12
    /// Text inside a chat bubble.
    public static let bubbleH: CGFloat = 12
    public static let bubbleV: CGFloat = 8
    public static let bubbleRadius: CGFloat = 16
    /// List rows in the sidebar and the quick launcher's picker.
    public static let rowRadius: CGFloat = 10
    /// Cards (approval, notice, composer, mention list).
    public static let cardRadius: CGFloat = 12
    /// Floating panels that are their own little window (the quick launcher).
    public static let panelRadius: CGFloat = 14
    /// Small controls and fields: search fields, text fields in sheets, list rows.
    public static let controlRadius: CGFloat = 8
    /// Buttons and hover labels. Deliberately tighter than a field.
    public static let buttonRadius: CGFloat = 6
}

/// Text sizes, so nothing in the app is a half point off its neighbour.
public enum MeepleFont {
    /// 11.5 — section labels, captions, muted metadata.
    public static let caption: CGFloat = 11.5
    /// 12 — secondary rows: tool lines, search snippets, schedules.
    public static let small: CGFloat = 12
    /// 12.5 — row titles and short body text in panels.
    public static let row: CGFloat = 12.5
    /// 13 — field text, card titles.
    public static let field: CGFloat = 13
    /// 14 — bot names, buttons, chat bubbles.
    public static let body: CGFloat = 14
    /// 15 — sheet titles, empty-state headlines.
    public static let title: CGFloat = 15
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
                .background(RoundedRectangle(cornerRadius: MeepleMetrics.buttonRadius).fill(primary ? MeepleTheme.accent : MeepleTheme.field))
                .overlay(RoundedRectangle(cornerRadius: MeepleMetrics.buttonRadius).strokeBorder(primary ? .clear : MeepleTheme.hairline))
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
                .background(RoundedRectangle(cornerRadius: MeepleMetrics.buttonRadius).fill(hover || configuration.isPressed ? MeepleTheme.selection : .clear))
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

/// A square icon button with a visible resting edge.
///
/// `MeepleQuietButtonStyle` draws no background until hover, which is right for a label with a word next to
/// it but wrong for a bare icon: with nothing around it the glyph reads as decoration rather than a
/// control. This keeps the quiet hover behaviour but gives it a border so it looks pressable at rest.
public struct MeepleIconButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { BodyView(configuration: configuration) }
    struct BodyView: View {
        let configuration: Configuration
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .frame(width: 26, height: 24)
                .foregroundStyle(enabled ? (hover ? MeepleTheme.text : MeepleTheme.muted) : MeepleTheme.muted.opacity(0.5))
                .background(
                    RoundedRectangle(cornerRadius: MeepleMetrics.buttonRadius)
                        .fill(hover || configuration.isPressed ? MeepleTheme.selection : MeepleTheme.field)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MeepleMetrics.buttonRadius)
                        .strokeBorder(MeepleTheme.hairline)
                )
                .contentShape(Rectangle())
                .onHover { hover = $0 }
        }
    }
}
