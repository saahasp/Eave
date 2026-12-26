import Foundation
import EaveDomain
import EavePersistence
import Testing

struct DailyIntelligenceTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func instant(_ day: Int = 13, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: .init(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func task(_ id: String, connection: UUID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!)
        -> DailyPlan.TaskReference {
        .init(connection: connection, link: .init(listID: "sample-list", taskID: id))
    }

    @Test func dailyPlanReopensAndRollsForwardOnlyExplicitly() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("local.sqlite")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = LocalProductivityStore(url: url)
        let day = GoogleDay(instant(13, 15), in: calendar.timeZone)
        let next = try #require(day.adding(days: 1))
        let previous = try store.load()
        #expect(previous.dailyPlans == nil)

        var plan = DailyPlan()
        ["one", "two", "three", "extra", "one"].forEach { plan.addPriority(task($0)) }
        plan.movePriority(task("two"), by: -1)
        #expect(plan.priorities == [task("two"), task("one"), task("three")])
        let block = DailyPlan.Block(task: task("one"), interval: .init(start: instant(13, 16), end: instant(13, 17)))
        let hours = try #require(DailyAvailability.studyHours(at: instant(13, 15), calendar: calendar))
        let scheduled = plan.schedule(block, within: hours, busy: [])
        #expect(scheduled)
        var snapshot = previous
        snapshot.dailyPlans = [day.rawValue: plan]
        try store.save(snapshot, replacing: previous)
        let reopened = try LocalProductivityStore(url: url).load()
        let plans = try #require(reopened.dailyPlans)
        #expect(plans[day.rawValue]?.blocks == [block])
        #expect(plans[next.rawValue] == nil)
        #expect(DailyPlan.carryover(in: plans, before: next, unfinished: [
            task("one"), task("three", connection: UUID())
        ]) == [task("one")])
        var reordered = try #require(plans[day.rawValue])
        reordered.removePriority(task("one"))
        #expect(reordered.blocks == [block])
        #expect(reordered.priorities == [task("two"), task("three")])
    }

    @Test func calendarAvailabilityMergesOverlapsAndAllowsTouchingBoundaries() throws {
        let date = instant(13, 9)
        let day = GoogleDay(date, in: calendar.timeZone)
        let bounds = try #require(calendar.dateInterval(of: .day, for: date))
        let hours = try #require(DailyAvailability.studyHours(at: date, calendar: calendar))
        func event(_ id: String, at start: Date, end: Date, busy: Bool = true) -> GoogleSnapshot.Event {
            .init(id: id, title: id, timing: .timed(start: start, end: end, timeZone: "Europe/London"),
                  recurringID: nil, blocksAvailability: busy)
        }
        let events = [event("overnight", at: instant(12, 20), end: instant(13, 10)),
                      event("overlapping", at: instant(13, 9, 40), end: instant(13, 11)),
                      event("free", at: instant(13, 12), end: instant(13, 14), busy: false),
                      event("next", at: instant(13, 14), end: instant(13, 16))]
        let busy = DailyAvailability.busy(events: events, day: bounds, civilDay: day)
        let gaps = DailyAvailability.gaps(in: hours, busy: busy)
        #expect(gaps == [.init(start: instant(13, 11), end: instant(13, 14)),
                         .init(start: instant(13, 16), end: instant(13, 22))])
        var plan = DailyPlan()
        let overlapsEvent = plan.schedule(.init(task: task("one"), interval: .init(start: instant(13, 10, 30), end: instant(13, 11, 30))),
                                          within: hours, busy: busy)
        let touchesEvent = plan.schedule(.init(task: task("one"), interval: .init(start: instant(13, 11), end: instant(13, 14))),
                                         within: hours, busy: busy)
        let overlapsPlan = plan.schedule(.init(task: task("two"), interval: .init(start: instant(13, 12), end: instant(13, 13))),
                                         within: hours, busy: busy)
        #expect(!overlapsEvent)
        #expect(touchesEvent)
        #expect(!overlapsPlan)
        let tomorrow = try #require(day.adding(days: 1))
        let allDay = GoogleSnapshot.Event(id: "all-day", title: "All day", timing: .allDay(start: day, exclusiveEnd: tomorrow),
                                          recurringID: nil, blocksAvailability: true)
        #expect(DailyAvailability.gaps(in: hours, busy: DailyAvailability.busy(events: [allDay], day: bounds, civilDay: day)).isEmpty)
    }

    @Test func captureParsesDatesTimesAndDurations() {
        let now = instant(13, 14)
        func parse(_ phrase: String) -> CommandCapture { .interpret(phrase, now: now, calendar: calendar) }
        #expect(parse("Finish 12-341 homework tomorrow") == .init(action: .task, title: "Finish 12-341 homework", day: GoogleDay("2026-12-14")))
        #expect(parse("Submit lab report Friday").day == GoogleDay("2026-12-18"))
        #expect(parse("Study 12-290 for 45 minutes") == .init(action: .focus, title: "12-290", minutes: 45))
        #expect(parse("Start a 25 minute focus session") == .init(action: .focus, minutes: 25))
        #expect(parse("Remind me to email professor tomorrow at 3pm") == .init(
            action: .reminder, title: "email professor", day: GoogleDay("2026-12-14"), time: instant(14, 15)))
        #expect(parse("Countdown to March 15") == .init(action: .countdown, title: "March 15", day: GoogleDay("2027-03-15")))
        let timedTask = parse("Submit lab report 2026-12-18 at 15:30")
        #expect(timedTask.title == "Submit lab report")
        #expect(timedTask.time == instant(18, 15, 30))
    }

    @Test func ambiguousCapturePreservesReviewableInformation() {
        let now = instant(13, 14)
        func parse(_ phrase: String) -> CommandCapture { .interpret(phrase, now: now, calendar: calendar) }
        let ambiguous = parse("Remind me to email professor tomorrow at 3")
        #expect(ambiguous.day == GoogleDay("2026-12-14") && ambiguous.time == nil)
        #expect(ambiguous.warning?.contains("3") == true)
        let invalid = parse("Submit lab report on 2027-02-30")
        #expect(invalid.title == "Submit lab report on 2027-02-30")
        #expect(invalid.warning != nil)
        let unsupported = parse("Study networks for all afternoon")
        #expect(unsupported.minutes == nil && unsupported.warning?.contains("all afternoon") == true)
        let springForward = CommandCapture.interpret("Remind me to call on 2027-03-14 at 2:30am", now: now, calendar: calendar)
        #expect(springForward.day == GoogleDay("2027-03-14") && springForward.time == nil && springForward.warning != nil)
    }

    @Test func taskLinkedFocusAcceptsReviewedDurationWithoutChangingSettings() {
        let settings = FocusSettings()
        let link = task("reviewed").link
        let clock = TimerSample(wallTime: instant(13, 15), elapsedTime: 0, bootID: "synthetic")
        var timer = FocusTimer()
        timer.start(settings: settings, at: clock, objective: "Synthetic lab", linkedTask: link, customSeconds: 45 * 60)
        #expect(timer.linkedTask == link && timer.objective == "Synthetic lab")
        #expect(timer.remaining(at: clock) == 45 * 60)
    }
}
