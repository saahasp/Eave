import Foundation

// Spoken and Shortcuts result text for App Intents (ADR 0013). Pure so the wording is tested once and every
// intent phrases time the same way. Titles come from already-loaded state and are never logged.

public enum IntentSpeech {
    /// "1 hour 5 minutes" style for speech, rounded up to the minute. Days replace hours beyond a day, and the
    /// hour remainder is dropped from three days on.
    public static func spokenDuration(_ interval: TimeInterval) -> String {
        let minutes = max(1, Int((max(0, interval) / 60).rounded(.up)))
        if minutes < 60 { return count(minutes, "minute") }
        if minutes < 24 * 60 {
            let hours = minutes / 60, rest = minutes % 60
            return rest == 0 ? count(hours, "hour") : count(hours, "hour") + " " + count(rest, "minute")
        }
        let days = minutes / (24 * 60), hours = (minutes % (24 * 60)) / 60
        if days >= 3 { return count(Int((Double(minutes) / (24 * 60)).rounded()), "day") }
        return hours == 0 ? count(days, "day") : count(days, "day") + " " + count(hours, "hour")
    }

    /// When a deadline falls relative to `now`, for example "due in 2 hours", "due tomorrow" or "overdue by 1 day".
    /// Date-only deadlines (Google Tasks) are described by civil day; timed deadlines (Canvas) by duration.
    public static func relativeDue(_ deadline: DueDeadline, now: Date, calendar: Calendar) -> String {
        switch deadline {
        case .instant(let date):
            return date > now ? "due in \(spokenDuration(date.timeIntervalSince(now)))"
                : "overdue by \(spokenDuration(now.timeIntervalSince(date)))"
        case .day(let day):
            let today = GoogleDay(now, in: calendar.timeZone)
            guard let start = today.start(in: calendar), let end = day.start(in: calendar),
                  let offset = calendar.dateComponents([.day], from: start, to: end).day else {
                return "due \(day.rawValue)"
            }
            switch offset {
            case 0: return "due today"
            case 1: return "due tomorrow"
            case 2...: return "due in \(count(offset, "day"))"
            case -1: return "overdue since yesterday"
            default: return "overdue by \(count(-offset, "day"))"
            }
        }
    }

    public static func sourceName(_ source: UpNext.Candidate.Source) -> String {
        switch source {
        case .googleTask: "Google Tasks"
        case .canvas: "Canvas"
        }
    }

    /// The Next Deadline answer for the first ranked open item, or a clear "nothing due" line.
    public static func nextDeadline(_ candidate: UpNext.Candidate?, now: Date, calendar: Calendar) -> String {
        guard let candidate, let deadline = candidate.deadline else {
            return "You have no open deadlines in Google Tasks or Canvas."
        }
        let title = candidate.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = title.isEmpty ? "An untitled item" : title
        return "\(name), from \(sourceName(candidate.source)), is \(relativeDue(deadline, now: now, calendar: calendar))."
    }

    /// The Today's Focus answer. `sessionInProgress` notes that a running focus interval is added when it ends,
    /// matching how focus history records intervals (ADR 0007).
    public static func focusToday(_ summary: FocusDaySummary?, sessionInProgress: Bool) -> String {
        let minutes = summary?.focusedMinutes ?? 0
        var line = if let summary, minutes > 0 {
            "You’ve focused for \(spokenDuration(Double(minutes) * 60)) today across \(count(summary.intervals, "session"))."
        } else {
            "You haven’t logged any focus time today."
        }
        if sessionInProgress { line += " Your current session counts once it ends." }
        return line
    }

    /// The confirmation after a timer starts.
    public static func started(_ mode: FocusMode, seconds: TimeInterval) -> String {
        let length = spokenDuration(seconds)
        return switch mode {
        case .focus: "Focus started for \(length)."
        case .pomodoro: "Pomodoro started with \(length) of focus."
        }
    }

    public static func paused(remaining: TimeInterval) -> String {
        "Timer paused with \(spokenDuration(remaining)) left."
    }

    public static func resumed(remaining: TimeInterval) -> String {
        "Timer resumed with \(spokenDuration(remaining)) left."
    }

    /// The confirmation after time is added to the running or paused interval.
    public static func extended(minutes: Int, remaining: TimeInterval) -> String {
        "Added \(count(minutes, "minute")). \(spokenDuration(remaining)) left."
    }

    public static let stopped = "Timer stopped."
    public static let alreadyRunning = "A focus timer is already running. Pause or stop it first."
    public static let nothingRunning = "No focus timer is running."
    public static let noSources = "Connect Google Tasks or Canvas in Eave to hear your next deadline."
    public static let extendUnavailable = "This interval can’t be extended. Sessions can run up to 3 hours."
    public static let notReady = "Eave is still opening its saved data. Try again in a moment."
    public static let storageUnavailable = "Eave couldn’t save this change. Open Eave to retry local storage."

    private static func count(_ value: Int, _ unit: String) -> String {
        "\(value) \(unit)\(value == 1 ? "" : "s")"
    }
}
