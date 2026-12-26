import Foundation
import EaveDomain
import EavePersistence
import EaveSync
import Testing

private func reply(_ body: String = "", _ status: Int = 200) -> GoogleReadClient.Response {
    .init(data: Data(body.utf8), status: status)
}

private let sampleTask = GoogleTaskFields(title: "Synthetic", completed: false, due: GoogleDay("2026-12-03"))
private let taskList = #"{"id":"test","title":"Eave Test"}"#
private let calendarList = #"{"id":"calendar-test","summary":"Eave Test","accessRole":"owner","primary":false}"#

private let pins = GoogleWriteSelection(subject: "synthetic", taskListID: "test", calendarID: "calendar-test")!
private let defaultID = #"{"id":"default-id"}"#

private func fixtureMutation(source: GoogleSource, baseline: GoogleMutation.Version?,
                             desired: GoogleMutation.Value?) -> GoogleMutation {
    GoogleMutation(subject: pins.subject, source: source,
                   collectionID: source == .tasks ? pins.taskListID : pins.calendarID,
                   baseline: baseline, desired: desired, selection: pins)
}

private actor Trace {
    var calls: [String] = []
    func add(_ name: String) { calls.append(name) }
}

@Test func unpinnedLegacyWrongAccountAndOtherSameNamedCollectionsAreRejectedBeforeHTTP() async throws {
    let trace = Trace()
    let writer = GoogleWriteClient(accessToken: "fixture") { request in
        await trace.add(request.httpMethod ?? "")
        return reply(taskList)
    }
    let operations = [
        GoogleMutation(subject: pins.subject, source: .tasks, collectionID: "other-test", baseline: nil,
                       desired: .task(sampleTask), selection: pins),
        GoogleMutation(subject: "other-account", source: .tasks, collectionID: pins.taskListID, baseline: nil,
                       desired: .task(sampleTask), selection: pins),
        GoogleMutation(subject: pins.subject, source: .tasks, collectionID: pins.taskListID, baseline: nil,
                       desired: .task(sampleTask)),
    ]
    for entry in operations {
        await #expect(throws: GoogleWriteClient.Failure.outsideTestCollection) {
            try await writer.apply(entry, authorizedBy: pins) { Issue.record("Unexpected submission") }
        }
    }
    #expect(await trace.calls.isEmpty)
}

@Test func currentDefaultTaskListAndPrimaryCalendarAreRejectedEvenWithPinnedConcreteIDs() async throws {
    let selection = try #require(GoogleWriteSelection(subject: "synthetic", taskListID: "default-id", calendarID: "primary-id"))
    let event = GoogleEventFields(title: "Sample", timing: .timed(start: .distantPast, end: .distantFuture, timeZone: nil))
    let operations = [
        GoogleMutation(subject: selection.subject, source: .tasks, collectionID: selection.taskListID,
                       baseline: nil, desired: .task(sampleTask), selection: selection),
        GoogleMutation(subject: selection.subject, source: .calendar, collectionID: selection.calendarID,
                       baseline: nil, desired: .event(event), selection: selection),
    ]
    let trace = Trace()
    let writer = GoogleWriteClient(accessToken: "fixture") { request in
        await trace.add(request.httpMethod ?? "")
        if request.url?.path.hasSuffix("/@default") == true { return reply(defaultID) }
        return reply(#"{"id":"primary-id","summary":"Eave Test","accessRole":"owner","primary":true}"#)
    }
    for entry in operations {
        await #expect(throws: GoogleWriteClient.Failure.outsideTestCollection) {
            try await writer.apply(entry, authorizedBy: selection) { Issue.record("Unexpected submission") }
        }
    }
    #expect(await trace.calls == ["GET", "GET"])
    #expect(GoogleWriteSelection(subject: "synthetic", taskListID: "@default", calendarID: "primary") == nil)
}

@Test func collectionDiscoveryRequiresExactNamesNonDefaultTaskAndOwnedNonPrimaryCalendar() async throws {
    let writer = GoogleWriteClient(accessToken: "fixture") { request in
        #expect(request.httpMethod == "GET")
        if request.url?.path.hasSuffix("/@default") == true { return reply(defaultID) }
        if request.url?.host == "tasks.googleapis.com" {
            return reply(#"{"items":[{"id":"default-id","title":"Eave Test"},{"id":"test","title":"Eave Test"},{"id":"personal","title":"Personal"}]}"#)
        }
        return reply(#"{"items":[{"id":"calendar-test","summary":"Eave Test","accessRole":"owner"},{"id":"primary-id","summary":"Eave Test","accessRole":"owner","primary":true},{"id":"shared","summary":"Eave Test","accessRole":"writer"}]}"#)
    }
    let choices = try await writer.candidates()
    #expect(choices.taskListIDs == ["test"])
    #expect(choices.calendarIDs == ["calendar-test"])
}

@Test func queueRejectsUnselectedAndQuarantinesOldPinsAcrossRelaunch() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "local.sqlite3")
    let store = GoogleOutbox(url: url)
    let original = fixtureMutation(source: .tasks, baseline: nil, desired: .task(sampleTask))
    let other = try #require(GoogleWriteSelection(subject: pins.subject, taskListID: "another-test", calendarID: pins.calendarID))
    let diverted = GoogleMutation(id: original.id, subject: pins.subject, source: .tasks,
                                  collectionID: other.taskListID, baseline: nil, desired: .task(sampleTask), selection: other)
    await #expect(throws: GoogleOutbox.Failure.unauthorized) {
        _ = try await store.append(diverted, authorizedBy: pins)
    }
    _ = try await store.append(original, authorizedBy: pins)
    await #expect(throws: GoogleOutbox.Failure.unauthorized) {
        _ = try await store.replace(original, with: diverted)
    }
    let reopened = GoogleOutbox(url: url)
    let entries = try await reopened.blockUnauthorized(under: other)
    #expect(entries.count == 1)
    let blocked = try #require(entries.first)
    #expect(!other.allows(blocked))
    #expect(blocked.state == .failed("Blocked by the current collection authorization."))
}

@Test func taskCompletionMergesWithRemoteTitleAndPreservesDateOnlyDue() async throws {
    var edited = sampleTask
    edited.completed = true
    let operation = fixtureMutation(source: .tasks,
        baseline: .init(id: "fixture", tag: "old", value: .task(sampleTask)), desired: .task(edited))
    let writer = GoogleWriteClient(accessToken: "fixture") { request in
        if request.url?.path.hasSuffix("/@default") == true { return reply(defaultID) }
        if request.url?.path.contains("/users/") == true { return reply(taskList) }
        if request.httpMethod == "GET" {
            return reply(#"{"id":"fixture","title":"Renamed elsewhere","status":"needsAction","due":"2026-12-03T00:00:00Z","etag":"fresh"}"#)
        }
        #expect(request.httpMethod == "PATCH")
        #expect(request.value(forHTTPHeaderField: "If-Match") == "fresh")
        let body = try #require(request.httpBody)
        let values = try JSONSerialization.jsonObject(with: body) as? [String: String]
        #expect(values == ["status": "completed"])
        return reply(#"{"id":"fixture","title":"Renamed elsewhere","status":"completed","due":"2026-12-03T00:00:00Z"}"#)
    }
    try await writer.apply(operation, authorizedBy: pins) { Issue.record("An update must never use the create journal") }
}

@Test func taskOverlappingChangesAndDeletePreflightStopMutations() async throws {
    let baseline = GoogleMutation.Version(id: "fixture", tag: "old", value: .task(sampleTask))
    let wanted = GoogleTaskFields(title: "Local edit", completed: false, due: sampleTask.due)
    let writer = GoogleWriteClient(accessToken: "fixture") { request in
        #expect(request.httpMethod == "GET")
        if request.url?.path.hasSuffix("/@default") == true { return reply(defaultID) }
        if request.url?.path.contains("/users/") == true { return reply(taskList) }
        return reply(#"{"id":"fixture","title":"Remote edit","status":"needsAction","due":"2026-12-03T00:00:00Z","etag":"new"}"#)
    }
    for (value, reason) in [(GoogleMutation.Value.task(wanted), "Google and Eave changed the same field."),
                            (nil, "Google changed this task before deletion.")] {
        let operation = fixtureMutation(source: .tasks,
                                       baseline: baseline, desired: value)
        await #expect(throws: GoogleWriteClient.Failure.conflict(reason)) {
            try await writer.apply(operation, authorizedBy: pins) {}
        }
    }
}

@Test func ambiguousTaskCreateIsJournaledBeforePost() async throws {
    let trace = Trace()
    let operation = fixtureMutation(source: .tasks, baseline: nil,
                                   desired: .task(sampleTask))
    let writer = GoogleWriteClient(accessToken: "fixture") { request in
        if request.url?.path.hasSuffix("/@default") == true { return reply(defaultID) }
        if request.httpMethod == "GET" { return reply(taskList) }
        #expect(request.httpMethod == "POST")
        let payload = try #require(request.httpBody)
        let body = try JSONSerialization.jsonObject(with: payload) as? [String: String]
        #expect(body?["due"] == "2026-12-03T00:00:00Z")
        #expect(body?["id"] == nil)
        await trace.add("POST")
        throw URLError(.timedOut)
    }
    await #expect(throws: GoogleWriteClient.Failure.uncertain) {
        try await writer.apply(operation, authorizedBy: pins) { await trace.add("persist") }
    }
    #expect(await trace.calls == ["persist", "POST"])
}

@Test func calendarCreationReplayUsesStableIDAndMarker() async throws {
    let first = try #require(GoogleDay("2026-12-03"))
    let end = try #require(GoogleDay("2026-12-05"))
    let operation = fixtureMutation(source: .calendar, baseline: nil,
                                   desired: .event(.init(title: "All day", timing: .allDay(start: first, exclusiveEnd: end))))
    let trace = Trace()
    let writer = GoogleWriteClient(accessToken: "fixture") { request in
        if request.url?.path.contains("calendarList") == true { return reply(calendarList) }
        if request.httpMethod == "GET" {
            #expect(request.url?.path.hasSuffix(operation.eventID) == true)
            if await trace.calls.isEmpty { return reply("", 404) }
            return reply(#"{"id":"\#(operation.eventID)","extendedProperties":{"private":{"eaveOperation":"\#(operation.eventID)"}}}"#)
        }
        #expect(request.httpMethod == "POST")
        let raw = try #require(request.httpBody)
        let body = try JSONSerialization.jsonObject(with: raw) as? [String: Any]
        #expect(body?["id"] as? String == operation.eventID)
        #expect((body?["end"] as? [String: String])?["date"] == "2026-12-05")
        await trace.add("POST")
        throw URLError(.networkConnectionLost)
    }
    await #expect(throws: URLError.self) { try await writer.apply(operation, authorizedBy: pins) {} }
    try await writer.apply(operation, authorizedBy: pins) {}
    #expect(await trace.calls == ["POST"])
}

@Test func calendarPatchUsesCurrentETagAndProtectsRecurringEvents() async throws {
    let first = try #require(GoogleDay("2026-12-03"))
    let end = try #require(GoogleDay("2026-12-04"))
    let timing = GoogleSnapshot.Event.Timing.allDay(start: first, exclusiveEnd: end)
    let baseline = GoogleMutation.Version(id: "fixture", tag: "old", value: .event(.init(title: "Before", timing: timing)))
    let operation = fixtureMutation(source: .calendar, baseline: baseline,
                                   desired: .event(.init(title: "After", timing: timing)))
    for recurring in [false, true] {
        let writer = GoogleWriteClient(accessToken: "fixture") { request in
            if request.url?.path.contains("calendarList") == true { return reply(calendarList) }
            if request.httpMethod == "GET" {
                let recurrence = recurring ? #","recurringEventId":"series""# : ""
                return reply(#"{"id":"fixture","summary":"Before","etag":"fresh","organizer":{"self":true},"eventType":"default","start":{"date":"2026-12-03"},"end":{"date":"2026-12-04"}\#(recurrence)}"#)
            }
            #expect(!recurring)
            #expect(request.httpMethod == "PATCH")
            #expect(request.value(forHTTPHeaderField: "If-Match") == "fresh")
            let data = try #require(request.httpBody)
            #expect(try JSONSerialization.jsonObject(with: data) as? [String: String] == ["summary": "After"])
            return reply()
        }
        if recurring {
            await #expect(throws: GoogleWriteClient.Failure.unsupported) { try await writer.apply(operation, authorizedBy: pins) {} }
        } else {
            try await writer.apply(operation, authorizedBy: pins) {}
        }
    }
}

@Test func outboxPersistsSubmissionAndRejectsStaleReplacement() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "local.sqlite3")
    let local = LocalProductivityStore(url: url)
    try local.save(.init())
    let store = GoogleOutbox(url: url)
    let original = fixtureMutation(source: .tasks, baseline: nil,
                                  desired: .task(sampleTask))
    _ = try await store.append(original, authorizedBy: pins)
    var submitted = original
    submitted.state = .sending(until: .distantFuture)
    submitted.submitted = true
    _ = try await store.replace(original, with: submitted)
    let reopened = GoogleOutbox(url: url)
    #expect(try await reopened.entries() == [submitted])
    await #expect(throws: GoogleOutbox.Failure.changed) {
        _ = try await reopened.replace(original, with: nil)
    }
    #expect(try local.load() == ProductivitySnapshot())
}

@Test func offlineCalendarReplayAcrossOutboxReopenAndLostAcknowledgement() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "local.sqlite3")
    let start = try #require(GoogleDay("2026-12-03"))
    let end = try #require(GoogleDay("2026-12-04"))
    let entry = fixtureMutation(source: .calendar, baseline: nil,
                                desired: .event(.init(title: "Offline fixture", timing: .allDay(start: start, exclusiveEnd: end))))
    let first = GoogleOutbox(url: url)
    _ = try await first.append(entry, authorizedBy: pins)
    let offline = GoogleWriteClient(accessToken: "fixture") { request in
        #expect(request.httpMethod == "GET")
        throw URLError(.notConnectedToInternet)
    }
    await #expect(throws: URLError.self) {
        try await offline.apply(entry, authorizedBy: pins) { Issue.record("Unexpected task insertion") }
    }
    let reopened = GoogleOutbox(url: url)
    let queued = try #require(try await reopened.entries().first)
    #expect(queued == entry)
    let trace = Trace()
    let reconnected = GoogleWriteClient(accessToken: "fixture") { request in
        if request.url?.path.contains("calendarList") == true { return reply(calendarList) }
        if request.httpMethod == "GET" {
            #expect(request.url?.path.hasSuffix("/" + queued.eventID) == true)
            if await trace.calls.isEmpty { return reply("", 404) }
            return reply(#"{"id":"\#(queued.eventID)","extendedProperties":{"private":{"eaveOperation":"\#(queued.eventID)"}}}"#)
        }
        #expect(request.httpMethod == "POST")
        let body = try #require(request.httpBody)
        let fields = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(fields["id"] as? String == queued.eventID)
        await trace.add("POST")
        throw URLError(.networkConnectionLost)
    }
    await #expect(throws: URLError.self) { try await reconnected.apply(queued, authorizedBy: pins) {} }
    let recoveredStore = GoogleOutbox(url: url)
    let recovered = try #require(try await recoveredStore.entries().first)
    try await reconnected.apply(recovered, authorizedBy: pins) {}
    let remaining = try await recoveredStore.replace(recovered, with: nil)
    #expect(remaining.isEmpty)
    #expect(await trace.calls == ["POST"])
}

@Test func ambiguousTaskJournalCannotReachTransportAfterOutboxReopen() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "local.sqlite3")
    let outbox = GoogleOutbox(url: url)
    let entry = fixtureMutation(source: .tasks, baseline: nil, desired: .task(sampleTask))
    _ = try await outbox.append(entry, authorizedBy: pins)
    var journaled = entry
    journaled.state = .sending(until: .distantPast)
    journaled.submitted = true
    _ = try await outbox.replace(entry, with: journaled)
    let restored = try #require(try await GoogleOutbox(url: url).entries().first)
    #expect(restored == journaled)
    let writer = GoogleWriteClient(accessToken: "fixture") { _ in
        Issue.record("Ambiguous create reached transport after relaunch")
        return reply()
    }
    await #expect(throws: GoogleWriteClient.Failure.uncertain) {
        try await writer.apply(restored, authorizedBy: pins) { Issue.record("Ambiguous create was re-journaled") }
    }
}

@Test func taskWithMismatchedPreflightIdentityCannotBePatched() async throws {
    let baseline = GoogleMutation.Version(id: "fixture", tag: "first", value: .task(sampleTask))
    var desired = sampleTask
    desired.title = "Local edit"
    let entry = fixtureMutation(source: .tasks, baseline: baseline, desired: .task(desired))
    let writer = GoogleWriteClient(accessToken: "fixture") { request in
        #expect(request.httpMethod == "GET")
        if request.url?.path.hasSuffix("/@default") == true { return reply(defaultID) }
        if request.url?.path.contains("/users/") == true { return reply(taskList) }
        return reply(#"{"id":"different","title":"Synthetic","status":"needsAction","etag":"first"}"#)
    }
    await #expect(throws: GoogleWriteClient.Failure.conflict("Google returned a different task.")) {
        try await writer.apply(entry, authorizedBy: pins) {}
    }
}

@Test func taskAndCalendarStopOnConditionalWriteRejection() async throws {
    let timing = GoogleSnapshot.Event.Timing.allDay(start: GoogleDay("2026-12-03")!, exclusiveEnd: GoogleDay("2026-12-04")!)
    var edited = sampleTask
    edited.title = "Changed"
    let task = fixtureMutation(source: .tasks, baseline: .init(id: "fixture", tag: "old", value: .task(sampleTask)),
                               desired: .task(edited))
    let calendar = fixtureMutation(source: .calendar,
                                   baseline: .init(id: "fixture", tag: "old", value: .event(.init(title: "Synthetic", timing: timing))),
                                   desired: .event(.init(title: "Changed", timing: timing)))
    let trace = Trace()
    let writer = GoogleWriteClient(accessToken: "fixture") { request in
        if request.url?.path.hasSuffix("/@default") == true { return reply(defaultID) }
        if request.url?.path.contains("/users/") == true {
            return reply(request.url?.host == "tasks.googleapis.com" ? taskList : calendarList)
        }
        if request.httpMethod == "GET" {
            if request.url?.host == "tasks.googleapis.com" {
                return reply(#"{"id":"fixture","title":"Synthetic","status":"needsAction","due":"2026-12-03T00:00:00Z","etag":"fresh"}"#)
            }
            return reply(#"{"id":"fixture","summary":"Synthetic","etag":"fresh","organizer":{"self":true},"eventType":"default","start":{"date":"2026-12-03"},"end":{"date":"2026-12-04"}}"#)
        }
        #expect(request.httpMethod == "PATCH")
        #expect(request.value(forHTTPHeaderField: "If-Match") == "fresh")
        await trace.add(request.httpMethod ?? "")
        return reply("", 412)
    }
    for operation in [task, calendar] {
        await #expect(throws: GoogleReadClient.Failure.http(412, reason: nil, retryAfter: nil)) {
            try await writer.apply(operation, authorizedBy: pins) {}
        }
    }
    #expect(await trace.calls == ["PATCH", "PATCH"])
}

@Test func personalTaskPatchAndDeleteRequireAConditionalVersion() async throws {
    let grant = try #require(GoogleWriteSelection(personalSubject: "fixture", source: .tasks,
                                                  collectionID: "personal", approvalID: UUID()))
    let trace = Trace()
    let tagged = GoogleWriteClient(accessToken: "fixture") { request in
        if request.url?.path.contains("/users/") == true { return reply(#"{"id":"personal","title":"Personal"}"#) }
        if request.httpMethod == "GET" {
            return reply(#"{"id":"fixture","title":"Synthetic","status":"needsAction","due":"2026-12-03T00:00:00Z","etag":"fresh"}"#)
        }
        #expect(request.value(forHTTPHeaderField: "If-Match") == "fresh")
        await trace.add(request.httpMethod ?? "")
        return reply("", 412)
    }
    let untagged = GoogleWriteClient(accessToken: "fixture") { request in
        #expect(request.httpMethod == "GET")
        if request.url?.path.contains("/users/") == true { return reply(#"{"id":"personal","title":"Personal"}"#) }
        return reply(#"{"id":"fixture","title":"Synthetic","status":"needsAction","due":"2026-12-03T00:00:00Z","etag":"*"}"#)
    }
    var edited = sampleTask
    edited.title = "Changed"
    let baseline = GoogleMutation.Version(id: "fixture", tag: "fresh", value: .task(sampleTask))
    let patch = GoogleMutation(subject: grant.subject, source: .tasks, collectionID: "personal", baseline: baseline,
                               desired: .task(edited), selection: grant)
    let delete = GoogleMutation(subject: grant.subject, source: .tasks, collectionID: "personal", baseline: baseline,
                                 desired: nil, selection: grant)
    for entry in [patch, delete] {
        await #expect(throws: GoogleReadClient.Failure.http(412, reason: nil, retryAfter: nil)) {
            try await tagged.apply(entry, authorizedBy: grant) {}
        }
    }
    #expect(await trace.calls == ["PATCH", "DELETE"])
    await #expect(throws: GoogleWriteClient.Failure.unsupported) { try await untagged.apply(patch, authorizedBy: grant) {} }
    await #expect(throws: GoogleWriteClient.Failure.conflict("Google changed this task before deletion.")) {
        try await untagged.apply(delete, authorizedBy: grant) {}
    }
    var unversioned = patch
    unversioned.baseline = .init(id: "fixture", tag: nil, value: .task(sampleTask))
    let noTransport = GoogleWriteClient(accessToken: "fixture") { _ in
        Issue.record("An unversioned personal mutation reached HTTP")
        return reply()
    }
    await #expect(throws: GoogleWriteClient.Failure.unsupported) {
        try await noTransport.apply(unversioned, authorizedBy: grant) {}
    }
}

@Test func knownTaskInsertRateLimitPreservesRetryAfter() async throws {
    let trace = Trace()
    let operation = fixtureMutation(source: .tasks, baseline: nil,
                                   desired: .task(sampleTask))
    let writer = GoogleWriteClient(accessToken: "fixture") { request in
        if request.url?.path.hasSuffix("/@default") == true { return reply(defaultID) }
        if request.httpMethod == "GET" { return reply(taskList) }
        await trace.add("POST")
        return .init(data: Data(), status: 429, retryAfter: "45")
    }
    await #expect(throws: GoogleReadClient.Failure.http(429, reason: nil, retryAfter: "45")) {
        try await writer.apply(operation, authorizedBy: pins) { await trace.add("persist") }
    }
    #expect(await trace.calls == ["persist", "POST"])
}

@Test func dateOnlyTaskClearUsesAnExplicitNull() async throws {
    let baseline = GoogleMutation.Version(id: "fixture", tag: "old", value: .task(sampleTask))
    var edited = sampleTask
    edited.due = nil
    let operation = fixtureMutation(source: .tasks, baseline: baseline,
                                   desired: .task(edited))
    let writer = GoogleWriteClient(accessToken: "fixture") { request in
        if request.url?.path.hasSuffix("/@default") == true { return reply(defaultID) }
        if request.url?.path.contains("/users/") == true { return reply(taskList) }
        if request.httpMethod == "GET" {
            return reply(#"{"id":"fixture","title":"Synthetic","status":"needsAction","due":"2026-12-03T00:00:00Z","etag":"old"}"#)
        }
        let data = try #require(request.httpBody)
        let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(payload?["due"] is NSNull)
        return reply(#"{"id":"fixture","title":"Synthetic","status":"needsAction"}"#)
    }
    try await writer.apply(operation, authorizedBy: pins) {}
}
