import Foundation

public struct DailyPlan: Codable, Equatable, Sendable {
    /// What a plan entry points at: a Google task, or a Canvas item (ADR 0014). Plans are local and the reference
    /// is read-only, so a Canvas reference never writes to Canvas.
    public struct TaskReference: Codable, Hashable, Sendable {
        public enum Item: Sendable {
            case googleTask(FocusTaskLink)
            /// A Canvas item by feed UID. The course ID is display metadata and is ignored for equality.
            case canvas(uid: String, courseID: String?)
        }

        public let connection: UUID
        public let item: Item

        public init(connection: UUID, link: FocusTaskLink) {
            self.connection = connection
            item = .googleTask(link)
        }

        public init(connection: UUID, canvasUID uid: String, courseID: String? = nil) {
            self.connection = connection
            item = .canvas(uid: uid, courseID: courseID)
        }

        /// The Google task link, or nil for a Canvas item.
        public var link: FocusTaskLink? {
            if case .googleTask(let link) = item { return link }
            return nil
        }

        /// The Canvas UID, or nil for a Google task.
        public var canvasUID: String? {
            if case .canvas(let uid, _) = item { return uid }
            return nil
        }

        public var courseID: String? {
            if case .canvas(_, let courseID) = item { return courseID }
            return nil
        }

        var isValid: Bool {
            switch item {
            case .googleTask(let link): !link.listID.isEmpty && !link.taskID.isEmpty
            case .canvas(let uid, _): !uid.isEmpty
            }
        }

        public static func == (lhs: Self, rhs: Self) -> Bool {
            guard lhs.connection == rhs.connection else { return false }
            switch (lhs.item, rhs.item) {
            case (.googleTask(let left), .googleTask(let right)): return left == right
            case (.canvas(let left, _), .canvas(let right, _)): return left == right
            default: return false
            }
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(connection)
            switch item {
            case .googleTask(let link):
                hasher.combine(0)
                hasher.combine(link)
            case .canvas(let uid, _):
                hasher.combine(1)
                hasher.combine(uid)
            }
        }

        // A Google reference keeps the 2.4 encoding (`connection`, `link`) so saved plans decode unchanged and older
        // builds still read Google blocks. A Canvas reference encodes `canvas: { uid, courseID }`.
        private enum CodingKeys: String, CodingKey { case connection, link, canvas }
        private struct CanvasFields: Codable {
            let uid: String
            let courseID: String?
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            connection = try container.decode(UUID.self, forKey: .connection)
            if let link = try container.decodeIfPresent(FocusTaskLink.self, forKey: .link) {
                item = .googleTask(link)
            } else {
                let fields = try container.decode(CanvasFields.self, forKey: .canvas)
                item = .canvas(uid: fields.uid, courseID: fields.courseID)
            }
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(connection, forKey: .connection)
            switch item {
            case .googleTask(let link): try container.encode(link, forKey: .link)
            case .canvas(let uid, let courseID):
                try container.encode(CanvasFields(uid: uid, courseID: courseID), forKey: .canvas)
            }
        }
    }

    public struct Block: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let task: TaskReference
        public let interval: DateInterval

        public init(id: UUID = UUID(), task: TaskReference, interval: DateInterval) {
            self.id = id
            self.task = task
            self.interval = interval
        }
    }

    public private(set) var priorities: [TaskReference] = []
    public private(set) var blocks: [Block] = []

    public init() {}

    public mutating func addPriority(_ task: TaskReference) {
        guard priorities.count < 3, !priorities.contains(task) else { return }
        priorities.append(task)
    }

    public mutating func removePriority(_ task: TaskReference) {
        priorities.removeAll { $0 == task }
    }

    public mutating func movePriority(_ task: TaskReference, by offset: Int) {
        guard let index = priorities.firstIndex(of: task) else { return }
        let (destination, overflow) = index.addingReportingOverflow(offset)
        guard !overflow, priorities.indices.contains(destination) else { return }
        priorities.remove(at: index)
        priorities.insert(task, at: destination)
    }

    @discardableResult
    public mutating func schedule(_ block: Block, within window: DateInterval, busy: [DateInterval]) -> Bool {
        guard block.interval.duration >= 15 * 60,
              window.start <= block.interval.start, block.interval.end <= window.end,
              !blocks.contains(where: { $0.id == block.id }),
              !(busy + blocks.map(\.interval)).contains(where: { DailyAvailability.overlaps($0, block.interval) })
        else { return false }
        blocks.append(block)
        return true
    }

    public mutating func removeBlock(_ id: UUID) {
        blocks.removeAll { $0.id == id }
    }

    var isValid: Bool {
        priorities.count <= 3 && Set(priorities).count == priorities.count
            && Set(blocks.map(\.id)).count == blocks.count
            && (priorities + blocks.map(\.task)).allSatisfy(\.isValid)
            && blocks.allSatisfy { $0.interval.start.timeIntervalSinceReferenceDate.isFinite
                && $0.interval.end.timeIntervalSinceReferenceDate.isFinite && $0.interval.duration >= 900 }
    }

    public static func carryover(in plans: [String: Self], before day: GoogleDay,
                                 unfinished: Set<TaskReference>) -> [TaskReference] {
        guard let previous = plans.keys.filter({ $0 < day.rawValue }).max()
        else { return [] }
        return plans[previous]?.priorities.filter(unfinished.contains) ?? []
    }
}

/// The local window in which Today offers study time, in minutes after local midnight.
public struct StudyHours: Codable, Equatable, Sendable {
    public static let standard = Self(uncheckedStart: 8 * 60, end: 22 * 60)
    public static let step = 30
    public static let minimumLength = 60

    public let startMinute: Int
    public let endMinute: Int

    /// Returns nil unless both ends fall on a 30-minute step within the day and the window is at least an hour long.
    public init?(startMinute: Int, endMinute: Int) {
        let candidate = Self(uncheckedStart: startMinute, end: endMinute)
        guard candidate.isValid else { return nil }
        self = candidate
    }

    private init(uncheckedStart: Int, end: Int) {
        startMinute = uncheckedStart
        endMinute = end
    }

    public var isValid: Bool {
        (0...(24 * 60)).contains(startMinute) && (0...(24 * 60)).contains(endMinute)
            && startMinute % Self.step == 0 && endMinute % Self.step == 0
            && endMinute - startMinute >= Self.minimumLength
    }

    public func start(on now: Date, calendar: Calendar) -> Date? { date(minute: startMinute, on: now, calendar: calendar) }
    public func end(on now: Date, calendar: Calendar) -> Date? { date(minute: endMinute, on: now, calendar: calendar) }

    func date(minute: Int, on now: Date, calendar: Calendar) -> Date? {
        let midnight = calendar.startOfDay(for: now)
        if minute == 24 * 60 { return calendar.date(byAdding: .day, value: 1, to: midnight) }
        return calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: midnight)
    }
}

public enum DailyAvailability {
    public static func studyHours(at now: Date, calendar: Calendar, hours: StudyHours = .standard) -> DateInterval? {
        guard hours.isValid, let morning = hours.date(minute: hours.startMinute, on: now, calendar: calendar),
              let evening = hours.date(minute: hours.endMinute, on: now, calendar: calendar) else { return nil }
        let start = max(morning, now)
        return start < evening ? DateInterval(start: start, end: evening) : nil
    }

    public static func busy(events: [GoogleSnapshot.Event], day: DateInterval, civilDay: GoogleDay) -> [DateInterval] {
        events.compactMap { event in
            guard event.blocksAvailability != false, event.timing.overlaps(day, civilDay: civilDay) else { return nil }
            switch event.timing {
            case .allDay: return day
            case .timed(let start, let end, _): return start < end ? DateInterval(start: start, end: end) : nil
            }
        }
    }

    public static func overlaps(_ lhs: DateInterval, _ rhs: DateInterval) -> Bool {
        lhs.start < rhs.end && rhs.start < lhs.end
    }

    public static func gaps(in window: DateInterval, busy: [DateInterval]) -> [DateInterval] {
        var cursor = window.start
        var gaps: [DateInterval] = []
        for interval in busy.sorted(by: { $0.start < $1.start }) where overlaps(interval, window) {
            let start = min(interval.start, window.end)
            if cursor < start { gaps.append(.init(start: cursor, end: start)) }
            cursor = max(cursor, interval.end)
        }
        if cursor < window.end { gaps.append(.init(start: cursor, end: window.end)) }
        return gaps
    }
}
