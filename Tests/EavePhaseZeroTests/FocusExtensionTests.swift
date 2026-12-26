import Foundation
import EaveDomain
import EavePersistence
import EavePlatform
import Testing

/// Session extension (ADR 0012) and the Focus page's round dots. Synthetic data only.
struct FocusExtensionTests {
    /// 821_692_800 seconds after the reference date, the encoding used in the literal snapshots below.
    private static let epoch = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ seconds: TimeInterval, wall: TimeInterval? = nil, boot: String = "boot-A") -> TimerSample {
        TimerSample(wallTime: Self.epoch.addingTimeInterval(wall ?? seconds), elapsedTime: seconds, bootID: boot)
    }

    private func close(_ actual: TimeInterval, _ expected: TimeInterval) -> Bool { abs(actual - expected) < 0.000_01 }

    // MARK: Running and paused

    @Test func extendingARunningTimerMovesTheAbsoluteDeadlineAndKeepsTheSession() throws {
        let settings = FocusSettings(focusMinutes: 25)
        var timer = FocusTimer()
        timer.start(settings: settings, at: at(100))
        let id = timer.sessionID
        #expect(timer.canExtend)

        let added1 = timer.extend(by: 300, at: at(400))
        #expect(added1)
        #expect(timer.sessionID == id)
        #expect(timer.phase == .running)
        #expect(timer.duration == 1_800)
        #expect(close(timer.remaining(at: at(400)), 1_500))
        #expect(timer.projectedDeadline(at: at(400)) == Self.epoch.addingTimeInterval(1_900))
        // After a reboot the persisted wall deadline is the authority, and it includes the extension.
        #expect(close(timer.remaining(at: at(5, wall: 1_000, boot: "boot-B")), 900))
        let completed2 = timer.reconcile(at: at(1_899))
        #expect(!completed2)
        let completed3 = timer.reconcile(at: at(1_900))
        #expect(completed3)
        #expect(timer.completedAt == Self.epoch.addingTimeInterval(1_900))

        var snapshot = ProductivitySnapshot(settings: settings)
        snapshot.timer = timer
        try snapshot.validate()
    }

    @Test func extendingAPausedTimerAddsToTheRemainder() throws {
        let settings = FocusSettings(focusMinutes: 25)
        var timer = FocusTimer()
        timer.start(settings: settings, at: at(100))
        timer.pause(at: at(400))
        #expect(close(timer.remaining(at: at(400)), 1_200))

        let added4 = timer.extend(by: 600, at: at(900))
        #expect(added4)
        #expect(timer.phase == .paused)
        #expect(timer.duration == 2_100)
        #expect(close(timer.remaining(at: at(5_000)), 1_800))
        #expect(timer.projectedDeadline(at: at(1_000)) == nil)
        #expect(close(timer.activeSeconds(at: at(1_000)), 300))

        timer.resume(at: at(1_000))
        #expect(timer.projectedDeadline(at: at(1_000)) == Self.epoch.addingTimeInterval(2_800))
        var snapshot = ProductivitySnapshot(settings: settings)
        snapshot.timer = timer
        try snapshot.validate()
    }

    @Test func extensionIsCappedAndRefusedOutsideAnActiveInterval() throws {
        let settings = FocusSettings()
        var timer = FocusTimer()
        #expect(!timer.canExtend)
        let added5 = timer.extend(by: 300, at: at(0))
        #expect(!added5)

        timer.start(settings: settings, at: at(10), customSeconds: 10_500)
        let added6 = timer.extend(by: 600, at: at(20))
        #expect(added6)
        #expect(timer.duration == FocusTimer.maximumIntervalSeconds)
        #expect(close(timer.remaining(at: at(20)), 10_790))
        #expect(!timer.canExtend)
        let added7 = timer.extend(by: 60, at: at(30))
        #expect(!added7)
        let added8 = timer.extend(by: 0, at: at(30))
        #expect(!added8)
        let added9 = timer.extend(by: -60, at: at(30))
        #expect(!added9)
        let added10 = timer.extend(by: .infinity, at: at(30))
        #expect(!added10)
        var snapshot = ProductivitySnapshot(settings: settings)
        snapshot.timer = timer
        try snapshot.validate()

        // A deadline that has already passed completes instead of reopening.
        var expired = FocusTimer()
        expired.start(settings: settings, at: at(0), customSeconds: 60)
        let added11 = expired.extend(by: 300, at: at(61))
        #expect(!added11)
        #expect(expired.phase == .completed)
        #expect(expired.completionReason == .elapsed)
        #expect(expired.duration == 60)
        #expect(!expired.canExtend)
        let added12 = expired.extend(by: 300, at: at(62))
        #expect(!added12)
    }

    // MARK: Pomodoro

    @Test func extensionAppliesOnlyToTheCurrentPomodoroInterval() throws {
        var settings = FocusSettings(shortBreakMinutes: 5, rounds: 2)
        settings.restorePomodoroDefaults()
        settings.rounds = 2
        var timer = FocusTimer()
        timer.selectMode(.pomodoro, settings: settings)
        timer.start(settings: settings, at: at(0))
        let added13 = timer.extend(by: 300, at: at(600))
        #expect(added13)
        #expect(timer.duration == 1_800)

        var completed: [FocusTimer] = []
        // The original boundary at 1 500 no longer completes the extended focus.
        let settled14 = timer.settle(at: at(1_501), settings: settings, completed: &completed)
        #expect(settled14 == nil)
        let settled15 = timer.settle(at: at(1_801), settings: settings, completed: &completed)
        #expect(settled15 != nil)
        #expect(completed.map(\.duration) == [1_800])
        #expect(completed.first?.completedAt == Self.epoch.addingTimeInterval(1_800))
        // The automatic break keeps its cycle length and starts at the extended deadline.
        #expect(timer.interval == .shortBreak)
        #expect(timer.duration == 300)
        #expect(timer.intervalStartedAt == Self.epoch.addingTimeInterval(1_800))
        #expect(close(timer.remaining(at: at(1_801)), 299))

        // Extending the break leaves the next focus at its cycle length.
        let added16 = timer.extend(by: 60, at: at(1_900))
        #expect(added16)
        #expect(timer.duration == 360)
        timer.settle(at: at(2_161), settings: settings, completed: &completed)
        #expect(timer.phase == .completed)
        #expect(timer.completedAt == Self.epoch.addingTimeInterval(2_160))
        timer.advance(settings: settings, at: at(2_200))
        #expect(timer.interval == .focus)
        #expect(timer.round == 2)
        #expect(timer.duration == 1_500)
    }

    @Test func roundDotsCountFinishedFocus() {
        var settings = FocusSettings()
        settings.restorePomodoroDefaults()
        settings.startsBreaksAutomatically = false
        var timer = FocusTimer()
        #expect(timer.completedFocusRounds == 0)
        timer.selectMode(.pomodoro, settings: settings)
        timer.start(settings: settings, at: at(0))
        #expect(timer.completedFocusRounds == 0)
        timer.settle(at: at(1_501), settings: settings)
        #expect(timer.completionReason == .elapsed)
        #expect(timer.completedFocusRounds == 1)
        timer.advance(settings: settings, at: at(1_600))
        #expect(timer.interval == .shortBreak)
        #expect(timer.completedFocusRounds == 1)
        timer.skip(at: at(1_700))
        timer.advance(settings: settings, at: at(1_700))
        #expect(timer.round == 2)
        #expect(timer.completedFocusRounds == 1)
        timer.skip(at: at(1_800))
        // A skipped focus repeats, so it does not fill a dot.
        #expect(timer.completedFocusRounds == 1)
    }

    // MARK: History

    @Test func historyRecordsTheExtendedPlan() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "eave-extension-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalProductivityStore(url: directory.appending(path: "local.sqlite3"))
        let settings = FocusSettings(focusMinutes: 25)
        var state = ProductivitySnapshot(settings: settings)
        try store.save(state)

        func commit(at sample: TimerSample, _ operation: (inout ProductivitySnapshot, TimerSample) -> Void) throws -> [FocusHistoryEntry] {
            let previous = state
            var next = previous
            var settled: [FocusTimer] = []
            next.timer.settle(at: sample, settings: next.settings, completed: &settled)
            let base = next.timer
            operation(&next, sample)
            let history = FocusHistory.entries(settled: settled, base: base, next: next.timer, at: sample)
            if next != previous { try store.save(next, replacing: previous, history: history) }
            state = next
            return history
        }

        _ = try commit(at: at(0)) { $0.timer.start(settings: $0.settings, at: $1, objective: "Synthetic outline") }
        let id = try #require(state.timer.sessionID)
        // Extending is not a transition, so it records nothing.
        let firstExtension = try commit(at: at(600)) { _ = $0.timer.extend(by: 300, at: $1) }
        #expect(firstExtension.isEmpty)
        _ = try commit(at: at(900)) { $0.timer.pause(at: $1) }
        let pausedExtension = try commit(at: at(950)) { _ = $0.timer.extend(by: 60, at: $1) }
        #expect(pausedExtension.isEmpty)
        _ = try commit(at: at(1_000)) { $0.timer.resume(at: $1) }
        let finished = try commit(at: at(1_100)) { $0.timer.finish(at: $1) }

        let entry = try #require(finished.first)
        #expect(finished.count == 1)
        #expect(entry.intervalID == id)
        #expect(entry.reason == .manual)
        #expect(entry.plannedSeconds == 1_860)
        #expect(close(entry.activeSeconds, 1_000))
        #expect(entry.title == "Synthetic outline")
        let stored = try store.focusHistory(endingIn: DateInterval(start: .distantPast, end: .distantFuture))
        #expect(stored.map(\.plannedSeconds) == [1_860])

        // An extended interval that elapses records its full extended length as active time.
        _ = try commit(at: at(2_000)) { state, _ in state.timer.reset(settings: state.settings) }
        _ = try commit(at: at(2_000)) { $0.timer.start(settings: $0.settings, at: $1) }
        _ = try commit(at: at(2_100)) { _ = $0.timer.extend(by: 600, at: $1) }
        let elapsed = try commit(at: at(4_200)) { _, _ in }
        #expect(elapsed.map(\.reason) == [.elapsed])
        #expect(elapsed.map(\.plannedSeconds) == [2_100])
        #expect(elapsed.map(\.activeSeconds) == [2_100])
        #expect(elapsed.first?.endedAt == Self.epoch.addingTimeInterval(4_100))
    }

    // MARK: Notifications

    @Test func notificationPlanKeepsOneIdentifierAndMovesItsDelay() throws {
        var settings = FocusSettings(focusMinutes: 25, notificationsEnabled: true)
        var timer = FocusTimer()
        timer.start(settings: settings, at: at(100))
        let before = try #require(FocusNotificationPlan(timer: timer, at: at(400), enabled: true))
        timer.extend(by: 300, at: at(400))
        let after = try #require(FocusNotificationPlan(timer: timer, at: at(400), enabled: true))
        #expect(after.identifier == before.identifier)
        let session = try #require(timer.sessionID)
        #expect(after.identifier == FocusNotificationPlan.identifier(for: session))
        #expect(close(after.delay, before.delay + 300))

        // Automatic Pomodoro successors keep their stable identities and shift by the same amount.
        settings.restorePomodoroDefaults()
        var cycle = FocusTimer()
        cycle.selectMode(.pomodoro, settings: settings)
        cycle.start(settings: settings, at: at(0))
        let original = FocusNotificationPlan.schedule(timer: cycle, at: at(60), settings: settings)
        cycle.extend(by: 300, at: at(60))
        let extended = FocusNotificationPlan.schedule(timer: cycle, at: at(60), settings: settings)
        #expect(original.count == 2)
        #expect(extended.map(\.identifier) == original.map(\.identifier))
        #expect(Set(extended.map(\.identifier)).count == extended.count)
        for (old, new) in zip(original, extended) { #expect(close(new.delay, old.delay + 300)) }
    }

    // MARK: Snapshot compatibility

    /// A 2.3.0 snapshot: a paused Pomodoro with an objective. Extension adds no fields.
    private static let pausedPomodoro = #"""
    {"countdowns":[],"settings":{"focusMinutes":25,"longBreakMinutes":15,"notificationsEnabled":false,"rounds":4,\#
    "shortBreakMinutes":5,"showMenuBarTime":true},"timer":{"cycleLengths":{"focus":1500,"longBreak":900,"shortBreak":300},\#
    "duration":1500,"interval":"focus","intervalStartedAt":821692800,"mode":"pomodoro","objective":"Synthetic essay",\#
    "round":1,"roundLimit":4,"state":{"paused":{"_0":"099CACC1-6B2E-473C-8BA7-E782F5F46042","_1":900}}}}
    """#

    /// A 2.1.0-era running focus without the start time, task connection or Canvas fields.
    private static let runningFocus = #"""
    {"countdowns":[],"settings":{"focusMinutes":25,"longBreakMinutes":15,"notificationsEnabled":false,"rounds":4,\#
    "shortBreakMinutes":5,"showMenuBarTime":true},"timer":{"duration":1500,"interval":"focus","mode":"focus","round":1,\#
    "roundLimit":4,"state":{"running":{"_0":"5A1C2B3D-0000-4000-8000-000000000001","_1":{"bootID":"boot-A",\#
    "remainingAtStart":1500,"startedElapsed":100,"wallDeadline":821694300}}}}}
    """#

    @Test func oldSnapshotsDecodeAndExtend() throws {
        var paused = try JSONDecoder().decode(ProductivitySnapshot.self, from: Data(Self.pausedPomodoro.utf8))
        try paused.validate()
        #expect(paused.timer.phase == .paused)
        #expect(paused.timer.objective == "Synthetic essay")
        #expect(paused.timer.completedFocusRounds == 0)
        let added17 = paused.timer.extend(by: 300, at: at(700))
        #expect(added17)
        #expect(paused.timer.remaining(at: at(700)) == 1_200)
        #expect(paused.timer.duration == 1_800)
        try paused.validate()
        let pausedKeys = try keys(of: JSONEncoder().encode(paused))
        #expect(pausedKeys == (try keys(of: Data(Self.pausedPomodoro.utf8))))

        var running = try JSONDecoder().decode(ProductivitySnapshot.self, from: Data(Self.runningFocus.utf8))
        try running.validate()
        #expect(running.timer.phase == .running)
        #expect(running.timer.intervalStartedAt == nil)
        #expect(close(running.timer.remaining(at: at(400)), 1_200))
        let added18 = running.timer.extend(by: 300, at: at(400))
        #expect(added18)
        #expect(running.timer.projectedDeadline(at: at(400)) == Self.epoch.addingTimeInterval(1_900))
        try running.validate()
        let reencoded = try JSONDecoder().decode(ProductivitySnapshot.self, from: JSONEncoder().encode(running))
        #expect(reencoded == running)
    }

    private func keys(of data: Data) throws -> Set<String> {
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let timer = try #require(object["timer"] as? [String: Any])
        return Set(object.keys).union(timer.keys.map { "timer." + $0 })
    }
}
