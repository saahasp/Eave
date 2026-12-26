import Foundation
import EaveDomain
import Observation
import SwiftUI

// Owner: live activities stream (Eave 2.6 · Notch Platform). The built-in closed-tab providers, which carry the 2.5
// timer digits and deadline signal over to the activities contract (ADR 0017), and the activity settings section.

/// The focus timer: its digits and progress line while running or paused, and a headline once it completes and waits
/// for the next step. Governed by ADR 0001 and the **Show remaining timer time** setting.
@MainActor
final class TimerActivityProvider: NotchActivityProvider {
    let providerID = "eave.timer"
    static let digitsID = "digits"
    /// The running timer activity's key, as the island sees it.
    static let islandKey = "eave.timer/digits"
    private let model: ProductivityModel
    private let settings: NotchPreferences

    init(context: NotchContext) {
        model = context.model
        settings = context.settings
    }

    var activities: [NotchActivity] {
        let timer = model.state.timer
        guard settings.compactTimer else { return [] }
        if timer.phase == .completed {
            return [NotchActivity(id: "waiting", priority: .critical, width: .wide,
                                  leading: .symbol(timer.symbol, tint: timer.accent),
                                  trailing: .text(timer.headline, tint: timer.accent), style: .headline,
                                  accessibilityLabel: timer.headline, module: .focus, updated: .distantPast)]
        }
        guard TimerReadout.showsInNotch(phase: timer.phase, preferenceEnabled: true, compactPanelVisible: true) else {
            return []
        }
        // Only `CompactFocusDigits` observes the once-a-second value, so the rest of the tab doesn't rebuild each tick.
        return [NotchActivity(id: Self.digitsID, priority: .live, width: .standard,
                              leading: .symbol(timer.symbol, tint: timer.accent),
                              trailing: .live(NotchLiveContent { [model] in
                                  CompactFocusDigits(model: model, showsProgress: true)
                              }),
                              detail: timer.interval.title, accessibilityLabel: accessibilityValue(timer),
                              module: .focus, updated: .distantPast, actions: actions(timer))]
    }

    /// Pause or Resume, +5 min and Stop, the same model calls as the Focus module and the menu bar.
    private func actions(_ timer: FocusTimer) -> [NotchActivity.Action] {
        let model = model
        var actions: [NotchActivity.Action] = [
            timer.phase == .paused
                ? .init(id: "resume", title: "Resume focus", symbol: "play.fill") { model.resume() }
                : .init(id: "pause", title: "Pause focus", symbol: "pause.fill") { model.pause() }
        ]
        if model.canExtendFocus {
            actions.append(.init(id: "extend", title: "Add 5 minutes", symbol: "goforward.plus") {
                model.extendFocus(by: FocusTimer.defaultExtensionMinutes)
            })
        }
        actions.append(.init(id: "stop", title: "Stop this session", symbol: "stop.fill") { model.reset() })
        return actions
    }

    /// A value that doesn't change every second: the end time while running, the time left while paused. The
    /// expanded Focus module reads the exact time remaining.
    private func accessibilityValue(_ timer: FocusTimer) -> String {
        let left = model.remainingSeconds
        if let end = NotchAgenda.endsAt(phase: timer.phase, remaining: left, now: .now) {
            return "\(timer.headline), ends at \(end.formatted(date: .omitted, time: .shortened))"
        }
        return "\(timer.headline), \(Duration.seconds(left).formatted(.units(width: .wide))) remaining"
    }
}

/// The idle deadline signal: open work from every enabled source, overdue or due within 24 hours, on the same
/// projection as Today (ADR 0009). Governed by **Show deadlines due within 24 hours**.
@MainActor
final class DeadlineActivityProvider: NotchActivityProvider {
    let providerID = "eave.deadlines"
    private let context: NotchContext

    init(context: NotchContext) { self.context = context }

    var activities: [NotchActivity] {
        guard context.settings.compactDeadlines, let signal = signal(now: .now) else { return [] }
        return [NotchActivity(
            id: "due", priority: .ambient, width: .short,
            // A shape change as well as a color change, so overdue isn't signalled by color alone: an exclamation
            // for overdue, a clock for "due within 24 hours".
            leading: signal.overdue > 0 ? .badge("exclamationmark.circle.fill", tint: JColor.overdue)
                                        : .badge("clock.fill", tint: JColor.attention),
            trailing: .text(signal.label),
            // Beside another activity: the count alone, still paired with its symbol.
            compactTrailing: .text(signal.count > 99 ? "99+" : signal.count.formatted()),
            detail: signal.overdue > 0 ? "\(signal.overdue.formatted()) overdue" : "within 24 h",
            accessibilityLabel: signal.accessibilityValue, module: .tasks, updated: .distantPast
        )]
    }

    private func signal(now: Date) -> NotchAgenda.DeadlineSignal? {
        let placed = DueOccurrence.placed(google: context.google, reminders: context.reminders, canvas: context.canvas,
                                          preferences: context.model.state.effectiveCanvas, now: now,
                                          calendar: .autoupdatingCurrent)
        return NotchAgenda.deadlineSignal(placed.map { ($0.deadline, $0.group) }, now: now, calendar: .autoupdatingCurrent)
    }
}

/// Live activities stream preferences, stored under "notch.activity.<name>". The 2.5 compact toggles stay on
/// ``NotchPreferences`` under their original keys.
@Observable @MainActor
final class NotchActivityPreferences {
    @ObservationIgnored private let defaults = UserDefaults.standard

    /// Hovering an activity with controls expands it into them, and holds the hover preview.
    var inlineControls = NotchActivityPreferences.bool("inlineControls", true) { didSet { save(inlineControls, "inlineControls") } }
    var meetingCountdown = NotchActivityPreferences.bool("meetingCountdown", true) {
        didSet { save(meetingCountdown, "meetingCountdown") }
    }
    /// Minutes before a timed event that the countdown appears: one of ``NotchMeetingCountdown/leadChoices``.
    var meetingLead = NotchActivityPreferences.choice("meetingLead", NotchMeetingCountdown.leadChoices, default: 15) {
        didSet { save(meetingLead, "meetingLead") }
    }
    var devicesInUse = NotchActivityPreferences.bool("devicesInUse", true) { didSet { save(devicesInUse, "devicesInUse") } }
    var batteryCharging = NotchActivityPreferences.bool("batteryCharging", true) {
        didSet { save(batteryCharging, "batteryCharging") }
    }
    var batteryLow = NotchActivityPreferences.bool("batteryLow", true) { didSet { save(batteryLow, "batteryLow") } }
    var batteryFull = NotchActivityPreferences.bool("batteryFull", false) { didSet { save(batteryFull, "batteryFull") } }
    /// One of ``NotchBatteryTracker/fullThresholds``.
    var batteryFullThreshold = NotchActivityPreferences.choice("batteryFullThreshold", NotchBatteryTracker.fullThresholds,
                                                               default: 80) {
        didSet { save(batteryFullThreshold, "batteryFullThreshold") }
    }
    var batteryPercent = NotchActivityPreferences.bool("batteryPercent", false) {
        didSet { save(batteryPercent, "batteryPercent") }
    }
    var focusMode = NotchActivityPreferences.bool("focusMode", true) { didSet { save(focusMode, "focusMode") } }
    /// Which peeks show (ADR 0023), stored under "notch.peek.<name>" (NotchActivitySettings.swift).
    let peeks = NotchPeekPreferences()

    init() {}

    private static func bool(_ name: String, _ fallback: Bool) -> Bool {
        UserDefaults.standard.object(forKey: "notch.activity.\(name)") as? Bool ?? fallback
    }

    private static func choice(_ name: String, _ choices: [Int], default fallback: Int) -> Int {
        let saved = UserDefaults.standard.integer(forKey: "notch.activity.\(name)")
        return choices.contains(saved) ? saved : fallback
    }

    private func save(_ value: Any, _ name: String) { defaults.set(value, forKey: "notch.activity.\(name)") }
}

/// Settings → Notch → Compact display and Live activities. Priorities follow ADR 0017: critical (a completed timer,
/// a meeting about to start, low battery), then live (the timer, a meeting in progress, camera or microphone in use,
/// charging), then ambient (Focus, battery percentage, deadlines), each shown only when nothing above it is.
struct NotchActivitySettings: View {
    @Bindable var settings: NotchPreferences
    let controller: NotchController?
    @State private var focus = NotchFocusFilterState.shared

    private var activity: NotchActivityPreferences { settings.activity }

    var body: some View {
        @Bindable var activity = activity
        Section("Compact display") {
            Toggle("Show remaining timer time", isOn: $settings.compactTimer)
            Toggle("Show an upcoming Calendar event", isOn: $settings.compactCalendar)
            Toggle("Show deadlines due within 24 hours", isOn: $settings.compactDeadlines)
            Toggle("Show controls when hovering an activity", isOn: $activity.inlineControls)
            note("Pause, +5 min and Stop for the timer, Join for a meeting, Dismiss for alerts. Click an activity to open its module.")
        }
        Section("Live activities") {
            Toggle("Count down to meetings", isOn: $activity.meetingCountdown)
            Picker("Start the countdown", selection: $activity.meetingLead) {
                ForEach(NotchMeetingCountdown.leadChoices, id: \.self) { Text("\($0) minutes before").tag($0) }
            }
            .disabled(!activity.meetingCountdown)
            Toggle("Show when the camera or microphone is in use", isOn: $activity.devicesInUse)
            note("Shows when another app uses them, never the Eave camera mirror. Eave doesn't open the devices.")
            Toggle("Flash when plugging in or unplugging", isOn: $activity.batteryCharging)
            Toggle("Alert at 20% and 10% battery", isOn: $activity.batteryLow)
            Toggle("Alert when charged", isOn: $activity.batteryFull)
            Picker("Charged at", selection: $activity.batteryFullThreshold) {
                ForEach(NotchBatteryTracker.fullThresholds, id: \.self) { Text("\($0)%").tag($0) }
            }
            .disabled(!activity.batteryFull)
            Toggle("Show battery percentage", isOn: $activity.batteryPercent)
            note("Battery activities appear only on a Mac with a battery.")
            Toggle("Show a moon while a Focus is on", isOn: $activity.focusMode)
            note("In System Settings → Focus, choose a Focus, then Add Filter → Eave. Turn on “Start a focus session automatically” there to start a Eave focus timer as that Focus begins. Filters appear only for the installed, signed Eave.")
            LabeledContent("Focus filter", value: focus.isActive ? "On" : "Off")
        }
        NotchPeekSettingsSection(preferences: activity.peeks)
        Section("Priorities") {
            note("Critical first: a completed timer, a meeting about to start, low battery. Then live: the timer, a meeting in progress, camera or microphone, charging. Ambient last: Focus, battery percentage and deadlines, shown only when nothing above them is. Up to two share the tab; “+N” counts the rest.")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(JFont.caption).foregroundStyle(.secondary)
    }
}
