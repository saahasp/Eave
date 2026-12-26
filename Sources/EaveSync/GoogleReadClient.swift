import Foundation
import EaveDomain

public struct GoogleReadClient: Sendable {
    public struct Response: Sendable {
        public let data: Data
        public let status: Int
        public let retryAfter: String?

        public init(data: Data, status: Int, retryAfter: String? = nil) {
            self.data = data
            self.status = status
            self.retryAfter = retryAfter
        }
    }

    public enum Failure: Error, Equatable {
        case http(Int, reason: String?, retryAfter: String?)
        case invalidResponse
    }

    public typealias Transport = @Sendable (URLRequest) async throws -> Response

    private struct Page<Item: Decodable>: Decodable {
        let items: [Item]?
        let nextPageToken: String?
        let nextSyncToken: String?
    }

    struct Collection: Decodable {
        let id: String
        let title: String?
        let summary: String?
        let summaryOverride: String?
        let primary: Bool?
        let accessRole: String?
        let backgroundColor: String?
        let timeZone: String?
    }

    struct TaskRecord: Decodable {
        struct Assignment: Decodable {}
        let id: String
        let title: String?
        let status: String?
        let completed: String?
        let due: String?
        let deleted: Bool?
        let etag: String?
        let assignmentInfo: Assignment?
        let notes: String?
        let parent: String?
        let position: String?
    }

    private struct Identifier: Decodable { let id: String }

    struct EventRecord: Decodable {
        struct Marker: Decodable { let `private`: [String: String]? }
        struct Organizer: Decodable {
            let isSelf: Bool?
            enum CodingKeys: String, CodingKey { case isSelf = "self" }
        }
        struct Attendee: Decodable {}
        struct Boundary: Decodable {
            let date: String?
            let dateTime: String?
            let timeZone: String?

            func instant(defaultZone: String?) -> Date? {
                guard let dateTime else { return nil }
                let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
                if let instant = (try? Date(dateTime, strategy: fractional))
                    ?? (try? Date(dateTime, strategy: .iso8601)) {
                    return instant
                }
                guard let zone = (timeZone ?? defaultZone).flatMap(TimeZone.init(identifier:)) else { return nil }
                let local = Date.ISO8601FormatStyle(timeZone: zone).year().month().day()
                return (try? Date(dateTime, strategy: local.time(includingFractionalSeconds: true)))
                    ?? (try? Date(dateTime, strategy: local.time(includingFractionalSeconds: false)))
            }
        }
        let id: String
        let summary: String?
        let location: String?
        let htmlLink: String?
        struct Conference: Decodable {
            struct Entry: Decodable {
                let entryPointType: String?
                let uri: String?
            }
            let entryPoints: [Entry]?
        }
        let hangoutLink: String?
        let conferenceData: Conference?
        let transparency: String?
        let status: String?
        let start: Boundary?
        let end: Boundary?
        let recurringEventId: String?
        let recurrence: [String]?
        let attendees: [Attendee]?
        let attendeesOmitted: Bool?
        let organizer: Organizer?
        let eventType: String?
        let locked: Bool?
        let etag: String?
        let extendedProperties: Marker?

        var editable: Bool {
            status != "cancelled" && recurringEventId == nil && (recurrence?.isEmpty ?? true)
                && (attendees?.isEmpty ?? true) && attendeesOmitted != true && locked != true
                && organizer?.isSelf == true && eventType == "default"
        }

        func projected(calendarZone: String?) throws -> GoogleSnapshot.Event? {
            guard status != "cancelled" else { return nil }
            let timing: GoogleSnapshot.Event.Timing
            if let from = start?.date.flatMap(GoogleDay.init), let to = end?.date.flatMap(GoogleDay.init), from < to {
                timing = .allDay(start: from, exclusiveEnd: to)
            } else if let from = start?.instant(defaultZone: calendarZone),
                      let to = end?.instant(defaultZone: start?.timeZone ?? calendarZone), from <= to {
                timing = .timed(start: from, end: to, timeZone: start?.timeZone ?? calendarZone)
            } else {
                throw Failure.invalidResponse
            }
            return .init(id: id, title: summary ?? "Busy", timing: timing, recurringID: recurringEventId,
                         tag: etag, editable: editable, location: location, htmlLink: htmlLink, blocksAvailability: transparency != "transparent",
                         meetingLink: hangoutLink ?? conferenceData?.entryPoints?.first { $0.entryPointType == "video" }?.uri)
        }

    }

    private struct ErrorBody: Decodable {
        struct Details: Decodable {
            struct Reason: Decodable { let reason: String? }
            let errors: [Reason]?
        }
        let error: Details
    }

    private let token: String
    private let send: Transport

    public init(accessToken: String, send: @escaping Transport) {
        token = accessToken
        self.send = send
    }

    /// Paging and decoding run on the concurrent executor, never on the caller's actor.
    @concurrent
    public func pull(
        _ source: GoogleSource, previous: GoogleSnapshot?, now: Date, zone: TimeZone, excluded: Set<String> = []
    ) async throws -> GoogleSnapshot {
        switch source {
        case .tasks: try await tasks(previous: previous, now: now, excluded: excluded)
        case .calendar: try await calendar(previous: previous, now: now, zone: zone, excluded: excluded)
        }
    }

    private func tasks(previous: GoogleSnapshot?, now: Date, excluded: Set<String>) async throws -> GoogleSnapshot {
        let host = "tasks.googleapis.com"
        let (lists, _) = try await pages(Collection.self, host: host, path: "/tasks/v1/users/@me/lists", query: [
            "maxResults": "100", "fields": "nextPageToken,items(id,title)",
        ])
        let since = previous.flatMap { snapshot -> Date? in
            guard snapshot.taskDetailProjection == true, let full = snapshot.lastFullTaskSync, now >= snapshot.syncedAt,
                  now.timeIntervalSince(full) < 86_400,
                  !snapshot.taskLists.contains(where: { $0.items.contains { $0.tag == nil } }) else { return nil }
            return snapshot.syncedAt.addingTimeInterval(-300)
        }
        let existing = keyed(previous?.taskLists ?? [])
        var result = GoogleSnapshot(syncedAt: now)
        result.taskDetailProjection = true
        result.lastFullTaskSync = since == nil ? now : previous?.lastFullTaskSync

        result.excludedCollectionIDs = excluded
        for list in lists {
            if excluded.contains(list.id) {
                result.taskLists.append(.init(id: list.id, title: list.title ?? "", items: []))
                continue
            }
            let old = previous?.excludedCollectionIDs?.contains(list.id) == true ? nil : existing[list.id]
            var query = [
                "maxResults": "100", "showHidden": "true", "showCompleted": "true", "showDeleted": "true",
                "fields": "nextPageToken,items(id,title,status,completed,due,deleted,etag,notes,parent,position,assignmentInfo)",
            ]
            if let since, old != nil { query["updatedMin"] = since.ISO8601Format() }
            let records: [TaskRecord]
            do {
                (records, _) = try await pages(TaskRecord.self, host: host,
                                             path: "/tasks/v1/lists/\(segment(list.id))/tasks", query: query)
            } catch Failure.http(404, _, _) {
                continue
            }
            var items = query["updatedMin"] == nil ? [:] : keyed(old?.items ?? [])
            for record in records {
                if record.deleted == true {
                    items.removeValue(forKey: record.id)
                } else {
                    let due = record.due.flatMap { GoogleDay(String($0.prefix(10))) }
                    items[record.id] = .init(id: record.id, title: record.title ?? "",
                                             completed: record.status == "completed", due: due, tag: record.etag,
                                             notes: record.notes?.isEmpty == false ? record.notes : nil,
                                             parentID: record.parent, position: record.position, assigned: record.assignmentInfo != nil,
                                             completedAt: record.completed.flatMap { timestamp in
                                                 (try? Date(timestamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
                                                     ?? (try? Date(timestamp, strategy: .iso8601))
                                             })
                }
            }
            result.taskLists.append(.init(id: list.id, title: list.title ?? "", items: items.values.sorted { $0.id < $1.id }))
        }
        return result
    }

    private func calendar(previous: GoogleSnapshot?, now: Date, zone: TimeZone, excluded: Set<String>) async throws -> GoogleSnapshot {
        let host = "www.googleapis.com"
        let (lists, _) = try await pages(Collection.self, host: host, path: "/calendar/v3/users/me/calendarList", query: [
            "maxResults": "250", "minAccessRole": "reader",
            "fields": "nextPageToken,items(id,summary,summaryOverride,accessRole,timeZone,backgroundColor,primary)",
        ])
        var local = Calendar(identifier: .gregorian)
        local.timeZone = zone
        local.firstWeekday = 2
        guard let week = local.dateInterval(of: .weekOfYear, for: now)?.start,
              let minimum = local.date(byAdding: .weekOfYear, value: -8, to: week),
              let maximum = local.date(byAdding: .weekOfYear, value: 16, to: week),
              let lastDay = local.date(byAdding: .day, value: -1, to: maximum) else { throw Failure.invalidResponse }
        let coverage = GoogleDay(minimum, in: zone)...GoogleDay(lastDay, in: zone)
        let existing = keyed(previous?.calendars ?? [])
        var result = GoogleSnapshot(syncedAt: now)
        result.agendaDay = GoogleDay(now, in: zone)
        result.expandedAgendaCoverage = coverage
        result.agendaTimeZone = zone.identifier
        result.excludedCollectionIDs = excluded
        for list in lists {
            if excluded.contains(list.id) {
                result.calendars.append(.init(id: list.id, title: list.summaryOverride ?? list.summary ?? "",
                                              accessRole: list.accessRole ?? "", timeZone: list.timeZone,
                                              cursor: "", events: [], color: list.backgroundColor, primary: list.primary))
                continue
            }
            let old = previous?.excludedCollectionIDs?.contains(list.id) == true ? nil : existing[list.id]
            let path = "/calendar/v3/calendars/\(segment(list.id))/events"
            var checkpoint = [
                "maxResults": "2500", "singleEvents": "false", "showDeleted": "true",
                "fields": "nextPageToken,nextSyncToken,items(id)",
            ]
            checkpoint["syncToken"] = old?.cursor
            let changes: [Identifier]
            let cursor: String?
            var rebuilding = old == nil || old?.accessRole != list.accessRole || old?.timeZone != list.timeZone
                || previous?.expandedAgendaCoverage != coverage || previous?.agendaTimeZone != zone.identifier
                || old?.events.contains(where: { $0.editable == nil || $0.blocksAvailability == nil }) == true
            do {
                do {
                    (changes, cursor) = try await pages(Identifier.self, host: host, path: path, query: checkpoint)
                } catch Failure.http(410, _, _) where old != nil {
                    checkpoint.removeValue(forKey: "syncToken")
                    (changes, cursor) = try await pages(Identifier.self, host: host, path: path, query: checkpoint)
                    rebuilding = true
                }
                guard let cursor, !cursor.isEmpty else { throw Failure.invalidResponse }
                let events: [GoogleSnapshot.Event]
                if rebuilding || !changes.isEmpty {
                    let (records, _) = try await pages(EventRecord.self, host: host, path: path, query: [
                        "maxResults": "2500", "singleEvents": "true",
                        "timeMin": minimum.ISO8601Format(), "timeMax": maximum.ISO8601Format(),
                        "fields": "nextPageToken,items(id,summary,location,htmlLink,hangoutLink,conferenceData(entryPoints(entryPointType,uri)),transparency,status,start,end,recurringEventId,recurrence,attendees(self),attendeesOmitted,organizer(self),eventType,locked,etag)",
                    ])
                    var byID: [String: GoogleSnapshot.Event] = [:]
                    for record in records {
                        byID[record.id] = try record.projected(calendarZone: list.timeZone)
                    }
                    events = byID.values.sorted { $0.id < $1.id }
                } else {
                    events = old?.events ?? []
                }
                result.calendars.append(.init(id: list.id, title: list.summaryOverride ?? list.summary ?? "",
                                              accessRole: list.accessRole ?? "", timeZone: list.timeZone,
                                              cursor: cursor, events: events, color: list.backgroundColor, primary: list.primary))
            } catch Failure.http(404, _, _) {
                continue
            } catch Failure.http(403, "forbidden", _) {
                continue
            }
        }
        return result
    }

    func pages<Item: Decodable>(
        _ type: Item.Type, host: String, path: String, query: [String: String]
    ) async throws -> ([Item], String?) {
        var items: [Item] = []
        var pageToken: String?
        var seen: Set<String> = []
        repeat {
            try Task.checkCancellation()
            var parameters = query
            parameters["pageToken"] = pageToken
            let data = try await request(host: host, path: path, query: parameters)
            let page = try JSONDecoder().decode(Page<Item>.self, from: data)
            items.append(contentsOf: page.items ?? [])
            guard let next = page.nextPageToken else { return (items, page.nextSyncToken) }
            guard !next.isEmpty, seen.insert(next).inserted else { throw Failure.invalidResponse }
            pageToken = next
        } while pageToken != nil
        throw Failure.invalidResponse
    }

    func request(
        host: String, path: String, query: [String: String] = [:],
        method: String = "GET", body: Data? = nil, matching tag: String? = nil
    ) async throws -> Data {
        var url = URLComponents()
        url.scheme = "https"
        url.host = host
        url.percentEncodedPath = path
        if !query.isEmpty {
            url.queryItems = query.sorted { $0.key < $1.key }.map { .init(name: $0.key, value: $0.value) }
        }
        guard let target = url.url else { throw Failure.invalidResponse }
        var request = URLRequest(url: target, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let tag { request.setValue(tag, forHTTPHeaderField: "If-Match") }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let response = try await send(request)
        guard (200..<300).contains(response.status) else {
            let reason = (try? JSONDecoder().decode(ErrorBody.self, from: response.data))?.error.errors?.first?.reason
            throw Failure.http(response.status, reason: reason, retryAfter: response.retryAfter)
        }
        return response.data
    }

    func segment(_ value: String) -> String {
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_~")
        return value.addingPercentEncoding(withAllowedCharacters: safe)!
    }

    private func keyed<Item: Identifiable>(_ items: [Item]) -> [Item.ID: Item] {
        Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    }
}
