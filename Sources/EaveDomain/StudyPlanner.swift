import Foundation

// Plan My Day: effort estimates, proposed study blocks, the workload outlook and smart focus length (ADR 0014).
//
// Everything here is pure. The clock, calendar, study hours, busy time and focus history are injected, and nothing
// writes to a provider. Proposals become plan blocks only through `DailyPlan.schedule` when the person accepts them.

// MARK: Estimates

/// Focus history condensed for planning: logged focus per item and an effort estimate per Canvas course.
public struct StudyEstimate: Sendable {
    /// The estimate when there is no course history, and for every Google task.
    public static let defaultMinutes = 60
    public static let minimumMinutes = 25
    public static let maximumMinutes = 240

    public enum Basis: Equatable, Sendable {
        /// The average total focus per item in the course, over this many items.
        case course(items: Int)
        case standard
    }

    private var canvasSeconds: [CanvasKey: TimeInterval] = [:]
    private var taskSeconds: [FocusHistoryTask: TimeInterval] = [:]
    /// Focus on tasks whose history row has no connection, matched by link alone.
    private var looseTaskSeconds: [FocusTaskLink: TimeInterval] = [:]
    private var courseAverages: [String: (seconds: TimeInterval, items: Int)] = [:]

    private struct CanvasKey: Hashable {
        let connection: UUID
        let uid: String
    }

    public init() {}

    /// Only focus intervals that recorded active time count.
    public init(_ entries: [FocusHistoryEntry]) {
        var perCourseItem: [String: [CanvasKey: TimeInterval]] = [:]
        for entry in entries where entry.kind == .focus && entry.activeSeconds > 0 {
            if let canvas = entry.canvas {
                let key = CanvasKey(connection: canvas.connection, uid: canvas.uid)
                canvasSeconds[key, default: 0] += entry.activeSeconds
                if let course = Self.courseKey(code: canvas.courseCode, id: canvas.courseID) {
                    perCourseItem[course, default: [:]][key, default: 0] += entry.activeSeconds
                }
            } else if let task = entry.task {
                if task.connection == nil {
                    looseTaskSeconds[task.link, default: 0] += entry.activeSeconds
                } else {
                    taskSeconds[task, default: 0] += entry.activeSeconds
                }
            }
        }
        for (course, items) in perCourseItem where !items.isEmpty {
            courseAverages[course] = (items.values.reduce(0, +) / Double(items.count), items.count)
        }
    }

    /// The key `FocusCourseTotal` uses: the course ID when known, otherwise the code (ADR 0010).
    static func courseKey(code: String?, id: String?) -> String? {
        if let code { return CanvasCourse(code: code, id: id).key }
        return id.map { "course_" + $0 }
    }

    public func focusedSeconds(canvas connection: UUID, uid: String) -> TimeInterval {
        canvasSeconds[CanvasKey(connection: connection, uid: uid)] ?? 0
    }

    public func focusedSeconds(task link: FocusTaskLink, connection: UUID?) -> TimeInterval {
        (taskSeconds[FocusHistoryTask(connection: connection, link: link)] ?? 0) + (looseTaskSeconds[link] ?? 0)
    }

    public func focusedSeconds(_ reference: DailyPlan.TaskReference) -> TimeInterval {
        switch reference.item {
        case .googleTask(let link): focusedSeconds(task: link, connection: reference.connection)
        case .canvas(let uid, _): focusedSeconds(canvas: reference.connection, uid: uid)
        }
    }

    /// The effort estimate for an item in `course` (nil for a Google task), in 5-minute steps.
    public func estimate(courseCode: String?, courseID: String?) -> (minutes: Int, basis: Basis) {
        guard let key = Self.courseKey(code: courseCode, id: courseID), let average = courseAverages[key] else {
            return (Self.defaultMinutes, .standard)
        }
        let minutes = Int((average.seconds / 60 / 5).rounded()) * 5
        return (min(Self.maximumMinutes, max(Self.minimumMinutes, minutes)), .course(items: average.items))
    }
}

// MARK: Proposals

public enum StudyPlanner {
    public static let minimumBlockMinutes = 25
    public static let maximumBlockMinutes = 90
    public static let breakMinutes = 10
    public static let step = 5
    /// At most this many proposals, so the review stays short.
    public static let maximumProposals = 8

    /// Open work in Up next order.
    public struct Item: Equatable, Sendable {
        public let id: String
        public let reference: DailyPlan.TaskReference
        public let title: String
        public let deadline: DueDeadline
        public let estimateMinutes: Int
        public let focusedSeconds: TimeInterval

        public init(id: String, reference: DailyPlan.TaskReference, title: String, deadline: DueDeadline,
                    estimateMinutes: Int, focusedSeconds: TimeInterval) {
            self.id = id
            self.reference = reference
            self.title = title
            self.deadline = deadline
            self.estimateMinutes = estimateMinutes
            self.focusedSeconds = max(0, focusedSeconds)
        }

        /// Work still expected: the estimate less logged focus. Started work keeps one minimum block.
        public var remainingMinutes: Int {
            let left = estimateMinutes - Int(focusedSeconds / 60)
            return focusedSeconds > 0 ? max(StudyPlanner.minimumBlockMinutes, left) : max(0, left)
        }
    }

    public struct Inputs: Sendable {
        public let now: Date
        public let calendar: Calendar
        public let studyHours: StudyHours
        /// Fresh, complete calendar availability for today. Without it nothing is proposed.
        public let availabilityComplete: Bool
        public let busy: [DateInterval]
        public let existing: [DailyPlan.Block]
        public let items: [Item]

        public init(now: Date, calendar: Calendar, studyHours: StudyHours, availabilityComplete: Bool,
                    busy: [DateInterval], existing: [DailyPlan.Block], items: [Item]) {
            self.now = now
            self.calendar = calendar
            self.studyHours = studyHours
            self.availabilityComplete = availabilityComplete
            self.busy = busy
            self.existing = existing
            self.items = items
        }
    }

    public struct Proposal: Equatable, Identifiable, Sendable {
        public let itemID: String
        public let reference: DailyPlan.TaskReference
        public let title: String
        public let interval: DateInterval
        public let reason: String
        public var id: String { itemID + "@" + String(Int(interval.start.timeIntervalSinceReferenceDate)) }
        public var minutes: Int { Int(interval.duration / 60) }
    }

    /// Today's open study time: study hours from now, minus busy time and existing blocks.
    public static func freeWindows(_ inputs: Inputs) -> [DateInterval] {
        guard inputs.availabilityComplete,
              let hours = DailyAvailability.studyHours(at: inputs.now, calendar: inputs.calendar, hours: inputs.studyHours)
        else { return [] }
        // Sessions start on a 5-minute mark, so a proposal reads 10:35 AM rather than 10:31 AM.
        let start = roundedUp(hours.start, minutes: step)
        guard start < hours.end else { return [] }
        return DailyAvailability.gaps(in: .init(start: start, end: hours.end),
                                      busy: inputs.busy + inputs.existing.map(\.interval))
    }

    public static func propose(_ inputs: Inputs) -> [Proposal] {
        var free = freeWindows(inputs)
        guard !free.isEmpty else { return [] }
        let planned = Dictionary(grouping: inputs.existing.filter { $0.interval.end > inputs.now }, by: \.task)
        var proposals: [Proposal] = []
        for item in inputs.items {
            guard proposals.count < maximumProposals,
                  let moment = DueWork.moment(of: item.deadline, calendar: inputs.calendar) else { continue }
            // Overdue work is still worth planning, so it has no cutoff; other work must finish by its deadline.
            let deadline = moment > inputs.now ? moment : Date.distantFuture
            let alreadyPlanned = planned[item.reference, default: []].reduce(0) { total, block in
                total + Int(block.interval.end.timeIntervalSince(max(inputs.now, block.interval.start)) / 60)
            }
            var remaining = item.remainingMinutes - alreadyPlanned
            var placed = false
            // A leftover shorter than a minimum session isn't worth another block once the item has one.
            while remaining > 0, !(placed && remaining < minimumBlockMinutes), proposals.count < maximumProposals {
                let wanted = min(maximumBlockMinutes, max(minimumBlockMinutes, roundUp(remaining)))
                guard let (index, interval) = earliest(wanted, in: free, before: deadline) else { break }
                proposals.append(Proposal(itemID: item.id, reference: item.reference, title: item.title, interval: interval,
                                          reason: reason(for: item, now: inputs.now, calendar: inputs.calendar)))
                remaining -= Int(interval.duration / 60)
                placed = true
                // The rest of the window starts after a short break.
                let rest = interval.end.addingTimeInterval(TimeInterval(breakMinutes * 60))
                let window = free[index]
                free.remove(at: index)
                if window.start < interval.start {
                    free.insert(.init(start: window.start, end: interval.start), at: index)
                }
                if rest < window.end {
                    free.append(.init(start: rest, end: window.end))
                    free.sort { $0.start < $1.start }
                }
            }
        }
        return proposals.sorted { $0.interval.start < $1.interval.start }
    }

    /// A block of up to `minutes` (at least the minimum, in 5-minute steps) ending by `deadline`: the earliest window
    /// that fits the whole length, so short work isn't split, otherwise the earliest window that fits a minimum block.
    private static func earliest(_ minutes: Int, in free: [DateInterval], before deadline: Date) -> (Int, DateInterval)? {
        let fitting = free.enumerated().compactMap { index, window -> (Int, DateInterval, Int)? in
            let end = min(window.end, deadline)
            let available = Int(end.timeIntervalSince(window.start) / 60) / step * step
            return available >= minimumBlockMinutes ? (index, window, available) : nil
        }
        guard let (index, window, available) = fitting.first(where: { $0.2 >= minutes }) ?? fitting.first else { return nil }
        return (index, .init(start: window.start, duration: TimeInterval(min(minutes, available) * 60)))
    }

    /// "Due tomorrow 11:59 PM · No focus yet · About 2 h of work".
    static func reason(for item: Item, now: Date, calendar: Calendar) -> String {
        var parts = [DueWork.duePhrase(item.deadline, now: now, calendar: calendar)]
        if item.focusedSeconds <= 0 { parts.append("No focus yet") }
        parts.append("About \(WorkloadOutlook.hoursText(item.remainingMinutes)) of work")
        return parts.joined(separator: " · ")
    }

    static func roundUp(_ minutes: Int) -> Int { (minutes + step - 1) / step * step }

    static func roundedUp(_ date: Date, minutes: Int) -> Date {
        let seconds = TimeInterval(minutes * 60)
        return Date(timeIntervalSinceReferenceDate: ceil(date.timeIntervalSinceReferenceDate / seconds) * seconds)
    }
}

// MARK: Workload outlook

/// Estimated work due against free study time for each day of Today's week strip (ADR 0014). Approximate.
public struct WorkloadOutlook: Equatable, Sendable {
    /// A shortfall smaller than this is noise and isn't reported.
    public static let tolerance = 15

    public struct Day: Equatable, Identifiable, Sendable {
        public let day: GoogleDay
        public let offset: Int
        public let workMinutes: Int
        /// nil when the day's calendar availability isn't complete.
        public let freeMinutes: Int?
        public var id: GoogleDay { day }
    }

    public struct Shortfall: Equatable, Sendable {
        public let day: GoogleDay
        public let offset: Int
        /// Work due from today through `day`.
        public let workMinutes: Int
        /// Free study time from now through the end of `day`.
        public let freeMinutes: Int

        public init(day: GoogleDay, offset: Int, workMinutes: Int, freeMinutes: Int) {
            self.day = day
            self.offset = offset
            self.workMinutes = workMinutes
            self.freeMinutes = freeMinutes
        }
    }

    public let days: [Day]
    /// The earliest day by which work due exceeds free time, when every day through it is known.
    public let shortfall: Shortfall?

    /// Whether the outlook has anything to say.
    public var isEmpty: Bool { days.allSatisfy { $0.workMinutes == 0 } }

    /// - Parameters:
    ///   - work: open, non-overdue items with their remaining estimated minutes.
    ///   - free: free study minutes per civil day, only for days with complete calendar availability.
    public init(work: [(deadline: DueDeadline, minutes: Int)], free: [GoogleDay: Int], now: Date, calendar: Calendar,
                length: Int = WeekLoad.length) {
        let today = GoogleDay(now, in: calendar.timeZone)
        var minutes: [GoogleDay: Int] = [:]
        for entry in work where entry.minutes > 0 {
            guard let moment = DueWork.moment(of: entry.deadline, calendar: calendar), moment > now else { continue }
            minutes[entry.deadline.day(in: calendar.timeZone), default: 0] += entry.minutes
        }
        days = (0..<length).compactMap { offset in
            today.adding(days: offset).map { Day(day: $0, offset: offset, workMinutes: minutes[$0] ?? 0, freeMinutes: free[$0]) }
        }
        var work = 0, available = 0
        var found: Shortfall?
        for day in days {
            guard let free = day.freeMinutes else { break }
            work += day.workMinutes
            available += free
            if day.workMinutes > 0, work - available >= Self.tolerance {
                found = Shortfall(day: day.day, offset: day.offset, workMinutes: work, freeMinutes: available)
                break
            }
        }
        shortfall = found
    }

    /// Free study minutes on the day containing `date`: study hours (from `now` today) minus busy time. Planned study
    /// blocks aren't subtracted, because they are time spent on the same work.
    public static func freeMinutes(on date: Date, now: Date, calendar: Calendar, hours: StudyHours,
                                   busy: [DateInterval]) -> Int {
        guard let start = calendar.dateInterval(of: .day, for: date)?.start else { return 0 }
        let from = max(start, now)
        guard calendar.isDate(from, inSameDayAs: date),
              let window = DailyAvailability.studyHours(at: from, calendar: calendar, hours: hours) else { return 0 }
        return Int(DailyAvailability.gaps(in: window, busy: busy).reduce(0) { $0 + $1.duration } / 60)
    }

    /// "About 9 h of work due by Thu, 5 h free — start today."
    public static func line(_ shortfall: Shortfall, calendar: Calendar) -> String {
        let work = hoursText(shortfall.workMinutes), free = hoursText(shortfall.freeMinutes)
        switch shortfall.offset {
        case 0: return "About \(work) of work due today, \(free) free — start now."
        case 1: return "About \(work) of work due by tomorrow, \(free) free — start today."
        default:
            var style = Date.FormatStyle().weekday(.abbreviated)
            style.timeZone = calendar.timeZone
            if let locale = calendar.locale { style.locale = locale }
            let name = shortfall.day.start(in: calendar)?.formatted(style) ?? shortfall.day.rawValue
            return "About \(work) of work due by \(name), \(free) free — start today."
        }
    }

    /// "45 min", "1 h", "1.5 h", "9 h": minutes under an hour, otherwise hours to the nearest half.
    public static func hoursText(_ minutes: Int) -> String {
        let minutes = max(0, minutes)
        if minutes < 60 { return "\(minutes) min" }
        let halves = Int((Double(minutes) / 30).rounded())
        return halves % 2 == 0 ? "\(halves / 2) h" : "\(halves / 2).5 h"
    }
}

// MARK: Smart focus length

public enum FocusLength {
    public static let minimumMinutes = 15

    public struct Suggestion: Equatable, Sendable {
        public let minutes: Int
        /// The event the length was fitted before, when it was shortened.
        public let before: (title: String, start: Date)?

        public init(minutes: Int, before: (title: String, start: Date)?) {
            self.minutes = minutes
            self.before = before
        }

        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.minutes == rhs.minutes && lhs.before?.title == rhs.before?.title && lhs.before?.start == rhs.before?.start
        }

        /// "45 min fits before 3:00 PM Lecture", or nil when the Settings length is used.
        public func note(calendar: Calendar) -> String? {
            guard let before else { return nil }
            var style = Date.FormatStyle(date: .omitted, time: .shortened)
            style.timeZone = calendar.timeZone
            if let locale = calendar.locale { style.locale = locale }
            let title = before.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(minutes) min fits before \(before.start.formatted(style))" + (title.isEmpty ? "" : " \(title)")
        }
    }

    /// A focus length that ends before the next event: the time left rounded down to 5 minutes, capped by the
    /// Settings length and at least 15 minutes. Without a nearer event, or with under 15 minutes, the Settings length.
    public static func suggest(now: Date, settingMinutes: Int, next: (title: String, start: Date)?) -> Suggestion {
        let setting = max(1, settingMinutes)
        guard let next, next.start > now else { return Suggestion(minutes: setting, before: nil) }
        let fits = Int(next.start.timeIntervalSince(now) / 60) / 5 * 5
        guard fits < setting, fits >= minimumMinutes else { return Suggestion(minutes: setting, before: nil) }
        return Suggestion(minutes: fits, before: next)
    }
}
