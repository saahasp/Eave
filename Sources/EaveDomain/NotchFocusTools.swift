import CoreGraphics
import Foundation

// Focus tools for the notch (Eave 2.6 · Notch Platform): the stopwatch, keep-awake decisions, focus automation
// transitions, the duration slider and the mini weekly chart. Every type is pure: clocks, calendars and "now" are
// injected. The serialized focus timer (`FocusTimer`) is untouched; these sit beside it.

// MARK: Stopwatch

/// A count-up stopwatch with laps, separate from the focus timer.
///
/// It stores absolute anchors, never a running count: the accumulated time of finished segments, and for a running
/// segment the wall time, monotonic time and boot it started at. On the same boot the running segment is measured on
/// the monotonic clock, so wall clock and time zone changes don't move it. After a restart it falls back to wall time,
/// clamped at zero. Accumulated time only grows.
public struct Stopwatch: Codable, Equatable, Sendable {
    public struct Anchor: Codable, Equatable, Sendable {
        public let wall: Date
        public let elapsed: TimeInterval
        public let bootID: String

        public init(_ sample: TimerSample) {
            wall = sample.wallTime
            elapsed = sample.elapsedTime
            bootID = sample.bootID
        }

        /// Time since this anchor, never negative.
        public func since(_ sample: TimerSample) -> TimeInterval {
            if !bootID.isEmpty, bootID == sample.bootID, sample.elapsedTime >= elapsed {
                return sample.elapsedTime - elapsed
            }
            return max(0, sample.wallTime.timeIntervalSince(wall))
        }
    }

    public struct Lap: Equatable, Identifiable, Sendable {
        public var id: Int { number }
        public let number: Int
        /// This lap alone.
        public let split: TimeInterval
        /// The stopwatch total when the lap was taken.
        public let total: TimeInterval
    }

    public static let maximumLaps = 99

    /// Time from finished segments.
    public private(set) var accumulated: TimeInterval = 0
    /// The running segment's start. Nil while idle or paused.
    public private(set) var runningSince: Anchor?
    /// The stopwatch total at each lap, oldest first. Never decreasing.
    public private(set) var lapTotals: [TimeInterval] = []
    /// Wall time of the most recent start or resume, for ordering and VoiceOver.
    public private(set) var lastStarted: Date?

    public init() {}

    public var isRunning: Bool { runningSince != nil }
    public var isIdle: Bool { runningSince == nil && accumulated == 0 && lapTotals.isEmpty }
    public var isPaused: Bool { runningSince == nil && !isIdle }

    public func elapsed(at sample: TimerSample) -> TimeInterval {
        accumulated + (runningSince?.since(sample) ?? 0)
    }

    /// Starts from idle, or resumes when paused. Does nothing while running.
    public mutating func start(at sample: TimerSample) {
        guard runningSince == nil else { return }
        runningSince = Anchor(sample)
        lastStarted = sample.wallTime
    }

    public mutating func pause(at sample: TimerSample) {
        guard let runningSince else { return }
        accumulated += runningSince.since(sample)
        self.runningSince = nil
    }

    /// Records a lap at the current total. Only while running, and at most ``maximumLaps``.
    public mutating func lap(at sample: TimerSample) {
        guard isRunning, lapTotals.count < Self.maximumLaps else { return }
        lapTotals.append(max(elapsed(at: sample), lapTotals.last ?? 0))
    }

    public mutating func reset() { self = Stopwatch() }

    /// Laps, newest first.
    public var laps: [Lap] {
        lapTotals.indices.reversed().map { index in
            let previous = index == 0 ? 0 : lapTotals[index - 1]
            return Lap(number: index + 1, split: lapTotals[index] - previous, total: lapTotals[index])
        }
    }

    /// The lap in progress.
    public func currentLap(at sample: TimerSample) -> TimeInterval {
        max(0, elapsed(at: sample) - (lapTotals.last ?? 0))
    }

    /// "0:05.3", "12:34.5" or "1:02:03.4" with tenths; "0:05", "12:34" or "1:02:03" without. Rounds down.
    public static func text(_ seconds: TimeInterval, tenths: Bool) -> String {
        let bounded = max(0, seconds.isFinite ? seconds : 0)
        let whole = Int(bounded)
        let hours = whole / 3600, minutes = (whole / 60) % 60, rest = whole % 60
        let base = hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
        guard tenths else { return base }
        return base + "." + String(Int((bounded - Double(whole)) * 10) % 10)
    }
}

// MARK: Keep awake

/// What the person asked for when they turned keep-awake on.
public enum KeepAwakeRequest: Equatable, Sendable {
    case indefinitely
    case duration(TimeInterval)
    case until(Date)
}

/// A manual keep-awake session.
public struct KeepAwakeSession: Codable, Equatable, Sendable {
    public let startedAt: Date
    /// Nil keeps the Mac awake until stopped.
    public let endsAt: Date?

    /// Nil when the duration is outside ``KeepAwakePlanner/durationRange`` or the end isn't in the future.
    public init?(_ request: KeepAwakeRequest, now: Date) {
        switch request {
        case .indefinitely:
            endsAt = nil
        case .duration(let seconds):
            guard KeepAwakePlanner.durationRange.contains(seconds) else { return nil }
            endsAt = now.addingTimeInterval(seconds)
        case .until(let date):
            guard date > now, date.timeIntervalSince(now) <= KeepAwakePlanner.durationRange.upperBound else { return nil }
            endsAt = date
        }
        startedAt = now
    }

    public func isExpired(at now: Date) -> Bool { endsAt.map { now >= $0 } ?? false }
}

public enum KeepAwakeReason: String, Equatable, Sendable {
    case manual
    /// The automatic mode, while a focus timer runs.
    case focus
}

/// Whether to hold the power assertion now, and when to look again.
public struct KeepAwakeDecision: Equatable, Sendable {
    /// Nil releases the assertion.
    public let reason: KeepAwakeReason?
    /// The manual session that is still current; nil once it has expired or been stopped.
    public let session: KeepAwakeSession?
    /// When the decision changes by itself: the manual session's end. Nil when only an event can change it.
    public let nextCheck: Date?

    public var holds: Bool { reason != nil }
}

public enum KeepAwakePlanner {
    /// Custom durations, one minute to a day.
    public static let durationRange: ClosedRange<TimeInterval> = 60...86_400
    /// The menu's quick durations: 15 minutes, 1 hour and 2 hours.
    public static let presetDurations: [TimeInterval] = [900, 3_600, 7_200]

    /// A manual session wins over the automatic mode. The automatic mode holds only while the focus timer runs
    /// (focus or a Pomodoro break) and releases when it pauses, completes or stops.
    public static func decide(session: KeepAwakeSession?, duringFocus: Bool, timerRunning: Bool,
                              now: Date) -> KeepAwakeDecision {
        let current = session.flatMap { $0.isExpired(at: now) ? nil : $0 }
        if let current {
            return KeepAwakeDecision(reason: .manual, session: current, nextCheck: current.endsAt)
        }
        return KeepAwakeDecision(reason: duringFocus && timerRunning ? .focus : nil, session: nil, nextCheck: nil)
    }

    /// The next moment at `hour`:`minute` after `now`: today, or tomorrow when that time has passed.
    public static func nextOccurrence(hour: Int, minute: Int, after now: Date, calendar: Calendar) -> Date? {
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        return calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute, second: 0),
                                 matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
    }
}

// MARK: Focus automation

/// What a focus automation responds to.
public enum FocusAutomationEvent: String, Equatable, Sendable {
    /// A focus interval began.
    case focusStarted
    /// A focus interval ended, or a break started.
    case focusEnded
}

/// Turns timer phase changes into at most one event per transition.
///
/// A focus interval is "in focus" while it runs or is paused, so pausing and resuming don't fire. Replacing one focus
/// interval with another, or restarting it, doesn't fire either. The first observation is only a baseline, unless a
/// state from the previous launch is supplied: a focus that ended while Eave was closed still fires its end.
public struct FocusAutomationTracker: Equatable, Sendable {
    public private(set) var inFocus: Bool?

    public init(persisted: Bool? = nil) { inFocus = persisted }

    public static func isFocus(phase: TimerPhase, interval: FocusInterval) -> Bool {
        interval == .focus && (phase == .running || phase == .paused)
    }

    public mutating func observe(phase: TimerPhase, interval: FocusInterval) -> FocusAutomationEvent? {
        let now = Self.isFocus(phase: phase, interval: interval)
        defer { inFocus = now }
        guard let previous = inFocus, previous != now else { return nil }
        return now ? .focusStarted : .focusEnded
    }
}

/// Running an Apple Shortcut by name.
public enum ShortcutLink {
    public static let maximumNameLength = 200

    /// A trimmed name, or nil when empty, too long or containing a line break.
    public static func name(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maximumNameLength,
              trimmed.rangeOfCharacter(from: .newlines) == nil else { return nil }
        return trimmed
    }

    /// `shortcuts://run-shortcut?name=…`, the documented URL scheme.
    public static func runURL(_ raw: String) -> URL? {
        guard let name = name(raw) else { return nil }
        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "run-shortcut"
        components.queryItems = [URLQueryItem(name: "name", value: name)]
        // URLComponents leaves "+" and "&" alone in query values; encode them so the name survives intact.
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B").replacingOccurrences(of: "&", with: "%26")
        return components.url
    }

    /// The names from `shortcuts list`, one per line, deduplicated in their listed order.
    public static func parseList(_ output: String) -> [String] {
        var seen = Set<String>()
        return output.split(whereSeparator: \.isNewline).compactMap { line in
            guard let name = name(String(line)), seen.insert(name).inserted else { return nil }
            return name
        }
    }
}

// MARK: Duration slider

/// The notch's focus duration slider: 5 to 180 minutes in 5-minute steps.
public enum FocusDurationSlider {
    public static let range = 5...180
    public static let step = 5

    /// The nearest step within the range.
    public static func snap(_ minutes: Double) -> Int {
        guard minutes.isFinite else { return range.lowerBound }
        let stepped = Int((minutes / Double(step)).rounded()) * step
        return min(range.upperBound, max(range.lowerBound, stepped))
    }
}

// MARK: Mini weekly chart

/// Seven small bars for the notch, from a ``FocusWeekReport``.
public struct FocusMiniChart: Equatable, Sendable {
    public struct Bar: Equatable, Identifiable, Sendable {
        public var id: Date { day }
        public let day: Date
        /// The narrow weekday, such as "M".
        public let label: String
        public let focusedSeconds: TimeInterval
        /// 0...1 of the chart's scale.
        public let fraction: Double
        public let isToday: Bool
        public let isFuture: Bool
        public let metGoal: Bool?
    }

    /// Bars scale to at least half an hour, so a light day doesn't fill the chart.
    public static let minimumScale: TimeInterval = 1_800

    public let bars: [Bar]
    public let weekSeconds: TimeInterval
    public let todaySeconds: TimeInterval
    /// The seconds a full-height bar stands for: the busiest day, the goal or half an hour, whichever is largest.
    public let scaleSeconds: TimeInterval

    public init(report: FocusWeekReport, calendar: Calendar) {
        let peak = report.days.map(\.focusedSeconds).max() ?? 0
        let scale = max(Self.minimumScale, peak, TimeInterval((report.goal ?? 0) * 60))
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        bars = report.days.map { day in
            let weekday = calendar.component(.weekday, from: day.day.start)
            let label = symbols.indices.contains(weekday - 1) ? symbols[weekday - 1] : ""
            return Bar(day: day.day.start, label: label, focusedSeconds: day.focusedSeconds,
                       fraction: min(1, max(0, day.focusedSeconds / scale)), isToday: day.isToday,
                       isFuture: day.isFuture, metGoal: day.metGoal)
        }
        weekSeconds = report.focusedSeconds
        todaySeconds = report.days.first(where: \.isToday)?.focusedSeconds ?? 0
        scaleSeconds = scale
    }

    /// One history read for both the week and the streak: the streak's span joined with the week.
    public static func readRange(week: DateInterval, streak: DateInterval) -> DateInterval {
        DateInterval(start: min(week.start, streak.start), end: max(week.end, streak.end))
    }
}

// MARK: Module layout

/// Heights for the notch Focus module beyond the timer's own (``NotchPanelSizing/focus(hasSession:hasDetails:suggestion:editing:nowPlaying:)``).
public enum NotchFocusToolsLayout {
    /// The duration slider row, shown with the idle start controls.
    public static let sliderHeight: CGFloat = 26
    /// The mini chart, streak and goal row.
    public static let insightsHeight: CGFloat = 30

    public static func timer(base: CGFloat, slider: Bool, insights: Bool) -> CGFloat {
        base + (slider ? sliderHeight : 0) + (insights ? insightsHeight : 0)
    }

    /// The stopwatch: digits beside its controls and up to three visible laps, or the keep-awake editor.
    public static func stopwatch(editing: Bool, nowPlaying: Bool) -> CGFloat {
        NotchPanelSizing.withPlayback(editing ? 208 : 144, nowPlaying: nowPlaying)
    }
}
