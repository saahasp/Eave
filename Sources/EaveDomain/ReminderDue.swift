import Foundation

/// Reminder deadlines can be floating civil days or date-times with an optional explicit zone.
public enum ReminderDue: Equatable, Sendable {
    case day(GoogleDay)
    case time(Date, zone: String?)

    public init?(components: DateComponents) {
        guard let year = components.year, let month = components.month, let day = components.day else { return nil }
        if components.hour == nil && components.minute == nil && components.second == nil {
            guard let date = GoogleDay(String(format: "%04d-%02d-%02d", year, month, day)) else { return nil }
            self = .day(date)
        } else {
            var calendar = components.calendar ?? Calendar(identifier: .gregorian)
            calendar.timeZone = components.timeZone ?? .autoupdatingCurrent
            guard let date = calendar.date(from: components) else { return nil }
            self = .time(date, zone: components.timeZone?.identifier)
        }
    }

    public var components: DateComponents {
        let gregorian = Calendar(identifier: .gregorian)
        switch self {
        case .day(let date):
            let parts = date.rawValue.split(separator: "-").compactMap { Int($0) }
            let year = parts.first
            let month = parts.dropFirst().first
            let day = parts.last
            return DateComponents(calendar: gregorian, year: year, month: month, day: day)
        case .time(let date, let zone):
            var calendar = gregorian
            calendar.timeZone = zone.flatMap(TimeZone.init(identifier:)) ?? .autoupdatingCurrent
            var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            components.calendar = calendar
            components.timeZone = zone.flatMap(TimeZone.init(identifier:))
            return components
        }
    }

    public var displayText: String {
        switch self {
        case .day(let date): date.localized
        case .time(let date, _): date.formatted(date: .abbreviated, time: .shortened)
        }
    }
}
