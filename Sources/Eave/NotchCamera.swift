// Owner: media and system stream (Eave 2.6 · Notch Platform). The camera mirror service; the views are in
// NotchCameraModule.swift.

import AppKit
import AVFoundation
import EavePlatform
import Observation
import SwiftUI

/// The notch mirror. Capture starts only from an explicit action (choosing the Camera module or Turn On Camera) and
/// stops when the module changes, the panel closes or hides, Eave resigns active, the session ends, the Mac sleeps
/// or Eave quits. Device discovery, session configuration, start and stop all run on a private serial queue, so the
/// main thread never blocks on AVFoundation.
@Observable @MainActor
final class NotchCamera {
    enum State: Equatable {
        case closed, permission, denied, starting, active, unavailable
    }

    enum Framing: String, CaseIterable, Identifiable {
        case fill = "Fill", fit = "Fit"
        var id: Self { self }
        var symbol: String { self == .fill ? "rectangle.inset.filled" : "rectangle.center.inset.filled" }
    }

    struct Device: Hashable, Identifiable, Sendable {
        let id: String
        let name: String
    }

    private(set) var state: State = .closed
    private(set) var devices: [Device] = []
    var selection: String?
    /// Framing choices last for the app session, so reopening the mirror keeps them.
    var mirrored = true
    var framing: Framing = .fill
    private let capture = Capture()
    private var generation = 0
    /// The system permission prompt can take activation from Eave, so resigning active must not cancel it.
    private var requestingAccess = false
    private var failures: [any NSObjectProtocol] = []

    var session: AVCaptureSession { capture.session }

    func open() {
        guard state == .closed else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: start()
        case .notDetermined: state = .permission
        default: state = .denied
        }
    }

    func request() {
        guard state == .permission else { return }
        state = .starting
        requestingAccess = true
        let current = generation
        Task {
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            requestingAccess = false
            guard generation == current else { return }
            if allowed { start() } else { state = .denied }
        }
    }

    func start() {
        generation += 1
        let current = generation
        failures.forEach(NotificationCenter.default.removeObserver)
        failures = [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: session, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.generation == current else { return }
                    self.stop()
                    self.state = .unavailable
                }
            }
        }
        state = .starting
        let preferred = selection
        Task {
            let result = await capture.start(preferred: preferred)
            guard generation == current else { return }
            devices = result.devices
            selection = result.selection
            state = result.running ? .active : .unavailable
        }
    }

    /// Stop capture now. The queued teardown runs after any in-flight start, so a start that finishes late is
    /// stopped too.
    func stop() {
        generation += 1
        failures.forEach(NotificationCenter.default.removeObserver)
        failures.removeAll()
        guard state != .closed else { return }
        state = .closed
        capture.stop()
    }

    /// Stop when Eave resigns active, except while the permission prompt is up.
    func stopForDeactivation() {
        guard !requestingAccess else { return }
        stop()
    }

    func drain() async { await capture.drain() }

    private final class Capture: @unchecked Sendable {
        struct Result: Sendable {
            let devices: [Device]
            let selection: String?
            let running: Bool
        }

        let session = AVCaptureSession()
        private let queue = DispatchQueue(label: AppIdentity.scoped("notch.camera"), qos: .userInitiated)

        func start(preferred: String?) async -> Result {
            await withCheckedContinuation { continuation in
                queue.async {
                    self.removeInput()
                    let found = AVCaptureDevice.DiscoverySession(
                        deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video,
                        position: .unspecified
                    ).devices
                    let devices = found.map { Device(id: $0.uniqueID, name: $0.localizedName) }
                    let id = preferred.flatMap { id in devices.contains { $0.id == id } ? id : nil }
                        ?? AVCaptureDevice.default(for: .video)?.uniqueID ?? devices.first?.id
                    guard let id, let device = AVCaptureDevice(uniqueID: id),
                          let input = try? AVCaptureDeviceInput(device: device),
                          self.session.canAddInput(input) else {
                        continuation.resume(returning: Result(devices: devices, selection: id, running: false))
                        return
                    }
                    self.session.beginConfiguration()
                    self.session.addInput(input)
                    if self.session.canSetSessionPreset(.hd1280x720) { self.session.sessionPreset = .hd1280x720 }
                    else if self.session.canSetSessionPreset(.medium) { self.session.sessionPreset = .medium }
                    self.session.commitConfiguration()
                    self.session.startRunning()
                    let running = self.session.isRunning
                    if !running { self.removeInput() }
                    continuation.resume(returning: Result(devices: devices, selection: id, running: running))
                }
            }
        }

        func stop() { queue.async { self.removeInput() } }

        func drain() async {
            await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
        }

        private func removeInput() {
            if session.isRunning { session.stopRunning() }
            session.beginConfiguration()
            for input in session.inputs { session.removeInput(input) }
            session.commitConfiguration()
        }
    }
}
