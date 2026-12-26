import Foundation
import EaveDomain
import Testing

// Codex usage, month rollups, project and model breakdowns, and the folder rules for connecting (ADR 0032). Every
// fixture is synthetic: made-up projects, IDs and counts.

private enum CodexFixture {
    static func stamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    static func usage(input: Int, cached: Int = 0, output: Int, reasoning: Int = 0) -> String {
        #"{"input_tokens":\#(input),"cached_input_tokens":\#(cached),"cache_write_input_tokens":0,"#
            + #""output_tokens":\#(output),"reasoning_output_tokens":\#(reasoning),"total_tokens":\#(input + output)}"#
    }

    static func meta(cwd: String, at date: Date) -> String {
        #"{"timestamp":"\#(stamp(date))","type":"session_meta","ordinal":0,"payload":{"id":"synthetic-session","#
            + #""cwd":"\#(cwd)","cli_version":"0.0.0","base_instructions":{"text":"synthetic instructions"}}}"#
    }

    static func turn(model: String, cwd: String = "/Users/example/Projects/orbit-api", at date: Date) -> String {
        #"{"timestamp":"\#(stamp(date))","type":"turn_context","ordinal":1,"payload":{"cwd":"\#(cwd)","#
            + #""model":"\#(model)","approval_policy":"never","sandbox_policy":{"type":"workspace-write"}}}"#
    }

    static func record(id: String, model: String = "gpt-5-codex", input: Int, cached: Int = 0, output: Int,
                       at date: Date) -> String {
        #"{"timestamp":"\#(stamp(date))","type":"token_usage_record","ordinal":2,"payload":{"model":"\#(model)","#
            + #""response_id":"\#(id)","turn_id":"t1","usage":\#(usage(input: input, cached: cached, output: output))}}"#
    }

    static func count(total: (input: Int, cached: Int, output: Int), last: (input: Int, cached: Int, output: Int),
                      at date: Date) -> String {
        #"{"timestamp":"\#(stamp(date))","type":"event_msg","ordinal":3,"payload":{"type":"token_count","info":{"#
            + #""total_token_usage":\#(usage(input: total.input, cached: total.cached, output: total.output)),"#
            + #""last_token_usage":\#(usage(input: last.input, cached: last.cached, output: last.output)),"#
            + #""model_context_window":200000},"rate_limits":{"primary":{"used_percent":1.5}}}}"#
    }

    static func message(at date: Date) -> String {
        // A reply that happens to mention token_count, which must not be decoded as usage.
        #"{"timestamp":"\#(stamp(date))","type":"response_item","payload":{"type":"message","role":"assistant","#
            + #""content":[{"type":"output_text","text":"the token_count event has total_token_usage"}]}}"#
    }

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }

    /// Parses lines in order with one file state, as the scanner does.
    static func parse(_ lines: [String]) -> (records: [ClaudeUsageRecord], state: CodexUsageParser.FileState) {
        var state = CodexUsageParser.FileState()
        var records: [ClaudeUsageRecord] = []
        for (index, line) in lines.enumerated() {
            if let record = CodexUsageParser.record(from: Data(line.utf8), position: "f#\(index)", state: &state) {
                records.append(record)
            }
        }
        return (records, state)
    }
}

@Suite struct CodexUsageParserTests {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aRecordAndItsRunningTotalCountOnce() throws {
        let (records, _) = CodexFixture.parse([
            CodexFixture.meta(cwd: "/Users/example/Projects/orbit-api", at: date),
            CodexFixture.turn(model: "gpt-5-codex", at: date),
            CodexFixture.record(id: "resp_1", input: 1_000, cached: 800, output: 50, at: date),
            CodexFixture.count(total: (1_000, 800, 50), last: (1_000, 800, 50), at: date),
            CodexFixture.record(id: "resp_2", input: 2_000, cached: 1_500, output: 70, at: date),
            CodexFixture.count(total: (3_000, 2_300, 120), last: (2_000, 1_500, 70), at: date),
        ])
        #expect(records.count == 2)
        let first = try #require(records.first)
        #expect(first.key == "x:r:resp_1")
        #expect(first.model == "gpt-5-codex")
        #expect(first.project == "orbit-api")
        // Cached input is part of input: 200 uncached and 800 read from the cache.
        #expect(first.tokens == ClaudeTokenCounts(input: 200, output: 50, cacheRead: 800))
        #expect(records.map(\.tokens.total).reduce(0, +) == 3_120)
    }

    @Test func runningTotalsWithoutRecordsCountTheirIncrease() {
        let (records, _) = CodexFixture.parse([
            CodexFixture.turn(model: "gpt-5", at: date),
            CodexFixture.count(total: (100, 0, 10), last: (100, 0, 10), at: date),
            // The same event repeated: nothing new.
            CodexFixture.count(total: (100, 0, 10), last: (100, 0, 10), at: date),
            CodexFixture.count(total: (250, 40, 30), last: (150, 40, 20), at: date),
        ])
        #expect(records.count == 2)
        #expect(records.map(\.tokens.total).reduce(0, +) == 280)
        #expect(records.allSatisfy { $0.model == "gpt-5" })
        #expect(records.last?.tokens == ClaudeTokenCounts(input: 110, output: 20, cacheRead: 40))
    }

    @Test func aResumedSessionCountsOnlyItsOwnUsage() {
        // The first running total includes earlier sessions' usage; only the last response is new.
        let (records, _) = CodexFixture.parse([
            CodexFixture.count(total: (90_000, 0, 9_000), last: (500, 0, 50), at: date),
            CodexFixture.count(total: (90_700, 0, 9_010), last: (700, 0, 10), at: date),
        ])
        #expect(records.map(\.tokens.total) == [550, 710])
    }

    @Test func aTotalThatGoesDownFallsBackToTheLastResponse() {
        let (records, _) = CodexFixture.parse([
            CodexFixture.count(total: (5_000, 0, 500), last: (5_000, 0, 500), at: date),
            CodexFixture.count(total: (300, 0, 30), last: (300, 0, 30), at: date),
        ])
        #expect(records.map(\.tokens.total) == [5_500, 330])
    }

    @Test func skipsOtherLinesAndBadValues() {
        let (records, state) = CodexFixture.parse([
            CodexFixture.message(at: date),
            #"{"timestamp":"2027-01-15T08:00:00.000Z","type":"event_msg","payload":{"type":"token_count","info":null}}"#,
            #"{"timestamp":"2027-01-15T08:00:00.000Z","type":"event_msg","payload":{"type":"agent_message","message":"x"}}"#,
            CodexFixture.record(id: "neg", input: -5, output: 3, at: date),
            CodexFixture.record(id: "huge", input: 5_000_000_000, output: 3, at: date),
            CodexFixture.record(id: "zero", input: 0, output: 0, at: date),
            #"{"type":"token_usage_record","payload":{"response_id":"no-time","usage":{"input_tokens":5}}}"#,
            #"{"type":"token_usage_record","payload": truncated"#,
            "",
        ])
        #expect(records.isEmpty)
        #expect(state.model == nil)
        #expect(state.project == nil)
    }

    @Test func toleratesFieldsOfAnotherType() throws {
        let (records, state) = CodexFixture.parse([
            #"{"timestamp":"2027-01-15T08:00:00Z","type":"turn_context","payload":{"cwd":42,"model":"gpt-5-mini"}}"#,
            #"{"timestamp":"2027-01-15T08:00:00Z","type":"token_usage_record","payload":{"model":["x"],"#
                + #""response_id":"r9","usage":{"input_tokens":10,"output_tokens":4,"extra":{"a":1}}}}"#,
        ])
        #expect(state.model == "gpt-5-mini")
        #expect(state.project == nil)
        let record = try #require(records.first)
        // The record's own model was unreadable, so the turn's model is used.
        #expect(record.model == "gpt-5-mini")
        #expect(record.project == UsageProjectName.other)
        #expect(record.tokens.total == 14)
    }

    @Test func theRecordIsCountedEvenWhenItsEventIsMissing() {
        // Two responses, then one running total covering both: the total is skipped, both records count.
        let (records, _) = CodexFixture.parse([
            CodexFixture.record(id: "a", input: 100, output: 10, at: date),
            CodexFixture.record(id: "b", input: 200, output: 20, at: date),
            CodexFixture.count(total: (300, 0, 30), last: (200, 0, 20), at: date),
            // A later response without a record counts by its increase.
            CodexFixture.count(total: (400, 0, 35), last: (100, 0, 5), at: date),
        ])
        #expect(records.map(\.tokens.total) == [110, 220, 105])
    }
}

@Suite struct CodexUsageScannerTests {
    private func sessions() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("eave-codex-usage-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func day(_ root: URL, _ date: Date, calendar: Calendar) throws -> URL {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let folder = root.appendingPathComponent(String(format: "%04d/%02d/%02d", parts.year!, parts.month!, parts.day!),
                                                 isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func append(_ lines: [String], to url: URL) throws {
        if !FileManager.default.fileExists(atPath: url.path) { try Data().write(to: url) }
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
        try handle.close()
    }

    @Test func readsAppendedTurnsWithoutDoubleCountingAcrossPasses() throws {
        let root = try sessions()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let now = Date()
        let calendar = Calendar(identifier: .gregorian)
        let file = try day(root, now, calendar: calendar).appendingPathComponent("rollout-synthetic-1.jsonl")
        try append([CodexFixture.meta(cwd: "/Users/example/code/lab-site", at: now),
                    CodexFixture.turn(model: "gpt-5-codex", cwd: "/Users/example/code/lab-site", at: now),
                    CodexFixture.record(id: "p1", input: 1_000, output: 100, at: now)], to: file)
        var scanner = CodexUsageScanner()
        let first = scanner.scan(root: root, now: now, calendar: calendar)
        #expect(scanner.ledger.summary(now: now, calendar: calendar).today.tokens.total == 1_100)
        // The record's running total arrives in the next pass and must not count again.
        try append([CodexFixture.count(total: (1_000, 0, 100), last: (1_000, 0, 100), at: now),
                    CodexFixture.count(total: (1_500, 0, 160), last: (500, 0, 60), at: now)], to: file)
        scanner.scan(root: root, now: now, calendar: calendar)
        let summary = scanner.ledger.summary(now: now, calendar: calendar)
        #expect(summary.today.tokens.total == 1_660)
        #expect(summary.breakdown(.today).projects.map(\.name) == ["lab-site"])
        #expect(first.live.map(\.project) == ["lab-site"])
        #expect(first.live.first?.tool == .codex)
        #expect(scanner.scan(root: root, now: now, calendar: calendar).bytesRead == 0)
    }

    @Test func liveSessionsAreOnlyRecentlyWrittenLogs() throws {
        let root = try sessions()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let now = Date()
        let calendar = Calendar(identifier: .gregorian)
        let folder = try day(root, now, calendar: calendar)
        let active = folder.appendingPathComponent("rollout-active.jsonl")
        let idle = folder.appendingPathComponent("rollout-idle.jsonl")
        try append([CodexFixture.turn(model: "gpt-5", cwd: "/Users/example/work/orbit-api", at: now)], to: active)
        try append([CodexFixture.turn(model: "gpt-5", cwd: "/Users/example/work/garden", at: now)], to: idle)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-600)], ofItemAtPath: idle.path)
        var scanner = CodexUsageScanner()
        let pass = scanner.scan(root: root, now: now, calendar: calendar)
        #expect(pass.live.map(\.project) == ["orbit-api"])
        #expect(pass.live.first?.isLive(at: now.addingTimeInterval(60)) == true)
        #expect(pass.live.first?.isLive(at: now.addingTimeInterval(180)) == false)
    }

    /// A synthetic finished session on 14 March 2026, compressed with the zstd tool: a record of 1,100 tokens, its
    /// running total, then a second response adding 560. 1,660 tokens in all, in the project lab-site.
    static let compressedSession = Data(base64Encoded:
        "KLUv/WRzBHUJALbQMhlg1wODGpo9Ygxsz8t4FAhCP4xzJ4MAKDgRKwArACsA/cRKadG26/heQVonxo5babfat+vmvSc85RHLQQTGC5LiFa20reJjr+b3FrVq95k/rRLSaz2Qc/tPHDiRGvypcnDKVjHzAV/HzIDJdh3I+S491Z7ZmxLwcUlG2e69RyiN4VuWtmviQse0Wuy33XOr9As9itiC1KeaBUjwNmqlKX8CQM45vwRJkgR5HKl2sEJ0tuunVpURruBTvzxT8eu/VWFEJ604vlX958VgJCBgRAKyswOfCUYCCvLgN5mFSsJVFMiUoEqyYHr9G0DblEkGCz4OFJzHQbBNT9v5WqG5G6B9bQjAl2uzqFIXjDR9k+BqvvCRY5XAXcF1zyBBR0KMj9dZzZhnwlhJS+UBctOKGQ==")!
    static let compressedDay = Date(timeIntervalSince1970: 1_773_482_400) // 2026-03-14T10:00:00Z

    private func utc() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    @Test func compressedLogsAreDecodedOnceAndCounted() throws {
        let root = try sessions()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let now = Self.compressedDay.addingTimeInterval(3_600)
        let calendar = utc()
        let file = try day(root, Self.compressedDay, calendar: calendar).appendingPathComponent("rollout-done.jsonl.zst")
        try Self.compressedSession.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Self.compressedDay], ofItemAtPath: file.path)
        var scanner = CodexUsageScanner()
        let pass = scanner.scan(root: root, now: now, calendar: calendar)
        #expect(pass.compressedFiles == 1)
        #expect(pass.bytesRead > Self.compressedSession.count)
        #expect(pass.live.isEmpty)
        let summary = scanner.ledger.summary(now: now, calendar: calendar)
        #expect(summary.today.tokens.total == 1_660)
        #expect(summary.breakdown(.today).projects.map(\.name) == ["lab-site"])
        #expect(summary.breakdown(.today).models.map(\.name) == ["gpt-5-codex"])
        // An unchanged compressed file isn't decoded again.
        #expect(scanner.scan(root: root, now: now, calendar: calendar).bytesRead == 0)
    }

    @Test func aSessionCompressedAfterItWasReadCountsOnce() throws {
        let root = try sessions()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let now = Self.compressedDay.addingTimeInterval(3_600)
        let calendar = utc()
        let folder = try day(root, Self.compressedDay, calendar: calendar)
        let plain = folder.appendingPathComponent("rollout-done.jsonl")
        try #require(ZstdFile.decompress(Self.compressedSession)).write(to: plain)
        var scanner = CodexUsageScanner()
        scanner.scan(root: root, now: now, calendar: calendar)
        #expect(scanner.ledger.summary(now: now, calendar: calendar).today.tokens.total == 1_660)
        // Codex replaces the running log with its compressed copy.
        try FileManager.default.removeItem(at: plain)
        try Self.compressedSession.write(to: folder.appendingPathComponent("rollout-done.jsonl.zst"))
        scanner.scan(root: root, now: now, calendar: calendar)
        #expect(scanner.ledger.summary(now: now, calendar: calendar).today.tokens.total == 1_660)
    }

    @Test func malformedCompressedLogsAreSkipped() throws {
        let root = try sessions()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let now = Date()
        let calendar = Calendar(identifier: .gregorian)
        let folder = try day(root, now, calendar: calendar)
        try Data([0x28, 0xB5, 0x2F, 0xFD]).write(to: folder.appendingPathComponent("rollout-bad.jsonl.zst"))
        var scanner = CodexUsageScanner()
        let pass = scanner.scan(root: root, now: now, calendar: calendar)
        #expect(pass.compressedFiles == 1)
        #expect(pass.bytesRead == 0)
        #expect(scanner.ledger.summary(now: now, calendar: calendar).today.tokens.total == 0)
    }

    @Test func foldersFromLongAgoAreSkippedByName() {
        let calendar = CodexFixture.calendar
        let start = calendar.date(from: DateComponents(year: 2027, month: 1, day: 1))!
        #expect(CodexLogFormat.skipsFolder(relative: ["2025"], before: start, calendar: calendar))
        #expect(CodexLogFormat.skipsFolder(relative: ["2026", "10"], before: start, calendar: calendar))
        #expect(CodexLogFormat.skipsFolder(relative: ["2026", "11", "15"], before: start, calendar: calendar))
        #expect(!CodexLogFormat.skipsFolder(relative: ["2026"], before: start, calendar: calendar))
        #expect(!CodexLogFormat.skipsFolder(relative: ["2026", "12"], before: start, calendar: calendar))
        #expect(!CodexLogFormat.skipsFolder(relative: ["archive"], before: start, calendar: calendar))
    }
}

@Suite struct UsageRollupTests {
    private let calendar = CodexFixture.calendar

    private func record(_ key: String, _ date: Date, model: String = "claude-opus-5-6", project: String = "orbit-api",
                        output: Int) -> ClaudeUsageRecord {
        ClaudeUsageRecord(key: key, model: model, date: date, tokens: .init(output: output), project: project)
    }

    @Test func monthWeekAndDayTotals() throws {
        // Saturday 2027-01-02 15:00 UTC. The week (Monday first) started on 2026-12-28, last month.
        let now = try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 15)))
        var ledger = ClaudeUsageLedger()
        [
            record("today", now.addingTimeInterval(-3_600), output: 1),
            record("yesterday", now.addingTimeInterval(-86_400), output: 10),
            record("last-year-this-week", try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 30))),
                   output: 100),
            record("three-weeks-ago", try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 12))),
                   output: 1_000),
            record("long-ago", try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1))),
                   output: 10_000),
        ].forEach { ledger.insert($0) }
        let summary = ledger.summary(now: now, calendar: calendar)
        #expect(summary.today.tokens.output == 1)
        #expect(summary.week.tokens.output == 111)
        #expect(summary.month.tokens.output == 11)
        #expect(summary.days.count == ClaudeUsageSummary.dayCount)
        #expect(summary.days.last?.start == calendar.startOfDay(for: now))
        #expect(summary.days.last?.totals.tokens.output == 1)
        #expect(summary.days.map(\.totals.tokens.output).reduce(0, +) == 1_111)
        #expect(summary.recentDays(7).map(\.totals.tokens.output).reduce(0, +) == 111)
        // The retained window reaches back 30 days, past the start of this month and week.
        let retained = ClaudeUsageWindow.retentionStart(now, calendar: calendar)
        #expect(retained == calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: now)))
        ledger.prune(before: retained)
        #expect(ledger.records["long-ago"] == nil)
        #expect(ledger.records["three-weeks-ago"] != nil)
    }

    @Test func monthStartsOnTheFirst() throws {
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 9)))
        #expect(ClaudeUsageWindow.monthStart(now, calendar: calendar)
            == calendar.date(from: DateComponents(year: 2026, month: 12, day: 1)))
    }

    @Test func projectsAndModelsAreRankedPerPeriod() throws {
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 15)))
        var ledger = ClaudeUsageLedger()
        [
            record("a", now.addingTimeInterval(-60), project: "orbit-api", output: 300),
            record("b", now.addingTimeInterval(-120), model: "claude-haiku-5-5", project: "garden", output: 500),
            record("c", now.addingTimeInterval(-86_400 * 5), project: "orbit-api", output: 900),
            record("d", now.addingTimeInterval(-180), model: "mystery-model", project: "field-notes", output: 50),
        ].forEach { ledger.insert($0) }
        let summary = ledger.summary(now: now, calendar: calendar)
        #expect(summary.breakdown(.today).projects.map(\.name) == ["garden", "orbit-api", "field-notes"])
        #expect(summary.breakdown(.month).projects.map(\.name) == ["orbit-api", "garden", "field-notes"])
        #expect(summary.breakdown(.month).projects.first?.totals.tokens.output == 1_200)
        #expect(summary.breakdown(.today).models.map(\.name) == ["claude-haiku-5-5", "claude-opus-5-6", "mystery-model"])
        let unknown = try #require(summary.breakdown(.today).models.last)
        #expect(!unknown.totals.hasCost)
        #expect(summary.today.unpricedTokens == 50)
    }

    @Test func toolsMergeIntoOneSummary() throws {
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 15)))
        let claude = ClaudeUsageSummary.make([record("a", now, project: "orbit-api", output: 100)], now: now,
                                             calendar: calendar)
        let codex = ClaudeUsageSummary.make([
            record("x:r:1", now, model: "gpt-5-codex", project: "orbit-api", output: 40),
            record("x:r:2", now, model: "gpt-5-codex", project: "lab-site", output: 200),
        ], now: now, calendar: calendar)
        let both = try #require(ClaudeUsageSummary.merged([claude, codex]))
        #expect(both.today.tokens.output == 340)
        #expect(both.today.responses == 3)
        #expect(abs(both.today.cost - (claude.today.cost + codex.today.cost)) < 1e-9)
        #expect(both.breakdown(.week).projects.map(\.name) == ["lab-site", "orbit-api"])
        #expect(both.breakdown(.week).projects.last?.totals.tokens.output == 140)
        #expect(both.breakdown(.week).models.map(\.name) == ["gpt-5-codex", "claude-opus-5-6"])
        #expect(both.days.last?.totals.tokens.output == 340)
        #expect(ClaudeUsageSummary.merged([]) == nil)
    }

    @Test func openAIPricesMatchWholeFamilies() throws {
        #expect(try #require(ClaudeModelPrice.price(for: "gpt-5")).input == 1.25)
        #expect(try #require(ClaudeModelPrice.price(for: "gpt-5-2025-08-07")).input == 1.25)
        #expect(try #require(ClaudeModelPrice.price(for: "gpt-5.1-codex-mini")).input == 0.25)
        #expect(try #require(ClaudeModelPrice.price(for: "openai/gpt-5-codex")).output == 10)
        #expect(try #require(ClaudeModelPrice.price(for: "o4-mini")).input == 1.10)
        // A newer model the table doesn't know stays unpriced rather than taking an older family's price.
        #expect(ClaudeModelPrice.price(for: "gpt-5.3-codex") == nil)
        #expect(ClaudeModelPrice.price(for: "gpt-6") == nil)
        // OpenAI doesn't charge extra for cache writes.
        let price = try #require(ClaudeModelPrice.price(for: "gpt-5"))
        #expect(price.cacheWrite5m == price.input)
        #expect(abs(price.cost(.init(input: 1_000_000, output: 1_000_000, cacheRead: 1_000_000)) - 11.375) < 1e-9)
    }
}

@Suite struct UsageConnectionTests {
    private func home() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("eave-usage-home-\(UUID().uuidString)", isDirectory: true)
        for folder in [".claude/projects", ".codex/sessions", "projects", "Documents/sessions", "bare/.claude"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder),
                                                    withIntermediateDirectories: true)
        }
        try Data().write(to: root.appendingPathComponent("file.claude"))
        return root
    }

    @Test func acceptsEachToolsFolderOrItsLogFolder() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        let claude = home.appendingPathComponent(".claude")
        let codex = home.appendingPathComponent(".codex")
        #expect(UsageFolderAccess.scanRoot(for: claude, tool: .claudeCode)?.lastPathComponent == "projects")
        #expect(UsageFolderAccess.scanRoot(for: claude.appendingPathComponent("projects"), tool: .claudeCode)
            == claude.appendingPathComponent("projects").standardizedFileURL)
        #expect(UsageFolderAccess.scanRoot(for: codex, tool: .codex)?.lastPathComponent == "sessions")
        #expect(UsageFolderAccess.scanRoot(for: codex.appendingPathComponent("sessions"), tool: .codex) != nil)
        // A tool folder that hasn't written logs yet is still the right folder.
        #expect(UsageFolderAccess.scanRoot(for: home.appendingPathComponent("bare/.claude"), tool: .claudeCode) != nil)
    }

    @Test func refusesAnythingElse() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        // The home folder has a "projects" folder, but it isn't Claude Code's.
        #expect(UsageFolderAccess.scanRoot(for: home, tool: .claudeCode) == nil)
        #expect(UsageFolderAccess.scanRoot(for: home.appendingPathComponent("projects"), tool: .claudeCode) == nil)
        #expect(UsageFolderAccess.scanRoot(for: home.appendingPathComponent("Documents/sessions"), tool: .codex) == nil)
        // The other tool's folder.
        #expect(UsageFolderAccess.scanRoot(for: home.appendingPathComponent(".codex"), tool: .claudeCode) == nil)
        #expect(UsageFolderAccess.scanRoot(for: home.appendingPathComponent(".claude"), tool: .codex) == nil)
        // A file, and a folder that doesn't exist.
        #expect(UsageFolderAccess.scanRoot(for: home.appendingPathComponent("file.claude"), tool: .claudeCode) == nil)
        #expect(UsageFolderAccess.scanRoot(for: home.appendingPathComponent("missing/.claude"), tool: .claudeCode) == nil)
        #expect(!UsageFolderAccess.refusal(for: .codex).contains(home.path))
    }

    @Test func projectNamesAreOneFolderName() {
        #expect(UsageProjectName.fromPath("/Users/example/Projects/orbit-api") == "orbit-api")
        #expect(UsageProjectName.fromPath("/Users/example/Projects/orbit-api/") == "orbit-api")
        #expect(UsageProjectName.fromPath("/Users/example/Projects/orbit-api/.claude/worktrees/agent-1") == "orbit-api")
        #expect(UsageProjectName.fromPath("/Users/example") == UsageProjectName.home)
        #expect(UsageProjectName.fromPath("/") == UsageProjectName.other)
        #expect(UsageProjectName.fromPath("") == UsageProjectName.other)
        #expect(UsageProjectName.fromPath("/tmp/\u{202E}evil\u{0007}") == "evil")
        #expect(UsageProjectName.fromPath("/x/" + String(repeating: "a", count: 90)).count == 60)
    }

    @Test func claudeFolderNamesLoseTheHomePrefix() {
        #expect(UsageProjectName.fromClaudeFolder("-Users-example-Projects-orbit-api") == "orbit-api")
        #expect(UsageProjectName.fromClaudeFolder("-Users-example-field-notes") == "field-notes")
        #expect(UsageProjectName.fromClaudeFolder("-Users-example-Projects-garden--claude-worktrees-agent-7") == "garden")
        #expect(UsageProjectName.fromClaudeFolder("-Users-example") == UsageProjectName.home)
        #expect(UsageProjectName.fromClaudeFolder("-private-tmp-scratch") == "private-tmp-scratch")
        #expect(UsageProjectName.fromClaudeFolder("") == UsageProjectName.other)
    }

    @Test func claudeLogsAreNamedByProjectAndSubagentsJoinTheirSession() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("eave-claude-live-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("-Users-example-Projects-orbit-api")
        try FileManager.default.createDirectory(at: project.appendingPathComponent("s1/subagents"),
                                                withIntermediateDirectories: true)
        let now = Date()
        let stamp = CodexFixture.stamp(now)
        let line = #"{"type":"assistant","timestamp":"\#(stamp)","message":{"id":"m1","model":"claude-opus-5-6","#
            + #""usage":{"input_tokens":5,"output_tokens":7}}}"# + "\n"
        try Data(line.utf8).write(to: project.appendingPathComponent("s1.jsonl"))
        try Data(line.replacingOccurrences(of: "\"m1\"", with: "\"m2\"").utf8)
            .write(to: project.appendingPathComponent("s1/subagents/agent-1.jsonl"))
        var scanner = ClaudeUsageScanner()
        let pass = scanner.scan(root: root, now: now, calendar: Calendar(identifier: .gregorian))
        let summary = scanner.ledger.summary(now: now, calendar: Calendar(identifier: .gregorian))
        #expect(summary.breakdown(.today).projects.map(\.name) == ["orbit-api"])
        #expect(summary.today.tokens.total == 24)
        #expect(pass.live.count == 1)
        #expect(pass.live.first?.project == "orbit-api")
        #expect(pass.live.first?.model == "claude-opus-5-6")
    }
}

@Suite struct ZstdFileTests {
    private var session: Data { CodexUsageScannerTests.compressedSession }

    @Test func decodesAFrame() throws {
        let decoded = try #require(ZstdFile.decompress(session))
        let text = try #require(String(data: decoded, encoding: .utf8))
        #expect(text.hasPrefix(#"{"timestamp":"2026-03-14T10:00:00.000Z","type":"session_meta""#))
        #expect(text.split(separator: "\n").count == 5)
    }

    @Test func decodesConcatenatedFrames() throws {
        let one = try #require(ZstdFile.decompress(session))
        #expect(ZstdFile.decompress(session + session) == one + one)
    }

    @Test func refusesTruncatedCorruptAndOversizedInput() {
        #expect(ZstdFile.decompress(session.prefix(session.count - 8)) == nil)
        var corrupt = session
        corrupt[corrupt.count / 2] ^= 0xFF
        corrupt[corrupt.count / 2 + 1] ^= 0xFF
        #expect(ZstdFile.decompress(corrupt) == nil)
        #expect(ZstdFile.decompress(Data("not compressed".utf8)) == nil)
        #expect(ZstdFile.decompress(Data()) == nil)
        #expect(ZstdFile.decompress(session, limit: 100) == nil)
    }
}
