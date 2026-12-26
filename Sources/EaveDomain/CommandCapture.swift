import Foundation

public struct CommandCapture: Equatable, Sendable {
    public enum Action: String, CaseIterable, Identifiable, Sendable {
        case task = "Google Task", reminder = "Apple Reminder", countdown = "Countdown", focus = "Focus Session"
        public var id: Self { self }
    }

    public var action: Action
    public var title: String
    public var day: GoogleDay?
    public var time: Date?
    public var minutes: Int?
    public var warning: String?

    public init(action: Action, title: String = "", day: GoogleDay? = nil, time: Date? = nil,
                minutes: Int? = nil, warning: String? = nil) {
        self.action = action
        self.title = title
        self.day = day
        self.time = time
        self.minutes = minutes
        self.warning = warning
    }

    public static func interpret(_ input: String, now: Date, calendar: Calendar) -> Self {
        var civilCalendar = Calendar(identifier: .gregorian)
        civilCalendar.timeZone = calendar.timeZone
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let text = capture(#"^start\s+(?:a\s+)?(.+?)\s+focus\s+session$"#, raw)?.first {
            let minutes = duration(text)
            return .init(action: .focus, minutes: minutes,
                         warning: minutes == nil ? "A focus duration must be between 1 and 180 minutes. “\(text)” needs review." : nil)
        }
        if let parts = capture(#"^study\s+(.+?)\s+for\s+(.+)$"#, raw) {
            let minutes = duration(parts[1])
            return .init(action: .focus, title: parts[0], minutes: minutes,
                         warning: minutes == nil ? "Review the duration “\(parts[1])” before starting." : nil)
        }
        if let text = capture(#"^study\s+(.+)$"#, raw)?.first {
            return .init(action: .focus, title: text)
        }
        let reminder = capture(#"^(?:remind me to|(?:create|add) (?:a )?reminder)\s+(.+)$"#, raw)?.first
        let countdown = capture(#"^(?:countdown to|(?:create|add) (?:a )?countdown(?: to)?)\s+(.+)$"#, raw)?.first
        let task = capture(#"^(?:create|add) (?:a )?task\s+(.+)$"#, raw)?.first
        var result = Self(action: reminder != nil ? .reminder : countdown != nil ? .countdown : .task,
                          title: reminder ?? countdown ?? task ?? raw)
        let datePattern = #"today|tomorrow|(?:next\s+)?(?:sunday|monday|tuesday|wednesday|thursday|friday|saturday)|\d{4}-\d{2}-\d{2}|(?:january|february|march|april|may|june|july|august|september|october|november|december)\s+\d{1,2}(?:,?\s+\d{4})?"#
        let timePattern = #"(?:\s+at\s+(\d{1,2}(?::\d{2})?\s*(?:am|pm)?))?"#
        if let parts = capture("^(?:(.*?)\\s+)?(?:on\\s+)?(" + datePattern + ")" + timePattern + "$", result.title),
           let date = resolveDay(parts[1], now: now, calendar: civilCalendar) {
            let dateFirstTime = parts[2]
            let reverse = capture(#"^(.*?)\s+at\s+(\d{1,2}(?::\d{2})?\s*(?:am|pm)?)$"#, parts[0])
            let inferredTime = dateFirstTime.isEmpty ? reverse?[1] ?? "" : dateFirstTime
            let title = (dateFirstTime.isEmpty ? reverse?.first ?? parts[0] : parts[0]).trimmingCharacters(in: .whitespaces)
            result.title = title.isEmpty && countdown != nil ? parts[1].capitalized : title
            result.day = GoogleDay(date, in: civilCalendar.timeZone)
            if date < civilCalendar.startOfDay(for: now) {
                result.warning = "The interpreted date has already passed."
            }
            if !inferredTime.isEmpty {
                result.time = resolveTime(inferredTime, on: date, calendar: civilCalendar)
                if result.time == nil {
                    result.warning = "Review “\(inferredTime)”. Use AM or PM, or enter a 24-hour time such as 15:00."
                } else if result.time.map({ $0 < now }) == true {
                    result.warning = "The interpreted time has already passed."
                }
            }
            if reverse != nil && !dateFirstTime.isEmpty {
                result.warning = "Two times appear in this capture. Review the title and the selected time."
            }
        } else if let parts = capture(#"^(.+?)\s+(?:today\s+)?at\s+(\d{1,2}(?::\d{2})?\s*(?:am|pm)?)$"#, result.title) {
            result.title = parts[0]
            result.day = GoogleDay(now, in: civilCalendar.timeZone)
            result.time = resolveTime(parts[1], on: now, calendar: civilCalendar)
            result.warning = result.time == nil ? "Review the time “\(parts[1])”." : "Confirm the time is for today."
        } else if countdown != nil || capture(#"\b(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday)\s+at\b|\b(?:at|on|by)\s+(?:\d|next\b|this\b)|\b(?:today|tomorrow|tonight|next week|next month)\b|\d{4}-\d{2}-\d{2}"#, result.title) != nil {
            result.warning = "Review the date or time. The original wording is still in the title."
        }
        return result
    }

    private static func capture(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }

    private static func duration(_ text: String) -> Int? {
        guard let parts = capture(#"^(\d{1,3})[\s-]*(minutes?|mins?|m|hours?|hrs?|h)$"#, text),
              let value = Int(parts[0]) else { return nil }
        let minutes = parts[1].lowercased().hasPrefix("h") ? value * 60 : value
        return (1...180).contains(minutes) ? minutes : nil
    }

    private static func resolveDay(_ text: String, now: Date, calendar: Calendar) -> Date? {
        let text = text.lowercased()
        let today = calendar.startOfDay(for: now)
        if text == "today" { return today }
        if text == "tomorrow" { return calendar.date(byAdding: .day, value: 1, to: today) }
        if GoogleDay(text) != nil {
            let values = text.split(separator: "-").compactMap { Int($0) }
            guard values.count == 3 else { return nil }
            return calendar.date(from: DateComponents(year: values[0], month: values[1], day: values[2]))
        }
        let weekday = text.replacingOccurrences(of: #"^next\s+"#, with: "", options: .regularExpression)
        var english = Calendar(identifier: .gregorian)
        english.locale = Locale(identifier: "en_US_POSIX")
        if let index = english.weekdaySymbols.firstIndex(where: { $0.lowercased() == weekday }) {
            let difference = (index + 1 - calendar.component(.weekday, from: today) + 7) % 7
            return calendar.date(byAdding: .day, value: difference == 0 ? 7 : difference, to: today)
        }
        let parts = text.replacingOccurrences(of: ",", with: "").split(whereSeparator: \.isWhitespace)
        guard parts.count == 2 || parts.count == 3,
              let monthIndex = english.monthSymbols.firstIndex(where: { $0.lowercased() == parts[0] }),
              let day = Int(parts[1]), (1...31).contains(day) else { return nil }
        let year = calendar.component(.year, from: today)
        let years = parts.count == 3 ? Int(parts[2]).map { [$0] } ?? [] : Array(year...(year + 8))
        for candidate in years {
            let components = DateComponents(year: candidate, month: monthIndex + 1, day: day)
            if components.isValidDate(in: calendar), let date = calendar.date(from: components),
               parts.count == 3 || date >= today { return date }
        }
        return nil
    }

    private static func resolveTime(_ text: String, on date: Date, calendar: Calendar) -> Date? {
        guard let parts = capture(#"^(\d{1,2})(?::(\d{2}))?\s*(am|pm)?$"#, text),
              var hour = Int(parts[0]), let minute = Int(parts[1].isEmpty ? "0" : parts[1]),
              (0..<60).contains(minute) else { return nil }
        if parts[2].isEmpty {
            guard !parts[1].isEmpty, (0..<24).contains(hour) else { return nil }
        } else {
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (parts[2].lowercased() == "pm" ? 12 : 0)
        }
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date,
                             matchingPolicy: .strict, repeatedTimePolicy: .first)
            .flatMap { calendar.isDate($0, inSameDayAs: date) ? $0 : nil }
    }
}
