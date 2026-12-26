import Foundation
import EaveDomain
import EavePersistence
import EaveSync
import Testing

@Test func personalApprovalsStayLockedAndRemindersTestAccessIsExact() throws {
    var access = CollectionAccess()
    let test = CollectionWriteApproval(.init(.appleReminders, "test-id"), account: "local-source")
    let personal = CollectionWriteApproval(.init(.appleReminders, "my-list"), account: "local-source")
    let otherSource = CollectionWriteApproval(test.collection, account: "other-source")
    let google = CollectionWriteApproval(.init(.googleTasks, "my-list"), account: "google-subject")
    access.personalApprovals = [personal, google]
    access.reminderTestApproval = test
    #expect(!access.canWrite(google))
    #expect(!access.canWriteReminder(personal, title: CollectionAccess.reminderTestListTitle))
    #expect(!access.canWriteReminder(otherSource, title: CollectionAccess.reminderTestListTitle))
    #expect(!access.canWriteReminder(test, title: "Renamed"))
    #expect(access.canWriteReminder(test, title: CollectionAccess.reminderTestListTitle))
    access.excludedReads.insert(test.collection)
    #expect(!access.canWriteReminder(test, title: CollectionAccess.reminderTestListTitle))
    #expect(access.reads(.init(.googleTasks, test.collection.id)))
}

@Test func personalGoogleWritesAndCrossUseOfTestQueueAreRejectedBeforeTransport() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let queue = GoogleOutbox(url: folder.appending(path: "local.sqlite3"))
    let test = try #require(GoogleWriteSelection(subject: "subject", taskListID: "same-id", calendarID: "test-calendar"))
    let personal = try #require(GoogleWriteSelection(personalSubject: "subject", source: .tasks, collectionID: "same-id"))
    let value = GoogleMutation.Value.task(.init(title: "Fixture", completed: false, due: nil))
    let testEntry = GoogleMutation(subject: "subject", source: .tasks, collectionID: "same-id",
                                   baseline: nil, desired: value, selection: test)
    let personalEntry = GoogleMutation(subject: "subject", source: .tasks, collectionID: "same-id",
                                       baseline: nil, desired: value, selection: personal)
    let writer = GoogleWriteClient(accessToken: "fixture") { _ in
        Issue.record("Locked or mismatched write reached HTTP")
        throw URLError(.badURL)
    }
    await #expect(throws: GoogleOutbox.Failure.unauthorized) {
        _ = try await queue.append(personalEntry, authorizedBy: personal)
    }
    await #expect(throws: GoogleOutbox.Failure.unauthorized) {
        _ = try await queue.append(testEntry, authorizedBy: personal)
    }
    await #expect(throws: GoogleWriteClient.Failure.outsideTestCollection) {
        try await writer.apply(personalEntry, authorizedBy: personal) {}
    }
    await #expect(throws: GoogleWriteClient.Failure.outsideTestCollection) {
        try await writer.apply(personalEntry, authorizedBy: test) {}
    }
    await #expect(throws: GoogleWriteClient.Failure.outsideTestCollection) {
        try await writer.apply(testEntry, authorizedBy: personal) {}
    }
    #expect(try await queue.entries().isEmpty)
}

@Test func freshProviderApprovalsPersistAndReapprovalDoesNotReviveOldQueue() async throws {
    let account = "fixture-subject"
    let task = CollectionWriteApproval(.init(.googleTasks, "shared-id"), account: account)
    let calendar = CollectionWriteApproval(.init(.googleCalendar, "shared-id"), account: account)
    let reminder = CollectionWriteApproval(.init(.appleReminders, "shared-id"), account: account)
    var access = CollectionAccess()
    access.personalApprovals = [task, calendar, reminder]
    let legacy = try JSONEncoder().encode(access)
    access = try JSONDecoder().decode(CollectionAccess.self, from: legacy)
    #expect(access.googlePersonalSelections(account: account).isEmpty)

    access.setPersonalApproval(true, for: task)
    access.setPersonalApproval(true, for: reminder)
    #expect(access.canWrite(task))
    #expect(!access.canWrite(calendar))
    #expect(!access.canWrite(reminder))
    #expect(access.googlePersonalSelections(account: "other-subject").isEmpty)

    let approved = try #require(access.googlePersonalSelection(source: .tasks, collectionID: "shared-id", account: account))
    let persisted = try JSONEncoder().encode(access)
    access = try JSONDecoder().decode(CollectionAccess.self, from: persisted)
    #expect(access.googlePersonalSelection(source: .tasks, collectionID: "shared-id", account: account) == approved)
    access.excludedReads.insert(task.collection)
    #expect(!access.canWrite(task))
    access.excludedReads.remove(task.collection)

    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let queue = GoogleOutbox(url: folder.appending(path: "local.sqlite3"))
    let entry = GoogleMutation(subject: account, source: .tasks, collectionID: "shared-id", baseline: nil,
                               desired: .task(.init(title: "Fixture", completed: false, due: nil)), selection: approved)
    _ = try await queue.append(entry, authorizedBy: approved)
    access.setPersonalApproval(false, for: task)
    access.setPersonalApproval(true, for: calendar)
    #expect(!access.canWrite(task))
    #expect(access.canWrite(calendar))
    access.setPersonalApproval(true, for: task)
    let reapproved = try #require(access.googlePersonalSelection(source: .tasks, collectionID: "shared-id", account: account))
    #expect(reapproved != approved)
    #expect(!reapproved.allows(entry))
    let blocked = try await queue.blockUnauthorized(under: access.googlePersonalSelections(account: account))
    #expect(blocked.first?.state == .failed("Blocked by the current collection authorization."))
}

@Test func excludingGoogleReadsRetainsMetadataAndReseedsOnReenable() async throws {
    let now = Date(timeIntervalSince1970: 1_790_000_000)
    let zone = TimeZone(secondsFromGMT: 0)!
    var previous = GoogleSnapshot(syncedAt: now)
    previous.lastFullTaskSync = now
    previous.taskLists = [.init(id: "hidden", title: "Fixture", items: [.init(
        id: "old-item", title: "Old", completed: false, due: nil, tag: "tag"
    )])]
    let toggled = previous.excludingContents(of: ["hidden"])
    #expect(toggled.taskLists.first?.items.isEmpty == true)

    let excluded = GoogleReadClient(accessToken: "fixture") { request in
        #expect(request.url?.path == "/tasks/v1/users/@me/lists")
        return .init(data: Data(#"{"items":[{"id":"hidden","title":"Fixture"}]}"#.utf8), status: 200)
    }
    let pulled = try await excluded.pull(.tasks, previous: toggled, now: now, zone: zone, excluded: ["hidden"])
    #expect(pulled.taskLists.first?.title == "Fixture")
    #expect(pulled.taskLists.first?.items.isEmpty == true)

    let reenabled = GoogleReadClient(accessToken: "fixture") { request in
        if request.url?.path == "/tasks/v1/users/@me/lists" {
            return .init(data: Data(#"{"items":[{"id":"hidden","title":"Fixture"}]}"#.utf8), status: 200)
        }
        #expect(request.url?.path == "/tasks/v1/lists/hidden/tasks")
        #expect(request.url?.query?.contains("updatedMin") == false)
        return .init(data: Data(#"{"items":[{"id":"new-item","title":"New","etag":"fresh"}]}"#.utf8), status: 200)
    }
    let reseeded = try await reenabled.pull(.tasks, previous: pulled, now: now, zone: zone)
    #expect(reseeded.taskLists.first?.items.map(\.id) == ["new-item"])
}

@Test func excludingCalendarReadsDropsCursorAndSkipsEventRequests() async throws {
    let now = Date(timeIntervalSince1970: 1_790_000_000)
    var previous = GoogleSnapshot(syncedAt: now)
    previous.calendars = [.init(id: "fixture", title: "Calendar", accessRole: "reader", timeZone: nil,
                                cursor: "old", events: [])]
    #expect(previous.excludingContents(of: ["fixture"]).calendars.first?.cursor == "")
    let client = GoogleReadClient(accessToken: "fixture") { request in
        #expect(request.url?.path == "/calendar/v3/users/me/calendarList")
        return .init(data: Data(#"{"items":[{"id":"fixture","summary":"Calendar","accessRole":"reader"}]}"#.utf8), status: 200)
    }
    let result = try await client.pull(.calendar, previous: previous, now: now, zone: .gmt, excluded: ["fixture"])
    #expect(result.calendars.first?.id == "fixture")
    #expect(result.calendars.first?.events.isEmpty == true)
    #expect(result.calendars.first?.cursor == "")
}

@Test func excludedReadsPersistWithoutItemsOrOldCalendarCursor() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = GoogleCache(directory: directory)
    let connection = UUID()
    let start = try #require(GoogleDay("2026-12-03"))
    let end = try #require(GoogleDay("2026-12-04"))
    var snapshot = GoogleSnapshot(syncedAt: .now)
    snapshot.taskLists = [.init(id: "hidden", title: "Test tasks", items: [
        .init(id: "task", title: "Hidden task", completed: false, due: nil),
    ])]
    snapshot.calendars = [.init(id: "hidden", title: "Test calendar", accessRole: "owner", timeZone: nil,
                                cursor: "old-cursor", events: [
        .init(id: "event", title: "Hidden event", timing: .allDay(start: start, exclusiveEnd: end), recurringID: nil),
    ])]
    for source in GoogleSource.allCases {
        try await cache.save(snapshot, for: source, connection: connection)
        try await cache.save(snapshot.excludingContents(of: ["hidden"]), for: source, connection: connection)
        let reopened = GoogleCache(directory: directory)
        let saved = try #require(try await reopened.load(source, connection: connection))
        #expect(saved.taskLists.first?.items.isEmpty == true)
        #expect(saved.calendars.first?.events.isEmpty == true)
        #expect(saved.calendars.first?.cursor == "")
        #expect(try await reopened.load(source, connection: UUID()) == nil)
    }
}

@Test func legacyCountdownLoadsAsIncompleteAndCompletionPersists() throws {
    let original = Countdown(title: "Fixture", target: Date(timeIntervalSince1970: 1_790_000_000), timeZoneID: "UTC")
    let encoded = try JSONEncoder().encode(original)
    let legacy = try JSONDecoder().decode(Countdown.self, from: encoded)
    #expect(legacy == original)
    #expect(legacy.completedAt == nil)
    var completed = legacy
    completed.completedAt = original.target
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = LocalProductivityStore(url: directory.appending(path: "local.sqlite3"))
    try store.save(.init(countdowns: [completed]))
    #expect(try store.load().countdowns.first?.completedAt == original.target)
}

@Test func defaultApprovalEditsShownGoogleCollectionsButRespectsViewOnly() throws {
    var access = CollectionAccess()
    let list = CollectionWriteApproval(.init(.googleTasks, "list-a"), account: "google-subject")
    let calendar = CollectionWriteApproval(.init(.googleCalendar, "calendar-a"), account: "google-subject")
    let hidden = CollectionWriteApproval(.init(.googleTasks, "list-hidden"), account: "google-subject")
    let reminders = CollectionWriteApproval(.init(.appleReminders, "my-list"), account: "local-source")
    access.excludedReads.insert(hidden.collection)

    let approved = access.approveByDefault([list, calendar, hidden, reminders])
    #expect(approved)
    #expect(access.canWrite(list) && access.canWrite(calendar))
    #expect(!access.canWrite(hidden))
    #expect(!access.canWrite(reminders))
    let firstID = try #require(access.personalApprovalID(for: list))
    // Running it again changes nothing and keeps the approval identity, so queued edits stay valid.
    let repeated = access.approveByDefault([list, calendar])
    #expect(!repeated)
    #expect(access.personalApprovalID(for: list) == firstID)

    access.setEditing(false, for: list)
    #expect(access.isViewOnly(list) && !access.canWrite(list))
    let overridden = access.approveByDefault([list])
    #expect(!overridden)
    #expect(!access.canWrite(list))

    access.setEditing(true, for: list)
    #expect(!access.isViewOnly(list) && access.canWrite(list))
    #expect(access.personalApprovalID(for: list) != firstID)

    let decoded = try JSONDecoder().decode(CollectionAccess.self, from: JSONEncoder().encode(access))
    #expect(decoded.canWrite(list) && decoded.canWrite(calendar))
    var viewOnly = decoded
    viewOnly.setEditing(false, for: calendar)
    let again = try JSONDecoder().decode(CollectionAccess.self, from: JSONEncoder().encode(viewOnly))
    #expect(again.isViewOnly(calendar))
}

@Test func collectionAccessFromBeforeDefaultEditsStillDecodes() throws {
    let legacy = #"{"excludedReads":[],"personalApprovals":[]}"#
    let access = try JSONDecoder().decode(CollectionAccess.self, from: Data(legacy.utf8))
    #expect(!access.isViewOnly(.init(.init(.googleTasks, "list-a"), account: "google-subject")))
}
