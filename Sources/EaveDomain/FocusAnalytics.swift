import Foundation

// Weekly focus analytics over recorded focus history (ADR 0011, built on ADR 0007).
//
// Every function is pure: entries, the calendar (time zone and first weekday) and "now" are injected. An interval
// belongs to the civil day in which it ended, so a null `startedAt` never changes the result. Only intervals that
// recorded active time count as sessions.

/// Focus for one civil day of a report week.
public struct FocusDayTotal: Equatable, Identifiable, Sendable {
    public var id: Date { day.start }
    /// The civil day, 23 or 25 hours long across a DST change.
    public let day: DateInterval
    public let focusedSeconds: TimeInterval
    public let sessions: Int
    public let isToday: Bool
    /// The day starts after "now".
    public let isFuture: Bool
    /// Whether the day reached the goal, when one was set.
    public let metGoal: Bool?

    public var focusedMinutes: Int { Int(focusedSeconds / 60) }
}

/// Canvas-linked focus for one course. Courses key on the Canvas course ID when known, otherwise the code (ADR 0010).
/// A Canvas item with neither has a nil code and ID and is shown as "Canvas".
public struct FocusCourseTotal: Equatable, Identifiable, Sendable {
    public var id: String { key }
    public let key: String
    /// The most recently recorded course code for this key.
    public let courseCode: String?
    public let courseID: String?
    public let focusedSeconds: TimeInterval
    public let sessions: Int
}

/// What a focus session was linked to.
public enum FocusItemReference: Hashable, Sendable {
    case googleTask(FocusHistoryTask)
    case canvas(connection: UUID, uid: String)
}

/// Focus for one linked item: a Google task or a Canvas item.
public struct FocusItemTotal: Equatable, Identifiable, Sendable {
    public var id: FocusItemReference { reference }
    public let reference: FocusItemReference
    /// The most recent non-empty title captured at session start. History keeps it after the item changes (ADR 0007).
    public let title: String?
    /// The Canvas course of the most recent session, for a Canvas item.
    public let courseCode: String?
    public let courseID: String?
    public let focusedSeconds: TimeInterval
    public let sessions: Int
}

/// The longest single focus session of a week.
public struct FocusSessionSummary: Equatable, Sendable {
    public let intervalID: UUID
    public let activeSeconds: TimeInterval
    public let endedAt: Date
    public let title: String?
}

/// Focus in the previous week, for the delta line.
public struct FocusWeekComparison: Equatable, Sendable {
    /// Focus in the previous week: up to the same point in the week when the report week is in progress,
    /// otherwise the whole week.
    public let previousSeconds: TimeInterval
    public let deltaSeconds: TimeInterval
    /// The report week is in progress, so the comparison stops at the same offset into the previous week.
    public let toDate: Bool

    public init(previousSeconds: TimeInterval, deltaSeconds: TimeInterval, toDate: Bool) {
        self.previousSeconds = previousSeconds
        self.deltaSeconds = deltaSeconds
        self.toDate = toDate
    }
}

/// Consecutive days with focus at or above a threshold.
public struct FocusStreak: Equatable, Sendable {
    public let days: Int
    /// Today already reached the threshold. When it hasn't, the streak counts through yesterday, because today is
    /// still in progress.
    public let includesToday: Bool
    /// The streak reached the start of the history that was supplied, so it may be longer.
    public let reachedWindowStart: Bool
    public let thresholdSeconds: TimeInterval

    public init(days: Int, includesToday: Bool, reachedWindowStart: Bool, thresholdSeconds: TimeInterval) {
        self.days = days
        self.includesToday = includesToday
        self.reachedWindowStart = reachedWindowStart
        self.thresholdSeconds = thresholdSeconds
    }
}

/// Progress toward a daily focus goal.
public struct FocusGoalProgress: Equatable, Sendable {
    public let goalSeconds: TimeInterval
    public let focusedSeconds: TimeInterval

    /// Nil without a positive goal.
    public init?(focusedSeconds: TimeInterval, goalMinutes: Int?) {
        guard let goalMinutes, goalMinutes > 0 else { return nil }
        goalSeconds = TimeInterval(goalMinutes * 60)
        self.focusedSeconds = max(0, focusedSeconds)
    }

    public var goalMinutes: Int { Int(goalSeconds / 60) }
    public var fraction: Double { min(1, focusedSeconds / goalSeconds) }
    public var met: Bool { focusedSeconds >= goalSeconds }
    public var remainingSeconds: TimeInterval { max(0, goalSeconds - focusedSeconds) }
}

/// Focus analytics for one week.
public struct FocusWeekReport: Equatable, Sendable {
    public let week: DateInterval
    /// One total per civil day of the week, in order.
    public let days: [FocusDayTotal]
    public let focusedSeconds: TimeInterval
    /// Breaks are reported separately and never count as focus.
    public let breakSeconds: TimeInterval
    public let breaks: Int
    public let sessions: Int
    /// Sessions by how they ended. Every reason is present, possibly with zero.
    public let sessionsByReason: [FocusHistoryReason: Int]
    public let longestSession: FocusSessionSummary?
    /// Ranked by focus, most first.
    public let courses: [FocusCourseTotal]
    /// Ranked by focus, most first.
    public let items: [FocusItemTotal]
    /// Focus linked to no Google task or Canvas item.
    public let unlinkedSeconds: TimeInterval
    /// Focus sessions whose end was committed after the fact (ADR 0007). They are included in every total.
    public let recoveredSessions: Int
    public let comparison: FocusWeekComparison
    public let goal: Int?

    /// Sessions that ran to their planned end, out of all sessions. Nil without sessions.
    public var completionRate: Double? {
        sessions > 0 ? Double(sessionsByReason[.elapsed] ?? 0) / Double(sessions) : nil
    }

    public var daysMeetingGoal: Int { days.count { $0.metGoal == true } }
    public var isEmpty: Bool { sessions == 0 && breaks == 0 }
}

public enum FocusAnalytics {
    /// The streak threshold without a goal: any focus of at least a minute.
    public static let defaultStreakThreshold: TimeInterval = 60
    /// The longest daily goal the Focus page offers.
    public static let goalRange = 5...720

    /// The week containing `now`, shifted by `offset` weeks, per the calendar's first weekday.
    public static func week(offset: Int = 0, from now: Date, calendar: Calendar) -> DateInterval? {
        guard let current = calendar.dateInterval(of: .weekOfYear, for: now) else { return nil }
        guard offset != 0 else { return current }
        guard let shifted = calendar.date(byAdding: .weekOfYear, value: offset, to: current.start) else { return nil }
        return calendar.dateInterval(of: .weekOfYear, for: shifted)
    }

    /// The span to read for a report of `week`: the previous week through the end of `week`.
    public static func readRange(for week: DateInterval, calendar: Calendar) -> DateInterval? {
        guard let previous = previousWeek(of: week, calendar: calendar) else { return nil }
        return DateInterval(start: previous.start, end: week.end)
    }

    /// The span to read for a streak ending today, `days` civil days long.
    public static func streakRange(days: Int = 366, now: Date, calendar: Calendar) -> DateInterval? {
        guard let today = calendar.dateInterval(of: .day, for: now),
              let first = calendar.date(byAdding: .day, value: -(days - 1), to: today.start) else { return nil }
        return DateInterval(start: calendar.startOfDay(for: first), end: today.end)
    }

    /// Build the report for `week` from history covering at least ``readRange(for:calendar:)``.
    public static func report(_ entries: [FocusHistoryEntry], week: DateInterval, calendar: Calendar, now: Date,
                              goalMinutes: Int? = nil) -> FocusWeekReport {
        let goal = goalMinutes.flatMap { $0 > 0 ? $0 : nil }
        let inWeek = entries.filter { week.start <= $0.endedAt && $0.endedAt < week.end && $0.activeSeconds > 0 }
        let focus = inWeek.filter { $0.kind == .focus }.sorted { $0.endedAt < $1.endedAt }
        let breaks = inWeek.filter { $0.kind != .focus }
        let today = calendar.dateInterval(of: .day, for: now)

        var days: [FocusDayTotal] = []
        var cursor = week.start
        while cursor < week.end, let day = calendar.dateInterval(of: .day, for: cursor) {
            let sessions = focus.filter { day.start <= $0.endedAt && $0.endedAt < day.end }
            let seconds = sessions.reduce(0) { $0 + $1.activeSeconds }
            days.append(FocusDayTotal(day: day, focusedSeconds: seconds, sessions: sessions.count,
                                      isToday: day == today, isFuture: day.start > now,
                                      metGoal: goal.map { seconds >= TimeInterval($0 * 60) }))
            cursor = day.end
        }

        var reasons = Dictionary(uniqueKeysWithValues: FocusHistoryReason.allCases.map { ($0, 0) })
        for entry in focus { reasons[entry.reason, default: 0] += 1 }

        let longest = focus.max { lhs, rhs in
            lhs.activeSeconds != rhs.activeSeconds ? lhs.activeSeconds < rhs.activeSeconds : lhs.endedAt > rhs.endedAt
        }

        return FocusWeekReport(
            week: week, days: days,
            focusedSeconds: focus.reduce(0) { $0 + $1.activeSeconds },
            breakSeconds: breaks.reduce(0) { $0 + $1.activeSeconds }, breaks: breaks.count,
            sessions: focus.count, sessionsByReason: reasons,
            longestSession: longest.map {
                FocusSessionSummary(intervalID: $0.intervalID, activeSeconds: $0.activeSeconds, endedAt: $0.endedAt,
                                    title: nonEmpty($0.title))
            },
            courses: courseTotals(focus), items: itemTotals(focus),
            unlinkedSeconds: focus.filter { $0.task == nil && $0.canvas == nil }.reduce(0) { $0 + $1.activeSeconds },
            recoveredSessions: focus.count { $0.recovered },
            comparison: comparison(entries, week: week, calendar: calendar, now: now),
            goal: goal
        )
    }

    /// Consecutive days, ending today or yesterday, with focus of at least `thresholdSeconds`.
    /// Supply history covering ``streakRange(days:now:calendar:)``.
    public static func streak(_ entries: [FocusHistoryEntry], calendar: Calendar, now: Date,
                              thresholdSeconds: TimeInterval = defaultStreakThreshold,
                              window: DateInterval? = nil) -> FocusStreak {
        let threshold = max(1, thresholdSeconds)
        var byDay: [Date: TimeInterval] = [:]
        for entry in entries where entry.kind == .focus && entry.activeSeconds > 0 && entry.endedAt <= now {
            byDay[calendar.startOfDay(for: entry.endedAt), default: 0] += entry.activeSeconds
        }
        let windowStart = window.map { calendar.startOfDay(for: $0.start) }
        var day = calendar.startOfDay(for: now)
        let includesToday = (byDay[day] ?? 0) >= threshold
        if !includesToday, let yesterday = previousDay(day, calendar: calendar) { day = yesterday }
        var count = 0
        var reachedStart = false
        while (byDay[day] ?? 0) >= threshold {
            count += 1
            if let windowStart, day <= windowStart { reachedStart = true; break }
            guard let previous = previousDay(day, calendar: calendar) else { break }
            day = previous
        }
        return FocusStreak(days: count, includesToday: includesToday, reachedWindowStart: reachedStart,
                           thresholdSeconds: threshold)
    }

    /// "0 min", "45 min" or "3 h 5 min", rounded down to the minute.
    public static func durationText(_ seconds: TimeInterval) -> String {
        let minutes = max(0, Int(seconds / 60))
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    // MARK: Private

    private static func previousWeek(of week: DateInterval, calendar: Calendar) -> DateInterval? {
        guard let shifted = calendar.date(byAdding: .weekOfYear, value: -1, to: week.start) else { return nil }
        return calendar.dateInterval(of: .weekOfYear, for: shifted)
    }

    private static func previousDay(_ day: Date, calendar: Calendar) -> Date? {
        // Step from midday so a 23- or 25-hour day can't skip or repeat a date.
        guard let noon = calendar.date(byAdding: .hour, value: 12, to: day),
              let previous = calendar.date(byAdding: .day, value: -1, to: noon) else { return nil }
        return calendar.startOfDay(for: previous)
    }

    private static func comparison(_ entries: [FocusHistoryEntry], week: DateInterval, calendar: Calendar,
                                   now: Date) -> FocusWeekComparison {
        let current = entries.filter { $0.kind == .focus && week.start <= $0.endedAt && $0.endedAt < week.end }
            .reduce(0) { $0 + $1.activeSeconds }
        guard let previous = previousWeek(of: week, calendar: calendar) else {
            return FocusWeekComparison(previousSeconds: 0, deltaSeconds: current, toDate: false)
        }
        var end = previous.end
        let inProgress = week.contains(now) && now < week.end
        if inProgress {
            // The same weekday and wall time last week, so a DST change in either week doesn't shift the cutoff.
            let days = calendar.dateComponents([.day], from: week.start, to: calendar.startOfDay(for: now)).day ?? 0
            let time = calendar.dateComponents([.hour, .minute, .second], from: now)
            if let day = calendar.date(byAdding: .day, value: days, to: previous.start),
               let cutoff = calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0,
                                          second: time.second ?? 0, of: calendar.startOfDay(for: day)) {
                end = min(previous.end, max(previous.start, cutoff))
            }
        }
        let before = entries.filter { $0.kind == .focus && previous.start <= $0.endedAt && $0.endedAt < end }
            .reduce(0) { $0 + $1.activeSeconds }
        return FocusWeekComparison(previousSeconds: before, deltaSeconds: current - before, toDate: inProgress)
    }

    private static func courseTotals(_ focus: [FocusHistoryEntry]) -> [FocusCourseTotal] {
        struct Accumulator { var code: String?; var id: String?; var seconds: TimeInterval = 0; var sessions = 0 }
        var totals: [String: Accumulator] = [:]
        for entry in focus {
            guard let link = entry.canvas else { continue }
            let key = link.courseCode.map { CanvasCourse(code: $0, id: link.courseID).key }
                ?? link.courseID.map { "course_" + $0 } ?? "canvas"
            var total = totals[key] ?? Accumulator()
            total.code = link.courseCode ?? total.code
            total.id = link.courseID ?? total.id
            total.seconds += entry.activeSeconds
            total.sessions += 1
            totals[key] = total
        }
        return totals.map { key, value in
            FocusCourseTotal(key: key, courseCode: value.code, courseID: value.id, focusedSeconds: value.seconds,
                             sessions: value.sessions)
        }
        .sorted { $0.focusedSeconds != $1.focusedSeconds ? $0.focusedSeconds > $1.focusedSeconds : $0.key < $1.key }
    }

    private static func itemTotals(_ focus: [FocusHistoryEntry]) -> [FocusItemTotal] {
        struct Accumulator {
            var title: String?; var code: String?; var id: String?
            var seconds: TimeInterval = 0; var sessions = 0; var last = Date.distantPast
        }
        var totals: [FocusItemReference: Accumulator] = [:]
        for entry in focus {
            let reference: FocusItemReference
            if let canvas = entry.canvas {
                reference = .canvas(connection: canvas.connection, uid: canvas.uid)
            } else if let task = entry.task {
                reference = .googleTask(task)
            } else {
                continue
            }
            var total = totals[reference] ?? Accumulator()
            if entry.endedAt >= total.last {
                total.last = entry.endedAt
                total.title = nonEmpty(entry.title) ?? total.title
                if let canvas = entry.canvas {
                    total.code = canvas.courseCode ?? total.code
                    total.id = canvas.courseID ?? total.id
                }
            } else if total.title == nil {
                total.title = nonEmpty(entry.title)
            }
            total.seconds += entry.activeSeconds
            total.sessions += 1
            totals[reference] = total
        }
        return totals.map { reference, value in
            FocusItemTotal(reference: reference, title: value.title, courseCode: value.code, courseID: value.id,
                           focusedSeconds: value.seconds, sessions: value.sessions)
        }
        .sorted {
            if $0.focusedSeconds != $1.focusedSeconds { return $0.focusedSeconds > $1.focusedSeconds }
            return ($0.title ?? "").localizedStandardCompare($1.title ?? "") == .orderedAscending
        }
    }

    private static func nonEmpty(_ title: String?) -> String? {
        guard let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
