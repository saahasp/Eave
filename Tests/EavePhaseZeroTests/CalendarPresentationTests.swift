import Foundation
import EaveDomain
import Testing

// Synthetic data only.
struct CalendarPresentationTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func instant(_ hour: Int, _ minute: Int = 0, day: Int = 14) -> Date {
        calendar.date(from: .init(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func interval(_ from: (Int, Int), _ to: (Int, Int), day: Int = 14) -> DateInterval {
        DateInterval(start: instant(from.0, from.1, day: day), end: instant(to.0, to.1, day: day))
    }

    private func dayBounds(_ day: Int) -> DateInterval { calendar.dateInterval(of: .day, for: instant(12, day: day))! }

    private let connection = UUID(uuidString: "00000000-0000-0000-0000-0000000000C1")!

    private func block(_ interval: DateInterval, task: String = "synthetic-task") -> DailyPlan.Block {
        .init(task: .init(connection: connection, link: FocusTaskLink(listID: "synthetic-list", taskID: task)), interval: interval)
    }

    // MARK: Color

    @Test func providerColorWinsWhenPresent() {
        #expect(CalendarColor.resolve(hex: "#FF8000", id: "cal-a") == .provider(red: 1, green: 128.0 / 255, blue: 0))
        #expect(CalendarColor.resolve(hex: "0080ff", id: "cal-a") == .provider(red: 0, green: 128.0 / 255, blue: 1))
    }

    @Test func fallbackPaletteIsStableAndInRange() {
        let first = CalendarColor.resolve(hex: nil, id: "synthetic-calendar")
        #expect(first == CalendarColor.resolve(hex: "not a color", id: "synthetic-calendar"))
        #expect(first == CalendarColor.resolve(hex: "#12345", id: "synthetic-calendar"))
        for id in ["a", "b", "synthetic-calendar", "another@example.invalid", String(repeating: "z", count: 500)] {
            guard case .palette(let slot) = CalendarColor.resolve(hex: nil, id: id) else {
                Issue.record("Expected a palette color"); continue
            }
            #expect((0..<CalendarColor.paletteCount).contains(slot))
            #expect(CalendarColor.resolve(hex: "", id: id) == .palette(slot))
        }
        #expect(CalendarColor.resolve(hex: nil, id: "a") != CalendarColor.resolve(hex: nil, id: "b"))
    }

    // MARK: Study overlays

    @Test func sessionsAreProjectedOntoTheDaysTheyOverlap() throws {
        var today = DailyPlan()
        let morning = block(interval((9, 0), (10, 0)))
        let late = block(.init(start: instant(23, 30), end: instant(0, 30, day: 15)), task: "late")
        let placedMorning = today.schedule(morning, within: dayBounds(14), busy: [])
        #expect(placedMorning)
        let placedLate = today.schedule(late, within: .init(start: instant(0), end: instant(1, day: 15)), busy: [])
        #expect(placedLate)
        var tomorrow = DailyPlan()
        let next = block(interval((14, 0), (15, 0), day: 15), task: "next")
        let placedNext = tomorrow.schedule(next, within: dayBounds(15), busy: [])
        #expect(placedNext)
        let plans = ["2026-12-14": today, "2026-12-15": tomorrow, "bad-key": tomorrow]

        let monday = StudyOverlay.sessions(plans: plans, in: dayBounds(14))
        #expect(monday.map(\.block.id) == [morning.id, late.id])
        #expect(monday.allSatisfy { $0.planDay == GoogleDay("2026-12-14") })
        let tuesday = StudyOverlay.sessions(plans: plans, in: dayBounds(15))
        #expect(tuesday.map(\.block.id) == [late.id, next.id])
        #expect(tuesday.last?.planDay == GoogleDay("2026-12-15"))
        #expect(StudyOverlay.sessions(plans: plans, in: dayBounds(16)).isEmpty)
    }

    @Test func openWindowsAreForTodayOnlyAndRespectSessions() {
        let now = instant(15, 10)
        let busy = [interval((16, 0), (17, 0))]
        let sessions = [interval((18, 0), (19, 0))]
        let gaps = StudyOverlay.openGaps(on: instant(12), now: now, calendar: calendar, availabilityComplete: true,
                                         hours: .standard, busy: busy, sessions: sessions)
        #expect(gaps == [.init(start: now, end: instant(16)), interval((17, 0), (18, 0)), interval((19, 0), (22, 0))])
        #expect(StudyOverlay.openGaps(on: instant(12, day: 15), now: now, calendar: calendar, availabilityComplete: true,
                                      hours: .standard, busy: [], sessions: []).isEmpty)
        #expect(StudyOverlay.openGaps(on: instant(12, day: 13), now: now, calendar: calendar, availabilityComplete: true,
                                      hours: .standard, busy: [], sessions: []).isEmpty)
    }

    @Test func staleCoverageWithholdsOpenWindows() {
        #expect(StudyOverlay.openGaps(on: instant(12), now: instant(9), calendar: calendar, availabilityComplete: false,
                                      hours: .standard, busy: [], sessions: []).isEmpty)
    }

    @Test func windowsRoundUpAndDropShortGaps() {
        let gaps = [DateInterval(start: instant(15, 10).addingTimeInterval(20), end: instant(16)),
                    interval((16, 30), (16, 44)), interval((17, 0), (17, 15))]
        #expect(StudyOverlay.windows(from: gaps) == [interval((15, 11), (16, 0)), interval((17, 0), (17, 15))])
    }

    // MARK: Deadline band

    private func canvasItem(_ uid: String, _ deadline: DueDeadline, course: String = "SYN 101") -> CanvasItem {
        CanvasItem(uid: uid, kind: .assignment, title: "Synthetic \(uid)", displayTitle: "Synthetic \(uid)",
                   courseCode: course, deadline: deadline, link: nil, courseID: "900")
    }

    @Test func deadlineBandMergesCanvasAndTasksExcludingDoneBaselineAndPast() throws {
        let now = instant(15)
        var preferences = CanvasPreferences()
        let established = preferences.establishBaseline(for: connection, at: instant(8, day: 10))
        #expect(established)
        let open = canvasItem("event-assignment-1", .instant(instant(23, 59)))
        let done = canvasItem("event-assignment-2", .instant(instant(17)))
        let resolved = canvasItem("event-assignment-3", .instant(instant(7, day: 10)))
        let past = canvasItem("event-assignment-4", .instant(instant(9, day: 11)))
        let overdue = canvasItem("event-assignment-5", .instant(instant(9, day: 13)))
        preferences.setDone(true, uid: done.doneKey, connection: connection, at: now)

        let canvas = CalendarDeadlineBand.canvas([open, done, resolved, past, overdue], connection: connection,
                                                 preferences: preferences, now: now, calendar: calendar)
        #expect(Set(canvas.map(\.title)) == ["Synthetic event-assignment-1", "Synthetic event-assignment-5"])
        #expect(canvas.first { $0.title.hasSuffix("-1") }?.time == instant(23, 59))
        #expect(canvas.first?.source == .canvas(courseCode: "SYN 101", courseID: "900"))

        let lists = [GoogleSnapshot.TaskList(id: "synthetic-list", title: "Synthetic", items: [
            .init(id: "t1", title: "Open task", completed: false, due: GoogleDay("2026-12-14")),
            .init(id: "t2", title: "Done task", completed: true, due: GoogleDay("2026-12-14")),
            .init(id: "t3", title: "Undated", completed: false, due: nil),
        ])]
        let tasks = CalendarDeadlineBand.tasks(lists)
        #expect(tasks.map(\.title) == ["Open task"])
        #expect(tasks.first?.time == nil)
        #expect(tasks.first?.source == .googleTask(list: "Synthetic"))

        let index = CalendarDeadlineBand.index(tasks + canvas, timeZone: calendar.timeZone)
        let today = try #require(index[GoogleDay("2026-12-14")!])
        #expect(today.map(\.title) == ["Synthetic event-assignment-1", "Open task"]
            || today.map(\.title) == ["Open task", "Synthetic event-assignment-1"])
        #expect(Set(today.map(\.id.first)) == ["canvas", "task"])
        #expect(index[GoogleDay("2026-12-13")!]?.map(\.title) == ["Synthetic event-assignment-5"])
        #expect(index[GoogleDay("2026-12-11")!] == nil)
    }

    // MARK: Today Schedule timeline

    private func freeUntil(now: Date, gaps: [DateInterval], events: [(DateInterval, Bool)]) -> Date? {
        DailyAvailability.freeUntil(at: now, gaps: gaps, events: events.enumerated().map { index, entry in
            GoogleSnapshot.Event(id: "e\(index)", title: "Synthetic", timing: .timed(start: entry.0.start, end: entry.0.end, timeZone: nil),
                                 recurringID: nil, blocksAvailability: !entry.1)
        })
    }

    @Test func timelineHasOneNowMarkerAndNoDuplicateNext() throws {
        let now = instant(15, 36)
        let earlier = ScheduleTimeline.Item(id: ["event", "a"], kind: .event(free: false), interval: interval((9, 0), (10, 0)))
        let next = ScheduleTimeline.Item(id: ["event", "b"], kind: .event(free: false), interval: interval((16, 10), (17, 0)))
        let later = ScheduleTimeline.Item(id: ["event", "c"], kind: .event(free: true), interval: interval((18, 0), (18, 30)))
        let window = ScheduleTimeline.Item(id: ["gap", "0"], kind: .window, interval: interval((17, 0), (22, 0)))
        let gaps = [DateInterval(start: now, end: instant(16, 10)), interval((17, 0), (22, 0))]
        let until = freeUntil(now: now, gaps: gaps, events: [(earlier.interval, false), (next.interval, false), (later.interval, true)])
        #expect(until == instant(16, 10))

        let layout = ScheduleTimeline.layout(items: [window, later, next, earlier], now: now, nextEventID: next.id, freeUntil: until)
        #expect(layout.earlier == [earlier])
        #expect(layout.nextID == next.id)
        #expect(layout.rows.count { if case .now = $0 { true } else { false } } == 1)
        #expect(layout.rows.first == .now(freeUntil: instant(16, 10)))
        let nextRows = layout.rows.filter { if case .item(let item, _) = $0 { item.id == next.id } else { false } }
        #expect(nextRows == [.item(next, .next(startsIn: 34 * 60))])
        #expect(layout.rows.dropFirst() == [.item(next, .next(startsIn: 34 * 60)), .item(window, .none), .item(later, .none)])
        #expect(layout.currentWindow == nil)

        // The window that starts now joins the Now marker rather than repeating "free until" as a row.
        let current = ScheduleTimeline.Item(id: ["gap", "first"], kind: .window, interval: .init(start: instant(15, 37), end: instant(16, 10)))
        let joined = ScheduleTimeline.layout(items: [current, next, window], now: now, nextEventID: next.id, freeUntil: until)
        #expect(joined.currentWindow == current)
        #expect(joined.rows == [.now(freeUntil: instant(16, 10)), .item(next, .next(startsIn: 34 * 60)), .item(window, .none)])
    }

    @Test func freeUntilStopsAtAFreeNextEventAndIsHiddenWhileBusy() {
        let now = instant(15)
        let free = ScheduleTimeline.Item(id: ["event", "free"], kind: .event(free: true), interval: interval((15, 30), (16, 0)))
        let gaps = [interval((15, 0), (22, 0))]
        let until = freeUntil(now: now, gaps: gaps, events: [(free.interval, true)])
        #expect(until == instant(15, 30))
        let layout = ScheduleTimeline.layout(items: [free], now: now, nextEventID: free.id, freeUntil: until)
        #expect(layout.rows == [.now(freeUntil: instant(15, 30)), .item(free, .next(startsIn: 30 * 60))])

        let busy = ScheduleTimeline.Item(id: ["event", "busy"], kind: .event(free: false), interval: interval((14, 30), (15, 20)))
        let session = ScheduleTimeline.Item(id: ["block"], kind: .session, interval: interval((14, 45), (15, 15)))
        let during = ScheduleTimeline.layout(items: [busy], now: now, nextEventID: nil, freeUntil: nil)
        #expect(during.rows == [.item(busy, .current(remaining: 20 * 60)), .now(freeUntil: nil)])
        let studying = ScheduleTimeline.layout(items: [session], now: now, nextEventID: nil, freeUntil: instant(16))
        #expect(studying.rows == [.item(session, .current(remaining: 15 * 60)), .now(freeUntil: nil)])
    }

    @Test func nextOnALaterDayIsNotMarkedToday() {
        let now = instant(20)
        let done = ScheduleTimeline.Item(id: ["event", "a"], kind: .event(free: false), interval: interval((9, 0), (10, 0)))
        let layout = ScheduleTimeline.layout(items: [done], now: now, nextEventID: ["event", "tomorrow"], freeUntil: nil)
        #expect(layout.nextID == nil)
        #expect(layout.rows == [.now(freeUntil: nil)])
    }

    // MARK: Keyboard

    @Test func calendarShortcutsAreUniqueAndAvoidAppShortcuts() {
        let bindings = CalendarKeyCommand.allCases.map(\.binding)
        #expect(Set(bindings).count == bindings.count)
        #expect(Set(bindings).isDisjoint(with: CalendarKeyCommand.reserved))
        #expect(CalendarKeyCommand.week.binding == .init("2", [.command, .control]))
        #expect(CalendarKeyCommand.reserved.contains(.init("2", [.command])))
    }
}
