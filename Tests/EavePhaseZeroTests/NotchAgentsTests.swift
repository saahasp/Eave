import Foundation
import EaveDomain
import Testing

// Eave 2.6 · Notch Platform, agents stream (ADR 0020): the display-only eave:// activity API.

private func parse(_ string: String) -> AgentActivityCommand? {
    guard let url = URL(string: string) else { return nil }
    return AgentActivityURL.parse(url)
}

private func update(_ string: String) -> AgentRunUpdate? {
    if case let .update(update) = parse(string) { return update }
    return nil
}

@Suite struct NotchAgentsURLTests {
    @Test func aFullUpdateParses() throws {
        let result = try #require(update(
            "eave://activity?id=claude-1234&status=waiting&title=Fix%20the%20build&detail=Needs%20permission"
                + "&project=Eave&source=claude-code&progress=0.25"))
        #expect(result == AgentRunUpdate(id: "claude-1234", status: .waiting, title: "Fix the build",
                                         detail: "Needs permission", project: "Eave", source: .claudeCode,
                                         progress: 0.25))
    }

    @Test func clearParses() {
        #expect(parse("eave://activity/clear?id=run-1") == .clear(id: "run-1"))
        #expect(parse("Eave://Activity/Clear?id=run-1") == .clear(id: "run-1"))
    }

    @Test func otherSchemesHostsAndPathsAreIgnored() {
        #expect(parse("https://activity?id=a") == nil)
        #expect(parse("eave://open?id=a") == nil)
        #expect(parse("eave://activity/run?id=a&command=rm") == nil)
        #expect(parse("eave://settings?id=a") == nil)
        #expect(parse("eave:activity?id=a") == nil)
    }

    @Test func theIDIsRequiredAndRestricted() {
        #expect(parse("eave://activity?status=running") == nil)
        #expect(parse("eave://activity?id=") == nil)
        #expect(parse("eave://activity?id=a%20b") == nil)
        #expect(parse("eave://activity?id=..%2F..%2Fetc") == nil)
        #expect(parse("eave://activity?id=caf%C3%A9") == nil)
        #expect(parse("eave://activity?id=\(String(repeating: "a", count: 129))") == nil)
        #expect(update("eave://activity?id=\(String(repeating: "a", count: 128))") != nil)
        #expect(parse("eave://activity/clear?id=a%0Ab") == nil)
    }

    @Test func aBadStatusRejectsTheURL() {
        #expect(parse("eave://activity?id=a&status=approve") == nil)
        #expect(parse("eave://activity?id=a&status=") == nil)
        #expect(update("eave://activity?id=a&status=DONE")?.status == .done)
        #expect(update("eave://activity?id=a")?.status == nil)
    }

    @Test func unknownSourcesBecomeOtherAndUnknownKeysAreIgnored() {
        let result = update("eave://activity?id=a&source=evil&command=open%20-a%20Terminal&url=https://x")
        #expect(result == AgentRunUpdate(id: "a", source: .other))
    }

    @Test func theFirstValueOfARepeatedKeyWins() {
        #expect(update("eave://activity?id=a&status=running&status=done")?.status == .running)
        #expect(update("eave://activity?id=a&id=b")?.id == "a")
    }

    @Test func progressIsClampedAndInvalidProgressIgnored() {
        #expect(update("eave://activity?id=a&progress=1.5")?.progress == 1)
        #expect(update("eave://activity?id=a&progress=-2")?.progress == 0)
        #expect(update("eave://activity?id=a&progress=nan")?.progress == nil)
        #expect(update("eave://activity?id=a&progress=inf")?.progress == nil)
        #expect(update("eave://activity?id=a&progress=half")?.progress == nil)
        #expect(update("eave://activity?id=a&progress=1e999")?.progress == nil)
    }

    @Test func oversizeURLsAreRejected() {
        let long = String(repeating: "x", count: AgentActivityURL.maximumURLLength)
        #expect(parse("eave://activity?id=a&detail=\(long)") == nil)
    }

    @Test func onlyTheFirstQueryItemsAreRead() {
        let padding = (0..<AgentActivityURL.maximumQueryItems).map { "k\($0)=v" }.joined(separator: "&")
        #expect(parse("eave://activity?\(padding)&id=a") == nil)
        #expect(update("eave://activity?id=a&\(padding)&status=done")?.status == nil)
    }

    @Test func fieldsAreCappedInCharacters() throws {
        let title = String(repeating: "é", count: 200)
        let result = try #require(update("eave://activity?id=a&title=\(title.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)"))
        let capped = try #require(result.title)
        #expect(capped.count == AgentActivityURL.maximumTitleLength)
        #expect(capped.hasSuffix("…"))
        #expect(AgentActivityURL.sanitize(String(repeating: "d", count: 500), limit: 200)?.count == 200)
        #expect(AgentActivityURL.sanitize(String(repeating: "p", count: 60), limit: 60)?.count == 60)
    }

    @Test func controlsAndNewlinesBecomeSingleSpaces() {
        #expect(AgentActivityURL.sanitize("Line one\nLine\ttwo\r\n\u{0007}three  ", limit: 80) == "Line one Line two three")
        #expect(AgentActivityURL.sanitize("a\u{2028}b\u{2029}c", limit: 80) == "a b c")
        #expect(update("eave://activity?id=a&title=%0A%0D%09%00")?.title == nil)
    }

    @Test func bidirectionalOverridesAndInvisibleCharactersAreRemoved() {
        // "Done" spoofed with a right-to-left override, isolates, marks and zero-width characters.
        let spoof = "\u{202E}enoD\u{202C} \u{2066}x\u{2069}\u{200E}\u{200F}\u{061C}\u{200B}\u{FEFF}y"
        #expect(AgentActivityURL.sanitize(spoof, limit: 80) == "enoD xy")
    }

    @Test func unicodeTextAndEmojiSequencesSurvive() {
        let text = "日本語 · Ünïcödé · 👩🏽‍💻 · 🏳️‍🌈 · 🇯🇵"
        #expect(AgentActivityURL.sanitize(text, limit: 80) == text)
        let encoded = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        #expect(update("eave://activity?id=a&project=\(encoded)")?.project == text)
    }

    @Test func stackedCombiningMarksAreDropped() {
        let zalgo = "a" + String(repeating: "\u{0301}", count: 40) + "b"
        #expect(AgentActivityURL.sanitize(zalgo, limit: 80) == "b")
        #expect(AgentActivityURL.sanitize("e\u{0301}", limit: 80) == "é")
    }

    @Test func injectionTextIsInertData() {
        // Values are never interpreted: shell, HTML and URL text is kept as plain, capped text.
        let result = update("eave://activity?id=a&title=%24(rm%20-rf%20~)%3B%60id%60&detail=%3Cscript%3Ealert(1)%3C%2Fscript%3E"
                            + "&project=file%3A%2F%2F%2Fetc%2Fpasswd")
        #expect(result?.title == "$(rm -rf ~);`id`")
        #expect(result?.detail == "<script>alert(1)</script>")
        #expect(result?.project == "file:///etc/passwd")
    }
}

@Suite struct NotchAgentsGateTests {
    let start = Date(timeIntervalSince1970: 1_000_000)

    private func running(_ id: String, detail: String? = nil) -> AgentActivityCommand {
        .update(AgentRunUpdate(id: id, status: .running, detail: detail))
    }

    @Test func aBurstOfTwentyIsAdmittedImmediately() {
        var gate = AgentUpdateGate()
        let admitted = (0..<20).flatMap { gate.offer(running("r\($0)"), at: start) }
        #expect(admitted.count == 20)
        #expect(gate.pendingCount == 0)
        #expect(gate.nextRelease(after: start) == nil)
    }

    @Test func updatesBeyondTheRateAreCoalescedPerRun() {
        var gate = AgentUpdateGate()
        for index in 0..<20 { _ = gate.offer(running("r\(index)"), at: start) }
        #expect(gate.offer(.update(AgentRunUpdate(id: "x", status: .running, title: "Build")), at: start).isEmpty)
        #expect(gate.offer(.update(AgentRunUpdate(id: "x", detail: "Compiling")), at: start).isEmpty)
        #expect(gate.offer(.update(AgentRunUpdate(id: "x", status: .done)), at: start).isEmpty)
        #expect(gate.offer(running("y"), at: start).isEmpty)
        #expect(gate.pendingCount == 2)
        let next = gate.nextRelease(after: start)
        #expect(next == start.addingTimeInterval(1.0 / 20))
        let released = gate.drain(at: start.addingTimeInterval(1.0 / 20))
        #expect(released == [.update(AgentRunUpdate(id: "x", status: .done, title: "Build", detail: "Compiling"))])
        #expect(gate.drain(at: start.addingTimeInterval(2.0 / 20)) == [running("y")])
        #expect(gate.pendingCount == 0)
    }

    @Test func aClearSupersedesPendingUpdates() {
        var gate = AgentUpdateGate(rate: 1)
        _ = gate.offer(running("a"), at: start)
        _ = gate.offer(running("b", detail: "one"), at: start)
        _ = gate.offer(.clear(id: "b"), at: start)
        _ = gate.offer(running("b", detail: "two"), at: start)
        #expect(gate.drain(at: start.addingTimeInterval(1)) == [.clear(id: "b"), running("b", detail: "two")])
    }

    @Test func theSustainedRateIsTwentyPerSecond() {
        var gate = AgentUpdateGate()
        var applied = 0
        // 1,000 updates over one second, to 1,000 different runs.
        for index in 0..<1000 {
            applied += gate.offer(running("r\(index)"), at: start.addingTimeInterval(Double(index) / 1000)).count
        }
        // The burst of 20 plus 20 refilled during the second, give or take one at the boundary.
        #expect((39...41).contains(applied))
        #expect((1...50).contains(gate.pendingCount))
    }

    @Test func pendingRunsAreCapped() {
        var gate = AgentUpdateGate(rate: 1, maximumPending: 3)
        _ = gate.offer(running("first"), at: start)
        for index in 0..<10 { _ = gate.offer(running("r\(index)"), at: start) }
        #expect(gate.pendingCount == 3)
        // An update to a run already waiting still coalesces.
        _ = gate.offer(running("r0", detail: "newer"), at: start)
        #expect(gate.pendingCount == 3)
        #expect(gate.drain(at: start.addingTimeInterval(1)) == [running("r0", detail: "newer")])
    }

    @Test func pendingCommandsAreReleasedBeforeANewOne() {
        var gate = AgentUpdateGate(rate: 1)
        _ = gate.offer(running("a"), at: start)
        _ = gate.offer(running("b"), at: start)
        let later = gate.offer(running("c"), at: start.addingTimeInterval(2))
        #expect(later == [running("b")])
        #expect(gate.pendingCount == 1)
    }
}

@Suite struct NotchAgentsRunBookTests {
    let start = Date(timeIntervalSince1970: 2_000_000)

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    @discardableResult
    private func send(_ book: inout AgentRunBook, _ id: String, _ status: AgentRunStatus? = nil, detail: String? = nil,
                      project: String? = nil, source: AgentSource? = nil, at seconds: TimeInterval)
        -> AgentRunBook.Transition? {
        book.apply(.update(AgentRunUpdate(id: id, status: status, detail: detail, project: project, source: source)),
                   at: at(seconds))
    }

    @Test func aNewRunStartsRunningAndRecordsItsTimeline() throws {
        var book = AgentRunBook()
        let transition = send(&book, "a", project: "Eave", source: .claudeCode, at: 0)
        #expect(transition?.from == nil)
        #expect(transition?.to == .running)
        send(&book, "a", detail: "Reading files", at: 5)
        send(&book, "a", detail: "Reading files", at: 6)
        send(&book, "a", .waiting, detail: "Permission to use Bash", at: 10)
        let run = try #require(book.run("a"))
        #expect(run.status == .waiting)
        #expect(run.project == "Eave")
        #expect(run.source == .claudeCode)
        #expect(run.timeline.map(\.status) == [.running, .running, .waiting])
        #expect(run.timeline.map(\.detail) == [nil, "Reading files", "Permission to use Bash"])
        #expect(run.statusChanged == at(10))
        #expect(run.turnStarted == at(0))
    }

    @Test func updatesWithoutAStatusKeepTheStatusAndReportNoTransition() {
        var book = AgentRunBook()
        send(&book, "a", .waiting, at: 0)
        #expect(send(&book, "a", detail: "still", at: 1) == nil)
        #expect(book.run("a")?.status == .waiting)
        #expect(book.run("a")?.updated == at(1))
    }

    @Test func finishedRunsCollapseAfterTwoMinutesAndAreRemovedAfterTwoHours() throws {
        var book = AgentRunBook()
        send(&book, "a", at: 0)
        send(&book, "a", .done, at: 60)
        let run = try #require(book.run("a"))
        #expect(run.finished == at(60))
        #expect(AgentRunBook.phase(of: run, at: at(60 + 119)) == .finished)
        #expect(AgentRunBook.phase(of: run, at: at(60 + 120)) == .collapsed)
        #expect(AgentRunBook.phase(of: run, at: at(60 + 7199)) == .collapsed)
        #expect(AgentRunBook.phase(of: run, at: at(60 + 7200)) == .expired)
        let early = book.prune(at: at(60 + 7199))
        #expect(!early)
        let late = book.prune(at: at(60 + 7200))
        #expect(late)
        #expect(book.runs.isEmpty)
    }

    @Test func quietActiveRunsGoStaleAfterThirtyMinutesAndAreRemovedAfterTwoHours() throws {
        var book = AgentRunBook()
        send(&book, "running", at: 0)
        send(&book, "waiting", .waiting, at: 0)
        for id in ["running", "waiting"] {
            let run = try #require(book.run(id))
            #expect(AgentRunBook.phase(of: run, at: at(1799)) == .active)
            #expect(AgentRunBook.phase(of: run, at: at(1800)) == .stale)
            #expect(AgentRunBook.phase(of: run, at: at(7200)) == .expired)
        }
        // A heartbeat keeps a long run fresh.
        send(&book, "running", at: 1700)
        #expect(AgentRunBook.phase(of: try #require(book.run("running")), at: at(1900)) == .active)
    }

    @Test func applyingPrunesExpiredRuns() {
        var book = AgentRunBook()
        send(&book, "old", at: 0)
        send(&book, "new", at: 7200)
        #expect(book.runs.map(\.id) == ["new"])
    }

    @Test func theNextTurnRestartsElapsedTimeAndContinuesTheTimeline() throws {
        var book = AgentRunBook()
        send(&book, "s", detail: "first", at: 0)
        send(&book, "s", .done, at: 30)
        let transition = send(&book, "s", .running, at: 90)
        #expect(transition?.from == .done)
        let run = try #require(book.run("s"))
        #expect(run.turnStarted == at(90))
        #expect(run.finished == nil)
        #expect(run.detail == nil)
        #expect(run.timeline.map(\.status) == [.running, .done, .running])
    }

    @Test func theTimelineKeepsTheNewestFiftyEvents() throws {
        var book = AgentRunBook()
        for index in 0..<80 { send(&book, "a", detail: "step \(index)", at: TimeInterval(index)) }
        let run = try #require(book.run("a"))
        #expect(run.timeline.count == AgentRunBook.maximumEvents)
        #expect(run.timeline.first?.detail == "step 30")
        #expect(run.timeline.last?.detail == "step 79")
    }

    @Test func theBookKeepsFiftyRunsEvictingFinishedOnesFirst() {
        var book = AgentRunBook()
        send(&book, "finished", .done, at: 0)
        for index in 0..<49 { send(&book, "r\(index)", at: TimeInterval(1 + index)) }
        #expect(book.runs.count == 50)
        send(&book, "overflow", at: 100)
        #expect(book.runs.count == 50)
        #expect(book.run("finished") == nil)
        #expect(book.run("r0") != nil)
        send(&book, "overflow-2", at: 101)
        #expect(book.runs.count == 50)
        #expect(book.run("r0") == nil)
        #expect(book.run("overflow-2") != nil)
    }

    @Test func clearingRemovesOneRunOrEveryFinishedRun() {
        var book = AgentRunBook()
        send(&book, "a", at: 0)
        send(&book, "b", .done, at: 0)
        send(&book, "c", .failed, at: 0)
        book.apply(.clear(id: "a"), at: at(1))
        #expect(book.runs.map(\.id) == ["b", "c"])
        send(&book, "d", at: 2)
        book.clearFinished()
        #expect(book.runs.map(\.id) == ["d"])
    }

    @Test func theNextChangeIsTheEarliestUpcomingTransition() {
        var book = AgentRunBook()
        #expect(book.nextChange(after: start) == nil)
        send(&book, "a", at: 0)
        #expect(book.nextChange(after: at(0)) == at(1800))
        send(&book, "b", .done, at: 100)
        #expect(book.nextChange(after: at(100)) == at(110))
        #expect(book.nextChange(after: at(110)) == at(220))
        #expect(book.nextChange(after: at(220)) == at(1800))
    }
}

@Suite struct NotchAgentsPresentationTests {
    let start = Date(timeIntervalSince1970: 3_000_000)

    private func book(_ updates: [(String, AgentRunStatus?, TimeInterval)]) -> AgentRunBook {
        var book = AgentRunBook()
        for (id, status, seconds) in updates {
            book.apply(.update(AgentRunUpdate(id: id, status: status, project: "P\(id)", source: .claudeCode)),
                       at: start.addingTimeInterval(seconds))
        }
        return book
    }

    @Test func waitingLeadsWithACountOfTheOthers() {
        let runs = book([("a", .running, 0), ("b", .waiting, 5), ("c", .running, 10), ("d", .done, 11)]).runs
        let summary = AgentTabSummary.resolve(runs, at: start.addingTimeInterval(12))
        #expect(summary?.kind == .waiting)
        #expect(summary?.run.id == "b")
        #expect(summary?.others == 2)
    }

    @Test func runningShowsTheMostRecentlyStartedTurn() {
        let runs = book([("a", .running, 0), ("c", .running, 10)]).runs
        let summary = AgentTabSummary.resolve(runs, at: start.addingTimeInterval(12))
        #expect(summary?.kind == .running)
        #expect(summary?.run.id == "c")
        #expect(summary?.others == 1)
    }

    @Test func aCompletionShowsBrieflyThenNothing() {
        let runs = book([("a", .running, 0), ("a", .failed, 20)]).runs
        let summary = AgentTabSummary.resolve(runs, at: start.addingTimeInterval(25))
        #expect(summary?.kind == .completed)
        #expect(summary?.run.status == .failed)
        #expect(summary?.expires == start.addingTimeInterval(30))
        #expect(AgentTabSummary.resolve(runs, at: start.addingTimeInterval(30)) == nil)
    }

    @Test func staleRunsLeaveTheTab() {
        let runs = book([("a", .waiting, 0)]).runs
        #expect(AgentTabSummary.resolve(runs, at: start.addingTimeInterval(1800)) == nil)
    }

    @Test func groupsPutWaitingFirstAndCollapseOldFinishedRuns() {
        var book = AgentRunBook()
        func send(_ id: String, _ status: AgentRunStatus, _ project: String?, _ seconds: TimeInterval) {
            book.apply(.update(AgentRunUpdate(id: id, status: status, project: project)),
                       at: start.addingTimeInterval(seconds))
        }
        send("old", .done, "Eave", 0)
        send("run", .running, "Eave", 100)
        send("wait", .waiting, "Site", 110)
        send("free", .done, nil, 120)
        let (current, earlier) = AgentProjectGroup.groups(book.runs, at: start.addingTimeInterval(130))
        #expect(current.map(\.project) == ["Site", "Eave", "Other"])
        #expect(current[1].runs.map(\.id) == ["run"])
        #expect(earlier.map(\.id) == ["old"])
    }

    @Test func notificationsPostOnlyForNewWaitingAndFinishedStatesInTheBackground() throws {
        var book = AgentRunBook()
        let start = book.apply(.update(AgentRunUpdate(id: "a", status: .running, project: "Eave", source: .claudeCode)),
                               at: self.start)
        let started = try #require(start)
        #expect(AgentNotificationPlan.content(for: started, frontmost: false, enabled: true, sourceEnabled: true) == nil)
        let wait = book.apply(.update(AgentRunUpdate(id: "a", status: .waiting, detail: "Permission to use Bash")),
                              at: self.start)
        let waiting = try #require(wait)
        let content = try #require(AgentNotificationPlan.content(for: waiting, frontmost: false, enabled: true,
                                                                 sourceEnabled: true))
        #expect(content.title == "Claude needs you · Eave")
        #expect(content.body == "Permission to use Bash")
        #expect(AgentNotificationPlan.content(for: waiting, frontmost: true, enabled: true, sourceEnabled: true) == nil)
        #expect(AgentNotificationPlan.content(for: waiting, frontmost: false, enabled: false, sourceEnabled: true) == nil)
        #expect(AgentNotificationPlan.content(for: waiting, frontmost: false, enabled: true, sourceEnabled: false) == nil)
        let fail = book.apply(.update(AgentRunUpdate(id: "a", status: .failed)), at: self.start)
        let failed = try #require(fail)
        let failure = AgentNotificationPlan.content(for: failed, frontmost: false, enabled: true, sourceEnabled: true)
        #expect(failure?.title == "Claude failed · Eave")
        #expect(failure?.body == "The run failed.")
        #expect(AgentNotificationPlan.identifier(for: "a") == "eave.agent.a")
    }

    @Test func notificationsAreBudgetedPerMinute() {
        var budget = AgentNotificationBudget(limit: 6, window: 60)
        let allowed = (0..<20).filter { budget.allow(at: start.addingTimeInterval(Double($0))) }
        #expect(allowed.count == 6)
        let afterAMinute = budget.allow(at: start.addingTimeInterval(60))
        #expect(afterAMinute)
    }

    @Test func durationsReadShortly() {
        #expect(AgentDuration.short(42) == "42 s")
        #expect(AgentDuration.short(4 * 60 + 5) == "4 min")
        #expect(AgentDuration.short(72 * 60) == "1 h 12 min")
        #expect(AgentDuration.short(120 * 60) == "2 h")
    }
}

/// `scripts/eave-activity` with `open` replaced by `echo` (EAVE_ACTIVITY_OPEN).
@Suite struct NotchAgentsScriptTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    private func run(_ arguments: [String], stdin: String? = nil, script: String = "eave-activity") throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [Self.root.appendingPathComponent("scripts/\(script)").path] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["EAVE_ACTIVITY_OPEN"] = "echo"
        environment["TMPDIR"] = FileManager.default.temporaryDirectory
            .appendingPathComponent("eave-activity-test-\(UUID().uuidString)").path
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        let input = Pipe()
        process.standardInput = input
        try process.run()
        if let stdin { input.fileHandleForWriting.write(Data(stdin.utf8)) }
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0 || script != "eave-activity")
        return String(decoding: data, as: UTF8.self)
    }

    private func url(_ output: String) -> String? {
        output.split(separator: "\n").first.map { String($0.dropFirst("-g ".count)) }
    }

    @Test func argumentsArePercentEncodedAndRoundTrip() throws {
        let title = "Build & test: 100% ✓ naïve #1 a+b=c/d?"
        let output = try run(["--id", "run-1", "--status", "running", "--title", title, "--detail", "line\none",
                              "--project", "My Project", "--source", "terminal", "--progress", "0.5"])
        #expect(output.hasPrefix("-g eave://activity?id=run-1&status=running&title=Build%20%26%20test%3A%20100%25%20%E2%9C%93"))
        let command = try #require(url(output).flatMap(URL.init(string:)).flatMap(AgentActivityURL.parse))
        #expect(command == .update(AgentRunUpdate(id: "run-1", status: .running, title: title, detail: "line one",
                                                  project: "My Project", source: .terminal, progress: 0.5)))
    }

    @Test func clearAndClaudeHooksProduceTheDocumentedURLs() throws {
        #expect(try run(["--clear", "--id", "run-1"]) == "-g eave://activity/clear?id=run-1\n")
        let hook = #"{"session_id":"abc-123","cwd":"/tmp/Some Project","hook_event_name":"Notification","message":"Claude needs your permission to use Bash"}"#
        #expect(try run(["claude-hook"], stdin: hook)
                == "-g eave://activity?id=claude-abc-123&status=waiting&detail=Claude%20needs%20your%20permission%20to%20use%20Bash&project=Some%20Project&source=claude-code\n")
        let unsafe = #"{"session_id":"a b;rm -rf","hook_event_name":"Stop"}"#
        #expect(try run(["claude-hook"], stdin: unsafe) == "")
        let codex = #"{"type":"agent-turn-complete","thread-id":"t-9","cwd":"/tmp/proj","last-assistant-message":"secret"}"#
        #expect(try run(["codex-notify", codex]) == "-g eave://activity?id=codex-t-9&status=done&project=proj&source=codex\n")
    }

    @Test func oversizeArgumentsAreCutOnACharacterBoundary() throws {
        let output = try run(["--id", "a", "--detail", String(repeating: "é", count: 1000)])
        let link = try #require(url(output))
        #expect(link.utf8.count < AgentActivityURL.maximumURLLength)
        let command = try #require(URL(string: link).flatMap(AgentActivityURL.parse))
        guard case let .update(update) = command else { Issue.record("Expected an update"); return }
        #expect(update.detail?.count == AgentActivityURL.maximumDetailLength)
    }

    @Test func eaveRunPreservesTheExitCodeAndReportsIt() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [Self.root.appendingPathComponent("scripts/eave-run").path, "--project", "Demo", "--",
                             "/bin/sh", "-c", "exit 3"]
        var environment = ProcessInfo.processInfo.environment
        environment["EAVE_ACTIVITY_OPEN"] = "echo"
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 3)
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines.first?.contains("status=running&title=sh&detail=Started&project=Demo&source=terminal") == true)
        #expect(lines.last?.contains("status=failed&detail=Exited%20with%203%20after%20") == true)
    }
}
