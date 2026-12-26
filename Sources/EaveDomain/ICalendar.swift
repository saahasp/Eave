import Foundation

/// A deadline is either a civil date or an absolute instant. Date-only values are never converted to instants.
public enum DueDeadline: Codable, Hashable, Sendable {
    case day(GoogleDay)
    case instant(Date)

    /// The civil day the deadline falls on in `zone`.
    public func day(in zone: TimeZone) -> GoogleDay {
        switch self {
        case .day(let day): day
        case .instant(let date): GoogleDay(date, in: zone)
        }
    }
}

public struct ICalendarEvent: Equatable, Sendable {
    public let uid: String
    public let summary: String
    public let start: DueDeadline
    public let end: DueDeadline?
    public let url: String?
    public let description: String?
}

public struct ICalendarDocument: Equatable, Sendable {
    public let events: [ICalendarEvent]
    /// Events dropped because they lacked a UID or a usable DTSTART.
    public let skipped: Int
}

/// A strict subset of RFC 5545 for read-only deadline feeds. All input is untrusted (ADR 0008).
public enum ICalendarParser {
    public struct Limits: Sendable {
        public var maxBytes: Int
        public var maxEvents: Int
        public var maxLineLength: Int

        public static let standard = Self(maxBytes: 8 * 1024 * 1024, maxEvents: 5_000, maxLineLength: 64 * 1024)

        public init(maxBytes: Int, maxEvents: Int, maxLineLength: Int) {
            self.maxBytes = maxBytes
            self.maxEvents = maxEvents
            self.maxLineLength = maxLineLength
        }
    }

    public enum Failure: Error, Equatable, Sendable {
        case tooLarge
        case tooManyEvents
        case notUTF8
        /// A structural problem. The line number refers to the unfolded document and contains no content.
        case malformed(line: Int)
    }

    struct Property {
        let name: String
        let parameters: [String: String]
        let value: String
    }

    public static func parse(_ data: Data, floatingZone: TimeZone, limits: Limits = .standard) throws(Failure) -> ICalendarDocument {
        guard data.count <= limits.maxBytes else { throw .tooLarge }
        guard let text = String(data: data, encoding: .utf8) else { throw .notUTF8 }
        let lines = try unfold(text, maxLineLength: limits.maxLineLength)

        var stack: [String] = []
        var current: [Property] = []
        var events: [[Property]] = []
        var zones: [[String: [Property]]] = []
        var zoneBlock: [String: [Property]] = [:]
        var zoneRule: [Property] = []
        var zoneRuleName = ""
        var sawCalendar = false

        for (index, line) in lines.enumerated() {
            let number = index + 1
            guard let property = parseProperty(line) else { throw .malformed(line: number) }
            switch property.name {
            case "BEGIN":
                let component = property.value.uppercased()
                guard !component.isEmpty, stack.count < 8 else { throw .malformed(line: number) }
                if stack.isEmpty {
                    guard component == "VCALENDAR", !sawCalendar else { throw .malformed(line: number) }
                    sawCalendar = true
                } else if component == "VEVENT" {
                    guard stack == ["VCALENDAR"] else { throw .malformed(line: number) }
                    current = []
                } else if component == "VTIMEZONE" {
                    guard stack == ["VCALENDAR"] else { throw .malformed(line: number) }
                    zoneBlock = [:]
                } else if component == "STANDARD" || component == "DAYLIGHT" {
                    guard stack == ["VCALENDAR", "VTIMEZONE"] else { throw .malformed(line: number) }
                    zoneRule = []
                    zoneRuleName = component
                }
                stack.append(component)
            case "END":
                let component = property.value.uppercased()
                guard stack.last == component else { throw .malformed(line: number) }
                stack.removeLast()
                if component == "VEVENT" {
                    events.append(current)
                    guard events.count <= limits.maxEvents else { throw .tooManyEvents }
                } else if component == "VTIMEZONE" {
                    zones.append(zoneBlock)
                } else if (component == "STANDARD" || component == "DAYLIGHT") && stack == ["VCALENDAR", "VTIMEZONE"] {
                    zoneBlock[zoneRuleName, default: []].append(contentsOf: zoneRule + [Property(name: "X-Eave-END", parameters: [:], value: "")])
                }
            default:
                guard !stack.isEmpty else { throw .malformed(line: number) }
                switch stack {
                case ["VCALENDAR", "VEVENT"]: current.append(property)
                case ["VCALENDAR", "VTIMEZONE"]: zoneBlock["", default: []].append(property)
                case ["VCALENDAR", "VTIMEZONE", "STANDARD"], ["VCALENDAR", "VTIMEZONE", "DAYLIGHT"]: zoneRule.append(property)
                default: break
                }
            }
        }
        guard sawCalendar, stack.isEmpty else { throw .malformed(line: lines.count) }

        let resolver = ZoneResolver(blocks: zones)
        var skipped = 0
        let parsed = events.compactMap { properties -> ICalendarEvent? in
            func first(_ name: String) -> Property? { properties.first { $0.name == name } }
            guard let uid = first("UID").map({ unescape($0.value) })?.trimmingCharacters(in: .whitespaces), !uid.isEmpty,
                  let startProperty = first("DTSTART"),
                  let start = deadline(startProperty, resolver: resolver, floating: floatingZone) else {
                skipped += 1
                return nil
            }
            let end = first("DTEND").flatMap { deadline($0, resolver: resolver, floating: floatingZone) }
            return ICalendarEvent(uid: uid, summary: first("SUMMARY").map { unescape($0.value) } ?? "",
                                  start: start, end: end,
                                  url: first("URL").map { $0.value.trimmingCharacters(in: .whitespaces) },
                                  description: first("DESCRIPTION").map { unescape($0.value) })
        }
        return ICalendarDocument(events: parsed, skipped: skipped)
    }

    // MARK: Lines

    static func unfold(_ text: String, maxLineLength: Int) throws(Failure) -> [String] {
        var lines: [String] = []
        var number = 0
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            number += 1
            var line = Substring(raw)
            if line.last == "\r" { line = line.dropLast() }
            if let first = line.first, first == " " || first == "\t" {
                guard !lines.isEmpty else { throw .malformed(line: number) }
                lines[lines.count - 1] += line.dropFirst()
                guard lines[lines.count - 1].utf8.count <= maxLineLength else { throw .tooLarge }
            } else if !line.isEmpty {
                guard line.utf8.count <= maxLineLength else { throw .tooLarge }
                lines.append(String(line))
            }
        }
        return lines
    }

    static func parseProperty(_ line: String) -> Property? {
        var name = ""
        var parameters: [String: String] = [:]
        var index = line.startIndex
        func readToken() -> String {
            let start = index
            while index < line.endIndex, line[index] != ";", line[index] != ":", line[index] != "=" { index = line.index(after: index) }
            return String(line[start..<index])
        }
        name = readToken().uppercased()
        guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return nil }
        while index < line.endIndex, line[index] == ";" {
            index = line.index(after: index)
            let key = readToken().uppercased()
            guard !key.isEmpty, index < line.endIndex, line[index] == "=" else { return nil }
            index = line.index(after: index)
            var value = ""
            if index < line.endIndex, line[index] == "\"" {
                index = line.index(after: index)
                guard let close = line[index...].firstIndex(of: "\"") else { return nil }
                value = String(line[index..<close])
                index = line.index(after: close)
            } else {
                let start = index
                while index < line.endIndex, line[index] != ";", line[index] != ":" { index = line.index(after: index) }
                value = String(line[start..<index])
            }
            parameters[key] = value
        }
        guard index < line.endIndex, line[index] == ":" else { return nil }
        return Property(name: name, parameters: parameters, value: String(line[line.index(after: index)...]))
    }

    static func unescape(_ value: String) -> String {
        var result = ""
        var escaping = false
        for character in value {
            if escaping {
                switch character {
                case "n", "N": result.append("\n")
                default: result.append(character)
                }
                escaping = false
            } else if character == "\\" {
                escaping = true
            } else {
                result.append(character)
            }
        }
        if escaping { result.append("\\") }
        return result
    }

    // MARK: Dates

    static func deadline(_ property: Property, resolver: ZoneResolver, floating: TimeZone) -> DueDeadline? {
        let value = property.value.trimmingCharacters(in: .whitespaces)
        let kind = property.parameters["VALUE"]?.uppercased()
        if kind == "DATE" || (kind == nil && value.count == 8) {
            guard value.count == 8, value.allSatisfy(\.isASCIIDigit) else { return nil }
            let raw = "\(value.prefix(4))-\(value.dropFirst(4).prefix(2))-\(value.suffix(2))"
            return GoogleDay(raw).map(DueDeadline.day)
        }
        guard kind == nil || kind == "DATE-TIME" else { return nil }
        let utc = value.hasSuffix("Z") || value.hasSuffix("z")
        let digits = utc ? String(value.dropLast()) : value
        guard digits.count == 15, digits[digits.index(digits.startIndex, offsetBy: 8)] == "T" || digits[digits.index(digits.startIndex, offsetBy: 8)] == "t"
        else { return nil }
        let date = digits.prefix(8), time = digits.suffix(6)
        guard (date + time).allSatisfy(\.isASCIIDigit) else { return nil }
        var components = DateComponents()
        components.year = Int(date.prefix(4))
        components.month = Int(date.dropFirst(4).prefix(2))
        components.day = Int(date.suffix(2))
        components.hour = Int(time.prefix(2))
        components.minute = Int(time.dropFirst(2).prefix(2))
        components.second = Int(time.suffix(2))
        guard let month = components.month, (1...12).contains(month), let day = components.day, (1...31).contains(day),
              let hour = components.hour, (0...23).contains(hour), let minute = components.minute, (0...59).contains(minute),
              let second = components.second, (0...60).contains(second) else { return nil }
        if utc { return civil(components, in: TimeZone(identifier: "UTC")!).map(DueDeadline.instant) }
        if let tzid = property.parameters["TZID"] {
            return resolver.instant(for: components, tzid: tzid).map(DueDeadline.instant)
        }
        return civil(components, in: floating).map(DueDeadline.instant)
    }

    static func civil(_ components: DateComponents, in zone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard let date = calendar.date(from: components) else { return nil }
        // Reject impossible dates such as February 30 rather than letting Calendar roll them over.
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == components.year, check.month == components.month, check.day == components.day else { return nil }
        return date
    }
}

/// Resolves a TZID through the document's VTIMEZONE first, then Foundation.
struct ZoneResolver {
    private struct Rule {
        let offset: Int
        let start: DateComponents
        let month: Int?
        let weekday: Int?
        let ordinal: Int?
    }

    private struct Zone {
        let location: TimeZone?
        let rules: [Rule]
    }

    private var zones: [String: Zone] = [:]

    init(blocks: [[String: [ICalendarParser.Property]]]) {
        for block in blocks {
            guard let tzid = block[""]?.first(where: { $0.name == "TZID" })?.value, !tzid.isEmpty else { continue }
            let location = block[""]?.first { $0.name == "X-LIC-LOCATION" }.flatMap { TimeZone(identifier: $0.value) }
            var rules: [Rule] = []
            for name in ["STANDARD", "DAYLIGHT"] {
                var pending: [ICalendarParser.Property] = []
                for property in block[name] ?? [] {
                    if property.name == "X-Eave-END" {
                        if let rule = Self.rule(pending) { rules.append(rule) }
                        pending = []
                    } else {
                        pending.append(property)
                    }
                }
            }
            zones[tzid] = Zone(location: location, rules: rules)
        }
    }

    func instant(for components: DateComponents, tzid: String) -> Date? {
        if let zone = zones[tzid] {
            if let location = zone.location { return ICalendarParser.civil(components, in: location) }
            if let offset = offset(for: components, rules: zone.rules),
               let fixed = TimeZone(secondsFromGMT: offset) {
                return ICalendarParser.civil(components, in: fixed)
            }
        }
        return TimeZone(identifier: tzid).flatMap { ICalendarParser.civil(components, in: $0) }
    }

    /// Pick the rule whose most recent onset, in local wall time, precedes the value.
    private func offset(for components: DateComponents, rules: [Rule]) -> Int? {
        guard !rules.isEmpty, let year = components.year else { return nil }
        if rules.count == 1 { return rules[0].offset }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let target = calendar.date(from: components) else { return nil }
        var best: (Date, Int)?
        for rule in rules {
            for candidateYear in [year - 1, year] {
                guard let onset = onset(of: rule, year: candidateYear, calendar: calendar), onset <= target else { continue }
                if best == nil || onset > best!.0 { best = (onset, rule.offset) }
            }
        }
        return best?.1 ?? rules.min { $0.offset < $1.offset }?.offset
    }

    private func onset(of rule: Rule, year: Int, calendar: Calendar) -> Date? {
        var components = rule.start
        guard let startYear = components.year else { return nil }
        if rule.month == nil { return year == startYear ? calendar.date(from: components) : nil }
        guard year >= startYear, let month = rule.month, let weekday = rule.weekday, let ordinal = rule.ordinal else { return nil }
        components.year = year
        components.month = month
        components.weekday = weekday
        components.day = nil
        if ordinal > 0 {
            components.weekdayOrdinal = ordinal
            return calendar.date(from: components)
        }
        // Negative ordinals count back from the end of the month.
        components.weekdayOrdinal = nil
        guard let firstOfNext = calendar.date(from: DateComponents(year: year, month: month + 1, day: 1)) else { return nil }
        var day = calendar.date(byAdding: .day, value: -1, to: firstOfNext)!
        var seen = 0
        while true {
            guard calendar.component(.month, from: day) == month else { return nil }
            if calendar.component(.weekday, from: day) == weekday {
                seen += 1
                if seen == -ordinal { break }
            }
            day = calendar.date(byAdding: .day, value: -1, to: day)!
        }
        var result = calendar.dateComponents([.year, .month, .day], from: day)
        result.hour = rule.start.hour
        result.minute = rule.start.minute
        result.second = rule.start.second
        return calendar.date(from: result)
    }

    private static func rule(_ properties: [ICalendarParser.Property]) -> Rule? {
        guard let offsetText = properties.first(where: { $0.name == "TZOFFSETTO" })?.value,
              let offset = parseOffset(offsetText),
              let startText = properties.first(where: { $0.name == "DTSTART" })?.value,
              startText.count == 15 else { return nil }
        let digits = startText.replacingOccurrences(of: "T", with: "")
        guard digits.count == 14, digits.allSatisfy(\.isASCIIDigit) else { return nil }
        func part(_ offset: Int, _ length: Int) -> Int {
            Int(digits.dropFirst(offset).prefix(length))!
        }
        let start = DateComponents(year: part(0, 4), month: part(4, 2), day: part(6, 2),
                                   hour: part(8, 2), minute: part(10, 2), second: part(12, 2))
        var month: Int?, weekday: Int?, ordinal: Int?
        if let rrule = properties.first(where: { $0.name == "RRULE" })?.value {
            let fields = Dictionary(rrule.split(separator: ";").compactMap { pair -> (String, String)? in
                let parts = pair.split(separator: "=", maxSplits: 1)
                return parts.count == 2 ? (parts[0].uppercased(), String(parts[1])) : nil
            }, uniquingKeysWith: { first, _ in first })
            guard fields["FREQ"]?.uppercased() == "YEARLY", let monthText = fields["BYMONTH"], let byMonth = Int(monthText),
                  (1...12).contains(byMonth), let byDay = fields["BYDAY"]?.uppercased(), byDay.count >= 3 else { return nil }
            let names = ["SU": 1, "MO": 2, "TU": 3, "WE": 4, "TH": 5, "FR": 6, "SA": 7]
            guard let day = names[String(byDay.suffix(2))], let count = Int(byDay.dropLast(2)), count != 0, abs(count) <= 5
            else { return nil }
            month = byMonth
            weekday = day
            ordinal = count
        }
        return Rule(offset: offset, start: start, month: month, weekday: weekday, ordinal: ordinal)
    }

    private static func parseOffset(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let sign = trimmed.first, sign == "+" || sign == "-" else { return nil }
        let digits = trimmed.dropFirst()
        guard digits.count == 4 || digits.count == 6, digits.allSatisfy(\.isASCIIDigit) else { return nil }
        let hours = Int(digits.prefix(2))!, minutes = Int(digits.dropFirst(2).prefix(2))!
        let seconds = digits.count == 6 ? Int(digits.suffix(2))! : 0
        guard hours < 24, minutes < 60, seconds < 60 else { return nil }
        let total = hours * 3600 + minutes * 60 + seconds
        return sign == "-" ? -total : total
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
