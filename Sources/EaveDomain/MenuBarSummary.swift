import Foundation

// The menu bar mini-dashboard: which items it shows and the strings it renders (docs/notes/menu-bar.md).
// Deadline placement and ranking come from DueWork and UpNext (ADR 0009); nothing here re-derives them.

public enum MenuBarSummary {
    /// Due Soon rows shown in the menu bar.
    public static let dueSoonLimit = 3
    /// The optional idle badge counts deadlines due within this window.
    public static let badgeWindow: TimeInterval = 3 * 60 * 60

    // MARK: Due soon

    /// Open deadlines in Due Soon: overdue (within the Canvas window) through the next week. Excludes Past,
    /// baseline-resolved, done and undated work, and anything beyond the week.
    public static func dueSoonCandidates(_ candidates: [UpNext.Candidate]) -> [UpNext.Candidate] {
        candidates.filter { $0.isEligible && $0.group?.isDueSoon == true }
    }

    /// The next `limit` open deadlines in the Up next order (overdue first, then soonest), without a planned task.
    public static func dueSoon(_ candidates: [UpNext.Candidate], zone: TimeZone,
                               limit: Int = dueSoonLimit) -> [UpNext.Candidate] {
        Array(UpNext.rank(dueSoonCandidates(candidates), zone: zone).prefix(max(0, limit)))
    }

    // MARK: Idle badge

    /// Open deadlines missed in `(now, now + window]`. Date-only deadlines count from three hours before the end
    /// of their day. Overdue, Past and resolved work never count.
    public static func dueWithin(_ candidates: [UpNext.Candidate], now: Date, calendar: Calendar,
                                 window: TimeInterval = badgeWindow) -> Int {
        moments(candidates, calendar: calendar).count { now < $0 && $0.timeIntervalSince(now) <= window }
    }

    /// Future instants at which ``dueWithin(_:now:calendar:window:)`` changes, earliest first, so the label can
    /// update on an explicit schedule instead of ticking.
    public static func badgeChanges(_ candidates: [UpNext.Candidate], now: Date, calendar: Calendar,
                                    window: TimeInterval = badgeWindow) -> [Date] {
        let changes = moments(candidates, calendar: calendar).flatMap { moment -> [Date] in
            [moment.addingTimeInterval(-window), moment].filter { $0 > now }
        }
        return Array(Set(changes)).sorted()
    }

    /// "1 deadline due within 3 hours".
    public static func badgeDescription(count: Int) -> String {
        count == 1 ? "1 deadline due within 3 hours" : "\(count) deadlines due within 3 hours"
    }

    private static func moments(_ candidates: [UpNext.Candidate], calendar: Calendar) -> [Date] {
        dueSoonCandidates(candidates).compactMap { candidate in
            candidate.deadline.flatMap { DueWork.moment(of: $0, calendar: calendar) }
        }
    }

    // MARK: Focus card

    /// When a running session ends, to the whole second so the minute shown doesn't flicker between ticks.
    public static func endsAt(now: Date, remainingSeconds: Int) -> Date {
        let end = now.addingTimeInterval(TimeInterval(max(0, remainingSeconds)))
        return Date(timeIntervalSinceReferenceDate: end.timeIntervalSinceReferenceDate.rounded())
    }

    /// "Ends 3:42 PM", or "Ends tomorrow 12:10 AM" past midnight.
    public static func endsDescription(now: Date, remainingSeconds: Int, calendar: Calendar) -> String {
        let end = endsAt(now: now, remainingSeconds: remainingSeconds)
        let time = timeText(end, zone: calendar.timeZone)
        return calendar.isDate(end, inSameDayAs: now) ? "Ends \(time)" : "Ends tomorrow \(time)"
    }

    // MARK: Next up

    /// When the next event starts: "Now", "in 25 m", "in 2 h 10 m", "at 7:30 PM", "tomorrow at 9:00 AM" or
    /// "Wed at 9:00 AM". Relative within three hours, then a clock time. Changes at most once per minute.
    public static func startsIn(_ start: Date, now: Date, calendar: Calendar) -> String {
        let interval = start.timeIntervalSince(now)
        if interval <= 0 { return "Now" }
        if interval < 3 * 60 * 60 { return "in \(TodayBriefing.shortDuration(interval))" }
        let zone = calendar.timeZone
        let time = timeText(start, zone: zone)
        let today = GoogleDay(now, in: zone), day = GoogleDay(start, in: zone)
        if day == today { return "at \(time)" }
        if day == today.adding(days: 1) { return "tomorrow at \(time)" }
        var weekday = Date.FormatStyle().weekday(.abbreviated)
        weekday.timeZone = zone
        return "\(start.formatted(weekday)) at \(time)"
    }

    /// "ends in 20 m" for the event in progress (``ScheduleTimeline/Emphasis/current(remaining:)``).
    public static func endsIn(_ remaining: TimeInterval) -> String {
        "ends in \(TodayBriefing.shortDuration(remaining))"
    }

    // MARK: Today line

    /// "1 h 36 min focused today · 3 sessions", or "No focus yet today". nil until history loads.
    public static func focusLine(_ summary: FocusDaySummary?) -> String? {
        guard let summary else { return nil }
        let minutes = summary.focusedMinutes
        guard minutes > 0 else { return "No focus yet today" }
        let hours = minutes / 60, rest = minutes % 60
        let length = hours == 0 ? "\(minutes) min" : rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
        let sessions = summary.intervals == 1 ? "1 session" : "\(summary.intervals) sessions"
        return "\(length) focused today · \(sessions)"
    }

    private static func timeText(_ date: Date, zone: TimeZone) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = zone
        return date.formatted(style)
    }
}
