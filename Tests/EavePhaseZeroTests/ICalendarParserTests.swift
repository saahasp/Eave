import Foundation
import EaveDomain
import Testing

/// Synthetic iCalendar documents only.
struct ICalendarParserTests {
    private let eastern = TimeZone(identifier: "America/New_York")!

    private func document(_ events: String, extra: String = "", newline: String = "\r\n") -> Data {
        let body = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Synthetic//Test//EN"] + (extra.isEmpty ? [] : [extra])
            + [events, "END:VCALENDAR"]
        return Data(body.joined(separator: "\n").replacingOccurrences(of: "\n", with: newline).utf8)
    }

    private func event(_ uid: String?, start: String?, summary: String? = "Synthetic item", more: [String] = []) -> String {
        (["BEGIN:VEVENT"] + (uid.map { ["UID:\($0)"] } ?? []) + (start.map { [$0] } ?? [])
            + (summary.map { ["SUMMARY:\($0)"] } ?? []) + more + ["END:VEVENT"]).joined(separator: "\n")
    }

    private func parse(_ data: Data, limits: ICalendarParser.Limits = .standard) throws -> ICalendarDocument {
        try ICalendarParser.parse(data, floatingZone: eastern, limits: limits)
    }

    private func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, zone: TimeZone? = nil) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone ?? TimeZone(identifier: "UTC")!
        return calendar.date(from: .init(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test func foldingAndEscapingAcrossLineEndings() throws {
        let folded = """
            BEGIN:VEVENT
            UID:event-assignment-1
            DTSTART:20270115T170000Z
            SUMMARY:Problem set\\, part one\\; draft
             \tcontinued \\\\ done [SYN-101]
            DESCRIPTION:Line one\\nLine two\\NLine three
            END:VEVENT
            """
        for newline in ["\r\n", "\n"] {
            let parsed = try parse(document(folded, newline: newline))
            let item = try #require(parsed.events.first)
            #expect(item.summary == "Problem set, part one; draft\tcontinued \\ done [SYN-101]")
            #expect(item.description == "Line one\nLine two\nLine three")
            #expect(item.start == .instant(utc(2027, 1, 15, 17, 0)))
        }
    }

    @Test func eachDateFormResolves() throws {
        let events = [
            event("a", start: "DTSTART;VALUE=DATE:20270120"),
            event("b", start: "DTSTART:20270121"),
            event("c", start: "DTSTART:20270122T150000Z"),
            event("d", start: "DTSTART;VALUE=DATE-TIME:20270123T150000Z"),
            event("e", start: "DTSTART;TZID=America/New_York:20270124T090000"),
            event("f", start: "DTSTART;TZID=\"America/Los_Angeles\":20270125T090000"),
            event("g", start: "DTSTART:20270126T090000"),
            event("h", start: "DTSTART;TZID=UTC:20270127T090000"),
        ].joined(separator: "\n")
        let parsed = try parse(document(events))
        let starts = Dictionary(uniqueKeysWithValues: parsed.events.map { ($0.uid, $0.start) })
        #expect(starts["a"] == .day(GoogleDay("2027-01-20")!))
        #expect(starts["b"] == .day(GoogleDay("2027-01-21")!))
        #expect(starts["c"] == .instant(utc(2027, 1, 22, 15, 0)))
        #expect(starts["d"] == .instant(utc(2027, 1, 23, 15, 0)))
        #expect(starts["e"] == .instant(utc(2027, 1, 24, 14, 0)))
        #expect(starts["f"] == .instant(utc(2027, 1, 25, 17, 0)))
        #expect(starts["g"] == .instant(utc(2027, 1, 26, 9, 0, zone: eastern)))
        #expect(starts["h"] == .instant(utc(2027, 1, 27, 9, 0)))
        #expect(parsed.skipped == 0)
    }

    @Test func vtimezoneRulesAndLocationResolveUnknownTZIDs() throws {
        let zones = """
            BEGIN:VTIMEZONE
            TZID:Synthetic Eastern
            BEGIN:STANDARD
            DTSTART:19701101T020000
            RRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=1SU
            TZOFFSETFROM:-0400
            TZOFFSETTO:-0500
            END:STANDARD
            BEGIN:DAYLIGHT
            DTSTART:19700308T020000
            RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=2SU
            TZOFFSETFROM:-0500
            TZOFFSETTO:-0400
            END:DAYLIGHT
            END:VTIMEZONE
            BEGIN:VTIMEZONE
            TZID:Synthetic Pacific Label
            X-LIC-LOCATION:America/Los_Angeles
            END:VTIMEZONE
            BEGIN:VTIMEZONE
            TZID:Synthetic Fixed
            BEGIN:STANDARD
            DTSTART:19700101T000000
            TZOFFSETTO:+0530
            END:STANDARD
            END:VTIMEZONE
            """
        let events = [
            event("winter", start: "DTSTART;TZID=Synthetic Eastern:20270115T120000"),
            event("summer", start: "DTSTART;TZID=Synthetic Eastern:20270715T120000"),
            event("located", start: "DTSTART;TZID=Synthetic Pacific Label:20270715T120000"),
            event("fixed", start: "DTSTART;TZID=Synthetic Fixed:20270715T120000"),
            event("unknown", start: "DTSTART;TZID=Nowhere/Synthetic:20270715T120000"),
        ].joined(separator: "\n")
        let parsed = try parse(document(events, extra: zones))
        let starts = Dictionary(uniqueKeysWithValues: parsed.events.map { ($0.uid, $0.start) })
        #expect(starts["winter"] == .instant(utc(2027, 1, 15, 17, 0)))
        #expect(starts["summer"] == .instant(utc(2027, 7, 15, 16, 0)))
        #expect(starts["located"] == .instant(utc(2027, 7, 15, 19, 0)))
        #expect(starts["fixed"] == .instant(utc(2027, 7, 15, 6, 30)))
        #expect(starts["unknown"] == nil)
        #expect(parsed.skipped == 1)
    }

    @Test func daylightSavingBoundaryMatchesFoundation() throws {
        // March 14, 2027 is the second Sunday of March: 01:30 is EST and 03:30 is EDT.
        let zones = """
            BEGIN:VTIMEZONE
            TZID:Synthetic Eastern
            BEGIN:STANDARD
            DTSTART:19701101T020000
            RRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=1SU
            TZOFFSETTO:-0500
            END:STANDARD
            BEGIN:DAYLIGHT
            DTSTART:19700308T020000
            RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=2SU
            TZOFFSETTO:-0400
            END:DAYLIGHT
            END:VTIMEZONE
            """
        let events = [
            event("before", start: "DTSTART;TZID=America/New_York:20270314T013000"),
            event("after", start: "DTSTART;TZID=America/New_York:20270314T033000"),
            event("rule-before", start: "DTSTART;TZID=Synthetic Eastern:20270314T013000"),
            event("rule-after", start: "DTSTART;TZID=Synthetic Eastern:20270314T033000"),
        ].joined(separator: "\n")
        let starts = Dictionary(uniqueKeysWithValues: try parse(document(events, extra: zones)).events.map { ($0.uid, $0.start) })
        #expect(starts["before"] == .instant(utc(2027, 3, 14, 6, 30)))
        #expect(starts["after"] == .instant(utc(2027, 3, 14, 7, 30)))
        #expect(starts["rule-before"] == starts["before"])
        #expect(starts["rule-after"] == starts["after"])
    }

    @Test func lateNightDeadlineStaysOnItsLocalDay() throws {
        // Canvas emits 11:59 PM Eastern as the next day's 04:59 UTC.
        let parsed = try parse(document(event("event-assignment-9", start: "DTSTART:20270116T045900Z",
                                              more: ["DTEND:20270116T045900Z"])))
        let item = try #require(parsed.events.first)
        #expect(item.start == .instant(utc(2027, 1, 15, 23, 59, zone: eastern)))
        #expect(item.start.day(in: eastern) == GoogleDay("2027-01-15"))
        #expect(item.end == item.start)
        #expect(DueDeadline.day(GoogleDay("2027-01-15")!).day(in: TimeZone(identifier: "Asia/Tokyo")!) == GoogleDay("2027-01-15"))
    }

    @Test func eventsMissingRequiredFieldsAreSkipped() throws {
        let events = [
            event(nil, start: "DTSTART:20270115T170000Z"),
            event("no-start", start: nil),
            event("bad-date", start: "DTSTART;VALUE=DATE:20270230"),
            event("bad-time", start: "DTSTART:20270115T250000Z"),
            event("no-summary", start: "DTSTART:20270115T170000Z", summary: nil),
        ].joined(separator: "\n")
        let parsed = try parse(document(events))
        #expect(parsed.events.map(\.uid) == ["no-summary"])
        #expect(parsed.events.first?.summary == "")
        #expect(parsed.skipped == 4)
    }

    @Test func oversizeAndMalformedInputIsRejected() throws {
        let tight = ICalendarParser.Limits(maxBytes: 400, maxEvents: 2, maxLineLength: 120)
        let many = (1...3).map { event("u\($0)", start: "DTSTART:20270115T170000Z") }.joined(separator: "\n")
        #expect(throws: ICalendarParser.Failure.tooManyEvents) {
            try parse(document(many), limits: .init(maxBytes: 10_000, maxEvents: 2, maxLineLength: 120))
        }
        #expect(throws: ICalendarParser.Failure.tooLarge) {
            try parse(document(event("big", start: "DTSTART:20270115T170000Z", summary: String(repeating: "x", count: 500))),
                      limits: tight)
        }
        #expect(throws: ICalendarParser.Failure.tooLarge) {
            try parse(document(event("long", start: "DTSTART:20270115T170000Z", summary: String(repeating: "y", count: 200))),
                      limits: .init(maxBytes: 10_000, maxEvents: 5, maxLineLength: 120))
        }
        #expect(throws: ICalendarParser.Failure.notUTF8) { try parse(Data([0x42, 0x45, 0xFF, 0xFE])) }
        let malformed = [
            "BEGIN:VEVENT\r\nUID:x\r\nEND:VEVENT",
            "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:x\r\nEND:VCALENDAR",
            "BEGIN:VCALENDAR\r\nthis line has no colon\r\nEND:VCALENDAR",
            "BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\nBEGIN:VCALENDAR\r\nEND:VCALENDAR",
            " leading continuation\r\nBEGIN:VCALENDAR\r\nEND:VCALENDAR",
            "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nBEGIN:VEVENT\r\nEND:VEVENT\r\nEND:VEVENT\r\nEND:VCALENDAR",
            "BEGIN:VCALENDAR\r\nX-PARAM;BROKEN:value\r\nEND:VCALENDAR",
            "",
        ]
        for text in malformed {
            #expect(throws: ICalendarParser.Failure.self) { try parse(Data(text.utf8)) }
        }
        // Unknown components and properties are ignored rather than rejected.
        let tolerant = document(event("ok", start: "DTSTART:20270115T170000Z", more: [
            "BEGIN:VALARM", "TRIGGER:-PT15M", "END:VALARM", "X-SYNTHETIC;LANG=en:value",
        ]))
        #expect(try parse(tolerant).events.map(\.uid) == ["ok"])
    }
}
