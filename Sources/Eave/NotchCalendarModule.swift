import AppKit
import EaveDomain
import EavePlatform
import Observation
import SwiftUI
@preconcurrency import UserNotifications

// Owner: calendar and weather stream (Eave 2.6 · Notch Platform). The expanded Calendar module: a month mini-calendar
// with event and deadline dots, the meeting glance with Join, the selected day's agenda and a quick event form, plus
// meeting start notifications and the stream's settings. Weather lives in NotchWeather.swift.

extension NotchModuleLayout {
    static let calendar = NotchModuleLayout(naturalSize: CGSize(width: 640, height: 336))
}

struct NotchCalendarModule: View {
    let controller: NotchController
    let google: GoogleConnections
    let nowPlaying: Bool
    @State private var selected = Calendar.autoupdatingCurrent.startOfDay(for: .now)
    /// The month the mini-calendar shows; it follows the selected day until the month arrows move it.
    @State private var month = Calendar.autoupdatingCurrent.startOfDay(for: .now)
    @State private var draft: QuickEventDraft?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            content(now: context.date, calendar: .autoupdatingCurrent)
        }
    }

    private func content(now: Date, calendar: Calendar) -> some View {
        HStack(alignment: .top, spacing: JSpace.l + 2) {
            NotchMiniMonth(google: google, writes: controller.context.writes, canvas: controller.context.canvas,
                           model: controller.model, month: $month, selected: selected, now: now, calendar: calendar,
                           select: select)
                .frame(width: NotchMiniMonth.width)
            VStack(alignment: .leading, spacing: JSpace.s) {
                NotchMeetingGlance(google: google, now: now, calendar: calendar)
                dayHeader(now: now, calendar: calendar)
                if let draft {
                    NotchQuickEventForm(controller: controller, google: google, day: selected, draft: draft,
                                        calendar: calendar, close: { self.draft = nil })
                        .id(GoogleDay(selected, in: calendar.timeZone))
                } else {
                    NotchDayAgenda(controller: controller, google: google, day: selected, now: now, calendar: calendar)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .onChange(of: GoogleDay(now, in: calendar.timeZone)) { previous, _ in
            // Past midnight, a view still on "Today" moves to the new day.
            if GoogleDay(selected, in: calendar.timeZone) == previous { select(calendar.startOfDay(for: now)) }
        }
    }

    private func select(_ date: Date) {
        let calendar = Calendar.autoupdatingCurrent
        selected = calendar.startOfDay(for: date)
        month = selected
        if draft != nil {
            draft = QuickEventDraft.starting(on: selected, now: .now, calendar: calendar)
        }
    }

    // MARK: Day header

    private func dayHeader(now: Date, calendar: Calendar) -> some View {
        let isToday = calendar.isDate(selected, inSameDayAs: now)
        let title = Self.dayTitle(selected, now: now, calendar: calendar)
        let relative = title == "Today" || title == "Tomorrow" || title == "Yesterday"
        return HStack(spacing: 6) {
            // The date beside "Today" or "Tomorrow", quieter, when it fits.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title).font(NotchStyle.sectionHeader).foregroundStyle(.notchPrimary)
                    if relative {
                        Text(selected.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
                            .weekday(.abbreviated).month(.abbreviated).day()))
                            .font(JFont.caption.weight(.medium)).foregroundStyle(.notchSecondary)
                    }
                }
                .fixedSize()
                Text(title).font(NotchStyle.sectionHeader).foregroundStyle(.notchPrimary)
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            if isToday {
                NotchWeatherSummary(weather: controller.weather, preferences: controller.settings.calendar, now: now)
            }
            Spacer(minLength: JSpace.xs)
            HStack(spacing: 0) {
                navButton("chevron.left", label: "Previous day", help: "Previous day") {
                    select(NotchMonth.day(selected, movedBy: -1, calendar: calendar))
                }
                Button("Today") { select(now) }
                    .buttonStyle(NotchPillButtonStyle()).fixedSize()
                    .disabled(isToday).help("Go to today")
                navButton("chevron.right", label: "Next day", help: "Next day") {
                    select(NotchMonth.day(selected, movedBy: 1, calendar: calendar))
                }
            }
            navButton(draft == nil ? "plus" : "xmark", label: draft == nil ? "New event" : "Cancel new event",
                      help: draft == nil ? "New event on this day" : "Cancel") {
                draft = draft == nil ? QuickEventDraft.starting(on: selected, now: now, calendar: calendar) : nil
            }
            navButton("arrow.up.right.square", label: "Open this day in Calendar", help: "Open in Calendar") {
                NotchCalendarRoute.open(selected, controller: controller)
            }
        }
    }

    private func navButton(_ symbol: String, label: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(NotchIconButtonStyle.quiet(size: 24))
            .accessibilityLabel(label)
            .help(help)
    }

    static func dayTitle(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        let offset = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day
        if offset == 1 { return "Tomorrow" }
        if offset == -1 { return "Yesterday" }
        let style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).weekday(.abbreviated).month(.abbreviated).day()
        return calendar.isDate(date, equalTo: now, toGranularity: .year)
            ? date.formatted(style) : date.formatted(style.year())
    }
}

// MARK: Opening the main window

/// "Open in Calendar": the day for the main window's Calendar page to show the next time it opens. The workspace takes
/// it when it routes to the Calendar page.
@MainActor
enum NotchCalendarRoute {
    private static var pending: Date?

    static func open(_ day: Date, controller: NotchController?) {
        pending = day
        controller?.open(.calendar)
    }

    /// The requested day, once.
    static func take() -> Date? {
        defer { pending = nil }
        return pending
    }
}

// MARK: Mini-calendar

/// The month with an event dot (a circle) and a deadline dot (a diamond) under each day, so the two differ by shape as
/// well as color. Arrow keys move the selection while the grid has keyboard focus.
private struct NotchMiniMonth: View {
    static let width: CGFloat = 196
    private static let cell = CGSize(width: 28, height: 27)

    let google: GoogleConnections
    let writes: GoogleWrites
    let canvas: CanvasConnection
    let model: ProductivityModel
    @Binding var month: Date
    let selected: Date
    let now: Date
    let calendar: Calendar
    let select: (Date) -> Void
    @FocusState private var focused: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.self) private var environment

    var body: some View {
        let cells = NotchMonth.grid(containing: month, calendar: calendar)
        let deadlines = OpenWork.entries(google: google, writes: writes, canvas: canvas,
                                         preferences: model.state.effectiveCanvas, now: now, calendar: calendar)
            .compactMap(\.candidate.deadline)
        let marks = NotchMonth.marks(for: cells, calendar: calendar, calendars: { day in
            google.hasCalendarCoverage(on: day) ? google.calendarProjection(on: day) : nil
        }, deadlines: deadlines)
        VStack(alignment: .leading, spacing: JSpace.xs) {
            HStack(spacing: 2) {
                Text(month.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.wide).year()))
                    .font(.system(.callout, design: .rounded, weight: .semibold)).foregroundStyle(.notchPrimary)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                monthButton("chevron.left", label: "Previous month", by: -1)
                monthButton("chevron.right", label: "Next month", by: 1)
            }
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(NotchMonth.weekdays(calendar: calendar).enumerated()), id: \.offset) { _, weekday in
                        Text(weekday.symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(.notchTertiary)
                            .frame(width: Self.cell.width, height: 14)
                            .accessibilityLabel(weekday.name)
                    }
                }
                .accessibilityHidden(true)
                ForEach(0..<NotchMonth.weeks, id: \.self) { week in
                    GridRow {
                        ForEach(cells[(week * 7)..<min(cells.count, week * 7 + 7)]) { cell in
                            dayCell(cell, marks: marks[cell.day] ?? .init())
                        }
                    }
                }
            }
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .overlay {
                // Quiet, since the grid can take focus when the panel opens; full strength under Increase Contrast.
                if focused {
                    RoundedRectangle(cornerRadius: JRadius.control)
                        .strokeBorder(JColor.accent.opacity(contrast == .increased ? 1 : 0.45),
                                      lineWidth: contrast == .increased ? 2 : 1)
                        .allowsHitTesting(false)
                }
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                let days = switch press.key {
                case .leftArrow: -1
                case .rightArrow: 1
                case .upArrow: -7
                default: 7
                }
                select(NotchMonth.day(selected, movedBy: days, calendar: calendar))
                return .handled
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Month calendar")
            HStack(spacing: JSpace.s) {
                legend(Circle().fill(.notchSecondary), "Events")
                legend(Rectangle().fill(JColor.attention).rotationEffect(.degrees(45)), "Due")
            }
            .font(.system(size: 10)).foregroundStyle(.notchTertiary)
            .accessibilityHidden(true)
        }
    }

    private func monthButton(_ symbol: String, label: String, by months: Int) -> some View {
        Button { month = NotchMonth.month(month, movedBy: months, calendar: calendar) } label: {
            Image(systemName: symbol)
        }
        .buttonStyle(NotchIconButtonStyle.quiet(size: 22)).accessibilityLabel(label).help(label)
    }

    private func legend(_ mark: some View, _ title: String) -> some View {
        HStack(spacing: 3) {
            mark.frame(width: 4, height: 4)
            Text(title)
        }
    }

    private func dayCell(_ cell: NotchMonth.Cell, marks: NotchMonth.Marks) -> some View {
        let isSelected = calendar.isDate(cell.date, inSameDayAs: selected)
        let isToday = calendar.isDate(cell.date, inSameDayAs: now)
        let number = calendar.component(.day, from: cell.date)
        return Button { select(cell.date) } label: {
            VStack(spacing: 2) {
                // Today is a solid accent circle; the selected day sits on a soft accent chip.
                Text(number.formatted())
                    .font(.system(size: 11, weight: isToday || isSelected ? .bold : .medium).monospacedDigit())
                    .foregroundStyle(isToday ? AnyShapeStyle(NotchStyle.label(on: JColor.accent.resolve(in: environment)))
                                     : isSelected ? AnyShapeStyle(NotchTone.notchPrimary)
                                     : cell.inMonth ? AnyShapeStyle(NotchTone.notchPrimary)
                                     : AnyShapeStyle(NotchTone.notchTertiary))
                    .frame(width: 20, height: 18)
                    .background {
                        if isToday { Circle().fill(JColor.accent) }
                    }
                    .overlay {
                        if isToday, contrast == .increased { Circle().strokeBorder(.white, lineWidth: 1) }
                    }
                HStack(spacing: 2) {
                    ForEach(0..<marks.eventDots, id: \.self) { _ in
                        Circle().fill(cell.inMonth ? AnyShapeStyle(NotchTone.notchSecondary)
                                                   : AnyShapeStyle(NotchTone.notchTertiary)).frame(width: 4, height: 4)
                    }
                    if marks.deadlines > 0 {
                        Rectangle().fill(JColor.attention.opacity(cell.inMonth ? 1 : 0.5))
                            .frame(width: 3.5, height: 3.5).rotationEffect(.degrees(45))
                            .frame(width: 5, height: 5)
                    }
                }
                .frame(height: 5)
            }
            .frame(width: Self.cell.width, height: Self.cell.height)
            .background {
                if isSelected {
                    let chip = RoundedRectangle(cornerRadius: 8, style: .continuous)
                    chip.fill(JColor.accent.opacity(contrast == .increased ? 0.4 : 0.25))
                        .overlay {
                            if contrast == .increased { chip.strokeBorder(JColor.accent, lineWidth: 1) }
                        }
                        .padding(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel(accessibilityLabel(cell, marks: marks, isToday: isToday))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func accessibilityLabel(_ cell: NotchMonth.Cell, marks: NotchMonth.Marks, isToday: Bool) -> String {
        let style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).weekday(.wide).month(.wide).day()
        var parts = [cell.date.formatted(style)]
        if isToday { parts.append("today") }
        if !marks.covered {
            parts.append("events not synced")
        } else if marks.events > 0 {
            parts.append(marks.events == 1 ? "1 event" : "\(marks.events) events")
        }
        if marks.deadlines > 0 { parts.append(marks.deadlines == 1 ? "1 deadline" : "\(marks.deadlines) deadlines") }
        return parts.joined(separator: ", ")
    }
}

// MARK: Glance

/// The lead event: a meeting in progress with a link, otherwise the next timed event, with a countdown and Join or
/// Open, on the module's one card.
private struct NotchMeetingGlance: View {
    let google: GoogleConnections
    let now: Date
    let calendar: Calendar

    var body: some View {
        let days = NotchAgenda.upcoming(from: now, calendar: calendar) { day in
            (google.calendarProjection(on: day), google.calendarAvailabilityIsComplete(on: day, now: now))
        }
        let complete = days.allSatisfy(\.hasCompleteCoverage)
        if let lead = NotchGlance.lead(in: days, hasMeeting: { MeetingLink.detect($0) != nil }) {
            summary(lead.row, complete: complete)
        } else {
            Label(complete ? "No more events in the next three days." : "No upcoming events in synced calendars.",
                  systemImage: complete ? "calendar" : "exclamationmark.circle")
                .font(JFont.caption).foregroundStyle(.notchSecondary)
        }
    }

    private func summary(_ row: NotchAgenda.Row, complete: Bool) -> some View {
        let title = row.event.displayTitle
        let link = MeetingLink.detect(row.event)
        let occurrence = CalendarOccurrence(collection: row.collection, event: row.event)
        let clock = Date.FormatStyle(date: .omitted, time: .shortened, calendar: calendar, timeZone: calendar.timeZone)
        var countdown: String?
        var when: String?
        if case .timed(let start, let end, _) = row.event.timing {
            countdown = NotchGlance.countdown(start: start, end: end, now: now)
            let day = calendar.isDate(start, inSameDayAs: now) ? "" : NotchCalendarModule.dayTitle(start, now: now, calendar: calendar) + " "
            when = day + start.formatted(clock) + (end > start ? " – \(end.formatted(clock))" : "")
        }
        let status = row.status == .now ? "Now" : "Next"
        return HStack(alignment: .center, spacing: JSpace.m) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: JSpace.xs) {
                    Text(status).fontWeight(.semibold).foregroundStyle(JColor.accent)
                    if let countdown { Text(countdown).foregroundStyle(.notchSecondary) }
                    if !complete {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(.notchSecondary)
                            .help("Some calendar coverage is missing or out of date.")
                            .accessibilityLabel("Some calendar coverage is missing")
                    }
                }
                .font(JFont.caption.monospacedDigit())
                Text(title).font(.system(.callout, design: .rounded, weight: .semibold))
                    .foregroundStyle(.notchPrimary).lineLimit(1)
                Text([when, row.collection.displayTitleWithAccount].compactMap { $0 }.joined(separator: " · "))
                    .font(JFont.caption.monospacedDigit()).foregroundStyle(.notchSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let link {
                Button { NSWorkspace.shared.open(link.url) } label: {
                    Label(link.provider == .other ? "Join" : "Join \(link.provider.rawValue)", systemImage: "video.fill")
                        .lineLimit(1)
                }
                .buttonStyle(NotchPillButtonStyle(prominent: true))
                .accessibilityLabel("Join \(title)\(link.provider == .other ? "" : " on \(link.provider.rawValue)")")
                .help("Join the meeting")
            } else if let url = occurrence.sourceURL {
                Link(destination: url) { Label("Open", systemImage: "arrow.up.right") }
                    .buttonStyle(NotchPillButtonStyle())
                    .accessibilityLabel("Open \(title) in Google Calendar").help("Open event")
            }
        }
        .padding(.vertical, JSpace.s)
        .padding(.leading, JSpace.l + 2)
        .padding(.trailing, JSpace.s)
        .background(alignment: .leading) {
            // The calendar color, always beside the calendar name in the text.
            NotchColorBar(color: row.collection.displayColor).padding(.vertical, JSpace.s).padding(.leading, JSpace.s)
        }
        .notchCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(["\(status): \(title)", countdown, when].compactMap { $0 }.joined(separator: ", "))
    }
}

// MARK: Day agenda

/// The selected day: its events, then the Google Tasks and Canvas work due that day.
private struct NotchDayAgenda: View {
    let controller: NotchController
    let google: GoogleConnections
    let day: Date
    let now: Date
    let calendar: Calendar

    private struct Due: Identifiable {
        let entry: OpenWork.Entry
        var id: String { entry.candidate.id }
    }

    var body: some View {
        let civil = GoogleDay(day, in: calendar.timeZone)
        let covered = google.hasCalendarCoverage(on: civil)
        let events = covered ? CalendarOccurrence.on(day, in: google.calendarProjection(on: civil), calendar: calendar) : []
        let due = OpenWork.entries(google: google, writes: controller.context.writes, canvas: controller.context.canvas,
                                   preferences: controller.model.state.effectiveCanvas, now: now, calendar: calendar)
            .compactMap { entry -> (entry: OpenWork.Entry, deadline: DueDeadline)? in
                guard let deadline = entry.candidate.deadline, deadline.day(in: calendar.timeZone) == civil else { return nil }
                return (entry, deadline)
            }
            .sorted { DueWork.precedes(($0.deadline, $0.entry.candidate.title), ($1.deadline, $1.entry.candidate.title),
                                       in: calendar.timeZone) }
            .map { Due(entry: $0.entry) }
        Group {
            if events.isEmpty && due.isEmpty {
                Text(covered ? "Nothing scheduled or due." : "Events for this day aren’t synced. Nothing is due.")
                    .font(JFont.secondary).foregroundStyle(.notchSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if !covered {
                            Label("Events for this day aren’t synced.", systemImage: "calendar.badge.exclamationmark")
                                .font(JFont.caption).foregroundStyle(.notchSecondary)
                        }
                        ForEach(events) { eventRow($0) }
                        if !due.isEmpty {
                            Text("Due").font(JFont.caption.weight(.semibold)).foregroundStyle(.notchSecondary)
                                .textCase(.uppercase)
                                .padding(.top, events.isEmpty ? 0 : 6).padding(.leading, 6)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(due) { dueRow($0.entry) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
    }

    private func eventRow(_ occurrence: CalendarOccurrence) -> some View {
        let title = occurrence.event.displayTitle
        let link = MeetingLink.detect(occurrence.event)
        let past: Bool = if case .timed(_, let end, _) = occurrence.event.timing { end <= now } else { false }
        return HStack(alignment: .center, spacing: JSpace.s) {
            NotchColorBar(color: occurrence.collection.displayColor).frame(height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(NotchStyle.rowTitle).foregroundStyle(.notchPrimary).lineLimit(1)
                Text(occurrence.collection.displayTitleWithAccount)
                    .font(JFont.caption).foregroundStyle(.notchSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let link, !past {
                Button { NSWorkspace.shared.open(link.url) } label: { Image(systemName: "video") }
                    .buttonStyle(NotchIconButtonStyle.quiet(size: 24))
                    .accessibilityLabel("Join \(title)").help("Join on \(link.provider == .other ? "video call" : link.provider.rawValue)")
            }
            if let url = occurrence.sourceURL {
                Link(destination: url) { Image(systemName: "arrow.up.right") }
                    .buttonStyle(NotchIconButtonStyle.quiet(size: 24))
                    .accessibilityLabel("Open \(title) in Google Calendar").help("Open event")
            }
            time(occurrence.event.timing).frame(minWidth: 48, alignment: .trailing)
        }
        .padding(.vertical, 5).padding(.horizontal, 6)
        .notchRow()
        .opacity(past ? 0.6 : 1)
        .help(title)
        .accessibilityElement(children: .contain)
    }

    /// The trailing time column: the start in white over the end in gray.
    @ViewBuilder private func time(_ timing: GoogleSnapshot.Event.Timing) -> some View {
        switch timing {
        case .allDay:
            Text("All day").font(JFont.caption.weight(.medium)).foregroundStyle(.notchSecondary)
        case .timed(let start, let end, _):
            let clock = Date.FormatStyle(date: .omitted, time: .shortened, calendar: calendar, timeZone: calendar.timeZone)
            VStack(alignment: .trailing, spacing: 1) {
                Text(start < day ? "Continues" : start.formatted(clock))
                    .font(JFont.caption.weight(.semibold).monospacedDigit()).foregroundStyle(.notchPrimary)
                if end > start {
                    Text(end.formatted(clock)).font(JFont.caption.monospacedDigit()).foregroundStyle(.notchSecondary)
                }
            }
            .lineLimit(1)
        }
    }

    private func dueRow(_ entry: OpenWork.Entry) -> some View {
        let clock = Date.FormatStyle(date: .omitted, time: .shortened, calendar: calendar, timeZone: calendar.timeZone)
        let time: String? = if case .instant(let date)? = entry.candidate.deadline { date.formatted(clock) } else { nil }
        let symbol: String
        let tint: Color
        let source: String
        switch entry.subject {
        case .task(let task):
            symbol = "checklist"
            tint = JColor.googleTasks
            source = "Google Tasks · \(task.list.displayTitle)"
        case .canvas(let item, _):
            symbol = "graduationcap"
            tint = JColor.canvas
            source = controller.model.state.effectiveCanvas.courseLabel(for: item) ?? "Canvas"
        }
        return Button { open(entry.subject) } label: {
            HStack(alignment: .center, spacing: JSpace.s) {
                NotchColorBar(color: tint).frame(height: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.candidate.title).font(NotchStyle.rowTitle).foregroundStyle(.notchPrimary)
                        .lineLimit(1)
                    Label(source, systemImage: symbol).labelStyle(CalendarSourceLabelStyle(color: tint))
                        .font(JFont.caption).foregroundStyle(.notchSecondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Text(time ?? "Any time").font(JFont.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(time == nil ? AnyShapeStyle(NotchTone.notchSecondary)
                                                 : AnyShapeStyle(NotchTone.notchPrimary))
                    .frame(minWidth: 48, alignment: .trailing)
            }
            .padding(.vertical, 5).padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .notchRow()
        .accessibilityLabel("\(entry.candidate.title), due \(time ?? "this day"), \(source)")
        .accessibilityHint("Opens it")
        .help(entry.candidate.title)
    }

    private func open(_ subject: OpenWork.Subject) {
        switch subject {
        case .task(let task): controller.open(.tasks, task: task.link)
        case .canvas(let item, _):
            if item.openURL != nil { CanvasDueItems.openLink(item) } else { controller.open(.today) }
        }
    }
}

// MARK: Quick event

/// A compact event form for the selected day. It queues through the existing Google outbox, and only to a calendar
/// approved for writes, exactly like the Calendar page: `GoogleWrites.enqueue` checks the approval again.
private struct NotchQuickEventForm: View {
    let controller: NotchController
    let google: GoogleConnections
    let day: Date
    let calendar: Calendar
    let close: () -> Void
    @State private var draft: QuickEventDraft
    @State private var saving = false
    @State private var failure: String?
    @FocusState private var titleFocused: Bool

    init(controller: NotchController, google: GoogleConnections, day: Date, draft: QuickEventDraft, calendar: Calendar,
         close: @escaping () -> Void) {
        self.controller = controller
        self.google = google
        self.day = day
        self.calendar = calendar
        self.close = close
        _draft = State(initialValue: draft)
    }

    private var writes: GoogleWrites { controller.context.writes }
    private var preferences: NotchCalendarPreferences { controller.settings.calendar }

    /// The same destinations the Calendar page offers: owned, approved calendars on the primary account.
    private var destinations: [GoogleSnapshot.CalendarList] {
        google.displayedCalendars.filter { $0.displayAccount == nil && writes.canEditCalendar($0) }
    }

    private var destination: GoogleSnapshot.CalendarList? {
        destinations.first { $0.id == preferences.quickCalendarID } ?? destinations.first
    }

    var body: some View {
        if let destination {
            form(destination)
        } else {
            unavailable
        }
    }

    private func form(_ destination: GoogleSnapshot.CalendarList) -> some View {
        VStack(alignment: .leading, spacing: JSpace.s) {
            TextField("Event title", text: $draft.title)
                .textFieldStyle(.plain)
                .font(JFont.secondary)
                .padding(.horizontal, JSpace.s).padding(.vertical, 6)
                .background(.notchField, in: .rect(cornerRadius: 8, style: .continuous))
                .focused($titleFocused)
                .onSubmit(add)
                .accessibilityLabel("Event title")
            HStack(spacing: JSpace.s) {
                DatePicker("Starts", selection: startTime, displayedComponents: .hourAndMinute)
                    .labelsHidden().accessibilityLabel("Start time")
                Picker("Length", selection: $draft.minutes) {
                    ForEach(QuickEventDraft.lengths, id: \.self) { minutes in
                        Text(Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
                            .tag(minutes)
                    }
                }
                .labelsHidden().fixedSize().accessibilityLabel("Length")
                if destinations.count > 1 {
                    Picker("Calendar", selection: Binding(get: { destination.id }, set: { preferences.quickCalendarID = $0 })) {
                        ForEach(destinations) { Text($0.title).tag($0.id) }
                    }
                    .labelsHidden().accessibilityLabel("Calendar")
                } else {
                    Label(destination.title, systemImage: "circle.fill")
                        .labelStyle(CalendarSourceLabelStyle(color: destination.displayColor))
                        .font(JFont.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .controlSize(.small)
            HStack(spacing: JSpace.s) {
                Text(failure ?? "Queued to Google Calendar, then synced.")
                    .font(JFont.caption).foregroundStyle(failure == nil ? AnyShapeStyle(NotchTone.notchSecondary) : AnyShapeStyle(JColor.attention))
                    .lineLimit(2)
                Spacer(minLength: 0)
                Button("Cancel", action: close).keyboardShortcut(.cancelAction).disabled(saving)
                    .buttonStyle(NotchPillButtonStyle())
                Button("Add Event", action: add)
                    .buttonStyle(NotchPillButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || draft.fields(zone: nil) == nil || !writes.canQueue(.calendar, destination.id))
            }
            .controlSize(.small)
        }
        .onAppear { titleFocused = true }
    }

    /// The time picker edits the time of day; the date stays the selected day.
    private var startTime: Binding<Date> {
        Binding(get: { draft.start }, set: { picked in
            let parts = calendar.dateComponents([.hour, .minute], from: picked)
            draft.start = calendar.date(bySettingHour: parts.hour ?? 9, minute: parts.minute ?? 0, second: 0, of: day) ?? picked
        })
    }

    private var unavailable: some View {
        VStack(alignment: .leading, spacing: JSpace.s) {
            Label("No calendar can be edited yet.", systemImage: "lock")
                .font(JFont.secondary.weight(.medium))
            Text("Choose View and Edit for one of your calendars in Settings → Lists, or turn on editing in Settings → Accounts. You can also draft it on the Calendar page.")
                .font(JFont.caption).foregroundStyle(.notchSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                    .buttonStyle(NotchPillButtonStyle())
                Button("Open Calendar") { NotchCalendarRoute.open(day, controller: controller) }
                    .buttonStyle(NotchPillButtonStyle(prominent: true)).keyboardShortcut(.defaultAction)
            }
            .controlSize(.small)
        }
    }

    private func add() {
        guard !saving, let destination, writes.canQueue(.calendar, destination.id),
              let fields = draft.fields(zone: destination.timeZone ?? TimeZone.autoupdatingCurrent.identifier) else { return }
        saving = true
        failure = nil
        Task {
            defer { saving = false }
            if await writes.enqueue(source: .calendar, collectionID: destination.id, baseline: nil, desired: .event(fields)) {
                AccessibilityNotification.Announcement("Event queued for \(destination.title)").post()
                close()
            } else {
                failure = writes.message ?? "Couldn’t queue the event."
            }
        }
    }
}

// MARK: Meeting notifications

/// Local notifications shortly before meetings start, with a Join action (identifiers `eave.meeting.`). Plans with
/// ``MeetingAlertPlanner`` whenever the calendar snapshot, the stream's settings or the nudge privacy, quiet-hour and
/// pause settings change, and once more after each notification fires. Nothing polls.
@Observable @MainActor
final class MeetingAlerts {
    /// Pending meeting notifications, soonest first, for Settings.
    private(set) var upcoming: [PlannedMeetingAlert] = []
    private(set) var authorization: NotificationAuthorization?

    @ObservationIgnored private let google: GoogleConnections
    @ObservationIgnored private let model: ProductivityModel
    @ObservationIgnored private let preferences: NotchCalendarPreferences
    @ObservationIgnored private let center: any MeetingNotificationCenter
    @ObservationIgnored private weak var controller: NotchController?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var boundary: Task<Void, Never>?

    static let debounceDelay: Duration = .milliseconds(1500)

    init(context: NotchContext, center: any MeetingNotificationCenter = SystemMeetingNotificationCenter()) {
        google = context.google
        model = context.model
        preferences = context.settings.calendar
        self.center = center
    }

    func attach(to controller: NotchController) { self.controller = controller }

    func start() {
        guard !started else { return }
        started = true
        schedule()
    }

    func stop() {
        started = false
        debounce?.cancel()
        boundary?.cancel()
        debounce = nil
        boundary = nil
    }

    /// Reconcile after a short pause, coalescing bursts of changes.
    func schedule() {
        guard started else { return }
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: Self.debounceDelay)
            guard !Task.isCancelled, let self else { return }
            let prior = self.running
            self.running = Task { [weak self] in
                await prior?.value
                await self?.reconcile()
            }
        }
    }

    private func reconcile() async {
        guard started else { return }
        let ready = withObservationTracking {
            google.ready && model.hasRestoredLocalState
        } onChange: { [weak self] in
            Task { @MainActor in self?.schedule() }
        }
        // Until the caches restore, an empty calendar would remove every pending notification.
        guard ready else { return }
        let now = Date()
        let calendar = Calendar.autoupdatingCurrent
        let (candidates, settings) = withObservationTracking {
            (candidates(around: now, calendar: calendar), plannerSettings)
        } onChange: { [weak self] in
            Task { @MainActor in self?.schedule() }
        }
        let authorization = await center.authorization()
        let plan = authorization.canSchedule
            ? MeetingAlertPlanner.plan(candidates.filter { $0.start > now }, settings: settings, now: now, calendar: calendar)
            : []
        let changes = MeetingAlertPlanner.changes(pending: await center.pending(), plan: plan)
        if !changes.remove.isEmpty { await center.remove(changes.remove) }
        var failed: Set<String> = []
        for alert in changes.add {
            do { try await center.add(alert, now: now) } catch { failed.insert(alert.identifier) }
        }
        let shown = plan.filter { !failed.contains($0.identifier) }
        if upcoming != shown { upcoming = shown }
        if self.authorization != authorization { self.authorization = authorization }
        armBoundary(after: now, plan: shown)
    }

    private var plannerSettings: MeetingAlertPlanner.Settings {
        let nudges = model.state.effectiveNudges
        return .init(scope: preferences.meetingAlerts, leadMinutes: preferences.meetingLead,
                     showsTitles: nudges.showsTitles, quietHours: nudges.customQuietHours, pausedDay: nudges.pausedDay)
    }

    /// Re-plan just after the next notification fires, so the next meeting takes its place, and at least every six
    /// hours as the 24-hour window moves.
    private func armBoundary(after now: Date, plan: [PlannedMeetingAlert]) {
        boundary?.cancel()
        let target = min(plan.first.map { $0.fireDate.addingTimeInterval(5) } ?? .distantFuture, now.addingTimeInterval(6 * 3600))
        let delay = max(5, target.timeIntervalSince(now))
        boundary = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay), tolerance: .seconds(min(60, delay / 20))) } catch { return }
            self?.schedule()
        }
    }

    /// Timed events from yesterday through tomorrow, in every synced calendar.
    private func candidates(around now: Date, calendar: Calendar) -> [MeetingAlertCandidate] {
        let today = GoogleDay(now, in: calendar.timeZone)
        let days = [today.adding(days: -1), today, today.adding(days: 1)].compactMap { $0 }
        return days.flatMap { day in
            GoogleSnapshot.CalendarList.deduplicated(google.calendarProjection(on: day)).flatMap { list in
                list.events.compactMap { event -> MeetingAlertCandidate? in
                    guard case .timed(let start, let end, _) = event.timing else { return nil }
                    return MeetingAlertCandidate(eventID: event.id, title: event.title, start: start, end: end,
                                                 link: MeetingLink.detect(event))
                }
            }
        }
    }

    /// The Join action opens the meeting link; a click on the notification opens that day in Calendar. The link is
    /// looked up in the current calendar snapshot, never carried in the notification.
    func handle(action: String, identifier: String) async {
        var match = candidate(for: identifier)
        // An action can relaunch Eave before the calendar cache restores; wait briefly for it.
        for _ in 0..<20 where match == nil && !(google.ready && google.status(.calendar).snapshot != nil) {
            try? await Task.sleep(for: .milliseconds(500))
            match = candidate(for: identifier)
        }
        if action == MeetingAlertPlanner.joinAction, let link = match?.link {
            NSWorkspace.shared.open(link.url)
        } else {
            NotchCalendarRoute.open(match?.start ?? .now, controller: controller)
        }
        schedule()
    }

    private func candidate(for identifier: String) -> MeetingAlertCandidate? {
        candidates(around: .now, calendar: .autoupdatingCurrent).first {
            MeetingAlertPlanner.identifier(eventID: $0.eventID, start: $0.start) == identifier
        }
    }

    func requestAuthorization() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        schedule()
    }

    /// The meeting categories. Registered with the nudge categories in one call, since registering replaces the set.
    nonisolated static var categories: Set<UNNotificationCategory> {
        let join = UNNotificationAction(identifier: MeetingAlertPlanner.joinAction, title: "Join", options: [])
        return [
            UNNotificationCategory(identifier: MeetingAlertPlanner.joinCategory, actions: [join], intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: "Meeting starting soon", options: []),
            UNNotificationCategory(identifier: MeetingAlertPlanner.eventCategory, actions: [], intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: "Event starting soon", options: []),
        ]
    }
}

/// The Notification Center boundary for meeting notifications, injected so tests and previews never touch it.
protocol MeetingNotificationCenter: Sendable {
    func pending() async -> [PendingMeetingAlert]
    func authorization() async -> NotificationAuthorization
    func add(_ alert: PlannedMeetingAlert, now: Date) async throws
    func remove(_ identifiers: [String]) async
}

struct SystemMeetingNotificationCenter: MeetingNotificationCenter {
    func pending() async -> [PendingMeetingAlert] {
        await UNUserNotificationCenter.current().pendingNotificationRequests()
            .filter { $0.identifier.hasPrefix(MeetingAlertPlanner.prefix) }
            .map { request in
                let fire: Date? = switch request.trigger {
                case let calendar as UNCalendarNotificationTrigger: calendar.nextTriggerDate()
                case let interval as UNTimeIntervalNotificationTrigger: interval.nextTriggerDate()
                default: nil
                }
                return PendingMeetingAlert(identifier: request.identifier, title: request.content.title,
                                           body: request.content.body, category: request.content.categoryIdentifier,
                                           fireDate: fire)
            }
    }

    func authorization() async -> NotificationAuthorization { await SystemNotificationCenter().authorization() }

    func add(_ alert: PlannedMeetingAlert, now: Date) async throws {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.categoryIdentifier = alert.category
        content.threadIdentifier = "eave.meetings"
        content.sound = .default
        let delay = alert.fireDate.timeIntervalSince(now)
        let trigger: UNNotificationTrigger
        if delay > 120 {
            // Calendar triggers follow the wall clock across sleep.
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: alert.fireDate)
            trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        } else {
            trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, delay), repeats: false)
        }
        try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: alert.identifier,
                                                                               content: content, trigger: trigger))
    }

    func remove(_ identifiers: [String]) async {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }
}

// MARK: Preferences and settings

/// Calendar and weather stream preferences, stored under "notch.calendar.<name>".
@Observable @MainActor
final class NotchCalendarPreferences {
    @ObservationIgnored private let defaults = UserDefaults.standard

    /// Meeting start notifications. On by default for events with a meeting link.
    var meetingAlerts = UserDefaults.standard.string(forKey: "notch.calendar.meetingAlerts")
        .flatMap(MeetingAlertScope.init(rawValue:)) ?? .meetings {
        didSet { save(meetingAlerts.rawValue, "meetingAlerts") }
    }
    /// Minutes before the start, one of ``MeetingAlertPlanner/leadChoices``.
    var meetingLead = NotchCalendarPreferences.lead(UserDefaults.standard.object(forKey: "notch.calendar.meetingLead") as? Int) {
        didSet { save(meetingLead, "meetingLead") }
    }
    /// Weather beside today's schedule. Off by default; turning it on asks for When In Use location.
    var weather = UserDefaults.standard.bool(forKey: "notch.calendar.weather") { didSet { save(weather, "weather") } }
    var weatherUnit = UserDefaults.standard.string(forKey: "notch.calendar.weatherUnit")
        .flatMap(WeatherUnit.init(rawValue:)) ?? .automatic {
        didSet { save(weatherUnit.rawValue, "weatherUnit") }
    }
    /// Ambient weather on the closed tab. Off by default.
    var weatherInTab = UserDefaults.standard.bool(forKey: "notch.calendar.weatherInTab") {
        didSet { save(weatherInTab, "weatherInTab") }
    }
    /// The quick event form's last calendar.
    var quickCalendarID = UserDefaults.standard.string(forKey: "notch.calendar.quickCalendarID") {
        didSet { save(quickCalendarID, "quickCalendarID") }
    }

    init() {}

    private static func lead(_ saved: Int?) -> Int {
        saved.flatMap { MeetingAlertPlanner.leadChoices.contains($0) ? $0 : nil } ?? MeetingAlertPlanner.defaultLead
    }

    private func save(_ value: Any?, _ key: String) { defaults.set(value, forKey: "notch.calendar.\(key)") }
}

/// Settings → Notch: Calendar and weather.
struct NotchCalendarSettings: View {
    @Bindable var settings: NotchPreferences
    let controller: NotchController?

    private var preferences: NotchCalendarPreferences { settings.calendar }

    var body: some View {
        @Bindable var preferences = preferences
        Section {
            Picker("Meeting notifications", selection: $preferences.meetingAlerts) {
                Text("Events with a meeting link").tag(MeetingAlertScope.meetings)
                Text("All timed events").tag(MeetingAlertScope.allEvents)
                Text("Off").tag(MeetingAlertScope.off)
            }
            if preferences.meetingAlerts != .off {
                Picker("Notify", selection: $preferences.meetingLead) {
                    ForEach(MeetingAlertPlanner.leadChoices, id: \.self) { minutes in
                        Text(minutes == 1 ? "1 minute before" : "\(minutes) minutes before").tag(minutes)
                    }
                }
                meetingStatus
            }
            Toggle("Show weather beside today’s schedule", isOn: Binding(
                get: { preferences.weather },
                set: { enabled in
                    if let weather = controller?.weather { weather.setEnabled(enabled) } else { preferences.weather = enabled }
                }))
                // Reads the location permission, so Allow Location… shows whenever it's needed.
                .onAppear { if preferences.weather { controller?.weather.checkLocationAccess() } }
            if preferences.weather {
                Picker("Temperature", selection: $preferences.weatherUnit) {
                    Text("Automatic (\(WeatherUnit.automatic.resolved(locale: .current) == .fahrenheit ? "°F" : "°C"))")
                        .tag(WeatherUnit.automatic)
                    Text("Celsius (°C)").tag(WeatherUnit.celsius)
                    Text("Fahrenheit (°F)").tag(WeatherUnit.fahrenheit)
                }
                Toggle("Show weather in the closed notch", isOn: $preferences.weatherInTab)
                weatherStatus
            }
        } header: {
            Text("Calendar and weather")
        } footer: {
            SettingsFooter("Meeting notifications arrive shortly before an event starts, with Join for Zoom, Google Meet and Teams links. They follow the custom quiet hours, pause and Show titles settings for nudges. Weather uses your approximate location, rounded to about 1 km, and asks the free Open-Meteo service for a forecast at most once an hour while the notch is on. Nothing else is sent.")
        }
    }

    @ViewBuilder private var meetingStatus: some View {
        if let meetings = controller?.weather.meetings {
            switch meetings.authorization {
            case .denied?:
                Label("Notifications for Eave are off in System Settings → Notifications.", systemImage: "bell.slash")
                    .font(JFont.caption).foregroundStyle(.secondary)
            case .notDetermined?:
                HStack {
                    Label("Eave can’t send notifications yet.", systemImage: "bell")
                        .font(JFont.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Allow Notifications") { Task { await meetings.requestAuthorization() } }
                }
            default:
                if let next = meetings.upcoming.first {
                    LabeledContent("Next notification",
                                   value: next.fireDate.formatted(date: .omitted, time: .shortened))
                }
            }
        }
    }

    @ViewBuilder private var weatherStatus: some View {
        if let weather = controller?.weather {
            switch weather.locationAccess {
            case .notDetermined?, .denied?:
                HStack {
                    Label(weather.locationAccess == .denied ? "Location access is off for Eave."
                                                            : "Weather needs your approximate location.",
                          systemImage: weather.locationAccess == .denied ? "location.slash" : "location")
                        .font(JFont.caption).foregroundStyle(.secondary)
                    Spacer()
                    WeatherLocationButton(weather: weather)
                }
            default:
                weatherProblem
            }
        }
    }

    @ViewBuilder private var weatherProblem: some View {
        switch controller?.weather.status {
        case .failed?:
            Label(controller?.weather.report == nil ? "Weather is unavailable right now." : "Couldn’t refresh. Showing the last forecast.",
                  systemImage: "exclamationmark.circle")
                .font(JFont.caption).foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }
}
