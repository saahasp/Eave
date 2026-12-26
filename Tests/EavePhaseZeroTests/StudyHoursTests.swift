import Foundation
import EaveDomain
import EavePersistence
import Testing

struct StudyHoursTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func instant(_ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: .init(year: 2026, month: 12, day: 14, hour: hour, minute: minute))!
    }

    @Test func defaultWindowMatchesTheOriginalEightToTenHours() throws {
        #expect(StudyHours.standard.startMinute == 480)
        #expect(StudyHours.standard.endMinute == 1320)
        let early = try #require(DailyAvailability.studyHours(at: instant(6), calendar: calendar))
        #expect(early == DateInterval(start: instant(8), end: instant(22)))
        let defaulted = try #require(DailyAvailability.studyHours(at: instant(6), calendar: calendar, hours: .standard))
        #expect(defaulted == early)
        let afternoon = try #require(DailyAvailability.studyHours(at: instant(15, 10), calendar: calendar))
        #expect(afternoon == DateInterval(start: instant(15, 10), end: instant(22)))
    }

    @Test func customWindowIsHonoredIncludingMidnightEnd() throws {
        let hours = try #require(StudyHours(startMinute: 9 * 60 + 30, endMinute: 23 * 60 + 30))
        let window = try #require(DailyAvailability.studyHours(at: instant(7), calendar: calendar, hours: hours))
        #expect(window == DateInterval(start: instant(9, 30), end: instant(23, 30)))

        let late = try #require(StudyHours(startMinute: 20 * 60, endMinute: 24 * 60))
        let night = try #require(DailyAvailability.studyHours(at: instant(21), calendar: calendar, hours: late))
        let midnight = calendar.date(from: .init(year: 2026, month: 12, day: 15, hour: 0))!
        #expect(night == DateInterval(start: instant(21), end: midnight))
        #expect(late.end(on: instant(21), calendar: calendar) == midnight)
    }

    @Test func nowPastTheEndOffersNoWindow() throws {
        let hours = try #require(StudyHours(startMinute: 9 * 60, endMinute: 17 * 60))
        #expect(DailyAvailability.studyHours(at: instant(17), calendar: calendar, hours: hours) == nil)
        #expect(DailyAvailability.studyHours(at: instant(19, 45), calendar: calendar, hours: hours) == nil)
        #expect(DailyAvailability.studyHours(at: instant(22, 30), calendar: calendar) == nil)
    }

    @Test func invalidWindowsAreRejected() throws {
        #expect(StudyHours(startMinute: 600, endMinute: 540) == nil)
        #expect(StudyHours(startMinute: 600, endMinute: 600) == nil)
        #expect(StudyHours(startMinute: 600, endMinute: 630) == nil)
        #expect(StudyHours(startMinute: 615, endMinute: 900) == nil)
        #expect(StudyHours(startMinute: 600, endMinute: 905) == nil)
        #expect(StudyHours(startMinute: -30, endMinute: 600) == nil)
        #expect(StudyHours(startMinute: 600, endMinute: 24 * 60 + 30) == nil)
        #expect(StudyHours(startMinute: 600, endMinute: 660) != nil)

        // A decoded value bypasses the failable initializer, so the snapshot rejects it on save.
        let decoded = try JSONDecoder().decode(StudyHours.self, from: Data(#"{"startMinute":900,"endMinute":600}"#.utf8))
        var snapshot = ProductivitySnapshot()
        snapshot.studyHours = decoded
        #expect(throws: ProductivitySnapshot.ValidationError.invalidStudyHours) { try snapshot.validate() }
        #expect(DailyAvailability.studyHours(at: instant(6), calendar: calendar, hours: decoded) == nil)
    }

    @Test func snapshotFromTwoPointOneDecodesWithDefaultHours() throws {
        // Encode a current snapshot, then strip the 2.1.1 fields to reproduce the 2.1.0 payload shape.
        var legacy = ProductivitySnapshot(settings: FocusSettings(focusMinutes: 30))
        legacy.countdowns = [Countdown(title: "Synthetic exam", target: instant(12))]
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
        object.removeValue(forKey: "studyHours")
        #expect(object.keys.sorted() == ["countdowns", "settings", "timer"])
        let payload = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(ProductivitySnapshot.self, from: payload)
        #expect(decoded.studyHours == nil)
        #expect(decoded.effectiveStudyHours == .standard)
        #expect(decoded.settings.focusMinutes == 30)
        try decoded.validate()

        var custom = decoded
        custom.studyHours = StudyHours(startMinute: 7 * 60, endMinute: 21 * 60)
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "local.sqlite3")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try LocalProductivityStore(url: url).save(custom)
        #expect(try LocalProductivityStore(url: url).load().effectiveStudyHours == custom.studyHours)
    }
}
