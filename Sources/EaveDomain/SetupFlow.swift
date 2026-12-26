import Foundation

// First-run setup (ADR 0027): the quick start and Customize More step order, saved progress, the launch policy and the
// final summary. Pure logic with injected defaults so tests never touch the real domain. The app's setup window
// (SetupWindow.swift) binds every control to the real settings storage; nothing here stores a setting.

/// The setup's steps. A short quick start runs Welcome → Your Notch → Google → Add More → Quick Tour → All Set; the
/// optional Customize More path holds the detailed per-setting steps and returns to All Set.
public enum SetupStep: String, CaseIterable, Codable, Sendable, Identifiable {
    // Quick start
    case welcome, notch, google, extras, tour, finish
    // Customize more
    case basics, notchOptions, modules, activities, focus, notifications, accounts, media, shelf, privacy

    /// Which path a step belongs to.
    public enum Path: Sendable { case quickStart, customize }

    public static let quickStart: [SetupStep] = [.welcome, .notch, .google, .extras, .tour, .finish]
    public static let customize: [SetupStep] = [.basics, .notchOptions, .modules, .activities, .focus, .notifications,
                                                .accounts, .media, .shelf, .privacy]

    public var id: Self { self }
    public var path: Path { Self.quickStart.contains(self) ? .quickStart : .customize }
    private var steps: [SetupStep] { path == .quickStart ? Self.quickStart : Self.customize }

    /// Zero-based position within its path.
    public var index: Int { steps.firstIndex(of: self) ?? 0 }
    /// One-based position within its path, for "Step 3 of 10".
    public var number: Int { index + 1 }
    /// The next step. The last Customize step returns to All Set.
    public var next: SetupStep? {
        if index + 1 < steps.count { return steps[index + 1] }
        return path == .customize ? .finish : nil
    }
    /// The previous step. The first Customize step goes back to All Set, where the path starts.
    public var previous: SetupStep? {
        if index > 0 { return steps[index - 1] }
        return path == .customize ? .finish : nil
    }

    /// Steps with settings in them: everything but Welcome, the tour and All Set.
    public var hasSettings: Bool { self != .welcome && self != .tour && self != .finish }
    public static var settingsSteps: [SetupStep] { allCases.filter(\.hasSettings) }
    /// The quick start's settings steps, the ones Skip on Welcome marks skipped.
    public static var quickSettingsSteps: [SetupStep] { quickStart.filter(\.hasSettings) }

    public var title: String {
        switch self {
        case .welcome: "Welcome"
        case .notch: "Your Notch"
        case .google: "Google"
        case .extras: "Add More"
        case .tour: "Quick Tour"
        case .finish: "All Set"
        case .basics: "Appearance"
        case .notchOptions: "Notch Behavior"
        case .modules: "Modules"
        case .activities: "Live Activities"
        case .focus: "Focus"
        case .notifications: "Notifications"
        case .accounts: "Accounts"
        case .media: "Music & Weather"
        case .shelf: "Shelf & Clipboard"
        case .privacy: "Privacy & Agents"
        }
    }

    /// An SF Symbol for the step.
    public var symbol: String {
        switch self {
        case .welcome: "hand.wave"
        case .notch: "rectangle.topthird.inset.filled"
        case .google: "person.crop.circle.badge.checkmark"
        case .extras: "plus.square.on.square"
        case .tour: "hand.point.up.left"
        case .finish: "checkmark.seal"
        case .basics: "paintbrush"
        case .notchOptions: "slider.horizontal.3"
        case .modules: "square.grid.2x2"
        case .activities: "dot.radiowaves.left.and.right"
        case .focus: "timer"
        case .notifications: "bell.badge"
        case .accounts: "person.crop.circle"
        case .media: "music.note"
        case .shelf: "tray"
        case .privacy: "hand.raised"
        }
    }

    /// Where a step saved by the 12-step walkthrough (`setup.progress.v1`) resumes in this version.
    static func migratingV1(_ raw: String) -> SetupStep {
        switch raw {
        case "notch", "modules", "activities", "basics": .notch
        case "accounts": .google
        case "focus", "notifications", "media", "shelf", "privacy": .extras
        case "finish": .finish
        default: .welcome
        }
    }
}

/// The optional cards on Add More. Nothing here is required, and each card asks for its permission only when its own
/// button is pressed.
public enum SetupExtra: String, CaseIterable, Sendable, Identifiable {
    case canvas, reminders, notifications, weather, music

    public var id: Self { self }

    public var title: String {
        switch self {
        case .canvas: "Canvas"
        case .reminders: "Apple Reminders"
        case .notifications: "Notifications"
        case .weather: "Weather"
        case .music: "Music"
        }
    }

    public var detail: String {
        switch self {
        case .canvas: "Assignments and due dates from your school"
        case .reminders: "Your Reminders lists beside your tasks"
        case .notifications: "Meeting alerts, focus endings and nudges"
        case .weather: "The forecast beside today’s schedule"
        case .music: "Control what’s playing from the notch"
        }
    }

    public var symbol: String {
        switch self {
        case .canvas: "graduationcap.fill"
        case .reminders: "list.bullet.circle.fill"
        case .notifications: "bell.badge.fill"
        case .weather: "sun.max.fill"
        case .music: "music.note"
        }
    }
}

/// The quick tour's stops, in order: what to try once setup closes.
public enum SetupTourStop: String, CaseIterable, Sendable, Identifiable {
    case hover, pin, swipe, commandBar, menuBar

    public var id: Self { self }

    public var title: String {
        switch self {
        case .hover: "Hover the notch"
        case .pin: "Click to pin it open"
        case .swipe: "Swipe to change track"
        case .commandBar: "Open the command bar"
        case .menuBar: "Find Eave in the menu bar"
        }
    }

    public var detail: String {
        switch self {
        case .hover: "Rest the pointer on the notch and it opens."
        case .pin: "A click keeps it open while you work. Click again to close."
        case .swipe: "Swipe sideways on the open notch to skip a song or switch modules."
        case .commandBar: "Search, add tasks and start timers from any app."
        case .menuBar: "Today, the timer and Settings are one click away."
        }
    }

    public var symbol: String {
        switch self {
        case .hover: "cursorarrow.motionlines"
        case .pin: "pin.fill"
        case .swipe: "hand.draw"
        case .commandBar: "command"
        case .menuBar: "menubar.rectangle"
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

    /// Skip from Welcome: every quick-start step not yet completed is skipped and setup won't open by itself again.
    public mutating func skipRemaining() {
        for step in SetupStep.quickSettingsSteps where !completed.contains(step) { skipped.insert(step) }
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

    /// The progress bar: how far through its path the current step is. The quick start runs from 0 on Welcome to 1 on
    /// All Set; Customize More runs from just above 0 on its first step to 1 on its last.
    public var fraction: Double {
        switch current.path {
        case .quickStart: Double(current.index) / Double(max(1, SetupStep.quickStart.count - 1))
        case .customize: Double(current.number) / Double(SetupStep.customize.count)
        }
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

    /// Progress saved by the 12-step walkthrough (`setup.progress.v1`). Launch counts, the offer and whether it
    /// finished carry over, step marks keep the names this version still has, and the current step maps to where the
    /// quick start covers it.
    public init(migratingV1 data: Data) throws {
        self = try JSONDecoder().decode(SetupProgress.self, from: data)
        let container = try JSONDecoder().decode(LegacyCurrent.self, from: data)
        current = container.current.map(SetupStep.migratingV1) ?? .welcome
        visited.insert(current)
        // v1's "notch" step held every notch option; this version's Notch Behavior step is its counterpart, while the
        // quick start's Your Notch step is new.
        if completed.remove(.notch) != nil { completed.insert(.notchOptions) }
        if skipped.remove(.notch) != nil { skipped.insert(.notchOptions) }
    }

    private struct LegacyCurrent: Decodable { let current: String? }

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
    public static let progressKey = "setup.progress.v2"
    /// The 12-step walkthrough's progress, read once to migrate and left in place for older versions.
    public static let legacyProgressKey = "setup.progress.v1"
    public static let completedVersionKey = "setup.completedVersion"
    public static let installKey = "setup.install"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// Saved progress, migrating `setup.progress.v1` into `setup.progress.v2` the first time it's read.
    public var progress: SetupProgress? {
        if let data = defaults.data(forKey: Self.progressKey) {
            return try? JSONDecoder().decode(SetupProgress.self, from: data)
        }
        guard let legacy = defaults.data(forKey: Self.legacyProgressKey),
              let migrated = try? SetupProgress(migratingV1: legacy) else { return nil }
        save(migrated)
        return migrated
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

    public var notchEnabled = false
    public var googleTasks = false
    public var googleCalendar = false
    public var canvas = false
    public var reminders = Permission.notAsked
    public var notifications = Permission.notAsked
    public var weather = false
    public var musicShown = false
    public var musicPlayer = "automatic player"

    public init() {}
}

/// One line on All Set: what the quick start turned on, with a Change link back to its step.
public struct SetupSummaryItem: Identifiable, Equatable, Sendable {
    public enum Line: String, CaseIterable, Sendable { case notch, google, canvas, reminders, notifications, weather, music }
    public enum Tone: Equatable, Sendable { case on, off, attention, skipped }

    public let line: Line
    public let title: String
    public let value: String
    public let tone: Tone
    /// The step that changes this line.
    public let step: SetupStep
    public var id: Line { line }
}

public enum SetupSummary {
    public static func items(_ facts: SetupFacts, progress: SetupProgress) -> [SetupSummaryItem] {
        SetupSummaryItem.Line.allCases.map { line in
            let (title, step, value, tone) = describe(line, facts)
            // A skipped step that stayed off says so. Anything that's on keeps its check, so the summary stays honest.
            guard progress.skipped.contains(step), tone != .on else {
                return SetupSummaryItem(line: line, title: title, value: value, tone: tone, step: step)
            }
            return SetupSummaryItem(line: line, title: title, value: "Skipped", tone: .skipped, step: step)
        }
    }

    private static func describe(_ line: SetupSummaryItem.Line, _ facts: SetupFacts)
        -> (String, SetupStep, String, SetupSummaryItem.Tone) {
        func permission(_ value: SetupFacts.Permission) -> (String, SetupSummaryItem.Tone) {
            switch value {
            case .allowed: ("Allowed", .on)
            case .denied: ("Off in System Settings", .attention)
            case .notAsked: ("Not added", .off)
            }
        }
        switch line {
        case .notch:
            return ("Notch", .notch, facts.notchEnabled ? "On · opens on hover" : "Off", facts.notchEnabled ? .on : .off)
        case .google:
            let connected = [facts.googleTasks ? "Tasks" : nil, facts.googleCalendar ? "Calendar" : nil].compactMap { $0 }
            return ("Google", .google, connected.isEmpty ? "Not connected" : connected.joined(separator: " and ") + " connected",
                    connected.isEmpty ? .off : .on)
        case .canvas:
            return ("Canvas", .extras, facts.canvas ? "Connected" : "Not added", facts.canvas ? .on : .off)
        case .reminders:
            let (value, tone) = permission(facts.reminders)
            return ("Reminders", .extras, value, tone)
        case .notifications:
            let (value, tone) = permission(facts.notifications)
            return ("Notifications", .extras, value, tone)
        case .weather:
            return ("Weather", .extras, facts.weather ? "On" : "Off", facts.weather ? .on : .off)
        case .music:
            return ("Music", .extras, facts.musicShown ? "On · \(facts.musicPlayer)" : "Hidden", facts.musicShown ? .on : .off)
        }
    }
}
