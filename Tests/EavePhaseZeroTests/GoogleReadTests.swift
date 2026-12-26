import Foundation
import EaveDomain
import EavePersistence
import EavePlatform
import EaveSync
import Testing

private let utc = TimeZone(secondsFromGMT: 0)!
private let sampleTime = Date(timeIntervalSince1970: 1_790_000_000)

private func parameters(_ request: URLRequest) throws -> [String: String] {
    let url = try #require(request.url)
    #expect(request.httpMethod == "GET")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
    return Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems ?? []).compactMap { item in item.value.map { (item.name, $0) } })
}

private func response(_ json: String, status: Int = 200) -> GoogleReadClient.Response {
    .init(data: Data(json.utf8), status: status)
}

@Test func taskPaginationWatermarkAndRemovals() async throws {
    let initial = GoogleReadClient(accessToken: "fixture") { request in
        let query = try parameters(request)
        switch request.url?.path {
        case "/tasks/v1/users/@me/lists":
            return query["pageToken"] == "lists-2"
                ? response(#"{"items":[{"id":"removed","title":"Removed"}]}"#)
                : response(#"{"nextPageToken":"lists-2","items":[{"id":"list","title":"Example"}]}"#)
        case "/tasks/v1/lists/list/tasks":
            #expect(query["showHidden"] == "true")
            #expect(query["showCompleted"] == "true")
            #expect(query["showDeleted"] == "true")
            #expect(query["updatedMin"] == nil)
            return query["pageToken"] == "tasks-2"
                ? response(#"{"items":[{"id":"delete-me","title":"Remove","etag":"v1"}]}"#)
                : response(#"{"nextPageToken":"tasks-2","items":[{"id":"keep","title":"Due","status":"completed","completed":"2026-09-28T14:30:00.123Z","etag":"v1","due":"2026-09-27T00:00:00.000Z"}]}"#)
        case "/tasks/v1/lists/removed/tasks":
            return response("{}")
        default:
            throw GoogleReadClient.Failure.invalidResponse
        }
    }
    let first = try await initial.pull(.tasks, previous: nil, now: sampleTime, zone: utc)
    #expect(first.taskLists.map(\.id) == ["list", "removed"])
    #expect(first.taskLists.first?.items.count == 2)
    let update = GoogleReadClient(accessToken: "fixture") { request in
        let query = try parameters(request)
        if request.url?.path == "/tasks/v1/users/@me/lists" {
            return response(#"{"items":[{"id":"list","title":"Renamed"}]}"#)
        }
        #expect(query["updatedMin"] == sampleTime.addingTimeInterval(-300).ISO8601Format())
        return response(#"{"items":[{"id":"delete-me","deleted":true}]}"#)
    }
    let next = try await update.pull(.tasks, previous: first, now: sampleTime.addingTimeInterval(600), zone: utc)
    let list = try #require(next.taskLists.first)
    #expect(next.taskLists.count == 1)
    #expect(list.title == "Renamed")
    #expect(list.items.map(\.id) == ["keep"])
    #expect(list.items.first?.due?.rawValue == "2026-09-27")
    #expect(list.items.first?.completed == true)
    #expect(list.items.first?.completedAt == (try Date("2026-09-28T14:30:00.123Z", strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))))
    #expect(next.lastFullTaskSync == sampleTime)
}

@Test func calendarRebuildsExpiredCursorAndDecodesExpandedEvents() async throws {
    let before = GoogleSnapshot.CalendarList(id: "calendar", title: "Old", accessRole: "owner", timeZone: "UTC",
                                             cursor: "expired", events: [])
    var saved = GoogleSnapshot(syncedAt: sampleTime)
    saved.calendars = [before]
    let client = GoogleReadClient(accessToken: "fixture") { request in
        let query = try parameters(request)
        if request.url?.path == "/calendar/v3/users/me/calendarList" {
            return response(#"{"items":[{"id":"calendar","summary":"Example","accessRole":"owner","timeZone":"UTC"}]}"#)
        }
        if query["syncToken"] == "expired" {
            #expect(query["timeMin"] == nil)
            return response("{}", status: 410)
        }
        if query["singleEvents"] == "false" {
            return query["pageToken"] == "cursor-page"
                ? response(#"{"nextSyncToken":"new-cursor","items":[{"id":"master"}]}"#)
                : response(#"{"nextPageToken":"cursor-page"}"#)
        }
        #expect(query["singleEvents"] == "true")
        #expect(query["timeMin"] != nil)
        #expect(query["timeMax"] != nil)
        return query["pageToken"] == "event-page"
            ? response(#"{"items":[{"id":"timed","start":{"dateTime":"2026-09-22T09:00:00.125-04:00","timeZone":"America/New_York"},"end":{"dateTime":"2026-09-22T10:00:00"}},{"id":"cancelled","status":"cancelled"}]}"#)
            : response(#"{"nextPageToken":"event-page","items":[{"id":"all-day","recurringEventId":"master","start":{"date":"2026-09-22"},"end":{"date":"2026-09-24"}}]}"#)
    }
    let result = try await client.pull(.calendar, previous: saved, now: sampleTime, zone: utc)
    let calendar = try #require(result.calendars.first)
    #expect(calendar.cursor == "new-cursor")
    #expect(calendar.events.map(\.id) == ["all-day", "timed"])
    let event = try #require(calendar.events.first)
    #expect(event.recurringID == "master")
    guard case .allDay(let start, let end) = event.timing else {
        Issue.record("Expected date-only timing")
        return
    }
    #expect(start.rawValue == "2026-09-22")
    #expect(end.rawValue == "2026-09-24")
    guard case .timed(let hour, let finish, let zone) = calendar.events[1].timing else {
        Issue.record("Expected timed event")
        return
    }
    let expectedStart = try Date("2026-09-22T13:00:00.125Z",
                                 strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    #expect(hour == expectedStart)
    #expect(finish.timeIntervalSince(hour) == 3599.875)
    #expect(zone == "America/New_York")
}

@Test func emptyCalendarDeltaReusesAgendaAndReconcilesMembership() async throws {
    var cached = GoogleSnapshot(syncedAt: sampleTime)
    cached.agendaDay = GoogleDay(sampleTime, in: utc)
    cached.agendaTimeZone = utc.identifier
    var weekCalendar = Calendar(identifier: .gregorian)
    weekCalendar.firstWeekday = 2
    weekCalendar.timeZone = utc
    let week = try #require(weekCalendar.dateInterval(of: .weekOfYear, for: sampleTime)?.start)
    let anchor = GoogleDay(week, in: utc)
    let first = try #require(anchor.adding(days: -56))
    let last = try #require(anchor.adding(days: 111))
    cached.expandedAgendaCoverage = first...last
    let event = GoogleSnapshot.Event(id: "cached", title: "Demo", timing: .timed(start: sampleTime, end: sampleTime,
                                                                               timeZone: nil), recurringID: nil, editable: false, blocksAvailability: true)
    cached.calendars = [
        .init(id: "calendar", title: "Existing", accessRole: "reader", timeZone: "UTC", cursor: "previous", events: [event]),
        .init(id: "removed", title: "Removed", accessRole: "reader", timeZone: "UTC", cursor: "previous", events: []),
    ]
    let client = GoogleReadClient(accessToken: "fixture") { request in
        let query = try parameters(request)
        if request.url?.path == "/calendar/v3/users/me/calendarList" {
            return response(#"{"items":[{"id":"calendar","summary":"Existing","accessRole":"reader","timeZone":"UTC"}]}"#)
        }
        #expect(request.url?.path == "/calendar/v3/calendars/calendar/events")
        #expect(query["singleEvents"] == "false")
        #expect(query["syncToken"] == "previous")
        return response(#"{"nextSyncToken":"next"}"#)
    }
    let result = try await client.pull(.calendar, previous: cached, now: week.addingTimeInterval(86_400), zone: utc)
    #expect(result.expandedAgendaCoverage == cached.expandedAgendaCoverage)
    #expect(result.calendars.map(\.id) == ["calendar"])
    #expect(result.calendars.first?.events.map(\.id) == ["cached"])
    #expect(result.calendars.first?.cursor == "next")
}

@Test func laterPageFailureLeavesPersistentSnapshotAndConnectionIsolation() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let connection = UUID()
    let snapshot = GoogleSnapshot(syncedAt: sampleTime)
    try await GoogleCache(directory: folder).save(snapshot, for: .tasks, connection: connection)

    let client = GoogleReadClient(accessToken: "fixture") { request in
        let query = try parameters(request)
        if query["pageToken"] == "failed" {
            return .init(data: Data(), status: 429, retryAfter: "60")
        }
        return response(#"{"nextPageToken":"failed","items":[{"id":"list"}]}"#)
    }
    await #expect(throws: GoogleReadClient.Failure.http(429, reason: nil, retryAfter: "60")) {
        try await client.pull(.tasks, previous: snapshot, now: sampleTime.addingTimeInterval(10), zone: utc)
    }
    let reopened = GoogleCache(directory: folder)
    #expect(try await reopened.load(.tasks, connection: connection)?.syncedAt == sampleTime)
    #expect(try await reopened.load(.tasks, connection: UUID()) == nil)
    try await reopened.remove(.tasks)
    try await reopened.remove(.tasks)
    #expect(try await reopened.load(.tasks, connection: connection) == nil)
}

@Test func grantsRequireBothCalendarReadScopesAndKeepTokenExpiry() async throws {
    let scopes = GoogleSource.calendar.productReadScopes
    let request = try OAuthAuthorization(clientID: "fixture", scopes: scopes, port: 8080)
    let result = try await request.exchange("code", desktopSecret: "fixture") { _ in
        let reply = #"{"access_token":"access","refresh_token":"refresh","token_type":"Bearer","expires_in":3600,"scope":"\#(scopes.reversed().joined(separator: " "))"}"#
        return (Data(reply.utf8), 200)
    }
    #expect(result.expiresIn == 3600)
    #expect(GoogleDay("2026-02-30") == nil)
    #expect(GoogleDay("2028-02-29") != nil)
}

@Test func calendarDayKeepsExclusiveEndsAndMidnightEventsAcrossDST() throws {
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let start = try Date("2026-03-08T05:00:00Z", strategy: .iso8601)
    let interval = try #require(calendar.dateInterval(of: .day, for: start))
    let civil = GoogleDay(start, in: zone)
    let tomorrow = try #require(civil.adding(days: 1))
    let yesterday = try #require(civil.adding(days: -1))
    typealias Timing = GoogleSnapshot.Event.Timing

    #expect(interval.duration == 23 * 3600)
    #expect(Timing.allDay(start: yesterday, exclusiveEnd: tomorrow).overlaps(interval, civilDay: civil))
    #expect(!Timing.allDay(start: yesterday, exclusiveEnd: civil).overlaps(interval, civilDay: civil))
    #expect(Timing.timed(start: start, end: start, timeZone: nil).overlaps(interval, civilDay: civil))
    #expect(!Timing.timed(start: interval.end, end: interval.end, timeZone: nil).overlaps(interval, civilDay: civil))
    #expect(!Timing.timed(start: start.addingTimeInterval(-60), end: start, timeZone: nil).overlaps(interval, civilDay: civil))
    #expect(Timing.timed(start: start.addingTimeInterval(-60), end: start.addingTimeInterval(60), timeZone: nil)
        .overlaps(interval, civilDay: civil))

    var snapshot = GoogleSnapshot(syncedAt: start)
    #expect(snapshot.agendaCoverage == nil)
    snapshot.agendaDay = civil
    let first = try #require(civil.adding(days: -7))
    let last = try #require(civil.adding(days: 30))
    #expect(snapshot.agendaCoverage == first...last)
    #expect(snapshot.containsAgendaDay(first))
    #expect(snapshot.containsAgendaDay(last))
    #expect(!snapshot.containsAgendaDay(tomorrow.adding(days: 30)!))
}

@Test func calendarOverlapLanesReuseSpaceWithoutSplittingConnectedGroups() {
    let offsets = [(0, 20), (5, 10), (7, 15), (15, 22), (22, 28)]
    let intervals = offsets.map { start, end in
        DateInterval(start: sampleTime.addingTimeInterval(Double(start) * 60), duration: Double(end - start) * 60)
    }
    let placements = CalendarLanes.pack(intervals)
    #expect(placements.map(\.lane) == [0, 1, 2, 1, 0])
    #expect(placements.map(\.laneCount) == [3, 3, 3, 3, 1])
}

@Test func studyGapSkipsMergedBusyIntervalsAndRespectsTheWindow() {
    let start = Date(timeIntervalSince1970: 0)
    func interval(_ first: TimeInterval, _ last: TimeInterval) -> DateInterval {
        .init(start: start.addingTimeInterval(first), end: start.addingTimeInterval(last))
    }
    let busy = [interval(1500, 2400), interval(-100, 1800), interval(4300, 4500)]
    #expect(CalendarLanes.firstGap(in: interval(0, 4500), occupied: busy, duration: 1800) == interval(2400, 4200))
    #expect(CalendarLanes.firstGap(in: interval(0, 4150), occupied: busy, duration: 1800) == nil)
}

@Test func calendarAccountCacheNamespacesCannotReadOrDeleteEachOthersRecords() async throws {
    let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: path) }
    let first = GoogleCache(directory: path, namespace: UUID())
    let second = GoogleCache(directory: path, namespace: UUID())
    let legacy = GoogleCache(directory: path)
    let connection = UUID()
    let snapshot = GoogleSnapshot(syncedAt: sampleTime)
    try await first.save(snapshot, for: .calendar, connection: connection)
    try await legacy.save(snapshot, for: .calendar, connection: connection)
    #expect(try await second.load(.calendar, connection: connection) == nil)
    #expect(try await first.load(.calendar, connection: UUID()) == nil)
    try await second.remove(.calendar)
    #expect(try await first.load(.calendar, connection: connection)?.syncedAt == sampleTime)
    #expect(try await legacy.load(.calendar, connection: connection)?.syncedAt == sampleTime)
}

@Test func notchTaskBadgeDistinguishesUnavailableAndRolloverFromOpenTasks() throws {
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    let before = try Date("2026-12-04T04:59:00Z", strategy: .iso8601)
    let after = before.addingTimeInterval(120)
    let today = GoogleDay(before, in: zone)
    let tomorrow = GoogleDay(after, in: zone)
    let overdue = try #require(today.adding(days: -1))
    let items: [GoogleSnapshot.TaskItem] = [
        .init(id: "today", title: "Synthetic due today", completed: false, due: today),
        .init(id: "done", title: "Synthetic complete", completed: true, due: today),
        .init(id: "earlier", title: "Synthetic overdue", completed: false, due: overdue),
        .init(id: "undated", title: "Synthetic undated", completed: false, due: nil),
    ]
    let enabled = [GoogleSnapshot.TaskList(id: "list", title: "Fixture", items: items)]
    #expect(today.rawValue == "2026-12-03")
    #expect(tomorrow.rawValue == "2026-12-04")
    #expect(NotchTaskBadge(lists: nil, today: today) == .unavailable)
    #expect(NotchTaskBadge(lists: [], today: today) == .openToday(0))
    #expect(NotchTaskBadge(lists: enabled, today: today) == .openToday(1))
    #expect(NotchTaskBadge(lists: enabled, today: tomorrow) == .openToday(0))
    #expect(NotchTaskDueChoice.today.day(at: before, in: zone) == today)
    #expect(NotchTaskDueChoice.today.day(at: after, in: zone) == tomorrow)
    #expect(NotchTaskDueChoice.undated.day(at: after, in: zone) == nil)
}
