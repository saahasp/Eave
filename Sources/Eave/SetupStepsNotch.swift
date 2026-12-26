import EaveDomain
import SwiftUI

// First-run setup (ADR 0027): Welcome, Appearance, the Notch, Modules and Live Activities. Each control binds the
// same storage as its Settings counterpart.

struct SetupWelcomeStep: View {
    let setup: SetupCoordinator
    let close: () -> Void
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.galleryOpaqueGlass) private var gallery

    var body: some View {
        VStack(spacing: 0) {
            SetupWelcomeArt()
                .frame(height: 300)
                .clipShape(.rect(cornerRadius: JRadius.section))
                .accessibilityHidden(true)
            VStack(spacing: JSpace.s) {
                Text("Welcome to Eave")
                    .font(JFont.display)
                    .accessibilityAddTraits(.isHeader)
                Text("Your notch becomes a home for focus, tasks, calendar and music. Let’s set it up the way you like. Every choice takes effect right away, and you can change it later in Settings.")
                    .font(JFont.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 440)
            }
            .padding(.top, 28)
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 12)
            VStack(spacing: JSpace.s) {
                Button {
                    setup.advance()
                } label: {
                    Text(setup.progress.completed.isEmpty ? "Get Started" : "Continue Setup").frame(minWidth: 160)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.extraLarge)
                .keyboardShortcut(.defaultAction)
                Button("Skip Setup") {
                    setup.skipSetup()
                    close()
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityHint("Closes setup. You can run it again from Settings or the menu bar.")
            }
            .opacity(appeared ? 1 : 0)
            .padding(.top, 28)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, SetupLayout.inset)
        .padding(.top, SetupLayout.top)
        .onAppear {
            guard !appeared else { return }
            withAnimation(reduceMotion || gallery ? nil : .spring(response: 0.6, dampingFraction: 0.85).delay(0.25)) { appeared = true }
        }
    }
}

// MARK: Appearance

struct SetupBasicsStep: View {
    let services: SetupServices
    @AppStorage("workspace.appearance") private var appearance: WorkspaceAppearance = .system

    var body: some View {
        let model = services.model
        SetupPage(step: .basics, title: "Make it yours",
                  subtitle: "Pick a look, choose what the menu bar shows and set the shortcut that opens the command bar from any app.") {
            SetupBasicsArt(appearance: appearance)
        } content: {
            SetupGroup {
                SetupRow(symbol: "circle.lefthalf.filled", tint: SetupStep.basics.tint, title: "Appearance",
                         detail: "System follows your Mac’s light or dark setting.") {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(WorkspaceAppearance.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 200)
                }
                SetupToggleRow(symbol: "menubar.rectangle", tint: .gray, title: "Show time left in the menu bar",
                               detail: "While a timer runs.", isOn: Binding(
                    get: { model.state.settings.showMenuBarTime },
                    set: { model.setSetting(\.showMenuBarTime, to: $0) }
                ))
                SetupRow(symbol: "command", tint: Color(nsColor: .systemPurple), title: "Command bar",
                         detail: "Search, add tasks and start timers from anywhere.") {
                    HStack(spacing: JSpace.s) {
                        Picker("Command bar shortcut", selection: Binding(get: { services.commandBar.shortcut },
                                                                          set: services.commandBar.setShortcut)) {
                            ForEach(CommandPanelController.Shortcut.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 112)
                        Button("Try It", action: services.commandBar.show)
                            .accessibilityLabel("Try the command bar")
                    }
                }
            }
            if let message = services.commandBar.registrationMessage {
                Label(message, systemImage: "exclamationmark.triangle").font(JFont.caption).foregroundStyle(JColor.attention)
            }
        }
    }
}

// MARK: The notch

struct SetupNotchStep: View {
    @Bindable var notch: NotchPreferences

    var body: some View {
        @Bindable var interaction = notch.interaction
        SetupPage(step: .notch, title: "Turn on the notch",
                  subtitle: "The notch grows into a small island with your timer, tasks and more. Try the preview: hover over it, or click to pin it open.") {
            SetupNotchPreview(notch: notch)
        } content: {
            SetupHeroToggle(symbol: "rectangle.topthird.inset.filled", tint: SetupStep.notch.tint, title: "Enable the notch",
                            detail: notch.enabled ? "On. Look at the top of your screen." : "Off. Eave still works from the menu bar and the Today window.",
                            isOn: $notch.enabled)
            SetupGroup(title: "Opening") {
                SetupToggleRow(symbol: "cursorarrow.motionlines", tint: .blue, title: "Open on hover",
                               detail: "Rest the pointer on the notch.", isOn: $notch.hover)
                SetupToggleRow(symbol: "eye", tint: .blue, title: "Peek before expanding",
                               detail: "A short preview first, then the full panel.", isOn: $interaction.peek)
                    .disabled(!notch.hover)
                SetupToggleRow(symbol: "cursorarrow.click", tint: .blue, title: "Expand and pin on click", isOn: $notch.click)
                SetupRow(symbol: "wind", tint: .teal, title: "Motion") {
                    Picker("Motion", selection: $interaction.spring) {
                        Text("Snappy").tag(NotchSpringPreset.snappy)
                        Text("Smooth").tag(NotchSpringPreset.smooth)
                        Text("Relaxed").tag(NotchSpringPreset.relaxed)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)
                    .disabled(!notch.animated)
                }
            }
            .disabled(!notch.enabled)
            SetupGroup(title: "Where it shows") {
                SetupToggleRow(symbol: "display", tint: .indigo, title: "External and unnotched displays",
                               detail: "A floating notch on screens without a camera housing.", isOn: $notch.external)
                SetupToggleRow(symbol: "arrow.up.left.and.arrow.down.right", tint: .indigo, title: "Full-screen Spaces",
                               isOn: $notch.fullScreen)
                SetupToggleRow(symbol: "sparkle", tint: .indigo, title: "Only while something is happening",
                               detail: "Hide the closed notch unless a timer or another activity is running.",
                               isOn: $interaction.onlyWithActivity)
            }
            .disabled(!notch.enabled)
        }
    }
}

/// A mini island that behaves like the real one with the current settings: hover opens it, a click pins it.
private struct SetupNotchPreview: View {
    let notch: NotchPreferences
    @State private var hovering = false
    @State private var pinned = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let open = notch.enabled && (pinned || (hovering && notch.hover))
        SetupScreen(tint: SetupStep.notch.tint) {
            SetupIsland(expanded: open, open: CGSize(width: 340, height: 108), animation: animation) { expanded in
                if expanded {
                    SetupOpenIsland().transition(.opacity)
                } else {
                    SetupIslandEars {
                        Image(systemName: "timer").foregroundStyle(JColor.focus)
                    } trailing: {
                        Text(pinned ? "Pinned" : "18:24").monospacedDigit()
                    }
                    .transition(.opacity)
                }
            }
            .opacity(notch.enabled ? 1 : 0.35)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture { if notch.enabled && notch.click { pinned.toggle() } }
        }
        .overlay(alignment: .bottom) {
            Text(notch.enabled ? (open ? (pinned ? "Pinned open. Click again to close." : "Hovering") : "Hover or click the island")
                               : "Turn on the notch to try it")
                .font(JFont.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(.black.opacity(0.35), in: Capsule())
                .padding(.bottom, 10)
                .contentTransition(.opacity)
        }
        .onChange(of: notch.enabled) { if !notch.enabled { pinned = false } }
    }

    /// The preview follows the chosen spring and speed, or doesn't animate when Motion is off.
    private var animation: Animation? {
        guard notch.animated, !reduceMotion else { return reduceMotion ? .easeInOut(duration: 0.2) : nil }
        let response: Double = switch notch.interaction.spring {
        case .snappy: 0.28
        case .smooth: 0.38
        case .relaxed: 0.55
        }
        return .spring(response: response / max(0.5, notch.interaction.speed), dampingFraction: 0.8)
    }
}

// MARK: Modules

struct SetupModulesStep: View {
    @Bindable var notch: NotchPreferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SetupPage(step: .modules, title: "Choose your modules",
                  subtitle: "Each module is a page in the open notch. Turn on the ones you want and drag them into order.",
                  scrolls: false) {
            SetupModulesArt(modules: notch.modules)
        } content: {
            List {
                ForEach(notch.order) { module in
                    SetupModuleRow(notch: notch, module: module)
                }
                .onMove { from, to in
                    withAnimation(SetupMotion.step(reduceMotion: reduceMotion)) { notch.order.move(fromOffsets: from, toOffset: to) }
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: false))
            .scrollContentBackground(.hidden)
            .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: JRadius.row + 2))
            .clipShape(.rect(cornerRadius: JRadius.row + 2))
            .frame(maxHeight: .infinity)
            .accessibilityLabel("Notch modules")
            HStack {
                Text("\(notch.modules.count) of \(notch.order.count) shown · ⌘1 to ⌘9 follow this order")
                    .font(JFont.caption).foregroundStyle(.secondary)
                Spacer()
                Picker("Music player", selection: $notch.player) {
                    Text("Automatic").tag(nil as NotchPlayer?)
                    ForEach(NotchPlayer.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }
                .fixedSize()
            }
        }
    }
}

private struct SetupModuleRow: View {
    let notch: NotchPreferences
    let module: NotchModule
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shown = !notch.hidden.contains(module)
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
            SetupTile(symbol: module.icon, tint: shown ? SetupStep.modules.tint : .gray, size: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(module.rawValue)
                Text(module.setupDetail).font(JFont.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            move(-1)
            move(1)
            Toggle(module.rawValue, isOn: Binding(get: { shown }, set: { on in
                withAnimation(SetupMotion.step(reduceMotion: reduceMotion)) {
                    if on { notch.hidden.remove(module) } else { notch.hidden.insert(module) }
                }
            }))
            .labelsHidden()
            .toggleStyle(.eaveSwitch)
            .controlSize(.small)
        }
        .padding(.vertical, 2)
    }

    private func move(_ direction: Int) -> some View {
        let index = notch.order.firstIndex(of: module) ?? 0
        let target = index + direction
        return Button {
            withAnimation(SetupMotion.step(reduceMotion: reduceMotion)) { notch.order.swapAt(index, target) }
        } label: {
            Image(systemName: direction < 0 ? "chevron.up" : "chevron.down")
        }
        .buttonStyle(.borderless)
        .disabled(!notch.order.indices.contains(target))
        .accessibilityLabel("Move \(module.rawValue) \(direction < 0 ? "up" : "down")")
    }
}

extension NotchModule {
    /// One line for the setup module list.
    var setupDetail: String {
        switch self {
        case .focus: "Timer, Pomodoro, stopwatch and keep awake"
        case .tasks: "What’s due, with quick capture"
        case .calendar: "Today’s schedule, Join links and weather"
        case .countdowns: "Days until the dates you care about"
        case .music: "Apple Music or Spotify controls"
        case .camera: "A mirror before your next call"
        case .shelf: "Drop files to keep them handy"
        case .clipboard: "Recent copies, opt-in"
        case .notes: "Quick notes that save as you type"
        case .system: "CPU, memory, network and battery"
        case .agents: "Claude Code and other agent runs"
        }
    }
}

// MARK: Live activities

struct SetupActivitiesStep: View {
    @Bindable var notch: NotchPreferences

    var body: some View {
        @Bindable var activity = notch.activity
        @Bindable var peeks = notch.activity.peeks
        SetupPage(step: .activities, title: "Live activities and peeks",
                  subtitle: "The closed notch shows what’s happening now and widens briefly when something changes.") {
            SetupActivitiesArt()
        } content: {
            SetupGroup(title: "Live activities") {
                SetupRow(symbol: "video.fill", tint: .green, title: "Count down to meetings") {
                    HStack(spacing: JSpace.s) {
                        Picker("Meeting countdown starts", selection: $activity.meetingLead) {
                            ForEach(NotchMeetingCountdown.leadChoices, id: \.self) { Text("\($0) min before").tag($0) }
                        }
                        .labelsHidden()
                        .disabled(!activity.meetingCountdown)
                        Toggle("Count down to meetings", isOn: $activity.meetingCountdown)
                            .labelsHidden().toggleStyle(.eaveSwitch).controlSize(.small)
                    }
                }
                SetupToggleRow(symbol: "battery.25percent", tint: .red, title: "Low battery alerts",
                               detail: "At 20% and 10%, with the time left.", isOn: $activity.batteryLow)
                SetupToggleRow(symbol: "powerplug.fill", tint: .green, title: "Flash when plugging in or unplugging",
                               isOn: $activity.batteryCharging)
                SetupToggleRow(symbol: "percent", tint: .green, title: "Battery percentage",
                               detail: "Hover over it for the time left or to full.", isOn: $activity.batteryPercent)
                SetupToggleRow(symbol: "mic.fill", tint: .orange, title: "Camera or microphone in use",
                               detail: "When another app uses them. Eave never opens them.", isOn: $activity.devicesInUse)
                SetupToggleRow(symbol: "moon.fill", tint: .indigo, title: "A moon while a Focus is on",
                               detail: "Add the Eave filter in System Settings → Focus.", isOn: $activity.focusMode)
            }
            SetupGroup(title: "On the closed notch") {
                SetupToggleRow(symbol: "timer", tint: JColor.focus, title: "Remaining timer time", isOn: $notch.compactTimer)
                SetupToggleRow(symbol: "calendar", tint: .red, title: "Your next calendar event", isOn: $notch.compactCalendar)
                SetupToggleRow(symbol: "exclamationmark.circle", tint: .orange, title: "Deadlines due within 24 hours",
                               isOn: $notch.compactDeadlines)
            }
            SetupGroup(title: "Peeks") {
                SetupToggleRow(symbol: "rectangle.expand.horizontal", tint: SetupStep.activities.tint, title: "Show peeks",
                               detail: "Finished tasks, meetings starting, track changes and more.", isOn: $peeks.enabled)
            }
        }
    }
}
