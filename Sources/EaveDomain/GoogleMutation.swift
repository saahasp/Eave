import Foundation

public struct GoogleWriteSelection: Codable, Equatable, Sendable {
    public let subject: String
    public let taskListID: String
    public let calendarID: String
    public let personalSource: GoogleSource?
    public let approvalID: UUID?

    public init?(subject: String, taskListID: String, calendarID: String) {
        guard !subject.isEmpty, Self.isConcreteID(taskListID), Self.isConcreteID(calendarID) else { return nil }
        self.subject = subject
        self.taskListID = taskListID
        self.calendarID = calendarID
        self.personalSource = nil
        self.approvalID = nil
    }

    public init?(personalSubject: String, source: GoogleSource, collectionID: String, approvalID: UUID? = nil) {
        guard !personalSubject.isEmpty, Self.isConcreteID(collectionID) else { return nil }
        subject = personalSubject
        taskListID = source == .tasks ? collectionID : ""
        calendarID = source == .calendar ? collectionID : ""
        personalSource = source
        self.approvalID = approvalID
    }

    public var isPersonal: Bool { personalSource != nil }

    public func allows(source: GoogleSource, collectionID: String) -> Bool {
        if let personalSource, approvalID == nil || !CollectionProvider(source).personalWritesVerified || personalSource != source { return false }
        return Self.isConcreteID(collectionID) && collectionID == (source == .tasks ? taskListID : calendarID)
    }

    public func allows(_ mutation: GoogleMutation) -> Bool {
        mutation.subject == subject && mutation.selection == self
            && allows(source: mutation.source, collectionID: mutation.collectionID)
    }

    public static func isConcreteID(_ id: String) -> Bool {
        !id.isEmpty && id != "." && id != ".." && id.lowercased() != "primary" && id.lowercased() != "@default"
            && id.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\%?#").union(.whitespacesAndNewlines)
                .union(.controlCharacters)) == nil
    }
}

public struct GoogleMutation: Codable, Equatable, Identifiable, Sendable {
    public enum Value: Codable, Equatable, Sendable {
        case task(GoogleTaskFields)
        case event(GoogleEventFields)
    }

    public struct Version: Codable, Equatable, Sendable {
        public let id: String
        public let tag: String?
        public let value: Value

        public init(id: String, tag: String?, value: Value) {
            self.id = id
            self.tag = tag
            self.value = value
        }

        public static func usableWriteTag(_ tag: String?) -> String? {
            guard let tag, !tag.isEmpty,
                  !tag.unicodeScalars.contains(where: {
                      CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
                          || $0 == "*" || $0 == ","
                  }), !tag.hasPrefix("W/") else { return nil }
            return tag
        }
    }

    public enum State: Codable, Equatable, Sendable {
        case pending(after: Date?)
        case sending(until: Date)
        case conflict(String)
        case uncertain
        case failed(String)
    }

    public let id: UUID
    public let subject: String
    public let source: GoogleSource
    public let collectionID: String
    public let selection: GoogleWriteSelection?
    public var baseline: Version?
    public var desired: Value?
    public var state: State = .pending(after: nil)
    public var attempts = 0
    public var submitted = false

    public init(id: UUID = UUID(), subject: String, source: GoogleSource, collectionID: String,
                baseline: Version?, desired: Value?, selection: GoogleWriteSelection? = nil) {
        self.id = id
        self.subject = subject
        self.source = source
        self.collectionID = collectionID
        self.selection = selection
        self.baseline = baseline
        self.desired = desired
    }

    public var isTaskCreate: Bool { source == .tasks && baseline == nil && desired != nil }
    public var isCreate: Bool { baseline == nil && desired != nil }
    public var isDelete: Bool { baseline != nil && desired == nil }

    public var proposedTitle: String {
        switch desired ?? baseline?.value {
        case .task(let task): task.title
        case .event(let event): event.title
        case nil: ""
        }
    }

    public var eventID: String { id.uuidString.replacingOccurrences(of: "-", with: "").lowercased() }
}

public struct GoogleTaskFields: Codable, Equatable, Sendable {
    public var title: String
    public var completed: Bool
    public var due: GoogleDay?
    public var notes: String?
    public var parentID: String?

    public init(title: String, completed: Bool, due: GoogleDay?, notes: String? = nil, parentID: String? = nil) {
        self.title = title
        self.completed = completed
        self.due = due
        self.notes = notes
        self.parentID = parentID
    }
}

public struct GoogleEventFields: Codable, Equatable, Sendable {
    public var title: String
    public var timing: GoogleSnapshot.Event.Timing

    public init(title: String, timing: GoogleSnapshot.Event.Timing) {
        self.title = title
        self.timing = timing
    }
}
