import Foundation
import EaveDomain
import Testing

/// Search, list navigation, account status, pending indicators, preference resets and Canvas course summaries,
/// with synthetic data only.
struct SettingsPresentationTests {
    private let zone = TimeZone(identifier: "America/New_York")!
    private let connection = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }
    private var now: Date { calendar.date(from: .init(year: 2027, month: 2, day: 10, hour: 12))! }

    // MARK: Search

    @Test func emptyQueryMatchesEverything() {
        #expect(SearchQuery("   ").isEmpty)
        #expect(SearchQuery("").matches("Anything", nil))
    }

    @Test func everyTermMustMatchSomeField() {
        let query = SearchQuery("lab  REPORT")
        #expect(query.terms == ["lab", "REPORT"])
        #expect(query.matches("Synthetic lab", "Draft the report"))
        #expect(query.matches("Lab report"))
        #expect(!query.matches("Synthetic lab", nil))
        #expect(!query.matches(nil, ""))
    }

    @Test func searchIgnoresCaseAndDiacritics() {
        #expect(SearchQuery("cafe").matches("Café reading"))
        #expect(SearchQuery("ÉSSAY").matches("essay outline"))
    }

    // MARK: Navigation

    @Test func navigationStartsAtTheEndsAndClamps() {
        let ids = ["a", "b", "c"]
        #expect(ListNavigation.step(from: nil, by: 1, in: ids) == "a")
        #expect(ListNavigation.step(from: nil, by: -1, in: ids) == "c")
        #expect(ListNavigation.step(from: "a", by: 1, in: ids) == "b")
        #expect(ListNavigation.step(from: "c", by: 1, in: ids) == "c")
        #expect(ListNavigation.step(from: "a", by: -1, in: ids) == "a")
        #expect(ListNavigation.step(from: "gone", by: 1, in: ids) == "a")
        #expect(ListNavigation.step(from: "a", by: 1, in: [String]()) == nil)
    }

    @Test func selectionIsDroppedWhenItsRowIsFiltered() {
        #expect(ListNavigation.retained("b", in: ["a", "b"]) == "b")
        #expect(ListNavigation.retained("b", in: ["a"]) == nil)
        #expect(ListNavigation.retained(String?.none, in: ["a"]) == nil)
    }

    // MARK: Account status

    @Test func syncedAccountStates() {
        let synced = now.addingTimeInterval(-300)
        let healthy = AccountStatus.synced(connected: true, lastSynced: synced)
        #expect(healthy.health == .connected)
        #expect(healthy.action == .refresh)
        #expect(healthy.lastSyncedText(now: now, calendar: calendar) == "Synced 5 min ago")

        #expect(AccountStatus.synced(configured: false, connected: false).action == .setUp)
        #expect(AccountStatus.synced(connected: false).health == .disconnected)
        #expect(AccountStatus.synced(connected: false).action == .connect)
        #expect(AccountStatus.synced(connected: false, error: "Declined").health == .error)
        #expect(AccountStatus.synced(connected: false, authorizing: true).action == .cancel)
        #expect(AccountStatus.synced(connected: true, busy: true).health == .syncing)
        #expect(AccountStatus.synced(connected: true, requiresConsent: true).action == .reconnect)
        #expect(AccountStatus.synced(connected: true, requiresConsent: true).health == .attention)

        let failing = AccountStatus.synced(connected: true, error: "Offline", lastSynced: synced)
        #expect(failing.health == .error)
        #expect(failing.action == .refresh)
        #expect(failing.accessibilityText(now: now) == "Error. Offline. Synced 5 min ago")

        let revoked = AccountStatus.synced(connected: true, error: "Revoked", errorNeedsReconnect: true)
        #expect(revoked.health == .attention)
        #expect(revoked.action == .reconnect)
    }

    @Test func lastSyncedText() {
        let status = { (ago: TimeInterval) in AccountStatus(health: .connected, lastSynced: now.addingTimeInterval(-ago), action: nil) }
        #expect(status(10).lastSyncedText(now: now, calendar: calendar) == "Synced just now")
        #expect(status(3 * 3_600 + 5).lastSyncedText(now: now, calendar: calendar) == "Synced 3 h ago")
        #expect(status(3 * 86_400).lastSyncedText(now: now, calendar: calendar)?.hasPrefix("Synced ") == true)
        #expect(AccountStatus(health: .disconnected, action: .connect).lastSyncedText(now: now) == nil)
    }

    @Test func systemAccountStates() {
        #expect(AccountStatus.system(.granted).health == .connected)
        #expect(AccountStatus.system(.granted).action == nil)
        #expect(AccountStatus.system(.notRequested).action == .grantAccess)
        #expect(AccountStatus.system(.notRequested, requesting: true).action == nil)
        #expect(AccountStatus.system(.denied).action == .openSystemSettings)
        #expect(AccountStatus.system(.restricted).health == .error)
        #expect(AccountStatus.system(.restricted).action == nil)
    }

    @Test func everyHealthHasWordsAndASymbol() {
        let all: [AccountStatus.Health] = [.connected, .syncing, .connecting, .attention, .error, .disconnected]
        for health in all {
            let status = AccountStatus(health: health, action: nil)
            #expect(!status.title.isEmpty)
            #expect(!status.symbol.isEmpty)
        }
        #expect(Set(all.map { AccountStatus(health: $0, action: nil).title }).count == all.count)
    }

    // MARK: Pending writes

    @Test func pendingIndicatorsUseWordsAndSymbols() {
        #expect(PendingWriteIndicator(.pending(after: nil), allowed: true) == .pending)
        #expect(PendingWriteIndicator(.sending(until: now), allowed: true) == .pending)
        #expect(PendingWriteIndicator(.conflict("changed"), allowed: true) == .conflict)
        #expect(PendingWriteIndicator(.uncertain, allowed: true) == .attention)
        #expect(PendingWriteIndicator(.failed("x"), allowed: true) == .attention)
        #expect(PendingWriteIndicator(.pending(after: nil), allowed: false) == .blocked)
        #expect(PendingWriteIndicator.pending.summary == "Sync pending")
        #expect(PendingWriteIndicator.conflict.summary == "Conflict · see Sync Activity")
        #expect(PendingWriteIndicator.blocked.summary == "Blocked · see Sync Activity")
        #expect(!PendingWriteIndicator.pending.needsAction)
        #expect(PendingWriteIndicator.conflict.needsAction)
    }

    // MARK: Resets

    @Test func focusResetKeepsGeneralAndNotificationChoices() {
        var settings = FocusSettings(focusMinutes: 40, shortBreakMinutes: 7, longBreakMinutes: 20, rounds: 6,
                                     notificationsEnabled: true, showMenuBarTime: false)
        settings.pomodoroFocusMinutes = 45
        settings.startsBreaksAutomatically = false
        settings.startsFocusAutomatically = true
        settings.alertSounds = [FocusAlert.focus.rawValue: .muted]
        settings.firstPreset = 12
        #expect(!settings.focusPreferencesAreDefault)

        let reset = settings.resettingFocusPreferences()
        #expect(reset.focusMinutes == 25)
        #expect(reset.shortBreakMinutes == 5)
        #expect(reset.longBreakMinutes == 15)
        #expect(reset.rounds == 4)
        #expect(reset.pomodoroMinutes == 25)
        #expect(reset.automaticallyStarts(.shortBreak))
        #expect(!reset.automaticallyStarts(.focus))
        #expect(reset.sound(for: .focus) == .ping)
        #expect(reset.presets == [5, 15, 25, 30, 50, 60])
        #expect(reset.notificationsEnabled)
        #expect(!reset.showMenuBarTime)
        #expect(reset.focusPreferencesAreDefault)
    }

    @Test func explicitDefaultValuesCountAsDefault() {
        var settings = FocusSettings()
        settings.restorePomodoroDefaults()
        settings.alertSounds = [FocusAlert.timer.rawValue: .glass]
        #expect(settings.focusPreferencesAreDefault)
    }

    // MARK: Canvas courses

    private func assignment(_ uid: String, course: String, id: String?, due: Date, kind: CanvasItem.Kind = .assignment) -> CanvasItem {
        CanvasItem(uid: uid, kind: kind, title: "Synthetic \(uid)", displayTitle: "Synthetic \(uid)", courseCode: course,
                   deadline: .instant(due), link: nil, courseID: id)
    }

    @Test func courseSummariesCountOpenUpcomingAssignments() {
        let hour: TimeInterval = 3_600
        let snapshot = CanvasSnapshot(host: "canvas.example.edu", items: [
            assignment("event-assignment-1", course: "SYN-101", id: "11", due: now.addingTimeInterval(2 * hour)),
            assignment("event-assignment-2", course: "SYN-101", id: "11", due: now.addingTimeInterval(30 * 24 * hour)),
            assignment("event-assignment-3", course: "SYN-101", id: "11", due: now.addingTimeInterval(-3 * hour)),
            assignment("event-assignment-4", course: "SYN-101", id: "11", due: now.addingTimeInterval(-5 * 24 * hour)),
            assignment("event-assignment-5", course: "SYN-101", id: "11", due: now.addingTimeInterval(5 * hour)),
            assignment("event-calendar-6", course: "SYN-101", id: "11", due: now.addingTimeInterval(hour), kind: .event),
            assignment("event-assignment-7", course: "12345", id: "22", due: now.addingTimeInterval(-hour)),
        ], fetchedAt: now)
        var preferences = CanvasPreferences()
        preferences.showsCalendarEvents = true
        preferences.establishBaseline(for: connection, at: now.addingTimeInterval(-10 * 24 * hour))
        preferences.setDone(true, uid: "event-assignment-5", connection: connection, at: now)
        preferences.setCourseName("Synthetic Biology", for: "SYN-101", courseID: "11")

        let summaries = preferences.courseSummaries(snapshot, connection: connection, now: now, calendar: calendar)
        #expect(summaries.map(\.label) == ["12-345", "Synthetic Biology"])
        let biology = summaries[1]
        #expect(biology.customName == "Synthetic Biology")
        #expect(biology.upcoming == 2)
        #expect(biology.overdue == 1)
        #expect(biology.next == .instant(now.addingTimeInterval(2 * hour)))
        #expect(biology.id == "course_11")
        let other = summaries[0]
        #expect(other.customName == nil)
        #expect(other.upcoming == 0)
        #expect(other.overdue == 1)
        #expect(other.next == nil)
    }
}
