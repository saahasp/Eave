import EventKit
import Foundation
import EaveDomain
import Observation

struct AppleReminderFields: Equatable, Sendable {
    var title: String
    var notes: String
    var complete: Bool
    var due: ReminderDue?
}

struct AppleReminder: Identifiable, Equatable, Sendable {
    let id: String
    let listID: String
    let modified: Date?
    let fields: AppleReminderFields
}

struct AppleReminderList: Identifiable, Sendable {
    let id: String
    let title: String
    let account: String
    let sourceID: String
    let writable: Bool
    var items: [AppleReminder] = []
}

@MainActor
@Observable
final class AppleReminders {
    enum Permission: Equatable {
        case available, unrequested, denied, restricted
    }

    private(set) var permission = Permission.unrequested
    private(set) var lists: [AppleReminderList] = []
    private(set) var refreshing = false
    private(set) var requesting = false
    private(set) var message: String?
    @ObservationIgnored private lazy var store = EKEventStore()
    @ObservationIgnored private var observer: (any NSObjectProtocol)?
    @ObservationIgnored private var refreshAgain = false
    @ObservationIgnored private var generation = 0

    let collections: CollectionSettings

    /// Settings → General → Show Apple Reminders. nil follows the default (2.2.1).
    var shownPreference: Bool? = UserDefaults.standard.object(forKey: AppleReminders.shownKey) as? Bool {
        didSet {
            if let shownPreference { UserDefaults.standard.set(shownPreference, forKey: Self.shownKey) }
            else { UserDefaults.standard.removeObject(forKey: Self.shownKey) }
        }
    }
    @ObservationIgnored private static let shownKey = "reminders.shown"

    init(collections: CollectionSettings) { self.collections = collections }

    /// On by default only with Reminders access and at least one list with reads enabled.
    var shownByDefault: Bool { permission == .available && lists.contains { reads($0.id) } }

    /// Whether Reminders appears in the sidebar, Due Soon and capture destinations. Hiding it never changes the
    /// permission or stored data.
    var isShown: Bool { shownPreference ?? shownByDefault }

    /// Lists to show in due work and capture: empty while Reminders is hidden or unavailable.
    var shownLists: [AppleReminderList] {
        guard isShown, permission == .available else { return [] }
        return lists.filter { reads($0.id) }
    }

    func reads(_ id: String) -> Bool { collections.access.reads(.init(.appleReminders, id)) }

    func setReads(_ enabled: Bool, id: String) {
        collections.setReads(enabled, for: .init(.appleReminders, id))
        generation += 1
        lists = lists.map { list in
            var list = list
            if !reads(list.id) { list.items = [] }
            return list
        }
        activate()
    }

    func approval(for list: AppleReminderList) -> CollectionWriteApproval {
        .init(.init(.appleReminders, list.id), account: list.sourceID)
    }

    func canWrite(_ list: AppleReminderList) -> Bool {
        list.writable && collections.access.canWriteReminder(approval(for: list), title: list.title)
    }

    func setTestApproval(_ list: AppleReminderList?) {
        if let list {
            guard lists.contains(where: { $0.id == list.id && $0.sourceID == list.sourceID && $0.writable
                && $0.title == CollectionAccess.reminderTestListTitle }) else { return }
        }
        collections.approveRemindersTest(list.map { approval(for: $0) })
    }

    func setPersonalApproval(_ enabled: Bool, for list: AppleReminderList) {
        guard lists.contains(where: { $0.id == list.id && $0.sourceID == list.sourceID && $0.writable }),
              collections.access.reminderTestApproval != approval(for: list) else { return }
        collections.setApproval(enabled, for: approval(for: list))
    }

    private func canWrite(_ calendar: EKCalendar) -> Bool {
        Self.canWrite(calendar, access: collections.access)
    }

    private nonisolated static func canWrite(_ calendar: EKCalendar, access: CollectionAccess) -> Bool {
        let approval = CollectionWriteApproval(.init(.appleReminders, calendar.calendarIdentifier),
                                               account: calendar.source.sourceIdentifier)
        return calendar.allowedEntityTypes.contains(.reminder) && calendar.allowsContentModifications
            && access.canWriteReminder(approval, title: calendar.title)
    }

    func activate() {
        let next = currentPermission()
        if permission != next {
            permission = next
            generation += 1
            message = nil
            if next != .available { lists = [] }
        }
        guard next == .available else { return }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) {
                [weak self] _ in
                Task { @MainActor in self?.activate() }
            }
        }
        refresh()
    }

    func requestAccess() {
        guard currentPermission() == .unrequested, !requesting else { return }
        requesting = true
        Task {
            defer { requesting = false }
            do {
                _ = try await store.requestFullAccessToReminders()
                activate()
            } catch {
                activate()
                message = "macOS couldn’t grant Reminders access."
            }
        }
    }

    private func currentPermission() -> Permission {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: .available
        case .notDetermined: .unrequested
        case .restricted: .restricted
        default: .denied
        }
    }

    private func refresh() {
        guard !refreshing else { refreshAgain = true; return }
        refreshing = true
        let started = generation
        Task {
            defer {
                refreshing = false
                if refreshAgain {
                    refreshAgain = false
                    if permission == .available { refresh() }
                }
            }
            let calendars = store.calendars(for: .reminder)
            let summaries = calendars.map {
                AppleReminderList(id: $0.calendarIdentifier, title: $0.title,
                                  account: $0.source.title, sourceID: $0.source.sourceIdentifier, writable: $0.allowsContentModifications)
            }
            let enabled = calendars.filter { reads($0.calendarIdentifier) }
            let result: [AppleReminder]?
            if enabled.isEmpty {
                result = []
            } else {
                let predicate = store.predicateForReminders(in: enabled)
                result = await withCheckedContinuation { continuation in
                    _ = store.fetchReminders(matching: predicate) { reminders in
                        continuation.resume(returning: reminders?.map(Self.project))
                    }
                }
            }
            guard started == generation, currentPermission() == .available else {
                if currentPermission() != permission { activate() }
                return
            }
            guard let result else {
                message = "Couldn’t fetch Apple Reminders. Try Refresh."
                return
            }
            let grouped = Dictionary(grouping: result, by: \.listID)
            lists = summaries.map { list in
                var list = list
                list.items = grouped[list.id] ?? []
                return list
            }
        }
    }

    func capture(in list: AppleReminderList, fields: AppleReminderFields) async -> Bool {
        guard currentPermission() == .available, reads(list.id), canWrite(list) else {
            return fail("The selected reminder list is unavailable or write access is disabled.")
        }
        let access = collections.access
        let saved = await Task.detached(priority: .userInitiated) {
            let store = EKEventStore()
            guard let calendar = store.calendar(withIdentifier: list.id),
                  calendar.source.sourceIdentifier == list.sourceID,
                  Self.canWrite(calendar, access: access) else { return false }
            let item = EKReminder(eventStore: store)
            item.calendar = calendar
            Self.apply(fields, to: item, baseline: nil)
            do {
                try store.save(item, commit: true)
                return true
            } catch {
                return false
            }
        }.value
        guard saved else { return fail("Apple Reminders couldn’t save this item. Check the list and try again.") }
        message = nil
        refresh()
        return true
    }

    private nonisolated static func apply(_ fields: AppleReminderFields, to item: EKReminder,
                                          baseline: AppleReminderFields?) {
        item.title = fields.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if fields.notes != baseline?.notes { item.notes = fields.notes.isEmpty ? nil : fields.notes }
        if fields.complete != baseline?.complete { item.isCompleted = fields.complete }
        if fields.due != baseline?.due { item.dueDateComponents = fields.due?.components }
    }

    func save(listID: String, baseline: AppleReminder?, fields: AppleReminderFields) -> Bool {
        guard currentPermission() == .available else {
            return fail("The selected reminder list is unavailable or write access is disabled.")
        }
        let writeStore = EKEventStore()
        guard let calendar = writeStore.calendar(withIdentifier: listID), canWrite(calendar) else {
            return fail("The selected reminder list is unavailable or write access is disabled.")
        }
        let title = fields.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return false }
        let item: EKReminder
        if let baseline {
            guard baseline.listID == listID, let current = latest(baseline, in: writeStore) else { return false }
            item = current
        } else {
            item = EKReminder(eventStore: writeStore)
            item.calendar = calendar
        }
        Self.apply(fields, to: item, baseline: baseline?.fields)
        do {
            try writeStore.save(item, commit: true)
            message = nil
            refresh()
            return true
        } catch {
            return fail("Apple Reminders couldn’t save this item. Check the list and try again.")
        }
    }

    func delete(_ baseline: AppleReminder) -> Bool {
        guard currentPermission() == .available else {
            return fail("The selected reminder list is unavailable or write access is disabled.")
        }
        let writeStore = EKEventStore()
        guard let item = latest(baseline, in: writeStore) else { return false }
        do {
            try writeStore.remove(item, commit: true)
            message = nil
            refresh()
            return true
        } catch {
            return fail("Apple Reminders couldn’t delete this item.")
        }
    }

    private func latest(_ baseline: AppleReminder, in writeStore: EKEventStore) -> EKReminder? {
        guard let item = writeStore.calendarItem(withIdentifier: baseline.id) as? EKReminder,
              canWrite(item.calendar), Self.project(item) == baseline else {
            _ = fail("This reminder changed or was removed. Review the latest version in Today.")
            refresh()
            return nil
        }
        return item
    }

    private func fail(_ reason: String) -> Bool {
        message = reason
        return false
    }

    private nonisolated static func project(_ item: EKReminder) -> AppleReminder {
        let fields = AppleReminderFields(title: item.title ?? "", notes: item.notes ?? "", complete: item.isCompleted,
                                        due: item.dueDateComponents.flatMap(ReminderDue.init(components:)))
        return .init(id: item.calendarItemIdentifier, listID: item.calendar.calendarIdentifier,
                     modified: item.lastModifiedDate, fields: fields)
    }
}
