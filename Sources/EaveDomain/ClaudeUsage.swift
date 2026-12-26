import Foundation

// Claude Code usage (ADR 0025). Opt-in and off by default: reads the token counts Claude Code writes to its local
// session logs (`~/.claude/projects/**/*.jsonl`) to show today's and this week's tokens and an estimated cost in the
// Agents module. Read-only, incremental, and local: nothing leaves the Mac, nothing is logged, and only these fields of
// assistant lines are decoded: `message.id`, `message.model`, `message.usage` token counts, `requestId` and
// `timestamp`. Prompts, replies, tool results, paths and credentials are never kept. The app runs the scanner off the
// main actor inside a security-scoped folder the person chose (ClaudeUsage.swift).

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

/// One API response's usage, from one assistant line of a session log.
public struct ClaudeUsageRecord: Equatable, Sendable {
    /// De-duplicates the several lines Claude Code writes for one response (one per content block, each repeating the
    /// same usage): the message ID with the request ID, or the file position for a line without either.
    public var key: String
    public var model: String
    public var date: Date
    public var tokens: ClaudeTokenCounts

    public init(key: String, model: String, date: Date, tokens: ClaudeTokenCounts) {
        self.key = key
        self.model = model
        self.date = date
        self.tokens = tokens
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

/// Anthropic's first-party list prices in US dollars per million tokens, as a local table. An estimate only: Claude
/// Code subscriptions, Amazon Bedrock, Google Vertex AI and negotiated rates bill differently, and prices change.
/// Recorded December 2026 (ADR 0025).
public struct ClaudeModelPrice: Equatable, Sendable {
    public var input: Double
    public var output: Double
    public var cacheWrite5m: Double
    public var cacheWrite1h: Double
    public var cacheRead: Double

    /// Cache writes are 1.25× input for 5 minutes and 2× for an hour; reads vary by model.
    public init(input: Double, output: Double, cacheRead: Double) {
        self.input = input
        self.output = output
        cacheWrite5m = input * 1.25
        cacheWrite1h = input * 2
        self.cacheRead = cacheRead
    }

    public static let recorded = "December 2026"

    /// Most specific first: the first family whose name appears in the model ID wins, so "opus-5-5" is matched before
    /// "opus-5". Model IDs from Bedrock or Vertex ("us.anthropic.claude-…", "bedrock-claude-…") match too.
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

    /// The price for a model ID, or nil for one the table doesn't know.
    public static func price(for model: String) -> ClaudeModelPrice? {
        let id = model.lowercased().replacingOccurrences(of: ".", with: "-")
        return table.first { id.contains($0.family) }?.price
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

    mutating func add(_ record: ClaudeUsageRecord) {
        tokens += record.tokens
        responses += 1
        if let price = ClaudeModelPrice.price(for: record.model) {
            cost += price.cost(record.tokens)
        } else {
            unpricedTokens += record.tokens.total
        }
    }
}

public struct ClaudeUsageSummary: Equatable, Sendable {
    public var today: ClaudeUsageTotals
    public var week: ClaudeUsageTotals
    /// This week's models, most tokens first.
    public var models: [ModelShare]
    public var weekStart: Date

    public struct ModelShare: Equatable, Sendable {
        public var model: String
        public var totals: ClaudeUsageTotals

        public init(model: String, totals: ClaudeUsageTotals) {
            self.model = model
            self.totals = totals
        }
    }

    public init(today: ClaudeUsageTotals = .init(), week: ClaudeUsageTotals = .init(), models: [ModelShare] = [],
                weekStart: Date = .distantPast) {
        self.today = today
        self.week = week
        self.models = models
        self.weekStart = weekStart
    }
}

/// The usage records inside the current week, de-duplicated by key.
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
        let weekStart = ClaudeUsageWindow.weekStart(now, calendar: calendar)
        let dayStart = calendar.startOfDay(for: now)
        var today = ClaudeUsageTotals()
        var week = ClaudeUsageTotals()
        var models: [String: ClaudeUsageTotals] = [:]
        for record in records.values where record.date >= weekStart && record.date <= now.addingTimeInterval(300) {
            week.add(record)
            models[record.model, default: .init()].add(record)
            if record.date >= dayStart { today.add(record) }
        }
        let shares = models.map { ClaudeUsageSummary.ModelShare(model: $0.key, totals: $0.value) }
            .sorted { $0.totals.tokens.total != $1.totals.tokens.total
                ? $0.totals.tokens.total > $1.totals.tokens.total : $0.model < $1.model }
        return ClaudeUsageSummary(today: today, week: week, models: shares, weekStart: weekStart)
    }
}

public enum ClaudeUsageWindow {
    /// The start of the calendar's week containing `date` (Sunday or Monday, by locale).
    public static func weekStart(_ date: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
    }
}

/// Reads Claude Code's session logs incrementally: each file is read from where the last pass stopped, only whole
/// lines are parsed, and files last modified before this week are never opened. A value type with no shared state;
/// the app owns one inside an actor.
public struct ClaudeUsageScanner: Sendable {
    /// Bounds on one pass, so a first scan of a large folder is spread over several passes.
    public static let maximumFiles = 5_000
    public static let maximumDepth = 4
    public static let passBudget = 32 << 20
    static let chunkSize = 1 << 20
    /// A line longer than this (a huge tool result) is skipped; usage lines are a few kilobytes.
    static let maximumLine = 8 << 20

    struct Cursor: Equatable, Sendable {
        var offset: UInt64
        var fileNumber: Int?
        /// Inside an over-long line: discard bytes until the next newline.
        var skipping = false
    }

    public private(set) var ledger = ClaudeUsageLedger()
    private(set) var cursors: [String: Cursor] = [:]

    public init() {}

    public struct Pass: Equatable, Sendable {
        /// More bytes are waiting than this pass's budget allowed.
        public var pending: Bool
        public var filesRead: Int
        public var bytesRead: Int

        public init(pending: Bool = false, filesRead: Int = 0, bytesRead: Int = 0) {
            self.pending = pending
            self.filesRead = filesRead
            self.bytesRead = bytesRead
        }
    }

    /// Reads whatever was appended under `root` since the last pass. Unreadable files and folders are skipped.
    @discardableResult
    public mutating func scan(root: URL, now: Date, calendar: Calendar, budget: Int = passBudget) -> Pass {
        let weekStart = ClaudeUsageWindow.weekStart(now, calendar: calendar)
        ledger.prune(before: weekStart)
        var pass = Pass(pending: false, filesRead: 0, bytesRead: 0)
        var seen: Set<String> = []
        var remaining = budget
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return pass }
        var files = 0
        while let url = enumerator.nextObject() as? URL {
            if enumerator.level > Self.maximumDepth { enumerator.skipDescendants() }
            guard url.pathExtension == "jsonl", let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            files += 1
            if files > Self.maximumFiles { break }
            let path = url.path
            seen.insert(path)
            let modified = values.contentModificationDate ?? .distantPast
            guard modified >= weekStart || cursors[path] != nil else { continue }
            guard remaining > 0 else {
                if UInt64(values.fileSize ?? 0) > cursors[path]?.offset ?? 0 { pass.pending = true }
                continue
            }
            let read = readAppended(url, path: path, size: UInt64(max(0, values.fileSize ?? 0)), budget: remaining,
                                    pending: &pass.pending)
            if read > 0 { pass.filesRead += 1 }
            pass.bytesRead += read
            remaining -= read
        }
        // Forget files that were removed, so a later file at the same path starts from its beginning.
        cursors = cursors.filter { seen.contains($0.key) }
        ledger.prune(before: weekStart)
        return pass
    }

    /// Reads up to `budget` new bytes of one file and records the usage on its whole lines. Returns the bytes read.
    private mutating func readAppended(_ url: URL, path: String, size: UInt64, budget: Int, pending: inout Bool) -> Int {
        let number = (try? FileManager.default.attributesOfItem(atPath: path))?[.systemFileNumber] as? Int
        var cursor = cursors[path] ?? Cursor(offset: 0, fileNumber: number)
        // A shorter file, or a different file at the same path, was replaced rather than appended to.
        if size < cursor.offset || (number != nil && cursor.fileNumber != nil && number != cursor.fileNumber) {
            cursor = Cursor(offset: 0, fileNumber: number)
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
                } else if let record = ClaudeUsageParser.record(from: Data(line), fallbackKey: "\(path)#\(lineOffset)") {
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
        // next time, once Claude Code has finished writing it.
        cursor.offset = bufferStart
        if cursor.offset + UInt64(buffer.count) < size { pending = true }
        return total
    }
}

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
        guard totals.tokens.total > totals.unpricedTokens else { return tokens }
        return tokens + " · ~" + cost(totals.cost)
    }

    /// For VoiceOver: "1.2 million tokens, estimated cost 4 dollars 10".
    public static func spoken(_ totals: ClaudeUsageTotals) -> String {
        let count = totals.tokens.total.formatted(.number)
        guard totals.tokens.total > totals.unpricedTokens else { return "\(count) tokens" }
        return "\(count) tokens, estimated cost \(totals.cost.formatted(.currency(code: "USD")))"
    }
}
