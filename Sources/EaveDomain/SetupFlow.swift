import Foundation

// First-run setup (ADR 0027): the step order, saved progress, the launch policy and the final summary. Pure logic with
// injected defaults so tests never touch the real domain. The app's walkthrough (SetupWindow.swift) binds every control
// to the real settings storage; nothing here stores a setting.

/// The walkthrough's steps, in order.
public enum SetupStep: String, CaseIterable, Codable, Sendable, Identifiable {
    case welcome, basics, notch, modules, activities, focus, notifications, accounts, media, shelf, privacy, finish

    public var id: Self { self }

    /// Zero-based position.
    public var index: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    /// One-based position, for "Step 3 of 12".
    public var number: Int { index + 1 }
    public var next: SetupStep? { index + 1 < Self.allCases.count ? Self.allCases[index + 1] : nil }
    public var previous: SetupStep? { index > 0 ? Self.allCases[index - 1] : nil }

    /// Steps with settings in them: everything between Welcome and All Set.
    public var hasSettings: Bool { self != .welcome && self != .finish }
    public static var settingsSteps: [SetupStep] { allCases.filter(\.hasSettings) }

    public var title: String {
        switch self {
        case .welcome: "Welcome"
        case .basics: "Appearance"
        case .notch: "The Notch"
        case .modules: "Modules"
        case .activities: "Live Activities"
        case .focus: "Focus"
        case .notifications: "Notifications"
        case .accounts: "Accounts"
        case .media: "Music & Weather"
        case .shelf: "Shelf & Clipboard"
        case .privacy: "Privacy & Agents"
        case .finish: "All Set"
        }
    }

    /// An SF Symbol for the step list.
    public var symbol: String {
        switch self {
        case .welcome: "hand.wave"
        case .basics: "paintbrush"
        case .notch: "rectangle.topthird.inset.filled"
        case .modules: "square.grid.2x2"
        case .activities: "dot.radiowaves.left.and.right"
        case .focus: "timer"
        case .notifications: "bell.badge"
        case .accounts: "person.crop.circle"
        case .media: "music.note"
        case .shelf: "tray"
        case .privacy: "hand.raised"
        case .finish: "checkmark.seal"
        }
    }
}

/// Where the person is in the walkthrough. Saved after every move so quitting mid-way resumes at the same step.
public struct SetupProgress: Codable, Equatable, Sendable {
    public enum StepState: Equatable, Sendable { case current, completed, skipped, visited, upcoming }

    public var current: SetupStep = .welcome
    public var visited: Set<SetupStep> = [.welcome]
    public var completed: Set<SetupStep> = []
    public var skipped: Set<SetupStep> = []
    /// How many launches opened the walkthrough by themselves.
    public var automaticShows = 0
    /// The person reached the end, or chose Skip Setup.
    public var finished = false
    /// The window was opened while the menu bar offered it, so the New chip has done its job (ADR 0027).
    public var offerOpened = false

    public init() {}

    public mutating func go(to step: SetupStep) {
        current = step
        visited.insert(step)
    }

    /// Continue: the current step counts as done and the next one opens. Returns the new step, or nil at the end.
    @discardableResult
    public mutating func advance() -> SetupStep? {
        if current.hasSettings {
            completed.insert(current)
            skipped.remove(current)
        }
        guard let next = current.next else { return nil }
        go(to: next)
        return next
    }

    /// Skip: the current step is left as it was and marked skipped, unless it was already completed.
    @discardableResult
    public mutating func skip() -> SetupStep? {
        if current.hasSettings && !completed.contains(current) { skipped.insert(current) }
        guard let next = current.next else { return nil }
        go(to: next)
        return next
    }

    @discardableResult
    public mutating func back() -> SetupStep? {
        guard let previous = current.previous else { return nil }
        go(to: previous)
        return previous
    }

    /// Skip Setup from Welcome: every step not yet completed is skipped and the walkthrough won't open by itself again.
    public mutating func skipRemaining() {
        for step in SetupStep.settingsSteps where !completed.contains(step) { skipped.insert(step) }
        finished = true
    }

    /// Start using Eave from All Set.
    public mutating func finish() {
        completed.insert(.finish)
        finished = true
    }

    /// Run Setup Again: back to Welcome, keeping what was completed so the list still shows it.
    public mutating func restart() {
        go(to: .welcome)
    }

    public func state(of step: SetupStep) -> StepState {
        if step == current { return .current }
        if completed.contains(step) { return .completed }
        if skipped.contains(step) { return .skipped }
        if visited.contains(step) { return .visited }
        return .upcoming
    }

    /// The progress bar: how far through the steps the current one is, from 0 on Welcome to 1 on All Set.
    public var fraction: Double {
        Double(current.index) / Double(max(1, SetupStep.allCases.count - 1))
    }

    // Decoding drops step names this version doesn't know, so a newer release's progress never breaks an older one.
    private enum CodingKeys: String, CodingKey { case current, visited, completed, skipped, automaticShows, finished, offerOpened }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func steps(_ key: CodingKeys) throws -> Set<SetupStep> {
            Set(try container.decodeIfPresent([String].self, forKey: key)?.compactMap(SetupStep.init(rawValue:)) ?? [])
        }
        current = try container.decodeIfPresent(String.self, forKey: .current).flatMap(SetupStep.init(rawValue:)) ?? .welcome
        visited = try steps(.visited).union([current])
        completed = try steps(.completed)
        skipped = try steps(.skipped).subtracting(completed)
        automaticShows = try container.decodeIfPresent(Int.self, forKey: .automaticShows) ?? 0
        finished = try container.decodeIfPresent(Bool.self, forKey: .finished) ?? false
        offerOpened = try container.decodeIfPresent(Bool.self, forKey: .offerOpened) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(current.rawValue, forKey: .current)
        try container.encode(visited.map(\.rawValue).sorted(), forKey: .visited)
        try container.encode(completed.map(\.rawValue).sorted(), forKey: .completed)
        try container.encode(skipped.map(\.rawValue).sorted(), forKey: .skipped)
        try container.encode(automaticShows, forKey: .automaticShows)
        try container.encode(finished, forKey: .finished)
        try container.encode(offerOpened, forKey: .offerOpened)
    }
}

/// Whether this Mac had used Eave before the release that added the walkthrough.
public enum SetupInstall: String, Codable, Sendable {
    case fresh, existing
}

/// What a launch does with the walkthrough.
public enum SetupLaunchAction: Equatable, Sendable {
    /// Open the setup window.
    case show
    /// Don't open it, but highlight Set Up Eave… in the menu bar extra.
    case offer
    case none
}

public enum SetupLaunchPolicy {
    /// A fresh install that keeps closing the walkthrough stops seeing it after this many launches.
    public static let maximumAutomaticShows = 3

    /// Defaults key prefixes that only an install that has run Eave writes.
    public static let priorUsePrefixes = [
        "notch.", "workspace.", "command-bar.", "menu-bar.", "today.", "focus.", "reminders.", "collection-access.",
        "calendar-account", "additional-calendar-accounts.",
    ]

    /// Prior use: any Eave preference key, or the local store on disk.
    public static func hasPriorUse(keys: some Sequence<String>, storeExists: Bool) -> Bool {
        storeExists || keys.contains { key in priorUsePrefixes.contains { key.hasPrefix($0) } }
    }

    public static func decide(install: SetupInstall, progress: SetupProgress?, completedVersion: String?) -> SetupLaunchAction {
        if completedVersion != nil || progress?.finished == true { return .none }
        // The offer lasts until the window is opened from it, on this launch or an earlier one.
        let offer: SetupLaunchAction = progress?.offerOpened == true ? .none : .offer
        switch install {
        case .fresh:
            return (progress?.automaticShows ?? 0) < maximumAutomaticShows ? .show : offer
        case .existing:
            return offer
        }
    }
}

/// Saved walkthrough state in `UserDefaults`. Inject a suite in tests.
public struct SetupStore {
    public static let progressKey = "setup.progress.v1"
    public static let completedVersionKey = "setup.completedVersion"
    public static let installKey = "setup.install"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public var progress: SetupProgress? {
        defaults.data(forKey: Self.progressKey).flatMap { try? JSONDecoder().decode(SetupProgress.self, from: $0) }
    }

    public func save(_ progress: SetupProgress) {
        guard let data = try? JSONEncoder().encode(progress) else { return }
        defaults.set(data, forKey: Self.progressKey)
    }

    public var completedVersion: String? { defaults.string(forKey: Self.completedVersionKey) }

    public func markCompleted(version: String) {
        defaults.set(version, forKey: Self.completedVersionKey)
    }

    public var install: SetupInstall? { defaults.string(forKey: Self.installKey).flatMap(SetupInstall.init(rawValue:)) }

    /// Decides once whether this install is fresh, and remembers it. Call before anything else writes preferences on
    /// launch: `keys` are the app's own persistent defaults keys, and `storeExists` says whether the local store is on disk.
    @discardableResult
    public func resolveInstall(keys: some Sequence<String>, storeExists: Bool) -> SetupInstall {
        if let install { return install }
        let resolved: SetupInstall = SetupLaunchPolicy.hasPriorUse(keys: keys, storeExists: storeExists) ? .existing : .fresh
        defaults.set(resolved.rawValue, forKey: Self.installKey)
        return resolved
    }

    public func launchAction() -> SetupLaunchAction {
        SetupLaunchPolicy.decide(install: install ?? .existing, progress: progress, completedVersion: completedVersion)
    }

    /// Counts an automatic opening, so a walkthrough closed every launch stops opening by itself.
    public func recordAutomaticShow() {
        var progress = progress ?? SetupProgress()
        progress.automaticShows += 1
        save(progress)
    }
}

// MARK: Summary

/// What the All Set screen reads from the live settings.
public struct SetupFacts: Equatable, Sendable {
    public enum Permission: Equatable, Sendable { case allowed, denied, notAsked }

    public var appearance = "System"
    public var commandShortcut = "Off"
    public var notchEnabled = false
    public var visibleModules: [String] = []
    public var peeks = true
    public var liveActivities = 0
    public var focusMinutes = 25
    public var pomodoroRounds = 4
    public var notifications = Permission.notAsked
    public var nudges = 0
    public var googleTasks = false
    public var googleCalendar = false
    public var canvas = false
    public var reminders = Permission.notAsked
    public var weather = false
    public var musicPlayer = "Automatic"
    public var clipboard = false
    public var shelfRetention = "3 days"
    public var hideFromCapture = true
    public var touchID = false
    public var claudeUsage = false

    public init() {}
}

/// One line on All Set: what a step turned on, with a Change link back to it.
public struct SetupSummaryItem: Identifiable, Equatable, Sendable {
    public enum Tone: Equatable, Sendable { case on, off, attention, skipped }

    public let step: SetupStep
    public let value: String
    public let tone: Tone
    public var id: SetupStep { step }
}

public enum SetupSummary {
    public static func items(_ facts: SetupFacts, progress: SetupProgress) -> [SetupSummaryItem] {
        SetupStep.settingsSteps.map { step in
            let (value, tone) = line(step, facts)
            // A skipped step says so. It keeps its tone when something there is on, so the check mark stays honest.
            guard progress.skipped.contains(step) else { return SetupSummaryItem(step: step, value: value, tone: tone) }
            return SetupSummaryItem(step: step, value: "Skipped · " + value, tone: tone == .on ? .on : .skipped)
        }
    }

    private static func line(_ step: SetupStep, _ facts: SetupFacts) -> (String, SetupSummaryItem.Tone) {
        switch step {
        case .basics:
            return ("\(facts.appearance) appearance · Command bar \(facts.commandShortcut)", .on)
        case .notch:
            return facts.notchEnabled ? ("On", .on) : ("Off", .off)
        case .modules:
            let count = facts.visibleModules.count
            guard count > 0 else { return ("No modules shown", .attention) }
            let names = facts.visibleModules.prefix(3).joined(separator: ", ")
            return (count > 3 ? "\(names) and \(count - 3) more" : names, facts.notchEnabled ? .on : .off)
        case .activities:
            let activities = facts.liveActivities == 1 ? "1 live activity" : "\(facts.liveActivities) live activities"
            return ("\(activities) · Peeks \(facts.peeks ? "on" : "off")", facts.notchEnabled ? .on : .off)
        case .focus:
            return ("\(facts.focusMinutes) min focus · \(facts.pomodoroRounds) Pomodoro rounds", .on)
        case .notifications:
            switch facts.notifications {
            case .allowed: return (facts.nudges == 1 ? "Allowed · 1 nudge" : "Allowed · \(facts.nudges) nudges", .on)
            case .denied: return ("Off in System Settings", .attention)
            case .notAsked: return ("Not allowed yet", .off)
            }
        case .accounts:
            var connected: [String] = []
            if facts.googleTasks { connected.append("Google Tasks") }
            if facts.googleCalendar { connected.append("Google Calendar") }
            if facts.canvas { connected.append("Canvas") }
            if facts.reminders == .allowed { connected.append("Reminders") }
            return connected.isEmpty ? ("Nothing connected", .off) : (connected.joined(separator: ", "), .on)
        case .media:
            // On when either half of the step is: the Music module is shown or the forecast is on.
            let music = facts.notchEnabled && facts.visibleModules.contains("Music")
            return ("\(facts.musicPlayer) player · Weather \(facts.weather ? "on" : "off")",
                    music || facts.weather ? .on : .off)
        case .shelf:
            let shelf = facts.notchEnabled && facts.visibleModules.contains("Shelf")
            return ("Shelf \(facts.shelfRetention) · Clipboard history \(facts.clipboard ? "on" : "off")",
                    shelf || facts.clipboard ? .on : .off)
        case .privacy:
            var parts = [facts.hideFromCapture ? "Hidden from screenshots" : "Visible in screenshots"]
            if facts.touchID { parts.append("Touch ID") }
            if facts.claudeUsage { parts.append("Claude Code usage") }
            return (parts.joined(separator: " · "), .on)
        case .welcome, .finish:
            return ("", .on)
        }
    }
}
