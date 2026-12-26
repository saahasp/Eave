import Foundation

// Coding-agent usage (ADR 0025, ADR 0032). Reads the token counts Claude Code and Codex write to their local session
// logs (`~/.claude/projects/**/*.jsonl`, `~/.codex/sessions/**/rollout-*.jsonl`) to show today's, this week's and this
// month's tokens, an estimated cost, and where the tokens went, in the Agents module. Read-only, incremental, and local:
// nothing leaves the Mac, nothing is logged, and only token counts, model names, timestamps and a project display name
// (one folder name) are kept. Prompts, replies, tool results, full paths and credentials are never kept. The app runs
// the scanners off the main actor inside a security-scoped folder the person allowed (ClaudeUsage.swift). The Claude
// Code format is in this file; Codex's is in CodexUsage.swift; tools, folder rules and project names in AgentUsage.swift.

/// Token counts by billing class.
public struct ClaudeTokenCounts: Equatable, Sendable {
    public var input: Int
    public var output: Int
    /// Cache writes with the 5-minute lifetime (and writes whose lifetime isn't reported).
    public var cacheWrite5m: Int
    public var cacheWrite1h: Int
    public var cacheRead: Int

    public init(input: Int = 0, output: Int = 0, cacheWrite5m: Int = 0, cacheWrite1h: Int = 0, cacheRead: Int = 0) {
        self.input = input
        self.output = output
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
        self.cacheRead = cacheRead
    }

    public static let zero = ClaudeTokenCounts()

    public var cacheWrite: Int { cacheWrite5m + cacheWrite1h }
    public var total: Int { input + output + cacheWrite + cacheRead }

    public static func + (lhs: Self, rhs: Self) -> Self {
        Self(input: lhs.input + rhs.input, output: lhs.output + rhs.output,
             cacheWrite5m: lhs.cacheWrite5m + rhs.cacheWrite5m, cacheWrite1h: lhs.cacheWrite1h + rhs.cacheWrite1h,
             cacheRead: lhs.cacheRead + rhs.cacheRead)
    }

    public static func += (lhs: inout Self, rhs: Self) { lhs = lhs + rhs }
}

/// One API response's usage, from one line of a Claude Code or Codex session log.
public struct ClaudeUsageRecord: Equatable, Sendable {
    /// De-duplicates the several lines Claude Code writes for one response (one per content block, each repeating the
    /// same usage): the message ID with the request ID, or the file position for a line without either.
    public var key: String
    public var model: String
    public var date: Date
    public var tokens: ClaudeTokenCounts
    /// A display name for where the tokens were spent: one folder name, never a path (`UsageProjectName`).
    public var project: String

    public init(key: String, model: String, date: Date, tokens: ClaudeTokenCounts,
                project: String = UsageProjectName.other) {
        self.key = key
        self.model = model
        self.date = date
        self.tokens = tokens
        self.project = project
    }
}

public enum ClaudeUsageParser {
    /// A count above this is a corrupt line, not usage.
    static let maximumCount = 1_000_000_000
    static let maximumModelLength = 80
    static let maximumKeyLength = 200

    /// The bytes every usage line contains; anything else is skipped without decoding.
    static let usageMarker = Data("\"usage\"".utf8)
    static let assistantMarker = Data("\"assistant\"".utf8)

    private struct Line: Decodable {
        var type: String?
        var timestamp: String?
        var requestId: String?
        var message: Message?
    }

    private struct Message: Decodable {
        var id: String?
        var model: String?
        var role: String?
        var usage: Usage?
    }

    private struct Usage: Decodable {
        var input_tokens: Int?
        var output_tokens: Int?
        var cache_creation_input_tokens: Int?
        var cache_read_input_tokens: Int?
        var cache_creation: CacheCreation?
    }

    private struct CacheCreation: Decodable {
        var ephemeral_5m_input_tokens: Int?
        var ephemeral_1h_input_tokens: Int?
    }

    /// The usage on one log line, or nil for any other kind of line, a malformed one, a local `<synthetic>` message
    /// or one with no tokens. `fallbackKey` identifies the line when it carries no message ID.
    public static func record(from line: Data, fallbackKey: String) -> ClaudeUsageRecord? {
        guard line.range(of: usageMarker) != nil, line.range(of: assistantMarker) != nil,
              let decoded = try? JSONDecoder().decode(Line.self, from: line),
              decoded.type == "assistant", let message = decoded.message, let usage = message.usage,
              let stamp = decoded.timestamp, let date = date(stamp) else { return nil }
        let model = String((message.model ?? "unknown").prefix(maximumModelLength))
        guard !model.hasPrefix("<") else { return nil }
        func count(_ value: Int?) -> Int? {
            guard let value else { return 0 }
            return (0...maximumCount).contains(value) ? value : nil
        }
        guard let input = count(usage.input_tokens), let output = count(usage.output_tokens),
              let creation = count(usage.cache_creation_input_tokens), let read = count(usage.cache_read_input_tokens),
              let fiveMinute = count(usage.cache_creation?.ephemeral_5m_input_tokens),
              let oneHour = count(usage.cache_creation?.ephemeral_1h_input_tokens) else { return nil }
        // The split by lifetime, when present, accounts for the whole write; otherwise every write is 5-minute.
        let split = fiveMinute + oneHour
        let tokens = ClaudeTokenCounts(input: input, output: output,
                                       cacheWrite5m: split > 0 ? fiveMinute + max(0, creation - split) : creation,
                                       cacheWrite1h: split > 0 ? oneHour : 0, cacheRead: read)
        guard tokens.total > 0 else { return nil }
        let key: String
        if let id = message.id, !id.isEmpty {
            key = String(("m:" + id + "|" + (decoded.requestId ?? "")).prefix(maximumKeyLength))
        } else {
            key = String(("f:" + fallbackKey).prefix(maximumKeyLength))
        }
        return ClaudeUsageRecord(key: key, model: model, date: date, tokens: tokens)
    }

    /// ISO 8601 with or without fractional seconds.
    static func date(_ text: String) -> Date? {
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return date }
        return try? Date(text, strategy: Date.ISO8601FormatStyle())
    }
}

/// List prices in US dollars per million tokens, as one local table for every tool (Anthropic for Claude Code, OpenAI
/// for Codex). An estimate only: subscriptions, Amazon Bedrock, Google Vertex AI, ChatGPT plans and negotiated rates
/// bill differently, and prices change. Recorded December 2026 (ADR 0025, ADR 0032). A model the table doesn't know is
/// counted in tokens and left out of the cost.
public struct ClaudeModelPrice: Equatable, Sendable {
    public var input: Double
    public var output: Double
    public var cacheWrite5m: Double
    public var cacheWrite1h: Double
    public var cacheRead: Double

    /// Anthropic: cache writes are 1.25× input for 5 minutes and 2× for an hour; reads vary by model.
    public init(input: Double, output: Double, cacheRead: Double) {
        self.input = input
        self.output = output
        cacheWrite5m = input * 1.25
        cacheWrite1h = input * 2
        self.cacheRead = cacheRead
    }

    /// OpenAI: cached input is discounted, and there's no separate charge for writing the cache.
    public static func openAI(input: Double, output: Double, cachedInput: Double) -> ClaudeModelPrice {
        var price = ClaudeModelPrice(input: input, output: output, cacheRead: cachedInput)
        price.cacheWrite5m = input
        price.cacheWrite1h = input
        return price
    }

    public static let recorded = "December 2026"

    /// Claude models, most specific first: the first family whose name appears in the model ID wins, so "opus-5-5" is
    /// matched before "opus-5". Model IDs from Bedrock or Vertex ("us.anthropic.claude-…", "bedrock-claude-…") match too.
    static let table: [(family: String, price: ClaudeModelPrice)] = [
        ("fable-5-2", .init(input: 8, output: 40, cacheRead: 0.20)),
        ("mythos-5-2", .init(input: 8, output: 40, cacheRead: 0.20)),
        ("fable-5-1", .init(input: 10, output: 50, cacheRead: 0.25)),
        ("mythos-5-1", .init(input: 10, output: 50, cacheRead: 0.25)),
        ("fable-5", .init(input: 10, output: 50, cacheRead: 1)),
        ("mythos-5", .init(input: 10, output: 50, cacheRead: 1)),
        ("opus-5-6", .init(input: 4, output: 20, cacheRead: 0.20)),
        ("opus-5-5", .init(input: 4, output: 20, cacheRead: 0.20)),
        ("opus-5", .init(input: 5, output: 25, cacheRead: 0.50)),
        ("opus-4-8", .init(input: 5, output: 25, cacheRead: 0.50)),
        ("opus-4-7", .init(input: 5, output: 25, cacheRead: 0.50)),
        ("opus-4-6", .init(input: 5, output: 25, cacheRead: 0.50)),
        ("opus-4-5", .init(input: 5, output: 25, cacheRead: 0.50)),
        ("opus-4", .init(input: 15, output: 75, cacheRead: 1.50)),
        ("sonnet-5-6", .init(input: 2, output: 10, cacheRead: 0.10)),
        ("sonnet-5-5", .init(input: 2, output: 10, cacheRead: 0.10)),
        ("sonnet-5", .init(input: 2, output: 10, cacheRead: 0.20)),
        ("sonnet-4", .init(input: 3, output: 15, cacheRead: 0.30)),
        ("sonnet-3-7", .init(input: 3, output: 15, cacheRead: 0.30)),
        ("haiku-5-5", .init(input: 0.10, output: 0.50, cacheRead: 0.01)),
        ("haiku-4-5", .init(input: 1, output: 5, cacheRead: 0.10)),
        ("haiku-3-5", .init(input: 0.80, output: 4, cacheRead: 0.08)),
    ]

    /// OpenAI models Codex runs. Matched as a whole family, not a substring, so "gpt-5" prices "gpt-5" and a dated
    /// "gpt-5-2025-08-07" but not "gpt-5-3-codex", which the table doesn't know and leaves unpriced.
    static let openAITable: [(family: String, price: ClaudeModelPrice)] = [
        ("gpt-5-2-codex", .openAI(input: 1.75, output: 14, cachedInput: 0.175)),
        ("gpt-5-2", .openAI(input: 1.75, output: 14, cachedInput: 0.175)),
        ("gpt-5-1-codex-max", .openAI(input: 1.25, output: 10, cachedInput: 0.125)),
        ("gpt-5-1-codex-mini", .openAI(input: 0.25, output: 2, cachedInput: 0.025)),
        ("gpt-5-1-codex", .openAI(input: 1.25, output: 10, cachedInput: 0.125)),
        ("gpt-5-1", .openAI(input: 1.25, output: 10, cachedInput: 0.125)),
        ("gpt-5-codex-mini", .openAI(input: 0.25, output: 2, cachedInput: 0.025)),
        ("gpt-5-codex", .openAI(input: 1.25, output: 10, cachedInput: 0.125)),
        ("gpt-5-mini", .openAI(input: 0.25, output: 2, cachedInput: 0.025)),
        ("gpt-5-nano", .openAI(input: 0.05, output: 0.40, cachedInput: 0.005)),
        ("gpt-5", .openAI(input: 1.25, output: 10, cachedInput: 0.125)),
        ("gpt-4-1-mini", .openAI(input: 0.40, output: 1.60, cachedInput: 0.10)),
        ("gpt-4-1", .openAI(input: 2, output: 8, cachedInput: 0.50)),
        ("o4-mini", .openAI(input: 1.10, output: 4.40, cachedInput: 0.275)),
        ("o3-mini", .openAI(input: 1.10, output: 4.40, cachedInput: 0.55)),
        ("o3", .openAI(input: 2, output: 8, cachedInput: 0.50)),
        ("codex-mini-latest", .openAI(input: 1.50, output: 6, cachedInput: 0.375)),
    ]

    /// The price for a model ID, or nil for one the tables don't know.
    public static func price(for model: String) -> ClaudeModelPrice? {
        let id = model.lowercased().replacingOccurrences(of: ".", with: "-")
        if let claude = table.first(where: { id.contains($0.family) }) { return claude.price }
        // An optional provider prefix ("openai/gpt-5"), then the family, then nothing or a non-version suffix.
        let bare = id.split(separator: "/").last.map(String.init) ?? id
        return openAITable.first { entry in
            guard bare.hasPrefix(entry.family) else { return false }
            let rest = bare.dropFirst(entry.family.count)
            if rest.isEmpty { return true }
            guard rest.first == "-" else { return false }
            let next = rest.dropFirst().prefix { $0 != "-" }
            // "-2025-08-07" (a dated snapshot) or "-latest" keep the family; "-3-codex" is a newer model.
            return next.allSatisfy(\.isNumber) ? next.count == 4 : true
        }?.price
    }

    /// The estimated cost in dollars.
    public func cost(_ tokens: ClaudeTokenCounts) -> Double {
        (Double(tokens.input) * input + Double(tokens.output) * output + Double(tokens.cacheWrite5m) * cacheWrite5m
            + Double(tokens.cacheWrite1h) * cacheWrite1h + Double(tokens.cacheRead) * cacheRead) / 1_000_000
    }
}

/// Totals for a period.
public struct ClaudeUsageTotals: Equatable, Sendable {
    public var tokens = ClaudeTokenCounts.zero
    /// Estimated dollars for the priced share.
    public var cost: Double = 0
    /// Tokens from models the price table doesn't know, which the cost leaves out.
    public var unpricedTokens = 0
    public var responses = 0

    public init(tokens: ClaudeTokenCounts = .zero, cost: Double = 0, unpricedTokens: Int = 0, responses: Int = 0) {
        self.tokens = tokens
        self.cost = cost
        self.unpricedTokens = unpricedTokens
        self.responses = responses
    }

    /// True when some of the tokens have a price, so a cost is worth showing.
    public var hasCost: Bool { tokens.total > unpricedTokens }

    mutating func add(_ record: ClaudeUsageRecord, cost recordCost: Double?) {
        tokens += record.tokens
        responses += 1
        if let recordCost { cost += recordCost } else { unpricedTokens += record.tokens.total }
    }

    public static func + (lhs: Self, rhs: Self) -> Self {
        Self(tokens: lhs.tokens + rhs.tokens, cost: lhs.cost + rhs.cost,
             unpricedTokens: lhs.unpricedTokens + rhs.unpricedTokens, responses: lhs.responses + rhs.responses)
    }
}

/// The periods the Agents module reports.
public enum UsagePeriod: String, CaseIterable, Sendable {
    case today, week, month

    public var title: String {
        switch self {
        case .today: "Today"
        case .week: "This week"
        case .month: "This month"
        }
    }

    public var shortTitle: String {
        switch self {
        case .today: "Today"
        case .week: "Week"
        case .month: "Month"
        }
    }
}

public struct ClaudeUsageSummary: Equatable, Sendable {
    public var today: ClaudeUsageTotals
    public var week: ClaudeUsageTotals
    public var month: ClaudeUsageTotals
    /// The last `dayCount` calendar days, oldest first, ending today.
    public var days: [Day]
    /// Where each period's tokens went.
    public var breakdowns: [UsagePeriod: Breakdown]
    public var weekStart: Date
    public var monthStart: Date

    public static let dayCount = 30

    /// A name (a model or a project) and its totals.
    public struct Share: Equatable, Sendable {
        public var name: String
        public var totals: ClaudeUsageTotals

        public init(name: String, totals: ClaudeUsageTotals) {
            self.name = name
            self.totals = totals
        }
    }

    public struct Breakdown: Equatable, Sendable {
        /// Most tokens first.
        public var models: [Share]
        /// Most tokens first.
        public var projects: [Share]

        public init(models: [Share] = [], projects: [Share] = []) {
            self.models = models
            self.projects = projects
        }
    }

    public struct Day: Equatable, Sendable {
        public var start: Date
        public var totals: ClaudeUsageTotals

        public init(start: Date, totals: ClaudeUsageTotals = .init()) {
            self.start = start
            self.totals = totals
        }
    }

    public init(today: ClaudeUsageTotals = .init(), week: ClaudeUsageTotals = .init(),
                month: ClaudeUsageTotals = .init(), days: [Day] = [], breakdowns: [UsagePeriod: Breakdown] = [:],
                weekStart: Date = .distantPast, monthStart: Date = .distantPast) {
        self.today = today
        self.week = week
        self.month = month
        self.days = days
        self.breakdowns = breakdowns
        self.weekStart = weekStart
        self.monthStart = monthStart
    }

    public func totals(_ period: UsagePeriod) -> ClaudeUsageTotals {
        switch period {
        case .today: today
        case .week: week
        case .month: month
        }
    }

    public func breakdown(_ period: UsagePeriod) -> Breakdown { breakdowns[period] ?? .init() }

    /// The last `count` days, oldest first.
    public func recentDays(_ count: Int) -> [Day] { Array(days.suffix(count)) }

    /// Totals for `records` at `now`. Records later than a few minutes past `now` (a skewed clock) are left out.
    public static func make(_ records: some Sequence<ClaudeUsageRecord>, now: Date, calendar: Calendar) -> Self {
        let weekStart = ClaudeUsageWindow.weekStart(now, calendar: calendar)
        let monthStart = ClaudeUsageWindow.monthStart(now, calendar: calendar)
        let dayStart = calendar.startOfDay(for: now)
        let dayStarts = ClaudeUsageWindow.dayStarts(endingAt: now, count: dayCount, calendar: calendar)
        let earliest = min(weekStart, monthStart, dayStarts.first ?? dayStart)
        var summary = Self(days: dayStarts.map { Day(start: $0) }, weekStart: weekStart, monthStart: monthStart)
        var models: [UsagePeriod: [String: ClaudeUsageTotals]] = [:]
        var projects: [UsagePeriod: [String: ClaudeUsageTotals]] = [:]
        let latest = now.addingTimeInterval(300)
        for record in records where record.date >= earliest && record.date <= latest {
            let cost = ClaudeModelPrice.price(for: record.model)?.cost(record.tokens)
            var periods: [UsagePeriod] = []
            if record.date >= monthStart { periods.append(.month) }
            if record.date >= weekStart { periods.append(.week) }
            if record.date >= dayStart { periods.append(.today) }
            for period in periods {
                switch period {
                case .today: summary.today.add(record, cost: cost)
                case .week: summary.week.add(record, cost: cost)
                case .month: summary.month.add(record, cost: cost)
                }
                models[period, default: [:]][record.model, default: .init()].add(record, cost: cost)
                projects[period, default: [:]][record.project, default: .init()].add(record, cost: cost)
            }
            // The last day starting at or before the record.
            if let index = dayStarts.lastIndex(where: { $0 <= record.date }) {
                summary.days[index].totals.add(record, cost: cost)
            }
        }
        for period in UsagePeriod.allCases {
            summary.breakdowns[period] = Breakdown(models: ranked(models[period] ?? [:]),
                                                   projects: ranked(projects[period] ?? [:]))
        }
        return summary
    }

    /// Several tools' summaries at the same moment, added together.
    public static func merged(_ summaries: [Self]) -> Self? {
        guard var result = summaries.first else { return nil }
        for other in summaries.dropFirst() {
            result.today = result.today + other.today
            result.week = result.week + other.week
            result.month = result.month + other.month
            if result.days.count == other.days.count {
                for index in result.days.indices { result.days[index].totals = result.days[index].totals + other.days[index].totals }
            }
            for period in UsagePeriod.allCases {
                let mine = result.breakdown(period)
                let theirs = other.breakdown(period)
                result.breakdowns[period] = Breakdown(models: merge(mine.models, theirs.models),
                                                      projects: merge(mine.projects, theirs.projects))
            }
        }
        return result
    }

    private static func merge(_ lhs: [Share], _ rhs: [Share]) -> [Share] {
        var totals: [String: ClaudeUsageTotals] = [:]
        for share in lhs + rhs { totals[share.name] = (totals[share.name] ?? .init()) + share.totals }
        return ranked(totals)
    }

    private static func ranked(_ totals: [String: ClaudeUsageTotals]) -> [Share] {
        totals.map { Share(name: $0.key, totals: $0.value) }
            .sorted { $0.totals.tokens.total != $1.totals.tokens.total
                ? $0.totals.tokens.total > $1.totals.tokens.total : $0.name < $1.name }
    }
}

/// The usage records inside the retained window, de-duplicated by key.
public struct ClaudeUsageLedger: Equatable, Sendable {
    public private(set) var records: [String: ClaudeUsageRecord] = [:]

    public init() {}

    /// Adds a record. A repeat of a key keeps the larger reading, since a later line for the same response can only
    /// carry the same or a more complete count.
    public mutating func insert(_ record: ClaudeUsageRecord) {
        if let existing = records[record.key], existing.tokens.total >= record.tokens.total { return }
        records[record.key] = record
    }

    /// Drops records before `start`.
    public mutating func prune(before start: Date) {
        records = records.filter { $0.value.date >= start }
    }

    public func summary(now: Date, calendar: Calendar) -> ClaudeUsageSummary {
        ClaudeUsageSummary.make(records.values, now: now, calendar: calendar)
    }
}

public enum ClaudeUsageWindow {
    /// The start of the calendar's week containing `date` (Sunday or Monday, by locale).
    public static func weekStart(_ date: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    /// The start of the calendar month containing `date`.
    public static func monthStart(_ date: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    /// The starts of the last `count` calendar days, oldest first, ending with today.
    public static func dayStarts(endingAt date: Date, count: Int, calendar: Calendar) -> [Date] {
        let today = calendar.startOfDay(for: date)
        return (0..<max(1, count)).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
    }

    /// The earliest moment any summary needs: this month, this week (which can start last month) and the last 30 days.
    public static func retentionStart(_ date: Date, calendar: Calendar) -> Date {
        let days = dayStarts(endingAt: date, count: ClaudeUsageSummary.dayCount, calendar: calendar)
        return min(weekStart(date, calendar: calendar), monthStart(date, calendar: calendar),
                   days.first ?? calendar.startOfDay(for: date))
    }
}

/// A session whose log was written to in the last couple of minutes: a Claude Code or Codex run in progress, found
/// without any hooks. In memory only; `id` is derived from the log's location and never shown.
public struct UsageLiveSession: Equatable, Sendable, Identifiable {
    public var id: String
    public var tool: UsageTool
    public var project: String
    public var model: String?
    public var lastActivity: Date

    /// A log appended within this many seconds counts as a running session.
    public static let window: TimeInterval = 120

    public init(id: String, tool: UsageTool, project: String, model: String?, lastActivity: Date) {
        self.id = id
        self.tool = tool
        self.project = project
        self.model = model
        self.lastActivity = lastActivity
    }

    public func isLive(at now: Date) -> Bool { now.timeIntervalSince(lastActivity) <= Self.window }
}

/// One tool's session-log format: which files hold usage, how to name their project and session, and how to read one
/// line. Each file has its own `FileState`, kept between passes and reset when the file is replaced.
public protocol UsageLogFormat: Sendable {
    associatedtype FileState: Sendable, Equatable
    static var tool: UsageTool { get }
    static func newState() -> FileState
    /// The usage on one complete line, or nil. `position` identifies the line (file and byte offset) for records
    /// without an ID of their own.
    static func record(from line: Data, position: String, state: inout FileState) -> ClaudeUsageRecord?
    /// The project display name for a file, from its location under the scan root (`relative` path components) and
    /// what its lines said so far.
    static func project(relative: [String], state: FileState) -> String
    /// Which session a file belongs to (a subagent's log belongs to its parent session).
    static func session(relative: [String]) -> String
    /// A folder (by its path components under the root) that can't hold logs from after `start`.
    static func skipsFolder(relative: [String], before start: Date, calendar: Calendar) -> Bool
}

/// Claude Code's `~/.claude/projects/<encoded project>/<session>.jsonl`, plus `<session>/subagents/*.jsonl`.
public enum ClaudeLogFormat: UsageLogFormat {
    /// Claude Code lines carry everything a record needs, so files keep no state.
    public struct FileState: Equatable, Sendable { public init() {} }

    public static var tool: UsageTool { .claudeCode }
    public static func newState() -> FileState { FileState() }

    public static func record(from line: Data, position: String, state: inout FileState) -> ClaudeUsageRecord? {
        ClaudeUsageParser.record(from: line, fallbackKey: position)
    }

    public static func project(relative: [String], state: FileState) -> String {
        relative.count >= 2 ? UsageProjectName.fromClaudeFolder(relative[0]) : UsageProjectName.other
    }

    public static func session(relative: [String]) -> String {
        guard relative.count >= 2 else { return relative.joined(separator: "/") }
        let name = relative[1].hasSuffix(".jsonl") ? String(relative[1].dropLast(6)) : relative[1]
        return relative[0] + "/" + name
    }

    /// Claude Code appends to an old session's file when it's resumed, so no folder is skipped by name.
    public static func skipsFolder(relative: [String], before start: Date, calendar: Calendar) -> Bool { false }
}

/// Reads one tool's session logs incrementally: each file is read from where the last pass stopped, only whole lines
/// are parsed, and files last modified before the retained window are never opened. A value type with no shared
/// state; the app owns one per tool inside an actor.
public struct UsageLogScanner<Format: UsageLogFormat>: Sendable {
    /// Bounds on one pass, so a first scan of a large folder is spread over several passes.
    public static var maximumFiles: Int { 20_000 }
    public static var maximumDepth: Int { 4 }
    public static var passBudget: Int { 32 << 20 }
    static var chunkSize: Int { 1 << 20 }
    /// A line longer than this (a huge tool result) is skipped; usage lines are a few kilobytes.
    static var maximumLine: Int { 8 << 20 }

    struct Cursor: Equatable, Sendable {
        var offset: UInt64
        var fileNumber: Int?
        /// Inside an over-long line: discard bytes until the next newline.
        var skipping = false
        var state: Format.FileState
        var lastModel: String?
    }

    public private(set) var ledger = ClaudeUsageLedger()
    private(set) var cursors: [String: Cursor] = [:]

    public init() {}

    public struct Pass: Equatable, Sendable {
        /// More bytes are waiting than this pass's budget allowed.
        public var pending: Bool
        public var filesRead: Int
        public var bytesRead: Int
        /// Sessions whose logs were written to within `UsageLiveSession.window` of the pass, most recent first.
        public var live: [UsageLiveSession]
        /// Logs from the retained window that the tool compressed (`.jsonl.zst`), decoded once each.
        public var compressedFiles: Int

        public init(pending: Bool = false, filesRead: Int = 0, bytesRead: Int = 0, live: [UsageLiveSession] = [],
                    compressedFiles: Int = 0) {
            self.pending = pending
            self.filesRead = filesRead
            self.bytesRead = bytesRead
            self.live = live
            self.compressedFiles = compressedFiles
        }
    }

    /// Reads whatever was appended under `root` since the last pass. Unreadable files and folders are skipped.
    @discardableResult
    public mutating func scan(root: URL, now: Date, calendar: Calendar, budget: Int = Self.passBudget) -> Pass {
        let start = ClaudeUsageWindow.retentionStart(now, calendar: calendar)
        ledger.prune(before: start)
        var pass = Pass()
        var seen: Set<String> = []
        var live: [String: UsageLiveSession] = [:]
        var remaining = budget
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
                                      .contentModificationDateKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return pass }
        var files = 0
        while let url = enumerator.nextObject() as? URL {
            let level = enumerator.level
            if level > Self.maximumDepth { enumerator.skipDescendants() }
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true else {
                continue
            }
            let relative = Array(url.pathComponents.suffix(level))
            if values.isDirectory == true {
                if Format.skipsFolder(relative: relative, before: start, calendar: calendar) {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard values.isRegularFile == true else { continue }
            let modified = values.contentModificationDate ?? .distantPast
            if url.lastPathComponent.hasSuffix(".jsonl.zst") {
                // A finished session the tool compressed. Read once, whole; it never changes after that.
                let path = url.path
                files += 1
                if files > Self.maximumFiles { break }
                seen.insert(path)
                guard modified >= start || cursors[path] != nil else { continue }
                if modified >= start { pass.compressedFiles += 1 }
                let size = UInt64(max(0, values.fileSize ?? 0))
                if remaining > 0 {
                    let read = readCompressed(url, path: path, relative: relative, size: size)
                    if read > 0 { pass.filesRead += 1 }
                    pass.bytesRead += read
                    remaining -= read
                } else if cursors[path]?.offset != size {
                    pass.pending = true
                }
                continue
            }
            guard url.pathExtension == "jsonl" else { continue }
            files += 1
            if files > Self.maximumFiles { break }
            let path = url.path
            seen.insert(path)
            guard modified >= start || cursors[path] != nil else { continue }
            if remaining > 0 {
                let read = readAppended(url, path: path, relative: relative, size: UInt64(max(0, values.fileSize ?? 0)), budget: remaining,
                                        pending: &pass.pending)
                if read > 0 { pass.filesRead += 1 }
                pass.bytesRead += read
                remaining -= read
            } else if UInt64(values.fileSize ?? 0) > cursors[path]?.offset ?? 0 {
                pass.pending = true
            }
            if now.timeIntervalSince(modified) <= UsageLiveSession.window {
                let session = Format.session(relative: relative)
                let cursor = cursors[path]
                let state = cursor?.state ?? Format.newState()
                let found = UsageLiveSession(id: Format.tool.rawValue + ":" + session, tool: Format.tool,
                                             project: Format.project(relative: relative, state: state),
                                             model: cursor?.lastModel, lastActivity: min(modified, now))
                if let existing = live[session], existing.lastActivity >= found.lastActivity {
                    if existing.model == nil, found.model != nil { live[session]?.model = found.model }
                } else {
                    live[session] = found
                }
            }
        }
        // Forget files that were removed, so a later file at the same path starts from its beginning.
        cursors = cursors.filter { seen.contains($0.key) }
        ledger.prune(before: start)
        pass.live = live.values.sorted { $0.lastActivity > $1.lastActivity }
        return pass
    }

    /// Decompresses a `.jsonl.zst` log and records the usage on its lines, unless this exact file was read before.
    /// Positions use the uncompressed name, because the tool compresses the same `.jsonl` it was appending to: a session
    /// read while it ran keeps its record keys after compression, so nothing counts twice. Returns the bytes decoded.
    private mutating func readCompressed(_ url: URL, path: String, relative: [String], size: UInt64) -> Int {
        let number = (try? FileManager.default.attributesOfItem(atPath: path))?[.systemFileNumber] as? Int
        if let cursor = cursors[path], cursor.offset == size, cursor.fileNumber == number { return 0 }
        var cursor = Cursor(offset: size, fileNumber: number, state: Format.newState())
        defer { cursors[path] = cursor }
        // Unreadable or malformed: remember it anyway, so a bad file isn't decoded again on every pass.
        guard let data = ZstdFile.decompress(url) else { return 0 }
        let position = String(path.dropLast(".zst".count))
        var lineStart = data.startIndex
        while lineStart < data.endIndex {
            let newline = data[lineStart...].firstIndex(of: 0x0A) ?? data.endIndex
            if newline - lineStart <= Self.maximumLine,
               var record = Format.record(from: Data(data[lineStart..<newline]),
                                          position: "\(position)#\(lineStart - data.startIndex)", state: &cursor.state) {
                record.project = Format.project(relative: relative, state: cursor.state)
                cursor.lastModel = record.model
                ledger.insert(record)
            }
            lineStart = newline == data.endIndex ? newline : data.index(after: newline)
        }
        return data.count
    }

    /// Reads up to `budget` new bytes of one file and records the usage on its whole lines. Returns the bytes read.
    private mutating func readAppended(_ url: URL, path: String, relative: [String], size: UInt64, budget: Int, pending: inout Bool) -> Int {
        let number = (try? FileManager.default.attributesOfItem(atPath: path))?[.systemFileNumber] as? Int
        var cursor = cursors[path] ?? Cursor(offset: 0, fileNumber: number, state: Format.newState())
        // A shorter file, or a different file at the same path, was replaced rather than appended to.
        if size < cursor.offset || (number != nil && cursor.fileNumber != nil && number != cursor.fileNumber) {
            cursor = Cursor(offset: 0, fileNumber: number, state: Format.newState())
        }
        cursor.fileNumber = number
        defer { cursors[path] = cursor }
        guard size > cursor.offset, let handle = try? FileHandle(forReadingFrom: url) else { return 0 }
        defer { try? handle.close() }
        do { try handle.seek(toOffset: cursor.offset) } catch { return 0 }
        var total = 0
        var buffer = Data()
        // The file offset of buffer's first byte.
        var bufferStart = cursor.offset
        while total < budget {
            let want = min(Self.chunkSize, budget - total)
            guard let chunk = try? handle.read(upToCount: want), !chunk.isEmpty else { break }
            total += chunk.count
            buffer.append(chunk)
            var lineStart = buffer.startIndex
            while let newline = buffer[lineStart...].firstIndex(of: 0x0A) {
                let line = buffer[lineStart..<newline]
                let lineOffset = bufferStart + UInt64(lineStart - buffer.startIndex)
                if cursor.skipping {
                    cursor.skipping = false
                } else if var record = Format.record(from: Data(line), position: "\(path)#\(lineOffset)",
                                                     state: &cursor.state) {
                    record.project = Format.project(relative: relative, state: cursor.state)
                    cursor.lastModel = record.model
                    ledger.insert(record)
                }
                lineStart = buffer.index(after: newline)
            }
            let consumed = lineStart - buffer.startIndex
            bufferStart += UInt64(consumed)
            buffer.removeSubrange(buffer.startIndex..<lineStart)
            if buffer.count > Self.maximumLine {
                // An over-long line: drop what's buffered and skip to the next newline.
                bufferStart += UInt64(buffer.count)
                buffer.removeAll()
                cursor.skipping = true
            }
        }
        // Only whole lines advance the cursor (or an over-long line being skipped); a partial last line is read again
        // next time, once the tool has finished writing it.
        cursor.offset = bufferStart
        if cursor.offset + UInt64(buffer.count) < size { pending = true }
        return total
    }
}

public typealias ClaudeUsageScanner = UsageLogScanner<ClaudeLogFormat>

/// The text the Agents module shows for usage.
public enum ClaudeUsageFormat {
    /// "950", "12K", "1.2M", "3.4B".
    public static func tokens(_ count: Int) -> String {
        let value = Double(max(0, count))
        func short(_ scaled: Double, _ unit: String) -> String {
            scaled < 9.95 ? String(format: "%.1f", scaled).replacingOccurrences(of: ".0", with: "") + unit
                : "\(Int(scaled.rounded()))" + unit
        }
        switch value {
        case ..<1_000: return "\(count)"
        case ..<999_500: return short(value / 1_000, "K")
        case ..<999_500_000: return short(value / 1_000_000, "M")
        default: return short(value / 1_000_000_000, "B")
        }
    }

    /// "$0.42", "$12", "$1,240"; "<$0.01" for a trace and "$0" for nothing.
    public static func cost(_ dollars: Double) -> String {
        guard dollars > 0 else { return "$0" }
        if dollars < 0.01 { return "<$0.01" }
        if dollars < 10 { return String(format: "$%.2f", dollars) }
        return "$" + Int(dollars.rounded()).formatted(.number.grouping(.automatic).locale(Locale(identifier: "en_US")))
    }

    /// "1.2M tokens · ~$4.10", or just the tokens when nothing is priced.
    public static func line(_ totals: ClaudeUsageTotals) -> String {
        let tokens = "\(tokens(totals.tokens.total)) tokens"
        guard totals.hasCost else { return tokens }
        return tokens + " · ~" + cost(totals.cost)
    }

    /// For VoiceOver: "1.2 million tokens, estimated cost 4 dollars 10".
    public static func spoken(_ totals: ClaudeUsageTotals) -> String {
        let count = totals.tokens.total.formatted(.number)
        guard totals.tokens.total > totals.unpricedTokens else { return "\(count) tokens" }
        return "\(count) tokens, estimated cost \(totals.cost.formatted(.currency(code: "USD")))"
    }
}
