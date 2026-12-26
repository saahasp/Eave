import AppKit
import EaveDomain
import EavePlatform
import SwiftUI
import UserNotifications

@MainActor
struct ProductivityApp: App {
    private let model = ProductivityModel()
    private let google: GoogleConnections
    private let writes: GoogleWrites
    private let reminders: AppleReminders
    private let canvas = CanvasConnection()
    private let nudges: NudgeCoordinator
    private let notchSettings = NotchPreferences()
    private let commandBar = CommandPanelController()
    private let setup = SetupCoordinator()
    /// The guided on-screen tour (ADR 0030): setup's "Show me around", Help → Take the Tour and the menu bar extra.
    private let tour: GuidedTourController
    @AppStorage("workspace.appearance") private var appearance: WorkspaceAppearance = .system
    @State private var requestedPage: WorkspacePage?
    @State private var requestedTask: FocusTaskLink?
    @NSApplicationDelegateAdaptor(ProductivityAppDelegate.self) private var delegate

    var body: some Scene {
        let pageRequest = $requestedPage
        let taskRequest = $requestedTask
        Window("Today", id: "today") {
            ProductivityWorkspace(model: model, google: google, writes: writes, reminders: reminders, canvas: canvas,
                                  showCommands: commandBar.show, requestedPage: $requestedPage, requestedTask: $requestedTask)
                .background(WorkspaceWindowLink(notch: delegate.notch, nudges: nudges, commands: commandBar,
                                                model: model, google: google, writes: writes, reminders: reminders) { page, task in
                    if let task { taskRequest.wrappedValue = task } else { pageRequest.wrappedValue = page }
                })
                .preferredColorScheme(appearance.colorScheme)
                .environment(setup)
                .environment(tour)
                .frame(minWidth: 560, minHeight: 460)
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { event in
                    guard model.hasRestoredLocalState,
                          let window = event.object as? NSWindow, window.isVisible else { return }
                    delegate.markVisible()
                }
                .onChange(of: model.hasRestoredLocalState, initial: true) { _, restored in
                    if restored { delegate.markVisible() }
                }
        }
        .defaultSize(width: 960, height: 670)
        .commands {
            WorkspaceCommands(commandBar: commandBar) { requestedPage = $0 }
            CommandGroup(after: .help) {
                Button("Take the Tour") { tour.start() }
            }
            CalendarViewCommands()
            CommandMenu("Focus") {
                Button("Start Focus") { model.startFocus() }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(model.state.timer.phase == .running || model.state.timer.phase == .paused)
                Button("Start Pomodoro") { model.startPomodoro() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    .disabled(model.state.timer.phase == .running || model.state.timer.phase == .paused)
                Button(model.state.timer.phase == .paused ? "Resume Timer" : "Pause Timer") {
                    if model.state.timer.phase == .paused { model.resume() } else { model.pause() }
                }
                .keyboardShortcut(.space, modifiers: [.command, .shift])
                .disabled(model.state.timer.phase != .running && model.state.timer.phase != .paused)
                Button("Add \(FocusTimer.defaultExtensionMinutes) Minutes") { model.extendFocus() }
                    .keyboardShortcut("=", modifiers: [.command, .shift])
                    .disabled(!model.canExtendFocus)
                Button("Reset Timer") { model.reset() }
                    .disabled(model.state.timer.phase == .idle)
            }
        }

        MenuBarExtra {
            FocusMenuView(model: model, google: google, writes: writes, canvas: canvas, reminders: reminders,
                          commandBar: commandBar, navigate: { requestedPage = $0 }, openTask: { requestedTask = $0 })
                .preferredColorScheme(appearance.colorScheme)
                .environment(setup)
                .environment(tour)
        } label: {
            // The status item exists from launch, so the window opener is registered even when the Today window
            // was closed at quit and never appears (notch, nudges and Open Today intents rely on it).
            FocusStatusLabel(model: model, google: google, writes: writes, canvas: canvas)
                .background(WorkspaceWindowLink(notch: delegate.notch, nudges: nudges, commands: commandBar,
                                                model: model, google: google, writes: writes, reminders: reminders) { page, task in
                    if let task { taskRequest.wrappedValue = task } else { pageRequest.wrappedValue = page }
                })
                .background(SetupLaunchLink(setup: setup))
        }
        .menuBarExtraStyle(.window)

        Settings {
            EaveSettingsView(model: model, google: google, writes: writes, reminders: reminders, canvas: canvas,
                               notch: notchSettings, commandBar: commandBar, nudges: nudges)
                .preferredColorScheme(appearance.colorScheme)
        }

        // First-run setup (ADR 0027): opened by SetupLaunchLink on a fresh install, and from Settings → General, the
        // menu bar extra and Today.
        Window("Set Up Eave", id: SetupCoordinator.windowID) {
            SetupView(setup: setup, services: SetupServices(model: model, google: google, writes: writes,
                                                            reminders: reminders, canvas: canvas, notch: notchSettings,
                                                            commandBar: commandBar, nudges: nudges,
                                                            startTour: { [tour] in tour.start(onFinish: { _ in }) }))
                .preferredColorScheme(appearance.colorScheme)
                .environment(tour)
                .containerBackground(.thickMaterial, for: .window)
                .toolbar(removing: .title)
                .windowMinimizeBehavior(.disabled)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .restorationBehavior(.disabled)
    }

    init() {
        let collections = CollectionSettings()
        google = GoogleConnections(collections: collections)
        writes = GoogleWrites(collections: collections)
        reminders = AppleReminders(collections: collections)
        let nudges = NudgeCoordinator(model: model, google: google, writes: writes, canvas: canvas)
        self.nudges = nudges
        let notch = NotchController(settings: notchSettings, model: model, google: google, writes: writes,
                                    reminders: reminders, canvas: canvas)
        tour = GuidedTourController(notch: notch, commandBar: commandBar)
        delegate.nudges = nudges
        delegate.commandBar = commandBar
        delegate.notch = notch
        delegate.tour = tour
        delegate.reconcile = { [model, nudges] in
            model.systemTimeChanged()
            nudges.schedule()
        }
        delegate.activatedWithinWindow = { [model] in model.refreshNotificationPermission() }
        delegate.willSleep = { [model] in model.systemWillSleep() }
        delegate.didWake = { [model, nudges] in
            model.systemDidWake()
            nudges.schedule()
        }
        writes.didWrite = { [google] in google.refreshAfterWrite($0) }
        google.didGrantEdits = { [writes] client, outcome in
            await writes.adopt(client: client, refreshToken: outcome.refreshToken, accessToken: outcome.accessToken,
                               expiresIn: outcome.expiresIn, granted: outcome.granted)
        }
        model.taskConnection = { [google] in google.status(.tasks).connection }
        canvas.didReceiveDocument = { [model, canvas] connection, uids in
            model.pruneCanvasDone(connection: connection, keeping: uids)
            model.backfillCourseIDs(connection: connection, mapping: canvas.snapshot?.courseMapping ?? [:])
        }
        canvas.didDisconnect = { [model] in model.removeCanvasConnection($0) }
        canvas.didIdentify = { [model] in model.establishCanvasBaseline(connection: $0) }
        delegate.restoreConnections = { [google, writes, reminders, canvas] in
            reminders.activate()
            await canvas.restore()
            await google.restore()
            await writes.restore()
        }
        delegate.connectionsActive = { [google, writes, reminders, canvas] in
            reminders.activate()
            google.becameActive()
            writes.activate()
            canvas.becameActive()
        }
        // Refresh continues at the background cadence, and the outbox keeps retrying (ADR 0015).
        delegate.connectionsInactive = { [google, canvas] in
            google.becameInactive()
            canvas.becameInactive()
        }
        delegate.connectionsWake = { [google, writes, canvas] in
            google.refreshDue()
            writes.activate()
            canvas.refreshDue()
        }
        nudges.refreshCalendars = { [google] in google.refreshCalendars(olderThan: 600) }
        delegate.finishPendingWork = { [model] in await model.finishPendingWork() }
        IntentContext.install(model: model, google: google, writes: writes, canvas: canvas)
    }
}

private struct WorkspaceWindowLink: View {
    let notch: NotchController?
    let nudges: NudgeCoordinator
    let commands: CommandPanelController
    let model: ProductivityModel
    let google: GoogleConnections
    let writes: GoogleWrites
    let reminders: AppleReminders
    let navigate: (WorkspacePage, FocusTaskLink?) -> Void
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let open: (WorkspacePage, FocusTaskLink?) -> Void = { [navigate, openWindow] page, task in
            navigate(page, task)
            NSApp.activate()
            openWindow(id: "today")
        }
        Color.clear.onAppear { [weak commands] in
            guard let commands else { return }
            notch?.openWorkspace = open
            nudges.openWorkspace = open
            IntentContext.shared?.openWorkspace = open
            commands.content = { [weak commands, model, google, writes, reminders] in
                guard let commands else { return AnyView(EmptyView()) }
                return AnyView(CommandBarView(controller: commands, model: model, google: google, writes: writes,
                                              reminders: reminders, navigate: open))
            }
        }
    }
}

private struct WorkspaceCommands: Commands {
    let commandBar: CommandPanelController
    let navigate: (WorkspacePage) -> Void
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandMenu("Workspace") {
            Button("Command Bar…", action: commandBar.show)
            Divider()
            ForEach(Array(WorkspacePage.allCases.enumerated()), id: \.element) { index, page in
                Button(page.rawValue) {
                    navigate(page)
                    openWindow(id: "today")
                }
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
        }
    }
}

/// A visible dashboard can keep showing time even when another app has keyboard focus.
struct TodayWindowVisibility: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> VisibilityView {
        let view = VisibilityView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: VisibilityView, context: Context) {
        view.onChange = onChange
    }

    final class VisibilityView: NSView {
        var onChange: ((Bool) -> Void)?
        private weak var observedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            observedWindow = window
            if let window {
                for event in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification] {
                    NotificationCenter.default.addObserver(
                        self, selector: #selector(windowVisibilityChanged(_:)), name: event, object: window
                    )
                }
            }
            publishVisibility()
        }

        @objc private func windowVisibilityChanged(_ event: Notification) {
            if event.name == NSWindow.willCloseNotification {
                onChange?(false)
                return
            }
            publishVisibility()
        }

        private func publishVisibility() {
            // AppKit can attach the view during a SwiftUI update.
            Task { [weak self] in
                guard let self else { return }
                let visible = self.observedWindow.map {
                    $0.isVisible && $0.occlusionState.contains(.visible)
                } ?? false
                self.onChange?(visible)
            }
        }
    }
}

@MainActor
final class ProductivityAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var notch: NotchController?
    var nudges: NudgeCoordinator?
    var commandBar: CommandPanelController?
    var tour: GuidedTourController?
    var reconcile: (() -> Void)?
    var activatedWithinWindow: (() -> Void)?
    var willSleep: (() -> Void)?
    var didWake: (() -> Void)?
    var finishPendingWork: (() async -> Void)?
    var restoreConnections: (() async -> Void)?
    var connectionsActive: (() -> Void)?
    var connectionsInactive: (() -> Void)?
    var connectionsWake: (() -> Void)?
    private var marked = false
    /// Activation reconciles at most once a minute unless the clock or time zone changed (ADR 0015).
    private var activation = ActivationThrottle()
    private let origin = ContinuousClock.now

    private var activationMark: ActivationThrottle.Mark {
        let elapsed = origin.duration(to: .now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        return .init(wall: .now, continuous: seconds, zone: TimeZone.autoupdatingCurrent.identifier)
    }

    /// Wake and clock or time zone changes always reconcile, and restart the activation window.
    private func reconcileNow() {
        activation.ran(at: activationMark)
        reconcile?()
    }
    private var observers: [any NSObjectProtocol] = []

    /// `eave://` URLs: the display-only activity API (ADR 0017, ADR 0020).
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme?.lowercased() == "eave" {
            _ = notch?.agents.handle(url)
        }
    }

    /// URLs arrive as get-URL Apple Events. Handling them here instead of through SwiftUI's scene routing keeps
    /// `open -g` in the background: SwiftUI otherwise reopens the Today window for each URL (ADR 0020).
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleGetURL(_:withReply:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL)
        )
    }

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let string = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: string) else { return }
        application(NSApp, open: [url])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        notch?.start()
        commandBar?.start()
        Task {
            await restoreConnections?()
            nudges?.start()
        }
        observers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.willSleep?() } }
        )
        observers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.activation.ran(at: self.activationMark)
                    self.didWake?()
                    // Wake refreshes when due whether or not Eave is frontmost (ADR 0015).
                    if NSApp.isActive { self.connectionsActive?() } else { self.connectionsWake?() }
                }
            }
        )
        for name in [Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
            observers.append(
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.reconcileNow() }
                }
            )
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // The notch and menu bar can activate Eave many times a minute; reconcile at most once a minute.
        if activation.shouldRun(at: activationMark) { reconcile?() } else { activatedWithinWindow?() }
        connectionsActive?()
    }

    func applicationDidResignActive(_ notification: Notification) {
        commandBar?.dismiss(restore: false)
        connectionsInactive?()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        tour?.end(.cancelled)
        notch?.stop()
        guard let finishPendingWork else { return .terminateNow }
        Task {
            await commandBar?.commitTask?.value
            commandBar?.stop()
            await notch?.camera.drain()
            await finishPendingWork()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func markVisible() {
        guard !marked, NSApp.windows.contains(where: \.isVisible) else { return }
        marked = true
        if CommandLine.arguments.contains("--mark-launch") {
            print("EAVE_WINDOW_READY")
            fflush(nil)
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let identifier = notification.request.identifier
        guard identifier.hasPrefix("eave.focus.") else {
            if identifier.hasPrefix(NudgeScheduler.prefix) {
                await MainActor.run { nudges?.presented(identifier) }
            }
            return [.banner, .list, .sound]
        }
        let info = notification.request.content.userInfo
        if let session = UUID(uuidString: String(identifier.dropFirst("eave.focus.".count))),
           let boot = info["boot"] as? String, let deadline = info["elapsedDeadline"] as? Double,
           let rawSound = info["sound"] as? String, let sound = FocusSound(rawValue: rawSound) {
            await MainActor.run {
                notch?.model.presentScheduledSound(session: session, boot: boot, deadline: deadline, sound: sound)
            }
        }
        return [.banner, .list]
    }

    /// Nudge actions: Start focus, Open and Mark Done (ADR 0010). Focus alerts only bring Eave forward.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let identifier = response.notification.request.identifier
        let action = response.actionIdentifier
        if identifier.hasPrefix(MeetingAlertPlanner.prefix), action != UNNotificationDismissActionIdentifier {
            // Meeting notifications (2.6): Join opens the link, a click opens that day in Calendar.
            let meetings = await MainActor.run { self.notch?.weather.meetings }
            await meetings?.handle(action: action, identifier: identifier)
            return
        }
        // An agent notification (ADR 0020) the person clicked opens the Agents module when it's shown.
        if identifier.hasPrefix(AgentNotificationPlan.prefix), action == UNNotificationDefaultActionIdentifier {
            await MainActor.run { _ = notch?.show(module: .agents) }
            return
        }
        guard identifier.hasPrefix(NudgeScheduler.prefix) || identifier.hasPrefix(NudgeScheduler.testPrefix),
              action != UNNotificationDismissActionIdentifier else { return }
        let nudges = await MainActor.run { self.nudges }
        await nudges?.handle(action: action, identifier: identifier)
    }
}
