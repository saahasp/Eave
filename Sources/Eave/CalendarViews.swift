import EaveDomain
import SwiftUI

struct CalendarRoute: Equatable {
    let date: Date
    var studyTitle: String? = nil
    var suggestedSlot: DateInterval? = nil
    var availabilityIncomplete = false
}

private enum CalendarMode: String, CaseIterable {
    case day = "Day", week = "Week", month = "Month", agenda = "Agenda"

    var component: Calendar.Component {
        switch self {
        case .day: .day
        case .week, .agenda: .weekOfYear
        case .month: .month
        }
    }

    var command: CalendarKeyCommand {
        switch self {
        case .day: .day
        case .week: .week
        case .month: .month
        case .agenda: .agenda
        }
    }
}

extension CalendarKeyCommand {
    var shortcut: KeyboardShortcut {
        let key: KeyEquivalent = switch binding.key {
        case "←": .leftArrow
        case "→": .rightArrow
        default: KeyEquivalent(Character(binding.key))
        }
        var modifiers: EventModifiers = []
        if binding.modifiers.contains(.command) { modifiers.insert(.command) }
        if binding.modifiers.contains(.control) { modifiers.insert(.control) }
        if binding.modifiers.contains(.option) { modifiers.insert(.option) }
        if binding.modifiers.contains(.shift) { modifiers.insert(.shift) }
        return KeyboardShortcut(key, modifiers: modifiers)
    }

    /// The shortcut as shown in help text, for example "⌃⌘2".
    var symbol: String {
        let order: [(Modifier, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return order.filter { binding.modifiers.contains($0.0) }.map(\.1).joined() + binding.key.uppercased()
    }
}

/// The Calendar page: no card, one header row, and the calendar filling the content area like Today (2.3.1).
struct CalendarPage: View {
    let model: ProductivityModel
    let google: GoogleConnections
    let writes: GoogleWrites
    let reminders: AppleReminders
    let canvas: CanvasConnection
    let route: CalendarRoute?
    let open: (WorkspacePage) -> Void
    let openTask: (FocusTaskLink) -> Void
    @State private var editor: GoogleEditRequest?

    var body: some View {
        let status = google.status(.calendar)
        let statusInToolbar = status.connected && !status.requiresConsent && status.message == nil
        let accounts = google.calendarAccounts.filter { $0.status(.calendar).connected && !$0.hidden }
        VStack(alignment: .leading, spacing: JSpace.m) {
            GoogleSyncActivity(writes: writes, source: .calendar)
            if !statusInToolbar {
                HStack {
                    GoogleStatusLine(status: status)
                    Spacer()
                    if !(status.connected && !status.requiresConsent), google.ready {
                        SettingsLink { Text("Open Settings") }
                    }
                }
            }
            ForEach(accounts) { account in
                HStack {
                    Text(account.accountName).font(JFont.caption.weight(.medium))
                    GoogleStatusLine(status: account.status(.calendar))
                    Spacer()
                    Button("Refresh", systemImage: "arrow.clockwise") { account.refresh(.calendar) }
                        .labelStyle(.iconOnly).help("Refresh \(account.accountName)")
                        .disabled(account.status(.calendar).busy || account.status(.calendar).requiresConsent)
                }
            }
            CalendarWorkspace(google: google, status: status, calendars: google.displayedCalendars, writes: writes,
                              tasks: google.status(.tasks).snapshot?.taskLists.filter { google.reads(.tasks, $0.id) } ?? [],
                              reminders: reminders, model: model, canvas: canvas, route: route, open: open,
                              openTask: openTask) { editor = $0 }
        }
        .padding(.horizontal, JSpace.xl)
        .padding(.top, JSpace.m)
        .padding(.bottom, JSpace.l)
        .frame(maxWidth: 1120, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .navigationTitle(WorkspacePage.calendar.rawValue)
        .sheet(item: $editor) { GoogleItemEditor(request: $0, writes: writes) }
    }
}

/// A local study session shown on the calendar. Never written to Google Calendar.
struct CalendarSession: Identifiable {
    let session: StudyOverlay.Session
    let task: TaskOccurrence?
    /// The Canvas item a block points at, resolved through the connected feed. Read-only (ADR 0014).
    var canvas: (item: CanvasItem, connection: UUID)? = nil
    var id: UUID { session.block.id }
    var interval: DateInterval { session.block.interval }
    var title: String { task?.title ?? canvas?.item.displayTitle ?? "Planned task unavailable" }
}

/// A deadline in the calendar's Due band: Google Tasks, Reminders and Canvas.
struct CalendarDeadline: Identifiable {
    let entry: CalendarDeadlineEntry
    var canvasItem: CanvasItem? = nil
    var id: [String] { entry.id }

    var page: WorkspacePage {
        switch entry.source {
        case .googleTask: .tasks
        case .reminder: .reminders
        case .canvas: .today
        }
    }

    var symbol: String {
        switch entry.source {
        case .googleTask: WorkspacePage.tasks.symbol
        case .reminder: WorkspacePage.reminders.symbol
        case .canvas: "graduationcap"
        }
    }

    func color(_ preferences: CanvasPreferences) -> Color {
        switch entry.source {
        case .googleTask: JColor.googleTasks
        case .reminder: JColor.reminders
        case .canvas(let code, let id): code.map { JColor.course(CanvasCourse(code: $0, id: id).key) } ?? JColor.canvas
        }
    }

    func sourceLabel(_ preferences: CanvasPreferences) -> String {
        switch entry.source {
        case .googleTask(let list): "Google Tasks · \(list)"
        case .reminder(let list): "Reminders · \(list)"
        case .canvas(let code, let id): code.flatMap { preferences.courseLabel(for: $0, courseID: id) } ?? "Canvas"
        }
    }
}

struct CalendarWorkspace: View {
    let google: GoogleConnections
    let status: GoogleConnections.Status
    let calendars: [GoogleSnapshot.CalendarList]
    let writes: GoogleWrites
    let tasks: [GoogleSnapshot.TaskList]
    let reminders: AppleReminders
    let model: ProductivityModel
    let canvas: CanvasConnection
    let route: CalendarRoute?
    let open: (WorkspacePage) -> Void
    let openTask: (FocusTaskLink) -> Void
    let edit: (GoogleEditRequest) -> Void
    @AppStorage("workspace.calendar.mode") private var mode: CalendarMode = .week
    @AppStorage("workspace.calendar.showStudy") private var showStudy = true
    @AppStorage("workspace.calendar.showDeadlines") private var showDeadlines = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected = Date()
    @State private var direction = 1
    @State private var hiddenCalendars: Set<[String]> = []
    @State private var choosingDate = false
    @State private var draftSlot: Date?
    @State private var inspection: CalendarOccurrence?
    @State private var sessionInspection: CalendarSession?
    @State private var editAfterInspection: CalendarOccurrence?
    @State private var studyTitle: String?
    @State private var suggestedSlot: DateInterval?

    private var calendar: Calendar { .autoupdatingCurrent }
    private var visible: [GoogleSnapshot.CalendarList] { calendars.filter { !hiddenCalendars.contains($0.displayKey) } }
    private var destinations: [GoogleSnapshot.CalendarList] { visible.filter { $0.displayAccount == nil && writes.canEditCalendar($0) } }
    private var preferences: CanvasPreferences { model.state.effectiveCanvas }

    var body: some View {
        let days = displayedDays
        let deadlines = showDeadlines ? deadlineIndex(now: .now) : [:]
        let sessions = showStudy ? sessionContext() : nil
        VStack(alignment: .leading, spacing: JSpace.m) {
            header(days)
            if let studyTitle { studyBanner(studyTitle) }
            if let message = coverageMessage(days) {
                Label(message, systemImage: "calendar.badge.exclamationmark")
                    .font(JFont.secondary).foregroundStyle(.secondary)
            }
            Group {
                switch mode {
                case .month:
                    agendaList([selected], deadlines: deadlines, sessions: sessions) { monthGrid }
                case .agenda:
                    agendaList(days, deadlines: deadlines, sessions: sessions) { EmptyView() }
                case .day, .week:
                    CalendarTimeline(days: days.map { day($0, deadlines: deadlines, sessions: sessions) }, calendar: calendar,
                                     selected: selected, studyStartHour: model.state.effectiveStudyHours.startMinute / 60,
                                     preferences: preferences,
                                     select: { date in selected = date; mode = .day },
                                     editable: editable, inspect: { inspection = $0 }, inspectSession: { sessionInspection = $0 },
                                     create: destinations.isEmpty ? nil : { draftSlot = $0 },
                                     propose: propose, openDeadline: openDeadline,
                                     windows: showStudy ? openWindows : { _ in [] })
                }
            }
            .id(periodKey)
            .transition(reduceMotion ? .identity : .asymmetric(
                insertion: .offset(x: CGFloat(direction) * 24).combined(with: .opacity), removal: .opacity))
            .id(mode)
            .transition(.opacity)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .animation(JMotion.standard(reduceMotion), value: mode)
        .focusedSceneValue(\.calendarCommands, CalendarCommandActions(title: mode.rawValue, mode: mode.command, perform: perform))
        .onChange(of: route, initial: true) { _, route in
            studyTitle = route?.studyTitle
            suggestedSlot = route?.suggestedSlot
            guard let route else { return }
            selected = route.date
            mode = route.studyTitle == nil ? mode : .day
        }
        .sheet(item: $inspection, onDismiss: {
            if let occurrence = editAfterInspection {
                editAfterInspection = nil
                editEvent(occurrence)
            }
        }) { occurrence in
            CalendarInspection(occurrence: occurrence, editable: editable(occurrence)) {
                editAfterInspection = occurrence
                inspection = nil
            }
        }
        .sheet(item: $sessionInspection) { session in
            CalendarSessionInspection(session: session, model: model, openTask: openTask)
        }
        .confirmationDialog("Choose a calendar", isPresented: Binding(
            get: { draftSlot != nil && destinations.count > 1 }, set: { if !$0 { draftSlot = nil } }
        ), titleVisibility: .visible, presenting: draftSlot) { slot in
            ForEach(destinations) { destination in
                Button(destination.title) { create(in: destination, at: slot, exactTime: true) }
            }
        }
        .onChange(of: draftSlot) { _, slot in
            if let slot, destinations.count == 1, let destination = destinations.first {
                draftSlot = nil
                create(in: destination, at: slot, exactTime: true)
            }
        }
    }

    // MARK: Header

    /// One row: navigation and title, then the view picker, filter and New Event. Wraps to two or three rows.
    private func header(_ days: [Date]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: JSpace.m) {
                dateNavigation(days)
                Spacer(minLength: JSpace.m)
                modePicker
                filterMenu
                newEvent
            }
            VStack(alignment: .leading, spacing: JSpace.s) {
                dateNavigation(days)
                HStack(spacing: JSpace.m) {
                    modePicker
                    Spacer(minLength: JSpace.s)
                    filterMenu
                    newEvent
                }
            }
            VStack(alignment: .leading, spacing: JSpace.s) {
                dateNavigation(days)
                modePicker
                HStack(spacing: JSpace.m) { filterMenu; newEvent }
            }
        }
    }

    private var modePicker: some View {
        Picker("Calendar view", selection: $mode) {
            ForEach(CalendarMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .accessibilityLabel("Calendar view")
        .help("Day \(CalendarKeyCommand.day.symbol), Week \(CalendarKeyCommand.week.symbol), Month \(CalendarKeyCommand.month.symbol), Agenda \(CalendarKeyCommand.agenda.symbol)")
    }

    private func dateNavigation(_ days: [Date]) -> some View {
        HStack(spacing: JSpace.s) {
            HStack(spacing: JSpace.xs) {
                Button { move(-1) } label: { Image(systemName: "chevron.backward") }
                    .accessibilityLabel("Previous \(mode.noun)")
                    .help("Previous \(mode.noun) \(CalendarKeyCommand.previous.symbol)")
                Button { move(1) } label: { Image(systemName: "chevron.forward") }
                    .accessibilityLabel("Next \(mode.noun)")
                    .help("Next \(mode.noun) \(CalendarKeyCommand.next.symbol)")
            }
            Button("Today") { navigate(to: .now) }
                .help("Go to today \(CalendarKeyCommand.today.symbol)")
            Button { choosingDate.toggle() } label: {
                Text(periodTitle(days)).font(JFont.title).lineLimit(1).fixedSize()
            }
            .buttonStyle(.plain)
            .help("Jump to a date")
            .accessibilityLabel("\(periodTitle(days)), jump to a date")
            .popover(isPresented: $choosingDate) {
                DatePicker("Jump to date", selection: Binding(get: { selected }, set: { navigate(to: $0); choosingDate = false }),
                           displayedComponents: .date)
                    .datePickerStyle(.graphical).labelsHidden().padding(JSpace.m)
            }
        }
        .fixedSize()
    }

    private var filterMenu: some View {
        Menu {
            Toggle("Show study time", isOn: $showStudy)
            Toggle("Show deadlines", isOn: $showDeadlines)
            if !calendars.isEmpty {
                Divider()
                Button("Show All Calendars") { hiddenCalendars.removeAll() }
                ForEach(google.visibleCalendarAccounts) { account in
                    Section(account.accountName) {
                        ForEach(calendars.filter { $0.displayAccount == account.id }, id: \.displayKey) { collection in
                            Toggle(collection.title, isOn: Binding(
                                get: { !hiddenCalendars.contains(collection.displayKey) },
                                set: {
                                    if $0 { hiddenCalendars.remove(collection.displayKey) }
                                    else { hiddenCalendars.insert(collection.displayKey) }
                                }
                            ))
                        }
                    }
                }
            }
        } label: {
            Label(visible.count == calendars.count ? "Calendars" : "\(visible.count) Calendars", systemImage: "line.3.horizontal.decrease")
        }
        .fixedSize()
    }

    @ViewBuilder private var newEvent: some View {
        if destinations.isEmpty, status.connected {
            Label("View only", systemImage: "lock").font(JFont.caption).foregroundStyle(.secondary).fixedSize()
                .help("To add events, choose View and Edit for a calendar you own in Settings → Lists.")
        } else if destinations.count == 1, let destination = destinations.first {
            Button(studyTitle == nil ? "New Event…" : "New Study Block…", systemImage: "plus") {
                create(in: destination, at: selected, exactTime: false)
            }
            .keyboardShortcut("n", modifiers: .command)
            .fixedSize()
        } else if !destinations.isEmpty {
            Menu(studyTitle == nil ? "New Event" : "New Study Block", systemImage: "plus") {
                ForEach(destinations) { collection in
                    Button(collection.title) { create(in: collection, at: selected, exactTime: false) }
                }
            }
            .fixedSize()
        }
    }

    /// Runs a ``CalendarKeyCommand`` from the View menu (``CalendarViewCommands``), which offers them only while
    /// Calendar is the visible page.
    private func perform(_ command: CalendarKeyCommand) {
        switch command {
        case .previous: move(-1)
        case .next: move(1)
        case .today: navigate(to: .now)
        case .day: mode = .day
        case .week: mode = .week
        case .month: mode = .month
        case .agenda: mode = .agenda
        }
    }

    @ViewBuilder private func studyBanner(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: JSpace.xs) {
            HStack {
                Label("Plan study block · \(title)", systemImage: "book")
                Spacer()
                Button("Clear") { self.studyTitle = nil; suggestedSlot = nil }
            }
            .font(JFont.secondary)
            if route?.availabilityIncomplete == true {
                Label("Calendar availability is incomplete", systemImage: "exclamationmark.circle")
                    .font(JFont.caption).foregroundStyle(.secondary)
            }
            if let suggestedSlot, calendar.isDate(selected, inSameDayAs: suggestedSlot.start) {
                Text("Gap between synced timed events · \(suggestedSlot.start.formatted(date: .omitted, time: .shortened))")
                    .font(JFont.caption).foregroundStyle(.secondary)
            }
            if destinations.isEmpty {
                Text("Browse your schedule to plan a time. Saving requires a writable calendar.")
                    .font(JFont.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Month

    private var monthGrid: some View {
        VStack(spacing: JSpace.xs) {
            HStack(spacing: JSpace.xs) {
                ForEach(0..<7, id: \.self) { index in
                    let weekday = (calendar.firstWeekday - 1 + index) % 7
                    Text(calendar.shortStandaloneWeekdaySymbols[weekday])
                        .font(JFont.caption.weight(.medium)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, JSpace.xs)
                }
            }
            .accessibilityHidden(true)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: JSpace.xs), count: 7), spacing: JSpace.xs) {
                ForEach(monthCells, id: \.self) { date in dayCell(date) }
            }
        }
        .padding(.bottom, JSpace.m)
    }

    private func dayCell(_ date: Date) -> some View {
        let isSelected = calendar.isDate(date, inSameDayAs: selected)
        let isToday = calendar.isDateInToday(date)
        let inMonth = calendar.isDate(date, equalTo: selected, toGranularity: .month)
        let civil = GoogleDay(date, in: calendar.timeZone)
        let covered = google.hasCalendarCoverage(on: civil)
        let events = covered ? CalendarOccurrence.on(date, in: visible(on: civil), calendar: calendar) : []
        let shown = events.prefix(3)
        return Button { navigate(to: date) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(date.formatted(.dateTime.day()))
                    .font(JFont.caption.weight(isToday || isSelected ? .bold : .medium).monospacedDigit())
                    .foregroundStyle(isToday ? Color.white : inMonth ? Color.primary : Color.secondary)
                    .frame(minWidth: 20, minHeight: 20)
                    .background { if isToday { Circle().fill(Color.red) } }
                ForEach(shown) { event in CalendarMonthPill(occurrence: event, day: date) }
                if events.count > shown.count {
                    Text("+\(events.count - shown.count) more").font(.caption2).foregroundStyle(.secondary).padding(.leading, 2)
                }
                Spacer(minLength: 0)
            }
            .padding(JSpace.xs)
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
            .background(isSelected ? JColor.accent.opacity(0.14) : Color.primary.opacity(inMonth ? 0.035 : 0.012),
                        in: .rect(cornerRadius: JRadius.row))
            .overlay {
                RoundedRectangle(cornerRadius: JRadius.row).strokeBorder(JColor.accent, lineWidth: isSelected ? 1.5 : 0)
            }
            .contentShape(.rect(cornerRadius: JRadius.row))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(date.formatted(date: .complete, time: .omitted) + (isToday ? ", today" : ""))
        .accessibilityValue(covered && !visible.isEmpty
            ? ([events.count == 1 ? "1 event" : "\(events.count) events"] + events.prefix(3).map { $0.event.displayTitle }).joined(separator: ", ")
            : "Event data unavailable")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: Agenda

    /// Days with sticky headers and Today's Schedule row style. Month shows its grid above the selected day.
    private func agendaList<Top: View>(_ dates: [Date], deadlines: [GoogleDay: [CalendarDeadline]], sessions: SessionContext?,
                                       @ViewBuilder top: () -> Top) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: JSpace.xs, pinnedViews: .sectionHeaders) {
                top()
                ForEach(dates, id: \.self) { date in
                    let entry = day(date, deadlines: deadlines, sessions: sessions)
                    Section {
                        agendaRows(entry)
                    } header: {
                        HStack(alignment: .firstTextBaseline, spacing: JSpace.s) {
                            Text(date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                                .font(JFont.headline).accessibilityAddTraits(.isHeader)
                            if calendar.isDateInToday(date) {
                                Text("Today").font(JFont.caption.weight(.semibold)).foregroundStyle(JColor.accent)
                            }
                            Spacer()
                        }
                        .padding(.vertical, JSpace.s)
                        .background(.background)
                    }
                }
            }
            .padding(.bottom, JSpace.l)
        }
    }

    @ViewBuilder private func agendaRows(_ entry: CalendarTimelineDay) -> some View {
        if entry.covered, entry.events.isEmpty, entry.deadlines.isEmpty, entry.sessions.isEmpty {
            Text("No events or deadlines").font(JFont.secondary).foregroundStyle(.secondary).padding(.horizontal, JSpace.s)
        } else if !entry.covered, entry.deadlines.isEmpty, entry.sessions.isEmpty {
            Text("Event data unavailable").font(JFont.secondary).foregroundStyle(.secondary).padding(.horizontal, JSpace.s)
        }
        ForEach(entry.deadlines) { deadline in
            CalendarDeadlineChip(deadline: deadline, preferences: preferences, compact: false) { openDeadline(deadline) }
                .jRow()
        }
        ForEach(entry.agendaItems, id: \.id) { item in
            switch item {
            case .event(let event):
                CalendarEventRow(occurrence: event, day: entry.date, writes: writes, compact: true, edit: edit)
            case .session(let session):
                Button { sessionInspection = session } label: { CalendarSessionRow(session: session) }
                    .buttonStyle(.plain)
            }
        }
    }

    // MARK: Data

    private var displayedDays: [Date] {
        if mode == .day || mode == .month { return [selected] }
        let start = mode == .week ? calendar.dateInterval(of: .weekOfYear, for: selected)?.start ?? selected : selected
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    /// Changes when the displayed period changes, driving the directional transition.
    private var periodKey: Date {
        switch mode {
        case .day, .agenda: calendar.startOfDay(for: selected)
        case .week: calendar.dateInterval(of: .weekOfYear, for: selected)?.start ?? selected
        case .month: calendar.dateInterval(of: .month, for: selected)?.start ?? selected
        }
    }

    private func periodTitle(_ days: [Date]) -> String {
        if mode == .month { return selected.formatted(.dateTime.month(.wide).year()) }
        guard let first = days.first, let last = days.last, days.count > 1 else {
            return selected.formatted(.dateTime.month(.wide).day().year())
        }
        return (first..<last).formatted(.interval.month(.abbreviated).day().year())
    }

    private func coverageMessage(_ dates: [Date]) -> String? {
        guard dates.contains(where: { google.hasCalendarCoverage(on: GoogleDay($0, in: calendar.timeZone)) }) else {
            return status.busy ? "Loading Google Calendar…" : "Calendar events are unavailable for these dates"
        }
        if calendars.isEmpty { return "No enabled Google calendars" }
        if visible.isEmpty { return "All Google calendars are hidden" }
        if dates.contains(where: { !google.hasCalendarCoverage(on: GoogleDay($0, in: calendar.timeZone)) }) {
            return "Calendar events are unavailable for some dates"
        }
        return nil
    }

    private func deadlineIndex(now: Date) -> [GoogleDay: [CalendarDeadline]] {
        let reminderEntries = reminders.lists.filter { reminders.permission == .available && reminders.reads($0.id) }.flatMap { list in
            list.items.compactMap { item -> CalendarDeadlineEntry? in
                guard !item.fields.complete, let due = item.fields.due else { return nil }
                return .init(id: ["reminder", list.id, item.id], title: item.fields.title, deadline: .day(due.localDay),
                             source: .reminder(list: list.title))
            }
        }
        var canvasItems: [String: CanvasItem] = [:]
        var canvasEntries: [CalendarDeadlineEntry] = []
        if let connection = canvas.connectionID, let snapshot = canvas.snapshot {
            canvasItems = Dictionary(snapshot.items.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
            canvasEntries = CalendarDeadlineBand.canvas(snapshot.items, connection: connection, preferences: preferences,
                                                        now: now, calendar: calendar)
        }
        let entries = CalendarDeadlineBand.tasks(tasks) + reminderEntries + canvasEntries
        return CalendarDeadlineBand.index(entries, timeZone: calendar.timeZone).mapValues { day in
            day.map { entry in
                CalendarDeadline(entry: entry, canvasItem: entry.id.first == "canvas" ? entry.id.last.flatMap { canvasItems[$0] } : nil)
            }
        }
    }

    private struct SessionContext {
        let plans: [String: DailyPlan]
        let tasks: [TaskOccurrence]
        let connection: UUID?
        let canvasConnection: UUID?
        let canvasItems: [String: CanvasItem]

        func resolve(_ session: StudyOverlay.Session) -> CalendarSession {
            let reference = session.block.task
            if let uid = reference.canvasUID {
                let item = canvasConnection == reference.connection ? canvasItems[uid] : nil
                return CalendarSession(session: session, task: nil,
                                       canvas: item.flatMap { item in canvasConnection.map { (item, $0) } })
            }
            return CalendarSession(session: session, task: tasks.first { task in
                connection.map { DailyPlan.TaskReference(connection: $0, link: task.link) } == reference
            })
        }
    }

    private func sessionContext() -> SessionContext {
        let items = canvas.snapshot?.items ?? []
        return SessionContext(plans: model.state.dailyPlans ?? [:], tasks: TaskOccurrence.from(google.visibleTaskLists),
                              connection: google.status(.tasks).connection, canvasConnection: canvas.connectionID,
                              canvasItems: Dictionary(items.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first }))
    }

    /// Today's open study windows by the same rule as Today's Schedule. Empty unless availability is fresh.
    private func openWindows(at now: Date) -> [DateInterval] {
        TodaySchedule(now: now, calendar: calendar, google: google, plans: model.state.dailyPlans ?? [:],
                      studyHours: model.state.effectiveStudyHours).windows
    }

    private func day(_ date: Date, deadlines: [GoogleDay: [CalendarDeadline]], sessions context: SessionContext?) -> CalendarTimelineDay {
        let civil = GoogleDay(date, in: calendar.timeZone)
        let covered = google.hasCalendarCoverage(on: civil)
        let bounds = calendar.dateInterval(of: .day, for: date) ?? .init(start: date, duration: 86400)
        let sessions = context.map { context in
            StudyOverlay.sessions(plans: context.plans, in: bounds).map(context.resolve)
        } ?? []
        return .init(date: date, covered: covered,
                     events: covered ? CalendarOccurrence.on(date, in: visible(on: civil), calendar: calendar) : [],
                     deadlines: deadlines[civil] ?? [], sessions: sessions)
    }

    private func visible(on day: GoogleDay) -> [GoogleSnapshot.CalendarList] {
        google.calendarProjection(on: day).filter { !hiddenCalendars.contains($0.displayKey) }
    }

    private func openDeadline(_ deadline: CalendarDeadline) { open(deadline.page) }

    // MARK: Mutations (unchanged in 2.3.1)

    private func editable(_ occurrence: CalendarOccurrence) -> Bool {
        occurrence.collection.displayAccount == nil && occurrence.event.editable == true && writes.canEditCalendar(occurrence.collection)
            && writes.canQueue(.calendar, occurrence.collection.id, baseline: occurrence.event.version)
            && !writes.entries.contains {
                $0.source == .calendar && $0.collectionID == occurrence.collection.id && $0.baseline?.id == occurrence.event.id
            }
    }

    private func editEvent(_ occurrence: CalendarOccurrence, timing: GoogleSnapshot.Event.Timing? = nil) {
        guard editable(occurrence) else { return }
        let zone: String?
        if case .timed(_, _, let eventZone) = occurrence.event.timing { zone = eventZone }
        else { zone = occurrence.collection.timeZone }
        edit(.init(source: .calendar, collection: occurrence.collection.id, baseline: occurrence.event.version,
                   zone: zone, proposedTiming: timing, collectionTitle: occurrence.collection.title))
    }

    private func propose(_ occurrence: CalendarOccurrence, _ shift: TimeInterval, _ days: Int, _ resize: Bool) {
        guard case .timed(let start, let end, let zone) = occurrence.event.timing,
              shift != 0 || days != 0 else { return }
        if resize {
            editEvent(occurrence, timing: .timed(start: start, end: max(end.addingTimeInterval(shift), start.addingTimeInterval(900)), timeZone: zone))
        } else if let moved = calendar.date(byAdding: .day, value: days, to: start)?.addingTimeInterval(shift) {
            editEvent(occurrence, timing: .timed(start: moved, end: moved.addingTimeInterval(end.timeIntervalSince(start)), timeZone: zone))
        }
    }

    private func create(in collection: GoogleSnapshot.CalendarList, at date: Date, exactTime: Bool) {
        guard collection.displayAccount == nil, writes.canEditCalendar(collection) else { return }
        let timing: GoogleSnapshot.Event.Timing?
        if exactTime {
            timing = .timed(start: date, end: date.addingTimeInterval(studyTitle == nil ? 3600 : 1800),
                            timeZone: collection.timeZone)
        } else if let suggestedSlot, calendar.isDate(date, inSameDayAs: suggestedSlot.start) {
            timing = .timed(start: suggestedSlot.start, end: suggestedSlot.end, timeZone: collection.timeZone)
        } else {
            timing = nil
        }
        edit(.init(source: .calendar, collection: collection.id, baseline: nil, zone: collection.timeZone,
                   anchor: date, proposedTiming: timing, initialTitle: studyTitle ?? "", collectionTitle: collection.title))
    }

    // MARK: Navigation

    private func move(_ value: Int) {
        if let date = calendar.date(byAdding: mode.component, value: value, to: selected) { navigate(to: date) }
    }

    private func navigate(to date: Date) {
        direction = date >= selected ? 1 : -1
        withAnimation(JMotion.standard(reduceMotion)) { selected = date }
    }

    private var monthCells: [Date] {
        guard let month = calendar.dateInterval(of: .month, for: selected),
              let first = calendar.dateInterval(of: .weekOfYear, for: month.start)?.start,
              let lastDay = calendar.date(byAdding: .day, value: -1, to: month.end),
              let end = calendar.dateInterval(of: .weekOfYear, for: lastDay)?.end else { return [] }
        let count = calendar.dateComponents([.day], from: first, to: end).day ?? 0
        return (0..<max(0, count)).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }
    }
}

private extension CalendarMode {
    var noun: String { rawValue.lowercased() }
}

// MARK: Day model

private struct CalendarTimelineDay: Identifiable {
    enum AgendaItem {
        case event(CalendarOccurrence), session(CalendarSession)

        var id: [String] {
            switch self {
            case .event(let event): ["event"] + event.id
            case .session(let session): ["session", session.id.uuidString]
            }
        }
    }

    let date: Date
    let covered: Bool
    let events: [CalendarOccurrence]
    let deadlines: [CalendarDeadline]
    let sessions: [CalendarSession]
    var id: Date { date }

    var allDay: [CalendarOccurrence] {
        events.filter { if case .allDay = $0.event.timing { return true }; return false }
    }

    /// All-day events first, then timed events and study sessions by start.
    var agendaItems: [AgendaItem] {
        let timed = events.compactMap { event -> (Date, AgendaItem)? in
            guard case .timed(let start, _, _) = event.event.timing else { return nil }
            return (start, .event(event))
        } + sessions.map { ($0.interval.start, .session($0)) }
        return allDay.map { .event($0) } + timed.sorted { $0.0 < $1.0 }.map(\.1)
    }
}

// MARK: Day and Week

private struct CalendarTimeline: View {
    let days: [CalendarTimelineDay]
    let calendar: Calendar
    let selected: Date
    let studyStartHour: Int
    let preferences: CanvasPreferences
    let select: (Date) -> Void
    let editable: (CalendarOccurrence) -> Bool
    let inspect: (CalendarOccurrence) -> Void
    let inspectSession: (CalendarSession) -> Void
    let create: ((Date) -> Void)?
    let propose: (CalendarOccurrence, TimeInterval, Int, Bool) -> Void
    let openDeadline: (CalendarDeadline) -> Void
    let windows: (Date) -> [DateInterval]

    private let hourHeight: CGFloat = 52
    private let gutter: CGFloat = 56
    /// The event being moved or resized, drawn above its neighbors and the following day columns.
    @State private var dragging: [String]?

    private var showsToday: Bool { days.contains { calendar.isDateInToday($0.date) } }

    var body: some View {
        ScrollView(.horizontal) {
            VStack(spacing: 0) {
                allDayRow
                Divider()
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        HStack(alignment: .top, spacing: 0) {
                            timeLabels
                            ForEach(days) { day in
                                timelineColumn(day)
                                    .zIndex(day.events.contains { $0.id == dragging } ? 1 : 0)
                            }
                        }
                    }
                    .onAppear {
                        let hour = anchorHour
                        Task { @MainActor in proxy.scrollTo(hour, anchor: .top) }
                    }
                    .accessibilityLabel("Time grid")
                }
                .frame(minHeight: 280, maxHeight: .infinity)
            }
            .frame(minWidth: days.count > 1 ? 640 : 260)
            .containerRelativeFrame(.horizontal) { length, _ in max(length, days.count > 1 ? 640 : 260) }
        }
        .frame(maxHeight: .infinity)
        .background(.background.opacity(0.55), in: .rect(cornerRadius: JRadius.row))
        .overlay { RoundedRectangle(cornerRadius: JRadius.row).strokeBorder(.quaternary).allowsHitTesting(false) }
    }

    /// About an hour before now when today is shown, otherwise the start of study hours.
    private var anchorHour: Int {
        showsToday ? max(0, calendar.component(.hour, from: .now) - 1) : max(0, min(23, studyStartHour))
    }

    // MARK: Header bands

    private var allDayRow: some View {
        VStack(spacing: 0) {
            headerRow("") { day in
                let today = calendar.isDateInToday(day.date)
                Button { select(day.date) } label: {
                    HStack(spacing: JSpace.xs) {
                        Text(day.date.formatted(.dateTime.weekday(.abbreviated)))
                            .foregroundStyle(today ? JColor.accent : .secondary)
                        Text(day.date.formatted(.dateTime.day()))
                            .font(JFont.secondary.weight(.semibold).monospacedDigit())
                            .foregroundStyle(today ? Color.white : .primary)
                            .frame(minWidth: 22, minHeight: 22)
                            .background { if today { Circle().fill(Color.red) } }
                    }
                    .font(JFont.caption.weight(.medium))
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(day.date.formatted(date: .complete, time: .omitted) + (today ? ", today" : ""))
                .accessibilityHint("Shows this day")
                .accessibilityAddTraits(calendar.isDate(day.date, inSameDayAs: selected) ? .isSelected : [])
            }
            if days.contains(where: { !$0.allDay.isEmpty }) {
                Divider()
                headerRow("All day") { day in
                    ForEach(day.allDay.prefix(2)) { event in allDayEvent(event) }
                    if day.allDay.count > 2 {
                        Menu("+\(day.allDay.count - 2) more") {
                            ForEach(day.allDay.dropFirst(2)) { event in Button(event.event.displayTitle) { inspect(event) } }
                        }
                        .menuStyle(.borderlessButton).font(.caption2).fixedSize()
                        .accessibilityLabel("\(day.allDay.count - 2) more all-day events")
                    }
                }
            }
            if days.contains(where: { !$0.deadlines.isEmpty }) {
                Divider()
                headerRow("Due") { day in
                    let limit = days.count == 1 ? 4 : 3
                    ForEach(day.deadlines.prefix(limit)) { deadline in
                        CalendarDeadlineChip(deadline: deadline, preferences: preferences, compact: days.count > 1) {
                            openDeadline(deadline)
                        }
                    }
                    if day.deadlines.count > limit {
                        Menu("+\(day.deadlines.count - limit) more") {
                            ForEach(day.deadlines.dropFirst(limit)) { deadline in
                                Button(deadline.entry.title) { openDeadline(deadline) }
                            }
                        }
                        .menuStyle(.borderlessButton).font(.caption2).fixedSize()
                        .accessibilityLabel("\(day.deadlines.count - limit) more deadlines")
                    }
                }
            }
        }
    }

    private func headerRow<Content: View>(_ title: String, @ViewBuilder content: @escaping (CalendarTimelineDay) -> Content) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
                .frame(width: gutter - JSpace.s, alignment: .trailing)
                .padding(.trailing, JSpace.s).padding(.vertical, JSpace.s)
            ForEach(days) { day in
                VStack(alignment: .leading, spacing: JSpace.xs) { content(day) }
                    .padding(.horizontal, JSpace.xs).padding(.vertical, JSpace.xs + 2)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    private func allDayEvent(_ event: CalendarOccurrence) -> some View {
        let color = event.collection.displayColor
        let free = event.event.blocksAvailability == false
        return Button { inspect(event) } label: {
            HStack(spacing: JSpace.xs) {
                RoundedRectangle(cornerRadius: 1.5).fill(color.opacity(free ? 0.5 : 1)).frame(width: 3, height: 12)
                if event.event.recurringID != nil { Image(systemName: "repeat").imageScale(.small).foregroundStyle(.secondary) }
                Text(event.event.displayTitle).lineLimit(1)
                if free { Text("Free").foregroundStyle(.secondary) }
            }
            .font(.caption2.weight(.medium))
            .padding(.vertical, 3).padding(.horizontal, JSpace.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(free ? 0.06 : 0.16), in: .rect(cornerRadius: JRadius.control))
            .overlay {
                if free {
                    RoundedRectangle(cornerRadius: JRadius.control)
                        .strokeBorder(color.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                }
            }
            .contentShape(.rect(cornerRadius: JRadius.control))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .accessibilityLabel(event.event.displayTitle + ", all day" + (free ? ", shows as free" : ""))
    }

    // MARK: Grid

    private var maxHours: Int {
        max(24, Int(ceil((days.compactMap { calendar.dateInterval(of: .day, for: $0.date)?.duration }.max() ?? 86400) / 3600)))
    }

    private var timeLabels: some View {
        let reference = days.first { calendar.dateInterval(of: .day, for: $0.date)?.duration == 86400 }?.date
        let base = calendar.startOfDay(for: reference ?? days.first?.date ?? selected)
        return VStack(spacing: 0) {
            ForEach(0..<maxHours, id: \.self) { hour in
                Text(base.addingTimeInterval(Double(hour) * 3600).formatted(.dateTime.hour()))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(width: gutter - JSpace.s, height: hourHeight, alignment: .topTrailing)
                    .padding(.trailing, JSpace.s)
                    .offset(y: -6)
                    .opacity(hour == 0 ? 0 : 1)
                    .id(hour)
            }
        }
        .overlay(alignment: .topLeading) {
            if let today = days.first(where: { calendar.isDateInToday($0.date) }),
               let interval = calendar.dateInterval(of: .day, for: today.date) {
                TimelineView(.everyMinute) { context in
                    if interval.contains(context.date) {
                        Text(context.date.formatted(.dateTime.hour().minute()))
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 3).padding(.vertical, 1)
                            .background(Color.red, in: .capsule)
                            .frame(width: gutter - 2, alignment: .trailing)
                            .offset(y: y(context.date.timeIntervalSince(interval.start)) - 8)
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .accessibilityHidden(true)
    }

    private enum Block {
        case event(CalendarOccurrence), session(CalendarSession)
    }

    private func timelineColumn(_ day: CalendarTimelineDay) -> some View {
        let interval = calendar.dateInterval(of: .day, for: day.date) ?? .init(start: day.date, duration: 86400)
        let clip = { (start: Date, end: Date) -> DateInterval in
            let from = max(start, interval.start)
            let to = min(max(start.addingTimeInterval(60), end), interval.end)
            return .init(start: from, end: max(from, to))
        }
        let blocks: [(block: Block, interval: DateInterval)] = day.events.compactMap { event in
            guard case .timed(let start, let end, _) = event.event.timing else { return nil }
            return (.event(event), clip(start, end))
        } + day.sessions.map { (.session($0), clip($0.interval.start, $0.interval.end)) }
        let layout = CalendarLanes.pack(blocks.map(\.interval))
        let hours = Int(ceil(interval.duration / 3600))
        let today = calendar.isDateInToday(day.date)
        return GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                grid(day: day, interval: interval, hours: hours)
                if today {
                    TimelineView(.everyMinute) { context in
                        ZStack(alignment: .topLeading) {
                            ForEach(windows(context.date), id: \.start) { window in
                                openWindow(window, width: geometry.size.width)
                                    .offset(y: y(window.start.timeIntervalSince(interval.start)))
                            }
                        }
                    }
                    .allowsHitTesting(false)
                }
                ForEach(layout, id: \.index) { placement in
                    let entry = blocks[placement.index]
                    let laneWidth = geometry.size.width / CGFloat(placement.laneCount)
                    let width = max(1, laneWidth - 3)
                    let height = max(10, y(entry.interval.duration) - 1)
                    let isDragging: Bool = if case .event(let event) = entry.block { event.id == dragging } else { false }
                    Group {
                        switch entry.block {
                        case .event(let event):
                            eventBlock(event, day: day.date, width: width, height: height, dayWidth: geometry.size.width)
                        case .session(let session):
                            Button { inspectSession(session) } label: {
                                CalendarSessionBlock(session: session, width: width, height: height)
                            }
                            .buttonStyle(.plain)
                            .pointerStyle(.link)
                            .help("Study session · \(session.title) · local plan")
                            .accessibilityLabel("Study session, \(session.title), "
                                + "\(TodayView.time(session.interval.start)) to \(TodayView.time(session.interval.end)), local plan")
                        }
                    }
                    .offset(x: CGFloat(placement.lane) * laneWidth + 2, y: y(entry.interval.start.timeIntervalSince(interval.start)))
                    .zIndex(isDragging ? 1 : 0)
                }
                if today {
                    TimelineView(.everyMinute) { context in
                        if interval.contains(context.date) {
                            HStack(spacing: 0) {
                                Circle().fill(.red).frame(width: 7, height: 7).offset(x: -3.5)
                                Rectangle().fill(.red).frame(height: 1.5)
                            }
                            .offset(y: y(context.date.timeIntervalSince(interval.start)) - 3.5)
                        }
                    }
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .background(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 1) }
        }
        .frame(height: CGFloat(maxHours) * hourHeight)
    }

    private func openWindow(_ window: DateInterval, width: CGFloat) -> some View {
        let label = "Open · " + TodayBriefing.shortDuration(window.duration)
        return Text(label)
            .font(.caption2.weight(.medium))
            .foregroundStyle(JColor.accent.opacity(0.9))
            .lineLimit(1)
            .padding(.horizontal, JSpace.xs).padding(.vertical, 2)
            .frame(width: width, height: max(12, y(window.duration)), alignment: .topLeading)
            .background(JColor.accent.opacity(0.05))
            .overlay(alignment: .leading) { Rectangle().fill(JColor.accent.opacity(0.25)).frame(width: 2) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Open study time, \(TodayBriefing.shortDuration(window.duration)), "
                + "\(TodayView.time(window.start)) to \(TodayView.time(window.end))")
    }

    private func grid(day: CalendarTimelineDay, interval: DateInterval, hours: Int) -> some View {
        VStack(spacing: 0) {
            ForEach(0..<hours, id: \.self) { hour in
                Rectangle().fill(.quaternary.opacity(0.7)).frame(height: 1)
                if days.count > 1 && interval.duration != 86400 {
                    Text(interval.start.addingTimeInterval(Double(hour) * 3600).formatted(.dateTime.hour()))
                        .font(.caption2).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 3)
                        .frame(height: hourHeight - 1, alignment: .top)
                } else {
                    Color.clear.frame(height: hourHeight - 1)
                }
            }
        }
        .background(calendar.isDateInToday(day.date) && days.count > 1 ? JColor.accent.opacity(0.03) : .clear)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { point in
            let minutes = floor(Double(point.y / hourHeight) * 4) * 15
            let date = interval.start.addingTimeInterval(minutes * 60)
            if date < interval.end { create?(date) }
        }
        .accessibilityHidden(true)
    }

    private func eventBlock(_ event: CalendarOccurrence, day: Date, width: CGFloat, height: CGFloat, dayWidth: CGFloat) -> some View {
        CalendarGridEvent(event: event, day: day, width: width, height: height, dayWidth: dayWidth, hourHeight: hourHeight,
                          canEdit: editable(event), inspect: inspect, propose: propose) { active in
            if active { dragging = event.id } else if dragging == event.id { dragging = nil }
        }
    }

    private func y(_ seconds: TimeInterval) -> CGFloat { CGFloat(seconds / 3600) * hourHeight }
}

// MARK: Blocks and rows

/// A timed event: color bar and tint, title, time, then location when it fits. Free events are outlined and say so.
private struct CalendarEventBlock: View {
    let occurrence: CalendarOccurrence
    let day: Date
    let width: CGFloat
    let height: CGFloat
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let color = occurrence.collection.displayColor
        let free = occurrence.event.blocksAvailability == false
        let time = occurrence.timeLabel(on: day) + (free ? " · Free" : "")
        let location = occurrence.event.location.flatMap { $0.isEmpty ? nil : $0 }
        let fill = free ? 0.05 : (contrast == .increased ? 0.32 : 0.2)
        HStack(alignment: .top, spacing: JSpace.xs) {
            RoundedRectangle(cornerRadius: 1.5).fill(color.opacity(free ? 0.5 : 1)).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                if height < 30 {
                    Text("\(occurrence.event.displayTitle) · \(time)")
                        .font(.caption2.weight(.semibold)).lineLimit(1)
                } else {
                    Text(occurrence.event.displayTitle)
                        .font(.caption.weight(.semibold)).lineLimit(height >= 60 ? 2 : 1)
                    Text(time).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    if let location, height >= 62 {
                        Label(location, systemImage: "location").labelStyle(.titleAndIcon)
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .padding(.vertical, height < 30 ? 1 : 3)
            Spacer(minLength: 0)
        }
        .padding(.trailing, JSpace.xs)
        .frame(width: width, height: height, alignment: .topLeading)
        .background(color.opacity(fill + (hovered ? 0.1 : 0)), in: .rect(cornerRadius: JRadius.control))
        .overlay {
            if free {
                RoundedRectangle(cornerRadius: JRadius.control)
                    .strokeBorder(color.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            } else if hovered {
                RoundedRectangle(cornerRadius: JRadius.control).strokeBorder(color.opacity(0.6))
            }
        }
        .clipShape(.rect(cornerRadius: JRadius.control))
        .contentShape(.rect(cornerRadius: JRadius.control))
        .onHover { value in withAnimation(JMotion.standard(reduceMotion)) { hovered = value } }
    }
}

/// An event on the Day and Week grid. Editable events follow the pointer while dragging or resizing, snapped to
/// 15 minutes with a floating time label. Releasing proposes the change through the same draft review as before;
/// nothing is written until it is confirmed there. VoiceOver gets the same proposals as named actions.
private struct CalendarGridEvent: View {
    let event: CalendarOccurrence
    let day: Date
    let width: CGFloat
    let height: CGFloat
    let dayWidth: CGFloat
    let hourHeight: CGFloat
    let canEdit: Bool
    let inspect: (CalendarOccurrence) -> Void
    let propose: (CalendarOccurrence, TimeInterval, Int, Bool) -> Void
    let dragging: (Bool) -> Void
    @GestureState private var moved: CGSize = .zero
    @GestureState private var stretched: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let step = CalendarDragSnap.step

    private var shift: TimeInterval { CalendarDragSnap.seconds(translation: moved.height, hourHeight: hourHeight) }
    private var days: Int { CalendarDragSnap.days(translation: moved.width, dayWidth: dayWidth) }
    private var stretch: TimeInterval { CalendarDragSnap.seconds(translation: stretched, hourHeight: hourHeight) }
    private var active: Bool { moved != .zero || stretched != 0 }

    private var timing: (start: Date, end: Date)? {
        if case .timed(let start, let end, _) = event.event.timing { return (start, end) }
        return nil
    }

    /// The live height while resizing, never shorter than one step.
    private var liveHeight: CGFloat {
        guard stretched != 0, let timing else { return height }
        let end = CalendarDragSnap.resizedEnd(start: timing.start, end: timing.end, shift: stretch)
        return max(10, height + CGFloat(end.timeIntervalSince(timing.end) / 3600) * hourHeight)
    }

    /// "3:15 PM – 4:15 PM" while moving (with the weekday when the day changes), "Until 4:30 PM" while resizing.
    private var liveLabel: String? {
        guard active, let timing else { return nil }
        let clock = Date.FormatStyle(date: .omitted, time: .shortened)
        if stretched != 0 {
            return "Until " + CalendarDragSnap.resizedEnd(start: timing.start, end: timing.end, shift: stretch).formatted(clock)
        }
        let calendar = Calendar.autoupdatingCurrent
        guard let start = calendar.date(byAdding: .day, value: days, to: timing.start)?.addingTimeInterval(shift) else { return nil }
        let end = start.addingTimeInterval(timing.end.timeIntervalSince(timing.start))
        let weekday = days == 0 ? "" : start.formatted(.dateTime.weekday(.abbreviated)) + " "
        return weekday + start.formatted(clock) + " – " + end.formatted(clock)
    }

    var body: some View {
        let free = event.event.blocksAvailability == false
        let location = event.event.location.flatMap { $0.isEmpty ? nil : $0 }
        Button { inspect(event) } label: {
            CalendarEventBlock(occurrence: event, day: day, width: width, height: liveHeight)
        }
        .buttonStyle(.plain)
        .pointerStyle(canEdit ? (active ? .grabActive : .grabIdle) : .link)
        .help(event.event.displayTitle + " · " + event.event.timing.displayText + (canEdit ? " · Drag to move" : ""))
        .accessibilityLabel([event.event.displayTitle, event.timeLabel(on: day), free ? "shows as free" : nil, location]
            .compactMap { $0 }.joined(separator: ", "))
        .highPriorityGesture(DragGesture(minimumDistance: 8)
            .updating($moved) { value, state, _ in state = value.translation }
            .onEnded { drag in
                propose(event, CalendarDragSnap.seconds(translation: drag.translation.height, hourHeight: hourHeight),
                        CalendarDragSnap.days(translation: drag.translation.width, dayWidth: dayWidth), false)
            }, isEnabled: canEdit)
        .overlay(alignment: .bottom) {
            if canEdit, liveHeight >= 32, width >= 22 {
                Capsule().fill(.secondary.opacity(0.5)).frame(width: 16, height: 3)
                    .padding(.vertical, 3).padding(.horizontal, JSpace.s)
                    .contentShape(Rectangle())
                    .pointerStyle(.frameResize(position: .bottom))
                    .help("Drag to resize")
                    .gesture(DragGesture(minimumDistance: 4)
                        .updating($stretched) { value, state, _ in state = value.translation.height }
                        .onEnded { drag in
                            propose(event, CalendarDragSnap.seconds(translation: drag.translation.height, hourHeight: hourHeight),
                                    0, true)
                        })
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: stretched != 0 ? .bottomLeading : .topLeading) {
            if let liveLabel {
                Text(liveLabel)
                    .font(JFont.caption.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, JSpace.s).padding(.vertical, 2)
                    .fixedSize()
                    .jGlass(in: Capsule())
                    .offset(y: stretched != 0 ? 22 : -22)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .shadow(color: .black.opacity(active ? 0.18 : 0), radius: active ? 6 : 0, y: active ? 2 : 0)
        .offset(x: CGFloat(days) * dayWidth, y: CGFloat(shift / 3600) * hourHeight)
        .animation(reduceMotion ? nil : .snappy(duration: 0.12), value: shift)
        .animation(reduceMotion ? nil : .snappy(duration: 0.12), value: days)
        .animation(reduceMotion ? nil : .snappy(duration: 0.12), value: stretch)
        .onChange(of: active) { _, value in dragging(value) }
        .accessibilityActions {
            if canEdit {
                Button("Move 15 minutes later") { propose(event, Self.step, 0, false) }
                Button("Move 15 minutes earlier") { propose(event, -Self.step, 0, false) }
                Button("Extend 15 minutes") { propose(event, Self.step, 0, true) }
            }
        }
    }
}

/// A local study session: book symbol, dashed accent outline, and "Local" so it never reads as a Google event.
private struct CalendarSessionBlock: View {
    let session: CalendarSession
    let width: CGFloat
    let height: CGFloat
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let time = "\(TodayView.time(session.interval.start))–\(TodayView.time(session.interval.end))"
        HStack(alignment: .top, spacing: JSpace.xs) {
            Image(systemName: "book").imageScale(.small).foregroundStyle(JColor.accent).padding(.top, 2)
            VStack(alignment: .leading, spacing: 1) {
                if height < 30 {
                    Text("Study · \(session.title)").font(.caption2.weight(.semibold)).lineLimit(1)
                } else {
                    Text(session.title).font(.caption.weight(.semibold)).lineLimit(height >= 60 ? 2 : 1)
                    Text("Study block · \(time)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, JSpace.xs).padding(.vertical, height < 30 ? 1 : 3)
        .frame(width: width, height: height, alignment: .topLeading)
        .background(JColor.accent.opacity(hovered ? 0.16 : 0.08), in: .rect(cornerRadius: JRadius.control))
        .overlay {
            RoundedRectangle(cornerRadius: JRadius.control)
                .strokeBorder(JColor.accent.opacity(0.8), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
        }
        .clipShape(.rect(cornerRadius: JRadius.control))
        .contentShape(.rect(cornerRadius: JRadius.control))
        .onHover { value in withAnimation(JMotion.standard(reduceMotion)) { hovered = value } }
    }
}

/// A study session row in Agenda and Month, in Today's Schedule row style.
private struct CalendarSessionRow: View {
    let session: CalendarSession

    var body: some View {
        HStack(spacing: JSpace.s) {
            Image(systemName: "book").foregroundStyle(JColor.accent).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title).font(JFont.secondary.weight(.medium)).lineLimit(1)
                Text("\(TodayView.time(session.interval.start))–\(TodayView.time(session.interval.end)) · Study block, only on this Mac")
                    .font(JFont.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .jRow()
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows session details")
    }
}

/// A month cell pill: color bar, time and title. All-day events show no time.
private struct CalendarMonthPill: View {
    let occurrence: CalendarOccurrence
    let day: Date

    var body: some View {
        let color = occurrence.collection.displayColor
        let free = occurrence.event.blocksAvailability == false
        HStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 1).fill(color.opacity(free ? 0.5 : 1)).frame(width: 3, height: 10)
            if case .timed(let start, _, _) = occurrence.event.timing, Calendar.autoupdatingCurrent.isDate(start, inSameDayAs: day) {
                Text(start.formatted(.dateTime.hour().minute())).foregroundStyle(.secondary).monospacedDigit()
            }
            Text(occurrence.event.displayTitle).lineLimit(1)
        }
        .font(.caption2)
        .lineLimit(1)
        .padding(.horizontal, 3).padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(free ? 0.05 : 0.14), in: .rect(cornerRadius: 4))
        .accessibilityHidden(true)
    }
}

/// A deadline in the Due band or Agenda: source symbol, title and due time, in the course or source color.
private struct CalendarDeadlineChip: View {
    let deadline: CalendarDeadline
    let preferences: CanvasPreferences
    let compact: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let color = deadline.color(preferences)
        let time = deadline.entry.time.map(TodayView.time)
        let source = deadline.sourceLabel(preferences)
        Button(action: action) {
            if compact {
                HStack(spacing: 3) {
                    Image(systemName: deadline.symbol).imageScale(.small).foregroundStyle(color)
                    if let time { Text(time).foregroundStyle(.secondary).monospacedDigit() }
                    Text(deadline.entry.title).lineLimit(1)
                }
                .font(.caption2.weight(.medium))
                .padding(.horizontal, JSpace.xs).padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(color.opacity(hovered ? 0.2 : 0.12), in: .rect(cornerRadius: JRadius.control))
            } else {
                HStack(spacing: JSpace.s) {
                    Image(systemName: deadline.symbol).foregroundStyle(color).frame(width: 14)
                    Text(deadline.entry.title).font(JFont.secondary).lineLimit(1)
                    if let time { Text(time).font(JFont.caption).foregroundStyle(.secondary) }
                    chip
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .contentShape(.rect)
        .pointerStyle(.link)
        .onHover { hovered = $0 }
        .help("\(source)\(time.map { " · due \($0)" } ?? "")")
        .accessibilityLabel([deadline.entry.title, time.map { "due \($0)" } ?? "due today", source].joined(separator: ", "))
        .contextMenu {
            Button("Open \(deadline.page.rawValue)") { action() }
            if let item = deadline.canvasItem, item.openURL != nil {
                Button("Open in Canvas") { CanvasDueItems.openLink(item) }
            }
        }
    }

    @ViewBuilder private var chip: some View {
        switch deadline.entry.source {
        case .canvas(let code, let id): JChip.course(code, courseID: id, preferences: preferences)
        case .googleTask(let list): JChip.taskList(list)
        case .reminder(let list): JChip(text: list, color: JColor.reminders, accessibilityPrefix: "Reminders")
        }
    }
}

// MARK: Inspectors

private struct CalendarInspection: View {
    let occurrence: CalendarOccurrence
    let editable: Bool
    let edit: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: JSpace.m) {
            Text(occurrence.event.displayTitle).font(JFont.title).textSelection(.enabled)
            Label(occurrence.collection.displayTitleWithAccount, systemImage: "circle.fill")
                .labelStyle(CalendarSourceLabelStyle(color: occurrence.collection.displayColor))
            Label(occurrence.event.timing.displayText, systemImage: "clock")
            if occurrence.event.blocksAvailability == false { ShowsAsFreeLabel() }
            if occurrence.event.recurringID != nil { Label("Recurring event", systemImage: "repeat") }
            if let location = occurrence.event.location, !location.isEmpty { Label(location, systemImage: "location").textSelection(.enabled) }
            if let url = occurrence.meetingURL { Link("Join meeting", destination: url) }
            if let url = occurrence.sourceURL { Link("Open in Google Calendar", destination: url) }
            Divider()
            HStack {
                if editable { Button("Edit Event…", action: edit) }
                else { Label("View only, or still syncing", systemImage: "lock").foregroundStyle(.secondary) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(JSpace.xl)
        .frame(width: 420, alignment: .leading)
    }
}

/// Details for a local study session, with the same actions Today offers.
private struct CalendarSessionInspection: View {
    let session: CalendarSession
    let model: ProductivityModel
    let openTask: (FocusTaskLink) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: JSpace.m) {
            Label(session.title, systemImage: "book").font(JFont.title).labelStyle(.titleAndIcon)
            Label("\(session.interval.start.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())) · "
                  + "\(TodayView.time(session.interval.start))–\(TodayView.time(session.interval.end))", systemImage: "clock")
            Label("Local study plan in Eave. Not on Google Calendar.", systemImage: "internaldrive")
                .foregroundStyle(.secondary)
            if let task = session.task {
                Label(task.list.displayTitle, systemImage: "checklist").foregroundStyle(.secondary)
            } else if let item = session.canvas?.item {
                let preferences = model.state.effectiveCanvas
                Label(item.courseCode.flatMap { preferences.courseLabel(for: $0, courseID: item.courseID) } ?? "Canvas",
                      systemImage: "graduationcap").foregroundStyle(.secondary)
            }
            if failed {
                Label("The session couldn’t be removed.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            Divider()
            HStack {
                if let task = session.task {
                    Button("Open Task") { dismiss(); openTask(task.link) }
                    Button("Start Linked Focus") {
                        Task {
                            _ = await model.startReviewedFocus(title: task.title, link: task.link,
                                                               minutes: min(180, Int(session.interval.duration / 60)))
                            dismiss()
                        }
                    }
                    .disabled(!model.canStartFocus || task.item.completed)
                } else if let canvas = session.canvas {
                    if canvas.item.openURL != nil {
                        Button("Open in Canvas") { CanvasDueItems.openLink(canvas.item) }
                    }
                    Button("Start Linked Focus") {
                        let remaining = Int(ceil(session.interval.end.timeIntervalSince(max(.now, session.interval.start)) / 60))
                        model.startFocus(canvas: canvas.item, connection: canvas.connection,
                                         minutes: min(FocusSettings.minutesRange.upperBound,
                                                      max(FocusSettings.minutesRange.lowerBound, remaining)))
                        dismiss()
                    }
                    .disabled(!model.canStartFocus)
                }
                Button("Remove Session", role: .destructive) {
                    Task {
                        let removed = await model.editDailyPlan(day: session.session.planDay, requireToday: false) { plan, _, _ in
                            plan.removeBlock(session.id)
                            return true
                        }
                        if removed { dismiss() } else { failed = true }
                    }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(JSpace.xl)
        .frame(width: 460, alignment: .leading)
    }
}

struct CalendarSourceLabelStyle: LabelStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 8)).foregroundStyle(color)
            configuration.title
        }
    }
}

extension GoogleSnapshot.Event {
    var displayTitle: String { title.isEmpty ? "Untitled event" : title }
}

extension GoogleSnapshot.CalendarList {
    var displayTitleWithAccount: String { displayAccountName.map { "\(title) · \($0)" } ?? title }

    /// The Google calendar color, or a stable fallback (``CalendarColor``).
    var displayColor: Color {
        switch CalendarColor.resolve(hex: color, id: id) {
        case .provider(let red, let green, let blue): Color(red: red, green: green, blue: blue)
        case .palette(let slot): Self.fallbackPalette[slot % Self.fallbackPalette.count]
        }
    }

    private static let fallbackPalette: [Color] = [.indigo, .teal, .blue, .orange, .purple, .pink]
}

extension CalendarOccurrence {
    /// Google's conference link, else a Zoom, Meet or Teams link in the location (shared with the notch, ADR 0017).
    var meetingURL: URL? { MeetingLink.detect(event)?.url }

    var sourceURL: URL? {
        guard let link = event.htmlLink, let url = URL(string: link),
              url.scheme == "https", ["calendar.google.com", "www.google.com"].contains(url.host ?? "") else { return nil }
        return url
    }
}
