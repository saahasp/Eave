import Foundation
import EaveDomain
import Testing

@Test func notchAgendaGroupsEventsAndMarksTheCurrentAndNextTimedEvents() throws {
    let now = try instant("2026-11-01T05:30:00Z")
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
    let today = try #require(GoogleDay("2026-11-01"))
    let tomorrow = try #require(today.adding(days: 1))
    let followingDay = try #require(today.adding(days: 2))
    let allDay = GoogleSnapshot.Event(id: "all-day", title: "Reading week",
                                      timing: .allDay(start: today, exclusiveEnd: followingDay), recurringID: nil)
    let school = collection("school", events: [
        try timed("second", "2026-11-01T15:00:00Z", "2026-11-01T16:00:00Z"),
        try timed("ongoing", "2026-11-01T03:30:00Z", "2026-11-01T06:00:00Z"),
        try timed("ended", "2026-11-01T03:00:00Z", "2026-11-01T05:30:00Z"),
        try timed("starting", "2026-11-01T05:30:00Z", "2026-11-01T07:00:00Z"),
        allDay
    ]).displayed(account: UUID(), name: "School")
    let personal = collection("personal", events: [
        try timed("first", "2026-11-01T09:00:00Z", "2026-11-01T10:00:00Z"),
        try timed("overnight", "2026-11-02T04:45:00Z", "2026-11-02T05:15:00Z"),
        try timed("tomorrow", "2026-11-02T13:00:00Z", "2026-11-02T14:00:00Z")
    ])
    let shared = school.displayed(account: nil, name: "Personal")
    let days = NotchAgenda.upcoming(from: now, calendar: calendar) { day in
        ([school, personal, shared], day != followingDay)
    }

    #expect(days.map { GoogleDay($0.date, in: calendar.timeZone) } == [today, tomorrow, followingDay])
    #expect(days.map(\.hasCompleteCoverage) == [true, true, false])
    #expect(days.map { $0.rows.map(\.event.id) } == [
        ["all-day", "ongoing", "starting", "first", "second", "overnight"], ["tomorrow"], []
    ])
    #expect(days.flatMap(\.rows).filter { $0.status == .now }.map(\.event.id) == ["ongoing", "starting"])
    #expect(days.flatMap(\.rows).filter { $0.status == .next }.map(\.event.id) == ["first"])
    #expect(days.first?.rows.first?.collection.displayAccountName == "School")
}

@Test func notchAgendaKeepsVisibleOvernightEventsWhenThePreviousProjectionIsMissing() throws {
    let now = try instant("2026-12-02T10:00:00Z")
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
    let tomorrow = try #require(GoogleDay("2026-12-03"))
    let overnight = try timed("overnight", "2026-12-02T23:00:00Z", "2026-12-03T01:00:00Z")
    let midnight = try timed("ends-at-midnight", "2026-12-02T23:00:00Z", "2026-12-03T00:00:00Z")
    let marker = try timed("starts-at-midnight", "2026-12-03T00:00:00Z", "2026-12-03T00:00:00Z")
    let account = collection("personal", events: [overnight, midnight, marker])
    let actual = NotchAgenda.upcoming(from: now, calendar: calendar) { day in
        day == tomorrow ? ([account], true) : ([], false)
    }
    #expect(actual.map { $0.rows.map(\.event.id) } == [[], ["overnight", "starts-at-midnight"], []])
    #expect(actual.flatMap(\.rows).filter { $0.status == .next }.map(\.event.id) == ["overnight"])
}

@Suite struct NotchGlanceTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()

    @Test func dueSectionsGroupInOrderAndShareTheRowBudget() {
        let items: [(String, DueWork.Group)] = [
            ("late", .overdue), ("a", .today), ("b", .today), ("c", .tomorrow), ("d", .thisWeek), ("e", .thisWeek),
            ("gone", .past), ("far", .later)
        ]
        let all = NotchAgenda.dueSections(items) { $0.1 }
        #expect(all.map(\.group) == [.overdue, .today, .tomorrow, .thisWeek])
        #expect(all.map(\.title) == ["Overdue", "Today", "Tomorrow", "This week"])
        #expect(all.map { $0.items.map(\.0) } == [["late"], ["a", "b"], ["c"], ["d", "e"]])

        let capped = NotchAgenda.dueSections(items, budget: 4) { $0.1 }
        #expect(capped.map { $0.items.map(\.0) } == [["late"], ["a", "b"], ["c"], []])
        #expect(capped.map(\.total) == [1, 2, 1, 2])
        #expect(NotchAgenda.dueSections([(String, DueWork.Group)](), budget: 4) { $0.1 }.isEmpty)
    }

    @Test func dueLabelsLeaveTheDayToTheGroupHeader() throws {
        let now = try Date("2026-12-18T14:00:00Z", strategy: .iso8601) // 9:00 AM in New York
        let today = GoogleDay(now, in: calendar.timeZone)
        let soon = try Date("2026-12-18T14:25:00Z", strategy: .iso8601)
        let evening = try Date("2026-12-18T22:00:00Z", strategy: .iso8601)
        let friday = try Date("2026-12-25T22:00:00Z", strategy: .iso8601)
        #expect(NotchAgenda.dueLabel(.day(today), group: .today, now: now, calendar: calendar) == nil)
        #expect(NotchAgenda.dueLabel(.instant(soon), group: .today, now: now, calendar: calendar) == "in 25 min")
        let time = try #require(NotchAgenda.dueLabel(.instant(evening), group: .today, now: now, calendar: calendar))
        #expect(time.hasPrefix("5:00") && time.hasSuffix("PM"))
        let week = try #require(NotchAgenda.dueLabel(.instant(friday), group: .thisWeek, now: now, calendar: calendar))
        #expect(week.hasPrefix("Fri 5:00"))
        let dateOnly = try #require(today.adding(days: 3))
        #expect(NotchAgenda.dueLabel(.day(dateOnly), group: .thisWeek, now: now, calendar: calendar) == "Mon")
        let late = try Date("2026-12-18T11:00:00Z", strategy: .iso8601)
        #expect(NotchAgenda.dueLabel(.instant(late), group: .overdue, now: now, calendar: calendar) == "Overdue 3 h")
    }

    @Test func deadlineSignalCountsOverdueAndTheNext24Hours() throws {
        let now = try Date("2026-12-18T14:00:00Z", strategy: .iso8601) // 9:00 AM Friday in New York
        let today = GoogleDay(now, in: calendar.timeZone)
        let tomorrow = try #require(today.adding(days: 1))
        let tonight = try Date("2026-12-19T04:59:00Z", strategy: .iso8601)
        let tomorrowMorning = try Date("2026-12-19T13:59:00Z", strategy: .iso8601)
        let tomorrowLate = try Date("2026-12-19T14:01:00Z", strategy: .iso8601)
        let signal = NotchAgenda.deadlineSignal([
            (.day(today), .today), (.instant(tonight), .today), (.instant(tomorrowMorning), .tomorrow),
            (.instant(tomorrowLate), .tomorrow), (.day(tomorrow), .tomorrow),
            (.day(today.adding(days: -2)!), .overdue), (.day(today.adding(days: -9)!), .past),
            (.day(today.adding(days: 20)!), .later)
        ], now: now, calendar: calendar)
        #expect(signal == .init(count: 4, overdue: 1))
        #expect(signal?.label == "4 due")
        #expect(signal?.accessibilityValue == "4 deadlines within 24 hours, 1 overdue")
        #expect(NotchAgenda.deadlineSignal([(.day(tomorrow), .tomorrow)], now: now, calendar: calendar) == nil)
        #expect(NotchAgenda.deadlineSignal([], now: now, calendar: calendar) == nil)
        #expect(NotchAgenda.DeadlineSignal(count: 120, overdue: 0).label == "99+ due")
        #expect(NotchAgenda.DeadlineSignal(count: 1, overdue: 0).accessibilityValue == "1 deadline within 24 hours")
    }

    @Test func closedTabKeepsTheTimerFirstAndTheBadgeLast() {
        let signal = NotchAgenda.DeadlineSignal(count: 2, overdue: 0)
        func tab(cue: Bool = false, waiting: Bool = false, timer: Bool = false, event: Bool = false,
                 deadlines: NotchAgenda.DeadlineSignal? = nil) -> NotchAgenda.ClosedTab {
            NotchAgenda.closedTab(cue: cue, waiting: waiting, timer: timer, event: event, deadlines: deadlines,
                                  tasks: .openToday(0))
        }
        #expect(tab(cue: true, timer: true, deadlines: signal) == .completionCue)
        #expect(tab(waiting: true, deadlines: signal) == .waiting)
        #expect(tab(timer: true, event: true, deadlines: signal) == .timer)
        #expect(tab(event: true, deadlines: signal) == .event)
        #expect(tab(deadlines: signal) == .deadlines(signal))
        #expect(tab() == .tasks(.openToday(0)))

        #expect(NotchAgenda.compactWidth(cue: false, completedWaiting: false, timer: false, calendarPreference: false,
                                         deadlines: false) == 32)
        #expect(NotchAgenda.compactWidth(cue: false, completedWaiting: false, timer: false, calendarPreference: false,
                                         deadlines: true) == 72)
        #expect(NotchAgenda.compactWidth(cue: false, completedWaiting: false, timer: true, calendarPreference: false,
                                         deadlines: true) == 112)
        #expect(NotchAgenda.compactWidth(cue: true, completedWaiting: false, timer: true, calendarPreference: true,
                                         deadlines: true) == 156)
    }

    @Test func closedTabProgressIsClamped() {
        #expect(NotchAgenda.progress(duration: 1500, remaining: 1500) == 0)
        #expect(NotchAgenda.progress(duration: 1500, remaining: 375) == 0.75)
        #expect(NotchAgenda.progress(duration: 1500, remaining: -4) == 1)
        #expect(NotchAgenda.progress(duration: 0, remaining: 10) == 0)
    }

    @Test func roundDotsMarkCompletedFocusDone() {
        func dots(_ round: Int, _ interval: FocusInterval, _ phase: TimerPhase,
                  _ reason: FocusCompletionReason? = nil) -> [NotchAgenda.RoundDot] {
            NotchAgenda.roundDots(round: round, total: 4, interval: interval, phase: phase, completionReason: reason)
        }
        #expect(dots(1, .focus, .running) == [.current, .upcoming, .upcoming, .upcoming])
        #expect(dots(2, .focus, .paused) == [.done, .current, .upcoming, .upcoming])
        #expect(dots(2, .shortBreak, .running) == [.done, .done, .upcoming, .upcoming])
        #expect(dots(3, .focus, .completed, .elapsed) == [.done, .done, .done, .upcoming])
        #expect(dots(3, .focus, .completed, .skipped) == [.done, .done, .current, .upcoming])
        #expect(dots(4, .longBreak, .running) == [.done, .done, .done, .done])
        #expect(NotchAgenda.roundDots(round: 9, total: 0, interval: .focus, phase: .running, completionReason: nil)
                == [.current])
    }

    @Test func focusEndsOnlyWhileRunning() throws {
        let now = try Date("2026-12-18T14:00:00Z", strategy: .iso8601)
        #expect(NotchAgenda.endsAt(phase: .running, remaining: 600, now: now) == now.addingTimeInterval(600))
        #expect(NotchAgenda.endsAt(phase: .paused, remaining: 600, now: now) == nil)
        #expect(NotchAgenda.endsAt(phase: .running, remaining: 0, now: now) == nil)
        #expect(NotchAgenda.endsAt(phase: .idle, remaining: 1500, now: now) == nil)
    }

    @Test func calendarNextEventStartsInRoundedMinutes() throws {
        let now = try Date("2026-11-01T05:30:00Z", strategy: .iso8601)
        #expect(NotchAgenda.startsIn(now, now: now) == "Starting now")
        #expect(NotchAgenda.startsIn(now.addingTimeInterval(30), now: now) == "Starts in 1 min")
        #expect(NotchAgenda.startsIn(now.addingTimeInterval(25 * 60), now: now) == "Starts in 25 min")
        #expect(NotchAgenda.startsIn(now.addingTimeInterval(2 * 3600), now: now) == "Starts in 2 h")
        #expect(NotchAgenda.startsIn(now.addingTimeInterval(2 * 3600 + 300), now: now) == "Starts in 2 h 5 min")
        #expect(NotchAgenda.startsIn(now.addingTimeInterval(26 * 3600), now: now) == "Starts in 1 day")
        #expect(NotchAgenda.startsIn(now.addingTimeInterval(50 * 3600), now: now) == "Starts in 2 days")

        let list = collection("work", events: [
            try timed("ongoing", "2026-11-01T05:00:00Z", "2026-11-01T06:00:00Z"),
            try timed("standup", "2026-11-01T14:00:00Z", "2026-11-01T14:15:00Z")
        ])
        let days = NotchAgenda.upcoming(from: now, calendar: calendar) { _ in ([list], true) }
        let next = try #require(NotchAgenda.nextEvent(in: days))
        #expect(next.row.event.id == "standup")
        #expect(NotchAgenda.nextEvent(in: []) == nil)
    }
}

private func instant(_ isoDate: String) throws -> Date {
    try Date(isoDate, strategy: .iso8601)
}

private func timed(_ id: String, _ start: String, _ end: String) throws -> GoogleSnapshot.Event {
    try .init(id: id, title: id, timing: .timed(start: instant(start), end: instant(end), timeZone: nil),
              recurringID: nil)
}

private func collection(_ id: String, events: [GoogleSnapshot.Event]) -> GoogleSnapshot.CalendarList {
    .init(id: id, title: id, accessRole: "reader", timeZone: nil, cursor: "", events: events)
}
