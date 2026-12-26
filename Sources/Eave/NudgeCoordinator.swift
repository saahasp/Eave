import AppKit
import EaveDomain
import EavePersistence
import EavePlatform
import Observation
import UserNotifications

// MARK: Open work

/// Open Google tasks and Canvas items in one ranking, shared by Up next, deadline nudges and the notch
/// suggestion (ADR 0009, ADR 0010).
@MainActor
enum OpenWork {
    enum Subject {
        case task(TaskOccurrence)
        case canvas(CanvasItem, UUID)
    }

    struct Entry {
        let candidate: UpNext.Candidate
        let subject: Subject
    }

    static func taskID(_ task: TaskOccurrence) -> String { "task:" + task.id.joined(separator: "/") }

    /// Readable tasks that are open and not pending completion.
    static func openTasks(google: GoogleConnections, writes: GoogleWrites) -> [TaskOccurrence] {
        let queued = TaskOccurrence.pending(in: writes.entries)
        return TaskOccurrence.from(google.visibleTaskLists).filter { task in
            guard !task.item.completed else { return false }
            if case .task(let fields) = queued[task.id]?.desired, fields.completed { return false }
            return true
        }
    }

    static func entries(google: GoogleConnections, writes: GoogleWrites, canvas: CanvasConnection,
                        preferences: CanvasPreferences, now: Date, calendar: Calendar,
                        logged: FocusLoggedItems? = nil) -> [Entry] {
        let taskConnection = google.status(.tasks).connection
        var entries = openTasks(google: google, writes: writes).map { task in
            Entry(candidate: .init(id: taskID(task), source: .googleTask, title: task.title,
                                   deadline: task.item.due.map { .day($0) },
                                   group: task.item.due.flatMap { DueWork.group(for: .day($0), now: now, calendar: calendar) },
                                   focusLogged: logged.map { $0.containsTask(connection: taskConnection, link: task.link) }),
                  subject: .task(task))
        }
        entries += CanvasDueItems.placed(canvas: canvas, preferences: preferences, now: now, calendar: calendar).map { entry in
            Entry(candidate: .init(id: "canvas:" + entry.item.uid, source: .canvas, title: entry.item.displayTitle,
                                   deadline: entry.item.deadline, group: entry.group,
                                   focusLogged: logged.map { $0.canvas.contains(.init(connection: entry.connection,
                                                                                      uid: entry.item.uid)) }),
                  subject: .canvas(entry.item, entry.connection))
        }
        return entries
    }

    /// Open work with a deadline, for the notch's deadline countdown peeks (ADR 0023): the same tasks and Canvas items
    /// as nudges, plus Apple Reminders, whose timed due dates keep their time. Titles are sanitized as for nudges.
    static func deadlines(google: GoogleConnections, writes: GoogleWrites, canvas: CanvasConnection,
                          reminders: AppleReminders, preferences: CanvasPreferences, now: Date,
                          calendar: Calendar) -> [(item: NotchDeadlineCountdown.Item, title: String)] {
        var result = entries(google: google, writes: writes, canvas: canvas, preferences: preferences, now: now,
                             calendar: calendar).compactMap { entry -> (NotchDeadlineCountdown.Item, String)? in
            guard let deadline = entry.candidate.deadline else { return nil }
            return (.init(id: entry.candidate.id, deadline: deadline), NudgeText.sanitize(entry.candidate.title))
        }
        for list in reminders.shownLists {
            for item in list.items where !item.fields.complete {
                guard let due = item.fields.due else { continue }
                let deadline: DueDeadline = switch due {
                case .day(let day): .day(day)
                case .time(let date, _): .instant(date)
                }
                result.append((.init(id: "reminder:\(list.id)/\(item.id)", deadline: deadline),
                               NudgeText.sanitize(item.fields.title)))
            }
        }
        return result
    }

    /// The notch study-gap suggestion, when nudges allow it (ADR 0010).
    static func suggestion(model: ProductivityModel, google: GoogleConnections, writes: GoogleWrites,
                           canvas: CanvasConnection, now: Date, calendar: Calendar = .autoupdatingCurrent) -> Entry? {
        guard model.state.effectiveNudges.studyGapNotch, model.canStartFocus else { return nil }
        let hours = model.state.effectiveStudyHours
        let schedule = TodaySchedule(now: now, calendar: calendar, google: google, plans: model.state.dailyPlans ?? [:],
                                     studyHours: hours)
        let all = entries(google: google, writes: writes, canvas: canvas, preferences: model.state.effectiveCanvas,
                          now: now, calendar: calendar, logged: model.focusLogged)
        let ranked = UpNext.rank(all.map(\.candidate), zone: calendar.timeZone, now: now)
        guard let pick = StudyGapSuggestion.suggest(now: now, calendar: calendar, studyHours: hours,
                                                    windows: schedule.windows, ranked: ranked) else { return nil }
        return all.first { $0.candidate.id == pick.id }
    }
}

// MARK: Coordinator

/// Keeps pending nudge requests in step with tasks, Canvas, calendar, focus and settings (ADR 0010).
@Observable
@MainActor
final class NudgeCoordinator {
    /// Nudges pending in Notification Center, soonest first, for Settings.
    private(set) var upcoming: [PlannedNudge] = []
    private(set) var authorization: NotificationAuthorization?
    private(set) var failed = false

    @ObservationIgnored private let model: ProductivityModel
    @ObservationIgnored private let google: GoogleConnections
    @ObservationIgnored private let writes: GoogleWrites
    @ObservationIgnored private let canvas: CanvasConnection
    @ObservationIgnored private let scheduler: NudgeScheduler
    @ObservationIgnored private let storage: NudgeStorage
    /// Set only by ``init(preview:google:writes:canvas:)``: never schedules and never opens the default store.
    @ObservationIgnored private var previewing = false
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var boundary: Task<Void, Never>?
    @ObservationIgnored private var started = false
    /// Opens a workspace page or task; set by the window link.
    @ObservationIgnored var openWorkspace: ((WorkspacePage, FocusTaskLink?) -> Void)?
    /// Asks the calendars to refresh before the morning summary, so it can offer free time (ADR 0015). The landed
    /// sync changes an observed input, which re-plans.
    @ObservationIgnored var refreshCalendars: (() -> Void)?

    /// Boundaries before the morning time that reconcile and refresh the calendars.
    static let morningPreparation: [TimeInterval] = [3_600, 900]

    static let debounceDelay: Duration = .milliseconds(1500)

    init(model: ProductivityModel, google: GoogleConnections, writes: GoogleWrites, canvas: CanvasConnection,
         scheduler: NudgeScheduler = NudgeScheduler()) {
        self.model = model
        self.google = google
        self.writes = writes
        self.canvas = canvas
        self.scheduler = scheduler
        storage = NudgeStorage()
    }

    /// Preview only (`--render-gallery`): Settings can show it, but it never schedules, never touches Notification
    /// Center and never opens the default store.
    init(preview model: ProductivityModel, google: GoogleConnections, writes: GoogleWrites, canvas: CanvasConnection) {
        self.model = model
        self.google = google
        self.writes = writes
        self.canvas = canvas
        scheduler = NudgeScheduler()
        storage = NudgeStorage(store: nil)
        previewing = true
        // As on a fresh install: macOS hasn't asked yet.
        authorization = .notDetermined
    }

    func start() {
        guard !started, !previewing else { return }
        started = true
        // Registering replaces every category, so the 2.6 meeting categories join the nudge set here.
        UNUserNotificationCenter.current().setNotificationCategories(NudgeCategory.all.union(MeetingAlerts.categories))
        schedule()
    }

    /// Reconcile after a short pause, coalescing bursts of input changes.
    func schedule() {
        guard started else { return }
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: Self.debounceDelay)
            guard !Task.isCancelled, let self else { return }
            let prior = self.running
            self.running = Task { [weak self] in
                await prior?.value
                await self?.reconcile()
            }
        }
    }

    private func reconcile() async {
        let ready = withObservationTracking {
            model.hasRestoredLocalState && model.storageError == nil
        } onChange: { [weak self] in
            Task { @MainActor in self?.schedule() }
        }
        // Local state restores asynchronously; the tracking above reconciles once it does.
        guard ready else { return }
        let now = Date()
        let logged = await storage.focusLogged()
        let calendar = Calendar.autoupdatingCurrent
        // Reading inputs under observation re-arms the change trigger.
        var inputs = withObservationTracking {
            buildInputs(now: now, calendar: calendar, logged: logged)
        } onChange: { [weak self] in
            Task { @MainActor in self?.schedule() }
        }
        let pending = await scheduler.pending()
        let pendingIDs = Set(pending.map(\.identifier))
        let log = await storage.log()
        let inferred = NudgeBookkeeping.inferDeliveries(log, pending: pendingIDs, now: now)
        let merged = log.map { entry in inferred.first { $0.identifier == entry.identifier } ?? entry }
        inputs.delivered = NudgeBookkeeping.delivered(merged)
        inputs.covered = NudgeBookkeeping.covered(merged)
        inputs.budget = NudgeScheduler.budget(pending: pending)
        let plan = NudgePlanner.plan(inputs)
        let outcome = await scheduler.apply(plan, now: now)
        let record = NudgeBookkeeping.record(plan: plan, pending: outcome.pending, previous: merged, now: now)
        await storage.update(inferred + record, pruneBefore: now.addingTimeInterval(-NudgeBookkeeping.retention))

        let shown = plan.filter { outcome.pending.contains($0.identifier) }
        if upcoming != shown { upcoming = shown }
        if authorization != outcome.authorization { authorization = outcome.authorization }
        if failed != (outcome.failed > 0) { failed = outcome.failed > 0 }
        armBoundary(after: now, plan: shown, calendar: calendar)
    }

    /// Wake for the next day, before the next morning summary or just after the next nudge so deliveries are logged.
    private func armBoundary(after now: Date, plan: [PlannedNudge], calendar: Calendar) {
        boundary?.cancel()
        let midnight = calendar.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime)
        let minute = model.state.effectiveNudges.morningMinute
        let morning = calendar.nextDate(after: now, matching: DateComponents(hour: minute / 60, minute: minute % 60),
                                        matchingPolicy: .nextTime)
        // Preparation boundaries that already passed today are covered by the midnight boundary.
        let preparations = Self.morningPreparation.compactMap { lead in morning?.addingTimeInterval(-lead) }
            .filter { $0 > now }
        let next = plan.first.map { $0.fireDate.addingTimeInterval(5) }
        let target = ([midnight, next, now.addingTimeInterval(6 * 3600)].compactMap { $0 } + preparations)
            .filter { $0 > now }.min() ?? now.addingTimeInterval(3600)
        let prepares = preparations.contains(target)
        let delay = max(5, target.timeIntervalSince(now) + 1)
        boundary = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay), tolerance: .seconds(min(30, delay / 20))) } catch { return }
            guard let self else { return }
            if prepares { self.refreshCalendars?() }
            self.schedule()
        }
    }

    private func buildInputs(now: Date, calendar: Calendar, logged: FocusLoggedItems) -> NudgeInputs {
        let state = model.state
        let preferences = state.effectiveCanvas
        let taskConnection = google.status(.tasks).connection
        var items: [NudgeItem] = []
        for entry in OpenWork.entries(google: google, writes: writes, canvas: canvas, preferences: preferences,
                                      now: now, calendar: calendar) {
            guard let deadline = entry.candidate.deadline, entry.candidate.group != .past else { continue }
            switch entry.subject {
            case .task(let task):
                let history = FocusHistoryTask(connection: taskConnection, link: task.link)
                items.append(NudgeItem(reference: .init(source: .googleTask, connection: taskConnection?.uuidString,
                                                        itemID: task.link.listID + "/" + task.link.taskID),
                                       title: task.title, deadline: deadline, focusLogged: logged.containsTask(connection: history.connection,
                                                                                         link: history.link)))
            case .canvas(let item, let connection):
                guard item.kind == .assignment else { continue }
                items.append(NudgeItem(reference: .init(source: .canvas, connection: connection.uuidString, itemID: item.uid),
                                       title: item.displayTitle, course: preferences.courseLabel(for: item),
                                       deadline: deadline,
                                       focusLogged: logged.canvas.contains(.init(connection: connection, uid: item.uid))))
            }
        }
        let hours = state.effectiveStudyHours
        let plans = state.dailyPlans ?? [:]
        let morning = (0...1).compactMap { offset -> MorningAgenda? in
            let minute = state.effectiveNudges.morningMinute
            guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)),
                  let fire = calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day) else { return nil }
            let schedule = TodaySchedule(now: fire, calendar: calendar, google: google, plans: plans, studyHours: hours)
            // The summary's content is fixed when it's scheduled, so calendar freshness is judged now, not at the
            // future fire time (ADR 0015). `schedule.canOfferAvailability` judges it at the fire time.
            let fireDay = GoogleDay(fire, in: calendar.timeZone)
            let complete = !google.calendarProjection(on: fireDay).isEmpty
                && google.calendarAvailabilityIsComplete(on: fireDay, now: now)
            let starts = schedule.events.compactMap { occurrence -> Date? in
                guard case .timed(let start, _, _) = occurrence.event.timing else { return nil }
                return start
            }
            return MorningAgenda.make(fire: fire, calendar: calendar, eventStarts: starts, busy: schedule.busy,
                                      sessions: schedule.blocks.map(\.block.interval), hours: hours,
                                      availabilityComplete: complete)
        }
        let windows = TodaySchedule(now: now, calendar: calendar, google: google, plans: plans, studyHours: hours).windows
        let timer = state.timer
        let focusEnd: Date? = timer.phase == .running && timer.interval == .focus
            ? now.addingTimeInterval(TimeInterval(model.remainingSeconds)) : nil
        return NudgeInputs(now: now, calendar: calendar, settings: state.effectiveNudges, studyHours: hours, items: items,
                           morning: morning, studyWindows: windows, focusRunningUntil: focusEnd)
    }

    // MARK: Delivery and actions

    /// A nudge presented while Eave is frontmost counts as delivered at once.
    func presented(_ identifier: String) {
        guard identifier.hasPrefix(NudgeScheduler.prefix) else { return }
        Task {
            let log = await storage.log()
            if let entry = NudgeBookkeeping.presented(identifier, in: log, at: .now) { await storage.update([entry]) }
        }
    }

    func handle(action: String, identifier: String) async {
        let log = await storage.log()
        let entry = log.first { $0.identifier == identifier }
        if let entry = NudgeBookkeeping.presented(identifier, in: log, at: .now) { await storage.update([entry]) }
        let reference = entry?.references.count == 1 ? entry?.references.first : nil
        var subject = reference.flatMap(resolve)
        // An action can relaunch Eave before local state and provider caches restore; wait briefly for them.
        for _ in 0..<20 where subject == nil {
            guard let reference, !isRestored(for: reference) else { break }
            try? await Task.sleep(for: .milliseconds(500))
            subject = resolve(reference)
        }
        switch (action, subject) {
        case (NudgeCategory.startFocus, .task(let task)?) where model.canStartFocus:
            model.startFocus(task: task)
            openWorkspace?(.focus, nil)
        case (NudgeCategory.startFocus, .canvas(let item, let connection)?) where model.canStartFocus:
            model.startFocus(canvas: item, connection: connection)
            openWorkspace?(.focus, nil)
        case (NudgeCategory.markDone, .canvas(let item, let connection)?):
            model.setCanvasDone(true, uid: item.doneKey, connection: connection)
        case (_, .task(let task)?):
            openWorkspace?(.tasks, task.link)
        case (_, .canvas(let item, _)?):
            if item.openURL != nil { CanvasDueItems.openLink(item) } else { openWorkspace?(.today, nil) }
        case (NudgeCategory.markDone, nil):
            break
        default:
            openWorkspace?(.today, nil)
        }
        schedule()
    }

    private func isRestored(for reference: NudgeReference) -> Bool {
        guard model.hasRestoredLocalState else { return false }
        return switch reference.source {
        case .googleTask: google.status(.tasks).snapshot != nil
        case .canvas: canvas.snapshot != nil
        }
    }

    private func resolve(_ reference: NudgeReference) -> OpenWork.Subject? {
        switch reference.source {
        case .googleTask:
            return OpenWork.openTasks(google: google, writes: writes).first {
                $0.link.listID + "/" + $0.link.taskID == reference.itemID
            }.map { .task($0) }
        case .canvas:
            guard let connection = canvas.connectionID, connection.uuidString == reference.connection,
                  let item = canvas.snapshot?.items.first(where: { $0.uid == reference.itemID }) else { return nil }
            return .canvas(item, connection)
        }
    }

    // MARK: Settings

    func sendTest() async -> NotificationAuthorization? {
        guard !previewing else { return nil }
        return try? await scheduler.sendTest(now: .now)
    }

    func requestAuthorization() async {
        guard !previewing else { return }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        schedule()
    }
}

/// Store reads and writes off the main actor.
private actor NudgeStorage {
    private let store: LocalProductivityStore?

    init(store: LocalProductivityStore? = (try? LocalProductivityStore.defaultURL()).map(LocalProductivityStore.init(url:))) {
        self.store = store
    }

    func focusLogged() -> FocusLoggedItems { (try? store?.focusLogged()) ?? FocusLoggedItems() }
    func log() -> [NudgeLogEntry] { (try? store?.nudgeLog()) ?? [] }

    func update(_ entries: [NudgeLogEntry], pruneBefore: Date? = nil) {
        guard !entries.isEmpty || pruneBefore != nil else { return }
        try? store?.updateNudgeLog(entries, pruneBefore: pruneBefore)
    }
}
