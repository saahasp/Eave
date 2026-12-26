import AppKit
import Darwin
import EaveDomain
import EavePersistence
import EavePlatform
import Observation
import OSLog
import UserNotifications

@Observable
@MainActor
final class ProductivityModel {
    private(set) var state = ProductivitySnapshot()
    private(set) var hasRestoredLocalState = false
    private(set) var storageError: String?
    private(set) var liveRemainingSeconds: Int?
    private(set) var notchReadoutVisible = false
    private(set) var completionCue: FocusCompletionCue?
    private(set) var notificationStatus = "Checking permission…"
    private(set) var notificationSchedulingFailed = false
    private(set) var focusHistoryCount: Int?
    /// Today's focus total from history, for the briefing and the Focus page (ADR 0009).
    private(set) var focusToday: FocusDaySummary?
    /// Items with any logged focus, for the "No focus yet" ranking on surfaces without their own history read
    /// (ADR 0014). Nil until storage opens.
    private(set) var focusLogged: FocusLoggedItems?
    /// Supplies the Google Tasks connection captured with a linked focus session (ADR 0007).
    @ObservationIgnored var taskConnection: @MainActor () -> UUID? = { nil }

    @ObservationIgnored private let clock = FocusClock()
    @ObservationIgnored private var store: ProductivityStorage?
    @ObservationIgnored private var queuedChange: Task<Bool, Never>?
    @ObservationIgnored private var dashboardTimeVisible = false
    @ObservationIgnored private var notchTimeVisible = false
    @ObservationIgnored private var menuTimeVisible = false
    @ObservationIgnored private var displayClock: Task<Void, Never>?
    @ObservationIgnored private var sleeping = false
    @ObservationIgnored private var cueDismissal: Task<Void, Never>?
    @ObservationIgnored private var lastSoundSession: UUID?
    @ObservationIgnored private var alarm: Task<Void, Never>?
    @ObservationIgnored private let notifications = FocusNotifications()
    /// Set only by ``init(preview:history:directory:prepare:)``. Keeps Notification Center and sounds untouched.
    @ObservationIgnored private var previewing = false

    init() {
        retryStorage()
    }

    /// Preview only (`--render-gallery`): a model over a throwaway store in `directory`, seeded with `snapshot` and
    /// `history`. It never opens the default store and never touches Notification Center or plays sounds.
    /// `prepare` can start a timer from the current clock sample, for example one that began minutes ago.
    init(preview snapshot: ProductivitySnapshot, history: [FocusHistoryEntry], directory: URL,
         prepare: (inout ProductivitySnapshot, TimerSample) -> Void = { _, _ in }) throws {
        previewing = true
        var seeded = snapshot
        prepare(&seeded, clock.sample())
        let local = LocalProductivityStore(url: directory.appendingPathComponent("preview.sqlite3"))
        try local.save(seeded, history: history)
        state = try local.load()
        store = ProductivityStorage(store: local)
        hasRestoredLocalState = true
        notificationStatus = "Allowed by macOS"
        focusHistoryCount = try local.focusHistoryCount()
        focusLogged = try local.focusLogged()
        if let day = Calendar.autoupdatingCurrent.dateInterval(of: .day, for: .now) {
            focusToday = FocusDaySummary(try local.focusHistory(endingIn: day), in: day)
        }
    }

    var remainingSeconds: Int {
        Int(state.timer.remaining(at: clock.sample()).rounded(.up))
    }

    func retryStorage() {
        guard !previewing else { return }
        enqueue { model in
            do {
                let opened = ProductivityStorage(store: LocalProductivityStore(url: try LocalProductivityStore.defaultURL()))
                model.state = try await opened.load()
                model.store = opened
                model.storageError = nil
                let restored = await model.applyChange(reanchor: true, allowLiveTransition: false) { _, _ in }
                model.hasRestoredLocalState = restored
                model.focusLogged = try? await opened.focusLogged()
                return restored
            } catch {
                model.storageError = "Eave couldn’t open local storage. Retry to restore your saved data."
                return false
            }
        }
    }

    func startFocus() { start(.focus) }

    func startFocus(task: TaskOccurrence) {
        start(.focus, objective: task.title, linkedTask: task.link)
    }

    /// Start linked focus on a Canvas item with its title as the objective (ADR 0008). `minutes` overrides the
    /// Settings length for this session only, for example a length that fits before the next event (ADR 0014).
    func startFocus(canvas item: CanvasItem, connection: UUID, minutes: Int? = nil) {
        let link = CanvasFocusLink(connection: connection, uid: item.uid, courseCode: item.courseCode, courseID: item.courseID)
        let custom = minutes.flatMap { FocusSettings.minutesRange.contains($0) ? $0 * 60 : nil }
        change { state, now in
            state.timer.selectMode(.focus, settings: state.settings)
            state.timer.start(settings: state.settings, at: now, objective: item.displayTitle, linkedCanvas: link,
                              customSeconds: custom)
        }
    }

    func setCanvasDone(_ done: Bool, uid: String, connection: UUID) {
        editCanvas { canvas, now in canvas.setDone(done, uid: uid, connection: connection, at: now) }
    }

    func setCourseName(_ name: String, for code: String, courseID: String? = nil) {
        editCanvas { canvas, _ in canvas.setCourseName(name, for: code, courseID: courseID) }
    }

    /// Fill course IDs on earlier Canvas-linked focus history from a fresh feed (ADR 0010).
    func backfillCourseIDs(connection: UUID, mapping: [String: Set<String>]) {
        guard !mapping.isEmpty else { return }
        enqueue { model in
            guard let store = model.store else { return false }
            return (try? await store.backfillCourseIDs(connection: connection, mapping: mapping)) != nil
        }
    }

    func setCanvasShowsEvents(_ shows: Bool) {
        editCanvas { canvas, _ in canvas.showsCalendarEvents = shows }
    }

    func pruneCanvasDone(connection: UUID, keeping uids: Set<String>) {
        editCanvas { canvas, _ in canvas.pruneDone(connection: connection, keeping: uids) }
    }

    /// Give a Canvas connection its baseline the first time Eave sees it: at connect, or at the first 2.2.1 launch
    /// for a connection made earlier. Never moves an existing baseline (ADR 0009).
    func establishCanvasBaseline(connection: UUID) {
        editCanvas { canvas, now in canvas.establishBaseline(for: connection, at: now) }
    }

    func refreshFocusToday(calendar: Calendar = .autoupdatingCurrent) {
        enqueue { model in
            guard let store = model.store, let day = calendar.dateInterval(of: .day, for: .now) else { return false }
            guard let entries = try? await store.focusHistory(endingIn: day) else { return false }
            let summary = FocusDaySummary(entries, in: day)
            if model.focusToday != summary { model.focusToday = summary }
            return true
        }
    }

    /// Focus history ending in `range`, for Focus insights (ADR 0011). Nil before storage opens or on a read error.
    func loadFocusHistory(endingIn range: DateInterval) async -> [FocusHistoryEntry]? {
        guard let store else { return nil }
        return try? await store.focusHistory(endingIn: range)
    }

    /// Change nudge preferences. Invalid values are ignored (ADR 0010).
    func editNudges(_ edit: @escaping (inout NudgeSettings) -> Void) {
        change { state, _ in
            var nudges = state.effectiveNudges
            edit(&nudges)
            guard nudges.isValid, nudges != state.effectiveNudges else { return }
            state.nudges = nudges
        }
    }

    func removeCanvasConnection(_ connection: UUID) {
        editCanvas { canvas, _ in canvas.removeConnection(connection) }
    }

    private func editCanvas(_ edit: @escaping (inout CanvasPreferences, Date) -> Void) {
        change { state, now in
            var canvas = state.effectiveCanvas
            edit(&canvas, now.wallTime)
            if canvas != state.effectiveCanvas { state.canvas = canvas }
        }
    }

    func refreshFocusHistoryCount() {
        enqueue { model in
            guard let store = model.store else { return false }
            model.focusHistoryCount = try? await store.focusHistoryCount()
            return true
        }
    }

    func deleteFocusHistory() async -> Bool {
        await enqueue { model in
            guard let store = model.store, model.storageError == nil else { return false }
            do {
                try await store.deleteFocusHistory()
                model.focusHistoryCount = 0
                model.focusLogged = FocusLoggedItems()
                if model.focusToday != nil { model.focusToday = FocusDaySummary(focusedSeconds: 0, intervals: 0) }
                return true
            } catch {
                model.focusHistoryCount = try? await store.focusHistoryCount()
                return false
            }
        }.value
    }

    var canStartFocus: Bool {
        hasRestoredLocalState && (state.timer.phase == .idle || state.timer.phase == .completed)
    }

    /// Start unlinked focus. The optional intent is stored as the session objective, which history captures (ADR 0007).
    func startFocus(minutes: Int, objective: String? = nil) {
        change { state, now in
            var settings = state.settings
            settings.focusMinutes = minutes
            state.timer.selectMode(.focus, settings: settings)
            state.timer.start(settings: settings, at: now, objective: objective)
        }
    }

    /// Add time to the running or paused interval. Shared by every surface (ADR 0012).
    func extendFocus(by minutes: Int = FocusTimer.defaultExtensionMinutes) {
        guard minutes > 0 else { return }
        change { state, now in state.timer.extend(by: TimeInterval(minutes) * 60, at: now) }
    }

    var canExtendFocus: Bool { hasRestoredLocalState && state.timer.canExtend }

    /// The wall time at which a running interval ends, from its persisted deadline. Nil while idle, paused or done.
    var focusEndDate: Date? { state.timer.projectedDeadline(at: clock.sample()) }

    func startReviewedFocus(title: String, link: FocusTaskLink?, minutes: Int?) async -> Bool {
        var started = false
        let connection = link == nil ? nil : taskConnection()
        let saved = await change { state, now in
            guard state.timer.phase == .idle || state.timer.phase == .completed,
                  minutes.map(FocusSettings.minutesRange.contains) ?? true else { return }
            state.timer.selectMode(.focus, settings: state.settings)
            state.timer.start(settings: state.settings, at: now, objective: title.isEmpty ? nil : title,
                              linkedTask: link, linkedConnection: connection, customSeconds: minutes.map { $0 * 60 })
            started = state.timer.phase == .running
        }.value
        return saved && started
    }

    func editDailyPlan(day: GoogleDay, requireToday: Bool = true,
                       _ edit: @escaping (inout DailyPlan, [String: DailyPlan], Date) -> Bool) async -> Bool {
        await editDailyPlan(day: day, requireToday: requireToday) { plan, plans, now, _ in edit(&plan, plans, now) }
    }

    /// The study hours passed to the edit are read from the snapshot being committed, so a save
    /// rechecks against the current setting rather than the one the view last rendered.
    func editDailyPlan(day: GoogleDay, requireToday: Bool = true,
                       _ edit: @escaping (inout DailyPlan, [String: DailyPlan], Date, StudyHours) -> Bool) async -> Bool {
        var accepted = false
        let saved = await change { state, sample in
            guard !requireToday || day == GoogleDay(sample.wallTime, in: .autoupdatingCurrent) else { return }
            var plans = state.dailyPlans ?? [:]
            var plan = plans[day.rawValue] ?? DailyPlan()
            guard edit(&plan, plans, sample.wallTime, state.effectiveStudyHours) else { return }
            plans[day.rawValue] = plan
            state.dailyPlans = plans
            accepted = true
        }.value
        return saved && accepted
    }

    func startPomodoro() { start(.pomodoro) }
    func startPomodoro(objective: String?) { start(.pomodoro, objective: objective) }

    func startQuickTimer(seconds: Int, replacing expectedSession: UUID? = nil) {
        change { state, now in
            guard (1...10_800).contains(seconds) else { return }
            if let expectedSession {
                guard expectedSession == state.timer.sessionID else { return }
                state.timer.reset(settings: state.settings)
            }
            state.timer.selectMode(.focus, settings: state.settings)
            state.timer.start(settings: state.settings, at: now, customSeconds: seconds)
        }
    }

    func setStudyHours(startMinute: Int, endMinute: Int) {
        guard let hours = StudyHours(startMinute: startMinute, endMinute: endMinute) else { return }
        change { state, _ in state.studyHours = hours == .standard ? nil : hours }
    }

    func restorePomodoroDefaults() { change { state, _ in state.settings.restorePomodoroDefaults() } }

    func previewSound(_ sound: FocusSound) {
        guard !previewing, let name = sound.soundName else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }

    func setSound(_ sound: FocusSound, for alert: FocusAlert) {
        change { state, _ in state.settings.alertSounds = (state.settings.alertSounds ?? [:])
            .merging([alert.rawValue: sound]) { _, new in new } }
    }

    func skip() { change { state, now in state.timer.skip(at: now) } }
    func restartCycle() { change { state, now in state.timer.restartCycle(settings: state.settings, at: now) } }

    private func start(_ mode: FocusMode, objective: String? = nil, linkedTask: FocusTaskLink? = nil) {
        let connection = linkedTask == nil ? nil : taskConnection()
        change { state, now in
            state.timer.selectMode(mode, settings: state.settings)
            state.timer.start(settings: state.settings, at: now, objective: objective, linkedTask: linkedTask,
                              linkedConnection: connection)
        }
    }

    func pause() { change { state, now in state.timer.pause(at: now) } }
    func resume() { change { state, now in state.timer.resume(at: now) } }
    func finish() { change { state, now in state.timer.finish(at: now) } }
    func restartInterval() {
        change { state, now in
            state.timer.resetInterval()
            state.timer.resume(at: now)
        }
    }
    func resetInterval() { change { state, _ in state.timer.resetInterval() } }
    func reset() { change { state, _ in state.timer.reset(settings: state.settings) } }
    func advance() { change { state, now in state.timer.advance(settings: state.settings, at: now) } }

    func setSetting<Value>(_ keyPath: WritableKeyPath<FocusSettings, Value>, to value: Value) {
        enqueue { model in
            let wasEnabled = model.state.settings.notificationsEnabled
            let saved = await model.applyChange { state, _ in state.settings[keyPath: keyPath] = value }
            if saved && !wasEnabled && model.state.settings.notificationsEnabled {
                model.requestNotifications()
            }
            return saved
        }
    }

    func saveCountdown(_ countdown: Countdown) async -> Bool {
        await change { state, _ in
            if let index = state.countdowns.firstIndex(where: { $0.id == countdown.id }) {
                state.countdowns[index] = countdown
            } else {
                state.countdowns.append(countdown)
            }
        }.value
    }

    func toggleCountdownCompletion(id: UUID) async -> Bool {
        await change { state, now in
            guard let index = state.countdowns.firstIndex(where: { $0.id == id }) else { return }
            state.countdowns[index].completedAt = state.countdowns[index].completedAt == nil ? now.wallTime : nil
        }.value
    }

    func deleteCountdown(id: UUID) async -> Bool {
        await change { state, _ in state.countdowns.removeAll { $0.id == id } }.value
    }

    private func requestNotifications() {
        guard !previewing else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            systemTimeChanged()
        }
    }

    func systemTimeChanged(allowLiveTransition: Bool = true) {
        enqueue { model in
            await model.applyChange(reanchor: true, allowLiveTransition: allowLiveTransition) { _, _ in }
        }
    }

    func systemWillSleep() {
        sleeping = true
        cueDismissal?.cancel()
        completionCue = nil
    }

    func systemDidWake() {
        enqueue { model in
            let reconciled = await model.applyChange(reanchor: true, allowLiveTransition: false) { _, _ in }
            model.sleeping = false
            return reconciled
        }
    }

    func presentScheduledSound(session: UUID, boot: String, deadline: TimeInterval, sound: FocusSound) {
        let now = clock.sample()
        guard hasRestoredLocalState, !sleeping, now.bootID == boot,
              (-0.1..<2).contains(now.elapsedTime - deadline),
              completionCue?.id == session || (state.timer.phase == .running && state.timer.sessionID == session) else { return }
        playCompletionSound(sound, session: session)
    }

    private func playCompletionSound(_ sound: FocusSound, session: UUID) {
        guard !previewing, let name = sound.soundName, lastSoundSession != session else { return }
        lastSoundSession = session
        let started = NSSound(named: NSSound.Name(name))?.play() ?? false
        Logger(subsystem: AppIdentity.bundleIdentifier, category: "TimerCompletion")
            .info("Focus completion sound playback started: \(started, privacy: .public)")
    }

    private func showCompletionCue(_ cue: FocusCompletionCue) {
        completionCue = cue
        cueDismissal?.cancel()
        cueDismissal = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            guard self?.completionCue?.id == cue.id else { return }
            self?.completionCue = nil
        }
    }

    func finishPendingWork() async {
        _ = await queuedChange?.value
        await notifications.finishPendingWork()
    }

    @discardableResult
    private func enqueue(
        _ operation: @escaping @MainActor (ProductivityModel) async -> Bool
    ) -> Task<Bool, Never> {
        let previous = queuedChange
        let task = Task { [weak self] in
            _ = await previous?.value
            guard let self else { return false }
            return await operation(self)
        }
        queuedChange = task
        return task
    }

    @discardableResult
    private func change(
        _ operation: @escaping (inout ProductivitySnapshot, TimerSample) -> Void
    ) -> Task<Bool, Never> {
        enqueue { model in await model.applyChange(operation) }
    }

    private func applyChange(
        reanchor: Bool = false,
        allowLiveTransition: Bool = true,
        _ operation: (inout ProductivitySnapshot, TimerSample) -> Void
    ) async -> Bool {
        guard let store, storageError == nil else { return false }
        let sample = clock.sample()
        let previous = state
        var next = previous
        var settled: [FocusTimer] = []
        let expired = next.timer.settle(at: sample, settings: next.settings, completed: &settled)
        let cue = expired.flatMap {
            FocusCompletionCue(completed: $0, at: sample.wallTime,
                               live: allowLiveTransition && hasRestoredLocalState && !sleeping)
        }
        if reanchor { next.timer.refreshClockAnchor(at: sample) }
        let base = next.timer
        operation(&next, sample)
        // Every surface commits timer transitions here, so history is derived once per transition (ADR 0007).
        let history = FocusHistory.entries(settled: settled, base: base, next: next.timer, at: sample)
        if next != previous {
            do {
                try await store.save(next, replacing: previous, history: history)
                state = next
                if !history.isEmpty, focusHistoryCount != nil {
                    focusHistoryCount = try? await store.focusHistoryCount()
                }
                if !history.isEmpty, var logged = focusLogged {
                    logged.record(history)
                    if logged != focusLogged { focusLogged = logged }
                }
                if !history.isEmpty, focusToday != nil, let day = Calendar.autoupdatingCurrent.dateInterval(of: .day, for: .now),
                   let entries = try? await store.focusHistory(endingIn: day) {
                    focusToday = FocusDaySummary(entries, in: day)
                }
            } catch {
                storageError = "Eave couldn’t save this change. Your last saved data is still available. Retry before making changes."
                alarm?.cancel()
                return false
            }
        }
        if next.timer.sessionID != previous.timer.sessionID { completionCue = nil }
        if let cue, !sleeping {
            showCompletionCue(cue)
            let sound = previous.settings.sound(for: cue.alert)
            if sound != .muted, !(await notifications.ownsSound(for: cue.id)), !sleeping {
                playCompletionSound(sound, session: cue.id)
            }
        }
        if reanchor || next.timer != previous.timer {
            scheduleExpiry()
        }
        if reanchor || next.timer != previous.timer || next.settings.showMenuBarTime != previous.settings.showMenuBarTime {
            refreshDisplayClock()
        }
        if reanchor { refreshNotificationStatus() }
        if reanchor || next.timer != previous.timer || next.settings.notificationsEnabled != previous.settings.notificationsEnabled
            || next.settings.alertSounds != previous.settings.alertSounds
            || next.settings.startsBreaksAutomatically != previous.settings.startsBreaksAutomatically
            || next.settings.startsFocusAutomatically != previous.settings.startsFocusAutomatically {
            synchronizeNotifications(preserving: expired)
        }
        return true
    }

    func setDashboardTimeVisible(_ visible: Bool) {
        guard dashboardTimeVisible != visible else { return }
        dashboardTimeVisible = visible
        refreshDisplayClock()
    }

    func setMenuTimeVisible(_ visible: Bool) {
        guard menuTimeVisible != visible else { return }
        menuTimeVisible = visible
        refreshDisplayClock()
    }

    func setNotchTimeVisibility(panelVisible: Bool, readoutVisible: Bool) {
        if notchReadoutVisible != readoutVisible { notchReadoutVisible = readoutVisible }
        guard notchTimeVisible != panelVisible else { return }
        notchTimeVisible = panelVisible
        refreshDisplayClock()
    }

    private func refreshDisplayClock() {
        displayClock?.cancel()
        let phase = state.timer.phase
        guard (state.settings.showMenuBarTime || dashboardTimeVisible || menuTimeVisible || notchTimeVisible),
              phase == .running || phase == .paused else {
            liveRemainingSeconds = nil
            return
        }
        liveRemainingSeconds = remainingSeconds
        guard phase == .running else { return }
        displayClock = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let remaining = self.state.timer.remaining(at: self.clock.sample())
                let display = Int(remaining.rounded(.up))
                if self.liveRemainingSeconds != display { self.liveRemainingSeconds = display }
                guard display > 0 else { return }
                // Wake at the next displayed second, including timers resumed mid-second.
                let delay = remaining - Double(display - 1)
                do { try await Task.sleep(for: .seconds(max(0.001, delay)), tolerance: .milliseconds(20)) }
                catch { return }
            }
        }
    }

    private func scheduleExpiry() {
        alarm?.cancel()
        guard state.timer.phase == .running else { return }
        let id = state.timer.sessionID
        let delay = state.timer.remaining(at: clock.sample())
        alarm = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, delay))) }
            catch { return }
            guard let self, self.state.timer.sessionID == id else { return }
            self.systemTimeChanged(allowLiveTransition: true)
        }
    }

    /// Re-read notification permission alone, for an activation inside the reconcile window (ADR 0015): returning
    /// from System Settings should still update the status without re-running the whole reconcile.
    func refreshNotificationPermission() { refreshNotificationStatus() }

    private func refreshNotificationStatus() {
        guard !previewing else { return }
        Task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            notificationStatus = switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral: "Allowed by macOS"
            case .denied: "Disabled in System Settings → Notifications"
            case .notDetermined: "Permission requested when enabled"
            @unknown default: "Check System Settings → Notifications"
            }
        }
    }

    private func synchronizeNotifications(preserving expired: FocusTimer?) {
        guard !previewing else { return }
        let timer = state.timer
        let settings = state.settings
        let completed = expired ?? (timer.completionReason == .elapsed ? timer : nil)
        let keep = settings.notificationsEnabled
            ? completed?.sessionID.map(FocusNotificationPlan.identifier(for:)) : nil
        let sample = clock.sample()
        notifications.apply(
            FocusNotificationPlan.schedule(timer: timer, at: sample, settings: settings),
            at: sample,
            preferences: settings,
            keepDelivering: keep
        ) { [weak self] failed in
            self?.notificationSchedulingFailed = failed
        }
    }
}

private actor ProductivityStorage {
    let store: LocalProductivityStore

    init(store: LocalProductivityStore) {
        self.store = store
    }

    func load() throws -> ProductivitySnapshot { try store.load() }

    func save(_ snapshot: ProductivitySnapshot, replacing previous: ProductivitySnapshot,
              history: [FocusHistoryEntry]) throws {
        try store.save(snapshot, replacing: previous, history: history)
    }

    func focusHistoryCount() throws -> Int { try store.focusHistoryCount() }
    func focusHistory(endingIn range: DateInterval) throws -> [FocusHistoryEntry] { try store.focusHistory(endingIn: range) }
    func deleteFocusHistory() throws { try store.deleteFocusHistory() }
    func focusLogged() throws -> FocusLoggedItems { try store.focusLogged() }
    func backfillCourseIDs(connection: UUID, mapping: [String: Set<String>]) throws -> Int {
        try store.backfillCourseIDs(connection: connection, mapping: mapping)
    }
}

private struct FocusClock {
    private let bootID: String
    private let secondsPerTick: Double

    init() {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        secondsPerTick = Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000

        var size = 0
        if sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 {
            var value = [UInt8](repeating: 0, count: size)
            if sysctlbyname("kern.bootsessionuuid", &value, &size, nil, 0) == 0,
               let identifier = String(bytes: value.prefix { $0 != 0 }, encoding: .utf8),
               !identifier.isEmpty {
                bootID = identifier
                return
            }
        }
        // If the boot identity is unavailable, persisted timers use their wall deadline.
        bootID = UUID().uuidString
    }

    func sample() -> TimerSample {
        TimerSample(wallTime: .now, elapsedTime: Double(mach_continuous_time()) * secondsPerTick, bootID: bootID)
    }
}

@MainActor
private final class FocusNotifications {
    private static let prefix = "eave.focus."
    private var revision = 0
    private var update: Task<Void, Never>?
    private var audibleIdentifiers: Set<String> = []

    func ownsSound(for session: UUID) async -> Bool {
        await update?.value
        return audibleIdentifiers.contains(FocusNotificationPlan.identifier(for: session))
    }

    func finishPendingWork() async {
        await update?.value
    }

    func apply(
        _ plans: [FocusNotificationPlan],
        at sample: TimerSample,
        preferences: FocusSettings,
        keepDelivering: String?,
        reportFailure: @escaping @MainActor (Bool) -> Void
    ) {
        revision += 1
        let current = revision
        let prior = update
        let submitted = ContinuousClock.now
        update = Task { [weak self] in
            await prior?.value
            guard self?.revision == current else { return }
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests()
            guard self?.revision == current else { return }
            guard let self else { return }
            var retained = Set(plans.map(\.identifier))
            if let keepDelivering { retained.insert(keepDelivering) }
            let stale = pending.map(\.identifier).filter { $0.hasPrefix(Self.prefix) && !retained.contains($0) }
            center.removePendingNotificationRequests(withIdentifiers: stale)
            self.audibleIdentifiers.formIntersection(retained)
            guard !plans.isEmpty else { reportFailure(false); return }
            let settings = await center.notificationSettings()
            let delivered = await center.deliveredNotifications()
            guard self.revision == current else { return }
            guard settings.authorizationStatus != .denied, settings.authorizationStatus != .notDetermined else {
                self.audibleIdentifiers.removeAll()
                center.removePendingNotificationRequests(withIdentifiers: plans.map(\.identifier))
                reportFailure(false)
                return
            }
            var failed = false
            for plan in plans {
                guard self.revision == current else { return }
                let id = plan.identifier
                let existing = pending.first { $0.identifier == id }
                let priorDelivery = delivered.first { $0.request.identifier == id }
                if let request = priorDelivery?.request ?? existing {
                    if request.content.sound != nil { self.audibleIdentifiers.insert(id) }
                    else { self.audibleIdentifiers.remove(id) }
                }
                if priorDelivery != nil { continue }
                let audible = plan.audible && settings.soundSetting == .enabled
                    && settings.authorizationStatus != .provisional
                let sound = preferences.sound(for: plan.alert)
                let deadline = sample.elapsedTime + plan.delay
                let delay = plan.delay - submitted.duration(to: .now) / .seconds(1)
                guard delay > 0 else { continue }
                if let content = existing?.content, content.title == plan.title, content.body == plan.body,
                   content.userInfo["boot"] as? String == sample.bootID,
                   content.userInfo["sound"] as? String == (audible ? sound.rawValue : nil),
                   let saved = content.userInfo["elapsedDeadline"] as? Double,
                   abs(saved - deadline) < 0.001 { continue }
                let content = UNMutableNotificationContent()
                content.userInfo = ["boot": sample.bootID, "elapsedDeadline": deadline]
                if audible { content.userInfo["sound"] = sound.rawValue }
                content.title = plan.title
                content.body = plan.body
                content.sound = audible ? .default : nil
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, delay), repeats: false)
                do {
                    try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
                    if audible { self.audibleIdentifiers.insert(id) }
                    else { self.audibleIdentifiers.remove(id) }
                } catch { failed = true }
            }
            if self.revision == current { reportFailure(failed) }
        }
    }
}
