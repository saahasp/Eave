import EaveDomain
import Observation
import SwiftUI

@MainActor
@Observable
final class CollectionSettings {
    private let key: String
    private(set) var access: CollectionAccess

    init(namespace: UUID? = nil) {
        key = namespace.map { "collection-access.calendar.\($0.uuidString)" } ?? "collection-access.v1"
        access = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(CollectionAccess.self, from: $0) } ?? CollectionAccess()
    }

    func setReads(_ enabled: Bool, for collection: CollectionKey) {
        if enabled { access.excludedReads.remove(collection) }
        else { access.excludedReads.insert(collection) }
        save()
    }

    func setApproval(_ approved: Bool, for approval: CollectionWriteApproval) {
        access.setPersonalApproval(approved, for: approval)
        save()
    }

    func setEditing(_ enabled: Bool, for approval: CollectionWriteApproval) {
        access.setEditing(enabled, for: approval)
        save()
    }

    @discardableResult
    func approveByDefault(_ approvals: [CollectionWriteApproval]) -> Bool {
        let changed = access.approveByDefault(approvals)
        if changed { save() }
        return changed
    }

    func approveRemindersTest(_ approval: CollectionWriteApproval?) {
        if let approval { access.setPersonalApproval(false, for: approval) }
        access.reminderTestApproval = approval
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(access) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

enum WorkspacePage: String, CaseIterable, Identifiable {
    case today = "Today"
    case tasks = "Tasks"
    case calendar = "Calendar"
    case reminders = "Reminders"
    case focus = "Focus Timers"
    case countdowns = "Countdowns"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .today: "sun.max"
        case .tasks: "checkmark.circle"
        case .calendar: "calendar"
        case .reminders: "list.bullet.circle"
        case .focus: "timer"
        case .countdowns: "hourglass"
        }
    }
}

private enum WorkspaceDestination: Hashable {
    case page(WorkspacePage)
    case tasks(TaskScope)

    var page: WorkspacePage {
        switch self {
        case .page(let page): page
        case .tasks: .tasks
        }
    }
}

struct ProductivityWorkspace: View {
    let model: ProductivityModel
    let google: GoogleConnections
    let writes: GoogleWrites
    let reminders: AppleReminders
    let canvas: CanvasConnection
    var showCommands: () -> Void = {}
    @Binding var requestedPage: WorkspacePage?
    @Binding var requestedTask: FocusTaskLink?
    @State private var selection: WorkspaceDestination? = .page(.today)
    @State private var calendarRoute: CalendarRoute?
    @State private var taskRoute: FocusTaskLink?
    @State private var lastTaskScope: TaskScope = .inbox
    @State private var taskSelectionExpanded = true
    @State private var briefs = DailyBriefStore()

    private var taskLists: [GoogleSnapshot.TaskList] {
        google.status(.tasks).snapshot?.taskLists.filter { google.reads(.tasks, $0.id) } ?? []
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("Workspace") {
                    ForEach(WorkspacePage.allCases.filter { $0 != .reminders || reminders.isShown }) { page in
                        WorkspaceSidebarRow(page: page, model: model, google: google, reminders: reminders, canvas: canvas)
                            .tag(WorkspaceDestination.page(page))
                    }
                }
                Section("Task Views", isExpanded: $taskSelectionExpanded) {
                    ForEach(TaskScope.smart, id: \.self) { scope in
                        Label(scope.title, systemImage: scope.symbol).tag(WorkspaceDestination.tasks(scope))
                    }
                }
                if !taskLists.isEmpty {
                    Section("Task Lists") {
                        ForEach(taskLists) { list in
                            Label(list.displayTitle, systemImage: "list.bullet")
                                .tag(WorkspaceDestination.tasks(.list(list.id)))
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 145, ideal: 175, max: 260)
        } detail: {
            switch selection?.page ?? .today {
            case .today:
                TodayView(model: model, google: google, writes: writes, reminders: reminders, canvas: canvas, briefs: briefs,
                          open: open, openTask: openLinkedTask, planTask: planTask)
                    .navigationTitle("Today")
            case .tasks:
                WorkspaceContent(page: .tasks, title: taskTitle) {
                    GoogleWorkspace(google: google, writes: writes, source: .tasks, reminders: reminders, taskScope: taskScope, taskRoute: taskRoute,
                                    focusTask: taskFocusAction, planTask: planTask)
                }
            case .calendar:
                CalendarPage(model: model, google: google, writes: writes, reminders: reminders, canvas: canvas,
                             route: calendarRoute, open: open, openTask: openLinkedTask)
                    .toolbar { CalendarToolbar(google: google) }
            case .reminders:
                WorkspaceContent(page: .reminders) { ReminderWorkspace(reminders: reminders) }
            case .focus:
                FocusPage(model: model, canvas: canvas, openTask: openLinkedTask)
                    .navigationTitle(WorkspacePage.focus.rawValue)
            case .countdowns:
                WorkspaceContent(page: .countdowns) { WorkspaceCountdownPanel(model: model) }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: requestedTask, initial: true) { _, task in
            guard let task else { return }
            openLinkedTask(task)
            requestedTask = nil
        }
        .onChange(of: requestedPage, initial: true) { _, page in
            if let page {
                open(page)
                requestedPage = nil
            }
        }
        .onChange(of: selection) { _, destination in
            if case .tasks(let scope) = destination { lastTaskScope = scope }
            if destination?.page != .calendar { calendarRoute = nil }
            if destination != taskRoute.map({ .tasks(.list($0.listID)) }) { taskRoute = nil }
        }
    }

    private var taskScope: TaskScope {
        if case .tasks(let scope) = selection { return scope }
        if case .list(let id) = lastTaskScope, !taskLists.contains(where: { $0.id == id }) { return .inbox }
        return lastTaskScope
    }

    private var taskTitle: String {
        if case .list(let id) = taskScope { return taskLists.first { $0.id == id }?.displayTitle ?? "Tasks" }
        return taskScope.title
    }

    private func open(_ page: WorkspacePage) {
        // The notch's "Open in Calendar" leaves a day to show (2.6).
        if page == .calendar { calendarRoute = NotchCalendarRoute.take().map { CalendarRoute(date: $0) } }
        selection = .page(page)
    }

    private var taskFocusAction: ((TaskOccurrence) -> Void)? {
        guard model.canStartFocus else { return nil }
        return { task in startTaskFocus(task) }
    }

    private func startTaskFocus(_ task: TaskOccurrence) {
        model.startFocus(task: task)
        open(.focus)
    }

    private func openLinkedTask(_ link: FocusTaskLink) {
        guard taskLists.contains(where: { $0.id == link.listID && $0.items.contains { $0.id == link.taskID } }) else {
            open(.tasks)
            return
        }
        taskRoute = link
        selection = .tasks(.list(link.listID))
    }

    private func planTask(_ title: String) {
        let now = Date()
        let calendar = Calendar.autoupdatingCurrent
        let day = GoogleDay(now, in: calendar.timeZone)
        let lists = google.calendarProjection(on: day)
        let fresh = google.calendarAvailabilityIsComplete(on: day, now: now)
        let gap = fresh && !lists.isEmpty ? CalendarOccurrence.studyGap(on: now, in: lists, calendar: calendar) : nil
        calendarRoute = .init(date: gap?.start ?? now, studyTitle: title, suggestedSlot: gap, availabilityIncomplete: !fresh)
        selection = .page(.calendar)
    }
}

/// A sidebar page with a badge: the overdue count on Today, from the same projection as Due Soon, and a running or
/// paused symbol on Focus Timers. Its own view so only this row re-renders when the counts change.
private struct WorkspaceSidebarRow: View {
    let page: WorkspacePage
    let model: ProductivityModel
    let google: GoogleConnections
    let reminders: AppleReminders
    let canvas: CanvasConnection
    /// Advances each minute, so the overdue badge catches items as they pass their due time.
    @State private var minute = Date.now

    var body: some View {
        switch page {
        case .today:
            label.badge(overdue(at: minute))
                .task {
                    while !Task.isCancelled {
                        let seconds = 60 - Date.now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60)
                        try? await Task.sleep(for: .seconds(seconds), tolerance: .seconds(5))
                        minute = .now
                    }
                }
        case .focus:
            let phase = model.state.timer.phase
            if phase == .running || phase == .paused {
                label.badge(Text(Image(systemName: phase == .running ? "timer" : "pause.fill"))
                    .accessibilityLabel(phase == .running ? "Timer running" : "Timer paused"))
            } else {
                label
            }
        default:
            label
        }
    }

    private var label: some View { Label(page.rawValue, systemImage: page.symbol) }

    private func overdue(at now: Date) -> Int {
        DueOccurrence.placed(google: google, reminders: reminders, canvas: canvas, preferences: model.state.effectiveCanvas,
                             now: now, calendar: .autoupdatingCurrent)
            .count { $0.group == .overdue }
    }
}

/// A workspace page. The window toolbar shows the page title (macOS 26 chrome), so content starts directly.
struct WorkspaceContent<Content: View>: View {
    let page: WorkspacePage
    var title: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            content()
                .padding(.horizontal, JSpace.xl)
                .padding(.vertical, JSpace.l)
                .frame(maxWidth: 1100, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .top)
        }
        .navigationTitle(title ?? page.rawValue)
    }
}

/// Calendar's page-level toolbar: sync status and Refresh.
private struct CalendarToolbar: ToolbarContent {
    let google: GoogleConnections

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            let status = google.status(.calendar)
            if status.busy {
                ProgressView().controlSize(.small).accessibilityLabel("Syncing calendars")
            } else if let synced = status.snapshot?.syncedAt, status.connected {
                Text("Synced \(synced.formatted(date: .omitted, time: .shortened))")
                    .font(JFont.caption).foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize()
                    .help("Last synced \(synced.formatted(date: .abbreviated, time: .shortened))")
            }
            Button("Refresh", systemImage: "arrow.clockwise") { google.refresh(.calendar) }
                .disabled(!status.connected || status.busy)
                .help("Refresh calendars")
                .keyboardShortcut("r", modifiers: .command)
        }
    }
}

// MARK: Calendar commands

/// The visible Calendar page's navigation and view commands, published with `focusedSceneValue`.
struct CalendarCommandActions {
    /// The current view's name, such as "Week", for "Previous Week".
    let title: String
    /// The current view as its command: `.day`, `.week`, `.month` or `.agenda`.
    let mode: CalendarKeyCommand
    let perform: (CalendarKeyCommand) -> Void
}

extension FocusedValues {
    @Entry var calendarCommands: CalendarCommandActions?
}

/// Calendar's keyboard commands as real menu items in the View menu (2.5): ⌘← and ⌘→ for the previous and next
/// period, ⌘T for today and ⌃⌘1–⌃⌘4 for the views. They're enabled only while Calendar is the visible page.
/// Add `CalendarViewCommands()` to the Today window's `.commands`.
struct CalendarViewCommands: Commands {
    @FocusedValue(\.calendarCommands) private var calendar

    private static let views: [(CalendarKeyCommand, String)] = [(.day, "Day"), (.week, "Week"), (.month, "Month"),
                                                                (.agenda, "Agenda")]

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Section {
                Button("Previous \(calendar?.title ?? "Period")") { calendar?.perform(.previous) }
                    .keyboardShortcut(CalendarKeyCommand.previous.shortcut)
                    .disabled(calendar == nil)
                Button("Next \(calendar?.title ?? "Period")") { calendar?.perform(.next) }
                    .keyboardShortcut(CalendarKeyCommand.next.shortcut)
                    .disabled(calendar == nil)
                Button("Go to Today") { calendar?.perform(.today) }
                    .keyboardShortcut(CalendarKeyCommand.today.shortcut)
                    .disabled(calendar == nil)
            }
            Section {
                ForEach(Self.views, id: \.1) { command, title in
                    Toggle(isOn: Binding(get: { calendar?.mode == command }, set: { _ in calendar?.perform(command) })) {
                        Text("\(title) View")
                    }
                    .keyboardShortcut(command.shortcut)
                    .disabled(calendar == nil)
                }
            }
        }
    }
}

struct WorkspacePanel<Content: View>: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(nsColor: .controlBackgroundColor))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Color.primary.opacity(contrast == .increased ? 0.36 : 0.10))
                    .allowsHitTesting(false)
            }
            .accessibilityElement(children: .contain)
    }
}

struct WorkspaceSectionTitle: View {
    let title: String
    let symbol: String

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
    }
}

struct WorkspaceMessage: View {
    let title: String
    let symbol: String
    var detail: String? = nil

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.callout.weight(.medium))
                if let detail {
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: symbol).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }
}

extension View {
    func workspaceItemRow() -> some View {
        self
            .padding(.vertical, 7)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 7))
    }
}

extension GoogleDay {
    var pickerDate: Date? {
        let fields = rawValue.split(separator: "-").compactMap { Int($0) }
        guard fields.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar.date(from: .init(year: fields[0], month: fields[1], day: fields[2], hour: 12))
    }
}

enum CompletionFilter: String, CaseIterable {
    case all = "All", open = "Open", completed = "Completed"

    func includes(_ complete: Bool) -> Bool {
        self == .all || complete == (self == .completed)
    }
}

struct CollectionApprovalRow: View {
    let title: String
    let approval: CollectionWriteApproval
    let accountLabel: String
    let access: CollectionAccess
    let setApproval: (Bool) -> Void
    @State private var confirming = false

    var body: some View {
        let approved = access.personalApprovalID(for: approval) != nil
        let previous = access.personalApprovals.contains(approval)
        let eligible = approval.collection.provider.personalWritesVerified
        LabeledContent {
            if approved {
                Button("Revoke Approval", role: .destructive) { setApproval(false) }
            } else if eligible {
                Button("Approve Writes…") { confirming = true }
                    .disabled(!access.reads(approval.collection))
            } else if previous {
                Button("Remove Previous Approval", role: .destructive) { setApproval(false) }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(approval.collection.id).font(JFont.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    .lineLimit(1).truncationMode(.middle)
                if approved {
                    Label("Writes approved", systemImage: "checkmark.seal.fill").font(JFont.caption).foregroundStyle(JColor.complete)
                } else if previous {
                    Label("Previous approval inactive", systemImage: "clock.badge.xmark").font(JFont.caption).foregroundStyle(.secondary)
                } else {
                    Label("Read only", systemImage: "lock").font(JFont.caption).foregroundStyle(.secondary)
                }
            }
        }
        .alert("Approve writes for this collection?", isPresented: $confirming) {
            Button("Approve This Collection") { setApproval(true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(title)\nAccount: \(accountLabel)\nCollection ID: \(approval.collection.id)\n\nAllow Eave to create, edit and delete supported items in this collection.")
        }
    }
}

struct GoogleReadCollectionSettings: View {
    let google: GoogleConnections
    let writes: GoogleWrites

    /// What Eave does with one Google list or calendar.
    enum Mode: Hashable { case edit, view, hidden }

    var body: some View {
        Section {
            if let snapshot = google.status(.tasks).snapshot {
                ForEach(snapshot.taskLists) { list in
                    row(title: list.title, source: .tasks, id: list.id)
                }
            }
            if let snapshot = google.status(.calendar).snapshot {
                ForEach(snapshot.calendars) { calendar in
                    row(title: calendar.title, source: .calendar, id: calendar.id)
                }
            }
            if google.status(.tasks).snapshot == nil && google.status(.calendar).snapshot == nil {
                Label("Connect Google in Accounts to choose what Eave does with each list and calendar.", systemImage: "link")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Google lists and calendars")
        } footer: {
            SettingsFooter(writes.editsByDefault
                ? "View and Edit lets Eave check off, add and change items. View Only shows them without changes. Hidden removes a list from Eave. Google keeps everything either way. You can edit only calendars you own."
                : "Hidden removes a list or calendar from Eave. Google keeps it unchanged. To edit from Eave, choose Turn On Editing in Accounts.")
        }
    }

    private func mode(_ source: GoogleSource, _ id: String) -> Mode {
        if !google.reads(source, id) { return .hidden }
        return writes.edits(source, id) ? .edit : .view
    }

    private func set(_ mode: Mode, source: GoogleSource, id: String) {
        google.setReads(mode != .hidden, source: source, id: id)
        if writes.canEdit(source, id) {
            if mode == .hidden {
                // Hiding keeps the edit choice for when the list comes back.
                writes.sync()
            } else {
                writes.setEditing(mode == .edit, source: source, id: id)
            }
        } else {
            writes.sync()
        }
    }

    private func row(title: String, source: GoogleSource, id: String) -> some View {
        let name = title.isEmpty ? "Untitled" : title
        let editable = writes.editsByDefault && writes.canEdit(source, id)
        return Picker(selection: Binding(get: { mode(source, id) }, set: { set($0, source: source, id: id) })) {
            if editable || mode(source, id) == .edit {
                Text("View and Edit").tag(Mode.edit)
            }
            Text("View Only").tag(Mode.view)
            Text("Hidden").tag(Mode.hidden)
        } label: {
            HStack(spacing: JSpace.s) {
                Image(systemName: source == .tasks ? "checklist" : "calendar")
                    .foregroundStyle(JColor.googleTasks).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                    Text(source.title).font(JFont.caption).foregroundStyle(.secondary)
                }
            }
        }
        .pickerStyle(.menu)
        .accessibilityLabel("\(name) · \(source.title)")
        .accessibilityHint("Chooses whether Eave shows and edits this \(source == .tasks ? "list" : "calendar")")
    }
}

struct GooglePersonalCollectionSettings: View {
    let writes: GoogleWrites

    var body: some View {
        Section {
            if writes.subject != nil && !writes.requiresConsent {
                Button("Reload Eligible Collections", action: writes.refreshCandidates).disabled(writes.working)
                if let targets = writes.candidates?.personalCollections {
                    ForEach(GoogleSource.allCases, id: \.self) { source in
                        ForEach(targets.filter { $0.source == source && !writes.isTestCollection(source, $0.id) }) { target in
                            if let approval = writes.approval(source: source, id: target.id) {
                                CollectionApprovalRow(title: "\(source.title) · \(target.title)", approval: approval,
                                                      accountLabel: writes.email ?? "", access: writes.collections.access) {
                                    writes.setPersonalApproval($0, for: target, approval: approval)
                                }
                            }
                        }
                    }
                }
            } else {
                Label("Connect Google for write consent above to choose eligible lists and owned calendars.", systemImage: "lock")
                    .font(JFont.secondary).foregroundStyle(.secondary)
            }
        } header: {
            Text("Google personal write approvals")
        } footer: {
            SettingsFooter("Enable reads and approve each Google collection individually. Previous approvals are inactive.")
        }
    }
}
