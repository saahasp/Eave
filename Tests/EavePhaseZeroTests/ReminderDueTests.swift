import Foundation
import EaveDomain
import Testing

@Test func reminderDateOnlyDoesNotGainATimeOrZone() throws {
    let due = try #require(ReminderDue(components: .init(year: 2028, month: 2, day: 29)))
    #expect(due == GoogleDay("2028-02-29").map(ReminderDue.day))
    let components = due.components
    #expect(components.year == 2028)
    #expect(components.month == 2)
    #expect(components.day == 29)
    #expect(components.hour == nil)
    #expect(components.timeZone == nil)
}

@Test func timedReminderRoundTripsTheExplicitTimeZone() throws {
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    let input = DateComponents(timeZone: zone, year: 2026, month: 3, day: 8, hour: 9, minute: 30, second: 0)
    let due = try #require(ReminderDue(components: input))
    let expected = try Date("2026-03-08T13:30:00Z", strategy: .iso8601)
    #expect(due == .time(expected, zone: zone.identifier))
    #expect(due.components.hour == 9)
    #expect(due.components.timeZone == zone)
    #expect(ReminderDue(components: due.components) == due)
}
