import AppKit
import EaveDomain
import EavePlatform
import SwiftUI

// First-run setup (ADR 0027): Focus, Notifications and Accounts. Permission prompts and sign-ins happen only when the
// person presses the button for them.

// MARK: Focus

struct SetupFocusStep: View {
    let model: ProductivityModel

    var body: some View {
        let settings = model.state.settings
        SetupPage(step: .focus, title: "Focus your way",
                  subtitle: "Set a default session, shape your Pomodoro rounds and tell Eave when you usually study.") {
            SetupFocusArt(minutes: settings.focusMinutes, rounds: settings.rounds)
        } content: {
            SetupGroup(title: "Sessions") {
                minutes("Default focus", symbol: "timer", keyPath: \.focusMinutes)
                SetupRow(symbol: "repeat", tint: JColor.focus, title: "Pomodoro focus") {
                    stepper("Pomodoro focus", value: Binding(get: { model.state.settings.pomodoroMinutes },
                                                             set: { model.setSetting(\.pomodoroFocusMinutes, to: $0) }),
                            bounds: FocusSettings.minutesRange, suffix: "min")
                }
                minutes("Short break", symbol: "cup.and.saucer.fill", tint: JColor.shortBreak, keyPath: \.shortBreakMinutes)
                minutes("Final break", symbol: "leaf.fill", tint: JColor.longBreak, keyPath: \.longBreakMinutes)
                SetupRow(symbol: "number", tint: JColor.focus, title: "Pomodoro rounds") {
                    stepper("Pomodoro rounds", value: setting(\.rounds), bounds: FocusSettings.roundsRange, suffix: nil)
                }
                SetupToggleRow(symbol: "play.circle", tint: JColor.shortBreak, title: "Start breaks automatically", isOn: Binding(
                    get: { model.state.settings.automaticallyStarts(.shortBreak) },
                    set: { model.setSetting(\.startsBreaksAutomatically, to: $0) }
                ))
                SetupToggleRow(symbol: "forward.end.circle", tint: JColor.focus, title: "Start the next focus automatically",
                               isOn: Binding(get: { model.state.settings.startsFocusAutomatically ?? false },
                                             set: { model.setSetting(\.startsFocusAutomatically, to: $0) }))
            }
            SetupGroup(title: "Study hours", footer: "Today suggests open study time between these hours, and nudges stay quiet outside them.") {
                SetupRow(symbol: "clock", tint: .indigo, title: "Study from") {
                    HStack(spacing: JSpace.s) {
                        studyHour(isStart: true)
                        Text("to").foregroundStyle(.secondary)
                        studyHour(isStart: false)
                    }
                }
            }
            SetupGroup(title: "Quick presets", footer: "One-click lengths, shared by Focus, the menu bar and the notch.") {
                HStack(spacing: JSpace.s) {
                    preset(\.fourthPreset, 5)
                    preset(\.firstPreset, 15)
                    preset(\.secondPreset, 25)
                    preset(\.fifthPreset, 30)
                    preset(\.thirdPreset, 50)
                    preset(\.sixthPreset, 60)
                }
                .padding(10)
            }
            SetupGroup(title: "When a session ends") {
                SetupRow(symbol: "speaker.wave.2.fill", tint: .pink, title: "Focus sound") {
                    HStack(spacing: JSpace.s) {
                        Picker("Focus sound", selection: Binding(get: { model.state.settings.sound(for: .focus) },
                                                                 set: { model.setSound($0, for: .focus) })) {
                            ForEach(FocusSound.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 110)
                        Button("Preview", systemImage: "play.fill") { model.previewSound(model.state.settings.sound(for: .focus)) }
                            .labelStyle(.iconOnly)
                            .help("Preview the focus sound")
                            .accessibilityLabel("Preview focus sound")
                            .disabled(model.state.settings.sound(for: .focus) == .muted)
                    }
                }
                SetupToggleRow(symbol: "bell.fill", tint: .red, title: "Completion notifications",
                               detail: "macOS asks the first time a session ends with this on.", isOn: setting(\.notificationsEnabled))
            }
        }
    }

    private func minutes(_ title: String, symbol: String, tint: Color = JColor.focus,
                         keyPath: WritableKeyPath<FocusSettings, Int>) -> some View {
        SetupRow(symbol: symbol, tint: tint, title: title) {
            stepper(title, value: setting(keyPath), bounds: FocusSettings.minutesRange, suffix: "min")
        }
    }

    private func stepper(_ title: String, value: Binding<Int>, bounds: ClosedRange<Int>, suffix: String?) -> some View {
        HStack(spacing: JSpace.xs) {
            Text("\(value.wrappedValue)\(suffix.map { " \($0)" } ?? "")")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 52, alignment: .trailing)
                .contentTransition(.numericText(value: Double(value.wrappedValue)))
                .animation(.snappy, value: value.wrappedValue)
                .accessibilityHidden(true)
            Stepper(title, value: value, in: bounds)
                .labelsHidden()
                .accessibilityLabel(title)
                .accessibilityValue(suffix == "min" ? "\(value.wrappedValue) minutes" : "\(value.wrappedValue)")
        }
    }

    private func preset(_ keyPath: WritableKeyPath<FocusSettings, Int?>, _ fallback: Int) -> some View {
        let value = model.state.settings[keyPath: keyPath] ?? fallback
        return VStack(spacing: 2) {
            Text("\(value)").font(JFont.headline).monospacedDigit()
            Stepper("Preset \(value) minutes", value: Binding(get: { value }, set: { model.setSetting(keyPath, to: $0) }),
                    in: FocusSettings.minutesRange)
                .labelsHidden()
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(JColor.focus.opacity(0.1), in: .rect(cornerRadius: JRadius.control + 2))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Preset, \(value) minutes")
    }

    private func studyHour(isStart: Bool) -> some View {
        let hours = model.state.effectiveStudyHours
        let options = stride(from: 0, through: 24 * 60, by: StudyHours.step).filter {
            isStart ? StudyHours(startMinute: $0, endMinute: hours.endMinute) != nil
                : StudyHours(startMinute: hours.startMinute, endMinute: $0) != nil
        }
        return Picker(isStart ? "Study hours start" : "Study hours end", selection: Binding(
            get: { isStart ? hours.startMinute : hours.endMinute },
            set: { minute in
                if isStart { model.setStudyHours(startMinute: minute, endMinute: hours.endMinute) }
                else { model.setStudyHours(startMinute: hours.startMinute, endMinute: minute) }
            }
        )) {
            ForEach(options, id: \.self) { minute in
                Text(minute >= 24 * 60 ? "Midnight" : NudgeSettingsView.time(minute)).tag(minute)
            }
        }
        .labelsHidden()
        .frame(width: 110)
    }

    private func setting<Value>(_ keyPath: WritableKeyPath<FocusSettings, Value>) -> Binding<Value> {
        Binding { model.state.settings[keyPath: keyPath] } set: { model.setSetting(keyPath, to: $0) }
    }
}

// MARK: Notifications

struct SetupNotificationsStep: View {
    let model: ProductivityModel
    let nudges: NudgeCoordinator
    @State private var requesting = false

    private var settings: NudgeSettings { model.state.effectiveNudges }

    var body: some View {
        SetupPage(step: .notifications, title: "Nudges that help",
                  subtitle: "Eave can remind you before deadlines and point out free time to study. Nothing is sent until you allow it.") {
            SetupNotificationsArt()
        } content: {
            SetupStatusCard(symbol: "bell.badge.fill", tint: SetupStep.notifications.tint, title: "Notifications",
                            detail: permissionDetail, status: permissionStatus) {
                switch nudges.authorization {
                case .notDetermined?, nil:
                    Button("Allow Notifications…") {
                        requesting = true
                        Task {
                            await nudges.requestAuthorization()
                            requesting = false
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(requesting)
                case .denied?:
                    Button("Open System Settings…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                default:
                    EmptyView()
                }
            }
            SetupGroup(title: "Deadline nudges") {
                SetupRow(symbol: "clock.badge.exclamationmark", tint: .orange, title: "Heads-up before deadlines") {
                    HStack(spacing: JSpace.s) {
                        Picker("Heads-up lead time", selection: binding(\.leadMinutes)) {
                            ForEach(NudgeSettings.leadChoices, id: \.self) { Text(Self.leadLabel($0)).tag($0) }
                        }
                        .labelsHidden()
                        .disabled(!settings.headsUp)
                        Toggle("Heads-up before deadlines", isOn: binding(\.headsUp))
                            .labelsHidden().toggleStyle(.eaveSwitch).controlSize(.small)
                    }
                }
                SetupRow(symbol: "sunrise.fill", tint: .yellow, title: "Morning summary",
                         detail: "Only when something is due soon or an event starts before noon.") {
                    HStack(spacing: JSpace.s) {
                        Picker("Morning summary time", selection: binding(\.morningMinute)) {
                            ForEach(Array(stride(from: 5 * 60, through: 12 * 60, by: 15)), id: \.self) {
                                Text(NudgeSettingsView.time($0)).tag($0)
                            }
                        }
                        .labelsHidden()
                        .disabled(!settings.morningSummary)
                        Toggle("Morning summary", isOn: binding(\.morningSummary))
                            .labelsHidden().toggleStyle(.eaveSwitch).controlSize(.small)
                    }
                }
            }
            SetupGroup(title: "Study windows") {
                SetupToggleRow(symbol: "rectangle.topthird.inset.filled", tint: .teal, title: "Suggest focus in the notch",
                               isOn: binding(\.studyGapNotch))
                SetupToggleRow(symbol: "bell", tint: .teal, title: "Notify when a study window opens",
                               detail: "A free half hour or more in study hours, with something due within three days.",
                               isOn: binding(\.studyGapNotification))
            }
            SetupGroup {
                SetupRow(symbol: "gauge.with.dots.needle.33percent", tint: .gray, title: "Daily limit") {
                    Picker("Daily limit", selection: binding(\.dailyCap)) {
                        ForEach(Array(NudgeSettings.capRange), id: \.self) { Text($0 == 1 ? "1 nudge" : "\($0) nudges").tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 110)
                }
            }
        }
        .task { nudges.schedule() }
    }

    private var permissionStatus: SetupStatus {
        if requesting { return .working("Asking…") }
        switch nudges.authorization {
        case .authorized?, .provisional?: return .on("Allowed")
        case .denied?: return .attention("Off in System Settings")
        case .notDetermined?: return .off("Not allowed yet")
        case nil: return .working("Checking…")
        }
    }

    private var permissionDetail: String {
        switch nudges.authorization {
        case .denied?: "Turn on Eave in System Settings → Notifications to get nudges."
        case .authorized?, .provisional?: "Nudges and the morning summary will arrive as scheduled."
        default: "macOS asks once. You can change it later in System Settings."
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<NudgeSettings, Value>) -> Binding<Value> {
        Binding { model.state.effectiveNudges[keyPath: keyPath] } set: { value in model.editNudges { $0[keyPath: keyPath] = value } }
    }

    private static func leadLabel(_ minutes: Int) -> String {
        switch minutes {
        case 1440: "1 day before"
        case 2880: "2 days before"
        default: "\(minutes / 60) hr before"
        }
    }
}

// MARK: Accounts

struct SetupAccountsStep: View {
    let services: SetupServices
    @State private var importing = false
    @State private var feed = ""

    private var google: GoogleConnections { services.google }
    private var canvas: CanvasConnection { services.canvas }
    private var reminders: AppleReminders { services.reminders }

    var body: some View {
        SetupPage(step: .accounts, title: "Connect your work",
                  subtitle: "Bring in tasks, events and deadlines. Everything here is optional, and you can connect more later in Settings → Accounts.") {
            SetupAccountsArt(connected: [google.status(.tasks).connected, google.status(.calendar).connected,
                                         canvas.connected, reminders.permission == .available])
        } content: {
            SetupGroup(title: "Google Tasks and Calendar", footer: googleFooter) {
                if google.canConnectWithOneClick {
                    SetupRow(symbol: "person.crop.circle.badge.checkmark", tint: JColor.googleTasks,
                             title: google.allConnected ? "Google is connected" : "Connect Tasks and Calendar",
                             detail: oneClickDetail) {
                        if google.signIn.isInProgress {
                            HStack(spacing: JSpace.s) {
                                if google.signIn == .waitingForBrowser {
                                    Button("Try Again", action: google.restartConnectAll)
                                }
                                Button("Cancel", action: google.cancelAuthorization)
                            }
                        } else if !google.allConnected {
                            Button("Continue with Google") {
                                google.dismissSignInResult()
                                google.connectAll()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!google.canStartConnectAll || services.writes.authorizing)
                        }
                    }
                }
                googleRow(.tasks)
                googleRow(.calendar)
                if !google.hasBundledClient {
                SetupRow(symbol: "key.fill", tint: .gray, title: clientTitle,
                         detail: google.importMessage ?? (google.hasClient ? nil : "A five-minute guide shows how to make one.")) {
                    HStack(spacing: JSpace.s) {
                        Link("Guide", destination: GoogleConnections.setupGuide)
                            .help("Opens the setup guide in your browser")
                            .accessibilityLabel("Google setup guide")
                        Button(google.hasImportedClient ? "Replace…" : google.hasBundledClient ? "Use Your Own…" : "Choose Key File…") {
                            importing = true
                        }
                        .disabled(!google.ready || google.importing || google.isAuthorizing || services.writes.authorizing)
                    }
                }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { google.importClient($0) }
            SetupGroup(title: "Canvas", footer: "A private link, kept in your Keychain. Eave only reads it and never changes Canvas.") {
                if canvas.connected {
                    SetupRow(symbol: "graduationcap.fill", tint: JColor.canvas, title: "Canvas", detail: canvas.host) {
                        SetupStatusLabel(status: canvas.refreshing ? .working("Syncing") : .on("Connected"))
                    }
                } else {
                    SetupRow(symbol: "graduationcap.fill", tint: JColor.canvas, title: "Calendar feed",
                             detail: canvas.connectMessage ?? "Canvas → Calendar → Calendar Feed") {
                        HStack(spacing: JSpace.s) {
                            SecureField("Calendar Feed URL", text: $feed, prompt: Text("Paste the Calendar Feed link"))
                                .textContentType(.URL)
                                .frame(width: 170)
                                .onSubmit(connectCanvas)
                            Button(canvas.connecting ? "Connecting…" : "Connect", action: connectCanvas)
                                .disabled(canvas.connecting || feed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }
            SetupGroup(title: "Apple Reminders", footer: "Through macOS, with no sign-in. Choose lists in Settings → Lists.") {
                SetupRow(symbol: "list.bullet.circle.fill", tint: JColor.reminders, title: "Reminders",
                         detail: reminders.message) {
                    HStack(spacing: JSpace.s) {
                        SetupStatusLabel(status: reminderStatus)
                        switch reminders.permission {
                        case .unrequested:
                            Button("Allow Access…", action: reminders.requestAccess).disabled(reminders.requesting)
                        case .denied, .restricted:
                            Button("Open System Settings…") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                        case .available:
                            EmptyView()
                        }
                    }
                }
            }
        }
    }

    private var googleFooter: String {
        google.hasBundledClient
            ? "One sign-in in your browser connects both, so Eave can show your tasks and events and check off or edit them. Your sign-in stays in this Mac’s Keychain."
            : "This copy of Eave was built without Google sign-in. The guide shows how to make your own free sign-in key with your Google account; then choose the file it gives you. Your sign-in stays in this Mac’s Keychain."
    }

    private var clientTitle: String {
        google.hasImportedClient ? "Your own sign-in key" : "Add your sign-in key"
    }

    private var oneClickDetail: String? {
        switch google.signIn {
        case .waitingForBrowser: return "Finish signing in in your browser. If Google shows an error, choose Try Again."
        case .finishing: return "Syncing Tasks and Calendar…"
        case .failed(let failure): return failure.message
        case .connected(_, let missing) where !missing.isEmpty && !google.allConnected:
            return "\(missing.map(\.title).joined(separator: " and ")) wasn’t allowed. Continue with Google again to add it."
        case .connected, .idle: return google.allConnected ? nil : "One approval connects both."
        }
    }

    private func googleRow(_ source: GoogleSource) -> some View {
        let status = google.status(source)
        let blocked = !google.hasClient || status.busy || google.isAuthorizing || google.importing || services.writes.authorizing
        return SetupRow(symbol: source == .tasks ? "checklist" : "calendar", tint: source == .tasks ? JColor.googleTasks : .red,
                        title: source.title, detail: status.email ?? status.message) {
            HStack(spacing: JSpace.s) {
                SetupStatusLabel(status: googleStatus(source, status))
                if google.isAuthorizing(source) {
                    if google.authorizing == source { Button("Cancel", action: google.cancelAuthorization) }
                } else if (!status.connected && !google.canConnectWithOneClick) || status.requiresConsent {
                    Button(status.requiresConsent ? "Reconnect…" : "Connect…") { google.connect(source) }
                        .disabled(blocked)
                        .accessibilityLabel("Connect \(source.title)")
                }
            }
        }
    }

    private func googleStatus(_ source: GoogleSource, _ status: GoogleConnections.Status) -> SetupStatus {
        if google.isAuthorizing(source) {
            return .working(google.signIn == .finishing ? "Syncing" : "Finish in your browser")
        }
        if status.busy { return .working("Syncing") }
        if status.requiresConsent { return .attention("Needs reconnecting") }
        if status.connected { return .on("Connected") }
        return .off(google.hasClient ? "Not connected" : "Add a sign-in key first")
    }

    private var reminderStatus: SetupStatus {
        if reminders.requesting { return .working("Asking…") }
        switch reminders.permission {
        case .available: return .on("Allowed")
        case .unrequested: return .off("Not allowed yet")
        case .denied: return .attention("Denied")
        case .restricted: return .attention("Restricted")
        }
    }

    private func connectCanvas() {
        let text = feed
        Task {
            if await canvas.connect(text) { feed = "" }
        }
    }
}
