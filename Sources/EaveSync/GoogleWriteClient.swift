import Foundation
import EaveDomain

public struct GoogleWriteClient: Sendable {
    public struct Identity: Decodable, Sendable {
        public let sub: String
        public let email: String
        public let email_verified: Bool
    }

    public enum Failure: Error, Equatable {
        case outsideTestCollection, unsupported, conflict(String), uncertain, rejectedValue
    }

    public struct Candidate: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let source: GoogleSource
    }

    public struct Candidates: Sendable {
        public let taskListIDs: [String]
        public let calendarIDs: [String]
        public let personalCollections: [Candidate]
    }

    private let api: GoogleReadClient

    public init(accessToken: String, send: @escaping GoogleReadClient.Transport) {
        api = GoogleReadClient(accessToken: accessToken, send: send)
    }

    public func identity() async throws -> Identity {
        let data = try await api.request(host: "openidconnect.googleapis.com", path: "/v1/userinfo")
        return try JSONDecoder().decode(Identity.self, from: data)
    }

    public func candidates() async throws -> Candidates {
        async let defaultList = defaultTaskListID()
        async let lists = api.pages(GoogleReadClient.Collection.self, host: "tasks.googleapis.com",
                                    path: "/tasks/v1/users/@me/lists", query: [
                                        "maxResults": "1000", "fields": "nextPageToken,items(id,title)",
                                    ])
        async let calendars = api.pages(GoogleReadClient.Collection.self, host: "www.googleapis.com",
                                        path: "/calendar/v3/users/me/calendarList", query: [
                                            "maxResults": "250", "minAccessRole": "owner",
                                            "fields": "nextPageToken,items(id,summary,accessRole,primary)",
                                        ])
        let (defaultID, (taskLists, _), (calendarLists, _)) = try await (defaultList, lists, calendars)
        let name = GoogleSource.testCollectionTitle
        let taskTargets = taskLists.filter { GoogleWriteSelection.isConcreteID($0.id) }
        let calendarTargets = calendarLists.filter { $0.accessRole == "owner" && GoogleWriteSelection.isConcreteID($0.id) }
        let personal = taskTargets.map { Candidate(id: $0.id, title: $0.title ?? "Untitled list", source: .tasks) }
            + calendarTargets.map { Candidate(id: $0.id, title: $0.summary ?? "Untitled calendar", source: .calendar) }
        return .init(taskListIDs: Set(taskTargets.filter { $0.title == name && $0.id != defaultID }.map(\.id)).sorted(),
                     calendarIDs: Set(calendarTargets.filter { $0.summary == name && $0.primary != true }.map(\.id)).sorted(),
                     personalCollections: personal)
    }

    public func verifySelection(_ selection: GoogleWriteSelection) async throws {
        guard !selection.isPersonal else { throw Failure.outsideTestCollection }
        try await validate(source: .tasks, collectionID: selection.taskListID)
        try await validate(source: .calendar, collectionID: selection.calendarID)
    }

    /// Called before any HTTP request using a queued mutation.
    public func apply(
        _ operation: GoogleMutation, authorizedBy selection: GoogleWriteSelection,
        beforeTaskInsert: @Sendable () async throws -> Void
    ) async throws {
        guard selection.allows(operation) else { throw Failure.outsideTestCollection }
        if let baseline = operation.baseline {
            guard GoogleWriteSelection.isConcreteID(baseline.id),
                  !selection.isPersonal || GoogleMutation.Version.usableWriteTag(baseline.tag) != nil else {
                throw Failure.unsupported
            }
        }
        // A persisted submission is evidence that Google may already have created the task.
        if operation.isTaskCreate, operation.submitted { throw Failure.uncertain }
        try await validate(source: operation.source, collectionID: operation.collectionID, personal: selection.isPersonal)
        let id = api.segment(operation.collectionID)
        switch operation.source {
        case .tasks:
            try await applyTask(operation, root: "/tasks/v1/lists/\(id)/tasks",
                                requiresConditionalUpdate: selection.isPersonal, beforeInsert: beforeTaskInsert)
        case .calendar:
            try await applyEvent(operation, root: "/calendar/v3/calendars/\(id)/events")
        }
    }

    private func defaultTaskListID() async throws -> String {
        let data = try await api.request(host: "tasks.googleapis.com", path: "/tasks/v1/users/@me/lists/@default",
                                         query: ["fields": "id"])
        let id = try JSONDecoder().decode(GoogleReadClient.Collection.self, from: data).id
        guard GoogleWriteSelection.isConcreteID(id) else { throw Failure.outsideTestCollection }
        return id
    }

    private func validate(source: GoogleSource, collectionID: String, personal: Bool = false) async throws {
        guard GoogleWriteSelection.isConcreteID(collectionID) else { throw Failure.outsideTestCollection }
        let id = api.segment(collectionID)
        let data: Data
        do {
            switch source {
            case .tasks:
                if !personal, try await defaultTaskListID() == collectionID { throw Failure.outsideTestCollection }
                data = try await api.request(host: "tasks.googleapis.com", path: "/tasks/v1/users/@me/lists/\(id)",
                                             query: ["fields": "id,title"])
            case .calendar:
                data = try await api.request(host: "www.googleapis.com", path: "/calendar/v3/users/me/calendarList/\(id)",
                                             query: ["fields": "id,summary,accessRole,primary"])
            }
        } catch GoogleReadClient.Failure.http(404, _, _) {
            throw Failure.outsideTestCollection
        }
        let target = try JSONDecoder().decode(GoogleReadClient.Collection.self, from: data)
        guard target.id == collectionID else { throw Failure.outsideTestCollection }
        switch source {
        case .tasks:
            guard personal || target.title == GoogleSource.testCollectionTitle else { throw Failure.outsideTestCollection }
        case .calendar:
            guard target.accessRole == "owner",
                  personal || (target.summary == GoogleSource.testCollectionTitle && target.primary != true) else { throw Failure.outsideTestCollection }
        }
    }

    private func applyTask(
        _ operation: GoogleMutation, root: String, requiresConditionalUpdate: Bool,
        beforeInsert: @Sendable () async throws -> Void
    ) async throws {
        let host = "tasks.googleapis.com"
        let desired = try fields(operation.desired, task: true)
        if operation.isTaskCreate, case .task(let task) = desired {
            var query: [String: String] = [:]
            if let parentID = task.parentID {
                let parent = try await read(GoogleReadClient.TaskRecord.self, host: host, path: root + "/" + api.segment(parentID))
                guard let parent, parent.id == parentID, parent.deleted != true, parent.assignmentInfo == nil,
                      parent.parent == nil else { throw Failure.conflict("The parent task is unavailable or cannot have subtasks.") }
                query["parent"] = parentID
            }
            var payload: [String: Any] = ["title": task.title, "status": task.completed ? "completed" : "needsAction"]
            if let due = task.due { payload["due"] = due.rawValue + "T00:00:00Z" }
            if let notes = task.notes { payload["notes"] = notes }
            let body = try JSONSerialization.data(withJSONObject: payload)
            try await beforeInsert()
            do {
                _ = try await api.request(host: host, path: root, query: query, method: "POST", body: body)
            } catch GoogleReadClient.Failure.http(let status, let reason, let retry) where (400..<500).contains(status) && status != 408 {
                throw GoogleReadClient.Failure.http(status, reason: reason, retryAfter: retry)
            } catch {
                throw Failure.uncertain
            }
            return
        }
        guard let baseline = operation.baseline, case .task(let original) = baseline.value else { throw Failure.unsupported }
        let path = root + "/" + api.segment(baseline.id)
        let record = try await read(GoogleReadClient.TaskRecord.self, host: host, path: path)
        guard let record, record.deleted != true else {
            if operation.isDelete { return }
            throw Failure.conflict("Google deleted this task.")
        }
        guard record.id == baseline.id else { throw Failure.conflict("Google returned a different task.") }
        guard record.assignmentInfo == nil else { throw Failure.unsupported }
        let latest = taskValue(record)

        if operation.isDelete {
            guard let tag = GoogleMutation.Version.usableWriteTag(baseline.tag), tag == record.etag, original == latest else {
                throw Failure.conflict("Google changed this task before deletion.")
            }
            try await delete(host: host, path: path, tag: tag)
            return
        }
        guard case .task(let task) = desired, task.parentID == original.parentID else { throw Failure.unsupported }
        var patch: [String: Any] = [:]
        if try changes(original.title, task.title, latest.title) { patch["title"] = task.title }
        if try changes(original.completed, task.completed, latest.completed) {
            patch["status"] = task.completed ? "completed" : "needsAction"
        }
        if try changes(original.due, task.due, latest.due) {
            if let due = task.due { patch["due"] = due.rawValue + "T00:00:00Z" }
            else { patch["due"] = NSNull() }
        }
        if try changes(original.notes, task.notes, latest.notes) { patch["notes"] = task.notes ?? "" }
        guard !patch.isEmpty else { return }
        let tag = GoogleMutation.Version.usableWriteTag(record.etag)
        if requiresConditionalUpdate, tag == nil { throw Failure.unsupported }
        let data = try await api.request(host: host, path: path, method: "PATCH",
                                         body: JSONSerialization.data(withJSONObject: patch), matching: tag)
        let recordAfterPatch = try JSONDecoder().decode(GoogleReadClient.TaskRecord.self, from: data)
        let saved = taskValue(recordAfterPatch)
        guard recordAfterPatch.id == baseline.id,
              (patch["title"] == nil || saved.title == task.title),
              (patch["status"] == nil || saved.completed == task.completed),
              (patch["due"] == nil || saved.due == task.due),
              (patch["notes"] == nil || saved.notes == task.notes) else { throw Failure.rejectedValue }
    }

    private func applyEvent(_ operation: GoogleMutation, root: String) async throws {
        let host = "www.googleapis.com"
        let query = ["sendUpdates": "none"]
        let desired = try fields(operation.desired, task: false)
        if operation.isCreate, case .event(let event) = desired {
            let id = operation.eventID
            let path = root + "/" + id
            if let record = try await read(GoogleReadClient.EventRecord.self, host: host, path: path) {
                try verifyCreation(record, operation: operation)
                return
            }
            var payload = boundaries(event.timing)
            payload["summary"] = event.title
            payload["id"] = id
            payload["extendedProperties"] = ["private": ["eaveOperation": id]]
            do {
                _ = try await api.request(host: host, path: root, query: query, method: "POST",
                                          body: JSONSerialization.data(withJSONObject: payload))
            } catch GoogleReadClient.Failure.http(409, _, _) {
                guard let record = try await read(GoogleReadClient.EventRecord.self, host: host, path: path) else {
                    throw Failure.conflict("Google reported an event ID collision.")
                }
                try verifyCreation(record, operation: operation)
            }
            return
        }
        guard let baseline = operation.baseline, case .event(let original) = baseline.value else { throw Failure.unsupported }
        let path = root + "/" + api.segment(baseline.id)
        let record = try await read(GoogleReadClient.EventRecord.self, host: host, path: path)
        guard let record, let event = try record.projected(calendarZone: nil) else {
            if operation.isDelete { return }
            throw Failure.conflict("Google deleted this event.")
        }
        guard record.id == baseline.id else { throw Failure.conflict("Google returned a different event.") }
        guard record.editable, let tag = GoogleMutation.Version.usableWriteTag(record.etag) else { throw Failure.unsupported }
        let latest = GoogleEventFields(title: event.title, timing: event.timing)
        if operation.isDelete {
            guard tag == baseline.tag else { throw Failure.conflict("Google changed this event before deletion.") }
            try await delete(host: host, path: path, query: query, tag: tag)
            return
        }
        guard case .event(let edited) = desired else { throw Failure.unsupported }
        var patch: [String: Any] = [:]
        if try changes(original.title, edited.title, latest.title) { patch["summary"] = edited.title }
        if !sameTiming(original.timing, edited.timing), !sameTiming(latest.timing, edited.timing) {
            guard sameTiming(latest.timing, original.timing) else {
                throw Failure.conflict("Google and Eave changed the event timing.")
            }
            patch.merge(boundaries(edited.timing, replacing: latest.timing), uniquingKeysWith: { _, new in new })
        }
        guard !patch.isEmpty else { return }
        _ = try await api.request(host: host, path: path, query: query, method: "PATCH",
                                  body: JSONSerialization.data(withJSONObject: patch), matching: tag)
    }

    private func read<Value: Decodable>(_ type: Value.Type, host: String, path: String) async throws -> Value? {
        do {
            let data = try await api.request(host: host, path: path)
            return try JSONDecoder().decode(type, from: data)
        } catch GoogleReadClient.Failure.http(404, _, _) {
            return nil
        } catch GoogleReadClient.Failure.http(410, _, _) {
            return nil
        }
    }

    private func delete(host: String, path: String, query: [String: String] = [:], tag: String? = nil) async throws {
        do { _ = try await api.request(host: host, path: path, query: query, method: "DELETE", matching: tag) }
        catch GoogleReadClient.Failure.http(404, _, _) {}
        catch GoogleReadClient.Failure.http(410, _, _) {}
    }

    private func verifyCreation(_ record: GoogleReadClient.EventRecord, operation: GoogleMutation) throws {
        guard record.id == operation.eventID, record.status != "cancelled",
              record.extendedProperties?.private?["eaveOperation"] == operation.eventID else {
            throw Failure.conflict("An event already uses this ID or was deleted after creation.")
        }
    }

    private func changes<T: Equatable>(_ original: T, _ desired: T, _ latest: T) throws -> Bool {
        guard original != desired, latest != desired else { return false }
        guard latest == original else { throw Failure.conflict("Google and Eave changed the same field.") }
        return true
    }

    private func taskValue(_ record: GoogleReadClient.TaskRecord) -> GoogleTaskFields {
        .init(title: record.title ?? "", completed: record.status == "completed",
              due: record.due.flatMap { GoogleDay(String($0.prefix(10))) },
              notes: record.notes?.isEmpty == false ? record.notes : nil, parentID: record.parent)
    }

    private func sameTiming(_ lhs: GoogleSnapshot.Event.Timing, _ rhs: GoogleSnapshot.Event.Timing) -> Bool {
        if case .timed(let start, let end, _) = lhs,
           case .timed(let otherStart, let otherEnd, _) = rhs {
            return abs(start.timeIntervalSince(otherStart)) <= 0.001
                && abs(end.timeIntervalSince(otherEnd)) <= 0.001
        }
        return lhs == rhs
    }

    private func fields(_ value: GoogleMutation.Value?, task: Bool) throws -> GoogleMutation.Value? {
        switch value {
        case nil: break
        case .task(let item) where task && !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && item.title.utf16.count <= 1024 && (item.notes?.utf16.count ?? 0) <= 8192: break
        case .event(let event) where !task && !event.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            switch event.timing {
            case .allDay(let start, let end) where start < end: break
            case .timed(let start, let end, _) where start < end: break
            default: throw Failure.unsupported
            }
        default: throw Failure.unsupported
        }
        return value
    }

    private func boundaries(
        _ timing: GoogleSnapshot.Event.Timing, replacing original: GoogleSnapshot.Event.Timing? = nil
    ) -> [String: Any] {
        switch timing {
        case .allDay(let start, let end):
            var first: [String: Any] = ["date": start.rawValue]
            var last: [String: Any] = ["date": end.rawValue]
            if case .timed = original {
                first["dateTime"] = NSNull()
                last["dateTime"] = NSNull()
                first["timeZone"] = NSNull()
                last["timeZone"] = NSNull()
            }
            return ["start": first, "end": last]
        case .timed(let start, let end, let zone):
            let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            var first: [String: Any] = ["dateTime": start.formatted(style)]
            var last: [String: Any] = ["dateTime": end.formatted(style)]
            first["timeZone"] = zone
            last["timeZone"] = zone
            if case .allDay = original {
                first["date"] = NSNull()
                last["date"] = NSNull()
            }
            return ["start": first, "end": last]
        }
    }
}
