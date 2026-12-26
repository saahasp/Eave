import EaveDomain
import SwiftUI

struct CommandCaptureReview: View {
    let model: ProductivityModel
    let google: GoogleConnections
    let writes: GoogleWrites
    let reminders: AppleReminders
    let controller: CommandPanelController
    let back: () -> Void
    let didSave: () -> Void

    @State private var action: CommandCapture.Action
    @State private var title: String
    @State private var timing: Timing
    @State private var date: Date
    @State private var minutes: Int
    @State private var notes = ""
    @State private var taskTimePolicy: TaskTimePolicy = .unresolved
    @State private var destination: String?
    @State private var linkedTask: FocusTaskLink?
    @State private var acknowledged = false
    @State private var saving = false
    @State private var error: String?
    @FocusState private var titleFocused: Bool

    private let warning: String?
    private let originalTitle: String
    private let originalAction: CommandCapture.Action
    private let originallyTimed: Bool
    private let originalMinutes: Int?
    private let zone: TimeZone

    private enum Timing: String, CaseIterable {
        case none = "None", date = "Date", time = "Date and time"
    }

    private enum TaskTimePolicy: String, CaseIterable {
        case unresolved = "Choose how to keep the time"
        case notes = "Keep the time in notes"
        case dateOnly = "Use only the due date"
    }

    init(draft: CommandCapture, model: ProductivityModel, google: GoogleConnections, writes: GoogleWrites,
         reminders: AppleReminders, controller: CommandPanelController, back: @escaping () -> Void,
         didSave: @escaping () -> Void) {
        self.model = model
        self.google = google
        self.writes = writes
        self.reminders = reminders
        self.controller = controller
        self.back = back
        self.didSave = didSave
        zone = .autoupdatingCurrent
        warning = draft.warning
        originalTitle = draft.title
        originalAction = draft.action
        originallyTimed = draft.time != nil || draft.day != nil
        originalMinutes = draft.minutes
        _action = State(initialValue: draft.action)
        _title = State(initialValue: draft.title)
        _date = State(initialValue: draft.time ?? draft.day?.pickerDate ?? .now)
        _timing = State(initialValue: draft.time != nil ? .time
                        : draft.day != nil || draft.action == .countdown ? .date : .none)
        _minutes = State(initialValue: draft.minutes ?? model.state.settings.focusMinutes)
        if draft.action == .focus, !draft.title.isEmpty {
            let matches = TaskOccurrence.from(google.visibleTaskLists).filter {
                !$0.item.completed && $0.title.compare(draft.title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }
            if matches.count == 1 { _linkedTask = State(initialValue: matches[0].link) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button("Back", systemImage: "chevron.left", action: back).buttonStyle(.borderless)
                    .disabled(saving)
                Spacer()
                Text("Review capture").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("esc  Back").font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal, 18).frame(height: 49)
            Divider()
            ScrollView {
                Form {
                    Picker("Action", selection: $action) {
                        ForEach(CommandCapture.Action.allCases) { Text($0.rawValue).tag($0) }
                    }
                    TextField(action == .focus ? "Objective (optional)" : "Title", text: $title)
                        .focused($titleFocused)
                    if action == .focus {
                        Stepper("Duration · \(minutes) min", value: $minutes, in: FocusSettings.minutesRange)
                        if !linkCandidates.isEmpty || linkedTask != nil {
                            Picker("Linked task", selection: $linkedTask) {
                                Text("None").tag(nil as FocusTaskLink?)
                                ForEach(linkCandidates) { task in
                                    Text("\(task.title) · \(task.list.displayTitle)").tag(Optional(task.link))
                                }
                            }
                        }
                        LabeledContent("Destination", value: "Eave Focus Timers")
                        if !model.canStartFocus {
                            Text("Focus is unavailable while a timer is active or storage is loading.").foregroundStyle(.secondary)
                        }
                    } else {
                        Picker("When", selection: $timing) {
                            if action != .countdown { Text(Timing.none.rawValue).tag(Timing.none) }
                            Text(Timing.date.rawValue).tag(Timing.date)
                            Text(Timing.time.rawValue).tag(Timing.time)
                        }
                        if timing == .date { DatePicker("Date", selection: $date, displayedComponents: .date) }
                        if timing == .time {
                            DatePicker("Date and time", selection: $date, displayedComponents: [.date, .hourAndMinute])
                            LabeledContent("Time zone", value: zone.identifier)
                        }
                        destinationField
                        if action == .task || action == .reminder {
                            TextField("Notes (optional)", text: $notes, axis: .vertical).lineLimit(1...3)
                        }
                        if action == .task && timing == .time {
                            Text("Google Tasks supports a due date. It doesn’t schedule a due time.")
                                .font(.callout).foregroundStyle(.secondary)
                            Picker("Parsed time", selection: $taskTimePolicy) {
                                ForEach(TaskTimePolicy.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }
                        }
                    }
                    if let warning = reviewWarning {
                        Label(warning, systemImage: "exclamationmark.circle")
                            .font(.callout).foregroundStyle(.secondary)
                        Toggle("I’ve reviewed the interpretation", isOn: $acknowledged)
                    }
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                    }
                }
                .formStyle(.grouped)
                .disabled(saving)
            }
            Divider()
            HStack {
                Text(footer).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button(action == .focus ? "Start Focus" : action == .task ? "Queue Task" : "Save") {
                    commit()
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(!canCommit || saving)
            }.padding(.horizontal, 18).frame(height: 52)
        }
        .onAppear { titleFocused = true }
        .onChange(of: action) {
            destination = nil
            error = nil
            acknowledged = false
            if action == .countdown && timing == .none { timing = .date }
        }
    }

    private var taskLists: [GoogleSnapshot.TaskList] { google.visibleTaskLists.filter { writes.canEditTasks($0) } }
    private var reminderLists: [AppleReminderList] {
        return reminders.shownLists.filter { reminders.canWrite($0) }
    }

    private var linkCandidates: [TaskOccurrence] {
        let search = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return TaskOccurrence.from(google.visibleTaskLists).filter { task in
            !task.item.completed && (linkedTask == task.link
                || (!search.isEmpty && task.title.localizedStandardContains(search))
                || (!originalTitle.isEmpty && task.title.localizedStandardContains(originalTitle)))
        }
    }

    @ViewBuilder private var destinationField: some View {
        switch action {
        case .task:
            if taskLists.isEmpty {
                LabeledContent("Destination", value: "No authorized Google Tasks lists")
                Text("Writable destinations appear here when the account and its list approvals are available.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Picker("Google Tasks list", selection: $destination) {
                    Text("Choose a list").tag(nil as String?)
                    ForEach(taskLists) { Text($0.displayTitle).tag(Optional($0.id)) }
                }
            }
        case .reminder:
            if reminderLists.isEmpty { LabeledContent("Destination", value: "No authorized Apple Reminders lists") }
            else {
                Picker("Apple Reminders list", selection: $destination) {
                    Text("Choose a list").tag(nil as String?)
                    ForEach(reminderLists) { Text("\($0.title) · \($0.account)").tag(Optional($0.id)) }
                }
            }
        case .countdown: LabeledContent("Destination", value: "Eave Countdowns")
        case .focus: EmptyView()
        }
    }

    private var footer: String {
        switch action {
        case .task: "Saved to the sync queue before upload."
        case .reminder: "Saved to the selected Apple Reminders list."
        case .countdown, .focus: "Saved on this Mac."
        }
    }

    private var reviewWarning: String? {
        if action != originalAction {
            if action == .focus && (originallyTimed || !notes.isEmpty) {
                return "Focus starts immediately. Confirm the captured date and notes are no longer needed."
            }
            if action != .focus, let originalMinutes {
                return "The original \(originalMinutes)-minute focus duration won’t be used for this action."
            }
            if action == .countdown, !notes.isEmpty {
                return "Countdowns save the title and target. Confirm the capture notes are no longer needed."
            }
        }
        return warning
    }

    private var canCommit: Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (action == .focus || !title.isEmpty), reviewWarning == nil || acknowledged else { return false }
        switch action {
        case .task:
            return taskLists.contains { $0.id == destination } && (timing != .time || taskTimePolicy != .unresolved)
        case .reminder: return reminderLists.contains { $0.id == destination }
        case .countdown: return model.hasRestoredLocalState && title.count <= Countdown.maximumTitleLength
        case .focus: return model.canStartFocus && title.count <= 160
            && (linkedTask == nil || linkCandidates.contains { $0.link == linkedTask })
        }
    }

    private func commit() {
        guard canCommit, !saving else { return }
        saving = true
        error = nil
        controller.commitTask = Task {
            let saved = await performCommit()
            saving = false
            controller.commitTask = nil
            if saved { didSave() }
            else if error == nil { error = "Couldn’t save. Review the current destination or timer state and try again." }
        }
    }

    private func performCommit() async -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let day = timing == .none ? nil : GoogleDay(date, in: zone)
        switch action {
        case .task:
            guard let destination, taskLists.contains(where: { $0.id == destination }) else { return false }
            var notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
            if timing == .time && taskTimePolicy == .notes {
                let captured = "Requested time: " + date.formatted(date: .abbreviated, time: .shortened) + " (" + zone.identifier + ")"
                notes = notes.isEmpty ? captured : notes + "\n" + captured
            }
            let value = GoogleMutation.Value.task(.init(title: title, completed: false, due: day,
                                                         notes: notes.isEmpty ? nil : notes))
            if writes.entries.contains(where: {
                $0.source == .tasks && $0.collectionID == destination && $0.baseline == nil
                    && $0.desired == value && writes.allows($0)
            }) {
                error = "An identical task is already in Sync Activity. Review that entry before capturing it again."
                return false
            }
            let accepted = await writes.enqueue(source: .tasks, collectionID: destination, baseline: nil, desired: value)
            if !accepted { error = writes.message }
            return accepted
        case .reminder:
            guard let destination, let list = reminderLists.first(where: { $0.id == destination }) else { return false }
            let due = timing == .time ? ReminderDue.time(date, zone: zone.identifier) : day.map(ReminderDue.day)
            let saved = await reminders.capture(in: list, fields: .init(title: title, notes: notes, complete: false, due: due))
            if !saved { error = reminders.message }
            return saved
        case .countdown:
            return await model.saveCountdown(.init(title: title, target: date, isAllDay: timing == .date, timeZoneID: zone.identifier))
        case .focus:
            let linked = linkCandidates.first { $0.link == linkedTask }
            let objective = linked?.title ?? title
            return await model.startReviewedFocus(title: objective, link: linked?.link, minutes: minutes)
        }
    }
}
