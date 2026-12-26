import Foundation
import EaveDomain
import Testing

/// The menu bar mini-dashboard, with synthetic titles and a fixed time zone.
struct MenuBarSummaryTests {
    private let eastern = TimeZone(identifier: "America/New_York")!

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = eastern
        return calendar
    }

    private func local(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: .init(year: 2027, month: month, day: day, hour: hour, minute: minute))!
    }

    private func time(_ date: Date) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = eastern
        return date.formatted(style)
    }

    private func candidate(_ id: String, _ deadline: DueDeadline?, source: UpNext.Candidate.Source = .canvas,
                           now: Date, baseline: Date? = nil, done: Bool = false) -> UpNext.Candidate {
        let group = deadline.flatMap { deadline in
            source == .canvas
                ? DueWork.canvasGroup(for: deadline, baseline: baseline, now: now, calendar: calendar)
                : DueWork.group(for: deadline, now: now, calendar: calendar)
        }
        return .init(id: id, source: source, title: "Synthetic \(id)", deadline: deadline, group: group, done: done)
    }

    // MARK: Due soon

    @Test func dueSoonShowsTheNextThreeOpenDeadlinesOverdueFirst() {
        let now = local(3, 10, 12)
        let candidates = [
            candidate("later-today", .instant(local(3, 10, 18)), now: now),
            candidate("task-tomorrow", .day(GoogleDay("2027-03-11")!), source: .googleTask, now: now),
            candidate("overdue", .instant(local(3, 10, 9)), now: now),
            candidate("next-week", .instant(local(3, 15, 9)), now: now),
            candidate("soon", .instant(local(3, 10, 13)), now: now),
        ]
        let shown = MenuBarSummary.dueSoon(candidates, zone: eastern)
        #expect(shown.map(\.id) == ["overdue", "soon", "later-today"])
        #expect(MenuBarSummary.dueSoon(candidates, zone: eastern, limit: 10).count == 5)
    }

    @Test func dueSoonFollowsPastBaselineAndDoneRules() {
        let now = local(3, 10, 12)
        let baseline = local(3, 1, 9)
        let candidates = [
            // Missed more than 48 hours ago: Past, never in the menu bar.
            candidate("past", .instant(local(3, 7, 9)), now: now, baseline: baseline),
            // Before the connection baseline: resolved.
            candidate("resolved", .instant(local(2, 27, 9)), now: now, baseline: baseline),
            candidate("done", .instant(local(3, 10, 15)), now: now, done: true),
            candidate("undated", nil, source: .googleTask, now: now),
            candidate("beyond-week", .instant(local(3, 25, 9)), now: now),
            // A Google task stays Overdue without a window.
            candidate("old-task", .day(GoogleDay("2027-03-01")!), source: .googleTask, now: now),
            candidate("open", .instant(local(3, 11, 9)), now: now),
        ]
        #expect(MenuBarSummary.dueSoon(candidates, zone: eastern).map(\.id) == ["old-task", "open"])
        #expect(MenuBarSummary.dueSoonCandidates(candidates).count == 2)
    }

    // MARK: Badge

    @Test func badgeCountsDeadlinesDueWithinThreeHours() {
        let now = local(3, 10, 20)
        let candidates = [
            candidate("in-two-hours", .instant(local(3, 10, 22)), now: now),
            candidate("in-exactly-three", .instant(local(3, 10, 23)), now: now),
            candidate("in-four-hours", .instant(local(3, 11, 0)), now: now),
            candidate("overdue", .instant(local(3, 10, 19)), now: now),
            candidate("done", .instant(local(3, 10, 21)), now: now, done: true),
            // Date-only: missed at the end of the day, so it counts from 9 PM.
            candidate("task-today", .day(GoogleDay("2027-03-10")!), source: .googleTask, now: now),
        ]
        #expect(MenuBarSummary.dueWithin(candidates, now: now, calendar: calendar) == 2)
        #expect(MenuBarSummary.dueWithin(candidates, now: local(3, 10, 21), calendar: calendar) == 4)
        #expect(MenuBarSummary.dueWithin([], now: now, calendar: calendar) == 0)
        #expect(MenuBarSummary.badgeDescription(count: 1) == "1 deadline due within 3 hours")
        #expect(MenuBarSummary.badgeDescription(count: 2) == "2 deadlines due within 3 hours")
    }

    @Test func badgeChangesOnlyAtWindowEdges() {
        let now = local(3, 10, 20)
        let candidates = [
            candidate("a", .instant(local(3, 10, 22)), now: now),
            candidate("b", .instant(local(3, 11, 1)), now: now),
            candidate("overdue", .instant(local(3, 10, 19)), now: now),
        ]
        let changes = MenuBarSummary.badgeChanges(candidates, now: now, calendar: calendar)
        // a entered the window at 19:00 (already past) and leaves at 22:00; b enters at 22:00 and leaves at 1:00.
        #expect(changes == [local(3, 10, 22), local(3, 11, 1)])
        let counts = { (date: Date) in MenuBarSummary.dueWithin(candidates, now: date, calendar: calendar) }
        // At 22:00 a is missed as b enters, so the count stays 1; at 1:00 b is missed.
        #expect(counts(local(3, 10, 21, 59)) == 1 && counts(local(3, 10, 22, 1)) == 1)
        #expect(counts(local(3, 11, 0, 59)) == 1 && counts(local(3, 11, 1, 1)) == 0)
        #expect(MenuBarSummary.badgeChanges(candidates, now: local(3, 10, 22), calendar: calendar) == [local(3, 11, 1)])
        #expect(MenuBarSummary.badgeChanges([], now: now, calendar: calendar).isEmpty)
    }

    // MARK: Strings

    @Test func endsAtRoundsToTheSecondAndNamesTomorrow() {
        let now = local(3, 10, 15).addingTimeInterval(0.4)
        #expect(MenuBarSummary.endsAt(now: now, remainingSeconds: 25 * 60) == local(3, 10, 15, 25))
        #expect(MenuBarSummary.endsAt(now: now, remainingSeconds: -5) == local(3, 10, 15))
        #expect(MenuBarSummary.endsDescription(now: now, remainingSeconds: 1500, calendar: calendar)
            == "Ends \(time(local(3, 10, 15, 25)))")
        let late = local(3, 10, 23, 50)
        #expect(MenuBarSummary.endsDescription(now: late, remainingSeconds: 1500, calendar: calendar)
            == "Ends tomorrow \(time(local(3, 11, 0, 15)))")
    }

    @Test func startsInIsRelativeThenAClockTime() {
        let now = local(3, 10, 12)
        #expect(MenuBarSummary.startsIn(now, now: now, calendar: calendar) == "Now")
        #expect(MenuBarSummary.startsIn(local(3, 10, 12, 25), now: now, calendar: calendar) == "in 25 min")
        #expect(MenuBarSummary.startsIn(local(3, 10, 14, 10), now: now, calendar: calendar) == "in 2 h 10 min")
        #expect(MenuBarSummary.startsIn(local(3, 10, 19, 30), now: now, calendar: calendar)
            == "at \(time(local(3, 10, 19, 30)))")
        #expect(MenuBarSummary.startsIn(local(3, 11, 9), now: now, calendar: calendar)
            == "tomorrow at \(time(local(3, 11, 9)))")
        #expect(MenuBarSummary.endsIn(20 * 60) == "ends in 20 min")
        #expect(MenuBarSummary.endsIn(70 * 60 + 5) == "ends in 1 h 11 min")
        var weekday = Date.FormatStyle().weekday(.abbreviated)
        weekday.timeZone = eastern
        #expect(MenuBarSummary.startsIn(local(3, 13, 9), now: now, calendar: calendar)
            == "\(local(3, 13, 9).formatted(weekday)) at \(time(local(3, 13, 9)))")
    }

    @Test func focusLineSummarizesToday() {
        #expect(MenuBarSummary.focusLine(nil) == nil)
        #expect(MenuBarSummary.focusLine(.init(focusedSeconds: 0, intervals: 0)) == "No focus yet today")
        #expect(MenuBarSummary.focusLine(.init(focusedSeconds: 40, intervals: 1)) == "No focus yet today")
        #expect(MenuBarSummary.focusLine(.init(focusedSeconds: 25 * 60, intervals: 1)) == "25 min focused today · 1 session")
        #expect(MenuBarSummary.focusLine(.init(focusedSeconds: 96 * 60 + 30, intervals: 3))
            == "1 h 36 min focused today · 3 sessions")
        #expect(MenuBarSummary.focusLine(.init(focusedSeconds: 120 * 60, intervals: 4)) == "2 h focused today · 4 sessions")
    }
}
