import Foundation

// Calendar page and Today Schedule presentation (Eave 2.3.1). Display only: nothing here writes to a provider.

// MARK: Event color

public enum CalendarColor: Equatable, Sendable {
    /// The provider's "#RRGGBB" color, components in 0...1.
    case provider(red: Double, green: Double, blue: Double)
    /// An index into the app's fallback palette, stable for a calendar ID.
    case palette(Int)

    public static let paletteCount = 6

    public static func resolve(hex: String?, id: String) -> Self {
        if let hex, let value = parse(hex) { return value }
        return .palette(id.utf8.reduce(0) { ($0 + Int($1)) % paletteCount })
    }

    private static func parse(_ hex: String) -> Self? {
        let digits = hex.hasPrefix("#") ? hex.dropFirst() : Substring(hex)
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit), let value = UInt32(digits, radix: 16) else { return nil }
        return .provider(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                         blue: Double(value & 0xFF) / 255)
    }
}

// MARK: Study overlays

public enum StudyOverlay {
    public struct Session: Equatable, Sendable {
        public let block: DailyPlan.Block
        /// The plan day that owns the block, used to remove it.
        public let planDay: GoogleDay
    }

    /// Planned study sessions that overlap `bounds`, earliest first.
    public static func sessions(plans: [String: DailyPlan], in bounds: DateInterval) -> [Session] {
        plans.flatMap { key, plan -> [Session] in
            guard let day = GoogleDay(key) else { return [] }
            return plan.blocks.filter { DailyAvailability.overlaps($0.interval, bounds) }.map { Session(block: $0, planDay: day) }
        }
        .sorted { $0.block.interval.start == $1.block.interval.start
            ? $0.block.id.uuidString < $1.block.id.uuidString : $0.block.interval.start < $1.block.interval.start }
    }

    /// Study gaps rounded up to the next minute, keeping those of at least 15 minutes.
    public static func windows(from gaps: [DateInterval]) -> [DateInterval] {
        gaps.compactMap {
            let start = Date(timeIntervalSinceReferenceDate: ceil($0.start.timeIntervalSinceReferenceDate / 60) * 60)
            return $0.end.timeIntervalSince(start) >= 900 ? DateInterval(start: start, end: $0.end) : nil
        }
    }

    /// Open study gaps for `date`: today only, and only when availability is complete and fresh (the Today rule).
    public static func openGaps(on date: Date, now: Date, calendar: Calendar, availabilityComplete: Bool,
                                hours: StudyHours, busy: [DateInterval], sessions: [DateInterval]) -> [DateInterval] {
        guard availabilityComplete, calendar.isDate(date, inSameDayAs: now),
              let window = DailyAvailability.studyHours(at: now, calendar: calendar, hours: hours) else { return [] }
        return DailyAvailability.gaps(in: window, busy: busy + sessions)
    }
}

// MARK: Deadline band

public struct CalendarDeadlineEntry: Equatable, Identifiable, Sendable {
    public enum Source: Equatable, Sendable {
        case googleTask(list: String)
        case reminder(list: String)
        case canvas(courseCode: String?, courseID: String?)
    }

    public let id: [String]
    public let title: String
    public let deadline: DueDeadline
    public let source: Source

    public init(id: [String], title: String, deadline: DueDeadline, source: Source) {
        self.id = id
        self.title = title
        self.deadline = deadline
        self.source = source
    }

    /// The due time, for timed deadlines.
    public var time: Date? {
        if case .instant(let date) = deadline { return date }
        return nil
    }
}

public enum CalendarDeadlineBand {
    /// Open Google Tasks with a due date. Completed tasks are excluded.
    public static func tasks(_ lists: [GoogleSnapshot.TaskList]) -> [CalendarDeadlineEntry] {
        lists.flatMap { list in
            list.items.compactMap { task -> CalendarDeadlineEntry? in
                guard !task.completed, let due = task.due else { return nil }
                return .init(id: ["task", list.id, task.id], title: task.title, deadline: .day(due),
                             source: .googleTask(list: list.title.isEmpty ? "Untitled list" : list.title))
            }
        }
    }

    /// Open Canvas items: Done, baseline-resolved and Past items are excluded.
    public static func canvas(_ items: [CanvasItem], connection: UUID, preferences: CanvasPreferences, now: Date,
                              calendar: Calendar) -> [CalendarDeadlineEntry] {
        preferences.placed(items, connection: connection, now: now, calendar: calendar)
            .filter { $0.group != .past }
            .map { .init(id: ["canvas", connection.uuidString, $0.item.uid], title: $0.item.displayTitle,
                         deadline: $0.item.deadline,
                         source: .canvas(courseCode: $0.item.courseCode, courseID: $0.item.courseID)) }
    }

    /// Entries keyed by civil day, each day in deadline order.
    public static func index(_ entries: [CalendarDeadlineEntry], timeZone: TimeZone) -> [GoogleDay: [CalendarDeadlineEntry]] {
        Dictionary(grouping: entries) { $0.deadline.day(in: timeZone) }
            .mapValues { $0.sorted { DueWork.precedes(($0.deadline, $0.title), ($1.deadline, $1.title), in: timeZone) } }
    }
}

// MARK: Today Schedule timeline

/// One merged timeline for Today's Schedule: earlier items collapsed, a single Now marker, the current and next
/// commitments marked in place, then study windows.
public enum ScheduleTimeline {
    public struct Item: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            /// A timed calendar event. `free` is Google transparency.
            case event(free: Bool)
            case session
            case window
        }

        public let id: [String]
        public let kind: Kind
        public let interval: DateInterval

        public init(id: [String], kind: Kind, interval: DateInterval) {
            self.id = id
            self.kind = kind
            self.interval = interval
        }
    }

    public enum Emphasis: Equatable, Sendable {
        case none
        /// In progress: `remaining` until the end.
        case current(remaining: TimeInterval)
        /// The next timed event: `startsIn` from now.
        case next(startsIn: TimeInterval)
    }

    public enum Row: Equatable, Sendable {
        case now(freeUntil: Date?)
        case item(Item, Emphasis)
    }

    public struct Layout: Equatable, Sendable {
        public let earlier: [Item]
        public let rows: [Row]
        /// The next event's ID when it is today and in `rows`.
        public let nextID: [String]?
        /// The study window that starts now, offered on the Now marker instead of as its own row.
        public let currentWindow: Item?
    }

    /// - Parameters:
    ///   - items: today's timed events, planned sessions and study windows.
    ///   - nextEventID: the next timed event (by start) after `now`, when it is today.
    ///   - freeUntil: from ``DailyAvailability/freeUntil(at:gaps:events:tolerance:)``.
    public static func layout(items: [Item], now: Date, nextEventID: [String]?, freeUntil: Date?) -> Layout {
        let sorted = items.sorted {
            $0.interval.start == $1.interval.start ? $0.id.lexicographicallyPrecedes($1.id) : $0.interval.start < $1.interval.start
        }
        var earlier: [Item] = []
        var before: [Row] = []
        var after: [Row] = []
        var nextID: [String]?
        var currentWindow: Item?
        for item in sorted {
            if item.kind == .window, currentWindow == nil, item.interval.start.timeIntervalSince(now) <= 60, now < item.interval.end {
                currentWindow = item
            } else if item.kind != .window, item.interval.end <= now {
                earlier.append(item)
            } else if item.kind != .window, item.interval.start <= now {
                before.append(.item(item, .current(remaining: item.interval.end.timeIntervalSince(now))))
            } else if item.id == nextEventID, case .event = item.kind {
                nextID = item.id
                after.append(.item(item, .next(startsIn: item.interval.start.timeIntervalSince(now))))
            } else {
                after.append(.item(item, .none))
            }
        }
        let busyNow = before.contains {
            if case .item(let item, _) = $0, item.kind == .session || item.kind == .event(free: false) { return true }
            return false
        }
        return Layout(earlier: earlier, rows: before + [.now(freeUntil: busyNow ? nil : freeUntil)] + after, nextID: nextID,
                      currentWindow: busyNow ? nil : currentWindow)
    }
}

// MARK: Calendar keyboard

/// Calendar page shortcuts. View modes use Control-Command digits because Command digits switch workspace pages.
/// Snapping for dragging and resizing timed events on the Day and Week grid (2.5): 15-minute steps, whole days.
public enum CalendarDragSnap {
    public static let step: TimeInterval = 900

    /// The vertical translation in points as a time shift rounded to the nearest 15 minutes.
    public static func seconds(translation: CGFloat, hourHeight: CGFloat) -> TimeInterval {
        guard hourHeight > 0 else { return 0 }
        return (Double(translation / hourHeight) * 3600 / step).rounded() * step
    }

    /// The horizontal translation in points as whole days.
    public static func days(translation: CGFloat, dayWidth: CGFloat) -> Int {
        Int((translation / max(1, dayWidth)).rounded())
    }

    /// The new end when resizing, never shorter than one step after the start.
    public static func resizedEnd(start: Date, end: Date, shift: TimeInterval) -> Date {
        max(end.addingTimeInterval(shift), start.addingTimeInterval(step))
    }
}

public enum CalendarKeyCommand: CaseIterable, Sendable {
    case previous, next, today, day, week, month, agenda

    public enum Modifier: Hashable, Sendable { case command, control, option, shift }

    public struct Binding: Hashable, Sendable {
        public let key: String
        public let modifiers: Set<Modifier>

        public init(_ key: String, _ modifiers: Set<Modifier>) {
            self.key = key
            self.modifiers = modifiers
        }
    }

    public var binding: Binding {
        switch self {
        case .previous: .init("←", [.command])
        case .next: .init("→", [.command])
        case .today: .init("t", [.command])
        case .day: .init("1", [.command, .control])
        case .week: .init("2", [.command, .control])
        case .month: .init("3", [.command, .control])
        case .agenda: .init("4", [.command, .control])
        }
    }

    /// App-wide shortcuts that Calendar must not shadow: workspace pages, focus, capture and standard menus.
    public static let reserved: Set<Binding> = Set((1...6).map { Binding(String($0), [.command]) }) .union([
        .init("f", [.command, .shift]), .init("p", [.command, .shift]), .init(" ", [.command, .shift]),
        .init(" ", [.control, .option]), .init("n", [.command]), .init("n", [.command, .shift]), .init("r", [.command]),
        .init(",", [.command]), .init("q", [.command]), .init("w", [.command]), .init("h", [.command]),
        .init("m", [.command]), .init("f", [.command, .control]), .init("q", [.command, .control]),
        .init(" ", [.command, .control]), .init("d", [.command, .control]),
        .init("=", [.command, .shift]),
    ])
}
