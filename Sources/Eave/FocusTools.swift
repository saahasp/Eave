import AppKit
import Darwin
import Foundation
import IOKit.pwr_mgt
import EaveDomain
import Observation
import Synchronization
import SwiftUI

// Owner: focus tools stream (Eave 2.6 · Notch Platform). Stopwatch, keep-awake and focus automation for the Focus
// module. Keep-awake must use a public IOKit power assertion and release it on stop.
//
// The pure parts (stopwatch math, keep-awake decisions, automation transitions, the mini chart) live in
// EaveDomain/NotchFocusTools.swift. This file holds the service, its platform adapters, the closed-tab provider and
// the views the Focus module and Settings use.

/// Which tool the Focus module shows.
enum FocusTool: String, Sendable {
    case timer, stopwatch
}

/// The mini chart and streak for the Focus module, loaded from focus history when the module appears.
struct FocusToolsInsights: Equatable {
    let chart: FocusMiniChart
    let streak: FocusStreak
}

/// What the insights depend on. They reload only when one of these changes, never on a timer.
struct FocusToolsInsightsKey: Equatable {
    let restored: Bool
    let count: Int?
    let today: FocusDaySummary?
    let goal: Int?
    let day: Date
}

/// Focus tools: stopwatch, keep-awake and focus automation. Created by `NotchController`; reach it as `controller.focusTools`. Keep `init` free of side effects and start
/// work in `notchDidStart()` (see `NotchService`).
@Observable @MainActor
final class FocusTools: NotchService {
    static let stopwatchKey = "notch.focusTools.stopwatch"
    static let automationStateKey = "notch.focusTools.automationInFocus"

    /// The tool the Focus module shows. Kept while the notch closes and reopens.
    var tool: FocusTool = .timer
    private(set) var stopwatch: Stopwatch
    /// The manual keep-awake session, if one is on.
    private(set) var keepAwakeSession: KeepAwakeSession?
    /// Why the power assertion is held right now. Nil when it isn't.
    private(set) var keepAwakeReason: KeepAwakeReason?
    /// macOS refused the power assertion.
    private(set) var keepAwakeFailed = false
    /// The most recent automation result, for Settings. Never logged.
    private(set) var automationStatus: String?
    /// Shortcut names from `shortcuts list`. Nil until listed, or when listing isn't available.
    private(set) var availableShortcuts: [String]?
    private(set) var insights: FocusToolsInsights?

    @ObservationIgnored private let model: ProductivityModel
    @ObservationIgnored private let preferences: NotchFocusToolsPreferences
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let clock: StopwatchClock
    @ObservationIgnored private let power: any KeepAwakeAsserting
    @ObservationIgnored private let shortcuts: any ShortcutRunning
    @ObservationIgnored private var started = false
    @ObservationIgnored private var tracker: FocusAutomationTracker
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var expiryDate: Date?
    @ObservationIgnored private var automation: Task<Void, Never>?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var insightsKey: FocusToolsInsightsKey?
    @ObservationIgnored private var insightsGeneration = 0

    convenience init(context: NotchContext) {
        self.init(model: context.model, preferences: context.settings.focusTools)
    }

    /// Reads saved state only. Nothing starts until ``notchDidStart()``.
    init(model: ProductivityModel, preferences: NotchFocusToolsPreferences, defaults: UserDefaults = .standard,
         clock: StopwatchClock = StopwatchClock(), power: any KeepAwakeAsserting = PowerAssertion(),
         shortcuts: any ShortcutRunning = SystemShortcutRunner()) {
        self.model = model
        self.preferences = preferences
        self.defaults = defaults
        self.clock = clock
        self.power = power
        self.shortcuts = shortcuts
        stopwatch = defaults.data(forKey: Self.stopwatchKey)
            .flatMap { try? JSONDecoder().decode(Stopwatch.self, from: $0) } ?? Stopwatch()
        tracker = FocusAutomationTracker(persisted: defaults.object(forKey: Self.automationStateKey) as? Bool)
    }

    func notchDidStart() {
        guard !started else { return }
        started = true
        let center = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        // Wake and clock changes can pass a keep-awake end while the expiry task waits.
        observers = [
            workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateKeepAwake() }
            },
            center.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateKeepAwake() }
            },
        ]
        observeTimer()
        timerChanged()
    }

    func notchDidStop() {
        started = false
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observers = []
        expiry?.cancel()
        expiry = nil
        expiryDate = nil
        power.release()
        keepAwakeReason = nil
    }

    // MARK: Timer observation

    /// Follows the focus timer's phase for automations and the automatic keep-awake mode. Event-driven: it re-arms
    /// after each change and never polls.
    private func observeTimer() {
        guard started else { return }
        withObservationTracking {
            _ = (model.hasRestoredLocalState, model.state.timer.phase, model.state.timer.interval)
            _ = (preferences.keepAwakeDuringFocus, preferences.keepAwakeSystemOnly)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.started else { return }
                self.timerChanged()
                self.observeTimer()
            }
        }
    }

    private func timerChanged() {
        if model.hasRestoredLocalState {
            let timer = model.state.timer
            let before = tracker.inFocus
            let event = tracker.observe(phase: timer.phase, interval: timer.interval)
            if tracker.inFocus != before { defaults.set(tracker.inFocus, forKey: Self.automationStateKey) }
            if let event { runAutomation(for: event) }
        }
        updateKeepAwake()
    }

    // MARK: Stopwatch

    func sample() -> TimerSample { clock.sample() }

    func stopwatchElapsed() -> TimeInterval { stopwatch.elapsed(at: clock.sample()) }

    func startStopwatch() { editStopwatch { $0.start(at: $1) } }
    func pauseStopwatch() { editStopwatch { $0.pause(at: $1) } }
    func lapStopwatch() { editStopwatch { $0.lap(at: $1) } }
    func resetStopwatch() { editStopwatch { watch, _ in watch.reset() } }

    private func editStopwatch(_ edit: (inout Stopwatch, TimerSample) -> Void) {
        var next = stopwatch
        edit(&next, clock.sample())
        guard next != stopwatch else { return }
        stopwatch = next
        if next.isIdle {
            defaults.removeObject(forKey: Self.stopwatchKey)
        } else if let data = try? JSONEncoder().encode(next) {
            defaults.set(data, forKey: Self.stopwatchKey)
        }
    }

    // MARK: Keep awake

    var keepsAwake: Bool { keepAwakeReason != nil }

    /// Starts a manual session, replacing any current one. Returns false when the request is out of range.
    @discardableResult
    func keepAwake(_ request: KeepAwakeRequest) -> Bool {
        guard let session = KeepAwakeSession(request, now: .now) else { return false }
        keepAwakeSession = session
        updateKeepAwake()
        return true
    }

    func stopKeepingAwake() {
        keepAwakeSession = nil
        updateKeepAwake()
    }

    /// Render gallery only: shows a manual session as held without creating a power assertion. The app never calls it.
    func showPreview(keepAwake request: KeepAwakeRequest) {
        keepAwakeSession = KeepAwakeSession(request, now: .now)
        keepAwakeReason = keepAwakeSession == nil ? nil : .manual
    }

    private func updateKeepAwake() {
        let now = Date.now
        let decision = KeepAwakePlanner.decide(
            session: keepAwakeSession, duringFocus: preferences.keepAwakeDuringFocus,
            timerRunning: model.hasRestoredLocalState && model.state.timer.phase == .running, now: now
        )
        if keepAwakeSession != decision.session { keepAwakeSession = decision.session }
        let reason = started ? decision.reason : nil
        if let reason {
            let held = power.hold(systemOnly: preferences.keepAwakeSystemOnly,
                                  reason: reason == .manual ? "Keep awake from the Eave notch" : "A Eave focus session is running")
            if keepAwakeFailed == held { keepAwakeFailed = !held }
            if keepAwakeReason != (held ? reason : nil) { keepAwakeReason = held ? reason : nil }
        } else {
            power.release()
            if keepAwakeReason != nil { keepAwakeReason = nil }
            if keepAwakeFailed { keepAwakeFailed = false }
        }
        // Any snapshot change re-runs this; the expiry task is replaced only when the end moves.
        let end = started ? decision.nextCheck : nil
        guard end != expiryDate || (end != nil && expiry == nil) else { return }
        expiry?.cancel()
        expiry = nil
        expiryDate = end
        if let end {
            let wait = max(0, end.timeIntervalSince(now))
            expiry = Task { [weak self] in
                // ContinuousClock keeps counting through sleep; wake and clock changes re-check besides.
                try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.expiry = nil
                self.expiryDate = nil
                self.updateKeepAwake()
            }
        }
    }

    // MARK: Automation

    private func runAutomation(for event: FocusAutomationEvent) {
        guard preferences.automationsEnabled else { return }
        let raw = event == .focusStarted ? preferences.startShortcut : preferences.endShortcut
        guard let name = ShortcutLink.name(raw) else { return }
        // One run at a time, in transition order, so a quick start and stop can't arrive reversed.
        let previous = automation
        automation = Task { [weak self, shortcuts] in
            await previous?.value
            let outcome = await shortcuts.run(name)
            self?.recordAutomation(outcome, name: name)
        }
    }

    private func recordAutomation(_ outcome: ShortcutRunOutcome, name: String) {
        let time = Date.now.formatted(date: .omitted, time: .shortened)
        automationStatus = switch outcome {
        case .ran: "Ran “\(name)” at \(time)."
        case .opened: "Asked Shortcuts to run “\(name)” at \(time)."
        case .failed: "Couldn’t run “\(name)” at \(time). Check the name in Shortcuts."
        }
    }

    /// Lists shortcuts for the Settings picker. Leaves the list nil when `shortcuts list` isn't available.
    func listShortcuts() async {
        guard let names = await shortcuts.list() else { return }
        if availableShortcuts != names { availableShortcuts = names }
    }

    // MARK: Insights

    /// Loads the mini chart and streak once per key: when the module appears and when today's total, the goal or the
    /// day changes.
    func loadInsights(_ key: FocusToolsInsightsKey) async {
        guard key.restored, key != insightsKey else { return }
        insightsGeneration += 1
        let generation = insightsGeneration
        let now = Date.now
        let calendar = Calendar.autoupdatingCurrent
        guard let week = FocusAnalytics.week(from: now, calendar: calendar),
              let streakRange = FocusAnalytics.streakRange(now: now, calendar: calendar),
              let entries = await model.loadFocusHistory(endingIn: FocusMiniChart.readRange(week: week, streak: streakRange)),
              generation == insightsGeneration else { return }
        let report = FocusAnalytics.report(entries, week: week, calendar: calendar, now: now, goalMinutes: key.goal)
        let threshold = key.goal.map { TimeInterval($0 * 60) } ?? FocusAnalytics.defaultStreakThreshold
        let streak = FocusAnalytics.streak(entries, calendar: calendar, now: now, thresholdSeconds: threshold,
                                           window: streakRange)
        let next = FocusToolsInsights(chart: FocusMiniChart(report: report, calendar: calendar), streak: streak)
        insightsKey = key
        if insights != next { insights = next }
    }
}

// MARK: Platform adapters

/// Monotonic and wall time with the boot identity, the same sources as the focus timer's clock.
struct StopwatchClock: Sendable {
    private let bootID: String
    private let secondsPerTick: Double

    init() {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        secondsPerTick = Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
        var size = 0
        if sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 {
            var value = [UInt8](repeating: 0, count: size)
            if sysctlbyname("kern.bootsessionuuid", &value, &size, nil, 0) == 0,
               let identifier = String(bytes: value.prefix { $0 != 0 }, encoding: .utf8), !identifier.isEmpty {
                bootID = identifier
                return
            }
        }
        // Without a boot identity the stopwatch measures from its wall anchors.
        bootID = ""
    }

    func sample() -> TimerSample {
        TimerSample(wallTime: .now, elapsedTime: Double(mach_continuous_time()) * secondsPerTick, bootID: bootID)
    }
}

/// Holds one power assertion. Injectable so tests and previews never touch power management.
@MainActor
protocol KeepAwakeAsserting: AnyObject {
    /// Holds, or keeps holding, the assertion of the requested kind. False when macOS refuses it.
    func hold(systemOnly: Bool, reason: String) -> Bool
    func release()
}

/// `IOPMAssertionCreateWithName`: prevents idle display sleep, or with `systemOnly` only idle system sleep. macOS also
/// drops the assertion if Eave exits.
@MainActor
final class PowerAssertion: KeepAwakeAsserting {
    private var assertion: IOPMAssertionID = IOPMAssertionID(0)
    private var systemOnly: Bool?

    func hold(systemOnly: Bool, reason: String) -> Bool {
        if self.systemOnly == systemOnly, assertion != 0 { return true }
        release()
        let type = systemOnly ? kIOPMAssertionTypePreventUserIdleSystemSleep : kIOPMAssertionTypePreventUserIdleDisplaySleep
        var id = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 reason as CFString, &id)
        guard result == kIOReturnSuccess else { return false }
        assertion = id
        self.systemOnly = systemOnly
        return true
    }

    func release() {
        if assertion != 0 { IOPMAssertionRelease(assertion) }
        assertion = 0
        systemOnly = nil
    }
}

enum ShortcutRunOutcome: Sendable, Equatable {
    /// `shortcuts run` finished, or was still running after a minute.
    case ran
    /// The sandbox blocked the command line, so the `shortcuts://` URL was opened instead.
    case opened
    case failed
}

protocol ShortcutRunning: Sendable {
    func list() async -> [String]?
    func run(_ name: String) async -> ShortcutRunOutcome
}

/// Runs shortcuts with `/usr/bin/shortcuts` when the sandbox allows it, otherwise through the `shortcuts://` URL.
///
/// The first use probes `shortcuts list` once. If the command line works, every run uses it and a failed run stays
/// failed. If it doesn't, every run opens the URL. Never both for one run, so a shortcut can't run twice.
actor SystemShortcutRunner: ShortcutRunning {
    private var commandLine: Bool?

    func list() async -> [String]? {
        let result = await ShortcutsCommand.execute(["list"], timeout: .seconds(10))
        guard case .exited(0, let output) = result else {
            if commandLine == nil { commandLine = false }
            return nil
        }
        commandLine = true
        return ShortcutLink.parseList(output)
    }

    func run(_ name: String) async -> ShortcutRunOutcome {
        if commandLine == nil { _ = await list() }
        if commandLine == true {
            switch await ShortcutsCommand.execute(["run", name], timeout: .seconds(60)) {
            case .exited(0, _), .timedOut: return .ran
            case .exited, .unavailable: return .failed
            }
        }
        guard let url = ShortcutLink.runURL(name) else { return .failed }
        return await Self.open(url) ? .opened : .failed
    }

    @MainActor private static func open(_ url: URL) async -> Bool {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        return (try? await NSWorkspace.shared.open(url, configuration: configuration)) != nil
    }
}

private enum ShortcutsCommand {
    enum Result: Sendable {
        case exited(Int32, String)
        case timedOut
        case unavailable
    }

    /// Runs `/usr/bin/shortcuts`. Output is read only for parsing and is never logged.
    static func execute(_ arguments: [String], timeout: Duration) async -> Result {
        await withCheckedContinuation { (continuation: CheckedContinuation<Result, Never>) in
            let state = Mutex<(resumed: Bool, output: Data)>((false, Data()))
            let finish: @Sendable (Result) -> Void = { result in
                let first = state.withLock { value in
                    defer { value.resumed = true }
                    return !value.resumed
                }
                if first { continuation.resume(returning: result) }
            }
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            let reader = pipe.fileHandleForReading
            reader.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil } else { state.withLock { $0.output.append(data) } }
            }
            process.terminationHandler = { process in
                reader.readabilityHandler = nil
                let rest = (try? reader.readToEnd()) ?? Data()
                let data = state.withLock { value in
                    value.output.append(rest)
                    return value.output
                }
                finish(.exited(process.terminationStatus, String(decoding: data, as: UTF8.self)))
            }
            do {
                try process.run()
            } catch {
                reader.readabilityHandler = nil
                finish(.unavailable)
                return
            }
            Task.detached {
                try? await Task.sleep(for: timeout)
                finish(.timedOut)
            }
        }
    }
}

// MARK: Closed-tab activities

/// The running stopwatch (live digits) and a manual keep-awake session (an ambient cup).
@MainActor
final class FocusToolsActivityProvider: NotchActivityProvider {
    let providerID = "eave.focusTools"
    private let tools: FocusTools

    init(tools: FocusTools) { self.tools = tools }

    var activities: [NotchActivity] {
        var result: [NotchActivity] = []
        let watch = tools.stopwatch
        if watch.isRunning, let started = watch.lastStarted {
            result.append(NotchActivity(
                id: "stopwatch", priority: .live, width: .standard,
                leading: .symbol("stopwatch", tint: JColor.focus),
                trailing: .live(NotchLiveContent { [tools] in CompactStopwatchDigits(tools: tools) }),
                detail: "Stopwatch",
                accessibilityLabel: "Stopwatch running, last started at \(started.formatted(date: .omitted, time: .shortened))",
                module: .focus, updated: started
            ))
        }
        if tools.keepAwakeReason == .manual, let session = tools.keepAwakeSession {
            result.append(NotchActivity(
                id: "keepAwake", priority: .ambient, width: .minimal,
                leading: .symbol("cup.and.saucer.fill", tint: JColor.caution),
                detail: session.endsAt.map { "Awake until \($0.formatted(date: .omitted, time: .shortened))" } ?? "Keeping awake",
                accessibilityLabel: KeepAwakeText.status(session),
                module: .focus, updated: session.startedAt, expires: session.endsAt
            ))
        }
        return result
    }
}

/// The closed tab's stopwatch digits, ticking once a second on the elapsed time's own phase while the tab shows.
private struct CompactStopwatchDigits: View {
    let tools: FocusTools

    var body: some View {
        let watch = tools.stopwatch
        let sample = tools.sample()
        let elapsed = watch.elapsed(at: sample)
        // Align ticks to whole elapsed seconds so the digits change on the second.
        let anchor = sample.wallTime.addingTimeInterval(-elapsed.truncatingRemainder(dividingBy: 1))
        TimelineView(.periodic(from: anchor, by: 1)) { _ in
            Text(Stopwatch.text(watch.elapsed(at: tools.sample()), tenths: false))
                .font(.system(.callout, design: .monospaced, weight: .semibold))
                .fixedSize()
        }
    }
}

enum KeepAwakeText {
    static func status(_ session: KeepAwakeSession?, reason: KeepAwakeReason? = .manual) -> String {
        if reason == .focus { return "Keeping your Mac awake during focus" }
        guard let session else { return "Not keeping your Mac awake" }
        guard let end = session.endsAt else { return "Keeping your Mac awake until you stop" }
        let time = end.formatted(date: Calendar.autoupdatingCurrent.isDateInToday(end) ? .omitted : .abbreviated,
                                 time: .shortened)
        return "Keeping your Mac awake until \(time)"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        FocusAnalytics.durationText(seconds)
    }
}

// MARK: Keep-awake controls

/// The cup button in the Focus module: start or stop keep-awake. Also used as the module's right-click menu.
struct KeepAwakeMenuItems: View {
    let tools: FocusTools
    let custom: () -> Void

    var body: some View {
        if tools.keepsAwake {
            Text(KeepAwakeText.status(tools.keepAwakeSession, reason: tools.keepAwakeReason))
            if tools.keepAwakeSession != nil {
                Button("Stop Keeping Awake", systemImage: "cup.and.saucer") { tools.stopKeepingAwake() }
            }
            Divider()
        }
        Button("Keep Awake Indefinitely") { tools.keepAwake(.indefinitely) }
        ForEach(KeepAwakePlanner.presetDurations, id: \.self) { seconds in
            Button("Keep Awake for \(KeepAwakeText.duration(seconds))") { tools.keepAwake(.duration(seconds)) }
        }
        Button("Custom Duration or Time…", action: custom)
    }
}

struct KeepAwakeMenu: View {
    let tools: FocusTools
    let custom: () -> Void

    var body: some View {
        Menu {
            KeepAwakeMenuItems(tools: tools, custom: custom)
        } label: {
            Image(systemName: tools.keepsAwake ? "cup.and.saucer.fill" : "cup.and.saucer")
                .foregroundStyle(tools.keepsAwake ? AnyShapeStyle(JColor.caution) : AnyShapeStyle(.secondary))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Keep awake")
        .accessibilityValue(tools.keepsAwake ? KeepAwakeText.status(tools.keepAwakeSession, reason: tools.keepAwakeReason) : "Off")
        .help(tools.keepsAwake ? KeepAwakeText.status(tools.keepAwakeSession, reason: tools.keepAwakeReason) : "Keep your Mac awake")
    }
}

/// Keep awake for a custom number of minutes, or until a time of day.
struct KeepAwakeCustomEditor: View {
    let tools: FocusTools
    let done: () -> Void
    @State private var untilTime = false
    @State private var minutes = 45
    @State private var time = Date.now.addingTimeInterval(3_600)

    var body: some View {
        VStack(alignment: .leading, spacing: JSpace.s) {
            Text("Keep awake").font(JFont.caption.weight(.semibold)).foregroundStyle(.secondary)
            Picker("Keep awake", selection: $untilTime) {
                Text("For").tag(false)
                Text("Until").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            if untilTime {
                DatePicker("Until", selection: $time, displayedComponents: .hourAndMinute)
                    .labelsHidden().datePickerStyle(.stepperField)
            } else {
                HStack(spacing: JSpace.xs) {
                    TextField("Minutes", value: $minutes, format: .number).labelsHidden().frame(width: 52)
                        .onChange(of: minutes) { _, value in minutes = min(1_440, max(1, value)) }
                    Stepper("Minutes", value: $minutes, in: 1...1_440, step: 15).labelsHidden()
                    Text("min").font(JFont.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button("Keep Awake") {
                    if start() { done() }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .controlSize(.small)
    }

    private func start() -> Bool {
        if untilTime {
            let parts = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute], from: time)
            guard let end = KeepAwakePlanner.nextOccurrence(hour: parts.hour ?? 0, minute: parts.minute ?? 0,
                                                            after: .now, calendar: .autoupdatingCurrent) else { return false }
            return tools.keepAwake(.until(end))
        }
        return tools.keepAwake(.duration(TimeInterval(minutes * 60)))
    }
}

// MARK: Stopwatch

/// The Focus module's stopwatch: elapsed time, controls and laps. Ticks only while it is on screen and running.
struct NotchStopwatchPanel<Header: View, Editor: View>: View {
    let tools: FocusTools
    /// Shows `editor` in place of the controls, such as the keep-awake editor.
    var editing = false
    @ViewBuilder let header: Header
    @ViewBuilder let editor: Editor

    private var watch: Stopwatch { tools.stopwatch }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 14) {
                readout.frame(width: 162, alignment: .leading)
                trailing.frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 8) {
                readout
                trailing
            }
        }
    }

    @ViewBuilder private var trailing: some View {
        if editing { editor } else { controls }
    }

    private var readout: some View {
        VStack(alignment: .leading, spacing: 3) {
            header
            TimelineView(.animation(minimumInterval: 0.1, paused: !watch.isRunning)) { _ in
                let sample = tools.sample()
                VStack(alignment: .leading, spacing: 3) {
                    Text(Stopwatch.text(watch.elapsed(at: sample), tenths: true))
                        .font(JFont.timer(32)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(watch.isIdle ? AnyShapeStyle(.secondary) : AnyShapeStyle(JColor.focus))
                        .accessibilityLabel("Elapsed time")
                        .accessibilityValue(Duration.seconds(Int(watch.elapsed(at: sample))).formatted(.units(width: .wide)))
                    if !watch.lapTotals.isEmpty {
                        Text("Lap \(watch.lapTotals.count + 1) · \(Stopwatch.text(watch.currentLap(at: sample), tenths: true))")
                            .font(JFont.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                            .accessibilityLabel("Lap \(watch.lapTotals.count + 1)")
                    }
                }
            }
            Text(watch.isRunning ? "Running" : watch.isPaused ? "Paused" : "Counts up beside your timer")
                .font(JFont.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if watch.isRunning {
                    Button("Pause", systemImage: "pause.fill", action: tools.pauseStopwatch)
                        .buttonStyle(.borderedProminent).tint(JColor.focus)
                    Button("Lap", systemImage: "flag", action: tools.lapStopwatch)
                        .disabled(watch.lapTotals.count >= Stopwatch.maximumLaps)
                } else {
                    Button(watch.isPaused ? "Resume" : "Start", systemImage: "play.fill", action: tools.startStopwatch)
                        .buttonStyle(.borderedProminent).tint(JColor.focus)
                }
                if !watch.isIdle {
                    Button("Reset", systemImage: "arrow.counterclockwise", action: tools.resetStopwatch)
                        .disabled(watch.isRunning)
                        .help(watch.isRunning ? "Pause to reset" : "Reset the stopwatch")
                }
            }
            .labelStyle(.titleAndIcon)
            .fixedSize()
            if !watch.laps.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(watch.laps) { lap in
                            HStack {
                                Text("Lap \(lap.number)").foregroundStyle(.secondary)
                                Spacer()
                                Text(Stopwatch.text(lap.split, tenths: true))
                                Text(Stopwatch.text(lap.total, tenths: true)).foregroundStyle(.secondary)
                                    .frame(minWidth: 58, alignment: .trailing)
                            }
                            .font(JFont.caption.monospacedDigit())
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Lap \(lap.number), \(Duration.seconds(Int(lap.split)).formatted(.units(width: .wide)))")
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 54)
            }
        }
        .controlSize(.small)
    }
}

// MARK: Preferences and settings

/// Focus tools preferences. Add properties here, stored under "notch.focusTools.<name>" in UserDefaults.standard.
@Observable @MainActor
final class NotchFocusToolsPreferences {
    @ObservationIgnored private let defaults = UserDefaults.standard

    /// Keep the Mac awake while a focus timer runs. Off by default.
    var keepAwakeDuringFocus = UserDefaults.standard.bool(forKey: "notch.focusTools.keepAwakeDuringFocus") {
        didSet { save(keepAwakeDuringFocus, "keepAwakeDuringFocus") }
    }
    /// Prevent only idle system sleep, so the display can still sleep.
    var keepAwakeSystemOnly = UserDefaults.standard.bool(forKey: "notch.focusTools.keepAwakeSystemOnly") {
        didSet { save(keepAwakeSystemOnly, "keepAwakeSystemOnly") }
    }
    /// Run Shortcuts at focus transitions. Off by default.
    var automationsEnabled = UserDefaults.standard.bool(forKey: "notch.focusTools.automationsEnabled") {
        didSet { save(automationsEnabled, "automationsEnabled") }
    }
    var startShortcut = UserDefaults.standard.string(forKey: "notch.focusTools.startShortcut") ?? "" {
        didSet { save(startShortcut, "startShortcut") }
    }
    var endShortcut = UserDefaults.standard.string(forKey: "notch.focusTools.endShortcut") ?? "" {
        didSet { save(endShortcut, "endShortcut") }
    }

    init() {}

    private func save(_ value: Any?, _ key: String) { defaults.set(value, forKey: "notch.focusTools.\(key)") }
}

/// Settings → Notch: the focus tools section.
struct NotchFocusToolsSettings: View {
    @Bindable var settings: NotchPreferences
    let controller: NotchController?
    @State private var customKeepAwake = false

    var body: some View {
        @Bindable var preferences = settings.focusTools
        let tools = controller?.focusTools
        Section {
            Toggle("Keep awake during focus sessions", isOn: $preferences.keepAwakeDuringFocus)
            Toggle("Let the display sleep while keeping awake", isOn: $preferences.keepAwakeSystemOnly)
            if let tools {
                LabeledContent("Keep awake") {
                    HStack {
                        Text(tools.keepsAwake ? KeepAwakeText.status(tools.keepAwakeSession, reason: tools.keepAwakeReason) : "Off")
                            .foregroundStyle(.secondary)
                        Menu(tools.keepsAwake ? "Change" : "Start") {
                            KeepAwakeMenuItems(tools: tools, custom: { customKeepAwake = true })
                        }
                        .fixedSize()
                    }
                }
                if customKeepAwake {
                    KeepAwakeCustomEditor(tools: tools, done: { customKeepAwake = false })
                }
                if tools.keepAwakeFailed {
                    Label("macOS didn’t allow Eave to keep the Mac awake.", systemImage: "exclamationmark.triangle")
                        .font(JFont.caption).foregroundStyle(.secondary)
                }
            }
            Toggle("Run Shortcuts when focus starts and ends", isOn: $preferences.automationsEnabled)
            if preferences.automationsEnabled {
                ShortcutNameField(title: "When focus starts", name: $preferences.startShortcut,
                                  available: tools?.availableShortcuts)
                ShortcutNameField(title: "When focus ends or a break starts", name: $preferences.endShortcut,
                                  available: tools?.availableShortcuts)
                if let status = tools?.automationStatus {
                    Text(status).font(JFont.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Focus tools")
        } footer: {
            Text("Eave nudges already wait until a running focus interval ends. To silence other notifications, make a shortcut that uses Set Focus or Do Not Disturb and choose it here.")
                .font(JFont.caption).foregroundStyle(.secondary)
        }
        .task(id: preferences.automationsEnabled) {
            if preferences.automationsEnabled, tools?.availableShortcuts == nil { await tools?.listShortcuts() }
        }
    }
}

/// A shortcut name: typed, or picked from `shortcuts list` when that's available.
private struct ShortcutNameField: View {
    let title: String
    @Binding var name: String
    let available: [String]?

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: JSpace.xs) {
                TextField(title, text: $name, prompt: Text("Shortcut name")).labelsHidden()
                    .frame(minWidth: 140)
                if let available, !available.isEmpty {
                    Menu {
                        Button("None") { name = "" }
                        Divider()
                        ForEach(available, id: \.self) { shortcut in Button(shortcut) { name = shortcut } }
                    } label: { Image(systemName: "list.bullet") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel("Choose a shortcut for \(title.lowercased())")
                }
            }
        }
    }
}
