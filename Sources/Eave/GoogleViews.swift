import AppKit
import EaveDomain
import SwiftUI
import UniformTypeIdentifiers

/// Settings → Accounts: one status row per Google source, the additional Calendar accounts and advanced setup.
struct GoogleSettingsSection: View {
    let google: GoogleConnections
    let writes: GoogleWrites
    @State private var importing = false
    @State private var advanced = false
    @State private var disconnecting: GoogleSource?
    @State private var showAddAccount = false

    var body: some View {
        Section {
            if google.canConnectWithOneClick {
                // Once Google is connected with editing on, the source rows say everything; the sign-in row
                // only returns while signing in or when there's something to do.
                if !google.allConnected || !editing || google.signIn.isInProgress || writes.adopting || signInFailed {
                    oneClickRow
                }
            } else if !google.hasClient {
                LabeledContent {
                    configurationButton.buttonStyle(.borderedProminent)
                } label: {
                    Label("Connect Google with your own setup", systemImage: "key")
                    Text("This copy of Eave doesn’t include Google sign-in, so it uses a free OAuth client from your own Google Cloud project. It takes about five minutes, and your data still goes straight from Google to this Mac.")
                    Link("Open the setup guide", destination: GoogleConnections.setupGuide)
                }
            }
            if let message = google.importMessage {
                Text(message).font(JFont.secondary).foregroundStyle(.secondary)
            }
            ForEach(GoogleSource.allCases, id: \.self) { source in
                sourceRow(source)
            }
            // A release build signs in only with Eave's own client (ADR 0031). Builds without one, such as most
            // source builds, keep the import flow and its advanced options.
            if google.hasClient && !google.hasBundledClient {
                DisclosureGroup("Advanced", isExpanded: $advanced) {
                    configurationButton
                    ForEach(GoogleSource.allCases.filter { google.status($0).connected && !google.status($0).requiresConsent }, id: \.self) { source in
                        LabeledContent {
                            Button("Reconnect \(source.title)…") { google.connect(source) }
                                .disabled(google.status(source).busy || google.isAuthorizing || google.importing || writes.authorizing)
                        } label: {
                            if let client = google.clientDescription(google.status(source).clientID) {
                                Text("\(source.title) · \(client)")
                            }
                        }
                    }
                    Text("Import the new Desktop client before reconnecting. Each existing connection keeps its current client until the new grant is verified.")
                        .font(JFont.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Google")
        } footer: {
            SettingsFooter("Google Tasks and Google Calendar keep your records. Eave talks to Google directly from this Mac and keeps your sign-in in Keychain. Choose what Eave does with each list in Settings → Lists.")
        }
        .alert("Disconnect Google?", isPresented: Binding(
            get: { disconnecting != nil }, set: { if !$0 { disconnecting = nil } }
        ), presenting: disconnecting) { source in
            Button("Disconnect", role: .destructive) {
                google.disconnect(source)
                // With neither source left, the shared edit grant goes too (ADR 0031).
                let other = source == .tasks ? GoogleSource.calendar : .tasks
                if writes.editsByDefault && !google.status(other).connected { writes.disconnect() }
            }
            Button("Cancel", role: .cancel) {}
        } message: { source in
            Text("Eave will remove its local \(source.title) connection and cached items.")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { google.importClient($0) }
        Section {
            ForEach(google.calendarAccounts) { account in
                AdditionalCalendarSettings(account: account)
            }
            Button("Add Google Calendar Account…", systemImage: "plus") { showAddAccount = true }
        } header: {
            Text("Additional Calendar accounts")
        } footer: {
            SettingsFooter(google.hasBundledClient
                           ? "View calendars from other Google accounts, such as school or work, alongside your own. Eave doesn’t edit them."
                           : "Read-only calendars from other Google accounts, such as school or work, shown alongside your own. Each account uses its own Google setup file.")
        }
        .sheet(isPresented: $showAddAccount) {
            VStack(alignment: .leading, spacing: JSpace.l) {
                Text("Add Google Calendar Account").font(JFont.title)
                Text("Connect another account to see its calendars alongside your personal schedule. Eave asks only to view that account’s calendars.")
                if !google.hasBundledClient {
                    Link("Google setup and account requirements", destination: URL(string: "https://support.google.com/cloud/answer/15544987")!)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { showAddAccount = false }.keyboardShortcut(.cancelAction)
                    Button("Continue") { google.addCalendarAccount(); showAddAccount = false }.keyboardShortcut(.defaultAction)
                }
            }.padding(JSpace.xl).frame(width: 420)
        }
    }

    @ViewBuilder private func sourceRow(_ source: GoogleSource) -> some View {
        let status = google.status(source)
        let account = AccountStatus.synced(connected: status.connected, busy: status.busy,
                                           authorizing: google.isAuthorizing(source), requiresConsent: status.requiresConsent,
                                           error: status.message, lastSynced: status.snapshot?.syncedAt)
        let blocked = !google.hasClient || status.busy || google.isAuthorizing || google.importing || writes.authorizing
        AccountStatusRow(name: source.title, subtitle: status.email,
                         symbol: source == .tasks ? "checklist" : "calendar",
                         color: JColor.googleTasks, status: account,
                         primary: primary(for: account.action, source: source, blocked: blocked, busy: status.busy)) {
            if status.connected {
                AccountMoreMenu(name: source.title) {
                    if account.action != .reconnect {
                        Button("Reconnect…") { google.connect(source) }.disabled(blocked)
                    }
                    Button("Disconnect…", role: .destructive) { disconnecting = source }.disabled(status.busy)
                }
            }
        }
        if let message = status.connectionMessage {
            Label(message, systemImage: "info.circle").font(JFont.caption).foregroundStyle(.secondary)
        }
        if source == .calendar && status.connected {
            Toggle("Show these calendars in Eave", isOn: Binding(get: { !google.hidden }, set: { google.hidden = !$0 }))
        }
    }

    private func primary(for action: AccountStatus.Action?, source: GoogleSource, blocked: Bool, busy: Bool) -> AccountPrimaryAction? {
        switch action {
        case .cancel?: AccountPrimaryAction("Cancel", run: google.cancelAuthorization)
        case .connect?: AccountPrimaryAction("Connect…", prominent: google.hasClient && !google.canConnectWithOneClick,
                                             disabled: blocked) { google.connect(source) }
        case .reconnect?: AccountPrimaryAction("Reconnect…", prominent: true, disabled: blocked) { google.connect(source) }
        case .refresh?: AccountPrimaryAction("Refresh", disabled: busy) { google.refresh(source) }
        default: nil
        }
    }

    private var configurationButton: some View {
        Button(google.hasImportedClient ? "Replace Your OAuth Client…"
               : (google.hasBundledClient ? "Use Your Own OAuth Client…" : "Choose OAuth Client File…")) { importing = true }
            .disabled(!google.ready || google.importing || google.isAuthorizing || writes.authorizing)
    }

    /// The single prominent sign-in for Tasks and Calendar together (ADR 0028).
    @ViewBuilder private var oneClickRow: some View {
        LabeledContent {
            if google.signIn.isInProgress || writes.adopting {
                HStack {
                    if google.signIn == .waitingForBrowser {
                        Button("Try Again", action: google.restartConnectAll)
                            .help("Opens a fresh Google sign-in in your browser")
                    }
                    Button("Cancel", action: google.cancelAuthorization).disabled(!google.signIn.isInProgress)
                }
            } else if !google.allConnected || !editing {
                Button {
                    google.connectAll()
                } label: {
                    Label(google.allConnected ? "Turn On Editing" : "Continue with Google",
                          systemImage: "person.crop.circle.badge.checkmark")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!google.canStartConnectAll || writes.authorizing)
                .help("Sign in once in your browser so Eave can show and edit your Google Tasks and Calendar")
            }
        } label: {
            Label(google.allConnected ? "Google is connected" : "Connect Tasks and Calendar",
                  systemImage: google.allConnected ? "checkmark.circle" : "person.crop.circle")
            if google.allConnected, let email = writes.email, editing {
                Text(email)
            }
            Text(oneClickDetail)
        }
        .accessibilityElement(children: .contain)
    }

    private var signInFailed: Bool {
        if case .failed = google.signIn { return true }
        return false
    }

    /// Whether the one-click sign-in's edit access is in place.
    private var editing: Bool { writes.editsByDefault && writes.subject != nil && !writes.requiresConsent }

    private var oneClickDetail: String {
        switch google.signIn {
        case .waitingForBrowser: return "Finish signing in in your browser. If Google shows an error, choose Try Again."
        case .finishing: return "Syncing Tasks and Calendar…"
        case .failed(let failure): return failure.message
        case .connected(_, let missing) where !missing.isEmpty:
            let names = missing.map(\.title).joined(separator: " and ")
            return "\(names) wasn’t allowed. Choose Continue with Google again to add it."
        case .connected(_, let missing) where missing.isEmpty && !editing && !writes.adopting:
            return writes.message ?? "Editing wasn’t allowed, so Eave can only show your tasks and events. Choose Turn On Editing to allow it."
        case .connected, .idle:
            if writes.adopting { return "Turning on editing…" }
            if google.allConnected && editing {
                return "Eave shows your tasks and events and can check off, add and change them. Make a list view only in Settings → Lists."
            }
            if google.allConnected {
                return "Eave can show your tasks and events but not change them. Sign in again to check off tasks and edit events from Eave."
            }
            return "One sign-in in your browser connects both. Eave can then show and edit your tasks and events. Your sign-in stays in this Mac’s Keychain."
        }
    }
}

private struct AdditionalCalendarSettings: View {
    let account: GoogleConnections
    @State private var importing = false
    @State private var disconnecting = false

    var body: some View {
        let status = account.status(.calendar)
        let summary = AccountStatus.synced(configured: account.hasClient, connected: status.connected, busy: status.busy,
                                           authorizing: account.authorizing != nil, requiresConsent: status.requiresConsent,
                                           error: status.message, lastSynced: status.snapshot?.syncedAt)
        let blocked = !account.ready || account.importing || (status.busy && account.authorizing == nil)
        VStack(alignment: .leading, spacing: JSpace.s) {
            AccountStatusRow(name: account.accountName, symbol: "calendar", color: JColor.googleTasks, status: summary,
                             primary: primary(for: summary.action, status: status, blocked: blocked)) {
                if account.hasClient || status.connected {
                    AccountMoreMenu(name: account.accountName) {
                        if account.hasClient && status.connected && summary.action != .reconnect {
                            Button("Reconnect…") { account.connect(.calendar) }.disabled(blocked || account.authorizing != nil)
                        }
                        if account.hasClient && !account.hasBundledClient {
                            Button("Replace Setup…") { importing = true }.disabled(blocked || account.authorizing != nil)
                        }
                        if status.connected {
                            Button("Disconnect…", role: .destructive) { disconnecting = true }
                                .disabled(blocked || account.authorizing != nil)
                        }
                    }
                }
            }
            if let message = account.importMessage {
                Text(message).font(JFont.caption).foregroundStyle(.secondary)
            }
            if let message = status.connectionMessage {
                Label(message, systemImage: "info.circle").font(JFont.caption).foregroundStyle(.secondary)
            }
            if status.connected {
                Toggle("Show this account", isOn: Binding(get: { !account.hidden }, set: { account.hidden = !$0 }))
                DisclosureGroup("Calendars") {
                    ForEach(status.snapshot?.calendars ?? []) { collection in
                        Toggle(collection.title, isOn: Binding(
                            get: { account.reads(.calendar, collection.id) },
                            set: { account.setReads($0, source: .calendar, id: collection.id) }
                        ))
                    }
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { account.importClient($0) }
        .confirmationDialog("Disconnect this Calendar account?", isPresented: $disconnecting) {
            Button("Disconnect", role: .destructive) { account.disconnect(.calendar) }
        } message: {
            Text("Eave removes this account’s local grant and cached events.")
        }
    }

    private func primary(for action: AccountStatus.Action?, status: GoogleConnections.Status,
                         blocked: Bool) -> AccountPrimaryAction? {
        switch action {
        case .cancel?: AccountPrimaryAction("Cancel", run: account.cancelAuthorization)
        case .setUp?: AccountPrimaryAction("Choose Google Setup File…", prominent: true, disabled: blocked) { importing = true }
        case .connect?: AccountPrimaryAction("Connect with Google…", prominent: true, disabled: blocked) { account.connect(.calendar) }
        case .reconnect?: AccountPrimaryAction("Reconnect…", prominent: true, disabled: blocked) { account.connect(.calendar) }
        case .refresh?: AccountPrimaryAction("Refresh", disabled: blocked || status.requiresConsent) { account.refresh(.calendar) }
        default: nil
        }
    }
}

struct GoogleStatusLine: View {
    let status: GoogleConnections.Status

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if status.busy {
                Text(status.connected ? "Syncing…" : "Waiting for Google sign-in…")
            } else if let message = status.message {
                Text(message)
            } else if !status.connected {
                Text("Disconnected")
            }
            if let message = status.connectionMessage {
                Text(message)
            }
            if let snapshot = status.snapshot {
                Text("Last synced \(snapshot.syncedAt.formatted(date: .abbreviated, time: .shortened))")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

struct GoogleWorkspace: View {
    let google: GoogleConnections
    let writes: GoogleWrites
    let source: GoogleSource
    let reminders: AppleReminders
    var taskScope: TaskScope = .inbox
    var taskRoute: FocusTaskLink? = nil
    var focusTask: ((TaskOccurrence) -> Void)? = nil
    var planTask: ((String) -> Void)? = nil
    @State private var editor: GoogleEditRequest?

    var body: some View {
        tasksBody.sheet(item: $editor) { GoogleItemEditor(request: $0, writes: writes) }
    }

    /// The Tasks page: sync status, Sync Activity and the task list, without a container (design system, 2.3.x).
    @ViewBuilder private var tasksBody: some View {
        let status = google.status(source)
        VStack(alignment: .leading, spacing: JSpace.l) {
            if status.connected || status.busy || status.message != nil {
                TasksSyncHeader(google: google, status: status)
            }
            GoogleSyncActivity(writes: writes, source: source)
            if status.connected, let snapshot = status.snapshot {
                let lists = snapshot.taskLists.filter { google.reads(.tasks, $0.id) }
                TaskWorkspace(lists: lists, writes: writes, scope: taskScope, route: taskRoute, focusTask: focusTask, planTask: planTask) { editor = $0 }
            } else if !google.ready || status.busy {
                TasksEmptyState(title: "Loading Google Tasks", symbol: "arrow.triangle.2.circlepath",
                                detail: "Your saved tasks appear as soon as they load.")
            } else if !status.connected {
                TasksEmptyState(title: "Connect Google Tasks", symbol: "link",
                                detail: "Connect your Google account in Settings → Accounts to see and complete your tasks here.") {
                    SettingsLink { Text("Open Settings") }.buttonStyle(.borderedProminent)
                }
            } else {
                TasksEmptyState(title: "No saved tasks yet", symbol: "tray",
                                detail: "Tasks appear after the first successful sync.") {
                    Button("Refresh") { google.refresh(.tasks) }.disabled(status.busy)
                }
            }
        }
    }
}

struct CalendarOccurrence: Identifiable {
    let collection: GoogleSnapshot.CalendarList
    let event: GoogleSnapshot.Event
    var id: [String] { collection.displayKey + [event.id] }

    static func on(_ date: Date, in collections: [GoogleSnapshot.CalendarList], calendar: Calendar) -> [Self] {
        guard let day = calendar.dateInterval(of: .day, for: date) else { return [] }
        let civilDay = GoogleDay(day.start, in: calendar.timeZone)
        return GoogleSnapshot.CalendarList.deduplicated(collections).flatMap { collection in
            collection.events.filter { $0.timing.overlaps(day, civilDay: civilDay) }
                .map { Self(collection: collection, event: $0) }
        }.sorted {
            switch ($0.event.timing, $1.event.timing) {
            case (.allDay, .timed): return true
            case (.timed, .allDay): return false
            case (.timed(let lhs, _, _), .timed(let rhs, _, _)) where lhs != rhs: return lhs < rhs
            default: return $0.event.title.localizedStandardCompare($1.event.title) == .orderedAscending
            }
        }
    }

    static func count(on date: Date, civilDay: GoogleDay, in collections: [GoogleSnapshot.CalendarList], calendar: Calendar) -> Int {
        guard let day = calendar.dateInterval(of: .day, for: date) else { return 0 }
        return GoogleSnapshot.CalendarList.deduplicated(collections).reduce(0) { count, collection in
            collection.events.reduce(count) { $0 + ($1.timing.overlaps(day, civilDay: civilDay) ? 1 : 0) }
        }
    }

    static func studyGap(on now: Date, in collections: [GoogleSnapshot.CalendarList], calendar: Calendar) -> DateInterval? {
        guard let morning = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: now),
              let evening = calendar.date(bySettingHour: 22, minute: 0, second: 0, of: now) else { return nil }
        let rounded = Date(timeIntervalSinceReferenceDate: ceil(now.timeIntervalSinceReferenceDate / 900) * 900)
        let start = max(morning, rounded)
        guard start < evening else { return nil }
        guard let boundary = calendar.dateInterval(of: .day, for: now) else { return nil }
        let day = GoogleDay(now, in: calendar.timeZone)
        let occupied = collections.flatMap(\.events).compactMap { event -> DateInterval? in
            guard event.blocksAvailability != false, event.timing.overlaps(boundary, civilDay: day) else { return nil }
            switch event.timing {
            case .timed(let from, let to, _): return from < to ? .init(start: from, end: to) : nil
            case .allDay: return boundary
            }
        }
        return CalendarLanes.firstGap(in: .init(start: start, end: evening), occupied: occupied, duration: 1800)
    }

    func timeLabel(on date: Date) -> String {
        switch event.timing {
        case .allDay: return "All day"
        case .timed(let start, let end, _):
            let calendar = Calendar.autoupdatingCurrent
            guard calendar.isDate(start, inSameDayAs: date) else { return "Continues" }
            let first = start.formatted(date: .omitted, time: .shortened)
            guard start != end, calendar.isDate(end, inSameDayAs: date) else { return first }
            return "\(first)–\(end.formatted(date: .omitted, time: .shortened))"
        }
    }
}

struct CalendarEventRow: View {
    let occurrence: CalendarOccurrence
    let day: Date
    let writes: GoogleWrites
    var emphasized: String? = nil
    /// Today's timeline style: a calendar color dot and time, with the account in the expanded inspector (2.2.1).
    var compact = false
    let edit: (GoogleEditRequest) -> Void

    var body: some View {
        let event = occurrence.event
        let collection = occurrence.collection
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                Text(event.timing.displayText).foregroundStyle(.secondary)
                if compact {
                    Label(collection.displayTitleWithAccount, systemImage: "calendar").foregroundStyle(.secondary)
                }
                if let location = event.location, !location.isEmpty {
                    Label(location, systemImage: "location").foregroundStyle(.secondary)
                }
                if let url = occurrence.sourceURL { Link("Open in Google Calendar", destination: url) }
                if event.recurringID != nil {
                    Label("Recurring event", systemImage: "repeat").foregroundStyle(.secondary)
                }
                if collection.displayAccount == nil, writes.canEditCalendar(collection), event.editable == true,
                   writes.canQueue(.calendar, collection.id, baseline: event.version) {
                    Button("Edit Event…") {
                        let zone: String?
                        if case .timed(_, _, let eventZone) = event.timing { zone = eventZone }
                        else { zone = collection.timeZone }
                        edit(.init(source: .calendar, collection: collection.id, baseline: event.version, zone: zone, collectionTitle: collection.title))
                    }
                } else {
                    Text("View-only event").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 5)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Label(event.title.isEmpty ? "Untitled event" : event.title, systemImage: "circle.fill")
                    .labelStyle(CalendarSourceLabelStyle(color: collection.displayColor))
                    .accessibilityLabel((event.title.isEmpty ? "Untitled event" : event.title) + ", \(collection.title)")
                let details = compact ? occurrence.timeLabel(on: day)
                    : "\(occurrence.timeLabel(on: day)) · \(collection.displayTitleWithAccount)"
                HStack(spacing: JSpace.s) {
                    Text(emphasized.map { "\($0) · \(details)" } ?? details)
                        .font(.caption)
                        .foregroundStyle(emphasized != nil ? Color.accentColor : .secondary)
                    if compact && event.blocksAvailability == false { ShowsAsFreeLabel() }
                }
            }
        }
        .modifier(EventRowStyle(compact: compact))
    }
}

private struct EventRowStyle: ViewModifier {
    let compact: Bool
    func body(content: Content) -> some View {
        if compact { content.jRow() } else { content.workspaceItemRow() }
    }
}

/// Marks an event whose Google availability is "free": it leaves study time open but still counts for Now and Next.
struct ShowsAsFreeLabel: View {
    var body: some View {
        Text("Shows as free")
            .font(JFont.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: JRadius.control).strokeBorder(.secondary.opacity(0.5)))
            .help("Marked free in Google Calendar, so study windows stay open during it")
    }
}

extension GoogleWrites {
    func canEditCalendar(_ collection: GoogleSnapshot.CalendarList) -> Bool {
        canQueue(.calendar, collection.id) && collection.accessRole == "owner"
            && (!isTestCollection(.calendar, collection.id) || collection.title == GoogleSource.testCollectionTitle)
    }
}

enum TaskScope: Hashable {
    case inbox, today, upcoming, overdue, anytime, completed, list(String)

    static let smart: [Self] = [.inbox, .today, .upcoming, .overdue, .anytime, .completed]

    var title: String {
        switch self {
        case .inbox: "Inbox"
        case .today: "Due Today"
        case .upcoming: "Upcoming"
        case .overdue: "Overdue"
        case .anytime: "Anytime"
        case .completed: "Completed"
        case .list: "List"
        }
    }

    var symbol: String {
        switch self {
        case .inbox: "tray"
        case .today: "sun.max"
        case .upcoming: "calendar"
        case .overdue: "exclamationmark.circle"
        case .anytime: "square.stack"
        case .completed: "checkmark.circle"
        case .list: "list.bullet"
        }
    }

    func includes(_ group: TaskOccurrence.Group) -> Bool {
        switch self {
        case .inbox, .list: true
        case .today: group == .today
        case .upcoming: group == .upcoming
        case .overdue: group == .overdue
        case .anytime: group == .undated
        case .completed: group == .completed
        }
    }
}

/// A keyboard command from the Tasks list to one row: open its inspector or toggle completion.
struct TaskKeyCommand: Equatable {
    enum Action { case open, toggle }
    let id: [String]
    let action: Action
    let nonce = UUID()
}

/// The Tasks page sync line: last sync or the current problem, with Refresh (⌘R).
struct TasksSyncHeader: View {
    let google: GoogleConnections
    let status: GoogleConnections.Status

    var body: some View {
        let summary = AccountStatus.synced(connected: status.connected, busy: status.busy,
                                           authorizing: google.authorizing == .tasks, requiresConsent: status.requiresConsent,
                                           error: status.message, lastSynced: status.snapshot?.syncedAt)
        TimelineView(.everyMinute) { context in
            HStack(alignment: .firstTextBaseline, spacing: JSpace.s) {
                // Only the status text is combined, so Refresh and Open Settings stay separate controls.
                HStack(alignment: .firstTextBaseline, spacing: JSpace.s) {
                    if summary.health == .connected {
                        Text(summary.lastSyncedText(now: context.date) ?? summary.title)
                            .help(status.snapshot.map { "Last synced \($0.syncedAt.formatted(date: .abbreviated, time: .shortened))" } ?? "")
                    } else {
                        Label(summary.title, systemImage: summary.symbol)
                            .foregroundStyle(summary.health == .error || summary.health == .attention
                                             ? AnyShapeStyle(JColor.attention) : AnyShapeStyle(.secondary))
                        if let detail = summary.detail { Text(detail).lineLimit(2) }
                    }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: JSpace.s)
                if status.connected && !status.requiresConsent {
                    Button("Refresh", systemImage: "arrow.clockwise") { google.refresh(.tasks) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .disabled(status.busy)
                        .keyboardShortcut("r", modifiers: .command)
                        .help("Refresh Google Tasks (⌘R)")
                        .accessibilityLabel("Refresh Google Tasks")
                } else if google.ready {
                    SettingsLink { Text("Open Settings") }
                }
            }
            .font(JFont.caption)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .contain)
        }
    }
}

/// A Tasks page empty state with an optional recovery action.
struct TasksEmptyState<Actions: View>: View {
    let title: String
    let symbol: String
    var detail: String? = nil
    @ViewBuilder var actions: Actions

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            if let detail { Text(detail) }
        } actions: {
            actions
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, JSpace.xl)
    }
}

extension TasksEmptyState where Actions == EmptyView {
    init(title: String, symbol: String, detail: String? = nil) {
        self.init(title: title, symbol: symbol, detail: detail) { EmptyView() }
    }
}

struct TaskWorkspace: View {
    let lists: [GoogleSnapshot.TaskList]
    let writes: GoogleWrites
    let scope: TaskScope
    let route: FocusTaskLink?
    let focusTask: ((TaskOccurrence) -> Void)?
    let planTask: ((String) -> Void)?
    let edit: (GoogleEditRequest) -> Void
    @AppStorage("workspace.tasks.inbox") private var preferredInbox = ""
    @State private var destinationID: String?
    @State private var search = ""
    @State private var draft = ""
    @State private var capturing = false
    @State private var captureFailed = false
    @State private var focusedTask: FocusTaskLink?
    @State private var selection: [String]?
    @State private var command: TaskKeyCommand?
    @State private var completedExpanded = false
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Layout {
        struct Section {
            let group: TaskOccurrence.Group
            let rows: [TaskOccurrence]
            let collapsible: Bool
        }
        let sections: [Section]
        let navigable: [[String]]
        let isEmpty: Bool
        let query: SearchQuery
    }

    private var inbox: GoogleSnapshot.TaskList? {
        lists.first { $0.id == preferredInbox } ?? lists.first {
            $0.title.localizedCaseInsensitiveCompare("Inbox") == .orderedSame
        } ?? lists.first
    }

    private var selectedLists: [GoogleSnapshot.TaskList] {
        switch scope {
        case .list(let id): lists.filter { $0.id == id }
        case .inbox: inbox.map { [$0] } ?? []
        default: lists
        }
    }

    var body: some View {
        let selectedLists = selectedLists
        let destinations = selectedLists.filter { writes.canEditTasks($0) }
        VStack(alignment: .leading, spacing: JSpace.m) {
            if selectedLists.isEmpty {
                TasksEmptyState(title: "No task lists to show", symbol: "checklist",
                                detail: "Choose which Google task lists Eave shows in Settings → Lists.") {
                    SettingsLink { Text("Open Settings") }
                }
            } else {
                searchBar
                if !destinations.isEmpty && scope != .completed {
                    capture(in: destinations)
                } else if destinations.isEmpty {
                    Label("View only. To add and complete tasks here, choose View and Edit for this list in Settings → Lists.",
                          systemImage: "lock")
                        .font(JFont.caption).foregroundStyle(.secondary)
                }
                TimelineView(.everyMinute) { context in
                    groups(layout(in: selectedLists, today: GoogleDay(context.date, in: .autoupdatingCurrent)),
                           today: GoogleDay(context.date, in: .autoupdatingCurrent))
                }
            }
        }
        .onChange(of: route, initial: true) { _, route in
            focusedTask = route
            if route != nil { search = "" }
        }
    }

    // MARK: Search

    private var searchBar: some View {
        HStack(spacing: JSpace.s) {
            Button { searchFocused = true } label: {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("f", modifiers: .command)
            .help("Search tasks (⌘F)")
            .accessibilityLabel("Search tasks")
            if focusedTask != nil {
                Label("Linked task", systemImage: "link").font(JFont.secondary)
                Button("Show All in List") { focusedTask = nil }.buttonStyle(.link)
            }
            TextField("Search tasks, notes or lists", text: $search)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit(enterList)
                .onKeyPress(.downArrow) { enterList(); return .handled }
                .onExitCommand { if search.isEmpty { searchFocused = false } else { search = "" } }
                .accessibilityHint("Filters the visible tasks. Press Return to move to the results.")
            if !search.isEmpty {
                Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.borderless).accessibilityLabel("Clear search").help("Clear search")
            }
            if scope == .inbox, let inbox {
                Picker("Add new tasks to", selection: Binding(get: { inbox.id }, set: { preferredInbox = $0 })) {
                    ForEach(lists) { Text($0.displayTitle).tag($0.id) }
                }.fixedSize()
            }
        }
        .padding(.horizontal, JSpace.s)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: JRadius.control))
    }

    private func enterList() {
        let ids = layout(in: selectedLists, today: GoogleDay(.now, in: .autoupdatingCurrent)).navigable
        selection = ListNavigation.retained(selection, in: ids) ?? ids.first
        if selection != nil {
            searchFocused = false
            listFocused = true
        }
    }

    // MARK: Capture

    private var captureDay: GoogleDay? {
        scope == .today ? GoogleDay(.now, in: .autoupdatingCurrent) : nil
    }

    private func capture(in destinations: [GoogleSnapshot.TaskList]) -> some View {
        let destination = destinations.first { $0.id == destinationID } ?? destinations[0]
        let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: JSpace.s) {
            HStack {
                TextField("New task title", text: $draft, prompt: Text("Add a task"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { capture(title, in: destination) }
                Button("Add") { capture(title, in: destination) }
                    .disabled(title.isEmpty)
                Button("New Task…") {
                    edit(.init(source: .tasks, collection: destination.id, baseline: nil,
                               initialTitle: title, initialDue: captureDay, collectionTitle: destination.displayTitle))
                }
                .keyboardShortcut("n", modifiers: [.command])
            }
            if destinations.count > 1 {
                Picker("Add to", selection: Binding(get: { destination.id }, set: { destinationID = $0 })) {
                    ForEach(destinations) { Text($0.displayTitle).tag($0.id) }
                }
            } else {
                Text("Add to \(destination.displayTitle)\(captureDay == nil ? "" : " · Due today")")
                    .font(JFont.caption).foregroundStyle(.secondary)
            }
            if captureFailed {
                Label(writes.message ?? "The task couldn’t be queued.", systemImage: "exclamationmark.triangle")
                    .font(JFont.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(capturing)
    }

    private func capture(_ title: String, in destination: GoogleSnapshot.TaskList) {
        guard !capturing, !title.isEmpty, writes.canEditTasks(destination) else { return }
        captureFailed = false
        capturing = true
        Task {
            let fields = GoogleTaskFields(title: title, completed: false, due: captureDay)
            captureFailed = !(await writes.enqueue(source: .tasks, collectionID: destination.id,
                                                   baseline: nil, desired: .task(fields)))
            if !captureFailed { draft = "" }
            capturing = false
        }
    }

    // MARK: List

    private func layout(in lists: [GoogleSnapshot.TaskList], today: GoogleDay) -> Layout {
        let query = SearchQuery(search)
        let tasks = TaskOccurrence.from(lists).filter {
            scope.includes($0.group(on: today))
                && (focusedTask == nil || ($0.list.id == focusedTask?.listID && $0.item.id == focusedTask?.taskID))
                && query.matches($0.title, $0.item.notes, $0.list.displayTitle)
        }
        let grouped = Dictionary(grouping: tasks) { $0.group(on: today) }
        let sections = TaskOccurrence.Group.allCases.compactMap { group -> Layout.Section? in
            guard let rows = grouped[group] else { return nil }
            let collapsible = group == .completed && scope != .completed && query.isEmpty && focusedTask == nil
            return .init(group: group, rows: rows, collapsible: collapsible)
        }
        let navigable = sections.flatMap { $0.collapsible && !completedExpanded ? [] : $0.rows.map(\.id) }
        return Layout(sections: sections, navigable: navigable, isEmpty: tasks.isEmpty, query: query)
    }

    private func groups(_ layout: Layout, today: GoogleDay) -> some View {
        let pending = TaskOccurrence.pending(in: writes.entries)
        return ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: JSpace.l) {
                if layout.isEmpty { emptyState(layout.query) }
                ForEach(layout.sections, id: \.group) { section in
                    if section.collapsible {
                        VStack(alignment: .leading, spacing: 0) {
                            completedToggle(count: section.rows.count)
                            if completedExpanded {
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    taskRows(section.rows, pending: pending, today: today)
                                }
                                .transition(.opacity.combined(with: .move(edge: .top)))
                            }
                        }
                        .clipped()
                    } else {
                        VStack(alignment: .leading, spacing: JSpace.xs) {
                            JSectionHeader(title: section.group.rawValue, symbol: section.group.symbol, count: section.rows.count)
                                .foregroundStyle(section.group == .overdue ? JColor.overdue : .primary)
                                .accessibilityLabel("\(section.group.rawValue), \(section.rows.count)")
                            LazyVStack(alignment: .leading, spacing: 0) {
                                taskRows(section.rows, pending: pending, today: today)
                            }
                        }
                    }
                }
            }
            .focusable(!layout.navigable.isEmpty)
            .focused($listFocused)
            .focusEffectDisabled()
            .onKeyPress(.downArrow) { move(1, in: layout.navigable) }
            .onKeyPress(.upArrow) { move(-1, in: layout.navigable) }
            .onKeyPress(.return) { send(.open, in: layout.navigable) }
            .onKeyPress(.space) { send(.toggle, in: layout.navigable) }
            .onKeyPress(.escape) {
                guard !Self.editingText, selection != nil else { return .ignored }
                selection = nil
                return .handled
            }
            .onChange(of: selection) { _, id in
                guard let id else { return }
                withAnimation(JMotion.standard(reduceMotion)) { proxy.scrollTo(id) }
            }
            .onChange(of: layout.navigable) { _, ids in
                if selection != nil, ListNavigation.retained(selection, in: ids) == nil { selection = nil }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Tasks")
            .accessibilityHint(layout.navigable.isEmpty ? ""
                               : "Use the arrow keys to move, Return to open details and Space to complete.")
        }
    }

    private func completedToggle(count: Int) -> some View {
        Button {
            withAnimation(JMotion.standard(reduceMotion)) { completedExpanded.toggle() }
        } label: {
            HStack(spacing: JSpace.xs) {
                Image(systemName: "chevron.right").font(JFont.caption.weight(.semibold))
                    .rotationEffect(.degrees(completedExpanded ? 90 : 0))
                JGroupLabel(title: "Completed", count: count).padding(.top, 0)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .padding(.vertical, JSpace.xs)
        .accessibilityLabel("Completed, \(count)")
        .accessibilityValue(completedExpanded ? "Expanded" : "Collapsed")
    }

    @ViewBuilder private func emptyState(_ query: SearchQuery) -> some View {
        if focusedTask != nil {
            TasksEmptyState(title: "Linked task is unavailable", symbol: "link",
                            detail: "It may have been completed, moved or deleted in Google Tasks.") {
                Button("Show All in List") { focusedTask = nil }
            }
        } else if !query.isEmpty {
            TasksEmptyState(title: "No results for “\(search.trimmingCharacters(in: .whitespacesAndNewlines))”",
                            symbol: "magnifyingglass", detail: "Search looks in task titles, notes and list names.") {
                Button("Clear Search") { search = "" }
            }
        } else {
            let copy: (String, String) = switch scope {
            case .inbox, .list: ("No tasks in this list", "Add a task above, or in Google Tasks.")
            case .today: ("Nothing due today", "Tasks due today appear here.")
            case .upcoming: ("Nothing upcoming", "Tasks with a future due date appear here.")
            case .overdue: ("Nothing overdue", "You’re all caught up.")
            case .anytime: ("No tasks without a due date", "Tasks with no due date appear here.")
            case .completed: ("No completed tasks", "Tasks you complete appear here.")
            }
            TasksEmptyState(title: copy.0, symbol: scope.symbol, detail: copy.1)
        }
    }

    /// Text fields inside the list, such as Rename, keep their own keys.
    private static var editingText: Bool { NSApp.keyWindow?.firstResponder is NSText }

    private func move(_ offset: Int, in ids: [[String]]) -> KeyPress.Result {
        guard !Self.editingText, let next = ListNavigation.step(from: selection, by: offset, in: ids) else { return .ignored }
        selection = next
        return .handled
    }

    private func send(_ action: TaskKeyCommand.Action, in ids: [[String]]) -> KeyPress.Result {
        guard !Self.editingText, let id = ListNavigation.retained(selection, in: ids) else { return .ignored }
        command = TaskKeyCommand(id: id, action: action)
        return .handled
    }

    private func taskRows(_ rows: [TaskOccurrence], pending: [[String]: GoogleMutation], today: GoogleDay) -> some View {
        ForEach(rows) { task in
            WorkspaceTaskRow(task: task, today: today, pending: pending[task.id], writes: writes,
                             focusTask: focusTask, planTask: planTask, selected: selection == task.id,
                             listFocused: listFocused, command: command,
                             // The banner already says so when nothing here can be edited.
                             marksViewOnly: selectedLists.contains { writes.canEditTasks($0) }, edit: edit)
                .id(task.id)
                .transition(.jRowExit)
        }
    }
}

struct TaskOccurrence: Identifiable {
    enum Group: String, CaseIterable {
        case overdue = "Overdue", today = "Today", upcoming = "Upcoming", undated = "No due date", completed = "Completed"

        var symbol: String {
            switch self {
            case .overdue: "exclamationmark.circle"
            case .today: "sun.max"
            case .upcoming: "calendar"
            case .undated: "tray"
            case .completed: "checkmark.circle"
            }
        }
    }

    let list: GoogleSnapshot.TaskList
    let item: GoogleSnapshot.TaskItem
    var id: [String] { [list.id, item.id] }
    var link: FocusTaskLink { .init(listID: list.id, taskID: item.id) }
    var title: String { item.title.isEmpty ? "Untitled task" : item.title }

    static func from(_ lists: [GoogleSnapshot.TaskList]) -> [Self] {
        lists.flatMap { list in list.items.map { Self(list: list, item: $0) } }.sorted {
            if $0.item.completed && $1.item.completed {
                let first = $0.item.completedAt ?? .distantPast
                let second = $1.item.completedAt ?? .distantPast
                if first != second { return first > second }
                if $0.item.due != $1.item.due {
                    switch ($0.item.due, $1.item.due) {
                    case let (lhs?, rhs?): return lhs > rhs
                    default: return $0.item.due != nil
                    }
                }
            } else if $0.item.completed != $1.item.completed {
                return !$0.item.completed
            }
            let lhs = $0.item.due?.rawValue ?? "9999-12-31"
            let rhs = $1.item.due?.rawValue ?? "9999-12-31"
            if lhs != rhs { return lhs < rhs }
            if $0.list.id == $1.list.id, $0.item.parentID == $1.item.parentID,
               let first = $0.item.position, let second = $1.item.position, first != second { return first < second }
            if $0.list.id != $1.list.id { return $0.list.id < $1.list.id }
            if $0.item.parentID != $1.item.parentID { return ($0.item.parentID ?? "") < ($1.item.parentID ?? "") }
            if ($0.item.position == nil) != ($1.item.position == nil) { return $0.item.position != nil }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    static func pending(in entries: [GoogleMutation]) -> [[String]: GoogleMutation] {
        entries.filter { $0.source == .tasks }.reduce(into: [:]) { result, entry in
            if let item = entry.baseline { result[[entry.collectionID, item.id]] = entry }
        }
    }

    func group(on today: GoogleDay) -> Group {
        if item.completed { return .completed }
        guard let due = item.due else { return .undated }
        if due < today { return .overdue }
        return due == today ? .today : .upcoming
    }
}

/// A queued Google write on a row: a symbol and words, tinted only as a supplement.
struct PendingWriteLabel: View {
    let indicator: PendingWriteIndicator

    var body: some View {
        Label(indicator.summary, systemImage: indicator.symbol)
            .font(JFont.caption)
            .foregroundStyle(indicator.needsAction ? AnyShapeStyle(JColor.attention) : AnyShapeStyle(.secondary))
            .lineLimit(1)
            .help(indicator.needsAction ? "Open Sync Activity to resolve this change" : "Waiting to sync with Google Tasks")
    }
}

struct WorkspaceTaskRow: View {
    let task: TaskOccurrence
    let today: GoogleDay
    let pending: GoogleMutation?
    let writes: GoogleWrites
    var focusTask: ((TaskOccurrence) -> Void)? = nil
    var planTask: ((String) -> Void)? = nil
    /// Today's Due Soon style: list chip, relative due text and hover actions (2.2.1).
    var compact = false
    /// The Tasks page keyboard selection.
    var selected = false
    var listFocused = false
    var command: TaskKeyCommand? = nil
    /// Shows a lock on rows that can't be edited, when other rows nearby can.
    var marksViewOnly = true
    let edit: (GoogleEditRequest) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var submitting = false
    @State private var failed = false
    @State private var inspecting = false
    @State private var afterInspection: (() -> Void)?
    @State private var newTitle: String?
    @FocusState private var renameFocused: Bool

    private var editable: Bool {
        writes.canEditTasks(task.list) && task.item.assigned == false
            && writes.canQueue(.tasks, task.list.id, baseline: task.item.version)
    }
    private var canChange: Bool { editable && pending == nil && !submitting }
    private var parent: GoogleSnapshot.TaskItem? { task.list.items.first { $0.id == task.item.parentID } }
    private var indicator: PendingWriteIndicator? {
        pending.map { PendingWriteIndicator($0.state, allowed: writes.allows($0)) }
    }

    var body: some View {
        let overdue = task.group(on: today) == .overdue
        HStack(alignment: .center, spacing: JSpace.s) {
            if editable {
                JDoneToggle(done: task.item.completed || submitting || isPendingCompletion,
                            label: "\(task.item.completed ? "Reopen" : "Complete") \(task.title)",
                            disabled: !canChange, action: changeCompletion)
            } else {
                Image(systemName: task.item.completed ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(.tertiary).imageScale(.large).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                if newTitle != nil {
                    TextField("Task title", text: Binding(get: { newTitle ?? "" }, set: { newTitle = $0 }))
                        .focused($renameFocused)
                        .onSubmit(rename)
                        .onExitCommand { newTitle = nil }
                    if !compact {
                        HStack {
                            Button("Save", action: rename).disabled(!canChange)
                            Button("Cancel") { newTitle = nil }
                        }.controlSize(.small)
                    }
                } else {
                    Button { inspecting = true } label: {
                        HStack(spacing: JSpace.xs) {
                            if !compact && parent != nil {
                                Image(systemName: "arrow.turn.down.right").foregroundStyle(.secondary)
                                    .accessibilityLabel("Subtask")
                            }
                            Text(task.title).font(JFont.body).lineLimit(2)
                                .strikethrough(!compact && task.item.completed)
                                .foregroundStyle(!compact && task.item.completed ? .secondary : .primary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens task details")
                    .accessibilityValue(task.item.completed ? "Completed" : "Open")
                }
                if !compact, let notes = task.item.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                    Text(notes).font(JFont.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(spacing: JSpace.s) {
                    JChip.taskList(task.list.displayTitle)
                    if let due = task.item.due {
                        Text(DueWork.duePhrase(.day(due), now: .now, calendar: .autoupdatingCurrent))
                            .font(JFont.caption)
                            .foregroundStyle(overdue ? JColor.overdue : .secondary)
                    }
                    if !compact && !editable && marksViewOnly {
                        Image(systemName: "lock").font(JFont.caption).foregroundStyle(.secondary)
                            .help("View only").accessibilityLabel("View only")
                    }
                    if let indicator { PendingWriteLabel(indicator: indicator) }
                }
                if failed {
                    Label(writes.message ?? "The change couldn’t be queued.", systemImage: "exclamationmark.triangle")
                        .font(JFont.caption).foregroundStyle(.secondary)
                }
            }
            JRowActions {
                if let focusTask, !task.item.completed {
                    Button("Start Focus", systemImage: "play.fill") { focusTask(task) }
                        .help("Start focus on this task")
                }
                if let planTask, !task.item.completed {
                    Button("Plan Study Time", systemImage: "calendar.badge.plus") { planTask(task.title) }
                        .help("Plan study time")
                }
                Button("Show Details", systemImage: "info.circle") { inspecting = true }
                    .help("Show details")
            }
        }
        .jRow()
        .background {
            if selected {
                RoundedRectangle(cornerRadius: JRadius.row)
                    .fill(JColor.accent.opacity(listFocused ? 0.16 : 0.08))
                RoundedRectangle(cornerRadius: JRadius.row)
                    .strokeBorder(JColor.accent.opacity(listFocused ? 0.8 : 0), lineWidth: 1.5)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityActions {
            Button("Show Details") { inspecting = true }
            productivityActions
            editActions
        }
        .contextMenu {
            Button("Show Details") { inspecting = true }
            productivityActions
            editActions
        }
        .onChange(of: command) { _, command in
            guard let command, command.id == task.id else { return }
            switch command.action {
            case .open: inspecting = true
            case .toggle:
                if canChange { changeCompletion() } else { NSSound.beep() }
            }
        }
        .sheet(isPresented: $inspecting, onDismiss: {
            let action = afterInspection
            afterInspection = nil
            action?()
        }) { inspector }
    }

    private var isPendingCompletion: Bool {
        if case .task(let fields) = pending?.desired { return fields.completed && !task.item.completed }
        return false
    }

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: JSpace.m) {
                Text(task.title).font(JFont.title).textSelection(.enabled)
                HStack(spacing: JSpace.s) {
                    JChip.taskList(task.list.displayTitle)
                    Label(task.item.completed ? "Completed" : "Open",
                          systemImage: task.item.completed ? "checkmark.circle.fill" : "circle")
                        .font(JFont.caption)
                        .foregroundStyle(task.item.completed ? AnyShapeStyle(JColor.complete) : AnyShapeStyle(.secondary))
                }
                if let parent { Label(parent.title, systemImage: "arrow.turn.down.right").accessibilityLabel("Subtask of \(parent.title)") }
                if let due = task.item.due {
                    Label(DueWork.relative(.day(due), now: .now, calendar: .autoupdatingCurrent), systemImage: "calendar")
                        .foregroundStyle(task.group(on: today) == .overdue ? JColor.overdue : .primary)
                        .help(due.localized)
                }
                if let notes = task.item.notes, !notes.isEmpty {
                    JSectionHeader(title: "Notes", symbol: "note.text")
                    Text(notes).textSelection(.enabled)
                }
                let children = task.list.items.filter { $0.parentID == task.item.id }.sorted { ($0.position ?? "") < ($1.position ?? "") }
                if !children.isEmpty {
                    JSectionHeader(title: "Subtasks", symbol: "list.bullet.indent", count: children.count)
                    ForEach(children) { item in
                        Label(item.title, systemImage: item.completed ? "checkmark.circle.fill" : "circle")
                            .accessibilityValue(item.completed ? "Completed" : "Open")
                    }
                }
                if let indicator { PendingWriteLabel(indicator: indicator) }
                else if !editable {
                    Label("View only. To change it, choose View and Edit for this list in Settings → Lists.", systemImage: "lock")
                        .font(JFont.secondary).foregroundStyle(.secondary)
                }
                if !task.item.completed, focusTask != nil || planTask != nil {
                    HStack { productivityActions }
                }
                Divider()
                HStack {
                    if canChange { Menu("Edit") { editActions }.fixedSize() }
                    Spacer()
                    Button("Done") { inspecting = false }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(JSpace.xl)
        }
        .frame(width: 420)
        .frame(minHeight: 220, idealHeight: 320, maxHeight: 520)
    }

    @ViewBuilder private var productivityActions: some View {
        if let focusTask, !task.item.completed {
            Button("Start Focus", systemImage: "play.fill") { afterClosingInspector { focusTask(task) } }
        }
        if let planTask, !task.item.completed {
            Button("Plan Study Time", systemImage: "calendar.badge.plus") { afterClosingInspector { planTask(task.title) } }
        }
    }

    @ViewBuilder private var editActions: some View {
        if canChange {
            Button(task.item.completed ? "Reopen" : "Complete", action: changeCompletion)
            Button("Rename") {
                afterClosingInspector {
                    newTitle = task.item.title
                    renameFocused = true
                }
            }
            Button("Edit Task…") {
                afterClosingInspector {
                    edit(.init(source: .tasks, collection: task.list.id, baseline: task.item.version,
                               collectionTitle: task.list.displayTitle))
                }
            }
            if task.item.parentID == nil {
                Button("Add Subtask…") {
                    afterClosingInspector {
                        edit(.init(source: .tasks, collection: task.list.id, baseline: nil,
                                   taskParentID: task.item.id, taskParentTitle: task.title, collectionTitle: task.list.displayTitle))
                    }
                }
            }
        }
    }

    private func afterClosingInspector(_ action: @escaping () -> Void) {
        if inspecting {
            afterInspection = action
            inspecting = false
        } else {
            action()
        }
    }

    private func rename() {
        guard let title = newTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty, title.utf16.count <= 1024 else { return }
        var fields = task.item.fields
        fields.title = title
        submit(fields, clearRename: true)
    }

    private func changeCompletion() {
        var fields = task.item.fields
        fields.completed.toggle()
        submit(fields)
    }

    private func submit(_ fields: GoogleTaskFields, clearRename: Bool = false) {
        guard canChange else { return }
        submitting = true
        failed = false
        Task {
            failed = !(await writes.enqueue(source: .tasks, collectionID: task.list.id, baseline: task.item.version,
                                            desired: .task(fields)))
            if !failed, clearRename { newTitle = nil }
            submitting = false
        }
    }
}

extension GoogleSnapshot.TaskList {
    var displayTitle: String { title.isEmpty ? "Untitled list" : title }
}

extension GoogleWrites {
    func canEditTasks(_ list: GoogleSnapshot.TaskList) -> Bool {
        canQueue(.tasks, list.id)
            && (!isTestCollection(.tasks, list.id) || list.title == GoogleSource.testCollectionTitle)
    }
}
