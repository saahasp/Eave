import AppKit
import EaveDomain
import EavePlatform
import SwiftUI

// First-run setup (ADR 0027): Music and weather, Shelf and clipboard, Privacy and agents, and All Set.

/// Shows or hides one notch module, the same storage as Settings → Notch → Modules.
@MainActor
private func moduleBinding(_ notch: NotchPreferences, _ module: NotchModule) -> Binding<Bool> {
    Binding(get: { !notch.hidden.contains(module) }, set: { on in
        if on { notch.hidden.remove(module) } else { notch.hidden.insert(module) }
    })
}

// MARK: Music, camera and weather

struct SetupMediaStep: View {
    @Bindable var notch: NotchPreferences

    private var controller: NotchController? { notch.controller }

    var body: some View {
        @Bindable var media = notch.mediaSystem
        SetupPage(step: .media, title: "Music, camera and weather",
                  subtitle: "Control what’s playing, check yourself before a call and see the forecast beside today’s schedule.") {
            SetupMediaArt(weather: notch.calendar.weather)
        } content: {
            SetupGroup(title: "Music", footer: "The first time the Music module reads your player, macOS asks whether Eave may control it.") {
                SetupToggleRow(symbol: "music.note", tint: .pink, title: "Music module", isOn: moduleBinding(notch, .music))
                SetupRow(symbol: "hifispeaker.fill", tint: .pink, title: "Preferred player") {
                    Picker("Preferred player", selection: $notch.player) {
                        Text("Automatic").tag(nil as NotchPlayer?)
                        ForEach(NotchPlayer.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                    }
                    .labelsHidden()
                    .frame(width: 130)
                }
                SetupToggleRow(symbol: "waveform", tint: .pink, title: "Show what’s playing on the closed notch",
                               isOn: $media.nowPlaying)
                SetupRow(symbol: "link", tint: .pink, title: "Connect your player",
                         detail: connectDetail) {
                    Button("Open Music") {
                        notch.hidden.remove(.music)
                        controller?.show(module: .music)
                    }
                    .disabled(!notch.enabled || controller == nil)
                    .accessibilityLabel("Open the Music module in the notch")
                }
            }
            SetupGroup(title: "Camera", footer: "macOS asks for camera access the first time you open the Camera module, never before.") {
                SetupToggleRow(symbol: "camera.fill", tint: .green, title: "Camera module",
                               detail: "A private mirror. Nothing is recorded or saved.", isOn: moduleBinding(notch, .camera))
            }
            SetupGroup(title: "Weather", footer: "Uses your approximate location, rounded to about 1 km, and asks the free Open-Meteo service for a forecast at most once an hour. macOS asks for location When In Use when you turn this on.") {
                SetupToggleRow(symbol: "sun.max.fill", tint: .yellow, title: "Show weather beside today’s schedule",
                               detail: weatherDetail, isOn: Binding(get: { notch.calendar.weather }, set: { on in
                    if let weather = controller?.weather { weather.setEnabled(on) } else { notch.calendar.weather = on }
                }))
            }
        }
    }

    private var connectDetail: String {
        guard notch.enabled else { return "Turn on the notch first." }
        if let message = controller?.music.message { return message }
        return controller?.music.connected == true ? "Connected." : "Opens the Music module, where you can connect."
    }

    private var weatherDetail: String? {
        switch controller?.weather.status {
        case .needsPermission?: "Waiting for location access."
        case .denied?: "Location is off for Eave in System Settings → Privacy & Security."
        case .failed?: "The forecast couldn’t load. Eave tries again later."
        case .ready?: "Showing in the Calendar module."
        default: nil
        }
    }
}

// MARK: Shelf, clipboard and notes

struct SetupShelfStep: View {
    @Bindable var notch: NotchPreferences
    @State private var confirmingClipboard = false

    private var history: ClipboardHistory? { notch.controller?.clipboard }

    var body: some View {
        @Bindable var shelf = notch.shelf
        @Bindable var clipboard = notch.clipboard
        SetupPage(step: .shelf, title: "Shelf, clipboard and notes",
                  subtitle: "Drop files on the notch to keep them close, find something you copied earlier, or jot a quick note.") {
            SetupShelfArt()
        } content: {
            SetupGroup(title: "Shelf", footer: "Drag files onto the notch to open the shelf. It keeps its own copies in a folder that isn’t backed up.") {
                SetupToggleRow(symbol: "tray.fill", tint: .teal, title: "Shelf module", isOn: moduleBinding(notch, .shelf))
                SetupRow(symbol: "clock.arrow.circlepath", tint: .teal, title: "Keep unpinned items for") {
                    Picker("Keep unpinned items for", selection: $shelf.retention) {
                        ForEach(ShelfRetention.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 110)
                    .onChange(of: shelf.retention) { notch.controller?.shelf.cleanUp() }
                }
                SetupToggleRow(symbol: "arrow.up.right.square", tint: .teal, title: "Remove items after dragging them out",
                               isOn: $shelf.removeAfterDragOut)
            }
            SetupGroup(title: "Clipboard history", footer: "Off unless you turn it on. Passwords and anything apps mark as private are never kept, and history never leaves this Mac.") {
                SetupToggleRow(symbol: "doc.on.clipboard.fill", tint: .blue, title: "Keep clipboard history",
                               detail: "Also shows the Clipboard module.", isOn: Binding(get: { clipboard.enabled }, set: { on in
                    if on { confirmingClipboard = true } else { clipboard.enabled = false }
                }))
                if clipboard.enabled, case .needsAccess(let behavior)? = history?.status {
                    SetupRow(symbol: "hand.raised.fill", tint: JColor.attention, title: "Allow paste access",
                             detail: "System Settings → Privacy & Security → Paste from Other Apps → Allow.") {
                        HStack(spacing: JSpace.s) {
                            if behavior == .default, history?.askedForAccess == false {
                                Button("Ask macOS") { history?.askForAccess() }
                            }
                            Button("Open Settings…") { history?.openPrivacySettings() }
                        }
                    }
                }
            }
            SetupGroup(title: "Notes") {
                SetupToggleRow(symbol: "note.text", tint: .yellow, title: "Notes module",
                               detail: "Saved on this Mac as you type. Send any note to Google Tasks.", isOn: moduleBinding(notch, .notes))
            }
        }
        .onAppear { history?.refreshAccess() }
        .alert("Turn on clipboard history?", isPresented: $confirmingClipboard) {
            Button("Turn On") {
                clipboard.enabled = true
                notch.hidden.remove(.clipboard)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ClipboardCopy.explanation(clipboard.retention) + "\n\n" + ClipboardCopy.access)
        }
    }
}

// MARK: Privacy and agents

struct SetupPrivacyStep: View {
    @Bindable var notch: NotchPreferences
    @State private var changingLock = false

    private var controller: NotchController? { notch.controller }

    var body: some View {
        @Bindable var privacy = notch.privacy
        @Bindable var agents = notch.agents
        SetupPage(step: .privacy, title: "Privacy and agents",
                  subtitle: "Keep the notch discreet while you share your screen, and follow coding agents as they work.") {
            SetupPrivacyArt(touchID: privacy.requireUnlock)
        } content: {
            SetupGroup(title: "Privacy") {
                SetupToggleRow(symbol: "rectangle.on.rectangle.slash", tint: .green, title: "Hide details while sharing",
                               detail: "Turns on by itself while the screen is mirrored or Zoom, Webex or Teams shares it.",
                               isOn: $privacy.automatic)
                SetupToggleRow(symbol: "camera.metering.none", tint: .green, title: "Hide the notch from screenshots",
                               detail: "Also from screen recordings.", isOn: $privacy.hideFromCapture)
                SetupToggleRow(symbol: "touchid", tint: .pink, title: "Require Touch ID for Clipboard and Notes",
                               detail: "Turning it off later asks for Touch ID first.", isOn: Binding(get: { privacy.requireUnlock }, set: { on in
                    guard let unlock = controller?.privacy.unlock else {
                        if on { privacy.requireUnlock = true }
                        return
                    }
                    changingLock = true
                    Task {
                        await unlock.setRequired(on)
                        changingLock = false
                    }
                }))
                .disabled(changingLock)
            }
            SetupGroup(title: "Agents", footer: ClaudeUsageCopy.explanation) {
                SetupToggleRow(symbol: "sparkles", tint: .purple, title: "Agents module",
                               detail: "Claude Code hooks and scripts report runs through eave:// links.",
                               isOn: moduleBinding(notch, .agents))
                SetupToggleRow(symbol: "rectangle.topthird.inset.filled", tint: .purple, title: "Show agent runs on the closed notch",
                               isOn: $agents.showsInTab)
                SetupRow(symbol: "chart.bar.fill", tint: .orange, title: "Claude Code usage",
                         detail: agents.claudeUsage ? (agents.claudeUsageFolder == nil ? "Choose your .claude folder." : "Folder chosen.") : "Off") {
                    HStack(spacing: JSpace.s) {
                        if agents.claudeUsage {
                            Button(agents.claudeUsageFolder == nil ? "Choose…" : "Change…") { controller?.agents.usage.chooseFolder() }
                                .disabled(controller == nil)
                        }
                        Toggle("Claude Code usage", isOn: Binding(get: { agents.claudeUsage }, set: { on in
                            agents.claudeUsage = on
                            if on, agents.claudeUsageFolder == nil { controller?.agents.usage.chooseFolder() }
                        }))
                        .labelsHidden().toggleStyle(.eaveSwitch).controlSize(.small)
                    }
                }
            }
        }
    }
}

// MARK: All set

struct SetupFinishStep: View {
    let setup: SetupCoordinator
    let services: SetupServices
    let close: () -> Void
    @AppStorage("workspace.appearance") private var appearance: WorkspaceAppearance = .system
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.galleryOpaqueGlass) private var gallery
    @State private var revealed = 0

    var body: some View {
        let items = SetupSummary.items(facts, progress: setup.progress)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                SetupFinishArt()
                    .frame(height: SetupLayout.illustrationHeight)
                    .clipShape(.rect(cornerRadius: JRadius.section))
                    .accessibilityHidden(true)
                HStack(alignment: .firstTextBaseline) {
                    Text("You’re all set").font(JFont.title).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text("Change anything later in Settings.").font(JFont.caption).foregroundStyle(.secondary)
                }
                .padding(.top, JSpace.m)
                .padding(.bottom, JSpace.s)
                SetupGroup {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        summaryRow(item)
                            .opacity(index < revealed ? 1 : 0)
                            .offset(x: index < revealed ? 0 : 12)
                    }
                }
            }
            .padding(.horizontal, SetupLayout.inset)
            .padding(.top, SetupLayout.top)
            .frame(maxHeight: .infinity, alignment: .top)
            // The same footer as the other steps (SetupFooter), with the finishing actions.
            HStack(spacing: JSpace.s) {
                Button(action: setup.back) {
                    Label("Back", systemImage: "chevron.left")
                }
                .keyboardShortcut("[", modifiers: .command)
                .help("Back (⌘[)")
                Spacer()
                Button("Open Settings") {
                    openSettings()
                    NSApp.activate()
                }
                Button(action: start) {
                    Text("Start Using Eave").frame(minWidth: 72)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            .padding(.horizontal, SetupLayout.inset)
            .padding(.vertical, JSpace.m)
            .overlay(alignment: .top) { Divider().opacity(0.6) }
        }
        .onAppear { cascade(count: items.count) }
    }

    private func summaryRow(_ item: SetupSummaryItem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol(item.tone))
                .foregroundStyle(color(item.tone))
                .font(.system(size: 14))
                .frame(width: 20)
                .symbolEffect(.bounce, value: revealed > item.step.index)
                .accessibilityHidden(true)
            Text(item.step.title).font(JFont.body.weight(.medium)).frame(width: 128, alignment: .leading)
            Text(item.value).font(JFont.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Change") { setup.go(to: item.step) }
                .buttonStyle(.link)
                .font(JFont.caption)
                .accessibilityLabel("Change \(item.step.title)")
        }
        .padding(.horizontal, 10)
        .frame(height: 27)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.step.title): \(item.value)")
    }

    private func cascade(count: Int) {
        guard revealed == 0 else { return }
        guard !reduceMotion, !gallery else {
            revealed = count
            return
        }
        Task { @MainActor in
            for index in 1...count {
                try? await Task.sleep(for: .milliseconds(60))
                withAnimation(.spring(response: 0.34, dampingFraction: 0.9)) { revealed = index }
            }
        }
    }

    /// Closes setup, opens Today and briefly opens the notch to show it working.
    private func start() {
        setup.finish()
        close()
        openWindow(id: "today")
        NSApp.activate()
        guard services.notch.enabled, let controller = services.notch.controller,
              let module = services.notch.modules.first else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            guard controller.show(module: module) else { return }
            try? await Task.sleep(for: .seconds(2.4))
            controller.close()
        }
    }

    private var facts: SetupFacts {
        let notch = services.notch
        let activity = notch.activity
        let nudges = services.model.state.effectiveNudges
        var facts = SetupFacts()
        facts.appearance = appearance.rawValue
        facts.commandShortcut = services.commandBar.shortcut.title
        facts.notchEnabled = notch.enabled
        facts.visibleModules = notch.modules.map(\.rawValue)
        facts.peeks = activity.peeks.enabled
        facts.liveActivities = [activity.meetingCountdown, activity.batteryLow, activity.batteryCharging,
                                activity.devicesInUse, activity.focusMode].filter { $0 }.count
        facts.focusMinutes = services.model.state.settings.focusMinutes
        facts.pomodoroRounds = services.model.state.settings.rounds
        facts.notifications = switch services.nudges.authorization {
        case .authorized?, .provisional?: .allowed
        case .denied?: .denied
        default: .notAsked
        }
        facts.nudges = [nudges.headsUp, nudges.finalReminder, nudges.morningSummary, nudges.studyGapNotification]
            .filter { $0 }.count
        facts.googleTasks = services.google.status(.tasks).connected
        facts.googleCalendar = services.google.status(.calendar).connected
        facts.canvas = services.canvas.connected
        facts.reminders = switch services.reminders.permission {
        case .available: .allowed
        case .denied, .restricted: .denied
        case .unrequested: .notAsked
        }
        facts.weather = notch.calendar.weather
        facts.musicPlayer = notch.player?.rawValue ?? "Automatic"
        facts.clipboard = notch.clipboard.enabled
        facts.shelfRetention = notch.shelf.retention.title
        facts.hideFromCapture = notch.privacy.hideFromCapture
        facts.touchID = notch.privacy.requireUnlock
        facts.claudeUsage = notch.agents.claudeUsage
        return facts
    }

    private func symbol(_ tone: SetupSummaryItem.Tone) -> String {
        switch tone {
        case .on: "checkmark.circle.fill"
        case .off: "circle"
        case .attention: "exclamationmark.triangle.fill"
        case .skipped: "arrow.uturn.forward.circle"
        }
    }

    private func color(_ tone: SetupSummaryItem.Tone) -> Color {
        switch tone {
        case .on: JColor.complete
        case .off, .skipped: .secondary
        case .attention: JColor.attention
        }
    }
}
