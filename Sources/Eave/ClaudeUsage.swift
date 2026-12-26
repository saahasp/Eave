import AppKit
import Darwin
import Foundation
import EaveDomain
import Observation
import SwiftUI

// Owner: system and utilities pack (Eave 2.6). Claude Code usage for the Agents module (ADR 0025): opt-in, off by
// default. Eave is sandboxed, so it reads ~/.claude only through a folder the person chooses in an open panel, kept
// as a read-only security-scoped bookmark (the existing user-selected read-only entitlement covers it). The scanner in
// EaveDomain/ClaudeUsage.swift reads only the token counts on assistant lines, incrementally and off the main actor.
// Nothing is logged or sent anywhere, and no token, key or credential file is ever opened.

/// Scans on a background executor. Holds the scanner's per-file positions between passes.
actor ClaudeUsageReader {
    private var scanner = ClaudeUsageScanner()

    struct Result: Sendable {
        var summary: ClaudeUsageSummary
        var pending: Bool
        var readable: Bool
    }

    /// One incremental pass under `root`, inside the security scope of `scope` when it has one.
    func scan(root: URL, scope: URL, now: Date, calendar: Calendar) -> Result {
        let accessing = scope.startAccessingSecurityScopedResource()
        defer { if accessing { scope.stopAccessingSecurityScopedResource() } }
        let readable = FileManager.default.isReadableFile(atPath: root.path)
        let pass = readable ? scanner.scan(root: root, now: now, calendar: calendar) : .init(pending: false, filesRead: 0, bytesRead: 0)
        return Result(summary: scanner.ledger.summary(now: now, calendar: calendar), pending: pass.pending,
                      readable: readable)
    }

    func reset() { scanner = ClaudeUsageScanner() }
}

/// Today's and this week's Claude Code tokens. Created by `AgentActivity`; reach it as `controller.agents.usage`.
/// Reads nothing until the person turns it on and chooses the folder, and never before the notch starts, so gallery
/// renders touch no files.
@Observable @MainActor
final class ClaudeUsageMonitor {
    enum State: Equatable {
        /// Turned off in settings.
        case off
        /// On, but no folder has been chosen (or the saved access no longer resolves).
        case needsFolder
        case reading
        case ready
        /// The chosen folder can't be read any more.
        case unreadable
    }

    private(set) var state: State = .off
    private(set) var summary: ClaudeUsageSummary?
    private(set) var updated: Date?
    /// A short message after a folder choice that wasn't a Claude folder. Never includes paths.
    private(set) var problem: String?

    @ObservationIgnored let preferences: NotchAgentsPreferences
    @ObservationIgnored private let reader = ClaudeUsageReader()
    @ObservationIgnored private var running = false
    @ObservationIgnored private var previewing = false
    @ObservationIgnored private var moduleViews = 0
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var scanning: Task<Void, Never>?
    @ObservationIgnored private var rescan = false
    @ObservationIgnored private var folder: (scope: URL, root: URL)?
    @ObservationIgnored var calendar = Calendar.autoupdatingCurrent

    /// While the Agents module is open.
    static let visibleInterval: Duration = .seconds(60)
    /// Otherwise, for the closed tab's line. Each pass reads only what was appended.
    static let backgroundInterval: Duration = .seconds(15 * 60)

    init(preferences: NotchAgentsPreferences) {
        self.preferences = preferences
    }

    var enabled: Bool { preferences.claudeUsage }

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
    }

    func moduleAppeared() {
        moduleViews += 1
        guard running else { return }
        refreshNow()
        schedule()
    }

    func moduleDisappeared() {
        moduleViews = max(0, moduleViews - 1)
        if running { schedule() }
    }

    /// After an agent run finishes, its last response is in the log.
    func runFinished() {
        guard running, enabled, state == .ready || state == .reading else { return }
        loop?.cancel()
        loop = Task { [weak self] in
            // Claude Code writes the final line around the time the Stop hook fires; give it a moment.
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled else { return }
            self.refreshNow()
            self.schedule()
        }
    }

    private func observePreferences() {
        withObservationTracking {
            _ = (preferences.claudeUsage, preferences.claudeUsageFolder)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.running else { return }
                self.reconcile()
                self.observePreferences()
            }
        }
    }

    private func reconcile() {
        guard enabled else {
            state = .off
            summary = nil
            updated = nil
            folder = nil
            loop?.cancel()
            loop = nil
            Task { await reader.reset() }
            return
        }
        guard let resolved = resolveFolder() else {
            folder = nil
            summary = nil
            state = .needsFolder
            return
        }
        if folder?.root != resolved.root {
            Task { await reader.reset() }
            summary = nil
        }
        folder = resolved
        if summary == nil { state = .reading }
        refreshNow()
        schedule()
    }

    private func schedule() {
        loop?.cancel()
        loop = nil
        guard running, enabled, folder != nil else { return }
        let interval = moduleViews > 0 ? Self.visibleInterval : Self.backgroundInterval
        loop = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval, tolerance: interval / 4) } catch { return }
                self?.refreshNow()
            }
        }
    }

    /// Starts an incremental pass, or queues one behind the pass already running.
    func refreshNow() {
        guard running, enabled, let folder else { return }
        guard scanning == nil else { rescan = true; return }
        let reader = reader
        let calendar = calendar
        scanning = Task(priority: .utility) { [weak self] in
            let result = await reader.scan(root: folder.root, scope: folder.scope, now: .now, calendar: calendar)
            guard let self else { return }
            self.scanning = nil
            guard self.running, self.enabled, self.folder?.root == folder.root else { return }
            if result.readable {
                if result.summary != self.summary { self.summary = result.summary }
                self.state = .ready
                self.updated = .now
            } else {
                self.state = .unreadable
            }
            // A first scan of a large folder continues in further passes.
            if result.pending || self.rescan {
                self.rescan = false
                try? await Task.sleep(for: .milliseconds(result.pending ? 250 : 0))
                self.refreshNow()
            }
        }
    }

    // MARK: Folder access

    /// The person's real home folder; in the sandbox `homeDirectoryForCurrentUser` is the container.
    static var realHome: URL {
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: directory), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    /// Asks for the `.claude` folder in an open panel and keeps read-only access to it. Turning usage on without a
    /// folder lands here; the panel is the person's explicit choice, which is what the sandbox requires.
    func chooseFolder() {
        problem = nil
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = Self.realHome.appendingPathComponent(".claude", isDirectory: true)
        panel.prompt = "Allow"
        panel.message = "Choose the .claude folder in your home folder. Eave keeps only the token counts from Claude "
            + "Code’s session logs, on this Mac."
        panel.begin { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, response == .OK, let url = panel.url else { return }
                self.adopt(url)
            }
        }
    }

    private func adopt(_ url: URL) {
        guard Self.scanRoot(for: url) != nil else {
            problem = "That isn’t a Claude Code folder. Choose .claude in your home folder."
            return
        }
        guard let bookmark = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                                   includingResourceValuesForKeys: nil, relativeTo: nil) else {
            problem = "Eave couldn’t keep access to that folder."
            return
        }
        preferences.claudeUsageFolder = bookmark
        preferences.claudeUsage = true
    }

    /// Removes the saved folder access. Usage stays on and asks for a folder again.
    func forgetFolder() {
        preferences.claudeUsageFolder = nil
        Task { await reader.reset() }
    }

    /// `projects` inside the chosen `.claude` folder, or the chosen folder when it is `projects` itself. Anything else
    /// is refused, so a person who picks their whole home folder doesn't get it scanned.
    nonisolated static func scanRoot(for folder: URL) -> URL? {
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        var isDirectory: ObjCBool = false
        let projects = folder.appendingPathComponent("projects", isDirectory: true)
        if FileManager.default.fileExists(atPath: projects.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return projects
        }
        if folder.lastPathComponent == "projects", folder.deletingLastPathComponent().lastPathComponent == ".claude" {
            return folder
        }
        return nil
    }

    private func resolveFolder() -> (scope: URL, root: URL)? {
        guard let data = preferences.claudeUsageFolder else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        if stale {
            let accessing = url.startAccessingSecurityScopedResource()
            if let fresh = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                                 includingResourceValuesForKeys: nil, relativeTo: nil) {
                preferences.claudeUsageFolder = fresh
            }
            if accessing { url.stopAccessingSecurityScopedResource() }
        }
        guard let root = Self.scanRoot(for: url) else { return nil }
        return (url, root)
    }

    // MARK: Gallery

    /// Synthetic totals for gallery renders.
    static var gallerySample: ClaudeUsageSummary {
        let today = ClaudeTokenCounts(input: 41_200, output: 186_400, cacheWrite5m: 512_000, cacheRead: 3_870_000)
        let week = ClaudeTokenCounts(input: 402_000, output: 1_310_000, cacheWrite5m: 4_210_000, cacheRead: 28_400_000)
        let price = ClaudeModelPrice.price(for: "claude-opus-5-6")!
        return ClaudeUsageSummary(
            today: .init(tokens: today, cost: price.cost(today), responses: 212),
            week: .init(tokens: week, cost: price.cost(week), responses: 1_604),
            models: [.init(model: "claude-opus-5-6", totals: .init(tokens: week, cost: price.cost(week), responses: 1_604))])
    }

    /// Render gallery only: a fixed summary with no file access.
    func preview(_ summary: ClaudeUsageSummary?, state: State = .ready) {
        previewing = true
        self.summary = summary
        self.state = state
        updated = summary == nil ? nil : .now
    }
}

/// The Agents module's usage strip: today and this week, with an estimate label.
struct ClaudeUsageStrip: View {
    let usage: ClaudeUsageMonitor

    var body: some View {
        HStack(alignment: .center, spacing: JSpace.s) {
            Image(systemName: "sparkle").foregroundStyle(JColor.accent).accessibilityHidden(true)
            switch usage.state {
            case .off:
                EmptyView()
            case .needsFolder:
                Text(usage.problem ?? "Choose the .claude folder to show Claude Code usage.")
                    .font(JFont.caption).foregroundStyle(.notchSecondary).lineLimit(2)
                Spacer(minLength: 0)
                Button("Choose Folder…") { usage.chooseFolder() }
                    .buttonStyle(NotchPillButtonStyle(prominent: true))
                    .help("Eave reads only token counts from Claude Code’s logs, on this Mac.")
            case .unreadable:
                Text("The .claude folder can’t be read.").font(JFont.caption).foregroundStyle(.notchSecondary)
                Spacer(minLength: 0)
                Button("Choose Again…") { usage.chooseFolder() }.buttonStyle(NotchPillButtonStyle())
            case .reading where usage.summary == nil:
                Text("Reading Claude Code usage…").font(JFont.caption).foregroundStyle(.notchSecondary)
                Spacer(minLength: 0)
            case .reading, .ready:
                if let summary = usage.summary {
                    period("Today", summary.today)
                    Divider().frame(height: 22)
                    period("This week", summary.week)
                    Spacer(minLength: 0)
                    Text("Estimate")
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(.notchTertiary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.notchField, in: .capsule)
                        .help(ClaudeUsageCopy.estimate)
                        .accessibilityLabel("Costs are estimates. " + ClaudeUsageCopy.estimate)
                }
            }
        }
        .padding(.vertical, 6).padding(.horizontal, JSpace.s)
        .notchCard(radius: NotchStyle.rowRadius)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Claude Code usage")
    }

    private func period(_ title: String, _ totals: ClaudeUsageTotals) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(.notchSecondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(ClaudeUsageFormat.tokens(totals.tokens.total))
                    .font(.system(.callout, design: .rounded, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(.notchPrimary)
                if totals.tokens.total > totals.unpricedTokens {
                    Text("~" + ClaudeUsageFormat.cost(totals.cost))
                        .font(JFont.caption.monospacedDigit()).foregroundStyle(.notchSecondary)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(ClaudeUsageFormat.spoken(totals))
        .help(breakdown(totals))
    }

    private func breakdown(_ totals: ClaudeUsageTotals) -> String {
        let tokens = totals.tokens
        var lines = ["Input \(tokens.input.formatted())", "Output \(tokens.output.formatted())",
                     "Cache writes \(tokens.cacheWrite.formatted())", "Cache reads \(tokens.cacheRead.formatted())",
                     "\(totals.responses.formatted()) responses"]
        if totals.unpricedTokens > 0 {
            lines.append("\(totals.unpricedTokens.formatted()) tokens from models without a price aren’t in the cost")
        }
        return lines.joined(separator: "\n")
    }
}

enum ClaudeUsageCopy {
    static let estimate = "Estimated at Anthropic’s API list prices (\(ClaudeModelPrice.recorded)). Claude subscriptions, "
        + "Amazon Bedrock, Google Vertex AI and negotiated rates bill differently."
    static let explanation = "Reads Claude Code’s session logs in ~/.claude/projects, from the folder you choose, and "
        + "keeps only token counts and model names. Prompts and replies are skipped and never stored or shown, no "
        + "credentials are opened, and nothing leaves your Mac."
}
