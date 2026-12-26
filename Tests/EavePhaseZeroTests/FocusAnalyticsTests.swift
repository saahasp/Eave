import Foundation
import EaveDomain
import Testing

/// Weekly focus analytics over synthetic history (ADR 0011). Fixed time zones and a Monday first weekday.
struct FocusAnalyticsTests {
    private static func calendar(_ zone: String = "America/New_York") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        calendar.firstWeekday = 2
        return calendar
    }

    private let calendar = Self.calendar()
    private let canvasConnection = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
    private let taskConnection = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0,
                      in calendar: Calendar? = nil) -> Date {
        let calendar = calendar ?? self.calendar
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func entry(_ end: Date, minutes: Double, kind: FocusInterval = .focus, reason: FocusHistoryReason = .elapsed,
                       started: Bool = true, recovered: Bool = false, task: FocusTaskLink? = nil,
                       canvas: (uid: String, code: String?, id: String?)? = nil, title: String? = nil) -> FocusHistoryEntry {
        let seconds = minutes * 60
        return FocusHistoryEntry(
            intervalID: UUID(), mode: .focus, kind: kind, reason: reason, round: 1,
            startedAt: started ? end.addingTimeInterval(-seconds) : nil, endedAt: end,
            plannedSeconds: max(seconds, 25 * 60), activeSeconds: seconds, recovered: recovered,
            task: task.map { FocusHistoryTask(connection: taskConnection, link: $0) },
            canvas: canvas.map { CanvasFocusLink(connection: canvasConnection, uid: $0.uid, courseCode: $0.code, courseID: $0.id) },
            title: title)
    }

    // Wednesday, December 16, 2026 at 3:00 PM, in the week of Monday, December 14.
    private var now: Date { date(2026, 12, 16, 15) }
    private var week: DateInterval { FocusAnalytics.week(from: now, calendar: calendar)! }

    // MARK: Weeks

    @Test func weekStartsOnTheCalendarsFirstWeekdayAndNavigates() {
        #expect(week.start == date(2026, 12, 14, 0))
        #expect(week.end == date(2026, 12, 21, 0))
        let previous = FocusAnalytics.week(offset: -1, from: now, calendar: calendar)!
        #expect(previous.start == date(2026, 12, 7, 0))
        var sunday = calendar
        sunday.firstWeekday = 1
        #expect(FocusAnalytics.week(from: now, calendar: sunday)!.start == date(2026, 12, 13, 0))
        #expect(FocusAnalytics.readRange(for: week, calendar: calendar) == DateInterval(start: previous.start, end: week.end))
    }

    @Test func dstWeeksHaveSevenCivilDaysOfTheRightLength() {
        // US daylight saving time starts Sunday, March 8, 2026 and ends Sunday, November 1, 2026.
        let spring = FocusAnalytics.week(from: date(2026, 3, 4), calendar: calendar)!
        let fall = FocusAnalytics.week(from: date(2026, 10, 28), calendar: calendar)!
        #expect(spring.duration == 7 * 86_400 - 3_600)
        #expect(fall.duration == 7 * 86_400 + 3_600)
        let entries = [entry(date(2026, 3, 8, 23, 30), minutes: 30), entry(date(2026, 11, 1, 0, 30), minutes: 20),
                       entry(date(2026, 11, 1, 23, 30), minutes: 10)]
        let springReport = FocusAnalytics.report(entries, week: spring, calendar: calendar, now: date(2026, 12, 1))
        let fallReport = FocusAnalytics.report(entries, week: fall, calendar: calendar, now: date(2026, 12, 1))
        #expect(springReport.days.count == 7)
        #expect(springReport.days.last?.day.duration == 82_800)
        #expect(springReport.days.last?.focusedSeconds == 1_800)
        #expect(fallReport.days.count == 7)
        #expect(fallReport.days.last?.day.duration == 90_000)
        #expect(fallReport.days.last?.focusedSeconds == 1_800)
        #expect(fallReport.days.dropLast().allSatisfy { $0.focusedSeconds == 0 })
    }

    // MARK: Totals

    @Test func totalsCountFocusOnlyAndReportBreaksSeparately() {
        let entries = [
            entry(date(2026, 12, 14, 10), minutes: 25),
            entry(date(2026, 12, 14, 10, 5), minutes: 5, kind: .shortBreak),
            entry(date(2026, 12, 15, 9), minutes: 50),
            entry(date(2026, 12, 15, 10), minutes: 15, kind: .longBreak),
            entry(date(2026, 12, 13, 23, 59), minutes: 60), // previous week
            entry(date(2026, 12, 21, 0, 1), minutes: 60), // next week
        ]
        let report = FocusAnalytics.report(entries, week: week, calendar: calendar, now: now)
        #expect(report.focusedSeconds == 75 * 60)
        #expect(report.sessions == 2)
        #expect(report.breakSeconds == 20 * 60)
        #expect(report.breaks == 2)
        #expect(report.days.map(\.focusedMinutes) == [25, 50, 0, 0, 0, 0, 0])
        #expect(report.days.map(\.isToday) == [false, false, true, false, false, false, false])
        #expect(report.days.map(\.isFuture) == [false, false, false, true, true, true, true])
    }

    @Test func intervalsBelongToTheDayTheyEndedEvenAcrossMidnightOrWithoutAStart() {
        let entries = [
            entry(date(2026, 12, 15, 0, 10), minutes: 40), // started Monday night
            entry(date(2026, 12, 16, 9), minutes: 30, started: false),
        ]
        let report = FocusAnalytics.report(entries, week: week, calendar: calendar, now: now)
        #expect(report.days.map(\.focusedMinutes) == [0, 40, 30, 0, 0, 0, 0])
        #expect(report.focusedSeconds == 70 * 60)
        #expect(report.longestSession?.activeSeconds == TimeInterval(40 * 60))
    }

    @Test func zeroActiveIntervalsAreNotSessions() {
        let entries = [entry(date(2026, 12, 14, 9), minutes: 0, reason: .manual), entry(date(2026, 12, 14, 10), minutes: 10)]
        let report = FocusAnalytics.report(entries, week: week, calendar: calendar, now: now)
        #expect(report.sessions == 1)
        #expect(report.completionRate == 1)
    }

    @Test func timeZoneDecidesTheCivilDay() {
        let tokyo = Self.calendar("Asia/Tokyo")
        let end = date(2026, 12, 14, 12) // Monday noon in New York is 2:00 AM Tuesday in Tokyo
        let tokyoWeek = FocusAnalytics.week(from: end, calendar: tokyo)!
        let report = FocusAnalytics.report([entry(end, minutes: 30)], week: tokyoWeek, calendar: tokyo, now: now)
        #expect(report.days.map(\.focusedMinutes) == [0, 30, 0, 0, 0, 0, 0])
    }

    // MARK: Sessions

    @Test func completionRateLongestSessionAndRecoveredCount() {
        let entries = [
            entry(date(2026, 12, 14, 9), minutes: 25, title: "Synthetic essay"),
            entry(date(2026, 12, 14, 11), minutes: 12, reason: .manual),
            entry(date(2026, 12, 15, 9), minutes: 50, recovered: true, title: "Synthetic reading"),
            entry(date(2026, 12, 15, 11), minutes: 8, reason: .skipped),
            entry(date(2026, 12, 16, 9), minutes: 3, reason: .interrupted, recovered: true),
        ]
        let report = FocusAnalytics.report(entries, week: week, calendar: calendar, now: now)
        #expect(report.sessions == 5)
        #expect(report.sessionsByReason == [.elapsed: 2, .manual: 1, .skipped: 1, .interrupted: 1])
        #expect(report.completionRate == 0.4)
        #expect(report.longestSession?.activeSeconds == TimeInterval(50 * 60))
        #expect(report.longestSession?.title == "Synthetic reading")
        #expect(report.recoveredSessions == 2)
        #expect(report.focusedSeconds == 98 * 60) // recovered time is included
    }

    @Test func emptyWeekHasNoRateOrLongestSession() {
        let report = FocusAnalytics.report([], week: week, calendar: calendar, now: now, goalMinutes: 60)
        #expect(report.isEmpty)
        #expect(report.completionRate == nil)
        #expect(report.longestSession == nil)
        #expect(report.courses.isEmpty && report.items.isEmpty)
        #expect(report.days.count == 7)
        #expect(report.comparison == FocusWeekComparison(previousSeconds: 0, deltaSeconds: 0, toDate: true))
    }

    // MARK: Courses and tasks

    @Test func courseTotalsKeyOnCourseIDThenCodeAndRankByTime() {
        let entries = [
            entry(date(2026, 12, 14, 9), minutes: 30, canvas: ("a1", "12345", "901")),
            entry(date(2026, 12, 15, 9), minutes: 45, canvas: ("a2", "12345", "901")),
            entry(date(2026, 12, 15, 11), minutes: 90, canvas: ("b1", "24680", nil)),
            entry(date(2026, 12, 16, 9), minutes: 10, canvas: ("c1", nil, nil)),
            entry(date(2026, 12, 16, 10), minutes: 20, task: FocusTaskLink(listID: "list", taskID: "t1")),
            entry(date(2026, 12, 16, 11), minutes: 15),
        ]
        let report = FocusAnalytics.report(entries, week: week, calendar: calendar, now: now)
        #expect(report.courses.map(\.key) == ["24680", "course_901", "canvas"])
        #expect(report.courses.map(\.focusedSeconds) == [5_400, 4_500, 600] as [TimeInterval])
        #expect(report.courses[1].courseCode == "12345")
        #expect(report.courses[1].courseID == "901")
        #expect(report.courses[1].sessions == 2)
        #expect(report.unlinkedSeconds == 15 * 60)
    }

    @Test func taskTotalsGroupByReferenceWithTheLatestCapturedTitle() {
        let essay = FocusTaskLink(listID: "list", taskID: "essay")
        let lab = FocusTaskLink(listID: "list", taskID: "lab")
        let entries = [
            entry(date(2026, 12, 14, 9), minutes: 30, task: essay, title: "Draft essay"),
            entry(date(2026, 12, 15, 9), minutes: 30, task: essay, title: "Revise essay"),
            entry(date(2026, 12, 15, 10), minutes: 10, task: essay, title: "  "),
            entry(date(2026, 12, 15, 11), minutes: 20, task: lab, title: nil),
            entry(date(2026, 12, 16, 9), minutes: 45, canvas: ("hw3", "12345", "901"), title: "Problem Set 3"),
        ]
        let report = FocusAnalytics.report(entries, week: week, calendar: calendar, now: now)
        #expect(report.items.count == 3)
        #expect(report.items[0].reference == .googleTask(FocusHistoryTask(connection: taskConnection, link: essay)))
        #expect(report.items[0].title == "Revise essay")
        #expect(report.items[0].focusedSeconds == 70 * 60)
        #expect(report.items[0].sessions == 3)
        #expect(report.items[1].reference == .canvas(connection: canvasConnection, uid: "hw3"))
        #expect(report.items[1].title == "Problem Set 3")
        #expect(report.items[1].courseCode == "12345")
        #expect(report.items[2].title == nil)
        #expect(report.unlinkedSeconds == 0)
    }

    // MARK: Comparison

    @Test func inProgressWeekComparesToTheSamePointLastWeek() {
        let entries = [
            entry(date(2026, 12, 8, 10), minutes: 40), // last Tuesday
            entry(date(2026, 12, 9, 14), minutes: 20), // last Wednesday before 3 PM
            entry(date(2026, 12, 9, 16), minutes: 60), // last Wednesday after 3 PM
            entry(date(2026, 12, 11, 10), minutes: 90), // last Friday
            entry(date(2026, 12, 15, 10), minutes: 30),
        ]
        let report = FocusAnalytics.report(entries, week: week, calendar: calendar, now: now)
        #expect(report.comparison == FocusWeekComparison(previousSeconds: 60 * 60, deltaSeconds: -30 * 60, toDate: true))

        let past = FocusAnalytics.week(offset: -1, from: now, calendar: calendar)!
        let previous = FocusAnalytics.report(entries + [entry(date(2026, 12, 2, 10), minutes: 15)], week: past,
                                             calendar: calendar, now: now)
        #expect(previous.comparison == FocusWeekComparison(previousSeconds: 15 * 60, deltaSeconds: 195 * 60, toDate: false))
    }

    @Test func comparisonCutoffKeepsWallTimeAcrossDST() {
        // The previous week, October 26 to November 1, is an hour longer: clocks fall back early on Sunday. The
        // cutoff is 3:00 PM on Sunday, November 1, not 2:00 PM from adding the elapsed time to the week start.
        let thisNow = date(2026, 11, 8, 15)
        let thisWeek = FocusAnalytics.week(from: thisNow, calendar: calendar)!
        let entries = [entry(date(2026, 11, 1, 14, 30), minutes: 20), entry(date(2026, 11, 1, 15, 30), minutes: 25)]
        let report = FocusAnalytics.report(entries, week: thisWeek, calendar: calendar, now: thisNow)
        #expect(report.comparison.previousSeconds == 20 * 60)
        #expect(report.comparison.toDate)
    }

    // MARK: Goal and streak

    @Test func goalMarksDaysAndProgressCapsAtOne() {
        let entries = [entry(date(2026, 12, 14, 9), minutes: 60), entry(date(2026, 12, 15, 9), minutes: 30)]
        let report = FocusAnalytics.report(entries, week: week, calendar: calendar, now: now, goalMinutes: 45)
        #expect(report.goal == 45)
        #expect(report.days.prefix(3).map(\.metGoal) == [true, false, false])
        #expect(report.daysMeetingGoal == 1)
        #expect(FocusAnalytics.report(entries, week: week, calendar: calendar, now: now, goalMinutes: 0).goal == nil)
        #expect(FocusAnalytics.report(entries, week: week, calendar: calendar, now: now).days.allSatisfy { $0.metGoal == nil })

        let partial = FocusGoalProgress(focusedSeconds: 30 * 60, goalMinutes: 120)!
        #expect(partial.fraction == 0.25)
        #expect(partial.remainingSeconds == 90 * 60)
        #expect(!partial.met)
        let over = FocusGoalProgress(focusedSeconds: 150 * 60, goalMinutes: 120)!
        #expect(over.fraction == 1 && over.met && over.remainingSeconds == 0)
        #expect(FocusGoalProgress(focusedSeconds: 100, goalMinutes: nil) == nil)
        #expect(FocusGoalProgress(focusedSeconds: 100, goalMinutes: 0) == nil)
    }

    @Test func streakCountsThroughYesterdayUntilTodayReachesTheThreshold() {
        var entries = [
            entry(date(2026, 12, 12, 9), minutes: 30), // Saturday, separated by an empty Sunday
            entry(date(2026, 12, 14, 9), minutes: 30),
            entry(date(2026, 12, 15, 9), minutes: 30),
            entry(date(2026, 12, 16, 9), minutes: 10),
        ]
        let short = FocusAnalytics.streak(entries, calendar: calendar, now: now, thresholdSeconds: 25 * 60)
        #expect(short == FocusStreak(days: 2, includesToday: false, reachedWindowStart: false, thresholdSeconds: 25 * 60))
        entries.append(entry(date(2026, 12, 16, 11), minutes: 20))
        let met = FocusAnalytics.streak(entries, calendar: calendar, now: now, thresholdSeconds: 25 * 60)
        #expect(met.days == 3 && met.includesToday)
        let any = FocusAnalytics.streak(entries, calendar: calendar, now: now)
        #expect(any.days == 3)
        let broken = FocusAnalytics.streak(entries, calendar: calendar, now: date(2026, 12, 18, 9))
        #expect(broken.days == 0 && !broken.includesToday)
    }

    @Test func streakCrossesDSTAndReportsTheWindowStart() {
        let springNow = date(2026, 3, 10, 18)
        let entries = (4...10).map { entry(date(2026, 3, $0, 9), minutes: 30) }
        #expect(FocusAnalytics.streak(entries, calendar: calendar, now: springNow).days == 7)
        let window = FocusAnalytics.streakRange(days: 5, now: springNow, calendar: calendar)!
        #expect(window.start == date(2026, 3, 6, 0))
        let capped = FocusAnalytics.streak(entries, calendar: calendar, now: springNow, window: window)
        #expect(capped.days == 5 && capped.reachedWindowStart)
        // Breaks never extend a streak.
        let breaks = [entry(date(2026, 3, 10, 9), minutes: 30, kind: .shortBreak)]
        #expect(FocusAnalytics.streak(breaks, calendar: calendar, now: springNow).days == 0)
    }

    @Test func durationText() {
        #expect(FocusAnalytics.durationText(0) == "0 min")
        #expect(FocusAnalytics.durationText(59) == "0 min")
        #expect(FocusAnalytics.durationText(45 * 60) == "45 min")
        #expect(FocusAnalytics.durationText(120 * 60) == "2 h")
        #expect(FocusAnalytics.durationText(185 * 60 + 30) == "3 h 5 min")
    }
}
