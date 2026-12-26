import Foundation
import EaveDomain
import Testing

/// ADR 0010 planning rules with an injected clock and calendar and synthetic items only.
struct NudgePlannerTests {
    private let eastern = TimeZone(identifier: "America/New_York")!
    private let connection = "44444444-4444-4444-4444-444444444444"

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = eastern
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }

    private func local(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: .init(year: 2027, month: month, day: day, hour: hour, minute: minute))!
    }

    private func canvas(_ id: String, _ deadline: DueDeadline, focus: Bool = false) -> NudgeItem {
        NudgeItem(reference: .init(source: .canvas, connection: connection, itemID: "event-assignment-\(id)"),
                  title: "Synthetic \(id)", course: "SYN-101", deadline: deadline, focusLogged: focus)
    }

    private func task(_ id: String, _ deadline: DueDeadline) -> NudgeItem {
        NudgeItem(reference: .init(source: .googleTask, connection: nil, itemID: "list/\(id)"),
                  title: "Synthetic task \(id)", deadline: deadline, focusLogged: true)
    }

    private func inputs(now: Date, items: [NudgeItem], settings: NudgeSettings = .init()) -> NudgeInputs {
        var settings = settings
        settings.morningSummary = false
        return NudgeInputs(now: now, calendar: calendar, settings: settings, items: items)
    }

    /// ICU separates the time and AM/PM with a narrow no-break space.
    private func plain(_ text: String) -> String { text.replacingOccurrences(of: "\u{202F}", with: " ") }

    // MARK: Scheduling

    @Test func headsUpFiresAtTheLeadTimeWithPlainText() throws {
        let plan = NudgePlanner.plan(inputs(now: local(1, 20, 9), items: [canvas("1", .instant(local(1, 21, 17)))]))
        let nudge = try #require(plan.first)
        #expect(plan.count == 1)
        #expect(nudge.kind == .headsUp && nudge.category == .canvasItem)
        #expect(nudge.fireDate == local(1, 20, 17))
        #expect(nudge.title == "Due tomorrow")
        #expect(plain(nudge.body) == "Synthetic 1 · SYN-101 is due tomorrow at 5:00 PM. No focus logged yet.")
        #expect(nudge.references == [.init(source: .canvas, connection: connection, itemID: "event-assignment-1")])
    }

    @Test func focusLoggedItemsOmitTheFocusNote() throws {
        let plan = NudgePlanner.plan(inputs(now: local(1, 20, 9), items: [canvas("1", .instant(local(1, 21, 17)), focus: true)]))
        #expect(try #require(plan.first).body.hasSuffix("PM."))
    }

    @Test func identityIsDeterministicAndFollowsTheDeadline() {
        let now = local(1, 20, 9)
        let first = NudgePlanner.plan(inputs(now: now, items: [canvas("1", .instant(local(1, 21, 17)))]))
        let again = NudgePlanner.plan(inputs(now: now.addingTimeInterval(600), items: [canvas("1", .instant(local(1, 21, 17)))]))
        let moved = NudgePlanner.plan(inputs(now: now, items: [canvas("1", .instant(local(1, 21, 18)))]))
        #expect(first.map(\.identifier) == again.map(\.identifier))
        #expect(first[0].identifier != moved[0].identifier)
        #expect(first[0].identifier.hasPrefix("eave.nudge.headsUp."))
        // The identifier carries no item data.
        #expect(!first[0].identifier.contains("assignment"))
    }

    @Test func deliveredNudgesAreNeverRescheduled() {
        let now = local(1, 20, 9)
        let items = [canvas("1", .instant(local(1, 21, 17)))]
        let id = NudgePlanner.plan(inputs(now: now, items: items))[0].identifier
        var later = inputs(now: local(1, 20, 18), items: items)
        later.delivered = [id: local(1, 20, 17)]
        #expect(NudgePlanner.plan(later).isEmpty)
    }

    // MARK: Quiet hours (default: outside 8 AM–10 PM study hours)

    @Test func lateEveningDeadlineMovesBeforeQuietHours() throws {
        // 11:59 PM Thursday with a 24 h lead would land at 11:59 PM Wednesday; it moves to 9:30 PM Wednesday.
        let plan = NudgePlanner.plan(inputs(now: local(1, 20, 9), items: [canvas("1", .instant(local(1, 21, 23, 59)))]))
        let nudge = try #require(plan.first)
        #expect(nudge.fireDate == local(1, 20, 21, 30))
        #expect(nudge.title == "Due tomorrow")
        #expect(plain(nudge.body) == "Synthetic 1 · SYN-101 is due tomorrow at 11:59 PM. No focus logged yet.")
    }

    @Test func dateOnlyTaskMovesBeforeQuietHours() throws {
        // Due Friday: the deadline is midnight, so the ideal time is midnight Thursday night.
        let plan = NudgePlanner.plan(inputs(now: local(1, 20, 9), items: [task("a", .day(GoogleDay("2027-01-22")!))]))
        let nudge = try #require(plan.first)
        #expect(nudge.fireDate == local(1, 21, 21, 30))
        #expect(nudge.category == .task && nudge.title == "Due tomorrow")
        #expect(nudge.body == "Synthetic task a is due tomorrow.")
    }

    @Test func earlyMorningDeadlineMovesToThePrecedingActiveDay() throws {
        // 7 AM Friday: the ideal time, 7 AM Thursday, is in the quiet period that began 10 PM Wednesday.
        var settings = NudgeSettings()
        settings.finalReminder = true
        let plan = NudgePlanner.plan(inputs(now: local(1, 20, 9), items: [canvas("1", .instant(local(1, 22, 7)))], settings: settings))
        #expect(plan.count == 2)
        let headsUp = try #require(plan.first { $0.kind == .headsUp })
        #expect(headsUp.fireDate == local(1, 20, 21, 30))
        #expect(plain(headsUp.body).contains("due on Friday at 7:00 AM"))
        // The final reminder's 4 AM Friday moves to 9:30 PM Thursday.
        let final = try #require(plan.first { $0.kind == .finalReminder })
        #expect(final.fireDate == local(1, 21, 21, 30))
        #expect(plain(final.body).contains("due tomorrow at 7:00 AM"))
    }

    @Test func quietHoursWaitWhenTheEarlierTimeHasPassed() throws {
        // At 10:30 PM, 9:30 PM has passed, so the 11:59 PM heads-up waits for 8 AM and says "today".
        let plan = NudgePlanner.plan(inputs(now: local(1, 20, 22, 30), items: [canvas("1", .instant(local(1, 21, 23, 59)))]))
        let nudge = try #require(plan.first)
        #expect(nudge.fireDate == local(1, 21, 8))
        #expect(plain(nudge.body).contains("due today at 11:59 PM"))
        // An early-morning deadline that would only clear quiet hours after it passes is dropped.
        #expect(NudgePlanner.plan(inputs(now: local(1, 20, 22, 30), items: [canvas("2", .instant(local(1, 21, 7, 30)))])).isEmpty)
    }

    @Test func customQuietHoursApply() throws {
        var settings = NudgeSettings()
        settings.customQuietHours = QuietHours(startMinute: 16 * 60, endMinute: 18 * 60)
        let plan = NudgePlanner.plan(inputs(now: local(1, 20, 9), items: [canvas("1", .instant(local(1, 21, 17)))], settings: settings))
        #expect(try #require(plan.first).fireDate == local(1, 20, 15, 30))
        let late = NudgePlanner.plan(inputs(now: local(1, 20, 16, 15), items: [canvas("1", .instant(local(1, 21, 17)))],
                                            settings: settings))
        #expect(try #require(late.first).fireDate == local(1, 20, 18))
    }

    @Test func lateHeadsUpFiresNowOnlyWhenAnHourRemains() throws {
        let deadline = local(1, 21, 17)
        let soon = NudgePlanner.plan(inputs(now: local(1, 21, 15), items: [canvas("1", .instant(deadline))]))
        #expect(try #require(soon.first).fireDate == local(1, 21, 15))
        #expect(plain(soon[0].body).contains("due today at 5:00 PM"))
        #expect(NudgePlanner.plan(inputs(now: local(1, 21, 16, 30), items: [canvas("1", .instant(deadline))])).isEmpty)
    }

    @Test func runningFocusDefersAndDropsPastDeadlines() throws {
        let items = [canvas("1", .instant(local(1, 21, 17)))]
        var deferred = inputs(now: local(1, 20, 16, 40), items: items)
        deferred.focusRunningUntil = local(1, 20, 17, 5)
        #expect(try #require(NudgePlanner.plan(deferred).first).fireDate == local(1, 20, 17, 5))

        var dropped = inputs(now: local(1, 21, 15), items: items)
        dropped.focusRunningUntil = local(1, 21, 17, 30)
        #expect(NudgePlanner.plan(dropped).isEmpty)
    }

    @Test func headsUpsWithinFifteenMinutesCoalesce() throws {
        let items = [canvas("1", .instant(local(1, 21, 17))), canvas("2", .instant(local(1, 21, 17, 10))),
                     canvas("3", .instant(local(1, 21, 17, 14))), canvas("4", .instant(local(1, 21, 19)))]
        let plan = NudgePlanner.plan(inputs(now: local(1, 20, 9), items: items))
        #expect(plan.count == 2)
        let group = try #require(plan.first)
        #expect(group.category == .summary && group.references.count == 3)
        #expect(group.title == "3 assignments due tomorrow")
        #expect(group.body == "Synthetic 1, Synthetic 2 and Synthetic 3.")
        #expect(group.identifier.hasPrefix("eave.nudge.headsUp."))
        let reordered = NudgePlanner.plan(inputs(now: local(1, 20, 9), items: items.reversed()))
        #expect(reordered.map(\.identifier) == plan.map(\.identifier))
    }

    @Test func coveredMembersAreNotResentAfterACoalescedDelivery() throws {
        let items = [canvas("1", .instant(local(1, 21, 17))), canvas("2", .instant(local(1, 21, 17, 10)))]
        let group = try #require(NudgePlanner.plan(inputs(now: local(1, 20, 9), items: items)).first)
        #expect(group.members.count == 2)
        // After delivery the members are covered: neither the group nor the members come back as late nudges.
        var later = inputs(now: local(1, 20, 18), items: items)
        later.delivered = [group.identifier: group.fireDate]
        later.covered = Set(group.members)
        #expect(NudgePlanner.plan(later).isEmpty)
        // A new item due nearby still gets its own heads-up.
        later.items.append(canvas("3", .instant(local(1, 21, 17, 5))))
        let next = NudgePlanner.plan(later)
        #expect(next.count == 1 && next[0].references.map(\.itemID) == ["event-assignment-3"] && next[0].members.isEmpty)
    }

    @Test func mixedSourcesUseDeadlinesInTheTitle() throws {
        let items = [canvas("1", .instant(local(1, 21, 17))), task("b", .instant(local(1, 21, 17, 5)))]
        let plan = NudgePlanner.plan(inputs(now: local(1, 20, 9), items: items))
        #expect(try #require(plan.first).title == "2 deadlines due tomorrow")
    }

    @Test func dailyCapCountsDeliveredNudges() {
        let items = (0..<6).map { canvas(String($0), .instant(local(1, 21, 10 + $0 * 2))) }
        let plan = NudgePlanner.plan(inputs(now: local(1, 20, 9), items: items))
        let firstDay = plan.filter { calendar.isDate($0.fireDate, inSameDayAs: local(1, 20, 12)) }
        #expect(firstDay.count == 4 && plan.count == 4)

        var capped = inputs(now: local(1, 20, 9), items: items)
        capped.delivered = ["eave.nudge.headsUp.0000": local(1, 20, 8), "eave.nudge.headsUp.0001": local(1, 20, 8, 30)]
        #expect(NudgePlanner.plan(capped).count == 2)
    }

    @Test func budgetAndHorizonLimitTheSet() {
        let items = (0..<5).map { canvas(String($0), .instant(local(1, 21 + $0, 12))) }
        var limited = inputs(now: local(1, 20, 9), items: items)
        limited.budget = 2
        #expect(NudgePlanner.plan(limited).count == 2)
        #expect(NudgePlanner.plan(inputs(now: local(1, 20, 9), items: [canvas("far", .instant(local(1, 29, 12)))])).isEmpty)
        #expect(NudgePlanner.budget(pendingNonNudge: 0) == 40)
        #expect(NudgePlanner.budget(pendingNonNudge: 30) == 30)
        #expect(NudgePlanner.budget(pendingNonNudge: 70) == 0)
    }

    @Test func pauseMovesTodaysNudgesToTomorrowMorning() throws {
        var settings = NudgeSettings()
        settings.pausedDay = "2027-01-20"
        let plan = NudgePlanner.plan(inputs(now: local(1, 20, 9), items: [canvas("1", .instant(local(1, 21, 17)))], settings: settings))
        #expect(try #require(plan.first).fireDate == local(1, 21, 8))
        #expect(plain(plan[0].body).contains("due today at 5:00 PM"))
    }

    @Test func finalReminderIsOptInAndTimedOnly() {
        let items = [canvas("1", .instant(local(1, 21, 17))), task("b", .day(GoogleDay("2027-01-21")!))]
        let off = NudgePlanner.plan(inputs(now: local(1, 21, 9), items: items))
        #expect(!off.contains { $0.kind == .finalReminder })
        var settings = NudgeSettings()
        settings.finalReminder = true
        settings.headsUp = false
        let on = NudgePlanner.plan(inputs(now: local(1, 21, 9), items: items, settings: settings))
        #expect(on.map(\.kind) == [.finalReminder])
        #expect(on[0].fireDate == local(1, 21, 14) && on[0].title == "Due in 3 hours")
    }

    // MARK: Morning summary

    @Test func morningSummaryReportsOnlyWhenSomethingIsComing() throws {
        let day = GoogleDay("2027-01-20")!
        var with = NudgeInputs(now: local(1, 20, 7), calendar: calendar, items: [canvas("1", .instant(local(1, 21, 17)))],
                               morning: [.init(day: day, firstEventBeforeNoon: local(1, 20, 10), freeStudyMinutes: 270)])
        with.settings.headsUp = false
        let summary = try #require(NudgePlanner.plan(with).first)
        #expect(summary.kind == .morningSummary && summary.fireDate == local(1, 20, 8, 30))
        #expect(summary.title == "Good morning")
        #expect(plain(summary.body) == "1 due in the next 2 days · first event 10:00 AM · 4.5 h free for study.")
        #expect(summary.references.isEmpty)

        var empty = with
        empty.items = []
        empty.morning = [.init(day: day, firstEventBeforeNoon: nil, freeStudyMinutes: 600)]
        #expect(NudgePlanner.plan(empty).isEmpty)
    }

    @Test func morningSummaryMovesToTomorrowAfterItsHour() throws {
        var inputs = NudgeInputs(now: local(1, 20, 10), calendar: calendar, items: [canvas("1", .instant(local(1, 21, 17)))])
        inputs.settings.headsUp = false
        let summary = try #require(NudgePlanner.plan(inputs).first)
        #expect(summary.fireDate == local(1, 21, 8, 30))
        #expect(summary.identifier == NudgePlanner.identifier(.morningSummary, ["2027-01-21"]))
    }

    @Test func morningSummaryInQuietHoursIsDropped() {
        var inputs = NudgeInputs(now: local(1, 20, 5), calendar: calendar, items: [canvas("1", .instant(local(1, 21, 6)))])
        inputs.settings.headsUp = false
        inputs.settings.morningMinute = 7 * 60
        #expect(NudgePlanner.plan(inputs).isEmpty)
    }

    // MARK: Privacy

    @Test func hiddenTitlesUseGenericText() throws {
        var settings = NudgeSettings()
        settings.showsTitles = false
        let single = NudgePlanner.plan(inputs(now: local(1, 20, 9), items: [canvas("1", .instant(local(1, 21, 17)))], settings: settings))
        #expect(plain(try #require(single.first).body) == "A Canvas assignment is due tomorrow at 5:00 PM. No focus logged yet.")
        let group = NudgePlanner.plan(inputs(now: local(1, 20, 9), items: [canvas("1", .instant(local(1, 21, 17))),
                                                                           task("b", .instant(local(1, 21, 17)))], settings: settings))
        #expect(group.count == 1 && group[0].body == "Open Eave to see them.")
        for nudge in single + group {
            #expect(!nudge.body.contains("Synthetic") && !nudge.title.contains("Synthetic") && !nudge.body.contains("SYN"))
        }
    }

    @Test func sanitizingStripsLinksEmailsAndTokens() {
        let dirty = "Essay https://canvas.example.edu/courses/1 for synthetic@example.com webcal://x.example/feed user_ABCDEFGH12345678"
        let clean = NudgeText.sanitize(dirty)
        #expect(clean == "Essay for")
        for fragment in ["http", "@", "webcal", "user_", "example"] { #expect(!clean.contains(fragment)) }
        #expect(NudgeText.sanitize("   ") == "Untitled")
        #expect(NudgeText.sanitize(String(repeating: "x", count: 200)).count == 80)
    }

    @Test func titlesInContentAreSanitized() throws {
        let item = NudgeItem(reference: .init(source: .googleTask, connection: nil, itemID: "list/z"),
                             title: "Read https://example.com/private now", deadline: .instant(local(1, 21, 17)), focusLogged: true)
        let nudge = try #require(NudgePlanner.plan(inputs(now: local(1, 20, 9), items: [item])).first)
        #expect(plain(nudge.body) == "Read now is due tomorrow at 5:00 PM.")
    }

    // MARK: Settings

    @Test func settingsDecodeWithDefaultsAndValidate() throws {
        let decoded = try JSONDecoder().decode(NudgeSettings.self, from: Data("{}".utf8))
        #expect(decoded == NudgeSettings())
        #expect(decoded.headsUp && decoded.leadMinutes == 1440 && !decoded.finalReminder && decoded.morningSummary)
        #expect(decoded.morningMinute == 510 && decoded.studyGapNotch && !decoded.studyGapNotification)
        #expect(decoded.dailyCap == 4 && decoded.showsTitles && decoded.customQuietHours == nil)

        var snapshot = ProductivitySnapshot()
        #expect(snapshot.effectiveNudges == NudgeSettings())
        snapshot.nudges = NudgeSettings()
        snapshot.nudges?.dailyCap = 0
        #expect(throws: ProductivitySnapshot.ValidationError.invalidNudgeSettings) { try snapshot.validate() }
        #expect(QuietHours(startMinute: 22 * 60, endMinute: 7) == nil)
        #expect(QuietHours(outside: .standard) == QuietHours(startMinute: 22 * 60, endMinute: 8 * 60))
    }

    // MARK: Notch suggestion

    @Test func studyGapSuggestionNeedsStudyHoursAWindowAndAnUpcomingDeadline() {
        let soon = UpNext.Candidate(id: "a", source: .canvas, title: "Synthetic a", deadline: .instant(local(1, 21, 17)), group: .tomorrow)
        let far = UpNext.Candidate(id: "b", source: .googleTask, title: "Synthetic b", deadline: .instant(local(1, 26, 17)), group: .thisWeek)
        let window = DateInterval(start: local(1, 20, 14), end: local(1, 20, 16))
        func suggest(_ now: Date, _ windows: [DateInterval], _ ranked: [UpNext.Candidate]) -> UpNext.Candidate? {
            StudyGapSuggestion.suggest(now: now, calendar: calendar, studyHours: .standard, windows: windows, ranked: ranked)
        }
        #expect(suggest(local(1, 20, 14, 30), [window], [soon, far]) == soon)
        #expect(suggest(local(1, 20, 14, 30), [window], [far]) == nil)
        #expect(suggest(local(1, 20, 13), [window], [soon]) == nil)
        #expect(suggest(local(1, 20, 15, 45), [DateInterval(start: local(1, 20, 15, 30), end: local(1, 20, 15, 50))], [soon]) == nil)
        let night = DateInterval(start: local(1, 20, 22, 30), end: local(1, 20, 23, 30))
        #expect(suggest(local(1, 20, 22, 45), [night], [soon]) == nil)
    }

    @Test func notchSuggestionHasItsOwnIdleHeight() {
        #expect(NotchPanelSizing.focus(hasSession: false, editing: false, nowPlaying: false) == 144)
        #expect(NotchPanelSizing.focus(hasSession: false, suggestion: true, editing: false, nowPlaying: false) == 182)
        #expect(NotchPanelSizing.focus(hasSession: false, suggestion: true, editing: false, nowPlaying: true) == 225)
        // A running session ignores the idle suggestion.
        #expect(NotchPanelSizing.focus(hasSession: true, suggestion: true, editing: false, nowPlaying: false) == 164)
    }

    @Test func studyGapNotificationIsOptIn() throws {
        var settings = NudgeSettings()
        settings.headsUp = false
        var given = inputs(now: local(1, 20, 9), items: [canvas("1", .instant(local(1, 21, 17)))], settings: settings)
        given.studyWindows = [DateInterval(start: local(1, 20, 14), end: local(1, 20, 16))]
        #expect(NudgePlanner.plan(given).isEmpty)
        given.settings.studyGapNotification = true
        let nudge = try #require(NudgePlanner.plan(given).first)
        #expect(nudge.kind == .studyGap && nudge.fireDate == local(1, 20, 14) && nudge.title == "Study window open")
        #expect(plain(nudge.body) == "Up next: Synthetic 1 · SYN-101 · due tomorrow at 5:00 PM.")
    }
}
