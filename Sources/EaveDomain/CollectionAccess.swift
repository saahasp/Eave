import Foundation

public enum CollectionProvider: String, Codable, Sendable {
    case googleTasks, googleCalendar, appleReminders

    public init(_ source: GoogleSource) {
        self = source == .tasks ? .googleTasks : .googleCalendar
    }

    public var personalWritesVerified: Bool {
        switch self {
        case .googleTasks: true
        case .googleCalendar: true
        case .appleReminders: false
        }
    }
}

public struct CollectionKey: Codable, Hashable, Sendable {
    public let provider: CollectionProvider
    public let id: String

    public init(_ provider: CollectionProvider, _ id: String) {
        self.provider = provider
        self.id = id
    }
}

public struct CollectionWriteApproval: Codable, Hashable, Sendable {
    public let collection: CollectionKey
    public let account: String

    public init(_ collection: CollectionKey, account: String) {
        self.collection = collection
        self.account = account
    }
}

public struct CollectionAccess: Codable, Sendable {
    public static let reminderTestListTitle = "Eave Test Reminders"

    public var excludedReads: Set<CollectionKey> = []
    // Legacy records are retained for display and never confer write access.
    public var personalApprovals: Set<CollectionWriteApproval> = []
    private var activePersonalApprovals: [CollectionWriteApproval: UUID]?
    /// Collections the person switched to view only after a one-click sign-in, which edits everything else by
    /// default (ADR 0031). Optional so stores from 2.7.1 and earlier still decode.
    private var viewOnlyCollections: Set<CollectionWriteApproval>?
    public var reminderTestApproval: CollectionWriteApproval?

    public init() {}

    public func reads(_ collection: CollectionKey) -> Bool { !excludedReads.contains(collection) }

    public func canWrite(_ approval: CollectionWriteApproval) -> Bool {
        reads(approval.collection) && personalApprovalID(for: approval) != nil
    }

    public func personalApprovalID(for approval: CollectionWriteApproval) -> UUID? {
        guard approval.collection.provider.personalWritesVerified else { return nil }
        return activePersonalApprovals?[approval]
    }

    public func googlePersonalSelection(source: GoogleSource, collectionID: String, account: String) -> GoogleWriteSelection? {
        let approval = CollectionWriteApproval(.init(.init(source), collectionID), account: account)
        guard reads(approval.collection), let approvalID = personalApprovalID(for: approval) else { return nil }
        return GoogleWriteSelection(personalSubject: account, source: source, collectionID: collectionID, approvalID: approvalID)
    }

    public mutating func setPersonalApproval(_ enabled: Bool, for approval: CollectionWriteApproval) {
        if enabled {
            guard approval.collection.provider.personalWritesVerified, reads(approval.collection) else { return }
            var current = activePersonalApprovals ?? [:]
            if current[approval] == nil { current[approval] = UUID() }
            activePersonalApprovals = current
        } else {
            activePersonalApprovals?.removeValue(forKey: approval)
        }
        personalApprovals.remove(approval)
    }

    /// Whether the person chose view only for this collection.
    public func isViewOnly(_ approval: CollectionWriteApproval) -> Bool {
        viewOnlyCollections?.contains(approval) == true
    }

    /// Turns editing on or off for one collection and remembers the choice, so default approval never
    /// overrides a collection the person made view only.
    public mutating func setEditing(_ enabled: Bool, for approval: CollectionWriteApproval) {
        var viewOnly = viewOnlyCollections ?? []
        if enabled { viewOnly.remove(approval) } else { viewOnly.insert(approval) }
        viewOnlyCollections = viewOnly.isEmpty ? nil : viewOnly
        setPersonalApproval(enabled, for: approval)
    }

    /// Approves each collection that is shown, eligible and not view only. Returns whether anything changed.
    @discardableResult
    public mutating func approveByDefault(_ approvals: [CollectionWriteApproval]) -> Bool {
        var changed = false
        for approval in approvals where approval.collection.provider.personalWritesVerified
            && reads(approval.collection) && !isViewOnly(approval) && personalApprovalID(for: approval) == nil {
            setPersonalApproval(true, for: approval)
            changed = personalApprovalID(for: approval) != nil || changed
        }
        return changed
    }

    public func googlePersonalSelections(account: String) -> [GoogleWriteSelection] {
        (activePersonalApprovals ?? [:]).keys.compactMap { approval in
            guard approval.account == account else { return nil }
            switch approval.collection.provider {
            case .googleTasks: return googlePersonalSelection(source: .tasks, collectionID: approval.collection.id, account: account)
            case .googleCalendar: return googlePersonalSelection(source: .calendar, collectionID: approval.collection.id, account: account)
            case .appleReminders: return nil
            }
        }
    }

    public func canWriteReminder(_ approval: CollectionWriteApproval, title: String) -> Bool {
        guard approval.collection.provider == .appleReminders, reads(approval.collection) else { return false }
        return canWrite(approval) || (reminderTestApproval == approval && title == Self.reminderTestListTitle)
    }

    public func excludedIDs(_ provider: CollectionProvider) -> Set<String> {
        Set(excludedReads.lazy.filter { $0.provider == provider }.map(\.id))
    }
}
