import AppKit
import Darwin
import Foundation
import EaveDomain
import Observation
import SwiftUI

// Owner: system and utilities pack (Eave 2.6). Claude Code and Codex usage for the Agents module (ADR 0025, ADR 0032).
// Eave is sandboxed, so it reads ~/.claude and ~/.codex only through a folder the person allows with one click in an
// open panel that's already inside it, kept as a read-only security-scoped bookmark (the existing user-selected
// read-only entitlement covers it). The scanners in EaveDomain read only token counts, model names and a project
// folder name, incrementally and off the main actor. Nothing is logged or sent anywhere, and no token, key or
// credential file is ever opened.

/// What one pass found for one tool.
struct UsageScanResult: Sendable {
    var summary: ClaudeUsageSummary
    var pending: Bool
    var readable: Bool
    var live: [UsageLiveSession]
    var compressedFiles: Int
}

/// Scans one tool's logs on a background executor. Holds the scanner's per-file positions between passes.
actor UsageLogReader<Format: UsageLogFormat> {
    private var scanner = UsageLogScanner<Format>()

    /// One incremental pass under `root`, inside the security scope of `scope`.
    func scan(root: URL, scope: URL, now: Date, calendar: Calendar) -> UsageScanResult {
        let accessing = scope.startAccessingSecurityScopedResource()
        defer { if accessing { scope.stopAccessingSecurityScopedResource() } }
        let readable = FileManager.default.isReadableFile(atPath: scope.path)
        let pass = readable ? scanner.scan(root: root, now: now, calendar: calendar) : .init()
        return UsageScanResult(summary: scanner.ledger.summary(now: now, calendar: calendar), pending: pass.pending,
                               readable: readable, live: pass.live, compressedFiles: pass.compressedFiles)
    }

    func reset() { scanner = UsageLogScanner<Format>() }
}

/// Claude Code and Codex token usage, and sessions running now. Created by `AgentActivity`; reach it as
/// `controller.agents.usage`. Reads nothing until the person connects a tool, and never before the notch starts, so
/// gallery renders touch no files.
@Observable @MainActor
final class AgentUsageMonitor {
    enum State: Equatable {
        /// The tool's folder isn't in the home folder.
        case notInstalled
        /// Installed, not connected.
        case disconnected
        case reading
        case ready
        /// Connected, but the folder can't be read any more (moved, renamed or removed).
        case unreadable
    }

    struct ToolUsage: Equatable {
        var state: State = .disconnected
        var summary: ClaudeUsageSummary?
        var live: [UsageLiveSession] = []
        /// Recent logs Codex compressed, which can't be read.
        var compressedFiles = 0
        /// A short message after a folder choice that wasn't right. Never includes paths.
        var problem: String?

        var isConnected: Bool { state == .reading || state == .ready || state == .unreadable }
    }

    private(set) var tools: [UsageTool: ToolUsage] = [:]
    private(set) var updated: Date?

    @ObservationIgnored let preferences: NotchAgentsPreferences
    @ObservationIgnored private var channels: [UsageTool: UsageChannel] = [:]
    @ObservationIgnored private var running = false
    @ObservationIgnored private var previewing = false
    @ObservationIgnored private var moduleViews = 0
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var followUp: Task<Void, Never>?
    @ObservationIgnored var calendar = Calendar.autoupdatingCurrent
    /// Injected for tests; the real home folder otherwise.
    @ObservationIgnored var home: URL = AgentUsageMonitor.realHome

    /// While the Agents module is open: often enough to show sessions that are running now.
    static let visibleInterval: Duration = .seconds(20)
    /// Otherwise, for the closed tab's line. Each pass reads only what was appended.
    static let backgroundInterval: Duration = .seconds(15 * 60)

    init(preferences: NotchAgentsPreferences) {
        self.preferences = preferences
        let claude = UsageLogReader<ClaudeLogFormat>()
        let codex = UsageLogReader<CodexLogFormat>()
        channels[.claudeCode] = UsageChannel(
            scan: { await claude.scan(root: $0, scope: $1, now: $2, calendar: $3) }, reset: { await claude.reset() })
        channels[.codex] = UsageChannel(
            scan: { await codex.scan(root: $0, scope: $1, now: $2, calendar: $3) }, reset: { await codex.reset() })
        // Before the notch starts nothing is read, but settings still show which tools are connected.
        for tool in UsageTool.allCases { tools[tool] = ToolUsage(state: restingState(tool)) }
    }

    /// Connected (nothing read yet), not connected, or not installed.
    private func restingState(_ tool: UsageTool) -> State {
        if preferences.usageFolder(for: tool) != nil { return .ready }
        return installed(tool) ? .disconnected : .notInstalled
    }

    func usage(_ tool: UsageTool) -> ToolUsage { tools[tool] ?? ToolUsage() }

    /// Tools whose folder is connected, in a fixed order.
    var connectedTools: [UsageTool] { UsageTool.allCases.filter { usage($0).isConnected } }

    var anyConnected: Bool { !connectedTools.isEmpty }

    /// One tool's summary, or every connected tool's added together for `nil`.
    func summary(for tool: UsageTool?) -> ClaudeUsageSummary? {
        if let tool { return usage(tool).summary }
        return ClaudeUsageSummary.merged(connectedTools.compactMap { usage($0).summary })
    }

    /// Sessions whose logs were written to in the last two minutes, most recent first.
    func liveSessions(at now: Date) -> [UsageLiveSession] {
        connectedTools.flatMap { usage($0).live }.filter { $0.isLive(at: now) }
            .sorted { $0.lastActivity > $1.lastActivity }
    }

    // MARK: Lifecycle

    func start() {
        guard !running, !previewing else { return }
        running = true
        observePreferences()
        reconcile()
    }

    func stop() {
        running = false
        loop?.cancel()
        loop = nil
        followUp?.cancel()
        followUp = nil
    }

    func moduleAppeared() {
        moduleViews += 1
        guard running else { return }
        checkInstalled()
        refreshNow()
        schedule()
    }

    func moduleDisappeared() {
        moduleViews = max(0, moduleViews - 1)
        if running { schedule() }
    }

    /// After an agent run finishes, its last response is in the log.
    func runFinished(_ source: AgentSource) {
        guard running, let tool = UsageTool.allCases.first(where: { $0.source == source }), usage(tool).isConnected
        else { return }
        followUp?.cancel()
        followUp = Task { [weak self] in
            // The tool writes the final line around the time its hook fires; give it a moment.
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled else { return }
            self.refresh(tool)
        }
    }

    private func observePreferences() {
        withObservationTracking {
            _ = (preferences.claudeUsageFolder, preferences.codexUsageFolder)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.running else { return }
                self.reconcile()
                self.observePreferences()
            }
        }
    }

    private func reconcile() {
        for tool in UsageTool.allCases { reconcile(tool) }
        schedule()
    }

    private func reconcile(_ tool: UsageTool) {
        guard let channel = channels[tool] else { return }
        let problem = usage(tool).problem
        guard preferences.usageFolder(for: tool) != nil else {
            channel.folder = nil
            Task { await channel.reset() }
            tools[tool] = ToolUsage(state: installed(tool) ? .disconnected : .notInstalled, problem: problem)
            return
        }
        guard let resolved = resolveFolder(tool) else {
            channel.folder = nil
            tools[tool] = ToolUsage(state: .unreadable, problem: problem)
            return
        }
        if channel.folder?.root != resolved.root {
            Task { await channel.reset() }
            tools[tool]?.summary = nil
        }
        channel.folder = resolved
        if tools[tool]?.summary == nil { tools[tool]?.state = .reading }
        refresh(tool)
    }

    private func installed(_ tool: UsageTool) -> Bool {
        var isDirectory: ObjCBool = false
        let path = home.appendingPathComponent(tool.folderName, isDirectory: true).path
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Notices a tool installed or removed since the last look. Only checks whether its folder exists.
    func checkInstalled() {
        for tool in UsageTool.allCases where !usage(tool).isConnected {
            let state: State = installed(tool) ? .disconnected : .notInstalled
            if tools[tool]?.state != state { tools[tool]?.state = state }
        }
    }

    private func schedule() {
        loop?.cancel()
        loop = nil
        guard running, anyConnected else { return }
        let interval = moduleViews > 0 ? Self.visibleInterval : Self.backgroundInterval
        loop = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval, tolerance: interval / 4) } catch { return }
                self?.refreshNow()
            }
        }
    }

    /// Starts an incremental pass for every connected tool.
    func refreshNow() {
        for tool in UsageTool.allCases { refresh(tool) }
    }

    /// Starts an incremental pass, or queues one behind the pass already running.
    private func refresh(_ tool: UsageTool) {
        guard running, let channel = channels[tool], let folder = channel.folder else { return }
        guard channel.scanning == nil else { channel.rescan = true; return }
        let scan = channel.scan
        let calendar = calendar
        channel.scanning = Task(priority: .utility) { [weak self] in
            let result = await scan(folder.root, folder.scope, .now, calendar)
            guard let self else { return }
            channel.scanning = nil
            guard self.running, channel.folder?.root == folder.root else { return }
            var usage = self.usage(tool)
            if result.readable {
                usage.summary = result.summary
                usage.state = .ready
                usage.live = result.live
                usage.compressedFiles = result.compressedFiles
                self.updated = .now
            } else {
                usage.state = .unreadable
                usage.live = []
            }
            if usage != self.usage(tool) { self.tools[tool] = usage }
            // A first scan of a large folder continues in further passes.
            if result.pending || channel.rescan {
                channel.rescan = false
                try? await Task.sleep(for: .milliseconds(result.pending ? 250 : 0))
                self.refresh(tool)
            }
        }
    }

    // MARK: Connecting

    /// The person's real home folder; in the sandbox `homeDirectoryForCurrentUser` is the container.
    static var realHome: URL {
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: directory), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    /// Opens a panel already inside the tool's folder, so connecting is one click on Allow Access. The panel is the
    /// person's explicit choice, which is what the sandbox requires; access is kept read-only.
    func connect(_ tool: UsageTool) {
        tools[tool]?.problem = nil
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = home.appendingPathComponent(tool.folderName, isDirectory: true)
        panel.prompt = "Allow Access"
        panel.message = AgentUsageCopy.panelMessage(tool)
        panel.begin { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, response == .OK, let url = panel.url else { return }
                self.adopt(url, for: tool)
            }
        }
    }

    /// The Claude Code connect flow under its earlier name (first-run setup uses it).
    func chooseFolder() { connect(.claudeCode) }

    private func adopt(_ url: URL, for tool: UsageTool) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard UsageFolderAccess.scanRoot(for: url, tool: tool) != nil else {
            tools[tool]?.problem = UsageFolderAccess.refusal(for: tool)
            return
        }
        guard let bookmark = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                                   includingResourceValuesForKeys: nil, relativeTo: nil) else {
            tools[tool]?.problem = "Eave couldn’t keep access to that folder."
            return
        }
        preferences.setUsageFolder(bookmark, for: tool)
        if !running { tools[tool]?.state = restingState(tool) }
    }

    /// Stops reading the tool's logs and forgets the access.
    func disconnect(_ tool: UsageTool) {
        tools[tool]?.problem = nil
        preferences.setUsageFolder(nil, for: tool)
        if let channel = channels[tool] { Task { await channel.reset() } }
        if !running { tools[tool] = ToolUsage(state: restingState(tool)) }
    }

    private func resolveFolder(_ tool: UsageTool) -> (scope: URL, root: URL)? {
        guard let data = preferences.usageFolder(for: tool) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        if stale, let fresh = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                                    includingResourceValuesForKeys: nil, relativeTo: nil) {
            preferences.setUsageFolder(fresh, for: tool)
        }
        guard let root = UsageFolderAccess.scanRoot(for: url, tool: tool) else { return nil }
        return (url, root)
    }

    // MARK: Gallery

    /// Synthetic usage for gallery renders: made-up projects and round numbers.
    static func gallerySample(_ tool: UsageTool, now: Date = .now, calendar: Calendar = .autoupdatingCurrent)
        -> ClaudeUsageSummary {
        let model = tool == .claudeCode ? "claude-opus-5-6" : "gpt-5-codex"
        let projects = tool == .claudeCode ? ["field-notes", "orbit-api", "garden"] : ["orbit-api", "lab-site"]
        let scale = tool == .claudeCode ? 1.0 : 0.45
        let today = calendar.startOfDay(for: now)
        var records: [ClaudeUsageRecord] = []
        for day in 0..<30 {
            guard let start = calendar.date(byAdding: .day, value: -day, to: today) else { continue }
            let weight = (Double((day * 7 + 3) % 10) + 2) * scale
            for (index, project) in projects.enumerated() {
                let share = weight / Double(index + 1)
                let tokens = ClaudeTokenCounts(input: Int(share * 6_000), output: Int(share * 24_000),
                                               cacheWrite5m: tool == .claudeCode ? Int(share * 60_000) : 0,
                                               cacheRead: Int(share * 480_000))
                let date = day == 0 ? min(now, start.addingTimeInterval(3_600)) : start.addingTimeInterval(12 * 3_600)
                records.append(ClaudeUsageRecord(key: "\(tool.rawValue)-\(day)-\(index)",
                                                 model: index == 2 ? "claude-haiku-5-5" : model, date: date,
                                                 tokens: tokens, project: project))
            }
        }
        return ClaudeUsageSummary.make(records, now: now, calendar: calendar)
    }

    /// Render gallery only: fixed usage with no file access.
    func preview(_ tools: [UsageTool: ToolUsage]) {
        previewing = true
        for tool in UsageTool.allCases { self.tools[tool] = tools[tool] ?? ToolUsage() }
        updated = .now
    }

    /// Render gallery only: both tools connected with synthetic usage and one session running now.
    func previewSample() {
        let now = Date.now
        preview([
            .claudeCode: ToolUsage(state: .ready, summary: Self.gallerySample(.claudeCode, now: now), live: [
                UsageLiveSession(id: "gallery-1", tool: .claudeCode, project: "field-notes", model: "claude-opus-5-6",
                                 lastActivity: now.addingTimeInterval(-20)),
            ]),
            .codex: ToolUsage(state: .ready, summary: Self.gallerySample(.codex, now: now), live: [
                UsageLiveSession(id: "gallery-2", tool: .codex, project: "orbit-api", model: "gpt-5-codex",
                                 lastActivity: now.addingTimeInterval(-45)),
            ]),
        ])
    }
}

/// The compatibility name used before Codex support.
typealias ClaudeUsageMonitor = AgentUsageMonitor

/// One tool's reader and pass bookkeeping. Main actor only.
@MainActor
private final class UsageChannel {
    let scan: @Sendable (URL, URL, Date, Calendar) async -> UsageScanResult
    let reset: @Sendable () async -> Void
    var folder: (scope: URL, root: URL)?
    var scanning: Task<Void, Never>?
    var rescan = false

    init(scan: @escaping @Sendable (URL, URL, Date, Calendar) async -> UsageScanResult,
         reset: @escaping @Sendable () async -> Void) {
        self.scan = scan
        self.reset = reset
    }
}

extension UsageTool {
    var symbol: String { source.symbol }
}

// MARK: Notch views

/// The Agents module's usage card: a period and tool picker, totals with an "est." cost, the input, output and cache
/// split, a per-day sparkline, and the projects and models that used the most.
struct AgentUsageStrip: View {
    let usage: AgentUsageMonitor
    @Binding var period: UsagePeriod
    @Binding var tool: UsageTool?

    static let height: CGFloat = 112

    var body: some View {
        let connected = usage.connectedTools
        let filter = tool.flatMap { connected.contains($0) ? $0 : nil }
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: JSpace.xs) {
                ForEach(UsagePeriod.allCases, id: \.self) { option in
                    UsageChip(title: option.shortTitle, selected: option == period) { period = option }
                }
                Spacer(minLength: JSpace.xs)
                if connected.count > 1 {
                    UsageChip(title: "All", selected: filter == nil) { tool = nil }
                    ForEach(connected, id: \.self) { option in
                        UsageChip(title: option == .claudeCode ? "Claude" : option.title, selected: filter == option) {
                            tool = option
                        }
                    }
                }
            }
            if let summary = usage.summary(for: filter) {
                stats(summary, filter: filter)
            } else {
                Text(readingText(filter, connected: connected))
                    .font(JFont.caption).foregroundStyle(.notchSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 6).padding(.horizontal, JSpace.s)
        .frame(height: Self.height, alignment: .top)
        .notchCard(radius: NotchStyle.rowRadius)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent usage")
    }

    private func readingText(_ filter: UsageTool?, connected: [UsageTool]) -> String {
        let tools = filter.map { [$0] } ?? connected
        if tools.allSatisfy({ usage.usage($0).state == .unreadable }) {
            return "The folder can’t be read. Reconnect in Settings → Notch → Modules."
        }
        return "Reading usage…"
    }

    @ViewBuilder private func stats(_ summary: ClaudeUsageSummary, filter: UsageTool?) -> some View {
        let totals = summary.totals(period)
        let breakdown = summary.breakdown(period)
        HStack(alignment: .top, spacing: JSpace.s) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(ClaudeUsageFormat.tokens(totals.tokens.total))
                        .font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(.notchPrimary)
                    Text("tokens").font(JFont.caption).foregroundStyle(.notchSecondary)
                    if totals.hasCost {
                        Text("~" + ClaudeUsageFormat.cost(totals.cost))
                            .font(.system(.callout, design: .rounded, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(.notchPrimary)
                        EstimateBadge()
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(period.title)
                .accessibilityValue(ClaudeUsageFormat.spoken(totals))
                .help(AgentUsageCopy.breakdown(totals))
                Text(AgentUsageCopy.split(totals.tokens))
                    .font(JFont.caption.monospacedDigit()).foregroundStyle(.notchSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            let days = summary.recentDays(period == .month ? 30 : 7)
            UsageSparkline(days: days, barWidth: period == .month ? 3 : 8)
                .frame(width: period == .month ? 118 : 86, height: 30)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(period == .month ? "Last 30 days" : "Last 7 days")
                .accessibilityValue(AgentUsageCopy.spokenDays(days))
        }
        UsageShareLine(title: "Projects", shares: breakdown.projects, total: totals.tokens.total, names: { $0 })
        UsageShareLine(title: "Models", shares: breakdown.models, total: totals.tokens.total,
                       names: AgentUsageCopy.shortModel)
    }
}

/// The Agents module's spending line: today's estimated cost and tokens, with this week and month beside it. Clicking
/// it shows or hides the full usage card.
struct AgentSpendLine: View {
    let usage: AgentUsageMonitor
    @Binding var showsDetails: Bool

    static let height: CGFloat = 36

    var body: some View {
        Button { showsDetails.toggle() } label: {
            HStack(alignment: .firstTextBaseline, spacing: JSpace.xs) {
                Text("Today").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.notchTertiary)
                if let summary = usage.summary(for: nil) {
                    let today = summary.totals(.today)
                    Text(today.hasCost ? "~" + ClaudeUsageFormat.cost(today.cost) : ClaudeUsageFormat.tokens(today.tokens.total))
                        .font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(.notchPrimary)
                    if today.hasCost {
                        Text(ClaudeUsageFormat.tokens(today.tokens.total) + " tokens")
                            .font(JFont.caption.monospacedDigit()).foregroundStyle(.notchSecondary)
                    } else {
                        Text("tokens").font(JFont.caption).foregroundStyle(.notchSecondary)
                    }
                    Spacer(minLength: JSpace.xs)
                    Text(rest(summary)).font(JFont.caption.monospacedDigit()).foregroundStyle(.notchSecondary)
                        .lineLimit(1)
                } else {
                    Text("Reading usage…").font(JFont.caption).foregroundStyle(.notchSecondary)
                    Spacer(minLength: JSpace.xs)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold)).foregroundStyle(.notchTertiary)
                    .rotationEffect(.degrees(showsDetails ? 180 : 0))
            }
            .padding(.horizontal, JSpace.s)
            .frame(height: Self.height)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .notchCard(radius: NotchStyle.rowRadius)
        .help(showsDetails ? "Hide usage details" : "Show usage by week, month, project and model (estimated)")
        .accessibilityLabel(accessibilityText)
        .accessibilityHint(showsDetails ? "Hides usage details" : "Shows usage details")
    }

    /// "Week ~$31 · Month ~$120", or tokens when there's no price.
    private func rest(_ summary: ClaudeUsageSummary) -> String {
        [UsagePeriod.week, .month].map { period in
            let totals = summary.totals(period)
            let value = totals.hasCost ? "~" + ClaudeUsageFormat.cost(totals.cost) : ClaudeUsageFormat.tokens(totals.tokens.total)
            return (period == .week ? "Week " : "Month ") + value
        }.joined(separator: " · ")
    }

    private var accessibilityText: String {
        guard let summary = usage.summary(for: nil) else { return "Agent spending, reading usage" }
        return "Spending today, estimated: " + ClaudeUsageFormat.spoken(summary.totals(.today))
    }
}

/// A small selectable capsule.
private struct UsageChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(selected ? AnyShapeStyle(NotchTone.notchPrimary) : AnyShapeStyle(NotchTone.notchSecondary))
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(selected ? AnyShapeStyle(JColor.accent.opacity(0.32)) : AnyShapeStyle(NotchTone.notchField),
                            in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// "est.", with the reason in its tooltip.
struct EstimateBadge: View {
    var body: some View {
        Text("est.")
            .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.notchTertiary)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(.notchField, in: .capsule)
            .help(AgentUsageCopy.estimate)
            .accessibilityLabel("Estimated. " + AgentUsageCopy.estimate)
    }
}

/// Bars for each day's tokens, today last and in the accent color.
struct UsageSparkline: View {
    let days: [ClaudeUsageSummary.Day]
    var barWidth: CGFloat = 8

    var body: some View {
        let peak = max(1, days.map(\.totals.tokens.total).max() ?? 1)
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(Array(days.enumerated()), id: \.offset) { index, day in
                let fraction = CGFloat(day.totals.tokens.total) / CGFloat(peak)
                RoundedRectangle(cornerRadius: min(2, barWidth / 2), style: .continuous)
                    .fill(index == days.count - 1 ? AnyShapeStyle(JColor.accent) : AnyShapeStyle(NotchTone.notchTrack))
                    .frame(width: barWidth, height: max(2, fraction * 30))
                    .frame(maxWidth: .infinity, alignment: .bottom)
                    .help("\(day.start.formatted(.dateTime.weekday(.abbreviated).month().day())): "
                          + ClaudeUsageFormat.line(day.totals))
            }
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
    }
}

/// "Projects  field-notes 62% · orbit-api 21% · +2".
private struct UsageShareLine: View {
    let title: String
    let shares: [ClaudeUsageSummary.Share]
    let total: Int
    let names: (String) -> String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: JSpace.xs) {
            Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(.notchTertiary)
                .frame(width: 48, alignment: .leading)
            Text(text).font(JFont.caption.monospacedDigit()).foregroundStyle(.notchSecondary)
                .lineLimit(1).truncationMode(.tail)
        }
        .accessibilityElement(children: .combine)
        .help(shares.prefix(8).map { "\(names($0.name)): \(ClaudeUsageFormat.line($0.totals))" }
            .joined(separator: "\n"))
    }

    private var text: String {
        guard !shares.isEmpty, total > 0 else { return "None yet" }
        var parts = shares.prefix(3).map { "\(names($0.name)) \(AgentUsageCopy.percent($0.totals.tokens.total, of: total))" }
        if shares.count > 3 { parts.append("+\(shares.count - 3)") }
        return parts.joined(separator: " · ")
    }
}

/// Connect, connected, or not installed, for one tool, in the notch.
struct AgentUsageConnectRow: View {
    let usage: AgentUsageMonitor
    let tool: UsageTool

    var body: some View {
        let status = usage.usage(tool)
        HStack(spacing: JSpace.s) {
            Image(systemName: tool.symbol).foregroundStyle(.notchSecondary).frame(width: 16).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(tool.title).font(NotchStyle.rowTitle).foregroundStyle(.notchPrimary)
                Text(status.problem ?? AgentUsageCopy.status(status.state, tool: tool))
                    .font(JFont.caption).foregroundStyle(status.problem == nil ? .notchSecondary : .notchPrimary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: JSpace.xs)
            switch status.state {
            case .notInstalled:
                EmptyView()
            case .disconnected:
                Button("Connect \(tool.title)") { usage.connect(tool) }
                    .buttonStyle(NotchPillButtonStyle(prominent: true))
                    .help(AgentUsageCopy.panelMessage(tool))
            case .unreadable:
                Button("Reconnect") { usage.connect(tool) }.buttonStyle(NotchPillButtonStyle())
            case .reading, .ready:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(JColor.complete)
                    .accessibilityLabel("Connected")
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
    }
}

/// A session found from its log being written to, with no hooks involved.
struct AgentLiveSessionRow: View {
    let session: UsageLiveSession

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "circle.dotted.circle").foregroundStyle(JColor.accent).frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: JSpace.xs) {
                    Text(session.project).font(NotchStyle.rowTitle).foregroundStyle(.notchPrimary).lineLimit(1)
                    Image(systemName: session.tool.symbol).imageScale(.small).foregroundStyle(.notchSecondary)
                        .accessibilityHidden(true)
                }
                Text([session.tool.title, session.model.map(AgentUsageCopy.shortModel)].compactMap { $0 }
                    .joined(separator: " · "))
                    .font(JFont.caption).foregroundStyle(.notchSecondary).lineLimit(1)
            }
            Spacer(minLength: JSpace.xs)
            Text("Active").font(JFont.caption).foregroundStyle(.notchSecondary).fixedSize()
        }
        .jRow()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(session.project), \(session.tool.title) running"
            + (session.model.map { ", \(AgentUsageCopy.shortModel($0))" } ?? ""))
        .help("Its log was written to in the last two minutes.")
    }
}

// MARK: Copy

enum AgentUsageCopy {
    static let estimate = "Estimated at Anthropic’s and OpenAI’s API list prices (\(ClaudeModelPrice.recorded)). "
        + "Subscriptions, ChatGPT plans, Amazon Bedrock, Google Vertex AI and negotiated rates bill differently. "
        + "Models without a known price count tokens only."
    static let explanation = "Eave reads only token counts, model names and project folder names from the session "
        + "logs of the tools you connect. Prompts, replies and code are skipped and never stored or shown, no "
        + "credentials are opened, and nothing leaves your Mac."

    static func panelMessage(_ tool: UsageTool) -> String {
        "Click Allow Access to let Eave read \(tool.title)’s session logs in \(tool.folderName). Eave only reads "
            + "token counts, on this Mac."
    }

    static func status(_ state: AgentUsageMonitor.State, tool: UsageTool) -> String {
        switch state {
        case .notInstalled: "Not installed on this Mac"
        case .disconnected: "Not connected"
        case .reading: "Connected · reading…"
        case .ready: "Connected"
        case .unreadable: "Can’t read \(tool.folderName) any more"
        }
    }

    /// "In 41K · Out 186K · Cache 4.4M".
    static func split(_ tokens: ClaudeTokenCounts) -> String {
        "In \(ClaudeUsageFormat.tokens(tokens.input)) · Out \(ClaudeUsageFormat.tokens(tokens.output)) · Cache "
            + ClaudeUsageFormat.tokens(tokens.cacheRead + tokens.cacheWrite)
    }

    static func breakdown(_ totals: ClaudeUsageTotals) -> String {
        let tokens = totals.tokens
        var lines = ["Input \(tokens.input.formatted())", "Output \(tokens.output.formatted())",
                     "Cache writes \(tokens.cacheWrite.formatted())", "Cache reads \(tokens.cacheRead.formatted())",
                     "\(totals.responses.formatted()) responses"]
        if totals.unpricedTokens > 0 {
            lines.append("\(totals.unpricedTokens.formatted()) tokens from models without a price aren’t in the cost")
        }
        return lines.joined(separator: "\n")
    }

    static func percent(_ part: Int, of total: Int) -> String {
        guard total > 0 else { return "0%" }
        let value = Double(part) / Double(total) * 100
        return value < 1 ? "<1%" : "\(Int(value.rounded()))%"
    }

    /// "claude-opus-5-6" → "opus-5-6"; "us.anthropic.claude-sonnet-4-5-v1:0" → "sonnet-4-5-v1:0".
    static func shortModel(_ model: String) -> String {
        var name = model
        if let range = name.range(of: "claude-", options: .backwards) { name = String(name[range.upperBound...]) }
        if let slash = name.lastIndex(of: "/") { name = String(name[name.index(after: slash)...]) }
        return name.isEmpty ? model : name
    }

    static func spokenDays(_ days: [ClaudeUsageSummary.Day]) -> String {
        days.map { "\($0.start.formatted(.dateTime.weekday(.wide))) \(ClaudeUsageFormat.tokens($0.totals.tokens.total))" }
            .joined(separator: ", ")
    }
}

/// The copy under its earlier name (first-run setup uses it).
typealias ClaudeUsageCopy = AgentUsageCopy

// MARK: Settings

/// Settings → Notch → Modules → Agent usage: connect each tool, and the full breakdown.
struct AgentUsageSettings: View {
    let usage: AgentUsageMonitor?
    @State private var period: UsagePeriod = .week
    @State private var tool: UsageTool?

    var body: some View {
        Section {
            ForEach(UsageTool.allCases, id: \.self) { tool in connection(tool) }
        } header: {
            Text("Agent usage")
        } footer: {
            Text(AgentUsageCopy.explanation + footerNote)
                .font(JFont.caption).foregroundStyle(.secondary)
        }
        .onAppear { usage?.checkInstalled() }
        if let usage, usage.anyConnected {
            Section {
                Picker("Period", selection: $period) {
                    ForEach(UsagePeriod.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if usage.connectedTools.count > 1 {
                    Picker("Tool", selection: $tool) {
                        Text("All tools").tag(UsageTool?.none)
                        ForEach(usage.connectedTools, id: \.self) { Text($0.title).tag(UsageTool?.some($0)) }
                    }
                }
                if let summary = usage.summary(for: tool.flatMap { usage.connectedTools.contains($0) ? $0 : nil }) {
                    AgentUsageDetail(summary: summary, period: period)
                } else {
                    Text("Reading usage…").foregroundStyle(.secondary)
                }
            } header: {
                Text("Usage")
            } footer: {
                Text(AgentUsageCopy.estimate).font(JFont.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// Finished Codex sessions are compressed and decoded once each, so they no longer need a caveat.
    private var footerNote: String { "" }

    @ViewBuilder private func connection(_ tool: UsageTool) -> some View {
        let status = usage?.usage(tool) ?? .init()
        LabeledContent {
            HStack {
                switch status.state {
                case .notInstalled:
                    EmptyView()
                case .disconnected:
                    Button("Connect \(tool.title)…") { usage?.connect(tool) }
                        .buttonStyle(.borderedProminent)
                case .unreadable:
                    Button("Reconnect…") { usage?.connect(tool) }
                    Button("Disconnect") { usage?.disconnect(tool) }
                case .reading, .ready:
                    Button("Disconnect") { usage?.disconnect(tool) }
                }
            }
            .disabled(usage == nil)
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(tool.title)
                    Text(status.problem ?? AgentUsageCopy.status(status.state, tool: tool))
                        .font(JFont.caption)
                        .foregroundStyle(status.problem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(JColor.attention))
                }
            } icon: {
                Image(systemName: tool.symbol)
            }
        }
    }
}

/// The settings breakdown: totals for each period, 30 days of bars, the split, and the top projects and models.
private struct AgentUsageDetail: View {
    let summary: ClaudeUsageSummary
    let period: UsagePeriod

    var body: some View {
        let totals = summary.totals(period)
        let breakdown = summary.breakdown(period)
        Grid(alignment: .leading, horizontalSpacing: JSpace.l, verticalSpacing: JSpace.xs) {
            GridRow {
                ForEach(UsagePeriod.allCases, id: \.self) { option in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(option.title).font(JFont.caption).foregroundStyle(.secondary)
                        Text(ClaudeUsageFormat.tokens(summary.totals(option).tokens.total))
                            .font(.system(.title3, design: .rounded, weight: .semibold)).monospacedDigit()
                        Text(summary.totals(option).hasCost ? "~" + ClaudeUsageFormat.cost(summary.totals(option).cost)
                             + " est." : "No price")
                            .font(JFont.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(option.title)
                    .accessibilityValue(ClaudeUsageFormat.spoken(summary.totals(option)))
                }
            }
        }
        LabeledContent("Last 30 days") {
            DaysChart(days: summary.recentDays(30)).frame(width: 240, height: 44)
                .accessibilityElement(children: .ignore)
                .accessibilityValue(AgentUsageCopy.spokenDays(summary.recentDays(7)))
        }
        LabeledContent("Input · output · cache") {
            Text(AgentUsageCopy.split(totals.tokens)).monospacedDigit().foregroundStyle(.secondary)
                .help(AgentUsageCopy.breakdown(totals))
        }
        shareList("Top projects", breakdown.projects, total: totals.tokens.total, names: { $0 })
        shareList("Top models", breakdown.models, total: totals.tokens.total, names: AgentUsageCopy.shortModel)
    }

    @ViewBuilder private func shareList(_ title: String, _ shares: [ClaudeUsageSummary.Share], total: Int,
                                        names: @escaping (String) -> String) -> some View {
        VStack(alignment: .leading, spacing: JSpace.xs) {
            Text(title).font(JFont.caption.weight(.semibold)).foregroundStyle(.secondary)
            if shares.isEmpty {
                Text("None yet").foregroundStyle(.secondary)
            }
            ForEach(shares.prefix(6), id: \.name) { share in
                HStack(spacing: JSpace.s) {
                    Text(names(share.name)).lineLimit(1).frame(width: 150, alignment: .leading)
                    GeometryReader { proxy in
                        Capsule().fill(JColor.accent.opacity(0.7))
                            .frame(width: max(2, proxy.size.width * CGFloat(share.totals.tokens.total)
                                    / CGFloat(max(1, total))))
                    }
                    .frame(height: 6)
                    Text(ClaudeUsageFormat.line(share.totals)).font(JFont.caption.monospacedDigit())
                        .foregroundStyle(.secondary).frame(width: 140, alignment: .trailing)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(names(share.name))
                .accessibilityValue("\(AgentUsageCopy.percent(share.totals.tokens.total, of: total)), "
                    + ClaudeUsageFormat.spoken(share.totals))
            }
        }
    }
}

/// Bars for the settings breakdown, today in the accent color.
private struct DaysChart: View {
    let days: [ClaudeUsageSummary.Day]

    var body: some View {
        let peak = max(1, days.map(\.totals.tokens.total).max() ?? 1)
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(days.enumerated()), id: \.offset) { index, day in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(index == days.count - 1 ? AnyShapeStyle(JColor.accent) : AnyShapeStyle(.tertiary))
                    .frame(height: max(2, 44 * CGFloat(day.totals.tokens.total) / CGFloat(peak)))
                    .help("\(day.start.formatted(.dateTime.month().day())): " + ClaudeUsageFormat.line(day.totals))
            }
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
    }
}
