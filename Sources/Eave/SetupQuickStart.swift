import AppKit
import EaveDomain
import EavePlatform
import Observation
import SwiftUI

// First-run setup (ADR 0027): the quick start's Welcome, Your Notch, Connect Google, Quick Tour and All Set screens.
// Add More lives in SetupExtras.swift. The island above each screen is the shared stage (SetupStage.swift).

// MARK: Google seam

/// How Connect Google signs in, as closures so the screen doesn't depend on ``GoogleConnections`` directly and the
/// gallery can show every state.
///
/// ``live(google:writes:)`` uses the one-click sign-in (ADR 0028): `connectAll()` asks for Tasks and Calendar in one
/// browser approval with the imported or bundled client. When neither client exists, `needsClientFile` is true and
/// the screen offers the client-file import instead.
@MainActor
struct SetupGoogleActions {
    /// One source's status, as Connect Google shows it.
    enum State: Equatable, Sendable {
        case notConnected
        /// The browser is open for this source.
        case waiting
        case syncing
        case connected
        case needsReconnect
    }

    /// True when Continue with Google can sign in with one approval (an imported or bundled client is available).
    var canConnectWithOneClick: () -> Bool
    /// True when a sign-in would start right now (nothing else is signing in or importing).
    var canStart: () -> Bool
    /// Connects Tasks and Calendar with one browser approval.
    var connectAll: () -> Void
    /// The one-click sign-in's progress and result.
    var signIn: () -> GoogleSignInState
    /// The status mapping for each source.
    var state: (GoogleSource) -> State
    /// Stops a sign-in waiting on the browser.
    var cancel: () -> Void
    /// Starts a fresh sign-in in place of one waiting on the browser.
    var restart: () -> Void = {}
    /// Clears a finished or failed result, before trying again.
    var dismissResult: () -> Void
    /// No client at all, once restored: the screen explains the client file and offers the import.
    var needsClientFile: () -> Bool
    var canImportClient: () -> Bool
    var importClient: (Result<URL, any Error>) -> Void
    /// A problem to show in words, such as a client file that couldn't be read.
    var message: () -> String?

    var allConnected: Bool { GoogleSource.allCases.allSatisfy { state($0) == .connected || state($0) == .syncing } }
    var anyConnected: Bool { GoogleSource.allCases.contains { state($0) == .connected || state($0) == .syncing } }

    /// The app's ``GoogleConnections``, with one-click sign-in.
    static func live(google: GoogleConnections, writes: GoogleWrites) -> SetupGoogleActions {
        SetupGoogleActions(
            canConnectWithOneClick: { google.canConnectWithOneClick },
            canStart: { google.canStartConnectAll && !writes.authorizing },
            connectAll: {
                google.dismissSignInResult()
                google.connectAll()
            },
            signIn: { google.signIn },
            state: { source in
                let status = google.status(source)
                if google.isAuthorizing(source) { return google.signIn == .finishing ? .syncing : .waiting }
                if status.requiresConsent { return .needsReconnect }
                if status.connected { return status.busy ? .syncing : .connected }
                return .notConnected
            },
            cancel: google.cancelAuthorization,
            restart: google.restartConnectAll,
            dismissResult: google.dismissSignInResult,
            needsClientFile: { google.ready && !google.hasClient },
            canImportClient: { google.ready && !google.importing && !google.isAuthorizing && !writes.authorizing },
            importClient: google.importClient,
            message: { google.importMessage }
        )
    }

    /// Fixed states for the render gallery.
    static func preview(signIn: GoogleSignInState = .idle, needsClientFile: Bool = false, tasks: State = .notConnected,
                        calendar: State = .notConnected) -> SetupGoogleActions {
        SetupGoogleActions(canConnectWithOneClick: { !needsClientFile }, canStart: { !signIn.isInProgress },
                           connectAll: {}, signIn: { signIn }, state: { $0 == .tasks ? tasks : calendar },
                           cancel: {}, dismissResult: {}, needsClientFile: { needsClientFile }, canImportClient: { true },
                           importClient: { _ in }, message: { nil })
    }
}

// MARK: Welcome

struct SetupWelcomeStep: View {
    let setup: SetupCoordinator
    let close: () -> Void

    var body: some View {
        let returning = setup.progress.finished || !setup.progress.completed.isEmpty
        VStack(spacing: 0) {
            VStack(spacing: JSpace.s) {
                Text("Welcome to Eave")
                    .font(JFont.display)
                    .accessibilityAddTraits(.isHeader)
                    .setupEntrance(0)
                Text("Your notch becomes a home for focus, tasks, calendar and music. Setup takes less than a minute.")
                    .font(JFont.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 420)
                    .setupEntrance(1)
            }
            VStack(spacing: JSpace.m) {
                Button(action: setup.advance) {
                    Text(setup.progress.finished ? "Run Quick Start" : returning ? "Continue Setup" : "Get Started")
                        .frame(minWidth: 150)
                }
                .buttonStyle(.setupHero)
                .keyboardShortcut(.defaultAction)
                .help("Get started (Return)")
                HStack(spacing: JSpace.l) {
                    if returning {
                        Button("Customize More…", action: setup.customize)
                            .buttonStyle(.borderless)
                            .accessibilityHint("Walks through every setting in detail")
                    }
                    Button(setup.progress.finished ? "Close" : "Skip") {
                        if !setup.progress.finished { setup.skipSetup() }
                        close()
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .accessibilityHint("Closes setup. You can run it again from Settings or the menu bar.")
                }
            }
            .padding(.top, JSpace.xl)
            .setupEntrance(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, SetupLayout.inset)
        .padding(.top, JSpace.s)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: Your notch

struct SetupYourNotchStep: View {
    @Bindable var notch: NotchPreferences
    /// Without a camera housing, the notch floats just below the menu bar instead.
    let notched: Bool

    var body: some View {
        SetupQuickPage(title: "Turn on your notch",
                       subtitle: notched ? "Eave lives in the notch at the top of your screen. Hover to peek, click to pin it open."
                           : "This Mac has no notch, so Eave floats at the top of your screen instead. Hover to peek, click to pin it open.") {
            SetupHeroToggle(symbol: "rectangle.topthird.inset.filled", tint: SetupStep.notch.tint, title: "Use the notch",
                            detail: notch.enabled ? "On. Look at the top of your screen, or try the preview above."
                                : "Eave still works from the menu bar and the Today window without it.",
                            isOn: Binding(get: { notch.enabled }, set: { on in
                                // On a display without a housing the notch shows only when unnotched displays are
                                // allowed; without this, turning it on here would show nothing.
                                if on && !notched { notch.external = true }
                                notch.enabled = on
                            }))
                .setupEntrance(1)
            HStack(spacing: JSpace.s) {
                SetupDefaultChip(symbol: "cursorarrow.motionlines", text: "Opens on hover", on: notch.hover)
                SetupDefaultChip(symbol: "dot.radiowaves.left.and.right", text: "Shows live updates", on: notch.activity.peeks.enabled)
                SetupDefaultChip(symbol: "eye.slash", text: "Hides while sharing", on: notch.privacy.automatic)
                Spacer(minLength: 0)
            }
            .opacity(notch.enabled ? 1 : 0.55)
            .animation(.easeInOut(duration: 0.25), value: notch.enabled)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Defaults")
            .setupEntrance(2)
        }
    }
}

/// A small read-only chip for a sensible default. Customize More changes it.
private struct SetupDefaultChip: View {
    let symbol: String
    let text: String
    let on: Bool

    var body: some View {
        Label(text, systemImage: on ? symbol : "circle.slash")
            .font(JFont.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.05), in: Capsule())
            .overlay { Capsule().strokeBorder(Color.primary.opacity(0.07)) }
    }
}

// MARK: Connect Google

struct SetupGoogleStep: View {
    let google: SetupGoogleActions
    @State private var importing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SetupQuickPage(title: "Connect Google",
                       subtitle: "Bring in Google Tasks and Calendar with one approval in your browser. Your sign-in stays in this Mac’s Keychain.") {
            Group {
                if google.needsClientFile() {
                    needsClient
                } else {
                    oneClick
                }
            }
            .setupEntrance(1)
            if let message = google.message() {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(JFont.caption)
                    .foregroundStyle(JColor.attention)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { google.importClient($0) }
    }

    private enum Phase: Equatable { case ready, waiting, finishing, connected, partial, failed }

    private var phase: Phase {
        switch google.signIn() {
        case .waitingForBrowser: return .waiting
        case .finishing: return .finishing
        case .failed: return google.allConnected ? .connected : .failed
        case .connected(_, let missing): return missing.isEmpty || google.allConnected ? .connected : .partial
        case .idle: return google.allConnected ? .connected : .ready
        }
    }

    private var oneClick: some View {
        let phase = phase
        return VStack(alignment: .leading, spacing: JSpace.m) {
            HStack(spacing: JSpace.l) {
                ZStack(alignment: .leading) {
                    switch phase {
                    case .connected:
                        Label("Tasks and Calendar connected", systemImage: "checkmark.circle.fill")
                            .font(JFont.headline)
                            .foregroundStyle(JColor.complete)
                            .symbolEffect(.bounce, options: .nonRepeating, value: phase)
                            .transition(.scale(scale: 0.92, anchor: .leading).combined(with: .opacity))
                    case .waiting, .finishing:
                        HStack(spacing: JSpace.s) {
                            ProgressView().controlSize(.small)
                            Text(phase == .waiting ? "Waiting for your browser…" : "Finishing up…").font(JFont.headline)
                                .contentTransition(.opacity)
                            if phase == .waiting {
                                Button("Try Again", action: google.restart).buttonStyle(.borderless)
                                    .help("Opens a fresh Google sign-in in your browser")
                            }
                            Button("Cancel", action: google.cancel).buttonStyle(.borderless)
                        }
                        .transition(.opacity)
                    case .ready, .partial, .failed:
                        Button(action: google.connectAll) {
                            Label(phase == .partial ? "Try Again" : "Continue with Google",
                                  systemImage: phase == .partial ? "arrow.clockwise" : "person.crop.circle.badge.checkmark")
                        }
                        .buttonStyle(.setupHero(JColor.googleTasks))
                        .keyboardShortcut(.defaultAction)
                        .disabled(!google.canStart() || !google.canConnectWithOneClick())
                        .accessibilityHint("Opens your browser to approve Google Tasks and Calendar")
                        .transition(.opacity)
                    }
                }
                .frame(minHeight: 40)
                if phase == .ready {
                    Text("Opens your browser to pick your Google account. It takes a few seconds.")
                        .font(JFont.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }
                Spacer(minLength: 0)
            }
            if let note = note(phase) {
                Label(note, systemImage: phase == .failed ? "exclamationmark.triangle.fill" : "info.circle")
                    .font(JFont.caption)
                    .foregroundStyle(phase == .failed ? AnyShapeStyle(JColor.attention) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
        .padding(JSpace.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: JRadius.row + 4))
        .overlay { RoundedRectangle(cornerRadius: JRadius.row + 4).strokeBorder(Color.primary.opacity(0.07)) }
        // Each source's status is drawn on the island above, which VoiceOver skips, so the card speaks it.
        .accessibilityElement(children: .contain)
        .accessibilityValue("Tasks: \(status(google.state(.tasks)).text). Calendar: \(status(google.state(.calendar)).text).")
        .animation(SetupMotion.card(reduceMotion: reduceMotion), value: phase)
    }

    private func note(_ phase: Phase) -> String? {
        switch google.signIn() {
        case .failed(let failure) where phase == .failed: return failure.message
        case .connected(_, let missing) where phase == .partial:
            let names = missing.map(\.title).joined(separator: " and ")
            return "\(names) wasn’t allowed. Try again and leave its box checked, or continue without it."
        case .waitingForBrowser: return "Choose your account and allow access in your browser. If Google shows an error or you closed the tab, choose Try Again."
        default: return nil
        }
    }

    private func status(_ state: SetupGoogleActions.State) -> SetupStatus {
        switch state {
        case .notConnected: .off("Not connected")
        case .waiting: .working("Waiting for the browser")
        case .syncing: .working("Syncing")
        case .connected: .on("Connected")
        case .needsReconnect: .attention("Needs reconnecting")
        }
    }

    /// Without a client: what the client file is and how to get one, in plain words.
    private var needsClient: some View {
        HStack(alignment: .top, spacing: JSpace.m) {
            SetupTile(symbol: "key.fill", tint: JColor.googleTasks, size: 34)
            VStack(alignment: .leading, spacing: JSpace.s) {
                Text("One quick step first").font(JFont.headline)
                Text("This copy of Eave was built without Google sign-in. A five-minute guide shows how to make your own free sign-in key with your Google account. Then choose the file it gives you here.")
                    .font(JFont.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: JSpace.s) {
                    // The guide comes first: nobody has the file before reading it.
                    Button("Open the Guide") { NSWorkspace.shared.open(GoogleConnections.setupGuide) }
                        .buttonStyle(.borderedProminent)
                        .help("Opens the Google setup guide in your browser")
                    Button("Choose Key File…") { importing = true }
                        .disabled(!google.canImportClient())
                }
                .controlSize(.regular)
                .padding(.top, 2)
            }
        }
        .padding(JSpace.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: JRadius.row + 4))
        .overlay { RoundedRectangle(cornerRadius: JRadius.row + 4).strokeBorder(Color.primary.opacity(0.07)) }
    }
}

// MARK: Quick tour

struct SetupTourStep: View {
    let setup: SetupCoordinator
    let services: SetupServices
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let current = currentStop
        SetupQuickPage(title: "A quick tour",
                       subtitle: services.startTour == nil ? "Five things to try. The preview above plays them in turn."
                           : "Five things to try, or let Eave show you on your screen.") {
            if let startTour = services.startTour {
                Button {
                    // Choosing the tour finishes setup: the window closes first so the tour has the screen, and setup
                    // doesn't reopen afterwards.
                    setup.finish()
                    close()
                    Task { @MainActor in startTour() }
                } label: {
                    Label("Show Me Around", systemImage: "sparkles")
                }
                .buttonStyle(.setupHero(SetupStep.tour.tint))
                .keyboardShortcut(.defaultAction)
                .accessibilityHint("Starts a guided tour on your screen")
            }
        } content: {
            VStack(spacing: 2) {
                ForEach(Array(SetupTourStop.allCases.enumerated()), id: \.element) { index, stop in
                    row(stop, current: stop == current)
                        .setupEntrance(index + 1)
                }
            }
        }
    }

    private var currentStop: SetupTourStop {
        let stops = SetupTourStop.allCases
        return reduceMotion ? stops[setup.beat % stops.count] : stops[(setup.beat / 2) % stops.count]
    }

    private func row(_ stop: SetupTourStop, current: Bool) -> some View {
        Button {
            // Jump the preview to this stop, at its result.
            withAnimation(SetupMotion.island(reduceMotion: reduceMotion)) {
                setup.beat = reduceMotion ? stop.index : stop.index * 2 + 1
            }
        } label: {
            HStack(spacing: JSpace.m) {
                SetupTile(symbol: stop.symbol, tint: current ? SetupStep.tour.tint : .gray, size: 24)
                Text(stop.title).font(JFont.body.weight(current ? .semibold : .regular))
                    .frame(width: 190, alignment: .leading)
                Text(detail(stop)).font(JFont.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, JSpace.s)
            .frame(height: 31)
            .background {
                if current {
                    RoundedRectangle(cornerRadius: JRadius.row).fill(SetupStep.tour.tint.opacity(0.12))
                        .transition(.opacity)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.25), value: current)
        .accessibilityLabel(stop.title)
        .accessibilityValue(detail(stop))
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityHint("Shows this in the preview")
    }

    private func detail(_ stop: SetupTourStop) -> String {
        guard stop == .commandBar else { return stop.detail }
        let shortcut = services.commandBar.shortcut
        return shortcut == .disabled ? stop.detail : "Press \(shortcut.title) in any app to search, add tasks and start timers."
    }
}

extension SetupTourStop {
    var index: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

// MARK: All set

struct SetupFinishStep: View {
    let setup: SetupCoordinator
    let services: SetupServices

    var body: some View {
        let items = SetupSummary.items(facts, progress: setup.progress)
        SetupQuickPage(title: "You’re all set",
                       subtitle: "Here’s what’s on. Change anything later in Settings, or customize more now.") {
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Divider().padding(.leading, 36) }
                    row(item)
                        .setupEntrance(index + 1)
                }
            }
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: JRadius.row + 4))
            .overlay { RoundedRectangle(cornerRadius: JRadius.row + 4).strokeBorder(Color.primary.opacity(0.07)) }
        }
    }

    private func row(_ item: SetupSummaryItem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol(item.tone))
                .foregroundStyle(color(item.tone))
                .font(.system(size: 14))
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(item.title).font(JFont.body.weight(.medium)).frame(width: 120, alignment: .leading)
            Text(item.value).font(JFont.caption).foregroundStyle(.secondary).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(item.tone == .on ? "Change" : "Set Up") { setup.go(to: item.step) }
                .buttonStyle(.link)
                .font(JFont.caption)
                .accessibilityLabel("\(item.tone == .on ? "Change" : "Set up") \(item.title)")
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title): \(item.value)")
    }

    private var facts: SetupFacts {
        let notch = services.notch
        var facts = SetupFacts()
        facts.notchEnabled = notch.enabled
        let google = services.googleActions
        facts.googleTasks = [.connected, .syncing].contains(google.state(.tasks))
        facts.googleCalendar = [.connected, .syncing].contains(google.state(.calendar))
        facts.canvas = services.canvas.connected
        facts.reminders = switch services.reminders.permission {
        case .available: .allowed
        case .denied, .restricted: .denied
        case .unrequested: .notAsked
        }
        facts.notifications = switch services.nudges.authorization {
        case .authorized?, .provisional?: .allowed
        case .denied?: .denied
        default: .notAsked
        }
        facts.weather = notch.calendar.weather
        facts.musicShown = !notch.hidden.contains(.music)
        facts.musicPlayer = notch.player?.rawValue ?? "automatic player"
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
