import Foundation

// Deadline presentation, Now and Next, Up next ranking and course display (ADR 0009).

extension GoogleDay {
    /// The first instant of this civil day in `calendar`'s time zone.
    public func start(in calendar: Calendar) -> Date? {
        let fields = rawValue.split(separator: "-").compactMap { Int($0) }
        guard fields.count == 3 else { return nil }
        return calendar.date(from: DateComponents(timeZone: calendar.timeZone, year: fields[0], month: fields[1], day: fields[2]))
    }
}

extension DueWork {
    /// How long a missed Canvas deadline stays in Overdue before it moves to Past.
    public static let canvasOverdueWindow: TimeInterval = 48 * 60 * 60

    /// Where an item appears in Today's Due Soon. Groups sort in display order. `later` is beyond the week and not shown.
    public enum Group: Int, CaseIterable, Comparable, Sendable {
        case overdue, today, tomorrow, thisWeek, later, past

        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

        public var title: String {
            switch self {
            case .overdue: "Overdue"
            case .today: "Today"
            case .tomorrow: "Tomorrow"
            case .thisWeek: "Next 7 days"
            case .later: "Later"
            case .past: "Past"
            }
        }

        /// Shown in Due Soon (Past collapsed).
        public var isDueSoon: Bool { self != .later }
        /// Counted by the briefing, notch and menu bar.
        public var isCounted: Bool { self == .overdue || self == .today }
        /// Due today or in the next week, excluding overdue.
        public var isThisWeek: Bool { self == .today || self == .tomorrow || self == .thisWeek }
    }

    /// The instant a deadline is missed: the timed instant, or the end of a date-only deadline's civil day.
    public static func moment(of deadline: DueDeadline, calendar: Calendar) -> Date? {
        switch deadline {
        case .instant(let date): return date
        case .day(let day): return day.adding(days: 1)?.start(in: calendar)
        }
    }

    /// Place a deadline. A deadline before `baseline` is resolved and returns nil. With `overdueWindow`, a deadline
    /// missed longer ago than the window is Past rather than Overdue. Google Tasks pass neither (ADR 0009).
    public static func group(for deadline: DueDeadline, baseline: Date? = nil, overdueWindow: TimeInterval? = nil,
                             now: Date, calendar: Calendar, upcomingDays: Int = 7) -> Group? {
        let moment = moment(of: deadline, calendar: calendar)
        if let baseline, let moment, moment < baseline { return nil }
        switch window(for: deadline, now: now, calendar: calendar, upcomingDays: upcomingDays) {
        case .overdue?:
            if let overdueWindow, let moment, now.timeIntervalSince(moment) > overdueWindow { return .past }
            return .overdue
        case .today?: return .today
        case .upcoming?:
            let tomorrow = GoogleDay(now, in: calendar.timeZone).adding(days: 1)
            return deadline.day(in: calendar.timeZone) == tomorrow ? .tomorrow : .thisWeek
        case nil: return .later
        }
    }

    /// The Canvas policy: the connection baseline plus the 48-hour overdue window.
    public static func canvasGroup(for deadline: DueDeadline, baseline: Date?, now: Date, calendar: Calendar) -> Group? {
        group(for: deadline, baseline: baseline, overdueWindow: canvasOverdueWindow, now: now, calendar: calendar)
    }
}

extension CanvasPreferences {
    /// Open items with their Due Soon group. Resolved items (before the baseline) are dropped.
    public func placed(_ items: [CanvasItem], connection: UUID, now: Date,
                       calendar: Calendar) -> [(item: CanvasItem, group: DueWork.Group)] {
        let baseline = baseline(for: connection)
        return open(items, connection: connection).compactMap { item in
            DueWork.canvasGroup(for: item.deadline, baseline: baseline, now: now, calendar: calendar).map { (item, $0) }
        }
    }
}

// MARK: Now and Next

extension DailyAvailability {
    /// The end of the open time containing `now`, stopped early by the next timed event of any kind. Free events
    /// leave study gaps open but still bound "Free until" (ADR 0009). Returns nil when `now` is not in a gap.
    public static func freeUntil(at now: Date, gaps: [DateInterval], events: [GoogleSnapshot.Event],
                                 tolerance: TimeInterval = 60) -> Date? {
        guard let gap = gaps.first(where: { $0.start.timeIntervalSince(now) <= tolerance && now < $0.end }) else { return nil }
        let nextStart = events.compactMap { event -> Date? in
            guard case .timed(let start, _, _) = event.timing, start > now else { return nil }
            return start
        }.min()
        return nextStart.map { min($0, gap.end) } ?? gap.end
    }
}

// MARK: Up next

public enum UpNext {
    public struct Candidate: Equatable, Sendable {
        public enum Source: Int, Comparable, Sendable {
            case googleTask, canvas
            public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
        }

        public let id: String
        public let source: Source
        public let title: String
        public let deadline: DueDeadline?
        /// nil when resolved by the Canvas baseline.
        public let group: DueWork.Group?
        /// Done, completed or pending completion.
        public let done: Bool
        /// Whether focus history has any focus for the item. nil when unknown, which never escalates (ADR 0014).
        public var focusLogged: Bool?

        public init(id: String, source: Source, title: String, deadline: DueDeadline?, group: DueWork.Group?, done: Bool = false,
                    focusLogged: Bool? = nil) {
            self.id = id
            self.source = source
            self.title = title
            self.deadline = deadline
            self.group = group
            self.done = done
            self.focusLogged = focusLogged
        }

        /// Due within ``UpNext/noFocusWindow`` (or already past) with no logged focus (ADR 0014).
        public func hasNoFocusYet(now: Date, calendar: Calendar) -> Bool {
            guard focusLogged == false, let deadline, let moment = DueWork.moment(of: deadline, calendar: calendar)
            else { return false }
            return moment.timeIntervalSince(now) <= UpNext.noFocusWindow
        }

        var isEligible: Bool {
            guard !done, deadline != nil, let group else { return false }
            return group != .past
        }
    }

    /// Work due this soon with no logged focus is escalated within its day (ADR 0014).
    public static let noFocusWindow: TimeInterval = 72 * 60 * 60

    /// Rank open work: the planned block's task first, then overdue, then soonest deadline (ADR 0009). With `now`,
    /// an item due within 72 hours with no logged focus ranks above an item due the same civil day that already has
    /// focus (ADR 0014). Without `now`, or with unknown focus flags, the 2.4 order is unchanged.
    public static func rank(_ candidates: [Candidate], planned: String? = nil, zone: TimeZone, now: Date? = nil) -> [Candidate] {
        let eligible = candidates.filter(\.isEligible)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let unstarted = Set(now.map { now in eligible.filter { $0.hasNoFocusYet(now: now, calendar: calendar) }.map(\.id) } ?? [])
        let ordered = eligible.sorted { lhs, rhs in
            let leftOverdue = lhs.group == .overdue, rightOverdue = rhs.group == .overdue
            if leftOverdue != rightOverdue { return leftOverdue }
            guard let left = lhs.deadline, let right = rhs.deadline else { return false }
            // Lexicographic on (civil day, escalated first, the due-work order), so the sort stays a strict weak order.
            if left.day(in: zone) == right.day(in: zone) {
                let leftEscalated = unstarted.contains(lhs.id), rightEscalated = unstarted.contains(rhs.id)
                if leftEscalated != rightEscalated { return leftEscalated }
            }
            if DueWork.precedes((left, lhs.title), (right, rhs.title), in: zone) { return true }
            if DueWork.precedes((right, rhs.title), (left, lhs.title), in: zone) { return false }
            if lhs.source != rhs.source { return lhs.source < rhs.source }
            return lhs.id < rhs.id
        }
        // A planned task leads even when it has no deadline, as long as it is still open.
        if let planned, let plannedTask = candidates.first(where: { $0.id == planned && !$0.done }) {
            return [plannedTask] + ordered.filter { $0.id != planned }
        }
        return ordered
    }
}

// MARK: Course display

public enum CourseDisplay {
    /// The number of course color slots. The app maps each slot to an accessible color.
    public static let paletteSize = 8

    /// A custom name wins. Otherwise exactly five ASCII digits display as `XX-XXX`.
    public static func label(for code: String, customNames: [String: String] = [:]) -> String {
        if let name = customNames[code], !name.isEmpty { return name }
        let digits = code.unicodeScalars
        guard digits.count == 5, digits.allSatisfy({ ("0"..."9").contains($0) }) else { return code }
        return String(code.prefix(2)) + "-" + String(code.suffix(3))
    }

    /// A stable palette slot from the raw code (FNV-1a), unaffected by renames and process launches.
    public static func colorSlot(for code: String) -> Int {
        var hash: UInt32 = 2_166_136_261
        for byte in code.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return Int(hash % UInt32(paletteSize))
    }
}

// MARK: Focus today and the briefing line

public struct FocusDaySummary: Equatable, Sendable {
    public let focusedSeconds: TimeInterval
    /// Focus intervals that recorded any active time.
    public let intervals: Int

    public init(focusedSeconds: TimeInterval, intervals: Int) {
        self.focusedSeconds = focusedSeconds
        self.intervals = intervals
    }

    /// Sum focus (not break) intervals ending in `day`.
    public init(_ entries: [FocusHistoryEntry], in day: DateInterval) {
        let focus = entries.filter { $0.kind == .focus && day.start <= $0.endedAt && $0.endedAt < day.end && $0.activeSeconds > 0 }
        self.init(focusedSeconds: focus.reduce(0) { $0 + $1.activeSeconds }, intervals: focus.count)
    }

    public var focusedMinutes: Int { Int(focusedSeconds / 60) }
}

public enum TodayBriefing {
    /// "1 h 36 min" style, rounded up to the minute.
    public static func shortDuration(_ interval: TimeInterval) -> String {
        let minutes = max(1, Int((interval / 60).rounded(.up)))
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    /// One line from real data, for example "Flight in 1 h 36 m · 3 due this week · 25 min focused today".
    public static func line(next: (title: String, start: Date)?, now: Date, overdue: Int, dueThisWeek: Int,
                            focus: FocusDaySummary?) -> String {
        var parts: [String] = []
        if let next, next.start > now {
            let title = next.title.trimmingCharacters(in: .whitespacesAndNewlines)
            parts.append("\(title.isEmpty ? "Next event" : title) in \(shortDuration(next.start.timeIntervalSince(now)))")
        }
        if overdue > 0 { parts.append("\(overdue) overdue") }
        if dueThisWeek > 0 { parts.append("\(dueThisWeek) due this week") }
        if let focus, focus.focusedMinutes > 0 { parts.append("\(focus.focusedMinutes) min focused today") }
        return parts.joined(separator: " · ")
    }
}

// MARK: Today glance: Due Soon sections, precise times, the week strip and Up next reasons

/// Due Soon's display sections. They refine ``DueWork/Group`` without changing which items it holds: the 7-day
/// window is split at the end of the calendar week, so "This week" stops at the week boundary and the rest of the
/// window is "Later". Past (Canvas only) stays in its own collapsed group.
public enum DueSoonSection: Int, CaseIterable, Comparable, Sendable {
    case overdue, today, tomorrow, thisWeek, later

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public var title: String {
        switch self {
        case .overdue: "Overdue"
        case .today: "Today"
        case .tomorrow: "Tomorrow"
        case .thisWeek: "This week"
        case .later: "Later"
        }
    }

    /// The section for a placed item, or nil for Past. `calendar` supplies the time zone and the first weekday.
    public init?(group: DueWork.Group, deadline: DueDeadline, now: Date, calendar: Calendar) {
        switch group {
        case .overdue: self = .overdue
        case .today: self = .today
        case .tomorrow: self = .tomorrow
        case .later: self = .later
        case .past: return nil
        case .thisWeek:
            guard let week = calendar.dateInterval(of: .weekOfYear, for: now),
                  let start = deadline.day(in: calendar.timeZone).start(in: calendar) else {
                self = .thisWeek
                return
            }
            self = start < week.end ? .thisWeek : .later
        }
    }

    /// Non-empty sections in display order. Items keep their order within a section; nil sections are dropped.
    public static func grouped<Item>(_ items: [Item], by section: (Item) -> Self?) -> [(section: Self, items: [Item])] {
        var buckets: [Self: [Item]] = [:]
        for item in items {
            guard let key = section(item) else { continue }
            buckets[key, default: []].append(item)
        }
        return allCases.compactMap { key in buckets[key].map { (key, $0) } }
    }
}

extension DueWork {
    /// The number of whole civil days from today to `day` in `calendar` (negative in the past). DST safe.
    public static func dayOffset(of day: GoogleDay, now: Date, calendar: Calendar) -> Int? {
        guard let today = GoogleDay(now, in: calendar.timeZone).start(in: calendar),
              let start = day.start(in: calendar) else { return nil }
        return calendar.dateComponents([.day], from: today, to: start).day
    }

    /// A precise relative time that changes at most once per minute, for example "in 45 min", "in 3 h",
    /// "today 5:00 PM", "tomorrow 11:59 PM", "Friday 9:00 AM", "Dec 30, 11:59 PM" or "3 h ago". Date-only deadlines
    /// read "today", "tomorrow", "Friday", "Dec 30", "yesterday" or "3 days ago". Times round down, so the time left
    /// is never overstated.
    public static func preciseRelative(_ deadline: DueDeadline, now: Date, calendar: Calendar) -> String {
        let zone = calendar.timeZone
        let day = deadline.day(in: zone)
        let offset = dayOffset(of: day, now: now, calendar: calendar) ?? 0
        switch deadline {
        case .day:
            switch offset {
            case 0: return "today"
            case 1: return "tomorrow"
            case -1: return "yesterday"
            case ..<0: return "\(-offset) days ago"
            case 2...6: return weekday(of: day, calendar: calendar)
            default: return shortDate(of: day, calendar: calendar)
            }
        case .instant(let date):
            let seconds = date.timeIntervalSince(now)
            if seconds < 0 {
                let late = Int(-seconds / 60)
                if late < 60 { return "\(max(1, late)) min ago" }
                if late < 48 * 60 { return "\(late / 60) h ago" }
                return "\(late / 1440) d ago"
            }
            let minutes = Int(seconds / 60)
            if minutes < 60 { return "in \(max(1, minutes)) min" }
            if minutes < 3 * 60, minutes % 60 != 0 { return "in \(minutes / 60) h \(minutes % 60) min" }
            if minutes < 12 * 60 { return "in \(minutes / 60) h" }
            var style = Date.FormatStyle(date: .omitted, time: .shortened)
            style.timeZone = zone
            if let locale = calendar.locale { style.locale = locale }
            let time = date.formatted(style)
            switch offset {
            case 0: return "today \(time)"
            case 1: return "tomorrow \(time)"
            case 2...6: return "\(weekday(of: day, calendar: calendar)) \(time)"
            default: return "\(shortDate(of: day, calendar: calendar)), \(time)"
            }
        }
    }

    /// ``preciseRelative(_:now:calendar:)`` as a row label: "Due in 3 h", "Due tomorrow 11:59 PM", "Due yesterday".
    public static func duePhrase(_ deadline: DueDeadline, now: Date, calendar: Calendar) -> String {
        "Due " + preciseRelative(deadline, now: now, calendar: calendar)
    }

    private static func weekday(of day: GoogleDay, calendar: Calendar) -> String {
        guard let start = day.start(in: calendar) else { return day.rawValue }
        var style = Date.FormatStyle().weekday(.wide)
        style.timeZone = calendar.timeZone
        if let locale = calendar.locale { style.locale = locale }
        return start.formatted(style)
    }

    private static func shortDate(of day: GoogleDay, calendar: Calendar) -> String {
        guard let start = day.start(in: calendar) else { return day.rawValue }
        var style = Date.FormatStyle().month(.abbreviated).day()
        style.timeZone = calendar.timeZone
        if let locale = calendar.locale { style.locale = locale }
        return start.formatted(style)
    }
}

/// Today's week strip: open deadlines per civil day for the next seven days, starting today, plus the overdue
/// count. Display only. It applies Due Soon's rules, so Past and resolved items are excluded (ADR 0009). Due Soon's
/// window ends a day later (today + 7, see `DueWork.window`), so items due on that eighth day appear under Later in
/// Due Soon but on no strip cell, and `total` can be smaller than Due Soon's count.
public struct WeekLoad: Equatable, Sendable {
    public static let length = 7
    /// A day with this many deadlines is at least ``Urgency/soon``.
    public static let heavyDay = 3

    public enum Urgency: Int, Comparable, Sendable {
        case none, light, soon, urgent
        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public struct Day: Equatable, Identifiable, Sendable {
        public let day: GoogleDay
        /// 0 for today.
        public let offset: Int
        public let count: Int
        public var isToday: Bool { offset == 0 }
        public var id: GoogleDay { day }

        /// Today is urgent, tomorrow soon, later days light; a heavy day is at least soon. Empty days are none.
        public var urgency: Urgency {
            guard count > 0 else { return .none }
            let base: Urgency = offset == 0 ? .urgent : offset == 1 ? .soon : .light
            return count >= WeekLoad.heavyDay ? max(base, .soon) : base
        }
    }

    public let overdue: Int
    public let days: [Day]

    public var total: Int { overdue + days.reduce(0) { $0 + $1.count } }

    /// Bucket placed deadlines by the civil day they fall on in `calendar`'s time zone.
    public init(_ placed: [(deadline: DueDeadline, group: DueWork.Group)], now: Date, calendar: Calendar) {
        let today = GoogleDay(now, in: calendar.timeZone)
        let span = (0..<Self.length).compactMap { offset in today.adding(days: offset).map { (offset, $0) } }
        var counts: [GoogleDay: Int] = [:]
        var overdue = 0
        for entry in placed {
            switch entry.group {
            case .overdue: overdue += 1
            case .past, .later: continue
            case .today, .tomorrow, .thisWeek:
                counts[entry.deadline.day(in: calendar.timeZone), default: 0] += 1
            }
        }
        self.overdue = overdue
        days = span.map { Day(day: $0.1, offset: $0.0, count: counts[$0.1] ?? 0) }
    }
}

/// A Due Soon filter chosen from the week strip.
public enum DueSoonFilter: Hashable, Sendable {
    case overdue
    case day(GoogleDay)

    public func includes(_ deadline: DueDeadline, group: DueWork.Group, zone: TimeZone) -> Bool {
        switch self {
        case .overdue: return group == .overdue
        case .day(let day):
            return group != .overdue && group != .past && group != .later && deadline.day(in: zone) == day
        }
    }
}

extension UpNext {
    /// Why ``rank(_:planned:zone:)`` put a candidate first. It reads the ranking's own rules and never changes them.
    public enum Reason: Equatable, Sendable {
        case planned, overdue, soonest

        public var summary: String {
            switch self {
            case .planned: "Picked because it’s in your study plan"
            case .overdue: "Picked because overdue work comes first"
            case .soonest: "Picked because it has the soonest deadline"
            }
        }
    }

    public static func reason(for candidate: Candidate, planned: String?) -> Reason {
        if candidate.id == planned { return .planned }
        return candidate.group == .overdue ? .overdue : .soonest
    }

    /// One line for the Up next row, for example "Due in 5 h · Canvas", "Overdue · Due 3 h ago · Google Tasks",
    /// "Due tomorrow 11:59 PM · No focus yet · Canvas" or "Study plan 2:00 PM–3:00 PM · Due tomorrow · Google Tasks".
    public static func explanation(for candidate: Candidate, reason: Reason, block: DateInterval? = nil,
                                   now: Date, calendar: Calendar) -> String {
        var parts: [String] = []
        switch reason {
        case .planned:
            if let block {
                var style = Date.FormatStyle(date: .omitted, time: .shortened)
                style.timeZone = calendar.timeZone
                if let locale = calendar.locale { style.locale = locale }
                parts.append("Study plan \(block.start.formatted(style))–\(block.end.formatted(style))")
            } else {
                parts.append("Study plan")
            }
        case .overdue: parts.append("Overdue")
        case .soonest: break
        }
        if let deadline = candidate.deadline {
            parts.append(DueWork.duePhrase(deadline, now: now, calendar: calendar))
        }
        if candidate.hasNoFocusYet(now: now, calendar: calendar) { parts.append("No focus yet") }
        parts.append(candidate.source == .canvas ? "Canvas" : "Google Tasks")
        return parts.joined(separator: " · ")
    }
}

/// Today's empty and stale states. Each offers one relevant action in the app.
public enum TodayGlance {
    /// Google Tasks refresh every 10 minutes (30 in Low Power Mode). An hour without a sync is stale.
    public static let tasksStaleAfter: TimeInterval = 60 * 60

    public enum Empty: Equatable, Sendable {
        /// No Google Tasks, Canvas or Reminders source is connected.
        case firstRun
        case loading
        /// Sources are connected and nothing is due in the window.
        case caughtUp
    }

    /// nil when Due Soon has items to show.
    public static func empty(hasSources: Bool, loading: Bool, hasItems: Bool) -> Empty? {
        if hasItems { return nil }
        if loading { return .loading }
        return hasSources ? .caughtUp : .firstRun
    }

    /// The oldest stale update among the sources, or nil when everything is fresh.
    public static func staleSince(_ updates: [(updated: Date, staleAfter: TimeInterval)], now: Date) -> Date? {
        updates.filter { now.timeIntervalSince($0.updated) > $0.staleAfter }.map(\.updated).min()
    }
}

/// Due Soon's keys while its list has keyboard focus on Today. Only Mark Done is a key equivalent; the rest are plain
/// keys handled by the focused list, so they never reach other pages.
public enum TodayKeyCommand: CaseIterable, Sendable {
    case previous, next, open, startFocus, planStudy, markDone, clearSelection

    public var binding: CalendarKeyCommand.Binding {
        switch self {
        case .previous: .init("↑", [])
        case .next: .init("↓", [])
        case .open: .init("↩", [])
        case .startFocus: .init(" ", [])
        case .planStudy: .init("p", [])
        case .markDone: .init("d", [.command])
        case .clearSelection: .init("⎋", [])
        }
    }
}
