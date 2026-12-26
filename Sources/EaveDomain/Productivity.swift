import Foundation

public enum FocusMode: String, Codable, CaseIterable, Sendable {
    case focus
    case pomodoro
}

public enum TimerPhase: String, Codable, Sendable {
    case idle
    case running
    case paused
    case completed
}

public enum TimerReadout {
    public static func showsInNotch(phase: TimerPhase, preferenceEnabled: Bool, compactPanelVisible: Bool) -> Bool {
        compactPanelVisible && preferenceEnabled && (phase == .running || phase == .paused)
    }

    /// Whether the notch needs the once-a-second display clock: only while the closed tab shows the digits or the
    /// open panel shows the Focus module. Other modules and the idle tab never show seconds.
    public static func notchNeedsLiveTime(readoutVisible: Bool, expandedVisible: Bool, expandedModuleIsFocus: Bool) -> Bool {
        readoutVisible || (expandedVisible && expandedModuleIsFocus)
    }

    public static func menuBarSeconds(_ seconds: Int?, preferenceEnabled: Bool, notchShowsTime: Bool) -> Int? {
        preferenceEnabled && !notchShowsTime ? seconds : nil
    }
}

public enum FocusInterval: String, Codable, Sendable {
    case focus
    case shortBreak
    case longBreak

    public var title: String {
        switch self {
        case .focus: "Focus"
        case .shortBreak: "Short break"
        case .longBreak: "Long break"
        }
    }
}

public enum FocusCompletionReason: String, Codable, Sendable {
    case elapsed
    case manual
    case skipped
}

public struct FocusCompletionCue: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let alert: FocusAlert
    public let nextInterval: FocusInterval?

    public init?(completed timer: FocusTimer, at now: Date, live: Bool) {
        guard live, timer.completionReason == .elapsed, let id = timer.sessionID,
              let completedAt = timer.completedAt, (0..<2).contains(now.timeIntervalSince(completedAt)) else { return nil }
        self.id = id
        alert = timer.completionAlert
        nextInterval = timer.upcomingInterval
    }

    public var title: String {
        switch nextInterval {
        case .focus: "Focus time"
        case .shortBreak, .longBreak: "Break time"
        case nil: "Done"
        }
    }
}

public struct TimerSample: Sendable {
    public let wallTime: Date
    public let elapsedTime: TimeInterval
    public let bootID: String

    public init(wallTime: Date, elapsedTime: TimeInterval, bootID: String) {
        self.wallTime = wallTime
        self.elapsedTime = elapsedTime
        self.bootID = bootID
    }
}

public enum FocusSound: String, Codable, CaseIterable, Sendable {
    case muted, glass, ping, pop, submarine

    public var soundName: String? {
        self == .muted ? nil : rawValue.capitalized
    }
}

public enum FocusAlert: String, CaseIterable, Sendable {
    case timer, focus, shortBreak, cycle
}

public struct FocusSettings: Codable, Equatable, Sendable {
    public static let minutesRange = 1...180
    public static let roundsRange = 1...12

    public var focusMinutes: Int
    public var shortBreakMinutes: Int
    public var longBreakMinutes: Int
    public var rounds: Int
    public var notificationsEnabled: Bool
    public var showMenuBarTime: Bool
    public var firstPreset: Int? = nil
    public var secondPreset: Int? = nil
    public var thirdPreset: Int? = nil

    public var pomodoroFocusMinutes: Int?
    public var startsBreaksAutomatically: Bool?
    public var startsFocusAutomatically: Bool?
    public var alertSounds: [String: FocusSound]?
    public var fourthPreset: Int?
    public var fifthPreset: Int?
    public var sixthPreset: Int?

    public var pomodoroMinutes: Int { pomodoroFocusMinutes ?? focusMinutes }

    public var presets: [Int] {
        Array(Set([fourthPreset ?? 5, firstPreset ?? 15, secondPreset ?? 25, fifthPreset ?? 30, thirdPreset ?? 50, sixthPreset ?? 60])).sorted()
    }

    public mutating func restorePomodoroDefaults() {
        let defaults = Self()
        pomodoroFocusMinutes = defaults.focusMinutes
        shortBreakMinutes = defaults.shortBreakMinutes
        longBreakMinutes = defaults.longBreakMinutes
        rounds = defaults.rounds
        startsBreaksAutomatically = true
        startsFocusAutomatically = false
    }

    public func sound(for alert: FocusAlert) -> FocusSound {
        if let selected = alertSounds?[alert.rawValue] { return selected }
        switch alert {
        case .timer: return .glass
        case .focus: return .ping
        case .shortBreak: return .pop
        case .cycle: return .submarine
        }
    }

    public func automaticallyStarts(_ interval: FocusInterval) -> Bool {
        interval == .focus ? startsFocusAutomatically == true : startsBreaksAutomatically ?? true
    }

    public init(
        focusMinutes: Int = 25,
        shortBreakMinutes: Int = 5,
        longBreakMinutes: Int = 15,
        rounds: Int = 4,
        notificationsEnabled: Bool = false,
        showMenuBarTime: Bool = true
    ) {
        self.focusMinutes = focusMinutes
        self.shortBreakMinutes = shortBreakMinutes
        self.longBreakMinutes = longBreakMinutes
        self.rounds = rounds
        self.notificationsEnabled = notificationsEnabled
        self.showMenuBarTime = showMenuBarTime
    }

    fileprivate func seconds(for interval: FocusInterval, mode: FocusMode = .focus) -> TimeInterval {
        let minutes: Int
        switch interval {
        case .focus: minutes = mode == .pomodoro ? pomodoroMinutes : focusMinutes
        case .shortBreak: minutes = shortBreakMinutes
        case .longBreak: minutes = longBreakMinutes
        }
        return Double(min(max(minutes, Self.minutesRange.lowerBound), Self.minutesRange.upperBound)) * 60
    }

    fileprivate var isValid: Bool {
        Self.minutesRange.contains(focusMinutes) && Self.minutesRange.contains(shortBreakMinutes)
            && Self.minutesRange.contains(longBreakMinutes) && Self.roundsRange.contains(rounds)
            && Self.minutesRange.contains(pomodoroMinutes) && !presets.isEmpty
            && presets.count <= 12 && presets.allSatisfy { Self.minutesRange.contains($0) }
    }
}

public struct FocusTaskLink: Codable, Hashable, Sendable {
    public let listID: String
    public let taskID: String

    public init(listID: String, taskID: String) {
        self.listID = listID
        self.taskID = taskID
    }
}

public struct FocusTimer: Codable, Equatable, Sendable {
    private struct Anchor: Codable, Equatable, Sendable {
        let startedElapsed: TimeInterval
        let bootID: String
        let remainingAtStart: TimeInterval
        let wallDeadline: Date

        init(remaining: TimeInterval, sample: TimerSample) {
            startedElapsed = sample.elapsedTime
            bootID = sample.bootID
            remainingAtStart = remaining
            wallDeadline = sample.wallTime.addingTimeInterval(remaining)
        }

        func timeToEnd(at sample: TimerSample) -> TimeInterval {
            guard !bootID.isEmpty, bootID == sample.bootID, sample.elapsedTime >= startedElapsed else {
                return wallDeadline.timeIntervalSince(sample.wallTime)
            }
            return remainingAtStart - (sample.elapsedTime - startedElapsed)
        }
    }

    private enum State: Codable, Equatable, Sendable {
        case idle
        case running(UUID, Anchor)
        case paused(UUID, TimeInterval)
        case completed(UUID, Date, FocusCompletionReason)
    }

    private var state: State = .idle
    private var roundLimit = FocusSettings().rounds
    private var cycleLengths: CycleLengths?

    private struct CycleLengths: Codable, Equatable, Sendable {
        let focus: TimeInterval
        let shortBreak: TimeInterval
        let longBreak: TimeInterval

        init(_ settings: FocusSettings) {
            focus = settings.seconds(for: .focus, mode: .pomodoro)
            shortBreak = settings.seconds(for: .shortBreak)
            longBreak = settings.seconds(for: .longBreak)
        }

        func duration(for interval: FocusInterval) -> TimeInterval {
            switch interval {
            case .focus: focus
            case .shortBreak: shortBreak
            case .longBreak: longBreak
            }
        }
    }

    public var totalRounds: Int { roundLimit }

    /// Pomodoro focus intervals that ran to their end in this cycle, for round dots. A break means its round's
    /// focus finished; a skipped or manually finished focus repeats and does not count.
    public var completedFocusRounds: Int {
        guard mode == .pomodoro, phase != .idle else { return 0 }
        let current = interval != .focus || (phase == .completed && completionReason == .elapsed)
        return min(roundLimit, round - 1 + (current ? 1 : 0))
    }

    public var completionAlert: FocusAlert {
        guard mode == .pomodoro else { return .timer }
        return switch interval {
        case .focus: .focus
        case .shortBreak: .shortBreak
        case .longBreak: .cycle
        }
    }

    public private(set) var mode: FocusMode = .focus
    public private(set) var interval: FocusInterval = .focus
    public private(set) var round = 1
    public private(set) var objective: String? = nil
    public private(set) var linkedTask: FocusTaskLink? = nil
    /// The Google Tasks connection that supplied ``linkedTask`` when the session started. Absent before 2.1.1.
    public private(set) var linkedConnection: UUID? = nil
    /// Wall time at which the current interval first ran. Absent for intervals started before 2.1.1.
    public private(set) var intervalStartedAt: Date? = nil
    /// The Canvas item linked when the session started. Absent before 2.2, and never set with ``linkedTask``.
    public private(set) var linkedCanvas: CanvasFocusLink? = nil
    public private(set) var duration = FocusSettings().seconds(for: .focus)

    public init() {}

    public var phase: TimerPhase {
        switch state {
        case .idle: .idle
        case .running: .running
        case .paused: .paused
        case .completed: .completed
        }
    }

    public var sessionID: UUID? {
        switch state {
        case .idle: nil
        case .running(let id, _), .paused(let id, _), .completed(let id, _, _): id
        }
    }

    public var completedAt: Date? {
        guard case .completed(_, let date, _) = state else { return nil }
        return date
    }

    public var completionReason: FocusCompletionReason? {
        guard case .completed(_, _, let reason) = state else { return nil }
        return reason
    }

    public func remaining(at sample: TimerSample) -> TimeInterval {
        switch state {
        case .idle: duration
        case .running(_, let anchor): min(anchor.remainingAtStart, max(0, anchor.timeToEnd(at: sample)))
        case .paused(_, let remaining): remaining
        case .completed: 0
        }
    }

    /// Time the current interval has run, excluding pauses. An elapsed interval ran its full length.
    public func activeSeconds(at sample: TimerSample) -> TimeInterval {
        switch state {
        case .idle: 0
        case .running, .paused: min(duration, max(0, duration - remaining(at: sample)))
        case .completed(_, _, let reason): reason == .elapsed ? duration : 0
        }
    }

    public func projectedDeadline(at sample: TimerSample) -> Date? {
        guard case .running = state else { return nil }
        return sample.wallTime.addingTimeInterval(remaining(at: sample))
    }

    public mutating func selectMode(_ mode: FocusMode, settings: FocusSettings) {
        guard phase == .idle || phase == .completed else { return }
        self.mode = mode
        reset(settings: settings)
    }

    public mutating func start(settings: FocusSettings, at sample: TimerSample, objective: String? = nil, linkedTask: FocusTaskLink? = nil,
                               linkedConnection: UUID? = nil, linkedCanvas: CanvasFocusLink? = nil, customSeconds: Int? = nil) {
        guard phase == .idle || phase == .completed else { return }
        reset(settings: settings)
        let label = objective?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.objective = label.flatMap { $0.isEmpty ? nil : String($0.prefix(160)) }
        self.linkedTask = linkedTask
        self.linkedConnection = linkedTask == nil ? nil : linkedConnection
        self.linkedCanvas = linkedTask == nil ? linkedCanvas : nil
        if mode == .pomodoro { cycleLengths = CycleLengths(settings) }
        beginInterval(settings: settings, at: sample, customSeconds: customSeconds)
    }

    public mutating func pause(at sample: TimerSample) {
        guard !reconcile(at: sample), case .running(let id, _) = state else { return }
        state = .paused(id, remaining(at: sample))
    }

    public mutating func resume(at sample: TimerSample) {
        guard case .paused(let id, let remaining) = state else { return }
        if intervalStartedAt == nil { intervalStartedAt = sample.wallTime }
        state = .running(id, Anchor(remaining: remaining, sample: sample))
    }

    /// Lengths offered for extending a session, in minutes. Five is the default (ADR 0012).
    public static let extensionMinutes = [1, 5, 10]
    public static let defaultExtensionMinutes = 5
    /// The longest a single interval can become, matching the longest custom timer.
    public static let maximumIntervalSeconds: TimeInterval = 10_800

    /// Whether ``extend(by:at:)`` would add time now: the interval is running or paused and below the maximum.
    public var canExtend: Bool {
        (phase == .running || phase == .paused) && duration < Self.maximumIntervalSeconds
    }

    /// Add time to the current running or paused interval only (ADR 0012).
    ///
    /// The session keeps its identity, so its single notification is replaced rather than duplicated. A running
    /// interval gets a fresh anchor whose absolute deadline moves later; a paused interval gains remaining time.
    /// ``duration`` grows by the same amount, so history records the extended plan. Automatic successors keep
    /// their cycle lengths. The interval is capped at ``maximumIntervalSeconds``. Returns whether time was added.
    @discardableResult
    public mutating func extend(by seconds: TimeInterval, at sample: TimerSample) -> Bool {
        guard seconds.isFinite, seconds > 0, !reconcile(at: sample) else { return false }
        let added = min(seconds, Self.maximumIntervalSeconds - duration)
        guard added > 0 else { return false }
        switch state {
        case .running(let id, _):
            let left = remaining(at: sample)
            guard left > 0 else { return false }
            duration += added
            state = .running(id, Anchor(remaining: left + added, sample: sample))
        case .paused(let id, let left):
            duration += added
            state = .paused(id, left + added)
        case .idle, .completed:
            return false
        }
        return true
    }

    public mutating func reset(settings: FocusSettings) {
        state = .idle
        objective = nil
        linkedTask = nil
        linkedConnection = nil
        linkedCanvas = nil
        intervalStartedAt = nil
        interval = .focus
        round = 1
        roundLimit = min(max(settings.rounds, FocusSettings.roundsRange.lowerBound),
                         FocusSettings.roundsRange.upperBound)
        cycleLengths = nil
        duration = settings.seconds(for: interval, mode: mode)
    }

    public mutating func resetInterval() {
        guard phase == .running || phase == .paused else { return }
        intervalStartedAt = nil
        state = .paused(UUID(), duration)
    }

    public mutating func finish(at sample: TimerSample) {
        guard !reconcile(at: sample), phase == .running || phase == .paused, let sessionID else { return }
        state = .completed(sessionID, sample.wallTime, .manual)
    }

    public mutating func skip(at sample: TimerSample) {
        guard mode == .pomodoro, phase == .running || phase == .paused, let sessionID else { return }
        state = .completed(sessionID, sample.wallTime, .skipped)
    }

    public mutating func restartCycle(settings: FocusSettings, at sample: TimerSample) {
        guard mode == .pomodoro else { return }
        let oldObjective = objective
        let oldTask = linkedTask
        let oldConnection = linkedConnection
        let oldCanvas = linkedCanvas
        reset(settings: settings)
        start(settings: settings, at: sample, objective: oldObjective, linkedTask: oldTask, linkedConnection: oldConnection,
              linkedCanvas: oldCanvas)
    }

    @discardableResult
    public mutating func reconcile(at sample: TimerSample) -> Bool {
        guard case .running(let id, let anchor) = state else { return false }
        let timeToEnd = anchor.timeToEnd(at: sample)
        guard timeToEnd <= 0 else { return false }
        state = .completed(id, sample.wallTime.addingTimeInterval(timeToEnd), .elapsed)
        return true
    }

    /// Resolve only automatic boundaries. A completed manual boundary is durable.
    @discardableResult
    public mutating func settle(at sample: TimerSample, settings: FocusSettings) -> FocusTimer? {
        var completed: [FocusTimer] = []
        return settle(at: sample, settings: settings, completed: &completed)
    }

    /// Resolve automatic boundaries and append every interval that elapsed, oldest first.
    @discardableResult
    public mutating func settle(at sample: TimerSample, settings: FocusSettings, completed: inout [FocusTimer]) -> FocusTimer? {
        var latest: FocusTimer?
        while reconcile(at: sample) {
            latest = self
            completed.append(self)
            guard let next = upcomingInterval, settings.automaticallyStarts(next),
                  let end = completedAt, var bytes = sessionID?.uuid else { break }
            // A cycle has at most 24 intervals. The random prefix identifies this
            // chain, and the low byte indexes it for pre-scheduled notifications.
            bytes.15 &+= 1
            advance(settings: settings, at: sample)
            let left = duration - max(0, sample.wallTime.timeIntervalSince(end))
            intervalStartedAt = end
            state = .running(UUID(uuid: bytes), Anchor(remaining: left, sample: sample))
        }
        return latest
    }

    public var completionTitle: String {
        if completionReason == .skipped { return "\(interval.title) skipped" }
        return "\(interval.title) complete"
    }

    public func nextDescription(settings: FocusSettings) -> String? {
        guard let next = upcomingInterval else { return nil }
        let minutes = Int((cycleLengths ?? CycleLengths(settings)).duration(for: next) / 60)
        let automatic = phase != .completed && settings.automaticallyStarts(next)
        return "\(next.title) · \(minutes) min · \(automatic ? "Automatic" : "Manual")"
    }

    /// Checkpoint the remaining duration against the new clock after reboot or a wall-clock correction.
    /// A repeated observation on the same clock leaves the snapshot untouched.
    public mutating func refreshClockAnchor(at sample: TimerSample) {
        guard case .running(let id, let anchor) = state else { return }
        let left = remaining(at: sample)
        guard left > 0 else { return }
        let predictedDeadline = sample.wallTime.addingTimeInterval(left)
        if anchor.bootID != sample.bootID || sample.elapsedTime < anchor.startedElapsed
            || abs(predictedDeadline.timeIntervalSince(anchor.wallDeadline)) >= 1 {
            state = .running(id, Anchor(remaining: left, sample: sample))
        }
    }

    public var upcomingInterval: FocusInterval? {
        guard mode == .pomodoro, phase != .idle else { return nil }
        switch interval {
        case .focus:
            if completionReason == .skipped || completionReason == .manual { return .focus }
            return round < roundLimit ? .shortBreak : .longBreak
        case .shortBreak: return .focus
        case .longBreak: return nil
        }
    }

    public func nextPomodoroInterval(settings _: FocusSettings) -> FocusInterval? {
        phase == .completed ? upcomingInterval : nil
    }

    public mutating func advance(settings: FocusSettings, at sample: TimerSample) {
        guard let next = nextPomodoroInterval(settings: settings) else { return }
        if interval == .shortBreak { round += 1 }
        interval = next
        if cycleLengths == nil { cycleLengths = CycleLengths(settings) }
        beginInterval(settings: settings, at: sample)
    }

    private mutating func beginInterval(settings: FocusSettings, at sample: TimerSample, customSeconds: Int? = nil) {
        if mode == .focus, let customSeconds, (1...10_800).contains(customSeconds) {
            duration = Double(customSeconds)
        } else {
            duration = cycleLengths?.duration(for: interval) ?? settings.seconds(for: interval, mode: mode)
        }
        intervalStartedAt = sample.wallTime
        state = .running(UUID(), Anchor(remaining: duration, sample: sample))
    }

    fileprivate var isValid: Bool {
        let supportedSeconds = 1.0
            ... Double(FocusSettings.minutesRange.upperBound * 60)
        guard supportedSeconds.contains(duration), FocusSettings.roundsRange.contains(roundLimit),
              (1...roundLimit).contains(round) else { return false }
        if let cycleLengths {
            guard [cycleLengths.focus, cycleLengths.shortBreak, cycleLengths.longBreak]
                .allSatisfy({ (60...10_800).contains($0) }) else { return false }
        }
        switch mode {
        case .focus:
            guard interval == .focus, round == 1 else { return false }
        case .pomodoro:
            guard (interval != .shortBreak || round < roundLimit),
                  (interval != .longBreak || round == roundLimit) else { return false }
        }
        switch state {
        case .idle:
            return interval == .focus && round == 1
        case .running(_, let anchor):
            return anchor.startedElapsed.isFinite && anchor.startedElapsed >= 0
                && anchor.remainingAtStart > 0 && anchor.remainingAtStart <= duration
                && anchor.wallDeadline.timeIntervalSinceReferenceDate.isFinite
        case .paused(_, let remaining):
            return remaining > 0 && remaining <= duration
        case .completed(_, let stamp, _):
            return stamp.timeIntervalSinceReferenceDate.isFinite
        }
    }
}

public enum CountdownKind: String, Codable, CaseIterable, Sendable {
    case exam
    case interview
    case deadline
    case assignment
    case personal
    case custom
}

public struct Countdown: Codable, Equatable, Identifiable, Sendable {
    public static let maximumTitleLength = 120

    public let id: UUID
    public var title: String
    public var target: Date
    public var kind: CountdownKind
    public var isAllDay: Bool
    public var timeZoneID: String
    public var completedAt: Date?

    public init(
        id: UUID = UUID(),
        title: String,
        target: Date,
        kind: CountdownKind = .deadline,
        isAllDay: Bool = false,
        timeZoneID: String = TimeZone.current.identifier,
        completedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.target = target
        self.kind = kind
        self.isAllDay = isAllDay
        self.timeZoneID = timeZoneID
        self.completedAt = completedAt
    }

    public var deadline: Date {
        guard isAllDay, let timeZone = TimeZone(identifier: timeZoneID) else { return target }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.startOfDay(for: target)
    }

    fileprivate var isValid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && title.count <= Self.maximumTitleLength
            && target.timeIntervalSinceReferenceDate.isFinite
            && TimeZone(identifier: timeZoneID) != nil
            && (completedAt?.timeIntervalSinceReferenceDate.isFinite ?? true)
    }
}

public struct ProductivitySnapshot: Codable, Equatable, Sendable {
    public enum ValidationError: Error, Equatable {
        case invalidSettings
        case invalidTimer
        case invalidCountdown
        case duplicateCountdown
        case invalidDailyPlan
        case invalidStudyHours
        case invalidCanvasPreferences
        case invalidNudgeSettings
    }

    public var timer: FocusTimer
    public var settings: FocusSettings
    public var countdowns: [Countdown]
    public var dailyPlans: [String: DailyPlan]?
    /// Absent in 2.1.0 snapshots, which use ``StudyHours/standard``.
    public var studyHours: StudyHours?

    public var effectiveStudyHours: StudyHours { studyHours ?? .standard }
    /// Absent before 2.2. Canvas Done marks, course names and display options (ADR 0008).
    public var canvas: CanvasPreferences?

    public var effectiveCanvas: CanvasPreferences { canvas ?? CanvasPreferences() }
    /// Absent before 2.3. Deadline nudge preferences (ADR 0010).
    public var nudges: NudgeSettings?

    public var effectiveNudges: NudgeSettings { nudges ?? NudgeSettings() }

    public init(timer: FocusTimer = FocusTimer(), settings: FocusSettings = FocusSettings(), countdowns: [Countdown] = []) {
        self.timer = timer
        self.settings = settings
        self.countdowns = countdowns
    }

    public func validate() throws {
        guard dailyPlans?.allSatisfy({ GoogleDay($0.key) != nil && $0.value.isValid }) ?? true else {
            throw ValidationError.invalidDailyPlan
        }
        guard studyHours?.isValid ?? true else { throw ValidationError.invalidStudyHours }
        guard canvas?.isValid ?? true else { throw ValidationError.invalidCanvasPreferences }
        guard nudges?.isValid ?? true else { throw ValidationError.invalidNudgeSettings }
        guard settings.isValid else { throw ValidationError.invalidSettings }
        guard timer.isValid else { throw ValidationError.invalidTimer }
        guard countdowns.allSatisfy(\.isValid) else { throw ValidationError.invalidCountdown }
        guard Set(countdowns.map(\.id)).count == countdowns.count else { throw ValidationError.duplicateCountdown }
    }
}
