import AppKit
import EaveDomain
import LocalAuthentication
import Observation

// Owner: privacy stream (Eave 2.6 · Notch Platform). The optional Touch ID gate in front of the Clipboard and Notes
// modules (ADR 0024). Adapted from Veylit (MIT), Copyright (c) 2026 Veylit contributors: `Unlock` in src/Unlock.swift.
//
// macOS does the asking and only answers yes or no; Eave never sees a fingerprint or password. The gate keeps
// someone at an unlocked Mac out of the two modules. It doesn't encrypt the files behind them: that's FileVault's job.

/// The gate's state. Owned by ``NotchPrivacy``; reach it as `controller.privacy.unlock`. Off unless
/// **Require Touch ID for Clipboard and Notes** is on. Locks again when the screen locks, the screens or the Mac sleep,
/// or the session is switched away, and 5 minutes after a gated module was last shown.
@Observable @MainActor
final class NotchUnlock {
    enum Outcome: Equatable {
        case unlocked
        /// The person dismissed the dialog.
        case cancelled
        /// Neither Touch ID nor the Mac's password can be used.
        case unavailable
        case failed
    }

    private(set) var grace = NotchUnlockGrace()
    /// The system dialog is showing.
    private(set) var asking = false
    /// A short message after an unlock that didn't work. Cleared by the next attempt.
    private(set) var problem: String?

    /// Replaced in tests and gallery renders.
    @ObservationIgnored var authenticate: (String) async -> Outcome = NotchUnlock.systemAuthenticate
    @ObservationIgnored private let preferences: NotchPrivacyPreferences
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var expiry: Task<Void, Never>?

    init(preferences: NotchPrivacyPreferences) {
        self.preferences = preferences
    }

    /// Whether the gate is on.
    var required: Bool { preferences.requireUnlock }

    /// Whether a gated module must show the locked placeholder now.
    func isLocked(now: Date = .now) -> Bool { required && !grace.isUnlocked(now: now) }

    /// Asks macOS for Touch ID or the password. A yes unlocks both modules.
    @discardableResult
    func unlock(reason: String) async -> Outcome {
        guard !asking else { return .failed }
        asking = true
        problem = nil
        let outcome = await authenticate(reason)
        asking = false
        switch outcome {
        case .unlocked:
            grace.didAuthenticate(at: .now)
            scheduleExpiry()
        case .cancelled: break
        case .unavailable: problem = "Touch ID and your Mac’s password aren’t available."
        case .failed: problem = "Not unlocked. Try again."
        }
        return outcome
    }

    /// Turns the gate on or off. Turning it off asks first, or anyone at the Mac could. Returns whether it changed.
    @discardableResult
    func setRequired(_ on: Bool) async -> Bool {
        guard on != preferences.requireUnlock else { return true }
        if on {
            grace.lock()
            preferences.requireUnlock = true
            return true
        }
        guard await unlock(reason: "turn off the lock on Clipboard and Notes") == .unlocked else { return false }
        preferences.requireUnlock = false
        return true
    }

    /// A gated module appeared on screen.
    func beganShowing() {
        grace.beganShowing(now: .now)
        expiry?.cancel()
    }

    /// A gated module left the screen; the grace runs from now.
    func endedShowing() {
        grace.endedShowing(now: .now)
        scheduleExpiry()
    }

    func relock() {
        expiry?.cancel()
        expiry = nil
        if grace != NotchUnlockGrace(grace: grace.grace) { grace.lock() }
    }

    /// Locks once the grace ends, so the state is explicit rather than only a comparison with the clock.
    private func scheduleExpiry() {
        expiry?.cancel()
        guard let until = grace.expiry(now: .now) else { return }
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow)), tolerance: .seconds(1)) }
            catch { return }
            guard let self, self.grace.expiry(now: .now).map({ $0 <= .now }) ?? false else { return }
            self.relock()
        }
    }

    // MARK: Lifecycle

    /// Locks again on screen lock, screen or system sleep and a session switch. Runs while the notch runs.
    func startWatching() {
        guard observers.isEmpty else { return }
        let relock: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.relock() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            observers.append((workspace, workspace.addObserver(forName: name, object: nil, queue: .main, using: relock)))
        }
        // Undocumented but long-standing, and public to observe. The screens-sleep signal and the grace still apply if
        // it's ever not posted (ADR 0024).
        let distributed = DistributedNotificationCenter.default()
        observers.append((distributed, distributed.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil,
                                                               queue: .main, using: relock)))
    }

    func stopWatching() {
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        relock()
    }

    // MARK: System

    /// Touch ID or an Apple Watch when available, the Mac's password otherwise (`.deviceOwnerAuthentication`).
    nonisolated static func systemAuthenticate(_ reason: String) async -> Outcome {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return .unavailable }
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, error in
                let code = (error as? LAError)?.code
                let outcome: Outcome = ok ? .unlocked
                    : code == .userCancel || code == .appCancel || code == .systemCancel ? .cancelled : .failed
                continuation.resume(returning: outcome)
            }
        }
    }
}
