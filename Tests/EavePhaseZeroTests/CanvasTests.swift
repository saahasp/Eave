import CSQLite
import Foundation
import EaveDomain
import EavePersistence
import EaveSync
import Testing

/// Canvas feed coverage with synthetic hosts, tokens, courses and titles only (ADR 0008).
struct CanvasTests {
    private static let token = "user_SyntheticToken0123456789abcdefABCDEF"
    private static let address = "https://canvas.example.edu/feeds/calendars/\(token).ics"
    private let eastern = TimeZone(identifier: "America/New_York")!
    private let connection = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
    private let epoch = Date(timeIntervalSince1970: 1_800_000_000)

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = eastern
        return calendar
    }

    private func local(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: .init(year: 2027, month: month, day: day, hour: hour, minute: minute))!
    }

    private func feed() throws -> CanvasFeedURL { try CanvasFeedURL(Self.address) }

    private func ics(_ events: [(uid: String, summary: String, start: String)]) -> Data {
        let body = events.map { "BEGIN:VEVENT\r\nUID:\($0.uid)\r\nSUMMARY:\($0.summary)\r\n\($0.start)\r\n"
            + "URL;VALUE=URI:https://canvas.example.edu/calendar?include_contexts=course_1#assignment_1\r\nEND:VEVENT" }
        return Data((["BEGIN:VCALENDAR", "VERSION:2.0"] + body + ["END:VCALENDAR"]).joined(separator: "\r\n").utf8)
    }

    private var sampleFeed: Data {
        ics([
            ("event-assignment-101", "Problem Set 1 [SYN-101]", "DTSTART;VALUE=DATE-TIME:20270116T045900Z"),
            ("event-sub-assignment-102", "Discussion reply [SYN-202]", "DTSTART;VALUE=DATE:20270118"),
            ("event-calendar-event-103", "Lecture [SYN-101]", "DTSTART:20270115T150000Z"),
            ("event-appointment-group-104", "Office hours slot", "DTSTART:20270115T160000Z"),
            ("event-assignment-105", "Personal deadline", "DTSTART:20270120T170000Z"),
        ])
    }

    private func client(_ responses: [Result<CanvasFeedClient.Response, CanvasFeedClient.TransportFailure>],
                        requests: Requests = Requests()) -> CanvasFeedClient {
        let queue = Responses(responses)
        return CanvasFeedClient { request throws(CanvasFeedClient.TransportFailure) in
            requests.append(request)
            return try queue.next().get()
        }
    }

    // MARK: Feed URL and redaction

    @Test func feedURLValidationAcceptsOnlyHTTPSCanvasFeeds() throws {
        let valid = try feed()
        #expect(valid.host == "canvas.example.edu")
        #expect(try CanvasFeedURL("  webcal://Canvas.Example.edu/feeds/calendars/\(Self.token).ics \n").host == "canvas.example.edu")
        #expect(try CanvasFeedURL("webcal://canvas.example.edu/feeds/calendars/\(Self.token).ics").requestURL.scheme == "https")
        #expect(throws: CanvasFeedURL.Problem.empty) { try CanvasFeedURL("   ") }
        #expect(throws: CanvasFeedURL.Problem.notHTTPS) { try CanvasFeedURL("http://canvas.example.edu/feeds/calendars/\(Self.token).ics") }
        #expect(throws: CanvasFeedURL.Problem.notHTTPS) { try CanvasFeedURL("ftp://canvas.example.edu/feeds/calendars/\(Self.token).ics") }
        #expect(throws: CanvasFeedURL.Problem.invalidHost) { try CanvasFeedURL("https://localhost/feeds/calendars/\(Self.token).ics") }
        #expect(throws: CanvasFeedURL.Problem.invalidHost) { try CanvasFeedURL("https://me:pw@canvas.example.edu/feeds/calendars/\(Self.token).ics") }
        #expect(throws: CanvasFeedURL.Problem.invalidHost) { try CanvasFeedURL("https://canvas.example.edu:8443/feeds/calendars/\(Self.token).ics") }
        #expect(throws: CanvasFeedURL.Problem.notCanvasFeed) { try CanvasFeedURL("https://canvas.example.edu/calendar") }
        #expect(throws: CanvasFeedURL.Problem.notCanvasFeed) { try CanvasFeedURL("https://canvas.example.edu/feeds/calendars/.ics") }
        #expect(throws: CanvasFeedURL.Problem.notCanvasFeed) { try CanvasFeedURL("https://canvas.example.edu/feeds/calendars/../x.ics") }
    }

    @Test func redactionKeepsTheAddressOutOfTextAndLogs() throws {
        let feed = try feed()
        var dumped = ""
        dump(feed, to: &dumped)
        let renderings = [
            String(describing: feed), String(reflecting: feed), "\(feed)", dumped,
            String(describing: Mirror(reflecting: feed).children.map { "\($0.label ?? ""): \($0.value)" }),
        ]
        for text in renderings {
            #expect(!text.contains(Self.token))
            #expect(!text.contains("/feeds/calendars"))
            #expect(text.contains("canvas.example.edu"))
        }
        let failures: [CanvasFeedClient.Failure] = [.offline, .invalidFeed(status: 404), .malformed, .tooLarge,
                                                    .server(status: 503), .network]
        for failure in failures {
            for text in [failure.message, String(describing: failure), String(reflecting: failure)] {
                #expect(!text.contains(Self.token) && !text.contains("example.edu"))
            }
        }
        let leaked = "Request to \(Self.address) failed; retry webcal://canvas.example.edu/feeds/calendars/\(Self.token).ics or \(Self.token)"
        let redacted = CanvasRedaction.redact(leaked, feed: feed)
        #expect(!redacted.contains(Self.token) && !redacted.contains("/feeds/calendars"))
        #expect(redacted.contains("[redacted]"))
        let unbound = CanvasRedaction.redact("see https://other.example.org/feeds/calendars/user_AnotherSynthetic987654.ics")
        #expect(!unbound.contains("AnotherSynthetic987654"))
    }

    // MARK: Classification

    @Test func classificationAndCourseCodes() throws {
        #expect(CanvasClassifier.kind(of: "event-assignment-123") == .assignment)
        #expect(CanvasClassifier.kind(of: "event-sub-assignment-123") == .assignment)
        #expect(CanvasClassifier.kind(of: "event-calendar-event-123") == .event)
        #expect(CanvasClassifier.kind(of: "event-appointment-group-123") == nil)
        #expect(CanvasClassifier.kind(of: "event-assignment-12a") == nil)
        #expect(CanvasClassifier.kind(of: "assignment-123") == nil)

        #expect(CanvasClassifier.split("Problem Set 1 [SYN-101]") == ("Problem Set 1", "SYN-101"))
        #expect(CanvasClassifier.split("Lab [part 2] (Section B) [SYN-101-S27]") == ("Lab [part 2] (Section B)", "SYN-101-S27"))
        #expect(CanvasClassifier.split("Personal deadline") == ("Personal deadline", nil))
        #expect(CanvasClassifier.split("[SYN-101]") == ("[SYN-101]", nil))

        let document = try ICalendarParser.parse(sampleFeed, floatingZone: eastern)
        let snapshot = CanvasClassifier.snapshot(from: document, host: "canvas.example.edu", fetchedAt: epoch)
        #expect(snapshot.items.map(\.uid) == ["event-assignment-101", "event-sub-assignment-102",
                                              "event-calendar-event-103", "event-assignment-105"])
        #expect(snapshot.assignments.count == 3)
        #expect(snapshot.courseCodes == ["SYN-101", "SYN-202"])
        let first = try #require(snapshot.items.first)
        #expect(first.title == "Problem Set 1 [SYN-101]")
        #expect(first.displayTitle == "Problem Set 1")
        #expect(first.deadline == .instant(local(1, 15, 23, 59)))
        #expect(first.link?.host == "canvas.example.edu")
        #expect(snapshot.items[1].deadline == .day(GoogleDay("2027-01-18")!))
    }

    // MARK: Cache

    @Test func cacheRoundTripsAndIsBoundToTheConnection() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "eave-canvas-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = CanvasCache(directory: directory)
        let document = try ICalendarParser.parse(sampleFeed, floatingZone: eastern)
        let snapshot = CanvasClassifier.snapshot(from: document, host: "canvas.example.edu", fetchedAt: epoch, etag: "\"v1\"")
        #expect(try await cache.load(connection: connection) == nil)
        try await cache.save(snapshot, connection: connection)
        #expect(try await cache.load(connection: connection) == snapshot)
        #expect(try await cache.load(connection: UUID()) == nil)
        let stored = try String(contentsOf: directory.appending(path: "feed.json"), encoding: .utf8)
        #expect(!stored.contains(Self.token) && !stored.contains("/feeds/calendars"))
        #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        try await cache.remove()
        #expect(try await cache.load(connection: connection) == nil)
        try await cache.remove()
    }

    // MARK: Refresh outcomes

    @Test func refreshOutcomesMapStatusesAndValidators() async throws {
        let feed = try feed()
        let requests = Requests()
        let fetcher = client([
            .success(.init(status: 200, data: sampleFeed, etag: "\"v1\"", lastModified: "Thu, 14 Jan 2027 00:00:00 GMT")),
            .success(.init(status: 304, data: Data())),
            .success(.init(status: 401, data: Data())),
            .success(.init(status: 404, data: Data())),
            .failure(.offline),
            .success(.init(status: 200, data: Data("not a calendar".utf8))),
            .success(.init(status: 503, data: Data())),
            .failure(.tooLarge),
        ], requests: requests)

        let first = await fetcher.fetch(feed, previous: nil, now: epoch, floatingZone: eastern)
        guard case .updated(let snapshot) = first else { Issue.record("Expected an update"); return }
        #expect(snapshot.assignments.count == 3)
        #expect(snapshot.etag == "\"v1\"")
        #expect(requests.all[0].value(forHTTPHeaderField: "If-None-Match") == nil)

        let later = epoch.addingTimeInterval(3_600)
        let second = await fetcher.fetch(feed, previous: snapshot, now: later, floatingZone: eastern)
        guard case .notModified(let confirmed) = second else { Issue.record("Expected not modified"); return }
        #expect(confirmed.items == snapshot.items && confirmed.fetchedAt == later)
        #expect(requests.all[1].value(forHTTPHeaderField: "If-None-Match") == "\"v1\"")
        #expect(requests.all[1].value(forHTTPHeaderField: "If-Modified-Since") == "Thu, 14 Jan 2027 00:00:00 GMT")
        #expect(requests.all[1].url == feed.requestURL)
        #expect(requests.all[1].httpShouldHandleCookies == false)

        #expect(await fetcher.fetch(feed, previous: snapshot, now: later, floatingZone: eastern) == .failed(.invalidFeed(status: 401)))
        #expect(await fetcher.fetch(feed, previous: snapshot, now: later, floatingZone: eastern) == .failed(.invalidFeed(status: 404)))
        #expect(await fetcher.fetch(feed, previous: snapshot, now: later, floatingZone: eastern) == .failed(.offline))
        #expect(await fetcher.fetch(feed, previous: snapshot, now: later, floatingZone: eastern) == .failed(.malformed))
        #expect(await fetcher.fetch(feed, previous: snapshot, now: later, floatingZone: eastern) == .failed(.server(status: 503)))
        #expect(await fetcher.fetch(feed, previous: snapshot, now: later, floatingZone: eastern) == .failed(.tooLarge))
    }

    @Test func failedRefreshKeepsTheLastGoodSnapshot() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "eave-canvas-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = CanvasCache(directory: directory)
        let feed = try feed()
        let fetcher = client([.success(.init(status: 200, data: sampleFeed)), .failure(.offline),
                              .success(.init(status: 404, data: Data())), .success(.init(status: 200, data: Data("BEGIN:VCALENDAR".utf8)))])
        var current: CanvasSnapshot?
        // Mirrors CanvasConnection: only a successful outcome replaces the saved projection.
        for _ in 0..<4 {
            let outcome = await fetcher.fetch(feed, previous: current, now: epoch, floatingZone: eastern)
            switch outcome {
            case .updated(let fresh), .notModified(let fresh):
                try await cache.save(fresh, connection: connection)
                current = fresh
            case .failed:
                break
            }
        }
        #expect(current?.assignments.count == 3)
        #expect(try await cache.load(connection: connection) == current)
    }

    @Test func removedAssignmentsDisappearAndTheirDoneMarksArePruned() async throws {
        let feed = try feed()
        let reduced = ics([("event-assignment-101", "Problem Set 1 [SYN-101]", "DTSTART:20270116T045900Z")])
        let fetcher = client([.success(.init(status: 200, data: sampleFeed)), .success(.init(status: 200, data: reduced))])
        guard case .updated(let first) = await fetcher.fetch(feed, previous: nil, now: epoch, floatingZone: eastern),
              case .updated(let second) = await fetcher.fetch(feed, previous: first, now: epoch, floatingZone: eastern) else {
            Issue.record("Expected two updates"); return
        }
        #expect(first.items.count == 4)
        #expect(second.items.map(\.uid) == ["event-assignment-101"])

        var preferences = CanvasPreferences()
        preferences.setDone(true, uid: "event-assignment-101", connection: connection, at: epoch)
        preferences.setDone(true, uid: "event-assignment-105", connection: connection, at: epoch)
        let other = UUID()
        preferences.setDone(true, uid: "event-assignment-105", connection: other, at: epoch)
        preferences.pruneDone(connection: connection, keeping: Set(second.items.map(\.uid)))
        #expect(preferences.isDone("event-assignment-101", connection: connection))
        #expect(!preferences.isDone("event-assignment-105", connection: connection))
        #expect(preferences.isDone("event-assignment-105", connection: other))
    }

    // MARK: Local state

    @Test func doneMarksUndoAndConnectionScoping() throws {
        let document = try ICalendarParser.parse(sampleFeed, floatingZone: eastern)
        let items = CanvasClassifier.snapshot(from: document, host: "canvas.example.edu", fetchedAt: epoch).items
        var preferences = CanvasPreferences()
        #expect(preferences.open(items, connection: connection).map(\.uid)
            == ["event-assignment-101", "event-sub-assignment-102", "event-assignment-105"])

        preferences.setDone(true, uid: "event-assignment-101", connection: connection, at: epoch)
        #expect(preferences.isDone("event-assignment-101", connection: connection))
        #expect(!preferences.isDone("event-assignment-101", connection: UUID()))
        #expect(!preferences.open(items, connection: connection).contains { $0.uid == "event-assignment-101" })
        #expect(preferences.open(items, connection: UUID()).contains { $0.uid == "event-assignment-101" })

        preferences.setDone(false, uid: "event-assignment-101", connection: connection, at: epoch)
        #expect(preferences.open(items, connection: connection).contains { $0.uid == "event-assignment-101" })

        preferences.showsCalendarEvents = true
        #expect(preferences.open(items, connection: connection).contains { $0.uid == "event-calendar-event-103" })

        preferences.setDone(true, uid: "event-assignment-105", connection: connection, at: epoch)
        preferences.removeConnection(connection)
        #expect(!preferences.isDone("event-assignment-105", connection: connection))

        preferences.setCourseName("  Synthetic Systems  ", for: "SYN-101")
        #expect(preferences.courseLabel(for: "SYN-101") == "Synthetic Systems")
        #expect(preferences.courseLabel(for: "SYN-202") == "SYN-202")
        preferences.setCourseName("", for: "SYN-101")
        #expect(preferences.courseLabel(for: "SYN-101") == "SYN-101")

        // Preferences round-trip through the snapshot and a 2.1.1 snapshot decodes without them.
        var snapshot = ProductivitySnapshot()
        #expect(snapshot.canvas == nil && snapshot.effectiveCanvas == CanvasPreferences())
        preferences.setDone(true, uid: "event-assignment-101", connection: connection, at: epoch)
        snapshot.canvas = preferences
        try snapshot.validate()
        let decoded = try JSONDecoder().decode(ProductivitySnapshot.self, from: JSONEncoder().encode(snapshot))
        #expect(decoded == snapshot)
    }

    @Test func dueWorkMergesCanvasAndGoogleByDeadline() throws {
        let now = local(1, 15, 12)
        let items: [(deadline: DueDeadline, title: String)] = [
            (.day(GoogleDay("2027-01-15")!), "Google task due today"),
            (.instant(local(1, 15, 23, 59)), "Canvas tonight"),
            (.instant(local(1, 15, 9)), "Canvas this morning"),
            (.day(GoogleDay("2027-01-14")!), "Google yesterday"),
            (.instant(local(1, 16, 10)), "Canvas tomorrow"),
            (.day(GoogleDay("2027-01-22")!), "Google in a week"),
            (.day(GoogleDay("2027-01-23")!), "Google too far"),
            (.instant(local(1, 15, 23, 59)), "Another tonight"),
        ]
        let placed = items.compactMap { item in
            DueWork.window(for: item.deadline, now: now, calendar: calendar).map { (item, $0) }
        }.sorted { DueWork.precedes($0.0, $1.0, in: eastern) }
        #expect(placed.map(\.0.title) == ["Google yesterday", "Canvas this morning", "Another tonight", "Canvas tonight",
                                         "Google task due today", "Canvas tomorrow", "Google in a week"])
        #expect(placed.map(\.1) == [.overdue, .overdue, .today, .today, .today, .upcoming, .upcoming])

        #expect(DueWork.relative(.instant(local(1, 15, 12, 30)), now: now, calendar: calendar) == "Due in 30 min")
        #expect(DueWork.relative(.instant(local(1, 15, 15)), now: now, calendar: calendar) == "Due in 3 h")
        #expect(DueWork.relative(.instant(local(1, 15, 9)), now: now, calendar: calendar) == "Overdue 3 h")
        #expect(DueWork.relative(.day(GoogleDay("2027-01-16")!), now: now, calendar: calendar) == "Due tomorrow")
        #expect(DueWork.relative(.instant(local(1, 16, 23, 59)), now: now, calendar: calendar).hasPrefix("Due tomorrow"))
    }

    // MARK: Schema v4 and linked history

    @Test func versionThreeDatabaseMigratesToFourWithRowsUnchanged() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "eave-v4-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "local.sqlite3")
        let snapshotBytes = try JSONEncoder().encode(ProductivitySnapshot(settings: FocusSettings(focusMinutes: 35)))
        try sqlite(url) { database in
            try exec(database, """
                CREATE TABLE productivity_snapshot (id INTEGER PRIMARY KEY CHECK (id = 1), payload BLOB NOT NULL);
                CREATE TABLE google_outbox (id INTEGER PRIMARY KEY CHECK (id = 1), payload BLOB NOT NULL);
                CREATE TABLE focus_intervals (
                    interval_id TEXT PRIMARY KEY NOT NULL, mode TEXT NOT NULL, kind TEXT NOT NULL, reason TEXT NOT NULL,
                    round INTEGER NOT NULL, started_at REAL, ended_at REAL NOT NULL, planned_seconds REAL NOT NULL,
                    active_seconds REAL NOT NULL, recovered INTEGER NOT NULL, task_connection TEXT, task_list TEXT,
                    task_id TEXT, title TEXT) WITHOUT ROWID;
                INSERT INTO focus_intervals VALUES ('44444444-4444-4444-4444-444444444444', 'focus', 'focus', 'manual', 1,
                    1800000000, 1800000600, 1500, 600, 0, '22222222-2222-2222-2222-222222222222', 'synthetic-list',
                    'synthetic-task', 'Synthetic linked task');
                INSERT INTO google_outbox VALUES (1, X'5B5D');
                PRAGMA user_version = 3;
                """)
            var statement: OpaquePointer?
            sqlite3_prepare_v2(database, "INSERT INTO productivity_snapshot VALUES (1, ?)", -1, &statement, nil)
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            _ = snapshotBytes.withUnsafeBytes { sqlite3_bind_blob64(statement, 1, $0.baseAddress, UInt64($0.count), transient) }
            #expect(sqlite3_step(statement) == SQLITE_DONE)
            sqlite3_finalize(statement)
        }

        let store = LocalProductivityStore(url: url)
        #expect(try store.load().settings.focusMinutes == 35)
        let rows = try store.focusHistory(endingIn: DateInterval(start: .distantPast, end: .distantFuture))
        #expect(rows.count == 1)
        #expect(rows.first?.task?.link == FocusTaskLink(listID: "synthetic-list", taskID: "synthetic-task"))
        #expect(rows.first?.canvas == nil && rows.first?.title == "Synthetic linked task")
        var version = 0, columns = 0, indexes = 0
        try sqlite(url) { database in
            version = try integer(database, "PRAGMA user_version")
            columns = try integer(database, "SELECT count(*) FROM pragma_table_info('focus_intervals') WHERE name IN "
                + "('canvas_connection', 'canvas_uid', 'course_code')")
            indexes = try integer(database, "SELECT count(*) FROM sqlite_master WHERE name = 'focus_intervals_by_course'")
        }
        #expect(version == Int(LocalProductivityStore.schemaVersion) && columns == 3 && indexes == 1)
        // Reopening is a no-op, and a 2.1.1-era binary would see an unsupported version.
        #expect(try LocalProductivityStore(url: url).focusHistoryCount() == 1)
    }

    @Test func canvasLinkedFocusIsRecordedAndQueryableByCourse() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "eave-canvas-history-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalProductivityStore(url: directory.appending(path: "local.sqlite3"))
        let sample = { (seconds: TimeInterval) in
            TimerSample(wallTime: epoch.addingTimeInterval(seconds), elapsedTime: seconds, bootID: "boot-A")
        }
        let link = CanvasFocusLink(connection: connection, uid: "event-assignment-101", courseCode: "SYN-101")
        var state = ProductivitySnapshot(settings: FocusSettings(focusMinutes: 1))
        try store.save(state)
        for (start, linked) in [(0.0, link), (200.0, nil as CanvasFocusLink?)] {
            let previous = state
            state.timer.start(settings: state.settings, at: sample(start), objective: "Problem Set 1", linkedCanvas: linked)
            try store.save(state, replacing: previous)
            let running = state
            var settled: [FocusTimer] = []
            state.timer.settle(at: sample(start + 61), settings: state.settings, completed: &settled)
            let history = FocusHistory.entries(settled: settled, base: state.timer, next: state.timer, at: sample(start + 61))
            try store.save(state, replacing: running, history: history)
        }
        // A linked task and a Canvas item are never stored together.
        var both = FocusTimer()
        both.start(settings: FocusSettings(), at: sample(0), linkedTask: FocusTaskLink(listID: "l", taskID: "t"), linkedCanvas: link)
        #expect(both.linkedCanvas == nil)

        let byCourse = try store.focusHistory(courseCode: "SYN-101")
        #expect(byCourse.count == 1)
        #expect(byCourse.first?.canvas == link)
        #expect(byCourse.first?.task == nil)
        #expect(byCourse.first?.title == "Problem Set 1")
        #expect(try store.focusHistory(courseCode: "SYN-202").isEmpty)
        #expect(try store.focusHistoryCount() == 2)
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

private final class Requests: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []

    func append(_ request: URLRequest) { lock.withLock { requests.append(request) } }
    var all: [URLRequest] { lock.withLock { requests } }
}

private final class Responses: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [Result<CanvasFeedClient.Response, CanvasFeedClient.TransportFailure>]

    init(_ queue: [Result<CanvasFeedClient.Response, CanvasFeedClient.TransportFailure>]) { self.queue = queue }

    func next() -> Result<CanvasFeedClient.Response, CanvasFeedClient.TransportFailure> {
        lock.withLock { queue.isEmpty ? .failure(.network) : queue.removeFirst() }
    }
}
