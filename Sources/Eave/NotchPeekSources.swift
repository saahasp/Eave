import AppKit
import CoreAudio
import Foundation
import EaveDomain
import EavePlatform
import Network
import Observation
import SwiftUI

// Owner: peeks (ADR 0023). The sources that post peeks. Each starts only while its setting is on and the notch runs,
// uses public APIs only, and baselines existing state so nothing peeks at launch. Rules are pure, in
// `EaveDomain/NotchPeeks.swift`.

/// Registers every peek source. Called once from `registerNotchActivityProviders`.
@MainActor
func registerNotchPeekSources(in peeks: NotchPeekCenter, for controller: NotchController) {
    let context = controller.context
    peeks.configure(context: context)
    peeks.install(TaskCompletionPeekSource(writes: context.writes))
    peeks.install(MeetingPeekSource(google: context.google))
    peeks.install(AgentPeekSource(agents: controller.agents))
    peeks.install(TrackPeekSource(music: context.music))
    peeks.install(ConnectivityPeekSource(writes: context.writes))
    peeks.install(AudioOutputPeekSource())
    peeks.install(DeadlinePeekSource(context: context))
    peeks.install(WelcomeBackPeekSource(context: context))
}

/// Re-runs `read` whenever the observable state it reads changes, until `stop()`. Each arm carries a generation, so
/// a stopped or re-armed observation never fires twice.
@MainActor
private final class PeekObservation {
    private var generation = 0

    func start(_ read: @escaping @MainActor () -> Void) {
        generation &+= 1
        arm(read, generation: generation)
    }

    func stop() { generation &+= 1 }

    private func arm(_ read: @escaping @MainActor () -> Void, generation: Int) {
        guard generation == self.generation else { return }
        withObservationTracking { read() } onChange: { [weak self] in
            Task { @MainActor in self?.arm(read, generation: generation) }
        }
    }
}

/// Timed events from today's and tomorrow's calendar projection, as the meeting countdown reads them.
@MainActor
private func timedOccurrences(google: GoogleConnections, now: Date, calendar: Calendar = .autoupdatingCurrent)
    -> [(id: String, start: Date, end: Date, occurrence: CalendarOccurrence)] {
    var seen: Set<String> = []
    var result: [(id: String, start: Date, end: Date, occurrence: CalendarOccurrence)] = []
    for offset in 0...1 {
        guard let date = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
        let day = GoogleDay(date, in: calendar.timeZone)
        for collection in GoogleSnapshot.CalendarList.deduplicated(google.calendarProjection(on: day)) {
            for event in collection.events {
                guard case .timed(let start, let end, _) = event.timing else { continue }
                let id = "\(collection.id)/\(event.id)/\(Int(start.timeIntervalSinceReferenceDate))"
                guard seen.insert(id).inserted else { continue }
                result.append((id, start, end, CalendarOccurrence(collection: collection, event: event)))
            }
        }
    }
    return result
}

/// Sleeps until the next trigger and posts the ones due, re-planning when the inputs change and at least every
/// 15 minutes. A trigger fires once per launch.
@MainActor
private final class PeekTriggerClock {
    private var fired: Set<String> = []
    private var wake: Task<Void, Never>?
    private let observation = PeekObservation()

    /// `plan` returns the current triggers (read inside observation); `fire` posts one.
    func start(plan: @escaping @MainActor (Date) -> [NotchPeekTrigger], fire: @escaping @MainActor (NotchPeekTrigger) -> Void) {
        observation.start { [weak self] in self?.evaluate(plan: plan, fire: fire) }
    }

    func stop() {
        observation.stop()
        wake?.cancel()
        wake = nil
    }

    private func evaluate(plan: @escaping @MainActor (Date) -> [NotchPeekTrigger],
                          fire: @escaping @MainActor (NotchPeekTrigger) -> Void) {
        let now = Date.now
        let triggers = plan(now)
        let (due, next) = NotchPeekSchedule.due(triggers, now: now, fired: fired)
        for trigger in due {
            fired.insert(trigger.id)
            fire(trigger)
        }
        // Forget triggers that can no longer fire, so the set stays small.
        let open = Set(triggers.filter { $0.until > now }.map(\.id))
        fired.formIntersection(open)
        wake?.cancel()
        let delay = min(15 * 60, max(0.5, (next ?? now.addingTimeInterval(15 * 60)).timeIntervalSince(now)))
        wake = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay), tolerance: .milliseconds(300)) } catch { return }
            // Read outside observation: the next change of the inputs re-plans anyway.
            self?.evaluate(plan: plan, fire: fire)
        }
    }
}

// MARK: Task completed

/// A new Google Tasks outbox entry that marks a task complete: the completion was made in Eave just now.
@MainActor
final class TaskCompletionPeekSource: NotchPeekSource {
    let kind = NotchPeekKind.taskCompleted
    private let writes: GoogleWrites
    private var tracker = NotchChangeTracker<UUID, Bool>()
    private let observation = PeekObservation()

    init(writes: GoogleWrites) { self.writes = writes }

    func start(post: @escaping NotchPeekPost) {
        tracker.reset()
        observation.start { [weak self] in self?.check(post) }
    }

    func stop() { observation.stop() }

    private func check(_ post: NotchPeekPost) {
        // The outbox restores from disk after launch; only entries added after that are new completions.
        guard writes.ready else { return tracker.reset() }
        let entries = writes.entries.filter { $0.source == .tasks }
        let completing = Dictionary(entries.map { entry -> (UUID, Bool) in
            let done = if case .task(let fields)? = entry.desired { fields.completed } else { false }
            let was = if case .task(let fields)? = entry.baseline?.value { fields.completed } else { false }
            return (entry.id, done && !was)
        }, uniquingKeysWith: { first, _ in first })
        let completed = tracker.update(completing).filter { $0.new && $0.old != true }.map(\.key)
        guard let first = completed.first, let entry = entries.first(where: { $0.id == first }) else { return }
        let title = NudgeText.sanitize(entry.proposedTitle)
        let many = completed.count > 1
        post(NotchPeekEvent(
            id: "task/\(first.uuidString)", kind: kind,
            glyph: .symbol("checkmark.circle.fill", tint: JColor.complete), label: "Done", tint: JColor.complete,
            text: many ? "\(completed.count) tasks" : (title.isEmpty ? nil : title),
            spoken: many ? "Completed \(completed.count) tasks" : "Completed \(title.isEmpty ? "a task" : title)",
            privateSpoken: many ? "Completed \(completed.count) tasks" : "Task completed",
            module: .tasks, dedupeWindow: 30
        ))
    }
}

// MARK: Meeting

/// "In 1 min" and "Now" for timed events.
@MainActor
final class MeetingPeekSource: NotchPeekSource {
    let kind = NotchPeekKind.meeting
    private let google: GoogleConnections
    private let clock = PeekTriggerClock()

    init(google: GoogleConnections) { self.google = google }

    func start(post: @escaping NotchPeekPost) {
        clock.start(plan: { [google] now in
            NotchMeetingPeek.triggers(timedOccurrences(google: google, now: now).map {
                .init(id: $0.id, start: $0.start, end: $0.end)
            })
        }, fire: { [weak self] trigger in
            guard let self, let parsed = NotchMeetingPeek.parse(trigger.id),
                  let found = timedOccurrences(google: self.google, now: .now).first(where: { $0.id == parsed.occurrence })
            else { return }
            post(self.peek(found.occurrence, phase: parsed.phase, triggerID: trigger.id))
        })
    }

    func stop() { clock.stop() }

    private func peek(_ occurrence: CalendarOccurrence, phase: NotchMeetingPeek.Phase, triggerID: String) -> NotchPeekEvent {
        let title = occurrence.event.title.isEmpty ? "Untitled event" : occurrence.event.title
        let link = occurrence.meetingURL
        let now = phase == .now
        return NotchPeekEvent(
            id: "meeting/\(triggerID)", kind: kind,
            glyph: .symbol(link == nil ? "calendar" : "video.fill", tint: JColor.accent),
            label: now ? "Now" : "in 1 min", tint: JColor.accent, text: title,
            spoken: now ? "\(title) is starting now" : "\(title) starts in 1 minute",
            privateSpoken: now ? "A meeting is starting now" : "A meeting starts in 1 minute",
            module: .calendar, dedupeWindow: 300
        )
    }
}

// MARK: Agent

/// An agent run that turns to waiting, done or failed.
@MainActor
final class AgentPeekSource: NotchPeekSource {
    let kind = NotchPeekKind.agent
    private let agents: AgentActivity
    private var tracker = NotchChangeTracker<String, AgentRunStatus>()
    private let observation = PeekObservation()

    init(agents: AgentActivity) { self.agents = agents }

    func start(post: @escaping NotchPeekPost) {
        tracker.reset()
        observation.start { [weak self] in self?.check(post) }
    }

    func stop() { observation.stop() }

    private func check(_ post: NotchPeekPost) {
        let runs = agents.runs
        let statuses = Dictionary(runs.map { ($0.id, $0.status) }, uniquingKeysWith: { first, _ in first })
        let changes = tracker.update(statuses).filter { $0.new != .running }
        // Waiting first: it needs the person.
        guard let change = changes.min(by: { ($0.new == .waiting ? 0 : 1) < ($1.new == .waiting ? 0 : 1) }),
              let run = runs.first(where: { $0.id == change.key }) else { return }
        let name = run.source.shortName
        let project = run.project
        let (symbol, tint, label, spoken): (String, Color, String, String) = switch run.status {
        case .waiting: ("exclamationmark.bubble.fill", JColor.attention, "\(name) needs you", "\(run.source.title) needs you")
        case .failed: ("xmark.circle.fill", JColor.overdue, "\(name) failed", "\(run.source.title) failed")
        default: ("checkmark.circle.fill", JColor.complete, "\(name) done", "\(run.source.title) finished")
        }
        post(NotchPeekEvent(
            id: "agent/\(run.id)/\(run.status.rawValue)/\(Int(run.statusChanged.timeIntervalSinceReferenceDate))",
            kind: kind, glyph: .symbol(symbol, tint: tint), label: label, tint: tint, text: project,
            spoken: spoken + (project.map { " in \($0)" } ?? ""), privateSpoken: spoken, module: .agents,
            priority: run.status == .waiting ? .high : nil, coalescingKey: "agent/\(run.id)", dedupeWindow: 10
        ))
    }
}

// MARK: Track

/// The track changing while Music or Spotify plays. It reads `NotchMusic.nowPlaying`, which updates only while the
/// now-playing activity (or a Music surface) reads the player, so it adds no polling of its own.
@MainActor
final class TrackPeekSource: NotchPeekSource {
    let kind = NotchPeekKind.track
    private let music: NotchMusic
    private var last: (title: String, artist: String)?
    private var started = Date.distantPast
    private let observation = PeekObservation()

    /// A track already playing when the notch starts is read within this long; it's the baseline, not a change.
    static let launchQuiet: TimeInterval = 10

    init(music: NotchMusic) { self.music = music }

    func start(post: @escaping NotchPeekPost) {
        started = .now
        last = nil
        observation.start { [weak self] in self?.check(post) }
    }

    func stop() { observation.stop() }

    private func check(_ post: NotchPeekPost) {
        let playing = music.nowPlaying
        // Pausing clears `nowPlaying`; resuming the same track isn't a change.
        guard let playing, last.map({ $0.title != playing.title || $0.artist != playing.artist }) ?? true else { return }
        let first = last == nil
        last = (playing.title, playing.artist)
        guard !(first && Date.now.timeIntervalSince(started) < Self.launchQuiet), !playing.title.isEmpty else { return }
        let text = playing.artist.isEmpty ? playing.title : "\(playing.title) · \(playing.artist)"
        post(NotchPeekEvent(
            id: "track/\(playing.player.rawValue)/\(playing.title)/\(playing.artist)", kind: kind,
            glyph: .live(NotchLiveContent { [music] in NotchPeekArtwork(music: music) }),
            privateGlyph: .symbol("music.note", tint: JColor.accent), privateLabel: "Now playing", text: text,
            spoken: "Now playing \(playing.title)" + (playing.artist.isEmpty ? "" : " by \(playing.artist)"),
            privateSpoken: "Track changed", module: .music
        ))
    }
}

// MARK: Connectivity

/// Offline and back online, from `NWPathMonitor`, debounced. Back online asks the Google outbox to send what's due.
@MainActor
final class ConnectivityPeekSource: NotchPeekSource {
    let kind = NotchPeekKind.connectivity
    private let writes: GoogleWrites
    private var monitor: NWPathMonitor?
    private var tracker = NotchConnectivityTracker()
    private var settle: Task<Void, Never>?
    private var wakeObserver: (any NSObjectProtocol)?
    private let queue = DispatchQueue(label: AppIdentity.scoped("notch.peek.path"), qos: .utility)

    init(writes: GoogleWrites) { self.writes = writes }

    func start(post: @escaping NotchPeekPost) {
        guard monitor == nil else { return }
        tracker = NotchConnectivityTracker()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in self?.received(online: online, post: post) }
        }
        monitor.start(queue: queue)
        self.monitor = monitor
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.tracker.rebase(at: .now) }
        }
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        settle?.cancel()
        settle = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
    }

    private func received(online: Bool, post: @escaping NotchPeekPost) {
        guard monitor != nil else { return }
        settle?.cancel()
        settle = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(NotchConnectivityTracker.debounce)) } catch { return }
            guard let self, self.monitor != nil, let event = self.tracker.settled(online: online, at: .now) else { return }
            post(self.peek(event))
        }
    }

    private func peek(_ event: NotchConnectivityTracker.Event) -> NotchPeekEvent {
        let waiting = writes.entries.count
        let changes = waiting == 1 ? "1 change" : "\(waiting) changes"
        switch event {
        case .offline:
            return NotchPeekEvent(
                id: "network/offline/\(Int(Date.now.timeIntervalSinceReferenceDate))", kind: kind,
                glyph: .symbol("wifi.slash", tint: JColor.attention), label: "Offline", tint: JColor.attention,
                text: waiting > 0 ? "\(changes) waiting" : nil,
                spoken: "Offline" + (waiting > 0 ? ". \(changes) waiting to sync" : ""), privateSpoken: "Offline",
                module: nil
            )
        case .online:
            // Queued Google edits go out now instead of at the retry timer: the same dispatch as activation and wake.
            writes.activate()
            return NotchPeekEvent(
                id: "network/online/\(Int(Date.now.timeIntervalSinceReferenceDate))", kind: kind,
                glyph: .symbol("wifi", tint: JColor.complete), label: "Back online", tint: JColor.complete,
                text: waiting > 0 ? "Syncing \(changes)" : nil,
                spoken: "Back online" + (waiting > 0 ? ". Syncing \(changes)" : ""), privateSpoken: "Back online",
                module: nil
            )
        }
    }
}

// MARK: Audio output

/// The default output device changing, or headphones plugged into the built-in jack. CoreAudio listeners on a private
/// queue; no device is opened.
@MainActor
final class AudioOutputPeekSource: NotchPeekSource {
    let kind = NotchPeekKind.audioOutput
    private let watcher = DefaultOutputWatcher()
    private var last: NotchAudioRoute?
    private var settle: Task<Void, Never>?

    func start(post: @escaping NotchPeekPost) {
        last = nil
        watcher.start { [weak self] route in
            Task { @MainActor in self?.received(route, post: post) }
        }
    }

    func stop() {
        watcher.stop()
        settle?.cancel()
        settle = nil
        last = nil
    }

    private func received(_ route: NotchAudioRoute?, post: @escaping NotchPeekPost) {
        guard let route else { return }
        // Devices change in bursts as a headset connects; let them settle before one peek.
        settle?.cancel()
        settle = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard let self else { return }
            let old = self.last
            self.last = route
            guard route.isNotableChange(from: old) else { return }
            post(NotchPeekEvent(
                id: "audio/\(route.deviceID)/\(route.headphoneJack)", kind: self.kind,
                glyph: .symbol(route.symbol, tint: JColor.accent), privateLabel: route.category, text: route.name,
                spoken: "Audio output: \(route.name)", privateSpoken: "Audio output: \(route.category)",
                module: .music, dedupeWindow: 3
            ))
        }
    }
}

/// Reports the default output route on every change of the device or of the built-in device's data source.
private final class DefaultOutputWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: AppIdentity.scoped("notch.peek.audio"), qos: .utility)
    // Accessed only on `queue`.
    private var report: (@Sendable (NotchAudioRoute?) -> Void)?
    private var defaultListener: AudioObjectPropertyListenerBlock?
    private var sourceListener: (device: AudioObjectID, block: AudioObjectPropertyListenerBlock)?

    private static let system = AudioObjectID(kAudioObjectSystemObject)

    func start(_ report: @escaping @Sendable (NotchAudioRoute?) -> Void) {
        queue.async { [self] in
            guard self.report == nil else { return }
            self.report = report
            var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
            let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.evaluate() }
            if AudioObjectAddPropertyListenerBlock(Self.system, &address, queue, listener) == noErr {
                defaultListener = listener
            }
            evaluate()
        }
    }

    func stop() {
        queue.async { [self] in
            if let defaultListener {
                var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
                AudioObjectRemovePropertyListenerBlock(Self.system, &address, queue, defaultListener)
            }
            defaultListener = nil
            removeSourceListener()
            report = nil
        }
    }

    private func evaluate() {
        guard let report else { return }
        guard let device = Self.defaultOutput() else { return report(nil) }
        if sourceListener?.device != device {
            removeSourceListener()
            var address = Self.address(kAudioDevicePropertyDataSource, scope: kAudioDevicePropertyScopeOutput)
            if AudioObjectHasProperty(device, &address) {
                let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.evaluate() }
                if AudioObjectAddPropertyListenerBlock(device, &address, queue, listener) == noErr {
                    sourceListener = (device, listener)
                }
            }
        }
        report(Self.route(device))
    }

    private func removeSourceListener() {
        guard let sourceListener else { return }
        var address = Self.address(kAudioDevicePropertyDataSource, scope: kAudioDevicePropertyScopeOutput)
        AudioObjectRemovePropertyListenerBlock(sourceListener.device, &address, queue, sourceListener.block)
        self.sourceListener = nil
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func defaultOutput() -> AudioObjectID? {
        var address = address(kAudioHardwarePropertyDefaultOutputDevice)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        return device
    }

    private static func uint32(_ selector: AudioObjectPropertySelector, of device: AudioObjectID,
                               scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var address = address(selector, scope: scope)
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func name(of device: AudioObjectID) -> String {
        var address = address(kAudioObjectPropertyName)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr,
              let value = name?.takeRetainedValue() else { return "Audio output" }
        return value as String
    }

    private static func route(_ device: AudioObjectID) -> NotchAudioRoute {
        let transport: NotchAudioRoute.Transport = switch uint32(kAudioDevicePropertyTransportType, of: device) {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .bluetooth
        case kAudioDeviceTransportTypeUSB: .usb
        case kAudioDeviceTransportTypeHDMI: .hdmi
        case kAudioDeviceTransportTypeDisplayPort: .displayPort
        case kAudioDeviceTransportTypeAirPlay: .airPlay
        case kAudioDeviceTransportTypeThunderbolt: .thunderbolt
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate:
            .virtual
        default: .other
        }
        // 'hdpn': the built-in output's headphone jack is in use.
        let jack = transport == .builtIn
            && uint32(kAudioDevicePropertyDataSource, of: device, scope: kAudioDevicePropertyScopeOutput) == 0x6864_706E
        return NotchAudioRoute(deviceID: String(device), name: name(of: device), transport: transport, headphoneJack: jack)
    }
}

// MARK: Deadline

/// Countdown peeks for open tasks, reminders and Canvas items with a deadline today, through the nudge inputs.
@MainActor
final class DeadlinePeekSource: NotchPeekSource {
    let kind = NotchPeekKind.deadline
    private let context: NotchContext
    private let clock = PeekTriggerClock()

    init(context: NotchContext) { self.context = context }

    func start(post: @escaping NotchPeekPost) {
        clock.start(plan: { [weak self] now in
            guard let self else { return [] }
            return NotchDeadlineCountdown.triggers(self.items(now: now).map(\.item), now: now,
                                                   calendar: .autoupdatingCurrent)
        }, fire: { [weak self] trigger in
            guard let self, let parsed = NotchDeadlineCountdown.parse(trigger.id),
                  let found = self.items(now: .now).first(where: { $0.item.id == parsed.item }) else { return }
            // The label counts the time actually left, which may be a little less than the lead.
            let moment = DueWork.moment(of: found.item.deadline, calendar: .autoupdatingCurrent) ?? .now
            let minutes = NotchDeadlineCountdown.minutesLeft(until: moment, now: .now)
            post(self.peek(found.item, title: found.title, minutes: min(parsed.minutes, minutes), triggerID: trigger.id))
        })
    }

    func stop() { clock.stop() }

    private func items(now: Date) -> [(item: NotchDeadlineCountdown.Item, title: String)] {
        let calendar = Calendar.autoupdatingCurrent
        let model = context.model
        guard !model.state.effectiveNudges.isPaused(on: GoogleDay(now, in: calendar.timeZone)) else { return [] }
        return OpenWork.deadlines(google: context.google, writes: context.writes, canvas: context.canvas,
                                  reminders: context.reminders, preferences: model.state.effectiveCanvas, now: now,
                                  calendar: calendar)
    }

    private func peek(_ item: NotchDeadlineCountdown.Item, title: String, minutes: Int, triggerID: String) -> NotchPeekEvent {
        let dayOnly = if case .day = item.deadline { true } else { false }
        let label = NotchDeadlineCountdown.label(minutes: minutes, dayOnly: dayOnly)
        let urgent = !dayOnly && minutes <= 15
        let tint = urgent ? JColor.overdue : JColor.attention
        let module: NotchModule = item.id.hasPrefix("canvas:") ? .calendar : .tasks
        return NotchPeekEvent(
            id: "deadline/\(triggerID)", kind: kind, glyph: .symbol("clock.badge.exclamationmark.fill", tint: tint),
            label: label, tint: tint, text: title.isEmpty ? nil : title,
            spoken: "\(title.isEmpty ? "An item" : title), \(label.lowercased())",
            privateSpoken: "A deadline, \(label.lowercased())", module: module, dedupeWindow: 3600
        )
    }
}

// MARK: Welcome back

/// After the Mac wakes or unlocks, the next meeting or the top task. Public workspace notifications, plus the
/// undocumented `com.apple.screenIsLocked` and `screenIsUnlocked` distributed notifications as an optional extra:
/// when a lock was seen, the greeting waits for the unlock, so it doesn't show behind the lock screen.
@MainActor
final class WelcomeBackPeekSource: NotchPeekSource {
    let kind = NotchPeekKind.welcomeBack
    private let context: NotchContext
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    private var awaySince: Date?
    private var locked = false
    private var greeting: Task<Void, Never>?

    static let lockedName = Notification.Name("com.apple.screenIsLocked")
    static let unlockedName = Notification.Name("com.apple.screenIsUnlocked")

    init(context: NotchContext) { self.context = context }

    func start(post: @escaping NotchPeekPost) {
        guard observers.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        let away: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.willSleepNotification), (workspace, NSWorkspace.screensDidSleepNotification),
            (workspace, NSWorkspace.sessionDidResignActiveNotification), (distributed, Self.lockedName),
        ]
        let back: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.screensDidWakeNotification), (workspace, NSWorkspace.sessionDidBecomeActiveNotification),
            (distributed, Self.unlockedName),
        ]
        for (center, name) in away {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.left(lock: name == Self.lockedName) }
            }))
        }
        for (center, name) in back {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.returned(unlock: name == Self.unlockedName, post: post) }
            }))
        }
    }

    func stop() {
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        greeting?.cancel()
        greeting = nil
        awaySince = nil
        locked = false
    }

    private func left(lock: Bool) {
        greeting?.cancel()
        if awaySince == nil { awaySince = .now }
        if lock { locked = true }
    }

    private func returned(unlock: Bool, post: @escaping NotchPeekPost) {
        // Waking to the lock screen isn't a return yet; the unlock is.
        if locked, !unlock { return }
        let now = Date.now
        guard NotchWelcomeBack.greets(awaySince: awaySince, now: now) else {
            if unlock || !locked { awaySince = nil }
            return
        }
        awaySince = nil
        locked = false
        greeting?.cancel()
        // Let the notch place itself on the woken display first.
        greeting = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            guard let self, let peek = self.peek(now: .now) else { return }
            post(peek)
        }
    }

    private func peek(now: Date) -> NotchPeekEvent? {
        let calendar = Calendar.autoupdatingCurrent
        let occurrences = timedOccurrences(google: context.google, now: now, calendar: calendar)
        let meetings = occurrences.map { (id: $0.id, title: $0.occurrence.event.title, start: $0.start) }
        let model = context.model
        let entries = OpenWork.entries(google: context.google, writes: context.writes, canvas: context.canvas,
                                       preferences: model.state.effectiveCanvas, now: now, calendar: calendar)
        let top = UpNext.rank(entries.map(\.candidate), zone: calendar.timeZone, now: now).first
        switch NotchWelcomeBack.pick(meetings: meetings, topTask: top.map { (id: $0.id, title: $0.title) }, now: now) {
        case let .meeting(id, title, start)?:
            let label = NotchWelcomeBack.meetingLabel(start: start, now: now, calendar: calendar)
            let link = occurrences.first { $0.id == id }?.occurrence.meetingURL
            let name = title.isEmpty ? "Untitled event" : title
            return NotchPeekEvent(
                id: "welcome", kind: kind, glyph: .symbol(link == nil ? "calendar" : "video.fill", tint: JColor.accent),
                label: label, tint: JColor.accent, text: name,
                spoken: "Welcome back. \(name) \(label == "Now" ? "is starting now" : "starts \(label)")",
                privateSpoken: "Welcome back. A meeting \(label == "Now" ? "is starting now" : "starts \(label)")",
                module: .calendar, dedupeWindow: 120
            )
        case let .task(_, title)?:
            let name = NudgeText.sanitize(title)
            return NotchPeekEvent(
                id: "welcome", kind: kind, glyph: .symbol("sparkles", tint: JColor.accent), label: "Up next",
                tint: JColor.accent, text: name.isEmpty ? nil : name,
                spoken: "Welcome back. Up next: \(name)", privateSpoken: "Welcome back", module: .tasks,
                dedupeWindow: 120
            )
        case nil:
            return nil
        }
    }
}
