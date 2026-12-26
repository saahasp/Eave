import CSQLite
import Foundation
import EaveDomain
import EavePersistence
import Testing

/// Synthetic focus history coverage for schema v3 (ADR 0007). Every database is temporary.
struct FocusHistoryTests {
    private static let epoch = Date(timeIntervalSince1970: 1_800_000_000)
    private let connection = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
    private let link = FocusTaskLink(listID: "synthetic-list", taskID: "synthetic-task")

    private func at(_ seconds: TimeInterval, wall: TimeInterval? = nil, boot: String = "boot-A") -> TimerSample {
        TimerSample(wallTime: Self.epoch.addingTimeInterval(wall ?? seconds), elapsedTime: seconds, bootID: boot)
    }

    private func temporaryStore() -> (LocalProductivityStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "eave-history-\(UUID().uuidString)")
        return (LocalProductivityStore(url: directory.appending(path: "local.sqlite3")), directory)
    }

    /// Mirrors `ProductivityModel.applyChange`: settle, re-anchor, apply the operation, then commit the
    /// snapshot and derived history together against the caller's last committed state.
    @discardableResult
    private func commit(_ store: LocalProductivityStore, _ state: inout ProductivitySnapshot, at sample: TimerSample,
                        _ operation: (inout ProductivitySnapshot, TimerSample) -> Void = { _, _ in }) throws -> [FocusHistoryEntry] {
        let previous = state
        var next = previous
        var settled: [FocusTimer] = []
        next.timer.settle(at: sample, settings: next.settings, completed: &settled)
        next.timer.refreshClockAnchor(at: sample)
        let base = next.timer
        operation(&next, sample)
        let history = FocusHistory.entries(settled: settled, base: base, next: next.timer, at: sample)
        if next != previous { try store.save(next, replacing: previous, history: history) }
        state = next
        return history
    }

    private func everything(_ store: LocalProductivityStore) throws -> [FocusHistoryEntry] {
        try store.focusHistory(endingIn: DateInterval(start: .distantPast, end: .distantFuture))
    }

    // MARK: Migration

    @Test func versionTwoDatabaseMigratesWithSnapshotAndOutboxUnchanged() throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var legacy = ProductivitySnapshot(settings: FocusSettings(focusMinutes: 40))
        legacy.countdowns = [Countdown(title: "Synthetic deadline", target: Self.epoch)]
        legacy.timer.start(settings: legacy.settings, at: at(10))
        let snapshotBytes = try JSONEncoder().encode(legacy)
        let outboxBytes = Data(#"[{"synthetic":"pending operation"}]"#.utf8)
        try withRawDatabase(store.url) { database in
            try exec(database, """
                CREATE TABLE productivity_snapshot (id INTEGER PRIMARY KEY CHECK (id = 1), payload BLOB NOT NULL);
                CREATE TABLE google_outbox (id INTEGER PRIMARY KEY CHECK (id = 1), payload BLOB NOT NULL);
                PRAGMA user_version = 2;
                """)
            try insertBlob(database, table: "productivity_snapshot", snapshotBytes)
            try insertBlob(database, table: "google_outbox", outboxBytes)
        }

        #expect(try store.load() == legacy)
        var version = 0, objects = 0
        var storedSnapshot = Data(), storedOutbox = Data()
        try withRawDatabase(store.url) { database in
            version = try integer(database, "PRAGMA user_version")
            storedSnapshot = try blob(database, "SELECT payload FROM productivity_snapshot WHERE id = 1")
            storedOutbox = try blob(database, "SELECT payload FROM google_outbox WHERE id = 1")
            objects = try integer(database, "SELECT count(*) FROM sqlite_master WHERE name IN "
                + "('focus_intervals', 'focus_intervals_by_end', 'focus_intervals_by_task')")
        }
        #expect(version == Int(LocalProductivityStore.schemaVersion))
        #expect(storedSnapshot == snapshotBytes)
        #expect(storedOutbox == outboxBytes)
        #expect(objects == 3)
        #expect(try store.focusHistoryCount() == 0)
        // Reopening an already-migrated store is a no-op.
        #expect(try LocalProductivityStore(url: store.url).load() == legacy)
    }

    @Test func newerSchemaFailsClosedWithoutWriting() throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let newer = LocalProductivityStore.schemaVersion + 1
        try withRawDatabase(store.url) { try exec($0, "PRAGMA user_version = \(newer)") }
        #expect(throws: LocalProductivityStore.Failure.unsupportedSchema(newer)) { try store.load() }
        var objects = -1, version = 0
        try withRawDatabase(store.url) { database in
            objects = try integer(database, "SELECT count(*) FROM sqlite_master")
            version = try integer(database, "PRAGMA user_version")
        }
        #expect(objects == 0)
        #expect(version == Int(newer))
    }

    // MARK: Recording

    @Test func pausedTimeIsExcludedFromManualFinish() throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = ProductivitySnapshot(settings: FocusSettings(focusMinutes: 25))
        try commit(store, &state, at: at(100)) { $0.timer.start(settings: $0.settings, at: $1) }
        try commit(store, &state, at: at(130)) { $0.timer.pause(at: $1) }
        try commit(store, &state, at: at(900)) { $0.timer.resume(at: $1) }
        let finished = try commit(store, &state, at: at(920)) { $0.timer.finish(at: $1) }

        let entry = try #require(try everything(store).first)
        #expect(try everything(store).count == 1)
        #expect(finished == [entry])
        #expect(entry.reason == .manual)
        #expect(abs(entry.activeSeconds - 50) < 0.001)
        #expect(entry.plannedSeconds == 1_500)
        #expect(entry.startedAt == at(100).wallTime)
        #expect(entry.endedAt == at(920).wallTime)
        #expect(!entry.recovered)
        #expect(entry.kind == .focus && entry.mode == .focus && entry.round == 1)
    }

    @Test func skippedAndInterruptedIntervalsRecordTheirReason() throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = ProductivitySnapshot(settings: FocusSettings(focusMinutes: 2, shortBreakMinutes: 1, rounds: 2))
        state.timer.selectMode(.pomodoro, settings: state.settings)
        try store.save(state)
        try commit(store, &state, at: at(0)) { $0.timer.start(settings: $0.settings, at: $1) }
        let skippedID = state.timer.sessionID
        try commit(store, &state, at: at(10)) { $0.timer.skip(at: $1) }
        try commit(store, &state, at: at(11)) { $0.timer.advance(settings: $0.settings, at: $1) }
        let resetID = state.timer.sessionID
        try commit(store, &state, at: at(31)) { state, _ in state.timer.reset(settings: state.settings) }

        // Restarting an interval records the discarded run. The fresh interval never ran, so its reset records nothing.
        try commit(store, &state, at: at(40)) { $0.timer.start(settings: $0.settings, at: $1) }
        let restartedID = state.timer.sessionID
        try commit(store, &state, at: at(45)) { state, _ in state.timer.resetInterval() }
        try commit(store, &state, at: at(50)) { state, _ in state.timer.reset(settings: state.settings) }

        let entries = try everything(store)
        #expect(entries.map(\.reason) == [.skipped, .interrupted, .interrupted])
        #expect(entries.map(\.intervalID) == [skippedID, resetID, restartedID])
        #expect(entries.map(\.activeSeconds) == [10, 20, 5])
        #expect(entries[1].endedAt == at(31).wallTime)
        #expect(entries.allSatisfy { $0.mode == .pomodoro && $0.kind == .focus })
    }

    @Test func pomodoroAutomaticTransitionsAcrossRelaunchRecordOnce() throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        var settings = FocusSettings(focusMinutes: 1, shortBreakMinutes: 1, longBreakMinutes: 1, rounds: 2)
        settings.startsBreaksAutomatically = true
        settings.startsFocusAutomatically = true
        var state = ProductivitySnapshot(settings: settings)
        state.timer.selectMode(.pomodoro, settings: settings)
        try store.save(state)
        try commit(store, &state, at: at(0)) { $0.timer.start(settings: $0.settings, at: $1) }
        let firstID = try #require(state.timer.sessionID)

        // Relaunch after a reboot, 150 seconds of wall time later: focus and short break elapsed.
        var relaunched = try store.load()
        let recovered = try commit(store, &relaunched, at: at(3, wall: 150, boot: "boot-B"))
        #expect(recovered.map(\.kind) == [.focus, .shortBreak])
        #expect(recovered.allSatisfy { $0.reason == .elapsed && $0.recovered && $0.activeSeconds == 60 })
        #expect(recovered.map(\.endedAt) == [at(60).wallTime, at(120).wallTime])
        #expect(recovered.map(\.startedAt) == [at(0).wallTime, at(60).wallTime])
        #expect(recovered.first?.intervalID == firstID)
        #expect(relaunched.timer.interval == .focus && relaunched.timer.round == 2)

        // A second launch and a wake at the same point find nothing new to record.
        var again = try store.load()
        #expect(try commit(store, &again, at: at(4, wall: 151, boot: "boot-B")).isEmpty)
        #expect(try commit(store, &again, at: at(5, wall: 152, boot: "boot-B")).isEmpty)

        // The rest of the cycle, observed live, records through the final break and then stops.
        // Boot B's continuous clock reads wall time minus 147 seconds.
        try commit(store, &again, at: at(33, wall: 180, boot: "boot-B"))
        let live = try commit(store, &again, at: at(93, wall: 240, boot: "boot-B"))
        #expect(live.map(\.kind) == [.longBreak])
        #expect(!live[0].recovered)
        #expect(again.timer.phase == .completed)
        let all = try everything(store)
        #expect(all.map(\.kind) == [.focus, .shortBreak, .focus, .longBreak])
        #expect(all.map(\.round) == [1, 1, 2, 2])
        #expect(Set(all.map(\.intervalID)).count == 4)
    }

    @Test func repeatedRecoveryAndReplayedEntriesAreNoOps() throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = ProductivitySnapshot(settings: FocusSettings(focusMinutes: 1))
        try store.save(state)
        try commit(store, &state, at: at(0)) { $0.timer.start(settings: $0.settings, at: $1) }

        // Two processes recover the same expired timer. The stale one is rejected and records nothing.
        var first = try store.load()
        var second = try store.load()
        let recorded = try commit(store, &first, at: at(90))
        #expect(recorded.count == 1)
        #expect(throws: LocalProductivityStore.Failure.concurrentWrite) {
            try commit(store, &second, at: at(91))
        }
        #expect(try store.focusHistoryCount() == 1)

        // Retrying from fresh state finds the completed timer and derives nothing.
        var retry = try store.load()
        #expect(try commit(store, &retry, at: at(92)).isEmpty)

        // Even a replay of an identical entry keeps a single row.
        var replay = try store.load()
        replay.settings.focusMinutes = 2
        try store.save(replay, replacing: retry, history: recorded)
        #expect(try store.focusHistoryCount() == 1)
        #expect(try everything(store) == recorded)
    }

    @Test func staleWriterWithHistoryRollsBackEverything() throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = ProductivitySnapshot()
        try store.save(state)
        try commit(store, &state, at: at(0)) { $0.timer.start(settings: $0.settings, at: $1) }
        var stale = state
        var current = state
        try commit(store, &current, at: at(5)) { $0.timer.pause(at: $1) }

        #expect(throws: LocalProductivityStore.Failure.concurrentWrite) {
            try commit(store, &stale, at: at(30)) { $0.timer.finish(at: $1) }
        }
        #expect(try store.focusHistoryCount() == 0)
        #expect(try store.load() == current)
    }

    @Test func linkedTaskMetadataIsCapturedAtStartAndQueryable() throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        var settings = FocusSettings(focusMinutes: 1, shortBreakMinutes: 1, rounds: 2)
        settings.startsBreaksAutomatically = true
        var state = ProductivitySnapshot(settings: settings)
        state.timer.selectMode(.pomodoro, settings: settings)
        try store.save(state)
        try commit(store, &state, at: at(0)) {
            $0.timer.start(settings: $0.settings, at: $1, objective: "  Synthetic problem set  ",
                           linkedTask: link, linkedConnection: connection)
        }
        #expect(try LocalProductivityStore(url: store.url).load().timer.linkedConnection == connection)
        try commit(store, &state, at: at(125))

        let task = FocusHistoryTask(connection: connection, link: link)
        let linked = try store.focusHistory(for: task)
        #expect(linked.count == 1)
        #expect(linked.first?.task == task)
        #expect(linked.first?.title == "Synthetic problem set")
        // Breaks carry no task reference, and another connection's copy of the IDs does not match.
        #expect(try everything(store).map(\.kind) == [.focus, .shortBreak])
        #expect(try everything(store).last?.task == nil)
        #expect(try store.focusHistory(for: FocusHistoryTask(connection: UUID(), link: link)).isEmpty)
        #expect(try store.focusHistory(for: FocusHistoryTask(connection: nil, link: link)).isEmpty)

        // An unlinked start never keeps a connection.
        var plain = ProductivitySnapshot()
        plain.timer.start(settings: plain.settings, at: at(0), linkedConnection: connection)
        #expect(plain.timer.linkedConnection == nil)
    }

    @Test func dayRangeQueryUsesTheEndTime() throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = ProductivitySnapshot(settings: FocusSettings(focusMinutes: 1))
        try store.save(state)
        for start in [0.0, 1_000, 2_000] {
            try commit(store, &state, at: at(start)) { $0.timer.start(settings: $0.settings, at: $1) }
            try commit(store, &state, at: at(start + 70))
        }
        let window = DateInterval(start: at(500).wallTime, end: at(2_060).wallTime)
        #expect(try store.focusHistory(endingIn: window).map(\.endedAt) == [at(1_060).wallTime])
    }

    @Test func deleteAllRemovesHistoryOnly() throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = ProductivitySnapshot(settings: FocusSettings(focusMinutes: 1))
        state.countdowns = [Countdown(title: "Synthetic exam", target: Self.epoch)]
        try store.save(state)
        try commit(store, &state, at: at(0)) { $0.timer.start(settings: $0.settings, at: $1) }
        try commit(store, &state, at: at(61))
        #expect(try store.focusHistoryCount() == 1)

        try store.deleteFocusHistory()
        #expect(try store.focusHistoryCount() == 0)
        #expect(try store.load() == state)
        try commit(store, &state, at: at(100)) { $0.timer.start(settings: $0.settings, at: $1) }
        try commit(store, &state, at: at(161))
        #expect(try store.focusHistoryCount() == 1)
    }

    // MARK: Raw SQLite fixtures

    private struct SQLiteError: Error { let code: Int32 }

    private func withRawDatabase(_ url: URL, _ body: (OpaquePointer) throws -> Void) throws {
        var handle: OpaquePointer?
        let code = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        defer { sqlite3_close(handle) }
        guard code == SQLITE_OK, let handle else { throw SQLiteError(code: code) }
        try body(handle)
    }

    private func exec(_ database: OpaquePointer, _ sql: String) throws {
        let code = sqlite3_exec(database, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw SQLiteError(code: code) }
    }

    private func insertBlob(_ database: OpaquePointer, table: String, _ data: Data) throws {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, "INSERT INTO \(table) (id, payload) VALUES (1, ?)", -1, &statement, nil) == SQLITE_OK
        else { throw SQLiteError(code: sqlite3_errcode(database)) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        _ = data.withUnsafeBytes { sqlite3_bind_blob64(statement, 1, $0.baseAddress, UInt64($0.count), transient) }
        let code = sqlite3_step(statement)
        guard code == SQLITE_DONE else { throw SQLiteError(code: code) }
    }

    private func integer(_ database: OpaquePointer, _ sql: String) throws -> Int {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, sqlite3_step(statement) == SQLITE_ROW
        else { throw SQLiteError(code: sqlite3_errcode(database)) }
        return Int(sqlite3_column_int64(statement, 0))
    }

    private func blob(_ database: OpaquePointer, _ sql: String) throws -> Data {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, sqlite3_step(statement) == SQLITE_ROW,
              let pointer = sqlite3_column_blob(statement, 0)
        else { throw SQLiteError(code: sqlite3_errcode(database)) }
        return Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, 0)))
    }
}
