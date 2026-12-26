import AppKit
import EaveDomain
import SwiftUI

// Owner: unassigned in Eave 2.6 (primary agent). The expanded Tasks module: due work from every enabled source in
// ADR 0009 groups, completion and quick capture through the authorized outbox (ADR 0004).

extension NotchModuleLayout {
    /// Sized by visible rows, with a bounded scrolling region (ADR 0003).
    static let tasks = NotchModuleLayout(naturalSize: CGSize(width: 448, height: 144), sizesItself: true)
}

struct NotchTasksModule: View {
    let controller: NotchController
    let google: GoogleConnections
    let writes: GoogleWrites
    let reminders: AppleReminders
    let canvas: CanvasConnection
    let nowPlaying: Bool
    @State private var capture = false
    @State private var title = ""
    @State private var destinationID: String?
    @State private var captureDue: NotchTaskDueChoice = .today
    @State private var savingCapture = false
    @State private var captureError: String?
    @FocusState private var editorFocused: Bool

    private var model: ProductivityModel { controller.model }
    private var enabledTaskLists: [GoogleSnapshot.TaskList]? {
        google.status(.tasks).snapshot?.taskLists.filter { google.reads(.tasks, $0.id) }
    }

    private var captureDestinations: [GoogleSnapshot.TaskList] {
        (enabledTaskLists ?? []).filter(writes.canEditTasks)
    }

    private var captureTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canSaveCapture: Bool {
        !savingCapture && !captureTitle.isEmpty && captureDestinations.contains { $0.id == destinationID }
    }

    var body: some View { taskModule(nowPlaying: nowPlaying) }

    private func taskModule(nowPlaying: Bool) -> some View {
        TimelineView(.everyMinute) { context in
            taskModule(on: GoogleDay(context.date, in: .autoupdatingCurrent), now: context.date, nowPlaying: nowPlaying)
        }
    }

    /// Rows shown before "N more in Today". The sizing allowance covers about this many before scrolling.
    private static let taskRowBudget = 8

    private func taskModule(on day: GoogleDay, now: Date, nowPlaying: Bool) -> some View {
        let calendar = Calendar.autoupdatingCurrent
        // The same projection and ADR 0009 groups as Today's Due Soon, across every enabled source. Past stays in Today.
        let placed = DueOccurrence.placed(google: google, reminders: reminders, canvas: canvas,
                                          preferences: model.state.effectiveCanvas, now: now, calendar: calendar)
        let sections = NotchAgenda.dueSections(placed, budget: Self.taskRowBudget) { $0.group }
        let shown = sections.reduce(0) { $0 + $1.items.count }
        let hidden = sections.reduce(0) { $0 + $1.total } - shown
        let height = NotchPanelSizing.tasks(groups: sections.count, rows: max(1, shown + (hidden > 0 ? 1 : 0)),
                                            capturing: capture, nowPlaying: nowPlaying)
        return VStack(alignment: .leading, spacing: JSpace.xs) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if capture {
                        captureForm
                        if let captureError { Text(captureError).font(JFont.caption).foregroundStyle(.notchSecondary) }
                    } else if sections.isEmpty {
                        Text(DueSoonEmptyState.message(google: google, reminders: reminders, canvas: canvas))
                            .font(JFont.secondary).foregroundStyle(.notchSecondary)
                    } else {
                        ForEach(sections, id: \.group) { section in
                            JGroupLabel(title: section.title, count: section.total,
                                        color: section.group == .overdue ? JColor.overdue : .secondary)
                            ForEach(section.items) { dueRow($0, now: now, calendar: calendar) }
                        }
                        if hidden > 0 {
                            Button("\(hidden) more in Today") { controller.open(.today) }
                                .buttonStyle(.link).font(JFont.caption)
                                .padding(.top, JSpace.xs)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }.scrollBounceBehavior(.basedOnSize)
            if !capture {
                HStack {
                    if !savingCapture, let first = captureDestinations.first {
                        Button("Capture task…", systemImage: "plus") {
                            destinationID = first.id
                            captureDue = .today
                            captureError = nil
                            capture = true
                            controller.focusInput()
                            editorFocused = true
                        }
                        .buttonStyle(NotchPillButtonStyle())
                    }
                    if let captureError { Text(captureError).font(JFont.caption).foregroundStyle(.notchSecondary) }
                    Spacer(minLength: 0)
                    NotchWorkspaceButton(controller: controller, page: .tasks)
                        .padding(.trailing, 14)
                }
            }
        }
        .onChange(of: height, initial: true) { _, height in
            controller.sizeExpandedModule(.tasks, height: height)
        }
    }

    /// One due row: title, course, list or Reminders chip, the due time within its group, and an actions menu.
    private func dueRow(_ item: DueOccurrence, now: Date, calendar: Calendar) -> some View {
        let label = NotchAgenda.dueLabel(item.deadline, group: item.group, now: now, calendar: calendar)
        return HStack(spacing: 6) {
            Button { openDue(item) } label: {
                Text(item.title).font(NotchStyle.rowTitle).foregroundStyle(.notchPrimary).lineLimit(1)
            }
            .buttonStyle(.plain)
            .help(item.title)
            dueChip(item)
            Spacer(minLength: JSpace.xs)
            if let label {
                Text(label).font(JFont.caption.monospacedDigit())
                    .foregroundStyle(item.group == .overdue ? AnyShapeStyle(JColor.overdue)
                                                            : AnyShapeStyle(NotchTone.notchSecondary))
                    .lineLimit(1).fixedSize()
            }
            Menu { dueActions(item) } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button).buttonStyle(NotchIconButtonStyle.quiet(size: 22))
                .menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Actions for \(item.title)")
        }
        .frame(minHeight: 22)
        .padding(.leading, 6)
        .notchRow()
        .help(completionHelp(item) ?? "")
        .accessibilityElement(children: .contain)
        .accessibilityLabel([item.title, label].compactMap { $0 }.joined(separator: ", "))
    }

    /// Why a task row offers no Complete action, instead of a permanently disabled menu item.
    private func completionHelp(_ item: DueOccurrence) -> String? {
        guard case .task(let task) = item.source, !writes.canComplete(task) else { return nil }
        return "This task can’t be completed from the notch. Open it in Tasks for details."
    }

    @ViewBuilder private func dueChip(_ item: DueOccurrence) -> some View {
        switch item.source {
        case .task(let task): JChip.taskList(task.list.displayTitle)
        case .reminder(let reminder): JChip(text: reminder.list.title, color: JColor.reminders, accessibilityPrefix: "Reminders")
        case .canvas(let canvasItem, _):
            JChip.course(canvasItem.courseCode, courseID: canvasItem.courseID, preferences: model.state.effectiveCanvas)
        }
    }

    private func openDue(_ item: DueOccurrence) {
        switch item.source {
        case .task(let task): controller.open(.tasks, task: task.link)
        case .reminder: controller.open(.reminders)
        case .canvas(let canvasItem, _):
            if canvasItem.openURL != nil { CanvasDueItems.openLink(canvasItem) } else { controller.open(.today) }
        }
    }

    @ViewBuilder private func dueActions(_ item: DueOccurrence) -> some View {
        switch item.source {
        case .task(let task):
            Button("Open Task") { controller.open(.tasks, task: task.link) }
            Button("Start Focus") { model.startFocus(task: task); controller.select(.focus) }
                .disabled(!model.canStartFocus)
            if writes.canComplete(task) {
                Button("Complete") { complete(task) }
            }
        case .reminder:
            Button("Open Reminders") { controller.open(.reminders) }
        case .canvas(let canvasItem, let connection):
            if canvasItem.openURL != nil { Button("Open in Canvas") { CanvasDueItems.openLink(canvasItem) } }
            Button("Start Focus") {
                model.startFocus(canvas: canvasItem, connection: connection)
                controller.select(.focus)
            }.disabled(!model.canStartFocus)
            Button("Mark Done") { model.setCanvasDone(true, uid: canvasItem.doneKey, connection: connection) }
        }
    }

    /// Completion goes through the same checks and write path as Today (``GoogleWrites/complete(_:)``).
    private func complete(_ task: TaskOccurrence) {
        Task {
            if !(await writes.complete(task)) { captureError = writes.message ?? "The task couldn’t be completed." }
        }
    }

    private var captureForm: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Task title", text: $title)
                    .textFieldStyle(.plain)
                    .font(JFont.secondary)
                    .padding(.horizontal, JSpace.s).padding(.vertical, 5)
                    .background(.notchField, in: .rect(cornerRadius: 8, style: .continuous))
                    .focused($editorFocused)
                    .onSubmit(submitCapture)
                    .onAppear { editorFocused = true }
                Button(savingCapture ? "Saving…" : "Save Task", action: submitCapture)
                    .buttonStyle(NotchPillButtonStyle(prominent: true))
                    .disabled(!canSaveCapture)
                Button("Cancel") { capture = false; title = ""; captureError = nil }
                    .buttonStyle(NotchPillButtonStyle())
                    .disabled(savingCapture)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { captureList.fixedSize(); captureDuePicker.fixedSize() }
                VStack(alignment: .leading, spacing: 5) { captureList; captureDuePicker }
            }.controlSize(.small)
        }
        .disabled(savingCapture)
    }

    private var captureList: some View {
        Picker("List", selection: $destinationID) {
            ForEach(captureDestinations) { Text($0.displayTitle).tag(Optional($0.id)) }
        }
    }

    private var captureDuePicker: some View {
        Picker("Due", selection: $captureDue) {
            ForEach(NotchTaskDueChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .accessibilityLabel("Due date")
    }

    private func submitCapture() {
        guard canSaveCapture, let destinationID else { return }
        let due = captureDue.day(at: .now, in: .autoupdatingCurrent)
        let draft = GoogleTaskFields(title: captureTitle, completed: false, due: due)
        captureError = nil
        savingCapture = true
        Task {
            let saved = await writes.enqueue(source: .tasks, collectionID: destinationID, baseline: nil, desired: .task(draft))
            savingCapture = false
            if saved { title = ""; capture = false }
            else { captureError = writes.message }
        }
    }
}
