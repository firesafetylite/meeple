import Foundation

/// Routines: saved prompts each bot runs on a schedule, through its normal chat.
///
/// Safety: a routine run never auto-approves a tool (see `ChatViewModel.sendScheduled`); it counts
/// against the daily budget; it is skipped while Pause All, the bot's own pause or a loop pause is on,
/// while the Mac sleeps, when the budget is used up, or when the bot is already busy. Runs missed
/// while Meeple was closed are skipped, never replayed.
extension AppModel {
    nonisolated public static let routineTick: Duration = .seconds(30)

    public func routines(forBot id: UUID) -> [Routine] { routines.filter { $0.botID == id } }

    // MARK: Loading and the timer

    /// On launch: anything whose time passed while Meeple was closed moves to its next time.
    func loadRoutinesSkippingMissed(now: Date) {
        var list = storage.loadRoutines()
        var changed = false
        for i in list.indices {
            if let next = list[i].nextRunAt, next <= now, list[i].enabled {
                list[i].lastResult = "Skipped: Meeple wasn't running at \(Self.shortTime(next))."
                list[i].nextRunAt = list[i].nextRun(after: now)
                changed = true
            } else if list[i].nextRunAt == nil, list[i].enabled {
                list[i].nextRunAt = list[i].nextRun(after: now)
                changed = true
            }
        }
        routines = list
        if changed { saveRoutines() }
    }

    /// Starts the ~30 second check (the app calls this once; it keeps running with no window open).
    public func startRoutineTimer(every interval: Duration = AppModel.routineTick) {
        guard routineTimer == nil else { return }
        routineTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled else { return }
                self.tickRoutines(now: self.routineClock())
            }
        }
    }

    public func stopRoutineTimer() {
        routineTimer?.cancel()
        routineTimer = nil
    }

    /// Runs what is due now; moves runs that are far overdue (sleep, a stalled app) forward.
    public func tickRoutines(now: Date) {
        for routine in routines {
            switch routine.due(at: now) {
            case .notDue: continue
            case .missed:
                skip(routine.id, now: now, because: "Skipped: missed at \(Self.shortTime(routine.nextRunAt ?? now)) (the Mac was asleep or Meeple was busy).", log: "skipped")
            case .due:
                run(routine.id, now: now)
            }
        }
    }

    // MARK: One run

    private func run(_ id: UUID, now: Date) {
        guard let routine = routines.first(where: { $0.id == id }) else { return }
        guard let bot = bot(routine.botID) else {
            skip(id, now: now, because: "Skipped: the bot no longer exists.", log: "skipped"); return
        }
        if isPaused || bot.paused || loopPausedBotIDs.contains(bot.id) {
            skip(id, now: now, because: "Skipped: paused.", log: "skipped"); return
        }
        if isAsleep { skip(id, now: now, because: "Skipped: the Mac was asleep.", log: "skipped"); return }
        if usage.blockReason() != nil {
            skip(id, now: now, because: "Skipped: today's budget is used up.", log: "skipped"); return
        }
        guard let vm = chat(for: bot.id) else { return }
        if vm.isPaused { skip(id, now: now, because: "Skipped: paused.", log: "skipped"); return }
        if vm.isStreaming || runningRoutineIDs.contains(id) {
            skip(id, now: now, because: "Skipped: \(bot.name) was busy.", log: "skipped"); return
        }
        guard vm.sendScheduled(text: routine.prompt, routineName: routine.name),
              let messageID = vm.messages.last?.id else {
            skip(id, now: now, because: "Skipped: \(bot.name) was busy.", log: "skipped"); return
        }
        update(id) {
            $0.lastRunAt = now
            $0.lastResult = "Running…"
            $0.nextRunAt = $0.nextRun(after: now)
        }
        runningRoutineIDs.insert(id)
        Task { [weak self, weak vm] in
            await vm?.waitForReply()
            guard let self else { return }
            self.runningRoutineIDs.remove(id)
            guard let vm else { return }
            let start = vm.messages.firstIndex { $0.id == messageID }
            let after = start.map { Array(vm.messages[($0 + 1)...]) } ?? []
            let outcome = Self.routineOutcome(after: after, halt: vm.lastHalt, cleared: start == nil)
            self.update(id) { $0.lastResult = outcome.text }
            self.logRoutine(id, result: outcome.word, detail: outcome.text)
        }
    }

    private func skip(_ id: UUID, now: Date, because text: String, log word: String) {
        update(id) {
            $0.lastResult = text
            $0.nextRunAt = $0.nextRun(after: now)
        }
        logRoutine(id, result: word, detail: text)
    }

    private func logRoutine(_ id: UUID, result: String, detail: String) {
        guard let r = routines.first(where: { $0.id == id }) else { return }
        activityLog.record(ActivityEntry(kind: .routine, botID: r.botID, botName: bot(r.botID)?.name ?? "Deleted bot",
                                         summary: r.name, result: result, detail: detail))
    }

    /// The one-line result of a finished run, from the messages after the routine's prompt.
    public static func routineOutcome(after: [ChatMessage], halt: ApprovalStatus?, cleared: Bool = false) -> (word: String, text: String) {
        if cleared { return ("stopped", "Stopped: the chat was cleared.") }
        if let halt { return ("stopped", "Stopped: \(halt.label.lowercased()).") }
        let notApproved = after.filter { $0.kind == .approval && $0.approval?.status != .approved }.count
        let note = notApproved == 0 ? "" : " (\(notApproved) tool\(notApproved == 1 ? "" : "s") not approved)"
        if let error = after.last(where: { $0.isError }), after.last?.isError == true {
            return ("failed", "Failed: " + clip(error.content, 100))
        }
        if let reply = after.last(where: { $0.role == .assistant && $0.kind == .text && !$0.isError && !$0.content.isEmpty }) {
            return ("ran", "Ran: " + clip(reply.content, 100) + note)
        }
        return ("ran", "Ran with no reply" + note + ".")
    }

    private static func clip(_ s: String, _ n: Int) -> String {
        let one = s.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return one.count > n ? String(one.prefix(n - 1)) + "…" : one
    }

    static func shortTime(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f.string(from: d)
    }

    // MARK: Editing

    @discardableResult
    public func createRoutine(botID: UUID, name: String, prompt: String, schedule: RoutineSchedule,
                              enabled: Bool = true) throws -> Routine {
        let (n, p) = try validateRoutine(botID: botID, name: name, prompt: prompt, schedule: schedule)
        guard routines(forBot: botID).count < Routine.maxPerBot else {
            throw BotError.invalid("A bot can have up to \(Routine.maxPerBot) routines.")
        }
        let now = routineClock()
        var r = Routine(botID: botID, name: n, prompt: p, schedule: schedule, enabled: enabled, createdAt: now)
        r.nextRunAt = enabled ? schedule.nextRun(after: now) : nil
        routines.append(r)
        saveRoutines()
        return r
    }

    public func updateRoutine(id: UUID, botID: UUID, name: String, prompt: String, schedule: RoutineSchedule,
                              enabled: Bool) throws {
        guard let i = routines.firstIndex(where: { $0.id == id }) else { throw BotError.invalid("That routine no longer exists.") }
        let (n, p) = try validateRoutine(botID: botID, name: name, prompt: prompt, schedule: schedule)
        if botID != routines[i].botID, routines(forBot: botID).count >= Routine.maxPerBot {
            throw BotError.invalid("A bot can have up to \(Routine.maxPerBot) routines.")
        }
        let now = routineClock()
        let rescheduled = schedule != routines[i].schedule || enabled != routines[i].enabled
        routines[i].botID = botID
        routines[i].name = n
        routines[i].prompt = p
        routines[i].schedule = schedule
        routines[i].enabled = enabled
        if !enabled { routines[i].nextRunAt = nil }
        else if rescheduled || routines[i].nextRunAt == nil { routines[i].nextRunAt = schedule.nextRun(after: now) }
        saveRoutines()
    }

    public func setRoutineEnabled(_ id: UUID, _ enabled: Bool) {
        guard let r = routines.first(where: { $0.id == id }) else { return }
        try? updateRoutine(id: id, botID: r.botID, name: r.name, prompt: r.prompt, schedule: r.schedule, enabled: enabled)
    }

    public func deleteRoutine(_ id: UUID) {
        routines.removeAll { $0.id == id }
        saveRoutines()
    }

    func removeRoutines(forBot id: UUID) {
        guard routines.contains(where: { $0.botID == id }) else { return }
        routines.removeAll { $0.botID == id }
        saveRoutines()
    }

    private func validateRoutine(botID: UUID, name: String, prompt: String, schedule: RoutineSchedule) throws -> (String, String) {
        guard bot(botID) != nil else { throw BotError.notFound }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { throw BotError.invalid("Give the routine a name.") }
        guard n.count <= Routine.maxNameLength else { throw BotError.invalid("Keep the name under \(Routine.maxNameLength) characters.") }
        guard !p.isEmpty else { throw BotError.invalid("Write what the bot should do.") }
        guard p.count <= Routine.maxPromptLength else { throw BotError.invalid("Keep the prompt under \(Routine.maxPromptLength) characters.") }
        if let problem = schedule.problem { throw BotError.invalid(problem) }
        return (n, p)
    }

    private func update(_ id: UUID, _ change: (inout Routine) -> Void) {
        guard let i = routines.firstIndex(where: { $0.id == id }) else { return }
        change(&routines[i])
        saveRoutines()
    }

    func saveRoutines() {
        do { try storage.saveRoutines(routines) }
        catch { errorMessage = "Couldn't save routines: \(error.localizedDescription)" }
    }
}
