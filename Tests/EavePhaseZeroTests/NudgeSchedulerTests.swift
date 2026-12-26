import Foundation
import EaveDomain
import EavePersistence
import EavePlatform
import Testing

/// The notification boundary with a fake center: no request reaches Notification Center (ADR 0010).
struct NudgeSchedulerTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func nudge(_ id: String, in seconds: TimeInterval, title: String = "Due tomorrow",
                       category: PlannedNudge.Category = .canvasItem) -> PlannedNudge {
        PlannedNudge(identifier: "eave.nudge.headsUp.\(id)", kind: .headsUp, category: category,
                     fireDate: now.addingTimeInterval(seconds), title: title, body: "Synthetic \(id) is due tomorrow.",
                     references: [.init(source: .canvas, connection: nil, itemID: "event-assignment-\(id)")])
    }

    @Test func applyAddsReplacesAndRemovesOnlyNudges() async throws {
        let center = FakeCenter(pending: [
            .init(identifier: "eave.focus.session", title: "Focus", body: "", category: "", fireDate: now.addingTimeInterval(600)),
            .init(identifier: "eave.nudge.headsUp.stale", title: "Old", body: "", category: NudgeCategory.canvasItem,
                  fireDate: now.addingTimeInterval(900)),
        ])
        let scheduler = NudgeScheduler(center: center)
        let plan = [nudge("a", in: 3600), nudge("b", in: 7200)]
        let first = await scheduler.apply(plan, now: now)
        #expect(first.added == 2 && first.removed == 1 && first.failed == 0)
        #expect(first.pending == Set(plan.map(\.identifier)))
        let ids = await center.pending().map(\.identifier).sorted()
        #expect(ids == ["eave.focus.session", "eave.nudge.headsUp.a", "eave.nudge.headsUp.b"])

        // An unchanged plan makes no requests; a changed text replaces in place.
        let again = await scheduler.apply(plan, now: now.addingTimeInterval(30))
        #expect(again.added == 0 && again.removed == 0)
        let retitled = await scheduler.apply([nudge("a", in: 3600, title: "Due today"), plan[1]], now: now)
        #expect(retitled.added == 1 && retitled.removed == 0)
        #expect(await center.addCount == 3)
    }

    @Test func deniedAuthorizationClearsNudgesButNotFocusAlerts() async {
        let center = FakeCenter(pending: [
            .init(identifier: "eave.focus.session", title: "Focus", body: "", category: "", fireDate: now),
            .init(identifier: "eave.nudge.headsUp.a", title: "x", body: "", category: "", fireDate: now),
        ], authorization: .denied)
        let outcome = await NudgeScheduler(center: center).apply([nudge("a", in: 3600)], now: now)
        #expect(outcome.authorization == .denied && outcome.pending.isEmpty && outcome.added == 0)
        #expect(await center.pending().map(\.identifier) == ["eave.focus.session"])
    }

    @Test func failedAddsAreNotReportedPending() async {
        let center = FakeCenter(failing: true)
        let outcome = await NudgeScheduler(center: center).apply([nudge("a", in: 3600)], now: now)
        #expect(outcome.failed == 1 && outcome.pending.isEmpty)
    }

    @Test func budgetLeavesRoomForFocusAlerts() {
        let focus = (0..<30).map {
            NotificationRequestSummary(identifier: "eave.focus.\($0)", title: "", body: "", category: "", fireDate: nil)
        }
        let nudges = (0..<10).map {
            NotificationRequestSummary(identifier: "eave.nudge.headsUp.\($0)", title: "", body: "", category: "", fireDate: nil)
        }
        #expect(NudgeScheduler.budget(pending: nudges) == 40)
        #expect(NudgeScheduler.budget(pending: focus + nudges) == 30)
    }

    @Test func testNudgeUsesItsOwnPrefixAndNamesNoItem() async throws {
        let center = FakeCenter()
        let scheduler = NudgeScheduler(center: center)
        #expect(try await scheduler.sendTest(now: now) == .authorized)
        let request = try #require(await center.pending().first)
        #expect(request.identifier.hasPrefix(NudgeScheduler.testPrefix) && !request.identifier.hasPrefix(NudgeScheduler.prefix))
        #expect(request.title == "Eave test nudge")
        // A reconcile leaves it alone.
        _ = await scheduler.apply([], now: now)
        #expect(await center.pending().count == 1)
    }

    // MARK: Bookkeeping

    @Test func coalescedMembersAreLoggedButNotCounted() {
        let group = PlannedNudge(identifier: "eave.nudge.headsUp.group", kind: .headsUp, category: .summary,
                                 fireDate: now.addingTimeInterval(60), title: "2 assignments due tomorrow", body: "",
                                 references: [], members: ["eave.nudge.headsUp.m1", "eave.nudge.headsUp.m2"])
        let record = NudgeBookkeeping.record(plan: [group], pending: [group.identifier], previous: [], now: now)
        #expect(record.map(\.identifier) == [group.identifier] + group.members)
        #expect(record.dropFirst().allSatisfy { $0.group == group.identifier && $0.state == .scheduled })
        let delivered = NudgeBookkeeping.inferDeliveries(record, pending: [], now: now.addingTimeInterval(120))
        #expect(delivered.count == 3)
        #expect(NudgeBookkeeping.delivered(delivered).keys.sorted() == [group.identifier])
        #expect(NudgeBookkeeping.covered(delivered) == Set(group.members))
    }

    @Test func deliveriesAreInferredAndNeverRescheduled() {
        let past = NudgeLogEntry(identifier: "eave.nudge.headsUp.a", kind: .headsUp, fireDate: now.addingTimeInterval(-60),
                                 state: .scheduled, references: [])
        let waiting = NudgeLogEntry(identifier: "eave.nudge.headsUp.b", kind: .headsUp, fireDate: now.addingTimeInterval(-5),
                                    state: .scheduled, references: [])
        let future = NudgeLogEntry(identifier: "eave.nudge.headsUp.c", kind: .headsUp, fireDate: now.addingTimeInterval(600),
                                   state: .scheduled, references: [])
        let inferred = NudgeBookkeeping.inferDeliveries([past, waiting, future], pending: [waiting.identifier, future.identifier], now: now)
        #expect(inferred.map(\.identifier) == [past.identifier])
        #expect(inferred.first?.state == .delivered && inferred.first?.deliveredAt == past.fireDate)
        #expect(NudgeBookkeeping.delivered(inferred) == [past.identifier: past.fireDate])

        // A future entry that left the plan is cancelled; an unauthorized plan records nothing as scheduled.
        let record = NudgeBookkeeping.record(plan: [nudge("d", in: 60)], pending: [], previous: [future], now: now)
        #expect(record.map(\.identifier) == [future.identifier] && record.first?.state == .cancelled)
        let scheduled = NudgeBookkeeping.record(plan: [nudge("d", in: 60)], pending: ["eave.nudge.headsUp.d"], previous: [], now: now)
        #expect(scheduled.map(\.state) == [.scheduled])
        #expect(NudgeBookkeeping.presented(future.identifier, in: [future], at: now)?.state == .delivered)
        #expect(NudgeBookkeeping.presented(past.identifier, in: inferred, at: now) == nil)
    }
}

private actor FakeCenter: NotificationCenterScheduling {
    struct Failure: Error {}

    private var requests: [NotificationRequestSummary]
    private let status: NotificationAuthorization
    private let failing: Bool
    private(set) var addCount = 0

    init(pending: [NotificationRequestSummary] = [], authorization: NotificationAuthorization = .authorized, failing: Bool = false) {
        requests = pending
        status = authorization
        self.failing = failing
    }

    func pending() -> [NotificationRequestSummary] { requests }
    func authorization() -> NotificationAuthorization { status }

    func add(_ request: NotificationRequestSummary, firingAt date: Date, now: Date) throws {
        guard !failing else { throw Failure() }
        addCount += 1
        requests.removeAll { $0.identifier == request.identifier }
        requests.append(NotificationRequestSummary(identifier: request.identifier, title: request.title, body: request.body,
                                                   category: request.category, fireDate: date))
    }

    func remove(_ identifiers: [String]) {
        requests.removeAll { identifiers.contains($0.identifier) }
    }
}
