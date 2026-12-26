import Foundation

// Owner: live activities stream (Eave 2.6 · Notch Platform). The pure rules behind the system activities in
// `Sources/Eave/NotchSystemActivities.swift`: the meeting countdown, battery alerts and the Focus filter.

// MARK: Meeting countdown

/// The next timed event about to start, or the one in progress, for the closed tab.
public struct NotchMeetingCountdown: Equatable, Sendable {
    /// A timed event reduced to what the countdown needs. `id` identifies one occurrence.
    public struct Candidate: Equatable, Sendable {
        public let id: String
        public let start: Date
        public let end: Date

        public init(id: String, start: Date, end: Date) {
            self.id = id
            self.start = start
            self.end = end
        }
    }

    public enum Phase: Equatable, Sendable {
        /// Starts in this many minutes, rounded up, so it never reads "0 min" before the start.
        case upcoming(minutes: Int)
        /// In progress; the fraction elapsed.
        case now(progress: Double)
    }

    public let id: String
    public let start: Date
    public let end: Date
    public let phase: Phase

    /// How far ahead the countdown appears by default.
    public static let defaultLead: TimeInterval = 15 * 60
    /// The lead times Settings offers, in minutes.
    public static let leadChoices = [5, 10, 15, 30]
    /// Longer timed events, such as a trip blocked across days, aren't meetings.
    public static let maximumDuration: TimeInterval = 12 * 60 * 60

    /// The event about to start within `lead`, else the most recently started event still in progress. A coming
    /// meeting wins over the current one, so the tab says when to switch. Dismissed occurrences are skipped in both
    /// phases. Ties break by identifier so the choice never flickers.
    public static func resolve(_ candidates: [Candidate], now: Date, lead: TimeInterval = defaultLead,
                               dismissed: Set<String> = []) -> Self? {
        let eligible = candidates.filter {
            $0.end >= $0.start && $0.end.timeIntervalSince($0.start) <= maximumDuration && !dismissed.contains($0.id)
        }
        let upcoming = eligible.filter { $0.start > now && $0.start.timeIntervalSince(now) <= lead }
            .min { ($0.start, $0.id) < ($1.start, $1.id) }
        if let upcoming {
            let minutes = max(1, Int((upcoming.start.timeIntervalSince(now) / 60).rounded(.up)))
            return Self(id: upcoming.id, start: upcoming.start, end: upcoming.end, phase: .upcoming(minutes: minutes))
        }
        let ongoing = eligible.filter { $0.start <= now && now < $0.end }
            .max { ($0.start, $1.id) < ($1.start, $0.id) }
        guard let ongoing else { return nil }
        let duration = ongoing.end.timeIntervalSince(ongoing.start)
        let progress = duration > 0 ? min(1, max(0, now.timeIntervalSince(ongoing.start) / duration)) : 1
        return Self(id: ongoing.id, start: ongoing.start, end: ongoing.end, phase: .now(progress: progress))
    }

    /// "in 4 min", "in 1 h" or "Now". Changes at most once a minute.
    public var label: String {
        switch phase {
        case .upcoming(let minutes) where minutes >= 60: "in \(minutes / 60) h"
        case .upcoming(let minutes): "in \(minutes) min"
        case .now: "Now"
        }
    }

    /// The form for a narrow share of the tab: "4m", "1h" or "Now".
    public var shortLabel: String {
        switch phase {
        case .upcoming(let minutes) where minutes >= 60: "\(minutes / 60)h"
        case .upcoming(let minutes): "\(minutes)m"
        case .now: "Now"
        }
    }

    /// About to start claims the tab; in progress is ongoing work.
    public var priority: NotchActivityPriority {
        if case .upcoming = phase { return .critical }
        return .live
    }

    public var progress: Double? {
        if case .now(let progress) = phase { return progress }
        return nil
    }

    /// What VoiceOver reads: "Design review starts in 4 minutes" or "Design review, in progress".
    public func spoken(title: String) -> String {
        switch phase {
        case .upcoming(let minutes):
            "\(title) starts in \(minutes == 1 ? "1 minute" : "\(minutes) minutes")"
        case .now:
            "\(title), in progress"
        }
    }
}

// MARK: Battery

/// One reading of the internal battery.
public struct NotchBatteryReading: Equatable, Sendable {
    /// 0...100.
    public let percent: Int
    /// On AC power.
    public let pluggedIn: Bool
    /// Actually charging. Plugged in but not charging means the Mac is holding the charge (optimized charging).
    public let charging: Bool

    public init(percent: Int, pluggedIn: Bool, charging: Bool) {
        self.percent = min(100, max(0, percent))
        self.pluggedIn = pluggedIn
        self.charging = pluggedIn && charging
    }

    /// Low battery is red, so it is paired with the low symbol and the number.
    public var isLow: Bool { !pluggedIn && percent <= NotchBatteryTracker.lowThresholds[0] }

    /// The SF Symbol for this reading: a bolt while charging, a plug while holding, else the nearest level.
    public var symbol: String {
        if charging { return "battery.100percent.bolt" }
        let level = switch percent {
        case ..<13: "0"
        case ..<38: "25"
        case ..<63: "50"
        case ..<88: "75"
        default: "100"
        }
        return "battery.\(level)percent"
    }

    /// "84 %", read as "84 percent".
    public var label: String { "\(percent)%" }

    public var spoken: String {
        let state = charging ? ", charging" : pluggedIn ? ", plugged in" : ""
        return "Battery \(percent) percent\(state)"
    }
}

public enum NotchBatteryEvent: Equatable, Sendable {
    case pluggedIn
    case unplugged
    /// The level fell to a low threshold on battery power. 10 % is critical.
    case low(threshold: Int)
    /// Charging reached the chosen full-charge threshold.
    case full(threshold: Int)
}

/// Turns successive readings into one-time alerts. Each low threshold alerts once per discharge and re-arms on AC power;
/// the full-charge alert fires once per charge, when the level crosses its threshold, and re-arms when unplugged.
public struct NotchBatteryTracker: Equatable, Sendable {
    /// Low-battery alert levels, highest first.
    public static let lowThresholds = [20, 10]
    /// The full-charge thresholds Settings offers.
    public static let fullThresholds = [80, 100]

    public private(set) var last: NotchBatteryReading?
    private var lowAlerted: Set<Int> = []
    private var fullAlerted = false

    public init() {}

    /// Records `reading` and returns the alerts it triggers. The first reading never reports a power change, and a
    /// full-charge alert needs a crossing seen while plugged in, so launching Eave doesn't announce the state the
    /// Mac was already in. A first reading already at a low level does alert.
    public mutating func update(_ reading: NotchBatteryReading, fullThreshold: Int?) -> [NotchBatteryEvent] {
        let previous = last
        last = reading
        var events: [NotchBatteryEvent] = []
        if let previous, previous.pluggedIn != reading.pluggedIn {
            events.append(reading.pluggedIn ? .pluggedIn : .unplugged)
        }
        if reading.pluggedIn {
            lowAlerted.removeAll()
            if let threshold = fullThreshold, !fullAlerted, let previous, previous.percent < threshold,
               reading.percent >= threshold {
                fullAlerted = true
                events.append(.full(threshold: threshold))
            }
        } else {
            fullAlerted = false
            let reached = Self.lowThresholds.filter { reading.percent <= $0 && !lowAlerted.contains($0) }
            if let lowest = reached.min() {
                lowAlerted.formUnion(reached)
                events.append(.low(threshold: lowest))
            }
        }
        return events
    }
}

// MARK: Focus filter

public enum NotchFocusFilter {
    /// Whether a Focus filter update should start a Eave focus session: only as a Focus with the filter turns on,
    /// when the filter asks for it. Later updates while it stays on, such as an edited filter, don't start another.
    public static func startsSession(wasActive: Bool, isActive: Bool, startsAutomatically: Bool) -> Bool {
        !wasActive && isActive && startsAutomatically
    }
}
