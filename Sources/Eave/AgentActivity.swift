import AppKit
import Foundation
import EaveDomain
import Observation
import SwiftUI
import UserNotifications

// Owner: agents stream (Eave 2.6 · Notch Platform). Agent runs reported through the eave:// URL scheme
// (ADR 0020). Parsing, limits and lifetimes are pure domain code in EaveDomain/AgentRuns.swift.

/// Agent runs that local tools report for display. Created by `NotchController`; reach it as `controller.agents`.
///
/// Display-only: a URL can add, update or clear an in-memory run and, when the person allows it, post a local
/// notification. Nothing else. Nothing is logged. The initializer has no side effects; the one-shot phase timer runs
/// only between `notchDidStart()` and `notchDidStop()`.
@Observable @MainActor
final class AgentActivity: NotchService {
    /// Every current run, most recently created last.
    private(set) var book = AgentRunBook()
    /// Bumped when a run changes phase with time (a completion cue ends, a run collapses, goes stale or expires), so
    /// views that derive state from the clock re-read it.
    private(set) var revision = 0

    @ObservationIgnored let preferences: NotchAgentsPreferences
    /// Claude Code token usage (ADR 0025). Opt-in; reads nothing while off.
    @ObservationIgnored let usage: ClaudeUsageMonitor
    @ObservationIgnored private var gate = AgentUpdateGate()
    @ObservationIgnored private var notificationBudget = AgentNotificationBudget()
    @ObservationIgnored private var releaseTask: Task<Void, Never>?
    @ObservationIgnored private var changeTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    /// Injected for tests and gallery fixtures.
    @ObservationIgnored var now: @MainActor () -> Date = { .now }
    @ObservationIgnored var isFrontmost: @MainActor () -> Bool = { NSApp?.isActive ?? true }
    @ObservationIgnored var deliver: @MainActor (AgentNotification) -> Void = AgentActivity.post

    init(context: NotchContext) {
        preferences = context.settings.agents
        usage = ClaudeUsageMonitor(preferences: context.settings.agents)
    }

    var runs: [AgentRun] { book.runs }

    /// The `eave://` route (ADR 0017, ADR 0020), called by the app delegate for every `eave` URL. Returns true
    /// when the URL was a valid activity command. Never opens anything, changes focus or logs.
    @discardableResult
    func handle(_ url: URL) -> Bool {
        guard let command = AgentActivityURL.parse(url) else { return false }
        let date = now()
        for released in gate.offer(command, at: date) { apply(released, at: date) }
        scheduleRelease()
        return true
    }

    func clear(_ id: String) {
        book.apply(.clear(id: id), at: now())
        withdrawNotification(for: id)
        scheduleChange()
    }

    func clearFinished() {
        let finished = book.runs.filter { $0.status.isFinished }.map(\.id)
        book.clearFinished()
        finished.forEach(withdrawNotification)
        scheduleChange()
    }

    func clearAll() {
        let ids = book.runs.map(\.id)
        book.clearAll()
        ids.forEach(withdrawNotification)
        scheduleChange()
    }

    func notchDidStart() {
        started = true
        if book.prune(at: now()) { revision += 1 }
        scheduleChange()
        usage.start()
    }

    func notchDidStop() {
        started = false
        usage.stop()
        changeTask?.cancel()
        changeTask = nil
    }

    // MARK: Applying

    private func apply(_ command: AgentActivityCommand, at date: Date) {
        if let transition = book.apply(command, at: date) {
            notify(transition, at: date)
            if transition.to.isFinished, transition.run.source == .claudeCode { usage.runFinished() }
        }
        scheduleChange()
    }

    /// Releases coalesced updates as the rate gate refills. Driven by input only: it stops once nothing waits.
    private func scheduleRelease() {
        guard releaseTask == nil, let next = gate.nextRelease(after: now()) else { return }
        let delay = max(0.01, next.timeIntervalSince(now()))
        releaseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay), tolerance: .milliseconds(20))
            guard let self, !Task.isCancelled else { return }
            self.releaseTask = nil
            let date = self.now()
            for command in self.gate.drain(at: date) { self.apply(command, at: date) }
            self.scheduleRelease()
        }
    }

    /// One timer, for the next moment a run changes phase. Nothing runs while no run will change.
    private func scheduleChange() {
        changeTask?.cancel()
        changeTask = nil
        guard started, let next = book.nextChange(after: now()) else { return }
        let delay = max(0.25, next.timeIntervalSince(now()))
        changeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay), tolerance: .seconds(min(5, max(0.25, delay / 10))))
            guard let self, !Task.isCancelled else { return }
            self.book.prune(at: self.now())
            self.revision += 1
            self.scheduleChange()
        }
    }

    // MARK: Notifications

    private func notify(_ transition: AgentRunBook.Transition, at date: Date) {
        if transition.to == .running, transition.from == .waiting { withdrawNotification(for: transition.run.id) }
        guard let content = AgentNotificationPlan.content(
            for: transition, frontmost: isFrontmost(), enabled: preferences.notifications,
            sourceEnabled: preferences.notifies(transition.run.source)
        ), notificationBudget.allow(at: date) else { return }
        deliver(AgentNotification(identifier: AgentNotificationPlan.identifier(for: transition.run.id),
                                  title: content.title, body: content.body, audible: transition.to == .waiting))
    }

    private func withdrawNotification(for id: String) {
        guard NSApp != nil else { return }
        UNUserNotificationCenter.current()
            .removeDeliveredNotifications(withIdentifiers: [AgentNotificationPlan.identifier(for: id)])
    }

    /// Posts with the permission Eave already has, and never asks for it.
    private static func post(_ notification: AgentNotification) {
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                return
            }
            let content = UNMutableNotificationContent()
            content.title = notification.title
            content.body = notification.body
            content.threadIdentifier = "eave.agent"
            content.sound = notification.audible && settings.soundSetting == .enabled ? .default : nil
            let request = UNNotificationRequest(identifier: notification.identifier, content: content, trigger: nil)
            try? await center.add(request)
        }
    }
}

struct AgentNotification: Sendable {
    let identifier: String
    let title: String
    let body: String
    let audible: Bool
}

extension AgentSource {
    var symbol: String {
        switch self {
        case .claudeCode: "sparkle"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .terminal: "terminal"
        case .other: "gearshape"
        }
    }
}

extension AgentRunStatus {
    var title: String {
        switch self {
        case .running: "Running"
        case .waiting: "Needs you"
        case .done: "Done"
        case .failed: "Failed"
        }
    }
}

extension AgentRun {
    /// The run's status at `now`, with staleness. Shape and color both change, so status never relies on color alone.
    func appearance(at now: Date) -> (symbol: String, color: Color, label: String) {
        if AgentRunBook.phase(of: self, at: now) == .stale {
            return ("clock.badge.questionmark", .secondary, "No update for 30 minutes")
        }
        switch status {
        case .running: return ("circle.dotted.circle", JColor.accent, "Running")
        case .waiting: return ("exclamationmark.bubble.fill", JColor.attention, "Needs you")
        case .done: return ("checkmark.circle.fill", JColor.complete, "Done")
        case .failed: return ("xmark.octagon.fill", JColor.overdue, "Failed")
        }
    }

    var displayTitle: String { title ?? source.title }
}

// MARK: Closed tab

/// The closed tab's agent activity: at most one, so agents never take both slots (ADR 0020).
@MainActor
final class AgentActivityProvider: NotchActivityProvider {
    let providerID = "eave.agents"
    private let agents: AgentActivity

    init(agents: AgentActivity) { self.agents = agents }

    var activities: [NotchActivity] {
        _ = agents.revision
        guard agents.preferences.showsInTab,
              let summary = AgentTabSummary.resolve(agents.runs, at: agents.now()) else { return [] }
        let run = summary.run
        let name = run.source.shortName
        let project = run.project
        let more = summary.others > 0 ? "+\(summary.others)" : nil
        let moreLabel = summary.others == 1 ? ", and 1 more run" : summary.others > 1 ? ", and \(summary.others) more runs" : ""
        switch summary.kind {
        case .waiting:
            let text = project.map { "\(name) needs you · \($0)" } ?? "\(name) needs you"
            return [NotchActivity(
                id: "agent", priority: .critical, width: .wide,
                leading: .symbol("exclamationmark.bubble.fill", tint: JColor.attention),
                trailing: .live(NotchLiveContent { AgentTabText(text: text, more: more) }),
                detail: run.detail, style: .headline,
                accessibilityLabel: (project.map { "\(run.source.title) needs you in \($0)" }
                                     ?? "\(run.source.title) needs you") + moreLabel,
                module: .agents, updated: run.statusChanged
            )]
        case .running:
            let started = run.turnStarted
            let label = (project.map { "\(run.source.title) running in \($0)" } ?? "\(run.source.title) running")
                + ", started at \(started.formatted(date: .omitted, time: .shortened))" + moreLabel
            return [NotchActivity(
                id: "agent", priority: .live, width: .standard,
                leading: .symbol(run.source.symbol, tint: JColor.accent),
                trailing: .live(NotchLiveContent { AgentElapsedText(since: started, more: more) }),
                detail: usageDetail(project), accessibilityLabel: label, progress: run.progress, module: .agents,
                updated: run.turnStarted
            )]
        case .completed:
            let done = run.status == .done
            return [NotchActivity(
                id: "agent", priority: .ambient, width: .minimal,
                leading: .symbol(done ? "checkmark.circle.fill" : "xmark.circle.fill",
                                 tint: done ? JColor.complete : JColor.overdue),
                detail: "\(project ?? name) \(done ? "done" : "failed")",
                accessibilityLabel: "\(run.source.title) \(done ? "finished" : "failed")"
                    + (project.map { " in \($0)" } ?? ""),
                module: .agents, updated: run.finished ?? run.updated, expires: summary.expires
            )]
        }
    }

    /// The floating tab's detail while an agent runs: the project, then today's Claude Code tokens when usage is on.
    private func usageDetail(_ project: String?) -> String? {
        guard agents.usage.state == .ready, let today = agents.usage.summary?.today, today.tokens.total > 0 else {
            return project
        }
        let line = "\(ClaudeUsageFormat.tokens(today.tokens.total)) today"
        return project.map { "\($0) · \(line)" } ?? line
    }
}

/// Text that truncates before a "+N" count does.
private struct AgentTabText: View {
    let text: String
    let more: String?

    var body: some View {
        HStack(spacing: 3) {
            Text(text).lineLimit(1).minimumScaleFactor(0.8).truncationMode(.tail)
            if let more { Text(more).foregroundStyle(.secondary).fixedSize() }
        }
    }
}

/// The current turn's elapsed time. `Text(timerInterval:)` redraws only while the tab is on screen.
private struct AgentElapsedText: View {
    let since: Date
    let more: String?

    var body: some View {
        HStack(spacing: 3) {
            Text(timerInterval: since...Date.distantFuture, countsDown: false)
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            if let more { Text(more).foregroundStyle(.secondary).fixedSize() }
        }
        .accessibilityHidden(true)
    }
}

// MARK: Preferences and settings

/// Agents preferences, stored under "notch.agents.<name>" in UserDefaults.standard.
@Observable @MainActor
final class NotchAgentsPreferences {
    var showsInTab = UserDefaults.standard.object(forKey: "notch.agents.showsInTab") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsInTab, forKey: "notch.agents.showsInTab") }
    }
    var notifications = UserDefaults.standard.object(forKey: "notch.agents.notifications") as? Bool ?? true {
        didSet { UserDefaults.standard.set(notifications, forKey: "notch.agents.notifications") }
    }
    /// Sources whose notifications are off. Every source notifies by default.
    var mutedSources = Set((UserDefaults.standard.stringArray(forKey: "notch.agents.mutedSources") ?? [])
        .compactMap(AgentSource.init(rawValue:))) {
        didSet { UserDefaults.standard.set(mutedSources.map(\.rawValue).sorted(), forKey: "notch.agents.mutedSources") }
    }

    /// Claude Code token usage in the Agents module (ADR 0025). Off by default.
    var claudeUsage = UserDefaults.standard.bool(forKey: "notch.agents.claudeUsage") {
        didSet { UserDefaults.standard.set(claudeUsage, forKey: "notch.agents.claudeUsage") }
    }
    /// A read-only security-scoped bookmark to the `.claude` folder the person chose. Holds no file contents.
    var claudeUsageFolder = UserDefaults.standard.data(forKey: "notch.agents.claudeUsageFolder") {
        didSet { UserDefaults.standard.set(claudeUsageFolder, forKey: "notch.agents.claudeUsageFolder") }
    }

    init() {}

    func notifies(_ source: AgentSource) -> Bool { !mutedSources.contains(source) }

    func setNotifies(_ source: AgentSource, _ enabled: Bool) {
        if enabled { mutedSources.remove(source) } else { mutedSources.insert(source) }
    }
}

/// Settings → Notch → Agents.
struct NotchAgentsSettings: View {
    @Bindable var settings: NotchPreferences
    let controller: NotchController?

    var body: some View {
        @Bindable var agents = settings.agents
        Section {
            Toggle("Show agent runs on the closed tab", isOn: $agents.showsInTab)
            Toggle("Notify when an agent needs you or finishes", isOn: $agents.notifications)
            ForEach(AgentSource.allCases, id: \.self) { source in
                Toggle(source.title, isOn: Binding(get: { agents.notifies(source) },
                                                   set: { agents.setNotifies(source, $0) }))
                    .padding(.leading, JSpace.l)
                    .disabled(!agents.notifications)
            }
            if let agentsService = controller?.agents {
                Button("Clear All Runs") { agentsService.clearAll() }
                    .disabled(agentsService.runs.isEmpty)
            }
        } header: {
            Text("Agents")
        } footer: {
            Text("Local tools such as Claude Code hooks and scripts/eave-run report runs with eave:// links. "
                 + "Links only update what the notch shows, and notifications appear only while Eave isn't frontmost.")
                .font(JFont.caption).foregroundStyle(.secondary)
        }
        ClaudeUsageSettings(preferences: agents, usage: controller?.agents.usage)
    }
}

/// Settings → Notch → Agents: the opt-in Claude Code usage reading (ADR 0025).
struct ClaudeUsageSettings: View {
    @Bindable var preferences: NotchAgentsPreferences
    let usage: ClaudeUsageMonitor?

    var body: some View {
        Section {
            Toggle("Show Claude Code token usage", isOn: Binding(
                get: { preferences.claudeUsage },
                set: { on in
                    preferences.claudeUsage = on
                    // Turning it on without a folder asks for one; the open panel is the person's choice.
                    if on, preferences.claudeUsageFolder == nil { usage?.chooseFolder() }
                }))
            if preferences.claudeUsage {
                LabeledContent("Folder") {
                    HStack {
                        Text(preferences.claudeUsageFolder == nil ? "Not chosen" : "Chosen")
                            .foregroundStyle(.secondary)
                        Button(preferences.claudeUsageFolder == nil ? "Choose…" : "Change…") { usage?.chooseFolder() }
                            .disabled(usage == nil)
                        if preferences.claudeUsageFolder != nil {
                            Button("Forget") { usage?.forgetFolder() }
                        }
                    }
                }
                if let problem = usage?.problem {
                    Text(problem).font(JFont.caption).foregroundStyle(JColor.attention)
                }
            }
        } header: {
            Text("Claude Code usage")
        } footer: {
            Text(ClaudeUsageCopy.explanation + " " + ClaudeUsageCopy.estimate)
                .font(JFont.caption).foregroundStyle(.secondary)
        }
    }
}
