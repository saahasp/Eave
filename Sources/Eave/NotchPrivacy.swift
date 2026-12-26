import AppKit
import CoreGraphics
import EaveDomain
import Observation
import SwiftUI

// Owner: privacy stream (Eave 2.6 · Notch Platform). Privacy mode, hiding the notch from capture and the Touch ID
// gate (ADR 0024): detection, the module shield that NotchContent's dispatch wraps every module in, and the Settings
// section. The rules are pure, in EaveDomain/PrivacyRules.swift. Detection uses public APIs only and needs no
// permission: no SkyLight, no window titles, no polling.

/// Notch privacy preferences, stored as "notch.privacy.<name>".
@Observable @MainActor
final class NotchPrivacyPreferences {
    /// Turn privacy mode on while the screen is mirrored or a meeting app shares it. On by default.
    var automatic = UserDefaults.standard.object(forKey: "notch.privacy.automatic") as? Bool ?? true {
        didSet { save(automatic, "automatic") }
    }
    /// `NSWindow.sharingType = .none` on the notch panels. On by default (ADR 0024).
    var hideFromCapture = UserDefaults.standard.object(forKey: "notch.privacy.hideFromCapture") as? Bool ?? true {
        didSet { save(hideFromCapture, "hideFromCapture") }
    }
    /// The Touch ID gate on Clipboard and Notes. Off by default. Change it through ``NotchUnlock/setRequired(_:)``,
    /// which asks before turning it off.
    var requireUnlock = UserDefaults.standard.bool(forKey: "notch.privacy.requireUnlock") {
        didSet { save(requireUnlock, "requireUnlock") }
    }

    init() {}

    private func save(_ value: Bool, _ key: String) { UserDefaults.standard.set(value, forKey: "notch.privacy.\(key)") }
}

/// How privacy mode treats a module's expanded content.
enum NotchPrivacyTreatment {
    case visible
    /// Layout and controls stay; text and images are redacted.
    case redacted
    /// The content is replaced by a placeholder.
    case placeholder
}

extension NotchModule {
    /// ADR 0024, "What privacy mode hides".
    var privacyTreatment: NotchPrivacyTreatment {
        switch self {
        case .clipboard, .notes: .placeholder
        case .music, .calendar, .tasks: .redacted
        case .focus, .countdowns, .camera, .shelf, .system, .agents: .visible
        }
    }

    /// Modules behind the optional Touch ID gate.
    var isGatedByUnlock: Bool { self == .clipboard || self == .notes }
}

/// Privacy mode and the Touch ID gate. Created by `NotchController`; reach it as `controller.privacy`. Sets
/// ``NotchPresentation/privacyActive``, which surfaces read. `init` has no side effects; detection runs between
/// `notchDidStart()` and `notchDidStop()`.
@Observable @MainActor
final class NotchPrivacy: NotchService {
    /// Why privacy mode is on, in a fixed order. Empty while it's off.
    private(set) var reasons: [NotchPrivacyReason] = []
    /// When a manual hour ends, while one runs.
    private(set) var manualUntil: Date?
    let unlock: NotchUnlock

    @ObservationIgnored private var state = NotchPrivacyState()
    @ObservationIgnored private let settings: NotchPreferences
    @ObservationIgnored private let presentation: NotchPresentation
    @ObservationIgnored private weak var controller: NotchController?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var running = false
    @ObservationIgnored private var sharing = false
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var recheck: Task<Void, Never>?
    @ObservationIgnored private var observationGeneration = 0

    private var preferences: NotchPrivacyPreferences { settings.privacy }
    var isActive: Bool { presentation.privacyActive }

    init(context: NotchContext) {
        settings = context.settings
        presentation = context.presentation
        unlock = NotchUnlock(preferences: context.settings.privacy)
    }

    // MARK: Lifecycle

    func attach(to controller: NotchController) { self.controller = controller }

    func notchDidStart() {
        guard !running else { return }
        running = true
        let workspace = NSWorkspace.shared.notificationCenter
        // Only launches and quits of the share helpers matter, so the full app list is read once, here.
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append((workspace, workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                guard let id, NotchPrivacySignals.shareHelpers.contains(id) else { return }
                MainActor.assumeIsolated {
                    self?.refreshSharing()
                    self?.evaluate()
                }
            }))
        }
        let screens: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
        observers.append((NotificationCenter.default, NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: screens)))
        observers.append((workspace, workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                           queue: .main, using: screens)))
        unlock.startWatching()
        refreshSharing()
        observePreferences()
        applyCaptureHiding()
        evaluate()
    }

    func notchDidStop() {
        running = false
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        expiry?.cancel()
        recheck?.cancel()
        unlock.stopWatching()
        if presentation.privacyActive { presentation.privacyActive = false }
    }

    private func observePreferences() {
        observationGeneration &+= 1
        let generation = observationGeneration
        withObservationTracking {
            _ = (preferences.automatic, preferences.hideFromCapture)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.running, generation == self.observationGeneration else { return }
                self.applyCaptureHiding()
                self.evaluate()
                self.observePreferences()
            }
        }
    }

    private func applyCaptureHiding() {
        controller?.setHiddenFromCapture(preferences.hideFromCapture)
    }

    // MARK: Manual control

    /// Turns privacy mode on for an hour, restarting the hour when it's already on.
    func turnOn() {
        state.turnOn(now: .now)
        publish()
    }

    /// Turns privacy mode off. A share or mirror happening now stays dismissed until it ends.
    func turnOff() {
        state.turnOff()
        publish()
    }

    // MARK: Detection

    /// The display configuration settles a moment after the notification, so check now and once more shortly after.
    private func screensChanged() {
        evaluate()
        recheck?.cancel()
        recheck = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1), tolerance: .milliseconds(250)) } catch { return }
            self?.evaluate()
        }
    }

    private func refreshSharing() {
        sharing = NotchPrivacySignals.sharing(runningBundleIDs: NSWorkspace.shared.runningApplications.map(\.bundleIdentifier))
    }

    private func evaluate() {
        guard running else { return }
        let detected = NotchPrivacySignals.detected(automatic: preferences.automatic, mirroring: Self.isMirroring(),
                                                    sharing: sharing)
        state.update(detected: detected, now: .now)
        publish()
    }

    private func publish() {
        let now = Date.now
        let reasons = state.reasons(now: now)
        if self.reasons != reasons { self.reasons = reasons }
        if manualUntil != state.manualUntil { manualUntil = state.manualUntil }
        let active = running && !reasons.isEmpty
        if presentation.privacyActive != active { presentation.privacyActive = active }
        scheduleExpiry()
    }

    /// Ends a manual hour on time.
    private func scheduleExpiry() {
        expiry?.cancel()
        expiry = nil
        guard running, let until = state.manualUntil else { return }
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow)), tolerance: .seconds(5)) }
            catch { return }
            self?.evaluate()
        }
    }

    /// Whether any online display is in a mirror set, with at least two online (CoreGraphics, public). Adapted from
    /// Veylit (MIT), Copyright (c) 2026 Veylit contributors: `PrivacyGuard.isMirroring` in src/Privacy.swift.
    static func isMirroring() -> Bool {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 1 else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return false }
        let mirrored = ids.prefix(Int(count)).contains { CGDisplayIsInMirrorSet($0) != 0 }
        return NotchPrivacySignals.mirroring(onlineDisplays: Int(count), anyInMirrorSet: mirrored)
    }

    // MARK: Gallery

    /// Render gallery only: shows privacy mode on for `reasons` without starting detection.
    func showPreview(reasons: [NotchPrivacyReason]) {
        self.reasons = reasons.sorted()
        presentation.privacyActive = !reasons.isEmpty
    }
}

// MARK: - Module shield

/// Wraps one module's expanded content in NotchContent's dispatch (ADR 0024): the privacy placeholder for Clipboard
/// and Notes, redaction for Music, Calendar and Tasks, and the Touch ID gate for Clipboard and Notes. Module files
/// don't implement any of it.
struct NotchPrivacyShield<Content: View>: View {
    let module: NotchModule
    let controller: NotchController
    @ViewBuilder let content: () -> Content

    private var privacy: NotchPrivacy { controller.privacy }
    private var unlock: NotchUnlock { privacy.unlock }

    var body: some View {
        let active = controller.presentation.privacyActive
        if active, module.privacyTreatment == .placeholder {
            NotchPrivacyPlaceholder(module: module, privacy: privacy)
        } else if module.isGatedByUnlock, unlock.isLocked() {
            NotchLockedPlaceholder(module: module, controller: controller)
        } else if module.isGatedByUnlock, unlock.required {
            content()
                .onAppear { unlock.beganShowing() }
                .onDisappear { unlock.endedShowing() }
        } else {
            // One view for both states, so turning privacy mode on or off keeps the module's own state.
            // The header's privacy button (NotchContent) says privacy mode is on and turns it off.
            content()
                .modifier(NotchPrivacyRedaction(active: active && module.privacyTreatment == .redacted))
        }
    }
}

/// Redacts content, such as the Now Playing row, while privacy mode is on.
struct NotchPrivacyRedaction: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        content
            .redacted(reason: active ? .placeholder : [])
            .accessibilityHidden(active)
    }
}

/// Shown instead of Clipboard or Notes while privacy mode is on.
private struct NotchPrivacyPlaceholder: View {
    let module: NotchModule
    let privacy: NotchPrivacy

    var body: some View {
        NotchShieldCard(symbol: "eye.slash", title: "\(module.rawValue) hidden", detail: detail) {
            Button("Turn Off Privacy Mode") { privacy.turnOff() }
                .buttonStyle(NotchPillButtonStyle())
        }
    }

    private var detail: String {
        if let detected = privacy.reasons.first(where: { $0 != .manual }) {
            return "\(detected.phrase), so privacy mode is on."
        }
        if let until = privacy.manualUntil {
            return "Privacy mode is on until \(until.formatted(date: .omitted, time: .shortened))."
        }
        return "Privacy mode is on."
    }
}

/// Shown instead of Clipboard or Notes while the Touch ID gate is locked.
private struct NotchLockedPlaceholder: View {
    let module: NotchModule
    let controller: NotchController

    private var unlock: NotchUnlock { controller.privacy.unlock }

    var body: some View {
        NotchShieldCard(symbol: "lock.fill", title: "\(module.rawValue) locked",
                        detail: unlock.problem ?? "Unlock with Touch ID or your password to see it.") {
            Button {
                // The click into the system dialog would otherwise dismiss an unpinned panel.
                if !controller.presentation.pinned { controller.setPinned(true) }
                Task { await unlock.unlock(reason: module == .notes ? "open your notes" : "show your clipboard history") }
            } label: {
                Label("Unlock", systemImage: "touchid")
            }
            .buttonStyle(NotchPillButtonStyle(prominent: true))
            .disabled(unlock.asking)
            .keyboardShortcut(.defaultAction)
        }
    }
}

/// The shared placeholder layout: a glyph, a title, a line of detail and one action, centered.
private struct NotchShieldCard<Action: View>: View {
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder let action: () -> Action

    var body: some View {
        VStack(spacing: JSpace.s) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.notchSecondary)
                .accessibilityHidden(true)
            Text(title)
                .font(NotchStyle.rowTitle)
                .foregroundStyle(.notchPrimary)
            Text(detail)
                .font(NotchStyle.meta)
                .foregroundStyle(.notchSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            action()
                .padding(.top, 2)
        }
        .padding(JSpace.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .notchCard(radius: NotchStyle.panelRadius)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Settings

/// Settings → Notch → Privacy.
struct NotchPrivacySettings: View {
    @Bindable var settings: NotchPreferences
    let controller: NotchController?
    @State private var changingLock = false

    private var privacy: NotchPrivacy? { controller?.privacy }

    var body: some View {
        @Bindable var preferences = settings.privacy
        Section {
            LabeledContent("Privacy mode") {
                HStack {
                    Text(status).foregroundStyle(.secondary)
                    if let privacy {
                        if privacy.isActive {
                            Button("Turn Off") { privacy.turnOff() }
                        } else {
                            Button("Turn On for 1 Hour") { privacy.turnOn() }
                        }
                    }
                }
            }
            Toggle("Turn on automatically while the screen is shared or mirrored", isOn: $preferences.automatic)
            Toggle("Hide the notch from screenshots and screen recordings", isOn: $preferences.hideFromCapture)
            Toggle("Require Touch ID for Clipboard and Notes", isOn: Binding(get: { preferences.requireUnlock }, set: { on in
                guard let unlock = privacy?.unlock else {
                    // Without a running notch there's nothing to unlock; only allow turning the lock on.
                    if on { preferences.requireUnlock = true }
                    return
                }
                changingLock = true
                Task {
                    await unlock.setRequired(on)
                    changingLock = false
                }
            }))
            .disabled(changingLock)
        } header: {
            Text("Privacy")
        } footer: {
            SettingsFooter("Privacy mode hides Clipboard and Notes, replaces titles in Music, Calendar and Tasks with gray bars, and pauses clipboard history. It turns on by itself while a display mirrors this screen or Zoom, Webex or Teams shares it. Eave can’t tell when a browser shares your screen, such as in Google Meet, so turn it on from the notch’s right-click menu; it turns off after an hour. While Clipboard and Notes are locked, one unlock lasts until 5 minutes after you last look at them, and locking or sleeping your Mac locks them again. Turning the lock off asks first.")
        }
    }

    private var status: String {
        guard let privacy else { return "Off" }
        guard privacy.isActive else { return "Off" }
        if privacy.reasons.contains(where: { $0 != .manual }) { return "On while sharing or mirroring" }
        if let until = privacy.manualUntil { return "On until \(until.formatted(date: .omitted, time: .shortened))" }
        return "On"
    }
}
