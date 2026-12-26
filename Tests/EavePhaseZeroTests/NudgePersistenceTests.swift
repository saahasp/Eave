import CSQLite
import Foundation
import EaveDomain
import EavePersistence
import Testing

/// Schema v5, course ID backfill, focus-logged queries and the nudge log, with synthetic rows only (ADR 0010).
struct NudgePersistenceTests {
    private let connection = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!
    private let other = UUID(uuidString: "55555555-5555-5555-5555-555555555555")!

    private func temporaryStore(_ name: String) throws -> (URL, LocalProductivityStore, () -> Void) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "eave-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "local.sqlite3")
        return (url, LocalProductivityStore(url: url), { try? FileManager.default.removeItem(at: directory) })
    }

    private func entry(_ seconds: TimeInterval, kind: FocusInterval = .focus, task: FocusHistoryTask? = nil,
                       canvas: CanvasFocusLink? = nil) -> FocusHistoryEntry {
        FocusHistoryEntry(intervalID: UUID(), mode: .focus, kind: kind, reason: .manual, round: 1,
                          startedAt: Date(timeIntervalSince1970: 1_800_000_000 + seconds),
                          endedAt: Date(timeIntervalSince1970: 1_800_000_600 + seconds), plannedSeconds: 1500,
                          activeSeconds: 600, recovered: false, task: task, canvas: canvas, title: "Synthetic")
    }

    private static let versionFour = """
        CREATE TABLE productivity_snapshot (id INTEGER PRIMARY KEY CHECK (id = 1), payload BLOB NOT NULL);
        CREATE TABLE google_outbox (id INTEGER PRIMARY KEY CHECK (id = 1), payload BLOB NOT NULL);
        CREATE TABLE focus_intervals (
            interval_id TEXT PRIMARY KEY NOT NULL, mode TEXT NOT NULL, kind TEXT NOT NULL, reason TEXT NOT NULL,
            round INTEGER NOT NULL, started_at REAL, ended_at REAL NOT NULL, planned_seconds REAL NOT NULL,
            active_seconds REAL NOT NULL, recovered INTEGER NOT NULL, task_connection TEXT, task_list TEXT,
            task_id TEXT, title TEXT, canvas_connection TEXT, canvas_uid TEXT, course_code TEXT) WITHOUT ROWID;
        CREATE INDEX focus_intervals_by_course ON focus_intervals (course_code, ended_at) WHERE course_code IS NOT NULL;
        INSERT INTO focus_intervals VALUES ('66666666-6666-6666-6666-666666666666', 'focus', 'focus', 'manual', 1,
            1800000000, 1800000600, 1500, 600, 0, NULL, NULL, NULL, 'Synthetic Canvas focus',
            '44444444-4444-4444-4444-444444444444', 'event-assignment-101', 'SYN-101');
        INSERT INTO google_outbox VALUES (1, X'5B5D');
        """

    // MARK: Schema v5

    @Test func versionFourDatabaseMigratesToFiveWithRowsUnchanged() throws {
        let (url, store, cleanup) = try temporaryStore("v5")
        defer { cleanup() }
        try sqlite(url) { try exec($0, Self.versionFour + "PRAGMA user_version = 4;") }

        let rows = try store.focusHistory(endingIn: DateInterval(start: .distantPast, end: .distantFuture))
        #expect(rows.count == 1)
        #expect(rows.first?.canvas == CanvasFocusLink(connection: connection, uid: "event-assignment-101", courseCode: "SYN-101"))
        #expect(rows.first?.canvas?.courseID == nil)
        var version = 0, column = 0, indexes = 0, log = 0
        try sqlite(url) { database in
            version = try integer(database, "PRAGMA user_version")
            column = try integer(database, "SELECT count(*) FROM pragma_table_info('focus_intervals') WHERE name = 'canvas_course_id'")
            indexes = try integer(database, "SELECT count(*) FROM sqlite_master WHERE name IN "
                + "('focus_intervals_by_course_id', 'focus_intervals_by_canvas_item')")
            log = try integer(database, "SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = 'nudge_log'")
        }
        #expect(version == 5 && column == 1 && indexes == 2 && log == 1)
        // Reopening is a no-op.
        #expect(try LocalProductivityStore(url: url).focusHistoryCount() == 1)
        #expect(try store.nudgeLog().isEmpty)
    }

    @Test func versionFiveMigrationIsIdempotentWithAPartialColumn() throws {
        let (url, store, cleanup) = try temporaryStore("v5-partial")
        defer { cleanup() }
        // A column already present (for example from an interrupted manual repair) is reused, not re-added.
        try sqlite(url) {
            try exec($0, Self.versionFour + "ALTER TABLE focus_intervals ADD COLUMN canvas_course_id TEXT; PRAGMA user_version = 4;")
        }
        #expect(try store.focusHistoryCount() == 1)
        var version = 0
        try sqlite(url) { version = try integer($0, "PRAGMA user_version") }
        #expect(version == 5)
    }

    @Test func newerSchemaFailsClosed() throws {
        let (url, store, cleanup) = try temporaryStore("v6")
        defer { cleanup() }
        try sqlite(url) { try exec($0, Self.versionFour + "PRAGMA user_version = 6;") }
        #expect(throws: LocalProductivityStore.Failure.unsupportedSchema(6)) { try store.load() }
        var column = 0
        try sqlite(url) {
            column = try integer($0, "SELECT count(*) FROM pragma_table_info('focus_intervals') WHERE name = 'canvas_course_id'")
        }
        #expect(column == 0)
    }

    @Test func freshDatabaseStoresTheCourseID() throws {
        let (_, store, cleanup) = try temporaryStore("course-id")
        defer { cleanup() }
        let link = CanvasFocusLink(connection: connection, uid: "event-assignment-7", courseCode: "SYN-101", courseID: "9001")
        try store.save(ProductivitySnapshot(), history: [entry(0, canvas: link)])
        #expect(try store.focusHistory(courseID: "9001").first?.canvas == link)
        #expect(try store.focusHistory(courseID: "9002").isEmpty)
    }

    // MARK: Backfill

    @Test func backfillFillsOnlyNullMatchingUnambiguousRows() throws {
        let (_, store, cleanup) = try temporaryStore("backfill")
        defer { cleanup() }
        let rows = [
            entry(0, canvas: CanvasFocusLink(connection: connection, uid: "event-assignment-1", courseCode: "SYN-101")),
            entry(1000, canvas: CanvasFocusLink(connection: connection, uid: "event-assignment-2", courseCode: "SYN-101")),
            entry(2000, canvas: CanvasFocusLink(connection: other, uid: "event-assignment-3", courseCode: "SYN-101")),
            entry(3000, canvas: CanvasFocusLink(connection: connection, uid: "event-assignment-4", courseCode: "SYN-202")),
            entry(4000, canvas: CanvasFocusLink(connection: connection, uid: "event-assignment-5", courseCode: "SYN-303",
                                                courseID: "7777")),
        ]
        try store.save(ProductivitySnapshot(), history: rows)
        let mapping: [String: Set<String>] = ["SYN-101": ["9001"], "SYN-202": ["9002", "9003"], "SYN-303": ["9004"]]
        #expect(try store.backfillCourseIDs(connection: connection, mapping: mapping) == 2)
        #expect(try store.focusHistory(courseID: "9001").map(\.canvas?.uid) == ["event-assignment-1", "event-assignment-2"])
        // Another connection, an ambiguous code and an existing ID are untouched.
        #expect(try store.focusHistory(courseID: "9002").isEmpty && store.focusHistory(courseID: "9003").isEmpty)
        #expect(try store.focusHistory(courseID: "7777").count == 1 && store.focusHistory(courseID: "9004").isEmpty)
        #expect(try store.backfillCourseIDs(connection: connection, mapping: mapping) == 0)
    }

    // MARK: Focus logged

    @Test func focusLoggedListsLinkedFocusButNotBreaks() throws {
        let (_, store, cleanup) = try temporaryStore("logged")
        defer { cleanup() }
        let task = FocusHistoryTask(connection: other, link: FocusTaskLink(listID: "synthetic-list", taskID: "synthetic-task"))
        let canvas = CanvasFocusLink(connection: connection, uid: "event-assignment-1", courseCode: "SYN-101")
        let breakOnly = CanvasFocusLink(connection: connection, uid: "event-assignment-2", courseCode: "SYN-101")
        try store.save(ProductivitySnapshot(), history: [entry(0, task: task), entry(1000, canvas: canvas),
                                                         entry(2000, kind: .shortBreak, canvas: breakOnly)])
        let logged = try store.focusLogged()
        #expect(logged.tasks == [task])
        #expect(logged.canvas == [CanvasPreferences.DoneMark(connection: connection, uid: "event-assignment-1")])
        #expect(try store.hasFocus(canvas: connection, uid: "event-assignment-1"))
        #expect(try !store.hasFocus(canvas: connection, uid: "event-assignment-2"))
        #expect(try !store.hasFocus(canvas: other, uid: "event-assignment-1"))
    }

    @Test func focusLoggedMatchesLooseTasksAndRecordsIncrementally() throws {
        let link = FocusTaskLink(listID: "synthetic-list", taskID: "synthetic-task")
        var logged = FocusLoggedItems()
        logged.tasks = [FocusHistoryTask(connection: nil, link: link)]
        #expect(logged.containsTask(connection: connection, link: link))
        #expect(!logged.containsTask(connection: connection, link: FocusTaskLink(listID: "synthetic-list", taskID: "other")))
        var recorded = FocusLoggedItems()
        let canvas = CanvasFocusLink(connection: connection, uid: "event-assignment-9", courseCode: "SYN-101")
        recorded.record([entry(0, kind: .shortBreak, canvas: canvas)])
        #expect(recorded.canvas.isEmpty)
        recorded.record([entry(0, canvas: canvas), entry(10, task: FocusHistoryTask(connection: other, link: link))])
        #expect(recorded.canvas == [CanvasPreferences.DoneMark(connection: connection, uid: "event-assignment-9")])
        #expect(recorded.containsTask(connection: other, link: link))
    }

    // MARK: Nudge log

    @Test func nudgeLogKeepsDeliveriesAndPrunes() throws {
        let (_, store, cleanup) = try temporaryStore("nudge-log")
        defer { cleanup() }
        let reference = NudgeReference(source: .canvas, connection: connection.uuidString, itemID: "event-assignment-1")
        let fire = Date(timeIntervalSince1970: 1_800_000_000)
        let scheduled = NudgeLogEntry(identifier: "eave.nudge.headsUp.aaaa", kind: .headsUp, fireDate: fire,
                                      state: .scheduled, references: [reference])
        let old = NudgeLogEntry(identifier: "eave.nudge.morningSummary.bbbb", kind: .morningSummary,
                                fireDate: fire.addingTimeInterval(-20 * 86_400), state: .delivered,
                                deliveredAt: fire.addingTimeInterval(-20 * 86_400), references: [])
        let member = NudgeLogEntry(identifier: "eave.nudge.headsUp.cccc", kind: .headsUp, fireDate: fire.addingTimeInterval(60),
                                   state: .scheduled, references: [], group: "eave.nudge.headsUp.group")
        try store.updateNudgeLog([scheduled, old, member])
        #expect(try store.nudgeLog() == [old, scheduled, member])
        try store.updateNudgeLog([], pruneBefore: fire.addingTimeInterval(120))
        #expect(try store.nudgeLog().isEmpty)
        try store.updateNudgeLog([scheduled, old])
        #expect(try store.nudgeLog() == [old, scheduled])

        var delivered = scheduled
        delivered.state = .delivered
        delivered.deliveredAt = fire
        try store.updateNudgeLog([delivered], pruneBefore: fire.addingTimeInterval(-14 * 86_400))
        #expect(try store.nudgeLog() == [delivered])

        // A delivered identity never goes back to scheduled or cancelled.
        var cancelled = scheduled
        cancelled.state = .cancelled
        try store.updateNudgeLog([cancelled])
        #expect(try store.nudgeLog() == [delivered])
    }

    // MARK: Fixtures

    private struct SQLiteError: Error { let code: Int32 }

    private func sqlite(_ url: URL, _ body: (OpaquePointer) throws -> Void) throws {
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

    private func integer(_ database: OpaquePointer, _ sql: String) throws -> Int {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, sqlite3_step(statement) == SQLITE_ROW
        else { throw SQLiteError(code: sqlite3_errcode(database)) }
        return Int(sqlite3_column_int64(statement, 0))
    }
}
