import Foundation

// Pure presentation logic for Settings, the Tasks page and Canvas settings (2.3.x settings-tasks polish).

// MARK: Search

/// A whitespace-separated search. Every term must appear in at least one field, ignoring case and diacritics.
public struct SearchQuery: Equatable, Sendable {
    public let terms: [String]

    public init(_ text: String) {
        terms = text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    public var isEmpty: Bool { terms.isEmpty }

    public func matches(_ fields: [String?]) -> Bool {
        guard !terms.isEmpty else { return true }
        let present = fields.compactMap { $0 }.filter { !$0.isEmpty }
        return terms.allSatisfy { term in present.contains { $0.localizedStandardContains(term) } }
    }

    public func matches(_ fields: String?...) -> Bool { matches(fields) }
}

// MARK: Keyboard list navigation

public enum ListNavigation {
    /// The row selected after moving `offset` rows from `current`. Moving down from no selection selects the first
    /// row and moving up selects the last. Movement stops at either end. Returns nil only for an empty list.
    public static func step<ID: Hashable>(from current: ID?, by offset: Int, in ids: [ID]) -> ID? {
        guard !ids.isEmpty else { return nil }
        guard let current, let index = ids.firstIndex(of: current) else {
            return offset >= 0 ? ids.first : ids.last
        }
        return ids[min(ids.count - 1, max(0, index + offset))]
    }

    /// Keep a selection only while its row is still visible.
    public static func retained<ID: Hashable>(_ current: ID?, in ids: [ID]) -> ID? {
        guard let current, ids.contains(current) else { return nil }
        return current
    }
}

// MARK: Account status

/// One account's status row in Settings → Accounts: a health state, a detail line, the last sync and a single
/// primary action. Health is always shown with text and a symbol, never color alone.
public struct AccountStatus: Equatable, Sendable {
    public enum Health: Equatable, Sendable {
        case connected, syncing, connecting, attention, error, disconnected
    }

    public enum Action: Equatable, Sendable {
        case setUp, connect, reconnect, refresh, cancel, grantAccess, openSystemSettings
    }

    /// macOS permission states for system-provided accounts such as Reminders.
    public enum SystemAccess: Equatable, Sendable {
        case granted, notRequested, denied, restricted
    }

    public let health: Health
    public let detail: String?
    public let lastSynced: Date?
    public let action: Action?

    public init(health: Health, detail: String? = nil, lastSynced: Date? = nil, action: Action?) {
        self.health = health
        self.detail = detail
        self.lastSynced = lastSynced
        self.action = action
    }

    /// A synced account: Google or Canvas.
    /// - Parameters:
    ///   - configured: false when the account needs setup, such as a Google OAuth client, before it can connect.
    ///   - error: the latest sync failure, shown as the detail.
    ///   - errorNeedsReconnect: the failure can only be fixed by connecting again, such as a revoked Canvas feed.
    public static func synced(configured: Bool = true, connected: Bool, busy: Bool = false, authorizing: Bool = false,
                              requiresConsent: Bool = false, error: String? = nil, errorNeedsReconnect: Bool = false,
                              lastSynced: Date? = nil) -> Self {
        if authorizing { return .init(health: .connecting, detail: "Finish signing in in your browser.", action: .cancel) }
        guard connected else {
            if !configured { return .init(health: .disconnected, detail: error, action: .setUp) }
            if busy { return .init(health: .connecting, detail: error, action: nil) }
            return .init(health: error == nil ? .disconnected : .error, detail: error, action: .connect)
        }
        if requiresConsent || errorNeedsReconnect {
            return .init(health: .attention, detail: error, lastSynced: lastSynced, action: .reconnect)
        }
        if busy { return .init(health: .syncing, detail: nil, lastSynced: lastSynced, action: .refresh) }
        if let error { return .init(health: .error, detail: error, lastSynced: lastSynced, action: .refresh) }
        return .init(health: .connected, lastSynced: lastSynced, action: .refresh)
    }

    /// A system-provided account, such as Apple Reminders, connected through a macOS permission.
    public static func system(_ access: SystemAccess, requesting: Bool = false, detail: String? = nil) -> Self {
        switch access {
        case .granted: .init(health: .connected, detail: detail, action: nil)
        case .notRequested: .init(health: requesting ? .connecting : .disconnected, detail: detail,
                                  action: requesting ? nil : .grantAccess)
        case .denied: .init(health: .error, detail: detail ?? "Access is off in System Settings → Privacy & Security.",
                            action: .openSystemSettings)
        case .restricted: .init(health: .error, detail: detail ?? "Access is restricted on this Mac.", action: nil)
        }
    }

    public var title: String {
        switch health {
        case .connected: "Connected"
        case .syncing: "Syncing…"
        case .connecting: "Connecting…"
        case .attention: "Needs reconnecting"
        case .error: "Error"
        case .disconnected: "Not connected"
        }
    }

    public var symbol: String {
        switch health {
        case .connected: "checkmark.circle.fill"
        case .syncing, .connecting: "arrow.triangle.2.circlepath"
        case .attention: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        case .disconnected: "circle.dashed"
        }
    }

    public var actionTitle: String? {
        switch action {
        case .setUp: "Set Up…"
        case .connect: "Connect…"
        case .reconnect: "Reconnect…"
        case .refresh: "Refresh"
        case .cancel: "Cancel"
        case .grantAccess: "Grant Access…"
        case .openSystemSettings: "Open System Settings…"
        case nil: nil
        }
    }

    /// "Synced just now", "Synced 5 min ago" or "Synced 3 h ago". Older syncs use the abbreviated date.
    public func lastSyncedText(now: Date, calendar: Calendar = .autoupdatingCurrent) -> String? {
        guard let lastSynced else { return nil }
        let seconds = max(0, now.timeIntervalSince(lastSynced))
        if seconds < 60 { return "Synced just now" }
        if seconds < 3_600 { return "Synced \(Int(seconds / 60)) min ago" }
        if seconds < 24 * 3_600 { return "Synced \(Int(seconds / 3_600)) h ago" }
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened)
        style.timeZone = calendar.timeZone
        return "Synced \(lastSynced.formatted(style))"
    }

    /// The row's VoiceOver label: health, detail and last sync.
    public func accessibilityText(now: Date) -> String {
        [title, detail, lastSyncedText(now: now)].compactMap { $0 }.joined(separator: ". ")
    }
}

// MARK: Pending write indicators

/// How a queued Google write appears on its row: a symbol and words, with color only as a supplement.
public enum PendingWriteIndicator: Equatable, Sendable {
    case pending, conflict, attention, blocked

    public init(_ state: GoogleMutation.State, allowed: Bool) {
        guard allowed else { self = .blocked; return }
        switch state {
        case .pending, .sending: self = .pending
        case .conflict: self = .conflict
        case .uncertain, .failed: self = .attention
        }
    }

    public var title: String {
        switch self {
        case .pending: "Sync pending"
        case .conflict: "Conflict"
        case .attention: "Needs attention"
        case .blocked: "Blocked"
        }
    }

    /// The full row text, pointing to Sync Activity when action is needed.
    public var summary: String { self == .pending ? title : "\(title) · see Sync Activity" }

    public var symbol: String {
        switch self {
        case .pending: "arrow.triangle.2.circlepath"
        case .conflict: "exclamationmark.triangle.fill"
        case .attention: "exclamationmark.circle.fill"
        case .blocked: "lock.fill"
        }
    }

    public var needsAction: Bool { self != .pending }
}

// MARK: Preference resets

extension FocusSettings {
    /// Settings → Focus → Reset to Defaults: every Focus tab preference returns to its default. The menu bar
    /// time (General) and the focus-notification permission choice are kept. History is stored elsewhere and
    /// never touched.
    public func resettingFocusPreferences() -> FocusSettings {
        FocusSettings(notificationsEnabled: notificationsEnabled, showMenuBarTime: showMenuBarTime)
    }

    /// Whether Reset to Defaults would change anything, comparing effective values.
    public var focusPreferencesAreDefault: Bool {
        let reset = resettingFocusPreferences()
        return focusMinutes == reset.focusMinutes && shortBreakMinutes == reset.shortBreakMinutes
            && longBreakMinutes == reset.longBreakMinutes && rounds == reset.rounds
            && pomodoroMinutes == reset.pomodoroMinutes
            && automaticallyStarts(.shortBreak) == reset.automaticallyStarts(.shortBreak)
            && automaticallyStarts(.focus) == reset.automaticallyStarts(.focus)
            && presets == reset.presets
            && FocusAlert.allCases.allSatisfy { sound(for: $0) == reset.sound(for: $0) }
    }
}

// MARK: Canvas courses

/// One course in Settings → Accounts → Canvas: its label, any custom name and its open assignment counts.
public struct CanvasCourseSummary: Equatable, Identifiable, Sendable {
    public let course: CanvasCourse
    public let label: String
    public let customName: String?
    /// Open assignments due from now on, including those beyond the next week.
    public let upcoming: Int
    /// Open assignments in the 48-hour overdue window.
    public let overdue: Int
    public let next: DueDeadline?

    public var id: String { course.key }
}

extension CanvasPreferences {
    /// Every course in the feed, in label order, with open assignment counts by the ADR 0009 placement policy.
    /// Done marks and the connection baseline apply; calendar events never count as assignments.
    public func courseSummaries(_ snapshot: CanvasSnapshot, connection: UUID, now: Date,
                                calendar: Calendar) -> [CanvasCourseSummary] {
        let placed = placed(snapshot.assignments, connection: connection, now: now, calendar: calendar)
        return snapshot.courses.map { course in
            let items = placed.filter { $0.item.course?.key == course.key }
            let upcoming = items.filter { $0.group != .overdue && $0.group != .past }
            let next = upcoming.map(\.item).sorted {
                DueWork.precedes(($0.deadline, $0.displayTitle), ($1.deadline, $1.displayTitle), in: calendar.timeZone)
            }.first?.deadline
            return CanvasCourseSummary(
                course: course,
                label: courseLabel(for: course.code, courseID: course.id) ?? course.code,
                customName: courseName(for: course.code, courseID: course.id),
                upcoming: upcoming.count,
                overdue: items.count { $0.group == .overdue },
                next: next)
        }
        .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }
}
