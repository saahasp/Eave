import AppKit
import EaveDomain
import Observation
import SwiftUI

/// The guided on-screen tour (ADR 0030). One per app, created in ``ProductivityApp``'s initializer and shared through
/// the SwiftUI environment. Call ``start(onFinish:)`` from anywhere on the main actor: setup's "Show me around", the
/// Help menu and the menu bar extra all do.
///
/// While it runs, every display gets a borderless, non-activating overlay panel above the menu bar that ignores the
/// pointer, so the real notch, menu bar and windows underneath keep working. Only the step card takes clicks: the
/// card's display flips its panel to accept events while the pointer is over the card. Steps advance by themselves
/// when the person does what the card asks, observed from ``NotchPresentation`` and ``CommandPanelController``; every
/// step also has Next, and gesture steps Show Me, which does the gesture for them. Steps that show the open notch
/// (each module, the header buttons) open and pin it themselves, and the notch is put back as the tour found it when
/// the tour ends. Nothing polls: the controller reacts to observation, pointer moves and a few notifications, and
/// stops all of them when the tour ends. Esc, Skip tour, and a safety timeout always end it.
@MainActor @Observable
final class GuidedTourController {
    /// Whether the tour is on screen.
    private(set) var isRunning = false

    @ObservationIgnored private let notch: NotchController?
    @ObservationIgnored private let commandBar: CommandPanelController
    @ObservationIgnored private var state: GuidedTourState?
    @ObservationIgnored private var surface: GuidedTourSurface = .off
    @ObservationIgnored private var overlays: [Overlay] = []
    /// The display the card is on.
    @ObservationIgnored private var tourScreen: CGRect = .zero
    /// The card's frame in screen coordinates, for deciding when its panel takes the pointer.
    @ObservationIgnored private var cardOnScreen: CGRect = .null
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var idle: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var teardown: Task<Void, Never>?
    /// Bumped on every start and end, so observation callbacks from an earlier run do nothing.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var celebration = 0
    @ObservationIgnored private var celebrationPoint: CGPoint?
    @ObservationIgnored private var onFinish: ((GuidedTourEnding) -> Void)?
    @ObservationIgnored private var announced: GuidedTourStep?
    /// The last card measured and its size; measuring builds a hosting view, so it happens once per step and state.
    @ObservationIgnored private var measured: (card: GuidedTourCard, index: Int, waiting: Bool, size: CGSize)?
    /// The step whose ``GuidedTourNotchNeed`` was last applied, so each step drives the notch once.
    @ObservationIgnored private var drivenStep: (index: Int, step: GuidedTourStep)?
    /// How the notch was when the tour started, and whether the tour has opened or pinned it since.
    @ObservationIgnored private var notchBefore: GuidedTourSignals?
    @ObservationIgnored private var droveNotch = false

    private struct Overlay {
        let panel: GuidedTourPanel
        let stage: GuidedTourStage
        let screen: CGRect
    }

    /// - Parameters:
    ///   - notch: the app's notch controller, whose placement and presentation the tour follows. Nil plans the tour
    ///     as if the notch were off.
    ///   - commandBar: the command bar, which the tour can open and whose visibility advances its step.
    init(notch: NotchController?, commandBar: CommandPanelController) {
        self.notch = notch
        self.commandBar = commandBar
    }

    // MARK: Starting and ending

    /// Starts the tour from its first step, or restarts it when it is already running. `onFinish` runs once when it
    /// ends for any reason: finished, skipped, Esc, the safety timeout, or the session going away.
    func start(onFinish: ((GuidedTourEnding) -> Void)? = nil) {
        if isRunning { end(.cancelled) }
        teardown?.cancel()
        teardown = nil
        removeOverlays()
        generation += 1
        self.onFinish = onFinish
        surface = currentSurface()
        state = GuidedTourState(cards: cards(for: surface), signals: signals)
        notchBefore = signals
        droveNotch = false
        drivenStep = nil
        celebration = 0
        celebrationPoint = nil
        announced = nil
        measured = nil
        isRunning = true
        buildOverlays()
        installMonitors()
        observe()
        refresh(animated: false)
        for overlay in overlays {
            overlay.panel.orderFrontRegardless()
            withAnimation(reduceMotion ? .linear(duration: 0.2) : .easeOut(duration: 0.35)) { overlay.stage.visible = true }
        }
        // Key, so Esc and Return reach the card without activating Eave over the app the person is in.
        overlays.first { $0.screen == tourScreen }?.panel.makeKey()
        resetIdle()
    }

    /// Ends the tour. Safe to call at any time and more than once.
    func end(_ reason: GuidedTourEnding = .cancelled) {
        guard isRunning else { return }
        state?.end(reason)
        isRunning = false
        generation += 1
        idle?.cancel()
        idle = nil
        refreshTask?.cancel()
        refreshTask = nil
        removeMonitors()
        restoreNotch()
        // The panels let the pointer through at once, then fade out, so nothing is ever left blocking the screen.
        for overlay in overlays {
            overlay.panel.ignoresMouseEvents = true
            withAnimation(reduceMotion ? .linear(duration: 0.15) : .easeIn(duration: 0.25)) { overlay.stage.visible = false }
        }
        if reason == .finished || reason == .skipped {
            announce(reason == .finished ? "Tour finished." : "Tour ended.")
        }
        let finish = onFinish
        onFinish = nil
        teardown = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            self?.removeOverlays()
        }
        finish?(reason)
    }

    // MARK: Buttons

    private func next() {
        guard isRunning, var state else { return }
        let moved = state.next(signals)
        self.state = state
        guard moved else {
            end(state.ending ?? .finished)
            return
        }
        stepChanged()
    }

    private func back() {
        guard isRunning, var state, state.back(signals) else { return }
        self.state = state
        stepChanged()
    }

    private func perform(_ action: GuidedTourAction) {
        guard isRunning, let notch else {
            if action == .openCommandBar { commandBar.show() }
            return
        }
        resetIdle()
        switch action {
        case .showMe:
            showMe(notch)
        case .turnOnNotch:
            let settings = notch.settings
            settings.enabled = true
            // Without a built-in notch the notch only shows when unnotched displays are allowed.
            if !NSScreen.screens.contains(where: { $0.safeAreaInsets.top > 0 }) { settings.external = true }
            if notch.presentation.hiddenUntil != nil { notch.showAgain() }
            scheduleRefresh(replanning: true)
        case .openCommandBar:
            commandBar.show()
        case .openToday:
            notch.openWorkspace?(.today, nil)
        }
    }

    private func stepChanged() {
        celebrationPoint = nil
        resetIdle()
        refresh(animated: true)
    }

    // MARK: Driving the notch

    /// Show Me: the step's gesture, done for the person. Opening uses the same preview a hover would; pinning pins it.
    private func showMe(_ notch: NotchController) {
        guard let state else { return }
        switch state.card.step {
        case .notch:
            let hover = notch.settings.hover
            guard let module = notch.landingModule(forHover: hover) ?? notch.settings.modules.first else { return }
            // Without hover, a click would have opened it pinned; with hover, it opens as the preview the pin step uses.
            if notch.show(module: module, pinned: !hover) { droveNotch = true }
        case .pin:
            notch.setPinned(true)
            droveNotch = true
        default:
            break
        }
    }

    /// Opens, pins, switches or closes the notch for the step on screen, once per step. Module steps switch to their
    /// module, so Next walks through the strip even when the person doesn't click a tab.
    private func driveNotch() {
        guard let notch, let state, isRunning else { return }
        if let drivenStep, drivenStep.index == state.index, drivenStep.step == state.card.step { return }
        drivenStep = (state.index, state.card.step)
        let presentation = notch.presentation
        switch state.card.notch {
        case .any:
            break
        case let .open(requested):
            let visible = notch.settings.modules
            let module = requested.flatMap(NotchModule.init(rawValue:)).flatMap { visible.contains($0) ? $0 : nil }
                ?? presentation.module.flatMap { visible.contains($0) ? $0 : nil }
                ?? notch.landingModule(forHover: false)
            guard let module else { return }
            droveNotch = true
            if !(signals.notchOpen && presentation.pinned && presentation.module == module) {
                notch.show(module: module, pinned: true)
            }
        case .closed:
            if signals.notchOpen { notch.close() }
        }
    }

    /// Puts the notch back as the tour found it, if the tour opened or pinned it: closed if it was closed, else on its
    /// module with its pin. A notch the person already closed stays closed.
    private func restoreNotch() {
        defer {
            droveNotch = false
            notchBefore = nil
            drivenStep = nil
        }
        guard droveNotch, let notch, let before = notchBefore, signals.notchOpen else { return }
        guard before.notchOpen, let module = before.module.flatMap(NotchModule.init(rawValue:)),
              notch.settings.modules.contains(module) else {
            notch.close()
            return
        }
        notch.show(module: module, pinned: true)
        if !before.pinned { notch.setPinned(false) }
    }

    // MARK: Plan and signals

    private var signals: GuidedTourSignals {
        let presentation = notch?.presentation
        let module = presentation?.module
        return GuidedTourSignals(notchOpen: module != nil && presentation?.stage.showsPanel == true,
                                 pinned: presentation?.pinned == true, module: module?.rawValue,
                                 commandBarOpen: commandBar.isShowing)
    }

    /// What the notch can show on this Mac, from its settings and the connected displays rather than its momentary
    /// placement, so a full-screen Space or a closed island doesn't change the plan.
    private func currentSurface() -> GuidedTourSurface {
        guard let notch else { return .off }
        let settings = notch.settings
        let notched = NSScreen.screens.contains { $0.safeAreaInsets.top > 0 }
        let placeable = !settings.modules.isEmpty && notch.presentation.hiddenUntil == nil && (notched || settings.external)
        return GuidedTourSurface.resolve(enabled: settings.enabled, placed: placeable, island: notched)
    }

    private func cards(for surface: GuidedTourSurface) -> [GuidedTourCard] {
        let shortcut = commandBar.shortcut == .disabled ? nil : commandBar.shortcut.title
        guard let notch else { return GuidedTourPlan.cards(surface: surface, shortcut: shortcut) }
        let settings = notch.settings
        return GuidedTourPlan.cards(GuidedTourOptions(
            surface: surface, shortcut: shortcut, modules: settings.modules.map(\.rawValue), hover: settings.hover,
            click: settings.click, gestures: settings.interaction.gestures,
            pressAndHold: settings.interaction.pressAndHold))
    }

    /// Re-arms itself after each change. Changes land on the next main-actor turn, after the notch has laid out.
    private func observe() {
        let run = generation
        withObservationTracking {
            _ = signals
            if let notch {
                _ = notch.presentation.attachment
                _ = notch.presentation.housingWidth
                _ = notch.presentation.hiddenUntil
                _ = notch.settings.enabled
                _ = notch.settings.external
                _ = notch.settings.modules
                _ = notch.settings.hover
                _ = notch.settings.click
                _ = notch.settings.interaction.gestures
                _ = notch.settings.interaction.pressAndHold
                _ = notch.presentation.privacyActive
            }
            _ = commandBar.shortcut
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, self.generation == run else { return }
                self.signalsChanged()
                self.observe()
            }
        }
    }

    private func signalsChanged() {
        guard isRunning, var state else { return }
        let finished = state.card
        let scene = scene()
        if state.observe(signals) {
            self.state = state
            celebration += 1
            celebrationPoint = GuidedTourResolver.celebrationPoint(for: finished.target, scene: scene)
            resetIdle()
            refresh(animated: true)
            return
        }
        replanIfNeeded()
        refresh(animated: true)
    }

    private func replanIfNeeded() {
        guard var state else { return }
        let surface = currentSurface()
        let cards = cards(for: surface)
        guard surface != self.surface || cards != state.cards else { return }
        self.surface = surface
        state.replan(cards, signals: signals)
        self.state = state
    }

    /// Display, Space and notch-setting changes settle over a moment; refresh after it.
    private func scheduleRefresh(replanning: Bool = false) {
        refreshTask?.cancel()
        let run = generation
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled, self.isRunning, self.generation == run else { return }
            if replanning { self.replanIfNeeded() }
            self.refresh(animated: true)
        }
    }

    // MARK: Layout

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// The display the card goes on: the notch's, else the one with the menu bar.
    private func cardScreen() -> NSScreen? {
        notch?.tourPlacement?.screen ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func scene() -> GuidedTourScene {
        let screen = cardScreen()
        let frame = screen?.frame ?? tourScreen
        let placement = notch?.tourPlacement
        let geometry = placement.flatMap { $0.screen.frame == frame ? $0.geometry : nil }
        let menuBar = screen.map(Self.menuBarHeight) ?? 24
        return GuidedTourScene(screen: frame, menuBarHeight: menuBar, geometry: geometry, open: signals.notchOpen,
                               statusItem: Self.statusItem(on: frame, menuBarHeight: menuBar),
                               commandBar: commandBar.isShowing ? commandBar.frameOnScreen : nil,
                               modules: notch?.settings.modules.map(\.rawValue) ?? [],
                               privacy: notch?.presentation.privacyActive == true)
    }

    private func refresh(animated: Bool) {
        guard isRunning else { return }
        driveNotch()
        guard let state else { return }
        let scene = scene()
        if scene.screen != tourScreen, !scene.screen.isEmpty {
            // The notch moved to another display, or the displays changed.
            tourScreen = scene.screen
            if !overlays.contains(where: { $0.screen == tourScreen }) { rebuildOverlays() }
        }
        let card = state.card
        let waiting = state.waiting(signals)
        let draft = GuidedTourFrame(card: card, index: state.index, count: state.cards.count, cardRect: .zero,
                                    waiting: waiting)
        let size: CGSize
        if let measured, measured.card == card, measured.index == state.index, measured.waiting == waiting {
            size = measured.size
        } else {
            size = Self.measure(draft)
            measured = (card, state.index, waiting, size)
        }
        let frame = GuidedTourResolver.frame(card: card, index: state.index, count: state.cards.count,
                                             waiting: waiting, scene: scene, cardSize: size,
                                             celebration: celebration, celebrationPoint: celebrationPoint)
        cardOnScreen = GuidedTourSpace.screen(frame.cardRect, in: scene.screen)
        let animation: Animation? = !animated ? nil
            : reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.6, bounce: 0.2)
        for overlay in overlays {
            let target = overlay.screen == scene.screen ? frame : nil
            if overlay.stage.frame != target {
                withAnimation(animation) { overlay.stage.frame = target }
            }
        }
        updatePointer()
        if announced != card.step {
            announced = card.step
            announce("Step \(state.index + 1) of \(state.cards.count). \(card.title). \(card.message)")
        }
    }

    /// The card's size at its fixed width, as SwiftUI lays it out.
    static func measure(_ frame: GuidedTourFrame) -> CGSize {
        let host = NSHostingView(rootView: GuidedTourCardView(frame: frame, actions: GuidedTourActions())
            .frame(width: GuidedTourCardView.width)
            .fixedSize(horizontal: false, vertical: true))
        let size = host.fittingSize
        return CGSize(width: GuidedTourCardView.width, height: max(120, ceil(size.height)))
    }

    static func menuBarHeight(_ screen: NSScreen) -> CGFloat {
        let reserved = screen.frame.maxY - screen.visibleFrame.maxY
        return max(reserved, screen.safeAreaInsets.top, NSStatusBar.system.thickness)
    }

    /// The Eave status item's window, found among the app's own windows by shape alone: a small, visible, non-panel
    /// window flush with the top of `screen` and no taller than its menu bar. Nil when it can't be told apart (for
    /// example when the menu bar hides it), so the tour points at the menu bar's trailing area instead.
    static func statusItem(on screen: CGRect, menuBarHeight: CGFloat) -> CGRect? {
        let candidates = NSApp.windows.filter { window in
            let frame = window.frame
            return window.isVisible && !(window is NSPanel) && frame.width > 8 && frame.width < 400
                && frame.height >= 16 && frame.height <= menuBarHeight + 2
                && abs(frame.maxY - screen.maxY) < 2 && screen.contains(CGPoint(x: frame.midX, y: frame.midY))
        }
        return candidates.count == 1 ? candidates[0].frame : nil
    }

    // MARK: Panels

    private func buildOverlays() {
        tourScreen = cardScreen()?.frame ?? .zero
        for screen in NSScreen.screens {
            let stage = GuidedTourStage()
            let panel = GuidedTourPanel(frame: screen.frame)
            let actions = GuidedTourActions(
                next: { [weak self] in self?.next() },
                back: { [weak self] in self?.back() },
                skip: { [weak self] in self?.end(.skipped) },
                perform: { [weak self] in self?.perform($0) })
            let appearance = WorkspaceAppearance(rawValue: UserDefaults.standard.string(forKey: "workspace.appearance") ?? "")
                ?? .system
            let host = NSHostingView(rootView: GuidedTourOverlayView(stage: stage, actions: actions)
                .preferredColorScheme(appearance.colorScheme))
            host.sizingOptions = []
            panel.contentView = host
            panel.onEscape = { [weak self] in self?.end(.cancelled) }
            overlays.append(Overlay(panel: panel, stage: stage, screen: screen.frame))
        }
    }

    private func rebuildOverlays() {
        removeOverlays()
        buildOverlays()
        for overlay in overlays {
            overlay.stage.visible = true
            overlay.panel.orderFrontRegardless()
        }
        overlays.first { $0.screen == tourScreen }?.panel.makeKey()
    }

    private func removeOverlays() {
        for overlay in overlays {
            overlay.panel.onEscape = nil
            overlay.panel.orderOut(nil)
            overlay.panel.contentView = nil
        }
        overlays = []
    }

    /// The card's panel takes the pointer only while it is over the card; every other spot passes through.
    private func updatePointer() {
        let pointer = NSEvent.mouseLocation
        for overlay in overlays {
            let takes = isRunning && overlay.screen == tourScreen && cardOnScreen.insetBy(dx: -4, dy: -4).contains(pointer)
            if overlay.panel.ignoresMouseEvents == takes { overlay.panel.ignoresMouseEvents = !takes }
        }
    }

    // MARK: Monitors and notifications

    private func installMonitors() {
        // Mouse monitors need no permission. The global one sees moves while the panels let events through.
        let global = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePointer() }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            MainActor.assumeIsolated { self?.updatePointer() }
            return event
        }
        // Esc while one of Eave's windows has the keyboard, when the card's panel isn't key.
        let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, event.window is GuidedTourPanel else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.isRunning else { return false }
                self.end(.cancelled)
                return true
            }
            return handled ? nil : event
        }
        monitors = [global, local, keys].compactMap { $0 }
        let center = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                self.rebuildOverlays()
                self.scheduleRefresh(replanning: true)
            }
        })
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.accessibilityDisplayOptionsDidChangeNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRefresh() }
            })
        }
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRefresh() }
            })
        }
        // A locked or switched-away session never comes back to a stale overlay.
        observers.append(workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.end(.cancelled) }
        })
    }

    private func removeMonitors() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observers = []
    }

    /// The safety timeout: the tour ends by itself after a stretch with no step change or button press.
    private func resetIdle() {
        idle?.cancel()
        let run = generation
        idle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(GuidedTourPlan.idleTimeout), tolerance: .seconds(5))
            guard let self, !Task.isCancelled, self.generation == run else { return }
            self.end(.timedOut)
        }
    }

    private func announce(_ text: String) {
        let element: Any = overlays.first { $0.screen == tourScreen }?.panel ?? NSApp as Any
        NSAccessibility.post(element: element, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }
}

/// One display's overlay window: borderless, non-activating, above the menu bar, on every Space and beside full-screen
/// apps, and transparent to the pointer unless the controller lets it take the card's clicks.
final class GuidedTourPanel: NSPanel {
    var onEscape: (() -> Void)?

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        ignoresMouseEvents = true
        acceptsMouseMovedEvents = true
        hidesOnDeactivate = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        title = "Eave Tour"
        setFrame(frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { onEscape?() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape?() } else { super.keyDown(with: event) }
    }
}
