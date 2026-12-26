import Foundation
import EaveDomain

/// Wall time and sleeping, injected so tests can drive the scheduler without waiting.
public protocol RefreshClock: Sendable {
    var now: Date { get }
    /// Sleep for `seconds`, letting the system defer the wake by up to `tolerance`. Throws on cancellation.
    func sleep(for seconds: TimeInterval, tolerance: TimeInterval) async throws
}

/// The system clock. `Task.sleep` uses the continuous clock, so a deadline that passes during sleep fires on wake.
public struct SystemRefreshClock: RefreshClock {
    public init() {}

    public var now: Date { Date() }

    public func sleep(for seconds: TimeInterval, tolerance: TimeInterval) async throws {
        try await Task.sleep(for: .seconds(seconds), tolerance: .seconds(tolerance))
    }
}

/// One source's automatic refresh timing: the cadence for the current mode, backoff, and a single one-shot timer
/// with tolerance (ADR 0015). Owners keep a `RefreshState` per source and ask the scheduler when it's due.
@MainActor
public final class RefreshScheduler {
    public let policy: RefreshPolicy
    /// Whether Eave is frontmost. Owners re-arm after changing it.
    public var isActive = false
    /// When the armed timer is due, for diagnostics and tests.
    public private(set) var armedAt: Date?
    public private(set) var armedTolerance: TimeInterval?

    private let clock: any RefreshClock
    private let lowPower: @Sendable () -> Bool
    private let random: @Sendable () -> Double
    private var timer: Task<Void, Never>?
    private var generation = 0

    /// The shortest wait, so a due time that has already passed never spins.
    public static let minimumDelay: TimeInterval = 1

    public init(policy: RefreshPolicy, clock: any RefreshClock = SystemRefreshClock(),
                lowPower: @escaping @Sendable () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled },
                random: @escaping @Sendable () -> Double = { Double.random(in: 0...1) }) {
        self.policy = policy
        self.clock = clock
        self.lowPower = lowPower
        self.random = random
    }

    public var now: Date { clock.now }

    /// The automatic interval for the current mode and power state.
    public var interval: TimeInterval { policy.interval(active: isActive, lowPower: lowPower()) }

    public func isDue(_ state: RefreshState) -> Bool { state.isDue(at: now, interval: interval) }

    /// Record a transient failure on `state` and back off.
    public func failed(_ state: inout RefreshState, retryAfter: TimeInterval? = nil) {
        state.failed(at: now, backoff: policy.backoff, retryAfter: retryAfter, random: random())
    }

    /// When to retry after the `failures`th consecutive failure, for owners that persist their own retry times.
    public func retryDate(afterFailure failures: Int, retryAfter: TimeInterval? = nil) -> Date {
        now.addingTimeInterval(policy.backoff.delay(afterFailure: failures, retryAfter: retryAfter, random: random()))
    }

    /// Arm the timer for the earliest due time among `states`. A state that is already due fires after the minimum
    /// delay. With no states the timer is cancelled.
    public func arm(for states: [RefreshState], action: @escaping @MainActor () -> Void) {
        let interval = interval
        let dates = states.map { $0.nextDue(interval: interval) ?? now }
        arm(at: dates.min(), action: action)
    }

    /// Arm a one-shot timer for `date`, replacing any earlier one. `nil` cancels.
    public func arm(at date: Date?, action: @escaping @MainActor () -> Void) {
        cancel()
        guard let date else { return }
        let delay = max(Self.minimumDelay, date.timeIntervalSince(now))
        let tolerance = RefreshPolicy.tolerance(for: delay)
        armedAt = now.addingTimeInterval(delay)
        armedTolerance = tolerance
        generation += 1
        let armed = generation
        let clock = clock
        timer = Task { [weak self] in
            do { try await clock.sleep(for: delay, tolerance: tolerance) } catch { return }
            guard let self, !Task.isCancelled, self.generation == armed else { return }
            self.timer = nil
            self.armedAt = nil
            self.armedTolerance = nil
            action()
        }
    }

    public func cancel() {
        timer?.cancel()
        timer = nil
        armedAt = nil
        armedTolerance = nil
    }
}
