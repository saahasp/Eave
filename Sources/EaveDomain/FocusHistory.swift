import Foundation

/// Why a recorded interval ended. Separate from ``FocusCompletionReason`` so timer snapshots keep their
/// existing encoding; see ADR 0007.
public enum FocusHistoryReason: String, Codable, CaseIterable, Sendable {
    case elapsed
    case manual
    case skipped
    /// A running or paused interval was discarded by reset or restart after it had run.
    case interrupted

    init(_ reason: FocusCompletionReason) {
        switch reason {
        case .elapsed: self = .elapsed
        case .manual: self = .manual
        case .skipped: self = .skipped
        }
    }
}

/// A Google Tasks reference captured when a linked session started. History keeps it after the task changes or is deleted.
public struct FocusHistoryTask: Hashable, Sendable {
    public let connection: UUID?
    public let link: FocusTaskLink

    public init(connection: UUID?, link: FocusTaskLink) {
        self.connection = connection
        self.link = link
    }
}

public struct FocusHistoryEntry: Equatable, Identifiable, Sendable {
    public var id: UUID { intervalID }

    public let intervalID: UUID
    public let mode: FocusMode
    public let kind: FocusInterval
    public let reason: FocusHistoryReason
    public let round: Int
    public let startedAt: Date?
    public let endedAt: Date
    /// The interval's planned length when it ended, including any extension (ADR 0012).
    public let plannedSeconds: TimeInterval
    public let activeSeconds: TimeInterval
    /// The end was committed after the fact, at launch, wake or a late reconciliation.
    public let recovered: Bool
    public let task: FocusHistoryTask?
    /// A linked Canvas item and its course code at start (schema v4, ADR 0008).
    public let canvas: CanvasFocusLink?
    public let title: String?

    public init(intervalID: UUID, mode: FocusMode, kind: FocusInterval, reason: FocusHistoryReason, round: Int,
                startedAt: Date?, endedAt: Date, plannedSeconds: TimeInterval, activeSeconds: TimeInterval,
                recovered: Bool, task: FocusHistoryTask?, canvas: CanvasFocusLink? = nil, title: String?) {
        self.intervalID = intervalID
        self.mode = mode
        self.kind = kind
        self.reason = reason
        self.round = round
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.plannedSeconds = plannedSeconds
        self.activeSeconds = min(plannedSeconds, max(0, activeSeconds))
        self.recovered = recovered
        self.task = task
        self.canvas = canvas
        self.title = title
    }
}

public enum FocusHistory {
    /// An end committed this long after it occurred was not observed live.
    public static let recoveryThreshold: TimeInterval = 5

    /// Derive the intervals that a single committed timer transition finished.
    ///
    /// - Parameters:
    ///   - settled: intervals completed while resolving automatic boundaries, oldest first.
    ///   - base: the timer after settling, before the user's operation.
    ///   - next: the timer about to be committed.
    public static func entries(settled: [FocusTimer], base: FocusTimer, next: FocusTimer,
                               at sample: TimerSample) -> [FocusHistoryEntry] {
        var entries = settled.compactMap { timer -> FocusHistoryEntry? in
            guard let id = timer.sessionID, let end = timer.completedAt else { return nil }
            return entry(for: timer, id: id, reason: .elapsed, endedAt: end,
                         active: timer.duration, at: sample)
        }
        guard base.phase == .running || base.phase == .paused, let id = base.sessionID else { return entries }
        if next.sessionID == id {
            guard next.phase == .completed, let reason = next.completionReason, let end = next.completedAt else { return entries }
            let active = reason == .elapsed ? base.duration : base.activeSeconds(at: sample)
            entries.append(entry(for: base, id: id, reason: FocusHistoryReason(reason), endedAt: end, active: active, at: sample))
        } else {
            let active = base.activeSeconds(at: sample)
            if active > 0 {
                entries.append(entry(for: base, id: id, reason: .interrupted, endedAt: sample.wallTime,
                                     active: active, at: sample))
            }
        }
        return entries
    }

    private static func entry(for timer: FocusTimer, id: UUID, reason: FocusHistoryReason, endedAt: Date,
                              active: TimeInterval, at sample: TimerSample) -> FocusHistoryEntry {
        let isFocus = timer.interval == .focus
        return FocusHistoryEntry(
            intervalID: id, mode: timer.mode, kind: timer.interval, reason: reason, round: timer.round,
            startedAt: timer.intervalStartedAt, endedAt: endedAt, plannedSeconds: timer.duration,
            activeSeconds: active, recovered: sample.wallTime.timeIntervalSince(endedAt) >= recoveryThreshold,
            task: isFocus ? timer.linkedTask.map { FocusHistoryTask(connection: timer.linkedConnection, link: $0) } : nil,
            canvas: isFocus ? timer.linkedCanvas : nil,
            title: isFocus ? timer.objective : nil
        )
    }
}
