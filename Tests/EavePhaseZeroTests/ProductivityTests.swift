import CoreGraphics
import CSQLite
import Foundation
import EaveDomain
import EavePersistence
import EavePlatform
import Testing

private let epoch = Date(timeIntervalSince1970: 1_700_000_000)

private func time(
    _ seconds: TimeInterval,
    wall: TimeInterval? = nil,
    bootID: String = "boot-A"
) -> TimerSample {
    TimerSample(
        wallTime: epoch.addingTimeInterval(wall ?? seconds),
        elapsedTime: seconds,
        bootID: bootID
    )
}

private func close(_ actual: TimeInterval, _ expected: TimeInterval) -> Bool {
    abs(actual - expected) < 0.000_01
}

@Test func focusStartsPausesResumesFinishesAndResets() {
    let settings = FocusSettings(focusMinutes: 2)
    var timer = FocusTimer()
    #expect(timer.phase == .idle)

    timer.start(settings: settings, at: time(100))
    let originalID = timer.sessionID
    #expect(originalID != nil)
    #expect(timer.phase == .running)
    #expect(close(timer.remaining(at: time(108.5)), 111.5))

    timer.pause(at: time(118.5))
    #expect(timer.phase == .paused)
    #expect(close(timer.remaining(at: time(500)), 101.5))

    timer.resume(at: time(600))
    #expect(timer.phase == .running)
    #expect(close(timer.remaining(at: time(602)), 99.5))

    timer.finish(at: time(605))
    #expect(timer.phase == .completed)
    #expect(timer.completedAt == time(605).wallTime)
    #expect(timer.completionReason == .manual)
    timer.finish(at: time(608))
    #expect(timer.completedAt == time(605).wallTime)
    let completedAgain = timer.reconcile(at: time(609))
    #expect(!completedAgain)
    #expect(close(timer.remaining(at: time(608)), 0))

    timer.reset(settings: settings)
    #expect(timer.phase == .idle)
    #expect(timer.sessionID == nil)
    #expect(timer.completedAt == nil)

    timer.start(settings: settings, at: time(610))
    #expect(timer.sessionID != originalID)
}

@Test func continuousClockAccountsForSleepAndIgnoresWallClockJumpsOnSameBoot() {
    let settings = FocusSettings(focusMinutes: 2)
    var timer = FocusTimer()
    timer.start(settings: settings, at: time(100))
    #expect(close(timer.remaining(at: time(125, wall: -1_000)), 95))
    #expect(close(timer.remaining(at: time(150, wall: 10_000)), 70))

    // A long gap models a suspended process with no intervening tick.
    let wokeAfterDeadline = timer.reconcile(at: time(245, wall: 10_095))
    #expect(wokeAfterDeadline)
    #expect(timer.phase == .completed)
    #expect(timer.completionReason == .elapsed)
    #expect(timer.completedAt == time(220, wall: 10_070).wallTime)
    let completedAgain = timer.reconcile(at: time(246, wall: 10_096))
    #expect(!completedAgain)
}

@Test func changedBootUsesPersistedWallDeadline() {
    let settings = FocusSettings(focusMinutes: 2)
    var timer = FocusTimer()
    timer.start(settings: settings, at: time(100, wall: 1_000))
    #expect(close(timer.remaining(at: time(7, wall: 1_050, bootID: "boot-B")), 70))

    let expired = timer.reconcile(at: time(90, wall: 1_125, bootID: "boot-B"))
    #expect(expired)
    #expect(timer.phase == .completed)
    #expect(timer.completedAt == time(220, wall: 1_120).wallTime)
    let completedAgain = timer.reconcile(at: time(91, wall: 1_126, bootID: "boot-B"))
    #expect(!completedAgain)
}

@Test func recoveredRunningTimerUsesNewBootElapsedTimeAndUpdatedWallDeadline() throws {
    let settings = FocusSettings(focusMinutes: 2)
    var timer = FocusTimer()
    timer.start(settings: settings, at: time(100, wall: 1_000))
    let corrected = time(130, wall: 2_000)
    timer.refreshClockAnchor(at: corrected)
    #expect(close(timer.remaining(at: corrected), 90))
    let recovered = time(7, wall: 2_020, bootID: "boot-B")
    #expect(close(timer.remaining(at: recovered), 70))
    timer.refreshClockAnchor(at: recovered)
    let before = timer
    timer.refreshClockAnchor(at: time(8, wall: 2_021, bootID: "boot-B"))
    #expect(timer == before)

    let url = temporaryDatabase()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let store = LocalProductivityStore(url: url)
    try store.save(ProductivitySnapshot(timer: timer, settings: settings))
    var restored = try store.load().timer
    let jumped = time(27, wall: 3_000, bootID: "boot-B")
    #expect(close(restored.remaining(at: jumped), 50))
    let expired = restored.reconcile(at: time(77, wall: 3_050, bootID: "boot-B"))
    #expect(expired)
}

@Test func pomodoroAdvancesFromFocusThroughShortAndLongBreaks() {
    let settings = FocusSettings(focusMinutes: 2, shortBreakMinutes: 1, longBreakMinutes: 3, rounds: 2)
    var timer = FocusTimer()
    timer.selectMode(.pomodoro, settings: settings)
    timer.start(settings: settings, at: time(100))
    #expect(timer.interval == .focus)
    #expect(timer.round == 1)

    _ = timer.reconcile(at: time(220))
    #expect(timer.nextPomodoroInterval(settings: settings) == .shortBreak)
    timer.advance(settings: settings, at: time(221))
    #expect(timer.phase == .running)
    #expect(timer.interval == .shortBreak)
    #expect(timer.round == 1)
    #expect(close(timer.remaining(at: time(221)), 60))

    _ = timer.reconcile(at: time(281))
    #expect(timer.nextPomodoroInterval(settings: settings) == .focus)
    timer.advance(settings: settings, at: time(282))
    #expect(timer.interval == .focus)
    #expect(timer.round == 2)

    _ = timer.reconcile(at: time(402))
    #expect(timer.nextPomodoroInterval(settings: settings) == .longBreak)
    timer.advance(settings: settings, at: time(403))
    #expect(timer.interval == .longBreak)
    #expect(close(timer.remaining(at: time(403)), 180))

    _ = timer.reconcile(at: time(583))
    #expect(timer.nextPomodoroInterval(settings: settings) == nil)
    timer.start(settings: settings, at: time(584))
    #expect(timer.interval == .focus)
    #expect(timer.round == 1)
}

@Test func runningPausedAndCompletedStatesPersistAcrossStoreReopen() throws {
    let file = temporaryDatabase()
    defer { try? FileManager.default.removeItem(at: file) }
    var snapshot = try LocalProductivityStore(url: file).load()
    snapshot.settings.focusMinutes = 2
    snapshot.timer.start(settings: snapshot.settings, at: time(100))
    let sessionID = snapshot.timer.sessionID
    try LocalProductivityStore(url: file).save(snapshot)

    snapshot = try LocalProductivityStore(url: file).load()
    #expect(snapshot.timer.sessionID == sessionID)
    #expect(close(snapshot.timer.remaining(at: time(130)), 90))
    snapshot.timer.pause(at: time(130))
    try LocalProductivityStore(url: file).save(snapshot)

    snapshot = try LocalProductivityStore(url: file).load()
    #expect(snapshot.timer.phase == .paused)
    #expect(close(snapshot.timer.remaining(at: time(190)), 90))
    snapshot.timer.resume(at: time(190))
    try LocalProductivityStore(url: file).save(snapshot)

    snapshot = try LocalProductivityStore(url: file).load()
    let completedOnLoad = snapshot.timer.reconcile(at: time(281))
    #expect(completedOnLoad)
    try LocalProductivityStore(url: file).save(snapshot)

    let completed = try LocalProductivityStore(url: file).load()
    #expect(completed.timer.phase == .completed)
    #expect(completed.timer.completedAt != nil)
    var timer = completed.timer
    let completedAgain = timer.reconcile(at: time(300))
    #expect(!completedAgain)
}

@Test func countdownCreateEditAndDeleteSurviveStoreReopen() throws {
    let file = temporaryDatabase()
    defer { try? FileManager.default.removeItem(at: file) }
    var snapshot = try LocalProductivityStore(url: file).load()
    let exam = Countdown(title: "Synthetic exam", target: epoch, kind: .exam)
    let interview = Countdown(title: "Synthetic interview", target: epoch.addingTimeInterval(3600), kind: .interview)
    snapshot.countdowns = [exam, interview]
    try LocalProductivityStore(url: file).save(snapshot)

    snapshot = try LocalProductivityStore(url: file).load()
    #expect(snapshot.countdowns == [exam, interview])
    snapshot.countdowns[0].title = "Rescheduled exam"
    snapshot.countdowns[0].target = epoch.addingTimeInterval(86_400)
    snapshot.countdowns[0].isAllDay = true
    snapshot.countdowns[0].timeZoneID = "America/New_York"
    snapshot.countdowns.removeAll { $0.id == interview.id }
    try LocalProductivityStore(url: file).save(snapshot)

    let reopened = try LocalProductivityStore(url: file).load()
    #expect(reopened.countdowns == snapshot.countdowns)
    #expect(reopened.countdowns.first?.id == exam.id)
}

@Test func invalidSnapshotDoesNotReplaceLastGoodTransaction() throws {
    let file = temporaryDatabase()
    defer { try? FileManager.default.removeItem(at: file) }
    let countdown = Countdown(title: "Valid countdown", target: epoch)
    let good = ProductivitySnapshot(countdowns: [countdown])
    try LocalProductivityStore(url: file).save(good)

    let invalid = [
        ProductivitySnapshot(settings: FocusSettings(focusMinutes: 0)),
        ProductivitySnapshot(settings: FocusSettings(focusMinutes: 181)),
        ProductivitySnapshot(settings: FocusSettings(rounds: 13)),
        ProductivitySnapshot(countdowns: [Countdown(title: "  ", target: epoch)]),
        ProductivitySnapshot(countdowns: [countdown, countdown]),
    ]
    for snapshot in invalid {
        #expect(throws: (any Error).self) { try snapshot.validate() }
        #expect(throws: (any Error).self) { try LocalProductivityStore(url: file).save(snapshot) }
        #expect(try LocalProductivityStore(url: file).load() == good)
    }
}

@Test func corruptDatabaseFailsWithoutOverwritingIt() throws {
    let file = temporaryDatabase()
    defer { try? FileManager.default.removeItem(at: file) }
    let bytes = Data("not a SQLite database".utf8)
    try bytes.write(to: file)

    #expect(throws: (any Error).self) { try LocalProductivityStore(url: file).load() }
    #expect(throws: (any Error).self) { try LocalProductivityStore(url: file).save(ProductivitySnapshot()) }
    #expect(try Data(contentsOf: file) == bytes)
}

@Test func malformedSnapshotPayloadAndFutureSchemaAreRejected() throws {
    let file = temporaryDatabase()
    defer { try? FileManager.default.removeItem(at: file) }
    let store = LocalProductivityStore(url: file)
    let good = ProductivitySnapshot()
    try store.save(good)

    try executeFixture("PRAGMA user_version = 999", in: file)
    #expect(throws: (any Error).self) { try store.load() }
    #expect(throws: (any Error).self) { try store.save(good) }

    try executeFixture("PRAGMA user_version = 1", in: file)
    #expect(try store.load() == good)
    try executeFixture("UPDATE productivity_snapshot SET payload = X'7B' WHERE id = 1", in: file)
    #expect(throws: (any Error).self) { try store.load() }
    #expect(throws: (any Error).self) { try store.save(good) }
    #expect(throws: (any Error).self) { try store.load() }
}

@Test func notificationPlanReusesIdentifierAndSuppressesInvalidSchedules() throws {
    let settings = FocusSettings(focusMinutes: 2)
    var timer = FocusTimer()
    #expect(FocusNotificationPlan(timer: timer, at: time(100), enabled: true) == nil)
    timer.start(settings: settings, at: time(100))
    let scheduled = try #require(FocusNotificationPlan(timer: timer, at: time(100), enabled: true))
    let refreshed = try #require(FocusNotificationPlan(timer: timer, at: time(105), enabled: true))
    #expect(scheduled.identifier == refreshed.identifier)
    #expect(close(scheduled.delay, 120))
    #expect(close(refreshed.delay, 115))
    #expect(FocusNotificationPlan(timer: timer, at: time(105), enabled: false) == nil)
    #expect(FocusNotificationPlan(timer: timer, at: time(220), enabled: true) == nil)

    timer.pause(at: time(125))
    #expect(FocusNotificationPlan(timer: timer, at: time(130), enabled: true) == nil)
    timer.resume(at: time(190))
    let resumed = try #require(FocusNotificationPlan(timer: timer, at: time(190), enabled: true))
    #expect(resumed.identifier == scheduled.identifier)
    #expect(close(resumed.delay, 95))

    timer.reset(settings: settings)
    timer.start(settings: settings, at: time(200))
    let next = try #require(FocusNotificationPlan(timer: timer, at: time(200), enabled: true))
    #expect(next.identifier != scheduled.identifier)
}

private func temporaryDatabase() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("eave-tests-\(UUID().uuidString).sqlite")
}

private enum FixtureError: Error {
    case sqlite(Int32)
}

private func executeFixture(_ statement: String, in url: URL) throws {
    var database: OpaquePointer?
    let openResult = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil)
    defer { sqlite3_close(database) }
    guard openResult == SQLITE_OK, let database else { throw FixtureError.sqlite(openResult) }
    let executeResult = sqlite3_exec(database, statement, nil, nil, nil)
    guard executeResult == SQLITE_OK else { throw FixtureError.sqlite(executeResult) }
}

@Test func staleWriterCannotOverwriteNewerSnapshot() throws {
    let file = temporaryDatabase()
    defer { try? FileManager.default.removeItem(at: file) }
    let first = LocalProductivityStore(url: file)
    let second = LocalProductivityStore(url: file)
    let expected = try first.load()
    let stale = try second.load()

    var updated = expected
    updated.settings.focusMinutes = 42
    try first.save(updated, replacing: expected)

    var conflict = stale
    conflict.countdowns.append(Countdown(title: "Stale change", target: epoch))
    #expect(throws: LocalProductivityStore.Failure.concurrentWrite) {
        try second.save(conflict, replacing: stale)
    }
    #expect(try second.load() == updated)
}

@Test func linkedFocusAndPresetsSurviveSnapshotRoundTrip() throws {
    var snapshot = ProductivitySnapshot()
    snapshot.settings.firstPreset = 12
    let task = FocusTaskLink(listID: "test-list", taskID: "task")
    snapshot.timer.start(settings: snapshot.settings, at: time(100), objective: "  Review notes  ", linkedTask: task)
    snapshot.timer.pause(at: time(130))

    var restored = try JSONDecoder().decode(ProductivitySnapshot.self, from: JSONEncoder().encode(snapshot))
    try restored.validate()
    #expect(restored.settings.presets == [5, 12, 25, 30, 50, 60])
    #expect(restored.timer.linkedTask == task)
    #expect(restored.timer.objective == "Review notes")
    #expect(restored.timer.phase == .paused)
    restored.timer.reset(settings: restored.settings)
    #expect(restored.timer.linkedTask == nil)
    #expect(restored.timer.objective == nil)
}

@Test func restoringPomodoroDefaultsKeepsLegacyFocusAndExistingInterval() throws {
    var settings = FocusSettings(focusMinutes: 1, shortBreakMinutes: 2, longBreakMinutes: 3, rounds: 2)
    settings.firstPreset = 11
    var timer = FocusTimer()
    timer.selectMode(.pomodoro, settings: settings)
    timer.start(settings: settings, at: time(1))
    settings.restorePomodoroDefaults()
    #expect(settings.pomodoroMinutes == 25)
    #expect(settings.shortBreakMinutes == 5)
    #expect(settings.longBreakMinutes == 15)
    #expect(settings.rounds == 4)
    #expect(settings.focusMinutes == 1)
    #expect(settings.presets.contains(11))
    #expect(timer.duration == 60)
    #expect(timer.totalRounds == 2)
    let expired = timer.reconcile(at: time(20_000))
    #expect(expired)
    let repeated = timer.reconcile(at: time(30_000))
    #expect(!repeated)
    timer.advance(settings: settings, at: time(30_000))
    #expect(timer.interval == .shortBreak)
    #expect(timer.duration == 120)
}

@Test func skippingFocusDoesNotQualifyForLongBreak() {
    let settings = FocusSettings(rounds: 1)
    var timer = FocusTimer()
    timer.selectMode(.pomodoro, settings: settings)
    timer.start(settings: settings, at: time(1))
    timer.skip(at: time(2))
    #expect(timer.completionReason == .skipped)
    #expect(timer.upcomingInterval == .focus)
    timer.advance(settings: settings, at: time(3))
    #expect(timer.round == 1)
    #expect(timer.interval == .focus)
    let expired = timer.reconcile(at: time(1_503))
    #expect(expired)
    #expect(timer.upcomingInterval == .longBreak)
}

@Test func resettingPausedTimerCreatesAFreshNotificationIdentity() throws {
    let settings = FocusSettings()
    var timer = FocusTimer()
    timer.start(settings: settings, at: time(10), customSeconds: 35)
    let original = try #require(FocusNotificationPlan(timer: timer, at: time(10), enabled: true))
    timer.pause(at: time(15))
    timer.resetInterval()
    #expect(timer.phase == .paused)
    #expect(timer.remaining(at: time(20)) == 35)
    #expect(FocusNotificationPlan(timer: timer, at: time(20), enabled: true) == nil)
    timer.resume(at: time(25))
    let updated = try #require(FocusNotificationPlan(timer: timer, at: time(25), enabled: true))
    #expect(updated.identifier != original.identifier)
    #expect(updated.delay == 35)
}

@Test func notchWrapsTheHousingAsAnIslandAndOpensFromTheScreenTop() throws {
    let screen = CGRect(x: -1600, y: 0, width: 1600, height: 1024)
    let visible = CGRect(x: -1600, y: 50, width: 1600, height: 936)
    let left = CGRect(x: -1600, y: 986, width: 660, height: 38)
    let right = CGRect(x: -740, y: 986, width: 740, height: 38)
    let geometry = try #require(NotchGeometry(
        screen: screen, visible: visible, topInset: 38,
        left: left, right: right, allowUnnotched: false, leadingEarWidth: 60, trailingEarWidth: 60
    ))
    #expect(geometry.attachment == .island)
    #expect(geometry.compact.midX == -840)
    #expect(geometry.compact.maxY == screen.maxY)
    #expect(geometry.compact.height == 38)
    #expect(geometry.housingWidth == 200 && geometry.housingHeight == 38 && geometry.housingBand == 38)
    #expect(geometry.expanded.size == CGSize(width: 440, height: 210 + 38))
    #expect(geometry.expanded.midX == -840)
    #expect(geometry.expanded.maxY == screen.maxY)
    #expect(visible.minY <= geometry.expanded.minY)

    let compactFocus = try #require(NotchGeometry(
        screen: screen, visible: visible, topInset: 38,
        left: left, right: right, allowUnnotched: false, leadingEarWidth: 60, trailingEarWidth: 60,
        expandedHeight: NotchPanelSizing.focus(hasSession: false, editing: false, nowPlaying: false)
    ))
    #expect(compactFocus.expanded.height < geometry.expanded.height)
    #expect(compactFocus.expanded.maxY == geometry.expanded.maxY)
    #expect(compactFocus.expanded.minX == geometry.expanded.minX)
    #expect(compactFocus.expanded.width == geometry.expanded.width)
    #expect(compactFocus.compact == geometry.compact)

    let fallback = try #require(NotchGeometry(
        screen: screen, visible: visible, topInset: 38, left: nil, right: right,
        compactWidth: 106, allowUnnotched: false
    ))
    #expect(fallback.attachment == .detached)
    #expect(fallback.compact.maxY < visible.maxY)
    #expect(fallback.housingBand == 0)
    #expect(NotchGeometry(screen: screen, visible: visible, topInset: 0, left: nil, right: nil,
                          compactWidth: 106, allowUnnotched: false) == nil)
    let external = try #require(NotchGeometry(
        screen: screen, visible: visible, topInset: 0, left: nil, right: nil,
        compactWidth: 106, allowUnnotched: true
    ))
    #expect(external.attachment == .detached)
    #expect(external.compact.midX == screen.midX)
    #expect(external.expanded.maxY == visible.maxY - 3)
}

@Test func compactNotchReservesSpaceForEditorsAndBoundsDenseLists() {
    let few = NotchPanelSizing.tasks(groups: 1, rows: 1, capturing: false, nowPlaying: false)
    let many = NotchPanelSizing.tasks(groups: 2, rows: 10, capturing: false, nowPlaying: false)
    let capture = NotchPanelSizing.tasks(groups: 1, rows: 1, capturing: true, nowPlaying: false)
    #expect(few < many)
    #expect(many == NotchPanelSizing.standardHeight)
    #expect(few < capture && capture < many)
    #expect(NotchPanelSizing.tasks(groups: 1, rows: 1, capturing: false, nowPlaying: true) == few + 43)
    #expect(NotchPanelSizing.focus(hasSession: true, editing: true, nowPlaying: true) < 254)
}

@Test func customNotchSizeSurvivesPreferenceReloadAndCanReset() throws {
    let suite = "eave.tests.notch-size.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(NotchPanelSize.load(from: defaults) == nil)

    let preferred = try #require(NotchPanelSize(width: 575.5, height: 288.25))
    NotchPanelSize.save(preferred, to: defaults)
    let reopened = try #require(UserDefaults(suiteName: suite))
    #expect(NotchPanelSize.load(from: reopened) == preferred)
    #expect(NotchPanelSize(width: .infinity, height: 200) == nil)
    #expect(NotchPanelSize(width: 50, height: 50)?.height == NotchPanelSize.minimumHeight)

    NotchPanelSize.save(nil, to: reopened)
    #expect(NotchPanelSize.load(from: defaults) == nil)
}

@Test func notchClampsCustomSizeToVisibleSpaceWithoutChangingThePreference() throws {
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let left = CGRect(x: 0, y: 768, width: 410, height: 32)
    let right = CGRect(x: 590, y: 768, width: 410, height: 32)
    let preference = try #require(NotchPanelSize(width: 920, height: 700))
    func geometry(visible: CGRect, height: CGFloat, custom: NotchPanelSize?) throws -> NotchGeometry {
        try #require(NotchGeometry(screen: screen, visible: visible, topInset: 32, left: left, right: right,
                                  compactWidth: 106, allowUnnotched: false, expandedHeight: height,
                                  customSize: custom))
    }

    // The island opens from the screen top over the housing, so the module gets the room below the housing band.
    let limitedArea = CGRect(x: 100, y: 250, width: 900, height: 518)
    let clamped = try geometry(visible: limitedArea, height: 122, custom: preference)
    #expect(clamped.expanded.size == CGSize(width: 800, height: 518 + 32))
    #expect(clamped.maximumExpandedSize == CGSize(width: 800, height: 518))
    #expect(clamped.expanded.minY == limitedArea.minY)
    #expect(clamped.expanded.minX >= limitedArea.minX)
    #expect(clamped.expanded.midX == 500)
    #expect(clamped.expanded.maxY == 800)

    let restored = try geometry(visible: screen, height: 210, custom: preference)
    #expect(restored.expanded.size == CGSize(width: 920, height: 700 + 32))
    #expect(restored.compact == clamped.compact)
    let automatic = try geometry(visible: screen, height: 122, custom: nil)
    #expect(automatic.expanded.size == CGSize(width: 440, height: 122 + 32))
    #expect(automatic.expanded.maxY == restored.expanded.maxY)
}

@Test(arguments: NotchResizeDrag.Corner.allCases)
func notchResizeMirrorsScreenDeltasAndReversesImmediatelyAtLimits(corner: NotchResizeDrag.Corner) throws {
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let geometry = try #require(NotchGeometry(screen: screen, visible: screen, topInset: 32,
                                              left: nil, right: nil, compactWidth: 32, allowUnnotched: false))
    let sign: CGFloat = corner == .bottomRight ? 1 : -1
    func point(_ outward: CGFloat, _ down: CGFloat) -> CGPoint {
        CGPoint(x: geometry.expanded.midX + sign * outward, y: 260 + down)
    }

    var drag = NotchResizeDrag(corner: corner, pointer: point(220, 0), geometry: geometry)
    drag.move(to: point(220, 0))
    #expect(!drag.didMove)
    #expect(drag.size == geometry.expanded.size)
    drag.move(to: point(225, 9))
    drag.move(to: point(240, 10))
    #expect(drag.didMove)
    #expect(drag.size == CGSize(width: 480, height: 220))

    drag.move(to: point(50, -300))
    #expect(drag.size == geometry.minimumExpandedSize)
    drag.move(to: point(53, -296))
    #expect(drag.size.width == geometry.minimumExpandedSize.width + 6)
    #expect(drag.size.height == geometry.minimumExpandedSize.height + 4)

    drag.move(to: point(1200, 1000))
    #expect(drag.size == geometry.maximumExpandedSize)
    drag.move(to: point(1198, 997))
    #expect(drag.size.width == geometry.maximumExpandedSize.width - 4)
    #expect(drag.size.height == geometry.maximumExpandedSize.height - 3)
}

@Test func mediaSelectionKeepsTheCurrentPlayingSourceAndHandlesMissingApps() {
    #expect(NotchPlayer.select(preferred: .music, previous: .spotify, playing: [.spotify], available: [.music, .spotify]) == .music)
    #expect(NotchPlayer.select(preferred: .music, previous: .spotify, playing: [.spotify], available: [.spotify]) == .spotify)
    #expect(NotchPlayer.select(preferred: nil, previous: .spotify, playing: [.music, .spotify], available: [.music, .spotify]) == .spotify)
    #expect(NotchPlayer.select(preferred: nil, previous: .spotify, playing: [], available: []) == nil)
}

@Test func sharedCalendarDedupRetainsTheDisplayedAccountNamespace() {
    let schoolID = UUID()
    let shared = GoogleSnapshot.CalendarList(id: "shared@example.test", title: "Shared", accessRole: "reader",
                                             timeZone: nil, cursor: "test", events: [])
    let personal = shared.displayed(account: nil, name: "Personal")
    let school = shared.displayed(account: schoolID, name: "School")
    #expect(personal.displayKey != school.displayKey)
    #expect(GoogleSnapshot.CalendarList.deduplicated([personal, school]).map(\.displayKey) == [personal.displayKey])
    #expect(GoogleSnapshot.CalendarList.deduplicated([school]).first?.displayAccount == schoolID)
}

@Test func notchRevealKeepsItsTopEdgeAndWidthFixed() {
    let target = CGRect(x: 350, y: 640, width: 440, height: 140)
    let fractions: [CGFloat] = [0, 0.01, 0.5, 1]
    for fraction in fractions {
        let visible = NotchGeometry.revealFrame(for: target, fraction: fraction)
        #expect(visible.maxY == target.maxY)
        #expect(visible.minX == target.minX)
        #expect(visible.width == target.width)
        #expect(abs(visible.height - target.height * fraction) < 0.000_001)
    }
}

@Test func notchHoverAllowsPointerTravelAndReversesOnlyHoverDismissal() {
    func action(tab: Bool = false, panel: Bool = false, showing: Bool = true,
                closing: Bool = false, pinned: Bool = false, suppressed: Bool = false,
                hover: Bool = true, collapse: Bool = true) -> NotchHoverAction {
        .resolve(onTab: tab, onPanel: panel, showing: showing, closing: closing, pinned: pinned,
                 suppressed: suppressed, opensOnHover: hover, closesOnExit: collapse)
    }
    #expect(action(tab: true, showing: false) == .openAfterDwell)
    #expect(action(tab: true, showing: false, hover: false) == .none)
    #expect(action(tab: true) == .none)
    #expect(action(panel: true) == .none)
    #expect(action() == .closeAfterGrace)
    #expect(action(pinned: true) == .none)
    #expect(action(collapse: false) == .none)
    #expect(action(panel: true, closing: true) == .reopen)
    #expect(action(tab: true, closing: true, suppressed: true) == .none)
    #expect(action(tab: true, showing: false, suppressed: true) == .none)
}

@Test(arguments: [TimerPhase.running, .paused])
func visibleCompactNotchOwnsTheTimerReadout(phase: TimerPhase) {
    let remaining = 39
    let visible = TimerReadout.showsInNotch(phase: phase, preferenceEnabled: true, compactPanelVisible: true)
    #expect(visible)
    #expect(TimerReadout.menuBarSeconds(remaining, preferenceEnabled: true, notchShowsTime: visible) == nil)

    let unavailable = TimerReadout.showsInNotch(phase: phase, preferenceEnabled: true, compactPanelVisible: false)
    let optedOut = TimerReadout.showsInNotch(phase: phase, preferenceEnabled: false, compactPanelVisible: true)
    #expect(!unavailable)
    #expect(!optedOut)
    #expect(TimerReadout.menuBarSeconds(remaining, preferenceEnabled: true, notchShowsTime: unavailable) == remaining)
    #expect(TimerReadout.menuBarSeconds(remaining, preferenceEnabled: true, notchShowsTime: optedOut) == remaining)
    #expect(TimerReadout.menuBarSeconds(remaining, preferenceEnabled: false, notchShowsTime: unavailable) == nil)
}

@Test(arguments: [TimerPhase.idle, .completed])
func inactiveSessionHasNoTopOfScreenTimerReadout(phase: TimerPhase) {
    let visible = TimerReadout.showsInNotch(phase: phase, preferenceEnabled: true, compactPanelVisible: true)
    #expect(!visible)
    #expect(TimerReadout.menuBarSeconds(nil, preferenceEnabled: true, notchShowsTime: visible) == nil)
}

@Test func liveTimerCueUsesTheExpiredIntervalAndIgnoresRecoveryAndManualActions() throws {
    let settings = FocusSettings()
    var timer = FocusTimer()
    timer.start(settings: settings, at: time(100), customSeconds: 8)
    let round = timer.sessionID
    _ = timer.reconcile(at: time(108))
    let cue = try #require(FocusCompletionCue(completed: timer, at: time(108).wallTime, live: true))
    #expect(cue.title == "Done")
    #expect(cue.id == round)
    #expect(cue.alert == .timer)
    #expect(FocusCompletionCue(completed: timer, at: time(108).wallTime, live: false) == nil)
    #expect(FocusCompletionCue(completed: timer, at: time(110).wallTime, live: true) == nil)

    timer.start(settings: settings, at: time(111), customSeconds: 8)
    timer.finish(at: time(112))
    #expect(FocusCompletionCue(completed: timer, at: time(112).wallTime, live: true) == nil)
    timer.selectMode(.pomodoro, settings: settings)
    timer.start(settings: settings, at: time(113))
    timer.skip(at: time(114))
    #expect(FocusCompletionCue(completed: timer, at: time(114).wallTime, live: true) == nil)
}

@Test func pomodoroCompletionCueRetainsTheOutgoingIDAcrossAutomaticAdvance() throws {
    var settings = FocusSettings(focusMinutes: 1, shortBreakMinutes: 1)
    settings.startsBreaksAutomatically = true
    settings.startsFocusAutomatically = true
    var timer = FocusTimer()
    timer.selectMode(.pomodoro, settings: settings)
    timer.start(settings: settings, at: time(100))
    let focusID = timer.sessionID
    _ = timer.reconcile(at: time(160))
    let focus = try #require(FocusCompletionCue(completed: timer, at: time(160).wallTime, live: true))
    #expect(focus.id == focusID)
    #expect(focus.title == "Break time")
    let breakInterval = try #require(focus.nextInterval)
    #expect(settings.automaticallyStarts(breakInterval))
    timer.advance(settings: settings, at: time(160))
    #expect(timer.phase == .running)
    #expect(timer.interval == breakInterval)
    #expect(timer.sessionID != focus.id)
    _ = timer.reconcile(at: time(220))
    let rest = try #require(FocusCompletionCue(completed: timer, at: time(220).wallTime, live: true))
    #expect(rest.title == "Focus time")
    #expect(rest.alert == .shortBreak)
    timer.advance(settings: settings, at: time(220))
    #expect(timer.interval == .focus)
    #expect(timer.phase == .running)
}

@Test func dailyProfilePreservesExplicitChoices() throws {
    var settings = FocusSettings()
    #expect(settings.automaticallyStarts(.shortBreak))
    #expect(!settings.automaticallyStarts(.focus))
    #expect(Set(FocusAlert.allCases.map { settings.sound(for: $0) }).count == 4)
    settings.startsBreaksAutomatically = false
    settings.startsFocusAutomatically = true
    settings.alertSounds = ["focus": .muted]
    settings = try JSONDecoder().decode(FocusSettings.self, from: JSONEncoder().encode(settings))
    #expect(!settings.automaticallyStarts(.longBreak))
    #expect(settings.automaticallyStarts(.focus))
    settings.restorePomodoroDefaults()
    #expect(settings.automaticallyStarts(.longBreak))
    #expect(!settings.automaticallyStarts(.focus))
    #expect(settings.sound(for: .focus) == .muted)
}

@Test func dailyRecoveryStopsAtManualBoundary() throws {
    let settings = FocusSettings(focusMinutes: 1, notificationsEnabled: true)
    var timer = FocusTimer()
    timer.selectMode(.pomodoro, settings: settings)
    timer.start(settings: settings, at: time(0))
    let plans = FocusNotificationPlan.schedule(timer: timer, at: time(0), settings: settings)
    #expect(plans.map(\.delay) == [60, 360])
    #expect(plans.last?.body.contains("Manual") == true)
    let snapshot = try JSONEncoder().encode(timer)
    let expired = timer.settle(at: time(180), settings: settings)
    #expect(expired?.interval == .focus)
    #expect(timer.remaining(at: time(180)) == 180)
    #expect(timer.interval == .shortBreak)
    let restored = FocusNotificationPlan.schedule(timer: timer, at: time(180), settings: settings)
    #expect(restored.first?.identifier == plans.last?.identifier)
    timer = try JSONDecoder().decode(FocusTimer.self, from: snapshot)
    let reboot = time(2, wall: 999, bootID: "next")
    timer.settle(at: reboot, settings: settings)
    #expect(timer.completionTitle == "Short break complete")
    #expect(timer.phase == .completed)
    #expect(timer.completedAt == time(360).wallTime)
    #expect(timer.upcomingInterval == .focus)
    let repeated = timer.settle(at: reboot, settings: settings)
    #expect(repeated == nil)
    timer.advance(settings: settings, at: reboot)
    #expect(timer.round == 2)
}

@Test func dailyAutomaticChainMatchesNotificationSchedule() throws {
    var settings = FocusSettings(focusMinutes: 1, shortBreakMinutes: 1, longBreakMinutes: 2, rounds: 12, notificationsEnabled: true)
    settings.startsFocusAutomatically = true
    settings.alertSounds = ["shortBreak": .muted]
    var timer = FocusTimer()
    timer.selectMode(.pomodoro, settings: settings)
    timer.start(settings: settings, at: time(1))
    let plans = FocusNotificationPlan.schedule(timer: timer, at: time(2), settings: settings)
    #expect(Set(plans.map(\.identifier)).count == 24)
    #expect(plans.filter { !$0.audible }.count == 11)
    for plan in plans {
        let boundary = time(2 + plan.delay)
        let result = timer.settle(at: boundary, settings: settings)
        let expired = try #require(result)
        #expect(expired.sessionID.map(FocusNotificationPlan.identifier(for:)) == plan.identifier)
        let again = timer.settle(at: boundary, settings: settings)
        #expect(again == nil)
    }
    #expect(timer.interval == .longBreak)
    #expect(timer.phase == .completed)
    #expect(timer.upcomingInterval == nil)
}

@Test func dailyModuleSizesMigrateOnceAndResetIndependently() throws {
    let suite = "eave-test-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let legacy = try #require(NotchPanelSize(width: 420, height: 118))
    NotchPanelSize.save(legacy, to: defaults)
    var sizes = NotchPanelSize.moduleSizes(from: defaults)
    #expect(sizes == ["Focus": legacy])
    sizes["Camera"] = NotchPanelSize(width: 620, height: 580)
    sizes["Focus"] = nil
    NotchPanelSize.saveModules(sizes, to: defaults)
    #expect(NotchPanelSize.moduleSizes(from: defaults) == sizes)
    NotchPanelSize.saveModules([:], to: defaults)
    #expect(NotchPanelSize.moduleSizes(from: defaults).isEmpty)
}

@Test func dailyInterpolatedSizeKeepsCameraCenterAndTop() {
    let start = CGRect(x: 100, y: 656, width: 464, height: 144)
    let end = CGRect(x: 76, y: 314, width: 512, height: 486)
    for t in stride(from: CGFloat(0), through: 1, by: 0.1) {
        let frame = NotchGeometry.transition(from: start, to: end, fraction: t)
        #expect(abs(frame.maxY - 800) < 0.001)
        #expect(abs(frame.midX - 332) < 0.001)
        #expect((144...486).contains(frame.height))
    }
    #expect(NotchPanelSizing.countdowns(rows: 1, nowPlaying: false) < NotchPanelSizing.countdowns(rows: 3, nowPlaying: false))
    #expect(NotchPanelSizing.countdowns(rows: 6, nowPlaying: false) == NotchPanelSizing.countdowns(rows: 100, nowPlaying: false))
}
