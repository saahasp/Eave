import EaveDomain
import SwiftUI

// Owner: agents stream (Eave 2.6 · Notch Platform). The Agents module: runs reported by local tools through
// AgentActivity.swift, grouped by project, with each run's timeline (ADR 0020); sessions running now and the usage
// card for connected Claude Code and Codex folders, from ClaudeUsage.swift (ADR 0025, ADR 0032).

extension NotchModuleLayout {
    static let agents = NotchModuleLayout(naturalSize: CGSize(width: 440, height: 144), sizesItself: true)
}

struct NotchAgentsModule: View {
    let controller: NotchController
    let nowPlaying: Bool
    @State private var expanded: Set<String> = []
    @State private var showsEarlier = false
    @State private var showsSetup = false
    @State private var usagePeriod: UsagePeriod = .today
    @State private var usageTool: UsageTool?
    @AppStorage("notch.agents.usageDetails") private var showsUsageDetails = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var agents: AgentActivity { controller.agents }

    /// Where the full set-up steps live: docs/notes/notch-agents.md.
    static let instructions = URL(string: "https://github.com/saahasp/Eave/blob/main/docs/notes/notch-agents.md")!

    var body: some View {
        TimelineView(.everyMinute) { context in
            module(now: context.date)
        }
    }

    private func module(now: Date) -> some View {
        _ = agents.revision
        let (groups, earlier) = AgentProjectGroup.groups(agents.runs, at: now)
        let rows = groups.reduce(0) { $0 + $1.runs.count }
        let finished = agents.runs.contains { $0.status.isFinished }
        let usage = agents.usage
        let showsUsage = usage.anyConnected
        let live = Self.liveSessions(usage.liveSessions(at: now), runs: agents.runs, at: now)
        // Once usage is connected, an empty module shows spending and "No agents running" instead of the set-up help.
        let showsSetup = showsSetup || (agents.runs.isEmpty && live.isEmpty && !showsUsage)
        let connectRows = showsSetup ? connectTools.count : 0
        let height = Self.height(groups: groups.count, rows: rows, events: expandedEvents(groups),
                                 earlier: earlier.isEmpty ? nil : showsEarlier ? earlier.count : 0,
                                 setup: showsSetup, usage: showsUsage, usageDetails: showsUsage && showsUsageDetails,
                                 live: live.count, connectRows: connectRows, nowPlaying: nowPlaying)
        return VStack(alignment: .leading, spacing: JSpace.xs) {
            NotchModuleHeader(title: "Agents", count: agents.runs.isEmpty ? nil : agents.runs.count) {
                if finished {
                    Button("Clear Finished") { withAnimation(JMotion.standard(reduceMotion)) { agents.clearFinished() } }
                        .buttonStyle(NotchPillButtonStyle())
                        .help("Clear every done and failed run")
                }
                Button {
                    withAnimation(JMotion.standard(reduceMotion)) { self.showsSetup.toggle() }
                } label: {
                    Image(systemName: self.showsSetup ? "questionmark.circle.fill" : "questionmark.circle")
                }
                .buttonStyle(NotchIconButtonStyle.quiet(size: 26))
                .accessibilityLabel(self.showsSetup ? "Hide set-up instructions" : "Show set-up instructions")
                .help("Set up")
            }
            // Spending first, in one line; the full card only when asked for.
            if showsUsage {
                AgentSpendLine(usage: usage, showsDetails: Binding(get: { showsUsageDetails }, set: { value in
                    withAnimation(JMotion.standard(reduceMotion)) { showsUsageDetails = value }
                }))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if showsUsage && showsUsageDetails {
                        AgentUsageStrip(usage: usage, period: $usagePeriod, tool: $usageTool)
                            .padding(.bottom, JSpace.xs)
                            .transition(.opacity)
                    }
                    if showsSetup {
                        setup(empty: agents.runs.isEmpty && live.isEmpty)
                    }
                    if !live.isEmpty {
                        JGroupLabel(title: "Running now", count: live.count)
                        ForEach(live) { AgentLiveSessionRow(session: $0) }
                    } else if showsUsage && agents.runs.isEmpty && !showsSetup {
                        Text("No agents running right now.")
                            .font(JFont.caption).foregroundStyle(.notchSecondary)
                            .padding(.horizontal, JSpace.s).padding(.vertical, JSpace.xs)
                    }
                    ForEach(groups, id: \.project) { group in
                        JGroupLabel(title: group.project, count: group.runs.count)
                        ForEach(group.runs) { run in runRow(run, now: now) }
                    }
                    if !earlier.isEmpty { earlierList(earlier, now: now) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .onChange(of: height, initial: true) { _, height in controller.sizeExpandedModule(.agents, height: height) }
        .onAppear(perform: agents.usage.moduleAppeared)
        .onDisappear(perform: agents.usage.moduleDisappeared)
    }

    // MARK: Rows

    private func runRow(_ run: AgentRun, now: Date) -> some View {
        let appearance = run.appearance(at: now)
        let open = expanded.contains(run.id)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: appearance.symbol).foregroundStyle(appearance.color)
                    .frame(width: 16).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: JSpace.xs) {
                        Text(run.displayTitle).font(NotchStyle.rowTitle).foregroundStyle(.notchPrimary).lineLimit(1)
                        Image(systemName: run.source.symbol).imageScale(.small).foregroundStyle(.notchSecondary)
                            .accessibilityHidden(true)
                    }
                    Text(run.detail ?? appearance.label)
                        .font(JFont.caption).foregroundStyle(.notchSecondary).lineLimit(1)
                }
                Spacer(minLength: JSpace.xs)
                elapsed(run, now: now)
                    .font(JFont.caption.monospacedDigit()).foregroundStyle(.notchSecondary).lineLimit(1).fixedSize()
                JRowActions {
                    Button("Clear", systemImage: "xmark") { clear(run) }
                        .accessibilityLabel("Clear \(run.displayTitle)").help("Clear")
                }
                Button { toggle(run) } label: {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(open ? 90 : 0))
                }
                .buttonStyle(NotchIconButtonStyle.quiet(size: 22))
                .accessibilityLabel(open ? "Hide timeline" : "Show timeline")
                .help(open ? "Hide timeline" : "Show timeline")
            }
            if open { timeline(run) }
        }
        .jRow()
        .contextMenu {
            Button(open ? "Hide Timeline" : "Show Timeline") { toggle(run) }
            Button("Clear") { clear(run) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel(run, now: now, status: appearance.label))
        .accessibilityAction(named: open ? "Hide timeline" : "Show timeline") { toggle(run) }
        .accessibilityAction(named: "Clear") { clear(run) }
    }

    /// The current turn's elapsed time while active, its duration once finished.
    @ViewBuilder private func elapsed(_ run: AgentRun, now: Date) -> some View {
        if run.status.isActive, AgentRunBook.phase(of: run, at: now) == .active {
            Text(timerInterval: run.turnStarted...Date.distantFuture, countsDown: false)
        } else if let finished = run.finished {
            Text(AgentDuration.short(finished.timeIntervalSince(run.turnStarted)))
        } else {
            Text(run.updated, format: .dateTime.hour().minute())
        }
    }

    private func timeline(_ run: AgentRun) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(run.timeline.reversed().enumerated()), id: \.offset) { _, event in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(event.date, format: .dateTime.hour().minute().second())
                        .monospacedDigit().foregroundStyle(.notchTertiary)
                    Text(event.status.title).foregroundStyle(.notchSecondary).fixedSize()
                    if let detail = event.detail { Text(detail).foregroundStyle(.notchPrimary).lineLimit(2) }
                }
                .font(JFont.caption)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.leading, 22)
        .padding(.top, 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Timeline")
    }

    private func earlierList(_ runs: [AgentRun], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                withAnimation(JMotion.standard(reduceMotion)) { showsEarlier.toggle() }
            } label: {
                HStack(spacing: JSpace.xs) {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(showsEarlier ? 90 : 0))
                        .imageScale(.small)
                    JGroupLabel(title: "Earlier", count: runs.count)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Earlier, \(runs.count) finished")
            .accessibilityValue(showsEarlier ? "Expanded" : "Collapsed")
            if showsEarlier {
                ForEach(runs) { run in
                    let appearance = run.appearance(at: now)
                    HStack(spacing: 6) {
                        Image(systemName: appearance.symbol).foregroundStyle(appearance.color).frame(width: 16)
                            .accessibilityHidden(true)
                        Text(run.displayTitle).font(NotchStyle.rowTitle).foregroundStyle(.notchPrimary).lineLimit(1)
                        Text(run.projectName).font(JFont.caption).foregroundStyle(.notchSecondary).lineLimit(1)
                        Spacer(minLength: JSpace.xs)
                        Text(run.updated, format: .dateTime.hour().minute())
                            .font(JFont.caption.monospacedDigit()).foregroundStyle(.notchSecondary).fixedSize()
                        JRowActions {
                            Button("Clear", systemImage: "xmark") { clear(run) }
                                .accessibilityLabel("Clear \(run.displayTitle)").help("Clear")
                        }
                    }
                    .jRow()
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("\(run.displayTitle), \(run.projectName), \(appearance.label)")
                    .accessibilityAction(named: "Clear") { clear(run) }
                }
            }
        }
    }

    /// Tools to offer in the set-up area: every tool, while any of them is still to connect.
    private var connectTools: [UsageTool] {
        let usage = agents.usage
        return UsageTool.allCases.contains { usage.usage($0).state == .disconnected || usage.usage($0).state == .unreadable }
            ? UsageTool.allCases : []
    }

    private func setup(empty: Bool) -> some View {
        VStack(alignment: .leading, spacing: JSpace.xs) {
            if empty {
                Text("No agent runs yet.").font(NotchStyle.rowTitle).foregroundStyle(.notchPrimary)
            }
            if !connectTools.isEmpty {
                Text("Connect a tool to see its tokens, estimated cost and running sessions. Eave only reads token "
                     + "counts, on this Mac.")
                    .font(JFont.caption).foregroundStyle(.notchSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(connectTools, id: \.self) { AgentUsageConnectRow(usage: agents.usage, tool: $0) }
            }
            Text("For what's waiting for you and what finished, add the hooks in the setup guide.")
                .font(JFont.caption).foregroundStyle(.notchSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Link("Open the Setup Guide", destination: Self.instructions)
                .font(JFont.caption)
        }
        .padding(.vertical, JSpace.xs)
        .accessibilityElement(children: .contain)
    }

    // MARK: Actions

    private func toggle(_ run: AgentRun) {
        withAnimation(JMotion.standard(reduceMotion)) {
            if expanded.contains(run.id) { expanded.remove(run.id) } else { expanded.insert(run.id) }
        }
    }

    private func clear(_ run: AgentRun) {
        withAnimation(JMotion.standard(reduceMotion)) {
            expanded.remove(run.id)
            agents.clear(run.id)
        }
    }

    private func accessibilityLabel(_ run: AgentRun, now: Date, status: String) -> String {
        var parts = [run.displayTitle, run.source.title, status]
        if let detail = run.detail { parts.append(detail) }
        if run.status.isActive {
            parts.append("started at \(run.turnStarted.formatted(date: .omitted, time: .shortened))")
        } else if let finished = run.finished {
            parts.append("took \(AgentDuration.short(finished.timeIntervalSince(run.turnStarted)))")
        }
        return parts.joined(separator: ", ")
    }

    private func expandedEvents(_ groups: [AgentProjectGroup]) -> Int {
        groups.flatMap(\.runs).filter { expanded.contains($0.id) }.reduce(0) { $0 + $1.timeline.count }
    }

    /// Sessions found from their logs, without the ones a hook already reports as an active run for the same tool
    /// and project, so a session shows once.
    static func liveSessions(_ sessions: [UsageLiveSession], runs: [AgentRun], at now: Date) -> [UsageLiveSession] {
        let active = runs.filter { $0.status.isActive && AgentRunBook.phase(of: $0, at: now) == .active }
        return sessions.filter { session in
            !active.contains { $0.source == session.tool.source && ($0.project == nil || $0.project == session.project) }
        }
    }

    /// Sized to the rows shown, up to a bounded scrolling region (ADR 0003).
    static func height(groups: Int, rows: Int, events: Int, earlier: Int?, setup: Bool, usage: Bool = false,
                       usageDetails: Bool = false, live: Int = 0, connectRows: Int = 0, nowPlaying: Bool) -> CGFloat {
        var height: CGFloat = 112 + CGFloat(groups) * 21 + CGFloat(rows) * 38 + CGFloat(min(events, 8)) * 16
        if let earlier { height += 22 + CGFloat(min(earlier, 4)) * 26 }
        if setup { height += 84 + CGFloat(connectRows) * 36 + (connectRows > 0 ? 18 : 0) }
        if live > 0 { height += 21 + CGFloat(live) * 38 }
        // The usage card (ADR 0025, ADR 0032).
        if usage { height += AgentSpendLine.height + JSpace.xs }
        if usageDetails { height += AgentUsageStrip.height + JSpace.xs }
        return NotchPanelSizing.withPlayback(min(usage ? 380 : 320, max(144, height)), nowPlaying: nowPlaying)
    }
}
