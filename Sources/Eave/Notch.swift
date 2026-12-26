import AppKit
import EaveDomain
import Observation
import QuartzCore
import SwiftUI

// Owner: shell stream (Eave 2.6 · Notch Platform). The notch controller, module catalog, preferences and the
// extension points other streams build on. See docs/adr/0017-notch-platform.md before changing a contract here.

enum NotchModule: String, CaseIterable, Identifiable {
    case focus = "Focus"
    case tasks = "Tasks"
    case calendar = "Calendar"
    case countdowns = "Countdowns"
    case music = "Music"
    case camera = "Camera"
    case shelf = "Shelf"
    case clipboard = "Clipboard"
    case notes = "Notes"
    case system = "System"
    case agents = "Agents"

    var id: Self { self }

    /// New modules that start visible. Every other module added after 2.5 starts hidden (ADR 0017).
    static let visibleByDefault: Set<Self> = [.shelf]

    /// Each module's layout facts live beside its view, in its stream's file.
    var layout: NotchModuleLayout {
        switch self {
        case .focus: .focus
        case .tasks: .tasks
        case .calendar: .calendar
        case .countdowns: .countdowns
        case .music: .music
        case .camera: .camera
        case .shelf: .shelf
        case .clipboard: .clipboard
        case .notes: .notes
        case .system: .system
        case .agents: .agents
        }
    }

    /// The automatic size: the shared open width (ADR 0022, "Open panel") and the module's starting height. The width
    /// in `layout.naturalSize` is ignored, so every module opens at the same width.
    var naturalSize: CGSize { CGSize(width: NotchPanelSizing.openWidth, height: layout.naturalSize.height) }

    var icon: String {
        switch self {
        case .focus: "timer"
        case .tasks: "checkmark.circle"
        case .calendar: "calendar"
        case .countdowns: "hourglass"
        case .music: "music.note"
        case .camera: "camera"
        case .shelf: "tray"
        case .clipboard: "doc.on.clipboard"
        case .notes: "note.text"
        case .system: "gauge.with.dots.needle.33percent"
        case .agents: "sparkles"
        }
    }
}

/// Static layout facts for one expanded module. Each module file declares its own as a static member, for example
/// `extension NotchModuleLayout { static let shelf = NotchModuleLayout(...) }`, so its stream tunes it without editing
/// this file.
struct NotchModuleLayout: Sendable {
    /// The automatic height before content reports one. The width is ignored since every module opens at the shared
    /// open width (``NotchPanelSizing/openWidth``, ADR 0022 "Open panel").
    var naturalSize: CGSize
    /// True when the module reports its own height through ``NotchController/sizeExpandedModule(_:height:)``.
    /// Otherwise the shell sizes it to `naturalSize`, plus the Now Playing row when that shows.
    var sizesItself = false
    var minimumHeight: CGFloat = NotchPanelSize.minimumHeight
    /// Whether the compact Now Playing row appears below this module while something plays.
    var showsNowPlaying = true
}

@Observable @MainActor
final class NotchPreferences {
    @ObservationIgnored private let defaults = UserDefaults.standard
    /// The running controller, for settings sections that act on a stream's service (for example clearing clipboard
    /// history). Nil before launch finishes and in gallery renders.
    @ObservationIgnored weak var controller: NotchController?
    var enabled = UserDefaults.standard.bool(forKey: "notch.enabled") { didSet { save(enabled, "enabled") } }
    var hover = UserDefaults.standard.object(forKey: "notch.hover") as? Bool ?? true { didSet { save(hover, "hover") } }
    var click = UserDefaults.standard.object(forKey: "notch.click") as? Bool ?? true { didSet { save(click, "click") } }
    var collapseOnExit = UserDefaults.standard.object(forKey: "notch.collapseOnExit") as? Bool ?? true {
        didSet { save(collapseOnExit, "collapseOnExit") }
    }
    var animated = UserDefaults.standard.object(forKey: "notch.animated") as? Bool ?? true {
        didSet { save(animated, "animated") }
    }
    var fullScreen = UserDefaults.standard.bool(forKey: "notch.fullScreen") { didSet { save(fullScreen, "fullScreen") } }
    var external = UserDefaults.standard.bool(forKey: "notch.external") { didSet { save(external, "external") } }
    var compactTimer = UserDefaults.standard.object(forKey: "notch.compactTimer") as? Bool ?? true {
        didSet { save(compactTimer, "compactTimer") }
    }
    var compactCalendar = UserDefaults.standard.bool(forKey: "notch.compactCalendar") {
        didSet { save(compactCalendar, "compactCalendar") }
    }
    /// The idle deadline signal: a dot and "2 due" when work is overdue or due within 24 hours.
    var compactDeadlines = UserDefaults.standard.object(forKey: "notch.compactDeadlines") as? Bool ?? true {
        didSet { save(compactDeadlines, "compactDeadlines") }
    }
    /// Saved module sizes. Only the height is used: every module opens at ``openWidth``.
    var sizes = NotchPanelSize.moduleSizes(from: .standard) {
        didSet { NotchPanelSize.saveModules(sizes, to: defaults) }
    }
    /// The shared open width every module uses (ADR 0022, "Open panel"); nil for the default 640 points.
    var openWidth = NotchPanelSize.openWidth(from: .standard) {
        didSet { NotchPanelSize.saveOpenWidth(openWidth, to: defaults) }
    }
    var player = UserDefaults.standard.string(forKey: "notch.player").flatMap(NotchPlayer.init(rawValue:)) {
        didSet { save(player?.rawValue, "player") }
    }
    var order: [NotchModule] {
        didSet { save(order.map(\.rawValue), "order") }
    }
    var hidden: Set<NotchModule> {
        didSet { save(hidden.map(\.rawValue), "hidden") }
    }
    var modules: [NotchModule] { order.filter { !hidden.contains($0) } }

    // Each stream keeps its preferences in its own small object, declared in its own file. Store keys as
    // "notch.<stream>.<name>" in UserDefaults.standard, the same way as the properties above.
    let interaction = NotchInteractionPreferences()
    let activity = NotchActivityPreferences()
    let calendar = NotchCalendarPreferences()
    let focusTools = NotchFocusToolsPreferences()
    let shelf = NotchShelfPreferences()
    let clipboard = NotchClipboardPreferences()
    let mediaSystem = NotchMediaSystemPreferences()
    let agents = NotchAgentsPreferences()
    let privacy = NotchPrivacyPreferences()

    init() {
        let defaults = UserDefaults.standard
        let savedKnown = defaults.stringArray(forKey: "notch.knownModules")
        let arrangement = NotchModuleCatalog.arrange(
            all: NotchModule.allCases.map(\.rawValue),
            visibleByDefault: Set(NotchModule.visibleByDefault.map(\.rawValue)),
            savedOrder: defaults.stringArray(forKey: "notch.order"),
            savedHidden: defaults.stringArray(forKey: "notch.hidden"),
            savedKnown: savedKnown
        )
        order = arrangement.order.compactMap(NotchModule.init(rawValue:))
        hidden = Set(arrangement.hidden.compactMap(NotchModule.init(rawValue:)))
        // Save once when this release offers a module the install hasn't seen, so the choice sticks from now on.
        if Set(savedKnown ?? []) != arrangement.known {
            save(order.map(\.rawValue), "order")
            save(hidden.map(\.rawValue), "hidden")
            save(arrangement.known.sorted(), "knownModules")
        }
    }

    private func save(_ value: Any?, _ key: String) { defaults.set(value, forKey: "notch.\(key)") }
}

/// What notch modules, services and activity providers may read. Build stream objects from it instead of adding
/// initializer parameters to ``NotchController``.
@MainActor
struct NotchContext {
    let settings: NotchPreferences
    let model: ProductivityModel
    let google: GoogleConnections
    let writes: GoogleWrites
    let reminders: AppleReminders
    let canvas: CanvasConnection
    let music: NotchMusic
    let camera: NotchCamera
    /// Whether the closed tab can be seen. Providers that poll for it stop while it's false.
    let presentation: NotchPresentation
}

/// A stream's long-lived notch object, owned by ``NotchController``. Keep `init(context:)` free of side effects: gallery
/// renders create a controller that is never started. Start monitors, timers and permission work in
/// ``notchDidStart()`` and stop them in ``notchDidStop()``; prefer starting expensive work only while its module is
/// visible.
@MainActor
protocol NotchService: AnyObject {
    /// Called once, after the controller finishes initializing. Hold the controller weakly.
    func attach(to controller: NotchController)
    func notchDidStart()
    func notchDidStop()
}

extension NotchService {
    func attach(to controller: NotchController) {}
    func notchDidStart() {}
    func notchDidStop() {}
}

@MainActor
final class NotchController: NSObject {
    static let resizeClearance: CGFloat = 22
    let settings: NotchPreferences
    let model: ProductivityModel
    let camera: NotchCamera
    let music: NotchMusic
    let presentation: NotchPresentation
    /// Shared inputs for modules, services and activity providers.
    let context: NotchContext
    /// Live activities on the closed tab. Providers register in `registerNotchActivityProviders` (NotchActivityRegistry.swift).
    let activities = NotchActivityCenter()
    var openWorkspace: ((WorkspacePage, FocusTaskLink?) -> Void)?

    // Stream services (ADR 0017). Each class lives in its stream's file; streams fill them in without editing this one.
    let interaction: NotchInteraction
    let weather: NotchWeather
    let focusTools: FocusTools
    let shelf: ShelfStore
    let clipboard: ClipboardHistory
    let notes: NotchNotes
    let systemStats: SystemStats
    let agents: AgentActivity
    /// Privacy mode, hiding from capture and the Touch ID gate (ADR 0024), in NotchPrivacy.swift.
    let privacy: NotchPrivacy
    private var services: [any NotchService] {
        [privacy, interaction, weather, focusTools, shelf, clipboard, notes, systemStats, agents]
    }

    private let compactPanel = NotchPanel()
    private let expandedPanel = NotchPanel()
    private var running = false
    private var sleeping = false
    private var screenSleeping = false
    private var sessionActive = true
    /// Display-synced drivers for the reveal and for module-size changes (2.5). Each runs only while it animates.
    private let reveal = NotchDisplayDriver()
    private let resizing = NotchDisplayDriver()
    /// Eases the closed tab between widths as its activities change (2.6) and as the pointer approaches.
    private let compactResizing = NotchDisplayDriver()
    private weak var screen: NSScreen?
    private var announcedCue: UUID?
    private var resizeTarget: CGRect?
    private var compactTarget: CGRect?
    /// How much of the expanded panel shows: 0, a peek's fraction, or 1.
    private var fraction: CGFloat = 0
    /// Where the reveal is heading.
    private var revealTarget: CGFloat = 0
    private var closing = false
    /// The island (ADR 0022): the shape's targets, read by ``NotchIslandRoot``.
    let island = NotchIslandModel()
    /// Island: the one fixed window frame, and the screen it was placed for.
    private var islandWindow: CGRect?
    private var islandScreen: CGRect?
    /// Island: the shape's current target in screen coordinates. Only it takes the pointer's events.
    private var islandShapeTarget: CGRect = .null
    /// Island: how the next target change animates, set by the opening and closing paths.
    private var pendingIslandMotion: IslandMotion?
    /// Island: the opening spring has settled, so the resize grips can show at the shape's corners.
    private var islandOpenSettled = false
    /// Island: finishes the opening (grips) or the closing (dismissal) once its spring has done its visible work.
    private var islandSettle: Task<Void, Never>?
    private var islandGeneration = 0
    private var moduleHeights: [NotchModule: CGFloat] = [:]
    private var resizeDrag: NotchResizeDrag?
    private var geometry: NotchGeometry?
    /// What the closed tab shows and how wide it is, as reported by its view.
    private var compactStrip = NotchCompactStrip.empty
    private var expandedSurface: NotchSurface? { expandedPanel.contentView as? NotchSurface }
    /// Set only by ``preview(settings:model:google:writes:reminders:canvas:module:attachment:housing:)``.
    private var previewing = false

    // Interaction (2.6). The stage machine is pure (EaveDomain/NotchInteractionMachine.swift); this applies it.
    private var interactionState = NotchInteractionState()
    private var interactionTimer: Task<Void, Never>?
    /// Key, scroll and press monitors for the notch's own panels. Installed while running.
    private var localMonitors: [Any] = []
    /// Pointer-moved monitors for proximity, installed only while the closed tab shows and proximity is on.
    private var pointerMonitors: [Any] = []
    /// Click monitors that dismiss an unpinned panel, installed only while one shows.
    private var outsideMonitors: [Any] = []
    private var swipe = NotchSwipeRecognizer()
    /// A sideways swipe on the closed tab while music plays: the rubber band and the track skip. Finished when unarmed.
    private var trackSwipe = NotchTrackSwipe()
    private var trackSwipeSkipped = false
    /// The last scroll event was `mayBegin`, so the `began` that follows continues the same gesture.
    private var scrollMayBegin = false
    /// A left press began on the closed tab, so its release ends the press wherever it lands.
    private var pressOnTab = false
    /// A left press began on an open, unpinned panel (a hover preview), so its release pins it (ADR 0030).
    private var pressOnPreview = false
    /// The closed tab's growth, 0 to 1.
    private var proximity: CGFloat = 0
    /// Whether a live or critical activity or the completion cue shows, for **Show only when an activity is running**.
    private var runningActivity = false
    private var activityGeneration = 0
    private var activityRecheck: Task<Void, Never>?
    private var unhide: Task<Void, Never>?
    private var placed = false
    /// When ``releaseInput()`` last ordered the panel out and back, so the occlusion change it causes isn't a close.
    private var inputReleased: CFTimeInterval = 0
    /// Set when the global shortcut opens the panel, so it becomes key as soon as it's visible.
    private var keyWhenShown = false

    init(settings: NotchPreferences, model: ProductivityModel, google: GoogleConnections,
         writes: GoogleWrites, reminders: AppleReminders, canvas: CanvasConnection) {
        self.settings = settings
        self.model = model
        let camera = NotchCamera()
        let music = NotchMusic()
        let presentation = NotchPresentation()
        self.presentation = presentation
        self.camera = camera
        self.music = music
        let context = NotchContext(settings: settings, model: model, google: google, writes: writes,
                                   reminders: reminders, canvas: canvas, music: music, camera: camera,
                                   presentation: presentation)
        self.context = context
        interaction = NotchInteraction(context: context)
        weather = NotchWeather(context: context)
        focusTools = FocusTools(context: context)
        shelf = ShelfStore(context: context)
        clipboard = ClipboardHistory(context: context)
        notes = NotchNotes(context: context)
        systemStats = SystemStats(context: context)
        agents = AgentActivity(context: context)
        privacy = NotchPrivacy(context: context)
        super.init()
        for (panel, compact) in [(compactPanel, true), (expandedPanel, false)] {
            let host = NSHostingView(rootView: NotchPanelRoot(
                controller: self, google: google, writes: writes, reminders: reminders, canvas: canvas, isCompact: compact
            ))
            host.sizingOptions = []
            let surface = NotchSurface(host: host) { [weak self] in self?.pointerChanged() }
            if compact {
                surface.acceptFileDrags(entered: { [weak self] in self?.interaction.surfaceDragEntered() },
                                        ended: { [weak self] in self?.interaction.surfaceDragEnded() })
            } else {
                surface.installResizeHandles { [weak self] event in self?.handleResize(event) }
            }
            panel.contentView = surface
        }
        for service in services { service.attach(to: self) }
        registerNotchActivityProviders(in: activities, for: self)
    }

    /// The housing an `.island` preview wraps when the caller doesn't give one: a 14-inch MacBook Pro's, in points.
    static let previewHousing = CGSize(width: 185, height: 32)

    /// Preview only (`--render-gallery`): a controller that is never started and never places its panels, so a
    /// gallery render can host ``NotchContent`` showing `module` with a fixed attachment. An `.island` preview gets
    /// `housing` (``previewHousing`` by default) as its housing size; a module preview is fully revealed.
    static func preview(settings: NotchPreferences, model: ProductivityModel, google: GoogleConnections,
                        writes: GoogleWrites, reminders: AppleReminders, canvas: CanvasConnection,
                        module: NotchModule?, attachment: NotchGeometry.Attachment,
                        housing: CGSize? = nil) -> NotchController {
        let controller = NotchController(settings: settings, model: model, google: google, writes: writes,
                                         reminders: reminders, canvas: canvas)
        controller.previewing = true
        controller.presentation.module = module
        controller.presentation.pinned = module != nil
        controller.presentation.stage = module != nil ? .expanded : .collapsed
        controller.presentation.attachment = attachment
        controller.presentation.revealProgress = module != nil ? 1 : 0
        if attachment == .island {
            let housing = housing ?? previewHousing
            controller.presentation.housingWidth = housing.width
            controller.presentation.housingHeight = housing.height
        }
        return controller
    }

    /// Whether the closed tab is actually on screen. Observable through ``NotchPresentation/compactTabVisible``.
    var compactTabVisible: Bool { presentation.compactTabVisible }

    /// Leaves both notch panels out of screenshots, recordings and screen shares (`sharingType = .none`), or puts them
    /// back (`.readOnly`, AppKit's default). ADR 0024.
    func setHiddenFromCapture(_ hidden: Bool) {
        for panel in [compactPanel, expandedPanel] { panel.sharingType = hidden ? .none : .readOnly }
    }

    /// The height the expanded content asked for, for gallery renders. Nil until it reports one.
    func requestedHeight(for module: NotchModule) -> CGFloat? { moduleHeights[module] }

    func start() {
        guard !previewing else { return }
        running = true
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(workspaceChanged(_:)), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(workspaceChanged(_:)), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        workspace.addObserver(self, selector: #selector(workspaceChanged(_:)), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        workspace.addObserver(self, selector: #selector(workspaceChanged(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(workspaceChanged(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(workspaceChanged(_:)), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(workspaceChanged(_:)), name: NSWorkspace.screensDidWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(applicationDeactivated),
                                               name: NSApplication.didResignActiveNotification, object: NSApp)
        for panel in [compactPanel, expandedPanel] {
            NotificationCenter.default.addObserver(self, selector: #selector(occlusionChanged(_:)),
                                                   name: NSWindow.didChangeOcclusionStateNotification, object: panel)
        }
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(screenChanged), name: name, object: nil)
        }
        workspace.addObserver(self, selector: #selector(accessibilityChanged),
                              name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        installLocalMonitors()
        observeSettings()
        observeTimerLayout()
        observeActivities()
        settings.controller = self
        for service in services { service.notchDidStart() }
        activities.notchDidStart()
        layout()
    }

    func stop() {
        running = false
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        for monitor in localMonitors { NSEvent.removeMonitor(monitor) }
        localMonitors = []
        activityRecheck?.cancel()
        activityRecheck = nil
        unhide?.cancel()
        unhide = nil
        for service in services { service.notchDidStop() }
        activities.notchDidStop()
        closeImmediately()
    }

    private func observeSettings() {
        withObservationTracking {
            _ = [settings.enabled, settings.fullScreen, settings.external, settings.compactTimer, settings.compactCalendar,
                 settings.compactDeadlines]
            _ = settings.modules
            _ = (settings.player, settings.hover, settings.click, settings.collapseOnExit, settings.animated)
            _ = (settings.sizes, settings.openWidth)
            let interaction = settings.interaction
            _ = (interaction.proximity, interaction.appearance, interaction.cornerRadius, interaction.dragToOpen,
                 interaction.outsideClick, interaction.landing, interaction.peek)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.running else { return }
                if !self.settings.enabled || self.presentation.module.map({ !self.settings.modules.contains($0) }) == true {
                    self.closeImmediately()
                } else {
                    self.refreshMusicObservation()
                    if self.reveal.isRunning, !self.shouldAnimate { self.finishReveal(at: self.revealTarget) }
                    else { self.layout() }
                    self.pointerChanged(force: true)
                }
                self.interaction.placementChanged(placed: self.placed)
                self.observeSettings()
            }
        }
    }

    private func observeTimerLayout() {
        withObservationTracking {
            _ = (model.state.timer.phase, model.completionCue?.id)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.running else { return }
                self.announceCompletion()
                self.layout()
                self.observeTimerLayout()
            }
        }
    }

    /// Tracks whether anything is running, only while **Show only when an activity is running** is on. Ambient
    /// activities such as the deadline count don't count. Rechecks once when the soonest shown activity expires.
    private func observeActivities() {
        guard running else { return }
        activityRecheck?.cancel()
        activityRecheck = nil
        // Observation trackers can't be removed, so each registration carries a generation and only the latest one
        // re-arms. Without it a recheck that wins the race adds a tracker for good, and every change re-arms N times.
        activityGeneration &+= 1
        let generation = activityGeneration
        let rearm: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in
                guard let self, self.running, generation == self.activityGeneration else { return }
                self.observeActivities()
                self.layout()
            }
        }
        guard settings.interaction.onlyWithActivity else {
            runningActivity = false
            withObservationTracking { _ = settings.interaction.onlyWithActivity } onChange: { rearm() }
            return
        }
        let now = Date.now
        let (isRunning, expiry) = withObservationTracking {
            _ = settings.interaction.onlyWithActivity
            let shown = activities.activities(at: now).filter { $0.priority >= .live }
            return (model.completionCue != nil || !shown.isEmpty, shown.compactMap(\.expires).min())
        } onChange: { rearm() }
        runningActivity = isRunning
        if let expiry {
            activityRecheck = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(max(1, expiry.timeIntervalSinceNow)), tolerance: .seconds(1)) }
                catch { return }
                guard let self, self.running else { return }
                self.observeActivities()
                self.layout()
            }
        }
    }

    /// VoiceOver hears each phase completion once, whichever notch surface shows the highlight.
    private func announceCompletion() {
        guard let cue = model.completionCue, cue.id != announcedCue, settings.enabled, geometry != nil else { return }
        announcedCue = cue.id
        let timer = model.state.timer
        let message = timer.phase == .completed ? "\(timer.completionTitle). \(cue.title)" : cue.title
        AccessibilityNotification.Announcement(message).post()
    }

    @objc private func workspaceChanged(_ event: Notification) {
        switch event.name {
        case NSWorkspace.willSleepNotification: sleeping = true
        case NSWorkspace.didWakeNotification: sleeping = false
        case NSWorkspace.screensDidSleepNotification: screenSleeping = true
        case NSWorkspace.screensDidWakeNotification: screenSleeping = false
        case NSWorkspace.sessionDidResignActiveNotification: sessionActive = false
        case NSWorkspace.sessionDidBecomeActiveNotification: sessionActive = true
        default: break
        }
        closeImmediately()
    }

    @objc private func screenChanged() { closeImmediately() }

    @objc private func applicationDeactivated() {
        if resizeDrag != nil { closeImmediately() }
        // The mirror never keeps running behind another app. The module stays open and offers to turn it back on.
        camera.stopForDeactivation()
    }

    @objc private func accessibilityChanged() {
        if (resizing.isRunning || compactResizing.isRunning), !shouldAnimate { layout() }
        if reveal.isRunning, !shouldAnimate { finishReveal(at: revealTarget) }
        if geometry?.attachment == .island { layout() }
    }

    @objc private func occlusionChanged(_ event: Notification) {
        updateTimerVisibility()
        updateCompactVisibility()
        if event.object as? NSWindow === expandedPanel, CACurrentMediaTime() - inputReleased > 0.5,
           !closing, !reveal.isRunning, fraction > 0, presentation.module != nil,
           expandedPanel.isVisible, !isShowing(expandedPanel) {
            closeImmediately()
        }
    }

    private func layout() {
        guard !previewing else { return }
        let module = presentation.module ?? .focus
        let natural = module.naturalSize
        let openWidth = NotchPanelSizing.openWidth(saved: settings.openWidth)
        let screens = NSScreen.screens
        let dragSize = resizeDrag.flatMap { NotchPanelSize(width: $0.size.width, height: $0.size.height) }
        let preferred = screens.first { $0.safeAreaInsets.top > 0 } ?? (settings.external ? NSScreen.main : nil)
        guard running, settings.enabled, presentation.hiddenUntil == nil, !sleeping, !screenSleeping, sessionActive,
              !settings.modules.isEmpty, let screen = preferred,
              settings.fullScreen || !workspaceIsFullScreen(on: screen),
              let geometry = NotchGeometry(
                screen: screen.frame, visible: screen.visibleFrame, topInset: screen.safeAreaInsets.top,
                left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea,
                allowUnnotched: settings.external,
                leadingEarWidth: compactStrip.leadingWidth, trailingEarWidth: compactStrip.trailingWidth,
                detachedCompactWidth: compactStrip.detachedWidth,
                expandedWidth: openWidth, minimumHeight: module.layout.minimumHeight,
                expandedHeight: moduleHeights[module] ?? natural.height,
                // Every module shares one open width; only a saved height is the module's own.
                customSize: dragSize ?? settings.sizes[module.rawValue].flatMap {
                    NotchPanelSize(width: openWidth, height: $0.height)
                }
              ) else {
            geometry = nil
            dismissModules()
            cancelCompactInterpolation()
            compactPanel.orderOut(nil)
            expandedPanel.orderOut(nil)
            updateTimerVisibility()
            updateCompactVisibility()
            updateMonitors()
            return
        }
        self.geometry = geometry
        self.screen = screen
        let island = geometry.attachment == .island
        if presentation.attachment != geometry.attachment { presentation.attachment = geometry.attachment }
        if presentation.housingWidth != geometry.housingWidth { presentation.housingWidth = geometry.housingWidth }
        if presentation.housingHeight != geometry.housingHeight { presentation.housingHeight = geometry.housingHeight }
        // For the island this is the widest each ear may be; on an unnotched display the floating tab has no limit.
        let widest = island ? geometry.maximumEarWidth : .infinity
        if presentation.compactMaximumWidth != widest { presentation.compactMaximumWidth = widest }
        // A settled peek follows the module's height as its content reports it.
        if interactionState.stage == .peek, !reveal.isRunning, !closing, fraction > 0 {
            fraction = peekFraction(geometry)
            revealTarget = fraction
        }
        let behavior: NSWindow.CollectionBehavior = settings.fullScreen
            ? [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle]
            : [.canJoinAllSpaces, .fullScreenPrimary, .ignoresCycle]
        let tabHidden = settings.interaction.onlyWithActivity && !runningActivity && presentation.module == nil
        if island {
            layoutIsland(geometry, on: screen, behavior: behavior, tabHidden: tabHidden)
        } else {
            layoutPanels(geometry, behavior: behavior, tabHidden: tabHidden)
        }
        if keyWhenShown {
            if !interactionState.stage.showsPanel || closing { keyWhenShown = false }
            else if expandedPanel.isVisible { keyWhenShown = false; acquireInput() }
        }
        updateTimerVisibility()
        updateCompactVisibility()
        updateMonitors()
    }

    /// The classic panels: a closed tab and an expanded panel revealed from the top on the display link. Unnotched
    /// displays (`.detached`).
    private func layoutPanels(_ geometry: NotchGeometry, behavior: NSWindow.CollectionBehavior, tabHidden: Bool) {
        let attached = geometry.attachment != .detached
        let level: NSWindow.Level = attached ? .statusBar : .floating
        if compactPanel.level != level { compactPanel.level = level }
        if expandedPanel.level != .floating { expandedPanel.level = .floating }
        if compactPanel.alphaValue != 1 { compactPanel.alphaValue = 1 }
        let compactFrame = NotchProximity.grown(geometry.compact, attachment: geometry.attachment, proximity: proximity,
                                                maximumWidth: geometry.maximumCompactFrameWidth)
        placeCompact(compactFrame, visible: !tabHidden && (attached || fraction == 0), attached: attached,
                     behavior: behavior)
        let target = geometry.expanded
        let radii = settings.interaction.radii
        expandedSurface?.outline = attached ? .rounded(radius: radii.attachedPanel, bottomOnly: true)
                                            : .rounded(radius: radii.detachedPanel, bottomOnly: false)
        expandedSurface?.gripArea = nil
        if fraction == 1, !closing, shouldAnimate, resizeDrag == nil, expandedPanel.isVisible,
           expandedPanel.frame != target, abs(expandedPanel.frame.maxY - target.maxY) < 1 {
            if resizeTarget != target { interpolate(to: target) }
        } else {
            cancelInterpolation()
            // Keep the SwiftUI surface full-size and clip it with the moving window edge.
            expandedSurface?.fullSize = target.size
            place(expandedPanel, frame: NotchGeometry.revealFrame(for: target, fraction: fraction),
                  visible: fraction > 0 && presentation.module != nil, attached: attached, behavior: behavior)
        }
        expandedSurface?.gripsVisible = fraction == 1 && !closing && presentation.module != nil
        let progress: CGFloat = fraction > 0 && presentation.module != nil && !closing ? 1 : 0
        if presentation.revealProgress != progress { presentation.revealProgress = progress }
    }

    /// The island (ADR 0022): one fixed window, placed only when the screen or the largest shape changes, and in it
    /// one SwiftUI shape. A state change sets the shape's target inside `withAnimation`; SwiftUI springs it on its
    /// render loop, so nothing here runs per frame. The window passes the pointer's events through everywhere outside
    /// the shape's target (``updateIslandMouse()``).
    private func layoutIsland(_ geometry: NotchGeometry, on screen: NSScreen, behavior: NSWindow.CollectionBehavior,
                              tabHidden: Bool) {
        cancelCompactInterpolation()
        cancelInterpolation()
        if compactPanel.isVisible { compactPanel.orderOut(nil) }
        if expandedPanel.level != .statusBar { expandedPanel.level = .statusBar }
        if !expandedPanel.acceptsMouseMovedEvents { expandedPanel.acceptsMouseMovedEvents = true }
        let open = presentation.module != nil && fraction > 0 && !closing
        let stage: NotchIslandStage = !open ? .closed : fraction < 1 ? .peek : .open
        let closed = NotchProximity.grown(geometry.compact, attachment: .island, proximity: proximity,
                                          maximumWidth: geometry.maximumCompactFrameWidth)
        let shape = geometry.islandShape(stage, closed: closed)
        let radii = settings.interaction.radii
        // Closed, the bottom corners are as round as the menu-bar-height island allows, like the hardware notch's.
        let closedRadius = min(NotchGeometry.islandClosedRadius, max(2, geometry.compact.height / 2 - 2))
        // The open island rounds more than the corner-radius preference alone, so its bottom reads as soft as the
        // hardware notch's when it has grown.
        let openRadius = NotchGeometry.islandOpenRadius(preference: radii.attachedPanel)
        let radius = switch stage {
        case .closed: closedRadius
        case .open: openRadius
        case .peek: NotchGeometry.islandRadius(progress: (shape.height - closed.height)
                                                   / max(1, geometry.expanded.height - closed.height),
                                               closed: closedRadius, open: openRadius)
        }

        // The window holds the closed island at its largest and the largest open panel any visible module asks for,
        // so opening, peeking, switching modules and the spring's overshoot never move it.
        let openFlare = NotchGeometry.islandOpenShoulder - NotchGeometry.islandShoulder
        let largestClosed = NotchProximity.grown(geometry.compact, attachment: .island, proximity: 1,
                                                 maximumWidth: geometry.maximumCompactFrameWidth)
        let reused = islandWindow.flatMap { islandScreen == screen.frame ? $0 : nil }
        let window = NotchGeometry.islandWindowFrame(
            containing: [largestClosed, geometry.expanded.insetBy(dx: -openFlare, dy: 0),
                         largestIslandPanel(geometry).insetBy(dx: -openFlare, dy: 0)], screen: screen.frame,
            current: reused)
        let local = { (rect: CGRect) in
            CGRect(x: rect.minX - window.minX, y: window.maxY - rect.maxY, width: rect.width, height: rect.height)
        }
        if let previous = reused ?? islandWindow, previous != window {
            // Moving the window moves its content, so shift the shape the other way at once: nothing jumps on screen.
            let dx = previous.minX - window.minX
            let dy = window.maxY - previous.maxY
            var shifted = island.shape
            shifted.frame = shifted.frame.offsetBy(dx: dx, dy: dy)
            withTransaction(Transaction(animation: nil)) { island.shape = shifted }
        }
        islandWindow = window
        islandScreen = screen.frame
        expandedSurface?.outline = nil
        expandedSurface?.fullSize = nil
        expandedSurface?.gripArea = local(geometry.expanded).insetBy(dx: NotchGeometry.islandShoulder, dy: 0)
        let wasVisible = expandedPanel.isVisible
        place(expandedPanel, frame: window, visible: !tabHidden || open, attached: true, behavior: behavior)
        if !wasVisible, expandedPanel.isVisible {
            // Appearing: start from the bare housing, so the ears grow out of the hardware rather than from nowhere.
            let half = geometry.housingWidth / 2 + NotchGeometry.islandMargin + NotchGeometry.islandShoulder
            let housing = CGRect(x: geometry.housingCenter - half, y: geometry.compact.minY, width: 2 * half,
                                 height: geometry.compact.height)
            withTransaction(Transaction(animation: nil)) {
                island.shape = NotchIslandOutline(frame: local(housing), bottomRadius: closedRadius,
                                                  shoulder: NotchGeometry.islandShoulder)
                island.showsOpen = false
            }
        }

        // Content lays out at its final frames without animation; only the shape animates over it.
        let closedFrame = local(geometry.compact)
        let openFrame = local(geometry.expanded)
        if island.closedFrame != closedFrame || island.openFrame != openFrame || island.motion != shouldAnimate {
            withTransaction(Transaction(animation: nil)) {
                island.closedFrame = closedFrame
                island.openFrame = openFrame
                island.motion = shouldAnimate
            }
        }
        // Open, the top corners widen outward around the same body, so the panel flows out of the hardware notch.
        let shoulder = stage == .closed ? NotchGeometry.islandShoulder : NotchGeometry.islandOpenShoulder
        let flare = shoulder - NotchGeometry.islandShoulder
        let target = NotchIslandOutline(frame: local(shape).insetBy(dx: -flare, dy: 0), bottomRadius: radius,
                                        shoulder: shoulder)
        // Changes while a spring runs (a module reporting its height as it opens) keep that spring, so its motion carries on.
        let motion = pendingIslandMotion ?? (islandSettle != nil ? (closing ? .close : .open) : .resize)
        pendingIslandMotion = nil
        // The shadow shows while open or while the pointer is over the closed island.
        let shadowed = open || interactionState.pointer == .tab
        if island.shape != target || island.showsOpen != open || island.shadowed != shadowed {
            withAnimation(islandAnimation(motion)) {
                island.shape = target
                island.showsOpen = open
                island.shadowed = shadowed
            }
        }
        islandShapeTarget = shape
        updateIslandMouse()
        expandedSurface?.gripsVisible = resizeDrag != nil || stage == .open && islandOpenSettled
        let progress: CGFloat = open ? 1 : 0
        if presentation.revealProgress != progress { presentation.revealProgress = progress }
    }

    /// How a change of the island's target animates.
    private enum IslandMotion { case open, close, resize, none }

    private func islandAnimation(_ motion: IslandMotion) -> Animation? {
        guard shouldAnimate, resizeDrag == nil else { return nil }
        switch motion {
        case .open, .close:
            let spring = spring.island(opening: motion == .open)
            return .spring(response: spring.response, dampingFraction: spring.dampingFraction)
        // Closed, growth toward the pointer and ear changes bounce slightly, so the island feels alive under the hand.
        case .resize: return island.showsOpen ? .smooth(duration: spring.resizeDuration) : .bouncy(duration: 0.3)
        case .none: return nil
        }
    }

    /// The largest open island any visible module asks for, centered like ``NotchGeometry/expanded``, so the island
    /// window has room for every module without moving. Every module shares the open width; only heights differ.
    private func largestIslandPanel(_ geometry: NotchGeometry) -> CGRect {
        let band = geometry.housingBand
        let width = geometry.expanded.width
        var height = geometry.expanded.height
        for module in settings.modules {
            let moduleHeight = settings.sizes[module.rawValue]?.height
                ?? moduleHeights[module] ?? module.naturalSize.height
            height = max(height, min(moduleHeight, geometry.maximumExpandedSize.height) + band)
        }
        let expanded = geometry.expanded
        return CGRect(x: expanded.midX - width / 2, y: expanded.maxY - height, width: width, height: height)
    }

    /// Lets the island window take the pointer's events only inside the shape's target, so the menu bar and
    /// everything else around it stays clickable through the window's transparent area. Called on every pointer move
    /// from the global and local monitors (which also see moves while the window ignores events), and on each layout.
    private func updateIslandMouse() {
        guard geometry?.attachment == .island, expandedPanel.isVisible else { return }
        let ignores = NotchGeometry.islandIgnoresMouse(pointer: NSEvent.mouseLocation, shape: islandShapeTarget,
                                                       holding: resizeDrag != nil)
        if expandedPanel.ignoresMouseEvents != ignores { expandedPanel.ignoresMouseEvents = ignores }
    }

    /// The reveal fraction a peek settles at: 96 points of the module below the housing for the island
    /// (``NotchPeek/islandFraction(expandedHeight:housingHeight:)``), or 96 points of the floating panel.
    private func peekFraction(_ geometry: NotchGeometry) -> CGFloat {
        geometry.attachment == .island
            ? NotchPeek.islandFraction(expandedHeight: geometry.expanded.height, housingHeight: geometry.housingBand)
            : NotchPeek.fraction(expandedHeight: geometry.expanded.height)
    }

    /// The closed tab is on screen: the compact panel, or the island's window with its ears in.
    private var closedTabShowing: Bool {
        geometry?.attachment == .island ? islandShowing && !islandOpen : isShowing(compactPanel)
    }

    /// The open panel is on screen: the expanded panel, or the island's window with its open content in.
    private var openPanelShowing: Bool {
        geometry?.attachment == .island ? islandShowing && islandOpen : isShowing(expandedPanel)
    }

    private func updateCompactVisibility() {
        let visible = running && geometry != nil && closedTabShowing
        if presentation.compactTabVisible != visible { presentation.compactTabVisible = visible }
    }

    private func cancelInterpolation() {
        resizing.stop()
        resizeTarget = nil
    }

    /// Eases the open panel to a new module size on each display frame, keeping the top edge and center fixed.
    private func interpolate(to target: CGRect) {
        cancelInterpolation()
        resizeTarget = target
        let start = expandedPanel.frame
        let duration = spring.resizeDuration
        let started = resizing.start(on: screen, duration: duration) { [weak self] elapsed in
            guard let self else { return false }
            let t = elapsed / duration
            let frame = NotchGeometry.transition(from: start, to: target, fraction: t)
            self.expandedSurface?.fullSize = frame.size
            self.expandedPanel.setFrame(frame, display: true)
            guard t < 1 else {
                self.resizeTarget = nil
                self.pointerChanged()
                return false
            }
            return true
        }
        if !started {
            resizeTarget = nil
            expandedSurface?.fullSize = target.size
            expandedPanel.setFrame(target, display: true)
        }
    }

    func showsCompactTimer(panelVisible: Bool = true) -> Bool {
        TimerReadout.showsInNotch(phase: model.state.timer.phase, preferenceEnabled: settings.compactTimer,
                                 compactPanelVisible: panelVisible)
    }

    /// The closed tab reports what it shows. Its width drives the compact panel frame, and whether it shows the timer
    /// digits drives the display clock.
    func reportCompactStrip(_ strip: NotchCompactStrip) {
        guard compactStrip != strip else { return }
        let holdChanged = compactStrip.holdsHover != strip.holdsHover
        compactStrip = strip
        if running { layout() }
        // Resting on inline controls cancels the hover dwell at once, and leaving them restarts it.
        if running, holdChanged { pointerChanged() }
    }

    /// Places the closed tab. A width change while it stays on the same side of the housing, and the growth as the
    /// pointer approaches, ease on the display link; Reduce Motion and Animate changes off make them immediate.
    private func placeCompact(_ frame: CGRect, visible: Bool, attached: Bool, behavior: NSWindow.CollectionBehavior) {
        if visible, shouldAnimate, compactPanel.isVisible, NotchProximity.canMorph(from: compactPanel.frame, to: frame) {
            if compactTarget != frame { interpolateCompact(to: frame) }
            if compactPanel.collectionBehavior != behavior { compactPanel.collectionBehavior = behavior }
            return
        }
        cancelCompactInterpolation()
        place(compactPanel, frame: frame, visible: visible, attached: attached, behavior: behavior)
    }

    private func cancelCompactInterpolation() {
        compactResizing.stop()
        compactTarget = nil
    }

    private func interpolateCompact(to target: CGRect) {
        cancelCompactInterpolation()
        compactTarget = target
        let start = compactPanel.frame
        let duration = spring.resizeDuration
        let started = compactResizing.start(on: screen, duration: duration) { [weak self] elapsed in
            guard let self else { return false }
            let t = elapsed / duration
            self.compactPanel.setFrame(NotchProximity.morph(from: start, to: target, fraction: t), display: true)
            guard t < 1 else {
                self.compactTarget = nil
                return false
            }
            return true
        }
        if !started {
            compactTarget = nil
            compactPanel.setFrame(target, display: true)
        }
    }

    private func place(_ panel: NSPanel, frame: CGRect, visible: Bool, attached: Bool,
                       behavior: NSWindow.CollectionBehavior) {
        guard visible else {
            if panel.isVisible { panel.orderOut(nil) }
            return
        }
        if panel.collectionBehavior != behavior { panel.collectionBehavior = behavior }
        if panel.hasShadow == attached { panel.hasShadow = !attached }
        if panel.frame != frame { panel.setFrame(frame, display: true, animate: false) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func isShowing(_ panel: NSPanel) -> Bool {
        panel.isVisible && panel.occlusionState.contains(.visible)
    }

    /// The display clock ticks for the notch only while a visible surface shows seconds (2.5).
    private func updateTimerVisibility() {
        let readout = showsCompactTimer(panelVisible: closedTabShowing) && compactStrip.showsTimer
        let live = TimerReadout.notchNeedsLiveTime(readoutVisible: readout, expandedVisible: openPanelShowing,
                                                   expandedModuleIsFocus: presentation.module == .focus)
        model.setNotchTimeVisibility(panelVisible: live, readoutVisible: readout)
    }

    private func workspaceIsFullScreen(on screen: NSScreen) -> Bool {
        NSApp.windows.contains { window in
            window !== compactPanel && window !== expandedPanel && window.isOnActiveSpace
                && window.styleMask.contains(.fullScreen) && window.screen == screen
        }
    }

    /// The island's one window is placed and on screen.
    private var islandShowing: Bool { geometry?.attachment == .island && isShowing(expandedPanel) }
    /// The island is open or opening (not closing): its open content is in.
    private var islandOpen: Bool { presentation.module != nil && fraction > 0 && !closing }

    private var pointerOnTab: Bool {
        if geometry?.attachment == .island {
            return islandShowing && !islandOpen && islandShapeTarget.contains(NSEvent.mouseLocation)
        }
        return isShowing(compactPanel) && compactPanel.frame.contains(NSEvent.mouseLocation)
    }

    private var pointerOnPanel: Bool {
        if geometry?.attachment == .island {
            return islandShowing && islandOpen && islandShapeTarget.contains(NSEvent.mouseLocation)
        }
        return isShowing(expandedPanel) && expandedPanel.frame.contains(NSEvent.mouseLocation)
    }

    /// The window showing the closed tab: the compact panel, or the island's window while closed.
    private func isTabWindow(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        if geometry?.attachment == .island { return window === expandedPanel && !islandOpen }
        return window === compactPanel
    }

    /// The window showing the open panel: the expanded panel, which is the island's window while it's open.
    private func isPanelWindow(_ window: NSWindow?) -> Bool {
        guard let window, window === expandedPanel else { return false }
        return geometry?.attachment != .island || islandOpen
    }

    // MARK: Interaction

    private var interactionConfig: NotchInteractionConfig {
        let interaction = settings.interaction
        return NotchInteractionConfig(
            opensOnHover: settings.hover, peeks: interaction.peek, closesOnExit: settings.collapseOnExit,
            clickEnabled: settings.click, holdEnabled: interaction.pressAndHold,
            dismissesOnOutsideClick: interaction.outsideClick, hapticsEnabled: interaction.haptics,
            activationDelay: interaction.activationDelay, expandDelay: interaction.expandDelay,
            closeDelay: interaction.closeDelay
        )
    }

    private var spring: NotchSpring { NotchSpring(preset: settings.interaction.spring, speed: settings.interaction.speed) }

    /// Where the pointer is now. Proximity counts from the resting tab, so the tab's own growth doesn't feed back.
    private func currentPointer() -> NotchPointer {
        if pointerOnPanel { return .panel }
        // An activity's inline hover controls own the pointer, so the panel doesn't open over them (ADR 0017).
        if compactStrip.holdsHover, pointerOnTab, !interactionState.stage.showsPanel { return .near(1) }
        if pointerOnTab { return .tab }
        let tabShows = geometry?.attachment == .island ? expandedPanel.isVisible && !islandOpen : compactPanel.isVisible
        guard settings.interaction.proximity, let tab = geometry?.compact, tabShows else { return .away }
        let value = NotchProximity.value(pointer: NSEvent.mouseLocation, tab: tab)
        return value > 0 ? .near(value) : .away
    }

    /// Reports the pointer to the machine when it changed, or always with `force` (after a setting changes).
    private func pointerChanged(force: Bool = false) {
        guard running, resizeDrag == nil else { return }
        // Tracking areas go quiet during a drag; the drag monitors decide when a drag-opened Shelf closes.
        if interaction.dragInProgress, presentation.module == .shelf, interactionState.stage.showsPanel { return }
        let pointer = currentPointer()
        guard force || pointer != interactionState.pointer else { return }
        send(.pointer(pointer))
    }

    /// Runs one event through the machine, then its effects, then applies the stage it settled on. `requested` is the
    /// module to show if the event opens the panel; otherwise the panel keeps its module or picks the peek module.
    private func send(_ event: NotchInteractionEvent, module requested: NotchModule? = nil) {
        let before = interactionState
        let effects = interactionState.handle(event, config: interactionConfig)
        for effect in effects {
            switch effect {
            case let .schedule(timer, delay): schedule(timer, after: delay)
            case .cancelTimer:
                interactionTimer?.cancel()
                interactionTimer = nil
            case .haptic: interaction.performHaptic()
            }
        }
        apply(from: before, requested: requested)
    }

    private func schedule(_ timer: NotchInteractionTimer, after delay: TimeInterval) {
        interactionTimer?.cancel()
        interactionTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay), tolerance: .milliseconds(10)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.interactionTimer = nil
            // Tracking areas can miss an exit while a panel moves, so confirm the pointer before the timer acts.
            self.pointerChanged()
            self.send(.timerFired(timer))
        }
    }

    private func apply(from before: NotchInteractionState, requested: NotchModule?) {
        let state = interactionState
        if presentation.pinned != state.pinned { presentation.pinned = state.pinned }
        if presentation.stage != state.stage { presentation.stage = state.stage }
        if state.stage.showsPanel {
            guard let module = requested ?? presentation.module ?? peekModule(), settings.modules.contains(module),
                  geometry != nil else {
                // Nothing to show, such as hover with only Camera and Music visible: stay closed.
                if presentation.module == nil { resetInteraction() }
                updateMonitors()
                return
            }
            let changed = presentation.module != module || before.visibleStage != state.stage || before.collapsing
            if module != .camera { camera.stop() }
            // The open panel slides the new module in from the side it sits on in the strip (ADR 0022, "Open panel").
            if let previous = presentation.module, previous != module,
               let from = settings.modules.firstIndex(of: previous), let to = settings.modules.firstIndex(of: module),
               presentation.moduleSwitchForward != (to > from) {
                presentation.moduleSwitchForward = to > from
            }
            presentation.module = module
            animate(to: revealFraction(for: state.stage))
            if changed {
                if state.stage == .expanded, module == .camera, expandedPanel.isVisible { camera.open() }
                refreshMusicObservation()
            }
        } else if before.stage.showsPanel {
            camera.stop()
            music.stop()
            animate(to: 0)
        }
        updateProximity()
        updateMonitors()
    }

    private func resetInteraction() {
        interactionTimer?.cancel()
        interactionTimer = nil
        _ = interactionState.handle(.reset, config: interactionConfig)
        if presentation.stage != interactionState.stage { presentation.stage = interactionState.stage }
        if presentation.pinned { presentation.pinned = false }
    }

    private func updateProximity() {
        let target = settings.interaction.proximity ? interactionState.pointer.proximity : 0
        // The closed island's shadow follows the pointer onto it even with proximity growth off.
        let shadowStale = geometry?.attachment == .island && !islandOpen
            && island.shadowed != (interactionState.pointer == .tab)
        guard target != proximity || shadowStale else { return }
        proximity = target
        layout()
    }

    /// Installs and removes the pointer and outside-click monitors as the notch is placed, opened and pinned.
    private func updateMonitors() {
        let isPlaced = running && geometry != nil
        if isPlaced != placed {
            placed = isPlaced
            interaction.placementChanged(placed: isPlaced)
        }
        // The island's window needs every move, wherever it is, to decide whether it takes the pointer's events; the
        // classic tab needs them only for proximity.
        let wantsPointer = isPlaced && (geometry?.attachment == .island ? expandedPanel.isVisible
                                        : settings.interaction.proximity && compactPanel.isVisible)
        if wantsPointer, pointerMonitors.isEmpty {
            // Global mouse monitors need no permission; they fire only when the pointer moves. The global ones also
            // see moves over the island window while it lets events through.
            let global = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                MainActor.assumeIsolated { self?.pointerMoved() }
            }
            let local = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                MainActor.assumeIsolated { self?.pointerMoved() }
                return event
            }
            // A file drag moves with the button down; the island must take it once it is over the shape, for Shelf.
            let dragged = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateIslandMouse() }
            }
            pointerMonitors = [global, local, dragged].compactMap { $0 }
        } else if !wantsPointer, !pointerMonitors.isEmpty {
            for monitor in pointerMonitors { NSEvent.removeMonitor(monitor) }
            pointerMonitors = []
        }
        let wantsOutside = isPlaced && interactionState.stage.showsPanel && !interactionState.pinned
            && settings.interaction.outsideClick
        if wantsOutside, outsideMonitors.isEmpty {
            let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
                [weak self] _ in MainActor.assumeIsolated { self?.send(.outsideClick) }
            }
            let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, let window = event.window, !self.isNotchWindow(window) else { return }
                    self.send(.outsideClick)
                }
                return event
            }
            outsideMonitors = [global, local].compactMap { $0 }
        } else if !wantsOutside, !outsideMonitors.isEmpty {
            for monitor in outsideMonitors { NSEvent.removeMonitor(monitor) }
            outsideMonitors = []
        }
    }

    private func isNotchWindow(_ window: NSWindow) -> Bool {
        var current: NSWindow? = window
        while let candidate = current {
            if candidate === compactPanel || candidate === expandedPanel { return true }
            current = candidate.parent
        }
        return false
    }

    private func pointerMoved() {
        updateIslandMouse()
        guard running, resizeDrag == nil, let tab = geometry?.compact else { return }
        // Most moves are far from the notch; skip them before any frame math.
        if interactionState.pointer == .away, NSEvent.mouseLocation.y < tab.minY - NotchProximity.radius { return }
        pointerChanged()
    }

    private func installLocalMonitors() {
        expandedPanel.unhandledKey = { [weak self] event in
            MainActor.assumeIsolated { self?.handleUnhandledKey(event) ?? false }
        }
        let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handleKey(event) == true } ? nil : event
        }
        let scroll = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.handleScroll(event) }
            return event
        }
        let press = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            MainActor.assumeIsolated { self?.handlePress(event) }
            return event
        }
        localMonitors = [keys, scroll, press].compactMap { $0 }
    }

    /// Esc collapses. While the open panel is key, ← and → and ⌘1–9 change modules; arrows stay with a text field.
    /// ⌘1–9 change modules before anything else sees them. Esc and ← → are left to the panel's responder chain, so a
    /// Cancel button, a text field, a focused grid or slider and a date picker handle them first; only keys nothing in
    /// the module used reach ``handleUnhandledKey(_:)``.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard running, let window = event.window, window === expandedPanel || window === compactPanel else { return false }
        if event.keyCode == 53, isTabWindow(window) { return escape() }
        guard window === expandedPanel, expandedPanel.isKeyWindow, presentation.module != nil, !closing else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == .command, let digit = event.charactersIgnoringModifiers.flatMap({ Int($0) }),
           let module = NotchModuleNavigation.module(forDigit: digit, in: settings.modules) {
            switchModule(to: module)
            return true
        }
        return false
    }

    /// A key that went through the open panel's responder chain unhandled: Esc collapses, ← → change modules.
    private func handleUnhandledKey(_ event: NSEvent) -> Bool {
        guard running else { return false }
        if event.keyCode == 53 { return escape() }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // The Music module's own keys (seek, tracks, play or pause, volume) come before module switching.
        if presentation.module == .music, expandedPanel.isKeyWindow, !closing,
           let key = NotchMusicKey.action(keyCode: event.keyCode, option: flags.contains(.option),
                                          otherModifiers: !flags.subtracting(.option).isEmpty),
           music.perform(key) { return true }
        guard flags.isEmpty, event.keyCode == 123 || event.keyCode == 124, // ← →
              expandedPanel.isKeyWindow, presentation.module != nil, !closing else { return false }
        moveModule(by: event.keyCode == 123 ? -1 : 1)
        return true
    }

    private func escape() -> Bool {
        guard !closing, interactionState.stage.showsPanel || interactionState.pending == .activate else { return false }
        send(.escape)
        return true
    }

    /// Two-finger swipes: down on the tab opens, up on the tab or the module strip closes, sideways on the open panel
    /// changes modules, and sideways on the closed tab while music plays skips a track (``NotchTrackSwipe``). A mouse
    /// wheel over the module strip changes modules. Events still reach the content.
    private func handleScroll(_ event: NSEvent) {
        guard running, settings.interaction.gestures, let window = event.window,
              window === compactPanel || window === expandedPanel, event.momentumPhase.isEmpty else { return }
        if event.hasPreciseScrollingDeltas {
            if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
                swipe.begin()
                if event.phase.contains(.mayBegin) || !scrollMayBegin {
                    releaseStretch()
                    beginTrackSwipe(on: window)
                }
            }
            scrollMayBegin = event.phase.contains(.mayBegin)
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                endTrackSwipe()
                return
            }
            guard event.phase.contains(.began) || event.phase.contains(.changed) else { return }
            let fingers = NotchSwipeRecognizer.fingers(deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY,
                                                       directionInverted: event.isDirectionInvertedFromDevice)
            if !trackSwipe.finished {
                if interactionState.stage.showsPanel || !isTabWindow(window) {
                    // The panel opened under the fingers: let go of the rubber band.
                    endTrackSwipe()
                } else if let step = trackSwipe.add(fingerX: fingers.x, fingerY: fingers.y) {
                    applyTrackSwipe(step)
                }
            }
            guard let direction = swipe.add(fingerX: fingers.x, fingerY: fingers.y) else { return }
            let onTab = isTabWindow(window)
            let onPanel = isPanelWindow(window)
            switch direction {
            case .down where onTab:
                send(.swipe(.down))
            case .up where onTab || inModuleStrip(event.locationInWindow, of: window):
                send(.swipe(.up))
            case .left where onPanel, .right where onPanel:
                moveModule(by: NotchModuleNavigation.offset(for: direction))
            default: break
            }
        } else if event.phase.isEmpty, isPanelWindow(window), inModuleStrip(event.locationInWindow, of: window) {
            let offset = NotchModuleNavigation.wheelOffset(deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY)
            if offset != 0 { moveModule(by: offset) }
        }
    }

    /// Arms the track swipe when two fingers touch the closed tab while the now-playing activity shows there. Hover
    /// waits until the fingers lift, so the panel doesn't open over the gesture.
    private func beginTrackSwipe(on window: NSWindow) {
        trackSwipe = NotchTrackSwipe()
        guard isTabWindow(window), !interactionState.stage.showsPanel, music.nowPlaying != nil,
              activities.activities(at: .now).prefix(NotchActivityLayout.maximumShown)
                  .contains(where: { $0.key == Self.nowPlayingActivityKey })
        else { return }
        trackSwipe.begin()
        trackSwipeSkipped = false
        send(.swipeBegan)
    }

    private func endTrackSwipe() {
        guard !trackSwipe.finished || interactionState.swiping else { return }
        if let step = trackSwipe.end() { applyTrackSwipe(step) }
        send(.swipeEnded(consumed: trackSwipeSkipped))
        trackSwipeSkipped = false
    }

    private static let nowPlayingActivityKey = "eave.media/nowPlaying"

    private func applyTrackSwipe(_ step: NotchTrackSwipe.Step) {
        switch step {
        case let .stretch(amount):
            // The rubber band is motion: without it the swipe still skips, with nothing stretching.
            guard geometry?.attachment == .island, shouldAnimate else { return }
            withAnimation(.interactiveSpring(response: 0.18, dampingFraction: 0.86)) { island.stretch = amount }
        case let .skip(direction):
            trackSwipeSkipped = true
            music.send(direction == .next ? .next : .previous)
            if settings.interaction.haptics {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            releaseStretch()
        case .release:
            releaseStretch()
        }
    }

    private func releaseStretch() {
        guard island.stretch != 0 else { return }
        withAnimation(shouldAnimate ? .spring(response: 0.34, dampingFraction: 0.6) : nil) { island.stretch = 0 }
    }

    /// The module strip's band at the top of the open panel. On the open island the tabs sit in the housing band's left
    /// ear when they fit, else in a row below it, so the region spans the band and that row. The island's open shape
    /// starts at its window's top, so the same band holds; it must also be over the shape.
    private func inModuleStrip(_ point: CGPoint, of window: NSWindow) -> Bool {
        guard isPanelWindow(window) else { return false }
        guard let geometry, geometry.attachment == .island else { return point.y >= window.frame.height - 46 }
        let x = window.frame.minX + point.x
        return x >= geometry.expanded.minX && x <= geometry.expanded.maxX
            && point.y >= window.frame.height - (geometry.housingBand + 46)
    }

    private func handlePress(_ event: NSEvent) {
        guard running else { return }
        if event.type == .leftMouseDown {
            // A press-and-hold opens the island under the pointer, so its release lands on the open panel.
            pressOnTab = isTabWindow(event.window)
            if pressOnTab { send(.pressBegan) }
            pressOnPreview = settings.click && isPanelWindow(event.window) && interactionState.stage.showsPanel
                && !interactionState.pinned && !closing
            return
        }
        if pressOnTab {
            pressOnTab = false
            send(.pressEnded)
        }
        if pressOnPreview {
            pressOnPreview = false
            // **Expand and pin on click** covers the open preview too: a click anywhere on it keeps it open, like a
            // click on the closed tab. It runs after the click reaches its button, which may already have pinned or
            // closed the panel, so nothing toggles twice.
            Task { @MainActor [weak self] in
                guard let self, self.running, self.interactionState.stage.showsPanel, !self.interactionState.pinned,
                      !self.closing else { return }
                self.setPinned(true)
            }
        }
    }

    private func moveModule(by offset: Int) {
        guard interactionState.stage.showsPanel,
              let next = NotchModuleNavigation.neighbor(of: presentation.module, in: settings.modules, offset: offset)
        else { return }
        switchModule(to: next)
    }

    /// Changes module and keeps the pin as it is. A peek becomes the full panel.
    private func switchModule(to module: NotchModule) {
        send(.open(pinned: interactionState.pinned), module: module)
    }

    /// The module the notch opens to. Hover and peeks never start with Camera; automatic hover also skips Music.
    func landingModule(forHover hover: Bool) -> NotchModule? {
        let visible = settings.modules
        if let landing = settings.interaction.landing, visible.contains(landing), !(hover && landing == .camera) {
            return landing
        }
        return hover ? visible.first { $0 != .camera && $0 != .music } : visible.first
    }

    /// A peek shows the top running activity's module, or the landing module.
    private func peekModule() -> NotchModule? {
        let running = activities.activities(at: .now).first { $0.priority >= .live }
        if let module = running?.module, module != .camera, settings.modules.contains(module) { return module }
        return landingModule(forHover: true)
    }

    private func revealFraction(for stage: NotchStage) -> CGFloat {
        switch stage {
        case .expanded: 1
        case .peek: geometry.map(peekFraction) ?? 1
        case .collapsed, .compact: 0
        }
    }

    // MARK: Opening and closing

    /// A click on the closed tab: pins it open, or closes it when pinned. **Clicking the notch opens** picks the module.
    func toggle() {
        let module = settings.interaction.clickAction == .openLanding
            ? landingModule(forHover: false) : presentation.module ?? landingModule(forHover: false)
        send(.click, module: module)
    }

    /// The global shortcut.
    func toggleFromShortcut() {
        guard running, settings.enabled, geometry != nil else { return }
        let wasOpen = interactionState.stage.showsPanel
        send(.toggle, module: presentation.module ?? landingModule(forHover: false))
        // Summoned from the keyboard, the panel takes the keyboard once it's on screen so Esc, ← → and ⌘1–9 work.
        // Hover and click opens leave focus with the active app (ADR 0017).
        keyWhenShown = !wasOpen && interactionState.stage.showsPanel
        if keyWhenShown { layout() }
    }

    func setPinned(_ pinned: Bool) {
        send(.pin(pinned), module: presentation.module ?? landingModule(forHover: false))
    }

    /// Hides the notch for `interval`, from the quick-actions menu. It returns on its own, or from Settings.
    func hideTemporarily(for interval: TimeInterval = 3600) {
        unhide?.cancel()
        presentation.hiddenUntil = Date.now.addingTimeInterval(interval)
        closeImmediately()
        unhide = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(interval), tolerance: .seconds(5)) } catch { return }
            self?.showAgain()
        }
    }

    func showAgain() {
        unhide?.cancel()
        unhide = nil
        presentation.hiddenUntil = nil
        layout()
    }

    /// Opens the notch to `module`, for code outside the shell: activity clicks, the drag-enter hook in
    /// NotchInteraction.swift and `eave://` routes. A pinned panel stays open until dismissed; an unpinned one
    /// behaves like a hover preview and collapses when the pointer leaves. Neither takes keyboard focus from the
    /// active app until a text field is clicked. Returns false, and does nothing, when the notch is off or not placed
    /// on any display, or the person has hidden the module.
    @discardableResult
    func show(module: NotchModule, pinned: Bool = true) -> Bool {
        guard running, settings.enabled, geometry != nil, settings.modules.contains(module) else { return false }
        select(module, pinned: pinned)
        return true
    }

    /// A click on one of the closed tab's activities: opens its module pinned, or closes the panel when that module
    /// is already pinned open. Activities without a visible module behave like a click on the tab, and so does every
    /// activity when **Clicking the notch opens** is the landing module.
    func activate(_ activity: NotchActivity) {
        guard let module = activity.module, settings.modules.contains(module),
              settings.interaction.clickAction == .expand else {
            toggle()
            return
        }
        guard !interactionState.consumeHeldClick(), settings.click else { return }
        if presentation.pinned, presentation.module == module { send(.dismiss) }
        else { send(.open(pinned: true), module: module) }
    }

    /// Shows `module`. Pinned by default, which a module strip click implies.
    func select(_ module: NotchModule, pinned: Bool = true) {
        send(.open(pinned: pinned), module: module)
    }

    /// A file drag that opened Shelf left the notch or ended: keep the preview only if the pointer is on it.
    func fileDragFinished() {
        guard interactionState.stage.showsPanel, !interactionState.pinned, presentation.module == .shelf else { return }
        if pointerOnPanel || pointerOnTab { pointerChanged(force: true) } else { send(.dismiss) }
    }

    /// The closed tab, a band below the housing, and the open panel.
    func dragActivationRegionContains(_ point: CGPoint) -> Bool {
        guard let geometry else { return false }
        let tab = geometry.compact.insetBy(dx: -16, dy: -16)
        let band = CGRect(x: geometry.expanded.midX - 170, y: geometry.compact.minY - 64, width: 340,
                          height: geometry.compact.height + 64)
        // The panel's full frame, not its current reveal, so a fast drag doesn't fall outside while it opens.
        let panel = presentation.module != nil ? geometry.expanded.insetBy(dx: -8, dy: -8) : .null
        return tab.contains(point) || band.contains(point) || panel.contains(point)
    }

    func sizeExpandedModule(_ module: NotchModule, height: CGFloat) {
        guard presentation.module == module, !closing, moduleHeights[module] != height else { return }
        moduleHeights[module] = height
        if settings.sizes[module.rawValue] == nil, resizeDrag == nil { layout() }
    }

    private func handleResize(_ event: NotchResizeEvent) {
        switch event {
        case let .began(point, corner):
            guard let geometry, fraction == 1, !closing, presentation.module != nil else { return }
            interactionTimer?.cancel()
            interactionTimer = nil
            interactionState.cancelPending()
            reveal.stop()
            cancelInterpolation()
            // The drag works in module sizes, without the island's housing band.
            let shown = geometry.attachment == .island ? geometry.expanded.size : expandedPanel.frame.size
            resizeDrag = NotchResizeDrag(corner: corner, pointer: point, geometry: geometry,
                                         displayedSize: CGSize(width: shown.width,
                                                               height: shown.height - geometry.housingBand))
        case let .moved(point):
            guard let previous = resizeDrag?.size else { return }
            resizeDrag?.move(to: point)
            if resizeDrag?.size != previous { layout() }
        case .ended:
            defer { expandedSurface?.restoreCursor(); pointerChanged(force: true) }
            guard let drag = resizeDrag else { return }
            resizeDrag = nil
            if drag.didMove, let module = presentation.module {
                // The width is shared by every module; the height is this module's.
                settings.openWidth = drag.size.width
                settings.sizes[module.rawValue] = NotchPanelSize(width: drag.size.width, height: drag.size.height)
            }
            layout()
        }
    }

    private func refreshMusicObservation() {
        guard !closing, let module = presentation.module, module == .music || module.layout.showsNowPlaying,
              settings.modules.contains(.music) else {
            music.stop()
            return
        }
        music.show(preferred: settings.player, nowPlayingOnly: module != .music)
    }

    func close() {
        if resizeDrag != nil {
            dismissModules()
            layout()
            return
        }
        send(.dismiss)
    }

    private var shouldAnimate: Bool {
        settings.animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Springs the reveal to `target` (0, a peek's fraction or 1) from wherever it is now, so collapsed, peek and
    /// expanded morph into each other seamlessly. The island hands the change to SwiftUI's springs; the floating panel
    /// is driven on the display link.
    private func animate(to target: CGFloat) {
        if target == 0, fraction == 0 {
            finishReveal(at: 0)
            return
        }
        if !reveal.isRunning, !closing, fraction == target {
            layout()
            return
        }
        // Already springing there: keep the motion rather than restarting it.
        if reveal.isRunning, revealTarget == target { return }
        if geometry?.attachment == .island {
            animateIsland(to: target)
            return
        }
        reveal.stop()
        closing = target == 0
        revealTarget = target
        if closing { expandedSurface?.gripsVisible = false }
        guard shouldAnimate else {
            finishReveal(at: target)
            return
        }

        if fraction == 0 {
            fraction = 0.01
            layout()
        }
        let start = fraction
        let opening = target > start
        let spring = self.spring
        let duration = spring.duration(from: start, to: target)
        // Keep the SwiftUI surface full-size and clip it with the moving window edge, one step per display frame.
        // The compact panel and its tracking region stay in their original frame.
        let started = reveal.start(on: screen, duration: duration) { [weak self] elapsed in
            guard let self else { return false }
            guard elapsed < duration else {
                self.finishReveal(at: target)
                return false
            }
            let eased = spring.progress(elapsed: elapsed, duration: duration, opening: opening)
            self.fraction = max(0.01, start + (target - start) * eased)
            self.layout()
            return true
        }
        if !started { finishReveal(at: target) }
    }

    /// The island's opening or closing: one target change inside a SwiftUI spring (ADR 0022). Opening takes the
    /// target state at once, so the content, the keyboard and the pointer all see the open island while the shape
    /// grows; closing keeps the module until the spring has done its visible work, then dismisses it.
    private func animateIsland(to target: CGFloat) {
        let opening = target > 0
        if !opening, closing { return }
        islandSettle?.cancel()
        islandGeneration &+= 1
        islandOpenSettled = false
        expandedSurface?.gripsVisible = false
        closing = !opening
        revealTarget = target
        guard shouldAnimate else {
            finishReveal(at: target)
            return
        }
        if opening { fraction = target }
        pendingIslandMotion = opening ? .open : .close
        layout()
        let response = spring.island(opening: opening).response
        let generation = islandGeneration
        islandSettle = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(response), tolerance: .milliseconds(20)) } catch { return }
            guard let self, generation == self.islandGeneration else { return }
            self.islandSettle = nil
            if opening {
                self.islandOpenSettled = true
                self.layout()
            } else if self.closing {
                self.finishReveal(at: 0)
            }
        }
    }

    private func finishReveal(at target: CGFloat) {
        reveal.stop()
        if target > 0 {
            fraction = target
            closing = false
            if geometry?.attachment == .island { islandOpenSettled = true }
        } else {
            dismissModules(resettingInteraction: false)
            _ = interactionState.handle(.retracted, config: interactionConfig)
        }
        layout()
    }

    func closeImmediately() {
        dismissModules()
        pendingIslandMotion = IslandMotion.none
        layout()
    }

    private func dismissModules(resettingInteraction: Bool = true) {
        cancelInterpolation()
        reveal.stop()
        camera.stop()
        music.stop()
        expandedSurface?.gripsVisible = false
        if resizeDrag != nil { expandedSurface?.restoreCursor() }
        resizeDrag = nil
        fraction = 0
        revealTarget = 0
        closing = false
        islandSettle?.cancel()
        islandSettle = nil
        islandGeneration &+= 1
        islandOpenSettled = false
        // The island's window stays on screen once closed, so it gives the keyboard back to the active app.
        if geometry?.attachment == .island { releaseInput() }
        if presentation.revealProgress != 0 { presentation.revealProgress = 0 }
        presentation.pinned = false
        presentation.module = nil
        if resettingInteraction { resetInteraction() }
    }

    /// Makes the open panel key so a text field can take typing, without activating Eave. Modules call this when
    /// a field is about to be used; opening or pinning the notch never does, so the active app keeps keyboard focus.
    /// Clicking a text field also makes the panel key on its own (`becomesKeyOnlyIfNeeded`).
    func acquireInput() {
        guard expandedPanel.isVisible else { return }
        expandedPanel.becomesKeyOnlyIfNeeded = false
        expandedPanel.makeKey()
        expandedPanel.becomesKeyOnlyIfNeeded = true
    }

    /// The 2.5 name for ``acquireInput()``.
    func focusInput() { acquireInput() }

    /// Gives up key status after a text field finishes editing, without closing the panel, so the app that was active
    /// gets keyboard focus back. Ends editing first so the field commits. Ordering the panel out and straight back is
    /// the public way to resign key for a nonactivating panel; the occlusion check ignores that brief change.
    func releaseInput() {
        expandedPanel.becomesKeyOnlyIfNeeded = true
        guard expandedPanel.isKeyWindow, expandedPanel.isVisible else { return }
        expandedPanel.makeFirstResponder(nil)
        inputReleased = CACurrentMediaTime()
        expandedPanel.orderOut(nil)
        expandedPanel.orderFrontRegardless()
    }

    func open(_ page: WorkspacePage, task: FocusTaskLink? = nil) {
        close()
        openWorkspace?(page, task)
    }

    // MARK: Guided tour (ADR 0030)

    /// Where the notch is placed right now and on which display, for the guided tour's coach marks. Nil while it is
    /// off, hidden, in a full-screen Space it doesn't join, or not placed on any display. The geometry's frames are
    /// the layout's targets, so they don't move with the island's spring.
    var tourPlacement: (geometry: NotchGeometry, screen: NSScreen)? {
        guard running, let geometry, let screen else { return nil }
        return (geometry, screen)
    }
}

@Observable @MainActor
final class NotchPresentation {
    var module: NotchModule?
    /// Whether the last module switch moved forward in the strip's order. Set with `module`, before it changes, so
    /// both the incoming and the outgoing module slide the same way.
    var moduleSwitchForward = true
    var pinned = false
    /// How far the notch is open, from the interaction state machine.
    var stage: NotchStage = .collapsed
    var attachment: NotchGeometry.Attachment = .detached
    /// Island (ADR 0022): the width of the hardware housing the closed island wraps, 0 when there is none. The left
    /// ear ends this far left of the island's center and the right ear starts this far right, each by half.
    var housingWidth: CGFloat = 0
    /// Island (ADR 0022): the hardware top inset (menu bar height at the housing), 0 when unnotched.
    var housingHeight: CGFloat = 0
    /// Island (ADR 0022): how far the island has morphed open, 0 closed to 1 fully open, sampled each display frame
    /// during the reveal. Expanded content stages its entrance from it. Exactly 1 once a peek or the full panel
    /// settles (a peek counts as open), exactly 0 when closed, and it snaps with Reduce Motion or **Animate** off.
    /// While opening it never falls; while closing it falls continuously from wherever the close began. It stays
    /// within 0…1: the opening spring's brief overshoot moves only the shape, not this value. Also set on unnotched
    /// displays, for the floating panel's reveal.
    var revealProgress: CGFloat = 0
    /// For `.island`, the widest each ear may be on the current display
    /// (``NotchGeometry/maximumEarWidth(screen:topInset:left:right:)``): the closed island, its margin and shoulders
    /// stay within the menu bar areas on both sides of the housing. Infinite for the floating tab on an unnotched
    /// display. Wider ears are clamped, never detached.
    var compactMaximumWidth: CGFloat = .infinity
    /// Set by **Hide Notch for 1 Hour**. The notch is hidden until then.
    var hiddenUntil: Date?
    /// The closed tab is on screen and not covered. False while the notch is off, unplaced, in a full-screen Space,
    /// hidden for an hour, hidden by **Show only when an activity is running**, covered, or replaced by the floating
    /// panel on an unnotched display. Providers that poll observe it to stop while the tab can't be seen; pass them
    /// `controller.presentation`, which doesn't retain the controller.
    var compactTabVisible = false
    /// Auto privacy mode (Atoll/Veylit wave): true while the screen is shared, mirrored or recorded, or while privacy
    /// is forced on. Surfaces hide titles, previews and clipboard or note text while it's set.
    var privacyActive = false
}

/// Runs one animation step per display refresh through the screen's display link, so motion stays in phase with the
/// display instead of a sleep loop. A watchdog finishes the animation if the display stops delivering frames.
@MainActor
private final class NotchDisplayDriver: NSObject {
    private var link: CADisplayLink?
    private var step: ((TimeInterval) -> Bool)?
    private var began: CFTimeInterval = 0
    private var generation = 0
    private var watchdog: Task<Void, Never>?

    var isRunning: Bool { link != nil }

    /// Starts calling `step` with the elapsed seconds until it returns false. Returns false when no display is
    /// available, in which case the caller applies the final state itself.
    @discardableResult
    func start(on screen: NSScreen?, duration: TimeInterval, step: @escaping (TimeInterval) -> Bool) -> Bool {
        stop()
        guard let screen = screen ?? NSScreen.main else { return false }
        generation += 1
        let current = generation
        self.step = step
        began = CACurrentMediaTime()
        let link = screen.displayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(duration + 0.5)) } catch { return }
            guard let self, self.generation == current, self.link != nil else { return }
            // The step finishes the animation once the elapsed time passes the duration.
            self.advance(generation: current)
        }
        return true
    }

    func stop() {
        link?.invalidate()
        link = nil
        step = nil
        watchdog?.cancel()
        watchdog = nil
    }

    @objc private func frame(_ link: CADisplayLink) { advance(generation: generation) }

    private func advance(generation current: Int) {
        guard let step else { stop(); return }
        let more = step(CACurrentMediaTime() - began)
        // A step may stop this driver and start a new animation; only stop the animation that just ran.
        if !more, generation == current { stop() }
    }
}

/// Hosts one panel's SwiftUI content and tracks the pointer. The closed tab's surface is also registered for file
/// drags, as a backup to the drag monitors in NotchInteraction.swift; it never accepts the drop itself.
private final class NotchSurface: NSView {
    enum Outline: Equatable {
        /// A rounded rectangle. Attached panels round only the corners away from the screen edge.
        case rounded(radius: CGFloat, bottomOnly: Bool)
    }

    private let host: NSView
    private let pointerChanged: () -> Void
    private var tracking: NSTrackingArea?
    private var dragEntered: (() -> Void)?
    private var dragEnded: (() -> Void)?
    /// Rounds the visible edge, so a peek and every reveal frame keep their corners. Transparent corners pass clicks
    /// through to whatever is underneath. The island draws its own shape in SwiftUI and has none.
    var outline: Outline? {
        didSet { if oldValue != outline { applyOutline() } }
    }
    /// Where the resize grips sit, in this view's coordinates: the island's open shape inside its larger fixed
    /// window. Nil puts them at the bounds' bottom corners.
    var gripArea: CGRect? {
        didSet { if oldValue != gripArea { needsLayout = true } }
    }
    private var resizeHandles: [NotchResizeHandle] = []
    var gripsVisible = false {
        didSet {
            guard gripsVisible != oldValue else { return }
            for handle in resizeHandles {
                handle.isHidden = !gripsVisible
                window?.invalidateCursorRects(for: handle)
            }
        }
    }
    var fullSize: CGSize? {
        didSet { if oldValue != fullSize { needsLayout = true } }
    }

    init(host: NSView, pointerChanged: @escaping () -> Void) {
        self.host = host
        self.pointerChanged = pointerChanged
        super.init(frame: .zero)
        clipsToBounds = true
        addSubview(host)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    private func applyOutline() {
        wantsLayer = true
        guard let layer else { return }
        guard case let .rounded(radius, bottomOnly) = outline else {
            layer.cornerRadius = 0
            return
        }
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        // The layer of a flipped view is geometry-flipped, so its bottom is max Y.
        let bottom: CACornerMask = layer.contentsAreFlipped()
            ? [.layerMinXMaxYCorner, .layerMaxXMaxYCorner] : [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        layer.maskedCorners = bottomOnly
            ? bottom : [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    }

    func acceptFileDrags(entered: @escaping () -> Void, ended: @escaping () -> Void) {
        dragEntered = entered
        dragEnded = ended
        registerForDraggedTypes([.fileURL])
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.types?.contains(.fileURL) == true { dragEntered?() }
        // Only a sensor: Shelf opens below and takes the drop.
        return []
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) { dragEnded?() }

    func installResizeHandles(send: @escaping (NotchResizeEvent) -> Void) {
        resizeHandles = NotchResizeDrag.Corner.allCases.map { NotchResizeHandle(corner: $0, send: send) }
        for handle in resizeHandles {
            handle.isHidden = !gripsVisible
            addSubview(handle, positioned: .above, relativeTo: host)
        }
    }

    func restoreCursor() {
        guard let window else { return }
        let pointer = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        let grip = resizeHandles.first { !$0.isHidden && $0.frame.contains(pointer) }
        for handle in resizeHandles {
            handle.isDragging = false
            window.invalidateCursorRects(for: handle)
        }
        (grip?.resizeCursor ?? .arrow).set()
    }

    override func layout() {
        super.layout()
        let frame = CGRect(origin: .zero, size: fullSize ?? bounds.size)
        if host.frame != frame { host.frame = frame }
        let grips = gripArea ?? bounds
        for handle in resizeHandles {
            let corner = handle.frame(in: grips)
            if handle.frame != corner {
                handle.frame = corner
                window?.invalidateCursorRects(for: handle)
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { pointerChanged() }
    override func mouseExited(with event: NSEvent) { pointerChanged() }
}

private enum NotchResizeEvent {
    case began(CGPoint, NotchResizeDrag.Corner)
    case moved(CGPoint)
    case ended
}

private final class NotchResizeHandle: NSView {
    private let corner: NotchResizeDrag.Corner
    private let send: (NotchResizeEvent) -> Void
    private var tracking: NSTrackingArea?
    var isDragging = false
    private var isLeft: Bool { corner == .bottomLeft }
    var resizeCursor: NSCursor {
        .frameResize(position: isLeft ? .bottomLeft : .bottomRight, directions: .all)
    }

    init(corner: NotchResizeDrag.Corner, send: @escaping (NotchResizeEvent) -> Void) {
        self.corner = corner
        self.send = send
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    func frame(in container: CGRect) -> CGRect {
        // Narrow enough that content inset 20 points from the body's side (ADR 0022, "Open panel") stays clickable.
        let width: CGFloat = 30
        let bottomInset: CGFloat = 0
        let height = NotchController.resizeClearance - bottomInset
        let inset: CGFloat = 0
        return CGRect(x: isLeft ? container.minX + inset : container.maxX - width - inset,
                      y: container.maxY - height - bottomInset, width: width, height: height)
    }

    override func resetCursorRects() {
        if !isHidden { addCursorRect(visibleRect, cursor: resizeCursor) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let region = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .cursorUpdate],
                                    owner: self, userInfo: nil)
        addTrackingArea(region)
        tracking = region
    }

    override func cursorUpdate(with event: NSEvent) {
        if !isHidden { resizeCursor.set() }
    }

    override func mouseEntered(with event: NSEvent) {
        if !isHidden { resizeCursor.set() }
    }

    override func mouseExited(with event: NSEvent) {
        if !isDragging, !isHidden { NSCursor.arrow.set() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let grip = NSBezierPath()
        func mirror(_ x: CGFloat) -> CGFloat { isLeft ? bounds.width - x : x }
        grip.move(to: CGPoint(x: mirror(14), y: 6))
        grip.line(to: CGPoint(x: mirror(23), y: 15))
        grip.move(to: CGPoint(x: mirror(20), y: 6))
        grip.line(to: CGPoint(x: mirror(24), y: 10))
        grip.lineWidth = 1
        grip.lineCapStyle = .round
        NSColor.systemGray.withAlphaComponent(0.65).setStroke()
        grip.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        isDragging = true
        resizeCursor.set()
        send(.began(screenPoint(of: event), corner))
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        resizeCursor.set()
        send(.moved(screenPoint(of: event)))
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        send(.moved(screenPoint(of: event)))
        isDragging = false
        send(.ended)
    }

    private func screenPoint(of event: NSEvent) -> CGPoint {
        if let point = event.cgEvent?.location { return point }
        let pointer = NSEvent.mouseLocation
        return CGPoint(x: pointer.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - pointer.y)
    }
}

private final class NotchPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isFloatingPanel = true
        level = .floating
        animationBehavior = .none
    }

    /// Keys that reached the end of the responder chain unhandled. Returns true when it used the key.
    var unhandledKey: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if unhandledKey?(event) != true { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) {
        guard let event = NSApp.currentEvent, event.type == .keyDown, unhandledKey?(event) == true else {
            super.cancelOperation(sender)
            return
        }
    }
}
