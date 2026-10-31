import Foundation

/// When a routine runs: daily at a time, weekly on some days at a time, or every N hours.
public struct RoutineSchedule: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case daily, weekly, interval }

    nonisolated public static let maxIntervalHours = 168

    public var kind: Kind
    public var hour: Int
    public var minute: Int
    /// Calendar weekdays, 1 = Sunday ... 7 = Saturday (weekly only).
    public var weekdays: [Int]
    /// Hours between runs (interval only), at least 1.
    public var intervalHours: Int

    public init(kind: Kind, hour: Int = 9, minute: Int = 0, weekdays: [Int] = [], intervalHours: Int = 1) {
        self.kind = kind
        self.hour = min(23, max(0, hour))
        self.minute = min(59, max(0, minute))
        self.weekdays = Array(Set(weekdays.filter { (1...7).contains($0) })).sorted()
        self.intervalHours = min(Self.maxIntervalHours, max(1, intervalHours))
    }

    public static func daily(hour: Int, minute: Int) -> Self { .init(kind: .daily, hour: hour, minute: minute) }
    public static func weekly(_ days: [Int], hour: Int, minute: Int) -> Self { .init(kind: .weekly, hour: hour, minute: minute, weekdays: days) }
    public static func every(hours: Int) -> Self { .init(kind: .interval, intervalHours: hours) }

    enum CodingKeys: String, CodingKey { case kind, hour, minute, weekdays, intervalHours }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(kind: (try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? .daily,
                  hour: (try? c.decodeIfPresent(Int.self, forKey: .hour)) ?? 9,
                  minute: (try? c.decodeIfPresent(Int.self, forKey: .minute)) ?? 0,
                  weekdays: (try? c.decodeIfPresent([Int].self, forKey: .weekdays)) ?? [],
                  intervalHours: (try? c.decodeIfPresent(Int.self, forKey: .intervalHours)) ?? 1)
    }

    /// Why this schedule can't be saved, or nil.
    public var problem: String? {
        if kind == .weekly && weekdays.isEmpty { return "Pick at least one day." }
        return nil
    }

    /// The first run strictly after `date`. Wall-clock times follow the calendar, so they stay at
    /// the same local time across daylight saving changes (a time skipped by the change runs at
    /// the next valid time that day). Intervals count real hours.
    public func nextRun(after date: Date, calendar: Calendar = .current) -> Date? {
        switch kind {
        case .interval:
            return date.addingTimeInterval(TimeInterval(intervalHours) * 3600)
        case .daily:
            return calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute, second: 0),
                                     matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
        case .weekly:
            return weekdays.compactMap { day in
                calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute, second: 0, weekday: day),
                                  matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
            }.min()
        }
    }

    /// "Every day at 9:00 AM", "Mon, Wed at 6:30 PM", "Every 3 hours".
    public func describe(calendar: Calendar = .current, locale: Locale = .current) -> String {
        switch kind {
        case .interval:
            return intervalHours == 1 ? "Every hour" : "Every \(intervalHours) hours"
        case .daily:
            return "Every day at \(timeText(calendar: calendar, locale: locale))"
        case .weekly:
            var cal = calendar
            cal.locale = locale
            let names = cal.shortWeekdaySymbols
            let days: String
            if weekdays == [2, 3, 4, 5, 6] { days = "Weekdays" }
            else if weekdays == [1, 7] { days = "Weekends" }
            else if weekdays.count == 7 { days = "Every day" }
            else { days = weekdays.map { names[$0 - 1] }.joined(separator: ", ") }
            return "\(days) at \(timeText(calendar: calendar, locale: locale))"
        }
    }

    private func timeText(calendar: Calendar, locale: Locale) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateStyle = .none
        f.timeStyle = .short
        let d = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: hour, minute: minute)) ?? Date()
        return f.string(from: d)
    }
}

/// A saved prompt a bot runs on a schedule. Stored in `routines.json`.
public struct Routine: Codable, Identifiable, Equatable, Sendable {
    nonisolated public static let maxPerBot = 10
    nonisolated public static let maxNameLength = 60
    nonisolated public static let maxPromptLength = 4000

    public var id: UUID
    public var botID: UUID
    public var name: String
    public var prompt: String
    public var schedule: RoutineSchedule
    public var enabled: Bool
    public var lastRunAt: Date?
    /// A short line: "Ran: …", "Skipped: paused", "Failed: …".
    public var lastResult: String?
    public var nextRunAt: Date?
    public var createdAt: Date

    public init(id: UUID = UUID(), botID: UUID, name: String, prompt: String, schedule: RoutineSchedule,
                enabled: Bool = true, lastRunAt: Date? = nil, lastResult: String? = nil, nextRunAt: Date? = nil,
                createdAt: Date = Date()) {
        self.id = id
        self.botID = botID
        self.name = name
        self.prompt = prompt
        self.schedule = schedule
        self.enabled = enabled
        self.lastRunAt = lastRunAt
        self.lastResult = lastResult
        self.nextRunAt = nextRunAt
        self.createdAt = createdAt.roundedToMilliseconds
    }

    enum CodingKeys: String, CodingKey {
        case id, botID, name, prompt, schedule, enabled, lastRunAt, lastResult, nextRunAt, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        botID = try c.decode(UUID.self, forKey: .botID)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Routine"
        prompt = try c.decodeIfPresent(String.self, forKey: .prompt) ?? ""
        schedule = (try? c.decodeIfPresent(RoutineSchedule.self, forKey: .schedule)) ?? .daily(hour: 9, minute: 0)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        lastRunAt = try? c.decodeIfPresent(Date.self, forKey: .lastRunAt)
        lastResult = try c.decodeIfPresent(String.self, forKey: .lastResult)
        nextRunAt = try? c.decodeIfPresent(Date.self, forKey: .nextRunAt)
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date(timeIntervalSince1970: 0)
    }

    public enum Due: Equatable, Sendable {
        case notDue
        /// Due now: run it.
        case due
        /// The run time passed long ago (Meeple was closed or the Mac slept): skip, don't replay.
        case missed
    }

    /// How late a run may start and still count (the runner ticks about every 30 seconds).
    nonisolated public static let lateGrace: TimeInterval = 5 * 60

    public func due(at now: Date) -> Due {
        guard enabled, let next = nextRunAt, now >= next else { return .notDue }
        return now.timeIntervalSince(next) > Self.lateGrace ? .missed : .due
    }

    /// The next run strictly after `now`. Intervals keep their rhythm (they skip whole missed steps).
    public func nextRun(after now: Date, calendar: Calendar = .current) -> Date? {
        if schedule.kind == .interval, let last = nextRunAt, last <= now {
            let step = TimeInterval(schedule.intervalHours) * 3600
            let steps = floor(now.timeIntervalSince(last) / step) + 1
            return last.addingTimeInterval(steps * step)
        }
        return schedule.nextRun(after: now, calendar: calendar)
    }
}

extension MeepleStorage {
    var routinesFile: URL { root.appendingPathComponent("routines.json") }

    private static var routineDecoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom(MeepleDateCoding.decode)
        return d
    }

    /// Unreadable entries are dropped, not the whole file.
    public func loadRoutines() -> [Routine] {
        guard let data = try? Data(contentsOf: routinesFile),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        return raw.compactMap { item in
            guard let object = item as? [String: Any], JSONSerialization.isValidJSONObject(object),
                  let d = try? JSONSerialization.data(withJSONObject: object) else { return nil }
            return try? Self.routineDecoder.decode(Routine.self, from: d)
        }
    }

    public func saveRoutines(_ routines: [Routine]) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .custom(MeepleDateCoding.encode)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try e.encode(routines).write(to: routinesFile, options: .atomic)
    }
}
