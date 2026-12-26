import EaveDomain
import SwiftUI

struct AppleReminderSettings: View {
    let reminders: AppleReminders
    @State private var confirmingTest: AppleReminderList?

    var body: some View {
        Section("Apple Reminders") {
            switch reminders.permission {
            case .available:
                Text("Connected through macOS. Personal lists are read-only.")
                ForEach(reminders.lists) { list in
                    let approval = reminders.approval(for: list)
                    let testApproved = reminders.collections.access.reminderTestApproval == approval
                    Toggle(isOn: Binding(get: { reminders.reads(list.id) },
                                         set: { reminders.setReads($0, id: list.id) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(list.title)
                            Text("\(list.account) · \(list.id)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel(list.account.isEmpty ? list.title : "\(list.title), \(list.account)")
                    if testApproved {
                        Button("Revoke Test Writes for \(list.title)", role: .destructive) {
                            reminders.setTestApproval(nil)
                        }
                    } else if list.writable {
                        let approved = reminders.collections.access.personalApprovals.contains(approval)
                        if list.title == CollectionAccess.reminderTestListTitle {
                            Button("Enable Test Writes for \(list.title)…") { confirmingTest = list }
                            if approved {
                                Text("Test authorization replaces the saved personal approval for this list.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if approved || reminders.collections.access.personalApprovalID(for: approval) != nil {
                            CollectionApprovalRow(title: list.title, approval: approval, accountLabel: list.account,
                                                  access: reminders.collections.access) {
                                reminders.setPersonalApproval($0, for: list)
                            }
                        }
                    }
                }
            case .unrequested:
                Button("Grant Reminders Access…", action: reminders.requestAccess).disabled(reminders.requesting)
            case .denied:
                Text("Enable Eave in System Settings → Privacy & Security → Reminders.")
            case .restricted:
                Text("Reminders access is restricted on this Mac.")
            }
            if let message = reminders.message { Text(message).font(.callout).foregroundStyle(.secondary) }
        }
        .alert("Authorize disposable reminder list?", isPresented: Binding(
            get: { confirmingTest != nil }, set: { if !$0 { confirmingTest = nil } }
        ), presenting: confirmingTest) { list in
            Button("Authorize Test Writes") { reminders.setTestApproval(list); confirmingTest = nil }
            Button("Cancel", role: .cancel) { confirmingTest = nil }
        } message: { list in
            Text("Confirm this list contains only disposable test data. List ID: \(list.id)")
        }
    }
}

struct ReminderEditRequest: Identifiable {
    let id = UUID()
    let list: AppleReminderList
    var item: AppleReminder? = nil
}

struct ReminderWorkspace: View {
    let reminders: AppleReminders
    @State private var editor: ReminderEditRequest?
    @AppStorage("workspace.reminders.list") private var sourceID = ""
    @State private var showCompleted = false
    @State private var search = ""
    @State private var draft = ""

    private var visibleLists: [AppleReminderList] { reminders.lists.filter { reminders.reads($0.id) } }

    var body: some View {
        WorkspacePanel {
            if reminders.permission == .available {
                contents
            } else {
                permissionState
            }
        }
        .sheet(item: $editor) { request in
            AppleReminderEditor(reminders: reminders, list: request.list, baseline: request.item)
        }
    }

    private var permissionState: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch reminders.permission {
            case .unrequested:
                WorkspaceMessage(title: "Connect Apple Reminders", symbol: "list.bullet.circle",
                                 detail: "Show your reminder lists and deadlines alongside your other work.")
                SettingsLink { Text("Open Settings") }
            case .denied:
                WorkspaceMessage(title: "Reminders access is off", symbol: "lock",
                                 detail: "Allow Eave under Privacy & Security → Reminders in macOS System Settings.")
                SettingsLink { Text("Open Settings") }
            case .restricted:
                WorkspaceMessage(title: "Reminders access is restricted on this Mac", symbol: "lock")
            case .available:
                EmptyView()
            }
        }
    }

    private var contents: some View {
        let available = visibleLists
        let selection = Binding(
            get: { available.contains(where: { $0.id == sourceID }) ? sourceID : "" },
            set: { sourceID = $0 }
        )
        let lists = available.filter { selection.wrappedValue.isEmpty || $0.id == selection.wrappedValue }
        let destinations = lists.filter(reminders.canWrite)
        return VStack(alignment: .leading, spacing: 13) {
            ViewThatFits(in: .horizontal) {
                HStack { listPicker(available, selection: selection); Spacer(); toolbar }
                VStack(alignment: .leading, spacing: 8) { listPicker(available, selection: selection); toolbar }
            }
            if let message = reminders.message { Text(message).font(.caption).foregroundStyle(.secondary) }
            if available.isEmpty {
                WorkspaceMessage(title: reminders.refreshing ? "Loading reminder lists…" : "No enabled reminder lists",
                                 symbol: "list.bullet.circle")
            } else {
                TextField("Search reminders or notes", text: $search)
                    .textFieldStyle(.plain).workspaceItemRow()
                if destinations.isEmpty {
                    Label("Read only", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
                } else if let destination = destinations.first, !showCompleted {
                    capture(destination, destinations: destinations)
                }
                Divider()
                TimelineView(.everyMinute) { context in
                    groups(lists, on: GoogleDay(context.date, in: .autoupdatingCurrent))
                }
            }
        }
    }

    private func listPicker(_ lists: [AppleReminderList], selection: Binding<String>) -> some View {
        Picker("Reminder list", selection: selection) {
            Text("All lists").tag("")
            ForEach(lists) { list in
                Text(list.account.isEmpty ? list.title : "\(list.title) · \(list.account)").tag(list.id)
            }
        }
        .fixedSize()
    }

    private var toolbar: some View {
        HStack {
            Picker("Status", selection: $showCompleted) {
                Text("Open").tag(false)
                Text("Completed").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().accessibilityLabel("Reminder status")
            Button("Refresh", systemImage: "arrow.clockwise", action: reminders.activate)
                .labelStyle(.iconOnly).disabled(reminders.refreshing)
        }.fixedSize()
    }

    private func capture(_ list: AppleReminderList, destinations: [AppleReminderList]) -> some View {
        let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                if destinations.count == 1 {
                    TextField("New reminder", text: $draft).onSubmit { add(title, to: list) }
                    Button("Add") { add(title, to: list) }.disabled(title.isEmpty)
                }
                Menu("New Reminder") {
                    ForEach(destinations) { destination in
                        Button(destination.title) { editor = .init(list: destination) }
                    }
                }
                .keyboardShortcut("n", modifiers: [.command])
            }
            if destinations.count == 1 {
                Text("Add to \(list.title)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func add(_ title: String, to list: AppleReminderList) {
        guard !title.isEmpty, reminders.canWrite(list) else { return }
        if reminders.save(listID: list.id, baseline: nil, fields: .init(title: title, notes: "", complete: false, due: nil)) {
            draft = ""
        }
    }

    private func groups(_ lists: [AppleReminderList], on today: GoogleDay) -> some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = lists.flatMap { list in
            list.items.filter { item in
                item.fields.complete == showCompleted && (query.isEmpty || item.fields.title.localizedStandardContains(query)
                    || item.fields.notes.localizedStandardContains(query))
            }.map { ReminderOccurrence(list: list, item: $0) }
        }.sorted {
            let a = $0.item.fields.due?.localDay.rawValue ?? "9999-12-31"
            let b = $1.item.fields.due?.localDay.rawValue ?? "9999-12-31"
            return a == b ? $0.item.fields.title.localizedStandardCompare($1.item.fields.title) == .orderedAscending : a < b
        }
        let grouped = Dictionary(grouping: items) { $0.group(on: today) }
        return VStack(alignment: .leading, spacing: 14) {
            if items.isEmpty {
                WorkspaceMessage(title: query.isEmpty ? "No \(showCompleted ? "completed" : "open") reminders" : "No matching reminders",
                                 symbol: "list.bullet.circle")
            }
            ForEach(TaskOccurrence.Group.allCases, id: \.self) { group in
                if let rows = grouped[group] {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        WorkspaceSectionTitle(title: group.rawValue, symbol: group.symbol)
                        ForEach(rows) { row in
                            WorkspaceReminderRow(reminders: reminders, item: row.item, list: row.list) {
                                editor = .init(list: row.list, item: row.item)
                            }
                        }
                    }
                }
            }
        }
    }
}

struct ReminderOccurrence: Identifiable {
    let list: AppleReminderList
    let item: AppleReminder
    var id: [String] { [list.id, item.id] }

    func group(on today: GoogleDay) -> TaskOccurrence.Group {
        if item.fields.complete { return .completed }
        guard let due = item.fields.due?.localDay else { return .undated }
        if due < today { return .overdue }
        return due == today ? .today : .upcoming
    }
}

extension ReminderDue {
    var localDay: GoogleDay {
        switch self {
        case .day(let day): return day
        case .time(let date, _): return GoogleDay(date, in: .autoupdatingCurrent)
        }
    }
}

private struct ReminderRowStyle: ViewModifier {
    let compact: Bool
    func body(content: Content) -> some View {
        if compact { content.jRow() } else { content.workspaceItemRow() }
    }
}

struct WorkspaceReminderRow: View {
    let reminders: AppleReminders
    let item: AppleReminder
    let list: AppleReminderList
    /// Today's Due Soon style (2.2.1).
    var compact = false
    let edit: () -> Void
    @State private var failed = false
    @State private var inspecting = false

    var body: some View {
        let canWrite = reminders.canWrite(list)
        HStack(alignment: compact ? .center : .top, spacing: 10) {
            if canWrite {
                Button {
                    var draft = item.fields
                    draft.complete.toggle()
                    failed = !reminders.save(listID: list.id, baseline: item, fields: draft)
                } label: {
                    statusIcon
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("\(item.fields.complete ? "Reopen" : "Complete") \(item.fields.title)")
            } else {
                statusIcon.foregroundStyle(.secondary).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Button { if canWrite { edit() } else { inspecting = true } } label: {
                    Text(item.fields.title).strikethrough(item.fields.complete)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .accessibilityHint(canWrite ? "Edit reminder" : "Show reminder details")
                    .accessibilityValue(item.fields.complete ? "Completed" : "Open")
                if compact {
                    HStack(spacing: JSpace.s) {
                        JChip(text: list.title, color: JColor.reminders, accessibilityPrefix: "Reminders")
                        if let due = item.fields.due { Text(due.displayText).font(JFont.caption).foregroundStyle(.secondary) }
                    }
                } else {
                    Text([list.title, item.fields.due.map { "Due \($0.displayText)" }].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if failed, let message = reminders.message {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if canWrite {
                if compact {
                    JRowActions {
                        Button("Edit reminder \(item.fields.title)", systemImage: "pencil", action: edit).help("Edit reminder")
                    }
                } else {
                    Button(action: edit) { Image(systemName: "pencil") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Edit reminder \(item.fields.title)")
                }
            }
        }
        .modifier(ReminderRowStyle(compact: compact))
        .contextMenu {
            if compact && canWrite {
                Button("Edit Reminder…", action: edit)
                Button(item.fields.complete ? "Reopen" : "Complete") {
                    var draft = item.fields
                    draft.complete.toggle()
                    failed = !reminders.save(listID: list.id, baseline: item, fields: draft)
                }
            }
        }
        .sheet(isPresented: $inspecting) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(item.fields.title).font(.title2.weight(.semibold)).textSelection(.enabled)
                    Label(list.title, systemImage: "list.bullet").foregroundStyle(.secondary)
                    if let due = item.fields.due { Label(due.displayText, systemImage: "calendar") }
                    if !item.fields.notes.isEmpty { Text(item.fields.notes).textSelection(.enabled) }
                    Divider()
                    HStack {
                        Label("Read only", systemImage: "lock").foregroundStyle(.secondary)
                        Spacer()
                        Button("Done") { inspecting = false }.keyboardShortcut(.defaultAction)
                    }
                }.padding(22)
            }.frame(width: 420).frame(minHeight: 155, idealHeight: 230, maxHeight: 490)
        }
    }

    private var statusIcon: some View {
        Image(systemName: item.fields.complete ? "checkmark.circle.fill" : "circle")
    }
}

struct AppleReminderEditor: View {
    enum DeadlineMode: String, CaseIterable { case none = "None", day = "Date", time = "Date and time" }

    let reminders: AppleReminders
    let list: AppleReminderList
    let baseline: AppleReminder?
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var notes: String
    @State private var complete: Bool
    @State private var mode: DeadlineMode
    @State private var day: Date
    @State private var time: Date
    @State private var deleting = false
    @State private var failed = false

    init(reminders: AppleReminders, list: AppleReminderList, baseline: AppleReminder?) {
        self.reminders = reminders
        self.list = list
        self.baseline = baseline
        _title = State(initialValue: baseline?.fields.title ?? "")
        _notes = State(initialValue: baseline?.fields.notes ?? "")
        _complete = State(initialValue: baseline?.fields.complete ?? false)
        var mode = DeadlineMode.none
        var date = Date()
        var day = GoogleDay(date, in: .autoupdatingCurrent)
        switch baseline?.fields.due {
        case .day(let saved):
            mode = .day
            day = saved
        case .time(let saved, _):
            mode = .time
            date = saved
            day = GoogleDay(saved, in: .autoupdatingCurrent)
        case nil: break
        }
        _mode = State(initialValue: mode)
        _day = State(initialValue: day.pickerDate ?? date)
        _time = State(initialValue: date)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Apple Reminders · \(list.title)").font(.headline)
            Form {
                TextField("Title", text: $title)
                TextField("Notes", text: $notes, axis: .vertical)
                Toggle("Completed", isOn: $complete)
                Picker("Due", selection: $mode) {
                    ForEach(DeadlineMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                switch mode {
                case .none: EmptyView()
                case .day: DatePicker("Date", selection: $day, displayedComponents: .date)
                case .time: DatePicker("Date and time", selection: $time)
                }
            }
            if failed, let message = reminders.message {
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if baseline != nil { Button("Delete…", role: .destructive) { deleting = true } }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !reminders.canWrite(list))
            }
        }
        .padding(20)
        .frame(width: 455)
        .alert("Delete this reminder?", isPresented: $deleting) {
            Button("Delete Reminder", role: .destructive) {
                if let baseline, reminders.delete(baseline) { dismiss() }
                else { failed = true }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func save() {
        let due: ReminderDue?
        switch mode {
        case .none: due = nil
        case .day: due = .day(GoogleDay(day, in: .autoupdatingCurrent))
        case .time:
            if case .time(_, let originalZone) = baseline?.fields.due { due = .time(time, zone: originalZone) }
            else { due = .time(time, zone: TimeZone.autoupdatingCurrent.identifier) }
        }
        let fields = AppleReminderFields(title: title, notes: notes, complete: complete, due: due)
        if reminders.save(listID: list.id, baseline: baseline, fields: fields) { dismiss() }
        else { failed = true }
    }
}
