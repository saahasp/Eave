import AppKit
import Carbon.HIToolbox
import EaveDomain
import SwiftUI

private enum PaletteCommand: Hashable {
    case focus, pomodoro, timer, extend, task, reminder, countdown, next, nextClass, agenda, due, workspace(WorkspacePage)

    static let featured: [Self] = [.task, .next, .focus, .agenda, .reminder, .pomodoro, .countdown, .due]
    static let all: [Self] = featured + [.timer, .extend, .nextClass] + WorkspacePage.allCases.map { .workspace($0) }

    var id: String {
        switch self {
        case .workspace(let page): "open-" + page.rawValue.lowercased()
        case .focus: "focus"
        case .pomodoro: "pomodoro"
        case .timer: "timer"
        case .extend: "extend"
        case .task: "task"
        case .reminder: "reminder"
        case .countdown: "countdown"
        case .next: "next"
        case .nextClass: "next-class"
        case .agenda: "agenda"
        case .due: "due"
        }
    }

    var symbol: String {
        switch self {
        case .workspace(let page): page.symbol
        case .focus: "timer"
        case .pomodoro: "repeat"
        case .timer: "playpause"
        case .extend: "plus.circle.dashed"
        case .task: "plus.circle"
        case .reminder: "bell"
        case .countdown: "hourglass"
        case .next: "arrow.right.circle"
        case .nextClass: "graduationcap"
        case .agenda: "calendar"
        case .due: "checklist"
        }
    }

    var aliases: String {
        switch self {
        case .workspace(let page): "go to " + page.rawValue
        case .focus: "study timer work start focus session"
        case .pomodoro: "start pomodoro rounds break"
        case .timer: "stop pause resume active focus timer"
        case .extend: "add 5 minutes|add five minutes|extend timer|extend focus|more time|plus 5|five more minutes"
        case .task: "new task|add a task|create a task"
        case .reminder: "add reminder|create a reminder|remind me"
        case .countdown: "create a countdown|new countdown|deadline"
        case .next: "what is my next event|what's my next event|show my next event|next commitment|next event"
        case .nextClass: "what's my next class|what is my next class|when is my next class|show my next class"
        case .agenda: "what's on my calendar today|show my agenda|show today's agenda|schedule"
        case .due: "what do i have due today|what's due today|tasks due today|overdue work"
        }
    }
}

private enum PaletteAction: Identifiable {
    case command(PaletteCommand)
    case task(TaskOccurrence)
    case event(CalendarOccurrence)
    case capture(CommandCapture)

    var id: [String] {
        switch self {
        case .command(let command): ["command", command.id]
        case .task(let task): ["task"] + task.id
        case .event(let event): ["event"] + event.id
        case .capture: ["capture"]
        }
    }
}

struct CommandBarView: View {
    let controller: CommandPanelController
    let model: ProductivityModel
    let google: GoogleConnections
    let writes: GoogleWrites
    let reminders: AppleReminders
    let navigate: (WorkspacePage, FocusTaskLink?) -> Void

    @State private var query = ""
    @State private var selected: [String]?
    @State private var hovered: [String]?
    @State private var detail: PaletteAction?
    @State private var draft: CommandCapture?
    @State private var draftCommand: PaletteCommand?
    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let results = results
        let active = results.first { $0.id == selected } ?? results.first
        VStack(spacing: 0) {
            if let draft {
                CommandCaptureReview(draft: draft, model: model, google: google, writes: writes,
                                     reminders: reminders, controller: controller, back: back) {
                    if let draftCommand { controller.record(draftCommand.id) }
                    controller.dismiss()
                }
            } else if let detail {
                detailView(detail)
            } else {
                searchHeader
                Divider()
                if let active {
                    resultsView(results, active: active)
                } else {
                    ContentUnavailableView("No results", systemImage: "magnifyingglass",
                                           description: Text("Try a task title, calendar event or workspace."))
                    .frame(maxHeight: .infinity)
                }
                Divider()
                HStack(spacing: JSpace.m) {
                    if let active {
                        Text(summary(active)).lineLimit(1)
                    } else {
                        Text("Tasks and events come from your enabled collections.")
                    }
                    Spacer(minLength: JSpace.xs)
                    if active != nil { Text("↑ ↓  Move     ↩  Select").fixedSize() }
                    Text("esc  Close").fixedSize()
                }
                .font(JFont.caption).foregroundStyle(.secondary)
                .padding(.horizontal, JSpace.l).padding(.vertical, JSpace.m)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Full-bleed Liquid Glass; the panel window is transparent and clips it to its corners. The system renders
        // it opaque under Reduce Transparency.
        .galleryGlass(.regular, in: .rect, fallback: Color(nsColor: .windowBackgroundColor))
        .tint(dailyAccent(for: colorScheme))
        .onAppear {
            searchFocused = true
        }
        .task { searchFocused = true }
        .onChange(of: query) { selected = nil; hovered = nil }
        .onAppear(perform: installKeys)
    }

    private var searchHeader: some View {
        HStack(spacing: JSpace.m) {
            Image(systemName: "magnifyingglass").font(JFont.field.weight(.medium))
                .foregroundStyle(dailyAccent(for: colorScheme)).accessibilityHidden(true)
            TextField("Search or capture…", text: $query)
                .font(JFont.field).textFieldStyle(.plain).focused($searchFocused)
                .accessibilityLabel("Search commands, tasks, and events")
            if !query.isEmpty {
                Button("Clear search", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }.padding(.horizontal, JSpace.l).padding(.vertical, JSpace.l + JSpace.xs)
    }

    private func resultsView(_ results: [PaletteAction], active: PaletteAction) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    Text(query.trimmingCharacters(in: .whitespaces).isEmpty
                         ? (controller.recents.isEmpty ? "Suggestions" : "Recent & suggested")
                         : "Results")
                        .font(JFont.caption.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, JSpace.s).padding(.vertical, JSpace.xs)
                    ForEach(results) { option in
                        let isSelected = option.id == active.id
                        Button { run(option) } label: {
                            HStack(spacing: JSpace.s) {
                                Image(systemName: symbol(option))
                                    .foregroundStyle(isSelected ? dailyAccent(for: colorScheme) : .secondary)
                                    .frame(minWidth: JSpace.xl).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(title(option)).font(JFont.secondary.weight(.medium)).lineLimit(1)
                                    Text(summary(option)).font(JFont.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: JSpace.s)
                                if isSelected {
                                    Image(systemName: "return").font(JFont.caption).foregroundStyle(.secondary)
                                }
                            }.padding(.horizontal, JSpace.s).padding(.vertical, JSpace.xs)
                                .contentShape(.rect)
                                .background(isSelected ? dailyAccent(for: colorScheme).opacity(contrast == .increased ? 0.26 : 0.14)
                                            : hovered == option.id ? Color.primary.opacity(0.05) : .clear,
                                            in: .rect(cornerRadius: JRadius.control))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityRemoveTraits(isSelected ? [] : .isSelected)
                        .onHover { over in
                            if over { hovered = option.id }
                            else if hovered == option.id { hovered = nil }
                        }
                        .id(option.id)
                    }
                }.padding(.horizontal, JSpace.s).padding(.top, JSpace.xs).padding(.bottom, JSpace.s)
            }
            .onChange(of: selected) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    private func installKeys() {
        controller.keyHandler = { code, modifiers in
            if code == kVK_Escape {
                if controller.isCommitting { return true }
                if draft != nil || detail != nil { back() }
                else { controller.dismiss() }
                return true
            }
            guard draft == nil, detail == nil,
                  modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
            let results = self.results
            guard !results.isEmpty else { return false }
            let index = results.firstIndex { $0.id == selected } ?? 0
            switch Int(code) {
            case kVK_UpArrow: selected = results[(index + results.count - 1) % results.count].id
            case kVK_DownArrow: selected = results[(index + 1) % results.count].id
            case kVK_Return, kVK_ANSI_KeypadEnter: run(results[index])
            default: return false
            }
            return true
        }
    }

    private var results: [PaletteAction] {
        let needle = normalized(query)
        let commands = PaletteCommand.all.filter { command in
            if command == .timer { return model.state.timer.phase == .paused || model.state.timer.phase == .running }
            if command == .extend { return model.canExtendFocus }
            return true
        }
        if needle.isEmpty {
            let recent = controller.recents.compactMap { id in commands.first { $0.id == id } }
            let featured = [PaletteCommand.timer, .extend].filter(commands.contains) + PaletteCommand.featured
            var seen = Set<PaletteCommand>()
            return (recent + featured).filter { seen.insert($0).inserted }.prefix(8).map(PaletteAction.command)
        }
        let now = Date()
        var ranked = commands.compactMap { command -> (Int, PaletteAction)? in
            let score = max(rank(needle, in: title(.command(command))),
                            command.aliases.split(separator: "|").map { rank(needle, in: String($0)) }.max() ?? 0)
            return score == 0 ? nil : (score + 10, .command(command))
        }
        let taskMatches = searchTasks.compactMap { task -> (Int, PaletteAction)? in
            let score = max(rank(needle, in: task.title), rank(needle, in: task.list.displayTitle) / 2)
            return score == 0 ? nil : (score + (task.item.completed ? 0 : 5), .task(task))
        }
        let eventMatches = searchableEvents.compactMap { event -> (Int, PaletteAction)? in
            let score = max(rank(needle, in: event.event.title), rank(needle, in: event.event.location ?? "") / 2)
            return score == 0 ? nil : (score, .event(event))
        }
        ranked += taskMatches + eventMatches

        if needle.count >= 3 && !query.trimmingCharacters(in: .whitespaces).hasSuffix("?") {
            let interpretation = CommandCapture.interpret(query, now: now, calendar: .autoupdatingCurrent)
            let hasFields = interpretation.day != nil || interpretation.minutes != nil || interpretation.warning != nil
            let explicit = interpretation.action != .task || query.lowercased().hasPrefix("create task ")
                || query.lowercased().hasPrefix("add task ")
            ranked.append((explicit || hasFields ? 86 : 15, .capture(interpretation)))
        }
        return ranked.sorted {
            if $0.0 != $1.0 { return $0.0 > $1.0 }
            return title($0.1).localizedStandardCompare(title($1.1)) == .orderedAscending
        }.prefix(35).map(\.1)
    }

    private var searchTasks: [TaskOccurrence] { TaskOccurrence.from(google.visibleTaskLists) }

    private var searchableEvents: [CalendarOccurrence] {
        GoogleSnapshot.CalendarList.deduplicated(google.displayedCalendars).flatMap { calendar in
            calendar.events.map { CalendarOccurrence(collection: calendar, event: $0) }
        }
    }

    private func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    private func rank(_ query: String, in text: String) -> Int {
        let text = normalized(text)
        if query == text { return 100 }
        if text.hasPrefix(query) { return 75 }
        if text.contains(query) { return 62 }
        let tokens = query.split(separator: " ")
        return tokens.count > 1 && tokens.allSatisfy { text.contains($0) } ? 45 : 0
    }

    private func run(_ action: PaletteAction) {
        switch action {
        case .capture(let capture):
            review(capture, command: captureCommand(for: capture.action))
        case .task, .event:
            detail = action
        case .command(let command):
            switch command {
            case .focus, .pomodoro:
                guard model.canStartFocus else { detail = action; return }
                if command == .focus { model.startFocus() } else { model.startPomodoro() }
                finish(command)
            case .timer:
                if model.state.timer.phase == .paused { model.resume() } else { model.pause() }
                finish(command)
            case .extend:
                model.extendFocus()
                finish(command)
            case .task: review(.init(action: .task), command: command)
            case .reminder: review(.init(action: .reminder), command: command)
            case .countdown: review(.init(action: .countdown), command: command)
            case .next, .nextClass, .agenda, .due:
                controller.record(command.id)
                detail = action
            case .workspace(let page):
                controller.record(command.id)
                open(page)
            }
        }
    }

    private func finish(_ command: PaletteCommand) {
        controller.record(command.id)
        controller.dismiss()
    }

    private func review(_ capture: CommandCapture, command: PaletteCommand) {
        draftCommand = command
        draft = capture
    }

    private func captureCommand(for action: CommandCapture.Action) -> PaletteCommand {
        switch action {
        case .task: .task
        case .reminder: .reminder
        case .countdown: .countdown
        case .focus: .focus
        }
    }

    private func back() {
        draft = nil
        detail = nil
        searchFocused = true
    }

    private func open(_ page: WorkspacePage, task: FocusTaskLink? = nil) {
        controller.dismiss(restore: false)
        navigate(page, task)
    }

    private func detailView(_ action: PaletteAction) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button("Back", systemImage: "chevron.left", action: back).buttonStyle(.borderless)
                Spacer()
                Text("esc  Back").font(JFont.caption).foregroundStyle(.secondary)
            }.padding(JSpace.l)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: JSpace.m) {
                    Label(title(action), systemImage: symbol(action)).font(JFont.title)
                        .accessibilityAddTraits(.isHeader)
                    switch action {
                    case .task(let task):
                        Text(summary(action)).foregroundStyle(.secondary)
                        if let notes = task.item.notes, !notes.isEmpty { Text(notes).font(JFont.secondary).lineLimit(6) }
                        HStack {
                            Button("Open Task") { open(.tasks, task: task.link) }
                            if !task.item.completed {
                                Button("Start Linked Focus", systemImage: "play") {
                                    model.startFocus(task: task)
                                    finish(.focus)
                                }.buttonStyle(.glassProminent).disabled(!model.canStartFocus)
                            }
                        }
                    case .event(let occurrence): eventDetail(occurrence)
                    case .command(let command): commandDetail(command)
                    case .capture: EmptyView()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(JSpace.xl)
            }
        }
    }

    @ViewBuilder
    private func commandDetail(_ command: PaletteCommand) -> some View {
        let now = Date()
        let calendar = Calendar.autoupdatingCurrent
        let day = GoogleDay(now, in: calendar.timeZone)
        switch command {
        case .agenda, .next, .nextClass:
            let today = CalendarOccurrence.on(now, in: google.calendarProjection(on: day), calendar: calendar)
            if command == .next || command == .nextClass {
                if let event = searchableEvents.filter({
                    if command == .nextClass && !looksLikeClass($0.event.title) { return false }
                    if case .timed(let start, _, _) = $0.event.timing { return start > now }
                    return false
                }).min(by: { start($0) < start($1) }) {
                    Button(title(.event(event))) { detail = .event(event) }.buttonStyle(.link)
                    eventDetail(event)
                } else {
                    Text(google.hasCalendarCoverage(on: day)
                         ? command == .nextClass ? "No class identified in the synced calendars."
                         : "No upcoming event in the synced calendars." : "Calendar data is unavailable.")
                        .foregroundStyle(.secondary)
                }
            } else if today.isEmpty {
                Text(google.hasCalendarCoverage(on: day) ? "No events in the enabled calendars today." : "Today’s calendar data is unavailable.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(today) { event in
                    Button { detail = .event(event) } label: {
                        HStack {
                            Text(event.timeLabel(on: now)).font(JFont.caption.monospacedDigit()).foregroundStyle(.secondary)
                                .frame(minWidth: 118, alignment: .leading)
                            Text(title(.event(event))).lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.right").font(JFont.caption)
                        }.workspaceItemRow()
                    }.buttonStyle(.plain)
                }
            }
            Button("Open Calendar") { open(.calendar) }.buttonStyle(.link)
        case .due:
            let tasks = searchTasks.filter { !$0.item.completed && $0.item.due.map { $0 <= day } == true }
            let dueReminders = reminders.permission == .available ? reminders.lists.filter { reminders.reads($0.id) }
                .flatMap(\.items).filter { !$0.fields.complete && $0.fields.due.map { $0.localDay <= day } == true } : []
            if tasks.isEmpty && dueReminders.isEmpty {
                Text(google.status(.tasks).snapshot != nil || reminders.permission == .available
                     ? "No due or overdue work in the available lists." : "Task and reminder data are unavailable.")
                    .foregroundStyle(.secondary)
            }
            ForEach(tasks) { task in
                Button { detail = .task(task) } label: {
                    Label(task.title, systemImage: "checkmark.circle").workspaceItemRow()
                }.buttonStyle(.plain)
            }
            ForEach(dueReminders) { item in
                Label(item.fields.title, systemImage: "bell").workspaceItemRow()
            }
            Button("Open Today") { open(.today) }.buttonStyle(.link)
        case .focus, .pomodoro:
            Text(model.hasRestoredLocalState ? "A timer is already active." : "Waiting for local storage.")
                .foregroundStyle(.secondary)
            Button("Open Focus Timers") { open(.focus) }.buttonStyle(.link)
        default: EmptyView()
        }
    }

    private func looksLikeClass(_ title: String) -> Bool {
        title.range(of: #"\b(?:\d{2}[- ]\d{3}|lecture|recitation|class|seminar)\b"#,
                    options: [.regularExpression, .caseInsensitive]) != nil
    }

    private func start(_ occurrence: CalendarOccurrence) -> Date {
        if case .timed(let date, _, _) = occurrence.event.timing { return date }
        return .distantFuture
    }

    private func eventDetail(_ occurrence: CalendarOccurrence) -> some View {
        VStack(alignment: .leading, spacing: JSpace.s) {
            Text(occurrence.event.timing.displayText).foregroundStyle(.secondary)
            Text(occurrence.collection.displayTitleWithAccount).font(JFont.caption).foregroundStyle(.secondary)
            if let location = occurrence.event.location, !location.isEmpty {
                Label(location, systemImage: "location").font(JFont.secondary)
            }
            HStack(spacing: JSpace.m) {
                if let url = occurrence.meetingURL {
                    Button("Join Meeting") { launch(url) }.buttonStyle(.glassProminent)
                }
                if let url = occurrence.sourceURL { Button("Event Details") { launch(url) } }
            }
        }
    }

    private func launch(_ url: URL) {
        controller.dismiss(restore: false)
        NSWorkspace.shared.open(url)
    }

    private func symbol(_ action: PaletteAction) -> String {
        switch action {
        case .command(let command): command.symbol
        case .task: "checkmark.circle"
        case .event: "calendar"
        case .capture: "text.badge.plus"
        }
    }

    private func title(_ action: PaletteAction) -> String {
        switch action {
        case .task(let task): return task.title
        case .event(let event): return event.event.title.isEmpty ? "Untitled event" : event.event.title
        case .capture(let capture): return "Review " + capture.action.rawValue.lowercased()
        case .command(let command):
            switch command {
            case .focus: return "Start Focus"
            case .pomodoro: return "Start Pomodoro"
            case .timer: return model.state.timer.phase == .paused ? "Resume Timer" : "Pause Timer"
            case .extend: return "Add \(FocusTimer.defaultExtensionMinutes) Minutes"
            case .task: return "Create Task"
            case .reminder: return "Create Reminder"
            case .countdown: return "Create Countdown"
            case .next: return "Show Next Event"
            case .nextClass: return "Show Next Class"
            case .agenda: return "Show Today’s Agenda"
            case .due: return "Show Due Work"
            case .workspace(let page): return "Open \(page.rawValue)"
            }
        }
    }

    private func summary(_ action: PaletteAction) -> String {
        switch action {
        case .task(let task):
            [task.list.displayTitle, task.item.completed ? "Completed" : task.item.due?.localized].compactMap { $0 }.joined(separator: " · ")
        case .event(let event):
            event.event.timing.displayText
        case .capture(let capture):
            [capture.title.isEmpty ? nil : capture.title, capture.day?.localized,
             capture.minutes.map { "\($0) min" }, capture.warning == nil ? nil : "Review needed"]
                .compactMap { $0 }.joined(separator: " · ")
        case .command(let command):
            switch command {
            case .focus: "Start a \(model.state.settings.focusMinutes)-minute focus session"
            case .pomodoro: "\(model.state.settings.pomodoroMinutes)-minute focus rounds with breaks"
            case .timer: model.state.timer.headline
            case .extend: model.focusEndDate.map { "\(model.state.timer.interval.title) ends at \($0.formatted(date: .omitted, time: .shortened))" }
                ?? model.state.timer.headline
            case .task: "Add it to one of your Google Tasks lists"
            case .reminder: "Add it to one of your Reminders lists"
            case .countdown: "Count down to a date"
            case .next: "Time, location, and meeting details"
            case .nextClass: "Find course codes, lectures, or recitations"
            case .agenda: "Events from enabled calendars"
            case .due: "Open tasks and reminders due through today"
            case .workspace: "Eave workspace"
            }
        }
    }
}
