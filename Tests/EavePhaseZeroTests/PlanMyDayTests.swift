import Foundation
import EaveDomain
import EavePersistence
import Testing

// Plan My Day (ADR 0014). Synthetic data only.
struct PlanMyDayTests {
    private static let connection = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
    private static let canvasConnection = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!

    private func calendar(_ zone: String = "America/New_York") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    private func local(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, zone: String = "America/New_York") -> Date {
        calendar(zone).date(from: .init(year: 2027, month: month, day: day, hour: hour, minute: minute))!
    }

    private func plain(_ text: String?) -> String? { text?.replacingOccurrences(of: "\u{202F}", with: " ") }

    private func interval(_ start: Date, minutes: Int) -> DateInterval { .init(start: start, duration: TimeInterval(minutes * 60)) }

    private func canvasRef(_ uid: String, courseID: String? = nil) -> DailyPlan.TaskReference {
        .init(connection: Self.canvasConnection, canvasUID: uid, courseID: courseID)
    }

    private func taskRef(_ id: String) -> DailyPlan.TaskReference {
        .init(connection: Self.connection, link: .init(listID: "synthetic-list", taskID: id))
    }

    private func item(_ id: String, _ deadline: DueDeadline, estimate: Int = 60, focused: TimeInterval = 0,
                      reference: DailyPlan.TaskReference? = nil) -> StudyPlanner.Item {
        .init(id: id, reference: reference ?? canvasRef(id), title: "Synthetic \(id)", deadline: deadline,
              estimateMinutes: estimate, focusedSeconds: focused)
    }

    private func inputs(now: Date, calendar: Calendar? = nil, hours: StudyHours = .standard, complete: Bool = true,
                        busy: [DateInterval] = [], existing: [DailyPlan.Block] = [],
                        items: [StudyPlanner.Item]) -> StudyPlanner.Inputs {
        .init(now: now, calendar: calendar ?? self.calendar(), studyHours: hours, availabilityComplete: complete,
              busy: busy, existing: existing, items: items)
    }

    private func entry(canvas uid: String? = nil, task: FocusTaskLink? = nil, taskConnection: UUID? = connection,
                       course: String? = "24680", courseID: String? = nil, minutes: Int,
                       kind: FocusInterval = .focus) -> FocusHistoryEntry {
        let end = Date(timeIntervalSinceReferenceDate: 800_000_000)
        return FocusHistoryEntry(intervalID: UUID(), mode: .focus, kind: kind, reason: .elapsed, round: 1,
                                 startedAt: end.addingTimeInterval(TimeInterval(-minutes * 60)), endedAt: end,
                                 plannedSeconds: TimeInterval(minutes * 60), activeSeconds: TimeInterval(minutes * 60),
                                 recovered: false,
                                 task: task.map { FocusHistoryTask(connection: taskConnection, link: $0) },
                                 canvas: uid.map { CanvasFocusLink(connection: Self.canvasConnection, uid: $0, courseCode: course,
                                                                   courseID: courseID) },
                                 title: "Synthetic")
    }

    // MARK: Plan references

    @Test func savedGoogleReferenceDecodesFromTheOldEncoding() throws {
        // The 2.4 encoding of a plan, byte for byte as `JSONEncoder` wrote it before Canvas references existed.
        let json = """
        {"priorities":[{"connection":"22222222-2222-2222-2222-222222222222","link":{"listID":"synthetic-list","taskID":"a"}}],
         "blocks":[{"id":"44444444-4444-4444-4444-444444444444",
                    "task":{"connection":"22222222-2222-2222-2222-222222222222","link":{"listID":"synthetic-list","taskID":"a"}},
                    "interval":{"start":820000000,"duration":3600}}]}
        """
        let plan = try JSONDecoder().decode(DailyPlan.self, from: Data(json.utf8))
        #expect(plan.priorities == [taskRef("a")])
        #expect(plan.blocks.first?.task == taskRef("a"))
        #expect(plan.blocks.first?.task.link == FocusTaskLink(listID: "synthetic-list", taskID: "a"))
        #expect(plan.blocks.first?.task.canvasUID == nil)

        // A Google reference still encodes as `connection` and `link`, so older builds keep reading it.
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(taskRef("a"))) as? [String: Any]
        #expect(Set(encoded?.keys.map { $0 } ?? []) == ["connection", "link"])
    }

    @Test func canvasReferenceRoundTripsAndIgnoresCourseIDForIdentity() throws {
        let reference = canvasRef("event-assignment-1", courseID: "900")
        let data = try JSONEncoder().encode(reference)
        let encoded = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(Set(encoded?.keys.map { $0 } ?? []) == ["connection", "canvas"])
        let decoded = try JSONDecoder().decode(DailyPlan.TaskReference.self, from: data)
        #expect(decoded == reference)
        #expect(decoded.canvasUID == "event-assignment-1")
        #expect(decoded.courseID == "900")
        #expect(decoded.link == nil)
        // A backfilled course ID doesn't orphan a block.
        #expect(canvasRef("event-assignment-1") == reference)
        #expect(Set([canvasRef("event-assignment-1"), reference]).count == 1)
        #expect(canvasRef("event-assignment-1") != canvasRef("event-assignment-2"))
        #expect(DailyPlan.TaskReference(connection: UUID(), canvasUID: "event-assignment-1") != reference)
        // Malformed references don't decode.
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(DailyPlan.TaskReference.self,
                                     from: Data(#"{"connection":"22222222-2222-2222-2222-222222222222"}"#.utf8))
        }
    }

    @Test func canvasBlocksPersistInTheSnapshotWithoutASchemaChange() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("local.sqlite")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = LocalProductivityStore(url: url)
        let previous = try store.load()
        let now = local(1, 20, 9)
        var plan = DailyPlan()
        let hours = try #require(DailyAvailability.studyHours(at: now, calendar: calendar()))
        let canvas = DailyPlan.Block(task: canvasRef("event-assignment-7", courseID: "12"), interval: interval(local(1, 20, 10), minutes: 60))
        let google = DailyPlan.Block(task: taskRef("b"), interval: interval(local(1, 20, 12), minutes: 30))
        let first = plan.schedule(canvas, within: hours, busy: [])
        let second = plan.schedule(google, within: hours, busy: [])
        #expect(first && second)
        // An empty Canvas UID is invalid, so it can never be saved.
        var invalid = plan
        let third = invalid.schedule(.init(task: canvasRef(""), interval: interval(local(1, 20, 14), minutes: 30)), within: hours, busy: [])
        #expect(third)
        var bad = previous
        bad.dailyPlans = ["2027-01-20": invalid]
        #expect(throws: ProductivitySnapshot.ValidationError.invalidDailyPlan) { try bad.validate() }

        var snapshot = previous
        snapshot.dailyPlans = ["2027-01-20": plan]
        try store.save(snapshot, replacing: previous)
        let reopened = try LocalProductivityStore(url: url).load()
        #expect(reopened.dailyPlans?["2027-01-20"]?.blocks == [canvas, google])
        #expect(LocalProductivityStore.schemaVersion == 5)
    }

    // MARK: Estimates

    @Test func estimatesAverageFocusPerItemInACourse() {
        let estimate = StudyEstimate([
            entry(canvas: "a", minutes: 50), entry(canvas: "a", minutes: 40),   // item a: 90
            entry(canvas: "b", minutes: 30),                                     // item b: 30
            entry(canvas: "c", course: "13579", minutes: 300),                   // clamped to 4 h
            entry(canvas: "d", course: "24680", minutes: 25, kind: .shortBreak), // breaks never count
            entry(task: .init(listID: "synthetic-list", taskID: "t"), minutes: 20),
            entry(task: .init(listID: "synthetic-list", taskID: "t"), taskConnection: nil, minutes: 5),
        ])
        #expect(estimate.estimate(courseCode: "24680", courseID: nil) == (60, .course(items: 2)))
        #expect(estimate.estimate(courseCode: "13579", courseID: nil).minutes == StudyEstimate.maximumMinutes)
        #expect(estimate.estimate(courseCode: "99999", courseID: nil) == (60, .standard))
        #expect(estimate.estimate(courseCode: nil, courseID: nil) == (60, .standard))
        #expect(estimate.focusedSeconds(canvas: Self.canvasConnection, uid: "a") == 90 * 60)
        #expect(estimate.focusedSeconds(canvas: Self.canvasConnection, uid: "d") == 0)
        #expect(estimate.focusedSeconds(taskRef("t")) == 25 * 60)
        #expect(estimate.focusedSeconds(canvasRef("b")) == 30 * 60)
        // Courses key on the course ID first, like Focus insights.
        let byID = StudyEstimate([entry(canvas: "x", courseID: "500", minutes: 12)])
        #expect(byID.estimate(courseCode: "24680", courseID: "500") == (StudyEstimate.minimumMinutes, .course(items: 1)))
        #expect(byID.estimate(courseCode: "24680", courseID: nil) == (60, .standard))
        #expect(StudyEstimate().estimate(courseCode: "24680", courseID: nil) == (60, .standard))
    }

    // MARK: Proposals

    @Test func proposesEarliestUrgentWorkInFreeWindows() {
        let now = local(1, 20, 9, 7)
        let lecture = DateInterval(start: local(1, 20, 11), end: local(1, 20, 12, 20))
        let urgent = item("urgent", .instant(local(1, 20, 23, 59)), estimate: 120)
        let later = item("later", .day(GoogleDay("2027-01-22")!), estimate: 45)
        let proposals = StudyPlanner.propose(inputs(now: now, busy: [lecture], items: [urgent, later]))

        // Sessions start on a 5-minute mark. Urgent first: 9:10–10:40 (90 max), break, 10:50 has only 10 min before
        // the lecture, so the rest after it.
        #expect(proposals.map(\.itemID) == ["urgent", "urgent", "later"])
        #expect(proposals[0].interval == interval(local(1, 20, 9, 10), minutes: 90))
        #expect(proposals[1].interval == interval(local(1, 20, 12, 20), minutes: 30))
        #expect(proposals[2].interval == interval(local(1, 20, 13, 0), minutes: 45))
        #expect(plain(proposals[0].reason) == "Due today 11:59 PM · No focus yet · About 2 h of work")
        #expect(proposals[2].reason == "Due Friday · No focus yet · About 45 min of work")
        // Nothing overlaps an event or another proposal, and every block is between 25 and 90 minutes.
        for (index, proposal) in proposals.enumerated() {
            #expect(!DailyAvailability.overlaps(proposal.interval, lecture))
            #expect((25...90).contains(proposal.minutes))
            for other in proposals[(index + 1)...] { #expect(!DailyAvailability.overlaps(proposal.interval, other.interval)) }
        }
    }

    @Test func plansOverdueWorkAndAvoidsSplittingShortWork() {
        let now = local(1, 20, 10)
        let lecture = DateInterval(start: local(1, 20, 10, 30), end: local(1, 20, 12))
        // Overdue work has no cutoff and is planned first.
        let overdue = item("overdue", .instant(local(1, 20, 9)), estimate: 60)
        // 35 minutes fits whole after the lecture, so it isn't split into the 30-minute gap before it.
        let short = item("short", .day(GoogleDay("2027-01-21")!), estimate: 35)
        let proposals = StudyPlanner.propose(inputs(now: now, busy: [lecture], items: [overdue, short]))
        #expect(proposals.map(\.itemID) == ["overdue", "short"])
        #expect(proposals[0].interval == interval(local(1, 20, 12), minutes: 60))
        #expect(proposals[1].interval == interval(local(1, 20, 13, 10), minutes: 35))
        #expect(proposals.reduce(0) { $0 + $1.minutes } == 95)
    }

    @Test func respectsExistingBlocksLoggedFocusAndDeadlines() {
        let now = local(1, 20, 14)
        let existing = DailyPlan.Block(task: canvasRef("planned"), interval: interval(local(1, 20, 14), minutes: 60))
        // Already planned for the whole estimate: no more blocks.
        let planned = item("planned", .day(GoogleDay("2027-01-21")!), estimate: 60)
        // Started work: 50 of 60 minutes logged still gets one minimum block.
        let started = item("started", .day(GoogleDay("2027-01-21")!), estimate: 60, focused: 50 * 60)
        // Due at 4:00 PM: the block must end by then even though the window runs later.
        let soon = item("soon", .instant(local(1, 20, 16)), estimate: 120)
        let proposals = StudyPlanner.propose(inputs(now: now, existing: [existing], items: [soon, planned, started]))
        #expect(proposals.map(\.itemID) == ["soon", "started"])
        #expect(proposals[0].interval == interval(local(1, 20, 15), minutes: 60))
        #expect(proposals[0].interval.end <= local(1, 20, 16))
        #expect(proposals[1].interval == interval(local(1, 20, 16, 10), minutes: 25))
        #expect(!proposals[1].reason.contains("No focus yet"))
        #expect(proposals.allSatisfy { !DailyAvailability.overlaps($0.interval, existing.interval) })
    }

    @Test func respectsStudyHoursAndCapsBlocks() throws {
        let hours = try #require(StudyHours(startMinute: 9 * 60, endMinute: 12 * 60))
        // Before study hours: the first block starts when they do and nothing passes noon.
        let proposals = StudyPlanner.propose(inputs(now: local(1, 20, 7), hours: hours,
                                                    items: [item("big", .day(GoogleDay("2027-01-25")!), estimate: 240)]))
        #expect(proposals.map(\.interval) == [
            interval(local(1, 20, 9), minutes: 90), interval(local(1, 20, 10, 40), minutes: 80),
        ])
        #expect(proposals.allSatisfy { $0.interval.end <= local(1, 20, 12) })
        // After study hours: nothing.
        #expect(StudyPlanner.propose(inputs(now: local(1, 20, 12, 30), hours: hours, items: [item("big", .day(GoogleDay("2027-01-25")!))])).isEmpty)
        // A gap under 25 minutes is skipped.
        let short = StudyPlanner.propose(inputs(now: local(1, 20, 9), hours: hours,
                                                busy: [.init(start: local(1, 20, 9, 20), end: local(1, 20, 12))],
                                                items: [item("a", .day(GoogleDay("2027-01-25")!))]))
        #expect(short.isEmpty)
        // At most eight proposals.
        let many = (0..<12).map { item("i\($0)", .day(GoogleDay("2027-01-25")!), estimate: 25) }
        #expect(StudyPlanner.propose(inputs(now: local(1, 20, 8), items: many)).count == StudyPlanner.maximumProposals)
    }

    @Test func proposesNothingWithoutCompleteCoverageOrWork() {
        let now = local(1, 20, 9)
        let work = [item("a", .day(GoogleDay("2027-01-21")!))]
        #expect(StudyPlanner.propose(inputs(now: now, complete: false, items: work)).isEmpty)
        #expect(StudyPlanner.freeWindows(inputs(now: now, complete: false, items: work)).isEmpty)
        #expect(StudyPlanner.propose(inputs(now: now, items: [])).isEmpty)
        // A fully busy day.
        let day = DateInterval(start: local(1, 20, 0), end: local(1, 21, 0))
        #expect(StudyPlanner.propose(inputs(now: now, busy: [day], items: work)).isEmpty)
    }

    @Test func handlesDaylightSavingAndTimeZones() throws {
        // March 14, 2027 springs forward at 2:00 AM in New York: 0:00–6:00 local is five real hours.
        let hours = try #require(StudyHours(startMinute: 0, endMinute: 6 * 60))
        let eastern = calendar()
        let midnight = eastern.date(from: .init(year: 2027, month: 3, day: 14, hour: 0))!
        let end = eastern.date(from: .init(year: 2027, month: 3, day: 14, hour: 6))!
        #expect(end.timeIntervalSince(midnight) == 5 * 3600)
        let proposals = StudyPlanner.propose(inputs(now: midnight, calendar: eastern, hours: hours,
                                                    items: [item("dst", .day(GoogleDay("2027-03-14")!), estimate: 600)]))
        #expect(!proposals.isEmpty)
        #expect(proposals.allSatisfy { $0.interval.end <= end && $0.interval.start >= midnight })
        #expect(proposals.reduce(0) { $0 + $1.minutes } <= 300)
        // The second block crosses 2:00 AM and is still 90 real minutes.
        #expect(proposals.map(\.minutes) == [90, 90, 90])

        // A date-only deadline ends at local midnight in the calendar's zone, so the same instant plans differently.
        let kolkata = calendar("Asia/Kolkata")
        let now = local(1, 20, 12, zone: "Asia/Kolkata")
        let due = item("zone", .day(GoogleDay("2027-01-20")!), estimate: 60)
        let there = StudyPlanner.propose(inputs(now: now, calendar: kolkata, items: [due]))
        #expect(there.first?.interval.start == now)
        #expect(there.allSatisfy { $0.interval.end <= local(1, 21, 0, zone: "Asia/Kolkata") })
        // In New York the same instant is 1:30 AM, before study hours, so the block starts at 8:00 AM.
        #expect(StudyPlanner.propose(inputs(now: now, calendar: eastern, items: [due])).first?.interval.start == local(1, 20, 8))
    }

    // MARK: Workload outlook

    @Test func workloadOutlookFindsTheFirstShortfall() {
        let now = local(1, 20, 9)          // Wednesday
        let eastern = calendar()
        let free: [GoogleDay: Int] = [
            GoogleDay("2027-01-20")!: 120, GoogleDay("2027-01-21")!: 180, GoogleDay("2027-01-22")!: 60,
        ]
        let work: [(deadline: DueDeadline, minutes: Int)] = [
            (.day(GoogleDay("2027-01-20")!), 60),
            (.instant(local(1, 22, 23, 59)), 240),
            (.day(GoogleDay("2027-01-22")!), 240),
            (.instant(local(1, 20, 8)), 300),   // overdue: excluded
        ]
        let outlook = WorkloadOutlook(work: work, free: free, now: now, calendar: eastern)
        #expect(outlook.days.count == 7)
        #expect(outlook.days.map(\.workMinutes) == [60, 0, 480, 0, 0, 0, 0])
        #expect(outlook.days.map(\.freeMinutes) == [120, 180, 60, nil, nil, nil, nil])
        #expect(outlook.shortfall == .init(day: GoogleDay("2027-01-22")!, offset: 2, workMinutes: 540, freeMinutes: 360))
        #expect(WorkloadOutlook.line(outlook.shortfall!, calendar: eastern) == "About 9 h of work due by Fri, 6 h free — start today.")
    }

    @Test func workloadOutlookStaysQuietWhenItCantKnow() {
        let now = local(1, 20, 9)
        let eastern = calendar()
        let work: [(deadline: DueDeadline, minutes: Int)] = [(.day(GoogleDay("2027-01-22")!), 600)]
        // Friday's free time is unknown, so no shortfall can be claimed.
        let unknown = WorkloadOutlook(work: work, free: [GoogleDay("2027-01-20")!: 60, GoogleDay("2027-01-22")!: 0],
                                      now: now, calendar: eastern)
        #expect(unknown.shortfall == nil)
        #expect(unknown.days[1].freeMinutes == nil)
        // Within tolerance: no line.
        let close = WorkloadOutlook(work: [(.day(GoogleDay("2027-01-20")!), 70)], free: [GoogleDay("2027-01-20")!: 60],
                                    now: now, calendar: eastern)
        #expect(close.shortfall == nil)
        let today = WorkloadOutlook(work: [(.day(GoogleDay("2027-01-20")!), 180)], free: [GoogleDay("2027-01-20")!: 90],
                                    now: now, calendar: eastern)
        #expect(WorkloadOutlook.line(today.shortfall!, calendar: eastern) == "About 3 h of work due today, 1.5 h free — start now.")
        #expect(WorkloadOutlook(work: [], free: [:], now: now, calendar: eastern).isEmpty)
        #expect(WorkloadOutlook.hoursText(45) == "45 min")
        #expect(WorkloadOutlook.hoursText(100) == "1.5 h")
        #expect(WorkloadOutlook.hoursText(530) == "9 h")
    }

    @Test func freeMinutesFollowStudyHoursAndBusyTime() throws {
        let eastern = calendar()
        let now = local(1, 20, 20)
        let busy = [DateInterval(start: local(1, 21, 9), end: local(1, 21, 11))]
        #expect(WorkloadOutlook.freeMinutes(on: now, now: now, calendar: eastern, hours: .standard, busy: []) == 120)
        #expect(WorkloadOutlook.freeMinutes(on: local(1, 21, 12), now: now, calendar: eastern, hours: .standard, busy: busy) == 12 * 60)
        #expect(WorkloadOutlook.freeMinutes(on: local(1, 19, 12), now: now, calendar: eastern, hours: .standard, busy: []) == 0)
        // Fall back on November 7, 2027: 0:00–6:00 local is seven real hours.
        let hours = try #require(StudyHours(startMinute: 0, endMinute: 6 * 60))
        let fallBack = eastern.date(from: .init(year: 2027, month: 11, day: 7, hour: 12))!
        #expect(WorkloadOutlook.freeMinutes(on: fallBack, now: local(1, 20, 9), calendar: eastern, hours: hours, busy: []) == 7 * 60)
    }

    // MARK: Smart focus length

    @Test func focusLengthFitsBeforeTheNextEvent() {
        let now = local(1, 20, 14, 13)
        let eastern = calendar()
        let lecture = (title: "Lecture", start: local(1, 20, 15))
        let fit = FocusLength.suggest(now: now, settingMinutes: 50, next: lecture)
        #expect(fit.minutes == 45)
        #expect(plain(fit.note(calendar: eastern)) == "45 min fits before 3:00 PM Lecture")
        // The Settings length when the event is far enough away, absent, past or too close.
        #expect(FocusLength.suggest(now: now, settingMinutes: 25, next: lecture) == .init(minutes: 25, before: nil))
        #expect(FocusLength.suggest(now: now, settingMinutes: 50, next: nil).minutes == 50)
        #expect(FocusLength.suggest(now: now, settingMinutes: 50, next: (title: "Past", start: local(1, 20, 14))).minutes == 50)
        let tooClose = FocusLength.suggest(now: local(1, 20, 14, 50), settingMinutes: 50, next: lecture)
        #expect(tooClose.minutes == 50)
        #expect(tooClose.note(calendar: eastern) == nil)
        // Exactly 15 minutes fits.
        #expect(FocusLength.suggest(now: local(1, 20, 14, 45), settingMinutes: 50, next: lecture).minutes == 15)
        #expect(plain(FocusLength.suggest(now: now, settingMinutes: 50, next: (title: " ", start: local(1, 20, 15))).note(calendar: eastern))
            == "45 min fits before 3:00 PM")
    }

    // MARK: "No focus yet" ranking

    private func candidate(_ id: String, _ deadline: DueDeadline, group: DueWork.Group = .tomorrow, logged: Bool?,
                           source: UpNext.Candidate.Source = .canvas) -> UpNext.Candidate {
        .init(id: id, source: source, title: "Synthetic \(id)", deadline: deadline, group: group, focusLogged: logged)
    }

    @Test func unstartedWorkDueSoonRanksAboveStartedWorkTheSameDay() {
        let now = local(1, 20, 10)
        let zone = calendar().timeZone
        let started = candidate("a-started", .instant(local(1, 21, 17)), logged: true)
        let fresh = candidate("b-fresh", .instant(local(1, 21, 23, 59)), logged: false)
        let earlier = candidate("c-earlier", .day(GoogleDay("2027-01-20")!), group: .today, logged: true)
        let overdue = candidate("d-overdue", .instant(local(1, 19, 23)), group: .overdue, logged: true)
        let far = candidate("e-far", .day(GoogleDay("2027-01-25")!), group: .thisWeek, logged: false)
        let farStarted = candidate("f-far-started", .instant(local(1, 25, 9)), group: .thisWeek, logged: true)
        let all = [far, started, fresh, earlier, overdue, farStarted]

        // 2.4 order without the clock.
        #expect(UpNext.rank(all, zone: zone).map(\.id) == ["d-overdue", "c-earlier", "a-started", "b-fresh", "f-far-started", "e-far"])
        // With the clock: unstarted work within 72 h leads its day. Overdue and earlier days still come first, and
        // work beyond 72 h keeps the deadline order.
        #expect(UpNext.rank(all, zone: zone, now: now).map(\.id)
            == ["d-overdue", "c-earlier", "b-fresh", "a-started", "f-far-started", "e-far"])
        // Unknown flags never escalate.
        let unknown = [candidate("a", .instant(local(1, 21, 17)), logged: nil), candidate("b", .instant(local(1, 21, 23)), logged: nil)]
        #expect(UpNext.rank(unknown, zone: zone, now: now).map(\.id) == ["a", "b"])
        // A planned block still leads.
        #expect(UpNext.rank(all, planned: "f-far-started", zone: zone, now: now).first?.id == "f-far-started")
        // The shared ranking feeds the notch suggestion.
        let window = [DateInterval(start: local(1, 20, 10), end: local(1, 20, 11))]
        #expect(StudyGapSuggestion.suggest(now: now, calendar: calendar(), studyHours: .standard, windows: window,
                                           ranked: UpNext.rank([started, fresh], zone: zone, now: now))?.id == "b-fresh")
    }

    @Test func explanationSaysNoFocusYet() {
        let now = local(1, 20, 10)
        let eastern = calendar()
        let fresh = candidate("fresh", .instant(local(1, 21, 23, 59)), logged: false)
        #expect(plain(UpNext.explanation(for: fresh, reason: .soonest, now: now, calendar: eastern))
            == "Due tomorrow 11:59 PM · No focus yet · Canvas")
        #expect(fresh.hasNoFocusYet(now: now, calendar: eastern))
        let started = candidate("started", .instant(local(1, 21, 23, 59)), logged: true)
        #expect(plain(UpNext.explanation(for: started, reason: .soonest, now: now, calendar: eastern)) == "Due tomorrow 11:59 PM · Canvas")
        // Beyond 72 hours, or unknown: no note.
        let far = candidate("far", .day(GoogleDay("2027-01-24")!), group: .thisWeek, logged: false, source: .googleTask)
        #expect(!far.hasNoFocusYet(now: now, calendar: eastern))
        #expect(!candidate("unknown", .instant(local(1, 21, 9)), logged: nil).hasNoFocusYet(now: now, calendar: eastern))
        // Exactly 72 hours away counts.
        #expect(candidate("edge", .instant(local(1, 23, 10)), logged: false).hasNoFocusYet(now: now, calendar: eastern))
    }
}
