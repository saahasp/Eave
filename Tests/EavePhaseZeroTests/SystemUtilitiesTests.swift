import Foundation
import EaveDomain
import Testing

// Eave 2.6 system and utilities pack: charging power, top processes, note search and Claude Code usage (ADR 0025).
// Every value and every log line here is synthetic; no test reads a real ~/.claude folder.

@Suite struct BatteryPowerTests {
    @Test func chargingWattsAreAmperageTimesVoltage() throws {
        let power = try #require(BatteryPower(amperage: 3_500, voltage: 12_000, systemPowerIn: nil, adapterWatts: 65))
        #expect(power.batteryWatts == 42)
        #expect(power.adapterWatts == 65)
        #expect(power.summary(charging: true, onBattery: false) == "Charging at 42 W")
    }

    @Test func dischargingIsNegativeAndReadsAsUsing() throws {
        let power = try #require(BatteryPower(amperage: -790, voltage: 12_000, systemPowerIn: nil, adapterWatts: nil))
        #expect(try #require(power.batteryWatts) < 0)
        #expect(power.summary(charging: false, onBattery: true) == "Using 9.5 W")
    }

    @Test func anUnsignedWrapRecoversItsSign() throws {
        let raw = UInt64(bitPattern: -1_200)
        let power = try #require(BatteryPower(amperage: Int64(bitPattern: raw), voltage: 12_500, systemPowerIn: nil,
                                              adapterWatts: nil))
        #expect(power.batteryWatts == -15)
    }

    @Test func implausibleOrMissingValuesAreLeftOut() {
        #expect(BatteryPower(amperage: 90_000, voltage: 12_000, systemPowerIn: nil, adapterWatts: nil) == nil)
        #expect(BatteryPower(amperage: 1_000, voltage: 0, systemPowerIn: nil, adapterWatts: nil) == nil)
        #expect(BatteryPower(amperage: nil, voltage: nil, systemPowerIn: -5, adapterWatts: 0) == nil)
        #expect(BatteryPower(amperage: 0, voltage: 12_000, systemPowerIn: nil, adapterWatts: 500) == nil)
    }

    @Test func pluggedInWithoutCurrentFallsBackToTheCharger() throws {
        let power = try #require(BatteryPower(amperage: 0, voltage: 12_480, systemPowerIn: 6_397, adapterWatts: 65))
        #expect(power.batteryWatts == nil)
        #expect(power.summary(charging: false, onBattery: false) == "65 W charger")
        let noAdapter = try #require(BatteryPower(amperage: 0, voltage: 12_480, systemPowerIn: 6_397, adapterWatts: nil))
        #expect(noAdapter.summary(charging: false, onBattery: false) == "Drawing 6.4 W")
        // On battery, charger figures say nothing.
        #expect(power.summary(charging: false, onBattery: true) == nil)
    }

    @Test func wattsFormatting() {
        #expect(BatteryPower.watts(42.4) == "42 W")
        #expect(BatteryPower.watts(-9.46) == "9.5 W")
        #expect(BatteryPower.watts(3.0) == "3 W")
        #expect(BatteryPower.watts(0.01) == nil)
    }

    @Test func timeRemainingIgnoresSentinels() {
        #expect(BatteryTime.minutes(-1) == nil)
        #expect(BatteryTime.minutes(0) == nil)
        #expect(BatteryTime.minutes(65_535) == nil)
        #expect(BatteryTime.minutes(70) == 70)
        #expect(BatteryTime.phrase(minutes: 70, charging: true, onBattery: false) == "1 h 10 min to full")
        #expect(BatteryTime.phrase(minutes: 245, charging: false, onBattery: true) == "4 h 5 min left")
        #expect(BatteryTime.phrase(minutes: 30, charging: false, onBattery: false) == nil)
    }

    @Test func aReadingCarriesItsPowerSummary() throws {
        let reading = try #require(BatteryReading(current: 80, maximum: 100, charging: true, onBattery: false,
                                                  timeToEmpty: nil, timeToFull: 65_535, health: nil, condition: nil,
                                                  power: BatteryPower(batteryWatts: 30.2)))
        #expect(reading.minutesRemaining == nil)
        #expect(reading.powerSummary == "Charging at 30 W")
        #expect(SystemFormat.battery(reading) == "Charging")
    }
}

@Suite struct TopProcessesTests {
    private func sample(_ pid: Int32, started: UInt64 = 1, cpu: UInt64, memory: UInt64 = 0, name: String? = nil)
        -> ProcessReading {
        ProcessReading(pid: pid, started: started, name: name ?? "process-\(pid)", cpuNanoseconds: cpu,
                       residentBytes: memory)
    }

    @Test func busiestFirstAsAShareOfOneCore() {
        let before = [sample(10, cpu: 1_000_000_000), sample(11, cpu: 5_000_000_000), sample(12, cpu: 0)]
        let after = [sample(10, cpu: 2_000_000_000), // 1 s over 2 s: 50 %
                     sample(11, cpu: 8_000_000_000), // 3 s over 2 s: 150 %
                     sample(12, cpu: 0)]             // idle: left out
        let rows = TopProcesses.byCPU(previous: TopProcesses.baseline(before), current: after, interval: 2)
        #expect(rows.map(\.id.pid) == [11, 10])
        #expect(rows.map(\.cpu) == [1.5, 0.5])
        #expect(rows.map { TopProcesses.percent($0.cpu) } == ["150%", "50%"])
    }

    @Test func aReusedPidOrANewProcessIsNotCompared() {
        let before = [sample(20, started: 100, cpu: 9_000_000_000)]
        let after = [sample(20, started: 200, cpu: 9_500_000_000), sample(21, cpu: 4_000_000_000)]
        #expect(TopProcesses.byCPU(previous: TopProcesses.baseline(before), current: after, interval: 1).isEmpty)
    }

    @Test func needsAPreviousReadingAndAnInterval() {
        let now = [sample(1, cpu: 10)]
        #expect(TopProcesses.byCPU(previous: [:], current: now, interval: 2).isEmpty)
        #expect(TopProcesses.byCPU(previous: TopProcesses.baseline(now), current: now, interval: 0).isEmpty)
    }

    @Test func limitsToFive() {
        let before = (1...8).map { sample(Int32($0), cpu: 0) }
        let after = (1...8).map { sample(Int32($0), cpu: UInt64($0) * 100_000_000) }
        let rows = TopProcesses.byCPU(previous: TopProcesses.baseline(before), current: after, interval: 1)
        #expect(rows.map(\.id.pid) == [8, 7, 6, 5, 4])
    }

    @Test func largestMemoryFirst() {
        let rows = TopProcesses.byMemory([sample(1, cpu: 0, memory: 500), sample(2, cpu: 0, memory: 9_000),
                                          sample(3, cpu: 0, memory: 0), sample(4, cpu: 0, memory: 700)])
        #expect(rows.map(\.id.pid) == [2, 4, 1])
    }

    @Test func machTicksConvertWithTheTimebase() {
        #expect(TopProcesses.nanoseconds(3, numer: 125, denom: 3) == 125)
        #expect(TopProcesses.nanoseconds(42, numer: 1, denom: 1) == 42)
        // A long-lived process doesn't overflow the intermediate product.
        #expect(TopProcesses.nanoseconds(UInt64.max / 2, numer: 125, denom: 3) == UInt64.max)
        #expect(TopProcesses.nanoseconds(1 << 60, numer: 125, denom: 3) > 1 << 60)
        #expect(TopProcesses.percent(0.004) == "<1%")
    }
}

@Suite struct QuickNoteSearchTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private var list: QuickNoteList {
        QuickNoteList(notes: [
            QuickNote(text: "Café order\nOat latte", created: now, modified: now.addingTimeInterval(-10)),
            QuickNote(text: "Office hours questions", created: now, modified: now.addingTimeInterval(-20), pinned: true),
            QuickNote(text: "Groceries: oats, bananas", created: now, modified: now.addingTimeInterval(-5)),
            QuickNote(text: "", created: now, modified: now),
        ])
    }

    @Test func matchesEveryWordIgnoringCaseAndAccents() {
        #expect(list.search("cafe LATTE").map(\.title) == ["Café order"])
        #expect(list.search("oat").map(\.title) == ["Groceries: oats, bananas", "Café order"])
        #expect(list.search("oats bananas").map(\.title) == ["Groceries: oats, bananas"])
        #expect(list.search("nothing here").isEmpty)
    }

    @Test func pinnedNotesStayFirstInResults() {
        let results = list.search("o")
        #expect(results.first?.title == "Office hours questions")
        #expect(results.allSatisfy { !$0.isBlank })
    }

    @Test func aBlankQueryShowsEverything() {
        #expect(list.search("   ").count == 4)
        #expect(list.pinned.map(\.title) == ["Office hours questions"])
        #expect(list.unpinned.count == 3)
    }
}

// MARK: Claude Code usage

private enum Fixture {
    static func line(id: String?, model: String = "claude-opus-5-6", at date: Date, input: Int = 10, output: Int = 100,
                     write: Int = 0, read: Int = 0, block: Int = 0, extra: String = "") -> String {
        let stamp = date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let identifier = id.map { "\"id\":\"\($0)\"," } ?? ""
        return """
        {"type":"assistant","timestamp":"\(stamp)","requestId":"req_synthetic","apiBlockIndex":\(block),\
        "message":{\(identifier)"model":"\(model)","role":"assistant","content":[{"type":"text","text":"synthetic"}],\
        "usage":{"input_tokens":\(input),"output_tokens":\(output),"cache_creation_input_tokens":\(write),\
        "cache_read_input_tokens":\(read)\(extra)}}}
        """
    }

    static func user(at date: Date) -> String {
        let stamp = date.formatted(Date.ISO8601FormatStyle())
        return #"{"type":"user","timestamp":"\#(stamp)","message":{"role":"user","content":"synthetic usage words"}}"#
    }

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }
}

@Suite struct ClaudeUsageParserTests {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func readsTokenCountsAndModel() throws {
        let line = Fixture.line(id: "msg_1", at: date, input: 7, output: 868, write: 38_075, read: 12)
        let record = try #require(ClaudeUsageParser.record(from: Data(line.utf8), fallbackKey: "x"))
        #expect(record.model == "claude-opus-5-6")
        #expect(record.tokens == ClaudeTokenCounts(input: 7, output: 868, cacheWrite5m: 38_075, cacheRead: 12))
        #expect(abs(record.date.timeIntervalSince(date)) < 0.01)
        #expect(record.key == "m:msg_1|req_synthetic")
    }

    @Test func splitsCacheWritesByLifetimeWhenReported() throws {
        let extra = #","cache_creation":{"ephemeral_5m_input_tokens":300,"ephemeral_1h_input_tokens":700}"#
        let line = Fixture.line(id: "msg_2", at: date, write: 1_000, extra: extra)
        let record = try #require(ClaudeUsageParser.record(from: Data(line.utf8), fallbackKey: "x"))
        #expect(record.tokens.cacheWrite5m == 300)
        #expect(record.tokens.cacheWrite1h == 700)
    }

    @Test func skipsOtherLinesAndBadValues() {
        let lines = [
            Fixture.user(at: date),
            Fixture.line(id: "msg_3", model: "<synthetic>", at: date),
            Fixture.line(id: "msg_4", at: date, input: 0, output: 0),
            Fixture.line(id: "msg_5", at: date, input: 5_000_000_000),
            Fixture.line(id: "msg_6", at: date, input: -3),
            #"{"type":"assistant","message":{"usage":{"input_tokens":5}}}"#, // no timestamp
            #"{"type":"assistant","usage" truncated"#,
            "",
        ]
        for line in lines { #expect(ClaudeUsageParser.record(from: Data(line.utf8), fallbackKey: "x") == nil) }
    }

    @Test func aLineWithoutAnIDUsesItsPosition() throws {
        let line = Fixture.line(id: nil, at: date)
        let record = try #require(ClaudeUsageParser.record(from: Data(line.utf8), fallbackKey: "file#120"))
        #expect(record.key == "f:file#120")
    }

    @Test func repeatedLinesForOneResponseCountOnce() throws {
        var ledger = ClaudeUsageLedger()
        for block in 0..<3 {
            let line = Fixture.line(id: "msg_7", at: date, output: 382, block: block)
            ledger.insert(try #require(ClaudeUsageParser.record(from: Data(line.utf8), fallbackKey: "f#\(block)")))
        }
        let summary = ledger.summary(now: date.addingTimeInterval(60), calendar: Fixture.calendar)
        #expect(summary.week.responses == 1)
        #expect(summary.week.tokens.output == 382)
    }
}

@Suite struct ClaudeUsagePriceTests {
    @Test func theMostSpecificFamilyWins() throws {
        #expect(try #require(ClaudeModelPrice.price(for: "bedrock-claude-opus-5-5")).input == 4)
        #expect(try #require(ClaudeModelPrice.price(for: "claude-opus-5")).input == 5)
        #expect(try #require(ClaudeModelPrice.price(for: "us.anthropic.claude-sonnet-4-5-v1:0")).input == 3)
        #expect(try #require(ClaudeModelPrice.price(for: "claude-fable-5-2")).output == 40)
        #expect(try #require(ClaudeModelPrice.price(for: "claude-haiku-5-5")).input == 0.10)
        #expect(ClaudeModelPrice.price(for: "some-other-model") == nil)
    }

    @Test func costAddsEachBillingClass() throws {
        let price = try #require(ClaudeModelPrice.price(for: "claude-opus-5-6"))
        let tokens = ClaudeTokenCounts(input: 1_000_000, output: 1_000_000, cacheWrite5m: 1_000_000,
                                       cacheWrite1h: 1_000_000, cacheRead: 1_000_000)
        // 4 + 20 + 5 (1.25×) + 8 (2×) + 0.20
        #expect(abs(price.cost(tokens) - 37.2) < 0.0001)
    }

    @Test func todayAndThisWeekWithUnpricedModels() throws {
        let calendar = Fixture.calendar
        // Wednesday 2026-12-23 15:00 UTC; the week starts Monday the 21st.
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 15)))
        var ledger = ClaudeUsageLedger()
        let records = [
            ClaudeUsageRecord(key: "a", model: "claude-opus-5-6", date: now.addingTimeInterval(-3_600),
                              tokens: .init(input: 1_000_000)),
            ClaudeUsageRecord(key: "b", model: "claude-sonnet-5-6", date: now.addingTimeInterval(-86_400),
                              tokens: .init(output: 1_000_000)),
            ClaudeUsageRecord(key: "c", model: "mystery-model", date: now.addingTimeInterval(-7_200),
                              tokens: .init(input: 500)),
            // Last Sunday: before this week.
            ClaudeUsageRecord(key: "d", model: "claude-opus-5-6", date: now.addingTimeInterval(-4 * 86_400),
                              tokens: .init(input: 9_000_000)),
        ]
        records.forEach { ledger.insert($0) }
        let summary = ledger.summary(now: now, calendar: calendar)
        #expect(summary.today.tokens.total == 1_000_500)
        #expect(abs(summary.today.cost - 4) < 0.0001)
        #expect(summary.today.unpricedTokens == 500)
        #expect(summary.week.tokens.total == 2_000_500)
        #expect(abs(summary.week.cost - 14) < 0.0001)
        #expect(summary.breakdown(.week).models.map(\.name) == ["claude-opus-5-6", "claude-sonnet-5-6", "mystery-model"])
        ledger.prune(before: summary.weekStart)
        #expect(ledger.records["d"] == nil)
    }

    @Test func formatting() {
        #expect(ClaudeUsageFormat.tokens(950) == "950")
        #expect(ClaudeUsageFormat.tokens(12_400) == "12K")
        #expect(ClaudeUsageFormat.tokens(1_240_000) == "1.2M")
        #expect(ClaudeUsageFormat.tokens(3_000_000) == "3M")
        #expect(ClaudeUsageFormat.tokens(999_999) == "1M")
        #expect(ClaudeUsageFormat.cost(0) == "$0")
        #expect(ClaudeUsageFormat.cost(0.004) == "<$0.01")
        #expect(ClaudeUsageFormat.cost(4.1) == "$4.10")
        #expect(ClaudeUsageFormat.cost(1_240.4) == "$1,240")
        #expect(ClaudeUsageFormat.line(.init(tokens: .init(input: 1_200_000), cost: 4.8)) == "1.2M tokens · ~$4.80")
        #expect(ClaudeUsageFormat.line(.init(tokens: .init(input: 100), unpricedTokens: 100)) == "100 tokens")
    }
}

@Suite struct ClaudeUsageScannerTests {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("eave-claude-usage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("project-a/session-1/subagents"),
                                                withIntermediateDirectories: true)
        return root
    }

    private func append(_ text: String, to url: URL) throws {
        if !FileManager.default.fileExists(atPath: url.path) {
            try Data().write(to: url)
        }
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    @Test func readsOnlyWhatWasAppended() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let calendar = Calendar(identifier: .gregorian)
        let session = root.appendingPathComponent("project-a/session-1.jsonl")
        let subagent = root.appendingPathComponent("project-a/session-1/subagents/agent-1.jsonl")
        try append(Fixture.user(at: now) + "\n" + Fixture.line(id: "m1", at: now, output: 100) + "\n"
                   + Fixture.line(id: "m1", at: now, output: 100, block: 1) + "\n", to: session)
        try append(Fixture.line(id: "s1", model: "claude-haiku-5-5", at: now, output: 50) + "\n", to: subagent)

        var scanner = ClaudeUsageScanner()
        let first = scanner.scan(root: root, now: now, calendar: calendar)
        #expect(!first.pending)
        #expect(scanner.ledger.summary(now: now, calendar: calendar).today.tokens.output == 150)

        // A partial last line waits until it's complete.
        let partial = Fixture.line(id: "m2", at: now, output: 1_000)
        let cut = partial.index(partial.startIndex, offsetBy: partial.count / 2)
        try append(String(partial[..<cut]), to: session)
        let second = scanner.scan(root: root, now: now, calendar: calendar)
        #expect(second.bytesRead > 0)
        #expect(scanner.ledger.summary(now: now, calendar: calendar).today.tokens.output == 150)
        try append(String(partial[cut...]) + "\n", to: session)
        scanner.scan(root: root, now: now, calendar: calendar)
        #expect(scanner.ledger.summary(now: now, calendar: calendar).today.tokens.output == 1_150)

        // Nothing new: nothing read.
        #expect(scanner.scan(root: root, now: now, calendar: calendar).bytesRead == 0)
    }

    @Test func aReplacedFileIsReadFromTheStart() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let calendar = Calendar(identifier: .gregorian)
        let session = root.appendingPathComponent("project-a/session-2.jsonl")
        try append(Fixture.line(id: "r1", at: now, output: 10) + "\n" + Fixture.line(id: "r2", at: now, output: 20)
                   + "\n", to: session)
        var scanner = ClaudeUsageScanner()
        scanner.scan(root: root, now: now, calendar: calendar)
        try FileManager.default.removeItem(at: session)
        try append(Fixture.line(id: "r3", at: now, output: 5) + "\n", to: session)
        scanner.scan(root: root, now: now, calendar: calendar)
        let summary = scanner.ledger.summary(now: now, calendar: calendar)
        #expect(summary.today.tokens.output == 35)
        #expect(summary.today.responses == 3)
    }

    @Test func filesFromBeforeThisWeekAreNeverOpened() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let calendar = Calendar(identifier: .gregorian)
        let old = root.appendingPathComponent("project-a/old.jsonl")
        // The line claims to be from today, but the file wasn't touched this week, so it can't have new usage.
        try append(Fixture.line(id: "o1", at: now, output: 999) + "\n", to: old)
        let lastMonth = now.addingTimeInterval(-40 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: lastMonth], ofItemAtPath: old.path)
        let ignored = root.appendingPathComponent("project-a/notes.txt")
        try append(Fixture.line(id: "t1", at: now) + "\n", to: ignored)
        var scanner = ClaudeUsageScanner()
        let pass = scanner.scan(root: root, now: now, calendar: calendar)
        #expect(pass.bytesRead == 0)
        #expect(scanner.ledger.records.isEmpty)
    }

    @Test func aSmallBudgetSpreadsTheFirstScanOverPasses() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let calendar = Calendar(identifier: .gregorian)
        let session = root.appendingPathComponent("project-a/big.jsonl")
        let lines = (0..<40).map { Fixture.line(id: "b\($0)", at: now, output: 1) }.joined(separator: "\n") + "\n"
        try append(lines, to: session)
        var scanner = ClaudeUsageScanner()
        var passes = 0
        var pass = scanner.scan(root: root, now: now, calendar: calendar, budget: 2_000)
        passes += 1
        while pass.pending, passes < 100 {
            pass = scanner.scan(root: root, now: now, calendar: calendar, budget: 2_000)
            passes += 1
        }
        #expect(passes > 1)
        #expect(scanner.ledger.summary(now: now, calendar: calendar).today.responses == 40)
    }
}
