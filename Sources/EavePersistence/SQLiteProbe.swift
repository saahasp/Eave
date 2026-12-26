import CSQLite
import Foundation

public enum SQLiteProbe {
    public struct Failure: Error {
        public let operation: String
        public let code: Int32
    }

    public static func verify(at url: URL) throws {
        try withDatabase(at: url) { database in
            try execute("BEGIN IMMEDIATE", in: database)
            do {
                try execute("CREATE TABLE IF NOT EXISTS probe (id INTEGER PRIMARY KEY, value INTEGER NOT NULL)", in: database)
                try execute("INSERT OR REPLACE INTO probe VALUES (1, 42)", in: database)
                try execute("COMMIT", in: database)
            } catch {
                try? execute("ROLLBACK", in: database)
                throw error
            }
        }
        try withDatabase(at: url) { database in
            var statement: OpaquePointer?
            let code = sqlite3_prepare_v2(database, "SELECT value FROM probe WHERE id = 1", -1, &statement, nil)
            defer { sqlite3_finalize(statement) }
            guard code == SQLITE_OK else { throw Failure(operation: "prepare", code: code) }
            let result = sqlite3_step(statement)
            guard result == SQLITE_ROW, sqlite3_column_int(statement, 0) == 42 else {
                throw Failure(operation: "verify reopened database", code: result)
            }
        }
    }

    private static func withDatabase(at url: URL, _ body: (OpaquePointer) throws -> Void) throws {
        var handle: OpaquePointer?
        let code = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        defer { sqlite3_close(handle) }
        guard code == SQLITE_OK, let handle else { throw Failure(operation: "open", code: code) }
        try body(handle)
    }

    private static func execute(_ sql: String, in database: OpaquePointer) throws {
        let code = sqlite3_exec(database, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw Failure(operation: "transaction", code: code) }
    }
}
