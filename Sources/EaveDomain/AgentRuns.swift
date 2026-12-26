import Foundation

// Eave 2.6 · Notch Platform, agents stream (ADR 0020): the display-only `eave://activity` API. Parsing and
// sanitizing untrusted URLs, the rate gate and the run book. Pure and tested; the app wraps them in AgentActivity.swift.

public enum AgentRunStatus: String, Sendable, CaseIterable, Codable {
    case running, waiting, done, failed

    public var isActive: Bool { self == .running || self == .waiting }
    public var isFinished: Bool { !isActive }
}

public enum AgentSource: String, Sendable, CaseIterable, Codable {
    case claudeCode = "claude-code"
    case codex
    case terminal
    case other

    /// The short name used in "Claude needs you".
    public var shortName: String {
        switch self {
        case .claudeCode: "Claude"
        case .codex: "Codex"
        case .terminal: "Command"
        case .other: "Agent"
        }
    }

    public var title: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .terminal: "Terminal commands"
        case .other: "Other tools"
        }
    }
}

/// One update for a run. Absent fields leave the run's current value alone.
public struct AgentRunUpdate: Equatable, Sendable {
    public var id: String
    public var status: AgentRunStatus?
    public var title: String?
    public var detail: String?
    public var project: String?
    public var source: AgentSource?
    public var progress: Double?

    public init(id: String, status: AgentRunStatus? = nil, title: String? = nil, detail: String? = nil,
                project: String? = nil, source: AgentSource? = nil, progress: Double? = nil) {
        self.id = id
        self.status = status
        self.title = title
        self.detail = detail
        self.project = project
        self.source = source
        self.progress = progress
    }

    /// `newer` on top of `self`: newer fields win, absent ones keep the older value.
    public func merged(with newer: AgentRunUpdate) -> AgentRunUpdate {
        AgentRunUpdate(id: id, status: newer.status ?? status, title: newer.title ?? title,
                       detail: newer.detail ?? detail, project: newer.project ?? project,
                       source: newer.source ?? source, progress: newer.progress ?? progress)
    }
}

public enum AgentActivityCommand: Equatable, Sendable {
    case update(AgentRunUpdate)
    case clear(id: String)

    public var runID: String {
        switch self {
        case let .update(update): update.id
        case let .clear(id): id
        }
    }
}

// MARK: Parsing

/// Parses `eave://activity?…` and `eave://activity/clear?id=…`. Every field is untrusted (ADR 0020).
public enum AgentActivityURL {
    public static let maximumURLLength = 4096
    public static let maximumQueryItems = 32
    public static let maximumIDLength = 128
    public static let maximumTitleLength = 80
    public static let maximumDetailLength = 200
    public static let maximumProjectLength = 60

    private static let idCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:-")

    /// The command, or nil when the URL isn't a valid activity route. Never throws and never logs.
    public static func parse(_ url: URL) -> AgentActivityCommand? {
        let string = url.absoluteString
        guard string.utf8.count <= maximumURLLength, url.scheme?.lowercased() == "eave",
              let components = URLComponents(string: string),
              components.host?.lowercased() == "activity" else { return nil }
        let path = components.path.lowercased()
        let clearing: Bool
        switch path {
        case "", "/": clearing = false
        case "/clear", "/clear/": clearing = true
        default: return nil
        }
        var values: [String: String] = [:]
        for item in (components.queryItems ?? []).prefix(maximumQueryItems) where values[item.name] == nil {
            values[item.name] = item.value ?? ""
        }
        guard let id = validID(values["id"]) else { return nil }
        if clearing { return .clear(id: id) }

        var update = AgentRunUpdate(id: id)
        if let raw = values["status"] {
            guard let status = AgentRunStatus(rawValue: raw.lowercased()) else { return nil }
            update.status = status
        }
        update.title = sanitize(values["title"], limit: maximumTitleLength)
        update.detail = sanitize(values["detail"], limit: maximumDetailLength)
        update.project = sanitize(values["project"], limit: maximumProjectLength)
        if let raw = values["source"] {
            update.source = AgentSource(rawValue: raw.lowercased()) ?? .other
        }
        if let raw = values["progress"], raw.count <= 32, let value = Double(raw), value.isFinite {
            update.progress = min(1, max(0, value))
        }
        return .update(update)
    }

    static func validID(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty, raw.count <= maximumIDLength,
              raw.unicodeScalars.allSatisfy(idCharacters.contains) else { return nil }
        return raw
    }

    /// Removes controls, bidirectional overrides and stacked marks, collapses whitespace and caps the length in
    /// characters. Returns nil for an absent or empty result.
    public static func sanitize(_ raw: String?, limit: Int) -> String? {
        guard let raw, limit > 0 else { return nil }
        var cleaned = ""
        var lastWasSpace = true
        // Bound the work on hostile input: the URL cap already limits it, and nothing past this many characters can
        // survive the length cap.
        for character in raw.prefix(limit * 4 + 64) {
            guard character.unicodeScalars.count <= 16 else { continue }
            if character.isWhitespace || character.isNewline {
                if !lastWasSpace { cleaned.append(" ") }
                lastWasSpace = true
                continue
            }
            var scalars = String.UnicodeScalarView()
            for scalar in character.unicodeScalars where keeps(scalar) { scalars.append(scalar) }
            guard !scalars.isEmpty else { continue }
            let kept = String(scalars)
            if kept.allSatisfy({ $0.isWhitespace }) {
                if !lastWasSpace { cleaned.append(" ") }
                lastWasSpace = true
                continue
            }
            cleaned.append(kept)
            lastWasSpace = false
        }
        let trimmed = cleaned.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func keeps(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned:
            return false
        case .format:
            // Keep the zero-width joiner for emoji sequences and tag characters for subdivision flags. Every bidi
            // control and other invisible format character goes.
            return scalar.value == 0x200D || (0xE0020...0xE007F).contains(scalar.value)
        default:
            return true
        }
    }
}

// MARK: Rate gate

/// Admits up to `rate` commands per second overall, with a burst of `rate`. Beyond that, commands are coalesced per
/// run and released as the bucket refills (ADR 0020).
public struct AgentUpdateGate: Sendable {
    public let rate: Double
    public let maximumPending: Int
    private var tokens: Double
    private var refilled: Date?
    /// Pending commands per run, in first-arrival order.
    private var pending: [(id: String, clear: Bool, update: AgentRunUpdate?)] = []

    public init(rate: Int = 20, maximumPending: Int = 50) {
        self.rate = Double(max(1, rate))
        self.maximumPending = max(1, maximumPending)
        tokens = Double(max(1, rate))
    }

    /// Absorbs floating-point error in the refill, so a release scheduled for ``nextRelease(after:)`` always happens.
    private static let epsilon = 1e-6

    public var pendingCount: Int { pending.count }

    /// When the next pending command can be released, or nil when nothing waits.
    public func nextRelease(after now: Date) -> Date? {
        guard !pending.isEmpty else { return nil }
        let current = level(at: now)
        return current >= 1 - Self.epsilon ? now : now.addingTimeInterval((1 - current) / rate)
    }

    /// Offers a command. Returns the commands to apply now, in order: any released pending ones, then this one if
    /// it's admitted. Otherwise it waits, coalesced with anything pending for its run.
    public mutating func offer(_ command: AgentActivityCommand, at now: Date) -> [AgentActivityCommand] {
        var released = drain(at: now)
        if pending.isEmpty, take(at: now) {
            released.append(command)
            return released
        }
        enqueue(command)
        released += drain(at: now)
        return released
    }

    /// Releases as many pending commands as the bucket allows.
    public mutating func drain(at now: Date) -> [AgentActivityCommand] {
        var released: [AgentActivityCommand] = []
        while !pending.isEmpty, take(at: now) {
            let entry = pending.removeFirst()
            if entry.clear { released.append(.clear(id: entry.id)) }
            if let update = entry.update { released.append(.update(update)) }
        }
        return released
    }

    private mutating func enqueue(_ command: AgentActivityCommand) {
        let id = command.runID
        if let index = pending.firstIndex(where: { $0.id == id }) {
            switch command {
            case .clear:
                pending[index].clear = true
                pending[index].update = nil
            case let .update(update):
                pending[index].update = pending[index].update.map { $0.merged(with: update) } ?? update
            }
            return
        }
        guard pending.count < maximumPending else { return }
        switch command {
        case let .clear(id): pending.append((id, true, nil))
        case let .update(update): pending.append((id, false, update))
        }
    }

    private func level(at now: Date) -> Double {
        guard let refilled else { return tokens }
        return min(rate, tokens + max(0, now.timeIntervalSince(refilled)) * rate)
    }

    private mutating func take(at now: Date) -> Bool {
        tokens = level(at: now)
        refilled = now
        guard tokens >= 1 - Self.epsilon else { return false }
        tokens = max(0, tokens - 1)
        return true
    }
}

// MARK: Runs

public struct AgentRunEvent: Equatable, Sendable {
    public var date: Date
    public var status: AgentRunStatus
    public var detail: String?

    public init(date: Date, status: AgentRunStatus, detail: String? = nil) {
        self.date = date
        self.status = status
        self.detail = detail
    }
}

public struct AgentRun: Identifiable, Equatable, Sendable {
    public let id: String
    public var source: AgentSource
    public var status: AgentRunStatus
    public var title: String?
    public var detail: String?
    public var project: String?
    public var progress: Double?
    /// When the run was first reported.
    public var created: Date
    /// When the current turn began: the first report, or the first active report after the run finished.
    public var turnStarted: Date
    /// When the current status began.
    public var statusChanged: Date
    /// The last report of any kind.
    public var updated: Date
    /// When the current turn finished, for done and failed runs.
    public var finished: Date?
    /// Status changes and new details, oldest first, up to ``AgentRunBook/maximumEvents``.
    public var timeline: [AgentRunEvent]

    /// The project, or "Other" for grouping.
    public var projectName: String { project ?? "Other" }
}

/// Where a run is in its life at a given moment (ADR 0020).
public enum AgentRunPhase: Equatable, Sendable {
    /// Running or waiting, and reported within the last 30 minutes.
    case active
    /// Running or waiting with no report for 30 minutes.
    case stale
    /// Done or failed within the last 2 minutes.
    case finished
    /// Done or failed more than 2 minutes ago, shown in the module's Earlier list.
    case collapsed
    /// Past its lifetime. Removed at the next prune.
    case expired
}

public struct AgentRunBook: Equatable, Sendable {
    public static let maximumRuns = 50
    public static let maximumEvents = 50
    public static let staleAfter: TimeInterval = 30 * 60
    public static let collapseAfter: TimeInterval = 2 * 60
    public static let removeAfter: TimeInterval = 2 * 60 * 60
    /// How long a completion shows on the closed tab.
    public static let completionCue: TimeInterval = 10

    /// Most recently created last.
    public private(set) var runs: [AgentRun] = []

    public init() {}

    public func run(_ id: String) -> AgentRun? { runs.first { $0.id == id } }

    public static func phase(of run: AgentRun, at now: Date) -> AgentRunPhase {
        let quiet = now.timeIntervalSince(run.updated)
        if quiet >= removeAfter { return .expired }
        if run.status.isActive { return quiet >= staleAfter ? .stale : .active }
        let since = now.timeIntervalSince(run.finished ?? run.updated)
        return since >= collapseAfter ? .collapsed : .finished
    }

    /// The transition the run made, if any, for notifications.
    public struct Transition: Equatable, Sendable {
        public let run: AgentRun
        public let from: AgentRunStatus?
        public let to: AgentRunStatus
    }

    /// Applies a command. Returns the status transition it caused, if any.
    @discardableResult
    public mutating func apply(_ command: AgentActivityCommand, at now: Date) -> Transition? {
        prune(at: now)
        switch command {
        case let .clear(id):
            runs.removeAll { $0.id == id }
            return nil
        case let .update(update):
            return apply(update, at: now)
        }
    }

    private mutating func apply(_ update: AgentRunUpdate, at now: Date) -> Transition? {
        guard let index = runs.firstIndex(where: { $0.id == update.id }) else {
            let status = update.status ?? .running
            let run = AgentRun(
                id: update.id, source: update.source ?? .other, status: status, title: update.title,
                detail: update.detail, project: update.project, progress: update.progress, created: now,
                turnStarted: now, statusChanged: now, updated: now, finished: status.isFinished ? now : nil,
                timeline: [AgentRunEvent(date: now, status: status, detail: update.detail)]
            )
            makeRoom()
            runs.append(run)
            return Transition(run: run, from: nil, to: status)
        }
        var run = runs[index]
        let previous = run.status
        let status = update.status ?? previous
        if let source = update.source { run.source = source }
        if let title = update.title { run.title = title }
        if let project = update.project { run.project = project }
        if let progress = update.progress { run.progress = progress }
        let newDetail = update.detail.flatMap { $0 == run.detail ? nil : $0 }
        if status != previous {
            // The detail describes the current status, so a status change without one clears it.
            run.detail = update.detail
            if status.isActive && previous.isFinished {
                // The next turn of the same session: elapsed time restarts, the timeline continues.
                run.turnStarted = now
                run.finished = nil
                run.progress = update.progress
            }
            if status.isFinished { run.finished = now }
            run.status = status
            run.statusChanged = now
            run.timeline.append(AgentRunEvent(date: now, status: status, detail: update.detail))
        } else if let newDetail {
            run.detail = newDetail
            run.timeline.append(AgentRunEvent(date: now, status: status, detail: newDetail))
        }
        if run.timeline.count > Self.maximumEvents { run.timeline.removeFirst(run.timeline.count - Self.maximumEvents) }
        run.updated = now
        runs[index] = run
        return status != previous ? Transition(run: run, from: previous, to: status) : nil
    }

    /// Removes runs past their lifetime. Returns true when anything was removed.
    @discardableResult
    public mutating func prune(at now: Date) -> Bool {
        let before = runs.count
        runs.removeAll { Self.phase(of: $0, at: now) == .expired }
        return runs.count != before
    }

    public mutating func clearFinished() {
        runs.removeAll { $0.status.isFinished }
    }

    public mutating func clearAll() { runs.removeAll() }

    /// Evicts runs while the book is full: the oldest finished first, then the oldest by last report, which is the
    /// stalest active run.
    private mutating func makeRoom() {
        while runs.count >= Self.maximumRuns {
            let byAge = runs.indices.sorted { (runs[$0].updated, runs[$0].id) < (runs[$1].updated, runs[$1].id) }
            runs.remove(at: byAge.first { runs[$0].status.isFinished } ?? byAge[0])
        }
    }

    /// The next moment any run changes phase or a completion cue ends, after `now`. Nil when nothing will change.
    public func nextChange(after now: Date) -> Date? {
        var candidates: [Date] = []
        for run in runs {
            candidates.append(run.updated.addingTimeInterval(Self.removeAfter))
            if run.status.isActive {
                candidates.append(run.updated.addingTimeInterval(Self.staleAfter))
            } else {
                let finished = run.finished ?? run.updated
                candidates.append(finished.addingTimeInterval(Self.collapseAfter))
                candidates.append(finished.addingTimeInterval(Self.completionCue))
            }
        }
        return candidates.filter { $0 > now }.min()
    }
}

// MARK: Presentation

/// What the closed tab shows for agents: at most one activity (ADR 0020).
public struct AgentTabSummary: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case waiting, running, completed
    }

    public let kind: Kind
    public let run: AgentRun
    /// Other active runs, shown as "+N".
    public let others: Int
    /// When a completion stops showing.
    public let expires: Date?

    public static func resolve(_ runs: [AgentRun], at now: Date) -> AgentTabSummary? {
        let active = runs.filter { AgentRunBook.phase(of: $0, at: now) == .active }
        let waiting = active.filter { $0.status == .waiting }.sorted { ($0.statusChanged, $0.id) > ($1.statusChanged, $1.id) }
        if let run = waiting.first {
            return AgentTabSummary(kind: .waiting, run: run, others: active.count - 1, expires: nil)
        }
        let running = active.sorted { ($0.turnStarted, $0.id) > ($1.turnStarted, $1.id) }
        if let run = running.first {
            return AgentTabSummary(kind: .running, run: run, others: active.count - 1, expires: nil)
        }
        let recent = runs.filter {
            guard $0.status.isFinished, let finished = $0.finished else { return false }
            return now >= finished && now.timeIntervalSince(finished) < AgentRunBook.completionCue
        }.sorted { ($0.finished ?? .distantPast, $0.id) > ($1.finished ?? .distantPast, $1.id) }
        if let run = recent.first, let finished = run.finished {
            return AgentTabSummary(kind: .completed, run: run, others: recent.count - 1,
                                   expires: finished.addingTimeInterval(AgentRunBook.completionCue))
        }
        return nil
    }
}

/// Runs grouped by project for the Agents module: active and recently finished first, then the Earlier list.
public struct AgentProjectGroup: Equatable, Sendable {
    public let project: String
    public let runs: [AgentRun]

    public static func groups(_ runs: [AgentRun], at now: Date) -> (current: [AgentProjectGroup], earlier: [AgentRun]) {
        var current: [AgentRun] = []
        var earlier: [AgentRun] = []
        for run in runs {
            switch AgentRunBook.phase(of: run, at: now) {
            case .active, .stale, .finished: current.append(run)
            case .collapsed: earlier.append(run)
            case .expired: break
            }
        }
        func rank(_ run: AgentRun) -> Int {
            switch AgentRunBook.phase(of: run, at: now) {
            case .active: run.status == .waiting ? 0 : 1
            case .finished: 2
            default: 3
            }
        }
        let sorted = current.sorted { (rank($0), $1.updated, $0.id) < (rank($1), $0.updated, $1.id) }
        var order: [String] = []
        var byProject: [String: [AgentRun]] = [:]
        for run in sorted {
            if byProject[run.projectName] == nil { order.append(run.projectName) }
            byProject[run.projectName, default: []].append(run)
        }
        return (order.map { AgentProjectGroup(project: $0, runs: byProject[$0] ?? []) },
                earlier.sorted { ($0.updated, $0.id) > ($1.updated, $1.id) })
    }
}

/// Notification wording and the decision to post (ADR 0020).
public enum AgentNotificationPlan {
    public static let prefix = "eave.agent."

    public static func identifier(for runID: String) -> String { prefix + runID }

    /// The title and body for a transition, or nil when it shouldn't notify.
    public static func content(for transition: AgentRunBook.Transition, frontmost: Bool, enabled: Bool,
                               sourceEnabled: Bool) -> (title: String, body: String)? {
        guard enabled, sourceEnabled, !frontmost, transition.from != transition.to else { return nil }
        let run = transition.run
        let name = run.source.shortName
        let headline: String
        let fallback: String
        switch transition.to {
        case .running: return nil
        case .waiting: (headline, fallback) = ("\(name) needs you", "Waiting for you.")
        case .done: (headline, fallback) = ("\(name) finished", "The run finished.")
        case .failed: (headline, fallback) = ("\(name) failed", "The run failed.")
        }
        return (run.project.map { "\(headline) · \($0)" } ?? headline, run.detail ?? run.title ?? fallback)
    }
}

/// Elapsed time phrasing for VoiceOver and the module, such as "4 min" or "1 h 12 min".
public enum AgentDuration {
    public static func short(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        if total < 60 { return "\(total) s" }
        let minutes = total / 60
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }
}

/// At most `limit` agent notifications in any `window`, so a flood of runs can't flood Notification Center.
public struct AgentNotificationBudget: Equatable, Sendable {
    public let limit: Int
    public let window: TimeInterval
    private var sent: [Date] = []

    public init(limit: Int = 6, window: TimeInterval = 60) {
        self.limit = max(1, limit)
        self.window = window
    }

    public mutating func allow(at now: Date) -> Bool {
        sent.removeAll { now.timeIntervalSince($0) >= window }
        guard sent.count < limit else { return false }
        sent.append(now)
        return true
    }
}
