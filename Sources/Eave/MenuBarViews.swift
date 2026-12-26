import AppKit
import EaveDomain
import SwiftUI

// The menu bar extra: a stable status item and a glanceable mini-dashboard (docs/notes/menu-bar.md).
// Which items appear and their strings come from MenuBarSummary; deadlines come from OpenWork (ADR 0009).

enum MenuBarPreferences {
    /// Badge the idle status item when a deadline is due within three hours. Off by default.
    static let deadlineBadgeKey = "menu-bar.deadline-badge"
}

// MARK: Status item

/// The status item: a stable timer icon, with the digits beside it while a session is active and the readout is
/// enabled (and not already shown in the notch). It re-renders only when the model's display clock changes, which
/// happens at most once per second and only while a timer runs.
struct FocusStatusLabel: View {
    let model: ProductivityModel
    let google: GoogleConnections
    let writes: GoogleWrites
    let canvas: CanvasConnection
    @AppStorage(MenuBarPreferences.deadlineBadgeKey) private var showsBadge = false

    var body: some View {
        let timer = model.state.timer
        if timer.phase == .completed {
            Image(systemName: timer.symbol).accessibilityLabel(timer.headline)
        } else if let remaining = TimerReadout.menuBarSeconds(model.liveRemainingSeconds,
                                                              preferenceEnabled: model.state.settings.showMenuBarTime,
                                                              notchShowsTime: model.notchReadoutVisible) {
            HStack(spacing: JSpace.xs) {
                Image(systemName: timer.phase == .paused ? "pause.circle" : "timer")
                Text(focusClockText(remaining)).monospacedDigit()
            }
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(timer.headline)
            .accessibilityValue(
                Duration.seconds(remaining).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
            )
        } else if timer.phase == .idle, showsBadge {
            DeadlineBadgeLabel(google: google, writes: writes, canvas: canvas, model: model)
        } else {
            Image(systemName: timer.phase == .idle ? "timer" : timer.symbol)
                .accessibilityLabel(timer.headline)
        }
    }
}

/// The idle icon with a count of deadlines due within three hours. Updates only at the instants the count changes.
private struct DeadlineBadgeLabel: View {
    let google: GoogleConnections
    let writes: GoogleWrites
    let canvas: CanvasConnection
    let model: ProductivityModel

    var body: some View {
        let calendar = Calendar.autoupdatingCurrent
        let now = Date.now
        let candidates = OpenWork.entries(google: google, writes: writes, canvas: canvas,
                                          preferences: model.state.effectiveCanvas, now: now, calendar: calendar)
            .map(\.candidate)
        let changes = MenuBarSummary.badgeChanges(candidates, now: now, calendar: calendar)
        TimelineView(.explicit(changes)) { context in
            let count = MenuBarSummary.dueWithin(candidates, now: max(now, context.date), calendar: calendar)
            if count > 0 {
                HStack(spacing: 2) {
                    Image(systemName: "timer")
                    Image(systemName: count <= 50 ? "\(count).circle.fill" : "exclamationmark.circle.fill")
                }
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Eave, \(MenuBarSummary.badgeDescription(count: count))")
            } else {
                Image(systemName: "timer").accessibilityLabel(model.state.timer.headline)
            }
        }
    }
}

// MARK: Mini-dashboard

/// The menu bar window: Focus, Next up, Due soon, today's focus and a footer of app actions.
struct FocusMenuView: View {
    let model: ProductivityModel
    let google: GoogleConnections
    let writes: GoogleWrites
    let canvas: CanvasConnection
    let reminders: AppleReminders
    let commandBar: CommandPanelController
    let navigate: (WorkspacePage) -> Void
    let openTask: (FocusTaskLink) -> Void
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(SetupCoordinator.self) private var setup: SetupCoordinator?
    @Environment(GuidedTourController.self) private var tour: GuidedTourController?
    @Environment(\.dismiss) private var dismiss
    @State private var visible = false

    var body: some View {
        VStack(alignment: .leading, spacing: JSpace.m) {
            MenuFocusCard(model: model)
            if let error = model.storageError {
                StorageNotice(message: error, retry: model.retryStorage)
            }
            // Rendered on the first pass so the window opens at its final height; the minute schedule runs only
            // while the window is visible.
            TimelineView(MenuGlanceSchedule(paused: !visible)) { context in
                glance(at: context.date)
            }
            Divider()
            footer
        }
        .padding(JSpace.l)
        .frame(width: 340)
        .onAppear {
            model.setMenuTimeVisible(true)
            model.refreshFocusToday()
            visible = true
        }
        .onDisappear {
            model.setMenuTimeVisible(false)
            visible = false
        }
    }

    private var calendar: Calendar { .autoupdatingCurrent }

    @ViewBuilder private func glance(at now: Date) -> some View {
        VStack(alignment: .leading, spacing: JSpace.m) {
            nextUp(at: now)
            dueSoon(at: now)
            if let line = MenuBarSummary.focusLine(model.focusToday) {
                Label(line, systemImage: "chart.bar.fill")
                    .font(JFont.caption)
                    .foregroundStyle(.secondary)
                    .labelStyle(.titleAndIcon)
            }
        }
    }

    // MARK: Next up

    /// The event in progress, from the Today Schedule timeline (2.3.1), and the next timed event, which may be on a
    /// later day.
    @ViewBuilder private func nextUp(at now: Date) -> some View {
        if google.status(.calendar).connected {
            let schedule = TodaySchedule(now: now, calendar: calendar, google: google, plans: model.state.dailyPlans ?? [:],
                                         studyHours: model.state.effectiveStudyHours)
            let current = schedule.timeline.rows.lazy.compactMap { row -> (CalendarOccurrence, TimeInterval)? in
                guard case .item(let item, .current(let remaining)) = row, case .event = item.kind,
                      let event = schedule.event(for: item.id) else { return nil }
                return (event, remaining)
            }.first
            VStack(alignment: .leading, spacing: JSpace.xs) {
                MenuGroupHeader(title: "Next up")
                if let current {
                    let endsIn = MenuBarSummary.endsIn(current.1)
                    eventRow(current.0, symbol: "calendar.badge.clock", detail: endsIn, spoken: "now, \(endsIn)")
                }
                if let next = schedule.next, case .timed(let start, _, _) = next.event.timing {
                    let startsIn = MenuBarSummary.startsIn(start, now: now, calendar: calendar)
                    eventRow(next, symbol: "calendar", detail: startsIn, spoken: "starts \(startsIn)")
                } else if current == nil {
                    Text("No events in the next week").font(JFont.secondary).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func eventRow(_ occurrence: CalendarOccurrence, symbol: String, detail: String, spoken: String) -> some View {
        let title = occurrence.event.title.isEmpty ? "Untitled event" : occurrence.event.title
        return Button { show(.calendar) } label: {
            HStack(spacing: JSpace.s) {
                Image(systemName: symbol).foregroundStyle(JColor.accent).accessibilityHidden(true)
                Text(title).font(JFont.body).lineLimit(1)
                Spacer(minLength: JSpace.s)
                Text(detail).font(JFont.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .jRow()
        .accessibilityLabel("\(title), \(spoken)")
        .accessibilityHint("Opens Calendar in Eave")
    }

    // MARK: Due soon

    @ViewBuilder private func dueSoon(at now: Date) -> some View {
        let preferences = model.state.effectiveCanvas
        let entries = OpenWork.entries(google: google, writes: writes, canvas: canvas, preferences: preferences,
                                       now: now, calendar: calendar)
        let candidates = entries.map(\.candidate)
        let shown = MenuBarSummary.dueSoon(candidates, zone: calendar.timeZone)
        let total = MenuBarSummary.dueSoonCandidates(candidates).count
        let subjects = Dictionary(entries.map { ($0.candidate.id, $0.subject) }, uniquingKeysWith: { first, _ in first })
        VStack(alignment: .leading, spacing: JSpace.xs) {
            HStack(alignment: .firstTextBaseline) {
                MenuGroupHeader(title: "Due soon", count: total)
                Spacer()
                if total > shown.count {
                    Button("All in Today") { show(.today) }.buttonStyle(.link).font(JFont.caption)
                }
            }
            if shown.isEmpty {
                Text(DueSoonEmptyState.message(google: google, reminders: reminders, canvas: canvas))
                    .font(JFont.secondary).foregroundStyle(.secondary)
            }
            ForEach(shown, id: \.id) { candidate in
                if let subject = subjects[candidate.id] {
                    dueRow(candidate, subject: subject, now: now, preferences: preferences)
                }
            }
        }
    }

    private func dueRow(_ candidate: UpNext.Candidate, subject: OpenWork.Subject, now: Date,
                        preferences: CanvasPreferences) -> some View {
        let relative = candidate.deadline.map { DueWork.relative($0, now: now, calendar: calendar) } ?? ""
        let overdue = candidate.group == .overdue
        let opensCanvas: Bool = if case .canvas(let item, _) = subject { item.openURL != nil } else { false }
        return Button { open(subject) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.title).font(JFont.body).lineLimit(1)
                HStack(spacing: JSpace.s) {
                    chip(for: subject, preferences: preferences)
                    // Overdue gets a symbol as well as red, so it never depends on color alone.
                    Label {
                        Text(relative)
                    } icon: {
                        if overdue { Image(systemName: "exclamationmark.circle.fill").accessibilityHidden(true) }
                    }
                    .labelStyle(.titleAndIcon)
                    .font(JFont.caption)
                    .foregroundStyle(overdue ? JColor.overdue : .secondary)
                    .lineLimit(1)
                    // When was it due matters more than the full course name, which truncates first.
                    .layoutPriority(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .jRow()
        .accessibilityHint(opensCanvas ? "Opens in Canvas" : "Opens in Eave")
        .contextMenu {
            Button(opensCanvas ? "Open in Canvas" : "Open in Eave") { open(subject) }
            Button("Start Focus") { startFocus(subject) }.disabled(!model.canStartFocus)
        }
        .accessibilityAction(named: "Start Focus") { startFocus(subject) }
    }

    private func chip(for subject: OpenWork.Subject, preferences: CanvasPreferences) -> JChip {
        switch subject {
        case .task(let task): JChip.taskList(task.list.displayTitle)
        case .canvas(let item, _): JChip.course(item.courseCode, courseID: item.courseID, preferences: preferences)
        }
    }

    private func open(_ subject: OpenWork.Subject) {
        switch subject {
        case .task(let task):
            openTask(task.link)
            bringForward()
        case .canvas(let item, _):
            if item.openURL != nil { CanvasDueItems.openLink(item) } else { show(.today) }
        }
    }

    private func startFocus(_ subject: OpenWork.Subject) {
        guard model.canStartFocus else { return }
        switch subject {
        case .task(let task): model.startFocus(task: task)
        case .canvas(let item, let connection): model.startFocus(canvas: item, connection: connection)
        }
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 0) {
            MenuFooterRow(title: "Open Eave", symbol: "macwindow", shortcut: "⌘O") { show(.today) }
                .keyboardShortcut("o", modifiers: .command)
            Menu {
                ForEach(WorkspacePage.allCases.filter { $0 != .reminders || reminders.isShown }) { page in
                    Button(page.rawValue, systemImage: page.symbol) { show(page) }
                }
            } label: {
                // Laid out like the footer rows around it.
                HStack(spacing: JSpace.s) {
                    Label("Go to Page", systemImage: "square.grid.2x2").font(JFont.body)
                    Spacer(minLength: JSpace.s)
                    Image(systemName: "chevron.right").font(JFont.caption).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .jRow()
            MenuFooterRow(title: "Open Command Bar…", symbol: "command",
                          shortcut: commandBar.shortcut == .disabled ? nil : commandBar.shortcut.title,
                          action: commandBar.show)
            MenuFooterRow(title: "Set Up Eave…", symbol: "sparkles", shortcut: nil,
                          badge: setup?.offersSetup == true ? "New" : nil) {
                openWindow(id: SetupCoordinator.windowID)
                NSApplication.shared.activate()
            }
            if let tour {
                // The tour points at the real notch and menu bar, so this window closes first (ADR 0030).
                MenuFooterRow(title: "Take the Tour", symbol: "map", shortcut: nil) {
                    dismiss()
                    tour.start()
                }
            }
            MenuFooterRow(title: "Settings…", symbol: "gearshape", shortcut: "⌘,") {
                openSettings()
                NSApplication.shared.activate()
            }
            .keyboardShortcut(",", modifiers: .command)
            MenuFooterRow(title: "Quit Eave", symbol: "power", shortcut: "⌘Q") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        }
    }

    private func show(_ page: WorkspacePage) {
        navigate(page)
        bringForward()
    }

    private func bringForward() {
        openWindow(id: "today")
        NSApplication.shared.activate()
    }
}

// MARK: Focus card

/// Phase, digits, progress, end time and controls while active; the default start and presets while idle.
private struct MenuFocusCard: View {
    let model: ProductivityModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var timer: FocusTimer { model.state.timer }

    var body: some View {
        Group {
            if timer.phase == .idle { idle } else { active }
        }
        .jHighlight(timer.phase == .idle ? JColor.focus : timer.phaseColor)
    }

    private var idle: some View {
        let settings = model.state.settings
        return VStack(alignment: .leading, spacing: JSpace.s) {
            Label("Focus", systemImage: "timer").font(JFont.headline).accessibilityAddTraits(.isHeader)
            if let objective = timer.objective { Text(objective).font(JFont.secondary.weight(.medium)).lineLimit(2) }
            Button(action: model.startFocus) {
                Label("Start \(settings.focusMinutes)-minute focus", systemImage: "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .keyboardShortcut(.return, modifiers: .command)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: JSpace.xs)], spacing: JSpace.xs) {
                ForEach(settings.presets.filter { $0 != settings.focusMinutes }, id: \.self) { minutes in
                    Button("\(minutes) min") { model.startFocus(minutes: minutes) }
                        .accessibilityLabel("Start \(minutes)-minute focus")
                }
                Button("Pomodoro", action: model.startPomodoro)
                    .accessibilityLabel("Start Pomodoro")
            }
            .controlSize(.small)
        }
        .disabled(!model.canStartFocus)
    }

    private var active: some View {
        let seconds = model.liveRemainingSeconds ?? model.remainingSeconds
        let color = timer.phaseColor
        return VStack(alignment: .leading, spacing: JSpace.s) {
            HStack(alignment: .firstTextBaseline) {
                Label(timer.headline, systemImage: timer.symbol)
                    .font(JFont.headline)
                    .foregroundStyle(color)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: JSpace.xs)
                if timer.mode == .pomodoro {
                    Text("Round \(timer.round) of \(timer.totalRounds)")
                        .font(JFont.caption.weight(.medium)).foregroundStyle(.secondary)
                }
            }
            if let objective = timer.objective { Text(objective).font(JFont.secondary.weight(.medium)).lineLimit(2) }
            if timer.phase == .completed {
                Text(timer.upcomingInterval == nil ? "Session complete" : "Ready when you are")
                    .font(JFont.title)
            } else {
                Text(focusClockText(seconds))
                    .font(JFont.timer(40))
                    .monospacedDigit()
                    .tracking(-1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(color)
                    .contentTransition(reduceMotion ? .identity : .numericText(countsDown: true))
                    .animation(JMotion.tick(reduceMotion), value: seconds)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Time remaining")
                    .accessibilityValue(
                        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
                    )
                JPhaseProgress(fraction: timer.duration > 0 ? (timer.duration - Double(seconds)) / timer.duration : 0,
                               color: color)
            }
            HStack(spacing: JSpace.s) {
                if timer.phase == .running {
                    Text(MenuBarSummary.endsDescription(now: .now, remainingSeconds: seconds, calendar: .autoupdatingCurrent))
                } else if timer.phase == .paused {
                    Text("Paused")
                }
                Spacer(minLength: JSpace.xs)
                if let next = timer.nextDescription(settings: model.state.settings) { Text("Next · \(next)") }
            }
            .font(JFont.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            if timer.phase == .completed {
                FocusActions(model: model, startTitle: "Start focus", start: model.startFocus, controlSize: .regular)
            } else {
                controls
            }
        }
    }

    private var controls: some View {
        let paused = timer.phase == .paused
        return HStack(spacing: JSpace.s) {
            Button {
                if paused { model.resume() } else { model.pause() }
            } label: {
                Label(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill")
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.glassProminent)
            .tint(timer.phaseColor)
            .keyboardShortcut(.return, modifiers: .command)
            Button("+5 min", systemImage: "goforward.plus") { model.extendFocus() }
                .fixedSize(horizontal: true, vertical: false)
                .disabled(!model.canExtendFocus)
                .help("Add five minutes (⇧⌘=)")
                .accessibilityLabel("Add five minutes")
            Button("Stop", systemImage: "stop.fill", action: model.reset)
                .fixedSize(horizontal: true, vertical: false)
                .keyboardShortcut(".", modifiers: .command)
                .help("Stop this session")
            Spacer(minLength: 0)
            Menu {
                if timer.mode == .pomodoro {
                    Button("Skip phase", action: model.skip)
                    Button("Restart cycle", action: model.restartCycle)
                }
                Button("Restart phase", action: model.restartInterval)
            } label: {
                Label("Session", systemImage: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .labelStyle(.iconOnly)
            .fixedSize()
            .accessibilityLabel("Session options")
            .help("Session options")
        }
        .controlSize(.regular)
    }
}

// MARK: Pieces

/// Every minute while the menu bar window is visible; a single entry while it's closed, so the glance still renders
/// on the first pass without a running schedule.
private struct MenuGlanceSchedule: TimelineSchedule {
    let paused: Bool

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        if paused {
            var pending: Date? = startDate
            return AnyIterator { defer { pending = nil }; return pending }
        }
        var iterator = EveryMinuteTimelineSchedule().entries(from: startDate, mode: mode).makeIterator()
        return AnyIterator { iterator.next() }
    }
}

/// A compact group label for the menu bar window, in the caption role.
private struct MenuGroupHeader: View {
    let title: String
    var count: Int? = nil

    var body: some View {
        JGroupLabel(title: title, count: count).padding(.top, 0)
    }
}

/// A menu-like footer action with its keyboard shortcut shown at the trailing edge.
private struct MenuFooterRow: View {
    let title: String
    let symbol: String
    let shortcut: String?
    /// A short highlight, such as "New" for setup on an existing install (ADR 0027).
    var badge: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: JSpace.s) {
                Label(title, systemImage: symbol).font(JFont.body)
                if let badge { JChip(text: badge, color: JColor.accent) }
                Spacer(minLength: JSpace.s)
                if let shortcut {
                    Text(shortcut).font(JFont.secondary).foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .jRow()
    }
}
