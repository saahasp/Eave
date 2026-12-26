import Foundation
import EaveDomain
@preconcurrency import UserNotifications

// Deadline nudge delivery through local notification requests (ADR 0010).

/// The parts of a pending request the scheduler compares.
public struct NotificationRequestSummary: Equatable, Sendable {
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

public enum NotificationAuthorization: Equatable, Sendable {
    case authorized, provisional, denied, notDetermined

    public var canSchedule: Bool { self == .authorized || self == .provisional }
}

/// The notification center boundary, injected so tests never touch Notification Center.
public protocol NotificationCenterScheduling: Sendable {
    func pending() async -> [NotificationRequestSummary]
    func authorization() async -> NotificationAuthorization
    /// Add or replace a request. `userInfo` carries only the nudge identifier.
    func add(_ request: NotificationRequestSummary, firingAt date: Date, now: Date) async throws
    func remove(_ identifiers: [String]) async
}

public enum NudgeCategory {
    public static let canvasItem = "eave.nudge.category.canvas"
    public static let task = "eave.nudge.category.task"
    public static let summary = "eave.nudge.category.summary"

    public static let startFocus = "eave.nudge.action.start"
    public static let open = "eave.nudge.action.open"
    public static let markDone = "eave.nudge.action.done"

    /// The userInfo key for the nudge identifier: the only value notification content carries.
    public static let identifierKey = "nudge"

    public static func identifier(for category: PlannedNudge.Category) -> String {
        switch category {
        case .canvasItem: canvasItem
        case .task: task
        case .summary: summary
        }
    }

    /// Categories with actions and a generic placeholder for hidden previews.
    public static var all: Set<UNNotificationCategory> {
        let start = UNNotificationAction(identifier: startFocus, title: "Start focus", options: [.foreground])
        let openItem = UNNotificationAction(identifier: open, title: "Open", options: [.foreground])
        let done = UNNotificationAction(identifier: markDone, title: "Mark Done", options: [])
        let openToday = UNNotificationAction(identifier: open, title: "Open Today", options: [.foreground])
        return [
            UNNotificationCategory(identifier: canvasItem, actions: [start, openItem, done], intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: "Deadline reminder", options: []),
            UNNotificationCategory(identifier: task, actions: [start, openItem], intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: "Deadline reminder", options: []),
            UNNotificationCategory(identifier: summary, actions: [openToday], intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: "Deadline summary", options: []),
        ]
    }
}

public actor NudgeScheduler {
    public static let prefix = "eave.nudge."
    /// Test nudges use their own prefix so a reconcile never removes one before it fires.
    public static let testPrefix = "eave.nudge-test."
    /// Pending requests within this distance of their planned time are left alone.
    static let tolerance: TimeInterval = 60

    public struct Outcome: Equatable, Sendable {
        public let authorization: NotificationAuthorization
        /// Nudge identifiers pending after the update.
        public let pending: Set<String>
        public let added: Int
        public let removed: Int
        public let failed: Int
    }

    private let center: any NotificationCenterScheduling

    public init(center: any NotificationCenterScheduling = SystemNotificationCenter()) {
        self.center = center
    }

    public func pending() async -> [NotificationRequestSummary] { await center.pending() }

    public func authorization() async -> NotificationAuthorization { await center.authorization() }

    /// Slots available to nudges given everything else pending.
    public static func budget(pending: [NotificationRequestSummary]) -> Int {
        NudgePlanner.budget(pendingNonNudge: pending.count { !$0.identifier.hasPrefix(prefix) })
    }

    /// Make pending nudge requests match `plan`. Only `eave.nudge.` requests are touched.
    public func apply(_ plan: [PlannedNudge], now: Date) async -> Outcome {
        let pending = await center.pending().filter { $0.identifier.hasPrefix(Self.prefix) }
        let authorization = await center.authorization()
        let wanted = authorization.canSchedule ? plan : []
        let wantedIDs = Set(wanted.map(\.identifier))
        let stale = pending.map(\.identifier).filter { !wantedIDs.contains($0) }
        if !stale.isEmpty { await center.remove(stale) }

        var present = Set(pending.map(\.identifier)).intersection(wantedIDs)
        var added = 0, failed = 0
        for nudge in wanted {
            let summary = NotificationRequestSummary(identifier: nudge.identifier, title: nudge.title, body: nudge.body,
                                                     category: NudgeCategory.identifier(for: nudge.category),
                                                     fireDate: nudge.fireDate)
            if let existing = pending.first(where: { $0.identifier == nudge.identifier }), Self.matches(existing, summary, now: now) {
                continue
            }
            do {
                try await center.add(summary, firingAt: nudge.fireDate, now: now)
                present.insert(nudge.identifier)
                added += 1
            } catch {
                present.remove(nudge.identifier)
                failed += 1
            }
        }
        return Outcome(authorization: authorization, pending: present, added: added, removed: stale.count, failed: failed)
    }

    /// Schedule a test nudge in five seconds. It names no item.
    public func sendTest(now: Date) async throws -> NotificationAuthorization {
        let authorization = await center.authorization()
        guard authorization.canSchedule else { return authorization }
        let request = NotificationRequestSummary(identifier: Self.testPrefix + UUID().uuidString, title: NudgeText.test.title,
                                                 body: NudgeText.test.body, category: NudgeCategory.summary,
                                                 fireDate: now.addingTimeInterval(5))
        try await center.add(request, firingAt: now.addingTimeInterval(5), now: now)
        return authorization
    }

    static func matches(_ existing: NotificationRequestSummary, _ wanted: NotificationRequestSummary, now: Date) -> Bool {
        guard existing.title == wanted.title, existing.body == wanted.body, existing.category == wanted.category,
              let fire = existing.fireDate, let target = wanted.fireDate else { return false }
        if abs(fire.timeIntervalSince(target)) < tolerance { return true }
        // A nudge planned for now that is already pending stays put rather than restarting its short delay.
        return target <= now.addingTimeInterval(tolerance) && fire <= now.addingTimeInterval(2 * tolerance)
    }
}

/// The live `UNUserNotificationCenter` adapter.
public struct SystemNotificationCenter: NotificationCenterScheduling {
    public init() {}

    public func pending() async -> [NotificationRequestSummary] {
        await UNUserNotificationCenter.current().pendingNotificationRequests().map { request in
            let fire: Date? = switch request.trigger {
            case let calendar as UNCalendarNotificationTrigger: calendar.nextTriggerDate()
            case let interval as UNTimeIntervalNotificationTrigger: interval.nextTriggerDate()
            default: nil
            }
            return NotificationRequestSummary(identifier: request.identifier, title: request.content.title,
                                              body: request.content.body,
                                              category: request.content.categoryIdentifier, fireDate: fire)
        }
    }

    public func authorization() async -> NotificationAuthorization {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized, .ephemeral: .authorized
        case .provisional: .provisional
        case .denied: .denied
        default: .notDetermined
        }
    }

    public func add(_ request: NotificationRequestSummary, firingAt date: Date, now: Date) async throws {
        let content = UNMutableNotificationContent()
        content.title = request.title
        content.body = request.body
        content.categoryIdentifier = request.category
        content.threadIdentifier = "eave.nudges"
        content.sound = .default
        content.userInfo = [NudgeCategory.identifierKey: request.identifier]
        let delay = date.timeIntervalSince(now)
        let trigger: UNNotificationTrigger
        if delay > 120 {
            // Calendar triggers follow the wall clock across sleep.
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        } else {
            trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, delay), repeats: false)
        }
        try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: request.identifier,
                                                                               content: content, trigger: trigger))
    }

    public func remove(_ identifiers: [String]) async {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }
}
