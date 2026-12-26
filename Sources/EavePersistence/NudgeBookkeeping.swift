import Foundation
import EaveDomain

/// Pure nudge log transitions (ADR 0010). The store applies the returned entries.
public enum NudgeBookkeeping {
    public static let retention: TimeInterval = 14 * 86_400

    /// Scheduled entries whose fire time has passed and whose request is no longer pending, marked delivered at
    /// their fire time. Notification Center delivers due requests after sleep and quit, so this is the conservative
    /// signal: it can count a dismissed or suppressed request but never schedules an identity twice.
    public static func inferDeliveries(_ log: [NudgeLogEntry], pending: Set<String>, now: Date) -> [NudgeLogEntry] {
        log.compactMap { entry in
            guard entry.state == .scheduled, entry.fireDate <= now, !pending.contains(entry.identifier) else { return nil }
            var delivered = entry
            delivered.state = .delivered
            delivered.deliveredAt = entry.fireDate
            return delivered
        }
    }

    /// Delivered notifications with their delivery times, for the planner and the daily cap.
    public static func delivered(_ log: [NudgeLogEntry]) -> [String: Date] {
        Dictionary(log.compactMap { entry in
            entry.state == .delivered && entry.group == nil ? (entry.identifier, entry.deliveredAt ?? entry.fireDate) : nil
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Heads-ups delivered inside a coalesced notification.
    public static func covered(_ log: [NudgeLogEntry]) -> Set<String> {
        Set(log.filter { $0.state == .delivered && $0.group != nil }.map(\.identifier))
    }

    /// Log changes after applying `plan`: planned nudges that are now pending become scheduled, with a row for each
    /// member of a coalesced heads-up, and future scheduled entries that left the plan become cancelled.
    public static func record(plan: [PlannedNudge], pending: Set<String>, previous: [NudgeLogEntry], now: Date) -> [NudgeLogEntry] {
        let planned = Set(plan.flatMap { [$0.identifier] + $0.members })
        let scheduled = plan.filter { pending.contains($0.identifier) }.flatMap { nudge in
            [NudgeLogEntry(identifier: nudge.identifier, kind: nudge.kind, fireDate: nudge.fireDate, state: .scheduled,
                           references: nudge.references)]
                + nudge.members.map {
                    NudgeLogEntry(identifier: $0, kind: nudge.kind, fireDate: nudge.fireDate, state: .scheduled,
                                  references: [], group: nudge.identifier)
                }
        }
        let cancelled = previous.compactMap { entry -> NudgeLogEntry? in
            guard entry.state == .scheduled, entry.fireDate > now, !planned.contains(entry.identifier) else { return nil }
            var cancelled = entry
            cancelled.state = .cancelled
            return cancelled
        }
        return scheduled + cancelled
    }

    /// A delivery seen directly, for example a foreground presentation.
    public static func presented(_ identifier: String, in log: [NudgeLogEntry], at date: Date) -> NudgeLogEntry? {
        guard var entry = log.first(where: { $0.identifier == identifier }), entry.state != .delivered else { return nil }
        entry.state = .delivered
        entry.deliveredAt = date
        return entry
    }
}
