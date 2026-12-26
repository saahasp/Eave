import Foundation

/// A civil day travels across time zones without being converted into an instant.
public struct GoogleDay: Codable, Comparable, Hashable, Sendable {
    public let rawValue: String

    public init?(_ rawValue: String) {
        guard rawValue.utf8.count == 10, let date = try? Date(rawValue, strategy: Date.ISO8601FormatStyle().year().month().day()),
              date.formatted(Date.ISO8601FormatStyle().year().month().day()) == rawValue else { return nil }
        self.rawValue = rawValue
    }

    public init(_ date: Date, in zone: TimeZone) {
        rawValue = date.formatted(Date.ISO8601FormatStyle(timeZone: zone).year().month().day())
    }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public func adding(days: Int) -> Self? {
        let utc = TimeZone(secondsFromGMT: 0)!
        guard let date = try? Date(rawValue, strategy: Date.ISO8601FormatStyle().year().month().day()) else { return nil }
        return Self(date.addingTimeInterval(Double(days) * 86_400), in: utc)
    }

    public var localized: String {
        let utc = TimeZone(secondsFromGMT: 0)!
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        style.timeZone = utc
        return (try? Date(rawValue, strategy: Date.ISO8601FormatStyle().year().month().day()))?
            .formatted(style) ?? rawValue
    }

    /// "Mon, Oct 12", with the year only when it isn't the same as `reference`'s.
    public func short(relativeTo reference: GoogleDay) -> String {
        guard rawValue.prefix(4) == reference.rawValue.prefix(4) else { return localized }
        let utc = TimeZone(secondsFromGMT: 0)!
        var style = Date.FormatStyle(date: .omitted, time: .omitted).weekday(.abbreviated).month(.abbreviated).day()
        style.timeZone = utc
        return (try? Date(rawValue, strategy: Date.ISO8601FormatStyle().year().month().day()))?
            .formatted(style) ?? rawValue
    }
}

public enum NotchTaskDueChoice: String, CaseIterable, Hashable, Sendable {
    case today = "Today"
    case undated = "No due date"

    public func day(at date: Date, in zone: TimeZone) -> GoogleDay? {
        self == .today ? GoogleDay(date, in: zone) : nil
    }
}

public enum NotchTaskBadge: Equatable, Sendable {
    case unavailable
    case openToday(Int)

    public init(lists: [GoogleSnapshot.TaskList]?, today: GoogleDay) {
        guard let lists else { self = .unavailable; return }
        self = .openToday(lists.reduce(0) { count, list in
            list.items.reduce(count) { $0 + ($1.isOpenDue(on: today) ? 1 : 0) }
        })
    }

    public var accessibilityValue: String {
        switch self {
        case .unavailable: "Task data unavailable"
        case .openToday(0): "No open tasks due today"
        case .openToday(1): "1 task due today"
        case let .openToday(count): "\(count) tasks due today"
        }
    }
}

public struct GoogleSnapshot: Codable, Sendable {
    public struct TaskItem: Codable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let completed: Bool
        public let due: GoogleDay?
        public let tag: String?
        public let notes: String?
        public let parentID: String?
        public let position: String?
        public let assigned: Bool?
        public let completedAt: Date?

        public init(id: String, title: String, completed: Bool, due: GoogleDay?, tag: String? = nil,
                    notes: String? = nil, parentID: String? = nil, position: String? = nil, assigned: Bool? = nil,
                    completedAt: Date? = nil) {
            self.id = id
            self.title = title
            self.completed = completed
            self.due = due
            self.tag = tag
            self.notes = notes
            self.parentID = parentID
            self.position = position
            self.assigned = assigned
            self.completedAt = completedAt
        }

        public func isOpenDue(on day: GoogleDay) -> Bool {
            !completed && due == day
        }

        public var fields: GoogleTaskFields {
            .init(title: title, completed: completed, due: due, notes: notes, parentID: parentID)
        }

        public var version: GoogleMutation.Version {
            .init(id: id, tag: tag, value: .task(fields))
        }
    }

    public struct TaskList: Codable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let items: [TaskItem]

        public init(id: String, title: String, items: [TaskItem]) {
            self.id = id
            self.title = title
            self.items = items
        }
    }

    public struct Event: Codable, Identifiable, Sendable {
        public enum Timing: Codable, Equatable, Sendable {
            case allDay(start: GoogleDay, exclusiveEnd: GoogleDay)
            case timed(start: Date, end: Date, timeZone: String?)

            public func overlaps(_ day: DateInterval, civilDay: GoogleDay) -> Bool {
                switch self {
                case .allDay(let start, let end):
                    return start <= civilDay && civilDay < end
                case .timed(let start, let end, _):
                    return start < day.end && (end > day.start || (start == end && start >= day.start))
                }
            }
        }

        public let id: String
        public let title: String
        public let timing: Timing
        public let recurringID: String?
        public let tag: String?
        public let editable: Bool?
        public let location: String?
        public let htmlLink: String?
        public let meetingLink: String?
        public let blocksAvailability: Bool?

        public init(id: String, title: String, timing: Timing, recurringID: String?, tag: String? = nil, editable: Bool? = nil,
                    location: String? = nil, htmlLink: String? = nil, blocksAvailability: Bool? = nil, meetingLink: String? = nil) {
            self.id = id
            self.title = title
            self.timing = timing
            self.recurringID = recurringID
            self.tag = tag
            self.editable = editable
            self.location = location
            self.htmlLink = htmlLink
            self.meetingLink = meetingLink
            self.blocksAvailability = blocksAvailability
        }

        public var version: GoogleMutation.Version {
            .init(id: id, tag: tag, value: .event(.init(title: title, timing: timing)))
        }
    }

    public struct CalendarList: Codable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let accessRole: String
        public let timeZone: String?
        public let cursor: String
        public let color: String?
        public let primary: Bool?
        public let events: [Event]
        public var displayAccount: UUID?
        public var displayAccountName: String?
        public var displayKey: [String] { [displayAccount?.uuidString ?? "legacy", id] }

        /// Tags the calendar with its account. `name` is nil when only one account is shown, so rows don't
        /// repeat the same email under every event.
        public func displayed(account: UUID?, name: String?) -> Self {
            var copy = self
            copy.displayAccount = account
            copy.displayAccountName = name
            return copy
        }

        public static func deduplicated(_ calendars: [Self]) -> [Self] {
            var seen: Set<String> = []
            return calendars.filter { seen.insert($0.id).inserted }
        }

        public init(id: String, title: String, accessRole: String, timeZone: String?, cursor: String, events: [Event], color: String? = nil, primary: Bool? = nil) {
            self.id = id
            self.title = title
            self.accessRole = accessRole
            self.timeZone = timeZone
            self.cursor = cursor
            self.color = color
            self.primary = primary
            self.events = events
        }
    }

    public static let agendaDaysBeforeToday = 7
    public static let agendaDaysAfterToday = 30

    public var agendaCoverage: ClosedRange<GoogleDay>? {
        if let expandedAgendaCoverage { return expandedAgendaCoverage }
        guard let agendaDay,
              let first = agendaDay.adding(days: -Self.agendaDaysBeforeToday),
              let last = agendaDay.adding(days: Self.agendaDaysAfterToday) else { return nil }
        return first...last
    }

    public func containsAgendaDay(_ day: GoogleDay) -> Bool { agendaCoverage?.contains(day) == true }

    public let syncedAt: Date
    public var excludedCollectionIDs: Set<String>?
    public var taskLists: [TaskList] = []
    public var lastFullTaskSync: Date?
    public var taskDetailProjection: Bool?
    public var calendars: [CalendarList] = []
    public var agendaDay: GoogleDay?
    public var expandedAgendaCoverage: ClosedRange<GoogleDay>?
    public var agendaTimeZone: String?

    public init(syncedAt: Date) { self.syncedAt = syncedAt }

    public func excludingContents(of ids: Set<String>) -> Self {
        var snapshot = self
        snapshot.excludedCollectionIDs = (excludedCollectionIDs ?? []).union(ids)
        snapshot.taskLists = taskLists.map { list in
            ids.contains(list.id) ? .init(id: list.id, title: list.title, items: []) : list
        }
        snapshot.calendars = calendars.map { list in
            ids.contains(list.id) ? .init(id: list.id, title: list.title, accessRole: list.accessRole,
                                         timeZone: list.timeZone, cursor: "", events: [], color: list.color, primary: list.primary) : list
        }
        return snapshot
    }
}

/// Packs connected overlap groups independently. Touching intervals can reuse a lane.
public enum CalendarLanes {
    public struct Placement: Equatable, Sendable {
        public let index: Int
        public let lane: Int
        public let laneCount: Int
    }

    public static func firstGap(in window: DateInterval, occupied: [DateInterval], duration: TimeInterval) -> DateInterval? {
        guard duration > 0 else { return nil }
        var cursor = window.start
        for interval in occupied.sorted(by: { $0.start < $1.start }) where interval.end > cursor {
            let boundary = min(window.end, interval.start)
            if boundary.timeIntervalSince(cursor) >= duration { return .init(start: cursor, duration: duration) }
            cursor = max(cursor, interval.end)
            if cursor >= window.end { return nil }
        }
        return window.end.timeIntervalSince(cursor) >= duration ? .init(start: cursor, duration: duration) : nil
    }

    public static func pack(_ intervals: [DateInterval]) -> [Placement] {
        let sorted = intervals.indices.sorted {
            let lhs = intervals[$0], rhs = intervals[$1]
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            if lhs.end != rhs.end { return lhs.end > rhs.end }
            return $0 < $1
        }
        var result: [Placement] = []
        var lanes: [Date] = []
        var group: [(Int, Int)] = []
        func finishGroup() {
            result += group.map { Placement(index: $0.0, lane: $0.1, laneCount: lanes.count) }
            lanes.removeAll(keepingCapacity: true)
            group.removeAll(keepingCapacity: true)
        }
        for index in sorted {
            let interval = intervals[index]
            if let end = lanes.max(), end <= interval.start { finishGroup() }
            let lane = lanes.firstIndex { $0 <= interval.start } ?? lanes.endIndex
            if lane == lanes.endIndex { lanes.append(interval.end) }
            else { lanes[lane] = interval.end }
            group.append((index, lane))
        }
        finishGroup()
        return result
    }
}
