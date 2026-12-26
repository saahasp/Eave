import Foundation
import EaveDomain

public struct FocusNotificationPlan: Equatable, Sendable {
    public let identifier: String
    public let delay: TimeInterval
    public let isBreak: Bool
    public let alert: FocusAlert
    public let audible: Bool
    public let title: String
    public let body: String

    public static func schedule(timer: FocusTimer, at sample: TimerSample, settings: FocusSettings) -> [Self] {
        guard settings.notificationsEnabled else { return [] }
        var current = timer
        var now = sample
        var plans: [Self] = []
        while let plan = Self(timer: current, at: now, enabled: true,
                              audible: settings.sound(for: current.completionAlert) != .muted,
                              settings: settings, offset: now.wallTime.timeIntervalSince(sample.wallTime)) {
            plans.append(plan)
            // Step just beyond the boundary so subtracting large uptime values
            // cannot leave a fractional tick on the simulated interval.
            let boundary = plan.delay + 0.00001
            now = TimerSample(wallTime: sample.wallTime.addingTimeInterval(boundary),
                              elapsedTime: sample.elapsedTime + boundary, bootID: sample.bootID)
            guard current.settle(at: now, settings: settings) != nil else { break }
        }
        return plans
    }

    public static func identifier(for sessionID: UUID) -> String {
        "eave.focus.\(sessionID.uuidString)"
    }

    public init?(timer: FocusTimer, at sample: TimerSample, enabled: Bool, audible: Bool = true, settings: FocusSettings = .init(), offset: TimeInterval = 0) {
        let remaining = timer.remaining(at: sample)
        guard enabled, timer.phase == .running, remaining > 0, let id = timer.sessionID else {
            return nil
        }
        identifier = Self.identifier(for: id)
        delay = remaining + offset
        isBreak = timer.interval != .focus
        alert = timer.completionAlert
        self.audible = audible
        let round = timer.mode == .pomodoro ? " · Round \(timer.round) of \(timer.totalRounds)" : ""
        title = timer.completionTitle + round
        if let next = timer.nextDescription(settings: settings) {
            body = "Next up · \(next)"
        } else {
            body = timer.mode == .pomodoro ? "Pomodoro cycle complete." : "Your focus session has ended."
        }
    }
}
