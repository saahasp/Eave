import CryptoKit
import Foundation

// Meeting start notifications (Eave 2.6, docs/notes/notch-calendar.md). Pure planning: the caller injects the clock,
// calendar, events and settings, and applies the changes to Notification Center.

/// Which events get a notification shortly before they start.
public enum MeetingAlertScope: String, CaseIterable, Codable, Sendable {
    case off
    /// Timed events with a Zoom, Google Meet, Teams or Google conference link. The default.
    case meetings
    /// Every timed event.
    case allEvents
}

/// A timed event that might get a meeting notification.
public struct MeetingAlertCandidate: Sendable {
    public let eventID: String
    public let title: String
    public let start: Date
    public let end: Date
    public let link: MeetingLink?

    public init(eventID: String, title: String, start: Date, end: Date, link: MeetingLink?) {
        self.eventID = eventID
        self.title = title
        self.start = start
        self.end = end
        self.link = link
    }
}

/// One notification to have pending.
public struct PlannedMeetingAlert: Equatable, Sendable {
    public let identifier: String
    public let fireDate: Date
    public let title: String
    public let body: String
    public let category: String
    /// The event it is for. Kept in memory only; notification content carries just the identifier.
    public let eventID: String
    public let start: Date

    public var joinable: Bool { category == MeetingAlertPlanner.joinCategory }
}

/// A pending notification request as Notification Center reports it.
public struct PendingMeetingAlert: Equatable, Sendable {
    public let identifier: String
    public let title: String
    public let body: String
    public let category: String
    public let fireDate: Date?

    public init(identifier: String, title: String, body: String, category: String, fireDate: Date?) {
        self.identifier = identifier
        self.title = title
        self.body = body
        self.category = category
        self.fireDate = fireDate
    }
}

public enum MeetingAlertPlanner {
    /// Every meeting notification identifier starts with this, so other schedulers leave them alone.
    public static let prefix = "eave.meeting."
    public static let joinCategory = "eave.meeting.category.join"
    public static let eventCategory = "eave.meeting.category.event"
    public static let joinAction = "eave.meeting.action.join"
    /// Minutes before the start that a notification can fire.
    public static let leadChoices = [1, 2, 5, 10, 15]
    public static let defaultLead = 1
    /// Only events starting within this window are scheduled; later ones are planned as the window moves.
    public static let horizon: TimeInterval = 24 * 3600
    /// At most this many are pending, leaving Notification Center's budget to deadline nudges.
    public static let cap = 8
    /// A pending request within this distance of its planned time is left alone.
    public static let tolerance: TimeInterval = 30

    public struct Settings: Equatable, Sendable {
        public var scope: MeetingAlertScope
        public var leadMinutes: Int
        /// The nudges privacy setting: off, a notification says only that a meeting or event is starting.
        public var showsTitles: Bool
        /// Custom nudge quiet hours only. The default, outside study hours, doesn't silence a meeting someone
        /// accepted at that time.
        public var quietHours: QuietHours?
        /// The civil day (yyyy-MM-dd) on which nudges are paused.
        public var pausedDay: String?

        public init(scope: MeetingAlertScope = .meetings, leadMinutes: Int = MeetingAlertPlanner.defaultLead,
                    showsTitles: Bool = true, quietHours: QuietHours? = nil, pausedDay: String? = nil) {
            self.scope = scope
            self.leadMinutes = leadMinutes
            self.showsTitles = showsTitles
            self.quietHours = quietHours
            self.pausedDay = pausedDay
        }
    }

    /// A stable identifier per event occurrence: a digest of its ID and start, so the request carries no event data
    /// and a moved event gets a new request.
    public static func identifier(eventID: String, start: Date) -> String {
        let key = "\(eventID)|\(Int(start.timeIntervalSince1970))"
        let digest = SHA256.hash(data: Data(key.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
        return prefix + digest
    }

    /// The notifications to have pending, soonest first.
    ///
    /// An event qualifies when the scope includes it, it starts within ``horizon``, and its fire time (`leadMinutes`
    /// before the start) is still ahead. Fire times inside custom quiet hours or on a paused day are skipped rather
    /// than moved, since a late meeting reminder is no use. The same event in two calendars is notified once.
    public static func plan(_ candidates: [MeetingAlertCandidate], settings: Settings, now: Date,
                            calendar: Calendar) -> [PlannedMeetingAlert] {
        guard settings.scope != .off else { return [] }
        let lead = TimeInterval(max(0, settings.leadMinutes)) * 60
        var seen: Set<String> = []
        var planned: [PlannedMeetingAlert] = []
        for candidate in candidates.sorted(by: { ($0.start, $0.eventID) < ($1.start, $1.eventID) }) {
            guard settings.scope == .allEvents || candidate.link != nil, candidate.end > candidate.start,
                  candidate.start.timeIntervalSince(now) <= horizon else { continue }
            let fire = candidate.start.addingTimeInterval(-lead)
            guard fire > now else { continue }
            if let quiet = settings.quietHours, quiet.end(ifQuietAt: fire, calendar: calendar) != nil { continue }
            if let paused = settings.pausedDay, GoogleDay(fire, in: calendar.timeZone).rawValue == paused { continue }
            let identifier = identifier(eventID: candidate.eventID, start: candidate.start)
            guard seen.insert(identifier).inserted else { continue }
            planned.append(PlannedMeetingAlert(
                identifier: identifier, fireDate: fire,
                title: title(for: candidate, showsTitles: settings.showsTitles),
                body: body(for: candidate, calendar: calendar),
                category: candidate.link == nil ? eventCategory : joinCategory,
                eventID: candidate.eventID, start: candidate.start))
            if planned.count == cap { break }
        }
        return planned
    }

    static func title(for candidate: MeetingAlertCandidate, showsTitles: Bool) -> String {
        guard showsTitles else { return candidate.link == nil ? "Event starting soon" : "Meeting starting soon" }
        let title = candidate.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "Untitled event" : String(title.prefix(120))
    }

    /// "Starts at 10:00 AM · Zoom". Never a URL or calendar name.
    static func body(for candidate: MeetingAlertCandidate, calendar: Calendar) -> String {
        let style = Date.FormatStyle(date: .omitted, time: .shortened, locale: calendar.locale ?? .current,
                                     calendar: calendar, timeZone: calendar.timeZone)
        let starts = "Starts at \(candidate.start.formatted(style))"
        guard let link = candidate.link else { return starts }
        return link.provider == .other ? "\(starts) · Video call" : "\(starts) · \(link.provider.rawValue)"
    }

    /// What to remove and add so the pending meeting notifications match `plan`. Requests without the prefix are
    /// ignored. A request that changed is re-added under the same identifier, which replaces it.
    public static func changes(pending: [PendingMeetingAlert],
                               plan: [PlannedMeetingAlert]) -> (remove: [String], add: [PlannedMeetingAlert]) {
        let ours = pending.filter { $0.identifier.hasPrefix(prefix) }
        let wanted = Set(plan.map(\.identifier))
        let remove = ours.map(\.identifier).filter { !wanted.contains($0) }
        let add = plan.filter { alert in
            guard let existing = ours.first(where: { $0.identifier == alert.identifier }),
                  existing.title == alert.title, existing.body == alert.body, existing.category == alert.category,
                  let fire = existing.fireDate else { return true }
            return abs(fire.timeIntervalSince(alert.fireDate)) >= tolerance
        }
        return (remove, add)
    }
}
