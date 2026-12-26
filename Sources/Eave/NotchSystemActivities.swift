import AppIntents
import AppKit
import AVFoundation
import CoreAudio
import Foundation
import IOKit.ps
import EaveDomain
import EavePlatform
import Observation
import SwiftUI

// Owner: live activities stream (Eave 2.6 · Notch Platform). System activities for the closed tab: a meeting about
// to start, camera and microphone in use, battery, and the Focus mode indicator. Rules live in
// `EaveDomain/NotchSystemSignals.swift`; this file holds the event-driven monitors and the provider.
//
// Focus mode indicator: this signing team can't include the Focus Status capability (`com.apple.developer.focus-status`
// fails provisioning), so `INFocusStatusCenter` is unavailable. Eave instead offers an App Intents Focus filter,
// ``EaveFocusFilter``, that the person adds to a Focus in System Settings. It needs no capability or permission and
// never reads private Do Not Disturb stores (ADR 0017).
//
// Priorities (ADR 0017): a meeting starting within the lead time and a low-battery alert are critical; a meeting in
// progress, camera or microphone in use, the 4-second charging flash and the full-charge alert are live; the Focus
// indicator and the battery percentage are ambient.

/// Camera and microphone in use, battery, the Focus filter and the next meeting. Monitors run only between
/// `notchDidStart()` and `notchDidStop()`, and only while their setting is on.
@Observable @MainActor
final class SystemActivityProvider: NotchActivityProvider, NotchService {
    let providerID = "eave.system"
    @ObservationIgnored private let context: NotchContext
    @ObservationIgnored private let devices: DeviceUsageMonitor
    @ObservationIgnored private let battery: BatteryMonitor
    @ObservationIgnored private let focus: NotchFocusFilterState
    @ObservationIgnored private var running = false
    @ObservationIgnored private var clearFlash: Task<Void, Never>?
    @ObservationIgnored private var clearAlert: Task<Void, Never>?
    @ObservationIgnored private var tracker = NotchBatteryTracker()

    /// The 4-second plug-in or unplug flash.
    private var flash: (reading: NotchBatteryReading, at: Date)?
    /// A low or full-charge alert waiting to be seen or dismissed.
    private var alert: (event: NotchBatteryEvent, reading: NotchBatteryReading, at: Date)?
    /// Meeting occurrences the person dismissed, until relaunch.
    private var dismissedMeetings: Set<String> = []

    static let flashDuration: Duration = .seconds(4)

    init(context: NotchContext, devices: DeviceUsageMonitor = DeviceUsageMonitor(), battery: BatteryMonitor = BatteryMonitor(),
         focus: NotchFocusFilterState = .shared) {
        self.context = context
        self.devices = devices
        self.battery = battery
        self.focus = focus
    }

    private var preferences: NotchActivityPreferences { context.settings.activity }

    // MARK: Lifecycle

    func notchDidStart() {
        guard !running else { return }
        running = true
        battery.onReading = { [weak self] reading in self?.received(reading) }
        observePreferences()
        focus.reconcile()
    }

    func notchDidStop() {
        running = false
        devices.stop()
        battery.stop()
        battery.onReading = nil
        tracker = NotchBatteryTracker()
        clearFlash?.cancel()
        clearAlert?.cancel()
        flash = nil
        alert = nil
    }

    /// Starts or stops each monitor as its settings change.
    private func observePreferences() {
        guard running else { return }
        let preferences = preferences
        let (wantsDevices, wantsBattery) = withObservationTracking {
            (preferences.devicesInUse,
             preferences.batteryCharging || preferences.batteryLow || preferences.batteryFull || preferences.batteryPercent)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observePreferences() }
        }
        if wantsDevices { devices.start() } else { devices.stop() }
        if wantsBattery {
            battery.start()
        } else {
            battery.stop()
            tracker = NotchBatteryTracker()
        }
    }

    private func received(_ reading: NotchBatteryReading) {
        let preferences = preferences
        let events = tracker.update(reading, fullThreshold: preferences.batteryFull ? preferences.batteryFullThreshold : nil)
        let now = Date.now
        for event in events {
            switch event {
            case .pluggedIn, .unplugged:
                // Power resolves the alert it changes: plugging in answers a low alert, unplugging ends a full one.
                switch (event, alert?.event) {
                case (.pluggedIn, .low?), (.unplugged, .full?): dismissAlert()
                default: break
                }
                guard preferences.batteryCharging else { continue }
                flash = (reading, now)
                clearFlash?.cancel()
                clearFlash = Task { [weak self] in
                    do { try await Task.sleep(for: Self.flashDuration, tolerance: .milliseconds(200)) } catch { return }
                    self?.flash = nil
                }
            case .low(let threshold):
                guard preferences.batteryLow else { continue }
                // 20 % clears itself after two minutes; 10 % stays until dismissed or plugged in.
                show(alert: event, reading: reading, at: now,
                     for: threshold > NotchBatteryTracker.lowThresholds.last ?? 10 ? .seconds(120) : nil)
            case .full:
                guard preferences.batteryFull else { continue }
                show(alert: event, reading: reading, at: now, for: .seconds(30))
            }
        }
    }

    private func show(alert event: NotchBatteryEvent, reading: NotchBatteryReading, at date: Date, for duration: Duration?) {
        alert = (event, reading, date)
        clearAlert?.cancel()
        clearAlert = duration.map { duration in
            Task { [weak self] in
                do { try await Task.sleep(for: duration, tolerance: .seconds(1)) } catch { return }
                self?.alert = nil
            }
        }
        AccessibilityNotification.Announcement(alertSpoken(event, reading)).post()
    }

    private func dismissAlert() {
        clearAlert?.cancel()
        alert = nil
    }

    // MARK: Activities

    var activities: [NotchActivity] {
        let preferences = preferences
        var result: [NotchActivity] = []
        if preferences.meetingCountdown, let meeting = meetingActivity(now: .now, lead: preferences.meetingLead) {
            result.append(meeting)
        }
        if preferences.devicesInUse, let usage = devicesActivity { result.append(usage) }
        if let flash, preferences.batteryCharging { result.append(flashActivity(flash.reading, at: flash.at)) }
        if let alert {
            let enabled = if case .full = alert.event { preferences.batteryFull } else { preferences.batteryLow }
            if enabled { result.append(alertActivity(alert.event, reading: alert.reading, at: alert.at)) }
        }
        if preferences.batteryPercent, let reading = battery.reading, flash == nil {
            result.append(NotchActivity(
                id: "battery", priority: .ambient, width: .short,
                leading: .symbol(reading.symbol, tint: reading.isLow ? JColor.overdue : nil),
                trailing: .text(reading.label, tint: reading.isLow ? JColor.overdue : nil),
                detail: battery.detail(for: reading), accessibilityLabel: battery.spoken(for: reading),
                module: .system, updated: .distantPast
            ))
        }
        if preferences.focusMode, let since = focus.activeSince {
            result.append(NotchActivity(
                id: "focus-mode", priority: .ambient, width: .minimal, leading: .symbol("moon.fill"),
                detail: "Focus", accessibilityLabel: "Focus is on", module: .focus, updated: since
            ))
        }
        return result
    }

    /// The meeting countdown: "in 4 min" before a timed event within the lead, then "Now" with progress.
    private func meetingActivity(now: Date, lead: Int) -> NotchActivity? {
        let calendar = Calendar.autoupdatingCurrent
        var occurrences: [String: CalendarOccurrence] = [:]
        var candidates: [NotchMeetingCountdown.Candidate] = []
        for offset in 0...1 {
            guard let date = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
            let day = GoogleDay(date, in: calendar.timeZone)
            for collection in GoogleSnapshot.CalendarList.deduplicated(context.google.calendarProjection(on: day)) {
                for event in collection.events {
                    guard case .timed(let start, let end, _) = event.timing else { continue }
                    let id = "\(collection.id)/\(event.id)/\(Int(start.timeIntervalSinceReferenceDate))"
                    guard occurrences[id] == nil else { continue }
                    occurrences[id] = CalendarOccurrence(collection: collection, event: event)
                    candidates.append(.init(id: id, start: start, end: end))
                }
            }
        }
        guard let countdown = NotchMeetingCountdown.resolve(candidates, now: now, lead: TimeInterval(lead * 60),
                                                            dismissed: dismissedMeetings),
              let occurrence = occurrences[countdown.id] else { return nil }
        let title = occurrence.event.title.isEmpty ? "Untitled event" : occurrence.event.title
        let link = occurrence.meetingURL
        var actions: [NotchActivity.Action] = []
        if let link {
            actions.append(.init(id: "join", title: "Join \(title)", symbol: "video.fill", label: "Join", prominent: true) {
                NSWorkspace.shared.open(link)
            })
        }
        let id = countdown.id
        actions.append(.dismiss(title) { [weak self] in self?.dismissedMeetings.insert(id) })
        let upcoming = countdown.priority == .critical
        return NotchActivity(
            id: "meeting", priority: countdown.priority, width: upcoming ? .standard : .short,
            leading: .symbol(link == nil ? "calendar" : "video.fill", tint: JColor.accent),
            trailing: .text(countdown.label, tint: upcoming ? JColor.accent : nil),
            compactTrailing: .text(countdown.shortLabel, tint: upcoming ? JColor.accent : nil),
            detail: title, accessibilityLabel: countdown.spoken(title: title), progress: countdown.progress,
            progressTint: occurrence.collection.displayColor, module: .calendar, updated: countdown.start,
            expires: countdown.end > countdown.start ? countdown.end : nil, actions: actions
        )
    }

    /// The macOS privacy indicator colors: green for the camera, orange for the microphone. On the island both sit in
    /// the right ear, beside where macOS draws its own indicator.
    private var devicesActivity: NotchActivity? {
        // Eave's own camera mirror isn't another app's use, and the open Camera module already shows it.
        let mirror = [.active, .starting].contains(context.camera.state)
        let camera = mirror ? nil : devices.cameraSince
        let microphone = devices.microphoneSince
        let cameraSymbol = NotchActivity.Content.symbol("video.fill", tint: JColor.complete)
        let microphoneSymbol = NotchActivity.Content.symbol("mic.fill", tint: JColor.attention)
        switch (camera, microphone) {
        case let (camera?, microphone?):
            return NotchActivity(id: "devices", priority: .live, width: .short, leading: cameraSymbol,
                                 trailing: microphoneSymbol, detail: "In use",
                                 accessibilityLabel: "Camera and microphone in use", updated: max(camera, microphone),
                                 island: .trailing)
        case let (camera?, nil):
            return NotchActivity(id: "devices", priority: .live, width: .minimal, leading: cameraSymbol,
                                 detail: "Camera in use", accessibilityLabel: "Camera in use", updated: camera,
                                 island: .trailing)
        case let (nil, microphone?):
            return NotchActivity(id: "devices", priority: .live, width: .minimal, leading: microphoneSymbol,
                                 detail: "Microphone in use", accessibilityLabel: "Microphone in use", updated: microphone,
                                 island: .trailing)
        case (nil, nil):
            return nil
        }
    }

    private func flashActivity(_ reading: NotchBatteryReading, at date: Date) -> NotchActivity {
        NotchActivity(
            id: "power", priority: .live, width: .short,
            leading: .live(NotchLiveContent { BatteryFlashSymbol(reading: reading) }),
            trailing: .text(reading.label, tint: reading.pluggedIn ? JColor.complete : nil),
            detail: battery.flashDetail(for: reading),
            accessibilityLabel: (reading.pluggedIn ? "Plugged in, " : "On battery, ") + battery.spoken(for: reading),
            module: .system, updated: date, expires: date.addingTimeInterval(4)
        )
    }

    private func alertActivity(_ event: NotchBatteryEvent, reading: NotchBatteryReading, at date: Date) -> NotchActivity {
        let dismiss = NotchActivity.Action.dismiss("battery alert") { [weak self] in self?.dismissAlert() }
        if case .full = event {
            return NotchActivity(
                id: "battery-alert", priority: .live, width: .short,
                leading: .symbol("battery.100percent", tint: JColor.complete),
                trailing: .text(reading.label, tint: JColor.complete), detail: "Charged",
                accessibilityLabel: alertSpoken(event, reading), module: .system, updated: date, actions: [dismiss]
            )
        }
        return NotchActivity(
            id: "battery-alert", priority: .critical, width: .standard,
            leading: .symbol(reading.percent <= 12 ? "battery.0percent" : "battery.25percent", tint: JColor.overdue),
            trailing: .text("Low \(reading.label)", tint: JColor.overdue),
            compactTrailing: .text(reading.label, tint: JColor.overdue),
            detail: BatteryTime.phrase(minutes: battery.minutesRemaining, charging: false, onBattery: true)
                .map { "\($0) · Plug in soon" } ?? "Plug in soon",
            accessibilityLabel: alertSpoken(event, reading), module: .system, updated: date, actions: [dismiss]
        )
    }

    private func alertSpoken(_ event: NotchBatteryEvent, _ reading: NotchBatteryReading) -> String {
        switch event {
        case .full: "Battery charged to \(reading.percent) percent"
        default: "Low battery, \(reading.percent) percent"
        }
    }

    // MARK: Gallery

    /// Render gallery only: fixed system state for a controller that is never started.
    func preview(camera: Bool = false, microphone: Bool = false, battery reading: NotchBatteryReading? = nil,
                 minutes: Int? = nil, power: BatteryPower? = nil, alert event: NotchBatteryEvent? = nil,
                 focus: Bool? = nil, at date: Date = .now) {
        devices.preview(camera: camera ? date : nil, microphone: microphone ? date : nil)
        battery.preview(reading, minutes: minutes, power: power)
        if let event, let reading { alert = (event, reading, date) }
        if let focus { self.focus.preview(active: focus ? date : nil) }
    }
}

/// The plug-in flash: a bolt that bounces once, or the battery level when unplugged. Still under Reduce Motion.
private struct BatteryFlashSymbol: View {
    let reading: NotchBatteryReading
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bounced = false

    var body: some View {
        Image(systemName: reading.pluggedIn ? "bolt.fill" : reading.symbol)
            .foregroundStyle(reading.pluggedIn ? JColor.complete : .primary)
            .symbolEffect(.bounce, value: bounced)
            .onAppear { if !reduceMotion { bounced = true } }
    }
}

// MARK: Camera and microphone

/// Whether another app uses a camera or a microphone, from public, event-driven signals that need no permission and
/// never open a device: `AVCaptureDevice.isInUseByAnotherApplication` through key-value observation, and CoreAudio's
/// `kAudioDevicePropertyDeviceIsRunningSomewhere` listeners on every input device.
@Observable @MainActor
final class DeviceUsageMonitor {
    /// When the current use began, or nil while unused.
    private(set) var cameraSince: Date?
    private(set) var microphoneSince: Date?
    @ObservationIgnored private var watchers: (camera: CameraUseWatcher, microphone: AudioInputWatcher)?

    init() {}

    func start() {
        guard watchers == nil else { return }
        let camera = CameraUseWatcher(), microphone = AudioInputWatcher()
        watchers = (camera, microphone)
        camera.start { [weak self] inUse in
            Task { @MainActor in self?.update(\.cameraSince, inUse) }
        }
        microphone.start { [weak self] inUse in
            Task { @MainActor in self?.update(\.microphoneSince, inUse) }
        }
    }

    func stop() {
        guard let watchers else { return }
        watchers.camera.stop()
        watchers.microphone.stop()
        self.watchers = nil
        cameraSince = nil
        microphoneSince = nil
    }

    private func update(_ key: ReferenceWritableKeyPath<DeviceUsageMonitor, Date?>, _ inUse: Bool) {
        guard watchers != nil else { return }
        if inUse, self[keyPath: key] == nil { self[keyPath: key] = .now }
        if !inUse, self[keyPath: key] != nil { self[keyPath: key] = nil }
    }

    func preview(camera: Date?, microphone: Date?) {
        cameraSince = camera
        microphoneSince = microphone
    }
}

/// Watches every video capture device for use by another app. Discovery and observation run on a private queue.
private final class CameraUseWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: AppIdentity.scoped("notch.camera-use"), qos: .utility)
    // Accessed only on `queue`.
    private var discovery: AVCaptureDevice.DiscoverySession?
    private var devicesObservation: NSKeyValueObservation?
    private var observations: [String: NSKeyValueObservation] = [:]
    private var report: (@Sendable (Bool) -> Void)?
    private var last: Bool?

    func start(_ report: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            self.report = report
            let discovery = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video,
                position: .unspecified
            )
            self.discovery = discovery
            // Connecting or removing a camera changes `devices`.
            devicesObservation = discovery.observe(\.devices, options: [.new]) { [weak self] _, _ in
                guard let self else { return }
                queue.async { self.observeDevices() }
            }
            observeDevices()
        }
    }

    func stop() {
        queue.async { [self] in
            devicesObservation?.invalidate()
            devicesObservation = nil
            observations.values.forEach { $0.invalidate() }
            observations.removeAll()
            discovery = nil
            report = nil
            last = nil
        }
    }

    private func observeDevices() {
        guard let discovery else { return }
        let devices = discovery.devices
        let ids = Set(devices.map(\.uniqueID))
        for (id, observation) in observations where !ids.contains(id) {
            observation.invalidate()
            observations[id] = nil
        }
        for device in devices where observations[device.uniqueID] == nil {
            observations[device.uniqueID] = device.observe(\.isInUseByAnotherApplication, options: [.new]) { [weak self] _, _ in
                guard let self else { return }
                queue.async { self.evaluate() }
            }
        }
        evaluate()
    }

    private func evaluate() {
        guard let discovery, let report else { return }
        let inUse = discovery.devices.contains { $0.isInUseByAnotherApplication }
        guard inUse != last else { return }
        last = inUse
        report(inUse)
    }
}

/// Listens for another process recording audio, through CoreAudio's per-process `IsRunningInput`. A device-level
/// "running somewhere" check would also fire for a headset or audio interface that's only playing, because those
/// devices have input and output on one device. Eave itself never records audio, and reading process objects needs
/// no permission.
private final class AudioInputWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: AppIdentity.scoped("notch.audio-input"), qos: .utility)
    // Accessed only on `queue`.
    private var processesListener: AudioObjectPropertyListenerBlock?
    private var listeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var report: (@Sendable (Bool) -> Void)?
    private var last: Bool?

    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static let ownPID = ProcessInfo.processInfo.processIdentifier

    func start(_ report: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            self.report = report
            var address = Self.address(kAudioHardwarePropertyProcessObjectList)
            let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.refreshProcesses() }
            if AudioObjectAddPropertyListenerBlock(Self.system, &address, queue, listener) == noErr {
                processesListener = listener
            }
            refreshProcesses()
        }
    }

    func stop() {
        queue.async { [self] in
            if let processesListener {
                var address = Self.address(kAudioHardwarePropertyProcessObjectList)
                AudioObjectRemovePropertyListenerBlock(Self.system, &address, queue, processesListener)
            }
            processesListener = nil
            for id in Array(listeners.keys) { removeListener(id) }
            report = nil
            last = nil
        }
    }

    private func refreshProcesses() {
        guard report != nil else { return }
        let processes = Set(Self.processIDs().filter { process in
            guard let pid = Self.pid(of: process), pid != Self.ownPID else { return false }
            return !Self.isSystemService(pid)
        })
        for id in listeners.keys where !processes.contains(id) { removeListener(id) }
        for id in processes where listeners[id] == nil {
            var address = Self.address(kAudioProcessPropertyIsRunningInput)
            let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.evaluate() }
            if AudioObjectAddPropertyListenerBlock(id, &address, queue, listener) == noErr { listeners[id] = listener }
        }
        evaluate()
    }

    private func removeListener(_ id: AudioObjectID) {
        guard let listener = listeners.removeValue(forKey: id) else { return }
        var address = Self.address(kAudioProcessPropertyIsRunningInput)
        AudioObjectRemovePropertyListenerBlock(id, &address, queue, listener)
    }

    private func evaluate() {
        guard let report else { return }
        let running = listeners.keys.contains { Self.flag(kAudioProcessPropertyIsRunningInput, of: $0) }
        guard running != last else { return }
        last = running
        report(running)
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func processIDs() -> [AudioObjectID] {
        var address = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func pid(of process: AudioObjectID) -> pid_t? {
        var address = address(kAudioProcessPropertyPID)
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &pid) == noErr ? pid : nil
    }

    /// macOS services such as `corespeechd` ("Hey Siri") hold the microphone open all the time, and macOS doesn't
    /// count them either. Apps in /System/Applications, such as FaceTime, still count.
    static func isSystemService(_ pid: pid_t) -> Bool {
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = Int(proc_pidpath(pid, &buffer, UInt32(buffer.count)))
        if length > 0 {
            return NotchMicrophoneRule.isSystemService(executablePath: String(decoding: buffer.prefix(length), as: UTF8.self))
        }
        // Where the sandbox hides the path, an app or app helper is still known to Launch Services; a daemon isn't.
        guard let path = NSRunningApplication(processIdentifier: pid)?.executableURL?.path else { return true }
        return NotchMicrophoneRule.isSystemService(executablePath: path)
    }

    private static func flag(_ selector: AudioObjectPropertySelector, of process: AudioObjectID) -> Bool {
        var address = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr && value != 0
    }
}

// MARK: Battery

/// The internal battery, from `IOPSNotificationCreateRunLoopSource`: macOS calls back when a power source changes,
/// so nothing polls. Macs without a battery never report a reading.
@Observable @MainActor
final class BatteryMonitor {
    private(set) var reading: NotchBatteryReading?
    /// Minutes to full while charging or to empty on battery, when macOS has an estimate.
    private(set) var minutesRemaining: Int?
    /// Charging or discharging watts and the charger's rating, as far as macOS reports them. Read with each power
    /// source change, never polled (BatteryPowerProbe in SystemStats.swift).
    private(set) var power: BatteryPower?
    @ObservationIgnored var onReading: ((NotchBatteryReading) -> Void)?
    @ObservationIgnored private var source: CFRunLoopSource?
    @ObservationIgnored private var box: Unmanaged<Callback>?

    /// Holds the monitor weakly for the C callback's context pointer.
    private final class Callback {
        weak var monitor: BatteryMonitor?
        init(_ monitor: BatteryMonitor) { self.monitor = monitor }
    }

    init() {}

    func start() {
        guard source == nil else { return }
        guard let first = Self.read() else { return } // No battery: nothing to watch.
        let box = Unmanaged.passRetained(Callback(self))
        guard let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let callback = Unmanaged<Callback>.fromOpaque(context).takeUnretainedValue()
            // The source is on the main run loop, so this runs on the main thread.
            MainActor.assumeIsolated { callback.monitor?.refresh() }
        }, box.toOpaque())?.takeRetainedValue() else {
            box.release()
            return
        }
        self.box = box
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        apply(first)
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode) }
        source = nil
        box?.release()
        box = nil
        reading = nil
        minutesRemaining = nil
        power = nil
    }

    private func refresh() {
        guard source != nil, let reading = Self.read() else { return }
        apply(reading)
    }

    private func apply(_ new: (reading: NotchBatteryReading, minutes: Int?, power: BatteryPower?)) {
        if minutesRemaining != new.minutes { minutesRemaining = new.minutes }
        if power != new.power { power = new.power }
        if reading != new.reading { reading = new.reading }
        onReading?(new.reading)
    }

    func preview(_ reading: NotchBatteryReading?, minutes: Int? = nil, power: BatteryPower? = nil) {
        self.reading = reading
        minutesRemaining = minutes
        self.power = power
    }

    /// The floating tab's battery detail: "1 h 10 min to full · Charging at 42 W", "4 h 5 min left", "Charging".
    func detail(for reading: NotchBatteryReading) -> String? {
        let time = BatteryTime.phrase(minutes: minutesRemaining, charging: reading.charging, onBattery: !reading.pluggedIn)
        let watts = power?.summary(charging: reading.charging, onBattery: !reading.pluggedIn)
        let parts = [time, watts].compactMap { $0 }
        if parts.isEmpty { return reading.charging ? "Charging" : nil }
        return parts.joined(separator: " · ")
    }

    /// The plug-in flash's detail: "Charging · 65 W charger", "Plugged in", "On battery · 4 h 5 min left".
    func flashDetail(for reading: NotchBatteryReading) -> String {
        let state = reading.pluggedIn ? (reading.charging ? "Charging" : "Plugged in") : "On battery"
        // Right after plugging in the current is still ramping, so the charger's rating says more than the watts.
        let extra = reading.pluggedIn
            ? power?.adapterWatts.map { "\($0) W charger" }
            : BatteryTime.phrase(minutes: minutesRemaining, charging: false, onBattery: true)
        return extra.map { "\(state) · \($0)" } ?? state
    }

    /// VoiceOver: "Battery 84 percent, charging, 1 h 10 min to full, charging at 42 W".
    func spoken(for reading: NotchBatteryReading) -> String {
        let time = BatteryTime.phrase(minutes: minutesRemaining, charging: reading.charging, onBattery: !reading.pluggedIn)
        let watts = power?.summary(charging: reading.charging, onBattery: !reading.pluggedIn)?.lowercased()
        return ([reading.spoken] + [time, watts].compactMap { $0 }).joined(separator: ", ")
    }

    /// The internal battery's state, or nil on a Mac without one.
    private static func read() -> (reading: NotchBatteryReading, minutes: Int?, power: BatteryPower?)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  description[kIOPSIsPresentKey] as? Bool ?? true,
                  let current = description[kIOPSCurrentCapacityKey] as? Int else { continue }
            let maximum = description[kIOPSMaxCapacityKey] as? Int ?? 100
            let percent = maximum > 0 ? Int((Double(current) / Double(maximum) * 100).rounded()) : current
            let reading = NotchBatteryReading(
                percent: percent,
                pluggedIn: description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue,
                charging: description[kIOPSIsChargingKey] as? Bool ?? false
            )
            let minutes = reading.charging ? description[kIOPSTimeToFullChargeKey] as? Int
                : reading.pluggedIn ? nil : description[kIOPSTimeToEmptyKey] as? Int
            return (reading, BatteryTime.minutes(minutes), BatteryPowerProbe.read(description: description))
        }
        return nil
    }
}

// MARK: Focus mode

/// Whether a Focus with the Eave filter is on, as last reported by ``EaveFocusFilter``. Saved under
/// "notch.activity.focusFilter.*" so the indicator survives a relaunch during a Focus.
@Observable @MainActor
final class NotchFocusFilterState {
    static let shared = NotchFocusFilterState()

    @ObservationIgnored private let defaults: UserDefaults
    /// When the Focus turned on, or nil while off.
    private(set) var activeSince: Date?
    /// The filter's "Start a focus session automatically" choice.
    private(set) var startsSession: Bool

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        activeSince = defaults.object(forKey: Self.activeKey) as? Date
        startsSession = defaults.bool(forKey: Self.startsKey)
    }

    private static let activeKey = "notch.activity.focusFilter.activeSince"
    private static let startsKey = "notch.activity.focusFilter.startsSession"

    var isActive: Bool { activeSince != nil }

    /// Records a filter update and reports whether it should start a focus session (``NotchFocusFilter``).
    func update(active: Bool, startsSession: Bool) -> Bool {
        let starts = NotchFocusFilter.startsSession(wasActive: isActive, isActive: active, startsAutomatically: startsSession)
        if active, activeSince == nil { activeSince = .now }
        if !active { activeSince = nil }
        self.startsSession = active && startsSession
        defaults.set(activeSince, forKey: Self.activeKey)
        defaults.set(self.startsSession, forKey: Self.startsKey)
        return starts
    }

    /// Re-reads the active filter, in case a Focus changed while Eave wasn't running. Only a definite "no filter is
    /// active" clears the indicator; builds without App Intents metadata keep the saved state.
    func reconcile() {
        Task { @MainActor in
            do {
                let filter = try await EaveFocusFilter.current
                _ = update(active: true, startsSession: filter.startsFocus)
            } catch SetFocusFilterIntentError.notFound {
                _ = update(active: false, startsSession: false)
            } catch {}
        }
    }

    func preview(active since: Date?) { activeSince = since }
}

/// System Settings → Focus → a Focus → Focus Filters → Eave. While that Focus is on, the notch shows a moon, and
/// Eave can start a focus session as it turns on. App Intents metadata is extracted only in Xcode builds, so the
/// filter appears in System Settings for the signed build, not for a SwiftPM build.
struct EaveFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Eave"
    static let description = IntentDescription(
        "Shows a moon in the Eave notch while this Focus is on, and can start a focus session as it turns on."
    )

    @Parameter(title: "Start a focus session automatically", default: false)
    var startsFocus: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "Eave",
                              subtitle: startsFocus ? "Notch indicator, starts a focus session" : "Notch indicator")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        // macOS calls this as a Focus with the filter turns on or off, and when the filter is edited. `current` throws
        // `notFound` once no Focus with the filter is on.
        let active: Bool
        do {
            _ = try await Self.current
            active = true
        } catch SetFocusFilterIntentError.notFound {
            active = false
        } catch {
            // Unknown, as in `reconcile()`: keep what was saved rather than guess that a Focus turned on.
            return .result()
        }
        let starts = NotchFocusFilterState.shared.update(active: active, startsSession: active && startsFocus)
        // The same model path as Start Focus in EaveIntents.swift, so it commits through applyChange.
        if starts, let context = try? await IntentContext.current(), context.model.canStartFocus {
            context.model.startFocus()
        }
        return .result()
    }
}
