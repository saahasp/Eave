import Foundation

// Refresh cadence, backoff and per-source bookkeeping (ADR 0015).

/// Capped exponential backoff with additive jitter. `Retry-After` sets a floor on the delay.
public struct RefreshBackoff: Equatable, Sendable {
    /// The delay after the first failure.
    public let base: TimeInterval
    /// The longest delay before jitter.
    public let cap: TimeInterval
    /// Added jitter, scaled by a random fraction in 0...1.
    public let jitter: TimeInterval

    public init(base: TimeInterval, cap: TimeInterval, jitter: TimeInterval) {
        self.base = base
        self.cap = cap
        self.jitter = jitter
    }

    /// The delay after the `failures`th consecutive failure (1 for the first).
    public func delay(afterFailure failures: Int, retryAfter: TimeInterval? = nil, random: Double) -> TimeInterval {
        // 2^20 already exceeds every cap; bounding the exponent keeps the arithmetic finite.
        let exponent = Double(min(max(failures, 1), 20) - 1)
        var delay = min(cap, base * pow(2, exponent)) + jitter * min(max(random, 0), 1)
        if let retryAfter, retryAfter.isFinite { delay = max(delay, retryAfter) }
        return delay
    }
}

/// How often a source refreshes itself while Eave is frontmost and while it isn't, normally and in Low Power Mode.
public struct RefreshPolicy: Equatable, Sendable {
    public struct Cadence: Equatable, Sendable {
        public let active: TimeInterval
        public let inactive: TimeInterval

        public init(active: TimeInterval, inactive: TimeInterval) {
            self.active = active
            self.inactive = inactive
        }
    }

    public let normal: Cadence
    public let lowPower: Cadence
    public let backoff: RefreshBackoff

    public init(normal: Cadence, lowPower: Cadence, backoff: RefreshBackoff) {
        self.normal = normal
        self.lowPower = lowPower
        self.backoff = backoff
    }

    /// The automatic interval. Background refresh is never faster than the frontmost cadence.
    public func interval(active: Bool, lowPower: Bool) -> TimeInterval {
        let cadence = lowPower ? self.lowPower : normal
        return active ? cadence.active : max(cadence.active, cadence.inactive)
    }

    /// Timer tolerance for a wake `delay` from now: 10% of it, between 1 s and 5 minutes.
    public static func tolerance(for delay: TimeInterval) -> TimeInterval {
        min(300, max(1, delay / 10))
    }

    /// Google Tasks and Calendar, per account.
    public static let google = RefreshPolicy(normal: .init(active: 600, inactive: 1_800),
                                             lowPower: .init(active: 1_800, inactive: 3_600),
                                             backoff: .init(base: 30, cap: 960, jitter: 10))
    /// The Canvas calendar feed (ADR 0008).
    public static let canvas = RefreshPolicy(normal: .init(active: 3_600, inactive: 3_600),
                                             lowPower: .init(active: 10_800, inactive: 10_800),
                                             backoff: .init(base: 300, cap: 21_600, jitter: 30))
    /// Google outbox retries. Entries carry their own retry time, so only the backoff applies.
    public static let outbox = RefreshPolicy(normal: .init(active: 0, inactive: 0), lowPower: .init(active: 0, inactive: 0),
                                             backoff: .init(base: 30, cap: 1_800, jitter: 8))
}

/// One source's attempt and failure bookkeeping.
public struct RefreshState: Equatable, Sendable {
    public private(set) var lastAttempt: Date?
    public private(set) var failures = 0
    /// The earliest automatic retry after a failure.
    public private(set) var retryAt: Date?

    public init() {}

    /// Whether an automatic refresh is due: the retry time has passed after a failure, or the interval since the
    /// last attempt has.
    public func isDue(at now: Date, interval: TimeInterval) -> Bool {
        if let retryAt { return now >= retryAt }
        guard let lastAttempt else { return true }
        return now.timeIntervalSince(lastAttempt) >= interval
    }

    /// When the next automatic refresh is due, or `nil` when it already is.
    public func nextDue(interval: TimeInterval) -> Date? {
        retryAt ?? lastAttempt?.addingTimeInterval(interval)
    }

    /// A retry time that hasn't passed yet blocks automatic attempts (and Google's manual ones).
    public func blocked(at now: Date) -> Date? {
        retryAt.flatMap { $0 > now ? $0 : nil }
    }

    public mutating func began(at now: Date) { lastAttempt = now }

    public mutating func succeeded() {
        failures = 0
        retryAt = nil
    }

    /// A transient failure: back off from `now`.
    public mutating func failed(at now: Date, backoff: RefreshBackoff, retryAfter: TimeInterval? = nil, random: Double) {
        failures = min(failures + 1, 20)
        retryAt = now.addingTimeInterval(backoff.delay(afterFailure: failures, retryAfter: retryAfter, random: random))
    }

    /// A non-transient failure after the retry time passed ends that backoff, so the next transient failure starts
    /// from the base delay again.
    public mutating func clearRetry(ifPassedAt now: Date) {
        if let retryAt, retryAt <= now {
            self.retryAt = nil
            failures = 0
        }
    }

    public mutating func reset() { self = RefreshState() }
}

/// The HTTP `Retry-After` header: delta-seconds or an IMF-fixdate.
public enum RetryAfter {
    /// Seconds to wait from `now`, or `nil` when the header is absent or unreadable. Past dates give 0.
    public static func seconds(_ header: String?, now: Date) -> TimeInterval? {
        guard let text = header?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        if let seconds = TimeInterval(text) { return seconds.isFinite && seconds >= 0 ? seconds : nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: text) else { return nil }
        return max(0, date.timeIntervalSince(now))
    }
}

/// Limits activation-triggered reconciliation to once a minute unless the clock or time zone changed (ADR 0015).
public struct ActivationThrottle: Equatable, Sendable {
    public struct Mark: Equatable, Sendable {
        /// Wall time.
        public let wall: Date
        /// A clock that includes sleep, in seconds.
        public let continuous: TimeInterval
        public let zone: String

        public init(wall: Date, continuous: TimeInterval, zone: String) {
            self.wall = wall
            self.continuous = continuous
            self.zone = zone
        }
    }

    public let interval: TimeInterval
    /// Disagreement between the wall and continuous clocks treated as a clock change.
    public let clockSlack: TimeInterval
    public private(set) var last: Mark?

    public init(interval: TimeInterval = 60, clockSlack: TimeInterval = 5) {
        self.interval = interval
        self.clockSlack = clockSlack
    }

    /// Whether activation work should run at `mark`. Running records the mark.
    public mutating func shouldRun(at mark: Mark) -> Bool {
        guard let last else {
            self.last = mark
            return true
        }
        let elapsed = mark.continuous - last.continuous
        let wallElapsed = mark.wall.timeIntervalSince(last.wall)
        let changed = mark.zone != last.zone || abs(wallElapsed - elapsed) > clockSlack || elapsed < 0
        guard changed || elapsed >= interval else { return false }
        self.last = mark
        return true
    }

    /// Unconditional work (wake, clock or time zone change) ran at `mark`.
    public mutating func ran(at mark: Mark) { last = mark }
}
