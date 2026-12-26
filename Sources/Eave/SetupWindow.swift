import AppKit
import EaveDomain
import EavePersistence
import Observation
import SwiftUI

// First-run setup (ADR 0027). The window, its step list, footer and step transitions. The steps live in
// SetupSteps*.swift, their illustrations in SetupIllustrations.swift and SetupIsland.swift, and shared controls in
// SetupComponents.swift.
// Every control writes the real setting it shows, so a choice takes effect as it's made; the walkthrough stores only
// its own progress (`SetupStore`).

/// The walkthrough's state: the current step, saved progress and the launch decision.
@Observable @MainActor
final class SetupCoordinator {
    static let windowID = "setup"
    static let size = CGSize(width: 820, height: 600)

    private(set) var progress: SetupProgress
    /// +1 when moving forward, -1 when moving back, for the slide direction.
    private(set) var direction = 1
    /// What this launch decided. Read once, at launch.
    let launchAction: SetupLaunchAction
    /// The menu bar extra highlights Set Up Eave… until the walkthrough opens.
    private(set) var offersSetup: Bool
    @ObservationIgnored private let store: SetupStore?
    @ObservationIgnored private var automaticShowDone = false

    init(store: SetupStore? = SetupStore(defaults: .standard)) {
        self.store = store
        progress = store?.progress ?? SetupProgress()
        launchAction = store?.launchAction() ?? .none
        offersSetup = launchAction == .offer
    }

    /// A gallery coordinator: fixed progress, nothing saved.
    init(preview progress: SetupProgress) {
        store = nil
        self.progress = progress
        launchAction = .none
        offersSetup = false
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

    /// The window appeared: a finished walkthrough starts again from Welcome.
    func windowOpened() {
        if offersSetup { progress.offerOpened = true }
        offersSetup = false
        if progress.finished && progress.current == .finish { progress.restart() }
        save()
    }

    func go(to step: SetupStep) {
        guard step != progress.current else { return }
        move(direction: step.index >= progress.current.index ? 1 : -1) { $0.go(to: step) }
    }

    func advance() { move(direction: 1) { $0.advance() } }
    func skip() { move(direction: 1) { $0.skip() } }
    func back() { move(direction: -1) { $0.back() } }

    /// Skip Setup on Welcome: the walkthrough won't open by itself again.
    func skipSetup() {
        progress.skipRemaining()
        complete()
    }

    /// Start using Eave on All Set.
    func finish() {
        progress.finish()
        complete()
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

/// Opens the walkthrough on a fresh install's first launches. Attached to the menu bar extra's label, which exists from
/// launch even when the Today window stays closed.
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

/// What the steps act on: the app's own models and services, the same instances Settings uses.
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
}

// MARK: Window

struct SetupView: View {
    let setup: SetupCoordinator
    let services: SetupServices
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.galleryOpaqueGlass) private var opaque
    @Namespace private var rail

    var body: some View {
        HStack(spacing: 0) {
            SetupRail(setup: setup, namespace: rail)
            Divider().opacity(0.6)
            VStack(spacing: 0) {
                ZStack {
                    SetupStepView(step: setup.step, setup: setup, services: services, close: close)
                        .id(setup.step)
                        .transition(.setupStep(forward: setup.direction > 0, reduceMotion: reduceMotion))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()
                if setup.step != .welcome && setup.step != .finish {
                    SetupFooter(setup: setup)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: SetupCoordinator.size.width, height: SetupCoordinator.size.height)
        .background {
            // The window's own background is a material (ProductivityApp); the gallery can't capture one.
            if opaque { Color(nsColor: .windowBackgroundColor) }
        }
        .background(alignment: .topTrailing) { SetupGlow(tint: setup.step.tint) }
        .background { keyboard }
        .onAppear(perform: setup.windowOpened)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Set Up Eave")
    }

    private func close() {
        dismissWindow(id: SetupCoordinator.windowID)
    }

    /// Keyboard equivalents beside the visible buttons: ⌘] and ⌘→ forward, ⌘← back, and Esc closes, keeping progress.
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

/// A soft wash of the step's color behind the top of the window.
private struct SetupGlow: View {
    let tint: Color
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        RadialGradient(colors: [tint.opacity(contrast == .increased ? 0 : 0.16), .clear], center: .topTrailing,
                       startRadius: 10, endRadius: 520)
            .animation(.easeInOut(duration: 0.6), value: tint)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: Rail

private struct SetupRail: View {
    let setup: SetupCoordinator
    let namespace: Namespace.ID
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: JSpace.s) {
                Image(nsImage: NSApp.applicationIconImage ?? NSImage())
                    .resizable()
                    .frame(width: 30, height: 30)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Set Up Eave").font(JFont.headline)
                    Text("About 3 minutes").font(JFont.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 44)
            .padding(.horizontal, JSpace.s)
            .padding(.bottom, JSpace.l)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 2) {
                ForEach(SetupStep.allCases) { step in
                    SetupRailRow(step: step, state: setup.progress.state(of: step), namespace: namespace) {
                        setup.go(to: step)
                    }
                }
            }
            .animation(JMotion.standard(reduceMotion) ?? .linear(duration: 0), value: setup.step)

            Spacer(minLength: JSpace.m)

            VStack(alignment: .leading, spacing: JSpace.xs) {
                JPhaseProgress(fraction: max(0.04, setup.progress.fraction), color: JColor.accent, height: 5)
                    .accessibilityLabel("Setup progress")
                Text("Step \(setup.step.number) of \(SetupStep.allCases.count)")
                    .font(JFont.caption).monospacedDigit().foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, JSpace.s)
            .padding(.bottom, JSpace.l)
        }
        .padding(.horizontal, JSpace.m)
        .frame(width: 220)
        .frame(maxHeight: .infinity)
        .background(Color.primary.opacity(contrast == .increased ? 0.07 : 0.035))
    }
}

private struct SetupRailRow: View {
    let step: SetupStep
    let state: SetupProgress.StepState
    let namespace: Namespace.ID
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            HStack(spacing: JSpace.s) {
                ZStack {
                    if state == .completed {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(JColor.complete)
                            .transition(.scale.combined(with: .opacity))
                    } else {
                        Image(systemName: step.symbol)
                            .foregroundStyle(state == .current ? AnyShapeStyle(step.tint) : AnyShapeStyle(.secondary))
                    }
                }
                .font(.system(size: 13, weight: .medium))
                .frame(width: 20)
                .symbolEffect(.bounce, value: state == .completed)
                Text(step.title)
                    .font(JFont.body.weight(state == .current ? .semibold : .regular))
                    .foregroundStyle(state == .upcoming ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if state == .skipped {
                    Text("Skipped").font(JFont.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 5)
            .padding(.horizontal, JSpace.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if state == .current {
                    RoundedRectangle(cornerRadius: JRadius.control + 1)
                        .fill(step.tint.opacity(contrast == .increased ? 0.28 : 0.16))
                        .overlay {
                            if contrast == .increased {
                                RoundedRectangle(cornerRadius: JRadius.control + 1).strokeBorder(step.tint.opacity(0.8))
                            }
                        }
                        .matchedGeometryEffect(id: "current", in: namespace)
                } else if hovered {
                    RoundedRectangle(cornerRadius: JRadius.control + 1).fill(Color.primary.opacity(0.06))
                }
            }
            .contentShape(.rect(cornerRadius: JRadius.control + 1))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(step.title)
        .accessibilityValue(accessibilityState)
        .accessibilityAddTraits(state == .current ? .isSelected : [])
        .accessibilityHint("Step \(step.number) of \(SetupStep.allCases.count)")
    }

    private var accessibilityState: String {
        switch state {
        case .current: "Current step"
        case .completed: "Done"
        case .skipped: "Skipped"
        case .visited: "Visited"
        case .upcoming: ""
        }
    }
}

// MARK: Footer

private struct SetupFooter: View {
    let setup: SetupCoordinator

    var body: some View {
        HStack(spacing: JSpace.s) {
            Button(action: setup.back) {
                Label("Back", systemImage: "chevron.left")
            }
            .keyboardShortcut("[", modifiers: .command)
            .help("Back (⌘[)")
            Spacer()
            Button("Skip", action: setup.skip)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Skip this step and keep its current settings")
                .accessibilityHint("Keeps this step's current settings")
            Button(action: setup.advance) {
                Text(setup.step.next == .finish ? "Finish" : "Continue").frame(minWidth: 72)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .help("Continue (Return)")
        }
        .controlSize(.large)
        .padding(.horizontal, 28)
        .padding(.vertical, JSpace.m)
        .overlay(alignment: .top) { Divider().opacity(0.6) }
    }
}

// MARK: Motion

enum SetupMotion {
    /// The notch's spring feel: response 0.34, damping 0.9. Under Reduce Motion, a short cross-fade.
    static func step(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.34, dampingFraction: 0.9)
    }

    static let island = Animation.spring(response: 0.42, dampingFraction: 0.78)
}

private struct SetupStepShift: ViewModifier {
    let x: CGFloat
    let blur: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content.offset(x: x).blur(radius: blur).opacity(opacity)
    }
}

extension AnyTransition {
    /// A directional slide with blur, or a cross-fade under Reduce Motion.
    static func setupStep(forward: Bool, reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        let distance: CGFloat = 48
        return .asymmetric(
            insertion: .modifier(active: SetupStepShift(x: forward ? distance : -distance, blur: 10, opacity: 0),
                                 identity: SetupStepShift(x: 0, blur: 0, opacity: 1)),
            removal: .modifier(active: SetupStepShift(x: forward ? -distance : distance, blur: 10, opacity: 0),
                               identity: SetupStepShift(x: 0, blur: 0, opacity: 1))
        )
    }
}

extension SetupStep {
    /// Each step's accent in the rail, the glow and its illustration.
    var tint: Color {
        switch self {
        case .welcome: JColor.accent
        case .basics: Color(nsColor: .systemIndigo)
        case .notch: Color(nsColor: .systemTeal)
        case .modules: Color(nsColor: .systemBlue)
        case .activities: Color(nsColor: .systemOrange)
        case .focus: JColor.focus
        case .notifications: Color(nsColor: .systemRed)
        case .accounts: JColor.googleTasks
        case .media: Color(nsColor: .systemPink)
        case .shelf: Color(nsColor: .systemTeal)
        case .privacy: Color(nsColor: .systemGreen)
        case .finish: JColor.complete
        }
    }
}
