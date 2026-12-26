import Foundation
import EaveDomain
import Testing

/// Today's week strip, Due Soon sections, precise relative times and Up next reasons, with synthetic data only.
struct TodayGlanceTests {
    private let eastern = TimeZone(identifier: "America/New_York")!

    private func calendar(firstWeekday: Int = 1) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = eastern
        calendar.locale = Locale(identifier: "en_US")
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    private func local(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, year: Int = 2027) -> Date {
        calendar().date(from: .init(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func day(_ raw: String) -> GoogleDay { GoogleDay(raw)! }

    /// ICU separates the time and AM/PM with a narrow no-break space.
    private func plain(_ text: String) -> String { text.replacingOccurrences(of: "\u{202F}", with: " ") }

    private func placed(_ deadlines: [DueDeadline], now: Date, calendar: Calendar) -> [(deadline: DueDeadline, group: DueWork.Group)] {
        deadlines.compactMap { deadline in
            DueWork.group(for: deadline, now: now, calendar: calendar).map { (deadline, $0) }
        }
    }

    // MARK: Week strip

    @Test func weekStripBucketsByCivilDay() {
        let calendar = calendar()
        let now = local(1, 15, 10) // Friday
        var entries = placed([
            .instant(local(1, 15, 9)),            // overdue earlier today
            .day(day("2027-01-13")),              // overdue date-only
            .instant(local(1, 15, 23, 59)),       // today
            .day(day("2027-01-16")),              // tomorrow
            .instant(local(1, 21, 23, 30)),       // day 6, the last strip day
            .day(day("2027-01-22")),              // day 7: in Due Soon, beyond the strip
            .day(day("2027-02-20")),              // later, beyond the window
        ], now: now, calendar: calendar)
        entries.append((.instant(local(1, 10, 9)), .past))
        let load = WeekLoad(entries, now: now, calendar: calendar)

        #expect(load.days.count == WeekLoad.length)
        #expect(load.days.map(\.day.rawValue) == ["2027-01-15", "2027-01-16", "2027-01-17", "2027-01-18",
                                                  "2027-01-19", "2027-01-20", "2027-01-21"])
        #expect(load.overdue == 2)
        #expect(load.days.map(\.count) == [1, 1, 0, 0, 0, 0, 1])
        #expect(load.total == 5)
        #expect(load.days.first?.isToday == true && load.days.dropFirst().allSatisfy { !$0.isToday })
        #expect(load.days.map(\.urgency) == [.urgent, .soon, .none, .none, .none, .none, .light])
    }

    @Test func heavyDaysAreAtLeastSoon() {
        let calendar = calendar()
        let now = local(1, 15, 10)
        let monday = DueDeadline.day(day("2027-01-18"))
        let load = WeekLoad(placed([monday, monday, monday, .day(day("2027-01-19"))], now: now, calendar: calendar),
                            now: now, calendar: calendar)
        #expect(load.days[3].count == 3 && load.days[3].urgency == .soon)
        #expect(load.days[4].count == 1 && load.days[4].urgency == .light)
    }

    @Test func weekStripHandlesDaylightSavingTransitions() {
        let calendar = calendar()
        // Spring forward: Sunday, March 14, 2027 has 23 hours.
        let spring = local(3, 13, 12)
        let load = WeekLoad(placed([
            .instant(local(3, 14, 23, 30)),
            .instant(local(3, 15, 0, 15)),
            .instant(local(3, 14, 3, 30)),
        ], now: spring, calendar: calendar), now: spring, calendar: calendar)
        #expect(load.days.map(\.day.rawValue) == ["2027-03-13", "2027-03-14", "2027-03-15", "2027-03-16",
                                                  "2027-03-17", "2027-03-18", "2027-03-19"])
        #expect(load.days.map(\.count) == [0, 2, 1, 0, 0, 0, 0])
        #expect(DueWork.dayOffset(of: day("2027-03-15"), now: spring, calendar: calendar) == 2)

        // Fall back: Sunday, November 7, 2027 has 25 hours.
        let fall = local(11, 6, 23, 30)
        let autumn = WeekLoad(placed([.instant(local(11, 7, 23, 59)), .instant(local(11, 8, 0, 1))],
                                     now: fall, calendar: calendar), now: fall, calendar: calendar)
        #expect(autumn.days.prefix(3).map(\.count) == [0, 1, 1])
        #expect(DueWork.dayOffset(of: day("2027-11-08"), now: fall, calendar: calendar) == 2)
        #expect(plain(DueWork.preciseRelative(.instant(local(11, 7, 23, 59)), now: fall, calendar: calendar))
                == "tomorrow 11:59 PM")
    }

    @Test func weekStripCrossesTheYearBoundary() {
        let calendar = calendar()
        let now = local(12, 29, 8)
        let load = WeekLoad(placed([.day(GoogleDay("2028-01-01")!), .instant(local(1, 4, 9, year: 2028))],
                                   now: now, calendar: calendar), now: now, calendar: calendar)
        #expect(load.days.map(\.day.rawValue) == ["2027-12-29", "2027-12-30", "2027-12-31", "2028-01-01",
                                                  "2028-01-02", "2028-01-03", "2028-01-04"])
        #expect(load.days.map(\.count) == [0, 0, 0, 1, 0, 0, 1])
    }

    @Test func stripFiltersMatchDueSoon() {
        let zone = eastern
        let friday = day("2027-01-15")
        #expect(DueSoonFilter.overdue.includes(.day(friday), group: .overdue, zone: zone))
        #expect(!DueSoonFilter.overdue.includes(.day(friday), group: .today, zone: zone))
        #expect(DueSoonFilter.day(friday).includes(.instant(local(1, 15, 23)), group: .today, zone: zone))
        // A deadline missed earlier today belongs to the overdue cell, not today's.
        #expect(!DueSoonFilter.day(friday).includes(.instant(local(1, 15, 9)), group: .overdue, zone: zone))
        #expect(!DueSoonFilter.day(friday).includes(.instant(local(1, 15, 9)), group: .past, zone: zone))
    }

    // MARK: Due Soon sections

    @Test func sectionsSplitTheWindowAtTheWeekBoundary() {
        let sunday = calendar(firstWeekday: 1)
        let now = local(1, 14, 10) // Thursday
        func section(_ deadline: DueDeadline, _ calendar: Calendar) -> DueSoonSection? {
            DueWork.group(for: deadline, now: now, calendar: calendar)
                .flatMap { DueSoonSection(group: $0, deadline: deadline, now: now, calendar: calendar) }
        }
        #expect(section(.instant(local(1, 13, 9)), sunday) == .overdue)
        #expect(section(.day(day("2027-01-14")), sunday) == .today)
        #expect(section(.day(day("2027-01-15")), sunday) == .tomorrow)
        #expect(section(.day(day("2027-01-16")), sunday) == .thisWeek)
        #expect(section(.instant(local(1, 16, 23, 59)), sunday) == .thisWeek)
        #expect(section(.instant(local(1, 17, 0, 1)), sunday) == .later)
        #expect(section(.day(day("2027-01-21")), sunday) == .later)
        // Monday-first weeks keep Sunday in this week.
        let monday = calendar(firstWeekday: 2)
        #expect(section(.day(day("2027-01-17")), monday) == .thisWeek)
        #expect(section(.day(day("2027-01-18")), monday) == .later)
        // Past is not a section; it stays in its own collapsed group.
        #expect(DueSoonSection(group: .past, deadline: .day(day("2027-01-01")), now: now, calendar: sunday) == nil)
        #expect(DueSoonSection.allCases.map(\.title) == ["Overdue", "Today", "Tomorrow", "This week", "Later"])
    }

    @Test func groupingKeepsOrderAndDropsEmptySections() {
        let items: [(String, DueSoonSection?)] = [("a", .today), ("b", .overdue), ("c", .later), ("d", .today), ("e", nil)]
        let grouped = DueSoonSection.grouped(items) { $0.1 }
        #expect(grouped.map(\.section) == [.overdue, .today, .later])
        #expect(grouped.map { $0.items.map(\.0) } == [["b"], ["a", "d"], ["c"]])
        #expect(grouped.map(\.items.count) == [1, 2, 1])
        let none = DueSoonSection.grouped([(String, DueSoonSection?)]()) { $0.1 }
        #expect(none.isEmpty)
    }

    // MARK: Relative times

    @Test func preciseRelativeTimes() {
        let calendar = calendar()
        let noon = local(1, 15, 12) // Friday
        func text(_ deadline: DueDeadline, _ now: Date = noon) -> String {
            plain(DueWork.preciseRelative(deadline, now: now, calendar: calendar))
        }
        #expect(text(.instant(local(1, 15, 12, 0))) == "in 1 min")
        #expect(text(.instant(local(1, 15, 12, 45))) == "in 45 min")
        #expect(text(.instant(local(1, 15, 14, 20))) == "in 2 h 20 min")
        #expect(text(.instant(local(1, 15, 14))) == "in 2 h")
        #expect(text(.instant(local(1, 15, 15, 30))) == "in 3 h")
        #expect(text(.instant(local(1, 15, 23, 59))) == "in 11 h")
        #expect(text(.instant(local(1, 15, 23, 59)), local(1, 15, 8)) == "today 11:59 PM")
        #expect(text(.instant(local(1, 16, 23, 59))) == "tomorrow 11:59 PM")
        #expect(text(.instant(local(1, 19, 9))) == "Tuesday 9:00 AM")
        #expect(text(.instant(local(1, 25, 23, 59))) == "Jan 25, 11:59 PM")
        #expect(text(.instant(local(1, 15, 11, 15))) == "45 min ago")
        #expect(text(.instant(local(1, 15, 9))) == "3 h ago")
        #expect(text(.instant(local(1, 12, 9))) == "3 d ago")

        #expect(text(.day(day("2027-01-15"))) == "today")
        #expect(text(.day(day("2027-01-16"))) == "tomorrow")
        #expect(text(.day(day("2027-01-14"))) == "yesterday")
        #expect(text(.day(day("2027-01-12"))) == "3 days ago")
        #expect(text(.day(day("2027-01-19"))) == "Tuesday")
        #expect(text(.day(day("2027-01-25"))) == "Jan 25")
        #expect(plain(DueWork.duePhrase(.instant(local(1, 16, 23, 59)), now: noon, calendar: calendar))
                == "Due tomorrow 11:59 PM")
        #expect(DueWork.duePhrase(.instant(local(1, 15, 17)), now: noon, calendar: calendar) == "Due in 5 h")
    }

    // MARK: Up next reasons

    @Test func upNextExplainsTheRankingRule() {
        let calendar = calendar()
        let now = local(1, 15, 12)
        let canvas = UpNext.Candidate(id: "canvas:1", source: .canvas, title: "Synthetic 1",
                                      deadline: .instant(local(1, 15, 17)), group: .today)
        let late = UpNext.Candidate(id: "task:1", source: .googleTask, title: "Synthetic 2",
                                    deadline: .day(day("2027-01-14")), group: .overdue)
        let planned = UpNext.Candidate(id: "task:2", source: .googleTask, title: "Synthetic 3", deadline: nil, group: nil)

        // The reason reads the ranking; it doesn't reorder it.
        let ranked = UpNext.rank([canvas, late], zone: eastern)
        #expect(ranked.map(\.id) == ["task:1", "canvas:1"])
        #expect(UpNext.reason(for: canvas, planned: nil) == .soonest)
        #expect(UpNext.reason(for: late, planned: nil) == .overdue)
        #expect(UpNext.reason(for: planned, planned: "task:2") == .planned)

        #expect(UpNext.explanation(for: canvas, reason: .soonest, now: now, calendar: calendar) == "Due in 5 h · Canvas")
        #expect(UpNext.explanation(for: late, reason: .overdue, now: now, calendar: calendar)
                == "Overdue · Due yesterday · Google Tasks")
        let block = DateInterval(start: local(1, 15, 14), end: local(1, 15, 15))
        #expect(plain(UpNext.explanation(for: planned, reason: .planned, block: block, now: now, calendar: calendar))
                == "Study plan 2:00 PM–3:00 PM · Google Tasks")
    }

    // MARK: Empty and stale states

    @Test func emptyAndStaleStates() {
        #expect(TodayGlance.empty(hasSources: false, loading: false, hasItems: false) == .firstRun)
        #expect(TodayGlance.empty(hasSources: true, loading: true, hasItems: false) == .loading)
        #expect(TodayGlance.empty(hasSources: true, loading: false, hasItems: false) == .caughtUp)
        #expect(TodayGlance.empty(hasSources: true, loading: true, hasItems: true) == nil)

        let now = local(1, 15, 12)
        let fresh = local(1, 15, 11, 30), old = local(1, 15, 9), older = local(1, 15, 8)
        #expect(TodayGlance.staleSince([(fresh, 3600)], now: now) == nil)
        #expect(TodayGlance.staleSince([(fresh, 3600), (old, 3600), (older, 7200)], now: now) == older)
        #expect(TodayGlance.staleSince([], now: now) == nil)
    }
}

struct TodayKeyCommandTests {
    @Test func dueSoonKeysDoNotShadowAppOrCalendarShortcuts() {
        let bindings = TodayKeyCommand.allCases.map(\.binding)
        #expect(Set(bindings).count == bindings.count)
        #expect(Set(bindings).isDisjoint(with: CalendarKeyCommand.reserved))
        #expect(Set(bindings).isDisjoint(with: CalendarKeyCommand.allCases.map(\.binding)))
        #expect(TodayKeyCommand.markDone.binding == .init("d", [.command]))
        // ⌃⌘D (Look Up) stays reserved and distinct from ⌘D.
        #expect(CalendarKeyCommand.reserved.contains(.init("d", [.command, .control])))
    }
}
