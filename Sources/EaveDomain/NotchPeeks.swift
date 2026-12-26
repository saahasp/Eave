import CoreGraphics
import Foundation

// Owner: peeks (ADR 0023). The pure half of notch peeks: the queue that decides which transient peek shows and for
// how long, their durations, and the trackers and planners that turn state changes and the clock into peek events.
// `Sources/Eave/NotchPeeks.swift` holds the center and the views; `NotchPeekSources.swift` the system observers.

/// What a peek is about. Each kind has its own setting.
public enum NotchPeekKind: String, CaseIterable, Sendable {
    case taskCompleted
    case meeting
    case agent
    case track
    case connectivity
    case audioOutput
    case deadline
    case welcomeBack

    /// How long a peek of this kind shows before any time a long title needs to scroll.
    public var baseDuration: TimeInterval {
        switch self {
        case .connectivity, .audioOutput: 3
        case .taskCompleted, .track, .agent: 3.5
        case .meeting, .deadline, .welcomeBack: 4
        }
    }

    /// How long a request may wait behind an open panel or another peek before it's no longer worth showing.
    public var maximumWait: TimeInterval {
        switch self {
        case .track, .audioOutput, .connectivity: 6
        case .taskCompleted, .agent: 20
        case .meeting, .deadline: 60
        case .welcomeBack: 15
        }
    }

    public var defaultPriority: NotchPeekPriority {
        switch self {
        case .track, .audioOutput: .low
        case .taskCompleted, .connectivity, .deadline, .welcomeBack, .agent: .normal
        case .meeting: .high
        }
    }

    /// On by default, except welcome back, which would fire on every unlock.
    public var enabledByDefault: Bool { self != .welcomeBack }
}

/// How strongly a peek claims the island. A strictly higher priority preempts the showing peek.
public enum NotchPeekPriority: Int, Comparable, Sendable {
    case low, normal, high

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// One request to show a peek.
public struct NotchPeekRequest: Equatable, Identifiable, Sendable {
    /// Identifies the event, such as "meeting/<occurrence>/now". Used for the dedupe window.
    public let id: String
    public let kind: NotchPeekKind
    public let priority: NotchPeekPriority
    /// How long it shows once it starts.
    public let duration: TimeInterval
    /// Requests with the same key replace each other, such as every track change.
    public let coalescingKey: String
    /// A request whose `id` showed within this window is dropped. Zero allows repeats.
    public let dedupeWindow: TimeInterval
    /// When it was made.
    public let requested: Date
    /// How long it may wait before it's dropped.
    public let maximumWait: TimeInterval

    public init(id: String, kind: NotchPeekKind, priority: NotchPeekPriority? = nil, duration: TimeInterval? = nil,
                coalescingKey: String? = nil, dedupeWindow: TimeInterval = 0, requested: Date,
                maximumWait: TimeInterval? = nil) {
        self.id = id
        self.kind = kind
        self.priority = priority ?? kind.defaultPriority
        self.duration = max(0.5, duration ?? kind.baseDuration)
        self.coalescingKey = coalescingKey ?? kind.rawValue
        self.dedupeWindow = max(0, dedupeWindow)
        self.requested = requested
        self.maximumWait = max(0, maximumWait ?? kind.maximumWait)
    }

    public var staleAt: Date { requested.addingTimeInterval(maximumWait) }
}

/// The transient peek queue (ADR 0023): one showing peek and a few pending ones. A value type with no clock of its
/// own; the caller passes `now` and re-runs ``advance(at:blocked:)`` at ``nextDeadline(blocked:)``.
public struct NotchPeekQueue: Equatable, Sendable {
    public struct Showing: Equatable, Sendable {
        public let request: NotchPeekRequest
        public let started: Date
        public let ends: Date
    }

    public static let maximumPending = 4

    public private(set) var showing: Showing?
    /// Waiting requests, oldest first.
    public private(set) var pending: [NotchPeekRequest] = []
    /// Request IDs that showed, and until when a repeat is dropped.
    private var recent: [String: Date] = [:]

    public init() {}

    /// Adds a request. Returns false when it was dropped as a repeat. Call ``advance(at:blocked:)`` afterwards.
    @discardableResult
    public mutating func offer(_ request: NotchPeekRequest, at now: Date) -> Bool {
        prune(at: now)
        if let until = recent[request.id], until > now { return false }
        if let current = showing, current.request.coalescingKey == request.coalescingKey {
            // The newest content replaces the showing peek and gets its full time.
            showing = Showing(request: request, started: current.started, ends: now.addingTimeInterval(request.duration))
            remember(request, at: now)
            return true
        }
        if let index = pending.firstIndex(where: { $0.coalescingKey == request.coalescingKey }) {
            pending[index] = request
            return true
        }
        pending.append(request)
        while pending.count > Self.maximumPending, let drop = lowest() { pending.remove(at: drop) }
        return true
    }

    /// Ends the showing peek, such as after a click.
    public mutating func dismiss() { showing = nil }

    /// Drops everything, such as when the notch stops.
    public mutating func reset() {
        showing = nil
        pending = []
    }

    /// Applies the clock: ends a finished or blocked peek, drops stale requests, lets a higher priority preempt, and
    /// starts the next request when nothing shows and the island isn't blocked. Returns true when `showing` changed.
    @discardableResult
    public mutating func advance(at now: Date, blocked: Bool) -> Bool {
        let before = showing
        prune(at: now)
        if let current = showing, blocked || now >= current.ends { showing = nil }
        pending.removeAll { now >= $0.staleAt }
        if let current = showing, let next = next(), pending[next].priority > current.request.priority {
            showing = nil
        }
        if showing == nil, !blocked, let next = next() {
            let request = pending.remove(at: next)
            showing = Showing(request: request, started: now, ends: now.addingTimeInterval(request.duration))
            remember(request, at: now)
        }
        return before != showing
    }

    /// When ``advance(at:blocked:)`` next has something to do: the showing peek's end, else, while blocked, the
    /// moment the oldest pending request goes stale. Nil when there's nothing to wait for.
    public func nextDeadline(blocked: Bool) -> Date? {
        if let showing { return showing.ends }
        guard blocked else { return nil }
        return pending.map(\.staleAt).min()
    }

    /// The highest priority pending request, oldest first within a priority.
    private func next() -> Int? {
        pending.indices.max { lhs, rhs in
            let a = pending[lhs], b = pending[rhs]
            if a.priority != b.priority { return a.priority < b.priority }
            return a.requested > b.requested
        }
    }

    /// The lowest priority pending request, oldest first within a priority.
    private func lowest() -> Int? {
        pending.indices.min { lhs, rhs in
            let a = pending[lhs], b = pending[rhs]
            if a.priority != b.priority { return a.priority < b.priority }
            return a.requested < b.requested
        }
    }

    private mutating func remember(_ request: NotchPeekRequest, at now: Date) {
        if request.dedupeWindow > 0 { recent[request.id] = now.addingTimeInterval(request.dedupeWindow) }
    }

    private mutating func prune(at now: Date) {
        recent = recent.filter { $0.value > now }
    }
}

// MARK: Timing

public enum NotchPeekTiming {
    /// Marquee speed, in points per second.
    public static let marqueeSpeed: CGFloat = 32
    /// The pause before a long title starts to scroll, and after it ends.
    public static let marqueePause: TimeInterval = 0.8
    public static let maximumDuration: TimeInterval = 6

    /// The kind's duration, plus the time `overflow` points of hidden text take to scroll once, capped at
    /// ``maximumDuration``. No extra time without overflow or when the text doesn't scroll (Reduce Motion).
    public static func duration(_ kind: NotchPeekKind, overflow: CGFloat, scrolls: Bool) -> TimeInterval {
        let base = kind.baseDuration
        guard scrolls, overflow > 0 else { return base }
        let scroll = TimeInterval(overflow / marqueeSpeed) + 2 * marqueePause
        return min(maximumDuration, max(base, scroll + 1.5))
    }
}

// MARK: Change tracking

/// Reports values that changed since the last update, by key. The first update is the baseline and reports nothing,
/// so state that already existed at launch (an outbox restored from disk, runs already waiting) never peeks.
public struct NotchChangeTracker<Key: Hashable & Sendable, Value: Equatable & Sendable>: Sendable {
    public struct Change: Equatable, Sendable {
        public let key: Key
        public let old: Value?
        public let new: Value

        public init(key: Key, old: Value?, new: Value) {
            self.key = key
            self.old = old
            self.new = new
        }
    }

    private var known: [Key: Value]?

    public init() {}

    public var hasBaseline: Bool { known != nil }

    /// Records `values` and returns the keys that are new or changed. Removed keys are forgotten.
    public mutating func update(_ values: [Key: Value]) -> [Change] {
        defer { known = values }
        guard let known else { return [] }
        return values.compactMap { key, value in
            known[key] == value ? nil : Change(key: key, old: known[key], new: value)
        }
    }

    /// Forgets the baseline, so the next update is a baseline again.
    public mutating func reset() { known = nil }
}

// MARK: Timed triggers

/// A one-shot moment at which a peek fires, valid until `until`.
public struct NotchPeekTrigger: Equatable, Identifiable, Sendable {
    public let id: String
    public let fireAt: Date
    public let until: Date

    public init(id: String, fireAt: Date, until: Date) {
        self.id = id
        self.fireAt = fireAt
        self.until = until
    }
}

public enum NotchPeekSchedule {
    /// The triggers that are due at `now` and haven't fired, and the next moment one becomes due. A trigger is due
    /// from `fireAt` up to, not including, `until`; one missed entirely (the Mac was asleep) never fires late.
    public static func due(_ triggers: [NotchPeekTrigger], now: Date, fired: Set<String>)
        -> (due: [NotchPeekTrigger], next: Date?) {
        let open = triggers.filter { !fired.contains($0.id) }
        let due = open.filter { $0.fireAt <= now && now < $0.until }.sorted { ($0.fireAt, $0.id) < ($1.fireAt, $1.id) }
        let next = open.map(\.fireAt).filter { $0 > now }.min()
        return (due, next)
    }
}

/// "In 1 min" and "Now" peeks for timed events (ADR 0023).
public enum NotchMeetingPeek {
    public enum Phase: String, Sendable {
        case soon, now
    }

    /// How long before the start the "in 1 min" peek fires.
    public static let soonLead: TimeInterval = 60
    /// How long after the start "Now" may still fire, such as just after wake.
    public static let nowGrace: TimeInterval = 90

    /// Two triggers per eligible event: one a minute before its start, valid until the start, and one at the start,
    /// valid for ``nowGrace``. IDs are "<occurrence>#soon" and "<occurrence>#now".
    public static func triggers(_ candidates: [NotchMeetingCountdown.Candidate]) -> [NotchPeekTrigger] {
        candidates.filter { $0.end > $0.start && $0.end.timeIntervalSince($0.start) <= NotchMeetingCountdown.maximumDuration }
            .flatMap { candidate in
                [NotchPeekTrigger(id: candidate.id + "#soon", fireAt: candidate.start.addingTimeInterval(-soonLead),
                                  until: candidate.start),
                 NotchPeekTrigger(id: candidate.id + "#now", fireAt: candidate.start,
                                  until: min(candidate.end, candidate.start.addingTimeInterval(nowGrace)))]
            }
    }

    /// The occurrence and phase a trigger ID names.
    public static func parse(_ triggerID: String) -> (occurrence: String, phase: Phase)? {
        guard let mark = triggerID.lastIndex(of: "#"),
              let phase = Phase(rawValue: String(triggerID[triggerID.index(after: mark)...])) else { return nil }
        return (String(triggerID[..<mark]), phase)
    }
}

/// Deadline countdown peeks for tasks, reminders and Canvas items (ADR 0023).
public enum NotchDeadlineCountdown {
    public struct Item: Equatable, Sendable {
        public let id: String
        public let deadline: DueDeadline

        public init(id: String, deadline: DueDeadline) {
            self.id = id
            self.deadline = deadline
        }
    }

    /// Minutes before a timed deadline that a peek fires.
    public static let timedLeads = [60, 15]
    /// A date-only deadline peeks once, this many minutes before its day ends (11 PM).
    public static let dayLead = 60

    /// How long after its moment a trigger may still fire, so a launch or wake never peeks a stale countdown.
    public static let grace: TimeInterval = 120

    /// Triggers within the next day. A timed deadline gets one per lead and a date-only deadline one at 11 PM on its
    /// day. Each is valid for ``grace``, or until the next lead or the deadline when that's sooner. IDs are
    /// "<item>#<minutes>".
    public static func triggers(_ items: [Item], now: Date, calendar: Calendar,
                                horizon: TimeInterval = 24 * 3600) -> [NotchPeekTrigger] {
        items.flatMap { item -> [NotchPeekTrigger] in
            guard let moment = DueWork.moment(of: item.deadline, calendar: calendar), moment > now,
                  moment.timeIntervalSince(now) <= horizon + Double(timedLeads.max() ?? 0) * 60 else { return [] }
            let leads: [Int] = switch item.deadline {
            case .instant: timedLeads.sorted(by: >)
            case .day: [dayLead]
            }
            return leads.enumerated().map { index, lead in
                let next = index + 1 < leads.count ? moment.addingTimeInterval(-Double(leads[index + 1]) * 60) : moment
                let fireAt = moment.addingTimeInterval(-Double(lead) * 60)
                return NotchPeekTrigger(id: "\(item.id)#\(lead)", fireAt: fireAt,
                                        until: min(next, fireAt.addingTimeInterval(grace)))
            }
        }
    }

    /// The item and lead a trigger ID names.
    public static func parse(_ triggerID: String) -> (item: String, minutes: Int)? {
        guard let mark = triggerID.lastIndex(of: "#"),
              let minutes = Int(triggerID[triggerID.index(after: mark)...]) else { return nil }
        return (String(triggerID[..<mark]), minutes)
    }

    /// Whole minutes left until `moment`, rounded up, for the label.
    public static func minutesLeft(until moment: Date, now: Date) -> Int {
        max(1, Int((moment.timeIntervalSince(now) / 60).rounded(.up)))
    }

    /// "Due in 15 min", "Due in 1 hr", or "Due tonight" for a date-only deadline.
    public static func label(minutes: Int, dayOnly: Bool) -> String {
        if dayOnly { return "Due tonight" }
        if minutes >= 60, minutes % 60 == 0 { return "Due in \(minutes / 60) hr" }
        return "Due in \(minutes) min"
    }
}

// MARK: Connectivity

/// Online and offline transitions worth a peek: never the first reading, and none while rebased after wake.
public struct NotchConnectivityTracker: Equatable, Sendable {
    public enum Event: Equatable, Sendable {
        case offline
        case online
    }

    /// How long the path must stay in a state before it's reported.
    public static let debounce: TimeInterval = 2
    /// How long after wake transitions only set the baseline.
    public static let wakeQuiet: TimeInterval = 10

    private var reported: Bool?
    private var quietUntil: Date?

    public init() {}

    /// Forget the baseline: readings until `now + wakeQuiet` only set it.
    public mutating func rebase(at now: Date) {
        reported = nil
        quietUntil = now.addingTimeInterval(Self.wakeQuiet)
    }

    /// A settled reading (already debounced by the caller). Returns the event to peek, if any.
    public mutating func settled(online: Bool, at now: Date) -> Event? {
        defer { reported = online }
        if let quietUntil, now < quietUntil { return nil }
        quietUntil = nil
        guard let reported, reported != online else { return nil }
        return online ? .online : .offline
    }
}

// MARK: Audio output

/// The default output device, reduced to what the peek shows.
public struct NotchAudioRoute: Equatable, Sendable {
    public enum Transport: Equatable, Sendable {
        case builtIn, bluetooth, usb, hdmi, displayPort, airPlay, thunderbolt, virtual, other
    }

    /// The device's object ID, as a string, so a device swap with the same name still counts.
    public let deviceID: String
    public let name: String
    public let transport: Transport
    /// For the built-in device: headphones are plugged into the jack.
    public let headphoneJack: Bool

    public init(deviceID: String, name: String, transport: Transport, headphoneJack: Bool = false) {
        self.deviceID = deviceID
        self.name = name
        self.transport = transport
        self.headphoneJack = headphoneJack
    }

    /// An SF Symbol for the route.
    public var symbol: String {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("beats") { return "beats.headphones" }
        switch transport {
        case .builtIn: return headphoneJack ? "headphones" : "laptopcomputer"
        case .bluetooth: return "headphones"
        case .airPlay: return "airplay.audio"
        case .hdmi, .displayPort: return "tv"
        case .usb, .thunderbolt: return "hifispeaker"
        case .virtual, .other: return "speaker.wave.2"
        }
    }

    /// A generic description, safe to show while privacy mode hides names.
    public var category: String {
        switch transport {
        case .builtIn: headphoneJack ? "Headphones" : "Speakers"
        case .bluetooth: symbol.hasPrefix("airpods") || symbol.contains("headphones") ? "Headphones" : "Bluetooth"
        case .airPlay: "AirPlay"
        case .hdmi, .displayPort: "Display audio"
        case .usb, .thunderbolt: "Audio device"
        case .virtual, .other: "Audio output"
        }
    }

    /// Whether a change from `old` to this route is worth a peek: a different device, or headphones plugged into or
    /// out of the built-in jack. Virtual devices (aggregate or loopback drivers) are skipped.
    public func isNotableChange(from old: NotchAudioRoute?) -> Bool {
        guard let old, transport != .virtual else { return false }
        return old.deviceID != deviceID || old.headphoneJack != headphoneJack
    }
}

// MARK: Welcome back

public enum NotchWelcomeBack {
    /// The Mac must have been asleep or locked this long.
    public static let minimumAway: TimeInterval = 60
    /// A meeting starting within this long wins over the top task.
    public static let meetingHorizon: TimeInterval = 3 * 3600

    public enum Pick: Equatable, Sendable {
        case meeting(id: String, title: String, start: Date)
        case task(id: String, title: String)
    }

    /// Whether returning now deserves a greeting.
    public static func greets(awaySince: Date?, now: Date) -> Bool {
        guard let awaySince else { return false }
        return now.timeIntervalSince(awaySince) >= minimumAway
    }

    /// The next timed event starting within ``meetingHorizon`` (or in progress for less than 5 minutes), else the
    /// top task. Nil when there's neither.
    public static func pick(meetings: [(id: String, title: String, start: Date)], topTask: (id: String, title: String)?,
                            now: Date) -> Pick? {
        let next = meetings.filter { $0.start > now.addingTimeInterval(-300) && $0.start.timeIntervalSince(now) <= meetingHorizon }
            .min { ($0.start, $0.id) < ($1.start, $1.id) }
        if let next { return .meeting(id: next.id, title: next.title, start: next.start) }
        return topTask.map { .task(id: $0.id, title: $0.title) }
    }

    /// "Now", "in 5 min", "at 2:30 PM".
    public static func meetingLabel(start: Date, now: Date, calendar: Calendar) -> String {
        let minutes = Int((start.timeIntervalSince(now) / 60).rounded(.up))
        if minutes <= 0 { return "Now" }
        if minutes < 60 { return "in \(minutes) min" }
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = calendar.timeZone
        return "at " + start.formatted(style)
    }
}
