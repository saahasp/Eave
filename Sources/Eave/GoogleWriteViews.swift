import EaveDomain
import SwiftUI

struct GoogleWriteSettings: View {
    let writes: GoogleWrites
    let hasClient: Bool
    let readingConsent: Bool
    let usesImportedClient: Bool?
    @State private var taskListID: String?
    @State private var calendarID: String?
    @State private var confirmed = false

    var body: some View {
        Section("Google test writes") {
            if let account = writes.email {
                LabeledContent("Google account", value: account)
            }
            if let usesImportedClient {
                Text(usesImportedClient ? "Test writes · Imported OAuth client" : "Test writes · Previous OAuth client")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let selection = writes.selection {
                authorized("Google Tasks list", id: selection.taskListID)
                authorized("Google Calendar", id: selection.calendarID)
            }
            if writes.authorizing {
                Button("Cancel Google Consent", action: writes.cancelAuthorization)
            } else {
                Button(writes.email == nil ? "Connect Google for Test Writes…" : "Reconnect Google for Test Writes…") {
                    clearSelection()
                    writes.authorize()
                }
                .disabled(!hasClient || readingConsent || !writes.ready || writes.working)
                if writes.email != nil && !writes.requiresConsent && writes.selection == nil {
                    selectionForm
                }
            }
            if writes.email != nil && !writes.authorizing {
                Button("Disconnect Write Access", role: .destructive) {
                    clearSelection()
                    writes.disconnect()
                }
                .disabled(writes.working)
            }
            if let message = writes.message {
                Text(message).font(.callout).foregroundStyle(.secondary)
            } else if !hasClient && writes.email == nil {
                Text("Import Desktop OAuth JSON under Google connections first.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var selectionForm: some View {
        Group {
            Text("Choose the disposable Eave Test task list and secondary calendar you created in Google.")
                .font(.callout).foregroundStyle(.secondary)
            if let candidates = writes.candidates {
                if candidates.taskListIDs.isEmpty || candidates.calendarIDs.isEmpty {
                    Text("Create any missing Eave Test collection in Google, then reload. The default task list and primary calendar are excluded.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                picker("Test task list", ids: candidates.taskListIDs, selection: $taskListID)
                picker("Test calendar", ids: candidates.calendarIDs, selection: $calendarID)
                Toggle("Both selected collections contain only disposable test data", isOn: $confirmed)
                Button("Authorize Selected Collections") {
                    guard let taskListID, let calendarID else { return }
                    writes.confirmCollections(taskListID: taskListID, calendarID: calendarID)
                }
                .disabled(!confirmed || taskListID == nil || calendarID == nil || writes.working)
            }
            Button("Reload Test Collections") {
                clearSelection()
                writes.refreshCandidates()
            }
            .disabled(writes.working)
        }
        .onChange(of: taskListID) { confirmed = false }
        .onChange(of: calendarID) { confirmed = false }
    }

    private func picker(_ title: String, ids: [String], selection: Binding<String?>) -> some View {
        Picker(title, selection: selection) {
            Text("Select…").tag(nil as String?)
            ForEach(ids, id: \.self) { id in
                Text("Eave Test (\(id))").tag(Optional(id))
            }
        }
    }

    private func authorized(_ title: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(title) · Eave Test")
            Text(id).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) · Eave Test")
        .accessibilityValue(id)
    }

    private func clearSelection() {
        taskListID = nil
        calendarID = nil
        confirmed = false
    }
}

/// Queued Google writes as a plain section with a disclosure, without a bordered panel, so it sits flat on the
/// Tasks, Today and Calendar pages (design system, 2.3.x).
struct GoogleSyncActivity: View {
    let writes: GoogleWrites
    var source: GoogleSource? = nil
    @State private var expanded = false

    var body: some View {
        let entries = writes.entries.filter { source == nil || $0.source == source }
        if !entries.isEmpty {
            DisclosureGroup(isExpanded: $expanded) {
                GoogleQueueView(writes: writes, source: source)
                    .padding(.top, JSpace.s)
            } label: {
                JSectionHeader(title: "Sync Activity", symbol: "arrow.trianglehead.clockwise", count: entries.count)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Sync Activity, \(entries.count) queued")
            }
        }
    }
}

struct GoogleQueueView: View {
    let writes: GoogleWrites
    var source: GoogleSource? = nil
    @State private var discarding: GoogleMutation?

    var body: some View {
        let entries = writes.entries.filter { source == nil || $0.source == source }
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Google write queue").font(.headline)
                    Spacer()
                    Button("Sync Queue", action: writes.sync)
                        .disabled(writes.working || writes.requiresConsent || !entries.contains(where: writes.allows))
                }
                ForEach(entries) { entry in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading) {
                            Text("\(action(entry)) \(entry.proposedTitle)")
                            Text("\(entry.source.title) · \(status(entry))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if case .task(let task) = entry.desired {
                                Text([task.completed ? "Completed" : "Incomplete", task.due?.localized]
                                    .compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            } else if case .event(let event) = entry.desired {
                                Text(event.timing.displayText)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if writes.allows(entry), case .failed = entry.state, !entry.submitted {
                            Button("Retry") { writes.retry(entry) }
                        }
                        if case .sending = entry.state, writes.allows(entry) {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("Discard…", role: .destructive) { discarding = entry }
                        }
                    }
                }
                if let message = writes.message { Text(message).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(.background, in: RoundedRectangle(cornerRadius: 12))
            .alert("Discard local change?", isPresented: Binding(
                get: { discarding != nil }, set: { if !$0 { discarding = nil } }
            ), presenting: discarding) { entry in
                Button("Discard Local Change", role: .destructive) {
                    writes.discard(entry)
                    discarding = nil
                }
                Button("Cancel", role: .cancel) { discarding = nil }
            } message: { entry in
                if entry.submitted && entry.isTaskCreate {
                    Text("Check Google Tasks first. The task may already exist. Discarding only clears the local queue entry.")
                } else {
                    Text("The queued change will be removed. Refresh the provider before making a replacement edit.")
                }
            }
        }
    }

    private func action(_ entry: GoogleMutation) -> String {
        if entry.isCreate { return "Create" }
        if entry.isDelete { return "Delete" }
        return "Update"
    }

    private func status(_ entry: GoogleMutation) -> String {
        if !writes.allows(entry) {
            if entry.selection == nil && !entry.submitted { return "Blocked. This entry predates collection authorization." }
            return entry.submitted && entry.isTaskCreate
                ? "Delivery uncertain. Check Google Tasks before discarding."
                : "Blocked until its original test collections are authorized."
        }
        switch entry.state {
        case .pending(let after):
            if let after, after > Date() { return "Retry after \(after.formatted(date: .omitted, time: .shortened))" }
            return "Queued"
        case .sending: return "Sending or recovering a previous attempt"
        case .conflict(let message): return "Conflict. \(message) Refresh and review both versions before editing again."
        case .uncertain: return "Delivery uncertain. Check Google Tasks before discarding this entry."
        case .failed(let message): return message
        }
    }
}

struct GoogleEditRequest: Identifiable {
    let id = UUID()
    let source: GoogleSource
    let collection: String
    let baseline: GoogleMutation.Version?
    var zone: String? = nil
    var anchor: Date? = nil
    var proposedTiming: GoogleSnapshot.Event.Timing? = nil
    var initialTitle = ""
    var taskParentID: String? = nil
    var taskParentTitle: String? = nil
    var initialDue: GoogleDay? = nil
    var collectionTitle: String? = nil
}

struct GoogleItemEditor: View {
    let request: GoogleEditRequest
    let writes: GoogleWrites
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var complete: Bool
    @State private var hasDue: Bool
    @State private var due: Date
    @State private var notes: String
    @State private var allDay: Bool
    @State private var firstDay: String
    @State private var lastDay: String
    @State private var start: Date
    @State private var end: Date
    @State private var deleting = false
    @State private var saving = false
    @State private var saveFailed = false

    init(request: GoogleEditRequest, writes: GoogleWrites) {
        self.request = request
        self.writes = writes
        let now = Date()
        let today = GoogleDay(request.anchor ?? now, in: .autoupdatingCurrent)
        var title = request.initialTitle
        var complete = false
        var due = request.initialDue
        var notes = ""
        var allDay = false
        var firstDay = today.rawValue
        var lastDay = today.rawValue
        let calendar = Calendar.autoupdatingCurrent
        var start = now.addingTimeInterval(1_800)
        if let anchor = request.anchor {
            start = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: anchor) ?? anchor
        }
        var end = start.addingTimeInterval(3_600)
        switch request.baseline?.value {
        case .task(let item):
            title = item.title
            complete = item.completed
            due = item.due
            notes = item.notes ?? ""
        case .event(let event):
            title = event.title
            switch request.proposedTiming ?? event.timing {
            case .timed(let from, let to, _):
                start = from
                end = to
            case .allDay(let first, let exclusiveEnd):
                allDay = true
                firstDay = first.rawValue
                lastDay = exclusiveEnd.adding(days: -1)?.rawValue ?? firstDay
            }
        case nil: break
        }
        if request.baseline == nil, case .timed(let from, let to, _) = request.proposedTiming {
            start = from
            end = to
        }
        _title = State(initialValue: title)
        _complete = State(initialValue: complete)
        _hasDue = State(initialValue: due != nil)
        _due = State(initialValue: due?.pickerDate ?? now)
        _notes = State(initialValue: notes)
        _allDay = State(initialValue: allDay)
        _firstDay = State(initialValue: firstDay)
        _lastDay = State(initialValue: lastDay)
        _start = State(initialValue: start)
        _end = State(initialValue: end)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.source.title).font(.headline)
            if let destination = request.collectionTitle {
                Text(destination).font(.callout).foregroundStyle(.secondary)
            } else if writes.isTestCollection(request.source, request.collection) {
                Text("Eave Test").font(.callout).foregroundStyle(.secondary)
            }
            if let parent = request.taskParentTitle {
                Label(parent, systemImage: "arrow.turn.down.right").foregroundStyle(.secondary)
            }
            Form {
                TextField("Title", text: $title)
                if request.source == .tasks {
                    Toggle("Due date", isOn: $hasDue)
                    if hasDue {
                        DatePicker("Due", selection: $due, displayedComponents: .date)
                    }
                    TextField("Notes", text: $notes, axis: .vertical)
                        .lineLimit(3...6)
                    Toggle("Completed", isOn: $complete)
                } else {
                    Toggle("All day", isOn: $allDay)
                    if allDay {
                        TextField("First day (YYYY-MM-DD)", text: $firstDay)
                        TextField("Last day (YYYY-MM-DD)", text: $lastDay)
                    } else {
                        DatePicker("Start", selection: $start)
                        DatePicker("End", selection: $end)
                        Text("Times shown in \(TimeZone.autoupdatingCurrent.identifier)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if saveFailed {
                Text(writes.message ?? "Google write authorization is unavailable.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if request.baseline != nil {
                    Button("Delete…", role: .destructive) { deleting = true }
                        .disabled(saving || !writes.canQueue(request.source, request.collection, baseline: request.baseline))
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button("Queue Change") { if let value { save(value) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(value == nil || !writes.canQueue(request.source, request.collection, baseline: request.baseline) || saving)
            }
        }
        .padding(20)
        .frame(width: 455)
        .alert("Queue deletion?", isPresented: $deleting) {
            Button("Queue Deletion", role: .destructive) { save(nil) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var value: GoogleMutation.Value? {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if request.source == .tasks {
            guard cleaned.utf16.count <= 1024, notes.utf16.count <= 8192 else { return nil }
            let parent: String?
            if case .task(let original) = request.baseline?.value { parent = original.parentID }
            else { parent = request.taskParentID }
            return .task(.init(title: cleaned, completed: complete,
                               due: hasDue ? GoogleDay(due, in: .autoupdatingCurrent) : nil,
                               notes: notes.isEmpty ? nil : notes, parentID: parent))
        }
        let timing: GoogleSnapshot.Event.Timing
        if allDay {
            guard let first = GoogleDay(firstDay), let last = GoogleDay(lastDay),
                  let end = last.adding(days: 1), first < end else { return nil }
            timing = .allDay(start: first, exclusiveEnd: end)
        } else {
            guard start < end else { return nil }
            let zone = request.zone ?? TimeZone.autoupdatingCurrent.identifier
            timing = .timed(start: start, end: end, timeZone: zone)
        }
        return .event(.init(title: cleaned, timing: timing))
    }

    private func save(_ value: GoogleMutation.Value?) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            if await writes.enqueue(source: request.source, collectionID: request.collection,
                                    baseline: request.baseline, desired: value) {
                dismiss()
            } else {
                saveFailed = true
            }
        }
    }
}

extension GoogleSnapshot.Event.Timing {
    var displayText: String {
        switch self {
        case .allDay(let day, let end):
            if let last = end.adding(days: -1), last > day {
                return "\(day.localized) – \(last.localized), all day"
            }
            return "\(day.localized), all day"
        case .timed(let start, let end, _):
            if Calendar.autoupdatingCurrent.isDate(start, inSameDayAs: end) {
                return "\(start.formatted(date: .abbreviated, time: .shortened)) – \(end.formatted(date: .omitted, time: .shortened))"
            }
            return "\(start.formatted(date: .abbreviated, time: .shortened)) – \(end.formatted(date: .abbreviated, time: .shortened))"
        }
    }
}
