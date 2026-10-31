import SwiftUI
import AppKit
import MeepleCore

/// A rounded group of rows with hairlines between them (mockup `.grp`).
public struct FormGroup<Content: View>: View {
    let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public var body: some View {
        VStack(spacing: 0) {
            _VariadicView.Tree(DividedLayout()) { content }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(MeepleTheme.field))
    }
}

struct DividedLayout: _VariadicView_MultiViewRoot {
    func body(children: _VariadicView.Children) -> some View {
        let last = children.last?.id
        ForEach(children) { child in
            child
            if child.id != last { Hairline() }
        }
    }
}

/// One row: label on the left (84pt), value on the right.
/// Pickers pass `leading: true` so they start right after the label, and `firstLineHeight`
/// (their first row's height) so the label sits beside that first row instead of floating mid-grid.
public struct FormRow<Value: View>: View {
    let label: String
    let leading: Bool
    let firstLineHeight: CGFloat?
    let value: Value
    public init(_ label: String, leading: Bool = false, firstLineHeight: CGFloat? = nil, @ViewBuilder value: () -> Value) {
        self.label = label
        self.leading = leading
        self.firstLineHeight = firstLineHeight
        self.value = value()
    }
    public var body: some View {
        HStack(alignment: firstLineHeight == nil ? .center : .top, spacing: 12) {
            Text(label).foregroundStyle(MeepleTheme.text)
                .frame(width: 84, height: firstLineHeight, alignment: .leading)
            value.frame(maxWidth: .infinity, alignment: leading ? .leading : .trailing)
        }
        .padding(.horizontal, 12).padding(.vertical, firstLineHeight == nil ? 6 : 8)
        .frame(minHeight: 36)
    }
}

/// A row that opens something: label, muted value, chevron.
public struct LinkRow: View {
    let label: String
    let value: String
    let action: () -> Void
    public init(_ label: String, value: String, action: @escaping () -> Void) {
        self.label = label; self.value = value; self.action = action
    }
    public var body: some View {
        Button(action: action) {
            FormRow(label) {
                HStack(spacing: 6) {
                    Text(value).foregroundStyle(MeepleTheme.muted).lineLimit(1)
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(MeepleTheme.muted)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A switch row with a title and a small caption.
public struct SwitchRow: View {
    let title: String
    let caption: String
    @Binding var isOn: Bool
    public init(_ title: String, caption: String, isOn: Binding<Bool>) {
        self.title = title; self.caption = caption; _isOn = isOn
    }
    public var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).foregroundStyle(MeepleTheme.text)
                Text(caption).font(.system(size: 11.5)).foregroundStyle(MeepleTheme.muted)
            }
        }
        .toggleStyle(MeepleSwitchStyle())
        .padding(.horizontal, 12).padding(.vertical, 6)
        .frame(minHeight: 36)
    }
}

/// Shared cell size and spacing for the Icon and Color pickers, so both rows sit on one column grid.
public enum PickerGrid {
    public static let cell: CGFloat = 30
    public static let gap: CGFloat = 6
    public static let columns = 7
    /// Width of a full row: 7 * 30 + 6 * 6 = 246pt.
    public static var width: CGFloat { CGFloat(columns) * cell + CGFloat(columns - 1) * gap }
}

/// Lays out views in fixed cells, `PickerGrid.columns` per row, left-aligned (nothing stretches).
struct FixedCellGrid<Item: Hashable, Cell: View>: View {
    let items: [Item]
    let cell: (Item) -> Cell
    init(items: [Item], @ViewBuilder cell: @escaping (Item) -> Cell) {
        self.items = items
        self.cell = cell
    }
    var body: some View {
        let rows = stride(from: 0, to: items.count, by: PickerGrid.columns).map { Array(items[$0..<min($0 + PickerGrid.columns, items.count)]) }
        VStack(alignment: .leading, spacing: PickerGrid.gap) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: PickerGrid.gap) {
                    ForEach(row, id: \.self) { item in cell(item).frame(width: PickerGrid.cell, height: PickerGrid.cell) }
                }
            }
        }
        .fixedSize()
    }
}

/// The nine head shapes on the shared picker grid; the chosen one gets a lavender ring.
public struct MeepleIconPicker: View {
    @Binding var icon: String
    let colorHex: String
    public init(icon: Binding<String>, colorHex: String) {
        _icon = icon
        self.colorHex = colorHex
    }
    private var current: MeepleIcon { MeepleIcon.migrate(icon) }
    public static var tile: CGFloat { PickerGrid.cell }

    public var body: some View {
        FixedCellGrid(items: MeepleIcon.Body.allCases) { b in
            let selected = b == current.body
            Button { icon = MeepleIcon(body: b, eyes: current.eyes).string } label: {
                BotAvatar(colorHex: colorHex, icon: MeepleIcon(body: b).string, size: 24)
                    .frame(width: PickerGrid.cell, height: PickerGrid.cell)
                    .background(RoundedRectangle(cornerRadius: 7).fill(selected ? MeepleTheme.selection : .clear))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? MeepleTheme.pastel : .clear, lineWidth: 1.5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(b.label)
            .accessibilityLabel(b.label)
        }
    }
}

/// Preset swatches plus a rainbow swatch that opens the macOS color picker for any color.
public struct TintPicker: View {
    @Binding var colorHex: String
    public init(colorHex: Binding<String>) { _colorHex = colorHex }
    public static var swatch: CGFloat { PickerGrid.cell }

    @StateObject private var panel = ColorPanelBridge()
    private var customSelected: Bool { BotPalette.isCustom(colorHex) }

    public var body: some View {
        let current = BotPalette.tint(for: colorHex)
        // Index -1 is the custom swatch at the end.
        FixedCellGrid(items: Array(BotPalette.colors.indices) + [-1]) { i in
            if i < 0 { customSwatch } else {
                let hex = BotPalette.colors[i]
                Button { colorHex = hex } label: {
                    swatch(fill: AnyShapeStyle(Color(hex: hex)), selected: !customSelected && hex == current)
                }
                .buttonStyle(.plain)
                .help(BotPalette.names[i])
                .accessibilityLabel(BotPalette.names[i])
            }
        }
        .onDisappear { panel.close() }
    }

    private func swatch(fill: AnyShapeStyle, selected: Bool) -> some View {
        Circle().fill(fill)
            .overlay(Circle().strokeBorder(MeepleTheme.hairline))
            .frame(width: 20, height: 20)
            .frame(width: PickerGrid.cell, height: PickerGrid.cell)
            .overlay(Circle().strokeBorder(selected ? MeepleTheme.pastel : .clear, lineWidth: 1.5).padding(1))
            .contentShape(Circle())
    }

    /// A rainbow swatch (or the chosen color); clicking opens the system color panel.
    private var customSwatch: some View {
        let picked = BotPalette.customHex(colorHex)
        return Button {
            panel.open(current: Color(hex: BotPalette.tint(for: colorHex))) { color in
                if let hex = color.hexString, let saved = BotPalette.custom(hex) { colorHex = saved }
            }
        } label: {
            swatch(fill: picked.map { AnyShapeStyle(Color(hex: $0)) }
                   ?? AnyShapeStyle(AngularGradient(colors: [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .pink, .red], center: .center)),
                   selected: customSelected)
        }
        .buttonStyle(.plain)
        .help("Custom color…")
        .accessibilityLabel("Custom color")
    }
}

/// Opens the shared macOS color panel and reports each color the user picks while it is open.
@MainActor
final class ColorPanelBridge: NSObject, ObservableObject {
    private var onChange: ((Color) -> Void)?

    func open(current: Color, onChange: @escaping (Color) -> Void) {
        self.onChange = onChange
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.isContinuous = true
        panel.setTarget(nil)
        panel.setAction(nil)
        panel.color = NSColor(current)
        panel.setTarget(self)
        panel.setAction(#selector(changed(_:)))
        panel.level = .floating
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        guard onChange != nil else { return }
        onChange = nil
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.setAction(nil)
        panel.orderOut(nil)
    }

    @objc private func changed(_ sender: NSColorPanel) {
        onChange?(Color(nsColor: sender.color))
    }
}

extension Color {
    /// "#RRGGBB" in sRGB, or nil if the color can't be converted.
    var hexString: String? {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        func b(_ x: CGFloat) -> Int { max(0, min(255, Int((x * 255).rounded()))) }
        return String(format: "#%02X%02X%02X", b(c.redComponent), b(c.greenComponent), b(c.blueComponent))
    }
}

/// Blob preview + title, then Name/Role and Icon/Color groups, then a third group with
/// `extraRows` and the two switches. Used by New Bot and Edit Bot.
public struct BotGeneralForm<Extra: View>: View {
    let title: String
    @Binding var name: String
    @Binding var job: String
    @Binding var colorHex: String
    @Binding var icon: String
    @Binding var messaging: Bool
    @Binding var teammates: Set<UUID>
    let otherBots: [Bot]
    let extraRows: Extra

    public init(title: String, name: Binding<String>, job: Binding<String>, colorHex: Binding<String>, icon: Binding<String>,
                messaging: Binding<Bool>, teammates: Binding<Set<UUID>>, otherBots: [Bot],
                @ViewBuilder extraRows: () -> Extra) {
        self.title = title
        _name = name; _job = job; _colorHex = colorHex; _icon = icon; _messaging = messaging; _teammates = teammates
        self.otherBots = otherBots
        self.extraRows = extraRows()
    }

    public var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 6) {
                BotAvatar(colorHex: colorHex, icon: icon, size: 52)
                Text(title).font(.system(size: 15, weight: .semibold))
            }
            FormGroup {
                FormRow("Name") {
                    TextField("", text: $name, prompt: Text("e.g. Planner"))
                        .textFieldStyle(.plain).multilineTextAlignment(.trailing)
                }
                FormRow("Role") {
                    TextField("", text: $job, prompt: Text("What it does"), axis: .vertical)
                        .textFieldStyle(.plain).multilineTextAlignment(.trailing).lineLimit(1...3)
                }
            }
            FormGroup {
                FormRow("Icon", leading: true, firstLineHeight: MeepleIconPicker.tile) {
                    MeepleIconPicker(icon: $icon, colorHex: colorHex)
                }
                FormRow("Color", leading: true, firstLineHeight: TintPicker.swatch) { TintPicker(colorHex: $colorHex) }
            }
            FormGroup {
                extraRows
                SwitchRow("Message other bots", caption: "Lets this bot talk to your other bots.", isOn: $messaging)
                if messaging {
                    teammateRows
                }
                SwitchRow("Ask before running scripts", caption: "You approve each one first. Always on.", isOn: .constant(true))
                    .disabled(true)
                    .help("Meeple always asks before a bot runs a script or risky tool.")
            }
        }
        .foregroundStyle(MeepleTheme.text)
    }

    @ViewBuilder private var teammateRows: some View {
        if otherBots.isEmpty {
            Text("No other bots yet.").font(.system(size: 11.5)).foregroundStyle(MeepleTheme.muted)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 8)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("It may hand tasks to these bots and get one reply.")
                    .font(.system(size: 11.5)).foregroundStyle(MeepleTheme.muted)
                ForEach(otherBots) { other in
                    Toggle(isOn: Binding(
                        get: { teammates.contains(other.id) },
                        set: { on in if on { teammates.insert(other.id) } else { teammates.remove(other.id) } })) {
                        HStack(spacing: 6) { BotAvatar(bot: other, size: 18); Text(other.name) }
                    }
                    .toggleStyle(.checkbox)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
    }
}

/// Sheet footer: optional red Delete Bot… on the left, Cancel and the primary button on the right.
public struct SheetFooter: View {
    let primaryTitle: String
    let primaryDisabled: Bool
    let onDelete: (() -> Void)?
    let onCancel: () -> Void
    let onPrimary: () -> Void
    public init(primaryTitle: String = "Done", primaryDisabled: Bool = false, onDelete: (() -> Void)? = nil,
                onCancel: @escaping () -> Void, onPrimary: @escaping () -> Void) {
        self.primaryTitle = primaryTitle; self.primaryDisabled = primaryDisabled
        self.onDelete = onDelete; self.onCancel = onCancel; self.onPrimary = onPrimary
    }
    public var body: some View {
        HStack(spacing: 6) {
            if let onDelete {
                Button("Delete Bot…", action: onDelete)
                    .buttonStyle(.plain).foregroundStyle(MeepleTheme.danger)
            }
            Spacer()
            Button("Cancel", action: onCancel)
                .buttonStyle(MeepleButtonStyle())
                .keyboardShortcut(.cancelAction)
            Button(primaryTitle, action: onPrimary)
                .buttonStyle(MeepleButtonStyle(primary: true))
                .keyboardShortcut(.defaultAction)
                .disabled(primaryDisabled)
        }
        .padding(.top, 4)
    }
}
