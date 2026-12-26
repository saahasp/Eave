import Foundation

/// Whether calendar data is complete and fresh enough to offer free time (ADR 0006, ADR 0015).
public enum CalendarAvailability {
    /// A calendar sync older than this can't vouch for free time.
    public static let maxAge: TimeInterval = 1_800

    /// One visible Calendar account.
    public struct Account: Equatable, Sendable {
        public let restored: Bool
        public let connected: Bool
        public let hasError: Bool
        public let requiresConsent: Bool
        public let syncedAt: Date?
        public let coversDay: Bool

        public init(restored: Bool, connected: Bool, hasError: Bool, requiresConsent: Bool, syncedAt: Date?, coversDay: Bool) {
            self.restored = restored
            self.connected = connected
            self.hasError = hasError
            self.requiresConsent = requiresConsent
            self.syncedAt = syncedAt
            self.coversDay = coversDay
        }
    }

    /// Every visible account is restored and error-free, and each connected one covers the day and synced within
    /// `maxAge` of `reference`. The reference is the moment the answer is used: now for Today and the notch, and the
    /// planning time for a morning summary scheduled ahead of its fire time.
    public static func isComplete(_ visible: [Account], freshAt reference: Date) -> Bool {
        guard !visible.contains(where: { !$0.restored || (!$0.connected && $0.hasError) }) else { return false }
        let included = visible.filter(\.connected)
        return !included.isEmpty && included.allSatisfy { account in
            guard !account.requiresConsent, !account.hasError, account.coversDay, let synced = account.syncedAt else {
                return false
            }
            return reference.timeIntervalSince(synced) < maxAge
        }
    }
}

extension MorningAgenda {
    /// The morning summary's agenda for the day of `fire`: the first timed event between the fire time and noon, and
    /// the open study minutes that day when availability is complete (ADR 0010, ADR 0015).
    public static func make(fire: Date, calendar: Calendar, eventStarts: [Date], busy: [DateInterval],
                            sessions: [DateInterval], hours: StudyHours, availabilityComplete: Bool) -> MorningAgenda {
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: fire) ?? fire
        let first = eventStarts.filter { $0 >= fire && $0 < noon }.min()
        let free: Int? = availabilityComplete
            ? Int(StudyOverlay.openGaps(on: fire, now: fire, calendar: calendar, availabilityComplete: true,
                                        hours: hours, busy: busy, sessions: sessions)
                .reduce(0) { $0 + $1.duration } / 60)
            : nil
        return MorningAgenda(day: GoogleDay(fire, in: calendar.timeZone), firstEventBeforeNoon: first, freeStudyMinutes: free)
    }
}
