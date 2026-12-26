public enum GoogleSource: String, Codable, Sendable, CaseIterable {
    case tasks
    case calendar

    public var readOnlyScope: String {
        switch self {
        case .tasks: "https://www.googleapis.com/auth/tasks.readonly"
        case .calendar: "https://www.googleapis.com/auth/calendar.events.owned.readonly"
        }
    }

    public var title: String {
        switch self {
        case .tasks: "Google Tasks"
        case .calendar: "Google Calendar"
        }
    }

    public var productReadScopes: [String] {
        switch self {
        case .tasks: [readOnlyScope]
        case .calendar: [
            "https://www.googleapis.com/auth/calendar.calendarlist.readonly",
            "https://www.googleapis.com/auth/calendar.events.readonly",
        ]
        }
    }

    public static let testCollectionTitle = "Eave Test"
    public static let testWriteScopes = [
        "openid", "https://www.googleapis.com/auth/userinfo.email",
        "https://www.googleapis.com/auth/tasks",
        "https://www.googleapis.com/auth/calendar.calendarlist.readonly",
        "https://www.googleapis.com/auth/calendar.events.owned",
    ]

    public var readOnlyProbeURL: String {
        switch self {
        case .tasks: "https://tasks.googleapis.com/tasks/v1/users/@me/lists?maxResults=1&fields=items(id)"
        case .calendar: "https://www.googleapis.com/calendar/v3/calendars/primary/events?maxResults=1&fields=items(id)"
        }
    }
}
