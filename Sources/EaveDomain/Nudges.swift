import CryptoKit
import Foundation

// Deadline nudges (ADR 0010). Pure planning: the caller injects the clock, calendar, candidates and logs.

/// A daily window during which nudges wait, in minutes after local midnight. It may wrap past midnight.
public struct QuietHours: Codable, Equatable, Sendable {
    public let startMinute: Int
    public let endMinute: Int

    public init?(startMinute: Int, endMinute: Int) {
        guard (0..<1440).contains(startMinute), (0..<1440).contains(endMinute), startMinute % 15 == 0,
              endMinute % 15 == 0 else { return nil }
        self.startMinute = startMinute
        self.endMinute = endMinute
    }

    /// The default: outside study hours.
    public init(outside hours: StudyHours) {
        startMinute = hours.endMinute % 1440
        endMinute = hours.startMinute % 1440
    }

    var isValid: Bool { Self(startMinute: startMinute, endMinute: endMinute) != nil }

    /// The start of the quiet period containing `date`, if `date` falls inside quiet hours.
    public func start(ifQuietAt date: Date, calendar: Calendar) -> Date? {
        guard end(ifQuietAt: date, calendar: calendar) != nil else { return nil }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let midnight = calendar.startOfDay(for: date)
        // A period that wraps past midnight began the previous evening when `date` is before its end.
        let day = startMinute > endMinute && minute < endMinute
            ? calendar.date(byAdding: .day, value: -1, to: midnight) ?? midnight : midnight
        return calendar.date(bySettingHour: startMinute / 60, minute: startMinute % 60, second: 0, of: day)
    }

    /// The end of quiet hours if `date` falls inside them, otherwise nil.
    public func end(ifQuietAt date: Date, calendar: Calendar) -> Date? {
        guard startMinute != endMinute else { return nil }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let quiet = startMinute < endMinute
            ? (startMinute..<endMinute).contains(minute)
            : minute >= startMinute || minute < endMinute
        guard quiet else { return nil }
        let midnight = calendar.startOfDay(for: date)
        let day = minute < endMinute ? midnight : calendar.date(byAdding: .day, value: 1, to: midnight) ?? midnight
        return calendar.date(bySettingHour: endMinute / 60, minute: endMinute % 60, second: 0, of: day)
    }
}

/// Nudge preferences in the productivity snapshot (absent before 2.3).
public struct NudgeSettings: Codable, Equatable, Sendable {
    public static let leadChoices = [60, 180, 360, 720, 1440, 2880]
    public static let finalReminderLead: TimeInterval = 3 * 3600
    public static let capRange = 1...12

    public var headsUp = true
    public var leadMinutes = 1440
    public var finalReminder = false
    public var morningSummary = true
    public var morningMinute = 8 * 60 + 30
    public var studyGapNotch = true
    public var studyGapNotification = false
    public var dailyCap = 4
    /// nil follows study hours: quiet outside them.
    public var customQuietHours: QuietHours?
    public var showsTitles = true
    /// The civil day (yyyy-MM-dd) on which nudges are paused.
    public var pausedDay: String?

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case headsUp, leadMinutes, finalReminder, morningSummary, morningMinute, studyGapNotch, studyGapNotification
        case dailyCap, customQuietHours, showsTitles, pausedDay
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self()
        headsUp = try c.decodeIfPresent(Bool.self, forKey: .headsUp) ?? defaults.headsUp
        leadMinutes = try c.decodeIfPresent(Int.self, forKey: .leadMinutes) ?? defaults.leadMinutes
        finalReminder = try c.decodeIfPresent(Bool.self, forKey: .finalReminder) ?? defaults.finalReminder
        morningSummary = try c.decodeIfPresent(Bool.self, forKey: .morningSummary) ?? defaults.morningSummary
        morningMinute = try c.decodeIfPresent(Int.self, forKey: .morningMinute) ?? defaults.morningMinute
        studyGapNotch = try c.decodeIfPresent(Bool.self, forKey: .studyGapNotch) ?? defaults.studyGapNotch
        studyGapNotification = try c.decodeIfPresent(Bool.self, forKey: .studyGapNotification) ?? defaults.studyGapNotification
        dailyCap = try c.decodeIfPresent(Int.self, forKey: .dailyCap) ?? defaults.dailyCap
        customQuietHours = try c.decodeIfPresent(QuietHours.self, forKey: .customQuietHours)
        showsTitles = try c.decodeIfPresent(Bool.self, forKey: .showsTitles) ?? defaults.showsTitles
        pausedDay = try c.decodeIfPresent(String.self, forKey: .pausedDay)
    }

    public func quietHours(study: StudyHours) -> QuietHours { customQuietHours ?? QuietHours(outside: study) }

    public func isPaused(on day: GoogleDay) -> Bool { pausedDay == day.rawValue }

    public var isValid: Bool {
        (5...10_080).contains(leadMinutes) && (0..<1440).contains(morningMinute) && Self.capRange.contains(dailyCap)
            && (customQuietHours?.isValid ?? true) && (pausedDay.map { GoogleDay($0) != nil } ?? true)
    }
}

/// A local reference to the item behind a nudge. Never shown in notification content.
public struct NudgeReference: Codable, Hashable, Sendable {
    public enum Source: String, Codable, Sendable { case googleTask, canvas }

    public let source: Source
    /// The Google Tasks or Canvas connection UUID.
    public let connection: String?
    /// Google: "listID/taskID". Canvas: the item UID.
    public let itemID: String

    public init(source: Source, connection: String?, itemID: String) {
        self.source = source
        self.connection = connection
        self.itemID = itemID
    }
}

/// An open item that may be nudged.
public struct NudgeItem: Equatable, Sendable {
    public let reference: NudgeReference
    public let title: String
    /// The course label, for Canvas items.
    public let course: String?
    public let deadline: DueDeadline
    public let focusLogged: Bool

    public init(reference: NudgeReference, title: String, course: String? = nil, deadline: DueDeadline, focusLogged: Bool) {
        self.reference = reference
        self.title = title
        self.course = course
        self.deadline = deadline
        self.focusLogged = focusLogged
    }
}

/// The morning summary's agenda for one day, supplied by the caller from calendar data.
public struct MorningAgenda: Equatable, Sendable {
    public let day: GoogleDay
    public let firstEventBeforeNoon: Date?
    /// Open study minutes that day, when calendar coverage is complete.
    public let freeStudyMinutes: Int?

    public init(day: GoogleDay, firstEventBeforeNoon: Date?, freeStudyMinutes: Int?) {
        self.day = day
        self.firstEventBeforeNoon = firstEventBeforeNoon
        self.freeStudyMinutes = freeStudyMinutes
    }
}

public struct PlannedNudge: Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case headsUp, finalReminder, morningSummary, studyGap }

    /// Which notification actions apply.
    public enum Category: String, Codable, Sendable {
        /// One Canvas item: Start focus, Open, Mark Done.
        case canvasItem
        /// One Google task: Start focus, Open.
        case task
        /// Several items or a summary: Open Today.
        case summary
    }

    public let identifier: String
    public let kind: Kind
    public let category: Category
    public let fireDate: Date
    public let title: String
    public let body: String
    public let references: [NudgeReference]
    /// For a coalesced heads-up, the identities it covers. Empty otherwise.
    public let members: [String]

    public init(identifier: String, kind: Kind, category: Category, fireDate: Date, title: String, body: String,
                references: [NudgeReference], members: [String] = []) {
        self.identifier = identifier
        self.kind = kind
        self.category = category
        self.fireDate = fireDate
        self.title = title
        self.body = body
        self.references = references
        self.members = members
    }
}

public struct NudgeInputs: Sendable {
    public var now: Date
    public var calendar: Calendar
    public var settings: NudgeSettings
    public var studyHours: StudyHours
    public var items: [NudgeItem]
    public var morning: [MorningAgenda]
    /// Open study windows still ahead today, for the optional study-gap notification.
    public var studyWindows: [DateInterval]
    /// The end of the running focus interval, when one is running.
    public var focusRunningUntil: Date?
    /// Identifiers already delivered, with their delivery times. These count toward the daily cap.
    public var delivered: [String: Date]
    /// Heads-up identities already delivered inside a coalesced notification. They don't count toward the cap.
    public var covered: Set<String>
    /// Pending request slots available to nudges.
    public var budget: Int

    public init(now: Date, calendar: Calendar, settings: NudgeSettings = .init(), studyHours: StudyHours = .standard,
                items: [NudgeItem] = [], morning: [MorningAgenda] = [], studyWindows: [DateInterval] = [],
                focusRunningUntil: Date? = nil, delivered: [String: Date] = [:], covered: Set<String> = [],
                budget: Int = 40) {
        self.now = now
        self.calendar = calendar
        self.settings = settings
        self.studyHours = studyHours
        self.items = items
        self.morning = morning
        self.studyWindows = studyWindows
        self.focusRunningUntil = focusRunningUntil
        self.delivered = delivered
        self.covered = covered
        self.budget = budget
    }
}

public enum NudgePlanner {
    public static let horizon: TimeInterval = 7 * 86_400
    public static let coalescingWindow: TimeInterval = 15 * 60
    /// How long before quiet hours begin a deadline nudge moves to (ADR 0010).
    public static let beforeQuiet: TimeInterval = 30 * 60
    /// Total pending requests macOS keeps per app.
    public static let systemLimit = 64
    /// Slots kept for focus alerts: the longest Pomodoro chain (12 rounds of focus and break).
    public static let focusReserve = 24

    /// Nudge slots left after focus alerts, which always take priority (ADR 0010).
    public static func budget(pendingNonNudge: Int) -> Int {
        max(0, systemLimit - max(focusReserve, pendingNonNudge + 4))
    }

    /// A deterministic identity from the kind and the fields that define it.
    public static func identifier(_ kind: PlannedNudge.Kind, _ parts: [String]) -> String {
        let digest = SHA256.hash(data: Data(([kind.rawValue] + parts).joined(separator: "\u{1F}").utf8))
        return "eave.nudge.\(kind.rawValue)." + digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    public static func identifier(for item: NudgeItem, kind: PlannedNudge.Kind, leadMinutes: Int) -> String {
        let deadline: String = switch item.deadline {
        case .day(let day): "day:" + day.rawValue
        case .instant(let date): "at:" + String(Int(date.timeIntervalSince1970))
        }
        return identifier(kind, [item.reference.source.rawValue, item.reference.connection ?? "", item.reference.itemID,
                                 deadline, String(leadMinutes)])
    }

    private struct Draft {
        let identifier: String
        let kind: PlannedNudge.Kind
        var fire: Date
        let deadline: Date?
        let items: [NudgeItem]
        let summary: (title: String, body: String)?
        var members: [String] = []
    }

    /// The complete desired set within the horizon, soonest first.
    public static func plan(_ inputs: NudgeInputs) -> [PlannedNudge] {
        let calendar = inputs.calendar
        let now = inputs.now
        let settings = inputs.settings
        guard settings.isValid else { return [] }
        let quiet = settings.quietHours(study: inputs.studyHours)
        let end = now.addingTimeInterval(horizon)
        var drafts: [Draft] = []

        for item in inputs.items {
            guard let moment = DueWork.moment(of: item.deadline, calendar: calendar), moment > now else { continue }
            if settings.headsUp {
                let ideal = moment.addingTimeInterval(-TimeInterval(settings.leadMinutes * 60))
                drafts.append(Draft(identifier: identifier(for: item, kind: .headsUp, leadMinutes: settings.leadMinutes),
                                    kind: .headsUp, fire: ideal, deadline: moment, items: [item], summary: nil))
            }
            if settings.finalReminder, case .instant = item.deadline {
                let lead = Int(NudgeSettings.finalReminderLead / 60)
                drafts.append(Draft(identifier: identifier(for: item, kind: .finalReminder, leadMinutes: lead),
                                    kind: .finalReminder, fire: moment.addingTimeInterval(-NudgeSettings.finalReminderLead),
                                    deadline: moment, items: [item], summary: nil))
            }
        }

        if settings.morningSummary, let summary = morningDraft(inputs) { drafts.append(summary) }

        if settings.studyGapNotification {
            for window in inputs.studyWindows where window.start > now && window.duration >= 30 * 60 {
                let candidates = inputs.items.filter { item in
                    guard let moment = DueWork.moment(of: item.deadline, calendar: calendar) else { return false }
                    return moment > window.start && moment <= window.start.addingTimeInterval(72 * 3600)
                }.sorted { DueWork.precedes(($0.deadline, $0.title), ($1.deadline, $1.title), in: calendar.timeZone) }
                guard let first = candidates.first, GoogleDay(window.start, in: calendar.timeZone) == GoogleDay(now, in: calendar.timeZone)
                else { continue }
                let id = identifier(.studyGap, [String(Int(window.start.timeIntervalSince1970)), first.reference.itemID])
                drafts.append(Draft(identifier: id, kind: .studyGap, fire: window.start,
                                    deadline: DueWork.moment(of: first.deadline, calendar: calendar), items: [first], summary: nil))
            }
        }

        // Lateness, pause, quiet hours and focus (ADR 0010, in that order).
        let pausedUntil: Date? = settings.isPaused(on: GoogleDay(now, in: calendar.timeZone))
            ? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) : nil
        drafts = drafts.compactMap { draft in
            guard inputs.delivered[draft.identifier] == nil, !inputs.covered.contains(draft.identifier) else { return nil }
            var draft = draft
            if draft.fire <= now {
                guard isStillUseful(draft, now: now) else { return nil }
                draft.fire = now
            }
            if let pausedUntil, draft.fire < pausedUntil {
                guard draft.kind != .morningSummary, draft.kind != .studyGap else { return nil }
                draft.fire = pausedUntil
            }
            let focusEnd = inputs.focusRunningUntil.flatMap { $0 > now ? $0 : nil }
            if let focusEnd, draft.fire < focusEnd { draft.fire = focusEnd }
            if let quietStart = quiet.start(ifQuietAt: draft.fire, calendar: calendar),
               let quietEnd = quiet.end(ifQuietAt: draft.fire, calendar: calendar) {
                guard draft.kind != .morningSummary, draft.kind != .studyGap else { return nil }
                // Move earlier, to 30 minutes before quiet hours begin, unless that has passed or falls inside a
                // pause or running focus; then wait for quiet hours to end (ADR 0010).
                let earlier = quietStart.addingTimeInterval(-beforeQuiet)
                let floor = [now, pausedUntil, focusEnd].compactMap { $0 }.max() ?? now
                let earlierIsOpen = earlier > now && earlier >= floor && quiet.end(ifQuietAt: earlier, calendar: calendar) == nil
                draft.fire = earlierIsOpen ? earlier : quietEnd
                if let focusEnd, draft.fire < focusEnd { draft.fire = focusEnd }
            }
            if let deadline = draft.deadline, draft.fire >= deadline { return nil }
            guard draft.fire <= end else { return nil }
            return draft
        }

        // Coalesce heads-ups firing within 15 minutes of each other.
        let ordered = drafts.sorted { $0.fire == $1.fire ? $0.identifier < $1.identifier : $0.fire < $1.fire }
        var merged: [Draft] = []
        var index = 0
        while index < ordered.count {
            let first = ordered[index]
            guard first.kind == .headsUp else { merged.append(first); index += 1; continue }
            var group = [first]
            var next = index + 1
            while next < ordered.count, ordered[next].fire.timeIntervalSince(first.fire) < coalescingWindow {
                if ordered[next].kind == .headsUp { group.append(ordered[next]) }
                next += 1
            }
            if group.count == 1 {
                merged.append(first)
            } else {
                let ids = group.map(\.identifier).sorted()
                let id = identifier(.headsUp, ["group"] + ids)
                if inputs.delivered[id] == nil {
                    merged.append(Draft(identifier: id, kind: .headsUp, fire: first.fire, deadline: group.compactMap(\.deadline).min(),
                                        items: group.flatMap(\.items), summary: nil, members: ids))
                }
            }
            // Keep non-heads-ups inside the window.
            merged += ordered[(index + 1)..<next].filter { $0.kind != .headsUp }
            index = next
        }
        merged.sort { $0.fire == $1.fire ? $0.identifier < $1.identifier : $0.fire < $1.fire }

        // Daily cap, counting deliveries already logged that day.
        var perDay: [GoogleDay: Int] = [:]
        for date in inputs.delivered.values { perDay[GoogleDay(date, in: calendar.timeZone), default: 0] += 1 }
        let capped = merged.filter { draft in
            let day = GoogleDay(draft.fire, in: calendar.timeZone)
            guard perDay[day, default: 0] < settings.dailyCap else { return false }
            perDay[day, default: 0] += 1
            return true
        }

        return capped.prefix(max(0, inputs.budget)).map { render($0, inputs: inputs) }
    }

    private static func isStillUseful(_ draft: Draft, now: Date) -> Bool {
        switch draft.kind {
        case .headsUp: return (draft.deadline?.timeIntervalSince(now) ?? 0) >= 3600
        case .finalReminder: return (draft.deadline?.timeIntervalSince(now) ?? 0) >= 1800
        case .morningSummary: return now.timeIntervalSince(draft.fire) <= 3600
        case .studyGap: return false
        }
    }

    private static func morningDraft(_ inputs: NudgeInputs) -> Draft? {
        let calendar = inputs.calendar
        let minute = inputs.settings.morningMinute
        let today = calendar.startOfDay(for: inputs.now)
        for offset in 0...1 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  let fire = calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day) else { continue }
            // Today's summary stays eligible for an hour after its time; otherwise use tomorrow's.
            guard inputs.now.timeIntervalSince(fire) <= 3600 else { continue }
            let civil = GoogleDay(fire, in: calendar.timeZone)
            let agenda = inputs.morning.first { $0.day == civil }
            let due = inputs.items.count { item in
                guard let moment = DueWork.moment(of: item.deadline, calendar: calendar) else { return false }
                return moment > fire && moment <= fire.addingTimeInterval(48 * 3600)
            }
            guard let text = NudgeText.morning(due: due, firstEvent: agenda?.firstEventBeforeNoon,
                                              freeMinutes: agenda?.freeStudyMinutes, calendar: calendar) else { return nil }
            return Draft(identifier: identifier(.morningSummary, [civil.rawValue]), kind: .morningSummary, fire: fire,
                         deadline: nil, items: [], summary: text)
        }
        return nil
    }

    private static func render(_ draft: Draft, inputs: NudgeInputs) -> PlannedNudge {
        let titles = inputs.settings.showsTitles
        let calendar = inputs.calendar
        let text: (title: String, body: String)
        let category: PlannedNudge.Category
        switch draft.kind {
        case .morningSummary:
            text = draft.summary ?? ("Today", "")
            category = .summary
        case .headsUp where draft.items.count > 1:
            text = NudgeText.coalesced(draft.items, at: draft.fire, calendar: calendar, showsTitles: titles)
            category = .summary
        case .headsUp, .finalReminder, .studyGap:
            let item = draft.items[0]
            text = NudgeText.single(item, kind: draft.kind, at: draft.fire, calendar: calendar, showsTitles: titles)
            category = item.reference.source == .canvas ? .canvasItem : .task
        }
        return PlannedNudge(identifier: draft.identifier, kind: draft.kind, category: category, fireDate: draft.fire,
                            title: text.title, body: text.body, references: draft.items.map(\.reference), members: draft.members)
    }
}

// MARK: Text

public enum NudgeText {
    private static let unsafe = try! NSRegularExpression(
        pattern: #"(?i)\b(?:https?|webcals?)://\S+|\bwww\.\S+|[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}|user_[A-Za-z0-9]{8,}"#)

    /// A title fit for notification content: no URLs, emails or token-shaped text, at most 80 characters.
    public static func sanitize(_ title: String) -> String {
        let range = NSRange(title.startIndex..., in: title)
        let stripped = unsafe.stringByReplacingMatches(in: title, range: range, withTemplate: "")
        let collapsed = stripped.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let trimmed = collapsed.trimmingCharacters(in: CharacterSet(charactersIn: " ·-–—:,"))
        let result = trimmed.isEmpty ? "Untitled" : trimmed
        return result.count > 80 ? String(result.prefix(79)) + "…" : result
    }

    static func time(_ date: Date, calendar: Calendar) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = calendar.timeZone
        if let locale = calendar.locale { style.locale = locale }
        return date.formatted(style)
    }

    /// "today", "tomorrow at 11:59 PM", "on Friday": relative to the fire time.
    public static func due(_ deadline: DueDeadline, at fire: Date, calendar: Calendar) -> String {
        let zone = calendar.timeZone
        let fireDay = GoogleDay(fire, in: zone)
        let day = deadline.day(in: zone)
        let when: String
        if day == fireDay { when = "today" }
        else if day == fireDay.adding(days: 1) { when = "tomorrow" }
        else {
            var style = Date.FormatStyle().weekday(.wide)
            style.timeZone = zone
            if let locale = calendar.locale { style.locale = locale }
            let date = day.start(in: calendar)?.addingTimeInterval(12 * 3600) ?? fire
            when = "on " + date.formatted(style)
        }
        if case .instant(let date) = deadline { return "\(when) at \(time(date, calendar: calendar))" }
        return when
    }

    private static func label(_ item: NudgeItem) -> String {
        let title = sanitize(item.title)
        guard let course = item.course.map(sanitize), course != "Untitled" else { return title }
        return "\(title) · \(course)"
    }

    private static func noun(_ item: NudgeItem) -> String {
        item.reference.source == .canvas ? "A Canvas assignment" : "A task"
    }

    static func single(_ item: NudgeItem, kind: PlannedNudge.Kind, at fire: Date, calendar: Calendar,
                       showsTitles: Bool) -> (title: String, body: String) {
        let subject = showsTitles ? label(item) : noun(item)
        let when = due(item.deadline, at: fire, calendar: calendar)
        let focus = item.focusLogged ? "" : " No focus logged yet."
        switch kind {
        case .finalReminder:
            return ("Due in 3 hours", "\(subject) is due \(when)." + focus)
        case .studyGap:
            return ("Study window open", showsTitles ? "Up next: \(subject) · due \(when)."
                    : "You have open study time and something due \(when).")
        default:
            let day = when.hasPrefix("today") ? "Due today" : when.hasPrefix("tomorrow") ? "Due tomorrow" : "Coming up"
            return (day, "\(subject) is due \(when)." + focus)
        }
    }

    static func coalesced(_ items: [NudgeItem], at fire: Date, calendar: Calendar,
                          showsTitles: Bool) -> (title: String, body: String) {
        let zone = calendar.timeZone
        let noun = items.allSatisfy { $0.reference.source == .canvas } ? "assignments"
            : items.allSatisfy { $0.reference.source == .googleTask } ? "tasks" : "deadlines"
        let days = Set(items.map { $0.deadline.day(in: zone) })
        let fireDay = GoogleDay(fire, in: zone)
        let title: String
        if days.count == 1, let day = days.first {
            let when = day == fireDay ? "today" : day == fireDay.adding(days: 1) ? "tomorrow"
                : due(.day(day), at: fire, calendar: calendar)
            title = "\(items.count) \(noun) due \(when)"
        } else {
            title = "\(items.count) \(noun) coming up"
        }
        guard showsTitles else { return (title, "Open Eave to see them.") }
        let names = items.prefix(3).map { sanitize($0.title) }
        let rest = items.count - names.count
        let list = rest > 0 ? names.joined(separator: ", ") + " and \(rest) more"
            : names.count <= 2 ? names.joined(separator: " and ")
            : names.dropLast().joined(separator: ", ") + " and " + names.last!
        return (title, list + ".")
    }

    /// nil when there is nothing to report: no deadline in 48 h and no event before noon.
    public static func morning(due: Int, firstEvent: Date?, freeMinutes: Int?, calendar: Calendar) -> (title: String, body: String)? {
        guard due > 0 || firstEvent != nil else { return nil }
        var parts: [String] = []
        if due > 0 { parts.append("\(due) due in the next 2 days") }
        if let firstEvent { parts.append("first event \(time(firstEvent, calendar: calendar))") }
        if let freeMinutes, freeMinutes >= 30 {
            let hours = freeMinutes / 60, rest = freeMinutes % 60
            let free = hours == 0 ? "\(rest) min" : rest >= 30 ? "\(hours).5 h" : "\(hours) h"
            parts.append("\(free) free for study")
        }
        return ("Good morning", parts.joined(separator: " · ") + ".")
    }

    /// A test nudge that names no item.
    public static let test = (title: "Eave test nudge", body: "Deadline nudges are working.")
}

// MARK: Notch study-gap suggestion

public enum StudyGapSuggestion {
    public static let minimumWindow: TimeInterval = 30 * 60
    public static let dueWithin: TimeInterval = 72 * 3600

    /// The item to suggest when `now` is inside study hours, an open window of at least 30 minutes has started, and
    /// a ranked item is due within 72 hours. Never suggests outside study hours.
    public static func suggest(now: Date, calendar: Calendar, studyHours: StudyHours, windows: [DateInterval],
                               ranked: [UpNext.Candidate]) -> UpNext.Candidate? {
        guard let start = studyHours.start(on: now, calendar: calendar), let end = studyHours.end(on: now, calendar: calendar),
              start <= now, now < end,
              windows.contains(where: { $0.start <= now && now < $0.end && $0.duration >= minimumWindow }) else { return nil }
        return ranked.first { candidate in
            guard let deadline = candidate.deadline,
                  let moment = DueWork.moment(of: deadline, calendar: calendar) else { return false }
            return moment <= now.addingTimeInterval(dueWithin)
        }
    }
}
