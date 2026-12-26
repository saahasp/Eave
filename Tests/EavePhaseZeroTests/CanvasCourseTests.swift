import Foundation
import EaveDomain
import EavePersistence
import Testing

/// Canvas direct links, course IDs, course display keys and cache version 2, with synthetic hosts and courses
/// only (ADR 0010).
struct CanvasCourseTests {
    private let eastern = TimeZone(identifier: "America/New_York")!
    private let connection = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
    private let epoch = Date(timeIntervalSince1970: 1_800_000_000)
    private let host = "canvas.example.edu"

    private func link(_ text: String) -> URL { URL(string: text)! }

    private func feed(_ events: [(uid: String, summary: String, url: String?)]) throws -> CanvasSnapshot {
        let body = events.map { event in
            "BEGIN:VEVENT\r\nUID:\(event.uid)\r\nSUMMARY:\(event.summary)\r\nDTSTART:20270116T045900Z\r\n"
                + (event.url.map { "URL;VALUE=URI:\($0)\r\n" } ?? "") + "END:VEVENT"
        }
        let data = Data((["BEGIN:VCALENDAR", "VERSION:2.0"] + body + ["END:VCALENDAR"]).joined(separator: "\r\n").utf8)
        return CanvasClassifier.snapshot(from: try ICalendarParser.parse(data, floatingZone: eastern), host: host, fetchedAt: epoch)
    }

    // MARK: Links

    @Test func linkPartsParseOnlyCanvasShapes() {
        let calendar = link("https://\(host)/calendar?include_contexts=course_123&month=01&year=2027#assignment_456")
        #expect(CanvasLinks.courseID(in: calendar) == "123")
        #expect(CanvasLinks.assignmentID(in: calendar) == "456")
        #expect(CanvasLinks.courseID(in: link("https://\(host)/calendar?include_contexts=user_9#assignment_1")) == nil)
        #expect(CanvasLinks.courseID(in: link("https://\(host)/calendar?include_contexts=course_1,course_2")) == nil)
        #expect(CanvasLinks.courseID(in: link("https://\(host)/calendar?include_contexts=course_12a")) == nil)
        #expect(CanvasLinks.assignmentID(in: link("https://\(host)/calendar#calendar_event_7")) == nil)
        #expect(CanvasLinks.assignmentID(in: link("https://\(host)/calendar#assignment_7x")) == nil)
    }

    @Test func assignmentsOpenTheirPageOnTheConnectedHost() throws {
        let snapshot = try feed([
            ("event-assignment-456", "Problem Set [SYN-101]",
             "https://canvas.example.edu/calendar?include_contexts=course_123&month=01&year=2027#assignment_456"),
            // Sub-assignments carry the parent assignment in the fragment.
            ("event-sub-assignment-900", "Reply to peers [SYN-101]",
             "https://canvas.example.edu/calendar?include_contexts=course_123&month=01&year=2027#assignment_789"),
            // The link may name a different context host; the connected host wins.
            ("event-assignment-5", "Lab [SYN-202]",
             "https://other.example.edu/calendar?include_contexts=course_77&month=01&year=2027#assignment_5"),
            ("event-calendar-event-3", "Lecture [SYN-101]",
             "https://canvas.example.edu/calendar?include_contexts=course_123&month=01&year=2027#calendar_event_3"),
            ("event-assignment-6", "No course [SYN-303]", "https://canvas.example.edu/calendar#assignment_6"),
            ("event-assignment-8", "No link [SYN-303]", nil),
        ])
        let items = Dictionary(uniqueKeysWithValues: snapshot.items.map { ($0.uid, $0) })
        #expect(items["event-assignment-456"]?.openURL?.absoluteString == "https://canvas.example.edu/courses/123/assignments/456")
        #expect(items["event-assignment-456"]?.courseID == "123")
        #expect(items["event-sub-assignment-900"]?.openURL?.absoluteString == "https://canvas.example.edu/courses/123/assignments/789")
        #expect(items["event-assignment-5"]?.openURL?.absoluteString == "https://canvas.example.edu/courses/77/assignments/5")
        // Calendar events and unmapped links fall back to the feed link.
        let event = try #require(items["event-calendar-event-3"])
        #expect(event.directLink == nil && event.openURL == event.link && event.courseID == "123")
        let unmapped = try #require(items["event-assignment-6"])
        #expect(unmapped.directLink == nil && unmapped.openURL == unmapped.link)
        #expect(items["event-assignment-8"]?.openURL == nil)

        #expect(snapshot.courseMapping == ["SYN-101": ["123"], "SYN-202": ["77"]])
        #expect(snapshot.courses.map(\.key) == ["course_123", "course_77", "SYN-303"])
    }

    // MARK: Overrides

    @Test func overridesAreAssignmentsMappedToTheirBase() throws {
        #expect(CanvasClassifier.kind(of: "event-assignment-override-31") == .assignment)
        #expect(CanvasClassifier.kind(of: "event-assignment-override-3x") == nil)
        // Canvas keeps the base assignment's link and appends the override title to the summary.
        let snapshot = try feed([
            ("event-assignment-override-31", "Problem Set (Section B) [SYN-101]",
             "https://canvas.example.edu/calendar?include_contexts=course_123&month=01&year=2027#assignment_456"),
        ])
        let item = try #require(snapshot.items.first)
        #expect(item.kind == .assignment && item.isOverride)
        #expect(item.displayTitle == "Problem Set (Section B)" && item.courseCode == "SYN-101")
        #expect(item.assignmentID == "456" && item.doneKey == "event-assignment-456")
        #expect(item.openURL?.absoluteString == "https://canvas.example.edu/courses/123/assignments/456")
    }

    @Test func doneMarksCarryBetweenAnAssignmentAndItsOverride() throws {
        let base = try #require(try feed([("event-assignment-456", "Problem Set [SYN-101]",
            "https://canvas.example.edu/calendar?include_contexts=course_123#assignment_456")]).items.first)
        let override = try #require(try feed([("event-assignment-override-31", "Problem Set (Section B) [SYN-101]",
            "https://canvas.example.edu/calendar?include_contexts=course_123#assignment_456")]).items.first)
        var preferences = CanvasPreferences()
        preferences.setDone(true, uid: base.doneKey, connection: connection, at: epoch)
        #expect(preferences.isDone(override, connection: connection))
        #expect(preferences.open([override], connection: connection).isEmpty)
        // Pruning against a document that now holds only the override keeps the mark.
        preferences.pruneDone(connection: connection, keeping: [override.doneKey])
        #expect(preferences.isDone(base, connection: connection))
    }

    @Test func aBaseAssignmentBesideItsOverrideAppearsOnce() throws {
        let snapshot = try feed([
            ("event-assignment-456", "Problem Set [SYN-101]",
             "https://canvas.example.edu/calendar?include_contexts=course_123#assignment_456"),
            ("event-assignment-override-31", "Problem Set (Section B) [SYN-101]",
             "https://canvas.example.edu/calendar?include_contexts=course_123#assignment_456"),
            ("event-assignment-457", "Lab [SYN-101]",
             "https://canvas.example.edu/calendar?include_contexts=course_123#assignment_457"),
            // Checkpoints share their parent's fragment and are never collapsed into each other.
            ("event-sub-assignment-900", "Reply to topic [SYN-202]",
             "https://canvas.example.edu/calendar?include_contexts=course_77#assignment_789"),
            ("event-assignment-override-32", "Reply to entry (Section B) [SYN-202]",
             "https://canvas.example.edu/calendar?include_contexts=course_77#assignment_789"),
        ])
        #expect(snapshot.items.map(\.uid) == ["event-assignment-override-31", "event-assignment-457",
                                              "event-sub-assignment-900", "event-assignment-override-32"])
    }

    // MARK: Course display

    @Test func namesAndColorsKeyOnTheCourseIDWithCodeFallback() {
        var preferences = CanvasPreferences()
        preferences.setCourseName("Synthetic Systems", for: "12345")
        // A name saved under the code before 2.3 still applies, and moves to the ID when renamed.
        #expect(preferences.courseLabel(for: "12345", courseID: "123") == "Synthetic Systems")
        preferences.setCourseName("Synthetic Systems II", for: "12345", courseID: "123")
        #expect(preferences.courseNames == ["course_123": "Synthetic Systems II"])
        #expect(preferences.courseLabel(for: "12345", courseID: "123") == "Synthetic Systems II")
        // Another offering with the same code has its own name and falls back to the formatted code.
        #expect(preferences.courseLabel(for: "12345", courseID: "456") == "12-345")
        #expect(preferences.courseLabel(for: "12345") == "12-345")
        preferences.setCourseName("", for: "12345", courseID: "123")
        #expect(preferences.courseNames.isEmpty)

        #expect(CanvasCourse(code: "12345", id: "123").key == "course_123")
        #expect(CanvasCourse(code: "12345", id: nil).key == "12345")
        #expect(CourseDisplay.colorSlot(for: CanvasCourse(code: "12345", id: "123").key)
                == CourseDisplay.colorSlot(for: "course_123"))
    }

    @Test func nextSevenDaysGroupTitle() {
        #expect(DueWork.Group.thisWeek.title == "Next 7 days")
    }

    // MARK: Cache version 2

    @Test func versionOneCacheIsIgnoredAndVersionTwoKeepsCourseIDs() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "eave-canvas-v2-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = """
            {"version":1,"connection":"\(connection.uuidString)","snapshot":{"host":"\(host)","items":[{"uid":"event-assignment-1",\
            "kind":"assignment","title":"Synthetic [SYN-101]","displayTitle":"Synthetic","courseCode":"SYN-101",\
            "deadline":{"day":{"_0":{"rawValue":"2027-01-16"}}}}],"fetchedAt":0,"skipped":0}}
            """
        try Data(legacy.utf8).write(to: directory.appending(path: "feed.json"))
        let cache = CanvasCache(directory: directory)
        #expect(CanvasCache.version == 2)
        #expect(try await cache.load(connection: connection) == nil)

        let snapshot = try feed([("event-assignment-456", "Problem Set [SYN-101]",
                                  "https://canvas.example.edu/calendar?include_contexts=course_123#assignment_456")])
        try await cache.save(snapshot, connection: connection)
        let loaded = try #require(try await cache.load(connection: connection))
        #expect(loaded == snapshot && loaded.items.first?.courseID == "123" && loaded.items.first?.directLink != nil)
    }
}
