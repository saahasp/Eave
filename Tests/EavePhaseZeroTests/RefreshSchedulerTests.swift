import Foundation
import EaveDomain
import EavePlatform
import Synchronization
import Testing

/// A clock the test advances by hand. Sleepers resume once the clock passes their deadline.
private final class ManualClock: RefreshClock {
    private struct Sleeper {
        let id: UUID
        let deadline: Date
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now: Date
        var sleepers: [Sleeper] = []
        var tolerances: [TimeInterval] = []
    }

    private let state: Mutex<State>

    init(_ now: Date) { state = Mutex(State(now: now)) }

    var now: Date { state.withLock { $0.now } }
    var sleeping: Int { state.withLock { $0.sleepers.count } }
    var tolerances: [TimeInterval] { state.withLock { $0.tolerances } }

    func sleep(for seconds: TimeInterval, tolerance: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let cancelled = state.withLock { state -> Bool in
                    state.tolerances.append(tolerance)
                    if Task.isCancelled { return true }
                    state.sleepers.append(.init(id: id, deadline: state.now.addingTimeInterval(seconds),
                                                continuation: continuation))
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let sleeper = state.withLock { state -> Sleeper? in
                guard let index = state.sleepers.firstIndex(where: { $0.id == id }) else { return nil }
                return state.sleepers.remove(at: index)
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(by seconds: TimeInterval) {
        let due = state.withLock { state -> [Sleeper] in
            state.now = state.now.addingTimeInterval(seconds)
            let now = state.now
            let due = state.sleepers.filter { $0.deadline <= now }
            state.sleepers.removeAll { $0.deadline <= now }
            return due
        }
        for sleeper in due { sleeper.continuation.resume() }
    }
}

/// Let timer tasks reach their sleep, or run their action after waking.
@MainActor
private func settle() async {
    for _ in 0..<50 { await Task.yield() }
}

/// Wait, up to two seconds, for timer tasks to reach `condition`.
@MainActor
private func settle(until condition: () -> Bool) async {
    for _ in 0..<2_000 where !condition() {
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(1))
    }
}

private let start = Date(timeIntervalSinceReferenceDate: 820_000_000)

struct RefreshPolicyTests {
    @Test func backoffDoublesToItsCapAndAddsBoundedJitter() {
        let backoff = RefreshBackoff(base: 30, cap: 960, jitter: 10)
        #expect(backoff.delay(afterFailure: 1, random: 0) == 30)
        #expect(backoff.delay(afterFailure: 2, random: 0) == 60)
        #expect(backoff.delay(afterFailure: 6, random: 0) == 960)
        #expect(backoff.delay(afterFailure: 7, random: 0) == 960)
        #expect(backoff.delay(afterFailure: 1_000, random: 0) == 960)
        #expect(backoff.delay(afterFailure: 0, random: 0) == 30)
        #expect(backoff.delay(afterFailure: 1, random: 1) == 40)
        #expect(backoff.delay(afterFailure: 1, random: 7) == 40)
        #expect(backoff.delay(afterFailure: 1, random: -1) == 30)
    }

    @Test func retryAfterSetsAFloorButNeverShortensTheBackoff() {
        let backoff = RefreshBackoff(base: 30, cap: 1_800, jitter: 0)
        #expect(backoff.delay(afterFailure: 1, retryAfter: 120, random: 0) == 120)
        #expect(backoff.delay(afterFailure: 3, retryAfter: 5, random: 0) == 120)
        #expect(backoff.delay(afterFailure: 1, retryAfter: .infinity, random: 0) == 30)
    }

    @Test func retryAfterReadsSecondsAndHTTPDates() {
        let now = Date(timeIntervalSince1970: 1_798_000_000)
        #expect(RetryAfter.seconds("120", now: now) == 120)
        #expect(RetryAfter.seconds(" 7 ", now: now) == 7)
        #expect(RetryAfter.seconds(nil, now: now) == nil)
        #expect(RetryAfter.seconds("", now: now) == nil)
        #expect(RetryAfter.seconds("-5", now: now) == nil)
        #expect(RetryAfter.seconds("soon", now: now) == nil)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let later = formatter.string(from: now.addingTimeInterval(300))
        #expect(RetryAfter.seconds(later, now: now) == 300)
        let earlier = formatter.string(from: now.addingTimeInterval(-300))
        #expect(RetryAfter.seconds(earlier, now: now) == 0)
    }

    @Test func backgroundCadenceIsSlowerAndNeverFasterThanForeground() {
        #expect(RefreshPolicy.google.interval(active: true, lowPower: false) == 600)
        #expect(RefreshPolicy.google.interval(active: false, lowPower: false) == 1_800)
        #expect(RefreshPolicy.google.interval(active: true, lowPower: true) == 1_800)
        #expect(RefreshPolicy.google.interval(active: false, lowPower: true) == 3_600)
        #expect(RefreshPolicy.canvas.interval(active: true, lowPower: false) == 3_600)
        #expect(RefreshPolicy.canvas.interval(active: false, lowPower: false) == 3_600)
        #expect(RefreshPolicy.canvas.interval(active: false, lowPower: true) == 10_800)
        let odd = RefreshPolicy(normal: .init(active: 900, inactive: 60), lowPower: .init(active: 900, inactive: 60),
                                backoff: .init(base: 1, cap: 1, jitter: 0))
        #expect(odd.interval(active: false, lowPower: false) == 900)
    }

    @Test func toleranceIsATenthOfTheDelayWithinBounds() {
        #expect(RefreshPolicy.tolerance(for: 1) == 1)
        #expect(RefreshPolicy.tolerance(for: 600) == 60)
        #expect(RefreshPolicy.tolerance(for: 1_800) == 180)
        #expect(RefreshPolicy.tolerance(for: 10_800) == 300)
    }

    @Test func stateIsDueAfterTheIntervalOrTheRetryTime() {
        var state = RefreshState()
        #expect(state.isDue(at: start, interval: 600))
        #expect(state.nextDue(interval: 600) == nil)
        state.began(at: start)
        #expect(!state.isDue(at: start.addingTimeInterval(599), interval: 600))
        #expect(state.isDue(at: start.addingTimeInterval(600), interval: 600))
        #expect(state.nextDue(interval: 1_800) == start.addingTimeInterval(1_800))

        state.failed(at: start, backoff: .init(base: 30, cap: 960, jitter: 0), random: 0)
        #expect(state.failures == 1)
        #expect(state.blocked(at: start.addingTimeInterval(10)) == start.addingTimeInterval(30))
        #expect(!state.isDue(at: start.addingTimeInterval(10), interval: 0))
        // A passed retry time makes the source due even inside the interval.
        #expect(state.isDue(at: start.addingTimeInterval(30), interval: 600))
        #expect(state.blocked(at: start.addingTimeInterval(30)) == nil)
        state.failed(at: start.addingTimeInterval(30), backoff: .init(base: 30, cap: 960, jitter: 0), random: 0)
        #expect(state.retryAt == start.addingTimeInterval(90))

        state.succeeded()
        #expect(state.failures == 0 && state.retryAt == nil)
        #expect(state.lastAttempt == start)
    }

    @Test func nonTransientFailureEndsAnExpiredBackoffOnly() {
        var state = RefreshState()
        state.failed(at: start, backoff: .init(base: 30, cap: 960, jitter: 0), random: 0)
        state.clearRetry(ifPassedAt: start.addingTimeInterval(10))
        #expect(state.retryAt != nil)
        state.clearRetry(ifPassedAt: start.addingTimeInterval(30))
        #expect(state.retryAt == nil && state.failures == 0)
    }
}

@MainActor
struct RefreshSchedulerTests {
    private func scheduler(_ clock: ManualClock, policy: RefreshPolicy = .google,
                           lowPower: Bool = false) -> RefreshScheduler {
        RefreshScheduler(policy: policy, clock: clock, lowPower: { lowPower }, random: { 0 })
    }

    @Test func armsForTheEarliestDueSourceWithTolerance() async {
        let clock = ManualClock(start)
        let scheduler = scheduler(clock)
        scheduler.isActive = true
        var tasks = RefreshState()
        tasks.began(at: start.addingTimeInterval(-300))
        var calendar = RefreshState()
        calendar.began(at: start.addingTimeInterval(-100))
        var fired = 0
        scheduler.arm(for: [tasks, calendar]) { fired += 1 }
        #expect(scheduler.armedAt == start.addingTimeInterval(300))
        #expect(scheduler.armedTolerance == 30)
        await settle { clock.sleeping == 1 }
        #expect(clock.tolerances == [30])

        clock.advance(by: 299)
        await settle()
        #expect(fired == 0)
        clock.advance(by: 1)
        await settle { fired == 1 }
        #expect(fired == 1)
        #expect(scheduler.armedAt == nil)
    }

    @Test func inactiveAndLowPowerUseTheSlowerCadence() async {
        let clock = ManualClock(start)
        var state = RefreshState()
        state.began(at: start)

        let background = scheduler(clock)
        background.arm(for: [state]) {}
        #expect(background.armedAt == start.addingTimeInterval(1_800))
        #expect(background.armedTolerance == 180)
        #expect(!background.isDue(state))

        let saver = scheduler(clock, lowPower: true)
        saver.arm(for: [state]) {}
        #expect(saver.armedAt == start.addingTimeInterval(3_600))
        saver.isActive = true
        #expect(saver.interval == 1_800)

        let canvas = scheduler(clock, policy: .canvas, lowPower: true)
        canvas.arm(for: [state]) {}
        #expect(canvas.armedAt == start.addingTimeInterval(10_800))
        #expect(canvas.armedTolerance == 300)
        background.cancel()
        saver.cancel()
        canvas.cancel()
    }

    @Test func backgroundTimerKeepsFiringWithoutActivation() async {
        let clock = ManualClock(start)
        let scheduler = scheduler(clock)
        var state = RefreshState()
        var refreshes: [Date] = []
        func tick() {
            if scheduler.isDue(state) {
                state.began(at: scheduler.now)
                refreshes.append(scheduler.now)
            }
            scheduler.arm(for: [state]) { tick() }
        }
        tick()
        for round in 1...4 {
            await settle { clock.sleeping == 1 }
            clock.advance(by: 1_800)
            await settle { refreshes.count == round + 1 }
        }
        #expect(refreshes == (0...4).map { start.addingTimeInterval(Double($0) * 1_800) })
        // No timer ever slept for less than the background cadence.
        #expect(clock.tolerances.allSatisfy { $0 == 180 })
        scheduler.cancel()
    }

    @Test func aDueSourceWaitsTheMinimumDelayInsteadOfSpinning() async {
        let clock = ManualClock(start)
        let scheduler = scheduler(clock)
        var fired = 0
        scheduler.arm(for: [RefreshState()]) { fired += 1 }
        #expect(scheduler.armedAt == start.addingTimeInterval(RefreshScheduler.minimumDelay))
        scheduler.arm(at: start.addingTimeInterval(-60)) { fired += 1 }
        #expect(scheduler.armedAt == start.addingTimeInterval(RefreshScheduler.minimumDelay))
        await settle { clock.sleeping == 1 }
        clock.advance(by: 1)
        await settle { fired == 1 }
        await settle()
        #expect(fired == 1)
    }

    @Test func reArmingAndCancellingReplaceTheTimer() async {
        let clock = ManualClock(start)
        let scheduler = scheduler(clock)
        var first = 0
        var second = 0
        scheduler.arm(at: start.addingTimeInterval(60)) { first += 1 }
        await settle { clock.sleeping == 1 }
        scheduler.arm(at: start.addingTimeInterval(120)) { second += 1 }
        await settle { clock.tolerances.count == 2 }
        await settle()
        #expect(clock.sleeping == 1)
        clock.advance(by: 60)
        await settle()
        #expect(first == 0 && second == 0)
        clock.advance(by: 60)
        await settle { second == 1 }
        #expect(first == 0 && second == 1)

        scheduler.arm(at: start.addingTimeInterval(300)) { first += 1 }
        await settle { clock.sleeping == 1 }
        scheduler.cancel()
        await settle { clock.sleeping == 0 }
        #expect(clock.sleeping == 0)
        clock.advance(by: 600)
        await settle()
        #expect(first == 0)
        scheduler.arm(at: nil) { first += 1 }
        #expect(scheduler.armedAt == nil)
    }

    @Test func failuresBackOffAndHonorRetryAfter() {
        let clock = ManualClock(start)
        let scheduler = scheduler(clock)
        var state = RefreshState()
        scheduler.failed(&state)
        #expect(state.retryAt == start.addingTimeInterval(30))
        scheduler.failed(&state, retryAfter: 600)
        #expect(state.retryAt == start.addingTimeInterval(600))

        let outbox = self.scheduler(clock, policy: .outbox)
        #expect(outbox.retryDate(afterFailure: 1) == start.addingTimeInterval(30))
        #expect(outbox.retryDate(afterFailure: 7) == start.addingTimeInterval(1_800))
        #expect(outbox.retryDate(afterFailure: 1, retryAfter: 90) == start.addingTimeInterval(90))
    }
}

struct ActivationThrottleTests {
    private func mark(_ seconds: TimeInterval, wall: TimeInterval? = nil, zone: String = "America/New_York")
        -> ActivationThrottle.Mark {
        .init(wall: start.addingTimeInterval(wall ?? seconds), continuous: 10_000 + seconds, zone: zone)
    }

    @Test func activationReconcilesAtMostOnceAMinute() {
        var throttle = ActivationThrottle()
        func run(_ mark: ActivationThrottle.Mark) -> Bool { throttle.shouldRun(at: mark) }
        #expect(run(mark(0)))
        #expect(!run(mark(1)))
        #expect(!run(mark(59)))
        #expect(run(mark(60)))
        #expect(!run(mark(100)))
        #expect(run(mark(121)))
    }

    @Test func clockOrTimeZoneChangesBypassTheWindow() {
        var throttle = ActivationThrottle()
        func run(_ mark: ActivationThrottle.Mark) -> Bool { throttle.shouldRun(at: mark) }
        #expect(run(mark(0)))
        #expect(run(mark(10, zone: "Europe/London")))
        #expect(!run(mark(20, zone: "Europe/London")))
        // The wall clock jumped an hour while only 30 s passed.
        #expect(run(mark(30, wall: 3_630, zone: "Europe/London")))
        #expect(!run(mark(31, wall: 3_631, zone: "Europe/London")))
        // A small disagreement is not a clock change.
        #expect(!run(mark(40, wall: 3_643, zone: "Europe/London")))
    }

    @Test func unconditionalWorkRestartsTheWindow() {
        var throttle = ActivationThrottle()
        func run(_ mark: ActivationThrottle.Mark) -> Bool { throttle.shouldRun(at: mark) }
        throttle.ran(at: mark(0))
        #expect(!run(mark(30)))
        #expect(run(mark(61)))
    }
}

struct CalendarAvailabilityTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func instant(day: Int = 15, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: .init(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func account(synced: Date?, connected: Bool = true, restored: Bool = true, error: Bool = false,
                         consent: Bool = false, covers: Bool = true) -> CalendarAvailability.Account {
        .init(restored: restored, connected: connected, hasError: error, requiresConsent: consent, syncedAt: synced,
              coversDay: covers)
    }

    @Test func morningSummaryJudgesFreshnessAtPlanningTimeNotAtTheFireTime() {
        // Planned at 7:30 PM for an 8:30 AM summary tomorrow, ten minutes after a sync.
        let planned = instant(day: 14, 19, 30)
        let fire = instant(8, 30)
        let accounts = [account(synced: planned.addingTimeInterval(-600))]
        #expect(CalendarAvailability.isComplete(accounts, freshAt: planned))
        // Judged at the fire time (the 2.4 behavior), the same sync always looked stale.
        #expect(!CalendarAvailability.isComplete(accounts, freshAt: fire))
        // Even an hour ahead, as the preparation boundary plans it.
        let prepared = fire.addingTimeInterval(-3_600)
        let synced = [account(synced: prepared.addingTimeInterval(-60))]
        #expect(CalendarAvailability.isComplete(synced, freshAt: prepared))
        #expect(!CalendarAvailability.isComplete(synced, freshAt: fire))
    }

    @Test func incompleteAccountsWithholdAvailability() {
        let now = instant(9)
        let fresh = now.addingTimeInterval(-60)
        #expect(!CalendarAvailability.isComplete([], freshAt: now))
        #expect(!CalendarAvailability.isComplete([account(synced: now.addingTimeInterval(-1_800))], freshAt: now))
        #expect(!CalendarAvailability.isComplete([account(synced: fresh, covers: false)], freshAt: now))
        #expect(!CalendarAvailability.isComplete([account(synced: fresh, consent: true)], freshAt: now))
        #expect(!CalendarAvailability.isComplete([account(synced: fresh, error: true)], freshAt: now))
        #expect(!CalendarAvailability.isComplete([account(synced: nil)], freshAt: now))
        #expect(!CalendarAvailability.isComplete([account(synced: fresh), account(synced: fresh, restored: false)],
                                                 freshAt: now))
        // A failed, disconnected account blocks; a quietly disconnected one is skipped.
        #expect(!CalendarAvailability.isComplete([account(synced: fresh), account(synced: nil, connected: false, error: true)],
                                                 freshAt: now))
        #expect(CalendarAvailability.isComplete([account(synced: fresh), account(synced: nil, connected: false)],
                                                freshAt: now))
    }

    @Test func morningAgendaCountsFreeStudyTimeOnlyWhenComplete() {
        let fire = instant(8, 30)
        let busy = [DateInterval(start: instant(10), end: instant(12)), DateInterval(start: instant(14), end: instant(15))]
        let session = [DateInterval(start: instant(20), end: instant(21))]
        let starts = [instant(7), instant(10), instant(11), instant(13)]
        let agenda = MorningAgenda.make(fire: fire, calendar: calendar, eventStarts: starts, busy: busy, sessions: session,
                                        hours: .standard, availabilityComplete: true)
        #expect(agenda.day == GoogleDay(fire, in: calendar.timeZone))
        #expect(agenda.firstEventBeforeNoon == instant(10))
        // 8:30 AM to 10 PM is 13.5 h, less 3 h busy and 1 h planned.
        #expect(agenda.freeStudyMinutes == 570)

        let unknown = MorningAgenda.make(fire: fire, calendar: calendar, eventStarts: [instant(13)], busy: busy,
                                         sessions: [], hours: .standard, availabilityComplete: false)
        #expect(unknown.freeStudyMinutes == nil)
        #expect(unknown.firstEventBeforeNoon == nil)
    }
}
