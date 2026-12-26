import Foundation
import EaveDomain
import Testing

// Eave 2.6 · Notch Platform, focus tools stream: stopwatch math, keep-awake decisions, automation transitions, the
// duration slider and the mini weekly chart. All synthetic.

/// A clock under test control: wall time and monotonic time move separately, like a clock change or a restart.
private struct TestClock {
    var wall = Date(timeIntervalSince1970: 1_800_000_000)
    var monotonic: TimeInterval = 5_000
    var boot = "boot-a"

    var sample: TimerSample { TimerSample(wallTime: wall, elapsedTime: monotonic, bootID: boot) }

    mutating func advance(_ seconds: TimeInterval) {
        wall += seconds
        monotonic += seconds
    }
}

@Suite struct NotchStopwatchTests {
    @Test func countsUpWhileRunningAndHoldsWhilePaused() {
        var clock = TestClock()
        var watch = Stopwatch()
        #expect(watch.isIdle)
        watch.start(at: clock.sample)
        clock.advance(65)
        #expect(watch.elapsed(at: clock.sample) == 65)
        watch.pause(at: clock.sample)
        #expect(watch.isPaused)
        clock.advance(600)
        #expect(watch.elapsed(at: clock.sample) == 65)
        watch.start(at: clock.sample)
        clock.advance(10)
        #expect(watch.elapsed(at: clock.sample) == 75)
    }

    @Test func aWallClockChangeOnTheSameBootDoesNotMoveIt() {
        var clock = TestClock()
        var watch = Stopwatch()
        watch.start(at: clock.sample)
        clock.advance(120)
        clock.wall -= 3_600 // The clock is set back an hour.
        #expect(watch.elapsed(at: clock.sample) == 120)
        clock.wall += 7_200 // And then forward two.
        #expect(watch.elapsed(at: clock.sample) == 120)
    }

    @Test func survivesARelaunchThroughItsPersistedAnchors() throws {
        var clock = TestClock()
        var watch = Stopwatch()
        watch.start(at: clock.sample)
        clock.advance(30)
        watch.lap(at: clock.sample)
        clock.advance(15)
        let data = try JSONEncoder().encode(watch)
        // Relaunch on the same boot, with a time zone or clock change while Eave was closed.
        clock.advance(100)
        clock.wall -= 900
        let restored = try JSONDecoder().decode(Stopwatch.self, from: data)
        #expect(restored == watch)
        #expect(restored.isRunning)
        #expect(restored.elapsed(at: clock.sample) == 145)
        #expect(restored.lapTotals == [30])
    }

    @Test func afterARestartItFallsBackToWallTimeAndNeverGoesNegative() {
        var clock = TestClock()
        var watch = Stopwatch()
        watch.start(at: clock.sample)
        clock.advance(50)
        watch.pause(at: clock.sample)
        watch.start(at: clock.sample)
        // Restart: a new boot, the monotonic clock begins again near zero.
        clock.boot = "boot-b"
        clock.monotonic = 12
        clock.wall += 40
        #expect(watch.elapsed(at: clock.sample) == 90)
        // A clock set behind the anchor clamps the running segment at zero; accumulated time stays.
        clock.wall -= 3_600
        #expect(watch.elapsed(at: clock.sample) == 50)
    }

    @Test func aMonotonicClockBehindItsAnchorUsesWallTime() {
        var clock = TestClock()
        var watch = Stopwatch()
        watch.start(at: clock.sample)
        clock.monotonic -= 100
        clock.wall += 20
        #expect(watch.elapsed(at: clock.sample) == 20)
    }

    @Test func lapsRecordSplitsNewestFirstAndOnlyWhileRunning() {
        var clock = TestClock()
        var watch = Stopwatch()
        watch.lap(at: clock.sample)
        #expect(watch.lapTotals.isEmpty)
        watch.start(at: clock.sample)
        clock.advance(10)
        watch.lap(at: clock.sample)
        clock.advance(25)
        watch.lap(at: clock.sample)
        clock.advance(4)
        #expect(watch.laps.map(\.number) == [2, 1])
        #expect(watch.laps.map(\.split) == [25, 10])
        #expect(watch.laps.map(\.total) == [35, 10])
        #expect(watch.currentLap(at: clock.sample) == 4)
        watch.pause(at: clock.sample)
        watch.lap(at: clock.sample)
        #expect(watch.lapTotals.count == 2)
    }

    @Test func lapsAreCappedAndResetClearsEverything() {
        var clock = TestClock()
        var watch = Stopwatch()
        watch.start(at: clock.sample)
        for _ in 0..<(Stopwatch.maximumLaps + 5) {
            clock.advance(1)
            watch.lap(at: clock.sample)
        }
        #expect(watch.lapTotals.count == Stopwatch.maximumLaps)
        watch.reset()
        #expect(watch.isIdle)
        #expect(watch == Stopwatch())
    }

    @Test func startingTwiceKeepsTheFirstAnchor() {
        var clock = TestClock()
        var watch = Stopwatch()
        watch.start(at: clock.sample)
        clock.advance(10)
        watch.start(at: clock.sample)
        #expect(watch.elapsed(at: clock.sample) == 10)
    }

    @Test func formatsWithAndWithoutTenths() {
        #expect(Stopwatch.text(5.36, tenths: true) == "0:05.3")
        #expect(Stopwatch.text(754.59, tenths: true) == "12:34.5")
        #expect(Stopwatch.text(3_723.4, tenths: true) == "1:02:03.4")
        #expect(Stopwatch.text(754.99, tenths: false) == "12:34")
        #expect(Stopwatch.text(-4, tenths: false) == "0:00")
        #expect(Stopwatch.text(.infinity, tenths: true) == "0:00.0")
    }
}

@Suite struct NotchKeepAwakeTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func sessionsEndAfterTheirDurationOrAtTheirTime() throws {
        let timed = try #require(KeepAwakeSession(.duration(3_600), now: now))
        #expect(timed.endsAt == now.addingTimeInterval(3_600))
        #expect(!timed.isExpired(at: now.addingTimeInterval(3_599)))
        #expect(timed.isExpired(at: now.addingTimeInterval(3_600)))
        let until = try #require(KeepAwakeSession(.until(now.addingTimeInterval(600)), now: now))
        #expect(until.endsAt == now.addingTimeInterval(600))
        let forever = try #require(KeepAwakeSession(.indefinitely, now: now))
        #expect(forever.endsAt == nil)
        #expect(!forever.isExpired(at: .distantFuture))
    }

    @Test func rejectsDurationsOutOfRangeAndTimesInThePast() {
        #expect(KeepAwakeSession(.duration(30), now: now) == nil)
        #expect(KeepAwakeSession(.duration(90_000), now: now) == nil)
        #expect(KeepAwakeSession(.until(now), now: now) == nil)
        #expect(KeepAwakeSession(.until(now.addingTimeInterval(-60)), now: now) == nil)
        #expect(KeepAwakeSession(.until(now.addingTimeInterval(90_000)), now: now) == nil)
    }

    @Test func aManualSessionHoldsUntilItExpiresThenReleases() throws {
        let session = try #require(KeepAwakeSession(.duration(900), now: now))
        let during = KeepAwakePlanner.decide(session: session, duringFocus: false, timerRunning: false,
                                             now: now.addingTimeInterval(60))
        #expect(during.reason == .manual)
        #expect(during.session == session)
        #expect(during.nextCheck == session.endsAt)
        let after = KeepAwakePlanner.decide(session: session, duringFocus: false, timerRunning: false,
                                            now: now.addingTimeInterval(900))
        #expect(!after.holds)
        #expect(after.session == nil)
        #expect(after.nextCheck == nil)
    }

    @Test func theAutomaticModeFollowsTheTimerOnlyWhenEnabled() throws {
        #expect(KeepAwakePlanner.decide(session: nil, duringFocus: true, timerRunning: true, now: now).reason == .focus)
        #expect(!KeepAwakePlanner.decide(session: nil, duringFocus: true, timerRunning: false, now: now).holds)
        #expect(!KeepAwakePlanner.decide(session: nil, duringFocus: false, timerRunning: true, now: now).holds)
        // A manual session takes precedence, and the automatic mode takes over once it expires mid-focus.
        let session = try #require(KeepAwakeSession(.duration(900), now: now))
        #expect(KeepAwakePlanner.decide(session: session, duringFocus: true, timerRunning: true, now: now).reason == .manual)
        let expired = KeepAwakePlanner.decide(session: session, duringFocus: true, timerRunning: true,
                                              now: now.addingTimeInterval(1_000))
        #expect(expired.reason == .focus)
        #expect(expired.session == nil)
    }

    @Test func untilATimeChoosesTodayOrTomorrow() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let morning = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 13, hour: 10, minute: 30)))
        let later = try #require(KeepAwakePlanner.nextOccurrence(hour: 17, minute: 0, after: morning, calendar: calendar))
        #expect(calendar.dateComponents([.day, .hour, .minute], from: later) == DateComponents(day: 13, hour: 17, minute: 0))
        let tomorrow = try #require(KeepAwakePlanner.nextOccurrence(hour: 9, minute: 15, after: morning, calendar: calendar))
        #expect(calendar.dateComponents([.day, .hour, .minute], from: tomorrow) == DateComponents(day: 14, hour: 9, minute: 15))
        #expect(KeepAwakePlanner.nextOccurrence(hour: 24, minute: 0, after: morning, calendar: calendar) == nil)
    }
}

@Suite struct NotchFocusAutomationTests {
    @Test func theFirstObservationIsOnlyABaseline() {
        var tracker = FocusAutomationTracker()
        #expect(tracker.observe(phase: .running, interval: .focus) == nil)
        #expect(tracker.inFocus == true)
    }

    @Test func firesOnceWhenFocusStartsAndOnceWhenItEnds() {
        var tracker = FocusAutomationTracker()
        _ = tracker.observe(phase: .idle, interval: .focus)
        #expect(tracker.observe(phase: .running, interval: .focus) == .focusStarted)
        // Repeated observations of the same state, as any snapshot change re-fires observation, stay quiet.
        #expect(tracker.observe(phase: .running, interval: .focus) == nil)
        #expect(tracker.observe(phase: .paused, interval: .focus) == nil)
        #expect(tracker.observe(phase: .running, interval: .focus) == nil)
        #expect(tracker.observe(phase: .completed, interval: .focus) == .focusEnded)
        #expect(tracker.observe(phase: .completed, interval: .focus) == nil)
    }

    @Test func aBreakAfterACompletedFocusDoesNotFireTheEndAgain() {
        var tracker = FocusAutomationTracker()
        _ = tracker.observe(phase: .running, interval: .focus)
        #expect(tracker.observe(phase: .completed, interval: .focus) == .focusEnded)
        #expect(tracker.observe(phase: .running, interval: .shortBreak) == nil)
        #expect(tracker.observe(phase: .completed, interval: .shortBreak) == nil)
        #expect(tracker.observe(phase: .running, interval: .focus) == .focusStarted)
    }

    @Test func aBreakStartingStraightFromFocusFiresTheEnd() {
        var tracker = FocusAutomationTracker()
        _ = tracker.observe(phase: .running, interval: .focus)
        #expect(tracker.observe(phase: .running, interval: .longBreak) == .focusEnded)
        #expect(tracker.observe(phase: .idle, interval: .focus) == nil)
    }

    @Test func stoppingAndStartingAgainFiresEachTransition() {
        var tracker = FocusAutomationTracker(persisted: false)
        #expect(tracker.observe(phase: .running, interval: .focus) == .focusStarted)
        #expect(tracker.observe(phase: .idle, interval: .focus) == .focusEnded)
        #expect(tracker.observe(phase: .running, interval: .focus) == .focusStarted)
    }

    @Test func aFocusThatEndedWhileEaveWasClosedStillFiresItsEnd() {
        var tracker = FocusAutomationTracker(persisted: true)
        #expect(tracker.observe(phase: .idle, interval: .focus) == .focusEnded)
        var unchanged = FocusAutomationTracker(persisted: true)
        #expect(unchanged.observe(phase: .running, interval: .focus) == nil)
    }

    @Test func shortcutNamesAndURLs() throws {
        #expect(ShortcutLink.name("  Focus On \n") == "Focus On")
        #expect(ShortcutLink.name("   ") == nil)
        #expect(ShortcutLink.name("One\nTwo") == nil)
        #expect(ShortcutLink.name(String(repeating: "a", count: 201)) == nil)
        let url = try #require(ShortcutLink.runURL("Deep Work & Study+"))
        #expect(url.absoluteString == "shortcuts://run-shortcut?name=Deep%20Work%20%26%20Study%2B")
        let item = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first
        #expect(item?.value == "Deep Work & Study+")
        #expect(ShortcutLink.runURL("") == nil)
    }

    @Test func parsesTheShortcutList() {
        #expect(ShortcutLink.parseList("Focus On\nFocus Off\n\n  Focus On  \nLog Water\n")
                == ["Focus On", "Focus Off", "Log Water"])
        #expect(ShortcutLink.parseList("").isEmpty)
    }
}

@Suite struct NotchFocusMiniChartTests {
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.firstWeekday = 1
        return calendar
    }()

    private func entry(_ day: Int, hour: Int = 10, minutes: Double, kind: FocusInterval = .focus) -> FocusHistoryEntry {
        let end = calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour))!
        return FocusHistoryEntry(intervalID: UUID(), mode: .focus, kind: kind, reason: .elapsed, round: 1,
                                 startedAt: end.addingTimeInterval(-minutes * 60), endedAt: end,
                                 plannedSeconds: minutes * 60, activeSeconds: minutes * 60, recovered: false,
                                 task: nil, title: nil)
    }

    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 10, day: 13, hour: 15))! }

    private func chart(_ entries: [FocusHistoryEntry], goal: Int? = nil) throws -> FocusMiniChart {
        let week = try #require(FocusAnalytics.week(from: now, calendar: calendar))
        let report = FocusAnalytics.report(entries, week: week, calendar: calendar, now: now, goalMinutes: goal)
        return FocusMiniChart(report: report, calendar: calendar)
    }

    @Test func sevenBarsWithTodayHighlightedAndFutureDaysEmpty() throws {
        // Tuesday, October 13, 2026; the week starts Sunday the 11th.
        let result = try chart([entry(11, minutes: 30), entry(12, minutes: 90), entry(13, minutes: 45),
                                entry(13, minutes: 15, kind: .shortBreak)])
        #expect(result.bars.count == 7)
        #expect(result.bars.map(\.label) == ["S", "M", "T", "W", "T", "F", "S"])
        #expect(result.bars.map(\.isToday) == [false, false, true, false, false, false, false])
        #expect(result.bars.map(\.isFuture) == [false, false, false, true, true, true, true])
        #expect(result.scaleSeconds == 5_400)
        #expect(result.bars.map(\.fraction).prefix(3) == [30.0 / 90, 1, 0.5])
        // Breaks never count as focus.
        #expect(result.todaySeconds == 2_700)
        #expect(result.weekSeconds == 9_900)
    }

    @Test func scalesToTheGoalOrHalfAnHourAtLeast() throws {
        let light = try chart([entry(12, minutes: 10)])
        #expect(light.scaleSeconds == FocusMiniChart.minimumScale)
        #expect(light.bars[1].fraction == 10.0 / 30)
        let goal = try chart([entry(12, minutes: 60), entry(13, minutes: 150)], goal: 120)
        #expect(goal.scaleSeconds == 9_000)
        #expect(goal.bars[1].metGoal == false)
        #expect(goal.bars[2].metGoal == true)
        let empty = try chart([])
        #expect(empty.bars.allSatisfy { $0.fraction == 0 })
        #expect(empty.todaySeconds == 0)
    }

    @Test func oneReadCoversTheWeekAndTheStreak() throws {
        let week = try #require(FocusAnalytics.week(from: now, calendar: calendar))
        let streak = try #require(FocusAnalytics.streakRange(now: now, calendar: calendar))
        let range = FocusMiniChart.readRange(week: week, streak: streak)
        #expect(range.start == streak.start)
        #expect(range.end == week.end)
    }

    @Test func theSliderSnapsToFiveMinuteStepsWithinRange() {
        #expect(FocusDurationSlider.snap(0) == 5)
        #expect(FocusDurationSlider.snap(27.4) == 25)
        #expect(FocusDurationSlider.snap(27.6) == 30)
        #expect(FocusDurationSlider.snap(500) == 180)
        #expect(FocusDurationSlider.snap(.nan) == 5)
    }

    @Test func moduleHeightsAddTheSliderAndInsightsRows() {
        #expect(NotchFocusToolsLayout.timer(base: 144, slider: true, insights: true) == 200)
        #expect(NotchFocusToolsLayout.timer(base: 164, slider: false, insights: false) == 164)
        #expect(NotchFocusToolsLayout.stopwatch(editing: false, nowPlaying: false) == 144)
        #expect(NotchFocusToolsLayout.stopwatch(editing: true, nowPlaying: true) == 251)
    }
}
