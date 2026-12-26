import AppKit
import EaveDomain
import EaveSync
import SwiftUI

/// Open Canvas items placed by the ADR 0009 policy, with their connection.
enum CanvasDueItems {
    typealias Entry = (item: CanvasItem, connection: UUID, group: DueWork.Group)

    /// Open items after the baseline, in Due Soon order. Includes Past and later items; callers filter.
    @MainActor
    static func placed(canvas: CanvasConnection, preferences: CanvasPreferences, now: Date,
                       calendar: Calendar = .autoupdatingCurrent) -> [Entry] {
        guard let connection = canvas.connectionID, let snapshot = canvas.snapshot else { return [] }
        return preferences.placed(snapshot.items, connection: connection, now: now, calendar: calendar)
            .map { ($0.item, connection, $0.group) }
            .sorted { DueWork.precedes(($0.item.deadline, $0.item.displayTitle), ($1.item.deadline, $1.item.displayTitle),
                                       in: calendar.timeZone) }
    }

    /// Overdue (within 48 hours) and upcoming items in the next week, earliest first. Excludes Past.
    @MainActor
    static func upcoming(canvas: CanvasConnection, preferences: CanvasPreferences, now: Date,
                         calendar: Calendar = .autoupdatingCurrent) -> [Entry] {
        placed(canvas: canvas, preferences: preferences, now: now, calendar: calendar)
            .filter { $0.group != .past && $0.group != .later }
    }

    /// Open the assignment page on the connected host, or the feed's calendar link (ADR 0010).
    static func openLink(_ item: CanvasItem) {
        guard let url = item.openURL, url.scheme?.lowercased() == "https" else { return }
        NSWorkspace.shared.open(url)
    }
}

/// A Canvas row for Due Soon: Done toggle, title, course chip, due time and hover actions. Every action is also in
/// the context menu and accessibility actions.
struct CanvasDueRow: View {
    let item: CanvasItem
    let connection: UUID
    let now: Date
    let model: ProductivityModel
    var past = false
    /// Hands the item to study planning (Today's Due Soon).
    var planStudy: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let preferences = model.state.effectiveCanvas
        let due = DueWork.duePhrase(item.deadline, now: now, calendar: .autoupdatingCurrent)
        let overdue = DueWork.canvasGroup(for: item.deadline, baseline: preferences.baseline(for: connection),
                                          now: now, calendar: .autoupdatingCurrent) == .overdue
        HStack(alignment: .center, spacing: JSpace.s) {
            JDoneToggle(done: false, label: "Mark \(item.displayTitle) done", action: markDone)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayTitle).font(JFont.body).lineLimit(2)
                    .foregroundStyle(past ? .secondary : .primary)
                HStack(spacing: JSpace.s) {
                    JChip.course(item.courseCode, courseID: item.courseID, preferences: preferences)
                    Text(due).font(JFont.caption).foregroundStyle(overdue ? JColor.overdue : .secondary)
                    if item.kind == .event { Text("Event").font(JFont.caption).foregroundStyle(.secondary) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            JRowActions {
                Button("Start Focus", systemImage: "play.fill", action: startFocus)
                    .disabled(!model.canStartFocus).help("Start focus on this item")
                if let planStudy {
                    Button("Plan Study Time", systemImage: "calendar.badge.plus", action: planStudy)
                        .help("Plan study time")
                }
                if item.openURL != nil {
                    Button("Open in Canvas", systemImage: "arrow.up.right") { CanvasDueItems.openLink(item) }
                        .help("Open in Canvas")
                }
            }
        }
        .jRow()
        .accessibilityElement(children: .contain)
        .accessibilityActions { actions }
        .contextMenu { actions }
    }

    @ViewBuilder private var actions: some View {
        if item.openURL != nil { Button("Open in Canvas") { CanvasDueItems.openLink(item) } }
        Button("Mark Done", action: markDone)
        Button("Start Focus", action: startFocus).disabled(!model.canStartFocus)
        if let planStudy { Button("Plan Study Time", action: planStudy) }
    }

    private func markDone() {
        withAnimation(JMotion.standard(reduceMotion)) {
            model.setCanvasDone(true, uid: item.doneKey, connection: connection)
        }
    }

    private func startFocus() { model.startFocus(canvas: item, connection: connection) }
}

/// Canvas items marked Done in Eave that would otherwise appear in Due Soon, with Undo.
struct CanvasDoneGroup: View {
    let canvas: CanvasConnection
    let model: ProductivityModel
    let now: Date
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let preferences = model.state.effectiveCanvas
        if let connection = canvas.connectionID {
            let baseline = preferences.baseline(for: connection)
            let items = (canvas.snapshot?.items ?? []).filter { item in
                guard preferences.isDone(item, connection: connection) else { return false }
                return DueWork.canvasGroup(for: item.deadline, baseline: baseline, now: now, calendar: .autoupdatingCurrent)?
                    .isDueSoon == true
            }
            if !items.isEmpty {
                JDisclosure(title: "Marked Done", count: items.count) {
                    ForEach(items) { item in
                        HStack(spacing: JSpace.s) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(JColor.complete).imageScale(.large)
                                .accessibilityHidden(true)
                            Text(item.displayTitle).lineLimit(1).strikethrough().foregroundStyle(.secondary)
                            Spacer()
                            Button("Undo") {
                                withAnimation(JMotion.standard(reduceMotion)) {
                                    model.setCanvasDone(false, uid: item.doneKey, connection: connection)
                                }
                            }
                            .buttonStyle(.link)
                            .accessibilityLabel("Mark \(item.displayTitle) not done")
                        }
                        .jRow()
                    }
                }
            }
        }
    }
}

/// A collapsed group with an animated chevron, used for "N more", Past and Marked Done.
struct JDisclosure<Content: View>: View {
    let title: String
    var count: Int? = nil
    @ViewBuilder var content: Content
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(JMotion.standard(reduceMotion)) { expanded.toggle() }
            } label: {
                HStack(spacing: JSpace.xs) {
                    Image(systemName: "chevron.right").font(JFont.caption.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    JGroupLabel(title: title, count: count).padding(.top, 0)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(.top, JSpace.s)
            .padding(.vertical, JSpace.xs)
            .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded {
                VStack(alignment: .leading, spacing: 0) { content }
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .clipped()
    }
}

struct CanvasStatusLine: View {
    let canvas: CanvasConnection
    let now: Date

    var body: some View {
        if canvas.connected, let text {
            Label(text, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var text: String? {
        if let failure = canvas.failure { return failure.message }
        if canvas.isStale(at: now), let fetched = canvas.snapshot?.fetchedAt {
            return "Canvas deadlines last updated \(fetched.formatted(.relative(presentation: .named)))."
        }
        return nil
    }

    private var symbol: String {
        switch canvas.failure {
        case .offline: "wifi.slash"
        case .invalidFeed: "key.slash"
        case .malformed, .tooLarge: "exclamationmark.triangle"
        default: "clock.arrow.circlepath"
        }
    }
}

extension CanvasFeedClient.Failure {
    /// What went wrong and what to do about it, for Settings → Accounts → Canvas.
    var recovery: String {
        switch self {
        case .offline:
            "You’re offline. Saved deadlines stay visible, and Eave refreshes when you’re back online."
        case .invalidFeed:
            "Canvas no longer accepts this feed address, usually because it was reset. In Canvas, open Calendar → Calendar Feed, copy the address and paste it below."
        case .malformed:
            "Canvas sent a calendar Eave couldn’t read. Saved deadlines stay visible. Refresh later, and if this keeps happening paste a fresh feed address below."
        case .tooLarge:
            "The Canvas feed is larger than Eave accepts. Saved deadlines stay visible. Refresh later, or paste a fresh feed address below."
        case .server(let status):
            "Canvas is unavailable right now (HTTP \(status)). Saved deadlines stay visible, and Eave retries automatically."
        case .network:
            "Eave couldn’t reach Canvas. Check your connection, then refresh. Eave also retries automatically."
        }
    }

    /// Whether pasting a new feed address is the way out.
    var offersReplacement: Bool {
        switch self {
        case .invalidFeed, .malformed, .tooLarge: true
        default: false
        }
    }
}

/// Settings → Accounts → Canvas: status, the feed, the course list with colors, counts and custom names.
struct CanvasSettingsSection: View {
    let canvas: CanvasConnection
    let model: ProductivityModel
    @State private var address = ""
    @State private var confirmingDisconnect = false
    @State private var replacing = false

    var body: some View {
        Section {
            AccountStatusRow(name: "Canvas", subtitle: canvas.host, symbol: "graduationcap.fill", color: JColor.canvas,
                             status: status, primary: primary) {
                if canvas.connected {
                    AccountMoreMenu(name: "Canvas") {
                        Button("Replace Feed Address…") { replacing = true }
                        Button("Disconnect…", role: .destructive) { confirmingDisconnect = true }
                    }
                }
            }
            if !canvas.connected || replacing || canvas.failure?.offersReplacement == true {
                feedField
            }
            if canvas.connected {
                Toggle("Show Canvas calendar events", isOn: Binding(
                    get: { model.state.effectiveCanvas.showsCalendarEvents },
                    set: { model.setCanvasShowsEvents($0) }
                ))
            }
        } header: {
            Text("Canvas")
        } footer: {
            SettingsFooter("Eave reads deadlines from your Canvas calendar feed and never changes Canvas. The feed address is a private link and is kept in Keychain.")
        }
        .confirmationDialog("Disconnect Canvas?", isPresented: $confirmingDisconnect) {
            Button("Disconnect", role: .destructive) { Task { await canvas.disconnect() } }
        } message: {
            Text("Eave removes the feed address from Keychain, deletes saved Canvas deadlines and clears Done marks. Focus history is kept.")
        }
        if canvas.connected, let snapshot = canvas.snapshot, let connection = canvas.connectionID, !snapshot.courses.isEmpty {
            CanvasCourseList(snapshot: snapshot, connection: connection, model: model)
        }
    }

    /// The row's detail is the failure's recovery text, which restates the problem and says what to do, so the
    /// failure is described once.
    private var status: AccountStatus {
        .synced(connected: canvas.connected, busy: canvas.refreshing, error: canvas.failure?.recovery,
                errorNeedsReconnect: isInvalidFeed,
                lastSynced: canvas.snapshot?.fetchedAt)
    }

    private var isInvalidFeed: Bool {
        if case .invalidFeed? = canvas.failure { return true }
        return false
    }

    /// Connecting and replacing use the feed field's button, so the row offers Refresh only.
    private var primary: AccountPrimaryAction? {
        guard canvas.connected, !isInvalidFeed else { return nil }
        return AccountPrimaryAction(canvas.refreshing ? "Refreshing…" : "Refresh", disabled: canvas.refreshing) { canvas.refresh() }
    }

    private var feedField: some View {
        let empty = address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: JSpace.s) {
            SecureField(canvas.connected ? "New Calendar Feed URL" : "Calendar Feed URL", text: $address,
                        prompt: Text("Paste from Canvas → Calendar → Calendar Feed"))
                .textContentType(.URL)
                .onSubmit(connect)
            HStack {
                if canvas.connected && replacing {
                    Button("Cancel") { replacing = false; address = "" }
                }
                Spacer()
                Button(canvas.connecting ? "Connecting…" : canvas.connected ? "Replace Feed" : "Connect", action: connect)
                    .buttonStyle(.borderedProminent)
                    .disabled(canvas.connecting || empty)
            }
            if let message = canvas.connectMessage {
                Label(message, systemImage: "exclamationmark.triangle").font(JFont.caption).foregroundStyle(.secondary)
            }
            if canvas.connected {
                Text("Replacing the feed starts a new Canvas connection, so Done marks reset. Focus history is kept.")
                    .font(JFont.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func connect() {
        let text = address
        Task {
            if await canvas.connect(text) {
                address = ""
                replacing = false
            }
        }
    }
}

/// Each Canvas course with its color chip, open assignment counts and an editable display name.
private struct CanvasCourseList: View {
    let snapshot: CanvasSnapshot
    let connection: UUID
    let model: ProductivityModel

    /// The minute timeline sits inside each row, not around the Section, so the Form keeps one row per course.
    /// Course order depends only on labels, so it doesn't need the timeline.
    var body: some View {
        Section {
            ForEach(summaries(at: .now)) { initial in
                TimelineView(.everyMinute) { context in
                    let summary = summaries(at: context.date).first { $0.id == initial.id } ?? initial
                    CourseRow(summary: summary, model: model, now: context.date)
                }
            }
        } header: {
            Text("Canvas courses")
        } footer: {
            SettingsFooter("Upcoming counts open assignments that aren’t marked Done. A custom name replaces the course code everywhere in Eave. Leave it empty to use the code.")
        }
    }

    private func summaries(at now: Date) -> [CanvasCourseSummary] {
        model.state.effectiveCanvas.courseSummaries(snapshot, connection: connection, now: now,
                                                    calendar: .autoupdatingCurrent)
    }
}

private struct CourseRow: View {
    let summary: CanvasCourseSummary
    let model: ProductivityModel
    let now: Date
    @State private var name = ""
    @FocusState private var editing: Bool

    var body: some View {
        let course = summary.course
        LabeledContent {
            HStack(spacing: JSpace.s) {
                // The prompt shows the course code; the row's label already names the course.
                TextField("Display name", text: $name, prompt: Text(CourseDisplay.label(for: course.code)))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                    .help("A name to show instead of the course code. Leave it empty to use the code.")
                    .focused($editing)
                    .onSubmit(save)
                    .onChange(of: editing) { _, focused in if !focused { save() } }
                    .accessibilityLabel("Display name for \(course.code)")
                    .accessibilityHint("Leave empty to use the course code")
                if summary.customName != nil {
                    Button("Use Course Code", systemImage: "arrow.uturn.backward") {
                        name = ""
                        save()
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Use the course code \(CourseDisplay.label(for: course.code))")
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                JChip(text: summary.label, color: JColor.course(course.key), accessibilityPrefix: "Course")
                Text(counts).font(JFont.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .accessibilityElement(children: .combine)
        }
        .onAppear { name = summary.customName ?? "" }
        .onDisappear(perform: save)
    }

    private var counts: String {
        var parts = [summary.upcoming == 0 ? "No upcoming assignments"
                     : summary.upcoming == 1 ? "1 upcoming" : "\(summary.upcoming) upcoming"]
        if summary.overdue > 0 { parts.append("\(summary.overdue) overdue") }
        if let next = summary.next { parts.append("next \(DueWork.relative(next, now: now, calendar: .autoupdatingCurrent).lowercasedFirst)") }
        return parts.joined(separator: " · ")
    }

    private func save() {
        guard name.trimmingCharacters(in: .whitespacesAndNewlines) != (summary.customName ?? "") else { return }
        model.setCourseName(name, for: summary.course.code, courseID: summary.course.id)
    }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
