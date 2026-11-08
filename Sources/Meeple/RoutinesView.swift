import SwiftUI
import MeepleCore
import MeepleUI

/// Bots ▸ Routines…: every scheduled prompt, its bot, when it runs next and how the last run went.
struct RoutinesView: View {
    @EnvironmentObject var model: AppModel
    @State private var editing: RoutineEditRequest?
    @State private var confirmDelete: Routine?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Routines").font(.system(size: MeepleFont.body, weight: .semibold)).foregroundStyle(MeepleTheme.text)
                    Text("Prompts a bot runs on a schedule. Risky tools still ask you first.")
                        .font(.system(size: MeepleFont.caption)).foregroundStyle(MeepleTheme.muted)
                }
                Spacer()
                Button("New Routine…") { editing = RoutineEditRequest(routine: nil) }
                    .buttonStyle(MeepleButtonStyle(primary: true))
                    .disabled(model.bots.isEmpty)
            }
            .padding(.horizontal, MeepleMetrics.listGutter).padding(.vertical, 14)
            Hairline()
            if model.routines.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 26)).foregroundStyle(MeepleTheme.muted)
                    Text(model.bots.isEmpty ? "Make a bot first." : "No routines yet.")
                        .foregroundStyle(MeepleTheme.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(model.routines) { r in
                            RoutineRow(routine: r, bot: model.bots.first { $0.id == r.botID },
                                       running: model.runningRoutineIDs.contains(r.id),
                                       onToggle: { model.setRoutineEnabled(r.id, !r.enabled) },
                                       onEdit: { editing = RoutineEditRequest(routine: r) },
                                       onDelete: { confirmDelete = r })
                        }
                    }
                    .padding(MeepleMetrics.listGutter)
                }
            }
        }
        .frame(minWidth: 520, minHeight: 360)
        .background(MeepleTheme.window)
        .sheet(item: $editing) { req in RoutineEditorSheet(existing: req.routine).environmentObject(model) }
        .confirmationDialog("Delete this routine?", isPresented: Binding(get: { confirmDelete != nil },
                                                                         set: { if !$0 { confirmDelete = nil } }),
                            presenting: confirmDelete) { r in
            Button("Delete “\(r.name)”", role: .destructive) { model.deleteRoutine(r.id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It won't run again. Past chats stay.")
        }
    }
}

struct RoutineEditRequest: Identifiable {
    let id = UUID()
    let routine: Routine?
}

private struct RoutineRow: View {
    let routine: Routine
    let bot: Bot?
    let running: Bool
    let onToggle: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if let bot { BotAvatar(bot: bot, size: 26, awake: nil) }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(routine.name).font(.system(size: MeepleFont.field, weight: .semibold)).foregroundStyle(MeepleTheme.text)
                    Text("· \(bot?.name ?? "Missing bot")").font(.system(size: MeepleFont.small)).foregroundStyle(MeepleTheme.muted)
                    if running {
                        Text("Running").font(.system(size: MeepleFont.caption, weight: .medium)).foregroundStyle(MeepleTheme.onPastel)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(MeepleTheme.pastel))
                    } else if !routine.enabled {
                        Text("Paused").font(.system(size: MeepleFont.caption, weight: .medium)).foregroundStyle(MeepleTheme.muted)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().stroke(MeepleTheme.hairline))
                    }
                }
                Text(routine.schedule.describe()).font(.system(size: MeepleFont.small)).foregroundStyle(MeepleTheme.text)
                Text(nextText).font(.system(size: MeepleFont.caption)).foregroundStyle(MeepleTheme.muted)
                if let last = routine.lastResult {
                    Text("Last: \(last)").font(.system(size: MeepleFont.caption)).foregroundStyle(MeepleTheme.muted)
                        .lineLimit(2).textSelection(.enabled)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                Button(routine.enabled ? "Pause" : "Resume", action: onToggle)
                Button("Edit…", action: onEdit)
                Button(action: onDelete) { Image(systemName: "trash") }.help("Delete routine")
            }
            .buttonStyle(MeepleQuietButtonStyle())
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: MeepleMetrics.controlRadius).fill(MeepleTheme.field))
    }

    private var nextText: String {
        guard routine.enabled else { return "Not scheduled while paused" }
        guard let next = routine.nextRunAt else { return "Next run: —" }
        return "Next run: " + next.formatted(.relative(presentation: .named)) + " (" +
            next.formatted(date: .abbreviated, time: .shortened) + ")"
    }
}

/// New / Edit routine sheet.
struct RoutineEditorSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let existing: Routine?

    @State private var botID: UUID?
    @State private var name = ""
    @State private var prompt = ""
    @State private var kind: RoutineSchedule.Kind = .daily
    @State private var time = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var weekdays: Set<Int> = [2, 3, 4, 5, 6]
    @State private var hours = 4
    @State private var enabled = true
    @State private var error: String?

    private var schedule: RoutineSchedule {
        let c = Calendar.current.dateComponents([.hour, .minute], from: time)
        switch kind {
        case .daily: return .daily(hour: c.hour ?? 9, minute: c.minute ?? 0)
        case .weekly: return .weekly(Array(weekdays), hour: c.hour ?? 9, minute: c.minute ?? 0)
        case .interval: return .every(hours: hours)
        }
    }

    private var canSave: Bool {
        botID != nil && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && schedule.problem == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(existing == nil ? "New Routine" : "Edit Routine")
                .font(.system(size: MeepleFont.title, weight: .semibold)).foregroundStyle(MeepleTheme.text)
            FormGroup {
                FormRow("Bot") {
                    Picker("", selection: $botID) {
                        ForEach(model.bots) { b in Text(b.name).tag(Optional(b.id)) }
                    }
                    .labelsHidden().fixedSize()
                }
                FormRow("Name") {
                    TextField("Morning check", text: $name).textFieldStyle(.plain).multilineTextAlignment(.trailing)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Prompt").font(.system(size: MeepleFont.caption, weight: .medium)).foregroundStyle(MeepleTheme.muted)
                TextEditor(text: $prompt)
                    .font(.system(size: MeepleFont.field)).scrollContentBackground(.hidden)
                    .padding(6).frame(height: 90)
                    .background(RoundedRectangle(cornerRadius: MeepleMetrics.controlRadius).fill(MeepleTheme.field))
            }
            FormGroup {
                FormRow("Repeat") {
                    Picker("", selection: $kind) {
                        Text("Daily").tag(RoutineSchedule.Kind.daily)
                        Text("Weekly").tag(RoutineSchedule.Kind.weekly)
                        Text("Every few hours").tag(RoutineSchedule.Kind.interval)
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(maxWidth: .infinity)
                }
                if kind == .weekly {
                    FormRow("Days") {
                        HStack(spacing: 4) {
                            ForEach(Self.dayOrder, id: \.self) { d in
                                let on = weekdays.contains(d)
                                Button(Self.dayLetter(d)) { if on { weekdays.remove(d) } else { weekdays.insert(d) } }
                                    .buttonStyle(.plain)
                                    .font(.system(size: MeepleFont.caption, weight: .medium))
                                    .frame(width: 32, height: 24)
                                    .foregroundStyle(on ? MeepleTheme.onPastel : MeepleTheme.text)
                                    .background(RoundedRectangle(cornerRadius: MeepleMetrics.buttonRadius).fill(on ? MeepleTheme.pastel : MeepleTheme.selection))
                            }
                        }
                    }
                }
                if kind == .interval {
                    FormRow("Every") {
                        Stepper(hours == 1 ? "1 hour" : "\(hours) hours", value: $hours, in: 1...168)
                    }
                } else {
                    FormRow("Time") {
                        DatePicker("", selection: $time, displayedComponents: .hourAndMinute).labelsHidden()
                    }
                }
                SwitchRow("On", caption: "Paused routines don't run.", isOn: $enabled)
            }
            Text("Runs while Meeple is open, even with the window closed. Missed runs are skipped, not replayed. Risky tools always ask, even with Always Allow on.")
                .font(.system(size: MeepleFont.caption)).foregroundStyle(MeepleTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let shown = error ?? schedule.problem {
                Text(shown).foregroundStyle(MeepleTheme.danger).font(.callout)
            }
            SheetFooter(primaryTitle: existing == nil ? "Create" : "Save", primaryDisabled: !canSave,
                        onCancel: { dismiss() }, onPrimary: save)
        }
        .padding(MeepleMetrics.sheetInsets)
        // Wide enough for the segmented picker at full width: "Daily | Weekly | Every few hours" plus the
        // row label ran past 440 and clipped at both edges.
        .frame(width: MeepleMetrics.wideSheetWidth)
        .background(MeepleTheme.window)
        .onAppear(perform: load)
    }

    /// Monday first.
    static let dayOrder = [2, 3, 4, 5, 6, 7, 1]
    /// Two letters: "Su" and "Sa" are distinguishable, single "S" twice is not.
    static func dayLetter(_ d: Int) -> String {
        let symbols = Calendar.current.shortWeekdaySymbols
        guard symbols.indices.contains(d - 1) else { return "?" }
        return String(symbols[d - 1].prefix(2))
    }

    private func load() {
        guard let r = existing else {
            botID = model.selectedBotID ?? model.bots.first?.id
            return
        }
        botID = r.botID; name = r.name; prompt = r.prompt; enabled = r.enabled
        kind = r.schedule.kind
        time = Calendar.current.date(bySettingHour: r.schedule.hour, minute: r.schedule.minute, second: 0, of: Date()) ?? time
        if r.schedule.kind == .weekly { weekdays = Set(r.schedule.weekdays) }
        hours = r.schedule.intervalHours
    }

    private func save() {
        guard let botID else { return }
        do {
            if let r = existing {
                try model.updateRoutine(id: r.id, botID: botID, name: name, prompt: prompt, schedule: schedule, enabled: enabled)
            } else {
                _ = try model.createRoutine(botID: botID, name: name, prompt: prompt, schedule: schedule, enabled: enabled)
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct RoutinesMenuItem: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Routines…") { openWindow(id: "routines") }
            .keyboardShortcut("r", modifiers: [.command, .shift])
    }
}
