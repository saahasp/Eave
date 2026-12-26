import EaveDomain
import SwiftUI

struct TodayView: View {
    let model: ProductivityModel
    let google: GoogleConnections
    let writes: GoogleWrites
    let reminders: AppleReminders
    let canvas: CanvasConnection
    let briefs: DailyBriefStore
    let open: (WorkspacePage) -> Void
    let openTask: (FocusTaskLink) -> Void
    let planTask: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    @State private var wide = false
    @State private var editor: CountdownEditorState?
    @State private var eventEditor: GoogleEditRequest?
    @State private var studyWindow: StudyWindow?
    @State private var message: String?
    @State private var dueFilter: DueSoonFilter?
    /// Focus history condensed for planning and the "No focus yet" ranking. nil until loaded (ADR 0014).
    @State private var effort: StudyEstimate?
    @State private var review: PlanReview?
    @AppStorage(DailyBriefSettings.enabledKey) private var briefEnabled = true
    @AppStorage(DailyBriefSettings.appleIntelligenceKey) private var briefUsesModel = true
    @AppStorage(ProductivityModel.focusGoalKey) private var goalMinutes = 0

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                TimelineView(.animation(minimumInterval: 15, paused: !visible)) { context in
                    dashboard(at: context.date) { id in
                        withAnimation(JMotion.standard(reduceMotion)) { proxy.scrollTo(id) }
                    }
                }
                .padding(.horizontal, JSpace.xl)
                .padding(.top, JSpace.m)
                .padding(.bottom, JSpace.xl)
                .frame(maxWidth: 1120)
                .frame(maxWidth: .infinity)
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 760 } action: { wide = $0 }
        .background(TodayWindowVisibility { visible = $0 })
        .sheet(item: $editor) { CountdownEditor(entry: $0, model: model) }
        .sheet(item: $eventEditor) { GoogleItemEditor(request: $0, writes: writes) }
        .sheet(item: $studyWindow) { window in
            DailyTaskPicker(title: "Plan a study session", tasks: openTasks, window: window) { task, minutes in
                await schedule(task, minutes: minutes, in: window)
            }
        }
    }

    private static let reviewAnchor = ["plan-review"]
    private var calendar: Calendar { Calendar.autoupdatingCurrent }
    private var tasks: [TaskOccurrence] { TaskOccurrence.from(google.visibleTaskLists) }
    private var openTasks: [TaskOccurrence] { OpenWork.openTasks(google: google, writes: writes) }

    private func reference(for task: TaskOccurrence) -> DailyPlan.TaskReference? {
        google.status(.tasks).connection.map { .init(connection: $0, link: task.link) }
    }

    private var currentPlans: [String: DailyPlan] { model.state.dailyPlans ?? [:] }

    private func dashboard(at now: Date, reveal: @escaping ([String]) -> Void) -> some View {
        let day = GoogleDay(now, in: calendar.timeZone)
        let schedule = TodaySchedule(now: now, calendar: calendar, google: google, plans: currentPlans,
                                     studyHours: model.state.effectiveStudyHours)
        let due = DueOccurrence.placed(google: google, reminders: reminders, canvas: canvas,
                                       preferences: model.state.effectiveCanvas, now: now, calendar: calendar)
        let work = openWork(now: now)
        let next = upNext(work, schedule: schedule, now: now)
        let showsStrip = google.ready && DueSoonEmptyState.hasSources(google: google, reminders: reminders, canvas: canvas)
        let outlook = showsStrip ? workloadOutlook(work, now: now) : nil
        let facts = briefEnabled ? briefFacts(work, schedule: schedule, outlook: outlook, now: now) : nil
        return VStack(alignment: .leading, spacing: JSpace.xl) {
            VStack(alignment: .leading, spacing: JSpace.m) {
                header(at: now, schedule: schedule, due: due, brief: facts)
                if showsStrip {
                    TodayWeekStrip(load: WeekLoad(due.map { ($0.deadline, $0.group) }, now: now, calendar: calendar),
                                   outlook: outlook, calendar: calendar, filter: $dueFilter) {
                        reveal(TodayDueWork.anchor)
                    }
                    if let outlook { outlookSummary(outlook) }
                }
            }
            if let error = model.storageError {
                StorageNotice(message: error, retry: model.retryStorage)
            }
            if let message { Label(message, systemImage: "info.circle").font(JFont.secondary).foregroundStyle(.secondary) }
            if let next { upNextRow(next, work: work, schedule: schedule, now: now) }
            if let review {
                PlanReviewCard(review: review, calendar: calendar, preferences: model.state.effectiveCanvas,
                               toggle: { id in self.review?.toggle(id) },
                               cancel: { closeReview() },
                               add: { await addReviewedBlocks() })
                    .id(Self.reviewAnchor)
            } else if canPlanDay(schedule) {
                planMyDayRow(schedule, work: work, now: now)
            }
            let layout = wide
                ? AnyLayout(HStackLayout(alignment: .top, spacing: JSpace.xxl))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: JSpace.xl))
            layout {
                VStack(alignment: .leading, spacing: JSpace.xl) {
                    TodayDueWork(day: day, now: now, model: model, google: google, writes: writes, reminders: reminders,
                                 canvas: canvas, filter: $dueFilter, open: open, openTask: openTask,
                                 planStudy: { planStudy($0, reveal: reveal) },
                                 focusTask: model.canStartFocus ? { model.startFocus(task: $0) } : nil, reveal: reveal)
                    GoogleSyncActivity(writes: writes)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: JSpace.xl) {
                    scheduleSection(schedule)
                    TodayFocusSection(model: model, open: open)
                    countdowns
                }
                .frame(width: wide ? 320 : nil)
                .frame(maxWidth: wide ? nil : .infinity, alignment: .leading)
            }
        }
        .onChange(of: day, initial: true) { _, today in
            model.refreshFocusToday()
            // A day filter from yesterday's strip no longer names a strip day.
            if case .day(let filtered)? = dueFilter, filtered < today { dueFilter = nil }
            // Proposals are for one day only.
            if let review, review.day != today { self.review = nil }
        }
        // Reload logged focus when the day changes or a focus interval ends.
        .task(id: EffortKey(day: day, focus: model.focusToday, restored: model.hasRestoredLocalState)) {
            await loadEffort(now: now)
        }
        // The model runs only when the facts change, never on the render path (ADR 0016).
        .task(id: briefUsesModel ? facts : nil) {
            guard let facts else { return }
            await briefs.generate(facts)
        }
    }

    // MARK: Header

    /// The greeting is a headline, so Up next's task title is the largest text on the page.
    private func header(at now: Date, schedule: TodaySchedule, due: [DueOccurrence], brief: DailyBrief.Facts?) -> some View {
        let hour = calendar.component(.hour, from: now)
        let greeting = hour < 12 ? "Good morning" : hour < 18 ? "Good afternoon" : "Good evening"
        let name = NSFullUserName().split(whereSeparator: \.isWhitespace).first.map(String.init)
        let next = schedule.next.flatMap { occurrence -> (title: String, start: Date)? in
            guard case .timed(let start, _, _) = occurrence.event.timing, calendar.isDate(start, inSameDayAs: now) else { return nil }
            return (occurrence.event.title.isEmpty ? "Next event" : occurrence.event.title, start)
        }
        let line = TodayBriefing.line(next: next, now: now, overdue: due.count { $0.group == .overdue },
                                      dueThisWeek: due.count { $0.group.isThisWeek }, focus: model.focusToday)
        return VStack(alignment: .leading, spacing: JSpace.xs) {
            Text(name.map { "\(greeting), \($0)." } ?? "\(greeting).")
                .font(JFont.headline).accessibilityAddTraits(.isHeader)
            Text(([now.formatted(.dateTime.weekday(.wide).month(.wide).day())] + (line.isEmpty ? [] : [line]))
                .joined(separator: " · "))
                .font(JFont.secondary).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let brief { briefText(brief) }
        }
    }

    // MARK: Daily brief

    /// The template at once, then the model's phrasing when it has been written and validated (ADR 0016).
    @ViewBuilder private func briefText(_ facts: DailyBrief.Facts) -> some View {
        let written = briefUsesModel ? briefs.text(for: facts) : nil
        if let text = written ?? DailyBrief.template(facts) {
            Text(text)
                .font(JFont.body)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, JSpace.xs)
                .contentTransition(reduceMotion ? .identity : .opacity)
                .animation(JMotion.slow(reduceMotion), value: text)
                .help(written == nil ? "Today’s brief, from your calendar, plan and due work"
                      : "Phrased on this Mac by Apple Intelligence from your calendar, plan and due work")
        }
    }

    /// Display-safe facts from what Today already computed. Free time only with complete calendar availability.
    private func briefFacts(_ work: [OpenWork.Entry], schedule: TodaySchedule, outlook: WorkloadOutlook?,
                            now: Date) -> DailyBrief.Facts {
        let blocks = schedule.blocks.map(\.block)
        let subjects = Dictionary(work.map { ($0.candidate.id, $0.subject) }, uniquingKeysWith: { first, _ in first })
        let ranked = UpNext.rank(work.map(\.candidate), zone: calendar.timeZone, now: now).prefix(DailyBrief.maximumItems)
        let items = ranked.compactMap { candidate -> DailyBrief.Source? in
            guard let deadline = candidate.deadline, let subject = subjects[candidate.id] else { return nil }
            let reference = planReference(subject)
            let planned = blocks.filter { $0.task == reference && $0.interval.end > now }
                .reduce(0) { $0 + Int($1.interval.duration / 60) }
            let course: String? = if case .canvas(let item, _) = subject { item.courseCode } else { nil }
            return .init(title: candidate.title, course: course, deadline: deadline, focusLogged: candidate.focusLogged,
                         plannedMinutes: planned)
        }
        let next = schedule.nextToday.flatMap { occurrence -> (title: String, start: Date)? in
            guard case .timed(let start, _, _) = occurrence.event.timing else { return nil }
            return (occurrence.event.title, start)
        }
        let free = schedule.canOfferAvailability ? Int(schedule.windows.reduce(0) { $0 + $1.duration } / 60) : nil
        return DailyBrief.Facts(now: now, calendar: calendar, freeMinutes: free, planned: blocks.map(\.interval),
                                next: next, focusedSeconds: model.focusToday?.focusedSeconds ?? 0,
                                goalMinutes: FocusAnalytics.goalRange.contains(goalMinutes) ? goalMinutes : nil,
                                items: items, shortfall: outlook?.shortfall,
                                tracksWork: google.ready && (!google.visibleTaskLists.isEmpty || canvas.snapshot != nil))
    }

    // MARK: Open work and logged focus

    /// Open work with logged-focus flags once history has loaded (ADR 0014).
    private func openWork(now: Date) -> [OpenWork.Entry] {
        let entries = OpenWork.entries(google: google, writes: writes, canvas: canvas,
                                       preferences: model.state.effectiveCanvas, now: now, calendar: calendar)
        guard let effort else { return entries }
        return entries.map { entry in
            var candidate = entry.candidate
            candidate.focusLogged = planReference(entry.subject).map { effort.focusedSeconds($0) > 0 }
            return OpenWork.Entry(candidate: candidate, subject: entry.subject)
        }
    }

    private struct EffortKey: Equatable {
        let day: GoogleDay
        let focus: FocusDaySummary?
        let restored: Bool
    }

    /// Effort estimates and logged focus come from the last 180 days of focus history.
    private func loadEffort(now: Date) async {
        guard model.hasRestoredLocalState,
              let start = calendar.date(byAdding: .day, value: -180, to: calendar.startOfDay(for: now)) else { return }
        guard let entries = await model.loadFocusHistory(endingIn: .init(start: start, end: now.addingTimeInterval(3600)))
        else { return }
        effort = StudyEstimate(entries)
    }

    /// The local plan reference for open work. Canvas references are read-only pointers (ADR 0014).
    private func planReference(_ subject: OpenWork.Subject) -> DailyPlan.TaskReference? {
        switch subject {
        case .task(let task): reference(for: task)
        case .canvas(let item, let connection): .init(connection: connection, canvasUID: item.uid, courseID: item.courseID)
        }
    }

    /// Open, dated work in Up next order as planner items. Canvas calendar events aren't work and are skipped.
    private func plannerItems(_ work: [OpenWork.Entry], now: Date, only id: String? = nil) -> [StudyPlanner.Item] {
        let subjects = Dictionary(work.map { ($0.candidate.id, $0.subject) }, uniquingKeysWith: { first, _ in first })
        let estimates = effort ?? StudyEstimate()
        return UpNext.rank(work.map(\.candidate), zone: calendar.timeZone, now: now).compactMap { candidate in
            guard id == nil || candidate.id == id, let deadline = candidate.deadline, let subject = subjects[candidate.id],
                  let reference = planReference(subject) else { return nil }
            let estimate: Int
            switch subject {
            case .task: estimate = estimates.estimate(courseCode: nil, courseID: nil).minutes
            case .canvas(let item, _):
                guard item.kind == .assignment else { return nil }
                estimate = estimates.estimate(courseCode: item.courseCode, courseID: item.courseID).minutes
            }
            return StudyPlanner.Item(id: candidate.id, reference: reference, title: candidate.title, deadline: deadline,
                                     estimateMinutes: estimate, focusedSeconds: estimates.focusedSeconds(reference))
        }
    }

    // MARK: Workload outlook

    /// Work due against free study time over the week strip. Free time only for days with complete calendar
    /// availability, so an unknown day shows no number (ADR 0014).
    private func workloadOutlook(_ work: [OpenWork.Entry], now: Date) -> WorkloadOutlook? {
        let items = plannerItems(work, now: now)
        guard !items.isEmpty else { return nil }
        let hours = model.state.effectiveStudyHours
        let today = calendar.startOfDay(for: now)
        var free: [GoogleDay: Int] = [:]
        for offset in 0..<WeekLoad.length {
            guard let date = calendar.date(byAdding: .day, value: offset, to: today),
                  let bounds = calendar.dateInterval(of: .day, for: date) else { continue }
            let civil = GoogleDay(date, in: calendar.timeZone)
            let projection = google.calendarProjection(on: civil)
            guard !projection.isEmpty, google.calendarAvailabilityIsComplete(on: civil, now: now) else { continue }
            let events = CalendarOccurrence.on(date, in: projection, calendar: calendar).map(\.event)
            let busy = DailyAvailability.busy(events: events, day: bounds, civilDay: civil)
            free[civil] = WorkloadOutlook.freeMinutes(on: date, now: now, calendar: calendar, hours: hours, busy: busy)
        }
        let outlook = WorkloadOutlook(work: items.map { ($0.deadline, $0.remainingMinutes) }, free: free, now: now,
                                      calendar: calendar)
        return outlook.isEmpty ? nil : outlook
    }

    @ViewBuilder private func outlookSummary(_ outlook: WorkloadOutlook) -> some View {
        if let shortfall = outlook.shortfall {
            Label(WorkloadOutlook.line(shortfall, calendar: calendar), systemImage: "hourglass")
                .font(JFont.secondary).foregroundStyle(JColor.attention)
                .help("Estimates are approximate: averages of your focus per course, or 1 hour per item")
                .accessibilityLabel(WorkloadOutlook.line(shortfall, calendar: calendar) + " Estimates are approximate.")
        }
    }

    // MARK: Up next

    private typealias UpNextSubject = OpenWork.Subject

    private struct UpNextChoice {
        let subject: UpNextSubject
        let candidate: UpNext.Candidate
        let block: DailyPlan.Block?
        let reason: UpNext.Reason
    }

    /// The same ranking feeds the row and any suggestion (ADR 0009, ADR 0014).
    private func upNext(_ work: [OpenWork.Entry], schedule: TodaySchedule, now: Date) -> UpNextChoice? {
        let subjects = Dictionary(work.map { ($0.candidate.id, $0.subject) }, uniquingKeysWith: { first, _ in first })
        let references = work.compactMap { entry in planReference(entry.subject).map { (entry.candidate.id, $0) } }
        let block = schedule.blocks.map(\.block).filter { $0.interval.end > now }
            .sorted { $0.interval.start < $1.interval.start }
            .first { block in references.contains { $0.1 == block.task } }
        let plannedID = block.flatMap { block in references.first { $0.1 == block.task }?.0 }
        guard let first = UpNext.rank(work.map(\.candidate), planned: plannedID, zone: calendar.timeZone, now: now).first,
              let subject = subjects[first.id] else { return nil }
        return UpNextChoice(subject: subject, candidate: first, block: first.id == plannedID ? block : nil,
                            reason: UpNext.reason(for: first, planned: plannedID))
    }

    /// The length Start focus uses: a planned block's remaining time, or one that fits before the next event.
    private func focusLength(_ choice: UpNextChoice, schedule: TodaySchedule, now: Date) -> FocusLength.Suggestion? {
        if let block = choice.block {
            let remaining = max(1, Int(ceil(block.interval.end.timeIntervalSince(max(now, block.interval.start)) / 60)))
            return .init(minutes: min(FocusSettings.minutesRange.upperBound, remaining), before: nil)
        }
        let next = schedule.nextToday.flatMap { occurrence -> (title: String, start: Date)? in
            guard case .timed(let start, _, _) = occurrence.event.timing else { return nil }
            return (occurrence.event.title, start)
        }
        return FocusLength.suggest(now: now, settingMinutes: model.state.settings.focusMinutes, next: next)
    }

    private func upNextRow(_ choice: UpNextChoice, work: [OpenWork.Entry], schedule: TodaySchedule, now: Date) -> some View {
        let preferences = model.state.effectiveCanvas
        let overdue = choice.candidate.group == .overdue
        let length = focusLength(choice, schedule: schedule, now: now)
        return VStack(alignment: .leading, spacing: JSpace.s) {
            Label("Up next", systemImage: "arrow.turn.down.right")
                .font(JFont.caption.weight(.semibold)).foregroundStyle(JColor.accent)
                .accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: JSpace.l) {
                    upNextInfo(choice, length: length, now: now, preferences: preferences, overdue: overdue)
                    Spacer(minLength: JSpace.m)
                    upNextActions(choice, length: length, work: work, now: now)
                }
                VStack(alignment: .leading, spacing: JSpace.m) {
                    upNextInfo(choice, length: length, now: now, preferences: preferences, overdue: overdue)
                    upNextActions(choice, length: length, work: work, now: now)
                }
            }
        }
        .jHighlight()
        .accessibilityElement(children: .contain)
        .contextMenu { upNextMenu(choice, length: length, work: work, now: now, includesFocus: true) }
        .accessibilityActions { upNextMenu(choice, length: length, work: work, now: now, includesFocus: true) }
        .transition(.opacity)
        .animation(JMotion.standard(reduceMotion), value: choice.candidate.id)
    }

    private func upNextInfo(_ choice: UpNextChoice, length: FocusLength.Suggestion?, now: Date,
                            preferences: CanvasPreferences, overdue: Bool) -> some View {
        VStack(alignment: .leading, spacing: JSpace.xs) {
            Text(choice.candidate.title).font(JFont.title).lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: JSpace.s) {
                switch choice.subject {
                case .task(let task): JChip.taskList(task.list.displayTitle)
                case .canvas(let item, _): JChip.course(item.courseCode, courseID: item.courseID, preferences: preferences)
                }
                Text(UpNext.explanation(for: choice.candidate, reason: choice.reason, block: choice.block?.interval,
                                        now: now, calendar: calendar))
                    .font(JFont.caption).foregroundStyle(overdue ? JColor.overdue : .secondary)
                    .lineLimit(2)
                    .help(choice.reason.summary)
                    .accessibilityHint(choice.reason.summary)
            }
            if let note = length?.note(calendar: calendar) {
                Label(note, systemImage: "clock")
                    .font(JFont.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// Start focus is the only prominent control. Everything else is in the trailing menu, the context menu and the
    /// accessibility actions.
    private func upNextActions(_ choice: UpNextChoice, length: FocusLength.Suggestion?, work: [OpenWork.Entry],
                               now: Date) -> some View {
        HStack(spacing: JSpace.s) {
            Button(length.map { "Start \($0.minutes) min focus" } ?? "Start focus", systemImage: "play.fill") {
                startFocus(choice, minutes: length?.minutes)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!model.canStartFocus)
            .help(model.canStartFocus ? "Start a linked focus session" : "A session is already running")
            Menu {
                upNextMenu(choice, length: length, work: work, now: now, includesFocus: false)
            } label: {
                Label("More actions", systemImage: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .labelStyle(.iconOnly)
            .fixedSize()
            .help("More actions")
            .accessibilityLabel("More actions for \(choice.candidate.title)")
        }
        .controlSize(.regular)
        .fixedSize()
    }

    @ViewBuilder private func upNextMenu(_ choice: UpNextChoice, length: FocusLength.Suggestion?, work: [OpenWork.Entry],
                                         now: Date, includesFocus: Bool) -> some View {
        if includesFocus {
            Button("Start Focus") { startFocus(choice, minutes: length?.minutes) }.disabled(!model.canStartFocus)
        }
        switch choice.subject {
        case .task(let task):
            Button("Open Task") { openTask(task.link) }
            Button("Complete") { complete(task) }.disabled(!writes.canComplete(task))
            Button("Plan Study Time") { planStudy(choice, work: work, now: now) }
        case .canvas(let item, let connection):
            Button(item.openURL != nil ? "Open in Canvas" : "Open Calendar") { openSubject(choice.subject) }
            Button("Mark Done") {
                withAnimation(JMotion.standard(reduceMotion)) {
                    model.setCanvasDone(true, uid: item.doneKey, connection: connection)
                }
            }
            Button("Plan Study Time") { planStudy(choice, work: work, now: now) }
        }
    }

    private func startFocus(_ choice: UpNextChoice, minutes: Int?) {
        switch choice.subject {
        case .task(let task):
            if let minutes, minutes != model.state.settings.focusMinutes || choice.block != nil {
                Task { _ = await model.startReviewedFocus(title: task.title, link: task.link, minutes: minutes) }
            } else {
                model.startFocus(task: task)
            }
        case .canvas(let item, let connection):
            let custom = minutes.flatMap { $0 != model.state.settings.focusMinutes || choice.block != nil ? $0 : nil }
            model.startFocus(canvas: item, connection: connection, minutes: custom)
        }
    }

    private func openSubject(_ subject: UpNextSubject) {
        switch subject {
        case .task(let task): openTask(task.link)
        case .canvas(let item, _):
            if item.openURL != nil { CanvasDueItems.openLink(item) } else { open(.calendar) }
        }
    }

    private func complete(_ task: TaskOccurrence) {
        guard writes.canComplete(task) else { return }
        Task {
            let queued = await writes.complete(task)
            message = queued ? nil : writes.message ?? "The task couldn’t be completed."
        }
    }

    // MARK: Plan my day

    private func canPlanDay(_ schedule: TodaySchedule) -> Bool {
        schedule.canOfferAvailability && !schedule.windows.isEmpty && model.hasRestoredLocalState
    }

    private func plannerInputs(_ work: [OpenWork.Entry], schedule: TodaySchedule, now: Date, only id: String? = nil,
                               plans: [String: DailyPlan]? = nil, studyHours: StudyHours? = nil) -> StudyPlanner.Inputs {
        .init(now: now, calendar: calendar, studyHours: studyHours ?? model.state.effectiveStudyHours,
              availabilityComplete: schedule.canOfferAvailability, busy: schedule.busy,
              existing: schedule.blocks.map(\.block), items: plannerItems(work, now: now, only: id))
    }

    private func planMyDayRow(_ schedule: TodaySchedule, work: [OpenWork.Entry], now: Date) -> some View {
        let minutes = Int(schedule.windows.reduce(0) { $0 + $1.duration } / 60)
        return HStack(spacing: JSpace.m) {
            Label("\(Self.duration(minutes)) free for study today", systemImage: "calendar.badge.clock")
                .font(JFont.secondary).foregroundStyle(.secondary)
            Spacer(minLength: JSpace.s)
            Button("Plan my day", systemImage: "wand.and.sparkles") { openReview(work, schedule: schedule, now: now) }
                .help("Propose study sessions for today’s free time")
                .accessibilityHint("Proposes study sessions for today’s free time. Nothing is saved until you add them.")
        }
        .padding(.horizontal, JSpace.s)
    }

    private func openReview(_ work: [OpenWork.Entry], schedule: TodaySchedule, now: Date, only id: String? = nil) {
        let proposals = StudyPlanner.propose(plannerInputs(work, schedule: schedule, now: now, only: id))
        let next = PlanReview(day: schedule.day, proposals: proposals, scoped: id != nil)
        withAnimation(JMotion.standard(reduceMotion)) { review = next }
        message = nil
        let count = proposals.count
        AccessibilityNotification.Announcement(count == 0 ? "No study sessions fit today"
            : count == 1 ? "1 study session proposed" : "\(count) study sessions proposed").post()
    }

    /// Plan Study Time on Up next: proposals for this item in today's free time, or the Calendar page otherwise.
    private func planStudy(_ choice: UpNextChoice, work: [OpenWork.Entry], now: Date) {
        let schedule = TodaySchedule(now: now, calendar: calendar, google: google, plans: currentPlans,
                                     studyHours: model.state.effectiveStudyHours)
        guard canPlanDay(schedule) else {
            planTask(choice.candidate.title)
            return
        }
        openReview(work, schedule: schedule, now: now, only: choice.candidate.id)
    }

    /// Plan Study Time on a Due Soon row: the same scoped review as Up next, or the Calendar page when today has no
    /// free window or the item can't be planned (reminders, Canvas events).
    private func planStudy(_ item: DueOccurrence, reveal: @escaping ([String]) -> Void) {
        let now = Date.now
        let id: String? = switch item.source {
        case .task(let task): OpenWork.taskID(task)
        case .canvas(let canvasItem, _): canvasItem.kind == .assignment ? "canvas:" + canvasItem.uid : nil
        case .reminder: nil
        }
        let schedule = TodaySchedule(now: now, calendar: calendar, google: google, plans: currentPlans,
                                     studyHours: model.state.effectiveStudyHours)
        let work = openWork(now: now)
        guard let id, canPlanDay(schedule), !plannerItems(work, now: now, only: id).isEmpty else {
            planTask(item.title)
            return
        }
        openReview(work, schedule: schedule, now: now, only: id)
        // After the review is laid out, so the scroll finds it.
        Task { reveal(Self.reviewAnchor) }
    }

    private func closeReview() {
        withAnimation(JMotion.standard(reduceMotion)) { review = nil }
    }

    /// Save the included proposals through the plan's own validation, against availability at save time.
    private func addReviewedBlocks() async {
        guard let review else { return }
        let chosen = review.proposals.filter { review.included.contains($0.id) }
        guard !chosen.isEmpty else { return }
        let counter = AddedCount()
        let saved = await model.editDailyPlan(day: review.day) { plan, allPlans, now, studyHours in
            counter.ran = true
            let schedule = TodaySchedule(now: now, calendar: calendar, google: google, plans: allPlans, studyHours: studyHours)
            let open = Set(openWork(now: now).compactMap { planReference($0.subject) })
            guard schedule.canOfferAvailability,
                  let hours = DailyAvailability.studyHours(at: now, calendar: calendar, hours: studyHours) else { return false }
            let busy = schedule.busy + schedule.blocks.map(\.block.interval)
            let earliest = Self.roundedMinute(now)
            for proposal in chosen where open.contains(proposal.reference) {
                // Minutes may have passed during review: a block that has started is trimmed to start now.
                let start = max(proposal.interval.start, earliest)
                guard proposal.interval.end.timeIntervalSince(start) >= TimeInterval(StudyPlanner.minimumBlockMinutes * 60)
                else { continue }
                let block = DailyPlan.Block(task: proposal.reference, interval: .init(start: start, end: proposal.interval.end))
                if plan.schedule(block, within: hours, busy: busy) { counter.value += 1 }
            }
            return counter.value > 0
        }
        let added = saved ? counter.value : 0
        if added == 0 {
            // Tell a rejected edit (nothing fits any more) from a new day and from a failed save.
            self.review?.failure = !counter.ran
                ? "It’s a new day, so these sessions weren’t added. Try Plan my day again."
                : counter.value == 0
                    ? "These sessions no longer fit. Your calendar or plan changed, so try Plan my day again."
                    : "Your plan couldn’t be saved. " + (model.storageError ?? "Try again.")
            AccessibilityNotification.Announcement("The sessions couldn’t be added").post()
            return
        }
        let text = added == chosen.count
            ? (added == 1 ? "Added 1 study session to today’s plan." : "Added \(added) study sessions to today’s plan.")
            : "Added \(added) of \(chosen.count) study sessions. The rest no longer fit."
        closeReview()
        message = text
        AccessibilityNotification.Announcement(text).post()
    }

    // MARK: Schedule

    private func scheduleSection(_ schedule: TodaySchedule) -> some View {
        let tasks = tasks
        let available = openTasks
        let timeline = schedule.timeline
        return VStack(alignment: .leading, spacing: JSpace.s) {
            JSectionHeader(title: "Schedule") {
                Button("Calendar") { open(.calendar) }.buttonStyle(.link)
            }
            if let summary = availabilitySummary(schedule) {
                Text(summary).font(JFont.caption).foregroundStyle(.secondary)
                    .lineLimit(nil).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !schedule.canOfferAvailability {
                let message = !google.ready ? "Loading calendars"
                    : schedule.covered ? "Study windows need fresh calendar coverage" : "Calendar availability is unavailable"
                Label(message, systemImage: "calendar.badge.exclamationmark")
                    .font(JFont.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(schedule.events.filter { if case .allDay = $0.event.timing { return true }; return false }) { event in
                    CalendarEventRow(occurrence: event, day: schedule.now, writes: writes, compact: true) { eventEditor = $0 }
                }
                if !timeline.earlier.isEmpty {
                    JDisclosure(title: "\(timeline.earlier.count) earlier") {
                        ForEach(timeline.earlier, id: \.id) { item in
                            timelineRow(.item(item, .none), schedule: schedule, window: nil, tasks: tasks, available: available)
                        }
                    }
                }
                ForEach(Array(timeline.rows.enumerated()), id: \.offset) { _, row in
                    timelineRow(row, schedule: schedule, window: timeline.currentWindow, tasks: tasks, available: available)
                }
                if timeline.nextID == nil {
                    laterNext(schedule)
                }
            }
        }
    }

    /// When nothing else starts today: the next commitment in synced days, or why there is none.
    @ViewBuilder private func laterNext(_ schedule: TodaySchedule) -> some View {
        if let occurrence = schedule.next, case .timed(let start, _, _) = occurrence.event.timing {
            let when = start.formatted(.dateTime.weekday(.abbreviated).hour().minute())
            HStack(spacing: JSpace.s) {
                Text("Next · \(when) · \(Self.title(occurrence))").font(JFont.caption).foregroundStyle(.secondary).lineLimit(2)
                if occurrence.event.blocksAvailability == false { ShowsAsFreeLabel() }
            }
            .padding(.vertical, JSpace.xs).padding(.horizontal, JSpace.s)
            .accessibilityElement(children: .combine)
        } else if schedule.active.isEmpty {
            Text(schedule.covered ? "No upcoming commitment in synced days" : "Waiting for calendar data")
                .font(JFont.caption).foregroundStyle(.secondary)
                .padding(.vertical, JSpace.xs).padding(.horizontal, JSpace.s)
        }
    }

    /// The single Now marker: "Now · 3:36 PM · free until 4:10 PM", with Plan when a study window starts now.
    private func nowMarker(_ schedule: TodaySchedule, freeUntil: Date?, window: ScheduleTimeline.Item?,
                           available: [TaskOccurrence]) -> some View {
        let text = "Now · \(Self.time(schedule.now))" + (freeUntil.map { " · free until \(Self.time($0))" } ?? "")
        return HStack(spacing: JSpace.s) {
            Label(text, systemImage: "circle.fill")
                .labelStyle(CalendarSourceLabelStyle(color: JColor.accent))
                .font(JFont.caption.weight(.semibold))
                .foregroundStyle(JColor.accent)
            Spacer(minLength: JSpace.xs)
            if let window {
                Button("Plan", systemImage: "plus") { studyWindow = .init(interval: window.interval, day: schedule.day) }
                    .controlSize(.small).disabled(available.isEmpty || !model.hasRestoredLocalState)
                    .accessibilityLabel("Plan work now, \(Self.duration(Int(window.interval.duration / 60))) open")
            }
        }
        .padding(.vertical, JSpace.xs).padding(.horizontal, JSpace.s)
        .background(alignment: .bottom) { Rectangle().fill(JColor.accent.opacity(0.35)).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }

    private func availabilitySummary(_ schedule: TodaySchedule) -> String? {
        guard schedule.canOfferAvailability else { return nil }
        // The same total as the Plan my day row and the brief: study windows, not every short gap.
        let minutes = Int(schedule.windows.reduce(0) { $0 + $1.duration } / 60)
        let through = model.state.effectiveStudyHours.end(on: schedule.now, calendar: calendar).map(Self.time) ?? "tonight"
        if let largest = schedule.windows.max(by: { $0.duration < $1.duration }) {
            return "\(Self.duration(minutes)) of study time through \(through) · longest \(Self.time(largest.start))–\(Self.time(largest.end))"
        }
        return minutes > 0 ? "\(Self.duration(minutes)) of study time through \(through) in short gaps" : "No study time open through \(through)"
    }

    @ViewBuilder
    private func timelineRow(_ row: ScheduleTimeline.Row, schedule: TodaySchedule, window: ScheduleTimeline.Item?,
                             tasks: [TaskOccurrence], available: [TaskOccurrence]) -> some View {
        switch row {
        case .now(let freeUntil):
            nowMarker(schedule, freeUntil: freeUntil, window: window, available: available)
        case .item(let item, let emphasis):
            let label: String? = switch emphasis {
            case .none: nil
            case .current(let remaining): "Now · \(TodayBriefing.shortDuration(remaining)) left"
            case .next(let startsIn): "Next · in \(TodayBriefing.shortDuration(startsIn))"
            }
            switch item.kind {
            case .event:
                if let event = schedule.event(for: item.id) {
                    let notes = [label, schedule.overlaps(event) ? "Overlap" : nil].compactMap { $0 }
                    CalendarEventRow(occurrence: event, day: schedule.now, writes: writes,
                                     emphasized: notes.isEmpty ? nil : notes.joined(separator: " · "),
                                     compact: true) { eventEditor = $0 }
                        .background(emphasis == .none ? Color.clear : JColor.accent.opacity(0.07), in: .rect(cornerRadius: JRadius.row))
                }
            case .window:
                windowRow(item.interval, schedule: schedule, available: available)
            case .session:
                if let entry = schedule.block(for: item.id) {
                    blockRow(entry.block, day: entry.day, label: label, schedule: schedule, tasks: tasks)
                }
            }
        }
    }

    private func windowRow(_ interval: DateInterval, schedule: TodaySchedule, available: [TaskOccurrence]) -> some View {
        let minutes = Int(interval.duration / 60)
        return HStack(spacing: JSpace.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Study window · \(Self.duration(minutes))").font(JFont.secondary.weight(.medium))
                Text("\(Self.time(interval.start))–\(Self.time(interval.end))")
                    .font(JFont.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: JSpace.xs)
            Button("Plan", systemImage: "plus") { studyWindow = .init(interval: interval, day: schedule.day) }
                .controlSize(.small).disabled(available.isEmpty || !model.hasRestoredLocalState)
                .accessibilityLabel("Plan work at \(Self.time(interval.start))")
        }
        .jRow()
    }

    private func blockRow(_ block: DailyPlan.Block, day: GoogleDay, label: String?, schedule: TodaySchedule,
                          tasks: [TaskOccurrence]) -> some View {
        let task = tasks.first { reference(for: $0) == block.task }
        let canvasItem = canvasItem(for: block.task)
        let title = task?.title ?? canvasItem?.item.displayTitle ?? "Planned task unavailable"
        let conflict = schedule.busy.contains { DailyAvailability.overlaps($0, block.interval) }
        return HStack(spacing: JSpace.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(JFont.secondary.weight(.medium))
                Text([label, "\(Self.time(block.interval.start))–\(Self.time(block.interval.end)) · Local plan"]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(JFont.caption).foregroundStyle(label == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(JColor.accent))
                if conflict {
                    Label("Overlaps a calendar event", systemImage: "exclamationmark.triangle")
                        .font(JFont.caption).foregroundStyle(JColor.attention)
                }
            }
            Spacer(minLength: JSpace.xs)
            Menu {
                if let task {
                    Button("Open task") { openTask(task.link) }
                    Button("Start linked focus") {
                        Task {
                            _ = await model.startReviewedFocus(title: task.title, link: task.link,
                                minutes: min(180, Int(block.interval.duration / 60)))
                        }
                    }.disabled(!model.canStartFocus || task.item.completed)
                } else if let canvasItem {
                    if canvasItem.item.openURL != nil {
                        Button("Open in Canvas") { CanvasDueItems.openLink(canvasItem.item) }
                    }
                    Button("Start linked focus") {
                        // Like a Google block: the block's remaining length, within the timer's limits.
                        let remaining = Int(ceil(block.interval.end.timeIntervalSince(max(.now, block.interval.start)) / 60))
                        let minutes = min(FocusSettings.minutesRange.upperBound, max(FocusSettings.minutesRange.lowerBound, remaining))
                        model.startFocus(canvas: canvasItem.item, connection: canvasItem.connection, minutes: minutes)
                    }
                    .disabled(!model.canStartFocus)
                }
                Button("Remove session") {
                    Task {
                        _ = await model.editDailyPlan(day: day, requireToday: false) { plan, _, _ in
                            plan.removeBlock(block.id)
                            return true
                        }
                    }
                }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Study session actions for \(title)")
        }
        .jRow()
    }

    /// The Canvas item a plan block points at, from the connected feed. Read-only (ADR 0014).
    private func canvasItem(for reference: DailyPlan.TaskReference) -> (item: CanvasItem, connection: UUID)? {
        guard let uid = reference.canvasUID, let connection = canvas.connectionID, connection == reference.connection,
              let item = canvas.snapshot?.items.first(where: { $0.uid == uid }) else { return nil }
        return (item, connection)
    }

    // MARK: Countdowns

    private var countdowns: some View {
        VStack(alignment: .leading, spacing: JSpace.xs) {
            JSectionHeader(title: "Countdowns") {
                Button("New countdown", systemImage: "plus") { editor = .init(countdown: nil) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .help("New countdown")
                Button("All") { open(.countdowns) }.buttonStyle(.link)
            }
            DeadlineList(model: model, ticks: visible, completion: .open, upcomingOnly: true, limit: 3) {
                editor = .init(countdown: $0)
            }
        }
    }

    private func schedule(_ task: TaskOccurrence, minutes: Int, in window: StudyWindow) async -> Bool {
        await model.editDailyPlan(day: window.day) { plan, allPlans, now, studyHours in
            let schedule = TodaySchedule(now: now, calendar: calendar, google: google, plans: allPlans,
                                         studyHours: studyHours)
            guard schedule.canOfferAvailability, let reference = reference(for: task),
                  openTasks.contains(where: { $0.link == task.link }),
                  let hours = DailyAvailability.studyHours(at: now, calendar: calendar, hours: studyHours)
            else { return false }
            let start = max(window.interval.start, Self.roundedMinute(now))
            let end = start.addingTimeInterval(TimeInterval(minutes * 60))
            guard end <= window.interval.end else { return false }
            return plan.schedule(.init(task: reference, interval: .init(start: start, end: end)),
                                 within: hours, busy: schedule.busy + schedule.blocks.map { $0.block.interval })
        }
    }

    private static func title(_ occurrence: CalendarOccurrence) -> String {
        occurrence.event.title.isEmpty ? "Untitled event" : occurrence.event.title
    }

    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
    static func roundedMinute(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: ceil(date.timeIntervalSinceReferenceDate / 60) * 60)
    }
    static func duration(_ minutes: Int) -> String {
        if minutes >= 1440 {
            let days = minutes / 1440
            let hours = minutes % 1440 / 60
            let label = "\(days) \(days == 1 ? "day" : "days")"
            return hours == 0 ? label : label + " \(hours) h"
        }
        let hours = minutes / 60
        let remainder = minutes % 60
        if hours == 0 { return "\(minutes) min" }
        return remainder == 0 ? "\(hours) h" : "\(hours) h \(remainder) min"
    }
}

extension GoogleConnections {
    var visibleTaskLists: [GoogleSnapshot.TaskList] {
        status(.tasks).snapshot?.taskLists.filter { reads(.tasks, $0.id) } ?? []
    }
}

// MARK: Week strip

/// Seven days of deadlines under the header, starting today, with the overdue count first when there is any.
/// Display only: choosing a day filters Due Soon to it, and choosing it again clears the filter. Counts are always
/// shown as numbers, so urgency color is never the only signal. With an outlook, each day also shows approximate
/// work due over free study time ("2/5 h"), and free time only when the day's calendar is complete (ADR 0014).
private struct TodayWeekStrip: View {
    let load: WeekLoad
    let outlook: WorkloadOutlook?
    let calendar: Calendar
    @Binding var filter: DueSoonFilter?
    let reveal: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: JSpace.xs) {
            if load.overdue > 0 {
                cell(filter: .overdue, top: "Late", middle: Text(Image(systemName: "exclamationmark.circle")),
                     count: load.overdue, color: JColor.overdue, today: false,
                     label: "Overdue, \(Self.count(load.overdue))", workload: outlook == nil ? nil : .placeholder)
            }
            ForEach(load.days) { day in
                let date = day.day.start(in: calendar) ?? .now
                let workload = outlook.flatMap { outlook in outlook.days.first { $0.day == day.day } }
                cell(filter: .day(day.day),
                     top: day.isToday ? "Today" : date.formatted(Self.style(.dateTime.weekday(.abbreviated), calendar)),
                     middle: Text(date.formatted(Self.style(.dateTime.day(), calendar))),
                     count: day.count, color: Self.color(day.urgency), today: day.isToday,
                     label: [day.isToday ? "Today" : nil,
                             date.formatted(Self.style(.dateTime.weekday(.wide).month(.wide).day(), calendar)),
                             Self.count(day.count), workload.flatMap(Self.spoken)].compactMap { $0 }.joined(separator: ", "),
                     workload: outlook == nil ? nil : workload.map(Workload.day) ?? .placeholder)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(outlook == nil ? "Deadlines this week" : "Deadlines and approximate workload this week")
        .help(outlook == nil ? "" : "Approximate work due / free study time. Free time shows only when the calendar is complete.")
    }

    private enum Workload {
        case placeholder
        case day(WorkloadOutlook.Day)
    }

    private func cell(filter value: DueSoonFilter, top: String, middle: Text, count: Int, color: Color, today: Bool,
                      label: String, workload: Workload? = nil) -> some View {
        let selected = filter == value
        return Button {
            withAnimation(JMotion.standard(reduceMotion)) { filter = selected ? nil : value }
            if !selected { reveal() }
        } label: {
            VStack(spacing: 2) {
                Text(top)
                    .font(JFont.caption.weight(today ? .semibold : .regular))
                    .foregroundStyle(today ? AnyShapeStyle(JColor.accent) : AnyShapeStyle(.secondary))
                    .lineLimit(1).minimumScaleFactor(0.8)
                middle.font(JFont.secondary.weight(today ? .semibold : .medium)).monospacedDigit()
                    .foregroundStyle(today ? AnyShapeStyle(JColor.accent) : AnyShapeStyle(.primary))
                Text(count > 0 ? "\(count)" : "–")
                    .font(JFont.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(count > 0 ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                    .frame(minWidth: 22)
                    .padding(.vertical, 1)
                    .background(count > 0 ? color.opacity(0.22) : .clear, in: .capsule)
                if let workload { workloadText(workload) }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, JSpace.xs)
            // Only the selected cell gets a fill. Today is marked by its accent text, not a bordered tile.
            .background(selected ? JColor.accent.opacity(0.14) : .clear, in: .rect(cornerRadius: JRadius.row))
            .contentShape(.rect(cornerRadius: JRadius.row))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(selected ? "Shows all due items" : "Shows only these items in Due Soon")
        .help(selected ? "Show all due items" : label)
    }

    @ViewBuilder private func workloadText(_ workload: Workload) -> some View {
        switch workload {
        case .placeholder:
            Text(" ").font(JFont.caption).accessibilityHidden(true)
        case .day(let day):
            Text(Self.compact(day))
                .font(JFont.caption.monospacedDigit())
                .foregroundStyle(day.freeMinutes.map { day.workMinutes > $0 } == true
                                 ? AnyShapeStyle(JColor.attention) : AnyShapeStyle(.secondary))
                .lineLimit(1).minimumScaleFactor(0.7)
                .help(Self.spoken(day).map { "Approximately " + $0.replacingOccurrences(of: " (estimate)", with: "") } ?? "")
                .accessibilityHidden(true)
        }
    }

    /// "2 of 5 h" (estimated work of free time), "2 h" when free time is unknown, "5 h free" with nothing due, and
    /// "1 h, 0 free" when no time is open.
    private static func compact(_ day: WorkloadOutlook.Day) -> String {
        let work = hours(day.workMinutes)
        guard let free = day.freeMinutes else { return day.workMinutes > 0 ? work + " h" : "–" }
        guard day.workMinutes > 0 else { return free > 0 ? "\(hours(free)) h free" : "–" }
        return free > 0 ? "\(work) of \(hours(free)) h" : "\(work) h, 0 free"
    }

    private static func hours(_ minutes: Int) -> String {
        let halves = Int((Double(minutes) / 30).rounded())
        if minutes > 0, halves == 0 { return "½" }
        return halves % 2 == 0 ? "\(halves / 2)" : "\(halves / 2).5"
    }

    private static func spoken(_ day: WorkloadOutlook.Day) -> String? {
        var parts: [String] = []
        if day.workMinutes > 0 { parts.append("about \(WorkloadOutlook.hoursText(day.workMinutes)) of work due") }
        if let free = day.freeMinutes { parts.append("\(WorkloadOutlook.hoursText(free)) free") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ") + " (estimate)"
    }

    private static func count(_ count: Int) -> String {
        count == 0 ? "nothing due" : count == 1 ? "1 due" : "\(count) due"
    }

    private static func style(_ style: Date.FormatStyle, _ calendar: Calendar) -> Date.FormatStyle {
        var style = style
        style.timeZone = calendar.timeZone
        return style
    }

    /// Today attention orange, tomorrow or a heavy day caution yellow, later days the accent. Overdue uses
    /// ``JColor/overdue`` on its own cell.
    private static func color(_ urgency: WeekLoad.Urgency) -> Color {
        switch urgency {
        case .urgent: JColor.attention
        case .soon: JColor.caution
        case .light: JColor.accent
        case .none: .clear
        }
    }
}

private struct StudyWindow: Identifiable {
    let interval: DateInterval
    let day: GoogleDay
    var id: Date { interval.start }
}

@MainActor
struct TodaySchedule {
    let now: Date
    let day: GoogleDay
    let covered: Bool
    let canOfferAvailability: Bool
    let events: [CalendarOccurrence]
    let active: [CalendarOccurrence]
    let next: CalendarOccurrence?
    let busy: [DateInterval]
    let gaps: [DateInterval]
    let windows: [DateInterval]
    let blocks: [(block: DailyPlan.Block, day: GoogleDay)]

    init(now: Date, calendar: Calendar, google: GoogleConnections, plans: [String: DailyPlan], studyHours: StudyHours) {
        self.now = now
        let day = GoogleDay(now, in: calendar.timeZone)
        self.day = day
        let bounds = calendar.dateInterval(of: .day, for: now) ?? .init(start: now, duration: 0)
        let projection = google.calendarProjection(on: day)
        covered = google.hasCalendarCoverage(on: day)
        let canOffer = !projection.isEmpty && google.calendarAvailabilityIsComplete(on: day, now: now)
        canOfferAvailability = canOffer
        let events = CalendarOccurrence.on(now, in: projection, calendar: calendar)
        self.events = events
        active = events.filter {
            if case .timed(let from, let to, _) = $0.event.timing { return from <= now && now < to }
            return false
        }
        var next: CalendarOccurrence?
        for offset in 0...7 {
            guard let date = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
            let items = offset == 0 ? events : CalendarOccurrence.on(date, in: google.calendarProjection(
                on: GoogleDay(date, in: calendar.timeZone)), calendar: calendar)
            next = items.first {
                if case .timed(let from, _, _) = $0.event.timing { return now < from }
                return false
            }
            if next != nil { break }
        }
        self.next = next
        let busy = DailyAvailability.busy(events: events.map(\.event), day: bounds, civilDay: day)
        self.busy = busy
        let blocks = StudyOverlay.sessions(plans: plans, in: bounds).map { (block: $0.block, day: $0.planDay) }
        self.blocks = blocks
        let gaps = StudyOverlay.openGaps(on: now, now: now, calendar: calendar, availabilityComplete: canOffer,
                                         hours: studyHours, busy: busy, sessions: blocks.map(\.block.interval))
        self.gaps = gaps
        windows = StudyOverlay.windows(from: gaps)
    }

    /// The next event when it starts today.
    var nextToday: CalendarOccurrence? {
        guard let next, case .timed(let start, _, _) = next.event.timing,
              Calendar.autoupdatingCurrent.isDate(start, inSameDayAs: now) else { return nil }
        return next
    }

    /// One merged timeline: earlier items collapse, one Now marker, current and next marked in place (2.3.1).
    var timeline: ScheduleTimeline.Layout {
        var items = events.compactMap { event -> ScheduleTimeline.Item? in
            guard case .timed(let start, let end, _) = event.event.timing else { return nil }
            return .init(id: ["event"] + event.id, kind: .event(free: event.event.blocksAvailability == false),
                         interval: .init(start: start, end: max(start, end)))
        }
        items += blocks.map { .init(id: ["block", $0.block.id.uuidString], kind: .session, interval: $0.block.interval) }
        items += windows.enumerated().map { .init(id: ["gap", String($0.offset)], kind: .window, interval: $0.element) }
        return ScheduleTimeline.layout(items: items, now: now, nextEventID: nextToday.map { ["event"] + $0.id },
                                       freeUntil: DailyAvailability.freeUntil(at: now, gaps: gaps, events: events.map(\.event)))
    }

    func event(for id: [String]) -> CalendarOccurrence? {
        guard id.first == "event" else { return nil }
        return events.first { ["event"] + $0.id == id }
    }

    func block(for id: [String]) -> (block: DailyPlan.Block, day: GoogleDay)? {
        guard id.first == "block" else { return nil }
        return blocks.first { $0.block.id.uuidString == id.last }
    }

    func overlaps(_ occurrence: CalendarOccurrence) -> Bool {
        guard occurrence.event.blocksAvailability != false,
              case .timed(let start, let end, _) = occurrence.event.timing, end > start else { return false }
        let interval = DateInterval(start: start, end: end)
        return events.contains { other in
            guard other.id != occurrence.id, other.event.blocksAvailability != false else { return false }
            switch other.event.timing {
            case .allDay: return true
            case .timed(let from, let to, _):
                return from < to && DailyAvailability.overlaps(interval, .init(start: from, end: to))
            }
        } || blocks.contains { DailyAvailability.overlaps(interval, $0.block.interval) }
    }
}

private struct DailyTaskPicker: View {
    let title: String
    let tasks: [TaskOccurrence]
    var window: StudyWindow?
    let save: (TaskOccurrence, Int) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var selection: FocusTaskLink?
    @State private var minutes = 25
    @State private var saving = false
    @State private var failed = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        let maxMinutes = window.map { min(180, Int($0.interval.duration / 60)) } ?? 25
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if let window {
                Text("\(TodayView.time(window.interval.start))–\(TodayView.time(window.interval.end)) · Saved to your daily plan")
                    .foregroundStyle(.secondary).font(.callout)
            }
            TextField("Find a task", text: $search).focused($searchFocused)
            List(selection: $selection) {
                ForEach(tasks.filter { search.isEmpty || $0.title.localizedStandardContains(search)
                    || $0.list.displayTitle.localizedStandardContains(search) }) { task in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(task.title)
                        Text(task.list.displayTitle).font(.caption).foregroundStyle(.secondary)
                    }.tag(task.link)
                }
            }.frame(height: 220)
            if window != nil {
                Stepper("\(minutes) minutes", value: $minutes, in: 15...maxMinutes)
            }
            if failed {
                Text("The selection couldn’t be saved. Close this sheet and check the updated task list or availability.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button(window == nil ? "Add Priority" : "Plan Session") {
                    guard let task = tasks.first(where: { $0.link == selection }), !saving else { return }
                    saving = true
                    Task {
                        if await save(task, minutes) { dismiss() }
                        else { failed = true }
                        saving = false
                    }
                }.keyboardShortcut(.defaultAction).disabled(selection == nil || saving)
            }
        }.padding(20).frame(width: 395)
            .onAppear {
                minutes = min(minutes, maxMinutes)
                searchFocused = true
            }
    }
}


/// The app accent. Kept for the command bar, which is not restyled in 2.2.1.
func dailyAccent(for scheme: ColorScheme) -> Color { JColor.accent }

// MARK: Plan my day review

/// Proposed study sessions awaiting review. Nothing is saved until Add to plan (ADR 0014).
private struct PlanReview: Equatable {
    let day: GoogleDay
    let proposals: [StudyPlanner.Proposal]
    /// Planning a single item from Up next.
    let scoped: Bool
    var included: Set<String>
    var failure: String?

    init(day: GoogleDay, proposals: [StudyPlanner.Proposal], scoped: Bool) {
        self.day = day
        self.proposals = proposals
        self.scoped = scoped
        included = Set(proposals.map(\.id))
    }

    mutating func toggle(_ id: String) {
        if included.contains(id) { included.remove(id) } else { included.insert(id) }
        failure = nil
    }
}

/// Counts blocks accepted inside the plan edit.
private final class AddedCount {
    var value = 0
    /// Whether the edit ran at all: it doesn't once the plan's day is no longer today.
    var ran = false
}

/// The inline review: one include toggle per proposal, then Add to plan or Cancel (Escape).
private struct PlanReviewCard: View {
    let review: PlanReview
    let calendar: Calendar
    let preferences: CanvasPreferences
    let toggle: (String) -> Void
    let cancel: () -> Void
    let add: () async -> Void

    @State private var saving = false
    @FocusState private var focused: String?

    var body: some View {
        VStack(alignment: .leading, spacing: JSpace.s) {
            JSectionHeader(title: review.scoped ? "Plan study time" : "Plan my day", symbol: "wand.and.sparkles") {
                Text("Approximate").font(JFont.caption).foregroundStyle(.secondary)
                    .help("Lengths are estimates from your focus history per course, or 1 hour per item")
            }
            if review.proposals.isEmpty {
                Text(review.scoped
                     ? "No free window today fits a 25-minute session before this is due."
                     : "Nothing to propose: no open work with a deadline fits today’s free time.")
                    .font(JFont.secondary).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Sessions are saved to your local plan only, never to Google Calendar or Canvas.")
                    .font(JFont.caption).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(review.proposals) { proposal in row(proposal) }
                }
            }
            if let failure = review.failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(JFont.caption).foregroundStyle(JColor.attention)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: JSpace.s) {
                Spacer()
                Button(review.proposals.isEmpty ? "Close" : "Cancel") { cancel() }.disabled(saving)
                if !review.proposals.isEmpty {
                    Button(addTitle) {
                        saving = true
                        Task {
                            await add()
                            saving = false
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(JColor.accent)
                    .disabled(review.included.isEmpty || saving)
                }
            }
        }
        .jHighlight()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(review.scoped ? "Plan study time" : "Plan my day")
        .onExitCommand { if !saving { cancel() } }
        .onAppear { focused = review.proposals.first?.id }
    }

    private var addTitle: String {
        let count = review.included.count
        return count <= 1 ? "Add to plan" : "Add \(count) to plan"
    }

    private func row(_ proposal: StudyPlanner.Proposal) -> some View {
        let included = review.included.contains(proposal.id)
        let time = "\(TodayView.time(proposal.interval.start))–\(TodayView.time(proposal.interval.end))"
        return Toggle(isOn: Binding(get: { included }, set: { _ in toggle(proposal.id) })) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: JSpace.s) {
                    Text(time).font(JFont.secondary.weight(.medium)).monospacedDigit()
                    Text("· \(proposal.minutes) min").font(JFont.caption).foregroundStyle(.secondary)
                }
                Text(proposal.title).font(JFont.secondary).lineLimit(2)
                Text(proposal.reason).font(JFont.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .toggleStyle(.checkbox)
        .focused($focused, equals: proposal.id)
        .jRow()
        .accessibilityLabel("\(proposal.title), \(time), \(proposal.minutes) minutes")
        .accessibilityValue(included ? "Included" : "Not included")
        .accessibilityHint(proposal.reason)
    }
}
