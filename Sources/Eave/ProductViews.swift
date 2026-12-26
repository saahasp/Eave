import AppKit
import EaveDomain
import SwiftUI

extension FocusTimer {
    /// The phase color (``phaseColor``), shared by every timer surface.
    var accent: Color { phaseColor }

    var symbol: String {
        if phase == .completed { return completionReason == .skipped ? "forward.end.fill" : "checkmark.circle.fill" }
        if phase == .paused { return "pause.circle.fill" }
        switch interval {
        case .focus: return "scope"
        case .shortBreak: return "cup.and.saucer.fill"
        case .longBreak: return "moon.stars.fill"
        }
    }

    var headline: String {
        if phase == .completed { return completionTitle }
        return interval.title + (phase == .paused ? " paused" : "")
    }
}

private struct TimerDigits: View {
    let seconds: Int
    var size: CGFloat = 76
    var color: Color = .primary
    var alignment: Alignment = .center
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(focusClockText(seconds))
            .font(JFont.timer(size))
            .monospacedDigit()
            .tracking(-1.5)
            .lineLimit(1)
            .minimumScaleFactor(0.48)
            .foregroundStyle(color)
            .contentTransition(reduceMotion ? .identity : .numericText(countsDown: true))
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: seconds)
            .frame(maxWidth: .infinity, alignment: alignment)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityLabel("Time remaining")
            .accessibilityValue(Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide)))
    }
}

func focusClockText(_ seconds: Int) -> String {
    let bounded = max(0, seconds)
    let hours = bounded / 3600
    let minutes = (bounded / 60) % 60
    let remainder = bounded % 60
    if hours > 0 {
        return String(format: "%02d:%02d:%02d", hours, minutes, remainder)
    }
    return String(format: "%02d:%02d", minutes, remainder)
}

private struct DeadlineBadge: View {
    let seconds: Int
    let isDateOnly: Bool
    let calendarDays: Int
    let isPast: Bool

    private var state: String {
        if isDateOnly, calendarDays == 0 { return "Today" }
        if isPast { return "Passed" }
        if isDateOnly { return daysText(calendarDays) }
        if seconds >= 86_400 { return daysText(seconds / 86_400) }
        if seconds >= 3_600 { return "\(seconds / 3_600)h \(seconds / 60 % 60)m" }
        if seconds > 60 { return "\((seconds + 59) / 60) min" }
        return focusClockText(seconds)
    }

    @Environment(\.colorSchemeContrast) private var contrast

    /// A JChip-style capsule: tabular time left, with a symbol and red when the deadline has passed.
    var body: some View {
        let color = isPast ? JColor.overdue : Color.secondary
        HStack(spacing: JSpace.xs) {
            if isPast { Image(systemName: "exclamationmark.circle.fill").imageScale(.small).accessibilityHidden(true) }
            Text(state).monospacedDigit()
        }
        .font(JFont.caption.weight(.semibold))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(isPast ? AnyShapeStyle(JColor.overdue) : AnyShapeStyle(.primary))
        .padding(.horizontal, JSpace.s)
        .padding(.vertical, 2)
        .background(color.opacity(contrast == .increased ? 0.24 : 0.13), in: Capsule())
        .overlay {
            if contrast == .increased { Capsule().strokeBorder(color.opacity(0.7)) }
        }
        .accessibilityLabel(isPast ? "Deadline passed" : state)
    }
}

private func daysText(_ days: Int) -> String {
    days == 1 ? "1 day" : "\(days) days"
}

struct StorageNotice: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(JColor.attention)
                .accessibilityHidden(true)
            Text(message)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Retry", action: retry)
        }
        .font(.callout)
        .padding(12)
        .background(JColor.attention.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Today's Due Soon: Google Tasks, Canvas and (when shown) Apple Reminders in Overdue, Today, Tomorrow, This week
/// and Later, about eight rows before "N more", then a collapsed Past group (ADR 0009). The week strip can filter it
/// to one day. While the list has keyboard focus, the arrow keys move the selection, Return opens, Space starts
/// focus, P plans study time and ⌘D marks Done.
struct TodayDueWork: View {
    static let visibleRows = 8
    /// The scroll identity of the section header.
    static let anchor = ["due-soon"]

    let day: GoogleDay
    let now: Date
    let model: ProductivityModel
    let google: GoogleConnections
    let writes: GoogleWrites
    let reminders: AppleReminders
    let canvas: CanvasConnection
    @Binding var filter: DueSoonFilter?
    let open: (WorkspacePage) -> Void
    let openTask: (FocusTaskLink) -> Void
    /// Plan Study Time for a due row. Today opens its Plan my day review for the item when it can (ADR 0014).
    let planStudy: (DueOccurrence) -> Void
    let focusTask: ((TaskOccurrence) -> Void)?
    /// Scroll a row or ``anchor`` into view.
    var reveal: ([String]) -> Void = { _ in }
    @State private var googleEditor: GoogleEditRequest?
    @State private var reminderEditor: ReminderEditRequest?
    @State private var showingAll = false
    @Environment(\.openWindow) private var openWindow
    @State private var selection: [String]?
    @State private var message: String?
    @FocusState private var listFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var calendar: Calendar { Calendar.autoupdatingCurrent }

    var body: some View {
        dueItems(on: day)
            .sheet(item: $googleEditor) { GoogleItemEditor(request: $0, writes: writes) }
            .sheet(item: $reminderEditor) { request in
                AppleReminderEditor(reminders: reminders, list: request.list, baseline: request.item)
            }
    }

    private func section(of item: DueOccurrence) -> DueSoonSection? {
        DueSoonSection(group: item.group, deadline: item.deadline, now: now, calendar: calendar)
    }

    private func dueItems(on day: GoogleDay) -> some View {
        let status = google.status(.tasks)
        let placed = DueOccurrence.placed(google: google, reminders: reminders, canvas: canvas,
                                          preferences: model.state.effectiveCanvas, now: now, calendar: calendar)
        let current = placed.filter { $0.group != .past }
        let shown = filter.map { filter in
            current.filter { filter.includes($0.deadline, group: $0.group, zone: calendar.timeZone) }
        } ?? current
        let past = filter == nil ? placed.filter { $0.group == .past } : []
        let sections = DueSoonSection.grouped(shown, by: section(of:))
        var budget = showingAll || filter != nil ? Int.max : Self.visibleRows
        let visible = sections.map { section, items -> (DueSoonSection, [DueOccurrence], Int) in
            let rows = Array(items.prefix(max(0, budget)))
            budget -= rows.count
            return (section, rows, items.count)
        }.filter { !$0.1.isEmpty }
        let order = visible.flatMap(\.1)
        let hidden = shown.count - order.count
        let pending = TaskOccurrence.pending(in: writes.entries)
        let stale = staleSince
        return VStack(alignment: .leading, spacing: 0) {
            JSectionHeader(title: "Due Soon", count: current.isEmpty ? nil : current.count) {
                Button("Tasks") { open(.tasks) }.buttonStyle(.link)
                if reminders.isShown { Button("Reminders") { open(.reminders) }.buttonStyle(.link) }
                captureMenu(due: day)
            }
            .id(Self.anchor)
            .padding(.bottom, JSpace.xs)
            if let filter { filterLine(filter, count: shown.count) }
            if let stale { staleLine(since: stale) }
            if status.connected && (status.message != nil || status.requiresConsent) {
                GoogleStatusLine(status: status)
            }
            if reminders.isShown, let message = reminders.message {
                Text(message).font(JFont.caption).foregroundStyle(.secondary)
            }
            if canvas.failure != nil || !canvas.isStale(at: now) { CanvasStatusLine(canvas: canvas, now: now) }
            if let message { Label(message, systemImage: "info.circle").font(JFont.caption).foregroundStyle(.secondary) }
            if shown.isEmpty { emptyState(filtered: filter != nil, stale: stale != nil) }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(visible, id: \.0) { section, items, count in
                    JGroupLabel(title: section.title, count: count,
                                color: section == .overdue ? JColor.overdue : .secondary)
                    ForEach(items) { item in
                        dueRow(item, on: day, pending: pending)
                            .background { selectionMark(item) }
                            .id(item.id)
                            .transition(.jRowExit)
                    }
                }
            }
            .focusable(!order.isEmpty)
            .focused($listFocused)
            .focusEffectDisabled()
            .onKeyPress(.downArrow) { move(by: 1, in: order) }
            .onKeyPress(.upArrow) { move(by: -1, in: order) }
            .onKeyPress(.return) { perform(.open, in: order) }
            .onKeyPress(.space) { perform(.focus, in: order) }
            .onKeyPress(characters: .init(charactersIn: "pP"), phases: .down) { press in
                press.modifiers.isEmpty ? perform(.plan, in: order) : .ignored
            }
            .onKeyPress(.escape) {
                guard !Self.editingText, selection != nil else { return .ignored }
                selection = nil
                return .handled
            }
            .onChange(of: listFocused) { _, focused in
                if focused, selection.map({ id in !order.contains { $0.id == id } }) ?? true { select(order.first?.id) }
            }
            .onChange(of: order.map(\.id)) { old, new in keepSelection(old: old, new: new) }
            .background { markDoneShortcut(order) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Due Soon items")
            .accessibilityHint("Arrow keys move between items. Return opens, Space starts focus, P plans study time and Command-D marks Done.")
            if hidden > 0 || showingAll && filter == nil && shown.count > Self.visibleRows {
                Button(showingAll ? "Show fewer" : "\(hidden) more") {
                    withAnimation(JMotion.standard(reduceMotion)) { showingAll.toggle() }
                }
                .buttonStyle(.link)
                .padding(.top, JSpace.s)
            }
            if !past.isEmpty {
                JDisclosure(title: "Past", count: past.count) {
                    Text("Missed more than 48 hours ago. Canvas doesn’t report submissions, so mark these Done if you finished them.")
                        .font(JFont.caption).foregroundStyle(.secondary).padding(.vertical, JSpace.xs)
                    ForEach(past) { item in dueRow(item, on: day, pending: pending).transition(.jRowExit) }
                }
            }
            if filter == nil { CanvasDoneGroup(canvas: canvas, model: model, now: now) }
        }
        .animation(JMotion.standard(reduceMotion), value: placed.map(\.id))
        .animation(JMotion.standard(reduceMotion), value: filter)
    }

    // MARK: Rows

    @ViewBuilder
    private func dueRow(_ item: DueOccurrence, on day: GoogleDay, pending: [[String]: GoogleMutation]) -> some View {
        switch item.source {
        case .task(let task):
            WorkspaceTaskRow(task: task, today: day, pending: pending[task.id], writes: writes,
                             focusTask: focusTask, planTask: { _ in planStudy(item) }, compact: true) { googleEditor = $0 }
        case .reminder(let reminder):
            WorkspaceReminderRow(reminders: reminders, item: reminder.item, list: reminder.list, compact: true) {
                reminderEditor = .init(list: reminder.list, item: reminder.item)
            }
        case .canvas(let canvasItem, let connection):
            CanvasDueRow(item: canvasItem, connection: connection, now: now, model: model, past: item.group == .past) {
                planStudy(item)
            }
        }
    }

    @ViewBuilder private func selectionMark(_ item: DueOccurrence) -> some View {
        if listFocused, selection == item.id {
            RoundedRectangle(cornerRadius: JRadius.row)
                .fill(JColor.accent.opacity(0.12))
                .overlay { RoundedRectangle(cornerRadius: JRadius.row).strokeBorder(JColor.accent.opacity(0.55)) }
                .accessibilityHidden(true)
        }
    }

    // MARK: Keyboard

    private enum RowAction { case open, focus, done, plan }

    private func select(_ id: [String]?) {
        selection = id
        if let id { reveal(id) }
    }

    /// Text fields inside the list, such as Rename, keep their own keys.
    private static var editingText: Bool { NSApp.keyWindow?.firstResponder is NSText }

    private func move(by step: Int, in order: [DueOccurrence]) -> KeyPress.Result {
        guard !Self.editingText, !order.isEmpty else { return .ignored }
        let index = selection.flatMap { id in order.firstIndex { $0.id == id } }
        let next = index.map { min(max(0, $0 + step), order.count - 1) } ?? (step > 0 ? 0 : order.count - 1)
        select(order[next].id)
        return .handled
    }

    /// After a row leaves (Done or completed), select its neighbour so keyboard work can continue.
    private func keepSelection(old: [[String]], new: [[String]]) {
        guard let selection, !new.contains(selection) else { return }
        guard let index = old.firstIndex(of: selection) else {
            self.selection = nil
            return
        }
        let following = old[(index + 1)...].first { new.contains($0) }
        let preceding = old[..<index].last { new.contains($0) }
        self.selection = following ?? preceding
    }

    private func selected(in order: [DueOccurrence]) -> DueOccurrence? {
        selection.flatMap { id in order.first { $0.id == id } }
    }

    /// Keys that do nothing for the selected row, or arrive while a text field is being edited, pass through.
    private func perform(_ action: RowAction, in order: [DueOccurrence]) -> KeyPress.Result {
        guard !Self.editingText, let item = selected(in: order) else { return .ignored }
        return perform(action, on: item) ? .handled : .ignored
    }

    /// Returns false when the action doesn't apply to the item, so the key isn't swallowed.
    @discardableResult
    private func perform(_ action: RowAction, on item: DueOccurrence) -> Bool {
        switch (item.source, action) {
        case (.task(let task), .open):
            message = nil
            openTask(task.link)
        case (.task(let task), .focus):
            guard let focusTask else { return false }
            message = nil
            focusTask(task)
        case (.task(let task), .done):
            guard writes.canComplete(task) else { return false }
            message = nil
            Task {
                if !(await writes.complete(task)) { message = writes.message ?? "The task couldn’t be completed." }
            }
        case (.canvas(let canvasItem, _), .open):
            message = nil
            if canvasItem.openURL != nil { CanvasDueItems.openLink(canvasItem) } else { open(.calendar) }
        case (.canvas(let canvasItem, let connection), .focus):
            guard model.canStartFocus else { return false }
            message = nil
            model.startFocus(canvas: canvasItem, connection: connection)
        case (.canvas(let canvasItem, let connection), .done):
            message = nil
            withAnimation(JMotion.standard(reduceMotion)) {
                model.setCanvasDone(true, uid: canvasItem.doneKey, connection: connection)
            }
        case (.reminder(let reminder), .open):
            guard reminders.canWrite(reminder.list) else { return false }
            message = nil
            reminderEditor = .init(list: reminder.list, item: reminder.item)
        case (.reminder, .focus): return false
        case (.reminder(let reminder), .done):
            guard reminders.canWrite(reminder.list) else { return false }
            message = nil
            var fields = reminder.item.fields
            fields.complete = true
            if !reminders.save(listID: reminder.list.id, baseline: reminder.item, fields: fields) {
                message = reminders.message ?? "The reminder couldn’t be completed."
            }
        case (_, .plan):
            message = nil
            planStudy(item)
        }
        return true
    }

    /// ⌘D marks the selected row Done. It is a key equivalent, so it only exists while the list has focus
    /// and no text field (such as an inline Rename) is being edited.
    @ViewBuilder private func markDoneShortcut(_ order: [DueOccurrence]) -> some View {
        if listFocused, !Self.editingText, let item = selected(in: order) {
            Button("Mark Selected Done") {
                guard !Self.editingText else { return }
                perform(.done, on: item)
            }
                .keyboardShortcut("d", modifiers: .command)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    // MARK: Filter, stale and empty states

    private func filterLine(_ filter: DueSoonFilter, count: Int) -> some View {
        HStack(spacing: JSpace.s) {
            Label(Self.filterTitle(filter, calendar: calendar), systemImage: "line.3.horizontal.decrease.circle")
                .font(JFont.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Text(count, format: .number).font(JFont.caption.monospacedDigit()).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Spacer(minLength: JSpace.s)
            Button("Show All") { self.filter = nil }.buttonStyle(.link).font(JFont.caption)
                .accessibilityLabel("Show all due items")
        }
        .padding(.bottom, JSpace.xs)
        .accessibilityElement(children: .contain)
    }

    static func filterTitle(_ filter: DueSoonFilter, calendar: Calendar) -> String {
        switch filter {
        case .overdue: return "Showing overdue"
        case .day(let day):
            switch DueWork.dayOffset(of: day, now: .now, calendar: calendar) {
            case 0: return "Showing today"
            case 1: return "Showing tomorrow"
            default:
                let date = day.start(in: calendar) ?? .now
                return "Showing " + date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
            }
        }
    }

    /// The oldest stale source: Google Tasks after an hour without a sync, Canvas after two missed refreshes.
    private var staleSince: Date? {
        var updates: [(updated: Date, staleAfter: TimeInterval)] = []
        let tasks = google.status(.tasks)
        if tasks.connected, !tasks.busy, let synced = tasks.snapshot?.syncedAt {
            updates.append((synced, TodayGlance.tasksStaleAfter))
        }
        if canvas.connected, canvas.failure == nil, !canvas.refreshing, let fetched = canvas.snapshot?.fetchedAt {
            updates.append((fetched, 2 * CanvasConnection.interval))
        }
        return TodayGlance.staleSince(updates, now: now)
    }

    private func staleLine(since: Date) -> some View {
        HStack(spacing: JSpace.s) {
            Label("Due items last updated \(since.formatted(.relative(presentation: .named)))",
                  systemImage: "clock.arrow.circlepath")
                .font(JFont.caption).foregroundStyle(.secondary)
            Spacer(minLength: JSpace.s)
            Button("Refresh", action: refreshSources).buttonStyle(.link).font(JFont.caption)
                .accessibilityLabel("Refresh due items")
        }
        .padding(.bottom, JSpace.xs)
    }

    private func refreshSources() {
        if google.status(.tasks).connected { google.refresh(.tasks) }
        if canvas.connected { canvas.refresh() }
    }

    @ViewBuilder private func emptyState(filtered: Bool, stale: Bool) -> some View {
        let connected = google.status(.tasks).connected || canvas.connected || !reminders.shownLists.isEmpty
        let empty = TodayGlance.empty(hasSources: connected,
                                      loading: DueSoonEmptyState.loading(google: google, reminders: reminders, canvas: canvas),
                                      hasItems: false)
        Group {
            if filtered, let filter {
                emptyMessage(symbol: "checkmark.circle", title: Self.emptyFilterTitle(filter, calendar: calendar),
                             detail: nil) {
                    Button("Show All") { self.filter = nil }
                }
            } else {
                switch empty {
                case .loading?:
                    HStack(spacing: JSpace.s) {
                        ProgressView().controlSize(.small)
                        Text("Loading due items").font(JFont.secondary).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                case .firstRun?:
                    emptyMessage(symbol: "person.crop.circle.badge.plus", title: "Connect your work",
                                 detail: "Google Tasks, Canvas and Reminders fill Today with what’s due.") {
                        HStack(spacing: JSpace.s) {
                            Button("Run Setup…") { openWindow(id: SetupCoordinator.windowID) }
                            SettingsLink { Text("Open Settings") }
                        }
                    }
                case .caughtUp?, nil:
                    if stale {
                        emptyMessage(symbol: "clock.arrow.circlepath", title: "Nothing due, as of the last update",
                                     detail: "Refresh to check for new work.") {
                            Button("Refresh", action: refreshSources)
                        }
                    } else {
                        emptyMessage(symbol: "checkmark.seal", title: "All caught up",
                                     detail: "Nothing due in the next week.") {
                            Button("Open Calendar") { open(.calendar) }
                        }
                    }
                }
            }
        }
        .padding(.vertical, JSpace.s)
    }

    private static func emptyFilterTitle(_ filter: DueSoonFilter, calendar: Calendar) -> String {
        switch filter {
        case .overdue: return "Nothing overdue"
        case .day(let day):
            switch DueWork.dayOffset(of: day, now: .now, calendar: calendar) {
            case 0: return "Nothing else due today"
            case 1: return "Nothing due tomorrow"
            default:
                let date = day.start(in: calendar) ?? .now
                return "Nothing due " + date.formatted(.dateTime.weekday(.wide))
            }
        }
    }

    private func emptyMessage<Action: View>(symbol: String, title: String, detail: String?,
                                            @ViewBuilder action: () -> Action) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: JSpace.s) {
            Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(JFont.secondary.weight(.medium))
                if let detail { Text(detail).font(JFont.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: JSpace.s)
            action().controlSize(.small)
        }
    }

    @ViewBuilder private func captureMenu(due: GoogleDay) -> some View {
        let tasks = google.status(.tasks).snapshot?.taskLists.filter { google.reads(.tasks, $0.id) && writes.canEditTasks($0) } ?? []
        let lists = reminders.shownLists.filter { reminders.canWrite($0) }
        if !tasks.isEmpty || !lists.isEmpty {
            Menu {
                if !tasks.isEmpty {
                    Section("Task due today") {
                        ForEach(tasks) { list in
                            Button(list.displayTitle) {
                                googleEditor = .init(source: .tasks, collection: list.id, baseline: nil,
                                                     initialDue: due, collectionTitle: list.displayTitle)
                            }
                        }
                    }
                }
                if !lists.isEmpty {
                    Section("New reminder") {
                        ForEach(lists) { list in Button(list.title) { reminderEditor = .init(list: list) } }
                    }
                }
            } label: { Image(systemName: "plus") }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Quick capture")
                .help("Quick capture")
        }
    }
}

extension GoogleWrites {
    /// Today can complete an open, unassigned task whose list is writable and has no queued change.
    func canComplete(_ task: TaskOccurrence) -> Bool {
        task.item.assigned == false && canEditTasks(task.list)
            && canQueue(.tasks, task.list.id, baseline: task.item.version)
            && TaskOccurrence.pending(in: entries)[task.id] == nil
    }

    /// Queue completion through the reviewed write path. Returns false when nothing was queued.
    func complete(_ task: TaskOccurrence) async -> Bool {
        guard canComplete(task) else { return false }
        var fields = task.item.fields
        fields.completed = true
        return await enqueue(source: .tasks, collectionID: task.list.id, baseline: task.item.version, desired: .task(fields))
    }
}

/// The empty state shared by Today and the notch. It considers every enabled source (ADR 0009).
enum DueSoonEmptyState {
    @MainActor
    static func loading(google: GoogleConnections, reminders: AppleReminders, canvas: CanvasConnection) -> Bool {
        let status = google.status(.tasks)
        return !google.ready || status.busy && status.snapshot == nil || reminders.isShown && reminders.refreshing
            || (canvas.connected && canvas.snapshot == nil && canvas.refreshing)
    }

    /// Any task list, Canvas feed or shown reminder list is available.
    @MainActor
    static func hasSources(google: GoogleConnections, reminders: AppleReminders, canvas: CanvasConnection) -> Bool {
        !google.visibleTaskLists.isEmpty || canvas.snapshot != nil || !reminders.shownLists.isEmpty
    }

    @MainActor
    static func message(google: GoogleConnections, reminders: AppleReminders, canvas: CanvasConnection) -> String {
        if loading(google: google, reminders: reminders, canvas: canvas) { return "Loading due items" }
        return hasSources(google: google, reminders: reminders, canvas: canvas)
            ? "Nothing due in the next week" : "No task lists, reminders or Canvas connected"
    }
}

/// One due item from any source, with its Due Soon group.
struct DueOccurrence: Identifiable {
    enum Source {
        case task(TaskOccurrence)
        case reminder(ReminderOccurrence)
        case canvas(CanvasItem, UUID)
    }

    let source: Source
    let deadline: DueDeadline
    let group: DueWork.Group

    var id: [String] {
        switch source {
        case .task(let task): return ["task"] + task.id
        case .reminder(let reminder): return ["reminder"] + reminder.id
        case .canvas(let item, let connection): return ["canvas", connection.uuidString, item.uid]
        }
    }

    var title: String {
        switch source {
        case .task(let task): return task.title
        case .reminder(let reminder): return reminder.item.fields.title
        case .canvas(let item, _): return item.displayTitle
        }
    }

    /// Open items from every enabled source placed in Due Soon groups, in deadline order. Excludes items beyond the
    /// week and Canvas items resolved by the baseline.
    @MainActor
    static func placed(google: GoogleConnections, reminders: AppleReminders, canvas: CanvasConnection,
                       preferences: CanvasPreferences, now: Date, calendar: Calendar) -> [DueOccurrence] {
        let tasks = TaskOccurrence.from(google.visibleTaskLists).compactMap { task -> DueOccurrence? in
            guard !task.item.completed, let due = task.item.due,
                  let group = DueWork.group(for: .day(due), now: now, calendar: calendar) else { return nil }
            return .init(source: .task(task), deadline: .day(due), group: group)
        }
        let reminderItems = reminders.shownLists.flatMap { list in
            list.items.compactMap { item -> DueOccurrence? in
                guard !item.fields.complete, let due = item.fields.due?.localDay,
                      let group = DueWork.group(for: .day(due), now: now, calendar: calendar) else { return nil }
                return .init(source: .reminder(.init(list: list, item: item)), deadline: .day(due), group: group)
            }
        }
        let canvasItems = CanvasDueItems.placed(canvas: canvas, preferences: preferences, now: now, calendar: calendar)
            .map { DueOccurrence(source: .canvas($0.item, $0.connection), deadline: $0.item.deadline, group: $0.group) }
        return (tasks + reminderItems + canvasItems)
            .filter { $0.group.isDueSoon }
            .sorted { DueWork.precedes(($0.deadline, $0.title), ($1.deadline, $1.title), in: calendar.timeZone) }
    }
}

/// The Focus page: large centered digits inside a progress ring in the phase color, the session intent or linked item
/// with its course chip, Pomodoro round dots and phase, today's focus from history, and presets while idle.
///
/// Hierarchy, top to bottom: mode or phase, the ring and digits (the one dominant element), the objective, round
/// and next interval, actions, then today's totals. The ring and digits follow the model's display clock, which
/// ticks at most once per second and only while a timer surface is visible.
struct FocusPage: View {
    let model: ProductivityModel
    let canvas: CanvasConnection
    var openTask: ((FocusTaskLink) -> Void)? = nil
    @State private var selectedMode: FocusMode = .focus
    @State private var customMinutes: Int?
    @State private var selectingCustom = false
    @State private var intent = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var timer: FocusTimer { model.state.timer }
    private var settings: FocusSettings { model.state.settings }
    private var mode: FocusMode { timer.phase == .idle ? selectedMode : timer.mode }
    private var presets: [Int] { settings.presets }
    private var color: Color { timer.phase == .idle ? JColor.focus : timer.phaseColor }

    var body: some View {
        ScrollView {
            VStack(spacing: JSpace.xl) {
                header
                readout
                linkedItem
                if timer.phase == .idle { idleSetup }
                FocusActions(model: model, startTitle: mode == .focus ? "Start focus" : "Start Pomodoro", start: start)
                todayStats
                FocusInsightsSection(model: model)
                if let error = model.storageError { StorageNotice(message: error, retry: model.retryStorage) }
            }
            .frame(maxWidth: 560)
            .padding(.horizontal, JSpace.xl)
            .padding(.vertical, JSpace.xxl)
            .frame(maxWidth: .infinity)
        }
        .animation(JMotion.slow(reduceMotion), value: color)
        .background(TodayWindowVisibility { visible in model.setDashboardTimeVisible(visible) })
        .onAppear {
            selectedMode = timer.mode
            model.refreshFocusToday()
        }
        .onChange(of: timer.mode) { _, mode in selectedMode = mode }
        .onDisappear { model.setDashboardTimeVisible(false) }
    }

    private var header: some View {
        VStack(spacing: JSpace.s) {
            if timer.phase == .idle {
                Picker("Session mode", selection: $selectedMode) {
                    Text("Focus").tag(FocusMode.focus)
                    Text("Pomodoro").tag(FocusMode.pomodoro)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .accessibilityLabel("Session mode")
            } else {
                Label(timer.headline, systemImage: timer.symbol)
                    .font(JFont.headline).foregroundStyle(color)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .accessibilityAddTraits(.isHeader)
            }
        }
    }

    @ViewBuilder private var readout: some View {
        let seconds = timer.phase == .idle ? idleSeconds : (model.liveRemainingSeconds ?? model.remainingSeconds)
        VStack(spacing: JSpace.m) {
            ZStack {
                FocusProgressRing(fraction: fraction(seconds), color: color, showsProgress: timer.phase != .idle)
                VStack(spacing: JSpace.xs) {
                    if timer.phase == .completed {
                        Text(completionSummary).font(JFont.timer(30)).foregroundStyle(color)
                            .multilineTextAlignment(.center).minimumScaleFactor(0.6)
                    } else {
                        TimerDigits(seconds: seconds, size: 72, color: color)
                    }
                    if let status = ringStatus {
                        Text(status).font(JFont.secondary).foregroundStyle(.secondary).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
                .padding(.horizontal, JSpace.xxl + JSpace.s)
            }
            .frame(maxWidth: 300)
            .aspectRatio(1, contentMode: .fit)
            if timer.mode == .pomodoro, timer.phase != .idle {
                PomodoroRoundDots(timer: timer)
            }
            if let next = timer.nextDescription(settings: settings) {
                Text("Next · \(next)").font(JFont.secondary).foregroundStyle(.secondary)
            }
        }
    }

    /// "Ends at 3:45 PM" from the persisted deadline while running, so an extension moves it immediately.
    private var ringStatus: String? {
        switch timer.phase {
        case .running: model.focusEndDate.map { "Ends at \($0.formatted(date: .omitted, time: .shortened))" }
        case .paused: "Paused"
        case .idle, .completed: nil
        }
    }

    private func fraction(_ seconds: Int) -> Double {
        if timer.phase == .completed { return 1 }
        return timer.duration > 0 ? (timer.duration - Double(seconds)) / timer.duration : 0
    }

    @ViewBuilder private var linkedItem: some View {
        if let objective = timer.objective {
            VStack(spacing: JSpace.s) {
                Text(objective).font(JFont.title).multilineTextAlignment(.center).lineLimit(3)
                    .accessibilityLabel("Working on: \(objective)")
                HStack(spacing: JSpace.s) {
                    if let link = timer.linkedCanvas {
                        JChip.course(link.courseCode, courseID: link.courseID, preferences: model.state.effectiveCanvas)
                    }
                    if let link = timer.linkedTask {
                        JChip(text: "Google Tasks", color: JColor.googleTasks)
                        if let openTask { Button("Open task") { openTask(link) }.buttonStyle(.link) }
                    }
                    if let link = timer.linkedCanvas, link.connection == canvas.connectionID,
                       let item = canvas.snapshot?.items.first(where: { $0.uid == link.uid }), item.openURL != nil {
                        Button("Open in Canvas") { CanvasDueItems.openLink(item) }.buttonStyle(.link)
                    }
                }
            }
        }
    }

    @ViewBuilder private var idleSetup: some View {
        VStack(spacing: JSpace.m) {
            TextField("What are you working on?", text: $intent)
                .textFieldStyle(.roundedBorder)
                .font(JFont.body)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
                .onSubmit(start)
                .onChange(of: intent) { _, value in
                    if value.count > Self.intentLimit { intent = String(value.prefix(Self.intentLimit)) }
                }
                .accessibilityLabel("Session intent")
                .accessibilityHint("Optional. Saved with this session. Press Return to start.")
            if mode == .focus {
                ViewThatFits(in: .horizontal) {
                    presetPicker.pickerStyle(.segmented).fixedSize()
                    presetPicker.pickerStyle(.menu).fixedSize()
                }
                if selectingCustom || !presets.contains(customMinutes ?? settings.focusMinutes) {
                    NumericSetting(title: "Focus duration", value: customSelection, bounds: 1...180, suffix: "min")
                        .frame(maxWidth: 260)
                }
            } else {
                VStack(spacing: JSpace.xs) {
                    Text("\(settings.rounds) rounds · \(settings.pomodoroMinutes) min focus")
                    Text("\(settings.shortBreakMinutes) min short break · \(settings.longBreakMinutes) min final break")
                    Text((settings.automaticallyStarts(.shortBreak) ? "Automatic breaks" : "Manual breaks")
                         + " · " + (settings.automaticallyStarts(.focus) ? "Automatic focus" : "Manual focus"))
                        .foregroundStyle(.secondary)
                }
                .font(JFont.secondary)
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder private var todayStats: some View {
        if let today = model.focusToday {
            HStack(spacing: JSpace.l) {
                Label("\(today.focusedMinutes) min focused today", systemImage: "chart.bar.fill")
                Label("\(today.intervals) \(today.intervals == 1 ? "session" : "sessions")", systemImage: "scope")
            }
            .font(JFont.secondary).foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        }
    }

    private var completionSummary: String {
        if timer.upcomingInterval != nil { return "Ready when you are" }
        if timer.mode == .pomodoro { return "Cycle finished" }
        return Duration.seconds(Int(timer.duration)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide)) + " of focus"
    }

    private var presetPicker: some View {
        Picker("Focus length", selection: focusSelection) {
            ForEach(presets, id: \.self) { preset in Text("\(preset) min").tag(Optional(preset)) }
            Text("Custom").tag(nil as Int?)
        }
        .labelsHidden()
        .accessibilityLabel("Focus duration preset")
    }

    private var focusSelection: Binding<Int?> {
        Binding(
            get: {
                let value = customMinutes ?? settings.focusMinutes
                return presets.contains(value) && !selectingCustom ? value : nil
            },
            set: { newValue in
                selectingCustom = newValue == nil
                customMinutes = newValue ?? (customMinutes ?? settings.focusMinutes)
            }
        )
    }

    private var customSelection: Binding<Int> {
        Binding(get: { customMinutes ?? settings.focusMinutes }, set: { customMinutes = $0; selectingCustom = true })
    }

    private var idleSeconds: Int {
        (mode == .focus ? (customMinutes ?? settings.focusMinutes) : settings.pomodoroMinutes) * 60
    }

    /// Matches the objective length ``FocusTimer`` keeps.
    private static let intentLimit = 160

    private func start() {
        guard model.canStartFocus else { return }
        let objective = intent.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = objective.isEmpty ? nil : objective
        if mode == .pomodoro {
            model.startPomodoro(objective: label)
        } else {
            model.startFocus(minutes: customMinutes ?? settings.focusMinutes, objective: label)
        }
        intent = ""
    }
}

/// A progress ring around the Focus digits. It changes only when the displayed second changes.
private struct FocusProgressRing: View {
    let fraction: Double
    let color: Color
    let showsProgress: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var clamped: Double { min(1, max(0, fraction)) }

    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(contrast == .increased ? 0.4 : 0.16), lineWidth: 10)
            if showsProgress {
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(color, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(JMotion.tick(reduceMotion), value: clamped)
            }
        }
        .padding(5)
        .accessibilityElement()
        .accessibilityLabel("Session progress")
        .accessibilityValue("\(Int((clamped * 100).rounded())) percent")
        .accessibilityHidden(!showsProgress)
    }
}

/// Pomodoro rounds as dots: filled for finished focus, ringed for the current round.
private struct PomodoroRoundDots: View {
    let timer: FocusTimer
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let finished = timer.completedFocusRounds
        HStack(spacing: JSpace.s) {
            HStack(spacing: 6) {
                ForEach(1...max(1, timer.totalRounds), id: \.self) { index in
                    Circle()
                        .fill(index <= finished ? JColor.focus : JColor.focus.opacity(contrast == .increased ? 0.35 : 0.18))
                        .overlay {
                            if index == timer.round && index > finished {
                                Circle().strokeBorder(JColor.focus, lineWidth: 1.5)
                            }
                        }
                        .frame(width: 9, height: 9)
                }
            }
            Text("Round \(timer.round) of \(timer.totalRounds)")
                .font(JFont.secondary).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Round \(timer.round) of \(timer.totalRounds)")
        .accessibilityValue("\(finished) of \(timer.totalRounds) focus intervals finished")
    }
}

/// Today's compact Focus section for the right column.
struct TodayFocusSection: View {
    let model: ProductivityModel
    let open: (WorkspacePage) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var timer: FocusTimer { model.state.timer }

    var body: some View {
        VStack(alignment: .leading, spacing: JSpace.s) {
            JSectionHeader(title: "Focus") {
                Button("Focus Timers") { open(.focus) }.buttonStyle(.link)
            }
            if timer.phase == .idle {
                HStack(spacing: JSpace.s) {
                    Button("Start \(model.state.settings.focusMinutes) min", systemImage: "play.fill") { model.startFocus() }
                        .buttonStyle(.glassProminent)
                    Menu("Presets") {
                        ForEach(model.state.settings.presets, id: \.self) { minutes in
                            Button("\(minutes) min") { model.startFocus(minutes: minutes) }
                        }
                        Divider()
                        Button("Pomodoro · \(model.state.settings.pomodoroMinutes) min", action: model.startPomodoro)
                    }
                    .fixedSize()
                }
                .disabled(!model.canStartFocus)
                .controlSize(.small)
            } else {
                let seconds = model.liveRemainingSeconds ?? model.remainingSeconds
                HStack(alignment: .firstTextBaseline) {
                    Label(timer.headline, systemImage: timer.symbol).font(JFont.caption.weight(.semibold))
                        .foregroundStyle(timer.phaseColor)
                    Spacer()
                    if timer.mode == .pomodoro {
                        Text("Round \(timer.round) of \(timer.totalRounds)").font(JFont.caption).foregroundStyle(.secondary)
                    }
                }
                if let objective = timer.objective {
                    Text(objective).font(JFont.secondary).lineLimit(2)
                }
                if timer.phase == .completed {
                    Text(timer.completionTitle).font(JFont.title).foregroundStyle(timer.phaseColor)
                } else {
                    TimerDigits(seconds: seconds, size: 34, color: timer.phaseColor, alignment: .leading)
                    JPhaseProgress(fraction: timer.duration > 0 ? (timer.duration - Double(seconds)) / timer.duration : 0,
                                   color: timer.phaseColor, height: 4)
                }
                FocusActions(model: model, startTitle: "Start focus", start: model.startFocus, controlSize: .small)
            }
        }
        .animation(JMotion.slow(reduceMotion), value: timer.phaseColor)
        .background(TodayWindowVisibility { visible in model.setDashboardTimeVisible(visible) })
        .onDisappear { model.setDashboardTimeVisible(false) }
    }
}

struct WorkspaceCountdownPanel: View {
    let model: ProductivityModel
    @State private var editor: CountdownEditorState?
    @State private var completion: CompletionFilter = .open
    @State private var windowVisible = false

    /// Cardless like the other pages (2.5): a control row, then grouped sections of hover rows.
    var body: some View {
        VStack(alignment: .leading, spacing: JSpace.m) {
            HStack(spacing: JSpace.m) {
                Picker("Countdown status", selection: $completion) {
                    Text("Active").tag(CompletionFilter.open)
                    Text("Completed").tag(CompletionFilter.completed)
                    Text("All").tag(CompletionFilter.all)
                }.pickerStyle(.segmented).labelsHidden().accessibilityLabel("Countdown status").fixedSize()
                Spacer(minLength: JSpace.xs)
                Button("New Countdown…", systemImage: "plus") { editor = .init(countdown: nil) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            if let error = model.storageError {
                StorageNotice(message: error, retry: model.retryStorage)
            }
            DeadlineList(model: model, ticks: windowVisible, completion: completion, grouped: true) {
                editor = .init(countdown: $0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TodayWindowVisibility { windowVisible = $0 })
        .sheet(item: $editor) { CountdownEditor(entry: $0, model: model) }
    }
}

struct FocusActions: View {
    let model: ProductivityModel
    let startTitle: String
    let start: () -> Void
    var controlSize: ControlSize = .large

    private var timer: FocusTimer { model.state.timer }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 9) { actions }
            VStack(alignment: .leading, spacing: 8) { actions }
        }
        .controlSize(controlSize)
    }

    @ViewBuilder private var actions: some View {
        switch timer.phase {
        case .idle:
            primary(startTitle, icon: "play.fill", action: start)
        case .running:
            primary("Pause", icon: "pause.fill", action: model.pause)
            sessionControls
        case .paused:
            primary("Resume", icon: "play.fill", action: model.resume)
            sessionControls
        case .completed:
            if let interval = timer.nextPomodoroInterval(settings: model.state.settings) {
                primary("Start \(interval.title.lowercased())", icon: "play.fill", action: model.advance)
                Button("Stop", action: model.reset)
            } else {
                primary("Done", icon: "checkmark", action: model.reset)
            }
        }
    }

    /// Large controls keep the frequent actions visible and move the rare ones into More. Every control is reachable
    /// with Tab, and the frequent ones have shortcuts: ⌘↩ primary, ⇧⌘= add 5 minutes (Focus menu), ⇧⌘→ skip, ⌘. stop.
    @ViewBuilder private var sessionControls: some View {
        if controlSize == .large {
            extendButton
            if timer.mode == .pomodoro {
                Button("Skip", systemImage: "forward.end.fill", action: model.skip)
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .shift])
                    .help("Skip this phase (⇧⌘→). Skipped focus does not count toward a break.")
            }
            Button("Stop", systemImage: "stop.fill", action: model.reset)
                .keyboardShortcut(".", modifiers: .command)
                .help("Stop the session (⌘.)")
            Menu("More", systemImage: "ellipsis.circle") {
                Button("Restart phase", systemImage: "arrow.counterclockwise", action: model.restartInterval)
                if timer.mode == .pomodoro {
                    Button("Restart cycle", systemImage: "repeat", action: model.restartCycle)
                }
            }
            .labelStyle(.iconOnly).fixedSize()
            .accessibilityLabel("More session actions")
            .help("Restart the phase or cycle")
        } else {
            Menu("Session") {
                Section("Add time") { extendItems }
                Divider()
                if timer.mode == .pomodoro {
                    Button("Skip phase", action: model.skip)
                    Button("Restart cycle", action: model.restartCycle)
                }
                Button("Restart phase", action: model.restartInterval)
                Button("Stop", action: model.reset)
            }.fixedSize()
        }
    }

    /// "+5 min" with a menu of the other lengths (ADR 0012).
    private var extendButton: some View {
        Menu {
            extendItems
        } label: {
            Label("+\(FocusTimer.defaultExtensionMinutes) min", systemImage: "goforward.plus")
        } primaryAction: {
            model.extendFocus()
        }
        .fixedSize()
        .disabled(!model.canExtendFocus)
        .accessibilityLabel("Add \(FocusTimer.defaultExtensionMinutes) minutes")
        .accessibilityHint("Opens other lengths")
        .help("Add \(FocusTimer.defaultExtensionMinutes) minutes to this \(timer.interval == .focus ? "focus" : "break") (⇧⌘=)")
    }

    @ViewBuilder private var extendItems: some View {
        ForEach(FocusTimer.extensionMinutes, id: \.self) { minutes in
            Button(minutes == 1 ? "Add 1 minute" : "Add \(minutes) minutes") { model.extendFocus(by: minutes) }
                .disabled(!model.canExtendFocus)
        }
    }

    private func primary(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.glassProminent)
        .tint(timer.phase == .completed && timer.upcomingInterval == .focus ? JColor.focus : timer.accent)
        .keyboardShortcut(.return, modifiers: .command)
        .help("\(title) (⌘↩)")
    }
}

struct DeadlineList: View {
    let model: ProductivityModel
    let ticks: Bool
    var completion: CompletionFilter = .all
    var grouped = false
    var upcomingOnly = false
    var limit: Int? = nil
    let edit: (Countdown) -> Void

    var body: some View {
        if ticks {
            TimelineView(.everyMinute) { minute in
                if model.state.countdowns.contains(where: { isImminent($0, at: minute.date) }) {
                    TimelineView(.periodic(from: .now, by: 1)) { second in
                        rows(now: second.date)
                    }
                } else {
                    rows(now: minute.date)
                }
            }
        } else {
            rows(now: .now)
        }
    }

    private func isImminent(_ countdown: Countdown, at now: Date) -> Bool {
        let remaining = countdown.target.timeIntervalSince(now)
        return countdown.completedAt == nil && !countdown.isAllDay && remaining > 0 && remaining <= 120
    }

    private func rows(now: Date) -> some View {
        let deadlines = model.state.countdowns.filter { countdown in
            completion.includes(countdown.completedAt != nil)
                && (!upcomingOnly || (countdown.isAllDay ? countdown.daysRemaining(at: now) >= 0 : countdown.target > now))

        }.sorted { lhs, rhs in
            let leftPassed = lhs.daysRemaining(at: now) < 0 || (!lhs.isAllDay && lhs.target <= now)
            let rightPassed = rhs.daysRemaining(at: now) < 0 || (!rhs.isAllDay && rhs.target <= now)
            if leftPassed != rightPassed { return !leftPassed }
            if lhs.target == rhs.target { return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending }
            return leftPassed ? lhs.target > rhs.target : lhs.target < rhs.target
        }
        return VStack(alignment: .leading, spacing: 0) {
            if deadlines.isEmpty {
                Text(upcomingOnly ? "No upcoming countdowns" : "No matching countdowns")
                    .font(JFont.secondary).foregroundStyle(.secondary)
            }
            if grouped {
                let active = deadlines.filter { $0.completedAt == nil }
                let pending = active.filter { !hasPassed($0, at: now) }
                let late = active.filter { hasPassed($0, at: now) }
                let finished = deadlines.filter { $0.completedAt != nil }
                    .sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
                group("Upcoming", symbol: "calendar", items: pending, now: now)
                group("Past due", symbol: "exclamationmark.circle", items: late, now: now)
                group("Completed", symbol: "checkmark.circle", items: finished, now: now)
            } else {
                let preview = Array(deadlines.prefix(limit ?? deadlines.count))
                deadlineRows(preview, now: now)
            }
        }
    }

    private func hasPassed(_ countdown: Countdown, at now: Date) -> Bool {
        countdown.isAllDay ? countdown.daysRemaining(at: now) < 0 : countdown.target <= now
    }

    @ViewBuilder private func group(_ title: String, symbol: String, items: [Countdown], now: Date) -> some View {
        if !items.isEmpty {
            JSectionHeader(title: title, symbol: symbol, count: items.count)
                .padding(.top, JSpace.l).padding(.bottom, JSpace.xs)
            deadlineRows(items, now: now)
        }
    }

    private func deadlineRows(_ deadlines: [Countdown], now: Date) -> some View {
        ForEach(deadlines) { countdown in
            Button { edit(countdown) } label: { DeadlineRow(countdown: countdown, now: now) }
                .buttonStyle(DeadlineRowButtonStyle())
                .accessibilityLabel(countdown.title)
                .accessibilityHint("Edits this countdown")
                .contextMenu {
                    Button("Edit…") { edit(countdown) }
                    Button(countdown.completedAt == nil ? "Complete" : "Reopen") {
                        Task { _ = await model.toggleCountdownCompletion(id: countdown.id) }
                    }
                    .disabled(model.storageError != nil)
                }
        }
    }
}

/// A countdown row: ``jRow()`` padding and hover highlight, plus pressed and keyboard-focus feedback.
private struct DeadlineRowButtonStyle: ButtonStyle {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .jRow()
            .background(
                Color.primary.opacity(configuration.isPressed || focused ? (contrast == .increased ? 0.18 : 0.08) : 0),
                in: .rect(cornerRadius: JRadius.row)
            )
    }
}

private struct DeadlineRow: View {
    let countdown: Countdown
    let now: Date

    private var remaining: Int {
        let seconds = max(0, countdown.target.timeIntervalSince(now)).rounded(.up)
        return Int(min(seconds, Double(Int32.max)))
    }
    private var days: Int { countdown.daysRemaining(at: now) }
    private var passed: Bool { countdown.isAllDay ? days < 0 : countdown.target <= now }

    private var spokenRemaining: String {
        if countdown.completedAt != nil { return "Completed" }
        if passed { return "Deadline passed" }
        if countdown.isAllDay { return days == 0 ? "Today" : daysText(days) }
        return Duration.seconds(remaining).formatted(.units(allowed: [.days, .hours, .minutes, .seconds], width: .wide))
    }

    var body: some View {
        HStack(alignment: .center, spacing: JSpace.s) {
            Image(systemName: countdown.kind.symbol)
                .frame(minWidth: JSpace.l + JSpace.xs)
                .font(JFont.secondary.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(countdown.title)
                    .font(JFont.body.weight(.medium))
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Text(countdown.displayDate)
                    .font(JFont.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: JSpace.s)
            if countdown.completedAt != nil {
                Label("Completed", systemImage: "checkmark.circle").font(JFont.caption).foregroundStyle(.secondary)
            } else {
                DeadlineBadge(seconds: remaining, isDateOnly: countdown.isAllDay, calendarDays: days, isPast: passed)
            }
            Image(systemName: "chevron.right")
                .font(JFont.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(countdown.kind.displayName), \(countdown.displayDate), \(spokenRemaining)")
    }
}

private extension Countdown {
    var zone: TimeZone { TimeZone(identifier: timeZoneID) ?? .current }

    /// "Oct 15 at 10:00 AM": the year only when it isn't this year, the time zone only when it isn't the Mac's.
    var displayDate: String {
        var calendar = Calendar.autoupdatingCurrent
        calendar.timeZone = zone
        var format = Date.FormatStyle().month(.abbreviated).day()
        if calendar.component(.year, from: target) != calendar.component(.year, from: .now) { format = format.year() }
        format.timeZone = zone
        if !isAllDay {
            format = format.hour().minute()
            if zone.secondsFromGMT(for: target) != TimeZone.autoupdatingCurrent.secondsFromGMT(for: target) {
                format = format.timeZone(.specificName(.short))
            }
        }
        return target.formatted(format)
    }

    func daysRemaining(at now: Date) -> Int {
        var calendar = Calendar.autoupdatingCurrent
        calendar.timeZone = zone
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: target)).day ?? 0
    }
}

private extension CountdownKind {
    var displayName: String {
        switch self {
        case .exam: "Exam"
        case .interview: "Interview"
        case .deadline: "Deadline"
        case .assignment: "Assignment"
        case .personal: "Personal event"
        case .custom: "Custom"
        }
    }

    var symbol: String {
        switch self {
        case .exam: "graduationcap"
        case .interview: "person.2"
        case .deadline: "flag"
        case .assignment: "book"
        case .personal: "sparkle"
        case .custom: "hourglass"
        }
    }
}

struct CountdownEditorState: Identifiable {
    let id = UUID()
    let countdown: Countdown?
}

struct CountdownEditor: View {
    let entry: CountdownEditorState
    let model: ProductivityModel
    @State private var draft: Countdown
    @State private var confirmingDelete = false
    @State private var saving = false
    @FocusState private var titleFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(entry: CountdownEditorState, model: ProductivityModel) {
        self.entry = entry
        self.model = model
        _draft = State(initialValue: entry.countdown ?? Countdown(title: "", target: .now.addingTimeInterval(3_600)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(entry.countdown == nil ? "New countdown" : "Edit countdown")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            Form {
                TextField("Title", text: $draft.title)
                    .focused($titleFocused)
                Picker("Category", selection: $draft.kind) {
                    ForEach(CountdownKind.allCases, id: \.self) { kind in Text(kind.displayName).tag(kind) }
                }
                Toggle("Date only", isOn: $draft.isAllDay)
                Toggle("Completed", isOn: Binding(
                    get: { draft.completedAt != nil },
                    set: { draft.completedAt = $0 ? .now : nil }
                ))
                DatePicker(
                    draft.isAllDay ? "Date" : "Date and time",
                    selection: $draft.target,
                    displayedComponents: draft.isAllDay ? [.date] : [.date, .hourAndMinute]
                )
                .environment(\.timeZone, draft.zone)
                Picker("Time zone", selection: zoneSelection) {
                    ForEach(Self.zones, id: \.self) { identifier in
                        Text(identifier.replacingOccurrences(of: "_", with: " ")).tag(identifier)
                    }
                }
            }
            .formStyle(.columns)
            if let error = model.storageError {
                StorageNotice(message: error, retry: model.retryStorage)
            }
            HStack {
                if entry.countdown != nil {
                    Button("Delete…", role: .destructive) { confirmingDelete = true }
                        .disabled(model.storageError != nil)
                }
                Spacer()
                Button("Cancel", action: dismiss.callAsFunction)
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.storageError != nil || normalizedTitle.isEmpty
                              || normalizedTitle.count > Countdown.maximumTitleLength)
                    .help(normalizedTitle.count > Countdown.maximumTitleLength
                          ? "Use a title with at most \(Countdown.maximumTitleLength) characters."
                          : "Save countdown")
            }
            .disabled(saving)
        }
        .padding(24)
        .frame(width: 480)
        .onAppear { titleFocused = true }
        .confirmationDialog("Delete countdown?", isPresented: $confirmingDelete) {
            Button("Delete countdown", role: .destructive) {
                saving = true
                Task {
                    if await model.deleteCountdown(id: draft.id) { dismiss() }
                    saving = false
                }
            }
        } message: {
            Text("“\(draft.title)” will be removed from Today.")
        }
    }

    private static let zones = Set(TimeZone.knownTimeZoneIdentifiers + [TimeZone.current.identifier]).sorted()

    private var normalizedTitle: String {
        draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var zoneSelection: Binding<String> {
        Binding(
            get: { draft.timeZoneID },
            set: { newIdentifier in
                if draft.isAllDay && newIdentifier != draft.timeZoneID {
                    var calendar = Calendar.autoupdatingCurrent
                    calendar.timeZone = draft.zone
                    let parts = calendar.dateComponents([.era, .year, .month, .day], from: draft.target)
                    calendar.timeZone = TimeZone(identifier: newIdentifier) ?? .current
                    if let date = calendar.date(from: parts) { draft.target = date }
                }
                draft.timeZoneID = newIdentifier
            }
        )
    }

    private func save() {
        draft.title = normalizedTitle
        if draft.isAllDay {
            var calendar = Calendar.autoupdatingCurrent
            calendar.timeZone = draft.zone
            draft.target = calendar.startOfDay(for: draft.target)
        }
        saving = true
        Task {
            if await model.saveCountdown(draft) { dismiss() }
            saving = false
        }
    }
}

