import AppKit
import EaveDomain
import SwiftUI

enum WorkspaceAppearance: String, CaseIterable {
    case system = "System", light = "Light", dark = "Dark"

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// The Settings window: one grouped form per tab, each section with a footer that explains it.
struct EaveSettingsView: View {
    let model: ProductivityModel
    let google: GoogleConnections
    let writes: GoogleWrites
    let reminders: AppleReminders
    let canvas: CanvasConnection
    let notch: NotchPreferences
    let commandBar: CommandPanelController
    let nudges: NudgeCoordinator

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") {
                GeneralSettings(model: model, reminders: reminders, commandBar: commandBar)
            }
            Tab("Focus", systemImage: "timer") {
                FocusSettingsForm(model: model)
            }
            Tab("Notifications", systemImage: "bell.badge") {
                NudgeSettingsView(model: model, nudges: nudges)
            }
            Tab("Accounts", systemImage: "person.crop.circle") {
                Form {
                    GoogleSettingsSection(google: google, writes: writes)
                    CanvasSettingsSection(canvas: canvas, model: model)
                    ReminderAccountSection(reminders: reminders)
                    if !writes.entries.isEmpty {
                        Section {
                            GoogleQueueView(writes: writes)
                        } header: {
                            Text("Sync activity")
                        } footer: {
                            SettingsFooter("Changes waiting to reach Google. Pending edits survive restarts, and conflicts wait here for you to resolve.")
                        }
                    }
                }.formStyle(.grouped)
            }
            Tab("Lists", systemImage: "square.stack") {
                Form {
                    GoogleReadCollectionSettings(google: google, writes: writes)
                    if reminders.isShown { AppleReminderSettings(reminders: reminders) }
                    // The separate edit consent and its disposable test collections are developer tools. The
                    // one-click sign-in covers editing in builds that carry Eave's Google client (ADR 0031).
                    if !google.hasBundledClient || !writes.editsByDefault && writes.subject != nil {
                        Section {
                            DisclosureGroup("Manage Google test writes and personal approvals") {
                                GoogleWriteSettings(writes: writes, hasClient: google.hasClient, readingConsent: google.isAuthorizing,
                                                    clientDescription: google.clientDescription(writes.grantClientID))
                                GooglePersonalCollectionSettings(writes: writes)
                            }
                        } header: {
                            Text("Write access")
                        } footer: {
                            SettingsFooter("Eave changes Google only in collections you approve here, one at a time. Canvas is always read-only.")
                        }
                    }
                }.formStyle(.grouped)
            }
            Tab("Notch", systemImage: "rectangle.topthird.inset.filled") {
                NotchSettingsView(settings: notch)
            }
        }
        .frame(minWidth: 545, idealWidth: 605, minHeight: 440, idealHeight: 530)
    }
}

/// A section footer in the secondary text role.
struct SettingsFooter: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(JFont.secondary).foregroundStyle(.secondary)
    }
}

// MARK: General

private struct GeneralSettings: View {
    let model: ProductivityModel
    let reminders: AppleReminders
    let commandBar: CommandPanelController
    @AppStorage("workspace.appearance") private var appearance: WorkspaceAppearance = .system
    @AppStorage(MenuBarPreferences.deadlineBadgeKey) private var menuBarDeadlineBadge = false
    @AppStorage(DailyBriefSettings.enabledKey) private var dailyBrief = true
    @AppStorage(DailyBriefSettings.appleIntelligenceKey) private var briefUsesModel = true
    @State private var modelAvailability = BriefModelAvailability.current
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $appearance) {
                    ForEach(WorkspaceAppearance.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                Toggle("Show remaining time in the menu bar", isOn: Binding(
                    get: { model.state.settings.showMenuBarTime },
                    set: { model.setSetting(\.showMenuBarTime, to: $0) }
                ))
                Toggle("Badge the menu bar icon when a deadline is due within 3 hours", isOn: $menuBarDeadlineBadge)
            } header: {
                Text("Appearance")
            } footer: {
                SettingsFooter("System follows your Mac’s light or dark setting. The menu bar shows the time left while a timer runs, and can badge its icon when a deadline is close.")
            }
            Section {
                Toggle("Daily brief", isOn: $dailyBrief)
                Toggle("Use Apple Intelligence for the brief", isOn: Binding(
                    get: { briefUsesModel && modelAvailability == .available },
                    set: { briefUsesModel = $0 }
                ))
                .disabled(!dailyBrief || modelAvailability != .available)
                if case .unavailable(let reason) = modelAvailability {
                    Text(reason).font(JFont.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Today")
            } footer: {
                SettingsFooter("A sentence or two at the top of Today about free time, your most urgent work and your focus. Apple Intelligence rephrases it on this Mac only, from titles, course codes, times and durations. Nothing is sent off your Mac, and the brief never changes your data.")
            }
            .onAppear { modelAvailability = BriefModelAvailability.current }
            Section {
                LabeledContent {
                    Button("Run Setup Again…") {
                        openWindow(id: SetupCoordinator.windowID)
                        NSApp.activate()
                    }
                } label: {
                    Text("Guided setup")
                    Text("Run the quick start again, or choose Customize More… for every setting in detail.")
                }
            } header: {
                Text("Setup")
            } footer: {
                SettingsFooter("Every choice in setup changes the same settings as this window, and takes effect right away.")
            }
            Section {
                CommandShortcutSetting(controller: commandBar)
                DisclosureGroup("All keyboard shortcuts") {
                // Apple's modifier order (⌃⌥⇧⌘), matching the bindings in the menus and pages.
                LabeledContent("Open a workspace", value: "⌘1–⌘6")
                LabeledContent("Start focus", value: "⇧⌘F")
                LabeledContent("Start Pomodoro", value: "⇧⌘P")
                LabeledContent("Pause or resume", value: "⇧⌘Space")
                LabeledContent("Start, pause or resume (Focus, menu bar)", value: "⌘↩")
                LabeledContent("Add 5 minutes", value: "⇧⌘=")
                LabeledContent("Skip phase (Focus, Pomodoro)", value: "⇧⌘→")
                LabeledContent("Stop timer (Focus, menu bar)", value: "⌘.")
                LabeledContent("New task, event or reminder", value: "⌘N")
                LabeledContent("New countdown", value: "⇧⌘N")
                LabeledContent("Search tasks", value: "⌘F")
                LabeledContent("Refresh Tasks or Calendar", value: "⌘R")
                LabeledContent("Calendar: previous or next period", value: "\(CalendarKeyCommand.previous.symbol) \(CalendarKeyCommand.next.symbol)")
                LabeledContent("Calendar: today", value: CalendarKeyCommand.today.symbol)
                LabeledContent("Calendar: Day, Week, Month, Agenda",
                               value: "\(CalendarKeyCommand.day.symbol)–\(CalendarKeyCommand.agenda.symbol)")
                }
            } header: {
                Text("Keyboard shortcuts")
            } footer: {
                SettingsFooter("The command bar shortcut works from any app. The others work while Eave is active. In Tasks, use the arrow keys to move, Return to open details and Space to complete.")
            }
        }.formStyle(.grouped)
    }
}

// MARK: Focus

private struct FocusSettingsForm: View {
    let model: ProductivityModel
    @State private var confirmingReset = false

    var body: some View {
        Form {
            Section {
                duration("Default focus", keyPath: \.focusMinutes)
                NumericSetting(title: "Pomodoro focus", value: Binding(
                    get: { model.state.settings.pomodoroMinutes },
                    set: { model.setSetting(\.pomodoroFocusMinutes, to: $0) }
                ), bounds: FocusSettings.minutesRange, suffix: "min")
                duration("Short break", keyPath: \.shortBreakMinutes)
                duration("Final break", keyPath: \.longBreakMinutes)
                NumericSetting(title: "Pomodoro rounds", value: setting(\.rounds), bounds: FocusSettings.roundsRange)
                Toggle("Start breaks automatically", isOn: Binding(
                    get: { model.state.settings.automaticallyStarts(.shortBreak) },
                    set: { model.setSetting(\.startsBreaksAutomatically, to: $0) }
                ))
                Toggle("Start the next focus automatically", isOn: Binding(
                    get: { model.state.settings.startsFocusAutomatically ?? false },
                    set: { model.setSetting(\.startsFocusAutomatically, to: $0) }
                ))
                Button("Restore Pomodoro Defaults", action: model.restorePomodoroDefaults)
            } header: {
                Text("Session lengths")
            } footer: {
                SettingsFooter("Default focus is the plain timer. Pomodoro alternates focus and short breaks for the set rounds, then takes the final break.")
            }
            Section {
                studyHourPicker("Start", isStart: true)
                studyHourPicker("End", isStart: false)
            } header: {
                Text("Study planning")
            } footer: {
                SettingsFooter("Today offers open study time between these hours. Nudges stay quiet outside them unless you set custom quiet hours.")
            }
            Section {
                preset("Preset 1", keyPath: \.fourthPreset, defaultValue: 5)
                preset("Preset 2", keyPath: \.firstPreset, defaultValue: 15)
                preset("Preset 3", keyPath: \.secondPreset, defaultValue: 25)
                preset("Preset 4", keyPath: \.fifthPreset, defaultValue: 30)
                preset("Preset 5", keyPath: \.thirdPreset, defaultValue: 50)
                preset("Preset 6", keyPath: \.sixthPreset, defaultValue: 60)
            } header: {
                Text("Quick presets")
            } footer: {
                SettingsFooter("One-click timer lengths, shared by Focus, the menu bar and the notch.")
            }
            Section {
                soundPicker("Timer", alert: .timer)
                soundPicker("Focus", alert: .focus)
                soundPicker("Short break", alert: .shortBreak)
                soundPicker("Long break and cycle", alert: .cycle)
            } header: {
                Text("Transition sounds")
            } footer: {
                SettingsFooter("Eave uses these sounds for live completion. macOS plays its alert sound when it delivers an enabled background notification.")
            }
            Section {
                Toggle("Focus completion notifications", isOn: setting(\.notificationsEnabled))
            } header: {
                Text("Notifications")
            } footer: {
                SettingsFooter(model.notificationSchedulingFailed
                               ? "macOS couldn’t schedule the current focus alert."
                               : model.notificationStatus)
            }
            FocusHistorySettings(model: model)
            Section {
                Button("Reset Focus Settings to Defaults…") { confirmingReset = true }
                    .disabled(isDefault)
                    .confirmationDialog("Reset Focus settings to their defaults?", isPresented: $confirmingReset) {
                        Button("Reset Focus Settings", role: .destructive, action: reset)
                    } message: {
                        Text("Session lengths, study hours, presets and sounds return to their defaults. Focus history, accounts and the notification choice are kept.")
                    }
            } footer: {
                SettingsFooter("Resets only this tab. Focus history, timers in progress, countdowns and accounts are not affected.")
            }
            if let error = model.storageError {
                StorageNotice(message: error, retry: model.retryStorage)
            }
        }.formStyle(.grouped)
    }

    private var isDefault: Bool {
        model.state.settings.focusPreferencesAreDefault && model.state.effectiveStudyHours == .standard
    }

    private func reset() {
        model.setSetting(\.self, to: model.state.settings.resettingFocusPreferences())
        let standard = StudyHours.standard
        model.setStudyHours(startMinute: standard.startMinute, endMinute: standard.endMinute)
    }

    private func preset(_ title: String, keyPath: WritableKeyPath<FocusSettings, Int?>, defaultValue: Int) -> some View {
        NumericSetting(title: title, value: Binding(
            get: { model.state.settings[keyPath: keyPath] ?? defaultValue },
            set: { model.setSetting(keyPath, to: $0) }
        ), bounds: FocusSettings.minutesRange, suffix: "min")
    }

    private func studyHourPicker(_ title: String, isStart: Bool) -> some View {
        let hours = model.state.effectiveStudyHours
        // Offer only choices that keep the window valid against the other end.
        let options = stride(from: 0, through: 24 * 60, by: StudyHours.step).filter {
            isStart ? StudyHours(startMinute: $0, endMinute: hours.endMinute) != nil
                : StudyHours(startMinute: hours.startMinute, endMinute: $0) != nil
        }
        return Picker(title, selection: Binding(
            get: { isStart ? hours.startMinute : hours.endMinute },
            set: { minute in
                if isStart { model.setStudyHours(startMinute: minute, endMinute: hours.endMinute) }
                else { model.setStudyHours(startMinute: hours.startMinute, endMinute: minute) }
            }
        )) {
            ForEach(options, id: \.self) { Text(Self.studyTime($0)).tag($0) }
        }
        .accessibilityLabel("Study hours \(title.lowercased())")
    }

    private static func studyTime(_ minute: Int) -> String {
        guard minute < 24 * 60 else { return "Midnight" }
        let date = Calendar(identifier: .gregorian).date(from: .init(hour: minute / 60, minute: minute % 60)) ?? .now
        return date.formatted(date: .omitted, time: .shortened)
    }

    private func soundPicker(_ title: String, alert: FocusAlert) -> some View {
        HStack {
            Picker(title, selection: Binding(
                get: { model.state.settings.sound(for: alert) },
                set: { model.setSound($0, for: alert) }
            )) {
                ForEach(FocusSound.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            Button("Preview", systemImage: "speaker.wave.2") { model.previewSound(model.state.settings.sound(for: alert)) }
                .labelStyle(.iconOnly)
                .help("Preview the \(title.lowercased()) sound")
                .accessibilityLabel("Preview \(title.lowercased()) sound")
                .disabled(model.state.settings.sound(for: alert) == .muted)
        }
    }

    private func duration(_ title: String, keyPath: WritableKeyPath<FocusSettings, Int>) -> some View {
        NumericSetting(title: title, value: setting(keyPath), bounds: FocusSettings.minutesRange, suffix: "min")
    }

    private func setting<Value>(_ keyPath: WritableKeyPath<FocusSettings, Value>) -> Binding<Value> {
        Binding {
            model.state.settings[keyPath: keyPath]
        } set: { value in
            model.setSetting(keyPath, to: value)
        }
    }
}

private struct FocusHistorySettings: View {
    let model: ProductivityModel
    @State private var confirming = false
    @State private var failed = false

    var body: some View {
        Section {
            Button("Delete Focus History…", role: .destructive) { confirming = true }
                .disabled(model.focusHistoryCount == 0 || !model.hasRestoredLocalState)
                .confirmationDialog("Delete all focus history?", isPresented: $confirming) {
                    Button("Delete Focus History", role: .destructive) {
                        Task { failed = !(await model.deleteFocusHistory()) }
                    }
                } message: {
                    Text("This removes every recorded focus and break interval from this Mac. Your timer, countdowns, plans and Google Tasks are not affected.")
                }
        } header: {
            Text("Focus history")
        } footer: {
            SettingsFooter(failed ? "Eave couldn’t delete focus history. Try again." : summary)
        }
        .task { model.refreshFocusHistoryCount() }
    }

    private var summary: String {
        switch model.focusHistoryCount {
        case nil: "Eave keeps a record of finished focus sessions on this Mac."
        case 1: "1 interval is stored on this Mac."
        case let count?: "\(count) intervals are stored on this Mac."
        }
    }
}

struct NumericSetting: View {
    let title: String
    @Binding var value: Int
    let bounds: ClosedRange<Int>
    var suffix: String?

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: JSpace.s) {
                TextField(title, value: boundedValue, format: .number)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 46)
                    .accessibilityLabel(title)
                if let suffix {
                    Text(suffix)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Stepper(title, value: boundedValue, in: bounds)
                    .labelsHidden()
                    .accessibilityLabel("Adjust " + title.lowercased())
                    .accessibilityValue(suffix.map { "\(value) \($0 == "min" ? "minutes" : $0)" } ?? "\(value)")
            }
        }
    }

    private var boundedValue: Binding<Int> {
        Binding(
            get: { value },
            set: { value = min(bounds.upperBound, max(bounds.lowerBound, $0)) }
        )
    }
}

// MARK: Accounts

/// The single primary action on an account row.
struct AccountPrimaryAction {
    let title: String
    var prominent = false
    var disabled = false
    let run: @MainActor () -> Void

    init(_ title: String, prominent: Bool = false, disabled: Bool = false, run: @escaping @MainActor () -> Void) {
        self.title = title
        self.prominent = prominent
        self.disabled = disabled
        self.run = run
    }
}

/// One account in Settings → Accounts: name, source color, health in words and a symbol, last sync, one primary
/// action and an optional menu of secondary actions such as Disconnect.
struct AccountStatusRow<More: View>: View {
    let name: String
    var subtitle: String? = nil
    let symbol: String
    let color: Color
    let status: AccountStatus
    var primary: AccountPrimaryAction? = nil
    @ViewBuilder var more: More
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.everyMinute) { context in
            HStack(alignment: .center, spacing: JSpace.m) {
                Image(systemName: symbol)
                    .font(JFont.headline)
                    .foregroundStyle(color)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: JSpace.s) {
                        Text(name).font(JFont.body.weight(.medium))
                        if let subtitle {
                            Text(subtitle).font(JFont.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    HStack(spacing: JSpace.xs) {
                        Label(status.title, systemImage: status.symbol)
                            .foregroundStyle(tint)
                            .symbolEffect(.rotate, isActive: !reduceMotion && (status.health == .syncing || status.health == .connecting))
                        if let synced = status.lastSyncedText(now: context.date) {
                            Text("·").accessibilityHidden(true)
                            Text(synced).foregroundStyle(.secondary).monospacedDigit()
                                .help(status.lastSynced.map { "Last synced \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")
                        }
                    }
                    .font(JFont.caption)
                    if let detail = status.detail {
                        Text(detail).font(JFont.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(name)\(subtitle.map { ", \($0)" } ?? "")")
                .accessibilityValue(status.accessibilityText(now: context.date))
                if let primary {
                    Group {
                        if primary.prominent {
                            Button(primary.title, action: primary.run).buttonStyle(.borderedProminent)
                        } else {
                            Button(primary.title, action: primary.run)
                        }
                    }
                    .disabled(primary.disabled)
                    .accessibilityLabel("\(primary.title.replacingOccurrences(of: "…", with: "")) \(name)")
                }
                more
            }
        }
    }

    private var tint: Color {
        switch status.health {
        case .connected: JColor.complete
        case .attention: JColor.attention
        case .error: JColor.overdue
        case .syncing, .connecting, .disconnected: .secondary
        }
    }
}

extension AccountStatusRow where More == EmptyView {
    init(name: String, subtitle: String? = nil, symbol: String, color: Color, status: AccountStatus,
         primary: AccountPrimaryAction? = nil) {
        self.init(name: name, subtitle: subtitle, symbol: symbol, color: color, status: status, primary: primary) { EmptyView() }
    }
}

/// A compact "More" menu for an account row's secondary actions.
struct AccountMoreMenu<Content: View>: View {
    let name: String
    @ViewBuilder var content: Content

    var body: some View {
        Menu {
            content
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .labelStyle(.iconOnly)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More actions for \(name)")
        .accessibilityLabel("More actions for \(name)")
    }
}

private struct ReminderAccountSection: View {
    let reminders: AppleReminders

    var body: some View {
        Section {
            AccountStatusRow(name: "Apple Reminders", subtitle: reminders.permission == .available ? "Through macOS" : nil,
                             symbol: "list.bullet.circle.fill", color: JColor.reminders, status: status, primary: primary)
            Toggle("Show Reminders in Eave", isOn: Binding(
                get: { reminders.isShown },
                set: { reminders.shownPreference = $0 }
            ))
        } header: {
            Text("Apple Reminders")
        } footer: {
            SettingsFooter("Reminders connects through macOS and needs no sign-in. Turn it off to hide Reminders from the sidebar, Today and capture; your lists stay unchanged.")
        }
    }

    private var status: AccountStatus {
        let access: AccountStatus.SystemAccess = switch reminders.permission {
        case .available: .granted
        case .unrequested: .notRequested
        case .denied: .denied
        case .restricted: .restricted
        }
        return .system(access, requesting: reminders.requesting, detail: reminders.message)
    }

    private var primary: AccountPrimaryAction? {
        switch status.action {
        case .grantAccess?:
            AccountPrimaryAction("Grant Access…", prominent: true, disabled: reminders.requesting, run: reminders.requestAccess)
        case .openSystemSettings?:
            AccountPrimaryAction("Open System Settings…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders") {
                    NSWorkspace.shared.open(url)
                }
            }
        default: nil
        }
    }
}
