import Foundation
import EaveDomain
import Testing

// Eave 2.6 · Notch Platform, calendar and weather stream: the month grid, day marks, meeting links, the glance,
// quick events, meeting notifications and weather. All fixtures are synthetic.

private func zone(_ identifier: String) throws -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = Locale(identifier: "en_US_POSIX")
    calendar.timeZone = try #require(TimeZone(identifier: identifier))
    return calendar
}

private func moment(_ text: String) throws -> Date {
    try Date(text, strategy: .iso8601)
}

private func timedEvent(_ id: String, _ start: String, _ end: String, link: String? = nil,
                        location: String? = nil) throws -> GoogleSnapshot.Event {
    GoogleSnapshot.Event(id: id, title: "Event \(id)", timing: .timed(start: try moment(start), end: try moment(end), timeZone: nil),
                         recurringID: nil, location: location, meetingLink: link)
}

private func list(_ id: String, _ events: [GoogleSnapshot.Event]) -> GoogleSnapshot.CalendarList {
    GoogleSnapshot.CalendarList(id: id, title: "Calendar \(id)", accessRole: "owner", timeZone: nil, cursor: "c", events: events)
}

/// Formatted times use a narrow no-break space before AM and PM.
private func spaced(_ text: String) -> String { text.replacingOccurrences(of: "\u{202F}", with: " ") }

private func candidate(_ id: String, starts: String, minutes: Int = 30, link: Bool = true,
                       title: String? = nil) throws -> MeetingAlertCandidate {
    let start = try moment(starts)
    return MeetingAlertCandidate(eventID: id, title: title ?? "Meeting \(id)", start: start,
                                 end: start.addingTimeInterval(TimeInterval(minutes) * 60),
                                 link: link ? MeetingLink(url: URL(string: "https://zoom.us/j/1")!, provider: .zoom) : nil)
}

private let forecastFixture = """
{"latitude":40.71,"longitude":-74.01,"generationtime_ms":0.05,"utc_offset_seconds":-18000,
 "timezone":"America/New_York","timezone_abbreviation":"GMT-5","elevation":10.0,
 "current_units":{"time":"iso8601","interval":"seconds","temperature_2m":"°C","weather_code":"wmo code","is_day":""},
 "current":{"time":"2026-12-23T10:15","interval":900,"temperature_2m":-1.6,"weather_code":71,"is_day":1},
 "daily_units":{"time":"iso8601","temperature_2m_max":"°C","temperature_2m_min":"°C","precipitation_probability_max":"%",
                "sunrise":"iso8601","sunset":"iso8601"},
 "daily":{"time":["2026-12-23"],"temperature_2m_max":[1.4],"temperature_2m_min":[-4.2],"precipitation_probability_max":[65],
          "sunrise":["2026-12-23T07:39"],"sunset":["2026-12-23T16:58"]}}
"""

@Suite struct NotchCalendarTests {
// MARK: Month grid

@Test func monthGridStartsOnTheCalendarsFirstWeekdayAndAlwaysHasSixWeeks() throws {
    var sunday = try zone("America/New_York")
    sunday.firstWeekday = 1
    let october = try moment("2026-10-13T14:30:00Z")
    let grid = NotchMonth.grid(containing: october, calendar: sunday)
    #expect(grid.count == 42)
    #expect(grid.first?.day.rawValue == "2026-09-27")
    #expect(grid.last?.day.rawValue == "2026-11-07")
    #expect(grid.filter(\.inMonth).count == 31)
    #expect(grid.first(where: \.inMonth)?.day.rawValue == "2026-10-01")
    #expect(sunday.component(.weekday, from: try #require(grid.first).date) == 1)

    var monday = sunday
    monday.firstWeekday = 2
    let mondayGrid = NotchMonth.grid(containing: october, calendar: monday)
    #expect(mondayGrid.first?.day.rawValue == "2026-09-28")
    #expect(NotchMonth.weekdays(calendar: monday).map(\.name).first == "Monday")
    #expect(NotchMonth.weekdays(calendar: sunday).map(\.symbol) == ["S", "M", "T", "W", "T", "F", "S"])

    // A month that starts on the first weekday has no leading days.
    var saturday = sunday
    saturday.firstWeekday = 7
    let august = try moment("2026-08-15T12:00:00Z")
    #expect(NotchMonth.grid(containing: august, calendar: saturday).first?.day.rawValue == "2026-08-01")
}

@Test func monthGridHasOneCellPerCivilDayAcrossDaylightSavingTransitions() throws {
    // Havana skips midnight on March 8, 2026; New York repeats an hour on November 1, 2026.
    for (identifier, month) in [("America/Havana", "2026-03-15T12:00:00Z"), ("America/New_York", "2026-11-15T12:00:00Z"),
                                ("Europe/London", "2026-03-20T12:00:00Z")] {
        let calendar = try zone(identifier)
        let grid = NotchMonth.grid(containing: try moment(month), calendar: calendar)
        #expect(grid.count == 42)
        #expect(Set(grid.map(\.day)).count == 42)
        for (previous, next) in zip(grid, grid.dropFirst()) {
            #expect(previous.day.adding(days: 1) == next.day, "\(identifier) \(previous.day.rawValue)")
            #expect(next.date == calendar.startOfDay(for: next.date))
            #expect(GoogleDay(next.date, in: calendar.timeZone) == next.day)
        }
    }

    let havana = try zone("America/Havana")
    let before = havana.startOfDay(for: try moment("2026-03-07T17:00:00Z"))
    let after = NotchMonth.day(before, movedBy: 1, calendar: havana)
    #expect(GoogleDay(after, in: havana.timeZone).rawValue == "2026-03-08")
    #expect(GoogleDay(NotchMonth.day(after, movedBy: 1, calendar: havana), in: havana.timeZone).rawValue == "2026-03-09")
    #expect(GoogleDay(NotchMonth.day(after, movedBy: -2, calendar: havana), in: havana.timeZone).rawValue == "2026-03-06")
    let nextMonth = NotchMonth.month(after, movedBy: 1, calendar: havana)
    #expect(GoogleDay(nextMonth, in: havana.timeZone).rawValue == "2026-04-01")
    let previousYear = NotchMonth.month(try moment("2026-01-20T17:00:00Z"), movedBy: -1, calendar: havana)
    #expect(GoogleDay(previousYear, in: havana.timeZone).rawValue == "2025-12-01")
}

// MARK: Dots

@Test func dayMarksCountEventsPerDayOnceAndDeadlinesByCivilDay() throws {
    let calendar = try zone("America/New_York")
    let grid = NotchMonth.grid(containing: try moment("2026-10-13T14:30:00Z"), calendar: calendar)
    let day12 = try #require(GoogleDay("2026-10-12")), day13 = try #require(GoogleDay("2026-10-13"))
    let day14 = try #require(GoogleDay("2026-10-14")), day15 = try #require(GoogleDay("2026-10-15"))
    let school = list("school", [
        // 11 PM Monday to 1 AM Tuesday in New York: both days.
        try timedEvent("overnight", "2026-10-13T03:00:00Z", "2026-10-13T05:00:00Z"),
        try timedEvent("a", "2026-10-13T13:00:00Z", "2026-10-13T14:00:00Z"),
        try timedEvent("b", "2026-10-13T15:00:00Z", "2026-10-13T16:00:00Z"),
        try timedEvent("c", "2026-10-13T17:00:00Z", "2026-10-13T18:00:00Z"),
        try timedEvent("d", "2026-10-13T19:00:00Z", "2026-10-13T20:00:00Z"),
        GoogleSnapshot.Event(id: "trip", title: "Trip", timing: .allDay(start: day14, exclusiveEnd: try #require(day15.adding(days: 1))),
                             recurringID: nil),
    ])
    // The same calendar from a second account counts once.
    let copy = school.displayed(account: UUID(), name: "Second")
    let deadlines: [DueDeadline] = [.day(day13), .instant(try moment("2026-10-14T02:00:00Z")), .instant(try moment("2026-10-15T15:00:00Z"))]
    let marks = NotchMonth.marks(for: grid, calendar: calendar, calendars: { day in
        day.rawValue >= "2026-10-20" ? nil : [school, copy]
    }, deadlines: deadlines)

    #expect(marks[day12] == .init(events: 1, deadlines: 0))
    #expect(marks[day13] == .init(events: 5, deadlines: 2))
    #expect(marks[day13]?.eventDots == 3)
    #expect(marks[day14] == .init(events: 1, deadlines: 0))
    #expect(marks[day15] == .init(events: 1, deadlines: 1))
    #expect(marks[try #require(GoogleDay("2026-10-16"))]?.isEmpty == true)
    #expect(marks[try #require(GoogleDay("2026-10-21"))]?.covered == false)
    #expect(marks.count == 42)
}

// MARK: Meeting links

@Test func meetingLinksPreferConferenceDataThenRecognizedLocationLinks() throws {
    let meet = MeetingLink.detect(meetingLink: "https://meet.google.com/abc-defg-hij", location: "https://zoom.us/j/1")
    #expect(meet?.provider == .meet)
    #expect(meet?.url.absoluteString == "https://meet.google.com/abc-defg-hij")
    // Any https conference link is accepted, as on the Calendar page.
    #expect(MeetingLink.detect(meetingLink: "https://video.example.com/room", location: nil)?.provider == .other)

    let zoom = MeetingLink.detect(meetingLink: nil, location: "Join: https://school.zoom.us/j/123456789?pwd=abc. Room 2210")
    #expect(zoom?.provider == .zoom)
    #expect(zoom?.url.absoluteString == "https://school.zoom.us/j/123456789?pwd=abc")
    let teams = MeetingLink.detect(meetingLink: nil,
                                   location: "Microsoft Teams Meeting (https://teams.microsoft.com/l/meetup-join/19%3ameeting_x)")
    #expect(teams?.provider == .teams)
    #expect(teams?.url.absoluteString.hasSuffix("meeting_x") == true)
    #expect(MeetingLink.detect(meetingLink: nil, location: "zoom.us/j/987")?.url.absoluteString == "https://zoom.us/j/987")
    #expect(MeetingLink.detect(meetingLink: nil, location: "https://teams.live.com/meet/1")?.provider == .teams)
    #expect(MeetingLink.detect(meetingLink: nil, location: "https://agency.zoomgov.com/j/5")?.provider == .zoom)

    // Not meeting links: other hosts in free text, look-alike hosts, plain http, credentials and plain places.
    #expect(MeetingLink.detect(meetingLink: nil, location: "https://example.com/zoom.us/j/1") == nil)
    #expect(MeetingLink.detect(meetingLink: nil, location: "https://zoom.us.example.com/j/1") == nil)
    #expect(MeetingLink.detect(meetingLink: nil, location: "https://notzoom.us/j/1") == nil)
    #expect(MeetingLink.detect(meetingLink: "http://meet.google.com/abc", location: nil) == nil)
    #expect(MeetingLink.detect(meetingLink: "https://user:secret@meet.google.com/abc", location: nil) == nil)
    #expect(MeetingLink.detect(meetingLink: "javascript:alert(1)", location: "Engineering 101") == nil)
    #expect(MeetingLink.detect(meetingLink: nil, location: nil) == nil)
    // A rejected conference link still lets a location link through.
    #expect(MeetingLink.detect(meetingLink: "ftp://x", location: "https://meet.google.com/xyz")?.provider == .meet)
}

// MARK: Glance

@Test func glanceLeadsWithAMeetingInProgressThenTheNextEvent() throws {
    let calendar = try zone("America/New_York")
    let now = try moment("2026-10-13T14:30:00Z")
    let events = [
        try timedEvent("lecture", "2026-10-13T14:00:00Z", "2026-10-13T15:00:00Z"),
        try timedEvent("call", "2026-10-13T14:15:00Z", "2026-10-13T15:00:00Z", link: "https://meet.google.com/abc"),
        try timedEvent("later", "2026-10-13T16:00:00Z", "2026-10-13T17:00:00Z", location: "https://zoom.us/j/1"),
    ]
    let days = NotchAgenda.upcoming(from: now, calendar: calendar) { _ in ([list("a", events)], true) }
    #expect(NotchGlance.lead(in: days, hasMeeting: { MeetingLink.detect($0) != nil })?.row.event.id == "call")
    #expect(NotchGlance.lead(in: days, hasMeeting: { _ in false })?.row.event.id == "later")

    let start = try moment("2026-10-13T15:00:00Z"), end = try moment("2026-10-13T16:00:00Z")
    #expect(NotchGlance.countdown(start: start, end: end, now: start.addingTimeInterval(-12 * 60 + 20)) == "in 12 min")
    #expect(NotchGlance.countdown(start: start, end: end, now: start.addingTimeInterval(-1)) == "in 1 min")
    #expect(NotchGlance.countdown(start: start, end: end, now: start.addingTimeInterval(-125 * 60)) == "in 2 h 5 min")
    #expect(NotchGlance.countdown(start: start, end: end, now: start.addingTimeInterval(-120 * 60)) == "in 2 h")
    #expect(NotchGlance.countdown(start: start, end: end, now: start.addingTimeInterval(-50 * 3600)) == "in 2 days")
    #expect(NotchGlance.countdown(start: start, end: end, now: start) == "1 h left")
    #expect(NotchGlance.countdown(start: start, end: end, now: start.addingTimeInterval(20 * 60 + 30)) == "39 min left")
    #expect(NotchGlance.countdown(start: start, end: end, now: end.addingTimeInterval(-20)) == "now")
}

// MARK: Quick event

@Test func quickEventDraftsStartAtTheNextQuarterHourAndBuildSimpleTimedEvents() throws {
    let calendar = try zone("America/New_York")
    let now = try moment("2026-10-13T14:31:10Z") // 10:31:10 AM
    #expect(QuickEventDraft.defaultStart(on: now, now: now, calendar: calendar) == (try moment("2026-10-13T14:45:00Z")))
    #expect(QuickEventDraft.defaultStart(on: now, now: try moment("2026-10-13T14:40:00Z"), calendar: calendar)
        == (try moment("2026-10-13T14:45:00Z")))
    #expect(QuickEventDraft.defaultStart(on: now, now: try moment("2026-10-13T14:40:01Z"), calendar: calendar)
        == (try moment("2026-10-13T15:00:00Z")))
    let tomorrow = NotchMonth.day(now, movedBy: 1, calendar: calendar)
    #expect(QuickEventDraft.defaultStart(on: tomorrow, now: now, calendar: calendar) == (try moment("2026-10-14T13:00:00Z")))

    var draft = QuickEventDraft.starting(on: now, now: now, calendar: calendar)
    #expect(draft.minutes == 30)
    #expect(draft.fields(zone: "America/New_York") == nil)
    draft.title = "   "
    #expect(draft.fields(zone: nil) == nil)
    draft.title = "  Study group  "
    draft.minutes = 45
    let fields = try #require(draft.fields(zone: "America/New_York"))
    #expect(fields.title == "Study group")
    #expect(fields.timing == .timed(start: try moment("2026-10-13T14:45:00Z"), end: try moment("2026-10-13T15:30:00Z"),
                                    timeZone: "America/New_York"))
    draft.title = String(repeating: "x", count: QuickEventDraft.maximumTitleLength + 1)
    #expect(draft.fields(zone: nil) == nil)
    draft.title = "Valid"
    draft.minutes = 0
    #expect(draft.fields(zone: nil) == nil)
}

// MARK: Meeting notifications


@Test func meetingNotificationsPlanLinkedEventsAMinuteBeforeTheyStart() throws {
    let calendar = try zone("America/New_York")
    let now = try moment("2026-10-13T14:30:00Z")
    let candidates = [
        try candidate("soon", starts: "2026-10-13T15:00:00Z"),
        try candidate("plain", starts: "2026-10-13T15:30:00Z", link: false, title: "Lecture"),
        try candidate("too-soon", starts: "2026-10-13T14:30:30Z"),
        try candidate("started", starts: "2026-10-13T14:00:00Z"),
        try candidate("far", starts: "2026-10-14T15:00:00Z"),
        try candidate("tomorrow", starts: "2026-10-14T13:00:00Z"),
        // The same event from a second calendar.
        try candidate("soon", starts: "2026-10-13T15:00:00Z"),
    ]
    let plan = MeetingAlertPlanner.plan(candidates, settings: .init(), now: now, calendar: calendar)
    #expect(plan.map(\.eventID) == ["soon", "tomorrow"])
    #expect(plan.first?.fireDate == (try moment("2026-10-13T14:59:00Z")))
    #expect(plan.first?.title == "Meeting soon")
    #expect(plan.first.map { spaced($0.body) } == "Starts at 11:00 AM · Zoom")
    #expect(plan.first?.joinable == true)
    #expect(plan.allSatisfy { $0.identifier.hasPrefix("eave.meeting.") })
    #expect(plan.first?.identifier == MeetingAlertPlanner.identifier(eventID: "soon", start: try moment("2026-10-13T15:00:00Z")))
    #expect(MeetingAlertPlanner.identifier(eventID: "soon", start: now) != MeetingAlertPlanner.identifier(eventID: "soon", start: now.addingTimeInterval(60)))
    #expect(plan.first?.identifier.contains("soon") == false)

    let all = MeetingAlertPlanner.plan(candidates, settings: .init(scope: .allEvents, leadMinutes: 5), now: now, calendar: calendar)
    #expect(all.map(\.eventID) == ["soon", "plain", "tomorrow"])
    #expect(all[1].category == MeetingAlertPlanner.eventCategory)
    #expect(spaced(all[1].body) == "Starts at 11:30 AM")
    #expect(all[0].fireDate == (try moment("2026-10-13T14:55:00Z")))
    #expect(MeetingAlertPlanner.plan(candidates, settings: .init(scope: .off), now: now, calendar: calendar).isEmpty)

    let private_ = MeetingAlertPlanner.plan(candidates, settings: .init(scope: .allEvents, showsTitles: false), now: now,
                                            calendar: calendar)
    #expect(private_.map(\.title) == ["Meeting starting soon", "Event starting soon", "Meeting starting soon"])
}

@Test func meetingNotificationsSkipCustomQuietHoursAndPausedDaysAndStayCapped() throws {
    let calendar = try zone("America/New_York")
    let now = try moment("2026-10-13T14:30:00Z")
    let evening = try candidate("evening", starts: "2026-10-14T02:00:00Z") // 10 PM
    let morning = try candidate("morning", starts: "2026-10-14T13:00:00Z") // 9 AM tomorrow
    let quiet = try #require(QuietHours(startMinute: 21 * 60, endMinute: 7 * 60))
    let quieted = MeetingAlertPlanner.plan([evening, morning], settings: .init(quietHours: quiet), now: now, calendar: calendar)
    #expect(quieted.map(\.eventID) == ["morning"])
    let paused = MeetingAlertPlanner.plan([evening, morning], settings: .init(pausedDay: "2026-10-13"), now: now, calendar: calendar)
    #expect(paused.map(\.eventID) == ["morning"])

    let many = try (0..<12).map { try candidate("m\($0)", starts: "2026-10-13T\(15 + $0):00:00Z") }
    let capped = MeetingAlertPlanner.plan(many, settings: .init(), now: now, calendar: calendar)
    #expect(capped.count == MeetingAlertPlanner.cap)
    #expect(capped.map(\.eventID) == (0..<8).map { "m\($0)" })
}

@Test func meetingNotificationChangesKeepMatchingRequestsAndTouchOnlyTheirPrefix() throws {
    let calendar = try zone("America/New_York")
    let now = try moment("2026-10-13T14:30:00Z")
    let plan = MeetingAlertPlanner.plan([try candidate("a", starts: "2026-10-13T15:00:00Z"),
                                         try candidate("b", starts: "2026-10-13T16:00:00Z")],
                                        settings: .init(), now: now, calendar: calendar)
    let a = plan[0], b = plan[1]
    let pending = [
        PendingMeetingAlert(identifier: a.identifier, title: a.title, body: a.body, category: a.category,
                            fireDate: a.fireDate.addingTimeInterval(10)),
        PendingMeetingAlert(identifier: b.identifier, title: "Old title", body: b.body, category: b.category, fireDate: b.fireDate),
        PendingMeetingAlert(identifier: "eave.meeting.cancelled", title: "Gone", body: "", category: "", fireDate: now),
        PendingMeetingAlert(identifier: "eave.nudge.x", title: "Nudge", body: "", category: "", fireDate: now),
    ]
    let changes = MeetingAlertPlanner.changes(pending: pending, plan: plan)
    #expect(changes.remove == ["eave.meeting.cancelled"])
    #expect(changes.add.map(\.identifier) == [b.identifier])

    let moved = [PendingMeetingAlert(identifier: a.identifier, title: a.title, body: a.body, category: a.category,
                                     fireDate: a.fireDate.addingTimeInterval(120))]
    #expect(MeetingAlertPlanner.changes(pending: moved, plan: [a]).add.map(\.identifier) == [a.identifier])
    #expect(MeetingAlertPlanner.changes(pending: pending, plan: []).remove.count == 3)
}

// MARK: Weather

@Test func wmoCodesMapToSymbolsWithNightVariants() {
    let expected: [(Int, String, String)] = [
        (0, "sun.max.fill", "moon.stars.fill"), (1, "cloud.sun.fill", "cloud.moon.fill"), (2, "cloud.sun.fill", "cloud.moon.fill"),
        (3, "cloud.fill", "cloud.fill"), (45, "cloud.fog.fill", "cloud.fog.fill"), (48, "cloud.fog.fill", "cloud.fog.fill"),
        (51, "cloud.drizzle.fill", "cloud.drizzle.fill"), (55, "cloud.drizzle.fill", "cloud.drizzle.fill"),
        (56, "cloud.sleet.fill", "cloud.sleet.fill"), (61, "cloud.rain.fill", "cloud.rain.fill"),
        (63, "cloud.rain.fill", "cloud.rain.fill"), (65, "cloud.heavyrain.fill", "cloud.heavyrain.fill"),
        (67, "cloud.sleet.fill", "cloud.sleet.fill"), (71, "cloud.snow.fill", "cloud.snow.fill"),
        (75, "cloud.snow.fill", "cloud.snow.fill"), (77, "snowflake", "snowflake"),
        (80, "cloud.sun.rain.fill", "cloud.moon.rain.fill"), (82, "cloud.heavyrain.fill", "cloud.heavyrain.fill"),
        (85, "cloud.snow.fill", "cloud.snow.fill"), (95, "cloud.bolt.rain.fill", "cloud.bolt.rain.fill"),
        (96, "cloud.hail.fill", "cloud.hail.fill"), (99, "cloud.hail.fill", "cloud.hail.fill"),
        (4, "thermometer.medium", "thermometer.medium"), (-1, "thermometer.medium", "thermometer.medium"),
    ]
    for (code, day, night) in expected {
        #expect(WeatherCondition(code: code).symbol(isDay: true) == day, "code \(code)")
        #expect(WeatherCondition(code: code).symbol(isDay: false) == night, "code \(code)")
    }
    #expect(WeatherCondition(code: 3).description == "Cloudy")
    #expect(WeatherCondition(code: 1234).description == "Weather")
}


@Test func openMeteoResponsesDecodeWithoutCoordinates() throws {
    let fetched = try moment("2026-12-23T15:20:00Z")
    let report = try OpenMeteo.decode(Data(forecastFixture.utf8), fetchedAt: fetched)
    #expect(report.temperature == -1.6)
    #expect(report.code == 71)
    #expect(report.isDay)
    #expect(report.symbol == "cloud.snow.fill")
    #expect(report.high == 1.4)
    #expect(report.low == -4.2)
    #expect(report.precipitationChance == 65)
    #expect(report.sunrise == (try moment("2026-12-23T12:39:00Z")))
    #expect(report.sunset == (try moment("2026-12-23T21:58:00Z")))
    #expect(report.timeZone == "America/New_York")
    #expect(report.fetchedAt == fetched)
    // The cached form holds no coordinates.
    let cached = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
    #expect(!cached.contains("40.71") && !cached.contains("latitude"))
    #expect(try JSONDecoder().decode(WeatherReport.self, from: Data(cached.utf8)) == report)

    // Missing daily values are optional; a missing current block or garbage is malformed.
    let minimal = #"{"current":{"temperature_2m":12.0,"weather_code":0},"daily":{"temperature_2m_max":[null]}}"#
    let sparse = try OpenMeteo.decode(Data(minimal.utf8), fetchedAt: fetched)
    #expect(sparse.high == nil && sparse.sunrise == nil && sparse.isDay)
    #expect(throws: OpenMeteo.Failure.malformed) { try OpenMeteo.decode(Data(#"{"daily":{}}"#.utf8), fetchedAt: fetched) }
    #expect(throws: OpenMeteo.Failure.malformed) { try OpenMeteo.decode(Data("<html>".utf8), fetchedAt: fetched) }
}

@Test func openMeteoRequestsSendOnlyRoundedCoordinates() throws {
    let url = try #require(OpenMeteo.request(latitude: 40.712_78, longitude: -74.005_97))
    let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    let query = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    #expect(parts.scheme == "https" && parts.host == "api.open-meteo.com" && parts.path == "/v1/forecast")
    #expect(query["latitude"] == "40.71")
    #expect(query["longitude"] == "-74.01")
    #expect(query["timezone"] == "auto")
    #expect(query["current"] == "temperature_2m,weather_code,is_day")
    #expect(query["daily"] == "temperature_2m_max,temperature_2m_min,precipitation_probability_max,sunrise,sunset")
    #expect(!url.absoluteString.contains("44362"))
    #expect(OpenMeteo.request(latitude: 91, longitude: 0) == nil)
    #expect(OpenMeteo.request(latitude: .nan, longitude: 0) == nil)
    #expect(OpenMeteo.approximate(-0.001) == 0)
    #expect(OpenMeteo.approximate(12.345_6) == 12.35)
}

@Test func weatherUnitsFollowTheLocaleUnlessChosen() {
    let us = Locale(identifier: "en_US"), uk = Locale(identifier: "en_GB")
    #expect(WeatherUnit.automatic.resolved(locale: us) == .fahrenheit)
    #expect(WeatherUnit.automatic.resolved(locale: uk) == .celsius)
    #expect(WeatherUnit.celsius.resolved(locale: us) == .celsius)
    #expect(WeatherUnit.automatic.compact(-1.6, locale: us) == "29°")
    #expect(WeatherUnit.automatic.compact(-1.6, locale: uk) == "-2°")
    #expect(WeatherUnit.fahrenheit.compact(100, locale: uk) == "212°")
    #expect(WeatherUnit.celsius.spoken(1.2, locale: us) == "1 degree Celsius")
    #expect(WeatherUnit.fahrenheit.spoken(20, locale: uk) == "68 degrees Fahrenheit")
}

@Test func weatherRefreshesAtMostHourlyAndHidesExpiredCache() throws {
    let now = try moment("2026-12-23T15:00:00Z")
    #expect(WeatherCadence.isDue(lastAttempt: nil, now: now))
    #expect(!WeatherCadence.isDue(lastAttempt: now.addingTimeInterval(-59 * 60), now: now))
    #expect(WeatherCadence.isDue(lastAttempt: now.addingTimeInterval(-3600), now: now))
    // A clock moved backwards doesn't block refresh.
    #expect(WeatherCadence.isDue(lastAttempt: now.addingTimeInterval(3 * 3600), now: now))
    #expect(WeatherCadence.nextAttempt(after: now.addingTimeInterval(-600), now: now) == now.addingTimeInterval(3000))
    #expect(WeatherCadence.nextAttempt(after: nil, now: now) == now)

    func report(fetched: Date, zone: String = "America/New_York") -> WeatherReport {
        WeatherReport(fetchedAt: fetched, temperature: 1, code: 0, isDay: true, high: nil, low: nil,
                      precipitationChance: nil, sunrise: nil, sunset: nil, timeZone: zone)
    }
    #expect(WeatherCadence.freshness(of: report(fetched: now.addingTimeInterval(-1800)), now: now) == .fresh)
    #expect(WeatherCadence.freshness(of: report(fetched: now.addingTimeInterval(-7200)), now: now) == .stale(age: 7200))
    #expect(WeatherCadence.freshness(of: report(fetched: now.addingTimeInterval(-7 * 3600)), now: now) == .expired)
    // 10 AM in New York; a report from before local midnight is yesterday's.
    #expect(WeatherCadence.freshness(of: report(fetched: try moment("2026-12-23T04:30:00Z")), now: now) == .expired)
    #expect(WeatherCadence.freshness(of: report(fetched: now.addingTimeInterval(3600)), now: now) == .expired)
    #expect(WeatherCadence.ageLabel(7200) == "Updated 2 h ago")
    #expect(WeatherCadence.ageLabel(50 * 60) == "Updated 50 min ago")
}
}
