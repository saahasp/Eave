import AppIntents
import AppKit
import EaveDomain

// Shortcuts, Spotlight and Siri actions (ADR 0013). Every timer action calls the same ProductivityModel methods as
// the menu bar, notch and dashboard, so it commits through the one serialized applyChange path. Intents read only
// state that is already loaded and never reach the network. Nothing here logs titles or account data.

// MARK: Live context

/// The single live model and connections, registered once by `ProductivityApp.init`.
@MainActor
final class IntentContext {
    private(set) static var shared: IntentContext?

    let model: ProductivityModel
    let google: GoogleConnections
    let writes: GoogleWrites
    let canvas: CanvasConnection

    /// Set by the Today window once it appears. A page requested earlier waits here until then.
    var openWorkspace: ((WorkspacePage, FocusTaskLink?) -> Void)? {
        didSet {
            guard let openWorkspace, let page = pendingPage else { return }
            pendingPage = nil
            openWorkspace(page, nil)
        }
    }

    private var pendingPage: WorkspacePage?

    private init(model: ProductivityModel, google: GoogleConnections, writes: GoogleWrites, canvas: CanvasConnection) {
        self.model = model
        self.google = google
        self.writes = writes
        self.canvas = canvas
    }

    static func install(model: ProductivityModel, google: GoogleConnections, writes: GoogleWrites,
                        canvas: CanvasConnection) {
        let context = IntentContext(model: model, google: google, writes: writes, canvas: canvas)
        shared = context
    }

    /// The registered context, waiting briefly while a launch triggered by the intent finishes opening local state.
    static func current(requireState: Bool = true, timeout: Duration = .seconds(5)) async throws -> IntentContext {
        let deadline = ContinuousClock.now + timeout
        while true {
            if let context = shared, !requireState || context.model.hasRestoredLocalState { return context }
            if let context = shared, context.model.storageError != nil { throw IntentFailure.storage }
            guard ContinuousClock.now < deadline else { throw IntentFailure.notReady }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Wait for queued model changes to commit, then check that the change was saved and took effect.
    func commit(_ expectation: (ProductivitySnapshot) -> Bool) async throws {
        await model.finishPendingWork()
        if model.storageError != nil { throw IntentFailure.storage }
        guard expectation(model.state) else { throw IntentFailure.unchanged }
    }

    /// Give saved Google and Canvas data a moment to load after a cold launch.
    func awaitConnections(timeout: Duration = .seconds(3)) async {
        let deadline = ContinuousClock.now + timeout
        while !(google.ready && canvas.restored), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    func open(_ page: WorkspacePage) {
        if let openWorkspace {
            openWorkspace(page, nil)
        } else {
            pendingPage = page
            NSApp.activate()
        }
    }

    var timerActive: Bool { model.state.timer.phase == .running || model.state.timer.phase == .paused }
}

enum IntentFailure: Error, CustomLocalizedStringResourceConvertible {
    case notReady, storage, unchanged, invalidMinutes

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notReady: LocalizedStringResource(stringLiteral: IntentSpeech.notReady)
        case .storage: LocalizedStringResource(stringLiteral: IntentSpeech.storageUnavailable)
        case .unchanged: "The timer changed before Eave could finish. Check the timer and try again."
        case .invalidMinutes: "Choose between 1 and 180 minutes."
        }
    }
}

private func spoken(_ text: String) -> IntentDialog { IntentDialog(LocalizedStringResource(stringLiteral: text)) }

// MARK: Timer

struct StartFocusIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Focus"
    static let description = IntentDescription("Starts a Eave focus timer. Leave Minutes empty to use your focus length.")
    static let supportedModes: IntentModes = .background

    // Literal bounds for metadata extraction; they match FocusSettings.minutesRange, which perform rechecks.
    @Parameter(title: "Minutes", inclusiveRange: (1, 180))
    var minutes: Int?

    static var parameterSummary: some ParameterSummary { Summary("Start a focus timer for \(\.$minutes) minutes") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let context = try await IntentContext.current()
        guard context.model.canStartFocus else { return .result(dialog: spoken(IntentSpeech.alreadyRunning)) }
        if let minutes {
            guard FocusSettings.minutesRange.contains(minutes) else { throw IntentFailure.invalidMinutes }
            context.model.startFocus(minutes: minutes)
        } else {
            context.model.startFocus()
        }
        try await context.commit { $0.timer.phase == .running }
        return .result(dialog: spoken(IntentSpeech.started(.focus, seconds: Double(context.model.remainingSeconds))))
    }
}

struct StartPomodoroIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Pomodoro"
    static let description = IntentDescription("Starts a Eave Pomodoro cycle with your Pomodoro settings.")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let context = try await IntentContext.current()
        guard context.model.canStartFocus else { return .result(dialog: spoken(IntentSpeech.alreadyRunning)) }
        context.model.startPomodoro()
        try await context.commit { $0.timer.phase == .running && $0.timer.mode == .pomodoro }
        return .result(dialog: spoken(IntentSpeech.started(.pomodoro, seconds: Double(context.model.remainingSeconds))))
    }
}

struct TogglePauseFocusIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause or Resume Focus"
    static let description = IntentDescription("Pauses the running Eave timer, or resumes it when paused.")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let context = try await IntentContext.current()
        switch context.model.state.timer.phase {
        case .running:
            context.model.pause()
            try await context.commit { $0.timer.phase != .running }
        case .paused:
            context.model.resume()
            try await context.commit { $0.timer.phase == .running }
        case .idle, .completed:
            return .result(dialog: spoken(IntentSpeech.nothingRunning))
        }
        let remaining = Double(context.model.remainingSeconds)
        let text = switch context.model.state.timer.phase {
        case .paused: IntentSpeech.paused(remaining: remaining)
        case .running: IntentSpeech.resumed(remaining: remaining)
        // The interval ended at the moment it was paused.
        case .idle, .completed: IntentSpeech.nothingRunning
        }
        return .result(dialog: spoken(text))
    }
}

struct StopFocusIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Focus"
    static let description = IntentDescription("Stops the Eave timer, like Stop in the menu bar.")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let context = try await IntentContext.current()
        guard context.timerActive else { return .result(dialog: spoken(IntentSpeech.nothingRunning)) }
        context.model.reset()
        try await context.commit { $0.timer.phase == .idle }
        return .result(dialog: spoken(IntentSpeech.stopped))
    }
}

struct AddFiveMinutesIntent: AppIntent {
    static let title: LocalizedStringResource = "Add 5 Minutes to Focus"
    static let description = IntentDescription("Adds five minutes to the running or paused Eave timer.")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let context = try await IntentContext.current()
        guard context.timerActive else { return .result(dialog: spoken(IntentSpeech.nothingRunning)) }
        guard context.model.canExtendFocus else { return .result(dialog: spoken(IntentSpeech.extendUnavailable)) }
        let before = context.model.remainingSeconds
        let session = context.model.state.timer.sessionID
        context.model.extendFocus(by: 5)
        try await context.commit { $0.timer.sessionID == session }
        let after = context.model.remainingSeconds
        guard after > before else { throw IntentFailure.unchanged }
        // The 180-minute cap can add less than five minutes, so report what was actually added.
        let added = max(1, Int((Double(after - before) / 60).rounded()))
        return .result(dialog: spoken(IntentSpeech.extended(minutes: min(added, 5), remaining: Double(after))))
    }
}

// MARK: Read-only answers

struct NextDeadlineIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Deadline"
    static let description = IntentDescription("Tells you the next open Google Tasks or Canvas deadline and when it is due.")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let context = try await IntentContext.current()
        await context.awaitConnections()
        let now = Date.now
        let calendar = Calendar.autoupdatingCurrent
        let entries = OpenWork.entries(google: context.google, writes: context.writes, canvas: context.canvas,
                                       preferences: context.model.state.effectiveCanvas, now: now, calendar: calendar,
                                       logged: context.model.focusLogged)
        let next = UpNext.rank(entries.map(\.candidate), zone: calendar.timeZone, now: now).first
        let connected = context.google.status(.tasks).connected || context.canvas.connectionID != nil
        let text = next == nil && !connected ? IntentSpeech.noSources
            : IntentSpeech.nextDeadline(next, now: now, calendar: calendar)
        return .result(value: text, dialog: spoken(text))
    }
}

struct TodaysFocusIntent: AppIntent {
    static let title: LocalizedStringResource = "Today’s Focus"
    static let description = IntentDescription("Tells you how long you have focused today in Eave.")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let context = try await IntentContext.current()
        context.model.refreshFocusToday()
        await context.model.finishPendingWork()
        let timer = context.model.state.timer
        let text = IntentSpeech.focusToday(context.model.focusToday,
                                           sessionInProgress: context.timerActive && timer.interval == .focus)
        return .result(value: text, dialog: spoken(text))
    }
}

// MARK: Navigation

struct OpenTodayIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Today"
    static let description = IntentDescription("Opens Eave to Today.")
    static let supportedModes: IntentModes = .foreground

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IntentContext.current(requireState: false).open(.today)
        return .result()
    }
}

struct OpenCalendarIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Calendar"
    static let description = IntentDescription("Opens Eave to Calendar.")
    static let supportedModes: IntentModes = .foreground

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IntentContext.current(requireState: false).open(.calendar)
        return .result()
    }
}

// MARK: App Shortcuts

struct EaveShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartFocusIntent(), phrases: [
            "Start focus in \(.applicationName)",
            "Start a focus timer in \(.applicationName)",
            "Focus with \(.applicationName)",
        ], shortTitle: "Start Focus", systemImageName: "timer")
        AppShortcut(intent: StartPomodoroIntent(), phrases: [
            "Start a Pomodoro in \(.applicationName)",
            "Start Pomodoro in \(.applicationName)",
        ], shortTitle: "Start Pomodoro", systemImageName: "repeat.circle")
        AppShortcut(intent: TogglePauseFocusIntent(), phrases: [
            "Pause focus in \(.applicationName)",
            "Resume focus in \(.applicationName)",
            "Pause \(.applicationName) timer",
        ], shortTitle: "Pause or Resume", systemImageName: "playpause")
        AppShortcut(intent: StopFocusIntent(), phrases: [
            "Stop focus in \(.applicationName)",
            "Stop the \(.applicationName) timer",
        ], shortTitle: "Stop Focus", systemImageName: "stop.circle")
        AppShortcut(intent: AddFiveMinutesIntent(), phrases: [
            "Add five minutes in \(.applicationName)",
            "Add 5 minutes to \(.applicationName) focus",
        ], shortTitle: "Add 5 Minutes", systemImageName: "goforward.5")
        AppShortcut(intent: NextDeadlineIntent(), phrases: [
            "What’s my next deadline in \(.applicationName)",
            "Next deadline in \(.applicationName)",
            "What’s due next in \(.applicationName)",
        ], shortTitle: "Next Deadline", systemImageName: "calendar.badge.clock")
        AppShortcut(intent: TodaysFocusIntent(), phrases: [
            "How long have I focused today in \(.applicationName)",
            "Today’s focus in \(.applicationName)",
        ], shortTitle: "Today’s Focus", systemImageName: "chart.bar.fill")
        AppShortcut(intent: OpenTodayIntent(), phrases: [
            "Open Today in \(.applicationName)",
            "Show my day in \(.applicationName)",
        ], shortTitle: "Open Today", systemImageName: "sun.max")
        AppShortcut(intent: OpenCalendarIntent(), phrases: [
            "Open Calendar in \(.applicationName)",
            "Show my calendar in \(.applicationName)",
        ], shortTitle: "Open Calendar", systemImageName: "calendar")
    }

    static let shortcutTileColor: ShortcutTileColor = .blue
}
