import Foundation

// The notch Calendar module (Eave 2.6 · Notch Platform): the month mini-calendar, its day marks, the meeting glance
// and the quick event draft. Pure: callers inject the calendar and the clock.

public enum NotchMonth {
    /// Rows in the mini-calendar. Always six, so the module keeps one height from month to month.
    public static let weeks = 6

    public struct Cell: Identifiable, Hashable, Sendable {
        /// The start of the civil day in the grid's calendar.
        public let date: Date
        public let day: GoogleDay
        /// False for the leading and trailing days of the neighboring months.
        public let inMonth: Bool

        public var id: GoogleDay { day }
    }

    /// Six weeks containing the month of `date`, starting on the calendar's first weekday. Days are counted from noon,
    /// so a time zone that skips or repeats midnight still yields one cell per civil day.
    public static func grid(containing date: Date, calendar: Calendar) -> [Cell] {
        guard let month = calendar.dateInterval(of: .month, for: date),
              let anchor = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: month.start) else { return [] }
        let weekday = calendar.component(.weekday, from: anchor)
        let lead = (weekday - calendar.firstWeekday + 7) % 7
        return (0..<(weeks * 7)).compactMap { index in
            guard let noon = calendar.date(byAdding: .day, value: index - lead, to: anchor) else { return nil }
            let start = calendar.startOfDay(for: noon)
            return Cell(date: start, day: GoogleDay(noon, in: calendar.timeZone),
                        inMonth: calendar.isDate(noon, equalTo: anchor, toGranularity: .month))
        }
    }

    /// Weekday column headings in grid order: a narrow symbol to show and the full name for VoiceOver.
    public static func weekdays(calendar: Calendar) -> [(symbol: String, name: String)] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let names = calendar.standaloneWeekdaySymbols
        guard symbols.count == 7, names.count == 7 else { return [] }
        let first = calendar.firstWeekday - 1
        return (0..<7).map { offset in
            let index = (first + offset) % 7
            return (symbols[index], names[index])
        }
    }

    /// What one day of the mini-calendar marks: events and deadlines, as separate dot kinds.
    public struct Marks: Equatable, Sendable {
        public var events = 0
        public var deadlines = 0
        /// False when no synced calendar covers the day, so "no event dot" doesn't read as "free".
        public var covered = true

        public init(events: Int = 0, deadlines: Int = 0, covered: Bool = true) {
            self.events = events
            self.deadlines = deadlines
            self.covered = covered
        }

        /// The event dots drawn, at most three.
        public var eventDots: Int { min(events, 3) }
        public var isEmpty: Bool { events == 0 && deadlines == 0 }
    }

    /// Counts each day's events and deadlines.
    ///
    /// - `calendars` returns the calendars that cover a day, or nil when none does. Calendars that share an ID count
    ///   once, an all-day event marks each civil day it spans, and a timed event marks every day it overlaps.
    /// - A deadline marks the civil day it falls on in the grid's time zone.
    public static func marks(for cells: [Cell], calendar: Calendar,
                             calendars: (GoogleDay) -> [GoogleSnapshot.CalendarList]?,
                             deadlines: [DueDeadline]) -> [GoogleDay: Marks] {
        var due: [GoogleDay: Int] = [:]
        for deadline in deadlines { due[deadline.day(in: calendar.timeZone), default: 0] += 1 }
        var result: [GoogleDay: Marks] = [:]
        for cell in cells {
            var marks = Marks(deadlines: due[cell.day] ?? 0)
            if let lists = calendars(cell.day), let interval = calendar.dateInterval(of: .day, for: cell.date) {
                var seen: Set<[String]> = []
                for list in GoogleSnapshot.CalendarList.deduplicated(lists) {
                    for event in list.events where event.timing.overlaps(interval, civilDay: cell.day) {
                        if seen.insert([list.id, event.id]).inserted { marks.events += 1 }
                    }
                }
            } else {
                marks.covered = false
            }
            result[cell.day] = marks
        }
        return result
    }

    /// The selected day moved by `days`, at the start of the resulting civil day.
    public static func day(_ date: Date, movedBy days: Int, calendar: Calendar) -> Date {
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date
        return calendar.startOfDay(for: calendar.date(byAdding: .day, value: days, to: noon) ?? noon)
    }

    /// The first day of the neighboring month, for the month arrows.
    public static func month(_ date: Date, movedBy months: Int, calendar: Calendar) -> Date {
        guard let month = calendar.dateInterval(of: .month, for: date),
              let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: month.start),
              let moved = calendar.date(byAdding: .month, value: months, to: noon) else { return date }
        return calendar.startOfDay(for: moved)
    }
}

// MARK: The glance

public enum NotchGlance {
    /// The event the module leads with: the first event in progress that has a meeting link, so Join stays one click
    /// away during the call, otherwise the next timed event.
    public static func lead(in days: [NotchAgenda.Day],
                            hasMeeting: (GoogleSnapshot.Event) -> Bool) -> (day: NotchAgenda.Day, row: NotchAgenda.Row)? {
        for day in days {
            if let row = day.rows.first(where: { $0.status == .now && hasMeeting($0.event) }) { return (day, row) }
        }
        return NotchAgenda.nextEvent(in: days)
    }

    /// "in 12 min", "in 2 h 5 min", "in 3 days", "now", or "12 min left" once it has started. Minutes round up before
    /// the start and down after it, so the text changes at most once a minute and never says "in 0 min".
    public static func countdown(start: Date, end: Date, now: Date) -> String {
        if now >= start {
            let left = Int((end.timeIntervalSince(now) / 60).rounded(.down))
            if now >= end || left < 1 { return "now" }
            if left < 60 { return "\(left) min left" }
            let hours = left / 60, rest = left % 60
            return rest == 0 ? "\(hours) h left" : "\(hours) h \(rest) min left"
        }
        let minutes = Int((start.timeIntervalSince(now) / 60).rounded(.up))
        if minutes < 60 { return "in \(minutes) min" }
        if minutes < 24 * 60 {
            let hours = minutes / 60, rest = minutes % 60
            return rest == 0 ? "in \(hours) h" : "in \(hours) h \(rest) min"
        }
        let days = minutes / (24 * 60)
        return days == 1 ? "in 1 day" : "in \(days) days"
    }
}

// MARK: Quick event

/// The notch's inline event form: a title, a start and a length. Queued through the existing Google outbox only for a
/// calendar the person approved for writes.
public struct QuickEventDraft: Equatable, Sendable {
    /// Lengths offered, in minutes.
    public static let lengths = [15, 30, 45, 60, 90, 120]
    public static let defaultLength = 30
    /// Google's limit on an event summary, matching the event editor.
    public static let maximumTitleLength = 1024

    public var title: String
    public var start: Date
    public var minutes: Int

    public init(title: String = "", start: Date, minutes: Int = defaultLength) {
        self.title = title
        self.start = start
        self.minutes = minutes
    }

    /// A draft for `day`: today starts at the next quarter hour, at least 5 minutes away; other days start at 9:00.
    public static func starting(on day: Date, now: Date, calendar: Calendar) -> Self {
        Self(start: defaultStart(on: day, now: now, calendar: calendar))
    }

    public static func defaultStart(on day: Date, now: Date, calendar: Calendar) -> Date {
        guard calendar.isDate(day, inSameDayAs: now) else {
            return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
        }
        let soon = now.addingTimeInterval(5 * 60)
        let minute = calendar.dateInterval(of: .minute, for: soon)?.start ?? soon
        let past = calendar.component(.minute, from: minute) % 15
        var start = calendar.date(byAdding: .minute, value: (15 - past) % 15, to: minute) ?? soon
        if start < soon { start = calendar.date(byAdding: .minute, value: 15, to: start) ?? soon }
        return start
    }

    public var cleanedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    public var end: Date { start.addingTimeInterval(TimeInterval(minutes) * 60) }

    /// The event to queue, or nil while the title is empty or too long or the length isn't positive.
    public func fields(zone: String?) -> GoogleEventFields? {
        let title = cleanedTitle
        guard !title.isEmpty, title.utf16.count <= Self.maximumTitleLength, minutes > 0 else { return nil }
        return GoogleEventFields(title: title, timing: .timed(start: start, end: end, timeZone: zone))
    }
}
