import CoreGraphics
import Foundation

public enum NotchAgenda {
    public struct Day: Identifiable, Sendable {
        public let date: Date
        public let hasCompleteCoverage: Bool
        public let rows: [Row]

        public var id: Date { date }
    }

    public struct Row: Identifiable, Sendable {
        public enum Status: String, Sendable { case now = "Now", next = "Next" }

        public let collection: GoogleSnapshot.CalendarList
        public let event: GoogleSnapshot.Event
        public let status: Status?

        public var id: [String] { collection.displayKey + [event.id] }
    }

    public static func upcoming(from now: Date, calendar: Calendar, projection: (GoogleDay) -> (
        collections: [GoogleSnapshot.CalendarList], complete: Bool
    )) -> [Day] {
        var seen: Set<[String]> = []
        var foundNext = false

        return (0...2).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)),
                  let interval = calendar.dateInterval(of: .day, for: date) else { return nil }
            let day = GoogleDay(date, in: calendar.timeZone)
            let (collections, complete) = projection(day)
            let occurrences = GoogleSnapshot.CalendarList.deduplicated(collections).flatMap { collection in
                collection.events.filter { event in
                    event.timing.overlaps(interval, civilDay: day) && stillUpcoming(event.timing, at: now)
                }.map { (collection: collection, event: $0) }
            }.sorted {
                switch ($0.event.timing, $1.event.timing) {
                case (.allDay, .timed): return true
                case (.timed, .allDay): return false
                case (.timed(let lhs, _, _), .timed(let rhs, _, _)) where lhs != rhs: return lhs < rhs
                default:
                    let order = $0.event.title.localizedStandardCompare($1.event.title)
                    if order != .orderedSame { return order == .orderedAscending }
                    return [$0.collection.id, $0.event.id].lexicographicallyPrecedes([$1.collection.id, $1.event.id])
                }
            }
            let rows = occurrences.compactMap { collection, event -> Row? in
                guard seen.insert([collection.id, event.id]).inserted else { return nil }
                var status: Row.Status?
                if case .timed(let start, let end, _) = event.timing {
                    if start <= now, now < end { status = .now }
                    else if !foundNext {
                        status = .next
                        foundNext = true
                    }
                }
                return Row(collection: collection, event: event, status: status)
            }
            return Day(date: interval.start, hasCompleteCoverage: complete, rows: rows)
        }
    }

    private static func stillUpcoming(_ timing: GoogleSnapshot.Event.Timing, at now: Date) -> Bool {
        guard case .timed(let start, let end, _) = timing else { return true }
        return end > now || (start == end && start == now)
    }
}

// MARK: Calendar: the next event

extension NotchAgenda {
    /// The first upcoming timed event across the days, for the Calendar module's "Next" summary.
    public static func nextEvent(in days: [Day]) -> (day: Day, row: Row)? {
        for day in days {
            if let row = day.rows.first(where: { $0.status == .next }) { return (day, row) }
        }
        return nil
    }

    /// "Starting now", "Starts in 25 min", "Starts in 2 h 5 min" or "Starts in 3 days". Minutes round up, so the
    /// text changes at most once a minute and never says "0 min" before the start.
    public static func startsIn(_ start: Date, now: Date) -> String {
        let minutes = Int((start.timeIntervalSince(now) / 60).rounded(.up))
        if minutes <= 0 { return "Starting now" }
        if minutes < 60 { return "Starts in \(minutes) min" }
        if minutes < 24 * 60 {
            let hours = minutes / 60, rest = minutes % 60
            return rest == 0 ? "Starts in \(hours) h" : "Starts in \(hours) h \(rest) min"
        }
        let days = minutes / (24 * 60)
        return days == 1 ? "Starts in 1 day" : "Starts in \(days) days"
    }
}

// MARK: Due work: Today / Tomorrow / This week

extension NotchAgenda {
    /// One group of the notch Tasks module. `items` is capped by the row budget; `total` counts the whole group.
    public struct DueSection<Item> {
        public let group: DueWork.Group
        public let items: [Item]
        public let total: Int

        public var title: String { NotchAgenda.title(for: group) }
    }

    /// The groups the notch shows, in order. Past and later items stay in Today.
    public static let dueGroups: [DueWork.Group] = [.overdue, .today, .tomorrow, .thisWeek]

    public static func title(for group: DueWork.Group) -> String {
        group == .thisWeek ? "This week" : group.title
    }

    /// Group already-ordered items into Overdue, Today, Tomorrow and This week. Rows are shown in group order until
    /// `budget` runs out; empty groups are omitted, and a group whose rows are all over budget still reports its total.
    public static func dueSections<Item>(_ items: [Item], budget: Int = .max,
                                         group: (Item) -> DueWork.Group) -> [DueSection<Item>] {
        var remaining = max(0, budget)
        return dueGroups.compactMap { kind in
            let members = items.filter { group($0) == kind }
            guard !members.isEmpty else { return nil }
            let shown = Array(members.prefix(remaining))
            remaining -= shown.count
            return DueSection(group: kind, items: shown, total: members.count)
        }
    }

    /// The trailing due text for a row whose group header already names the day: the time for timed deadlines
    /// ("in 25 min" within the hour), the weekday for this week, nil for a date-only item due today or tomorrow, and
    /// the overdue description otherwise.
    public static func dueLabel(_ deadline: DueDeadline, group: DueWork.Group, now: Date, calendar: Calendar) -> String? {
        let time = Date.FormatStyle(date: .omitted, time: .shortened, locale: calendar.locale ?? .current,
                                    calendar: calendar, timeZone: calendar.timeZone)
        let weekday = Date.FormatStyle(locale: calendar.locale ?? .current, calendar: calendar,
                                       timeZone: calendar.timeZone).weekday(.abbreviated)
        switch (group, deadline) {
        case (.overdue, _), (.past, _):
            return DueWork.relative(deadline, now: now, calendar: calendar)
        case (.today, .day), (.tomorrow, .day):
            return nil
        case (.today, .instant(let date)), (.tomorrow, .instant(let date)):
            let minutes = Int((date.timeIntervalSince(now) / 60).rounded(.up))
            if (1..<60).contains(minutes) { return "in \(minutes) min" }
            return date.formatted(time)
        case (_, .day(let day)):
            return day.start(in: calendar).map { $0.formatted(weekday) }
        case (_, .instant(let date)):
            return "\(date.formatted(weekday)) \(date.formatted(time))"
        }
    }
}

// MARK: The closed tab

extension NotchAgenda {
    /// Open work due within the signal window, plus overdue work (ADR 0009 groups, so Canvas Past is excluded).
    public struct DeadlineSignal: Equatable, Sendable {
        public let count: Int
        public let overdue: Int

        public init(count: Int, overdue: Int) {
            self.count = count
            self.overdue = overdue
        }

        /// "2 due", capped at "99+ due" so the tab keeps its width.
        public var label: String { "\(count > 99 ? "99+" : count.formatted()) due" }

        public var accessibilityValue: String {
            let due = count == 1 ? "1 deadline within 24 hours" : "\(count) deadlines within 24 hours"
            return overdue > 0 ? "\(due), \(overdue) overdue" : due
        }
    }

    public static let signalWindow: TimeInterval = 24 * 60 * 60

    /// The idle deadline signal, or nil when nothing is overdue or due within `window`. A date-only deadline is due at
    /// the end of its civil day.
    public static func deadlineSignal(_ items: [(deadline: DueDeadline, group: DueWork.Group)], now: Date,
                                      calendar: Calendar, window: TimeInterval = signalWindow) -> DeadlineSignal? {
        var count = 0, overdue = 0
        for item in items {
            switch item.group {
            case .overdue:
                count += 1
                overdue += 1
            case .today, .tomorrow, .thisWeek:
                guard let moment = DueWork.moment(of: item.deadline, calendar: calendar),
                      moment.timeIntervalSince(now) <= window else { continue }
                count += 1
            case .later, .past:
                continue
            }
        }
        return count > 0 ? DeadlineSignal(count: count, overdue: overdue) : nil
    }

    /// What the closed tab shows, in priority order: the completion cue, a completed timer waiting for the next
    /// step, the running or paused timer, the opt-in calendar preview, the deadline signal, then the task badge
    /// (ADR 0001, ADR 0004).
    public enum ClosedTab: Equatable, Sendable {
        case completionCue, waiting, timer, event
        case deadlines(DeadlineSignal)
        case tasks(NotchTaskBadge)
    }

    public static func closedTab(cue: Bool, waiting: Bool, timer: Bool, event: Bool, deadlines: DeadlineSignal?,
                                 tasks: NotchTaskBadge) -> ClosedTab {
        if cue { return .completionCue }
        if waiting { return .waiting }
        if timer { return .timer }
        if event { return .event }
        if let deadlines { return .deadlines(deadlines) }
        return .tasks(tasks)
    }

    /// The attached tab width. It only grows for content that needs it, so text stays wholly visible beside the
    /// housing (ADR 0001, ADR 0003). The calendar preference reserves its width even before an event loads.
    public static func compactWidth(cue: Bool, completedWaiting: Bool, timer: Bool, calendarPreference: Bool,
                                    deadlines: Bool) -> CGFloat {
        if cue || completedWaiting { return 156 }
        if timer || calendarPreference { return 112 }
        return deadlines ? 72 : 32
    }

    /// The fraction of the interval elapsed, clamped to 0...1, for the closed tab's progress line.
    public static func progress(duration: TimeInterval, remaining: Int) -> Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, (duration - Double(remaining)) / duration))
    }
}

// MARK: Focus

extension NotchAgenda {
    public enum RoundDot: Equatable, Sendable { case done, current, upcoming }

    /// One dot per Pomodoro round. A round is done once its focus elapses, so a break marks its round done; skipped or
    /// manually finished focus repeats the round and leaves it current.
    public static func roundDots(round: Int, total: Int, interval: FocusInterval, phase: TimerPhase,
                                 completionReason: FocusCompletionReason?) -> [RoundDot] {
        let total = min(max(total, 1), 12)
        let round = min(max(round, 1), total)
        return (1...total).map { index in
            if index < round { return .done }
            if index > round { return .upcoming }
            if interval != .focus { return .done }
            if phase == .completed, completionReason == .elapsed { return .done }
            return .current
        }
    }

    /// When the running interval ends, or nil while paused, idle or complete.
    public static func endsAt(phase: TimerPhase, remaining: Int, now: Date) -> Date? {
        guard phase == .running, remaining > 0 else { return nil }
        return now.addingTimeInterval(TimeInterval(remaining))
    }
}
