import AppKit
import EaveDomain
import EavePersistence
import Observation
import SwiftUI

// First-run setup (ADR 0027). The window, its slim progress bar, the persistent island stage, the footer and step
// transitions. The quick-start screens live in SetupQuickStart.swift and SetupExtras.swift, the island stage in
// SetupStage.swift, the optional Customize More steps in SetupSteps*.swift, and shared controls in
// SetupComponents.swift.
// Every control writes the real setting it shows, so a choice takes effect as it's made; setup stores only its own
// progress (`SetupStore`).

/// Setup's state: the current step, saved progress and the launch decision.
@Observable @MainActor
final class SetupCoordinator {
    static let windowID = "setup"
    static let size = CGSize(width: 720, height: 560)

    private(set) var progress: SetupProgress
    /// +1 when moving forward, -1 when moving back, for the slide direction.
    private(set) var direction = 1
    /// The Add More card that's open. Kept here so it survives Back and Continue.
    var expandedExtra: SetupExtra?
    /// The Canvas feed URL being typed. In memory only, cleared once it connects.
    var canvasDraft = ""
    /// The stage's clock: the welcome bloom, the tour and the Canvas how-to advance on it.
    var beat = 0
    /// What this launch decided. Read once, at launch.
    let launchAction: SetupLaunchAction
    /// The menu bar extra highlights Set Up Eave… until setup opens.
    private(set) var offersSetup: Bool
    /// The gallery holds the stage on a fixed beat so captures are deterministic.
    let frozen: Bool
    @ObservationIgnored private let store: SetupStore?
    @ObservationIgnored private var automaticShowDone = false

    init(store: SetupStore? = SetupStore(defaults: .standard)) {
        self.store = store
        progress = store?.progress ?? SetupProgress()
        launchAction = store?.launchAction() ?? .none
        offersSetup = launchAction == .offer
        frozen = false
    }

    /// A gallery coordinator: fixed progress and stage, nothing saved.
    init(preview progress: SetupProgress, beat: Int = 0, expandedExtra: SetupExtra? = nil, canvasDraft: String = "") {
        store = nil
        self.progress = progress
        self.beat = beat
        self.expandedExtra = expandedExtra
        self.canvasDraft = canvasDraft
        launchAction = .none
        offersSetup = false
        frozen = true
    }

    var step: SetupStep { progress.current }

    /// Decides whether this install is fresh before anything else writes preferences (``NotchPreferences`` saves its
    /// module list on first launch). Called from `Entry` ahead of `ProductivityApp.main()`.
    static func resolveInstall(defaults: UserDefaults = .standard) {
        let keys = Bundle.main.bundleIdentifier.flatMap { defaults.persistentDomain(forName: $0)?.keys }.map(Array.init) ?? []
        let storeExists = (try? LocalProductivityStore.defaultURL()).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        SetupStore(defaults: defaults).resolveInstall(keys: keys, storeExists: storeExists)
    }

    /// Whether this launch should open the window by itself. True at most once per launch.
    func takeAutomaticShow() -> Bool {
        // Launch measurement (`--mark-launch`) keeps its single Today window.
        guard launchAction == .show, !automaticShowDone, !CommandLine.arguments.contains("--mark-launch") else { return false }
        automaticShowDone = true
        store?.recordAutomaticShow()
        progress.automaticShows += 1
        return true
    }

    /// The window appeared: a finished quick start opens again at Welcome.
    func windowOpened() {
        if offersSetup { progress.offerOpened = true }
        offersSetup = false
        if progress.finished && progress.current == .finish { progress.restart() }
        save()
    }

    func go(to step: SetupStep) {
        guard step != progress.current else { return }
        let forward = step.path == progress.current.path ? step.index >= progress.current.index : step.path == .customize
        move(direction: forward ? 1 : -1) { $0.go(to: step) }
    }

    func advance() { move(direction: 1) { $0.advance() } }
    func skip() { move(direction: 1) { $0.skip() } }
    func back() { move(direction: -1) { $0.back() } }
    /// Customize More, from All Set or Welcome: the detailed steps, which return to All Set.
    func customize() { move(direction: 1) { $0.go(to: .basics) } }

    /// Skip on Welcome: setup won't open by itself again.
    func skipSetup() {
        progress.skipRemaining()
        complete()
    }

    /// Start Using Eave on All Set.
    func finish() {
        progress.finish()
        complete()
    }

    func toggle(_ extra: SetupExtra, reduceMotion: Bool) {
        withAnimation(SetupMotion.card(reduceMotion: reduceMotion)) {
            expandedExtra = expandedExtra == extra ? nil : extra
        }
    }

    private func complete() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        store?.markCompleted(version: version)
        save()
    }

    /// Sets the direction first, then changes the step on the next turn, so the outgoing step slides the right way.
    private func move(direction: Int, _ change: @escaping (inout SetupProgress) -> Void) {
        self.direction = direction
        Task { @MainActor [weak self] in
            guard let self else { return }
            withAnimation(SetupMotion.step(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) {
                change(&self.progress)
            }
            self.save()
        }
    }

    private func save() { store?.save(progress) }
}

/// Opens setup on a fresh install's first launches. Attached to the menu bar extra's label, which exists from launch
/// even when the Today window stays closed.
struct SetupLaunchLink: View {
    let setup: SetupCoordinator
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear.onAppear {
            guard setup.takeAutomaticShow() else { return }
            // After the Today window, so setup is the front window.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                NSApp.activate()
                openWindow(id: SetupCoordinator.windowID)
            }
        }
    }
}

/// What the steps act on: the app's own models and services, the same instances Settings uses, plus two seams the
/// app can fill in: the Google connection used by the quick start, and an on-screen guided tour.
@MainActor
struct SetupServices {
    let model: ProductivityModel
    let google: GoogleConnections
    let writes: GoogleWrites
    let reminders: AppleReminders
    let canvas: CanvasConnection
    let notch: NotchPreferences
    let commandBar: CommandPanelController
    let nudges: NudgeCoordinator
    /// How Connect Google signs in. Defaults to ``SetupGoogleActions/live(google:writes:)``, the one-click sign-in.
    let googleActions: SetupGoogleActions
    /// Starts the guided on-screen tour (`GuidedTourController.start`, ADR 0030). Show Me Around marks setup finished
    /// and closes the window before calling it. Nil (the render gallery) shows only the in-window mini tour.
    let startTour: (() -> Void)?
    /// Whether a connected display has a camera housing. Without one, turning the notch on also lets it float on an
    /// unnotched display, or nothing would appear. The gallery fixes it.
    let hasNotchedDisplay: Bool

    init(model: ProductivityModel, google: GoogleConnections, writes: GoogleWrites, reminders: AppleReminders,
         canvas: CanvasConnection, notch: NotchPreferences, commandBar: CommandPanelController, nudges: NudgeCoordinator,
         googleActions: SetupGoogleActions? = nil, startTour: (() -> Void)? = nil, hasNotchedDisplay: Bool? = nil) {
        self.model = model
        self.google = google
        self.writes = writes
        self.reminders = reminders
        self.canvas = canvas
        self.notch = notch
        self.commandBar = commandBar
        self.nudges = nudges
        self.googleActions = googleActions ?? .live(google: google, writes: writes)
        self.startTour = startTour
        self.hasNotchedDisplay = hasNotchedDisplay ?? NSScreen.screens.contains { $0.safeAreaInsets.top > 0 }
    }

    /// A copy with a different notch, Google seam or tour, for the gallery.
    func with(notch: NotchPreferences? = nil, googleActions: SetupGoogleActions? = nil,
              startTour: (() -> Void)?? = nil, hasNotchedDisplay: Bool? = nil) -> SetupServices {
        SetupServices(model: model, google: google, writes: writes, reminders: reminders, canvas: canvas,
                      notch: notch ?? self.notch, commandBar: commandBar, nudges: nudges,
                      googleActions: googleActions ?? self.googleActions, startTour: startTour ?? self.startTour,
                      hasNotchedDisplay: hasNotchedDisplay ?? self.hasNotchedDisplay)
    }
}

// MARK: Window

struct SetupView: View {
    let setup: SetupCoordinator
    let services: SetupServices
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.galleryOpaqueGlass) private var opaque

    var body: some View {
        let quick = setup.step.path == .quickStart
        VStack(spacing: 0) {
            SetupTopBar(setup: setup)
            ZStack(alignment: .top) {
                if quick {
                    // One stage for the whole quick start: its island morphs between screens instead of being rebuilt.
                    SetupStage(setup: setup, services: services)
                        .frame(height: SetupLayout.stageHeight(setup.step))
                        .clipShape(.rect(cornerRadius: JRadius.section + 2))
                        .overlay {
                            RoundedRectangle(cornerRadius: JRadius.section + 2).strokeBorder(.white.opacity(0.08))
                        }
                        .padding(.horizontal, SetupLayout.inset)
                        .transition(.opacity)
                        .accessibilityHidden(setup.step != .notch)
                }
                ZStack(alignment: .top) {
                    SetupStepView(step: setup.step, setup: setup, services: services, close: close)
                        .id(setup.step)
                        .transition(.setupStep(forward: setup.direction > 0, reduceMotion: reduceMotion))
                }
                // Outside the step's identity, so the outgoing and incoming pages ride the stage's spring together.
                .padding(.top, quick ? SetupLayout.stageHeight(setup.step) + SetupLayout.stageGap : 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipped()
            if setup.step != .welcome {
                SetupFooter(setup: setup, services: services, close: close)
                    .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 12)))
            }
        }
        .frame(width: SetupCoordinator.size.width, height: SetupCoordinator.size.height)
        .background {
            // The window's own background is a material (ProductivityApp); the gallery can't capture one.
            if opaque { Color(nsColor: .windowBackgroundColor) }
        }
        .background(alignment: .top) { SetupGlow(tint: setup.step.tint) }
        .background { keyboard }
        .onAppear(perform: setup.windowOpened)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Set Up Eave")
    }

    private func close() {
        dismissWindow(id: SetupCoordinator.windowID)
    }

    /// Keyboard equivalents beside the visible buttons: ⌘] and ⌘→ forward, ⌘← back, and Esc closes, keeping progress.
    /// Return presses the screen's main button (each sets `.defaultAction`).
    private var keyboard: some View {
        Group {
            Button("Next Step") { if setup.step != .finish { setup.advance() } }
                .keyboardShortcut("]", modifiers: .command)
            Button("Next Step") { if setup.step != .finish { setup.advance() } }
                .keyboardShortcut(.rightArrow, modifiers: .command)
            Button("Previous Step") { setup.back() }
                .keyboardShortcut(.leftArrow, modifiers: .command)
            Button("Close Setup", action: close)
                .keyboardShortcut(.cancelAction)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

/// A soft wash of the step's color behind the top of the window. A gradient, not a blur, so it stays cheap.
private struct SetupGlow: View {
    let tint: Color
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        EllipticalGradient(colors: [tint.opacity(contrast == .increased ? 0 : 0.14), .clear], center: .top,
                           startRadiusFraction: 0, endRadiusFraction: 0.62)
            .frame(height: 420)
            .animation(.easeInOut(duration: 0.6), value: tint)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: Top bar

/// The slim progress bar under the title bar. With five screens a step list would only take room from the stage, so
/// setup shows how far along it is and leaves navigation to Back and Continue.
private struct SetupTopBar: View {
    let setup: SetupCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let step = setup.step
        ZStack {
            if step != .welcome {
                HStack(spacing: JSpace.s) {
                    if step.path == .customize {
                        Text("Customize").font(JFont.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    SetupProgressBar(fraction: setup.progress.fraction, tint: step.tint)
                        .frame(width: step.path == .customize ? 140 : 180)
                    Text(caption(step))
                        .font(JFont.caption).monospacedDigit().foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                        .frame(minWidth: 44, alignment: .leading)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Setup progress")
                .accessibilityValue(accessibilityValue(step))
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .trailing) {
            if step.path == .customize {
                Button("Back to Summary") { setup.go(to: .finish) }
                    .buttonStyle(.borderless)
                    .font(JFont.caption.weight(.medium))
                    .padding(.trailing, SetupLayout.inset)
                    .transition(.opacity)
            }
        }
        .frame(height: SetupLayout.topBar)
        .animation(SetupMotion.step(reduceMotion: reduceMotion), value: step)
    }

    private func caption(_ step: SetupStep) -> String {
        switch step.path {
        case .quickStart: "\(step.index) of \(SetupStep.quickStart.count - 1)"
        case .customize: "\(step.number) of \(SetupStep.customize.count)"
        }
    }

    private func accessibilityValue(_ step: SetupStep) -> String {
        switch step.path {
        case .quickStart: "\(step.title), step \(step.index) of \(SetupStep.quickStart.count - 1)"
        case .customize: "Customize, \(step.title), step \(step.number) of \(SetupStep.customize.count)"
        }
    }
}

/// A capsule track whose fill springs to each new fraction, and keeps moving if the fraction changes mid-flight.
struct SetupProgressBar: View {
    let fraction: Double
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Capsule()
            .fill(Color.primary.opacity(0.1))
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(tint.gradient)
                        .frame(width: max(6, proxy.size.width * min(1, max(0, fraction))))
                }
            }
            .frame(height: 5)
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.5, dampingFraction: 0.86), value: fraction)
            .animation(.easeInOut(duration: 0.4), value: tint)
    }
}

// MARK: Footer

/// Back on the left; on the right a quiet skip link and the screen's main button, which Return presses. The footer
/// stays put between screens and only its labels change, so it never slides with the content.
private struct SetupFooter: View {
    let setup: SetupCoordinator
    let services: SetupServices
    let close: () -> Void
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let step = setup.step
        HStack(spacing: JSpace.s) {
            Button(action: setup.back) {
                Label("Back", systemImage: "chevron.left")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("[", modifiers: .command)
            .help("Back (⌘[)")
            Spacer()
            if let skip = skipTitle(step) {
                Button(skip, action: setup.skip)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Skip this step and keep its current settings")
                    .accessibilityHint("Keeps this step's current settings")
            }
            if step == .finish {
                Button("Customize More…", action: setup.customize)
                    .accessibilityHint("Walks through every setting in detail, then comes back here")
                Button(action: start) {
                    Text("Start Using Eave").frame(minWidth: 120)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            } else {
                continueButton(step)
            }
        }
        .controlSize(.large)
        .padding(.horizontal, SetupLayout.inset)
        .padding(.vertical, JSpace.m + 2)
        .animation(.easeInOut(duration: 0.18), value: step)
    }

    @ViewBuilder
    private func continueButton(_ step: SetupStep) -> some View {
        let label = Text(step.path == .customize && step.next == .finish ? "Done" : "Continue").frame(minWidth: 84)
        if step == .google && !googleConnected {
            // Before Google is connected the screen's own button is the main action and takes Return, so the footer
            // offers only the quiet way past it.
            Button(action: setup.skip) { Text("Not Now").frame(minWidth: 84) }
                .help("Skip Google for now. You can connect it later in Settings.")
                .accessibilityHint("Skips Google. You can connect it later in Settings.")
        } else if step == .tour && services.startTour != nil {
            // Show Me Around is the main action and takes Return; Continue is the quieter choice.
            Button(action: setup.advance) { label }
                .help("Continue without the tour")
        } else {
            Button(action: setup.advance) { label }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .help("Continue (Return)")
        }
    }

    private var googleConnected: Bool { services.googleActions.anyConnected }

    /// A quiet skip link beside Continue, on the Customize More steps. The quick start's screens don't need one:
    /// Continue keeps whatever is set, and Connect Google has its own Not Now.
    private func skipTitle(_ step: SetupStep) -> String? {
        step.path == .customize ? "Skip" : nil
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
}

// MARK: Motion

enum SetupMotion {
    /// Screen changes: a soft spring (response 0.4, damping 0.88). Under Reduce Motion, a short cross-fade.
    static func step(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.4, dampingFraction: 0.88)
    }

    /// Expanding a card on Add More.
    static func card(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.18) : .spring(response: 0.36, dampingFraction: 0.86)
    }

    /// The island's shape: a little livelier than the page, like the real notch.
    static func island(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.8)
    }

    static let island = Animation.spring(response: 0.42, dampingFraction: 0.8)
}

private struct SetupStepShift: ViewModifier {
    let x: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content.offset(x: x).opacity(opacity)
    }
}

extension AnyTransition {
    /// A directional slide that fades, or a cross-fade under Reduce Motion. No blur: it would redraw the whole page
    /// every frame.
    static func setupStep(forward: Bool, reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        let distance: CGFloat = 56
        return .asymmetric(
            insertion: .modifier(active: SetupStepShift(x: forward ? distance : -distance, opacity: 0),
                                 identity: SetupStepShift(x: 0, opacity: 1)),
            removal: .modifier(active: SetupStepShift(x: forward ? -distance * 0.6 : distance * 0.6, opacity: 0),
                               identity: SetupStepShift(x: 0, opacity: 1))
        )
    }
}

extension SetupStep {
    /// Each step's accent in the progress bar, the glow and its illustration.
    var tint: Color {
        switch self {
        case .welcome: JColor.accent
        case .notch: Color(nsColor: .systemTeal)
        case .google: JColor.googleTasks
        case .extras: Color(nsColor: .systemOrange)
        case .tour: Color(nsColor: .systemPurple)
        case .finish: JColor.complete
        case .basics: Color(nsColor: .systemIndigo)
        case .notchOptions: Color(nsColor: .systemTeal)
        case .modules: Color(nsColor: .systemBlue)
        case .activities: Color(nsColor: .systemOrange)
        case .focus: JColor.focus
        case .notifications: Color(nsColor: .systemRed)
        case .accounts: JColor.googleTasks
        case .media: Color(nsColor: .systemPink)
        case .shelf: Color(nsColor: .systemTeal)
        case .privacy: Color(nsColor: .systemGreen)
        }
    }
}
