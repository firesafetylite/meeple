import SwiftUI
import MeepleCore

/// Body grid + eyes row with a big live preview.
public struct MeepleIconPicker: View {
    @Binding var icon: String
    let colorHex: String
    public init(icon: Binding<String>, colorHex: String) {
        _icon = icon
        self.colorHex = colorHex
    }
    private var current: MeepleIcon { MeepleIcon.migrate(icon) }
    private var color: Color { Color(hex: colorHex) }

    public var body: some View {
        HStack(alignment: .top, spacing: 16) {
            MeepleIconView(icon: current, color: color)
                .frame(width: 84, height: 84)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(color.opacity(0.14)))
                .animation(.spring(duration: 0.3), value: icon)
            VStack(alignment: .leading, spacing: 8) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(36), spacing: 6), count: 9), alignment: .leading, spacing: 6) {
                    ForEach(MeepleIcon.Body.allCases, id: \.self) { b in
                        tile(MeepleIcon(body: b, eyes: current.eyes), selected: b == current.body, label: b.label)
                    }
                }
                HStack(spacing: 6) {
                    ForEach(MeepleIcon.Eyes.allCases, id: \.self) { e in
                        tile(MeepleIcon(body: current.body, eyes: e), selected: e == current.eyes, label: e.label)
                    }
                }
            }
        }
    }

    private func tile(_ option: MeepleIcon, selected: Bool, label: String) -> some View {
        Button { icon = option.string } label: {
            MeepleIconView(icon: option, color: color)
                .frame(width: 26, height: 26)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 8).fill(selected ? color.opacity(0.22) : Color.primary.opacity(0.04)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? color : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Name, job, color, icon and teammates. Used by New Bot and by bot settings.
public struct BotGeneralForm: View {
    @Binding var name: String
    @Binding var job: String
    @Binding var colorHex: String
    @Binding var icon: String
    @Binding var teammates: Set<UUID>
    let otherBots: [Bot]

    public init(name: Binding<String>, job: Binding<String>, colorHex: Binding<String>, icon: Binding<String>,
                teammates: Binding<Set<UUID>>, otherBots: [Bot]) {
        _name = name; _job = job; _colorHex = colorHex; _icon = icon; _teammates = teammates
        self.otherBots = otherBots
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Form {
                TextField("Name", text: $name, prompt: Text("e.g. Planner"))
                TextField("Job", text: $job, prompt: Text("One or two sentences, e.g. Helps me plan my week."), axis: .vertical)
                    .lineLimit(2...4)
            }
            .formStyle(.columns)

            section("Color")
            HStack(spacing: 10) {
                ForEach(BotPalette.colors, id: \.self) { hex in
                    Button { withAnimation(.snappy) { colorHex = hex } } label: {
                        Circle().fill(Color(hex: hex)).frame(width: 22, height: 22)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.8), lineWidth: hex == colorHex ? 2 : 0).padding(-3))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Color \(hex)")
                }
            }
            section("Icon")
            MeepleIconPicker(icon: $icon, colorHex: colorHex)

            section("Allowed teammates")
            if otherBots.isEmpty {
                Text("No other bots yet.").font(.callout).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(otherBots) { other in
                        Toggle(isOn: Binding(
                            get: { teammates.contains(other.id) },
                            set: { on in if on { teammates.insert(other.id) } else { teammates.remove(other.id) } })) {
                            HStack(spacing: 6) { BotAvatar(bot: other, size: 18); Text(other.name) }
                        }
                    }
                }
                Text("This bot may hand tasks to these bots and get one reply. Default: none.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
    }
}
