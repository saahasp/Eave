import CSQLite
import Foundation
import EaveDomain

/// Items with recorded focus, for "No focus logged yet" (ADR 0010).
public struct FocusLoggedItems: Equatable, Sendable {
    public var canvas: Set<CanvasPreferences.DoneMark> = []
    public var tasks: Set<FocusHistoryTask> = []

    public init() {}

    /// Whether a task has logged focus. Rows recorded without a connection match by link alone, the same rule as
    /// Today's estimates (ADR 0014).
    public func containsTask(connection: UUID?, link: FocusTaskLink) -> Bool {
        tasks.contains(FocusHistoryTask(connection: connection, link: link))
            || tasks.contains(FocusHistoryTask(connection: nil, link: link))
    }

    /// Add newly recorded intervals without re-reading history. Only focus with active time counts.
    public mutating func record(_ entries: [FocusHistoryEntry]) {
        for entry in entries where entry.kind == .focus && entry.activeSeconds > 0 {
            if let task = entry.task { tasks.insert(task) }
            if let canvas = entry.canvas { self.canvas.insert(.init(connection: canvas.connection, uid: canvas.uid)) }
        }
    }
}

/// One nudge's bookkeeping. References are local identifiers only and never appear in notification content.
public struct NudgeLogEntry: Equatable, Sendable {
    public enum State: String, Sendable { case scheduled, delivered, cancelled }

    public let identifier: String
    public let kind: PlannedNudge.Kind
    public let fireDate: Date
    public var state: State
    public var deliveredAt: Date?
    public let references: [NudgeReference]
    /// For a heads-up covered by a coalesced notification, that notification's identifier.
    public let group: String?

    public init(identifier: String, kind: PlannedNudge.Kind, fireDate: Date, state: State, deliveredAt: Date? = nil,
                references: [NudgeReference], group: String? = nil) {
        self.identifier = identifier
        self.kind = kind
        self.fireDate = fireDate
        self.state = state
        self.deliveredAt = deliveredAt
        self.references = references
        self.group = group
    }
}

public struct LocalProductivityStore: Sendable {
    public enum Failure: Error, Equatable {
        case database(operation: String, code: Int32)
        case unsupportedSchema(Int32)
        case invalidPayload
        case concurrentWrite
    }

    public static let schemaVersion: Int32 = 5

    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public static func defaultURL() throws -> URL {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true)
        return AppDataFolder.url(in: directory).appendingPathComponent("local.sqlite3")
    }

    public func load() throws -> ProductivitySnapshot {
        try withDatabase { database in
            try readSnapshot(in: database) ?? ProductivitySnapshot()
        }
    }

    /// Compare against the caller's last committed state when supplied. Updates are atomic across the timer,
    /// countdowns, settings and any focus history the transition finished, so a failed operation can be
    /// retried without a partial local change. A history entry whose interval is already recorded is ignored.
    public func save(_ snapshot: ProductivitySnapshot, replacing previous: ProductivitySnapshot? = nil,
                     history: [FocusHistoryEntry] = []) throws {
        try snapshot.validate()
        let payload = try JSONEncoder().encode(snapshot)
        try withDatabase { database in
            try transaction(in: database) {
                let stored = try readSnapshot(in: database)
                if let previous, previous != (stored ?? ProductivitySnapshot()) {
                    throw Failure.concurrentWrite
                }
                let sql = """
                    INSERT INTO productivity_snapshot (id, payload) VALUES (1, ?)
                    ON CONFLICT (id) DO UPDATE SET payload = excluded.payload
                    """
                try withStatement(sql, in: database) { statement in
                    let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                    let code = payload.withUnsafeBytes { buffer in
                        sqlite3_bind_blob64(statement, 1, buffer.baseAddress, UInt64(buffer.count), copy)
                    }
                    try check(code, expected: SQLITE_OK, operation: "bind snapshot")
                    try check(sqlite3_step(statement), expected: SQLITE_DONE, operation: "write snapshot")
                }
                try insertHistory(history, in: database)
            }
        }
    }

    // MARK: Focus history (ADR 0007)

    /// Intervals that ended within `range`, oldest first.
    public func focusHistory(endingIn range: DateInterval) throws -> [FocusHistoryEntry] {
        try withDatabase { database in
            try readHistory("""
                SELECT \(Self.historyColumns) FROM focus_intervals
                WHERE ended_at >= ? AND ended_at < ? ORDER BY ended_at, interval_id
                """, in: database) { statement in
                try bind(range.start.timeIntervalSince1970, at: 1, in: statement)
                try bind(range.end.timeIntervalSince1970, at: 2, in: statement)
            }
        }
    }

    /// Focus intervals linked to `task`, oldest first. Breaks carry no task reference.
    public func focusHistory(for task: FocusHistoryTask) throws -> [FocusHistoryEntry] {
        try withDatabase { database in
            try readHistory("""
                SELECT \(Self.historyColumns) FROM focus_intervals
                WHERE task_connection IS ? AND task_list = ? AND task_id = ? ORDER BY ended_at, interval_id
                """, in: database) { statement in
                try bind(task.connection?.uuidString, at: 1, in: statement)
                try bind(task.link.listID, at: 2, in: statement)
                try bind(task.link.taskID, at: 3, in: statement)
            }
        }
    }

    /// Focus intervals linked to a Canvas item with this course code, oldest first.
    public func focusHistory(courseCode: String) throws -> [FocusHistoryEntry] {
        try withDatabase { database in
            try readHistory("""
                SELECT \(Self.historyColumns) FROM focus_intervals
                WHERE course_code = ? ORDER BY ended_at, interval_id
                """, in: database) { statement in
                try bind(courseCode, at: 1, in: statement)
            }
        }
    }

    /// Focus intervals linked to a Canvas item in this course, oldest first (ADR 0010).
    public func focusHistory(courseID: String) throws -> [FocusHistoryEntry] {
        try withDatabase { database in
            try readHistory("""
                SELECT \(Self.historyColumns) FROM focus_intervals
                WHERE canvas_course_id = ? ORDER BY ended_at, interval_id
                """, in: database) { statement in
                try bind(courseID, at: 1, in: statement)
            }
        }
    }

    /// Items with any recorded focus interval, in one read: Canvas items by connection and UID, Google tasks by
    /// connection, list and task (ADR 0010).
    public func focusLogged() throws -> FocusLoggedItems {
        try withDatabase { database in
            var logged = FocusLoggedItems()
            try withStatement("""
                SELECT DISTINCT canvas_connection, canvas_uid FROM focus_intervals
                WHERE kind = 'focus' AND active_seconds > 0 AND canvas_uid IS NOT NULL AND canvas_connection IS NOT NULL
                """, in: database) { statement in
                while true {
                    let result = sqlite3_step(statement)
                    if result == SQLITE_DONE { return }
                    try check(result, expected: SQLITE_ROW, operation: "read focus-logged Canvas items")
                    guard let connection = sqlite3_column_text(statement, 0).flatMap({ UUID(uuidString: String(cString: $0)) }),
                          let uid = sqlite3_column_text(statement, 1).map({ String(cString: $0) }) else { continue }
                    logged.canvas.insert(CanvasPreferences.DoneMark(connection: connection, uid: uid))
                }
            }
            try withStatement("""
                SELECT DISTINCT task_connection, task_list, task_id FROM focus_intervals
                WHERE kind = 'focus' AND active_seconds > 0 AND task_id IS NOT NULL
                """, in: database) { statement in
                while true {
                    let result = sqlite3_step(statement)
                    if result == SQLITE_DONE { return }
                    try check(result, expected: SQLITE_ROW, operation: "read focus-logged tasks")
                    guard let list = sqlite3_column_text(statement, 1).map({ String(cString: $0) }),
                          let task = sqlite3_column_text(statement, 2).map({ String(cString: $0) }) else { continue }
                    let connection = sqlite3_column_text(statement, 0).flatMap { UUID(uuidString: String(cString: $0)) }
                    logged.tasks.insert(FocusHistoryTask(connection: connection, link: FocusTaskLink(listID: list, taskID: task)))
                }
            }
            return logged
        }
    }

    /// Whether any focus has been recorded for one Canvas item.
    public func hasFocus(canvas connection: UUID, uid: String) throws -> Bool {
        try withDatabase { database in
            try withStatement("""
                SELECT EXISTS (SELECT 1 FROM focus_intervals WHERE kind = 'focus' AND canvas_connection = ? AND canvas_uid = ?)
                """, in: database) { statement in
                try bind(connection.uuidString, at: 1, in: statement)
                try bind(uid, at: 2, in: statement)
                try check(sqlite3_step(statement), expected: SQLITE_ROW, operation: "read focus-logged Canvas item")
                return sqlite3_column_int64(statement, 0) != 0
            }
        }
    }

    /// Fill a null course ID on this connection's Canvas-linked rows from a feed's code-to-ID mapping. Codes that
    /// map to more than one ID are skipped. Returns the number of rows updated (ADR 0010).
    @discardableResult
    public func backfillCourseIDs(connection: UUID, mapping: [String: Set<String>]) throws -> Int {
        let unambiguous = mapping.compactMapValues { $0.count == 1 ? $0.first : nil }
        guard !unambiguous.isEmpty else { return 0 }
        return try withDatabase { database in
            var updated = 0
            try transaction(in: database) {
                try withStatement("""
                    UPDATE focus_intervals SET canvas_course_id = ?
                    WHERE canvas_course_id IS NULL AND canvas_connection = ? AND course_code = ?
                    """, in: database) { statement in
                    for (code, id) in unambiguous.sorted(by: { $0.key < $1.key }) {
                        try check(sqlite3_reset(statement), expected: SQLITE_OK, operation: "reset course ID backfill")
                        try bind(id, at: 1, in: statement)
                        try bind(connection.uuidString, at: 2, in: statement)
                        try bind(code, at: 3, in: statement)
                        try check(sqlite3_step(statement), expected: SQLITE_DONE, operation: "backfill course ID")
                        updated += Int(sqlite3_changes(database))
                    }
                }
            }
            return updated
        }
    }

    // MARK: Nudge log (ADR 0010)

    public func nudgeLog() throws -> [NudgeLogEntry] {
        try withDatabase { database in
            try withStatement("""
                SELECT identifier, kind, fire_at, state, delivered_at, refs, group_id FROM nudge_log ORDER BY fire_at, identifier
                """, in: database) { statement in
                var entries: [NudgeLogEntry] = []
                while true {
                    let result = sqlite3_step(statement)
                    if result == SQLITE_DONE { return entries }
                    try check(result, expected: SQLITE_ROW, operation: "read nudge log")
                    guard let identifier = sqlite3_column_text(statement, 0).map({ String(cString: $0) }),
                          let kind = sqlite3_column_text(statement, 1).flatMap({ PlannedNudge.Kind(rawValue: String(cString: $0)) }),
                          let state = sqlite3_column_text(statement, 3).flatMap({ NudgeLogEntry.State(rawValue: String(cString: $0)) })
                    else { throw Failure.invalidPayload }
                    let delivered = sqlite3_column_type(statement, 4) == SQLITE_NULL ? nil
                        : Date(timeIntervalSince1970: sqlite3_column_double(statement, 4))
                    var references: [NudgeReference] = []
                    if let pointer = sqlite3_column_blob(statement, 5) {
                        let data = Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, 5)))
                        references = (try? JSONDecoder().decode([NudgeReference].self, from: data)) ?? []
                    }
                    entries.append(NudgeLogEntry(identifier: identifier, kind: kind,
                                                 fireDate: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
                                                 state: state, deliveredAt: delivered, references: references,
                                                 group: sqlite3_column_text(statement, 6).map { String(cString: $0) }))
                }
            }
        }
    }

    /// Insert or replace entries, and delete entries whose fire time is older than `pruneBefore`. A delivered entry
    /// is never changed back to scheduled or cancelled.
    public func updateNudgeLog(_ entries: [NudgeLogEntry], pruneBefore: Date? = nil) throws {
        try withDatabase { database in
            try transaction(in: database) {
                try withStatement("""
                    INSERT INTO nudge_log (identifier, kind, fire_at, state, delivered_at, refs, group_id)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT (identifier) DO UPDATE SET kind = excluded.kind, fire_at = excluded.fire_at,
                        state = excluded.state, delivered_at = excluded.delivered_at, refs = excluded.refs,
                        group_id = excluded.group_id
                    WHERE nudge_log.state != 'delivered'
                    """, in: database) { statement in
                    for entry in entries {
                        try check(sqlite3_reset(statement), expected: SQLITE_OK, operation: "reset nudge log write")
                        try bind(entry.identifier, at: 1, in: statement)
                        try bind(entry.kind.rawValue, at: 2, in: statement)
                        try bind(entry.fireDate.timeIntervalSince1970, at: 3, in: statement)
                        try bind(entry.state.rawValue, at: 4, in: statement)
                        try bind(entry.deliveredAt?.timeIntervalSince1970, at: 5, in: statement)
                        let refs = try JSONEncoder().encode(entry.references)
                        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                        let code = refs.withUnsafeBytes { sqlite3_bind_blob64(statement, 6, $0.baseAddress, UInt64($0.count), copy) }
                        try check(code, expected: SQLITE_OK, operation: "bind nudge references")
                        try bind(entry.group, at: 7, in: statement)
                        try check(sqlite3_step(statement), expected: SQLITE_DONE, operation: "write nudge log")
                    }
                }
                if let pruneBefore {
                    try withStatement("DELETE FROM nudge_log WHERE fire_at < ?", in: database) { statement in
                        try bind(pruneBefore.timeIntervalSince1970, at: 1, in: statement)
                        try check(sqlite3_step(statement), expected: SQLITE_DONE, operation: "prune nudge log")
                    }
                }
            }
        }
    }

    public func focusHistoryCount() throws -> Int {
        try withDatabase { database in
            try withStatement("SELECT count(*) FROM focus_intervals", in: database) { statement in
                try check(sqlite3_step(statement), expected: SQLITE_ROW, operation: "count focus history")
                return Int(sqlite3_column_int64(statement, 0))
            }
        }
    }

    /// Remove every recorded interval. The timer, settings, plans and Google outbox are untouched.
    public func deleteFocusHistory() throws {
        try withDatabase { database in
            try transaction(in: database) {
                try execute("DELETE FROM focus_intervals", in: database, operation: "delete focus history")
            }
        }
    }

    private static let historyColumns = """
        interval_id, mode, kind, reason, round, started_at, ended_at, planned_seconds, active_seconds, recovered,
        task_connection, task_list, task_id, title, canvas_connection, canvas_uid, course_code, canvas_course_id
        """

    private func insertHistory(_ entries: [FocusHistoryEntry], in database: OpaquePointer) throws {
        guard !entries.isEmpty else { return }
        try withStatement("""
            INSERT OR IGNORE INTO focus_intervals (\(Self.historyColumns))
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, in: database) { statement in
            for entry in entries {
                try check(sqlite3_reset(statement), expected: SQLITE_OK, operation: "reset focus history insert")
                try bind(entry.intervalID.uuidString, at: 1, in: statement)
                try bind(entry.mode.rawValue, at: 2, in: statement)
                try bind(entry.kind.rawValue, at: 3, in: statement)
                try bind(entry.reason.rawValue, at: 4, in: statement)
                try check(sqlite3_bind_int64(statement, 5, Int64(entry.round)), expected: SQLITE_OK, operation: "bind round")
                try bind(entry.startedAt?.timeIntervalSince1970, at: 6, in: statement)
                try bind(entry.endedAt.timeIntervalSince1970, at: 7, in: statement)
                try bind(entry.plannedSeconds, at: 8, in: statement)
                try bind(entry.activeSeconds, at: 9, in: statement)
                try check(sqlite3_bind_int64(statement, 10, entry.recovered ? 1 : 0), expected: SQLITE_OK, operation: "bind recovered")
                try bind(entry.task?.connection?.uuidString, at: 11, in: statement)
                try bind(entry.task?.link.listID, at: 12, in: statement)
                try bind(entry.task?.link.taskID, at: 13, in: statement)
                try bind(entry.title, at: 14, in: statement)
                try bind(entry.canvas?.connection.uuidString, at: 15, in: statement)
                try bind(entry.canvas?.uid, at: 16, in: statement)
                try bind(entry.canvas?.courseCode, at: 17, in: statement)
                try bind(entry.canvas?.courseID, at: 18, in: statement)
                try check(sqlite3_step(statement), expected: SQLITE_DONE, operation: "write focus history")
            }
        }
    }

    private func readHistory(_ sql: String, in database: OpaquePointer,
                             bindings: (OpaquePointer) throws -> Void) throws -> [FocusHistoryEntry] {
        try withStatement(sql, in: database) { statement in
            try bindings(statement)
            var entries: [FocusHistoryEntry] = []
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { return entries }
                try check(result, expected: SQLITE_ROW, operation: "read focus history")
                func text(_ column: Int32) -> String? {
                    sqlite3_column_text(statement, column).map { String(cString: $0) }
                }
                func real(_ column: Int32) -> Double? {
                    sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : sqlite3_column_double(statement, column)
                }
                guard let id = text(0).flatMap(UUID.init(uuidString:)),
                      let mode = text(1).flatMap(FocusMode.init(rawValue:)),
                      let kind = text(2).flatMap(FocusInterval.init(rawValue:)),
                      let reason = text(3).flatMap(FocusHistoryReason.init(rawValue:)),
                      let ended = real(6), let planned = real(7), let active = real(8) else { throw Failure.invalidPayload }
                let task = text(11).flatMap { list in text(12).map { FocusTaskLink(listID: list, taskID: $0) } }
                entries.append(FocusHistoryEntry(
                    intervalID: id, mode: mode, kind: kind, reason: reason,
                    round: Int(sqlite3_column_int64(statement, 4)),
                    startedAt: real(5).map(Date.init(timeIntervalSince1970:)),
                    endedAt: Date(timeIntervalSince1970: ended), plannedSeconds: planned, activeSeconds: active,
                    recovered: sqlite3_column_int64(statement, 9) != 0,
                    task: task.map { FocusHistoryTask(connection: text(10).flatMap(UUID.init(uuidString:)), link: $0) },
                    canvas: text(14).flatMap(UUID.init(uuidString:)).flatMap { connection in
                        text(15).map { CanvasFocusLink(connection: connection, uid: $0, courseCode: text(16), courseID: text(17)) }
                    },
                    title: text(13)
                ))
            }
        }
    }

    private func bind(_ value: String?, at index: Int32, in statement: OpaquePointer) throws {
        guard let value else {
            return try check(sqlite3_bind_null(statement, index), expected: SQLITE_OK, operation: "bind null")
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        try check(sqlite3_bind_text(statement, index, value, -1, transient), expected: SQLITE_OK, operation: "bind text")
    }

    private func bind(_ value: Double?, at index: Int32, in statement: OpaquePointer) throws {
        guard let value else {
            return try check(sqlite3_bind_null(statement, index), expected: SQLITE_OK, operation: "bind null")
        }
        try check(sqlite3_bind_double(statement, index, value), expected: SQLITE_OK, operation: "bind real")
    }

    func updateGoogleOutbox(_ update: (inout [GoogleMutation]) throws -> Void) throws -> [GoogleMutation] {
        try withDatabase { database in
            var entries: [GoogleMutation] = []
            try transaction(in: database) {
                entries = try readGoogleOutbox(in: database)
                let previous = entries
                try update(&entries)
                guard entries != previous else { return }
                let payload = try JSONEncoder().encode(entries)
                try withStatement("""
                    INSERT INTO google_outbox (id, payload) VALUES (1, ?)
                    ON CONFLICT (id) DO UPDATE SET payload = excluded.payload
                    """, in: database) { statement in
                    let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                    let code = payload.withUnsafeBytes {
                        sqlite3_bind_blob64(statement, 1, $0.baseAddress, UInt64($0.count), copy)
                    }
                    try check(code, expected: SQLITE_OK, operation: "bind Google outbox")
                    try check(sqlite3_step(statement), expected: SQLITE_DONE, operation: "write Google outbox")
                }
            }
            return entries
        }
    }

    private func readGoogleOutbox(in database: OpaquePointer) throws -> [GoogleMutation] {
        try withStatement("SELECT payload FROM google_outbox WHERE id = 1", in: database) { statement in
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return [] }
            try check(result, expected: SQLITE_ROW, operation: "read Google outbox")
            guard let pointer = sqlite3_column_blob(statement, 0) else { throw Failure.invalidPayload }
            let data = Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, 0)))
            return try JSONDecoder().decode([GoogleMutation].self, from: data)
        }
    }

    private func readSnapshot(in database: OpaquePointer) throws -> ProductivitySnapshot? {
        try withStatement("SELECT payload FROM productivity_snapshot WHERE id = 1", in: database) { statement in
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return nil }
            try check(result, expected: SQLITE_ROW, operation: "read snapshot")
            guard sqlite3_column_type(statement, 0) == SQLITE_BLOB,
                  let pointer = sqlite3_column_blob(statement, 0) else { throw Failure.invalidPayload }
            let data = Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, 0)))
            do {
                let snapshot = try JSONDecoder().decode(ProductivitySnapshot.self, from: data)
                try snapshot.validate()
                return snapshot
            } catch {
                throw Failure.invalidPayload
            }
        }
    }

    private func withDatabase<Value>(_ body: (OpaquePointer) throws -> Value) throws -> Value {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        let code = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        defer { sqlite3_close(handle) }
        try check(code, expected: SQLITE_OK, operation: "open database")
        guard let handle else { throw Failure.database(operation: "open database", code: SQLITE_CANTOPEN) }
        try check(sqlite3_busy_timeout(handle, 1000), expected: SQLITE_OK, operation: "configure database")
        try migrateIfNeeded(in: handle)
        return try body(handle)
    }

    private func migrateIfNeeded(in database: OpaquePointer) throws {
        let version = try withStatement("PRAGMA user_version", in: database) { statement in
            try check(sqlite3_step(statement), expected: SQLITE_ROW, operation: "read schema version")
            return sqlite3_column_int(statement, 0)
        }
        guard (0...Self.schemaVersion).contains(version) else { throw Failure.unsupportedSchema(version) }
        guard version < Self.schemaVersion else { return }
        // Each step runs in one transaction, so an interrupted upgrade leaves the previous version intact.
        if version < 2 { try migrateToVersion2(in: database) }
        if version < 3 { try migrateToVersion3(in: database) }
        if version < 4 { try migrateToVersion4(in: database) }
        try migrateToVersion5(in: database)
    }

    private func migrateToVersion2(in database: OpaquePointer) throws {
        try transaction(in: database) {
            try execute("""
                CREATE TABLE IF NOT EXISTS productivity_snapshot (
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    payload BLOB NOT NULL
                )
                """, in: database, operation: "create snapshot table")
            try execute("""
                CREATE TABLE IF NOT EXISTS google_outbox (
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    payload BLOB NOT NULL
                )
                """, in: database, operation: "create Google outbox")
            try execute("PRAGMA user_version = 2", in: database, operation: "set schema version")
        }
    }

    /// Schema v3 adds append-only focus history beside the unchanged snapshot and outbox rows (ADR 0007).
    private func migrateToVersion3(in database: OpaquePointer) throws {
        try transaction(in: database) {
            let current = try withStatement("PRAGMA user_version", in: database) { statement in
                try check(sqlite3_step(statement), expected: SQLITE_ROW, operation: "read schema version")
                return sqlite3_column_int(statement, 0)
            }
            // Another process may have finished the upgrade while this one waited for the write lock.
            guard current == 2 else {
                guard (3...Self.schemaVersion).contains(current) else { throw Failure.unsupportedSchema(current) }
                return
            }
            try execute("""
                CREATE TABLE IF NOT EXISTS focus_intervals (
                    interval_id TEXT PRIMARY KEY NOT NULL,
                    mode TEXT NOT NULL CHECK (mode IN ('focus', 'pomodoro')),
                    kind TEXT NOT NULL CHECK (kind IN ('focus', 'shortBreak', 'longBreak')),
                    reason TEXT NOT NULL CHECK (reason IN ('elapsed', 'manual', 'skipped', 'interrupted')),
                    round INTEGER NOT NULL CHECK (round >= 1),
                    started_at REAL,
                    ended_at REAL NOT NULL,
                    planned_seconds REAL NOT NULL CHECK (planned_seconds > 0),
                    active_seconds REAL NOT NULL CHECK (active_seconds >= 0 AND active_seconds <= planned_seconds),
                    recovered INTEGER NOT NULL CHECK (recovered IN (0, 1)),
                    task_connection TEXT,
                    task_list TEXT,
                    task_id TEXT,
                    title TEXT,
                    CHECK ((task_list IS NULL) = (task_id IS NULL))
                ) WITHOUT ROWID
                """, in: database, operation: "create focus history")
            try execute("CREATE INDEX IF NOT EXISTS focus_intervals_by_end ON focus_intervals (ended_at)",
                        in: database, operation: "index focus history by day")
            try execute("""
                CREATE INDEX IF NOT EXISTS focus_intervals_by_task ON focus_intervals (task_connection, task_list, task_id, ended_at)
                WHERE task_id IS NOT NULL
                """, in: database, operation: "index focus history by task")
            try execute("PRAGMA user_version = 3", in: database, operation: "set schema version")
        }
    }

    /// Schema v4 adds nullable Canvas references to focus history. Existing rows are unchanged (ADR 0008).
    private func migrateToVersion4(in database: OpaquePointer) throws {
        try transaction(in: database) {
            let current = try withStatement("PRAGMA user_version", in: database) { statement in
                try check(sqlite3_step(statement), expected: SQLITE_ROW, operation: "read schema version")
                return sqlite3_column_int(statement, 0)
            }
            guard current == 3 else {
                guard (4...Self.schemaVersion).contains(current) else { throw Failure.unsupportedSchema(current) }
                return
            }
            let existing = try withStatement("PRAGMA table_info(focus_intervals)", in: database) { statement in
                var names: Set<String> = []
                while sqlite3_step(statement) == SQLITE_ROW {
                    if let name = sqlite3_column_text(statement, 1) { names.insert(String(cString: name)) }
                }
                return names
            }
            for column in ["canvas_connection", "canvas_uid", "course_code"] where !existing.contains(column) {
                try execute("ALTER TABLE focus_intervals ADD COLUMN \(column) TEXT", in: database,
                            operation: "add focus history column")
            }
            try execute("""
                CREATE INDEX IF NOT EXISTS focus_intervals_by_course ON focus_intervals (course_code, ended_at)
                WHERE course_code IS NOT NULL
                """, in: database, operation: "index focus history by course")
            try execute("PRAGMA user_version = 4", in: database, operation: "set schema version")
        }
    }

    /// Schema v5 adds the Canvas course ID to focus history and the nudge log (ADR 0010). Existing rows keep a
    /// null course ID until a feed refresh backfills it.
    private func migrateToVersion5(in database: OpaquePointer) throws {
        try transaction(in: database) {
            let current = try withStatement("PRAGMA user_version", in: database) { statement in
                try check(sqlite3_step(statement), expected: SQLITE_ROW, operation: "read schema version")
                return sqlite3_column_int(statement, 0)
            }
            guard current == 4 else {
                guard current == Self.schemaVersion else { throw Failure.unsupportedSchema(current) }
                return
            }
            let existing = try withStatement("PRAGMA table_info(focus_intervals)", in: database) { statement in
                var names: Set<String> = []
                while sqlite3_step(statement) == SQLITE_ROW {
                    if let name = sqlite3_column_text(statement, 1) { names.insert(String(cString: name)) }
                }
                return names
            }
            if !existing.contains("canvas_course_id") {
                try execute("ALTER TABLE focus_intervals ADD COLUMN canvas_course_id TEXT", in: database,
                            operation: "add focus history column")
            }
            try execute("""
                CREATE INDEX IF NOT EXISTS focus_intervals_by_course_id ON focus_intervals (canvas_course_id, ended_at)
                WHERE canvas_course_id IS NOT NULL
                """, in: database, operation: "index focus history by course ID")
            try execute("""
                CREATE INDEX IF NOT EXISTS focus_intervals_by_canvas_item ON focus_intervals (canvas_connection, canvas_uid)
                WHERE canvas_uid IS NOT NULL
                """, in: database, operation: "index focus history by Canvas item")
            try execute("""
                CREATE TABLE IF NOT EXISTS nudge_log (
                    identifier TEXT PRIMARY KEY NOT NULL,
                    kind TEXT NOT NULL CHECK (kind IN ('headsUp', 'finalReminder', 'morningSummary', 'studyGap')),
                    fire_at REAL NOT NULL,
                    state TEXT NOT NULL CHECK (state IN ('scheduled', 'delivered', 'cancelled')),
                    delivered_at REAL,
                    refs BLOB NOT NULL,
                    group_id TEXT
                ) WITHOUT ROWID
                """, in: database, operation: "create nudge log")
            try execute("PRAGMA user_version = 5", in: database, operation: "set schema version")
        }
    }

    private func transaction(in database: OpaquePointer, body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE", in: database, operation: "begin transaction")
        do {
            try body()
            try execute("COMMIT", in: database, operation: "commit transaction")
        } catch {
            try? execute("ROLLBACK", in: database, operation: "rollback transaction")
            throw error
        }
    }

    private func withStatement<Value>(
        _ sql: String, in database: OpaquePointer, body: (OpaquePointer) throws -> Value
    ) throws -> Value {
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(database, sql, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        try check(code, expected: SQLITE_OK, operation: "prepare statement")
        guard let statement else { throw Failure.database(operation: "prepare statement", code: SQLITE_ERROR) }
        return try body(statement)
    }

    private func execute(_ sql: String, in database: OpaquePointer, operation: String) throws {
        try check(sqlite3_exec(database, sql, nil, nil, nil), expected: SQLITE_OK, operation: operation)
    }

    private func check(_ code: Int32, expected: Int32, operation: String) throws {
        guard code == expected else { throw Failure.database(operation: operation, code: code) }
    }
}
