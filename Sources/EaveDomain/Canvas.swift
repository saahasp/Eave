import Foundation

// MARK: Feed URL (ADR 0008)

/// A validated Canvas calendar feed address. The URL is a bearer secret, so every textual and
/// reflective representation shows only the host.
public struct CanvasFeedURL: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public enum Problem: Error, Equatable, Sendable {
        case empty
        case notHTTPS
        case invalidHost
        case notCanvasFeed
    }

    public let host: String
    private let address: URL

    public init(_ text: String) throws(Problem) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .empty }
        guard var components = URLComponents(string: trimmed), let scheme = components.scheme?.lowercased() else {
            throw .notCanvasFeed
        }
        if scheme == "webcal" || scheme == "webcals" { components.scheme = "https" }
        else if scheme != "https" { throw .notHTTPS }
        guard let host = components.host?.lowercased(), host.contains("."), !host.hasPrefix("."), !host.hasSuffix("."),
              host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }),
              components.user == nil, components.password == nil,
              components.port == nil || components.port == 443 else { throw .invalidHost }
        let path = components.percentEncodedPath
        guard path.hasPrefix("/feeds/calendars/"), path.lowercased().hasSuffix(".ics"),
              path.count > "/feeds/calendars/.ics".count, !path.contains(".."),
              components.fragment == nil else { throw .notCanvasFeed }
        components.host = host
        components.port = nil
        guard let url = components.url else { throw .notCanvasFeed }
        self.host = host
        address = url
    }

    /// The address for the network request. Never log, persist outside Keychain or display it.
    public var requestURL: URL { address }

    /// The original text for Keychain storage.
    public var keychainValue: String { address.absoluteString }

    public var description: String { "Canvas feed on \(host)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["host": host], displayStyle: .struct) }

    /// Fragments of this address that must never appear in user-visible or logged text.
    var secretFragments: [String] {
        let path = address.path
        let token = (path as NSString).lastPathComponent
        return [address.absoluteString, address.absoluteString.replacingOccurrences(of: "https://", with: "webcal://"),
                path, address.query ?? "", token, (token as NSString).deletingPathExtension]
            .filter { $0.count >= 8 }
    }
}

public enum CanvasRedaction {
    private static let feedPattern = try! NSRegularExpression(
        pattern: #"(?i)(https?|webcals?)://[^\s"'<>]*?/feeds/calendars/[^\s"'<>]*|/feeds/calendars/[^\s"'<>]*|user_[A-Za-z0-9]{8,}"#)

    /// Remove the feed address and anything shaped like a feed token from free text.
    public static func redact(_ text: String, feed: CanvasFeedURL? = nil) -> String {
        var result = text
        for fragment in feed?.secretFragments.sorted(by: { $0.count > $1.count }) ?? [] {
            result = result.replacingOccurrences(of: fragment, with: "[redacted]")
        }
        let range = NSRange(result.startIndex..., in: result)
        return feedPattern.stringByReplacingMatches(in: result, range: range, withTemplate: "[redacted]")
    }
}

// MARK: Projection

public struct CanvasItem: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case assignment
        case event
    }

    public var id: String { uid }

    public let uid: String
    public let kind: Kind
    /// The complete summary as Canvas sent it.
    public let title: String
    /// The summary without the trailing course code.
    public let displayTitle: String
    public let courseCode: String?
    public let deadline: DueDeadline
    /// The feed's link, a calendar page with the item as its fragment.
    public let link: URL?
    /// The numeric course ID from the feed link's `include_contexts` (ADR 0010).
    public let courseID: String?
    /// `https://<connected host>/courses/<N>/assignments/<M>` for assignments and sub-assignments (ADR 0010).
    public let directLink: URL?

    public init(uid: String, kind: Kind, title: String, displayTitle: String, courseCode: String?,
                deadline: DueDeadline, link: URL?, courseID: String? = nil, directLink: URL? = nil) {
        self.uid = uid
        self.kind = kind
        self.title = title
        self.displayTitle = displayTitle
        self.courseCode = courseCode
        self.deadline = deadline
        self.link = link
        self.courseID = courseID
        self.directLink = directLink
    }

    /// What Open in Canvas opens: the assignment page, or the feed's calendar link.
    public var openURL: URL? { directLink ?? link }

    public var course: CanvasCourse? { courseCode.map { CanvasCourse(code: $0, id: courseID) } }

    /// An `event-assignment-override-N` item: a section or student due date that replaces its base assignment.
    public var isOverride: Bool { uid.hasPrefix(CanvasClassifier.overridePrefix) }

    /// The assignment ID this item belongs to: from the feed link's fragment, or the UID for a base assignment.
    public var assignmentID: String? {
        if let id = link.flatMap(CanvasLinks.assignmentID(in:)) { return id }
        guard uid.hasPrefix("event-assignment-"), !isOverride else { return nil }
        return String(uid.dropFirst("event-assignment-".count))
    }

    /// The identity for Done marks. An override is marked Done as its base assignment, so a mark carries over
    /// when Canvas adds or removes the override (ADR 0010).
    public var doneKey: String {
        guard isOverride, let id = link.flatMap(CanvasLinks.assignmentID(in:)) else { return uid }
        return "event-assignment-" + id
    }
}

/// A course as the feed names it: the code from the summary and, when the link carries it, the numeric ID.
public struct CanvasCourse: Hashable, Sendable {
    public let code: String
    public let id: String?

    public init(code: String, id: String?) {
        self.code = code
        self.id = id
    }

    /// The key for names and colors: the course ID when known, otherwise the code (ADR 0010).
    public var key: String { id.map { "course_" + $0 } ?? code }
}

/// Canvas link parsing (ADR 0010). Canvas builds each feed URL as
/// `https://<context host>/calendar?include_contexts=course_<N>&month=…&year=…#assignment_<M>`.
public enum CanvasLinks {
    private static let digits = try! NSRegularExpression(pattern: #"^[0-9]{1,20}$"#)

    private static func numeric(_ text: Substring) -> String? {
        let value = String(text)
        return digits.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil ? value : nil
    }

    public static func courseID(in link: URL) -> String? {
        guard let contexts = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == "include_contexts" })?.value else { return nil }
        let courses = contexts.split(separator: ",").filter { $0.hasPrefix("course_") }.compactMap { numeric($0.dropFirst(7)) }
        return courses.count == 1 ? courses[0] : nil
    }

    /// The assignment ID from an `assignment_<M>` fragment. Sub-assignments carry their parent's ID.
    public static func assignmentID(in link: URL) -> String? {
        guard let fragment = link.fragment, fragment.hasPrefix("assignment_") else { return nil }
        return numeric(fragment.dropFirst(11))
    }

    /// The assignment page on the connected host, or nil when the link can't be mapped.
    public static func direct(for link: URL?, kind: CanvasItem.Kind, host: String) -> URL? {
        guard kind == .assignment, let link, let course = courseID(in: link), let assignment = assignmentID(in: link),
              !host.isEmpty, host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }) else { return nil }
        return URL(string: "https://\(host)/courses/\(course)/assignments/\(assignment)")
    }
}

public struct CanvasSnapshot: Codable, Equatable, Sendable {
    public let host: String
    public let items: [CanvasItem]
    /// The time of the last successful 200 or 304 response.
    public var fetchedAt: Date
    public let etag: String?
    public let lastModified: String?
    public let skipped: Int

    public init(host: String, items: [CanvasItem], fetchedAt: Date, etag: String? = nil, lastModified: String? = nil, skipped: Int = 0) {
        self.host = host
        self.items = items
        self.fetchedAt = fetchedAt
        self.etag = etag
        self.lastModified = lastModified
        self.skipped = skipped
    }

    public var assignments: [CanvasItem] { items.filter { $0.kind == .assignment } }

    public var courseCodes: [String] {
        Array(Set(items.compactMap(\.courseCode))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Distinct courses by code and ID, in code order.
    public var courses: [CanvasCourse] {
        Array(Set(items.compactMap(\.course))).sorted {
            $0.code == $1.code ? ($0.id ?? "") < ($1.id ?? "") : $0.code.localizedStandardCompare($1.code) == .orderedAscending
        }
    }

    /// Course IDs seen for each code, for backfilling focus history (ADR 0010).
    public var courseMapping: [String: Set<String>] {
        items.reduce(into: [:]) { mapping, item in
            if let code = item.courseCode, let id = item.courseID { mapping[code, default: []].insert(id) }
        }
    }
}

public enum CanvasClassifier {
    public static let overridePrefix = "event-assignment-override-"
    private static let assignment = try! NSRegularExpression(
        pattern: #"^event-(assignment|sub-assignment|assignment-override)-[0-9]+$"#)
    private static let calendarEvent = try! NSRegularExpression(pattern: #"^event-calendar-event-[0-9]+$"#)
    private static let course = try! NSRegularExpression(pattern: #"^(.*\S)\s+\[([^\[\]]{1,80})\]\s*$"#)

    public static func kind(of uid: String) -> CanvasItem.Kind? {
        let range = NSRange(uid.startIndex..., in: uid)
        if assignment.firstMatch(in: uid, range: range) != nil { return .assignment }
        if calendarEvent.firstMatch(in: uid, range: range) != nil { return .event }
        return nil
    }

    /// Split "Title [CODE]" into its title and course code. The full summary is kept separately.
    public static func split(_ summary: String) -> (title: String, courseCode: String?) {
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        guard let match = course.firstMatch(in: trimmed, range: range),
              let title = Range(match.range(at: 1), in: trimmed), let code = Range(match.range(at: 2), in: trimmed) else {
            return (trimmed, nil)
        }
        let courseCode = trimmed[code].trimmingCharacters(in: .whitespaces)
        return (String(trimmed[title]), courseCode.isEmpty ? nil : courseCode)
    }

    public static func item(from event: ICalendarEvent, host: String = "") -> CanvasItem? {
        guard let kind = kind(of: event.uid) else { return nil }
        let (title, code) = split(event.summary)
        let link = event.url.flatMap(URL.init(string:)).flatMap { $0.scheme?.lowercased() == "https" && $0.host != nil ? $0 : nil }
        let full = event.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        return CanvasItem(uid: event.uid, kind: kind, title: full.isEmpty ? "Untitled" : full,
                          displayTitle: title.isEmpty ? "Untitled" : title, courseCode: code,
                          deadline: event.start, link: link, courseID: link.flatMap(CanvasLinks.courseID(in:)),
                          directLink: CanvasLinks.direct(for: link, kind: kind, host: host))
    }

    /// Build a projection from a parsed document. Unknown UIDs are dropped; duplicate UIDs keep the first.
    public static func snapshot(from document: ICalendarDocument, host: String, fetchedAt: Date,
                                etag: String? = nil, lastModified: String? = nil) -> CanvasSnapshot {
        var seen: Set<String> = []
        let unique = document.events.compactMap { item(from: $0, host: host) }.filter { seen.insert($0.uid).inserted }
        // A student's feed has one event per assignment, but a feed that lists a base assignment beside an override
        // of it (teacher and observer feeds do) keeps only the override (ADR 0010).
        let overridden = Set(unique.filter(\.isOverride).compactMap(\.assignmentID))
        let items = unique.filter { $0.isOverride || !$0.uid.hasPrefix("event-assignment-") || $0.assignmentID.map(overridden.contains) != true }
        return CanvasSnapshot(host: host, items: items, fetchedAt: fetchedAt, etag: etag, lastModified: lastModified,
                              skipped: document.skipped)
    }
}

// MARK: Local state

/// Eave-owned Canvas preferences in the productivity snapshot (ADR 0008).
public struct CanvasPreferences: Codable, Equatable, Sendable {
    public struct DoneMark: Codable, Hashable, Sendable {
        public let connection: UUID
        public let uid: String

        public init(connection: UUID, uid: String) {
            self.connection = connection
            self.uid = uid
        }
    }

    public static let maximumDoneMarks = 5_000
    public static let maximumCourseNameLength = 60

    public private(set) var done: [DoneMark: Date] = [:]
    public private(set) var courseNames: [String: String] = [:]
    public var showsCalendarEvents: Bool = false
    /// Per-connection cut-off: deadlines before it are resolved without Done marks (ADR 0009). Absent before 2.2.1.
    public private(set) var baselines: [UUID: Date] = [:]

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case done, courseNames, showsCalendarEvents, baselines
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        done = try container.decodeIfPresent([DoneMark: Date].self, forKey: .done) ?? [:]
        courseNames = try container.decodeIfPresent([String: String].self, forKey: .courseNames) ?? [:]
        showsCalendarEvents = try container.decodeIfPresent(Bool.self, forKey: .showsCalendarEvents) ?? false
        baselines = try container.decodeIfPresent([UUID: Date].self, forKey: .baselines) ?? [:]
    }

    public func baseline(for connection: UUID) -> Date? { baselines[connection] }

    /// Set the connection's baseline once. Later calls never move it (ADR 0009).
    @discardableResult
    public mutating func establishBaseline(for connection: UUID, at date: Date) -> Bool {
        guard baselines[connection] == nil, date.timeIntervalSinceReferenceDate.isFinite else { return false }
        baselines[connection] = date
        return true
    }

    public func isDone(_ item: CanvasItem, connection: UUID) -> Bool { isDone(item.doneKey, connection: connection) }

    public func isDone(_ uid: String, connection: UUID) -> Bool {
        done[DoneMark(connection: connection, uid: uid)] != nil
    }

    public mutating func setDone(_ isDone: Bool, uid: String, connection: UUID, at date: Date) {
        let mark = DoneMark(connection: connection, uid: uid)
        if isDone {
            guard done[mark] == nil, done.count < Self.maximumDoneMarks else { return }
            done[mark] = date
        } else {
            done[mark] = nil
        }
    }

    /// Keep marks only for UIDs still present in a successful full document for this connection.
    public mutating func pruneDone(connection: UUID, keeping uids: Set<String>) {
        done = done.filter { $0.key.connection != connection || uids.contains($0.key.uid) }
    }

    public mutating func removeConnection(_ connection: UUID) {
        done = done.filter { $0.key.connection != connection }
        baselines[connection] = nil
    }

    /// Name a course. A known course ID is the key, and a name saved under the code before 2.3 moves to it (ADR 0010).
    public mutating func setCourseName(_ name: String, for code: String, courseID: String? = nil) {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maximumCourseNameLength))
        guard !code.isEmpty else { return }
        let key = CanvasCourse(code: code, id: courseID).key
        if key != code { courseNames[code] = nil }
        courseNames[key] = trimmed.isEmpty ? nil : trimmed
    }

    /// The custom name keyed on the course ID, then on the code.
    public func courseName(for code: String, courseID: String? = nil) -> String? {
        let key = CanvasCourse(code: code, id: courseID).key
        return courseNames[key] ?? courseNames[code]
    }

    /// The custom name, or the code formatted for display (ADR 0009, ADR 0010).
    public func courseLabel(for code: String?, courseID: String? = nil) -> String? {
        code.map { code in courseName(for: code, courseID: courseID) ?? CourseDisplay.label(for: code) }
    }

    public func courseLabel(for item: CanvasItem) -> String? { courseLabel(for: item.courseCode, courseID: item.courseID) }

    /// Items that belong in due work: visible kinds, not marked Done for this connection.
    public func open(_ items: [CanvasItem], connection: UUID) -> [CanvasItem] {
        items.filter { ($0.kind == .assignment || showsCalendarEvents) && !isDone($0, connection: connection) }
    }

    var isValid: Bool {
        done.count <= Self.maximumDoneMarks && done.keys.allSatisfy { !$0.uid.isEmpty }
            && done.values.allSatisfy { $0.timeIntervalSinceReferenceDate.isFinite }
            && courseNames.allSatisfy { !$0.key.isEmpty && !$0.value.isEmpty && $0.value.count <= Self.maximumCourseNameLength }
            && baselines.values.allSatisfy { $0.timeIntervalSinceReferenceDate.isFinite }
    }
}

/// A Canvas item linked to a focus session, captured at start.
public struct CanvasFocusLink: Codable, Hashable, Sendable {
    public let connection: UUID
    public let uid: String
    public let courseCode: String?
    /// The numeric Canvas course ID. Absent before 2.3 and for items whose feed link names no course (ADR 0010).
    public let courseID: String?

    public init(connection: UUID, uid: String, courseCode: String?, courseID: String? = nil) {
        self.connection = connection
        self.uid = uid
        self.courseCode = courseCode
        self.courseID = courseID
    }
}

// MARK: Due work

public enum DueWork {
    public enum Window: Int, Comparable, Sendable {
        case overdue, today, upcoming

        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// Place a deadline in due work. A timed deadline is overdue once its instant passes; a date-only deadline
    /// once its day passes. Returns nil beyond `upcomingDays` after today.
    public static func window(for deadline: DueDeadline, now: Date, calendar: Calendar, upcomingDays: Int = 7) -> Window? {
        let today = GoogleDay(now, in: calendar.timeZone)
        let day = deadline.day(in: calendar.timeZone)
        if case .instant(let date) = deadline, date < now { return .overdue }
        if day < today { return .overdue }
        if day == today { return .today }
        guard let last = today.adding(days: upcomingDays), day <= last else { return nil }
        return .upcoming
    }

    /// Order by civil day, then timed deadlines by instant before date-only ones (which run to the end of the
    /// day), then by title.
    public static func precedes(_ lhs: (deadline: DueDeadline, title: String), _ rhs: (deadline: DueDeadline, title: String),
                                in zone: TimeZone) -> Bool {
        let left = lhs.deadline.day(in: zone), right = rhs.deadline.day(in: zone)
        if left != right { return left < right }
        switch (lhs.deadline, rhs.deadline) {
        case (.instant(let a), .instant(let b)) where a != b: return a < b
        case (.instant, .day): return true
        case (.day, .instant): return false
        default: return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    /// A compact relative description that changes at most once per minute.
    public static func relative(_ deadline: DueDeadline, now: Date, calendar: Calendar) -> String {
        let zone = calendar.timeZone
        let today = GoogleDay(now, in: zone)
        switch deadline {
        case .day(let day):
            if day == today { return "Due today" }
            if day == today.adding(days: 1) { return "Due tomorrow" }
            if day == today.adding(days: -1) { return "Overdue since yesterday" }
            if day < today { return "Overdue since \(day.short(relativeTo: today))" }
            return "Due \(day.short(relativeTo: today))"
        case .instant(let date):
            let minutes = Int((date.timeIntervalSince(now) / 60).rounded(.down))
            if date < now {
                let late = Int((now.timeIntervalSince(date) / 60).rounded(.down))
                if late < 60 { return "Overdue \(max(1, late)) min" }
                if late < 48 * 60 { return "Overdue \(late / 60) h" }
                return "Overdue \(late / 1440) d"
            }
            if minutes < 60 { return "Due in \(max(1, minutes)) min" }
            if minutes < 12 * 60 { return "Due in \(minutes / 60) h" }
            var style = Date.FormatStyle(date: .omitted, time: .shortened)
            style.timeZone = zone
            let time = date.formatted(style)
            let day = GoogleDay(date, in: zone)
            if day == today { return "Due today \(time)" }
            if day == today.adding(days: 1) { return "Due tomorrow \(time)" }
            var dayStyle = Date.FormatStyle(date: .abbreviated, time: .omitted)
            dayStyle.timeZone = zone
            return "Due \(date.formatted(dayStyle)) \(time)"
        }
    }
}
