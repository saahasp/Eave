import Foundation

// The daily brief at the top of Today (ADR 0016).
//
// Pure: the clock, calendar and every input are injected. `Facts` holds only display-safe text (sanitized titles,
// course codes, durations, clock times and relative due phrases), so it can be rendered by the template or passed
// to an on-device `BriefWriter`. Facts are coarse on purpose, so they change only when something meaningful does.

/// Rephrases the brief's facts. The model behind it never writes data: it receives text and returns text.
public protocol BriefWriter: Sendable {
    func write(_ facts: DailyBrief.Facts) async throws -> String
}

public enum DailyBrief {
    /// The longest brief Eave shows.
    public static let maximumLength = 280
    /// At most this many ranked items are part of the facts.
    public static let maximumItems = 3
    /// Free time is rounded down to this many minutes, so the facts don't change every minute.
    public static let freeStep = 15
    /// How long a writer gets before the template is kept.
    public static let timeout: Duration = .seconds(4)

    // MARK: Facts

    /// One ranked open item, already in display-safe form.
    public struct Item: Hashable, Sendable {
        public let title: String
        public let course: String?
        /// "today at 3:00 PM", "tomorrow at 11:59 PM", "Friday", "Dec 30" or "overdue".
        public let due: String
        public let overdue: Bool
        /// Due within 72 hours (or past) with no logged focus.
        public let noFocusYet: Bool
        /// Minutes of today's plan that aren't over yet for this item.
        public let plannedMinutes: Int
    }

    public struct Event: Hashable, Sendable {
        public let title: String
        /// "3:00 PM".
        public let time: String
    }

    /// The raw material for one item, in Up next order.
    public struct Source: Sendable {
        public let title: String
        public let course: String?
        public let deadline: DueDeadline
        /// nil when unknown, which never says "no focus yet".
        public let focusLogged: Bool?
        public let plannedMinutes: Int

        public init(title: String, course: String? = nil, deadline: DueDeadline, focusLogged: Bool?, plannedMinutes: Int = 0) {
            self.title = title
            self.course = course
            self.deadline = deadline
            self.focusLogged = focusLogged
            self.plannedMinutes = plannedMinutes
        }
    }

    public struct Facts: Hashable, Sendable {
        public let day: GoogleDay
        /// Unplanned free study time left today, rounded down to ``DailyBrief/freeStep``. nil without complete
        /// calendar availability.
        public let freeMinutes: Int?
        /// Today's planned study sessions that haven't ended, and their total length.
        public let plannedSessions: Int
        public let plannedMinutes: Int
        /// The next timed event today.
        public let next: Event?
        public let focusedMinutes: Int
        public let goalMinutes: Int?
        public let items: [Item]
        /// The workload outlook's shortfall line, when there is one.
        public let workload: String?
        /// Whether Tasks or Canvas is connected, so "nothing due" is meaningful.
        public let tracksWork: Bool

        public init(day: GoogleDay, freeMinutes: Int?, plannedSessions: Int = 0, plannedMinutes: Int = 0, next: Event? = nil,
                    focusedMinutes: Int = 0, goalMinutes: Int? = nil, items: [Item] = [], workload: String? = nil,
                    tracksWork: Bool) {
            self.day = day
            self.freeMinutes = freeMinutes.map { max(0, $0) }
            self.plannedSessions = max(0, plannedSessions)
            self.plannedMinutes = max(0, plannedMinutes)
            self.next = next
            self.focusedMinutes = max(0, focusedMinutes)
            self.goalMinutes = goalMinutes.flatMap { $0 > 0 ? $0 : nil }
            self.items = Array(items.prefix(DailyBrief.maximumItems))
            self.workload = workload
            self.tracksWork = tracksWork
        }

        /// Facts from Today's read model.
        /// - Parameters:
        ///   - freeMinutes: today's study-window minutes, or nil without complete calendar availability.
        ///   - planned: today's plan blocks.
        ///   - next: the next timed event; ignored unless it starts later today.
        ///   - items: open work in Up next order.
        public init(now: Date, calendar: Calendar, freeMinutes: Int?, planned: [DateInterval],
                    next: (title: String, start: Date)?, focusedSeconds: TimeInterval, goalMinutes: Int?,
                    items: [Source], shortfall: WorkloadOutlook.Shortfall?, tracksWork: Bool) {
            let upcoming = planned.filter { $0.end > now }
            let nextEvent = next.flatMap { next -> Event? in
                guard next.start > now, calendar.isDate(next.start, inSameDayAs: now) else { return nil }
                let title = next.title.trimmingCharacters(in: .whitespacesAndNewlines)
                return Event(title: title.isEmpty ? "an event" : NudgeText.sanitize(title),
                             time: DailyBrief.time(next.start, calendar: calendar))
            }
            self.init(day: GoogleDay(now, in: calendar.timeZone),
                      freeMinutes: freeMinutes.map { $0 / DailyBrief.freeStep * DailyBrief.freeStep },
                      plannedSessions: upcoming.count,
                      plannedMinutes: upcoming.reduce(0) { $0 + Int($1.duration / 60) },
                      next: nextEvent,
                      focusedMinutes: Int(max(0, focusedSeconds) / 60),
                      goalMinutes: goalMinutes,
                      items: items.prefix(DailyBrief.maximumItems).map { DailyBrief.item($0, now: now, calendar: calendar) },
                      workload: shortfall.map { WorkloadOutlook.line($0, calendar: calendar) },
                      tracksWork: tracksWork)
        }

        public var goalReached: Bool { goalMinutes.map { focusedMinutes >= $0 } ?? false }

        /// The facts as plain lines for a ``BriefWriter``. Only what is known is listed.
        public var prompt: String {
            var lines: [String] = []
            if let freeMinutes { lines.append("Free study time left today: about \(WorkloadOutlook.hoursText(freeMinutes))") }
            if plannedSessions > 0 {
                lines.append("Study sessions planned today: \(plannedSessions) (\(DailyBrief.duration(plannedMinutes)))")
            }
            if let next { lines.append("Next event today: \(next.title) at \(next.time)") }
            if let goalMinutes {
                lines.append("Focus today: \(DailyBrief.duration(focusedMinutes)) of a \(DailyBrief.duration(goalMinutes)) goal"
                             + (goalReached ? " (goal reached)" : ""))
            } else if focusedMinutes > 0 {
                lines.append("Focus today: \(DailyBrief.duration(focusedMinutes))")
            }
            if let workload { lines.append("Workload: \(workload)") }
            if !items.isEmpty {
                lines.append("Most urgent work, most urgent first:")
                for item in items {
                    var parts = [item.course.map { "\(item.title) (\($0))" } ?? item.title,
                                 item.overdue ? "overdue" : "due \(item.due)"]
                    if item.noFocusYet { parts.append("no focus yet") }
                    if item.plannedMinutes > 0 { parts.append("\(DailyBrief.duration(item.plannedMinutes)) planned today") }
                    lines.append("- " + parts.joined(separator: ", "))
                }
            } else if tracksWork {
                lines.append("Nothing in Tasks or Canvas is due soon.")
            }
            return lines.joined(separator: "\n")
        }
    }

    static func item(_ source: Source, now: Date, calendar: Calendar) -> Item {
        let moment = DueWork.moment(of: source.deadline, calendar: calendar)
        let overdue = moment.map { $0 <= now } ?? false
        let noFocus = source.focusLogged == false && (moment.map { $0.timeIntervalSince(now) <= UpNext.noFocusWindow } ?? false)
        let course = source.course.map(NudgeText.sanitize).flatMap { $0 == "Untitled" ? nil : $0 }
        return Item(title: NudgeText.sanitize(source.title), course: course,
                    due: overdue ? "overdue" : due(source.deadline, now: now, calendar: calendar),
                    overdue: overdue, noFocusYet: noFocus, plannedMinutes: max(0, source.plannedMinutes))
    }

    // MARK: Template

    /// The deterministic brief: at most two sentences, or nil when there is nothing to say.
    public static func template(_ facts: Facts) -> String? {
        let time = timeSentence(facts)
        let goal = goalSentence(facts)
        // The time sentence already says how much is planned when it is chosen, so the item sentence skips its
        // plan clause when every planned minute is for that item.
        let ahead = [facts.workload, itemSentence(facts), facts.goalReached ? goal : nil].compactMap { $0 }.count
        let timeMentionsPlan = time != nil && ahead < 2 && facts.plannedSessions > 0
            && !(facts.freeMinutes == nil && facts.next != nil)
        let allPlannedForTop = facts.plannedMinutes > 0
            && (facts.items.first.map { $0.plannedMinutes >= facts.plannedMinutes } ?? false)
        let item = itemSentence(facts, includePlan: !(timeMentionsPlan && allPlannedForTop))
        // Priority picks the two sentences; display order is time, goal, item, workload.
        let ranked: [(priority: Int, order: Int, text: String?)] = [
            (0, 3, facts.workload),
            (1, 2, item),
            (2, 1, facts.goalReached ? goal : nil),
            (3, 0, time),
            (4, 1, facts.goalReached ? nil : goal),
        ]
        let chosen = ranked.compactMap { entry in entry.text.map { (entry.priority, entry.order, $0) } }
            .sorted { $0.0 < $1.0 }.prefix(2)
            .sorted { $0.1 < $1.1 }
            .map(\.2)
        return chosen.isEmpty ? nil : chosen.joined(separator: " ")
    }

    public static func timeSentence(_ facts: Facts) -> String? {
        let sessions = facts.plannedSessions == 1 ? "1 study session" : "\(facts.plannedSessions) study sessions"
        let planned = "\(sessions) planned (\(duration(facts.plannedMinutes)))"
        guard let free = facts.freeMinutes else {
            if let next = facts.next { return "Next up: \(next.title) at \(next.time)." }
            return facts.plannedSessions > 0 ? "\(planned)." : nil
        }
        switch (free > 0, facts.plannedSessions > 0) {
        // Free time shrinks by the minute and Today shows the exact figure, so the brief gives it approximately.
        case (true, false): return "About \(WorkloadOutlook.hoursText(free)) free for study today."
        case (true, true): return "\(planned), and about \(WorkloadOutlook.hoursText(free)) still free."
        case (false, true): return "\(planned), with no other free study time today."
        case (false, false):
            if let next = facts.next { return "No free study time left today. Next up: \(next.title) at \(next.time)." }
            return "No free study time left today."
        }
    }

    public static func itemSentence(_ facts: Facts, includePlan: Bool = true) -> String? {
        guard let item = facts.items.first else {
            return facts.tracksWork ? "Nothing in Tasks or Canvas is due soon." : nil
        }
        var text = item.overdue ? "\(item.title) is overdue" : "\(item.title) is due \(item.due)"
        if item.noFocusYet { text += " with no focus yet" }
        if includePlan, item.plannedMinutes > 0 { text += " — your plan covers \(duration(item.plannedMinutes)) of it" }
        return text + "."
    }

    public static func goalSentence(_ facts: Facts) -> String? {
        if let goal = facts.goalMinutes {
            if facts.goalReached { return "You’ve reached today’s \(duration(goal)) focus goal." }
            return facts.focusedMinutes > 0 ? "\(duration(facts.focusedMinutes)) of your \(duration(goal)) focus goal done." : nil
        }
        return facts.focusedMinutes > 0 ? "\(duration(facts.focusedMinutes)) focused so far today." : nil
    }

    // MARK: Writer

    /// Instructions for an on-device writer. It polishes the template rather than writing from scratch, which keeps
    /// a small model faithful to the facts (tuned against the macOS 26 system model; see docs/notes/daily-brief.md).
    public static let instructions = """
        You polish the daily brief at the top of a student's planner. You get facts about today and a draft brief \
        built from them. Rewrite the draft so it reads like a calm, friendly note: one or two short sentences, at \
        most 35 words, speaking to the student as "you".
        Rules:
        - Keep the draft's facts and emphasis. You may mention one more fact from the list when it fits.
        - Copy titles, course codes, durations, times and due phrases exactly. Never add a number, task, time or \
        advice that isn't in the facts.
        - Plain text only: no greeting, no lists, no labels, no emoji, no exclamation marks, no quotes.
        Example 1
        Draft: 2 h free for study today. Essay is due tomorrow with no focus yet.
        Brief: You have 2 h free today, and Essay is due tomorrow with nothing started yet.
        Example 2
        Draft: Problem set 4 is due today at 5:00 PM. About 6 h of work due by Wed, 3 h free — start today.
        Brief: Problem set 4 is due today at 5:00 PM, and about 6 h of work is due by Wed with only 3 h free, so \
        it's worth starting today.
        """

    /// The prompt a writer receives: the facts, then the template as the draft to polish. nil when there is no
    /// brief to write.
    public static func writerPrompt(_ facts: Facts) -> String? {
        guard let draft = template(facts) else { return nil }
        return facts.prompt + "\nDraft: " + draft
    }

    /// What a writer produced.
    public enum Outcome: Equatable, Sendable {
        /// Validated text to show instead of the template.
        case written(String)
        /// The writer threw or its text failed validation. Keep the template for these facts.
        case rejected
        /// No answer within the timeout, for example while the model loads. Worth trying again later.
        case timedOut
    }

    /// Runs `writer` with a timeout and validates its text. Never throws.
    public static func attempt(_ facts: Facts, with writer: any BriefWriter,
                               timeout: Duration = DailyBrief.timeout) async -> Outcome {
        enum Result: Sendable { case text(String), failed, timedOut }
        let result = await withTaskGroup(of: Result.self) { group in
            group.addTask {
                do { return .text(try await writer.write(facts)) } catch { return .failed }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return .timedOut
            }
            let first = await group.next() ?? .timedOut
            group.cancelAll()
            return first
        }
        switch result {
        case .text(let text): return validated(text, facts: facts).map(Outcome.written) ?? .rejected
        case .failed: return .rejected
        case .timedOut: return .timedOut
        }
    }

    /// The writer's text when it passes validation, or nil to keep the template.
    public static func enhance(_ facts: Facts, with writer: any BriefWriter, timeout: Duration = DailyBrief.timeout) async -> String? {
        if case .written(let text) = await attempt(facts, with: writer, timeout: timeout) { return text }
        return nil
    }

    private static let unsafe = try! NSRegularExpression(
        pattern: #"(?i)[a-z][a-z0-9+.-]*://|\bwww\.|[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}|\b[a-z0-9-]+\.(?:com|edu|org|net|io)\b"#)
    private static let refusals = ["i'm sorry", "i’m sorry", "sorry", "i cannot", "i can't", "i can’t", "as an ai",
                                   "i am unable", "i'm unable", "i’m unable"]

    /// Writer output fit for Today: trimmed, one line, non-empty, at most ``maximumLength`` characters, with no
    /// URLs, emails, markup or refusal, and no number that isn't in the facts.
    public static func validated(_ raw: String, facts: Facts) -> String? {
        var text = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let quotes = CharacterSet(charactersIn: "\"'“”‘’ ")
        text = text.trimmingCharacters(in: quotes)
        guard !text.isEmpty, text.count <= maximumLength else { return nil }
        let lower = text.lowercased()
        guard !refusals.contains(where: lower.hasPrefix) else { return nil }
        // Markup characters are rejected unless a title in the facts has them.
        let source = writerPrompt(facts) ?? facts.prompt
        let markup = "*#`[]{}<>|_\\".filter { !source.contains($0) }
        guard text.rangeOfCharacter(from: CharacterSet(charactersIn: markup)) == nil,
              !text.hasPrefix("-"), !text.hasPrefix("•") else { return nil }
        guard unsafe.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil else { return nil }
        let known = numbers(in: source)
        guard numbers(in: text).isSubset(of: known) else { return nil }
        return text
    }

    static func numbers(in text: String) -> Set<String> {
        Set(text.split { !($0.isASCII && $0.isNumber) }.map { digits in
            let trimmed = digits.drop { $0 == "0" }
            return trimmed.isEmpty ? "0" : String(trimmed)
        })
    }

    // MARK: Cache

    /// Writer results per (day, facts), so a writer runs again only when the facts change. A failure is kept too,
    /// so it isn't retried on every render.
    public struct Cache: Sendable {
        public enum Entry: Equatable, Sendable {
            case written(String)
            case template
        }

        public static let capacity = 12
        private var entries: [Facts: Entry] = [:]
        private var order: [Facts] = []

        public init() {}

        public func entry(for facts: Facts) -> Entry? { entries[facts] }

        public func text(for facts: Facts) -> String? {
            if case .written(let text)? = entries[facts] { return text }
            return nil
        }

        /// Stores a result, dropping other days and the oldest entries beyond ``capacity``.
        public mutating func store(_ entry: Entry, for facts: Facts) {
            order.removeAll { $0 == facts || $0.day != facts.day }
            entries = entries.filter { $0.key.day == facts.day }
            order.append(facts)
            entries[facts] = entry
            while order.count > Self.capacity { entries[order.removeFirst()] = nil }
        }

        public var count: Int { entries.count }
    }

    // MARK: Formatting

    /// "45 min", "2 h", "3 h 15 min".
    public static func duration(_ minutes: Int) -> String {
        let minutes = max(0, minutes)
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(minutes) min" }
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    /// A civil-day phrase that doesn't change during the day: "today at 3:00 PM", "tomorrow", "Friday at 11:59 PM".
    static func due(_ deadline: DueDeadline, now: Date, calendar: Calendar) -> String {
        let day = deadline.day(in: calendar.timeZone)
        let offset = DueWork.dayOffset(of: day, now: now, calendar: calendar) ?? 0
        let name: String
        switch offset {
        case 0: name = "today"
        case 1: name = "tomorrow"
        case 2...6: name = formatted(day, calendar: calendar, style: Date.FormatStyle().weekday(.wide))
        default: name = formatted(day, calendar: calendar, style: Date.FormatStyle().month(.abbreviated).day())
        }
        guard case .instant(let date) = deadline else { return name }
        return "\(name) at \(time(date, calendar: calendar))"
    }

    static func time(_ date: Date, calendar: Calendar) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = calendar.timeZone
        if let locale = calendar.locale { style.locale = locale }
        return date.formatted(style)
    }

    private static func formatted(_ day: GoogleDay, calendar: Calendar, style: Date.FormatStyle) -> String {
        guard let start = day.start(in: calendar) else { return day.rawValue }
        var style = style
        style.timeZone = calendar.timeZone
        if let locale = calendar.locale { style.locale = locale }
        return start.formatted(style)
    }
}
