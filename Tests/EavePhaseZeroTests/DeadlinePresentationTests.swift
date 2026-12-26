import Foundation
import EaveDomain
import Testing

/// ADR 0009 coverage with synthetic courses, titles and events only.
struct DeadlinePresentationTests {
    private let eastern = TimeZone(identifier: "America/New_York")!
    private let connection = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!
    private let other = UUID(uuidString: "55555555-5555-5555-5555-555555555555")!

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = eastern
        return calendar
    }

    private func local(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: .init(year: 2027, month: month, day: day, hour: hour, minute: minute))!
    }

    private func item(_ uid: String, _ deadline: DueDeadline, code: String? = "SYN-101") -> CanvasItem {
        CanvasItem(uid: uid, kind: .assignment, title: "Synthetic \(uid)", displayTitle: "Synthetic \(uid)",
                   courseCode: code, deadline: deadline, link: nil)
    }

    // MARK: Canvas policy

    @Test func baselineIsSetOnceAndResolvesEarlierDeadlines() throws {
        var preferences = CanvasPreferences()
        let connectedAt = local(1, 20, 9)
        #expect(preferences.baseline(for: connection) == nil)
        let first = preferences.establishBaseline(for: connection, at: connectedAt)
        // A later launch never moves the baseline.
        let second = preferences.establishBaseline(for: connection, at: local(2, 1, 9))
        #expect(first && !second)
        #expect(preferences.baseline(for: connection) == connectedAt)

        let lastTerm = item("event-assignment-1", .instant(local(1, 19, 23, 59)))
        let lastTermDay = item("event-assignment-2", .day(GoogleDay("2027-01-19")!))
        let sameDay = item("event-assignment-3", .day(GoogleDay("2027-01-20")!))
        let afterwards = item("event-assignment-4", .instant(local(1, 20, 12)))
        let placed = preferences.placed([lastTerm, lastTermDay, sameDay, afterwards], connection: connection,
                                        now: local(1, 20, 13), calendar: calendar)
        #expect(placed.map(\.item.uid) == ["event-assignment-3", "event-assignment-4"])
        #expect(placed.map(\.group) == [.today, .overdue])
        // The baseline created no Done marks.
        #expect(!preferences.isDone(lastTerm.uid, connection: connection))

        // Existing 2.2 data without baselines still decodes; a baseline then applies at first 2.2.1 launch.
        let legacy = Data(#"{"done":[],"courseNames":{},"showsCalendarEvents":false}"#.utf8)
        var upgraded = try JSONDecoder().decode(CanvasPreferences.self, from: legacy)
        #expect(upgraded.baseline(for: connection) == nil)
        #expect(upgraded.placed([lastTerm], connection: connection, now: local(1, 20, 13), calendar: calendar).map(\.group) == [.overdue])
        upgraded.establishBaseline(for: connection, at: local(1, 20, 13))
        #expect(upgraded.placed([lastTerm], connection: connection, now: local(1, 20, 13), calendar: calendar).isEmpty)
        let roundTrip = try JSONDecoder().decode(CanvasPreferences.self, from: JSONEncoder().encode(upgraded))
        #expect(roundTrip == upgraded)

        // Baselines belong to one connection and go with it.
        #expect(preferences.baseline(for: other) == nil)
        preferences.removeConnection(connection)
        #expect(preferences.baseline(for: connection) == nil)
    }

    @Test func missedCanvasItemsMoveToPastAfterFortyEightHours() {
        let due = local(1, 20, 23, 59)
        let deadline = DueDeadline.instant(due)
        let baseline = local(1, 10, 9)
        #expect(DueWork.canvasGroup(for: deadline, baseline: baseline, now: due.addingTimeInterval(-60), calendar: calendar) == .today)
        #expect(DueWork.canvasGroup(for: deadline, baseline: baseline, now: due.addingTimeInterval(60), calendar: calendar) == .overdue)
        #expect(DueWork.canvasGroup(for: deadline, baseline: baseline, now: due.addingTimeInterval(48 * 3600), calendar: calendar) == .overdue)
        #expect(DueWork.canvasGroup(for: deadline, baseline: baseline, now: due.addingTimeInterval(48 * 3600 + 1), calendar: calendar) == .past)

        // A date-only deadline is missed at the end of its day.
        let day = DueDeadline.day(GoogleDay("2027-01-20")!)
        #expect(DueWork.canvasGroup(for: day, baseline: baseline, now: local(1, 22, 23, 59), calendar: calendar) == .overdue)
        #expect(DueWork.canvasGroup(for: day, baseline: baseline, now: local(1, 23, 0, 1), calendar: calendar) == .past)

        // Google Tasks keep their overdue state with no window.
        #expect(DueWork.group(for: day, now: local(3, 1, 9), calendar: calendar) == .overdue)

        // Upcoming groups.
        let now = local(1, 20, 9)
        #expect(DueWork.group(for: .day(GoogleDay("2027-01-21")!), now: now, calendar: calendar) == .tomorrow)
        #expect(DueWork.group(for: .day(GoogleDay("2027-01-25")!), now: now, calendar: calendar) == .thisWeek)
        #expect(DueWork.group(for: .day(GoogleDay("2027-02-25")!), now: now, calendar: calendar) == .later)
    }

    @Test func pastItemsAreNotCountedAndDoneMarksStillWork() {
        var preferences = CanvasPreferences()
        preferences.establishBaseline(for: connection, at: local(1, 10, 9))
        let now = local(1, 25, 12)
        let past = item("event-assignment-10", .instant(local(1, 20, 23, 59)))
        let overdue = item("event-assignment-11", .instant(local(1, 24, 23, 59)))
        let today = item("event-assignment-12", .instant(local(1, 25, 23, 59)))
        let items = [past, overdue, today]

        let placed = preferences.placed(items, connection: connection, now: now, calendar: calendar)
        #expect(placed.map(\.group) == [.past, .overdue, .today])
        // The briefing, notch and menu bar count only Overdue and Today.
        #expect(placed.filter { $0.group.isCounted }.map(\.item.uid) == [overdue.uid, today.uid])

        // Done removes an item from every group, including Past; Undo restores it to its group.
        preferences.setDone(true, uid: past.uid, connection: connection, at: now)
        preferences.setDone(true, uid: overdue.uid, connection: connection, at: now)
        #expect(preferences.placed(items, connection: connection, now: now, calendar: calendar).map(\.item.uid) == [today.uid])
        preferences.setDone(false, uid: past.uid, connection: connection, at: now)
        #expect(preferences.placed(items, connection: connection, now: now, calendar: calendar).map(\.group) == [.past, .today])
        #expect(preferences.isDone(overdue.uid, connection: connection))
    }

    // MARK: Now and Next

    @Test func freeEventsBoundNowWithoutChangingAvailability() {
        let now = local(1, 20, 14, 34)
        let flightStart = local(1, 20, 16, 10)
        let flight = GoogleSnapshot.Event(id: "flight", title: "Synthetic flight",
                                          timing: .timed(start: flightStart, end: local(1, 20, 19), timeZone: nil),
                                          recurringID: nil, blocksAvailability: false)
        let meeting = GoogleSnapshot.Event(id: "meeting", title: "Synthetic meeting",
                                           timing: .timed(start: local(1, 20, 20), end: local(1, 20, 21), timeZone: nil),
                                           recurringID: nil, blocksAvailability: true)
        let day = calendar.dateInterval(of: .day, for: now)!
        let civil = GoogleDay(now, in: eastern)

        let busy = DailyAvailability.busy(events: [flight, meeting], day: day, civilDay: civil)
        // The free flight leaves study time open, exactly as before.
        #expect(busy == [DateInterval(start: local(1, 20, 20), end: local(1, 20, 21))])
        let gaps = DailyAvailability.gaps(in: DateInterval(start: now, end: local(1, 20, 22)), busy: busy)
        #expect(gaps.first == DateInterval(start: now, end: local(1, 20, 20)))

        // Now stops at the flight rather than the next busy event.
        #expect(DailyAvailability.freeUntil(at: now, gaps: gaps, events: [flight, meeting]) == flightStart)
        #expect(DailyAvailability.freeUntil(at: now, gaps: gaps, events: [meeting]) == local(1, 20, 20))
        // Not in a gap: no "Free until".
        #expect(DailyAvailability.freeUntil(at: local(1, 20, 20, 30), gaps: gaps, events: [flight, meeting]) == nil)
    }

    // MARK: Up next

    private func candidate(_ id: String, _ source: UpNext.Candidate.Source, _ deadline: DueDeadline?,
                           now: Date, done: Bool = false, canvasBaseline: Date? = nil) -> UpNext.Candidate {
        let group = deadline.flatMap { deadline -> DueWork.Group? in
            source == .canvas ? DueWork.canvasGroup(for: deadline, baseline: canvasBaseline, now: now, calendar: calendar)
                : DueWork.group(for: deadline, now: now, calendar: calendar)
        }
        return UpNext.Candidate(id: id, source: source, title: "Synthetic \(id)", deadline: deadline, group: group, done: done)
    }

    @Test func upNextRanking() {
        let now = local(1, 20, 10)
        let baseline = local(1, 10, 9)
        let soon = candidate("task-soon", .googleTask, .day(GoogleDay("2027-01-22")!), now: now)
        let later = candidate("canvas-later", .canvas, .instant(local(1, 27, 23, 59)), now: now, canvasBaseline: baseline)
        let overdue = candidate("canvas-overdue", .canvas, .instant(local(1, 19, 23, 59)), now: now, canvasBaseline: baseline)
        let past = candidate("canvas-past", .canvas, .instant(local(1, 12, 23, 59)), now: now, canvasBaseline: baseline)
        let resolved = candidate("canvas-resolved", .canvas, .instant(local(1, 5, 23, 59)), now: now, canvasBaseline: baseline)
        let done = candidate("task-done", .googleTask, .day(GoogleDay("2027-01-19")!), now: now, done: true)
        let undated = candidate("task-undated", .googleTask, nil, now: now)
        let all = [soon, later, overdue, past, resolved, done, undated]

        // Overdue within the window first, then the soonest deadline. Done, Past, resolved and undated items are skipped.
        #expect(UpNext.rank(all, zone: eastern).map(\.id) == ["canvas-overdue", "task-soon", "canvas-later"])
        // A planned study block's open task leads, even without a deadline.
        #expect(UpNext.rank(all, planned: "task-undated", zone: eastern).first?.id == "task-undated")
        #expect(UpNext.rank(all, planned: "canvas-later", zone: eastern).map(\.id) == ["canvas-later", "canvas-overdue", "task-soon"])
        // A planned task that is already done does not lead.
        #expect(UpNext.rank(all, planned: "task-done", zone: eastern).first?.id == "canvas-overdue")
    }

    @Test func upNextBreaksMixedTiesDeterministically() {
        let now = local(1, 20, 10)
        let day = DueDeadline.day(GoogleDay("2027-01-21")!)
        let google = UpNext.Candidate(id: "g", source: .googleTask, title: "Same title", deadline: day, group: .tomorrow)
        let canvas = UpNext.Candidate(id: "c", source: .canvas, title: "Same title", deadline: day, group: .tomorrow)
        #expect(UpNext.rank([canvas, google], zone: eastern).map(\.id) == ["g", "c"])
        #expect(UpNext.rank([google, canvas], zone: eastern).map(\.id) == ["g", "c"])
        // A timed Canvas deadline on the same day ranks before a date-only Google task.
        let timed = candidate("c-timed", .canvas, .instant(local(1, 21, 23, 59)), now: now, canvasBaseline: local(1, 1, 0))
        #expect(UpNext.rank([google, timed], zone: eastern).map(\.id) == ["c-timed", "g"])
    }

    // MARK: Course display

    @Test func courseLabelsAndColors() {
        #expect(CourseDisplay.label(for: "12345") == "12-345")
        #expect(CourseDisplay.label(for: "1824") == "1824")
        #expect(CourseDisplay.label(for: "123451") == "123451")
        #expect(CourseDisplay.label(for: "12-345") == "12-345")
        #expect(CourseDisplay.label(for: "SYN-101") == "SYN-101")
        #expect(CourseDisplay.label(for: "1824a") == "1824a")
        #expect(CourseDisplay.label(for: "１８２４０") == "１８２４０")
        #expect(CourseDisplay.label(for: "12345", customNames: ["12345": "Synthetic Systems"]) == "Synthetic Systems")

        var preferences = CanvasPreferences()
        preferences.setCourseName("Synthetic Systems", for: "12345")
        #expect(preferences.courseLabel(for: "12345") == "Synthetic Systems")
        #expect(preferences.courseLabel(for: "97531") == "97-531")
        #expect(preferences.courseLabel(for: nil) == nil)

        // Stable across calls and launches (fixed FNV-1a values), independent of the display name.
        #expect(CourseDisplay.colorSlot(for: "12345") == CourseDisplay.colorSlot(for: "12345"))
        let slots = ["12345", "97531", "SYN-101", "SYN-202"].map(CourseDisplay.colorSlot(for:))
        #expect(slots.allSatisfy { (0..<CourseDisplay.paletteSize).contains($0) })
        #expect(CourseDisplay.colorSlot(for: "") == Int(2_166_136_261 % 8))
        #expect(CourseDisplay.colorSlot(for: "a") == Int(UInt32(0xE40C292C) % 8))
    }

    // MARK: Briefing

    @Test func briefingLineUsesTodaysFocusTotal() {
        let day = calendar.dateInterval(of: .day, for: local(1, 20, 12))!
        func entry(_ kind: FocusInterval, ended: Date, active: TimeInterval) -> FocusHistoryEntry {
            FocusHistoryEntry(intervalID: UUID(), mode: .pomodoro, kind: kind, reason: .elapsed, round: 1, startedAt: nil,
                              endedAt: ended, plannedSeconds: 1500, activeSeconds: active, recovered: false, task: nil, title: nil)
        }
        let entries = [
            entry(.focus, ended: local(1, 20, 9), active: 900),
            entry(.focus, ended: local(1, 20, 11), active: 600),
            entry(.shortBreak, ended: local(1, 20, 11, 5), active: 300),
            entry(.focus, ended: local(1, 19, 22), active: 1500),
            entry(.focus, ended: local(1, 20, 11, 30), active: 0),
        ]
        let summary = FocusDaySummary(entries, in: day)
        #expect(summary == FocusDaySummary(focusedSeconds: 1500, intervals: 2))
        #expect(summary.focusedMinutes == 25)

        let now = local(1, 20, 14, 34)
        let line = TodayBriefing.line(next: ("Flight", local(1, 20, 16, 10)), now: now, overdue: 0, dueThisWeek: 3, focus: summary)
        #expect(line == "Flight in 1 h 36 min · 3 due this week · 25 min focused today")
        #expect(TodayBriefing.line(next: nil, now: now, overdue: 2, dueThisWeek: 0, focus: .init(focusedSeconds: 30, intervals: 1))
                == "2 overdue")
        #expect(TodayBriefing.line(next: nil, now: now, overdue: 0, dueThisWeek: 0, focus: nil).isEmpty)
    }
}
